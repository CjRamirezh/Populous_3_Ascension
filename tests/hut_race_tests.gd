extends RefCounted
#
# Level 1's hut race (docs/engine/decodes/level1_hut_race.md): the pieces of a
# newborn's and a fetcher's walk that decide which of two huts breeds the third
# birth and upgrades first. run_tests.gd's test_hut_race hands itself in as `t`.
#
#   1. command 8 sub 4 faces the walker at the front point AT ONCE
#      (FUN_00434610 0x434c4e..0x434c79) - EngineWalk.face_way_in, and
#      Main._begin_walk_in calling it;
#   2. a person the engine puts INSIDE a footprint (a newborn at the front
#      point, the upgrade fetch's lodger put back where he went in) walks out on
#      the mover, not the cell glide - Main._ew_on_foreign_footprint;
#   3. a plan's door cell keeps idlers off (cell flag 0x4000) from the shape's
#      create to the shape's DELETE (FUN_004b8070 / FUN_004ba410), through the
#      completion and the stand-clear - Idle.plan_event;
#   4. a finished crew's point (+0x68 = FUN_00432520(FUN_00409dd0(plan)), the
#      door point one cell +x) and the slot search round it (FUN_004d5120),
#      held to the exe by the crew_gather and slot_find oracles, and the
#      walk there (state 17's entry FUN_004d6f90) by stand17;
#   5. every job-7 walk is ROUTED (FUN_004e9d80: steps 2, 1, 0x18, 0x32; step
#      3 only beyond 0x138 of the door) and arrives against +0x4f as
#      FUN_004e9e80 left it (level1_hut_race.md 9).
#   6. state 17's walk ends on entering the goal's CELL, every turn
#      (FUN_004d3dd0, oracle s17_arrive), not on a command's box; reaching a
#      slot draws the state-enter speed rolls (FUN_004d2740); a newborn's first
#      think turns him toward his create heading before the walk
#      (level1_hut_race.md 12).

