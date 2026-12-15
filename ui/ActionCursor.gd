extends Node2D
#
# THE ACTION CURSOR — FUN_00524cf0 in mode 12 (followers selected). Decoded
# 2026-10-04: docs/engine/decodes/pointer_actions.md §4. The OS pointer stays
# the plain arrow; beside it the engine draws the number of selected
# followers and an animated glyph saying what a click will do — attack, enter,
# chop, pray, go to the Vault, or walk — chosen by Main._pointer_action (the
# chooser FUN_00437750, §2). A refused order freezes the glyph and lays the red
# circle-and-slash over it.
#
#   digit  "%d" of player[+0x931] at (mx + 15, my - 2)            0x5253a9
#   glyph  POINT0-0 anim(cmd) frame, its 44-px CELL's top-left at
#          (mx + digit_w + 12, my - 16) — digit_w + 12 is 0 with no digit
#   slash  hfx0-0 589 at (glyph_x + s8[+0x18], my - 16 + s8[+0x19]) 0x5251e3
#   clock  frame += 1 (or pingpong) every floor(FPS/12)+1 drawn frames: 10 Hz
#          at every cap the game ships (§4.3); one index shared by all glyphs
#
# Laid out in the engine's screen pixels, then scaled about the pointer by
# `ui_scale` — the same factor our UI layer applies to the panel (the engine
# itself blits 1:1 at 640x480; our whole UI follows the window instead, and a
# 1:1 cursor beside a scaled panel reads as a speck).
# THE DIGIT'S FONT AND COLOUR, DECODED 2026-10-23 (docs/formats/spell-cursors.md,
# "The count digit's font and colour"). The western path selects font table
# slot [0x87cbd4] = 0x87cbd0 + 4*1, i.e. data/f00t1-0.dat (the file-load
# record at 0x5a3e90 names it), through the PLAIN font driver 0x591688
# (FUN_00516d30 at 0x52535e; inside the in-game scene [0x5da078] == 0 swaps it
# for 0x5da200). Neither driver's draw-char reads its colour argument:
# 0x527a00 calls the blit 0x52a7e0(x, y, glyph) with three arguments, and
# 0x516c80's scene path hands 0x47dc50 the constant 0xffffff (or [0x5da0e0]
# when the AL0 flag [0x5da074] & 8 is up; 0x524cd6 clears it just before the
# pointer runs). So whatever [0x98489c] holds, the digit is drawn in the
# font's OWN colours — cream to gold with a black rim, which is what the 1.02
# capture shows. popTB makes the same choice ([0x86516c], plain driver
# 0x56ebc8, 0x494a82). The WIDE path (language byte [0x89bc6a] 9..11,
# FUN_00493210) stores the named red [0x89c6f6] into [0x98489c] and draws
# through FUN_00451ba0, which DOES pass the colour on. Both draw at
# (mx + 15, my - 2), the glyph CELL's top-left (f00t1's "1" inks rows 8..20).
# The glyph shift `w` is measured BEFORE the font is selected (0x525193,
# FUN_0049a630 in whatever font is current), so it is the previous drawer's
# font. DECODED (spell-cursors.md, "The glyph shift's font"): in the in-game
# scene FUN_00522570 the last font select ahead of the pointer call (0x5227ac)
# is (1) the tooltip bar FUN_0044a2f0 (0x52275f) whenever it has text — font 3
# above 600 lines, else 4 (0x44a36e..0x44a3b2); else (2) the side panel's last
# COUNT paint in the window manager FUN_0044ac00 (0x522755), which runs every
# frame the panel is up and selects a count font even for a zero count: the
# population gauge (0x4a093a) on the Spells and Buildings tabs, the People
# tab's "currently selected" cell (0x4a036e) on the People tab — font
# (n >= 100 or W < 640 or H < 480 ? 6 : 4), + 1 under the Commandee toggle.
# So with the bar empty the shift is measured in font 4 even above 600 lines.
# After the bar, two more drawers select ahead of the pointer: the WON / LOST
# caption FUN_005239f0 (0x523a85, font 3, while its blink byte is set) and the
# rolling-demo caption FUN_004b4260 (0x4b42b8, font 3); the network overlay
# FUN_00415a90 selects only in a network game (`[0x599c38]`). (3) Panel hidden
# ([0x89c661] & 4 skips the window manager) and nothing above selecting: the
# font is the PREVIOUS frame's last select (DECODED 2026-11-05) — the last of
# the drawers after the pointer that selected (results, Armageddon caption,
# message bar, message box, script timer; MessageLayer.post_pointer_fonts),
# else the cursor's own f00t1 at 0x52534c, which runs on every frame that
# measures. frame_fonts() runs that sequence; Main keeps the carry. The
# 640x480 capture's glyph position agrees with font 4.

