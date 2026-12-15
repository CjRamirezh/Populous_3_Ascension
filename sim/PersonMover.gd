extends RefCounted
#
# THE GENERIC PERSON MOVER — FUN_004e6d00's walking half, the routine that runs
# every turn for every person (0x4d32d6, before the state switch) and is the
# only thing that actually moves a free-positioned man. The state handlers only
# write targets and flags; this steers, steps, refuses, sidesteps. Decoded in
# docs/engine/decodes/mover.md §1 and held CASE FOR CASE to the engine's own
# execution by tests/run_tests.gd `test_oracle_mv_walk` (gamedata/oracle/
# mv_walk.json, 4000 cases; python twin: tools/mover_model.py).
#
# Lifted out of sim/Wild.gd (the wild man was its first user; its step test,
# sidestep and counters are oracles `wild_block` / `a_sidestep`) so that the
# stunned run, a formation member and a dancer can use the same law. Wild keeps
# thin forwards; everything is exactly the pseudo-code in the doc:
#
#   STEER    +0x5d (facing "facing") turns toward the wanted heading: angle
#            mode (flag 0x80) takes +0x57 as the heading ("panic_dir"), point
#            mode steers at the point ("dest"); the divisor +0x7e ("hop")
#            closes 1/n of the gap per turn and is NOT masked; 0x200000 snaps;
#            otherwise at most 256 a turn (a turn that was clamped keeps 0x1000
#            and never sidesteps).
#   ARRIVE   0x200 (point mode): within 0x438 and speed^2 > d^2 the speed THIS
#            turn is isqrt(d^2) — handed to the slope impulse, which scales it,
#            so a clamped arrival lands 1/16 PAST the point.
#   STEP     slope impulse, clamp +-192, the step test (FUN_005178d0), and on a
#            refusal the SIDESTEP fan (FUN_004e9720); nothing found and his own
#            half-cell impassable -> the slide flag 0x80000 (FUN_004e7880).
#   CLOCK    FUN_004e9950: +0x65 ("unblocked") counts unblocked turns, +0x61
#            ("side_t") times a sidestep, and in POINT mode a sidestep raises
#            the re-route request 0x80000000 every 32 turns.
#
# A person is the sim's record (see Wild.gd's header for the key map); the
# fields this reads: flags, phase, facing, panic_dir, dest, speed, hop, px/py,
# side_t, unblocked, blocked, subtype, flags2; it writes flags, facing, drawn,
# side_t, unblocked, blocked, px/py.

const BlizzardChill = preload("res://sim/BlizzardSpell.gd")   # OURS: the chill slow
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const PassThrough = preload("res://sim/PassThrough.gd")

const F_ANGLE := Person.FLAG_STEER_HEADING     # 0x80: +0x57 is an ANGLE (else a point)
const F_ARRIVE := 0x200                        # the point-mode arrival clamp
const F_SIDESTEP := 0x800                      # a sidestep is running: no steering
const F_STEER := 0x1000                        # the facing is still turning to +0x57
const F_DRAWN_FLIP := 0x8000                   # drawn facing is +0x400 from the facing
const F_HELD := 0x4000                         # the mover does nothing
const F_NODRAW := 0x20                         # +0x26 is not rewritten
const F_SLIDE := 0x80000                       # under physics (thrown / sliding)
const F_SNAP := 0x200000                       # the facing snaps to +0x57
const F_FOOT_ESCAPE := 0x20000000              # standing in a footprint: walk out
const F_REROUTE := 0x80000000                  # the re-route request — consumed by `consume_reroute` (FUN_004d42a0's tail, top of the NEXT turn), mover.md §1.4 / B-MV7

const MC_TURN := 256                           # movclass +0x00: turn per game turn
const MC_CLAMP := 192                          # movclass +0x08: per-axis speed clamp
const MC_SPEED := 40                           # movclass +0x04 (the thrown slide's base)
const SIDESTEP_STEP := 0xaa                    # 30 degrees, the literal at 0x4e97d1
const SIDESTEP_TRIES := 11                     # 0x4e98fc
const ARRIVE_BOX := 0x438                      # FUN_004e7a10(.., 0x38, .., 0x400)

