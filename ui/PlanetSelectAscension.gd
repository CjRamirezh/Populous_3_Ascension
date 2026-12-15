extends SubViewportContainer
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
#
# THE ASCENSION PLANET SELECT — OURS. Nothing here is decoded; the faithful
# screen (and the decode) is ui/PlanetSelect.gd, which still owns everything
# that is not pixels: the bodies and their orbits (plsdata), the camera's
# chase, the selection, the input and the gold level bar. This node only
# replaces the sky, the bodies and the rings with a real 3D scene, drawn
# behind the bar:
#
#   PLANETS  one sphere per level, lit by the sun (a terminator on each),
#            textured in render/solar/solar_planet.gdshader from that level's
#            own data: its altitudes (gamedata/levl20NN.dat, the land/sea test
#            and the relief) and its theme ground art (plstxNNN, the very map
#            the original wraps on its spheres), plus oceans, ice caps, clouds
#            and an atmosphere rim. Spinning slowly.
#   SUN      an animated convecting surface that blooms (solar_sun), a
#            layered corona with drifting streamers, a lens flare; it is the
#            light the planets are lit by.
#   RINGS    each orbit an anti-aliased glowing line of constant pixel width
#            (render/solar/solar_ring.gdshader): faint for levels not reached,
#            blue for a ring holding a played level, gold for the selected
#            level's, with a comet trail behind the selected world.
#   SKY      three hashed star layers + a nebula at infinity (solar_sky), and
#            a parallax shell of 2,500 near stars (one MultiMesh).
#   HALOS    every planet's outer atmosphere and the selection glow (one
#            MultiMesh).
#
# Three sub-looks, each its own Settings key and LookRows line, read from
# host.asc_look every frame and pushed live: solar_planets "map" (each world
# wears its own plstx image, sea and land, with an atmosphere of its own sea's
# hue) or "terrain" (the shared oceans/ice/clouds above); solar_sun "fiery"
# (the intro movie's yellow core, red limb, flame tongues, lens ring) or
# "plasma"; solar_sky "cool" (blue-black, teal/blue nebulae, an ember haze by
# the sun, cool-white stars, steel/ice rings) or "nebula".
#
# The engine's left-handed world (x right, y up, z into the screen) maps to
# Godot's with z negated (`g()`); the camera is the faithful screen's eye and
# look point, its vertical field the engine's focal 400 over 480 rows.
# Textures are built once per level and cached for the process (`_cache`).

const PlanetPlanet = preload("res://render/solar/solar_planet.gdshader")
const RingShader = preload("res://render/solar/solar_ring.gdshader")
const SunShader = preload("res://render/solar/solar_sun.gdshader")
const CoronaShader = preload("res://render/solar/solar_corona.gdshader")
const HaloShader = preload("res://render/solar/solar_halo.gdshader")
const StarShader = preload("res://render/solar/solar_stars.gdshader")
const SkyShader = preload("res://render/solar/solar_sky.gdshader")
const UwSolarSystem = preload("res://ui/UwSolarSystem.gd")

const NEAR_STARS := 2500
const RING_SEGS := 256
# Ring colours by the faithful screen's ring state (PlanetSelect._targets):
# 0 no level on it played yet, 1 holds an earlier level, 2 the selected one's.
const RING_COLOUR := [Color(0.85, 0.55, 0.3), Color(0.35, 0.65, 1.0), Color(1.0, 0.85, 0.5)]
const RING_CORE := [0.35, 0.75, 1.25]
const RING_GLOW := [0.10, 0.30, 0.55]
# Settings.solar_sky "cool": steel blue #6FA8C8 at ~0.55 for a ring not yet
# reached, pale ice #B8E0F0 for one holding a played level and, brighter, for
# the selected level's (the decoded ring states keep their meaning).
const RING_COLOUR_COOL := [Color("6FA8C8"), Color("B8E0F0"), Color("B8E0F0")]
const RING_CORE_COOL := [0.4, 0.55, 1.0]
const RING_GLOW_COOL := [0.05, 0.14, 0.35]

static var _cache := {}                    # level -> {alt, shelf, ground, deep, shallow, atmo}

