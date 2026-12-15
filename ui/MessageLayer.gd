extends Control
#
# The in-game MESSAGE layer: the icon column, the modal message box, the
# "Flyby mode" caption and the tooltip bar. The logic is sim/Messages.gd; this
# draws it and turns clicks into its calls. Decode: docs/engine/messages.md.
#
# EVERYTHING IS DRAWN IN THE ENGINE'S OWN PIXELS, on a virtual screen
# `design_scale` times smaller than the real one, then scaled up by
# `design_scale` (nearest). With the faithful preset that is 1:1 — exactly
# the original, where the box, the font and the tiles are blitted at art scale
# and only the box's SIZE follows the resolution. By default it is the UI's
# own factor (Main._popup_scale), so the box holds its proportion across 720p,
# 1080p and 1440p instead of shrinking to a 19-px font on a 4K screen.
#
# The view the box centres on is the screen minus the side panel — the
# engine's 3D view rect (FUN_00417270: x = panel width, w = screen - panel).

const MenuStyle = preload("res://ui/MenuStyle.gd")   # D3D_GHOST_ALPHA
const Messages = preload("res://sim/Messages.gd")
const DrawClock = preload("res://sim/DrawClock.gd")
const PanelChrome = preload("res://ui/PanelChrome.gd")
const MinimapPaint = preload("res://ui/MinimapPaint.gd")
const PauseMenuScript = preload("res://ui/PauseMenu.gd")
const TurnClockScript = preload("res://sim/TurnClock.gd")

var msgs: Messages = null
var design_scale := 1.0               # real px per engine px; Main sets it
var panel_px := 0.0                   # the side panel's width in REAL px
# [0x89c661] & 4, "side panel hidden": the pause menu sets it on open. The draw
# loop (FUN_00522570, 0x522747) then skips FUN_00431110, the ICON COLUMN, so no
# message icon shows (and none can be clicked) under the menu. Main sets it.
var icons_hidden := false

var _tex := {}                        # chrome name -> Texture2D
var _ns_cache := {}                   # "prefix:WxH[:c]" -> ImageTexture
var _frames := 0                      # the engine's drawn-frame counter 0x897981
var _pointer := Vector2.ZERO          # in ENGINE px
var _lmb_down := false
var _box_layout := {}

# The tooltip bar (FUN_0044a2f0). One line of state, like the engine's.
var tip_text := ""
var tip_error := false                # [0x68c6bf]: red fill instead of orange
var tip_anchor := Vector2(-1, -1)     # ENGINE px; < 0 = follow the pointer
# Tip record flag 2 ([0x68c6c0] & 2, 0x44a8f4): the box is centred on the
# anchor's x (x - w/2); the flyby's thing tips set it (type 6 = 4 | 2).
var tip_centred := false
var tip_frames := 0                   # frames left for an error tip
var tip_hold := 0                     # tip frames left for a HELD help tip (the flyby's)
# The message line (FUN_00523200's second branch, the one "Paused" and "Flyby
# Cancelled" use): bottom-right, 2 px in, shown while the caption is not.
var message_line := ""
var _line_frames := 0
var _hover_key = null                 # what the help tip is about
var _hover_frames := 0
var tips_enabled := true              # [0x684218] <- bulk option bit 0x800
# The Options menu's "Tooltips : <Scrolling>" (bit 0x40000 of 0x895da8):
# a one-line ticker instead of the wrapped box (Messages.scrolling_text).
var tips_scrolling := false
var _ticker := {"scroll": 0, "hold": 0, "last": 0}   # [0x68c6b7], [0x68c6b3], [0x684200]
var _ticker_text := ""
var pointer_override := Vector2(-1, -1)   # verification: a pinned pointer (real px)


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


# The virtual screen, in engine pixels.
func vscreen() -> Vector2i:
	if not is_inside_tree():
		return Vector2i(640, 360)     # off-tree (unit tests): a fixed 720p-at-2x frame
	var s := get_viewport_rect().size / maxf(design_scale, 0.01)
	return Vector2i(int(s.x), int(s.y))


func view_rect() -> Rect2i:
	var vs := vscreen()
	var pw := int(panel_px / maxf(design_scale, 0.01))
	return Rect2i(pw, 0, vs.x - pw, vs.y)


# Which bitmap font the box uses: font 3 at 640x480 and up, 4 below
# (FUN_0042bde0 @0x42bdf1: `w*h < 0x4b000` -> index 4).
func box_font_index() -> int:
	var vs := vscreen()
	return 4 if vs.x * vs.y < 0x4b000 else 3


# ...and the tooltip bar's: font 3 above 600 lines, 4 otherwise (0x0044a36e).
func tip_font_index() -> int:
	return 3 if vscreen().y > 600 else 4


# Does the tooltip bar FUN_0044a2f0 select its font this frame? Only past its
# gates (0x44a314..0x44a355): tips on [0x684218], the results screen down
# ([0x89c669] & 0x20), and text in the bar ([0x68b6a1] != 0).
func tip_selects_font() -> bool:
	return tips_enabled and not results_up and tip_text != ""


