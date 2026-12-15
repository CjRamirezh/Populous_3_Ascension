extends RefCounted
#
# THE COMPUTER PLAYER'S VEHICLE ROUTINES, as pure functions (no sim state).
# docs/formats/ai-computer-player.md "Decoded: the VEHICLE modules" and P.4.
# Each is held case for case to the fixture the exe's own execution produced
# (gamedata/oracle/, tools/oracle_cases.py); GameAISim feeds them from the live
# sim and wraps them in the modules and task executors.
#
#   lost_find         0x004f7960    oracle lost_find       (3,000)
#   ferry_find        0x004f9050    oracle ferry_find      (3,000)
#   open_water_near   0x004f2d40    oracle sea_near, ai_open_water (3,000, 2,000)
#   vehicle_home      0x004f3b20    oracle vehicle_home    (3,000)
#   boathouse_dock    0x004cada2..  oracle boathouse_dock   (2,000)
#   build_vehicle     0x004e5ca0    oracle ai_build_vehicle (4,000)

const World = preload("res://sim/World.gd")

const TASK_BUILD_VEHICLE := 16         # `push 0x10` at the module's allocation
const TASK_FETCH_LOST_PEOPLE := 17
const TASK_FETCH_LOST_VEHICLE := 18
const TASK_FETCH_FAR_VEHICLE := 19

# Seats of the four vehicle subtypes, `0x005a7940 + 23*subtype` (R+8, the
# capacity byte): boats 5, 5, airships 2, 2. UNBOUND (no constant.dat row).
const SEATS := [0, 5, 5, 2, 2]

# Person-state flag 8 (`0x5a6f79[5*state] & 8`): the states a person can be
# "idle" in. The table is Person.STATE_FLAGS.
const Person = preload("res://sim/Person.gd")

static func _flag8(state: int) -> bool:
	return state >= 0 and state < Person.STATE_FLAGS.size() \
		and (int(Person.STATE_FLAGS[state]) & Person.STATEFLAG_AVAILABLE) != 0


static func s8(v: int) -> int:
	v &= 0xff
	return v - 0x100 if v >= 0x80 else v


# --- 0x004f7960, the "lost" finder -----------------------------------------------
#
# `people` = [[state, sub, a8, index]], `slots` = [[busy, type, a]]: the first
# person on the list who is LOST (state 0x21 and (sub 3, or sub 2 and byte a8 >
# 4) -- 0x004f39f0) and whose index is not the first argument of a busy slot of
# type 0x11. Returns the position in `people`, or -1.
static func lost_find(people: Array, slots: Array) -> int:
	for i in range(people.size()):
		var p: Array = people[i]
		if int(p[0]) != 0x21:
			continue
		var sub := int(p[1])
		if not (sub == 3 or (sub == 2 and (int(p[2]) & 0xff) > 4)):
			continue
		var fetched := false
		for s in slots:
			if (int(s[0]) & 1) != 0 and int(s[1]) == TASK_FETCH_LOST_PEOPLE \
					and int(s[2]) == int(p[3]):
				fetched = true
				break
		if not fetched:
			return i
	return -1


