extends RefCounted
#
# Interface rows of the decode campaign (docs/inferred-audit.md "Closed in the
# campaign", batch ui), each held to D3DPopTB.exe's own code through an oracle
# fixture. run_tests.gd's test_ui_campaign hands itself in as `t`.

const PauseMenu = preload("res://ui/PauseMenu.gd")
const MenuStyle = preload("res://ui/MenuStyle.gd")
const SidePanel = preload("res://ui/SidePanel.gd")
const MessageLayer = preload("res://ui/MessageLayer.gd")
const InfoPopup = preload("res://ui/BuildingInfoPopup.gd")
const MainScript = preload("res://Main.gd")
const ActionCursor = preload("res://ui/ActionCursor.gd")
const LevelEnd = preload("res://ui/LevelEnd.gd")
const TurnClock = preload("res://sim/TurnClock.gd")
const Messages = preload("res://sim/Messages.gd")


func run(t) -> void:
	print("\n[interface: the campaign's ui rows against the exe]")
	_slot_list_layout(t)
	_list_keys(t)
	_font_selects(t)
	_enemy_tip(t)
	_pointer_point(t)
	_start_cam_doors(t)
	_loading_text(t)
	_loading_sites(t)
	_filter_state(t)
	_planet_trig(t)
	_sprite_blend_d3d(t)
	_map_click(t)
	_unit_cell_update(t)
	_icon_letter_font(t)
	_popup_slot_marks(t)
	_slot_active(t)
	_menu_focus_kept(t)
	_head_by_cell(t)
	_swarm_colours(t)


# U1: the list box's pane and rows (FUN_0045b6e0 case 6), slot_list_layout.
func _slot_list_layout(t) -> void:
	var doc: Dictionary = t._oracle("slot_list_layout")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var rec := {"flags": int(c[3]), "fx": int(c[4]), "fy": int(c[5]),
			"anchor": [int(c[6]) & 0xffff, int(c[6]) >> 16],
			"align": [int(c[7]) & 0xffff, int(c[7]) >> 16],
			"font_slot": int(c[8]), "inset": int(c[9]), "cols": int(c[10]),
			"rows": int(c[11]), "visible": int(c[12])}
		var lay := PauseMenu.slot_list_layout(rec, Vector2i(int(c[0]), int(c[1])), 1.0, int(c[2]))
		var box: Rect2 = lay["box"]
		var ours := [int(box.position.x), int(box.end.x), int(box.position.y), int(box.end.y),
			int(lay["text_x"]), int(lay["pitch"]), int((lay["tops"] as Array)[0])]
		var eng: Array = (c as Array).slice(13, 20).map(func(v): return int(v))
		if str(ours) != str(eng):
			bad.append([(c as Array).slice(0, 13), eng, ours])
	t._oracle_verdict("slot_list_layout", doc, bad)
	# The shipped Load list at 640x480: the pane 480x192 from y 159, rows every
	# 20 px from 165 — not the old guess's 0x0b00 (16.5 px) pitch under the title.
	var load := PauseMenu.load_menus()
	var rec3 := {}
	for m in load.get("menus", []):
		if int(m["index"]) == PauseMenu.LOAD_MENU:
			for it in m["items"]:
				if int(it["type"]) == 6:
					rec3 = it
	if rec3.is_empty():
		t.skipped += 1
		return
	var l3 := PauseMenu.slot_list_layout(rec3, Vector2i(640, 480), 1.0, 20)
	t.eq([l3["box"], l3["text_x"], l3["pitch"], (l3["tops"] as Array).size(), l3["hit_end"]],
		[Rect2(80, 159, 480, 192), 86, 20.0, 9, 544],
		"slot list: menu 3's record (30x12 tiles, 9 rows) places the pane and rows (0x45ba3b)")


