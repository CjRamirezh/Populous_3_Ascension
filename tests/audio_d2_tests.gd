extends RefCounted
#
# The audio / cheat-prompt rows of docs/decode-debt.md (D2), 2026-10-21:
#   1. the score: drum stem 1 is a REST, the drone is never ducked, 1.74 s
#      fade-in, the title has no drums            (audio/MusicDirector.gd)
#   2. the LOW-quality bank routing               (audio/AudioBank.gd)
#   3. silence-all-SFX, High fade / Low cut       (audio/SfxPlayer.gd)
#   4. the Tab+F11 cheat prompt                   (ui/CheatPrompt.gd)
# `run` is the pure half; `run_live` needs a live tree (players cannot play
# outside one) and is deferred by run_tests.gd.

const AudioBank = preload("res://audio/AudioBank.gd")
const Music = preload("res://audio/MusicDirector.gd")
const SfxPlayer = preload("res://audio/SfxPlayer.gd")
const CheatPrompt = preload("res://ui/CheatPrompt.gd")
const GameSpeed = preload("res://sim/GameSpeed.gd")

const ERODE := 169          # SND_EVENT_SP_ERODE, 1-based sample 2 -> erode
const ICESEA := 213         # SND_EVENT_ICESEA_AMB_LOOP: all six variants are rests in Low


func _bank():
	if not FileAccess.file_exists("res://gamedata/audio.json"):
		return null
	var b = AudioBank.new()
	if not b.load_manifest() or b.low_bank.is_empty():
		return null
	return b


func run(t) -> void:
	print("\n[audio D2: low bank, cheat prompt]")
	_cheat_prompt(t)
	var b = _bank()
	if b == null:
		t.skipped += 1
		print("  SKIP: no converted audio / low_bank")
		return
	_low_bank(t, b)
	_reachability(t)


# --- 4. the cheat prompt -------------------------------------------------------
func _press(p, code: int, uni := 0, mods := false) -> Dictionary:
	return p.key(code, true, uni, mods)


func _type(p, word: String) -> void:
	for ch in word:
		_press(p, ch.unicode_at(0) - 32 if ch >= "a" and ch <= "z" else ch.unicode_at(0), ch.unicode_at(0))


func _cheat_prompt(t) -> void:
	var p = CheatPrompt.new()
	t.check(not p.cheats and not p.open, "cheats start off, no prompt")
	# F11 alone does nothing: the callback 0x4ff420 wants the Tab latch.
	var r: Dictionary = _press(p, KEY_F11)
	t.check(not p.open and not bool(r["handled"]), "F11 without Tab opens nothing")
	# Tab held + F11 opens sub-mode 5 and clears the latch.
	_press(p, KEY_TAB)
	t.check(p.tab_held, "Tab press latches")
	r = _press(p, KEY_F11)
	t.check(p.open and bool(r["handled"]), "Tab + F11 opens the text entry")
	t.check(not p.tab_held, "...and clears the Tab latch (0x4ab333)")
	# A wrong word does nothing.
	_type(p, "hello")
	t.eq(p.text, "hello", "typed text accumulates")
	r = _press(p, KEY_ENTER)
	t.check(not p.cheats and not p.open and int(r["lang"]) == 0, "a wrong word enables nothing")
	# "byrne" -> cheat bit + lang 67.
	_press(p, KEY_TAB)
	_press(p, KEY_F11)
	_type(p, "byrne")
	r = _press(p, KEY_ENTER)
	t.check(p.cheats and int(r["lang"]) == 67, "\"byrne\" sets the cheat bit and shows lang 67")
	# Tab + F11 with cheats on clears them, lang 68, no prompt.
	p.key(KEY_TAB, false, 0, false)
	_press(p, KEY_TAB)
	r = _press(p, KEY_F11)
	t.check(not p.cheats and not p.open and int(r["lang"]) == 68,
		"Tab + F11 with cheats on clears them, lang 68, opens no prompt")
	# "swirl" also works; backspace edits; Escape cancels; 80-char cap.
	_press(p, KEY_TAB)
	_press(p, KEY_F11)
	_type(p, "swirlx")
	_press(p, KEY_BACKSPACE)
	r = _press(p, KEY_ENTER)
	t.check(p.cheats and int(r["lang"]) == 67, "\"swirl\" (after a backspace) enables too")
	_press(p, KEY_TAB)
	_press(p, KEY_F11)
	_press(p, KEY_TAB)
	_press(p, KEY_F11)
	p.cheats = false
	_press(p, KEY_TAB)
	_press(p, KEY_F11)
	_type(p, "swirl")
	_press(p, KEY_ESCAPE)
	t.check(not p.open and not p.cheats, "Escape cancels without submitting")
	_press(p, KEY_TAB)
	_press(p, KEY_F11)
	for i in range(100):
		_press(p, KEY_A, 97)
	t.eq(p.text.length(), 80, "the entry holds 80 characters")
	# While open it eats every key (the entry owns the keyboard).
	r = _press(p, KEY_SPACE, 32)
	t.check(bool(r["handled"]), "the open entry swallows keys")
	# With a modifier F11 is not the cheat key (row 0x5d5f08 wants no mods).
	var q = CheatPrompt.new()
	_press(q, KEY_TAB)
	_press(q, KEY_F11, 0, true)
	t.check(not q.open, "Shift+F11 does not open the prompt")
	# The effect it exists for: the speed range widens to 0..32.
	t.eq(GameSpeed.step(4, 8, false), GameSpeed.MAX, "no cheat: speed caps at 4")
	t.eq(GameSpeed.step(4, 8, true), 12, "cheat: speed goes past 4")
	t.eq(GameSpeed.step(30, 8, true), GameSpeed.MAX_CHEAT, "cheat: speed caps at 32")


