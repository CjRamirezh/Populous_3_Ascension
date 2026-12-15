extends RefCounted
#
# The three front-end items built from docs/formats/leftover-files.md and
# docs/engine/decodes/clocks.md §5.5: the Rolling Demo (ui/RollingDemo.gd and
# its wiring in ui/TitleScreen.gd), the loading-screen logo
# (ui/LoadingScreen.gd) and the boot logo movie (ui/IntroFmv.gd). run_tests.gd's
# test_front_end hands itself in as `t`.

const RollingDemo = preload("res://ui/RollingDemo.gd")
const LoadingScreen = preload("res://ui/LoadingScreen.gd")
const IntroFmv = preload("res://ui/IntroFmv.gd")
const TitleScreen = preload("res://ui/TitleScreen.gd")
const ExitClips = preload("res://ui/ExitClips.gd")
const SettingsScript = preload("res://Settings.gd")

# rddata/rdmn001.dat as shipped (286 bytes), CRLF as on disk.
const REAL_PLAYLIST := "# Rolling Demo Script\r\n# Max 32 Entries\r\n\r\nMONTYPE_GAME    1  0\r\nMONTYPE_GAME    5  0\r\nMONTYPE_GAME    2  0\r\nMONTYPE_GAME    6  0\r\nMONTYPE_GAME    3  0\r\n# MONTYPE_GAME  4  0\r\nMONTYPE_RESTART 0  0\r\n"


func run(t) -> void:
	print("\n[front end: rolling demo, loading logo, boot FMV]")
	_playlist_grammar(t)
	_playback(t)
	_idle_trigger(t)
	_title_wiring(t)
	_loading_logo(t)
	_intro_rules(t)
	_intro_data(t)
	_exit_clip_rules(t)
	_exit_clip_flow(t)


# --- 1. the playlist: FUN_004b30e0 ----------------------------------------------
func _playlist_grammar(t) -> void:
	var p: Array = RollingDemo.parse(
		"# a comment\n" +
		"   MONTYPE_GAME 7 300\n" +        # leading whitespace is skipped
		"MONTYPE_game 8 0\n" +             # the TYPE is _stricmp: lower case is fine
		"montype_GAME 9 0\n" +             # the "MONTYPE_" prefix is byte-exact: dropped
		"MONTYPE_GAME 9\n" +               # sscanf must convert all THREE fields
		"MONTYPE_GAME x 0\n" +             # ...and they must be numbers
		"MONTYPE_JUMP 1 0\n" +             # an unknown word is dropped
		"MONTYPE_STOP 0 0\n" +
		"MONTYPE_GAME 257 70000\n" +       # byte +1 and word +2 truncate
		"MONTYPE_RESTART 5 5\n" +          # STOP/RESTART keep no operands
		"MONTYPE_GAME\t-1\t0\n")           # tabs are whitespace; -1 is a byte 255
	t.eq(p.size(), 6, "playlist: six lines survive the grammar")
	t.eq(p[0], {"type": 3, "game": 7, "frames": 300}, "playlist: GAME 7 300")
	t.eq(p[1], {"type": 3, "game": 8, "frames": 0}, "playlist: MONTYPE_game is accepted (_stricmp)")
	t.eq(p[2], {"type": 1, "game": 0, "frames": 0}, "playlist: STOP is type 1")
	t.eq(p[3], {"type": 3, "game": 1, "frames": 4464}, "playlist: 257 -> byte 1, 70000 -> word 4464")
	t.eq(p[4], {"type": 2, "game": 0, "frames": 0}, "playlist: RESTART is type 2, no operands kept")
	t.eq(p[5]["game"], 255, "playlist: -1 stored as a byte")
	# No bound against the file's "Max 32 Entries".
	var big := ""
	for i in range(40):
		big += "MONTYPE_GAME %d 0\n" % (i + 1)
	t.eq(RollingDemo.parse(big).size(), 40, "playlist: the 32 is a comment, not a test (0x98f669 is unbounded)")
	# The shipped file, and the committed conversion of it.
	var real: Array = RollingDemo.parse(REAL_PLAYLIST)
	var games: Array = []
	for e in real:
		games.append(int(e["game"]) if int(e["type"]) == 3 else -int(e["type"]))
	t.eq(games, [1, 5, 2, 6, 3, -2], "rdmn001.dat: replays 1,5,2,6,3 then RESTART (4 is commented out)")
	if FileAccess.file_exists(RollingDemo.PLAYLIST_PATH):
		t.eq(RollingDemo.load_playlist(), real, "gamedata/misc/rolling_demo.json is the parse of the real file")
	else:
		t.skipped += 1
	t.eq(RollingDemo.playlist_name(), "RDMN001.DAT", "the playlist's engine name RD%s%03d.%s")
	t.eq(RollingDemo.replay_name(5, "GM"), "RD005GM.DAT", "a replay's name RD%03d GM/GP/CP")


