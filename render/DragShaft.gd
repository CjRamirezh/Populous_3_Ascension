extends MeshInstance3D
#
# OURS (Ascension, Settings.drag_beam "shaft"): a god ray standing on the drag
# band. The faithful light is the decoded screen-space kite (render/
# PlacementBeam.gd + PlacementBeam3D.gd, ground-markers.md section 9); this is a
# departure we chose, documented in docs/ascension/README.md "Drag select".
#
# The mesh is built ONCE: four side faces of a prism (corner i to i+1) plus a
# skirt under each, with corner INDICES in VERTEX.x and the height fraction in
# VERTEX.y. render/drag_shaft.gdshader places every vertex from the four corner
# uniforms, so following the pointer and the camera costs one uniform write a
# frame - no mesh rebuild, no per-frame allocation.

const SHADER = preload("res://render/drag_shaft.gdshader")

var active := false
var _mat := ShaderMaterial.new()


func _init() -> void:
	mesh = build_mesh()
	_mat.shader = SHADER
	material_override = _mat
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The vertices are indices until the shader places them: never cull.
	custom_aabb = AABB(Vector3(-1e5, -1e5, -1e5), Vector3(2e5, 2e5, 2e5))
	top_level = true
	visible = false


# Four faces x (skirt quad + shaft quad), two triangles each. Each vertex:
# (corner index, h, 0) with UV.x = face + fraction along it.
static func build_mesh() -> ArrayMesh:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	for f in range(4):
		var c0 := float(f)
		var c1 := float((f + 1) % 4)
		for band in [[-1.0, 0.0], [0.0, 1.0]]:
			var h0: float = band[0]
			var h1: float = band[1]
			var q := [Vector3(c0, h0, 0.0), Vector3(c1, h0, 0.0),
				Vector3(c1, h1, 0.0), Vector3(c0, h1, 0.0)]
			var qu := [Vector2(f, 0.0), Vector2(f + 0.999, 0.0),
				Vector2(f + 0.999, 0.0), Vector2(f, 0.0)]
			for k in [0, 1, 2, 0, 2, 3]:
				verts.append(q[k])
				uvs.append(qu[k])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_TEX_UV] = uvs
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


# corners: the band's four corners in world space (on the ground, after the
# curvature drop), in perimeter order. tribe: the player's colour, sRGB.
func show_on(corners: PackedVector3Array, tribe: Color) -> void:
	if corners.size() != 4:
		clear()
		return
	global_transform = Transform3D.IDENTITY
	_mat.set_shader_parameter("corners", corners)
	_mat.set_shader_parameter("tribe_col", Vector3(tribe.srgb_to_linear().r,
		tribe.srgb_to_linear().g, tribe.srgb_to_linear().b))
	# The top rises with the band's size so a wide band still reads as a
	# shaft and a small one does not become a needle.
	var span := maxf(corners[0].distance_to(corners[2]), corners[1].distance_to(corners[3]))
	_mat.set_shader_parameter("height", clampf(10.0 + span * 0.8, 12.0, 28.0))
	active = true
	visible = true


func clear() -> void:
	if active:
		active = false
		visible = false
