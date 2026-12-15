extends Node
#
# The original's score, DECODED 2026-08-03. It is not layered.
#
# What was here before was invented: ten drum banks stacked as simultaneous
# layers, a per-layer dB offset, a fade speed, a silence floor, and an `i/N`
# threshold turning a 0..1 "intensity" into a layer count. None of it had an
# engine citation, and none of it is what the engine does.
#
# The engine plays ONE drum stem at a time, and picks the next one when the
# last finishes. All popTB.exe addresses (the table and the code are
# byte-identical in D3DPopTB.exe):
#
#   0x004187b0  start of level. Picks the drum bank by writing a digit into the
#               filename: `PTR_s_popdrum022_sdt[7] = '0' + rng % 10`, i.e. ONE
#               of the ten banks, chosen uniformly at random, loaded on its own
#               (the other nine are never in memory). The drone index comes off
#               the same generator: `((rng >> 13) & 3) + 2`, so 2..5 of the five
#               beds — forced to 1 when `DAT_00877598` is 7. That byte is the
#               GAME STATE (D3DPopTB 0x88f000, which the main loop dispatches
#               on: 2 in a level, 7 the front end, 10 the planet select), not
#               a world number — corrected 2026-10-12: the title screen plays
#               bed 1, every level a bed from 2..5.
#   0x004194e0  the stem chooser, reproduced verbatim in `_next_stem()` below.
#   0x004196d0  the "wave finished" callback that calls it. THAT is the clock:
#               there is no timer, no bar counter and no crossfade — the next
#               stem is chosen when the previous one ends. Stem length is
#               therefore the tempo. Every stem is the same length: 3.84 s of 22050 Hz
#               STEREO (SDT flag bit 0 = nChannels, 0x5711c0; drum bank 2:
#               7.68 s). The earlier "7.68 s" was the mono misreading.
#   0x004aedfd  every game tick: `music->level = DAT_008856ff`. The intensity
#               is a 3-VALUE ENUM (0/1/2), recomputed from scratch each tick
#               (zeroed at 0x004aead9), not a continuous 0..1 dial.
#
# Volume: the engine gives the music request the raw music-volume setting
# (`DAT_0087e34d`, 0..127) at 0x00419582, while an effect gets
# `(table_volume * effects_volume) / 127`. Same scale, and NO per-stem or
# drone/drum offset — so the drone and the drums play at the same gain, and
# music sits at the top of the range that effects share. The setting itself is
# the Options menu's music slider (D3DPopTB 0x895db5, compiled default 55,
# re-applied to the playing score by 0x48b350): it is the "Music" bus's gain
# (audio/AudioOptions.gd), so the players here run at 0 dB. (Until 2026-10-13
# a `MUSIC_DB = -6` stood in for it — ours; 55/127 is -7.3 dB.)
#
# DECODED 2026-10-21, stream graph RUN 2026-10-22 (docs/formats/sdt-audio.md
# "The score" / "The drone under the drums"; oracle dec4_music_seq):
#
#   - The drone loops 9999 times (request repeat count 0x270f) and the
#     sequencer stream 0x576d00 ADDS each drum stem on top of it with the
#     saturating 16-bit sum 0x576fa0 (no gain on either side, no ducking).
#     The drone is never the stream that ends. We keep it a separate player
#     that nothing ever touches; the Music bus does the summing.
#   - Drum stem 1 (entry 0, SDT flag 0x80) is a REST: its stream class
#     0x577880 writes nothing and reports silent, so calm = the drone alone.
#     The 3.84 s still elapse (the chooser's clock) -> `_rest_left`.
#   - The first request carries a fade-in (filter 0x573c80, gain 0 -> 1 linear
#     over 0x25800 bytes = 1.74 s of 22050 Hz stereo).
#   - The FRONT END has no sequencer and no "next" callback: drone only.
#
# The first "next" request comes from the sequencer's own first read (before
# any sample), every later one from the notifier around the ending stem, which
# continues in the same buffer — stems are gapless (RUN 2026-10-22, the doc).

