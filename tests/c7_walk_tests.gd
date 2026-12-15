extends RefCounted
#
# Command 7's walk goes to the command POINT with no arrival box
# (docs/engine/decodes/fetch_wood_stall.md 5). Staged against the real
# PersonCommands + EngineWalk (the same c7_walk Main._ew_begin calls) on a
# straight, unrouted walk. run_tests.gd's test_c7_walk hands itself in as `t`.

const EngineWalk = preload("res://sim/EngineWalk.gd")
const PC = preload("res://sim/PersonCommands.gd")
const PopWorldC = preload("res://sim/World.gd")


func run(t) -> void:
	print("\n[command 7: the walk to the command point]")
	_command_point(t)
	_plain_tree(t)
	_boxed_walk_stalls(t)
	_coast_nudge(t)
	_rewalk(t)


# `boxed` puts the OLD behaviour back: command 3's 0x1b8 box round the cell
# centre, gated one turn in four - the control the fix is held against.
func _rig(t, w, boxed: bool) -> Dictionary:
	var r: Dictionary = t._pc_rig()
	r["w"] = w
	r["pc"].world = w
	r["people"]._world = w
	var pc = r["pc"]
	var people = r["people"]
	pc.walk = func(p: Dictionary, cell: Vector2i) -> void:
		var goal: Vector2i
		var rr: int
		var gate: bool
		if boxed and p.has("ctl_walked"):
			return                    # the control is the ENTRY walk only (no OURS re-walk)
		p["ctl_walked"] = true
		if boxed or not p.has("c7_point"):
			goal = EngineWalk.centre(cell)
			rr = 0x1b8
			gate = true
		else:
			var a: Array = EngineWalk.c7_walk(w, p["c7_point"])
			goal = a[0]
			rr = int(a[1])
			gate = bool(a[2])
		EngineWalk.start(people, p, goal, 48, 0, rr, gate)
		p["flags"] = int(p["flags"]) | EngineWalk.MoverO.F_ARRIVE
	pc.walking = func(p: Dictionary) -> bool: return bool(p.get("ew", false))
	pc.roll_speed = func(_p) -> void: pass
	return r


# Turns the brave until command 7 reaches sub 1 (or `max_t`).
# Returns [sub, turns, px].
func _go(r: Dictionary, b: Dictionary, tree: Vector2i, max_t: int) -> Array:
	var pc = r["pc"]
	var tgt := PC.command_point(tree)
	pc.push(b, PC.new_command(PC.CMD_GATHER, {"x": tgt.x, "y": tgt.y, "flags": 0}))
	var n := 0
	var last := int(b["px"])
	while n < max_t and int(PC.head(b).get("sub", -1)) < 1:
		b["phase"] = n
		pc.step(b)
		if bool(b.get("ew", false)):
			EngineWalk.turn(r["people"], b, r["w"])
			last = int(b["px"])
			if EngineWalk.arrived(b):
				EngineWalk.finish(r["people"], b, Vector2i(-1, -1))
		n += 1
	var sub := int(PC.head(b).get("sub", -1)) if PC.has_command(b) else -1
	return [sub, n, last]


func _spawn(r: Dictionary, sx: int, cy: int, py := -1) -> Dictionary:
	var b: Dictionary = r["people"].spawn(2, 0, sx >> 9, cy)
	b["px"] = sx
	b["py"] = py if py >= 0 else cy * 512 + 0x80
	b["opx"] = sx
	b["opy"] = b["py"]
	return b


func _command_point(t) -> void:
	var p := PC.command_point(Vector2i(63, 29))
	t.eq(p, Vector2i(63 * 512 + 0x80, 29 * 512 + 0x80), "c7: the command point is cell*512 + 0x80 (0x7e80 in column 63)")


# A class-0, solid-land tree in file column 63; a brave coming from x 0x8a00.
func _plain_tree(t) -> void:
	var w = t._spell_flat_world(400)
	var r := _rig(t, w, false)
	r["k"].add_tree(63, 29, -1, 1)
	var b := _spawn(r, 0x8a00, 29)
	var out := _go(r, b, Vector2i(63, 29), 80)
	t.check(out[0] >= 1, "c7 walk: a brave from x 0x8a00 reaches sub 1 at a column-63 tree (sub %d, %d turns)" % [out[0], out[1]])
	t.check(out[1] <= (0x8a00 - 0x7e80) / 48 + 12, "...within distance/speed + a few turns (%d)" % out[1])
	t.check(int(out[2]) < 0x8000, "...and he stopped west of the 0x8000 line (x=0x%x)" % out[2])
	# No arrival box at all: standing ON the goal, the walk's own test still
	# says "not arrived" (the clamp holds him there; command 7's windows end it).
	var a: Array = EngineWalk.c7_walk(w, PC.command_point(Vector2i(63, 29)))
	var u := {"px": a[0].x, "py": a[0].y, "ew_goal": a[0], "ew_r": a[1], "ew_gate": a[2], "phase": 0}
	t.check(not EngineWalk.arrived(u), "c7: the walk has no arrival box (r=0, ungated)")


