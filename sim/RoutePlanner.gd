extends RefCounted
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
# THE ROUTE PLANNER — the engine's `0x00420840` / `0x00421130`, reimplemented.
#
# Full decode, instruction by instruction, in docs/engine/pathfinding.md. This
# header states only what a reader of the CODE needs: the shape, the constants
# with their addresses, and the four places we knowingly depart.
#
# IT IS NOT A GRAPH SEARCH. There is no frontier, no cost, no heap — an A* here
# would be a nicer pathfinder and the wrong one. The engine walks an integer
# DDA straight at the destination, and when a step is blocked it launches TWO
# wall-followers from that cell, one turning each way, and takes whichever gets
# round first. That is why Populous units famously refuse routes that plainly
# exist: a budgeted wall-follower can fail on a shape a search would solve.
# Reproducing the failure mode is the point (CLAUDE.md rule 7); "improving" it
# to A* would silently change unit behaviour everywhere.
#
# EVERYTHING IS IN HALF-CELLS. The engine's x and y are bytes at two steps per
# cell, so the world is 256x256 half-cells and the wrap is a byte wrap
# (`0x00422051`). Cell `c` maps to half-cell `2*c`. Callers work in cells and
# convert at the boundary — `route_cells` does it for you.
#
# THE CONSTANTS, all read out of D3DPopTB.exe:
#   step budget 1500          dword [0x0059bd8c]
#   route cap   200           byte  [0x0089ce5c] / [0x0089ce5e], per player kind
#   pool        256 waypoints  0x00650944, stride 10, count at 0x00651344
#   slope limits 384 and 210  [0x005aa450] / [0x005aa454], via 0x00422bd0
#
# THE TWO SLOPE MASKS are not decoration. The driver runs the whole search
# against the STRICT relief limit first and retries against the loose one
# (`0x0096aa74` selects one of two 8192-byte bitmaps, one bit per half-cell).
# So a unit prefers gentle ground and will accept a steeper route rather than
# fail. `find` reproduces that as its outer retry.
#
# WHERE WE DEPART, all four labelled and none of them fitted:
#
#  1. VEHICLES ARE OPT-IN. With `vehicles` and `world` unset (every caller but
#     Main's human/AI walk orders) or no boat alive, `point.flag` is always 0
#     and the planner is the old boolean oracle. With them set the step carries
#     the vehicle arms of the oracle `0x00422020` (boarding, landing, afloat
#     passability), the route gets a flag per waypoint (`route_flag`), the mode
#     loop of the driver runs, and the "afloat beside the destination" success
#     at `0x00421337` is live. See docs/engine/decodes/vehicles.md 4.7 — and its
#     CORRECTION: the disembark test is `FUN_00464f90(boat, CURRENT cell)`.
#  2. (RETIRED 2026-10-27 -- every wrap candidate is tried.) `0x00420dd0`
#     builds up to four unwrapped destinations (a `+-0x100` per axis) and the
#     driver tries each in order: `wrap_candidates`, `_find_core`.
#  3. (RETIRED 2026-10-21 -- string pulling is ported.) `0x00421b70` pulls
#     every built route once from start 0 (driver, `0x420c56` / `0x420d8d`)
#     and every committed detour (step, `0x42166c`), through the line of
#     sight `0x00421cb0`: see `los` / `pull`, held case for case to
#     gamedata/oracle/route_los.json and route_pull.json.
#  4. MODE BOUNDS ARE DECODED (the prologue, 0x42084b/0x420a51/0x420a70/0x420a78,
#     see `find`); the arg4 "mode 4" entry is supported but nothing calls it —
#     it is the computer player's ferry/attack entry (vehicles.md 8).

const PopWorld = preload("res://sim/World.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")

# --- budgets (0x0059bd8c, 0x0089ce5c) ---
const STEP_BUDGET := 1500
const ROUTE_CAP := 200
# The finished route's array at 0x00650944 holds 256 waypoints (its count sits at
# 0x00651344 = base + 256*10), but the 200-waypoint cap above is tested first at
# every append (even the debug option's maximum, 250, stays under 256), so the
# array's size can never bind and is not modelled.

# --- slope limits (0x005aa450 / 0x005aa454), via 0x00422bd0 ---
const SLOPE_LOOSE := 384
const SLOPE_STRICT := 210

# --- the world in half-cells ---
const HALF_SIZE := 256

# --- the neighbour table 0x0059bd90: 0 = +y, 1 = +x, 2 = -y, 3 = -x ---
const DIR_DX := [0, 1, 0, -1]
const DIR_DY := [1, 0, -1, 0]

# --- return codes (0x004218f7) — 0 is SUCCESS, C convention, not boolean ---
const R_REACHED := 0
const R_FAILED := 1
const R_ENCLOSED := 2

# --- walker states ---
const W_RUNNING := 3
const W_ARRIVED := 1
const W_DEAD := 2

# Injected: `passable.call(hx, hy, slope_limit) -> bool`. Everything the oracle
# `0x00422020` decides, in one predicate — the slope mask, the terrain class's
# solid bit and the cell's obstruction bit. Injected so the search can be
# tested on a hand-drawn grid with no world.
var passable: Callable = Callable()

var last_result := R_FAILED
var last_partial := false             # the driver's sticky `edi`: some step answered 2
var last_steps := 0
var find_count := 0                   # searches run (tests: the failure cache skips them)
var route: Array = []                 # Vector2i half-cells
var route_flag: Array = []            # parallel to `route`: 0 on foot, 1 afloat

# --- the vehicle arms (all optional; see departure 1) ---
# The world, for the terrain-class tests the afloat side needs.
var world = null
# The vehicle system. Duck-typed: boat_count(), any_boat_at(cell),
# boat_for(walker, cell), may_berth(boat, cell), may_enter(cell, boat).
var vehicles = null
# Gate 1 of the oracle on its own — the slope mask: (hx, hy, limit) -> bool.
# Unset it never refuses.
var slope_ok: Callable = Callable()
# The walking thing (`[0x009557c8]`), handed to `boat_for` for the owner test.
var walker = null
var last_vehicle := 0                 # `[0x0064f4a4]` after a search
var transitions := true               # `[0x009557c5]`
var _vehicle_mode := false
var _dest_flag := 0
var _mode_count := 0                  # `[0x009557c6]`
var _trans := false                   # `[0x006513dc]`
var _limit := SLOPE_LOOSE             # the slope mask in force (`0x0096aa74`)
var _los_vehicle := 0                 # the vehicle context string pulling asks with
var pull_enabled := not ("--no-pull" in LaunchArgs.user_args())   # A/B measurement only
# Walk-length statistics (all planners): routes pulled, steps before / after.
static var stat_routes := 0
static var stat_len_before := 0
static var stat_len_after := 0
static var stat_pull_us := 0
var pulled_count := 0                 # waypoints string pulling dropped (stats)

# THE ON-FOOT REACHABILITY EARLY-OUT (OURS — a cost fix, not a behaviour; battle
# soak row 4, docs/battle_soak.md). A route the planner cannot find costs it its
# whole step budget, twice (both slope masks) per way round the torus: ~215 ms
# of GDScript where a found route costs ~4. An AI march to a point no route
# reaches (level 19's party to (52,82)) planned every member's failure in one
# AI step, 3-4 s. The engine pays the same searches natively.
#
# The early-out answers R_FAILED without searching ONLY when the search could
# not have succeeded, which is provable on foot (`_vehicle_mode` false):
#   * every half-cell a search stands on after `from` was entered by a step
#     `_probe` passed, i.e. `passable` — and every passable callable this
#     answers for implies `World.is_walkable` of the half-cell's cell
#     (`terrain_passable` is its first test; buildings and NO_ENTRY only
#     refuse more). The walkers' won / commit points are points they stood on,
#     and on foot arrival is `cur == dest` exactly, so `dest` itself must be
#     passable;
#   * two 4-adjacent half-cells lie in the same or 4-adjacent cells, so every
#     half-cell of a successful search, `dest` included, is in the 4-connected
#     walkable component (AINav's labels, the same 4-step set) of the cell of
#     the FIRST step out of `from`.
# So if `dest`'s cell is unwalkable, or its component is none of the
# components of `from`'s four neighbour half-cells, no budget, slope mask,
# wrap candidate or footprint could have produced a route. Nothing is dropped
# that a search could have found — the opposite of a budget (test_route_reach
# holds it equal to the full search, with a control). Opt-in: only a planner
# given `world` and `reach_shortcut` (Main's) uses it; `passable` must imply
# `World.is_walkable` for the proof to hold.
var reach_shortcut := false
# THE NATIVE CORE (sim/NativeRoute.gd, native/src/route_core.cpp): when set, the
# driver loop from the wrap candidates on (`_drive_gd`), the step, the walkers,
# the probe memos and string pulling run in C++, byte-identical to this file.
# Null = this GDScript (the reference). `native_check` runs every search both
# ways and compares everything a search leaves behind (`_drive_checked`).
var native = null
var native_check := false
# The native ORACLE (opt-in; Main's planner only): returns
# [World.alt, World.no_entry_in_masks, World.no_entry_count, markers] where
# markers is a 128x128 PackedByteArray, 1 on every building MARKER cell. With it
# the native core answers `passable` (terrain part) and `slope_ok` itself, and
# asks the GDScript `passable` only on a marker cell. It is valid ONLY when
# `passable` and `slope_ok` are Main's (route_core.h, "the native ORACLE").
var native_oracle: Callable = Callable()
static var native_checks := 0
static var native_mismatches := 0
var shortcut_count := 0               # searches answered by the early-out
var _nav = null
var _nav_world_id := 0
const AINavRef = preload("res://sim/AINav.gd")


