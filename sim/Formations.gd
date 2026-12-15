extends RefCounted
#
# FORMATIONS — the group leader (thing type 10 subtype 1): people of one tribe
# and one subtype walking under a group-capable order the same way are pulled
# into a block, three abreast and up to four deep, 288 units apart.
#
# DECODED 2026-10-21 (docs/engine/decodes/group_walk.md), from D3DPopTB.exe:
# FUN_00501700 (the formations), FUN_00501000 (the leader's turn), FUN_005018c0
# (joining; with 00501ab0 / 00501c00 / 00501e90). Held case for case to the
# `group_formation`, `group_think` and `group_join` oracle fixtures
# (tests/formation_tests.gd).
#
# THE SHAPE. The routines run on plain dictionaries named after the engine's
# thing offsets, so the fixtures can drive them without a game around them.
# A MEMBER view (what the leader reads and writes of a person):
#   idx x y        thing index, position (+0x3d/+0x3f)
#   wx wy          the route waypoint (+0x53/+0x55)
#   sx sy          the immediate steer point (+0x57/+0x59), written by the leader
#   f76 fc         flag words +0x76 and +0x0c (0x20 member, 0x08 walks in
#                  formation, 0x80 mid-hop; 0x800 sidestep, 0x80000 airborne,
#                  0x200000 instant turn, 0x1000/0x80 the steer bits)
#   f39 f37 age    the animation frame bytes, the thing's own turn counter +0x2e
#   carry          +0x78 (carrying wood)
#   spd            +0x5f, the commanded speed
#   ab u65         +0xab (join cool-down), +0x65 (turns walked unblocked)
#   face sub owner state cmd mark
# A LEADER: idx owner sub x y wx wy heading pace form t61 t66 count free
#   slots[12] offs[24] (s8 dx, dy per slot, applied x16).
#
# What the CALLER supplies (the `ctx` fields below) is everything that is not
# this module's arithmetic: the thing table, the cell lists, the RNGs, the
# walk-pose / anim / delete hooks. The fixtures stub exactly the same calls.

const Phys = preload("res://sim/EnginePhysics.gd")
const Census = preload("res://sim/Census.gd")
const Flight = preload("res://sim/CameraFlight.gd")
const Idle = preload("res://sim/Idle.gd")

# --- the constants, each with its address ------------------------------------
const FORM_GROUP := 0x08          # +0x76: this order walks in formation
const FORM_MEMBER := 0x20         # +0x76: is in a group
const FORM_HOP := 0x80            # +0x76: mid-hop
const FC_SIDESTEP := 0x800        # +0x0c
const FC_AIRBORNE := 0x80000      # +0x0c (with 0x800: the leader's "busy")
const FC_INSTANT_TURN := 0x200000 # +0x0c, set by append; the person mover skips its turn clamp on it (0x4e6e7c, D14)
const FC_STEER := 0x1000          # +0x0c, FUN_004e9e50 sets it...
const FC_STEER_CLR := 0x80        # ...and clears this
const ARRIVE_BOX := 0x238         # drop: near his own waypoint (both axes, strict)
const BEND_MAX := 0x71            # adiff beyond which his route bends away
const SLOT_FAR2 := 0x400000       # dist2 from his slot (4 cells)
const SLOT_NEAR := 0x48           # "at his slot" box
const JOIN_UNBLOCKED := 0x18      # (s8)+0x65 turns walked unblocked
const JOIN_RETRY := 0x18          # +0xab after a join attempt, and after a drop
const JOIN_BOX := 0x838           # an existing leader this close (no fold)
const JOIN_SLOT_TEST := 0x40      # dist2(L.wp, slot) - dist2(wp, pos) <=
const FULL := 0xb                 # append refuses at free >= 11
const BLOCK_PITCH := 0x12         # 288 units / 16
const ARROW_TURNS := 0x40
# *_JUMP (row 7, [0x5a6dce + 2*sub]) and *_STAND_WOOD (row 4, [0x5a6d98 + 2*sub]).
const ANIM_JUMP := {2: 38, 3: 39, 4: 40, 5: 41, 6: 42, 7: 20}
const ANIM_STAND_WOOD := {2: 43, 3: 44, 4: 45, 5: 46, 6: 47}

