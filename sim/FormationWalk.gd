extends RefCounted
#
# FORMATION WALK — the game's side of sim/Formations.gd (docs/engine/decodes/
# group_walk.md). Formations.gd is the engine's arithmetic on plain "thing
# views"; this file is everything that turns OUR people into views and puts the
# answers back:
#
#   * which walkers carry the group bit (+0x76 & 8) — the order's command type
#     (§1: 3, 4, 7, 9, 0x14, 0x16, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e at the
#     command start, plus the walk phases of GO_IN_BLDG 8, BUILD 6 and the
#     attack 0x15 that set it mid-order) and that are really on the move;
#   * the per-turn order: leaders think (turn-order step 5), then each capable
#     walker newest first runs the join, and a MEMBER takes one step;
#   * the member's step. Our ordinary walker glides cell to cell on the wall
#     clock (Main._step_order); a member is instead a FREE-POSITIONED person
#     like a fighter: engine units (px/py), one FUN_004e6a70 step a turn toward
#     his steer point (+0x57, the slot) at the speed the leader gave him,
#     turning instantly (the 0x200000 bit), drawn by Main._draw_wild. When he
#     leaves the group he simply resumes the cell walk from the cell he is in;
#   * the poses: stand / walk / hop / stand-with-wood.
#
# THE MEMBER'S STEP is the generic mover (sim/PersonMover.gd, FUN_004e6d00,
# oracle `mv_walk`; docs/engine/decodes/mover.md §2): point mode toward the slot
# `+0x57`, the facing snapping (`0x200000`), the slope-scaled impulse, the step
# test (water, cliffs, fences, footprints) and the SIDESTEP on a refusal - a
# sidestepping member (`0x800`) is dropped by the leader's pass 1. `+0x65` is
# the mover's own counter ("unblocked": zeroed on every new route, counted per
# moving turn, zeroed when a sidestep ends). An engine walker (sim/EngineWalk,
# `u.ew`) runs the mover, so its +0x65 and its commanded speed +0x5f (the roll
# FUN_004d4f40 made at the walk start, `base + rand % (base >> 2)`) are its
# own; only a cell-glide walker (`--gfx walker=glide`) has neither, and gets
# the subtype's speed word and a +0x65 counted here as stand-ins.
#
# The hop lasts one play of the JUMP animation: `+0x37` is set to the
# selector's frame byte (`[0x5a6af9 + 11*sel]`, 0 for every JUMP selector),
# `+0x39 = 0`, and the person stepper (once per turn-bearing frame,
# frame_clock.md) then has to wrap the frame back to 0 with `+0x37` at 0
# before pass 2 sees both zero: `(selector.step + 1) * frames` turns, the
# animation length FUN_00518fb0 computes (0x5194fb). `hop_len` (Main: Combat's
# anim_id_len) supplies it; HOP_TURNS only when no animation data is loaded.
#
# THE ORDER WITHIN ONE PERSON'S TURN (DECODED): the person think runs the
# mover FUN_004e6d00 first (0x4d32d6, before the state switch) and the join
# inside state 10's executor afterwards (0x432a3e), so a member steps toward
# the slot the leader gave him BEFORE this turn's join can move, drop or admit
# him, and a newcomer takes his first member step on the next turn.
#
# The non-default cell glide (`--gfx walker=glide`, Settings.walker) has no
# mover of its own: under it alone the subtype's speed word and a counted
# +0x65 stand in for the commanded speed +0x5f and the mover's counter. The
# default engine walker carries both.
#
# The debug option "No Formations" ([0x895da6] & 4: the executor skips the join
# and nothing else) is `enabled = false` (`--gfx formations=0`).

