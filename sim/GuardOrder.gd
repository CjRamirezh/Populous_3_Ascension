extends RefCounted
#
# THE GUARD ORDER (command 0xb) — docs/engine/combat.md §21, decodes/guard_order.md.
#
#   person_turn   FUN_00519f10  the person's handler, one turn   (oracle `guard_turn`)
#   markers       FUN_005027e0 / FUN_005028b0  the invisible marker and its
#                 every-other-turn 7x7 search
#   ring pass     FUN_004ef7f0  the circle of slots round a marker
#
# `person_turn` is a PURE function over a person view (the engine's fields by
# name) and is held to the exe case for case by test_engine_oracle. The rest is
# the live module: markers, the ring, and `step`, which PersonCommands calls for
# a person whose head command is 0xb.
#
# HOW A GUARD ORDER WORKS (combat.md §21.0): the order STARTS as an attack —
# sub-state 0 runs the generic attack handler (sim/AttackStates.gd) over the
# order's 7x7 square; only when that finds nothing does he go to his slot on the
# marker's ring (sub-state 1), stand there (2) and wave when it is his turn (3).
# From then on the marker's 7x7 search is what sends him back into sub-state 0.
#
# DEPARTURES, all ours:
#   * With Main's point walker wired (`steer`, `pos_of`) positions are engine
#     units and the ring's send-to-slot is FUN_004e9dd0 — straight at the slot
#     point, re-pointed every turn the slot is 12+ units off (guard_order.md
#     §3.2). Without it (test rigs, `--gfx walker=glide`) positions are cells,
#     "within 12 units of the slot" is "standing on the slot's CELL" (the view
#     snaps x,y onto the goal then) and the guard walks the slot's cell.
#   * Our point walker is re-pointed in place rather than restarted. Its speed
#     is the sub-state-1 entry's roll (`guard_spd`, FUN_004d4f40 at 0x51a031),
#     made on every entry as the engine does (2026-11-14).
#   * One marker is shared by every guard of (owner, cell); the engine makes one
#     per order record and the ring pass pools them by cell and owner, which is
#     the same set of guards.
#   * Selector bytes: +0x37 (selector[+1]) is only written, nothing reads it here.
#
# BUILT combat.md §21.8 step 4 (2026-10-21): GameAISim._tick_guard issues real 0xb
#   orders (Main._ai_order_guard: A then B queued), gathers Ghost Army ghosts for
#   GUARD_WITH_GHOSTS, and `turn()` below cancels a 0xb whose cell turns
#   unwalkable, the next queued command taking over. `special_done()` is the
#   between-markers advance, triggered by the drum-tower alarm (22.12).
# BUILT combat.md §21.8 step 5: Armageddon's charge (Armageddon._charge,
#   FUN_00478500) calls `order(p, cell, 14, 14, true)` at queue slot 0 through
#   Main's armageddon.order_guard hook.

