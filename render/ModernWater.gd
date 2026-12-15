extends MeshInstance3D
# OURS (Ascension, Settings.water_style = "modern"). Not a decode: a water
# surface in the style of a contemporary Godot 4 game, built to be compared
# side by side with the original's sea (the terrain mesh at altitude 0, coloured
# from bigf0's water band and moved by the decoded watdisp wave — that is
# "original", and the faithful preset keeps it).
#
# DESIGN
#  * One plane, not a chunk ring. The whole sea is at altitude 0, so the surface
#    is the same everywhere; a single 128x128-cell plane (one torus period)
#    recentred on the camera focus each frame covers everything the rebased
#    ring can show within the drawn region. Vertices every half cell, on whole-
#    cell centres, so they coincide with the terrain's own vertex lattice
#    (GlobeMesh.SUBDIV = 2) — both surfaces then take the curvature drop at the
#    same points and interpolate it the same way, and the coast cannot open up.
#    One draw call. Displaced in the vertex shader, so the mesh carries a
#    custom_aabb covering the drop (CLAUDE.md: vertex displacement breaks
#    frustum culling).
#  * The drop and the drawn region are the terrain's: copy_frame() copies the
#    very uniform values Main pushes to the terrain material, and the shader uses
#    model.gdshader's curve_drop formula verbatim.
#  * DEPTH from geometry, not a guess. In this look the terrain's sea-level
#    vertices are sunk under the surface (terrain.gdshader `sea_sink`), deeper
#    with distance from land. Render-side only: the sim, the `alt > 0` land test
#    and picking never see it, and every other look leaves the terrain alone.
#    The alternative — fake depth from a distance field in the water shader
#    alone — would leave the terrain's sea coplanar with the water (z-fighting)
#    and give foam that ignores the real shore slope; with the floor sunk, the
#    depth texture measures the actual water thickness in front of every pixel,
#    so shallows, refraction and foam follow any edit to the coastline for free.
#    The distance field (sea_dist_tex, Euclidean-ish chamfer, cells) is still
#    needed for the sink profile and to calm the waves at the coast.
#  * Colour keeps each level's character: deep and shallow tints are averaged
#    out of the level's own bigf0 water band, so Inferno's sea stays orange. The
#    sky reflection is the level's sky sheet mean (Main._sky_mean).
#  * Unshaded with its own small lighting model (fresnel sky reflection + one
#    sun glint), because the rest of the scene is unlit; Godot's lights on this
#    one surface would make it the only lit thing on screen.
#  * Transparent pass FIRST (render_priority min): unit sprites are blended and
#    write no depth, so a water plane sorted after them would paint over a brave
#    standing against the sea.

const SHADER := preload("res://render/water_modern.gdshader")
const SIZE := 128
const CAP := 15.0              # distance field cap, cells
const DIST_SCALE := 16.0       # byte = cells * 16 (shaders divide it back out)
const SINK := 0.45             # wu of sink at full distance (terrain sea_sink)
const SINK_MIN := 0.02         # every sea-level vertex sinks at least this

# The terrain uniforms that position the drop and the region.
const FRAME_KEYS := ["curve_k", "curve_focus", "curve_right_w", "curve_fwd_w",
	"curve_sinp", "curve_cosp", "region_on", "region_t", "region_a_quad",
	"region_a_p", "region_b_quad", "region_b_p"]

var mat: ShaderMaterial
var dist_img: Image
var dist_tex: ImageTexture
var water_time := 0.0


