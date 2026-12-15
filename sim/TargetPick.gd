# TargetPick — the engine's three target-choice routines, as pure functions.
#
#   FUN_0051f470  the firewarrior's scan SEARCH       (fw_search)
#   FUN_0051d0b0  the firewarrior's PICKER            (fw_gather, FireWarriors.pick_fw)
#   FUN_0051c4c0  the ordinary units' PICKER          (unit_gather, Combat.pick_unit)
#   FUN_0051fe40  the CLAIM a pick leaves on its target (claim_fw, claim_ord)
#   FUN_0051fed0  the claim's DECAY                   (decay)
#
# Decoded in docs/engine/decodes/firewarrior.md sections 3-5 and held to the
# exe's own execution by test_engine_oracle (fw_search, fw_pick, unit_pick).
#
# THE SHAPE. Each routine reads the engine's thing records and cell lists, which
# this sim does not have; it has People/Buildings/Combat dictionaries. So the
# routines here run over VIEWS — plain dictionaries carrying the engine's field
# names — and a SCENE of callables that answers "who stands on this cell":
#
#   person view    {ref, type 1, id, sub, owner (0xff none), hp, state, f0c, f10,
#                   a31, a32, vehicle, fight_sub (-1 none), x, y}
#   building view  {ref, type 2, id, sub, owner (0xff none), x, y, a9c, f10, a31,
#                   a32, occ}
#   melee view     {ref, type 10, id, x, y, centre_sub, f10, a31, a32}
#
# `f0c`/`f10` are the engine's +0x0c / +0x10 dwords, `a31`/`a32` its bytes at
# +0x31 / +0x32. The tests build views from the oracle fixtures; the game builds
# them from live dictionaries (Combat.view_person and friends) and copies the
# claim fields back after a pick (Combat.store_claim).

# Added 2026-10-20 (combat.md §14, §17): the plan arm FUN_004baab0 (`plan_ok`,
# `Scene.plan_at`; kind 4 / is_plan in the gathers, a hit of 3 in the fw search)
# and the preacher's picker FUN_0051ce50 (`preacher_pick`, oracle
# `preacher_pick`). What an attacker DOES to a plan (FUN_0051a2a0 sub-states
# 4/5: stand on it 18 turns, which deletes it) is sim/AttackStates.gd.

