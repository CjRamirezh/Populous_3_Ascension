extends RefCounted
#
# What the planet overview does to sound, DECODED 2026-10-24
# (docs/formats/sdt-audio.md "The planet overview and the score"):
#   - entering fades the score out over 1.74 s and ENDS it (0x48b8d0); the bed
#     does not keep running underneath;
#   - while it is up nothing restarts the score (main loop 0x4a4ac0), world
#     sounds are refused (play_event 0x48a050 at 0x48a0cf) and a space whoosh,
#     event 0x54, starts one drawn frame in 128 (0x489770 -> 0x4899d9);
#   - leaving builds a NEW score (0x48b500): beds and drum bank re-drawn, from
#     the start, faded in. A start that lands mid-fade waits for the fade.
# `run` is the pure half; `run_live` needs a live tree.

const AudioBank = preload("res://audio/AudioBank.gd")
const Music = preload("res://audio/MusicDirector.gd")
const SfxPlayer = preload("res://audio/SfxPlayer.gd")

const EVENTS := 229


func _bank():
	if not FileAccess.file_exists("res://gamedata/audio.json"):
		return null
	var b = AudioBank.new()
	if not b.load_manifest():
		return null
	return b


func run(t) -> void:
	print("\n[overview audio: refusal table, fade law]")
	# The play_event table, as bytes: 0x48a5e0[e - 0x1c] picks a jump-table
	# entry; rows 0..3 (events 0x1c, 0x50, 0xc2, 0xc6) jump to the refusal at
	# 0x48a5b8, row 4 (the other 167) to the thing test at 0x48a100.
	var refused_global: Array = []
	var allowed_thing := 0
	for e in range(EVENTS):
		if SfxPlayer.overview_refuses(e, false):
			refused_global.append(e)
		if not SfxPlayer.overview_refuses(e, true):
			allowed_thing += 1
	t.eq(refused_global, [28, 80, 194, 198],
		"overview: exactly the four world ambience beds are refused without a thing")
	t.eq(allowed_thing, 0, "overview: every event that names a thing is refused")
	t.check(SfxPlayer.RANDOM_VOLUME_EVENTS.has(SfxPlayer.SPACE_AMB),
		"the space whoosh starts at rng % table volume (0x48a42f)")
	# The stop's fade (filter 0x5739f0): linear 1 -> 0 over 0x25800 bytes of
	# 22050 Hz stereo 16-bit, the same length as the start's fade-in.
	t.close(Music.FADE_OUT_SECONDS, 153600.0 / 88200.0, 1e-9, "stop fade = 0x25800 bytes = 1.74 s")
	t.close(Music.fade_out_gain(0.0), 1.0, 1e-9, "fade-out starts at full gain")
	t.close(Music.fade_out_gain(Music.FADE_OUT_SECONDS * 0.25), 0.75, 1e-9, "...linear")
	t.close(Music.fade_out_gain(Music.FADE_OUT_SECONDS), 0.0, 1e-9, "...to silence")
	_fade_oracle(t)
	# Reachability: the toggle is what drives all of the above.
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var enter := src.substr(src.find("func _enter_overview("), 2000)
	var leave := src.substr(src.find("func _exit_overview("), 600)
	t.check(enter.contains("_overview_audio(true)"), "entering the overview runs its audio")
	t.check(leave.contains("_overview_audio(false)"), "leaving the overview runs its audio")
	var hook := src.substr(src.find("func _overview_audio("), 600)
	t.check(hook.contains("fade_out()") and hook.contains("start_score()")
		and hook.contains("silence_all(") and hook.contains(".overview = on"),
		"...fade out / new score / silence effects / refuse world sounds")
	var b = _bank()
	if b == null:
		t.skipped += 1
		print("  SKIP: no converted audio")
		return
	t.check(b.has_event_id(SfxPlayer.SPACE_AMB) and b.event_samples(SfxPlayer.SPACE_AMB).size() == 7,
		"event 0x54 resolves to the seven amb_spc samples")
	# Every start re-draws bed and bank: 40 draws reach more than one of each,
	# never the title's bed 1.
	var m = Music.new()
	m.bank = b
	m._state = Music.STATE_GAME
	var beds := {}
	var banks := {}
	var title_bed: String = str(b.drone_keys()[0])
	for i in range(40):
		m._pick_score()
		beds[m._drone_key] = true
		banks[m._drum_role] = true
	t.check(beds.size() >= 2 and not beds.has(title_bed),
		"a restart re-draws the bed from 2..5 (%d distinct in 40)" % beds.size())
	t.check(banks.size() >= 2, "a restart re-draws the drum bank (%d distinct in 40)" % banks.size())
	m.free()