# --- 2. the low-quality bank ---------------------------------------------------
func _low_bank(t, b) -> void:
	# High (default for the object): the Soundd2 entry.
	b.low_quality = false
	t.eq(str(b.entry_for("erode")["file"]), "audio/sfx/erode.wav", "High: erode is the Soundd2 sample")
	var hs = b.stream_for_event(ERODE)
	t.eq(hs.mix_rate, 22050, "High: erode plays at 22050 Hz")
	# Low: the same event resolves through low_bank[index].
	b.low_quality = true
	t.eq(str(b.entry_for("erode")["file"]), "audio/sfx_low/001_erode.wav",
		"Low: event 169 (erode, engine index 1) plays audio/sfx_low/001_erode.wav")
	var ls = b.stream_for_event(ERODE)
	t.check(ls != null and ls.mix_rate == 11025, "Low: erode plays the 11025 Hz decoded stream")
	# Every Soundd2 sample maps to the low row of the SAME name; rests play nothing.
	var bad := 0
	var rests := 0
	var fightnew_moved := 0
	for k in b.sfx:
		var e: Dictionary = b.sfx[k]
		var lo: Dictionary = b.entry_for(k)
		if str(e.get("bank", "")) == "Soundd2":
			var row: Dictionary = b.low_bank[int(e["index"])]
			if bool(row.get("rest", false)):
				rests += 1
				if not lo.is_empty() or b.sfx_stream(k) != null:
					bad += 1
			elif lo != row or str(row["high_key"]) != k:
				bad += 1
		elif lo != e:
			fightnew_moved += 1
	t.eq(bad, 0, "Low: every Soundd2 sample maps to its own low row (rests silent)")
	t.eq(rests, 39, "39 empty entries play nothing in Low")
	t.eq(fightnew_moved, 0, "POPfightnew samples are the same in both settings")
	# An event whose variants are all rests plays nothing in Low, plays in High.
	t.check(b.stream_for_event(ICESEA) == null, "Low: the all-rest ambience event has no stream")
	b.low_quality = false
	t.check(b.stream_for_event(ICESEA) != null, "High: the same event plays")
	# The four sustain loops keep their frames in the low header.
	b.low_quality = true
	var fire: AudioStreamWAV = b.sfx_stream_looped("fire")
	t.check(fire != null and fire.loop_end > fire.loop_begin and fire.mix_rate == 11025,
		"Low: fire loops on its own (half-rate) loop frames")
	b.low_quality = false


