extends RefCounted
#
# A BUILDING'S "ENEMY NEAR ME" LATCH — FUN_00408ed0 @0x408ed0, run from the
# building think one turn in four while `+0x9c & 0x10` ("under attack",
# FUN_0040bae0 / Buildings.mark_attacked) is up. It walks the people standing
# on the building's footprint cells and, if none of them QUALIFIES as an enemy,
# clears the bit (`and word [esi+0x9c], 0xffef`, 0x409121). While it holds, the
# enemy scan's allied-building arm keeps answering 3 for the building, so its
# defenders keep coming.
#
# The person qualifies when (listing 0x409004..0x4090ec):
#   * a person (`+0x2a == 1`), not in a fight (`+0x9d == 0`), not aboard
#     (`+0x9f == 0`), and in a state whose flag byte `0x5a6f7a + 5*state` has
#     bit 4 CLEAR (the same refusal as the brave's picker);
#   * health `> 0`, not `+0x0c & 0x10000`;
#   * not allied (FUN_00416d70: either owner 0xff, or the same owner, or an
#     alliance bit) and a different, real owner;
#   * NOT hidden by the disguise pair, BOTH ways (0x409086, 0x409098):
#         appears(person, building.owner)  or  appears(BUILDING, person.owner)
#     The second call hands the BUILDING to the spy test. It only checks
#     `+0x2b == 5`, which on a building is the TEMPLE, and reads the temple's
#     `+0xb2` — never written for a building (spy.md 7, popwrites: no building
#     base among 54 writers) and zeroed by the allocator, i.e. "disguised as
#     tribe 0, countdown 0". So a TEMPLE refuses every BLUE person (owner 0).
#   * not invisible (`+0x11 & 0x10`);
#   * and the per-building-type rule (0x4090aa..0x4090e8):
#         guard tower (4): game mode & 2 -> anyone, else only a preacher (4)
#                          or the shaman (7)
#         spy hut (6):     mode & 2 clear -> anyone; set -> anyone but the shaman
#         subtype 8:       anyone
#         any other:       anyone but the angel (8)

const Spy = preload("res://sim/Spy.gd")
const TargetPick = preload("res://sim/TargetPick.gd")
const Person = preload("res://sim/Person.gd")

const ATTACKED_MASK := 3          # `test byte [esi+0x2e], 3`: one turn in four
const NO_OWNER := 0xff

const TOWER := 4
const SPY_HUT := 6
const EIGHT := 8
const F0C_NO_PICK := 0x10000


# The building as the spy test sees it: a thing whose `+0xb2` was never written.
static func building_as_spy(b: Dictionary) -> Dictionary:
	return {"subtype": int(b.get("subtype", 0)), "owner": int(b.get("owner", -1)),
		"spy_b2": 0}


static func _owner_byte(o: int) -> int:
	return o if o >= 0 and o < 255 else NO_OWNER


# FUN_00416d70(person, building): true when they are not enemies.
static func allied(bo: int, po: int, allied_fn: Callable) -> bool:
	if po == NO_OWNER or bo == NO_OWNER:
		return true
	if po == bo:
		return true
	return allied_fn.is_valid() and bool(allied_fn.call(bo, po))


static func qualifies(b: Dictionary, q: Dictionary, mode2: bool, allied_fn: Callable) -> bool:
	if int(q.get("health", 0)) <= 0:
		return false
	if bool(q.get("dead", false)):
		return false
	if int(q.get("fight", 0)) != 0 or int(q.get("held", 0)) != 0:
		return false
	if Person.state_refuses_pick(int(q.get("state", 0))):
		return false
	if (int(q.get("flags", 0)) & F0C_NO_PICK) != 0:
		return false
	var bo := _owner_byte(int(b.get("owner", -1)))
	var po := _owner_byte(int(q.get("owner", -1)))
	if allied(bo, po, allied_fn) or po == bo or po == NO_OWNER:
		return false
	if Spy.appears(q, bo):
		return false
	if Spy.appears(building_as_spy(b), po):
		return false
	if (int(q.get("flags2", 0)) & TargetPick.F10_INVISIBLE) != 0:
		return false
	var bs := int(b.get("subtype", 0))
	var ps := int(q.get("subtype", 0))
	if bs == TOWER:
		if mode2:
			return true
		return ps == Person.M_PERSON_RELIGIOUS or ps == Person.M_PERSON_MEDICINE_MAN
	if bs == SPY_HUT:
		if not mode2:
			return true
		return ps != Person.M_PERSON_MEDICINE_MAN
	if bs == EIGHT:
		return true
	return ps != Person.M_PERSON_ANGEL


# Is anyone in `persons` (the people on the footprint cells) a qualifying enemy?
static func enemy_near(b: Dictionary, persons: Array, mode2: bool, allied_fn: Callable) -> bool:
	for q in persons:
		if q != null and qualifies(b, q, mode2, allied_fn):
			return true
	return false
