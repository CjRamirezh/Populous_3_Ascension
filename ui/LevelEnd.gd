extends Control
#
# THE LEVEL'S END, drawn: the blinking "Level Complete / Press Space Bar"
# caption after a win (or "Level Failed" after a loss), and the RESULTS screen
# that SPACE brings up. Decoded from popTB.exe (the retail 1.02 captures are the
# software build); docs/formats/victory-and-endgame.md §F has the reasoning,
# sim/LevelStats.gd the counters and the layout arithmetic.
#
# Like ui/MessageLayer.gd, everything is drawn in ENGINE pixels on a virtual
# screen `design_scale` times smaller than the real one and scaled up nearest:
# the engine blits fonts and tiles 1:1 and only the panel's PLACEMENT follows
# the resolution.
#
#   CAPTION   FUN_00493350 (D3D FUN_005239f0). While won|lost, results not up,
#             and the blink byte [0x87ff23] = (turns / 6) & 1 is set: font
#             [0x87ae75] (3 at every resolution, FUN_00451ff0), line 1 lang
#             248 / 249 at y = vy + 7*(vh - hA)/8, line 2 lang 250 one 'A'
#             height lower, each centred in the 3D view.
#   RESULTS   FUN_004937f0 (D3D FUN_00523fa0). Panel tiles hfx 1450..1465 at
#             34% (flag 8, FUN_004936b0 — the message box's own tiler), the
#             title / player / status lines centred, ten rows from table
#             0x5a6a40, the knowledge boxes, and "Press Space Bar" blinking
#             on [0x87ff21] = (turns / 4) & 1 under the panel.

const PanelChrome = preload("res://ui/PanelChrome.gd")
const BitmapFont = preload("res://ui/BitmapFont.gd")
const LevelStats = preload("res://sim/LevelStats.gd")

const NONE := 0
const CAPTION := 1
const RESULTS := 2

var state := NONE
var outcome := 0                      # 1 won, 2 lost, 0 on going (Victory.OUTCOME_*)
var stats: LevelStats = null
var me := 0                           # [0x884c88], the local player
var level := 0                        # the campaign level, for the title
var text: Callable = Callable()       # lang00 id -> String
var turns := 0                        # [0x88571c], the input-stream turn counter
var now_ms: Callable = Callable()     # the wall clock the level timer reads
var design_scale := 1.0
var panel_px := 0.0                   # the side panel in REAL px (0 while hidden)

const BOX_ALPHA := 0.34               # render flag 8 (ghost0), as MessageLayer
const TILE := Vector2i(16, 16)        # hfx 1462 (+0x2db4 / +0x2db6)
const ICON := Vector2i(36, 43)        # hfx 1028 (+0x2024 / +0x2026)

# The knowledge icons. Spells: word +0x0e of the 62-byte spell record
# (popTB 0x5a0ebe + 62*bit); buildings: the 76-byte building record
# (0x5a005e + 76*(bit-1)). Values are hfx ids, by name.
const SPELL_ICON := {
	1: "discovery_spell_armageddon", 2: "discovery_spell_blast",
	3: "discovery_spell_lightning", 4: "discovery_spell_tornado",
	5: "discovery_spell_swarm", 6: "discovery_spell_invisibillity",
	7: "discovery_spell_hypnotise", 8: "discovery_spell_firestorm",
	9: "discovery_spell_ghost_army", 10: "discovery_spell_erode",
	11: "discovery_spell_swamp", 12: "discovery_spell_landbridge",
	13: "discovery_spell_angel_of_death", 14: "discovery_spell_earthquake",
	15: "discovery_spell_flatten", 16: "discovery_spell_volcano",
	17: "discovery_spell_convert", 18: "discovery_unknown",
	21: "discovery_spell_teleport",
}
const BUILDING_ICON := {
	1: "discovery_building_hut", 2: "discovery_building_hut",
	3: "discovery_building_hut", 4: "discovery_building_tower",
	5: "discovery_building_temple", 6: "discovery_building_spy",
	7: "discovery_building_warrior", 8: "discovery_building_firewarrior",
	9: "discovery_building_hut", 10: "discovery_building_hut",
	11: "discovery_building_hut", 12: "discovery_building_hut",
	13: "discovery_building_boat", 14: "discovery_building_boat",
	15: "discovery_building_balloon", 16: "discovery_building_balloon",
	17: "discovery_building_post", 18: "discovery_building_hut",
	19: "discovery_building_hut",
}

var _tex := {}


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	set_anchors_preset(Control.PRESET_FULL_RECT)


func _t(name: String) -> Texture2D:
	if _tex.has(name):
		return _tex[name]
	var t: Texture2D = PanelChrome.texture(name)
	_tex[name] = t
	return t


