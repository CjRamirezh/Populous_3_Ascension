extends RefCounted
#
# THE ATTACK COMMAND'S PIECES — pure functions, docs/engine/combat.md §15..§16.
#
#   pick_gate   FUN_00438af0   "is he close enough to the command's target to pick"
#   click_dest  FUN_0051c110   where the command walks him (oracle `click_dest`)
#   chase       FUN_0051bf10   the clicked attack's per-pick-turn chase (0x1c)
#   ChargeTable FUN_00520250   the battle cry a group raises as it closes
#
# pick_gate and click_dest are held to the exe's own execution by
# test_engine_oracle (fixtures pick_gate, click_dest). chase and the charge
# table are decoded in the doc and held by test_attack_cadence; no fixture
# exists for them.
#
# EVERYTHING here is in the ENGINE'S units: positions are u16 (512 a cell),
# command point bytes are HALF-CELLS (256 units, two to the cell), and "cell"
# means the 128x128 cell a half-cell byte pair falls in ((b & 0xfe) >> 1).

const Phys = preload("res://sim/EnginePhysics.gd")
const Idle = preload("res://sim/Idle.gd")
const SpellRange = preload("res://sim/SpellRange.gd")

const GATE_PAD := 0x38                 # `add .., 0x38` in FUN_00438af0
const GATE_ANYWHERE := 0xc00           # m when cmd[1] & 4
const CHASE_NEAR := 0x438              # `cmp .., 0x438 ; jge` (steer straight)
const CHASE_FAR := 0x437               # `cmp .., 0x437 ; jg`  (re-route)
const CHARGE_FAR := 0xa00              # 5 cells: the entry is only made past it
const CHARGE_DONE := 0x600             # 3 cells: the cry is raised inside it
const CHARGE_MAX := 8
const CMD_ATTACK_AUTO := 0x15
const CMD_ATTACK_AREA := 0x13
const CMD_ATTACK_THING := 0x1c
const CMD_FLAG_ANYWHERE := 0x04        # cmd[1] & 4
const CMD_FLAG_PREACHER_OK := 0x40     # cmd[1] & 0x40
# +0x10 & 0x10000000, "my last plan failed" — set only by the route-cache
# wrapper FUN_004ea970 on a failed plan (cant_get_there.md §1.2), tested by the
# chase at 0x51c00e (`test byte [edi+0x13], 0x10`) and cleared by it at
# 0x51c0f1 when it drops the route. (An earlier reading called it "on a route";
# combat.md §21.3 shows it is the FAILED-walk mark.)
const FLAG_PLAN_FAILED := 0x10000000
const SND_CHARGE1 := 0x2d              # SND_EVENT_CHARGE1/2/3/99
const SND_CHARGE2 := 0x2e
const SND_CHARGE3 := 0x2f
const SND_CHARGE99 := 0x30

static var _point_types: Dictionary = {}


# The command table's flags byte `0x5a7dcb & 8` (flags dword & 0x800): POINT
# commands — 0x0b, 0x13, 0x15 — name a spot, the others a thing.
static func is_point(ctype: int) -> bool:
	if _point_types.is_empty():
		var f := FileAccess.open("res://gamedata/commands.json", FileAccess.READ)
		if f != null:
			var d = JSON.parse_string(f.get_as_text())
			for c in d.get("commands", []):
				if (int(c.get("flags", 0)) & 0x800) != 0:
					_point_types[int(c["type"])] = true
		_point_types[-1] = false             # loaded (even if the file is absent)
	return _point_types.has(ctype)


static func cell_of_half(hx: int, hy: int) -> Vector2i:
	return Vector2i(((hx & 0xff) & 0xfe) >> 1, ((hy & 0xff) & 0xfe) >> 1)


# A half-cell pair's cell CENTRE in engine units: ((b & 0xfe) + 1) << 8.
static func half_centre(hx: int, hy: int) -> Vector2i:
	return Vector2i((((hx & 0xfe) + 1) << 8) & 0xffff, (((hy & 0xfe) + 1) << 8) & 0xffff)


# =============================================================================
# FUN_00438af0(p, cmd) — combat.md §15.2, oracle `pick_gate`
# =============================================================================

