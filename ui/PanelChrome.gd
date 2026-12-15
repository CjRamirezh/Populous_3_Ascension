@tool
extends RefCounted
#
# The original panel's own chrome, assembled from hfx0-0.
#
# The game stores each panel region as NINE SEPARATE SPRITES — corner, edge and
# centre — not as one nine-patch image. That is why no "panel bitmap" was ever
# found in the data (docs/formats/panel-ui.md): there isn't one. This class
# composites the nine pieces into a single texture and hands back a
# StyleBoxTexture with the right margins, which is what Godot wants.
#
# Names and indices come from OpenPopulous's HFX_Defs.h, resolved into
# tools/hfx_sprite_names.json and extracted by tools/convert_ui.py.
#
# Loaded with Image.load_from_file rather than load(), for the same reason as
# every other converted asset: Godot's import pipeline only runs in the editor,
# so an imported resource is invisible to the CLI/headless runs the whole
# verification loop depends on (CLAUDE.md).

const DIR := "res://gamedata/ui_chrome/"

static func _img(name: String) -> Image:
	var p := DIR + name + ".png"
	if not FileAccess.file_exists(p):
		return null
	return Image.load_from_file(p)


static func has(prefix: String) -> bool:
	return FileAccess.file_exists(DIR + prefix + "_c.png")


# Composite <prefix>_{nw,n,ne,w,c,e,sw,s,se} into one texture.
# Regions with no south row (panel_1, panel_2) reuse the north pieces flipped,
# which is what they look like in the original — those regions are open at the
# bottom because another region butts against them.
# `centre` overrides the centre piece's name. The minimap needs it: its nine
# pieces are 690-697 with NO _c, because its fill is a separately-named sprite
# (MINIMAP_BACKGROUND, 700).
# `art_scale` nearest-upscales the composited art by an integer factor so the
# chrome keeps chunky game pixels when the panel is drawn larger than native —
# margins scale with it, so corner proportions hold.
# `centre` == BORDER_ONLY suppresses the centre fill, leaving whatever is
# already painted there visible through the frame. That is not a convenience:
# it is what the engine's own nine-slice draw does when a set's centre id is 0
# (popTB FUN_00406140 @0x406140 skips the centre tiling entirely on `if
# (param_2[4] == 0)`), and the shipped tables really contain such a set — the
# minimap's is [86, 694, 87, 696, *0*, 697, 88, 695, 89] at 0x575310. It is how
# the original draws an EMPTY spell/building/unit slot: a bevel outline over
# the panel wallpaper, which is why the tab page reads as a grid of seams
# rather than plain gold.
const BORDER_ONLY := "-"

# The sets whose `_w` / `_e` FILE names are each other's edge. The names come
# from OpenPopulous's HFX_Defs.h (tools/hfx_sprite_names.json), which calls
# 704 panel_1_e / 705 panel_1_w and 710 panel_2_e / 711 panel_2_w — but the
# engine's own descriptors put 704 / 710 in the WEST slot: popTB 0x575250 =
# [nw 701, n 703, ne 702, w 704, c 706, e 705, ...] and 0x575238 = [nw 707,
# n 709, ne 708, w 710, c 712, e 711, ...] (raster order; panel-layout.md warns
# that reading it as the block's sprite order swaps exactly these). The art
# agrees: 710 is light on its left column, 711 dark on its right, so drawn as
# named every panel_1/panel_2 region had a SHADOW down its left side and a
# highlight down its right — measured against the retail 1.02 640x480 capture
# (2026-10-21), whose left edges are (242,210,124) light and right edges
# (191,111,23) dark, the reverse of ours. Swapped here rather than in the
# converter so gamedata/ stays what tools/convert_ui.py writes.
const WE_SWAPPED := ["panel_1", "panel_2"]

# The sets whose bottom row is hfx 559 sw / 562 s / 560 se (descriptor +0x0c..
# +0x10 in 0x575250 and 0x575238), written by tools/convert_ui.py as
# panel_foot_*. DECODED; see docs/formats/panel-draw.md 4.3 and 4.12.
const FOOT_SETS := ["panel_1", "panel_2"]


