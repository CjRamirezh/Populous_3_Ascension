extends RefCounted
#
# THE VEHICLE YARDS — Boat Houses (13, 14) and Balloon Huts (15, 16).
#
# docs/engine/decodes/vehicles.md section 2, from D3DPopTB.exe: the building think
# `FUN_00406600` (reached through `typerec[+0x48] & 0x40` at 0x403574), the
# lodger's work cycle `FUN_004da5b0` (sub-states 10/11 of command 8) and the
# slipway display `FUN_004fc090` (thing 6/7).
#
# THE SHAPE OF IT. A yard is a dwelling whose lodgers STAY ON THE MAP and work.
# Followers sent in (command 8) take a slot (`FUN_00407150`, capacity
# `typerec[+0x20]`: 4 boat / 6 balloon) but mode 3 of `FUN_004d80e0` does not take
# them off the map. Each turn the yard looks at its lodgers: some stand at the
# slip working, some are out on a WOOD RUN (job 7 of the construction crew's
# machine, the yard as the delivery target, sim/Construction.gd `yard_haul`), and
# delivered wood piles up in the store `B[+0xa4]`. When the store reaches the
# vehicle's cost (boat 400, airship 300 at runtime) the first idle lodger is put
# into the new vehicle as its DRIVER and told to go to a berth. No mana, no timer
# other than the wood runs and the work cycle, no per-tribe limit.
#
# Pure functions first (the tests call them); the stateful half is `turn()`.
#
# DECODED AND LABELLED (nothing here is fitted to footage):
#  * The lodgers' work cycle (FUN_004da5b0, 0x4da5b0..0x4da9a9) is DECODED and
#    walks on engine positions (vehicles.md 2.2): straight steers (FUN_004e9dd0)
#    to the slip point (window 0x38 + 0x200), to a point 128 units off it along
#    one game-RNG heading (window 0x38 + 0x38), and for a wood run to the FRONT
#    point (FUN_00404420, `< 0x70`), with pass bit 2 so they cross their own
#    yard's footprint. The wood run itself is job 7's machine on engine
#    positions, the yard building's door and front its points
#    (Construction._work_build_free, plan_points).
#  * Step 0x31's work-turn counter `P[+0x70]` is reset to 0 when a wood run ends -
#    DECODED (0x4da5f3, the fresh-entry block; vehicles.md 14.3).
#  * The launch heading is DECODED (vehicles.md 11.1, `0x406c51`): `(d & 7) << 8`
#    with d the launch cell's class direction (away from the land), 0x400 on a
#    cell with none. See `launch_heading`.
#  * `FUN_0040b6d0(B, &pos)` (the dock clear before the launch) IS done:
#    World.dock_clear_disc, vehicles.md 13.2.
#  * `FUN_00464ae0(V, pos, out, P)` is `Vehicles.find_berth` with the passenger:
#    MWSEARCH order, a route test (`FUN_004ea920`, Main's `berth_reach`) over up to
#    4 tries, the nudge base the raw position (vehicles.md 14.5).

const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const PersonMover = preload("res://sim/PersonMover.gd")
const PassThrough = preload("res://sim/PassThrough.gd")

# --- the lodger's sub-states on P[+0xa8] (FUN_004da5b0) ---
const STEP_TO_DOOR := 0x1f     # set by the yard: walk to the door, start a wood run
const STEP_TO_SLIP := 0x2f
const STEP_PICK := 0x30
const STEP_WORK := 0x31

const WORK_BASE := 16          # P[+0xaa] = (rng() & 0x1f) + 16
const WORK_MASK := 0x1f
const SLIP_BOX := 0x38 + 0x200  # step 0x2f: FUN_00432da0(pos, 0x38, goal, 0x200)
const WORK_BOX := 0x38 + 0x38   # step 0x30: FUN_00432da0(pos, 0x38, goal, 0x38)
const DOOR_BOX := 0x70          # step 0x1f: `< 0x70` on both axes (0x4da6cb)
const WORK_STEP := 128          # step 0x30: typerec[+0x24], word 0x5a724c + 76*t = 128 for t 13..16
const LONE_WORKER_TURNS := 0x50  # a lone worker goes for wood after 80 work turns (0x4068dd)
const SLIP_ADVANCE_FIRST := 0x200  # slip point: 0x200 along the facing (boat)
const SLIP_ADVANCE_BALLOON := 0x500  # ...0x500 along facing - 0x200 (balloon)
const LAUNCH_LEG := 0xc00      # first leg when no berth is found: 6 cells (0x406cbc)
const DISPLAY_EVERY := 8       # FUN_004fc090 re-checks every 8 turns