func _init() -> void:
	name = "ModernWater"
	var pm := PlaneMesh.new()
	pm.size = Vector2(SIZE, SIZE)
	pm.subdivide_width = SIZE * 2 - 1      # 2*SIZE quads: half-cell spacing
	pm.subdivide_depth = SIZE * 2 - 1
	# Below: the drop (tens of wu at the horizon). Above: the waves.
	pm.custom_aabb = AABB(Vector3(-SIZE * 0.5, -120.0, -SIZE * 0.5),
		Vector3(SIZE, 121.0, SIZE))
	mesh = pm
	extra_cull_margin = 80.0
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mat = ShaderMaterial.new()
	mat.shader = SHADER
	mat.render_priority = Material.RENDER_PRIORITY_MIN
	mat.set_shader_parameter("normal_tex", _normal_texture())
	mat.set_shader_parameter("foam_tex", _foam_texture())
	material_override = mat
	dist_img = Image.create(SIZE, SIZE, false, Image.FORMAT_R8)
	dist_tex = ImageTexture.create_from_image(dist_img)
	mat.set_shader_parameter("sea_dist_tex", dist_tex)
	visible = false


func _process(delta: float) -> void:
	if visible:
		water_time += delta
		mat.set_shader_parameter("water_time", water_time)


# Per level: the theme's sea colours, the sky colour, and the distance field.
func setup(alt: PackedInt32Array, theme: String, sky: Color) -> void:
	var cols := sea_colours(theme)
	mat.set_shader_parameter("deep_col", cols[0])
	mat.set_shader_parameter("shallow_col", cols[1])
	mat.set_shader_parameter("sky_col", sky)
	# The glint takes the sky's hue too: a white sun over Inferno's orange sea
	# reads pink.
	mat.set_shader_parameter("sun_col", Color(1, 1, 1).lerp(sky, 0.5).lightened(0.3))
	rebuild_dist(alt)


# Deep and shallow tints out of bigf0's open-sea band (rows 1..139 of the
# texture, row base 75 — GlobeMesh.OPEN_SEA_ROW), over the lit middle columns.
static func sea_colours(theme: String) -> Array:
	var img := Image.load_from_file(
		"res://gamedata/landscape/bigfade_%s.png" % theme)
	if img == null or img.is_empty():
		return [Color(0.10, 0.23, 0.29), Color(0.15, 0.33, 0.40)]
	return [_mean(img, 40, 110), _mean(img, 120, 139)]


static func _mean(img: Image, r0: int, r1: int) -> Color:
	var acc := Vector3.ZERO
	var n := 0
	for r in range(r0, r1 + 1):
		for c in range(48, 81, 4):
			var p := img.get_pixel(c, r)
			acc += Vector3(p.r, p.g, p.b)
			n += 1
	acc /= float(n)
	return Color(acc.x, acc.y, acc.z)


# Distance (cells) from each grid point to the nearest point with alt > 0,
# capped at CAP. 3-4 chamfer over a window that wraps; the whole world is the
# same routine with a window one torus period plus margins wide.
func rebuild_dist(alt: PackedInt32Array) -> void:
	_chamfer(alt, -int(2 * CAP), -int(2 * CAP), SIZE + int(4 * CAP),
		SIZE + int(4 * CAP), int(2 * CAP))
	dist_tex.update(dist_img)


# Terrain edit: refresh only the points within CAP of a changed cell. A window
# of the edit's bounding box plus 2*CAP holds every land point that can be the
# nearest one to them, so the result equals a full rebuild.
func mark_cells(alt: PackedInt32Array, cells: PackedInt32Array) -> void:
	if cells.is_empty():
		return
	var x0 := cells[0] % SIZE
	var y0 := cells[0] / SIZE
	var lo := Vector2i.ZERO
	var hi := Vector2i.ZERO
	for c in cells:
		var dx := posmod(c % SIZE - x0 + SIZE / 2, SIZE) - SIZE / 2
		var dy := posmod(c / SIZE - y0 + SIZE / 2, SIZE) - SIZE / 2
		lo = Vector2i(mini(lo.x, dx), mini(lo.y, dy))
		hi = Vector2i(maxi(hi.x, dx), maxi(hi.y, dy))
	var m := int(2 * CAP)
	var w := hi.x - lo.x + 1 + 2 * m
	var h := hi.y - lo.y + 1 + 2 * m
	if w >= SIZE + 2 * m or h >= SIZE + 2 * m:
		rebuild_dist(alt)
		return
	_chamfer(alt, x0 + lo.x - m, y0 + lo.y - m, w, h, int(CAP))
	dist_tex.update(dist_img)