# --- 0x004f9050, the ferry --------------------------------------------------------
#
# `things`: dictionaries {type, sub, pas, claim, a3, x, y, driver: [kind, state],
# id}. Block: +0xc = 4 (a vehicle), +0xd = tribe, +0xe/+0xf = sub_a/sub_b (0xff =
# any). The first thing of type 4 with a wanted subtype, loaded (+0x9e != 0),
# unclaimed (+0xa2 == 0, cooldown +0xa3 == 0), whose seat-0 driver is a LIVE
# person of `tribe`, idle (flag 8), not drafted (+0xaf == 0), with a free seat
# ((s8) +0x9e < seats). Returns {ret: 0x10 | 2, cell: ((y >> 8) << 8 | x >> 8) &
# 0xfefe, vehicle: its id}.
static func ferry_find(tribe: int, sub_a: int, sub_b: int, things: Array) -> Dictionary:
	for t in things:
		if int(t["type"]) != 4:
			continue
		var sub := int(t["sub"])
		if not (sub_a == 0xff or sub == sub_a or sub == sub_b):
			continue
		if int(t["pas"]) == 0 or int(t["claim"]) != 0 or int(t["a3"]) != 0:
			continue
		var d: Array = t["driver"]
		var kind := String(d[0])
		if kind == "none" or kind == "freed" or kind == "enemy" or kind == "drafted":
			continue
		if not _flag8(int(d[1])):
			continue
		if sub < 1 or sub > 4 or s8(int(t["pas"])) >= int(SEATS[sub]):
			continue
		var cell := ((((int(t["y"]) >> 8) & 0xff) << 8) | ((int(t["x"]) >> 8) & 0xff)) & 0xfefe
		return {"ret": 0x10, "cell": cell, "vehicle": int(t["id"])}
	return {"ret": 2, "cell": 0, "vehicle": 0}


# --- 0x004f2d40, open water near a point -------------------------------------------
#
# From (x - 2r, y - 2r) in half-cell BYTES, rows of 2r+1 cells stepping 2, x
# innermost, wrapping at 256: the first cell whose terrain class has flag 2 (open
# water). NOT the nearest -- the first in row-major order. `is_water(cx, cy)` is
# asked in CELLS. Returns the half-cell word (x | y << 8) or -1 for none.
static func open_water_near(x: int, y: int, r: int, is_water: Callable) -> int:
	var yy := y - 2 * r
	for _row in range(2 * r + 1):
		var xx := x - 2 * r
		for _col in range(2 * r + 1):
			var bx := xx & 0xff
			var by := yy & 0xff
			if bool(is_water.call(bx >> 1, by >> 1)):
				return bx | (by << 8)
			xx += 2
		yy += 2
	return -1


# --- 0x00421da0, the line probe (oracle b_line_probe, 1500 cases) -------------------
#
# `from_w` / `to_w` are half-cell words `y << 8 | x`; each BYTE is rounded down to
# even (`and 0xfffffffe`). `[0x6513d8]` ("started afloat") is the start cell
# lacking the SOLID flag (flag 1 of `0x5aa328 + 14*class`, passed in as
# `start_class_flags`) AND the afloat answer FUN_004665c0 gave for it. Then the
# cardinal DDA of the string puller's line of sight (0x421cb0; seed 0x421f30,
# directions 0 +y, 1 +x, 2 -y, 3 -x), except that it returns the FIRST NON-ZERO
# CODE of the passability oracle 0x422020 (`code_fn(x, y, dir)`, raw half-cell
# coordinates, no wrapping) instead of a verdict, or 0 on reaching `to`.
# Returns {"ret", "afloat": 0|1, "dirs": String of the directions asked}.
static func line_probe(from_w: int, to_w: int, start_class_flags: int,
		afloat_answer: bool, code_fn: Callable) -> Dictionary:
	var ax := (from_w & 0xff) & 0xfe
	var ay := ((from_w >> 8) & 0xff) & 0xfe
	var bx := (to_w & 0xff) & 0xfe
	var by := ((to_w >> 8) & 0xff) & 0xfe
	var afloat := 1 if ((start_class_flags & 1) == 0 and afloat_answer) else 0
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
	var x := ax
	var y := ay
	var dirs := ""
	var ddx := [0, 1, 0, -1]
	var ddy := [1, 0, -1, 0]
	while x != bx or y != by:
		var dir: int
		if adx <= err:
			dir = dir_y
			err -= adx
		else:
			dir = dir_x
			err += ady
		dirs += str(dir)
		var code := int(code_fn.call(x, y, dir))
		if code != 0:
			return {"ret": code, "afloat": afloat, "dirs": dirs}
		x += int(ddx[dir])
		y += int(ddy[dir])
	return {"ret": 0, "afloat": afloat, "dirs": dirs}


