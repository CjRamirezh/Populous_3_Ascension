extends RefCounted
#
# The route planner's on-foot reachability early-out (sim/RoutePlanner.gd,
# `reach_shortcut`; docs/battle_soak.md row 4) held EQUAL to the full search.
# The early-out may only answer R_FAILED where the search would have failed
# anyway, so two planners over the same world - one with it, one without - must
# give the same answer and the same route for every pair, reachable or not. A
# control proves the comparison can see a disagreement: break the premise the
# proof rests on (`passable` implies World.is_walkable) with a ford across the
# strait, and the two planners must part company.
# run_tests.gd's test_route_reach hands itself in as `t`.

const PopWorld = preload("res://sim/World.gd")
const RoutePlanner = preload("res://sim/RoutePlanner.gd")


# Two islands with a strait, a third across the x seam, a ridge too steep for
# the strict slope mask, a lagoon inside the big island and a few "footprint"
# walls - every reason a search can fail, plus plain disconnection.
static func _world() -> Object:
	var w = PopWorld.new()
	for y in range(PopWorld.SIZE):
		for x in range(PopWorld.SIZE):
			w.set_alt(x, y, 0)
	for y in range(20, 70):
		for x in range(20, 60):
			w.set_alt(x, y, 120)
	for y in range(38, 50):                 # the lagoon
		for x in range(34, 46):
			w.set_alt(x, y, 0)
	for y in range(24, 66):                 # the ridge
		w.set_alt(52, y, 900)
	for y in range(20, 70):                 # island B, across a 6-cell strait
		for x in range(66, 90):
			w.set_alt(x, y, 150)
	for y in range(24, 66):                 # a terrace on B: relief 300, which
		for x in range(74, 79):             # the loose slope mask passes and the
			w.set_alt(x, y, 450)            # strict one refuses
	for y in range(90, 110):                # island C straddles x = 127 / 0
		for x in range(118, 138):
			w.set_alt(x & 127, y, 200)
	return w


static func _planner(w: Object, walls: Dictionary, shortcut: bool, ford := false) -> Object:
	var rp = RoutePlanner.new()
	rp.world = w
	rp.reach_shortcut = shortcut
	rp.epoch = 1
	rp.passable = func(hx: int, hy: int, limit: int) -> bool:
		var cx := (hx >> 1) & (PopWorld.SIZE - 1)
		var cy := (hy >> 1) & (PopWorld.SIZE - 1)
		if ford and cy >= 86 and cy <= 89 and cx >= 120 and cx <= 126:
			return true                     # the control's ford: NOT is_walkable
		if walls.has(Vector2i(hx >> 1, hy >> 1)):
			return false
		return RoutePlanner.terrain_passable(w, hx, hy, limit)
	return rp


