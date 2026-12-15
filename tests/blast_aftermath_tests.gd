extends RefCounted
#
# Blast's aftermath, the playtester's level-1 reports of 2026-10-21
# (docs/engine/decodes/knockback_recovery.md): what a thrown person does once
# he is up, the drowning, the bracket with a spell armed, and what a Blast
# does to a building. Its own file; run_tests.gd's test_blast_aftermath hands
# itself in as `t`.

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Tornado = preload("res://sim/Tornado.gd")
const Shockwave = preload("res://sim/Shockwave.gd")
const HoverBracket = preload("res://render/HoverBracket.gd")
const Angel = preload("res://sim/Angel.gd")
const Combat = preload("res://sim/Combat.gd")
const FireWarriors = preload("res://sim/FireWarriors.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const CantGetThere = preload("res://sim/CantGetThere.gd")


func run(t) -> void:
	print("\n[blast aftermath: recovery, drowning, the armed bracket, buildings]")
	_recovery(t)
	_recovery_source(t)
	_drown_enter(t)
	_drown_drift(t)
	_drown_holds_commands(t)
	_bracket(t)
	_building(t)
	_angel_knock(t)


func _flat(h: int):
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = h
	return w


# 1. FUN_0050b740 never touches the command queue; FUN_004e9160 re-enters the
#    default state and IDLE carries on with the queued command.
func _recovery(t) -> void:
	var w = _flat(300)
	var ppl = People.new()
	var tor = Tornado.new()
	tor.world = w
	tor.people = ppl
	var sw = Shockwave.new()
	sw.world = w
	sw.people = ppl
	sw.tornado = tor
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 60, 60)
	# Main's walk order, as _order_unit leaves it: going to (70, 60).
	b["ordered"] = true
	b["ox"] = 70
	b["oy"] = 60
	b["kind"] = "brave"
	sw.spawn(60 * 512 + 256 + 300, 60 * 512 + 256, 0)
	var knocked := false
	var resumed := false
	var settled := false
	var ordered_in_flight := true
	for i in range(80):
		for e in sw.turn():
			if String(e["kind"]) == "knock" and e["person"] == b:
				knocked = true
				Tornado.on_thrown(b)                 # Main's "knock"
		for e in tor.turn():
			if e["person"] != b:
				continue
			if String(e["kind"]) == "settle":
				settled = true
				resumed = Tornado.settle_person(b)   # Main's "settle"
		if knocked and not settled and not bool(b.get("ordered", false)):
			ordered_in_flight = false
		if settled:
			break
	t.check(knocked and settled, "the enemy brave is thrown and gets up")
	t.check(ordered_in_flight, "his walk order survives the flight (the shockwave never clears the queue)")
	t.check(resumed, "...and on landing Main is told to re-plan it from where he came down")
	t.check(bool(b.get("ordered", false)) and int(b["ox"]) == 70 and int(b["oy"]) == 60,
		"the order still names (70, 60)")
	t.eq(int(b["state"]), Person.idle_state(Person.M_PERSON_BRAVE),
		"FUN_004e9160: he is back in his type's default state (IDLE 10)")
	t.eq(String(b.get("fanim", "?")), "", "...in the idle pose, not the roll")
	t.eq(int(b["tx"]), int(b["gx"]), "his glide starts from the cell he landed in")
	# Idle's slot shuffle is not a command: re-entering IDLE drops it.
	var q := {"gx": 3, "gy": 4, "state": 10, "ordered": true, "order_idle": true}
	t.check(not Tornado.settle_person(q) and not bool(q["ordered"]),
		"an idle slot walk is not resumed (the slot is released, he looks again)")
	# A stunned lander keeps his 64-turn run (the 0x2000 exit).
	var s := {"gx": 3, "gy": 4, "state": Person.STATE_STUNNED, "ordered": true}
	t.check(not Tornado.settle_person(s), "a STUNNED lander is not walked")
	t.eq(String(s["fanim"]), "flee", "...he runs the stun's FLEE")
	var n := {"gx": 3, "gy": 4, "state": 10}
	t.check(not Tornado.settle_person(n), "no order, nothing to resume: he goes idle (17 -> 19)")