func vscreen() -> Vector2i:
	var s := get_viewport_rect().size / maxf(design_scale, 0.01)
	return Vector2i(int(s.x), int(s.y))


# The 3D view: the screen minus the side panel (FUN_00417270).
func view_rect() -> Rect2i:
	var vs := vscreen()
	var pw := int(panel_px / maxf(design_scale, 0.01))
	return Rect2i(pw, 0, vs.x - pw, vs.y)


# FUN_00451ff0: the caption's [0x87ae75] is 3 on both sides of 640x480; the
# results' [0x87ae76] is 3 at 640x480 and up, 4 below.
func caption_font() -> int:
	return 3


func results_font() -> int:
	return results_font_for(vscreen())


# D3D FUN_0042bde0 (`cmp eax, 0x4b000 ; jge` at 0x42bdf1) sets the same switch.
# SPACE at the level's end (victory-and-endgame.md F.3; the D3D handlers).
# On the caption it is action 0x5b (0x4abd86): the results come up — except
# with the tutorial bit [0x89c668] & 4 set (levels 54 and 79, GameSpeed.
# TUTORIAL_LEVELS), where the same handler calls FUN_0041b4f0 at once
# (0x4abd9a -> 0x4abddf): no results, straight out. On the results it is
# action 99 (0x4ab498): leave (0x4ab4c8..0x4ab4d4, every voice stopped, then
# FUN_0041b4f0's packet 0x4a / 0x36). "results" / "leave" / "".
static func space_action(end_state: int, tutorial: bool) -> String:
	if end_state == CAPTION:
		return "leave" if tutorial else "results"
	if end_state == RESULTS:
		return "leave"
	return ""


static func results_font_for(vs: Vector2i) -> int:
	return 4 if vs.x * vs.y < 0x4b000 else 3


# The engine draws both from its in-game font table ([0x865168 + 4*n],
# data/f00t<n>-0.dat) into the 8-bit frame, i.e. through the LEVEL's palette
# — the same reading ui/PauseMenu.gd takes for f00t3/f00t9. gamedata/ig_fonts
# keeps f00t3 as indices for exactly that; f00t4 (below 640x480) is only in
# ui_fonts, pre-coloured through pal0-0.
const IG_FONT_DIR := "res://gamedata/ig_fonts/"
var palette := "0"                    # a theme letter (PauseMenu.palette_key)
var _font_cache := {}

func font(index: int) -> Dictionary:
	var key := "%d#%s" % [index, palette]
	if _font_cache.has(key):
		return _font_cache[key]
	var out := {}
	var f = BitmapFont.load_font(IG_FONT_DIR, index, palette)
	if f != null:
		var rects := {}
		for g in f.rects:
			var r: Rect2 = f.rects[g]
			rects[g] = [r.position.x, r.position.y, r.size.x, r.size.y]
		out = {"texture": f.texture, "rects": rects}
	else:
		out = PanelChrome.bitmap_font(index)
	_font_cache[key] = out
	return out


static func str_w(f: Dictionary, s: String) -> int:
	if f.is_empty():
		return 0
	var rects: Dictionary = f["rects"]
	var w := 0
	for i in range(s.length()):
		var r = rects.get(s.unicode_at(i) - 32, null)
		if r != null:
			w += int(r[2])
	return w


static func glyph_a(f: Dictionary) -> Vector2i:
	if f.is_empty():
		return Vector2i(10, 19)
	var a: Array = (f["rects"] as Dictionary).get(33, [0, 0, 10, 19])
	return Vector2i(int(a[2]), int(a[3]))


func _draw_string(f: Dictionary, s: String, at: Vector2) -> void:
	if f.is_empty():
		return
	var tex: Texture2D = f["texture"]
	var rects: Dictionary = f["rects"]
	var x := at.x
	for i in range(s.length()):
		var r = rects.get(s.unicode_at(i) - 32, null)
		if r == null:
			continue
		var w := int(r[2])
		var h := int(r[3])
		if w > 0 and h > 0:
			draw_texture_rect_region(tex, Rect2(x, at.y, w, h),
				Rect2(int(r[0]), int(r[1]), w, h))
		x += w


func _txt(id: int) -> String:
	return String(text.call(id)) if text.is_valid() else ""


# x86 `cdq ; sub eax, edx ; sar eax, 1` — halving that truncates toward zero.
static func half(v: int) -> int:
	return -((-v) >> 1) if v < 0 else v >> 1


# --- the caption ------------------------------------------------------------