# --- 0x004f6fd0(dock, cap), the AI's "useless boat house" sea count (oracle b_sea_count) --
#
# A SCANLINE fill over half-cell bytes (x and y wrap at 256, steps of 2), counting
# open-water cells up to `cap`; -1 when neither the dock nor the four cells 2 away
# are water. Two quirks change the answer (ai-computer-player.md "Corrections
# this makes"): a popped seed's own vertical neighbours are NEVER pushed (only
# those of the cells its runs cover), and the queue is never recycled, so the
# push that makes it hold 100 words returns 101 whatever the sea. `is_water(cx, cy)`
# is asked in CELLS (x >> 1, y >> 1).
static func sea_count(dock_x: int, dock_y: int, cap: int, is_water: Callable) -> int:
	var visited := {}
	var wat := func(x: int, y: int) -> bool:
		return bool(is_water.call((x & 0xff) >> 1, (y & 0xff) >> 1))
	var seen := func(x: int, y: int) -> bool:
		return visited.has((((x & 0xff) >> 1) << 8) | ((y & 0xff) >> 1))
	var mark := func(x: int, y: int) -> void:
		visited[(((x & 0xff) >> 1) << 8) | ((y & 0xff) >> 1)] = true
	var start := Vector2i(-1, -1)
	for off in [Vector2i(0, 0), Vector2i(2, 0), Vector2i(-2, 0), Vector2i(0, 2), Vector2i(0, -2)]:
		var sx: int = (dock_x + off.x) & 0xff
		var sy: int = (dock_y + off.y) & 0xff
		if bool(wat.call(sx, sy)):
			start = Vector2i(sx, sy)
			break
	if start.x < 0:
		return -1
	var queue: Array = [start]
	var head := 0
	var n := 0
	while true:
		if n >= cap:
			return n
		var s: Vector2i = queue[head]
		head += 1
		if bool(wat.call(s.x, s.y)) and not bool(seen.call(s.x, s.y)):
			n += 1
			mark.call(s.x, s.y)
		for step in [-2, 2]:
			var cx: int = (s.x + step) & 0xff
			while bool(wat.call(cx, s.y)) and not bool(seen.call(cx, s.y)) and n < cap:
				n += 1
				mark.call(cx, s.y)
				for v in [2, -2]:
					var vy: int = (s.y + v) & 0xff
					if bool(wat.call(cx, vy)) and not bool(seen.call(cx, vy)):
						queue.append(Vector2i(cx, vy))
						if queue.size() == 100:
							return 101
				cx = (cx + step) & 0xff
		if head >= queue.size():
			return n
	return n


# --- 0x004f3b20, a vehicle's "home" -------------------------------------------------
#
# Not parked -> 0; an airship (type record +0x15 & 1) on a class with
# `0x5aa328 flags & 0x3e` or cell flags & 0x206 -> 0; else 1 iff one of the 8
# NEIGHBOURS (the centre is never tested) carries `cell+0xf & (0x10 << tribe)`.
# `territory` is the 3x3 of those bytes, row-major dy -1..1, dx -1..1.
static func vehicle_home(tribe: int, air: bool, parked: bool, class_flags: int,
		cell_flags: int, territory: Array) -> bool:
	if not parked:
		return false
	if air and ((class_flags & 0x3e) != 0 or (cell_flags & 0x206) != 0):
		return false
	for i in range(9):
		if i == 4:
			continue
		if (int(territory[i]) & (0x10 << tribe)) != 0:
			return true
	return false