# The fonts this layer's drawers select AFTER the pointer (FUN_00522570
# 0x52281f..0x522af3), in the scene's order; -1 where a drawer does not
# select this frame (spell-cursors.md "The panel hidden"). Each select sits
# behind the drawer's own gate:
#   Armageddon caption 0x522858, only while the blink byte [0x897988] is set:
#     [0x8928dd] = 3;
#   the message bar FUN_00523200 0x5232ff / 0x52349b: not under a rolling
#     demo ([0x98f746] & 4), and only with a line or the flyby caption to draw:
#     [0x8928d4] = the box font;
#   the message box FUN_00525650 0x525967 (and its layout FUN_004afb00):
#     while it is open, [0x8928de] = the box font;
#   the script timer FUN_004a5d70 0x4a5dd0: while it is shown, font 3.
# (The results screen's select, FUN_00523fa0, comes first; LevelEnd has it.)
func post_pointer_fonts() -> Array:
	var bits := 0
	if msgs != null and not arma_wipe:       # Armageddon wipes both bits first
		bits = (1 if message_line != "" else 0) | (2 if msgs.game_paused or key_paused else 0)
	var cap := msgs != null and msgs.caption_on()
	return [ARMA_CAPTION_FONT if arma_caption_on(arma_wipe, input_turns) else -1,
		box_font_index() if bar_selects(rolling_demo, bits, 2, cap) else -1,
		box_font_index() if msgs != null and box_selects(msgs.box_state) else -1,
		TIMER_FONT if timer_visible() else -1]


# FUN_00523200's path to its select (0x523214..0x5232ff; oracle font_selects):
# nothing under a rolling demo; the flyby caption branch when its pause reason
# is up and line bit 0 is clear; else line bit 0, whose timer word is
# decremented FIRST (0x523263) and ends the line at <= 0 with no select that
# frame; else bit 1 (the "Paused" line). `timer` is [0x8922ec] before this
# frame's decrement (ours passes 2 for a live line).
static func bar_selects(demo: bool, bits: int, timer: int, caption: bool) -> bool:
	if demo:
		return false
	if caption and (bits & 1) == 0:
		return true
	if bits & 1:
		return timer - 1 > 0
	return (bits & 2) != 0


# FUN_00525650 selects [0x8928de] in every box state but growing (3) and
# shrinking (4) (0x525668..0x525949; oracle font_selects).
static func box_selects(state: int) -> bool:
	return state != Messages.BOX_CLOSED and state != Messages.BOX_OPENING \
		and state != Messages.BOX_CLOSING


# ...and the one it draws BEFORE the pointer, after the tooltip bar: the
# rolling-demo caption FUN_004b4260 (0x4b4275 blink gate, 0x4b42b8), font 3.
func demo_caption_font() -> int:
	return ARMA_CAPTION_FONT if demo_caption_on(rolling_demo, input_turns) else -1


func font_metrics(index: int) -> Dictionary:
	var f := PanelChrome.bitmap_font(index)
	if f.is_empty():
		return {}
	var rects: Dictionary = f["rects"]
	var a: Array = rects.get(33, [0, 0, 8, 10])          # 'A'
	return {
		"font": f,
		"a_w": int(a[2]), "a_h": int(a[3]),
		"width": func(s: String) -> int:
			var w := 0
			for i in range(s.length()):
				var r = rects.get(s.unicode_at(i) - 32, null)
				if r != null:
					w += int(r[2])
			return w,
	}


# The pointer in REAL pixels (pinned by --msg-pointer in a screenshot).
func pointer_px() -> Vector2:
	if pointer_override.x >= 0.0:
		return pointer_override
	return get_viewport().get_mouse_position()


# Step the engine's per-frame routine at its own frame rate. Returns the
# actions Messages asked for (see Messages.frame).
func tick(delta: float) -> Array:
	var out: Array = []
	if msgs == null:
		return out
	_pointer = pointer_px() / maxf(design_scale, 0.01)
	# One message frame per main-loop ITERATION (DrawClock.iter_steps, which runs
	# paused too - the level-end blinks keep blinking over the results). It
	# stood on a 40 Hz wall accumulator until clocks.md §3 (brief B6).
	var n := 0
	while n < DrawClock.iter_steps:
		n += 1
		_frames += 1
		out.append(msgs.frame(vscreen(), Vector2(-1.0e6, -1.0e6) if icons_hidden else _pointer))
		_tip_frame()
	if n > 0:
		queue_redraw()
	return out


# --- the tooltip bar --------------------------------------------------------
# A red ERROR line (FUN_0044d7f0: a kind-1 hint) for FPS*3 frames — three
# seconds — at a point on screen, or the pointer when `at` is negative.
# A HELP-coloured tip held for `secs` seconds at a point on screen, whatever the
# pointer does — the flyby's tooltip channel (FUN_0044d7f0 mode 6, anchored to
# the thing it names). Re-posting the same text just moves/extends it.
func show_held_tip(lang_text: String, at: Vector2, secs: float, centred := false) -> void:
	tip_text = lang_text
	tip_error = false
	tip_centred = centred
	tip_anchor = at / maxf(design_scale, 0.01) if at.x >= 0.0 else Vector2(-1, -1)
	tip_hold = maxi(1, int(round(secs * Messages.FRAME_HZ)))
	_hover_key = null
	queue_redraw()


