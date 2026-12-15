extends RefCounted
# LAND CONNECTIVITY on the 128x128 torus — "can a walker get from A to B over
# land", which is the question `NAV_CHECK` (token 1122) asks and the gate the
# campaign's `ATTACK` idiom sits behind.
#
# This is its own module rather than another method on the seam because it is a
# property of the WORLD, not of the AI: the same labelling answers "is that
# island reachable" for anything that walks. `sim/GameAISim.gd` owns only the
# NAV_CHECK operand decode and calls in here.
#
# ============================================================================
# WHAT THE ENGINE DOES, read out of D3DPopTB.exe (ImageBase 0x400000)
# ============================================================================
#
# `NAV_CHECK` -> jump table `0x0048e770` entry 94 (token 1122 - base 0x404) =
# `0x0048d496`, a five-instruction thunk into the worker `0x00491db0`. That
# worker picks a target, nudges it off blocked ground (`0x004f5d30`), then asks
# `0x004f2c70(player, from, to)`, which finds a FREE PERSON of the tribe
# (`0x004f7dc0(player, -1, -1, -1, 1, from, 7)`; none -> -1) and plans him a
# route: `0x004ea920` -> `0x004ea970` -> the planner `0x00420840`. Its answer,
# 1, 0 or -1, is what lands in the script variable. NAV_CHECK now asks exactly
# that (`route_query` at the end of this file, Main._ai_nav_route; decoded in
# docs/engine/decodes/nav_check.md and held to the exe by the nav_route
# oracle). The flood fill below remains the answer for the other AI questions
# that still use it, and NAV_CHECK's fallback when no planner is wired.
#
# THE PASSABILITY TEST is `FUN_00422020`, the planner's per-step "may I stand
# here". For an ordinary walker (`[thing+0x10] & 0x10007 == 0`, the arm at
# `0x00422172`) it is exactly two facts about the destination cell:
#
#     0x00422172   test byte [cell + 1], 2      ; a BUILDING stands here -> 1
#     0x00422178   cls = cell[+0xc] & 0xf
#     0x00422188   al  = byte [0x005aa328 + 14*cls]
#     0x0042218f   test al, 1  ; jne  -> PASSABLE
#     0x00422197   test al, 0x3c ; je -> 4      ; class 1, open water
#     ...                                       ; classes 2..15, shore: needs a
#                                               ; vehicle (0x004663c0) or -> 4
#
# The 16-entry table at `0x005aa328` (stride 14) has byte 0 = 0x01 for class 0
# and nothing else, so `& 1` is true for exactly one class. `docs/formats/
# water.md` reaches the same byte from the other end — the terrain renderer
# picks the water path for a vertex whose class does NOT carry bit 0, "bit 0 =
# solid". Two consumers that share no code agree: **bit 0 means solid land**,
# and everything else (open water, and the fourteen shoreline shapes grouped
# 4/4/4/2 in the table's first byte) is not walkable.
#
# So the engine's walkable set is `solid land, with no building on it`.
#
# **AND `solid` IS NOT `alt > 0`** (decoded 2026-08-18, docs/formats/water.md).
# Class 0 means all FOUR corners of the cell's quad are out of open sea, and a
# sea-level cell one step in from the water satisfies that — so the engine's
# walkable set includes a BEACH RING. Measured over the 67 shipped levels
# (tools/test_terrain_class.py): land 31.7% of the map, walkable 34.5%, with
# 53.8% of the shore ring standable. `World.is_walkable` computes it exactly.
#
# THE FILL IS OVER THAT WALKABLE SET (2026-10-24; it used to fill over
# `alt > 0`). The old fill omitted the beach ring, which made our "yes" a
# SUBSET of the engine's, and it turned out to matter in play, not only for
# two islands a beach cell apart: a person standing ON a beach cell had no
# land label at all, so every `reachable` from him said no. A computer
# player's shaman Blasted onto the beach of her island (level 2002) stood
# there for the rest of the level — the spell-defence machine looks for a
# tower and then a spot she can reach (FUN_00460420), found neither, and went
# round 2 -> 4 -> 5 -> 0 every 25 turns. The engine's planner walks a
# beach cell like any other class-0 cell. `walkable_map` computes the class-0
# test for the whole grid from one 3x3 dilation of the land mask (a cell is
# class 0 iff all four of its corners have land within one cell — CLASS_LUT
# index 15), so the fill costs three linear passes, not 16 altitude reads a
# cell; `test_shaman_beach` holds it equal to `World.is_walkable` cell for
# cell. Buildings are still not consulted (the engine's planner refuses a
# footprint cell) — a named departure, unmeasured.
#
# THE STEP SET IS FOUR-CONNECTED. `FUN_00422020` reads its neighbour offset
# from a stride-10 table at `0x0059bd90` (dx) / `0x0059bd94` (dy), and the
# shipped table holds exactly four entries — (0,+1), (+1,0), (0,-1), (-1,0).
# There are no diagonals, which is why this fill is 4-connected: two land cells
# touching only at a corner are NOT connected here, and that is a decoded
# choice rather than a convenience.
#
# ============================================================================
# WHAT THIS MODULE DOES INSTEAD, and why — a labelled departure (rule 5)
# ============================================================================
#
# The engine's planner is NOT an exhaustive search. `0x00420840` walks toward
# the goal and, when blocked, follows the obstacle round, alternating turn
# direction out of `[0x006513c0]`/`[0x006513c4]` with an accumulated turn
# budget in `[0x006513d0]`, into a 400-slot route pool at `0x00955c96` (stride
# 0x6d) with an 8-entry result cache at `0x00955bd9`. A wall-follower with a
# budget can answer "no" to a route that exists.
#
# The FLOOD FILL answers EXACT connectivity, so its "yes" is a superset of the
# engine's. The planner IS decoded now (sim/RoutePlanner.gd), and NAV_CHECK
# uses it through `route_query`; the fill stays for the reachability tests
# elsewhere in the AI seam (FUN_004ea920 call sites in GameAISim) that have
# not been moved onto the planner yet.
#
# TWO THINGS THE ENGINE BLOCKS ON AND WE DO NOT, both stated rather than
# smoothed over:
#
#   * A BUILDING'S CELL (`0x00422172`). We fill over land only. A building can
#     never CONNECT two components, only disconnect them, and this game has no
#     unit that walks round a hut yet — so including them would make a
#     geographic answer flicker with construction. Consistent with that, we
#     also skip the engine's destination nudge `0x004f5d30`, which spirals over
#     up to 24 offsets (`0x0049c890`) looking for an unoccupied cell near the
#     target and writes the result back through its pointer; its trigger is the
#     occupancy predicate `0x00518200`, which is the very thing we do not model.
#   * VEHICLES. `0x004663c0`/`0x004665c0` let a boat cross the shore classes.
#     No boats here, so the vehicle arms are unreachable either way.
#
# ============================================================================
# CACHING
# ============================================================================
#
# Connectivity depends on the LAND MASK and on nothing else, so the cache is
# stamped with `World.land_version` — a counter World bumps only when a
# `set_alt` moves a cell across sea level. Ordinary sculpting that leaves every
# cell on the same side of the waterline therefore does NOT throw the labels
# away, which is most terrain edits in this game.

