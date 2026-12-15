extends RefCounted
#
# THE THING POOL (audit E5) - sim/ThingPool.gd held to the engine.
#
#   thing_pool           FUN_004ed8a0 / 004edbd0 / 004edae0 / 004edcf0 /
#                        004ee300 / dying pass 0x4ec94c / light delete 0x4ef4cd,
#                        run in Unicorn over random op sequences
#   pool_level_start     every campaign level's object load: the index and
#                        +0x2e of each thing the loader makes (tools/exe_pool.py)
#
# run_tests.gd's test_thing_pool hands itself in as `t`.

const ThingPoolScript = preload("res://sim/ThingPool.gd")
var ThingPool = ThingPoolScript.new()


func run(t) -> void:
	print("\n[Thing pool: allocator, free lists, dying list, stagger bytes]")
	_tables(t)
	_ops(t)
	_basics(t)
	_level_start(t)
	_rite_burst_z(t)


func _ints(a) -> Array:
	var out := []
	for v in a:
		out.append(int(v))
	return out


func _state() -> Array:
	var h := ThingPool.heads()
	return [ThingPool.live, ThingPool.live_low, ThingPool.light_live, ThingPool.toggle,
		ThingPool.ctr.duplicate(), h[0], h[1], h[2]]


func _norm(s) -> Array:
	return [int(s[0]), int(s[1]), int(s[2]), int(s[3]), _ints(s[4]), int(s[5]), int(s[6]), int(s[7])]


func _tables(t) -> void:
	var doc: Dictionary = t._oracle("thing_pool")
	if doc.is_empty():
		return
	var b1 := []
	var b2 := []
	for f in doc["type_flags"]:
		b1.append(int(f[1]))
		b2.append(int(f[2]))
	t.eq(ThingPoolScript.TYPE_B1, b1, "thing pool: type byte +1 (0x10 = no stagger step) is the exe's")
	t.eq(ThingPoolScript.TYPE_B2, b2, "thing pool: type byte +2 (the half choice) is the exe's")
	var always := []
	var alt := []
	var sf: Array = doc["scenery_flags"]
	for s in sf.size():
		if int(sf[s]) & 0x1000000:
			always.append(s)
		if int(sf[s]) & 0x2000000:
			alt.append(s)
	t.eq(ThingPoolScript.SCEN_ALWAYS_LOW, always, "thing pool: the always-low scenery subtypes (0x1000000) are the exe's")
	t.eq(ThingPoolScript.SCEN_ALTERNATE, alt, "thing pool: the alternating scenery subtypes (0x2000000) are the exe's")


func _ops(t) -> void:
	var doc: Dictionary = t._oracle("thing_pool")
	if doc.is_empty():
		return
	var n := 0
	var bad := 0
	var first := ""
	for c in doc["cases"]:
		ThingPool.level_start()
		if _state() != _norm(c[0]):
			bad += 1
			if first == "":
				first = "start state %s vs %s" % [_state(), _norm(c[0])]
		for op in c[1]:
			n += 1
			var o: Array = op[0]
			var got = 0
			var t2e := 0
			match str(o[0]):
				"M":
					got = ThingPool.alloc(int(o[1]), int(o[2]))
					t2e = ThingPool.last_t2e
				"L":
					var ok := 1 if ThingPool.light_room(int(o[1]), int(o[2])) else 0
					var idx := -1
					t2e = -1
					if ok:
						idx = ThingPool.alloc_light(int(o[1]), int(o[2]))
						t2e = ThingPool.last_t2e
					got = [ok, idx]
				"K", "X":
					ThingPool.kill(int(o[1]))
				"S":
					ThingPool.dying_pass()
			var want = op[1]
			if want is Array:
				want = _ints(want)
			else:
				want = int(want)
			if got != want or t2e != int(op[2]) or _state() != _norm(op[3]):
				bad += 1
				if first == "":
					first = "op %s: got %s/%d %s, exe %s/%s %s" % [o, got, t2e, _state(), op[1], op[2], op[3]]
	t.eq(bad, 0, "thing pool: ThingPool reproduces the exe's create/delete/dying pass on all %d ops %s" % [n, first])
	t.check(n > 20000, "thing pool: the fixture carries the ops (%d)" % n)