# Where the two lines go: [[text, Vector2i]] — exposed so a test can hold the
# arithmetic without a renderer.
func caption_lines() -> Array:
	var f := font(caption_font())
	var a := glyph_a(f)
	var l1 := _txt(LevelStats.LANG_LEVEL_COMPLETE if outcome == 1 else LevelStats.LANG_LEVEL_FAILED)
	var l2 := _txt(LevelStats.LANG_PRESS_SPACE)
	var at := caption_geometry(view_rect(), a.y, str_w(f, l1), str_w(f, l2))
	return [[l1, at[0]], [l2, at[1]]]


# popTB 0x493436..0x4934ea: `ebx = vh - hA ; ebx = 8*ebx - ebx ; cdq ; and
# edx, 7 ; add ; sar 3` — y = vy + 7 * (vh - hA) / 8 truncated toward zero;
# x = vx + (vw - w) / 2 (`cdq ; sub ; sar 1`); line 2 one 'A' height lower.
static func caption_geometry(v: Rect2i, a_h: int, w1: int, w2: int) -> Array:
	var d := 7 * (v.size.y - a_h)
	var y1 := v.position.y + (d / 8 if d >= 0 else -((-d) / 8))
	return [Vector2i(v.position.x + half(v.size.x - w1), y1),
		Vector2i(v.position.x + half(v.size.x - w2), y1 + a_h)]


func caption_visible() -> bool:
	return state == CAPTION and caption_on(outcome, false, false, LevelStats.blink(turns, 6))


# D3D FUN_005239f0's gate (0x523a06..0x523a49; oracle font_selects): won or
# lost ([0x89c661] bits 25 / 26), the results screen down, no rolling demo
# ([0x98f746] & 4) and the blink byte [0x89798b] set.
static func caption_on(outcome_bits: int, results: bool, demo: bool, blink: bool) -> bool:
	return outcome_bits != 0 and not results and not demo and blink


# --- the results ------------------------------------------------------------

func layout() -> Dictionary:
	var f := font(results_font())
	var a := glyph_a(f)
	return LevelStats.results_layout(func(s: String) -> int: return str_w(f, s),
		a.x, a.y, TILE, ICON, vscreen().y > 0xdc,
		func(id: int) -> String: return _txt(id))


func _status_id() -> int:
	if outcome == 1:
		return LevelStats.LANG_COMPLETED
	if outcome == 2:
		return LevelStats.LANG_FAILED
	return LevelStats.LANG_ON_GOING


# Every string the results screen draws and where, in draw order:
# [[kind, text, Vector2i]] with kind "text", plus {"box": Rect2i} for the
# panel and ["icon", name, Rect2i] for the knowledge boxes. FUN_004937f0.
func results_items() -> Array:
	var out: Array = []
	if stats == null:
		return out
	var f := font(results_font())
	var lay := layout()
	var v := view_rect()
	var x0 := v.position.x + half(v.size.x - int(lay["box_w"]))
	var y0 := v.position.y + half(v.size.y - int(lay["box_h"]))
	out.append(["box", "", Rect2i(x0, y0, int(lay["box_w"]), int(lay["box_h"]))])
	var tl := x0 + int(lay["inset_x"])
	var tw := int(lay["text_w"])
	var step := int(lay["step"])
	var y := y0 + int(lay["top_pad"]) + int(lay["inset_y"])
	var title := LevelStats.level_title(level, func(id: int) -> String: return _txt(id))
	out.append(["text", title, Vector2i(tl + half(tw - str_w(f, title)), y)])
	y += step
	var pl := "%s %d." % [_txt(LevelStats.LANG_PLAYER), me + 1]
	out.append(["text", pl, Vector2i(tl + half(tw - str_w(f, pl)), y)])
	y += step
	var st := "%s: %s" % [_txt(LevelStats.LANG_LEVEL_STATUS), _txt(_status_id())]
	var stx := tl + half(tw - str_w(f, st))
	# 0x493b0b: while the game is over the status WORD blinks on [0x87ff23],
	# in antiphase with the caption — the x stays the full string's.
	if outcome != 0 and LevelStats.blink(turns, 6):
		st = "%s:" % _txt(LevelStats.LANG_LEVEL_STATUS)
	out.append(["text", st, Vector2i(stx, y)])
	var lx := tl + int(lay["label_x"])
	var vx := tl + int(lay["value_x"])
	y += step + step / 2
	out.append(["text", _txt(LevelStats.LANG_TIME_TAKEN), Vector2i(lx, y)])
	var ms: int = stats.elapsed_ms(int(now_ms.call()) if now_ms.is_valid() else 0)
	out.append(["text", LevelStats.time_text(ms), Vector2i(vx, y)])
	y += step
	var colon := ": "
	var field_w := str_w(f, ": 22:22:22")                 # 0x599f7c
	var num_x := vx + str_w(f, colon)
	for r in LevelStats.ROWS:
		if int(r[2]) != 0:
			y += int(lay["gap"])
		out.append(["text", _txt(int(r[0])), Vector2i(lx, y)])
		out.append(["text", colon, Vector2i(vx, y)])
		var n := "%d" % stats.get_stat(me, int(r[1]))
		out.append(["text", n, Vector2i(num_x + half(field_w - str_w(f, n)), y)])
		y += step
	# The knowledge boxes (0x493f4d..0x4941a7).
	var count: int = stats.box_count
	if count > 0:
		# Squeezed by the ALL-discoveries count (0x96eacf), not by the boxes
		# drawn (0x523fa0 / popTB 0x493f89): sim/LevelStats.gd.
		var istep := LevelStats.box_step(int(lay["icon_gap"]), ICON.x,
			tw - TILE.x * 2, stats.all_count)
		var iy := y + int(lay["icon_pad"])
		var got: Array = stats.raided_icons(me)
		for k in range(count):
			var name := "results_unknown"
			if k < got.size():
				var g: Array = got[k]
				name = String((SPELL_ICON if g[0] == "spell" else BUILDING_ICON).get(int(g[1]), "results_unknown"))
			out.append(["icon", name, Rect2i(lx + k * istep, iy, ICON.x, ICON.y)])
	# "Press Space Bar" under the panel, on [0x87ff21] (0x4941b8).
	if outcome != 0 and LevelStats.blink(turns, 4):
		var ps := _txt(LevelStats.LANG_PRESS_SPACE)
		var py := y0 + int(lay["box_h"]) + _trunc4(step)
		if vscreen().y < py:
			py = vscreen().y - step - 2
		out.append(["text", ps, Vector2i(x0 + half(int(lay["box_w"]) - str_w(f, ps)), py)])
	return out