func _recovery_source(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var at := src.find("\"release\", \"knock\":")
	t.check(at > 0, "Main has the knock handler")
	var blk := src.substr(at, 400)
	t.check(blk.contains("Tornado.on_thrown(kp)") and not blk.contains("kp[\"ordered\"] = false"),
		"Main's knock keeps the order (Tornado.on_thrown, no ordered = false)")
	var st := src.find("var resume: bool = Tornado.settle_person(sp)")
	t.check(st > 0, "Main's settle asks Tornado.settle_person")
	t.check(src.substr(st, 1600).contains("_route_queue.append(sp)"),
		"...and re-plans the resumed walk from the landing cell")
	var fw := src.find("# The fireball's landing threw him")
	t.check(fw > 0 and src.substr(fw, 400).contains("Tornado.on_thrown(kp)"),
		"a firewarrior's knock keeps the order too")


# 2. State 2's enter (FUN_004d2740 case 2).
func _drown_enter(t) -> void:
	var w = _flat(400)
	var ppl = People.new()
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	ppl.turn(w)
	for dy in range(-3, 4):
		for dx in range(-3, 4):
			w.set_alt(40 + dx, 40 + dy, 0)
	ppl.sound_events.clear()
	var evs: Array = ppl.turn(w)
	t.eq(int(b["state"]), Person.STATE_SINK, "in water: state 2")
	var sunk := false
	for e in evs:
		if String(e["kind"]) == "sink" and e["person"] == b:
			sunk = true
	t.check(sunk, "...raising a 'sink' event (Main: the 7/0x41 splash at his feet)")
	var cry := false
	for e in ppl.sound_events:
		if int(e["id"]) == 0x11:
			cry = true
	t.check(cry, "...and sound event 0x11, SND_EVENT_DROWN (FUN_0048a050(P, 0x11))")
	t.eq(String(b.get("fanim", "")), "flee",
		"the drowning anim is [0x5a6f24 + 2*subtype] = the FLEE run (row 25), not the stand")
	t.check((int(b["flags"]) & Person.FLAG_LOCKED) != 0, "+0x0c |= 0x100000, the lock")
	t.check(b.has("px") and b.has("py"), "he has a point to drift from")
	# 0x5a6f24, read from the exe 2026-10-21: 0 1 156 157 158 159 160 26 -1 —
	# exactly animations.json's action row 25 (the FUN_004d3ea0 table 0x5a6d50).
	var d = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/animations.json"))
	var row: Array = d["actions"]["rows"][25]
	t.eq([int(row[0]), int(row[1]), int(row[2]), int(row[3]), int(row[4]), int(row[5]), int(row[6])],
		[1, 156, 157, 158, 159, 160, 26], "row 25 holds 0x5a6f24's ids for wild..shaman")


# FUN_004d5b60's drift: 40 units a turn at FUN_00465580(pos, heading) + 0x400.
func _drown_drift(t) -> void:
	# Open sea: back from his heading.
	var w = _flat(0)
	var ppl = People.new()
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	b["facing"] = 0                  # +y (x += sin, y += cos)
	# FUN_004eec80: the aim point is the owner's camera focus moved 0x4000 along
	# bearing + 0x400. A focus on him with bearing 0x400 puts it straight +y,
	# so the heading is 0 and the drift runs -y (wp02_tests holds the rest).
	ppl.view_of = func(_o: int) -> Array: return [40 * 512 + 256, 40 * 512 + 256, 0, 0x400]
	ppl.turn(w)
	t.eq(int(b["state"]), Person.STATE_SINK, "spawned at sea: sinking")
	var y0 := int(b["py"])
	var x0 := int(b["px"])
	ppl.turn(w)
	t.eq(int(b["py"]), y0 - 40, "open sea: 40 units a turn straight AWAY from the aim point (-y)")
	t.eq(int(b["px"]), x0, "...and none across it")
	t.eq(People.sink_drift_heading(w, x0, y0, 0x200), 0x600,
		"FUN_00465580 hands back the heading in open sea; + 0x400")
	# A shore class: AWAY from the land (landward heading + 0x400).
	var w2 = _flat(0)
	for y in range(PopWorld.SIZE):
		for x in range(0, 40):
			w2.set_alt(x, y, 300)        # land west of x = 40
	var o: int = w2.orientation(40, 60)
	t.check(o >= 0, "cell (40, 60) is a shore class (orientation %d)" % o)
	var lh := PopWorld.landward_heading(o)
	t.eq(People.sink_drift_heading(w2, 40 * 512 + 256, 60 * 512 + 256, 0), (lh + 0x400) & 0x7ff,
		"on the shore: the class's landward heading + 0x400")
	var v := (lh + 0x400) & 0x7ff
	# landward is -x (the land is west); drifting away moves +x.
	t.check(v > 0 and v < 0x400, "...which points EAST, out to sea (heading %d)" % v)
	# Saved: land at his POINT.
	var w3 = _flat(0)
	var ppl3 = People.new()
	var c: Dictionary = ppl3.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	ppl3.turn(w3)
	t.eq(int(c["state"]), Person.STATE_SINK, "sinking")
	for dy in range(-3, 4):
		for dx in range(-3, 4):
			w3.set_alt(40 + dx, 40 + dy, 400)
	ppl3.turn(w3)
	t.eq(int(c["state"]), Person.idle_state(Person.M_PERSON_BRAVE), "land under his point saves him")
	t.check((int(c["flags"]) & Person.FLAG_LOCKED) == 0, "...the lock cleared (0x4d5c2a)")
	t.check(not c.has("px"), "...and a cell walker goes back to the cell glide")
	t.eq(String(c.get("fanim", "?")), "", "...out of the thrash")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("and int(u.get(\"state\", 0)) != Person.STATE_SINK \\"),
		"Main does not reset a drowning man's FLEE")
	t.check(src.contains("\"sink\":") and src.contains("EffectSprites.SPLASH_BASE,\n\t\t\t\t\tEffectSprites.SPLASH_FRAMES, EffectSprites.SPLASH_TURNS,"),
		"Main draws the 7/0x41 splash on the sink event")