const PopWorld = preload("res://sim/World.gd")
const EngineWalk = preload("res://sim/EngineWalk.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const MoverO = preload("res://sim/PersonMover.gd")
const Buildings = preload("res://sim/Buildings.gd")
const Idle = preload("res://sim/Idle.gd")
const Construction = preload("res://sim/Construction.gd")


class FakeConstruction:
	var plans := {}
	func get_plan(id: int):
		return plans.get(id, null)


func run(t) -> void:
	print("\n[level 1 hut race: the walk in, the walk out, the doorway, the crew point]")
	_face_way_in(t)
	_oracle_crew_gather(t)
	_oracle_slot_find(t)
	_oracle_stand17(t)
	_oracle_crew_buckets(t)
	var c = load("res://sim/GameConstants.gd").new()
	if not c.load_file():
		t.skipped += 1
		print("  SKIP: no gamedata/constants.json")
		return
	var b = Buildings.new(c)
	if not b.has_data():
		t.skipped += 1
		print("  SKIP: no footprints.json")
		return
	_keep_off(t, b)
	_begin_walk_in_faces(t, b)
	_inside_walks_on_mover(t, b)
	_crew_point_wiring(t, b)
	_joiner_walks_in(t, b)
	_hauler_walks_routed(t, b)
	_fetch_c6_wiring(t, b)
	_state17_arrival(t)
	_newborn_first_think(t)
	_one_game_rng(t)


# 0x434c09..0x434c79: dx = front.x - pos.x, dy = front.y - pos.y, each as a
# signed 16-bit word; bearing = atan(dx, -dy) & 0x7ff into +0x5d; +0x57 too
# under flag 0x80; +0x26 = bearing, +0x400 under flag 0x8000.
func _face_way_in(t) -> void:
	var bad := 0
	var n := 0
	for dx in [-1400, -700, -112, -1, 0, 1, 64, 300, 1536, 0x7fff, -0x7fff]:
		for dy in [-1536, -128, 0, 62, 128, 900, 0x7ff0]:
			for fl in [0, MoverO.F_ANGLE, MoverO.F_DRAWN_FLIP, MoverO.F_ANGLE | MoverO.F_DRAWN_FLIP]:
				var pos := Vector2i(30000, 25000)
				var front := Vector2i((pos.x + dx) & 0xffff, (pos.y + dy) & 0xffff)
				var u := {"flags": fl, "facing": 1024, "panic_dir": 77, "drawn": 5}
				EngineWalk.face_way_in(u, pos, front)
				var want := Phys.atan_engine(Phys.s16(dx), -Phys.s16(dy)) & 0x7ff
				var ok := int(u["facing"]) == want
				ok = ok and int(u["panic_dir"]) == (want if (fl & MoverO.F_ANGLE) != 0 else 77)
				ok = ok and int(u["drawn"]) == ((want + 0x400) & 0x7ff if (fl & MoverO.F_DRAWN_FLIP) != 0 else want)
				n += 1
				if not ok:
					bad += 1
	t.eq(bad, 0, "face_way_in writes 0x434c4e..0x434c79's bearing (+0x5d, +0x57, +0x26) on %d cases" % n)


func _keep_off(t, b) -> void:
	var w := PopWorld.new()
	var idle = Idle.new()
	idle.world = w
	idle.buildings = b
	var co := FakeConstruction.new()
	# A plan record door_cell can read: no model, so the door is the anchor's
	# fallback - whatever cell it names, it is the one the event marks.
	co.plans[7] = {"gx": 40, "gy": 40, "angle": 0, "model": "obj145", "subtype": 1}
	idle.plan_event({"kind": "placed", "plan": 7}, co)
	var dc: Vector2i = b.door_cell(co.plans[7])
	if dc.x < 0:
		dc = Vector2i(40, 40)
	var marked := w.keep_off_at(dc.x, dc.y)
	t.check(marked, "a placed plan keeps idlers off its door cell (FUN_004b8070, 0x4b8135)")
	idle.plan_event({"kind": "complete", "plan": 7}, co)
	t.check(w.keep_off_at(dc.x, dc.y) == marked,
		"...and still does once the wood is in: the plan lives through the stand-clear")
	idle.plan_event({"kind": "deleted", "plan": 7}, co)
	t.check(not w.keep_off_at(dc.x, dc.y), "...until the shape is deleted (FUN_004ba410, 0x4ba459)")
	idle.plan_event({"kind": "repair", "plan": 7}, co)
	t.check(w.keep_off_at(dc.x, dc.y) == marked,
		"a repair or upgrade plan made by FUN_00498140 marks it too (0x4edaa5 -> 0x4b8070)")
	idle.plan_event({"kind": "abandoned", "plan": 7}, co)
	t.check(not w.keep_off_at(dc.x, dc.y), "...and a cancel clears it")


# Main._begin_walk_in on a hut's door: the walker is turned at the front point
# before his first step (a facing that pointed away used to arc him round for
# four turns at 256 a turn).
func _begin_walk_in_faces(t, b) -> void:
	b.register(1, "obj145", 64, 64, 0, 1, 0)
	b.set_capacity(1, 3)
	var hut: Dictionary = b.get_building(1)
	var fp = b.door_point(hut, "front_grid")
	var dp: Vector2i = b.door_units(hut)
	if fp == null or dp.x < 0:
		t.check(false, "obj145 has a front point and a door")
		return
	var m = load("res://Main.gd").new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	m.buildings = b
	m.people = load("res://sim/People.gd").new()
	var node := Node3D.new()
	var u := {"node": node, "gx": dp.x >> 9, "gy": dp.y >> 9, "px": dp.x, "py": dp.y,
		"fx": float(dp.x) / 512.0 - 0.5, "fy": float(dp.y) / 512.0 - 0.5,
		"subtype": 2, "owner": 0, "kind": "brave", "flags": 0, "phase": 0,
		"state": 10, "facing": 0, "t": 1.0}
	var front := Vector2i(int(round((fp as Vector2).x * 512.0)), int(round((fp as Vector2).y * 512.0)))
	var want := Phys.bearing(Phys.s16(front.x - dp.x), Phys.s16(front.y - dp.y))
	u["facing"] = (want + 0x400) & 0x7ff                 # facing straight away
	var ok: bool = m._begin_walk_in(u, 1, hut)
	t.check(ok, "the walk in starts")
	t.eq(int(u.get("facing", -1)), want, "...faced at the front point before his first step (0x434c6b)")
	node.free()
	m.free()


func _inside_walks_on_mover(t, b) -> void:
	b.register(2, "obj145", 80, 80, 0, 1, 0)
	var m = load("res://Main.gd").new()
	m.buildings = b
	var mk: Array = b.marker_offsets("obj145", 0)
	if mk.is_empty():
		t.check(false, "obj145 has marker cells")
		m.free()
		return
	var c := Vector2i(80 + int(mk[0][0]), 80 + int(mk[0][1]))
	var u := {"gx": c.x, "gy": c.y, "px": c.x * 512 + 256, "py": c.y * 512 + 256,
		"fx": float(c.x), "fy": float(c.y), "t": 1.0, "flags": 0}
	t.check(bool(m._ew_on_foreign_footprint(u)),
		"someone standing on a marker cell takes his first steps on the glide (ours, waypoint_step.md 4)")
	u["engine_inside"] = true
	t.check(not bool(m._ew_on_foreign_footprint(u)),
		"...but a person the ENGINE put there (newborn, fetcher put back) walks out on the mover")
	# The mark lasts until he is off the obstruction cells, not for one walk:
	# the fetcher's command 7 starts a second walk two turns after the first
	# (level1_hut_race.md 8), and it must foot-escape too.
	t.check(not bool(m._ew_on_foreign_footprint(u)) and bool(u.get("engine_inside", false)),
		"...for every walk he starts while still on the marker cells")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var bi := src.find("func _ew_begin(u) -> void:")
	var body := src.substr(bi, src.find("\nfunc ", bi + 10) - bi) if bi >= 0 else ""
	t.check(bi >= 0 and body.find("engine_inside") < 0,
		"...and starting a walk does not spend the mark (_ew_begin leaves it alone)")
	var off := Vector2i(80 + 6, 80 + 6)
	while b.blocks_cell(off.x, off.y):
		off.x += 1
	u["gx"] = off.x
	u["gy"] = off.y
	u["px"] = off.x * 512 + 256
	u["py"] = off.y * 512 + 256
	t.check(not bool(m._ew_on_foreign_footprint(u)) and not u.has("engine_inside"),
		"...the mark goes once he stands off the marker cells")
	u["gx"] = c.x
	u["gy"] = c.y
	u["px"] = c.x * 512 + 256
	u["py"] = c.y * 512 + 256
	t.check(bool(m._ew_on_foreign_footprint(u)),
		"...and a later walk from a marker cell glides again (ours)")
	m.free()


# --- §6: the finished crew's point and the slot search ------------------------

class SlotWorld:
	var cells := {}                          # Vector2i -> [flags, cls, alt]
	func _c(x: int, y: int) -> Array:
		return cells.get(Vector2i(x & 127, y & 127), [0, 0, 0])
	func get_alt(x: int, y: int) -> int:
		return int(_c(x, y)[2])
	func is_walkable(x: int, y: int) -> bool:
		return int(_c(x, y)[1]) == 0         # class 0: byte0 & 1; class 1: none
	func no_entry_at(x: int, y: int) -> bool:
		return (int(_c(x, y)[0]) & 0x4) != 0
	func keep_off_at(x: int, y: int) -> bool:
		return (int(_c(x, y)[0]) & 0x4000) != 0
	func obstacle_flag(x: int, y: int) -> bool:
		return (int(_c(x, y)[0]) & 0x2) != 0


class SlotBuildings:
	var w = null
	func blocks_cell(x: int, y: int) -> bool:
		return (int(w._c(x, y)[0]) & 0x200) != 0


class SlotPeople:
	var by_cell := {}
	func at_cell(x: int, y: int) -> Array:
		return by_cell.get(Vector2i(x & 127, y & 127), [])


func _fixture(t, name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s — run tools/oracle_cases.py)" % path)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	return doc if doc is Dictionary else {}


# FUN_00409dd0 + FUN_00432520, case for case: Construction.plan_door_raw,
# crew_slide and building_door_raw (the swap when the point lands on a
# building's marker cell).
func _oracle_crew_gather(t) -> void:
	var doc := _fixture(t, "crew_gather")
	if doc.is_empty():
		return
	var bad := 0
	var n := 0
	for k in doc["cases"]:
		n += 1
		var door := Construction.plan_door_raw(int(k[0]), int(k[1]), int(k[2]), int(k[3]))
		var pt := Construction.crew_slide(door, int(k[4]))
		var ok := pt.x == int(k[6]) and pt.y == int(k[7])
		var g := pt
		if k[5] is Array:
			var bl: Array = k[5]
			g = Construction.building_door_raw(int(bl[0]), int(bl[1]), int(bl[2]),
				int(bl[3]), int(bl[4]), int(bl[5]))
		ok = ok and g.x == int(k[8]) and g.y == int(k[9])
		if not ok:
			bad += 1
			if bad <= 3:
				print("    crew_gather case %s: ours pt %s gather %s" % [str(k), str(pt), str(g)])
	t.check(n > 0 and bad == 0,
		"crew_gather: %d of %d engine cases disagree (FUN_00409dd0 + FUN_00432520)" % [bad, n])


# FUN_004ba260, case for case: Construction.crew_buckets (counts per job and
# the free list) over crews of every state / job / +0xaa mix.
func _oracle_crew_buckets(t) -> void:
	var doc := _fixture(t, "crew_buckets")
	if doc.is_empty():
		return
	var bad := 0
	var n := 0
	for k in doc["cases"]:
		n += 1
		var crew: Array = []
		for r in k[0]:
			# `i`: equal dicts compare equal, so name each man for the find below
			crew.append({"state": int(r[0]), "job": int(r[1]), "c6_aa": int(r[2]), "i": crew.size()})
		var got: Array = Construction.crew_buckets(crew)
		var counts: Dictionary = got[0]
		var ok := true
		for j in range(10):
			if int(counts.get(j, 0)) != int(k[1][j]):
				ok = false
		var fl: Array = []
		for m in got[1]:
			fl.append(int(m["i"]))
		if fl.size() != (k[2] as Array).size():
			ok = false
		else:
			for i in range(fl.size()):
				if fl[i] != int(k[2][i]):
					ok = false
		if not ok:
			bad += 1
			if bad <= 3:
				print("    crew_buckets case %s: ours %s free %s" % [str(k), str(counts), str(fl)])
	t.check(n > 0 and bad == 0,
		"crew_buckets: %d of %d engine cases disagree (FUN_004ba260)" % [bad, n])


# FUN_004d5120, case for case, against Idle.find_slot over a staged world.
func _oracle_slot_find(t) -> void:
	var doc := _fixture(t, "slot_find")
	if doc.is_empty():
		return
	var bad := 0
	var n := 0
	for k in doc["cases"]:
		n += 1
		var w := SlotWorld.new()
		for c in k[2]:
			w.cells[Vector2i(int(c[0]) & 127, int(c[1]) & 127)] = [int(c[2]), int(c[3]), int(c[4])]
		var bl := SlotBuildings.new()
		bl.w = w
		var pp := SlotPeople.new()
		for q in k[3]:
			var on := Vector2i(int(q[0]) & 127, int(q[1]) & 127)
			var rec := {"gx": on.x, "gy": on.y}
			if (int(q[4]) & 1) != 0:
				rec["stand"] = {"has": true, "cell": Vector2i(int(q[2]) & 127, int(q[3]) & 127),
					"slot": int(q[5]) & 0xf, "lay": int(q[5]) >> 4}
			if not pp.by_cell.has(on):
				pp.by_cell[on] = []
			pp.by_cell[on].append(rec)
		var idle = Idle.new()
		idle.world = w
		idle.buildings = bl
		idle.people = pp
		var off: Array = k[1]
		var me := {"gx": (40 * 512 + int(off[0])) >> 9, "gy": (40 * 512 + int(off[1])) >> 9,
			"facing": int(k[0])}
		var f: Array = idle.find_slot(me)
		var ok := (not f.is_empty()) == (int(k[4]) != 0)
		if ok and not f.is_empty():
			var c: Vector2i = f[0]
			var w80 := (c.x * 2) | ((c.y * 2) << 8)
			var w82 := int(f[1]) | (int(f[2]) << 4)
			ok = w80 == int(k[5]) and w82 == int(k[6])
		if not ok:
			bad += 1
			if bad <= 3:
				print("    slot_find case face=%d: ours %s engine found=%d w80=%x w82=%x" % [
					int(k[0]), str(f), int(k[4]), int(k[5]), int(k[6])])
	t.check(n > 0 and bad == 0,
		"slot_find: %d of %d engine cases disagree with Idle.find_slot (FUN_004d5120)" % [bad, n])


# FUN_004d6f90, case for case, against Idle.idle_dest_cell (and through it
# Idle.stand_cell_near / standable): where a man whose +0x68 is the given point
# walks on entering state 17, and whether he is already there (state 19 at
# once, 0x4d711c..0x4d71a5). The crew point's walk (level1_hut_race.md 11).
func _oracle_stand17(t) -> void:
	var doc := _fixture(t, "stand17")
	if doc.is_empty():
		return
	var bad := 0
	var n := 0
	for k in doc["cases"]:
		n += 1
		var w := SlotWorld.new()
		for c in k[2]:
			w.cells[Vector2i(int(c[0]) & 127, int(c[1]) & 127)] = [int(c[2]), int(c[3]), 0]
		var bl := SlotBuildings.new()
		bl.w = w
		var idle = Idle.new()
		idle.world = w
		idle.buildings = bl
		var off: Array = k[0]
		var pos: Array = k[1]
		var me := {"gx": (int(pos[0]) >> 9) & 127, "gy": (int(pos[1]) >> 9) & 127,
			"idle_dest": Vector2i(40 * 512 + int(off[0]), 40 * 512 + int(off[1]))}
		var to: Vector2i = idle.stand_cell_near(Vector2i(40 + (int(off[0]) >> 9), 40 + (int(off[1]) >> 9)))
		var dest: Vector2i = idle.idle_dest_cell(me)
		var e68 := Vector2i(int(k[3]), int(k[4]))
		var arrived := int(k[6]) == 0x13
		var ok := to.x >= 0 and Vector2i(to.x * 512 + 256, to.y * 512 + 256) == e68
		ok = ok and (k[5] as Array).size() == 1
		ok = ok and (dest == Vector2i(-1, -1)) == arrived and (arrived or dest == to)
		if not ok:
			bad += 1
			if bad <= 3:
				print("    stand17 case off=%s pos=%s: ours to=%s dest=%s engine +0x68=%s state=%x" % [
					str(off), str(pos), str(to), str(dest), str(e68), int(k[6])])
	t.check(n > 0 and bad == 0,
		"stand17: %d of %d engine cases disagree with Idle.idle_dest_cell (FUN_004d6f90)" % [bad, n])


# Command 6 writes job 1 for EVERY joiner (0x495642) and job 1 hands him to
# job 2 only on arrival; job 2's entry raises +0xaa (0x49593d) and only its
# steps 1, 3 and 0x17 lower it - so a man walking in is never on the hauling
# allocation's free list (FUN_004ba260). level1_hut_race.md 8.
func _joiner_walks_in(t, b) -> void:
	var c = load("res://sim/GameConstants.gd").new()
	c.load_file()
	var con = Construction.new(c, b.types)
	con._buildings = b
	var id: int = con.place(1, 64, 48, 0x400, 0, b, "obj145")
	var m := {"subtype": 2, "owner": 0, "gx": 70, "gy": 52}
	con.join(id, m)
	t.eq(int(m.get("job", -1)), Construction.JOB_IDLE,
		"without the engine walk (the cell-level stand-in) a non-carrier still starts on job 2")
	con._people = {"mover": 1}
	con._world = PopWorld.new()
	var m2 := {"subtype": 2, "owner": 0, "gx": 70, "gy": 52}
	con.join(id, m2)
	t.eq(int(m2.get("job", -1)), Construction.JOB_ARRIVE,
		"on engine positions EVERY joiner starts on job 1 (0x495642), not only a carrier")
	var p: Dictionary = con.get_plan(id)
	t.check(not (con._free_crew(p) as Array).has(m2),
		"...and a man on job 1 is not on the free list")
	m2["job"] = Construction.JOB_IDLE
	m2["c6_aa"] = 1
	t.check(not (con._free_crew(p) as Array).has(m2) and int(con._job_counts(p).get(0, 0)) == 1,
		"job 2 with +0xaa up (the far walk to the door, step 0x36) is counts[0], not free")
	m2["c6_aa"] = 0
	t.check((con._free_crew(p) as Array).has(m2), "...free once +0xaa is down")
	var src := FileAccess.get_file_as_string("res://sim/Construction.gd")
	var fi := src.find("func _work_idle_free(")
	var body := src.substr(fi, src.find("\nfunc ", fi + 10) - fi)
	t.check(body.find('m["c6_aa"] = 1') >= 0,
		"job 2's (re)entry raises +0xaa (0x49593d)")
	var li := body.find("step == IDLE_DOOR or step == IDLE_FRONT or step == IDLE_MILL")
	var line := body.substr(li, body.find("\n", li) - li) if li >= 0 else ""
	t.check(li >= 0 and line.find("IDLE_DOOR_FAR") < 0 and line.find("IDLE_WORK") < 0,
		"...steps 1, 3 and 0x17 lower it, and the far walk 0x36 does not")


# The wiring: a crew member who joins gets the crew point (+0x68), keeps it
# through the job, and on release it becomes his idle destination; a new
# command (leave) drops it; Idle walks him to the first standable cell round
# it and only then stands.
func _crew_point_wiring(t, b) -> void:
	var c = load("res://sim/GameConstants.gd").new()
	c.load_file()
	var con = Construction.new(c, b.types)
	con._buildings = b
	var id: int = con.place(1, 64, 48, 0x400, 0, b, "obj145")
	var p: Dictionary = con.get_plan(id)
	var door: Vector2i = con.plan_points(p)[0]
	var want := Vector2i((door.x + 512) & 0xffff, door.y)
	t.eq(con.crew_dest(p), want, "a plan's crew point is its door point one cell along +x, whatever its facing (+0x26 = 0)")
	var m := {"subtype": 2, "owner": 0, "gx": 64, "gy": 51, "carrying": 100}
	t.check(con.join(id, m), "staged: a brave joins")
	t.eq(m.get("crew_dest"), want, "...and job 1's entry gives him that +0x68")
	con._release(m)
	t.eq(m.get("idle_dest"), want, "the command's end leaves +0x68 there (flag 0x100): his idle destination")
	t.eq(int(m.get("carrying", 0)), 100, "...and he keeps his load")
	var m2 := {"subtype": 2, "owner": 0, "gx": 64, "gy": 51}
	con.join(id, m2)
	con.leave(id, m2)
	t.check(not m2.has("idle_dest"), "a new command (leave) replaces it")
	# Idle: walk to the first standable cell round the point, then stand there.
	var w := PopWorld.new()
	for y in range(40, 60):
		for x in range(55, 75):
			w.set_alt(x, y, 200)
	var idle = Idle.new()
	idle.world = w
	var dc := Vector2i((want.x >> 9) & 127, (want.y >> 9) & 127)
	var here := {"gx": 60, "gy": 60, "idle_dest": want}
	t.eq(idle.idle_dest_cell(here), dc, "Idle walks a released man to the crew point's cell")
	here["gx"] = dc.x
	here["gy"] = dc.y
	t.eq(idle.idle_dest_cell(here), Vector2i(-1, -1), "...and stands once he is on it")
	# State 17's entry: the FIRST STANDABLE cell round the point (rings 0..31),
	# not the point's own cell when that cell is water.
	for oy in range(-2, 4):
		for ox in range(-2, 4):
			w.set_alt(dc.x + ox, dc.y + oy, 0)          # a pond under the point
	t.check(not idle.standable(dc), "staged: the crew point's cell is water")
	here["gx"] = 60
	here["gy"] = 60
	var to: Vector2i = idle.idle_dest_cell(here)
	t.check(to.x >= 0 and to != dc and idle.standable(to),
		"...and walks to the first standable cell round the point when its own cell is not (FUN_004d6f90 0x4d705d)")


# Job 7's walks (level1_hut_race.md 9): steps 2 (0x4968bd), 1 (FUN_00438ca0,
# 0x438ce4), 0x18 (FUN_004392a0, 0x4392d7) and 0x32 (0x496f01) start their walk
# with FUN_004e9d80, the ROUTED walk, whose FUN_004e9e80 may rewrite the goal
# +0x4f; step 3 (FUN_00438db0) walks straight within 0x138 of the door point
# (0x438e1d) and routes otherwise. Every arrival test (FUN_00432da0 at
# 0x496954, 0x438d74, 0x439382, 0x496f88, 0x438ede) reads +0x4f.
func _hauler_walks_routed(t, b) -> void:
	var c = load("res://sim/GameConstants.gd").new()
	c.load_file()
	var con = Construction.new(c, b.types)
	var seen: Array = []
	con.route_walk = func(m: Dictionary, pt: Vector2i) -> void:
		seen.append(pt)
		m["ew_goal"] = Vector2i(pt.x + 300, pt.y)      # a swapped goal
	var m := {"px": 1000, "py": 1000}
	con._route_walk(m, Vector2i(2000, 3000))
	t.eq(seen, [Vector2i(2000, 3000)], "the routed walk hands FUN_004e9e80 the point")
	t.eq(con._goal(m, Vector2i(2000, 3000)), Vector2i(2300, 3000),
		"...and the arrival tests read the goal it left, not the point")
	t.eq(con._goal({}, Vector2i(5, 6)), Vector2i(5, 6), "no goal recorded: the point itself")
	con.route_walk = Callable()
	var m2 := {"px": 1000, "py": 1000}
	con._route_walk(m2, Vector2i(2000, 3000))
	t.check(not m2.has("ew_goal"), "no Main (unit tests): the walk stays the straight one")
	t.eq(Construction.HAMMER_STRAIGHT, 0x138, "step 3 walks straight within 0x138 of the door (0x438e1d)")
	var src := FileAccess.get_file_as_string("res://sim/Construction.gd")
	var fi := src.find("func _work_build_free(")
	var body := src.substr(fi, src.find("\nfunc ", fi + 10) - fi)
	var arm := func(name: String) -> String:
		var a := body.find("\t\t" + name + ":")
		var e := body.find("\n\t\tHAUL_", a + 4)
		return body.substr(a, (e if e > 0 else body.length()) - a)
	for step in ["HAUL_START", "HAUL_TO_SITE", "HAUL_GIVE_UP"]:
		var s: String = arm.call(step)
		t.check(s.find("_rw(m, door)") >= 0 and s.find("_fw(m, door)") < 0,
			"%s starts a ROUTED walk to the door point" % step)
		t.check(s.find("_goal(m, door)") >= 0, "%s arrives against +0x4f" % step)
	var tt: String = arm.call("HAUL_TO_TREE")
	t.check(tt.find("_route_walk(m, tp)") >= 0, "step 0x18 routes to the source's own point")
	var ap: String = arm.call("HAUL_APPROACH")
	t.check(ap.find("HAMMER_STRAIGHT") >= 0 and ap.find("_rw(m, front)") >= 0 and ap.find("_fw(m, front)") >= 0,
		"step 3: straight near the door, routed beyond")
	t.check(ap.find("_goal(m, front)") >= 0, "step 3 arrives against +0x4f")



# --- §10: the fetch's trailing command 6 --------------------------------------
#
# Command 8 ends at once when its building is gone (0x4346f8..0x434719 ->
# 0x43511f); the fetch's queued 6 then fails its join (a deleted hut is type 0,
# typerec[0].+0x14 = 0) and queues command 3 to the hut's door POINT
# (0x4955e6..0x49563a). Ours walked on into the upgraded hut's footprint for
# ~200 turns and was called into the Medium ~170 turns late.
func _fetch_c6_wiring(t, b) -> void:
	b.register(5, "obj145", 40, 40, 0, 1, 0)
	b.set_capacity(5, 3)
	var hut: Dictionary = b.get_building(5)
	var dp: Vector2i = b.door_units(hut)
	if dp.x < 0:
		t.check(false, "obj145 has a door")
		return
	var m = load("res://Main.gd").new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	m.buildings = b
	m.people = load("res://sim/People.gd").new()
	m.units = []
	var dc := Vector2i((dp.x >> 9) & 127, (dp.y >> 9) & 127)
	var mk := func(c6: bool) -> Dictionary:
		var u := {"node": Node3D.new(), "gx": dc.x, "gy": dc.y - 1, "fx": float(dc.x),
			"fy": float(dc.y - 1), "px": dc.x * 512 + 256, "py": (dc.y - 1) * 512 + 256,
			"subtype": 2, "owner": 0, "kind": "brave", "flags": 0, "phase": 0, "state": 10,
			"facing": 0, "t": 1.0, "ordered": true, "to_hut": 5, "walk_in": 5,
			"ox": dc.x, "oy": dc.y - 2, "hx": dc.x, "hy": dc.y - 1}
		if c6:
			u["fetch_c6"] = {"hut": 5, "door": dp}
		m.units.append(u)
		return u
	var a: Dictionary = mk.call(true)
	t.check(not m._walk_in_target_gone(a), "a live target keeps command 8 going")
	b.unregister(5)
	t.check(m._walk_in_target_gone(a), "...a deleted one ends it (0x43511f)")
	m._step_order(a)
	t.eq(int(a.get("to_hut", -1)), 0, "the walk in ends where he stands")
	t.check(not a.has("walk_in") and not a.has("fetch_c6"), "...and the trailing 6 is spent")
	t.check(bool(a.get("ordered", false)) and a.get("pt_goal", Vector2i(-1, -1)) == dp,
		"...which sends him (command 3) to the dead hut's door POINT (0x495619 -> 0x49562b)")
	var c: Dictionary = mk.call(false)
	m._step_order(c)
	t.check(not bool(c.get("ordered", true)) and not c.has("pt_goal"),
		"a walk in with no fetch behind it just ends")
	var q := {"fetch_c6": {"hut": 5, "door": dp}}
	load("res://sim/PersonCommands.gd").clear(q)
	t.check(not q.has("fetch_c6"), "a new order replaces the queued 6 with the rest of the queue")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	# The walker's per-person body (moved out of the _ew_turns pass into each
	# walker's own think, rng_parity.md §5.3).
	var ei := src.find("func _ew_turn_one(u) -> void:")
	var ebody := src.substr(ei, src.find("\nfunc ", ei + 10) - ei) if ei >= 0 else ""
	t.check(ebody.find("_walk_in_target_gone(u)") >= 0,
		"the engine walker tests command 8's target every turn too")
	var wi := src.find("func _enter_walker(")
	var wbody := src.substr(wi, src.find("\nfunc ", wi + 10) - wi) if wi >= 0 else ""
	t.check(wbody.find("u.erase(\"fetch_c6\")") >= 0, "an entry spends the queued 6 (command 8 stays current)")
	var fi := src.find("func _fetch_first_thinks(")
	var fbody := src.substr(fi, src.find("\nfunc ", fi + 10) - fi) if fi >= 0 else ""
	t.check(fbody.find("p[\"fetch_c6\"]") >= 0, "the fetch queues the 6 behind its 8 (0x405564)")
	for u in m.units:
		(u["node"] as Node3D).free()
	m.free()
	# The upgrade's plan marks its doorway too (FUN_004b8070 via FUN_00498140);
	# its "placed" event is raised between construction turns and was lost.
	var ui := src.find("func _upgrade_hut(")
	var ubody := src.substr(ui, src.find("\nfunc ", ui + 10) - ui) if ui >= 0 else ""
	t.check(ubody.find("idle_sim.plan_event({\"kind\": \"placed\", \"plan\": plan}") >= 0,
		"an upgrade's plan keeps idlers off its doorway (level1_hut_race.md 10)")


# --- §12: state 17's arrival, the enter draws, the newborn's first think ------

func _state17_arrival(t) -> void:
	var doc := _fixture(t, "s17_arrive")
	if not doc.is_empty():
		var bad := 0
		for k in doc["cases"]:
			var got := EngineWalk.arrived_s17(int(k[0]), int(k[1]), Vector2i(int(k[2]), int(k[3])), 0)
			if got != (int(k[4]) != 0):
				bad += 1
				if bad <= 3:
					print("    s17_arrive case %s: ours %s" % [str(k), str(got)])
		t.check(bad == 0, "s17_arrive: %d of %d engine cases disagree with EngineWalk.arrived_s17 (FUN_004d3dd0)"
			% [bad, (doc["cases"] as Array).size()])
	t.check(not EngineWalk.arrived_s17(100, 100, Vector2i(100, 100), 1),
		"...and +0x7e != 0 holds him in state 17 (0x4d3657)")
	# A state-17 walk arrives on the first turn he is in the cell, whatever
	# his phase; a command's walk keeps its box and its one-in-four gate.
	var u := {"px": 40 * 512 + 500, "py": 40 * 512 + 3, "phase": 1,
		"ew_goal": Vector2i(40 * 512 + 256, 40 * 512 + 256), "ew_r": 0x1b8, "ew_gate": true,
		"ew_s17": true}
	t.check(EngineWalk.arrived(u), "a state-17 walk ends on entering the goal's cell, on any turn")
	u["px"] = 41 * 512 + 2
	t.check(not EngineWalk.arrived(u), "...and not a unit sooner, inside the command box")
	u["ew_s17"] = false
	u["phase"] = 4
	t.check(EngineWalk.arrived(u), "a command's walk keeps its box (FUN_004336c0)")
	u["phase"] = 1
	t.check(not EngineWalk.arrived(u), "...and its one-turn-in-four gate")
	u["ew_s17"] = true
	u["pt_goal"] = Vector2i(1, 1)
	u["px"] = 40 * 512 + 500
	u["phase"] = 4
	u["ew_r"] = 4
	t.check(not EngineWalk.arrived(u), "a walk to a slot POINT keeps sub 2's window")
	# The state-enter draws: 10 -> 17 -> 19 on the spot is two, the end of a
	# state-17 walk is one (the walk drew 17's).
	var idle = Idle.new()
	var draws := [0]
	idle.rand = func() -> int:
		draws[0] += 1
		return 12345
	var p := {"gx": 10, "gy": 10, "subtype": 2}
	idle._begin(p)
	t.eq(draws[0], 2, "reaching a slot from IDLE draws two enter rolls (17, 19; FUN_004d2740 0x4d2899)")
	draws[0] = 0
	p["s17_arrived"] = true
	idle._begin(p)
	t.eq(draws[0], 1, "...at the end of a state-17 walk, one (19)")
	t.check(not p.has("s17_arrived"), "...and the mark is spent")


func _newborn_first_think(t) -> void:
	var m = load("res://Main.gd").new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	m.people = load("res://sim/People.gd").new()
	var mv = MoverO.new()
	mv.world = m.world
	m.people.mover = mv
	var node := Node3D.new()
	var u := {"node": node, "gx": 40, "gy": 40, "px": 40 * 512 + 256, "py": 40 * 512 + 256,
		"subtype": 2, "owner": 0, "kind": "brave", "phase": 1, "speed": 0,
		"flags": MoverO.F_ANGLE | MoverO.F_STEER, "panic_dir": 1500, "facing": 0}
	m._newborns = [[u, Vector2i(40, 42)]]
	m._newborn_first_thinks()
	t.eq(int(u.get("facing", -1)), 0x800 - 256,
		"a newborn's first think turns him 256 toward his create heading +0x57 (the mover before the state switch, 0x4d32d6)")
	t.check(int(u["px"]) == 40 * 512 + 256 and int(u["py"]) == 40 * 512 + 256,
		"...without moving: +0x5f is 0 (IDLE's stflags carry 0x200, no enter roll)")
	t.check(bool(u.get("ew_moved", false)), "...and that spends the turn's mover pass")
	node.free()
	m.free()


# 12.4: one game RNG [0x89d178], seeded 0x09d78afe at the level start
# (FUN_0042bfa0, 0x42bfb5); the AI scripts draw from People's stream.
func _one_game_rng(t) -> void:
	t.eq(load("res://Main.gd").LEVEL_START_SEED, 0x09d78afe, "the level-start seed is the engine's (0x42bfb5)")
	var people = load("res://sim/People.gd").new()
	var ai = load("res://sim/AISim.gd").new()
	ai.rng_owner = people
	people.seed = 0x5151
	var lone = load("res://sim/AISim.gd").new()
	lone.rng_seed = 0x5151
	var a: int = ai.rng_next()
	t.eq(a, lone.rng_next(), "an AI draw reads People's stream")
	t.eq(people.seed, a, "...and advances it")
	t.eq(people.rand(), lone.rng_next(), "...so the next person draw is the stream's next value")
	ai.rng_seed = 77
	t.eq(people.seed, 77, "writing the AI's seed writes the one stream")