var buildings = null
var vehicles = null
var construction = null
var people = null
var world = null

# (cell: Vector2i) -> Vector2i: the nearest cell a person can stand on - Main
# gives Idle.stand_cell_near. Unset: the cell itself.
var stand_cell: Callable = Callable()
# (owner: int) -> bool: `player[owner].kind == 1`. Unset: nobody is a computer.
var is_computer: Callable = Callable()

var yards := {}              # building id -> the yard record (plan-shaped)
var events: Array = []
var _next_id := 0x100000     # yard "plan" ids: well clear of Construction's


# =============================================================================
# PURE ARITHMETIC - tests call these, never restate them
# =============================================================================

# FUN_004fc090's stage: `stage = store < 1 ? 0 : clamp((4*store - 1) / (cost - 1),
# 0, 3)` (the `idiv` at 0x4fc1c9) - the building-construction quarter formula, so
# a 400-wood boat shows its hull in four steps at 100/200/300 wood.
static func display_stage(store: int, cost: int) -> int:
	if store < 1:
		return 0
	return clampi((4 * store - 1) / maxi(1, cost - 1), 0, 3)


# FUN_00409f90(B): the slip point in engine units. The door point moved 0x200
# along the yard's facing (boat house) or 0x500 along facing - 0x200 (balloon).
static func slip_point(door: Vector2i, angle: int, balloon: bool) -> Vector2i:
	if balloon:
		return Phys.move(door.x, door.y, (angle - 0x200) & 0x7ff, SLIP_ADVANCE_BALLOON)
	return Phys.move(door.x, door.y, angle & 0x7ff, SLIP_ADVANCE_FIRST)


# The launch point: a boat on the centre of the footprint's 0x10 cell, a balloon
# at the slip point (0x4069c7 and on).
static func launch_point(gx: int, gy: int, launch_off: Array, slip: Vector2i,
		balloon: bool) -> Vector2i:
	if balloon or launch_off.is_empty():
		return slip
	var o = launch_off[0]
	return Vector2i(((gx + int(o[0])) & (PopWorld.SIZE - 1)) * 512 + 256,
		((gy + int(o[1])) & (PopWorld.SIZE - 1)) * 512 + 256)


# The first half of FUN_00406600: from the lodgers' modes (P[+0xa9], 0 working,
# 1 on a wood run) and work counters (P[+0x70]) decide who is sent for wood, who
# is first idle, and whether the slipway display appears.
#   n > 1: if (n+1)/2 > busy the first idle lodger goes; the display appears when
#          anyone is idle, the store is non-empty and there is none yet.
#   n == 1: a lone idle worker goes after 0x50 work turns.
# Returns {n, idle, busy, first_idle, send, display}; send/first_idle are -1 for
# none.
static func plan_think(modes: Array, works: Array, store: int, has_display: bool) -> Dictionary:
	var n := modes.size()
	var idle := 0
	var busy := 0
	var first_idle := -1
	for i in range(n):
		if int(modes[i]) == 0:
			idle += 1
			if first_idle < 0:
				first_idle = i
		else:
			busy += 1
	var send := -1
	var display := false
	if n > 1:
		if (n + 1) / 2 > busy:
			send = first_idle
		if idle > 0 and store > 0 and not has_display:
			display = true
	elif n == 1 and int(modes[0]) == 0:
		first_idle = 0
		if int(works[0]) >= LONE_WORKER_TURNS:
			send = 0
	return {"n": n, "idle": idle, "busy": busy, "first_idle": first_idle,
		"send": send, "display": display}


# 0x406c51..0x406c88 (vehicles.md 11.1): FUN_00465580 returns the landward
# heading ((d + 4) & 7) << 8 (or the fallback when d < 0), and the launch adds
# 0x400 -> (d & 7) << 8, pointing AWAY from the land. A cell with no direction
# (solid or open water) gives 0x400 whatever the yard faced.
static func launch_heading(d: int) -> int:
	return ((d & 7) << 8) if d >= 0 else 0x400