# The list box's keyboard (FUN_0045a500): Tab moves the menu's list focus,
# the arrows move the buttons or the focused list's row, Enter only arms the
# activation. Our PauseMenu against oracle list_keys, with the menu's items in
# menu 14's shape (title, list, three buttons).
func _list_keys(t) -> void:
	var doc: Dictionary = t._oracle("list_keys")
	if doc.is_empty():
		return
	var pm = PauseMenu.new()
	var bad: Array = []
	for c in doc["cases"]:
		var n := int(c[0])
		var shown := int(c[1])
		var focus := int(c[2])
		var key := int(c[6])
		pm._menu = PauseMenu.SAVE_MENU
		pm._items = [{"kind": "text"}, {"kind": "slot_row", "row": 0}]
		for k in range(3):
			pm._items.append({"kind": "button"})
		pm._selected = int(c[5])
		pm._list_focus[PauseMenu.SAVE_MENU] = focus >= 0
		pm._mouse_mode = true
		var sel := int(c[3])
		var top := int(c[4])
		var pick := -1
		var armed := 0
		match key:
			0x0f:
				pm._list_tab()
			0x48, 0xc8, 0x50, 0xd0:
				var d := -1 if key == 0x48 or key == 0xc8 else 1
				if pm.list_focused():
					pm._mouse_mode = false
					var st: Vector2i = PauseMenu.list_step(sel, top, n, shown, d)
					sel = st.x
					top = st.y
					pick = 0                   # _list_key_row's pick(record, 0)
				else:
					pm._step_selection(d)
			0x1c:
				pm._mouse_mode = false
				armed = 1                      # Enter: [0x749ce0] = 1, acted on next frame
		var ours := [pm._selected, 0 if pm.list_focused() else -1, sel, top, pick, armed,
			0x20 if pm._mouse_mode else 0]
		var eng: Array = (c as Array).slice(7, 14).map(func(v): return int(v))
		if str(ours) != str(eng):
			bad.append([(c as Array).slice(0, 7), eng, ours])
	t._oracle_verdict("list_keys", doc, bad)
	# The row styles (0x45bdd8 / 0x45c0a5): Load (flags 0) lights its row +0x24
	# whatever the focus; Save (0x30) lights only the row being edited — the
	# +0x24 test there needs the menu's keyboard item to be the list, which
	# Up / Down never make it.
	t.eq([PauseMenu.row_style(0, 3, 3, false), PauseMenu.row_style(0, 2, 3, false),
		PauseMenu.row_style(0x30, 3, 3, false), PauseMenu.row_style(0x30, 5, 3, true)],
		[2, 0, 0, 2], "list keys: Load lights +0x24's row, Save only the edited row")
	# The Save list opens with no row lit; the Load list with row +0x24 (0 the
	# first time, and the last row chosen after that).
	pm._doc = PauseMenu.load_menus()
	if pm.has_data():
		pm.slot_source = func(for_load: bool) -> Array:
			var out: Array = []
			for i in range(1, (9 if for_load else 8) + 1):
				out.append({"slot": i, "name": "G%d" % i if i < 3 else "", "used": i < 3})
			return out
		pm._open_menu(PauseMenu.SAVE_MENU)
		var lit := []
		for i in range(pm._items.size()):
			if String(pm._items[i].get("kind", "")) == "slot_row" and pm._row_style(i, pm._items[i]) == 2:
				lit.append(i)
		t.eq(lit, [], "list keys: the Save list opens with no row lit")
		pm._list_tab()
		pm._list_key_row(1)
		t.check(pm._editing and pm.picked_slot == 2,
			"list keys: Tab, then Down on the Save list opens row 1's name (pick(record, 0))")
		pm._open_menu(PauseMenu.LOAD_MENU)
		var lit3 := []
		for i in range(pm._items.size()):
			if String(pm._items[i].get("kind", "")) == "slot_row" and pm._row_style(i, pm._items[i]) == 2:
				lit3.append(int(pm._items[i]["row"]))
		t.eq(lit3, [0], "list keys: the Load list opens with row 0 lit (+0x24 starts 0)")
	pm.free()


