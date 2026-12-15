extends RefCounted
#
# The in-game menu LOOK, shared by every screen that draws it: PauseMenu (the
# engine's menus 16 and 13) and DebugMenu (OURS, styled to match). Pure statics,
# lifted out of PauseMenu unchanged so a second menu does not carry a second
# copy of the rules — docs/formats/menu-system.md §5 and §12 have the decode.
#
#   * fonts: front-end font id -> the in-game f00t<n> bank it is really drawn
#     from in a level (menus.json ingame_fonts), coloured through the level's
#     palette (`palette_key`);
#   * glyph scale: Settings.menu_scale, else the UI layer's scale, never below
#     the original's 1:1 (`glyph_px`);
#   * the slider: igmslidr.spr (bar at alpha 170, the knob opaque), placed and
#     travelled by feslider's metrics (`slider_art` / `draw_slider`).

const BitmapFont = preload("res://ui/BitmapFont.gd")
const OM = preload("res://ui/OptionsModel.gd")

const FE_FONT_DIR := "res://gamedata/fe_fonts/"
const IG_FONT_DIR := "res://gamedata/ig_fonts/"   # data/f00t<n>-0.dat
const FE_ART_DIR := "res://gamedata/fe_art/"


# -1 when `fe_id` is not drawn from an in-game sprite font. Only the SPRITE
# kind is drawn from its own art; the single-colour kind falls back to the
# front-end font.
static func ingame_font(doc: Dictionary, fe_id: int) -> int:
	var by: Dictionary = (doc.get("ingame_fonts", {}) as Dictionary).get("by_fe_font", {})
	var e: Dictionary = by.get(str(fe_id), {})
	if String(e.get("kind", "")) != "sprite":
		return -1
	return int(e.get("font", -1))


# The bank a front-end font id is really drawn from in a level: in-game font
# n of FUN_004fdbc0's switch (menus.json ingame_fonts, read from 0x4fdcab).
static func font(doc: Dictionary, id: int, palette_key: String):
	var n := ingame_font(doc, id)
	if n >= 0:
		var f = BitmapFont.load_font(IG_FONT_DIR, n, palette_key)
		if f != null:
			return f
	return BitmapFont.load_font(FE_FONT_DIR, id, palette_key)


# Settings.menu_palette -> a palette_rows key of the font directory's sheet.
# "level" (the default) is the running level's pal0-<theme> — the palette
# both builds have loaded in a level; a test map with no theme falls back to
# the sheet's default row (pal0-0 for the in-game fonts).
static func palette_key(settings) -> String:
	var m := String(settings.get("menu_palette")) if settings != null else "level"
	if m == "level" or m == "":
		var t := String(settings.get("terrain_theme")) if settings != null else ""
		return t if t.length() == 1 else "0"      # "auto" before a level loads
	return m


static func glyph_px(vp: Vector2, settings) -> float:
	if settings != null and float(settings.get("menu_scale")) > 0.0:
		return float(settings.get("menu_scale"))
	# Never below the original's 1:1 (the popups' rule, Main._popup_scale):
	# at 640x480 the layer scale is 2/3 and would shrink the art.
	var ui := float(settings.get("ui_scale")) if settings != null else 1.0
	return maxf(ui * vp.y / 720.0, 1.0)


static func rects_of(bank: Dictionary) -> Array:
	var out: Array = []
	var rd: Dictionary = bank.get("rects", {})
	for i in range(rd.size()):
		var r: Array = rd.get(str(i), [0, 0, 0, 0])
		out.append(Rect2i(int(r[0]), int(r[1]), int(r[2]), int(r[3])))
	return out