const PopWorld = preload("res://sim/World.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")

# A cell that is not land belongs to no component. Not 0 — component ids start
# at 0 and a caller comparing two labels must not see sea match sea.
const NO_LAND := -1

# The engine's four steps, `0x0059bd90` stride 10, bytes at +0 and +4:
#   entry 0  ( 0, +1)      entry 2  ( 0, -1)
#   entry 1  (+1,  0)      entry 3  (-1,  0)
const STEP_DX := [0, 1, 0, -1]
const STEP_DY := [1, 0, -1, 0]

# cell index -> component id, or NO_LAND.
var labels: PackedInt32Array = PackedInt32Array()
# component id -> how many cells it holds.
var sizes: PackedInt32Array = PackedInt32Array()

# How many times the fill has actually run. A test asserts this does NOT move
# when the land mask is untouched, which is the only way to see a cache that is
# silently recomputing.
var fills := 0

var _stamp := -1


# --- the public question ------------------------------------------------------

# Can something that walks on land get from (ax, ay) to (bx, by)? Symmetric by
# construction: it compares two component labels. Sea is never reachable and
# never a start — `NO_LAND == NO_LAND` would otherwise say two puddles connect.
func reachable(world, ax: int, ay: int, bx: int, by: int) -> bool:
	if world == null:
		return false
	_ensure(world)
	var a: int = labels[PopWorld.idx(ax, ay)]
	if a == NO_LAND:
		return false
	return a == labels[PopWorld.idx(bx, by)]


