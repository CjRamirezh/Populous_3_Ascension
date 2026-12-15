extends RefCounted
#
# The stubbed script commands the computer player now runs (R.7, R.8, R.9,
# R.10a): one test per command, through GameAISim.command like the VM.

const GameAISim = preload("res://sim/GameAISim.gd")
const SpellCharges = preload("res://sim/SpellCharges.gd")
const Mana = preload("res://sim/Mana.gd")
const Person = preload("res://sim/Person.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")

const T_ON := 1022
const T_OFF := 1023


func _v(n: int) -> Dictionary:
	return {"value": n, "raw": n, "kind": "value"}


func _w(n: int) -> Dictionary:
	return {"value": 0, "raw": n, "kind": "token"}


func run(t) -> void:
	var g: Dictionary = t._dt_world(LevelObjects.BUILD_DRUM_TOWER, 1)
	var sim = g["sim"]
	var ppl = g["people"]
	# GIVE_ONE_SHOT spell tribe -> SpellCharges.add_charge
	var sc := SpellCharges.new()
	sim.charges_mod = sc
	sim.command(1, 1115, "GIVE_ONE_SHOT", [_v(2), _v(1118 + 1)])
	t.eq(sc.charges(1, 2), 1, "GIVE_ONE_SHOT: +1 one-off Blast charge for the named tribe")
	sim.command(1, 1115, "GIVE_ONE_SHOT", [_v(2), _v(1118 + 1)])
	t.eq(sc.charges(1, 2), 2, "...each call adds one")
	# TRIGGER_THING marker
	var fired: Array = []
	sim.trigger_fire = func(c: Vector2i) -> bool:
		fired.append(c)
		return true
	sim.markers = [Vector2i(10, 12)]
	sim.command(1, 1151, "TRIGGER_THING", [_v(0)])
	t.eq(fired, [Vector2i(10, 12)], "TRIGGER_THING fires the trigger on the marker's cell")
	# GIVE_MANA_TO_PLAYER tribe n -> next mana tick
	var m := Mana.new()
	m.set_mana(2, 1000)
	sim.mana_give = func(tr: int, n: int) -> void: m.give(tr, n)
	sim.command(1, 1138, "GIVE_MANA_TO_PLAYER", [_v(1118 + 2), _v(300000)])
	t.eq(m.mana(2), 1000, "GIVE_MANA_TO_PLAYER: nothing yet...")
	m.turn(4, [2])
	t.eq(m.mana(2), 301000, "...it lands on the next mana tick")
	# CONVERT_AT_MARKER is a one-shot aim for the next wilds task
	sim.command(1, 1073, "CONVERT_AT_MARKER", [_v(0)])
	t.eq(sim.convert_marker.get(1, null), Vector2i(10, 12), "CONVERT_AT_MARKER stores the marker cell for tribe 1")
	# SET_BUILDING_DIRECTION
	sim.command(1, 1094, "SET_BUILDING_DIRECTION", [_v(3)])
	t.eq(int(sim.build_side[1]), 3, "SET_BUILDING_DIRECTION stores +0x5b2")
	# KILL_TEAM_IN_AREA: every person, any owner
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 20, 20)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 2, 21, 20)
	var c: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 30, 30)
	sim.command(1, 1216, "KILL_TEAM_IN_AREA", [_v(40), _v(40), _v(1)])
	t.check(bool(a.get("dead", false)) and bool(b.get("dead", false)), "KILL_TEAM_IN_AREA destroys everyone in the block, any owner")
	t.check(not bool(c.get("dead", false)), "...and nobody outside it")
	# FIX_WILD_IN_AREA
	var wd: Dictionary = ppl.spawn(Person.M_PERSON_WILD, Person.OWNER_NONE, 25, 25)
	var wd2: Dictionary = ppl.spawn(Person.M_PERSON_WILD, Person.OWNER_NONE, 35, 25)
	sim.command(1, 1190, "FIX_WILD_IN_AREA", [_v(50), _v(50), _v(1)])
	t.check(bool(wd.get("fixed", false)), "FIX_WILD_IN_AREA sets the wild man's fixed flag (+0x7f |= 2)")
	t.check(not bool(wd2.get("fixed", false)), "...only inside the block")
	# MARVELLOUS_HOUSE_DEATH: a preacher-converted person indoors is destroyed
	var conv: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	conv["preached"] = true
	var plain: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 41, 41)
	var bld = g["buildings"]
	bld.items[1]["capacity"] = 5
	bld.enter(1, 1, conv)
	var plain_in: bool = bld.enter(1, 1, plain)
	sim._marvellous_turn(1)
	t.check(not bool(conv.get("dead", false)), "MARVELLOUS_HOUSE_DEATH not given: nobody dies")
	sim.command(1, 1197, "MARVELLOUS_HOUSE_DEATH", [])
	sim._marvellous_turn(1)
	t.check(bool(conv.get("dead", false)), "MARVELLOUS_HOUSE_DEATH: the preacher-converted person indoors is destroyed")
	t.check(not plain_in or not bool(plain.get("dead", false)), "...an ordinary lodger is not")
	# COUNT_GUARD_FIRES counts guard markers in the block
	sim.guard_marker_cells = func() -> Array: return [Vector2i(50, 50), Vector2i(60, 60)]
	t.eq(sim.command(1, 1130, "COUNT_GUARD_FIRES", [_v(100), _v(100), _v(2)]), 1, "COUNT_GUARD_FIRES counts the markers in the block")
	# MOVE_SHAMAN_TO_MARKER walks player 0's shaman, unless AUTO_MESSAGES is OFF
	var walked: Array = []
	sim.order_party_to = func(p: int, who: Array, x: int, y: int, _why := "") -> int:
		walked.append([p, who.size(), x, y])
		return who.size()
	ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 5, 5)
	var off := [false]
	sim.auto_messages_off = func() -> bool: return off[0]
	sim.command(1, 1132, "MOVE_SHAMAN_TO_MARKER", [_v(0)])
	t.eq(walked, [[0, 1, 10, 12]], "MOVE_SHAMAN_TO_MARKER walks the human's shaman to the marker")
	off[0] = true
	sim.command(1, 1132, "MOVE_SHAMAN_TO_MARKER", [_v(0)])
	t.eq(walked.size(), 1, "...and does nothing while AUTO_MESSAGES is OFF")
	# CALL_TO_ARMS has no alarm to run: counted
	sim.command(1, 1198, "CALL_TO_ARMS", [])
	t.eq(sim.call_to_arms_asked, 1, "CALL_TO_ARMS is recorded (the drum-tower alarm does not exist yet)")
	# the global flags
	sim.command(1, 1140, "SET_AUTO_BUILD", [_w(T_OFF)])
	t.eq(sim.game_flags & 4, 4, "SET_AUTO_BUILD OFF sets bit 4")
	sim.command(1, 1140, "SET_AUTO_BUILD", [_w(T_ON)])
	t.eq(sim.game_flags & 4, 0, "...ON clears it")
	sim.command(1, 1161, "DONT_HOUSE_SPECIALISTS", [_w(T_ON)])
	t.eq(sim.game_flags & 0x10, 0x10, "DONT_HOUSE_SPECIALISTS ON sets 0x10")
	_sulk(t)
	_house2(t)
	_credit(t)