# The command executor is state 10's think (FUN_00432590, person-states.md
# §2); a drowning man's think is FUN_004d5b60 and runs no command. Ours ran
# the queue for every holder in every state, so a patroller knocked into the
# sea re-started his patrol leg; the walk could not plan from the water, Main
# put him in state 0x21, the next health check sank him AGAIN (z back to 0, a
# fresh splash), and he never reached -256 — the play-test's endless drowning
# splash (level 2, 2026-10-23: one warrior re-entering state 2 every ~4 turns
# for ~450 turns).
func _drown_holds_commands(t) -> void:
	var w = _flat(0)
	for y in range(PopWorld.SIZE):
		for x in range(0, 40):
			w.set_alt(x, y, 300)            # land west of x = 40
	var ppl = People.new()
	var pc = PersonCommands.new()
	pc.people = ppl
	pc.world = w
	var walks := [0]
	# Main's _cmd_walk -> _order_unit: from the water the planner fails and
	# the walk enters state 0x21 through People.set_state (CantGetThere.enter).
	pc.walk = func(p, _cell) -> void:
		walks[0] += 1
		ppl.set_state(p, CantGetThere.STATE)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 3, 44, 60)
	b["facing"] = 0x200
	# Two guard orders in a row: rewritten to a sticky two-leg patrol.
	pc.push(b, PersonCommands.new_command(PersonCommands.CMD_GUARD, {"cell": Vector2i(30, 60)}))
	pc.push(b, PersonCommands.new_command(PersonCommands.CMD_GUARD, {"cell": Vector2i(30, 64)}))
	t.eq(int((b["cmds"] as Array)[0]["type"]), PersonCommands.CMD_PATROL, "a two-leg patrol")
	var sinks := 0
	var died_at := -1
	for k in range(60):
		var evs: Array = ppl.turn(w)
		for e in evs:
			if String(e["kind"]) == "sink" and e["person"] == b:
				sinks += 1
		if bool(b.get("dead", false)) or int(b["state"]) == Person.STATE_DEATH:
			died_at = k
			break
		if PersonCommands.has_command(b):
			pc.turn([b])
	t.eq(sinks, 1, "a patroller in the sea enters state 2 ONCE (one splash, one cry)")
	t.eq(walks[0], 0, "...and his command queue does not run while he drowns")
	t.check(died_at >= 0 and died_at <= 17,
		"...so he goes under: -16 a turn to -256, in state 3 within 17 turns (got %d)" % died_at)
	t.check(PersonCommands.has_command(b), "...still holding the patrol (kept, not cleared)")
	# Any OTHER caller's failed walk: 0x21's two writers are in the state-10
	# think, so CantGetThere.enter leaves a sinking man sinking.
	var ppl3 = People.new()
	var d: Dictionary = ppl3.spawn(Person.M_PERSON_BRAVE, 3, 44, 60)
	ppl3.turn(w)
	t.eq(int(d["state"]), Person.STATE_SINK, "sinking")
	var cgt = CantGetThere.new()
	cgt.people = ppl3
	cgt.enter(d, 0, Vector2i(30, 60))
	t.eq(int(d["state"]), Person.STATE_SINK, "...and a failed walk does not put him in state 0x21")
	# Saved before the floor: back in his default state the executor runs
	# again and the held order starts.
	var w2 = _flat(0)
	var ppl2 = People.new()
	var pc2 = PersonCommands.new()
	pc2.people = ppl2
	pc2.world = w2
	var walks2 := [0]
	pc2.walk = func(_p, _cell) -> void:
		walks2[0] += 1
	var c: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 3, 40, 40)
	pc2.push(c, PersonCommands.new_command(PersonCommands.CMD_MOVE, {"x": 50 * 512, "y": 40 * 512}))
	ppl2.turn(w2)
	pc2.turn([c])
	t.eq(int(c["state"]), Person.STATE_SINK, "sinking with a move order held")
	t.eq(walks2[0], 0, "...which does not start while he sinks")
	for dy in range(-3, 4):
		for dx in range(-3, 4):
			w2.set_alt(40 + dx, 40 + dy, 400)
	ppl2.turn(w2)
	pc2.turn([c])
	t.eq(int(c["state"]), Person.idle_state(Person.M_PERSON_BRAVE), "saved by land")
	t.eq(walks2[0], 1, "...and the held order starts once he is back in his default state")


