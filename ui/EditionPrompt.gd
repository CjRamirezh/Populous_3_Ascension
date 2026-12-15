extends Control
#
# OURS — the "this save is of the other edition" prompt (CLAUDE.md rule 5:
# "Loading a save of the other edition offers to relaunch in that edition; it
# never mixes them"). The original has one edition and no such question, so
# nothing here is a decode; it is drawn in the original menus' own style (the
# list box's HFX stone pane, the menu fonts and their normal / lit button
# variants, the role alphas of PauseMenu.role_alpha) and it adds no item to any
# faithful menu: it appears only when a load would otherwise mix editions, in
# place of that load.
#
#   * the decision is static and pure (`save_rules`, `campaign_file_rules`,
#     `prompt_needed`), so the suite pins it without a scene;
#   * Relaunch starts a new instance (`OS.create_instance`) with
#     `--edition <the save's>` and `--open-save <spec>`, which Main reads on
#     start to open that save straight past the title, then quits this one;
#   * Cancel closes the prompt and leaves the menu it came from (the in-game
#     Load list, or the title's main menu) as it was.
#
# A `spec` is a save file's path, or `campaign:levels` / `campaign:levluw` for
# the title's Load Game / Undiscovered Worlds continue (the campaign progress
# file of that set, sim/Campaign.gd).

const BitmapFont = preload("res://ui/BitmapFont.gd")
const MenuStyle = preload("res://ui/MenuStyle.gd")

signal answered(relaunch: bool)

const EDITIONS := ["faithful", "ascension"]
const OPEN_SAVE_ARG := "--open-save"
const PANE_ALPHA := 1.0    # opaque: nothing of the menu under it shows through
const FE_FONT_DIR := "res://gamedata/fe_fonts/"

# The menu fonts (menus.json font_slots): slot 1 variant 2 for the message
# (a label: label_style |8 -> variant 2), slot 2 variants 0 / 1 for a button
# drawn normal / lit (button_style 0x11 / 0x31 -> variant_for 0 / 1).
const FONT_TEXT := 3
const FONT_BUTTON := 6
const FONT_BUTTON_LIT := 7

var settings = null
var doc := {}                 # menus.json (ingame_fonts) — empty on the title
var front_end := false        # the title's fonts ("fe" palette, 640x480 design)
var save_edition := "ascension"
var spec := ""
var _sel := 0                 # 0 Relaunch, 1 Cancel
var _hover := -1
var _boxes: Array = [Rect2(), Rect2()]

static var _up := 0
var _counted := false


# True while a prompt is on screen: the menus under it take no input.
static func is_up() -> bool:
	return _up > 0


# The edition a save was played under: its campaign block's rules, else the
# header's own `rules` (a standalone level's, written since 2026-11-21), else
# "" (an older standalone save: unknown, so it loads as it always did).
static func save_rules(h: Dictionary) -> String:
	var camp = h.get("campaign", {})
	if camp is Dictionary and not (camp as Dictionary).is_empty():
		var r := String((camp as Dictionary).get("rules", "faithful"))
		return r if r in EDITIONS else "faithful"   # Campaign.load_save's default
	var hr := String(h.get("rules", ""))
	return hr if hr in EDITIONS else ""


# The rules of a campaign progress file, or "" when there is none (the title
# then starts a fresh campaign under the running edition: nothing to mix).
static func campaign_file_rules(path: String) -> String:
	var cf := ConfigFile.new()
	if cf.load(path) != OK:
		return ""
	return "ascension" if String(cf.get_value("campaign", "rules", "faithful")) == "ascension" \
		else "faithful"


# A save of the other edition asks; the same edition, or an unknown one, loads.
static func prompt_needed(rules: String, running: String) -> bool:
	return rules in EDITIONS and rules != running


static func edition_name(ed: String) -> String:
	return "Ascension" if ed == "ascension" else "Faithful"


static func message_lines(ed: String) -> Array:
	return ["This save was made in the", "%s edition." % edition_name(ed),
		"Relaunch in %s?" % edition_name(ed)]


# The `--open-save` spec a launch carries, or "".
static func open_save_arg(args: PackedStringArray) -> String:
	var i := args.find(OPEN_SAVE_ARG)
	return String(args[i + 1]) if i >= 0 and i + 1 < args.size() else ""


