extends RefCounted
#
# Work package WP06 (docs/gap-register.md, "Computer player: availability,
# attack parties and tasks"): the rows closed by reading D3DPopTB.exe, each
# held to the arithmetic its doc names.

const GameAISim = preload("res://sim/GameAISim.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Buildings = preload("res://sim/Buildings.gd")
const World = preload("res://sim/World.gd")
const AIV = preload("res://sim/AIVehicles.gd")
const LightningBolt = preload("res://sim/LightningBolt.gd")
const Vehicles = preload("res://sim/Vehicles.gd")


func run(t) -> void:
	_walking_to_train(t)
	_defend_count(t)
	_force_tooltip(t)
	_no_bldg_panel(t)
	_ghost_melee(t)
	_guard_walkable(t)
	_sulk_unmask(t)
	_pick_classes(t)
	_fireball_credit(t)
	_escort(t)
	_wp06_07_oracles(t)
	_building_damage_credit(t)
	_shaman_hunt_orders(t)
	_train_wait_clock(t)


func _world() -> Dictionary:
	var w = World.new()
	for y in range(30, 50):
		for x in range(30, 50):
			w.set_alt(x, y, 400)
	var ppl = People.new()
	var bld = Buildings.new()
	bld.register(1, "obj117", 40, 40, 0, 5, 1)         # tribe 1's temple
	bld.register(2, "obj117", 44, 44, 0, 7, 1)         # ...and a warrior hut
	var sim = GameAISim.new()
	sim.people = ppl
	sim.buildings = bld
	sim.world = w
	return {"sim": sim, "people": ppl, "buildings": bld}


# WP06-03: 0x004f2ac0(player, bsub, exclude) — TRAIN tasks by state (jump table
# 0x4f2bec) plus people walking in with command 8.
func _walking_to_train(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	sim.tasks[1] = [
		{"type": GameAISim.TASK_TYPE_TRAIN, "state": 3, "building": 1, "want": 4, "got": 0},
		{"type": GameAISim.TASK_TYPE_TRAIN, "state": 5, "building": 1, "want": 0, "got": 2},
		{"type": GameAISim.TASK_TYPE_TRAIN, "state": 2, "building": 1, "want": 9, "got": 9},
		{"type": GameAISim.TASK_TYPE_TRAIN, "state": 7, "building": 1, "want": 9, "got": 9},
		{"type": GameAISim.TASK_TYPE_TRAIN, "state": 3, "building": 2, "want": 6, "got": 0},
		null, null, null, null, null]
	var walker: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 35, 35)
	walker["to_hut"] = 1
	var other: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 35, 36)
	other["to_hut"] = 1                                # not tribe 1's
	t.eq(sim._walking_to_train(1, 5, -1), 4 + 2 + 5 + 0 + 1,
		"0x4f2ac0: state 3 adds want (T+8), 5 adds got (T+4), 2 adds 5, 7 adds 0, +1 walker")
	t.eq(sim._walking_to_train(1, 5, 0), 2 + 5 + 1, "0x4f2ac0: the excluded slot is skipped")
	t.eq(sim._walking_to_train(1, 7, -1), 6, "0x4f2ac0: by building SUBTYPE, not by id")


