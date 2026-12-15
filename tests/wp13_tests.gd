extends RefCounted
#
# Work package WP13 (docs/gap-register.md, "Side panel, popups, messages and
# tooltips"): the rows closed by reading D3DPopTB.exe, each held to the
# arithmetic its doc names.

const SpellTarget = preload("res://sim/SpellTarget.gd")
const Messages = preload("res://sim/Messages.gd")
const CantGetThere = preload("res://sim/CantGetThere.gd")
const PopWorld = preload("res://sim/World.gd")


func run(t) -> void:
	_cast_hints(t)
	_bar_line(t)
	_input_lock(t)
	_box_clock(t)
	_box_exit(t)
	_tip_count(t)
	_icon_letter(t)
	_spell_tile_size(t)
	_melee_mark(t)
	_panel_rows(t)


# Needs a LIVE camera: run from run_tests.gd's _finish (test_wp13_flight).
func flight(t) -> void:
	_flight_size(t)


# WP13-03: FUN_004c24f0's Land Bridge arm raises 597 (water) and 609 (from a
# balloon) when asked for messages; the god flag raises neither. The oracle
# runs the routine with FUN_00499d90 stubbed and records what it was handed.
func _cast_hints(t) -> void:
	var doc: Dictionary = t._oracle("check_cast_hints")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var spell := int(k[0])
		var flags := int(PopWorld.CLASS_FLAGS[int(k[1])])
		var aboard := int(k[2]) != 0
		var air := int(k[3]) != 0
		var god := int(k[4]) != 0
		var ret: int = SpellTarget.check(spell, flags, aboard and not god)
		var hints: Array = SpellTarget.refusal_hints(spell, flags, aboard, air, god)
		var want: Array = []
		for h in k[6]:
			want.append([int(h[0]), int(h[1])])
		if ret != int(k[5]) or hints != want:
			bad.append([k.slice(0, 5), [int(k[5]), want], [ret, hints]])
	t._oracle_verdict("check_cast_hints", doc, bad)
	t.eq(CantGetThere.HINT_FLAG, Messages.HINT_CANT_REACH,
		"the can't-get-there hint raises Messages.HINT_CANT_REACH (0x4d9636)")


# WP13-05: FUN_00523200 picks the centre-bar text (line > caption > paused),
# and under Armageddon 0x522824 wipes the line and the "Paused" bit first.
func _bar_line(t) -> void:
	const ML = preload("res://ui/MessageLayer.gd")
	t.eq(ML.bar_line(false, true, true, false), "line", "a message line beats Paused")
	t.eq(ML.bar_line(true, true, false, false), "line",
		"...and the caption: the caption needs [0x8922ee] & 1 clear (0x52322f)")
	t.eq(ML.bar_line(true, false, true, false), "caption", "the caption beats Paused")
	t.eq(ML.bar_line(false, false, true, false), "paused", "Paused alone")
	t.eq(ML.bar_line(false, true, true, true), "",
		"under Armageddon the line and Paused are wiped every frame (0x47aa80/0x47aaa0)")
	t.eq(ML.bar_line(true, true, true, true), "caption",
		"...but the caption is not in that word and survives")


