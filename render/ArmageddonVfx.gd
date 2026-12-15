extends Node3D
#
# THE ASCENSION LOOK OF ARMAGEDDON (OURS). Settings.armageddon_vfx =
#   "original"    the decoded draw: the arena raised out of the ground under a
#                 shaking, spinning camera, the vanish/arrive puffs, the duel's
#                 own Blasts and Lightning (docs/engine/decodes/armageddon.md 8).
#                 The original changes nothing in the sky.
#   "omen"        + the world's light turns: a blood-red dusk sky and a red haze
#                 that thickens with distance, fading in at the cast and out at
#                 the tear-down.
#   "gathering"   + while the arena rises, dust and embers boil up round its
#                 rim; every person called into the formation arrives in a
#                 column of their tribe's light.
#   "apocalypse"  + ash and embers falling through the view and a sky that
#                 flickers with distant fire.
#
# ONE node while the effect lives (Main._arma_vfx). Main steps it with the sim's
# own record each drawn frame (`advance`) and hands it the arena's seated
# centre; it frees itself once the effect is over and its fade is done.
# RENDER ONLY: it reads armageddon.active / .sub and nothing else.

const SummonFx = preload("res://render/SummonFx.gd")

const ORIGINAL := "original"
const OMEN := "omen"
const GATHERING := "gathering"
const APOCALYPSE := "apocalypse"

# The four tribes' light (blue, red, yellow, green), for the arrival columns.
const TRIBE_COLS := [Color(0.35, 0.55, 1.0), Color(1.0, 0.32, 0.22),
		Color(1.0, 0.82, 0.28), Color(0.35, 1.0, 0.42)]

const FADE_IN_S := 2.0
const FADE_OUT_S := 3.0
const ARENA_R := 11.0           # Armageddon.ARENA_R in cells

var variant := GATHERING
var amount := 0.0
var t := 0.0
var _flash := 0.0
var _flash_t := 0.0
var _rng := RandomNumberGenerator.new()
var _mul_mat: ShaderMaterial = null
var _mix_mat: ShaderMaterial = null
var _screen: Array = []         # the two full-screen quads (children of the camera)
var _rim_dust: GPUParticles3D = null
var _rim_embers: GPUParticles3D = null
var _ash: GPUParticles3D = null
var _built := ""


static func make(v: String) -> Node3D:
	var n: Node3D = new()
	n.set("variant", v)
	n.set_meta("summon_vfx", true)
	return n


func _screen_quad(mat: ShaderMaterial) -> MeshInstance3D:
	var q := QuadMesh.new()
	q.size = Vector2(2, 2)
	var mi := MeshInstance3D.new()
	mi.mesh = q
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The vertex stage writes clip space directly; never let the culler drop it.
	mi.custom_aabb = AABB(Vector3(-1e5, -1e5, -1e5), Vector3(2e5, 2e5, 2e5))
	mi.ignore_occlusion_culling = true
	return mi


func _build(camera: Camera3D) -> void:
	_teardown()
	_built = variant
	_rng.seed = 4242
	_mul_mat = ShaderMaterial.new()
	_mul_mat.shader = SummonFx.shader("arma_atmos")
	_mul_mat.render_priority = 120
	_mix_mat = ShaderMaterial.new()
	_mix_mat.shader = SummonFx.shader("arma_atmos", "blend_mul", "blend_mix")
	_mix_mat.set_shader_parameter("pass_id", 1.0)
	_mix_mat.render_priority = 121
	for m in [_mul_mat, _mix_mat]:
		var q := _screen_quad(m)
		camera.add_child(q)
		q.position = Vector3(0, 0, -1)
		_screen.append(q)
	if variant == GATHERING or variant == APOCALYPSE:
		var pd := SummonFx.process_material(Vector3(0, 1, 0), 20.0, 0.6, 1.8,
				Vector3(0, -0.2, 0),
				[Color(0.45, 0.32, 0.22, 0.0), Color(0.42, 0.30, 0.20, 0.55),
					Color(0.30, 0.22, 0.16, 0.0)], [0.0, 0.2, 1.0])
		pd.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
		pd.emission_ring_axis = Vector3(0, 1, 0)
		pd.emission_ring_radius = ARENA_R * 0.75
		pd.emission_ring_inner_radius = ARENA_R * 0.45
		pd.emission_ring_height = 0.3
		pd.scale_curve = SummonFx.curve([Vector2(0, 0.4), Vector2(0.3, 1.0), Vector2(1, 1.8)])
		_rim_dust = SummonFx.particles(220, 2.6, pd, 1.1, false)
		_rim_dust.visibility_aabb = AABB(Vector3(-20, -8, -20), Vector3(40, 24, 40))
		add_child(_rim_dust)
		var pe := SummonFx.process_material(Vector3(0, 1, 0), 15.0, 1.0, 2.6,
				Vector3(0, 0.2, 0),
				[Color(1.0, 0.85, 0.5, 0.0), Color(1.0, 0.5, 0.15, 1.0),
					Color(0.6, 0.1, 0.03, 0.0)], [0.0, 0.1, 1.0])
		pe.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
		pe.emission_ring_axis = Vector3(0, 1, 0)
		pe.emission_ring_radius = ARENA_R * 0.8
		pe.emission_ring_inner_radius = ARENA_R * 0.4
		pe.emission_ring_height = 0.3
		pe.turbulence_enabled = true
		pe.turbulence_noise_strength = 0.8
		pe.turbulence_influence_min = 0.05
		pe.turbulence_influence_max = 0.2
		_rim_embers = SummonFx.particles(160, 2.4, pe, 0.12, true)
		_rim_embers.visibility_aabb = AABB(Vector3(-20, -8, -20), Vector3(40, 24, 40))
		add_child(_rim_embers)
	if variant == APOCALYPSE:
		var pa := SummonFx.process_material(Vector3(0.3, -1, 0), 20.0, 0.6, 1.6,
				Vector3(0.2, -0.6, 0),
				[Color(0.25, 0.22, 0.22, 0.0), Color(0.22, 0.2, 0.2, 0.8),
					Color(0.15, 0.13, 0.13, 0.0)], [0.0, 0.1, 1.0])
		pa.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
		pa.emission_box_extents = Vector3(22, 1, 22)
		pa.turbulence_enabled = true
		pa.turbulence_noise_strength = 0.5
		pa.turbulence_influence_min = 0.05
		pa.turbulence_influence_max = 0.15
		pa.scale_min = 0.4
		pa.scale_max = 1.0
		pa.scale_curve = null
		_ash = SummonFx.particles(500, 7.0, pa, 0.09, false)
		_ash.visibility_aabb = AABB(Vector3(-30, -20, -30), Vector3(60, 40, 60))
		_ash.preprocess = 4.0
		add_child(_ash)