# `aboard_ok` is FUN_00465650's answer for the vehicle he is in — "parked and
# available", Vehicles.available (combat.md 16.5; Combat.command_gate passes
# it); a person aboard nothing passes `aboard` = false. `target` is the command's
# thing when it is LIVE (exists, typed, not dead), else null. `word` is
# cmd[6..7] as a map word for a point command. `scan_r` is FUN_0051ff60(p) and
# `fw_r` FUN_005200f0(p).
static func pick_gate(sub: int, x: int, y: int, aboard: bool, aboard_ok: bool,
		aim_override: bool, goal: Vector2i, point_cmd: bool, cflags: int, rx: int,
		ry: int, word: int, target: Variant, scan_r: int, fw_r: int) -> bool:
	if sub != 6 and aboard and not aboard_ok:
		return false
	var aim := Vector2i(x, y)
	if aim_override:
		aim = goal
	elif point_cmd:
		aim = half_centre(word & 0xff, (word >> 8) & 0xff)
	elif target != null:
		aim = target as Vector2i
	var big: int
	if sub == 6:
		big = fw_r * 256
	else:
		var m: int
		if (cflags & CMD_FLAG_ANYWHERE) != 0:
			m = GATE_ANYWHERE
		elif not point_cmd or rx == 0 or ry == 0:
			m = scan_r
		else:
			m = maxi(rx + 1, ry + 1)
		# `shl 9` ... NOT a bare (m + 1) * 512: the engine shifts, halves with a
		# signed divide and doubles; the same number for every m the callers can
		# produce. NOTE the unit: 512 is a whole CELL, twice the half-cell scale
		# everything else in this command uses, so a brave sent at a spot starts
		# picking about r + 2 cells out and leaves the closing to the sub-states.
		big = (m + 1) * 512
	big += GATE_PAD
	# `movsx` words and a plain subtract: NOT wrapped. Across the 0/65535 seam
	# the gate fails (faithful, and rare in our recentred world).
	return absi(Phys.fx(x) - Phys.fx(aim.x)) < big \
		and absi(Phys.fy(y) - Phys.fy(aim.y)) < big


# =============================================================================
# FUN_0051c110(p, cmd, &dest) — combat.md §16.1, oracle `click_dest`
# =============================================================================

# Returns {ret, x, y}: ret 2 = "heading for a door" (the building the command's
# whole square is, or the one the clicked person stands in), 1 = go to (x, y),
# 0 = no standable spot found (dest stays the centre).
#
#   point     cmd type is a POINT command; (hx, hy, rx, ry) are cmd[6..9]
#   thing     the clicked thing when live, else null: {x, y}
#   footprint Callable(cx, cy) -> Variant: the building covering the CELL, or
#             null  (cell[+1] & 2 and cell[+8]); FUN_0040a3f0(t, 0) is the same
#             lookup at the thing's own cell
#   door      Callable(building) -> Vector2i  (FUN_004044b0, engine units)
#   blocked   Callable(cx, cy) -> bool        (FUN_00518070 on the half-cell
#             point whose cell this is — exact per cell, Combat.walk_blocked, oracle c1_point_block)
static func click_dest(point: bool, hx: int, hy: int, rx: int, ry: int, me: Vector2i,
		thing: Variant, footprint: Callable, door: Callable, blocked: Callable) -> Dictionary:
	if point:
		var centre := half_centre(hx, hy)
		# Every cell of the (rx+1) x (ry+1) square from (x - rx, y - ry) a
		# footprint -> the door of the building on the square's FIRST cell.
		var x0 := (hx - rx) & 0xff
		var y0 := (hy - ry) & 0xff
		var all := true
		var first = null
		for row in range(ry + 1):
			var yy := (y0 + 2 * row) & 0xff
			for col in range(rx + 1):
				var xx := (x0 + 2 * col) & 0xff
				var c := cell_of_half(xx, yy)
				var b = footprint.call(c.x, c.y)
				if row == 0 and col == 0:
					first = b
				if b == null:
					all = false
					break
			if not all:
				break
		if all and first != null:
			var d: Vector2i = door.call(first)
			return {"ret": 2, "x": d.x, "y": d.y}
		var cc := cell_of_half(hx, hy)
		if not bool(blocked.call(cc.x, cc.y)):
			return {"ret": 1, "x": centre.x, "y": centre.y}
		# Rings 0..16 of MWSEARCH.DAT from angle 0 (FUN_0049a2f0(2, 0, 0, 0x10)).
		for dv in Idle.walk(0, 16, 0):
			var px: int = (hx + 2 * int(dv.x)) & 0xff
			var py: int = (hy + 2 * int(dv.y)) & 0xff
			var c2 := cell_of_half(px, py)
			if not bool(blocked.call(c2.x, c2.y)):
				var cen := half_centre(px, py)
				return {"ret": 1, "x": cen.x, "y": cen.y}
		return {"ret": 0, "x": centre.x, "y": centre.y}
	if thing == null:
		return {"ret": 1, "x": me.x, "y": me.y}
	var t: Vector2i = thing
	var tc := Vector2i((t.x >> 9) & 127, (t.y >> 9) & 127)
	var tb = footprint.call(tc.x, tc.y)
	if tb != null:
		var dd: Vector2i = door.call(tb)
		return {"ret": 2, "x": dd.x, "y": dd.y}
	return {"ret": 1, "x": t.x, "y": t.y}