# WP06-03: 0x004f4030's count and its preacher arm (0x4f41a0..0x4f4229).
func _defend_count(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	for i in range(3):
		ppl.spawn(Person.M_PERSON_RELIGIOUS, 0, 40 + i, 41)
	ppl.spawn(Person.M_PERSON_SUPER_WARRIOR, 1, 20, 20)    # ours: one firewarrior, no preacher
	var d := {}
	sim._defend_count(1, d, Vector2i(40, 40))
	t.eq(int(d["enemies"]), 3, "defend count: three enemy preachers in the box")
	t.eq(int(d["want_fw"]), 3 * 133 / 100, "defend count: no preachers of ours -> firewarriors GAIN the preacher count")
	t.eq(int(d["want_preacher"]), (3 >> 2) + 3 * 133 / 100,
		"defend count: ...and the preacher count is NOT zeroed (`add [esi+0x16], cx` only)")
	# Neither preachers nor firewarriors: the total is zeroed.
	var g2 := _world()
	for i in range(2):
		g2["people"].spawn(Person.M_PERSON_RELIGIOUS, 0, 40 + i, 41)
	var d2 := {}
	g2["sim"]._defend_count(1, d2, Vector2i(40, 40))
	t.eq(int(d2["enemies"]), 0, "defend count: no preachers and no firewarriors -> total zeroed")
	# An invisible enemy is skipped; a subtype outside the class table still counts.
	var g3 := _world()
	var inv: Dictionary = g3["people"].spawn(Person.M_PERSON_WARRIOR, 0, 40, 41)
	inv["invisible_turns"] = 50
	g3["people"].spawn(Person.M_PERSON_ANGEL, 0, 41, 41)
	var d3 := {}
	g3["sim"]._defend_count(1, d3, Vector2i(40, 40))
	t.eq(int(d3["enemies"]), 1, "defend count: invisible skipped (0x4f4119), an angel counts in +0x22 (ja 0x4f4149)")
	t.eq(int(d3["want_warrior"]), 0, "defend count: ...the angel joins no class")


func _v(v: int) -> Dictionary:
	return {"raw": v, "kind": "value", "value": v}


# WP06-11: FORCE_TOOLTIP x y kind duration (0x490c40 -> FUN_0044d7f0).
func _force_tooltip(t) -> void:
	var sim = GameAISim.new()
	var got: Array = []
	sim.force_tooltip = func(mode: int, word: int, frames: int) -> void:
		got.append([mode, word, frames])
	sim.command(1, GameAISim.CMD_FORCE_TOOLTIP, "FORCE_TOOLTIP", [_v(81), _v(100), _v(0), _v(120)])
	sim.command(1, GameAISim.CMD_FORCE_TOOLTIP, "FORCE_TOOLTIP", [_v(20), _v(30), _v(1), _v(5)])
	sim.command(1, GameAISim.CMD_FORCE_TOOLTIP, "FORCE_TOOLTIP", [_v(20), _v(30), _v(7), _v(5)])
	t.eq(got, [[1, 80 | (100 << 8), 120], [2, 20 | (30 << 8), 5], [7, 20 | (30 << 8), 5]],
		"FORCE_TOOLTIP: kind 0 -> mode 1, 1 -> mode 2, else as given; word = x | y << 8 (half-cells), duration as given")
	sim.cell_shift = Vector2i(3, -2)
	got.clear()
	sim.command(1, GameAISim.CMD_FORCE_TOOLTIP, "FORCE_TOOLTIP", [_v(20), _v(30), _v(0), _v(1)])
	t.eq(got, [[1, 26 | (26 << 8), 1]], "FORCE_TOOLTIP: level-file coordinates take the recentre shift")


# WP06-12: SET_SPECIAL_NO_BLDG_PANEL ON|OFF (0x48e13d -> 0x49a130 / 0x49a160)
# and its reader's gate on the Buildings tab (0x44bfd8).
func _no_bldg_panel(t) -> void:
	var sim = GameAISim.new()
	var seen: Array = []
	sim.no_bldg_panel_changed = func(on: bool) -> void: seen.append(on)
	var on := {"raw": 1022, "kind": "enum", "value": 1022}
	var off := {"raw": 1023, "kind": "enum", "value": 1023}
	sim.command(2, GameAISim.CMD_SET_SPECIAL_NO_BLDG_PANEL, "SET_SPECIAL_NO_BLDG_PANEL", [on])
	t.check(sim.no_bldg_panel, "NO_BLDG_PANEL ON sets the bit")
	sim.command(2, GameAISim.CMD_SET_SPECIAL_NO_BLDG_PANEL, "SET_SPECIAL_NO_BLDG_PANEL", [_v(5)])
	t.check(sim.no_bldg_panel, "NO_BLDG_PANEL: any word but ON/OFF does nothing")
	sim.command(2, GameAISim.CMD_SET_SPECIAL_NO_BLDG_PANEL, "SET_SPECIAL_NO_BLDG_PANEL", [off])
	t.check(not sim.no_bldg_panel, "NO_BLDG_PANEL OFF clears it")
	t.eq(seen, [true, false], "NO_BLDG_PANEL: the panel is told on each change")
	var sp = preload("res://ui/SidePanel.gd").new()
	var braves := [0]
	sp.local_braves = func() -> int: return int(braves[0])
	t.check(sp.build_tab_allowed(), "Buildings tab: open while the bit is clear")
	sp.no_bldg_panel = true
	t.check(not sp.build_tab_allowed(), "Buildings tab: refused with the bit set and no braves (0x44bffc)")
	braves[0] = 3
	t.check(sp.build_tab_allowed(), "Buildings tab: ...but open with the bit set while braves remain")
	sp.free()


# WP06-13: 0x4f2a50 (`[0x89db05] |= 0x200`) has one caller, the melee enter
# 0x5184e0, which destroys a GHOST instead of letting him fight. The duel
# enter (0x518480, state 29) does not test the bit.
func _ghost_melee(t) -> void:
	var ppl = People.new()
	var g: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 40, 40)
	g["flags2"] = int(g.get("flags2", 0)) | Person.FLAG2_GHOST
	var r: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	var d: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 42, 40)
	d["flags2"] = int(d.get("flags2", 0)) | Person.FLAG2_GHOST
	ppl.set_state(g, 25)
	ppl.set_state(r, 25)
	ppl.set_state(d, 29)
	t.eq(ppl.take_ghost_melee(), [g], "ghost melee: only a GHOST entering MELEE (25) is taken (0x5184e0)")
	t.eq(ppl.take_ghost_melee(), [], "ghost melee: the queue drains")
	t.eq(GameAISim.BLUE_GHOST_KILLED, 0x200, "ghost melee: the bit HAS_BLUE_KILLED_A_GHOST reads (0x4f2a40)")