func clear_held_tip() -> void:
	if tip_hold > 0:
		tip_hold = 0
		tip_text = ""
		queue_redraw()


# FUN_0047aa20(text, 0x20): the message line, for `secs` seconds.
func show_message_line(text: String, secs: float) -> void:
	message_line = text
	_line_frames = maxi(1, int(round(secs * Messages.FRAME_HZ)))
	queue_redraw()


static func error_tip_frames(fps: int) -> int:
	return fps * 3


func show_error_tip(lang_text: String, at := Vector2(-1, -1)) -> void:
	tip_text = lang_text
	tip_error = true
	tip_centred = false
	tip_anchor = at / maxf(design_scale, 0.01) if at.x >= 0.0 else Vector2(-1, -1)
	# FUN_0044d7f0(kind, cell, fps * 3): `fps` is the MEASURED rate [0x5ca850]
	# (DrawClock.fps), so the tip lasts three seconds of wall time at any frame
	# rate. The count is the word [0x68c6bd], decremented once per main-loop
	# iteration by FUN_0044db60 (0x44db72), which the input poll FUN_004aa4e0
	# calls every iteration, locked (0x4aa6f2) or not (0x4aa572).
	tip_frames = error_tip_frames(DrawClock.fps())
	_hover_key = null
	queue_redraw()


# The HELP tip for whatever is under the pointer, every frame. It appears once
# the same thing has been hovered for FPS frames — one second
# (FUN_0044d0c0: `[0x5cae90] = max(fps, 12)`) — and follows the pointer.
func hover_tip(key, lang_text: String, cell_tip := false) -> void:
	if (tip_error and tip_frames > 0) or tip_hold > 0:
		return
	# [0x68c6c0] & 1 (set by a refused placement click, FUN_0049a060) is
	# consumed by the CELL tip FUN_0044d2a0 the next time it builds a tip for a
	# new cell (0x44d41a..0x44d45a) — dropped if that cell has no text, else
	# the tip shows AT ONCE ([0x68c6af] = delay + 1) with the error fill
	# ([0x68c6bf] = 1). With help tips off ([0x684218] == 0) it waits.
	# A "new cell" is the engine's kind + cell compare (0x44d2cb..0x44d2da),
	# remembered even for a cell with no text; any other tip changes the kind.
	var new_cell: bool = cell_tip and key != _cell_key and tips_enabled
	if tips_enabled:
		_cell_key = key if cell_tip else null
	if new_cell and refused_next:
		refused_next = false
		if key != null and lang_text != "":
			_hover_key = key
			_hover_frames = int(Messages.FRAME_HZ) + 1
			tip_text = lang_text
			_pending_tip = lang_text
			tip_anchor = Vector2(-1, -1)
			hover_red = true
			return
	if key == null or lang_text == "" or not tips_enabled:
		_hover_key = null
		_hover_frames = 0
		hover_red = false
		if not tip_error:
			tip_text = ""
		return
	if key != _hover_key:
		_hover_key = key
		_hover_frames = 0
		tip_text = ""
		tip_error = false
		hover_red = false              # 0x44d347: a new tip starts with [0x68c6bf] = 0
		_pending_tip = lang_text
		return
	_pending_tip = lang_text


var refused_next := false            # [0x68c6c0] & 1
var _cell_key = null                 # [0x68c6a1] kind 2 + word [0x68c6a5]
var hover_red := false               # [0x68c6bf] on a hover (cell) tip


var _pending_tip := ""


func _tip_frame() -> void:
	if _line_frames > 0:
		_line_frames -= 1
		if _line_frames == 0:
			message_line = ""
	if tip_hold > 0:
		tip_hold -= 1
		if tip_hold == 0:
			tip_text = ""
		_ticker_frame()
		return
	if tip_error:
		tip_frames -= 1
		if tip_frames <= 0:
			tip_error = false
			tip_text = ""
	elif _hover_key != null:
		_hover_frames += 1
		if _hover_frames > int(Messages.FRAME_HZ):
			tip_text = _pending_tip
			tip_anchor = Vector2(-1, -1)
	_ticker_frame()


# The scrolling tooltip's clock, one engine frame at a time. A new tip (or one
# shown after none) starts held at scroll 0 for 2*fps frames (0x44dbcc).
func _ticker_frame() -> void:
	if not tips_scrolling or tip_text == "":
		_ticker_text = ""
		return
	var fps := int(Messages.FRAME_HZ)
	if tip_text != _ticker_text:
		_ticker_text = tip_text
		_ticker = {"scroll": 0, "hold": fps * 2, "last": _frames}
	var fm := font_metrics(tip_font_index())
	if fm.is_empty():
		return
	var lay: Array = Messages.scrolling_text(tip_text)
	var t := String(lay[0])
	var box_w := int(fm.width.call(t.substr(0, int(lay[1]))))
	_ticker = Messages.scroll_step(_ticker, box_w, int(fm.width.call(t)), _frames, fps)


