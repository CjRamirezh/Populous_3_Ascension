extends Control
#
# THE LOADING SCREEN — a black frame with the Bullfrog logo. D3D 0x522c00 (via
# the wrapper 0x5231c0, 18 call sites, SITES below) fills the back buffer and,
# for every non-zero byte of data\LOADLOG2.DAT's 130x161 mask, writes 0xffff
# — white — with the mask's top-left at ((W - 130) / 2, (H - 161) / 2),
# halving signed (0x522e39..0x522e5e), then presents it in both buffers.
# docs/formats/leftover-files.md. gamedata/misc/loadlog2.png is that mask as
# white on transparent. It draws whenever the display is up ([0x89c6f3],
# [0x5cdf8c]); `[0x59df40]` is only the back buffer's LOCK flag, which it
# releases first and re-takes after, so it never decides whether it paints.
#
# Where ours shows it (each by its engine site): the front end's New Game /
# Load Game / Rolling Demo (TitleScreen._choose, the level load 0x4a49a4 and
# the save load 0x427854: "Loading..."), every front-end background load
# (TitleScreen._set_background, 0x459b31: the bare logo for one frame), the
# movies (ui/IntroFmv.gd, 0x49cc9f / 0x49cf0d: one bare frame each side), and
# in Main._loading_then: the planet select opening (0x410efa) and launching
# (0x410f91), a menu save load (0x427854), leaving a level or the planet
# select for the front end (the front end's mode change, 0x50075b), the
# credits (0x4a94e7 / 0x4a955f: bare), a rolling-demo game (0x4a49a4), the
# in-game Screen Resolution change (0x5006ac then 0x50075b) and quitting
# (0x4a480f: bare). Restart Level draws none: 0x4583e0 rebuilds the level in
# place (0x42b590) and reaches the theme loader 0x429c70 only when the theme
# CHANGES (0x42b372), which a restart never does. No counterpart here: the
# tutorial (0x4b1e46) and the key-definition screen (state 11, 0x4a27d6).
# Godot only presents a frame between two calls of _process, and a build
# runs inside one, so the frame is drawn BEFORE the work and held for it.
#
# The TEXT LINE (0x522d19..0x5230a3, DECODED 2026-11-05) is drawn only for a
# non-zero byte: `[0x9733b4]` is slot 515 of the language
# string table 0x972ba8 (filled in bulk by the language loader, hence no
# store to it) — "Loading..." — in front-end font 1, feft20 (descriptor
# 0x5d5b38's bank, coloured driver 0x591698), centred: x = (W - width) / 2,
# y = logo top - h('A') + 2 - h('A') / 2 (each halving `sar` toward zero),
# drawn in palette entry 0xfe at (x, y) and then 0xff at (x + 1, y + 1);
# every palette load sets those two to (0x83, 0x83, 0x83) and white
# (0x4a2877..0x4a28ad). The 512x384 offsets (0x522dba) do not arise here.
#
# Laid out in the 640x480 design frame the front end uses and scaled to the
# window; the engine draws it 1:1 in whatever mode is current, so at a larger
# window it is the same logo, proportionally larger.

# EVERY CALL SITE of the wrapper 0x5231c0 (popcalls.py: 18 rel32 callers, no
# pointer reference), with the text byte it hands 0x522c00 (1 for any
# non-zero low byte of the argument) and the moment it marks. Held to the exe
# by the oracle `loading_sites`, which runs each site's own instructions —
# from the one that sets the argument to the call — with 0x522c00 stubbed.
# docs/formats/leftover-files.md "Where the loading screen is drawn".
const SITES := {
	0x410e7c: ["planet select opens, before its display mode", 0],
	0x410efa: ["planet select opens, before its data loads", 1],
	0x410f91: ["planet select launches a level", 1],
	0x427854: ["a saved game loads", 1],
	0x429cc7: ["the level theme loads", 1],
	0x459b31: ["the front end loads a background", 0],
	0x49cc9f: ["a movie starts", 0],
	0x49ce04: ["a movie's 640x480 mode is set", 0],
	0x49cf0d: ["a movie ends", 0],
	0x4a27d6: ["the key-definition screen opens or closes", 1],
	0x4a480f: ["the program quits", 0],
	0x4a49a4: ["a level loads", 1],
	0x4a4d2c: ["a level is left", 0],
	0x4a94e7: ["the credits open", 0],
	0x4a955f: ["the credits close", 0],
	0x4b1e46: ["the tutorial starts", 1],
	0x5006ac: ["a display mode change begins", 0],
	0x50075b: ["a display mode change succeeds", 1],
}


static func text_at(site: int) -> bool:
	return int((SITES.get(site, ["", 0]) as Array)[1]) != 0


const LOGO_PATH := "res://gamedata/misc/loadlog2.png"
const LOGO_W := 130              # 0x82
const LOGO_H := 161              # 0xa1
const W := 640
const H := 480

