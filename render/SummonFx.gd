extends Node3D
#
# SHARED PIECES OF THE SUMMONS SPELLS' ASCENSION LOOKS (OURS): Ghost Army
# (render/GhostArmyVfx.gd), Angel of Death (render/AngelVfx.gd) and Armageddon
# (render/ArmageddonVfx.gd). Static builders for the shared materials, particle
# systems and terrain-seated ground discs, and this node itself: a SHORT-LIVED
# effect (a summoning flash, a vanish burst, a light column) made of "items"
# that grow, rise and fade over their own lives, driven by advance(dt) from the
# game clock and freed through it — the same contract as render/BlastVfx.gd.
#
# RENDER ONLY. Nothing here reads or writes the simulation.
#
# Sizes are world units (1 wu = 1 grid cell; a brave stands ~0.5 wu tall).

const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")

const SHADER_DIR := "res://render/"

static var _shader_cache := {}
static var _quad: QuadMesh = null
static var _beam_quad: QuadMesh = null
static var _tex_cache := {}

var age := 0.0
var total := 0.1
var _items: Array = []


# --- shared resources -------------------------------------------------------------

static func shader(name: String, replace_from := "", replace_to := "") -> Shader:
	var key := "%s:%s" % [name, replace_to]
	if _shader_cache.has(key):
		return _shader_cache[key]
	var code := FileAccess.get_file_as_string(SHADER_DIR + name + ".gdshader")
	if replace_from != "":
		code = code.replace(replace_from, replace_to)
	var sh := Shader.new()
	sh.code = code
	_shader_cache[key] = sh
	return sh


static func material(name: String, params := {}) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = shader(name)
	for k in params:
		m.set_shader_parameter(k, params[k])
	return m


static func quad_mesh() -> QuadMesh:
	if _quad == null:
		_quad = QuadMesh.new()
		_quad.size = Vector2.ONE
	return _quad


# A unit quad standing on its foot (y 0..1), for summon_beam.
static func beam_mesh() -> QuadMesh:
	if _beam_quad == null:
		_beam_quad = QuadMesh.new()
		_beam_quad.size = Vector2.ONE
		_beam_quad.center_offset = Vector3(0, 0.5, 0)
	return _beam_quad


static func dot_texture() -> GradientTexture2D:
	if _tex_cache.has("dot"):
		return _tex_cache["dot"]
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.3, 1.0])
	g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.4), Color(1, 1, 1, 0)])
	var t := GradientTexture2D.new()
	t.gradient = g
	t.fill = GradientTexture2D.FILL_RADIAL
	t.fill_from = Vector2(0.5, 0.5)
	t.fill_to = Vector2(1.0, 0.5)
	t.width = 64
	t.height = 64
	_tex_cache["dot"] = t
	return t


static func ramp(cols: Array, offs: Array) -> GradientTexture1D:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array(offs)
	g.colors = PackedColorArray(cols)
	var t := GradientTexture1D.new()
	t.gradient = g
	return t


static func curve(points: Array) -> CurveTexture:
	var c := Curve.new()
	for p in points:
		c.add_point(p)
	var t := CurveTexture.new()
	t.curve = c
	return t


