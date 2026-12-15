extends RefCounted
#
# THE NATIVE ROUTE CORE IS BYTE-IDENTICAL TO THE GDSCRIPT PLANNER
# (sim/NativeRoute.gd, native/src/route_core.cpp; native/README.md).
#
# Two planners over the same world - one GDScript (`native` null, the
# reference), one with the C++ core - must give, for every search, the same
# answer, route, flags, partial bit, steps, vehicle, trim, transitions, pull
# statistics, the same memo contents afterwards and the same failure cache.
# Three sources of searches:
#   1. synthetic worlds: islands, a strait, a seam-straddling island, a ridge,
#      walls, on foot and in vehicle mode (a stub fleet whose answers vary by
#      cell), memos on and off, persistent epoch and a terrain edit, a
#      pass-through context, every order type the trim reads;
#   2. RECORDED searches from real battle soaks (tests/data/route_searches/*.bin,
#      sim/RouteRecord.gd), replayed from their oracle tables: both planners
#      must reproduce the recorded GDScript outputs, with no probe the
#      recording did not see;
#   3. controls: the comparison must see a planted difference.
# Skipped (not failed) when the library is not built.
# run_tests.gd's test_native_route hands itself in as `t`.

const PopWorld = preload("res://sim/World.gd")
const RoutePlanner = preload("res://sim/RoutePlanner.gd")
const NativeRoute = preload("res://sim/NativeRoute.gd")
const RouteRecord = preload("res://sim/RouteRecord.gd")
const Reach = preload("res://tests/route_reach_tests.gd")
const RECORD_DIR := "res://tests/data/route_searches"


# A fleet whose answers depend on the cell, so the vehicle arms are exercised
# with more than one boat id and with refusals.
class Fleet:
	extends RefCounted
	func boat_count() -> int:
		return 2
	func any_boat_at(c: Vector2i) -> int:
		return 3 if (c.x + c.y) % 7 == 0 else 0
	func boat_for(_w, c: Vector2i) -> int:
		if (c.x * 3 + c.y) % 5 == 0:
			return 0
		return 3 if c.x < 64 else 4
	func may_berth(v: int, c: Vector2i) -> bool:
		return (c.x + c.y + v) % 3 != 0
	func may_enter(c: Vector2i, v: int) -> bool:
		return (c.x * c.y + v) % 11 != 0


static func _planner(w, walls: Dictionary, core, vehicles, memo := true) -> RoutePlanner:
	var p: RoutePlanner = Reach._planner(w, walls, false)
	p.memo_terrain = memo
	p.slope_ok = Reach._slope_fn(w)
	p.vehicles = vehicles
	p.epoch = int(w.alt_version) * 65536
	p.native = core
	return p


static func _out(p: RoutePlanner, r: int) -> Dictionary:
	var o := RouteRecord.outputs(p, r)
	o["mode_count"] = p._mode_count
	o["limit"] = p._limit
	o["los_vehicle"] = p._los_vehicle
	o["met"] = p._met_head_on
	o["cache"] = p.fail_cache.duplicate(true)
	return o


