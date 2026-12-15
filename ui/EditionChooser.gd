extends Control
#
# OURS — the launch edition chooser (CLAUDE.md rule 5: the edition is chosen at
# launch, before the front end draws). The original has one edition and no
# such screen, so nothing here is a decode. It appears BEFORE the title, never
# inside a faithful menu, and is drawn in the front end's own style: the list
# box's HFX stone pane and the menu fonts' normal / lit variants, like the
# other-edition save prompt (ui/EditionPrompt.gd).
#
#   Choose an edition
#     Faithful      The original game as it was
#     Ascension     New buildings, followers, effects and spells
#   [ ] Always start in this edition
#
# Mouse: click an edition to start it, click the tick box to toggle it.
# Keyboard: Up/Down move, Enter or Space picks (toggles on the tick box).
# Settings.chooser_needed decides whether it shows; Settings.choose_edition
# takes the answer. The decision is static and pure, so the suite pins it
# without a scene.

const BitmapFont = preload("res://ui/BitmapFont.gd")
const MenuStyle = preload("res://ui/MenuStyle.gd")

signal chosen(edition: String, remember: bool)

const EDITIONS := ["faithful", "ascension"]
const FE_FONT_DIR := "res://gamedata/fe_fonts/"
const FONT_TEXT := 3
const FONT_BUTTON := 6
const FONT_BUTTON_LIT := 7
const TITLE := "Choose an edition"
const NAMES := ["Faithful", "Ascension"]
# The front end font has no comma: keep these to words and full stops.
const BLURBS := ["The original game as it was",
	"The same game with new art and new spells"]
const TICK_LABEL := "Always start in this edition"
const BOX_COLOUR := Color(0.93, 0.80, 0.45)

var sel := 0              # 0 Faithful, 1 Ascension, 2 the tick box
var remember := false
var _hover := -1
var _boxes: Array = [Rect2(), Rect2(), Rect2()]
var _done := false


# The row the keyboard starts on: the edition played last.
static func start_row(last_played: String) -> int:
	return 1 if last_played == "ascension" else 0


# Up/Down over the three rows, wrapping.
static func step_row(row: int, down: bool) -> int:
	return (row + (1 if down else 2)) % 3


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	print("EDITION_CHOOSER up sel=%d" % sel)
	# Harness: `--chooser-keys down,space,enter` presses those keys, one per
	# drawn frame after a short settle, to drive the screen in a shot.
	var ua := OS.get_cmdline_user_args()
	var ki := ua.find("--chooser-keys")
	if ki >= 0 and ki + 1 < ua.size():
		_drive(String(ua[ki + 1]).split(","))


func _drive(keys: PackedStringArray) -> void:
	for _i in range(10):
		await get_tree().process_frame
	for k in keys:
		if _done:
			return
		var ev := InputEventKey.new()
		ev.keycode = OS.find_keycode_from_string(k.capitalize())
		ev.pressed = true
		Input.parse_input_event(ev)
		await get_tree().process_frame
		await get_tree().process_frame


func _px(vp: Vector2) -> float:
	return maxf(vp.y / 480.0, 1.0)


func _font(id: int):
	return BitmapFont.load_font(FE_FONT_DIR, id, "fe")


