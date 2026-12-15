extends "res://render/vfx/EarthFx.gd"
#
# THE ASCENSION LOOK OF LAND BRIDGE (OURS). Settings.landbridge_vfx:
#   "dust"       — the rising ramp trails dust along its whole length; soil
#                  crumbs spill off it. The original's grid of white dots
#                  (effect 3, one per band cell per turn) is KEPT and drawn on
#                  top by Main (EarthVfx.take_dust passes them through).
#   "earthworks" — "dust" plus the ramp's surface laid as fresh-turned soil that
#                  weathers back to the ground's own colour after the spell, and
#                  heavier clods of dirt falling off the rising edges.
#
# Read from the sim (sim/Spells.gd _bridge_turn / _bridge_plan): cx, cy (the far
# end), sx, sy (the caster's cell the ramp runs back to), steps/major_x once
# planned, life (counting UP to 63). The ramp's line here is the plan's own
# straight segment; the cells are the sim's.

const Spells = preload("res://sim/Spells.gd")
const EARTHWORKS := "earthworks"
const SPACING := 3.0

var _mat: ShaderMaterial = null
var _planned := false
var _rise: Array = []          # emitters along the line, ramped by the rise
var _bx := 0.0                 # the caster end, cells from the anchor
var _by := 0.0


func _build() -> void:
	tail_len = 5.0
	if bool(eff.get("ready", false)):
		_plan()


func _plan() -> void:
	_planned = true
	_bx = float(PopWorld.wrap_delta(int(ax), int(eff.get("sx", ax))))
	_by = float(PopWorld.wrap_delta(int(ay), int(eff.get("sy", ay))))
	var length := Vector2(_bx, _by).length()
	var n := maxi(1, int(ceil(length / SPACING)))
	var major_x := absf(_bx) >= absf(_by)
	var across := Vector2(0, 0.5) if major_x else Vector2(0.5, 0)
	var ext := Vector2(1.6, 2.0) if major_x else Vector2(2.0, 1.6)
	for i in range(n + 1):
		var t := float(i) / float(n)
		var p := Vector2(ax, ay) + Vector2(_bx, _by) * t + across
		var d := emitter(dust_cloud(14, ext, 2.2, 1.1, 0.32), p.x, p.y, 0.1)
		var c := emitter(crumbs(14, ext, 0.6, 0.9, 2.0, 0.06), p.x, p.y, 0.05)
		_rise.append(d)
		_rise.append(c)
		if variant == EARTHWORKS:
			var m := pmat(ParticleProcessMaterial.EMISSION_SHAPE_BOX,
					Vector3(ext.x, 0.3, ext.y), Vector3(0, 1, 0), 60.0, 0.6, 1.8,
					Vector3(0, -10.0, 0), 0.7, 1.5)
			m.color_ramp = _ramp([SOIL.darkened(0.1), SOIL.darkened(0.45)], [0.0, 1.0])
			var clods := _particles(10, 0.8, false, m, 0.12, true, false)
			clods.explosiveness = 0.0
			emitter(clods, p.x, p.y, 0.35)
			_rise.append(clods)
	if variant == EARTHWORKS:
		var x0 := int(floor(minf(0.0, _bx))) - 3
		var x1 := int(ceil(maxf(0.0, _bx))) + 3
		var y0 := int(floor(minf(0.0, _by))) - 3
		var y1 := int(ceil(maxf(0.0, _by))) + 3
		_mat = ground_patch(3, x0, y0, x1, y1)
		_mat.set_shader_parameter("line_a", Vector2.ZERO)
		_mat.set_shader_parameter("line_b", Vector2(_bx, _by))
		_mat.set_shader_parameter("fade", 0.0)
	reseat()


func turn_update() -> bool:
	if ended:
		return _tail_step()
	if not _planned:
		if bool(eff.get("ready", false)):
			_plan()
		return true
	var t := float(int(eff.get("life", 0)))
	var p := clampf(t / float(Spells.BRIDGE_DURATION), 0.0, 1.0)
	# The ramp moves most early (each turn closes 1/(64-t) of the gap, and the
	# gap is biggest at the start): busy first, settling as it nears height.
	var k := clampf(1.15 - p, 0.15, 1.0)
	for e in _rise:
		if is_instance_valid(e):
			(e as GPUParticles3D).amount_ratio = k
	if _mat != null:
		rebuild_patches()
		_mat.set_shader_parameter("fade", clampf(p * 4.0, 0.0, 1.0))
	reseat()
	return true