# GIVE_UP_AND_SULK: the flag, the charge, the four consumers.
func _sulk(t) -> void:
	var g: Dictionary = t._dt_world(LevelObjects.BUILD_DRUM_TOWER, 1)
	var sim = g["sim"]
	var ppl = g["people"]
	var bld = g["buildings"]
	ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 5, 5)
	var ghost: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 33, 33)
	ghost["flags2"] = int(ghost.get("flags2", 0)) | Person.FLAG2_GHOST
	var sent: Array = []
	sim.order_attack_person = func(p: int, who: Array, foe: Dictionary) -> int:
		sent.append([p, who.size(), int(foe["gx"]), int(foe["gy"])])
		return who.size()
	bld.sulking = func(o: int) -> bool: return sim.sulking.has(o)
	var room_before: bool = bld.has_headroom(1)
	sim.command(1, 1221, "GIVE_UP_AND_SULK", [_w(T_ON)])
	t.check(sim.sulking.has(1), "GIVE_UP_AND_SULK ON sets the flag")
	t.check(bool(ghost.get("dead", false)), "...a ghost of the tribe is destroyed")
	t.check(not sent.is_empty() and sent[0][0] == 1 and sent[0][2] == 5 and sent[0][3] == 5,
		"...and every follower charges the human's shaman (%s)" % str(sent))
	t.check(room_before and not bld.has_headroom(1), "...breeding stops: the population check fails")
	var resent := sent.size()
	sim.tick_tasks(1, 32 - 1)
	t.eq(sent.size(), resent, "...and given once: command 0x1c follows her (no re-send)")
	sim.command(1, 1221, "GIVE_UP_AND_SULK", [_w(T_OFF)])
	t.check(not sim.sulking.has(1) and bld.has_headroom(1), "OFF clears it, breeding resumes")
	# Convert Wild fizzles for a sulking caster (phase 0xff: the turn steps it
	# to 0, a scan turn, `(+0x2e & 7) == 0`)
	const PersonSpells := preload("res://sim/PersonSpells.gd")
	var ps = PersonSpells.new()
	ps.sulking = func(o: int) -> bool: return o == 1
	var e := {"life": 50, "owner": 1, "phase": 0xff, "cx": 40, "cy": 40, "radius": 6,
		"converted": 0, "done": false, "spell": "convert"}
	ps.active.append(e)
	ppl.spawn(Person.M_PERSON_WILD, Person.OWNER_NONE, 41, 40)
	ps.turn(g["w"], ppl)
	t.eq(int(e["converted"]), 0, "Convert Wild fizzles for a sulking caster")
	t.check(bool(e["done"]), "...and the effect ends")
	# ...but only when a wild man is FOUND (0x512530 skips the sulk test
	# otherwise): with nobody in reach, a sulker's Convert rings on.
	var ps2 = PersonSpells.new()
	ps2.sulking = func(o: int) -> bool: return o == 1
	var e2 := {"life": 50, "owner": 1, "phase": 0xff, "cx": 100, "cy": 100, "radius": 2,
		"converted": 0, "done": false, "spell": "convert"}
	ps2.active.append(e2)
	ps2.turn(g["w"], ppl)
	t.check(not bool(e2["done"]) and int(e2["life"]) == 49,
		"a sulker's Convert with no wild man in reach lives on (life %d)" % int(e2["life"]))
	# The caster's class byte player[+0xc1f] (0x89dde7): a computer's Convert
	# lives 22 turns over radius 3, the human's 18 over radius 2.
	var ps3 = PersonSpells.new()
	ps3.cast("convert", 50, 50, 1, true)
	ps3.cast("convert", 60, 60, 0, false)
	t.eq([int(ps3.active[0]["life"]), int(ps3.active[0]["radius"])], [22, 3],
		"a computer's Convert: 0x16 turns, radius 3 (0x512323, 0x5123a1)")
	t.eq([int(ps3.active[1]["life"]), int(ps3.active[1]["radius"])], [18, 2],
		"the human's: 0x12 turns, radius 2")
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("bool(person_spells.is_computer.call(int(s.owner))),"),
		"Main's impact passes the caster's class byte to PersonSpells.cast")


