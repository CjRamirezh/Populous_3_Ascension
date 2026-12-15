extends RefCounted
#
# The credits screen, game state 12 (ui/CreditsScreen.gd, docs/formats/
# credits.md): what opens it, the parse it reads, the layout, the clock, the
# loop and the exit. run_tests.gd's test_credits_screen hands itself in as `t`.

const CS = preload("res://ui/CreditsScreen.gd")
const ExitClips = preload("res://ui/ExitClips.gd")
const TitleScreen = preload("res://ui/TitleScreen.gd")

var _lang: Array = []


func _text(id: int) -> Variant:
	return String(_lang[id]) if id >= 0 and id < _lang.size() else null


func run(t) -> void:
	print("\n[credits screen: state 12]")
	_triggers(t)
	_clock(t)
	_exit_keys(t)
	_key_repeat(t)
	if not CS.have_data() or not FileAccess.file_exists("res://gamedata/lang00.json"):
		t.skipped += 1
		print("  SKIP credits: gamedata/credits.json or lang00.json missing")
		return
	var doc: Variant = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/lang00.json"))
	_lang = (doc as Dictionary).get("strings", [])
	var fonts := CS.fonts_for("i")
	if fonts[CS.TITLE_FONT] == null or fonts[CS.NAME_FONT] == null:
		t.skipped += 1
		print("  SKIP credits: gamedata/ig_fonts missing")
		return
	_data(t)
	_layout(t, fonts)
	_wrap(t, fonts)


# --- 1. who opens it -----------------------------------------------------------
func _triggers(t) -> void:
	# The chooser's won arm: 25 -> the credits (0x4129d1), everything else a planet.
	t.eq(ExitClips.after_clip(true, 25), "credits", "credits: a won level 25 goes to the credits")
	t.eq(ExitClips.after_clip(true, 24), "planet_select", "credits: a won 24 picks a planet (after the outro)")
	t.eq(ExitClips.after_clip(true, 1), "planet_select", "credits: an ordinary win picks a planet")
	t.eq(ExitClips.after_clip(false, 25), "planet_select", "credits: losing 25 takes the lost arm")
	t.eq(ExitClips.clip_for(true, 25, 0), "", "credits: no movie before them")
	# The title's Credits item is live (0x4c5af0), Main hosts it, the level end reaches it.
	t.check(not TitleScreen.INERT.has("credits"), "credits: the title's Credits item is not inert")
	t.eq(TitleScreen.CALLBACK_ACTION.get("0x004c5af0", ""), "credits", "credits: callback 0x4c5af0 is Credits")
	var main := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main.contains("\"credits\":") and main.contains("_open_credits()")
		and main.contains("ExitClips.after_clip(won, played_level)")
		and main.contains("CreditsScreen.new()"),
		"credits: Main opens CreditsScreen from the title and from the level end")


# --- 2. the clock: 0x4a969c ------------------------------------------------------
func _clock(t) -> void:
	var r := CS.advance(481, 1000, 1000, CS.STEP_MS)
	t.eq(r, [481, 1000], "credits clock: not past the deadline, no step")
	r = CS.advance(481, 1000, 1001, CS.STEP_MS)
	t.eq(r, [480, 1016], "credits clock: 1 ms past it, one pixel")
	r = CS.advance(481, 1000, 2000, CS.STEP_MS)
	t.eq(r, [481 - 63, 1000 + 63 * 16], "credits clock: 1 s = 63 steps from a fresh deadline (62.5 px/s)")
	r = CS.advance(481, 1000, 1017, CS.FAST_STEP_MS)
	t.eq(r[0], 481 - 5, "credits clock: a SPACE frame steps every 4 ms")
	# 182 s of footage (1483.0 -> 1665.0) moved 11374 px: the decoded rate predicts 11375.
	r = CS.advance(0, 0, 182000, CS.STEP_MS)
	t.eq(-int(r[0]), 11375, "credits clock: 182 s is 11375 px (footage: 11374)")


# --- 3. leaving: ESC or a mouse button down; SPACE speeds ------------------------
func _exit_keys(t) -> void:
	var esc := InputEventKey.new()
	esc.keycode = KEY_ESCAPE
	esc.pressed = true
	t.check(CS.is_exit_event(esc), "credits exit: ESC")
	var other := InputEventKey.new()
	other.keycode = KEY_ENTER
	other.pressed = true
	t.check(not CS.is_exit_event(other), "credits exit: another key does not leave")
	for b in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		var m := InputEventMouseButton.new()
		m.button_index = b
		m.pressed = true
		t.check(CS.is_exit_event(m), "credits exit: mouse button %d down" % b)
		m.pressed = false
		t.check(not CS.is_exit_event(m), "credits exit: ...not its release")
	var sp := InputEventKey.new()
	sp.keycode = KEY_SPACE
	sp.pressed = true
	t.check(CS.is_fast_event(sp) and not CS.is_exit_event(sp), "credits: SPACE speeds, does not leave")


# --- 4. the converted list ---------------------------------------------------------
func _data(t) -> void:
	var nodes := CS.load_nodes()
	t.eq(nodes.size(), 280, "credits data: 280 nodes")
	t.eq(nodes[0], [1071, "  "], "credits data: the first node is 'Production' over a spaces line")
	t.eq(_text(1071), "Production", "credits data: lang 1071 is 'Production'")
	t.eq(nodes[1], [1072, "Richard Leinfellner"], "credits data: then Executive Producer")
	var last: Array = nodes[nodes.size() - 2]
	t.eq(last[1], "Andrew Whittaker", "credits data: the last name")