# gamedata/oracle/music_fade.json: the exe's own stream graph, run in Unicorn
# in popTB.exe (the software build the retail 1.02 game runs) and D3DPopTB.exe,
# which the generator requires to agree sample for sample. One level start,
# then the overview's stop, on a constant bed sample.
func _fade_oracle(t) -> void:
	var path := "res://gamedata/oracle/music_fade.json"
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  SKIP: no %s (tools/oracle_cases.py)" % path)
		return
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	var bed := float(doc["bed"])
	var bps := 22050.0 * 2.0 * 2.0          # 16-bit stereo at 22050 Hz
	t.eq(doc["chain"], ["notifier (finished only)", "fade-in", "sequencer", "loop", "bed"],
		"oracle: a level's score is built WITH the fade-in (both builds)")
	t.eq(doc["chain_after_stop"], ["fade-out", "notifier (finished only)", "sequencer"],
		"oracle: the stop puts a fade-out on top; the fade-in has already left")
	# The engine sums its gain in float32 76800 times; it drifts a few LSB.
	var worst_in := 0.0
	for c in doc["fade_in"]:
		worst_in = maxf(worst_in, absf(float(c[1]) - bed * Music.fade_gain(float(c[0]) / bps)))
	t.check(worst_in <= 24.0, "oracle: our fade-in follows the engine's to %.0f / %.0f" % [worst_in, bed])
	var worst_out := 0.0
	for c in doc["fade_out"]:
		worst_out = maxf(worst_out, absf(float(c[1]) - bed * Music.fade_out_gain(float(c[0]) / bps)))
	t.check(worst_out <= 24.0, "oracle: our stop fade follows the engine's to %.0f / %.0f" % [worst_out, bed])
	var ends: Array = doc["ends"]
	t.check(ends.size() == 2 and int(ends[0][1]) == 1 and int(ends[1][1]) == 0
		and int(ends[1][2]) == 0, "oracle: the voice keeps one silent pull, then ENDS the stream")
	var events: Array = []
	for e in doc["log"]:
		events.append(str(e[0]) + ("" if e.size() < 2 else ":%d" % int(e[1])))
	t.eq(events, ["next:4660", "finished:4660", "bed destroyed"],
		"oracle: the end fires the finished callback (0x48c080 frees the score) and destroys the bed")
	t.eq(int(doc["released"]), 1, "oracle: nothing is left in the voice: not muted, gone")
	t.close(float(ends[1][0]) / bps, Music.FADE_OUT_SECONDS, 0.1,
		"oracle: the score is gone within a pull of our fade-out's end")


func run_live(t) -> void:
	print("\n[overview audio: score + sfx (live tree)]")
	var b = _bank()
	if b == null:
		t.skipped += 1
		print("  SKIP: no converted audio")
		return
	_score(t, b)
	_sfx(t, b)