# WP06-19: FUN_0043d960, the guard order's walkable test.
func _guard_walkable(t) -> void:
	const GuardOrder = preload("res://sim/GuardOrder.gd")
	var ok4 := [true, true, true, true]
	t.check(GuardOrder.walkable_43d960(0, 0, ok4), "0x43d960: clear flags, solid class, four half-cells -> walkable")
	t.check(not GuardOrder.walkable_43d960(0x4, 0, ok4), "0x43d960: NO_ENTRY (flag 4) refuses")
	t.check(not GuardOrder.walkable_43d960(0x200, 0, ok4), "0x43d960: a building footprint (0x200) refuses")
	t.check(not GuardOrder.walkable_43d960(0x400, 0, ok4), "0x43d960: a planned site (0x400) refuses")
	t.check(GuardOrder.walkable_43d960(0x1002, 0, ok4), "0x43d960: other flags (0x2, 0x1000) do not")
	t.check(not GuardOrder.walkable_43d960(0, 2, ok4), "0x43d960: a coast class (flag 4, not 1) refuses")
	t.check(not GuardOrder.walkable_43d960(0, 0, [true, true, false, true]),
		"0x43d960: any one of the four half-cells clear in mask A refuses")


# WP06-20: GIVE_UP_AND_SULK ON's 0x41ca10, per own person in list order: an
# angel's health = (rand & 0x3f) + 0x20, a hypnotised man's countdown =
# (rand & 0x3f) + 8, a ghost destroyed, a spy unmasked; then the tribe's
# shaman souls destroyed.
func _sulk_unmask(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	var angel: Dictionary = ppl.spawn(Person.M_PERSON_ANGEL, 1, 40, 40)
	var hyp: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	hyp["flags2"] = int(hyp.get("flags2", 0)) | Person.FLAG2_HYPNOTISED
	hyp["hypno_turns"] = 50
	var other: Dictionary = ppl.spawn(Person.M_PERSON_ANGEL, 2, 42, 40)
	other["health"] = 7
	var spy: Dictionary = ppl.spawn(Person.M_PERSON_SPY, 1, 43, 40)
	spy["spy_b2"] = (2 << 6) | 40
	var souls_hit: Array = []
	sim.destroy_shaman_souls = func(tribe: int) -> int:
		souls_hit.append(tribe)
		return 0
	ppl.seed = 12345
	var probe = People.new()
	probe.seed = 12345
	var want_angel := (int(probe.rand()) & 0x3f) + 0x20
	var want_hyp := (int(probe.rand()) & 0x3f) + 8
	sim.give_up_and_sulk(1, [{"raw": GameAISim.T_ON, "kind": "enum", "value": GameAISim.T_ON}])
	t.eq(int(angel["health"]), want_angel, "sulk 0x41ca85: an angel's health = (rand & 0x3f) + 0x20")
	t.eq(int(hyp["hypno_turns"]), want_hyp, "sulk 0x41cac9: a hypnotised man's +0xac = (rand & 0x3f) + 8, the NEXT roll")
	t.eq(int(other["health"]), 7, "sulk: another tribe's angel is not touched")
	t.eq(int(spy["spy_b2"]), 1 << 6, "sulk 0x41cae9: a spy of the tribe is unmasked")
	t.eq(souls_hit, [1], "sulk 0x41cafb: the tribe's shaman souls are destroyed")


# WP06-22: the finder 0x4f7dc0 and the gather 0x4f8490 sweep the pick classes
# (`+0x76 & 0x7000) >> 12`, FUN_004f42c0) 0..6 round the list walk.
func _pick_classes(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 38, 40)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 42, 40)
	a["pick_class"] = 3
	b["pick_class"] = 0
	var got: Array = sim._collect_people(1, Person.M_PERSON_BRAVE, 1, [], Vector2i(40, 40))
	t.check(got.size() == 1 and is_same(got[0], b),
		"gather 0x4f8490: an equal-distance tie goes to the lower pick class, not the list's first")
	var pf: Dictionary = sim.person_find(1, Person.M_PERSON_BRAVE, -1, -1, 0, Vector2i(40, 40), 0)
	t.check(is_same(pf, b), "finder 0x4f7dc0 mode 0: class 0 is swept before class 3")
	t.eq(GameAISim.pick_class_of({}), 6, "pick class: 6 until FUN_004f42c0 has written one")


