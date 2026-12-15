extends Node
#
# Plays a sound EVENT, the way the engine does.
#
# Before this existed, every effect in the game was fired by sample NAME —
# `play_sfx("rokrise")` — with the mapping from "what just happened" to "which
# sample" written by hand at the call site. `Main.gd` said so: "the engine's
# event->sample table is undecoded". It is decoded now (popTB.exe 0x005a5c70;
# see docs/formats/sdt-audio.md), so a caller names the EVENT and the table
# decides the sample, the variant, the volume and the playback rate.
#
# What is reproduced from the engine, with addresses:
#
#   variant choice   0x004196f0  `rng % count`, re-rolled at play time
#   volume           0x0048bff4  (table +0x0a) * user volume / 127, then
#                                QMixer's law (audio/SoundLaw.gd): a linear
#                                amplitude, a min/d roll-off and QSound's
#                                per-ear pan table, held to QMixer.dll itself
#   playback rate    0x00417300  100 + rng % (2*spread) - spread, percent
#   voice budget     0x00417e60  at most TEN sound instances exist at once;
#                                past that the engine steals the cheapest
#                                rather than dropping the new sound
#
# What is NOT reproduced, deliberately, and where to find it when it is wanted:
#
#   - Distance attenuation and stereo pan (0x004183b0) ARE reproduced now
#     (2026-10-03) for callers that pass an emitter: see `attenuation` below
#     and Main._event_sfx_at, which supplies the listener.
#   - (The stealing metric IS reproduced now, 2026-10-24: `_claim_voice`.)
#
# The 250 ms same-event debounce IS reproduced (2026-10-21, angel_of_death.md
# "The WINGFLAP repeat"): the allocator FUN_0048abb0 (popTB 0x417e60) refuses a
# start while a LIVE instance of the SAME event id began less than 0xfa ms ago
# (`timeGetTime() - inst[+0x24] < 0xfa`), on ANY emitter - which is what stops
# the angel's per-turn WINGFLAP (every 83 ms) from starting more than once a
# quarter second. And FUN_0048a050's one per-thing block for the voice events:
# a new event in 0x74..0x86 on a thing is refused while any live sound with id
# >= 0x74 belongs to that same thing (0x48a28f..0x48a2d0; the upper bound is
# tested on the NEW id).
#
# `MAX_VOICES` is decoded; `MASTER_DB` is ours.

const AudioBankT = preload("res://audio/AudioBank.gd")
const AudioOptions = preload("res://audio/AudioOptions.gd")
const SoundLaw = preload("res://audio/SoundLaw.gd")
const Ambience = preload("res://audio/Ambience.gd")

const MAX_VOICES := 10        # 0x00417e60: `if (iVar7 < 10) { allocate }`
const DEBOUNCE_MS := 250      # 0x48abdc..0x48abf6: `timeGetTime() - inst[+0x24] < 0xfa`
const VOICE_FIRST := 0x74     # the per-thing voice block, 0x48a28f..0x48a2d0
const VOICE_LAST := 0x86
const MASTER_DB := 0.0        # the user setting is the SFX bus (audio/AudioOptions.gd)

var bank

# THE FRAME GATE (D3DPopTB.exe 0x48a900 / popTB 0x417bb0, docs/formats/sdt-audio.md
# "Who attaches sounds to things"). An event with a gate and an EMITTER does not
# start at once: it becomes a PENDING instance and starts on the first pass
# where the emitter's animation frame equals the gate. Call flag 0x10 records
# the emitter's animation id at call time (0x48a050 `+0x1a`) and:
#   - a pending instance whose emitter has CHANGED animation is dropped;
#   - when a started instance's sample ENDS (0x48c080 sets +0x18 bit 0x20), if
#     the emitter is alive and still on the recorded animation it is RE-ARMED
#     (0x48a9d9..0x48aa3f): back to pending, waiting for the gate frame again.
#     So one call at the start of a chop repeats on every loop of the work
#     animation until the pose changes. Without 0x10 the instance is freed.
# While any instance names an emitter the emitter has "a sound" (thing +0x10
# bit 0x10, set at 0x48a050, cleared at 0x48ad50 only when the LAST one is
# freed): `has_sound(emitter)`, the engine's one-sound-per-thing guard.
# An emitter is any object with `current_frame() -> int` and `anim_id() -> int`
# (render/UnitSprite.gd). The pass runs once per drawn frame (0x4a4bbf), i.e.
# every `_process`.
#
# Other call flags (0x48a050 / 0x48be50 / 0x48c440 / 0x48b010):
#   1     global: no distance test, full volume, centre pan
#   2     loop forever
#   0x40  loop by re-trigger with a freshly rolled variant (stop_event ends it)
#   4     ambient BED (0x48a3b2): the start records the bed's weight slot in
#         +0x1a and takes its volume from FUN_004895c0 instead of the table,
#         and every drawn frame re-sends that volume (0x48aa86) — the ground
#         ambience below (audio/Ambience.gd)
#   0x800 plays while the game is paused (the voice ignores the tree pause)
const FLAG_GLOBAL := 0x1
# An ambient bed's start range byte (node +0x28, never written for a bed;
# see _start_event): one of the full-gain class 107..255 (oracle bed_range).
const BED_ATT := 0x78
const FLAG_LOOP := 0x2
const FLAG_AMBIENT := 0x4
const FLAG_CANCEL_ON_ANIM := 0x10     # call flag, 0x48a050
const FLAG_RETRIGGER := 0x40
const FLAG_PAUSED_OK := 0x800
# OURS, not the engine's: a sound whose emitter never reaches its gate frame
# would otherwise wait forever (the engine's pool is bounded by its instance
# array); drop the oldest PENDING one past this.
const MAX_PENDING := 64
# Every instance that has an emitter (or loops): pending ("slot" -1) or playing.
var _recs: Array = []

# Main sets this: `listener.call(fx, fy) -> [gain, pan]` (or [] when out of
# earshot: the engine stops the sound, 0x48b100). A record's `locate` Callable
# returns the emitter's CURRENT grid position as a Vector2.
var listener: Callable = Callable()
# `--sfx-trace`: one SFX_START line per emitter-attached start, an SFX_EVENT
# line per start and an SFX_REFUSED line per refusal (Main sets both).
var trace := false
var start_count := 0          # instances started (tests count repeats with it)
var trace_tick: Callable = Callable()

