extends Node2D
#
# THE BUILDING DISCOVERY FLIGHT — block 0x986ba0, start FUN_004819c0, stepper
# FUN_004839f0 (worship.md §5.7, discovery_swirl.md §7). The granted building's
# 3D MODEL leaves the Discovery's screen point, grows while it flies to the middle
# of the 3D view, EXPLODES into its faces, falls back together, spins whole, and
# then peels apart for the last time: faces come off a few a frame and fly to the
# building's tile on the buildings page, shrinking to nothing.
#
# The script is {0,0} {2,18} {4,22} {5,30} {6,100}; slot 0 never runs, so the
# stages last 19 / 23 / 31 frames and the last up to 101:
#   op 2  source -> view centre, scale 8 -> 40; the faces are pushed out along the
#         bearing of their first vertex by R (0 -> 700 model units) and TUMBLE
#   op 4  the faces fall back: push, rotations and bearing offset decay to rest
#   op 5  spin rate 0xb6, -8 a frame, drawn whole
#   op 6  0xcd; t = tick - 12; every face is flag-2 at t = 0 and PEELS on the
#         engine's own schedule (sim/DiscoveryPeel.gd, the per-face t table held
#         to the d1_disc_detach oracle): at most four a draw, each detaching the
#         step after its flag-4 draw, frozen yaw, drawn at spin 9..1 - scaled
#         `scale - scale/spin`, shifted `(dst - v0) * (11 - spin) * 0.1` toward
#         the tile, tumbling; invisible at 0. The step that detaches the LAST
#         face jumps the run-out to tick 90; t == 30 (the Discovery's countdown
#         cut, `landed`) runs only if the stage gets there first - types 3, 5, 8,
#         13..16.
#
# THE MATRICES ARE THE ENGINE'S (docs/engine/decodes/render_ui_r1.md 5, held
# to oracles r1_face_tumble / r1_face_push through render/EngineMatrix.gd): the
# tumble is Rz(+6) . Rx(+4) . Ry(+2) in model axes (rot[0] is the +2 slot,
# turned about the VERTICAL first), the push is the integer face push (outward
# through the first vertex, turned by MINUS `off`), and the view is
# X(pitch) . Ry(yaw) applied to the MODEL — pitch swinging 0x600 (straight
# down) -> 0x7a4 over op 2 — under a camera that looks straight down -z, as
# the engine's screen projection `(cx + x', cy - y')` does. Everything is built
# in engine axes and conjugated by the loader's x mirror (EngineMatrix.to_mesh);
# the view side also flips z (EngineMatrix.F: the engine's viewer is at -z').
#
# THE SIZE IS DECODED (2026-10-24): FUN_00472da0 (whole) and FUN_00473210
# (faces) put every vertex of the shape, in its OWN raw units, at
# `cx + x' * scale * (1/256)` (fild of x'*scale [0x87ca60], fmul float
# 0x58f48c = 0.00390625, fiadd cx; 0x472eea..0x472f35, 0x473749) — straight
# screen pixels, with NO resolution term: the same 40/256 = 0.156 px per raw
# unit at 640x480, 720p or 1080p (discovery_swirl.md 7.2, "Screen space vs
# world space"). The help window's pictures use the same routine
# (ui/EncyclopaediaModels.gd). Until then this drew a fitted 51.7 px per WORLD
# unit on a 2-unit footprint, which made every building the same ~100 px wide
# whatever its real size; the temple is 1.9x that.
#
# Drawn by a private SubViewport (transparent, its own World3D, the size of the
# overlay) so it sits in the unscaled-pixel overlay with the other ribbons; the
# model's materials are duplicated with the flat-world curvature OFF (curve_k =
# 0), since the shared ones are driven by the main camera. Stepped per DRAWN frame
# on sim/DrawClock.gd (20 Hz while it lives).

signal sound(id: int)
signal tab_press                       # FUN_0044bb50 as the last stage begins
signal landed                          # D[+0x7a] = 1: the t == 30 countdown cut
signal finished