# --- reachability: a converted asset is not a used asset -------------------------
func _reachability(t) -> void:
	var main := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main.contains("audio.low_quality = not settings.sound_quality_high"),
		"Main sets the bank's quality from the Sound-quality option")
	t.check(main.contains("\"sound_quality_high\":"), "Main reacts when the option changes")
	t.check(main.contains("sfx_voices.silence_all(settings.sound_quality_high)"),
		"Main calls silence_all with the quality")
	t.check(main.contains("_silence_sfx()"), "silence occasions are wired")
	t.check(main.contains("cheat_prompt.key(") and main.contains("_cheat_key(event)"),
		"Main feeds keys to the cheat prompt")
	t.check(main.contains("cheats_on: bool :"), "cheats_on reads the prompt's bit")
	var md := FileAccess.get_file_as_string("res://audio/MusicDirector.gd")
	t.check(md.contains("\"rest\""), "MusicDirector reads the manifest's rest flag")


# --- 1 and 3: need a live tree -----------------------------------------------------
func run_live(t) -> void:
	print("\n[audio D2: score + silence (live tree)]")
	var b = _bank()
	if b == null:
		t.skipped += 1
		print("  SKIP: no converted audio / low_bank")
		return
	_score(t, b)
	_beds(t, b)
	_silence(t, b)


func _score(t, b) -> void:
	var m = Music.new()
	t.root.add_child(m)
	t.check(m.setup(b), "director sets up")
	m.play()
	# Stem 1 (calm) is a REST: no player ever gets its audio.
	var rest_key := ""
	for k in m._stems:
		if bool(b.music[k].get("rest", false)):
			rest_key = str(k)
	t.eq(rest_key, str(m._stems[0]), "the bank's rest entry is stem 1")
	m.level = Music.LEVEL_CALM
	m._cycle = 0
	m._was_fight = false
	m._pending_calm = false
	m._start_next_stem()
	t.eq(m._stem_index, 1, "calm picks stem 1")
	t.check(m._drums.stream == null and not m._drums.playing and m.resting,
		"stem 1 is silent: no stream handed to the drum player")
	var rest_len := float(b.music[rest_key].get("seconds", 3.84))
	t.check(absf(m._rest_left - rest_len) < 1e-6, "...for the stem's own length (3.84 s; 7.68 s in bank 2)")
	t.check(m._drone.playing, "the drone keeps sounding through the rest")
	m.step(rest_len - 0.84)
	t.check(m.resting, "still resting 0.84 s before the end")
	m.step(0.9)
	t.check(m.resting and m._stem_index == 1 and m._drums.stream == null,
		"rest ends -> the chooser runs again (calm: stem 1, another rest)")
	# Busy / fight stems DO play, as real audio, and never the rest's audio.
	var rest_stream = b.music_stream(rest_key, false)
	var leaked := 0
	for lvl in [Music.LEVEL_BUSY, Music.LEVEL_FIGHT, Music.LEVEL_FIGHT, Music.LEVEL_FIGHT,
			Music.LEVEL_FIGHT, Music.LEVEL_CALM]:
		m.level = lvl
		m._start_next_stem()
		if m._drums.stream != null and m._drums.stream == rest_stream:
			leaked += 1
		if lvl == Music.LEVEL_BUSY:
			t.check(m._drums.playing and m._drums.stream != null and not m.resting,
				"busy plays stem 2 as audio")
			t.check(m._drone.playing and m._drone.stream.loop, "the drone still loops under it")
	t.eq(leaked, 0, "no stem start ever hands the rest's audio to a player")
	# NOT ducked: the drone's gain is untouched by the drums starting (after the fade).
	m.step(Music.FADE_IN_SECONDS + 0.1)
	m._pending_calm = false           # (the step-down queue would answer stem 1)
	m._was_fight = false
	m.level = Music.LEVEL_FIGHT
	m._start_next_stem()
	t.check(m._drone.playing and m._drums.playing, "drone and drums sound together")
	t.eq(m._drone.volume_db, 0.0, "the drone is not ducked while the drums play")
	t.eq(m._drums.volume_db, 0.0, "drone and drums sit at the same gain (plain sum)")
	t.eq(m._drone.bus, m._drums.bus, "both feed the one Music bus")
	m.stop()
	m.free()

	# The fade-in: linear 0 -> 1 over 0x25800 bytes of 22050 Hz stereo.
	t.close(Music.FADE_IN_SECONDS, 1.741, 0.001, "0x25800 bytes = 1.74 s")
	t.eq(Music.fade_gain(0.0), 0.0, "fade starts silent")
	t.close(Music.fade_gain(Music.FADE_IN_SECONDS * 0.5), 0.5, 1e-6, "linear: half way is gain 0.5")
	t.eq(Music.fade_gain(Music.FADE_IN_SECONDS), 1.0, "fade ends at full")
	t.eq(Music.fade_gain(99.0), 1.0, "and stays there")
	var f = Music.new()
	t.root.add_child(f)
	f.setup(b)
	f.play()
	t.check(f._drone.volume_db < -60.0, "play() starts the music silent")
	f.step(Music.FADE_IN_SECONDS * 0.5)
	t.close(f._drone.volume_db, linear_to_db(0.5), 0.01, "half-way through the drone is at gain 0.5")
	f.step(Music.FADE_IN_SECONDS)
	t.eq(f._drone.volume_db, 0.0, "after 1.74 s the music is at full level")
	f.stop()
	f.free()

	# The title: drone only, no sequencer, no drums.
	var ti = Music.new()
	t.root.add_child(ti)
	t.check(ti.setup(b, Music.STATE_FRONT_END), "title director sets up")
	t.check(ti._stems.is_empty() and ti._drums == null, "the title has no drum stems")
	ti.play()
	t.check(ti._drone != null and ti._drone.playing, "the title plays the drone bed")
	ti.step(10.0)
	t.check(ti._drums == null and not ti.resting, "...and never starts a stem")
	ti.stop()
	ti.free()


