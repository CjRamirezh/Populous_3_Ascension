extends MultiMeshInstance3D
#
# THE SWARM'S INSECT MARKS, drawn as ONE MultiMesh (one draw call) of
# screen-sized quads at each mark's WORLD point — render/swarm_marks.gdshader.
#
# The engine's display command 0x11 (D3DPopTB.exe 0x46ae12 / popTB.exe
# 0x46ce29; docs/formats/leftover-files.md "The Swarm insect") draws each of an
# insect's six marks in SCREEN pixels: a 2x2 block (popTB, the default) or the
# D3D build's moth triangle (`--gfx insects=moth`), top-left at the projected
# point - (5, 10) px of the 640x480 frame, scaled by window height / 480. The
# geometry and colours are ui/SwarmMarks.gd's (its static helpers stay the
# definition of the rect and the triangle; tests pin them).
#
# What changed from the 2D overlay is only WHERE the pixels are decided: the
# marks are projected on the GPU from their world points, so they are depth-
# tested against the drawn terrain. The engine gets that free from its depth-
# sorted display list; the 2D overlay had to march a ray through the height
# field per insect on the CPU to hide insects behind hills, which dropped play
# to 1 fps under a full swarm.
#
# Main hands this the marks' world points once a tick (`set_marks`).

const SwarmMarks = preload("res://ui/SwarmMarks.gd")
const SHADER = preload("res://render/swarm_marks.gdshader")
const FLOATS := 16                       # 12 (TRANSFORM_3D) + 4 (custom data)

var moth := false
var _mat: ShaderMaterial = null
var _block_mesh: ArrayMesh = null
var _moth_mesh: ArrayMesh = null
var _buf := PackedFloat32Array()
var count := 0                           # marks currently drawn


func _init() -> void:
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The shader moves every vertex in clip space, so the instances' own bounds
	# say nothing about where they land: never cull the node.
	custom_aabb = AABB(Vector3(-1.0e5, -1.0e5, -1.0e5), Vector3(2.0e5, 2.0e5, 2.0e5))
	_mat = ShaderMaterial.new()
	_mat.shader = SHADER
	material_override = _mat
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.use_colors = false
	_block_mesh = _unit_mesh(false)
	_moth_mesh = _unit_mesh(true)
	multimesh.mesh = _block_mesh
	_apply_mode()


# The block: a unit square (two triangles). The moth: the right triangle
# (0,0) (1,0) (0,1), i.e. (x-5,y-10) (x+2,y-10) (x-5,y-3) at leg 7, carrying
# insect.png's UV (0,0) (0.4375,0) (0,0.4375).
static func _unit_mesh(tri: bool) -> ArrayMesh:
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	if tri:
		v = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 1, 0)])
		uv = PackedVector2Array([Vector2(0, 0), Vector2(0.4375, 0), Vector2(0, 0.4375)])
	else:
		v = PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(1, 1, 0),
			Vector3(0, 0, 0), Vector3(1, 1, 0), Vector3(0, 1, 0)])
		uv.resize(6)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = v
	arrays[Mesh.ARRAY_TEX_UV] = uv
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return m


func _apply_mode() -> void:
	_mat.set_shader_parameter("anchor", SwarmMarks.ANCHOR)
	if moth:
		var tex := _moth_texture()
		if tex != null:
			_mat.set_shader_parameter("leg", SwarmMarks.MOTH)
			_mat.set_shader_parameter("min_px", 0.0)
			_mat.set_shader_parameter("moth", true)
			_mat.set_shader_parameter("moth_tex", tex)
			multimesh.mesh = _moth_mesh
			return
	_mat.set_shader_parameter("leg", SwarmMarks.BLOCK)
	_mat.set_shader_parameter("min_px", 1.0)
	_mat.set_shader_parameter("moth", false)
	multimesh.mesh = _block_mesh


static var _moth_tex: ImageTexture = null