# WP13-11: what the input lock and the message box let through
# (FUN_004a9d90 / FUN_004aa1c0 / FUN_004aa4e0, sim/InputLock.gd).
func _input_lock(t) -> void:
	const IL = preload("res://sim/InputLock.gd")
	# The box beats the lock and everything else: Enter on PRESS is its OK.
	for st in [2, 3]:
		t.eq(IL.key_action(IL.KEY_ENTER, true, st, true, false, false, false, false, false),
			"box_ok", "box state %d: Enter posts 0xb0" % st)
		t.eq(IL.key_action(IL.KEY_ENTER, false, st, true, false, false, false, false, false),
			"drop", "box state %d: Enter's release does nothing" % st)
		for k in [IL.KEY_ESC, IL.KEY_SPACE, IL.KEY_OTHER]:
			t.eq(IL.key_action(k, true, st, true, true, true, false, true, false), "drop",
				"box state %d: key %d is dropped (0x4aa0cb)" % [st, k])
	t.eq(IL.mouse_action(true, false, 2, true), "box_click", "open box: a left release is 0x66")
	t.eq(IL.mouse_action(true, false, 3, true), "drop", "growing box: not even that (0x4aa4b6)")
	t.eq(IL.mouse_action(true, true, 2, true), "drop", "a press is dropped")
	t.eq(IL.mouse_action(false, false, 2, true), "drop", "the right button is dropped")
	# The lock with no box.
	t.eq(IL.key_action(IL.KEY_OTHER, true, 0, false, false, false, false, false, false), "",
		"unlocked: the ordinary key table runs")
	t.eq(IL.key_action(IL.KEY_OTHER, true, 0, true, false, true, false, false, false), "drop",
		"locked: any other key is dropped")
	t.eq(IL.key_action(IL.KEY_ESC, true, 0, true, true, false, false, true, false), "arma_end",
		"Shift+Esc ends a running Armageddon (ARMA+0x8a)")
	t.eq(IL.key_action(IL.KEY_ESC, true, 0, true, true, false, false, false, false), "unlock",
		"...else unlocks (FUN_004af1c0(1))")
	t.eq(IL.key_action(IL.KEY_ESC, true, 0, true, false, false, false, true, false), "esc",
		"plain Esc posts 0x9b")
	t.eq(IL.key_action(IL.KEY_SPACE, true, 0, true, false, false, false, false, false),
		"flyby_space", "Space before the end: only the flyby interrupt")
	t.eq(IL.key_action(IL.KEY_SPACE, true, 0, true, false, true, false, true, false),
		"results", "Space after the end, single-player, even under Armageddon: 0x5b")
	t.eq(IL.key_action(IL.KEY_SPACE, true, 0, true, false, true, true, true, false),
		"set_20", "network + Armageddon: the first press sets [0x89c669] |= 0x20")
	t.eq(IL.key_action(IL.KEY_SPACE, true, 0, true, false, true, true, true, true),
		"act_63", "...the next posts 0x63")
	t.eq(IL.mouse_action(true, false, 0, true), "drop", "locked: no click is dispatched")
	t.eq(IL.mouse_action(true, false, 0, false), "", "unlocked: clicks go on")
	# Enter's OK is the button's minus the click (0x4ab959 raises no sound).
	var m = Messages.new()
	m.open_box(0, 611)
	m.sounds.clear()
	var r: Dictionary = m.enter_ok()
	t.check(r.is_empty() and m.box_state == Messages.BOX_CLOSED and not m.game_paused
		and (m.pause_reasons & Messages.PAUSE_BOX) == 0,
		"Enter closes a box like OK: state 0, unpaused, reason 0x10 gone")
	t.eq(m.sounds.size(), 0, "...with no click sound")
	t.eq(m.enter_ok(), {}, "Enter with no box does nothing")
	m.open_box(0, 611)
	m.press_button(Messages.BTN_OK)
	t.check(m.sounds.has(Messages.SND_CLICK), "control: the OK BUTTON does click")


# Coordinator report: the "new building" flight's model drew small. Its size
# is FUN_00472da0's `x' * scale / 256` screen px per RAW shape unit, with no
# resolution term (float 0x58f48c = 1/256): pin the projected size of one raw
# unit at the peak scale through the real camera, at 720p and at 1080p.
func _flight_size(t) -> void:
	const BF = preload("res://ui/BuildingFlight.gd")
	const ML = preload("res://render/ModelLoader.gd")
	const MIds = preload("res://render/ModelIds.gd")
	t.close(BF.px_per_raw(40), 0.15625, 1e-9, "scale 40: 40/256 px per raw unit")
	t.close(BF.px_per_raw(8), 0.03125, 1e-9, "scale 8 (the start): 8/256")
	if not DirAccess.dir_exists_absolute("res://gamedata/models"):
		t.skipped += 1
		return
	var ml = ML.new()
	if not ml.load_models():
		t.skipped += 1
		return
	# The temple's and the small hut's shapes (word typerec[+0x0c] at
	# 0x5a7228 + 76*type: 95 and 107), in world 2's objects.
	for shape in [MIds.world0_index(95, 2), MIds.world0_index(107, 2)]:
		var name: String = MIds.name_of(shape)
		if not ml.has_model(name):
			continue
		for res in [Vector2i(1280, 720), Vector2i(1920, 1080)]:
			var f = BF.new()
			f.models = ml
			f.model = name
			f.gid = 5
			f.view_size = res
			f.src = res / 2
			f.vc = res / 2
			t.root.add_child(f)
			t.check(f._cam != null and f._cam.is_inside_tree(),
				"the flight camera is live (or unproject_position is a no-op)")
			f._scale = BF.SCALE_PEAK
			f._layout()
			var cam: Camera3D = f._cam
			var piv: Node3D = f._pivot
			var a := cam.unproject_position(piv.to_global(Vector3.ZERO))
			var b := cam.unproject_position(piv.to_global(Vector3(1.0, 0.0, 0.0)))
			var px_per_raw := absf(b.x - a.x) * float(f._units)
			t.close(px_per_raw, 0.15625, 0.002,
				"%s at %dx%d: one raw unit draws 40/256 px at the peak (got %.4f; the fitted 51.7 px/world unit gave %.4f)"
				% [name, res.x, res.y, px_per_raw, 51.7 * float(f._units)])
			f.free()