static func west_suffix(prefix: String) -> String:
	return "_e" if prefix in WE_SWAPPED else "_w"


static func east_suffix(prefix: String) -> String:
	return "_w" if prefix in WE_SWAPPED else "_e"

static func nine_slice(prefix: String, centre: String = "",
		art_scale: int = 1) -> StyleBoxTexture:
	var border_only := centre == BORDER_ONLY
	var c := _img(prefix + "_c") if border_only \
			else _img(centre if centre != "" else prefix + "_c")
	if c == null:
		return null
	if border_only:
		# Keep the centre piece's SIZE (the nine-slice grid depends on it) and
		# throw away its pixels.
		c = Image.create(c.get_width(), c.get_height(), false, Image.FORMAT_RGBA8)
		c.fill(Color(0, 0, 0, 0))
	var nw := _img(prefix + "_nw")
	var ne := _img(prefix + "_ne")
	var n := _img(prefix + "_n")
	var w := _img(prefix + west_suffix(prefix))
	var e := _img(prefix + east_suffix(prefix))
	var sw := _img(prefix + "_sw")
	var se := _img(prefix + "_se")
	var s := _img(prefix + "_s")
	if nw == null or ne == null or n == null or w == null or e == null:
		return null
	# Mirror the top edge downward when the region has no bottom pieces.
	if sw == null:
		sw = nw.duplicate()
		sw.flip_y()
	if se == null:
		se = ne.duplicate()
		se.flip_y()
	if s == null:
		s = n.duplicate()
		s.flip_y()

	var lw: int = nw.get_width()
	var rw: int = ne.get_width()
	var th: int = nw.get_height()
	var bh: int = sw.get_height()
	var cw: int = c.get_width()
	var ch: int = c.get_height()
	var total := Vector2i(lw + cw + rw, th + ch + bh)

	var out := Image.create(total.x, total.y, false, Image.FORMAT_RGBA8)
	out.fill(Color(0, 0, 0, 0))
	_blit(out, nw, 0, 0)
	_blit(out, ne, lw + cw, 0)
	_blit(out, sw, 0, th + ch)
	_blit(out, se, lw + cw, th + ch)
	_tile(out, n, lw, 0, cw, th)
	_tile(out, s, lw, th + ch, cw, bh)
	_tile(out, w, 0, th, lw, ch)
	_tile(out, e, lw + cw, th, rw, ch)
	_tile(out, c, lw, th, cw, ch)

	if art_scale > 1:
		out.resize(total.x * art_scale, total.y * art_scale, Image.INTERPOLATE_NEAREST)
		lw *= art_scale
		rw *= art_scale
		th *= art_scale
		bh *= art_scale

	var box := StyleBoxTexture.new()
	box.texture = ImageTexture.create_from_image(out)
	box.texture_margin_left = lw
	box.texture_margin_right = rw
	box.texture_margin_top = th
	box.texture_margin_bottom = bh
	# The edges and centre are small tiling patterns, not stretched art.
	box.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
	box.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
	return box


# A plain tiling fill, for the panel body behind everything else.
static func tiling(name: String, art_scale: int = 1) -> StyleBoxTexture:
	var img := _img(name)
	if img == null:
		return null
	if art_scale > 1:
		img.resize(img.get_width() * art_scale, img.get_height() * art_scale,
			Image.INTERPOLATE_NEAREST)
	var box := StyleBoxTexture.new()
	box.texture = ImageTexture.create_from_image(img)
	box.axis_stretch_horizontal = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
	box.axis_stretch_vertical = StyleBoxTexture.AXIS_STRETCH_MODE_TILE
	return box


static func texture(name: String) -> ImageTexture:
	var img := _img(name)
	return ImageTexture.create_from_image(img) if img != null else null