# Which land component a cell belongs to, or NO_LAND.
func component_at(world, gx: int, gy: int) -> int:
	if world == null:
		return NO_LAND
	_ensure(world)
	return labels[PopWorld.idx(gx, gy)]


# How many separate landmasses the world holds.
func component_count(world) -> int:
	if world == null:
		return 0
	_ensure(world)
	return sizes.size()


# How many cells the landmass under (gx, gy) holds; 0 for sea.
func component_size_at(world, gx: int, gy: int) -> int:
	var c := component_at(world, gx, gy)
	return 0 if c == NO_LAND else int(sizes[c])


# --- the fill -----------------------------------------------------------------

func _ensure(world) -> void:
	var v: int = int(world.land_version)
	if _stamp == v and labels.size() == PopWorld.CELLS:
		return
	_stamp = v
	_fill(world)


# World.is_walkable for every cell at once: 1 where the cell's terrain class is
# 0 (solid). The class is CLASS_LUT[k] with k's four bits "the 3x3 round
# corner (x+1,y) / (x+1,y+1) / (x,y+1) / (x,y) holds land" (World._quad_bits);
# only k = 15 is class 0. So: D = the land mask dilated by one cell (3x3),
# walkable(x, y) = D(x,y) & D(x+1,y) & D(x,y+1) & D(x+1,y+1).
static func walkable_map(world) -> PackedByteArray:
	var n: int = PopWorld.CELLS
	var m: int = PopWorld.SIZE - 1
	var S: int = PopWorld.SIZE
	var alt: PackedInt32Array = world.alt
	var h := PackedByteArray()
	h.resize(n)
	for y in range(S):
		var row := y * S
		for x in range(S):
			if alt[row + ((x - 1) & m)] > PopWorld.SEA_LEVEL or alt[row + x] > PopWorld.SEA_LEVEL \
					or alt[row + ((x + 1) & m)] > PopWorld.SEA_LEVEL:
				h[row + x] = 1
	var d := PackedByteArray()
	d.resize(n)
	for y in range(S):
		var up := ((y - 1) & m) * S
		var row := y * S
		var dn := ((y + 1) & m) * S
		for x in range(S):
			if h[up + x] != 0 or h[row + x] != 0 or h[dn + x] != 0:
				d[row + x] = 1
	var w := PackedByteArray()
	w.resize(n)
	for y in range(S):
		var row := y * S
		var dn := ((y + 1) & m) * S
		for x in range(S):
			var x1 := (x + 1) & m
			if d[row + x] != 0 and d[row + x1] != 0 and d[dn + x] != 0 and d[dn + x1] != 0:
				w[row + x] = 1
	return w


# Iterative flood fill, explicit stack, no recursion — 16,384 cells is deeper
# than GDScript's call stack wants to go.
func _fill(world) -> void:
	fills += 1
	var n: int = PopWorld.CELLS
	labels.resize(n)
	labels.fill(NO_LAND)
	sizes.resize(0)
	var stack := PackedInt32Array()
	stack.resize(n)
	var walk: PackedByteArray = walkable_map(world)
	for start in range(n):
		if labels[start] != NO_LAND or walk[start] == 0:
			continue
		var id := sizes.size()
		var count := 0
		var top := 0
		stack[top] = start
		top += 1
		labels[start] = id
		while top > 0:
			top -= 1
			var i: int = stack[top]
			count += 1
			var x: int = i % PopWorld.SIZE
			var y: int = i / PopWorld.SIZE
			for d in range(4):
				# EVERY neighbour step goes through the wrapping helper. The
				# torus has no edge, so a path may leave x=127 and arrive at
				# x=0 — that is not an edge case here, it is the geometry.
				var j: int = PopWorld.idx(x + STEP_DX[d], y + STEP_DY[d])
				if labels[j] != NO_LAND or walk[j] == 0:
					continue
				labels[j] = id
				stack[top] = j
				top += 1
		sizes.append(count)


