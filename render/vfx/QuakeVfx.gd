extends "res://render/vfx/EarthFx.gd"
#
# THE ASCENSION LOOK OF EARTHQUAKE (OURS). Settings.earthquake_vfx:
#   "dust" — while the shaking builds (turns 1..60) hairline cracks creep along the
#            coming fault, dust lifts off the ground and pebbles jump; on the rift
#            turn the cracks open (a jagged fissure, a web of branch cracks and
#            concentric slump cracks across the sunk half disc), a dust plume
#            boils out of the hole and clods are thrown. Replaces the original's
#            rift puff sprites (effect 3), whose timing it keeps: the plume is
#            born on the rift turn, where they were.
#   "rift" — "dust", with the cracks running with magma that cools over the
#            second half of the shaking, embers rising off the fault, and the
#            sim's BURNING STRIP drawn as fire: terrain burn colouring kept, an
#            ember glow with veins over exactly the burning cells, real flame
#            tongues (the building-fire look) per burning cell, smoke off the
#            band. All of it is read per turn from the sim's burn byte
#            (render/vfx/QuakeFireField.gd); nothing here writes it.
#
# Read from the sim's effect (sim/Spells.gd _quake_turn): cx, cy, dir (which side
# sinks), life (120 down to 0; the rift at life 60). The camera shake is the sim's
# (sim/CamShake.gd) and untouched; nothing here moves the camera.

const Spells = preload("res://sim/Spells.gd")
const QuakeFireField = preload("res://render/vfx/QuakeFireField.gd")
const FireKit = preload("res://render/vfx/FireKit.gd")
const RIFT := "rift"
const OPEN_TURNS := 5.0

var _mat: ShaderMaterial = null
var _rifted := false
var _since := 0.0                  # turns since the rift
var _pre_dust: GPUParticles3D = null
var _pre_crumbs: GPUParticles3D = null
var _rift_embers: GPUParticles3D = null
var _fire: QuakeFireField = null
var _fire_smoke: GPUParticles3D = null
var _frame_mat: ShaderMaterial = null
var _n := Vector2i(0, -1)
var _off := 0.5


func _build() -> void:
	tail_len = 3.0
	var d := int(eff.get("dir", 0)) & 3
	_n = [Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0)][d]
	_off = 0.5 if d == 0 or d == 3 else -0.5
	_mat = ground_patch(0, -10, -10, 10, 10)
	_mat.set_shader_parameter("fault_n", Vector2(_n))
	_mat.set_shader_parameter("fault_off", _off)
	# Before the rift: dust lifting along the coming fault, pebbles jumping
	# over the ground that will sink.
	var fc := _fault_centre()
	_pre_dust = emitter(dust_cloud(36, _along(7.5, 0.8), 2.4, 1.1, 0.35), fc.x, fc.y, 0.1)
	_pre_dust.amount_ratio = 0.0
	var sc := _sunk_centre()
	_pre_crumbs = emitter(crumbs(40, Vector2(5.0, 5.0), 0.55, 1.2, 2.6, 0.06), sc.x, sc.y, 0.05)
	_pre_crumbs.amount_ratio = 0.0
	if int(eff.get("life", 120)) <= Spells.QUAKE_RIFT_AT:
		_rift(prewarm_at == Vector3.INF)
	_update()


# The fault's midpoint and the sunk half disc's middle, grid points.
func _fault_centre() -> Vector2:
	return Vector2(ax, ay) + Vector2(_n) * _off


func _sunk_centre() -> Vector2:
	return Vector2(ax, ay) + Vector2(_n) * (_off + 3.5)


# A box half-size `long` along the fault and `short` across it, in WORLD x/z
# order (grid y runs along world -z, which a half-size does not care about).
func _along(long: float, short: float) -> Vector2:
	return Vector2(long, short) if _n.y != 0 else Vector2(short, long)