# --- input ------------------------------------------------------------------
# Returns {} when the event is not ours; otherwise {"consumed": true} plus any
# action from Messages (a camera move). A left/right RELEASE acts; the press is
# swallowed with it, like the info popup's.
func handle_input(event: InputEvent) -> Dictionary:
	if msgs == null or not (event is InputEventMouseButton):
		return {}
	var mb := event as InputEventMouseButton
	if mb.button_index != MOUSE_BUTTON_LEFT and mb.button_index != MOUSE_BUTTON_RIGHT:
		return {}
	var p := mb.position / maxf(design_scale, 0.01)
	if mb.button_index == MOUSE_BUTTON_LEFT:
		_lmb_down = mb.pressed
	var right := mb.button_index == MOUSE_BUTTON_RIGHT
	if msgs.box_state == Messages.BOX_OPEN and not _box_layout.is_empty():
		var rects: Array = _box_layout["buttons"]
		for k in range(rects.size()):
			var r: Rect2i = rects[k]
			# FUN_004af780's test is inclusive on all four sides.
			if p.x >= r.position.x and p.x <= r.end.x and p.y >= r.position.y \
					and p.y <= r.end.y:
				if not mb.pressed and not right:
					var res := msgs.press_button(int(msgs.box_buttons[k]))
					res["consumed"] = true
					queue_redraw()
					return res
				return {"consumed": true}
		# The box's own message icon counts as OK (0x004af7f9).
		if msgs.box_msg >= 0 and _icon_hit(msgs.box_msg, p):
			if not mb.pressed and not right:
				var res2 := msgs.press_button(Messages.BTN_OK)
				msgs.set_flag(msgs.box_msg, Messages.F_PRESSED)
				res2["consumed"] = true
				return res2
			return {"consumed": true}
	if msgs.is_box_up():
		# Modal: nothing under the box (or anywhere) reaches the world.
		return {"consumed": true}
	if icons_hidden:
		return {}                     # not drawn, so not there to click
	for i in msgs.order():
		if _icon_hit(i, p):
			if not mb.pressed:
				var res3 := msgs.click_icon(i, right, mb.shift_pressed)
				res3["consumed"] = true
				queue_redraw()
				return res3
			return {"consumed": true}
	return {}


func _icon_hit(i: int, p: Vector2) -> bool:
	var r := msgs.icon_rect(i, vscreen())
	return p.x >= r.position.x and p.x < r.end.x and p.y >= r.position.y \
		and p.y < r.end.y


# --- drawing ----------------------------------------------------------------
func _draw() -> void:
	if msgs == null:
		return
	var k := maxf(design_scale, 0.01)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2(k, k))
	if not icons_hidden:
		_draw_icons()
	# The in-game overlay's order (FUN_00522570, 0x5229ca..0x5229d4): the message
	# bar FUN_00523200 first, the box FUN_00525650 AFTER it. So the "Flyby mode"
	# caption and the "Paused" line sit UNDER the box and show through its
	# translucent tiles, as they do in the original (a 1.02 capture of level 2's
	# opening box shows "Paused" there).
	if arma_wipe:
		message_line = ""                     # 0x47aa80: the line's bit and timer go
		_line_frames = 0
	# 0x52283b: the frame epilogue's caption, before the message bar (0x5229ca).
	if arma_caption_on(arma_wipe, input_turns):
		_draw_arma_caption()
	if demo_caption_on(rolling_demo, input_turns):
		_draw_demo_caption()
	match bar_line(msgs.caption_on(), message_line != "", msgs.game_paused or key_paused,
			arma_wipe):
		"caption":
			_draw_caption()
		"line":
			_draw_message_line()
		"paused":
			_draw_message_text(_paused_text())
	_draw_box()
	_draw_tip()
	# Step 4 of the overlay (0x522af3): the script timer, after the box, on
	# top and unblended.
	_draw_script_timer()


# THE SCRIPT TIMER — FUN_004a5d70 (D3D), every drawn frame. DECODED
# (docs/engine/decodes/trainer_placeholder.md §6): drawn iff the results screen
# is NOT up (`[0x89c669] & 0x20`, popTB `[0x884c01] & 0x20`, set by action 0x5b
# / toggled by action 99 = 's') and the timer's SHOWN bit `[0x96a860] & 2` is
# set; the count is not tested (an expired timer reads 00:00). Text "%02d:%02d"
# (0x5cdb30) of m = count / TPS / 60, s = count / TPS - 60·m (`idiv` on a
# non-negative count, so truncation), in font slot `[0x87cbdc]` = f00t3 through
# the plain driver (the font's own colours), right-aligned at
# `x = screen width - (text width + width('0'))`, `y = max(0, height('0') >> 1)`.
var timer_flags := 0                  # [0x96a860]: 1 running, 2 shown
var timer_count := 0                  # [0x96a85c], in turns
var timer_tps := 12                   # byte [0x89d161]
var results_up := false               # [0x89c669] & 0x20
const TIMER_FONT := 3                 # [0x87cbdc] = 0x87cbd0 + 4·3: data/f00t3-0.dat


static func timer_text(count: int, tps: int) -> String:
	@warning_ignore("integer_division")
	var secs := count / maxi(tps, 1)
	@warning_ignore("integer_division")
	var m := secs / 60
	return "%02d:%02d" % [m, secs - 60 * m]


func timer_visible() -> bool:
	return timer_shown(results_up, timer_flags)