func _draw() -> void:
	var vp := get_viewport_rect().size
	draw_rect(Rect2(Vector2.ZERO, vp), Color.BLACK)
	var px := _px(vp)
	var tf = _font(FONT_TEXT)
	var bf = _font(FONT_BUTTON)
	var bl = _font(FONT_BUTTON_LIT)
	if tf == null or bf == null or bl == null:
		return
	var line_h: float = tf.line_height * px
	var btn_h: float = bf.line_height * px
	var box := float(tf.line_height) * 0.75 * px
	var w: float = tf.measure(TITLE).x * px
	for i in range(2):
		w = maxf(w, bl.measure(NAMES[i]).x * px)
		w = maxf(w, tf.measure(BLURBS[i]).x * px)
	w = maxf(w, tf.measure(TICK_LABEL).x * px + box * 1.6)
	var tile := 16.0 * px
	var gap := line_h * 0.8
	var content_h := line_h + gap + 2.0 * (btn_h + line_h) + gap * 0.5 + gap + line_h
	var cols := int(ceil((w + 2.0 * tile) / tile)) + 1
	var rows := int(ceil((content_h + 2.0 * tile) / tile)) + 1
	var pane := Vector2((vp.x - cols * tile) * 0.5, (vp.y - rows * tile) * 0.5)
	MenuStyle.draw_hfx_pane(self, pane, cols, rows, px, 1.0)
	var y := (vp.y - content_h) * 0.5
	var tsz: Vector2 = Vector2(tf.measure(TITLE)) * px
	tf.draw(self, Vector2((vp.x - tsz.x) * 0.5, y), TITLE, px)
	y += line_h + gap
	for i in range(2):
		var lit := _lit(i)
		var f = bl if lit else bf
		var sz: Vector2 = Vector2(f.measure(NAMES[i])) * px
		var o := Vector2((vp.x - sz.x) * 0.5, y)
		f.draw(self, o, NAMES[i], px, Color(1, 1, 1, 1.0 if lit else 2.0 / 3.0))
		var bsz: Vector2 = Vector2(tf.measure(BLURBS[i])) * px
		var bo := Vector2((vp.x - bsz.x) * 0.5, y + btn_h)
		tf.draw(self, bo, BLURBS[i], px, Color(1, 1, 1, 1.0 if lit else 0.75))
		# The whole block (name and its line) is the click target.
		var left := minf(o.x, bo.x)
		_boxes[i] = Rect2(left, y, maxf(sz.x, bsz.x), btn_h + line_h)
		y += btn_h + line_h + gap * 0.5
	y += gap
	var lsz: Vector2 = Vector2(tf.measure(TICK_LABEL)) * px
	var row_w := box * 1.6 + lsz.x
	var x0 := (vp.x - row_w) * 0.5
	var lit2 := _lit(2)
	var bc := BOX_COLOUR if lit2 else Color(BOX_COLOUR, 0.7)
	var br := Rect2(x0, y + (line_h - box) * 0.5, box, box)
	draw_rect(br, bc, false, maxf(1.0, px))
	if remember:
		var a := br.position
		var s := br.size
		var t := maxf(1.5, px * 1.5)
		draw_line(a + s * Vector2(0.2, 0.55), a + s * Vector2(0.42, 0.78), bc, t)
		draw_line(a + s * Vector2(0.42, 0.78), a + s * Vector2(0.82, 0.22), bc, t)
	tf.draw(self, Vector2(x0 + box * 1.6, y), TICK_LABEL, px,
		Color(1, 1, 1, 1.0 if lit2 else 0.75))
	_boxes[2] = Rect2(x0, y, row_w, line_h)


func _lit(i: int) -> bool:
	return i == sel if _hover < 0 else i == _hover


func _input(event: InputEvent) -> void:
	if _done:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_UP, KEY_LEFT:
				sel = step_row(sel, false)
				_hover = -1
				queue_redraw()
			KEY_DOWN, KEY_RIGHT, KEY_TAB:
				sel = step_row(sel, true)
				_hover = -1
				queue_redraw()
			KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
				_activate(sel)
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion:
		var h := _hit(event.position)
		if h != _hover:
			_hover = h
			if h >= 0:
				sel = h
			queue_redraw()
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		if event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			var h2 := _hit(event.position)
			if h2 >= 0:
				_activate(h2)
		get_viewport().set_input_as_handled()


func _hit(p: Vector2) -> int:
	for i in range(3):
		if (_boxes[i] as Rect2).has_point(p):
			return i
	return -1


func _activate(i: int) -> void:
	if i == 2:
		remember = not remember
		queue_redraw()
		return
	_done = true
	print("EDITION_CHOOSER chose=%s remember=%s" % [EDITIONS[i], remember])
	chosen.emit(EDITIONS[i], remember)
	queue_free()