# igmslidr.spr, coloured with the same palette as the menu's fonts — its bar
# and most of its knob are entries >= 158, the part every palette agrees on.
# `fe` is OptionsModel's frontend.json. {"tex", "rects" (feslider: metrics),
# "igm" (igmslidr: the art), "bar_alpha"}; tex is null when the art is missing.
static func slider_art(fe: Dictionary, key: String) -> Dictionary:
	var banks: Dictionary = (fe.get("art", {}) as Dictionary).get("banks", {})
	var out := {"tex": null, "rects": rects_of(banks.get("slider", {})),
		"igm": rects_of(banks.get("slider_igm", {})),
		"bar_alpha": int(fe.get("slider_igm_bar_alpha", 170))}
	var b: Dictionary = banks.get("slider_igm", {})
	var img := Image.load_from_file(FE_ART_DIR.path_join(String(b.get("image", ""))))
	if img == null or img.is_empty():
		return out
	var fdoc := OM.load_json(FE_FONT_DIR.path_join("fonts.json"))
	var pal: PackedColorArray = BitmapFont.palette_row(FE_FONT_DIR, fdoc, key)
	out["tex"] = ImageTexture.create_from_image(BitmapFont.colour_indexed(img, pal))
	return out


static func slider_ok(art: Dictionary) -> bool:
	return art.get("tex") != null and (art["rects"] as Array).size() >= 3 \
		and (art["igm"] as Array).size() >= 3


static func knob_w(art: Dictionary) -> int:
	var r: Array = art["rects"]
	return (r[1] as Rect2i).size.x if r.size() > 1 else 0


# FUN_00459810, in a level: the bar from igmslidr at alpha 170 (flag 0x10),
# then the knob opaque — entry 2 lit (`over`: pointer over it; `held`: grabbed
# or keyboard-selected, which also adds the (1, 1) offset). Placement and travel
# use feslider's sizes. `bar` is the BAR's screen rect (0x45d498: the bar is
# what fx/fy/anchor/align place); `v` is the 0..0x10000 value. Returns the
# knob's rect so the caller can hit-test the pointer against it.
static func draw_slider(ci: CanvasItem, art: Dictionary, bar: Rect2, v: int,
		px: float, over: bool, held: bool) -> Rect2:
	var tex: Texture2D = art["tex"]
	var rects: Array = art["rects"]
	var igm: Array = art["igm"]
	ci.draw_texture_rect_region(tex, bar, Rect2(igm[0]),
		Color(1, 1, 1, int(art["bar_alpha"]) / 255.0))
	var bs: Vector2i = (rects[0] as Rect2i).size
	var kx := OM.knob_x(0, bs.x, knob_w(art), v)
	var kr1: Rect2i = rects[1]
	var knob := Rect2(bar.position + Vector2(kx, 0) * px, Vector2(kr1.size) * px)
	var k: Array = OM.knob_art(over, held)
	var src: Rect2i = igm[int(k[0])]
	ci.draw_texture_rect_region(tex,
		Rect2(knob.position + Vector2(k[1] as Vector2i) * px, Vector2(src.size) * px),
		Rect2(src))
	return knob


# OURS: the Ascension Options list's scrollbar (OptionsModel.bar_geometry), on
# screen rects. Drawn in the menu's own palette — a dim cream track, a gold
# thumb with the font's hard (+1, +1) black shadow, cream when pointed at or
# held — rather than from igmslidr, whose art is a horizontal bar and knob.
static func draw_list_bar(ci: CanvasItem, track: Rect2, thumb: Rect2, lit: bool,
		px: float) -> void:
	ci.draw_rect(track, Color(0.96, 0.9, 0.7, 0.22))
	ci.draw_rect(Rect2(thumb.position + Vector2(px, px), thumb.size), Color(0, 0, 0, 0.85))
	ci.draw_rect(thumb, Color(0.96, 0.86, 0.55) if lit else Color(0.66, 0.46, 0.07))