static func _trunc4(v: int) -> int:
	return -((-v) >> 2) if v < 0 else v >> 2


func _draw() -> void:
	if state == NONE:
		return
	var s := maxf(design_scale, 0.01)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2(s, s))
	if state == CAPTION:
		if caption_visible():
			var f := font(caption_font())
			for l in caption_lines():
				_draw_string(f, String(l[0]), Vector2(l[1]))
	elif state == RESULTS:
		var f := font(results_font())
		for it in results_items():
			match String(it[0]):
				"box":
					var r: Rect2i = it[2]
					_draw_tiles(r.position, r.size.x / TILE.x, r.size.y / TILE.y)
				"text":
					_draw_string(f, String(it[1]), Vector2(it[2]))
				"icon":
					_draw_icon(String(it[1]), it[2])
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


# FUN_004936b0 — the message box's tiler, flag 8 (the ghost blend).
func _draw_tiles(at: Vector2i, cols: int, rows: int) -> void:
	var tint := Color(1, 1, 1, BOX_ALPHA)
	for row in range(rows):
		for col in range(cols):
			var id := 0x5b6 + (row & 1) + 2 * (col & 1)
			var top := row == 0
			var bottom := row == rows - 1
			var left := col == 0
			var right := col == cols - 1
			if top and left:
				id = 0x5aa
			elif top and right:
				id = 0x5ab
			elif bottom and left:
				id = 0x5ac
			elif bottom and right:
				id = 0x5ad
			elif top:
				id = 0x5af - (col & 1)
			elif bottom:
				id = 0x5b1 - (col & 1)
			elif left:
				id = 0x5b3 - (row & 1)
			elif right:
				id = 0x5b5 - (row & 1)
			var t := _t("message_box_%d" % id)
			if t != null:
				draw_texture(t, Vector2(at.x + col * TILE.x, at.y + row * TILE.y), tint)


# One knowledge box: the rect FILLED in the named white [0x884c8c] under flag
# 8 (the 34% ghost), its OUTLINE in the named black [0x884c8d] under flag 4,
# then the icon centred (0x4940ae..0x494192).
func _draw_icon(name: String, r: Rect2i) -> void:
	draw_rect(Rect2(r), Color(1, 1, 1, BOX_ALPHA), true)
	draw_rect(Rect2(r.position.x + 0.5, r.position.y + 0.5, r.size.x - 1, r.size.y - 1),
		Color8(11, 15, 11), false, 1.0)
	var t := _t(name)
	if t != null:
		var sz := t.get_size()
		draw_texture(t, Vector2(r.position.x + half(r.size.x - int(sz.x)),
			r.position.y + half(r.size.y - int(sz.y))))
