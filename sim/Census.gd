extends RefCounted
#
# THE PEOPLE-TAB CENSUS — the per-turn walk that fills the local player's
# status counts `S`, boat counts `B` and balloon counts `L`, which the People
# tab (ui/SidePanel.gd `_fill_followers`) shows. DECODED 2026-10-20 from
# D3DPopTB `FUN_004ecac0`'s walk (0x4ece1c, 0x4ed04d..0x4ed162) and the status
# classifier `FUN_004513e0`; the write-up and every address is
# docs/formats/panel-layout.md, "The census that fills S, B, L".
#
# Status codes (the classifier's return): 1 SELECTED, 2 IDLE, 3 HOUSED,
# 4 BUSY — the four rows of the tab. 0 and 5 are counted but shown nowhere.
#
#     st = classify(person)                       S[subtype][st]++
#     if person selected (+0x7a & 0x80):          S[subtype][1]++     TWICE-COUNTED
#
# so a selected idle brave sits in BOTH the Selected and the Idle row.
#
# OURS / NOT MODELLED, each named here and in the doc:
#   * the Commandee toggle (`player[+0x93d] & 0x80`) switches the tab to LOCAL
#     twins of every table, restricted to people within 6144 units of the
#     camera point by the squared torus distance FUN_00450450 (`sq_dist`).
#     `run(..., local_p, local_r2)` implements it: with a point given, only
#     people/vehicles inside the disc are counted. The head counts (and the
#     has_boat/has_balloon bits) stay GLOBAL, as the engine's enable/visible
#     tests read the global words. DECODED 2026-10-20 (panel-layout.md).
#   * a standing follower's idle states (1, 0x11, 0x13) are read off the
#     standing-slot record `p["stand"]` (sim/Idle.gd), see person_status.
#   * the engine enters state 0x15 when a person goes indoors and the building
#     table is read for it; our sim keeps its own state, so "inside" is the
#     FLAG_IN_BUILDING bit (`+0x0c & 0x800000`, the same bit as `+0x0e & 0x80`)
#     and is treated as state 0x15 - a mapping of our representation onto the
#     engine's, not an open question.
#   * the command byte table is byte +0x08 of the 22-byte command record
#     (`0x5a7db8 + 22*cmd`; `gamedata/commands.json` "census", held equal to
#     CMD_NONE_SET by test_census_command_bytes). Only types 0..0x22 exist:
#     the one routine that writes a command record's type byte is
#     FUN_00438730, and each of its 38 call sites passes an immediate in
#     3..0x20 or copies the type of an existing record; the level reset zeroes
#     the pool (0x42c10f). So the table is never read past its 35 records, and
#     the `> 0x22` guard below is unreachable. DECODED.

const Person = preload("res://sim/Person.gd")
const Mana = preload("res://sim/Mana.gd")

const ST_NONE := 0
const ST_SELECTED := 1
const ST_IDLE := 2
const ST_HOUSED := 3
const ST_BUSY := 4
const ST_NOROW := 5

const STATE_INSIDE := 0x15          # "inside a building"

# The engine's columns, in screen order: 0 = every follower, then the units
# row's subtypes (brave, warrior, firewarrior, preacher, spy).
const COL_SUBTYPE := [0, 2, 3, 6, 4, 5]
const ROW_NAMES := ["Selected", "Idle", "Housed", "Busy", "Boats", "Balloons"]
const TIP_BASE := 777               # lang00: 777 + 6*row + col

# `FUN_004513e0` table 1, by STATE (`0x5a6f78`, stride 5, byte 0).
const STATE_IDLE_SET := [1, 4, 0x0d, 0x11, 0x12, 0x13, 0x18, 0x1a, 0x1e, 0x21, 0x29]
const STATE_BUSY_SET := [0x0a, 0x14, 0x17, 0x19, 0x1d, 0x1f, 0x23, 0x24, 0x26,
	0x27, 0x28, 0x2b]
const STATE_SELECTED_SET := [0x0b, 0x0c, 0x0e]
# ...table 2, by COMMAND (`0x5a7db8 + 22*cmd`): these read 0, 3..0x22 otherwise busy.
const CMD_NONE_SET := [0, 1, 2, 0x0c, 0x12, 0x14, 0x18]

var S := {}                 # subtype -> PackedInt32Array(6): [none, sel, idle, housed, busy, norow]
var B := PackedInt32Array()      # [0] total, [k] boats carrying >= 1 of subtype k (1..8)
var L := PackedInt32Array()      # the same for balloons
var has_boat := false       # player[+0x941] & 0x100
var has_balloon := false    # player[+0x941] & 0x200
var heads := {}             # subtype -> head count (player[+0xa27 + 2*subtype])
var local_heads := {}       # subtype -> the Commandee twin (player[+0xa39 + 2*subtype])
# (subtype * 8 + status) -> the people counted there (the SAME dictionaries as
# People.list), so a click can act on exactly the people a cell counted.
var _by := {}
var _in_bldg := {}                # person thing id -> building subtype (last run)

