extends MeshInstance3D
# The drag band's FILL as the original draws it: the triangles of the engine's
# own cut mesh (sim/DragBandMesh.gd, FUN_00422fc0), kept or dropped per
# triangle by the screen cross product exactly as FUN_00423900 flags +0x43
# (<= 0.0 is dropped, 0x46b30d). Selected by Settings.drag_fill "mesh" (the
# faithful look); "shader" leaves the fill to terrain.gdshader's per-fragment
# band, which has no triangles to drop. docs/formats/ground-markers.md 12.10.
#
# Placement: an engine word w is the render grid coordinate (w - 256) / 512
# (Main's convention for everything on the map), and each vertex stands on the
# DRAWN ground there (GlobeMesh.cell_pos_f, curvature drop included). The
# engine's own per-vertex altitude is not used to place it: it is measured on
# the engine's grid, and the drawn terrain is what the fill has to lie on.

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")
const SHADER := preload("res://render/drag_band_fill.gdshader")

var _mat: ShaderMaterial
var kept := 0          # triangles drawn last update
var dropped := 0       # triangles the emitter's back-face test removed


func _ready() -> void:
	_mat = ShaderMaterial.new()
	_mat.shader = SHADER
	material_override = _mat
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


# Copy the marker block the terrain material carries (GroundMarkers.bind).
func bind_from(terrain_mat: ShaderMaterial) -> void:
	if _mat == null or terrain_mat == null:
		return
	for k in ["marker_sheet", "marker_layers", "marker_fill_layer", "marker_rgb"]:
		_mat.set_shader_parameter(k, terrain_mat.get_shader_parameter(k))


# The kept triangles of a built mesh, as index triples into m.pool (0-based).
# `screen` maps a pool index to its screen point (y down) or null when behind
# the camera; a triangle with such a vertex is dropped (0x46daa0 culls what the
# view cannot show).
static func kept_triangles(m, screen: Callable) -> Array:
	var out: Array = []
	var lists := [m.template_tris, m.fan_tris()]
	for list in lists:
		var n: int = list.size() / 3
		for t in range(n):
			var a: int = list[t * 3]
			var b: int = list[t * 3 + 1]
			var c: int = list[t * 3 + 2]
			# the emitter's own test: every index word > 0 (movsx; jle skip)
			if a <= 0 or b <= 0 or c <= 0:
				continue
			if a > m.pool.size() or b > m.pool.size() or c > m.pool.size():
				continue
			var pa = screen.call(a - 1)
			var pb = screen.call(b - 1)
			var pc = screen.call(c - 1)
			if pa == null or pb == null or pc == null:
				out.append([a - 1, b - 1, c - 1, false])
				continue
			var cross: float = (pb.x - pa.x) * (pc.y - pb.y) - (pb.y - pa.y) * (pc.x - pb.x)
			out.append([a - 1, b - 1, c - 1, cross > 0.0])
	return out


func show_mesh(m, world, cam: Camera3D, anchor_word: Vector2i) -> void:
	if m == null or cam == null or m.pool.is_empty():
		clear()
		return
	var g0 := Vector2(float(anchor_word.x - 256) / 512.0, float(anchor_word.y - 256) / 512.0)
	var pos := PackedVector3Array()
	var uv := PackedVector2Array()
	var scr: Array = []
	for v in m.pool:
		var g := g0 + Vector2(float(EnginePhysics.s16(int(v[0]) - anchor_word.x)) / 512.0,
			float(EnginePhysics.s16(int(v[2]) - anchor_word.y)) / 512.0)
		var p := GlobeMesh.cell_pos_f(world, fposmod(g.x, 128.0), fposmod(g.y, 128.0))
		pos.append(p)
		uv.append(g)
		scr.append(null if cam.is_position_behind(p) else cam.unproject_position(p))
	var tri := kept_triangles(m, func(i: int): return scr[i])
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	kept = 0
	dropped = 0
	for t in tri:
		if not t[3]:
			dropped += 1
			continue
		kept += 1
		for k in range(3):
			verts.append(pos[t[k]])
			uvs.append(uv[t[k]])
	if verts.is_empty():
		clear()
		return
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh = am
	visible = true


func clear() -> void:
	mesh = null
	visible = false
	kept = 0
	dropped = 0
