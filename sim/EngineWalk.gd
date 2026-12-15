extends RefCounted
#
# THE ORDERED WALKER ON THE ENGINE'S MOVER — `--gfx walker=engine` (default).
# docs/engine/decodes/waypoint_step.md.
#
# An ordered person used to be a "grid glider": Main._step_order took one
# greedy cell step (World.step_toward) at a time and slid him there at 1.6
# cells/s. The engine has no such thing. Every turn every person is moved by
# the generic mover FUN_004e6d00 (sim/PersonMover.gd, oracle `mv_walk`: turn
# toward +0x57 at 256 a turn, the rolled speed, the slope impulse, the step test
# and the sidestep fan), and at the END of that routine FUN_004eadc0 steps the
# route: when he is within 0xe0 of the waypoint he is walking to (per axis, at
# its cell centre) he moves on to the next one, and at the last one the route is
# released and he steers at the walk's goal `+0x4f` itself. That routine's
# on-foot, land-route half is ported here as `waypoint_step` and held to the
# engine by `test_oracle_mv_waypoint` (gamedata/oracle/mv_waypoint.json, 3000
# calls of FUN_004eadc0 in Unicorn; python twin tools/mover_model.py).
#
# Keys on the person (the PersonMover map, plus):
#   ew       true while he walks this way (with wc_free, so Main draws him from
#            px/py and every WalkCast.release site hands him back to the cell
#            glide: a new order, a knock, a crew job)
#   ew_goal  +0x4f, the walk's goal point (engine units)
#   dest     +0x53 / +0x57, the point he steers at (what the mover reads)
#   path     the route's waypoints as CELLS (the planner's own sparse list);
#            `path_i` is +0x67. An empty path is "no route" (+0x63 == 0):
#            FUN_004eadc0 returns at once and he steers straight at the goal.
#   ew_r     the order's arrival box (per axis, strict), ew_gate: one turn in 4
#
# OURS, named:
#  * the ARRIVAL that ends the walk is each command's own test (FUN_004336c0 /
#    FUN_0043bb60 for a move, `|+0x4f - pos| < 0x70` for command 8's door,
#    0x6f at a tree...). Main passes the box; we do not run every command's
#    handler. On arrival he is handed back to the cell glide on the order's
#    cell with his true point kept as `sub`, so every cell-keyed consumer
#    (hut entry, queues, worship slots, crews) sees the same arrival as before.
#  * nothing gives a walk up: no progress test, no timer. A walk ends by its
#    order's arrival (or the order's own per-turn test, command 0x16's close
#    test in Main._ew_turns); a blocked walker sidesteps and re-plans
#    (waypoint_step.md §2). A route that uses a BOAT walks here too:
#    `route_step` runs FUN_004eadc0's on-foot boarding arms (vehicles.md §3.3,
#    oracle `mv_waypoint_board`); once aboard, the boat's driver steps the
#    route (Vehicles.gd) and the disembark leap hands him back to this walker.

const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const MoverO = preload("res://sim/PersonMover.gd")
const WalkCast = preload("res://sim/WalkCast.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")

const RADIUS_LAND := 0xe0          # FUN_004eadc0: a land waypoint before land (0x4eaeed)
const RADIUS_BOARD := 0x240        # ... before / at a vehicle waypoint (0x4eaf51)


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# The waypoint test's per-axis distance: s16 difference folded with
# `0xffff - d` (0x4eb0f8, the same one-short fold as FUN_004e7a10).
# `o`: the level file's origin on that axis (EnginePhysics.file_origin) — the
# s16 reads are of the engine's FILE-frame words, so the one-short fold lands
# on the file's 0x8000 line.
static func fold(a: int, b: int, o := 0) -> int:
	var d: int = absi(_s16(a - o) - _s16(b - o))
	if d > 0x7fff:
		d = 0xffff - d
	return d


# The centre of a waypoint's CELL: `((b & 0xfe) + 1) << 8` on the half-cell byte
# (0x4eaf86..0x4eafea), i.e. cell * 512 + 256.
# COMMAND 7's walk (fetch_wood_stall.md 5.1): the goal is the command point
# itself - moved one cell landward only when its cell is a COAST class
# (FUN_004e9d80, 0x4ea10e) - with no arrival box and no gate; command 7's own
# 0x838 (sub 0) and 0x70 (sub 2) windows end the walk. Returns [goal, r, gate].
const C7_R := 0
const C7_GATE := false


