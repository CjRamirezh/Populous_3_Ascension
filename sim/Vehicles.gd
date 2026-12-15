extends RefCounted
#
# THE VEHICLES — thing type 4, subtypes 1/2 = boat, 3/4 = airship.
#
# Decoded from D3DPopTB.exe and written up in docs/engine/decodes/vehicles.md;
# this file is its section 10: the vehicle record and type table, create/init,
# the idle and moving states with a driver, the speed ramp, the boat step,
# parking, boarding and the disembark transition of the driver's waypoint code
# (`FUN_004eadc0`) — and, since 2026-10-15, the AIRSHIP (4.10: states 2 and 4,
# heights, the straight leg, the drop-off) and the unload the player's popup
# button runs (`can_unload`, `disembark_all`). The yard that makes vehicles is
# sim/Yards.gd; the player's commands 0x16 and the popup live in Main.gd.
#
# STEP 6 (2026-10-20, vehicles.md 5): the upkeep clock and damage
# (`FUN_00463cb0`, `FUN_00466f00`), the knock-back physics (`FUN_004ebec0`,
# held to the `vehicle_knock` oracle), the shockwave's hit on a vehicle
# (`hit_by_shockwave`, held to `shockwave_vehicle`), beaching (state 8), dying
# (states 5/6) and the break-up. State 7 (an empty vehicle drifting to a berth,
# 4.9, 12.1) and the upkeep's arm that sends it there landed 2026-10-21, held to
# the `vehicle_drift` / `vehicle_upkeep` / `vehicle_beach_enter` oracles. State 9
# (the crash) is kept but never entered (5.4).
#
# THE SHAPE. A vehicle has no route of its own. Slot 0 of its passenger array is
# the DRIVER, and every turn the vehicle steers at the driver's current
# waypoint at its own speed (110 units/turn, ~1.6x a brave) while the
# passengers are re-seated on it, visible, paddling. People board because the
# route planner lets a walker step from a beach onto a cell holding a
# boardable boat (sim/RoutePlanner.gd); they get out where the route's
# "afloat" flag drops back to 0 and the boat sits on a DOCKABLE shore cell
# (World.dock_flag).
#
# POSITIONS are engine units, 512 to a cell, wrapping at 65536 (CLAUDE.md
# rule 1 holds: this is grid arithmetic). HEADINGS are 0..0x7ff with
# 0 = +y, 0x200 = +x, 0x400 = -y, 0x600 = -x (EnginePhysics.move).
#
# A PERSON ABOARD is the same dictionary People owns, with `veh` (the
# vehicle's id) and `held` (the engine's `+0x9f`, non-zero for the whole
# voyage — Combat, Idle and the drown test already refuse a held person) set,
# and its engine position `px/py` rewritten to its seat every turn.
#
# A ROUTE is `path` (cells), `path_flags` (0 on foot, 1 afloat — the planner's
# per-waypoint flag), `path_i` (the waypoint being walked to, the engine's
# `P[+0x67]`) and `route_id` (the engine's `P[+0x63]`, a route-record index:
# two people sharing one are on one route).

