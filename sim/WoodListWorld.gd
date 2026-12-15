extends RefCounted
#
# THE GAME'S WORLD FOR THE WOOD LIST (sim/WoodList.gd): the questions the
# region cache asks of the rest of the engine, answered from this project's
# modules. The fixtures' staged world is the other implementation of the same
# interface (tests/wood_list_tests.gd).
#
# THINGS. The engine's cache stores thing INDEXES; this project has no thing
# pool, so the adapter hands the cache ids it can decode again:
#     trees      TREE_BASE | cell index           (one tree per cell here)
#     piles      the WoodPiles id
#     persons    PERSON_BASE | n  (first asked; kept in `m["wl_id"]`)
#     buildings  BLD_BASE | Buildings id,  plans  PLAN_BASE | plan id
#
# A CELL'S THING LIST is the engine's: newest ARRIVAL first across kinds
# (mover.md 6.2), from the arrival stamps every tree and pile carries
# (Construction.cell_scenery). Plants are on the list too, but no question here
# is about anything but a wood source, so they are left out.
#
# OURS, and named:
#  * `route()`: the engine plans with FUN_00420840 from the door cell and asks
#    the report FUN_00422df0 for the length and the territory crossed. Main
#    supplies that (`route_fn`), reading the territory byte cell[+0xf] bits
#    4..7 through `territory_reader` - the base-territory stamp FUN_004f6c20 /
#    FUN_004f6cc0 (GameAISim.territory, kept for every tribe in play), so a
#    block reached across a living enemy's base is class 2 and excluded.
#    Without `route_fn` (unit tests of Construction) a route exists iff
#    Construction.reachable says so, and its length is the Chebyshev distance
#    in half-cells.

const PopWorld = preload("res://sim/World.gd")

const TREE_BASE := 0x100000
const BLD_BASE := 0x200000
const PLAN_BASE := 0x400000
const PERSON_BASE := 0x800000

var yard_need: Callable = Callable()   # bid -> Yards.need_args (FUN_0040b4f0's yard row)
# WEAK back-reference # sim/Construction.gd: trees, plans, piles, door: the owner holds this object, so a strong
# ref here is a cycle RefCounted never frees (2026-11-18 leak hunt). A
# non-Object (a test's stand-in) is held strongly.
var _construction_w: WeakRef = null
var _construction_s = null
var construction:
	get: return _construction_w.get_ref() if _construction_w != null else _construction_s
	set(v):
		if v is Object:
			_construction_w = weakref(v)
			_construction_s = null
		else:
			_construction_w = null
			_construction_s = v
var buildings = null          # sim/Buildings.gd (the footprints, the doors)
var world = null              # sim/World.gd: the fog
var people = null             # sim/People.gd: the mover's step test
# (from: Vector2i half-cells, to: Vector2i half-cells, person) -> [code, len, crossed]
var route_fn: Callable = Callable()


# RoutePlanner.report's `territory(hx, hy)`: the high nibble of the territory
# byte of the half-cell's CELL (`cell[+0xf] >> 4`, one bit per tribe), read
# live off `ai` (GameAISim; its `territory` array holds bits 4..7).
static func territory_reader(ai) -> Callable:
	return func(hx: int, hy: int) -> int:
		var t: PackedByteArray = ai.territory
		var i := ((hy >> 1) & 127) * 128 + ((hx >> 1) & 127)
		return (int(t[i]) >> 4) & 0xf if i < t.size() else 0

var _persons := {}
var _next_person := 1
var _pile_cells := {}         # cell -> [pile ids, newest first]
var _pile_dirty := true
var _plan_cells := {}         # cell -> plan id
var _plan_count := -1
# Buildings ids are instance ids (far wider than the 21 bits under BLD_BASE),
# so a building gets a small handle the first time the cache meets it, as a
# person does (`person_id`). `BLD_BASE | bid` used to be handed out raw, which
# set bits above PLAN_BASE/PERSON_BASE: `live()` then read every building as a
# dead PERSON, and FUN_00494490's door reservation never saw a building -
# one hut's fetchers carried off the other hut's door stack
# (docs/engine/decodes/hut_upgrade_wood.md).
var _bld_handle := {}         # Buildings id -> BLD_BASE | n
var _bld_of := {}             # BLD_BASE | n -> Buildings id
var _next_bld := 1


