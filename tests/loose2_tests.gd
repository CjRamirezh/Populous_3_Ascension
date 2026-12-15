extends RefCounted
#
# Loose ends closed from the exe in one pass (docs/gap-register.md rows WP03-03,
# WP05-15/18, WP06-02, WP10-03/WP13-07/WP17-01, WP13-01/23, WP14-01/02/06).
# run_tests.gd's test_loose2 hands itself in as `t`.

const Vehicles = preload("res://sim/Vehicles.gd")
const People = preload("res://sim/People.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")


func run(t) -> void:
	print("\n[loose ends 2: stay aboard, waypoint retarget, leap, fw restart, eject, ...]")
	_stay_aboard_rule(t)
	_stay_aboard_landfall(t)
	_last_water_waypoint(t)
	_unload_leap(t)
	_fw_clicked(t)
	_ai_preach_indoors(t)
	_ai_muster_indoors(t)
	_pull_out_where_he_went_in(t)
	_guest_slot(t)
	_script_timer(t)


# --- WP14-02: FUN_004ea300, the stay-aboard mark (vehicles.md 3.3a) -----------
func _stay_aboard_rule(t) -> void:
	var w = t._veh_world()
	var pe = People.new(null)
	var vs = Vehicles.new(null)
	vs.world = w
	vs.people = pe
	# A boat on a COAST cell, so that at rest it is parked (FUN_00465650).
	var V: Dictionary = {}
	for x in range(41, 60):
		var c: Dictionary = vs.create(1, 3, Vehicles.cell_centre(x), Vehicles.cell_centre(65))
		if vs.available(c):
			V = c
			break
	t.check(not V.is_empty(), "a coast cell to park the test boat on")
	if V.is_empty():
		return
	var P: Dictionary = pe.spawn(2, 0, Vehicles.cell_of(int(V["x"])), 65)
	t.check(vs.board(P, V), "the brave boards the test boat")
	P["route_id"] = 9
	# (1) No `+0x10 & 0x200`: the routine returns before touching the mark.
	P["stay"] = true
	vs.stay_aboard(P, 1)
	t.check(bool(P.get("stay", false)), "without boat_ok the mark is left as it was (0x4ea30c)")
	P.erase("stay")
	vs.stay_aboard(P, 0)
	t.check(not P.has("stay"), "...in both directions")
	P["boat_ok"] = true
	# (2) Parked (available) and waypoint 0 at sea: cleared.
	var parked: bool = vs.available(V)
	t.check(parked, "the idle boat at rest counts as parked (FUN_00465650)")
	P["stay"] = true
	vs.stay_aboard(P, 1)
	t.check(not P.has("stay"), "parked, waypoint 0 afloat: the mark is CLEARED")
	# (3) Parked and waypoint 0 on land: set.
	vs.stay_aboard(P, 0)
	t.check(bool(P.get("stay", false)), "parked, waypoint 0 on land: the mark is SET")
	# (4) Not parked (under way): set whatever waypoint 0 is.
	V["speed"] = 999                 # at or above the move class's top: not parked
	var moving: bool = not vs.available(V)
	P.erase("stay")
	vs.stay_aboard(P, 1)
	t.check(not moving or bool(P.get("stay", false)), "under way: the mark is SET even with a sea waypoint 0")
	t.check(moving, "(the staged boat really is unavailable)")
	# (5) No route: cleared.
	P["route_id"] = 0
	vs.stay_aboard(P, 0)
	t.check(not P.has("stay"), "no route (+0x63 == 0): cleared")
	# (6) Thrown (+0x0e & 8): cleared.
	P["route_id"] = 9
	P["thrown"] = true
	vs.stay_aboard(P, 0)
	t.check(not P.has("stay"), "under the thrown physics: cleared")
	P.erase("thrown")
	# (7) FUN_00436ca0 clears both bits.
	P["stay"] = true
	PersonCommands.clear(P)
	t.check(not P.has("stay") and not P.has("boat_ok"),
		"the queue clear (FUN_00436ca0) takes the mark and boat_ok (0x436ce0/0x436ce7)")