# 0x406920: the yard launches only with the vehicle's whole price in the store.
static func ready_to_launch(store: int, cost: int, first_idle: int) -> bool:
	return first_idle >= 0 and store >= cost


# =============================================================================
# THE YARD RECORDS
# =============================================================================

func _is_yard(b: Dictionary) -> bool:
	return buildings.types.is_vehicle_yard(int(b["subtype"]))


func _operating(b: Dictionary) -> bool:
	return int(b["state"]) == buildings.STATE_NORMAL \
		and (int(b["flags"]) & (buildings.FLAG_UNDER_CONSTRUCTION | buildings.FLAG_DESTROYED)) == 0


func yard_of(bid: int):
	return yards.get(bid, null)


# FUN_0040b4f0's yard row (hut_upgrade_wood.md 2.1, oracle `wood_need`): a
# built yard counts only while `B[+0x84]` (the slipway display, §2.4) or
# `B[+0x9c] & 0x20` (a lodger at work) is up; then it asks for the vehicle's
# wood `R(t)+0x13` and holds `B[+0xa4]`. Returns the BuildingTypes.wood_need
# arguments [yard_a4, counted, vehicle wood].
func need_args(bid: int) -> Array:
	var y = yards.get(bid, null)
	var b = buildings.get_building(bid) if buildings != null else null
	if y == null or b == null:
		return [0, false, 0]
	return [int(y["wood"]), bool(y["display"]) or bool(b.get("yard_busy", false)),
		int(y["cap_wood"])]


# The yard's record, made if it is not there yet (a harness pre-loads the store
# before the first think).
func ensure(bid: int) -> Dictionary:
	var b = buildings.get_building(bid)
	if b == null:
		return {}
	return _record(bid, b)


func _door_cell(b: Dictionary) -> Vector2i:
	var c: Vector2i = buildings.door_cell(b)
	if c.x < 0:
		c = Vector2i(int(b["gx"]), int(b["gy"]))
	if stand_cell.is_valid():
		var s: Vector2i = stand_cell.call(c)
		if s.x >= 0:
			return s
	return c


func _record(bid: int, b: Dictionary) -> Dictionary:
	var y = yards.get(bid, null)
	if y != null:
		return y
	var st := int(b["subtype"])
	var sub: int = buildings.types.trains(st)
	_next_id += 1
	y = {
		# plan-shaped, so Construction's hauler runs on it unchanged
		"id": _next_id, "subtype": st, "owner": int(b["owner"]),
		"gx": int(b["gx"]), "gy": int(b["gy"]), "angle": int(b.get("angle", 0)),
		"cells": b["cells"], "building": bid, "wood": 0, "state": 2, "yard": true,
		"stage": -1, "finished": false, "age": 0,
		# ...and ours
		"bid": bid, "sub": sub, "cap_wood": int(vehicles.type_rec(sub)["wood"]),
		"deliver_cell": _door_cell(b), "display": false, "dstage": -1,
		"balloon": not buildings.types.is_boat_yard(st),
	}
	yards[bid] = y
	return y


# FUN_00407150 + FUN_004d80e0(P, 3): a follower walked in. He keeps his place on
# the map; his sub-state goes to the slip (10, 0x2f).
func admit(bid: int, u: Dictionary) -> void:
	var b = buildings.get_building(bid)
	if b == null:
		return
	_record(bid, b)
	u["yard"] = bid
	u["ymode"] = 0
	u["ystep"] = STEP_TO_SLIP
	u["yentry"] = true
	u["ywork"] = 0
	u["ytimer"] = 0


# Everything a lodger carries for the yard, forgotten (FUN_00407490's partner).
func release(u: Dictionary) -> void:
	for k in ["yard", "ymode", "ystep", "yentry", "ywork", "ytimer", "ywalk"]:
		u.erase(k)
	if construction != null:
		construction.yard_release(u)
	if String(u.get("fanim", "")) == "work":
		u["fanim"] = ""


func drop(bid: int) -> void:
	var y = yards.get(bid, null)
	if y == null:
		return
	if bool(y["display"]):
		events.append({"kind": "display_off", "building": bid, "yard": y})
	yards.erase(bid)


# =============================================================================
# THE PER-TURN THINK - FUN_00406600 and FUN_004da5b0
# =============================================================================
func turn() -> Array:
	events.clear()
	if buildings == null or vehicles == null:
		return events
	for bid in yards.keys():
		if not buildings.items.has(bid):
			drop(bid)
	for bid in buildings.items.keys():
		var b: Dictionary = buildings.items[bid]
		if not _is_yard(b) or not _operating(b):
			continue
		var y := _record(int(bid), b)
		y["age"] = int(y["age"]) + 1
		_think(y, b)
	return events


