extends "res://sim/PlacementProbe.gd"
#
# The running game, answering sim/Placement.gd's questions. Everything here is
# read straight off the simulation's own tables - nothing is cached across a
# change except the plan-cell map (rebuilt when a plan is made or cancelled)
# and the site discs (rebuilt when a tribe's site moves).

const PopWorld = preload("res://sim/World.gd")
const ReincSite = preload("res://sim/ReincarnationSite.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Pl = preload("res://sim/Placement.gd")

var world = null
var buildings = null
var construction = null
# Vector2i -> scenery subtype, for the BLOCKING kinds only (Main fills it from
# the level's objects; trees and plants never block, so they are not listed).
var scenery_cells := {}
# owner -> site centre (Main.shaman_home = player[+0x911], DECODED: the
# shaman's level cell, or file (0,0) for a shaman-less slot; reincarnation-site.md).
var sites = {}
# The live game's disc layer (Main._disc_cells: cell -> owner, the write
# history of FUN_0044ff80). Set, it is the answer and `sites` is not read;
# null (the tests' probes), the discs are recomputed from `sites`.
var disc_map = null

var _plan_n := -1
var _plan_next := -1
var _plan_cells := {}        # Vector2i -> plan id
var _disc_sig := -1
var _disc := {}              # Vector2i -> owner
var _bm_ver := -1
var _bm_n := -1
var _bm := {}                # Vector2i -> building id, on its MARKER cells


# `cell[+8] & 0x3ff` for a BUILDING: which building's id is stamped on the
# cell, or -1. FUN_00403a00 mode 1 stamps the id (and flag 0x200) only on the
# SHAPES cells with mask bit 0x01 - `test byte ptr [edi], 1 ; je` at 0x403af7
# - i.e. the MARKER cells, 3x3 for a dwelling, not the 4x4 bit-0x02 footprint
# `Buildings.building_on_cell` holds (the ground check's cells, 0x4081e0).
# Placement reads only cell[+8] and 0x200, so it must use these (2026-10-21:
# the 4x4 reading refused a column and a row of legal cells beside every hut).
func building_id_at(x: int, y: int) -> int:
	if buildings == null:
		return -1
	if buildings._cells_version != _bm_ver or buildings.items.size() != _bm_n:
		_bm_ver = buildings._cells_version
		_bm_n = buildings.items.size()
		_bm = {}
		for id in buildings.items:
			var b: Dictionary = buildings.items[id]
			var offs: Array = buildings.marker_offsets(str(b.get("model", "")),
				int(b.get("angle", 0)))
			if offs.is_empty():
				# No SHAPES record: the registered cells are all we have.
				for c in b.get("cells", []):
					_bm[c] = int(id)
				continue
			for o in offs:
				_bm[Vector2i(PopWorld.wrapc(int(b["gx"]) + int(o[0])),
					PopWorld.wrapc(int(b["gy"]) + int(o[1])))] = int(id)
	return int(_bm.get(Vector2i(x & 127, y & 127), -1))


func alt(x: int, y: int) -> int:
	return world.get_alt(x, y)


func solid(x: int, y: int) -> bool:
	return solid_memo(x, y)


func scenery(x: int, y: int) -> int:
	return int(scenery_cells.get(Vector2i(x, y), -1))


func fog_on() -> bool:
	return world != null and world.fog_on


func cell_flags(x: int, y: int) -> int:
	var f := 0
	if world != null and world.explored[PopWorld.idx(x, y)] != 0:
		f |= FLAG_SEEN
	var c := Vector2i(x, y)
	if scenery_cells.has(c):
		f |= FLAG_THING
	if building_id_at(x, y) >= 0:
		f |= FLAG_BUILDING
	if _plans().has(c):
		f |= FLAG_PLAN
	if _discs().has(c):
		f |= FLAG_SITE
	if world != null and world.burn.size() > 0 and world.burn[PopWorld.idx(x, y)] != 0:
		f |= FLAG_DAMAGED
	return f


func occupant(x: int, y: int) -> Dictionary:
	if buildings != null:
		var id: int = building_id_at(x, y)
		if id >= 0:
			var b: Dictionary = buildings.items[id]
			return {"id": id, "kind": KIND_BUILDING, "owner": int(b.get("owner", -1)),
				"sub": int(b.get("subtype", 0)), "state": int(b.get("state", 2))}
	var pid: int = int(_plans().get(Vector2i(x, y), -1))
	if pid >= 0:
		var p: Dictionary = construction.plans[pid]
		# A plan's id lives in its own space; keep it apart from buildings'.
		return {"id": 0x40000000 + pid, "kind": KIND_PLAN, "owner": int(p["owner"]),
			"sub": int(p["subtype"]), "state": int(p.get("state", 1))}
	return {}


func site_owner(x: int, y: int) -> int:
	return int(_discs().get(Vector2i(x, y), -1))


func keeps_anchor(sub: int) -> bool:
	if buildings == null or buildings.types == null:
		return sub == 2 or sub == 3
	return (buildings.types.geti(sub, "flags", 0) >> 8) & 1 != 0


# FUN_00518200(cell centre, 0) == 0 at cell resolution: no building, a solid
# class, and all four of the cell's half-cell bits set in mask A
# (EnginePhysics.cell_mask_ok; sim/Construction.gd `regrow_spot` asks the same).
func standable(x: int, y: int) -> bool:
	return door_code(x, y) == 0


# FUN_00518200's answer in its own order (0x518259 flag 0x200 -> 1, 0x518262
# flag 4 -> 2, the class test -> 4, the four half-cell mask bits -> 3).
func door_code(x: int, y: int) -> int:
	if building_id_at(x, y) >= 0:                    # flag 0x200: marker cells
		return 1
	if world.no_entry_at(x, y):                       # 0x518200 answer 2
		return 2
	if not world.is_walkable(x, y):
		return 4
	return 0 if Phys.cell_mask_ok(world, x, y) else 3


# FUN_0041b4c0's `player[+0x925] + player[+0x929]`, both counted by the
# per-turn thing census (cleared at 0x4ecbb9/0x4ecbbf, then one linker case
# per thing type through the table at 0x4ed4cc, index type - 1). DECODED
# (ground-markers.md 10.2):
#   +0x925  type 2, every building of the owner (0x4ecf80) EXCEPT subtypes
#           0x12 (the Vault of Knowledge) and 0x13 (the prison), which the
#           0x4ecf2d/0x4ecf32 compares send to a global list uncounted;
#   +0x929  type 9, a plan whose `+0x92` (its building) is 0 (`cmp word
#           [esi+0x92], 0 ; jne` at 0x4ed206) - a plan that has raised its
#           shell is neither linked nor counted, its building is.
# A repair shell (a plan made for a standing building) is therefore never
# counted on its own either.
const CENSUS_UNCOUNTED := [0x12, 0x13]   # 0x4ecf2d / 0x4ecf32


func building_count(owner: int) -> int:
	if _batch:
		if _bc_owner != owner:
			_bc_owner = owner
			_bc_val = building_count_def(owner)
		return _bc_val
	return building_count_def(owner)


func building_count_def(owner: int) -> int:
	var n := 0
	if buildings != null:
		for id in buildings.items:
			var b: Dictionary = buildings.items[id]
			if int(b.get("owner", -1)) == owner \
					and not (int(b.get("subtype", 0)) in CENSUS_UNCOUNTED):
				n += 1
	if construction != null:
		for pid in construction.plans:
			var p: Dictionary = construction.plans[pid]
			if int(p["owner"]) == owner and int(p.get("building", -1)) < 0:
				n += 1
	return n


func _plans() -> Dictionary:
	if construction == null:
		return {}
	if construction.plans.size() != _plan_n or construction._next_id != _plan_next:
		_plan_n = construction.plans.size()
		_plan_next = construction._next_id
		_plan_cells = {}
		# FUN_004b9190 mode 2 stamps the plan's id and 0x400 on the MARKER
		# cells (`test byte ptr [edi], 1` at 0x4b957b before the mode switch),
		# not on the 4x4 footprint Construction keeps as the plan's "cells".
		for pid in construction.plans:
			var p: Dictionary = construction.plans[pid]
			var offs: Array = []
			if buildings != null:
				offs = buildings.marker_offsets(str(p.get("model", "")), int(p.get("angle", 0)))
			if offs.is_empty():
				for pc in p["cells"]:
					_plan_cells[Vector2i(PopWorld.wrapc(pc.x), PopWorld.wrapc(pc.y))] = int(pid)
				continue
			for o in offs:
				_plan_cells[Vector2i(PopWorld.wrapc(int(p["gx"]) + int(o[0])),
					PopWorld.wrapc(int(p["gy"]) + int(o[1])))] = int(pid)
	return _plan_cells


# FUN_0044ff80: the disc round each site - the 45-cell ring-walker list round
# the site centre, each cell and its eight neighbours. With no write history
# (disc_map unset) overlaps go to the highest owner, as the level start's
# ascending writes leave them.
func disc_dirty() -> void:
	_disc_fresh = false


func _discs() -> Dictionary:
	if disc_map != null:
		return disc_map
	if _disc_fresh:
		return _disc
	var sig := sites.hash()
	_disc_fresh = _batch
	if sig != _disc_sig:
		_disc_sig = sig
		_disc = {}
		var owners: Array = sites.keys()
		owners.sort()
		for owner in owners:
			var s: Vector2i = sites[owner]
			if s.x < 0:
				continue
			for o in ReincSite.prepare_cells():
				for dy in range(-1, 2):
					for dx in range(-1, 2):
						_disc[Vector2i(PopWorld.wrapc(s.x + o.x + dx),
							PopWorld.wrapc(s.y + o.y + dy))] = int(owner)
	return _disc


# =============================================================================
# EXACT FAST PATHS (2026-10-21) — each one held equal to its definition cell
# for cell by test_placement_fast_paths
# =============================================================================
#
# The computer player's site search (GameAISim._construct_search, 40 tries a
# turn, three players) asks the placement rules ~50 times a tick, and on a
# crowded base (level 2025, all three sharing one SET_DRUM_TOWER_POS) most of
# those die in the relief, neighbour and range rules. They read three things
# that rarely change between asks:
#
#   * TERRAIN — relief and walkability depend on the altitudes alone, and every
#     writer of `World.alt` bumps `alt_version`, so a per-cell memo stamped with
#     it can never be stale.
#   * THE BUILDING/PLAN TABLES — no version counter, so nothing is cached
#     across a change; but a search step is a loop that mutates nothing until
#     it places (it returns right after), so GameAISim brackets it with
#     begin_batch()/end_batch() and the owner's building count is computed once
#     per step instead of once per cell.
#   * ANCHORS — `anchor_at` is Placement.is_anchor with the occupant dictionaries
#     never built.

var _batch := false
var _bc_owner := -99
var _bc_val := 0
var _m_world = null
var _m_ver := -1
var _m_relief := PackedInt32Array()
var _m_solid := PackedByteArray()
# Inside a batch: the disc table was validated once (the site table is not
# edited mid-step), and anchor answers are memoised per (generation, owner, cell).
var _disc_fresh := false
var _a_gen := 0
var _a_owner := -99
var _a_stamp := PackedInt32Array()
var _a_val := PackedByteArray()


func _init() -> void:
	fast_anchor = true


func begin_batch() -> void:
	_batch = true
	_bc_owner = -99
	_disc_fresh = false
	_a_gen += 1


func end_batch() -> void:
	_batch = false
	_bc_owner = -99
	_disc_fresh = false


func _terrain_sync() -> void:
	if world == _m_world and world.alt_version == _m_ver:
		return
	_m_world = world
	_m_ver = world.alt_version
	if _m_relief.size() != PopWorld.CELLS:
		_m_relief.resize(PopWorld.CELLS)
		_m_solid.resize(PopWorld.CELLS)
	_m_relief.fill(-1)
	_m_solid.fill(0)


func solid_memo(x: int, y: int) -> bool:
	_terrain_sync()
	var i := ((y & 127) << 7) | (x & 127)
	var v: int = _m_solid[i]
	if v == 0:
		v = 2 if world.is_walkable(x & 127, y & 127) else 1
		_m_solid[i] = v
	return v == 2


func relief(x: int, y: int) -> int:
	_terrain_sync()
	var i := ((y & 127) << 7) | (x & 127)
	var v: int = _m_relief[i]
	if v < 0:
		var a: PackedInt32Array = world.alt
		var x1 := (x + 1) & 127
		var y1 := ((y + 1) & 127) << 7
		var y0 := (y & 127) << 7
		var x0 := x & 127
		var p := a[y0 + x0]
		var q := a[y0 + x1]
		var r := a[y1 + x0]
		var t := a[y1 + x1]
		v = maxi(maxi(p, q), maxi(r, t)) - mini(mini(p, q), mini(r, t))
		_m_relief[i] = v
	return v


func has_occupant(x: int, y: int) -> bool:
	if building_id_at(x, y) >= 0:
		return true
	return _plans().has(Vector2i(x, y))


# Placement.is_anchor without the dictionaries: an own building of type 2 (not a
# wall; finished unless a hut that may be upgraded), or an own site cell with
# nothing standing on it. A PLAN on the cell is an occupant that is no anchor.
func anchor_at(owner: int, x: int, y: int) -> bool:
	if not _batch:
		return anchor_def(owner, x, y)
	if _a_stamp.size() != PopWorld.CELLS:
		_a_stamp.resize(PopWorld.CELLS)
		_a_stamp.fill(0)
		_a_val.resize(PopWorld.CELLS)
	if owner != _a_owner:
		_a_owner = owner
		_a_gen += 1
	var i := ((y & 127) << 7) | (x & 127)
	if _a_stamp[i] == _a_gen:
		return _a_val[i] != 0
	var v := anchor_def(owner, x, y)
	_a_stamp[i] = _a_gen
	_a_val[i] = 1 if v else 0
	return v


func anchor_def(owner: int, x: int, y: int) -> bool:
	if buildings != null:
		var id: int = building_id_at(x, y)
		if id >= 0:
			var b: Dictionary = buildings.items[id]
			if int(b.get("owner", -1)) != owner:
				return false
			var sub := int(b.get("subtype", 0))
			if sub == Pl.SUB_WALL:
				return false
			return int(b.get("state", 2)) != 1 or keeps_anchor(sub)
	var c := Vector2i(x, y)
	if _plans().has(c):
		return false
	return int(_discs().get(c, -1)) == owner