func _teardown() -> void:
	for q in _screen:
		if is_instance_valid(q):
			(q as Node).queue_free()
	_screen.clear()
	for p in [_rim_dust, _rim_embers, _ash]:
		if p != null and is_instance_valid(p):
			(p as Node).queue_free()
	_rim_dust = null
	_rim_embers = null
	_ash = null
	_built = ""


func _exit_tree() -> void:
	_teardown()


# A person called into the formation (the "puff" events of the gather): a
# column of the tribe's light. Returned for Main's short-lived list.
static func arrival(world, gx: int, gy: int, owner: int, v: String) -> Node3D:
	if v != GATHERING and v != APOCALYPSE:
		return null
	var c: Color = TRIBE_COLS[owner] if owner >= 0 and owner < 4 else Color(1, 1, 1)
	var fx = SummonFx.new()
	var gd: Dictionary = SummonFx.ground_disc(world, float(gx), float(gy), 1.0)
	fx.position = gd["centre"]
	var beam := SummonFx.material("summon_beam", {"energy": 2.0,
		"c_core": c.lerp(Color.WHITE, 0.6), "c_edge": c, "seed": float(gx + gy)})
	var bmi := MeshInstance3D.new()
	bmi.mesh = SummonFx.beam_mesh()
	bmi.extra_cull_margin = 40.0
	bmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var bd: Dictionary = fx.add_item(bmi, beam, 1.2, 0.7, 0.9, 0.0, 0.0, 0.0, "prog")
	bd["sy"] = 7.0
	var pool := SummonFx.material("summon_disc", {"radius": 1.0, "mode": 0.0,
		"energy": 1.2, "c_core": c.lerp(Color.WHITE, 0.4), "c_edge": c})
	var pmi := MeshInstance3D.new()
	pmi.mesh = gd["mesh"]
	pmi.extra_cull_margin = 40.0
	pmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var pd: Dictionary = fx.add_item(pmi, pool, 1.2, 1.0, 1.0, 0.0, 0.0, 0.0, "prog")
	pd["fixed_scale"] = true
	return fx


# One drawn frame. `on` is armageddon.active, `sub` its state (0 raise, 1
# gather, 2 battle), `centre` the arena's seated world point, `focus` the
# camera focus's (for the ash). Returns false once freed.
func advance(dt: float, on: bool, sub: int, centre: Vector3, focus: Vector3,
		camera: Camera3D, v: String) -> bool:
	if not is_instance_valid(self) or is_queued_for_deletion():
		return false
	if v == ORIGINAL or v == "" or camera == null:
		_teardown()
		queue_free()
		return false
	variant = v
	if _built != variant or _screen.is_empty() or not is_instance_valid(_screen[0]) \
			or (_screen[0] as Node).get_parent() != camera:
		_build(camera)
	t += dt
	if on:
		amount = minf(1.0, amount + dt / FADE_IN_S)
	else:
		amount = maxf(0.0, amount - dt / FADE_OUT_S)
		if amount <= 0.0:
			_teardown()
			queue_free()
			return false
	# The apocalypse sky: a fresh flicker every ~1-3 s, a fast rise and a ragged fall.
	if variant == APOCALYPSE:
		_flash_t -= dt
		if _flash_t <= 0.0:
			_flash_t = _rng.randf_range(0.8, 2.8)
			_flash = _rng.randf_range(0.5, 1.0)
		_flash = maxf(0.0, _flash - dt * 1.6) * (0.85 + 0.15 * sin(t * 37.0))
	else:
		_flash = 0.0
	for m in [_mul_mat, _mix_mat]:
		m.set_shader_parameter("amount", amount)
		m.set_shader_parameter("flash", _flash)
		m.set_shader_parameter("time_s", t)
	if _rim_dust != null:
		_rim_dust.position = centre
		_rim_dust.emitting = on and sub == 0
		_rim_embers.position = centre
		_rim_embers.emitting = on
	if _ash != null:
		_ash.position = focus + Vector3(0, 9, 0)
		_ash.emitting = on
	return true
