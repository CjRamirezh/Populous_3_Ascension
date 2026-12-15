extends Node3D
#
# THE BLIZZARD's LOOK (OURS — an Ascension spell, sim/BlizzardSpell.gd; there is
# no original to be faithful to). One of these per live storm. Main hands it the
# storm once per drawn frame (`set_storm`) and the ground heights round the
# centre once (`set_ground`; the storm does not move); it animates itself.
#
# RENDER ONLY: it reads the sim's storm record and never writes it.
#
#   snow     - driving GPU streaks swept across the disc by the wind, denser
#              toward the centre (render/blizzard_particles.gdshader mode 0,
#              drawn by the Hurricane's streak shader);
#   drift    - low puffs of blown snow skimming the ground (mode 1);
#   whiteout - HAZE_LAYERS stacked discs lifted above the ground, pale grey-blue,
#              thick in the middle and fraying at the rim
#              (render/blizzard_haze.gdshader);
#   gloom    - while the camera's focus is under the storm, a light greying of
#              the whole 3D view through the GradeDirector (as the Hurricane's).
# The frost on the ground (render/GroundScar.gd's A channel), on roofs
# (model_ascension.gdshader `asc_frost`) and the icy tint on chilled people are
# Main's (_blizzard_draw), because they belong to the things, not the storm.
#
# Cost: 2 GPU particle systems (SNOW_N + DRIFT_N at full strength, scaled by
# amount_ratio), HAZE_LAYERS alpha meshes sharing one disc mesh, a 21x21 height
# texture filled once, a few uniform writes a frame, no per-frame allocation.
#
# Every number here is OURS, chosen by eye.

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PARTICLES := preload("res://render/blizzard_particles.gdshader")
const DRAW := preload("res://render/hurricane_draw.gdshader")
const HAZE := preload("res://render/blizzard_haze.gdshader")
const GradeDirector = preload("res://render/GradeDirector.gd")

const R_AREA := 8.0          # wu = cells: sim R_AREA / 512
const HMAP_N := 21
const SNOW_N := 5000
const DRIFT_N := 500
const HAZE_LAYERS := 3
const HAZE_LIFT := [0.25, 0.9, 1.7]      # wu above the ground
const HAZE_OPACITY := [0.09, 0.07, 0.05]   # 2026-11-20: lighter so people inside stay visible (was 0.20, 0.15, 0.11)
const GLOOM_BRIGHT := 0.10   # the 3D view's brightness drops by this under the storm
const GLOOM_SAT := 0.38      # ...its saturation by this
const GLOOM_CONTRAST := -0.06

static var _live: Array = []

var cx := 64.0               # the centre, grid cells (fx convention: (x - 256) / 512)
var cy := 64.0
var strength := 0.0          # the sim's intensity, 0..1
var age := 0.0               # seconds since the storm began
var wind := Vector2(1.0, 0.0)
var _shown := 0.0
var _dying := false
var _fade := 1.0
var _snow: GPUParticles3D
var _drift: GPUParticles3D
var _pmats: Array = []
var _dmats: Array = []
var _hmats: Array = []
var _hmap_img: Image
var _hmap_tex: ImageTexture
var _hmap_origin := Vector2.ZERO


# `wind_angle` (radians, grid frame) is the storm's wind heading: a pure
# function of the storm's id, so a replay draws the same storm.
static func make(wind_angle: float) -> Node3D:
	var n = load("res://render/BlizzardFx.gd").new()
	n.wind = Vector2(cos(wind_angle), sin(wind_angle))
	return n


func _ready() -> void:
	_live.append(self)
	_hmap_img = Image.create(HMAP_N, HMAP_N, false, Image.FORMAT_RF)
	_hmap_tex = ImageTexture.create_from_image(_hmap_img)
	_snow = _make_particles(0, SNOW_N, 2.4, 0, Color(0.95, 0.97, 1.0, 0.62))
	_drift = _make_particles(1, DRIFT_N, 2.8, 1, Color(0.90, 0.93, 0.98, 0.20))
	var disc := _disc(R_AREA * 1.12, 20, 72)
	for i in range(HAZE_LAYERS):
		var mi := MeshInstance3D.new()
		mi.mesh = disc
		var m := ShaderMaterial.new()
		m.shader = HAZE
		m.set_shader_parameter("r_area", R_AREA)
		m.set_shader_parameter("lift", float(HAZE_LIFT[i]))
		m.set_shader_parameter("opacity", float(HAZE_OPACITY[i]))
		m.set_shader_parameter("seed", float(i) * 1.37)
		m.set_shader_parameter("wind", wind)
		m.set_shader_parameter("hmap", _hmap_tex)
		m.set_shader_parameter("hmap_n", float(HMAP_N))
		m.render_priority = 1 + i
		mi.material_override = m
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.extra_cull_margin = 16.0
		add_child(mi)
		_hmats.append(m)
	_apply_uniforms()


func _exit_tree() -> void:
	_live.erase(self)


