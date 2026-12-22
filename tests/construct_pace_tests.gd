extends RefCounted
#
# Construction pace on level 7 (docs/engine/decodes/ai_build_order.md 4.3):
# run_tests.gd's test_construct_pace hands itself in as `t`.
#
#   1. the site census gate, 0x4b8616..0x4b8647 (construction.md 3.3): one
#      turn in sixteen, then "a job ended" or somebody free or everyone free or
#      standing clear - Construction.site_census_runs, oracle census_gate.
#   2. the mover's clock FUN_004e9950 on a real hut (levl2003): the foot
#      escape's side point and door, its pass-through end test, the timed
#      sidestep, +0x65 and the re-route request - PersonMover.counters, oracle
#      foot_escape.
#   3. the crew's formation walk (ai_build_order.md 4.3): job 1's entry sets
#      the formation bit (0x4957fc) beyond 0x70 + 0x600 of the point, the job
#      tail clears it (0x495888); FormationWalk takes such a crew member, steps
#      him (Construction leaves its own step), re-aims him with 0x1000 every
#      turn (FUN_004e9e50) and on a drop rolls his speed (FUN_004d4f40) and
#      steers him back at his waypoint.
#   4. the crew's pass-through bits (ai_build_order.md 4.8): every job change
#      clears them (0x49569b); job 2's entry sets bit 1 again (FUN_00438db0),
#      job 7's does not; Main's route planner reads what the job set.
#   5. the base move (task state 3, 0x4c6f33..0x4c6fd0): the new base is the
#      placed plan's DOOR cell (FUN_004b9fc0), not its site cell, so it turns
#      with the plan's random orientation (ai_build_order.md 4.9).
#   6. a plan's turn counter +0x2e starts at the type-9 creation counter
#      (FUN_004ed8a0 0x4eda23, ThingPhase), shared by every plan of every
#      player, and the census / build / abandon gates read it, not the age
#      (ai_build_order.md 4.12).

const Construction = preload("res://sim/Construction.gd")
const Mover = preload("res://sim/PersonMover.gd")
const PersonMover = preload("res://sim/PersonMover.gd")
const Bl = preload("res://sim/Buildings.gd")
const GameConstants = preload("res://sim/GameConstants.gd")
const PopWorld = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const FormationWalk = preload("res://sim/FormationWalk.gd")
const Formations = preload("res://sim/Formations.gd")
const GameAISim = preload("res://sim/GameAISim.gd")


func run(t) -> void:
	print("\n[construction pace: the census gate, the foot escape]")
	_oracle_census_gate(t)
	var bad := foot_escape_bad(t, "")
	if bad.size() >= 0:
		t.check(bad.size() == 0 and _fe_n > 0,
			"foot_escape: %d of %d engine cases disagree (FUN_004e9950)" % [bad.size(), _fe_n])
		for i in range(mini(3, bad.size())):
			print("    foot_escape case %s" % str(bad[i]))
	# The checks bite: each departure, re-created, fails cases.
	_crew_formation(t)
	_crew_pass_bits(t)
	_base_move_door(t)
	_plan_phase(t)
	for pert in ["no_pass_test", "no_phase_step", "facing_late"]:
		var pb := foot_escape_bad(t, pert)
		print("  foot_escape perturbed '%s': %d cases fail" % [pert, pb.size()])
		t.check(pb.size() > 0, "foot_escape perturbed '%s': %d cases fail" % [pert, pb.size()])


func _fixture(t, name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s — run tools/oracle_cases.py)" % path)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	return doc if doc is Dictionary else {}


# 0x4b8616..0x4b8647, case for case: whether the census runs, and plan[+0x9c]
# afterwards (bit 0 cleared when it does, every other bit kept).
func _oracle_census_gate(t) -> void:
	var doc := _fixture(t, "census_gate")
	if doc.is_empty():
		return
	var bad := 0
	var n := 0
	for k in doc["cases"]:
		n += 1
		var a: Array = k[0]
		var bits := int(a[1])
		var counts := {Construction.JOB_IDLE: int(a[3]), Construction.JOB_STAND_CLEAR: int(a[4])}
		var ran := Construction.site_census_runs(int(a[0]), (bits & 1) != 0, counts, int(a[2]))
		var after := (bits & ~1) if ran else bits
		if ran != bool(k[1]) or after != int(k[2]):
			bad += 1
			if bad <= 3:
				print("    census_gate case %s: ours ran=%s bits=%d" % [str(k), str(ran), after])
	t.check(n > 0 and bad == 0,
		"census_gate: %d of %d engine cases disagree (0x4b8616..0x4b8647)" % [bad, n])