var host = null                            # ui/PlanetSelect.gd
var viewport: SubViewport = null
var camera: Camera3D = null
var _planets := {}                         # body index -> MeshInstance3D
var _ring_nodes: Array = []                # MeshInstance3D per host ring
var _sun_node: MeshInstance3D = null
var _corona: MeshInstance3D = null
var _halos: MultiMeshInstance3D = null
var _stars: MultiMeshInstance3D = null
var _sky_mat: ShaderMaterial = null
var _time := 0.0
var _look_applied := false
var _star_temp := PackedFloat32Array()     # per near star: temperature 0..1
var _star_bright := PackedFloat32Array()   # per near star: brightness
var _flare: Control = null
var _orbit_period := -1.0                  # harness --solar-orbit; -1 unread, 0 off
var _orbit_r := 0.0
var _orbit_h := 0.0
var _orbit_a0 := 0.0
var _orbit_elev := -1.0                    # radians above the plane; -1 = the screen's own
var _orbit_scale := 1.0                    # distance multiplier
var _tour_total := -1.0                    # harness --solar-tour; -1 unread, 0 off
var _tour_start_rel := Vector3.ZERO        # the screen's own eye, sun-relative


# Harness only (`--solar-tour [seconds]`, for showcase videos; not reachable
# in play): the whole system from 25 degrees up, then each planet GROUP (a
# body of the sun's with moons of its own), outermost first, seen from just
# outside its orbit with the sun behind it, then the moonless inner worlds,
# then the whole system again. Each stop holds, then the eye travels to the
# next in sun-relative cylinder coordinates (azimuth by the short way, radius
# and height eased) so a move never cuts through the sun. Targets are read
# live, so the worlds keep orbiting through the shot.
# Returns [eye, look point] in Godot space.
func _tour_pose(t: float) -> Array:
	var sun_p: Vector3 = g(host.bodies[host.sun]["pos"])
	var kids := {}
	for i in range(host.bodies.size()):
		kids.get_or_add(int(host.bodies[i]["parent"]), []).append(i)
	var groups: Array = []
	var inner_ext := 0.0
	for i in kids.get(host.sun, []):
		if kids.has(i):
			groups.append(i)
		else:
			inner_ext = maxf(inner_ext, float(host.bodies[i]["orbit"]) + float(host.bodies[i]["radius"]))
	groups.sort_custom(func(a, b): return float(host.bodies[a]["orbit"]) > float(host.bodies[b]["orbit"]))
	var half := tan(deg_to_rad(camera.fov) * 0.5)
	var poses: Array = []                      # [azimuth, radius, height, look point]
	var rel0 := _tour_start_rel
	var d0 := rel0.length()
	var a0 := atan2(rel0.z, rel0.x)
	var wide := [a0, d0 * cos(deg_to_rad(25.0)), d0 * sin(deg_to_rad(25.0)), sun_p]
	poses.append(wide)
	for gi in groups:
		var T: Vector3 = g(host.bodies[gi]["pos"])
		var ext := float(host.bodies[gi]["radius"]) * 3.0
		for k in kids[gi]:
			ext = maxf(ext, float(host.bodies[k]["orbit"]) + float(host.bodies[k]["radius"]))
		var d := ext / half * 1.5
		var rel := T - sun_p
		# From outside the group's orbit but 40 degrees round it (as seen
		# from the group), so the sun sits off to one side rather than
		# straight behind; aimed a little below the group, which lifts it
		# toward the middle of the frame against the screen's offset frustum.
		var e := deg_to_rad(28.0)
		var flat := Vector2(rel.x, rel.z).normalized()
		var side := flat.rotated(deg_to_rad(40.0))
		var ep := Vector2(T.x - sun_p.x, T.z - sun_p.z) + side * d * cos(e)
		poses.append([atan2(ep.y, ep.x), ep.length(), d * sin(e), T - Vector3.UP * d * 0.22])
	if inner_ext > 0.0:
		var di := inner_ext / half * 1.3
		var e2 := deg_to_rad(30.0)
		poses.append([a0 + PI * 0.5, di * cos(e2), di * sin(e2), sun_p])
	poses.append([a0 + PI, wide[1], wide[2], sun_p])
	var segs := poses.size() - 1
	var step_len := _tour_total / (float(segs) + 0.45)
	var hold := step_len * 0.45
	var s := clampf(t / step_len, 0.0, float(segs))
	var i0 := mini(int(s), segs)
	var f := clampf((t - float(i0) * step_len - hold) / (step_len - hold), 0.0, 1.0)
	var A: Array = poses[i0]
	var B: Array = poses[mini(i0 + 1, segs)]
	var u := f * f * (3.0 - 2.0 * f)
	var da := wrapf(float(B[0]) - float(A[0]), -PI, PI)
	var az2 := float(A[0]) + da * u
	var r := lerpf(float(A[1]), float(B[1]), u)
	var h := lerpf(float(A[2]), float(B[2]), u)
	var eye := sun_p + Vector3(cos(az2) * r, h, sin(az2) * r)
	var at: Vector3 = (A[3] as Vector3).lerp(B[3] as Vector3, u)
	return [eye, at]