# U2: the overlay drawers' font selects (oracle font_selects) and the count
# digit's width font with the panel hidden: the previous frame's last select.
func _font_selects(t) -> void:
	var doc: Dictionary = t._oracle("font_selects")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var g := (c as Array).map(func(v): return int(v))
		var ours := -1
		match g[0]:
			0:
				ours = 3 if MessageLayer.bar_selects(g[1] != 0, g[2], g[3], g[4] != 0) else -1
			1:
				ours = 4 if MessageLayer.box_selects(g[1]) else -1
			2:
				ours = MessageLayer.TIMER_FONT if MessageLayer.timer_shown(g[1] != 0, g[2]) else -1
			3:
				ours = 3 if LevelEnd.caption_on(g[1], g[2] != 0, g[3] != 0, g[4] != 0) else -1
			4:
				ours = 3 if MessageLayer.demo_caption_on(g[1] != 0, 4 * g[2]) else -1
		if ours != g[5]:
			bad.append([g.slice(0, 5), g[5], ours])
	t._oracle_verdict("font_selects", doc, bad)
	# The sequence. Panel hidden, no tip: the measure reads the previous frame's
	# last select — the cursor's own f00t1, or a drawer after the pointer.
	var f1 := ActionCursor.frame_fonts([-1, -1, -1, -1], 1, true, [-1, -1, -1, -1, -1])
	var f2 := ActionCursor.frame_fonts([-1, -1, -1, -1], f1.y, true, [-1, -1, 3, -1, -1])
	var f3 := ActionCursor.frame_fonts([-1, -1, -1, -1], f2.y, true, [-1, -1, -1, -1, -1])
	t.eq([f1, f2, f3], [Vector2i(1, 1), Vector2i(1, 3), Vector2i(3, 1)],
		"font frame: panel hidden, a message line one frame shifts the NEXT frame's measure to its font")
	var f4 := ActionCursor.frame_fonts([4, 3, -1, -1], 1, true, [-1])
	t.eq(f4.x, 3, "font frame: the tooltip bar after the panel's count paint wins at the measure")
	var f5 := ActionCursor.frame_fonts([4, -1, 3, -1], 1, true, [-1])
	t.eq(f5.x, 3, "font frame: the WON / LOST caption selects after the bar (0x523a85)")


# U11: a person's help-tip text (FUN_004f0f90's person case): every enemy
# person subtype 1..7 has one, so resting on him restarts the count.
func _enemy_tip(t) -> void:
	var doc: Dictionary = t._oracle("enemy_tip")
	if doc.is_empty():
		return
	var mdoc = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/messages.json"))
	var tab: Array = mdoc["thing_tips"]["person"] if mdoc is Dictionary else []
	var bad: Array = []
	for c in doc["cases"]:
		var g := (c as Array).map(func(v): return int(v))
		if g[3] != 0:
			continue                           # a network game (not ours)
		var ours := Vector2i(int(tab[g[0]][0]) if tab[g[0]] is Array else int(tab[g[0]]), 0)
		if tab[g[0]] is Array:
			ours = Messages.tip_entry(tab[g[0]], g[1] != g[2])
		if [ours.x, ours.y] != [g[4], g[5]]:
			bad.append([g.slice(0, 4), g.slice(4, 6), [ours.x, ours.y]])
	t._oracle_verdict("enemy_tip", doc, bad)


# U11: the pointer's world point [0x87cae2] (FUN_0046e250), which the local
# player's spell-range test measures to.
func _pointer_point(t) -> void:
	var doc: Dictionary = t._oracle("pointer_point")
	if doc.is_empty():
		return
	const Buildings = preload("res://sim/Buildings.gd")
	var none := Vector2i(-1, -1)
	var bad: Array = []
	for c in doc["cases"]:
		var kind := String(c[0])
		var g := (c as Array).slice(1).map(func(v): return int(v))
		var pos := Vector2i(g[3], g[4])
		var person := pos if kind.begins_with("person") or kind == "enemy_vehicle" else none
		var aboard := Vector2i(g[5], g[6]) if kind == "person_vehicle" else none
		var model := none
		if kind == "building":
			model = Buildings.corner_units(g[7], g[8], g[9], g[10], g[14], g[15])
		elif kind == "scenery" or kind == "vehicle":
			model = pos
		var ground := Vector2i(g[1], g[2]) if g[0] != 0 else none
		var ours: Vector2i = MainScript.pointer_point(person, aboard, model, ground)
		var on := 4 if ours.x >= 0 else 0
		var eng := [g[11], g[12], g[13]]
		# With no pick at all the engine leaves its stale point; only the flag counts.
		var mine := [ours.x, ours.y, on] if on != 0 else [g[11], g[12], 0]
		if str(mine) != str(eng):
			bad.append([kind, eng, mine])
	t._oracle_verdict("pointer_point", doc, bad)
	# The overview's right release reads the previous frame's globe pick
	# (0x41ecc0 in the draw; the input poll 0x4aa6e8 runs before it).
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("var r: Array = _ov_pick_at(pos) if from_pos else _ov_last_pick")
		and src.contains("_ov_last_pick = _ov_pick_at(get_viewport().get_mouse_position())"),
		"overview: a right release uses the last drawn frame's pick, not the release point")