var world = null
var buildings = null
# WEAK: People owns its movers (wild.mover, the formation/idle/celebration
# walkers), so a strong back-reference made a cycle and RefCounted never freed
# a People or anything it held — every level load and every test fixture
# leaked its whole population (2026-11-18, the suite peaked at 13 GB). A
# non-Object (a test's stand-in Dictionary) is still held strongly.
var _people_w: WeakRef = null
var _people_s = null
var people:
	get: return _people_w.get_ref() if _people_w != null else _people_s
	set(v):
		if v is Object:
			_people_w = weakref(v)
			_people_s = null
		else:
			_people_w = null
			_people_s = v
# (hx, hy) -> mask A bit; unset, Phys.passable_at, which already reads mask A
# at the engine point's HALF-cell (0x422bd0; EnginePhysics.mask_a_bit).
var half_passable: Callable = Callable()
# (cx, cy) -> bool: cell flag 0x4 (the level's no-go map, 0x484da9). Unset: none.
var no_go: Callable = Callable()
# (cx, cy) -> terrain class. Unset: world.terrain_class. (The oracle test stages
# the classes it needs without sculpting a world.)
var class_at: Callable = Callable()
# A slid person got control back (FUN_004e9160): unless locked he re-enters his
# default state. People installs it (Wild's idle for a wild man).
var h_settled: Callable = Callable()

# FUN_004e9e80, the route request (pathfinding.md "Before the planner"): (p,
# dest: Vector2i) -> void. It plans only for a walker with the plan bit
# (`+0x0c & 0x2000000`: state 10 under a planning command - the construction
# crew's command 6) and does nothing for every other walk; the bit is Main's to
# judge, so the whole routine is the callable. Unset: nothing plans.
var route_request: Callable = Callable()

# The last impulse (post-clamp) — read by the oracle test.
var last_v := Vector2i.ZERO


# THE RE-ROUTE REQUEST'S CONSUMER — the tail of FUN_004d42a0, the person-think
# prologue (0x4d436d..0x4d4388), run at the TOP of the person's turn, before the
# mover (mover.md 1.4, B-MV7, oracle d1_reroute 2,400 cases):
#     if flags & 0x80000000:
#         flags &= 0x7fffffff                 ; consumed, whatever happens next
#         if !(flags & 0x80):                 ; POINT mode only
#             route_to(P)                     ; FUN_004e9d80(P, &P[+0x4f])
# `route_to` is FUN_004ec3f0 (a no-op for a walker) + FUN_004e9e80 (the route
# request, above) + `+0x57 = +0x53 ; flags |= 0x1000 ; flags &= ~0x80`: the
# straight steer is re-asserted at the (possibly moved) goal. Our `dest` is
# +0x4f, +0x53 and +0x57 in one: a request that plans nothing leaves it as it
# was, which is the engine's no-op for a straight steer with no route.
# Returns true when a route was requested.
func consume_reroute(p: Dictionary) -> bool:
	var f := int(p["flags"])
	if (f & F_REROUTE) == 0:
		return false
	p["flags"] = f & ~F_REROUTE
	if (f & F_ANGLE) != 0:
		return false
	route_to(p)
	return true


func route_to(p: Dictionary) -> void:
	# A walker whose goal +0x4f is apart from the point he steers at (an ordered
	# walk stepping waypoints, sim/EngineWalk.gd) is re-planned to the GOAL; the
	# request's no-plan tail puts +0x53 = +0x4f, and a found route overwrites it
	# with its first waypoint (FUN_004e9e80, then `+0x57 = +0x53`).
	if p.get("ew_goal") is Vector2i:
		p["dest"] = p["ew_goal"]
	if route_request.is_valid() and p.get("dest") is Vector2i:
		route_request.call(p, p["dest"])
	p["flags"] = (int(p["flags"]) | F_STEER) & ~F_ANGLE


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# =============================================================================
# SMALL PURE PIECES (Wild's statics forward here)
# =============================================================================