var _flare_tex: Texture2D = null
var flare_vis := 0.0                       # 0..1, how much of the sun the camera sees
var sun_screen := Vector2.ZERO
var built_bodies := 0                      # tests: planets built
# The three sub-looks (Settings.solar_sun / solar_sky / solar_planets), read
# from host.asc_look every frame and applied live (CLAUDE.md rule 5).
var look := {"sun": "fiery", "sky": "cool", "planets": "map"}
var applied := {}                          # tests: the look's shader switches as last pushed
var ring_colour: Array = []                # tests: per ring, the colour last pushed
# Tests: what step() last handed the GPU, kept on the CPU (a headless
# renderer stores neither MultiMesh custom data nor shader parameters).
var halo_sel: PackedFloat32Array = []      # per body: the halo's selection alpha
var ring_head: PackedFloat32Array = []     # per ring: the comet head (-1 none)


static func g(p: Vector3) -> Vector3:
	return Vector3(p.x, p.y, -p.z)


func _init(planet_select = null) -> void:
	host = planet_select


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	show_behind_parent = true
	stretch = true
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	viewport = SubViewport.new()
	viewport.own_world_3d = true
	viewport.msaa_3d = Viewport.MSAA_4X
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(viewport)
	# The 3D scene's additive passes leave the render target's ALPHA below 1
	# (the sky writes 1, an additive quad's blend lowers it), and the container
	# composites by alpha — so every halo punched a dark disc into the sky.
	# The frame is opaque: draw it so.
	var opaque := Shader.new()
	opaque.code = "shader_type canvas_item;\nvoid fragment() { COLOR = vec4(texture(TEXTURE, UV).rgb, 1.0); }\n"
	var om := ShaderMaterial.new()
	om.shader = opaque
	material = om
	_build()


func _build() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	_sky_mat = ShaderMaterial.new()
	_sky_mat.shader = SkyShader
	sky.sky_material = _sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_32
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color.BLACK
	env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	env.glow_enabled = true
	env.glow_intensity = 0.9
	env.glow_strength = 1.0
	env.glow_bloom = 0.0
	env.glow_hdr_threshold = 1.0
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE
	for lv in [2, 3, 4, 5]:
		env.set_glow_level(lv, 1.0)
	var we := WorldEnvironment.new()
	we.environment = env
	viewport.add_child(we)

	camera = Camera3D.new()
	camera.keep_aspect = Camera3D.KEEP_HEIGHT
	# The engine's focal 400 px over its 480-row frame.
	camera.fov = rad_to_deg(2.0 * atan(240.0 / 400.0))
	camera.near = 2.0
	camera.far = 400000.0
	viewport.add_child(camera)
	camera.current = true

	if host == null or not host.have_data():
		return
	_read_look()
	var sphere := SphereMesh.new()
	sphere.radius = 1.0
	sphere.height = 2.0
	sphere.radial_segments = 96
	sphere.rings = 48
	for i in range(host.bodies.size()):
		var b: Dictionary = host.bodies[i]
		var mi := MeshInstance3D.new()
		mi.mesh = sphere
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var r := float(b["radius"])
		mi.scale = Vector3(r, r, r)
		var m := ShaderMaterial.new()
		if i == host.sun:
			m.shader = SunShader
			_sun_node = mi
		else:
			m.shader = PlanetPlanet
			_apply_level(m, int(b["level"]))
			m.set_shader_parameter("spin", float(i) * 1.3)
			m.set_shader_parameter("seed", float(i) * 3.7)
			_planets[i] = mi
			built_bodies += 1
		mi.material_override = m
		viewport.add_child(mi)
	_build_corona()
	_build_rings()
	_build_halos()
	_build_stars()
	_build_flare()