# --- 2. playback: 0x4b3363 / 0x4b3da7 -------------------------------------------
func _playback(t) -> void:
	var list: Array = RollingDemo.parse(REAL_PLAYLIST)
	var d = RollingDemo.new()
	var opened: Array = []
	d.loader = func(n): opened.append(n); return true
	d.reparse = func(): return RollingDemo.parse(REAL_PLAYLIST)
	t.check(d.start(list, 0), "playback: the first entry starts")
	t.eq(d.game, 1, "playback: GAME 1 first")
	t.check(not d.entry_due(99999999, false), "playback: frames 0 never times out")
	var order: Array = [d.game]
	for _i in range(7):
		t.check(d.entry_due(0, true), "playback: due when the replay stops")
		d.next(0)
		order.append(d.game)
	t.eq(order, [1, 5, 2, 6, 3, 1, 5, 2], "playback: 1,5,2,6,3 then RESTART loops to 1")
	t.eq(opened.slice(0, 6), [1, 5, 2, 6, 3, 1], "playback: each GAME asks the loader for its replay")
	t.check("RESTART" in d.steps, "playback: the RESTART entry was taken")

	# The frames rule (0x4b3d57..0x4b3d75): (turn - start) >> 4 > frames, only
	# for frames > 1, signed compare.
	var f = RollingDemo.new()
	f.loader = func(_n): return true
	f.start([{"type": 3, "game": 2, "frames": 100}, {"type": 1, "game": 0, "frames": 0}], 50)
	t.check(not f.entry_due(50 + 1600, false), "frames 100: 1600 turns in is not yet past 100 (>>4 = 100)")
	t.check(f.entry_due(50 + 1616, false), "frames 100: 1616 turns in is (>>4 = 101 > 100)")
	f.start([{"type": 3, "game": 2, "frames": 1}], 0)
	t.check(not f.entry_due(1 << 20, false), "frames 1 never times out (the test needs frames > 1)")
	f.start([{"type": 3, "game": 2, "frames": 100}, {"type": 1, "game": 0, "frames": 0}], 0)
	t.check(not f.next(5000), "playback: STOP ends the demo")
	t.check(not f.running, "playback: ...and it is no longer running")

	# No replay player (the default): the GAME step fails the way 0x4b3ed0
	# returning 0 does, and the demo ends.
	var n = RollingDemo.new()
	t.check(not n.start(list, 0), "no replay player: a GAME entry cannot open, the demo ends")
	t.check(not n.running and n.game == -1, "no replay player: nothing is left running")
	t.check(n.steps.has("GAME 1: replay unavailable"), "no replay player: the step says why")
	# A lone RESTART is a failed step (needs more than one entry, 0x4b3dfe).
	var r = RollingDemo.new()
	r.loader = func(_n): return true
	t.check(not r.start([{"type": 2, "game": 0, "frames": 0}], 0), "a one-entry RESTART list ends")
	# A list that only restarts cannot spin forever.
	var s = RollingDemo.new()
	s.loader = func(_n): return true
	s.reparse = func(): return [{"type": 2, "game": 0, "frames": 0}, {"type": 2, "game": 0, "frames": 0}]
	t.check(not s.start([{"type": 2, "game": 0, "frames": 0}, {"type": 2, "game": 0, "frames": 0}], 0),
		"a list of RESTARTs terminates")


# --- 3. the idle trigger: 0x45adb0 -----------------------------------------------
func _idle_trigger(t) -> void:
	t.eq(RollingDemo.IDLE_MS, 180000, "idle limit is 0x2bf20 ms")
	var lim := RollingDemo.IDLE_MS
	t.check(RollingDemo.idle_fires(0, false, 1000 + lim + 1, 1000), "idle: fires on menu 0 past the limit")
	t.check(RollingDemo.idle_fires(1, false, 1000 + lim + 1, 1000), "idle: fires on menu 1 (the quit confirm)")
	t.check(not RollingDemo.idle_fires(0, false, 1000 + lim, 1000), "idle: exactly at the limit does not (jnc)")
	t.check(not RollingDemo.idle_fires(0, false, 1000 + lim - 1, 1000), "idle: inside the limit does not")
	for m in [2, 3, 13, 14, 16, 20]:
		t.check(not RollingDemo.idle_fires(m, false, 1000 + 10 * lim, 1000),
			"idle: menu %d never starts the demo" % m)
	t.check(not RollingDemo.idle_fires(0, true, 1000 + 10 * lim, 1000), "idle: a game open ([0x89c66c] & 0x80) blocks it")