static func timer_shown(results: bool, flags: int) -> bool:
	return not results and (flags & 2) != 0


func _draw_script_timer() -> void:
	if not timer_visible():
		return
	var fm := font_metrics(TIMER_FONT)
	if fm.is_empty():
		return
	var rects: Dictionary = fm["font"]["rects"]
	var zero: Array = rects.get(0x30 - 32, [0, 0, 8, 10])
	var s := timer_text(timer_count, timer_tps)
	var tw: int = int(fm["width"].call(s))
	var x := vscreen().x - (tw + int(zero[2]))
	var y := maxi(0, int(zero[3]) >> 1)
	_draw_string(fm, s, Vector2(x, y))


# Under Armageddon (`[0x89d17c] & 2`) the frame epilogue of FUN_00522570 wipes
# both centre-bar texts EVERY drawn frame before the overlay draws
# (0x522824..0x522836): FUN_0047aa80 clears `[0x8922ee]` bit 0 (the message
# line FUN_0047aa20 sets) and zeroes its timer words 0x8922ec/f0/f2, and
# FUN_0047aaa0 clears bit 1 (the "Paused" line ops 5/10 of FUN_00479f00 set,
# 0x47a248) with its words 0x892395/97. The flyby caption is not in that
# word and survives. The same block then draws the "Armageddon" caption
# (_draw_arma_caption) while the blink byte `[0x897988]` is set.
# Main sets this from `_arma_mode` (docs/engine/decodes/armageddon.md 7.3).
var arma_wipe := false
# The P key's pause (command 5, docs/engine/decodes/pause_key.md): the same
# [0x8922ee] & 2 "Paused" line the box's command 10 sets. Main sets this.
var key_paused := false
var rolling_demo := false             # [0x98f746] & 4: a rolling-demo script is running (Main)
var input_turns := 0                  # [0x89d184], pushed by Main each frame


# THE ARMAGEDDON CAPTION (0x52283b..0x522905, docs/engine/decodes/armageddon.md
# §8.5): under the mode bit, while the main loop's blink byte [0x897988] =
# (input_turn / 3) & 1 is set — three 83 ms turns on, three off — language
# string 272 ([0x972fe8] = table 0x972ba8 + 4*272, "Armageddon") in font slot
# [0x8928dd], which FUN_0042bde0 sets to 3 at every resolution, through the
# plain sprite driver 0x591688 (the font's own colours), at x = 0,
# y = screen height - height('A') (0x527b40(0x41)), 1:1.
const STR_ARMAGEDDON := 272
const ARMA_CAPTION_FONT := 3
const ARMA_BLINK_K := 3


static func arma_caption_on(arma: bool, input_turn: int) -> bool:
	return arma and TurnClockScript.blink(input_turn, ARMA_BLINK_K)


static func arma_caption_pos(screen_h: int, a_h: int) -> Vector2i:
	return Vector2i(0, screen_h - a_h)


func _draw_arma_caption() -> void:
	var fm := font_metrics(ARMA_CAPTION_FONT)
	if fm.is_empty():
		return
	_draw_string(fm, msgs.text(STR_ARMAGEDDON), Vector2(arma_caption_pos(vscreen().y, int(fm.a_h))))



# THE ROLLING DEMO CAPTION (D3D FUN_004b4260, called from the in-game overlay
# FUN_00522570 after the pause banner and before the pointer; docs/engine/decodes/
# armageddon.md 8.5): while the replay mode word has bit 4 (`test [0x98f746],4`,
# 0x4b4266 - set for a rolling-demo script, menu-system.md) and the main loop's blink
# byte [0x897989] = (input_turn / 4) & 1 is set (four input turns on, four off),
# language string 334 ([0x9730e0], "Rolling Demo") in font slot [0x8928dd] (3),
# through the plain driver 0x591688, flush against the screen's RIGHT edge
# (x = [0x89c6cf] - text width, 0x4b42e2..0x4b42f2) and bottom (y = [0x89c6d1] -
# height('A'), 0x4b42fd..0x4b4315). 1:1.
const STR_ROLLING_DEMO := 334
const DEMO_BLINK_K := 4


static func demo_caption_on(demo: bool, input_turn: int) -> bool:
	return demo and TurnClockScript.blink(input_turn, DEMO_BLINK_K)


static func demo_caption_pos(screen_w: int, screen_h: int, text_w: int, a_h: int) -> Vector2i:
	return Vector2i(screen_w - text_w, screen_h - a_h)


func _draw_demo_caption() -> void:
	var fm := font_metrics(ARMA_CAPTION_FONT)
	if fm.is_empty():
		return
	var s := msgs.text(STR_ROLLING_DEMO)
	var vs := vscreen()
	var tw: int = int((fm["width"] as Callable).call(s))
	_draw_string(fm, s, Vector2(demo_caption_pos(int(vs.x), int(vs.y), tw, int(fm.a_h))))


