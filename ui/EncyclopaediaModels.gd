extends Node
#
# THE ENCYCLOPAEDIA'S MODEL PICTURES — FUN_0045ddf0 kinds 1, 2, 5 and 6 drawn
# through FUN_00472da0 (docs/formats/encyclopaedia.md section 7, DECODED
# 2026-10-22, oracles enc_picture and enc_model_project).
#
# The engine does not use the 3D camera for these. FUN_00472da0 takes a view
# record {scale, yaw, pitch, cx, cy, shape}, builds
#
#     v' = P(pitch) . Y(yaw) . v           (identity 0x42a070, FUN_0047fab0
#                                           with -yaw about axis 2, FUN_0047f930)
#     screen = (cx + x' * scale / 256,  cy - y' * scale / 256)
#
# for every vertex v of the shape in its OWN units — an orthographic projection
# straight onto the screen, anchored on the shape's origin — and shades each
# face from the light table at its FACING-0 normal index (FACS +0x30), with no
# distance haze. So the lighting is welded to the model: the faces keep the
# shade they would have standing in the world at angle 0, however it turns.
#
# We render that with our ordinary meshes (render/ModelLoader.gd) in a
# SubViewport the size of the screen, with its own World3D:
#
#   * the camera is orthographic and carries the PITCH: its basis is
#     Rcam = D . P . F, where F = diag(-1, 1, 1) undoes ModelLoader's load-time
#     mirror and D = diag(1, 1, -1) turns the engine's into-the-screen z' into
#     Godot's -Z forward. D and F are both reflections, so Rcam is a rotation;
#   * each instance carries its YAW as N = F . Y . F (also a rotation) and is
#     translated so that the shape's raw origin lands on (cx, cy);
#   * the lighting stays in the model's frame: each instance gets its own
#     copies of the mesh's materials, with sun_dir = N . s0, where s0 is the
#     world sun expressed in mesh coordinates at facing 0 (the world places a
#     facing-0 model with basis diag(-1, 1, -1), Main.model_basis), haze off
#     and the curvature off (curve_k 0).
#
# Kind 6 draws eight shapes one after the other through the display list, so a
# later one is drawn over an earlier one: each instance sits one depth step
# nearer the camera than the one before. DECODED 2026-10-23 (encyclopaedia.md
# 7.3): the frame queue's pass FUN_0047c7e0 gives every queued primitive
# sz = 0.999 - n * 2^-14 in queue order under a LESSEQUAL z-buffer, so the
# later flush is nearer whatever the texture batching.

const ModelIds = preload("res://render/ModelIds.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")

const MESH_SIZE := 1.0           # the footprint we build the pane's meshes at (ours)
const DEPTH0 := 100.0            # the first view's distance from the camera (ours)
const DEPTH_STEP := 10.0         # each later view this much nearer (call order)
const SUN_WORLD := Vector3(0.5774, 0.5774, 0.5774)   # model.gdshader's default

var models = null                # render/ModelLoader.gd
var objs_world := 0              # LevelHeader.objs_world (header +97)
var local_tribe := 0             # [0x89c6f0]: owner-flagged tiles + this

var _vp: SubViewport
var _cam: Camera3D
var _nodes: Array = []           # MeshInstance3D pool
var _mats: Array = []            # per node: [[original, copy], ...]
var _keys: Array = []            # per node: "name#tribe" it was built for
var start_size := Vector2i(640, 480)   # set before add_child: the screen in px
var last_names: Array = []       # the objNNN each shown view resolved to (tests, logs)


func _ready() -> void:
	_build()


# Idempotent: present() calls it too, for a pane used before _ready has run.
func _build() -> void:
	if _vp != null:
		return
	_vp = SubViewport.new()
	_vp.own_world_3d = true
	_vp.transparent_bg = true
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vp.size = start_size
	add_child(_vp)
	_cam = Camera3D.new()
	_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	_cam.keep_aspect = Camera3D.KEEP_HEIGHT
	_cam.near = 0.05
	_cam.far = 500.0
	_vp.add_child(_cam)


func texture() -> Texture2D:
	return _vp.get_texture() if _vp != null else null


func idle() -> void:
	for n in _nodes:
		n.visible = false


# The rows of a 3x3 integer-free rotation (floats, from the engine's sine table).
static func _ang(a: int) -> Vector2:
	return Vector2(float(EnginePhysics.cos16(a)) / 65536.0,
		float(EnginePhysics.sin16(a)) / 65536.0)


# FUN_00472da0's matrix as rows: P(pitch) . Y(yaw). Y: x' = c x + s z,
# z' = -s x + c z. P: y' = c y - s z, z' = s y + c z. (Read back from the
# emulated 0x42a070 / 0x47fab0 / 0x47f930 at yaw 0/0x100/0x200, pitch
# 0/0x200/0x600/0x74a.)
static func view_rows(yaw: int, pitch: int) -> Array:
	var y := _ang(yaw)
	var p := _ang(pitch)
	var c := y.x
	var s := y.y
	var cp := p.x
	var sp := p.y
	# rows of Y
	var y0 := Vector3(c, 0.0, s)
	var y1 := Vector3(0.0, 1.0, 0.0)
	var y2 := Vector3(-s, 0.0, c)
	return [y0, y1 * cp - y2 * sp, y1 * sp + y2 * cp]