# FUN_005178d0 on a person (`+0x10 & 0x10007` clear): 0 he may step, else the
# engine's reason — 1 a footprint, 2 cell flag 4 or (a wild man only) a coast
# class without the berth flag, 3 the half-cell passability bit clear, 4 no land
# at the point (a swimmer, `+0x10` bits 0x800000 AND 0x1000000, instead: 4 on a
# class with the open-water bit, else 0).
static func step_code_facts(subtype: int, f10: int, f0c: int, footprint: bool,
		flag4: bool, cls: int, berth: bool, half_ok: bool, land: bool) -> int:
	if footprint:
		return 0 if (f0c & F_FOOT_ESCAPE) != 0 else 1   # 0x517afd: the exemption returns 0
	if flag4:
		return 2
	var flags: int = int(PopWorld.CLASS_FLAGS[cls & 15])
	if subtype == Person.M_PERSON_WILD and (flags & 0x3c) != 0 and not berth:
		return 2
	if not half_ok:
		return 3
	if (f10 & 0x800000) != 0 and (f10 & 0x1000000) != 0:
		return 4 if (flags & PopWorld.CLASS_WATER) != 0 else 0
	return 0 if land else 4


# FUN_004e7880 (oracle wild_stranded): is a mover of movement class `cls` stranded
# where he stands? Class flag (+0x18) & 8 clear (every class but 11): iff his own
# point's half-cell bit in mask A is CLEAR (`bit_set` false). Class 11 (flag
# set): iff its +0x10 word (24) is below the altitude under him.
static func stranded(cls: int, bit_set: bool, alt: int) -> bool:
	if cls == 11:
		return 24 < alt
	return not bit_set


# 0x450450: squared distance between two points, each axis an s16 delta folded
# over the wrap (|d| > 0x8000 -> 0x10000 - |d|).
static func dist2(a: Vector2i, b: Vector2i) -> int:
	var dx: int = absi(_s16(b.x) - _s16(a.x))
	var dy: int = absi(_s16(b.y) - _s16(a.y))
	if dx > 0x8000:
		dx = 0x10000 - dx
	if dy > 0x8000:
		dy = 0x10000 - dy
	return dx * dx + dy * dy


# FUN_004e7a10's per-axis distance: the s16 difference folded with `0xffff - |d|`
# (ONE SHORT of the wrap — unobservable in play, mover.md (**); recorded so
# nobody "fixes" it).
# `o`: the file origin on that axis (EnginePhysics.file_origin); a caller that
# passes none reads the words in our own frame.
static func fold_7a10(a: int, b: int, o := 0) -> int:
	var d: int = absi(_s16(a - o) - _s16(b - o))
	if d > 0x7fff:
		d = 0xffff - d
	return d


# FUN_0040a460(building, pos): where a person standing inside a footprint walks
# first. `a` and `b` are the shape's two side markers (+6/+7 and +4/+5,
# Buildings.side_markers). The NEARER one (a tie goes to `b`) is the start; step
# 0x40 units at a time toward the other while that gets strictly nearer to the
# person; the answer is the last improving point pushed 0x20 along the b -> a
# line (whichever marker was nearer — decoded as written, 0x40a61f..0x40a688).
static func near_side_point(a: Vector2i, b: Vector2i, pos: Vector2i) -> Vector2i:
	var da := dist2(pos, a)
	var db := dist2(pos, b)
	var near: Vector2i
	var far: Vector2i
	var d: int
	if db > da:
		near = a
		far = b
		d = da
	else:
		near = b
		far = a
		d = db
	var ang: int = Phys.bearing(_s16(far.x - near.x), _s16(far.y - near.y))
	var cur := near
	var prev := near
	while true:
		prev = cur
		cur = Phys.move(cur.x, cur.y, ang, 0x40)
		var nd := dist2(pos, cur)
		var was := d
		d = nd
		if not (nd < was):
			break
	var ang2: int = Phys.bearing(_s16(a.x - b.x), _s16(a.y - b.y))
	return Phys.move(prev.x, prev.y, ang2, 0x20)


# The short way round 0x800 from `face` to `want`: [magnitude (<= 0x400), sign].
static func turn_of(want: int, face: int) -> Vector2i:
	var d: int = want - face
	var mag: int = absi(d)
	if mag > 0x400:
		mag = 0x800 - mag
	var sgn := 0
	if d != 0:
		if absi(d) > 0x400:
			d = d + 0x800 if d < 0 else d - 0x800
		sgn = -1 if d < 0 else 1
	return Vector2i(mag, sgn)


# =============================================================================
# THE STEP TEST, BOTH HALVES
# =============================================================================

