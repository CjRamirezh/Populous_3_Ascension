extends RefCounted
#
# The "D1 sweep 2026-10-21" rows of docs/decode-debt.md (D2). Bodies here;
# run_tests.gd's test_d1_sweep hands itself in as `t`. Each section names its
# home doc.

const GameAISim = preload("res://sim/GameAISim.gd")
const Person = preload("res://sim/Person.gd")
const Spy = preload("res://sim/Spy.gd")
const GameConstants = preload("res://sim/GameConstants.gd")


func run(t) -> void:
	print("\n[D1 sweep]")
	_defend_base_pacing(t)
	_boat_strip(t)
	_boat_neighbour(t, true)
	_boat_neighbour(t, false)
	_arrival_clamp(t)
	_falls(t)
	_wild_gate(t)
	_board_dedupe(t)
	_esc_and_preached(t)
	_lsme_press(t)


# --- 1. DEFEND_BASE pacing (spy.md 3 "The visit rate") -------------------------
func _pace_world(t) -> Dictionary:
	var g: Dictionary = t._attack_world(0)
	var sim = g["sim"]
	var w = g["w"]
	for y in range(20, 70):
		for x in range(20, 70):
			w.set_alt(x, y, 400)
	sim.world = w
	sim.computer_players[1] = true
	sim.defence_radius[1] = 7
	sim.buildings.unregister(1)
	sim.stamp_disc(Vector2i(44, 44), 1, 7, false)
	sim.set_state(1, GameAISim.TASK_TYPE_DEFEND_BASE, true)
	sim.set_state(1, GameAISim.TASK_TYPE_DEFEND, true)
	g["script"].set_attrib(GameAISim.ATTR_MAX_DEFENSIVE_ACTIONS, 2)
	g["script"].set_attrib(GameAISim.ATTR_SPY_DISCOVER_CHANCE, 100)
	sim.order_party_to = func(_p: int, party: Array, _x: int, _y: int, _why := "") -> int:
		return party.size()
	return g


func _defend_base_pacing(t) -> void:
	# Run turns 0..to-1 (the engine's GameTurn) for player 1; return the first
	# turn on which a DEFEND_BASE job was alive.
	for with_intruder in [true, false]:
		var g: Dictionary = _pace_world(t)
		var sim = g["sim"]
		var ppl = g["people"]
		# Tribe 0 may hold a plain intruder; tribe 2 holds a spy passing for 1.
		if with_intruder:
			ppl.spawn(Person.M_PERSON_BRAVE, 0, 42, 42)
		var spy: Dictionary = ppl.spawn(Person.M_PERSON_SPY, 2, 45, 45)
		Spy.disguise(spy, 1, 0)
		t.check(Spy.appears(spy, 1), "setup: the spy of tribe 2 passes for tribe 1")
		var first := -1
		var started := 0
		for turn in range(0, 62):
			sim.tick_tasks(1, turn)
			if sim.tasks_of_type(1, GameAISim.TASK_TYPE_DEFEND_BASE) > 0:
				started += 1
		t.eq(started, 0, "no DEFEND_BASE job exists before the brain turn t=63 (intruder %s)" % with_intruder)
		sim.tick_tasks(1, 62)                      # 1 + 62 + 1 = 64 -> the brain
		t.eq(sim.tasks_of_type(1, GameAISim.TASK_TYPE_DEFEND_BASE), 1,
			"the job starts on the brain turn (player + turn + 1 = 64)")
		t.eq(sim.spy_sightings, 0, "...and has not scanned yet (starting is not stepping)")
		# Step it. The round-robin visits slot 0 once per 10 gated turns.
		var steps := 0
		for turn in range(63, 63 + 40):
			var before: int = sim.spy_sightings
			var tcur: int = sim.tasks_of_type(1, GameAISim.TASK_TYPE_DEFEND_BASE)
			sim.tick_tasks(1, turn)
			if with_intruder and tcur > 0 and sim.spy_sightings != before:
				steps += 1
		if with_intruder:
			t.eq(sim.spy_sightings, 0, "tribe 0 holds an intruder: the job stops there, no roll on tribe 2's spy")
			t.check(sim.base_under_attack(1), "...and the job reported the intruder (the base is under attack)")
		else:
			t.eq(sim.spy_sightings, 1, "no earlier intruder: exactly ONE roll for the spy per job")
			t.check(not Spy.appears(spy, 1), "...which at chance 100 unmasked him")