# --- what the caller wires ---------------------------------------------------
var chain: Array = []                       # leaders, list head first
var thing: Callable = Callable()            # (idx) -> member view | null
var at_cell: Callable = Callable()          # (cx, cy) -> [idx] in the cell's list order
var rand: Callable = Callable()             # the game RNG, whole word
var vrand: Callable = Callable()            # the RENDER RNG (the hop roll)
var speed_base: Callable = Callable()       # (member) -> movement-class speed word
var walk_pose: Callable = Callable()        # FUN_004d4f40(m): walk pose + speed roll
var pose: Callable = Callable()             # FUN_004d3ff0(m, row)
var anim: Callable = Callable()             # FUN_004d4040(m, anim id)
var hop_frames: Callable = Callable()       # (m) -> the selector's frame byte
var delete_leader: Callable = Callable()    # FUN_004edcf0(L)
var create: Callable = Callable()           # FUN_004ed8a0(owner, x, y) -> leader | null
var next_idx := 1000                        # leader thing indices made by _create


static func s8(v: int) -> int:
	v &= 0xff
	return v - 256 if v >= 128 else v


static func tdiv(a: int, b: int) -> int:
	return a / b                            # GDScript int division truncates toward 0


# |a - b| on the two words read as SIGNED 16-bit, with NO torus fold - the engine's
# box tests compare movsx'd words (a pair straddling 0x8000 is 0x10000 apart, not
# near: group_think cases 42/202/429/533/564 are the witnesses).
# `o` is the level file's origin on that axis (EnginePhysics.file_origin): the
# words are read as the engine's FILE-frame movsx.
static func _d(a: int, b: int, o := 0) -> int:
	return absi(Phys.s16(a - o) - Phys.s16(b - o))


# --- FUN_00501700: the slot offsets ------------------------------------------
static func arrow_table() -> Array:
	# 0x5d6bc8, twelve (a, b) s16 pairs (group_walk.md 6; the fixture carries
	# the table it was read from, and the test compares).
	return [[0, 0], [-8, -8], [8, -8], [-16, -16], [16, -16], [-24, -24],
		[24, -24], [0, -24], [-8, -24], [8, -24], [-16, -24], [16, -24]]


static func make_offsets(L: Dictionary) -> void:
	var offs: Array = []
	offs.resize(24)
	var h: int = int(L["heading"]) & 0x7ff
	if int(L["form"]) == 1:
		var S: int = Phys.sin16(h)
		var C: int = Phys.sin16((h + 0x200) & 0x7ff)
		var tbl: Array = arrow_table()
		for k in range(12):
			var a: int = int(tbl[k][0])
			var b: int = int(tbl[k][1])
			offs[2 * k] = s8((S * b + C * a) >> 16)
			offs[2 * k + 1] = s8((C * b - S * a) >> 16)
	else:
		var lx: int = int(L["x"])
		var ly: int = int(L["y"])
		for r in range(4):
			var R := Vector2i(lx, ly)
			if r > 0:
				R = Phys.move(lx, ly, (h + 0x400) & 0x7ff, BLOCK_PITCH * r)
			var left := Phys.move(R.x, R.y, (h - 0x200) & 0x7ff, BLOCK_PITCH)
			var right := Phys.move(R.x, R.y, (h + 0x200) & 0x7ff, BLOCK_PITCH)
			offs[6 * r] = s8(R.x - lx)
			offs[6 * r + 1] = s8(R.y - ly)
			offs[6 * r + 2] = s8(left.x - lx)
			offs[6 * r + 3] = s8(left.y - ly)
			offs[6 * r + 4] = s8(right.x - lx)
			offs[6 * r + 5] = s8(right.y - ly)
	L["offs"] = offs


# The point of slot k: L.pos + 16 * offset.
static func slot_point(L: Dictionary, k: int) -> Vector2i:
	return Vector2i((int(L["x"]) + 16 * int((L["offs"] as Array)[2 * k])) & 0xffff,
		(int(L["y"]) + 16 * int((L["offs"] as Array)[2 * k + 1])) & 0xffff)