const PopWorld = preload("res://sim/World.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const Person = preload("res://sim/Person.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Spy = preload("res://sim/Spy.gd")
const Idle = preload("res://sim/Idle.gd")
const Fog = preload("res://sim/Fog.gd")
const RouteProbe = preload("res://sim/RouteProbe.gd")

const SUB_BOAT_1 := 1
const SUB_BOAT_2 := 2
const SUB_BALLOON_1 := 3
const SUB_BALLOON_2 := 4

# --- states (V[+0x2c]; vehicles.md 1.4) ---
const STATE_IDLE_BOAT := 1
const STATE_IDLE_AIRSHIP := 2
const STATE_MOVING_BOAT := 3
const STATE_MOVING_AIRSHIP := 4
const STATE_DYING_BOAT := 5
const STATE_DYING_AIRSHIP := 6
const STATE_DRIFT := 7
const STATE_BEACHED := 8
const STATE_CRASH := 9

# --- V[+0x92] flag bits (vehicles.md 1.2) ---
const F_DOCKING := 0x1          # in the docking approach
const F_RESEAT := 0x2           # re-seat the passengers
const F_FRESH := 0x80           # first departure uses +0x26 as is
const F_IN_BERTH := 0x100       # in the berth cell
const F_STOWED := 0x200         # the AI's "stowed at home" mark
const F_RECHECK := 0x4000       # re-check "parked well?"
const F_DIP := 0x8000
const F_GLUED := 0x40000        # a low knock "stays on the ground" (5.6)
const F_UNLOAD_OK := 0x100000   # the `can_unload` cache (FUN_00466f30)
const F_DYING := 0x10000        # enter of states 5, 6, 8
const F_CRASH := 0x20000        # enter of state 9 (never entered)
const F_BEACHED_END := 0x400000 # health ran out while beached
# --- V[+0x0c] bits ---
const F0C_PUSHED := 0x2000      # the shockwave's pre-step bit
const F0C_THROWN := 0x80000
const F0C_MOVED := 4            # the knock physics' "re-route" bit
const F0C_HELD := 0x4000        # knock-back refuses a held thing
const F0C_NO_BEACH := 0x100000  # `+0x0c & 0x100000`: refuses EVERY state change of the upkeep
                                # (death included) and state 7's idle entry. Never
                                # set on a vehicle (12.8); the oracle fixtures drive it.
const F0C_DRIFT_FRESH := 0x40000000  # state 7's private "sub-state just started" bit

# =============================================================================
# THE VEHICLE TYPE TABLE — 0x5a7938 + 23*t (vehicles.md 1.1)
# =============================================================================
#
# The values are the exe's COMPILED ones; `apply_constants` patches them the way
# constant.dat does through the binding table at 0x5aa5f0 (rows 206, 207,
# 337-340). The patch is ASYMMETRIC and that is the point of the table:
# VEHICLE_LIFE_BOAT reaches t1 AND t2 and VEHICLE_LIFE_BALLOON t3 AND t4, but
# WOOD_VEHICLE_BOAT1 patches t1 only and WOOD_VEHICLE_AIRSHIP_1 t3 only, so
# t2 stays 600 and t4 stays 1000.
#
#   life   +0x00 u32   max health / idle life (copied to V[+0x98])
#   model  +0x04 u16   OBJS index, 143/144 = obj181/obj182
#   cap    +0x08 s8    passenger capacity
#   seat_row +0x09     row of the seat table 0x5a89e0
#   idle, moving       +0x0a, +0x0b  the vehicle's two states
#   cruise +0x0d, hover +0x0f   airship heights (0 for boats)
#   reach  +0x11       airship boarding reach
#   wood   +0x13 u16   wood to build one
#   air    +0x15 bit 0
#   mc                 the movement class the create sets (+0x30)
const TYPE_TABLE := [
	{"life": 0, "model": 0, "cap": 0, "seat_row": 0, "idle": 0, "moving": 0,
		"cruise": 0, "hover": 0, "reach": 0, "wood": 0, "air": false, "mc": 0},
	{"life": 8000, "model": 143, "cap": 5, "seat_row": 1, "idle": 1, "moving": 3,
		"cruise": 0, "hover": 0, "reach": 512, "wood": 600, "air": false, "mc": 12},
	{"life": 8000, "model": 143, "cap": 5, "seat_row": 1, "idle": 1, "moving": 3,
		"cruise": 0, "hover": 0, "reach": 512, "wood": 600, "air": false, "mc": 12},
	{"life": 8000, "model": 144, "cap": 2, "seat_row": 2, "idle": 2, "moving": 4,
		"cruise": 560, "hover": 200, "reach": 1024, "wood": 1000, "air": true, "mc": 13},
	{"life": 8000, "model": 144, "cap": 2, "seat_row": 2, "idle": 2, "moving": 4,
		"cruise": 560, "hover": 200, "reach": 1024, "wood": 1000, "air": true, "mc": 13},
]

# MC[c] = 0x5a7b90 + 26*c, the movement-class record (vehicles.md 1.1).
# No binding row targets 12 or 13, so the compiled values stand.
const MOVE_CLASS := {
	12: {"turn": 45, "top": 110, "lo": 12, "vclamp": 512, "kb_h": 192,
		"kb_v": 512, "gravity": 40, "fric_land": 100, "fric_water": 18},
	13: {"turn": 170, "top": 110, "lo": 12, "vclamp": 22, "kb_h": 120,
		"kb_v": 80, "gravity": 16, "fric_land": 0, "fric_water": 0},
}

# The boat's seats, `0x5a89e0 + 6*(i + 12*seat_row)` = {side, fore, up}
# (vehicles.md 3.5). Row 1 holds a sixth entry capacity 5 never reaches.
const SEATS := {
	1: [Vector3i(-40, -128, 48), Vector3i(-40, -64, 48), Vector3i(-40, -16, 48),
		Vector3i(-40, 64, 48), Vector3i(-40, 128, 48), Vector3i(-40, 0, 48)],
	2: [Vector3i(0, -64, 60), Vector3i(0, 64, 60)],
}

# --- constants with addresses ---
const SPEED_START := 10          # `cmp V.speed, 10` — the first turn's speed
const SPEED_UP_NUM := 56         # `*56/32` while below the top (0x466b1d)
const SPEED_DOWN_NUM := 22       # `*22/32` above it, and the stop ramp (0x466b49)
const SPEED_STOP_BELOW := 6      # `< 6` -> 1
const SPEED_BRAKE_NUM := 24      # `*24/32`: the avoid brake and the bump slowdown
const BOARD_WAIT := 7            # V[+0x9a] after a boarding (0x465918)
const BOARD_RECHECK := 20        # ...and while boarders are still approaching
const BOARDERS_RING := 6         # FUN_00465c50's ring scan (0..6)
const BERTH_RINGS := 16          # FUN_00464ae0 / FUN_00464ce0
const BERTH_NUDGE := 162         # 0xa2 toward the land
const DOCK_APPROACH := 0x110     # the approach point, past the berth point
const DOCK_WINDOW := 0x281       # |V - target| window that arms docking mode
const DOCK_HEADING_STEP := 79    # 0x4f
const DOCK_FACING_STEP := 56     # 0x38
const HEADING_FLOOR := 17        # 0x11, boat heading turn floor
const FACING_FLOOR := 11         # 0xb, boat facing turn floor
const AVOID_TURN := 0x44         # per-turn swerve (0x4e82d3)
const AVOID_PROBE := 0x80        # probe step, 16 probes (0x4e8212)
const AVOID_PROBES := 16
const BUMP_TIMER_NEAR := 38      # V[+0x9f] when the bump is within 0x1000 of +0x57
const BUMP_TIMER_FAR := 12
const BOAT_GAP2 := 0x24001       # FUN_00517b10's dist^2 limit (384 units)
const RADIUS_WATER := 0xe0       # FUN_004eadc0: water wp before water
const RADIUS_CONTACT := 0x240    # ...land wp, vehicle wp, approach
const LANDING_REACH := 0x180     # shore landing point: centre + 0x180 per axis
const LANDING_OPEN_BOAT := 0x200 # open water: 0x200 ahead of a boat
const LANDING_FALLBACK := 0x300  # 7 tries at +0x100 headings
const ADOPT_DEST_WINDOW := 0x1b8 # the route-adoption window (vehicles.md 3.1)
const SLIDE_SPEED := 12          # FUN_00466fc0(V, 12)
const IDLE_TURN_STEP := 11       # FUN_00466d90
const IDLE_TURN_MASK := 0x1f
const REACH_FINISH := 0x161      # a MOVE aboard finishes within this of the target
const FOOT_RECHECK_MASK := 0xf   # FUN_004ebab0 every 16 turns
# --- airships (vehicles.md 4.10) ---
const F_CLIMB := 0x4             # `+0x92 & 4`: launched from a yard / climbing
const AIR_CLIMB := 22            # MC[13] +0x0a: up per turn
const AIR_DESCEND := 16          # MC[13] +0x12: down per turn
const AIR_TURN := 170            # MC[13] +0x00: turn per turn
const AIR_LOOKAHEAD := 3         # FUN_004e8f00: k = 1..3 points ahead
const AIR_LOOK_STEP := 2         # ...at `pos + k * 2 * speed`
const AIR_AVOID_TURNS := 9       # V[+0x9f] = 9 (FUN_004e89a0)
const AIR_DROP_WINDOW := 0x410   # FUN_004eb9a0's window on both axes
const AIR_SLOW_TURN := 0x38      # off the bearing by this: top / 4 (0x466af2)
const AIR_AVOID_OFF := 0x100     # "away from it +- 0x100"
# (FUN_00517e50 has no distance constant: it walks the next point's CELL list -
# see `_airship_on`.)
# --- damage, knock-back and death (vehicles.md 5; all compiled, none bound) ---
const BLAST_DAMAGE := 50         # BLAST_DAMAGE_PERSON [0x5aa510], per shockwave VISIT
const FIREBALL_DAMAGE := 100     # 0x51458a — a literal in the decode (not SW_BLAST_DAMAGE read)
# The shockwave's lateral 0x8c, up 0x62 and falloff 0x500 are fields of the
# shockwave record (sim/Shockwave.gd fills them as FUN_0050b6f0 / 0x511c03 do);
# hit_by_shockwave reads them from there, so no copy lives here.
const KNOCK_GLUE_VZ := 0x50      # fresh vz below this: glued to the ground
const KNOCK_SPIN_MUL := 0x155    # 341 * max(|vx|,|vy|) / clamp
const KNOCK_SPIN_RNG := 0xaa     # + rng % 0xaa
const KNOCK_SPIN_DECAY := 28     # spin * 28 / 32 a turn
const KNOCK_LAND_SPIN := 16      # spin * 16 / 32 on solid land
const KNOCK_AIR_FRICTION := 2    # a boat above the ground
const AIRSHIP_FRICTION := 8
const BOUNCE_VZ := 0x28          # |vz| from here an airship bounces
const BOUNCE_NUM := 16           # vz = -vz * 16 / 32
const PITCH_MAX := 0x1c
const PITCH_SPIN := 0x28
const DRIFT_TURNS_FOUND := 128   # 0x80: state 7's time to reach a found berth
const DRIFT_TURNS_NONE := 64     # ...and to wander when none was found
const DRIFT_RANGE := 0x1000      # the random point: 8 cells along rng & 0x7ff
const DRIFT_SPEED := 8           # constant, set once on entering sub-state 1
const DRIFT_PARK_WINDOW := 0x50  # "arrived": < this per axis, plain s16
const BEACH_HEALTH := 160        # 160 + (rng & 127)
const BEACH_HEALTH_MASK := 127
const BEACH_ROLL_STEP := 8
const SINK_STEP := 8             # z per turn of a sinking boat
const SINK_PITCH_MAX := 0x18e
const SINK_GONE_Z := -192
const RISE_STEP := 80            # a dying airship climbs this per turn
const RISE_POP_Z := 1024
const SND_BOAT_BREAK := 77
const SND_BALLOON_BREAK := 76

# --- instance state ---
var types: Array = []
var world = null
var people = null
var items: Dictionary = {}           # id -> record (Dictionaries are the VALUES)
var turn_count := 0
var no_damage := false               # byte [0x895da7] & 4: the no-damage cheat
var shockwave = null                 # sim/Shockwave.gd: a break-up raises one
var events: Array = []
var _next_id := 1
var _lcg := 0x1234abcd

# `(person, row) -> int`: the length in turns of the person's animation `row`
# of the (action, subtype) table (S_ANIM_*_JUMP is row 7). Main wires it to
# Combat; unset, a boarding hop is 1 turn.
var anim_len: Callable = Callable()
# `(person)`: re-plan a person's route from where he stands (aboard: from the
# vehicle's cell). Main wires it to its planner; unset, the person is only flagged.
var replan: Callable = Callable()


func _init(constants = null) -> void:
	for t in TYPE_TABLE:
		types.append((t as Dictionary).duplicate())
	apply_constants(constants)


# The binding-table patch (vehicles.md 1.1). `constants` is a GameConstants;
# with none the RUNTIME values constant.dat is known to set are used, because a
# game that never read the file would otherwise run on 8000-health boats.
func apply_constants(constants) -> void:
	var life_boat := 5000
	var life_balloon := 5000
	var wood_boat1 := 400
	var wood_air1 := 300
	if constants != null:
		life_boat = constants.geti("VEHICLE_LIFE_BOAT", life_boat)
		life_balloon = constants.geti("VEHICLE_LIFE_BALLOON", life_balloon)
		wood_boat1 = constants.geti("WOOD_VEHICLE_BOAT1", wood_boat1)
		wood_air1 = constants.geti("WOOD_VEHICLE_AIRSHIP_1", wood_air1)
	types[1]["life"] = life_boat
	types[2]["life"] = life_boat
	types[3]["life"] = life_balloon
	types[4]["life"] = life_balloon
	types[1]["wood"] = wood_boat1     # t1 ONLY
	types[3]["wood"] = wood_air1      # t3 ONLY


func type_rec(sub: int) -> Dictionary:
	if sub < 1 or sub >= types.size():
		return types[0]
	return types[sub]


static func move_class(mc: int) -> Dictionary:
	return MOVE_CLASS.get(mc, MOVE_CLASS[12])


# The shared LCG (`rng()` at [0x89d178]) — People's when there is one.
func rand() -> int:
	if people != null:
		return int(people.rand())
	var v: int = (_lcg * 0x24a1 + 0x24df) & 0xffffffff
	_lcg = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return _lcg


# =============================================================================
# PURE ARITHMETIC — every one of these is called by the tests, never restated
# =============================================================================

# A signed 11-bit angle difference, b - a, in -1024..1023 (the engine's
# `abs > 0x400 -> -/+ 0x800` fold; ties at exactly 0x400 stay positive).
static func angle_diff(a: int, b: int) -> int:
	var d := (b - a) & 0x7ff
	return d - 0x800 if d > 0x400 else d


# One turn of a vehicle's heading toward `goal`: min(err, rate) in the right
# direction, wrapped. `err` is the unsigned angular error.
static func turn_angle(cur: int, goal: int, rate: int) -> int:
	var d := angle_diff(cur, goal)
	var err := absi(d)
	var step := mini(err, rate)
	if d < 0:
		step = -step
	return (cur + step) & 0x7ff


# The BOAT's heading rate (`0x4e8542`, `0x4e854e`): 79 while docking, otherwise
# max(17, err*7/32). Signed division on a non-negative error is a floor.
static func heading_rate(err: int, docking: bool) -> int:
	if docking:
		return DOCK_HEADING_STEP
	return maxi(HEADING_FLOOR, (err * 7) / 32)


# ...and its facing rate (`0x4e85f0`, `0x4e85fc`): 56 docking, else
# max(11, err*10/32).
static func facing_rate(err: int, docking: bool) -> int:
	if docking:
		return DOCK_FACING_STEP
	return maxi(FACING_FLOOR, (err * 10) / 32)


# FUN_00466a20's speed rule (vehicles.md 4.2). Every `/32` is `cdq; and edx,
# 0x1f; add; sar 5`, a signed truncating divide — `trunc32` below.
#   avoiding: V[+0x9f] != 0 -> *24/32, never under lo/2
#   driver_speed == 0 -> *22/32 while above 1, and under 6 it becomes 1
#   else ramp to `top`: from under 10 jump to 10, then *56/32 up (capped at
#   top) or *22/32 down (floored at top). An airship more than 0x38 off its
#   bearing has top/4.
static func speed_next(speed: int, driver_speed: int, top: int, lo: int,
		avoiding: bool, slow_turn := false) -> int:
	if avoiding:
		speed = trunc32(speed * SPEED_BRAKE_NUM)
		if speed < lo / 2:
			speed = lo / 2
		return speed
	if driver_speed == 0:
		if speed > 1:
			speed = trunc32(speed * SPEED_DOWN_NUM)
			if speed < SPEED_STOP_BELOW:
				speed = 1
		return speed
	if slow_turn:
		top = top / 4
	if speed != top:
		if speed < SPEED_START:
			speed = SPEED_START
		elif speed < top:
			speed = mini(trunc32(speed * SPEED_UP_NUM), top)
		else:
			speed = maxi(trunc32(speed * SPEED_DOWN_NUM), top)
	return speed


# `x / 32` as the engine writes it: truncating toward zero.
static func trunc32(v: int) -> int:
	return v / 32 if v >= 0 else -((-v) / 32)


static func dist(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := absi(Phys.s16(bx - ax))
	var dy := absi(Phys.s16(by - ay))
	return PopWorld.isqrt(dx * dx + dy * dy)


# One seat's offsets (vehicles.md 3.5). Slot beyond the layout -> zero.
static func seat_offset(seat_row: int, slot: int) -> Vector3i:
	var row: Array = SEATS.get(seat_row, [])
	if slot < 0 or slot >= row.size():
		return Vector3i.ZERO
	return row[slot]


# A seat's engine position: V.pos + fore along the facing + side along
# facing + 0x200, z = V.z + up.
static func seat_pos(vx: int, vy: int, vz: int, facing: int, seat_row: int,
		slot: int) -> Vector3i:
	var s := seat_offset(seat_row, slot)
	var a := Phys.move(vx, vy, facing, s.y)
	a = Phys.move(a.x, a.y, (facing + 0x200) & 0x7ff, s.x)
	return Vector3i(a.x, a.y, vz + s.z)


static func cell_centre(c: int) -> int:
	return ((c & (PopWorld.SIZE - 1)) << 9) + 0x100


static func cell_of(v: int) -> int:
	return (v >> 9) & (PopWorld.SIZE - 1)


# --- the landing point (vehicles.md 4.5, FUN_00466190) ----------------------
#
# Where people get off. On a shore cell: the cell centre plus 0x180 on each
# axis the land heading points along (the table at 0x4663a0, which is
# World.DIR_STEP). Open water: 0x200 ahead of a boat (0x400 an airship). If that
# point is not standable, up to seven tries at heading += 0x100, each 0x300
# (boat) from the vehicle. Returns {"pt": Vector2i, "ok": bool}; not ok -> pt is
# the vehicle's own position.
func landing_point(V: Dictionary) -> Dictionary:
	var cx := cell_of(int(V["x"]))
	var cy := cell_of(int(V["y"]))
	return landing_pick(int(V["x"]), int(V["y"]), int(V["facing"]),
		bool(type_rec(int(V["sub"]))["air"]), world.terrain_class(cx, cy),
		func(x: int, y: int, mode: int) -> int: return standable(x, y, mode))


# FUN_00466190 itself, pure: the vehicle's point and facing (`+0x26`, read
# `movsx`), whether it is an airship (VTYPE `+0x15 & 1`), the class nibble of
# its cell, and FUN_00518200 as `stand(x, y, mode)`. Held to the exe by oracle
# `landing_point` (test_oracle_landing_point). The branch is the class's COAST
# bits (`& 0x3c`, 0x466212); the coast arm starts from the cell centre
# (`& 0xfe00 | 0x100`) and its fallback heading is the landward one
# (`((dir + 4) & 7) << 8`, 0x4662c3), the open-water arm's is the facing.
static func landing_pick(vx: int, vy: int, facing: int, air: bool, cls: int,
		stand: Callable) -> Dictionary:
	var out: Vector2i
	var heading := facing
	if (int(PopWorld.CLASS_FLAGS[cls & 15]) & PopWorld.CLASS_COAST) == 0:
		out = Phys.move(vx, vy, facing, 0x400 if air else LANDING_OPEN_BOAT)
	else:
		var o: int = int(PopWorld.CLASS_DIR[cls & 15])
		heading = PopWorld.landward_heading(o)
		var st: Vector2i = PopWorld.DIR_STEP[o]
		out = Vector2i(((vx & 0xfe00) + 0x100 + st.x * LANDING_REACH) & 0xffff,
			((vy & 0xfe00) + 0x100 + st.y * LANDING_REACH) & 0xffff)
	if int(stand.call(out.x, out.y, 1)) != 0:
		var found := false
		for i in range(7):
			heading = (heading + 0x100) & 0x7ff
			out = Phys.move(vx, vy, heading, 0x400 if air else LANDING_FALLBACK)
			if int(stand.call(out.x, out.y, 1)) == 0:
				found = true
				break
		if not found:
			return {"pt": Vector2i(vx & 0xffff, vy & 0xffff), "ok": false}
	return {"pt": out, "ok": true}


# FUN_00518200(&pt, mode): 0 when the point can be stood on, else why not —
# 1 a building on the cell, 2 the cell flag 4 (the level's NO_ENTRY layer,
# written only by the loader's `or [cell], 4` at 0x484dbe), 4 not land
# (mode 0: solid land only; mode 1: land or shore, at the point), 3 outside the
# passability mask. The mask is the loose 384 relief spread over the cell's
# corners: `[0x96aa74]` is mask A outside a search (the planner sets B only in
# mode 0 and has ONE exit, 0x420db9, which restores A; vehicles.md 14.3) - the
# routine tests the cell's four half-cell bits in it; RoutePlanner's slope mask
# answers the same question at the same loose limit.
func standable(x: int, y: int, mode: int) -> int:
	var cx := cell_of(x)
	var cy := cell_of(y)
	if world.building_at.is_valid() and bool(world.building_at.call(cx, cy)):
		return 1
	# Cell flag 0x4 is the level's NO_ENTRY fence (0x484da9) -> code 2.
	if world.no_entry_at(cx, cy):
		return 2
	var cf: int = world.terrain_class_flags(cx, cy)
	if mode == 0:
		if (cf & PopWorld.CLASS_SOLID) == 0:
			return 4
	else:
		if (cf & PopWorld.CLASS_SOLID) == 0 and not world.land_at(x, y):
			return 4
	var a0: int = world.get_alt(cx, cy)
	var lo := a0
	var hi := a0
	for d in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
		var a: int = world.get_alt(cx + d.x, cy + d.y)
		lo = mini(lo, a)
		hi = maxi(hi, a)
	if hi - lo > 384:
		return 3
	return 0


# =============================================================================
# QUERIES the planner, the walker and the harness ask
# =============================================================================

func boat_count() -> int:
	var n := 0
	for id in items:
		var V: Dictionary = items[id]
		if not bool(V.get("dead", false)) and not bool(type_rec(int(V["sub"]))["air"]):
			n += 1
	return n


func get_vehicle(id: int):
	return items.get(id, null)


# FUN_004665c0(cell): the first boat on a cell, no tests.
func any_boat_at(cell: Vector2i) -> int:
	for id in items:
		var V: Dictionary = items[id]
		if bool(V.get("dead", false)) or bool(type_rec(int(V["sub"]))["air"]):
			continue
		if cell_of(int(V["x"])) == cell.x and cell_of(int(V["y"])) == cell.y:
			return int(id)
	return 0


func _other_vehicle_at(cell: Vector2i, except_id: int) -> bool:
	for id in items:
		if int(id) == except_id:
			continue
		var V: Dictionary = items[id]
		if bool(V.get("dead", false)):
			continue
		if cell_of(int(V["x"])) == cell.x and cell_of(int(V["y"])) == cell.y:
			return true
	return false


# FUN_00465650: parked and available (combat.md 16.5, re-read whole
# 2026-11-09; oracle veh_available). `!(V[+0x94] & 1)` is `+0x92 & 0x10000`,
# DYING (vehicles.md 12.8): set by the enter of 5/6/8/9, cleared by every state
# enter, so a beached boat refloated to idle is available again.
func available(V: Dictionary) -> bool:
	var cx := cell_of(int(V["x"]))
	var cy := cell_of(int(V["y"]))
	var rec := type_rec(int(V["sub"]))
	# The cell dword, built from what ours models: 0x4 NO_ENTRY (the level's
	# fence, World.no_entry_at) and 0x200 a building's footprint. 0x100000 (the
	# building-bucket adjust, vehicles.md 12.12) has no writer here. 0x2
	# OBSTACLE is LIVE (FUN_0044fad0, vehicles.md 13.1) but FUN_00465650's masks
	# (0x100004 / 0x100204) do not read it; `reboard_ok` (FUN_00465750, `& 0x206`)
	# is the one that does.
	var cell := 0
	if world.no_entry_at(cx, cy):
		cell |= 0x4
	if world.building_at.is_valid() and bool(world.building_at.call(cx, cy)):
		cell |= 0x200
	return parked_test((int(V["flags92"]) & F_DYING) != 0, bool(rec["air"]),
		world.terrain_class_flags(cx, cy), cell, int(V["speed"]),
		int(move_class(int(rec["mc"]))["top"]))


# The routine on its inputs (0x465650..0x465741): dying refuses; an airship
# (VTYPE[sub][+0x0d] & 1) needs class flags & 0x3d (land or a shore) and a cell
# clear of 0x100204, a boat & 0x3c (a shore) and 0x100004; then parked iff the
# movement class's top speed (MC[+0x30].word[+4]) is GREATER than +0x5f, a
# signed compare, so a vehicle going backwards is parked.
static func parked_test(dying: bool, air: bool, cls_flags: int, cell: int,
		speed: int, top: int) -> bool:
	if dying:
		return false
	if air:
		if (cls_flags & 0x3d) == 0 or (cell & 0x100204) != 0:
			return false
	elif (cls_flags & 0x3c) == 0 or (cell & 0x100004) != 0:
		return false
	return top > speed


# Cell bit 0x2 (OBSTACLE, vehicles.md 13.1). A world double without the query has none.
func _obstacle(cx: int, cy: int) -> bool:
	return world != null and world.has_method("obstacle_flag") and bool(world.obstacle_flag(cx, cy))


# FUN_00465750(V): the airship re-board gate (FUN_0043d2f0): parked, and the
# cell clear of `& 0x206` (NO_ENTRY, a building, an OBSTACLE).
func reboard_ok(V: Dictionary) -> bool:
	if not available(V):
		return false
	var cx := cell_of(int(V["x"]))
	var cy := cell_of(int(V["y"]))
	return not _obstacle(cx, cy) and not world.no_entry_at(cx, cy) \
		and not _over_building(int(V["x"]), int(V["y"]))


# FUN_004666f0(V, P): may P get in.
func may_board(V: Dictionary, P: Dictionary) -> bool:
	if bool(V.get("dead", false)):
		return false
	var rec := type_rec(int(V["sub"]))
	if int(V["count"]) >= int(rec["cap"]) or not available(V):
		return false
	if int(V["count"]) == 0:
		return true
	var d = V["slots"][0]
	return d != null and int(d["owner"]) == int(P["owner"])


# FUN_004663c0(P, cell): the planner's "boat here?" — the first boat on the
# cell, if P may board it. Returns its id, 0 for none.
# `player[P.owner].kind != 1 || FUN_004f2490(V) == 0` (0x4663c0): a computer
# player will not take a boat its AI task has claimed (V[+0xa2], here `ai_claim`
# -- set by sim/AIVehicleTasks.gd). `is_computer` is wired by Main.
var is_computer: Callable = Callable()


func boat_for(P, cell: Vector2i) -> int:
	if boat_count() == 0:
		return 0
	var id := any_boat_at(cell)
	if id == 0:
		return 0
	if P is Dictionary and not may_board(items[id], P):
		return 0
	if P is Dictionary and is_computer.is_valid() and bool(is_computer.call(int(P["owner"]))) \
			and int(items[id].get("ai_claim", 0)) != 0:
		return 0
	return id


# FUN_004664c0(P, cell): the airship twin of FUN_004663c0, byte for byte but
# for the airship count [0x89bc82] and the type bit (`test word [0x5a794d +
# 23*sub], 1` takes the jne arm): the first AIRSHIP on the cell, if P may board
# it and, for a computer player, its AI has not claimed it. The walker's
# last-waypoint boarding (EngineWalk.route_step AL 3) asks it. Returns its id,
# 0 for none.
func airship_for(P, cell: Vector2i) -> int:
	var id := 0
	for k in items:
		var V: Dictionary = items[k]
		if bool(V.get("dead", false)) or not bool(type_rec(int(V["sub"]))["air"]):
			continue
		if cell_of(int(V["x"])) == cell.x and cell_of(int(V["y"])) == cell.y:
			id = int(k)
			break
	if id == 0:
		return 0
	if P is Dictionary and not may_board(items[id], P):
		return 0
	if P is Dictionary and is_computer.is_valid() and bool(is_computer.call(int(P["owner"]))) \
			and int(items[id].get("ai_claim", 0)) != 0:
		return 0
	return id


# FUN_00466920(P, &pos, rmin, rmax): the nearest boardable AIRSHIP to `pos`
# (a position word) with squared torus distance in [rmin^2, rmax^2), ties to
# the earlier in the census's airship list (creation order, oldest first —
# our ids ascend with creation). Boardable = not dying, a free seat, parked
# (FUN_00465650), empty or driven by P's tribe (`may_board`), and for a
# computer player not claimed by its AI (FUN_004f2490). Only the airship list
# [0x890364] is searched: boats are reached by the planner's own transitions
# (docs/engine/pathfinding.md "The route probe"; oracle vehicle_near).
# Returns the airship's half-cell point, or null.
func nearest_airship(P: Dictionary, pos: Vector2i, rmin: int, rmax: int):
	var ids: Array = items.keys()
	ids.sort()
	var list: Array = []
	for id in ids:
		var V: Dictionary = items[id]
		if not bool(V.get("dead", false)) and bool(type_rec(int(V["sub"]))["air"]):
			list.append(V)
	if list.is_empty():
		return null
	var computer: bool = is_computer.is_valid() and bool(is_computer.call(int(P["owner"])))
	var i := RouteProbe.nearest_vehicle(pos, rmin, rmax, list,
		func(V: Dictionary) -> Vector2i:
			return Vector2i(int(V["x"]) & 0xffff, int(V["y"]) & 0xffff),
		func(V: Dictionary) -> bool:
			return may_board(V, P) and not (computer and int(V.get("ai_claim", 0)) != 0))
	if i < 0:
		return null
	var W: Dictionary = list[i]
	return Vector2i((int(W["x"]) >> 8) & 0xff, (int(W["y"]) >> 8) & 0xff)


# FUN_004650d0(V, &pos): a boat may REST here — no building, no other vehicle,
# and the class is open sea or a dockable shore cell that is not the
# three-corners-land class.
# Cell flag 0x4 (the level's NO_ENTRY fence, `& 0x204`) refuses it too.
func can_rest(V: Dictionary, cx: int, cy: int) -> bool:
	if world.building_at.is_valid() and bool(world.building_at.call(cx, cy)):
		return false
	if world.no_entry_at(cx, cy):
		return false
	if _other_vehicle_at(Vector2i(cx, cy), int(V["id"])):
		return false
	var cf: int = world.terrain_class_flags(cx, cy)
	if bool(type_rec(int(V["sub"]))["air"]):
		# FUN_004651b0 (vehicles.md 4.10): rings 0..16 for a cell without
		# 0x204, 0x2 or another vehicle, "that is land/shore unless V carries
		# people" — an empty airship parks over ground, a loaded one anywhere.
		# Cell bit 0x2 (OBSTACLE) is LIVE (vehicles.md 13.1): refused, loaded or not.
		if _obstacle(cx, cy):
			return false
		return int(V["count"]) > 0 or (cf & 0x3d) != 0
	if (cf & PopWorld.CLASS_WATER) != 0:
		return true
	return world.dock_flag(cx, cy) and (cf & 0x10) == 0


# Flag 0x4 readers (level-dat.md "NO_ENTRY"): 0x465750 is `reboard_ok` above
# and the AI's 0x4f3b20 arm is AIVehicleTasks (both call World.no_entry_at), so
# the TODO that stood here ("no counterpart yet") is done.
#
# FUN_00464f90(V, pos): the stricter BERTH test the planner and docking use —
# no building, the dock flag, a shore class that is not 0x10, no OTHER vehicle.
# Cell flag 0x4 (the level's NO_ENTRY fence, `& 0x204`) refuses it too.
func may_berth(vid: int, cell: Vector2i) -> bool:
	if world.building_at.is_valid() and bool(world.building_at.call(cell.x, cell.y)):
		return false
	if world.no_entry_at(cell.x, cell.y):
		return false
	if items.has(vid) and bool(type_rec(int(items[vid]["sub"]))["air"]):
		# FUN_00464f90, the airship arm: no 0x204, cell bit 0x2 clear, no other
		# vehicle — no shore requirement; cell bit 0x2 (OBSTACLE, live: 13.1)
		# refuses it, so an airship never berths on a tree or a stone head.
		if _obstacle(cell.x, cell.y):
			return false
		return not _other_vehicle_at(cell, vid)
	var cf: int = world.terrain_class_flags(cell.x, cell.y)
	if (cf & PopWorld.CLASS_COAST) == 0 or (cf & 0x10) != 0:
		return false
	if not world.dock_flag(cell.x, cell.y):
		return false
	return not _other_vehicle_at(cell, vid)


# FUN_004ec3f0(P, &dest): THE BOAT-DESTINATION SPREAD (docs/engine/decodes/
# ai_vehicles.md 4.1). Run on a RIDER's every route request (FUN_004e9d80): when
# his vehicle is an airship, or the destination cell is open sea (class flag 2),
# the destination becomes the centre of the first cell of the MWSEARCH rings
# 0..32 round it (FUN_0049a2f0(2, 0, 0, 0x20)) that is open sea (any cell for an
# airship), has no other vehicle on it (FUN_00465510) and is not in the 16-entry
# claim list `0x969d92` (3 bytes: position word, a one-turn countdown); the
# chosen cell is claimed while the list has room (count word `0x969d8e`). The
# turn function's FUN_004ec3b0 counts every claim down, so a claim lasts until
# the next game turn. A destination on land or shore is left alone; no free cell
# leaves it alone too.
var _spread_claims: Array = []           # cells claimed this turn (at most 16)
var _spread_turn := -1


func spread_destination(V: Dictionary, cell: Vector2i, turn: int) -> Vector2i:
	if turn != _spread_turn:
		_spread_claims.clear()               # FUN_004ec3b0, once per game turn
		_spread_turn = turn
	var air := bool(type_rec(int(V["sub"]))["air"])
	var open_sea := func(c: Vector2i) -> bool:
		return (int(world.terrain_class_flags(c.x, c.y)) & PopWorld.CLASS_WATER) != 0
	if not air and not bool(open_sea.call(cell)):
		return cell
	for off in Idle.walk(0, 0x20, 0):
		var c := Vector2i(PopWorld.wrapc(cell.x + off.x), PopWorld.wrapc(cell.y + off.y))
		if not air and not bool(open_sea.call(c)):
			continue
		if not may_enter(c, int(V["id"])):
			continue
		if _spread_claims.has(c):
			continue
		if _spread_claims.size() < 16:
			_spread_claims.append(c)
		return c
	return cell


# FUN_00465510(pos, V): the planner's "may this boat enter that water cell" —
# nobody else is on it.
# DECODED (vehicles.md 14.3): 0 iff a type-4 thing other than the caller is on the cell.
func may_enter(cell: Vector2i, vid: int) -> bool:
	return not _other_vehicle_at(cell, vid)


# FUN_00464ae0(V, pos, out, P) (vehicles.md 14.5): the nearest berth and the berth
# POINT in it. `pos` itself (the raw position; the cell centre when not given) is
# tested first and, when it is a berth, is the nudge's base as it stands; else the
# MWSEARCH rings 0..16 from angle 0 round its cell. For an airship, or with no
# passenger `P`, the first berth wins (point = its centre). With a passenger the
# berth must be one P can REACH: the point 162 then 512 further inland (each nudge
# along its own cell's land direction) must be routable from V's half-cell
# (`berth_reach`, FUN_004ea920), and only berths that passed count towards the
# four tries. A boat's point is then nudged 162 toward the land. {} when none.
# `from` is V's own raw position for the reachability plan.
var berth_reach: Callable = Callable()   # (P, from_half, to_half) -> bool, FUN_004ea920

func find_berth(vid: int, cx: int, cy: int, P = null, pos := Vector2i(-1, -1),
		from := Vector2i(-1, -1)) -> Dictionary:
	var air: bool = items.has(vid) and bool(type_rec(int(items[vid]["sub"]))["air"])
	if pos.x < 0:
		pos = Vector2i(cell_centre(cx), cell_centre(cy))
	if from.x < 0:
		from = pos
	var here := Vector2i(cell_of(pos.x), cell_of(pos.y))
	if may_berth(vid, here):
		return {"cell": here, "pt": pos if air else nudge(pos, BERTH_NUDGE)}
	var tries := 0
	for o in Idle.walk(0, BERTH_RINGS, 0):
		if tries >= 4:
			break
		var c := Vector2i(PopWorld.wrapc(here.x + o.x), PopWorld.wrapc(here.y + o.y))
		if not may_berth(vid, c):
			continue
		var centre := Vector2i(cell_centre(c.x), cell_centre(c.y))
		if air or P == null:
			return {"cell": c, "pt": centre if air else nudge(centre, BERTH_NUDGE)}
		var q := nudge(nudge(centre, BERTH_NUDGE), 0x200)
		var ok := true
		if berth_reach.is_valid():
			ok = bool(berth_reach.call(P, Vector2i((from.x >> 8) & 0xff, (from.y >> 8) & 0xff),
				Vector2i((q.x >> 8) & 0xff, (q.y >> 8) & 0xff)))
		if ok:
			return {"cell": c, "pt": nudge(centre, BERTH_NUDGE)}
		tries += 1
	return {}


# FUN_004ec630(&p, d): move p `d` units along its cell's land direction -
# `(dir & 7) << 8` with dir the cell's s8 direction (a cell with none, -1, along
# 0x700).
func nudge(p: Vector2i, d: int) -> Vector2i:
	var o: int = world.orientation(cell_of(p.x), cell_of(p.y))
	var h := PopWorld.landward_heading(o) if o >= 0 else 0x700
	return Phys.move(p.x, p.y, h, d)


# FUN_00464ce0: the nearest cell a boat may rest in — the cell of `pos` itself,
# then MWSEARCH rings 0..16 from angle 0 (FUN_0049a2f0(2, 0, 0, 0x10); vehicles.md
# 14.4), the order `Idle.walk` reproduces. Returns a cell or Vector2i(-1, -1).
func find_rest_cell(V: Dictionary, cx: int, cy: int) -> Vector2i:
	for o in Idle.walk(0, BERTH_RINGS, 0):
		var c := Vector2i(PopWorld.wrapc(cx + o.x), PopWorld.wrapc(cy + o.y))
		if can_rest(V, c.x, c.y):
			return c
	return Vector2i(-1, -1)


# FUN_00517b10(V, &pos), the boat's own passability: 5 if the point's cell is
# solid land (every shore class is sailable), 6 if another boat (not afloat
# avoiding, speed > 1) is within 384 units, else 0.
func collide(V: Dictionary, x: int, y: int) -> int:
	var cf: int = world.terrain_class_flags(cell_of(x), cell_of(y))
	if (cf & PopWorld.CLASS_SOLID) != 0:
		return 5
	for id in items:
		var W: Dictionary = items[id]
		if W == V or bool(W.get("dead", false)) or bool(type_rec(int(W["sub"]))["air"]):
			continue
		if int(W["t9f"]) != 0 or int(W["speed"]) <= 1:
			continue
		var dx := Phys.s16(int(W["x"]) - x)
		var dy := Phys.s16(int(W["y"]) - y)
		if dx * dx + dy * dy < BOAT_GAP2:
			return 6
	return 0


# =============================================================================
# CREATE / INIT — FUN_004631b0, FUN_00463ba0 (vehicles.md 1.3)
# =============================================================================
#
# `snap`: V[+0x94] & 0x20 clear — put the new vehicle on the nearest berth.
func create(sub: int, owner: int, x: int, y: int, snap := true) -> Dictionary:
	var rec := type_rec(sub)
	var V := {
		"id": _next_id, "order": ThingOrder.stamp(), "sub": sub, "owner": owner,
		"state": int(rec["idle"]),
		"x": x & 0xffff, "y": y & 0xffff, "z": 0,
		"facing": 0, "heading": 0, "speed": 0,
		"slots": [], "count": 0, "health": int(rec["life"]),
		"flags92": 0, "t9a": 0, "t9c": 0, "t9f": 0, "ta0": 0, "ta4": 0, "ta6": 0,
		"phase": _next_id & 0xff,
		"p57": Vector2i.ZERO, "census_owner": owner,
		"dsub": 0, "p4f": Vector2i.ZERO,     # state 7's sub-state (+0x2d) and target (+0x4f)
		"pitch": 0, "roll": 0, "dip": 0, "dead": false,
		"vx": 0, "vy": 0, "vz": 0, "spin": 0, "f0c": 0, "fresh": false, "still": false,
	}
	for i in range(int(rec["cap"])):
		(V["slots"] as Array).append(null)
	_next_id += 1
	items[int(V["id"])] = V
	_relink_stamp(V)                 # FUN_004ee470: pushed on its cell's list at creation
	# FUN_00463ba0: V[+0xa1] = owner; snap to a berth; ground; shore orientation.
	if snap:
		var b := find_berth(int(V["id"]), cell_of(int(V["x"])), cell_of(int(V["y"])))
		if not b.is_empty():
			V["x"] = (b["pt"] as Vector2i).x
			V["y"] = (b["pt"] as Vector2i).y
	V["z"] = Phys.ground_at(world, int(V["x"]), int(V["y"]))
	if bool(rec["air"]):
		V["z"] = int(V["z"]) + int(rec["hover"])      # enter state 2: ground + R+0x0f
	var o: int = world.orientation(cell_of(int(V["x"])), cell_of(int(V["y"])))
	# The heading TOWARD land: ((o + 4) & 7) << 8, or 0 with no shore class.
	V["facing"] = 0 if o < 0 else PopWorld.landward_heading(o)
	V["heading"] = V["facing"]
	# `+0x92 |= 0x80` (0x463c86): the first departure uses the facing as it
	# stands. Unconditional, after the berth snap (0x463ba9 only decides the
	# snap), so a snapped vehicle is fresh too and its first departure heads
	# along its landward facing.
	V["flags92"] = F_FRESH
	events.append({"kind": "create", "vehicle": V})
	return V


func destroy(V: Dictionary) -> void:
	for i in range((V["slots"] as Array).size()):
		var p = V["slots"][i]
		if p != null:
			_release(V, p)
			V["slots"][i] = null
	V["count"] = 0
	V["dead"] = true
	items.erase(int(V["id"]))
	events.append({"kind": "destroy", "vehicle": V})


# =============================================================================
# THE DRIVER, BOARDING AND UNLOADING (vehicles.md 3.1, 3.6, 4.5)
# =============================================================================

static func has_order(P: Dictionary) -> bool:
	return bool(P.get("ordered", false))


# FUN_004668b0(V): if slot 0 is empty, the first occupied slot moves to it.
func driver(V: Dictionary):
	var slots: Array = V["slots"]
	if slots[0] == null:
		for i in range(1, slots.size()):
			if slots[i] != null:
				slots[0] = slots[i]
				slots[i] = null
				break
	return slots[0]


# FUN_00466760(V) (vehicles.md 14.7): clear dead or departed passengers, then make
# driver the FIRST slot from 0 whose passenger has a current order — or is the
# shaman (subtype 7) in state 0x26 (her walk-to-cast) — swapping it with slot 0.
# A new driver with no route is marked to re-route (`+0x0c |= 0x80000000`,
# `reroute`). A live passenger still hopping (`P[+0x7e] != 0`) asks for a re-seat.
func promote_driver(V: Dictionary):
	var slots: Array = V["slots"]
	for i in range(slots.size()):
		var p = slots[i]
		if p != null and (bool(p.get("dead", false)) or int(p.get("veh", 0)) != int(V["id"])):
			slots[i] = null
			V["count"] = maxi(0, int(V["count"]) - 1)
			_trace_leave(V, p, "dead" if bool(p.get("dead", false)) else "gone")
		elif p != null and int(p.get("hop", 0)) != 0:
			V["flags92"] = int(V["flags92"]) | F_RESEAT
	driver(V)
	for i in range(slots.size()):
		var p = slots[i]
		if p == null:
			continue
		if has_order(p) or (int(p.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN
				and int(p.get("state", 0)) == 0x26):
			if i != 0:
				var old = slots[0]
				slots[i] = old
				slots[0] = p
				if int(p.get("route_id", 0)) == 0:
					p["reroute"] = true
			return slots[0]
	return slots[0]


# Teleport's landing (FUN_00515180 0x515566..0x515602, DECODED 2026-10-24): the
# FIRST type-4 thing on the shaman's new cell (cell list 0x8a03ea, next +0x20)
# takes her if it is EMPTY (`+0x9e == 0`) or holds someone of her own tribe in
# one of its `type[+0x2b]` seats; then FUN_004657d0 (which refuses a full one).
static func teleport_takes(V: Dictionary, owner: int) -> bool:
	if int(V.get("count", 0)) == 0:
		return true
	for q in V.get("slots", []):
		if q != null and int((q as Dictionary).get("owner", -1)) == owner:
			return true
	return false


# FUN_004657d0(P, V): get in. Returns false when full.
func board(P: Dictionary, V: Dictionary) -> bool:
	var slots: Array = V["slots"]
	var slot := -1
	for i in range(slots.size()):
		if slots[i] == null:
			slot = i
			break
	if slot < 0:
		return false
	V["flags92"] = int(V["flags92"]) & ~F_STOWED
	# The hop: S_ANIM_*_JUMP (row 7), or STAND_WOOD (row 4) for a wood carrier,
	# lasts frames * (frame_time + 1) turns (P[+0x7e]).
	var row := 4 if int(P.get("wood", 0)) > 0 else 7
	var hop := 1
	if anim_len.is_valid():
		hop = maxi(1, int(anim_len.call(P, row)))
	P["hop"] = hop
	P["veh"] = int(V["id"])
	P["held"] = int(V["id"])
	P.erase("leap")                  # a leap cut short by boarding again (the 0x16 hop)
	slots[slot] = P
	V["flags92"] = int(V["flags92"]) | F_RESEAT
	V["t9a"] = BOARD_WAIT
	V["count"] = int(V["count"]) + 1
	V["census_owner"] = int(P["owner"])
	# The vehicle changes owner to whoever boards it — boats are not tribal
	# property. A spy's owner is the tribe he is disguised as (`P[+0xb2] >> 6`,
	# 0x004de740 - sim/Spy.gd), for an undisguised spy his own.
	V["owner"] = Spy.apparent_owner(P)
	P.erase("sub")
	# A later boarder heading for (nearly) the driver's destination takes the
	# driver's route record instead of its own: the boat sails as a unit.
	var d = driver(V)
	if slot != 0 and d != null and d != P and int(P.get("route_id", 0)) != 0 \
			and int(d.get("route_id", 0)) != int(P["route_id"]) \
			and absi(int(d.get("ox", 0)) - int(P.get("ox", 0))) * 512 < ADOPT_DEST_WINDOW \
			and absi(int(d.get("oy", 0)) - int(P.get("oy", 0))) * 512 < ADOPT_DEST_WINDOW:
		adopt_route(P, d)
	events.append({"kind": "board", "person": P, "vehicle": V, "slot": slot})
	return true


static func adopt_route(P: Dictionary, d: Dictionary) -> void:
	P["path"] = (d.get("path", []) as Array).duplicate()
	P["path_flags"] = (d.get("path_flags", []) as Array).duplicate()
	P["path_i"] = int(d.get("path_i", 0))
	P["route_id"] = int(d.get("route_id", 0))
	P["route_flags"] = int(d.get("route_flags", 0))   # the record's flags come with it


# FUN_004659d0(V, P, &toward): unload one, by a LEAP from the seat (vehicles.md
# 12.9, 0x465a48..0x465b6d). In the engine's order: `+0x9f = 0` and the AIRBORNE
# bit; the walking-speed roll `MC+4 + rand % max(MC+4 >> 2, 1)` (ONE draw of the
# game RNG, People.roll_entry_speed); the bearing from where he sits to `toward`
# (`FUN_00586074(s16 dx, -s16 dy)`); velocity zeroed (FUN_004e9700), then
# FUN_004e94f0(&v, 0xa0, bearing) — `vx += sin*160 >> 16, vy += cos*160 >> 16`
# — and `vz += 0x3c`. Nothing places him: the person mover's airborne branch
# flies him (`leap_turn`) until the ground reaches him, and only then is he
# handed back to the walker (the "unload" event, `toward` still his aim).
func unload(V: Dictionary, P: Dictionary, toward: Vector2i) -> void:
	var slots: Array = V["slots"]
	var slot := slots.find(P)
	if slot < 0:
		return
	slots[slot] = null
	V["count"] = maxi(0, int(V["count"]) - 1)
	V["flags92"] = int(V["flags92"]) | F_RESEAT
	V["ta0"] = 2
	V["census_owner"] = int(P["owner"])
	_trace_leave(V, P, "unload")
	_release(V, P)
	# `+0x10 |= 0x1000000` (0x465a72): the drown test spares him on the water
	# half of a COAST cell until he first stands on land (People.drowns).
	P["unload_grace"] = true
	if people != null and people.has_method("roll_entry_speed") \
			and LEAP_SPEED_SUBTYPES.has(int(P.get("subtype", 0))):
		P["speed"] = int(people.roll_entry_speed(P))
	# Where he sits (the re-seat's engine point), else on the vehicle.
	var sx := int(P.get("px", V["x"])) & 0xffff
	var sy := int(P.get("py", V["y"])) & 0xffff
	var sz := int(P["pz"]) if P.has("pz") else seat_pos(int(V["x"]), int(V["y"]),
		int(V["z"]) + int(V.get("bob", 0)), int(V["facing"]),
		int(type_rec(int(V["sub"]))["seat_row"]), slot).z
	var a := Phys.bearing(Phys.s16(toward.x - sx), Phys.s16(toward.y - sy))
	P["vx"] = (Phys.sin16(a) * LEAP_PUSH) >> 16
	P["vy"] = (Phys.cos16(a) * LEAP_PUSH) >> 16
	P["vz"] = LEAP_UP
	P["pz"] = sz
	P["leap"] = {"toward": toward, "vehicle": int(V["id"]), "slot": slot}
	P["fanim"] = "jump"
	place(P, sx, sy)
	P.erase("hop")
	if slot == 0 and int(V["count"]) > 0:
		driver(V)
	events.append({"kind": "leap", "person": P, "vehicle": V, "slot": slot,
		"toward": toward})
	leapers.append(P)


const LEAP_PUSH := 0xa0      # 0x465b57: FUN_004e94f0's speed
const LEAP_UP := 0x3c        # 0x465b65: `add word [ebx+0x4b], 0x3c`
# People.SCATTER_WALK's keys: the subtypes with a movement-class speed to roll
# (no preload of People here; the angel has no row and draws nothing).
const LEAP_SPEED_SUBTYPES := [1, 2, 3, 4, 5, 6, 7]
var leapers: Array = []


# One mover turn of an unloaded person in the air — FUN_004e6d00's ordinary-half
# airborne branch (0x4e6fc6 -> 0x4e71cd..0x4e7302, vehicles.md 12.9): ground
# below him under his z, so `+0x10 |= 0x400`; `vz -= MC+0x12` (32; skipped under
# `+0x0e & 4`, never set here); vx and vy each 2 nearer 0 (`|v| < 2` -> 0);
# clamped to +-MC+8 (192) and +-MC+0xa (512); pos += (vx, vz, vy); stepped back
# off a footprint (FUN_004e9be0, bounce 1); landed when the ground at the new
# point is at or above his z. No tumble, no cry, no fall damage — those are the
# thrown branch's. Returns true on the landing turn.
static func leap_turn(w, P: Dictionary, blocks := Callable(), gravity := true) -> bool:
	if gravity:
		P["vz"] = int(P["vz"]) - Phys.MC_GRAVITY
	P["vx"] = Phys._drag(int(P["vx"]), Phys.AIR_DRAG)
	P["vy"] = Phys._drag(int(P["vy"]), Phys.AIR_DRAG)
	P["vx"] = clampi(int(P["vx"]), -Phys.MC_MAX_H, Phys.MC_MAX_H)
	P["vy"] = clampi(int(P["vy"]), -Phys.MC_MAX_H, Phys.MC_MAX_H)
	P["vz"] = clampi(int(P["vz"]), -Phys.MC_MAX_V, Phys.MC_MAX_V)
	var x := (int(P["px"]) + int(P["vx"])) & 0xffff
	var y := (int(P["py"]) + int(P["vy"])) & 0xffff
	var z := int(P["pz"]) + int(P["vz"])
	var p2 := Phys._step_back(P, x, y, blocks, true)
	P["px"] = p2.x
	P["py"] = p2.y
	var g: int = Phys.ground_at(w, p2.x, p2.y)
	if g >= z:
		P["pz"] = g                  # the walking tail clamps him to the ground (0x4e76d8)
		return true
	P["pz"] = z
	return false


# The leapers' mover turns. In the engine each is part of the leaper's OWN
# person think — FUN_004d32b0 calls the physics FUN_004e6d00 every turn
# (0x4d32d6), whose airborne branch flies him — so he moves at his place in
# the live list, newest first, between the vehicles and shockwaves older and
# newer than him: ThingOrder.vehicle_shockwave_pass queues him by his creation
# serial and calls `leap_one`. `_leap_all` (begin_turn's default) flies every
# leaper at once, for callers with no such pass. On the landing turn he is
# relinked where he came down and handed back with the "unload" event.
func _leap_all() -> void:
	for P in leapers.duplicate():
		leap_one(P)


func leap_one(P: Dictionary) -> void:
	if not leapers.has(P):
		return
	var blocks := Callable()
	if world != null and world.building_at.is_valid():
		blocks = world.building_at
	if not _leap_step(P, blocks):
		leapers.erase(P)


# One leaper's turn: true while he is still in the air.
func _leap_step(P: Dictionary, blocks: Callable) -> bool:
	if not P.has("leap") or bool(P.get("dead", false)) or int(P.get("held", 0)) != 0:
		P.erase("leap")
		return false
	if bool(P.get("thrown", false)):
		# Thrown mid-leap (a fireball's knock, a tornado): the throw's
		# physics own his engine point now, and its own landing hands him
		# back. Handing him back here as well ("unload") let Main drop
		# px/py under a live throw — the 'px' errors of a level-21 soak.
		P.erase("leap")
		return false
	# Something else took over his engine point (a throw, a drowning): the
	# leap is over where he stands.
	var flying: bool = P.has("px") and P.has("py") and P.has("pz") and P.has("vz")
	if flying and not leap_turn(world, P, blocks):
		return true
	var lp: Dictionary = P["leap"]
	P.erase("leap")
	P["vx"] = 0
	P["vy"] = 0
	P["vz"] = 0
	P["fanim"] = ""
	if not (P.has("px") and P.has("py")):
		# Something cleared his engine point mid-leap (a hand-back that
		# erased px/py). In the engine a person always has a position
		# (+0x3d), so hand him back at his cell's centre rather than
		# without one: Main's unload reads px/py (a level-12 soak's
		# 'px' error, 2026-11-03).
		P["px"] = int(P.get("gx", 0)) * 512 + 256
		P["py"] = int(P.get("gy", 0)) * 512 + 256
	place(P, int(P["px"]), int(P["py"]))
	var V = get_vehicle(int(lp["vehicle"]))
	events.append({"kind": "unload", "person": P, "vehicle": V if V != null else {"id": int(lp["vehicle"])},
		"slot": int(lp["slot"]), "toward": lp["toward"]})
	return false


# The dip writers that are not the unload: `V[+0xa0] = 1` (the firewarrior
# volley 0x51fcb8, the fireball landing on a passenger 0x514848; vehicles.md
# 13.7). Unconditional, like the engine's store.
func rock(vid: int) -> void:
	var V = get_vehicle(vid)
	if V != null and not bool(V.get("dead", false)):
		V["ta0"] = 1


# Teleport's inline dismount (FUN_00515180 0x515317..0x51539c, vehicles.md
# 13.5): `P[+0x9f] = 0`, the seat cleared, `--V[+0x9e]`, re-seat bit, the unload
# dip (2), the owner remembered (+0xa1), and the driver re-picked if seat 0 left
# with others aboard. No landing point: the caller moves him.
func teleport_out(P: Dictionary) -> void:
	var V = get_vehicle(int(P.get("held", 0)))
	if V == null:
		return
	var slots: Array = V["slots"]
	var slot := slots.find(P)
	P["held"] = 0
	P.erase("veh")
	P.erase("hop")
	if slot < 0:
		return
	slots[slot] = null
	V["count"] = maxi(0, int(V["count"]) - 1)
	V["flags92"] = int(V["flags92"]) | F_RESEAT
	V["ta0"] = 2
	V["census_owner"] = int(P["owner"])
	if slot == 0 and int(V["count"]) > 0:
		driver(V)


# FUN_00466f30(V, force, speedcap) (vehicles.md 14.3): "parked and a landing point
# exists" - what the popup's disembark button is enabled by. The answer is CACHED
# in `V[+0x92] & 0x100000`: refreshed only when `force` or `(+0x2e & 7) == 0` (every
# 8 turns), so between refreshes it is up to 7 turns stale; then, when `speedcap`
# and the bit is set above speed 11, the bit is CLEARED (stored, not just returned).
func can_unload(V: Dictionary, speedcap := true, force := false) -> bool:
	if bool(V.get("dead", false)):
		return false
	if force or (int(V["phase"]) & 7) == 0:
		if available(V) and bool(landing_point(V)["ok"]):
			V["flags92"] = int(V["flags92"]) | F_UNLOAD_OK
		else:
			V["flags92"] = int(V["flags92"]) & ~F_UNLOAD_OK
	if speedcap and (int(V["flags92"]) & F_UNLOAD_OK) != 0 and int(V["speed"]) > 11:
		V["flags92"] = int(V["flags92"]) & ~F_UNLOAD_OK
	return (int(V["flags92"]) & F_UNLOAD_OK) != 0


# Packet 0x60 `{V, all = 1}`, handler 0x43e8e0 (vehicles.md 3.7): repeated
# `capacity` times - the seat-0 passenger P, `P[+0xa1] = 0` (so an airship will not
# re-collect him), his orders cleared, then FUN_00466c80(P, 0): the landing point
# (FUN_00466190) and, only if one was found, the unload. Returns who got off.
# `count` -1 is the packet's `all` (b != 0); with b == 0 the loop runs once.
func disembark_all(V: Dictionary, count := -1) -> Array:
	var out: Array = []
	for i in range(int(type_rec(int(V["sub"]))["cap"]) if count < 0 else count):
		var P = driver(V)
		if P == null:
			break
		var lp := landing_point(V)
		if not bool(lp["ok"]):
			break
		P["ordered"] = false
		P["path"] = []
		P["path_flags"] = []
		P["route_id"] = 0
		P["path_i"] = 0
		unload(V, P, lp["pt"])
		out.append(P)
	return out


func _release(_V: Dictionary, P: Dictionary) -> void:
	P["held"] = 0
	P.erase("veh")


# Put a person at an engine point and relink him.
# FUN_00466c80(P, 1): the forced exit - the landing point, then the unload
# even when no point was found (he is put down where the vehicle is).
func throw_out(P: Dictionary) -> void:
	var V = get_vehicle(int(P.get("held", 0)))
	if V == null:
		return
	var lp := landing_point(V)
	unload(V, P, lp["pt"])


# FUN_00466c80(P, 0): the landing point, and the unload only if one was found
# (state 10's once-in-8 block puts a guard or patroller off a parked vehicle
# this way, RouteProbe.exec_vehicle_bit). True = he got off.
func guard_get_off(P: Dictionary) -> bool:
	var V = get_vehicle(int(P.get("held", P.get("veh", 0))))
	if V == null:
		return false
	var lp := landing_point(V)
	if not bool(lp["ok"]):
		return false
	unload(V, P, lp["pt"])
	return true


func place(P: Dictionary, x: int, y: int) -> void:
	P["px"] = x & 0xffff
	P["py"] = y & 0xffff
	if people != null:
		people.move_to(P, cell_of(x), cell_of(y))
	else:
		P["gx"] = cell_of(x)
		P["gy"] = cell_of(y)


func _pos_x(P: Dictionary) -> int:
	return int(P["px"]) if P.has("px") else cell_centre(int(P["gx"]))


func _pos_y(P: Dictionary) -> int:
	return int(P["py"]) if P.has("py") else cell_centre(int(P["gy"]))


# FUN_00465ea0(V): re-seat every passenger. While a boarding hop runs
# (P[+0x7e]) the passenger closes 1/hop of the distance to the seat per turn,
# with a hop in z of +40/+100/+100/+20 at hop = 1/2/3/4; at 3 the boat dips
# (`V[+0xa0] = 1`) once it is nearly done.
func reseat(V: Dictionary) -> void:
	var rec := type_rec(int(V["sub"]))
	var slots: Array = V["slots"]
	for i in range(slots.size()):
		var P = slots[i]
		if P == null:
			continue
		var s := seat_pos(int(V["x"]), int(V["y"]), int(V["z"]) + int(V.get("bob", 0)),
			int(V["facing"]), int(rec["seat_row"]), i)
		var hop := int(P.get("hop", 0))
		var x := s.x
		var y := s.y
		var z := s.z
		if hop > 0:
			var cx := _pos_x(P)
			var cy := _pos_y(P)
			x = (cx + Phys.s16(s.x - cx) / hop) & 0xffff
			y = (cy + Phys.s16(s.y - cy) / hop) & 0xffff
			match hop:
				1: z += 40
				2: z += 100
				3: z += 100
				4: z += 20
			if hop < 2 and int(V["ta0"]) == 0:
				V["ta0"] = 1
			P["hop"] = hop - 1
		P["pz"] = z
		if not bool(P.get("keep_facing", false)):       # `+0x77 & 2`, combat.md 23.2
			P["facing"] = int(V["facing"])
		place(P, x, y)
	V["flags92"] = int(V["flags92"]) & ~F_RESEAT


# =============================================================================
# THE PER-TURN THINK — FUN_00463780 (vehicles.md 1.4, 4.1, 4.4, 4.8)
# =============================================================================
func turn() -> Array:
	begin_turn()
	for id in items.keys():
		think_one(items.get(id, null))
	return events


# The pass split in two so Main can interleave vehicles with the shockwaves and
# the funnel in CREATION order (turn_order.md §1, vehicles.md 12.7): the turn's
# bookkeeping, then one vehicle's think.
func begin_turn(fly_leapers := true) -> void:
	turn_count += 1
	events.clear()
	# The unloaded leapers' mover turns: ThingOrder's pass asks for none here
	# and flies each at his own place (`leap_one`); a bare turn() flies all.
	if fly_leapers:
		_leap_all()


func think_one(V) -> void:
	if V == null or bool(V.get("dead", false)):
		return
	V["phase"] = (int(V["phase"]) + 1) & 0xff
	_think(V)
	_relink_stamp(V)


# A vehicle that crossed into another cell this think was head-pushed on that
# cell's list (FUN_004ee580): stamp the arrival (mover.md §6.2).
func _relink_stamp(V: Dictionary) -> void:
	var c := Vector2i(cell_of(int(V["x"])), cell_of(int(V["y"])))
	if V.get("lc", null) != c:
		V["lc"] = c
		V["link"] = ThingOrder.link_stamp()


func _think(V: Dictionary) -> void:
	# A boarding hop in progress keeps the passengers being re-seated every
	# turn (vehicles.md 3.5: the hopper closes 1/hop of the way to his seat per
	# turn). In the engine `P[+0x7e]` counts down in the person's own think; here
	# the re-seat is what runs it.
	for p in V["slots"]:
		if p != null and int(p.get("hop", 0)) > 0:
			V["flags92"] = int(V["flags92"]) | F_RESEAT
			break
	# Prologue: knock-back physics (FUN_004ebec0, the first thing every think does).
	knock_turn(V)
	match int(V["state"]):
		STATE_IDLE_BOAT:
			_think_idle(V)
		STATE_MOVING_BOAT:
			_think_moving(V)
		STATE_IDLE_AIRSHIP:
			_think_idle(V)             # "identical code to state 1" (0x463852)
		STATE_MOVING_AIRSHIP:
			_think_moving_air(V)
		STATE_DYING_BOAT:
			_think_dying_boat(V)
		STATE_DYING_AIRSHIP:
			_think_dying_air(V)
		STATE_BEACHED:
			_think_beached(V)
		STATE_CRASH:
			_think_crash(V)            # unreachable (5.4); kept, never entered
		STATE_DRIFT:
			_think_drift(V)
	if bool(V.get("dead", false)):
		return
	# Epilogue: the dip (FUN_00466be0), then upkeep.
	_dip(V)
	upkeep(V)
	if bool(V.get("dead", false)):
		return
	_bob(V)
	# 0x463b2c clears the shockwave's pre-step bit at the foot of the think. The
	# knock's own `4` is read by the state think and the upkeep above, and by
	# nothing after: cleared here (0x463b26 / 0x463b2c, vehicles.md 12.5; the
	# decoded, `&= ~4` and `&= ~0x2000`, after the upkeep and the bob).
	V["f0c"] = int(V.get("f0c", 0)) & ~(F0C_PUSHED | F0C_MOVED)
	_settle_z(V)


# A boat rides the ground (the water, normally) unless the knock has it in the
# air: z stays where the physics left it while it is above the ground.
func _settle_z(V: Dictionary) -> void:
	if is_air(V) or world == null:
		return
	if int(V["state"]) == STATE_DYING_BOAT or int(V["state"]) == STATE_CRASH:
		return                     # a sinking hull goes BELOW the ground (5.4)
	var g := Phys.ground_at(world, int(V["x"]), int(V["y"]))
	if int(V["z"]) <= g or (int(V.get("vz", 0)) == 0 and int(V.get("vx", 0)) == 0
			and int(V.get("vy", 0)) == 0):
		V["z"] = g


# FUN_00466be0: V[+0xa0] counts a dip after someone gets in or out. The
# increment comes FIRST and the switch reads the new value (vehicles.md 14.3): a
# dip seeded 2 (unload) runs -8, -4 (+splash), done; seeded 1 (hop) runs -16, -8,
# -4, done. The splash (effect 7/0x41) needs a BOAT (`R+0x15 & 1 == 0`) and
# `z < 1` read BEFORE the -4. Visual only.
func _dip(V: Dictionary) -> void:
	var t := int(V["ta0"])
	V["dip"] = 0
	if t == 0:
		return
	V["flags92"] = int(V["flags92"]) | F_DIP
	t += 1
	match t:
		2: V["dip"] = -16
		3: V["dip"] = -8
		4:
			V["dip"] = -4
			if not bool(type_rec(int(V["sub"]))["air"]) and int(V["z"]) < 1:
				# FUN_004ed8a0(7, 0x41, 0xff, &V.pos) at 0x466c31: effect 65, the
				# water splash (sprites 1304..1319, its own sound 0x2c), unowned.
				events.append({"kind": "splash", "vehicle": V, "type": 7, "sub": 0x41,
					"owner": 0xff, "x": int(V["x"]), "y": int(V["y"])})
		_:
			if t >= 5:
				t = 0
	V["ta0"] = t
	# The engine SUBTRACTS from z (`sub word [esi+0x41], 0x10/8/4`, 0x466c50..
	# 0x466c5e); nothing snaps an airship back, the 0x8000 this sets runs the
	# height step (22 up a turn) on the next think instead. So for an airship
	# the dip is real height, as the bob is (test_balloon_lightning_exe's
	# boarded case: the whole game's z, turn by turn). A boat keeps it as a
	# draw offset, because our boat is snapped to the water at the end of each
	# think (_settle_z) where the engine re-seats it on the next one.
	if is_air(V) and int(V["dip"]) != 0:
		V["z"] = int(V["z"]) + int(V["dip"])
		V["dip"] = 0


func _think_idle(V: Dictionary) -> void:
	_step_again(V)
	_wait_or_leave(V)
	_idle_turn(V)


# The `0x8000` "step again now" chain at the top of every think (vehicles.md
# 11.2, 12.4): `+0x0c & 4` (the knock moved me) asks for it, then clear it, run
# ONE extra movement routine - FUN_004e7fb0 (boat_step) or the height step for
# an airship - and re-seat. The knock, the dip, a launch and a height step that
# has not arrived all set it. `extra` replaces the real step (oracle hook).
func _step_again(V: Dictionary, extra := Callable()) -> void:
	if (int(V.get("f0c", 0)) & F0C_MOVED) != 0:
		V["flags92"] = int(V["flags92"]) | F_DIP
	if (int(V["flags92"]) & F_DIP) == 0:
		return
	V["flags92"] = int(V["flags92"]) & ~F_DIP
	if extra.is_valid():
		extra.call()
	elif is_air(V):
		air_height(V)
	else:
		boat_step(V)
	V["flags92"] = int(V["flags92"]) | F_RESEAT


# FUN_00463e80 (vehicles.md 4.1).
func _wait_or_leave(V: Dictionary) -> void:
	var d = promote_driver(V)
	if d != null and driver_speed(d) != 0 and int(d.get("hop", 0)) == 0:
		if int(V["t9a"]) > 0:
			V["t9a"] = int(V["t9a"]) - 1
		elif boarders_coming(V):
			V["t9a"] = BOARD_RECHECK
		else:
			enter_state(V, int(type_rec(int(V["sub"]))["moving"]))
	if (int(V["flags92"]) & F_RESEAT) != 0:
		reseat(V)


# FUN_004d4040's passenger override (0x4d4062..0x4d412c, vehicles.md 3.5): a
# person aboard (`+0x9f`) whose `+0x10 & 0x800000` is set plays action row 24
# (PADDLE) unless his state is 0xb, 0xe or 0x29 or `+0x76 & 0x200` (`+0x77 & 2`,
# keep_facing) is up. The bit is set for EVERY person by the shared init
# FUN_004d5920 (0x4d5a23) and cleared only for the wild man (0x4d24d3) and the
# angel (0x4d2633), so boat AND airship passengers paddle; there is no vehicle
# type test. `state` is the person's engine state number (-1: not one of those).
static func passenger_paddles(subtype: int, keep_facing: bool, state := -1) -> bool:
	if subtype == 1 or subtype == 8:        # M_PERSON_WILD / M_PERSON_ANGEL: bit cleared
		return false
	if state == 0xb or state == 0xe or state == 0x29:
		return false
	return not keep_facing


# ...and frozen on its frame (`+0x35 |= 2`) unless the vehicle's seat-0 person
# (the driver, `V[+0x7a]`, alive and a person) has a non-zero `+0x5f`.
func passenger_animates(V: Dictionary) -> bool:
	var slots: Array = V["slots"]
	if slots.is_empty() or slots[0] == null:
		return false
	return driver_speed(slots[0]) != 0


# The driver's `+0x5f` as the vehicle code reads it: non-zero when the driver
# has a walk to make. People have no commanded speed outside state 31 (People
# `speed`), so a held order stands for it. The ramp only ever tests it for zero.
func driver_speed(d) -> int:
	if d == null:
		return 0
	return 1 if has_order(d) else 0


# FUN_00465c50 (vehicles.md 4.1, 14.6): more boarders on the way. Only while
# `count < cap`; MWSEARCH rings 0..6 from angle 0 round V's cell, cells whose
# class is open water (bit 2) skipped, every person on a cell considered. An
# empty vehicle accepts anyone; otherwise `o` (slot 0's owner) and the thing's `b`
# must be 0xff, equal, or allied (the alliance byte, `people.allied`). Then the
# thing needs a route: a BOAT needs route flag 1 (a boat is used) and a waypoint at
# index >= path_i on V's own cell — the waypoint's own flag is NOT tested; an
# AIRSHIP needs only route flag 2 (the route ends at a vehicle; `route_to_vehicle`,
# set by whatever plans such a route).
func boarders_coming(V: Dictionary) -> bool:
	var rec := type_rec(int(V["sub"]))
	if int(V["count"]) >= int(rec["cap"]) or people == null:
		return false
	var air: bool = bool(rec["air"])
	var cx := cell_of(int(V["x"]))
	var cy := cell_of(int(V["y"]))
	var d = V["slots"][0]
	for off in Idle.walk(0, BOARDERS_RING, 0):
		var c := Vector2i(PopWorld.wrapc(cx + off.x), PopWorld.wrapc(cy + off.y))
		if (world.terrain_class_flags(c.x, c.y) & PopWorld.CLASS_WATER) != 0:
			continue
		for p in people.in_box(c.x, c.y, 0):
			if bool(p.get("dead", false)) or int(p.get("veh", 0)) != 0:
				continue
			if d != null:
				var o := int(d["owner"])
				var b := int(p["owner"])
				if not (o == 0xff or b == 0xff or o == b or (people.has_method("allied")
						and bool(people.allied(o, b)))):
					continue
			if air:
				if bool(p.get("route_to_vehicle", false)):
					return true
			elif route_uses_boat(p) and route_has_waypoint(p, Vector2i(cx, cy)):
				return true
	return false


# Route flag 1: some stretch of P's route is sailed.
static func route_uses_boat(P: Dictionary) -> bool:
	for f in (P.get("path_flags", []) as Array):
		if int(f) == 1:
			return true
	return false


# Does P's route still have a waypoint on `cell` at or after the one it is
# walking to? The waypoint's own flag is not tested (14.6).
static func route_has_waypoint(P: Dictionary, cell: Vector2i, _flag := -1) -> bool:
	var path: Array = P.get("path", [])
	for j in range(int(P.get("path_i", 0)), path.size()):
		if path[j] == cell:
			return true
	return false


# FUN_00466d90 (vehicles.md 4.8, 14.3), every 32 turns: a drifting boat just
# stops (speed = 0, nothing else); otherwise slide to rest FIRST (14.4), then turn
# the facing toward the shore's land heading by 11 — snapping only when the gap is
# STRICTLY under 12 — or hold it when the cell has no direction (open water). The
# passengers are re-seated if the boat slid or turned.
func _idle_turn(V: Dictionary) -> void:
	if (int(V["phase"]) & IDLE_TURN_MASK) != 0:
		return
	if int(V["speed"]) != 0:
		V["speed"] = 0
		return
	var moved := slide_to_rest(V, SLIDE_SPEED)
	var o: int = world.orientation(cell_of(int(V["x"])), cell_of(int(V["y"])))
	var goal := PopWorld.landward_heading(o) if o >= 0 else int(V["facing"])
	var turned := false
	if int(V["facing"]) != goal:
		var err := absi(angle_diff(int(V["facing"]), goal))
		V["facing"] = goal if err < IDLE_TURN_STEP + 1 \
			else turn_angle(int(V["facing"]), goal, IDLE_TURN_STEP)
		turned = true
	if moved or turned:
		V["flags92"] = int(V["flags92"]) | F_RESEAT
		reseat(V)


# FUN_00463370: the enter-state prologue and the two states in play.
func enter_state(V: Dictionary, st: int) -> void:
	V["state"] = st
	V["flags92"] = int(V["flags92"]) & ~F_DYING      # the common prologue (1.4)
	match st:
		STATE_DYING_BOAT, STATE_DYING_AIRSHIP:
			# 0x463560..0x46359d: speed 0, everyone off toward the landing point.
			V["speed"] = 0
			_unload_everyone(V)
			V["flags92"] = int(V["flags92"]) | F_DYING
			return
		STATE_BEACHED:
			_enter_beached(V)
			return
		STATE_CRASH:
			V["speed"] = 0
			_unload_everyone(V)
			V["flags92"] = int(V["flags92"]) | F_DYING | F_CRASH
			V["t9a"] = 2 if is_air(V) else 10
			return
		STATE_IDLE_BOAT:
			V["speed"] = 0
			V["t9f"] = 0
			V["flags92"] = int(V["flags92"]) | F_RECHECK | F_RESEAT
			V["z"] = maxi(int(V["z"]), Phys.ground_at(world, int(V["x"]), int(V["y"])))
			# No roll write: the enter table (1.4) has none, and a refloated hull
			# keeps its capsize angle (12.6).
		STATE_IDLE_AIRSHIP:
			# 0x463370 case 2: speed 0, z = ground + R+0x0f (200), re-seat.
			V["speed"] = 0
			V["t9f"] = 0
			V["flags92"] = int(V["flags92"]) | F_RECHECK | F_RESEAT
			V["z"] = Phys.ground_at(world, int(V["x"]), int(V["y"])) \
				+ int(type_rec(int(V["sub"]))["hover"])
		STATE_MOVING_AIRSHIP:
			# Case 4: heading = facing; the passengers' animations refresh.
			V["heading"] = int(V["facing"])
		STATE_MOVING_BOAT:
			# The heading is the facing the first time (a fresh vehicle), else
			# the facing turned about: idle faces the land, moving heads out.
			if (int(V["flags92"]) & F_FRESH) != 0:
				V["heading"] = int(V["facing"])
				V["flags92"] = int(V["flags92"]) & ~F_FRESH
			else:
				V["heading"] = (int(V["facing"]) + 0x400) & 0x7ff
		_:
			pass


# FUN_00463f20 (vehicles.md 4.4): the moving state.
# 0x463f20: the step-again chain is `_step_again`; its order is decoded (14.3).
func _think_moving(V: Dictionary) -> void:
	_step_again(V)                            # 0x463f70 (12.4), BEFORE the count-downs (14.3)
	var d = promote_driver(V)
	if int(V["t9a"]) > 0:
		V["t9a"] = int(V["t9a"]) - 1
	if int(V["t9f"]) > 0:
		V["t9f"] = int(V["t9f"]) - 1
		if int(V["t9f"]) == 0:
			var d0 = V["slots"][0]
			if d0 != null:
				d0["reroute"] = true          # re-route after a bump, on the promoted driver
				_replan(d0)
	d = V["slots"][0]
	var ds := driver_speed(d)
	if ds == 0 and int(V["speed"]) < 2:
		# The driver has stopped walking.
		var cx := cell_of(int(V["x"]))
		var cy := cell_of(int(V["y"]))
		if (int(V["x"]) & 0x1ff) == 0x100 and (int(V["y"]) & 0x1ff) == 0x100 \
				and can_rest(V, cx, cy):
			V["speed"] = 0
			enter_state(V, int(type_rec(int(V["sub"]))["moving"]) - 2)
		else:
			slide_to_rest(V, SLIDE_SPEED)
	else:
		var rec := type_rec(int(V["sub"]))
		var mc := move_class(int(rec["mc"]))
		V["speed"] = speed_next(int(V["speed"]), ds, int(mc["top"]), int(mc["lo"]),
			int(V["t9f"]) != 0)
		boat_step(V)
	reseat(V)


# FUN_00466fc0(V, step) (vehicles.md 14.4): slide toward the centre of the
# nearest resting cell; returns whether the vehicle moved. When NOTHING is found
# the target is the centre of V's own cell (`out = pos`, then centred). The
# near-test compares UN-wrapped coordinate differences, so a target across the
# torus seam always takes the stepped branch, whose bearing does see the true
# direction. Sets the "step again" bit 0x8000 whenever it is not already there.
func slide_to_rest(V: Dictionary, step: int) -> bool:
	var x := int(V["x"])
	var y := int(V["y"])
	var c := find_rest_cell(V, cell_of(x), cell_of(y))
	if c.x < 0:
		c = Vector2i(cell_of(x), cell_of(y))
	var tx := cell_centre(c.x)
	var ty := cell_centre(c.y)
	if x == tx and y == ty:
		return false
	V["flags92"] = int(V["flags92"]) | F_DIP
	if absi(tx - x) < step + 1 and absi(ty - y) < step + 1:
		V["x"] = tx
		V["y"] = ty
	else:
		var a := Phys.bearing(Phys.s16(tx - x), Phys.s16(ty - y))
		var m := Phys.move(x, y, a, step)
		V["x"] = m.x
		V["y"] = m.y
	return true


# =============================================================================
# THE BOAT'S STEP — FUN_004e7fb0 (vehicles.md 4.3)
# =============================================================================
func boat_step(V: Dictionary) -> void:
	if int(V["speed"]) > 1:
		var dock := (int(V["flags92"]) & F_DOCKING) != 0
		var inberth := dock and (int(V["flags92"]) & F_IN_BERTH) != 0
		var d = V["slots"][0]
		var stuck := false
		if d == null:
			# Nobody at the wheel (0x4e8822, vehicles.md 12.4): +0xa4 = 0; the
			# heading (+0x5d) becomes the berth cell's LAND heading
			# (FUN_00465580 on &V[+0x57], the facing as its fallback) when docking,
			# else the facing; step along it if passable; then z = ground if vz == 0.
			V["ta4"] = 0
			var a := int(V["facing"])
			if dock:
				var p57: Vector2i = V["p57"]
				var o: int = world.orientation(cell_of(p57.x), cell_of(p57.y))
				if o >= 0:
					a = PopWorld.landward_heading(o)
			V["heading"] = a
			var st := Phys.move(int(V["x"]), int(V["y"]), a, int(V["speed"]))
			if collide(V, st.x, st.y) == 0:
				V["x"] = st.x
				V["y"] = st.y
			if int(V.get("vz", 0)) == 0:
				V["z"] = Phys.ground_at(world, int(V["x"]), int(V["y"]))
		else:
			# 0x4e8038..0x4e8065: +0xa4 steps down only while non-zero and on
			# (+0x2e & 7) == 0; +0xa6 on EVERY call while non-zero (12.4).
			if (int(V["phase"]) & 7) == 0:
				V["ta4"] = maxi(0, int(V["ta4"]) - 1)
			V["ta6"] = maxi(0, int(V["ta6"]) - 1)
			var s := int(V["speed"])
			var st := Phys.move(int(V["x"]), int(V["y"]), int(V["heading"]), s)
			var r := collide(V, st.x, st.y)
			if inberth and r == 0 and _leaves_cell(V, st):
				r = 5
			if r == 0:
				V["t9c"] = 0              # 0x4e8339: a clear step ends a swerve
			else:
				if r == 6 and int(V["t9f"]) == 0:
					V["ta4"] = 0
					V["t9c"] = 0
				while r == 5 and s > 0:
					s = s / 2
					st = Phys.move(int(V["x"]), int(V["y"]), int(V["heading"]), s)
					r = collide(V, st.x, st.y)
					if inberth and r == 0 and _leaves_cell(V, st):
						r = 5
				if not inberth:
					if int(V["t9c"]) == 0:
						_start_avoidance(V, r)
				else:
					V["t9c"] = 0
					V["speed"] = s
			V["x"] = st.x
			V["y"] = st.y
			if int(V["t9c"]) == 0:
				_steer(V, d, dock)
			else:
				var h := (int(V["heading"]) + int(V["t9c"])) & 0x7ff
				V["heading"] = h
				V["facing"] = h
				if int(V["t9f"]) == 0 and int(V["ta6"]) == 0 \
						and (int(V["ta4"]) == 0 or int(V["ta4"]) > 24):
					V["ta4"] = 0
					stuck = true
				V["ta4"] = int(V["ta4"]) + 1
			# Bank into the turn (V[+0x6e]).
			if int(V["facing"]) != int(V["heading"]) and int(V["speed"]) != 0:
				var df := angle_diff(int(V["heading"]), int(V["facing"]))
				V["roll"] = (1 if df > 0 else -1) * mini(absi(df) / 2, 170)
			else:
				V["roll"] = 0
			fog_vessel(V, d)          # 0x4e86b7..0x4e879e, right after the bank
			if stuck:
				V["ta6"] = 32
				for p in V["slots"]:
					if p != null and has_order(p):
						p["reroute"] = true
						_replan(p)
			else:
				advance_driver(V, d)
	elif int(V.get("vz", 0)) == 0:
		V["z"] = Phys.ground_at(world, int(V["x"]), int(V["y"]))   # 0x4e88d2
	_settle_z(V)


func _leaves_cell(V: Dictionary, st: Vector2i) -> bool:
	return cell_of(st.x) != cell_of(int(V["x"])) or cell_of(st.y) != cell_of(int(V["y"]))


# 0x4e81d8..: the swerve. Probe 16 headings fanning out from the facing, 0x80
# apart (+0, -0x80, +0x80, -0x100, ...), take the first clear; the turn is
# toward it at 0x44 a turn, away if it is where we already head.
func _start_avoidance(V: Dictionary, r: int) -> void:
	var base := int(V["facing"])
	var a := base
	var k := 1
	for i in range(1, AVOID_PROBES + 1):
		a = (base + (i / 2) * k * AVOID_PROBE) & 0x7ff
		var p := Phys.move(int(V["x"]), int(V["y"]), a, int(V["speed"]))
		if collide(V, p.x, p.y) == 0:
			break
		k = -k
	var h := int(V["heading"])
	if a == h:
		V["t9c"] = AVOID_TURN
	else:
		var d := h - a
		if absi(d) > 0x400:
			d += 0x800 if d < 0 else -0x800
		V["t9c"] = -(1 if d >= 0 else -1) * AVOID_TURN
	V["speed"] = trunc32(int(V["speed"]) * SPEED_BRAKE_NUM)
	if r == 6:
		V["ta4"] = 0
		var p57: Vector2i = V["p57"]
		V["t9f"] = BUMP_TIMER_NEAR \
			if dist(int(V["x"]), int(V["y"]), p57.x, p57.y) <= 0x1000 \
			else BUMP_TIMER_FAR


# The steering half of the step (0x4e83ad..0x4e8610): heading toward the target
# by min(err, rate), facing toward its goal by its rate. Docking steers at the
# approach point 0x110 past the berth point along the shore's land heading, and
# faces that land heading (heading + 0xaa when there is no shore class).
func _steer(V: Dictionary, d: Dictionary, dock: bool) -> void:
	var tx: int
	var ty: int
	var face_goal: int
	if dock:
		var p57: Vector2i = V["p57"]
		var o: int = world.orientation(cell_of(p57.x), cell_of(p57.y))
		var lh := PopWorld.landward_heading(o) if o >= 0 else int(V["heading"])
		var ap := Phys.move(p57.x, p57.y, lh, DOCK_APPROACH)
		tx = ap.x
		ty = ap.y
		face_goal = lh if o >= 0 else (lh + 0xaa) & 0x7ff
	else:
		var t := route_target(d)
		tx = t.x
		ty = t.y
		face_goal = -1
	var brg := Phys.bearing(Phys.s16(tx - int(V["x"])), Phys.s16(ty - int(V["y"])))
	if face_goal < 0:
		face_goal = brg
	var h := int(V["heading"])
	if brg != h:
		V["heading"] = turn_angle(h, brg, heading_rate(absi(angle_diff(h, brg)), dock))
	var f := int(V["facing"])
	if face_goal != f:
		V["facing"] = turn_angle(f, face_goal,
			facing_rate(absi(angle_diff(f, face_goal)), dock))


# =============================================================================
# THE DRIVER'S WAYPOINTS — FUN_004eadc0 (vehicles.md 3.3)
# =============================================================================

# The centre of the waypoint a person is walking to, in engine units — or the
# order's own destination once the route is walked out.
static func route_target(P: Dictionary) -> Vector2i:
	var path: Array = P.get("path", [])
	var i := int(P.get("path_i", 0))
	if i < path.size():
		var c: Vector2i = path[i]
		return Vector2i(cell_centre(c.x), cell_centre(c.y))
	return Vector2i(cell_centre(int(P.get("ox", P.get("gx", 0)))),
		cell_centre(int(P.get("oy", P.get("gy", 0)))))


# |a - b| with the engine's torus fold (`> 0x7fff -> 0xffff - d`).
static func axis_dist(a: int, b: int) -> int:
	var d := absi(Phys.s16(a - b))
	return d


func _replan(P: Dictionary) -> void:
	if replan.is_valid():
		replan.call(P)


# The ABOARD half of FUN_004eadc0, run by the boat on behalf of its driver every
# turn it sails. Arms docking mode when the approach waypoint is near, advances
# water waypoints, and at a landfall unloads everyone on the driver's route.
func advance_driver(V: Dictionary, d: Dictionary) -> void:
	if int(d.get("route_id", 0)) == 0:
		return
	# Every call starts by clearing docking and berth bits (0x4eb002..0x4eb016):
	# they are re-armed below only while the approach waypoint is in the window.
	V["flags92"] = int(V["flags92"]) & ~(F_DOCKING | F_IN_BERTH)
	var path: Array = d.get("path", [])
	var flags: Array = d.get("path_flags", [])
	var i := int(d.get("path_i", 0))
	var n := path.size()
	if i >= n:
		# The route is walked out: the order finishes when the vehicle is within
		# 0x161 of the destination (vehicles.md 3.7).
		var t := route_target(d)
		if axis_dist(int(V["x"]), t.x) < REACH_FINISH and axis_dist(int(V["y"]), t.y) < REACH_FINISH:
			_finish_route(V, d)
		return
	var f: int = int(flags[i]) if i < flags.size() else 1
	var land := f == 0
	# `[esp+0x14]` (0x4eaead): the current waypoint is the route's LAST.
	var last := i >= n - 1
	var approaching := false
	var radius := RADIUS_WATER
	if land:
		radius = RADIUS_CONTACT
	elif last or (i + 1 < n and i + 1 < flags.size() and int(flags[i + 1]) == 0):
		# The next waypoint's kind `[esp+0x16]` is never filled in for the last
		# one (it stays 0, which is "not water"), so a LAST water waypoint is an
		# approach too: radius 0x240, the docking window and the berth test
		# (0x4eaf45..0x4eaf51).
		radius = RADIUS_CONTACT
		approaching = true
	var c: Vector2i = path[i]
	var tx := cell_centre(c.x)
	var ty := cell_centre(c.y)
	# 0x4eb04b: inside 0x281 on both axes the vehicle goes into docking mode with
	# the cell centre as its berth point, and into the berth proper once it is in
	# that very cell. Armed for the APPROACH waypoint only (`[esp+0x13]`).
	if approaching and axis_dist(int(V["x"]), tx) < DOCK_WINDOW \
			and axis_dist(int(V["y"]), ty) < DOCK_WINDOW:
		V["p57"] = Vector2i(tx, ty)
		V["flags92"] = int(V["flags92"]) | F_DOCKING
		if cell_of(int(V["x"])) == c.x and cell_of(int(V["y"])) == c.y:
			V["flags92"] = int(V["flags92"]) | F_IN_BERTH
	if axis_dist(int(V["x"]), tx) >= radius + 1 or axis_dist(int(V["y"]), ty) >= radius + 1:
		# Not there yet. Every 4 turns of the DRIVER's clock (`test byte
		# [edi+0x2e], 3`, 0x4eb8fb) an approaching boat asks FUN_004650d0 — the
		# REST test, `can_rest`, not the stricter berth FUN_00464f90 — whether
		# it may stop at the waypoint; refused, the arm of 0x4eb905.
		if approaching and (int(d.get("phase", V["phase"])) & 3) == 0 \
				and not can_rest(V, c.x, c.y):
			_refuse_rest(V, d, last, c)
		return
	if land:
		_disembark(V, d, i)
	elif last and not can_rest(V, c.x, c.y):
		# Arrived on the last (water) waypoint where it may not rest: the same
		# refusal (0x4eb179..0x4eb20f), then nothing advances (0x4eb373).
		_refuse_rest(V, d, true, c)
	elif last:
		# The arrival test PASSED on the last (water) waypoint and the boat may
		# rest there: the route is finished IN PLACE (0x4eb277..0x4eb2e1) -
		# released, the driver's +0x4f/+0x53/+0x57 all set to the waypoint's
		# centre, same-route passengers released too. The docking bits armed
		# above stay, so the stopping boat keeps steering into the berth point.
		# (This used to advance past the waypoint and wait for 0x161 of the
		# order's own destination, and a boat sent to a berth coasted past it
		# to an open-water rest cell - the FETCH_LOST_PEOPLE ferry then never
		# counted as parked, QUEUE 2s2.)
		d["ox"] = c.x
		d["oy"] = c.y
		_finish_route(V, d)
	else:
		# Advance to the next waypoint and copy it to everyone on the route.
		_advance_route(V, d, i + 1)


# FUN_004eadc0's refusal arm (0x4eb905..0x4eb98f, and 0x4eb19d..0x4eb20f on
# arrival): on the LAST waypoint the driver's destination `+0x4f` moves to
# FUN_00464ce0's answer — the waypoint itself if a boat may rest there, else
# the first cell of MWSEARCH rings 0..16 that may (`find_rest_cell`); found
# nothing, it stays. Then EVERY passenger is marked to re-route
# (`+0x0c |= 0x80000000`). Ours re-plans those with an order (a passenger with
# no command has nothing to re-plan).
func _refuse_rest(V: Dictionary, d: Dictionary, last: bool, c: Vector2i) -> void:
	if last:
		var rc := find_rest_cell(V, c.x, c.y)
		if rc.x >= 0:
			d["ox"] = rc.x
			d["oy"] = rc.y
	for p in V["slots"]:
		if p != null and has_order(p):
			p["reroute"] = true
			_replan(p)


func _advance_route(V: Dictionary, d: Dictionary, ni: int) -> void:
	var rid := int(d.get("route_id", 0))
	d["path_i"] = ni
	for p in V["slots"]:
		if p != null and p != d and int(p.get("route_id", 0)) == rid:
			p["path_i"] = ni


# The order is over: everyone on the route is told to stop.
func _finish_route(V: Dictionary, d: Dictionary) -> void:
	var rid := int(d.get("route_id", 0))
	for p in (V["slots"] as Array).duplicate():
		if p != null and int(p.get("route_id", 0)) == rid:
			p["ordered"] = false
			p["path"] = []
			p["path_flags"] = []
			p["route_id"] = 0
			p["path_i"] = 0
			# The queue running dry (FUN_004366b0 0x43684c..0x436853) clears
			# the stay-aboard mark and `boat_ok` with it.
			p.erase("stay")
			p.erase("boat_ok")
			get_off_if_marked(V, p)
	events.append({"kind": "arrived", "vehicle": V, "person": d})


# FUN_00435550(P, &pt, force) — command 0x17's routine, and the tail of every
# attack pick of a non-firewarrior (FUN_00520300; combat.md §27.7). DECODED
# (vehicles.md 3.4), built from the listing with no oracle: aboard a live
# vehicle, the point 0x300 from P towards `pt` (FUN_004e6a70); when that is not
# standable (FUN_00518200(., 0)) the vehicle's landing point FUN_00466190; he
# is unloaded towards it (FUN_004659d0) and his route is cleared. With `force`
# 0 and a standable stepped point the compiled code reads the point's low x
# byte as its "found" flag (0x43564e). With `force` and no landing point he is
# still put off, toward FUN_00466190's buffer — the vehicle's own point
# (0x466368) — and the leap may land him in the water (stranded_people.md 5).
# Held to the exe by oracle `disembark_toward` (`toward_pick`).
func disembark_toward(P: Dictionary, pt: Vector2i, force: bool) -> bool:
	var vid := int(P.get("held", 0))
	if vid == 0:
		vid = int(P.get("veh", 0))
	var V = get_vehicle(vid)
	if V == null or (V["slots"] as Array).find(P) < 0:
		return false
	var pick := toward_pick(int(P.get("px", V["x"])), int(P.get("py", V["y"])), pt, force,
		func(x: int, y: int, mode: int) -> int: return standable(x, y, mode),
		func() -> Dictionary: return landing_point(V))
	if not bool(pick["go"]):
		return false
	P["ordered"] = false
	P["path"] = []
	P["path_flags"] = []
	P["route_id"] = 0
	P["path_i"] = 0
	unload(V, P, pick["pt"])
	return true


# FUN_00435550's choice, pure: from the passenger's point (sx, sy) the point
# 0x300 toward `pt` (bearing of the s16 deltas, FUN_004e6a70); refused by
# `stand(x, y, 0)` -> `landing()` (FUN_00466190), whose ok is the found flag
# and whose point (the vehicle's own when not ok) is the aim; else the stepped
# point, found = its low x byte. Put off when `force` or found. Returns
# {"go", "pt", "found"}.
static func toward_pick(sx: int, sy: int, pt: Vector2i, force: bool, stand: Callable,
		landing: Callable) -> Dictionary:
	sx &= 0xffff
	sy &= 0xffff
	var a := Phys.bearing(Phys.s16(pt.x - sx), Phys.s16(pt.y - sy))
	var q := Phys.move(sx, sy, a, 0x300)
	var found: int
	if int(stand.call(q.x, q.y, 0)) != 0:
		var lp: Dictionary = landing.call()
		found = 1 if bool(lp["ok"]) else 0
		q = lp["pt"]
	else:
		found = q.x & 0xff
	return {"go": force or found != 0, "pt": q, "found": found}


# The passenger's Shift-order get-off (vehicles.md 3.4, 3.7): an order whose
# modifier word carried 0x400 (Shift) — unchained, not a board order — makes its
# passenger dismount when its order queue empties (executor tail 0x432ca8,
# FUN_00466c80(P, 0)): the landing point, then the unload. `getoff` is that
# mark, set by whatever issued the order (Main's `_order_selection`).
func get_off_if_marked(V: Dictionary, P: Dictionary) -> bool:
	if not bool(P.get("getoff", false)):
		return false
	P.erase("getoff")
	var lp := landing_point(V)
	if not bool(lp["ok"]):
		return false
	unload(V, P, lp["pt"])
	return true


# THE WAY INTO CAN'T-GET-THERE (state 10's W2, `0x432ca8..0x432cc5`,
# cant_get_there.md 7.1): before a person enters 0x21, `FUN_00466c80(P, 0)`
# unloads him when `+0x14 & 0x10000000` is set (never set in the shipped game)
# or when his current command record has `rec[1] & 0x40` without `& 0x80` and
# its type is not 0x16 (board). `rec[1]` is written only by `FUN_00435780`,
# and only the human click handler (`0x445046..0x445052`) gives it 0x40 — the
# order carried the vehicle modifier, the same mark `getoff` is — with 0x80
# when the order was not the final packet (`getoff_chained`). `board` is a
# command 0x16 in flight. True = he was put off.
func cgt_unload_first(V, P: Dictionary) -> bool:
	if V == null or not bool(P.get("getoff", false)) or bool(P.get("getoff_chained", false)):
		return false
	if P.has("board"):
		return false                     # type 0x16: the arm is skipped
	return get_off_if_marked(V, P)


# FUN_004ea300(P) — the STAY-ABOARD mark `P[+0x0c] & 0x8000000`, run at the tail
# of every new route (FUN_004e9e80; ours Main._plan_order_route). DECODED
# (vehicles.md 3.3a). Only a person carrying `+0x10 & 0x200` (`boat_ok`: set on a
# HUMAN's order packet while boats exist and Shift is not held, FUN_00444f60
# 0x4450bd) is touched at all; for him the mark is SET iff he is aboard a BOAT
# (`+0x9f` and not `+0x10 & 0x2000000`), not under the thrown physics
# (`+0x0e & 8`), has a route (`+0x63`), and either the boat is NOT parked
# (`!FUN_00465650`, our `available`) or the route's first stored point — waypoint
# 0, or the destination when there are none — has flag 0 (land). Otherwise it is
# CLEARED. `wp0_flag` is that point's flag as the planner left it.
func stay_aboard(P: Dictionary, wp0_flag: int) -> void:
	if not bool(P.get("boat_ok", false)):
		return                                        # 0x4ea30c: untouched
	var mark := false
	var V = get_vehicle(int(P.get("held", 0)))
	if V != null and not bool(type_rec(int(V["sub"]))["air"]) \
			and not bool(P.get("thrown", false)) and int(P.get("route_id", 0)) != 0:
		mark = (not available(V)) or wp0_flag == 0
	if mark:
		P["stay"] = true                             # 0x4ea38e: or [esi+0xc], 0x8000000
	else:
		P.erase("stay")                              # 0x4ea39b: and [esi+0xc], ~0x8000000


# FUN_00436ca0(P): retire every queued command, and clear the stay-aboard mark
# (`+0x0c & 0x8000000`, 0x436ce0) and `boat_ok` (`+0x10 & 0x200`, 0x436ce7).
# `clear_queue` is PersonCommands.clear, injected (Main) so this module needs
# no preload of it; unset, only the queue field and the two marks go.
var clear_queue: Callable = Callable()


func clear_orders(P: Dictionary) -> void:
	if clear_queue.is_valid():
		clear_queue.call(P)
	else:
		P.erase("cmds")
	P.erase("stay")
	P.erase("boat_ok")


# The DISEMBARK arm: i++, the land point is the centre of the land waypoint
# (or the vehicle's landing point if that is not standable), the driver and
# every passenger on the route move on to waypoint i, and everyone on that
# route is unloaded toward the land point; passengers on other routes re-route.
# With the DRIVER carrying the stay-aboard mark (`test byte [edi+0xf], 8` at
# 0x4eb76c) nobody is unloaded: every passenger with the mark has its route
# record released (0x4eb84d..0x4eb892) and its orders cleared (FUN_00436ca0,
# which clears the mark and `boat_ok` too), and the arm returns (0x4eb8ac).
# Unmarked passengers are left exactly as they are.
func _disembark(V: Dictionary, d: Dictionary, i: int) -> void:
	var path: Array = d["path"]
	var c: Vector2i = path[i]
	var land := Vector2i(cell_centre(c.x), cell_centre(c.y))
	if standable(land.x, land.y, 1) != 0:
		var lp := landing_point(V)
		land = lp["pt"]
	var rid := int(d.get("route_id", 0))
	var ni := i + 1
	var riders: Array = []
	for p in V["slots"]:
		if p != null:
			riders.append(p)
	for p in riders:
		if int(p.get("route_id", 0)) == rid:
			p["path_i"] = ni
	if bool(d.get("stay", false)):
		for p in riders:
			if bool(p.get("stay", false)):
				p["ordered"] = false
				p["path"] = []
				p["path_flags"] = []
				p["path_i"] = 0
				p["route_id"] = 0
				clear_orders(p)
		events.append({"kind": "stay_aboard", "vehicle": V, "person": d})
		return
	for p in riders:
		if int(p.get("route_id", 0)) == rid:
			unload(V, p, land)
		elif has_order(p):
			p["reroute"] = true
			_replan(p)


# =============================================================================
# THE ON-FOOT HALF OF FUN_004eadc0 — boarding by route (vehicles.md 3.3)
# =============================================================================
#
# Called by the walker (Main._step_order) each time it is about to choose a
# step. `P` is on foot, with `path`, `path_flags`, `path_i`. Returns
#   "none"     nothing to do — an ordinary land waypoint, keep walking
#   "boarded"  P is aboard a boat now; `path_i` has moved on
#   "reroute"  the boat the route expected is gone or full: plan again
#
# A land waypoint before a vehicle waypoint looks AHEAD: the target is the boat's
# cell, radius 0x240, boarded on arrival; a vehicle waypoint itself likewise.
# Arrival is |pos - target| < radius + 1 on BOTH axes, wrap-aware.
func foot_waypoint(P: Dictionary) -> String:
	var flags: Array = P.get("path_flags", [])
	if flags.is_empty():
		return "none"
	var path: Array = P["path"]
	var i := int(P.get("path_i", 0))
	var n := path.size()
	if i >= n:
		return "none"
	var look := false
	if int(flags[i]) == 0:
		if i + 1 < n and i + 1 < flags.size() and int(flags[i + 1]) == 1:
			look = true
		else:
			return "none"
	var wi := i + 1 if look else i
	var cell: Vector2i = path[wi]
	var tx := cell_centre(cell.x)
	var ty := cell_centre(cell.y)
	if axis_dist(_pos_x(P), tx) >= RADIUS_CONTACT + 1 \
			or axis_dist(_pos_y(P), ty) >= RADIUS_CONTACT + 1:
		# Not there. FUN_004ebab0, every 16 turns: is the boat the route
		# expects still boardable? (0x4ebab0, vehicles.md 14.3: FUN_004663c0, the
		# boardable-boat test the board itself makes.)
		if people != null and (people.turn_count & FOOT_RECHECK_MASK) == 0 \
				and boat_for(P, cell) == 0:
			return "reroute"
		return "none"
	var id := boat_for(P, cell)
	if id == 0 or not board(P, items[id]):
		return "reroute"
	P["path_i"] = wi + 1
	return "boarded"


# =============================================================================
# AIRSHIPS — vehicles.md 4.10 (subtypes 3 and 4, states 2 and 4)
# =============================================================================
#
# An airship reuses the vehicle record, the idle state, boarding, the driver and
# the unload. What is its own: the height it flies at, a straight leg to the
# driver's destination with no planner and no terrain, a slow turn, and a
# drop-off that puts the DRIVER down near the destination.
#
# STATUS (vehicles.md 4.10, 11.2, 11.3): held to the exe by two oracles -
# `airship_height` (FUN_004e8f00) and `airship_step` (FUN_004e89a0: the driven
# step, the collision test FUN_00517e50, the turn incl. its exact half-turn
# sign, the avoidance, the speed <= 1 exit and the driverless berth-gated step).
#  * Cell bit 0x2 (cruise height 560, parking, berth) IS live (vehicles.md
#    13.1): `World.obstacle_flag`, from FUN_0044fad0 / CellObstacle.
#  * FUN_00517e50 (DECODED, vehicles.md 11.3): walk the cell list of the NEW
#    point; the first thing of type 4, not V, with `+0x9f == 0` and
#    `R(sub)+0x15 & 1` (an airship) returns 6. `_airship_on` is that test.
#  * FUN_004eb9a0 0x4eb9f0: `driver[+0x10] & 0x8000000`, the stay mark the
#    command start writes (vehicles.md 15, oracle `airship_dropoff`): a MOVE
#    lands the airship with its driver aboard; only an unmarked order unloads.

# FUN_00466cf0's height: ground + (cell dword & 0x202 ? 560 : 200).
static func air_height_at(ground: int, over_building: bool, rec: Dictionary) -> int:
	return ground + (int(rec["cruise"]) if over_building else int(rec["hover"]))


# FUN_004e8f00's vertical step: toward the target by at most 22 up / 16 down.
static func air_z_step(z: int, target: int, up: int, down: int) -> int:
	if z < target:
		return mini(z + up, target)
	if z > target:
		return maxi(z - down, target)
	return z


# The airship's turn, 0x4e8b09..0x4e8b92: d = bearing - facing (raw, both
# 0..0x7ff); err = |d| folded to 0x800 - |d| past 0x400; the SIGN is that of d
# after the same fold (d -+ 0x800 when |d| > 0x400), so an exact half turn
# (|d| == 0x400) turns the way the raw difference points - where turn_angle's
# `& 0x7ff` always turns positive. step = min(MC[13] turn, err).
static func air_turn(facing: int, bearing: int, rate: int) -> int:
	var d := bearing - facing
	var err := absi(d)
	if err > 0x400:
		err = 0x800 - err
	var sgn := 0
	if d != 0:
		var e := d
		if absi(e) > 0x400:
			e = e + 0x800 if e < 0 else e - 0x800
		sgn = -1 if e < 0 else 1
	return (facing + sgn * mini(rate, err)) & 0x7ff


# The off-bearing test of the speed rule (0x466af2): >= 0x38 -> top / 4.
static func air_off_bearing(facing: int, bearing: int) -> bool:
	return absi(angle_diff(facing, bearing)) >= AIR_SLOW_TURN


# 0x463ac6..0x463b19: p = phase & 0xf, tri = p <= 8 ? p : 16 - p,
# dz = tri * 128 / 256, negated when phase & 0x10.
static func bob_for(phase: int) -> int:
	var p := phase & 0xf
	var tri := p if p <= 8 else 16 - p
	var dz := tri * 128 / 256
	return -dz if (phase & 0x10) != 0 else dz


# The bob runs AFTER the upkeep (0x463aa5 follows the FUN_00463cb0 call), is
# skipped once `+0x94 & 1` (F_DYING, set by the enter of 5/6/8 — so not on the
# turn the upkeep sends the airship to state 6), and is ADDED to z
# (`add word [esi+0x41], di` at 0x463af7; the riders' z at 0x463b19): over 32
# turns it swings the hover 0..+28..0..-28 and back, net zero. The riders are
# drawn from V's z, so they follow. `bob` stays 0 as a draw offset. Held by
# test_balloon_lightning_exe (the whole game's z, turn by turn).
func _bob(V: Dictionary) -> void:
	V["bob"] = 0
	if bool(type_rec(int(V["sub"]))["air"]) and (int(V["flags92"]) & F_DYING) == 0:
		V["z"] = int(V["z"]) + bob_for(int(V["phase"]))


func is_air(V: Dictionary) -> bool:
	return bool(type_rec(int(V["sub"]))["air"])


# Where the driver is flying to: his order's destination cell centre
# (`driver[+0x53]`; an airship rider has no route, `FUN_004e9e80` at 0x4e9eb5).
static func air_target(V: Dictionary, d) -> Vector2i:
	if d == null:
		return Vector2i(int(V["x"]), int(V["y"]))
	var wp = d.get("air_wp", null)
	if wp is Vector2i:
		return Vector2i(cell_centre((wp as Vector2i).x), cell_centre((wp as Vector2i).y))
	return Vector2i(cell_centre(int(d.get("ox", d.get("gx", 0)))),
		cell_centre(int(d.get("oy", d.get("gy", 0)))))


# FUN_004e8f00 (vehicles.md 11.2, held to gamedata/oracle/airship_height.json):
# the height step as a pure function. `h` is FUN_00466cf0: Callable(px, py) -> height.
# Not climbing and moving: the target is the max of 0 and h at the three points
# `pos + k*(2*speed)` along the heading, ACCUMULATED per k (each step
# `(sin*2s)>>16`, `(cos*2s)>>16`); otherwise h(pos). Equal: nothing at all (the
# climb flag is NOT cleared). Else z moves by at most `up`/`down`; if that lands
# it exactly ON the target the climb bit clears, if not 0x8000 asks for another
# step. Returns [z, flags92].
static func air_height_goal(x: int, y: int, speed: int, heading: int,
		flags92: int, h: Callable) -> int:
	if (flags92 & F_CLIMB) != 0 or speed == 0:
		return int(h.call(x, y))
	var t := 0
	var px := x
	var py := y
	for k in range(AIR_LOOKAHEAD):
		var q := Phys.move(px, py, heading, AIR_LOOK_STEP * speed)
		px = q.x
		py = q.y
		t = maxi(t, int(h.call(px, py)))
	return t


static func air_height_step(x: int, y: int, z: int, speed: int, heading: int,
		flags92: int, h: Callable, up := AIR_CLIMB, down := AIR_DESCEND) -> Array:
	var t := air_height_goal(x, y, speed, heading, flags92, h)
	if t == z:
		return [z, flags92]
	var rate := up if t > z else down
	if absi(t - z) <= rate:
		return [t, flags92 & ~F_CLIMB]
	return [z + (rate if t > z else -rate), flags92 | F_DIP]


# FUN_00466cf0 at a point: ground + 200, or + 560 over a building or obstacle.
func _air_h(V: Dictionary, px: int, py: int) -> int:
	var rec := type_rec(int(V["sub"]))
	# `cell dword & 0x202` (0x466d39): a building OR an obstacle.
	var bld: bool = (world.building_at.is_valid()
		and bool(world.building_at.call(cell_of(px), cell_of(py)))) \
		or _obstacle(cell_of(px), cell_of(py))
	return air_height_at(Phys.ground_at(world, px, py), bld, rec)


func air_height_target(V: Dictionary) -> int:
	return air_height_goal(int(V["x"]), int(V["y"]), int(V["speed"]),
		int(V["heading"]), int(V["flags92"]), func(px, py): return _air_h(V, px, py))


func air_height(V: Dictionary) -> void:
	var r := air_height_step(int(V["x"]), int(V["y"]), int(V["z"]), int(V["speed"]),
		int(V["heading"]), int(V["flags92"]), func(px, py): return _air_h(V, px, py))
	V["z"] = r[0]
	V["flags92"] = r[1]


# FUN_00517e50(V, &st) (0x517e50..0x517f05): the cell of `st` is
# `(x >> 9, y >> 9)` (`shr 8; and 0xfe` on both words); its thing list is walked
# from the cell's head word (`0x8a03ea`) along `+0x20`, and the first thing with
# type 4 (`+0x2a`), not V, `+0x9f == 0` (not itself avoiding) and the airship
# bit `R(+0x2b)+0x15 & 1` (`test word [23*sub + 0x5a794d], 1`) answers 6. A boat
# on that cell, or V's own record, is no obstacle. No distance test.
func _airship_on(V: Dictionary, st: Vector2i) -> Variant:
	for id in items:
		var W: Dictionary = items[id]
		if W == V or bool(W.get("dead", false)) or not is_air(W) or int(W["t9f"]) != 0:
			continue
		if cell_of(int(W["x"])) == cell_of(st.x) and cell_of(int(W["y"])) == cell_of(st.y):
			return W
	return null


# FUN_004e89a0 (vehicles.md 4.10, 11.3): step along the heading unless climbing,
# turn the facing toward the bearing at <= 170 a turn, and end with the height
# step. Hitting another airship (one not itself avoiding) still moves that turn;
# it then slows once to 24/32 and flies a FIXED heading - the bearing from the
# other airship to us, +-0x100 by one draw - for the 8 further turns of the
# counter (decremented at the top of the think) without steering.
func air_step(V: Dictionary, height := Callable()) -> void:
	var d = V["slots"][0]
	if int(V["speed"]) > 1:
		if d == null:
			_air_step_driverless(V)
		else:
			_air_step_driven(V, d)
	if height.is_valid():              # oracle hook: FUN_004e8f00 recorded, not run
		height.call()
	else:
		air_height(V)


# 0x4e8e80..0x4e8edf, no driver: one step along +0x5d, taken only when the new
# point passes the berth test FUN_00464f90 (airship arm: no 0x204, bit 0x2
# clear, no other vehicle); otherwise the speed drops to 0. No turn, no
# collision test, no avoidance.
func _air_step_driverless(V: Dictionary) -> void:
	var st := Phys.move(int(V["x"]), int(V["y"]), int(V["heading"]), int(V["speed"]))
	if may_berth(int(V["id"]), Vector2i(cell_of(st.x), cell_of(st.y))):
		V["x"] = st.x
		V["y"] = st.y
	else:
		V["speed"] = 0


func _air_step_driven(V: Dictionary, d) -> void:
	var tgt := air_target(V, d)
	var hit: Variant = null
	var hit_now := false
	if int(V["t9f"]) == 0:
		var brg := Phys.bearing(Phys.s16(tgt.x - int(V["x"])), Phys.s16(tgt.y - int(V["y"])))
		if (int(V["flags92"]) & F_CLIMB) == 0 and int(V["speed"]) > 0:
			var st := Phys.move(int(V["x"]), int(V["y"]), int(V["heading"]), int(V["speed"]))
			hit = _airship_on(V, st)
			if hit != null:
				V["t9f"] = AIR_AVOID_TURNS
				hit_now = true
			V["x"] = st.x              # 0x4ee580: EVEN on a hit
			V["y"] = st.y
		var here_x := cell_of(int(V["x"])) == cell_of(tgt.x)
		var here_y := cell_of(int(V["y"])) == cell_of(tgt.y)
		if not (here_x and here_y):
			V["facing"] = air_turn(int(V["facing"]), brg, AIR_TURN)
			V["heading"] = V["facing"]
	if int(V["t9f"]) != 0:
		if hit_now:
			V["speed"] = int(V["speed"]) * 24 / 32          # signed, truncating
			var a := Phys.bearing(Phys.s16(int(V["x"]) - int(hit["x"])),
				Phys.s16(int(V["y"]) - int(hit["y"])))
			V["t9c"] = (a + (AIR_AVOID_OFF if (rand() & 1) != 0 else -AIR_AVOID_OFF)) & 0x7ff
		var m := Phys.move(int(V["x"]), int(V["y"]), int(V["t9c"]), int(V["speed"]))
		V["x"] = m.x
		V["y"] = m.y
	# 0x4e8d9b..0x4e8e76: the end of the driver branch (speed > 1, a driver),
	# reached after a normal, climbing or avoiding step alike. The reveal is
	# fog_vessel (visibility.md §3): the look-ahead from the driver along his
	# +0x5d, then the r = 5 disc round the VEHICLE, local driver only.
	fog_vessel(V, d)


# FOG OF WAR from a vessel (visibility.md §3; boat 0x4e86b7..0x4e879e, airship
# 0x4e8d9b..0x4e8e76). On EVERY step with a driver — not only on a new cell —
# when fog is on and the DRIVER (`+0x7a`) is the local player's: the look-ahead
# FUN_004e69c0's five points from the DRIVER's position along his `+0x5d`, and
# at the first unexplored one FUN_00450610(2, the VESSEL's cell). Passengers
# themselves reveal nothing: the person physics that reveals for a walker does
# not run for them (People._fog_step skips anyone aboard).
func fog_vessel(V: Dictionary, d) -> int:
	if people == null or d == null:
		return 0
	var fw = people.fog_world
	if fw == null or not bool(fw.fog_on) or int(d.get("owner", -1)) != int(people.local_player):
		return 0
	if not Fog.lookahead(fw, _pos_x(d), _pos_y(d), int(d.get("facing", 0))):
		return 0
	return fw.reveal(2, cell_of(int(V["x"])), cell_of(int(V["y"])))


# THE AIRSHIP STAY MARK, `P[+0x10] & 0x8000000` (vehicles.md 15.1). The
# command start FUN_00432df0 writes it for every command it starts
# (0x432e86..0x432eb4, through `lea ebp, [esi+0x10]` — a base-register write a
# displacement sweep cannot see): set when the command type's flag dword
# `0x5a7dca + 22*type` has 0x4000 (a firewarrior: 0x100000 instead), cleared
# otherwise. Read from the exe's table: 0x4000 on types 3 (MOVE) and 0x16
# (BOARD); 0x100000 on 3, 0x13, 0x15, 0x1c, 0x1d (the attack commands) — so a
# moved driver keeps his seat, an attacking firewarrior too, any other
# attacker gets out.
const AIR_STAY_ANY := [3, 0x16]                    # flag 0x4000
const AIR_STAY_FW := [3, 0x13, 0x15, 0x1c, 0x1d]   # flag 0x100000 (subtype 6)
const CMD_MOVE := 3

static func air_stay_rule(cmd_type: int, subtype: int) -> bool:
	if subtype == Person.M_PERSON_SUPER_WARRIOR:
		return AIR_STAY_FW.has(cmd_type)
	return AIR_STAY_ANY.has(cmd_type)


# The command type the driver's current order stands for, in this sim's terms:
# the head of his command queue; else an attack (`batk`'s record, the clicked
# `acmd`, or a bare `attack` target = 0x1c); else a boarding walk (0x16); else
# the plain MOVE (3) every walker order (Main._order_unit, the AI's command 3)
# is. PORT MAPPING: the engine reads the byte of its own command record.
static func driver_command_type(d: Dictionary) -> int:
	var q = d.get("cmds", [])
	if q is Array and not (q as Array).is_empty() and q[0] is Dictionary:
		return int((q[0] as Dictionary).get("type", CMD_MOVE))
	var b = d.get("batk", null)
	if b is Dictionary:
		return int((b as Dictionary).get("cmd", 0x13))
	var a = d.get("acmd", null)
	if a is Dictionary and d.get("attack", null) != null:
		return int((a as Dictionary).get("type", 0x1c))
	if d.get("attack", null) != null:
		return 0x1c
	if d.has("board"):
		return 0x16
	return CMD_MOVE


static func air_stays(d: Dictionary) -> bool:
	return air_stay_rule(driver_command_type(d), int(d.get("subtype", 0)))


# FUN_004eb9a0(V, driver) (vehicles.md 15.2): only while the driver is moving.
# Within 0x410 of his waypoint (`+0x53`) on both axes:
#   marked (`+0x13 & 8`): the waypoint a berth (FUN_00464f90) -> `V[+0x92] |= 1`
#     (land there); else FUN_00464ae0(V, &P[+0x4f], &P[+0x53], 0) moves the
#     waypoint to the nearest berth round his final point; none -> every live
#     passenger `+0x0c |= 0x10` (the re-think bit). NOBODY is unloaded.
#   unmarked: the DRIVER is unloaded toward his destination (FUN_004659d0, a
#     jump from 200 up); anyone else stays, takes the wheel and goes next.
# The decision as a pure function, held to gamedata/oracle/airship_dropoff.json.
# The window is a SIGNED 16-bit difference (`movsx` both words, `sub`, abs):
# not a torus distance, so a waypoint across the 0x8000 line is never within.
# `berth` = FUN_00464f90's answer, `found` = FUN_00464ae0's (asked only when
# the berth is refused). Returns which arms run.
static func air_dropoff_core(vx: int, vy: int, wx: int, wy: int, marked: bool,
		berth: bool, found: bool) -> Dictionary:
	var within := absi(Phys.fx(wx) - Phys.fx(vx)) < AIR_DROP_WINDOW \
		and absi(Phys.fy(wy) - Phys.fy(vy)) < AIR_DROP_WINDOW
	var r := {"within": within, "berth_test": false, "search": false, "dock": false,
		"rethink": false, "unload": false}
	if not within:
		return r
	if not marked:
		r["unload"] = true
		return r
	r["berth_test"] = true
	if berth:
		r["dock"] = true
		return r
	r["search"] = true
	r["rethink"] = not found
	return r


func air_dropoff(V: Dictionary, d) -> void:
	V["flags92"] = int(V["flags92"]) & ~F_DOCKING
	if d == null:
		return
	var t := air_target(V, d)
	if not bool(air_dropoff_core(int(V["x"]), int(V["y"]), t.x, t.y, false, false, false)["within"]):
		return
	if air_stays(d):
		var wc := Vector2i(cell_of(t.x), cell_of(t.y))
		if may_berth(int(V["id"]), wc):
			V["flags92"] = int(V["flags92"]) | F_DOCKING
			return
		var fd := air_dest(d)
		var b := find_berth(int(V["id"]), cell_of(fd.x), cell_of(fd.y), null, fd)
		if b.is_empty():
			# `+0x0c |= 0x10` on every live passenger: a re-think (vehicles.md
			# 15.2a). No passenger carries `+0x0c & 0x100000` (only states 2
			# and 0x1b set it), so FUN_004d42a0 re-enters each one's default
			# state: IDLE's enter FUN_00432260 does nothing for a passenger
			# with no command, and restarts the current command for one with
			# one (FUN_00432df0) — for the driver the same MOVE, so the flight
			# hovers and this test repeats next turn, which is what returning
			# here does. Its `+0x14 & 0x80` arm (0x432318, put off at a landing
			# point) never runs: nothing in the game sets a person's +0x14 & 0x80
			# (unit-selection.md 5; vehicles.md 15.2a).
			return
		# PORT: the waypoint word `+0x53` is our `air_wp` (air_target reads it).
		d["air_wp"] = b["cell"]
		return
	# Unmarked: FUN_004659d0(V, P, &P[+0x4f]) - the driver is unloaded toward
	# his DESTINATION (+0x4f, his order's point), whatever stands there: no
	# standable test and no landing point (vehicles.md 15.2, oracle
	# airship_dropoff). The leap ends where it lands.
	unload(V, d, air_dest(d))


# The driver's +0x4f as the drop-off reads it: his order's point (the centre of
# its cell, as the berth search's &P[+0x4f] above).
static func air_dest(d: Dictionary) -> Vector2i:
	return Vector2i(cell_centre(int(d.get("ox", d.get("gx", 0)))),
		cell_centre(int(d.get("oy", d.get("gy", 0)))))


# FUN_004641d0, the moving airship (vehicles.md 4.4): the same shape as the
# boat's with the height step and the airship's own step and drop-off.
func _think_moving_air(V: Dictionary) -> void:
	if int(V["t9a"]) > 0:
		V["t9a"] = int(V["t9a"]) - 1
	if int(V["t9f"]) > 0:                  # 0x4641dd: the avoidance clock
		V["t9f"] = int(V["t9f"]) - 1
	_step_again(V)
	var d = promote_driver(V)
	var ds := driver_speed(d)
	if ds == 0 and int(V["speed"]) < 2:
		var cx := cell_of(int(V["x"]))
		var cy := cell_of(int(V["y"]))
		if (int(V["x"]) & 0x1ff) == 0x100 and (int(V["y"]) & 0x1ff) == 0x100 \
				and can_rest(V, cx, cy):
			V["speed"] = 0
			enter_state(V, int(type_rec(int(V["sub"]))["moving"]) - 2)
		else:
			slide_to_rest(V, SLIDE_SPEED)
	else:
		var rec := type_rec(int(V["sub"]))
		var mc := move_class(int(rec["mc"]))
		var slow := false
		if d != null and ds != 0:
			var t := air_target(V, d)
			var brg := Phys.bearing(Phys.s16(t.x - int(V["x"])), Phys.s16(t.y - int(V["y"])))
			slow = air_off_bearing(int(V["facing"]), brg)
		V["speed"] = speed_next(int(V["speed"]), ds, int(mc["top"]), int(mc["lo"]),
			int(V["t9f"]) != 0, slow)
		air_step(V)
		air_dropoff(V, d)
		air_finish(V, d)
	reseat(V)


# A MOVE given to someone aboard is finished when the VEHICLE is within 0x161 of
# the destination (`FUN_004336c0`, vehicles.md 3.7; an airship rider has no
# route, so this is the only end an order over the sea has). The driver and
# everyone aboard with the same destination stop wanting to go, the airship
# slows and parks where it is.
func air_finish(V: Dictionary, d) -> void:
	if d == null or int(d.get("veh", 0)) != int(V["id"]) or not has_order(d):
		return
	var t := air_target(V, d)
	if axis_dist(int(V["x"]), t.x) >= REACH_FINISH or axis_dist(int(V["y"]), t.y) >= REACH_FINISH:
		return
	for p in (V["slots"] as Array).duplicate():
		if p != null and has_order(p) and int(p.get("ox", -1)) == int(d.get("ox", -2)) \
				and int(p.get("oy", -1)) == int(d.get("oy", -2)):
			p["ordered"] = false
			get_off_if_marked(V, p)
	events.append({"kind": "arrived", "vehicle": V, "person": d})


# =============================================================================
# STEP 6 — DAMAGE, KNOCK-BACK AND DEATH (vehicles.md 5)
# =============================================================================

# FUN_00466f00(V, attacker, n): the ONLY routine that hurts a vehicle. Refused
# under the no-damage cheat and for the attacker's own vehicles. `health` is a
# WORD (s16): it can go negative, and zero is a state of its own (upkeep).
func damage(V: Dictionary, attacker: int, n: int) -> bool:
	if no_damage or int(V["owner"]) == attacker:
		return false
	V["health"] = Phys.s16(int(V["health"]) - n)
	return true


# FUN_00466630(cell) / FUN_004666a0(cell) (0x466630, 0x4666a0): the first
# AIRSHIP (`R(sub)+0x15 & 1`) / the first vehicle of any kind on a cell. The
# per-turn tally gates them (`[0x89bc82]` counts airships, `[0x89bc7e]` boats,
# 0x4ed007 / 0x4ed027); with none of the kind alive the list is not walked,
# which is the same answer. Returns the record or null.
func first_airship_at(cx: int, cy: int) -> Variant:
	for V in at_cell(cx, cy):
		if is_air(V):
			return V
	return null


func first_vehicle_at(cx: int, cy: int) -> Variant:
	var l := at_cell(cx, cy)
	return l[0] if not l.is_empty() else null


# The vehicles standing on a cell, newest (highest id) first.
func at_cell(cx: int, cy: int) -> Array:
	var out: Array = []
	for id in items:
		var V: Dictionary = items[id]
		if bool(V.get("dead", false)):
			continue
		if cell_of(int(V["x"])) == cx and cell_of(int(V["y"])) == cy:
			out.append(V)
	out.sort_custom(func(a, b): return int(a["id"]) > int(b["id"]))
	return out


# Per VISIT of the shockwave's ring walker to the vehicle's cell
# (0x50b8c8..0x50ba05): 50 damage, then — unless shielded — the knock: no friend
# test for a vehicle, `+0x0c |= 0x2000|0x80000`, the fresh-hit bit on the first
# turn only, a lateral impulse AWAY from the strike and `vz += 98*(R-d)/R`.
# `sw` is a Shockwave record {x, y, owner, R, up, lateral}; `first` its turn 1.
func hit_by_shockwave(V: Dictionary, sw: Dictionary, first: bool) -> void:
	damage(V, int(sw["owner"]), BLAST_DAMAGE)
	if bool(V.get("shielded", false)):                  # +0x14 & 0x8000
		return
	V["f0c"] = int(V.get("f0c", 0)) | F0C_PUSHED | F0C_THROWN
	if first:
		V["fresh"] = true
	var dxu := Phys.s16(int(sw["x"]) - int(V["x"]))
	var dyu := Phys.s16(int(sw["y"]) - int(V["y"]))
	var ang := (Phys.bearing(dxu, dyu) + 0x400) & 0x7ff
	var R := int(sw["R"])
	var d := clampi(dist(int(V["x"]), int(V["y"]), int(sw["x"]), int(sw["y"])), 0, R)
	var v := Phys.impulse(world, int(V["x"]), int(V["y"]),
		int(sw["lateral"]) * (R - d) / R, ang)
	V["vx"] = Phys.s16(int(V.get("vx", 0)) + v.x)
	V["vy"] = Phys.s16(int(V.get("vy", 0)) + v.y)
	V["vz"] = Phys.s16(int(V.get("vz", 0)) + int(sw["up"]) * (R - d) / R)


# Blast's inner one-cell effect FUN_0050b340 (0x50b48d..0x50b565): the same
# knock with NO damage call.
func knock_only(V: Dictionary, sw: Dictionary, first: bool) -> void:
	var n := no_damage
	no_damage = true
	hit_by_shockwave(V, sw, first)
	no_damage = n


func _on_solid(V: Dictionary) -> bool:
	return (int(world.terrain_class_flags(cell_of(int(V["x"])), cell_of(int(V["y"]))))
		& PopWorld.CLASS_SOLID) != 0


func _over_building(x: int, y: int) -> bool:
	var f = world.get("building_at")
	return (f is Callable and (f as Callable).is_valid()
		and bool((f as Callable).call(cell_of(x), cell_of(y)))) \
		or _obstacle(cell_of(x), cell_of(y))


# FUN_004ebec0 — the prologue of every vehicle think (5.6, held to the
# `vehicle_knock` oracle). Velocity (vx, vy, vz), spin (+0x61), the fresh-hit
# bit and the glue (+0x92 & 0x40000) live on the record; see the fixture for
# the per-turn trace this reproduces.
func knock_turn(V: Dictionary) -> void:
	var f0c := int(V.get("f0c", 0))
	if (f0c & F0C_HELD) != 0:
		return
	var vx := int(V.get("vx", 0))
	var vy := int(V.get("vy", 0))
	var vz := int(V.get("vz", 0))
	var spin := int(V.get("spin", 0))
	if vx == 0 and vy == 0 and vz == 0 and spin == 0:
		return
	var rec := type_rec(int(V["sub"]))
	var mc := move_class(int(rec["mc"]))
	var air: bool = bool(rec["air"])
	var kbh := int(mc["kb_h"])
	var kbv := int(mc["kb_v"])
	var fl := int(V["flags92"])
	var px := int(V["x"])
	var py := int(V["y"])
	var pz := int(V["z"])
	if bool(V.get("fresh", false)):
		V["fresh"] = false
		var m := maxi(absi(vx), absi(vy))
		var s := (m * KNOCK_SPIN_MUL) / kbh + (rand() % KNOCK_SPIN_RNG)  # unsigned rng
		spin = -s if (s & 1) != 0 else s
		if vz >= KNOCK_GLUE_VZ:
			fl &= ~F_GLUED
		else:
			fl |= F_GLUED
	V["facing"] = (int(V["facing"]) + spin) & 0x7ff
	spin = (spin * KNOCK_SPIN_DECAY) / 32                  # toward zero
	var pitch := int(V["pitch"])
	var glued := (fl & F_GLUED) != 0
	if air:
		if spin != 0:
			V["still"] = false
			if absi(spin) > PITCH_SPIN:
				var q := spin / 4
				pitch = PITCH_MAX if q < 0 or q > PITCH_MAX else q   # `jbe` is unsigned
			else:
				pitch = 0
		else:
			V["still"] = true
	elif glued:
		var sl := Phys.slope_push(world, px, py)
		vx += sl.x
		vy += sl.y
	vx = clampi(vx, -kbh, kbh)
	vy = clampi(vy, -kbh, kbh)
	vz = clampi(vz, -kbv, kbv)
	px = (px + vx) & 0xffff
	py = (py + vy) & 0xffff
	pz = Phys.s16(pz + vz)
	vz = Phys.s16(vz - int(mc["gravity"]))                  # AFTER the move
	if (f0c & 2) == 0:
		var g0 := Phys.ground_at(world, px, py)
		if pz < g0:
			pz = g0
	V["x"] = px                                              # FUN_004ee580: relink
	V["y"] = py
	V["z"] = pz
	var g := Phys.ground_at(world, px, py)
	var solid: bool = (int(world.terrain_class_flags(cell_of(px), cell_of(py)))
		& PopWorld.CLASS_SOLID) != 0
	var bump := false
	var fr := 0
	if not air:
		var landed := false
		if vz != 0 and pz <= g:
			landed = true
			pz = g
			vz = 0
		if pz <= g:
			if solid:
				spin = (spin * KNOCK_LAND_SPIN) / 32
				fr = int(mc["fric_land"])
			else:
				fr = int(mc["fric_water"])
		else:
			fr = KNOCK_AIR_FRICTION
		if glued:
			pz = g
		if pz <= g and vx != 0 and vy != 0 and not landed \
				and (int(V["phase"]) & 1) == 0:
			bump = true
	else:
		var floor_z := air_height_at(g, _over_building(px, py), rec)
		if absi(vz) >= BOUNCE_VZ:
			if pz <= g and vz < 0:
				bump = true
				vz = -((vz * BOUNCE_NUM) / 32)
		elif pz <= floor_z:
			vz = 0
		fr = AIRSHIP_FRICTION
	V["z"] = pz
	if bump:
		events.append({"kind": "fx", "type": 7, "sub": 3 if solid else 0x41,
			"x": px, "y": py})
	vx = vx - (signi(vx) * fr if absi(vx) >= fr else vx)
	vy = vy - (signi(vy) * fr if absi(vy) >= fr else vy)
	V["vx"] = vx
	V["vy"] = vy
	V["vz"] = vz
	V["spin"] = spin
	V["pitch"] = pitch
	# 0x4ec35b..0x4ec375, the whole tail: `+0x0c |= 4`, `+0x92 |= 0x8000 | 0x4000`.
	# The knock never touches the seats (no `+0x7a` / `+0x9e` read in
	# 0x4ebec0..0x4ec382). The riders follow through the 0x8000 chain: the
	# state think's `_step_again` sees the bit, makes the extra step and sets
	# `+0x92 |= 2`, and the idle / moving think re-seats on that (vehicles.md
	# 5.6, 11.2). Every state that has passengers runs that chain.
	V["flags92"] = fl | F_DIP | F_RECHECK
	V["f0c"] = f0c | F0C_MOVED


# FUN_00463cb0 — health is also the IDLE CLOCK (5.1).
func upkeep(V: Dictionary, parked := -1) -> void:
	var h := int(V["health"])
	if h == 0:
		return                       # exactly 0 is immortal (5.7.4): no decrement, no refill
	h = Phys.s16(h - 1)
	V["health"] = h
	var rec := type_rec(int(V["sub"]))
	var f0c := int(V.get("f0c", 0))
	# Every state change below is refused under `+0x0c & 0x100000` (12.2).
	var locked := (f0c & F0C_NO_BEACH) != 0
	if h < 1:
		# The 0x400000 mark is written BEFORE the lock test (the fixture pins it).
		if int(V["state"]) == STATE_BEACHED:
			V["flags92"] = int(V["flags92"]) | F_BEACHED_END
		if not locked:
			# Below zero this re-enters the dying state every turn (5.7.4).
			enter_state(V, STATE_DYING_AIRSHIP if bool(rec["air"]) else STATE_DYING_BOAT)
		return
	if int(V["speed"]) != 0 or int(V["count"]) != 0:
		V["health"] = int(rec["life"])             # in use: back to full
	if (int(V["flags92"]) & F_CRASH) != 0:
		return
	var knocked := (f0c & (F0C_PUSHED | F0C_MOVED)) != 0
	if (int(V["phase"]) & 0x3f) == 0 or knocked:
		V["flags92"] = int(V["flags92"]) | F_RECHECK
	# An empty vehicle that is not parked validly goes to state 7, drifts to a berth.
	if (int(V["flags92"]) & F_RECHECK) != 0 and not locked \
			and int(V["state"]) != STATE_DRIFT and int(V["state"]) != STATE_BEACHED \
			and int(V["count"]) == 0:
		var ok: bool = available(V) if parked < 0 else parked != 0
		if not ok:
			enter_state(V, STATE_DRIFT)
	if (knocked or (int(V["phase"]) & 0xf) == 0) \
			and not bool(rec["air"]) and int(V["state"]) != STATE_BEACHED \
			and _on_solid(V) and not locked:
		enter_state(V, STATE_BEACHED)


# State 7 (FUN_00464480, vehicles.md 12.1): an EMPTY vehicle drifts to a berth.
# Held to gamedata/oracle/vehicle_drift.json through `drift_turn`, whose hooks
# are the case's scripted answers: extra() the 0x8000 chain's step, berth()
# the search (a Vector2i, or null), block(st) the passability of a step (0 =
# clear), parked() FUN_00465650, idle() the move to state 1/2.
func _think_drift(V: Dictionary) -> void:
	var air := is_air(V)
	drift_turn(V, {
		"extra": Callable(),
		"berth": func():
			var cx := cell_of(int(V["x"]))
			var cy := cell_of(int(V["y"]))
			if air:
				var c := find_rest_cell(V, cx, cy)
				return null if c.x < 0 else Vector2i(cell_centre(c.x), cell_centre(c.y))
			var b := find_berth(int(V["id"]), cx, cy)
			return null if b.is_empty() else b["pt"],
		"block": func(st: Vector2i) -> int:
			if air:
				return 0 if _airship_on(V, st) == null else 1
			return collide(V, st.x, st.y),
		"parked": func() -> bool: return available(V),
		"idle": func(): enter_state(V, int(type_rec(int(V["sub"]))["idle"])),
	})


func drift_turn(V: Dictionary, h: Dictionary) -> void:
	_step_again(V, h["extra"])
	if int(V["t9a"]) != 0:
		V["t9a"] = Phys.s16(int(V["t9a"]) - 1)
	var idle := int(V["count"]) != 0                  # anyone aboard -> idle
	if not idle:
		match int(V["dsub"]):
			0:
				var pt = h["berth"].call()
				if pt != null:
					V["t9a"] = DRIFT_TURNS_FOUND
					V["p4f"] = pt
				else:
					V["t9a"] = DRIFT_TURNS_NONE
					V["p4f"] = Phys.move(int(V["x"]), int(V["y"]), rand() & 0x7ff, DRIFT_RANGE)
				V["flags92"] = int(V["flags92"]) & ~F_RECHECK
				V["dsub"] = 1
				V["f0c"] = int(V.get("f0c", 0)) | F0C_DRIFT_FRESH
			1:
				if (int(V.get("f0c", 0)) & F0C_DRIFT_FRESH) != 0:
					V["speed"] = DRIFT_SPEED
					V["f0c"] = int(V["f0c"]) & ~F0C_DRIFT_FRESH
				V["t9a"] = Phys.s16(int(V["t9a"]) - 1)
				if int(V["t9a"]) <= 0:
					V["dsub"] = 0
					V["f0c"] = int(V["f0c"]) | F0C_DRIFT_FRESH
				else:
					var tg: Vector2i = V["p4f"]
					# The HEADING only (+0x5d); the facing is never turned.
					V["heading"] = Phys.bearing(Phys.s16(tg.x - int(V["x"])),
						Phys.s16(tg.y - int(V["y"])))
					var st := Phys.move(int(V["x"]), int(V["y"]), int(V["heading"]),
						int(V["speed"]))
					if int(h["block"].call(st)) == 0:
						V["x"] = st.x
						V["y"] = st.y
					# PLAIN s16 differences, NOT wrapped (12.1).
					if bool(h["parked"].call()) \
							and absi(Phys.fx(tg.x) - Phys.fx(int(V["x"]))) < DRIFT_PARK_WINDOW \
							and absi(Phys.fy(tg.y) - Phys.fy(int(V["y"]))) < DRIFT_PARK_WINDOW:
						idle = true
			_:
				pass
	if idle and (int(V.get("f0c", 0)) & F0C_NO_BEACH) == 0:
		h["idle"].call()


# Everyone aboard off toward the landing point (0x463560..0x46359d), their
# orders cleared; with no point found they are put down on the spot.
func _unload_everyone(V: Dictionary) -> void:
	var lp := landing_point(V)
	for i in range(int(type_rec(int(V["sub"]))["cap"])):
		var P = driver(V)
		if P == null:
			break
		P["ordered"] = false
		P["path"] = []
		P["path_flags"] = []
		P["route_id"] = 0
		P["path_i"] = 0
		unload(V, P, lp["pt"])


# FUN_00464710 — the enter of state 8 (vehicles.md 12.6, held to
# gamedata/oracle/vehicle_beach_enter.json): speed 0, everyone off, DYING;
# health = 160 + (rng & 127) (one draw) and, ONLY if the roll is 0, a second
# draw: odd -> +1, even -> -1; the roll is masked to 11 bits.
func _enter_beached(V: Dictionary) -> void:
	V["speed"] = 0
	_unload_everyone(V)
	V["flags92"] = int(V["flags92"]) | F_DYING
	V["health"] = BEACH_HEALTH + (rand() & BEACH_HEALTH_MASK)
	if int(V["roll"]) == 0:
		V["roll"] = 1 if (rand() & 1) != 0 else -1
	V["roll"] = int(V["roll"]) & 0x7ff


# FUN_004648a0 — state 8's think (12.6): capsize toward 90 degrees; refloated
# -> idle. The z clamp runs only when the knock moved it this turn
# (`+0x0c & 4`); the roll is NOT reset on refloat; the idle entry is refused
# under `+0x0c & 0x100000`.
func _think_beached(V: Dictionary) -> void:
	V["still"] = false                                  # +0x35 &= ~0x20
	if (int(V.get("f0c", 0)) & F0C_MOVED) != 0:
		var g := Phys.ground_at(world, int(V["x"]), int(V["y"]))
		if int(V["z"]) < g:
			V["z"] = g
	if not _on_solid(V):
		if (int(V.get("f0c", 0)) & F0C_NO_BEACH) == 0:
			enter_state(V, int(type_rec(int(V["sub"]))["idle"]))
		return
	var r := int(V["roll"]) & 0x7ff
	if r >= 1 and r <= 0x1ff:
		r += BEACH_ROLL_STEP
	elif r >= 0x601 and r <= 0x7ff:
		r -= BEACH_ROLL_STEP
	V["roll"] = r & 0x7ff


# State 5 (0x4638e6): sink in water, break up on land.
func _think_dying_boat(V: Dictionary) -> void:
	if not world.land_at(int(V["x"]), int(V["y"])):
		if int(V["pitch"]) < SINK_PITCH_MAX:
			V["pitch"] = int(V["pitch"]) + SINK_STEP
		V["z"] = int(V["z"]) - SINK_STEP
		if int(V["z"]) <= SINK_GONE_Z:
			events.append({"kind": "sunk", "vehicle": V})
			destroy(V)
	else:
		break_up(V, SND_BOAT_BREAK)


# State 6 (0x4639c8): rise 80 a turn, pop at 1024.
func _think_dying_air(V: Dictionary) -> void:
	V["z"] = int(V["z"]) + RISE_STEP
	if int(V["z"]) >= RISE_POP_Z:
		break_up(V, SND_BALLOON_BREAK)


# State 9 (0x4649b0): UNREACHABLE — nothing puts a vehicle into it (5.4).
func _think_crash(V: Dictionary) -> void:
	if not is_air(V):
		V["roll"] = (int(V["roll"]) + 0xcc) & 0x7ff
		V["pitch"] = (int(V["pitch"]) + 0x99) & 0x7ff
	if int(V["z"]) <= Phys.ground_at(world, int(V["x"]), int(V["y"])):
		V["t9a"] = 0
	V["t9a"] = int(V["t9a"]) - 1
	if int(V["t9a"]) < 1:
		break_up(V, SND_BALLOON_BREAK if is_air(V) else SND_BOAT_BREAK)


# BREAK_UP (5.4): one flying piece per model face (Main spawns them from the
# event, FUN_00407860), a Blast shockwave with the building-shatter numbers
# (+0x7d = 0), the sound, and the vehicle is gone.
func break_up(V: Dictionary, snd: int) -> void:
	# `spin` (FUN_00407860's flag): 1 exactly when a BEACHED boat's health ran out
	# (+0x92 & 0x400000, 12.8); a boat that sinks or an airship never spins.
	events.append({"kind": "break_up", "vehicle": V, "sound": snd,
		"x": int(V["x"]), "y": int(V["y"]), "z": int(V["z"]),
		"spin": (int(V["flags92"]) & F_BEACHED_END) != 0})
	if shockwave != null:
		shockwave.spawn(int(V["x"]), int(V["y"]), int(V["owner"]), false)
	destroy(V)


# =============================================================================
# CENSUS — what the harness and the HUD ask
# =============================================================================
func describe(V: Dictionary) -> String:
	return "vehicle#%d sub=%d state=%d pos=(%d,%d) cell=(%d,%d) speed=%d facing=%d heading=%d count=%d owner=%d flags92=%x health=%d" % [
		int(V["id"]), int(V["sub"]), int(V["state"]), int(V["x"]), int(V["y"]),
		cell_of(int(V["x"])), cell_of(int(V["y"])), int(V["speed"]),
		int(V["facing"]), int(V["heading"]), int(V["count"]), int(V["owner"]),
		int(V["flags92"]), int(V["health"])]


# --vehicle-report: one VEHICLE_LEAVE line per passenger leaving a vehicle
# (a print only; the sim never reads it).
var trace_leave := false
func _trace_leave(V: Dictionary, P: Dictionary, why: String) -> void:
	if trace_leave:
		print("VEHICLE_LEAVE vehicle#%d why=%s left=%d person=%d sub=%d owner=%d state=%d cmd=%s turn=%d" % [
			int(V["id"]), why, int(V["count"]), int(P.get("thing", 0)), int(P.get("subtype", 0)),
			int(P.get("owner", -1)), int(P.get("state", 0)), str(P.get("cmd", P.get("order", ""))), turn_count])
