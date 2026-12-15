extends Node3D
#
# THE ASCENSION DEBRIS DRESSING (OURS; Settings.debris_style "chunks",
# docs/ascension/README.md "Debris"). One node under Main, made on the first
# Meshy building to shatter in that look:
#
#   burst(at, span, tornado)  a ring of dust rolling out from the building's
#                             base and a spray of splinters and thatch bits
#                             thrown up and out, falling under gravity
#   landing(at, splash)       a small puff of dust (or spray) where one of the
#                             engine's pieces comes down (DebrisFlight's
#                             landing event, every bounce included)
#
# RENDER ONLY: the pieces, their flight and their landings are the sim's; this
# is drawn over the same beats and reads nothing else. The decoded landing
# sprites (effect 7/3 dust, 7/0x41 splash) still play underneath.
#
# Cheap by construction: the landing puffs are a fixed ring of PUFF_SLOTS
# one-shot systems built once and restarted round-robin (no allocation per
# landing - a dwelling's 75 pieces land within a second or two); a burst's two
# systems come from render/vfx/FireKit.gd, i.e. from the shared pool when
# vfx_kit is on (render/VfxKit.gd), classed ATMOSPHERE (dust) and SECONDARY
# (splinters) so a loaded frame sheds them first, and go back to it after
# BURST_LIFE seconds. Positions are taken once, like the Blast impact's: the
# whole effect lives a few seconds and is not re-seated on a camera move.

const FireKit = preload("res://render/vfx/FireKit.gd")
const VfxKit = preload("res://render/VfxKit.gd")

const PUFF_SLOTS := 12
const PUFF_LIFE := 0.7
const BURST_LIFE := 3.2          # seconds before a burst's systems are recycled
# OURS, by eye: dust is a dry earth brown; splinters mix weathered timber and
# straw-coloured thatch.
const DUST := Color(0.56, 0.48, 0.37)
const SPRAY := Color(0.80, 0.88, 0.95)
const WOOD := Color(0.47, 0.33, 0.19)
const THATCH := Color(0.78, 0.64, 0.36)

var _puffs: Array = []           # GPUParticles3D ring (land), then the splash ring
var _splash: Array = []
var _next := 0
var _bursts: Array = []          # [{node, age}]


func _ready() -> void:
	for i in range(PUFF_SLOTS):
		_puffs.append(_puff_system(false))
		_splash.append(_puff_system(true))


# --- the burst ------------------------------------------------------------------

func burst(at: Vector3, span: float, tornado: bool) -> void:
	var holder := Node3D.new()
	holder.position = at
	add_child(holder)
	var r := clampf(span * 0.45, 0.4, 2.0)
	# the dust: a low ring rolling outwards from the footprint, settling
	var d := ParticleProcessMaterial.new()
	d.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
	d.emission_ring_axis = Vector3.UP
	d.emission_ring_radius = r * 0.7
	d.emission_ring_inner_radius = r * 0.2
	d.emission_ring_height = 0.15
	d.direction = Vector3(0, 0.35, 0)
	d.spread = 75.0
	d.initial_velocity_min = 0.5
	d.initial_velocity_max = 1.6
	d.radial_velocity_min = 0.6
	d.radial_velocity_max = 1.4
	d.gravity = Vector3(0, -0.15, 0)
	d.damping_min = 0.9
	d.damping_max = 1.6
	d.scale_min = 0.7
	d.scale_max = 1.3
	d.scale_curve = FireKit.curve_tex([Vector2(0, 0.45), Vector2(0.4, 1.0), Vector2(1, 1.25)])
	d.color_ramp = FireKit.ramp([Color(DUST, 0.0), Color(DUST, 0.62), Color(DUST.darkened(0.1), 0.0)],
		[0.0, 0.12, 1.0])
	var dust := FireKit.particles(holder, 26, 2.6, d, r * 0.9, "smoke", false, 1.0, VfxKit.ATMOSPHERE)
	_one_shot(dust)
	# the splinters: small chips thrown up and out, tumbling down
	var s := ParticleProcessMaterial.new()
	s.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	s.emission_box_extents = Vector3(r * 0.6, span * 0.25, r * 0.6)
	s.direction = Vector3(0, 1, 0)
	s.spread = 60.0
	s.initial_velocity_min = 1.6
	s.initial_velocity_max = 4.2
	s.gravity = Vector3(0, -3.0 if tornado else -6.0, 0)
	s.angular_velocity_min = -540.0
	s.angular_velocity_max = 540.0
	s.scale_min = 0.5
	s.scale_max = 1.2
	s.color_ramp = FireKit.ramp([WOOD, THATCH, WOOD.darkened(0.2), Color(WOOD, 0.0)],
		[0.0, 0.45, 0.85, 1.0])
	s.hue_variation_min = -0.03
	s.hue_variation_max = 0.03
	var chips := FireKit.particles(holder, 48, 1.6, s, 0.08, "hard", false, 1.0, VfxKit.SECONDARY)
	_one_shot(chips)
	_bursts.append({"node": holder, "age": 0.0})


static func _one_shot(p: GPUParticles3D) -> void:
	p.one_shot = true
	p.explosiveness = 0.92
	p.emitting = true
	p.restart()


func _process(delta: float) -> void:
	if _bursts.is_empty():
		return
	var keep: Array = []
	for b in _bursts:
		b["age"] = float(b["age"]) + delta
		if float(b["age"]) < BURST_LIFE:
			keep.append(b)
		else:
			VfxKit.recycle(b["node"])     # pooled systems back to the kit, the rest freed
	_bursts = keep


# Live burst holders (a test counts them).
func live_bursts() -> int:
	return _bursts.size()


# --- the landing puff -----------------------------------------------------------

func landing(at: Vector3, splash: bool) -> void:
	var ring: Array = _splash if splash else _puffs
	if ring.is_empty():
		return
	var p: GPUParticles3D = ring[_next % ring.size()]
	_next += 1
	p.position = at
	p.emitting = true
	p.restart()


func _puff_system(splash: bool) -> GPUParticles3D:
	var m := ParticleProcessMaterial.new()
	m.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	m.emission_sphere_radius = 0.06
	m.direction = Vector3(0, 1, 0)
	m.spread = 80.0 if not splash else 25.0
	m.initial_velocity_min = 0.3 if not splash else 0.9
	m.initial_velocity_max = 0.9 if not splash else 1.8
	m.gravity = Vector3(0, -0.4 if not splash else -5.0, 0)
	m.damping_min = 1.0
	m.damping_max = 2.0
	m.scale_curve = FireKit.curve_tex([Vector2(0, 0.5), Vector2(1, 1.3)])
	var c := SPRAY if splash else DUST
	m.color_ramp = FireKit.ramp([Color(c, 0.55), Color(c, 0.0)], [0.0, 1.0])
	var p := GPUParticles3D.new()
	p.amount = 8
	p.lifetime = PUFF_LIFE
	p.one_shot = true
	p.explosiveness = 1.0
	p.emitting = false
	p.local_coords = false
	p.use_fixed_seed = true
	p.seed = 911
	p.visibility_aabb = AABB(Vector3(-2, -2, -2), Vector3(4, 4, 4))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.process_material = m
	p.draw_pass_1 = FireKit._particle_quad(0.28 if not splash else 0.16,
		"smoke" if not splash else "dot", false, 1.0)
	add_child(p)
	return p