static func billboard(mat: ShaderMaterial, size: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = quad_mesh()
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.scale = Vector3.ONE * size
	# The terrain shader drops the ground (curvature) under unshifted AABBs.
	mi.extra_cull_margin = 40.0
	return mi


# A GPU particle system of soft dots (vertex colour from the process
# material's ramp). World-space particles unless `local` — a trail stays where
# it was shed while its emitter flies on.
static func particles(amount: int, life: float, pm: ParticleProcessMaterial, size: float,
		additive: bool, one_shot := false, local := false) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.amount = amount
	p.lifetime = life
	p.one_shot = one_shot
	p.explosiveness = 0.9 if one_shot else 0.0
	p.local_coords = local
	p.fixed_fps = 0
	p.visibility_aabb = AABB(Vector3(-16, -16, -16), Vector3(32, 32, 32))
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	p.process_material = pm
	var q := QuadMesh.new()
	q.size = Vector2(size, size)
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.vertex_color_use_as_albedo = true
	m.albedo_texture = dot_texture()
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if additive else BaseMaterial3D.BLEND_MODE_MIX
	m.disable_fog = true
	q.material = m
	p.draw_pass_1 = q
	return p


static func process_material(dir: Vector3, spread: float, v0: float, v1: float,
		gravity: Vector3, cols: Array, offs: Array, emit_r := 0.1) -> ParticleProcessMaterial:
	var e := ParticleProcessMaterial.new()
	e.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	e.emission_sphere_radius = emit_r
	e.direction = dir
	e.spread = spread
	e.initial_velocity_min = v0
	e.initial_velocity_max = v1
	e.gravity = gravity
	e.damping_min = 0.3
	e.damping_max = 0.9
	e.scale_min = 0.5
	e.scale_max = 1.0
	e.scale_curve = curve([Vector2(0, 0.4), Vector2(0.25, 1.0), Vector2(1, 0.1)])
	e.color_ramp = ramp(cols, offs)
	return e


# A disc of `radius` wu round grid point (fx, fy), every vertex seated on the
# terrain and dropped by the curvature as the terrain is (BlastVfx._add_ring's
# construction). Vertices are relative to the centre's own seated point, which
# is returned in "centre" — put the node there.
static func ground_disc(world: PopWorld, fx: float, fy: float, radius: float,
		lift := 0.08) -> Dictionary:
	var nr := 10
	var ns := 36
	var hc := GlobeMesh.alt_bilinear(world, fx, fy) / float(PopWorld.MAX_ALT) * GlobeMesh.height_wu()
	var centre: Vector3 = GlobeMesh.flat_pos(fx, fy, hc + lift)
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	for ri in range(nr + 1):
		var rad := radius * float(ri) / float(nr)
		for si in range(ns):
			var ang := TAU * float(si) / float(ns)
			var x := fx + cos(ang) * rad
			var y := fy + sin(ang) * rad
			var h := GlobeMesh.alt_bilinear(world, x, y) / float(PopWorld.MAX_ALT) \
					* GlobeMesh.height_wu() + lift
			verts.append(GlobeMesh.flat_pos(x, y, h) - centre)
	for ri in range(nr):
		for si in range(ns):
			var a := ri * ns + si
			var b := ri * ns + (si + 1) % ns
			var c := (ri + 1) * ns + si
			var d := (ri + 1) * ns + (si + 1) % ns
			idx.append_array(PackedInt32Array([a, b, c, b, d, c]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return {"mesh": mesh, "centre": centre}


# --- the short-lived effect node ------------------------------------------------

# One animated piece: scale s0 -> s1 and height l0 -> l1 over `life` seconds
# starting `delay` seconds in; its material's `age` (or `prog`) runs 0..1.
func add_item(node: Node3D, mat: ShaderMaterial, life: float, s0: float, s1: float,
		l0 := 0.0, l1 := 0.0, delay := 0.0, key := "age") -> Dictionary:
	if node is GeometryInstance3D and (node as GeometryInstance3D).material_override == null:
		(node as GeometryInstance3D).material_override = mat
	add_child(node)
	var d := {"node": node, "mat": mat, "life": life, "s0": s0, "s1": s1,
			"l0": l0, "l1": l1, "delay": delay, "key": key, "fixed_scale": false}
	_items.append(d)
	total = maxf(total, delay + life + 0.05)
	node.visible = false
	return d


# A particle system that emits for `emit_for` seconds then dies with its
# particles' lifetime.
func add_particles(p: GPUParticles3D, emit_for: float, delay := 0.0) -> void:
	add_child(p)
	p.emitting = delay <= 0.0
	_items.append({"particles": p, "emit_for": emit_for, "delay": delay})
	total = maxf(total, delay + emit_for + p.lifetime + 0.05)


func _apply() -> void:
	for it in _items:
		var d0 := float(it.get("delay", 0.0))
		if it.has("particles"):
			var p: GPUParticles3D = it["particles"]
			var on := age >= d0 and age < d0 + float(it["emit_for"])
			if p.emitting != on and not (p.one_shot and age >= d0 + 0.05):
				p.emitting = on
			continue
		var node: Node3D = it["node"]
		var t := (age - d0) / float(it["life"])
		node.visible = t >= 0.0 and t < 1.0
		if not node.visible:
			continue
		var e := 1.0 - pow(1.0 - t, 2.0)
		if not bool(it["fixed_scale"]):
			var s := lerpf(float(it["s0"]), float(it["s1"]), e)
			if it.has("sy"):
				node.scale = Vector3(s, float(it["sy"]), s)
			else:
				node.scale = Vector3.ONE * s
		var base: Vector3 = it.get("base", Vector3.ZERO)
		node.position = base + Vector3(0, lerpf(float(it["l0"]), float(it["l1"]), e), 0)
		var mat: ShaderMaterial = it["mat"]
		mat.set_shader_parameter(String(it["key"]), t)
		mat.set_shader_parameter("time_s", age)


# Game-clock step; returns false once the node has freed itself.
func advance(dt: float) -> bool:
	if not is_instance_valid(self) or is_queued_for_deletion():
		return false
	age += dt
	_apply()
	if age >= total:
		queue_free()
		return false
	return true
