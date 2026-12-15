extends RefCounted
#
# THE PEOPLE TAB'S CLICK GRAMMAR — DECODED 2026-10-20 from D3DPopTB.exe and
# written up in docs/formats/panel-layout.md ("Clicks"); this file is its
# implementation, kept free of Main so the tests can drive it directly.
#
# Rows 0-3 (Selected / Idle / Housed / Busy), left click, `st = row + 1`,
# `sub` = the column's subtype (0 = column 0, every follower):
#
#     none  -> 0x7d  `click_one`   toggle the nearest matching follower
#     Ctrl  -> 0x72  `click_five`  the same pick MULTIPLE_SELECT_NUM (5) times
#     Shift -> 0x55  `click_all`   every match of that subtype (column 0:
#                    0x54, subtype ignored)
#
# The pick is FUN_004518c0: nearest to P among the local player's people with
# subtype == sub (or any when sub == 0) and, for st == 1, the SELECTED bit set,
# otherwise classifier status == st and the bit CLEAR; distance < R. It has NO
# shaman test, so a column-0 click can pick her (0x54/0x55 do skip her). The
# Selected row therefore inverts the whole grammar: the pick finds selected
# people and the handler turns them OFF.
#
# Rows 0-3, right click: the cycling zoom FUN_004de810 (`zoom_person`).
# Rows 4-5 (boats, balloons): 0x81 / 0x80 / 0x7f (`vehicle_*`) pick occupied
# vehicles carrying the subtype and select their PASSENGERS; right click is the
# cycling zoom FUN_004deb40 (`zoom_vehicle`).
#
# The Commandee toggle restricts every one of them to a disc of R = 6144 units
# (12 cells) round P by the squared torus distance FUN_00450450 (Census.sq_dist);
# with it off R is unlimited.
#
# `thing+0x10 & 0x80` / `& 0x800` are Person.selectable (FUN_004e3430; combat.md
# 22.6): not-selectable-in-this-state, and the Ghost Army ghost that Shift
# unlocks. The vehicle picker FUN_004514f0 is `vehicle_pick`, held whole by
# the `vehicle_pick` oracle.

const Census = preload("res://sim/Census.gd")
const Person = preload("res://sim/Person.gd")
const Vehicles = preload("res://sim/Vehicles.gd")
const PickClass = preload("res://sim/PickClass.gd")
const PopWorld = preload("res://sim/World.gd")

const MULTIPLE_SELECT_NUM := 5          # constant.dat P3CONST_MULTIPLE_SELECT_NUM (fallback)
# The live value, [0x5aa598] after the loader: Main sets it from
# GameConstants.runtime("MULTIPLE_SELECT_NUM") (docs/engine/constants.md).
static var multiple_select_num := MULTIPLE_SELECT_NUM
const UNLIMITED_R2 := 1 << 60           # 0x0fffffff squared: "no radius"

var list: Array = []                    # the player's people (People.list)
var census: Census = null               # run just before the action
var vehicles = null                     # Vehicles registry or null
var owner := 0
var shift := false                      # Shift held: FUN_004e3430 lets a ghost through
var commandee := false                  # player+0x93d & 0x80
# (p: Dictionary, on: bool) -> void; Main supplies the real selection write.
var setter: Callable = Callable()

# The cycling zooms' memory: word tables 0x899ed3 (st + 6*sub), 0x899f67
# (boats, per sub) and 0x899f79 (balloons). Values are thing / vehicle ids.
var person_mem := {}
var boat_mem := {}
var balloon_mem := {}


func radius_sq() -> int:
	return Census.COMMANDEE_R2 if commandee else UNLIMITED_R2


# FUN_004518c0, FUN_00451ac0 and FUN_004514f0 all measure from the CENTRE of
# the camera's cell: `and ax, 0xfe00 ; add ax, 0x100` on each word of
# player+0x24 (0x451942 / 0x451ae7 / 0x451519). Only the census's own disc
# (0x4ecb05) uses the raw point.
static func cell_centre(p: Vector2i) -> Vector2i:
	return Vector2i((p.x & 0xfe00) + 0x100, (p.y & 0xfe00) + 0x100)


# --- people ---------------------------------------------------------------------

func _in_disc(q: Dictionary, p: Vector2i) -> bool:
	if not commandee:
		return true
	var pp := Census.pos_of(q)
	return Census.sq_dist(pp.x, pp.y, p.x, p.y) < Census.COMMANDEE_R2


func _live(q) -> bool:
	return q is Dictionary and not bool(q.get("dead", false)) \
		and int(q.get("owner", -1)) == owner


