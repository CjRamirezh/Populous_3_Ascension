extends "res://render/vfx/EarthFx.gd"
#
# THE ASCENSION LOOK OF EROSION (OURS). Settings.erosion_vfx:
#   "dust"    — the ground crumbling: a haze of soil dust over the solver's box,
#               crumbs and pebbles shaken loose and falling back, a few heavier
#               slumps of dust as the slopes give.
#   "torrent" — "dust" plus what the spell IS (a hydraulic-erosion solver): the
#               soil darkens wet, rivulets run downhill over it, and a fine spray
#               hangs in the air.
#
# Read from the sim (sim/Spells.gd _erode_turn): cx, cy and life (64 down). The
# solver's per-turn jitter of +-2 cells is the sim's own RNG and is not read; the
# effect covers the whole box it can reach. The ground patch is re-laid every
# turn, because the solver moves the ground every turn.

const Spells = preload("res://sim/Spells.gd")
const TORRENT := "torrent"

var _mat: ShaderMaterial = null
var _haze: GPUParticles3D = null
var _crumbs: GPUParticles3D = null
var _slump: GPUParticles3D = null


func _build() -> void:
	tail_len = 2.5
	_haze = emitter(dust_cloud(40, Vector2(4.5, 4.5), 2.6, 1.2, 0.28), ax, ay, 0.15)
	_crumbs = emitter(crumbs(70, Vector2(4.5, 4.5), 0.7, 0.8, 2.4, 0.065), ax, ay, 0.05)
	# Slumps: heavier dust kicked low and sideways, as a bank gives way.
	var sm := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX, Vector3(4.0, 0.1, 4.0),
			Vector3(0, 0.3, 0), 90.0, 0.8, 1.8, Vector3(0, -0.6, 0), 0.6, 1.1)
	sm.damping_min = 1.0
	sm.damping_max = 1.6
	sm.scale_curve = grow_curve(0.4, 1.2)
	var dark := DUST.darkened(0.25)
	sm.color_ramp = _ramp([Color(dark, 0.0), Color(dark, 0.5), Color(dark, 0.0)], [0.0, 0.15, 1.0])
	_slump = emitter(cloud(16, 1.6, sm, 0.9), ax, ay, 0.1)
	if variant == TORRENT:
		_mat = ground_patch(1, -7, -7, 7, 7)
		var sp := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX, Vector3(4.0, 0.1, 4.0),
				Vector3(0, 1, 0), 30.0, 0.3, 0.9, Vector3(0, -0.2, 0), 0.6, 1.2)
		sp.scale_curve = grow_curve(0.5, 1.4)
		var c := Color(0.78, 0.82, 0.84)
		sp.color_ramp = _ramp([Color(c, 0.0), Color(c, 0.18), Color(c, 0.0)], [0.0, 0.3, 1.0])
		emitter(cloud(24, 2.0, sp, 1.0), ax, ay, 0.2)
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
	var left := float(int(eff.get("life", Spells.ERODE_TURNS)))
	var p := 1.0 - left / float(Spells.ERODE_TURNS)
	# Builds over the first second, dies away over the last.
	var k := clampf(p * 6.0, 0.0, 1.0) * clampf(left / 10.0, 0.0, 1.0)
	_haze.amount_ratio = maxf(k, 0.05)
	_crumbs.amount_ratio = maxf(k, 0.05)
	_slump.amount_ratio = maxf(k * 0.8, 0.05)
	if _mat != null:
		_mat.set_shader_parameter("prog", p)
		_mat.set_shader_parameter("fade", 1.0)