# WP06-07: the fireball landing (FUN_00514410) credits a kill to the live
# shooter through 0x004f3190 at 0x514579 - the attack party's damage tally.
func _fireball_credit(t) -> void:
	const FireWarriors = preload("res://sim/FireWarriors.gd")
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	var shooter: Dictionary = ppl.spawn(Person.M_PERSON_SUPER_WARRIOR, 1, 36, 40)
	var victim: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 41, 41)
	victim["health"] = 50
	sim.tasks[1] = [{"type": GameAISim.TASK_TYPE_ATTACK, "party": [shooter], "damage": 0},
		null, null, null, null, null, null, null, null, null]
	var fw = FireWarriors.new(ppl, g["sim"].world)
	fw.ai = sim
	var sh := {"id": 9, "x": 41 * 512 + 256, "y": 41 * 512 + 256, "z": 0, "owner": 1,
		"shooter": shooter, "target": null, "bloodlust": false}
	fw._land(sh)
	t.check(int(victim["health"]) <= 0, "fireball credit: the 100 splash kills a 50-health brave")
	t.eq(int(sim.tasks[1][0]["damage"]), int(GameAISim.ATTACK_KILL_VALUE[Person.M_PERSON_BRAVE]),
		"fireball credit 0x514579: the shooter's attack tally gains the brave's worth")


# WP06-07: the ATTACK prologue's escort rule (0x4cb473..0x4cb546).
func _escort(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	var sent: Array = []
	sim.order_party_to = func(_p: int, who: Array, x: int, y: int, _why := "") -> int:
		sent.append([who[0], Vector2i(x, y)])
		return who.size()
	var lis: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 44, 44)
	var pr1: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 1, 30, 30)
	var pr2: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 1, 31, 30)
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 1, 32, 30)
	var t1 := {"party": [lis, pr1, pr2, sh], "state": 6}
	sim._attack_escort(1, t1)
	t.eq(sent, [], "escort: nobody under a sermon, nobody sent")
	lis["state"] = 0x17
	sim._attack_escort(1, t1)
	t.check(sent.size() == 1 and is_same(sent[0][0], pr2) and sent[0][1] == Vector2i(44, 44),
		"escort: the LAST party preacher goes to the listener's cell (%s)" % str(sent.size()))
	sent.clear()
	var t2 := {"party": [lis, sh], "state": 6}
	sim._attack_escort(1, t2)
	t.check(sent.size() == 1 and is_same(sent[0][0], sh), "escort: no preacher -> the shaman")


