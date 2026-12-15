extends RefCounted
#
# The planet-select screen's tooltips, hit rects and per-body texture kinds,
# held to popTB.exe FUN_00419e50 / FUN_0041a4a0 / 0x421215 (docs/formats/
# panel-ui.md "The tooltips" and "Which bodies are drawn").

const PS := preload("res://ui/PlanetSelect.gd")
const Campaign := preload("res://sim/Campaign.gd")


func run(t) -> void:
	print("\n[planet select: tooltips, hit rects, body kinds]")
	_strings(t)
	_layout(t)
	_rest(t)
	if not FileAccess.file_exists("res://gamedata/panel/plsdata.json"):
		t.skipped += 1
		print("  (skip: gamedata/panel needed)")
		return
	_art(t)
	_screen(t)


# The ids FUN_00419e50 hands the tooltip, against the shipped lang00 table.
func _strings(t) -> void:
	t.eq(PS.HELP_BEGIN, 978, "eye help id 0x3d2 = 978")
	t.eq(PS.HELP_UNCONQUERED, 979, "unconquered stud 0x3d3 = 979 (0x3d4 - 1 by the sbb)")
	t.eq(PS.HELP_CONQUERED, 980, "conquered stud 0x3d4 = 980")
	t.eq(PS.HELP_BAR, 982, "bar help id 0x3d6 = 982")
	if not FileAccess.file_exists("res://gamedata/lang00.json"):
		t.skipped += 1
		return
	var s: Array = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/lang00.json"))["strings"]
	t.eq(String(s[978]), "Begin World: {}start", "lang00[978]")
	t.eq(String(s[979]), "An unconquered world: {}select", "lang00[979]")
	t.eq(String(s[980]), "You have conquered this world: {}select", "lang00[980]")
	t.eq(String(s[982]), "Your progress through the Solar System", "lang00[982]")


func _layout(t) -> void:
	# 100 x 10 text: 28 x 4 tiles of 4 px.
	var a: Array = PS.tip_layout(100, 10, Vector2i(320, 240))
	t.eq(a[0], Rect2i(264, 210, 112, 16), "box: x = mx - w/2, y = my - 30, (tw>>2)+3 x (th>>2)+2 tiles")
	t.eq(a[1], Vector2i(270, 213), "text centred in the box")
	a = PS.tip_layout(100, 10, Vector2i(3, 5))
	t.eq(a[0].position, Vector2i(0, 0), "clamped at the left / top edge")
	a = PS.tip_layout(100, 10, Vector2i(639, 479))
	t.eq(a[0].position, Vector2i(640 - 112, 479 - 30), "clamped at the right edge; y = my - 30 fits")
	a = PS.tip_layout(100, 40, Vector2i(320, 479))
	t.eq(a[0].position.y, 480 - 48, "a box taller than 31 px is clamped at the bottom")
	a = PS.tip_layout(101, 11, Vector2i(320, 240))
	t.eq(a[0].size, Vector2i(112, 16), "a 101 x 11 text still takes 28 x 4 tiles (>> 2)")
	t.eq(a[1], Vector2i(270, 213), "...the text at box centre - (tw >> 1, th >> 1)")
	var want := [[19, 20, 20, 21], [26, 27, 27, 22], [26, 27, 27, 22], [25, 24, 24, 23]]
	var got := []
	for r in range(4):
		var row := []
		for c in range(4):
			row.append(PS.tip_tile(c, r, 4, 4))
		got.append(row)
	t.eq(got, want, "feboxes tiles: corners 19/21/23/25, edges 20/22/24/26, fill 27")


func _rest(t) -> void:
	var p = PS.new()
	t.check(not p.tip_visible(978, 1000), "a new id draws nothing on its first frame")
	t.check(not p.tip_visible(978, 1500), "...nor at exactly 500 ms (jbe)")
	t.check(p.tip_visible(978, 1501), "...and shows past 500 ms")
	t.check(not p.tip_visible(980, 1502), "a different id restarts the rest")
	t.check(p.tip_visible(980, 2100), "...and shows 500 ms after that")
	t.check(not p.tip_visible(-1, 3000) and not p.tip_visible(-1, 9000), "-1 never draws")
	p.free()