# One raw shape vertex to engine screen pixels (FUN_00472da0's vertex loop).
static func project(v: Vector3, view: Dictionary) -> Vector2:
	var r := view_rows(int(view["yaw"]), int(view["pitch"]))
	var k := float(view["scale"]) / 256.0
	return Vector2(float(view["cx"]) + (r[0] as Vector3).dot(v) * k,
		float(view["cy"]) - (r[1] as Vector3).dot(v) * k)


static func _basis_from_rows(r: Array) -> Basis:
	# Basis(a, b, c) takes COLUMNS, so feeding it rows builds the transpose.
	return Basis(r[0], r[1], r[2]).transposed()


# Rcam = D . P . F (rows), the camera's view rotation.
static func camera_rows(pitch: int) -> Array:
	var p := _ang(pitch)
	return [Vector3(-1.0, 0.0, 0.0), Vector3(0.0, p.x, -p.y), Vector3(0.0, -p.y, -p.x)]


# N = F . Y . F (rows), an instance's yaw in mesh coordinates.
static func instance_rows(yaw: int) -> Array:
	var y := _ang(yaw)
	return [Vector3(y.x, 0.0, -y.y), Vector3(0.0, 1.0, 0.0), Vector3(y.y, 0.0, y.x)]


# The model name a view's shape draws in this level's world, "" if none.
func model_name(shape: int) -> String:
	return ModelIds.name_of(ModelIds.world0_index(shape, objs_world))


# Lay the views out for a screen of `screen_px` pixels drawn at integer art
# scale `art` (engine px * art = screen px). Returns false if nothing drawable.
func present(views: Array, screen_px: Vector2i, art: int) -> bool:
	last_names = []
	_build()
	if models == null or views.is_empty():
		idle()
		return false
	if _vp.size != screen_px:
		_vp.size = screen_px
	var pitch := int(views[0]["pitch"])
	var ref_scale := maxf(1.0, float(views[0]["scale"]))
	var rc := camera_rows(pitch)
	var cam_b := _basis_from_rows(rc)
	var shown := 0
	for i in range(views.size()):
		var v: Dictionary = views[i]
		var name := model_name(int(v["shape"]))
		last_names.append(name)
		if name == "" or not models.has_model(name):
			continue
		var node := _node(shown, name)
		if node == null:
			continue
		var frame: Array = models.mesh_frame(name, MESH_SIZE)
		var origin: Vector3 = frame[0]
		var k: float = frame[1]
		# pixels per MESH unit: scale/256 px per raw unit, k mesh units per raw unit
		var ppu := ref_scale * float(art) / (256.0 * k)
		_cam.size = float(screen_px.y) / ppu
		var sc := float(v["scale"]) / ref_scale
		var n_b := _basis_from_rows(instance_rows(int(v["yaw"])))
		var m0 := Vector3(origin.x * k, -origin.y * k, -origin.z * k)
		var u := (float(v["cx"]) * art - screen_px.x * 0.5) / ppu
		var w := (screen_px.y * 0.5 - float(v["cy"]) * art) / ppu
		var depth := DEPTH0 - DEPTH_STEP * float(i)
		node.transform = Transform3D(n_b.scaled(Vector3(sc, sc, sc)),
			cam_b * Vector3(u, w, -depth) - (n_b * m0) * sc)
		node.visible = true
		var sun := n_b * Vector3(-SUN_WORLD.x, SUN_WORLD.y, -SUN_WORLD.z)
		for pair in _mats[shown]:
			var copy: ShaderMaterial = pair[1]
			copy.set_shader_parameter("sun_dir", sun)
			# ANIBL fire panels slide on the shared material; follow them.
			var ofs = (pair[0] as ShaderMaterial).get_shader_parameter("uv_offset")
			if ofs != null:
				copy.set_shader_parameter("uv_offset", ofs)
		shown += 1
	for j in range(shown, _nodes.size()):
		_nodes[j].visible = false
	_cam.transform = Transform3D(cam_b, Vector3.ZERO)
	return shown > 0


# The camera and the slot-i node, for tests that unproject through them.
func camera() -> Camera3D:
	return _cam


func node(i: int) -> MeshInstance3D:
	return _nodes[i] if i < _nodes.size() else null


func _node(i: int, name: String) -> MeshInstance3D:
	while _nodes.size() <= i:
		var mi := MeshInstance3D.new()
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_vp.add_child(mi)
		_nodes.append(mi)
		_mats.append([])
		_keys.append("")
	var key := "%s#%d" % [name, local_tribe]
	var mi: MeshInstance3D = _nodes[i]
	if _keys[i] == key:
		return mi
	var mesh: ArrayMesh = models.mesh_for(name, MESH_SIZE, local_tribe)
	if mesh == null:
		return null
	mi.mesh = mesh
	var pairs: Array = []
	for s in range(mesh.get_surface_count()):
		var m = mesh.surface_get_material(s)
		if m is ShaderMaterial:
			var c: ShaderMaterial = (m as ShaderMaterial).duplicate()
			c.set_shader_parameter("fade_enabled", false)   # 0x472da0: no haze
			c.set_shader_parameter("curve_k", 0.0)          # nor the world's drop
			mi.set_surface_override_material(s, c)
			pairs.append([m, c])
		else:
			mi.set_surface_override_material(s, null)
	_mats[i] = pairs
	_keys[i] = key
	return mi
