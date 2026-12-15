extends RefCounted
#
# THE THUNDERSTORM CLOUD'S ALTERNATIVE RENDERING TECHNIQUES (OURS, Ascension;
# DEV-ONLY). The shape is fixed (the puff layout `SpellCloud.layout` already made,
# "Narrow tower" by default); only HOW those puffs are drawn changes, selected by
# the env var THUNDER_CLOUD_RENDER=1..16 read in `SpellCloud.thunder_alt`. Unset
# (or 1) builds nothing here and the cloud is exactly the shipped one. Not a look
# key: one technique is to be chosen, after which this file shrinks to it.
# Comparison sheet: docs/ascension/thunder_cloud_render_4x4.jpg.
#
# build() adds the technique's nodes to `cloud` and returns the ShaderMaterials
# SpellCloud._apply must feed each frame (curvature, clock, gather, fade, flash).

const PUFF := preload("res://render/spell_cloud.gdshader")
const STYLE := preload("res://render/spell_cloud_style.gdshader")
const VOL := preload("res://render/spell_cloud_vol.gdshader")
const SLICE := preload("res://render/spell_cloud_slice.gdshader")
const MESH := preload("res://render/spell_cloud_mesh.gdshader")
const FOG := preload("res://render/spell_cloud_fog.gdshader")

const NAMES := ["Soft billboard puffs (current)", "Sun-lit fake normals", "Raymarched volume",
	"FogVolume (volumetric fog)", "Noise-displaced clay spheres", "Toon spheres + outline",
	"GPU particles (fine)", "Stacked alpha slices", "Crossed-quad cards", "Dithered 8-bit",
	"Inner-lightning storm", "Backlit silver lining", "Painterly strokes", "Flow-map billow",
	"Hybrid: solid core + puff fringe", "Isosurface raymarch", "Combo: lit normals + storm veins",
	"Combo, smoky grey", "Combo, smoky + hazy outer layer", "Combo, smoky + dark underside haze",
	"Combo, smoky + edge falloff", "Combo, all smoke layers", "Combo, smoky + local FogVolume base"]

static var _sphere: SphereMesh = null
static var _cards: ArrayMesh = null
static var _plane: PlaneMesh = null


static func bounds(puffs: Array) -> AABB:
	var lo := Vector3(1e9, 1e9, 1e9)
	var hi := Vector3(-1e9, -1e9, -1e9)
	for p in puffs:
		var c: Vector3 = p[0]
		var s: float = float(p[1]) * 1.15
		lo = lo.min(c - Vector3(s, s, s))
		hi = hi.max(c + Vector3(s, s, s))
	return AABB(lo, hi - lo)


# The puffs splatted into a voxel grid (height is the texture's depth axis), as a
# 3D R8 texture: density 0..1. Dev-only; ~0.3 s of GDScript for the tower.
static func bake_volume(puffs: Array, bb: AABB) -> ImageTexture3D:
	var nx := clampi(int(ceil(bb.size.x / 0.09)), 8, 64)
	var ny := clampi(int(ceil(bb.size.y / 0.09)), 8, 128)
	var nz := clampi(int(ceil(bb.size.z / 0.09)), 8, 64)
	var st := Vector3(bb.size.x / nx, bb.size.y / ny, bb.size.z / nz)
	var data := PackedFloat32Array()
	data.resize(nx * ny * nz)
	for pf in puffs:
		var c: Vector3 = pf[0]
		var s: float = float(pf[1]) * 0.95
		var s2 := s * s
		var lo := ((c - Vector3(s, s, s) - bb.position) / st).floor()
		var hi := ((c + Vector3(s, s, s) - bb.position) / st).ceil()
		var x0 := maxi(int(lo.x), 0)
		var x1 := mini(int(hi.x), nx - 1)
		var y0 := maxi(int(lo.y), 0)
		var y1 := mini(int(hi.y), ny - 1)
		var z0 := maxi(int(lo.z), 0)
		var z1 := mini(int(hi.z), nz - 1)
		for iy in range(y0, y1 + 1):
			var dy := bb.position.y + (iy + 0.5) * st.y - c.y
			for iz in range(z0, z1 + 1):
				var dz := bb.position.z + (iz + 0.5) * st.z - c.z
				var row := (iy * nz + iz) * nx
				for ix in range(x0, x1 + 1):
					var dx := bb.position.x + (ix + 0.5) * st.x - c.x
					var r2 := (dx * dx + dy * dy + dz * dz) / s2
					if r2 < 1.0:
						var k := 1.0 - r2
						data[row + ix] += k * k
	var imgs: Array[Image] = []
	for iy in range(ny):
		var b := PackedByteArray()
		b.resize(nx * nz)
		for iz in range(nz):
			for ix in range(nx):
				var d := data[(iy * nz + iz) * nx + ix]
				b[iz * nx + ix] = clampi(int((1.0 - exp(-d * 1.6)) * 255.0), 0, 255)
		imgs.append(Image.create_from_data(nx, nz, false, Image.FORMAT_R8, b))
	var t := ImageTexture3D.new()
	t.create(Image.FORMAT_R8, nx, nz, ny, false, imgs)
	return t