# --- per-level textures, built once ---------------------------------------

# `uw`: `level` is an Undiscovered Worlds NUMBER 1..12 (ui/UwSolarSystem.gd):
# its own level file and its painted map stand in for levl20NN / plstxNNN.
static func level_data(level: int, uw := false) -> Dictionary:
	var key := level + (1000 if uw else 0)
	if _cache.has(key):
		return _cache[key]
	var out := {}
	var path := "res://gamedata/levl20%02d.dat" % level
	if uw:
		path = UwSolarSystem.level_path(level)
	var alt := PackedFloat32Array()
	alt.resize(128 * 128)
	var land_px := PackedByteArray()
	land_px.resize(128 * 128)
	var f := FileAccess.open(path, FileAccess.READ)
	if f != null and f.get_length() >= 32768:
		var raw := f.get_buffer(32768)
		for i in range(128 * 128):
			var a := raw.decode_u16(i * 2)
			alt[i] = float(a) / 1024.0
			land_px[i] = 255 if a > 0 else 0
		f.close()
	var alt_img := Image.create_from_data(128, 128, false, Image.FORMAT_RF, alt.to_byte_array())
	out["alt"] = ImageTexture.create_from_image(alt_img)
	# The shelf: the land mask blurred over the TORUS — tile it 3x3, shrink and
	# grow it back with native filtering, keep the middle tile.
	var mask := Image.create_from_data(128, 128, false, Image.FORMAT_L8, land_px)
	var big := Image.create(384, 384, false, Image.FORMAT_L8)
	for ty in range(3):
		for tx in range(3):
			big.blit_rect(mask, Rect2i(0, 0, 128, 128), Vector2i(tx * 128, ty * 128))
	big.resize(48, 48, Image.INTERPOLATE_BILINEAR)
	big.resize(384, 384, Image.INTERPOLATE_CUBIC)
	var shelf := big.get_region(Rect2i(128, 128, 128, 128))
	out["shelf"] = ImageTexture.create_from_image(shelf)
	# The theme's ground art, and the sea colour read off it (where alt == 0).
	var gp := "res://gamedata/panel/planets/plstx%03d.png" % level
	var sea := Color(0.05, 0.2, 0.35)
	if uw or FileAccess.file_exists(gp):
		var src: Image = UwSolarSystem.planet_map(level) if uw else Image.load_from_file(gp)
		var img: Image = src.duplicate() as Image if uw and src != null else src
		if img != null and not img.is_empty():
			img.convert(Image.FORMAT_RGBA8)
			var sum := Vector3.ZERO
			var n := 0
			for y in range(0, 128, 4):
				for x in range(0, 128, 4):
					if land_px[y * 128 + x] == 0:
						var c := img.get_pixel(x * 4 + 2, y * 4 + 2)
						sum += Vector3(c.r, c.g, c.b)
						n += 1
			if n > 0:
				sum /= float(n)
				sea = Color(sum.x, sum.y, sum.z)
			img.generate_mipmaps()
			out["ground"] = ImageTexture.create_from_image(img)
	# The sea: the theme's own water, deepened and given a little more colour;
	# the atmosphere: that hue, lifted toward a pale sky.
	var deep := sea
	deep.s = minf(1.0, deep.s * 1.3 + 0.1)
	deep.v = clampf(deep.v * 1.1, 0.22, 0.45)
	var shallow := sea.lightened(0.3)
	shallow.s = minf(1.0, shallow.s * 1.3 + 0.1)
	shallow.v = clampf(shallow.v * 1.6, 0.45, 0.8)
	var atmo := sea.lerp(Color(0.55, 0.75, 1.0), 0.55)
	atmo.v = maxf(atmo.v, 0.75)
	# Settings.solar_planets "map": the atmosphere is the planet's OWN sea hue
	# (teal, violet, ember red...), kept saturated and lifted to a glow.
	var atmo_map := Color.from_hsv(sea.h, clampf(sea.s * 1.15, 0.25, 0.85), 0.85)
	out["deep"] = deep
	out["shallow"] = shallow
	out["atmo"] = atmo
	out["atmo_map"] = atmo_map
	out["sea"] = sea
	_cache[key] = out
	return out


