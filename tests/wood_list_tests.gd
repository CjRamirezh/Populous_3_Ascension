extends RefCounted
#
# The construction site's WOOD LIST (sim/WoodList.gd, docs/engine/decodes/
# wood_list.md), held to the exe case for case: the four session fixtures
# gamedata/oracle/wl_build / wl_query / wl_eval / wl_session replay every
# operation of every session on one WoodList and compare the WHOLE cache state
# (globals, the plans' cached bytes, every live slot with every block in list
# order) after EACH operation. run_tests.gd's test_oracle_wood_list hands itself
# in as `t`.
#
# Perturb by editing sim/WoodList.gd and running
#   POP_TEST_ONLY=test_oracle_wood_list tools/run_tests.sh
# (the per-perturbation expectations are in wood_list.md §8.1).

const WoodList = preload("res://sim/WoodList.gd")

const WOOD_SUBTYPES := [1, 2, 3, 4, 5, 6, 11, 20]      # [0x5a79c4 + 24*sub] & 4


# The staged world of a fixture: cells, scenery linked into thing lists, fog,
# buildings on neighbour cells with doors and wood needs, step-test and route
# answers (wood_list_model.py's World).
class FixtureWorld:
	extends RefCounted
	var mp := 0
	var local := 0
	var fog := 0
	var explored = null          # Dictionary of cell indices, or null = all
	var things := {}             # idx -> Dictionary
	var lists := {}              # cell index -> [thing idx], head first
	var bcell := {}
	var doors := {}
	var step := {}
	var routes := {}

	func _init(wd: Dictionary) -> void:
		mp = int(wd["mp"])
		local = int(wd["local"])
		fog = int(wd["fog"])
		if wd["explored"] != null:
			explored = {}
			for c in wd["explored"]:
				explored[int(c)] = true
		for t in wd["things"]:
			things[int(t[0])] = {"type": int(t[1]), "sub": int(t[2]), "px": int(t[3]),
				"py": int(t[4]), "wood": int(t[5]), "full": int(t[6]),
				"owner": int(t[7]), "dead": int(t[8])}
		var held := {}
		for h in wd.get("unlinked", []):
			held[int(h)] = true
		for t in wd["things"]:                 # array order IS list order
			if int(t[1]) == 5 and not held.has(int(t[0])):
				var pc := pos_cell(int(t[0]))
				if not lists.has(pc):
					lists[pc] = []
				(lists[pc] as Array).append(int(t[0]))
		for e in wd["bcell"]:
			bcell[int(e[0])] = int(e[1])
		for d in wd["doors"]:
			doors[int(d[0])] = [int(d[1]), int(d[2]), int(d[3]), int(d[4])]
		for s in wd["step"]:
			step[int(s[0])] = int(s[1])
		for r in wd["routes"]:
			routes[Vector2i(int(r[0]), int(r[1]))] = [int(r[2]), int(r[3]), int(r[4])]

	func pos_cell(idx: int) -> int:
		var t: Dictionary = things[idx]
		return (int(t["px"]) >> 9) + ((int(t["py"]) >> 9) << 7)

	func visible(owner: int, c: int) -> bool:
		if mp != 0 or owner != local or fog == 0:
			return true
		return explored == null or explored.has(WoodList.cell_index(c))

	func on_cell(c: int) -> Array:
		return lists.get(WoodList.cell_index(c), [])

	func wood_source(idx: int) -> bool:
		var t: Dictionary = things[idx]
		return int(t["type"]) == 5 and WOOD_SUBTYPES.has(int(t["sub"]))

	func is_full(idx: int) -> bool:
		return int(things[idx]["full"]) != 0

	func wood_of(idx: int) -> int:
		return int(things[idx]["wood"])

	func thing_pos(idx: int) -> Vector2i:
		return Vector2i(int(things[idx]["px"]), int(things[idx]["py"]))

	func thing_owner(idx: int) -> int:
		return int(things[idx]["owner"])

	func live(idx: int) -> bool:
		if not things.has(idx):
			return false
		var t: Dictionary = things[idx]
		return int(t["dead"]) == 0 and int(t["type"]) != 0

	func bldg_at(ci: int) -> int:
		return int(bcell.get(ci, 0)) & 0x3ff

	func bldg_door(idx: int) -> Array:
		return doors[idx]

	func step_code(ci: int, _person: int) -> int:
		return int(step.get(ci, 0))

	func route(key: int, c: int, _person: int) -> Array:
		return routes.get(Vector2i(key, c), [1, 0, 0])