static func _common(m: ShaderMaterial, o: Dictionary, noise: Texture2D) -> void:
	m.set_shader_parameter("noise_tex", noise)
	m.set_shader_parameter("density", float(o.get("density", 1.0)))
	m.set_shader_parameter("darkness", float(o.get("darkness", 0.5)))
	m.set_shader_parameter("col_lit", o.get("lit", Color(0.82, 0.84, 0.88)))
	m.set_shader_parameter("col_dark", o.get("dark", Color(0.12, 0.12, 0.15)))
	m.set_shader_parameter("flash_r", maxf(float(o.get("radius", 5.0)) * 0.55, 1.5))
	m.set_shader_parameter("read_cap", float(o.get("read_cap", 0.5)))
	m.set_shader_parameter("swirl", float(o.get("swirl", 0.0)))
	m.render_priority = 2


static func _mmi(cloud: Node3D, mm: MultiMesh, mat: Material, bb: AABB) -> MultiMeshInstance3D:
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = mm
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = bb.grow(3.0)
	mi.extra_cull_margin = 40.0
	cloud.add_child(mi)
	return mi


static func _puff_mm(puffs: Array, mesh: Mesh, yaw := false, scale := 1.0) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = mesh
	mm.instance_count = puffs.size()
	for i in range(puffs.size()):
		var p: Array = puffs[i]
		var b := Basis()
		if yaw:
			b = Basis(Vector3.UP, float(p[2]) * TAU)
		b = b.scaled(Vector3.ONE * (float(p[1]) * scale if (yaw or mesh is SphereMesh) else 1.0))
		mm.set_instance_transform(i, Transform3D(b, p[0]))
		mm.set_instance_custom_data(i, Color(p[1], p[2], p[3], p[4]))
	return mm


static func _sphere_mesh() -> SphereMesh:
	if _sphere == null:
		_sphere = SphereMesh.new()
		_sphere.radius = 1.0
		_sphere.height = 2.0
		_sphere.radial_segments = 20
		_sphere.rings = 10
	return _sphere


# Three mutually perpendicular unit quads (an axis cross): vertical X and Z
# cards plus a horizontal one, so the card never vanishes edge-on from above.
static func _card_mesh() -> ArrayMesh:
	if _cards != null:
		return _cards
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	var idx := PackedInt32Array()
	var q := [[Vector3(-1, -1, 0), Vector3(1, -1, 0), Vector3(1, 1, 0), Vector3(-1, 1, 0)],
		[Vector3(0, -1, -1), Vector3(0, -1, 1), Vector3(0, 1, 1), Vector3(0, 1, -1)],
		[Vector3(-1, 0, -1), Vector3(1, 0, -1), Vector3(1, 0, 1), Vector3(-1, 0, 1)]]
	for k in range(3):
		var b := v.size()
		for c in q[k]:
			v.append(c)
		uv.append_array([Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), Vector2(0, 0)])
		idx.append_array([b, b + 1, b + 2, b, b + 2, b + 3])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_TEX_UV] = uv
	var nrm := PackedVector3Array()
	for k in range(3):
		for c in range(4):
			nrm.append([Vector3(0, 0, 1), Vector3(1, 0, 0), Vector3(0, 1, 0)][k])
	arr[Mesh.ARRAY_NORMAL] = nrm
	arr[Mesh.ARRAY_INDEX] = idx
	_cards = ArrayMesh.new()
	_cards.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return _cards