static func c7_walk(world, pt: Vector2i) -> Array:
	var c := Vector2i((pt.x >> 9) & 127, (pt.y >> 9) & 127)
	var nt: Vector2i = world.walk_target(c.x, c.y)
	var nd := Vector2i(((nt.x - c.x + 64) & 127) - 64, ((nt.y - c.y + 64) & 127) - 64)
	# The step is 0x200 along an axis and 0x16a (362) on each axis of a diagonal
	# (World.gd, the CLASS_DIR note).
	var step := 512 if (nd.x == 0 or nd.y == 0) else 362
	return [Vector2i((pt.x + nd.x * step) & 0xffff, (pt.y + nd.y * step) & 0xffff), C7_R, C7_GATE]


# FUN_004e9e80's endpoint rewrite, whole (docs/engine/decodes/vault_tree.md §2,
# oracle `walk_goal`). `pos`/`dest` engine units; `plans` = the walk plans
# (+0x0c & 0x2000000, not an airship rider: aboard 2); `aboard` 0 / 1 boat /
# 2 airship rider with `vpos` his vehicle; `s`/`d` = [flag 0x200, building id,
# class] of the start and destination cells; `blocked` = FUN_00518070 on the
# destination; `door_of(bid) -> Vector2i` = FUN_004044b0; `cls_at(point) ->
# int` = the class nibble of the cell a point lies in (FUN_004655f0 reads the
# point's CURRENT cell, so a door-moved goal steers by the door cell's shore).
# Returns {goal (+0x4f), moved (+0x10 |= 0x4000000), plan, from, to}.
static func walk_goal(pos: Vector2i, dest: Vector2i, plans: bool, aboard: int,
		vpos: Vector2i, s: Array, d: Array, blocked: bool, door_of: Callable,
		cls_at: Callable) -> Dictionary:
	var out := {"goal": dest, "moved": false, "plan": false, "from": pos, "to": dest}
	if not plans or aboard == 2:
		return out                                 # 0x4e9ee5 -> 0x4ea282
	# The ids arrive as `cell[+8] & 0x3ff` from the fixture; Main passes its
	# own building ids (+1), which can exceed 0x3ff, so they are not masked here.
	var sb := int(s[1])
	if sb != 0 and int(d[1]) == sb:
		return out                                 # same building: 0x4e9ff1
	var start := pos
	if (int(s[0]) & 0x200) != 0:
		start = door_of.call(sb)                   # 0x4ea00d
	var goal := dest
	var moved := false
	if (int(d[0]) & 0x200) != 0 and blocked:       # 0x4ea025..0x4ea062
		moved = true
		goal = door_of.call(int(d[1]))
	if aboard != 0:
		start = vpos                               # 0x4ea06a: no coast moves
	else:
		if (int(PopWorld.CLASS_FLAGS[int(s[2]) & 15]) & PopWorld.CLASS_COAST) != 0:
			start = _landward(start, int(cls_at.call(start)))
		if (int(PopWorld.CLASS_FLAGS[int(d[2]) & 15]) & PopWorld.CLASS_COAST) != 0:
			moved = true
			goal = _landward(goal, int(cls_at.call(goal)))
	out["plan"] = true
	out["moved"] = moved
	out["from"] = start
	out["to"] = goal
	if moved:
		out["goal"] = goal                         # 0x4ea151
	return out


# One step along a cell class's landward direction: (sin, cos) of
# `dir * 0x100 + 0x400`, `<< 9 >> 16` (0x4ea0ab..0x4ea0e2). A class with no
# direction (-1) still steps, at angle 0x300.
static func _landward(pt: Vector2i, cls: int) -> Vector2i:
	var ang: int = (int(PopWorld.CLASS_DIR[cls & 15]) * 0x100 + 0x400) & 0x7ff
	return Vector2i((pt.x + ((EnginePhysics.sin16(ang) << 9) >> 16)) & 0xffff,
		(pt.y + ((EnginePhysics.cos16(ang) << 9) >> 16)) & 0xffff)


static func centre(c: Vector2i) -> Vector2i:
	return Vector2i(((c.x & 127) << 9) + 256, ((c.y & 127) << 9) + 256)


# FUN_004eadc0 on foot, land route. `p` carries path / path_i / goal / dest /
# flags / phase / px / py. Returns "advance", "release", "reroute" or "".
# Waypoint flags are ignored here (the crew's and the formation's walks, which
# never carry a boat); an ordered walk goes through `route_step`, which runs the
# boarding arms too.
static func waypoint_step(p: Dictionary) -> String:
	return route_step(p, Callable(), Callable(), Callable(), true)