# The consumer: a landfall with a marked driver unloads nobody; the marked
# passengers lose their route and orders and stay seated.
func _crossing(t, marked: bool) -> Dictionary:
	var RoutePlanner = preload("res://sim/RoutePlanner.gd")
	var w = t._veh_world()
	var pe = People.new(null)
	var vs = Vehicles.new(null)
	vs.world = w
	vs.people = pe
	var brave: Dictionary = pe.spawn(2, 0, 62, 65)
	var V: Dictionary = vs.create(1, 3, Vehicles.cell_centre(58), Vehicles.cell_centre(65))
	var rp = t._veh_planner(w, vs, brave)
	rp.find(Vector2i(124, 130), Vector2i(60, 130))
	brave["path"] = []
	brave["path_flags"] = []
	for p in rp.route_points():
		brave["path"].append(Vector2i(p.x, p.y))
		brave["path_flags"].append(p.z)
	brave["path_i"] = 0
	brave["route_id"] = 7
	brave["ox"] = 30
	brave["oy"] = 65
	brave["ordered"] = true
	var landed := false
	var stayed := false
	for n in range(600):
		if not brave.has("veh"):
			if t._veh_foot_turn(vs, pe, w, brave) == "boarded" and marked:
				brave["boat_ok"] = true
				brave["stay"] = true
		vs.turn()
		for e in vs.events:
			if String(e.get("kind", "")) == "stay_aboard":
				stayed = true
			if String(e.get("kind", "")) == "unload":
				landed = true
		vs.events.clear()
		if landed or stayed:
			break
	return {"landed": landed, "stayed": stayed, "brave": brave, "V": V}


func _stay_aboard_landfall(t) -> void:
	var a := _crossing(t, false)
	t.check(bool(a["landed"]) and not bool(a["stayed"]), "unmarked: the landfall unloads him (control)")
	var b := _crossing(t, true)
	var br: Dictionary = b["brave"]
	t.check(bool(b["stayed"]) and not bool(b["landed"]),
		"marked driver: the landfall unloads nobody (0x4eb76c -> 0x4eb7f9)")
	t.eq(int(br.get("held", 0)), int(b["V"]["id"]), "...he is still seated in the boat")
	t.check(not bool(br.get("ordered", false)) and (br["path"] as Array).is_empty()
		and int(br["route_id"]) == 0, "...with his route released and his orders cleared")
	t.check(not br.has("stay") and not br.has("boat_ok"), "...and both marks gone with the queue")


# --- WP14-01: the last water waypoint (FUN_004eadc0, vehicles.md 3.3b) --------
func _driver_at(t, vx: int, vy: int, c: Vector2i) -> Dictionary:
	var w = t._veh_world()
	var pe = People.new(null)
	var vs = Vehicles.new(null)
	vs.world = w
	vs.people = pe
	var V: Dictionary = vs.create(1, 3, vx, vy, false)
	var d: Dictionary = pe.spawn(2, 0, Vehicles.cell_of(vx), Vehicles.cell_of(vy))
	vs.board(d, V)
	d["path"] = [c]
	d["path_flags"] = [1]
	d["path_i"] = 0
	d["route_id"] = 5
	d["ordered"] = true
	d["phase"] = 0
	d["ox"] = c.x
	d["oy"] = c.y
	var log := []
	vs.replan = func(p: Dictionary) -> void: log.append(p)
	return {"w": w, "vs": vs, "V": V, "d": d, "log": log}