const SpellRange = preload("res://sim/SpellRange.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Person = preload("res://sim/Person.gd")
const Alliances = preload("res://sim/Alliances.gd")

const CLAIM_ORD := 0x100000          # +0x10 & 0x100000 — "enough hunters"
const CLAIM_FW := 0x200000           # +0x10 & 0x200000 — a firewarrior has it
const NEAR := 0x480                  # `cmp 0x481 ; jae` at 0x51d63c
const MAX_GATHER := 64               # the gather stops adding at 64
const BAND_SHIFT := 9                # `shr edi, 9` at 0x51c929
const STATE_LISTENING := 0x17
const F0C_INDOORS := 0x800000        # +0x0c & 0x800000, "inside a building"
const F0C_NO_PICK := 0x10000         # +0x0c & 0x10000
const F10_INVISIBLE := 0x1000        # +0x11 & 0x10
const F10_AIRBORNE := 0x400           # +0x11 & 4
const F10_AIRSHIP := 0x2000000       # +0x10 & 0x2000000
const NONE := 0xff                   # an owner byte of "nobody"

# Kinds the unit picker's candidates carry.
const K_FULL := 0                    # F, a melee that cannot take him
const K_JOIN := 1                    # J, a melee with a slot for him
const K_PERSON := 2                  # P
const K_BUILDING := 3                # B
const K_PLAN := 4                    # Q


# The scene a gather walks. All callables; an unset one answers "no".
class Scene extends RefCounted:
	# (gx, gy) -> the cell's list as views, in list order: people (type 1) and,
	# for the ordinary picker, melee things (type 10) among them.
	var people_at: Callable = Callable()
	var building_at: Callable = Callable()    # (gx, gy) -> footprint view or null
	var los: Callable = Callable()            # (view) -> bool, FUN_0051f990 (wide 0)
	var allied: Callable = Callable()         # (owner, owner) -> bool
	var hidden: Callable = Callable()         # (me view, view) -> bool, FUN_004de7b0
	var join: Callable = Callable()           # (melee view) -> bool, FUN_0051dcc0
	var plan_at: Callable = Callable()        # (gx, gy) -> plan view or {}  (cell & 0x400)
	var in_tower: Callable = Callable()       # (person view) -> bool, FUN_0040a3f0(q, 4)
	var chooser_computer := false             # player[chooser.owner][+0xc1f] == 1
	var mode2 := false                        # game mode `[0x89d17c] & 2`

	func people(gx: int, gy: int) -> Array:
		return people_at.call(gx, gy) if people_at.is_valid() else []

	func building(gx: int, gy: int) -> Variant:
		return building_at.call(gx, gy) if building_at.is_valid() else null

	func in_los(v: Dictionary) -> bool:
		return not los.is_valid() or bool(los.call(v))

	# The alliance matrix (decodes/alliances.md): `a` is the chooser's tribe
	# (the row). Without a hook, the level's matrix itself.
	func is_allied(a: int, b: int) -> bool:
		if allied.is_valid():
			return bool(allied.call(a, b))
		return Alliances.allied(a, b)

	func is_hidden(me: Dictionary, v: Dictionary) -> bool:
		return hidden.is_valid() and bool(hidden.call(me, v))

	func can_join(v: Dictionary) -> bool:
		return join.is_valid() and bool(join.call(v))

	# The PLAN on a cell (cell flag 0x400): a view {ref, type 9, id, sub (the
	# planned building's `+0x9e`), owner, x, y, f10, a31, a32} or {}.
	func plan(gx: int, gy: int) -> Dictionary:
		if not plan_at.is_valid():
			return {}
		var v = plan_at.call(gx, gy)
		return v if typeof(v) == TYPE_DICTIONARY else {}

	func is_in_tower(v: Dictionary) -> bool:
		return in_tower.is_valid() and bool(in_tower.call(v))


# --- the shared rules ----------------------------------------------------------

# An un-allied enemy with both owners real (0x51eb..: owner byte 0xff is nobody).
static func is_enemy(sc: Scene, mo: int, qo: int) -> bool:
	return mo != NONE and qo != NONE and mo != qo and not sc.is_allied(mo, qo)


# FUN_004baab0(plan, chooser) — the plan arm's own test (combat.md §17, oracle
# `plan_arm`): a computer player's chooser (player[+0xc1f] == 1) never sees a
# GUARD-TOWER plan (`plan[+0x9e] == 4`); a human's cannot target plans while
# indoors (`chooser +0x0c & 0x800000`).
static func plan_ok(plan_sub: int, chooser_computer: bool, chooser_indoors: bool) -> bool:
	if chooser_computer:
		return plan_sub != 4
	return not chooser_indoors


# The enemy plan on a cell the chooser may attack, or {}.
static func enemy_plan(me: Dictionary, gx: int, gy: int, sc: Scene) -> Dictionary:
	var pl := sc.plan(gx, gy)
	if pl.is_empty() or not is_enemy(sc, int(me["owner"]), int(pl["owner"])):
		return {}
	if not plan_ok(int(pl["sub"]), sc.chooser_computer,
			(int(me.get("f0c", 0)) & F0C_INDOORS) != 0):
		return {}
	return pl


# The part of the person rule every one of the three routines shares: not
# indoors, health, `+0x0c & 0x10000`, enemy, visible both ways, not invisible,
# not LISTENING (state 0x17).
static func _person_common(me: Dictionary, q: Dictionary, sc: Scene) -> bool:
	if (int(q["f0c"]) & F0C_INDOORS) != 0:
		return false
	if int(q["hp"]) <= 0:
		return false
	if (int(q["f0c"]) & F0C_NO_PICK) != 0:
		return false
	if not is_enemy(sc, int(me["owner"]), int(q["owner"])):
		return false
	if sc.is_hidden(me, q):
		return false
	if (int(q["f10"]) & F10_INVISIBLE) != 0:
		return false
	return int(q["state"]) != STATE_LISTENING


# The firewarrior's person rule (FUN_0051f470 and FUN_0051d0b0, firewarrior.md
# section 3): the common rule, the per-type rule (a firewarrior may target
# anyone, except the shaman in game mode & 2), the range test, and — for the
# search's flagB — the candidate type's `+0x2d & 0x10` (the firewarrior, the
# shaman and the angel). NOT tested, unlike the ordinary units': fighting,
# aboard, the per-state `& 4` flag.
static func fw_person_ok(me: Dictionary, q: Dictionary, sc: Scene, flag_b := false) -> bool:
	if not _person_common(me, q, sc):
		return false
	if sc.mode2 and int(q["sub"]) == 7:
		return false
	if not sc.in_los(q):
		return false
	if flag_b:
		var s := int(q["sub"])
		if s != 6 and s != 7 and s != 8:
			return false
	return true


# The ordinary units' person rule (FUN_0051c4c0, section 5): the common rule
# plus not fighting (in a fight whose thing is not a duel he is reached through
# the fight), not aboard, not in a state flagged `& 4`, not boarded, and no
# one but the angel picks an angel.
static func unit_person_ok(me: Dictionary, q: Dictionary, sc: Scene) -> bool:
	if not _person_common(me, q, sc):
		return false
	var fs := int(q.get("fight_sub", -1))
	if fs != -1 and fs != 9:
		return false
	if int(q["vehicle"]) != 0:
		return false
	if Person.state_refuses_pick(int(q["state"])):
		return false
	if (int(q["f10"]) & F10_AIRBORNE) != 0:
		return false
	if int(q["sub"]) == 8 and int(me["sub"]) != 8:
		return false
	return true


# The search's building arm (FUN_0051f470 0x51f5fa..0x51f743): an ENEMY
# footprint whose building passes the range test answers 3; so does his own, an
# ally's or nobody's (owner nibble 0 — the Vault) that carries the attacked bit
# `+0x9c & 0x10`. The plan arm (cell 0x400, FUN_004baab0) is fw_search's own
# step after this (enemy_plan).
static func fw_building_hit(me: Dictionary, b: Dictionary, sc: Scene) -> bool:
	if is_enemy(sc, int(me["owner"]), int(b["owner"])):
		return sc.in_los(b)
	return (int(b.get("a9c", 0)) & 0x10) != 0 and sc.in_los(b)


# The gather's building arm: an ENEMY footprint (FUN_0051d0b0 0x51d4e0..;
# FUN_0051c4c0 0x51c7..), `need_los` for the firewarrior only, and never a
# building of subtype 10 when the CHOOSER's player is a computer player:
# `cmp [thing+0x2a], 2 ; cmp [thing+0x2b], 0xa` then
# `cmp byte [0x89dde7 + 0xc65 * chooser.owner], 1` — 0x89dde7 is player
# `+0xc1f` (base 0x89d1c8), and the owner byte is the CHOOSER's `+0x2f`
# (FUN_0051c4c0 0x51c81d..0x51c843 on ESI = arg 1; FUN_0051d0b0
# 0x51d537..0x51d55d on EBP = arg 1). The building's own owner is not read.
static func _gather_building_ok(me: Dictionary, b: Dictionary, sc: Scene,
		need_los: bool) -> bool:
	if not is_enemy(sc, int(me["owner"]), int(b["owner"])):
		return false
	if int(b["sub"]) == 10 and sc.chooser_computer:
		return false
	return not need_los or sc.in_los(b)


# The command's square, in the engine's order: y outer, x inner, a wrapping
# cell each, `r / 2` cells either side of the centre cell.
static func square(cx: int, cy: int, r: int) -> Array:
	var out: Array = []
	var k := r / 2
	for dy in range(-k, k + 1):
		for dx in range(-k, k + 1):
			out.append(Vector2i((cx + dx) & 127, (cy + dy) & 127))
	return out


static func cell_of(v: Dictionary) -> Vector2i:
	return Vector2i((int(v["x"]) >> 9) & 127, (int(v["y"]) >> 9) & 127)


# --- FUN_0051f470 --------------------------------------------------------------

# The firewarrior's scan search: cells row by row, per cell the people in list
# order then (with flagA) the building arm. The FIRST hit returns: {kind 2,
# target the person}, {kind 3, target the building} or {kind 0}.
static func fw_search(me: Dictionary, r: int, flag_a: bool, flag_b: bool,
		sc: Scene) -> Dictionary:
	var c := cell_of(me)
	for cell in square(c.x, c.y, r):
		for q in sc.people(cell.x, cell.y):
			if int(q.get("type", 1)) == 1 and fw_person_ok(me, q, sc, flag_b):
				return {"kind": 2, "target": q}
		if flag_a:
			var b = sc.building(cell.x, cell.y)
			if b != null and fw_building_hit(me, b, sc):
				return {"kind": 3, "target": b}
			# 0x51f5fa..: "a footprint, or a plan (& 0x400 and FUN_004baab0)".
			var pl := enemy_plan(me, cell.x, cell.y, sc)
			if not pl.is_empty() and sc.in_los(pl):
				return {"kind": 3, "target": pl}
	return {"kind": 0, "target": null}


# --- the gathers ---------------------------------------------------------------

# FUN_0051d0b0's gather (0x51d1c5..0x51d5b3). Candidates in gather order, each
# {view, is_building, is_plan, dist, sub, vehicle, airship, claimed200000}; at
# most 64. `bpass` is `cmd[0] == 0x13 || cmd[1] & 2`.
static func fw_gather(me: Dictionary, r: int, bpass: bool, sc: Scene,
		centre := Vector2i(-1, -1)) -> Array:
	var out: Array = []
	# The square is the COMMAND's (`cmd[+6]`): the scan's 0x15 names the
	# scanner's own cell, a guard order (0xb) its marker cell (combat.md 21.2).
	var c := cell_of(me) if centre.x < 0 else centre
	var listed := {}
	for cell in square(c.x, c.y, r):
		for q in sc.people(cell.x, cell.y):
			if out.size() >= MAX_GATHER:
				break
			if int(q.get("type", 1)) == 1 and fw_person_ok(me, q, sc):
				out.append(_cand(me, q, false))
		if bpass and out.size() < MAX_GATHER:
			var b = sc.building(cell.x, cell.y)
			if b != null and not listed.has(int(b["id"])) \
					and _gather_building_ok(me, b, sc, true):
				listed[int(b["id"])] = true
				out.append(_cand(me, b, true))
			elif b == null and out.size() < MAX_GATHER:
				var pl := enemy_plan(me, cell.x, cell.y, sc)
				if not pl.is_empty() and not listed.has(int(pl["id"])) and sc.in_los(pl):
					listed[int(pl["id"])] = true
					var cp := _cand(me, pl, false)
					cp["is_plan"] = true
					out.append(cp)
	return out


static func _cand(me: Dictionary, q: Dictionary, is_building: bool) -> Dictionary:
	return {"view": q, "is_building": is_building, "is_plan": false,
		"dist": SpellRange.distance(int(me["x"]), int(me["y"]), int(q["x"]), int(q["y"])),
		"sub": int(q["sub"]), "vehicle": int(q.get("vehicle", 0)) != 0,
		"airship": (int(q["f10"]) & F10_AIRSHIP) != 0,
		"claimed200000": (int(q["f10"]) & CLAIM_FW) != 0,
		"claimed100000": (int(q["f10"]) & CLAIM_ORD) != 0}


# FUN_0051d0b0's gather for an ANGEL chooser (subtype 8; flags set at
# 0x51d15e: `[esp+0x13]` = `[esp+0x14]` = 1, LOS `[esp+0x17]` and the plan
# arm `[esp+0x18]` left 0). docs/engine/decodes/angel_of_death.md 3.4.
#   * a person on open ground: the common rule (incl. not LISTENING) and the
#     per-type tail, which lets an angel take anyone (0x51d300); no LOS test;
#   * a person INDOORS (`+0x0c & 0x800000`) only if the building on his cell
#     is a drum tower (`FUN_0040a3f0(p, 4)`, 0x51d349) — then the same tests
#     without the state check (0x51d35c..0x51d41b);
#   * a building (the `[esp+0x14]` arm, 0x51d458): an enemy footprint cell
#     (`cell & 0x200`; no plan cell, `[esp+0x18]` is 0), not yet listed, not
#     subtype 10 for a computer chooser, and it must HAVE occupants
#     (`+0xa6 != 0`, 0x51d55f — the firewarrior's `[esp+0x18]` skips this).
static func angel_gather(me: Dictionary, r: int, sc: Scene,
		centre := Vector2i(-1, -1)) -> Array:
	var out: Array = []
	var c := cell_of(me) if centre.x < 0 else centre
	var listed := {}
	for cell in square(c.x, c.y, r):
		for q in sc.people(cell.x, cell.y):
			if out.size() >= MAX_GATHER:
				break
			if int(q.get("type", 1)) == 1 and angel_person_ok(me, q, sc):
				out.append(_cand(me, q, false))
		if out.size() < MAX_GATHER:
			var b = sc.building(cell.x, cell.y)
			if b != null and not listed.has(int(b["id"])) \
					and _gather_building_ok(me, b, sc, false) and int(b.get("occ", 0)) != 0:
				listed[int(b["id"])] = true
				out.append(_cand(me, b, true))
	return out


# The angel's person rule (both branches of 0x51d22d..0x51d41b).
static func angel_person_ok(me: Dictionary, q: Dictionary, sc: Scene) -> bool:
	if (int(q["f0c"]) & F0C_INDOORS) == 0:
		return _person_common(me, q, sc)
	if not sc.is_in_tower(q):
		return false
	if int(q["hp"]) <= 0 or (int(q["f0c"]) & F0C_NO_PICK) != 0:
		return false
	if not is_enemy(sc, int(me["owner"]), int(q["owner"])):
		return false
	if sc.is_hidden(me, q):
		return false
	return (int(q["f10"]) & F10_INVISIBLE) == 0


# FUN_0051c4c0's gather (0x51c524..0x51c8b0). Candidates {view, kind, dist,
# claimed100000}: a cell's list as it stands (melee things sit among the
# people), then with `bpass` the enemy footprint. No range test and no
# occupancy test.
static func unit_gather(me: Dictionary, r: int, bpass: bool, sc: Scene,
		centre := Vector2i(-1, -1)) -> Array:
	var out: Array = []
	# The square is the COMMAND's, centred where the command says (a scan's is
	# centred on the scanner — the default; the 0x15 retry names its own).
	var c := cell_of(me) if centre.x < 0 else centre
	var listed := {}
	for cell in square(c.x, c.y, r):
		for q in sc.people(cell.x, cell.y):
			if out.size() >= MAX_GATHER:
				break
			if int(q.get("type", 1)) == 10:
				out.append(_ucand(me, q, K_JOIN if sc.can_join(q) else K_FULL))
			elif unit_person_ok(me, q, sc):
				out.append(_ucand(me, q, K_PERSON))
		if bpass and out.size() < MAX_GATHER:
			var b = sc.building(cell.x, cell.y)
			if b != null and not listed.has(int(b["id"])) \
					and _gather_building_ok(me, b, sc, false):
				listed[int(b["id"])] = true
				out.append(_ucand(me, b, K_BUILDING))
			elif b == null and out.size() < MAX_GATHER:
				var pl := enemy_plan(me, cell.x, cell.y, sc)
				if not pl.is_empty() and not listed.has(int(pl["id"])):
					listed[int(pl["id"])] = true
					out.append(_ucand(me, pl, K_PLAN))
	return out


static func _ucand(me: Dictionary, q: Dictionary, kind: int) -> Dictionary:
	return {"view": q, "kind": kind,
		"dist": SpellRange.distance(int(me["x"]), int(me["y"]), int(q["x"]), int(q["y"])),
		"claimed100000": (int(q["f10"]) & CLAIM_ORD) != 0}


# The bubble sort at 0x51d5ed / 0x51c8xx swaps only on strictly-less: a STABLE
# ascending sort. Returns the candidates' indices in order.
static func sorted_by_dist(cands: Array) -> Array:
	var idx: Array = []
	for i in range(cands.size()):
		var j := idx.size()
		idx.append(i)
		while j > 0 and int(cands[idx[j - 1]]["dist"]) > int(cands[i]["dist"]):
			idx[j] = idx[j - 1]
			j -= 1
		idx[j] = i
	return idx


# FUN_0051d0b0's choice (0x51d5ed..0x51dc7b) — see FireWarriors.pick_fw,
# which documents it; here so the angel (sim/Angel.gd) can call it without a
# preload cycle.
static func pick_cat(cands: Array, airborne_only := false, angel := false) -> int:
	var order := sorted_by_dist(cands)
	for i in order:
		var c: Dictionary = cands[i]
		if int(c["dist"]) > NEAR:
			break
		if not bool(c["is_building"]) and not bool(c["is_plan"]):
			return i
	var classes: Array = []
	for _k in range(9):
		classes.append([])
	for i in order:
		var c: Dictionary = cands[i]
		var k: int
		if bool(c["is_plan"]):
			k = 8
		elif bool(c["is_building"]):
			k = 7
		else:
			match int(c["sub"]):
				Person.M_PERSON_ANGEL: k = 1
				Person.M_PERSON_MEDICINE_MAN: k = 2
				Person.M_PERSON_SUPER_WARRIOR: k = 3
				_:
					if bool(c["vehicle"]):
						k = 4 if bool(c["airship"]) else 5
					else:
						k = 6
		if airborne_only and k >= 4:
			continue
		classes[k].append(i)
	var claim_key := "claimed100000" if angel else "claimed200000"
	for k in range(1, 9):
		for i in classes[k]:
			if not bool(cands[i][claim_key]):
				return i
	for k in range(1, 9):
		if not (classes[k] as Array).is_empty():
			return classes[k][0]
	return -1


# --- the preacher's picker — FUN_0051ce50 (combat.md §14, oracle preacher_pick) --

# FUN_00450450(a, b): the SQUARED torus distance between two positions, each
# axis delta folded across the torus like FUN_004503f0's (the same without the
# root). Only the ORDER of these matters (strictly-less, first of a tie wins).
static func dist2(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := absi(Phys.s16(bx) - Phys.s16(ax))
	var dy := absi(Phys.s16(by) - Phys.s16(ay))
	if dx > 0x8000:
		dx = 0x10000 - dx
	if dy > 0x8000:
		dy = 0x10000 - dy
	return dx * dx + dy * dy


# The preacher's picker over the command {point (hx, hy) in half-cell bytes,
# radii rx, ry}: rows outer from y - ry, cells from x - rx, two half-cells a
# step, (r + 1) of each, byte-wrapped. The NEAREST enemy preacher or shaman that
# is in no fight, not indoors (unless in a guard tower), alive, visible, not
# aboard and in a pickable state; the first of a tie. No claim, no cap, no
# gather list, no melee/building/plan arm. Returns {kind 2, view} or {kind 0}.
# The view needs `fight` (the engine's `+0x9d`: any fight, a duel included).
static func preacher_pick(me: Dictionary, hx: int, hy: int, rx: int, ry: int,
		sc: Scene) -> Dictionary:
	var best: Variant = null
	var bd := 0x0fffffff
	var x0 := (hx - rx) & 0xff
	var y := (hy - ry) & 0xff
	for _row in range(ry + 1):
		var x := x0
		for _col in range(rx + 1):
			var gx := (x & 0xfe) >> 1
			var gy := (y & 0xfe) >> 1
			for q in sc.people(gx, gy):
				if int(q.get("type", 1)) != 1:
					continue
				var s := int(q["sub"])
				if s != 4 and s != 7:
					continue
				if int(q.get("fight", 0)) != 0:
					continue
				var f0c := int(q["f0c"])
				if (f0c & F0C_INDOORS) != 0 and not sc.is_in_tower(q):
					continue
				if int(q["hp"]) <= 0 or (f0c & F0C_NO_PICK) != 0:
					continue
				if not is_enemy(sc, int(me["owner"]), int(q["owner"])):
					continue
				if sc.is_hidden(me, q) or sc.is_hidden(q, me):
					continue
				if (int(q["f10"]) & F10_INVISIBLE) != 0:
					continue
				if Person.state_refuses_pick(int(q["state"])):
					continue
				if int(q.get("vehicle", 0)) != 0 or (int(q["f10"]) & F10_AIRBORNE) != 0:
					continue
				var d := dist2(int(me["x"]), int(me["y"]), int(q["x"]), int(q["y"]))
				if d < bd:
					bd = d
					best = q
			x = (x + 2) & 0xff
		y = (y + 2) & 0xff
	if best == null:
		return {"kind": 0, "view": null}
	return {"kind": 2, "view": best}


# --- the preacher scan's search — FUN_0051f030 (preacher_stack.md §3, oracle
# preacher_search) ---------------------------------------------------------------
#
# The same square walk as the picker above (rows from y - ry, cells from x - rx,
# two half-cells a step, r + 1 of each), stopping at the FIRST hit. Two modes:
#
#   convert == false: the first enemy PREACHER or SHAMAN (sub 4/7) in no fight
#     (+0x9d), not indoors (no guard-tower exception here), in a state without
#     per-state flag 4, alive, not +0x0c & 0x10000, an un-allied enemy (the
#     alliance ROW is the searcher's), visible both ways, not invisible, the
#     type rule, not aboard -> res 2. With `listen`, every person of the
#     searcher's OWN tribe in state 0x17 met on the way is written to
#     `listener`, so it holds the LAST one before the hit (or the last overall).
#   convert == true: the first person of any OTHER subtype with an owner, in no
#     fight, not already listening (state 0x17), against whom the SEARCHER
#     passes the person rules with the roles reversed: the searcher's own hp,
#     +0x0c & 0x10000 and invisibility are tested, and the alliance row is the
#     other person's -> res 2, `found`. Nothing else about him is tested (not
#     his health, not indoors, not aboard): the sermon's sweep filters later.
static func preacher_search(me: Dictionary, hx: int, hy: int, rx: int, ry: int,
		listen: bool, convert: bool, sc: Scene) -> Dictionary:
	var out := {"res": 0, "listener": null, "found": null}
	var mo := int(me["owner"])
	var ms := int(me["sub"])
	var y := (hy - ry) & 0xff
	for _row in range(ry + 1):
		var x := (hx - rx) & 0xff
		for _col in range(rx + 1):
			for q in sc.people((x & 0xfe) >> 1, (y & 0xfe) >> 1):
				if int(q.get("type", 1)) != 1:
					continue
				var s := int(q["sub"])
				var qo := int(q["owner"])
				if not convert:
					if s == 4 or s == 7:
						if int(q.get("fight", 0)) != 0 or (int(q["f0c"]) & F0C_INDOORS) != 0 \
								or Person.state_refuses_pick(int(q["state"])):
							continue
						if int(q["hp"]) < 1 or (int(q["f0c"]) & F0C_NO_PICK) != 0:
							continue
						if not is_enemy(sc, mo, qo) or sc.is_hidden(me, q) or sc.is_hidden(q, me):
							continue
						if (int(q["f10"]) & F10_INVISIBLE) != 0:
							continue
						if not _search_type_rule(ms, s, sc.mode2):
							continue
						if int(q.get("vehicle", 0)) == 0:
							out["res"] = 2
							return out
					elif listen and qo == mo and int(q["state"]) == 0x17:
						out["listener"] = q
				else:
					if s == 4 or s == 7:
						continue
					if int(me["hp"]) < 1 or (int(me["f0c"]) & F0C_NO_PICK) != 0:
						continue
					if not is_enemy(sc, qo, mo) or sc.is_hidden(me, q) or sc.is_hidden(q, me):
						continue
					if (int(me["f10"]) & F10_INVISIBLE) != 0:
						continue
					if not _search_type_rule(s, ms, sc.mode2):
						continue
					if qo != NONE and int(q.get("fight", 0)) == 0 and int(q["state"]) != 0x17:
						out["res"] = 2
						out["found"] = q
						return out
			x = (x + 2) & 0xff
		y = (y + 2) & 0xff
	return out


# The inlined per-type rule of FUN_0051f030 (0x51f1f0.. / 0x51f3b1..), as
# (chooser subtype, target subtype): a preacher takes only preachers and
# shamans (any target in game mode & 2); a firewarrior never a shaman in game
# mode & 2; anyone else may take anything but an angel (subtype 8), which only
# another angel may take.
static func _search_type_rule(chooser: int, target: int, mode2: bool) -> bool:
	if chooser == 4:
		return mode2 or target == 4 or target == 7
	if chooser == 6:
		return not (mode2 and target == 7)
	return chooser == 8 or target != 8


# A clicked attack (0x1c) by a PREACHER (FUN_0051c3c0 0x51c3c8): the named thing
# comes back only if it is a PREACHER, or the command's flags byte has 0x40.
static func preacher_clicked_ok(target_sub: int, cmd_flags: int) -> bool:
	return target_sub == 4 or (cmd_flags & 0x40) != 0


# --- the claim -----------------------------------------------------------------

# FUN_0051fe40 for a FIREWARRIOR chooser (0x51feb7): `+0x32 = 0x30`, and the
# firewarrior's own claim bit. It never counts hunters.
static func claim_fw(v: Dictionary) -> void:
	v["a32"] = 0x30
	v["f10"] = int(v["f10"]) | CLAIM_FW


# FUN_0051fe40 for anyone else (0x51fe5f..0x51feb1): unless already claimed,
# one more hunter (+0x31 is a byte) and the timer reset; the bit is set once the
# count reaches the cap — 3 for a person or a plan, the building type's byte
# `typerec[+0x21]` for a building (`building_cap`, gamedata/building_types.json
# `claim_cap`).
static func claim_ord(v: Dictionary, building_cap := 3) -> void:
	if (int(v["f10"]) & CLAIM_ORD) != 0:
		return
	var n := (int(v["a31"]) + 1) & 0xff
	v["a31"] = n
	v["a32"] = 0x30
	var cap := building_cap if int(v.get("type", 1)) == 2 else 3
	if n >= cap:
		v["f10"] = int(v["f10"]) | CLAIM_ORD


# A MELEE pick (0x51cd..): `cap = FIGHT_DAMAGE[centre] / FIGHT_DAMAGE[brave] + 4`
# hunters, an unsigned 16-bit divide.
static func claim_melee(v: Dictionary, cap: int) -> void:
	if int(v["a31"]) < cap:
		v["a32"] = 0x20
		v["a31"] = int(v["a31"]) + 1
	else:
		v["f10"] = int(v["f10"]) | CLAIM_ORD


# FUN_0051fed0 — the claim's decay, from the person, building, plan and (inlined)
# melee thinks. `d` carries "claim" (the two bits), "claim_n" (+0x31) and
# "claim_t" (+0x32); `odd` is `+0x2e & 1`. Written in the listing's own order:
# the hunter count falls one on even turns (and the claim clears at zero), the
# timer falls one on every turn and clears everything when it runs out.
static func decay(d: Dictionary, odd: bool) -> void:
	var both: int = CLAIM_ORD | CLAIM_FW
	var bits := int(d.get("claim", 0))
	if (bits & CLAIM_ORD) == 0:
		return
	if not odd:
		if int(d.get("claim_n", 0)) == 0:
			bits &= ~both
		else:
			d["claim_n"] = int(d["claim_n"]) - 1
	var t := int(d.get("claim_t", 0))
	if t != 0:
		t -= 1
		d["claim_t"] = t
		if t == 0:
			d["claim_n"] = 0
			bits &= ~both
	d["claim"] = bits
