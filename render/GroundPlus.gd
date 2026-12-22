extends RefCounted
#
# THE GROUND, SECOND PASS: script side (OURS, Ascension; docs/ascension/README.md
# "Ground v2", docs/ascension/research_ground.md shortlist 1-4). Six look keys,
# each compiled into the terrain shader under its own define
# (render/ground_plus.gdshaderinc) and compiled OUT when off:
#
#   ground_macro     off | on               slow lush / dry patches
#   ground_edges     off | on               crisp, ragged grass edges
#   cloud_shadows    off | on               drifting cloud shadows
#   ground_contact   off | on               aprons and shade under buildings,
#                                           trees and stones (GroundContact.gd)
#   ground_shade     engine | haze | ascension   the models' horizon haze on
#                                           the ground, or their whole light
#   ground_material  original | detail      material detail layers up close
#
# Main calls `apply` at the end of _apply_ground_look (after every terrain
# material build and every look change) and `pump` once a frame; nothing else
# in Main knows about any of this. Flat world and the bigf0 ground only: on the
# legacy sphere or the ramp fallback the mask is 0 and nothing compiles.
#
# NO PER-FRAME WORK: `pump` returns at once unless the contact field is on and
# CONTACT_EVERY game turns have passed, and then only compares four counters
# unless the set of buildings / trees / stones changed.

const GroundContactScript = preload("res://render/GroundContact.gd")
const AscShadeScript = preload("res://render/AscShade.gd")

const ART_DIR := "res://ascension/ground/"

# key -> [bit, value that turns it on, its define]. ground_shade has a second
# on-value, "haze" (SHADE_HAZE): the same define with the relight and the sky
# cast at zero, so only the horizon haze acts.
const KEYS := {
	"ground_macro": [1, "on", "TERRAIN_GP_MACRO"],
	"ground_edges": [2, "on", "TERRAIN_GP_EDGES"],
	"cloud_shadows": [4, "on", "TERRAIN_GP_CLOUD"],
	"ground_contact": [8, "on", "TERRAIN_CONTACT"],
	"ground_shade": [16, "ascension", "TERRAIN_GROUND_LIGHT"],
	"ground_material": [32, "detail", "TERRAIN_GROUND_DETAIL"],
}
const SHADE_HAZE := "haze"
# The relight's uniforms: [gp_light_flat, gp_light_k, gp_light_cast].
const SHADE_FULL := [1.0, 120.0, 0.6]
const SHADE_HAZE_ONLY := [0.0, 0.0, 0.0]
const UMBRELLA := "TERRAIN_GROUND_PLUS"
const BIT_CONTACT := 8
const BIT_LIGHT := 16
const BIT_DETAIL := 32

# The detail layers, in Texture2DArray order.
const LAYERS := ["grass", "soil", "sand", "snow"]
const LAYER_GRASS := 0
const LAYER_SOIL := 1
const LAYER_SAND := 2
const LAYER_SNOW := 3

const CONTACT_EVERY := 8        # game turns between looks at the set
const CONTACT_FULL_EVERY := 64  # ...and between full diffs when counts agree

static var contact = null       # GroundContact, made the first time the key is on
static var _noise: ImageTexture = null
static var _detail: Texture2DArray = null
static var _tones := {}         # bigf0 path -> tones Dictionary
static var _sig: Array = [-1, -1, -1, -1]
static var _turn_seen := -1000
static var _full_seen := -1000
static var _on := false         # the contact key, as last applied


# The bit mask for the six keys as `settings` holds them. 0 unless `usable`
# (flat world, bigf0 ground).
static func mask_for(settings, usable: bool) -> int:
	if not usable:
		return 0
	var m := 0
	for k in KEYS:
		var v := str(settings.get(k))
		if v == str(KEYS[k][1]) or (k == "ground_shade" and v == SHADE_HAZE):
			m |= int(KEYS[k][0])
	return m


# The defines a mask compiles: the umbrella and one per bit.
static func defines_of(mask: int) -> PackedStringArray:
	var d := PackedStringArray()
	if mask == 0:
		return d
	d.append(UMBRELLA)
	for k in KEYS:
		if mask & int(KEYS[k][0]):
			d.append(String(KEYS[k][2]))
	return d


# --- the theme's own tones ----------------------------------------------------

