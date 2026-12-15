extends "res://render/BlastVfx.gd"
#
# THE ASCENSION LOOK OF CONVERT (OURS). Settings.convert_vfx:
#   "original"  the decoded effect-58 starburst at each conversion and the
#               spell's ring of white SPARKLEs, four a turn (Main)
#   "radiant"   each conversion becomes a column of warm light rising off the
#               new brave, a flash, a ring of light running out over the ground
#               and motes drifting up; the sparkle ring stays the original's
#   "halo"      radiant, and the spell's working area — the ring the sparkles
#               trace, 0x500 units = 2.5 cells round the target — is drawn as a
#               steady band of light on the ground with a low curtain of
#               rising light, for as long as the effect lives (its 18/22-turn
#               timer, re-armed by every conversion), in place of the sparkles
# Built on BlastVfx's billboards, particles and item animator; Main (through
# render/vfx/PeopleVfx.gd) drives it with advance(dt) on the game clock.
#
# RENDER ONLY. Who converts, when, and the brave who replaces the wild man are
# the sim's (sim/PersonSpells.gd, FUN_004d7fd0).

const VfxMesh = preload("res://render/vfx/VfxMesh.gd")

const C_CORE := Color(1.0, 0.97, 0.86)
const C_GOLD := Color(1.0, 0.74, 0.30)
const HALO_RADIUS := 2.5             # 0x500 units, the sparkle ring's radius
const HALO_FADE_S := 0.6

var _tribe := C_GOLD                 # the colour the light turns to (gold = none)
var _halo_mats: Array = []
var _level := 0.0
var _released := false
var _gx := 0
var _gy := 0
var _world: PopWorld = null


static func _vfx_material(name: String) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = load("res://render/vfx/%s.gdshader" % name)
	return m


static func make_burst(world: PopWorld, gx: int, gy: int, warm := Vector3.INF,
		tribe := C_GOLD) -> Node3D:
	var n: Node3D = new()
	n.set("warm_at", warm)
	n.set("_tribe", tribe)
	n.call("_build_burst", world, gx, gy)
	return n


# The tribe colour, lifted toward white so it reads as light.
static func _hot(c: Color) -> Color:
	return Color(c.r * c.r * 1.3 + 0.25, c.g * c.g * 1.3 + 0.25, c.b * c.b * 1.3 + 0.25)


func _build_burst(world: PopWorld, gx: int, gy: int) -> void:
	variant = "radiant"
	_rng.seed = gx * 313 + gy * 17 + 3
	position = GlobeMesh.cell_pos(world, gx, gy) if warm_at == Vector3.INF else warm_at
	var tc := _hot(_tribe)
	var neutral := _tribe == C_GOLD       # no tribe to turn to: stay warm
	var ash := Color(0.86, 0.84, 0.78)    # the wild man's pale, bare look
	# 1. The moment of conversion: a gentle flash, white at the heart and the
	# tribe's colour at the rim.
	var fm := _vfx_material("people_flash")
	fm.set_shader_parameter("intensity", 1.15)
	fm.set_shader_parameter("rays", 0.5)
	fm.set_shader_parameter("c_hot", C_CORE)
	fm.set_shader_parameter("c_rim", C_GOLD if neutral else tc)
	_item(_billboard(fm, 1.0), fm, 0.5, 0.6, 2.2, 0.35, 0.45, 2.0)
	# 2. The column of light rising off him: ash-white at first, turning to the
	# new tribe's colour as the conversion takes.
	var pm := _vfx_material("people_pillar")
	pm.set_shader_parameter("width", 0.8)
	pm.set_shader_parameter("height", 2.2)
	pm.set_shader_parameter("intensity", 1.1)
	pm.set_shader_parameter("c_core", C_CORE)
	pm.set_shader_parameter("c_edge", C_GOLD if neutral else ash)
	pm.set_shader_parameter("shift_on", 0.0 if neutral else 1.0)
	pm.set_shader_parameter("c_core2", C_CORE.lerp(tc, 0.35))
	pm.set_shader_parameter("c_edge2", tc)
	_item(_billboard(pm, 1.0), pm, 1.3, 1.0, 1.0, 0.0, 0.0, 1.0)
	# 3. The ring of light running out over the ground, in the new colour.
	_ground_ring(world, gx, gy, 1.4, 0.9, false, C_GOLD if neutral else tc)
	# 4. A soft burst of motes thrown up and out at the instant.
	var mp := ParticleProcessMaterial.new()
	mp.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	mp.emission_sphere_radius = 0.25
	mp.direction = Vector3(0, 1, 0)
	mp.spread = 35.0
	mp.initial_velocity_min = 0.5
	mp.initial_velocity_max = 1.6
	mp.gravity = Vector3(0, 0.3, 0)
	mp.damping_min = 0.3
	mp.damping_max = 0.8
	mp.scale_min = 0.5
	mp.scale_max = 1.0
	mp.color_ramp = _ramp([Color(1, 0.95, 0.8, 0.0), C_CORE, tc.lerp(Color.WHITE, 0.2),
			Color(tc.r, tc.g, tc.b, 0.0)], [0.0, 0.15, 0.55, 1.0])
	var pp := _particles(22, 1.3, true, mp, 0.08, false, true)
	pp.explosiveness = 0.6
	pp.position = Vector3(0, 0.15, 0)
	pp.emitting = true
	# 5. Sparkles that swirl up round him in a spiral, shifting from white to
	# the tribe's colour as they climb.
	var sp := ParticleProcessMaterial.new()
	sp.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
	sp.emission_ring_axis = Vector3(0, 1, 0)
	sp.emission_ring_radius = 0.34
	sp.emission_ring_inner_radius = 0.26
	sp.emission_ring_height = 0.05
	sp.direction = Vector3(0, 1, 0)
	sp.spread = 6.0
	sp.initial_velocity_min = 0.55
	sp.initial_velocity_max = 1.0
	sp.orbit_velocity_min = 0.55
	sp.orbit_velocity_max = 0.9
	sp.gravity = Vector3.ZERO
	sp.damping_min = 0.15
	sp.damping_max = 0.3
	sp.scale_min = 0.45
	sp.scale_max = 1.0
	sp.color_ramp = _ramp([Color(1, 0.97, 0.88, 0.0), Color(1, 0.97, 0.88, 1.0),
			tc, Color(tc.r, tc.g, tc.b, 0.0)], [0.0, 0.12, 0.6, 1.0])
	var swirl := _particles(30, 1.1, true, sp, 0.07, false, true)
	swirl.explosiveness = 0.0
	swirl.position = Vector3(0, 0.05, 0)
	swirl.emitting = true
	total = 2.3
	for it in _items:
		total = maxf(total, float(it["life"]))
	total += 0.05
	_apply_items()