# --- 2. BOAT_HUT_REPAIR (building-destruction-visuals.md "OWNER FOUND") ---------
const Repair = preload("res://sim/BoatHutRepair.gd")
const Buildings = preload("res://sim/Buildings.gd")
const World = preload("res://sim/World.gd")


func _boat_strip(t) -> void:
	# (a) FUN_0040b860 held to the exe, case for case.
	var doc: Dictionary = t._oracle("d1_boat_strip")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var alt := {}
			for a in k[3]:
				alt[Vector2i(int(a[0]), int(a[1]))] = int(a[2])
			var got: bool = Repair.strip_ok_core(k[2], int(k[1]),
				func(x: int, y: int) -> int: return int(alt.get(Vector2i(x, y), 0)))
			if int(got) != int(k[4]):
				bad.append([str(k[2]), k[4], int(got)])
		t._oracle_verdict("d1_boat_strip", doc, bad)
	# (b) staged: a boat house on a flat sea with land heaped in its strip.
	var w = World.new()
	var bld = Buildings.new()
	t.check(bld.has_data(), "setup: footprints loaded")
	bld.register(1, "obj121", 60, 60, 0, 13, 1)          # facing 0: strip runs +y
	bld.set_capacity(1, 1)
	var b: Dictionary = bld.items[1]
	t.eq((b["sea_ok"] as Dictionary).size(), 4, "the boat house has four water-side cells")
	t.check(Repair.hut_strip_ok(b, w, 0), "all sea: the strip test passes")
	bld.turn(w)
	t.eq(bld.repairs_spawned, 0, "...so no repair effect is spawned")
	w.set_alt(60, 64, 40)
	w.set_alt(61, 66, 96)
	w.set_alt(70, 64, 200)                                # far off the strip: untouched
	t.check(not Repair.hut_strip_ok(b, w, 0), "land in the strip: the test fails")
	bld.check_boat_strip(w, b)
	t.eq(bld.repairs_spawned, 1, "...and the hut spawns BOAT_HUT_REPAIR")
	bld.check_boat_strip(w, b)
	t.eq(bld.repairs_spawned, 1, "...once")
	var turns := 0
	while bld.repairs.has(1) and turns < 80:
		bld.turn(w)
		turns += 1
	t.check(not bld.repairs.has(1), "the effect deletes itself once the strip is sea")
	t.check(turns >= 12 and turns <= 25, "...after the 96-high heap is dredged at 8 a turn (%d)" % turns)
	t.eq(w.get_alt(60, 64), 0, "the strip is back at sea level")
	t.eq(w.get_alt(61, 66), 0, "...all of it")
	t.eq(w.get_alt(70, 64), 200, "land beyond the strip is untouched")
	t.check(Repair.hut_strip_ok(b, w, 0), "the strip test passes again")


# A neighbour whose door the dredge sinks is primed to burn down; one whose door
# stays on land is not.
func _boat_neighbour(t, door_in_strip: bool) -> void:
	const GameConstants = preload("res://sim/GameConstants.gd")
	var c = GameConstants.new()
	if not c.load_file():
		t.skipped += 1
		return
	var w = World.new()
	var bld = Buildings.new(c)
	bld.register(1, "obj121", 60, 60, 0, 13, 1)
	bld.set_capacity(1, 1)
	# A tower (angle 512, door one cell -x of the anchor) in or beside the strip: footprint
	# at (ax..ax+1, 62..63); ax=62 stands IN the strip (its door is dredged to sea).
	var ax := 62 if door_in_strip else 64
	bld.register(2, "obj117", ax, 62, 512, 2, 1)
	for y in range(62, 70):
		for x in range(58, 67):
			w.set_alt(x, y, 40)
	w.set_alt(61, 65, 64)                                 # the heap that starts it
	var tw: Dictionary = bld.items[2]
	var door: Vector2i = bld.door_cell(tw)
	t.eq(door, Vector2i(ax - 1, 62), "setup: the tower door cell")
	t.check(bool(w.terrain_class_flags(door.x, door.y) & World.CLASS_SOLID), "setup: the door stands on solid land")
	t.check(not Repair.hut_strip_ok(bld.items[1], w, 0), "setup: the strip is not sea")
	var turns := 0
	var burn_at := -1
	while turns < 120:
		bld.turn(w)
		turns += 1
		if burn_at < 0 and bool(tw.get("collapsing", false)):
			burn_at = turns
		if not bld.repairs.has(1) and turns > 2:
			break
	t.check(not bld.repairs.has(1), "the effect finished (%d turns)" % turns)
	if door_in_strip:
		t.check(burn_at > 0, "the dredge sank the tower's door: it is primed (+0x9c & 0x40)")
		t.eq(w.get_alt(63, 62), 0, "...the door cell is sea")
		var gone := false
		for _i in range(600):
			for e in bld.turn(w):
				if String(e["kind"]) == "destroyed" and int(e["id"]) == 2:
					gone = true
		t.check(gone, "...and it burns down on the collapse pool")
		t.check(bld.items.has(1) and not bool(bld.items[1].get("collapsing", false)), "the boat hut itself is not primed")
	else:
		t.check(not bool(tw.get("collapsing", false)), "a neighbour whose door stays on land is not primed")


