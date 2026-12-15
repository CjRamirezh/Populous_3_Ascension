extends RefCounted
#
# THE SHAMAN'S WALK-CAST AT THE WATERLINE — command 0x6e / state 0x26, the walk
# that takes her toward a spell target out of range. docs/engine/decodes/
# mover.md §1.2, brief B-MV2.
#
# The engine aims her STRAIGHT at the target point (FUN_004e9dd0: release the
# route, `+0x4f = +0x53 = +0x57 = point`, point mode, steer) and lets the generic
# mover (sim/PersonMover.gd, oracle `mv_walk`) do the rest. When the target is
# out at sea the straight line runs into water: the step test refuses the first
# step with no land under it (code 4), and the SIDESTEP fans out to the nearest
# heading (30 degrees apart, alternating sides) that stays on land and holds it
# for `+0x61` turns with steering off - she slides ALONG THE COAST, steers back
# at the point, is refused, sidesteps again. She never stands still at the water
# unless all 22 probes fail. The cast test (Main._cast_turn_tick) runs every few
# turns and, once the target is in range, ends the walk: "no timeout".
#
# This replaces Main._last_land_toward - "the last land cell on the straight
# line" - which was OURS. A target on LAND walks the same way: state 0x26 on
# foot calls FUN_004e9dd0 whatever the target (0x4df71e..0x4df723); only a
# shaman ABOARD a vehicle plans (FUN_004e9d80, 0x4df70d), and she keeps the
# route order (Main._order_walk_cast).
#
# While she walks like this she is a FREE-POSITIONED person (px/py engine
# units, like a formation member or a fighter) and Main draws her from those
# (`wc_free`). `release` hands her back to the cell glide where she stands.

const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const MoverO = preload("res://sim/PersonMover.gd")
const PassThrough = preload("res://sim/PassThrough.gd")
const STATE_CELEBRATE := 0x29     # sim/Celebration.gd STATE (the victory dance)


# Where a person is DRAWN, in engine units (the cell glide's fx/fy, else px/py,
# else the cell's centre) - the same reading FormationWalk._pos_of makes.
static func engine_pos(u: Dictionary) -> Vector2i:
	if u.has("px") and u.has("py"):
		return Vector2i(int(u["px"]) & 0xffff, int(u["py"]) & 0xffff)
	var fx: float
	var fy: float
	if u.has("fx") and u.has("fy"):
		fx = float(u["fx"])
		fy = float(u["fy"])
	else:
		fx = float(u["gx"])
		fy = float(u["gy"])
	return Vector2i((int(round(fx * 512.0)) + 256) & 0xffff,
		(int(round(fy * 512.0)) + 256) & 0xffff)


# Make a person a free-positioned walker on the generic mover: engine position
# from where he is DRAWN, off the cell glide, counters fresh. The crew's wander
# and flattener (Construction, B-MV4/5) use this too.
static func go_free(people, u: Dictionary) -> void:
	var at := engine_pos(u)
	u["px"] = at.x
	u["py"] = at.y
	u["opx"] = at.x
	u["opy"] = at.y
	people.move_to(u, (at.x >> 9) & 127, (at.y >> 9) & 127)
	u["wc_free"] = true
	u.erase("ew")                            # not an ordered engine walk any more (EngineWalk)
	u.erase("pass_ctx")
	u["ordered"] = false
	u["route_pending"] = false
	u["path"] = []
	u["path_i"] = 0
	u["t"] = 1.0
	u.erase("sub")
	u["unblocked"] = 0                       # FUN_004e9e80 semantics: a new route
	u["blocked"] = 0
	u["side_t"] = 0
	if not u.has("facing"):
		u["facing"] = 0
	u["fanim"] = "run"


# FUN_004e9dd0(u, point): release the route, `+0x57 = point`, point mode, steer.
static func aim_point(u: Dictionary, x: int, y: int) -> void:
	u["dest"] = Vector2i(x & 0xffff, y & 0xffff)
	u["flags"] = (int(u["flags"]) & ~(MoverO.F_ANGLE | MoverO.F_SNAP | MoverO.F_SIDESTEP \
		| MoverO.F_FOOT_ESCAPE)) | MoverO.F_STEER
	u["unblocked"] = 0
	u["blocked"] = 0
	u["side_t"] = 0


# FUN_004ea460 + `+0x57 = heading ; +0x0c |= 0x1080`: ANGLE mode, steer.
static func aim_heading(u: Dictionary, heading: int) -> void:
	u["panic_dir"] = heading & 0x7ff
	u["flags"] = (int(u["flags"]) & ~(MoverO.F_SNAP | MoverO.F_SIDESTEP | MoverO.F_FOOT_ESCAPE)) \
		| MoverO.F_ANGLE | MoverO.F_STEER
	u["unblocked"] = 0
	u["blocked"] = 0
	u["side_t"] = 0


# The walk-cast's start: free, aimed at the target cell's centre with
# FUN_004d4f40's speed roll (`base + roll % max(base >> 2, 1)`; `roll` is the
# game RNG's next word, drawn on the walk's first turn).
static func start(people, u: Dictionary, gx: int, gy: int, base: int, roll: int) -> void:
	go_free(people, u)
	aim_point(u, gx * 512 + 256, gy * 512 + 256)
	u["speed"] = base + roll % maxi(base >> 2, 1)