# 3. FUN_00467130's bracket rule.
func _bracket(t) -> void:
	t.check(HoverBracket.allows(0, 0, true, false, false, false), "your own person: always")
	t.check(not HoverBracket.allows(0, 0, true, true, false, true), "...not in a guard tower (FUN_004de610)")
	t.check(not HoverBracket.allows(0, 0, true, false, true, true), "...not aboard (+0x9f)")
	t.check(not HoverBracket.allows(1, 0, true, false, false, false), "an enemy with no tool: no bracket")
	t.check(HoverBracket.allows(1, 0, true, false, false, true),
		"an enemy in pointer mode 12/13 ([0x74a33c]): bracketed — Blast armed shows it")
	t.check(not HoverBracket.allows(-1, 0, true, false, false, true), "a wild man (owner 0xff): never")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("elif _is_spell_mode(click_mode):\n\t\t\t_bracket_unit = _person_in_frame_box("),
		"with a spell armed Main still runs the frame-box pick for the bracket")
	t.check(src.contains("var enemy_mode := _is_spell_mode(click_mode) \\"),
		"...and passes the armed spell as mode 13")


# 4. FUN_00409200 / FUN_004092a0: a Blast feeds the accumulator, 40 a visit.
func _building(t) -> void:
	t.eq(int(Shockwave.BLAST_DAMAGE_BLDG), 40, "BLAST_DAMAGE_BLDG = 40 (binding row, no constant.dat line)")
	var d = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/building_types.json"))
	for k in ["1", "2", "3", "4", "5", "6", "7", "8"]:
		var raw := PackedByteArray()
		var hx := String(d["buildings"][k]["raw"])
		for i in range(0, hx.length(), 2):
			raw.append(hx.substr(i, 2).hex_to_int())
		var thr := raw[0x2e] | (raw[0x2f] << 8)
		t.eq(thr, 2000, "type %s: the threshold typerec[+0x2e] is 2000" % k)
		t.eq(raw[0x4a] & 8, 0, "type %s: no typerec[+0x4a] & 8 (the wipe-on-first-crossing bit)" % k)
	# Through the shockwave: an ENEMY small hut, centred, near and far. Buildings
	# are hit on the FIRST turn only (`+0x7c == 0`), whose ring radius is 2, so
	# there is no falloff — just how many footprint visits fit in rings 0..2.
	var Buildings = load("res://sim/Buildings.gd")
	var GameConstants = load("res://sim/GameConstants.gd")
	var c = GameConstants.new()
	if not c.load_file():
		t.skipped += 1
		return
	var w = _flat(300)
	var got := []
	for off in [0, 1, 2, 3, 4]:
		var b = Buildings.new(c)
		b.register(1, "obj145", 40, 40, 0, 1, 1)
		b.enter(1, 0)
		var sw = Shockwave.new()
		sw.world = w
		sw.buildings = b
		sw.spawn((40 + off) * 512 + 256, 40 * 512 + 256, 0)
		for _i in range(4):
			sw.turn()
		got.append(int(b.get_building(1).get("dmg", 0)))
	print("  blast on an enemy small hut, 0..4 cells east of its anchor: ", got)
	# Dead centre: the anchor thing twice (ring 0 is handed back twice) plus
	# every visit of ring 0..2 that lands on the small hut's footprint — 20
	# visits, 800. (spells.md's "13 x 40" was a 3x3 example; the small hut's
	# SHAPES.DAT footprint is bigger.)
	t.eq(int(got[0]), 800, "dead centre on an enemy small hut: 20 visits x 40 = 800")
	t.check(int(got[1]) <= int(got[0]) and int(got[2]) < int(got[1]) and int(got[3]) < int(got[2]) \
		and int(got[4]) < int(got[3]), "a near miss feeds it less — fewer footprint cells inside ring 2 (no other falloff)")
	t.check(int(got[0]) * 2 < 2000 and int(got[0]) * 3 >= 2000,
		"two dead-centre Blasts (1600) cannot cross the 2000 threshold; the third can")
	# So a fresh hut takes no wood from one or two Blasts; its first load goes at
	# the third dead-centre Blast, and its 300 wood at about the eighth. A hut
	# that falls to a second Blast had damage stored already (braves punching
	# it, a firewarrior's volley: the same accumulator) or had lost wood.
	var b2 = Buildings.new(c)
	b2.register(1, "obj145", 40, 40, 0, 1, 1)
	b2.enter(1, 0)
	var hp0 := int(b2.get_building(1).get("hp", b2.max_hp(b2.get_building(1))))
	for _n in range(2):
		var sw2 = Shockwave.new()
		sw2.world = w
		sw2.buildings = b2
		sw2.spawn(40 * 512 + 256, 40 * 512 + 256, 0)
		for _i in range(4):
			sw2.turn()
		for _i in range(20):
			b2.turn(w)
	t.eq(int(b2.get_building(1).get("hp", hp0)), hp0, "two dead-centre Blasts on a FRESH hut: no wood lost")