# The engine's BITMAP FONTS, from gamedata/ui_fonts/ (tools/convert_ui.py
# decodes `data/f00t<n>-0.dat` — the files the exe loads — an ordinary PSFB bank). `index` is the
# engine's own font-table index — the pointer table at popTB.exe 0x00865168 —
# so 4 is the panel's normal count font and 6 its condensed cut.
#
# Returns {"texture": ImageTexture, "rects": {glyph_index: [x,y,w,h]},
# "line_height": int}, keyed by `ord(c) - 32`, or {} when the assets are
# missing. Cached: the strip is one texture per font for the whole session.
#
# The loading itself is ui/BitmapFont.gd's — the one loader for every
# converted glyph bank (these, and the front-end menu fonts the pause menu
# draws). This keeps the dictionary shape the panel, the cursor and the
# message layer were written against, over the SAME cached texture.
const FONT_DIR := "res://gamedata/ui_fonts/"
const BitmapFont = preload("res://ui/BitmapFont.gd")
static var _font_cache := {}

static func bitmap_font(index: int) -> Dictionary:
	if _font_cache.has(index):
		return _font_cache[index]
	var out := {}
	var f = BitmapFont.load_font(FONT_DIR, index)
	if f != null:
		var rects := {}
		for g in f.rects:
			var r: Rect2 = f.rects[g]
			rects[g] = [r.position.x, r.position.y, r.size.x, r.size.y]
		out = {
			"texture": f.texture,
			"rects": rects,
			"line_height": f.line_height,
		}
	_font_cache[index] = out
	return out


static func _blit(dst: Image, src: Image, x: int, y: int) -> void:
	dst.blit_rect(src, Rect2i(Vector2i.ZERO, src.get_size()), Vector2i(x, y))


# FUN_00406140 @0x406140, transcribed: composite a nine-slice into an image of
# EXACTLY `size` screen pixels, art at 1:1.
#
# This is the engine's own frame drawer, and the loop bounds matter more than
# they look. Each piece is blitted at its native size; the four EDGES are tiled
# between the corners, and the CORNERS are blitted last so a tile that overhangs
# them is covered. Nothing is ever stretched, so a frame in a big rect is the
# same art with more edge tiles — which is the whole reason the panel's chrome
# reads chunkier at 640x480 than at 1080p, and why our porthole must not scale.
#
# Ordering and offsets follow the disassembly exactly:
#   top/bottom edges step by w(n) from left+w(nw) while x < right-w(nw)
#   left/right edges step by h(w) from top+h(nw) while y < bottom-h(w)-h(sw),
#     then one FLUSH piece at bottom-h(w)-h(sw) so no gap is left above the
#     bottom corners
#   ne sits at right-w(nw)  (the NORTH-WEST width, not its own)
#   se sits at right-w(sw)
#   the whole thing is skipped unless the rect is at least as big as nw
# `centre` == "" leaves the middle EMPTY, which is what the engine does when a
# descriptor's centre id is 0 — the minimap's is
# [690, 694, 691, 696, 0, 697, 692, 695, 693] at 0x005752f8.
#
# `blend` composites each piece OVER what is already there, skipping its
# transparent texels — which is what the engine's sprite blit does (an RLE
# sprite simply has no run for a transparent pixel). It matters for any set
# whose corners have see-through areas: panel_1's nw is transparent in its
# bottom-right 4x3, so a plain copy punches a hole through the centre fill.
# The minimap keeps the copy (its callers predate this and its corners are
# opaque over every overhanging edge tile).
#
# panel_1 and panel_2 have no south pieces of their own: both descriptors
# (popTB 0x575250 / 0x575238, +0x0c) name hfx 559 / 562 / 560, a shared bottom
# bevel exported as `panel_foot_*` (FOOT_SETS). Any other set missing its south
# row reuses the north row mirrored, as nine_slice() does.
static func nine_slice_image(prefix: String, size: Vector2i,
		centre: String = "", blend := false) -> ImageTexture:
	var out := nine_slice_composite(prefix, size, centre, blend)
	return ImageTexture.create_from_image(out) if out != null else null