# Read off the level's bigf0 ramp (256 x 1152: light across, altitude down;
# land rows 150..1022), LINEAR:
#   soil   the mean of the least-green eighth of the land rows
#   grass  the mean of the most-green eighth
#   qs, qg their greenness (g - r) / (r + g + b)
#   grass_k 1 when the theme has grass (its greenest rows are green, green over
#          blue, and clearly greener than its soil), 0 on sand, ash, rock and
#          snow themes
#   bare   LAYER_SAND when the soil is pale (a sand theme), else LAYER_SOIL
static func theme_tones(path: String) -> Dictionary:
	if _tones.has(path):
		return _tones[path]
	var out := {"soil": Color(0.42, 0.30, 0.18), "grass": Color(0.20, 0.28, 0.08),
		"qs": -0.13, "qg": 0.14, "grass_k": 1.0, "bare": LAYER_SOIL}
	var img: Image = Image.load_from_file(path) \
		if FileAccess.file_exists(path) else null
	if img != null and not img.is_empty():
		out = tones_of(img)
	_tones[path] = out
	return out


static func tones_of(img: Image) -> Dictionary:
	var rows: Array = []
	var y1 := mini(1022, img.get_height() - 1)
	for y in range(150, y1 + 1, 4):
		var acc := Color(0, 0, 0)
		var n := 0
		for x in range(img.get_width() / 4, img.get_width() * 5 / 8, 8):
			acc += img.get_pixel(x, y).srgb_to_linear()
			n += 1
		acc /= float(maxi(n, 1))
		var sum := acc.r + acc.g + acc.b
		if sum > 1e-4:
			rows.append([(acc.g - acc.r) / sum, acc])
	if rows.is_empty():
		return {"soil": Color(0.42, 0.30, 0.18), "grass": Color(0.20, 0.28, 0.08),
			"qs": -0.13, "qg": 0.14, "grass_k": 1.0, "bare": LAYER_SOIL}
	rows.sort_custom(func(a, b): return a[0] < b[0])
	var k := maxi(1, rows.size() / 8)
	var soil := Color(0, 0, 0)
	var grass := Color(0, 0, 0)
	for i in range(k):
		soil += rows[i][1]
		grass += rows[rows.size() - 1 - i][1]
	soil /= float(k)
	grass /= float(k)
	soil.a = 1.0
	grass.a = 1.0
	var qs := (soil.g - soil.r) / maxf(soil.r + soil.g + soil.b, 1e-4)
	var qg := (grass.g - grass.r) / maxf(grass.r + grass.g + grass.b, 1e-4)
	# Grass: greener than the soil, green in absolute terms, and green over BLUE
	# too (the grey and blue-grey stone of the rock and snow themes has g > r).
	var gb := (grass.g - grass.b) / maxf(grass.r + grass.g + grass.b, 1e-4)
	var gk := clampf((qg - qs - 0.05) / 0.08, 0.0, 1.0) * clampf((qg - 0.01) / 0.03, 0.0, 1.0) \
		* clampf((gb - 0.06) / 0.08, 0.0, 1.0)
	var soil_s := soil.linear_to_srgb()
	var luma := 0.299 * soil_s.r + 0.587 * soil_s.g + 0.114 * soil_s.b
	return {"soil": soil, "grass": grass, "qs": qs, "qg": qg, "grass_k": gk,
		"bare": LAYER_SAND if luma > 0.52 else LAYER_SOIL}


# --- textures -------------------------------------------------------------------

static func _load(name: String) -> Image:
	var p := ART_DIR + name
	if not FileAccess.file_exists(p):
		return null
	var img := Image.load_from_file(p)
	return img if img != null and not img.is_empty() else null


# The shared periodic noise sheet (tools/make_ground_art.py), with mipmaps.
static func noise_tex() -> ImageTexture:
	if _noise == null:
		var img := _load("noise.png")
		if img == null:
			img = Image.create(4, 4, false, Image.FORMAT_RGBA8)
			img.fill(Color(0.5, 0.5, 0.5, 0.5))
		img.convert(Image.FORMAT_RGBA8)
		img.generate_mipmaps()
		_noise = ImageTexture.create_from_image(img)
	return _noise


# The four detail layers as one array texture (256x256 RGBA8 + mips: ~1.4 MB).
static func detail_tex() -> Texture2DArray:
	if _detail == null:
		var imgs: Array[Image] = []
		for m in LAYERS:
			var img := _load("detail_%s.png" % m)
			if img == null:
				img = Image.create(4, 4, false, Image.FORMAT_RGBA8)
				img.fill(Color(0.5, 0.5, 0.5, 0.5))
			img.convert(Image.FORMAT_RGBA8)
			if not imgs.is_empty() and img.get_size() != imgs[0].get_size():
				img.resize(imgs[0].get_width(), imgs[0].get_height())
			img.generate_mipmaps()
			imgs.append(img)
		_detail = Texture2DArray.new()
		_detail.create_from_images(imgs)
	return _detail


