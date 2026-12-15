extends RefCounted
#
# Rows of docs/inferred-audit.md closed by the 2026-11-27 pass (P13's state-31
# half, P18's last items, P101, S20's sub-state 1). Each check fails when the
# new code is reverted.

const EngineWalk = preload("res://sim/EngineWalk.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")


# P101: the engine keeps a person's point (`+0x3d/+0x3f`) whole when a walk, a
# formation or a vehicle lets him go - no routine snaps it to a cell centre -
# so the hand-back keeps `sub` at any distance (EngineWalk.keep_sub). The old
# bounds (0.01 < |sub| <= 1.5 or 1.0) snapped him.
func run_p101(t) -> void:
	print("\n[P101: the sub-cell point is kept whole on the hand-back]")
	var u := {}
	EngineWalk.keep_sub(u, Vector2(1.25, -1.0))
	t.eq(u.get("sub"), Vector2(1.25, -1.0), "P101: a 1.6-cell offset is kept (old bound: <= 1.0 / 1.5)")
	EngineWalk.keep_sub(u, Vector2(0.004, 0.0))
	t.eq(u.get("sub"), Vector2(0.004, 0.0), "P101: ...and a 2-unit one (old bound: > 0.01)")
	EngineWalk.keep_sub(u, Vector2.ZERO)
	t.check(not u.has("sub"), "P101: only an exact zero is the plain centre")
	# Through EngineWalk.finish: an engine walker whose point is 1.75 cells
	# from the order's cell is drawn where he stands, not at that cell's centre.
	var ppl = People.new()
	var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	p["px"] = 41 * 512 + 256 + 384            # 1.75 cells east of (40, 40)
	p["py"] = 40 * 512 + 256
	EngineWalk.finish(ppl, p, Vector2i(40, 40))
	t.eq(p.get("sub", Vector2.ZERO), Vector2(1.75, 0.0),
		"P101: EngineWalk.finish keeps the walker's point 1.75 cells off the order's cell")
	t.eq(float(p.get("fx", 0.0)), 41.75, "P101: ...and draws him there (fx)")


# P18, the done bit's per-type tests (FUN_00436db0 0x436e32..0x436f0d): 0xb and
# 0x19 records whose cell fails FUN_0043d960, 0x1a always; the executor drops a
# done patrol leg from the cycle.
func run_p18(t) -> void:
	run_p18_oracle(t)
	print("\n[P18: the done bit's per-type tests, types 0xb..0x1b]")
	var PC = load("res://sim/PersonCommands.gd")
	var GuardOrder = load("res://sim/GuardOrder.gd")
	var ppl = People.new()
	var pc = PC.new()
	pc.people = ppl
	var g = GuardOrder.new()
	var blocked := {Vector2i(20, 20): true}
	g.walkable = func(cx: int, cy: int) -> bool: return not blocked.has(Vector2i(cx, cy))
	pc.guard = g
	t.check(pc.record_done(PC.new_command(PC.CMD_PATROL, {"cell": Vector2i(20, 20)})),
		"P18: a 0x19 record on a cell failing FUN_0043d960 is done (0x436e74)")
	t.check(not pc.record_done(PC.new_command(PC.CMD_PATROL, {"cell": Vector2i(21, 20)})),
		"P18: ...one on a standable cell is not")
	t.check(pc.record_done(PC.new_command(PC.CMD_GUARD, {"cell": Vector2i(20, 20)})),
		"P18: ...nor is a 0xb spared (same arm, index 0)")
	t.check(pc.record_done(PC.new_command(0x1a, {})), "P18: a 0x1a record is done unconditionally (0x436f0b)")
	t.check(not pc.record_done(PC.new_command(0x11, {"x": 0, "y": 0})),
		"P18: 0xc..0x18 have no test (index 4)")
	# The executor: a patrol of three legs, the middle one blocked, loses it.
	var walked: Array = []
	pc.walk = func(_p, cell: Vector2i) -> void: walked.append(cell)
	pc.walking = func(_p) -> bool: return false
	var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 10, 10)
	p["cmds"] = [PC.new_command(PC.CMD_PATROL, {"cell": Vector2i(10, 10)}),
		PC.new_command(PC.CMD_PATROL, {"cell": Vector2i(20, 20)}),
		PC.new_command(PC.CMD_PATROL, {"cell": Vector2i(12, 10)})]
	p["px"] = 10 << 9
	p["py"] = 10 << 9
	pc.step(p)                                    # leg 1: on its corner, done
	var cells := []
	for c in p["cmds"]:
		cells.append(c["cell"])
	t.eq(str(cells), str([Vector2i(12, 10), Vector2i(10, 10)]),
		"P18: the blocked leg is retired as the pick passes it (0x436802), not put back in the cycle")
	pc.step(p)
	t.check(walked.has(Vector2i(12, 10)) and not walked.has(Vector2i(20, 20)),
		"P18: ...and he is walked to the next live leg, never to the blocked one")


# P18's oracle: gamedata/oracle/cmd_done_types.json is FUN_00436db0 itself, run
# over staged pools (tools/oracle_cases.py case_cmd_done_types).
func run_p18_oracle(t) -> void:
	print("\n[P18: cmd_done_types, the per-type done tests against the exe]")
	var path := "res://gamedata/oracle/cmd_done_types.json"
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s - run tools/oracle_cases.py)" % path)
		return
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	var PC = load("res://sim/PersonCommands.gd")
	var GuardOrder = load("res://sim/GuardOrder.gd")
	var pc = PC.new()
	pc.people = People.new()
	var g = GuardOrder.new()
	var blocked := {}
	g.walkable = func(cx: int, cy: int) -> bool: return not blocked.has(Vector2i(cx, cy))
	pc.guard = g
	var n := 0
	var bad := 0
	var bad_1b := 0
	var bad_del := 0
	for cs in doc["cases"]:
		blocked.clear()
		var recs: Array = (cs as Array).slice(0, (cs as Array).size() - 1)
		var want_del := 0
		for r in recs:
			if int(r[3]) != 0:
				blocked[Vector2i(int(r[1]), int(r[2]))] = true
		for r in recs:
			var ty := int(r[0])
			var done := int(r[5]) != 0
			n += 1
			if ty == 0x1b:
				# Ours holds 0x1b as Worship's, ended when the head sinks (state 0xc).
				if done != (int(r[4]) == 0xc):
					bad_1b += 1
				continue
			if (ty == 0xb or ty == 0x19) and done:
				want_del += 1
			var c: Dictionary = PC.new_command(ty, {"cell": Vector2i(int(r[1]), int(r[2]))})
			if bool(pc.record_done(c)) != done:
				bad += 1
		var dels: Array = cs[(cs as Array).size() - 1]
		if dels.size() != want_del or dels.any(func(sub): return int(sub) != 0x10):
			bad_del += 1
	t.eq(bad, 0, "cmd_done_types: %d records, record_done agrees with the exe on 0xb..0x1a" % n)
	t.eq(bad_1b, 0, "cmd_done_types: a 0x1b is done exactly when its target's state is 0xc (a sinking head)")
	t.eq(bad_del, 0, "cmd_done_types: each failed 0xb / 0x19 deletes the cell's type-10 subtype-0x10 things only")