static func first_free(L: Dictionary) -> int:
	var slots: Array = L["slots"]
	for k in range(12):
		if int(slots[k]) == 0:
			return k
	return 12


# FUN_004e9e50: steer at a point. Only +0x57 (and two flag bits) change.
static func steer(m: Dictionary, pt: Vector2i) -> void:
	m["sx"] = pt.x
	m["sy"] = pt.y
	m["fc"] = (int(m["fc"]) | FC_STEER) & ~FC_STEER_CLR


# atan of (waypoint - position) the way every caller here takes it.
static func route_bearing(m: Dictionary) -> int:
	return Phys.bearing(Phys.s16(int(m["wx"]) - int(m["x"])),
		Phys.s16(int(m["wy"]) - int(m["y"])))


static func new_leader(idx: int, owner: int, x: int, y: int) -> Dictionary:
	var slots: Array = []
	slots.resize(12)
	slots.fill(0)
	var L := {"idx": idx, "owner": owner, "sub": 0, "x": x, "y": y, "wx": 0,
		"wy": 0, "heading": 0, "pace": 0, "form": 0, "t61": 0, "t66": 0,
		"count": 0, "free": 0, "slots": slots, "offs": [], "dead": false}
	make_offsets(L)
	return L


# --- FUN_00501000: the leader's turn -----------------------------------------
func think(L: Dictionary) -> void:
	var slots: Array = L["slots"]
	var n0: int = int(L["count"])
	var seen := 0
	var busy := false
	for k in range(12):
		if seen >= n0:
			break
		if int(slots[k]) == 0:
			continue
		seen += 1
		var m = thing.call(int(slots[k]))
		var drop: bool = m == null
		if not drop:
			drop = (int(m["f76"]) & FORM_MEMBER) == 0
		if not drop and (int(m["fc"]) & (FC_SIDESTEP | FC_AIRBORNE)) != 0:
			busy = true
			drop = true
		if not drop:
			drop = _d(int(m["wx"]), int(m["x"]), Phys.file_origin.x) < ARRIVE_BOX \
				and _d(int(m["wy"]), int(m["y"]), Phys.file_origin.y) < ARRIVE_BOX
		if not drop:
			drop = Flight.adiff(route_bearing(m), int(L["heading"])) > BEND_MAX
		if not drop:
			var S := slot_point(L, k)
			drop = Census.sq_dist(int(m["x"]), int(m["y"]), S.x, S.y) > SLOT_FAR2
		if drop:
			_drop_member(L, k, m)
	if int(L["count"]) <= 1:
		# DISBAND: the same drop for every member that is left.
		for k in range(12):
			if int(slots[k]) != 0:
				_drop_member(L, k, thing.call(int(slots[k])))
		return
	if busy and int(L["t61"]) < 0x28:
		L["t61"] = 0x28
	if int(L["t66"]) != 0:
		L["t66"] = int(L["t66"]) - 1
		if int(L["t66"]) == 0:                       # the arrowhead is over
			var r: int = int(rand.call())
			L["form"] = 0
			L["t61"] = (r & 7) + 0x18
			make_offsets(L)
	if int(L["t61"]) != 0:
		L["t61"] = int(L["t61"]) - 1
		if int(L["t61"]) == 0:                       # one roll per expiry
			var r2: int = int(rand.call())
			if (r2 & 7) == 2:
				L["t66"] = ARROW_TURNS
				L["form"] = 1
				make_offsets(L)
	if int(L["count"]) < n0:                         # someone left: close ranks
		for col in range(3):
			_compact(L, col)
		if int(slots[0]) == 0:
			for c in [1, 2]:
				if int(slots[c]) != 0:
					slots[0] = slots[c]
					slots[c] = 0
					_compact(L, c)
					break
		for k in range(12):
			if int(slots[k]) != 0:
				var mm = thing.call(int(slots[k]))
				if mm != null:
					steer(mm, slot_point(L, k))
	var head = thing.call(int(slots[0])) if int(slots[0]) != 0 else null
	var near := false
	if head != null:
		near = _d(int(L["x"]), int(head["x"]), Phys.file_origin.x) < SLOT_NEAR \
			and _d(int(L["y"]), int(head["y"]), Phys.file_origin.y) < SLOT_NEAR
	for k in range(12):                              # pass 2: pace and pose
		if int(slots[k]) == 0:
			continue
		var m2 = thing.call(int(slots[k]))
		if m2 == null:
			continue
		var S2 := slot_point(L, k)
		var base: int = int(speed_base.call(m2))
		if _d(S2.x, int(m2["x"]), Phys.file_origin.x) < SLOT_NEAR and _d(S2.y, int(m2["y"]), Phys.file_origin.y) < SLOT_NEAR:
			m2["spd"] = int(L["pace"]) if near else 0
		else:
			m2["spd"] = base + tdiv(base, 2)
		var carrying: bool = int(m2["carry"]) != 0
		if int(m2["spd"]) == 0:
			pose.call(m2, 4 if carrying else 0)
		elif (int(m2["f76"]) & FORM_HOP) != 0:
			if int(m2["f39"]) == 0 and int(m2["f37"]) == 0:
				pose.call(m2, 5 if carrying else 1)
		elif (int(m2["age"]) & 0x7f) != 0:
			pose.call(m2, 5 if carrying else 1)
		elif (int(vrand.call()) & 3) != 0:
			pose.call(m2, 5 if carrying else 1)
		elif not carrying:
			anim.call(m2, int(ANIM_JUMP.get(int(m2["sub"]), 20)))
			m2["f39"] = 0
			m2["f37"] = int(hop_frames.call(m2))
			m2["f76"] = int(m2["f76"]) | FORM_HOP
		else:
			anim.call(m2, int(ANIM_STAND_WOOD.get(int(m2["sub"]), 43)))
			m2["f76"] = int(m2["f76"]) | FORM_HOP
	if near:
		var np := Phys.move(int(L["x"]), int(L["y"]), int(L["heading"]), int(head["spd"]))
		L["x"] = np.x
		L["y"] = np.y
		for k in range(12):
			if int(slots[k]) != 0:
				var m3 = thing.call(int(slots[k]))
				if m3 != null:
					steer(m3, slot_point(L, k))


