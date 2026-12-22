extends RefCounted
#
# The LEVEL-START ORDER (docs/engine/decodes/level_start_order.md). Bodies
# here; run_tests.gd's test_level_start_order hands itself in as `t`.
#
# The icon's fall (how many drawn frames before the opening box can open) is
# held to the exe by the msg_icon_fall fixture in test_engine_oracle. This file
# pins the rest: the first turn on the first frame, one input turn per drawn
# frame, the turn held until the loader's work is done, and the per-level
# table, which comes out of the levels' own scripts.

const TurnClock = preload("res://sim/TurnClock.gd")


func run(t) -> void:
	print("\n[level start order]")
	_first_turn(t)
	_frame_cap(t)
	_wiring(t)
	_per_level(t)


# FUN_004a5590 0x4a55b2: [0x89d184] == 0 -> deadline = now - 1, so the first
# frame of a level runs turn 1, and the next deadlines are 83 ms apart.
func _first_turn(t) -> void:
	var c = TurnClock.new()
	c.start_level()
	var frames_with_turn: Array = []
	for k in range(1, 14):
		# frame k at wall (k - 1) * 50 ms (the first frame's delta is spent
		# before the level opened: it never counts)
		if c.frame(0.05 if k > 1 else 0.0) > 0:
			frames_with_turn.append(k)
	# Deadlines at -1, 82, 165, 248, 331, 414, 497, 580 ms (strict now > deadline):
	# frames at 0, 100, 200, 250, 350, 450, 500, 600 ms.
	t.eq(frames_with_turn, [1, 3, 5, 6, 8, 10, 11, 13], "the first input turn is on the first frame, then one per 83 ms deadline")
	var d = TurnClock.new()
	t.eq(d.frame(0.05), 0, "an unseeded clock waits a period")
	t.eq(d.frame(0.05), 1, "...and runs its first turn after it")
	# frame(dt, false) runs every deadline crossed (no computer player);
	# frame(dt) at most one, the rest charged as lost.
	var e = TurnClock.new()
	var f = TurnClock.new()
	e.start_level()
	f.start_level()
	var all := 0
	var one := 0
	var crossed := 0
	var dl := 0
	var now := 0
	for k in range(200):
		var step := 4 + 37 * (k % 7)                     # 4..226 ms
		now += step if k > 0 else 0
		if k == 0:
			dl = now - 1
		var x := 0
		while now > dl:
			x += 1
			dl += 83
		crossed += x
		all += e.frame(float(step if k > 0 else 0) / 1000.0, false)
		one += mini(1, f.frame(float(step if k > 0 else 0) / 1000.0))
	t.eq(all, crossed, "frame(dt, false) runs exactly the deadlines crossed (%d)" % crossed)
	t.eq(one + f.gate_drops, crossed, "frame(dt): one a frame, every other deadline counted lost")


# clocks.md §2 (oracle clk_order_pipe): with a computer player in play at most
# one input turn runs per drawn frame; the rest of that frame's deadlines are
# lost. Main's frame is the scheduler's iteration (_sim_frame in _process).
func _frame_cap(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var sf := src.split("func _sim_frame(")[1].split("\nfunc ")[0]
	t.check(sf.contains("if _level_open_pending or turn_clock == null:\n\t\treturn"),
		"_sim_frame runs nothing before the level's start work is done")
	var j := sf.find("_level_open_pending")
	var k := sf.find("turn_clock.frame(dt, not fast)")
	t.check(j >= 0 and k > j, "...and only then asks the scheduler")
	t.check(sf.contains("var fast := Engine.time_scale > 1.0"), "a --time-scale fast-forward runs every deadline")
	var tcsrc := FileAccess.get_file_as_string("res://sim/TurnClock.gd")
	t.check(tcsrc.contains("if n == 0 or not one_per_frame:") and tcsrc.contains("gate_drops += 1"),
		"the gate is the scheduler's own: one gather per iteration")
	# A slow load frame, then 20-40 fps.
	var c = TurnClock.new()
	c.start_level()
	var durs := [0, 400, 150, 150, 50, 0, 50, 50, 0, 50, 100, 50]
	var turns_in_frame: Array = []
	for d in durs:
		turns_in_frame.append(c.frame(float(d) / 1000.0))
	t.check(turns_in_frame.max() <= 1, "never two input turns in one drawn frame (%s)" % str(turns_in_frame))
	t.eq(turns_in_frame[0], 1, "the level's first frame runs exactly one input turn")
	t.eq(turns_in_frame[1], 1, "a 400 ms frame runs one, not five: the rest are lost")


func _wiring(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("turn_clock.start_level()"), "Main seeds the first deadline at level start")
	var a := src.find("call_deferred(\"_start_reincarnation\", shaman_cell.x, shaman_cell.y)")
	var b := src.find("call_deferred(\"_open_level_clock\")")
	var o := src.find("_start_cam_arm(own_focus)")   # queues _start_cam_open
	t.check(a >= 0 and b > a and o >= 0 and b > o and src.contains("call_deferred(\"_start_cam_open\")"),
		"the turn clock opens after the rite order and the overview are queued (FIFO)")
	# OURS: a first Ascension launch prepares its shaders first, clock still held.
	t.check(src.contains("func _open_level_clock() -> void:\n\tif _graphics_prep != null:\n"
		+ "\t\tawait _prep_level()\n\t_level_open_pending = false\n\n"),
		"opening the clock just lifts the hold")


# The per-level opening comes from each level's script (no engine flag): turn 0
# of the first computer player's script either posts a Narrative with
# SET_MSG_AUTO_OPEN_DLG (box first) or does not (L1, L2: flyby first, message
# later), and DISABLE_USER_INPUTS on turn 0 makes the caption under the box
# read "Flyby mode" instead of "Paused" (L5).
func _per_level(t) -> void:
	var box_first: Array = []
	var disables: Array = []
	var missing := 0
	for lv in range(1, 26):
		var hdr := FileAccess.get_file_as_bytes("res://gamedata/levl%d.hdr" % (2000 + lv))
		if hdr.size() < 92:
			missing += 1
			continue
		var narr := false
		var dis := false
		for s in [hdr[89], hdr[90], hdr[91]]:
			if s == 0:
				continue
			var path := "res://gamedata/ai/cpscr%03d.dat.txt" % s
			if not FileAccess.file_exists(path):
				continue
			var blk := _turn0_block(FileAccess.get_file_as_string(path))
			if blk.contains("CREATE_MSG_NARRATIVE") and blk.contains("SET_MSG_AUTO_OPEN_DLG"):
				narr = true
			if blk.contains("DISABLE_USER_INPUTS"):
				dis = true
		if narr:
			box_first.append(lv)
		if dis:
			disables.append(lv)
	if missing > 0:
		t.skipped += 1
		print("  (skip: level headers missing)")
		return
	var want: Array = []
	for lv in range(3, 26):
		want.append(lv)
	t.eq(box_first, want, "levels 3-25 post an auto-opening Narrative on turn 0; 1 and 2 do not")
	t.eq(disables, [1, 2, 5], "turn 0 disables input on 1, 2 and 5 (the Flyby mode caption)")


static func _turn0_block(text: String) -> String:
	var at := text.find("INT_GAME_TURN == 0")
	if at < 0:
		return ""
	var open := text.find("{", at)
	var depth := 0
	var i := open
	while i < text.length():
		var ch := text[i]
		if ch == "{":
			depth += 1
		elif ch == "}":
			depth -= 1
			if depth == 0:
				return text.substr(open, i - open + 1)
		i += 1
	return text.substr(open)