# nine_slice_image()'s pixels, as an Image (headless-safe: a test or a layout
# rule can read them without a rendering device).
static func nine_slice_composite(prefix: String, size: Vector2i,
		centre: String = "", blend := false) -> Image:
	var nw := _img(prefix + "_nw")
	var ne := _img(prefix + "_ne")
	var sw := _img(prefix + "_sw")
	var se := _img(prefix + "_se")
	var n := _img(prefix + "_n")
	var s := _img(prefix + "_s")
	var w := _img(prefix + west_suffix(prefix))
	var e := _img(prefix + east_suffix(prefix))
	if sw == null and se == null and s == null and prefix in FOOT_SETS:
		sw = _img("panel_foot_sw")
		s = _img("panel_foot_s")
		se = _img("panel_foot_se")
	if blend and nw != null and ne != null and n != null:
		if sw == null:
			sw = nw.duplicate()
			sw.flip_y()
		if se == null:
			se = ne.duplicate()
			se.flip_y()
		if s == null:
			s = n.duplicate()
			s.flip_y()
	if nw == null or ne == null or sw == null or se == null \
			or n == null or s == null or w == null or e == null:
		return null
	if size.x < nw.get_width() or size.y < nw.get_height():
		return null                      # the engine's own guard
	var c: Image = _img(centre) if centre != "" else null
	for img in [nw, ne, sw, se, n, s, w, e, c]:
		if img != null and img.get_format() != Image.FORMAT_RGBA8:
			img.convert(Image.FORMAT_RGBA8)

	var out := Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
	out.fill(Color(0, 0, 0, 0))
	if c != null:
		# Centre fill runs between the LEFT/RIGHT edge pieces' inner faces and
		# from below the top edge to above the bottom edge.
		var cx0: int = w.get_width()
		var cx1: int = size.x - w.get_width()
		var cy0: int = n.get_height()
		var cy1: int = size.y - s.get_height()
		_tile(out, c, cx0, cy0, cx1 - cx0, cy1 - cy0)
	var x := nw.get_width()
	while x < size.x - nw.get_width():
		_blit_clipped(out, n, x, 0, blend)
		_blit_clipped(out, s, x, size.y - s.get_height(), blend)
		x += n.get_width()
	var vend: int = size.y - w.get_height() - sw.get_height()
	var y := nw.get_height()
	while y < vend:
		_blit_clipped(out, w, 0, y, blend)
		_blit_clipped(out, e, size.x - w.get_width(), y, blend)
		y += w.get_height()
	if size.y - sw.get_height() - nw.get_height() > 0:
		_blit_clipped(out, w, 0, vend, blend)
		_blit_clipped(out, e, size.x - w.get_width(), vend, blend)
	_blit_clipped(out, nw, 0, 0, blend)
	_blit_clipped(out, ne, size.x - nw.get_width(), 0, blend)
	_blit_clipped(out, sw, 0, size.y - sw.get_height(), blend)
	_blit_clipped(out, se, size.x - sw.get_width(), size.y - sw.get_height(), blend)
	return out


# A panel gadget's frame at EXACTLY `size` screen pixels, as the engine draws
# it — FUN_00406140 through nine_slice_image() with sprite-blit transparency —
# wrapped as a zero-margin StyleBoxTexture so it can sit on a Panel or Button
# the way nine_slice()'s boxes do. `centre` follows nine_slice(): "" = the set's
# own `_c`, BORDER_ONLY = no fill, anything else = that sprite.
#
# WHY THIS EXISTS (2026-10-22, feedback: "the tribe gems ... are overlaying the
# edges"). nine_slice() composites one small texture whose margins are the
# CORNER sizes and lets Godot tile its bands. That is only right when every
# edge piece is as wide as its corner. panel_1/2/3 are not: their corners are
# 8 px and their west/east edges 4 px (north 4-5 px), so each 8-px margin band
# held the 4-px bevel TWICE. The engine places an edge at the rect's own edge
# (`x2 - w(west)`, 0x40640f) and fills the rest from the centre, so the shaman
# row's right rim is one bevel at 96..99 (640x480, the playtester's capture), not two at
# 192..199 (ours at 1280). The enemy strips, whose rect ends at design 98, sat
# right on top of our inner copy — which is what read as "overlaying the edge".
static func nine_slice_exact(prefix: String, size: Vector2i,
		centre: String = "") -> StyleBoxTexture:
	var cname := ""
	if centre == BORDER_ONLY:
		cname = ""
	elif centre != "":
		cname = centre
	else:
		cname = prefix + "_c"
	var tex: ImageTexture = nine_slice_image(prefix, size, cname, true)
	if tex == null:
		return null
	var box := StyleBoxTexture.new()
	box.texture = tex
	box.set_content_margin_all(0)
	return box