func _half_ok(hx: int, hy: int) -> bool:
	if half_passable.is_valid():
		return bool(half_passable.call(hx, hy))
	return Phys.passable_at(world, hx << 8, hy << 8)


func _class_of(cx: int, cy: int) -> int:
	if class_at.is_valid():
		return int(class_at.call(cx, cy))
	return world.terrain_class(cx, cy)


# FUN_005178d0's OTHER arm (0x51791a..0x5179f6): a walker carrying a
# pass-through bit (`+0x10 & 0x10007`, set by the orders that walk INTO a
# building - enter, build, the Vault, a building attack; sim/PassThrough.gd) and
# not foot-escaping takes a different test, in this order: cell flag 4 -> 0 (he
# may step); the half-cell bit clear -> 3; land at the point: a footprint ->
# FUN_00517f10 (0 when the building is his own site / job / target's, else 1),
# else 0; no land -> 4 (the swimmer's sub-arm `+0x12 & 0x80` is not ours).
# `p["pass_ctx"]` is Main._walker_pass_ctx (the bits are derived, not stored).
static func step_code_pass(ctx: Dictionary, flag4: bool, half_ok: bool, land: bool,
		bid: int, b_uc: bool, b_owner: int) -> int:
	if flag4:
		return 0                                        # 0x51792f -> 0x517b05, BL = 0
	if not half_ok:
		return 3
	if not land:
		return 4
	if bid < 0:
		return 0
	return 0 if PassThrough.passes(ctx, bid, b_uc, b_owner) else 1


# FUN_005178d0 on this world.
func step_code(p: Dictionary, x: int, y: int) -> int:
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	var cls: int = _class_of(cx, cy)
	var pctx = p.get("pass_ctx")
	if pctx is Dictionary and (int((pctx as Dictionary).get("bits", 0)) & PassThrough.BITS) != 0 \
			and (int(p["flags"]) & F_FOOT_ESCAPE) == 0:
		var bid := -1
		var buc := false
		var bown := -1
		if buildings != null and buildings.blocks_cell(cx, cy):
			bid = int(buildings.marker_building_on_cell(cx, cy))
			var bb = buildings.get_building(bid) if bid >= 0 else null
			if bb != null:
				buc = int(bb.get("state", 0)) == 1      # Buildings.STATE_UNDER_CONSTRUCTION
				bown = int(bb.get("owner", -1))
			elif bid < 0:
				bid = 0x7fffffff                        # a footprint we cannot name: a wall
		return step_code_pass(pctx, no_go.is_valid() and bool(no_go.call(cx, cy)),
			_half_ok((x >> 8) & 0xff, (y >> 8) & 0xff), PopWorld.class_land_at(cls, x, y),
			bid, buc, bown)
	var foot: bool = buildings != null and buildings.blocks_cell(cx, cy)
	var berth := false
	if int(p["subtype"]) == Person.M_PERSON_WILD \
			and (int(PopWorld.CLASS_FLAGS[cls]) & 0x3c) != 0:
		berth = world.dock_flag(cx, cy)
	var f4: bool = no_go.is_valid() and bool(no_go.call(cx, cy))
	return step_code_facts(int(p["subtype"]), int(p.get("flags2", 0)), int(p["flags"]),
		foot, f4, cls, berth, _half_ok((x >> 8) & 0xff, (y >> 8) & 0xff),
		PopWorld.class_land_at(cls, x, y))


# =============================================================================
# THE MOVER
# =============================================================================