func run(t) -> void:
	print("\n[oracle: wl_* — the construction site's wood list (FUN_00493540..00495520)]")
	for name in ["wl_build", "wl_query", "wl_eval", "wl_session"]:
		_fixture_run(t, name)
	game(t)


func _doc(name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	return d if d is Dictionary else {}


# Fixture numbers arrive as floats; equal means equal as integers, arrays
# element for element, null with null.
static func same(a, b) -> bool:
	if a is Array:
		if not (b is Array) or (a as Array).size() != (b as Array).size():
			return false
		for i in range((a as Array).size()):
			if not same(a[i], b[i]):
				return false
		return true
	if a == null or b == null:
		return a == null and b == null
	return int(a) == int(b)


func _fixture_run(t, name: String) -> void:
	var doc := _doc(name)
	if doc.is_empty():
		t.skipped += 1
		print("  (skip: no gamedata/oracle/%s.json - run tools/oracle_cases.py)" % name)
		return
	var cases: Array = doc["cases"]
	var bad: Array = []
	var ops := 0
	for ci in range(cases.size()):
		var k: Dictionary = cases[ci]
		var r := replay(k)
		ops += (k["ops"] as Array).size()
		var expect: Array = k["expect"]
		for oi in range(expect.size()):
			if not same(r[oi], expect[oi]):
				bad.append([ci, oi, k["ops"][oi], r[oi], expect[oi]])
				break
	for b in bad.slice(0, 3):
		printerr("    %s case %d op %d %s:\n      ours %s\n      exe  %s" % [name, b[0], b[1],
			str(b[2]), str(b[3]).substr(0, 900), str(b[4]).substr(0, 900)])
	t.check(cases.size() > 0 and ops > 0, "%s: the fixture has sessions" % name)
	t.check(bad.is_empty(), "%s: %d of %d sessions (%d ops) disagree with the exe's cache"
		% [name, bad.size(), cases.size(), ops])


# One session on one WoodList. Returns, per operation, [result, dump].
func replay(case: Dictionary) -> Array:
	var w := FixtureWorld.new(case["world"])
	var c := WoodList.new(w)
	var plans: Array = []
	for i in range(int(case["plans"])):
		plans.append(0xff)
	var out: Array = []
	for op in case["ops"]:
		var kind := String(op[0])
		var res = null
		match kind:
			"alloc":
				var pv := int(op[1])
				var r: Array = c.alloc(int(plans[pv]), int(op[2]), int(op[3]), int(op[4]))
				plans[pv] = r[0]
				res = int(r[1])
			"release":
				var pv := int(op[1])
				plans[pv] = c.release(int(plans[pv]), int(op[2]))
			"turn":
				for _i in range(int(op[1])):
					c.turn()
			"build":
				c.build(c.slots[int(op[1])])
			"maintain":
				res = c.maintain(int(op[1]), int(op[2]))
			"query":
				res = c.query(int(plans[int(op[1])]), int(op[2]), int(op[3]) != 0, int(op[4]) != 0)
			"insert":
				c.insert(int(op[1]))
			"invalidate":
				c.invalidate(int(op[1]), int(op[2]))
			"full":
				w.things[int(op[1])]["full"] = int(op[2])
			"wood":
				w.things[int(op[1])]["wood"] = int(op[2])
			"kill":
				w.things[int(op[1])]["dead"] = 1
			"unlink":
				var lst: Array = w.lists.get(w.pos_cell(int(op[1])), [])
				lst.erase(int(op[1]))
			"link":
				var pc := w.pos_cell(int(op[1]))
				if not w.lists.has(pc):
					w.lists[pc] = []
				(w.lists[pc] as Array).insert(0, int(op[1]))
			"reveal":
				if w.explored != null:
					w.explored[int(op[1])] = true
			"route":
				w.routes[Vector2i(int(op[1]), int(op[2]))] = [int(op[3]), int(op[4]), int(op[5])]
			"poke":
				(c.slots[int(op[1])].blocks[int(op[2])] as WoodList.Block).flags = int(op[3])
			_:
				push_error("wood_list_tests: unknown op %s" % str(op))
		out.append([res, c.dump(plans)])
	return out


# --- the list in the game: Construction's hauler asks it (wood_list.md section 10) ---

const Buildings = preload("res://sim/Buildings.gd")
const Construction = preload("res://sim/Construction.gd")
const Constants = preload("res://sim/GameConstants.gd")
const PopWorldW = preload("res://sim/World.gd")
const WLw = preload("res://sim/WoodList.gd")
const PCw = preload("res://sim/PersonCommands.gd")


func _rig(t) -> Dictionary:
	var c = Constants.new()
	c.load_file()
	var b = Buildings.new(c)
	var con = Construction.new(c, b.types)
	if not con.has_data() or not b.has_data():
		t.check(false, "wood list staged test: building data needed")
		return {}
	con._buildings = b
	con.wood_world.buildings = b
	return {"b": b, "con": con, "w": t._spell_flat_world(400)}


static func _key_cell(key: int) -> Vector2i:
	return Vector2i((key & 0xfe) >> 1, ((key >> 8) & 0xfe) >> 1)


func _settle(con, n := 14) -> void:
	for i in range(n):
		con.wood_list.turn()


func game(t) -> void:
	print("\n[the wood list in the game: reach 16 round the door, the door reservation]")
	_reach(t)
	_reservation(t)
	_hut_door_reservation(t)


# ONE TREE AT 12 CELLS AND A FOREST AT 18: the crew fetches the near tree, then
# gets nothing (the no-wood bit), the forest untouched - nothing beyond ring 16
# of the door is ever fetched.
func _reach(t) -> void:
	var r := _rig(t)
	if r.is_empty():
		return
	var con = r["con"]
	var w = r["w"]
	var pid: int = con.place(1, 64, 64, 0, 0, r["b"], "obj145")
	var p: Dictionary = con.get_plan(pid)
	var door := _key_cell(con.wl_key(p))
	var near := Vector2i(door.x + 12, door.y)
	con.add_tree(near.x, near.y)
	var forest: Array = []
	for i in range(6):
		var f := Vector2i(door.x, door.y + 18 + i)
		con.add_tree(f.x, f.y)
		forest.append(f)
	var m := {"id": 1, "owner": 0, "gx": door.x, "gy": door.y, "health": 100, "subtype": 2}
	con._seek_source(w, p, m)
	t.check(con._seek_source(w, p, m) == null, "reach: a fresh slot is pending - the first answer is 'no wood yet'")
	_settle(con)
	t.eq(con._seek_source(w, p, m), near, "reach: the tree at 12 cells is fetched")
	con.remove_tree(near)                       # felled
	_settle(con)
	t.check(con._seek_source(w, p, m) == null,
		"reach: with only a forest at 18 cells left the crew gets NO wood")
	var intact := true
	for f in forest:
		intact = intact and con.tree_wood(f.x, f.y) > 0
	t.check(intact, "reach: ...and the forest is untouched")
	con.add_tree(door.x, door.y + 15)           # a regrown tree inside the ring joins the list
	con.wl_insert(con.wood_world.tree_id(Vector2i(door.x, door.y + 15)))
	t.eq(con._seek_source(w, p, m), Vector2i(door.x, door.y + 15),
		"reach: a new tree within 16 cells of the door joins the list at once")


# A SECOND SITE'S DOOR: a 100-wood tree on another plan's door cell that the plan's
# own outstanding wood still claims is passed over (pass 1) for a farther tree,
# and taken only when nothing else is left (pass 2).
func _reservation(t) -> void:
	var r := _rig(t)
	if r.is_empty():
		return
	var con = r["con"]
	var w = r["w"]
	var b = r["b"]
	var pid1: int = con.place(1, 64, 64, 0, 0, b, "obj145")
	var pid2: int = con.place(1, 74, 64, 0, 0, b, "obj145")
	var p1: Dictionary = con.get_plan(pid1)
	var p2: Dictionary = con.get_plan(pid2)
	var d1 := _key_cell(con.wl_key(p1))
	var d2 := _key_cell(con.wl_key(p2))
	con.add_tree(d2.x, d2.y, 100)                # on plan 2's door cell: 100 wood, 300 owed
	var far := Vector2i(d1.x - 13, d1.y)
	con.add_tree(far.x, far.y)
	var m := {"id": 2, "owner": 0, "gx": d1.x, "gy": d1.y, "health": 100, "subtype": 2}
	con._seek_source(w, p1, m)
	_settle(con)
	var near_blk: bool = absi(d2.x - d1.x) < absi(far.x - d1.x)
	t.check(near_blk, "reservation: staged so plan 2's door tree is the nearer one (%s vs %s)" % [d2, far])
	t.eq(con._seek_source(w, p1, m), far,
		"reservation: pass 1 passes over the tree the other site's outstanding wood claims")
	con.remove_tree(far)
	_settle(con)
	t.eq(con._seek_source(w, p1, m), d2,
		"reservation: ...and pass 2 takes it when nothing else is left")


# TWO BUILT HUTS (hut_upgrade_wood.md): the upgrade's fetch for hut A asks its
# own slot with skip_own; hut B's door stack is RESERVED in pass 1 because B,
# a built hut with an upgrade target, claims its target's 300 wood
# (FUN_0040b4f0 prio 3, have 0) and holds less than that. The ids are the size
# the game hands out (node instance ids, far wider than the 21 bits under
# WoodListWorld.BLD_BASE): with `BLD_BASE | id` the cache read hut B as a dead
# person, pass 1 never skipped its door, and A's fetchers carried B's stack off.
func _hut_door_reservation(t) -> void:
	var r := _rig(t)
	if r.is_empty():
		return
	var con = r["con"]
	var b = r["b"]
	var ida := 171077273925
	var idb := 174046841245
	b.register(ida, "obj145", 64, 64, 0, 1, 0)
	b.register(idb, "obj145", 70, 64, 0, 1, 0)
	var dua: Vector2i = b.door_units(b.get_building(ida))
	var dub: Vector2i = b.door_units(b.get_building(idb))
	var da := PCw.cell_of(dua)
	var db := PCw.cell_of(dub)
	con.add_tree(db.x, db.y, 100)              # hut B's door stack: 100 of the 300 it owes
	var far := Vector2i(da.x - 9, da.y)
	con.add_tree(far.x, far.y)
	var ww = con.wood_world
	var wl = con.wood_list
	var m := {"id": 3, "owner": 0, "gx": da.x, "gy": da.y, "health": 100, "subtype": 2}
	var pid: int = ww.person_id(m)
	var key: int = WLw.coord((dua.x >> 8) & 0xfe, (dua.y >> 8) & 0xfe)
	var ar: Array = wl.alloc(0xff, key, 0, pid)
	var slot := int(ar[1])
	_settle(con)                               # the five builder steps (pending)
	var n := 0
	while not wl.all_evaluated(slot) and n < 3000:
		wl.keepalive(slot)
		wl.turn()
		n += 1
	t.check(wl.all_evaluated(slot), "hut door: hut A's list is fully evaluated (%d turns)" % n)
	var owes := 0
	for nb in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
		var bi: int = ww.bldg_at(PopWorldW.idx(db.x + nb.x, db.y + nb.y))
		if bi != 0 and ww.live(bi):
			owes = maxi(owes, int(ww.bldg_door(bi)[2]))
	t.eq(owes, 300, "hut door: a live neighbour of B's door is B, owing its target's 300")
	t.check(wl.reserved(WLw.coord(db.x * 2, db.y * 2), 0), "hut door: B's door cell is reserved (100 <= 300)")
	t.check(absi(db.x - da.x) + absi(db.y - da.y) < absi(far.x - da.x) + absi(far.y - da.y),
		"hut door: staged so B's door stack is the nearer wood (%s vs %s)" % [db, far])
	var q: Array = wl.query(slot, pid, true, true)
	t.eq([int(q[0]), int(q[1])], [0, ww.tree_id(far)],
		"hut door: A's fetch passes over B's door stack for the farther tree")
	con.remove_tree(far)
	q = wl.query(slot, pid, true, true)
	t.eq([int(q[0]), int(q[1])], [0, ww.tree_id(db)],
		"hut door: ...and takes it in pass 2 when nothing else is left")
