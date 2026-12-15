extends RefCounted
#
# Lightning on a guard tower (docs/engine/decodes/lightning_tower.md): the
# strike puts the tower's occupant into state 0x2c, whose enter LOCKS him
# (`+0x0c |= 0x100000`, 0x4d30a0). The burn throws him out eight turns later
# (FUN_00408ab0 at counter 0x77), and neither the exit (FUN_004d80e0 mode 1)
# nor the burn's stun (`test [p+0x0e], 0x10`, 0x408b24) may change a locked
# state, so he still dies at 18 turns (0x4d3ab4). The tutorial (levl2079)
# waits for that death before box 542.
# run_tests.gd's test_lightning_tower hands itself in as `t`.

const PopWorld = preload("res://sim/World.gd")
const TowerOccupant = preload("res://sim/TowerOccupant.gd")
const PREACHER := 4


func run(t) -> void:
	print("\n[lightning tower: a zapped occupant stays zapped when thrown out]")
	var People = load("res://sim/People.gd")
	var Person = load("res://sim/Person.gd")
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 400
	var ppl = People.new()
	var p: Dictionary = ppl.spawn(PREACHER, 1, 40, 40)
	p["tower"] = 1
	p["flags"] = int(p.get("flags", 0)) | TowerOccupant.FLAG_IN_BUILDING | TowerOccupant.FLAG_FROZEN
	p["health"] = 0
	ppl.set_state(p, Person.STATE_ZAPPED)
	t.check((int(p["flags"]) & Person.FLAG_LOCKED) != 0,
		"state 0x2c's enter locks the person (0x4d30a6)")
	t.check(int(p.get("speed", -1)) == 0, "...and zeroes +0x5f (0x4d30a0)")
	TowerOccupant.vacate(p, ppl)
	t.check(int(p["state"]) == Person.STATE_ZAPPED,
		"a locked occupant leaving the tower keeps state 0x2c (mode 1 writes no state)")
	t.check((int(p["flags"]) & TowerOccupant.FLAG_IN_BUILDING) == 0,
		"...the inside bit still comes off (0x4d81da)")
	var died := -1
	for turn in range(40):
		for e in ppl.turn(w):
			if String(e.kind) == "death" and e.person == p:
				died = turn
		if died >= 0:
			break
	t.check(died >= 0, "the thrown-out zapped preacher dies (0x4d3ab4)")
	# 0x4d3ab7 clears the lock so the change into DEATH can happen; state
	# 3's own enter FUN_004d5c70 then locks him again (0x4d5cce, combat.md §29).
	t.check(int(p["state"]) == Person.STATE_DEATH and (int(p["flags"]) & Person.FLAG_LOCKED) != 0,
		"...in DEATH despite the lock (cleared at 0x4d3ab7), which state 3's enter sets again (0x4d5cce)")
	# Control: an unlocked occupant comes down into his default state.
	var q: Dictionary = ppl.spawn(PREACHER, 1, 42, 40)
	q["tower"] = 1
	q["flags"] = int(q.get("flags", 0)) | TowerOccupant.FLAG_IN_BUILDING
	ppl.set_state(q, 21)
	TowerOccupant.vacate(q, ppl)
	t.check(int(q["state"]) == Person.idle_state(PREACHER),
		"control: an unlocked occupant leaves in his default state")
	_oracle(t)


# Held to the exe: FUN_00408ab0's 0x77 arm run in Unicorn (tools/oracle_cases.py
# case_burn_eject_lock). Ours: Buildings.burn_eject_stuns decides the stun.
func _oracle(t) -> void:
	var B = load("res://sim/Buildings.gd")
	var f := FileAccess.open("res://gamedata/oracle/burn_eject_lock.json", FileAccess.READ)
	if f == null:
		t.check(false, "oracle burn_eject_lock fixture present")
		return
	var doc: Dictionary = JSON.parse_string(f.get_as_text())
	var n := 0
	var bad := 0
	for c in doc["cases"]:
		if int(c[3]) != 1:
			continue
		n += 1
		var p := {"flags": int(c[0]), "state": int(c[1])}
		var want_stun := int(c[4]) == 0x1a
		var ours_stun: bool = B.burn_eject_stuns(p)
		if ours_stun != want_stun or int(c[5]) != 0x18:
			bad += 1
	t.check(n == 6 and bad == 0,
		"burn_eject_lock: the stun follows the lock in all %d ejecting cases (%d bad)" % [n, bad])