# FUN_00523d40(x, y, cols, rows), D3D: the translucent pane of 16x16 tiles from
# the in-game panel bank (hfx, [0x59df14]), drawn at render flag 8 (`or
# [0x5da074], 8`: the 34/66 ghost blend). Fill hfx 0x5b6 (1462) over the inside
# (FUN_0047dfd0), corners 0x5aa..0x5ad, the top / bottom edges alternating
# 0x5af / 0x5ae and 0x5b1 / 0x5b0 by column parity (even first), and the two
# sides ONE sprite each all the way down, picked by the counter as it left the
# top loop (0x523e9f). The Encyclopaedia's panes (ui/Encyclopaedia.gd) are the
# same routine; the menu list box (PauseMenu) calls it through FUN_00459720.
const HFX_DIR := "res://gamedata/encyclopaedia/"
static var _hfx: Dictionary = {}

static func hfx(id: int) -> Texture2D:
	if not _hfx.has(id):
		var t: Texture2D = null
		var path := HFX_DIR + "hfx_%d.png" % id
		if FileAccess.file_exists(path):
			var img := Image.load_from_file(path)
			if img != null and not img.is_empty():
				t = ImageTexture.create_from_image(img)
		_hfx[id] = t
	return _hfx[id]


static func draw_hfx_pane(ci: CanvasItem, at: Vector2, cols: int, rows: int, px: float,
		alpha: float) -> void:
	if cols < 2 or rows < 2:
		return
	var a := Color(1, 1, 1, alpha)
	var tile := 16.0 * px
	var x1 := at.x + tile * (cols - 1)
	var y1 := at.y + tile * (rows - 1)
	var blit := func(id: int, x: float, y: float) -> void:
		var t := hfx(id)
		if t != null:
			ci.draw_texture_rect(t, Rect2(x, y, t.get_width() * px, t.get_height() * px), false, a)
	for cy in range(1, rows - 1):
		for cx in range(1, cols - 1):
			blit.call(0x5b6, at.x + tile * cx, at.y + tile * cy)
	blit.call(0x5aa, at.x, at.y)
	blit.call(0x5ab, x1, at.y)
	blit.call(0x5ac, at.x, y1)
	blit.call(0x5ad, x1, y1)
	var n := 1
	while n < cols - 1:
		var even := (n & 1) == 0
		blit.call(0x5af if even else 0x5ae, at.x + tile * n, at.y)
		blit.call(0x5b1 if even else 0x5b0, at.x + tile * n, y1)
		n += 1
	var side_even := (n & 1) == 0
	for cy in range(1, rows - 1):
		blit.call(0x5b3 if side_even else 0x5b2, at.x, at.y + tile * cy)
		blit.call(0x5b5 if side_even else 0x5b4, x1, at.y + tile * cy)


# THE D3D BUILD'S RENDER FLAG 8 (and 0x10) FOR A 2D SPRITE — DECODED 2026-11-05.
# The blit 0x5162e0 passes the flags [0x5da074] (and with flag 8 the colour
# [0x5da0e0], else white) to the quad builder 0x47dc50 -> FUN_004f95a0, whose
# 0x4f960a..0x4f9672 picks the primitive and vertex colour: flag 8 with the
# default AL0 table 0x974560 -> type 0x51 at alpha [0x5d570c] over white;
# flag 8 with another table -> 0x12 (+0x20 |= 2); flag 0x10 -> 0x51 at
# 255 - [0x5d570c]; neither -> 0x11, opaque. `[0x5d570c]` is 0x55 compiled and
# in a level (its writers are the menu text pass's, which leaves 0x55). So the
# D3D ghost is a plain alpha of 85/255 per sprite — NOT the software build's
# palette-space ghost0 table. Oracle `sprite_blend_d3d`.
const D3D_GHOST_ALPHA_BYTE := 0x55     # [0x5d570c]
const D3D_GHOST_ALPHA := 85.0 / 255.0     # D3D_GHOST_ALPHA_BYTE / 255

static func d3d_sprite_blend(flags: int, default_table: bool, alpha_byte: int) -> Array:
	if flags & 8:
		if default_table:
			return [0x51, ((alpha_byte & 0xff) << 24) | 0xffffff]
		return [0x12, 0xffffffff]
	if flags & 0x10:
		return [0x51, (((0xffffffff - alpha_byte) & 0xff) << 24) | 0xffffff]
	return [0x11, 0xffffffff]