# One game turn of the walk: the mover.
static func step(people, u: Dictionary, world) -> void:
	if not bool(u.get("wc_free", false)) or world == null:
		return
	if bool(u.get("ew", false)):
		return                               # Main's EngineWalk turn moves him
	if not u.has("px") or not u.has("py"):
		# Something else (a landing handler) took his engine position while he was
		# on the mover: re-seat it from where he is drawn rather than lose him.
		var at := engine_pos(u)
		u["px"] = at.x
		u["py"] = at.y
	var mv = people.mover
	mv.world = world
	mv.people = people
	u["opx"] = int(u["px"])
	u["opy"] = int(u["py"])
	mv.physics(u)


# The walker draw's keys (Main._draw_wild / _replace_walkers): erased when a
# person stops being drawn as a walker, whoever then owns his engine position.
static func drop_drawn(u: Dictionary) -> void:
	u.erase("draw_px")
	u.erase("draw_py")
	u.erase("oopx")
	u.erase("oopy")


# Hand her back to the cell glide where she is drawn (FormationWalk._leave's
# reading): fx/fy keep the sub-cell offset, the engine position goes.
static func release(u: Dictionary) -> void:
	if not bool(u.get("wc_free", false)):
		return
	u.erase("wc_free")
	u.erase("ew")
	u.erase("ew_r")
	u.erase("ew_gate")
	u.erase("ew_goal")
	# The pass-through bits (`+0x10 & 0x10007`) are the CURRENT order's, and a
	# fight's own walk writes them over the walk's: FUN_00439030 (duel mode 2's
	# front walk) and the building attack set bit 0x4 with +0x89 = the building.
	# The engine keeps one +0x10, so nothing undoes that until the fight ends
	# (Combat._release drops it). Ours hands a mid-walk man to a duel and then
	# tears the stale walk down a turn later (Main._ew_turn_one: `fight != 0`
	# -> EngineWalk.finish -> here); erasing the fight's context then made the
	# footprint a wall to the mode-2 defender, who sidestepped round the front
	# point until the 101-turn limit ended the duel unfought (battle soak row 3,
	# docs/battle_soak.md; combat.md 22.1).
	if not PassThrough.is_fight_ctx(u.get("pass_ctx")):
		u.erase("pass_ctx")
	u["fanim"] = ""
	var clear := MoverO.F_ANGLE | MoverO.F_SNAP | MoverO.F_ARRIVE \
		| MoverO.F_SIDESTEP | MoverO.F_FOOT_ESCAPE | MoverO.F_STEER
	# ...and the same late tear-down must not take the FIGHT's own mover bits:
	# the duel and melee enters set the arrival clamp and the SNAP
	# (`+0x0c |= 0x200 | 0x200000`, FUN_00518480 / FUN_005184e0) after the walk
	# was handed over; erasing them a turn later made a come-on turn at the
	# movement class's rate where the exe faces straight at his man
	# (combat.md §29, the whole-fight oracle's 3v3).
	if int(u.get("fight", 0)) != 0:
		clear &= ~(MoverO.F_SNAP | MoverO.F_ARRIVE)
	u["flags"] = int(u["flags"]) & ~clear
	u["speed"] = 0
	# The DRAWN point goes whatever happens to px/py below: `draw_px`/`draw_py`
	# (and the lag's `oopx`/`oopy`) are Main._draw_wild's interpolation of a
	# WALK, refreshed only while he is drawn as a walker. A fighter or a thrown
	# man keeps px/py and is drawn by Main._place_person, which reads draw_px
	# first - so leaving it here froze his sprite at the last walk point for the
	# whole fight (the playtester, 2002, 2026-10-23: "fighting invisible braves"). Main's
	# drawers erase it too; this is the source, so no consumer depends on that.
	drop_drawn(u)
	# Airborne (a spell threw him mid-walk): the flight owns px/py until it lands
	# and Main's settle hands him back to the cell glide - do not take them away.
	# A fight owns px/py too (Combat reads them every turn of a duel or melee),
	# and so does the victory celebration: state 0x29 is drawn on the engine
	# point and Celebration's think reads px/py every turn. The stamp
	# (FUN_00418e30) lands on walkers mid-route too, and Main._halt_for_fight
	# then clears `ordered`, so the next _ew_turns finished the walk HERE and
	# took the point from under the dance (the 'px' script errors after a win).
	# And so does an attacker WAITING BY A DUEL (attack sub-state 8,
	# FUN_0051a2a0 0x51b071..0x51b0e2): the fresh turn zeroes +0x5f and he
	# stands on the point his close-in walked him to, where the exe keeps
	# him for up to 8 turns (fight_whole `warrior_2braves`, combat.md §29.2).
	# Taking px/py put him back on his cell's centre the turn the halt ended
	# his walk.
	if bool(u.get("thrown", false)) or bool(u.get("airborne", false)) \
			or int(u.get("fight", 0)) != 0 or int(u.get("state", 0)) == STATE_CELEBRATE \
			or u.has("duel_wait"):
		return
	if u.has("px"):
		var fx := float(int(u["px"]) - 256) / 512.0
		var fy := float(int(u["py"]) - 256) / 512.0
		u["fx"] = fx
		u["fy"] = fy
		var so := Vector2(PopWorld.wrap_deltaf(float(u["gx"]), fx),
			PopWorld.wrap_deltaf(float(u["gy"]), fy))
		if so != Vector2.ZERO:             # the point kept, no bound (P101,
			u["sub"] = so                  # EngineWalk.keep_sub has the why)
		else:
			u.erase("sub")
		u.erase("px")
		u.erase("py")
		u.erase("opx")
		u.erase("opy")
		u.erase("draw_px")
		u.erase("draw_py")
	u["t"] = 1.0
	u["tx"] = u["gx"]
	u["ty"] = u["gy"]