func bld_handle(bid: int) -> int:
	var h := int(_bld_handle.get(bid, 0))
	if h == 0:
		h = BLD_BASE | _next_bld
		_next_bld += 1
		_bld_handle[bid] = h
		_bld_of[h] = bid
	return h


func bld_of(h: int) -> int:
	return int(_bld_of.get(h, -1))


func _init(c = null) -> void:
	construction = c


# Called at the start of each game turn: the per-turn caches go stale.
func begin_turn() -> void:
	_pile_dirty = true
	_plan_count = -1


func note_pile() -> void:
	_pile_dirty = true


func _w():
	if world != null:
		return world
	return construction._world if construction != null else null


func _piles():
	return construction.piles if construction != null else null


# --- packed half-cell coordinates -------------------------------------------------

static func cell_of_packed(c: int) -> Vector2i:
	return Vector2i((c & 0xfe) >> 1, ((c >> 8) & 0xfe) >> 1)


static func packed_of_cell(c: Vector2i) -> int:
	return ((c.x * 2) & 0xff) | (((c.y * 2) & 0xff) << 8)


# --- the persons ---------------------------------------------------------------

func person_id(m: Dictionary) -> int:
	var id := int(m.get("wl_id", 0))
	if id == 0:
		id = PERSON_BASE | _next_person
		_next_person += 1
		m["wl_id"] = id
	_persons[id] = m
	return id


# --- the interface ---------------------------------------------------------------

# The fog gate every routine repeats (visibility.md 5.2): a cell is hidden only
# from the LOCAL player's own record (tribe 0 here; 0xff is a person-less slot)
# while fog is on and the cell is unexplored.
func visible(owner: int, c: int) -> bool:
	var wd = _w()
	if wd == null or not bool(wd.fog_on) or owner != 0:
		return true
	var cell := cell_of_packed(c)
	return int(wd.explored[PopWorld.idx(cell.x, cell.y)]) != 0


func _rebuild_piles() -> void:
	_pile_cells = {}
	_pile_dirty = false
	var pl = _piles()
	if pl == null:
		return
	var ids: Array = pl.piles.keys()
	ids.sort_custom(func(a, b): return int(pl.piles[a].get("arr", a)) < int(pl.piles[b].get("arr", b)))
	for id in ids:                    # oldest arrival first; reversed below
		var cell: Vector2i = pl.cell_of(int(id))
		if not _pile_cells.has(cell):
			_pile_cells[cell] = []
		(_pile_cells[cell] as Array).push_front(int(id))


func on_cell(c: int) -> Array:
	var cell := cell_of_packed(c)
	if _pile_dirty:
		_rebuild_piles()
	var out: Array = []
	var pl = _piles()
	var tree := construction != null and int(construction.trees.get(cell, 0)) > 0
	var tarr: int = int(construction.tree_seq.get(cell, 0)) if tree else 0
	if _pile_cells.has(cell):
		for id in _pile_cells[cell]:
			if pl != null and pl.piles.has(id):
				if tree and int(pl.piles[id].get("arr", id)) < tarr:
					out.append(TREE_BASE | PopWorld.idx(cell.x, cell.y))
					tree = false
				out.append(id)
	if tree:
		out.append(TREE_BASE | PopWorld.idx(cell.x, cell.y))
	return out


func wood_source(id: int) -> bool:
	if id >= TREE_BASE:
		return _tree_cell(id).x >= 0 and int(construction.trees.get(_tree_cell(id), 0)) > 0
	var pl = _piles()
	return pl != null and pl.piles.has(id)