# =============================================================================
# FUN_0051bf10(p, cmd) — the clicked attack's chase, combat.md §16.2
# =============================================================================

# Inputs, all plain: `t` is null when the target is gone, else {x, y, hp,
# airborne (+0x10 & 0x400), aboard (+0x9f), on_land (FUN_0044f980(&t.pos),
# PopWorld.class_land_at), afloat (the terrain class under him has bit 2), door
# (the building he stands on: Vector2i, or null)}. `me` is {x, y, goal
# (+0x4f/+0x51), turn (+0x2e), plan_failed (+0x10 & FLAG_PLAN_FAILED), sub (the
# person subtype), indoors (+0x0c & 0x800)}.
#
# Returns {ret, acts, drop}: ret 1 = end the command, 2 = sub-state 12 (wait),
# 0 = carry on; `acts` = [{"do": "route"|"steer", "x", "y"}...] in order
# (FUN_004e9d80 re-routes, FUN_004e9dd0 steers straight); `drop` = drop the
# route (FUN_004ea460) and clear FLAG_PLAN_FAILED. So the lost-target tests
# only run for a chaser whose last plan FAILED: a man walking a good route
# keeps after a thrown or boarded target.
static func chase(t: Variant, me: Dictionary) -> Dictionary:
	var out := {"ret": 0, "acts": [], "drop": false}
	if t == null or int(t["hp"]) <= 0:
		out["ret"] = 1
		return out
	var mx := int(me["x"])
	var my := int(me["y"])
	var goal: Vector2i = me["goal"]
	var tx := int(t["x"])
	var ty := int(t["y"])
	if (int(me["turn"]) & 3) == 0:
		var door = t.get("door", null)
		if door != null:
			var dv: Vector2i = door
			# Same cell (the 0xfe00 mask) -> leave the route alone.
			if (((goal.x ^ dv.x) | (goal.y ^ dv.y)) & 0xfe00) != 0:
				out["acts"].append({"do": "route", "x": dv.x, "y": dv.y})
		elif absi(Phys.fx(tx) - Phys.fx(mx)) < CHASE_NEAR \
				and absi(Phys.fy(ty) - Phys.fy(my)) < CHASE_NEAR:
			out["acts"].append({"do": "steer", "x": tx, "y": ty})
		elif absi(Phys.fx(goal.x) - Phys.fx(tx)) > CHASE_FAR \
				or absi(Phys.fy(goal.y) - Phys.fy(ty)) > CHASE_FAR:
			out["acts"].append({"do": "route", "x": tx, "y": ty})
	if not bool(me["plan_failed"]):
		return out
	var lost := false
	var r := 0
	var aboard := bool(t["aboard"])
	if bool(t["airborne"]) or (not bool(t["on_land"]) and not aboard):
		lost = true
		r = 2
	if int(me["sub"]) != 6:
		if aboard:
			r = 1
			lost = true
	elif aboard and bool(t.get("afloat", false)):
		lost = true
		if not bool(me.get("indoors", false)):
			out["acts"].append({"do": "steer", "x": tx, "y": ty})
		else:
			r = 1
	if lost:
		out["drop"] = true
	out["ret"] = r
	return out