# Returns the materials to feed. `noise` is SpellCloud's shared noise texture.
static func build(cloud: Node3D, puffs: Array, o: Dictionary, render: int, noise: Texture2D,
		quad: Mesh) -> Array:
	var mats: Array = []
	var bb := bounds(puffs)
	var top := bb.end.y
	match render:
		17, 18, 19, 20, 21, 22, 23:
			var m := ShaderMaterial.new()
			m.shader = STYLE
			_common(m, o, noise)
			m.set_shader_parameter("style", 7)
			var smoky := render != 17
			m.set_shader_parameter("smoke", 1.0 if smoky else 0.0)
			m.set_shader_parameter("axis_r", float(o.get("tower_r", 1.0)) * 1.6)
			m.set_shader_parameter("axis_fade", 1.0 if render in [21, 22] else 0.0)
			# The Hurricane's storm looks (SpellCloud.hurricane_storm) override these.
			if o.has("smoke"):
				m.set_shader_parameter("smoke", float(o["smoke"]))
			if o.has("fade_r"):
				m.set_shader_parameter("axis_r", float(o["fade_r"]))
				m.set_shader_parameter("axis_fade", float(o.get("fade_k", 1.0)))
			if o.has("swirl_flat"):
				m.set_shader_parameter("swirl_flat", float(o["swirl_flat"]))
			_mmi(cloud, _puff_mm(puffs, quad), m, bb)
			mats.append(m)
			if render in [19, 22]:
				# A hazy outer layer: bigger, thinner, greyer puffs behind the mass.
				var h := ShaderMaterial.new()
				h.shader = STYLE
				_common(h, o, noise)
				h.set_shader_parameter("style", 7)
				h.set_shader_parameter("smoke", 1.0)
				h.set_shader_parameter("size_mul", 1.75)
				h.set_shader_parameter("density", 0.32)
				h.render_priority = 1
				_mmi(cloud, _puff_mm(puffs, quad), h, bb)
				mats.append(h)
			if render in [20, 22]:
				# A dark haze under the base: the lowest puffs only, big and dark.
				var low: Array = []
				for p in puffs:
					if float(p[3]) < 0.4:
						low.append(p)
				var u := ShaderMaterial.new()
				u.shader = STYLE
				_common(u, o, noise)
				u.set_shader_parameter("style", 7)
				u.set_shader_parameter("smoke", 1.0)
				u.set_shader_parameter("size_mul", 2.1)
				u.set_shader_parameter("density", 0.5)
				u.set_shader_parameter("col_lit", Color(0.16, 0.17, 0.21))
				u.set_shader_parameter("col_dark", Color(0.02, 0.02, 0.03))
				u.render_priority = 3
				_mmi(cloud, _puff_mm(low, quad), u, bb)
				mats.append(u)
			if render == 23:
				var fm := ShaderMaterial.new()
				fm.shader = FOG
				_common(fm, o, noise)
				fm.set_shader_parameter("vol", bake_volume(puffs, bb))
				fm.set_shader_parameter("box_size", bb.size)
				var sub := AABB(bb.position, Vector3(bb.size.x, bb.size.y * 0.32, bb.size.z))
				fm.set_shader_parameter("box_off", sub.get_center() - bb.get_center())
				fm.set_shader_parameter("density", 1.8)
				var fv2 := FogVolume.new()
				fv2.shape = RenderingServer.FOG_VOLUME_SHAPE_BOX
				fv2.size = sub.size
				fv2.position = sub.get_center()
				fv2.material = fm
				cloud.add_child(fv2)
				cloud.ready.connect(func(): _enable_volumetric_fog(cloud, 96, 64), CONNECT_ONE_SHOT)
				mats.append(fm)
		2, 10, 11, 12, 13, 14:
			var m := ShaderMaterial.new()
			m.shader = STYLE
			_common(m, o, noise)
			m.set_shader_parameter("style", {2: 1, 10: 2, 11: 3, 12: 4, 13: 5, 14: 6}[render])
			if render == 11:
				m.set_shader_parameter("darkness", 1.0)
				m.set_shader_parameter("glow", 0.7)
			if render == 12:
				m.set_shader_parameter("darkness", 0.9)
			_mmi(cloud, _puff_mm(puffs, quad), m, bb)
			mats.append(m)
		3, 16:
			var m := ShaderMaterial.new()
			m.shader = VOL
			_common(m, o, noise)
			m.set_shader_parameter("vol", bake_volume(puffs, bb))
			m.set_shader_parameter("box_min", bb.position)
			m.set_shader_parameter("box_max", bb.end)
			m.set_shader_parameter("mode", 0 if render == 3 else 1)
			m.set_shader_parameter("steps", 28 if render == 3 else 20)
			var bx := BoxMesh.new()
			bx.size = Vector3.ONE
			var mi := MeshInstance3D.new()
			mi.mesh = bx
			mi.material_override = m
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.custom_aabb = bb.grow(3.0)
			mi.extra_cull_margin = 40.0
			cloud.add_child(mi)
			mats.append(m)
		4:
			var m := ShaderMaterial.new()
			m.shader = FOG
			_common(m, o, noise)
			m.set_shader_parameter("vol", bake_volume(puffs, bb))
			var fv := FogVolume.new()
			fv.shape = RenderingServer.FOG_VOLUME_SHAPE_BOX
			m.set_shader_parameter("box_size", bb.size)
			fv.size = bb.size
			fv.position = bb.get_center()
			fv.material = m
			cloud.add_child(fv)
			cloud.ready.connect(func(): _enable_volumetric_fog(cloud), CONNECT_ONE_SHOT)
			mats.append(m)
		5, 6, 15:
			var m := ShaderMaterial.new()
			m.shader = MESH
			_common(m, o, noise)
			m.set_shader_parameter("toon", 1 if render == 6 else 0)
			if render == 15:
				m.set_shader_parameter("core_scale", 0.62)
				m.set_shader_parameter("darkness", 0.95)
			if render == 6:
				var om := ShaderMaterial.new()
				om.shader = MESH
				_common(om, o, noise)
				om.set_shader_parameter("outline_pass", true)
				m.next_pass = om
				mats.append(om)
			m.render_priority = 0
			var mmx := _mmi(cloud, _puff_mm(puffs, _sphere_mesh()), m, bb)
			mats.append(m)
			if render == 15:
				var f := ShaderMaterial.new()
				f.shader = PUFF
				f.set_shader_parameter("noise_tex", noise)
				f.set_shader_parameter("density", 0.62)
				f.set_shader_parameter("size_mul", 1.2)
				f.set_shader_parameter("darkness", float(o.get("darkness", 0.8)))
				f.set_shader_parameter("col_lit", o.get("lit", Color(0.8, 0.82, 0.9)))
				f.set_shader_parameter("col_dark", o.get("dark", Color(0.06, 0.06, 0.09)))
				f.set_shader_parameter("flash_r", maxf(float(o.get("radius", 5.0)) * 0.55, 1.5))
				f.set_shader_parameter("read_cap", float(o.get("read_cap", 0.5)))
				f.render_priority = 2
				_mmi(cloud, _puff_mm(puffs, quad), f, bb)
				mats.append(f)
		7:
			var m := ShaderMaterial.new()
			m.shader = STYLE
			_common(m, o, noise)
			m.set_shader_parameter("vmode", 2)
			m.set_shader_parameter("cloud_top", top)
			m.set_shader_parameter("density", 0.55)
			var gp := GPUParticles3D.new()
			gp.amount = 3600
			gp.lifetime = 6.0
			gp.preprocess = 6.0
			gp.local_coords = true
			gp.explosiveness = 0.0
			gp.randomness = 1.0
			gp.fixed_fps = 0
			gp.visibility_aabb = bb.grow(3.0)
			var pm := ParticleProcessMaterial.new()
			pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_POINTS
			var pts := PackedFloat32Array()
			for p in puffs:
				var c: Vector3 = p[0]
				pts.append_array([c.x, c.y, c.z])
			var pimg := Image.create_from_data(puffs.size(), 1, false, Image.FORMAT_RGBF, pts.to_byte_array())
			pm.emission_point_texture = ImageTexture.create_from_image(pimg)
			pm.emission_point_count = puffs.size()
			pm.gravity = Vector3.ZERO
			pm.direction = Vector3(0, 1, 0)
			pm.spread = 180.0
			pm.initial_velocity_min = 0.6
			pm.initial_velocity_max = 2.4
			pm.damping_min = 2.6
			pm.damping_max = 3.4
			pm.scale_min = 0.16
			pm.scale_max = 0.34
			var gr := Gradient.new()
			gr.offsets = PackedFloat32Array([0.0, 0.25, 0.75, 1.0])
			gr.colors = PackedColorArray([Color(1, 1, 1, 0), Color(1, 1, 1, 1), Color(1, 1, 1, 1), Color(1, 1, 1, 0)])
			var gt := GradientTexture1D.new()
			gt.gradient = gr
			pm.color_ramp = gt
			gp.process_material = pm
			gp.draw_pass_1 = quad
			gp.material_override = m
			gp.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			gp.extra_cull_margin = 40.0
			cloud.add_child(gp)
			mats.append(m)
		8:
			var m := ShaderMaterial.new()
			m.shader = SLICE
			_common(m, o, noise)
			m.set_shader_parameter("vol", bake_volume(puffs, bb))
			m.set_shader_parameter("box_min", bb.position)
			m.set_shader_parameter("box_max", bb.end)
			if _plane == null:
				_plane = PlaneMesh.new()
				_plane.size = Vector2.ONE
			var n := 26
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_custom_data = true
			mm.mesh = _plane
			mm.instance_count = n
			for i in range(n):
				mm.set_instance_transform(i, Transform3D())
				mm.set_instance_custom_data(i, Color((float(i) + 0.5) / float(n), 0, 0, 0))
			_mmi(cloud, mm, m, bb)
			mats.append(m)
		9:
			var m := ShaderMaterial.new()
			m.shader = STYLE
			_common(m, o, noise)
			m.set_shader_parameter("vmode", 1)
			m.set_shader_parameter("size_mul", 1.25)
			_mmi(cloud, _puff_mm(puffs, _card_mesh(), true), m, bb)
			mats.append(m)
	return mats


# Godot's volumetric fog is an Environment feature (Forward+/Mobile). Switch it on
# with no global density, so only FogVolumes add any; dev-only, left on.
static func _enable_volumetric_fog(cloud: Node3D, vs := 192, vd := 128) -> void:
	var tree := cloud.get_tree()
	if tree == null:
		return
	for we in tree.root.find_children("*", "WorldEnvironment", true, false):
		var env: Environment = (we as WorldEnvironment).environment
		if env == null:
			continue
		env.volumetric_fog_enabled = true
		env.volumetric_fog_density = 0.0
		env.volumetric_fog_albedo = Color(1, 1, 1)
		env.volumetric_fog_emission = Color(0, 0, 0)
		env.volumetric_fog_length = 90.0
		env.volumetric_fog_detail_spread = 1.5
		env.volumetric_fog_gi_inject = 0.0
		env.volumetric_fog_ambient_inject = 0.0
		env.volumetric_fog_temporal_reprojection_enabled = true
	RenderingServer.environment_set_volumetric_fog_volume_size(vs, vd)