# FUN_004eadc0, the whole ON-FOOT half (P[+0x9f] == 0): the land route of
# waypoint_step.md §1 and the boarding arms of vehicles.md §3.3, read from
# 0x4eae00..0x4eb61d and held to the engine by the oracles `mv_waypoint` (land)
# and `mv_waypoint_board` (waypoint flags, the boat finders and the board).
#
#   kind(w) = 1 if w.flag == 0 else 2     (`cmp [wp+2], 1 ; sbb ; add 2`)
#   last    = n - 1 <= i; then AL = 3 if the route ends at a vehicle (rec+2 & 2)
#   AL 1 (land): radius 0xe0; the NEXT waypoint a vehicle one -> look ahead one
#                waypoint, board, radius 0x240                     (0x4eaeed)
#   AL 2 (vehicle waypoint on foot): board, radius 0x240           (0x4eaf08)
#   AL 3 (last, ends at a vehicle):  board by FUN_004664c0, 0x240  (0x4eaf0f)
#   target = centre(wp[i + look]); arrived = fold < radius + 1 on both axes
#   not arrived: (+0x2e & 0xf) == 0 and !FUN_004ebab0 -> re-route (0x4eb8c6)
#   the board (0x4eb47a): V = AL-kind finder at target's cell; !V or
#     !FUN_004657d0(P, V) -> re-route; a re-route request standing -> return;
#     the boarded waypoint the last one: unless AL 3, the goal's HIGH bytes
#     (+0x50 / +0x52, NOT masked by 0xfe) must equal the target's, else
#     re-route; then the route is released and +0x53 = +0x4f (no +0x57, no
#     steer bits: 0x4eb52f..0x4eb589);
#     else i += 1 + look, +0x53 = +0x57 = centre(wp[i]), steer, point mode.
# `find_boat(kind, cell) -> Variant` (kind 2 FUN_004663c0, 3 FUN_004664c0; a
# vehicle or null), `board(V) -> bool` (FUN_004657d0), `check() -> bool`
# (FUN_004ebab0, waypoint_step.md §1.2). `route_flags` (rec+2) on `p`, default 0.
# Returns "", "advance", "release", "reroute", "boarded" (aboard now; a
# boarded-last walk whose goal is elsewhere also carries the re-route request).
static func route_step(p: Dictionary, find_boat: Callable, board: Callable,
		check: Callable, land_only := false) -> String:
	var path: Array = p.get("path", [])
	if path.is_empty():
		return ""                                  # +0x63 == 0: no route
	var f := int(p["flags"])
	if (f & MoverO.F_SLIDE) != 0:
		return ""                                  # +0x0e & 8 (0x4eadf6)
	var pf: Array = [] if land_only else p.get("path_flags", [])
	var n := path.size()
	var i := int(p.get("path_i", 0))
	if i >= n:
		i = n - 1                                  # (never past the end here)
	var kind_i := 1 if (i >= pf.size() or int(pf[i]) == 0) else 2
	var last := n - 1 <= i
	var kind_next := 0
	var al := kind_i
	if not last:
		kind_next = 1 if (i + 1 >= pf.size() or int(pf[i + 1]) == 0) else 2
	elif (int(p.get("route_flags", 0)) & 2) != 0:
		al = 3
	var look := 0
	var action := 0
	var r := RADIUS_LAND
	if al == 1:
		if kind_next == 2:
			look = 1
			action = 2
			r = RADIUS_BOARD
	elif al == 2:
		action = 2
		r = RADIUS_BOARD
	else:
		action = 3
		r = RADIUS_BOARD
	var t := centre(path[i + look])
	r += 1                                         # `inc edx` at 0x4eb10c: < r + 1
	if not (fold(int(p["px"]), t.x, EnginePhysics.file_origin.x) < r \
			and fold(int(p["py"]), t.y, EnginePhysics.file_origin.y) < r):
		if (int(p.get("phase", 0)) & 0xf) == 0 and check.is_valid() and not bool(check.call()):
			p["flags"] = f | MoverO.F_REROUTE      # 0x4eb8c6..0x4eb8e1
			return "reroute"
		return ""
	var lastb := i + look >= n - 1
	var g: Vector2i = p.get("ew_goal", t)
	if action == 0:
		if not lastb:
			i += 1
			p["path_i"] = i
			p["dest"] = centre(path[i])            # +0x53 = +0x57 = the next centre
			p["flags"] = (f | MoverO.F_STEER) & ~MoverO.F_ANGLE
			return "advance"
		if ((g.x >> 8) & 0xfe) == ((t.x >> 8) & 0xfe) and ((g.y >> 8) & 0xfe) == ((t.y >> 8) & 0xfe):
			release_route(p)                       # 0x4eb277: +0x63 = 0, +0x67 = 0
			p["dest"] = g                          # +0x53 = +0x4f ; +0x57 = +0x53
			p["flags"] = (f | MoverO.F_STEER) & ~MoverO.F_ANGLE
			return "release"
		p["flags"] = f | MoverO.F_REROUTE          # 0x4eb2e6: the route ends short
		return "reroute"
	# The board (0x4eb47a).
	var v = find_boat.call(action, path[i + look]) if find_boat.is_valid() else null
	var got := v != null and board.is_valid() and bool(board.call(v))
	if not got:
		f |= MoverO.F_REROUTE                      # 0x4eb4da
		p["flags"] = f
	if (f & MoverO.F_REROUTE) != 0:
		return "boarded" if got else "reroute"     # 0x4eb4e1: a standing request returns
	if lastb:
		if action != 3 and (((g.x >> 8) & 0xff) != ((t.x >> 8) & 0xff)
				or ((g.y >> 8) & 0xff) != ((t.y >> 8) & 0xff)):
			p["flags"] = f | MoverO.F_REROUTE      # 0x4eb51e
			return "boarded"
		release_route(p)                           # 0x4eb52f
		p["dest"] = g                              # +0x53 = +0x4f (+0x57 untouched)
		return "boarded"
	i += 1 + look                                  # 0x4eb58a..0x4eb59b
	p["path_i"] = i
	p["dest"] = centre(path[i])
	p["flags"] = (f | MoverO.F_STEER) & ~MoverO.F_ANGLE
	return "boarded"


