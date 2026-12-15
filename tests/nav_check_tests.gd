extends RefCounted
#
# NAV_CHECK's route query against the exe (docs/engine/decodes/nav_check.md):
# gamedata/oracle/nav_route.json runs FUN_004f5d30 (the destination nudge) and
# FUN_004f2c70 (free person -> endpoint fix-up -> failure cache -> the whole
# planner FUN_00420840) in Unicorn over staged 128x128 worlds. Here the same
# worlds are loaded into a World, the same 3x3 buildings stamped as marker
# cells, and AINav.nudge / AINav.route_query run with the decoded RoutePlanner
# behind them - the code NAV_CHECK runs in play (Main._ai_nav_route), not a
# restatement of it. run_tests.gd's test_nav_check hands itself in as `t`.

const PopWorld = preload("res://sim/World.gd")
const AINav = preload("res://sim/AINav.gd")
const RoutePlanner = preload("res://sim/RoutePlanner.gd")
const GameAISim = preload("res://sim/GameAISim.gd")


func run(t) -> void:
	print("\n[NAV_CHECK: the route query FUN_004f2c70 against the exe]")
	_run_fixture(t, "nav_route", 100)
	# Level 22: the walk to the level's airship on its mound (nav_check.md §7)
	# and packed buildings for the fix-up's door rules.
	var l22: Dictionary = _run_fixture(t, "nav_route_l22", 10)
	if not l22.is_empty():
		# The airship's cell (90,28) from the blue shaman's start island and
		# from yellow's land: the exe refuses; from the mound's slopes: found.
		var want := {Vector2i(117, 12): 0, Vector2i(73, 52): 0, Vector2i(80, 40): 0,
			Vector2i(89, 32): 1, Vector2i(88, 30): 1}
		var seen := 0
		for c in l22["cases"]:
			var f := AINav.cell_of_word(int(c[2]))
			if AINav.cell_of_word(int(c[3])) == Vector2i(90, 28) and want.has(f):
				seen += 1
				t.eq(int(c[7]), int(want[f]), "nav_route_l22: the exe's walk %s -> the airship (90,28)" % str(f))
		t.eq(seen, 10, "nav_route_l22: the ten airship walks are in the fixture")


func _run_fixture(t, name: String, min_routes: int) -> Dictionary:
	var doc: Dictionary = t._oracle(name)
	if doc.is_empty():
		return doc
	var worlds: Array = []
	for m in doc["maps"]:
		var w = PopWorld.new()
		var raw: PackedByteArray = String(m["alts"]).hex_decode()
		for i in range(PopWorld.CELLS):
			w.alt[i] = raw.decode_s16(2 * i)
		w.land_version += 1
		w.alt_version += 1
		worlds.append(w)
	var bad: Array = []
	var bad_nudge := 0
	var flood_disagree := 0
	var stats := {}
	var bad_route: Array = []
	var routes := 0
	for c in doc["cases"]:
		var r := _ours(worlds[int(c[0])], c)
		if r[0] != int(c[6]):
			bad_nudge += 1
		if r[1] != int(c[7]) or r[0] != int(c[6]):
			bad.append([c.slice(0, 6), [int(c[6]), int(c[7])], r.slice(0, 3)])
		elif int(c[7]) == 1 and c.size() > 8:
			# The planner's finished route, waypoint for waypoint (pulled and
			# compacted, the driver's 0x650944): a stronger witness than the
			# verdict, which a wrong walker can still reach.
			routes += 1
			var want: Array = []
			for q in c[8]:
				want.append([int(q[0]), int(q[1]), int(q[2])])
			if str(want) != str(r[3]):
				bad_route.append([c.slice(0, 6), want, r[3]])
		var key := "%s %d" % [String(doc["maps"][int(c[0])]["name"]), int(c[7])]
		stats[key] = int(stats.get(key, 0)) + 1
		if int(c[7]) >= 0 and int(c[7]) != r[2]:
			flood_disagree += 1
	print("  %s answers by world: " % name, stats)
	t.eq(bad_nudge, 0, "%s: the nudged destination word matches FUN_004f5d30 in every case" % name)
	t._oracle_verdict(name, doc, bad)
	for b in bad_route.slice(0, 3):
		printerr("    %s route %s: engine %s, ours %s" % [name, str(b[0]), str(b[1]), str(b[2])])
	t.check(routes > min_routes and bad_route.is_empty(),
		"%s: %d of %d found routes differ from the engine's, waypoint for waypoint"
		% [name, bad_route.size(), routes])
	# The point of the decode: the engine's planner is NOT land connectivity.
	# Some staged pairs on one landmass get 0 (the budgeted wall-follower, a
	# fenced building) - which the old flood-fill NAV_CHECK answered 1.
	if name == "nav_route":
		t.check(flood_disagree > 0,
			"nav_route: the exe answers 0 for %d pairs land connectivity calls joined" % flood_disagree)
	return doc


# One case: [nudged word, our route_query answer, flood-fill answer (1/0)].
func _ours(w, c: Array) -> Array:
	var bl: Dictionary = {}
	var doors: Dictionary = {}
	var k := 0
	for b in c[1]:
		var id := 100 + k
		k += 1
		doors[id] = Vector2i(int(b[2]) * 512 + 256, int(b[3]) * 512 + 256)
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				bl[Vector2i(PopWorld.wrapc(int(b[0]) + dx), PopWorld.wrapc(int(b[1]) + dy))] = id
	var mk := func(x: int, y: int) -> int:
		return int(bl.get(Vector2i(PopWorld.wrapc(x), PopWorld.wrapc(y)), -1))
	var blocked := func(cc: Vector2i) -> bool:
		return AINav.stand_code(w, mk, cc) != 0
	var tw: int = AINav.nudge(int(c[3]), blocked, GameAISim.spiral_off)
	var pl = RoutePlanner.new()
	pl.passable = func(hx: int, hy: int, limit: int) -> bool:
		return RoutePlanner.terrain_passable(w, hx, hy, limit) \
			and int(mk.call(hx >> 1, hy >> 1)) < 0
	var door := func(id: int) -> Vector2i:
		return doors[id]
	var computer := int(c[5]) != 0
	var plan := func(h0: Vector2i, h1: Vector2i) -> bool:
		return int(pl.find(h0, h1, computer, false, 0)) == RoutePlanner.R_REACHED
	var r: int = AINav.route_query(w, int(c[4]) != 0, int(c[2]), tw, mk, door, plan)
	var nav = AINav.new()
	var a := AINav.cell_of_word(int(c[2]))
	var b2 := AINav.cell_of_word(tw)
	var route: Array = []
	if r == 1:
		for i in range(pl.route.size()):
			var q: Vector2i = pl.route[i]
			route.append([q.x, q.y, int(pl.route_flag[i]) if i < pl.route_flag.size() else 0])
	return [tw, r, 1 if nav.reachable(w, a.x, a.y, b2.x, b2.y) else 0, route]