func _apply_level(m: ShaderMaterial, level: int) -> void:
	var d := level_data(level, host != null and bool(host.uw))
	m.set_shader_parameter("alt_tex", d["alt"])
	m.set_shader_parameter("shelf_tex", d["shelf"])
	if d.has("ground"):
		m.set_shader_parameter("ground", d["ground"])
	m.set_shader_parameter("ocean_deep", d["deep"])
	m.set_shader_parameter("ocean_shallow", d["shallow"])
	m.set_shader_parameter("atmo", d["atmo_map"] if look["planets"] == "map" else d["atmo"])
	m.set_shader_parameter("map_albedo", 1.0 if look["planets"] == "map" else 0.0)


# --- the sun's corona, the rings, the halos, the stars ----------------------

func _billboard_quad() -> QuadMesh:
	var q := QuadMesh.new()
	q.size = Vector2(2, 2)
	return q


func _build_corona() -> void:
	if _sun_node == null:
		return
	_corona = MeshInstance3D.new()
	_corona.mesh = _billboard_quad()
	var m := ShaderMaterial.new()
	m.shader = CoronaShader
	_corona.material_override = m
	var r := float(host.bodies[host.sun]["radius"]) * 4.0
	_corona.scale = Vector3(r, r, r)
	_corona.extra_cull_margin = 16384.0
	_corona.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	viewport.add_child(_corona)