# --- 4. the wiring in the title -----------------------------------------------------
func _title_wiring(t) -> void:
	t.check(not (TitleScreen.INERT as Array).has("rolling_demo"), "the title: Rolling Demo is no longer inert")
	t.eq(TitleScreen.CALLBACK_ACTION["0x004c5a80"], "rolling_demo", "the title: 0x4c5a80 is the demo")
	t.check("new_game" in TitleScreen.LOADING_ACTIONS and "load_game" in TitleScreen.LOADING_ACTIONS,
		"the title: New Game and Load Game show the loading screen")
	# menu-system.md §11: Tutorial (0x4c5a40) and Multiplayer (0x4c3600) act;
	# a menu-3 slot load and the tutorial launch draw the loading screen.
	t.check(not (TitleScreen.INERT as Array).has("tutorial") and not (TitleScreen.INERT as Array).has("multiplayer"),
		"the title: Tutorial and Multiplayer are no longer inert")
	t.check("load_slot" in TitleScreen.LOADING_ACTIONS and "tutorial" in TitleScreen.LOADING_ACTIONS,
		"the title: a slot load and the tutorial show the loading screen")
	t.eq(TitleScreen.action_for({"callback": TitleScreen.LOAD_BUTTON}), "load_slot",
		"the title: menu 3's Load (0x4c4300) loads a slot")
	var six := [{}, {}, {}, {}, {}, {}]
	t.eq(TitleScreen.multiplayer_shown(six, 0), [1, 4, 5], "menu 4 (0x40cf70): no service -> items 1, 4, 5")
	t.eq(TitleScreen.multiplayer_shown(six, 2), [0, 2, 3, 4, 5], "menu 4 (0x40cf70): services -> items 0, 2..5")
	# The idle clock reaches the demo: a title that has been idle past its limit
	# on menu 0 starts it; on Options (13) it does not.
	var ts = TitleScreen.new()
	ts._idle_limit = 100
	ts._idle_at = Time.get_ticks_msec() - 500
	ts._menu = 13
	ts._check_idle()
	t.check(ts.demo == null, "the title: idle on Options starts nothing")
	ts._menu = 0
	ts._check_idle()
	t.check(ts.demo != null, "the title: idle on menu 0 starts the Rolling Demo")
	t.check(ts.demo != null and not ts.demo.running, "the title: with no replay player the demo ends at once")
	t.check(Time.get_ticks_msec() - ts._idle_at < 400, "the title: the demo's end restarts the idle clock")
	# With a player plugged in, the first GAME starts and the title is told.
	var ts2 = TitleScreen.new()
	var got: Array = []
	ts2.chosen.connect(func(a): got.append(a))
	ts2.demo_loader = func(_n): return true
	ts2.start_demo()
	t.eq(got, ["rolling_demo"], "the title: a loaded replay announces the demo")
	t.check(ts2.demo.running and ts2.demo.game == 1, "the title: the demo is on GAME 1")
	# An intro or the loading screen in progress holds the clock off.
	var ts3 = TitleScreen.new()
	ts3._idle_limit = 100
	ts3._idle_at = Time.get_ticks_msec() - 500
	ts3._menu = 0
	ts3._intro = Control.new()
	ts3._check_idle()
	t.check(ts3.demo == null, "the title: no demo while the boot movie plays")
	ts3._intro.free()
	ts3._intro = null
	ts.free()
	ts2.free()
	ts3.free()