# The calm-state MELODY is the drone bed itself (2026-10-23: a tester heard a
# "pan pipe" tune in retail 1.02 outside battle). The beds are the only
# melodic music in the game — every drum stem scores no discrete notes on a
# pitch tracker, every bed scores notes in most 10 s windows — and the engine
# plays one of beds 2..5 under every level (0x48b500: [0x895dc0] =
# ((rng ror 13) & 3) + 2, forced to 1 only in game state 7), looped 9999
# times, alone while the music level is 0 (stem 1 is a rest). The engine
# indexes the bed 1-based in PopDrones22.SDT's ENTRY order; drone_keys() sorts
# by name, which only coincides with that order — pin it.
func _beds(t, b) -> void:
	t.eq(b.drone_keys(), ["idea11", "idea13", "idea16", "idea17", "idea19"],
		"drone_keys() is PopDrones22.SDT's entry order (beds 1..5)")
	for k in b.drone_keys():
		t.check(float(b.drones[k].get("seconds", 0.0)) > 200.0,
			"bed %s is a full-length piece, not a stem" % k)
	var seen := {}
	for i in range(64):
		var m = Music.new()
		t.root.add_child(m)
		m.setup(b, Music.STATE_GAME)
		seen[m._drone_key] = true
		if i == 0:
			t.check(m._drone != null and m._drone.stream != null and m._drone.stream.loop,
				"a level always gets a looping drone bed")
		m.free()
	t.check(not seen.has("idea11"), "a level never plays bed 1 (the title's)")
	t.check(seen.size() >= 3, "levels draw their bed from 2..5 (%d distinct in 64)" % seen.size())
	var ti = Music.new()
	t.root.add_child(ti)
	ti.setup(b, Music.STATE_FRONT_END)
	t.eq(ti._drone_key, "idea11", "the title plays bed 1")
	ti.free()
	# Calm: the bed is the ONLY thing the score sounds.
	var c = Music.new()
	t.root.add_child(c)
	c.setup(b, Music.STATE_GAME)
	c.level = Music.LEVEL_CALM
	c.play()
	c.step(Music.FADE_IN_SECONDS + 0.1)
	t.check(c._drone.playing and c._drone.volume_db == 0.0 and not c._drums.playing,
		"calm (level 0): the drone bed plays alone at full score gain")
	c.stop()
	c.free()


