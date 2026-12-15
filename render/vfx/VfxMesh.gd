extends RefCounted
#
# Ground-seated meshes for the Ascension people-spell looks (OURS): a disc and
# an open cylinder ("curtain") centred on a grid point, every vertex seated on
# the drawn terrain (GlobeMesh.alt_bilinear, the interpolation the terrain
# quads render with) and dropped by the curvature through GlobeMesh.flat_pos,
# as BlastVfx's shock ring is. Vertices are relative to centre_of(), so the
# node that carries the mesh is placed at that point and can be re-seated when
# the camera rebases. Render only.

const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")


static func ground_h(world: PopWorld, fx: float, fy: float) -> float:
	return GlobeMesh.alt_bilinear(world, fx, fy) / float(PopWorld.MAX_ALT) * GlobeMesh.height_wu()


static func centre_of(world: PopWorld, fx: float, fy: float) -> Vector3:
	return GlobeMesh.flat_pos(fx, fy, ground_h(world, fx, fy))


static func disc(world: PopWorld, fx: float, fy: float, radius: float,
		lift := 0.08, rings := 14, segs := 48) -> ArrayMesh:
	var centre := centre_of(world, fx, fy)
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	for ri in range(rings + 1):
		var rad := radius * 1.3 * float(ri) / float(rings)
		for si in range(segs):
			var ang := TAU * float(si) / float(segs)
			var px := fx + cos(ang) * rad
			var py := fy + sin(ang) * rad
			verts.append(GlobeMesh.flat_pos(px, py, ground_h(world, px, py) + lift) - centre)
	for ri in range(rings):
		for si in range(segs):
			var a := ri * segs + si
			var b := ri * segs + (si + 1) % segs
			var c := (ri + 1) * segs + si
			var d := (ri + 1) * segs + (si + 1) % segs
			idx.append_array(PackedInt32Array([a, b, c, b, d, c]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return mesh


# An open cylinder of `height` wu standing on the ground round (fx, fy).
static func curtain(world: PopWorld, fx: float, fy: float, radius: float,
		height: float, segs := 64) -> ArrayMesh:
	var centre := centre_of(world, fx, fy)
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()
	for si in range(segs + 1):
		var ang := TAU * float(si) / float(segs)
		var px := fx + cos(ang) * radius
		var py := fy + sin(ang) * radius
		var g := ground_h(world, px, py)
		verts.append(GlobeMesh.flat_pos(px, py, g + 0.02) - centre)
		uvs.append(Vector2(float(si) / float(segs), 0.0))
		verts.append(GlobeMesh.flat_pos(px, py, g + height) - centre)
		uvs.append(Vector2(float(si) / float(segs), 1.0))
	for si in range(segs):
		var a := si * 2
		idx.append_array(PackedInt32Array([a, a + 2, a + 1, a + 1, a + 2, a + 3]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return mesh