static func release_route(p: Dictionary) -> void:
	p["path"] = []
	p["path_flags"] = []
	p["path_i"] = 0
	p["route_id"] = 0
	p.erase("route_flags")


# COMMAND 8 SUB 4, THE TURN TO THE WAY IN (FUN_00434610, 0x434bfc..0x434c79):
# before the straight walk (FUN_004e9dd0 at 0x434c94) the executor takes the
# bearing from his position (+0x3d/+0x3f) to FUN_00404420's front point
# (`atan(s16 dx, -s16 dy) & 0x7ff`, FUN_00586074) and writes it AT ONCE into
# the facing +0x5d (0x434c6b), into +0x57 when he steers by heading (flag
# 0x80, 0x434c64), and into the drawn heading +0x26, turned 0x400 when flag
# 0x8000 is set (0x434c68..0x434c79). So he walks straight in from his first
# step; the mover's 256-a-turn steer has nothing left to close.
# docs/engine/decodes/hut_walk_in.md section 1.2.
static func face_way_in(u: Dictionary, pos: Vector2i, front: Vector2i) -> void:
	var a := EnginePhysics.bearing(_s16(front.x - pos.x), _s16(front.y - pos.y))
	var f := int(u.get("flags", 0))
	if (f & MoverO.F_ANGLE) != 0:
		u["panic_dir"] = a
	u["facing"] = a
	u["drawn"] = (a + 0x400) & 0x7ff if (f & MoverO.F_DRAWN_FLIP) != 0 else a


# Can this walk go on the engine walker? Not aboard, not a verification walker,
# not in a tower or a yard, not thrown or fighting. A route with a boat on it
# walks here too: route_step runs FUN_004eadc0's boarding arms.
static func eligible(u: Dictionary) -> bool:
	if u.has("veh") or u.has("fixed_dir") or u.has("tower") \
			or u.has("yard") or bool(u.get("thrown", false)) or int(u.get("fight", 0)) != 0:
		return false
	return true


# Start (or re-seat) the walk: engine position from where he is DRAWN, aimed at
# the current waypoint (or the goal with no route), FUN_004d4f40's speed roll on
# the walk's first turn (`base + roll % max(base >> 2, 1)`). `r` is the order's
# arrival box, `gate` its one-turn-in-four test.
static func start(people, u: Dictionary, goal: Vector2i, base: int, roll: int,
		r: int, gate: bool) -> void:
	var at: Vector2i = WalkCast.engine_pos(u)
	u["px"] = at.x
	u["py"] = at.y
	u["opx"] = at.x
	u["opy"] = at.y
	people.move_to(u, (at.x >> 9) & 127, (at.y >> 9) & 127)
	u["wc_free"] = true
	u["ew"] = true
	u["t"] = 1.0
	u.erase("sub")
	u.erase("from_off")
	u["ew_goal"] = Vector2i(goal.x & 0xffff, goal.y & 0xffff)
	var path: Array = u.get("path", [])
	var i := int(u.get("path_i", 0))
	u["dest"] = centre(path[i]) if i < path.size() else u["ew_goal"]
	u["flags"] = (int(u["flags"]) & ~(MoverO.F_ANGLE | MoverO.F_SNAP | MoverO.F_SIDESTEP
		| MoverO.F_FOOT_ESCAPE | MoverO.F_ARRIVE | MoverO.F_REROUTE)) | MoverO.F_STEER
	u["unblocked"] = 0                             # `+0x65 = 0` on a new route (0x4ea1ae)
	u["side_t"] = 0
	if not u.has("facing"):
		u["facing"] = 0
	u["speed"] = base + roll % maxi(base >> 2, 1)
	u["ew_r"] = r
	u["ew_gate"] = gate
	u["fanim"] = "run"