var _voices: Array[AudioStreamPlayer] = []
var _voice_priority: Array[int] = []
# The event id and wall-clock start (`inst[+0x24]`) of whatever each voice
# plays, for the debounce. `now_ms` is replaceable so a test can run the clock.
var _voice_event: Array[int] = []
var _voice_start_ms: Array[int] = []
# The 0..127 volume byte each voice STARTED at (QMixer is sent it once per
# start: the per-frame update 0x48a900 sends only the position), and its last
# [distance gain, pan] in the engine's terms.
var _voice_vol: Array[int] = []
# A slot whose QMixer channel has never had a SetVolume (VOL_UNSET) plays at
# QMixer's own default, 10000 of 32767 (measured from the DLL, oracle
# qmixer_pause): the byte table 0x5e4c90 has no entry for it.
const VOL_UNSET := -1


func _chan_amp(slot: int) -> int:
	var v: int = _voice_vol[slot]
	return SoundLaw.QMIXER_DEFAULT_VOLUME if v == VOL_UNSET else SoundLaw.channel_volume(v)
var _voice_mix: Array[Vector2] = []
# Global events whose start volume is `rng % table volume` (0x48a050 flag-1
# arm: events 0x1c, 0x50, 0xc2, 0xc6). Their random +0x15 never reaches QMixer:
# a global start always sends azimuth 0 (0x0048bfda).
const RANDOM_VOLUME_EVENTS := [0x1c, 0x50, 0xc2, 0xc6, 0x54]   # + SPACE_AMB

# THE DRAWN-FRAME CLOCK. The ambience driver 0x489770 and the per-instance pass
# 0x48a900 (which steps an orbiting voice) run once per DRAWN frame of the main
# loop (0x4a4c9f / 0x4a4ca4) and of the planet select's frame (0x411212), and a
# drawn frame is capped by DrawFrameRateLimit, default 40 (0x4ba39e) — the
# clock the ANIBL pages ride (Main). Ours ticks it from wall time at that rate,
# so the rolls do not run faster on a faster display.
const DRAW_HZ := 40.0
var _draw_acc := 0.0
var drawn_frames := 0

# What the driver reads, set by Main: the view census (audio/Ambience.gd
# `ground_census` + trees + shield; the engine's 0x895dc1..0x895dcb), the
# level theme (0x895dcd), Sound quality High (0x895da8 & 0x4000000, which gates
# the beds, 0x48977e), the SFX option byte (only for the >127 refusal, the bus
# carries the gain), and the planet select being up (game state 10, 0x489890).
var census := {}
var theme := 0
var high_quality := true
var sfx_byte := 127
var space_select := false
# The five bed weights of the last drawn frame (0x98ce78..0x98ce88).
var bed_weights := [0, 0, 0, 0, 0]

# --- The planet overview (DECODED 2026-10-24; sdt-audio.md "The planet
# overview and the score") ------------------------------------------------------
#
# play_event 0x48a050, while the overview is up ([0x89c6c1] == 2, 0x48a0cf):
# events 0x1c..0xc6 index a byte table at 0x48a5e0 into the jump table
# 0x48a5cc. Exactly four rows refuse outright (0x48a5b8) — 0x1c SPOT_AMBIENT,
# 0x50 SEAGULL_AMBIENT, 0xc2 SPOT_AMBIENT2, 0xc6 SPOT_AMBIENT3, the world's
# ambience beds, all of them global calls; every other event (and any id
# outside the range) goes to 0x48a100, which refuses it if it names a THING.
# So up there no world sound can start; a thing-less (UI) sound still can.
#
# The ambience driver 0x489770 (once per drawn frame, main loop 0x4a4c9f)
# takes a different branch when the overview is up (0x489875 -> 0x4899d9):
# one rng draw, and when its low 7 bits are 0 — 1 frame in 128 — event 0x54,
# SPACE_AMB (amb_spc001..007), global. Its volume is `rng % table volume`
# (0x48a42f: the same arm as the four above, pan fixed at centre).
const SPACE_AMB := 0x54
const OVERVIEW_REFUSED := [0x1c, 0x50, 0xc2, 0xc6]
var overview := false
var space_rolls := 0          # frames rolled for the space ambience (tests)


static func overview_refuses(id: int, has_thing: bool) -> bool:
	if OVERVIEW_REFUSED.has(id):
		return true
	return has_thing


# One drawn frame of FUN_00489770, the whole driver. Public so a test can run it.
#   1. Sound quality High: the five ambience BEDS (0x489784..0x489873).
#   2. Overview up, its zoom easing ([0x89ce36]) or the planet select (state
#      10): one roll, 1 in 128 starts the space whoosh 0x54 (0x4899d9).
#   3. Otherwise the ground: seagulls, the spot ambience, the shield hum.
func overview_frame() -> void:
	drawn_frames += 1
	if high_quality:
		_beds_frame()
	if overview or space_select:
		space_rolls += 1
		if (snd_rng() & 0x7f) == 0:
			play_event(SPACE_AMB, 1.0, 0.0, null, FLAG_GLOBAL)
		return
	for req in Ambience.ground_frame(census, theme, snd_rng, live_count(Ambience.SHIELD) > 0):
		if String(req[0]) == "start":
			play_event(int(req[1]), 1.0, 0.0, null, int(req[2]))
		else:
			stop_first(int(req[1]))


# The beds (0x489789 -> FUN_00489a30, then 0x489799..0x489873): weights from the
# census (zero while the overview / planet select is up, 0x489b27), sorted
# largest first; each of the top THREE whose event has no live instance and
# whose weight is positive is started GLOBAL | AMBIENT (flags 5). A bed that
# drops out of the top three plays its sample out at its re-sent volume.
func _beds_frame() -> void:
	var w: Array = [0, 0, 0, 0, 0] if (overview or space_select) else Ambience.weights(census)
	bed_weights = w
	var evs: Array = Ambience.bed_events(theme)
	var slots: Array = Ambience.sorted_slots(w)
	for k in range(3):
		var s: int = int(slots[k])
		var ev: int = int(evs[s])
		if live_count(ev) == 0 and int(w[s]) > 0:
			play_event(ev, 1.0, 0.0, null, FLAG_GLOBAL | FLAG_AMBIENT)