# Run `pairs` through both; the failure cache is driven as Main drives it
# (a failed plan stores the pair, a found one clears it, one age per search).
static func _compare(a: RoutePlanner, b: RoutePlanner, pairs: Array, opts := {}) -> Dictionary:
	var differ: Array = []
	var reached := 0
	var boats := 0
	var orders: Array = opts.get("orders", [-1])
	var i := 0
	for pr in pairs:
		var ot: int = orders[i % orders.size()]
		var av: bool = (i % 3) != 2
		i += 1
		var res: Array = []
		for p in [a, b]:
			p.order_type = ot
			p.pass_ctx = opts.get("ctx", {})
			var r: int = RoutePlanner.R_FAILED
			if not p.cache_hit(pr[0], pr[1]):
				r = p.find(pr[0], pr[1], av)
				if r == RoutePlanner.R_REACHED:
					p.cache_clear(pr[0], pr[1])
				else:
					p.cache_add(pr[0], pr[1])
			p.cache_age()
			res.append(_out(p, r))
		var md := RoutePlanner.memo_diff(a.memo_state_gd() if a.native == null else a.native.memo_state(),
			b.memo_state_gd() if b.native == null else b.native.memo_state())
		if res[0] != res[1] or md != "":
			differ.append([pr, res[0]["r"], res[1]["r"], md])
		if int(res[0]["r"]) == RoutePlanner.R_REACHED:
			reached += 1
			if (res[0]["route"] as PackedInt32Array).size() > 0:
				var rt: PackedInt32Array = res[0]["route"]
				for k in range(2, rt.size(), 3):
					if rt[k] == 1:
						boats += 1
						break
	return {"differ": differ, "reached": reached, "boats": boats}


