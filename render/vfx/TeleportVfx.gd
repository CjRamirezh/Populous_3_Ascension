extends "res://render/BlastVfx.gd"
#
# THE ASCENSION LOOK OF TELEPORT (OURS). Settings.teleport_vfx:
#   "original"  the decoded beam: a sphere of 35 white sparkles (effect 72,
#               sprite 1210..) sinking 0x100 a turn onto the target from
#               0x800, then the shaman put down there with 81 dust puffs left
#               on the cell she came from (Main)
#   "flash"     the original sphere, plus a DEPARTURE (the light gathers in on
#               her, a column shoots up, a ring pulls in) and an ARRIVAL (a
#               flash, a column fading, a ring running out, sparks)
#   "beam"      flash, with the sinking sphere redrawn as a shaft of light
#               coming down out of the sky: a bright head riding the sphere's
#               own decoded height, the shaft above it, a pool of light
#               gathering on the target as it nears, held until she arrives
# The dust puffs stay the original's in every variant. Built on BlastVfx's
# billboards, particles and item animator; render/vfx/PeopleVfx.gd drives it
# on the game clock.
#
# RENDER ONLY. When she goes, where she lands and the beam's height each turn
# are the sim's (sim/PersonSpells.gd _teleport_turn, Main._teleport_beams).

const VfxMesh = preload("res://render/vfx/VfxMesh.gd")

const C_CORE := Color(0.92, 0.97, 1.0)
const C_BLUE := Color(0.45, 0.68, 1.0)
const BEAM_HOLD_S := 1.6            # after landing, at most this long for her

# beam state
var _pos_of: Callable               # z units -> world point over the target
var _beam: Dictionary = {}          # Main's entry (read only): its "z" each turn
var _turn_s := 0.083
var _z_seen := -1
var _z_t := 0.0
var _landed := false
var _land_t := 0.0
var _released := false
var _shaft: MeshInstance3D = null
var _shaft_mat: ShaderMaterial = null
var _head: MeshInstance3D = null
var _head_mat: ShaderMaterial = null
var _pool_mat: ShaderMaterial = null
var _pool: MeshInstance3D = null
var _world: PopWorld = null
var _gx := 0
var _gy := 0
var _top := 0x800
var _ground := 0


static func _vfx_material(name: String) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = load("res://render/vfx/%s.gdshader" % name)
	return m


# --- departure and arrival ------------------------------------------------------

static func make_depart(world: PopWorld, fx: float, fy: float, warm := Vector3.INF) -> Node3D:
	var n: Node3D = new()
	n.set("warm_at", warm)
	n.call("_build_jump", world, fx, fy, true)
	return n


static func make_arrive(world: PopWorld, fx: float, fy: float, warm := Vector3.INF) -> Node3D:
	var n: Node3D = new()
	n.set("warm_at", warm)
	n.call("_build_jump", world, fx, fy, false)
	return n