# The volume byte a bed plays at now (FUN_004895c0), or -1 when the driver
# would refuse it: the byte reaches the driver as (v * SFX) / 127, and the
# driver refuses anything above 127 (0x56feb0), leaving the voice where it was.
func bed_byte(id: int) -> int:
	var v: int = Ambience.bed_volume(int(bed_weights[Ambience.bed_slot(id)]),
		bank.event_volume(id) if bank != null else 32, id, theme)
	if (v * sfx_byte) / 127 > 127:
		return -1
	return v


# [0x89bc72], the SOUND RNG: `ror32(9377 * r + 0x24df, 13)` — the same stream
# the variant pick steps (AudioBank.sound_seed).
func snd_rng() -> int:
	if bank == null:
		return _rng.randi()
	bank.sound_seed = AudioBankT.variant_next(int(bank.sound_seed))
	return int(bank.sound_seed)


# The event row's live count (+0x09, bumped at allocation 0x48a585): instances
# of `id` pending or playing.
func live_count(id: int) -> int:
	var n := 0
	for i in range(_voices.size()):
		if _voice_event[i] == id and _playing(i):
			n += 1
	for r in _recs:
		if int(r["slot"]) < 0 and int(r["id"]) == id:
			n += 1
	return n


# 0x48999b..0x4899c9: the first live instance of `id` on the list is silenced
# through FUN_0048b010(inst, 1) — the same per-voice silence as silence_all.
func stop_first(id: int) -> void:
	for i in range(_voices.size()):
		if _voice_event[i] == id and _playing(i) and not _fade_left.has(i):
			_silence_slot(i, high_quality)
			return


# --- The orbiting voice (FUN_0048a810, sdt-audio.md "The orbiting voice") ----
#
# After eleven starts the engine hangs an orbit on the voice: one SOUND-RNG
# draw, bit 0 picks direction +1 from angle 0 or -1 from angle 0x400; the voice
# is then sent as a CARTESIAN position relative to the listener (cos >> 15,
# sin >> 15 of the angle — integers -2..2) every drawn frame, which steps the
# angle by 0x3c. QMixer's per-ear gain for each of the 14 points it can land
# on is audio/SoundLaw.gd ORBIT_EAR (run in QMixer.dll, oracle sound_orbit).
const ORBIT_RATE := 0x3c


func _orbit_new() -> Dictionary:
	var r := snd_rng()
	if r & 1:
		return {"a": 0, "d": 1}
	return {"a": 0x400, "d": -1}


# Send the orbit's current point to the voice and step it (0x48ab47..0x48ab92).
func _orbit_frame(rec: Dictionary) -> void:
	var o: Dictionary = rec["orbit"]
	var slot: int = int(rec["slot"])
	if slot >= 0:
		var ear := SoundLaw.orbit_ear(int(o["a"]), _chan_amp(slot))
		_apply_ear(slot, ear)
	o["a"] = (int(o["a"]) + int(o["d"]) * ORBIT_RATE) & 0x7ff


# Every orbiting voice, one drawn frame.
func _orbit_pass() -> void:
	for rec in _recs:
		if rec.has("orbit") and int(rec["slot"]) >= 0 and _playing(int(rec["slot"])):
			_orbit_frame(rec)
var _rng := RandomNumberGenerator.new()
var now_ms: Callable = func() -> int: return Time.get_ticks_msec()

# THE VIRTUAL CLOCK (the save round-trip harness, sim/SaveGame.gd
# `deterministic`). Whether a voice is still playing gates the sim (a record
# lives until its sample ends, and has_sound / voice_blocked are the engine's
# one-sound-per-thing guards), and a real voice ends on the AUDIO thread's
# wall clock — so two runs of one game need not agree on which frame a sound
# ended. With the clock on, a voice "plays" for its sample length measured in
# drawn-frame time (each _process delta, fixed under --fixed-fps), and the
# debounce reads the same clock. The real players still play; only the
# bookkeeping follows the virtual time.
var virtual_clock := false
var _vplaying: Array[bool] = []
var _vpos: Array[float] = []
var _vms := 0.0
var debounced := 0            # starts refused by either rule (tests read it)


func setup(audio_bank) -> bool:
	bank = audio_bank
	virtual_clock = bool(load("res://sim/SaveGame.gd").deterministic)
	if virtual_clock:
		now_ms = func() -> int: return int(_vms)
		_rng.seed = 0x2d1b               # the random-volume roll, repeatable too
	if bank == null or not bank.loaded:
		return false
	# The voices send to the Options menu's SFX bus (0x895db4, Sound on/off).
	AudioOptions.ensure_buses()
	for i in range(MAX_VOICES):
		var p := AudioStreamPlayer.new()
		# One bus per voice, carrying a panner, so each instance can sit where
		# its emitter is — the engine's per-instance pan byte `+0x15`.
		var name := "SfxVoice%d" % i
		_ensure_voice_bus(name, AudioOptions.SFX_BUS)
		p.bus = name
		add_child(p)
		_voices.append(p)
		_voice_priority.append(-1)
		_voice_event.append(-1)
		_voice_start_ms.append(0)
		_voice_rec.append(null)
		_voice_vol.append(VOL_UNSET)      # a QMixer channel no SetVolume has reached
		_voice_mix.append(Vector2(1.0, 0.0))
		_vplaying.append(false)
		_vpos.append(0.0)
		_voice_shift.append(0)
		_voice_loop.append(false)
	return true


# Is slot i sounding — the audio thread's answer, or the virtual clock's.
func _playing(i: int) -> bool:
	if virtual_clock and i < _vplaying.size():
		return _vplaying[i]
	return _voices[i].playing


func _play(i: int, from := 0.0) -> void:
	_voices[i].stream_paused = false     # a start under the pause sounds (pause_voices)
	_voices[i].play(from)
	if i < _vplaying.size():
		_vplaying[i] = true
		_vpos[i] = from


func _stop(i: int) -> void:
	_voices[i].stop()
	if i < _vplaying.size():
		_vplaying[i] = false


func _position(i: int) -> float:
	if virtual_clock and i < _vpos.size():
		return _vpos[i]
	return _voices[i].get_playback_position()