# WHAT SETS THE LEVEL — DECODED 2026-10-22 (sim/MusicLevel.gd, sdt-audio.md
# "What raises the level"): 1 while one of the local tribe runs an attack
# command (FUN_0051a2a0's head, D3D 0x51a30b), 2 while one is in a duel or a
# melee (0x5186ba, 0x51917c). Main._music_level_turn() calls set_level() once
# a game turn; before that date NOTHING did, and the drums never came in.

const AudioOptions = preload("res://audio/AudioOptions.gd")

const DRUM_BANKS := 10
const DRONE_COUNT := 5

# The three values of DAT_008856ff.
const LEVEL_CALM := 0
const LEVEL_BUSY := 1
const LEVEL_FIGHT := 2

# 0 dB: the one music gain is the Music bus (the Options menu's slider). No
# per-stem offsets (decoded), so nothing else scales a stem.
const MUSIC_DB := 0.0

var bank
var level: int = LEVEL_CALM : set = set_level

var _drone: AudioStreamPlayer
var _drums: AudioStreamPlayer
var _stems: Array[String] = []   # manifest keys; _stems[i] is engine stem i+1
var _drum_role := ""
var _drone_key := ""
var _cycle := 0                  # DAT_0057b950
var _was_fight := false          # request flag 8
var _pending_calm := false       # request flag 4
var _stem_index := 0             # 1-based, as the engine counts them

# A REST stem plays nothing for its length, then the chooser runs as if it had
# finished (the wave-finished callback). Seconds left; < 0 = not resting.
var _rest_left := -1.0
var resting := false

# The fade-in (filter 0x573c80): gain 0 -> 1, linear in BYTES, over 0x25800 of
# 22050 Hz stereo 16-bit = 44100 bytes/s * 2.
const FADE_IN_BYTES := 0x25800
const FADE_IN_SECONDS := float(FADE_IN_BYTES) / (22050.0 * 2.0 * 2.0)
var _fade_t := FADE_IN_SECONDS   # seconds into the fade; >= length = finished
var _state := STATE_GAME


# The game-state byte the bed choice tests (0x00418825 / D3D 0x0048b575).
const STATE_GAME := 2
const STATE_FRONT_END := 7


# `state` is the engine's game state; the FRONT END (7) takes the first drone
# bed and nothing else (0x004194f3). Read as a world number until 2026-10-12,
# which handed every world-7 level the title screen's bed.
func setup(audio_bank, state := STATE_GAME) -> bool:
	bank = audio_bank
	_state = state
	if bank == null or not bank.loaded:
		return false
	AudioOptions.ensure_buses()
	_pick_score()

	if _drone_key != "":
		_drone = AudioStreamPlayer.new()
		_drone.stream = bank.drone_stream(_drone_key)
		_drone.volume_db = MUSIC_DB
		_drone.bus = AudioOptions.MUSIC_BUS
		add_child(_drone)

	if not _stems.is_empty():
		_drums = AudioStreamPlayer.new()
		_drums.volume_db = MUSIC_DB
		_drums.bus = AudioOptions.MUSIC_BUS
		add_child(_drums)
		_drums.finished.connect(_on_stem_finished)

	return _drone != null or _drums != null


# The draws 0x48b500 makes every time it builds a score: the drum bank digit
# and the drone bed, both off the rng. Re-run by start_score(), because the
# engine re-runs them on EVERY start, not once per level.
func _pick_score() -> void:
	_stems.clear()
	_drum_role = ""
	_drone_key = ""
	var state := _state
	# ONE drum bank, chosen at random, exactly as 0x00418826 does by rewriting
	# the eighth character of "popdrum022.sdt".
	var order: Array[int] = []
	# The front end builds no sequencer (flags 0x400/0x2000 stay clear outside
	# a level, 0x570260): the title is the drone bed alone.
	if state != STATE_FRONT_END:
		for i in range(DRUM_BANKS):
			order.append(i)
	order.shuffle()
	for n in order:
		var role := "drum%d" % n
		var keys: Array = bank.music_keys_for(role)
		if keys.is_empty():
			continue
		_drum_role = role
		# Stem 1..N in bank order. The engine indexes the bank 1-based and
		# guards stem 4 with "does this bank have four entries" (0x00419621) —
		# PopDrum222 has three, so it simply never reaches stem 4.
		var by_index := {}
		for k in keys:
			by_index[int(bank.music[k].get("index", 0))] = k
		var idx: Array = by_index.keys()
		idx.sort()
		for i in idx:
			_stems.append(str(by_index[i]))
		break

	# The drone bed. Engine index is 1-based over five entries, and comes off
	# the SAME generator as the bank digit two lines earlier — so both picks
	# use the global RNG here rather than a private one, which would otherwise
	# hand every run the same bed.
	var drone_keys: Array = bank.drone_keys()
	if not drone_keys.is_empty():
		var pick := 1 if state == STATE_FRONT_END else 2 + (randi() & 3)
		pick = clampi(pick, 1, drone_keys.size())
		_drone_key = str(drone_keys[pick - 1])