# WP06-23: each wood load a building loses credits +1 to the FIRST claimed person
# of each computer player who is attacking it (FUN_004092a0 0x40942c..0x40947c,
# FUN_0040ba20's tests).
func _building_damage_credit(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	var bld = g["buildings"]
	bld.wood_load_lost = sim.credit_building_load
	var a: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 36, 40)
	var a2: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 37, 40)
	var free: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 38, 40)
	var tb: Dictionary = bld.get_building(1)
	var bid := int(tb["id"])
	sim.tasks[1] = [{"type": GameAISim.TASK_TYPE_ATTACK, "party": [a, a2], "damage": 0},
		null, null, null, null, null, null, null, null, null]
	var batk := func(bid_: int, a8: int) -> Dictionary:
		return {"id": bid_, "cmd": 0x15, "a8": a8, "paused": false, "enter": false, "timer": 0}
	a["batk"] = batk.call(bid, 0x2e)
	a2["batk"] = batk.call(bid, 0x2e)
	free["batk"] = batk.call(bid, 0x2e)
	tb["attacked"] = true
	bld.wood_load_lost.call(tb)
	t.eq(int(sim.tasks[1][0]["damage"]), 1, "WP06-23: one wood load, one point - to the FIRST claimed attacker only")
	t.eq(sim.building_credits, 1, "...a single credit, the second attacker adds nothing")
	tb["attacked"] = false
	bld.wood_load_lost.call(tb)
	t.eq(int(sim.tasks[1][0]["damage"]), 1, "...nothing when the building's attacked bit is clear (FUN_0040ba20)")
	tb["attacked"] = true
	a["batk"]["a8"] = 0                              # still walking up: not a work phase
	a2["batk"]["paused"] = true                       # a fight has him
	bld.wood_load_lost.call(tb)
	t.eq(int(sim.tasks[1][0]["damage"]), 1, "...nor for an approaching or fighting man")
	a["batk"]["a8"] = 0x25
	a["batk"]["id"] = bid + 99                        # another building
	bld.wood_load_lost.call(tb)
	t.eq(int(sim.tasks[1][0]["damage"]), 1, "...nor for one attacking a different building")
	a["batk"]["id"] = bid
	bld.wood_load_lost.call(tb)
	t.eq(int(sim.tasks[1][0]["damage"]), 2, "...the pull phase (0x25) counts")
	# The real call site: Buildings._damage_turn on a building past its threshold.
	var b2: Dictionary = bld.get_building(2)
	var before := int(sim.building_credits)
	b2["dmg"] = 100000
	b2["attacked"] = true
	a["batk"]["id"] = int(b2["id"])
	bld._damage_turn(b2)
	t.eq(int(sim.building_credits), before + 1, "_damage_turn's load of wood reaches the credit (the hook is wired)")