# --- 3. the celebration arrival clamp (victory-and-endgame.md B.5 "WHO HOLDS IT") --
const Celebration = preload("res://sim/Celebration.gd")
const People = preload("res://sim/People.gd")
const PopWorld = preload("res://sim/World.gd")


func _arrival_clamp(t) -> void:
	t.check(not Celebration.arrive_clamp({}, 10, 0, 80), "no flag: the clamp never acts")
	var fl := {"arrive": true}
	t.check(Celebration.arrive_clamp(fl, 79, 0, 80), "flag, d=79 < speed 80: lands on the point")
	t.check(not Celebration.arrive_clamp(fl, 80, 0, 80), "...speed^2 > d^2 is strict: d=80 steps")
	t.check(not Celebration.arrive_clamp(fl, 0x438, 0, 0x500), "...both axes must be < 0x438")
	t.check(Celebration.arrive_clamp(fl, 0x437, 0x437, 0x7ff), "...0x437 on both passes")
	t.check(not Celebration.arrive_clamp(fl, 0x437, 0x438, 0x7ff), "...0x438 on one fails")
	var ppl = People.new()
	var cel = Celebration.new(ppl)
	var flat := PopWorld.new()
	for gy in range(10, 31):
		for gx in range(10, 31):
			flat.set_alt(gx, gy, 100)
	ppl._world = flat                        # the mover needs ground (mover.md §1)
	var out := []
	for flagged in [false, true]:
		var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 20, 20)
		cel.enter(p)
		p["facing"] = 0x200
		t.check(not bool(p["arrive"]), "entering 0x29: the flag is absent")
		p["arrive"] = flagged
		p["c_speed"] = 80
		var x0 := int(p["px"])
		cel._send(p, x0 + 100, int(p["py"]))
		cel._mover(p)
		cel._mover(p)
		out.append(int(p["px"]) - x0)
	t.eq(out[0], 170, "unflagged: he steps the whole (slope-scaled, 80 + 80>>4) speed past the point")
	t.eq(out[1], 100, "flagged: the second step lands exactly on the point (isqrt(15^2) = 15)")
	# mover.md §1: the clamped speed is HANDED TO the impulse, which scales it by
	# 1 + 1/16 on flat ground - a clamped arrival lands 1/16 PAST the point.
	var pl: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 20, 20)
	cel.enter(pl)
	pl["facing"] = 0x200
	pl["arrive"] = true
	pl["c_speed"] = 160
	var xl := int(pl["px"])
	cel._send(pl, xl + 100, int(pl["py"]))
	cel._mover(pl)
	t.eq(int(pl["px"]) - xl, 106, "a clamped arrival at speed 160 lands 6 past the point (isqrt 100 + 100>>4)")
	# The ring leader flags every dancer it places; nothing clears it.
	var pp2 = People.new()
	var cel2 = Celebration.new(pp2)
	cel2.active = true
	var crowd: Array = []
	for i in range(5):
		var q: Dictionary = pp2.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
		cel2.enter(q)
		q["px"] = 40 * 512 + 40 + i * 90
		q["py"] = 40 * 512 + 60 + i * 70
		q["c_enter"] = false
		q["state_sub"] = 4
		crowd.append(q)
	t.check(crowd.all(func(q): return not bool(q["arrive"])), "before any placement nobody carries the flag")
	crowd[0]["state_sub"] = 3
	crowd[0]["c_enter"] = true
	for k in range(6):
		for q in crowd:
			q["phase"] = k + 1
		cel2.turn()
	t.check(crowd.all(func(q): return bool(q["arrive"])), "the ring leader placed all five: every dancer flagged, leader included")
	var q6: Dictionary = pp2.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	cel2.enter(q6)
	q6["px"] = 40 * 512 + 300
	q6["py"] = 40 * 512 + 300
	q6["c_enter"] = false
	q6["state_sub"] = 4
	crowd.append(q6)
	for q in crowd:
		q["phase"] = 7
	cel2.turn()
	t.eq(int(crowd[0]["state_sub"]), 5, "six: the ring turns into a conga")
	for _i in range(60):
		for q in crowd:
			q["phase"] = int(q.get("phase", 0)) + 1
		cel2.turn()
	t.check(crowd.all(func(q): return bool(q["arrive"])), "...through the conga's runs and jumps the flag is never cleared")