func _advance_virtual(delta: float) -> void:
	_vms += delta * 1000.0
	for i in range(_vplaying.size()):
		if not _vplaying[i]:
			continue
		var st = _voices[i].stream
		if st == null:
			_vplaying[i] = false
			continue
		_vpos[i] += delta * _voices[i].pitch_scale
		var looped: bool = st is AudioStreamWAV and (st as AudioStreamWAV).loop_mode != AudioStreamWAV.LOOP_DISABLED
		var length: float = st.get_length()
		if looped and length > 0.0:
			_vpos[i] = fmod(_vpos[i], length)
		elif _vpos[i] >= length:
			_vplaying[i] = false
			_voices[i].stop()


# 0x004183b0, the positional update of one sound instance. DECODED (popTB):
#
#   d    = squared distance, emitter to LISTENER, in world units
#          (the listener is the camera position pushed 0x1000 units back
#          along the view bearing, FUN_004d4b20(..., -0x1000))
#   d > 0x9000000 (12288 units, 24 cells)  -> silent, the instance stops
#   f    = (0x9000000 - d) / 0x900                 ; 0 .. 0x10000
#   +0x28 = (f * 127) >> 16                        ; what QMixer hears
#   a    = (bearing_to_emitter - (view_bearing + 0x200)) & 0x7ff
#   pan  = a < 0x400 ? a >> 3 : (0x7ff - a) >> 3   ; 0..127, 64 = centre
#
# `f` is NOT the volume a positional effect starts at: that is its TABLE
# volume, and +0x28 reaches QMixer as a RANGE, (127 - att) << 4, which QMixer
# rolls off as 1/d past one unit (audio/SoundLaw.gd). The exe's own
# `(vol * f) >> 16` (+0x16) is sent only by each RE-TRIGGER of a 0x40 loop
# (0x48c440). (A global sound's +0x16 is its table volume, 0x48a47f.)
#
# Returns [gain 0..1, pan -1..1], or [] for out of range: `gain` is QMixer's
# distance gain for that range and `pan` the byte as (pan - 64) / 64. `rel` is
# the emitter's bearing RELATIVE to the view, 0x7ff to a turn, measured in the
# caller's own frame — only the relative angle reaches the arithmetic (the
# engine's atan FUN_00586074 convention is closed, idle_movement.md §13).
# Event 0x19 on the LOCAL player's own shaman is never dropped (0x48b195..
# 0x48b1c1): when the emitter is `player[[0x89c6f0]].shaman` (+0x89da65) and
# d > 0x9000000, d becomes 0x6c00000 (9216 units) before the falloff; inside
# hearing d is untouched. The start (0x48a505, flag 0) and the per-frame
# update (0x48aaa8) both run it. `keep` is that test, answered by the caller.
const HEARING_SQ := 0x9000000
const HEARING_DIV := 0x900
const OWN_SHAMAN_EVENT := 0x19
const OWN_SHAMAN_FAR_D2 := 0x6c00000


static func attenuation(d2: int, rel: int, keep := false) -> Array:
	if keep and d2 > HEARING_SQ:
		d2 = OWN_SHAMAN_FAR_D2
	if d2 > HEARING_SQ:
		return []
	var att := SoundLaw.att127(d2)
	var a: int = (rel - 0x200) & 0x7ff
	var pan: int = (a >> 3) if a < 0x400 else ((0x7ff - a) >> 3)
	var f: int = (HEARING_SQ - d2) / HEARING_DIV
	return [SoundLaw.distance_gain(SoundLaw.range_units(att)), (float(pan) - 64.0) / 64.0, f]


# Seconds in the sample play_event last picked.
var last_length := 0.0
# The record that owns each voice slot (null = fire-and-forget).
var _voice_rec: Array = []


# True if the event was accepted. False means the event has no sample in retail
# (23 of the 229 rows are like that), the table is missing, no voice could be
# won, or the gain is zero (out of earshot: the engine attaches nothing).
# `locate` (optional): Callable() -> Vector2 grid position of the emitter,
# polled every pass to re-derive volume and pan.
func play_event(id: int, gain := 1.0, pan := 0.0, emitter = null,
		call_flags := 0, locate := Callable(), orbit := false) -> bool:
	if bank == null or _voices.is_empty():
		return false
	if overview and overview_refuses(id, emitter != null):
		_trace_refusal(id, "overview")
		return false
	if gain <= 0.0 and not (call_flags & FLAG_GLOBAL):
		return false
	if emitter != null and id >= VOICE_FIRST and id <= VOICE_LAST and voice_blocked(emitter):
		debounced += 1
		return false
	if emitter == null and not orbit \
			and not (call_flags & (FLAG_LOOP | FLAG_RETRIGGER | FLAG_AMBIENT)):
		return _start_event(id, gain, pan, null, call_flags) >= 0
	if not bank.has_event_id(id) or not bank.event_can_play(id):
		return false
	var gate: int = bank.event_frame_gate(id)
	if emitter != null and (call_flags & FLAG_CANCEL_ON_ANIM):
		# OURS: a stroke that restarts without the pose ever changing (the same
		# call, same event, same animation) must not stack a SECOND repeating
		# chain beside the one already looping -- it would double every chop.
		for r in _recs:
			if r["emitter"] == emitter and int(r["id"]) == id \
					and (int(r["flags"]) & FLAG_CANCEL_ON_ANIM) \
					and int(r["anim"]) == int(emitter.anim_id()):
				return true
	var rec := {"id": id, "gain": gain, "pan": pan, "emitter": emitter,
		"flags": call_flags, "gate": gate, "slot": -1, "locate": locate,
		"anim": int(emitter.anim_id()) if emitter != null \
			and (call_flags & FLAG_CANCEL_ON_ANIM) else 0,
		"need_leave": false, "has_em": emitter != null}
	if orbit:
		rec["orbit"] = _orbit_new()
	if emitter == null or gate == -1:
		# Ungated: starts now. The record is kept (the emitter now "has a sound").
		var slot := _start_event(id, gain, pan, rec, call_flags)
		if slot < 0:
			return false
		_recs.append(rec)
		return true
	_recs.append(rec)
	if pending_count() > MAX_PENDING:
		for r in _recs:
			if int(r["slot"]) < 0:
				_recs.erase(r)
				break
	return true


# FUN_0048a050's per-thing block (0x48a28f..0x48a2d0): some live sound with an
# id >= 0x74 already belongs to this thing.
func voice_blocked(emitter) -> bool:
	for r in _recs:
		if r["emitter"] == emitter and int(r["id"]) >= VOICE_FIRST:
			return true
	return false