func _make_particles(mode: int, n: int, life: float, kind: int, c: Color) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	var pm := ShaderMaterial.new()
	pm.shader = PARTICLES
	pm.set_shader_parameter("mode", mode)
	pm.set_shader_parameter("col", c)
	pm.set_shader_parameter("r_area", R_AREA)
	pm.set_shader_parameter("wind", wind)
	pm.set_shader_parameter("hmap", _hmap_tex)
	pm.set_shader_parameter("hmap_n", float(HMAP_N))
	p.process_material = pm
	p.amount = n
	p.lifetime = life
	p.preprocess = life
	p.local_coords = true
	p.interpolate = false
	p.visibility_aabb = AABB(Vector3(-11, -2, -11), Vector3(22, 10, 22))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var q := QuadMesh.new()
	q.size = Vector2(1, 1)
	var dm := ShaderMaterial.new()
	dm.shader = DRAW
	dm.set_shader_parameter("kind", kind)
	dm.render_priority = 4
	q.material = dm
	p.draw_pass_1 = q
	p.amount_ratio = 0.0
	add_child(p)
	_pmats.append(pm)
	_dmats.append(dm)
	return p


# A flat disc in local wu (x, 0, z), rings x segs, the centre a fan.
static func _disc(r: float, rings: int, segs: int) -> ArrayMesh:
	var v := PackedVector3Array()
	var idx := PackedInt32Array()
	v.append(Vector3.ZERO)
	for i in range(1, rings + 1):
		var rr := r * float(i) / rings
		for j in range(segs):
			var a := TAU * float(j) / segs
			v.append(Vector3(cos(a) * rr, 0.0, sin(a) * rr))
	for j in range(segs):
		idx.append_array([0, 1 + j, 1 + (j + 1) % segs])
	for i in range(rings - 1):
		var b0 := 1 + i * segs
		var b1 := b0 + segs
		for j in range(segs):
			var j1 := (j + 1) % segs
			idx.append_array([b0 + j, b1 + j, b0 + j1, b0 + j1, b1 + j, b1 + j1])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


# --- Main's calls ------------------------------------------------------------
func set_storm(fx: float, fy: float, intensity: float, age_s: float) -> void:
	cx = fx
	cy = fy
	strength = clampf(intensity, 0.0, 1.0)
	age = age_s


# Ground heights round the centre: `alt(x, y)` -> raw altitude at grid points.
func set_ground(alt: Callable) -> void:
	if _hmap_img == null:
		return                     # not in the tree yet (a headless test's Main)
	var c0x := int(floor(cx)) - HMAP_N / 2
	var c0y := int(floor(cy)) - HMAP_N / 2
	for j in range(HMAP_N):
		for i in range(HMAP_N):
			var a := float(alt.call(c0x + i, c0y + j))
			_hmap_img.set_pixel(i, j, Color(maxf(a, 0.0) / 1024.0 * 4.0, 0, 0))
	_hmap_tex.update(_hmap_img)
	_hmap_origin = Vector2(float(c0x) - cx, float(c0y) - cy)


func dissolve() -> void:
	_dying = true


# --- per frame ---------------------------------------------------------------
func _process(delta: float) -> void:
	if _dying:
		_fade = maxf(0.0, _fade - delta / 2.5)
		if _fade <= 0.0:
			queue_free()
			return
	_shown = move_toward(_shown, strength * _fade, delta * 0.9)
	var dx := GlobeMesh.wrap_deltaf(GlobeMesh.origin.x, cx)
	var dy := GlobeMesh.wrap_deltaf(GlobeMesh.origin.y, cy)
	position = Vector3(GlobeMesh.origin.x + dx, 0.0, -(GlobeMesh.origin.y + dy))
	_snow.amount_ratio = clampf(_shown * 1.1, 0.0, 1.0)
	_drift.amount_ratio = clampf(_shown, 0.0, 1.0)
	_apply_uniforms()
	if _live.size() > 0 and _live[0] == self:
		_grade()


func _apply_uniforms() -> void:
	var f := GlobeMesh.curve_fwd
	var focus := Vector2(GlobeMesh.origin.x, -GlobeMesh.origin.y)
	var fwd := Vector2(f.x, -f.y)
	var right := Vector2(f.y, f.x)
	var ck: float = GlobeMesh.curve_k if GlobeMesh.flat else 0.0
	for m: ShaderMaterial in _dmats + _hmats:
		m.set_shader_parameter("curve_k", ck)
		m.set_shader_parameter("curve_focus", focus)
		m.set_shader_parameter("curve_fwd_w", fwd)
		m.set_shader_parameter("curve_right_w", right)
		m.set_shader_parameter("curve_sinp", GlobeMesh.curve_sinp)
		m.set_shader_parameter("curve_cosp", GlobeMesh.curve_cosp)
	for m: ShaderMaterial in _hmats:
		m.set_shader_parameter("strength", _shown)
		m.set_shader_parameter("age", age)
		m.set_shader_parameter("hmap_origin", _hmap_origin)
	for m: ShaderMaterial in _pmats:
		m.set_shader_parameter("strength", _shown)
		m.set_shader_parameter("hmap_origin", _hmap_origin)


# The gloom: how far the camera's focus is inside a storm, times its strength.
func _grade() -> void:
	var k := 0.0
	for n in _live:
		var d := Vector2(GlobeMesh.wrap_deltaf(n.cx, GlobeMesh.origin.x),
			GlobeMesh.wrap_deltaf(n.cy, GlobeMesh.origin.y)).length()
		var near := 1.0 - smoothstep(R_AREA * 0.7, R_AREA * 1.8, d)
		k = maxf(k, near * float(n._shown))
	if k <= 0.001:
		return
	GradeDirector.request_grade("blizzard", -GLOOM_BRIGHT * k, -GLOOM_SAT * k, GLOOM_CONTRAST * k)