# One game turn of movement for a person on foot. Position is `px`/`py`;
# People.move_to keeps the cell index.
func physics(p: Dictionary) -> void:
	if world == null or not p.has("px"):
		return
	# A person who never walked as a free body has none of these yet.
	if not p.has("facing"):
		p["facing"] = 0
	if not p.has("panic_dir"):
		p["panic_dir"] = int(p["facing"])
	if not p.has("speed"):
		p["speed"] = 0
	var f := int(p["flags"])
	if (f & F_SLIDE) != 0:
		# Every engine person always has a z (+0x3d). Ours only carries one while
		# free-positioned, and the hand-back to the cell glide (a vehicle unload,
		# a landing) erases it. A caller that seeds px/py (FormationWalk, WalkCast,
		# EngineWalk) for a man still carrying F_SLIDE/wild_slide from an earlier
		# strand then reaches the thrown-person physics, which reads pz (level 2019
		# soak: a brave unloaded from a balloon mid-slide, drafted into a preach
		# formation). Seed it from the ground, as the engine's z would be.
		if not p.has("pz"):
			p["pz"] = Phys.ground_at(world, int(p["px"]), int(p["py"]))
		if bool(p.get("wild_slide", false)):
			_slide_turn(p)
		return                                  # [0x80000: the thrown pass, tornado.md §3]
	if (f & F_HELD) != 0:
		return                                  # 0x4e6d14
	var x := int(p["px"])
	var y := int(p["py"])
	var clamped := steer(p)
	# THE GROUND FELL AWAY UNDER HIM (0x4e6fc6 -> 0x4e71cd, vehicles.md
	# §12.9): after the steer the walking half samples the ground at his point,
	# and below his z he flies the airborne branch this turn instead of walking
	# - a land edit (the rite's flatten) dropping the cell under a standing man.
	# Ours keeps that z as `mz`, the point and height this half last left him
	# at; a point moved since by anything else is not compared.
	var mz = p.get("mz", null)
	if mz is Vector3i and (mz as Vector3i).x == x and (mz as Vector3i).y == y \
			and Phys.ground_at(world, x, y) < (mz as Vector3i).z:
		_fall_turn(p, (mz as Vector3i).z)
		return
	_walk_half(p, x, y, clamped)
	# The tail (0x4e76d8): z = max(z, ground), and a step put him ON the ground.
	p["mz"] = Vector3i(int(p["px"]), int(p["py"]),
		Phys.ground_at(world, int(p["px"]), int(p["py"])))


# The airborne branch of the walking half (0x4e71cd..0x4e7302): `+0x10 |=
# 0x400`, gravity MC[+0x12] unless `+0x0e & 4`, drag 2 toward 0 on x and y,
# the clamps, pos += v, the step back off a footprint, and landed when the
# ground at the new point is at or above the new z (`+0x0c |= 0x1000`, `+0x10
# &= ~0x400`). The same law as Vehicles.leap_turn (oracle l2_leap).
func _fall_turn(p: Dictionary, z0: int) -> void:
	p["flags2"] = int(p.get("flags2", 0)) | 0x400
	if (int(p["flags"]) & 0x40000) == 0:
		p["vz"] = int(p.get("vz", 0)) - Phys.MC_GRAVITY
	p["vx"] = clampi(Phys._drag(int(p.get("vx", 0)), Phys.AIR_DRAG), -Phys.MC_MAX_H, Phys.MC_MAX_H)
	p["vy"] = clampi(Phys._drag(int(p.get("vy", 0)), Phys.AIR_DRAG), -Phys.MC_MAX_H, Phys.MC_MAX_H)
	p["vz"] = clampi(int(p["vz"]), -Phys.MC_MAX_V, Phys.MC_MAX_V)
	var nx := (int(p["px"]) + int(p["vx"])) & 0xffff
	var ny := (int(p["py"]) + int(p["vy"])) & 0xffff
	var z := z0 + int(p["vz"])
	var blocks := Callable()
	if world != null and world.get("building_at") is Callable and (world.building_at as Callable).is_valid():
		blocks = world.building_at
	var p2 := Phys._step_back(p, nx, ny, blocks, true)
	var g: int = Phys.ground_at(world, p2.x, p2.y)
	if g >= z:
		z = g
		p["flags"] = int(p["flags"]) | F_STEER
		p["flags2"] = int(p["flags2"]) & ~0x400
	move(p, p2.x, p2.y)
	p["mz"] = Vector3i(p2.x, p2.y, z)