func _last_water_waypoint(t) -> void:
	var c := Vector2i(50, 65)                      # open sea in _veh_world
	var cx := Vehicles.cell_centre(c.x)
	var cy := Vehicles.cell_centre(c.y)
	# (1) A LAST water waypoint is an approach: arrival radius 0x240, not 0xe0.
	var g := _driver_at(t, cx + 0x200, cy, c)
	g["vs"].advance_driver(g["V"], g["d"])
	# Arrived where a boat may rest: the route is finished IN PLACE (0x4eb277..
	# 0x4eb2e1) - released, the order over, +0x4f set to the waypoint.
	t.eq(int(g["d"]["route_id"]), 0,
		"0x200 from the last water waypoint is arrived (approach radius 0x240, 0x4eaf51) and the route released in place")
	t.check(not bool(g["d"]["ordered"]) and Vector2i(int(g["d"]["ox"]), int(g["d"]["oy"])) == c,
		"...the order over, +0x4f on the waypoint (0x4eb277)")
	t.check((int(g["V"]["flags92"]) & Vehicles.F_DOCKING) != 0,
		"...and the docking window armed it (0x4eb09b), left set for the stopping boat")
	# Not yet inside the box: no finish.
	var g2 := _driver_at(t, cx + 0x300, cy, c)
	g2["vs"].advance_driver(g2["V"], g2["d"])
	t.eq(int(g2["d"]["route_id"]), 5, "0x300 out: not arrived, the route kept")
	# (2) A last waypoint where no boat may rest (a footprint cell): refused on the
	# driver's 4-turn clock, the destination moves to FUN_00464ce0's answer and
	# the passengers re-plan.
	var h := _driver_at(t, cx + 0x400, cy, c)
	h["w"].building_at = func(x: int, y: int) -> bool: return x == c.x and y == c.y
	h["d"]["phase"] = 1
	h["vs"].advance_driver(h["V"], h["d"])
	t.eq((h["log"] as Array).size(), 0, "off the driver's 4-turn clock: no test")
	h["d"]["phase"] = 4
	h["vs"].advance_driver(h["V"], h["d"])
	t.eq((h["log"] as Array).size(), 1, "on it: refused, the passenger re-plans (0x4eb984)")
	var moved := Vector2i(int(h["d"]["ox"]), int(h["d"]["oy"]))
	t.check(moved != c and h["vs"].can_rest(h["V"], moved.x, moved.y),
		"...toward the nearest cell a boat may rest in (P[+0x4f], 0x4eb939): %s" % str(moved))
	t.check(PopWorld.torus_dist(moved.x, moved.y, c.x, c.y) <= 1.5, "...the first ring out")


# --- WP14-06: the unload leap (FUN_004659d0 + the mover's airborne branch) ----
func _unload_leap(t) -> void:
	var w = t._veh_world()
	# (1) The arc, exactly as vehicles.md 12.9 works it: over sea at the boat's
	# level, seat 48 up, pushed 160 east and 60 up; lands on the 4th turn.
	var P := {"px": 0x5000, "py": 0x8000, "pz": 48, "vx": 160, "vy": 0, "vz": 60}
	var zs := []
	var xs := []
	var landed_on := -1
	for k in range(8):
		var down: bool = Vehicles.leap_turn(w, P)
		zs.append(int(P["pz"]))
		xs.append(int(P["px"]) - 0x5000)
		if down:
			landed_on = k + 1
			break
	t.eq(zs.slice(0, 3), [76, 72, 36], "the arc's heights: vz 28, -4, -36 (gravity 32, 0x4e71de)")
	t.eq(landed_on, 4, "...and he comes down on the 4th mover turn (ground >= z, 0x4e72e9)")
	t.eq(xs[3], 158 + 156 + 154 + 152, "...620 units along the bearing (drag 2 a turn, 0x4e71e2)")
	t.eq(int(P["pz"]), 0, "...clamped to the ground he landed on")
	# (1b) The branch against the exe, case for case (oracle l2_leap: FUN_004e6d00
	# run in Unicorn on a person above a flat altitude-0 world, footprints round
	# him for the step-back).
	var doc: Dictionary = t._oracle("l2_leap")
	if not doc.is_empty():
		var flat = PopWorld.new()
		var bad: Array = []
		for c in doc["cases"]:
			var fps := {}
			for cell in c[8]:
				fps[int(cell)] = true
			var blocks := func(cx: int, cy: int) -> bool: return fps.has(cx + 128 * cy)
			var Q := {"px": int(c[1]), "py": int(c[2]), "pz": int(c[3]),
				"vx": int(c[4]), "vz": int(c[5]), "vy": int(c[6])}
			var down: bool = Vehicles.leap_turn(flat, Q, blocks, (int(c[7]) & 0x40000) == 0)
			var mine := [int(Q["vx"]), int(Q["vz"]), int(Q["vy"]), not down,
				int(Q["px"]), int(Q["py"]), int(Q["pz"])]
			var want := [int(c[9]), int(c[10]), int(c[11]), (int(c[13]) & 0x400) != 0,
				int(c[14]), int(c[15]), int(c[16])]
			if mine != want:
				bad.append([c.slice(0, 9), want, mine])
		t._oracle_verdict("l2_leap", doc, bad)
	# (2) The unload itself: one RNG draw (the walking-speed roll), the impulse
	# along the bearing to the landing point, no placement until the landing.
	var pe = People.new(null)
	var vs = Vehicles.new(null)
	vs.world = w
	vs.people = pe
	var V: Dictionary = vs.create(1, 0, Vehicles.cell_centre(58), Vehicles.cell_centre(65))
	var B: Dictionary = pe.spawn(2, 0, 58, 65)
	vs.board(B, V)
	B["hop"] = 0
	vs.reseat(V)
	var seat := Vector2i(int(B["px"]), int(B["py"]))
	pe.seed = 12345
	var ref = People.new(null)
	ref.seed = 12345
	var expect_speed: int = 70 + ref.rand() % (70 >> 2)
	var toward := Vector2i(seat.x - 0x400, seat.y)       # due west
	vs.unload(V, B, toward)
	t.eq(pe.seed, ref.seed, "the unload draws the game RNG exactly once (0x465a9d)")
	t.eq(int(B["speed"]), expect_speed, "...for the speed roll MC+4 + rand %% max(MC+4 >> 2, 1)")
	t.eq(Vector2i(int(B["px"]), int(B["py"])), seat, "he is NOT put down at the landing point")
	t.eq(int(B["vx"]), (Phys.sin16(0x600) * 160) >> 16, "vx = sin(bearing)*160 >> 16 (FUN_004e94f0)")
	t.eq(int(B["vz"]), 0x3c, "vz = 0x3c")
	var unloaded := -1
	for k in range(10):
		for e in vs.turn():
			if String(e["kind"]) == "unload" and unloaded < 0:
				unloaded = k + 1
	t.check(unloaded >= 3 and unloaded <= 6, "the hand-back (\"unload\") comes when he lands, turn %d" % unloaded)
	t.check(int(B["px"]) < seat.x - 400, "...west of the seat, along the bearing (x %d -> %d)" % [seat.x, int(B["px"])])
	t.check(not B.has("leap") and int(B["held"]) == 0, "...and he is a walker again")