# --- the boat-house dock, task 19 state 3 (0x004cada2..0x004cae9b) -----------------
#
# f = angle >> 9 (0..3, a signed divide of 0..0x7ff); start = anchor cell bytes
# (x >> 8 & 0xfe, y >> 8 & 0xfe) + (0,+6) / (+6,0) / (0,-6) / (-6,0); step =
# (0,+2) / (+2,0) / (0,-2) / (-2,+2) [facing 3's diagonal is the engine's]; twice:
# c = out + step, stop unless c is open water, out = c. `is_water(bx, by)` is
# asked in half-cell BYTES. Returns the half-cell word.
static func boathouse_dock(ax: int, ay: int, angle: int, is_water: Callable) -> int:
	var f := (angle >> 9) & 3
	var x := (ax >> 8) & 0xfe
	var y := (ay >> 8) & 0xfe
	var starts := [Vector2i(0, 6), Vector2i(6, 0), Vector2i(0, -6), Vector2i(-6, 0)]
	var steps := [Vector2i(0, 2), Vector2i(2, 0), Vector2i(0, -2), Vector2i(-2, 2)]
	x = (x + (starts[f] as Vector2i).x) & 0xff
	y = (y + (starts[f] as Vector2i).y) & 0xff
	for _i in range(2):
		var cx: int = (x + (steps[f] as Vector2i).x) & 0xff
		var cy: int = (y + (steps[f] as Vector2i).y) & 0xff
		if not bool(is_water.call(cx, cy)):
			break
		x = cx
		y = cy
	return x | (y << 8)


# --- module 3, BUILD_VEHICLE (0x004e5ca0) --------------------------------------------
#
# The engine's PRNG step (`seed * 0x24a1 + 0x24df`, rotate right 13) -- the same
# stream AISim.rng_next draws from; static here so a fixture can hand the seed in.
static func rng_step(seed: int) -> int:
	var s: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	return ((s >> 13) | (s << 19)) & 0xffffffff


# `in` (named after the fixture): gate_bit (STATE_BUILD_VEHICLE), type16_live
# (live type-16 slots), busy (slots in use), avail[4] (0x408dd0 for buildings
# 13..16), attr20 (PEOPLE_PER_BOAT), attr21 (PEOPLE_PER_BALLOON), pop (`p+0x91d`),
# yards[4] (own yards of buildings 13..16), vehicles[4] (own vehicles of subtypes
# 1..4), jobless (0x4f67b0), buildings [[sub, state, occ, a2, is_subject, idx,
# ad]] in list order (a2 = +0xa2 the door-queue head, ad = +0xad the walk-in
# count, optional), cap_of(sub) (typerec +0x20), seed. Returns {ret, subject (the
# building idx or -1), seed_after}. A draw is spent whenever any candidate exists.
static func build_vehicle(gate_bit: int, type16_live: int, busy: int, avail: Array,
		attr20: int, attr21: int, pop: int, yards: Array, vehicles: Array,
		jobless: int, buildings: Array, cap_of: Callable, seed: int) -> Dictionary:
	var out := {"ret": 0, "subject": -1, "seed_after": seed}
	if gate_bit == 0 or type16_live != 0 or (10 - busy) <= 4:
		return out
	var ids := [13, 14, 15, 16]
	var cand: Array = []
	for i in range(4):
		var fam_yards: int = int(yards[0]) + int(yards[1]) if i < 2 else int(yards[2]) + int(yards[3])
		var fam_veh: int = int(vehicles[0]) + int(vehicles[1]) if i < 2 else int(vehicles[2]) + int(vehicles[3])
		var attr: int = attr20 if i < 2 else attr21
		var ok := int(avail[i]) != 0 and fam_yards != 0 and attr != 0
		if ok:
			# signed idiv: pop / attr, truncating toward zero
			var q: int = int(pop / attr) if pop >= 0 else -int(-pop / attr)
			ok = q >= fam_veh
		cand.append(ok)
	var n := 0
	for c in cand:
		if c:
			n += 1
	if n == 0:
		return out
	var s := rng_step(seed)
	out["seed_after"] = s
	var pick := s % n
	var b := -1
	var k := 0
	for i in range(4):
		if cand[i]:
			if k == pick:
				b = int(ids[i])
				break
			k += 1
	if jobless < int(cap_of.call(b)):
		return out
	for e in buildings:
		if int(e[0]) != b or int(e[1]) != 2 or int(e[4]) != 0:
			continue
		var cap := int(cap_of.call(b))
		# 0x43d690: door-queue head +0xa2, occupants +0xa6 or walk-in count
		# +0xad (row element 6, optional) at capacity; then `+0xa6 == 0`.
		var ad: int = int(e[6]) if e.size() > 6 else 0
		if int(e[3]) != 0 or int(e[2]) >= cap or ad >= cap or int(e[2]) != 0:
			continue
		out["ret"] = 1
		out["subject"] = int(e[5])
		return out
	return out


