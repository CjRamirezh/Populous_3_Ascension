extends RefCounted
#
# THE DRUM-TOWER ALARM — FUN_0040bce0(tribe) -> FUN_0040bd20 per building
# (docs/engine/combat.md 22.12). Reached by the AI script's CALL_TO_ARMS and, for
# the human, by the B key: dispatcher command 0x7c (`push 0x7c` at 0x4ad2c5,
# input event 0xbf, default key row 'b' with no modifier).
#
# For each building of the tribe that is a type-4 tower whose FIRST occupant is a
# WARRIOR:
#   1. R = b + floor(z*b/2048), b = the constant.dat-patched *_DT_RADIUS of the
#      LAST live occupant, z the tower's altitude (TowerCoverage.radius, the same
#      formula as the radar; oracle c1_alarm_radius). Rings 0..R round the tower
#      (FUN_0049a2f0(2, 0, 0, R)); any non-water cell holding a live enemy
#      raises the alarm.
#   2. Every OWN person on a cell of that square is marked (+0x14 |= 0x10), and so
#      are the occupants of own dwellings (typerec[+0x48] & 0x400) in it.
#   3. Every marked person in a state whose flags1 byte has 0x10 (`0x5a6f7a +
#      5*state`: idle, can't-get-there, ...) is given ONE shared command 0x13 at
#      the tower's front point, radius 2R - 4, in the SPECIAL slot
#      (FUN_00436d00(p, cmd, -1)), `+0x0c |= 0x10` (re-think) — EXCEPT a person
#      in state 10 whose current record is live and whose command-type flag
#      byte (flags >> 16) has 0x80 (0x13, 0x15, 0x1c ...). A guard's command 0xb
#      byte is 0x44, so a guard is NOT exempt: when the special 0x13 finishes the
#      executor moves him to the next queued marker (GuardOrder.special_done).
#
# DEPARTURES, ours:
#   * "A live enemy" is Combat.is_target(first occupant, q): the common person
#     rule without FUN_00416d70's line-of-sight test (it hides spies, which
#     is_target already handles).
#   * The special slot is an AttackStates machine flagged `special`: it runs the
#     0x13 pick over the square and, when it ends, calls `special_done`.
#   * `+0x14 |= 0x2000000` (0x40c37e, set right after the special command's
#     FUN_00436d00) is `sp_keep`: it stops a later special command (his own
#     scan attack while out) from overwriting the home cell +0x83 (0x436d72),
#     so FUN_0043d0e0 sends him back to the building he was called from
#     (AttackStates.special_return, Main._special_return).