# --- 5. the loading-screen logo ---------------------------------------------------------
func _loading_logo(t) -> void:
	t.eq(LoadingScreen.logo_origin(640, 480), Vector2i(255, 159), "loading logo: centred in 640x480 ((W-130)/2, (H-161)/2)")
	t.eq(LoadingScreen.logo_origin(1280, 720), Vector2i(575, 279), "loading logo: centred in 1280x720")
	if not LoadingScreen.have_data():
		t.skipped += 1
		return
	var img := Image.load_from_file(LoadingScreen.LOGO_PATH)
	t.eq(img.get_size(), Vector2i(130, 161), "loading logo: the mask is 130x161")
	var lit := 0
	var all_white := true
	for y in range(img.get_height()):
		for x in range(img.get_width()):
			var c := img.get_pixel(x, y)
			if c.a > 0.0:
				lit += 1
				if c.r < 1.0 or c.g < 1.0 or c.b < 1.0:
					all_white = false
	t.check(lit > 1000 and lit < 20930, "loading logo: a real mask (%d lit pixels)" % lit)
	t.check(all_white, "loading logo: every lit pixel is white (0xffff)")
	# Reachability: the title builds it on a launch pick.
	var src := FileAccess.get_file_as_string("res://ui/TitleScreen.gd")
	t.check(src.contains("LoadingScreen.new()"), "loading logo: TitleScreen constructs it")


# --- 6. the boot movie's rules ---------------------------------------------------------------
func _intro_rules(t) -> void:
	var none := PackedStringArray()
	t.check(IntroFmv.should_play(none, true, true), "intro: a plain launch plays it")
	t.check(not IntroFmv.should_play(none, false, true), "intro: --gfx intro=0 skips it")
	t.check(not IntroFmv.should_play(none, true, false), "intro: no converted data, no movie")
	t.check(not IntroFmv.should_play(PackedStringArray(["--skip-intro"]), true, true), "intro: --skip-intro skips it")
	t.check(not IntroFmv.should_play(PackedStringArray(["--shot", "x"]), true, true), "intro: a harness run skips it")
	t.check(IntroFmv.should_play(PackedStringArray(["--shot", "x", "--intro-frame", "5"]), true, true),
		"intro: --intro-frame forces it for a verification shot")
	t.check(SettingsScript.new().intro_fmv, "intro: on by default (the faithful behaviour)")
	# Skip: a PRESS of any key or mouse button; never a release, never an echo.
	var kp := InputEventKey.new()
	kp.keycode = KEY_A
	kp.pressed = true
	t.check(IntroFmv.is_skip_event(kp), "intro skip: a key press")
	kp.echo = true
	t.check(not IntroFmv.is_skip_event(kp), "intro skip: a held key's echo is not a new press")
	var kr := InputEventKey.new()
	kr.keycode = KEY_A
	kr.pressed = false
	t.check(not IntroFmv.is_skip_event(kr), "intro skip: a key release does not (0x49cc10 is on press)")
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_LEFT
	mb.pressed = true
	t.check(IntroFmv.is_skip_event(mb), "intro skip: a mouse-button press")
	mb.pressed = false
	t.check(not IntroFmv.is_skip_event(mb), "intro skip: a button release does not")
	t.check(not IntroFmv.is_skip_event(InputEventMouseMotion.new()), "intro skip: moving the mouse does not")
	# The clock: floor(t * 25) + 1, over 188 frames.
	t.eq(IntroFmv.frame_at(0.0, 25.0, 188), 1, "intro clock: t=0 is frame 1")
	t.eq(IntroFmv.frame_at(0.039, 25.0, 188), 1, "intro clock: 39 ms is still frame 1")
	t.eq(IntroFmv.frame_at(0.04, 25.0, 188), 2, "intro clock: 40 ms is frame 2")
	t.eq(IntroFmv.frame_at(7.51, 25.0, 188), 188, "intro clock: 7.51 s is the last frame")
	t.eq(IntroFmv.frame_at(7.52, 25.0, 188), 0, "intro clock: 7.52 s is over")
	# wav_stream walks chunks: a LIST chunk before data must not matter.
	var wav := PackedByteArray()
	wav.append_array("RIFF".to_ascii_buffer())
	wav.append_array(PackedByteArray([0, 0, 0, 0]))
	wav.append_array("WAVE".to_ascii_buffer())
	wav.append_array("LIST".to_ascii_buffer())
	wav.append_array(PackedByteArray([3, 0, 0, 0, 1, 2, 3, 0]))   # 3 bytes + pad
	wav.append_array("fmt ".to_ascii_buffer())
	wav.append_array(PackedByteArray([16, 0, 0, 0, 1, 0, 2, 0]))
	wav.append_array(PackedByteArray([0x22, 0x56, 0, 0, 0x88, 0x58, 1, 0, 4, 0, 16, 0]))
	wav.append_array("data".to_ascii_buffer())
	wav.append_array(PackedByteArray([8, 0, 0, 0, 1, 0, 2, 0, 3, 0, 4, 0]))
	var s := IntroFmv.wav_stream(wav)
	t.check(s != null and s.stereo and s.mix_rate == 22050 and s.data.size() == 8,
		"intro wav: chunks walked past a LIST (stereo, 22050 Hz, 8 data bytes)")
	t.check(IntroFmv.wav_stream(PackedByteArray([1, 2, 3])) == null, "intro wav: garbage is refused")