# =============================================================================
# THE SCRIPT'S VEHICLE COUNTS AND THE BOAT ATTACK (docs/engine/decodes/ai_vehicles.md)
# =============================================================================

# `FUN_004f2340(player, kind)`'s test of ONE vehicle of its list (ai_vehicles.md
# 2.1, oracle `ai_boat_count`). `row` = [owner, stowed (+0x92 & 0x200), parked
# (0x465650), home (0x4f3b20), claim (+0xa2), cooldown (+0xa3), count (+0x9e),
# has_driver (seat 0 a thing), driver +0x0c & 1, driver type, driver state,
# driver claim (+0xaf)].
static func ready_boat_row(tribe: int, row: Array) -> bool:
	if int(row[0]) != tribe:
		return false
	if not ((int(row[1]) != 0 and int(row[2]) != 0) or int(row[3]) != 0):
		return false
	if int(row[4]) != 0 or int(row[5]) != 0:
		return false
	if int(row[6]) == 0:
		return true
	if int(row[7]) == 0 or int(row[8]) != 0 or int(row[9]) == 0:
		return false
	return _flag8(int(row[10])) and int(row[11]) == 0


static func ready_boat_core(tribe: int, rows: Array) -> int:
	var n := 0
	for row in rows:
		if ready_boat_row(tribe, row):
			n += 1
	return n


# `FUN_004cec10(out[9], pos, mode)` (ai_vehicles.md 3.3, oracle `vehicle_ring`).
# `word` is a half-cell position word (x byte | y byte << 8). Returns [ret, out]
# with -1 for a filtered entry. `centre_open_sea` is `[0x5aa328 + 14*class] & 2`
# of the centre's cell; `rest_ok(cx, cy)` stands for FUN_004650d0(0, corner)
# (mode 1) / FUN_00465440(0, corner) (mode 3).
const RING_OFF := [Vector2i(0, 0), Vector2i(-1, -1), Vector2i(0, -1), Vector2i(1, -1),
	Vector2i(1, 0), Vector2i(1, 1), Vector2i(0, 1), Vector2i(-1, 1), Vector2i(-1, 0)]

static func docking_ring_core(word: int, mode: int, centre_open_sea: bool,
		rest_ok: Callable) -> Array:
	var hx := word & 0xff
	var hy := (word >> 8) & 0xff
	var out: Array = []
	for d in RING_OFF:
		out.append(((hx + 2 * d.x) & 0xff) | (((hy + 2 * d.y) & 0xff) << 8))
	if mode == 1 and not centre_open_sea:
		return [0, out]
	if mode == 1 or mode == 3:
		for i in range(9):
			var w: int = out[i]
			if not bool(rest_ok.call((w & 0xff) >> 1, (w >> 8) >> 1)):
				out[i] = -1
	return [1, out]


# The boat attack's wander (0x4cde4a..0x4cded5): per axis `(rng ror 13) % 28 -
# 14` added to the ORIGINAL target's half-cell byte. `r1`, `r2` are the two
# rotated draws. Returns the new target cell.
static func vattack_wander(o: Vector2i, r1: int, r2: int) -> Vector2i:
	var dx := (r1 % 28) - 14
	var dy := (r2 % 28) - 14
	return Vector2i((((o.x * 2 + dx) & 0xff) >> 1), (((o.y * 2 + dy) & 0xff) >> 1))


# The boat attack's sizing, 0x4ccf0d..0x4ccf99 (oracle vattack_size): `seats` is
# the capacity byte less one when the task keeps a driver; `need` is the word
# +0x36 over seats as a BYTE (`mov byte [ebx+0x24], al`), plus one when need *
# seats falls short; the census word (signed) below need ends the attack with
# attack variable 6. Returns [need, ok].
static func vattack_size(count: int, keep: int, cap: int, census: int) -> Array:
	var seats := cap - (1 if keep != 0 else 0)
	if seats <= 0:
		return [0, census >= 0]
	var w := count & 0xffff
	var need := (w / seats) & 0xff
	if need * seats < w:
		need = (need + 1) & 0xff
	return [need, census >= need]