#
# The bar's own choice (FUN_00523200, 0x523226..0x523282): the caption only
# while `[0x8922ee] & 1` is CLEAR (`test word [0x8922ee], cx` with cx = 1 at
# 0x52322f), so a posted message line beats it; then bit 0 (the line, its
# timer decremented here, 0x523263, and FUN_0047aa80 at zero), else bit 1.
static func bar_line(caption: bool, line: bool, paused: bool, arma: bool) -> String:
	if arma:
		line = false
		paused = false
	if line:
		return "line"
	if caption:
		return "caption"
	if paused:
		return "paused"
	return ""


# Each message as the icon column draws it (FUN_0049f9c0), in its order:
#   1. the panel-button nine-slice as its frame — pressed while its box is up
#      or it was clicked this frame, the small-panel set while hovered;
#   2. a message with a zoom target (flag 0x20): hfx 177, the folded corner,
#      top right (Messages.corner_pos);
#   3. an alert's TRIBE STRIP (msg+0x1f): a translucent fill and an opaque
#      1-px outline in the tribe's colour (Messages.strip_rect);
#   4. the type's picture, centred: icon kind 3 a sprite of its own (+0x11
#      resting, +0x13 pressed), kind 2 — the spell alert — the SPELL's own
#      panel glyph (spell record +0x10 resting, +0x14 the white one pressed,
#      0x0049fd94), kind 1 a LETTER: `sprintf("%c", type+0x0c)` — 'R' for the
#      return zoom — centred by its own width and height (0x49fc9a..0x49fd39).
func _draw_icons() -> void:
	var vs := vscreen()
	var b: Array = msgs.order()
	b.reverse()                       # the A list: newest first, oldest on top
	for i in b:
		var m: Dictionary = msgs.slots[i]
		var r := msgs.icon_rect(i, vs)
		var f := int(m.flags)
		var down: bool = (f & Messages.F_PRESSED) != 0 or (msgs.is_box_up() and msgs.box_msg == i)
		var prefix := "panel_button_down" if down \
			else ("small_panel" if (f & Messages.F_HOVER) != 0 else "panel_button")
		var frame := _nine(prefix, r.size, true)
		if frame != null:
			draw_texture(frame, r.position)
		m.flags = f & ~Messages.F_PRESSED
		if (f & Messages.F_HAS_ZOOM) != 0:
			var ct := _t("message_icon_177")
			if ct != null:
				draw_texture(ct, Vector2(Messages.corner_pos(r, ct.get_width())))
		var tribe := int(m.get("tribe", 0))
		if tribe != 0:
			_draw_strip(Messages.strip_rect(r), tribe - 1)
		var tr := msgs.type_rec(int(m.type))
		var kind := int(tr.get("icon_kind", 0))
		var t: Texture2D = null
		if kind == 3:
			var sid := int(tr.get("sprite_open" if down else "sprite", 0))
			if sid > 0:
				t = _t("message_icon_%d" % sid)
		elif kind == 2:
			var g: Array = msgs.spell_alerts.get(int(m.get("spell", 0)), [])
			if g.size() >= 4:
				var gid := int(g[3] if down else g[2])
				if gid > 0:
					t = _t("spell_tile_%d" % gid)
		elif kind == 1:
			_draw_icon_letter(r, int(tr.get("byte_0c", 0)))
		if t != null:
			# Centred both ways — `(w - sprite.w) / 2`, `(h - sprite.h) / 2`.
			var x := r.position.x + (r.size.x - t.get_width()) / 2
			var y := r.position.y + (r.size.y - t.get_height()) / 2
			draw_texture(t, Vector2(x, y))


# Icon kind 1 (0x49fc9a): the type's +0x0c byte as one character, at
# `x0 + (w - char_w) / 2`, `y0 + (h - char_h) / 2` (`cdq ; sub eax, edx ;
# sar 1`: halves truncated toward zero), char_w / char_h from the font's
# width/height of THAT character (0x527b10 / 0x527b40), colour [0x98489c].
# The font is the icon paint's own: FUN_0049f9c0 selects in-game font 4
# ([0x87cbe0]) on the plain driver 0x591688 at 0x49fae7 for every icon, before
# its frame, and the letter selects nothing after it (oracle icon_letter_font).
# That driver's draw-char ignores the colour argument (ui/ActionCursor.gd's
# header, 0x524cd6), so the letter keeps the font's own colours: untinted.
const ICON_FONT := 4                   # [0x87cbe0], at every resolution
static func letter_pos(r: Rect2i, cw: int, ch: int) -> Vector2i:
	return Vector2i(r.position.x + _half(r.size.x - cw), r.position.y + _half(r.size.y - ch))


static func _half(v: int) -> int:
	return v / 2 if v >= 0 else -((-v) / 2)


func _draw_icon_letter(r: Rect2i, code: int) -> void:
	if code <= 32:
		return
	var fm := font_metrics(ICON_FONT)
	if fm.is_empty():
		return
	var rc = (fm["font"]["rects"] as Dictionary).get(code - 32, null)
	if rc == null:
		return
	var p := letter_pos(r, int(rc[2]), int(rc[3]))
	_draw_string(fm, char(code), Vector2(p))