# --- 4. falls (unit-state-visuals.md B.3, 2026-10-21) --------------------------
const Phys = preload("res://sim/EnginePhysics.gd")


# Throw one man from `h` units above flat land with vertical speed `vz0`; run the
# physics until he lands. Returns {n: air turns, vz: the speed he lands with, ev}.
func _drop(w, h: int, vz0: int) -> Dictionary:
	var p := {"px": 64 * 512 + 100, "py": 64 * 512 + 100, "vx": 0, "vy": 0,
		"vz": vz0, "facing": 0, "airborne": false}
	p["pz"] = Phys.ground_at(w, int(p["px"]), int(p["py"])) + h
	var n := 0
	var ev := {}
	for _i in range(60):
		ev = Phys.thrown_turn(w, p, 64)
		if bool(ev["landed"]):
			break
		n += 1
	return {"n": n, "vz": int(p["vz"]), "ev": ev}


func _falls(t) -> void:
	var w = World.new()
	for y in range(50, 80):
		for x in range(50, 80):
			w.set_alt(x, y, 400)
	# From rest vz = -32n after n air turns (no drag on vz): the heights are
	# chosen so he is still above the ground after n-1 turns and not after n.
	# Fall distance after n turns = 32 * n(n+1)/2.
	for n in range(1, 9):
		var lo := 32 * (n - 1) * n / 2 + 1       # still airborne after n-1 turns
		var hi := 32 * n * (n + 1) / 2           # on the ground after n
		var h := (lo + hi) / 2
		var r := _drop(w, h, 0)
		t.eq(int(r["vz"]), -32 * n, "from %d up: %d air turns, vz = %d (not dragged)" % [h, n, -32 * n])
		var ev: Dictionary = r["ev"]
		t.eq(bool(ev.get("oof", false)), n >= 4, "...the thud/dust needs vz <= -100: %d turns (4 from rest)" % n)
		t.eq(bool(ev["fall_damage"]), n >= 7, "...700 damage needs vz <= -200: %d turns (7 from rest)" % n)
	# Thrown UP from the ground: the air-turn count n gives vz = vz0 - 32n.
	for vz0 in [64, 130, 200]:
		var lim_oof := int(ceil(float(vz0 + 100) / 32.0))
		var lim_dmg := int(ceil(float(vz0 + 200) / 32.0))
		# He starts 1 unit up and lands back on the flat: n is whatever the
		# physics gives; the thresholds must follow vz0 - 32n exactly.
		var r2 := _drop(w, 1, vz0)
		var n2 := int(r2["n"])
		var ev2: Dictionary = r2["ev"]
		t.eq(int(r2["vz"]), clampi(vz0 - 32 * n2, -512, 512), "up at %d: lands with vz0 - 32n (n=%d)" % [vz0, n2])
		t.eq(bool(ev2.get("oof", false)), n2 >= lim_oof,
			"thrown up at %d, %d air turns: thud iff >= %d" % [vz0, n2, lim_oof])
		t.eq(bool(ev2["fall_damage"]), n2 >= lim_dmg, "...damage iff >= %d" % lim_dmg)
	# The clamps: +-512 vertical, +-192 horizontal.
	var big := {"px": 64 * 512, "py": 64 * 512, "vx": 900, "vy": -900, "vz": 0,
		"facing": 0, "airborne": false}
	big["pz"] = Phys.ground_at(w, 64 * 512, 64 * 512) + 100000
	Phys.thrown_turn(w, big, 64)
	t.check(int(big["vx"]) == 192 and int(big["vy"]) == -192, "horizontal speed clamps to +-192")
	var fast := {"px": 64 * 512, "py": 64 * 512, "vx": 0, "vy": 0, "vz": -2000,
		"facing": 0, "airborne": false}
	fast["pz"] = Phys.ground_at(w, 64 * 512, 64 * 512) + 100000
	Phys.thrown_turn(w, fast, 64)
	t.eq(int(fast["vz"]), -512, "vertical speed clamps to -512")
	# Sea catches you: flat water turns the impact off.
	var ws = World.new()
	var r3 := _drop(ws, 700, 0)
	t.check(bool(r3["ev"]["water"]) and not bool(r3["ev"].get("oof", false)) and not bool(r3["ev"]["fall_damage"]),
		"landing on flat water: no thud, no damage")