# The minimap's frame — a rocky window in rock, drawn over the map. DECODED
# 2026-08-02 from popTB.exe, replacing a 2x2 corner composite taken from
# OpenPopulous's Panel.cpp.
#
# The paint callback on the minimap's UI element (0x00575c98 +0x29) is
# FUN_00401280 @0x401280, and it ends:
#
#     if (screen_width < 0x201) nine_slice(rect, 0x00575310);   // 86..89 corners
#     else                      nine_slice(rect, 0x005752f8);   // 690..693
#
# with 0x005752f8 = [nw 690, n 694, ne 691, w 696, c 0, e 697, sw 692, s 695,
# se 693]. So it was never a 2x2 block of corners: it is a NINE-SLICE with four
# 50x49/50x50 corners and four THIN edge strips (694/695 are 8x3, 696/697 are
# 3x8) tiled between them, at 1:1 art scale in a rect that is 100x96 DESIGN
# units — i.e. 100x96 real pixels at 640x480 and 300x216 at 1920x1080.
#
# That one fact reconciles the two sources that had been treated as
# contradictory, without either being wrong:
#   - the five native RETAIL SCREENSHOTS (640x480 and 800x600) show a circle,
#     because at 100x96 the corners alone fill the rect and no edge is tiled at
#     all: the loop bounds collapse to zero iterations;
#   - the HD GAMEPLAY VIDEOS show a rounded rectangle with straight sides,
#     because at 300x216 there are 200 px of tiled 3-px-thick edge between the
#     corners.
# Verified against the 1080p let's play: predicting each row's aperture edge
# from sprite 690's own alpha, at the capture's 1.2x upscale, matches the
# measured teal/rock boundary within 1-2 px for every row from y=6 to y=58,
# INCLUDING the distinctive jump the art makes at its row 22 (13 -> 8).
static func minimap_porthole(size: Vector2i) -> ImageTexture:
	return nine_slice_image("minimap", size)


static func _blit_clipped(dst: Image, src: Image, x: int, y: int, blend := false) -> void:
	var cw: int = mini(src.get_width(), dst.get_width() - x)
	var ch: int = mini(src.get_height(), dst.get_height() - y)
	if cw <= 0 or ch <= 0 or x < 0 or y < 0:
		return
	if blend:
		dst.blend_rect(src, Rect2i(0, 0, cw, ch), Vector2i(x, y))
	else:
		dst.blit_rect(src, Rect2i(0, 0, cw, ch), Vector2i(x, y))


# Repeat `src` to cover a w x h box. The source pieces are only a few pixels
# across, so this is how an edge of any length gets built.
static func _tile(dst: Image, src: Image, x: int, y: int, w: int, h: int) -> void:
	if src == null or w <= 0 or h <= 0:
		return
	var sw: int = src.get_width()
	var sh: int = src.get_height()
	var yy := 0
	while yy < h:
		var xx := 0
		while xx < w:
			var cw: int = mini(sw, w - xx)
			var ch: int = mini(sh, h - yy)
			dst.blit_rect(src, Rect2i(0, 0, cw, ch), Vector2i(x + xx, y + yy))
			xx += sw
		yy += sh
