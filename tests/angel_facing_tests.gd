extends RefCounted
#
# The Angel of Death must fly nose-first. The engine's nose is model +Z (the
# mouth, vertex 6 FUN_00470780 reads, is at z = +326 in obj107; the tail runs
# to z = -299) and the sim moves it along (sin f, cos f) in the grid, which is
# world (sin f, 0, -cos f). Main.angel_basis must carry model +Z onto that.
# Before the fix it carried -Z there and the angel flew tail-first.

const MainScript = preload("res://Main.gd")


func _obj107() -> Array:
	var vs := []
	var on := false
	for l in FileAccess.get_file_as_string("res://gamedata/models/models0-0.obj").split("\n"):
		if l.begins_with("o "):
			if on:
				break
			on = (l == "o obj107")
		elif on and l.begins_with("v "):
			var p := l.split(" ")
			vs.append(Vector3(float(p[1]), float(p[2]), float(p[3])))
	return vs


func run(t) -> void:
	print("\n[angel of death faces its motion]")
	var vs := _obj107()
	if vs.size() < 87:
		t.skipped += 1
		print("  (skip: no obj107 in gamedata)")
		return
	t.check(vs[6].z > 0.0, "obj107 mouth (vertex 6) is on the +Z side")
	var zmin := 0.0
	var zmax := 0.0
	for v in vs:
		zmin = minf(zmin, v.z)
		zmax = maxf(zmax, v.z)
	t.check(vs[6].z > 0.5 * zmax and zmin < 0.0, "the nose end is the +Z end")
	for f in [0, 128, 256, 512, 777, 1024, 1280, 1737, 2047]:
		var a := float(f) * TAU / 2048.0
		var want := Vector3(sin(a), 0.0, -cos(a))
		var b: Basis = MainScript.angel_basis(f, 0, 0)
		var nose: Vector3 = b * Vector3(0, 0, 1)
		t.check(nose.distance_to(want) < 1e-4,
			"facing %d: model +Z (nose) points along the motion" % f)
		var tail: Vector3 = b * Vector3(0, 0, -1)
		t.check(tail.dot(want) < -0.99, "facing %d: the tail trails" % f)
		t.check(b.determinant() > 0.0, "facing %d: a proper rotation" % f)
	# Pitch and bank, held to the exe (oracle angel_body_point): FUN_00470780
	# places a model vertex with the same matrix the 3D draw builds (pitch
	# +0x6c, bank +0x6e, yaw by -facing). Our body basis, applied to the
	# vertex as the loader MIRRORS it (ModelLoader._mirror: x negated), must
	# land where the engine's does, in model units: engine (dx, dy, dz) is
	# world (dx/2, dz, -dy/2) * 256/scale (x, y doubled; grid y -> world -Z).
	var f := FileAccess.open("res://gamedata/oracle/angel_body_point.json", FileAccess.READ)
	if f == null:
		t.skipped += 1
		print("  (skip: no angel_body_point oracle)")
		return
	var doc: Dictionary = JSON.parse_string(f.get_as_text())
	var bad := 0
	var first := ""
	var tilted := 0
	for k in doc["cases"]:
		var fac := int(k[0])
		var pit := int(k[1])
		var rol := int(k[2])
		var sc := float(k[3])
		var v := Vector3(-float(k[4]), float(k[5]), float(k[6]))
		var e := Vector3(float(k[7]) / 2.0, float(k[9]), -float(k[8]) / 2.0) * 256.0 / sc
		var w: Vector3 = MainScript.angel_basis(fac, pit, rol) * v
		if pit != 0 or rol != 0:
			tilted += 1
		if w.distance_to(e) > 4.0 + 0.02 * v.length():
			bad += 1
			if first == "":
				first = "facing %d pitch %d roll %d v %s: engine %s ours %s" % [fac, pit, rol,
					str(v), str(e), str(w)]
	t.check(bad == 0, "angel_body_point: %d of %d engine placements disagree with angel_basis %s"
		% [bad, doc["cases"].size(), first])
	t.check(tilted > 150, "...and pitch or bank is exercised (%d cases)" % tilted)