const COMMANDEE_R := 6144         # units: 12 cells; the test squares it
const COMMANDEE_R2 := COMMANDEE_R * COMMANDEE_R   # `cmp .., 0x2400000` (0x4ecb05)


func _init() -> void:
	reset()


func reset() -> void:
	S.clear()
	for k in range(Person.M_PERSON_BRAVE, Person.M_PERSON_SUPER_WARRIOR + 1):
		S[k] = PackedInt32Array([0, 0, 0, 0, 0, 0])
	B = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0])
	L = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0])
	has_boat = false
	has_balloon = false
	heads.clear()
	local_heads.clear()
	_by.clear()


# --- the classifier tables ----------------------------------------------------

static func state_status(state: int) -> int:
	if STATE_IDLE_SET.has(state):
		return ST_IDLE
	if STATE_BUSY_SET.has(state):
		return ST_BUSY
	if state == STATE_INSIDE:
		return ST_HOUSED
	if STATE_SELECTED_SET.has(state):
		return ST_SELECTED
	return ST_NONE


static func command_status(cmd: int) -> int:
	if CMD_NONE_SET.has(cmd) or cmd < 0 or cmd > 0x22:
		return ST_NONE
	return ST_BUSY


# `BLDG[subtype]+0x32`: huts 1-3 and 10-12 house; 4-9 and 13-16 are work.
static func building_status(sub: int) -> int:
	if (sub >= 1 and sub <= 3) or (sub >= 10 and sub <= 12):
		return ST_HOUSED
	if (sub >= 4 and sub <= 9) or (sub >= 13 and sub <= 16):
		return ST_BUSY
	return ST_NONE


# FUN_004513e0 on the engine's own inputs. `bldg_sub` is the subtype of the
# building on the person's cell (-1 for none), `preach_live` FUN_004df0e0's
# answer, `hearing` is `+0x76 & 0x40` (someone is listening).
static func status_of(subtype: int, state: int, cmd: int, inside: bool,
		bldg_sub: int, held: int, preach_live: bool, hearing: bool) -> int:
	if held != 0:
		return ST_SELECTED if state_status(state) == ST_SELECTED else ST_NOROW
	var v := ST_NONE
	if state == 0x0a:
		v = command_status(cmd)
	elif state == STATE_INSIDE and inside:
		v = building_status(bldg_sub) if bldg_sub >= 0 else state_status(state)
	else:
		v = state_status(state)
	if subtype == Person.M_PERSON_RELIGIOUS and preach_live and not hearing \
			and not inside:
		v = ST_IDLE           # a preacher with nobody listening is idle
	return v


# The engine state number of one of OUR people, as person_status derives it:
# 0x15 indoors, a standing follower's idle states from his stand record,
# otherwise the sim's own state. (sim/PickClass.gd reads the same number.)
static func engine_state(q: Dictionary) -> int:
	if (int(q.get("flags", 0)) & Mana.FLAG_IN_BUILDING) != 0:
		return STATE_INSIDE
	var state := int(q.get("state", 0))
	if state == Person.STATE_IDLE and q.has("stand"):
		var sub := int((q["stand"] as Dictionary).get("sub", 0))
		state = 1 if sub == -1 else (0x11 if sub == 11 else 0x13)
	return state


# The classifier for one of OUR people (see the header on "inside").
static func person_status(q: Dictionary, bldg_sub: int) -> int:
	var inside := (int(q.get("flags", 0)) & Mana.FLAG_IN_BUILDING) != 0
	var state := STATE_INSIDE if inside else int(q.get("state", 0))
	var cmd := Person.command_type(q)
	# Our people never leave state 10; the engine's idle states live in the
	# standing-slot record (sim/Idle.gd): sub -1 is state 1 ("no slot"), every
	# other sub is state 19, and the cross-cell walk (sub 11) is state 17 — all
	# three read IDLE in the state table. A person who is merely in state 10
	# with no stand record and no command is in no row at all.
	var live := Mana.preach_live(state, cmd, false)
	if state == Person.STATE_IDLE and q.has("stand"):
		var sub := int((q["stand"] as Dictionary).get("sub", 0))
		state = 1 if sub == -1 else (0x11 if sub == 11 else 0x13)
	return status_of(int(q.get("subtype", 0)), state, cmd, inside, bldg_sub,
		int(q.get("held", 0)), live, bool(q.get("preach_hit", false)))


# --- the walk -----------------------------------------------------------------