# 0x004194e0's stem chooser, instruction for instruction. Returns a 1-based
# stem index; the engine treats 0 as "no sound" everywhere.
func _next_stem() -> int:
	if _pending_calm:
		_pending_calm = false
		return 1
	match level:
		LEVEL_CALM:
			_cycle = 0
			if _was_fight:
				# Stepping down from a fight does not snap to the calm stem:
				# it plays stem 2 once and queues stem 1 behind it.
				_was_fight = false
				_pending_calm = true
				return 2
			return 1
		LEVEL_BUSY:
			_cycle = 0
			return 2
		LEVEL_FIGHT:
			_cycle += 1
			# Three of stem 3, then stem 4 — but only if the bank has four,
			# which PopDrum222 does not.
			var s := 4 if (_cycle == 4 and _stems.size() == 4) else 3
			if _cycle == 4:
				_cycle = 0
			_was_fight = true
			return s
	return 1


# Gain of the start-of-score fade at `t` seconds: linear 0 -> 1 over 1.74 s.
static func fade_gain(t: float) -> float:
	return clampf(t / FADE_IN_SECONDS, 0.0, 1.0)


func _fade_db() -> float:
	var g := fade_gain(_fade_t)
	if _out_t >= 0.0:
		g *= fade_out_gain(_out_t)
	return MUSIC_DB if g >= 1.0 else (MUSIC_DB + linear_to_db(maxf(g, 1e-4)))


# --- Stop and start: 0x48b8d0 / 0x48b500 (DECODED 2026-10-24) ------------------
#
# docs/formats/sdt-audio.md "The planet overview and the score".
#
# STOP (0x48b8d0) is not a cut. It sends the playing voice a request with
# `+0xc |= 0x2000` and ramp `+0x24 = 0x25800`; the manager (0x56db50 bit 0x4000
# -> 0x56d890(req, voice, 0)) inserts a fade filter (class 0x5739f0, flag 0)
# under the voice head. Its read (0x573a60) scales every sample by a gain that
# falls 1 -> 0 linearly over 0x25800 bytes (1.74 s, the same length as the
# start's fade-in) and then reports END (flag 0 = end, not pause). Nothing
# above it in the drone's chain carries a "next" callback (0x570a30 builds the
# finished-only notifier 0x578290 when +0xc has 0x400), so the voice ends and
# the finished callback 0x48c080 frees the music object [0x895dbb]. The score
# is GONE, not muted: the bed's position is lost with it.
#
# START (0x48b500, SDT arm) refuses while the object still exists — so a start
# during the fade does nothing — and otherwise builds a NEW score: the rng
# draws a new drone bed (2..5) and a new drum bank digit, the bank is reloaded,
# and a fresh object asks for the bed from its first sample with the 1.74 s
# fade-in. The stem chooser's flags live in the object and start clear (the
# four-stem cycle counter 0x5ae2f8 is a global, but the first stem the new
# object asks for is a calm one, which zeroes it: 0x48c310).
#
# The main loop (0x4a4ac0) calls START every frame while there is no object,
# the overview is not up ([0x89c6c1] != 2) and Music is on — which is what
# rescues a start that landed mid-fade. `hold` is that overview test and
# `_start_after_fade` the one case of the loop's retry this needs.
const FADE_OUT_SECONDS := FADE_IN_SECONDS        # the same 0x25800 bytes
var alive := false               # [0x895dbb] != 0: a score object exists
var hold := false                # the overview is up: the main loop won't start one
var starts := 0                  # scores built (tests read it)
var _out_t := -1.0               # seconds into the stop's fade; < 0 = not stopping
var _start_after_fade := false


