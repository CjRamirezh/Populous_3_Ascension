extends Control
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
#
# THE CREDITS — game state 12, D3DPopTB.exe 0x4a9380; docs/formats/credits.md.
# Reached from the title's Credits item (0x4c5af0) and after a WON level 25
# (the planet chooser's 0x4129d1); ESC or any mouse button returns to the
# front end (0x442a60(7) -> menu 0, the title).
#
#   enter   the pointer is hidden (0x4fca00(0, 0, 0)), the scroll starts at
#           H + 1 (FUN_004a99d0) and the clock at "now";
#   frame   clear to the named BLACK [0x89c6f5]; one pixel up per 16 ms of
#           GetTickCount (4 ms in a frame whose key was SPACE, 0x4a969c);
#           lay the whole list out from the scroll position (FUN_004a96f0):
#           a titled node adds 30 px, then its title in f00t9 and its names
#           in f00t3, each line centred at (W - width) >> 1 and stepped by
#           the font's height('A') (28 / 19), drawn only while its top is
#           >= -20; after the last node, if nothing was drawn this frame the
#           scroll goes back to H + 1 — the credits loop until dismissed.
#
# Everything is in ENGINE pixels on a virtual screen `design_scale` times
# smaller than the real one (the convention of ui/LevelEnd.gd): the engine
# blits these fonts 1:1 at the game resolution. Text is opaque and in the
# fonts' own colours — the plain driver's draw-char ignores the colour
# (docs/formats/spell-cursors.md "Colour").
#
# The layout and the clock are static and node-free so the suite can drive
# them (tests/credits_tests.gd). No music: both ways in end the score
# (0x48b8d0) and state 12 starts nothing (credits.md §1).
#
# Harness: `--credits-ms N` pins the clock N ms after the screen opened.

signal finished

const BitmapFont = preload("res://ui/BitmapFont.gd")
const SidePanel = preload("res://ui/SidePanel.gd")
const KeyRepeat = preload("res://ui/KeyRepeat.gd")  # the last-key byte and its repeat

const DATA := "res://gamedata/credits.json"
const IG_FONT_DIR := "res://gamedata/ig_fonts/"
const TITLE_FONT := 9           # [0x87cbf4] (English; the CJK path differs)
const NAME_FONT := 3            # [0x87cbdc]
const SECTION_GAP := 30         # 0x4a972f: add edi, 0x1e
const DRAW_FLOOR := -20         # 0x4a97c6: cmp edi, -0x14 ; jl (not drawn)
const LOOP_GAP := 20            # 0x4a99a4: lea edi, [eax + edi + 0x14]
const STEP_MS := 16             # 0x4a9450: mov edi, 0x10
const FAST_STEP_MS := 4         # 0x4a959a: SPACE (scancode 0x39)
const WRAP_MAX := 0x80          # FUN_0045ec10's buffer: 127 characters
const SEPARATORS := " -,.:;"    # FUN_00493230, the Latin languages
const NAMED_BLACK := 1          # [0x89c6f5]: the slot asked for (12,12,12)

var nodes: Array = []           # [[string id, text or null], ...]
var text: Callable = Callable() # lang00 id -> String
var palette := "0"              # pal0-<theme> of filename slot 0x892713
var design_scale := 1.0
var scroll := 0                 # [0x98e7ec]
var deadline_ms := 0            # [0x98e900]
var pinned_ms := -1             # harness: the clock pinned this long after opening
var now_ms: Callable = Callable()

var _fonts := {}
var _start_ms := 0
var _fast := false
var _done := false
var _last_draws: Array = []


static func have_data() -> bool:
	return FileAccess.file_exists(DATA)


static func load_nodes() -> Array:
	if not have_data():
		return []
	var doc: Variant = JSON.parse_string(FileAccess.get_file_as_string(DATA))
	var out: Array = []
	if doc is Dictionary:
		for nd in (doc as Dictionary).get("nodes", []):
			out.append([int(nd[0]), nd[1]])      # JSON numbers arrive as floats
	return out


