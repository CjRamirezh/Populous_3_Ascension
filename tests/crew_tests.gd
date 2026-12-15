extends RefCounted
#
# Construction crews (docs/gap-register.md rows WP01-09, WP06-04, WP04-02):
# the crew prune's state test and the held command 6 it leaves behind
# (FUN_004ba1b0, FUN_00432260 -> FUN_00495520), the shoo job FUN_00496220,
# and who a new plan's crew is under each edition's rules.

const Buildings = preload("res://sim/Buildings.gd")
const GameConstants = preload("res://sim/GameConstants.gd")
const Construction = preload("res://sim/Construction.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const CantGetThere = preload("res://sim/CantGetThere.gd")
const Campaign = preload("res://sim/Campaign.gd")
const PopWorld = preload("res://sim/World.gd")


func run(t) -> void:
	_prune_state(t)
	_held_on_cgt(t)
	_shoo_target(t)
	_shoo_cadence(t)
	_rules_crew(t)
	_release_keeps_load(t)


func _rig() -> Dictionary:
	var c := GameConstants.new()
	c.load_file()
	var b = Buildings.new(c)
	var con = Construction.new(c, b.types)
	return {"c": c, "b": b, "con": con}


# FUN_004ba1b0 (0x4ba214..0x4ba22f): the slot stays only while the man is alive,
# in state 10, `+0x89` == the plan and of its owner. Out of state 10 his
# command 6 is held and re-STARTed once he is back (FUN_00495520 re-joins).
func _prune_state(t) -> void:
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	var id: int = con.place(1, 64, 64, 0, 0, b, "obj145")
	var p: Dictionary = con.get_plan(id)
	var m := {"kind": "brave", "owner": 0, "subtype": 2, "state": Person.STATE_IDLE,
		"gx": 60, "gy": 60, "health": 100}
	t.check(con.join(id, m), "a brave joins the crew")
	con._prune_crew(p)
	t.check((p["crew"] as Array).has(m), "control: alive, state 10, +0x89 == plan, same owner -> kept")
	m["state"] = CantGetThere.STATE
	con._prune_crew(p)
	t.check(not (p["crew"] as Array).has(m), "state 0x21 -> his slot is cleared (cmp [+0x2c], 0xa)")
	t.eq(int(m.get("crew_cmd", -1)), id, "...with command 6 still held (crew_cmd = the plan)")
	t.check((p.get("held", []) as Array).has(m), "...on the plan's held list")
	con._resume_held(p)
	t.check(not (p["crew"] as Array).has(m), "still in 0x21: not re-seated")
	m["state"] = Person.STATE_IDLE
	con._resume_held(p)
	t.check((p["crew"] as Array).has(m), "back in state 10: the re-STARTed command 6 seats him again")
	t.check(not m.has("crew_cmd"), "...and the held command is consumed")
	t.eq(int(m.get("job", -1)), Construction.JOB_IDLE, "...from the start of the crew's jobs")
	# A fight (ours: a field beside state 10) is out of state 10 too.
	m["fight"] = 7
	con._prune_crew(p)
	t.check(not (p["crew"] as Array).has(m) and int(m.get("crew_cmd", -1)) == id,
		"a fighter loses his slot and keeps the command")
	m["fight"] = 0
	con._resume_held(p)
	t.check((p["crew"] as Array).has(m), "...and is back when the fight is over")
	# A NEW command writes +0x89 = 0 (FUN_00432df0, 0x4333ed): gone for good.
	m["plan"] = -1
	con._prune_crew(p)
	t.check(not (p["crew"] as Array).has(m), "+0x89 changed -> dropped")
	t.check(not m.has("crew_cmd"), "...with no held command to bring him back")
	# A dead man is not held either.
	var d := {"kind": "brave", "owner": 0, "subtype": 2, "state": Person.STATE_IDLE,
		"gx": 60, "gy": 61, "health": 100}
	con.join(id, d)
	d["state"] = Person.STATE_DEATH
	d["dead"] = true
	con._prune_crew(p)
	t.check(not (p["crew"] as Array).has(d) and not d.has("crew_cmd"), "the dead are dropped, not held")
	# The plan going takes the held commands with it.
	var h := {"kind": "brave", "owner": 0, "subtype": 2, "state": Person.STATE_STAND_ASIDE,
		"gx": 60, "gy": 62, "health": 100}
	con.join(id, h)
	con._prune_crew(p)
	t.eq(int(h.get("crew_cmd", -1)), id, "stand-aside (0x23) is out of state 10: held")
	con.cancel(id)
	t.check(not h.has("crew_cmd"), "cancelling the plan finishes the held command")


# WP01-09: a crew member in can't-get-there 0x21 is kept there by his held
# command (People's case 0x21 exits only a man with no order at all).
func _held_on_cgt(t) -> void:
	var ppl = People.new()
	ppl._world = t._spell_flat_world(400)
	ppl.cgt = CantGetThere.new()
	ppl.cgt.people = ppl
	var m: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	ppl.set_state(m, CantGetThere.STATE)
	m["ordered"] = false
	m["crew_cmd"] = 3
	ppl._state_turn(m)
	t.eq(int(m["state"]), CantGetThere.STATE, "a held command 6 keeps him in 0x21 (it re-plans there)")
	var n: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 42, 40)
	ppl.set_state(n, CantGetThere.STATE)
	n["ordered"] = false
	ppl._state_turn(n)
	t.check(int(n["state"]) != CantGetThere.STATE, "control: with no order at all he leaves 0x21")