func _chamfer(alt: PackedInt32Array, ox: int, oy: int, w: int, h: int,
		keep: int) -> void:
	var inf := 1 << 20
	var d := PackedInt32Array()
	d.resize(w * h)
	for j in range(h):
		var gy := posmod(oy + j, SIZE) * SIZE
		for i in range(w):
			d[j * w + i] = 0 if alt[gy + posmod(ox + i, SIZE)] > 0 else inf
	for j in range(h):
		for i in range(w):
			var k := j * w + i
			var v := d[k]
			if v == 0:
				continue
			if i > 0: v = mini(v, d[k - 1] + 3)
			if j > 0:
				v = mini(v, d[k - w] + 3)
				if i > 0: v = mini(v, d[k - w - 1] + 4)
				if i < w - 1: v = mini(v, d[k - w + 1] + 4)
			d[k] = v
	for j in range(h - 1, -1, -1):
		for i in range(w - 1, -1, -1):
			var k := j * w + i
			var v := d[k]
			if v == 0:
				continue
			if i < w - 1: v = mini(v, d[k + 1] + 3)
			if j < h - 1:
				v = mini(v, d[k + w] + 3)
				if i < w - 1: v = mini(v, d[k + w + 1] + 4)
				if i > 0: v = mini(v, d[k + w - 1] + 4)
			d[k] = v
	for j in range(keep, h - keep):
		for i in range(keep, w - keep):
			var cells := minf(float(d[j * w + i]) / 3.0, CAP)
			dist_img.set_pixel(posmod(ox + i, SIZE), posmod(oy + j, SIZE),
				Color(cells * DIST_SCALE / 255.0, 0.0, 0.0))


# The distance (cells) the field holds at a grid point (tests).
func dist_at(x: int, y: int) -> float:
	return dist_img.get_pixel(posmod(x, SIZE), posmod(y, SIZE)).r * 255.0 / DIST_SCALE


# Once per camera move: recentre on the focus (whole cells, so the vertex
# lattice stays on the terrain's) and take the terrain's drop frame.
func copy_frame(terrain_mat: ShaderMaterial, origin: Vector2, sun_to: Vector3) -> void:
	position = Vector3(round(origin.x), 0.0, -round(origin.y))
	for k in FRAME_KEYS:
		mat.set_shader_parameter(k, terrain_mat.get_shader_parameter(k))
	mat.set_shader_parameter("sun_dir_w", sun_to)


# Hand the terrain the "your sea is under me" signal, or take it back.
func apply_terrain(terrain_mat: ShaderMaterial, on: bool, wave: bool) -> void:
	terrain_mat.set_shader_parameter("sea_sink", SINK if on else 0.0)
	terrain_mat.set_shader_parameter("sea_sink_min", SINK_MIN)
	terrain_mat.set_shader_parameter("sink_dist_tex", dist_tex)
	# The decoded watdisp wave lifts open-sea vertices up to ~0.25 wu, which
	# would poke through this surface; this look brings its own waves.
	terrain_mat.set_shader_parameter("water_wave", wave and not on)


static func _normal_texture() -> ImageTexture:
	var n := FastNoiseLite.new()
	n.seed = 7
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = 0.035
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = 4
	var img := n.get_seamless_image(256, 256)
	img.convert(Image.FORMAT_RGBA8)
	img.bump_map_to_normal_map(6.0)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _foam_texture() -> ImageTexture:
	var n := FastNoiseLite.new()
	n.seed = 11
	n.noise_type = FastNoiseLite.TYPE_CELLULAR
	n.frequency = 0.05
	n.cellular_return_type = FastNoiseLite.RETURN_DISTANCE2_SUB
	var img := n.get_seamless_image(256, 256)
	img.convert(Image.FORMAT_L8)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)