# --- Main's two hooks -----------------------------------------------------------

# Record the keys on terrain material `sm` and push their uniforms. Returns true
# when the mask changed, i.e. the caller must re-specialise the shader
# (TerrainMaterial.specialised(TerrainMaterial.defines_for(sm))).
static func apply(main, sm: ShaderMaterial) -> bool:
	if sm == null:
		return false
	var settings = main.settings
	var usable: bool = bool(main.flat_world) and sm.get_shader_parameter("use_bigfade") == true
	var mask := mask_for(settings, usable)
	var had = sm.get_shader_parameter("ground_plus")
	var changed := (int(had) if had != null else 0) != mask
	sm.set_shader_parameter("ground_plus", mask)
	_on = (mask & BIT_CONTACT) != 0
	if mask == 0:
		return changed
	sm.set_shader_parameter("gp_sun", AscShadeScript.sun_for(str(settings.one_sun)))
	if mask & BIT_LIGHT:
		# The sky globals the haze and the shade's cast read (the model shade
		# pushes the same values; this covers model_shade != ascension).
		AscShadeScript.push_sky(str(settings.sky_theme), float(settings.sky_brightness))
		var lv: Array = SHADE_HAZE_ONLY if str(settings.ground_shade) == SHADE_HAZE else SHADE_FULL
		sm.set_shader_parameter("gp_light_flat", float(lv[0]))
		sm.set_shader_parameter("gp_light_k", float(lv[1]))
		sm.set_shader_parameter("gp_light_cast", float(lv[2]))
	var t := theme_tones("res://gamedata/landscape/bigfade_%s.png" % str(settings.terrain_theme))
	var soil: Color = t["soil"]
	var grass: Color = t["grass"]
	sm.set_shader_parameter("gp_noise", noise_tex())
	sm.set_shader_parameter("gp_soil", Vector3(soil.r, soil.g, soil.b))
	sm.set_shader_parameter("gp_grass", Vector3(grass.r, grass.g, grass.b))
	sm.set_shader_parameter("gp_qs", float(t["qs"]))
	sm.set_shader_parameter("gp_qg", float(t["qg"]))
	sm.set_shader_parameter("gp_grass_k", float(t["grass_k"]))
	# Cloud shadows drift with the sky's own wind: off (an A/B render), still.
	sm.set_shader_parameter("gp_cloud_speed", 0.35 if bool(settings.sky_wind) else 0.0)
	if mask & BIT_CONTACT:
		if contact == null:
			contact = GroundContactScript.new()
		contact.set_sun_gy(0.7071 if str(settings.one_sun) == "on" else -0.7071)
		sm.set_shader_parameter("contact_tex", contact.tex)
		_turn_seen = -1000      # look at the set on the next pump
	if mask & BIT_DETAIL:
		sm.set_shader_parameter("gp_detail", detail_tex())
		var grassy: bool = float(t["grass_k"]) > 0.5
		sm.set_shader_parameter("gp_layer_a", float(LAYER_GRASS if grassy else LAYER_SNOW))
		sm.set_shader_parameter("gp_layer_b", float(int(t["bare"])))
	return changed


# Once a frame from Main: keep the contact field on the set of things standing.
static func pump(main) -> void:
	if not _on or contact == null:
		return
	var turn: int = int(main.sim_ticks)
	if turn - _turn_seen < CONTACT_EVERY and turn >= _turn_seen:
		return
	_turn_seen = turn
	var b = main.buildings
	var items: Dictionary = b.items if b != null else {}
	var trees: Dictionary = main._tree_nodes
	var blocking: Dictionary = main._blocking_scenery
	var talons: Array = main.reinc_stone_cells
	var sig := [int(b._cells_version) if b != null else 0, items.size(), trees.size(),
		blocking.size() + talons.size()]
	if sig == _sig and turn - _full_seen < CONTACT_FULL_EVERY and turn >= _full_seen:
		return
	_sig = sig
	_full_seen = turn
	# Standing stones: the scenery that blocks a building site (heads, pillars)
	# and the talons raised round a reincarnation site.
	var stones := {}
	for c in blocking:
		stones[c] = true
	for c in talons:
		stones[c] = true
	contact.sync(items, trees, stones)
