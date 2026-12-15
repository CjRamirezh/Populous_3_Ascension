extends RefCounted
#
# QUEUE 2s2, stranded AI people (docs/engine/decodes/stranded_people.md):
# a person stopped on the LAND half of a coast cell is asked the drown test at
# his point, not at the cell centre; and command 0x16 runs from a queue, so the
# FETCH_LOST_PEOPLE ferry's driver can hold [board, move, move] as one ring.
# run_tests.gd's test_stranded_people hands itself in as `t`.

const People = preload("res://sim/People.gd")
const PopWorld = preload("res://sim/World.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const CantGetThere = preload("res://sim/CantGetThere.gd")
const Vehicles = preload("res://sim/Vehicles.gd")


func run(t) -> void:
	print("\n[stranded people: the drown test at the standing point, the queued board]")
	_drown_at_standing_point(t)
	_queued_board(t)
	_unload_onto_coast_water(t)


# A land block x <= 60 at altitude 100: cell 60's quad has land corners on its
# west side and sea on its east, a coast class whose 8x8 coverage is land on
# the west half only.
func _coast_world():
	var w := PopWorld.new()
	for y in range(50, 70):
		for x in range(40, 61):
			w.set_alt(x, y, 100)
	return w


# The first coast cell along row 60 east of the block, and one point on each
# half of it (scanned along the row through its centre).
func _coast_cell(w) -> Dictionary:
	for x in range(55, 70):
		var cls: int = w.terrain_class(x, 60)
		if (int(PopWorld.CLASS_FLAGS[cls]) & PopWorld.CLASS_COAST) == 0:
			continue
		var land := Vector2i(-1, -1)
		var sea := Vector2i(-1, -1)
		for k in range(16, 512, 32):
			var pt := Vector2i(x * 512 + k, 60 * 512 + 256)
			if PopWorld.class_land_at(cls, pt.x, pt.y):
				if land.x < 0:
					land = pt
			elif sea.x < 0:
				sea = pt
		if land.x >= 0 and sea.x >= 0:
			return {"x": x, "cls": cls, "land": land, "sea": sea}
	return {}


func _drown_at_standing_point(t) -> void:
	var w = _coast_world()
	var cc := _coast_cell(w)
	t.check(not cc.is_empty(), "setup: a coast cell with a land half and a water half")
	if cc.is_empty():
		return
	var cx := int(cc["x"])
	var ctr := Vector2i(cx * 512 + 256, 60 * 512 + 256)
	var centre_land: bool = PopWorld.class_land_at(int(cc["cls"]), ctr.x, ctr.y)
	var ppl = People.new()
	var p: Dictionary = ppl.spawn(2, 1, cx, 60)
	p.erase("px")
	p.erase("py")
	var land: Vector2i = cc["land"]
	var sea: Vector2i = cc["sea"]
	p["sub"] = Vector2(float(land.x - ctr.x) / 512.0, 0.0)
	t.check(not ppl.drowns(p, w),
		"a cell walker standing on the land half (sub offset, no engine point) does not drown")
	eq_pt(t, People.sub_point(p), land, "...asked at the point his sub offset names")
	p["sub"] = Vector2(float(sea.x - ctr.x) / 512.0, 0.0)
	t.check(ppl.drowns(p, w), "...and on the water half he does (FUN_004eeff0 at the point)")
	p.erase("sub")
	t.eq(ppl.drowns(p, w), not w.is_walkable(cx, 60),
		"no offset: the cell-centre walkable test, as before")
	p["sub"] = Vector2(float(land.x - ctr.x) / 512.0, 0.0)
	eq_pt(t, CantGetThere.ground_point(p), People.sub_point(p),
		"the 0x21 ground point and the drown test agree on where he stands")
	t.check(true, "(centre of the coast cell reads %s)" % ("land" if centre_land else "water"))


func eq_pt(t, a: Vector2i, b: Vector2i, msg: String) -> void:
	t.check(a == b, "%s (got %s, expected %s)" % [msg, str(a), str(b)])


# PersonCommands._board: the queue's command 0x16.
func _queued_board(t) -> void:
	var pc := PersonCommands.new()
	var calls := []
	pc.board = func(p, vid: int) -> bool:
		calls.append(vid)
		if vid == 9:
			return false                    # may not board it
		p["board"] = vid
		return true
	var p := {"state": 10, "cmds": []}
	pc.push(p, PersonCommands.new_command(PersonCommands.CMD_BOARD, {"target": 4}))
	pc.push(p, PersonCommands.new_command(PersonCommands.CMD_MOVE, {"x": 0x5080, "y": 0x6080}))
	pc.step(p)
	t.check(calls == [4], "first turn: the board walk starts (got %s)" % str(calls))
	t.eq((p["cmds"] as Array).size(), 2, "...and the queue is kept behind it")
	pc.step(p)
	t.eq((p["cmds"] as Array).size(), 2, "walking to the boat: the board is not over")
	t.check(calls == [4], "...and is not restarted")
	p.erase("board")
	p["veh"] = 4
	pc.step(p)
	t.eq((p["cmds"] as Array).size(), 1, "aboard vehicle 4: the board is done")
	t.eq(int((p["cmds"] as Array)[0]["type"]), PersonCommands.CMD_MOVE, "...and the move is next")
	# Refused at the start, or the walk let go: done, the queue moves on.
	var q := {"state": 10, "cmds": []}
	pc.push(q, PersonCommands.new_command(PersonCommands.CMD_BOARD, {"target": 9}))
	pc.step(q)
	t.check(not q.has("cmds") or (q["cmds"] as Array).is_empty(),
		"a vehicle he may not board ends the command at once")
	var r := {"state": 10, "cmds": []}
	pc.push(r, PersonCommands.new_command(PersonCommands.CMD_BOARD, {"target": 5}))
	pc.push(r, PersonCommands.new_command(PersonCommands.CMD_MOVE, {"x": 0x5080, "y": 0x6080}))
	pc.step(r)
	r.erase("board")                         # the vehicle went (`!FUN_004666f0`)
	pc.step(r)
	t.eq((r["cmds"] as Array).size(), 1, "the board walk dropped: the command ends")


# The input that puts a passenger on WATER (stranded_people.md 5): a boat
# beside the coast, unloaded toward its landing point (FUN_00466190), leaps
# 620 units along the bearing to it whatever the distance (vehicles.md 12.9),
# so from most of the boat points near a coast cell he comes down SHORT of a
# landing 0x300 away — on the water half of the coast cell, or in open sea.
# The unload's `+0x10 & 0x1000000` (`unload_grace`) is what keeps the first
# alive in the engine (FUN_004eeff0 0x4ef0bc); open sea drowns him there too.
func _unload_onto_coast_water(t) -> void:
	var w = _coast_world()
	var pe = People.new(null)
	var vs = Vehicles.new(null)
	vs.world = w
	vs.people = pe
	var coast_wet: Array = []
	var open_sea := 0
	var on_land := 0
	for bx in range(61 * 512 + 32, 64 * 512, 96):
		for by in range(59 * 512 + 32, 62 * 512, 160):
			for f in range(0, 0x800, 0x200):
				var V: Dictionary = vs.create(1, 1, bx, by, false)
				V["facing"] = f
				var lp: Dictionary = vs.landing_point(V)
				if not bool(lp["ok"]):
					vs.items.erase(int(V["id"]))
					continue
				var S: Dictionary = pe.spawn(7, 1, bx >> 9, by >> 9)
				vs.board(S, V)
				S["hop"] = 0
				vs.reseat(V)
				vs.unload(V, S, lp["pt"])
				for k in range(16):
					vs.leap_one(S)
					if not vs.leapers.has(S):
						break
				var cls: int = w.terrain_class((int(S["px"]) >> 9) & 127, (int(S["py"]) >> 9) & 127)
				if PopWorld.class_land_at(cls, int(S["px"]), int(S["py"])):
					on_land += 1
				elif (int(PopWorld.CLASS_FLAGS[cls]) & PopWorld.CLASS_COAST) != 0:
					coast_wet.append(S)
				else:
					open_sea += 1
				vs.items.erase(int(V["id"]))
	print("  put-offs near a coast: %d on land, %d on a coast cell's water half, %d in open sea"
		% [on_land, coast_wet.size(), open_sea])
	t.check(coast_wet.size() > 0,
		"a shaman put off toward the landing can come down on a coast cell's water half "
		+ "(%d such, %d on land, %d in open sea)" % [coast_wet.size(), on_land, open_sea])
	if coast_wet.is_empty():
		return
	var S: Dictionary = coast_wet[0]
	S.erase("pz")
	t.check(bool(S.get("unload_grace", false)), "...carrying the unload's grace bit (0x465a72)")
	t.check(not pe.drowns(S, w, true), "...so the drown test spares him there (0x4ef0c6)")
	var bare := S.duplicate()
	bare.erase("unload_grace")
	t.check(pe.drowns(bare, w), "...which is the whole difference: without it he drowns")
	var keep := Vector2i(int(S["px"]), int(S["py"]))
	S["px"] = 50 * 512 + 256
	t.check(not pe.drowns(S, w, true) and not S.has("unload_grace"),
		"the first health check on land clears the grace (0x4ef0e4)")
	S["px"] = keep.x
	S["py"] = keep.y
	t.check(pe.drowns(S, w, true), "...and the same water half drowns him after that")
	var Q: Dictionary = coast_wet[0].duplicate()
	Q["unload_grace"] = true
	Q["px"] = 70 * 512 + 256
	t.check(pe.drowns(Q, w), "the grace never covers OPEN sea (class & 0x3c clear)")