# =============================================================================
# NAV_CHECK'S ROUTE QUERY, as the engine asks it (docs/engine/decodes/
# nav_check.md, held case for case to gamedata/oracle/nav_route.json)
# =============================================================================
#
# The flood fill above answers "are these two cells on one landmass". The
# engine's NAV_CHECK never asks that: the worker `0x00491db0` NUDGES its target
# off any cell a person may not stand on (`0x004f5d30`, below), and
# `0x004f2c70(player, from, to)` then finds a FREE PERSON of the asking tribe
# (`0x004f7dc0(player, -1, -1, -1, 1, from, 7)`, none -> -1) and plans that
# person a real route with the planner every walker uses (`0x004ea920` ->
# `0x004ea6b0` -> `0x004ea970` -> `0x00420840`). So the answer is the budgeted
# wall-follower's, footprints and slopes included, not connectivity: on the
# oracle's staged worlds it says 0 for 41 pairs the fill calls joined.
# These statics are the engine's arithmetic on half-cell WORDS (x byte low,
# y byte high, two bytes per cell); the planner itself is injected.

# Word <-> cell.
static func word_of(c: Vector2i) -> int:
	return ((c.x * 2) & 0xff) | (((c.y * 2) & 0xff) << 8)


static func cell_of_word(w: int) -> Vector2i:
	return Vector2i((w & 0xff) >> 1, ((w >> 8) & 0xff) >> 1)


# `FUN_00518200(cell centre, 0)`, the stand test: 1 a building's obstruction
# bit (`cell[+1] & 2`, the SHAPES marker cells, not the whole footprint), 2 the
# level's NO_ENTRY flag (`cell & 4`), 4 a terrain class without the solid bit,
# 3 any of the cell's four half-cell bits clear in mask A, else 0.
# `marker.call(cx, cy) -> int` is the building id on the cell, or -1.
static func stand_code(world, marker: Callable, c: Vector2i) -> int:
	var x := PopWorld.wrapc(c.x)
	var y := PopWorld.wrapc(c.y)
	if int(marker.call(x, y)) >= 0:
		return 1
	if world.no_entry_at(x, y):
		return 2
	if not world.is_walkable(x, y):
		return 4
	if not EnginePhysics.cell_mask_ok(world, x, y):
		return 3
	return 0


# `FUN_004f5d30(&word)`, the destination nudge (0x004f5d30..0x004f5e48). The
# word's cell is tested at its centre; if it fails, the 24 cells of the square
# spiral round it (`FUN_0049c890(word, k, 0)`, k = 0..23 — the 3x3 and 5x5
# rings) are tried in order and the first that passes is written back (as the
# spiral's word: the start BYTES plus two per cell, each byte wrapping). All
# 24 failing leaves the word UNCHANGED, and the NAV_CHECK worker ignores the
# return value, so it then plans to the blocked cell itself.
# `spiral.call(k) -> Vector2i` is FUN_0049c890's offset (GameAISim.spiral_off).
static func nudge(w: int, blocked: Callable, spiral: Callable) -> int:
	if not bool(blocked.call(cell_of_word(w))):
		return w
	for k in range(24):
		var o: Vector2i = spiral.call(k)
		var nx := ((w & 0xff) + 2 * o.x) & 0xff
		var ny := (((w >> 8) & 0xff) + 2 * o.y) & 0xff
		if not bool(blocked.call(Vector2i(nx >> 1, ny >> 1))):
			return nx | (ny << 8)
	return w