# A ground shock ring (people_ground.gdshader mode 0) as a BlastVfx item: the
# item animator's "ring" path drives its `prog`.
func _ground_ring(world: PopWorld, gx: int, gy: int, radius: float, life: float,
		contract: bool, c: Color) -> void:
	var mat := _vfx_material("people_ground")
	mat.set_shader_parameter("mode", 0.0)
	mat.set_shader_parameter("radius", radius)
	mat.set_shader_parameter("contract", 1.0 if contract else 0.0)
	mat.set_shader_parameter("c_ring", c)
	mat.set_shader_parameter("c_inner", c)
	mat.set_shader_parameter("intensity", 1.3)
	var mi := MeshInstance3D.new()
	if warm_at == Vector3.INF and GlobeMesh.flat:
		mi.mesh = VfxMesh.disc(world, float(gx), float(gy), radius)
	else:
		mi.mesh = _quad_mesh()
		mi.scale = Vector3.ONE * 0.01
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 40.0
	add_child(mi)
	var d := _item(mi, mat, life, 1.0, 1.0, 0.0, 0.0, 1.0)
	d["ring"] = true


# --- the halo: the spell's working area, for the effect's life ----------------

static func make_halo(world: PopWorld, gx: int, gy: int, warm := Vector3.INF) -> Node3D:
	var n: Node3D = new()
	n.set("warm_at", warm)
	n.call("_build_halo", world, gx, gy)
	return n


func _build_halo(world: PopWorld, gx: int, gy: int) -> void:
	variant = "halo"
	_world = world
	_gx = gx
	_gy = gy
	position = GlobeMesh.cell_pos(world, gx, gy) if warm_at == Vector3.INF else warm_at
	var flat := GlobeMesh.flat and warm_at == Vector3.INF
	var gm := _vfx_material("people_ground")
	gm.set_shader_parameter("mode", 1.0)
	gm.set_shader_parameter("radius", HALO_RADIUS)
	gm.set_shader_parameter("c_ring", C_GOLD)
	gm.set_shader_parameter("c_inner", Color(1.0, 0.8, 0.45))
	gm.set_shader_parameter("intensity", 0.8)
	var cm := _vfx_material("people_curtain")
	cm.set_shader_parameter("c_foot", C_GOLD)
	cm.set_shader_parameter("c_top", C_CORE)
	cm.set_shader_parameter("intensity", 0.9)
	cm.set_shader_parameter("streaks", 30.0)
	for m in [gm, cm]:
		var mi := MeshInstance3D.new()
		if not flat:
			mi.mesh = _quad_mesh()
			mi.scale = Vector3.ONE * 0.01
		elif m == gm:
			mi.mesh = VfxMesh.disc(world, float(gx), float(gy), HALO_RADIUS)
		else:
			mi.mesh = VfxMesh.curtain(world, float(gx), float(gy), HALO_RADIUS, 0.55)
		mi.material_override = m
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.extra_cull_margin = 40.0
		add_child(mi)
		_halo_mats.append(m)
	total = 1e9
	_set_level(0.0)


func _set_level(v: float) -> void:
	_level = v
	for m in _halo_mats:
		(m as ShaderMaterial).set_shader_parameter("level", v)
		(m as ShaderMaterial).set_shader_parameter("time_s", age)


# The effect has ended: fade out and free.
func release() -> void:
	_released = true


# Re-seat on the cell (the flat world rebases about the camera focus).
func reseat() -> void:
	if _world != null and warm_at == Vector3.INF:
		position = GlobeMesh.cell_pos(_world, _gx, _gy)


func _process(_dt: float) -> void:
	if variant == "halo":
		reseat()


func advance(dt: float) -> bool:
	if variant != "halo":
		return super.advance(dt)
	if not is_instance_valid(self):
		return false
	age += dt
	var v := _level
	if _released:
		v -= dt / HALO_FADE_S
	else:
		v = minf(1.0, v + dt / HALO_FADE_S)
	_set_level(maxf(v, 0.0))
	if _released and v <= 0.0:
		queue_free()
		return false
	return true
