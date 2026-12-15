extends Control
#
# OURS (not the original game's): the play-test capture indicator for F9
# (bookmark) and F10 (ten-second recording). A small badge in the bottom-right
# corner of the 3D view, clear of the debug/stats HUD at the top-right:
#
#   REC     pulsing red dot + "REC 7s" (whole seconds left)
#   SAVING  spinner + "Saving..."          (frames being joined into an mp4)
#   SAVED   green tick + "Saved"           (a few seconds, then gone)
#   BOOKMARK  flag + "Bookmark 3 saved"    (~1.5 s flash)
#   LOOK      half-moon + "Look: Ascension" (~1.5 s flash; the look-toggle key)
#
# Drawn in screen pixels on Main's unscaled debug layer and scaled here by
# viewport_height / 720 * ui_scale (the same factor as the game UI), so it holds
# its proportion at 720p, 1080p and 1440p.
#
# COST: the node does nothing while idle (process off, nothing drawn). Active, it
# redraws only when the visible text changes or the pulse/spinner steps (10 Hz).
#
# RECORDED FRAMES: the capture grabs the viewport texture, which would include
# this badge. Main hides it (`hidden_for_grab`) for exactly the frame that is
# about to be grabbed, so the badge never appears in a bookmark PNG or in the
# mp4. See Main._tick_recording.

enum Mode { NONE, REC, SAVING, SAVED, BOOKMARK, LOOK }

const PULSE_STEPS_PER_SEC := 10.0

var ui_scale := 1.0                  # Settings.ui_scale, set by Main
var hidden_for_grab := false:
	set(v):
		hidden_for_grab = v
		visible = not v and (_mode != Mode.NONE or _flash_life > 0.0 or _look_life > 0.0)
var _mode: int = Mode.NONE
var _text := ""
var _life := 0.0                     # seconds left for timed modes
var _flash_text := ""                # the F9 bookmark flash: its own badge, stacked
var _flash_life := 0.0               # above the REC/SAVING one so neither hides the other
var _look_text := ""                 # the look toggle's flash: a third stacked badge
var _look_life := 0.0
var _step := -1                      # last pulse step drawn


# "REC 7s": whole seconds remaining, never below 1 while recording.
static func rec_text(left: float) -> String:
	return "REC %ds" % maxi(1, ceili(left - 0.0001))


func _init() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = false
	set_process(false)


func show_rec(left: float) -> void:
	var t := rec_text(left)
	if _mode == Mode.REC and t == _text:
		return
	_enter(Mode.REC, t, 0.0)


func show_saving() -> void:
	_enter(Mode.SAVING, "Saving...", 0.0)


func show_saved(text: String, seconds: float = 3.0) -> void:
	_enter(Mode.SAVED, text, seconds)


func show_bookmark(n: int, seconds: float = 1.5) -> void:
	_flash_text = "Bookmark %d saved" % n
	_flash_life = seconds
	visible = not hidden_for_grab
	set_process(true)
	queue_redraw()


# OURS: the Faithful / Ascension look toggle's confirmation ("Look: Ascension").
func show_look(look_name: String, seconds: float = 1.5) -> void:
	_look_text = "Look: %s" % look_name.capitalize()
	_look_life = seconds
	visible = not hidden_for_grab
	set_process(true)
	queue_redraw()


func mode() -> int:
	return _mode


func _enter(m: int, t: String, life: float) -> void:
	_mode = m
	_text = t
	_life = life
	_step = -1
	visible = not hidden_for_grab
	set_process(true)
	queue_redraw()


func _process(delta: float) -> void:
	if _life > 0.0:
		_life -= delta
		if _life <= 0.0:
			_mode = Mode.NONE
			queue_redraw()
	if _flash_life > 0.0:
		_flash_life -= delta
		if _flash_life <= 0.0:
			_flash_text = ""
			queue_redraw()
	if _look_life > 0.0:
		_look_life -= delta
		if _look_life <= 0.0:
			_look_text = ""
			queue_redraw()
	if _mode == Mode.NONE and _flash_life <= 0.0 and _look_life <= 0.0:
		visible = false
		set_process(false)
		return
	# Pulse / spinner: redraw only when the 10 Hz step changes.
	var st := int(Time.get_ticks_msec() / 1000.0 * PULSE_STEPS_PER_SEC)
	if st != _step and (_mode == Mode.REC or _mode == Mode.SAVING):
		_step = st
		queue_redraw()