# --- 7. the converted movie (tools/convert_fmv.py) ---------------------------------------------------
func _intro_data(t) -> void:
	if not IntroFmv.have_data():
		t.skipped += 1
		return
	var m := IntroFmv.load_meta()
	t.eq(int(m["frames"]), 188, "intro data: 188 frames")
	t.eq(float(m["fps"]), 25.0, "intro data: 25 fps")
	t.close(float(m["frames"]) / float(m["fps"]), 7.52, 0.001, "intro data: 7.52 s")
	var n := 0
	for i in range(1, 400):
		if FileAccess.file_exists(IntroFmv.GAMEDATA + str(m["frame_pattern"]) % i):
			n += 1
	t.eq(n, 188, "intro data: exactly the 188 frame files exist")
	var a := Image.load_from_file(IntroFmv.GAMEDATA + str(m["frame_pattern"]) % 1)
	var b := Image.load_from_file(IntroFmv.GAMEDATA + str(m["frame_pattern"]) % 188)
	t.eq(a.get_size(), Vector2i(320, 352), "intro data: frames are 320x352")
	t.check(a.get_data() != b.get_data(), "intro data: the first and last frames differ")
	var f := FileAccess.open(IntroFmv.GAMEDATA + str(m["audio"]), FileAccess.READ)
	var st := IntroFmv.wav_stream(f.get_buffer(f.get_length()))
	t.check(st != null, "intro data: the WAV decodes")
	if st != null:
		var secs := float(st.data.size()) / 4.0 / float(st.mix_rate)
		t.check(st.stereo and st.mix_rate == 22050 and absf(secs - 7.5) < 0.05,
			"intro data: stereo 22050 Hz, %.2f s (the last packet ends at 7.48 s)" % secs)
	# Reachability: the title plays it.
	var src := FileAccess.get_file_as_string("res://ui/TitleScreen.gd")
	t.check(src.contains("IntroFmv.new()") and src.contains("IntroFmv.should_play("),
		"intro data: TitleScreen constructs and gates it")


# --- 8. the end-of-level movies: FUN_00412960's two FMV calls (0x4129c3, 0x412cf6) ------------------
func _exit_clip_rules(t) -> void:
	# LOST + exit param 0: the mask, every time (no first-time test exists).
	t.eq(ExitClips.clip_for(false, 1, 0), "pop3mask", "exit clip: a loss on the results exit plays the mask")
	t.eq(ExitClips.clip_for(false, 12, 0), "pop3mask", "exit clip: ...on any level")
	t.eq(ExitClips.clip_for(false, 24, 0), "pop3mask", "exit clip: ...even level 24 (the outro is a WIN)")
	t.eq(ExitClips.clip_for(false, 5, 1), "", "exit clip: Quit Level (param 1) plays no movie")
	# WON: only level 24.
	t.eq(ExitClips.clip_for(true, 24, 0), "outro", "exit clip: winning level 24 plays the outro")
	t.eq(ExitClips.clip_for(true, 23, 0), "", "exit clip: winning 23 plays nothing")
	t.eq(ExitClips.clip_for(true, 25, 0), "", "exit clip: winning 25 goes to the credits, no outro")
	t.eq(ExitClips.clip_for(true, 1, 0), "", "exit clip: an ordinary win plays nothing")
	var none := PackedStringArray()
	if IntroFmv.have_data("pop3mask"):
		t.check(ExitClips.should_play(none, true, "pop3mask"), "exit clip: a plain run plays it")
		t.check(not ExitClips.should_play(none, false, "pop3mask"), "exit clip: --gfx intro=0 turns it off")
		t.check(not ExitClips.should_play(PackedStringArray(["--shot", "x"]), true, "pop3mask"),
			"exit clip: a harness run skips it")
		t.check(ExitClips.should_play(PackedStringArray(["--shot", "x", "--endgame-fmv-frame", "3"]), true, "pop3mask"),
			"exit clip: --endgame-fmv-frame forces it for a verification shot")
	t.check(not ExitClips.should_play(none, true, ""), "exit clip: no clip, nothing to play")
	# The test matches the converted data's own clock.
	t.eq(IntroFmv.frame_at(11.99, 25.0, 300), 300, "mask clock: 11.99 s is the last of 300 frames")
	t.eq(IntroFmv.frame_at(12.0, 25.0, 300), 0, "mask clock: 12.0 s is over")
	t.eq(IntroFmv.frame_at(83.75, 25.0, 2094), 2094, "outro clock: 83.75 s is the last of 2094 frames")