# FUN_0048abb0's same-event test: a LIVE instance of `id` began < 250 ms ago.
func debounce_blocks(id: int) -> bool:
	var t: int = now_ms.call()
	for i in range(_voices.size()):
		if _voice_event[i] == id and _playing(i) \
				and t - _voice_start_ms[i] < DEBOUNCE_MS:
			return true
	return false


# Count of instances still waiting for their frame.
func pending_count() -> int:
	var n := 0
	for r in _recs:
		if int(r["slot"]) < 0:
			n += 1
	return n


# The engine's `thing[+0x10] & 0x10`: some sound naming this emitter is pending,
# re-armed or playing. Cleared only when the last one is freed (0x48ad50).
func has_sound(emitter) -> bool:
	for r in _recs:
		if r["emitter"] == emitter:
			return true
	return false


# 0x48a770(event, thing): stop every instance of `id` on `emitter`.
func stop_event(id: int, emitter = null) -> void:
	for r in _recs.duplicate():
		if int(r["id"]) == id and (emitter == null or r["emitter"] == emitter):
			_free_rec(r, true)


func _free_rec(rec: Dictionary, stop_voice: bool) -> void:
	var s: int = int(rec["slot"])
	if s >= 0 and s < _voice_rec.size() and _voice_rec[s] == rec:
		_voice_rec[s] = null
		if stop_voice:
			_stop(s)
	rec["slot"] = -1
	_recs.erase(rec)


func _process(delta: float) -> void:
	if virtual_clock and not voices_paused:
		_advance_virtual(delta)
	_draw_acc = minf(_draw_acc + delta * DRAW_HZ, 4.0)
	while _draw_acc >= 1.0:
		_draw_acc -= 1.0
		overview_frame()                 # 0x489770 ...
		_orbit_pass()                    # ... then 0x48a900's orbit steps
	pump_pending()
	step_fades(delta)


# --- Pause / resume (0x48b4b0 / 0x48b4e0) --------------------------------------
#
# FUN_00479f00's paused branch calls 0x48b4b0, which walks the live sound-node
# list [0x89ce6d] and sends each voice the sound manager's control
# (vtable +0x10, 0x56d4d0) with (handle, 2, 6): kind 2 -> 0x56d530, flag 4 ->
# that voice's channel -> the QMixer driver's vtable +0x20 (0x56fa20) =
# QSWaveMixPauseChannel(h, channel, 0). The clear branch calls 0x48b4e0, one
# control (0, 3, 5): kind 3 -> 0x56d610, flags 1|4 -> re-send every in-use
# channel's parameters (0x56db50), then the driver's +0x30 (0x56faf0) =
# QSWaveMixRestartChannel(h, 0, QMIX_ALL). DECODED (docs/engine/decodes/
# pause_key.md 3). QMixer.dll itself, run in Unicorn (oracle qmixer_pause):
# a paused channel is silent and holds its place, and RestartChannel resumes
# it from the frame it stopped on — stream_paused, exactly. Only effect
# voices: the score is not in that list, so the music plays on.
var voices_paused := false
var pause_calls := 0          # tests


func pause_voices(on: bool) -> void:
	voices_paused = on
	pause_calls += 1
	for p in _voices:
		p.stream_paused = on


# --- Silence (0x48b450 -> 0x48b010) -------------------------------------------
#
# "Silence every live sound voice", called with arg 1 from seven sites (save,
# level end, menu entry ...; docs/formats/save-game.md section 6). Per node:
#   - a request not yet started is CANCELLED (flag 8 -> 0x20);
#   - HIGH quality: not already fading -> a FADE-OUT over 0x1400 bytes (2560
#     mono samples, 0.116 s at 22050 Hz, linear 1 -> 0) and then stop;
#   - LOW quality: a LOOPING sound gets its loop count set to 1 (it finishes
#     the pass it is in); a re-triggering one (0x40) is just marked so it never
#     re-triggers; everything else is cut.
const FADE_OUT_SECONDS := 2560.0 / 22050.0
# slot -> seconds of fade left (High quality only).
var _fade_left := {}
var _fade_from := {}     # slot -> volume_db when the fade began
var silenced := 0        # calls to silence_all (tests / harness read it)


func silence_all(hq: bool) -> void:
	silenced += 1
	for rec in _recs.duplicate():
		if int(rec["slot"]) < 0:
			_free_rec(rec, false)               # cancelled before it sounds
	for i in range(_voices.size()):
		if _playing(i):
			_silence_slot(i, hq)


# FUN_0048b010(inst, 1) on one playing voice.
func _silence_slot(i: int, hq: bool) -> void:
	var p := _voices[i]
	var rec = _voice_rec[i]
	var fl: int = int(rec["flags"]) if rec != null else 0
	if hq:
		if not _fade_left.has(i):
			_fade_left[i] = FADE_OUT_SECONDS
			_fade_from[i] = p.volume_db
		if rec != null:
			_recs.erase(rec)                # no re-arm, no re-trigger
			_voice_rec[i] = null
		return
	if fl & FLAG_LOOP:
		# Loop count := 1: play out the current pass, then end. The stream
		# is a per-start duplicate (_start_event), so this reaches only it.
		(p.stream as AudioStreamWAV).loop_mode = AudioStreamWAV.LOOP_DISABLED
		if rec != null:
			_recs.erase(rec)
			_voice_rec[i] = null
	elif fl & FLAG_RETRIGGER:
		if rec != null:
			_recs.erase(rec)                # marked |= 0x80: finishes, never repeats
			_voice_rec[i] = null
	else:
		if rec != null:
			_free_rec(rec, true)
		else:
			_stop(i)


# Seconds of fade-out left on a slot, or -1 (tests read it back).
func fade_left(slot: int) -> float:
	return float(_fade_left.get(slot, -1.0))


func step_fades(delta: float) -> void:
	for i in _fade_left.keys():
		var left: float = float(_fade_left[i]) - delta
		var p := _voices[i]
		if left <= 0.0 or not _playing(i):
			_stop(i)
			p.volume_db = float(_fade_from[i])
			_fade_left.erase(i)
			_fade_from.erase(i)
			continue
		_fade_left[i] = left
		p.volume_db = float(_fade_from[i]) + linear_to_db(maxf(left / FADE_OUT_SECONDS, 1e-4))