# --- WP03-03: the firewarrior's clicked attack 0x1c (firewarrior.md 6.5) -------
func _fw_rig(t) -> Dictionary:
	var FireWarriors = load("res://sim/FireWarriors.gd")
	var Combat = load("res://sim/Combat.gd")
	var Constants = load("res://sim/GameConstants.gd")
	var c = Constants.new()
	c.load_file()
	var w = t._spell_flat_world(400)
	var ppl = People.new(c)
	var cb = Combat.new(ppl, w, c)
	var fw = FireWarriors.new(ppl, w, cb, c)
	var me: Dictionary = ppl.spawn(6, 0, 30, 30)
	var far: Dictionary = ppl.spawn(2, 1, 45, 30)
	far["health"] = 1000
	far["max_health"] = 1000
	return {"ppl": ppl, "cb": cb, "fw": fw, "w": w, "me": me, "far": far}


func _fw_clicked(t) -> void:
	var Combat = load("res://sim/Combat.gd")
	# (1) The fresh call with the gate shut: the click walk to his point and ONE
	# walking-speed roll (0x51a3f5), nothing else drawn.
	var r := _fw_rig(t)
	var me: Dictionary = r["me"]
	me["fw_acmd"] = Combat.clicked_command()
	me["fw_click"] = r["far"]
	var ref = People.new(null)
	ref.seed = r["ppl"].seed
	ref.rand()
	r["fw"]._clicked_fw_turn(me, r["far"])
	t.eq(r["ppl"].seed, ref.seed, "fresh, gate shut: exactly one RNG draw (the speed roll)")
	var walked := false
	for e in r["cb"].events:
		if String(e["kind"]) == "walk" and int(e["gx"]) == 45 and int(e["gy"]) == 30:
			walked = true
	t.check(walked, "...and the click walk FUN_0051c110 heads for the target's point")
	t.check(not bool(me["fw_acmd"]["first"]), "...the fresh call is spent")
	# (2) The pick cadence: inside range on an OFF turn he does not fire; the
	# volley waits for `+0x2e & 3 == 0` (0x51a4d6). Ours fired the moment he
	# was in range.
	var g := _fw_rig(t)
	var m: Dictionary = g["me"]
	m["attack"] = g["far"]
	g["ppl"].turn(g["w"])
	g["cb"].turn()
	t.check(m.has("fw_acmd") and m.get("fw_click") != null, "the click becomes his 0x1c")
	var moved_at := -1
	var shot_at := -1
	var shot_phase := -1
	var walks_after := 0
	for k in range(80):
		if moved_at < 0 and (int(m["phase"]) & 3) == 0:
			g["ppl"].move_to(m, 43, 30)       # within reach, right after a pick turn
			moved_at = k
		g["ppl"].turn(g["w"])
		g["cb"].turn()
		for e in g["fw"].events:
			if String(e["kind"]) == "shot" and shot_at < 0:
				shot_at = k
				shot_phase = int(m["phase"])
		if shot_at >= 0:
			for e in g["cb"].events:
				if String(e["kind"]) == "walk" and is_same(e["person"], m):
					walks_after += 1
		if shot_at >= 0 and walks_after > 0:
			break
	t.check(moved_at >= 0 and shot_at > moved_at, "he fires once in reach (moved %d, shot %d)" % [moved_at, shot_at])
	t.eq(shot_phase & 3, 0, "...on a pick turn, `+0x2e & 3 == 0`")
	t.eq(shot_at - moved_at, 3, "...three turns after the pick turn he came into reach on")
	# (3) The restart: after the volley the command is back in sub-state 0,
	# fresh, and its first call walks again (0x51bd08 -> FUN_0051c110).
	t.check(walks_after > 0, "after the volley: sub-state 0 again, a fresh click walk")
	t.check(m.has("fw_acmd") and is_same(m.get("fw_click"), g["far"]), "...still on the clicked man (0x51fe12)")
	# (4) The target dies: FUN_0051fce0's head ends the command.
	g["far"]["dead"] = true
	g["ppl"].turn(g["w"])
	g["cb"].turn()
	t.check(not m.has("fw_acmd") and m.get("fw_click") == null, "a dead target ends the 0x1c")