# State 0xd's driver orders, 0x4cda9d..0x4cdb73 (oracle vattack_sail). `words`
# is the docking ring (9 half-cell position words, -1 where invalid) and
# `eligible[k]` says whether the k-th thing of the live list is an own,
# slot-claimed vehicle with a live seat-0 thing. The first gets words[0]
# unchecked; after each use the index steps past -1 entries and wraps to 0 at
# 9 (where it is again used unchecked). Returns [[k, word], ...].
static func vattack_sail_core(words: Array, eligible: Array) -> Array:
	var out: Array = []
	var i := 0
	for k in range(eligible.size()):
		if not bool(eligible[k]):
			continue
		out.append([k, int(words[i])])
		i += 1
		while i < 9 and int(words[i]) == -1:
			i += 1
		if i >= 9:
			i = 0
	return out


# `((b & 0xfe) + 1) << 8` per byte (0x4cdb0f..0x4cdb3d, 0x4ceb89..0x4cebb6): the
# centre of the cell a ring word names, as the 16.16-free position dword the
# order takes. An invalid entry (-1) reads 0xffff, i.e. cell (127, 127).
static func ring_centre(word: int) -> int:
	var w := word & 0xffff
	var x := (((w & 0xff) & 0xfe) + 1) << 8
	var y := ((((w >> 8) & 0xff) & 0xfe) + 1) << 8
	return (x & 0xffff) | ((y & 0xffff) << 16)


# State 0x11's verdict after the fight monitor, 0x4cde05..0x4cdf0b (oracle
# vattack_fight). Returns [outcome, wander_after, wandered]: outcome 0x33 (the
# party is gone), 0x34 (go home) or 0 (stay). `seen` is "the scan found an
# enemy person or building"; nothing seen draws the wander (two RNG draws,
# `vattack_wander`) and counts it before the verdict reads the count.
static func vattack_fight_step(members: int, seen: bool, wander: int, damage: int,
		budget: int, retreat: int, count: int, base_retreat: int,
		under_attack: bool) -> Array:
	if members == 0:
		return [0x33, wander, false]
	var wandered := not seen
	if wandered:
		wander = (wander + 1) & 0xff
	var home := budget <= damage or wander > 0x20
	if not home:
		# `imul eax, [ebx+0x36] ; cdq ; idiv 100 ; cmp eax, members ; jg`
		var prod := (retreat & 0xff) * count
		var keep := int(prod / 100) if prod >= 0 else -int((-prod) / 100)
		home = keep > members
	if not home and (base_retreat & 0xff) > 0 and under_attack:
		home = true
	return [0x34 if home else 0, wander, wandered]


# FUN_004ce2c0's reserved-driver arm, 0x4ceac2..0x4cebdc (oracle
# vattack_driver_home). A driver in a flag-8 state, aboard a live vehicle that
# holds only him, with a valid docking ring round the embark point, is sent to
# the cursor-th VALID entry (counted from 0, then past -1 entries, wrapping to
# 0 at 9). Returns [sent, word, cursor_after]; the caller unclaims him and the
# vehicle when sent.
static func vattack_driver_home_core(flag8: bool, veh_live: bool, veh_count: int,
		ring_ok: bool, words: Array, cursor: int) -> Array:
	if not flag8 or not veh_live or veh_count != 1 or not ring_ok:
		return [false, -1, cursor]
	var want := cursor & 0xff
	var i := 0
	while want != 0 and i < 9:
		if int(words[i]) != -1:
			want -= 1
		i += 1
	if i >= 9:
		i = 0
	while i < 9 and int(words[i]) == -1:
		i += 1
	if i >= 9:
		i = 0
	return [true, int(words[i]), (cursor + 1) & 0xff]