# WP06-24: the shaman hunt orders command 0x1c on her (0x13 on her building when
# she is indoors) for every member not in a fight (0x4cc447..0x4cc68e).
func _shaman_hunt_orders(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 35, 35)
	var m1: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 36, 40)
	var m2: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 37, 40)
	var m3: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 38, 40)
	m3["fight"] = 1
	var tk := {"type": GameAISim.TASK_TYPE_ATTACK, "party": [m1, m2, m3], "state": 0x11,
		"target_ref": sh, "target_tribe": 0, "target": Vector2i(35, 35), "damage": 0}
	var got: Array = []
	sim.order_attack_person = func(_pl: int, who: Array, foe: Dictionary) -> int:
		for w in who:
			got.append(w)
			w["attack"] = foe
		return who.size()
	var walks: Array = []
	sim.order_party_to = func(_pl, who, _x, _y, _why) -> int:
		walks.append(who)
		return 1
	sim._attack_hunt_shaman(1, tk)
	t.eq(got.size(), 2, "WP06-24: both free members get command 0x1c on the shaman")
	t.check(got.has(m1) and got.has(m2) and not got.has(m3), "...and the man in a fight does not")
	t.eq(walks.size(), 0, "...no walk-to-her-cell stand-in")
	sim._attack_hunt_shaman(1, tk)
	t.eq(got.size(), 2, "...already chasing her: not re-ordered every step")
	# 0x4f25e0 (called at 0x4cc52d): a member being preached to (state 0x17)
	# is not re-ordered.
	m1.erase("attack")
	var keep_state := int(m1.get("state", 0))
	m1["state"] = GameAISim.STATE_LISTENING
	sim._attack_hunt_shaman(1, tk)
	t.eq(got.size(), 2, "0x4f25e0: a member in state 0x17 gets no 0x1c")
	m1["state"] = keep_state
	sim._attack_hunt_shaman(1, tk)
	t.eq(got.size(), 3, "...and out of it, he does")
	t.check(GameAISim.hunt_reorder_ok(0x10) and not GameAISim.hunt_reorder_ok(0x17), "0x4f25e0: +0x2c != 0x17")
	# Indoors: command 0x13 at her building.
	var ind: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 40, 40)
	ind["flags"] = int(ind.get("flags", 0)) | Buildings.FLAG_IN_BUILDING
	m1.erase("attack")
	m2.erase("attack")
	tk["target_ref"] = ind
	var areas: Array = []
	sim.order_attack_building = func(_pl: int, who: Array, bid: int, cell := Vector2i(-1, -1)) -> int:
		areas.append([who[0], bid, cell])
		who[0]["batk"] = {"id": bid, "cmd": 0x13}
		return 1
	sim._attack_hunt_shaman(1, tk)
	t.eq(areas.size(), 2, "WP06-24: shaman indoors -> command 0x13 at her building for each free member")
	t.eq(int(areas[0][1]), 1, "...the building on her cell")
	t.eq(areas[0][2], GameAISim.hunted_cell(ind), "...the record names HER cell (0x4cc4d6), not the anchor")
	t.eq(GameAISim.hunted_cell({"px": 41 * 512 + 300, "py": 7 * 512 + 10, "gx": 1, "gy": 1}), Vector2i(41, 7),
		"0x4cc4d6: her engine point >> 9, not the cell walker's cell")
	sim._attack_hunt_shaman(1, tk)
	t.eq(areas.size(), 2, "...skipped while already on 0x13 at it")


# TRAIN state 7 (0x004c86cf): the wait clock T+0xc gains `0x462750(player)`,
# the number of BUSY task slots, each time the slot is stepped — not 1. Slots
# are stepped round-robin, one a turn, so 300 is turns of game time however
# many slots are busy (docs/engine/decodes/train_wait_clock.md).
func _train_wait_clock(t) -> void:
	for busy in [1, 4, 10]:
		var g := _world()
		var sim = g["sim"]
		g["buildings"].get_building(1)["capacity"] = 5    # room left: only the clock ends it
		var row: Array = []
		for i in range(10):
			row.append({"type": GameAISim.TASK_TYPE_TRAIN, "state": 7, "building": 1,
				"waited": 0, "party": []} if i < busy else null)
		sim.tasks[1] = row
		var task: Dictionary = row[0]
		var steps := 0
		while int(task["state"]) == 7 and steps < 1000:
			sim._tick_train(1, 0, task)
			steps += 1
		# `cmp [esi+0xc], 0x12c ; jle stay` after the add: leaves on the first
		# step whose clock exceeds 300.
		t.eq(steps, 300 / busy + 1,
			"0x4c86d0: TRAIN state 7 with %d busy slots leaves after %d steps (clock += busy)" % [busy, 300 / busy + 1])
	# ...and the building filling (capacity == occupants, 0x4c86f6) ends it at once.
	var g2 := _world()
	var sim2 = g2["sim"]
	var b: Dictionary = g2["buildings"].get_building(1)
	b["capacity"] = 5
	b["occupants"] = g2["buildings"].capacity_of(b)
	var task2 := {"type": GameAISim.TASK_TYPE_TRAIN, "state": 7, "building": 1, "waited": 0, "party": []}
	sim2.tasks[1] = [task2, null, null, null, null, null, null, null, null, null]
	sim2._tick_train(1, 0, task2)
	t.eq(int(task2["state"]), 8, "0x4c86f6: a full training building ends the wait on the first step")