# --- 5. FUN_004a96f0 --------------------------------------------------------------
func _layout(t, fonts: Dictionary) -> void:
	var nodes := CS.load_nodes()
	t.eq(fonts[CS.TITLE_FONT].glyph_size(0x41).y, 28, "credits: f00t9 height('A') = 28")
	t.eq(fonts[CS.NAME_FONT].glyph_size(0x41).y, 19, "credits: f00t3 height('A') = 19")
	# Lay out from scroll 0 on a tall screen: every line, relative to the list top.
	var all := CS.layout(nodes, 0, 800, 100000, fonts, _text)
	var d: Array = all["draws"]
	t.eq(d[0][1], 30, "credits layout: the first title sits 30 below the scroll")
	t.eq(d[0][3], "Production", "credits layout: ...and is 'Production'")
	t.eq(d[2][1] - d[0][1], 77, "credits layout: a title + one name is a 77 px pitch (footage 77.5)")
	var lastd: Array = d[d.size() - 1]
	t.eq(lastd[3], "Andrew Whittaker", "credits layout: the last line")
	t.eq(lastd[1], 11140, "credits layout: 11140 px down the list (footage puts it there after 182 s)")
	t.eq(d[0][0], (800 - int(fonts[CS.TITLE_FONT].measure("Production").x)) >> 1,
		"credits layout: centred at (W - width) >> 1")
	t.eq(d[0][2], CS.TITLE_FONT, "credits layout: titles in f00t9")
	t.eq(d[1][2], CS.NAME_FONT, "credits layout: names in f00t3")
	# The start: at scroll H + 1 nothing is laid out (H > y fails at once).
	var at := CS.layout(nodes, 481, 640, 480, fonts, _text)
	t.check(at["draws"].is_empty() and not at["reset"], "credits layout: H + 1 draws nothing and does not reset")
	# H > y is tested per NODE, not per line: the node whose title starts at
	# 479 also lays out its (off-screen) name line, and nothing after it.
	at = CS.layout(nodes, 480 - 31, 640, 480, fonts, _text)
	t.eq(at["draws"].size(), 2, "credits layout: the first title appears when its top is above H")
	t.eq(at["draws"][0][3], "Production", "credits layout: ...it is 'Production'")
	# The top floor: a line is drawn while its top is >= -20.
	at = CS.layout(nodes, -50, 640, 480, fonts, _text)
	t.eq(at["draws"][0][1], -20, "credits layout: a title whose top is at -20 is drawn")
	at = CS.layout(nodes, -51, 640, 480, fonts, _text)
	t.check(at["draws"][0][3] != "Production", "credits layout: ...at -21 it is not")
	# The loop: once the last line has gone, nothing is drawn and the scroll resets.
	at = CS.layout(nodes, -11140 + 30, 640, 480, fonts, _text)
	t.check(not at["reset"] and at["draws"][-1][3] == "Andrew Whittaker",
		"credits layout: the last line still up, no reset")
	at = CS.layout(nodes, -11140 - 21, 640, 480, fonts, _text)
	t.check(at["draws"].is_empty() and at["reset"], "credits layout: all gone -> reset to H + 1")


# --- 6. FUN_0045ec10 --------------------------------------------------------------
func _wrap(t, fonts: Dictionary) -> void:
	var f = fonts[CS.TITLE_FONT]
	var s := "Translation Co-ordination (Documentation)"
	t.eq(CS.wrap_lines(s, 640, f), [s], "credits wrap: the widest title fits 640")
	var w := int(f.measure("Translation Co-").x)
	var lines := CS.wrap_lines(s, w, f)
	t.eq(lines[0], "Translation Co-", "credits wrap: cut after the last separator taken")
	t.eq(lines[1], "ordination", "credits wrap: ...the rest continues, the space dropped")
	t.eq(CS.wrap_lines("", 640, f), [""], "credits wrap: an empty string is one empty line")
	var hard := CS.wrap_lines("Abcdefgh", int(f.measure("Abc").x), f)
	t.eq(hard[0], "Abc", "credits wrap: no separator, a hard cut keeps the char that reached W")


# The engine's own key repeat (FUN_004f1930 and FUN_0047ad90's tail), held to
# the exe by the key_repeat oracle: per frame, the events, then the last key.
func _key_repeat(t) -> void:
	const KeyRepeat = preload("res://ui/KeyRepeat.gd")
	var doc: Dictionary = t._oracle("key_repeat")
	if doc.is_empty():
		return
	var bad := []
	for c in doc["cases"]:
		var kr = KeyRepeat.new()
		var got := []
		for ev in c[0]:
			for e in ev:
				kr.on_key(int(e[0]), int(e[1]) != 0)
			kr.end_poll()
			got.append(kr.take())
		var want: Array = (c[1] as Array).map(func(v): return int(v))
		if str(got) != str(want):
			bad.append([c[0], want, got])
	t._oracle_verdict("key_repeat", doc, bad)
	# The visible rule: a held SPACE speeds the frame it went down, then the
	# fifth frame after and every frame from there; OS echoes never count.
	var kr2 = KeyRepeat.new()
	var fast := []
	kr2.on_key(KEY_SPACE, true)
	for f in range(9):
		kr2.end_poll()
		fast.append(kr2.take() == KEY_SPACE)
	t.eq(fast, [true, false, false, false, false, true, true, true, true],
		"credits: a held SPACE repeats on the 5th frame, then every frame")
	var echo := InputEventKey.new()
	echo.keycode = KEY_SPACE
	echo.pressed = true
	echo.echo = true
	t.check(not CS.is_fast_event(echo), "credits: an OS key echo is not a press")