static func fade_out_gain(t: float) -> float:
	return clampf(1.0 - t / FADE_OUT_SECONDS, 0.0, 1.0)


func fading_out() -> bool:
	return _out_t >= 0.0


# 0x48b8d0. No-op with no score (or one already stopping).
func fade_out() -> void:
	if not alive or _out_t >= 0.0:
		return
	_out_t = 0.0
	_start_after_fade = false
	_apply_fade()


# 0x48b500. Returns true if a new score started. While the old one is still
# fading the engine's call does nothing; the main loop's next try after the
# object is freed starts it, which `_start_after_fade` stands for.
func start_score() -> bool:
	if alive:
		if _out_t >= 0.0:
			_start_after_fade = true
		return false
	_pick_score()
	if _drone != null:
		_drone.stream = bank.drone_stream(_drone_key) if _drone_key != "" else null
	_was_fight = false
	_pending_calm = false
	_stem_index = 0
	level = LEVEL_CALM
	play()
	return true


func _finish_fade_out() -> void:
	var retry := _start_after_fade
	_out_t = -1.0
	stop()
	_apply_fade()
	if retry and not hold:
		start_score()


func _apply_fade() -> void:
	var db := _fade_db()
	if _drone:
		_drone.volume_db = db
	if _drums:
		_drums.volume_db = db


func play() -> void:
	alive = true
	starts += 1
	_out_t = -1.0
	_fade_t = 0.0
	_apply_fade()
	if _drone:
		_drone.play()
	_start_next_stem()


func stop() -> void:
	alive = false
	_out_t = -1.0
	_start_after_fade = false
	_rest_left = -1.0
	resting = false
	if _drone:
		_drone.stop()
	if _drums:
		_drums.stop()


func _process(delta: float) -> void:
	step(delta)


# One frame. Public so a test can run the clock.
func step(delta: float) -> void:
	if _out_t >= 0.0:
		_out_t += delta
		if _out_t >= FADE_OUT_SECONDS:
			_finish_fade_out()
			return
		_apply_fade()
	if _fade_t < FADE_IN_SECONDS:
		_fade_t += delta
		_apply_fade()
	if _rest_left >= 0.0:
		_rest_left -= delta
		if _rest_left < 0.0:
			resting = false
			_start_next_stem()


func _start_next_stem() -> void:
	if _drums == null or _stems.is_empty():
		return
	_stem_index = _next_stem()
	var key: String = _stems[clampi(_stem_index - 1, 0, _stems.size() - 1)]
	# SDT flag 0x80 (manifest "rest"): the stream writes nothing, so the bank
	# entry's audio is NEVER handed to a player; only its length passes.
	if bool(bank.music[key].get("rest", false)):
		_drums.stop()
		_drums.stream = null
		resting = true
		_rest_left = float(bank.music[key].get("seconds", 3.84))
		return
	resting = false
	_rest_left = -1.0
	_drums.stream = bank.music_stream(key, false)
	_drums.play()


func _on_stem_finished() -> void:
	_start_next_stem()


func set_level(v: int) -> void:
	level = clampi(v, LEVEL_CALM, LEVEL_FIGHT)


# Kept so an older caller passing a 0..1 float still works. The engine has no
# such dial; anything above two thirds is a fight, above a third is busy.
var intensity: float = 0.0 :
	set(v):
		var f := clampf(v, 0.0, 1.0)
		set_level(LEVEL_FIGHT if f > 2.0 / 3.0
			else (LEVEL_BUSY if f > 1.0 / 3.0 else LEVEL_CALM))
	get:
		return float(level) / float(LEVEL_FIGHT)


func describe() -> String:
	return "drone=%s bank=%s stems=%d stem=%d level=%d" % [
		_drone_key if _drone else "none", _drum_role, _stems.size(),
		_stem_index, level]