static func _pairs(w, n: int, seed_v: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	var land: Array = []
	var sea: Array = []
	for y in range(PopWorld.SIZE):
		for x in range(PopWorld.SIZE):
			(land if w.is_walkable(x, y) else sea).append(Vector2i(x, y))
	var pairs: Array = [[Vector2i(24, 24) * 2, Vector2i(80, 30) * 2],
		[Vector2i(24, 24) * 2, Vector2i(56, 60) * 2],
		[Vector2i(122, 100) * 2, Vector2i(4, 104) * 2],
		[Vector2i(68, 40) * 2, Vector2i(86, 44) * 2],
		[Vector2i(40, 44) * 2, Vector2i(24, 24) * 2],
		[Vector2i(30, 60) * 2, Vector2i(84, 64) * 2]]
	for k in range(n):
		var a: Vector2i = land[rng.randi_range(0, land.size() - 1)] * 2
		var b: Vector2i
		if k % 9 == 0:
			b = sea[rng.randi_range(0, sea.size() - 1)] * 2
		else:
			b = land[rng.randi_range(0, land.size() - 1)] * 2
		if k % 4 == 0:
			b += Vector2i(1, 0)             # an odd half-cell
		pairs.append([a, b])
	return pairs


func run(t) -> void:
	print("\n[native route core: byte-identical to the GDScript planner]")
	if not NativeRoute.available():
		t.skipped += 1
		print("  SKIP: native library not built (%s) - native/README.md" % NativeRoute.load_note)
		return
	_synthetic(t)
	_oracle(t)
	_recorded(t)
	_controls(t)


func _synthetic(t) -> void:
	var w = Reach._world()
	var walls := {Vector2i(30, 30): true, Vector2i(31, 30): true, Vector2i(70, 40): true,
		Vector2i(44, 26): true, Vector2i(45, 26): true, Vector2i(46, 26): true}
	var pairs := _pairs(w, 50, 9091)
	var cases := [["on foot", null, true, {}], ["on foot, memos off", null, false, {}],
		["vehicle mode", Fleet.new(), true, {}], ["vehicle mode, memos off", Fleet.new(), false, {}],
		["pass-through context", null, true, {"owner": 0}],
		["vehicle mode + context", Fleet.new(), true, {"owner": 1}]]
	for c in cases:
		var g := _planner(w, walls, null, c[1], c[2])
		var n := _planner(w, walls, NativeRoute.make(), c[1], c[2])
		var opts := {"orders": [-1, 3, 0x16, 0x29], "ctx": c[3]}
		var cp: Array = pairs if c[2] else pairs.slice(0, 30)
		var r1 := _compare(g, n, cp, opts)
		t.eq(r1["differ"], [], "%s: native = GDScript on %d searches (%d reached, %d by boat)"
			% [c[0], cp.size(), r1["reached"], r1["boats"]])
		t.check(int(r1["reached"]) >= 10, "%s: ...over real routes (%d)" % [c[0], r1["reached"]])
		if c[1] != null:
			t.check(int(r1["boats"]) >= 1, "%s: ...including boat routes (%d)" % [c[0], r1["boats"]])
		# A second pass on warm memos (same epoch), then a terrain edit that moves
		# the epoch as Main does: still identical.
		var r2 := _compare(g, n, cp, opts)
		t.eq(r2["differ"], [], "%s: identical on warm memos" % c[0])
		var w2 = w
		for y in range(24, 66):
			w2.set_alt(52, y, 120)
		for x in range(22, 50):
			w2.set_alt(x, 45, 1000)
		g.epoch = int(w2.alt_version) * 65536
		n.epoch = g.epoch
		var r3 := _compare(g, n, cp, opts)
		t.eq(r3["differ"], [], "%s: identical after a terrain edit (%d reached)" % [c[0], r3["reached"]])
		# Unstamped (epoch -1, memos per search).
		g.epoch = -1
		n.epoch = -1
		var r4 := _compare(g, n, pairs.slice(0, 30), opts)
		t.eq(r4["differ"], [], "%s: identical with epoch -1" % c[0])
		w = Reach._world()
	# External line-of-sight queries through the planner's own probe.
	var g2 := _planner(w, walls, null, Fleet.new())
	var n2 := _planner(w, walls, NativeRoute.make(), Fleet.new())
	var bad := 0
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for k in range(200):
		var a := Vector2i(rng.randi_range(30, 200), rng.randi_range(30, 200))
		var b := a + Vector2i(rng.randi_range(-30, 30), rng.randi_range(-30, 30))
		var f := k % 2
		if g2.los(a.x, a.y, b.x, b.y, f) != n2.los(a.x, a.y, b.x, b.y, f):
			bad += 1
	t.eq(bad, 0, "los: native = GDScript on 200 sight lines, on foot and afloat")
	# The checked mode itself: every search run both ways, no mismatch.
	var c0 := RoutePlanner.native_mismatches
	var k0 := RoutePlanner.native_checks
	var chk := _planner(w, walls, NativeRoute.make(), Fleet.new())
	chk.native_check = true
	for pr in pairs.slice(0, 30):
		chk.find(pr[0], pr[1])
	t.check(RoutePlanner.native_checks - k0 >= 20 and RoutePlanner.native_mismatches == c0,
		"--route-native-check: %d checked searches, %d mismatches"
		% [RoutePlanner.native_checks - k0, RoutePlanner.native_mismatches - c0])


# The native ORACLE (RoutePlanner.native_oracle): its terrain passability,
# slope and class answers against World / RoutePlanner.terrain_passable /
# Main's slope_ok (Reach._slope_fn, verbatim) for EVERY half-cell and both
# masks on a rough world with NO_ENTRY cells; then a planner whose passable is
# Main's shape (terrain && marker test) against a native one on the oracle.
static func _rough_world() -> Object:
	var w = Reach._world()
	var rng := RandomNumberGenerator.new()
	rng.seed = 31337
	for k in range(900):
		var x := rng.randi_range(0, 127)
		var y := rng.randi_range(0, 127)
		w.set_alt(x, y, maxi(0, w.get_alt(x, y) + rng.randi_range(-260, 300)))
	for k in range(40):
		var x := rng.randi_range(20, 90)
		var y := rng.randi_range(20, 70)
		w.set_no_entry(x, y, true)
		for d in 4:
			if rng.randi_range(0, 1) == 1:
				w.no_entry_in_masks[(y * 2 + (d >> 1)) * 256 + x * 2 + (d & 1)] = 1
	return w


static func _markers(cells: Dictionary) -> PackedByteArray:
	var m := PackedByteArray()
	m.resize(PopWorld.CELLS)
	for c in cells:
		m[c.y * PopWorld.SIZE + c.x] = 1
	return m


func _oracle(t) -> void:
	var w = _rough_world()
	var core = NativeRoute.make()
	var none := _markers({})
	core.set_oracle(w.alt, w.no_entry_in_masks, int(w.no_entry_count), none)
	var slope := Reach._slope_fn(w)
	var bad_t := 0
	var bad_s := 0
	var bad_c := 0
	var npass := 0
	for hy in range(256):
		for hx in range(256):
			for lim in [RoutePlanner.SLOPE_STRICT, RoutePlanner.SLOPE_LOOSE]:
				var g := RoutePlanner.terrain_passable(w, hx, hy, lim)
				if g:
					npass += 1
				if g != bool(core.oracle_terrain_passable(hx, hy, lim)):
					bad_t += 1
				if bool(slope.call(hx, hy, lim)) != bool(core.oracle_slope(hx, hy, lim)):
					bad_s += 1
	for cy in range(128):
		for cx in range(128):
			if int(w.terrain_class_flags(cx, cy)) != int(core.oracle_class_flags(cx, cy)):
				bad_c += 1
	t.check(bad_t == 0 and npass > 20000 and npass < 2 * 65536 - 20000,
		"oracle: terrain_passable equal on all 131072 half-cell x mask cases (%d differ, %d pass)" % [bad_t, npass])
	t.eq(bad_s, 0, "oracle: Main's slope_ok equal on all 131072 cases, NO_ENTRY included")
	t.eq(bad_c, 0, "oracle: terrain class flags equal on all 16384 cells")
	# Planners: GDScript with Main's passable shape vs native on the oracle.
	var walls := {Vector2i(30, 30): true, Vector2i(31, 30): true, Vector2i(70, 40): true,
		Vector2i(44, 26): true, Vector2i(45, 26): true}
	var mk := _markers(walls)
	var asked := [0, 0]
	var main_pass := func(hx: int, hy: int, limit: int) -> bool:
		if not RoutePlanner.terrain_passable(w, hx, hy, limit):
			return false
		var c := Vector2i((hx >> 1) & 127, (hy >> 1) & 127)
		if walls.has(c):
			asked[0] += 1
			return false
		return true
	var pairs := _pairs(w, 40, 1212)
	for veh in [null, Fleet.new()]:
		var g := _planner(w, {}, null, veh)
		g.passable = main_pass
		var n := _planner(w, {}, NativeRoute.make(), veh)
		n.passable = func(hx: int, hy: int, limit: int) -> bool:
			asked[1] += 1
			return main_pass.call(hx, hy, limit)
		n.native_oracle = func() -> Array:
			return [w.alt, w.no_entry_in_masks, int(w.no_entry_count), mk]
		var a0: int = asked[1]
		var r := _compare(g, n, pairs, {"orders": [-1, 3]})
		var tag := "vehicle mode" if veh != null else "on foot"
		t.eq(r["differ"], [], "oracle %s: native on its own oracle = GDScript on %d searches (%d reached)"
			% [tag, pairs.size(), r["reached"]])
		t.check(int(asked[1]) > a0 and int(asked[1]) - a0 < 400,
			"oracle %s: ...the native core asked the GDScript passable only on marker cells (%d calls)"
			% [tag, int(asked[1]) - a0])
	# CONTROL: an oracle handed a stale marker set (one wall missing) disagrees.
	var g2 := _planner(w, {}, null, null)
	g2.passable = main_pass
	var n2 := _planner(w, {}, NativeRoute.make(), null)
	n2.passable = main_pass
	var mk2 := _markers({Vector2i(70, 40): true})
	n2.native_oracle = func() -> Array:
		return [w.alt, w.no_entry_in_masks, int(w.no_entry_count), mk2]
	var r2 := _compare(g2, n2, [[Vector2i(30, 34) * 2, Vector2i(30, 26) * 2],
		[Vector2i(44, 30) * 2, Vector2i(45, 22) * 2]] + pairs)
	t.check(not (r2["differ"] as Array).is_empty(), "oracle control: a stale marker set IS caught (%d differ)"
		% (r2["differ"] as Array).size())


func _recorded(t) -> void:
	var files: Array = []
	var d := DirAccess.open(RECORD_DIR)
	if d != null:
		for f in d.get_files():
			if f.ends_with(".bin"):
				files.append(RECORD_DIR + "/" + f)
	if files.is_empty():
		t.skipped += 1
		print("  SKIP: no recorded searches in " + RECORD_DIR)
		return
	files.sort()
	var total := 0
	var slow := 0
	for file in files:
		var recs := RouteRecord.load_records(file)
		var bad_g: Array = []
		var bad_n: Array = []
		var miss := 0
		var veh := 0
		var reached := 0
		for i in range(recs.size()):
			var rec: Dictionary = recs[i]
			var want: Dictionary = rec["out"]
			var og := RouteRecord.replay(rec, null)
			var on := RouteRecord.replay(rec, NativeRoute.make())
			miss += int(og["miss"]) + int(on["miss"])
			var mg: Dictionary = og["memo"]
			var mn: Dictionary = on["memo"]
			for o in [og, on]:
				o.erase("miss")
				o.erase("memo")
			if og != want:
				bad_g.append(i)
			if on != want or RoutePlanner.memo_diff(mg, mn) != "":
				bad_n.append(i)
			if bool(rec["has_vehicles"]) and int((rec["tables"] as Dictionary)["boat_count"]) > 0:
				veh += 1
			if int(want["r"]) == RoutePlanner.R_REACHED:
				reached += 1
			if int(rec["live_us"]) >= 20000:
				slow += 1
		total += recs.size()
		var name: String = file.get_file()
		t.eq(bad_g, [], "%s: the GDScript replay reproduces all %d recorded searches" % [name, recs.size()])
		t.eq(bad_n, [], "%s: the native core reproduces them byte for byte, memos included (%d reached, %d vehicle mode)"
			% [name, reached, veh])
		t.eq(miss, 0, "%s: no replay asked an oracle the recording did not" % name)
	t.check(total >= 100 and slow >= 20,
		"recorded searches: %d in all, %d of them slow (>= 20 ms) in the live game" % [total, slow])


func _controls(t) -> void:
	# The comparison can fail: a native planner whose world has a ford the
	# GDScript planner's lacks must disagree somewhere.
	var w = Reach._world()
	var g := _planner(w, {}, null, null)
	var n: RoutePlanner = Reach._planner(w, {}, false, true)
	n.slope_ok = Reach._slope_fn(w)
	n.epoch = g.epoch
	n.native = NativeRoute.make()
	var pairs := [[Vector2i(122, 100) * 2, Vector2i(122, 87) * 2],
		[Vector2i(122, 100) * 2, Vector2i(123, 84) * 2]]
	var r := _compare(g, n, pairs)
	t.check(not (r["differ"] as Array).is_empty(), "control: a planted world difference IS caught")
	# A recorded search with one oracle answer flipped must stop matching.
	var files := DirAccess.get_files_at(RECORD_DIR) if DirAccess.dir_exists_absolute(RECORD_DIR) else PackedStringArray()
	for f in files:
		if not f.ends_with(".bin"):
			continue
		var recs := RouteRecord.load_records(RECORD_DIR + "/" + f)
		for rec in recs:
			if int(rec["out"]["r"]) != RoutePlanner.R_REACHED:
				continue
			var pt: Dictionary = rec["tables"]["pass"]
			var flipped := 0
			for key in pt.keys():
				if bool(pt[key]):
					pt[key] = false
					flipped += 1
			var on := RouteRecord.replay(rec, NativeRoute.make())
			t.check(on["route"] != rec["out"]["route"] or on["r"] != rec["out"]["r"],
				"control: a recorded search with its %d passable answers flipped no longer matches" % flipped)
			return
