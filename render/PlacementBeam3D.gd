extends MeshInstance3D
#
# THE PLACEMENT / DRAG BEAM, drawn the way the engine queues it: one item at
# the ghost's depth (docs/formats/ground-markers.md 9; FUN_00474870). The
# geometry - L/R, the thirds, the apex, the sixteen triangles and the opacity
# ramp - is render/PlacementBeam.gd's (its static functions, unchanged); this
# node only puts those screen-pixel triangles into the 3D pass so that the
# depth buffer covers them like the engine's depth sort, with the display-space
# blend done in render/placement_beam.gdshader.
#
# The mesh is rebuilt from screen positions every frame it is shown; its origin
# is the ghost's world point (the midpoint of L and R's ground points), which
# is the depth every fragment takes. The extents bucket is
# `((zL + zR + 0xe000) * 1.5 * 85 >> 8) - 0xc0` of the two extreme vertices'
# depths: an AVERAGE of the two, which the midpoint is.

const PlacementBeam = preload("res://render/PlacementBeam.gd")
const SHADER = preload("res://render/placement_beam.gdshader")

var wash := Color(229.0 / 255.0, 220.0 / 255.0, 214.0 / 255.0)
var active := false
var _im := ImmediateMesh.new()
var _mat := ShaderMaterial.new()


func _init() -> void:
	mesh = _im
	_mat.shader = SHADER
	material_override = _mat
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The vertices are viewport fractions, not world positions: never cull it.
	custom_aabb = AABB(Vector3(-1e5, -1e5, -1e5), Vector3(2e5, 2e5, 2e5))
	visible = false


# l, r: the extreme projected corners in viewport pixels; at: the ghost's world
# point; vp: the viewport size those pixels are in.
func set_extremes(l: Vector2, r: Vector2, at: Vector3, vp: Vector2) -> void:
	if vp.x <= 0.0 or vp.y <= 0.0:
		clear()
		return
	global_position = at
	var anc := PlacementBeam.anchors(Vector2i(roundi(l.x), roundi(l.y)),
		Vector2i(roundi(r.x), roundi(r.y)), int(vp.x), int(vp.y))
	_im.clear_surfaces()
	_im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for tri in PlacementBeam.triangles(anc):
		for k in range(3):
			var p: Vector2i = tri[k]
			_im.surface_set_uv(Vector2(1.0 if k == 2 else 0.0, 0.0))
			_im.surface_add_vertex(Vector3(float(p.x) / vp.x, float(p.y) / vp.y, 0.0))
	_im.surface_end()
	_mat.set_shader_parameter("wash_srgb", Vector3(wash.r, wash.g, wash.b))
	_mat.set_shader_parameter("peak_alpha", PlacementBeam.PEAK_ALPHA)
	active = true
	visible = true


func clear() -> void:
	if active:
		active = false
		visible = false
		_im.clear_surfaces()