func _build_jump(world: PopWorld, fx: float, fy: float, depart: bool) -> void:
	variant = "depart" if depart else "arrive"
	_rng.seed = int(fx * 97.0) + int(fy * 13.0)
	position = VfxMesh.centre_of(world, fx, fy) if warm_at == Vector3.INF else warm_at
	# 1. The flash: gathers in to a point on departure, bursts out on arrival.
	var fm := _vfx_material("people_flash")
	fm.set_shader_parameter("intensity", 1.8)
	fm.set_shader_parameter("rays", 0.7)
	fm.set_shader_parameter("ray_count", 2.0)
	fm.set_shader_parameter("c_hot", C_CORE)
	fm.set_shader_parameter("c_rim", C_BLUE)
	fm.set_shader_parameter("implode", 1.0 if depart else 0.0)
	if depart:
		_item(_billboard(fm, 1.0), fm, 0.5, 2.6, 0.3, 0.4, 0.45, 1.5)
	else:
		_item(_billboard(fm, 1.0), fm, 0.5, 0.5, 2.6, 0.4, 0.45, 2.0)
	# 2. The column: shoots up out of the departure, stands and thins on the
	# arrival.
	var pm := _vfx_material("people_pillar")
	pm.set_shader_parameter("width", 0.5 if depart else 0.7)
	pm.set_shader_parameter("height", 6.0 if depart else 3.5)
	pm.set_shader_parameter("grow", 0.3 if depart else 0.05)
	pm.set_shader_parameter("intensity", 1.6)
	pm.set_shader_parameter("streak_dir", 1.0 if depart else -1.0)
	pm.set_shader_parameter("c_core", C_CORE)
	pm.set_shader_parameter("c_edge", C_BLUE)
	_item(_billboard(pm, 1.0), pm, 0.9 if depart else 1.0, 1.0, 1.0, 0.0, 0.0, 1.0)
	# 3. The ground ring: pulls in on her as she goes, runs out as she lands.
	var gm := _vfx_material("people_ground")
	gm.set_shader_parameter("mode", 0.0)
	gm.set_shader_parameter("radius", 1.5)
	gm.set_shader_parameter("contract", 1.0 if depart else 0.0)
	gm.set_shader_parameter("c_ring", C_BLUE)
	gm.set_shader_parameter("c_inner", C_CORE)
	gm.set_shader_parameter("intensity", 1.3)
	var mi := MeshInstance3D.new()
	if warm_at == Vector3.INF and GlobeMesh.flat:
		mi.mesh = VfxMesh.disc(world, fx, fy, 1.5)
	else:
		mi.mesh = _quad_mesh()
		mi.scale = Vector3.ONE * 0.01
	mi.material_override = gm
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 40.0
	add_child(mi)
	var d := _item(mi, gm, 0.55 if depart else 0.75, 1.0, 1.0, 0.0, 0.0, 1.0)
	d["ring"] = true
	# 4. Sparks: streaming UP after her as she goes, bursting out as she lands.
	var sp := ParticleProcessMaterial.new()
	sp.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
	sp.emission_ring_axis = Vector3(0, 1, 0)
	sp.emission_ring_radius = 0.35 if depart else 0.15
	sp.emission_ring_inner_radius = 0.0
	sp.emission_ring_height = 0.1
	sp.direction = Vector3(0, 1, 0)
	sp.spread = 15.0 if depart else 70.0
	sp.initial_velocity_min = 2.0 if depart else 1.0
	sp.initial_velocity_max = 5.0 if depart else 2.8
	sp.gravity = Vector3(0, 1.5, 0) if depart else Vector3(0, -2.5, 0)
	sp.scale_min = 0.5
	sp.scale_max = 1.0
	sp.color_ramp = _ramp([Color(1, 1, 1, 1), Color(0.6, 0.8, 1.0, 0.9),
			Color(0.3, 0.5, 1.0, 0.0)], [0.0, 0.35, 1.0])
	var spp := _particles(32, 0.9, true, sp, 0.08, false, true)
	spp.explosiveness = 0.75
	spp.position = Vector3(0, 0.1, 0)
	spp.emitting = true
	total = 1.0
	for it in _items:
		total = maxf(total, float(it["life"]))
	total += 0.05
	_apply_items()


# --- the beam -------------------------------------------------------------------

# `pos_of(z)` = the world point over the target at engine height z (Main's
# _shot_world_pos of the target cell); `beam` = Main's _teleport_beams entry,
# read for its "z" (which the sim steps once a turn) and nothing else.
static func make_beam(world: PopWorld, gx: int, gy: int, beam: Dictionary,
		pos_of: Callable, turn_s: float, ground_z: int, warm := Vector3.INF) -> Node3D:
	var n: Node3D = new()
	n.set("warm_at", warm)
	n.call("_build_beam", world, gx, gy, beam, pos_of, turn_s, ground_z)
	return n