# =============================================================================
# THE CHARGE CRY — combat.md §15.1 (the table at 0xafc288, FUN_00520250)
# =============================================================================

# Up to 8 entries; each {key (cmd[6..9]), count, first (the first person to
# join), nearest}. Every pick turn of a non-firewarrior calls `track`; once a
# game turn `turn` raises the cries.
class ChargeTable extends RefCounted:
	var entries: Array = []

	# `p["charge_mark"]` is the person's +0x1e: set to 0x10 by every pick turn
	# and counted down once per game turn at the end of his think (People.turn,
	# DECODED 2026-10-21, combat.md §15.1). A person who keeps picking (a pick
	# turn comes at least every 4 turns) adds to an entry once; one who stops
	# for 16 turns adds again when he next joins.
	func track(p: Dictionary, key, d: int) -> void:
		for e in entries:
			if e["key"] == key:
				if int(p.get("charge_mark", 0)) == 0:
					e["count"] = int(e["count"]) + 1
				e["nearest"] = mini(int(e["nearest"]), d) if d >= 0 else int(e["nearest"])
				p["charge_mark"] = 0x10
				return
		if d > CHARGE_FAR and entries.size() < CHARGE_MAX:
			entries.append({"key": key, "count": 1, "first": p, "nearest": d})
			p["charge_mark"] = 0x10

	# FUN_00520250: every entry whose nearest is inside 3 cells raises its cry
	# (for count 1 / 2 / 3 / more) and is removed. The removal loop shifts the
	# later entries down and STILL advances its index, so the entry after a
	# removed one waits a turn.
	func turn() -> Array:
		var out: Array = []
		var i := 0
		while i < entries.size():
			var e: Dictionary = entries[i]
			if int(e["nearest"]) < CHARGE_DONE:
				var n := int(e["count"])
				var ev := SND_CHARGE1
				if n == 2:
					ev = SND_CHARGE2
				elif n == 3:
					ev = SND_CHARGE3
				elif n > 3:
					ev = SND_CHARGE99
				out.append({"event": ev, "person": e["first"]})
				entries.remove_at(i)
			i += 1
		return out


# =============================================================================
# FUN_0051f750(melee, person, &out) — the waiting spot, combat.md §21.3
# =============================================================================

const WAIT_RADIUS := 0x1c0             # each candidate's distance from the melee centre
const WAIT_POINTS := 32                # k = 1..32 per pass

# Where a fighter who cannot join a full melee waits. Pass 0 starts at the
# bearing melee -> person, pass 1 at (rand & 0x1f) << 6 (one draw, only when
# pass 0 found nothing; the WHOLE rand word — combat.md §21.3 wrote `>> 13`,
# which the oracle falsified: 64 of 900 cases); each start is `& ~0x3f` and the candidates sit at
# start + (k/2) * (+0x40 for even k, -0x40 for odd) — 0, +0x40, -0x40, +0x80,
# ... to +0x400 — on a circle of 0x1c0. The first point `blocked` (FUN_005178d0)
# lets through wins; in pass 0 it must also not be exactly where another thing
# on that cell stands (`occupied`). Neither pass -> the melee's centre.
# Oracle `melee_wait_spot` (900 cases).
static func wait_spot(m: Vector2i, p: Vector2i, blocked: Callable, occupied: Callable,
		rand: Callable) -> Vector2i:
	for pass_no in range(2):
		var start: int
		if pass_no == 0:
			start = Phys.bearing(Phys.s16(p.x - m.x), Phys.s16(p.y - m.y))
		else:
			start = (int(rand.call()) & 0x1f) << 6
		start &= ~0x3f
		for k in range(1, WAIT_POINTS + 1):
			var a := (start + (k / 2) * (0x40 if (k & 1) == 0 else -0x40)) & 0x7ff
			var pt := Vector2i((m.x + ((Phys.sin16(a) * WAIT_RADIUS) >> 16)) & 0xffff,
				(m.y + ((Phys.cos16(a) * WAIT_RADIUS) >> 16)) & 0xffff)
			if bool(blocked.call(pt)):
				continue
			if pass_no == 0 and bool(occupied.call(pt)):
				continue
			return pt
	return m