const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Idle = preload("res://sim/Idle.gd")
const TowerCoverage = preload("res://sim/TowerCoverage.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const ActionCursor = preload("res://ui/ActionCursor.gd")

const WARRIOR := 3
const DWELLING_BIT := 0x400            # typerec[+0x48]
const STATE_FLAG_ALARM := 0x10         # (0x5a6f7a + 5*state) & 0x10
const CMD_ATTACK_PLACE := 0x13
const CMD_EXEMPT_BIT := 0x800000       # byte[0x5a7dcc + 22*type] & 0x80 == flags & 0x800000

var buildings = null
var people = null
var combat = null
var world = null
var constants = null
var events: Array = []                 # {"kind": "alarm", building, raised, given}


# R, FUN_0040bd20's radius block (0x40bdc3..0x40be0f), oracle c1_alarm_radius.
static func radius_for(b: int, z: int) -> int:
	return TowerCoverage.radius_one(b, z)


# Whether command type `t` exempts a state-10 person (its flags byte has 0x80).
static func exempt_command(t: int) -> bool:
	return (int(ActionCursor.command(t).get("flags", 0)) & CMD_EXEMPT_BIT) != 0


# Whether the person may be given the special command.
static func eligible(p: Dictionary) -> bool:
	var s := int(p["state"])
	if s < 0 or s >= Person.STATE_FLAGS1.size():
		return false
	if (int(Person.STATE_FLAGS1[s]) & STATE_FLAG_ALARM) == 0:
		return false
	if s == Person.STATE_IDLE:
		var h := PersonCommands.head(p)
		if not h.is_empty() and exempt_command(int(h["type"])):
			return false
		var a = p.get("acmd")
		if p.get("attack") != null and a is Dictionary and exempt_command(int(a.get("type", 0))):
			return false
	return true


# FUN_0040bce0: every tower of `tribe`. Returns the people given the command.
func sound(tribe: int) -> Array:
	var given: Array = []
	if buildings == null or people == null:
		return given
	for id in buildings.items.keys():
		var b: Dictionary = buildings.items[id]
		if int(b.get("owner", -1)) != tribe:
			continue
		given.append_array(_tower(tribe, b))
	return given


func _tower(tribe: int, b: Dictionary) -> Array:
	var none: Array = []
	if int(b["subtype"]) != TowerCoverage.BUILDING_TOWER:
		return none
	var subs := TowerCoverage.occupant_subtypes(b)
	if subs.is_empty() or int(subs[0]) != WARRIOR:
		return none
	var first = null
	for q in b.get("lodgers", []):
		if q != null and q is Dictionary:
			first = q
			break
	if first == null:
		return none
	var r := TowerCoverage.radius(subs, int(b.get("z", 0)), constants)
	if r <= 0:
		return none
	var rings: Array = Idle.rings()
	var cells: Array = []
	var gx := int(b["gx"])
	var gy := int(b["gy"])
	for ri in range(mini(r, rings.size() - 1) + 1):
		for o in rings[ri]:
			cells.append(Vector2i(PopWorld.wrapc(gx + int(o.x)), PopWorld.wrapc(gy + int(o.y))))
	var raised := false
	for c in cells:
		if world != null and (int(world.terrain_class_flags(c.x, c.y)) & PopWorld.CLASS_WATER) != 0:
			continue
		var occ = people.cell_people(c.x, c.y)
		if occ != null:
			for q in occ:
				if combat != null and combat.is_target(first, q):
					raised = true
					break
		if raised:
			break
	if not raised:
		return none
	# Step 2: mark the tribe's people in the square, and the dwellers.
	var marked: Array = []
	for c in cells:
		var here = people.cell_people(c.x, c.y)
		if here != null:
			for q in here:
				if int(q.get("owner", -1)) == tribe and not bool(q.get("dead", false)) \
						and not _has(marked, q):
					marked.append(q)
		var bid: int = buildings.building_on_cell(c.x, c.y)
		if bid >= 0:
			var ob: Dictionary = buildings.items[bid]
			if int(ob.get("owner", -1)) == tribe and buildings.types != null \
					and (buildings.types.geti(int(ob["subtype"]), "flags", 0) & DWELLING_BIT) != 0:
				for q in ob.get("lodgers", []):
					if q != null and q is Dictionary and not _has(marked, q):
						marked.append(q)
	# Step 3: the shared 0x13 at the tower's front point, radius 2R - 4.
	var front: Vector2i = buildings.door_units(b)
	if front.x < 0:
		front = Vector2i(gx * 512 + 256, gy * 512 + 256)
	var cmd := {"type": CMD_ATTACK_PLACE, "flags": 0, "hx": (front.x >> 8) & 0xff,
		"hy": (front.y >> 8) & 0xff, "rx": maxi(0, 2 * r - 4), "ry": maxi(0, 2 * r - 4)}
	var given: Array = []
	for q in marked:
		if not eligible(q) or combat == null or combat.states == null:
			continue
		q["rethink"] = true                       # +0x0c |= 0x10
		combat.states.begin_special(q, cmd.duplicate())
		q["sp_keep"] = true                       # 0x40c37e: `+0x14 |= 0x2000000` after the call
		given.append(q)
	events.append({"kind": "alarm", "building": int(b["id"]) if b.has("id") else -1,
		"marked": marked.size(), "given": given.size(), "radius": r})
	return given


static func _has(a: Array, q: Dictionary) -> bool:
	for x in a:
		if is_same(x, q):
			return true
	return false