func run(t) -> void:
	print("\n[route planner: the on-foot reachability early-out equals the full search]")
	var w = _world()
	var walls := {Vector2i(30, 30): true, Vector2i(31, 30): true, Vector2i(70, 40): true}
	var fast = _planner(w, walls, true)
	var full = _planner(w, walls, false)
	var rng := RandomNumberGenerator.new()
	rng.seed = 404
	var pairs: Array = []
	# Hand-picked: same island, across the strait both ways, across the seam,
	# onto the ridge, onto the sea, from the sea, and a wall cell as the goal.
	for c in [[Vector2i(24, 24), Vector2i(56, 60)], [Vector2i(24, 24), Vector2i(80, 30)],
			[Vector2i(80, 30), Vector2i(24, 24)], [Vector2i(122, 100), Vector2i(4, 104)],
			[Vector2i(24, 24), Vector2i(52, 40)], [Vector2i(24, 24), Vector2i(40, 44)],
			[Vector2i(40, 44), Vector2i(24, 24)], [Vector2i(24, 24), Vector2i(30, 30)],
			[Vector2i(70, 30), Vector2i(4, 100)], [Vector2i(60, 30), Vector2i(24, 24)],
			[Vector2i(60, 30), Vector2i(80, 30)]]:
		pairs.append([c[0] * 2, c[1] * 2])
	# Random: mostly cell-centred half-cells (what every walk asks), some odd;
	# starts on land, goals mostly on land (the sea is an easy "no").
	var land: Array = []
	for y in range(PopWorld.SIZE):
		for x in range(PopWorld.SIZE):
			if w.is_walkable(x, y):
				land.append(Vector2i(x, y))
	for i in range(110):
		var a: Vector2i = land[rng.randi_range(0, land.size() - 1)] * 2 \
			+ Vector2i(rng.randi_range(0, 1), rng.randi_range(0, 1))
		var b := Vector2i(rng.randi_range(0, 255), rng.randi_range(0, 255))
		if i % 4 != 0:
			b = land[rng.randi_range(0, land.size() - 1)] * 2 \
				+ Vector2i(rng.randi_range(0, 1), rng.randi_range(0, 1))
		if i % 3 != 0:
			a = Vector2i(a.x & 0xfe, a.y & 0xfe)
			b = Vector2i(b.x & 0xfe, b.y & 0xfe)
		pairs.append([a, b])
	var differ: Array = []
	var reached := 0
	var failed := 0
	var short_failed_full := 0
	var us_fast := 0
	var us_full := 0
	for pr in pairs:
		var sc0: int = fast.shortcut_count
		var t0 := Time.get_ticks_usec()
		var rf: int = fast.find(pr[0], pr[1])
		var t1 := Time.get_ticks_usec()
		var rs: int = full.find(pr[0], pr[1])
		var t2 := Time.get_ticks_usec()
		us_fast += t1 - t0
		us_full += t2 - t1
		if rf != rs or (rs == RoutePlanner.R_REACHED and fast.route != full.route):
			differ.append([pr, rf, rs])
		if rs == RoutePlanner.R_REACHED:
			reached += 1
		else:
			failed += 1
		if fast.shortcut_count != sc0 and rs != RoutePlanner.R_REACHED:
			short_failed_full += 1
	t.eq(differ, [], "with and without the early-out: the same code and route for all %d pairs"
		% pairs.size())
	t.check(reached >= 20 and failed >= 20,
		"...over both kinds of pair (%d reached, %d failed)" % [reached, failed])
	t.check(fast.shortcut_count >= 15,
		"the early-out actually answered (%d of the %d failures)" % [fast.shortcut_count, failed])
	t.eq(short_failed_full, fast.shortcut_count,
		"every pair it answered is one the full search fails")
	# A start OFF the walkable set (the sea cell just east of island A): its
	# first step west lands in cell 59, so the search can leave it - the
	# early-out must ask the components of from's NEIGHBOURS, not its own.
	t.check(not w.is_walkable(60, 30), "(the start (60,30) is not walkable)")
	t.eq(full.find(Vector2i(120, 60), Vector2i(48, 48)), RoutePlanner.R_REACHED,
		"a search from the unwalkable start does leave it")
	t.eq(fast.find(Vector2i(120, 60), Vector2i(48, 48)), RoutePlanner.R_REACHED,
		"...and the early-out lets it")
	t.eq(full.shortcut_count, 0, "a planner without reach_shortcut never takes it")
	t.eq(fast.find_count, full.find_count, "an early-out still counts as a search (find_count)")
	print("  early-out: %d of %d failures, %.1f ms vs %.1f ms for the whole set"
		% [fast.shortcut_count, failed, us_fast / 1000.0, us_full / 1000.0])

	# The labels follow the land: a bridge over the strait makes the pair
	# reachable, and both planners must say so (stale labels would refuse it).
	var a := Vector2i(24, 24) * 2
	var b := Vector2i(80, 30) * 2
	t.eq(fast.find(a, b), RoutePlanner.R_FAILED, "before the bridge: no way across the strait")
	for x in range(58, 68):
		for y in range(28, 33):
			w.set_alt(x, y, 120)
	fast.epoch = 2
	full.epoch = 2
	var rb_fast: int = fast.find(a, b)
	var rb_full: int = full.find(a, b)
	t.eq(rb_full, RoutePlanner.R_REACHED, "after it the full search walks across")
	t.eq(rb_fast, rb_full, "...and so does the early-out planner (labels rebuilt on land_version)")
	t.eq(fast.route, full.route, "...by the same route")

	# CONTROL: break the premise - a ford the passable test allows but
	# World.is_walkable does not, joining island C to the sea row north of it.
	# Now the early-out WRONGLY refuses a route the search finds, and the same
	# comparison has to see it.
	var cf = _planner(w, walls, true, true)
	var cs = _planner(w, walls, false, true)
	var src := Vector2i(122, 100) * 2
	var dst := Vector2i(122, 87) * 2            # on the ford, which is sea
	var c_fast: int = cf.find(src, dst)
	var c_full: int = cs.find(src, dst)
	t.eq(c_full, RoutePlanner.R_REACHED, "control: the full search walks onto the ford")
	t.check(c_fast != c_full,
		"control: with its premise broken the early-out disagrees (%d vs %d) - the comparison can fail"
		% [c_fast, c_full])


# =============================================================================
# The probe memos (RoutePlanner `memo_terrain`): a memoised planner against
# one that asks the callables every probe, in VEHICLE mode (boats alive, so
# `slope_ok` and the class flags are consulted) and on foot, across a terrain
# edit that moves `epoch` as Main does. Control: a memo whose epoch is NOT
# moved after the edit must be caught giving a stale answer.
# =============================================================================