# HOUSE finder, second pass: nobody outdoors -> a lone indoor person is rehoused.
func _house2(t) -> void:
	var g: Dictionary = t._dt_world(LevelObjects.BUILD_HUT_UPGRADED, 1)
	var sim = g["sim"]
	var ppl = g["people"]
	var bld = g["buildings"]
	for p in ppl.list:
		p["dead"] = true
	ppl.list.clear()
	var lone: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 40, 40)
	bld.items[1]["capacity"] = 3
	bld.enter(1, 1, lone)
	sim.set_state(1, 3, true)
	var made: bool = sim._brain_house(1, 0)
	t.check(made and sim.house_pass2 == 1, "R.8: with nobody outdoors, the finder's SECOND pass picks the lone indoor person")


# COUNT_PREACH_DAMAGE: a conversion adds the convert's worth to the preacher's task.
func _credit(t) -> void:
	var g: Dictionary = t._dt_world(LevelObjects.BUILD_DRUM_TOWER, 1)
	var sim = g["sim"]
	var script := preload("res://tests/ai_rest_spells.gd").FakeScript.new()
	script.a[41] = 1
	sim.scripts[1] = weakref(script)
	var pr: Dictionary = g["people"].list[1]
	sim.allocate_task_at(1, 0, 20, {"party": [pr], "damage": 0, "state": 0x10})
	var victim := {"subtype": Person.M_PERSON_SUPER_WARRIOR}
	sim.credit_conversion(pr, victim)
	t.eq(int(sim.tasks[1][0]["damage"]), 3, "COUNT_PREACH_DAMAGE: a firewarrior convert is worth 3 to the attack's budget")
	script.a[41] = 0
	sim.credit_conversion(pr, victim)
	t.eq(int(sim.tasks[1][0]["damage"]), 3, "...and nothing with the attribute clear")