# Rebuild every table for `owner`. `people` is sim/People.gd, `buildings` the
# Buildings registry (lodgers say which building a person is in), `vehicles` the
# Vehicles registry. Any of the last two may be null.
func run(people, buildings, vehicles, owner := 0, local_p := Vector2i(-1, -1),
		local_r2 := -1) -> void:
	reset()
	var in_bldg := _in_bldg                # person thing id -> building subtype
	in_bldg.clear()
	var local := local_r2 >= 0 and local_p.x >= 0
	if buildings != null:
		for id in buildings.items:
			var b: Dictionary = buildings.items[id]
			for q in b.get("lodgers", []):
				if q is Dictionary:
					in_bldg[int(q.get("thing", -1))] = int(b.get("subtype", 0))
	for q in people.list:
		if bool(q.get("dead", false)) or int(q.get("owner", -1)) != owner:
			continue
		if is_ghost(q):
			continue                       # 0x4ecda8: counted in +0x9ed, nowhere else
		var sub := int(q.get("subtype", 0))
		if not S.has(sub):
			continue                       # shaman, wild, angel: not in the tables
		if local:
			var pp := pos_of(q)
			if sq_dist(pp.x, pp.y, local_p.x, local_p.y) >= local_r2:
				continue                   # 0x450450 < R^2 or not counted
		var st := person_status(q, int(in_bldg.get(int(q.get("thing", -1)), -1)))
		S[sub][st] += 1
		_add_member(sub, st, q)
		if bool(q.get("selected", false)):
			S[sub][ST_SELECTED] += 1
			_add_member(sub, ST_SELECTED, q)
	var hc := head_counts(people.list, owner, local_p if local else Vector2i(-1, -1),
		local_r2 if local else -1)
	heads = hc[0]                          # global, also under the toggle
	local_heads = hc[1]
	if vehicles != null:
		for id in vehicles.items:
			var V: Dictionary = vehicles.items[id]
			if bool(V.get("dead", false)) or int(V.get("owner", -1)) != owner:
				continue
			var air: bool = bool(vehicles.type_rec(int(V["sub"])).get("air", false))
			# The "owns one" bits are set before the occupied test - DECODED:
			# the census's vehicle case ORs +0x941 (0x4ed016 / 0x4ed036) and only
			# then tests `+0x9e == 0` (0x4ed040).
			if air:
				has_balloon = true
			else:
				has_boat = true
			var mask := 0
			var n := 0
			for p in V["slots"]:
				if p is Dictionary:
					n += 1
					mask |= 1 << int(p.get("subtype", 0))
			if n == 0:
				continue                   # +0x9e == 0: empty vehicles are not counted
			if local and sq_dist(int(V["x"]), int(V["y"]), local_p.x, local_p.y) >= local_r2:
				continue
			var T: PackedInt32Array = L if air else B
			T[0] += 1
			for k in range(1, 9):
				if (mask >> k) & 1:
					T[k] += 1
			if air:
				L = T
			else:
				B = T


# THE HEAD COUNTS, player[+0xa27 + 2*subtype] and the Commandee twin
# [+0xa39 + 2*subtype] — DECODED from D3DPopTB `FUN_004ecac0`'s thing walk
# (docs/formats/panel-layout.md, "What a unit cell counts"). Both are zeroed at
# the top of every census (0x4ecc29, 0x4ecc3e) and rebuilt from the ONE live
# thing list [0x890324], with these gates and no others:
#
#     +0x13 & 0x20 (fully created)          0x4ecd0b   every live thing has it
#     type +0x2a == 1 (person)              0x4ecd24
#     subtype != 1 (wild), != 8 (angel)     0x4ecd30 / 0x4ecd39
#     +0x11 & 8 (Ghost Army ghost) -> skip  0x4ecda8   (counted in +0x9ed instead)
#     word[+0xa27 + 2*subtype]++            0x4ecdd9
#     owner == local player, Commandee on, sq_dist < 6144^2:
#     word[+0xa39 + 2*subtype]++            0x4ece90
#
# Nothing tests where the person IS: a hut's lodger (state 0x15, unlinked from
# the cell lists but never from the thing list), a trainee inside a trainer
# (still his old subtype until the conversion), a passenger in a boat or
# balloon and a person in a death or conversion state are all counted. Only
# destruction (FUN_004edcf0, our People.remove) takes a person out. So the
# walk is over People.list, not over the drawn walkers. Returns
# [global, local]; `local` stays empty unless a point and radius are given.
# Subtypes 2..7 are always present (0 when none), the shaman included.
static func head_counts(list: Array, owner: int, local_p := Vector2i(-1, -1),
		local_r2 := -1) -> Array:
	var g := {}
	var l := {}
	var local := local_r2 >= 0 and local_p.x >= 0
	for k in range(Person.M_PERSON_BRAVE, Person.M_PERSON_MEDICINE_MAN + 1):
		g[k] = 0
		if local:
			l[k] = 0
	for q in list:
		if not (q is Dictionary):
			continue
		if bool(q.get("dead", false)) or int(q.get("owner", -1)) != owner:
			continue
		var sub := int(q.get("subtype", 0))
		if sub == Person.M_PERSON_WILD or sub == Person.M_PERSON_ANGEL:
			continue
		if is_ghost(q):
			continue
		g[sub] = int(g.get(sub, 0)) + 1
		if local:
			var pp := pos_of(q)
			if sq_dist(pp.x, pp.y, local_p.x, local_p.y) < local_r2:
				l[sub] = int(l.get(sub, 0)) + 1
	return [g, l]