func _tree_cell(id: int) -> Vector2i:
	if id < TREE_BASE or id >= BLD_BASE:
		return Vector2i(-1, -1)
	var i := id & 0xfffff
	return Vector2i(i & 127, i >> 7)


func is_full(id: int) -> bool:
	if id >= TREE_BASE and id < BLD_BASE:
		return bool(construction.tree_full.get(_tree_cell(id), false))
	var pl = _piles()
	return pl != null and pl.piles.has(id) and bool(pl.piles[id]["full"])


func wood_of(id: int) -> int:
	if id >= TREE_BASE and id < BLD_BASE:
		return int(construction.trees.get(_tree_cell(id), 0))
	var pl = _piles()
	return pl.wood_of(id) if pl != null else 0


func thing_pos(id: int) -> Vector2i:
	if id >= TREE_BASE and id < BLD_BASE:
		var c := _tree_cell(id)
		return Vector2i(c.x * 512 + 256, c.y * 512 + 256)
	var pl = _piles()
	if pl != null and pl.piles.has(id):
		return Vector2i(int(pl.piles[id]["x"]), int(pl.piles[id]["y"]))
	return Vector2i.ZERO


func thing_owner(id: int) -> int:
	var m = _persons.get(id, null)
	return int(m.get("owner", 0)) if m != null else 0


func live(id: int) -> bool:
	if id >= PERSON_BASE:
		var m = _persons.get(id, null)
		if m == null:
			return false
		return not bool(m.get("dead", false)) and int(m.get("health", 1)) > 0
	if id >= PLAN_BASE:
		return construction.plans.has(id & 0x3fffff)
	if id >= BLD_BASE:
		return buildings != null and buildings.items.has(bld_of(id))
	return false


func _rebuild_plans() -> void:
	_plan_cells = {}
	_plan_count = construction.plans.size()
	# cell[+8]'s plan id sits on the MARKER cells (Construction.plan_marker_cells).
	# (A test's stand-in construction without the map keeps the cells.)
	if construction.has_method("plan_marker_cells"):
		_plan_cells = construction.plan_marker_cells().duplicate()
	else:
		for pid in construction.plans:
			for pc in construction.plans[pid]["cells"]:
				_plan_cells[Vector2i(PopWorld.wrapc(pc.x), PopWorld.wrapc(pc.y))] = int(pid)


# cell[+8] & 0x3ff: the building (or plan) whose footprint covers the cell.
func bldg_at(ci: int) -> int:
	var cx := ci & 127
	var cy := ci >> 7
	if buildings != null:
		var bid: int = buildings.building_on_cell(cx, cy)
		if bid >= 0:
			return bld_handle(bid)
	if _plan_count != construction.plans.size():
		_rebuild_plans()
	var cell := Vector2i(cx, cy)
	if _plan_cells.has(cell):
		return PLAN_BASE | int(_plan_cells[cell])
	return 0