# WP13-08: the box's PAUSE (command 10 from FUN_004af640) toggles the level
# clock like the menu's does (FUN_0041b5c0 on each change of the paused bit),
# so "Time Taken" does not count a box-up second. Driven through Main's tick.
func _box_clock(t) -> void:
	const LS = preload("res://sim/LevelStats.gd")
	var m = load("res://Main.gd").new()
	m.messages = Messages.new()
	m.level_stats = LS.new()
	m.level_stats.timer_ms = Time.get_ticks_msec()
	m.level_stats.timer_running = true
	m.messages.open_box(0, 611)
	m._input_turn()                      # the box's first held turn: PAUSE
	t.check(not m.level_stats.timer_running, "the box's pause stops Time Taken")
	for i in range(4):
		m._input_turn()
	t.check(not m.level_stats.timer_running, "...for as long as it is up (one toggle, not one per turn)")
	m.messages.press_button(Messages.BTN_OK)
	m._sync_box_clock()                  # the next tick's first step (a bare Main cannot run one)
	t.check(m.level_stats.timer_running, "OK restarts it (command 10, 0)")
	m.free()


# WP13-08: the box's EXIT button (FUN_004af780 case 2) closes the box at once
# — no shrink back into an icon — and posts action 0x9b (the pause menu).
func _box_exit(t) -> void:
	var m = Messages.new()
	m.open_box(1, 611, 0, true)          # grown from slot 0's icon: OK closes by shrinking
	m.box_state = Messages.BOX_OPEN
	var r: Dictionary = m.press_button(Messages.BTN_EXIT)
	t.check(bool(r.get("exit", false)), "Exit asks the caller for action 0x9b")
	t.eq(m.box_state, Messages.BOX_CLOSED, "...and closes the box at once, not shrinking (0x4af9a7)")
	m.open_box(1, 611, 0, true)
	m.box_state = Messages.BOX_OPEN
	m.press_button(Messages.BTN_OK)
	t.eq(m.box_state, Messages.BOX_CLOSING, "control: OK on an icon's box shrinks it back")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains('if bool(r.get("exit", false)):\n\t\t_action_9b()'),
		"Main runs action 0x9b on the Exit result")


# WP13-10: the red tip lasts fps * 3 ITERATIONS at the measured rate.
func _tip_count(t) -> void:
	const ML = preload("res://ui/MessageLayer.gd")
	t.eq(ML.error_tip_frames(40), 120, "at the 40 fps cap: 120 iterations")
	t.eq(ML.error_tip_frames(24), 72, "at a throttled 24: 72, still three seconds")


# WP13-12: the return-zoom icon's letter is centred with C's truncating halves.
func _icon_letter(t) -> void:
	const ML = preload("res://ui/MessageLayer.gd")
	t.eq(ML.letter_pos(Rect2i(10, 20, 26, 24), 7, 9), Vector2i(19, 27),
		"(26-7)/2 = 9, (24-9)/2 = 7")
	t.eq(ML.letter_pos(Rect2i(10, 20, 4, 4), 7, 9), Vector2i(9, 18),
		"a glyph wider than the icon: (4-7)/2 = -1 (toward zero), (4-9)/2 = -2")
	var tr: Dictionary = Messages.new().type_rec(7)
	t.eq([int(tr.get("icon_kind", 0)), int(tr.get("byte_0c", 0))], [1, 82],
		"the return zoom (type 7) is icon kind 1 with byte 0x52, 'R'")