func _walk_half(p: Dictionary, x: int, y: int, clamped: bool) -> void:
	var f := int(p["flags"])
	var stored := _s16(int(p["speed"]))
	# THE BLIZZARD'S CHILL (OURS, an Ascension rule; sim/BlizzardSpell.gd): a
	# chilled person walks at half his stored speed, the sidestep fan too. Only
	# the Blizzard sets `chill`, so on a Faithful game this is one lookup.
	if p.has("chill") and int(p["chill"]) > 0:
		stored = BlizzardChill.slowed(stored)
	var speed := stored
	if (f & F_ARRIVE) != 0 and (f & F_ANGLE) == 0:
		var tp: Vector2i = p.get("dest", Vector2i(x, y))
		if fold_7a10(x, tp.x, Phys.file_origin.x) < ARRIVE_BOX \
				and fold_7a10(y, tp.y, Phys.file_origin.y) < ARRIVE_BOX:
			var d2 := dist2(tp, Vector2i(x, y))
			if speed * speed > d2:
				speed = int(sqrt(float(d2)))
				while speed * speed > d2:
					speed -= 1
				while (speed + 1) * (speed + 1) <= d2:
					speed += 1
	if speed == 0:
		return
	counters(p)
	f = int(p["flags"])
	var fac := _s16(int(p["facing"]))
	var v: Vector2i = Phys.impulse(world, x, y, speed, fac)
	v = Vector2i(clampi(v.x, -MC_CLAMP, MC_CLAMP), clampi(v.y, -MC_CLAMP, MC_CLAMP))
	last_v = v
	# The step IS the person's velocity record (+0x49 x, +0x4b z, +0x4d y):
	# 0x4e7066..0x4e7114 zero x and y, floor a falling z at 0, add the impulse
	# and clamp, and nothing clears the record afterwards. A knock, a fireball
	# landing or a gust ADDS its impulse to it (FUN_004e93f0), so a man knocked
	# down mid-walk flies on his last step plus the blow (combat.md §29: the
	# whole-fight oracle's melee knock landed 27 units off where a throw from
	# rest flew 100).
	p["vx"] = v.x
	p["vy"] = v.y
	p["vz"] = maxi(int(p.get("vz", 0)), 0)
	var nx := (x + v.x) & 0xffff
	var ny := (y + v.y) & 0xffff
	if step_code(p, nx, ny) == 0:
		move(p, nx, ny)
		return
	if clamped:
		return                                  # mid-turn: just do not move
	if not sidestep(p, x, y, stored):
		# 0x4e716e..0x4e7193: the fan found nothing. FUN_004e7880 asks whether
		# his OWN point is off the passable mask and, if so, `+0x0c |= 0x80000`:
		# from the next turn the thrown-person physics slides him.
		if stranded(int(p.get("mclass", 0)), _half_ok((x >> 8) & 0xff, (y >> 8) & 0xff), 0):
			start_slide(p)


# THE STEER (FUN_004e6d00's first half, mover.md §1): +0x5d turns toward the
# wanted heading. Every fourth turn of his (+0x2e & 3 == 0) the steer bit 0x1000
# is re-asserted. Angle mode (0x80) wants +0x57 itself; point mode wants the
# bearing to the point, `aim` when the caller passes one (a stander's +0x57
# point, sim/Idle.gd) or else `dest`, and a man ON his point keeps his facing.
# A divisor (+0x7e) closes 1/n of the gap, 0x200000 snaps, otherwise at most
# 256 a turn; a clamped turn keeps 0x1000. Writes facing, drawn and flags;
# returns whether the turn was clamped. Split out of physics() so a person who
# does not step (a stander, speed 0) still turns exactly as the engine's
# every-turn mover turns him.
static func steer(p: Dictionary, aim = null) -> bool:
	var f := int(p["flags"])
	var x := int(p["px"])
	var y := int(p["py"])
	if (int(p["phase"]) & 3) == 0:
		f |= F_STEER
	var clamped := false
	if (f & F_STEER) != 0 and (f & F_SIDESTEP) == 0:
		var want: int
		if (f & F_ANGLE) != 0:
			want = _s16(int(p["panic_dir"]))
		else:
			var d: Vector2i = aim if aim != null else p.get("dest", Vector2i(x, y))
			if d == Vector2i(x, y):
				want = _s16(int(p["facing"]))
			else:
				want = Phys.bearing(_s16(d.x - x), _s16(d.y - y))
		var div := int(p.get("hop", 0))
		if div == 0:
			# The same byte holds a fidget's cheer countdown (FUN_004d4da0's
			# `+0x7e = frames * (step + 1)`, 0x4d4ed0), counted down at the top
			# of every think (0x4d4356): a man who has just cheered turns 1/n
			# of the gap a turn, not at once (combat.md §29.3).
			div = int(p.get("cheer7e", 0))
		if div != 0:
			var fc := _s16(int(p["facing"]))
			var t := turn_of(want, fc)
			# NOT masked to 0x7ff (mover.md (*)): `lea ecx,[eax+edi] ; mov [esi+0x5d],cx`.
			p["facing"] = (t.x / div * t.y + fc) & 0xffff
		elif (f & F_SNAP) != 0:
			p["facing"] = want & 0xffff
		else:
			var face := _s16(int(p["facing"]))
			var t := turn_of(want, face)
			var amount := t.x
			if amount > MC_TURN:
				clamped = true
				amount = MC_TURN
			p["facing"] = (amount * t.y + face) & 0x7ff
		if not clamped:
			f &= ~F_STEER
	if (f & F_NODRAW) == 0:
		var a := int(p["facing"]) & 0xffff
		if (f & F_DRAWN_FLIP) != 0:
			a = (a + 0x400) & 0x7ff
		p["drawn"] = a
	p["flags"] = f
	return clamped