# THE FAILURE CACHE (FUN_004ea970, 0x955bd9; docs/engine/decodes/
# cant_get_there.md 1.4): 8 entries {count, from x/y, to x/y}, the cell
# bytes masked `& 0xfe`. A failed plan stores the pair with count 16 over the
# entry holding the LOWEST count; `cache_age` (FUN_004ec390, once per game turn
# after the thing loop) decrements every non-zero count; a plan of a cached
# pair fails without running the planner; a found route (the state-0x21
# think) clears the entries matching its endpoints (FUN_004ec680). Keys are
# half-cell coordinates, as the planner's own.
const CACHE_SLOTS := 8
const CACHE_LIFE := 16
var fail_cache: Array = []            # CACHE_SLOTS x [count, fx, fy, tx, ty]


func _cache_key(from: Vector2i, to: Vector2i) -> Array:
	return [wrap_half(from.x) & 0xfe, wrap_half(from.y) & 0xfe,
		wrap_half(to.x) & 0xfe, wrap_half(to.y) & 0xfe]


func cache_hit(from: Vector2i, to: Vector2i) -> bool:
	var k := _cache_key(from, to)
	for e in fail_cache:
		if int(e[0]) != 0 and e[1] == k[0] and e[2] == k[1] and e[3] == k[2] \
				and e[4] == k[3]:
			return true
	return false


func cache_add(from: Vector2i, to: Vector2i) -> void:
	while fail_cache.size() < CACHE_SLOTS:
		fail_cache.append([0, 0, 0, 0, 0])
	var best := 0
	for i in range(1, CACHE_SLOTS):
		if int(fail_cache[i][0]) < int(fail_cache[best][0]):
			best = i
	var k := _cache_key(from, to)
	fail_cache[best] = [CACHE_LIFE, k[0], k[1], k[2], k[3]]


func cache_clear(from: Vector2i, to: Vector2i) -> void:
	var k := _cache_key(from, to)
	for e in fail_cache:
		if e[1] == k[0] and e[2] == k[1] and e[3] == k[2] and e[4] == k[3]:
			e[0] = 0


func cache_age() -> void:
	for e in fail_cache:
		if int(e[0]) > 0:
			e[0] = int(e[0]) - 1


static func wrap_half(v: int) -> int:
	return v & (HALF_SIZE - 1)       # == the floored mod: HALF_SIZE is a power of two


# THE WAY-ROUND CANDIDATES — 0x00420dd0 (0x00420e40..0x00420f73), DECODED
# 2026-10-24 (pathfinding.md "[0x006513d5] is a count of WRAP CANDIDATES").
# Per axis a PRIMARY destination (the shorter way, `unwrap_axis`) and an
# ALTERNATIVE (the other way, 256 half-cells off; none when the axis agrees).
# Both axes differ: four, (px,py) (ax,py) (px,ay) (ax,ay); one axis agrees:
# two, (px,py) then the other way on the axis that differs.
static func wrap_candidates(from: Vector2i, to: Vector2i) -> Array:
	var px := unwrap_axis(from.x, to.x, EnginePhysics.file_origin.x >> 8)
	var py := unwrap_axis(from.y, to.y, EnginePhysics.file_origin.y >> 8)
	var ax := px if px == from.x else (px + HALF_SIZE if px < from.x else px - HALF_SIZE)
	var ay := py if py == from.y else (py + HALF_SIZE if py < from.y else py - HALF_SIZE)
	if ax != px and ay != py:
		return [Vector2i(px, py), Vector2i(ax, py), Vector2i(px, ay), Vector2i(ax, ay)]
	if ax != px:
		return [Vector2i(px, py), Vector2i(ax, py)]
	return [Vector2i(px, py), Vector2i(px, ay)]


# The shortest way round the torus, in half-cells: the engine's
# `from.x + 0x80 < to.x -> shift by -0x100` test at `0x00420e40`, where 0x80 is
# exactly half the world.
#
# The test compares the engine's BYTES, i.e. FILE-frame half-cells: `o` is the
# level file's origin in half-cells (EnginePhysics.file_origin >> 8). It only
# matters at the tie, two points exactly 0x80 apart, where no shift is taken
# and the raw order of the file-frame bytes picks the way round
# (docs/engine/recentre.md).
static func unwrap_axis(from_v: int, to_v: int, o := 0) -> int:
	var d := ((to_v - o) & (HALF_SIZE - 1)) - ((from_v - o) & (HALF_SIZE - 1))
	if d > HALF_SIZE / 2:
		d -= HALF_SIZE
	elif d < -HALF_SIZE / 2:
		d += HALF_SIZE
	return from_v + d


# Memoised — the walkers retrace the same edge many times over, and nothing can
# change the world mid-search. The memo now OUTLIVES a search when the caller
# stamps `epoch` with whatever its passability depends on (Main: the world's
# altitude version and the building footprints' version): a 40-strong party
# re-probed the same half-cells sixty times in one AI step, 0.6-0.8 s of it on
# level 2025. With `epoch` left at -1 it is cleared every search, as before.
var _memo := {}
var epoch := -1
var _memo_epoch := -2


# THE WALKER'S PASS-THROUGH CONTEXT (FUN_00517f10, sim/PassThrough.gd): when
# non-empty the `passable` callable may let this walker through a building's
# footprint (his own site, his job building, his target's). Its answers depend
# on the walker, so they live in a PER-SEARCH memo that never outlives `find`;
# the cross-search `_memo` stays walker-independent.
var pass_ctx: Dictionary = {}
var _memo_ctx := {}


# The terrain half of the oracle `0x00422020` for a walker on foot, on a live
# world: the class's solid bit, the NO_ENTRY clear of masks A/B (0x422b05:
# flag 0x4, only after a local rebuild — the load-time build precedes the
# layer), and the HALF-CELL's relief against the mask's limit (0x00422bd0:
# the triangle the quadrant lies in, or all four corners for the two quadrants
# the split diagonal crosses; EnginePhysics, oracle half_relief). The building
# obstruction bit is the caller's (Main._make_planner, AINav's NAV_CHECK test).
static func terrain_passable(world, hx: int, hy: int, limit: int) -> bool:
	var cx := (hx >> 1) & (PopWorld.SIZE - 1)
	var cy := (hy >> 1) & (PopWorld.SIZE - 1)
	if not world.is_walkable(cx, cy):
		return false
	if world.no_entry_masked_half(hx, hy):
		return false
	return EnginePhysics.half_relief_ok(world, hx, hy, limit)


# THE PROBE MEMOS, packed (OURS — cost only; battle soak row 4). A found
# vehicle-mode route on level 19 ran ~34,000 probes at ~10 us each, two thirds
# of it in two pure terrain questions asked again and again of the same
# half-cells: the slope bitmap test (`slope_ok`, 0x0096aa74's mask) and the
# cell's terrain class. Both are functions of the altitudes and the NO_ENTRY
# masks alone, which change only through World.set_alt (bumping alt_version,
# hence `epoch`) or World.set_no_entry (moving no_entry_count), so they are
# memoised under exactly that stamp — the same assumption `_memo` has always
# made for `passable`, whose walker-independent answers now also live in a
# packed array beside it (cleared exactly when `_memo` is). With `epoch` < 0
# every memo lives for one search, as `_memo` does. Answers are the callables'
# own, so the planner's behaviour cannot change; test_route_memo holds a
# memoised planner equal to one that recomputes every probe, across a terrain
# edit, with a control (a stale memo IS seen).
var memo_terrain := true
var _pass_memo := PackedByteArray()   # [li * 65536 + x * 256 + y]: 0 unknown, 1 yes, 2 no
var _slope_memo := PackedByteArray()  # same layout, for `slope_ok`
var _cls_memo := PackedInt32Array()   # [cy * 128 + cx]: class flags, -1 unknown
var _foot_memo := PackedByteArray()   # [li * 65536 + x * 256 + y]: _foot_code, 0 unknown
var _tm_valid := false
var _tm_world := 0
var _tm_epoch := -2
var _tm_ne := -1