var smooth := true
var show_text := true            # the wrapper's byte at this site (text_at)
var _design: Control
const FE_FONT_DIR := "res://gamedata/fe_fonts"
const TEXT_FONT := 1             # feft20 (0x5d5b38 + 0x20, the descriptor's bank)
const STR_LOADING := 515         # [0x9733b4] = 0x972ba8 + 4 * 515
const TEXT_SHADE := Color8(0x83, 0x83, 0x83)   # palette entry 0xfe (0x4a289f)
const TEXT_TOP := Color8(0xff, 0xff, 0xff)     # palette entry 0xff (0x4a288e)


# The text's top-left at (W, H) for a string `tw` wide in a font whose 'A' is
# `ha` tall: x = (W - tw) / 2; y = (H - 161) / 2 - ha + 2 - ha / 2.
static func text_origin(w: int, h: int, tw: int, ha: int) -> Vector2i:
	@warning_ignore("integer_division")
	var x := (w - tw) / 2
	@warning_ignore("integer_division")
	var y := logo_origin(w, h).y - ha + 2 - ha / 2
	return Vector2i(x, y)


# The mask's top-left: signed halving of (extent - mask), i.e. toward zero for
# the positive values here — GDScript's int division does the same.
static func logo_origin(w: int, h: int) -> Vector2i:
	return Vector2i((w - LOGO_W) / 2, (h - LOGO_H) / 2)


static func have_data() -> bool:
	return FileAccess.file_exists(LOGO_PATH)


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	process_mode = Node.PROCESS_MODE_ALWAYS
	var black := ColorRect.new()
	black.color = Color.BLACK
	black.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	black.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(black)
	_design = Control.new()
	_design.size = Vector2(W, H)
	_design.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_design)
	var img := Image.load_from_file(LOGO_PATH)
	if img != null:
		var logo := TextureRect.new()
		logo.texture = ImageTexture.create_from_image(img)
		logo.stretch_mode = TextureRect.STRETCH_KEEP
		logo.mouse_filter = Control.MOUSE_FILTER_IGNORE
		logo.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR if smooth \
			else CanvasItem.TEXTURE_FILTER_NEAREST
		var o := logo_origin(W, H)
		logo.position = Vector2(o)
		logo.size = Vector2(LOGO_W, LOGO_H)
		_design.add_child(logo)
	if show_text:
		_add_text()
	get_viewport().size_changed.connect(_fit)
	_fit()


# The glyphs as SILHOUETTES (the coloured driver paints a glyph in the queued
# colour): feft20's index art, every opaque pixel made white, then modulated.
func _add_text() -> void:
	var doc = JSON.parse_string(FileAccess.get_file_as_string(FE_FONT_DIR.path_join("fonts.json"))) \
		if FileAccess.file_exists(FE_FONT_DIR.path_join("fonts.json")) else null
	var lang = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/lang00.json")) \
		if FileAccess.file_exists("res://gamedata/lang00.json") else null
	if not (doc is Dictionary) or not (lang is Dictionary):
		return
	var f: Dictionary = (doc.get("fonts", {}) as Dictionary).get(str(TEXT_FONT), {})
	var img := Image.load_from_file(FE_FONT_DIR.path_join(String(f.get("image", ""))))
	if img == null or img.is_empty():
		return
	img.convert(Image.FORMAT_RGBA8)
	var data := img.get_data()
	for p in range(0, data.size(), 4):
		if data[p + 3] != 0:
			data[p] = 255
			data[p + 1] = 255
			data[p + 2] = 255
			data[p + 3] = 255
	var tex := ImageTexture.create_from_image(Image.create_from_data(img.get_width(),
		img.get_height(), false, Image.FORMAT_RGBA8, data))
	var rects: Dictionary = f.get("rects", {})
	var first := int(f.get("first_char", 32))
	var s := String((lang.get("strings", []) as Array)[STR_LOADING])
	var tw := 0
	for ch in s:
		var r: Array = rects.get(str(ch.unicode_at(0) - first), [0, 0, 0, 0])
		tw += int(r[2])
	var ra: Array = rects.get(str(0x41 - first), [0, 0, 0, 0])
	var o := text_origin(W, H, tw, int(ra[3]))
	for pass_i in range(2):
		var c := Control.new()
		c.mouse_filter = Control.MOUSE_FILTER_IGNORE
		c.position = Vector2(o + Vector2i(pass_i, pass_i))
		c.modulate = TEXT_SHADE if pass_i == 0 else TEXT_TOP
		c.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		c.draw.connect(func():
			var cx := 0
			for ch in s:
				var r: Array = rects.get(str(ch.unicode_at(0) - first), [0, 0, 0, 0])
				c.draw_texture_rect_region(tex, Rect2(cx, 0, r[2], r[3]), Rect2(r[0], r[1], r[2], r[3]))
				cx += int(r[2]))
		_design.add_child(c)


func _fit() -> void:
	var vs := get_viewport_rect().size
	var k := minf(vs.x / W, vs.y / H)
	_design.scale = Vector2(k, k)
	_design.position = ((vs - Vector2(W, H) * k) * 0.5).floor()