const Formations = preload("res://sim/Formations.gd")
const Person = preload("res://sim/Person.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const PersonMoverO = preload("res://sim/PersonMover.gd")
const PopWorld = preload("res://sim/World.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const WalkCast = preload("res://sim/WalkCast.gd")
const EngineWalk = preload("res://sim/EngineWalk.gd")

# Commands that walk in formation: §1's twelve (the ones our model has: 3 move,
# 7 gather, 0x1b pray) and the three mid-order setters (8 enter, 6 build, 0x15
# attack).
const GROUP_COMMANDS := [3, 4, 6, 7, 8, 9, 0x14, 0x15, 0x16, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e]
const ANTI_STACK := 8             # +0xab = 8 at every command start (FUN_005016f0)
const HOP_TURNS := 4              # fallback only, with no animation data (hop_len)

var enabled := true
var log := false                  # --formations-log: FORMATION lines on stdout
var turn_no := 0
var people = null
var world = null
var buildings = null
var speed_base := {}              # subtype -> *_SPEED word (Main fills it from constants)
var hop_len: Callable = Callable()  # (anim id) -> one play in turns (Combat.anim_id_len)
var f := Formations.new()
var stats := {"joins": 0, "founded": 0, "members_max": 0, "disbanded": 0}

var _by_thing := {}               # thing serial -> person
var _cells_dirty := false
var _views := {}                  # thing serial -> view, this turn only
var _touched: Array = []


func _init(people_ = null) -> void:
	people = people_
	# Method Callables only: `f` is ours, and a lambda that uses `self` holds a
	# strong reference, so self -> f -> hook -> self would never be freed.
	f.thing = Callable(self, "_f_thing")
	f.at_cell = _at_cell
	f.rand = Callable(self, "_f_rand")
	f.vrand = Callable(self, "_f_vrand")
	f.speed_base = Callable(self, "_f_speed_base")
	f.walk_pose = _walk_pose
	f.pose = _pose
	f.anim = _anim
	f.hop_frames = Callable(self, "_f_hop_frames")
	f.delete_leader = Callable(self, "_f_delete_leader")
	f.create = _create


# THE THING POOL (sim/ThingPool.gd, audit E5), Main's: leaders take records.
var pool = null


func _f_thing(idx):
	var v = _views.get(int(idx))
	return v if v != null else _view_of_thing(int(idx))


func _f_rand():
	return people.rand()


func _f_vrand():
	return people._vrng()


func _f_speed_base(m):
	return int(speed_base.get(int(m["sub"]), 48))


func _f_hop_frames(m):
	var n := 0
	if hop_len.is_valid():
		n = int(hop_len.call(int(Formations.ANIM_JUMP.get(int(m["sub"]), 20))))
	return n if n > 0 else HOP_TURNS


func _f_delete_leader(L):
	stats["disbanded"] += 1
	if pool != null and L is Dictionary:
		pool.kill(int(L.get("pool", -1)))          # 0x5016c8


# --- command hooks (Main._order_unit) -----------------------------------------
# A new command starts: FUN_00501be0 (leave any group) and +0xab = 8.
func on_command(u: Dictionary) -> void:
	if bool(u.get("g_mem", false)):
		u["g_mem"] = false                  # the leader notices next turn (no 0x20)
		_leave(u)
	u["g_ab"] = ANTI_STACK
	u["unblocked"] = 0                      # FUN_004e9e80: +0x65 = 0 on every new route


# Whether this person walks under a group-capable command RIGHT NOW (bit 8).
func capable(u: Dictionary) -> bool:
	if bool(u.get("crew_form", false)):
		return crew_capable(u)
	if bool(u.get("dead", false)) or not bool(u.get("ordered", false)):
		return false
	if bool(u.get("route_pending", false)) or bool(u.get("hidden", false)):
		return false
	if u.has("veh") or u.has("tower") or u.has("yard") or u.has("board") \
			or bool(u.get("thrown", false)) or int(u.get("fight", 0)) != 0:
		return false
	if int(u.get("state", 0)) != Person.idle_state(int(u.get("subtype", 2))):
		return false
	var st := int(u.get("subtype", 0))
	if st < Person.M_PERSON_BRAVE or st > Person.M_PERSON_MEDICINE_MAN:
		return false
	return Person.command_type(u) in GROUP_COMMANDS


# A CREW member walking to his site with the formation bit (Construction's job
# 1, `+0x76 |= 8` at 0x4957fc): command 6 is his current command and state 10
# his state, so the executor runs the join for him like any bit-8 walker. He
# walks on the construction free walk (`wc_free`, engine units) rather than an
# ordered walk; Construction._mover_turn leaves his step to us while he is a
# member, and his waypoint (+0x53) is his route's (crew_waypoint).
static func crew_capable(u: Dictionary) -> bool:
	if bool(u.get("dead", false)) or not bool(u.get("wc_free", false)) or not u.has("px"):
		return false
	if int(u.get("plan", -1)) < 0 or int(u.get("job", 0)) != 1:
		return false
	if int(u.get("state", 0)) != 10:            # Construction.in_command_state (raw 10)
		return false
	if u.has("veh") or u.has("tower") or u.has("yard") or u.has("board") \
			or bool(u.get("thrown", false)) or int(u.get("fight", 0)) != 0 \
			or bool(u.get("hidden", false)):
		return false
	var st := int(u.get("subtype", 0))
	return st >= Person.M_PERSON_BRAVE and st <= Person.M_PERSON_MEDICINE_MAN


# +0x53 for a crew walker: the route's current waypoint centre, or with no
# route (or past its end) the goal +0x4f (`ew_goal`).
static func crew_waypoint(u: Dictionary) -> Vector2i:
	var path: Array = u.get("path", [])
	var i := int(u.get("path_i", 0))
	if i < path.size():
		var c: Vector2i = path[i]
		return Vector2i(((c.x & 127) << 9) + 256, ((c.y & 127) << 9) + 256)
	var g = u.get("ew_goal", null)
	if g is Vector2i:
		return Vector2i(g.x & 0xffff, g.y & 0xffff)
	return Vector2i(int(u["px"]) & 0xffff, int(u["py"]) & 0xffff)


# --- the turn -----------------------------------------------------------------
func turn() -> void:
	if people == null:
		return
	_views.clear()
	_touched.clear()
	_by_thing.clear()
	var walkers: Array = []
	for p in people.list:
		if bool(p.get("dead", false)):
			continue
		_by_thing[int(p["thing"])] = p
		if bool(p.get("g_mem", false)) or bool(p.get("ordered", false)) \
				or bool(p.get("crew_form", false)):
			walkers.append(p)
	# A member whose order ended (or whose state changed) is out of the group
	# the way the state-entry prologue drops +0x76 & 0x20: the leader sees it.
	var cap: Array = []
	for u in walkers:
		if capable(u):
			cap.append(u)
		elif bool(u.get("g_mem", false)):
			u["g_mem"] = false
			_leave(u)
	# Turn-order step 5: the leaders, then the main pass.
	for L in f.chain.duplicate():
		if not bool(L.get("dead", false)):
			f.think(L)
	f.chain = f.chain.filter(func(L): return not bool(L.get("dead", false)))
	var members := 0
	for u in ThingOrder.newest_first(cap):
		var v := _view(u, true)
		# +0x65: turns walked unblocked. A member's is the mover's (below); a
		# cell-glide walker has no mover, so it is counted here (cap 100).
		if not bool(u.get("g_mem", false)) and not bool(u.get("ew", false)) \
				and not bool(u.get("wc_free", false)):
			v["u65"] = mini(int(v["u65"]) + 1, 100)
		# The mover, then the executor's join (0x4d32d6, then 0x432a3e).
		if (int(v["f76"]) & Formations.FORM_MEMBER) != 0:
			_step_member(u, v)
		if enabled:
			f.join(v)
		if (int(v["f76"]) & Formations.FORM_MEMBER) != 0:
			members += 1
	stats["members_max"] = maxi(int(stats["members_max"]), members)
	turn_no += 1
	if log and turn_no % 12 == 0 and not f.chain.is_empty():
		var parts: Array = []
		for L in f.chain:
			parts.append("L%d(o%d n=%d form=%d pace=%d @%d,%d h=%d)" % [int(L["idx"]),
				int(L["owner"]), int(L["count"]), int(L["form"]), int(L["pace"]),
				int(L["x"]) >> 9, int(L["y"]) >> 9, int(L["heading"])])
		print("FORMATION turn=%d members=%d leaders=%s" % [turn_no, members, " ".join(parts)])
	# The census rebuilds the lists oldest first (turn_order.md §1).
	f.chain.sort_custom(func(a, b): return int(a["order"]) < int(b["order"]))
	for v in _touched:
		_flush(v)
	_views.clear()
	_touched.clear()


# --- the views ------------------------------------------------------------------
func _view_of_thing(idx: int):
	var u = _by_thing.get(idx)
	if u == null:
		return null
	return _view(u)


func _pos_of(u: Dictionary) -> Vector2i:
	if u.has("px") and u.has("py") and bool(u.get("g_mem", false)):
		return Vector2i(int(u["px"]) & 0xffff, int(u["py"]) & 0xffff)
	var fx: float
	var fy: float
	if u.has("fx") and u.has("fy") and float(u.get("t", 1.0)) < 1.0:
		fx = float(u["fx"])
		fy = float(u["fy"])
	elif u.has("px") and u.has("py"):
		return Vector2i(int(u["px"]) & 0xffff, int(u["py"]) & 0xffff)
	else:
		fx = float(u["gx"])
		fy = float(u["gy"])
		if u.has("sub"):
			fx += (u["sub"] as Vector2).x
			fy += (u["sub"] as Vector2).y
	return Vector2i((int(round(fx * 512.0)) + 256) & 0xffff, (int(round(fy * 512.0)) + 256) & 0xffff)


# Main._step_order's aim: the next unreached waypoint, else the destination.
func _waypoint_of(u: Dictionary) -> Vector2i:
	if bool(u.get("crew_form", false)):
		return crew_waypoint(u)
	var aim := Vector2i(int(u.get("ox", u["gx"])), int(u.get("oy", u["gy"])))
	var path: Array = u.get("path", [])
	var pi := int(u.get("path_i", 0))
	var cell := Vector2i(int(u["gx"]), int(u["gy"]))
	while pi < path.size() and path[pi] == cell:
		pi += 1
	if pi < path.size():
		aim = path[pi]
	return Vector2i(aim.x * 512 + 256, aim.y * 512 + 256)


func _view(u: Dictionary, known_capable := false) -> Dictionary:
	var idx := int(u["thing"])
	if _views.has(idx):
		return _views[idx]
	var pos := _pos_of(u)
	var wp := _waypoint_of(u)
	var f76 := 0
	if known_capable or capable(u):
		f76 |= Formations.FORM_GROUP
	if bool(u.get("g_mem", false)):
		f76 |= Formations.FORM_MEMBER
	if bool(u.get("g_hop", false)):
		f76 |= Formations.FORM_HOP
	var fc := 0
	if bool(u.get("thrown", false)):
		fc |= Formations.FC_AIRBORNE
	if bool(u.get("g_mem", false)) and (int(u.get("flags", 0)) & PersonMoverO.F_SIDESTEP) != 0:
		fc |= Formations.FC_SIDESTEP
	var sub := int(u["subtype"])
	var spd := int(u.get("g_spd", 0))
	if not bool(u.get("g_mem", false)):
		if bool(u.get("crew_form", false)) and u.has("speed"):
			spd = int(u["speed"])            # job 1's walk roll (FUN_004d4f40)
		elif not bool(u.get("ordered", false)):
			spd = 0
		elif bool(u.get("ew", false)) and u.has("speed"):
			spd = int(u["speed"])            # the walk start's roll (FUN_004d4f40)
		else:
			spd = int(speed_base.get(sub, 48))
	var face := Phys.bearing(Phys.s16(wp.x - pos.x), Phys.s16(wp.y - pos.y))
	var v := {"idx": idx, "u": u, "x": pos.x, "y": pos.y, "wx": wp.x, "wy": wp.y,
		"sx": int(u["g_sx"]) if bool(u.get("g_mem", false)) else wp.x,
		"sy": int(u["g_sy"]) if bool(u.get("g_mem", false)) else wp.y,
		"f76": f76, "fc": fc, "f39": 0, "f37": int(u.get("g_f37", 0)),
		"age": int(u.get("phase", 0)), "carry": int(u.get("carrying", 0)),
		"spd": spd, "ab": int(u.get("g_ab", 0)), "u65": int(u.get("unblocked", 0)),
		"face": face, "sub": sub, "owner": int(u["owner"]),
		"state": 0x0a, "cmd": bool(u.get("ordered", false)) or bool(u.get("crew_form", false)),
		"mark": false}
	_views[idx] = v
	_touched.append(v)
	return v


# Put a view's answers back on the person.
func _flush(v: Dictionary) -> void:
	var u: Dictionary = v["u"]
	var was: bool = bool(u.get("g_mem", false))
	var is_mem: bool = (int(v["f76"]) & Formations.FORM_MEMBER) != 0
	u["g_ab"] = int(v["ab"])
	u["unblocked"] = int(v["u65"]) if bool(u.get("ordered", false)) \
			or bool(u.get("crew_form", false)) or bool(u.get("wc_free", false)) else 0
	u["g_hop"] = (int(v["f76"]) & Formations.FORM_HOP) != 0
	u["g_f37"] = maxi(0, int(v["f37"]) - (1 if u["g_hop"] else 0))
	u["g_sx"] = int(v["sx"])
	u["g_sy"] = int(v["sy"])
	u["g_spd"] = int(v["spd"])
	# FUN_004e9e50's flag half: every re-aim this turn (the leader's slot
	# point, a drop's waypoint) sets `+0x0c |= 0x1000` and clears 0x80, so the
	# mover turns (snaps, with 0x200000) toward the new +0x57. Without it a
	# member steered only on the turn he joined and walked his old facing
	# after that, whatever the slot did.
	if (int(v["fc"]) & Formations.FC_STEER) != 0 and is_mem:
		u["flags"] = (int(u["flags"]) | PersonMoverO.F_STEER) & ~PersonMoverO.F_ANGLE
	if is_mem and not was:
		stats["joins"] += 1
		_enter(u, v)
	elif was and not is_mem:
		u["g_mem"] = false
		_leave(u)


# --- membership ------------------------------------------------------------------
# Joining: the cell glide stops where it is and the person becomes a free-
# positioned one (engine units), the way a fighter is.
func _enter(u: Dictionary, v: Dictionary) -> void:
	u["g_mem"] = true
	u["px"] = int(v["x"])
	u["py"] = int(v["y"])
	u["opx"] = int(v["x"])
	u["opy"] = int(v["y"])
	u["t"] = 1.0
	var c := Vector2i((int(v["x"]) >> 9) & 127, (int(v["y"]) >> 9) & 127)
	people.move_to(u, c.x, c.y)
	u["tx"] = c.x
	u["ty"] = c.y
	u.erase("sub")
	u.erase("from_off")
	u["facing"] = int(v["face"])
	u["fanim"] = "run"
	u.erase("drawn")
	# append (group_walk §4): `+0x0c |= 0x200000` (the facing snaps), point mode.
	u["flags"] = (int(u["flags"]) & ~PersonMoverO.F_ANGLE) | PersonMoverO.F_SNAP \
		| PersonMoverO.F_STEER
	u["side_t"] = 0
	u["blocked"] = 0


func _leave(u: Dictionary) -> void:
	u["g_hop"] = false
	if bool(u.get("wc_free", false)) and not bool(u.get("ew", false)) \
			and int(u.get("plan", -1)) >= 0 and u.has("px"):
		# A CREW walker stays on the construction free walk and keeps every
		# mover bit (the drop clears none; the instant turn 0x200000 lasts
		# until his next state entry, group_walk.md 5): FUN_004e9e50 steers
		# him back at his waypoint, +0x57 = +0x53, `|= 0x1000`, `&= ~0x80`.
		# He is still walking, so he wears the WALK pose (FUN_004d4f40, what the
		# drop runs). This walk is drawn from `fanim`, not from a cell glide:
		# clearing it here slid every crew into its site on the stand pose.
		u["g_f37"] = 0
		if int(u.get("speed", 0)) > 0:
			u["fanim"] = "run_wood" if int(u.get("carrying", 0)) > 0 else "run"
		u.erase("anim_frame")
		u["dest"] = crew_waypoint(u)
		u["flags"] = (int(u["flags"]) | PersonMoverO.F_STEER) & ~PersonMoverO.F_ANGLE
		return
	u["flags"] = int(u.get("flags", 0)) & ~(PersonMoverO.F_SNAP | PersonMoverO.F_SIDESTEP \
		| PersonMoverO.F_FOOT_ESCAPE | PersonMoverO.F_STEER)
	u["g_f37"] = 0
	u["fanim"] = ""
	u.erase("anim_frame")
	# The walker's DRAWN point goes even when a fight or a throw keeps px/py
	# (WalkCast.drop_drawn has the why).
	WalkCast.drop_drawn(u)
	# Another system may already own the position (a duel keeps the px/py the
	# member had - erasing it from under the fight is the "px" script error
	# CLAUDE.md records), so only a still-plain walker gives it back.
	if u.has("px") and int(u.get("fight", 0)) == 0 and not bool(u.get("thrown", false)) \
			and int(u.get("state", 0)) == Person.idle_state(int(u.get("subtype", 2))):
		# Keep him where he is DRAWN: the cell walk resumes (from_off) or an
		# idle stand uses `sub`, exactly as Main._order_unit does for a fighter.
		var fx := float(int(u["px"]) - 256) / 512.0
		var fy := float(int(u["py"]) - 256) / 512.0
		u["fx"] = fx
		u["fy"] = fy
		var so := Vector2(PopWorld.wrap_deltaf(float(u["gx"]), fx),
			PopWorld.wrap_deltaf(float(u["gy"]), fy))
		EngineWalk.keep_sub(u, so)        # the point kept, no bound (P101)
		u.erase("px")
		u.erase("py")
		u.erase("opx")
		u.erase("opy")
		u.erase("draw_px")
		u.erase("draw_py")
	# A re-route request raised by his engine walk (EngineWalk.waypoint_step /
	# PersonMover.sidestep, F_REROUTE) is served at the top of his NEXT turn by
	# Main._ew_reroute, which plans from his engine position. With px/py gone
	# he has none, and the request has nothing to re-plan (the steer bits above
	# are cleared too): drop it. (E28: 'px' on a Dictionary, levels 11 and 12.)
	if not u.has("px"):
		u["flags"] = int(u["flags"]) & ~PersonMoverO.F_REROUTE
	u["t"] = 1.0
	u["tx"] = u["gx"]
	u["ty"] = u["gy"]


# One step: the generic mover at the leader-given speed toward the slot
# (`dest`, point mode), the facing snapping. It refuses what the step test
# refuses and sidesteps - which drops him from the group (pass 1 of the leader).
func _step_member(u: Dictionary, v: Dictionary) -> void:
	var x := int(v["x"])
	var y := int(v["y"])
	u["opx"] = x
	u["opy"] = y
	var mv = people.mover
	mv.world = world if world != null else people._world
	mv.people = people
	if mv.world == null:
		return
	u["dest"] = Vector2i(int(v["sx"]) & 0xffff, int(v["sy"]) & 0xffff)
	u["speed"] = int(v["spd"])
	u["px"] = x
	u["py"] = y
	var c0 := Vector2i(int(u["gx"]), int(u["gy"]))
	mv.physics(u)
	v["x"] = int(u["px"])
	v["y"] = int(u["py"])
	v["u65"] = int(u.get("unblocked", 0))
	if int(u["gx"]) != c0.x or int(u["gy"]) != c0.y:
		u["tx"] = int(u["gx"])
		u["ty"] = int(u["gy"])


# --- the engine hooks -------------------------------------------------------------
func _at_cell(cx: int, cy: int) -> Array:
	var out: Array = []
	var l = people.cell_people(cx, cy)
	if l != null:
		for p in l:
			if not bool(p.get("dead", false)):
				out.append(int(p["thing"]))
	return out


func _create(owner: int, x: int, y: int):
	# A leader is a thing (10/1, FUN_004ed8a0 at 0x501946): with Main's pool a
	# full pool founds no group, as the engine's null create does.
	var pidx := -1
	if pool != null:
		pidx = pool.alloc(10, 1)
		if pidx < 0:
			return null
	var L := Formations.new_leader(f.next_idx, owner, x, y)
	L["pool"] = pidx
	f.next_idx += 1
	L["order"] = ThingOrder.stamp()
	L["t61"] = 0x20 + (int(people.rand()) & 0x1f)    # the init 0x500a30
	f.chain.push_front(L)                            # head-linked
	stats["founded"] += 1
	if log:
		print("FORMATION found L%d owner=%d at (%d,%d) turn=%d" % [int(L["idx"]), owner,
			x >> 9, y >> 9, turn_no])
	return L


# FUN_004d4f40(m): the walk pose AND the speed re-roll, `+0x5f = base + rand %
# max(base >> 2, 1)`, doubled under bloodlust (`+0x16 & 8`, 0x4d4fa5) — one
# game-RNG draw for every member a leader drops (0x4d4f6c..0x4d4fa9).
func _walk_pose(m: Dictionary) -> void:
	var u: Dictionary = m["u"]
	u["fanim"] = ""
	u["g_hop"] = false
	var base := int(speed_base.get(int(u.get("subtype", 2)), 48))
	var sp: int = base + int(people.rand()) % maxi(base >> 2, 1)
	if (int(u.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		sp *= 2
	u["speed"] = sp
	m["spd"] = sp


func _pose(m: Dictionary, row: int) -> void:
	var u: Dictionary = m["u"]
	u["fanim"] = {0: "stand", 1: "run", 4: "stand_wood", 5: "run_wood"}.get(row, "run")
	u.erase("anim_frame")
	m["f76"] = int(m["f76"]) & ~Formations.FORM_HOP      # the pose setter ends a hop


func _anim(m: Dictionary, _anim_id: int) -> void:
	var u: Dictionary = m["u"]
	u["fanim"] = "jump"