class BoatStub:
	extends RefCounted
	func boat_count() -> int:
		return 1
	func any_boat_at(_c) -> int:
		return 0
	func boat_for(_w, _c) -> int:
		return 7
	func may_berth(_v, _c) -> bool:
		return true
	func may_enter(_c, _v) -> bool:
		return true


static func _slope_fn(w: Object) -> Callable:
	# Main's slope_ok, verbatim in effect.
	return func(hx: int, hy: int, limit: int) -> bool:
		var cx := (hx >> 1) & (PopWorld.SIZE - 1)
		var cy := (hy >> 1) & (PopWorld.SIZE - 1)
		if w.no_entry_masked_half(hx, hy):
			return false
		var a0: int = w.get_alt(cx, cy)
		var lo := a0
		var hi := a0
		for d in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
			var a: int = w.get_alt(cx + d.x, cy + d.y)
			lo = mini(lo, a)
			hi = maxi(hi, a)
		return hi - lo <= limit


static func _vplanner(w: Object, memo: bool, boats: bool) -> Object:
	var rp = _planner(w, {}, false)
	rp.memo_terrain = memo
	rp.slope_ok = _slope_fn(w)
	if boats:
		rp.vehicles = BoatStub.new()
	rp.epoch = int(w.alt_version) * 65536
	return rp


static func _run_pairs(a: Object, b: Object, pairs: Array) -> Dictionary:
	var differ: Array = []
	var reached := 0
	var boat_routes := 0
	for pr in pairs:
		var ra: int = a.find(pr[0], pr[1])
		var rb: int = b.find(pr[0], pr[1])
		if ra != rb or a.route != b.route or a.route_flag != b.route_flag:
			differ.append([pr, ra, rb])
		if rb == RoutePlanner.R_REACHED:
			reached += 1
			if b.route_flag.has(1):
				boat_routes += 1
	return {"differ": differ, "reached": reached, "boats": boat_routes}


func run_memo(t) -> void:
	print("\n[route planner: the packed probe memos equal asking every probe]")
	var w = _world()
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var land: Array = []
	for y in range(PopWorld.SIZE):
		for x in range(PopWorld.SIZE):
			if w.is_walkable(x, y):
				land.append(Vector2i(x, y))
	var pairs: Array = [[Vector2i(68, 40) * 2, Vector2i(86, 44) * 2],
		[Vector2i(24, 24) * 2, Vector2i(80, 30) * 2],
		[Vector2i(24, 24) * 2, Vector2i(56, 60) * 2], [Vector2i(30, 60) * 2, Vector2i(84, 64) * 2]]
	for i in range(40):
		pairs.append([land[rng.randi_range(0, land.size() - 1)] * 2,
			land[rng.randi_range(0, land.size() - 1)] * 2])
	for boats in [true, false]:
		var m = _vplanner(w, true, boats)
		var f = _vplanner(w, false, boats)
		var r1 := _run_pairs(m, f, pairs)
		var tag := "vehicle mode" if boats else "on foot"
		t.eq(r1["differ"], [], "%s: memoised and unmemoised plan alike (%d pairs, %d reached, %d by boat)"
			% [tag, pairs.size(), r1["reached"], r1["boats"]])
		t.check(int(r1["reached"]) >= 10, "%s: ...over real routes (%d)" % [tag, r1["reached"]])
		if boats:
			t.check(int(r1["boats"]) >= 1, "vehicle mode: ...including boat routes (%d)" % r1["boats"])
		# Edit the ground under the routes (cut the ridge, raise a wall) and
		# move the epoch as Main does: still alike.
		var w2 = w
		for y in range(24, 66):
			w2.set_alt(52, y, 120)
		for x in range(22, 50):
			w2.set_alt(x, 45, 1000)
		m.epoch = int(w2.alt_version) * 65536
		f.epoch = m.epoch
		var r2 := _run_pairs(m, f, pairs)
		t.eq(r2["differ"], [], "%s: alike after a terrain edit (%d reached)" % [tag, r2["reached"]])
		# CONTROL: the same edit undone with the memo's epoch held still -
		# the memo now answers for ground that is gone, and the comparison
		# must see it (or it could never have seen a real staleness).
		var stale = _vplanner(w2, true, boats)
		var fresh = _vplanner(w2, false, boats)
		_run_pairs(stale, fresh, pairs)          # fill the memo on this ground
		for x in range(22, 50):
			w2.set_alt(x, 45, 120)
		fresh.epoch = int(w2.alt_version) * 65536
		var r3 := _run_pairs(stale, fresh, pairs)
		t.check(not (r3["differ"] as Array).is_empty(),
			"%s control: a memo held past an edit IS caught (%d pairs differ)"
			% [tag, (r3["differ"] as Array).size()])
		# restore the world for the next mode
		w = _world()
		pairs = pairs