# The two fonts, coloured through `pal` (BitmapFont.load_font caches them).
static func fonts_for(pal: String) -> Dictionary:
	return {TITLE_FONT: BitmapFont.load_font(IG_FONT_DIR, TITLE_FONT, pal),
		NAME_FONT: BitmapFont.load_font(IG_FONT_DIR, NAME_FONT, pal)}


# FUN_00493230 (language 0): not a letter and one of " - , . : ;".
static func is_separator(c: String) -> bool:
	return SEPARATORS.contains(c)


# One call of FUN_0045ec10: [line, rest] — rest is null when the string ended.
# Characters are copied while the line is narrower than `width` (the one that
# reaches it is kept), at most WRAP_MAX - 1; the cut falls just after the
# last separator taken (a space there is dropped), or hard where the copy
# stopped; the rest skips leading spaces.
static func wrap_one(s: String, width: int, font) -> Array:
	var out := ""
	var i := 0
	var brk := -1
	var brk_src := 0
	while font.measure(out).x < width and i < s.length() and out.length() < WRAP_MAX - 1:
		var c := s[i]
		if is_separator(c):
			brk = out.length() + 1
			brk_src = i + 1
		out += c
		i += 1
	if i >= s.length():
		return [out, null]
	if brk >= 0:
		if brk > 0 and out[brk - 1] == " ":
			brk -= 1
		out = out.substr(0, brk)
		i = brk_src
	while i < s.length() and s[i] == " ":
		i += 1
	return [out, s.substr(i)]


static func wrap_lines(s: String, width: int, font) -> Array:
	var lines: Array = []
	var rest: Variant = s
	while rest != null:
		var r := wrap_one(String(rest), width, font)
		lines.append(r[0])
		rest = r[1]
	return lines


# FUN_004a96f0 for one frame: {"draws": [[x, y, font, line], ...],
# "drew": bool, "reset": bool}. `reset` is the engine's `[0x98e7ec] = H + 1`
# (nothing at all drawn when the end of the list was passed).
static func layout(list: Array, scroll_y: int, w: int, h: int, fonts: Dictionary,
		text_fn: Callable) -> Dictionary:
	var draws: Array = []
	var y := scroll_y
	var drew := false
	var reset := false
	var k := 0
	if list.is_empty() or not (h > y):
		return {"draws": draws, "drew": false, "reset": false}
	while true:
		var nd: Array = list[k]
		var id := int(nd[0])
		if id != 0:
			y += SECTION_GAP
			var s: Variant = text_fn.call(id) if text_fn.is_valid() else null
			if s != null:
				var f = fonts[TITLE_FONT]
				for line in wrap_lines(String(s), w, f):
					if y >= DRAW_FLOOR:
						draws.append([(w - int(f.measure(line).x)) >> 1, y, TITLE_FONT, line])
						drew = true
					y += f.glyph_size(0x41).y
		if nd[1] != null:
			var f2 = fonts[NAME_FONT]
			for line in wrap_lines(String(nd[1]), w, f2):
				if y >= DRAW_FLOOR:
					draws.append([(w - int(f2.measure(line).x)) >> 1, y, NAME_FONT, line])
					drew = true
				y += f2.glyph_size(0x41).y
		k += 1
		if k >= list.size():
			y = h + y + LOOP_GAP
			k = 0
			if not drew:
				reset = true
		if not (h > y):
			break
	return {"draws": draws, "drew": drew, "reset": reset}


# 0x4a969c: one pixel up per `step` ms behind the clock (unsigned `ja`).
# Returns [scroll, deadline].
static func advance(scroll_y: int, deadline: int, now: int, step: int) -> Array:
	while now > deadline:
		scroll_y -= 1
		deadline += step
	return [scroll_y, deadline]