# The memo slot for a slope limit: only the driver's two masks have one.
static func _limit_slot(limit: int) -> int:
	if limit == SLOPE_STRICT:
		return 0
	if limit == SLOPE_LOOSE:
		return 1
	return -1


# Validate the terrain memos against (world, epoch, NO_ENTRY count); a fresh
# stamp, or `epoch` < 0, empties them.
func _tm_sync() -> void:
	if not memo_terrain or world == null:
		_tm_valid = false
		return
	var wid: int = world.get_instance_id()
	var nev = world.get("no_entry_count")   # (a test's stub world may have none)
	var ne: int = int(nev) if nev != null else 0
	if epoch < 0 or wid != _tm_world or epoch != _tm_epoch or ne != _tm_ne \
			or _slope_memo.size() != 2 * 65536:
		_tm_world = wid
		_tm_epoch = epoch
		_tm_ne = ne
		_slope_memo.resize(2 * 65536)
		_slope_memo.fill(0)
		_cls_memo.resize(PopWorld.CELLS)
		_cls_memo.fill(-1)
		_foot_memo.resize(2 * 65536)
		_foot_memo.fill(0)
		if native != null:
			native.reset_terrain_memos()
	_tm_valid = true


func _slope(x: int, y: int, limit: int) -> bool:
	var li := _limit_slot(limit)
	if not _tm_valid or li < 0:
		return bool(slope_ok.call(x, y, limit))
	var i := (li << 16) | (x << 8) | y
	var v := _slope_memo[i]
	if v != 0:
		return v == 1
	var r := bool(slope_ok.call(x, y, limit))
	_slope_memo[i] = 1 if r else 2
	return r


func _cls_flags(cx: int, cy: int) -> int:
	if not _tm_valid:
		return int(world.terrain_class_flags(cx, cy))
	var i := cy * PopWorld.SIZE + cx
	var v := _cls_memo[i]
	if v < 0:
		v = int(world.terrain_class_flags(cx, cy))
		_cls_memo[i] = v
	return v


func _passable(hx: int, hy: int, limit: int) -> bool:
	if passable.is_null():
		return false
	var x := wrap_half(hx)
	var y := wrap_half(hy)
	var li := _limit_slot(limit) if memo_terrain else -1
	if li >= 0 and pass_ctx.is_empty():
		if _pass_memo.size() != 2 * 65536:
			_pass_memo.resize(2 * 65536)
			_pass_memo.fill(0)
		var pi := (li << 16) | (x << 8) | y
		var pv := _pass_memo[pi]
		if pv != 0:
			return pv == 1
		var pr := bool(passable.call(x, y, limit))
		_pass_memo[pi] = 1 if pr else 2
		return pr
	var key := (limit << 16) | (x << 8) | y
	var memo := _memo if pass_ctx.is_empty() else _memo_ctx
	if memo.has(key):
		return memo[key]
	var r := bool(passable.call(x, y, limit))
	memo[key] = r
	return r


# =============================================================================
# The public entry: the DRIVER, 0x00420840
# =============================================================================
#
# Runs the step against the strict relief limit and then the loose one, which
# is the driver's inner `mask` loop over the two bitmaps. Returns one of the
# R_* codes and leaves the waypoints in `route` (and, beside them, `route_flag`:
# 0 on foot, 1 afloat).
#
# VEHICLES. With `vehicles` and `world` set and at least one boat alive
# (`[0x0089bc7e]`), the driver also runs its MODE loop (0x00420aee..): the
# first mode (countdown 0xff) lets a walker BOARD but not disembark until 255
# obstacles have been passed, so it is the one that sails to a destination on
# the water; the second (countdown 0) allows both. The bounds are decoded from
# the prologue (0x42084b / 0x420a51 / 0x420a70 / 0x420a78):
#
#     lower = 0, upper = 2                      -- modes 0 and 1
#     lower = 1   if no boat, or transitions are off (`[0x9557c5]`), or the
#                 DESTINATION cell is solid land    -- mode 1 only
#     lower = 4, upper = 5  if the caller gave a mode (arg4), a boat exists and
#                 transitions are on                  -- mode 4 only, countdown arg4
#
# The mode byte `[0x009557c6]` is a saturating countdown decremented once per
# obstacle circumnavigated (0x42185e) and its only consumer is
# `[0x6513d7] = transitions && (countdown == 0 || cur.flag == 0)`.
#
# `find` classifies the FROM cell itself: a cell that is not solid land is
# probed for a boat (`0x4665c0`), which makes the start AFLOAT.
# Wall time in find() over the planner's life (Main's --tick-prof reads it:
# battle_soak.md row 9). Measurement only.
var stat_find_us := 0
# `--route-record <file>` (sim/RouteRecord.gd): harness only, null otherwise.
static var recorder = null


func find(from: Vector2i, to: Vector2i, allow_vehicles := true,
		on_boat := false, mode4 := 0) -> int:
	var _t0 := Time.get_ticks_usec()
	var r0 := _find(from, to, allow_vehicles, on_boat, mode4)
	var dt := Time.get_ticks_usec() - _t0
	stat_find_us += dt
	if recorder != null:
		recorder.maybe_record(self, [from, to, allow_vehicles, on_boat, mode4], dt, r0)
	return r0


func _find(from: Vector2i, to: Vector2i, allow_vehicles := true,
		on_boat := false, mode4 := 0) -> int:
	trimmed = false
	last_partial = false
	var r := _find_core(from, to, allow_vehicles, on_boat, mode4)
	if epoch < 0:
		_tm_valid = false            # an unstamped memo lives for one search only
	# 0x421960, the export, runs only for a route that exists: the driver
	# never answers 2 (see the tail of _find_core).
	if r == R_REACHED:
		trimmed = trim_tail(order_type, to)
	return r


# =============================================================================
# THE EXPORT'S TAIL TRIM — 0x00421960 (DECODED 2026-10-21, pathfinding.md)
# =============================================================================
#
# A MOVE (3), a BOARD (0x16) or order 0x29 whose boat route lands and then
# walks at most one cell keeps the walker aboard: the landing becomes the end
# of the route, and the driver sets walker[+0x10] |= 0x4000000 ([0x6513db] ->
# 0x420c7f), the "loose arrival" bit that makes MOVE's arrival test accept
# anything within 0x238 of the destination (PersonCommands.move_arrived).
# Only `order_type` (the walker's CURRENT command's type, -1 = none) decides;
# flag 0x4000 of the order-type table is set on exactly these three rows.
const TRIM_ORDERS := [3, 0x16, 0x29]
var order_type := -1
var trimmed := false                  # `[0x6513db]` after the last find()


# `to` is the search's destination in half-cells; the route is compared with
# it as bytes (the export narrows to 8 bits, the half-cell world is 256 wide).
func trim_tail(otype: int, to: Vector2i) -> bool:
	var n := route.size()
	if n <= 1 or not (otype in TRIM_ORDERS):
		return false
	var last: Vector2i = route[n - 1]
	if ((last.x - to.x) & 0xff) != 0 or ((last.y - to.y) & 0xff) != 0:
		return false                  # the route does not really end at `to`
	var lf := _flag_at(n - 1)
	var prev: Vector2i = route[n - 2]
	var pf := _flag_at(n - 2)
	if lf == 0 and pf == 1 and absi(last.x - prev.x) < 3 and absi(last.y - prev.y) < 3:
		route.resize(n - 1)                       # 0x421afc: drop the one foot step
		route_flag.resize(mini(route_flag.size(), n - 1))
		return true
	if n > 2:
		var prev2: Vector2i = route[n - 3]
		if lf == 0 and pf == 0 and _flag_at(n - 3) == 1 \
				and absi(last.x - prev2.x) < 3 and absi(last.y - prev2.y) < 3:
			route.resize(n - 2)                   # 0x421b5e: drop two foot steps
			route_flag.resize(mini(route_flag.size(), n - 2))
			return true
	return false


func _flag_at(i: int) -> int:
	return int(route_flag[i]) if i < route_flag.size() else 0