var _fe_n := 0


# FUN_004e9950 case for case: PersonMover.counters on the oracle's hut.
# `perturb` re-creates a departure: "no_pass_test" (the pass-through end test
# dropped, as before 2026-11-14), "no_phase_step" (phase 0 never steps to the
# door), "facing_late" (the facing is not written).
func foot_escape_bad(t, perturb: String) -> Array:
	var doc := _fixture(t, "foot_escape")
	if doc.is_empty():
		return []
	var c = GameConstants.new()
	c.load_file()
	var hut: Dictionary = doc["maps"]["hut"]
	var bl = Bl.new(c)
	bl.register(1, "obj145", int(hut["anchor"][0]), int(hut["anchor"][1]), int(hut["angle"]), 1, 0)
	var b: Dictionary = bl.get_building(1)
	var bad: Array = []
	if perturb == "":
		if bl.door_units(b) != Vector2i(int(hut["door"][0]), int(hut["door"][1])):
			bad.append(["door point", hut["door"], bl.door_units(b)])
		for m in hut["markers"]:
			if not bl.blocks_cell(int(m[0]), int(m[1])):
				bad.append(["marker cell", m])
	var m = Mover.new()
	m.buildings = bl
	_fe_n = 0
	for k in doc["cases"]:
		_fe_n += 1
		var a: Array = (k[10] as Array).map(func(v): return int(v))
		var p := {"subtype": 2, "owner": int(k[4]), "px": int(k[0][0]), "py": int(k[0][1]),
			"flags": int(k[1]), "side_t": int(k[5]), "unblocked": int(k[6]),
			"phase": int(k[7]), "facing": int(k[8])}
		if int(k[2]) != 0:
			p["pass_ctx"] = {"bits": int(k[2]), "owner": int(k[4]), "has_job": int(k[3]) != 0,
				"job_building": 1 if int(k[3]) != 0 else -1, "job_shell": -1,
				"target_building": -1}
		if perturb == "no_pass_test":
			p.erase("pass_ctx")
		var face0 := int(p["facing"])
		m.counters(p)
		if perturb == "no_phase_step" and int(k[5]) == 0 and int(p["side_t"]) == 1:
			p["side_t"] = 0
		if perturb == "facing_late":
			p["facing"] = face0
		var mine := [int(p["flags"]) & 0xffffffff, int(p["facing"]) & 0x7ff,
			Mover._s16(int(p["side_t"])), int(p["unblocked"]) & 0xff]
		var want := [a[0], a[1] & 0x7ff, a[2], a[3]]
		if mine != want:
			bad.append([k.slice(0, 10), want, mine])
	return bad