# The tribe strip: FUN_00516890 twice over one rect, the fill under render
# flag 0x10 (alpha 171/255) and then the outline under flag 4.
func _draw_strip(s: Rect2i, owner: int) -> void:
	var c: Color = MinimapPaint.tribe_colour(owner, MinimapPaint.TRIBE_RING)
	draw_rect(Rect2(s), Color(c, float(Messages.STRIP_FILL_ALPHA) / 255.0))
	var x0 := s.position.x
	var y0 := s.position.y
	var x1 := s.end.x
	var y1 := s.end.y
	draw_rect(Rect2(x0, y0, x1 - x0, 1), c)          # {x0, y0, x1, y0+1}
	draw_rect(Rect2(x1 - 1, y0, 1, y1 - y0), c)      # {x1-1, y0, x1, y1}
	draw_rect(Rect2(x0, y1 - 1, x1 - x0, 1), c)      # {x0, y1-1, x1, y1}
	draw_rect(Rect2(x0, y0, 1, y1 - y0), c)          # {x0, y0, x0+1, y1}


func _nine(prefix: String, size: Vector2i, with_centre: bool) -> Texture2D:
	var key := "%s:%dx%d:%s" % [prefix, size.x, size.y, str(with_centre)]
	if _ns_cache.has(key):
		return _ns_cache[key]
	var t: Texture2D = PanelChrome.nine_slice_image(prefix, size,
		(prefix + "_c") if with_centre else "")
	_ns_cache[key] = t
	return t


func _box_text() -> String:
	return msgs.text(msgs.box_text)


func _layout() -> Dictionary:
	var fm := font_metrics(box_font_index())
	if fm.is_empty():
		return {}
	var labels := {}
	for b in Messages.BUTTON_LABEL:
		labels[b] = msgs.text(int(Messages.BUTTON_LABEL[b]))
	var lay := Messages.box_layout(view_rect(), _box_text(), msgs.box_buttons,
		fm, Vector2i(16, 16), labels)
	lay["fm"] = fm
	lay["labels"] = labels
	return lay


func _draw_box() -> void:
	if msgs.box_state == Messages.BOX_CLOSED:
		_box_layout = {}
		return
	_box_layout = _layout()
	if _box_layout.is_empty():
		return
	var box: Rect2i = _box_layout["box"]
	if msgs.box_state == Messages.BOX_OPENING or msgs.box_state == Messages.BOX_CLOSING:
		var from := box
		if msgs.box_msg >= 0 and msgs.slots[msgs.box_msg] != null:
			from = msgs.icon_rect(msgs.box_msg, vscreen())
		var r := Messages.anim_rect(from, box, msgs.draw_step, msgs.box_steps)
		_draw_tiles(r.position, r.size.x / 16, r.size.y / 16)
		return
	_draw_tiles(box.position, int(_box_layout["cols"]), int(_box_layout["rows"]))
	var fm: Dictionary = _box_layout["fm"]
	var pos: Vector2i = _box_layout["text_pos"]
	var line_h := int(_box_layout["line_h"])
	var y := pos.y
	for line in _box_layout["lines"]:
		_draw_string(fm, String(line), Vector2(pos.x, y))
		y += line_h
	var rects: Array = _box_layout["buttons"]
	var labels: Dictionary = _box_layout["labels"]
	for k in range(rects.size()):
		var r: Rect2i = rects[k]
		var hover := _pointer.x >= r.position.x and _pointer.x <= r.end.x \
			and _pointer.y >= r.position.y and _pointer.y <= r.end.y
		# FUN_004a2560: pressed 839-847; hovered 830-838 BLINKING on the frame
		# counter's bit 2; otherwise the gold 821-829.
		var prefix := "spell_button"
		if hover and _lmb_down:
			prefix = "spell_button_down"
		elif hover and (_frames & 4) != 0:
			prefix = "spell_button_alt"
		var t := _nine(prefix, r.size, true)
		if t != null:
			draw_texture(t, r.position)
		var label := String(labels.get(msgs.box_buttons[k], ""))
		var lw: int = int(fm.width.call(label))
		var lx := r.position.x + (r.size.x - lw) / 2
		var ly := r.position.y + (r.size.y - int(fm.a_h)) / 2
		_draw_string(fm, label, Vector2(lx, ly))


# The box's tiles at 34% over whatever is behind: render flag 8, the ghost0
# blend (`or [0x9735dc], 8` at popTB 0x004936d4). Tiles by popTB's FUN_004936b0,
# which uses all sixteen: corners, edges alternating by parity, and a 2x2
# interior pattern 1462 + (row & 1) + 2 * (col & 1). (D3D's FUN_00523d40
# repeats 1462 alone across the interior.)
const BOX_ALPHA := MenuStyle.D3D_GHOST_ALPHA   # 85/255: D3D flag 8 (sprite_blend_d3d)

func _draw_tiles(at: Vector2i, cols: int, rows: int) -> void:
	if cols < 1 or rows < 1:
		return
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
				draw_texture(t, Vector2(at.x + col * 16, at.y + row * 16), tint)


# The engine's text: each glyph of the bitmap font at art scale, advancing by
# its own width (FUN_00527960; D3D's draw-char 0x00516c80 and popTB's 0x50fb80
# both blit glyph `ch - 32` with no remap). The help texts' "{}" and "|}"
# mouse-button markers need no special case: in the fonts the engine actually
# loads (`data/f00t%d-0.dat`, tools/convert_ui.py) glyph `{` IS a mouse with the
# left button lit, `|` one with the right button lit, and `}` a 4-px blank —
# exactly what the retail 1.02 capture shows (docs/engine/messages.md §4).
func _draw_string(fm: Dictionary, s: String, at: Vector2) -> void:
	var f: Dictionary = fm["font"]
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