# One member leaves (pass 1's drop; the disband runs it for everyone).
func _drop_member(L: Dictionary, k: int, m) -> void:
	var slots: Array = L["slots"]
	if m != null:
		m["ab"] = JOIN_RETRY
		if (int(m["f76"]) & FORM_MEMBER) != 0:
			m["f76"] = int(m["f76"]) & ~FORM_MEMBER
			walk_pose.call(m)
		steer(m, Vector2i(int(m["wx"]), int(m["wy"])))
	slots[k] = 0
	L["count"] = int(L["count"]) - 1
	L["free"] = first_free(L)
	if int(L["count"]) == 0:
		L["dead"] = true
		delete_leader.call(L)


# FUN_00502060: pull a column's members forward, row 0 first.
static func _compact(L: Dictionary, col: int) -> void:
	var slots: Array = L["slots"]
	var held: Array = []
	for r in range(4):
		if int(slots[col + 3 * r]) != 0:
			held.append(slots[col + 3 * r])
	for r in range(4):
		slots[col + 3 * r] = held[r] if r < held.size() else 0
	L["free"] = first_free(L)


# --- FUN_005018c0: joining ----------------------------------------------------
func join(p: Dictionary) -> void:
	if (int(p["f76"]) & FORM_MEMBER) != 0:
		return
	if int(p["ab"]) != 0:
		p["ab"] = int(p["ab"]) - 1
		return
	if int(p["spd"]) == 0:
		return
	if (int(p["fc"]) & FC_SIDESTEP) != 0:
		return
	if s8(int(p["u65"])) < JOIN_UNBLOCKED:
		return
	p["ab"] = JOIN_RETRY
	var ex = _find_leader(p)
	if ex != null:
		_append(ex, p)
		return
	var q = _partners(p)
	var L = null
	if q != null:
		L = create.call(int(q["owner"]), int(q["x"]), int(q["y"]))
		if L != null:
			L["wx"] = q["wx"]
			L["wy"] = q["wy"]
			L["heading"] = Phys.bearing(Phys.s16(int(q["wx"]) - int(L["x"])),
				Phys.s16(int(q["wy"]) - int(L["y"])))
			L["sub"] = q["sub"]
			make_offsets(L)
			var base: int = int(speed_base.call(q))
			L["pace"] = base + tdiv(base, 16)
			_append(L, q)
	_sweep(L, q, p)