# --- 5. the soul's wild-man gate (unit-state-visuals.md A.6, d1_wild_gate) -------
const Souls = preload("res://sim/Souls.gd")


func _wild_gate(t) -> void:
	var doc: Dictionary = t._oracle("d1_wild_gate")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var got := Souls.wild_gate_core((int(k[0]) & 4) != 0, int(k[1]), int(k[2]), k[3])
			if int(got) != int(k[4]):
				bad.append([str(k), k[4], int(got)])
		t._oracle_verdict("d1_wild_gate", doc, bad)
	# Staged: a casualty comes back only while the gate says so.
	for gate_open in [true, false]:
		var sl = Souls.new()
		var has := func(_o: int) -> bool: return false
		var site_of := func(_o: int) -> Vector2i: return Vector2i(-1, -1)
		var open := [gate_open]
		sl.wild_gate = func() -> bool: return open[0]
		var brave := {"subtype": Person.M_PERSON_BRAVE, "owner": 0, "gx": 10, "gy": 11}
		sl.on_death(brave, false)
		var shaman := {"subtype": Person.M_PERSON_MEDICINE_MAN, "owner": 0, "gx": 20, "gy": 21}
		sl.on_death(shaman, false)
		var back := {}
		var gone := 0
		for _i in range(600):
			for e in sl.turn(has, func(_o: int) -> Vector2i: return Vector2i(30, 30)):
				if String(e["kind"]) == "reincarnate":
					back[int(e["subtype"])] = true
				elif String(e["kind"]) == "soul_gone":
					gone += 1
		t.eq(back.has(Person.M_PERSON_WILD), gate_open,
			"gate %s: the casualty %s as a wild man" % [gate_open, "returns" if gate_open else "vanishes, not placed"])
		t.check(back.has(Person.M_PERSON_MEDICINE_MAN), "...the shaman's soul is not gated")
		t.eq(gone, 2, "...and both souls are gone")
		t.eq(sl.list.size(), 0, "...with nothing left in the soul list")
		t.eq(sl.wild_vanished, 0 if gate_open else 1, "...counted as vanished only when refused")


# --- 6. FUN_0043dc20, the board-order dedupe; kind 6 "mine" (vehicles.md 3.4) ----
const PersonCommands = preload("res://sim/PersonCommands.gd")
const BuildingInfoPopup = preload("res://ui/BuildingInfoPopup.gd")