func _dead(q) -> bool:
	return q == null or bool(q.get("dead", false)) or int(q.get("health", 1)) <= 0


func _think(y: Dictionary, b: Dictionary) -> void:
	var bid := int(y["bid"])
	var list: Array = []
	for q in (b["lodgers"] as Array).duplicate():
		if q == null:
			continue
		if _dead(q):
			buildings.eject_person(bid, q)          # FUN_00407490(B, dead)
			release(q)
			continue
		if int(q.get("yard", 0)) != bid:
			continue                                # not one of ours yet
		list.append(q)
	b["yard_busy"] = not list.is_empty()                # B[+0x9c] & 0x20
	if list.is_empty():
		_display_check(y, b)
		return
	var modes: Array = []
	var works: Array = []
	for q in list:
		modes.append(int(q.get("ymode", 0)))
		works.append(int(q.get("ywork", 0)))
	var pt := plan_think(modes, works, int(y["wood"]), bool(y["display"]))
	if int(pt["send"]) >= 0:
		var s: Dictionary = list[int(pt["send"])]
		s["ystep"] = STEP_TO_DOOR
		s["yentry"] = true
	if bool(pt["display"]):
		y["display"] = true
		y["dstage"] = -1
		events.append({"kind": "display_on", "building": bid, "yard": y,
			"pos": _launch_pos(y, b), "stage": display_stage(int(y["wood"]), int(y["cap_wood"]))})
	_display_check(y, b)
	var first_idle := int(pt["first_idle"])
	if ready_to_launch(int(y["wood"]), int(y["cap_wood"]), first_idle):
		_launch(y, b, list[first_idle])
	# The lodgers' own work (FUN_004da5b0).
	for q in list:
		if int(q.get("yard", 0)) == bid:
			_lodger(q, y, b)


# The slip point (units) and the launch point.
func _slip(y: Dictionary, b: Dictionary) -> Vector2i:
	var door: Vector2i = buildings.door_units(b)
	if door.x < 0:
		door = Vector2i(int(b["gx"]) * 512 + 256, int(b["gy"]) * 512 + 256)
	return slip_point(door, int(b.get("angle", 0)), bool(y["balloon"]))


func _launch_pos(y: Dictionary, b: Dictionary) -> Vector2i:
	return launch_point(int(b["gx"]), int(b["gy"]),
		buildings.launch_offsets(String(b.get("model", "")), int(b.get("angle", 0))),
		_slip(y, b), bool(y["balloon"]))


# FUN_004fc090 (every 8 turns): the hull on the slipway follows the store.
func _display_check(y: Dictionary, b: Dictionary) -> void:
	if not bool(y["display"]) or (int(y["age"]) % DISPLAY_EVERY) != 0:
		return
	var st := display_stage(int(y["wood"]), int(y["cap_wood"]))
	if st != int(y["dstage"]):
		y["dstage"] = st
		events.append({"kind": "display_stage", "building": int(y["bid"]), "yard": y,
			"stage": st, "pos": _launch_pos(y, b)})