static func is_ghost(q: Dictionary) -> bool:
	return (int(q.get("flags2", 0)) & Person.FLAG2_GHOST) != 0


# FUN_00450450: squared torus distance on 16-bit position words. dx = b - a,
# replaced by 0x10000 - |dx| when |dx| > 0x8000; same for y; dx^2 + dy^2.
static func sq_dist(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := absi(bx - ax)
	var dy := absi(by - ay)
	if dx > 0x8000:
		dx = 0x10000 - dx
	if dy > 0x8000:
		dy = 0x10000 - dy
	return dx * dx + dy * dy


# The Commandee toggle's disc test, as the census applies it to the local
# tables and the local head counts (0x4ecb05): squared torus distance from the
# person to the RAW camera point `p`, strictly below 6144^2.
static func in_commandee_disc(q: Dictionary, p: Vector2i) -> bool:
	var pp := pos_of(q)
	return sq_dist(pp.x, pp.y, p.x, p.y) < COMMANDEE_R2


# A person's engine position (units, 512 per cell); persons that never got
# one (fixtures) stand at their cell's centre.
static func pos_of(q: Dictionary) -> Vector2i:
	if q.has("px") and q.has("py"):
		return Vector2i(int(q["px"]) & 0xffff, int(q["py"]) & 0xffff)
	return Vector2i((int(q.get("gx", 0)) * 512 + 256) & 0xffff,
		(int(q.get("gy", 0)) * 512 + 256) & 0xffff)


# The classifier for a person against the buildings of the last `run`.
func status_for(q: Dictionary) -> int:
	return person_status(q, int(_in_bldg.get(int(q.get("thing", -1)), -1)))


func _add_member(sub: int, st: int, q: Dictionary) -> void:
	var key := sub * 8 + st
	if not _by.has(key):
		_by[key] = []
	(_by[key] as Array).append(q)


# The people a cell counted: `subtype` 0 means every follower subtype. A
# person already in the Selected row because of `st == 1` from the classifier
# AND the selected bit appears twice in the engine's COUNT; here he is listed
# once.
func members(subtype: int, status: int) -> Array:
	var out: Array = []
	var seen := {}                 # by thing id: Dictionary == compares CONTENT
	var subs: Array = S.keys() if subtype == 0 else [subtype]
	for k in subs:
		for q in _by.get(int(k) * 8 + status, []):
			var id := int(q.get("thing", -1))
			if not seen.has(id):
				seen[id] = true
				out.append(q)
	return out


# --- what a cell shows --------------------------------------------------------

# The gadget param (`+0x37`) of cell (row, col): rows 0-3 are 5*subtype + row
# (col 0 = subtype 0), row 4 the subtype, row 5 8 + subtype.
static func param(row: int, col: int) -> int:
	var sub: int = COL_SUBTYPE[col]
	if row < 4:
		return 5 * sub + row
	return sub if row == 4 else 8 + sub


static func tooltip_id(row: int, col: int) -> int:
	return TIP_BASE + 6 * row + col


# The count a cell prints.
func count_of(row: int, col: int) -> int:
	var sub: int = COL_SUBTYPE[col]
	if row < 4:
		if sub == 0:
			var t := 0
			for k in S:
				t += int(S[k][row + 1])
			return t
		return int(S[sub][row + 1])
	return int((B if row == 4 else L)[sub])


# `FUN_004054d0` / `FUN_004057d0`: is the cell enabled (not ghosted)?
func enabled(row: int, col: int) -> bool:
	if col == 0:
		return true
	return int(heads.get(COL_SUBTYPE[col], 0)) > 0


# Rows 4/5 exist only while the tribe owns a vehicle of that kind.
func visible(row: int) -> bool:
	if row < 4:
		return true
	return has_boat if row == 4 else has_balloon


func to_dict() -> Dictionary:
	var counts := []
	var en := []
	for row in range(6):
		var r := []
		var e := []
		for col in range(6):
			r.append(count_of(row, col))
			e.append(enabled(row, col))
		counts.append(r)
		en.append(e)
	return {"counts": counts, "enabled": en,
		"rows": [true, true, true, true, has_boat, has_balloon]}