# One pass of 0x48a900 over every instance. Public so a test can step it.
func pump_pending() -> void:
	if _recs.is_empty():
		return
	for rec in _recs.duplicate():
		if not _recs.has(rec):
			continue
		var em = rec["emitter"]
		# NB a FREED object compares == null in GDScript, so "has an emitter" is
		# recorded at the call, never re-derived from `em`.
		var has_em: bool = bool(rec["has_em"])
		var alive: bool = not has_em or is_instance_valid(em)
		var slot: int = int(rec["slot"])
		if slot < 0:
			# PENDING (or re-armed).
			if not alive:
				_free_rec(rec, false)                    # DROP, 0x48a9b6
				continue
			var fl: int = int(rec["flags"])
			if (fl & FLAG_CANCEL_ON_ANIM) and int(em.anim_id()) != int(rec["anim"]):
				_free_rec(rec, false)                    # animation changed
				continue
			var gate: int = int(rec["gate"])
			if has_em and gate != -1:
				var fr: int = int(em.current_frame())
				if bool(rec["need_leave"]):
					if fr != gate:
						rec["need_leave"] = false
					continue
				if fr != gate:
					continue
			if _start_event(int(rec["id"]), float(rec["gain"]), float(rec["pan"]),
					rec, fl) < 0:
				_free_rec(rec, false)                    # no voice could be won
			continue
		# STARTED.
		if _playing(slot):
			if not alive and (int(rec["flags"]) & (FLAG_LOOP | FLAG_RETRIGGER)):
				_free_rec(rec, true)                     # 0x48ab27: loops stop
				continue
			_track(rec)                                  # 0x48b100
			continue
		# The sample ended (0x48c080).
		var f2: int = int(rec["flags"])
		_voice_rec[slot] = null
		rec["slot"] = -1
		if (f2 & FLAG_RETRIGGER) and alive:
			# The re-trigger (0x48c440) starts the next round at the ATTENUATED
			# volume +0x16 = (table volume * f) >> 16 (0x48b20e), not the table
			# volume the first round had, and not at all once that reaches 0 —
			# on top of QMixer's own roll-off from the range.
			var v2: int = (bank.event_volume(int(rec["id"])) * int(rec.get("f", 0x10000))) >> 16
			if (f2 & FLAG_GLOBAL):
				v2 = bank.event_volume(int(rec["id"]))
			if v2 <= 0 or _start_event(int(rec["id"]), float(rec["gain"]), float(rec["pan"]),
					rec, f2, v2) < 0:
				_free_rec(rec, false)
			continue
		if (f2 & FLAG_CANCEL_ON_ANIM) and alive and has_em \
				and int(em.anim_id()) == int(rec["anim"]):
			# RE-ARM, 0x48a9d9..0x48aa3f: wait for the gate frame again, and
			# not on the very frame it just fired on.
			var g2: int = int(rec["gate"])
			rec["need_leave"] = g2 != -1 and int(em.current_frame()) == g2
			continue
		_free_rec(rec, false)


# Re-derive volume and pan from the emitter's current position (0x48b100).
func _track(rec: Dictionary) -> void:
	if int(rec["flags"]) & FLAG_AMBIENT:
		# 0x48aa86 -> FUN_004895c0(inst, 1): the bed's volume, re-sent.
		var slot: int = int(rec["slot"])
		var v := bed_byte(int(rec["id"]))
		if v >= 0 and v != _voice_vol[slot]:
			_voice_vol[slot] = v
			_apply_mix(slot, _voice_mix[slot].x, 0.0)
		return
	if int(rec["flags"]) & FLAG_GLOBAL:
		return
	var loc: Callable = rec["locate"]
	if not loc.is_valid() or not listener.is_valid():
		return
	var v: Vector2 = loc.call()
	var gp: Array = listener.call(v.x, v.y)
	if gp.is_empty():
		_free_rec(rec, true)                             # past 12288 units: stopped
		return
	rec["gain"] = float(gp[0])
	rec["pan"] = float(gp[1])
	if gp.size() > 2:
		rec["f"] = int(gp[2])
	if rec.has("orbit"):
		return                           # 0x48aab4: the orbit replaces the polar send
	_apply_mix(int(rec["slot"]), float(gp[0]), float(gp[1]))


# The panner effect's current pan on a slot (tests read it back). This is
# Godot's pan, the one that realises QMixer's per-ear pair; the engine's pan
# byte is `slot_engine_mix(slot).y`.
func slot_pan(slot: int) -> float:
	var pn := _panner(_voices[slot].bus)
	return pn.pan if pn != null else 0.0


# The voice bus's panner (after the mono fold).
func _panner(bus: String) -> AudioEffectPanner:
	var bi := AudioServer.get_bus_index(bus)
	if bi < 0:
		return null
	for k in range(AudioServer.get_bus_effect_count(bi)):
		var fx = AudioServer.get_bus_effect(bi, k)
		if fx is AudioEffectPanner:
			return fx
	return null


# A STEREO effect sample is folded to mono, (L + R) / 2, before QMixer places
# it (probed; sdt-audio.md "QMixer's half"). Godot's StereoEnhance with
# pan_pullout 0 computes exactly that, `centre + (l - centre) * 0`, on both
# sides (and is the identity on a mono source), so each voice bus carries one
# ahead of its panner: the ambience beds and a few effects are stereo.
static func _ensure_voice_bus(name: String, send: String) -> void:
	var bi := AudioServer.get_bus_index(name)
	if bi < 0:
		AudioServer.add_bus()
		bi = AudioServer.bus_count - 1
		AudioServer.set_bus_name(bi, name)
		AudioServer.set_bus_send(bi, send)
	var has_fold := false
	var has_pan := false
	for k in range(AudioServer.get_bus_effect_count(bi)):
		var fx = AudioServer.get_bus_effect(bi, k)
		has_fold = has_fold or fx is AudioEffectStereoEnhance
		has_pan = has_pan or fx is AudioEffectPanner
	if not has_fold:
		var fold := AudioEffectStereoEnhance.new()
		fold.pan_pullout = 0.0
		fold.time_pullout_ms = 0.0
		fold.surround = 0.0
		AudioServer.add_bus_effect(bi, fold, 0)
	if not has_pan:
		AudioServer.add_bus_effect(bi, AudioEffectPanner.new())


# [distance gain, pan -1..1] last applied to a slot, in the engine's terms.
func slot_engine_mix(slot: int) -> Vector2:
	return _voice_mix[slot]