# insect.png with its alpha thresholded at 127: the moth is a silhouette.
static func _moth_texture() -> ImageTexture:
	if _moth_tex != null:
		return _moth_tex
	if not FileAccess.file_exists(SwarmMarks.MOTH_PATH):
		return null
	var img := Image.load_from_file(SwarmMarks.MOTH_PATH)
	if img == null:
		return null
	img.convert(Image.FORMAT_RGBA8)
	for y in range(img.get_height()):
		for x in range(img.get_width()):
			var c := img.get_pixel(x, y)
			img.set_pixel(x, y, Color(1.0, 1.0, 1.0, 1.0 if c.a > 0.5 else 0.0))
	_moth_tex = ImageTexture.create_from_image(img)
	return _moth_tex


# One mark per ENGINE point on the FLAT world (x, y in 1/512 cell units, z
# raw altitude), in that colour (authored sRGB, as the 2D marks drew it). Each
# point goes through Main._shot_world_pos's arithmetic in the same order
# (SpellShot.units_to_cell_f / units_to_alt, then GlobeMesh.flat_pos) with the
# projection's statics read once, so the world point is identical to the bit
# (tests/perf_fastpath_tests.gd) — under three swarms (1,080 marks a tick)
# the per-mark call chain was the whole cost. The buffer goes over in one call.
func set_marks_units(xs: PackedInt32Array, ys: PackedInt32Array, zs: PackedInt32Array,
		cols: PackedColorArray, want_moth: bool) -> void:
	const GM = preload("res://render/GlobeMesh.gd")
	const PW = preload("res://sim/World.gd")
	var cnt := xs.size()
	_reserve(cnt, want_moth)
	var n := float(PW.SIZE)
	var half := n * 0.5
	var ox := GM.origin.x
	var oy := GM.origin.y
	var fwx := GM.curve_fwd.x
	var fwy := GM.curve_fwd.y
	var k := GM.curve_k
	var sp := GM.curve_sinp
	var cp := GM.curve_cosp
	for i in range(cnt):
		var fx := float(posmod(xs[i], 65536)) / float(512)
		var fy := float(posmod(ys[i], 65536)) / float(512)
		var h := float(zs[i]) / float(1) / float(PW.MAX_ALT) * GM.FLAT_HEIGHT_WU
		var dx := fposmod(fx - ox + half, n) - half
		var dy := fposmod(fy - oy + half, n) - half
		var drop := 0.0
		if k > 0.0:
			var rx := dx * fwy - dy * fwx
			var along := dx * fwx + dy * fwy
			var zv := cp * along - sp * h
			drop = k * (rx * rx + zv * zv)
		var p := Vector3(ox + dx - drop * sp * fwx, h - drop * cp, -(oy + dy) + drop * sp * fwy)
		_put(i, p, cols[i])
	_send(cnt)


# One mark per world point (the globe projection's path).
func set_marks(pts: PackedVector3Array, cols: PackedColorArray, want_moth: bool) -> void:
	var cnt := pts.size()
	_reserve(cnt, want_moth)
	for i in range(cnt):
		_put(i, pts[i], cols[i])
	_send(cnt)


# The world point instance i is drawn at (what the buffer holds).
func mark_point(i: int) -> Vector3:
	var b := i * FLOATS
	return Vector3(_buf[b + 3], _buf[b + 7], _buf[b + 11])


func _reserve(cnt: int, want_moth: bool) -> void:
	if want_moth != moth:
		moth = want_moth
		_apply_mode()
	if multimesh.instance_count < cnt:
		var old := multimesh.instance_count
		multimesh.instance_count = maxi(cnt, old * 2)
		_buf.resize(multimesh.instance_count * FLOATS)
		# Identity bases once; only the origin and colour change per tick.
		for i in range(old, multimesh.instance_count):
			var b := i * FLOATS
			for j in range(FLOATS):
				_buf[b + j] = 1.0 if j == 0 or j == 5 or j == 10 else 0.0


func _put(i: int, p: Vector3, c: Color) -> void:
	var b := i * FLOATS
	_buf[b + 3] = p.x
	_buf[b + 7] = p.y
	_buf[b + 11] = p.z
	_buf[b + 12] = c.r
	_buf[b + 13] = c.g
	_buf[b + 14] = c.b
	_buf[b + 15] = c.a


func _send(cnt: int) -> void:
	if cnt > 0:
		multimesh.buffer = _buf
	multimesh.visible_instance_count = cnt
	count = cnt


func clear() -> void:
	multimesh.visible_instance_count = 0
	count = 0