# `FUN_004ea6b0(person, &from, &to)`, the endpoint fix-up (0x004ea6b0..
# 0x004ea914), on half-cell words. Each end becomes a world point at its cell's
# CORNER (`(b & 0xfe) << 8`), then:
#   * the FROM cell carries the obstruction bit -> from := that building's door;
#   * the TO cell carries it (and `FUN_00518070` agrees, which for a walker
#     with no pass-through bits who is not inside that very building it always
#     does) -> to := that building's door;
#   * aboard a vehicle (`+0x9f`) -> from := the vehicle's position, and the
#     coast steps below are skipped for BOTH ends;
#   * otherwise each end whose ORIGINAL cell is a coast class (`& 0x3c`) moves
#     512 units landward from wherever it now is: angle dir*0x100 + 0x400
#     through the 16.16 sine/cosine tables, dir = `FUN_004655f0(&point)`, the
#     shore direction of the cell the point is in NOW (after a door move).
# Only if any of these fired are the points written back, as the HIGH bytes of
# the world coordinates — so an untouched end keeps its odd centre byte and a
# touched pair loses it (a corner-based point lands on an even byte).
# `door_of.call(id) -> Vector2i` is the door's world point; `aboard` the
# vehicle's world point or null. Returns [from, to].
static func fixup(world, from_w: int, to_w: int, marker: Callable,
		door_of: Callable, aboard = null) -> Array:
	var fc := cell_of_word(from_w)
	var tc := cell_of_word(to_w)
	var f := Vector2i((from_w & 0xfe) << 8, ((from_w >> 8) & 0xfe) << 8)
	var t := Vector2i((to_w & 0xfe) << 8, ((to_w >> 8) & 0xfe) << 8)
	var touched := false
	var fb := int(marker.call(fc.x, fc.y))
	if fb >= 0:
		f = door_of.call(fb)
		touched = true
	var tb := int(marker.call(tc.x, tc.y))
	if tb >= 0:
		t = door_of.call(tb)
		touched = true
	if aboard != null:
		f = aboard
		touched = true
	else:
		for k in range(2):
			var c := fc if k == 0 else tc
			var cls: int = world.terrain_class(c.x, c.y)
			if (int(PopWorld.CLASS_FLAGS[cls]) & PopWorld.CLASS_COAST) == 0:
				continue
			var p := f if k == 0 else t
			# The GATE is the original cell's class (edi/esi, taken before the
			# door rules); the DIRECTION is FUN_004655f0(&point), which reads
			# the class of the cell the point is in NOW (0x004655f7: the
			# point's high bytes & 0xfe) - a door-moved end steers by the
			# door cell's shore, not its own.
			var pc_cls: int = world.terrain_class(((p.x >> 8) & 0xfe) >> 1,
				((p.y >> 8) & 0xfe) >> 1)
			var ang: int = (int(PopWorld.CLASS_DIR[pc_cls]) * 0x100 + 0x400) & 0x7ff
			p = Vector2i((p.x + ((EnginePhysics.sin16(ang) << 9) >> 16)) & 0xffff,
				(p.y + ((EnginePhysics.cos16(ang) << 9) >> 16)) & 0xffff)
			if k == 0:
				f = p
			else:
				t = p
			touched = true
	if not touched:
		return [from_w, to_w]
	return [((f.x >> 8) & 0xff) | (((f.y >> 8) & 0xff) << 8),
		((t.x >> 8) & 0xff) | (((t.y >> 8) & 0xff) << 8)]


# `FUN_004f2c70(player, from, to)` once the free-person finder has answered
# (`found`): -1 none; else both words are centred on their cells (`(b & 0xfe)
# + 1`), fixed up as `FUN_004ea6b0` does, and handed to the route query
# `plan.call(from_half, to_half) -> bool` (FUN_004ea970: the failure cache,
# the route pool, the planner). A route -> 1; none -> 0 (and the engine clears
# the person's "my last plan failed" bit, `+0x10 & 0x10000000`, again).
static func route_query(world, found: bool, from_w: int, to_w: int,
		marker: Callable, door_of: Callable, plan: Callable, aboard = null) -> int:
	if not found:
		return -1
	var fw := ((from_w & 0xfe) + 1) | ((((from_w >> 8) & 0xfe) + 1) << 8)
	var tw := ((to_w & 0xfe) + 1) | ((((to_w >> 8) & 0xfe) + 1) << 8)
	var pts := fixup(world, fw, tw, marker, door_of, aboard)
	var h0 := Vector2i(int(pts[0]) & 0xff, (int(pts[0]) >> 8) & 0xff)
	var h1 := Vector2i(int(pts[1]) & 0xff, (int(pts[1]) >> 8) & 0xff)
	return 1 if bool(plan.call(h0, h1)) else 0
