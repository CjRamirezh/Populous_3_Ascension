extends RefCounted
#
# The route probe's residuals in the live wiring (Main._plan_route_ex_inner,
# docs/engine/pathfinding.md "The route probe"): the AIRSHIP ARMS on a probe
# walk (a computer walker with a parked airship near his start boards it;
# the ordinary plan failing, one 4..20 cells off), the two per-person bits
# that turn them off (P+0x10 & 8, P+0x14 & 0x2000), the human's closed gate,
# and the last-waypoint airship finder FUN_004664c0 (Vehicles.airship_for).
# run_tests.gd's test_route_probe_walk hands itself in as `t`.

const MainScript = preload("res://Main.gd")
const PopWorld = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const Vehicles = preload("res://sim/Vehicles.gd")
const CantGetThere = preload("res://sim/CantGetThere.gd")
const Person = preload("res://sim/Person.gd")
const RP = preload("res://sim/RouteProbe.gd")


func _rig(island := false) -> Object:
	var m = MainScript.new()
	var w = PopWorld.new()
	for y in range(PopWorld.SIZE):
		for x in range(PopWorld.SIZE):
			var a := 200
			# A moat round (60..63, 40..43): the far side of it is unreachable
			# on foot.
			if island and (x >= 56 and x <= 67 and y >= 36 and y <= 47) \
					and not (x >= 60 and x <= 63 and y >= 40 and y <= 43):
				a = 0
			w.alt[w.idx(x, y)] = a
	m.world = w
	m.people = People.new()
	m.vehicles = Vehicles.new()
	m.vehicles.world = w
	m.vehicles.people = m.people
	m.vehicles.is_computer = func(o: int) -> bool: return o != 0
	m.cgt = CantGetThere.new()
	m.cgt.is_computer = func(p) -> bool: return int(p.get("owner", 0)) != 0
	m.planner = m._make_planner()
	m.planner.world = w
	m.planner.vehicles = m.vehicles
	return m


func run(t) -> void:
	print("\n[route probe residuals: airship arms on the walk, the two vehicle bits]")
	var m = _rig()
	var V: Dictionary = m.vehicles.create(3, 1, 22 * 512 + 256, 20 * 512 + 256, false)
	var vc := Vector2i(22, 20)
	var p: Dictionary = m.people.spawn(Person.M_PERSON_BRAVE, 1, 20, 20)
	var pr: Dictionary = m._plan_route_ex(Vector2i(20, 20), Vector2i(40, 20), p, 0, true)
	t.check(bool(pr.get("to_vehicle", false)), "arm 1: a computer walker 20 cells out boards the airship 2 cells off")
	t.check(not (pr["cells"] as Array).is_empty() and (pr["cells"] as Array).back() == vc,
		"arm 1: the route ends on the airship's cell %s (%s)" % [str(vc), str(pr["cells"])])
	t.eq(m.vehicles.airship_for(p, vc), int(V["id"]), "FUN_004664c0: the airship on that cell is boardable")
	t.eq(m.vehicles.boat_for(p, vc), 0, "FUN_004663c0 does not answer an airship")
	# Too short a walk (<= 5 cells): no arm.
	m.planner.fail_cache.clear()
	pr = m._plan_route_ex(Vector2i(20, 20), Vector2i(24, 20), p, 0, true)
	t.check(not bool(pr.get("to_vehicle", false)), "a pair within 5 cells plans on foot")
	# The two per-person bits close the gate.
	p["flags2"] = RP.F_NEAR
	pr = m._plan_route_ex(Vector2i(20, 20), Vector2i(40, 20), p, 0, true)
	t.check(not bool(pr.get("to_vehicle", false)), "P+0x10 & 8 (a guard / patrol): no airship")
	p["flags2"] = 0
	RP.set_no_vehicles(p)
	pr = m._plan_route_ex(Vector2i(20, 20), Vector2i(40, 20), p, 0, true)
	t.check(not bool(pr.get("to_vehicle", false)), "P+0x14 & 0x2000 (DONT_USE_BOATS): no airship")
	RP.clear_no_vehicles(p)
	t.check(not p.has("f14"), "clear_no_vehicles leaves no stale key")
	# The human (Auto Use Vehicles off): no arm, and the airship is still his
	# to board by order.
	var h: Dictionary = m.people.spawn(Person.M_PERSON_BRAVE, 0, 20, 21)
	pr = m._plan_route_ex(Vector2i(20, 21), Vector2i(40, 21), h, 0, true)
	t.check(not bool(pr.get("to_vehicle", false)), "the human's gate is closed: he walks")
	# A non-probe walk (ours, `cached` false) never takes an arm.
	pr = m._plan_route_ex(Vector2i(20, 20), Vector2i(40, 20), p, 0, false)
	t.check(not bool(pr.get("to_vehicle", false)), "a non-probe walk never takes an arm")
	m.free()
	# Arm 2: the destination is on an island no foot route reaches; an airship
	# 6 cells off the start is taken instead.
	var m2 = _rig(true)
	var V2: Dictionary = m2.vehicles.create(3, 1, 26 * 512 + 256, 20 * 512 + 256, false)
	var p2: Dictionary = m2.people.spawn(Person.M_PERSON_BRAVE, 1, 20, 20)
	var pr2: Dictionary = m2._plan_route_ex(Vector2i(20, 20), Vector2i(61, 41), p2, 0, true)
	t.check(bool(pr2.get("to_vehicle", false)) and not bool(pr2.get("failed", true)),
		"arm 2: the island is unreachable on foot, the airship 6 cells off is taken (%s)" % str(pr2))
	t.check(not m2.planner.cache_hit(Vector2i(40, 40), Vector2i(122, 82)),
		"arm 2 won: the pair is not written to the failure cache")
	# The same with the airship claimed by its computer player's AI: refused.
	V2["ai_claim"] = 3
	m2.planner.fail_cache.clear()
	pr2 = m2._plan_route_ex(Vector2i(20, 20), Vector2i(61, 41), p2, 0, true)
	t.check(bool(pr2.get("failed", false)) and not bool(pr2.get("to_vehicle", false)),
		"an airship the AI has claimed is not offered (FUN_004f2490)")
	t.check(m2.planner.cache_hit(Vector2i(40, 40), Vector2i(122, 82)),
		"...and the failure is cached")
	m2.free()