# [left, right] amplitude a slot is playing at (before the SFX bus): what the
# player's volume and panner come back out as for a mono sample.
func slot_ear(slot: int) -> Vector2:
	return SoundLaw.panner_out(_voices[slot].volume_db - MASTER_DB, slot_pan(slot))


# QMixer's per-ear gain for the slot's start volume, its distance gain and pan
# (audio/SoundLaw.gd), played as a volume and a panner setting that give
# exactly that pair on a mono sample.
func _apply_mix(slot: int, gain: float, pan: float) -> void:
	var p := _voices[slot]
	_voice_mix[slot] = Vector2(gain, pan)
	var vol := _chan_amp(slot)
	var ear := SoundLaw.ear_at(vol, SoundLaw.pan_byte_of(pan), maxf(gain, 0.0))
	_apply_ear(slot, ear)


# Play a [left, right] amplitude pair on a slot (volume + panner).
func _apply_ear(slot: int, ear: Vector2) -> void:
	var p := _voices[slot]
	var mix := SoundLaw.player_mix(ear)
	p.volume_db = MASTER_DB + mix.x
	var pn := _panner(p.bus)
	if pn != null:
		pn.pan = clampf(mix.y, -1.0, 1.0)


# The QMixer distance gain a FLAG_GLOBAL start plays at: the range byte is
# 0x78 (0x48a411), or BED_ATT for an ambient bed (see _start_event).
static func global_start_gain(call_flags: int) -> float:
	var att: int = BED_ATT if (call_flags & FLAG_AMBIENT) else SoundLaw.GLOBAL_ATT
	return SoundLaw.distance_gain(SoundLaw.range_units(att))


# Returns the voice slot it started on, or -1. `vol` overrides the start
# volume byte (a re-trigger's attenuated +0x16); -1 = the event table's.
func _start_event(id: int, gain: float, pan: float, rec = null, call_flags := 0,
		vol := -1) -> int:
	if gain <= 0.0 and not (call_flags & FLAG_GLOBAL):
		return -1
	var s: AudioStreamWAV = bank.stream_for_event(id)
	if s == null:
		return -1
	if call_flags & FLAG_GLOBAL:
		# A global start sends range (127 - 0x78) << 4 = 112 (0x48a411 ->
		# 0x48bfc6), inside QMixer's min distance: gain 1. An AMBIENT start
		# (flags 5) jumps past that store (0x48a400), so the same send turns
		# whatever the node's +0x28 holds into the range. DECODED
		# (docs/formats/sdt-audio.md "The bed's range byte"; oracle
		# bed_range): the node is malloc(0x2a) from the CRT's small-block
		# heap, next-fit and never cleared, so the byte is the last write to
		# that address by ANY earlier small block (0 on a page never used) —
		# heap history, not game state, and no reproducible value exists.
		# Every byte 107..255 gives QMixer gain 1 exactly (128..255 send a
		# NEGATIVE range, which QMixer also treats as inside min distance);
		# 0..106 attenuate down to 1/6.2. BED_ATT picks the full-gain class,
		# the one every global start's 0x78 already lies in.
		gain = global_start_gain(call_flags)
		pan = 0.0
	if call_flags & FLAG_LOOP:
		s = s.duplicate()
		s.loop_mode = AudioStreamWAV.LOOP_FORWARD
		s.loop_begin = 0
		s.loop_end = int(s.get_length() * float(s.mix_rate))
	if debounce_blocks(id):
		debounced += 1
		_trace_refusal(id, "debounced")
		return -1
	last_length = s.get_length()
	var pri: int = bank.event_priority(id)
	var shift := 0 if (call_flags & FLAG_GLOBAL) else att_shift(gain)
	var slot := _claim_voice(pri, id, shift)
	if slot < 0:
		_trace_refusal(id, "no voice (priority %d)" % pri)
		return -1
	if _voice_rec[slot] != null:
		_free_rec(_voice_rec[slot], false)               # stolen
	var p := _voices[slot]
	_fade_left.erase(slot)               # a stolen, fading voice is a new sound
	_fade_from.erase(slot)
	_voice_priority[slot] = pri
	_voice_event[slot] = id
	_voice_start_ms[slot] = now_ms.call()
	_voice_shift[slot] = shift
	_voice_loop[slot] = (call_flags & (FLAG_LOOP | FLAG_RETRIGGER)) != 0
	p.stream = s
	p.pitch_scale = bank.event_pitch_scale(id)
	p.process_mode = Node.PROCESS_MODE_ALWAYS if (call_flags & FLAG_PAUSED_OK) \
		else Node.PROCESS_MODE_INHERIT
	if vol < 0:
		vol = bank.event_volume(id)
		if call_flags & FLAG_AMBIENT:
			vol = bed_byte(id)           # FUN_004895c0(inst, 0), 0x48a3fb
			if vol < 0:
				# Refused (0x56feb0 returns before QSWaveMixSetVolume): the QMixer
				# channel keeps the last volume set on it — ConfigureChannel and
				# PlayEx do not reset it, and a channel never given one plays at
				# QMixer's default 10000 (oracle qmixer_pause). The slot stands
				# for the driver's channel.
				vol = _voice_vol[slot]
		elif (call_flags & FLAG_GLOBAL) and RANDOM_VOLUME_EVENTS.has(id) and vol > 0:
			# 0x48a42f / 0x48a48b: `rng % table volume` on the SOUND RNG; the
			# four ground beds draw once more for a pan byte nobody hears.
			vol = snd_rng() % vol
			if id != SPACE_AMB:
				snd_rng()
	_voice_vol[slot] = vol
	_apply_mix(slot, gain, pan)
	if trace and rec != null and rec["emitter"] != null:
		var em = rec["emitter"]
		print("SFX_START who=%d event=%d slot=%d flags=0x%x frame=%d anim=%d len=%.2f pending=%d tick=%s" % [
			em.get_instance_id() % 10000, id, slot, call_flags,
			int(em.current_frame()) if em.has_method("current_frame") else -1,
			int(em.anim_id()) if em.has_method("anim_id") else -1,
			s.get_length(), pending_count(),
			str(trace_tick.call()) if trace_tick.is_valid() else "-"])
	_voice_rec[slot] = rec
	if rec != null:
		rec["slot"] = slot
		if rec.has("orbit"):
			_orbit_frame(rec)            # the start sends the first point, 0x48af82
	start_count += 1
	if trace:
		print("SFX_EVENT id=%d slot=%d gain=%.2f flags=0x%x emitter=%s tick=%s" % [id, slot, gain,
			call_flags, "yes" if rec != null and rec["emitter"] != null else "no",
			str(trace_tick.call()) if trace_tick.is_valid() else "-"])
	_play(slot)
	return slot