# U9: every door out of the globe is FUN_0041d4b0's (refused while the start
# sequence's zoom / ease runs) or the globe pick (refused while zooming), so
# nothing can cancel the sequence and Main gates each door on it.
func _start_cam_doors(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var inst := src.substr(src.find("func _ov_instant("), 900)
	var leave_at := inst.find("_exit_overview()")
	var gate_at := inst.find("if _start_cam != null:\n\t\treturn              # 0x41d4b3")
	t.check(gate_at >= 0 and gate_at < leave_at,
		"start camera: the instant leave refuses during the sequence (0x41d4b3)")
	var tog := src.substr(src.find("func _toggle_overview("), 500)
	t.check(tog.contains("if _start_cam != null:"), "start camera: the toggle refuses during the sequence")
	t.check(not src.contains("cancelled (overview left)"),
		"start camera: no 'player left the globe' cancel (the engine has no such exit)")


# U12: the loading screen's "Loading..." line (FUN_00522c00): drawn only for
# a non-zero argument, at text_origin, palette 0xfe then 0xff one pixel down-right.
func _loading_text(t) -> void:
	var doc: Dictionary = t._oracle("loading_text")
	if doc.is_empty():
		return
	const LoadingScreen = preload("res://ui/LoadingScreen.gd")
	var bad: Array = []
	for c in doc["cases"]:
		var g := (c as Array)
		if int(g[3]) == 0:
			continue                           # no logo mask: ours always has one
		var ours: Array = []
		if int(g[2]) != 0:
			var o: Vector2i = LoadingScreen.text_origin(int(g[0]), int(g[1]), int(g[4]), int(g[5]))
			ours = [[o.x, o.y, 0xfe], [o.x + 1, o.y + 1, 0xff]]
		if str(ours) != str((g[6] as Array).map(func(d): return (d as Array).map(func(v): return int(v)))):
			bad.append([g.slice(0, 6), g[6], ours])
	t._oracle_verdict("loading_text", doc, bad)


# U12: every call site of the wrapper 0x5231c0 and its text byte, as the
# site's own instructions hand it (oracle loading_sites): LoadingScreen.SITES
# must list all 18 and agree on each flag.
func _loading_sites(t) -> void:
	var doc: Dictionary = t._oracle("loading_sites")
	if doc.is_empty():
		return
	const LoadingScreen = preload("res://ui/LoadingScreen.gd")
	var bad: Array = []
	for c in doc["cases"]:
		var site := int(c[0])
		var log: Array = c[1]
		var want := int(log[log.size() - 1]) != 0 if not log.is_empty() else false
		if not LoadingScreen.SITES.has(site) or LoadingScreen.text_at(site) != want:
			bad.append(["0x%x" % site, log, LoadingScreen.SITES.get(site)])
	if LoadingScreen.SITES.size() != (doc["cases"] as Array).size():
		bad.append(["SITES lists %d, the exe has %d" % [LoadingScreen.SITES.size(), (doc["cases"] as Array).size()]])
	t._oracle_verdict("loading_sites", doc, bad)


# U12: the Filtering option on a generic card (oracle filter_state): Off
# point-samples every command, Bilinear only those with their own bit 0x20 —
# so the world shaders (terrain, models, sky) filter on Bilinear and
# point-sample on Off, the models included (they were always point-sampled).
func _filter_state(t) -> void:
	var doc: Dictionary = t._oracle("filter_state")
	if doc.is_empty():
		return
	const Settings = preload("res://Settings.gd")
	var bad: Array = []
	for c in doc["cases"]:
		if int(c[0]) == 1:
			continue                          # PowerVR: frame-wide, not ours
		var per: Array = c[6]
		var engine_point := int(per[0]) == 1 and int(per[1]) == 1
		var engine_linear := int(per[0]) == 2 and int(per[1]) == 2
		var ours := Settings.nfilt(int(c[1]), int(c[2]) != 0)
		if not (engine_point or engine_linear) or ours != engine_point:
			bad.append([c.slice(0, 3), per, ours])
	t._oracle_verdict("filter_state", doc, bad)
	for path in ["res://render/model.gdshader", "res://render/sky_backdrop.gdshader",
			"res://render/terrain.gdshader"]:
		var code: String = (load(path) as Shader).code
		t.check(code.contains("uniform bool tex_point"), "%s takes the Filtering option (tex_point)" % path)
	t.check((load("res://render/model.gdshader") as Shader).code.contains(
		"uniform sampler2D atlas : source_color, filter_linear;"),
		"model faces filter bilinearly on Bilinear (no own bit 0x20)")
	var ML = load("res://render/ModelLoader.gd")
	if not FileAccess.file_exists(ML.OBJ_PATH):
		return
	var ml = ML.new()
	ml.load_models()
	for on in [true, false]:
		ml.set_tex_point(on)
		var all := true
		var n := 0
		for m in ml.materials():
			if m.shader != null and m.shader.resource_path == ML.MODEL_SHADER:
				n += 1
				if bool(m.get_shader_parameter("tex_point")) != on:
					all = false
		t.check(n > 0 and all, "every model.gdshader material takes tex_point = %s" % on)


# U6: the planet select's cos / sin tables (0x41106d..0x4110a2), bit for bit.
func _planet_trig(t) -> void:
	var doc: Dictionary = t._oracle("planet_trig")
	if doc.is_empty():
		return
	const PlanetSelect = preload("res://ui/PlanetSelect.gd")
	var bad: Array = []
	for c in doc["cases"]:
		var v: Vector2 = PlanetSelect.trig_entry(int(c[0]))
		var b := PackedFloat32Array([v.x, v.y]).to_byte_array()
		var ours := [b.decode_u32(0), b.decode_u32(4)]
		if ours != [int(c[1]), int(c[2])]:
			bad.append([c[0], [c[1], c[2]], ours])
	t._oracle_verdict("planet_trig", doc, bad)


# U8: D3D render flag 8 / 0x10 for a 2D sprite (FUN_004f95a0 0x4f960a..), and
# every ghosted panel surface at its 85/255.
func _sprite_blend_d3d(t) -> void:
	var doc: Dictionary = t._oracle("sprite_blend_d3d")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var ours := MenuStyle.d3d_sprite_blend(int(c[0]), int(c[1]) != 0, int(c[2]))
		var eng := [int(c[3]), int(c[4])]
		if ours != eng:
			bad.append([[c[0], c[1], c[2]], eng, ours])
	t._oracle_verdict("sprite_blend_d3d", doc, bad)
	t.eq(int(doc.get("compiled_alpha", -1)), MenuStyle.D3D_GHOST_ALPHA_BYTE,
		"sprite_blend_d3d: [0x5d570c] is 0x55 as compiled")
	t.check(is_equal_approx(SidePanel.EMPTY_CELL_FADE, 85.0 / 255.0)
		and is_equal_approx(PauseMenu.LIST_PANE_ALPHA, 85.0 / 255.0),
		"ghost: the panel's empty cells and the menu list pane draw at 85/255, not ghost0's 0.34")


# U3: the minimap click's disc test and what it gates (D3D FUN_00451150).
func _map_click(t) -> void:
	var doc: Dictionary = t._oracle("map_click")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var x := int(c[0])
		var y := int(c[1])
		var sz := Vector2(int(c[2]), int(c[3]))
		var hit := SidePanel.map_hit(Vector2(int(c[4]) - x, int(c[5]) - y), sz)
		var eng_hit := int(c[6]) != 0
		var warp: Array = c[7]
		var ok := hit == eng_hit and (warp.is_empty() != eng_hit)
		if eng_hit:
			# the warp target, which map_fire computes the same way
			ok = ok and int(warp[0]) == x + (int(sz.x) >> 1) \
				and int(warp[1]) == y + (int(sz.y) >> 1) + 1 \
				and (c[8] as Array).map(func(v): return int(v)) == [0, 0x64, 1]
		if not ok:
			bad.append([(c as Array).slice(0, 6), [c[6], c[7], c[8]], hit])
	t._oracle_verdict("map_click", doc, bad)


# U3: the units-row cell's update (D3D FUN_004a1170).
func _unit_cell_update(t) -> void:
	var doc: Dictionary = t._oracle("unit_cell_update")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var st := SidePanel.unit_cell_state(int(c[2]), int(c[1]), int(c[3]) != 0)
		var eng := [int(c[4]) != 0, int(c[5]) != 0, int(c[6]) != 0]
		if st != eng:
			bad.append([(c as Array).slice(0, 4), eng, st])
	t._oracle_verdict("unit_cell_update", doc, bad)


# U4: the message icon's letter font (D3D FUN_0049f9c0 selects font 4).
func _icon_letter_font(t) -> void:
	var doc: Dictionary = t._oracle("icon_letter_font")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		if String(c[0]) == "select" and int(c[2]) != MessageLayer.ICON_FONT:
			bad.append([c[0], c[1], int(c[2]), MessageLayer.ICON_FONT])
		if String(c[0]) == "letter" and int(c[2]) != 0:
			bad.append([c[0], c[1], "selects a font", "none"])
	t._oracle_verdict("icon_letter_font", doc, bad)
	t.eq(int(doc["cases"][0][3]), 0x591688, "icon_letter_font: the plain driver (draw-char drops the colour)")


# U7: the popup slot's hovered patch and selected arrow (D3D 0x5066cc / 0x506780).
func _popup_slot_marks(t) -> void:
	var doc: Dictionary = t._oracle("popup_slot_marks")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var gx := int(c[0])
		var gy := int(c[1])
		if int(c[2]) != InfoPopup.SLOT_W or int(c[3]) != InfoPopup.SLOT_GLYPH_H:
			continue                     # the shipped slot only: W 16, H 23
		var r := InfoPopup.hover_patch_rect(gx, gy)
		var a := InfoPopup.selected_arrow_pos(gx, gy, 9)
		var eng_r: Array = (c[5] as Array).map(func(v): return int(v))
		var eng_a: Array = (c[7] as Array).map(func(v): return int(v))
		var ok := eng_r == [r.position.x, r.position.y, r.end.x, r.end.y] \
			and eng_a == [a.x, a.y, 53] and int(c[4]) == 0x9a and int(c[6]) == 0
		if not ok:
			bad.append([[gx, gy], [c[4], c[5], c[7]], [r, a]])
	t._oracle_verdict("popup_slot_marks", doc, bad)
	t.check(InfoPopup.HOVER_PATCH == InfoPopup.CELL_FILL and is_equal_approx(InfoPopup.HOVER_PATCH.a, 1.0),
		"popup: the hovered patch is the cell's own 0x9a, opaque (flag 0x10 cleared at 0x50644e)")


# U10: the slot-active byte +0xc20 at level load (D3D FUN_0042b7f0 / 0x42b660).
func _slot_active(t) -> void:
	var doc: Dictionary = t._oracle("slot_active")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var n := int(c[0])
		var ours: Array = []
		for p in range(4):
			ours.append(1 if MainScript.slot_active(p, n) else 0)
		var eng: Array = (c as Array).slice(1, 5).map(func(v): return int(v))
		if ours != eng:
			bad.append([n, eng, ours])
	t._oracle_verdict("slot_active", doc, bad)


# Menu record +0x10 (the keyboard item) is written only by FUN_00459f40 (front
# end entry, 0x45a2df) and the keyboard (0x45aa2c); FUN_0045a3c0 never resets
# it, so a menu reopens on the item the keyboard left it on.
# menu-system.md 6.1, ui/MenuFocus.gd.
func _menu_focus_kept(t) -> void:
	const MenuFocus = preload("res://ui/MenuFocus.gd")
	var doc := PauseMenu.load_menus()
	if doc.is_empty():
		print("  SKIP: menu focus, no menus.json")
		return
	MenuFocus.reset()
	var pm = PauseMenu.new()
	pm._doc = doc
	pm.open({"level_no": 1})
	t.eq(pm._selected, 0, "menu focus: a fresh front end visit starts on Continue Game")
	pm._step_selection(1)
	pm._step_selection(1)
	var left: int = pm._selected
	pm.close()
	pm.open({"level_no": 1})
	t.eq(pm._selected, left, "menu focus: ESC again reopens the pause menu on the item the keyboard left")
	pm._activate(4)                       # Restart Level: menu 17
	t.eq(pm._selected, 1, "menu focus: a menu never opened this visit starts on its first item")
	pm._step_selection(1)
	var yes_no: int = pm._selected
	pm._back()
	t.eq(pm._selected, left, "menu focus: Back to menu 16 keeps its item too")
	pm._activate(4)
	t.eq(pm._selected, yes_no, "menu focus: menu 17 kept its own")
	# The mouse never writes +0x10.
	pm._back()
	pm._mouse_mode = true
	pm._hover = 0
	pm.close()
	pm.open({"level_no": 1})
	t.eq(pm._selected, left, "menu focus: hovering does not move the kept item")
	# Entering the front end (FUN_00458790) puts every menu back on its first.
	MenuFocus.reset()
	pm.close()
	pm.open({"level_no": 1})
	t.eq(pm._selected, 0, "menu focus: the front end's set-up resets every menu")
	pm.free()
	MenuFocus.reset()


# The pointer classifier's head (0x4373df..0x43745c, flag 0x800): a head
# standing ON the pointer's cell, its trigger active; the pointer cell is the
# resolved one, so the head's own model finds it too (0x46e3aa). A neighbouring
# cell is OURS and Ascension-only (Main._pointer_flags).
func _head_by_cell(t) -> void:
	const WorshipS = preload("res://sim/Worship.gd")
	var m = load("res://Main.gd").new()
	var w = WorshipS.new()
	w.triggers = [{"id": 7, "active": true}, {"id": 8, "active": false}]
	w.heads = {0: {"cell": Vector2i(40, 40), "trigger": 7},
		1: {"cell": Vector2i(127, 3), "trigger": 8}}
	m.worship = w
	t.eq(m._head_on_cell(Vector2i(40, 40)), 0, "head pick: the head on the pointer cell")
	t.eq(m._head_on_cell(Vector2i(41, 40)), -1, "head pick: not one a cell away (Faithful)")
	t.eq(m._head_on_cell(Vector2i(127, 3)), -1, "head pick: not one whose trigger is inactive")
	w.triggers[1]["active"] = true
	t.eq(m._head_on_cell(Vector2i(-1, 131)), 1, "head pick: the cell wraps")
	var src: String = (load("res://Main.gd") as GDScript).source_code
	t.check(src.contains("var hs := _head_on_cell(cell)\n\t\t\t\tif hs < 0 and a == null and not pf_pile:\n\t\t\t\t\ths = _head_at_screen(screen_pos)"),
		"head pick: the head's own model (the resolved pointer cell, 0x46e3aa) also finds it")
	t.check(src.contains("if hs < 0 and rules() == \"ascension\":\n\t\t\t\t\ths = worship.head_near(cell)"),
		"head pick: only the Ascension rules add a head a cell away")
	m.free()


# An insect's +0x8a is a palette index (0x510f3a..0x510f55): the owner's
# [0x5a89ca + 5 * owner] (218 / 242 / 236 / 226) one time in sixteen, else
# the named BLACK. Checked against the level palette's own pixels.
func _swarm_colours(t) -> void:
	const MinimapPaint = preload("res://ui/MinimapPaint.gd")
	t.eq(MainScript.SWARM_TRIBE_INDEX, [218, 242, 236, 226],
		"swarm colours: the table at 0x5a89ca, stride 5")
	if not MinimapPaint.load_theme("0"):
		print("  SKIP: swarm colours, no palette_0.png")
		return
	var img := Image.load_from_file(ProjectSettings.globalize_path("res://gamedata/landscape/palette_0.png"))
	var bad := []
	for owner in range(4):
		var idx: int = [218, 242, 236, 226][owner]
		var want := img.get_pixel(idx % img.get_width(), idx / img.get_width())
		var got: Color = MainScript.swarm_colour(owner, true, "0")
		if not got.is_equal_approx(Color(want.r, want.g, want.b, 1.0)):
			bad.append([owner, idx, got, want])
	t.eq(bad, [], "swarm colours: each tribe's insect is its palette entry")
	t.eq(MainScript.swarm_colour(2, false, "0"), SidePanel.named_colour(1, "0"),
		"swarm colours: the other fifteen in sixteen are the named BLACK")
