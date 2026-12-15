extends RefCounted
#
# The planned-site flag 0x400 (docs/engine/decodes/ai_build_order.md 4.1):
# placement mode 2 stamps it, with the plan's id, on the SHAPES MARKER cells
# only (`or [esi], 0x410` at 0x4b96d1), so a plan's door cell - one row out
# from the markers - carries none, and wood a FETCH_WOOD brave drops at the
# door stays on the door's cell, where job 7's step 0x16 looks first.
# run_tests.gd's test_plan_marks hands itself in as `t`.
#
#   1. Construction.planned_site_cells against gamedata/oracle/plan_marks.json
#      (tools/exe_plan_marks.py: every plan placed while the original ran
#      levels 7, 8 and 11, the cells it flagged, relative to its door point);
#   2. the three readers of 0x400 ask planned_site_cells: the pile spot
#      (WoodPiles.planned, wired in Main), the regrowth spot and the shoo's
#      destination ring - and a pile dropped at a site-phase plan's door lands
#      on the door's cell.

const PopWorld = preload("res://sim/World.gd")
const Buildings = preload("res://sim/Buildings.gd")
const Construction = preload("res://sim/Construction.gd")
const WoodPiles = preload("res://sim/WoodPiles.gd")


func run(t) -> void:
	print("\n[plan marks: the planned-site flag 0x400 is on the marker cells only]")
	var doc: Dictionary = t._oracle("plan_marks")
	if doc.is_empty():
		return
	var c = load("res://sim/GameConstants.gd").new()
	if not c.load_file():
		t.skipped += 1
		print("  SKIP: no gamedata/constants.json")
		return
	var b = Buildings.new(c)
	if not b.has_data():
		t.skipped += 1
		print("  SKIP: no footprints.json")
		return
	# SHAPES record id -> a (model, facing) that selects it (OBJS +0x2c).
	var by_shape := {}
	for model in b._models:
		var ids: Array = b._models[model]
		for f in range(mini(4, ids.size())):
			if not by_shape.has(int(ids[f])):
				by_shape[int(ids[f])] = [String(model), f]
	var bad: Array = []
	var ran := 0
	var door_free := 0
	var mark_bad := 0
	var id_bad := 0
	for cs in doc["cases"]:
		var sh := int(cs[3])
		if not by_shape.has(sh):
			continue
		var mf: Array = by_shape[sh]
		var con = Construction.new(c, b.types)
		con._buildings = b
		var pid: int = con.place(int(cs[2]), 64, 64, int(mf[1]) << 9, 2, b, String(mf[0]))
		if pid < 0:
			continue
		var p: Dictionary = con.plans[pid]
		var door: Vector2i = con.plan_door_units(p)
		var dc := Vector2i((door.x >> 9) & 127, (door.y >> 9) & 127)
		var ours: Array = []
		for cell in con.planned_site_cells():
			ours.append([PopWorld.wrap_delta(dc.x, cell.x), PopWorld.wrap_delta(dc.y, cell.y)])
		ours.sort()
		var theirs: Array = (cs[9] as Array).duplicate(true)
		for k in range(theirs.size()):
			theirs[k] = [int(theirs[k][0]), int(theirs[k][1])]
		theirs.sort()
		ran += 1
		if ours != theirs:
			bad.append(["L%d type %d shape %d" % [int(cs[0]), int(cs[2]), sh], theirs, ours])
		if not con.planned_site_cells().has(dc):
			door_free += 1
		# cell[+8]'s plan id map (plan_marker_cells) lands on the same marker set.
		var mk: Array = []
		for cell in con.plan_marker_cells():
			mk.append([PopWorld.wrap_delta(dc.x, cell.x), PopWorld.wrap_delta(dc.y, cell.y)])
			if int(con.plan_marker_cells()[cell]) != pid:
				id_bad += 1
		mk.sort()
		if mk != theirs:
			mark_bad += 1
	t._oracle_verdict("plan_marks", doc, bad)
	t.check(ran >= 10, "plan_marks: %d of %d engine plans have a model here to compare (want 10+)"
		% [ran, (doc["cases"] as Array).size()])
	t.eq(door_free, ran, "no plan flags its own door cell 0x400 (%d of %d)" % [door_free, ran])
	t.eq(mark_bad, 0, "plan_marker_cells (cell+8's plan id) is the marker block on every engine plan")
	t.eq(id_bad, 0, "...each marker cell names its own plan")
	_readers(t, c, b)


func _readers(t, c, b) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("return construction.planned_site_cells().has(c)"),
		"Main wires WoodPiles.planned to the 0x400 cells (FUN_004a8660's `& 0x606`)")
	var csrc := FileAccess.get_file_as_string("res://sim/Construction.gd")
	t.check(csrc.contains("var planned := planned_site_cells()       # cell flag 0x400"),
		"the regrowth spot refuses the 0x400 cells (FUN_004a8440's `& 0x10606`)")
	t.check(csrc.contains("var flagged := planned_site_cells()       # cell flag 0x400"),
		"the shoo's destination ring skips the 0x400 cells (FUN_00496220 step 0x10)")
	# The other three readers of the plan's cells ask the marker map, not p["cells"].
	t.check(src.contains("if construction.plan_marker_cells().has(Vector2i(cx & 127, cy & 127)):"),
		"Main._guard_walkable's 0x400 (FUN_0043d960) reads the marker cells")
	t.check(FileAccess.get_file_as_string("res://sim/WoodListWorld.gd").contains("_plan_cells = construction.plan_marker_cells().duplicate()"),
		"WoodListWorld.bldg_at's plan id (cell+8) reads the marker cells")
	t.check(FileAccess.get_file_as_string("res://sim/Combat.gd").contains("var marks: Dictionary = construction.plan_marker_cells()"),
		"Combat._plan_map's plan id (cell+8) reads the marker cells")
	# A pile dropped at the door of a site-phase temple stays on the door cell.
	var w = PopWorld.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, 200)
	var con = Construction.new(c, b.types)
	con._buildings = b
	var model := ""
	for m in b._models:
		if String(m) == "obj135":
			model = "obj135"
	if model == "":
		t.skipped += 1
		print("  SKIP: no temple model obj135")
		return
	var piles = WoodPiles.new()
	piles.world = w
	piles.buildings = b
	piles.planned = func(cell: Vector2i) -> bool: return con.planned_site_cells().has(cell)
	var on_door := 0
	var in_foot := 0
	for f in range(4):
		con.plans.clear()
		var pid: int = con.place(5, 64, 64, f << 9, 2, b, model)
		var door: Vector2i = con.plan_door_units(con.plans[pid])
		var dc := Vector2i((door.x >> 9) & 127, (door.y >> 9) & 127)
		if piles.place_cell(dc) == dc:
			on_door += 1
		for fc in con.plans[pid]["cells"]:
			if Vector2i(fc) == dc:
				in_foot += 1
	t.eq(on_door, 4, "a pile at a planned temple's door lands on the door cell, every facing")
	t.check(in_foot > 0, "...although the door cell is inside the plan's footprint (\"cells\") at %d facings: the footprint is not the 0x400 set" % in_foot)