const DrawClock = preload("res://sim/DrawClock.gd")
const DiscoveryPeel = preload("res://sim/DiscoveryPeel.gd")
const EM = preload("res://render/EngineMatrix.gd")

const SCRIPT := [[0, 0], [2, 18], [4, 22], [5, 30], [6, 100]]
const SCALE_START := 8                 # +0x35, `scale/256` px per model unit
const SCALE_PEAK := 40
const SPIN_OP2 := 0x38
const SPIN_OP5 := 0xb6
const SPIN_MIN := -0x111
const PUSH_PEAK := 700.0               # R's target in op 2, model units
const PITCH_START := 0x600             # view +0x3b at the start (FUN_004819c0)
const PITCH_END := 0x7a4               # op 2: pitch += (0x7a4 - pitch) / n
const CAM_Z := 50.0                    # the orthographic camera's distance (ours)
const DEPART_TICK := DiscoveryPeel.DEPART_TICK
const SND_START := 0xcc                # DISCOBLDG_START
const SND_PATH := 0xcb                 # DISCOBLDG, played with it
const SND_CIRC := 0xce                 # DISCOBLDG_CIRC, op 2's first frame
const SND_END := 0xcd                  # DISCOBLDG_END, op 6's first frame
const PX_PER_SCALE := 1.0 / 256.0      # float 0x58f48c: px per raw unit per scale step
const MODEL_SIZE := 2.0                # footprint we build the meshes at (ours; cancels out)

var models = null                      # ModelLoader
var model := ""
var gid := 0                           # the building type (the peel table's key)
var src := Vector2i.ZERO
var vc := Vector2i.ZERO                # the 3D view's centre
var dst := Vector2i.ZERO               # the building's tile centre
var disc_id := -1
var view_size := Vector2i(1280, 720)
var hold_step := -1                    # verification: freeze after this many steps
var _steps := 0
var cut_enabled := true                # false in network play (`!network`)

var _stage := 0
var _tick := 0
var _adv := true
var _done := false
var _yaw := 0                          # 2048ths of a turn
var _pitch := PITCH_START
var _spin := 0
var _scale := SCALE_START
var _pos := Vector2.ZERO
var _tumble := false
var _push_r := 0.0                     # R, the shared push
var _jumped := false
var _vp: SubViewport = null
var _cam: Camera3D = null
var _pivot: Node3D = null
var _fly: Node3D = null
var _units := 0.0                      # world units per model unit
var _faces: Array = []                 # per face, in the engine's face order
var _t_list: Array = []                # the peel table for this type


# One face's state: {node, centre, v0, push, rot[3], off, spin_v, state,
# t_f, age, frozen_yaw, s0, sv0, depth}. state 0 = attached, 1 = held (flag 2),
# 2 = detached (flag 1).
const ATTACHED := 0
const HELD := 1
const DETACHED := 2


func _ready() -> void:
	_pos = Vector2(src)
	_build_viewport()
	sound.emit(SND_START)
	sound.emit(SND_PATH)