func _rift(late: bool) -> void:
	_rifted = true
	if late:
		_since = OPEN_TURNS + 1.0
	rebuild_patches()
	if _pre_dust != null:
		_pre_dust.emitting = false
	if _pre_crumbs != null:
		_pre_crumbs.emitting = false
	if variant == RIFT and _fire == null:
		_make_fire()
	if late:
		return
	var sc := _sunk_centre()
	var fc := _fault_centre()
	# The plume: a dense, slow cloud boiling up out of the hole where the land was.
	var m := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX,
			Vector3(_along(6.5, 3.0).x, 0.9, _along(6.5, 3.0).y),
			Vector3(0, 1, 0), 45.0, 0.6, 1.8, Vector3(0, -0.25, 0), 0.8, 1.5)
	m.damping_min = 0.6
	m.damping_max = 1.2
	m.scale_curve = grow_curve(0.5, 1.6)
	m.color_ramp = _ramp([Color(DUST, 0.0), Color(DUST, 0.42), Color(DUST.darkened(0.15), 0.25),
			Color(DUST, 0.0)], [0.0, 0.08, 0.5, 1.0])
	var plume := _particles(48, 4.0, true, m, 1.3, false, false)
	plume.explosiveness = 0.85
	emitter(plume, sc.x, sc.y, 0.6)
	plume.emitting = true
	# Clods and stones flung off the fault's lips.
	var cm := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX,
			Vector3(_along(7.0, 0.6).x, 0.2, _along(7.0, 0.6).y),
			Vector3(0, 1, 0), 40.0, 3.0, 7.0, Vector3(0, -12.0, 0), 0.6, 1.6)
	cm.color_ramp = _ramp([SOIL.lightened(0.1), SOIL, SOIL.darkened(0.4)], [0.0, 0.5, 1.0])
	var clods := _particles(60, 1.3, true, cm, 0.11, true, false)
	emitter(clods, fc.x, fc.y, 0.2)
	clods.emitting = true
	# A low skirt of dust rolling out over the surrounding ground.
	var sk := dust_cloud(30, _along(9.0, 5.0), 3.2, 1.6, 0.3)
	emitter(sk, sc.x, sc.y, 0.05)
	if variant == RIFT:
		var em := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX,
				Vector3(_along(6.5, 0.3).x, 0.1, _along(6.5, 0.3).y),
				Vector3(0, 1, 0), 25.0, 0.8, 2.2, Vector3(0, 0.6, 0), 0.4, 1.0)
		em.damping_min = 0.3
		em.damping_max = 0.8
		em.color_ramp = _ramp([Color(1.0, 0.85, 0.45, 1.0), Color(1.0, 0.45, 0.08, 0.9),
				Color(0.6, 0.08, 0.02, 0.0)], [0.0, 0.4, 1.0])
		_rift_embers = _particles(40, 1.6, false, em, 0.09, false, true)
		_rift_embers.explosiveness = 0.0
		emitter(_rift_embers, fc.x, fc.y, 0.0)


# The burning strip: flames, glow and smoke over the band, driven by the sim.
func _make_fire() -> void:
	var fc := _fault_centre()
	_fire = QuakeFireField.new(self, int(round(fc.x)), int(round(fc.y)), prewarm_at)
	if _frame_mat != null:
		_fire.set_frame(_frame_mat)
	var pm := FireKit.smoke_pm(Vector3(_along(6.0, 1.2).x, 0.1, _along(6.0, 1.2).y), 1.5, 14.0,
			Color(0.17, 0.14, 0.13, 0.7), Vector3(0.3, 0.05, -0.15))
	_fire_smoke = FireKit.billow(self, 28, 3.5, pm, 1.5, 0.8)
	pin(_fire_smoke, fc.x, fc.y, 0.3)
	_emitters.append(_fire_smoke)
	_fire_smoke.amount_ratio = 1.0 if prewarm_at != Vector3.INF else 0.0


func on_frame(src: ShaderMaterial) -> void:
	_frame_mat = src
	super(src)
	if _fire != null:
		_fire.set_frame(src, 1.0, _fire_fade())


func _fire_fade() -> float:
	return clampf(1.0 - tail / tail_len, 0.0, 1.0) if ended else 1.0


func _fire_turn() -> void:
	if _fire == null or prewarm_at != Vector3.INF:
		return
	var hot := _fire.update_turn(world)
	_fire.set_frame(_frame_mat, 1.0, _fire_fade())
	if _fire_smoke != null:
		_fire_smoke.amount_ratio = clampf(float(hot) / 14.0, 0.0, 1.0) if not ended else 0.0
		_fire_smoke.emitting = hot > 0 and not ended
	if _rift_embers != null and hot > 0:
		_rift_embers.amount_ratio = maxf(_rift_embers.amount_ratio, clampf(float(hot) / 16.0, 0.0, 1.0))


func turn_update() -> bool:
	if ended:
		_fire_turn()
		return _tail_step()
	var life := int(eff.get("life", 0))
	if not _rifted and life <= Spells.QUAKE_RIFT_AT:
		_rift(false)
		_since = 0.0
	elif _rifted:
		_since += 1.0
	_update()
	_fire_turn()
	return true


func _update() -> void:
	var life := int(eff.get("life", 0))
	var t := float(Spells.QUAKE_TURNS - life)              # turns elapsed
	var shake := sin(clampf(t / float(Spells.QUAKE_TURNS), 0.0, 1.0) * PI)
	_mat.set_shader_parameter("prog", clampf(t / float(Spells.QUAKE_RIFT_AT), 0.0, 1.0))
	var open := clampf(_since / OPEN_TURNS, 0.0, 1.0) if _rifted else 0.0
	_mat.set_shader_parameter("open", open)
	_mat.set_shader_parameter("settle", clampf((_since - 10.0) / 50.0, 0.0, 1.0) if _rifted else 0.0)
	_mat.set_shader_parameter("fade", 1.0)
	if not _rifted:
		_pre_dust.amount_ratio = clampf(shake * 1.3, 0.0, 1.0)
		_pre_crumbs.amount_ratio = clampf(shake * shake * 1.2, 0.0, 1.0)
	var heat := 0.0
	if variant == RIFT and _rifted:
		# Hot as it opens, cooling over the rest of the shaking.
		heat = open * clampf(1.0 - (_since - OPEN_TURNS) / float(Spells.QUAKE_RIFT_AT + 12), 0.0, 1.0)
		if _rift_embers != null:
			_rift_embers.amount_ratio = clampf(heat * 1.4, 0.0, 1.0)
	_mat.set_shader_parameter("heat", heat)
