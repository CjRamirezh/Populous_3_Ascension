extends "res://render/vfx/EarthFx.gd"
#
# THE ASCENSION LOOK OF SWAMP (OURS). Settings.swamp_vfx:
#   "murky" — a bog pool laid over the swamp's 3x3: dark peaty water with a slow
#             ripple sheen, drifting scum and a muddy rim, bubbles rising and
#             popping; the original's mist sprites and reed clumps stay.
#   "misty" — "murky" with the mist sprites replaced by a low, drifting marsh
#             mist (Main hides the sprites; the reeds stay — they are the art).
#
# Read from the sim (sim/PersonSpells.gd _swamp_turn): cx, cy, done. A swamp lives
# until it has swallowed its ten or the ground under it turns to water; the pool
# re-seats every 24 turns in case the land around it has moved.

const MISTY := "misty"

var _mat: ShaderMaterial = null
var _turns := 0


func _build() -> void:
	tail_len = 2.0
	on_thing_grid = true               # the pool lies over the 3x3 cells people sink in
	_mat = ground_patch(4, -3, -3, 4, 4)
	_mat.set_shader_parameter("fade", 1.0)
	# Bubbles: small pale beads that rise a hand's breadth and pop.
	var bm := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX, Vector3(1.2, 0.0, 1.2),
			Vector3(0, 1, 0), 10.0, 0.12, 0.3, Vector3.ZERO, 0.6, 1.2)
	bm.scale_curve = grow_curve(0.6, 1.2)
	var bc := Color(0.62, 0.66, 0.50)
	bm.color_ramp = _ramp([Color(bc, 0.0), Color(bc, 0.85), Color(bc, 0.9), Color(bc, 0.0)],
			[0.0, 0.15, 0.85, 1.0])
	var bub := _particles(14, 0.9, false, bm, 0.06, false, false)
	bub.explosiveness = 0.0
	emitter(bub, ax, ay, 0.04)
	# A thin damp haze just over the water, in both looks.
	var hm := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX, Vector3(1.2, 0.05, 1.2),
			Vector3(1, 0.2, 0), 180.0, 0.05, 0.15, Vector3(0, 0.02, 0), 0.8, 1.2)
	hm.scale_curve = grow_curve(0.6, 1.3)
	var hc := Color(0.55, 0.60, 0.48)
	hm.color_ramp = _ramp([Color(hc, 0.0), Color(hc, 0.08), Color(hc, 0.0)], [0.0, 0.4, 1.0])
	emitter(cloud(8, 4.0, hm, 1.3), ax, ay, 0.15)
	if variant == MISTY:
		var mm := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX, Vector3(1.6, 0.1, 1.6),
				Vector3(1, 0.3, 0.4), 180.0, 0.05, 0.22, Vector3(0, 0.03, 0), 0.8, 1.3)
		mm.damping_min = 0.05
		mm.damping_max = 0.15
		mm.scale_curve = grow_curve(0.5, 1.5)
		var mc := Color(0.80, 0.83, 0.76)
		mm.color_ramp = _ramp([Color(mc, 0.0), Color(mc, 0.13), Color(mc, 0.10), Color(mc, 0.0)],
				[0.0, 0.3, 0.7, 1.0])
		var mist := cloud(12, 6.0, mm, 1.5)
		mist.preprocess = 3.0
		emitter(mist, ax, ay, 0.25)


func turn_update() -> bool:
	if ended:
		return _tail_step()
	_turns += 1
	if _turns % 24 == 0:
		rebuild_patches()
		reseat()
	return true