# The old behaviour as a control: with the 0x1b8 box back he stops east of the
# line and sub 0 never opens.
func _boxed_walk_stalls(t) -> void:
	var w = t._spell_flat_world(400)
	var r := _rig(t, w, true)
	r["k"].add_tree(63, 29, -1, 1)
	var b := _spawn(r, 0x8a00, 29)
	var out := _go(r, b, Vector2i(63, 29), 80)
	t.eq(out[0], 0, "c7 control: the old 0x1b8 box leaves him in sub 0 (stalled)")
	t.check(int(out[2]) >= 0x8000, "...stopped east of the 0x8000 line (x=0x%x)" % out[2])


# 5.3: a COAST source in column 63 nudged +x (dir 6, 0x200) strands him east of
# the line; a diagonal nudge (0x16a per axis, 0x7fea) does not.
func _coast_nudge(t) -> void:
	var w = PopWorldC.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, 400 if x >= 65 else 0)
	t.eq(w.terrain_class(63, 30), 3, "staging: cell (63,30) is the +x coast class (dir 6)")
	var g: Array = EngineWalk.c7_walk(w, PC.command_point(Vector2i(63, 30)))
	t.eq(g[0], Vector2i(0x7e80 + 0x200, 30 * 512 + 0x80), "c7: the dir-6 goal is the point + 0x200 in x (0x8080)")
	var r := _rig(t, w, false)
	r["k"].add_tree(63, 30, -1, 1)
	var b := _spawn(r, 0x8a00, 30)
	var out := _go(r, b, Vector2i(63, 30), 80)
	t.eq(out[0], 0, "c7 5.3: the dir-6 coast source stalls in sub 0 (faithful)")
	t.check(int(out[2]) >= 0x8000, "...on the far side of the line (x=0x%x)" % out[2])
	var w2 = PopWorldC.new()
	for y in range(128):
		for x in range(128):
			w2.set_alt(x, y, 0 if (x <= 64 and y <= 30) else 400)
	t.eq(w2.terrain_class(63, 29), 12, "staging: cell (63,29) is a diagonal coast class")
	var g2: Array = EngineWalk.c7_walk(w2, PC.command_point(Vector2i(63, 29)))
	t.eq(g2[0], Vector2i(0x7e80 + 0x16a, 29 * 512 + 0x80 + 0x16a), "c7: the diagonal goal moves 0x16a on each axis (0x7fea)")
	# Standing at the goal he has walked to (the mover's own coast-cell refusals
	# are not under test): the 0x838 window opens on 0x7fea, and does not on
	# the dir-6 goal 0x8080 (movsx turns it negative).
	var r2 := _rig(t, w2, false)
	r2["k"].add_tree(63, 29, -1, 1)
	var b2 := _spawn(r2, int(g2[0].x), 29, int(g2[0].y))
	r2["pc"].walk = func(_p, _c) -> void: pass
	r2["pc"].walking = func(_p) -> bool: return true
	r2["pc"].push(b2, PC.new_command(PC.CMD_GATHER, {"x": 0x7e80, "y": 29 * 512 + 0x80, "flags": 0}))
	b2["phase"] = 0
	r2["pc"].step(b2)
	t.eq(int(PC.head(b2).get("sub", -1)), 1, "c7 5.3: at the diagonal goal (0x7fea) the window opens: sub 1")
	var b3 := _spawn(r2, 0x8080, 30)
	r2["pc"].push(b3, PC.new_command(PC.CMD_GATHER, {"x": 0x7e80, "y": 30 * 512 + 0x80, "flags": 0}))
	b3["phase"] = 0
	r2["pc"].step(b3)
	t.eq(int(PC.head(b3).get("sub", -1)), 0, "c7 5.3: at the dir-6 goal (0x8080) it never opens: sub 0")


# OURS: a walk dropped under sub 0 (the `ordered` flag cleared by a state
# change) is re-issued, at most every 16 turns, and never from can't-get-there.
func _rewalk(t) -> void:
	var r: Dictionary = t._pc_rig()
	var pc = r["pc"]
	var walks := [0]
	pc.walk = func(_p, _c) -> void: walks[0] += 1
	pc.walking = func(_p) -> bool: return false
	r["k"].add_tree(63, 29, -1, 1)
	var b := _spawn(r, 0x9a00, 29)
	var tgt := PC.command_point(Vector2i(63, 29))
	pc.push(b, PC.new_command(PC.CMD_GATHER, {"x": tgt.x, "y": tgt.y, "flags": 0}))
	for i in range(40):
		b["phase"] = 1                   # odd: the window test never runs
		pc.step(b)
	t.check(walks[0] >= 3 and walks[0] <= 4, "c7 rewalk: a dropped sub-0 walk is re-issued about every 16 turns (%d walks in 40 turns)" % walks[0])
	var walks2: int = walks[0]
	b["state"] = 0x21
	for i in range(40):
		pc.step(b)
	t.eq(walks[0], walks2, "c7 rewalk: never from can't-get-there (0x21)")