func _draw() -> void:
	var k := maxf(size.y / 720.0, 0.1) * ui_scale
	var row := 0
	if _mode != Mode.NONE:
		_badge(k, row, _mode, _text)
		row += 1
	if _flash_life > 0.0:
		_badge(k, row, Mode.BOOKMARK, _flash_text)
		row += 1
	if _look_life > 0.0:
		_badge(k, row, Mode.LOOK, _look_text)


# One badge, `row` slots up from the bottom-right corner.
func _badge(k: float, row: int, mode: int, text: String) -> void:
	var font := ThemeDB.fallback_font
	var fs := int(round(18.0 * k))
	var tw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	var pad := 10.0 * k
	var icon_w := 22.0 * k
	var h := 34.0 * k
	var w := pad + icon_w + 8.0 * k + tw + pad
	var margin := 14.0 * k
	# Raised above the bottom edge so the engine's flyby caption (and other
	# bottom-of-screen text) stays clear.
	var lift := 46.0 * k
	var r := Rect2(size.x - margin - w, size.y - lift - h - float(row) * (h + 6.0 * k), w, h)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.05, 0.07, 0.78)
	sb.set_corner_radius_all(int(round(8.0 * k)))
	sb.border_color = Color(1, 1, 1, 0.18)
	sb.set_border_width_all(maxi(1, int(round(k))))
	draw_style_box(sb, r)
	var c := Vector2(r.position.x + pad + icon_w * 0.5, r.position.y + h * 0.5)
	var step := int(Time.get_ticks_msec() / 1000.0 * PULSE_STEPS_PER_SEC)
	match mode:
		Mode.REC:
			var a := 0.55 + 0.45 * (0.5 + 0.5 * sin(float(step) / PULSE_STEPS_PER_SEC * TAU * 1.2))
			draw_circle(c, 9.0 * k, Color(1.0, 0.1, 0.1, a * 0.28))
			draw_circle(c, 6.5 * k, Color(1.0, 0.12, 0.12, a))
		Mode.SAVING:
			for i in range(8):
				var ang := TAU * float(i) / 8.0
				var lit := fposmod(float(step) - float(i), 8.0) / 8.0
				draw_circle(c + Vector2(cos(ang), sin(ang)) * 8.0 * k, 1.9 * k,
					Color(1, 1, 1, 0.9 - 0.8 * lit))
		Mode.SAVED:
			draw_circle(c, 9.0 * k, Color(0.2, 0.75, 0.3))
			draw_polyline(PackedVector2Array([c + Vector2(-4.5, 0.5) * k,
				c + Vector2(-1.2, 4.0) * k, c + Vector2(5.0, -3.5) * k]),
				Color.WHITE, maxf(1.5, 2.2 * k), true)
		Mode.BOOKMARK:
			var gold := Color(1.0, 0.82, 0.2)
			draw_colored_polygon(PackedVector2Array([c + Vector2(-6, -9) * k,
				c + Vector2(6, -9) * k, c + Vector2(6, 9) * k, c + Vector2(0, 4) * k,
				c + Vector2(-6, 9) * k]), gold)
		Mode.LOOK:
			# A disc half lit: the two looks side by side.
			draw_circle(c, 9.0 * k, Color(0.85, 0.85, 0.9))
			draw_colored_polygon(_half_disc(c, 9.0 * k), Color(0.2, 0.55, 0.95))
	var col := Color.WHITE
	if mode == Mode.BOOKMARK:
		col = Color(1.0, 0.9, 0.45)
	var tp := Vector2(r.position.x + pad + icon_w + 8.0 * k,
		r.position.y + h * 0.5 + font.get_ascent(fs) * 0.5 - font.get_descent(fs) * 0.5)
	draw_string(font, tp + Vector2(1, 1) * k, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs,
		Color(0, 0, 0, 0.8))
	draw_string(font, tp, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)


# The left half of a disc, as a polygon.
func _half_disc(c: Vector2, r: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in range(13):
		var a := PI * 0.5 + PI * float(i) / 12.0     # bottom, round the left, to top
		pts.append(c + Vector2(cos(a), sin(a)) * r)
	return pts