func _board_dedupe(t) -> void:
	# Vehicles: 1 and 2 boats (subtype 1), 3 a balloon (subtype 3); 9 is gone.
	var sub_of := func(id: int) -> int:
		match id:
			1, 2, 4: return 1
			3: return 3
			_: return -1
	var mk := func(type: int, target := 0) -> Dictionary:
		return PersonCommands.new_command(type, {"target": target})
	var q: Array = [mk.call(PersonCommands.CMD_BOARD, 1),     # 0: the current order
		mk.call(PersonCommands.CMD_BOARD, 2),                 # 1: another boat -> unhooked
		mk.call(PersonCommands.CMD_MOVE),                     # 2: not a board order
		mk.call(PersonCommands.CMD_BOARD, 3),                 # 3: a balloon -> stays
		mk.call(PersonCommands.CMD_BOARD, 9),                 # 4: dead thing -> stays
		mk.call(PersonCommands.CMD_BOARD, 4)]                 # 5: another boat -> unhooked
	var p := {"cmds": q}
	t.eq(PersonCommands.strip_board_orders(p, 1, 1, sub_of, false), 0, "a computer player's person: nothing is stripped")
	t.eq((p["cmds"] as Array).size(), 6, "...the queue is intact")
	t.eq(PersonCommands.strip_board_orders(p, 1, 1, sub_of, true), 2, "a human boarding boat 1 drops two other boat orders")
	var left: Array = (p["cmds"] as Array).map(func(c): return [int(c["type"]), int(c.get("target", 0))])
	t.eq(left, [[0x16, 1], [3, 0], [0x16, 3], [0x16, 9]],
		"...the current order, the move, the balloon and the dead target stay")
	# Only the SEVEN slots after the current one are looked at.
	var long_q: Array = [mk.call(PersonCommands.CMD_BOARD, 1)]
	for _i in range(7):
		long_q.append(mk.call(PersonCommands.CMD_MOVE))
	long_q.append(mk.call(PersonCommands.CMD_BOARD, 2))      # the 8th after the current
	var p2 := {"cmds": long_q}
	t.eq(PersonCommands.strip_board_orders(p2, 1, 1, sub_of, true), 0, "an order 8 slots on is beyond the sweep")
	# A second boat order behind the current one.
	var p3 := {"cmds": [mk.call(PersonCommands.CMD_BOARD, 1), mk.call(PersonCommands.CMD_BOARD, 2)]}
	t.eq(PersonCommands.strip_board_orders(p3, 1, 1, sub_of, true), 1, "a second boat order is dropped")
	t.eq((p3["cmds"] as Array).size(), 1, "...and only the current remains")
	# Kind 6: "mine" is unconditional; kind 7 tests the owner.
	t.check(BuildingInfoPopup.mine_flag(true, 2, 0), "an ENEMY boat house still sets mine (0x505065)")
	t.check(not BuildingInfoPopup.mine_flag(false, 2, 0), "a hut tests the owner")
	t.check(BuildingInfoPopup.mine_flag(false, 0, 0), "...and yours is mine")
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("strip_board_orders(") and msrc.contains("BuildingInfoPopup.mine_flag("),
		"reachability: Main calls the dedupe on boarding and the kind-6 mine flag")


# --- 7. ESC closes window 2 first; CHECK_IF_PERSON_PREACHED_TO ------------------
const EscKey = preload("res://sim/EscKey.gd")
const Preaching = preload("res://sim/Preaching.gd")
const Combat = preload("res://sim/Combat.gd")


func _esc_and_preached(t) -> void:
	t.eq(EscKey.action(false, false, false), EscKey.OPEN_PAUSE, "ESC with no dialog opens the menu")
	t.eq(EscKey.action(false, false, true), EscKey.CLOSE_HELP, "ESC with window 2 open closes IT (0x4ab6b2)")
	t.eq(EscKey.action(true, false, true), EscKey.EAT, "the modal flag [0x59ce08] eats the key first")
	t.eq(EscKey.action(false, true, true), EscKey.OPEN_PAUSE, "a network game skips the window test (0x4ab6d8)")
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("EscKey.action(false, false, help_window_open)"), "reachability: Main's ESC asks EscKey")
	# CHECK_IF_PERSON_PREACHED_TO.
	for owner_pair in [[1, 0], [0, 1]]:        # [preacher's tribe, listener's tribe]
		var c = GameConstants.new()
		c.load_file()
		var w = t._spell_flat_world(400)
		var ppl = People.new(c)
		var cb = Combat.new(ppl, w, c)
		var pr = Preaching.new(ppl, cb, c)
		var ai = GameAISim.new()
		pr.on_blue_preached = func(bx: int, by: int) -> void:
			ai.blue_flags |= 1 << 31
			ai.preached_to_extra = [bx, by]
		var me: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, int(owner_pair[0]), 30, 30)
		var lis: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, int(owner_pair[1]), 31, 30)
		t.check(me != null, "setup")
		var heard := false
		for _i in range(300):
			ppl.turn(w)
			for e in pr.turn():
				if String(e["kind"]) == "listen":
					heard = true
			if heard:
				break
		t.check(heard, "the listener was put into state 0x17")
		if int(owner_pair[1]) == 0:
			t.eq((ai.blue_flags >> 31) & 1, 1, "a BLUE person preached to: bit 31 of +0x93d is set")
			var want := Preaching.half_cell_bytes(int(lis.get("px", 31 * 512 + 256)), int(lis.get("py", 30 * 512 + 256)))
			t.eq([ai.query_extra(0, 1191, 1), ai.query_extra(0, 1191, 2)], want,
				"...and $b, $c are his cell in half-cells & 0xfe")
			t.eq(want, [62, 60], "...(31,30) -> bytes 62, 60")
			# Sticky: ten thousand turns later, nothing has cleared it.
			for _i in range(50):
				ppl.turn(w)
				pr.turn()
			t.eq((ai.blue_flags >> 31) & 1, 1, "...and it stays set")
		else:
			t.eq((ai.blue_flags >> 31) & 1, 0, "preaching to a RED person leaves the bit clear (blue only)")


