extends "res://render/SwarmMarks3D.gd"
#
# THE ASCENSION LOOK OF SWARM (OURS). Settings.swarm_vfx = "flutter" | "cloud".
# Main feeds this the SAME per-tick mark points it feeds the decoded marks
# (render/SwarmMarks3D.gd, which this extends for its exact point arithmetic)
# and only one of the two draws. Render only: the insects' points, colours and
# hiding are the sim's (sim/Insects.gd); nothing here is read back.
#
# Per mark the mesh carries four insects, and (cloud) a second MultiMesh on
# the same buffer a haze puff and a ground shadow (render/swarm_insects.gdshader),
# so the swarm is one or two draw calls and the CPU work per tick is the
# parent's loop plus one velocity per mark:
#   flutter - 4 winged insects a mark (1,440 for a fresh swarm), buzzing, wings
#             flickering, gliding between turns;
#   cloud   - flutter + motion streaks + the dark haze + the ground shadow.
#
# Gliding: the sim moves the insects once a turn. Each mark's motion over the
# last turn (in ENGINE units, so a camera move, which re-seats every world
# point through the curvature drop, is never mistaken for flight) goes into the
# instance basis' x column, and the shader draws it that far behind its point,
# closing the gap across the turn: one turn of lag, no snapping.

const INSECT_SHADER = preload("res://render/swarm_insects.gdshader")
const TURN_S := 1.0 / 12.0            # TurnClock.PERIOD_S
const SUBS := 6                       # quads per mark (see the shader header)
const MAX_STEP := 2048                # a mark that jumps further did not fly

var variant := "cloud"
var _px := PackedInt32Array()
var _py := PackedInt32Array()
var _pz := PackedInt32Array()
var _vel := PackedVector3Array()
var _since := 0.0
# The haze and ground shadow draw from a second MultiMesh fed the same buffer,
# at a LOWER render priority: inside one MultiMesh instances draw in buffer
# order, so a haze quad sharing the insects' mesh greys every insect drawn
# before it. Under the insects, it only darkens what is behind them.
var _under: MultiMeshInstance3D = null
var _under_mat: ShaderMaterial = null


func _init() -> void:
	super()
	_mat.shader = INSECT_SHADER
	multimesh.mesh = _sub_mesh(0, 4)
	_under = MultiMeshInstance3D.new()
	_under.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_under.custom_aabb = custom_aabb
	_under_mat = ShaderMaterial.new()
	_under_mat.shader = INSECT_SHADER
	_under_mat.render_priority = -1
	_under.material_override = _under_mat
	_under.multimesh = MultiMesh.new()
	_under.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	_under.multimesh.use_custom_data = true
	_under.multimesh.mesh = _sub_mesh(4, SUBS)
	add_child(_under)
	set_variant(variant)


func set_variant(v: String) -> void:
	variant = v
	var cloud := v == "cloud"
	for m: ShaderMaterial in [_mat, _under_mat]:
		m.set_shader_parameter("streak", 1.0 if cloud else 0.0)
		m.set_shader_parameter("haze", 1.0 if cloud else 0.0)
		m.set_shader_parameter("shadow", 1.0 if cloud else 0.0)
		m.set_shader_parameter("turn_s", TURN_S)
	_under.visible = cloud


# The parent swaps meshes for the block/moth modes; this look has one mesh.
func _apply_mode() -> void:
	pass


static func _sub_mesh(from: int, to: int) -> ArrayMesh:
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	for s in range(from, to):
		for c in [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 0), Vector2(1, 1), Vector2(0, 1)]:
			v.append(Vector3(c.x, c.y, 0.0))
			uv.append(c)
			uv2.append(Vector2(float(s), 0.0))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = v
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return m


func set_marks_units(xs: PackedInt32Array, ys: PackedInt32Array, zs: PackedInt32Array,
		cols: PackedColorArray, want_moth: bool) -> void:
	if xs != _px or ys != _py or zs != _pz:
		var n := xs.size()
		_vel.resize(n)
		var old := _px.size()
		const GM = preload("res://render/GlobeMesh.gd")
		const PW = preload("res://sim/World.gd")
		var hk := GM.FLAT_HEIGHT_WU / float(PW.MAX_ALT)
		for i in range(n):
			var d := Vector3.ZERO
			if i < old:
				var dx := ((xs[i] - _px[i] + 32768) & 0xffff) - 32768
				var dy := ((ys[i] - _py[i] + 32768) & 0xffff) - 32768
				if absi(dx) < MAX_STEP and absi(dy) < MAX_STEP:
					d = Vector3(float(dx) / 512.0, float(zs[i] - _pz[i]) * hk, -float(dy) / 512.0)
			_vel[i] = d
		_px = xs.duplicate()
		_py = ys.duplicate()
		_pz = zs.duplicate()
		_since = 0.0
	super.set_marks_units(xs, ys, zs, cols, want_moth)


func set_marks(pts: PackedVector3Array, cols: PackedColorArray, want_moth: bool) -> void:
	_vel.resize(0)                         # the globe path: no glide
	super.set_marks(pts, cols, want_moth)


func _put(i: int, p: Vector3, c: Color) -> void:
	super._put(i, p, c)
	var d := _vel[i] if i < _vel.size() else Vector3.ZERO
	var b := i * FLOATS
	_buf[b] = d.x
	_buf[b + 4] = d.y
	_buf[b + 8] = d.z


func _send(cnt: int) -> void:
	super._send(cnt)
	if not _under.visible:
		return
	var mm := _under.multimesh
	if mm.instance_count != multimesh.instance_count:
		mm.instance_count = multimesh.instance_count
	if cnt > 0:
		mm.buffer = _buf
	mm.visible_instance_count = cnt


func clear() -> void:
	super.clear()
	_under.multimesh.visible_instance_count = 0


func _process(delta: float) -> void:
	_since += delta
	var b := clampf(_since / TURN_S, 0.0, 1.0)
	_mat.set_shader_parameter("blend", b)
	_under_mat.set_shader_parameter("blend", b)