# --- WP06-02: command 0x11 to a man indoors (FUN_0043b790 -> FUN_0043d510) ----
func _ai_preach_indoors(t) -> void:
	var MainScript = load("res://Main.gd")
	var Buildings = load("res://sim/Buildings.gd")
	var m = MainScript.new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	m.people = People.new(null)
	m.person_cmds = PersonCommands.new()
	var b = Buildings.new()
	b.register(2, "obj145", 40, 40, 0, 1, 1)       # tribe 1's small hut
	b.set_capacity(2, 3)
	m.buildings = b
	m.units = []
	var pr: Dictionary = m.people.spawn(4, 1, 40, 40)     # a preacher
	pr["kind"] = "preacher"
	t.check(b.enter(2, 1, pr), "the preacher goes into the hut")
	# Our lodgers are undressed; this one keeps a stand-in node so the test needs
	# no sprite atlas (the eject's re-dress is Main's, not under test here).
	var node := Node3D.new()
	pr["node"] = node
	m.units.append(pr)
	t.check(b.is_lodger(pr), "...he is a lodger (state 0x15, flag 8: the ATTACK gather takes him)")
	var ok: bool = m._ai_order_preach(1, pr, Vector2i(50, 40))
	t.check(ok, "command 0x11 to a man indoors is GIVEN (0x11 is not on FUN_0043d510's stay-in list)")
	t.check(not b.is_lodger(pr) and int(b.items[2]["occupants"]) == 0,
		"...and he is put out of the hut first (FUN_00409ed0 -> FUN_00407490 mode 1)")
	t.check(PersonCommands.has_command(pr) and int(PersonCommands.head(pr)["type"]) == PersonCommands.CMD_PREACH,
		"...holding the preach command")
	# A walk into a hut (command 8) is replaced, not a reason to refuse.
	var pr2: Dictionary = m.people.spawn(4, 1, 45, 40)
	pr2["kind"] = "preacher"
	var n2 := Node3D.new()
	pr2["node"] = n2
	pr2["to_hut"] = 2
	m.units.append(pr2)
	t.check(m._ai_order_preach(1, pr2, Vector2i(52, 40)), "a man walking into a hut takes 0x11 (his queue is cleared, 0x43b875)")
	t.eq(int(pr2.get("to_hut", 0)), 0, "...and no longer walks in")
	m.units = []
	node.free()
	n2.free()
	m.free()


