extends RefCounted
#
# The 2026-10-23 walker / loose-ends batch: the drawn point between turns
# (FUN_0046f080, oracle draw_lerp) and the items after it. Bodies here;
# run_tests.gd's test_walker_ends hands itself in as `t`.

const TC = preload("res://sim/TurnClock.gd")


func run(t) -> void:
	print("\n[walker loose ends 2026-10-23]")
	_draw_lerp_oracle(t)
	_draw_lerp_replay(t)
	_draw_lerp_speed(t)
	_drawn_at_sim_point(t)


func _fixture(t, name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s - run tools/oracle_cases.py)" % path)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	return doc if doc is Dictionary else {}


# The sprite build's camera-relative axis: s16 fold of (a - cam), then >> 1.
static func _rel(a: int, cam: int) -> int:
	var u := (a & 0xffff) - (cam & 0xffff)
	var m := absi(u)
	if (m & 0x8000) != 0:
		u = m - 0x10000 if u > 0 else 0x10000 - m
	return u >> 1


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# --- (1) FUN_0046f080: pos - move + move * (n * T) idiv F -----------------------
func _draw_lerp_oracle(t) -> void:
	var doc := _fixture(t, "draw_lerp")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var x := int(c[0])
		var y := int(c[1])
		var z := int(c[2])
		var vx := int(c[3])
		var vy := int(c[4])
		var vz := int(c[5])
		var off := int(c[6])
		var f14 := int(c[7])
		var n := int(c[8])
		var pause := int(c[9])
		var ts := int(c[10])
		var fs := int(c[11])
		var lerp := (f14 & 0x100) != 0 and (pause & 2) == 0
		var num := n * ts
		var dx := TC.engine_lerp(x, vx, num, fs, lerp)
		var dy := TC.engine_lerp(y, vy, num, fs, lerp)
		var dz := TC.engine_lerp(z, vz, num, fs, lerp)
		var got := [_rel(dx, int(c[12])), _s16(dz) + off, _rel(dy, int(c[13]))]
		var want: Array = c[14]
		if got[0] != int(want[0]) or got[1] != int(want[1]) or got[2] != int(want[2]):
			bad.append([c.slice(0, 14), want, got])
	for b in bad.slice(0, 5):
		printerr("    draw_lerp %s: engine %s, ours %s" % [str(b[0]), str(b[1]), str(b[2])])
	t.check((doc["cases"] as Array).size() > 0, "draw_lerp: the fixture has cases")
	t.check(bad.is_empty(), "draw_lerp (FUN_0046f080): %d of %d engine cases disagree with TurnClock.engine_lerp"
		% [bad.size(), (doc["cases"] as Array).size()])


# --- (1b) Main's per-frame placement on the engine's reading --------------------
# Main's loop replayed (_sim_frame: the scheduler on the frame's delta, each
# turn's movers set opx = px, px += 90; then _replace_walkers). The engine's
# point measured from the turn's DEADLINE is continuous for a steady walker:
# never backwards, moving every frame by his true 90 units per 83 ms (18.07 a
# 60 Hz frame), although each turn runs in the first frame AFTER its deadline.
# Measured from the frame that RAN the turn instead (frames since the think)
# it lurches whenever the run delay changes (here at 40 fps, where it does on
# most turns).
func _draw_lerp_replay(t) -> void:
	for mode in ["deadline", "ran_frame"]:
		var fps := 60 if mode == "deadline" else 40
		var cf = TC.new()
		cf.start_level()
		var opx := 0
		var px := 0
		var last := -1.0
		var steps: Array = []
		var back := 0
		var since_ran := 0.0
		for i in range(10 * fps):
			var dms: int = ((i + 1) * 1000) / fps - (i * 1000) / fps
			var dt := float(dms) / 1000.0
			since_ran += dt
			var n: int = cf.frame(dt)
			for _i in range(n):
				cf.begin_input()
				cf.advance_game(0)
				opx = px
				px += 90
				since_ran = 0.0
			var k: float = cf.age_turns()
			if mode == "ran_frame":
				k = since_ran / TC.PERIOD_S
			var d := float(TC.engine_lerp_f(px, px - opx, k))
			if last >= 0.0:
				if d < last - 0.001:
					back += 1
				steps.append(d - last)
			last = d
		var moving := 0
		var big := 0.0
		var small := 1e9
		var tail: Array = steps.slice(60)
		for s in tail:
			if s > 0.5:
				moving += 1
			big = maxf(big, s)
			small = minf(small, s)
		if mode == "deadline":
			t.eq(back, 0, "walker draw (engine reading, from the deadline): never backwards")
			t.check(moving == tail.size() and big < 19.5 and small > 16.0,
				"...a steady walker moves every 60 Hz frame by his speed (%d of %d, %.2f..%.2f; 18.07 a frame)" % [moving, tail.size(), small, big])
		else:
			t.check(big > 30.0 or back > 0,
				"measured from the frame that ran the turn it lurches (biggest %.1f of a steady 22.6, %d backs)" % [big, back])
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("TurnClock.engine_lerp_f(px,") and src.contains("settings.walker_draw != \"lag\""),
		"Main re-places walkers every drawn frame on the engine's reading (reachability pin)")
	t.check(src.contains("func _draw_fighter(u: Dictionary, delta: float) -> void:\n\tu.erase(\"draw_px\")"),
		"a fighter / thrown / knocked man is drawn at his SIM point: no draw_px left from his last walk")
	t.check(src.contains("\t\t\tif not _walker_lerps(u):\n\t\t\t\tu.erase(\"draw_px\")"),
		"the per-frame walker pass leaves fighters, the thrown and the stunned at their sim point")
	t.check(src.contains("var k := 0.0 if _stepper_paused() else turn_clock.age_turns()"),
		"paused, the walker is drawn at his previous point (the gate's [0x89c661] & 2)")