# The early-out's predicate (header above): false only when no on-foot search
# from half-cell `from` can arrive at half-cell `to`. Labels are AINav's flood
# fill over World.is_walkable, rebuilt when the land mask changes.
func foot_reachable(from: Vector2i, to: Vector2i) -> bool:
	if _nav == null or _nav_world_id != world.get_instance_id():
		_nav = AINavRef.new()
		_nav_world_id = world.get_instance_id()
	var tl: int = _nav.component_at(world, wrap_half(to.x) >> 1, wrap_half(to.y) >> 1)
	if tl == AINavRef.NO_LAND:
		return false
	for d in range(4):
		var nl: int = _nav.component_at(world, wrap_half(from.x + DIR_DX[d]) >> 1,
			wrap_half(from.y + DIR_DY[d]) >> 1)
		if nl == tl:
			return true
	return false


func _find_core(from: Vector2i, to: Vector2i, allow_vehicles := true,
		on_boat := false, mode4 := 0) -> int:
	find_count += 1
	last_from = from
	route = []
	route_flag = []
	last_result = R_FAILED
	last_steps = 0
	last_vehicle = 0
	if epoch < 0 or epoch != _memo_epoch:
		_memo.clear()
		if not _pass_memo.is_empty():
			_pass_memo.fill(0)
		if not _foot_memo.is_empty():
			_foot_memo.fill(0)          # it composes the passable answer
		if native != null:
			native.clear_find_memos()
		_memo_epoch = epoch
	_memo_ctx.clear()
	if native != null:
		native.clear_ctx_memo()
	_tm_sync()
	# 0x0042094f — from == to is decided before anything else runs.
	if from == to:
		last_result = R_REACHED
		return R_REACHED
	var cands := wrap_candidates(from, to)
	# `[esp+0x18]`: transitions are on unless the caller said no and the walker
	# is not already boat-capable (0x42098d).
	transitions = allow_vehicles or on_boat
	_vehicle_mode = vehicles != null and world != null \
		and int(vehicles.boat_count()) > 0
	var from_flag := 0
	var dest_flag := 0
	var start_boat := 0
	if _vehicle_mode:
		var fc := Vector2i(wrap_half(from.x) >> 1, wrap_half(from.y) >> 1)
		if (int(world.terrain_class_flags(fc.x, fc.y)) & PopWorld.CLASS_SOLID) == 0:
			start_boat = int(vehicles.any_boat_at(fc))
			from_flag = 1 if start_boat != 0 else 0
		var dc := Vector2i(wrap_half(to.x) >> 1, wrap_half(to.y) >> 1)
		var dflags: int = int(world.terrain_class_flags(dc.x, dc.y))
		dest_flag = 0 if (dflags & PopWorld.CLASS_SOLID) != 0 else 1
		# 0x004209d9: a destination on OPEN sea is refused to a walker that is
		# not boat-capable.
		if dest_flag == 1 and (dflags & PopWorld.CLASS_WATER) != 0 and not on_boat:
			return R_FAILED
	_dest_flag = dest_flag
	if reach_shortcut and not _vehicle_mode and world != null \
			and not foot_reachable(from, to):
		shortcut_count += 1
		return R_FAILED
	var lower := 0
	var upper := 2
	if not _vehicle_mode or not transitions or dest_flag == 0:
		lower = 1
	if mode4 != 0 and _vehicle_mode and transitions:
		lower = 4
		upper = 5
	if native == null:
		return _drive_gd(from, cands, lower, upper, mode4, from_flag, start_boat, on_boat)
	if native_check:
		return _drive_checked(from, cands, lower, upper, mode4, from_flag, start_boat, on_boat)
	return _drive_native(from, cands, lower, upper, mode4, from_flag, start_boat, on_boat)


# The driver's candidate / mode / mask loop and its partial-retry tail — the
# part of `_find_core` that `native` replaces.
func _drive_gd(from: Vector2i, cands: Array, lower: int, upper: int, mode4: int,
		from_flag: int, start_boat: int, on_boat: bool) -> int:
	var dest: Vector2i = cands[0]
	var best := R_FAILED
	# 0x00420aee..0x00420bc4: every WAY ROUND THE TORUS (wrap_candidates), each
	# through the mode loop and the two slope masks. A success ends it all; an
	# ENCLOSED answer is a sticky "partial" (edi, never reset) that ends only
	# the mode loop, so the next way round is still tried. The route block is
	# rebuilt by every step call, so a partial exit hands the tail the LAST
	# candidate's search (pathfinding.md "[0x006513d5] is a count of WRAP
	# CANDIDATES").
	for c in cands:
		dest = c
		for m in range(lower, upper):
			_mode_count = 0xff if m == 0 else (0 if m == 1 else mode4)
			for limit in [SLOPE_STRICT, SLOPE_LOOSE]:
				var r := _step(from, dest, limit, from_flag, start_boat)
				if r == R_REACHED:
					last_result = r
					_pull_route(route, route_flag, from, from_flag, last_vehicle)
					return r
				if r == R_ENCLOSED:
					best = R_ENCLOSED
			# `test edi, edi ; jnz` at 0x420b94: the flag is STICKY, so once any
			# candidate answered 2 every later candidate runs one mode only.
			if best == R_ENCLOSED:
				break
	# THE DRIVER ANSWERS ONLY 0 OR 1 (0x00420bbe..0x00420dc3, DECODED
	# 2026-10-27). With no success and no partial it returns 1 at once
	# (0x420bc4 -> 0x420db1). A PARTIAL (some step answered 2) goes to the
	# not-success tail 0x00420c9c, which stores 1 as the answer and only then
	# asks for the retry: transitions were on, the walker is not boat-capable
	# and the search found a vehicle -> run the step once more with
	# transitions off, for the current wrap candidate; a 0 from it is the one
	# way a partial becomes a route (compaction, 0x421b70 pull at 0x420d8d,
	# report, trim). Anything else: 1, and the partial route is NOT adopted.
	last_partial = best == R_ENCLOSED
	if last_partial and _vehicle_mode and transitions and not on_boat \
			and last_vehicle != 0:
		transitions = false
		_mode_count = 0
		var r2 := _step(from, dest, SLOPE_LOOSE, 0, 0)
		if r2 == R_REACHED:
			last_result = r2
			_pull_route(route, route_flag, from, 0, 0)
			return r2
	last_result = R_FAILED
	return R_FAILED


# --- the native driver ------------------------------------------------------

func _native_params(lower: int, upper: int, mode4: int, from_flag: int,
		start_boat: int, on_boat: bool) -> Dictionary:
	var oc := native_oracle.is_valid()
	if oc:
		var o: Array = native_oracle.call()
		native.set_oracle(o[0], o[1], o[2], o[3])
	return {"oracle": oc, "lower": lower, "upper": upper, "mode4": mode4, "from_flag": from_flag,
		"start_boat": start_boat, "on_boat": on_boat, "vehicle_mode": _vehicle_mode,
		"dest_flag": _dest_flag, "transitions": transitions,
		"ctx_empty": pass_ctx.is_empty(), "tm_valid": _tm_valid,
		"memo_terrain": memo_terrain, "pull_enabled": pull_enabled}


# `_drive_gd` in C++: the same answer, route and side effects.
func _drive_native(from: Vector2i, cands: Array, lower: int, upper: int, mode4: int,
		from_flag: int, start_boat: int, on_boat: bool) -> int:
	native.configure(passable, slope_ok, world, vehicles, walker)
	var flat := PackedInt32Array()
	for c in cands:
		flat.append(c.x)
		flat.append(c.y)
	var d: Dictionary = native.run(from, flat,
		_native_params(lower, upper, mode4, from_flag, start_boat, on_boat))
	var rt: PackedInt32Array = d["route"]
	var n := rt.size() / 3
	# Fresh arrays, as `_step` assigns: a caller may still hold the last ones.
	route = []
	route_flag = []
	route.resize(n)
	route_flag.resize(n)
	for i in range(n):
		route[i] = Vector2i(rt[3 * i], rt[3 * i + 1])
		route_flag[i] = rt[3 * i + 2]
	last_partial = bool(d["partial"])
	last_vehicle = int(d["last_vehicle"])
	last_steps = int(d["last_steps"])
	_mode_count = int(d["mode_count"])
	transitions = bool(d["transitions"])
	_limit = int(d["limit"])
	_los_vehicle = int(d["los_vehicle"])
	_met_head_on = bool(d["met_head_on"])
	stat_routes += int(d["st_routes"])
	stat_len_before += int(d["st_len_before"])
	stat_len_after += int(d["st_len_after"])
	stat_pull_us += int(d["st_pull_us"])
	pulled_count += int(d["st_pulled"])
	last_result = int(d["result"])
	return last_result


# Everything a driver run leaves behind that anything reads afterwards.
func _drive_outputs(r: int) -> Dictionary:
	return {"r": r, "route": route.duplicate(), "route_flag": route_flag.duplicate(),
		"last_result": last_result, "last_partial": last_partial,
		"last_vehicle": last_vehicle, "last_steps": last_steps,
		"mode_count": _mode_count, "transitions": transitions, "limit": _limit,
		"los_vehicle": _los_vehicle, "met_head_on": _met_head_on,
		"pulled": pulled_count, "routes": stat_routes,
		"len_before": stat_len_before, "len_after": stat_len_after}


