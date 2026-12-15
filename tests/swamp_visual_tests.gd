extends RefCounted
#
# The Swamp's visual held to the engine: FUN_0046f290 run in Unicorn
# (gamedata/oracle/swamp_draw.json, tools/oracle_cases.py case_swamp_draw)
# against render/SwampVisual.engine_commands, which Main's mist/reed points
# share. docs/engine/decodes/swamp_visual.md. run_tests.gd's
# test_swamp_visual hands itself in as `t`.

const SV = preload("res://render/SwampVisual.gd")
const WE = preload("res://tests/walker_ends_tests.gd")


func run(t) -> void:
	print("\n[swamp visual: FUN_0046f290]")
	var path := "res://gamedata/oracle/swamp_draw.json"
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s - run tools/oracle_cases.py)" % path)
		return
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	var water: Array = doc["class_water"]
	var cases: Array = doc["cases"]
	t.check(cases.size() > 0, "swamp_draw: the fixture has cases")
	t.eq(int(water[1]), 1, "only terrain class 1 carries the open-water bit")
	var bad := _disagreements(cases, water, false)
	t.check(bad == 0, "swamp_draw (FUN_0046f290): %d of %d engine cases disagree with SwampVisual.engine_commands"
		% [bad, cases.size()])
	# The check can fail: one reed sprite off by one must break it.
	t.check(_disagreements(cases, water, true) > cases.size() / 2,
		"swamp_draw: a perturbed reed index is caught")
	# Main's tables are the same reading: at a cell centre, mist_points and
	# reed_points land on the oracle's points and sprites.
	var same := 0
	var centred := 0
	for c in cases:
		var x := int(c[0])
		var y := int(c[1])
		if (x & 511) != 256 or (y & 511) != 256:
			continue
		centred += 1
		var mp: Array = SV.mist_points(x >> 9, y >> 9)
		var rp: Array = SV.reed_points(x >> 9, y >> 9, int(c[3]), int(c[2]))
		var ok := true
		var all := SV.engine_commands(x, y, int(c[2]), int(c[3]), 0,
			func(_a, _b): return false, func(_a, _b): return 0)
		for i in range(9):
			ok = ok and (int(mp[i]["px"]) & 0xffff) == int(all[i][2]) \
				and (int(mp[i]["py"]) & 0xffff) == int(all[i][3])
		for i in range(5):
			ok = ok and (int(rp[i]["px"]) & 0xffff) == int(all[9 + i][2]) \
				and (int(rp[i]["py"]) & 0xffff) == int(all[9 + i][3]) \
				and int(rp[i]["sprite"]) == SV.REED_BASE + int(all[9 + i][1])
		if ok:
			same += 1
	t.check(centred > 100 and same == centred,
		"Main's mist_points/reed_points match the drawer at %d of %d cell-centre swamps"
		% [same, centred])


static func _ground(x: int, y: int) -> int:
	return ((x * 3) ^ (y * 5)) & 0x7ff


func _disagreements(cases: Array, water: Array, perturb: bool) -> int:
	var bad := 0
	for c in cases:
		var cells := {}
		for cl in c[7]:
			cells[Vector2i(int(cl[0]), int(cl[1]))] = [int(cl[2]), int(cl[3])]
		var skip := func(cx: int, cy: int) -> bool:
			var r = cells.get(Vector2i(cx & 127, cy & 127), [0, 2])
			return int(r[0]) >= SV.BURNING_MIN or int(water[int(r[1]) & 15]) != 0
		var mine: Array = SV.engine_commands(int(c[0]), int(c[1]), int(c[2]),
			int(c[3]), int(c[4]), skip, _ground)
		var got: Array = []
		for m in mine:
			var b6 := int(m[1])
			if perturb and int(m[0]) == 0x1f:
				b6 = (b6 + 1) % SV.REED_KINDS
			got.append([int(m[0]), b6, WE._rel(int(m[2]), int(c[5])), int(m[4]),
				WE._rel(int(m[3]), int(c[6]))])
		var want: Array = []
		for e in c[8]:
			want.append([int(e[0]), int(e[1]), int(e[2]), int(e[3]), int(e[4])])
		if got != want:
			bad += 1
			if bad <= 3 and not perturb:
				printerr("    swamp_draw %s: engine %s, ours %s" % [str(c.slice(0, 7)), str(want), str(got)])
	return bad