# `append(L, m)` (inlined three times in the engine).
func _append(L: Dictionary, m: Dictionary) -> void:
	if int(L["free"]) >= FULL:
		return
	var slots: Array = L["slots"]
	slots[int(L["free"])] = int(m["idx"])
	L["count"] = int(L["count"]) + 1
	L["free"] = first_free(L)
	m["fc"] = int(m["fc"]) | FC_INSTANT_TURN
	m["f76"] = int(m["f76"]) | FORM_MEMBER
	m["spd"] = tdiv(int(L["pace"]), 2)


# FUN_00501ab0: an existing formation this walker can fall in behind.
func _find_leader(p: Dictionary):
	var d0: int = Census.sq_dist(int(p["wx"]), int(p["wy"]), int(p["x"]), int(p["y"]))
	for L in chain:
		if bool(L.get("dead", false)) or int(L["owner"]) != int(p["owner"]):
			continue
		if int(L["sub"]) != int(p["sub"]):
			continue
		if absi(Phys.fx(int(L["x"])) - Phys.fx(int(p["x"]))) >= JOIN_BOX \
				or absi(Phys.fy(int(L["y"])) - Phys.fy(int(p["y"]))) >= JOIN_BOX:
			continue
		if Flight.adiff(int(L["heading"]), int(p["face"])) >= BEND_MAX:
			continue
		if int(L["free"]) >= FULL:
			continue
		var S := slot_point(L, int(L["free"]))
		if Census.sq_dist(int(L["wx"]), int(L["wy"]), S.x, S.y) - d0 <= JOIN_SLOT_TEST:
			return L
	return null


# FUN_00501c00: who else is walking this way (rings 0..3, centre cell twice).
func _partners(p: Dictionary):
	var b: int = route_bearing(p)
	var cx: int = (int(p["x"]) >> 9) & 127
	var cy: int = (int(p["y"]) >> 9) & 127
	var count := 0
	var best = null
	var best_d := 0
	for off in Idle.walk(0, 3, 0):
		for idx in at_cell.call((cx + off.x) & 127, (cy + off.y) & 127):
			var m = thing.call(int(idx))
			if m == null or int(m["owner"]) != int(p["owner"]) or int(m["sub"]) != int(p["sub"]):
				continue
			if int(m["state"]) != 0x0a or not bool(m["cmd"]):
				continue
			if (int(m["f76"]) & FORM_MEMBER) != 0 or (int(m["f76"]) & FORM_GROUP) == 0:
				continue
			if Flight.adiff(route_bearing(m), b) >= BEND_MAX:
				continue
			count += 1
			m["mark"] = true
			var dd: int = Flight.dist(int(m["x"]), int(m["y"]), int(m["wx"]), int(m["wy"]))
			if best == null or dd < best_d:
				best = m
				best_d = dd
	return best if count > 1 else null


# FUN_00501e90: clear q's mark, then sweep the marked in (appending when L).
func _sweep(L, q, p: Dictionary) -> void:
	if q != null:
		q["mark"] = false
	var cx: int = (int(p["x"]) >> 9) & 127
	var cy: int = (int(p["y"]) >> 9) & 127
	for off in Idle.walk(0, 3, 0):
		for idx in at_cell.call((cx + off.x) & 127, (cy + off.y) & 127):
			var m = thing.call(int(idx))
			if m != null and bool(m.get("mark", false)):
				m["mark"] = false
				if L != null:
					_append(L, m)