# [door x, door y (position units), need, have] — FUN_004b9fc0/FUN_004044b0 and
# FUN_0040b4f0's two outputs.
func bldg_door(id: int) -> Array:
	var cost := 0
	var have := 0
	var du := Vector2i.ZERO
	if id >= PLAN_BASE:
		var p = construction.get_plan(id & 0x3fffff)
		if p == null:
			return [0, 0, 0, 0]
		du = construction.plan_door_units(p)
		var pn: Array = construction.types.wood_need(9, int(p["subtype"]), 0, false, int(p["wood"]))
		return [du.x, du.y, int(pn[0]), int(pn[1])]
	var bid := bld_of(id)
	var b = buildings.get_building(bid) if buildings != null else null
	if b == null:
		return [0, 0, 0, 0]
	du = buildings.door_units(b)
	if du.x < 0:
		du = Vector2i(int(b["gx"]) * 512 + 256, int(b["gy"]) * 512 + 256)
	# A building under construction (state 1): FUN_0040b4f0 reads the
	# BUILDING's own +0x96 as `have` while its shell plan (+0x82) is live
	# (0x40b5a6..0x40b5e5) - not the plan's wood. That word is the training
	# price on a trainer (`train_price`) and 0 on everything else
	# (hut_upgrade_wood.md 2.1), so a risen shell asks for its whole cost.
	for pid in construction.plans:
		var pl: Dictionary = construction.plans[pid]
		if int(pl.get("building", -1)) == bid:
			var sn: Array = buildings.types.wood_need(2, int(b["subtype"]), 1, true,
				int(b.get("train_price", 0)))
			return [du.x, du.y, int(sn[0]), int(sn[1])]
	# FUN_0040b4f0 for a built building (BuildingTypes.wood_need): a hut that
	# upgrades asks for its target's wood and holds none; a vehicle yard with
	# its display (+0x84) or a lodger at work (+0x9c & 0x20) asks for the
	# vehicle's wood and holds its store (`yard_need`, Yards.need_args).
	if int(b.get("state", 0)) != buildings.STATE_NORMAL:
		return [du.x, du.y, 0, 0]
	var ya: Array = yard_need.call(bid) if yard_need.is_valid() else [0, false, 0]
	var vw := int(ya[2])
	var bn: Array = buildings.types.wood_need(2, int(b["subtype"]), 0, false, 0,
		int(ya[0]), bool(ya[1]), func(_t: int) -> int: return vw)
	return [du.x, du.y, int(bn[0]), int(bn[1])]


# FUN_005178d0 at the cell's centre, for the person the evaluation is for.
func step_code(ci: int, person: int) -> int:
	var m = _persons.get(person, null)
	if m == null or people == null or people.mover == null or people.mover.world == null:
		return 0
	return int(people.mover.step_code(m, (ci & 127) * 512 + 256, (ci >> 7) * 512 + 256))


# FUN_00420840(0, person, from = key, to = cell) + the report: [code, len,
# crossed]; code 1 = no route.
func route(key: int, c: int, person: int) -> Array:
	var from := Vector2i(key & 0xff, (key >> 8) & 0xff)
	var to := Vector2i(c & 0xff, (c >> 8) & 0xff)
	var m = _persons.get(person, null)
	if route_fn.is_valid():
		return route_fn.call(from, to, m)
	if construction != null and construction.reachable.is_valid():
		var a := cell_of_packed(key)
		var b := cell_of_packed(c)
		if a != b and not bool(construction.reachable.call(a, b)):
			return [1, 0, 0]
	return [0, maxi(absi(to.x - from.x), absi(to.y - from.y)), 0]


# --- decoding what the cache hands back ----------------------------------------------

# The Construction hauler's source form: a tree's cell (Vector2i) or a pile's id.
func construction_source(id: int) -> Variant:
	if id >= TREE_BASE and id < BLD_BASE:
		return _tree_cell(id)
	return id


# The PersonCommands source form: {"kind": "tree", "cell"} / {"kind": "pile", "id"}.
func command_source(id: int) -> Dictionary:
	if id >= TREE_BASE and id < BLD_BASE:
		return {"kind": "tree", "cell": _tree_cell(id)}
	return {"kind": "pile", "id": id}


func piles_cell(id: int) -> Vector2i:
	var pl = _piles()
	return pl.cell_of(id) if pl != null else Vector2i(-1, -1)


# The first wood source on a cell (by record index): what the fog reveal hands
# FUN_00494f50 (FUN_00450610). 0 when the cell holds none.
func first_on_cell(ci: int) -> int:
	var l := on_cell(packed_of_cell(Vector2i(ci & 127, ci >> 7)))
	return int(l[0]) if not l.is_empty() else 0


# The thing id of a tree on a cell, or 0.
func tree_id(cell: Vector2i) -> int:
	return TREE_BASE | PopWorld.idx(cell.x, cell.y)