# The type/status test of FUN_004518c0. `allow_selected` is the zoom's first
# pick (already-selected people allowed on every row but Selected).
func matches(q: Dictionary, sub: int, st: int, allow_selected := false) -> bool:
	if not _live(q):
		return false
	# FUN_004e3430: not selectable in this state; a ghost needs Shift.
	if not Person.selectable(q, shift):
		return false
	if sub != 0 and int(q.get("subtype", 0)) != sub:
		return false
	var sel := bool(q.get("selected", false))
	if st == Census.ST_SELECTED:
		return sel
	if sel and not allow_selected:
		return false
	if st == 0:
		return true                     # `status == 0`: any status (0x4518c0)
	return census.status_for(q) == st


# FUN_004518c0: nearest match to the centre of P's cell. The distance is
# FUN_004503f0, the INTEGER ROOT (FUN_00586000) of the squared torus distance,
# compared strictly against the best so far, which starts at isqrt(0x2400000)
# = 6144 with the Commandee toggle on and 0x0fffffff off — so two people whose
# distances share a floor(sqrt) tie, and the earlier list entry wins it
# (held by the cycling_zoom oracle, docs/engine/decodes/cycling_zoom.md 3).
func pick(sub: int, st: int, p: Vector2i, allow_selected := false):
	p = cell_centre(p)
	var best = null
	var best_d := 6144 if commandee else 0x0fffffff
	for q in list:
		if not matches(q, sub, st, allow_selected):
			continue
		var pp := Census.pos_of(q)
		var d := PopWorld.isqrt(Census.sq_dist(pp.x, pp.y, p.x, p.y))
		if d < best_d:
			best_d = d
			best = q
	return best