func _build_beam(world: PopWorld, gx: int, gy: int, beam: Dictionary,
		pos_of: Callable, turn_s: float, ground_z: int) -> void:
	variant = "beam"
	_world = world
	_gx = gx
	_gy = gy
	_beam = beam
	_pos_of = pos_of
	_turn_s = maxf(turn_s, 0.01)
	_ground = ground_z
	_top = int(beam.get("z", 0x800))
	_z_seen = _top
	var warm := warm_at != Vector3.INF
	position = GlobeMesh.cell_pos(world, gx, gy) if not warm else warm_at
	# The shaft: a column standing on the head, up into the sky.
	_shaft_mat = _vfx_material("people_pillar")
	_shaft_mat.set_shader_parameter("width", 0.8)
	_shaft_mat.set_shader_parameter("height", 9.0)
	_shaft_mat.set_shader_parameter("grow", 0.001)
	_shaft_mat.set_shader_parameter("age", 0.2)
	_shaft_mat.set_shader_parameter("intensity", 0.75)
	_shaft_mat.set_shader_parameter("streak_dir", -1.0)
	_shaft_mat.set_shader_parameter("c_core", C_CORE)
	_shaft_mat.set_shader_parameter("c_edge", C_BLUE)
	_shaft = _billboard(_shaft_mat, 1.0)
	# The head: a bright orb riding the sphere's decoded height.
	_head_mat = _vfx_material("people_flash")
	_head_mat.set_shader_parameter("intensity", 1.4)
	_head_mat.set_shader_parameter("rays", 0.45)
	_head_mat.set_shader_parameter("ray_count", 2.0)
	_head_mat.set_shader_parameter("c_hot", C_CORE)
	_head_mat.set_shader_parameter("c_rim", C_BLUE)
	_head_mat.set_shader_parameter("age", 0.0)
	_head = _billboard(_head_mat, 2.2)
	# The pool on the target, brightening as the head comes down.
	_pool_mat = _vfx_material("people_ground")
	_pool_mat.set_shader_parameter("mode", 1.0)
	_pool_mat.set_shader_parameter("radius", 0.9)
	_pool_mat.set_shader_parameter("c_ring", C_BLUE)
	_pool_mat.set_shader_parameter("c_inner", C_CORE)
	_pool_mat.set_shader_parameter("intensity", 1.6)
	_pool_mat.set_shader_parameter("level", 0.0)
	_pool = MeshInstance3D.new()
	if not warm and GlobeMesh.flat:
		_pool.mesh = VfxMesh.disc(world, float(gx), float(gy), 0.9)
	else:
		_pool.mesh = _quad_mesh()
		_pool.scale = Vector3.ONE * 0.01
	_pool.material_override = _pool_mat
	_pool.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_pool.extra_cull_margin = 40.0
	add_child(_pool)
	total = 1e9
	_place_beam()


# Her arrival (or the hold running out): the shaft fades and the node goes.
func release() -> void:
	if not _released:
		_released = true
		_land_t = 0.0


func is_for(gx: int, gy: int) -> bool:
	return gx == _gx and gy == _gy


func _place_beam() -> void:
	if _world == null or not is_inside_tree():
		return
	if warm_at == Vector3.INF:
		position = GlobeMesh.cell_pos(_world, _gx, _gy)
	var zd: float
	if _landed:
		zd = float(_ground)
	else:
		var z := int(_beam.get("z", _z_seen))
		if z != _z_seen:
			_z_seen = z
			_z_t = 0.0
		# Between turns, run on toward the next step so the descent is smooth.
		zd = maxf(float(_ground), float(_z_seen) - 256.0 * clampf(_z_t / _turn_s, 0.0, 1.0))
	var head: Vector3 = _pos_of.call(int(zd)) if _pos_of.is_valid() else global_position
	if warm_at != Vector3.INF:
		head = warm_at
	_head.global_position = head + Vector3(0, 0.05, 0)
	_shaft.global_position = head
	var near := clampf(1.0 - (zd - float(_ground)) / maxf(float(_top - _ground), 1.0), 0.0, 1.0)
	var lvl := near * near
	if _landed:
		lvl = 1.0
	var out := 1.0
	if _released:
		out = clampf(1.0 - _land_t / 0.5, 0.0, 1.0)
	_pool_mat.set_shader_parameter("level", lvl * out)
	_pool_mat.set_shader_parameter("time_s", age)
	_shaft_mat.set_shader_parameter("intensity", 0.75 * out)
	_shaft_mat.set_shader_parameter("time_s", age)
	_head_mat.set_shader_parameter("intensity", (1.4 + 0.3 * sin(age * 25.0)) * out)
	_head_mat.set_shader_parameter("time_s", age)


func advance(dt: float) -> bool:
	if variant != "beam":
		return super.advance(dt)
	if not is_instance_valid(self):
		return false
	age += dt
	_z_t += dt
	# Main drops its entry the turn the sphere passes the ground (effect 69).
	if not _landed and (_beam.is_empty() or bool(_beam.get("__gone", false))):
		_landed = true
		_land_t = 0.0
	if _landed or _released:
		_land_t += dt
		if not _released and _land_t > BEAM_HOLD_S:
			release()
	_place_beam()
	if _released and _land_t > 0.5:
		queue_free()
		return false
	return true


# Re-placed every DRAWN frame too: the head and shaft must ride the camera's
# rebase and curvature as smoothly as the terrain under them.
func _process(_dt: float) -> void:
	if variant == "beam":
		_place_beam()


# Main tells the beam its entry is gone (the landing turn).
func land() -> void:
	if not _landed:
		_landed = true
		_land_t = 0.0