func start_slide(p: Dictionary) -> void:
	p["flags"] = int(p["flags"]) | F_SLIDE
	p["wild_slide"] = true
	p["vx"] = 0
	p["vy"] = 0
	p["vz"] = 0
	p["pz"] = Phys.ground_at(world, int(p["px"]), int(p["py"]))
	p["airborne"] = false


# The THROWN branch (EnginePhysics.thrown_turn) with zero velocity: the slope
# push and friction slide him downhill. FUN_004e9160 gives control back when he
# is on passable ground and slow: `+0x0c &= ~0x80000` and the sidestep bits,
# `0x1000` set, `+0x61 = +0x66 = 0`, and (unless locked) leave/enter the default
# state — for a wild man 8, sub 0, through the enter's speed draw.
func _slide_turn(p: Dictionary) -> void:
	var blocks := Callable()
	if buildings != null and buildings.has_method("blocks_cell"):
		blocks = func(cx: int, cy: int) -> bool: return bool(buildings.blocks_cell(cx, cy))
	var ev: Dictionary = Phys.thrown_turn(world, p, MC_SPEED, blocks)
	if people != null:
		people.move_to(p, (int(p["px"]) >> 9) & 127, (int(p["py"]) >> 9) & 127)
	if bool(ev["settled"]):
		p["flags"] = (int(p["flags"]) & ~F_SLIDE & ~F_SIDESTEP & ~F_FOOT_ESCAPE) | F_STEER
		p.erase("wild_slide")
		p["vx"] = 0
		p["vy"] = 0
		p["vz"] = 0
		p["side_t"] = 0
		p["blocked"] = 0
		if h_settled.is_valid():
			h_settled.call(p)


func move(p: Dictionary, x: int, y: int) -> void:
	p["px"] = x
	p["py"] = y
	if people != null:
		people.move_to(p, x >> 9, y >> 9)


# FUN_004e9950: the sidestep's countdown (and, not sidestepping, the count of
# turns walked unblocked since the last blocking).
func counters(p: Dictionary) -> void:
	var f := int(p["flags"])
	if (f & F_SIDESTEP) == 0:
		if int(p.get("unblocked", 0)) < 100:
			p["unblocked"] = int(p.get("unblocked", 0)) + 1
		return
	var done := false
	if (f & F_FOOT_ESCAPE) != 0:
		var cx := (int(p["px"]) >> 9) & 127
		var cy := (int(p["py"]) >> 9) & 127
		# `cell[+8]` holds an id only on the marker cells (the 0x200 bit's cells).
		var bid: int = -1 if buildings == null else int(buildings.marker_building_on_cell(cx, cy))
		done = bid < 0
		# 0x4e99cd..0x4e99e2: a walker carrying a pass-through bit
		# (`+0x10 & 0x10007`) whom FUN_00517f10 lets through this building
		# (it returns 0) is out already: the escape ends.
		if not done and _passes_building(p, bid):
			done = true
		if not done:
			_foot_escape_steer(p, buildings.get_building(bid))
	else:
		p["side_t"] = _s16(int(p.get("side_t", 0)) - 1)
		done = int(p["side_t"]) <= 0
	if done:
		p["unblocked"] = 0
		p["side_t"] = 0
		p["flags"] = f & ~F_SIDESTEP & ~F_FOOT_ESCAPE | F_STEER
		return
	# Still sidestepping in POINT mode - a timed sidestep OR a foot escape, both
	# arms reach 0x4e9adf - every 32 turns of his own clock the re-route request
	# goes up (mover.md §1.1; oracles mv_walk perturbation 5, fetch_eject).
	if (f & F_ANGLE) == 0 and (int(p["phase"]) & 0x1f) == 0:
		p["flags"] = f | F_REROUTE


