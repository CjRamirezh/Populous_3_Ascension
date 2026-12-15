extends RefCounted
#
# FORMATIONS (docs/engine/decodes/group_walk.md) held to the three oracle
# fixtures - the engine's own FUN_00501700 / 00501000 / 005018c0, run whole in
# the emulator - case for case. Bodies here; run_tests.gd's test_formations
# hands itself in as `t`.

const Formations = preload("res://sim/Formations.gd")
const FormationWalk = preload("res://sim/FormationWalk.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PersonMover = preload("res://sim/PersonMover.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

const BASE_SPEED := 70            # BRAVE_SPEED on movement class 2 (the fixtures' staging)
# FUN_004d4f40 / FUN_004d3ff0 / FUN_004d4040 / FUN_004edcf0, STUBBED and logged.
var _log: Array = []


class Rng:
	var seed: int
	func _init(s: int) -> void:
		seed = s
	func next() -> int:
		var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
		seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
		return seed


func run(t) -> void:
	print("\n[Formations]")
	_formation(t)
	_think(t)
	_join(t)
	_walk(t)


func _member(idx: int, x: int, y: int, wx: int, wy: int, f76: int, fc: int) -> Dictionary:
	return {"idx": idx, "x": x, "y": y, "wx": wx, "wy": wy, "sx": wx, "sy": wy,
		"f76": f76, "fc": fc, "f39": 0, "f37": 0, "age": 1, "carry": 0, "spd": 0,
		"ab": 0, "u65": 100, "face": 0, "sub": 2, "owner": 0, "state": 0x0a,
		"cmd": true, "mark": false}


# FUN_00501700.
func _formation(t) -> void:
	var doc: Dictionary = t._oracle("group_formation")
	if doc.is_empty():
		return
	var tbl: Array = _ints(doc["table_0x5d6bc8"])
	t.check(Formations.arrow_table() == tbl, "group_formation: the 0x5d6bc8 arrowhead table")
	var bad := 0
	for k0 in doc["cases"]:
		var k: Array = _ints(k0)
		var L := Formations.new_leader(300, 0, int(k[2]), int(k[3]))
		L["form"] = int(k[0])
		L["heading"] = int(k[1])
		Formations.make_offsets(L)
		if L["offs"] != (k[4] as Array):
			bad += 1
	t.check(bad == 0, "group_formation: %d of %d engine cases disagree with ours"
		% [bad, (doc["cases"] as Array).size()])


func _ctx(rng: Rng, vrng: Rng, things: Dictionary) -> Object:
	var f = Formations.new()
	_log = []
	f.thing = func(idx): return things.get(idx, null)
	f.rand = func(): return rng.next()
	f.vrand = func(): return vrng.next()
	f.speed_base = func(_m): return BASE_SPEED
	f.walk_pose = func(m): _log.append(["walk", int(m["idx"]), null])
	f.pose = func(m, row): _log.append(["stand", int(m["idx"]), row])
	f.anim = func(m, a): _log.append(["anim", int(m["idx"]), a])
	f.hop_frames = func(_m): return 0
	f.delete_leader = func(L): _log.append(["del", int(L["idx"]), null])
	return f


# FUN_00501000.
func _think(t) -> void:
	var doc: Dictionary = t._oracle("group_think")
	if doc.is_empty():
		return
	var bad: Array = []
	var cases: Array = doc["cases"]
	for ci in range(cases.size()):
		var k: Array = _ints(cases[ci])
		var rng := Rng.new(int(k[0]))
		var vrng := Rng.new(int(k[1]))
		var things := {}
		var L := Formations.new_leader(300, 0, int(k[2]), int(k[3]))
		L["heading"] = int(k[4])
		L["form"] = int(k[5])
		L["t61"] = int(k[6])
		L["t66"] = int(k[7])
		L["pace"] = int(k[8])
		L["sub"] = 2
		Formations.make_offsets(L)
		var n := 0
		for row in (k[9] as Array):
			var m := _member(int(row[0]), int(row[2]), int(row[3]), int(row[4]),
				int(row[5]), int(row[6]), int(row[7]))
			m["f39"] = int(row[8])
			m["f37"] = int(row[9])
			m["age"] = int(row[10])
			m["carry"] = int(row[11])
			m["spd"] = int(row[12])
			things[int(row[0])] = m
			(L["slots"] as Array)[int(row[1])] = int(row[0])
			n += 1
		L["count"] = n
		L["free"] = Formations.first_free(L)
		var f = _ctx(rng, vrng, things)
		f.think(L)
		var why := _think_diff(k, L, things, rng, vrng)
		if why != "":
			bad.append([ci, why])
	for b in bad.slice(0, 5):
		printerr("    group_think case %d: %s" % [b[0], b[1]])
	t.check(bad.is_empty(), "group_think (%s): %d of %d engine cases disagree with ours"
		% [String(doc["function"]), bad.size(), cases.size()])


func _think_diff(k: Array, L: Dictionary, things: Dictionary, rng: Rng, vrng: Rng) -> String:
	var out_m: Array = k[10]
	for r in out_m:
		var m: Dictionary = things[int(r[0])]
		var got := [int(r[0]), m["sx"], m["sy"], m["spd"], m["f76"], m["ab"], m["f39"],
			m["f37"], int(m["fc"]) & 0x1080]
		if got != r:
			return "member %d: engine %s ours %s" % [int(r[0]), str(r), str(got)]
	var ol: Array = k[11]
	var lgot := [L["x"], L["y"], L["t61"], L["t66"], L["form"], L["count"], L["free"],
		L["slots"], L["offs"]]
	if lgot != ol:
		return "leader: engine %s ours %s" % [str(ol), str(lgot)]
	if _log != (k[12] as Array):
		return "calls: engine %s ours %s" % [str(k[12]), str(_log)]
	if rng.seed != int(k[13]) or vrng.seed != int(k[14]):
		return "rng after: engine %d/%d ours %d/%d" % [int(k[13]), int(k[14]), rng.seed, vrng.seed]
	return ""


# FUN_005018c0.
func _join(t) -> void:
	var doc: Dictionary = t._oracle("group_join")
	if doc.is_empty():
		return
	var bad: Array = []
	var cases: Array = doc["cases"]
	for ci in range(cases.size()):
		var k: Array = _ints(cases[ci])
		var things := {}
		var order: Array = []
		var p := _member(1, int(k[0]), int(k[1]), int(k[3]), int(k[4]), int(k[9]), int(k[7]))
		p["face"] = int(k[2])
		p["ab"] = int(k[5])
		p["spd"] = int(k[6])
		p["u65"] = int(k[8])
		things[1] = p
		order.append(1)
		for o in (k[10] as Array):
			var m := _member(int(o[0]), int(o[1]), int(o[2]), int(o[3]), int(o[4]),
				int(o[8]), 0)
			m["sub"] = int(o[5])
			m["owner"] = int(o[6])
			m["state"] = int(o[7])
			m["cmd"] = int(o[9]) != 0
			m["spd"] = 0x48
			things[int(o[0])] = m
			order.append(int(o[0]))
		var f = _ctx(Rng.new(0), Rng.new(0), things)
		var cells := {}
		for idx in order:        # each cell's list walks in the order given
			var m: Dictionary = things[idx]
			var key := Vector2i((int(m["x"]) >> 9) & 127, (int(m["y"]) >> 9) & 127)
			if not cells.has(key):
				cells[key] = []
			(cells[key] as Array).append(idx)
		f.at_cell = func(cx, cy): return cells.get(Vector2i(cx, cy), [])
		# the leaders, list head first: the fixture links them head-inserted
		var by_idx := {}
		for lr in (k[11] as Array):
			var L := Formations.new_leader(int(lr[0]), 0, int(lr[1]), int(lr[2]))
			L["heading"] = int(lr[3])
			L["form"] = int(lr[4])
			L["sub"] = int(lr[5])
			L["pace"] = 68              # _grp_leader's default +0x5f
			Formations.make_offsets(L)
			var used := int(lr[6])
			for s in range(used):
				(L["slots"] as Array)[s] = 400 + s
			L["count"] = used
			L["free"] = used
			L["wx"] = int(lr[7])
			L["wy"] = int(lr[8])
			f.chain.push_front(L)
			by_idx[int(lr[0])] = L
		var made: Array = []
		f.create = func(owner, x, y):
			var N := Formations.new_leader(250, owner, x, y)
			made.append(N)
			return N
		f.join(p)
		var why := _join_diff(k, order, things, by_idx, made)
		if why != "":
			bad.append([ci, why])
	for b in bad.slice(0, 5):
		printerr("    group_join case %d: %s" % [b[0], b[1]])
	t.check(bad.is_empty(), "group_join (%s): %d of %d engine cases disagree with ours"
		% [String(doc["function"]), bad.size(), cases.size()])


func _lstate(L: Dictionary) -> Array:
	return [L["idx"], L["wx"], L["wy"], L["heading"], L["sub"], L["pace"], L["count"],
		L["free"], L["slots"], L["offs"]]


func _join_diff(k: Array, order: Array, things: Dictionary, by_idx: Dictionary,
		made: Array) -> String:
	var out_p: Array = k[12]
	for i in range(order.size()):
		var m: Dictionary = things[order[i]]
		var got := [int(m["idx"]), m["ab"], m["f76"], int(m["fc"]) & 0x200000, m["spd"],
			0x10 if bool(m["mark"]) else 0]
		if got != out_p[i]:
			return "person %d: engine %s ours %s" % [int(order[i]), str(out_p[i]), str(got)]
	var out_l: Array = k[13]
	for lr in out_l:
		var got2 := _lstate(by_idx[int(lr[0])])
		if got2 != lr:
			return "leader %d: engine %s ours %s" % [int(lr[0]), str(lr), str(got2)]
	if k[14] == null:
		if not made.is_empty():
			return "founded a leader the engine did not"
	else:
		if made.is_empty():
			return "did not found the leader the engine did"
		var gn := _lstate(made[0])
		if gn != k[14]:
			return "new leader: engine %s ours %s" % [str(k[14]), str(gn)]
	return ""


# JSON hands every number back as a float; the engine words are ints.
static func _ints(v):
	if v is Array:
		var out: Array = []
		for e in v:
			out.append(_ints(e))
		return out
	if v is float:
		return int(v)
	return v


# The game glue (sim/FormationWalk.gd) on real People: eight braves ordered the
# same way from one cell found a leader, spread into the block, and walk it.
func _walk(t) -> void:
	var run := func(enabled: bool) -> Dictionary:
		var ppl = People.new()
		ppl._world = t._mover_land()
		var fw = FormationWalk.new(ppl)
		fw.speed_base = {2: BASE_SPEED}
		fw.enabled = enabled
		var crowd: Array = []
		for i in range(8):
			var u: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
			u["ordered"] = true
			u["ox"] = 70
			u["oy"] = 40
			u["path"] = [Vector2i(70, 40)]
			u["path_i"] = 0
			u["t"] = 1.0
			crowd.append(u)
		for turn in range(60):
			for u in crowd:
				u["phase"] = (int(u["phase"]) + 1) & 0xff      # People.turn's +0x2e++
			fw.turn()
		return {"crowd": crowd, "fw": fw, "ppl": ppl}
	var on: Dictionary = run.call(true)
	var members: Array = (on["crowd"] as Array).filter(func(u): return bool(u.get("g_mem", false)))
	t.check(members.size() >= 6, "formations: eight braves ordered alike from one cell form up (%d members)" % members.size())
	t.check((on["fw"] as FormationWalk).stats["founded"] >= 1, "...a leader was founded")
	var xs: Array = members.map(func(u): return int(u["px"]))
	var ys: Array = members.map(func(u): return int(u["py"]))
	t.check(xs.max() - xs.min() >= 288 or ys.max() - ys.min() >= 288,
		"...and they spread into the block, 288 units apart, not stacked on one point")
	t.check(xs.min() > 40 * 512 + 256 + 200, "...which walked east along the leader's fixed heading")
	var off: Dictionary = run.call(false)
	t.check((off["crowd"] as Array).all(func(u): return not bool(u.get("g_mem", false))),
		"No Formations (enabled = false): nobody joins")
	# A member whose order ends is out of the group; the leader drops him next turn.
	var m0: Dictionary = members[0]
	m0["ordered"] = false
	(on["fw"] as FormationWalk).turn()
	t.check(not bool(m0.get("g_mem", false)), "a member whose order ended leaves the group")
	# The instant turn (group_walk §5, D14 of unmapped/0x401000-0x460000.md):
	# append sets `+0x0c |= 0x200000`, and the PERSON mover FUN_004e6d00 skips
	# its movclass clamp on it (`test eax, 0x200800 ; jne 0x4e6f8e` at 0x4e6e7c).
	t.check(members.slice(1).all(func(u): return (int(u["flags"]) & PersonMover.F_SNAP) != 0),
		"every member carries the instant-turn bit 0x200000")
	t.check((int(m0["flags"]) & PersonMover.F_SNAP) == 0, "...and a member who leaves loses it")
	var mv = (on["ppl"] as People).mover
	mv.world = (on["ppl"] as People)._world
	mv.people = on["ppl"]
	var turn_once := func(snap: bool) -> int:
		var u: Dictionary = (members[1] as Dictionary).duplicate(true)
		u["facing"] = 0
		u["hop"] = 0
		u["speed"] = 0
		u["dest"] = Vector2i((int(u["px"]) - 1024) & 0xffff, int(u["py"]) & 0xffff)
		var f := (int(u["flags"]) & ~(PersonMover.F_ANGLE | PersonMover.F_SIDESTEP | PersonMover.F_SLIDE
			| PersonMover.F_HELD | PersonMover.F_SNAP)) | PersonMover.F_STEER
		u["flags"] = f | (PersonMover.F_SNAP if snap else 0)
		mv.physics(u)
		return int(u["facing"]) & 0x7ff
	var want := Phys.bearing(-1024, 0) & 0x7ff
	t.eq(want, 0x600, "(staging: the steer point is due -x, bearing 0x600, a 0x200 turn from facing 0)")
	t.eq(turn_once.call(true), want, "a member's facing snaps the whole 0x200 in ONE turn (0x4e6f93, unclamped)")
	var clamped: int = turn_once.call(false)
	t.check(clamped == 256 or clamped == 0x800 - 256,
		"...where without 0x200000 the mover clamps it to 256 (0x4e6ef5): got 0x%x" % clamped)
	# Main reaches the module.
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("formations.turn()") and main_src.contains("formations.on_command(u)")
		and main_src.contains("_draw_wild(u, delta)") and main_src.contains("Worship.KIND_GARGOYLE: [\"obj019\""),
		"Main runs the formation turn, the command-start leave, draws members, and the gargoyle is obj019")