# FUN_00496220's person test (0x4963a2..0x4963cf / 0x496631..0x49666e).
func _shoo_target(t) -> void:
	var base := {"owner": 0, "subtype": 2, "state": Person.STATE_IDLE}
	t.check(not Construction.shoo_target(base.duplicate(), 0), "a brave in state 10 on no guard order: left alone")
	var s := base.duplicate()
	s["state"] = Person.STATE_STAND_ASIDE
	t.check(Construction.shoo_target(s, 0), "state 0x23 (not 10): moved")
	t.check(not Construction.shoo_target(s, 1), "...but only by his own tribe's plan (+0x2f)")
	var g := base.duplicate()
	g["cmds"] = [{"type": 0xb}]
	t.check(Construction.shoo_target(g, 0), "state 10 on a guard order (FUN_004df1c0, 0xb): moved")
	g["cmds"] = [{"type": 0x19}]
	t.check(Construction.shoo_target(g, 0), "...or a patrol leg (0x19)")
	g["cmds"] = [{"type": 3}]
	t.check(not Construction.shoo_target(g, 0), "...but not on a plain move")
	var pr := {"owner": 0, "subtype": 4, "state": Person.STATE_IDLE, "speed": 0}
	t.check(Construction.shoo_target(pr, 0), "a standing preacher (subtype 4, +0x5f == 0): moved")
	pr["speed"] = 30
	t.check(not Construction.shoo_target(pr, 0), "...a walking one is not")


# FUN_00496220's rhythm: a bystander is moved once per round (a 12-turn wait,
# 8-turn gates, a 16-turn stand), not every turn as the old stand-in did.
func _shoo_cadence(t) -> void:
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	var w = t._spell_flat_world(400)
	var ppl = People.new()
	ppl._world = w
	con._world = w
	con._people = ppl
	var id: int = con.place(1, 64, 64, 0, 0, b, "obj145")
	var p: Dictionary = con.get_plan(id)
	var cell: Vector2i = p["cells"][0]
	var by: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, cell.x, cell.y)
	ppl.set_state(by, Person.STATE_STAND_ASIDE)
	var m: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, cell.x + 3, cell.y)
	con.join(id, m)
	m["job"] = Construction.JOB_SHOO
	m["rejob"] = true
	var shoos := 0
	var first_at := -1
	var dest := Vector2i(-1, -1)
	var movers: Array = []
	for turn in range(1, 81):
		m["jt"] = int(m.get("jt", 0)) + 1
		con.events.clear()
		con._work_shoo(ppl, p, m)
		# Main walks him: put him where step 0xf sent him (step 5's jostle is
		# left out, so the round's timing is all this measures).
		if int(m.get("job_step", 0)) == Construction.S4_TO and m.get("job_target") != null:
			var c: Vector2i = m["job_target"]
			m["gx"] = c.x
			m["gy"] = c.y
		for e in con.events:
			if String(e.get("kind", "")) == "shoo":
				shoos += 1
				if first_at < 0:
					first_at = turn
				dest = Vector2i(int(e["gx"]), int(e["gy"]))
				movers = e.get("members", [])
	t.check(shoos >= 1, "the shoo fires (%d times in 80 turns)" % shoos)
	t.check(shoos <= 2, "...once per round, not every turn (%d in 80 turns)" % shoos)
	t.check(first_at > 12, "...and not before the 12-turn wait of step 4 (turn %d)" % first_at)
	t.check(not (p["cells"] as Array).has(dest) and dest.x >= 0,
		"the destination carries no plan flag (%s)" % str(dest))
	t.check(movers.has(by) and not movers.has(m),
		"the bystander on his cell is moved, the crew member himself is not")