# =============================================================================
# THE LAUNCH - the tail of FUN_00406600
# =============================================================================
func _launch(y: Dictionary, b: Dictionary, P: Dictionary) -> bool:
	var bid := int(y["bid"])
	var model := String(b.get("model", ""))
	var angle := int(b.get("angle", 0))
	var balloon := bool(y["balloon"])
	if not balloon and buildings.launch_offsets(model, angle).is_empty():
		return false                 # 0x4069c7: no cell with bit 0x10, no launch
	var st := int(y["subtype"])
	var pos := _launch_pos(y, b)
	# FUN_0040b6d0(B, pos) at 0x406b4e: every launch re-clears the dock flag on
	# rings 0..4 round the building (vehicles.md 13.2), before the berth search.
	if world != null:
		world.dock_clear_disc(int(b["gx"]), int(b["gy"]))
	y["wood"] = 0                    # B[+0xa4] = 0
	# create with `snap` clear (V[+0x94] & 0x20): the yard puts it exactly there,
	# and it is FRESH (+0x92 & 0x80): its first departure heads along the facing.
	var V: Dictionary = vehicles.create(int(y["sub"]), int(b["owner"]), pos.x, pos.y, false)
	V["x"] = pos.x
	V["y"] = pos.y
	V["z"] = Phys.ground_at(world, pos.x, pos.y)
	V["speed"] = 0
	if balloon:
		V["z"] = int(V["z"]) + buildings.types.yard_launch_height(st)
	var a := launch_heading(world.orientation(cell_of_units(pos.x), cell_of_units(pos.y)))
	V["facing"] = a
	V["heading"] = a
	V["flags92"] = int(V["flags92"]) | vehicles.F_CLIMB | vehicles.F_DIP
	if bool(y["display"]):
		y["display"] = false
		events.append({"kind": "display_off", "building": bid, "yard": y})
	buildings.eject_person(bid, P)   # FUN_00407490(B, P)
	release(P)
	vehicles.board(P, V)             # FUN_004657d0: the builder is the DRIVER
	P["hop"] = 0                     # P[+0x7e] = 0
	vehicles.reseat(V)               # FUN_00465ea0
	# Where the driver is sent (command 3, flags 0x20).
	var cx := cell_of_units(pos.x)
	var cy := cell_of_units(pos.y)
	var out := Vector2i(-1, -1)
	if not balloon:
		var bt: Dictionary = vehicles.find_berth(int(V["id"]), cx, cy, P, pos, pos)
		if not bt.is_empty():
			out = bt["cell"]
		else:
			var tmp := Phys.move(pos.x, pos.y, angle & 0x7ff, LAUNCH_LEG)
			var rc: Vector2i = vehicles.find_rest_cell(V, cell_of_units(tmp.x), cell_of_units(tmp.y))
			if rc.x >= 0:
				out = rc
	else:
		var tmp2 := Phys.move(pos.x, pos.y, int(vehicles.rand()) & 0x7ff, LAUNCH_LEG)
		var bt2: Dictionary = vehicles.find_berth(int(V["id"]), cell_of_units(tmp2.x), cell_of_units(tmp2.y), P, tmp2, pos)
		if not bt2.is_empty():
			out = bt2["cell"]
	events.append({"kind": "launch", "building": bid, "vehicle": V, "driver": P,
		"out": out, "yard": y})
	# A computer player's yard empties after every launch (0x406e2b); the AI
	# re-staffs it. A human's keeps its crew.
	if is_computer.is_valid() and bool(is_computer.call(int(b["owner"]))):
		for q in (b["lodgers"] as Array).duplicate():
			if q == null:
				continue
			buildings.eject_person(bid, q)
			release(q)
			events.append({"kind": "ejected", "building": bid, "person": q})
	return true


static func cell_of_units(v: int) -> int:
	return (v >> 9) & (PopWorld.SIZE - 1)


# =============================================================================
# THE LODGER - FUN_004da5b0
# =============================================================================
func _rand() -> int:
	return int(people.rand()) if people != null else 0


# A mode-0 walk's first turn: the run-speed roll FUN_004d6660, the run pose
# (`+0x78 ? 5 : 1`, FUN_004d3ff0), a straight steer at the point (FUN_004e9dd0)
# - Construction's `_fw` - and pass bit 2 for his own yard.
func _free_walk(q: Dictionary, b: Dictionary, pt: Vector2i) -> void:
	if construction == null or people == null:
		return
	construction._people = people
	construction._world = world
	construction._fw(q, pt)
	q["pass_ctx"] = {"bits": PassThrough.BIT_JOB_IDLE, "owner": int(q.get("owner", -1)),
		"has_job": true, "job_building": int(b.get("id", -1)), "job_shell": -1,
		"target_building": -1}


# FUN_00432da0(pos, 0x38, goal, r): |goal - pos| < 0x38 + r on both axes, from
# the walk's goal `+0x4f`; the front-point test (0x4da6cb) is a plain `< 0x70`.
func _near(q: Dictionary, r: int) -> bool:
	if not q.has("px") or not q.has("ew_goal"):
		return false
	var g: Vector2i = q["ew_goal"]
	return PersonMover.fold_7a10(int(q["px"]), g.x, Phys.file_origin.x) < r \
		and PersonMover.fold_7a10(int(q["py"]), g.y, Phys.file_origin.y) < r


