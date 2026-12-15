extends RefCounted
#
# The level file's type-4 (VEHICLE) records - docs/formats/level-dat.md
# "Vehicle records". run_tests.gd's test_level_vehicles hands itself in as `t`.

const LevelObjects = preload("res://sim/LevelObjects.gd")
const Vehicles = preload("res://sim/Vehicles.gd")
const People = preload("res://sim/People.gd")
const PopWorld = preload("res://sim/World.gd")

# The census of every shipped level (counts, file-frame cell, sub, owner).
# Independent of the parser: tools/dump_objects.py lists the same 11 records.
const CENSUS := {
	"levl2005": [[1, 0, 114, 23]],
	"levl2010": [[1, 0, 19, 12]],
	"levl2022": [[3, 2, 90, 28], [1, 1, 19, 11]],
	"levl2058": [[1, 1, 30, 19]],
	"levl2059": [[1, 3, 78, 116], [1, 3, 76, 114]],
	"levl2074": [[1, 2, 44, 73], [1, 2, 45, 72]],
	"levl2119": [[3, 0, 107, 102], [3, 0, 109, 102]],
}


func run(t) -> void:
	print("\n[level vehicle records]")
	var seen := 0
	var n_levels := 0
	for f in DirAccess.get_files_at("res://gamedata"):
		if not (f.begins_with("levl") and f.ends_with(".dat")):
			continue
		var key := f.get_basename()
		var objs: Array = LevelObjects.parse("res://gamedata/" + f)
		if objs.is_empty():
			continue
		n_levels += 1
		var vs := LevelObjects.vehicles(objs)
		var want: Array = CENSUS.get(key, [])
		seen += vs.size()
		var got: Array = []
		for o in vs:
			got.append([int(o["type"]), int(o["owner"]), int(o["x"]), int(o["y"])])
			# Type 4 carries no state (level-dat.md): +3 is 1..4, owner a tribe.
			t.check(int(o["type"]) >= 1 and int(o["type"]) <= 4 and int(o["owner"]) < 4,
				"%s: vehicle record subtype %d owner %d is plausible" % [key, o["type"], o["owner"]])
		t.eq(got, want, "%s: vehicle records %s" % [key, str(want)])
	if n_levels < 40:
		t.skipped += 1
		print("  SKIP: level files not in gamedata/")
		return
	t.eq(seen, 11, "census: 11 vehicle records over the shipped levels")

	# levl2022 after recentring: the boat at game (90,33), the airship at (33,50).
	var w := PopWorld.new()
	w.load_level("res://gamedata/levl2022.dat")
	w.recenter_on_land()
	var objs: Array = LevelObjects.parse("res://gamedata/levl2022.dat")
	var sh := w.recenter_shift
	t.eq(sh, Vector2i(71, 22), "levl2022 recentre shift")
	var vs := LevelObjects.vehicles(objs)
	var cells := {}
	var ve = Vehicles.new(null)
	ve.world = w
	ve.people = People.new(null)
	for o in vs:
		var px: int = (int(o["px"]) + sh.x * 512) & 0xffff
		var py: int = (int(o["py"]) + sh.y * 512) & 0xffff
		var V: Dictionary = ve.create(int(o["type"]), int(o["owner"]), px, py, int(o["type"]) <= 2)
		cells[int(o["type"])] = Vector2i(Vehicles.cell_of(int(V["x"])), Vehicles.cell_of(int(V["y"])))
		t.eq(int(V["owner"]), int(o["owner"]), "levl2022 vehicle %d keeps its file owner" % int(o["type"]))
		if int(o["type"]) == 3:
			t.eq(int(V["x"]), px, "an airship is NOT berth-snapped (+0x92 & 0x200000 before 0x463ba0)")
			t.eq(int(V["y"]), py, "...in y too")
			t.eq(int(V["state"]), 2, "...and starts in its idle state")
	t.eq(cells.get(3), Vector2i(33, 50), "levl2022 airship at game cell (33,50)")
	var bc: Vector2i = cells.get(1, Vector2i(-1, -1))
	t.check(absi(bc.x - 90) <= 1 and absi(bc.y - 33) <= 1,
		"levl2022 boat at game cell (90,33) (berth snap may move it a cell): %s" % str(bc))