func _build_viewport() -> void:
	_t_list = DiscoveryPeel.faces_for(gid)
	if models == null or model == "" or not models.has_model(model):
		# No model to draw (a headless test, a missing asset): the peel's
		# stage machine still runs over the engine's face table, so the sim
		# coupling (the t == 30 cut) does not depend on a picture.
		for t_f in _t_list:
			_faces.append({"node": null, "centre": Vector3.ZERO, "v0": Vector3.ZERO,
				"push": 0.0, "rot": [0, 0, 0], "off": 0, "spin_v": 0, "state": ATTACHED,
				"t_f": int(t_f), "age": 0, "frozen_yaw": 0, "s0": Vector2.ZERO,
				"sv0": Vector2.ZERO, "depth": 0.0})
		return
	_vp = SubViewport.new()
	_vp.size = view_size
	_vp.transparent_bg = true
	_vp.own_world_3d = true
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(_vp)
	_cam = Camera3D.new()
	_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	_cam.keep_aspect = Camera3D.KEEP_HEIGHT
	_units = models.unit_scale(model, MODEL_SIZE)
	_cam.size = float(view_size.y) / mesh_px_per_unit(_units)
	_cam.near = 0.1
	_cam.far = CAM_Z * 2.0
	_vp.add_child(_cam)
	# Straight down -z, y up: the engine projects the turned model straight onto
	# the screen, x' right and y' up (`cx + x'.s/256, cy - y'.s/256`).
	_cam.position = Vector3(0.0, 0.0, CAM_Z)
	_pivot = Node3D.new()
	_vp.add_child(_pivot)
	_fly = Node3D.new()
	_vp.add_child(_fly)
	var pieces: Array = models.ordered_pieces(model, MODEL_SIZE)
	var mats := {}
	var rng := RandomNumberGenerator.new()
	rng.seed = 0x5eed + gid
	for i in range(pieces.size()):
		var p: Dictionary = pieces[i]
		var f := {"node": null, "centre": p["centre"], "v0": p["v0"], "push": 0.0,
			"rot": [rng.randi() & 0x7ff, rng.randi() & 0x7ff, rng.randi() & 0x7ff],
			"off": 0, "spin_v": rng.randi() % 34, "state": ATTACHED,
			"t_f": int(_t_list[i]) if i < _t_list.size()
				else (int(_t_list.back()) if not _t_list.is_empty() else -1),
			"age": 0, "frozen_yaw": 0, "s0": Vector2.ZERO, "sv0": Vector2.ZERO,
			"depth": 0.0}
		var mesh: ArrayMesh = p["mesh"]
		if mesh != null:
			var mi := MeshInstance3D.new()
			mi.mesh = mesh
			var m = mesh.surface_get_material(0)
			if m is ShaderMaterial:
				if not mats.has(m):
					var d: ShaderMaterial = (m as ShaderMaterial).duplicate()
					d.set_shader_parameter("curve_k", 0.0)
					# 0x472da0 shades from the face's light byte with no
					# distance haze (as EncyclopaediaModels); left on, the
					# fade measured our CAM_Z = 50 camera and every face
					# landed at the floor shade, near black.
					d.set_shader_parameter("fade_enabled", false)
					mats[m] = d
				mi.set_surface_override_material(0, mats[m])
			_pivot.add_child(mi)
			f["node"] = mi
		_faces.append(f)
	_layout()


func _process(_delta: float) -> void:
	if _done:
		return
	if DrawClock.steps > 0:
		if hold_step < 0:
			_steps += 1
			step_once()
		else:
			# Verification (--building-flight G,tick,hold): run up to 6 steps a
			# frame until `hold_step` steps have been taken, then freeze, so a
			# mid-flight frame can be photographed without waiting on the clock.
			for _i in range(6):
				if _steps < hold_step:
					_steps += 1
					step_once()
	queue_redraw()


# Screen px per RAW shape unit at engine scale s (FUN_00472da0): s / 256.
static func px_per_raw(s: int) -> float:
	return float(s) * PX_PER_SCALE


# Screen px per MESH unit at the peak scale (pivot scale 1), for meshes built
# with `units` mesh units per raw unit (ModelLoader.unit_scale).
static func mesh_px_per_unit(units: float) -> float:
	return px_per_raw(SCALE_PEAK) / maxf(units, 1e-9)


# The world point on the model's own depth plane that projects to screen point `p`.
func _world_at(p: Vector2, depth: float) -> Vector3:
	return _cam.project_position(p, depth)


func _target_depth() -> float:
	return CAM_Z


# The whole model's basis in our view space: F . X(pitch) . Ry(yaw) . S.
static func view_basis(yaw: int, pitch: int) -> Basis:
	return EM.F * EM.flight_view(yaw, pitch) * EM.S


# Pivot placement: the model's ORIGIN lands on the view point `_pos` (the
# engine adds cx/cy to the turned vertex), the whole model scaled by scale/40.
func _layout() -> void:
	if _pivot == null or _cam == null:
		return
	var s := float(_scale) / float(SCALE_PEAK)
	_pivot.basis = view_basis(_yaw, _pitch).scaled(Vector3.ONE * s)
	_pivot.position = _world_at(_pos, _target_depth())
	for f in _faces:
		if int(f["state"]) == DETACHED:
			continue
		_place_attached(f)