# The GDScript memos in the native core's layout (an unsized array is empty).
func memo_state_gd() -> Dictionary:
	var z := PackedByteArray()
	z.resize(2 * 65536)
	var cls := PackedInt32Array()
	cls.resize(PopWorld.CELLS)
	cls.fill(-1)
	return {"pass": _pass_memo if _pass_memo.size() == z.size() else z,
		"slope": _slope_memo if _slope_memo.size() == z.size() else z,
		"foot": _foot_memo if _foot_memo.size() == z.size() else z,
		"cls": _cls_memo if _cls_memo.size() == cls.size() else cls,
		"memo": _memo, "memo_ctx": _memo_ctx}


# Compare two memo states; "" when equal, else the first differing part.
static func memo_diff(a: Dictionary, b: Dictionary) -> String:
	for k in ["pass", "slope", "foot", "cls"]:
		if a[k] != b[k]:
			return k
	for k in ["memo", "memo_ctx"]:
		var da: Dictionary = a[k]
		var db: Dictionary = b[k]
		if da.size() != db.size():
			return k
		for key in da:
			if not db.has(key) or bool(db[key]) != bool(da[key]):
				return k
	return ""


# `--route-native-check`: run the search in GDScript, rewind the planner's
# state, run it natively, and compare the two runs' every output and memo.
# The native run's state is the one kept (it is identical when they agree).
func _drive_checked(from: Vector2i, cands: Array, lower: int, upper: int, mode4: int,
		from_flag: int, start_boat: int, on_boat: bool) -> int:
	var pre := [transitions, _mode_count, _limit, _los_vehicle, _met_head_on,
		last_vehicle, last_steps, last_partial, last_result, pulled_count,
		stat_routes, stat_len_before, stat_len_after, stat_pull_us]
	var ms0 := memo_state_gd()
	var nm0: Dictionary = native.memo_state()
	var pre_diff := memo_diff(ms0, nm0)
	var rg := _drive_gd(from, cands, lower, upper, mode4, from_flag, start_boat, on_boat)
	var og := _drive_outputs(rg)
	var mg := memo_state_gd()
	transitions = pre[0]; _mode_count = pre[1]; _limit = pre[2]; _los_vehicle = pre[3]
	_met_head_on = pre[4]; last_vehicle = pre[5]; last_steps = pre[6]
	last_partial = pre[7]; last_result = pre[8]; pulled_count = pre[9]
	stat_routes = pre[10]; stat_len_before = pre[11]; stat_len_after = pre[12]
	stat_pull_us = pre[13]
	var rn := _drive_native(from, cands, lower, upper, mode4, from_flag, start_boat, on_boat)
	var on := _drive_outputs(rn)
	native_checks += 1
	var bad: Array = []
	if pre_diff != "":
		bad.append("pre_memo:" + pre_diff)
	for k in og:
		if og[k] != on[k]:
			bad.append(k)
	var md := memo_diff(mg, native.memo_state())
	if md != "":
		bad.append("memo:" + md)
	if not bad.is_empty():
		native_mismatches += 1
		print("ROUTE_NATIVE_MISMATCH from=%s to=%s veh=%s fields=%s gd=%s native=%s" % [
			from, cands[0], _vehicle_mode, bad, og["r"], on["r"]])
	return rn


# =============================================================================
# THE ROUTE REPORT — 0x00422df0 (DECODED 2026-10-21, pathfinding.md)
# =============================================================================
#
# A REPORT, not a route change: the finished route's length in half-cell steps
# and the set of live tribes whose territory (`cell[+0xf] >> 4`, one bit per
# tribe) it crosses. The engine walks every leg (the start point to route[0],
# then route[i] -> route[i+1]) with the search's own DDA and, per half-cell
# step, counts one and ORs the territory byte of the cell stepped INTO.
#
# `territory.call(hx, hy) -> int` is that byte's high nibble (bit t = tribe t's
# base disc covers the half-cell's cell); `live.call(t) -> bool` is "tribe t is
# still in the game" (the inverse of FUN_00419480: an eliminated tribe is
# masked off). The result also carries the caller's answer, FUN_00494d10's:
# 1 no route, 0 a route through own / neutral ground, 2 a route through a
# living ENEMY's territory (`crossed & ~(1 << owner)`).
#
# FUN_00494d10, called by FUN_00494a20 at 0x494b0e: the consumer now exists
# (sim/WoodList.gd calls `route`). It is the site WOOD LIST's background route
# evaluation, DECODED (docs/engine/decodes/wood_list.md §5, oracle wl_eval): `find` from
# the site's door cell to the block's nearest passable wood cell, then
# `report`; class 1 or 2 excludes the block, class 0 re-scores it by `len`.
# Brief B-WL1 wires it.
var last_from := Vector2i.ZERO


func report(territory: Callable, live: Callable, owner := -1, tribes := 4) -> Dictionary:
	var out := {"len": 0, "crossed": 0, "class": 1}
	if last_result == R_FAILED:
		return out
	var m := 0
	var n := 0
	var legs: Array = [last_from]
	legs.append_array(route)
	for i in range(1, legs.size()):
		var a: Vector2i = legs[i - 1]
		var b: Vector2i = legs[i]
		var dx := b.x - a.x
		var dy := b.y - a.y
		var adx := absi(dx)
		var ady := absi(dy)
		var dir_x := 1 if dx > 0 else 3
		var dir_y := 0 if dy > 0 else 2
		if dx == 0:
			dir_x = dir_y
		if dy == 0:
			dir_y = dir_x
		var err := (adx / 2) + (ady / 2)
		var x := a.x
		var y := a.y
		while x != b.x or y != b.y:
			var dir: int
			if adx <= err:
				dir = dir_y
				err -= adx
			else:
				dir = dir_x
				err += ady
			x += DIR_DX[dir]
			y += DIR_DY[dir]
			n += 1
			if territory.is_valid():
				m |= int(territory.call(wrap_half(x), wrap_half(y)))
	for t in range(tribes):
		if live.is_valid() and not bool(live.call(t)):
			m &= ~(1 << t)
	out["len"] = n
	out["crossed"] = m
	var enemy := m
	if owner >= 0:
		enemy = m & ~(1 << owner)
	out["class"] = 2 if enemy != 0 else 0
	return out


# Cells rather than half-cells, for callers that live on the sim grid.
func route_cells() -> Array:
	var out: Array = []
	for p in route:
		var c := Vector2i(wrap_half(int(p.x)) >> 1, wrap_half(int(p.y)) >> 1)
		if out.is_empty() or out[out.size() - 1] != c:
			out.append(c)
	return out


# The route as (cell x, cell y, flag) — the vehicle-aware form. A consecutive
# pair of equal cells with equal flags collapses (the engine's compaction drops
# consecutive equal POINTS, 0x00420bf8, and two half-cells of one cell are one
# point to the sim).
func route_points() -> Array:
	var out: Array = []
	for i in range(route.size()):
		var p: Vector2i = route[i]
		var f: int = int(route_flag[i]) if i < route_flag.size() else 0
		var c := Vector3i(wrap_half(p.x) >> 1, wrap_half(p.y) >> 1, f)
		if out.is_empty() or out[out.size() - 1] != c:
			out.append(c)
	return out


# =============================================================================
# STRING PULLING — 0x00421b70, and its line of sight 0x00421cb0 (DECODED
# 2026-10-21, docs/engine/pathfinding.md, oracles route_pull / route_los)
# =============================================================================
#
# `blocked_fn.call(x, y, dir) -> bool` is "the oracle 0x422020 refuses the step
# from (x, y) along dir"; left unset it is the planner's own `_probe` with
# vehicle transitions OFF (`[0x6513d7] = 0`: no boarding may happen on a
# shortcut). Raw coordinates, no wrapping, no budget; the end point's own cell
# is tested only as the last step's target.
func los(ax: int, ay: int, bx: int, by: int, flag: int,
		blocked_fn: Callable = Callable()) -> bool:
	if not blocked_fn.is_null() or native == null:
		return _los_core(ax, ay, bx, by, flag, blocked_fn)
	# The native core's own probe and memos (sim/NativeRoute.gd).
	if epoch >= 0:
		_tm_sync()
	native.configure(passable, slope_ok, world, vehicles, walker)
	var lp := _native_params(1, 2, 0, 0, 0, false)
	lp["limit"] = _limit
	lp["los_vehicle"] = _los_vehicle
	var nr := bool(native.los(ax, ay, bx, by, flag, lp))
	if native_check:
		var gr := _los_core(ax, ay, bx, by, flag)
		native_checks += 1
		if gr != nr:
			native_mismatches += 1
			print("ROUTE_NATIVE_MISMATCH los a=(%d,%d) b=(%d,%d) gd=%s native=%s" % [
				ax, ay, bx, by, gr, nr])
	return nr


