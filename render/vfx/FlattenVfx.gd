extends "res://render/vfx/EarthFx.gd"
#
# THE ASCENSION LOOK OF FLATTEN (OURS). Settings.flatten_vfx:
#   "dust"  — the ground being pressed level: a ring of dust pushed out ahead of
#             the growing disc, soil crumbs and pebbles shaken off the high spots.
#   "press" — "dust" plus a ground patch: the levelled disc tamped to pale dust,
#             and a shallow ripple running out to the disc's current rim.
#
# Read from the sim (sim/Spells.gd _flatten_turn): cx, cy, radius (position
# units, grown by the sim each turn) and life (15 down). The flatten only ever
# writes the isqrt(d^2) <= 3 disc (FLATTEN_RINGS), so the drawn rim stops there.

const Spells = preload("res://sim/Spells.gd")
const PRESS := "press"
const MAX_R := 3.4

var _mat: ShaderMaterial = null
var _ring: GPUParticles3D = null
var _ring_pm: ParticleProcessMaterial = null
var _crumbs: GPUParticles3D = null


func _build() -> void:
	tail_len = 2.5
	_ring_pm = ParticleProcessMaterial.new()
	_ring_pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
	_ring_pm.emission_ring_axis = Vector3(0, 1, 0)
	_ring_pm.emission_ring_radius = 1.0
	_ring_pm.emission_ring_inner_radius = 0.6
	_ring_pm.emission_ring_height = 0.1
	_ring_pm.direction = Vector3(0, 0.3, 0)
	_ring_pm.spread = 90.0
	_ring_pm.initial_velocity_min = 0.4
	_ring_pm.initial_velocity_max = 1.2
	_ring_pm.gravity = Vector3(0, 0.15, 0)
	_ring_pm.damping_min = 0.8
	_ring_pm.damping_max = 1.4
	_ring_pm.scale_min = 0.7
	_ring_pm.scale_max = 1.3
	_ring_pm.scale_curve = grow_curve(0.45, 1.3)
	_ring_pm.color_ramp = _ramp([Color(DUST, 0.0), Color(DUST, 0.33), Color(DUST, 0.0)],
			[0.0, 0.2, 1.0])
	_ring = emitter(cloud(48, 1.8, _ring_pm, 1.0), ax, ay, 0.1)
	_crumbs = emitter(crumbs(50, Vector2(2.6, 2.6), 0.6, 1.0, 2.6, 0.065), ax, ay, 0.05)
	if variant == PRESS:
		_mat = ground_patch(2, -5, -5, 5, 5)
	_update()


func turn_update() -> bool:
	if ended:
		return _tail_step()
	if _mat != null:
		rebuild_patches()
	reseat()
	_update()
	return true


func _update() -> void:
	var r := minf(float(int(eff.get("radius", Spells.FLATTEN_R0))) / 512.0, MAX_R)
	var left := float(int(eff.get("life", Spells.FLATTEN_TURNS)))
	var p := 1.0 - left / float(Spells.FLATTEN_TURNS)
	_ring_pm.emission_ring_radius = maxf(r, 0.8)
	_ring_pm.emission_ring_inner_radius = maxf(r - 0.5, 0.3)
	_crumbs.amount_ratio = clampf(1.2 - p, 0.1, 1.0)
	if _mat != null:
		_mat.set_shader_parameter("radius", maxf(r, 0.8))
		_mat.set_shader_parameter("prog", p)
		_mat.set_shader_parameter("fade", 1.0)