# A face's tumble, Z(+6) . X(+4) . Y(+2) in engine axes, as it acts on our mesh.
func _tumble_basis(f: Dictionary) -> Basis:
	var r: Array = f["rot"]
	return EM.to_mesh(EM.face_tumble(int(r[0]), int(r[1]), int(r[2])))


# An attached face: pushed along the bearing of its first vertex (minus the
# offset) by the engine's integer face push, then tumbled about its centroid.
# Mesh units are raw units * _units with x mirrored, so the raw first vertex is
# (-v0.x, v0.z) / _units and the push comes back as (-dx, dz) * _units.
func _place_attached(f: Dictionary) -> void:
	var node: Node3D = f["node"]
	if node == null:
		return
	var c: Vector3 = f["centre"]
	var v0: Vector3 = f["v0"]
	var push := int(round(float(f["push"])))
	var pos := c
	if push != 0 and _units > 0.0:
		var d: Vector2i = EM.face_push(int(round(-v0.x / _units)), int(round(v0.z / _units)),
			push, int(f["off"]) & 0x7ff)
		pos += Vector3(-float(d.x), 0.0, float(d.y)) * _units
	node.position = pos
	node.basis = _tumble_basis(f)


# ONE stepper pass (the stage machine of discovery_swirl.md §1.2).
func step_once() -> void:
	if _done:
		return
	if _adv:
		_adv = false
		_stage += 1
		_tick = 0
		if _stage >= SCRIPT.size():
			_finish()
			return
	var op: int = int(SCRIPT[_stage][0])
	var dur: int = int(SCRIPT[_stage][1])
	var n := dur - _tick + 1                         # frames left, this one included
	var next_tick_floor := -1
	match op:
		2:
			if _tick == 0:
				_spin = SPIN_OP2
				_push_r = 0.0
				sound.emit(SND_CIRC)
			else:
				_scale += (SCALE_PEAK - _scale) / n
				_pos.x += (float(vc.x) - _pos.x) / float(n)
				_pos.y += (float(vc.y) - _pos.y) / float(n)
				_push_r += (PUSH_PEAK - _push_r) / float(n)
				_pitch += (PITCH_END - _pitch) / n       # 0x600 -> 0x7a4
			_tumble = true
			if _tick >= dur:
				_adv = true
		4:
			_tumble = false
			_spin += (SPIN_OP2 - _spin) / n
			for f in _faces:
				f["push"] = float(f["push"]) - float(f["push"]) / float(n)
				var r: Array = f["rot"]
				for k in range(3):
					r[k] = (int(r[k]) + (0x800 - int(r[k])) / n) & 0x7ff
				f["spin_v"] = 0
				f["off"] = int(f["off"]) - int(f["off"]) / n
			if _tick >= dur:
				_adv = true
		5:
			if _tick == 0:
				_spin = SPIN_OP5
				for f in _faces:                 # the exploded faces are home
					f["push"] = 0.0
					f["rot"] = [0, 0, 0]
					f["off"] = 0
			else:
				_spin -= 8
			if _tick >= dur:
				_adv = true
		6:
			next_tick_floor = _stage6(dur)
	if _tumble:
		for i in range(_faces.size()):
			var f: Dictionary = _faces[i]
			f["push"] = _push_r
			var r: Array = f["rot"]
			r[0] = (int(r[0]) + (i & 15) * 2 + 2) & 0x7ff
			r[2] = (int(r[2]) + ((i + 5) & 15) + 1) & 0x7ff
			r[1] = (int(r[1]) + ((i - 7) & 15) * 2 + 2) & 0x7ff
			f["off"] = (int(f["off"]) + int(f["spin_v"])) & 0x7ff
	_tick += 1
	if next_tick_floor >= 0:
		_tick = maxi(_tick, next_tick_floor)         # `tick = max(tick, dur - 10)`
	_yaw = (_yaw + _spin) & 0x7ff
	_layout()
	_fly_faces()