# The crew's formation walk, piece by piece on a flat world.
func _crew_formation(t) -> void:
	var c = GameConstants.new()
	c.load_file()
	var b = Bl.new(c)
	if not b.has_data():
		t.skipped += 1
		print("  SKIP: no footprints.json")
		return
	var con = Construction.new(c, b.types)
	con._buildings = b
	var w := PopWorld.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, 64)
	var ppl = People.new()
	ppl._world = w
	con._people = ppl
	con._world = w
	var id: int = con.place(1, 40, 48, 0x400, 0, b, "obj145")
	var p: Dictionary = con.get_plan(id)
	# Off the x = 0x8000 line: FUN_00432da0 compares UNFOLDED s16 words, so
	# two points straddling it are far apart whatever their distance.
	var far := _crew_person(901, 6, 20)
	var near := _crew_person(902, 39, 46)
	con.join(id, far)
	con.join(id, near)
	t.eq(int(far.get("job", -1)), Construction.JOB_ARRIVE, "crew formation: the far joiner is on job 1")
	con._work(w, ppl, p)
	t.check(bool(far.get("crew_form", false)),
		"job 1's entry beyond 0x670 of the door point sets the formation bit (0x4957fc)")
	t.check(not bool(near.get("crew_form", false)),
		"...and within 0x670 it does not")
	t.check(FormationWalk.crew_capable(far), "FormationWalk takes a crew member on job 1 with the bit")
	var wp := FormationWalk.crew_waypoint(far)
	t.check(wp == Vector2i(far["ew_goal"]) or not (far.get("path", []) as Array).is_empty(),
		"his waypoint is his route's, or the goal with no route (+0x53)")
	# A member: Construction leaves his step to the formation.
	far["g_mem"] = true
	var at := Vector2i(int(far["px"]), int(far["py"]))
	con._mover_turn(far)
	t.check(Vector2i(int(far["px"]), int(far["py"])) == at,
		"a formation member is not stepped by Construction._mover_turn")
	far["g_mem"] = false
	con._mover_turn(far)
	t.check(Vector2i(int(far["px"]), int(far["py"])) != at, "...a non-member is")
	# The job tail clears the bit when a handler hands him another job.
	near["crew_form"] = true
	for _i in range(400):
		con._work(w, ppl, p)
		if int(near.get("job", 1)) != Construction.JOB_ARRIVE:
			break
	t.check(int(near.get("job", 1)) != Construction.JOB_ARRIVE and not near.has("crew_form"),
		"arrived, the job change clears the bit (0x495888)")
	# FormationWalk's re-aim and drop.
	var fw = FormationWalk.new(ppl)
	fw.speed_base = {2: 70}
	far["flags"] = Formations.FC_INSTANT_TURN
	var v: Dictionary = fw._view(far, true)
	v["f76"] = int(v["f76"]) | Formations.FORM_MEMBER
	far["g_mem"] = true
	Formations.steer(v, Vector2i(int(far["px"]) + 300, int(far["py"])))
	fw._flush(v)
	t.check((int(far["flags"]) & PersonMover.F_STEER) != 0,
		"a re-aimed member gets +0x0c |= 0x1000 (FUN_004e9e50) so the mover turns to his slot")
	var seed0 := int(ppl.seed)
	fw._walk_pose({"u": far, "spd": 0})
	var sp := int(far["speed"])
	t.check(int(ppl.seed) != seed0 and sp >= 70 and sp < 70 + (70 >> 2),
		"a drop re-rolls his speed with one game-RNG draw, base + rand %% (base >> 2) (FUN_004d4f40): %d" % sp)
	far["flags"] = Formations.FC_INSTANT_TURN
	fw._leave(far)
	t.check(far.has("px") and Vector2i(far["dest"]) == FormationWalk.crew_waypoint(far)
		and (int(far["flags"]) & PersonMover.F_STEER) != 0
		and (int(far["flags"]) & Formations.FC_INSTANT_TURN) != 0,
		"leaving, a crew walker keeps his engine position and instant turn and steers back at his waypoint")
	# He is drawn from `fanim` (no cell glide under him), so the drop must leave
	# him in the walk pose, not the stand pose an empty `fanim` draws.
	for load_wood in [0, 100]:
		far["carrying"] = load_wood
		fw._walk_pose({"u": far, "spd": 0})
		fw._leave(far)
		t.eq(String(far["fanim"]), "run_wood" if load_wood > 0 else "run",
			"...and walks on in the walk pose (carrying %d)" % load_wood)
	far["carrying"] = 0


func _crew_person(thing: int, gx: int, gy: int) -> Dictionary:
	return {"subtype": 2, "owner": 0, "gx": gx, "gy": gy, "thing": thing, "state": 10,
		"flags": 0, "flags2": 0, "flags3": 0, "phase": 0, "facing": 0, "speed": 0,
		"side_t": 0, "unblocked": 0, "blocked": 0, "hop": 0, "health": 100}