const Person = preload("res://sim/Person.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const SpellRange = preload("res://sim/SpellRange.gd")
const Spy = preload("res://sim/Spy.gd")
const PopWorldG = preload("res://sim/World.gd")

const CMD_GUARD := 0xb

const NEAR := 12                       # FUN_00432da0(.., 6, .., 6)
const FACE_BIAS := 0x200
const LEASH_EXTRA := 2                 # (marker[+0x76] + 2) << 8
const LEASH_MASK := 0xf
const AREA_FORCED := 6                 # +8/+9 outside Armageddon
const MARKER_R := 6                    # marker[+0x76], always
const RING_R0 := 0x260
const RING_RMIN := 0x98
const RING_STEP := 0x39
const RING_BLOCKED := 0xe0
const RING_ROT := 0x2d
const SEARCH_R := 6                    # half-cells -> 7x7 cells
const COUNT_HALF := 4                  # the 9x9 guard count window
const STATE_ENTRY_MASK := 0xf51f       # FUN_004d2740 at 0x4d282a, `and word [+0x76]`
const TICK256_EVERY := 256             # FUN_0043d050 on `+0x2e & 0xff == 0` (0x519f10)

# sub-states of the person handler (person[+0xa9])
const S_FIGHT := 0
const S_GO := 1
const S_STATION := 2
const S_WAVE := 3

# ring states (marker[+0x2d])
const R_IDLE := 0
const R_ROTATE := 1
const R_CONTRACT := 2
const R_EXPAND := 3
const R_WAVE := 4

# VELE rows of the guard wave's pair (`0x5a6d98` with +0x78, `0x5a6dce` without)
const WAVE_ROW_W78 := 4
const WAVE_ROW := 7

var people = null
var world = null
var tick256: Callable = Callable()      # (cell: Vector2i) - FUN_0043d050
var combat = null                      # sim/Combat.gd (search, states, anim lengths)
var walk: Callable = Callable()        # (p, cell: Vector2i) -> void   (Main._cmd_walk)
var halt: Callable = Callable()        # (p) -> void                   (FUN_004d4ee0)
var walkable: Callable = Callable()    # (cx, cy) -> bool              (FUN_0043d960)
var dest: Callable = Callable()        # (p) -> null | Vector2i  his walk's destination (+0x4f)
var steer: Callable = Callable()       # (p, pt: Vector2i) -> bool  FUN_004e9dd0: straight at a point
var pos_of: Callable = Callable()      # (p) -> Vector2i  his engine position (+0x3d/+0x3f)

var markers: Dictionary = {}           # id -> marker
var pool = null                        # Main's ThingPool (audit E5)
var _by_cell: Dictionary = {}          # (owner, cell key) -> id
var _next_marker := 33
var turn_no := 0
var events: Array = []


# =============================================================================
# FUN_00519f10 — THE PERSON'S HANDLER (pure; oracle `guard_turn`)
# =============================================================================

# v: the person, by the engine's field names:
#   sub (+0xa9), enter (+0x76 & 0x100 / +0x77 & 1), f76, ptype (+0x2b), b2
#   (+0xb2), x y (+0x3d/+0x3f), gx gy (+0x4f/+0x51), f0c, turn (+0x2e, a byte),
#   w78, sel (+0x3a), plus the stored fields it writes: f57 f5d f26 f5f f37 f39
#   f2d aa.
# order: {"m": order[+4], "cell": word, "r8", "r9"}.
# env: {"marker": Callable(id) -> null | {x, y, dead, flag, rad},
#       "create": Callable() -> null | marker id (FUN_004ed8a0 over the record),
#       "attack": Callable() -> bool (FUN_0051a2a0 done),
#       "call": Callable(name, arg) (stop / go / route / tick256 / anim),
#       "anim_row": Callable(ptype, w78) -> anim id,
#       "anim_turns": Callable(anim, sel) -> frames * (selector[+3] + 1),
#       "sel_b1": Callable(sel) -> selector[+1] (signed)}
# Returns 0 — the only return in the exe: a guard order never completes.
static func person_turn(v: Dictionary, order: Dictionary, env: Dictionary) -> int:
	var call_fn: Callable = env["call"]
	v["f76"] = int(v["f76"]) | 8
	if int(v["sub"]) == S_FIGHT:
		if bool(v["enter"]):
			v["enter"] = false
			v["f2d"] = 0
			v["f0c"] = int(v["f0c"]) | 0x40000000
			v["fresh_attack"] = true
		call_fn.call("attack", null)
		if bool(env["attack"].call()):
			_to(v, S_GO)
	else:
		v["f76"] = int(v["f76"]) & ~8
		if int(order["m"]) == 0:
			call_fn.call("create", null)
			var made = env["create"].call()
			if made != null:
				order["m"] = int(made)
		var m = null
		if int(order["m"]) != 0:
			m = env["marker"].call(int(order["m"]))
			if m != null and bool(m["dead"]):
				m = null
		if m == null:
			call_fn.call("stop", null)
			_to(v, S_GO)
		else:
			if int(m["flag"]) != 0 and (int(v["ptype"]) != Person.M_PERSON_SUPER_WARRIOR \
					or int(v["b2"]) == 0):
				_to(v, S_FIGHT)
			match int(v["sub"]):
				S_GO:
					if bool(v["enter"]):
						v["enter"] = false
						call_fn.call("go", null)
					if _near(v):
						_to(v, S_STATION)
						v["f5f"] = 0
				S_STATION:
					if bool(v["enter"]):
						v["enter"] = false
						call_fn.call("stop", null)
						var dx := Phys.s16(int(m["x"]) - int(v["x"]))
						var dy := Phys.s16(int(m["y"]) - int(v["y"]))
						var a := (Phys.atan_engine(dx, -dy) - FACE_BIAS) & 0x7ff
						if (int(v["f0c"]) & 0x80) != 0:
							v["f57"] = a
						v["f5d"] = a
						v["f26"] = (a + (0x400 if (int(v["f0c"]) & 0x8000) != 0 else 0)) & 0x7ff
					if (int(v["turn"]) & LEASH_MASK) == 0 \
							and SpellRange.distance(int(v["x"]), int(v["y"]), int(m["x"]), int(m["y"])) \
								> ((int(m["rad"]) + LEASH_EXTRA) << 8):
						call_fn.call("route", Vector2i(int(m["x"]), int(m["y"])))
						_to(v, S_GO)
					if not _near(v):
						_to(v, S_GO)
				S_WAVE:
					if bool(v["enter"]):
						v["enter"] = false
						var aid: int = int(env["anim_row"].call(int(v["ptype"]), int(v["w78"])))
						call_fn.call("anim", aid)
						if int(v["w78"]) == 0:
							v["f39"] = 0
							v["f37"] = int(env["sel_b1"].call(int(v["sel"])))
						v["f76"] = int(v["f76"]) | 0x80
						v["aa"] = int(env["anim_turns"].call(aid, int(v["sel"]))) & 0xff
					v["aa"] = (int(v["aa"]) - 1) & 0xff
					var sb: int = int(v["aa"]) - 256 if int(v["aa"]) >= 128 else int(v["aa"])
					if sb <= 0:
						_to(v, S_STATION)
					if not _near(v):
						_to(v, S_GO)
	if (int(v["turn"]) & (TICK256_EVERY - 1)) == 0:
		call_fn.call("tick256", null)
	return 0


static func _to(v: Dictionary, sub: int) -> void:
	v["sub"] = sub
	v["enter"] = true


static func _near(v: Dictionary) -> bool:
	return absi(Phys.s16(int(v["gx"]) - int(v["x"]))) < NEAR \
		and absi(Phys.s16(int(v["gy"]) - int(v["y"]))) < NEAR


# =============================================================================
# THE RING — pure pieces of FUN_004ef7f0 §3
# =============================================================================

# The slots round a marker: n of them at radius `r74`, rotated by `a26`, pulled
# in where the 3x3 round it is not walkable. `blocked` is the nine-cell mask in
# the engine's order ((-1,+1), (0,+1), (+1,+1), (+1,0), (+1,-1), (0,-1),
# (-1,-1), (-1,0), centre).
static func ring_slots(mx: int, my: int, n: int, r74: int, a26: int, blocked: Array) -> Array:
	if n <= 0:
		return []
	var any := false
	for b in blocked:
		any = any or bool(b)
	var rq := [r74, r74, r74, r74]
	if any:
		var quads := [[0, 1, 2], [2, 3, 4], [6, 5, 4], [0, 7, 6]]
		for q in range(4):
			for ci in quads[q]:
				if bool(blocked[ci]):
					rq[q] = RING_BLOCKED
	return ring_layout(n, a26, r74, not any, rq, mx, my)


# Block 0x4f00a7..0x4f0261 of FUN_004ef7f0 (guard_order.md 3.1, oracle
# c1_ring_slots, 1500 layouts). All-clear: every slot at radius r74. Otherwise
# slot angle a is in quadrant q = a >> 9 whose radius r0 is blended toward the
# next quadrant's r1 by the fraction (a & 0x1ff)/512 with a TRUNCATING signed
# divide (cdq; and edx,0x1ff; add; sar 9); when r0 != r1 one axis is then
# clamped to m = min(r0, r1) — the axis at the quadrant's START when its own
# radius is the small one (jump table 0x4f0434), at its END when the next
# quadrant's is (0x4f0444) — so the ring is flattened against a blocked side.
static func ring_layout(n: int, a26: int, r74: int, allclear: bool, rq: Array,
		mx: int, my: int) -> Array:
	var out: Array = []
	if n <= 0:
		return out
	var step := 0x800 / n
	var a := a26 & 0x7ff
	for _k in range(n):
		var dx := 0
		var dy := 0
		if allclear:
			dx = (Phys.sin16(a) * r74) >> 16
			dy = (Phys.cos16(a) * r74) >> 16
		else:
			var q := a >> 9
			var r0: int = rq[q]
			var r1: int = rq[(q + 1) & 3]
			if r0 == r1:
				dx = (Phys.sin16(a) * r0) >> 16
				dy = (Phys.cos16(a) * r0) >> 16
			else:
				var num: int = (r1 - r0) * (a & 0x1ff)
				var r: int = r0 + (num / 512)         # GDScript int division truncates toward zero
				dx = (Phys.sin16(a) * r) >> 16
				dy = (Phys.cos16(a) * r) >> 16
				var m: int = mini(r0, r1)
				if m == r0:
					match q:
						0: dy = mini(dy, m)
						1: dx = mini(dx, m)
						2: dy = maxi(dy, -m)
						3: dx = maxi(dx, -m)
				else:
					match q:
						0: dx = mini(dx, m)
						1: dy = maxi(dy, -m)
						2: dx = maxi(dx, -m)
						3: dy = mini(dy, m)
		out.append(Vector2i((mx + dx) & 0xffff, (my + dy) & 0xffff))
		a = (a + step) & 0x7ff
	return out


# =============================================================================
# MARKERS
# =============================================================================

static func cell_centre(c: Vector2i) -> Vector2i:
	return Vector2i(((c.x & 127) << 9) + 256, ((c.y & 127) << 9) + 256)


func marker_for(owner: int, cell: Vector2i) -> Dictionary:
	var key := (owner << 20) | ((cell.y & 127) << 7) | (cell.x & 127)
	if _by_cell.has(key) and markers.has(int(_by_cell[key])):
		return markers[int(_by_cell[key])]
	var cc := cell_centre(cell)
	var m := {"id": _next_marker, "owner": owner, "cell": Vector2i(cell.x & 127, cell.y & 127),
		"x": cc.x, "y": cc.y, "rad": MARKER_R, "flag": 0, "dead": false,
		"r74": RING_R0, "a26": 0, "state": R_IDLE, "enter": true, "t79": 6, "t7a": 0,
		"count": -1, "slots": [], "guards": [], "turn": -1, "lastn": -1}
	_next_marker += 1
	# The marker is a thing (10/10, the command start 0x4330ff; ThingPool).
	m["pool"] = pool.alloc(10, 10) if pool != null else -1
	markers[int(m["id"])] = m
	_by_cell[key] = int(m["id"])
	return m


func _drop_marker(m: Dictionary) -> void:
	m["dead"] = true
	if pool != null:
		pool.kill(int(m.get("pool", -1)))
	markers.erase(int(m["id"]))
	_by_cell.erase((int(m["owner"]) << 20) | ((m["cell"].y & 127) << 7) | (m["cell"].x & 127))


# FUN_005028b0's search: the person scan's rule over a 7x7 block round the
# marker as its owner, no buildings (flagA off), melee members never count
# (Combat.is_target already refuses them), the disguise pair and invisibility
# included — but flagB is ON (`push 1` at 0x5028e6), so a MELEE thing on the
# block is a hit whatever its tribes (FUN_0051eab0 0x51ecd9). Only the low
# byte survives, so it is a flag.
func marker_search(m: Dictionary) -> int:
	if combat == null:
		return 0
	var me := {"gx": int(m["cell"].x), "gy": int(m["cell"].y), "owner": int(m["owner"]),
		"subtype": Person.M_PERSON_BRAVE, "flags": 0, "flags2": 0, "state": Person.STATE_IDLE,
		"health": 1, "fight": 0}
	return 1 if combat.search(me, SEARCH_R, false, true) != null else 0


# =============================================================================
# THE LIVE MODULE
# =============================================================================

# Give `p` an order 0xb at `cell`. +8/+9 are forced to 6 unless Armageddon is
# running (0x433070..0x433115). Returns the command record (already pushed by
# the caller's PersonCommands, see `new_command`).
static func new_command(cell: Vector2i, r8 := AREA_FORCED, r9 := AREA_FORCED,
		armageddon := false) -> Dictionary:
	if not armageddon:
		r8 = AREA_FORCED
		r9 = AREA_FORCED
	return {"type": CMD_GUARD, "sub": 0, "entry": true, "age": 0, "cell": cell,
		"r8": r8, "r9": r9, "m": 0, "gsub": S_FIGHT, "genter": true, "f76": 0,
		"f5f": 0, "f57": 0, "f5d": 0, "f26": 0, "f37": 0, "f39": 0, "f2d": 0, "aa": 0,
		"goal": null, "slot": -1, "special": false}


# Order p to guard `cell` right now (a fresh command replaces his queue, as a
# player order does). `pc` is the PersonCommands.
func order(pc, p: Dictionary, cell: Vector2i, r8 := AREA_FORCED, r9 := AREA_FORCED,
		armageddon := false) -> Dictionary:
	pc.clear(p)
	p["rethink"] = true                  # FUN_004ba9b0 sets +0x0c & 0x10 (combat.md 22.8)
	var c := new_command(cell, r8, r9, armageddon)
	pc.push(p, c)
	return c


# Every guard order a person holds, for the ring and the pruning.
func _guards_of(m: Dictionary) -> Array:
	var out: Array = []
	for p in (m["guards"] as Array):
		if bool(p.get("dead", false)):
			continue
		var h: Array = p.get("cmds", [])
		if h.is_empty() or int(h[0]["type"]) != CMD_GUARD or int(h[0]["m"]) != int(m["id"]):
			continue
		out.append(p)
	return out


func turn() -> void:
	turn_no += 1
	events.clear()
	for id in markers.keys():
		var m: Dictionary = markers[id]
		# FUN_00436db0's cancel of a 0xb whose cell turned unwalkable.
		for gp in (m["guards"] as Array).duplicate():
			if not bool(gp.get("dead", false)):
				cancel_if_blocked(null, gp)
		m["guards"] = _guards_of(m)
		if (m["guards"] as Array).is_empty():
			_drop_marker(m)
			continue
		if (turn_no & 1) == 0:
			m["flag"] = marker_search(m)
		_ring_pass(m)


func _cell_walkable(cx: int, cy: int) -> bool:
	if walkable.is_valid():
		return bool(walkable.call(cx, cy))
	if combat != null:
		return combat.point_block(cx * 512 + 256, cy * 512 + 256) == 0
	return true


func _rand() -> int:
	return int(people.rand()) if people != null else 0


# FUN_004ef7f0 for one marker (guard_order.md §3).
func _ring_pass(m: Dictionary) -> void:
	var cell: Vector2i = m["cell"]
	var list: Array = []
	if int(m["flag"]) == 0:
		for p in (m["guards"] as Array):
			var c: Dictionary = (p["cmds"] as Array)[0]
			if int(c["gsub"]) == S_FIGHT or int(p.get("fight", 0)) != 0 or p.get("attack") != null:
				continue
			if absi(((int(p["gx"]) - cell.x + 64) & 127) - 64) > COUNT_HALF \
					or absi(((int(p["gy"]) - cell.y + 64) & 127) - 64) > COUNT_HALF:
				continue
			list.append(p)
	var total: int = list.size()
	var changed: bool = total != int(m["lastn"])
	m["lastn"] = total
	if total == 0:
		return
	# the ring state (jump table 0x4f0410)
	var st: int = int(m["state"])
	# `edx = 1` before the switch, cleared only by the IDLE arm (0x4efad9 /
	# 0x4efaff): the gate below asks what the ring WAS this turn, not what the
	# switch just made it.
	var was_idle: bool = st == R_IDLE
	var enter: bool = bool(m["enter"])
	m["enter"] = false
	match st:
		R_IDLE:
			if enter:
				m["t79"] = 6
			m["t79"] = int(m["t79"]) - 1
			if int(m["t79"]) <= 0:
				var r := _rand() & 0x1f
				if r < 2 and total >= 6:
					_ring_to(m, R_WAVE)
				elif r < 4 and total >= 4:
					_ring_to(m, R_CONTRACT)
				else:
					_ring_to(m, R_ROTATE)
		R_ROTATE:
			if enter:
				m["t79"] = 6
			m["a26"] = (int(m["a26"]) + RING_ROT) & 0x7ff
			m["t79"] = int(m["t79"]) - 1
			if int(m["t79"]) <= 0:
				_ring_to(m, R_IDLE)
		R_CONTRACT:
			m["r74"] = int(m["r74"]) - RING_STEP
			m["a26"] = (int(m["a26"]) + RING_ROT) & 0x7ff
			if int(m["r74"]) <= RING_RMIN:
				m["r74"] = RING_RMIN
				_ring_to(m, R_EXPAND)
		R_EXPAND:
			m["r74"] = int(m["r74"]) + RING_STEP
			m["a26"] = (int(m["a26"]) + RING_ROT) & 0x7ff
			if int(m["r74"]) >= RING_R0:
				m["r74"] = RING_R0
				_ring_to(m, R_ROTATE)
		R_WAVE:
			if enter:
				m["t79"] = -1
				m["t7a"] = 1
			if (turn_no & 1) == 0:
				m["t79"] = int(m["t79"]) + 1
			if int(m["t79"]) > total or int(m["t79"]) > 100:
				_ring_to(m, R_ROTATE)
	# THE GATE (0x4efcba..0x4efccc): with the count unchanged and the ring
	# IDLE when the pass began the pass ends here (`je 0x4f03f5`) - no slots, no assignment and NO
	# per-guard block below, so a guard walking to his slot is not re-sent into
	# sub 1 (and does not re-roll his speed) while the ring stands still. Ours
	# ran the per-guard block every turn (rng_parity.md §3.4, level 1 turns
	# 45..50: the exe's red guard rolls only once the ring starts turning).
	var n: int = mini(total, 100)
	if not changed and was_idle and (m["slots"] as Array).size() == n:
		return
	# the slots
	if changed or not was_idle or (m["slots"] as Array).size() != n:
		var bl: Array = []
		for o in [Vector2i(-1, 1), Vector2i(0, 1), Vector2i(1, 1), Vector2i(1, 0),
				Vector2i(1, -1), Vector2i(0, -1), Vector2i(-1, -1), Vector2i(-1, 0), Vector2i(0, 0)]:
			bl.append(not _cell_walkable((cell.x + o.x) & 127, (cell.y + o.y) & 127))
		m["slots"] = ring_slots(int(m["x"]), int(m["y"]), n, int(m["r74"]), int(m["a26"]), bl)
	var slots: Array = m["slots"]
	# the assignment
	if changed:
		var taken := {}
		for p in list:
			var c: Dictionary = (p["cmds"] as Array)[0]
			var pos := _pos(p)
			var best := -1
			var bd := 0x7fffffff
			for k in range(slots.size()):
				if taken.has(k):
					continue
				var d := SpellRange.distance(pos.x, pos.y, slots[k].x, slots[k].y)
				if d < bd:
					bd = d
					best = k
			if best < 0:
				best = _rand() % slots.size()
			taken[best] = true
			c["slot"] = best
	# 0x4f0323..0x4f03e2, per counted guard, every turn:
	#   +0x0c |= 0x200 (the mover's arrival clamp);
	#   slot not within 12 of +0x3d on both axes -> FUN_004e9dd0(p, slot): the
	#     route is dropped and +0x4f = +0x53 = +0x57 = the slot — he steers
	#     STRAIGHT at it, no planner (victory-and-endgame.md "send to a point");
	#   +0x4f within 12 of +0x3d -> his wave turn (sub 3) when the ring is in
	#     WAVE, +0x79 == his slot and +0x76 & 0x80 clear; otherwise nothing;
	#   +0x4f not within 12 -> sub 1 with its entry flag, EVERY such turn.
	# The ring turns 0x2d a turn, so at radius 0x260 a slot moves ~84 units a
	# turn: a guard on station is re-pointed every turn the ring moves and
	# walks round with it, a little behind.
	for p in list:
		var c: Dictionary = (p["cmds"] as Array)[0]
		var k: int = clampi(int(c["slot"]), 0, slots.size() - 1)
		var sp: Vector2i = slots[k]
		var at: Vector2i = _pos(p)
		if steer.is_valid():
			if not _within(sp, at):
				c["goal"] = sp
				if not bool(steer.call(p, sp)):
					_walk_cell(p, c, sp)
		else:
			c["goal"] = sp
			if not _at(p, sp):
				_walk_cell(p, c, sp)
		var g: Vector2i = c["goal"] if c.get("goal") != null else sp
		var arrived: bool = _within(g, at) if steer.is_valid() else _at(p, sp)
		if arrived and int(m["state"]) == R_WAVE and int(m["t79"]) == int(c["slot"]) \
				and (int(c["f76"]) & 0x80) == 0:
			c["gsub"] = S_WAVE
			c["genter"] = true
		elif not arrived:
			c["gsub"] = S_GO
			c["genter"] = true


# The cell-glide stand-in for FUN_004e9dd0 (no point walker: the test rigs,
# `--gfx walker=glide`): walk to the slot's CELL.
func _walk_cell(p: Dictionary, c: Dictionary, sp: Vector2i) -> void:
	var sc := Vector2i((sp.x >> 9) & 127, (sp.y >> 9) & 127)
	if c.get("walk_cell") != sc or not bool(p.get("ordered", false)):
		c["walk_cell"] = sc
		if walk.is_valid():
			walk.call(p, sc)


# |a - b| < 12 on both axes, the s16 differences of the listing (movsx, no fold).
static func _within(a: Vector2i, b: Vector2i) -> bool:
	return absi(Phys.s16(a.x - b.x)) < NEAR and absi(Phys.s16(a.y - b.y)) < NEAR


func _pos(p: Dictionary) -> Vector2i:
	if pos_of.is_valid():
		return pos_of.call(p)
	return Vector2i(int(p.get("px", int(p["gx"]) * 512 + 256)) & 0xffff,
		int(p.get("py", int(p["gy"]) * 512 + 256)) & 0xffff)


func _ring_to(m: Dictionary, st: int) -> void:
	m["state"] = st
	m["enter"] = true


static func _at(p: Dictionary, pt: Vector2i) -> bool:
	return ((int(p["gx"])) & 127) == ((pt.x >> 9) & 127) \
		and ((int(p["gy"])) & 127) == ((pt.y >> 9) & 127)


# --- one guard, one turn ------------------------------------------------------

func _view(p: Dictionary, c: Dictionary) -> Dictionary:
	var u := _pos(p)
	var goal: Variant = c.get("goal")
	# +0x4f/+0x51 is the person's ROUTE destination, whoever set it: the slot
	# or the leash once the ring has him, but before that the walk the order's
	# attack (sub-state 0, FUN_0051c110) gave him on its first turn. Reading it
	# as "where he stands" whenever the guard command had no goal of its own
	# made sub-state 1 arrive at once, so sub-state 2's entry STOPPED him
	# mid-walk the turn the attack's pick came back empty — up to eight cells
	# short, standing until the 16-turn leash moved him on.
	if goal == null:
		var d: Variant = route_dest(p)
		if d != null:
			goal = d
	var g: Vector2i = goal if goal != null else u
	if goal != null and not steer.is_valid() and _at(p, g):
		u = g                                        # arrival is the cell (header)
	return {"sub": int(c["gsub"]), "enter": bool(c["genter"]), "f76": int(c["f76"]),
		"ptype": int(p["subtype"]), "b2": int(p.get("reload", 0)),
		"x": u.x, "y": u.y, "gx": g.x, "gy": g.y, "f0c": int(p.get("flags", 0)),
		"turn": int(p.get("phase", 0)) & 0xff,
		"w78": 1 if int(p.get("carrying", 0)) != 0 else 0, "sel": 0,
		"f57": int(c["f57"]), "f5d": int(c["f5d"]), "f26": int(c["f26"]),
		"f5f": int(c["f5f"]), "f37": int(c["f37"]), "f39": int(c["f39"]),
		"f2d": int(c["f2d"]), "aa": int(c["aa"])}


# +0x4f/+0x51 while he walks: the destination of the walk he is on, as a
# point, or null when he is not walking (the engine's field then still holds
# where his last route ended, i.e. about where he stands).
func route_dest(p: Dictionary) -> Variant:
	if dest.is_valid():
		return dest.call(p)
	if not bool(p.get("ordered", false)):
		return null
	var cx: Variant = p.get("ox")
	var cy: Variant = p.get("oy")
	if cx == null or cy == null:
		return null
	return cell_centre(Vector2i(int(cx), int(cy)))


# THE COMMAND START for 0xb (FUN_00432df0's arm, 0x4330a8..0x43310c): the
# marker (thing 10/10, FUN_004ed8a0) is made when the order STARTS — from state
# 10's enter (FUN_00432260 -> 0x432df0) when the AI's dispatch un-parks him —
# not by the handler's sub 1..3 branch, which only makes one for an order that
# lost it. So the ring (FUN_004ef7f0, after the walk) counts him in the very
# turn sub 0 hands over to sub 1 (rng_parity.md §3.4: level 1, turn 44).
func start(p: Dictionary, c: Dictionary) -> void:
	if int(c.get("m", 0)) != 0:
		return
	var m := marker_for(int(p["owner"]), c["cell"])
	if not (m["guards"] as Array).has(p):
		(m["guards"] as Array).append(p)
	c["m"] = int(m["id"])


# Called by PersonCommands.step for a head command 0xb. Never returns true: a
# guard order does not complete (§21.1); a new order replaces it.
func step(p: Dictionary, c: Dictionary) -> bool:
	# EVERY person-state entry clears the "waved already" bit and its
	# neighbours: FUN_004d2740 `and word [esi+0x76], 0xf51f` (0x4d282a, combat.md
	# 21.1, the only `and [reg+0x76]` mask touching 0x80). A guard executing his
	# order sits in state 10; a duel / melee (states 25 / 29) or any other state
	# is an entry, so he waves again once per stay (the ring's wave gate, below).
	var ps := int(p.get("state", 0))
	if int(p.get("fight", 0)) != 0 or int(c.get("pstate", ps)) != ps:
		c["f76"] = int(c["f76"]) & STATE_ENTRY_MASK
	c["pstate"] = ps
	# A scan-started 0x15 (the special slot, §21.5) or any fight runs INSTEAD.
	if int(p.get("fight", 0)) != 0 or p.get("attack") != null or p.has("atk_scan"):
		return false
	if bool(c.get("armageddon", false)) == false and (int(c["r8"]) != AREA_FORCED):
		pass
	var order_rec := {"m": int(c["m"]), "cell": c["cell"], "r8": c["r8"], "r9": c["r9"]}
	var me := self
	var v := _view(p, c)
	v["fresh_attack"] = false
	var env := {
		"marker": func(id: int) -> Variant:
			var m = markers.get(id)
			return null if m == null else {"x": m["x"], "y": m["y"], "dead": m["dead"],
				"flag": m["flag"], "rad": m["rad"]},
		"create": func() -> Variant:
			var m := me.marker_for(int(p["owner"]), c["cell"])
			if not (m["guards"] as Array).has(p):
				(m["guards"] as Array).append(p)
			return int(m["id"]),
		"attack": func() -> bool: return me._attack(p, c, bool(v["fresh_attack"])),
		"call": func(name: String, arg) -> void: me._call(p, c, name, arg),
		"anim_row": func(ptype: int, w78: int) -> int: return me._anim_row(ptype, w78),
		"anim_turns": func(aid: int, _sel: int) -> int:
			return combat.anim_id_len(aid) if combat != null else 1,
		"sel_b1": func(_sel: int) -> int: return 0,
	}
	person_turn(v, order_rec, env)
	c["m"] = int(order_rec["m"])
	c["gsub"] = int(v["sub"])
	c["genter"] = bool(v["enter"])
	c["f76"] = int(v["f76"])
	for k in ["f57", "f5d", "f26", "f5f", "f37", "f39", "f2d", "aa"]:
		c[k] = int(v[k])
	if (int(v["f5d"]) != 0 or int(v["f26"]) != 0) and int(v["sub"]) == S_STATION:
		p["facing"] = int(v["f5d"])
	return false


func _anim_row(ptype: int, w78: int) -> int:
	if combat == null:
		return 0
	var row: Array = combat._rows[WAVE_ROW_W78 if w78 != 0 else WAVE_ROW] if combat._rows.size() > WAVE_ROW else []
	if ptype - 1 < 0 or ptype - 1 >= row.size() or row[ptype - 1] == null:
		return 0
	return int(row[ptype - 1])


# Sub-state 0: the generic attack handler over the order. A fresh entry
# (`+0x2d = 0`, 0x40000000) restarts it; done ends the machine.
func _attack(p: Dictionary, c: Dictionary, fresh: bool) -> bool:
	if combat == null:
		return true
	if fresh or not p.has("atk"):
		combat.states.begin_guard(p, c)
	var done: bool = combat.states.turn_person(p)
	if done:
		combat.states.end(p)
	return done


func _call(p: Dictionary, c: Dictionary, name: String, arg) -> void:
	match name:
		"go":
			# Sub 1's entry, FUN_004d4f40 at 0x51a031: a walking-speed roll,
			# `+0x5f = base + rng % max(base >> 2, 1)` (x2 under Bloodlust) — one
			# game-RNG draw on EVERY entry, and a guard re-enters sub 1 each turn
			# the ring has moved his slot 12+ units (rng_parity.md §3.4: level
			# 1's red warrior, ~190 draws in 400 turns). Ours used to roll only
			# when the point walker STARTED (Main._ew_begin); that walker now
			# takes this roll (`guard_spd`) instead of drawing its own.
			if people != null:
				var v: int = people.roll_entry_speed(p)
				p["speed"] = v
				p["guard_spd"] = v
		"route":
			var pt: Vector2i = arg
			c["goal"] = pt
			if walk.is_valid():
				walk.call(p, Vector2i((pt.x >> 9) & 127, (pt.y >> 9) & 127))
		"anim":
			p["wave_anim"] = int(arg)
		"tick256":
			# FUN_0043d050: the guard post's fire on the order's cell burns afresh
			# (sim/GuardPost.gd keep_alight).
			if tick256.is_valid():
				tick256.call(c["cell"])


# --- the API steps 4 and 5 use -------------------------------------------------

# The between-markers advance (combat.md 21.5): when the head command leaves the
# queue by anything but "done" -- the special slot's command finishing, or a
# cancel -- the executor searches the queue from `+0xa6 + 1`, wrapping, so the
# NEXT command takes over and the one that left comes last. `special_done` is the
# special-slot half: the head 0xb goes to the back of the queue and the new head
# starts fresh. Its trigger (§22.12) is the drum-tower alarm FUN_0040bd20
# (CALL_TO_ARMS / command 0x7c, sim/DrumAlarm.gd), whose shared 0x13 runs in the
# special slot; AttackStates._special_over calls this (wired in Main).
func special_done(p: Dictionary) -> void:
	var h: Array = p.get("cmds", [])
	# A chain of guard orders is rewritten to 0x19 patrol legs (FUN_0043b010), so the
	# head the special slot interrupts is a 0xb or one of those legs.
	if h.is_empty() or (int(h[0]["type"]) != CMD_GUARD and int(h[0]["type"]) != 0x19):
		return
	var c: Dictionary = h.pop_front()
	c["sub"] = 0
	c["entry"] = true
	c["gsub"] = S_FIGHT
	c["genter"] = true
	c["m"] = 0
	h.append(c)
	_fresh_head(h)


static func _fresh_head(h: Array) -> void:
	if h.is_empty():
		return
	var n: Dictionary = h[0]
	n["entry"] = true
	n["sub"] = 0
	if int(n["type"]) == CMD_GUARD:
		n["gsub"] = S_FIGHT
		n["genter"] = true


# FUN_00436db0 (the per-turn order sweep, from 0x4ec7b6) cancels a 0xb whose cell
# fails FUN_0043d960 (cell flags & 0x604, or no land bit). The cancelled command
# is dropped and the executor takes the NEXT one in the queue: "a cancelled A
# also moves him to B" (21.5); with nothing behind it he is simply free.
func cancel_if_blocked(_pc, p: Dictionary) -> bool:
	var h: Array = p.get("cmds", [])
	if h.is_empty() or (int(h[0]["type"]) != CMD_GUARD and int(h[0]["type"]) != 0x19):
		return false
	var cell: Vector2i = h[0]["cell"]
	if _cell_walkable(cell.x, cell.y):
		return false
	h.pop_front()
	_fresh_head(h)
	if h.is_empty():
		p.erase("cmds")
	return true


# FUN_0043d960(pos) — the guard order's "may a guard stand on this cell" test,
# DECODED (WP06-19). The cell is the pos's half-cell bytes rounded down to even
# (`and 0xfe` on each, 0x43d97d..0x43d99e). It answers 1 only when
#   (a) the cell's flags dword has none of 0x604 (`test [cell], 0x604`,
#       0x43d9c1): 0x4 NO_ENTRY (level-dat.md), 0x200 a building footprint,
#       0x400 a planned site (SHAPE_IDX, ground-markers.md);
#   (b) its terrain class has flag 1, solid land (`test [0x5aa328+14*cls], 1`,
#       0x43d9dd) — coast classes FAIL here, whatever their cover bits;
#   (c) all four of its half-cells are set in the active passability mask
#       (`[0x96aa74]`, mask A), tested (x,y), (x+1,y), (x,y+1), (x+1,y+1).
# Pure: Main supplies the flags, the class and the four mask bits.
static func walkable_43d960(cell_flags: int, cls: int, halves: Array) -> bool:
	if (cell_flags & 0x604) != 0:
		return false
	if (int(PopWorldG.CLASS_FLAGS[cls & 15]) & PopWorldG.CLASS_SOLID) == 0:
		return false
	for h in halves:
		if not bool(h):
			return false
	return true