# The line of sight in GDScript (the reference; also every `blocked_fn` call).
func _los_core(ax: int, ay: int, bx: int, by: int, flag: int,
		blocked_fn: Callable = Callable()) -> bool:
	var dx := bx - ax
	var dy := by - ay
	var adx := absi(dx)
	var ady := absi(dy)
	var dir_x := 1 if dx > 0 else 3
	var dir_y := 0 if dy > 0 else 2
	if dx == 0:
		dir_x = dir_y
	if dy == 0:
		dir_y = dir_x
	var err := (adx / 2) + (ady / 2)
	var use_probe := blocked_fn.is_null()
	if use_probe and epoch >= 0:
		_tm_sync()                   # (a no-op inside a search: same stamp)
	var ctx := {"vehicle": _los_vehicle}
	var x := ax
	var y := ay
	while x != bx or y != by:
		var dir: int
		if adx <= err:
			dir = dir_y
			err -= adx
		else:
			dir = dir_x
			err += ady
		if use_probe:
			if _probe(Vector2i(x, y), flag, dir, _limit, ctx, false) != 0:
				return false
		elif bool(blocked_fn.call(x, y, dir)):
			return false
		x += DIR_DX[dir]
		y += DIR_DY[dir]
	_trans = false                   # (probe scratch; see `_step`'s exit)
	return true


# `pts` is [cur, wp0, wp1, ...] as Vector3i(x, y, flag) — slot 0 is the block's
# current point and is never touched. Shortens the waypoints in place, from
# index `start`; returns true iff anything was dropped.
func pull(pts: Array, start := 0, blocked_fn: Callable = Callable()) -> bool:
	var changed := false
	var count: int = pts.size() - 1            # waypoints
	var dirty := true
	while dirty:
		var here: Vector3i = pts[start]        # wp[start-1], or cur when start = 0
		dirty = false
		var i := start
		var w := start
		while i < count:
			var jumped := false
			for k in range(4, 0, -1):
				var j := i + k
				if j < count:
					var cand: Vector3i = pts[j + 1]
					if (cand.z & 0xff) == (here.z & 0xff) \
							and _los_core(here.x, here.y, cand.x, cand.y, here.z,
								blocked_fn):
						i = j
						dirty = true
						changed = true
						jumped = true
						break
			if jumped:
				continue
			pts[w + 1] = pts[i + 1]
			here = pts[i + 1]
			w += 1
			i += 1
		count = w
		pts.resize(count + 1)
	return changed


static func _manhattan(pts: Array) -> int:
	var n := 0
	for i in range(1, pts.size()):
		n += absi(pts[i].x - pts[i - 1].x) + absi(pts[i].y - pts[i - 1].y)
	return n


# Pull a route (parallel arrays of half-cell points and flags) in place, from
# the point `cur` with `cur_flag`, as the engine does to every built route.
func _pull_route(r: Array, rf: Array, cur: Vector2i, cur_flag: int,
		vehicle: int) -> void:
	if not pull_enabled:
		return
	_los_vehicle = vehicle
	# The compaction that precedes every pull (0x420bf8 / 0x4215cb): equal
	# CONSECUTIVE points (x and y; the flag is not compared) are dropped.
	var pts: Array = [Vector3i(cur.x, cur.y, cur_flag)]
	for i in range(r.size()):
		var p: Vector2i = r[i]
		if pts.size() > 1 and pts[pts.size() - 1].x == p.x and pts[pts.size() - 1].y == p.y:
			continue
		pts.append(Vector3i(p.x, p.y, int(rf[i]) if i < rf.size() else 0))
	var before := pts.size()
	var t0 := Time.get_ticks_usec()
	var len0 := _manhattan(pts)
	if pts.size() >= 3:
		pull(pts, 0)
	stat_routes += 1
	stat_len_before += len0
	stat_len_after += _manhattan(pts)
	stat_pull_us += Time.get_ticks_usec() - t0
	pulled_count += before - pts.size()
	r.resize(pts.size() - 1)
	rf.resize(pts.size() - 1)
	for i in range(1, pts.size()):
		var q: Vector3i = pts[i]
		r[i - 1] = Vector2i(q.x, q.y)
		rf[i - 1] = q.z


# --- the oracle, 0x00422020, with its vehicle arms ---------------------------
#
# Returns the engine's own code: 0 passable, 1 obstruction, 3 slope mask,
# 4 water and no boardable boat, 5 afloat with land ahead and no berth,
# 6 afloat with water the vehicle may not enter. Sets `_trans` when the step
# boards or leaves a vehicle ([0x6513dc]) and `ctx["vehicle"]` for a boarding.
# Without vehicles it is the old boolean: 0 or 1.
func _probe(p: Vector2i, flag: int, dir: int, limit: int, ctx: Dictionary,
		trans_now: bool) -> int:
	_trans = false
	var nx: int = p.x + DIR_DX[dir]
	var ny: int = p.y + DIR_DY[dir]
	if not _vehicle_mode:
		return 0 if _passable(nx, ny, limit) else 1
	# On foot, the four pure gates below compose to one answer per half-cell
	# and limit (`_foot_memo`, same stamp as their own memos); only the coast
	# arm's live boat test is asked afresh.
	if flag == 0 and _tm_valid and pass_ctx.is_empty():
		var li := _limit_slot(limit)
		if li >= 0:
			var fi := (li << 16) | ((nx & 0xff) << 8) | (ny & 0xff)
			var fv := _foot_memo[fi]
			if fv == 0:
				fv = _foot_code(nx, ny, limit)
				_foot_memo[fi] = fv
			if fv != FOOT_COAST:
				return fv - 1
			if not trans_now:
				return 4
			var cxv := (nx & 0xff) >> 1
			var cyv := (ny & 0xff) >> 1
			var vv: int = int(vehicles.boat_for(walker, Vector2i(cxv, cyv)))
			if vv == 0 or int(ctx["vehicle"]) == vv:
				return 4
			_trans = true
			ctx["vehicle"] = vv
			return 0
	# --- gate 1: the slope mask ---
	if slope_ok.is_valid() and not _slope(wrap_half(nx), wrap_half(ny), limit):
		return 3
	var cx := wrap_half(nx) >> 1
	var cy := wrap_half(ny) >> 1
	var cf: int = _cls_flags(cx, cy)
	if flag == 0:
		if _passable(nx, ny, limit):
			return 0
		if (cf & PopWorld.CLASS_SOLID) != 0:
			return 1
		if (cf & PopWorld.CLASS_COAST) == 0:
			return 4
		if not trans_now:
			return 4
		var v: int = int(vehicles.boat_for(walker, Vector2i(cx, cy)))
		if v == 0 or int(ctx["vehicle"]) == v:
			return 4
		_trans = true
		ctx["vehicle"] = v
		return 0
	# aboard
	if (cf & PopWorld.CLASS_SOLID) != 0:
		if not trans_now:
			return 5
		# The CURRENT cell must be a berth (vehicles.md 4.7 — the correction to
		# pathfinding.md, which wrote the NEXT cell).
		var here := Vector2i(wrap_half(p.x) >> 1, wrap_half(p.y) >> 1)
		if bool(vehicles.may_berth(int(ctx["vehicle"]), here)):
			_trans = true
			return 0
		return 5
	if (cf & PopWorld.CLASS_COAST) != 0 and (cf & 0x10) != 0:
		return 6
	return 0 if bool(vehicles.may_enter(Vector2i(cx, cy), int(ctx["vehicle"]))) else 6


# The on-foot vehicle-mode probe's pure part, stored as code + 1, or
# FOOT_COAST for "a coast cell: the live boat test decides" (the arms of
# _probe's `flag == 0` branch in their order).
const FOOT_COAST := 9


func _foot_code(nx: int, ny: int, limit: int) -> int:
	if slope_ok.is_valid() and not _slope(wrap_half(nx), wrap_half(ny), limit):
		return 3 + 1
	var cf: int = _cls_flags(wrap_half(nx) >> 1, wrap_half(ny) >> 1)
	if _passable(nx, ny, limit):
		return 0 + 1
	if (cf & PopWorld.CLASS_SOLID) != 0:
		return 1 + 1
	if (cf & PopWorld.CLASS_COAST) == 0:
		return 4 + 1
	return FOOT_COAST


