extends SceneTree
# PACK THE ASCENSION DEBRIS CHUNKS (OURS) - the second half of
# tools/blender/fracture_debris.py, which runs this itself when it is done:
#
#   godot --headless --path . --script tools/ascension/pack_debris.gd -- <glb dir>
#
# Reads every <set>_t<k>.glb that the fracture wrote to <glb dir> and saves it
# as ascension_data/models/debris/<set>_t<k>.scn: a Node3D root whose
# children are the chunks (MeshInstance3D "<stage>_<nnn>", positioned at the
# chunk's centroid), each mesh with Godot's COMPRESSED vertex format (16-bit
# positions in the mesh AABB, octahedral normals, 16-bit UVs) and its surfaces
# NAMED after the debris slot ("tribe", "wood", "cap") with no materials - the
# runtime gives them the building's own (render/AscensionDebris.gd). Saved
# with ResourceSaver's zstd compression. The binary .scn is a native resource,
# loadable with load() in a CLI run; a glb would be parsed afresh at every
# level load, and is ~3x the size.

const OUT := "res://ascension_data/models/debris/"


func _init() -> void:
	var ua := OS.get_cmdline_user_args()
	if ua.is_empty():
		push_error("pack_debris: give the directory of the fractured glbs")
		quit(2)
		return
	var dir: String = ua[0]
	var n := 0
	for f in DirAccess.get_files_at(dir):
		if not f.ends_with(".glb"):
			continue
		if ua.size() > 1 and not ua.slice(1).has(f.get_basename()):
			continue
		if _pack(dir.path_join(f), OUT + f.get_basename() + ".scn"):
			n += 1
	print("PACK_DEBRIS %d files" % n)
	quit(0)


func _pack(src: String, dst: String) -> bool:
	var doc := GLTFDocument.new()
	var st := GLTFState.new()
	if doc.append_from_file(src, st) != OK:
		push_error("pack_debris: cannot read " + src)
		return false
	var scene: Node = doc.generate_scene(st)
	var root := Node3D.new()
	root.name = "debris"
	var chunks := 0
	var tris := 0
	for n in scene.find_children("*", "", true, false):
		var src_mesh: Mesh = null
		if n is MeshInstance3D:
			src_mesh = (n as MeshInstance3D).mesh
		elif n is ImporterMeshInstance3D:
			var im: ImporterMesh = (n as ImporterMeshInstance3D).mesh
			src_mesh = im.get_mesh() if im != null else null
		if src_mesh == null:
			continue
		var xf: Transform3D = (n as Node3D).transform
		var out := ArrayMesh.new()
		for si in range(src_mesh.get_surface_count()):
			var arr: Array = src_mesh.surface_get_arrays(si)
			if xf.basis != Basis.IDENTITY:
				var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
				var ns: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
				for i in range(vs.size()):
					vs[i] = xf.basis * vs[i]
					if i < ns.size():
						ns[i] = (xf.basis * ns[i]).normalized()
				arr[Mesh.ARRAY_VERTEX] = vs
				arr[Mesh.ARRAY_NORMAL] = ns
			arr[Mesh.ARRAY_TANGENT] = null
			var m := src_mesh.surface_get_material(si)
			var slot := String(m.resource_name) if m != null else "tribe"
			slot = slot.get_slice(".", 0)
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [], {},
				Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES)
			out.surface_set_name(out.get_surface_count() - 1, slot)
			var idx = arr[Mesh.ARRAY_INDEX]
			tris += ((idx as PackedInt32Array).size() if idx != null \
				else (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()) / 3
		var mi := MeshInstance3D.new()
		mi.name = String(n.name)
		mi.mesh = out
		mi.position = xf.origin
		root.add_child(mi)
		mi.owner = root
		chunks += 1
	scene.free()
	var ps := PackedScene.new()
	ps.pack(root)
	root.free()
	var err := ResourceSaver.save(ps, dst, ResourceSaver.FLAG_COMPRESS)
	print("PACK %s chunks=%d tris=%d err=%d bytes=%d" % [dst.get_file(), chunks, tris, err,
		FileAccess.get_file_as_bytes(dst).size()])
	return err == OK
