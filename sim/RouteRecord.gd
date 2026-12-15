extends RefCounted
# RECORDED ROUTE SEARCHES, for holding the native core (sim/NativeRoute.gd) to
# the GDScript planner on searches a real game made (tests/native_route_tests.gd).
#
# A search is a pure function of its arguments, the planner's flags and the
# answers of the oracles it consults: `passable`, `slope_ok`,
# world.terrain_class_flags and the vehicle queries. Recording (harness
# `--route-record <file>`) re-runs a real search COLD (a fresh GDScript planner,
# epoch -1, no reach early-out, so every probe the search makes reaches an
# oracle) through proxies that store each answer, and keeps the answers with
# the outputs. Replay serves the same answers from the tables, so a GDScript
# planner and a native one can be run over a recorded search with no world, and
# both must reproduce the recorded outputs exactly. A probe the recording never
# saw counts as a miss, which a test treats as a failure (the replay took a path
# the recorded search did not).
#
# Recording is OURS and harness-only; it never changes the run it records (the
# cold re-run uses its own planner and asks only pure queries).

const RoutePlanner = preload("res://sim/RoutePlanner.gd")


class Tables:
	extends RefCounted
	var pass_t := {}
	var slope_t := {}
	var cls_t := {}
	var any_boat_t := {}
	var boat_for_t := {}
	var berth_t := {}
	var enter_t := {}
	var boat_count := 0
	var miss := 0

	func to_dict() -> Dictionary:
		return {"pass": pass_t, "slope": slope_t, "cls": cls_t, "any_boat": any_boat_t,
			"boat_for": boat_for_t, "berth": berth_t, "enter": enter_t,
			"boat_count": boat_count}

	static func from_dict(d: Dictionary) -> Tables:
		var t := Tables.new()
		t.pass_t = d["pass"]
		t.slope_t = d["slope"]
		t.cls_t = d["cls"]
		t.any_boat_t = d["any_boat"]
		t.boat_for_t = d["boat_for"]
		t.berth_t = d["berth"]
		t.enter_t = d["enter"]
		t.boat_count = int(d["boat_count"])
		return t

	func served(tab: Dictionary, key: int, dflt):
		if tab.has(key):
			return tab[key]
		miss += 1
		return dflt


static func _ck(c: Vector2i) -> int:
	return (c.y & 127) * 128 + (c.x & 127)


class RecWorld:
	extends RefCounted
	var real = null                   # null = replay
	var t: Tables
	var no_entry_count := 0

	func terrain_class_flags(x: int, y: int) -> int:
		var k := (y & 127) * 128 + (x & 127)
		if real == null:
			return int(t.served(t.cls_t, k, 0))
		var v := int(real.terrain_class_flags(x, y))
		t.cls_t[k] = v
		return v


class RecVehicles:
	extends RefCounted
	var real = null
	var t: Tables

	func boat_count() -> int:
		if real == null:
			return t.boat_count
		t.boat_count = int(real.boat_count())
		return t.boat_count

	func any_boat_at(c: Vector2i) -> int:
		var k := (c.y & 127) * 128 + (c.x & 127)
		if real == null:
			return int(t.served(t.any_boat_t, k, 0))
		var v := int(real.any_boat_at(c))
		t.any_boat_t[k] = v
		return v

	func boat_for(w, c: Vector2i) -> int:
		var k := (c.y & 127) * 128 + (c.x & 127)
		if real == null:
			return int(t.served(t.boat_for_t, k, 0))
		var v := int(real.boat_for(w, c))
		t.boat_for_t[k] = v
		return v

	func may_berth(vid: int, c: Vector2i) -> bool:
		var k := vid * 16384 + (c.y & 127) * 128 + (c.x & 127)
		if real == null:
			return bool(t.served(t.berth_t, k, false))
		var v := bool(real.may_berth(vid, c))
		t.berth_t[k] = v
		return v

	func may_enter(c: Vector2i, vid: int) -> bool:
		var k := vid * 16384 + (c.y & 127) * 128 + (c.x & 127)
		if real == null:
			return bool(t.served(t.enter_t, k, false))
		var v := bool(real.may_enter(c, vid))
		t.enter_t[k] = v
		return v


# A planner configured like `src` (or like a record) over the proxies.
static func _proxy_planner(t: Tables, src_world, src_vehicles, has_world: bool,
		has_vehicles: bool, slope: bool, memo_terrain: bool, pull: bool,
		ctx: bool, order_type: int, walker, pass_fn: Callable,
		slope_fn: Callable) -> RoutePlanner:
	var p := RoutePlanner.new()
	p.epoch = -1
	p.reach_shortcut = false
	p.memo_terrain = memo_terrain
	p.pull_enabled = pull
	p.order_type = order_type
	p.walker = walker
	p.pass_ctx = {"recorded": true} if ctx else {}
	if has_world:
		var w := RecWorld.new()
		w.real = src_world
		w.t = t
		p.world = w
	if has_vehicles:
		var v := RecVehicles.new()
		v.real = src_vehicles
		v.t = t
		p.vehicles = v
	p.passable = pass_fn
	if slope:
		p.slope_ok = slope_fn
	return p