# FUN_00517f10 for the foot escape's end test: `p["pass_ctx"]` (Main's
# derived +0x10 bits, sim/PassThrough.gd) lets him through building `bid`.
func _passes_building(p: Dictionary, bid: int) -> bool:
	var pctx = p.get("pass_ctx")
	if not (pctx is Dictionary) or (int((pctx as Dictionary).get("bits", 0)) & PassThrough.BITS) == 0:
		return false
	var bb = buildings.get_building(bid)
	if bb == null:
		return false
	return PassThrough.passes(pctx, bid, int(bb.get("state", 0)) == 1, int(bb.get("owner", -1)))


# 0x4e99e8..0x4e9ac5: phase `+0x61` 0 walks to the near side marker (until
# within 0x70 on both s16 axes, unwrapped), phase 1 to the building's DOOR; the
# facing `+0x5d` is set to the bearing there AT ONCE — no turn rate.
func _foot_escape_steer(p: Dictionary, b) -> void:
	if b == null:
		return
	var pos := Vector2i(int(p["px"]), int(p["py"]))
	var phase: int = _s16(int(p.get("side_t", 0)))
	if phase > 1:
		return
	var target := pos
	if phase == 0:
		var m: Array = buildings.side_markers(b)
		if not m.is_empty():
			target = near_side_point(m[0], m[1], pos)
		if absi(Phys.fx(target.x) - Phys.fx(pos.x)) < 0x70 and absi(Phys.fy(target.y) - Phys.fy(pos.y)) < 0x70:
			phase = 1
			p["side_t"] = 1
	if phase == 1:
		var dr: Vector2i = buildings.door_units(b)
		target = pos if dr.x < 0 else dr
	p["facing"] = Phys.bearing(_s16(target.x - pos.x), _s16(target.y - pos.y))


# FUN_004e9720: he was refused. Count the blocking, then (not in a footprint)
# try eleven headings from the facing — 0xaa, 0xaa, 0x154, 0x154 ... 0x3fc,
# alternating sides, odd +0x66 starting on the + side — at his STORED speed and
# then twice it; the first that passes the step test is taken.
func sidestep(p: Dictionary, x: int, y: int, speed: int) -> bool:
	var f := int(p["flags"]) | F_SIDESTEP
	if int(p.get("unblocked", 0)) > 0x40:
		p["blocked"] = 0
		f |= F_REROUTE
	elif int(p.get("blocked", 0)) < 0x30:
		p["blocked"] = int(p.get("blocked", 0)) + 1
	p["flags"] = f
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	if buildings != null and buildings.blocks_cell(cx, cy):
		p["flags"] = f | F_FOOT_ESCAPE
		p["side_t"] = 0
		return true
	var face := _s16(int(p["facing"]))
	var d := 1 if (int(p.get("blocked", 0)) & 1) != 0 else -1
	var sp := speed
	for _pass in range(2):
		var off := SIDESTEP_STEP
		var toggle := 0
		var dd := d
		for k in range(SIDESTEP_TRIES):
			var ang := (off * dd + face) & 0x7ff
			var v: Vector2i = Phys.impulse(world, x, y, sp, ang)
			var nx := (x + v.x) & 0xffff
			var ny := (y + v.y) & 0xffff
			if step_code(p, nx, ny) == 0:
				if int(p.get("side_t", 0)) <= 0:
					p["side_t"] = _s16(((int(p.get("blocked", 0)) + 1) * ((k >> 1) + 1))) >> 1
				p["facing"] = ang
				move(p, nx, ny)
				return true
			if toggle == 1:
				off += SIDESTEP_STEP
			toggle ^= 1
			dd = -dd
		sp += speed
	return false