# The arguments of the relaunch. Engine arguments are kept (window, renderer,
# log) except a stale debugger hook, `--path` is made absolute (or added, when
# this is not an exported build, since create_instance runs the bare
# executable); of the user arguments only the player's own survive (`--dev`,
# `--gfx k=v`: Settings.PLAYER_ARGS), with `--edition` and `--open-save`
# replaced by the save's.
static func relaunch_args(engine_args: PackedStringArray, user_args: PackedStringArray,
		edition: String, open_spec: String, project_dir := "") -> PackedStringArray:
	var out := PackedStringArray()
	var had_path := false
	var i := 0
	while i < engine_args.size():
		var a := String(engine_args[i])
		if a == "--" or a == "++":
			break
		if a == "--remote-debug" and i + 1 < engine_args.size():
			i += 2
			continue
		if a == "--path" and i + 1 < engine_args.size():
			out.append_array(["--path", project_dir if project_dir != "" else String(engine_args[i + 1])])
			had_path = true
			i += 2
			continue
		out.append(a)
		i += 1
	if not had_path and project_dir != "":
		out.append_array(["--path", project_dir])
	out.append("--")
	i = 0
	while i < user_args.size():
		var u := String(user_args[i])
		if u == "--dev":
			out.append(u)
		elif u == "--gfx" and i + 1 < user_args.size():
			out.append_array([u, String(user_args[i + 1])])
			i += 1
		elif (u == "--edition" or u == OPEN_SAVE_ARG) and i + 1 < user_args.size():
			i += 1
		i += 1
	out.append_array(["--edition", edition, OPEN_SAVE_ARG, open_spec])
	return out


# Start the save's edition and quit this one.
static func relaunch(tree: SceneTree, edition: String, open_spec: String) -> int:
	var proj := "" if OS.has_feature("template") \
		else ProjectSettings.globalize_path("res://").trim_suffix("/")
	var args := relaunch_args(OS.get_cmdline_args(), OS.get_cmdline_user_args(),
		edition, open_spec, proj)
	print("EDITION_RELAUNCH ", " ".join(args))
	var pid := OS.create_instance(args)
	if pid < 0:
		print("EDITION_RELAUNCH failed")
		return pid
	tree.quit()
	return pid


# ---- the prompt on screen ----------------------------------------------------

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_up += 1
	_counted = true
	print("EDITION_PROMPT save=%s spec=%s" % [save_edition, spec])


func _exit_tree() -> void:
	_uncount()


func _uncount() -> void:
	if _counted:
		_counted = false
		_up = maxi(0, _up - 1)


func _px(vp: Vector2) -> float:
	if front_end:
		return maxf(vp.y / 480.0, 1.0)
	return MenuStyle.glyph_px(vp, settings)


func _font(id: int):
	if front_end or doc.is_empty():
		return BitmapFont.load_font(FE_FONT_DIR, id, "fe" if front_end else "")
	return MenuStyle.font(doc, id, MenuStyle.palette_key(settings))


func _draw() -> void:
	var vp := get_viewport_rect().size
	var px := _px(vp)
	var tf = _font(FONT_TEXT)
	var bf = _font(FONT_BUTTON)
	var bl = _font(FONT_BUTTON_LIT)
	if tf == null or bf == null or bl == null:
		return
	var lines := message_lines(save_edition)
	var labels := ["Relaunch", "Cancel"]
	var line_h: float = tf.line_height * px
	var btn_h: float = bf.line_height * px
	var w := 0.0
	for t in lines:
		w = maxf(w, tf.measure(t).x * px)
	for t in labels:
		w = maxf(w, bl.measure(t).x * px)
	var tile := 16.0 * px
	var gap := line_h * 0.6
	var content_h := line_h * lines.size() + gap + btn_h * 2.0
	var cols := int(ceil((w + 2.0 * tile) / tile)) + 1
	var rows := int(ceil((content_h + 2.0 * tile) / tile)) + 1
	var pane := Vector2((vp.x - cols * tile) * 0.5, (vp.y - rows * tile) * 0.5)
	MenuStyle.draw_hfx_pane(self, pane, cols, rows, px, PANE_ALPHA)
	var y := (vp.y - content_h) * 0.5
	for t in lines:
		var sz: Vector2 = Vector2(tf.measure(t)) * px
		tf.draw(self, Vector2((vp.x - sz.x) * 0.5, y), t, px)
		y += line_h
	y += gap
	for i in range(2):
		var lit := i == _sel if _hover < 0 else i == _hover
		var f = bl if lit else bf
		var sz: Vector2 = Vector2(f.measure(labels[i])) * px
		var o := Vector2((vp.x - sz.x) * 0.5, y)
		_boxes[i] = Rect2(o, sz)
		# PauseMenu.role_alpha: font 6 draws at 2/3 of the fade, 7 at all of it.
		f.draw(self, o, labels[i], px, Color(1, 1, 1, 1.0 if lit else 2.0 / 3.0))
		y += btn_h


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_TAB:
				_sel = 1 - _sel
				_hover = -1
				queue_redraw()
			KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
				_answer(_sel == 0)
			KEY_ESCAPE:
				_answer(false)
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion:
		var h := -1
		for i in range(2):
			if (_boxes[i] as Rect2).has_point(event.position):
				h = i
		if h != _hover:
			_hover = h
			if h >= 0:
				_sel = h
			queue_redraw()
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		if event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			for i in range(2):
				if (_boxes[i] as Rect2).has_point(event.position):
					_answer(i == 0)
		get_viewport().set_input_as_handled()


func _answer(relaunch_it: bool) -> void:
	if not _counted:
		return              # answered already (a click and a key in one frame)
	print("EDITION_PROMPT %s" % ("relaunch" if relaunch_it else "cancel"))
	_uncount()          # the menu under it takes input and draws again at once
	answered.emit(relaunch_it)
	queue_free()