# Everything a test compares after a find.
static func outputs(p: RoutePlanner, r: int) -> Dictionary:
	var rt := PackedInt32Array()
	for i in range(p.route.size()):
		rt.append(p.route[i].x)
		rt.append(p.route[i].y)
		rt.append(int(p.route_flag[i]) if i < p.route_flag.size() else 0)
	return {"r": r, "route": rt, "last_result": p.last_result,
		"partial": p.last_partial, "last_vehicle": p.last_vehicle,
		"last_steps": p.last_steps, "trimmed": p.trimmed,
		"transitions": p.transitions, "pulled": p.pulled_count}


# --- recording ---------------------------------------------------------------

var path := ""
var records: Array = []
var slow_us := 20000                  # record every search at least this slow...
var every := 40                       # ...and every Nth of the rest
var cap := 240
var seen := 0
var label := ""
var _dirty := 0


var _busy := false                    # the cold re-run's own find() must not record


func maybe_record(src: RoutePlanner, args: Array, elapsed_us: int, r: int) -> void:
	if _busy or records.size() >= cap:
		return
	seen += 1
	if elapsed_us < slow_us and seen % every != 0:
		return
	var t := Tables.new()
	var pass_fn := func(hx: int, hy: int, limit: int) -> bool:
		var v := bool(src.passable.call(hx, hy, limit))
		t.pass_t[(limit << 16) | (hx << 8) | hy] = v
		return v
	var slope_fn := func(hx: int, hy: int, limit: int) -> bool:
		var v := bool(src.slope_ok.call(hx, hy, limit))
		t.slope_t[(limit << 16) | (hx << 8) | hy] = v
		return v
	var p := _proxy_planner(t, src.world, src.vehicles, src.world != null,
		src.vehicles != null, src.slope_ok.is_valid(), src.memo_terrain,
		src.pull_enabled, not src.pass_ctx.is_empty(), src.order_type, src.walker,
		pass_fn, slope_fn)
	_busy = true
	var rr: int = p.find(args[0], args[1], args[2], args[3], args[4])
	_busy = false
	records.append({"args": args, "order_type": src.order_type,
		"ctx": not src.pass_ctx.is_empty(), "memo_terrain": src.memo_terrain,
		"pull": src.pull_enabled, "slope": src.slope_ok.is_valid(),
		"has_world": src.world != null, "has_vehicles": src.vehicles != null,
		"tables": t.to_dict(), "out": outputs(p, rr), "live_r": r,
		"live_us": elapsed_us, "label": label})
	_dirty += 1
	if _dirty >= 20 or records.size() >= cap:
		save()


func save() -> void:
	_dirty = 0
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_warning("ROUTE_RECORD cannot write " + path)
		return
	var raw := var_to_bytes(records)
	f.store_32(raw.size())
	f.store_buffer(raw.compress(FileAccess.COMPRESSION_ZSTD))
	f.close()
	print("ROUTE_RECORD saved=%d seen=%d path=%s" % [records.size(), seen, path])


static func load_records(file: String) -> Array:
	var f := FileAccess.open(file, FileAccess.READ)
	if f == null:
		return []
	var n := f.get_32()
	var raw := f.get_buffer(f.get_length() - 4).decompress(n, FileAccess.COMPRESSION_ZSTD)
	var v = bytes_to_var(raw)
	return v if v is Array else []


# --- replay ------------------------------------------------------------------

# A planner that replays `rec` from its tables; `core` = a RouteCore or null.
static func replay_planner(rec: Dictionary, core) -> Array:
	var t := Tables.from_dict(rec["tables"])
	var pass_fn := func(hx: int, hy: int, limit: int) -> bool:
		return bool(t.served(t.pass_t, (limit << 16) | (hx << 8) | hy, false))
	var slope_fn := func(hx: int, hy: int, limit: int) -> bool:
		return bool(t.served(t.slope_t, (limit << 16) | (hx << 8) | hy, false))
	var p := _proxy_planner(t, null, null, rec["has_world"], rec["has_vehicles"],
		rec["slope"], rec["memo_terrain"], rec["pull"], rec["ctx"],
		int(rec["order_type"]), null, pass_fn, slope_fn)
	p.native = core
	return [p, t]


static func replay(rec: Dictionary, core) -> Dictionary:
	var pt := replay_planner(rec, core)
	var p: RoutePlanner = pt[0]
	var a: Array = rec["args"]
	var r: int = p.find(a[0], a[1], a[2], a[3], a[4])
	var out := outputs(p, r)
	out["miss"] = (pt[1] as Tables).miss
	out["memo"] = p.native.memo_state() if p.native != null else p.memo_state_gd()
	return out