func _trans_now(flag: int) -> bool:
	# `[0x6513d7] = [0x9557c5] && ([0x9557c6] == 0 || flag == 0)`.
	return transitions and (_mode_count == 0 or flag == 0)


# =============================================================================
# The STEP, 0x00421130 — walk the line, wall-follow round what blocks it
# =============================================================================
func _step(from: Vector2i, dest: Vector2i, limit: int, from_flag := 0,
		start_boat := 0) -> int:
	route = []
	route_flag = []
	_limit = limit
	var cur := from
	var cur_flag := from_flag
	var ctx := {"vehicle": start_boat}
	var count_left := _mode_count
	var steps := 0
	var arrived := false
	var met_head_on := false
	_met_head_on = false              # [0x6513da], cleared once per step call
	last_vehicle = start_boat

	while true:
		# --- outer: (re-)seed the DDA from wherever we now stand, 0x00421f30 -
		var dx := dest.x - cur.x
		var dy := dest.y - cur.y
		var adx := absi(dx)
		var ady := absi(dy)
		var dir_x := 1 if dx > 0 else 3
		var dir_y := 0 if dy > 0 else 2
		if dx == 0:
			dir_x = dir_y
		if dy == 0:
			dir_y = dir_x
		# `adx/2 + ady/2` — a signed halve, NOT a rounding bias.
		var err := (adx / 2) + (ady / 2)

		var blocked := false
		# The step being tried. Declared OUTSIDE the DDA loop so the BLOCKED
		# heading survives the break: 0x004212c0 turns the walkers either
		# side of exactly this `dir`.
		var dir := 0
		while true:
			# --- the DDA pick, 0x0042124b ---
			if adx <= err:
				dir = dir_y
				err -= adx
			else:
				dir = dir_x
				err += ady
			_mode_count = count_left
			var code := _probe(cur, cur_flag, dir, limit, ctx, _trans_now(cur_flag))
			if code != 0:
				blocked = true
				break
			steps += 1
			if _trans:
				# The step boards or leaves a vehicle: both ends are recorded,
				# the second with the flag toggled (0x00421712).
				last_vehicle = int(ctx["vehicle"])
				route.append(cur)
				route_flag.append(cur_flag)
				cur = Vector2i(cur.x + DIR_DX[dir], cur.y + DIR_DY[dir])
				cur_flag = 1 - cur_flag
				route.append(cur)
				route_flag.append(cur_flag)
				if route.size() >= ROUTE_CAP:
					break
			else:
				# A clear step records NOTHING — only the endpoints of a
				# straight run reach the route array (0x00421750).
				cur = Vector2i(cur.x + DIR_DX[dir], cur.y + DIR_DY[dir])
			if cur == dest:
				arrived = true
				break
			if steps > STEP_BUDGET:
				break
		if arrived or steps > STEP_BUDGET:
			break
		if route.size() >= ROUTE_CAP:
			break
		if not blocked:
			break

		# --- obstacle, 0x004212c0: record where we stopped ---
		route.append(cur)
		route_flag.append(cur_flag)
		if route.size() >= ROUTE_CAP:
			break

		# --- the afloat-beside-the-destination success, 0x00421337 ----------
		# Afloat, destination on land, the boat's cell a berth, and that cell
		# one of the eight around the destination: arrived.
		if _vehicle_mode and cur_flag != 0 and _dest_flag == 0:
			var cc := Vector2i(wrap_half(cur.x) >> 1, wrap_half(cur.y) >> 1)
			var dc := Vector2i(wrap_half(dest.x) >> 1, wrap_half(dest.y) >> 1)
			var ddx := PopWorld.wrap_delta(cc.x, dc.x)
			var ddy := PopWorld.wrap_delta(cc.y, dc.y)
			if maxi(absi(ddx), absi(ddy)) == 1 \
					and bool(vehicles.may_berth(int(ctx["vehicle"]), cc)):
				route.append(cur)
				route_flag.append(cur_flag)
				cur = dest
				cur_flag = 0
				arrived = true
				break

		# --- launch the two wall-followers, one turning each way ------------
		# `W[0].dir = (dir-1)&3`, `W[1].dir = (dir+1)&3` (0x004212c0), `dir`
		# being the step that was BLOCKED. We used the main axis toward the
		# destination instead; the two differ whenever the blocked step was
		# on the other axis, and then one walker starts with the wall on the
		# wrong side and spins on the spot while the other takes the long way
		# round — braves sent round two islands to a stone head (the playtester,
		# 2026-10-11: "won't worship the second one").
		var w0 := _new_walker(cur, dest, 1, (dir - 1) & 3, cur_flag, int(ctx["vehicle"]))
		var w1 := _new_walker(cur, dest, -1, (dir + 1) & 3, cur_flag, int(ctx["vehicle"]))
		_w0 = w0
		_w1 = w1
		_separated = false
		var winner = null
		while true:
			_advance(w0, limit, count_left)
			_advance(w1, limit, count_left)
			# 0x00421539: the latch is set once the two stand apart; each
			# walker's own met-check (0x004228d7, `_met_check`) may clear it.
			if not _separated and w0["p2"] != w1["p2"]:
				_separated = true
			steps += 2
			if _met_head_on:
				met_head_on = true
			if int(w0["state"]) == W_DEAD and int(w1["state"]) == W_DEAD:
				break
			if int(w0["state"]) == W_ARRIVED:
				winner = w0
				break
			if int(w1["state"]) == W_ARRIVED:
				winner = w1
				break
			if steps > STEP_BUDGET:
				break
		if winner == null:
			break

		# --- commit the winner's detour, 0x004229a0 -------------------------
		_compact_pull(winner, cur, cur_flag, int(ctx["vehicle"]))
		var committed := _commit(winner)
		if not committed:
			break
		cur = route[route.size() - 1]
		cur_flag = int(route_flag[route_flag.size() - 1])
		ctx["vehicle"] = int(winner["vehicle"])
		last_vehicle = int(ctx["vehicle"])
		# 0x0042177b — arrival is re-tested after every committed detour; an
		# afloat walker counts as arrived within one half-cell of the target.
		if cur_flag != 0:
			arrived = absi(cur.x - dest.x) <= 1 and absi(cur.y - dest.y) <= 1
		else:
			arrived = cur == dest
		if arrived:
			break
		if steps > STEP_BUDGET:
			break
		# 0x0042185e — one obstacle circumnavigated.
		if count_left != 0:
			count_left -= 1

	# --- the exit, 0x004218f7 ---
	last_steps = steps
	# The walkers and their latches are scratch of this call (re-made at every
	# obstacle, read only inside its walker loop): cleared so the planner's
	# state after a search is the same whichever core ran it (the native core
	# keeps them in C++; SaveGame dumps compare planner fields).
	_w0 = {}
	_w1 = {}
	_separated = false
	_trans = false
	if arrived:
		route.append(cur)
		route_flag.append(cur_flag)
		return R_REACHED
	return R_ENCLOSED if met_head_on else R_FAILED


func _new_walker(start: Vector2i, dest: Vector2i, turn: int, dir: int,
		flag := 0, vehicle := 0) -> Dictionary:
	return {
		"p1": start, "p2": start, "dest": dest,
		"turn": turn, "dir": dir,
		"state": W_RUNNING, "alive": true, "route": [], "rflag": [],
		"flag": flag, "vehicle": vehicle,
	}


# A walker's vehicle transition (0x0042246e): both ends recorded, the flag
# toggled, the walker ARRIVED — a boarding or a landing ends the detour.
func _walker_transition(w: Dictionary, p2: Vector2i, dir: int, turned: bool) -> void:
	var f := int(w["flag"])
	w["route"].append(p2)
	w["rflag"].append(f)
	p2 = Vector2i(p2.x + DIR_DX[dir], p2.y + DIR_DY[dir])
	f = 1 - f
	w["route"].append(p2)
	w["rflag"].append(f)
	w["state"] = W_ARRIVED
	if not turned:
		w["route"].append(p2)
		w["rflag"].append(f)
	w["p2"] = p2
	w["flag"] = f
	w["dir"] = dir
	_walker_cap(w, true)