# --- 8. LSME: one element per press (land-shaping-sparkles.md 5, D1 sweep) -------
func _lsme_press(t) -> void:
	var st = load("res://Settings.gd").new()
	t.check(st.sculpt_repeat, "the debug sculpt tools repeat by default (OURS, labelled non-faithful)")
	st.apply_preset("faithful")
	t.check(not st.sculpt_repeat, "the faithful preset issues one element per press, as the engine does")
	st.sculpt_repeat = true
	st.apply_preset("faithful")
	t.check(not st.sculpt_repeat, "...whatever the saved setting was")
	# A press is one 32-unit element; N ticks of holding add nothing when the
	# repeat is off. Runs the real _tick_sculpt_hold on a stub-free Main script
	# is not possible headless, so the wiring is pinned in the source.
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var body := src.split("func _tick_sculpt_hold()")[1].split("\nfunc ")[0]
	t.check(body.contains("not settings.sculpt_repeat") and body.find("not settings.sculpt_repeat") < body.find("_sculpt("),
		"the hold's per-tick element is skipped when the repeat is off")
	var begin := src.split("func _begin_sculpt_hold(")[1].split("\nfunc ")[0]
	t.check(begin.contains("not settings.sculpt_repeat") and begin.contains("_sculpt(screen_pos, dir * BRUSH_STEP)"),
		"...and the press itself still lands its one element (even for the harness hook)")
	# The element is the engine's, one press.
	var w = World.new()
	for y in range(60, 69):
		for x in range(60, 69):
			w.set_alt(x, y, 0)
	w.lsme_alter(64, 64, true)
	t.eq(w.get_alt(64, 64), World.LSME_ALT_ALTER_AMT, "one press raises the centre by LSME_ALT_ALTER_AMT (32)")
	# The reach (FUN_004c2830): 14 cells from the LOCAL PLAYER'S site, off by
	# default (debug tool), on in the faithful preset.
	var st2 = load("res://Settings.gd").new()
	t.check(not st2.sculpt_range, "the debug sculpt tools edit anywhere by default (OURS)")
	st2.apply_preset("faithful")
	t.check(st2.sculpt_range, "the faithful preset applies the engine's land-shaping reach")
	var mn = load("res://Main.gd").new()
	mn.shaman_home = {0: Vector2i(64, 64), 1: Vector2i(10, 10)}
	t.check(mn._sculpt_in_range(Vector2i(78, 64)), "14 cells from the site is in reach (equality passes)")
	t.check(not mn._sculpt_in_range(Vector2i(79, 64)), "15 cells is refused")
	t.check(not mn._sculpt_in_range(Vector2i(11, 10)),
		"the anchor is the LOCAL player's site, not any tribe's")
	t.check(not mn._sculpt_in_range(Vector2i(74, 74)), "a 10,10 diagonal is 14.14 cells (7240 units > 7168): refused")
	mn.shaman_home = {}
	t.check(not mn._sculpt_in_range(Vector2i(64, 64)), "no site, no reach")
	mn.free()
	var sbody := FileAccess.get_file_as_string("res://Main.gd").split("func _sculpt(screen_pos")[1].split("\nfunc ")[0]
	t.check(sbody.contains("settings.sculpt_range") and sbody.find("_sculpt_in_range(") < sbody.find("lsme_alter("),
		"_sculpt refuses an out-of-reach element before it alters the land")