# --- the ATTACK muster's command 3 to people indoors (FUN_0043d510) ----------
# docs/engine/decodes/attack_states.md section 2: a hut's lodger and a tower's
# occupant, given order_party_to, come out of the building and walk.
func _ai_muster_indoors(t) -> void:
	var MainScript = load("res://Main.gd")
	var Buildings = load("res://sim/Buildings.gd")
	var m = MainScript.new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	m.people = People.new(null)
	m.person_cmds = PersonCommands.new()
	var b = Buildings.new()
	b.register(2, "obj145", 40, 40, 0, 1, 1)       # a hut
	b.set_capacity(2, 3)
	b.register(3, "obj145", 60, 60, 0, 1, 1)       # stands in for the tower
	b.set_capacity(3, 3)
	m.buildings = b
	m.units = []
	var lodger: Dictionary = m.people.spawn(2, 1, 40, 40)     # a warrior
	var tower_man: Dictionary = m.people.spawn(4, 1, 60, 60)  # a preacher
	lodger["kind"] = "warrior"
	tower_man["kind"] = "preacher"
	var nodes: Array = []
	for q in [lodger, tower_man]:
		var node := Node3D.new()
		nodes.append(node)
		q["node"] = node
		m.units.append(q)
	t.check(b.enter(2, 1, lodger), "the warrior lodges in the hut")
	t.check(b.enter(3, 1, tower_man), "the preacher is inside the second building")
	tower_man["tower"] = 3
	var n: int = m._ai_order_party_to(1, [lodger, tower_man], 70, 70, "muster")
	t.eq(n, 2, "both members are walked")
	t.check(not b.is_lodger(lodger) and int(b.items[2]["occupants"]) == 0,
		"the lodger is out of the hut (FUN_0043d510: command 3 is below 8)")
	t.check(not b.is_lodger(tower_man) and int(b.items[3]["occupants"]) == 0
		and not tower_man.has("tower"), "the tower man is down as well")
	t.check(bool(lodger.get("ordered", false)) and bool(tower_man.get("ordered", false)),
		"...and both are walking")
	m.units = []
	for node in nodes:
		node.free()
	m.free()


# --- WP05-18: a pulled-out lodger reappears where he went in (guard-tower.md 8)
func _pull_out_where_he_went_in(t) -> void:
	var Combat = load("res://sim/Combat.gd")
	var Buildings = load("res://sim/Buildings.gd")
	var Constants = load("res://sim/GameConstants.gd")
	var c = Constants.new()
	c.load_file()
	var w = t._spell_flat_world(400)
	var ppl = People.new(c)
	var bl = Buildings.new(c)
	bl.register(3, "obj145", 60, 60, 0, 1, 1)        # tribe 1's small hut
	bl.set_capacity(3, 3)
	var cb = Combat.new(ppl, w, c)
	cb.buildings = bl
	var q: Dictionary = ppl.spawn(2, 1, 60, 61)
	# An entry point well away from the front point, so the two cannot be confused.
	var entry := Vector2i(63 * 512 + 256, 65 * 512 + 256)
	q["px"] = entry.x
	q["py"] = entry.y
	t.check(bl.enter(3, 1, q), "a brave goes into the hut")
	t.eq(q.get("in_pt"), entry, "...his position as he went in is kept (mode 0 never moves a hut's lodger)")
	q.erase("px")
	q.erase("py")
	var foe: Dictionary = ppl.spawn(2, 0, 60, 63)
	bl.eject_person(3, q)
	cb.building_attack._pull_out(foe, q, bl.items[3])
	var front: Vector2i = cb.building_attack._point(bl.items[3], "front_grid")
	var at := Vector2i(int(q["px"]), int(q["py"]))
	# (The door duel FUN_0051e150 mode 1 then steps him a little; within 0x80.)
	t.check(Phys.s16(at.x - entry.x) * Phys.s16(at.x - entry.x) + Phys.s16(at.y - entry.y) * Phys.s16(at.y - entry.y) < 0x80 * 0x80
		and (front - entry).length() > 1024,
		"pulled out by an attacker, he is back on the map WHERE HE WENT IN (FUN_004d80e0 mode 1): %s, entry %s, front %s" % [at, entry, front])
	# A lodger with no recorded entry (placed indoors by the level) uses the front point.
	var r: Dictionary = ppl.spawn(2, 1, 60, 60)
	t.check(bl.enter(3, 1, r) and not r.has("in_pt"), "a lodger who had no engine point records none")
	bl.eject_person(3, r)
	cb.building_attack._pull_out(foe, r, bl.items[3])
	t.check(r.has("px"), "...and is put at the front point instead")