const PanelChrome = preload("res://ui/PanelChrome.gd")
const OsPointer = preload("res://ui/OsPointer.gd")
const CursorHd = preload("res://ui/CursorHd.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
# One input turn = the 83 ms main-loop deadline (GlobeMesh.GAME_MS_PER_TURN).
const TURN_S := float(GlobeMesh.GAME_MS_PER_TURN) / 1000.0
const COMMANDS_PATH := "res://gamedata/commands.json"
const UI_JSON := "res://gamedata/ui.json"
const ICON_DIR := "res://gamedata/ui_icons/"
const DrawClock = preload("res://sim/DrawClock.gd")
const DIGIT_FONT := 1          # f00t1, [0x87cbd4] (0x525347)
const DIGIT_WIDTH_FONT := 4    # the bar's (0x44a386) and gauge's (0x4a090c) font at 640x480
const DIGIT_DX := 15
const DIGIT_DY := -2
const DIGIT_PAD := 12
const WIDE_LANG_MIN := 9
const WIDE_LANG_MAX := 11
const WIDE_DIGIT_COLOUR := Color8(255, 37, 0)   # the named red, pal0-0 (255,37,0)
const GLYPH_DY := -16

static var _cmds: Array = []
static var _anims: Array = []
static var _trim := {}
static var _icons := {}
static var _loaded := false
static var _slash: Texture2D = null

# THE ARMED-SPELL CURSOR (mode 13, FUN_00524cf0 0x00525049;
# docs/formats/spell-cursors.md): the spell's gold POINT0-0 glyph at
# (mx, my - 16); when the cast would be refused, the red slash at
# (mx + rec[+0x3c], my + rec[+0x3d] - 16); when refused because it is OUT OF
# RANGE, also the walking figure (POINT0-0 80..83) at (mx + 31, my - 16). The
# glyph neither animates nor tints. Set `spell_glyph` > 0 to draw this mode
# instead of the action cursor.
var spell_glyph := 0                   # spells.json `icon` (+0x0c)
# OURS (Ascension's custom spells, sim/CustomSpells.gd): a glyph texture drawn
# exactly where an engine spell's is, with the same slash and walker. Non-null
# selects mode 13 like `spell_glyph` > 0 does.
var custom_glyph: Texture2D = null
var spell_glyph_name := ""             # its ui_icons/ file name
var spell_refuse := Vector2i.ZERO      # +0x3c / +0x3d
var out_of_range := false
const RANGE_WALKER := 80               # anim 0: POINT0-0 80..83
const RANGE_WALKER_FRAMES := 4
const RANGE_WALKER_DX := 31

var cmd := 0                           # command type; 0 = draw nothing
var alt := false                       # wood pile / boat: anim + 1 (§4.1)
var refused := false
var count := 0                         # selected followers, player[+0x931]
var width_font := DIGIT_WIDTH_FONT     # the font current at 0x525193 (see above)
var language := 0                      # [0x89bc6a]; 0 = English, the only shipped text
var at := Vector2(-1, -1)              # harness override of the mouse position
var ui_scale := 1.0
# OURS (Settings.cursor_art "upscaled", ui/CursorHd.gd): draw every POINT0-0
# glyph and the refused slash from the 4x AI-upscaled art, at the same size and
# place. Main sets it each frame from the live setting.
var hd := false
# HARNESS ONLY (--action-cursor x,y): a screenshot cannot contain the OS
# pointer, so Main hands over the POINT0-0 frame it just installed and we draw
# it where the pointer would be, hotspot on the point (ui/OsPointer.gd).
var os_frame := 0
var _frame := 0
var _dir := 1
var _acc := 0.0
var _last_it := 0                   # [0xd05310]: the iteration the glyph last stepped on


static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	if FileAccess.file_exists(COMMANDS_PATH):
		var d = JSON.parse_string(FileAccess.get_file_as_string(COMMANDS_PATH))
		if d is Dictionary:
			_cmds = d.get("commands", [])
			_anims = d.get("cursor_anims", [])
	if FileAccess.file_exists(UI_JSON):
		var u = JSON.parse_string(FileAccess.get_file_as_string(UI_JSON))
		if u is Dictionary:
			_trim = u.get("trim_offset", {})


# MODE 7, BUILDING PLACEMENT (FUN_00524cf0's arm 0x524dc4; pointer-and-markers.md
# "The cursor"). The glyph is the building type record's `+0x10` word
# (`0x5a7238 + 76*subtype`, the subtype from the action table 0x5a8858), a
# POINT0-0 record (58..66), drawn by the shared tail 0x5250f0 at (mx, my - 16).
# REFUSED = `[0x89c663] & 0x20` — dword `[0x89c661] & 0x200000`, the placement
# preview's verdict this frame (cleared at 0x4b8f6d, set by FUN_004b9190 mode 0
# or the Guard Post arm's FUN_004b98f0) — OR the pointer is off the map
# (`[0x87cabc] & 1` clear, 0x524dee); then hfx0-0 589 at (+0xd, +0xb - 16)
# (`[esp+0x24] = 0xd`, `[esp+0x10] = 0xb`, 0x524dff / 0x524e07).
const PLACE_REFUSE := Vector2i(0xd, 0xb)
const BUILD_GLYPH_NAMES := {58: "build_hut", 59: "build_guardtower",
	60: "build_warrior", 61: "build_firewarrior", 62: "build_temple",
	63: "build_spy", 64: "build_boathouse", 65: "build_balloonhut",
	66: "build_guardpost"}


static func placement_cursor(glyph: int, over_world: bool, preview_refused: bool) -> Dictionary:
	return {"glyph": glyph, "glyph_name": String(BUILD_GLYPH_NAMES.get(glyph, "")),
		"refuse": PLACE_REFUSE, "refused": preview_refused or not over_world,
		"out_of_range": false}


static func command(t: int) -> Dictionary:
	_load()
	return _cmds[t] if t >= 0 and t < _cmds.size() else {}


static func anim_of(t: int, use_alt: bool) -> Dictionary:
	var c := command(t)
	if c.is_empty():
		return {}
	var a := int(c.get("anim", 0)) + (1 if use_alt else 0)
	return _anims[a] if a >= 0 and a < _anims.size() else {}


static func _icon(id: int, name := "") -> Texture2D:
	if _icons.has(id):
		return _icons[id]
	var t: Texture2D = null
	var path := ICON_DIR + ("%s.png" % name if name != "" else "icon_%03d.png" % id)
	if FileAccess.file_exists(path):
		var img := Image.load_from_file(path)
		if img != null:
			t = ImageTexture.create_from_image(img)
	_icons[id] = t
	return t


func _init() -> void:
	_load()


func _process(delta: float) -> void:
	if spell_glyph > 0 or custom_glyph != null:
		# The walker's frame is `[0x89d184] % 4`, the INPUT-turn counter, once
		# per 83 ms deadline (0x43e871) — it does NOT scale with game speed.
		_acc += delta
		while _acc >= TURN_S:
			_acc -= TURN_S
			_frame = (_frame + 1) % RANGE_WALKER_FRAMES
		queue_redraw()
		return
	if cmd <= 0:
		return
	var a := anim_of(cmd, alt)
	var n := int(a.get("count", 1))
	if _frame >= n:                    # out of range for this glyph: restart
		_frame = 0
		_dir = 1
	# The glyph steps off the ITERATION counter against the MEASURED fps
	# (pointer_actions.md §4.3, brief B6): every fps/12 + 1 drawn frames.
	if not refused and DrawClock.glyph_step_due(DrawClock.iterations, _last_it, DrawClock.fps()):
		_last_it = DrawClock.iterations
		if bool(a.get("pingpong", false)):
			_frame += _dir
			if _dir > 0 and _frame >= n:
				_frame -= 2
				_dir = -1
			elif _dir <= 0 and _frame < 0:
				_frame += 2
				_dir = 1
		else:
			_frame = (_frame + 1) % maxi(n, 1)
	queue_redraw()


# FUN_00493210: the wide-font languages.
static func wide_language(lang: int) -> bool:
	return lang >= WIDE_LANG_MIN and lang <= WIDE_LANG_MAX


# The digit's tint: the named red on the wide path; on the western path the
# draw-char ignores the colour argument, so the digit keeps the font's own
# colours — untinted (DECODED 2026-10-23, the header above).
static func digit_tint(lang: int) -> Color:
	return WIDE_DIGIT_COLOUR if wide_language(lang) else Color.WHITE


# The font current at 0x525193 (the header above): the tooltip bar's when it
# selects one this frame, else the panel's last count paint
# (SidePanel.last_count_font), else (panel hidden) `carry`, the previous
# frame's last select.
static func width_font_for(tip_selects: bool, tip_font: int, panel_up: bool,
		panel_font: int, carry := DIGIT_FONT) -> int:
	if tip_selects:
		return tip_font
	if panel_up:
		return panel_font
	return carry


# One frame's font selects around the pointer (FUN_00522570). `pre` are the
# selects ahead of the pointer in scene order, `post` those after it (-1 = the
# drawer did not select), `prev_last` the previous frame's last select and
# `digit` whether the pointer draws the count digit (its measure 0x525193 and
# its own select 0x52534c are behind the same two tests, 0x525152 / 0x52532a).
# Returns (the font current at the measure, this frame's last select).
static func frame_fonts(pre: Array, prev_last: int, digit: bool, post: Array) -> Vector2i:
	var cur := prev_last
	for f in pre:
		if int(f) >= 0:
			cur = int(f)
	var at_measure := cur
	if digit:
		cur = DIGIT_FONT
	for f in post:
		if int(f) >= 0:
			cur = int(f)
	return Vector2i(at_measure, cur)


func _text_width(font: Dictionary, s: String) -> int:
	var w := 0
	var rects: Dictionary = font.get("rects", {})
	for ch in s:
		var r = rects.get(ch.unicode_at(0) - 32, null)
		if r != null:
			w += int(r[2])
	return w


# One HD sprite: `id` is a POINT0-0 frame (or CursorHd.REFUSED), `pos` where the
# ORIGINAL frame's top-left goes, in engine pixels from the pointer `origin`.
# The art is resized to its exact final pixel size, so it is drawn at identity
# scale; the scaled transform the callers use is restored afterwards. False
# when there is no HD file (the caller draws the original).
func _blit_hd(id: int, pos: Vector2, origin: Vector2) -> bool:
	if not hd or not CursorHd.has_frame(id):
		return false
	var tex := CursorHd.texture_at(id, ui_scale)
	if tex == null:
		return false
	draw_set_transform(origin + (pos * ui_scale).round(), 0.0, Vector2.ONE)
	draw_texture(tex, Vector2.ZERO)
	draw_set_transform(origin, 0.0, Vector2(ui_scale, ui_scale))
	return true


func _draw_spell(m: Vector2) -> void:
	draw_set_transform(Vector2(floorf(m.x), floorf(m.y)), 0.0,
		Vector2(ui_scale, ui_scale))
	if custom_glyph != null:
		draw_texture(custom_glyph, Vector2(0, GLYPH_DY))
	else:
		var org := Vector2(floorf(m.x), floorf(m.y))
		if not _blit_hd(spell_glyph, Vector2(0, GLYPH_DY), org):
			var g := _icon(spell_glyph, spell_glyph_name)
			if g != null:
				var off: Array = _trim.get(str(spell_glyph), [0, 0])
				draw_texture(g, Vector2(int(off[0]), GLYPH_DY + int(off[1])))
	var org2 := Vector2(floorf(m.x), floorf(m.y))
	if refused:
		if not _blit_hd(CursorHd.REFUSED, Vector2(spell_refuse.x, spell_refuse.y + GLYPH_DY), org2):
			if _slash == null:
				_slash = PanelChrome.texture("cursor_refused")
			if _slash != null:
				draw_texture(_slash, Vector2(spell_refuse.x, spell_refuse.y + GLYPH_DY))
		if out_of_range:
			var wid := RANGE_WALKER + (_frame % RANGE_WALKER_FRAMES)
			var w := _icon(wid)
			if _blit_hd(wid, Vector2(RANGE_WALKER_DX, GLYPH_DY), org2):
				pass
			elif w != null:
				var wo: Array = _trim.get(str(wid), [0, 0])
				draw_texture(w, Vector2(RANGE_WALKER_DX + int(wo[0]),
					GLYPH_DY + int(wo[1])))


func _draw_os_pointer(m: Vector2) -> void:
	var tex: Texture2D = OsPointer.frame_texture(os_frame)
	if tex == null:
		return
	var s := OsPointer.scale_for(ui_scale)
	if hd and CursorHd.has_frame(os_frame):
		var ht := CursorHd.texture_at(os_frame, s)
		if ht != null:
			draw_set_transform(Vector2(floorf(m.x), floorf(m.y)) - (OsPointer.hotspot() * s).round(),
				0.0, Vector2.ONE)
			draw_texture(ht, Vector2.ZERO)
			draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
			return
	draw_set_transform(Vector2(floorf(m.x), floorf(m.y)), 0.0, Vector2(s, s))
	draw_texture(tex, -OsPointer.hotspot())
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


func _draw() -> void:
	var m := at if at.x >= 0.0 else get_viewport().get_mouse_position()
	if os_frame > 0 and at.x >= 0.0:
		_draw_os_pointer(m)
	if spell_glyph > 0 or custom_glyph != null:
		_draw_spell(m)
		return
	if cmd <= 0:
		return
	# Offsets below are relative to the pointer, in engine pixels.
	draw_set_transform(Vector2(floorf(m.x), floorf(m.y)), 0.0,
		Vector2(ui_scale, ui_scale))
	var x := 0
	var y := 0
	var w := 0
	var txt := str(count) if count > 0 else ""
	if txt != "":
		w = _text_width(PanelChrome.bitmap_font(width_font), txt) + DIGIT_PAD
	# Engine order (FUN_00524cf0): glyph 0x5251d0, slash, THEN the digit
	# (0x525399 / 0x5253ce), so the digit lies over both; a missing glyph
	# (esi == 0, 0x5251a6) skips to the digit rather than past it.
	var a := anim_of(cmd, alt)
	if not a.is_empty():
		var sid := int(a.get("first", 80)) + clampi(_frame, 0, int(a.get("count", 1)) - 1)
		var org := Vector2(floorf(m.x), floorf(m.y))
		var g := _icon(sid)
		if _blit_hd(sid, Vector2(x + w, y + GLYPH_DY), org):
			pass
		elif g != null:
			var off: Array = _trim.get(str(sid), [0, 0])
			draw_texture(g, Vector2(x + w + int(off[0]), y + GLYPH_DY + int(off[1])))
		if refused:
			var so: Array = command(cmd).get("slash", [0, 0])
			if not _blit_hd(CursorHd.REFUSED, Vector2(x + w + int(so[0]), y + GLYPH_DY + int(so[1])), org):
				if _slash == null:
					_slash = PanelChrome.texture("cursor_refused")
				var slash := _slash
				if slash != null:
					draw_texture(slash, Vector2(x + w + int(so[0]), y + GLYPH_DY + int(so[1])))
	if txt != "":
		var font := PanelChrome.bitmap_font(DIGIT_FONT)
		if not font.is_empty():
			var tex: Texture2D = font["texture"]
			var rects: Dictionary = font["rects"]
			var cx := x + DIGIT_DX
			for ch in txt:
				var r = rects.get(ch.unicode_at(0) - 32, null)
				if r == null:
					continue
				draw_texture_rect_region(tex, Rect2(cx, y + DIGIT_DY, r[2], r[3]),
					Rect2(r[0], r[1], r[2], r[3]), digit_tint(language))
				cx += int(r[2])