# WP06-07 against D3DPopTB.exe's own execution (tools/oracle_cases.py): the
# escort 0x4cb473, the kill credit 0x4f3190, and four pieces of the boat /
# balloon attack executor 0x4cceb0 — the sizing (state 0), the sail (0xd), the
# fight verdict (0x11) and the reserved driver's return (0x4ce2c0's arm).
func _wp06_07_oracles(t) -> void:
	var doc: Dictionary = t._oracle("ai_escort")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var rows: Array = []
			for r in k[2]:
				rows.append([int(r[0]), int(r[1]), int(r[2])])
			var pick: Array = GameAISim.escort_pick(rows, int(k[1]))
			var esc := int(pick[1])
			var pos := -1
			if esc >= 0:
				var lr: Array = k[2][int(pick[0])]
				pos = ((int(lr[3]) >> 8) & 0xfe) | (((int(lr[4]) >> 8) & 0xfe) << 8)
			var flags: Array = []
			for i in range(rows.size()):
				flags.append(1 if i == esc else 0)
			if esc != int(k[3]) or pos != int(k[4]) or str(flags) != str(k[5].map(func(v): return int(v))):
				bad.append([str(k).substr(0, 90), [k[3], k[4]], [esc, pos]])
		t._oracle_verdict("ai_escort", doc, bad)
	doc = t._oracle("ai_kill_credit")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var slot := GameAISim.kill_credit_slot(int(k[1]) == 1, int(k[2]), int(k[3]))
			var amt: int = int(GameAISim.ATTACK_KILL_VALUE[int(k[4])]) if slot >= 0 else 0
			if amt == 0:
				slot = -1                       # a zero worth changes no word
			if slot != int(k[5]) or amt != int(k[6]):
				bad.append([str(k), [k[5], k[6]], [slot, amt]])
		t._oracle_verdict("ai_kill_credit", doc, bad)
	doc = t._oracle("vattack_size")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var cap: int = int(Vehicles.TYPE_TABLE[int(k[2])]["cap"])
			var sz: Array = AIV.vattack_size(int(k[0]), int(k[1]), cap, int(k[3]))
			var st := 2 if bool(sz[1]) else 0x12
			var w14 := int(k[0]) & 0xffff
			var after: Array = [0x4a36, 0, 0, 0] if st == 2 else []
			if cap != int(k[4]) or st != int(k[5]) or int(sz[0]) != int(k[6]) or w14 != int(k[7]) \
					or (6 if st == 0x12 else -1) != int(k[8]) \
					or str(after) != str(k[9].map(func(v): return int(v))):
				bad.append([str(k), k.slice(4), [cap, st, sz[0], w14]])
		t._oracle_verdict("vattack_size", doc, bad)
	doc = t._oracle("vattack_sail")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var words: Array = k[1].map(func(v): return int(v))
			var orders: Array = []
			var st := 0xf
			if int(k[0]) != 0:
				st = 0xe
				var el: Array = []
				for r in k[2]:
					el.append(int(r[0]) == 4 and int(r[1]) == 1 and int(r[2]) == 1 and int(r[3]) == 1)
				for e in AIV.vattack_sail_core(words, el):
					orders.append([int(e[0]), AIV.ring_centre(int(e[1]))])
			var eng: Array = k[3].map(func(o): return [int(o[0]), int(o[1])])
			if str(orders) != str(eng) or st != int(k[4]) or int(k[5]) != 0xffff \
					or (int(k[6]) != 0 if st == 0xe else int(k[6]) != 77):
				bad.append([str(k).substr(0, 120), [eng, k[4]], [orders, st]])
		t._oracle_verdict("vattack_sail", doc, bad)
	doc = t._oracle("vattack_fight")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var v: Array = AIV.vattack_fight_step(int(k[0]), int(k[1]) != 0 or int(k[2]) != 0,
				int(k[5]), int(k[3]), int(k[4]), int(k[6]), int(k[7]), int(k[8]),
				(int(k[9]) & 4) != 0)
			var seed := int(k[10])
			var tgt := 0x1234
			if bool(v[2]):
				var r1: int = LightningBolt.rng_next(seed)
				var r2: int = LightningBolt.rng_next(r1)
				seed = r2
				var o := Vector2i((int(k[11]) & 0xff) >> 1, ((int(k[11]) >> 8) & 0xff) >> 1)
				var c: Vector2i = AIV.vattack_wander(o, r1, r2)
				tgt = (c.x * 2) | ((c.y * 2) << 8)
			var st := 0x11 if int(v[0]) == 0 else 0x12
			var var_ := int(v[0]) if int(v[0]) != 0 else -1
			var homes := int(k[12]) if int(v[0]) == 0x34 else 0
			# Ours holds the target as a CELL: the engine's half-cell byte can be
			# odd after the wander, and every reader of +0x10 takes `>> 1`.
			var etgt := int(k[15])
			var ecell := ((etgt & 0xff) >> 1) | ((((etgt >> 8) & 0xff) >> 1) << 8)
			var ocell := ((tgt & 0xff) >> 1) | ((((tgt >> 8) & 0xff) >> 1) << 8)
			if st != int(k[13]) or var_ != int(k[14]) or ocell != ecell \
					or int(v[1]) != int(k[16]) or seed != int(k[17]) or homes != int(k[18]):
				bad.append([str(k.slice(0, 13)), k.slice(13), [st, var_, tgt, v[1], seed, homes]])
		t._oracle_verdict("vattack_fight", doc, bad)
	doc = t._oracle("vattack_driver_home")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var r: Array = AIV.vattack_driver_home_core(int(k[1]) != 0, int(k[2]) == 1, int(k[3]),
				int(k[4]) != 0, k[5].map(func(v): return int(v)), int(k[6]))
			var pos := AIV.ring_centre(int(r[1])) if bool(r[0]) else -1
			var unc := 2 if bool(r[0]) else 0
			if pos != int(k[7]) or int(r[2]) != int(k[8]) or unc != int(k[9]):
				bad.append([str(k), k.slice(7), [pos, r[2], unc]])
		t._oracle_verdict("vattack_driver_home", doc, bad)
	# 0x004f5950, the attack's look round the target (and the escort's, the
	# hunt's): GameAISim.enemy_scan_core with the person/building tests the
	# live `_enemy_scan` applies.
	var sdoc: Dictionary = t._oracle("ai_enemy_scan")
	if not sdoc.is_empty():
		var bad: Array = []
		for k in sdoc["cases"]:
			var me := int(k[0])
			var allies := int(k[1])
			var at := Vector2i(int(k[2]), int(k[3]))
			var by_cell := {}
			for r in k[6]:
				var c := Vector2i(World.wrapc(at.x + int(r[0])), World.wrapc(at.y + int(r[1])))
				var owner := int(r[3])
				var foe := owner != 0xff and owner != me and (allies & (1 << owner)) == 0
				var ok := foe
				if int(r[2]) == 1:
					ok = foe and int(r[6]) == 0 and int(r[4]) != Person.M_PERSON_WILD \
						and int(r[4]) != Person.M_PERSON_ANGEL \
						and GameAISim.scan_state_ok(int(r[5])) and int(r[7]) == 0 and int(r[8]) == 0
				if not by_cell.has(c):
					by_cell[c] = []
				by_cell[c].append([int(r[2]), ok, int(r[9])])
			var res: Array = GameAISim.enemy_scan_core(at, int(k[4]), int(k[5]),
				func(c: Vector2i) -> Array: return by_cell.get(c, []))
			if str(res[0]) != str(k[7].map(func(v): return int(v))) \
					or str(res[1]) != str(k[8].map(func(v): return int(v))):
				bad.append([str(k.slice(0, 6)), [k[7], k[8]], res])
		t._oracle_verdict("ai_enemy_scan", sdoc, bad)
	# The flag-8 bit the fixture read from 0x5a6f79 is the one Person's table holds.
	if not doc.is_empty():
		var bad8: Array = []
		for k in doc["cases"]:
			var f: bool = (int(Person.STATE_FLAGS[int(k[0])]) & 8) != 0
			if f != (int(k[1]) != 0):
				bad8.append(int(k[0]))
		t.check(bad8.is_empty(), "vattack_driver_home: Person.STATE_FLAGS flag 8 = 0x5a6f79 (%s)" % str(bad8))