func _exit_clip_flow(t) -> void:
	if not IntroFmv.have_data("pop3mask") or not IntroFmv.have_data("outro"):
		t.skipped += 1
		return
	var m := IntroFmv.load_meta("pop3mask")
	t.eq(int(m["frames"]), 300, "mask data: 300 frames")
	t.close(float(m["frames"]) / float(m["fps"]), 12.0, 0.001, "mask data: 12.0 s")
	var o := IntroFmv.load_meta("outro")
	t.eq(int(o["frames"]), 2094, "outro data: 2094 frames")
	var img := Image.load_from_file(IntroFmv.GAMEDATA + str(o["frame_pattern"]) % 2094)
	t.check(img != null and img.get_size() == Vector2i(320, 352), "outro data: the last frame loads, 320x352")
	var none := PackedStringArray()
	var holder := Node.new()
	t.root.add_child(holder)

	# A LOSS: the mask plays, a skip ends it and the chooser carries on.
	var ec := ExitClips.new()
	ec.parent = holder
	var done := [0]
	var c1 := ec.request(false, 3, 0, none, true, func() -> void: done[0] += 1)
	t.eq(c1, "pop3mask", "loss flow: the mask is started")
	t.check(ec.active() and holder.get_child_count() == 1, "loss flow: the player is on screen")
	t.eq(done[0], 0, "loss flow: the chooser waits for the movie")
	var rel := InputEventKey.new()
	rel.pressed = false
	holder.get_child(0)._input(rel)
	t.eq(done[0], 0, "loss flow: a key RELEASE does not skip")
	var press := InputEventKey.new()
	press.pressed = true
	holder.get_child(0)._input(press)
	t.eq(done[0], 1, "loss flow: a key press skips it and the chooser continues once")
	t.check(not ec.active(), "loss flow: the player is gone after the skip")
	# ...and it plays AGAIN on the next loss (the exe keeps no first-time flag).
	var c2 := ec.request(false, 3, 0, none, true, func() -> void: done[0] += 1)
	t.eq(c2, "pop3mask", "loss flow: the NEXT loss plays the mask again")
	ec.skip()
	t.eq(done[0], 2, "loss flow: skip() ends the second play")
	t.eq(ec.played, ["pop3mask", "pop3mask"] as Array[String], "loss flow: both plays recorded")

	# Quit Level (param 1) and ordinary wins: no movie, the chooser still runs.
	var d2 := [0]
	t.eq(ec.request(false, 3, 1, none, true, func() -> void: d2[0] += 1), "", "quit flow: no movie")
	t.eq(ec.request(true, 7, 0, none, true, func() -> void: d2[0] += 1), "", "win flow: level 7 plays no movie")
	t.eq(ec.request(true, 25, 0, none, true, func() -> void: d2[0] += 1), "", "win flow: level 25 plays no outro")
	t.eq(d2[0], 3, "no-movie flows: the chooser ran immediately each time")
	t.check(not ec.active(), "no-movie flows: nothing on screen")

	# Winning level 24: the outro, skippable by a mouse-button press.
	var d3 := [0]
	t.eq(ec.request(true, 24, 0, none, true, func() -> void: d3[0] += 1), "outro", "win flow: level 24 plays the outro")
	var mb := InputEventMouseButton.new()
	mb.pressed = true
	holder.get_child(holder.get_child_count() - 1)._input(mb)
	t.eq(d3[0], 1, "win flow: a mouse-button press skips the outro")

	# A harness run plays nothing and still reaches the chooser.
	var d4 := [0]
	t.eq(ec.request(false, 3, 0, PackedStringArray(["--shot", "x"]), true, func() -> void: d4[0] += 1), "",
		"harness: --shot plays nothing")
	t.eq(d4[0], 1, "harness: ...and the chooser runs")
	holder.queue_free()

	# Reachability: Main constructs it on the results exit.
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("ExitClips.new()") and src.contains("_exit_clips.request(") \
		and src.contains("_after_exit_clip"), "exit clip: Main's _leave_level drives it")
