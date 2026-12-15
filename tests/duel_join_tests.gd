extends RefCounted
#
# A THIRD MAN AND A FIGHT ALREADY UNDER WAY (play test: "two braves are
# fighting; my other troops won't join in"). Two engine rules, each with a
# control that shows the check can fail:
#
#  1. THE SEARCH'S MELEE ARM (FUN_0051eab0 0x51eccf..0x51ed0f). A melee thing
#     on a cell of the scan square is a hit (result 1) — unconditionally when
#     flagB is set (FUN_0051e5e0 sets it with flagA: an idle man), else only
#     while the melee lacks its claim bit `+0x10 & 0x100000`. Every member of a
#     melee is refused by the person arm, so without this arm nobody ever
#     scanned his way into a fight that was already a melee.
#  2. SUB-STATE 8, WAIT BY A DUEL (FUN_0051a2a0 0x51b071). A man whose
#     approach arrives at a target who is in a DUEL keeps him, stands, and
#     re-picks round himself (radius FUN_0051ff60 & ~1) when the duel is over
#     — usually turned into a melee, which the pick joins — or after 8 turns.
#     Ours dropped the attack on arrival.
#
# Who: braves and warriors scan a 5x5-cell square (radius 5 -> 4 half-cells)
# one turn in four when idle; a walking (ordered) man only his own cell. The
# firewarrior never brawls (FUN_0051dcc0) and the shaman runs no scan.

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Combat = preload("res://sim/Combat.gd")
const TargetPick = preload("res://sim/TargetPick.gd")
const Rig = preload("res://tests/guard_staged.gd").Rig


func run(t) -> void:
	print("\n[duel join: the search's melee arm, sub-state 8 wait by a duel]")
	_melee_arm(t)
	_joins(t)
	_wait_clock(t)


func _melee_arm(t) -> void:
	var r = Rig.new()
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 40, 40)
	var c: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, 41, 41)
	var f = r.cb.create_melee(a, b)
	t.check(f != null, "melee arm: a 1-v-1 melee stands on (40,40)")
	var fc := Vector2i((int(f["x"]) >> 9) & 127, (int(f["y"]) >> 9) & 127)
	t.check(not r.cb.is_target(c, a) and not r.cb.is_target(c, b),
		"control: the person arm refuses both members (0x51ebb7)")
	t.check(is_same(r.cb.search(c, 5, false, true), f),
		"flagB set: the melee itself is the hit (result 1, 0x51ecde)")
	t.check(is_same(r.cb.search(c, 5, false, false), f),
		"flagB clear: an unclaimed melee is still a hit")
	f["claim"] = TargetPick.CLAIM_ORD
	t.check(r.cb.search(c, 5, false, false) == null,
		"flagB clear and `+0x10 & 0x100000` set: no hit (0x51ecf8)")
	t.check(is_same(r.cb.search(c, 5, false, true), f), "...but flagB ignores the claim")
	f["claim"] = TargetPick.CLAIM_FW
	t.check(r.cb.search(c, 5, false, false) != null,
		"a brawler reads 0x100000, not the firewarrior's 0x200000")
	f["claim"] = 0
	t.check(is_same(r.cb.search_slow(c, 5, true, true), r.cb.search(c, 5, true, true)),
		"search_slow agrees with the fast path on a melee")
	var far: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, fc.x + 3, fc.y)
	t.check(r.cb.search(far, 5, true, true) == null,
		"three cells off is outside a warrior's 5x5 square")


# A live duel, a friend at a distance, one Rig per case.
func _case(sub: int, dist: int, ordered := false) -> Dictionary:
	var r = Rig.new()
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	var c: Dictionary = r.spawn(sub, 0, 40, 40 + dist)
	if ordered:
		c["ordered"] = true
		c["_goal"] = Vector2i(40, 40 + dist)   # standing on his goal: the Rig never moves him
		c.erase("stand")
	r.cb.start_duel(a, b)
	var res := {"joined_at": -1, "waited": false, "dropped": 0, "fight_kind_at_join": ""}
	for i in range(160):
		if ordered:
			c["ordered"] = true
		r.step()
		if c.has("duel_wait"):
			res["waited"] = true
		var cf = r.cb.fight_of(c)
		if cf != null:
			res["joined_at"] = i
			res["fight_kind_at_join"] = String(cf["kind"])
			res["same"] = is_same(cf, r.cb.fight_of(a)) or is_same(cf, r.cb.fight_of(b))
			break
	return res


func _joins(t) -> void:
	for sub in [Person.M_PERSON_BRAVE, Person.M_PERSON_WARRIOR]:
		var nm := "brave" if sub == Person.M_PERSON_BRAVE else "warrior"
		var r1 := _case(sub, 1)
		t.check(int(r1["joined_at"]) >= 0 and String(r1["fight_kind_at_join"]) == "melee",
			"duel: an idle %s beside a duel ends up in the MELEE it becomes (turn %d)"
				% [nm, int(r1["joined_at"])])
		t.check(bool(r1["waited"]), "...after standing by the duel (sub-state 8)")
		var r2 := _case(sub, 2)
		t.check(int(r2["joined_at"]) >= 0 and String(r2["fight_kind_at_join"]) == "melee",
			"duel: an idle %s two cells off joins too (5x5 square)" % nm)
		var r3 := _case(sub, 3)
		t.eq(int(r3["joined_at"]), -1, "control: an idle %s three cells off never joins" % nm)
	var rw := _case(Person.M_PERSON_BRAVE, 2, true)
	t.eq(int(rw["joined_at"]), -1,
		"control: a WALKING brave two cells off scans his own cell only (mode 2)")
	var rf := _case(Person.M_PERSON_SUPER_WARRIOR, 1)
	t.check(int(rf["joined_at"]) == -1 or String(rf["fight_kind_at_join"]) != "melee",
		"a firewarrior never joins a melee (FUN_0051dcc0, +0x2c & 0x40)")


# The 8-turn clock with the duel held still (no fight thinks run).
func _wait_clock(t) -> void:
	var r = Rig.new()
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	var c: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, 41, 40)
	r.cb.start_duel(a, b)
	c["attack"] = b
	r.cb._engage(c, b)
	t.check(c.has("duel_wait") and is_same(c.get("attack"), b),
		"wait: arriving at a duel he KEEPS the target (0x51ae1c -> sub-state 8)")
	var repick_at := -1
	for k in range(1, 12):
		r.cb.events.clear()
		var done: bool = r.cb._duel_wait_turn(c, b)
		if not c.has("duel_wait"):
			repick_at = k
			# The hit writes the new sub-state and the fresh bit and the
			# executor returns (0x51bc55..0x51bc93): sub-state 2 runs in his
			# NEXT think, so the call is done.
			t.check(done and is_same(c.get("attack"), b),
				"...the re-pick round himself takes the duellist again (a P candidate), from his next think")
			break
	t.eq(repick_at, Combat.DUEL_WAIT_TURNS, "wait: the re-pick comes on the 8th turn (+0x70 = 8)")
	# Target gone: drop.
	var r2 = Rig.new()
	var a2: Dictionary = r2.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b2: Dictionary = r2.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	var c2: Dictionary = r2.spawn(Person.M_PERSON_WARRIOR, 0, 41, 40)
	r2.cb.start_duel(a2, b2)
	c2["attack"] = b2
	r2.cb._engage(c2, b2)
	b2["health"] = 0
	t.check(r2.cb._duel_wait_turn(c2, b2) and c2.get("attack") == null,
		"wait: a target at no health ends it (0x51b076)")