# The order's arrival test against the goal: |pos - goal| < r on both axes
# (FUN_0043bb60's fold), one turn in four when `ew_gate` (FUN_004336c0).
static func arrived(u: Dictionary) -> bool:
	var g: Vector2i = u["ew_goal"]
	if bool(u.get("ew_s17", false)) and not u.has("pt_goal"):
		return arrived_s17(int(u["px"]), int(u["py"]), g, int(u.get("hop", 0)))
	if bool(u.get("ew_gate", false)) and (int(u.get("phase", 0)) & 3) != 0:
		return false
	var r := int(u.get("ew_r", 0x1b8))
	return fold(int(u["px"]), g.x, EnginePhysics.file_origin.x) < r \
		and fold(int(u["py"]), g.y, EnginePhysics.file_origin.y) < r


# STATE 17's ARRIVAL (idle_movement.md 1.1-1.2, level1_hut_race.md 12): an
# idle walk is no command, so no command's window ends it. State 17's enter
# FUN_004d6f90 (0x4d711e..0x4d713f) and its per-turn body FUN_004d3dd0 (case
# 0x4d3655) both ask, EVERY turn, whether `+0x7e == 0` and his position and the
# move target `+0x4f` share a cell — `((a ^ b) & 0xfe00) == 0` on both u16
# axes — and if so he enters state 19 there. No box and no one-turn-in-four
# gate (those are command 3's, FUN_004336c0).
static func arrived_s17(px: int, py: int, goal: Vector2i, hop: int) -> bool:
	if hop != 0:
		return false
	return ((px ^ goal.x) & 0xfe00) == 0 and ((py ^ goal.y) & 0xfe00) == 0


# One game turn: the mover, then the waypoint step (FUN_004e6d00's tail), its
# boarding arms reaching the vehicles through the three callables (route_step).
static func turn(people, u: Dictionary, world, find_boat := Callable(),
		board := Callable(), check := Callable()) -> String:
	var mv = people.mover
	mv.world = world
	mv.people = people
	u["opx"] = int(u["px"])
	u["opy"] = int(u["py"])
	mv.physics(u)
	return route_step(u, find_boat, board, check)


# THE SUB-CELL KEEP RULE (P101, 2026-11-27). A person's position in the engine
# is ONE word pair, `+0x3d/+0x3f` (sim/Person.gd), written by the mover and
# read by everything; no routine snaps it to a cell centre when a walk, a
# formation or a vehicle lets him go (EngineWalk.finish, FormationWalk._leave,
# Main's vehicle drop, Main._stand_at_px), so there is no threshold to decode:
# the point is kept exactly, at any distance from the cell centre. Our cell
# glide carries it as `sub` (cells off the centre of `gx/gy`); only an offset
# of exactly zero is the plain centre. The old bounds (keep only if
# 0.01 < |sub| <= 1.5, or 1.0) were ours, and snapped a man by up to 5 units,
# or by more than a cell, the frame he was handed back.
static func keep_sub(u: Dictionary, so: Vector2) -> void:
	if so != Vector2.ZERO:
		u["sub"] = so
	else:
		u.erase("sub")


# Hand him back to the cell glide ON cell `c` (the order's), his true point kept
# as `sub` - or, with c.x < 0, on the cell he stands in (WalkCast.release).
static func finish(people, u: Dictionary, c: Vector2i) -> void:
	var px := int(u.get("px", 0))
	var py := int(u.get("py", 0))
	var had := u.has("px")
	WalkCast.release(u)
	if not had or c.x < 0:
		return
	if c != Vector2i(int(u["gx"]), int(u["gy"])):
		people.move_to(u, c.x, c.y)
	var so := Vector2(PopWorld.wrap_deltaf(float(c.x), float(px - 256) / 512.0),
		PopWorld.wrap_deltaf(float(c.y), float(py - 256) / 512.0))
	keep_sub(u, so)
	u["fx"] = float(c.x) + (so.x if u.has("sub") else 0.0)
	u["fy"] = float(c.y) + (so.y if u.has("sub") else 0.0)
	u["tx"] = c.x
	u["ty"] = c.y