func _near_plain(q: Dictionary, r: int) -> bool:
	if not q.has("px") or not q.has("ew_goal"):
		return false
	var g: Vector2i = q["ew_goal"]
	return absi(Phys.fx(g.x) - Phys.fx(int(q["px"]))) < r \
		and absi(Phys.fy(g.y) - Phys.fy(int(q["py"]))) < r


func _at(q: Dictionary, c: Vector2i) -> bool:
	return int(q.get("gx", -1)) == c.x and int(q.get("gy", -1)) == c.y


func _walk(q: Dictionary, c: Vector2i) -> void:
	if _at(q, c) or (bool(q.get("ordered", false)) and q.get("ywalk", Vector2i(-1, -1)) == c):
		return
	q["ywalk"] = c
	events.append({"kind": "walk", "person": q, "cell": c})


func _lodger(q: Dictionary, y: Dictionary, b: Dictionary) -> void:
	var entry := bool(q.get("yentry", true))
	q["yentry"] = false
	if int(q.get("ymode", 0)) == 1:
		# The wood run: `P[+0xa9] == 1`, step 2, `FUN_00496750(P, 0)`; its entry
		# (0x4da94d) clears the pass bits `+0x10 & ~0x10007` (_free_release).
		if construction != null and construction.yard_haul(world, y, q):
			q["ymode"] = 0
			q["ystep"] = STEP_TO_SLIP
			q["yentry"] = true
			q["ywork"] = 0               # 0x4da614: +0x70 = 0 on the fresh entry
			q.erase("ywalk")
		return
	# Mode 0 walks on engine positions (FUN_004e9dd0, a straight steer) with
	# pass bit 2 (`+0x10 = (+0x10 & 0xfffefff8) | 2`, 0x4da62f): he may cross
	# his own yard's footprint, where the slip point lies. The mover runs
	# before the state handler (0x4d32d6).
	if construction != null and bool(q.get("wc_free", false)):
		construction._mover_turn(q)
	var even := (int(q.get("phase", 0)) & 1) == 0          # `test [+0x2e], 1`
	match int(q.get("ystep", STEP_TO_SLIP)):
		STEP_TO_SLIP:                # 0x4da715
			if entry:
				_free_walk(q, b, _slip(y, b))
			if even and _near(q, SLIP_BOX):
				q["ystep"] = STEP_PICK
				q["yentry"] = true
		STEP_PICK:                   # 0x4da7a0
			if entry:
				# rng & 0x7ff, and the point `typerec[+0x24]` (128 for types
				# 13..16) from the slip along it (FUN_004e6a70); he faces it.
				var h := _rand() & 0x7ff
				var sp := _slip(y, b)
				var pt := Phys.move(sp.x, sp.y, h, WORK_STEP)
				_free_walk(q, b, pt)
				q["facing"] = h                              # +0x5d
				if (int(q.get("flags", 0)) & PersonMover.F_ANGLE) != 0:
					q["panic_dir"] = h                       # +0x57
				q["drawn"] = ((h + 0x400) & 0x7ff) \
					if (int(q.get("flags", 0)) & PersonMover.F_DRAWN_FLIP) != 0 else h   # +0x26
			if even and _near(q, WORK_BOX):
				q["ystep"] = STEP_WORK
				q["yentry"] = true
		STEP_WORK:                   # 0x4da88a
			if entry:
				q["speed"] = 0
				q["ytimer"] = (_rand() & WORK_MASK) + WORK_BASE
				q["fanim"] = "work"
				events.append({"kind": "work", "person": q})
			q["ywork"] = int(q.get("ywork", 0)) + 1
			q["ytimer"] = int(q["ytimer"]) - 1
			if int(q["ytimer"]) <= 0:
				q["fanim"] = ""
				q["ystep"] = STEP_TO_SLIP
				q["yentry"] = true
		STEP_TO_DOOR:                # 0x4da675: to the FRONT point FUN_00404420
			if entry:
				var fp: Vector2i = buildings._units_point(b, "front_grid")
				_free_walk(q, b, fp)
			if even and _near_plain(q, DOOR_BOX):
				q["ymode"] = 1
				q["fanim"] = ""
				q["yentry"] = true
				q.erase("ywalk")
				# The run's entry (0x4da94d) clears the pass bits
				# `+0x10 & ~0x10007`; he stays on the mover - the run is job
				# 7's own machine on engine positions (_work_build_free).
				q.erase("pass_ctx")
