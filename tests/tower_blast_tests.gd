extends RefCounted
#
# A BLAST ON A GUARD TOWER'S MAN (play report, level 2: "I blasted the warrior
# out of the guard tower and he disappeared, then reappeared on the cliff next
# to it"). docs/engine/guard-tower.md §5.6.
#
# The knock reaches him (FUN_0050b740 has no inside-a-building test), but the
# only routine that moves a thrown person, FUN_004e6d00, returns at once on
# FROZEN (`+0x0c & 0x4000`, 0x4e6d14) — which a tower's man holds while he is
# up there (FUN_004d80e0 mode 0, 0x4d811f). So he is hurt and STAYS on his
# tower, the knock latched (0x80000 + the velocity), and flies only once he is
# put out (mode 1 clears 0x4000). Ours flew him five cells off while the tower
# record stayed on him: drawn on the tower, simulated on the hill.
#
# Real code throughout: People, Buildings, TowerOccupant.occupy/vacate,
# Shockwave (the Blast's damage), Tornado (the thrown-person turn).

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Tornado = preload("res://sim/Tornado.gd")
const Shockwave = preload("res://sim/Shockwave.gd")
const Buildings = preload("res://sim/Buildings.gd")
const TowerOcc = preload("res://sim/TowerOccupant.gd")
const Smoke = preload("res://render/BuildingSmoke.gd")
const Combat = preload("res://sim/Combat.gd")
const Constants = preload("res://sim/GameConstants.gd")


func run(t) -> void:
	print("\n[a Blast on a guard tower's man: latched, not flown]")
	var c = Constants.new()
	if not c.load_file():
		print("  (skip: no gamedata/constants.json)")
		return
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 300
	var ppl = People.new(c)
	var bl = Buildings.new(c)
	bl.register(7, "obj118", 60, 60, 0, TowerOcc.BUILDING_TOWER, 1)
	bl.set_capacity(7, bl.types.capacity(TowerOcc.BUILDING_TOWER))
	var war: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 60, 60)
	t.check(bl.enter(7, 1, war), "control: a red warrior goes up the tower")
	var st: Vector3i = TowerOcc.occupy(war, ppl, bl.items[7], Smoke.data())
	var tor = Tornado.new()
	tor.world = w
	tor.people = ppl
	var sw = Shockwave.new()
	sw.world = w
	sw.people = ppl
	sw.tornado = tor
	# A blue Blast landing just west of him.
	sw.spawn(st.x - 200, st.y, 0)
	var knocks := 0
	var hp0 := int(war["health"])
	for _i in range(12):
		for e in sw.turn():
			if String(e["kind"]) == "knock" and is_same(e["person"], war):
				knocks += 1
		tor.turn()
		ppl.turn(w)
	t.check(knocks > 0, "the shockwave reaches him (no inside-a-building test in FUN_0050b740)")
	t.check(int(war["health"]) < hp0, "...and hurts him (%d -> %d)" % [hp0, int(war["health"])])
	t.eq(Vector2i(int(war["px"]), int(war["py"])), Vector2i(st.x, st.y),
		"FROZEN: the physics never runs, so he is still ON the tower's marker")
	t.eq(Vector2i(int(war["gx"]), int(war["gy"])), Vector2i(60, 60), "...on the tower's cell")
	t.check(war.has("tower") and int(war["tower"]) == 7, "...and still the tower's occupant")
	t.eq(int(war["state"]), TowerOcc.STATE_IN_BUILDING, "the knock writes no state: still 21")
	t.check(not tor.victims.has(war), "he is not in the flight list")
	t.check(Tornado.is_latched(war), "the knock is LATCHED")
	t.check((int(war["flags"]) & Person.FLAG_DYING) != 0, "...0x80000 held (nothing but the physics clears it)")
	t.check(int(war.get("vx", 0)) != 0, "...and the impulse held in his velocity (vx %d)" % int(war.get("vx", 0)))
	# The pose: Main's "knock" event calls Tornado.on_thrown. FUN_004d3ea0 with
	# 0x80000 and the airborne bit (+0x10 & 0x400) clear picks ROLL (0x4d3f0c..
	# 0x4d3f1d) - his physics never ran, so not FLY.
	Tornado.on_thrown(war)
	t.eq(String(war.get("fanim", "")), "roll", "latched: the knock's pose is ROLL, not FLY")
	var cb = Combat.new(ppl, w, c)
	t.check(not Combat.scan_gate(cb._gate_view(war)),
		"while latched the scan gate refuses him (FUN_004d44e0, 0x80000)")

	# 0x4d43e4: the death check returns before the health test while 0x80000 is set.
	war["health"] = 0
	ppl.turn(w)
	t.check(not bool(war.get("dead", false)) and int(war["state"]) != Person.STATE_DEATH,
		"health 0 while latched: no death (FUN_004d43a0 skips on 0x80000)")
	war["health"] = 500

	# Put out (FUN_00407490 -> FUN_004d80e0 mode 1): 0x4000 comes off and the
	# held flight runs on his next think, from where he stood.
	TowerOcc.vacate(war, ppl)
	war["px"] = st.x
	war["py"] = st.y
	var landed := false
	var left := false
	for _i in range(200):
		for e in tor.turn():
			if is_same(e.get("person"), war) and String(e["kind"]) == "settle":
				landed = true
		ppl.turn(w)
		if int(war["gx"]) != 60 or int(war["gy"]) != 60:
			left = true
		if landed:
			break
	t.check(not Tornado.is_latched(war), "once he is out the latch is released")
	t.check(left, "...he flies on the held velocity (off the tower's cell)")
	t.check(landed, "...and lands and gets up like any thrown person")
	t.check((int(war["flags"]) & Person.FLAG_DYING) == 0, "the get-up clears 0x80000")

	# Perturbation control: an un-frozen man on the same cell IS flown at once.
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 70, 70)
	var sw2 = Shockwave.new()
	sw2.world = w
	sw2.people = ppl
	sw2.tornado = tor
	sw2.spawn(70 * 512 + 56, 70 * 512 + 256, 0)
	sw2.turn()
	t.check(tor.victims.has(b) and not Tornado.is_latched(b),
		"control: a man on the ground is flown, not latched")
	Tornado.on_thrown(b)
	t.eq(String(b.get("fanim", "")), "fly", "control: a flown man's knock pose stays FLY")