# 0x4a9468..0x4a95eb: ESC (scancode 1) or a mouse button going down leaves.
static func is_exit_event(ev: InputEvent) -> bool:
	if ev is InputEventKey:
		return ev.pressed and not ev.echo and ev.keycode == KEY_ESCAPE
	if ev is InputEventMouseButton:
		return ev.pressed and ev.button_index in [MOUSE_BUTTON_LEFT,
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]
	return false


# SPACE (scancode 0x39) as the frame's last key: that frame steps by 4 ms.
# The last key is the engine's own repeat (ui/KeyRepeat.gd, FUN_0047ad90 /
# FUN_004f1930): a held SPACE is the last key on the frame it went down, the
# fifth frame after and every frame from there; the OS's typematic repeats
# (Godot's echo events) never reach it — DirectInput delivers none.
static func is_fast_event(ev: InputEvent) -> bool:
	return ev is InputEventKey and ev.pressed and not ev.echo and ev.keycode == KEY_SPACE


var keys := KeyRepeat.new()


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	if nodes.is_empty():
		nodes = load_nodes()
	_fonts = fonts_for(palette)
	var a := LaunchArgs.user_args()
	var i := a.find("--credits-ms")
	if i >= 0 and i + 1 < a.size():
		pinned_ms = int(a[i + 1])
	_start_ms = _now()
	scroll = vscreen().y + 1                 # FUN_004a99d0
	deadline_ms = _start_ms if pinned_ms < 0 else 0
	Input.mouse_mode = Input.MOUSE_MODE_HIDDEN   # 0x4fca00(0, 0, 0)
	print("CREDITS open nodes=%d screen=%s palette=%s" % [nodes.size(), vscreen(), palette])


func _now() -> int:
	return int(now_ms.call()) if now_ms.is_valid() else Time.get_ticks_msec()


func vscreen() -> Vector2i:
	var s := get_viewport_rect().size / maxf(design_scale, 0.01)
	return Vector2i(int(s.x), int(s.y))


func _input(ev: InputEvent) -> void:
	if _done:
		return
	if ev is InputEventKey:
		get_viewport().set_input_as_handled()
		var k := ev as InputEventKey
		if not k.echo:                  # DirectInput's buffer holds transitions only
			keys.on_key(k.keycode, k.pressed)
	elif is_exit_event(ev):
		get_viewport().set_input_as_handled()
		_leave()


func _leave() -> void:
	_done = true
	print("CREDITS exit")
	finished.emit()


func _process(_delta: float) -> void:
	step_frame()


# One engine frame: the clock, then the layout (whose reset lands after it).
func step_frame() -> void:
	# The poll's tail (the repeat), then the frame reads and clears the last
	# key: ESC (scancode 1) leaves, SPACE (0x39) steps this frame by 4 ms.
	keys.end_poll()
	var lk := keys.take()
	if lk == KEY_ESCAPE and not _done:
		_leave()
		return
	if lk == KEY_SPACE:
		_fast = true
	var vs := vscreen()
	var now := pinned_ms if pinned_ms >= 0 else _now()
	var r := advance(scroll, deadline_ms, now, FAST_STEP_MS if _fast else STEP_MS)
	_fast = false
	scroll = r[0]
	deadline_ms = r[1]
	var lay := layout(nodes, scroll, vs.x, vs.y, _fonts, text)
	_last_draws = lay["draws"]
	if lay["reset"]:
		scroll = vs.y + 1
	queue_redraw()


func _draw() -> void:
	var s := design_scale
	draw_rect(Rect2(Vector2.ZERO, get_viewport_rect().size),
		SidePanel.named_colour(NAMED_BLACK, palette))
	for d in _last_draws:
		var f = _fonts.get(int(d[2]))
		if f != null:
			f.draw(self, Vector2(float(d[0]), float(d[1])) * s, String(d[3]), s)
