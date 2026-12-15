extends RefCounted
#
# THE 3D-PEOPLE DRAW-COST BENCH (docs/ascension/README.md "Budgets" > "People
# (VAT)", tools/bench_units.sh):
#  (1) every shipped unit's mesh uses exactly its VAT's columns (one column per
#      welded vertex) - the invariant tools/multiply_unit_vat.py must keep, and
#      load_unit now refuses a mesh that reads past its VAT;
#  (2) `--unit-dir` reads a unit from the override dir when its files are
#      there and from gamedata otherwise, and is off by default;
#  (3) `--stress-units` is wired in Main (parsed, deferred, drawn every frame,
#      never released by the look key) and stress_update fills one instance
#      per visible anchor with the run / fight clips' rows and cycling tribes;
#  (4) if the synthetic variants have been built (bench/ is gitignored), they
#      load, keep the invariant and carry about their factor in triangles.

const UnitModels = preload("res://render/UnitModels.gd")


func run(t) -> void:
	print("\n[ascension 3D people: draw-cost bench]")
	var units := ["brave", "warrior", "firewarrior", "preacher", "spy", "wildman",
		"shaman_blue", "shaman_red", "shaman_yellow", "shaman_green"]
	var saved: String = UnitModels.dir_override
	var saved_read: bool = UnitModels._dir_read
	UnitModels._dir_read = true
	UnitModels.dir_override = ""
	if not FileAccess.file_exists(UnitModels.DIR + "brave.json"):
		t.skipped += 1
		print("  SKIP: no baked units")
		return

	# (1) the invariant on everything we ship
	for u in units:
		if not FileAccess.file_exists(UnitModels.DIR + u + ".json"):
			continue
		var um = UnitModels.new()
		var ok: bool = um.load_unit(u)
		t.check(ok, "%s loads" % u)
		if ok:
			t.eq(um.vat_cols, um.vat_width, "%s: mesh columns = VAT width (%d)" % [u, um.vat_width])
			t.check(um.vat_width <= 16384, "%s: VAT width under the 16384 texture limit" % u)
		um.free()

	# (2) the override dir
	t.eq(UnitModels.path_of("brave.json"), UnitModels.DIR + "brave.json",
		"no --unit-dir: gamedata")
	var od := ProjectSettings.globalize_path("user://unit_bench_test")
	DirAccess.make_dir_recursive_absolute(od)
	for f in ["brave.json", "brave_mesh.bin", "brave_vat.bin", "brave_albedo.png"]:
		DirAccess.copy_absolute(UnitModels.path_of(f), od.path_join(f))
	var tbl: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(UnitModels.path_of("brave_clips.json")))
	tbl["screen_match"] = 2.5                       # a marker only the copy carries
	var fw := FileAccess.open(od.path_join("brave_clips.json"), FileAccess.WRITE)
	fw.store_string(JSON.stringify(tbl))
	fw.close()
	UnitModels.dir_override = od
	t.eq(UnitModels.path_of("brave_clips.json"), od.path_join("brave_clips.json"), "--unit-dir: a file it holds")
	t.eq(UnitModels.path_of("warrior.json"), UnitModels.DIR + "warrior.json",
		"--unit-dir: a file it lacks falls back to gamedata")
	var ub = UnitModels.new()
	t.check(ub.load_unit("brave"), "brave loads from the override dir")
	t.eq(ub.screen_match, 2.5, "...and it is the override's copy")
	ub.free()
	UnitModels.dir_override = ""
	var ug = UnitModels.new()
	ug.load_unit("brave")
	t.check(not is_equal_approx(ug.screen_match, 2.5), "override off: the shipped brave again")
	ug.free()
	for f in DirAccess.get_files_at(od):
		DirAccess.remove_absolute(od.path_join(f))
	DirAccess.remove_absolute(od)

	# (3) the stress scene
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("a[i] == \"--stress-units\"") and msrc.contains("call_deferred(\"_stress_units\", a[i + 1])"),
		"--stress-units is parsed and deferred like --stress-models")
	t.check(msrc.contains("func _stress_units(spec: String)") and msrc.contains("_stress_units_frame()"),
		"Main builds the crowd and drives it every frame")
	t.check(msrc.contains("out.append_array(stress_unit_renderers)"),
		"the look sweeps (shade, spell lights) reach the bench renderers")
	t.check(msrc.contains("\"--bench-frozen\"") or FileAccess.get_file_as_string(
		"res://tools/ScreenshotHarness.gd").contains("\"--bench-frozen\""), "--bench-frozen exists to pair it with")
	for u in ["brave", "warrior"]:
		var sm = UnitModels.new()
		sm.load_unit(u)
		sm.stress = true
		var anchors: Array = []
		for i in range(6):
			var a := Node3D.new()
			a.position = Vector3(i, 0, 0)
			anchors.append(a)
		anchors[5].visible = false                  # outside the drawn region
		sm.stress_anchors = anchors
		sm.stress_offsets = PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO,
			Vector3.ZERO, Vector3(0.25, 0, 0.25), Vector3.ZERO])
		sm.stress_update(1.234)
		t.eq(sm.drawn, 5, "%s: one instance per visible anchor" % u)
		var names: Array = sm.stress_clip_names()
		t.eq(names, ["run", "slash" if u == "warrior" else "punch"], "%s: runners and fighters" % u)
		var bad := []
		for i in range(5):
			var c: Dictionary = sm.clips[names[i % 2]]
			var r0 := int(c["row"])
			var r1 := r0 + int(c["frames"])
			var b: PackedFloat32Array = sm._buf
			var ra := int(b[i * 16 + 12])
			var rb := int(b[i * 16 + 13])
			if ra < r0 or ra >= r1 or rb < r0 or rb >= r1:
				bad.append("%d rows %d,%d not in %s [%d,%d)" % [i, ra, rb, names[i % 2], r0, r1])
			if int(b[i * 16 + 15]) != i % 4:
				bad.append("%d tribe %d" % [i, int(b[i * 16 + 15])])
		t.eq(bad, [], "%s: each instance plays its clip's own rows, tribes cycle" % u)
		t.check(absf(sm._buf[4 * 16 + 3] - 4.25) < 1e-4, "%s: the per-person offset is applied" % u)
		sm.stress_update(1.734)
		var moved := false
		var b2: PackedFloat32Array = sm._buf.duplicate()
		sm.stress_update(1.234)
		for i in range(5):
			if b2[i * 16 + 12] != sm._buf[i * 16 + 12] or b2[i * 16 + 14] != sm._buf[i * 16 + 14]:
				moved = true
		t.check(moved, "%s: the crowd animates on the wall clock (poses differ 0.5 s apart)" % u)
		sm.release()
		t.eq(sm.drawn, 5, "%s: release() leaves a bench crowd drawn" % u)
		for a in anchors:
			a.free()
		sm.free()

	# (4) the synthetic variants, when built
	var built := 0
	for vd in [["bench/units_x2", 2.0], ["bench/units_x25", 2.5]]:
		var d := ProjectSettings.globalize_path("res://" + String(vd[0]))
		if not FileAccess.file_exists(d.path_join("warrior.json")):
			continue
		UnitModels.dir_override = d
		for u in ["brave", "warrior"]:
			var base: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(UnitModels.DIR + u + ".json"))
			var vm = UnitModels.new()
			t.check(vm.load_unit(u), "%s %s loads" % [vd[0], u])
			var tris := int(vm.mm.mesh.get_meta(&"triangles", 0))
			var want := float(base["triangles"]) * float(vd[1])
			t.check(absf(tris - want) <= 2.0, "%s %s: %d triangles ~ x%s of %d" % [vd[0], u, tris, vd[1], base["triangles"]])
			t.eq(vm.vat_cols, vm.vat_width, "%s %s: every vertex has its VAT column (width %d)" % [vd[0], u, vm.vat_width])
			t.check(vm.vat_width > int(base["vat_width"]), "%s %s: the VAT widened" % [vd[0], u])
			vm.free()
		built += 1
	if built == 0:
		print("  (bench/units_x2, units_x25 not built: tools/bench_units.sh builds them)")
	UnitModels.dir_override = saved
	UnitModels._dir_read = saved_read