func _art(t) -> void:
	for n in range(19, 28):
		var path := "res://gamedata/panel/feboxes/box_%02d.png" % n
		var img := Image.load_from_file(path) if FileAccess.file_exists(path) else null
		t.check(img != null and img.get_size() == Vector2i(4, 4), "feboxes tile %d is 4x4" % n)
	var f = load("res://ui/BitmapFont.gd").load_font("res://gamedata/fe_fonts/", PS.TIP_FONT, "fe")
	t.check(f != null, "fettwe.spr (front-end font 11) loads")
	if f != null:
		t.eq(int(f.rects[ord("{") - 32].size.x), 7, "fettwe '{' is the 7-px left-mouse glyph")
		t.eq(int(f.rects[ord("}") - 32].size.x), 4, "fettwe '}' is a 4-px space")
		var sz: Vector2i = PS.text_size(f, "Begin World: {}start")
		t.check(sz.x > 60 and sz.y == 10, "the eye's tip measures %s (10 px tall)" % sz)


# A campaign that has won levels 1..4 and stands at 5 (the tester's level 5
# screen, "05 : Death From Above").
func _screen(t) -> void:
	var tree: SceneTree = Engine.get_main_loop()
	var c = Campaign.new()
	c.completed = 0
	for lv in range(1, 5):
		c.completed |= 1 << lv
	c.opened |= 1 << 5
	var cl := CanvasLayer.new()
	tree.root.add_child(cl)
	var ps = PS.new()
	ps.campaign = c
	ps.d3d_look = false
	cl.add_child(ps)
	ps.open(5)
	t.eq(ps.selected_level(), 5, "opens on level 5")
	# Hit rects: x0 < px <= x1, y0 < py <= y1.
	var r1: Rect2i = ps.slot_rect(0)
	t.eq(ps.help_at(Vector2(r1.get_center())), PS.HELP_CONQUERED, "level 1's stud: 'You have conquered this world'")
	t.eq(ps.help_at(Vector2(r1.end)), PS.HELP_CONQUERED, "...its x1, y1 corner is inside")
	t.eq(ps.help_at(Vector2(r1.position) + Vector2(0, 1)), PS.HELP_BAR, "...its x0 edge is outside (the bar's id)")
	t.eq(ps.help_at(Vector2(ps.slot_rect(4).get_center())), PS.HELP_UNCONQUERED, "level 5 (open, not won): 'An unconquered world'")
	t.eq(ps.help_at(Vector2(ps.slot_rect(5).get_center())), PS.HELP_BAR, "level 6 (locked, not drawn): only the bar")
	t.eq(ps.help_at(Vector2(ps.eye_rect().get_center())), PS.HELP_BEGIN, "the eye: 'Begin World'")
	t.eq(ps.help_at(Vector2(320, 100)), -1, "space: no tip")
	ps.d3d_look = true
	t.eq(ps.help_at(Vector2(ps.slot_rect(5).get_center())), -1, "D3D: the bar has no tip (0x47e660 never sets 0x3d6)")
	t.eq(ps.help_at(Vector2(ps.eye_rect().get_center())), PS.HELP_BEGIN, "D3D: the eye's tip is the same")
	ps.d3d_look = false
	# Body kinds (0x421215..0x42125b): no body is hidden by progress.
	var kinds := {}
	for i in range(ps.bodies.size()):
		kinds[int(ps.bodies[i]["level"])] = ps.body_kind(i)
	t.eq(kinds[25], 0, "the sun: kind 0")
	t.eq(kinds[5], 0, "the selected world: kind 0 (drawn as the globe)")
	t.eq([kinds[1], kinds[2], kinds[3], kinds[4]], [1, 1, 1, 1], "conquered levels 1..4: kind 1 (plsnoise block 1)")
	var later := 0
	for lv in range(6, 25):
		if kinds[lv] == 2:
			later += 1
	t.eq(later, 19, "levels 6..24: kind 2 (block 0)")
	# Clicking a conquered world's stud selects it (FUN_00419d30): a replay.
	var b := InputEventMouseButton.new()
	b.button_index = MOUSE_BUTTON_LEFT
	b.pressed = true
	b.position = ps.design_xform() * Vector2(r1.get_center())
	ps._gui_input(b)
	t.eq(ps.selected_level(), 1, "a click on level 1's dot selects level 1")
	var b6 := b.duplicate()
	b6.position = ps.design_xform() * Vector2(ps.slot_rect(5).get_center())
	ps._gui_input(b6)
	t.eq(ps.selected_level(), 1, "a click where locked level 6 would be does nothing")
	cl.free()