# =============================================================================
# One tick of one wall-follower, 0x004222d0
# =============================================================================
func _advance(w: Dictionary, limit: int, count_left := 0) -> void:
	if int(w["state"]) != W_RUNNING:
		return
	var p2: Vector2i = w["p2"]
	var dest: Vector2i = w["dest"]
	var turn := int(w["turn"])
	var dir := int(w["dir"])
	var turned := false
	var ctx := {"vehicle": int(w["vehicle"])}
	_mode_count = count_left

	# --- 1. rotate AGAINST the turn until a heading is free (0x00422338) ----
	var found := false
	for i in range(4):
		if _probe(p2, int(w["flag"]), dir, limit, ctx, _trans_now(int(w["flag"]))) == 0:
			found = true
			break
		dir = (dir - turn) & 3
		turned = true
	if not found:
		w["state"] = W_DEAD              # walled in (0x0042292e)
		return
	# `[esp+0x40]` (0x0042238c): the heading of THIS step, kept apart from
	# `dir` once the hug below turns it. The overshoot latch (step 4) and both
	# leave-the-wall probes (step 6) read this one, not the turned heading.
	var step_dir := dir

	# --- 2. take the step ---------------------------------------------------
	if _trans:
		w["vehicle"] = int(ctx["vehicle"])
		_walker_transition(w, p2, dir, turned)
		return
	p2 = Vector2i(p2.x + DIR_DX[dir], p2.y + DIR_DY[dir])

	# --- 3. hug the wall: turn back toward it if we can (0x0042253f) --------
	var probe := (dir + turn) & 3
	if _probe(p2, int(w["flag"]), probe, limit, ctx, _trans_now(int(w["flag"]))) == 0:
		turned = true
		dir = probe
		if _trans:
			# The hug step is itself a boarding / landing.
			w["vehicle"] = int(ctx["vehicle"])
			_walker_transition(w, p2, dir, turned)
			return

	# --- 4. a waypoint is recorded ONLY when the heading changed ------------
	var appended := false
	if turned:
		w["route"].append(p2)
		w["rflag"].append(int(w["flag"]))
		appended = true
		# The jump table at 0x00422968: having overshot the destination along
		# the current heading kills the walker's "may leave the wall" licence.
		w["alive"] = true
		match step_dir:
			0: if p2.y > dest.y: w["alive"] = false
			1: if p2.x > dest.x: w["alive"] = false
			2: if p2.y < dest.y: w["alive"] = false
			3: if p2.x < dest.x: w["alive"] = false

	w["p2"] = p2
	w["dir"] = dir

	# --- 5. arrival ---------------------------------------------------------
	if p2 == dest:
		_walker_won(w, p2, turned)
		return
	# ...or, afloat, within one half-cell of it (0x004226d6..0x00422701).
	if int(w["flag"]) != 0 and absi(p2.x - dest.x) <= 1 and absi(p2.y - dest.y) <= 1:
		_walker_won(w, p2, turned)
		return

	# --- 6. may we leave the wall and strike for the destination again? -----
	if bool(w["alive"]) and _may_leave(w, p2, dir, step_dir, turn, dest, limit, ctx):
		_walker_won(w, p2, turned)
		return
	_met_check()
	_walker_cap(w, appended)


# The two walkers of the current obstacle and the latches they share.
var _w0: Dictionary = {}
var _w1: Dictionary = {}
var _separated := false               # [0x6513d9]
var _met_head_on := false             # [0x6513da]


# 0x004228d7, run at the end of EACH walker's tick that neither won nor was
# walled in — so walker 0 is checked against walker 1's position from the
# previous tick, then walker 1 against walker 0's new one. Met again after
# separating: facing opposite ways the obstacle is CLOSED on this side
# (`[0x6513da] = 1`, both walkers dead; the step returns 2 — not "a shorter
# route was found", 0x00422912); the same way round, the separation latch is
# cleared and they carry on (0x00422925).
func _met_check() -> void:
	if not _separated or _w0.is_empty() or _w0["p2"] != _w1["p2"]:
		return
	if ((int(_w1["dir"]) + 2) & 3) == int(_w0["dir"]):
		_met_head_on = true
		_w0["state"] = W_DEAD
		_w1["state"] = W_DEAD
	else:
		_separated = false


# 0x00422421 — every way a walker WINS (the arrival 0x4226d0 / 0x422701, the
# leave-the-wall tests 0x4228ac / 0x4228b6 / 0x4228d1, a vehicle transition)
# lands here: state 1, and unless this tick already recorded a waypoint (the
# heading changed, `[esp+0x24]`), the point it stands on is recorded NOW
# (0x0042242b..0x00422461). That last point is where the main walk resumes
# (`cur = route[len-1]` after the commit, 0x4217bf), so without it the next
# straight line starts back at the walker's last TURN — a different line, a
# longer walk, and a budget spent where the engine's is not (held by the
# nav_route oracle: 5 comb-world routes the engine finds failed here).
# Then the tail's cap test (0x00422938).
func _walker_won(w: Dictionary, p2: Vector2i, turned: bool) -> void:
	w["state"] = W_ARRIVED
	if not turned:
		w["route"].append(p2)
		w["rflag"].append(int(w["flag"]))
	_walker_cap(w, true)


# The tail, 0x00422938: a tick that recorded a waypoint kills the walker if its
# detour and the route so far reach the route cap.
func _walker_cap(w: Dictionary, appended: bool) -> void:
	if appended and (w["route"] as Array).size() + route.size() >= ROUTE_CAP:
		w["state"] = W_DEAD


# The leave-the-wall tests of step 6 (0x00422978 .. 0x004228d1).
func _may_leave(w: Dictionary, p2: Vector2i, dir: int, step_dir: int, turn: int,
		dest: Vector2i, limit: int, ctx: Dictionary) -> bool:
	# The two switch guards, jump tables 0x00422978 and 0x00422988. WITHOUT
	# THESE the walker escapes on its very first step: one step along the wall
	# leaves two clear cells ahead of it, the "I can see my way out" test
	# fires, and it declares victory while heading directly AWAY from the
	# destination. Traced on a plain 11-cell wall — both walkers "won" on tick
	# 0 with empty routes, the caller could not advance, and the search burned
	# its whole budget and returned failure. The guards are what make the
	# escape mean "past the obstacle" rather than "not touching it".
	#
	# A: we have not overshot the destination along the current heading. This
	#    is the same predicate as the `alive` table above, evaluated LIVE
	#    rather than latched at the last turn.
	match dir:
		0: if p2.y > dest.y: return false
		1: if p2.x > dest.x: return false
		2: if p2.y < dest.y: return false
		3: if p2.x < dest.x: return false
	# B: nor along the hug axis, in the OPPOSITE sense.
	match (dir + turn) & 3:
		0: if p2.y < dest.y: return false
		1: if p2.x < dest.x: return false
		2: if p2.y > dest.y: return false
		3: if p2.x > dest.x: return false
	var p1: Vector2i = w["p1"]
	# The detour must stay inside the box spanned by p1 and dest, grown by 1
	# (0x00422793..0x0042280f) — tested per axis only where p1 and dest
	# DIFFER on it: `jle` at 0x4227b6 / 0x4227f7 skips an axis on which they
	# are equal, so a detour that started level with its goal may wander that
	# axis freely.
	if p1.x < dest.x and (p2.x < p1.x - 1 or p2.x > dest.x + 1):
		return false
	if p1.x > dest.x and (p2.x > p1.x + 1 or p2.x < dest.x - 1):
		return false
	if p1.y < dest.y and (p2.y < p1.y - 1 or p2.y > dest.y + 1):
		return false
	if p1.y > dest.y and (p2.y > p1.y + 1 or p2.y < dest.y - 1):
		return false
	if p2 == p1:
		return false                      # back where the detour started
	var wf := int(w["flag"])
	# 0x00422872: the way ahead IN THE STEP'S HEADING is clear...
	if _probe(p2, wf, step_dir, limit, ctx, _trans_now(wf)) != 0:
		return false
	# ...then one step on along the CURRENT heading (0x00422889): lined up
	# with the destination on either axis, or the step's heading clear from
	# there too (0x004228bc): either way the wall is behind us.
	var t := Vector2i(p2.x + DIR_DX[dir], p2.y + DIR_DY[dir])
	if t.x == dest.x or t.y == dest.y:
		return true
	return _probe(t, wf, step_dir, limit, ctx, _trans_now(wf)) == 0


# 0x004215cb + 0x42166c: the winner's route is compacted (consecutive equal
# points dropped) and then string-pulled from the point the detour started at.
func _compact_pull(w: Dictionary, start: Vector2i, start_flag: int,
		vehicle: int) -> void:
	_pull_route(w["route"], w["rflag"], start, start_flag, vehicle)


# Append a walker's detour to the main route, dropping consecutive duplicates.
# Returns false if the route cap stopped it part way (0x004229a0).
func _commit(w: Dictionary) -> bool:
	var prev = null
	var rf: Array = w["rflag"]
	var wr: Array = w["route"]
	for i in range(wr.size()):
		var p: Vector2i = wr[i]
		var f := int(rf[i]) if i < rf.size() else 0
		if route.size() >= ROUTE_CAP:
			return false
		if prev != null and prev == p:
			continue
		route.append(p)
		route_flag.append(f)
		prev = p
	return not route.is_empty()