func _basics(t) -> void:
	ThingPool.level_start()
	# The level start hands out 639 and 1839 first, by type.
	t.eq(ThingPool.alloc(2, 1), 639, "a building (type flag 1) takes the LOW list's head, 639")
	t.eq(ThingPool.alloc(1, 2), 1839, "a person takes the HIGH list's head, 1839")
	t.eq(ThingPool.alloc(1, 2), 1838, "the next person 1838")
	t.eq(ThingPool.last_t2e, 1, "the second person's +0x2e is 1")
	t.eq(ThingPool.alloc(10, 1), 1837, "an internal thing")
	t.eq(ThingPool.alloc(10, 1), 1836, "another")
	t.eq(ThingPool.last_t2e, 0, "type 10 never steps its stagger byte")
	# A delete is reusable only after three dying passes.
	ThingPool.kill(1836)
	ThingPool.dying_pass()
	ThingPool.dying_pass()
	t.eq(ThingPool.alloc(7, 3), 1835, "a record two passes into dying is not reused")
	ThingPool.dying_pass()
	t.eq(ThingPool.alloc(7, 3), 1836, "after the third pass it is the HIGH head again")
	t.eq(ThingPool.addr(5), 0x8e0428 + 5 * 0xb3, "the record address")
	t.check(ThingPool.exact, "a level start is exact")
	ThingPool.unrouted("test")
	t.check(not ThingPool.exact, "an unrouted creation clears exact")


# Every campaign level's object load: our loader's rules and file order, the
# 6/10 marker rule and the allocator against the exe's records. The hut add-on
# is taken from the fixture (its roll is the game RNG's, held by
# bldg_create_draws); every other row is predicted here.
func _level_start(t) -> void:
	var doc: Dictionary = t._oracle("pool_level_start")
	if doc.is_empty():
		return
	var LevelObjects = load("res://sim/LevelObjects.gd")
	var LevelHeader = load("res://sim/LevelHeader.gd")
	var bad := 0
	var rows_n := 0
	var first := ""
	for lv in doc["cases"]:
		var n := int(lv[0])
		var path := "res://gamedata/levl%d.dat" % (2000 + n)
		var hdr = LevelHeader.new()
		hdr.load_header("res://gamedata/levl%d.hdr" % (2000 + n))
		var objs: Array = LevelObjects.loader_rules(LevelObjects.parse(path), int(hdr.player_count))
		var tp = ThingPoolScript.new()
		tp.level_start()
		var got: Array = []
		var oi := 0
		var want: Array = []
		for r in lv[1]:
			if str(r[0]) == "K":
				continue
			want.append([int(r[0]), int(r[1]), int(r[3]), int(r[4])])
			var who := str(r[5])
			if who == "loader":
				if oi >= objs.size():
					got.append(["no object"])
					continue
				var o: Dictionary = objs[oi]
				oi += 1
				var idx: int = tp.alloc(int(o["cat"]), int(o["type"]))
				got.append([int(o["cat"]), int(o["type"]), idx, tp.last_t2e])
				if int(o["cat"]) == LevelObjects.CAT_SITE and int(o["type"]) == LevelObjects.SITE_DISCOVERY \
						and int(o.get("availability", 0)) == LevelObjects.AVAIL_PERMANENT:
					var m: int = tp.alloc(6, 10)
					got.append([6, 10, m, tp.last_t2e])
			elif who == "marker":
				pass                     # predicted with its Discovery above
			else:
				var a: int = tp.alloc(int(r[0]), int(r[1]))    # add-on / other: the fixture's
				got.append([int(r[0]), int(r[1]), a, tp.last_t2e])
		rows_n += want.size()
		if got != want or oi != objs.size():
			bad += 1
			if first == "":
				for i in mini(got.size(), want.size()):
					if got[i] != want[i]:
						first = "level %d row %d: ours %s exe %s" % [n, i, got[i], want[i]]
						break
				if first == "":
					first = "level %d: %d rows ours, %d exe; %d of %d objects" % [n, got.size(), want.size(), oi, objs.size()]
	t.eq(bad, 0, "thing pool: every campaign level's load creates the exe's records in order (%d rows) %s" % [rows_n, first])


# R11: the rite burst starts at the GROUND under the stone (+ the emitter's
# 0x5a), as Main._reinc_spawn_burst passes it, in every burst of the whole
# game's level-1 rite; never at the 7/7 record's address word.
func _rite_burst_z(t) -> void:
	var doc: Dictionary = t._oracle("rite_burst_z")
	if doc.is_empty():
		return
	var EffectPiece = load("res://sim/EffectPiece.gd")
	var Phys = load("res://sim/EnginePhysics.gd")
	var ok := 0
	var addr_hits := 0
	for c in doc["cases"]:
		var want := int(Phys.s16(int(c[2]) + EffectPiece.BURST_LIFT))
		if want == int(c[3]) and want == int(c[4]):
			ok += 1
		if int(Phys.s16(ThingPoolScript.addr(int(c[5])) & 0xffff)) == int(c[6]) \
				and int(c[6]) + EffectPiece.BURST_LIFT == int(c[3]):
			addr_hits += 1
	t.eq(ok, doc["cases"].size(), "R11: every rite burst starts at ground + 0x5a in the whole game")
	t.eq(addr_hits, 0, "R11: no burst starts at the MOVE_RS_PILLAR record's address word")
