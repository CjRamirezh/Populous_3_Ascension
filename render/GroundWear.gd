extends RefCounted
# WORN PATHS (OURS, Ascension look key `worn_paths`). Render-only: a 128x128
# wear field fed once per game turn with the cells people ENTERED that turn
# (People.take_moved_cells, appended by the one relink every walker goes
# through, People.move_to), decaying slowly, so grass along a route people keep
# taking turns to dirt and grows back when nobody walks there. Someone standing
# still adds nothing: a crowd worshipping or waiting does not wear a disk into
# the ground, only the ways to and from it do. terrain.gdshader reads it as
# `wear_tex` (render/ground_fx.gdshaderinc, gfx_wear); the ground clutter reads
# it too and thins out along a path (render/ground_scatter.gdshader). Nothing
# in sim/ reads it; it is not saved.
# The shader picks the worn TONE by material (ground_fx.gdshaderinc
# ground_wear): grass -> the theme's own bare soil, sand -> packed sand of the
# same hue, snow -> slush, rock and burnt ground -> none. The soil is read off
# the theme's bigf0 ramp here (soil_from_bigfade). The AMOUNT ramps in softly
# (wear_lo..wear_hi), so a path darkens over many passes instead of popping.
# The field is the upload buffer itself (one byte a cell), so a turn costs one
# write per person plus the upload; only the decay pass touches every cell.

const SIZE := 128
const DECAY_EVERY := 8          # turns between decay passes
const DECAY := 0.985            # per pass, floored: ~90% gone after ~1200 turns idle

var gain := 6                   # wear per cell entered, of 255

# The shader's ramp (wear_lo, wear_hi), in field units 0..1. With Main's
# WEAR_GAIN a cell starts to show after ~5 crossings and is fully worn after
# ~70: a path appears where traffic REPEATS, not under one passer-by.
const RAMP_LO := 0.06
const RAMP_HI := 0.85
var _w := PackedByteArray()
var _img: Image
var tex: ImageTexture
var _turn := 0


func _init(g: float = 6.0) -> void:
	gain = maxi(1, roundi(g))
	_w.resize(SIZE * SIZE)
	_img = Image.create_from_data(SIZE, SIZE, false, Image.FORMAT_R8, _w)
	tex = ImageTexture.create_from_image(_img)


# One game turn: stamp every land cell somebody entered (grid indices
# y * SIZE + x, People.take_moved_cells), decay now and then, upload.
func turn(entered: PackedInt32Array, world) -> void:
	for i in entered:
		if i < 0 or i >= _w.size() or world.alt[i] <= 0:
			continue
		_w[i] = mini(_w[i] + gain, 255)
	_turn += 1
	if _turn % DECAY_EVERY == 0:
		for i in _w.size():
			if _w[i] != 0:
				_w[i] = int(_w[i] * DECAY)
	_img.set_data(SIZE, SIZE, false, Image.FORMAT_R8, _w)
	tex.update(_img)


# The ramp the shader applies (smoothstep), for tests and tools.
static func amount(w: float) -> float:
	var t := clampf((w - RAMP_LO) / (RAMP_HI - RAMP_LO), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


# THE THEME'S BARE SOIL, from its own bigf0 ramp: of the land rows (150..1022,
# render/GlobeMesh.gd LAND_ROW and the engine's row clamp), the least-green
# eighth, averaged over the middle light columns, as a LINEAR colour. On a
# grass theme that is its dirt or beach; on a sand theme it is the sand itself.
# Only its chroma reaches the shader. Cached per file.
static var _soil_cache := {}


static func soil_from_bigfade(path: String) -> Color:
	if _soil_cache.has(path):
		return _soil_cache[path]
	var soil := Color(0.42, 0.30, 0.18)
	var img := Image.load_from_file(path) \
		if FileAccess.file_exists(path) else null
	if img != null and not img.is_empty():
		var rows: Array = []
		var y1 := mini(1022, img.get_height() - 1)
		for y in range(150, y1 + 1, 4):
			var acc := Color(0, 0, 0)
			var n := 0
			for x in range(img.get_width() / 4, img.get_width() * 5 / 8, 8):
				var c := img.get_pixel(x, y).srgb_to_linear()
				acc += c
				n += 1
			acc /= float(n)
			var sum := acc.r + acc.g + acc.b
			if sum > 1e-4:
				rows.append([(acc.g - acc.r) / sum, acc])
		if not rows.is_empty():
			rows.sort_custom(func(a, b): return a[0] < b[0])
			var k := maxi(1, rows.size() / 8)
			var acc2 := Color(0, 0, 0)
			for i in range(k):
				acc2 += rows[i][1]
			soil = acc2 / float(k)
			soil.a = 1.0
	_soil_cache[path] = soil
	return soil