func _silence(t, b) -> void:
	var sp = SfxPlayer.new()
	t.root.add_child(sp)
	t.check(sp.setup(b), "sfx player sets up")
	# --- Low quality routing reaches a voice ---
	b.low_quality = true
	t.check(not sp.play_event(ICESEA), "Low: the all-rest event plays nothing")
	t.check(sp.play_event(ERODE), "Low: erode plays")
	var slot := -1
	for i in range(sp._voices.size()):
		if sp._voices[i].playing:
			slot = i
	t.check(slot >= 0 and sp._voices[slot].stream.mix_rate == 11025, "...on the 11025 Hz low sample")
	sp.stop_all()
	# --- Low: a loop finishes its pass, a one-shot is cut ---
	t.check(sp.play_event(ERODE, 1.0, 0.0, null, SfxPlayer.FLAG_LOOP), "Low: a looped sound starts")
	var loop_slot := -1
	for i in range(sp._voices.size()):
		if sp._voices[i].playing:
			loop_slot = i
	t.check(loop_slot >= 0 and (sp._voices[loop_slot].stream as AudioStreamWAV).loop_mode \
		== AudioStreamWAV.LOOP_FORWARD, "it loops")
	t.check(sp.play_event(ERODE + 1 if b.event_samples(ERODE + 1).size() > 0 else ERODE), "a one-shot")
	sp.silence_all(false)
	t.check(sp._voices[loop_slot].playing, "Low: the loop is NOT cut ...")
	t.eq((sp._voices[loop_slot].stream as AudioStreamWAV).loop_mode, AudioStreamWAV.LOOP_DISABLED,
		"...it just stops looping (finishes the current pass)")
	var cut := 0
	for i in range(sp._voices.size()):
		if i != loop_slot and sp._voices[i].playing:
			cut += 1
	t.eq(cut, 0, "Low: every non-looping voice is cut")
	sp.stop_all()
	# --- High: a 0.12 s fade-out, then stop ---
	b.low_quality = false
	t.check(sp.play_event(ERODE), "High: erode plays")
	slot = -1
	for i in range(sp._voices.size()):
		if sp._voices[i].playing:
			slot = i
	var v0: float = sp._voices[slot].volume_db
	sp.silence_all(true)
	t.check(sp._voices[slot].playing, "High: not cut at once")
	t.close(sp.fade_left(slot), 2560.0 / 22050.0, 1e-6, "fade length is 0x1400 bytes = 2560 samples (0.116 s)")
	sp.step_fades(sp.FADE_OUT_SECONDS * 0.5)
	t.close(sp._voices[slot].volume_db, v0 + linear_to_db(0.5), 0.05, "half way: gain 0.5")
	sp.step_fades(sp.FADE_OUT_SECONDS)
	t.check(not sp._voices[slot].playing, "High: stopped when the fade ends")
	t.eq(sp.fade_left(slot), -1.0, "fade bookkeeping cleared")
	t.eq(sp._voices[slot].volume_db, v0, "voice volume restored for its next sound")
	# A pending (not yet started) request is cancelled by either mode.
	var Em = preload("res://tests/d2e_tests.gd").Em
	var gate_ev := 1   # SND_EVENT_CHOP_WOOD has a frame gate
	var em = Em.new()
	sp.play_event(gate_ev, 1.0, 0.0, em, SfxPlayer.FLAG_CANCEL_ON_ANIM)
	if sp.pending_count() > 0:
		sp.silence_all(true)
		t.eq(sp.pending_count(), 0, "a pending request is cancelled (flag 8 -> 0x20)")
	sp.stop_all()
	sp.free()
	b.low_quality = false