func _score(t, b) -> void:
	var m = Music.new()
	t.root.add_child(m)
	t.check(m.setup(b), "director sets up")
	m.play()
	m.step(Music.FADE_IN_SECONDS + 0.1)
	t.check(m.alive and m._drone.playing, "a level's score is playing")
	t.close(m._drone.volume_db, 0.0, 1e-6, "...at full gain after the fade-in")
	m._cycle = 2
	m.level = Music.LEVEL_FIGHT
	m._was_fight = true
	var starts0: int = m.starts

	# --- Enter the overview: 0x48b8d0 -------------------------------------
	m.hold = true
	m.fade_out()
	m.step(Music.FADE_OUT_SECONDS * 0.5)
	t.check(m.alive and m._drone.playing, "half way through the stop the bed still sounds...")
	t.close(m._drone.volume_db, linear_to_db(0.5), 0.05, "...at half gain")
	t.check(not m.start_score(), "a start during the fade does nothing (the object still exists)")
	m.step(Music.FADE_OUT_SECONDS)
	t.check(not m.alive, "the fade ENDS the score: the music object is freed")
	t.check(not m._drone.playing and not m._drums.playing, "no music player is running")
	# The mid-fade start was a real call, but the overview is up: the main
	# loop's retry (0x4a4ac0) is gated on [0x89c6c1] != 2.
	for i in range(100):
		m.step(0.1)
	t.check(not m.alive and m.starts == starts0, "nothing restarts the score while the overview is up")

	# --- Leave: 0x48b500 ----------------------------------------------------
	m.hold = false
	t.check(m.start_score(), "leaving builds a score")
	t.eq(m.starts, starts0 + 1, "...one new score")
	t.check(m.alive and m._drone.playing, "the bed plays again")
	t.close(m._drone.volume_db, linear_to_db(1e-4), 0.01, "...from silence: the start's fade-in")
	t.check(m._drone.get_playback_position() < 0.5, "...from the top of the bed, not where the old one was")
	t.eq(m.level, Music.LEVEL_CALM, "the new object's level starts calm")
	t.check(not m._was_fight and not m._pending_calm, "...with the chooser's flags clear")
	t.eq(m._stem_index, 1, "...asking for the calm stem first, which zeroes the cycle (0x48c310)")
	t.eq(m._cycle, 0, "...so the four-stem cycle starts over")

	# --- A quick return: start lands mid-fade, the loop picks it up ----------
	m.step(Music.FADE_IN_SECONDS + 0.1)
	var s1: int = m.starts
	m.hold = true
	m.fade_out()
	m.step(0.5)
	m.hold = false
	t.check(not m.start_score(), "back within 1.74 s: the start is refused...")
	t.check(m.alive and m.fading_out(), "...and the old score keeps fading")
	m.step(Music.FADE_OUT_SECONDS)
	t.check(m.alive and m.starts == s1 + 1 and m._drone.playing,
		"...then, freed, a new score starts on its own (main loop 0x4a4ac0)")

	# --- Music off: leaving starts nothing ----------------------------------
	m.stop()
	t.check(not m.alive, "music off: no score")
	m.fade_out()
	t.check(not m.fading_out(), "stopping no score is a no-op")
	m.stop()
	t.root.remove_child(m)
	m.free()


func _sfx(t, b) -> void:
	var sp = SfxPlayer.new()
	t.root.add_child(sp)
	t.check(sp.setup(b), "sfx player sets up")
	var thing := Node.new()
	# Outside the overview a thing's sound and a bed both start.
	t.check(sp.play_event(28, 1.0, 0.0, null, SfxPlayer.FLAG_GLOBAL),
		"outside: the spot ambience starts")
	sp.stop_all()
	sp.overview = true
	t.check(not sp.play_event(28, 1.0, 0.0, null, SfxPlayer.FLAG_GLOBAL),
		"overview: the spot ambience is refused")
	t.check(not sp.play_event(80, 1.0, 0.0, null, SfxPlayer.FLAG_GLOBAL),
		"overview: the seagulls are refused")
	t.check(not sp.play_event(1, 1.0, 0.0, thing, 0), "overview: a thing's sound is refused")
	t.check(sp.play_event(SfxPlayer.SPACE_AMB, 1.0, 0.0, null, SfxPlayer.FLAG_GLOBAL),
		"overview: a thing-less sound still plays")
	sp.stop_all()
	# 0x489770: one roll per drawn frame, 1 in 128 starts event 0x54.
	b.sound_seed = 0x489770         # the rolls are on the SOUND RNG [0x89bc72]
	sp.high_quality = false         # no beds in this count
	sp.census = {"near": 1}         # land in view, no tree: no ground rolls start
	var clock := [0]
	sp.now_ms = func() -> int:
		clock[0] += 1000                # past every debounce window
		return clock[0]
	var n0: int = sp.start_count
	for i in range(1280):
		sp.overview_frame()
		sp.stop_all()               # free the voice so no start is refused for want of one
	var whooshes: int = sp.start_count - n0
	t.eq(sp.space_rolls, 1280, "one roll per drawn frame")
	t.check(whooshes >= 3 and whooshes <= 25,
		"about 1 frame in 128 starts the space whoosh (%d in 1280, expect ~10)" % whooshes)
	sp.overview = false
	n0 = sp.start_count
	for i in range(1280):
		sp.overview_frame()
	t.eq(sp.start_count - n0, 0, "no space whoosh on the ground")
	sp.stop_all()
	thing.free()
	t.root.remove_child(sp)
	sp.free()