# WP04-02: who comes to build is a RULE (CLAUDE.md rule 5). Faithful: the
# engine's own sources only (the selection at placement, an upgrade's lodgers,
# FUN_004ba9b0 / FUN_004050c0), so an upgrade of an empty hut gets nobody.
# Ascension: the nearest idle braves step in.
func _rules_crew(t) -> void:
	var camp = Campaign.new()
	t.eq(String(camp.rules), "faithful", "a campaign defaults to Faithful rules")
	camp.new_game("ascension")
	t.eq(String(camp.rules), "ascension", "a campaign started under Ascension records Ascension rules")
	camp.new_game("bogus")
	t.eq(String(camp.rules), "faithful", "...anything else reads Faithful")
	for rules in ["faithful", "ascension"]:
		var r := _rig()
		var b = r["b"]
		var con = r["con"]
		var mm = load("res://Main.gd").new()
		mm.world = PopWorld.new()
		mm.flat_world = true
		mm.buildings = b
		mm.construction = con
		var root := Node3D.new()
		t.root.add_child(root)
		mm.buildings_root = root
		mm._rules_override = rules
		t.eq(mm.rules(), rules, "Main.rules() reads the forced rules")
		for i in range(3):
			mm.units.append({"kind": "brave", "owner": 0, "subtype": 2, "gx": 42 + i,
				"gy": 40, "state": Person.STATE_IDLE,
				"stand": {"sub": 5, "cell": Vector2i(42 + i, 40)}})    # state 19: standing
		# An upgrade of an EMPTY hut (no lodgers): repair plan, no crew passed.
		var pid: int = mm._begin_plan(40, 40, 2, 0, 0, true, [])
		var n: int = (con.get_plan(pid)["crew"] as Array).size()
		if rules == "faithful":
			t.eq(n, 0, "Faithful: an empty hut's upgrade gets nobody (FUN_004050c0 sends its lodgers only)")
		else:
			t.check(n > 0, "Ascension: the nearest idle braves come (%d)" % n)
		# Lodgers are the crew under both rules.
		var lod := {"kind": "brave", "owner": 0, "subtype": 2, "gx": 60, "gy": 60,
			"state": Person.STATE_IDLE}
		var pid2: int = mm._begin_plan(60, 60, 2, 0, 0, true, [lod])
		t.check((con.get_plan(pid2)["crew"] as Array).has(lod),
			"%s: an upgrade's lodgers are its crew" % rules)
		root.queue_free()
		mm.free()


# A crew member let go of a plan keeps the wood in his hands: no crew-release
# or plan path writes `person[+0x78]` - its only writers are the drops
# (FUN_004d58c0 0x4d5917, the state-19 settle 0x4d788f, the shaman's stand
# 0x4d7b9d, a listener 0x4d8cb6) and the mover's take / delivery (0x4a796f /
# 0x4a79b4), `popwrites.py +0x78 --size=2`. The load reaches the ground at his
# settle (Idle). Level 1 (game_clock_audit.md 10.14): the left hut's
# Small -> Medium crew finish with one hauler still holding 100, which the
# original leaves beside the door and the Medium fetches first.
func _release_keeps_load(t) -> void:
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	var id: int = con.place(1, 64, 64, 0, 0, b, "obj145")
	var m := {"kind": "brave", "owner": 0, "subtype": 2, "state": Person.STATE_IDLE,
		"gx": 60, "gy": 60, "health": 100}
	t.check(con.join(id, m), "release: a brave joins the crew")
	m["carrying"] = 100
	con.leave(id, m)
	t.eq(int(m.get("plan", 0)), -1, "release: he is off the plan")
	t.eq(int(m.get("carrying", -1)), 100, "release: his load stays in his hands (+0x78 untouched)")
	var src: String = FileAccess.get_file_as_string("res://sim/Idle.gd")
	t.check(src.find("int(p.get(\"carrying\", 0)) > 0 and drop_wood.is_valid()") >= 0,
		"release: Idle's settle drop puts a carried load down (0x4d784e..0x4d788f)")
