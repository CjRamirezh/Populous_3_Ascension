extends RefCounted
#
# A FIGHTER WALKS ON THE GENERIC MOVER (combat.md §24.1 / §24.4). The engine
# runs FUN_004e6d00 for every person before his state think (0x4d32d6); the
# duel's come-on (0x5187e1), the melee slot walk (0x519183), the duel front
# walk (FUN_00439030) and every building-attack walk only write the steer
# point (FUN_004e9dd0 / FUN_004e9e50) and roll the speed (FUN_004d5010 /
# FUN_004d4f40). So a fighter turns at 256 a turn and the step test refuses
# water, a footprint or a cliff - where the old path stepped him straight at
# his goal, snapping his facing and walking him across the sea.

const Person = preload("res://sim/Person.gd")
const Rig = preload("res://tests/guard_staged.gd").Rig


func run(t) -> void:
	print("\n[fighters walk on the generic mover]")
	_turn_rate(t)
	_water(t)
	_melee_roll(t)


# The come-on does NOT turn at the movement class's rate: the duel's enter
# FUN_00518480 sets `+0x0c |= 0x200000` (SNAP, 0x5184ad), so the mover's first
# step faces him straight at his man — the whole-fight oracle's duel attacker
# ran due east on his first turn (combat.md §29, fix 1). An earlier reading
# here had him turning one 256 notch.
func _turn_rate(t) -> void:
	var r = Rig.new()
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 40, 43)
	var f = r.cb.start_duel(a, b)
	t.check(f != null and int(a["state_sub"]) == 5, "fixture: a comes on (sub-state 5)")
	a["facing"] = 1024                       # turned away from b (who is at +y)
	# start_duel already ran the first think (the entry rolled and aimed).
	t.check(bool(a.get("fwalk", false)), "the entry aimed him (FUN_004e9dd0)")
	r.cb.fights_turn()
	t.check(int(a["facing"]) == 0,
		"the mover SNAPPED him straight at his man (0x200000, facing %d)"
		% int(a["facing"]))
	t.check(int(a.get("speed", 0)) > 0, "the come-on's run speed is his +0x5f")


# A belt of sea between the two: the step test refuses every step onto it, so
# the attacker never stands in the water however long he comes on.
func _water(t) -> void:
	var r = Rig.new()
	# Rows 40..47 at sea level. A corner is land when any of its 3x3
	# neighbours is (World._quad_bits), so cells 41..45 are open sea.
	for x in range(20, 61):
		for y in range(40, 48):
			r.w.alt[r.w.idx(x, y)] = 0
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 39)
	var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 40, 49)
	r.cb.start_duel(a, b)
	var wet := 0
	var turns := 0
	for i in range(40):
		r.cb.fights_turn()
		if int(a.get("fight", 0)) == 0:
			break
		turns += 1
		var cy := (int(a["py"]) >> 9) & 127
		if cy >= 41 and cy <= 45:
			wet += 1
	t.check(turns > 5, "fixture: the come-on ran (%d turns)" % turns)
	t.eq(wet, 0, "the attacker never stands on a sea cell (the step test refused it)")


# The slot walk rolls his walking speed every turn (FUN_004d4f40, 0x519191):
# one game-RNG draw per walking member per turn.
func _melee_roll(t) -> void:
	var r = Rig.new()
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 41, 41)
	var f = r.cb.create_melee(a, b)
	t.check(f != null, "fixture: a melee")
	var walkers := 0
	for q in [a, b]:
		if int(q["state_sub"]) == 0:
			walkers += 1
	var s0: int = int(r.ppl.seed)
	r.cb.fights_turn()
	if walkers > 0:
		t.check(int(r.ppl.seed) != s0, "a walking member draws the game RNG")
	var moving := 0
	for q in [a, b]:
		if bool(q.get("fwalk", false)) and int(q.get("speed", 0)) > 0:
			moving += 1
	t.check(walkers == 0 or moving > 0,
		"a member walking to his slot has a rolled speed and a steer point")