# --- (1b') game speed above 0: the share counts INPUT turns (WP16-05) ---------
# FUN_0046f080's share is frames-since x [0x5ca84c] / [0x5ca850], and
# [0x5ca84c] is the INPUT-turn count of the last second (FUN_0049c9f0 reads
# [0x89d184], never speed-scaled). At game speed 2 an input turn runs three
# game turns in one frame, so the engine draws the figure sliding the LAST
# move for one input turn, reaching px, then jumping the other two moves.
# TurnClock.age_input_turns is that share; age_turns (the "smooth" default,
# OURS) runs three times as fast and never jumps.
func _draw_lerp_speed(t) -> void:
	var speed := 2
	for mode in ["engine", "smooth"]:
		var cf = TC.new()
		cf.start_level()
		var opx := 0
		var px := 0
		var last := -1.0
		var big := 0.0
		var back := 0
		var at_px := 0
		for i in range(10 * 60):
			var dms: int = ((i + 1) * 1000) / 60 - (i * 1000) / 60
			var n: int = cf.frame(float(dms) / 1000.0)
			for _i in range(n):
				cf.begin_input()
				for _g in range(speed + 1):
					cf.advance_game(speed)
					opx = px
					px += 90
			var k: float = cf.age_input_turns() if mode == "engine" else cf.age_turns()
			var d := float(TC.engine_lerp_f(px, px - opx, k))
			if i > 60:
				if last >= 0.0 and d < last - 0.001:
					back += 1
				big = maxf(big, d - last)
				if absf(d - float(px)) < 20.0:
					at_px += 1
			last = d
		if mode == "engine":
			t.check(big > 170.0,
				"speed 2, engine: the figure jumps the other two moves at each input turn (biggest frame step %.0f, two moves = 180)" % big)
			t.check(at_px > 0, "...after sliding the last move up to px (%d frames near px)" % at_px)
		else:
			t.check(big < 60.0,
				"speed 2, smooth (OURS): never jumps (biggest frame step %.0f; 270 a turn / 5 frames)" % big)
	var a = TC.new()
	a.start_level()
	a.frame(0.2)
	a.begin_input()
	a.advance_game(3)
	a.frame(0.04)
	t.check(absf(a.age_input_turns() * 4.0 - a.age_turns()) < 1e-6,
		"age_input_turns = age_turns / (speed + 1)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("if settings.walker_draw == \"engine\":\n\t\t\tk = 0.0 if _stepper_paused() else turn_clock.age_input_turns()"),
		"Main's walker pass uses the input-turn share under walker_draw=engine (reachability pin)")
	var S = load("res://Settings.gd").new()
	t.check(S.walker_draw == "smooth", "the default is the smooth reading (OURS)")
	S.apply_preset("faithful")
	t.check(S.walker_draw == "engine", "preset=faithful draws walkers on the engine's input-turn share")


# --- (1c) who is NOT interpolated: drawn at the sim point ------------------------
# A fighter, a thrown or stunned man and anyone standing to work (builder
# hammering / stomping, woodcutter chopping, carrier at the door) must draw at
# px/py exactly - a draw_px left over from his last walk put builders "too far
# away, hammering the air" and braves fighting ghosts.
func _drawn_at_sim_point(t) -> void:
	var m = load("res://Main.gd").new()
	var walker := {"px": 1000, "py": 2000, "opx": 910, "opy": 2000, "state": 0, "fanim": "run", "ew": true}
	t.check(m._walker_lerps(walker), "an engine walker on the move is interpolated")
	var cases := {
		"a builder hammering": {"fanim": "work", "hammering": true},
		"a builder stomping (work pose)": {"fanim": "work"},
		"a woodcutter chopping": {"fanim": "work"},
		"a carrier standing at the door": {"fanim": "stand_wood"},
		"a fighter": {"fight": 3},
		"a thrown man": {"thrown": true},
		"a stunned man": {"state": 0x23},
	}
	for name in cases:
		var u: Dictionary = walker.duplicate()
		u.merge(cases[name], true)
		if name == "a stunned man":
			u["state"] = preload("res://sim/Person.gd").STATE_STUNNED
		t.check(not m._walker_lerps(u), "%s is not interpolated" % name)
	# The fighter / worker draw drops any leftover between-turns point, so
	# _place_person reads px/py: within 0 units of the sim point.
	var b := {"px": 5000, "py": 7000, "draw_px": 3000, "draw_py": 7400, "fanim": "work", "node": null}
	m._draw_fighter(b, 0.0)
	var dx := int(b.get("draw_px", b["px"])) - int(b["px"])
	var dy := int(b.get("draw_py", b["py"])) - int(b["py"])
	t.check(dx == 0 and dy == 0, "a builder at his work spot draws at his sim point (off by %d, %d units)" % [dx, dy])
	m.free()