# `--sfx-trace`: why an event did not start (a sound you cannot hear from here
# has to be read off the log - CLAUDE.md "Audio cannot be verified from here").
func _trace_refusal(id: int, why: String) -> void:
	if trace:
		print("SFX_REFUSED id=%d %s tick=%s" % [id, why,
			str(trace_tick.call()) if trace_tick.is_valid() else "-"])


# FUN_0048abb0, the allocator (DECODED 2026-10-24). Below ten instances a new
# one is made. At ten, every live instance is scored
#     s = priority << 8
#     s >>= (127 - att) >> 4        positional and attached to a thing only
#     s <<= 10
#     s >>= live count of its event, DOUBLED for a loop (flags & 0x42)
# (0x48abfc..0x48ac4f), the lowest kept (`ja`: a tie goes to the later one in
# the newest-first list, i.e. the OLDER sound); the newcomer is scored the same
# way from its own d2 and its event's live count before it is counted
# (0x48aca9..0x48acf7, no loop doubling) and steals only if it is not below
# (`jb` refuses). So a loop that is already playing is cheap to replace, and a
# second copy of a sound is worth half the first. Ours scores VOICES (an
# instance waiting for its gate frame holds none here), and takes `att` from
# the start's distance gain: QMixer's 1/r inverted, (127 - att) = 32767 /
# (1600 g) — exact below g = 1, and 0 at g = 1 where the engine's shift is
# 0 or 1 (att 107..127).
var _voice_shift: Array[int] = []
var _voice_loop: Array[bool] = []


static func att_shift(gain: float) -> int:
	if gain >= 1.0:
		return 0
	var span := int(32767.0 / (1600.0 * maxf(gain, 1e-6)))
	return clampi(span, 0, 127) >> 4


func steal_score(priority: int, shift: int, live: int, loop: bool) -> int:
	var sc: int = ((priority << 8) >> shift) << 10
	return sc >> (2 * live if loop else live)


func _claim_voice(priority: int, id := -1, shift := 0) -> int:
	var worst := -1
	var worst_sc := 0x3fc0000
	var worst_t := 0
	for i in range(_voices.size()):
		if not _playing(i):
			return i
		var sc := steal_score(_voice_priority[i], _voice_shift[i] if i < _voice_shift.size() else 0,
			live_count(_voice_event[i]), _voice_loop[i] if i < _voice_loop.size() else false)
		if worst < 0 or sc < worst_sc or (sc == worst_sc and _voice_start_ms[i] <= worst_t):
			worst = i
			worst_sc = sc
			worst_t = _voice_start_ms[i]
	var mine := steal_score(priority, shift, live_count(id) if id >= 0 else 0, false)
	return worst if worst >= 0 and mine >= worst_sc else -1


# --- Saved games (sim/SaveGame.gd) ---------------------------------------------
#
# The sound records are GAME state, not just audio: `has_sound` and
# `voice_blocked` gate the sim (a wild man's drink sound, a worker's chop, the
# one-sound-per-thing guard), and whether a record is still alive depends on
# its voice still playing. So a save carries the records (sim/SaveState.gd
# writes this node's variables) and, per voice slot, what was playing and how
# far in; a load restarts each voice at that point, so the gate sees the same
# sounds end on the same frames. (The original keeps its sound node list
# outside the snapshot, 0x89ce6d < 0x89d178, and starts a load silent: OURS.)
var saved_voices: Array = []


func prepare_save() -> void:
	saved_voices = []
	for i in range(_voices.size()):
		var p := _voices[i]
		var st = p.stream
		var v := {"playing": _playing(i)}
		if _playing(i) and st != null:
			v["event"] = _voice_event[i]
			v["name"] = String(st.get_meta("sfx_name", ""))
			v["loop"] = (st is AudioStreamWAV) and (st as AudioStreamWAV).loop_mode != AudioStreamWAV.LOOP_DISABLED
			v["pos"] = _position(i)
			v["pitch"] = p.pitch_scale
			v["db"] = p.volume_db
			v["always"] = p.process_mode == Node.PROCESS_MODE_ALWAYS
		saved_voices.append(v)


func finish_load() -> void:
	for i in range(mini(saved_voices.size(), _voices.size())):
		var v: Dictionary = saved_voices[i]
		var p := _voices[i]
		_stop(i)
		if not bool(v.get("playing", false)) or bank == null:
			continue
		var nm := String(v.get("name", ""))
		var s: AudioStreamWAV = bank.sfx_stream(nm) if nm != "" else bank.stream_for_event(int(v.get("event", -1)))
		if s == null:
			continue
		if bool(v.get("loop", false)):
			s = s.duplicate()
			s.loop_mode = AudioStreamWAV.LOOP_FORWARD
			s.loop_begin = 0
			s.loop_end = int(s.get_length() * float(s.mix_rate))
		p.stream = s
		p.pitch_scale = float(v.get("pitch", 1.0))
		p.volume_db = float(v.get("db", 0.0))
		p.process_mode = Node.PROCESS_MODE_ALWAYS if bool(v.get("always", false)) \
			else Node.PROCESS_MODE_INHERIT
		_apply_mix(i, _voice_mix[i].x, _voice_mix[i].y)
		if p.volume_db != float(v.get("db", 0.0)):
			p.volume_db = float(v.get("db", 0.0))  # mid-fade: the fade's own level
		_play(i, float(v.get("pos", 0.0)))
	saved_voices = []


func stop_all() -> void:
	_fade_left.clear()
	_fade_from.clear()
	_recs.clear()
	for i in range(_voice_rec.size()):
		_voice_rec[i] = null
	for i in range(_voices.size()):
		_stop(i)
	for i in range(_voice_priority.size()):
		_voice_priority[i] = -1
		_voice_event[i] = -1


func describe() -> String:
	var live := 0
	for p in _voices:
		if p.playing:
			live += 1
	return "voices=%d/%d live=%d" % [_voices.size(), MAX_VOICES, live]