# 7. A fireball reaching an ANGEL (knockback_recovery.md section 7). FUN_00514410's
#    second pass has no subtype test, so the angel IS knocked (+0xc |= 0x2000 |
#    0x80000, the impulse added to its velocity) - but it flies on its OWN
#    physics (FUN_004ddb30: one ballistic step FUN_004e9530, then a braking
#    coast), never the thrown-person flight. Soak 2026-10-22: handing it to
#    Tornado.launch landed and settled it like a walker, Main's settle erased
#    its px / py / pz, and Angel.gd raised 3,602 script errors.
func _angel_knock(t) -> void:
	var w = _flat(200)
	var ppl = People.new()
	var tor = Tornado.new()
	tor.world = w
	tor.people = ppl
	var cb = Combat.new(ppl, w, null)
	var fw = FireWarriors.new(ppl, w, cb, null)
	fw.tornado = tor
	var an = Angel.new()
	an.world = w
	an.people = ppl
	fw.angel_hit = an.retaliate
	fw.angel_knock = an.knock
	an.cast(1, 40 * 512 + 256, 40 * 512 + 256)
	for i in range(12):
		an.turn()
	t.eq(an.angels.size(), 1, "angel knock: an enemy angel is up")
	if an.angels.is_empty():
		return
	var a: Dictionary = an.angels[0]
	var ap: Dictionary = a["p"]
	a["phase"] = 2
	a["sub"] = 0
	a["enter"] = false
	a["victim"] = null
	a["vx"] = 0
	a["vy"] = 0
	var c := Vector2i(int(ap["gx"]), int(ap["gy"]))
	var shooter: Dictionary = ppl.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, c.x, c.y - 4)   # north of it
	shooter["px"] = int(ap["px"])
	shooter["py"] = (int(ap["py"]) - 4 * 512) & 0xffff
	var z0 := int(ap["pz"])
	t.check(z0 > 200, "angel knock: it is flying (z %d over ground 200)" % z0)
	fw.events.clear()
	fw._land({"id": 7, "x": int(ap["px"]), "y": int(ap["py"]), "z": z0, "owner": 0,
		"shooter": shooter, "target": ap, "bldg": -1, "lands": true, "bloodlust": false})
	var saw := false
	for e in fw.events:
		if String(e.get("kind", "")) == "knock" and is_same(e["person"], ap):
			saw = true
			t.check(bool(e.get("angel", false)), "angel knock: Main is told it is an angel (no flight pose)")
	t.check(saw, "the fireball's landing KNOCKS the angel (no subtype test at 0x5147cd..0x514963)")
	t.check(bool(a["impulse"]) and bool(a["knocked"]),
		"...through its own record: +0xc |= 0x2000 (impulse) | 0x80000 (coast)")
	t.check(int(a["vy"]) > 0 and absi(int(a["vx"])) < 8,
		"...pushed AWAY from the shooter (he is north: vy %d, vx %d)" % [int(a["vy"]), int(a["vx"])])
	t.eq(int(a["vz"]), FireWarriors.KNOCK_UP, "...vz += 0x6e")
	t.check(not tor.victims.has(ap) and not bool(ap.get("thrown", false)),
		"...and NOT handed to the thrown-person flight (no landing, no settle)")
	t.eq(int(ap["pz"]), z0, "its altitude is kept (the knock never re-seats pz on the ground)")
	t.check(ap.has("px") and ap.has("py"), "...nor erases px / py")
	t.eq(int(ap["state"]), Angel.STATE_ANGEL, "...and it stays in state 28")
	# Retaliation put it on the attack (phase 6), which the knock does not interrupt.
	t.eq(int(a["phase"]), 6, "struck, it goes for the shooter (FUN_004de570)")
	var y0 := int(ap["py"])
	an.turn()
	t.check(not bool(a["impulse"]), "one turn: the ballistic step clears 0x2000")
	t.eq(int(a["phase"]), 6, "...and phase 6 is not interrupted (0x4dbb49's list)")
	t.check(Phys.s16(int(ap["py"]) - y0) > 0,
		"...it moved away from the shooter (dy %d)" % Phys.s16(int(ap["py"]) - y0))
	var cleared := -1
	var lost := false
	for i in range(60):
		an.turn()
		tor.turn()
		if not (ap.has("px") and ap.has("py") and ap.has("pz")):
			lost = true
		if cleared < 0 and not bool(a["knocked"]):
			cleared = i
	t.check(not lost, "60 turns on, the angel still has px / py / pz (the soak's errors)")
	t.check(cleared >= 0 and cleared < 20,
		"the coast brakes 8 a turn and clears 0x80000 (turn %d)" % cleared)
	# The interrupt: a knock outside {1, 6, 7, 8, 11, 12, 14, 16} sends it wandering.
	a["phase"] = 4
	a["enter"] = false
	an.knock(ap, 40, 0, 0)
	an.turn()
	t.eq(int(a["phase"]), 2, "knocked while choosing (phase 4): back to wandering (0x4dbb7c)")
	# FUN_004e9530, the movement class 19 clamps (+-80 / +-16) and gravity 32.
	var r := {"vx": 300, "vy": -300, "vz": 0x6e}
	var p := Angel.ballistic_step(r, 1000, 2000, 900)
	t.eq([p.x, p.y, p.z], [1080, 1920, 916], "the ballistic step clamps to +-80 / +-16 and adds")
	t.eq(int(r["vz"]), 16 - 32, "...then gravity 32")
	# The shared guard: neither the angel nor a victim in its claw enters the flight.
	tor.launch(ap, 0)
	t.check(not tor.victims.has(ap), "Tornado.launch refuses an angel")
	var v: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	v["grabbed_by"] = a
	v["state"] = Angel.STATE_CARRIED
	tor.launch(v, 1)
	t.check(not tor.victims.has(v) and int(v["state"]) == Angel.STATE_CARRIED,
		"...and a victim in an angel's claw (the claw owns his position)")
	t.check(not Angel.moves_itself({"subtype": Person.M_PERSON_BRAVE}), "an ordinary brave is not exempt")
	# A Blast never knocks an angel at all (0x50b86c) - it is only hurt.
	var sw = Shockwave.new()
	sw.world = w
	sw.people = ppl
	sw.tornado = tor
	a["knocked"] = false
	var h0 := int(ap["health"])
	sw.spawn(int(ap["px"]), int(ap["py"]), 0)
	for i in range(3):
		sw.turn()
	t.check(not bool(a["knocked"]) and not tor.victims.has(ap), "a Blast does not knock the angel")
	t.check(int(ap["health"]) < h0, "...but it does hurt it (50 a visit)")
