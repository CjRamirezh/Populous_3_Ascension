extends RefCounted
# The Ascension cloud styles (Settings.cloud_style; render/sky_backdrop.gdshader
# "ASCENSION CLOUDS"): the style -> shader mode table, and the THEME'S OWN
# cloud colours, read off the level's cloud art so a procedural cloud keeps the
# mood the original painted (grey storm, pink dusk, red Inferno).
#
# Ours, not decoded. "original" (mode 0) is the engine's sheets and the
# Faithful value.

const MODES := {"original": 0, "soft": 1, "lit": 2, "painterly": 3, "cirrus": 4}

const DIR := "res://gamedata/backgrounds/"
const DEFAULT := {"lit": Color(0.95, 0.96, 0.98), "dark": Color(0.52, 0.56, 0.66), "cover": 0.25}

static var _cache := {}


static func mode_of(style: String) -> int:
	return int(MODES.get(style, 0))


# {lit, dark, cover} for a theme letter. `d3d` picks the Direct3D alpha sheets
# (dsky_<t>_1/2); otherwise the software sheet (sky_<t>), which is opaque.
static func palette_for(theme: String, d3d: bool) -> Dictionary:
	var key := "%s/%s" % [theme, d3d]
	if _cache.has(key):
		return _cache[key]
	var imgs: Array = []
	var names: Array = ["dsky_%s_1" % theme, "dsky_%s_2" % theme] if d3d else ["sky_%s" % theme]
	for n in names:
		var path: String = DIR + n + ".png"
		if FileAccess.file_exists(path):
			var img := Image.load_from_file(path)
			if img != null:
				imgs.append(img)
	var out: Dictionary = palette_of(imgs)
	_cache[key] = out
	return out


# The colours of a set of STRAIGHT-alpha cloud images:
#   lit   - mean of the brightest fifth of the cloud (alpha-weighted)
#   dark  - mean of the darkest third
#   cover - mean alpha (how much sky the theme's clouds cover)
# An opaque sheet is all "cloud", so its cover is fixed at the default.
static func palette_of(imgs: Array) -> Dictionary:
	var samples: Array = []          # [luma, weight, r, g, b]
	var a_sum := 0.0
	var n := 0
	var opaque := true
	for img in imgs:
		var has_a: bool = img.detect_alpha() != Image.ALPHA_NONE
		opaque = opaque and not has_a
		for y in range(0, img.get_height(), 4):
			for x in range(0, img.get_width(), 4):
				var c: Color = img.get_pixel(x, y)
				var w: float = c.a if has_a else 1.0
				a_sum += w
				n += 1
				if w > 0.2:
					samples.append([0.299 * c.r + 0.587 * c.g + 0.114 * c.b, w, c.r, c.g, c.b])
	if samples.size() < 16:
		return DEFAULT.duplicate()
	samples.sort_custom(func(p, q): return p[0] < q[0])
	var total := 0.0
	for s in samples:
		total += s[1]
	var dark := _band(samples, 0.0, total / 3.0)
	var lit := _band(samples, total * 0.8, total)
	return {"lit": lit, "dark": dark,
		"cover": DEFAULT["cover"] if opaque else a_sum / float(maxi(n, 1))}


# Weighted mean colour of the samples whose cumulative weight lies in [lo, hi).
static func _band(samples: Array, lo: float, hi: float) -> Color:
	var acc := Vector3.ZERO
	var wsum := 0.0
	var run := 0.0
	for s in samples:
		var w: float = s[1]
		if run + w > lo and run < hi:
			acc += Vector3(s[2], s[3], s[4]) * w
			wsum += w
		run += w
	if wsum <= 0.0:
		return Color(0.9, 0.9, 0.9)
	acc /= wsum
	return Color(acc.x, acc.y, acc.z)
