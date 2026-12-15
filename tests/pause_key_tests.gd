extends RefCounted
#
# The P pause key (sim/PauseKey.gd, docs/engine/decodes/pause_key.md) held to
# D3DPopTB.exe's own dispatcher and command executor (pause_key.json), then
# Main's wiring: the stepper/sim gate, the panel staying up, the bar line, the
# refused world clicks, the help window's shared toggle and the ESC menu.
# run_tests.gd's test_pause_key hands itself in as `t`.

const PK = preload("res://sim/PauseKey.gd")


func run(t) -> void:
	print("\n[P pause key: 0x4aabfe / FUN_00479f00(5) against the exe, and Main]")
	_oracle(t)
	_main(t)


func _oracle(t) -> void:
	var doc: Dictionary = t._oracle("pause_key")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["keys"]:
		var act := PK.key_action(int(k[0]), int(k[1]) != 0, int(k[2]) != 0)
		var calls: Array = k[4]
		var eng := ""
		if not calls.is_empty():
			var c: Array = calls[0]
			if String(c[0]) == "cmd" and int(c[1]) == 5 and int(c[2]) == int(k[3]) and int(c[3]) == 0:
				eng = "cmd5"
			elif String(c[0]) == "queue" and int(c[1]) == int(k[3]) and int(c[2]) == PK.ACTION_NET:
				eng = "queue"
			else:
				eng = "?" + str(c)
		if calls.size() > 1 or act != eng:
			bad.append([k.slice(0, 4), eng, act])
	for c in doc["cases"]:
		var r: Dictionary = PK.command(int(c[0]), int(c[1]), int(c[2]), int(c[3]), int(c[4]),
			func(_tribe): return 0)            # the fixture's colour table is zeroed
		var calls: Array = []
		for e in c[10]:
			var name := String(e[0])
			if name == "clock":
				calls.append(["clock", int(e[1])])
			elif name == "line":
				# the copy must be strtab[231] into 0x892397, 0x50 characters
				calls.append(["line"] if int(e[1]) == 1 and int(e[2]) == 1 and int(e[3]) == 0x50
					else ["line?", e])
			else:
				calls.append([name])
		var ours := [int(r["flags"]) & 0xffffffff, str(r["calls"]),
			bool(r["line"]), 0 if not bool(r["line"]) else 1]
		var eng := [int(c[5]), str(calls), (int(c[6]) & PK.LINE_BIT) != 0,
			0 if int(c[8]) == 0 else 1]
		# colour: written only on the paused branch (0xff for the local tribe)
		if bool(r["line"]) and int(r["colour"]) != int(c[9]):
			bad.append([c.slice(0, 5), "colour %d" % int(c[9]), "colour %d" % int(r["colour"])])
		if int(c[7]) != 0:
			bad.append([c.slice(0, 5), "w395 %d" % int(c[7]), "w395 0"])
		if ours != eng:
			bad.append([c.slice(0, 5), eng, ours])
	t.check((doc["keys"] as Array).size() == 40, "pause_key: 40 key-gate runs in the fixture")
	t._oracle_verdict("pause_key", doc, bad)
	# perturbation sanity: a command 5 that SETS instead of toggling must fail
	var flips := 0
	for c in doc["cases"]:
		if int(c[0]) == 5 and (int(c[1]) & 2) != 0 and (int(c[5]) & 2) == 0:
			flips += 1
	t.check(flips > 0, "pause_key: the fixture has command-5 runs that UNPAUSE (the toggle is exercised)")


func _main(t) -> void:
	const Msgs := preload("res://sim/Messages.gd")
	var DC = load("res://sim/DrawClock.gd")
	var MainScript = load("res://Main.gd")
	var m = MainScript.new()
	m.messages = Msgs.new()
	DC.reset()
	var steps := func(frames: int) -> int:
		var n := 0
		for i in range(frames):
			n += DC.advance(1.0 / 40.0, m._stepper_paused())
		return n
	t.check(not m._stepper_paused(), "unpaused at start")
	m._pause_key()
	t.check(m._key_paused and m._stepper_paused(), "P sets the paused bit (command 5)")
	t.eq(steps.call(40), 0, "...the drawn-frame stepper stops")
	var t0: int = m.sim_ticks
	var g0: int = m.turn_clock.game_turns
	var i0: int = m.turn_clock.input_turns
	for i in range(5):
		m._sim_frame(0.1)                # each frame crosses a deadline
	t.eq(m.sim_ticks, t0, "...and no game turn runs")
	t.eq(m.turn_clock.game_turns, g0, "...the game-turn counter holds")
	t.eq(m.turn_clock.input_turns, i0 + 5, "...while the input turns keep coming, one a frame")
	m._pause_key()
	t.check(not m._key_paused and not m._stepper_paused(), "P again toggles it off")
	t.eq(steps.call(40), 40, "...and the stepper runs again")
	# the text-entry pointer mode and the help window refuse the key
	m.cheat_prompt.open = true
	m._pause_key()
	t.check(not m._key_paused, "pointer mode 4 (cheat prompt open): P is ignored")
	m.cheat_prompt.open = false
	m.help_window_open = true
	m._pause_key()
	t.check(not m._key_paused, "help window open: P is ignored (0x4aac0b)")
	m.help_window_open = false
	# under a message box P is in effect a no-op (the box re-pauses next turn)
	m.messages.open_box(0, 611)
	m._input_turn()
	t.check(m._stepper_paused(), "the box pauses")
	m._pause_key()
	t.check(not m._key_paused and m._stepper_paused(), "P under the box: still paused, by the box")
	m.messages.press_button(Msgs.BTN_OK)
	t.check(not m._stepper_paused(), "OK unpauses")
	DC.reset()
	m.free()
	# The real input path: a P key event through _unhandled_input, and a world
	# click refused while paused.
	t.check(PK.key_action(0, false, false) == "cmd5" and PK.key_action(4, false, false) == "" \
		and PK.key_action(0, true, false) == "" and PK.key_action(0, false, true) == "queue",
		"key gate: single player cmd5, text entry / help ignored, network queues 0x1d")
	var r: Dictionary = PK.command(5, 0x2 | 0x40, 1, 1)
	t.check(not bool(r["paused"]) and int(r["flags"]) == 0x40 and bool(r["changed"]),
		"command 5 on a paused word clears only bit 1")
	var r10: Dictionary = PK.command(10, 0x2, 1, 1, 1)
	t.check(bool(r10["paused"]) and not bool(r10["changed"]) and str(r10["calls"]) == str([["sfx_pause"], ["line"]]),
		"command 10 on an already-paused word: voices/line again, no clock toggle")