# Stage 6, one step. Returns the tick floor of the run-out jump, or -1.
func _stage6(dur: int) -> int:
	var t := _tick - DEPART_TICK
	var floor_tick := -1
	if _tick == 0:
		sound.emit(SND_END)
		tab_press.emit()
	if t == 0:
		for f in _faces:
			f["state"] = HELD                          # flag 2, push = -16384
	if t >= 0:
		var detached_now := 0
		var all_gone := true
		for i in range(_faces.size()):
			var f: Dictionary = _faces[i]
			if int(f["state"]) == HELD and DiscoveryPeel.detach_step(int(f["t_f"])) == t:
				_detach(f)
				detached_now += 1
			if int(f["state"]) == DETACHED:
				_step_detached(f, i)
			else:
				all_gone = false
		# The last detachment (or no faces at all, at t = 0) jumps the run-out.
		if all_gone and not _jumped:
			_jumped = true
			floor_tick = dur - 10
		if t == DiscoveryPeel.CUT_T and cut_enabled:
			landed.emit()
	if _tick >= dur:
		_adv = true
	_spin = maxi(_spin - 6, SPIN_MIN) if t >= 0 else _spin
	return floor_tick


# flag 4 -> flag 1: frozen yaw, spin 10 (decremented in the same step by
# _step_detached). Its rest position on screen is taken here, at scale 40.
func _detach(f: Dictionary) -> void:
	f["state"] = DETACHED
	f["age"] = 0
	f["frozen_yaw"] = _yaw
	var node: Node3D = f["node"]
	if node == null:
		return
	var depth := _target_depth()
	var c: Vector3 = f["centre"]
	var v0: Vector3 = f["v0"]
	f["s0"] = _cam.unproject_position(_pivot.global_transform * c)
	f["sv0"] = _cam.unproject_position(_pivot.global_transform * v0)
	f["depth"] = depth
	node.get_parent().remove_child(node)
	_fly.add_child(node)
	# `rots += (i&15)*8+8, ((i+5)&15)*8+8, ((i-7)&15)*8+8` happens in the step.


func _step_detached(f: Dictionary, i: int) -> void:
	var r: Array = f["rot"]
	r[0] = (int(r[0]) + (i & 15) * 8 + 8) & 0x7ff
	r[1] = (int(r[1]) + ((i + 5) & 15) * 8 + 8) & 0x7ff
	r[2] = (int(r[2]) + ((i - 7) & 15) * 8 + 8) & 0x7ff
	# age 0 is the detaching step: spin 10 is set then decremented -> 9.
	f["spin_now"] = DiscoveryPeel.spin_at(int(f["age"]))
	f["age"] = int(f["age"]) + 1


# Place every detached face for this draw: `scale - scale/spin` of the view
# scale, shifted `(dst - v0) * (11 - spin) * 0.1`; invisible at spin 0.
func _fly_faces() -> void:
	if _cam == null:
		return
	for f in _faces:
		if int(f["state"]) != DETACHED:
			continue
		var node: Node3D = f["node"]
		if node == null:
			continue
		var k := int(f.get("spin_now", 9))
		if k <= 0:
			node.visible = false
			continue
		var sc := SCALE_PEAK - SCALE_PEAK / k           # integer, as the engine's
		var shrink := float(sc) / float(SCALE_PEAK)
		var frac := float(11 - k) * 0.1
		var centre := Vector2(vc) + ((f["s0"] as Vector2) - Vector2(vc)) * shrink \
			+ (Vector2(dst) - (f["sv0"] as Vector2)) * frac
		node.global_position = _world_at(centre, float(f["depth"]))
		# A detached face uses X(view pitch) . Ry(off) with off = its frozen yaw
		# (0x4735f4..0x473632), then its own tumble.
		node.basis = (view_basis(int(f["frozen_yaw"]) & 0x7ff, _pitch)
			* _tumble_basis(f)).scaled(Vector3.ONE * shrink)
		node.visible = true


func _finish() -> void:
	_done = true
	finished.emit()
	queue_free()


func _draw() -> void:
	if _done or _vp == null or _stage < 1:
		return
	draw_texture_rect(_vp.get_texture(), Rect2(Vector2.ZERO, Vector2(view_size)), false)