# "Flyby mode", bottom-right in the box's font (FUN_00523200): drawn while
# the game is paused for one of the reasons in 0xce — FLYBY_START's 0x40 and
# DISABLE_USER_INPUTS' 0x80 among them, but not the box's own 0x10.
func _draw_caption() -> void:
	var fm := font_metrics(box_font_index())
	if fm.is_empty():
		return
	var s := msgs.text(271)
	var vs := vscreen()
	_draw_string(fm, s, Vector2(vs.x - int(fm.width.call(s)), vs.y - int(fm.a_h)))


func _draw_message_line() -> void:
	_draw_message_text(message_line)


# strtab[231], which only command 10 (PAUSE) writes to the message line
# (0x47a23e): "Paused" while the box holds the game.
const STR_PAUSED := 231
var _paused_str := ""


func _paused_text() -> String:
	if _paused_str == "":
		var doc: Dictionary = PauseMenuScript.load_menus()
		_paused_str = String((doc.get("strings", {}) as Dictionary).get(str(STR_PAUSED), "Paused"))
	return _paused_str


func _draw_message_text(s: String) -> void:
	var fm := font_metrics(box_font_index())
	if fm.is_empty():
		return
	var vs := vscreen()
	_draw_string(fm, s, Vector2(vs.x - int(fm.width.call(s)) - 2, vs.y - int(fm.a_h)))


# The tooltip bar (FUN_0044a2f0 + FUN_004a24c0): a flat fill — palette 0x98
# orange for help, the engine's named RED for errors — four px out from the
# text on every side, the thin bevel frame 591-598 over it, and the lines
# centred. A help tip hangs 20 px below the pointer, centred 8 px right of it;
# an error tip's top-left is its world point on screen. Clamped on screen.
func _draw_tip() -> void:
	if tip_text == "":
		return
	var fm := font_metrics(tip_font_index())
	if fm.is_empty():
		return
	var vs := vscreen()
	var ticker := tips_scrolling
	var tick_text := ""
	var w: int
	var lines: Array
	if ticker:
		# One line, as wide as the padded label (Messages.scrolling_text).
		var lay: Array = Messages.scrolling_text(tip_text)
		tick_text = String(lay[0])
		w = int(fm.width.call(tick_text.substr(0, int(lay[1]))))
		lines = [tick_text]
	else:
		w = Messages.tooltip_width(tip_text, vs.x, fm.width)
		lines = Array(Messages.wrap_text(tip_text, w, fm.width))
	var h := lines.size() * int(fm.a_h)
	var x: int
	var y: int
	if tip_anchor.x < 0.0:
		x = int(_pointer.x) - w / 2 + 8
		y = int(_pointer.y) + 0x14
	else:
		x = int(tip_anchor.x) - (w / 2 if tip_centred else 0)
		y = int(tip_anchor.y)
	x = clampi(x, 0, vs.x)
	y = clampi(y, 0, vs.y)
	if x + w >= vs.x:
		x = vs.x - w
	if y + h >= vs.y:
		y = vs.y - h
	var col: Array = msgs.tip_colours.get("error_fill_rgb" if tip_error or hover_red \
		else "help_fill_rgb",
		[191, 111, 23])
	var fill := Color8(int(col[0]), int(col[1]), int(col[2]))
	var outer := Rect2i(x - 4, y - 4, w + 8, h + 8)
	draw_rect(Rect2(outer), fill)
	var frame := _nine("tooltip", outer.size, false)
	if frame != null:
		draw_texture(frame, outer.position)
	if ticker:
		# FUN_00527960(scroll, 0, text) inside a viewport/clip set to the box
		# (0x44a9f1..0x44aa5d): the text at the scroll offset, cut at the box.
		var sx := int(_ticker.get("scroll", 0)) if _ticker_text == tip_text else 0
		_draw_string_clipped(fm, tick_text, Vector2(x + sx, y), x, x + w)
		return
	var ly := y
	for line in lines:
		var lw: int = int(fm.width.call(String(line)))
		_draw_string(fm, String(line), Vector2(x + (w - lw) / 2, ly))
		ly += int(fm.a_h)


# _draw_string, with every glyph cut to the columns [x0, x1).
func _draw_string_clipped(fm: Dictionary, s: String, at: Vector2, x0: int, x1: int) -> void:
	var f: Dictionary = fm["font"]
	var tex: Texture2D = f["texture"]
	var rects: Dictionary = f["rects"]
	var x := int(at.x)
	for i in range(s.length()):
		var r = rects.get(s.unicode_at(i) - 32, null)
		if r == null:
			continue
		var w := int(r[2])
		var h := int(r[3])
		var a := maxi(x, x0)
		var b := mini(x + w, x1)
		if b > a and h > 0:
			draw_texture_rect_region(tex, Rect2(a, at.y, b - a, h),
				Rect2(int(r[0]) + (a - x), int(r[1]), b - a, h))
		x += w