# 0x49568e..0x49569b: with the re-plan bit up the handler clears +0x10's pass
# bits before the job runs; job 2's entry sets bit 1, job 7's sets none.
func _crew_pass_bits(t) -> void:
	var c = GameConstants.new()
	c.load_file()
	var b = Bl.new(c)
	if not b.has_data():
		t.skipped += 1
		return
	var con = Construction.new(c, b.types)
	con._buildings = b
	var w := PopWorld.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, 64)
	var ppl = People.new()
	ppl._world = w
	con._people = ppl
	con._world = w
	var id: int = con.place(1, 40, 48, 0x400, 0, b, "obj145")
	var p: Dictionary = con.get_plan(id)
	var m := _crew_person(903, 39, 47)
	con.join(id, m)
	# Already on the free walk, as a hauler coming off job 2 is (go_free
	# would drop the bits on its own).
	m["wc_free"] = true
	m["px"] = 39 * 512 + 256
	m["py"] = 47 * 512 + 256
	m["job"] = Construction.JOB_BUILD
	m["job_step"] = 0
	m["rejob"] = true
	m["pass_ctx"] = {"bits": 1, "owner": 0, "has_job": true, "job_building": -1,
		"job_shell": -1, "target_building": -1}
	con._work(w, ppl, p)
	t.check(not m.has("pass_ctx"),
		"a job change clears the crew member's pass bits (0x49569b); job 7 sets none")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var fi := src.find("func _walker_pass_ctx(")
	var body := src.substr(fi, src.find("\nfunc ", fi + 10) - fi)
	t.check(body.find('u.get("pass_ctx")') >= 0 and body.find("PassThrough.BIT_OWN_OR_SHELL) != 0") >= 0,
		"Main._walker_pass_ctx gives a crew member bit 1 only when his job set it")
	var csrc := FileAccess.get_file_as_string("res://sim/Construction.gd")
	t.check(csrc.find('pc["job_shell"] = building_id') >= 0,
		"the shell's id reaches a crew member's stored pass bits when it is raised")


# The base move takes the plan's door cell, for every facing of a model whose
# door is off its site cell.
func _base_move_door(t) -> void:
	var c = GameConstants.new()
	c.load_file()
	var b = Bl.new(c)
	if not b.has_data():
		t.skipped += 1
		return
	var doors := {}
	var all_ok := true
	for facing in range(4):
		var con = Construction.new(c, b.types)
		con._buildings = b
		var sim = GameAISim.new()
		sim.construction = con
		sim.place_plan = func(pl: int, st: int, gx: int, gy: int, ang: int) -> int:
			return con.place(st, gx, gy, ang, pl, b, "obj119")
		var task := {"building": 4, "arg3": 0, "state": 2, "idx": 1}
		var site := Vector2i(40, 48)
		sim._construct_place(2, task, site, facing)
		var p: Dictionary = con.get_plan(int(task["plan"]))
		var want: Vector2i = con.door_cell(p)
		doors[want] = true
		if Vector2i(sim._base_cell(2)) != want:
			all_ok = false
			print("    base move facing %d: base %s, door cell %s" % [facing, str(sim._base_cell(2)), str(want)])
	t.check(all_ok, "the base move latches the placed plan's door cell (0x4c6f97 FUN_004b9fc0, 0x4c6fd0)")
	t.check(doors.size() > 1, "...which moves with the plan's facing (%d distinct door cells over 4 facings)" % doors.size())


func _plan_phase(t) -> void:
	var c = GameConstants.new()
	c.load_file()
	var b = Bl.new(c)
	if not b.has_data():
		t.skipped += 1
		return
	var con = Construction.new(c, b.types)
	var ids: Array = []
	for i in range(3):
		ids.append(con.place(1, 20 + 8 * i, 40, 0, i % 2, b, "obj145"))
	var starts: Array = []
	for id in ids:
		starts.append(int(con.get_plan(id)["p2e0"]))
	t.check(starts == [0, 1, 2], "plans of any owner take the type-9 counter in creation order: %s" % str(starts))
	var p: Dictionary = con.get_plan(ids[2])
	p["age"] = 14
	t.eq(Construction.plan_phase(p), 16, "+0x2e = start + thinks (2 + 14)")
	var counts := {Construction.JOB_IDLE: 1}
	t.check(Construction.site_census_runs(Construction.plan_phase(p), false, counts, 2),
		"...so this plan's census falls on age 14, not on a multiple of 16")
	p["age"] = 16
	t.check(not Construction.site_census_runs(Construction.plan_phase(p), false, counts, 2),
		"...and not on age 16")
	var src := FileAccess.get_file_as_string("res://sim/Construction.gd")
	t.check(src.find("site_census_runs(plan_phase(p)") >= 0
		and src.find("(plan_phase(p) & ALLOC_MASK) == 0 and not _repair_delay") >= 0
		and src.find("(plan_phase(p) & ABANDON_MASK) == 0") >= 0,
		"the census, build-phase and abandon gates read plan_phase (0x4b8616, 0x4b8cec, 0x4b8b27)")