# --- WP13-01 / WP13-23: the guest cell is slot 0, `[0x5d467c]` ---------------
func _guest_slot(t) -> void:
	var Panel_ = load("res://ui/SidePanel.gd")
	var LevelHeader = load("res://sim/LevelHeader.gd")
	var LevelStats = load("res://sim/LevelStats.gd")
	# The tally (FUN_0042cbc0 0x42cc82): a class-2 spell discovery names it.
	var ls = LevelStats.new()
	ls.set_knowledge([{"kind": 11, "gid": 20, "avail": 0}], {20: 2})
	t.eq(ls.guest_spell, 20, "a Bloodlust discovery makes Bloodlust the guest (FUN_004c2fc0)")
	var slots: Array = Panel_.spell_slots("bloodlust")
	var cell: Rect2 = Panel_.spell_cell(0, Panel_.SPELL_GRID_ROWS - 1)
	var found := false
	for e in slots:
		if e[0] == cell:
			found = String(e[1]) == "bloodlust"
	t.check(found, "the guest cell (bottom row, column 0) carries the guest's id")
	t.check(Panel_.reveals_later("bloodlust", [], ["bloodlust"]),
		"...so a discovery yet to be taken draws its `?` there, as m17's footage shows")
	t.eq(LevelHeader.GUEST_BY_ID, {18: "armageddon", 20: "bloodlust", 21: "teleport"},
		"the three class-2 spells")
	# The live panel: a held Bloodlust charge draws its tile IN the guest cell.
	var svp := SubViewport.new()
	svp.size = Vector2i(640, 480)
	t.root.add_child(svp)
	var sp: Control = (load("res://ui/SidePanel.tscn") as PackedScene).instantiate()
	svp.add_child(sp)
	sp._rebuild()
	sp.show_tab("spell")
	sp.set_charges({"bloodlust": [2, 2, 1.0]})
	t.check(not sp._spell_tiles.has("bloodlust"), "no guest set: no Bloodlust tile, whatever is held")
	sp.set_guest(20)
	t.check(sp._spell_tiles.has("bloodlust"), "guest Bloodlust with charges held: its tile is drawn")
	if sp._spell_tiles.has("bloodlust"):
		var tile: Control = sp._spell_tiles["bloodlust"]
		var want := Rect2(Vector2(cell.position.x * sp._sx,
			(cell.position.y - Panel_.TAB_CONTENT_Y) * sp._sy),
			Vector2(cell.size.x * sp._sx, cell.size.y * sp._sy))
		t.check(tile.get_rect().is_equal_approx(want), "...in the guest cell")
	sp.set_guest(0)
	t.check(not sp._spell_tiles.has("bloodlust"), "the campaign's FUN_004c2fc0(0): the cell empties")
	svp.queue_free()


# --- WP13-07 / WP10-03 / WP17-01: the script timer's drawer (FUN_004a5d70) ---
func _script_timer(t) -> void:
	var ML = load("res://ui/MessageLayer.gd")
	var GameAISim = load("res://sim/GameAISim.gd")
	t.eq(ML.timer_text(125 * 12, 12), "02:05", "\"%02d:%02d\" of count/12/60 and the rest (0x4a5d93..0x4a5dbe)")
	t.eq(ML.timer_text(11, 12), "00:00", "...each step an idiv: 11 turns is still 00:00")
	t.eq(ML.timer_text(3600 * 12 + 13, 12), "60:01", "...and minutes are not wrapped at the hour")
	var sim = GameAISim.new()
	t.eq(int(sim.script_timer["flags"]), 0, "a level starts with the timer cleared and HIDDEN (0x42c9e8..0x42c9f5)")
	var ml = ML.new()
	ml.timer_flags = int(sim.script_timer["flags"])
	t.check(not ml.timer_visible(), "...so nothing is drawn on an ordinary level")
	sim.timer_set_going(90)
	ml.timer_flags = int(sim.script_timer["flags"])
	ml.timer_count = int(sim.script_timer["count"])
	t.check(ml.timer_visible(), "SET_TIMER_GOING: flags 3, drawn (`[0x96a860] & 2`)")
	t.eq(ML.timer_text(ml.timer_count, 12), "01:30", "...90 seconds")
	ml.results_up = true
	t.check(not ml.timer_visible(), "the results screen up (`[0x89c669] & 0x20`): not drawn")
	ml.results_up = false
	sim.script_timer["count"] = 0
	ml.timer_count = 0
	t.check(ml.timer_visible(), "run out: still drawn (the count is not tested) — 00:00 until REMOVE_TIMER")
	sim.timer_remove()
	ml.timer_flags = int(sim.script_timer["flags"])
	t.check(not ml.timer_visible(), "REMOVE_TIMER hides it")
	ml.free()