# One ribbon in the orbital plane, built at the engine's orbit angle: vertex
# angle a at (cos a, 0, -sin a) * r (the z flip), u = a / 360.
static func ring_mesh(radius: float, half_w: float, segs := RING_SEGS) -> ArrayMesh:
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	var idx := PackedInt32Array()
	for k in range(segs + 1):
		var a := TAU * float(k) / float(segs)
		var d := Vector3(cos(a), 0.0, -sin(a))
		v.append(d * (radius - half_w))
		uv.append(Vector2(float(k) / float(segs), 0.0))
		v.append(d * (radius + half_w))
		uv.append(Vector2(float(k) / float(segs), 1.0))
		if k < segs:
			var o := k * 2
			idx.append_array(PackedInt32Array([o, o + 1, o + 2, o + 1, o + 3, o + 2]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


static func ring_half_width(radius: float) -> float:
	return clampf(radius * 0.05, 3.0, 40.0)


func _build_rings() -> void:
	for rg in host.rings:
		var r := float(rg["radius"])
		var hw := ring_half_width(r)
		var mi := MeshInstance3D.new()
		mi.mesh = ring_mesh(r, hw)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var m := ShaderMaterial.new()
		m.shader = RingShader
		m.set_shader_parameter("half_width", hw)
		mi.material_override = m
		viewport.add_child(mi)
		_ring_nodes.append(mi)


func _build_halos() -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _billboard_quad()
	mm.instance_count = host.bodies.size()
	_halos = MultiMeshInstance3D.new()
	_halos.multimesh = mm
	var m := ShaderMaterial.new()
	m.shader = HaloShader
	_halos.material_override = m
	_halos.extra_cull_margin = 16384.0
	_halos.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	viewport.add_child(_halos)


func _build_stars() -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _billboard_quad()
	mm.instance_count = NEAR_STARS
	var rng := RandomNumberGenerator.new()
	rng.seed = 0x5017A2          # OURS: a fixed seed, so every visit is the same sky
	for i in range(NEAR_STARS):
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		var p := d * rng.randf_range(6000.0, 30000.0)
		mm.set_instance_transform(i, Transform3D(Basis(), p))
		var t := rng.randf()
		var b := pow(rng.randf(), 3.0) * 1.3 + 0.15
		var size: float = 1.0 + floorf(pow(rng.randf(), 4.0) * 2.5)
		_star_temp.append(t)
		_star_bright.append(b)
		mm.set_instance_custom_data(i, Color(0, 0, 0, size + rng.randf() * 0.98))
	_stars = MultiMeshInstance3D.new()
	_stars.multimesh = mm
	_colour_stars()
	var m := ShaderMaterial.new()
	m.shader = StarShader
	_stars.material_override = m
	_stars.extra_cull_margin = 16384.0
	_stars.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	viewport.add_child(_stars)


# A near star's colour by the sky look. "cool": mostly cool white #DCE6FF,
# about one in five warm white #FFE9C8, a few orange #FFB070; "nebula": the
# first sky's red -> white -> blue ramp.
static func star_colour(t: float, cool: bool) -> Color:
	if cool:
		if t < 0.04:
			return Color("FFB070")
		if t < 0.24:
			return Color("FFE9C8")
		return Color("DCE6FF")
	return Color(1.0, 0.75, 0.55).lerp(Color(1, 0.97, 0.93), smoothstep(0.0, 0.5, t)) \
		.lerp(Color(0.7, 0.82, 1.0), smoothstep(0.55, 1.0, t))


func _colour_stars() -> void:
	if _stars == null:
		return
	var mm := _stars.multimesh
	var cool: bool = look["sky"] == "cool"
	for i in range(mini(mm.instance_count, _star_temp.size())):
		var c := star_colour(_star_temp[i], cool)
		var b := _star_bright[i]
		var a := mm.get_instance_custom_data(i).a
		mm.set_instance_custom_data(i, Color(c.r * b, c.g * b, c.b * b, a))


# The lens flare: drawn in 2D over the 3D scene (still under the bar), on the
# line from the sun through the screen centre; a soft starburst on the sun
# and a few tinted ghosts. Sizes follow the window height, so the flare is the
# same shape at every resolution; it fades as the sun nears the edge and goes
# out when a planet eclipses it.
const GHOSTS := [
	[0.35, 0.05, Color(1.0, 0.6, 0.3, 0.10)], [0.62, 0.025, Color(0.5, 0.8, 1.0, 0.10)],
	[0.9, 0.09, Color(0.6, 1.0, 0.7, 0.05)], [1.25, 0.035, Color(1.0, 0.5, 0.9, 0.08)],
	[1.6, 0.14, Color(0.4, 0.6, 1.0, 0.05)], [2.0, 0.06, Color(1.0, 0.8, 0.4, 0.07)],
]


func _build_flare() -> void:
	var gt := GradientTexture2D.new()
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	gt.width = 128
	gt.height = 128
	var gr := Gradient.new()
	gr.set_color(0, Color(1, 1, 1, 1))
	gr.set_color(1, Color(1, 1, 1, 0))
	gr.add_point(0.35, Color(1, 1, 1, 0.35))
	gt.gradient = gr
	_flare_tex = gt
	_flare = Control.new()
	_flare.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flare.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var cm := CanvasItemMaterial.new()
	cm.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	_flare.material = cm
	_flare.draw.connect(_draw_flare)
	add_child(_flare)


func _draw_flare() -> void:
	if flare_vis <= 0.001 or _flare_tex == null:
		return
	var vs := _flare.size
	var h := vs.y
	var c := vs * 0.5
	var s := sun_screen
	var v := flare_vis
	# The starburst: two long thin streaks and a soft bloom.
	_flare.draw_texture_rect(_flare_tex, Rect2(s - Vector2(h * 0.9, h * 0.012), Vector2(h * 1.8, h * 0.024)),
		false, Color(1.0, 0.75, 0.45, 0.22 * v))
	_flare.draw_texture_rect(_flare_tex, Rect2(s - Vector2(h * 0.006, h * 0.35), Vector2(h * 0.012, h * 0.7)),
		false, Color(1.0, 0.8, 0.5, 0.12 * v))
	_flare.draw_texture_rect(_flare_tex, Rect2(s - Vector2(h, h) * 0.22, Vector2(h, h) * 0.44),
		false, Color(1.0, 0.6, 0.3, 0.12 * v))
	for gh in GHOSTS:
		var p: Vector2 = s + (c - s) * float(gh[0])
		var r: float = float(gh[1]) * h
		var col: Color = gh[2]
		_flare.draw_texture_rect(_flare_tex, Rect2(p - Vector2(r, r), Vector2(r, r) * 2.0),
			false, Color(col.r, col.g, col.b, col.a * v))


func _update_flare(sun_p: Vector3) -> void:
	flare_vis = 0.0
	if _flare == null:
		return
	if not camera.is_position_behind(sun_p):
		var sp := camera.unproject_position(sun_p)
		var vsz := Vector2(viewport.size)
		var scale_v := _flare.size / vsz if vsz.x > 0 else Vector2.ONE
		sun_screen = sp * scale_v
		var m := minf(minf(sp.x, vsz.x - sp.x), minf(sp.y, vsz.y - sp.y)) / maxf(vsz.y, 1.0)
		flare_vis = clampf((m + 0.05) / 0.2, 0.0, 1.0)
		# Eclipsed: any planet whose sphere the eye->sun segment passes through.
		var eye := camera.global_position
		var dir := (sun_p - eye)
		var len := dir.length()
		dir /= maxf(len, 0.001)
		for i in _planets:
			var mi: MeshInstance3D = _planets[i]
			var r := mi.scale.x
			var tt := (mi.position - eye).dot(dir)
			if tt > 0.0 and tt < len:
				var d := (eye + dir * tt).distance_to(mi.position)
				flare_vis *= clampf((d - r * 0.7) / (r * 0.6), 0.0, 1.0)
	_flare.queue_redraw()


# --- the frame ------------------------------------------------------------

func _read_look() -> bool:
	if host == null or not (host.get("asc_look") is Callable):
		return false
	var c: Callable = host.asc_look
	if not c.is_valid():
		return false
	var d = c.call()
	if not (d is Dictionary):
		return false
	var changed := false
	for k in look:
		if (d as Dictionary).has(k) and String(d[k]) != String(look[k]):
			look[k] = String(d[k])
			changed = true
	return changed


# Push the current look into every material (a look flip mid-screen).
func _apply_look() -> void:
	for i in _planets:
		var mi: MeshInstance3D = _planets[i]
		_apply_level(mi.material_override, int(host.bodies[i]["level"]))
	var fiery := 1.0 if look["sun"] == "fiery" else 0.0
	if _sun_node != null:
		(_sun_node.material_override as ShaderMaterial).set_shader_parameter("fiery", fiery)
	if _corona != null:
		(_corona.material_override as ShaderMaterial).set_shader_parameter("fiery", fiery)
	var cool := 1.0 if look["sky"] == "cool" else 0.0
	if _sky_mat != null:
		_sky_mat.set_shader_parameter("cool", cool)
	_colour_stars()
	applied = {"fiery": fiery, "cool": cool,
		"map_albedo": 1.0 if look["planets"] == "map" else 0.0}


func step(dt: float) -> void:
	if host == null or not host.have_data() or camera == null:
		return
	if _read_look() or not _look_applied:
		_apply_look()
		_look_applied = true
	_time += dt
	var eye: Vector3 = g(host.cam["pos"])
	var at: Vector3 = g(host.look["pos"])
	if _orbit_period < 0.0:
		_orbit_period = 0.0
		var ua := LaunchArgs.user_args()
		var oi := ua.find("--solar-orbit")
		if oi >= 0:
			_orbit_period = 10.0
			if oi + 1 < ua.size() and not ua[oi + 1].begins_with("--"):
				var parts := ua[oi + 1].split(",")
				if parts[0].is_valid_float():
					_orbit_period = maxf(1.0, float(parts[0]))
				if parts.size() > 1 and parts[1].is_valid_float():
					_orbit_elev = deg_to_rad(float(parts[1]))
				if parts.size() > 2 and parts[2].is_valid_float():
					_orbit_scale = float(parts[2])
	if _orbit_period > 0.0:
		# Harness only (`--solar-orbit [seconds[,elev_deg[,dist_scale]]]`, for showcase videos): the
		# eye circles the sun once per period at the screen's own distance
		# and height, looking at the sun. Not reachable in play.
		var sc: Vector3 = g(host.bodies[host.sun]["pos"])
		if _orbit_r <= 0.0:
			var rel := eye - sc
			_orbit_a0 = atan2(rel.z, rel.x)
			var dist := rel.length() * _orbit_scale
			if _orbit_elev >= 0.0:
				_orbit_r = maxf(dist * cos(_orbit_elev), 1.0)
				_orbit_h = dist * sin(_orbit_elev)
			else:
				_orbit_r = maxf(Vector2(rel.x, rel.z).length() * _orbit_scale, 1.0)
				_orbit_h = rel.y * _orbit_scale
		var ang := _orbit_a0 + TAU * _time / _orbit_period
		eye = sc + Vector3(cos(ang) * _orbit_r, _orbit_h, sin(ang) * _orbit_r)
		at = sc
	if _tour_total < 0.0:
		_tour_total = 0.0
		var ua := LaunchArgs.user_args()
		var ti := ua.find("--solar-tour")
		if ti >= 0:
			_tour_total = 20.0
			if ti + 1 < ua.size() and ua[ti + 1].is_valid_float():
				_tour_total = maxf(4.0, float(ua[ti + 1]))
			_tour_start_rel = eye - g(host.bodies[host.sun]["pos"])
	if _tour_total > 0.0:
		var pose := _tour_pose(_time)
		eye = pose[0]
		at = pose[1]
	if eye.distance_to(at) > 0.001:
		var up := Vector3.UP
		if absf((at - eye).normalized().dot(up)) > 0.999:
			up = Vector3(0, 0, -1)
		camera.look_at_from_position(eye, at, up)
	var vh := maxf(1.0, viewport.size.y)
	_sky_mat.set_shader_parameter("px_angle", deg_to_rad(camera.fov) / vh)
	var sun_p: Vector3 = g(host.bodies[host.sun]["pos"])
	var to_sun := sun_p - camera.global_position
	if to_sun.length() > 0.001:
		_sky_mat.set_shader_parameter("sun_dir", to_sun.normalized())
	for i in range(host.bodies.size()):
		var b: Dictionary = host.bodies[i]
		var p: Vector3 = g(b["pos"])
		if i == host.sun:
			_sun_node.position = p
			if _corona != null:
				_corona.position = p
			continue
		var mi: MeshInstance3D = _planets[i]
		mi.position = p
		var m: ShaderMaterial = mi.material_override
		m.set_shader_parameter("sun_pos", sun_p)
		m.set_shader_parameter("spin", float(i) * 1.3 + _time * 0.12)
	_update_flare(sun_p)
	var pulse := 0.5 + 0.5 * sin(_time * 2.4)
	var mm := _halos.multimesh
	halo_sel.resize(host.bodies.size())
	ring_head.resize(_ring_nodes.size())
	for i in range(host.bodies.size()):
		var b: Dictionary = host.bodies[i]
		var r := float(b["radius"])
		var p: Vector3 = g(b["pos"])
		var xf := Transform3D(Basis().scaled(Vector3(r, r, r)), p)
		if i == host.sun:
			xf = Transform3D(Basis().scaled(Vector3.ZERO), p)     # the corona does the sun
		mm.set_instance_transform(i, xf)
		var a: Color = Color(0.5, 0.7, 1.0)
		if i != host.sun:
			a = level_data(int(b["level"]), bool(host.uw))["atmo_map" if look["planets"] == "map" else "atmo"]
		a.a = 1.0 if i == host.sel else 0.0
		halo_sel[i] = a.a
		mm.set_instance_custom_data(i, a)
	var hm: ShaderMaterial = _halos.material_override
	hm.set_shader_parameter("sun_pos", sun_p)
	hm.set_shader_parameter("pulse", pulse)
	for k in range(_ring_nodes.size()):
		var rg: Dictionary = host.rings[k]
		var node: MeshInstance3D = _ring_nodes[k]
		node.position = g(host.bodies[int(rg["parent"])]["pos"])
		var st := int(rg["state"])
		var m: ShaderMaterial = node.material_override
		var cool: bool = look["sky"] == "cool"
		var rc: Color = (RING_COLOUR_COOL if cool else RING_COLOUR)[st]
		if ring_colour.size() != _ring_nodes.size():
			ring_colour.resize(_ring_nodes.size())
		ring_colour[k] = rc
		m.set_shader_parameter("colour", rc)
		m.set_shader_parameter("core", (RING_CORE_COOL if cool else RING_CORE)[st])
		m.set_shader_parameter("glow", (RING_GLOW_COOL if cool else RING_GLOW)[st])
		var head := -1.0
		# The comet follows the SELECTED world on any ring; the ring's colour
		# keeps the decoded state (2 = the ring of the next level to play).
		if host.sel != host.sun and int(host.bodies[host.sel].get("ring", -1)) == k:
			var sb: Dictionary = host.bodies[host.sel]
			head = fposmod(float(sb["angle"]), 360.0) / 360.0
			m.set_shader_parameter("trail_dir", 1.0 if float(sb["velocity"]) >= 0.0 else -1.0)
		m.set_shader_parameter("head", head)
		ring_head[k] = head
		m.set_shader_parameter("trail", 0.8 if head >= 0.0 else 0.0)
