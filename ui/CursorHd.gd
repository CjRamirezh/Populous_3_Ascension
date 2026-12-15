extends RefCounted
#
# THE 4x CURSOR ART (OURS, the `cursor_art` look key, Ascension "upscaled").
# tools/convert_cursors_hd.py writes gamedata/cursors_hd/point0_NNN.png — every
# POINT0-0 sprite, UNTRIMMED, upscaled 4x by an ESRGAN model — and the refused
# slash (hfx0-0 589). This is the one loader. Everything the cursor draws goes
# out at the SAME on-screen size and place as the original's pixels: an image
# is resized (Lanczos) to round(w * s) x round(h * s) for the scale `s` it is
# drawn at, so one source pixel stays one source pixel wide whatever the art
# resolution, and the hotspot (0, 0) and every glyph offset are unchanged.
# Loaded with Image.load_from_file (converted assets never go through load()).

const META_PATH := "res://gamedata/cursors_hd.json"
const DIR := "res://gamedata/cursors_hd/"
const REFUSED := -589               # key for the red slash (hfx0-0 589)

static var _meta := {}
static var _loaded := false
static var _src := {}               # id -> Image (4x)
static var _tex := {}               # "id@s" -> ImageTexture


static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	if not FileAccess.file_exists(META_PATH):
		return
	var d = JSON.parse_string(FileAccess.get_file_as_string(META_PATH))
	if d is Dictionary:
		_meta = d


static func scale_factor() -> int:
	_load()
	return int(_meta.get("scale", 4))


# {"file", "size": [w, h]} of the ORIGINAL (1x) frame, or {} when there is no
# HD file for it.
static func info(id: int) -> Dictionary:
	_load()
	if id == REFUSED:
		var r = _meta.get("refused")
		return r if r is Dictionary else {}
	var f = _meta.get("frames", {}).get(str(id))
	return f if f is Dictionary else {}


static func has_frame(id: int) -> bool:
	return not info(id).is_empty()


# The 4x source image, or null.
static func source(id: int) -> Image:
	if _src.has(id):
		return _src[id]
	var inf := info(id)
	var img: Image = null
	if not inf.is_empty():
		img = Image.load_from_file(DIR + String(inf["file"]))
		if img != null and img.is_empty():
			img = null
		if img != null:
			img.convert(Image.FORMAT_RGBA8)
	_src[id] = img
	return img


# The size, in screen pixels, the frame occupies at scale `s`.
static func size_at(id: int, s: float) -> Vector2i:
	var inf := info(id)
	if inf.is_empty():
		return Vector2i.ZERO
	var sz: Array = inf["size"]
	return Vector2i(maxi(1, int(round(float(sz[0]) * s))),
		maxi(1, int(round(float(sz[1]) * s))))


# The frame as an Image at its final pixel size for scale `s`.
static func image_at(id: int, s: float) -> Image:
	var src := source(id)
	if src == null:
		return null
	var out: Image = src.duplicate()
	var sz := size_at(id, s)
	if out.get_size() != sz:
		# Transparent texels carry no colour (the converter zeroes them), so a
		# resize would pull black into the edge: bleed the edge colour out first.
		out.fix_alpha_edges()
		out.resize(sz.x, sz.y, Image.INTERPOLATE_LANCZOS)
	return out


# A cached texture at the final pixel size (a texture made inside _draw and
# dropped there is freed before the renderer reads it).
static func texture_at(id: int, s: float) -> Texture2D:
	var key := "%d@%s" % [id, str(snappedf(s, 0.001))]
	if _tex.has(key):
		return _tex[key]
	var img := image_at(id, s)
	var t: Texture2D = ImageTexture.create_from_image(img) if img != null else null
	_tex[key] = t
	return t