# Coordinator report "the spell icons seem big": measured against the retail
# 1.02 1080p let's play (frame at 400 s, the Convert tile, bottom row col 1):
# tile 92-93 x 96-97 screen px, glyph ink ~56 px wide. The decode gives the
# tile from the element rect (31x43 design, x W/640, y H/480) and the glyph as
# art px x W/640 on BOTH axes (panel-draw.md 1.3), so at 1080p: 93 x 96 and
# 18 art px of ink x 3 = 54. Pin both at 720p and 1080p.
func _spell_tile_size(t) -> void:
	const SP = preload("res://ui/SidePanel.gd")
	var cell: Rect2 = SP.spell_cell(1, SP.SPELL_GRID_ROWS - 1)
	t.eq(cell.size, Vector2(31, 43), "a spell cell is 31x43 design units")
	var r1080: Rect2i = SP.engine_rect(cell, Vector2i(1920, 1080))
	t.check(absi(r1080.size.x - 93) <= 1 and absi(r1080.size.y - 97) <= 1,
		"1080p: the tile is 93x97 px, as the retail capture measures (got %s)" % str(r1080.size))
	var r720: Rect2i = SP.engine_rect(cell, Vector2i(1280, 720))
	t.check(absi(r720.size.x - 62) <= 1 and absi(r720.size.y - 64) <= 1,
		"720p: 62x64 px (got %s)" % str(r720.size))
	var img := Image.load_from_file(ProjectSettings.globalize_path("res://gamedata/ui_chrome/spell_tile_370.png"))
	if img == null:
		t.skipped += 1
		return
	var ink: Rect2i = img.get_used_rect()
	var tile = load("res://ui/SpellTile.gd").new()
	tile.art_scale = 1920.0 / 640.0
	var w1080: int = tile._sc(ink.size.x)
	t.check(absi(w1080 - 56) <= 3,
		"1080p: Convert's glyph ink is %d px wide (retail ~56): icon scale W/640, not larger" % w1080)
	tile.art_scale = 1280.0 / 640.0
	t.eq(tile._sc(ink.size.x), ink.size.x * 2, "720p: the same art at x2")
	tile.free()


# WP13-19: the minimap's melee mark (category 10 model 8 -> hfx 59, blinking).
func _melee_mark(t) -> void:
	const MP = preload("res://ui/MinimapPaint.gd")
	t.eq([MP.melee_blink_on(3), MP.melee_blink_on(4), MP.melee_blink_on(7), MP.melee_blink_on(8)],
		[false, true, true, false], "on while input turn & 4: four on, four off")
	t.close(MP.melee_mark_scale(640), 1.28, 1e-6, "640 wide: a 100 px buffer, 1.28 texels per sprite px")
	t.close(MP.melee_mark_scale(1280), 0.64, 1e-6, "1280 wide: 200 px, 0.64")
	var spr := Image.create(4, 2, false, Image.FORMAT_RGBA8)
	spr.fill(Color(0, 0, 0, 0))
	spr.set_pixel(0, 0, Color(1, 0, 0, 1))
	var img := Image.create(128, 128, false, Image.FORMAT_RGB8)
	img.fill(Color(0, 0, 0))
	MP.draw_melee_marks(img, [Vector2i(10, 20)], spr, 1.0)
	# x0 = 10 - 2, row0 = row_for(20) - 1: the sprite's (0,0) lands there.
	t.eq(img.get_pixel(8, MP.row_for(20) - 1), Color(1, 0, 0), "centred: x - (w>>1), y - (h>>1)")
	var lit := 0
	for y in range(128):
		for x in range(128):
			if img.get_pixel(x, y) != Color(0, 0, 0):
				lit += 1
	t.eq(lit, 1, "colour-keyed: only the opaque texel is written")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("_draw_minimap_melees()"), "Main paints the marks with the dots")


# WP13-32 (panel-draw.md 7.2 rows 20, 21, 23).
func _panel_rows(t) -> void:
	const SP = preload("res://ui/SidePanel.gd")
	# 23: the count font is 6 when EITHER axis is under 640x480.
	t.eq([SP.count_font_small(640, 480), SP.count_font_small(600, 480),
		SP.count_font_small(640, 400), SP.count_font_small(1280, 720)],
		[false, true, true, false], "count font 6 when W < 640 OR H < 480")
	# 20: a disabled portrait (no shaman) raises no tip.
	t.eq(SP.portrait_tip(false), "", "no shaman: the portrait's +0x57 is zeroed, no tip")
	t.check(SP.portrait_tip(true) != "", "with a shaman: lang 759")
	# 21: the hover key is the gadget, not its text.
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains('["panel", panel.tip_key_at(mp)]'), "Main keys the panel's tip by gadget")