# FUN_00451720 with status 0 — the panel's "select one" (the units row): sweep
# the pick classes in the order of the byte table 0x59cd94 (SWEEP: available,
# large hut, full hut, hut with room, building crew, trainer, everyone else),
# nearest-first inside a class, within 12 cells of P ALWAYS (the radius is
# computed unconditionally at 0x451791), skipping the shaman and anyone already
# selected. Nobody found: with the Commandee toggle OFF the general picker
# 0x4518c0(player, sub, 0, &P, 0, 0) answers — no class, no shaman test,
# unlimited radius; with it ON, nobody. `classes` is each person's pick class
# (`pick_class`, sim/PickClass.gd; 6 when never written).
func pick_priority(sub: int, p: Vector2i):
	for cls in PickClass.SWEEP:
		var best = null
		var best_d := Census.COMMANDEE_R2
		for q in list:
			if not _live(q) or int(q.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN:
				continue
			if sub != 0 and int(q.get("subtype", 0)) != sub:
				continue
			if bool(q.get("selected", false)):
				continue                              # 0x451830
			if int(q.get("pick_class", 6)) != cls:
				continue
			var pp := Census.pos_of(q)
			var d := Census.sq_dist(pp.x, pp.y, p.x, p.y)
			if d < best_d:
				best_d = d
				best = q
		if best != null:
			return best
	if commandee:
		return null
	return pick(sub, 0, p)


# A person and the people sharing his vehicle (`+0x9f` -> vehicle slots).
func with_passengers(q: Dictionary) -> Array:
	var out: Array = [q]
	if vehicles != null and int(q.get("held", 0)) != 0:
		var v = vehicles.get_vehicle(int(q["held"]))
		if v != null:
			for s in v["slots"]:
				if s is Dictionary and not is_same(s, q):
					out.append(s)
	return out


# Apply `on` to a person and his co-passengers; returns how many CHANGED.
func _apply(q: Dictionary, on: bool) -> int:
	var n := 0
	for r in with_passengers(q):
		if bool(r.get("selected", false)) != on:
			n += 1
		setter.call(r, on)
	return n


# 0x7d: toggle the nearest match. Returns the number of people changed.
func click_one(sub: int, st: int, p: Vector2i) -> int:
	var q = pick(sub, st, p)
	if q == null:
		return 0
	return _apply(q, not bool(q.get("selected", false)))


# 0x72: the same pick five times, each one SELECTED. On the Selected row the
# pick returns people who are already selected, so nothing changes.
func click_five(sub: int, st: int, p: Vector2i) -> int:
	var n := 0
	for _i in range(multiple_select_num):
		var q = pick(sub, st, p)
		if q == null:
			break
		n += _apply(q, true)
	return n


# 0x54 (sub == 0: subtype ignored) / 0x55: every non-shaman match in the disc;
# the Selected row deselects every selected one instead.
func click_all(sub: int, st: int, p: Vector2i) -> int:
	var n := 0
	for q in list:
		if not _live(q) or int(q.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN:
			continue
		if sub != 0 and int(q.get("subtype", 0)) != sub:
			continue
		if not _in_disc(q, p):
			continue
		if st == Census.ST_SELECTED:
			if bool(q.get("selected", false)):
				n += _apply(q, false)
		elif census.status_for(q) == st:
			n += _apply(q, true)
	return n


# Dispatch on the panel's mode string ("one" | "five" | "all").
func click(mode: String, sub: int, st: int, p: Vector2i) -> int:
	match mode:
		"five":
			return click_five(sub, st, p)
		"all":
			return click_all(sub, st, p)
	return click_one(sub, st, p)


# FUN_004de810's step test (0x4de890..0x4de912 for the remembered person,
# 0x4de96b..0x4de9ec inside the walk): NOT the picker's test. Subtype when
# `sub != 0`; the Ghost Army bit `+0x11 & 8` (= +0x10 & 0x800) only with Shift
# — the not-selectable bit 0x80 that FUN_004e3430 also refuses is never read;
# the row's status (Selected: the bit; 0: any; else the classifier, with NO
# "and not selected" test); and FUN_00451ac0's disc, which passes a SHAMAN
# (`cmp [p+0x2b], 7`) unconditionally and otherwise, with the toggle on,
# needs the squared torus distance to the camera cell's centre < 0x2400000.
func _zoom_ok(q: Dictionary, sub: int, st: int, c: Vector2i) -> bool:
	if sub != 0 and int(q.get("subtype", 0)) != sub:
		return false
	if (int(q.get("flags2", 0)) & Person.FLAG2_GHOST) != 0 and not shift:
		return false
	if st == Census.ST_SELECTED:
		if not bool(q.get("selected", false)):
			return false
	elif st != 0 and census.status_for(q) != st:
		return false
	if int(q.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN or not commandee:
		return true
	var pp := Census.pos_of(q)
	return Census.sq_dist(pp.x, pp.y, c.x, c.y) < Census.COMMANDEE_R2


# FUN_004de810: the cycling zoom (docs/engine/decodes/cycling_zoom.md). Returns
# the person to show (or null); nothing is selected. `p` is the camera point.
# The remembered thing (word 0x899ed3[st + 6*sub]) must still be a live person
# of ours passing `_zoom_ok`; then the answer is the next of our people after
# him passing it, else the first from the head BEFORE him, else him again.
# Otherwise FUN_004518c0(me, sub, st, &P, shift, 1) picks from scratch.
func zoom_person(sub: int, st: int, p: Vector2i, _shift := false):
	shift = _shift
	var c := cell_centre(p)
	var key := st + 6 * sub
	var cur = null
	var rid := int(person_mem.get(key, -1))
	if rid > 0:
		for q in list:
			if int(q.get("thing", -2)) == rid:
				cur = q
				break
	var found = null
	if cur != null and _live(cur) and _zoom_ok(cur, sub, st, c):
		var seen := false
		for q in list:                                  # 0x4de956..0x4de9f3
			if is_same(q, cur):
				seen = true
			elif seen and _live(q) and _zoom_ok(q, sub, st, c):
				found = q
				break
		if found == null:
			for q in list:                              # 0x4dea0e..0x4deab5
				if is_same(q, cur):
					break
				if _live(q) and _zoom_ok(q, sub, st, c):
					found = q
					break
		if found == null:
			found = cur                                 # the word is left as it was
	else:
		found = pick(sub, st, c, true)
	person_mem[key] = int(found.get("thing", -1)) if found != null else -1
	return found


# --- vehicles ---------------------------------------------------------------------

func _passengers(v: Dictionary) -> Array:
	var out: Array = []
	for s in v["slots"]:
		if s is Dictionary:
			out.append(s)
	return out


# Is `v` a vehicle of row 4 (boats) / 5 (balloons)?
func _is_air(v: Dictionary) -> bool:
	return bool(vehicles.type_rec(int(v["sub"])).get("air", false))


# The census's vehicle test: the player's, occupied, in the disc, carrying a
# passenger of subtype `sub` (any when 0).
func vehicle_matches(v: Dictionary, air: bool, sub: int, p: Vector2i) -> bool:
	if bool(v.get("dead", false)) or int(v.get("owner", -1)) != owner:
		return false
	if _is_air(v) != air:
		return false
	var ps := _passengers(v)
	if ps.is_empty():
		return false
	if commandee and Census.sq_dist(int(v["x"]), int(v["y"]), p.x, p.y) >= Census.COMMANDEE_R2:
		return false
	if sub != 0:
		var has := false
		for q in ps:
			if int(q.get("subtype", 0)) == sub:
				has = true
				break
		if not has:
			return false
	return true


# FUN_004514f0(me, kind, sub, &P, any) — DECODED, held whole by the
# `vehicle_pick` oracle (cycling_zoom.md 6). P is snapped to its cell centre
# (0x451519). Two passes over the boat or balloon list while nothing is found,
# each starting from best = 0x0fffffff (the Commandee disc is a separate test,
# not the starting best):
#   * the player's, occupied (`+0x9e`), and inside the Commandee disc
#     (FUN_00450450 from the VEHICLE's position < 0x2400000; a model-7 exemption
#     at 0x4515b7 is the person picker's shaman test, unreachable for a vehicle);
#   * pass 0 only: skipped when SEAT 0 holds a live passenger with a command
#     (`+0xa7`) — seat 0 itself, not the first occupied seat (0x451618);
#   * the first seat (of the type's capacity) holding a live passenger of `sub`
#     (any when 0) who, unless `any`, is not `+0x10 & 0x80` and not selected
#     (`+0x7a & 0x80`) — no ghost test, and `any` skips both (0x4516ae);
#   * ranked by FUN_004503f0, the integer root of the squared torus distance
#     from that PASSENGER's position (0x4516db), strictly less wins — so a
#     floor(sqrt) tie keeps the earlier vehicle.
func vehicle_pick(air: bool, sub: int, p: Vector2i, any := false):
	p = cell_centre(p)
	for pass_no in range(2):
		var best = null
		var best_d := 0x0fffffff
		for id in vehicles.items:
			var v: Dictionary = vehicles.items[id]
			if bool(v.get("dead", false)) or int(v.get("owner", -1)) != owner \
					or _is_air(v) != air or int(v.get("count", 0)) == 0:
				continue
			if commandee and Census.sq_dist(int(v["x"]), int(v["y"]), p.x, p.y) \
					>= Census.COMMANDEE_R2:
				continue
			var slots: Array = v["slots"]
			if pass_no == 0 and not slots.is_empty() and slots[0] is Dictionary \
					and not bool(slots[0].get("dead", false)) \
					and Vehicles.has_order(slots[0]):
				continue
			var found = null
			for q in slots:
				if not (q is Dictionary) or bool(q.get("dead", false)):
					continue
				if sub != 0 and int(q.get("subtype", 0)) != sub:
					continue
				if not any and ((int(q.get("flags2", 0)) & Person.FLAG2_NOT_SELECTABLE) != 0
						or bool(q.get("selected", false))):
					continue
				found = q
				break
			if found == null:
				continue
			var pp := Census.pos_of(found)
			var d := PopWorld.isqrt(Census.sq_dist(pp.x, pp.y, p.x, p.y))
			if d < best_d:
				best_d = d
				best = v
		if best != null:
			return best
	return null


# FUN_004e31f0(vehicle, 1): select every passenger. Returns how many changed.
func _select_passengers(v: Dictionary) -> int:
	var n := 0
	for q in _passengers(v):
		if not bool(q.get("selected", false)):
			n += 1
		setter.call(q, true)
	return n


# 0x81 / 0x80: pick one / five vehicles. Returns vehicles picked.
func vehicle_pickn(air: bool, sub: int, p: Vector2i, count: int) -> int:
	var got := 0
	for _i in range(count):
		var v = vehicle_pick(air, sub, p)
		if v == null:
			break
		_select_passengers(v)
		got += 1
	return got


# 0x7f: every matching vehicle.
func vehicle_all(air: bool, sub: int, p: Vector2i) -> int:
	var got := 0
	for id in vehicles.items:
		var v: Dictionary = vehicles.items[id]
		if vehicle_matches(v, air, sub, p):
			_select_passengers(v)
			got += 1
	return got


func vehicle_click(mode: String, air: bool, sub: int, p: Vector2i) -> int:
	if vehicles == null:
		return 0
	match mode:
		"five":
			return vehicle_pickn(air, sub, p, multiple_select_num)
		"all":
			return vehicle_all(air, sub, p)
	return vehicle_pickn(air, sub, p, 1)


# FUN_004deb40: the cycling zoom over vehicles. Returns the vehicle or null.
func zoom_vehicle(air: bool, sub: int, p: Vector2i):
	if vehicles == null:
		return null
	p = cell_centre(p)            # FUN_00451ac0 (0x4deca7) and 0x4514f0 both snap
	var mem: Dictionary = balloon_mem if air else boat_mem
	var cur = vehicles.items.get(int(mem.get(sub, -1)), null)
	var found = null
	if cur != null and vehicle_matches(cur, air, sub, p):
		var seen := false
		for id in vehicles.items:
			var v: Dictionary = vehicles.items[id]
			if seen and vehicle_matches(v, air, sub, p):
				found = v
				break
			if is_same(v, cur):
				seen = true
		if found == null:
			for id in vehicles.items:
				var v2: Dictionary = vehicles.items[id]
				if vehicle_matches(v2, air, sub, p):
					found = v2
					break
	else:
		found = vehicle_pick(air, sub, p, true)      # 0x4deb40 passes any = 1
	mem[sub] = int(found["id"]) if found != null else -1
	return found
