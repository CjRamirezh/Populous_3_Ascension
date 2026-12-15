extends RefCounted
#
# The Undiscovered Worlds FRONT END (D3DPopTBUW.exe's own, decoded in
# docs/formats/menu-system.md §13; tools/convert_uw_front_end.py ->
# gamedata/uw_frontend.json; ui/TitleScreen.gd's `uw` mode), held to the
# uw_* oracle fixtures (tools/oracle_cases.py runs the UW exe's routines):
#
#   1. the record decode: 22 menus, the field diff against the base records
#      (menu 0's added Single Level, the value items' align 1 -> 3, the
#      Options tab spacing, menu 8's swapped rows);
#   2. menu 0's on-open (uw_menu0_open): what ours shows, and where, equals
#      what 0x4fddd0 leaves visible; Quit became OURS Back;
#   3. the Single Level list (uw_level_list, uw_level_name): twelve rows,
#      numbered 01..12, in the campaign order, labelled as the formatter labels;
#   4. the re-entry rule (uw_fe_reentry): a finished level returns to menu 15;
#   5. navigation: base title -> UW menu 0 -> each item -> back to the base;
#   6. Load lists only MDSGAM, the base lists only SAVGAM, and a Single Level
#      start never touches the base campaign's progress.
#
# run_tests.gd's test_uw_front_end hands itself in as `t`.

const TitleScreen = preload("res://ui/TitleScreen.gd")
const SaveGame = preload("res://sim/SaveGame.gd")
const Campaign = preload("res://sim/Campaign.gd")
const ExeRules = preload("res://sim/ExeRules.gd")

const DIR := "user://uw_fe_test"


class Holder extends RefCounted:
	var n := 7


func run(t) -> void:
	print("\n[Undiscovered Worlds front end: records, menu 0, Single Level, Load]")
	t.eq(TitleScreen.uw_reentry_menu(false, 0), [15, 0], "re-entry: a later entry opens menu 15")
	t.eq(TitleScreen.uw_reentry_menu(false, 1), [-1, 0], "re-entry: the first entry spends the flag")
	t.eq(TitleScreen.uw_reentry_menu(true, 0), [-1, 0], "re-entry: a network game stays on the title")
	t.eq(TitleScreen.pane_frame(0, 0, 30, 16), 1, "pane: top-left frame 1")
	if not TitleScreen.uw_have_data():
		t.skipped += 1
		print("  SKIP: no gamedata/uw_frontend.json — run tools/convert_uw_front_end.py")
		return
	var fe := TitleScreen.load_json(TitleScreen.UW_FE_PATH)
	_records(t, fe)
	_menu0(t, fe)
	_single_level(t, fe)
	_reentry(t)
	_pane(t)
	_saves(t)


# The live part (run_tests.gd runs it after the tree is up, like
# test_pick_ray_camera): a TitleScreen in the tree, driven item by item.
func run_nav(t) -> void:
	print("\n[Undiscovered Worlds front end: navigation]")
	if not TitleScreen.uw_have_data():
		t.skipped += 1
		return
	_navigation(t)
	_base_navigation(t)
	_title_slots(t)


static func _ints(a) -> Array:
	var out: Array = []
	for v in a:
		out.append(int(v))
	return out


static func perturbable_menu0(fe: Dictionary) -> Array:
	var menus := TitleScreen.uw_as_base(fe.get("menus", []), fe.get("callback_twins", {}))
	return TitleScreen.uw_menu0_items(menus[0].get("items", []), fe.get("menu0_open", {}),
		{"328": "Back"}, fe.get("version_label", {}))


# --- 1. the records ------------------------------------------------------------
func _records(t, fe: Dictionary) -> void:
	var menus: Array = fe.get("menus", [])
	t.eq(menus.size(), 22, "records: the UW menu table holds 22 menus, as the base")
	t.eq((menus[0]["items"] as Array).size(), 12, "records: UW menu 0 has 12 items (base 11)")
	var diff: Array = fe.get("base_diff", [])
	var added: Array = diff.filter(func(d): return String(d["field"]) == "*added*")
	t.eq(added.size(), 1, "records: one item added in the whole table")
	t.eq([int(added[0]["menu"]), int(added[0]["item"]), String(added[0]["uw"])],
		[0, 11, "Single Level"], "records: ...menu 0's twelfth, Single Level")
	var sl: Dictionary = menus[0]["items"][11]
	t.eq([int(sl["type"]), int(sl["submenu"]), int(sl["string_id"])], [4, 15, 312],
		"records: Single Level opens menu 15 (type 4), lang 312")
	var aligns: Array = diff.filter(func(d): return String(d["field"]) == "align")
	t.eq(aligns.size(), 30, "records: the '1 -> 3' byte is align.x of 30 value items")
	var al_ok := 0
	for d in aligns:
		if _ints(d["base"]) == [1, 0] and _ints(d["uw"]) == [3, 0] and int(d["type"]) in [8, 10, 11, 12]:
			al_ok += 1
	t.eq(al_ok, aligns.size(), "records: ...every one 1 -> 3, on a value item")
	var fx: Array = diff.filter(func(d): return String(d["field"]) == "fx")
	t.eq(fx.size(), 4, "records: four fx changes (the Game and Graphics tabs)")
	var fx_ok := 0
	for d in fx:
		if int(d["menu"]) == 13 and absi(int(d["uw"])) == 17408 and absi(int(d["base"])) == 15360:
			fx_ok += 1
	t.eq(fx_ok, fx.size(), "records: ...tabs at +-170 px instead of +-150")
	var fy: Array = diff.filter(func(d): return String(d["field"]) == "fy")
	t.eq(fy.size(), 2, "records: menu 8's Force 640x480 and Forge World swap rows")
	t.eq(diff.size(), 1 + 30 + 4 + 2, "records: nothing else differs (37 diffs)")
	# Every address of the records the UW front end opens maps to a base twin,
	# so the base model (CALLBACK_ACTION, OptionsModel) acts on them.
	var tw: Dictionary = fe.get("callback_twins", {})
	var missing: Array = []
	for m in [1, 3, 13, 15]:
		for r in menus[m]["items"]:
			for f in TitleScreen.UW_ADDR_FIELDS:
				if r.has(f) and String(r[f]) != "0x00000000" and tw.get(String(r[f]), null) == null:
					missing.append("%d:%s" % [m, String(r[f])])
	t.eq(missing, [], "records: menus 1, 3, 13, 15 have a base twin for every code address")
	var mapped := TitleScreen.uw_as_base(menus, tw)
	t.eq(String(mapped[15]["items"][2]["callback"]), TitleScreen.SINGLE_LEVEL_START,
		"records: Single Level's Start (UW 0x4ff5e0) is the base 0x4c46f0")
	t.eq(TitleScreen.action_for(TitleScreen.uw_item(mapped[15]["items"][2])), "uw_single_level",
		"records: ...and starts the picked level")
	t.eq(TitleScreen.action_for(TitleScreen.uw_item(mapped[3]["items"][2])), "uw_load_slot",
		"records: Load's Load button loads the row")
	t.eq(TitleScreen.action_for(TitleScreen.uw_item(mapped[15]["items"][3])), "back",
		"records: Back is the shared back (0x4fe400 = 0x4c3970)")
	t.eq(String(fe["version_label"]["date"]), "Feb 19 1999", "records: the UW build stamp")


# --- 2. menu 0 -------------------------------------------------------------------
func _menu0(t, fe: Dictionary) -> void:
	var items := perturbable_menu0(fe)
	# Record order is queue order; the screen order is by row.
	items.sort_custom(func(a, b): return int(a["fy"]) < int(b["fy"]))
	var texts: Array = items.map(func(it): return String(it["text"]))
	t.eq(texts, ["Single Level", "Load Game", "Multiplayer", "Options", "Back",
		"Version 1.02 @ Feb 19 1999 11:11:36"],
		"menu 0: Single Level, Load Game, Multiplayer, Options, Back (OURS), version line")
	var back: Dictionary = items[4]
	t.eq([String(back.get("ours", "")), TitleScreen.action_for(back)], ["uw_back", "uw_back"],
		"menu 0: Back is ours and leaves for the base title")
	var doc: Dictionary = t._oracle("uw_menu0_open")
	if doc.is_empty():
		return
	# The engine's result for menu 0 with nothing pre-set: visible buttons
	# (flags & 3 == 0, types 4/5) in fy order, against ours.
	var eng: Array = []
	var base_rows := 0
	for c in doc["cases"]:
		if String(c[0]) == "D3DPopTBUW.exe" and int(c[1]) == 0x13:
			for row in c[2]:
				if int(row[1]) in [4, 5] and int(row[2]) == 0:
					eng.append([int(row[0]), int(row[3])])
		if String(c[0]) == "D3DPopTB.exe" and int(c[1]) == 0x13:
			for row in c[2]:
				if int(row[1]) in [4, 5] and int(row[2]) == 0:
					base_rows += 1
	eng.sort_custom(func(a, b): return a[1] < b[1])
	var ours: Array = items.filter(func(it): return int(it["type"]) in [4, 5])
	t.eq(ours.size(), eng.size(), "menu 0: as many buttons as the on-open leaves visible (oracle)")
	var same := 0
	for i in range(mini(ours.size(), eng.size())):
		if int(ours[i]["fy"]) == int(eng[i][1]):
			same += 1
	t.eq(same, eng.size(), "menu 0: each at the row 0x4fddd0 writes (0x4aaa + 0x1000 k)")
	t.eq(base_rows, 9, "menu 0: the base on-open, run the same way, leaves all nine buttons")
	var hidden := 0
	for c in doc["cases"]:
		if String(c[0]) == "D3DPopTBUW.exe":
			for row in c[2]:
				if int(row[0]) in [1, 2, 6, 7, 8] and int(row[2]) == 3:
					hidden += 1
	t.eq(hidden, 25, "menu 0: New Game, Tutorial, Rolling Demo, Credits, Coming Soon hidden whatever the flags were")


# --- 3. the Single Level list ------------------------------------------------------
func _single_level(t, fe: Dictionary) -> void:
	var rows := TitleScreen.uw_single_levels(fe)
	t.eq(rows.size(), 12, "single level: twelve rows")
	t.eq(rows.map(func(r): return int(r["number"])), range(1, 13), "single level: numbered 01..12")
	t.eq(rows.map(func(r): return int(r["level"])), Campaign.UW_ORDER,
		"single level: in the campaign order (the scan's remap)")
	t.eq([String(rows[0]["text"]), String(rows[11]["text"])],
		["01 : Aftermath", "12 : Natural Disaster"], "single level: labelled '%02d : name'")
	var uw_names: Array = TitleScreen.load_json("res://gamedata/lang00UW.json").get("strings", [])
	var doc: Dictionary = t._oracle("uw_level_list")
	if not doc.is_empty():
		var got: Array = []
		for c in doc["cases"]:
			var text := String(c[2])
			var at := text.find("S50")
			if at >= 0:
				var sid := int(text.substr(at + 1))
				text = text.substr(0, at) + String(uw_names[sid - 5000])
			got.append([int(c[1]), text])
		var want: Array = rows.map(func(r): return [int(r["level"]), String(r["text"])])
		t.eq(got, want, "single level: the exe's scan + fill, run, gives the same twelve rows")
		t.eq(int(doc["selected"]), int(rows[0]["level"]), "single level: the first row starts selected")
	var nm: Dictionary = t._oracle("uw_level_name")
	if not nm.is_empty():
		var cases: Dictionary = fe["single_level"]["formatter"]["cases"]
		var bad := 0
		var n := 0
		for c in nm["cases"]:
			var lvl := int(c[0])
			var want := ""
			var al := 1
			if cases.has(str(lvl)):
				var k: Array = cases[str(lvl)]
				al = 0
				want = ("S%d" % int(k[1])) if k[0] == null else ("%02d : S%d" % [int(k[0]), int(k[1])])
			n += 1
			if String(c[2]) != want or int(c[1]) != al:
				bad += 1
		t.eq(bad, 0, "single level: the formatter's %d cases equal the converter's table" % n)


# --- 4. re-entry -------------------------------------------------------------------
func _reentry(t) -> void:
	var doc: Dictionary = t._oracle("uw_fe_reentry")
	if doc.is_empty():
		return
	var bad := 0
	for c in doc["cases"]:
		var r := TitleScreen.uw_reentry_menu(int(c[0]) != 0, int(c[1]))
		var opened: Array = c[2]
		var want := int(opened[0]) if not opened.is_empty() else -1
		if int(r[0]) != want or int(r[1]) != int(c[3]):
			bad += 1
	t.eq(bad, 0, "re-entry: uw_reentry_menu equals 0x46e6ac run in Unicorn, all four flag pairs")


# --- the list pane ---------------------------------------------------------------
func _pane(t) -> void:
	var got: Array = []
	for r in [0, 1, 15]:
		var row: Array = []
		for c in [0, 1, 2, 28, 29]:
			row.append(TitleScreen.pane_frame(c, r, 30, 16))
		got.append(row)
	t.eq(got, [[1, 2, 3, 3, 4], [10, 0, 0, 0, 5], [6, 7, 8, 8, 9]],
		"pane: FUN_00459580's 9-slice (corners, parity edges, fill)")


# --- 5. navigation -------------------------------------------------------------------
func _navigation(t) -> void:
	TitleScreen.boot_done = true
	TitleScreen.uw_mode = false
	var ts = TitleScreen.new()
	t.root.add_child(ts)
	ts._loading = Control.new()           # launch picks emit at once (no frames)
	ts.slot_source = func(_l): return [{"slot": 1, "name": "uw one", "used": true,
		"path": "user://x/MDSGAM01.sav"}]
	var got: Array = []
	ts.chosen.connect(func(a): got.append(a))
	t.check(not ts.uw and ts.current_menu() == 0, "nav: the base title opens on its menu 0")
	var entry := _find(ts, TitleScreen.UW_CALLBACK)
	t.check(entry >= 0, "nav: the base menu 0 carries the Undiscovered Worlds entry")
	if entry >= 0:
		ts._activate(entry)
	t.check(ts.uw and TitleScreen.uw_mode, "nav: the entry opens the UW front end")
	t.eq(ts.current_menu(), 0, "nav: ...on its menu 0 (the first entry: no menu 15)")
	t.eq(ts._art_dir, TitleScreen.UW_ART_DIR, "nav: ...drawn from uw_fe_art (feMD background, logo)")
	t.eq(int(ts._fe.get("logo_centre_y", 0)), 64, "nav: ...its logo on row 64")
	t.eq(ts.logo_draws().size(), 3, "nav: the UW logo, its TM, and the TM again")
	# Single Level -> menu 15, pick a row, Start.
	ts._activate(_find_text(ts, "Single Level"))
	t.eq(ts.current_menu(), 15, "nav: Single Level opens menu 15")
	var rows: Array = ts._row_items()
	t.eq(rows.size(), 12, "nav: menu 15 lists twelve rows")
	t.eq(ts.picked_level, 1, "nav: the first row is picked on open")
	ts._list_row[15] = 3
	ts._list_pick(0)
	t.eq(ts.picked_level, 4, "nav: picking row 4 picks world 04")
	var title := ""
	for it in ts._items:
		if String(it["kind"]) == "text":
			title = String(it["text"])
	t.eq(title, "04 : World Wide Web", "nav: the title line follows the pick (0x4ff4f0)")
	ts._layout()
	t.check(not ts._pane_rect.is_empty(), "nav: the list draws its pane")
	if not ts._pane_rect.is_empty():
		t.eq((ts._pane_rect[0] as Rect2), Rect2(80, 159, 480, 256),
			"nav: the pane is 30x16 tiles, centred, top at 0x5555 (159)")
	ts._activate(_find_text(ts, "Start"))
	t.eq(got, ["uw_single_level"], "nav: Start starts the picked level")
	ts._back()
	t.eq(ts.current_menu(), 0, "nav: Back from menu 15 to UW menu 0")
	# Load Game -> menu 3 (the MDSGAM list), Load.
	ts._activate(_find_text(ts, "Load Game"))
	t.eq(ts.current_menu(), 3, "nav: Load Game opens menu 3")
	t.eq(ts._row_items().size(), 1, "nav: ...listing the UW slots")
	got.clear()
	ts._activate(_find_text(ts, "Load"))
	t.eq([got, ts.picked_path], [["uw_load_slot"], "user://x/MDSGAM01.sav"],
		"nav: Load loads the row's MDSGAM slot")
	ts._back()
	ts._activate(_find_text(ts, "Options"))
	t.eq(ts.current_menu(), 13, "nav: Options opens menu 13")
	t.check(ts._items.size() > 3, "nav: ...with its rows (UW records through their base twins)")
	ts._back()
	var mp: int = ts.current_menu()
	ts._activate(_find_text(ts, "Multiplayer"))
	t.eq(ts.current_menu(), mp, "nav: the UW Multiplayer stays inert (its menu 4 is not built)")
	# OURS: Back (and ESC) to the base title.
	ts._activate(_find_text(ts, "Back"))
	t.check(not ts.uw and not TitleScreen.uw_mode, "nav: Back returns to the base front end")
	t.eq([ts.current_menu(), ts._art_dir], [0, TitleScreen.ART_DIR], "nav: ...its menu 0 and art")
	t.check(_find(ts, TitleScreen.UW_CALLBACK) >= 0, "nav: ...with the entry back in place")
	ts._activate(_find(ts, TitleScreen.UW_CALLBACK))
	ts._back()
	t.check(not ts.uw, "nav: ESC on UW menu 0 also returns to the base title")
	# A finished UW level comes back to the Single Level list.
	ts._enter_uw(true)
	t.eq(ts.current_menu(), 15, "nav: entered from a finished level, menu 15 (0x46e6ac)")
	ts._leave_uw()
	ts._loading.free()
	ts._loading = null
	t.root.remove_child(ts)
	ts.free()
	TitleScreen.uw_mode = false


# The BASE title's Load Game, Multiplayer and Tutorial (menu-system.md §11):
# Load Game opens menu 3 (the SAVGAM list, 0x4c41f0 -> FUN_004c4040) and its
# Load loads the row's slot (0x4c4300 -> FUN_00427730); Multiplayer opens
# menu 4 as 0x40cf70 leaves it with no service (items 1, 4, 5); Tutorial is
# a launch (0x4c5a40 -> 0x4b1e10).
func _base_navigation(t) -> void:
	TitleScreen.boot_done = true
	TitleScreen.uw_mode = false
	var ts = TitleScreen.new()
	t.root.add_child(ts)
	ts._loading = Control.new()
	ts.slot_source = func(_l): return [{"slot": 1, "name": "", "used": false, "path": ""},
		{"slot": 2, "name": "base two", "used": true, "path": "user://x/SAVGAM02.sav"}]
	var got: Array = []
	ts.chosen.connect(func(a): got.append(a))
	t.eq(ts.current_menu(), 0, "base nav: the title opens on menu 0")
	ts._activate(_find_text(ts, "Load Game"))
	t.eq(got, [], "base nav: Load Game launches nothing (no campaign resume)")
	t.eq(ts.current_menu(), 3, "base nav: Load Game opens menu 3, the slot list")
	t.eq(ts._row_items().size(), 2, "base nav: ...one row per slot")
	ts._layout()
	t.check(not ts._pane_rect.is_empty(), "base nav: the list draws its pane (FUN_00459580)")
	if not ts._pane_rect.is_empty():
		t.eq((ts._pane_rect[0] as Rect2), Rect2(80, 159, 480, 192),
			"base nav: the Load pane is 30x12 tiles, centred, top at 0x5555 (159)")
	t.check(ts._boxes_raw != null, "base nav: feboxes.spr is loaded for the pane")
	ts._list_row[3] = 1
	ts._activate(_find_text(ts, "Load"))
	t.eq([got, ts.picked_path], [["load_slot"], "user://x/SAVGAM02.sav"],
		"base nav: Load loads the selected row's SAVGAM slot")
	got.clear()
	ts._list_row[3] = 0
	ts._list_pick(2)
	t.eq(got, [], "base nav: a double click on an empty row loads nothing")
	ts._back()
	t.eq(ts.current_menu(), 0, "base nav: Back from menu 3 to menu 0")
	# Every slot empty: 0x4c4210 hides Load.
	ts.slot_source = func(_l): return [{"slot": 1, "name": "", "used": false, "path": ""}]
	ts._activate(_find_text(ts, "Load Game"))
	t.eq(_find_text(ts, "Load"), -1, "base nav: with every slot empty, Load is hidden (0x4c4210)")
	ts._back()
	ts._activate(_find_text(ts, "Multiplayer"))
	t.eq(ts.current_menu(), TitleScreen.MULTIPLAYER_MENU, "base nav: Multiplayer opens menu 4 (0x4c3600)")
	var txt: Array = []
	for it in ts._items:
		txt.append(String(it.get("text", "")))
	t.eq(txt, ["No multiplayer services available", "Play on Internet Matchup Service", "Back"],
		"base nav: menu 4 with no service shows items 1, 4, 5 (0x40cf70)")
	got.clear()
	ts._activate(_find_text(ts, "Play on Internet Matchup Service"))
	t.eq(got, [], "base nav: Internet Matchup is inert (its quit-and-launch is not modelled)")
	ts._activate(_find_text(ts, "Back"))
	t.eq(ts.current_menu(), 0, "base nav: menu 4's Back returns to menu 0")
	ts._activate(_find_text(ts, "Tutorial"))
	t.eq(got, ["tutorial"], "base nav: Tutorial starts the tutorial (0x4c5a40)")
	ts._loading.free()
	ts._loading = null
	t.root.remove_child(ts)
	ts.free()


func _find(ts, cb: String) -> int:
	for i in range(ts._items.size()):
		if String(ts._items[i].get("callback", "")) == cb:
			return i
	return -1


func _find_text(ts, text: String) -> int:
	for i in range(ts._items.size()):
		if String(ts._items[i].get("text", "")) == text and String(ts._items[i]["kind"]) == "button":
			return i
	return -1


# --- 6. two save systems, two progress files ---------------------------------------
func _saves(t) -> void:
	var keep_rules: Dictionary = ExeRules.current
	var keep_slots := SaveGame.slot_dir
	var keep_cdir := Campaign.file_dir
	SaveGame.slot_dir = DIR + "/save"
	Campaign.file_dir = DIR
	DirAccess.make_dir_recursive_absolute(SaveGame.slot_dir)
	var h := Holder.new()
	ExeRules.select("res://gamedata/levluw/levl2058.dat")
	t.check(SaveGame.save_slot(h, 1, "uw"), "saves: a UW level's save")
	ExeRules.select("res://gamedata/levl2003.dat")
	t.check(SaveGame.save_slot(h, 2, "base"), "saves: a base level's save")
	var uw_rows := SaveGame.slot_rows(true, {}, "MDSGAM")
	var base_rows := SaveGame.slot_rows(true, {}, "SAVGAM")
	t.eq([bool(uw_rows[0]["used"]), bool(uw_rows[1]["used"])], [true, false],
		"saves: the UW front end's Load lists the MDSGAM slot only")
	t.eq([bool(base_rows[0]["used"]), bool(base_rows[1]["used"])], [false, true],
		"saves: the base list shows the SAVGAM slot only")
	t.check(String(uw_rows[0]["path"]).ends_with("/MDSGAM01.sav"), "saves: each row names its file")
	# A Single Level start writes the UW progress file, never the base one.
	var base := Campaign.new()
	base.new_game("faithful")
	base.level = 7
	base.save()
	var before := FileAccess.get_file_as_string(base.save_path)
	var u := Campaign.new()
	u.use_uw()
	u.new_game("faithful")
	u.level = 4
	u.opened |= 1 << 4
	u.save()
	t.eq(FileAccess.get_file_as_string(base.save_path), before,
		"saves: the UW pick leaves campaign.cfg as it was")
	var u2 := Campaign.new()
	u2.use_uw()
	t.check(u2.load_save() and u2.level == 4, "saves: ...and campaign_uw.cfg holds the UW world")
	for pfx in ["SAVGAM", "MDSGAM"]:
		for i in range(1, 3):
			DirAccess.remove_absolute("%s/%s%02d.sav" % [SaveGame.slot_dir, pfx, i])
	for f in ["campaign.cfg", "campaign_uw.cfg"]:
		DirAccess.remove_absolute(DIR.path_join(f))
	SaveGame.slot_dir = keep_slots
	Campaign.file_dir = keep_cdir
	ExeRules.current = keep_rules


# The UW title's own default Load list (no Main) reads MDSGAM whatever level
# ran last.
func _title_slots(t) -> void:
	var keep_rules: Dictionary = ExeRules.current
	var keep_slots := SaveGame.slot_dir
	SaveGame.slot_dir = DIR + "/save"
	DirAccess.make_dir_recursive_absolute(SaveGame.slot_dir)
	var h := Holder.new()
	ExeRules.select("res://gamedata/levluw/levl2058.dat")
	SaveGame.save_slot(h, 1, "uw")
	ExeRules.select("res://gamedata/levl2003.dat")
	SaveGame.save_slot(h, 2, "base")
	TitleScreen.boot_done = true
	var ts = TitleScreen.new()
	t.root.add_child(ts)
	ts._enter_uw(false)
	var rows: Array = ts._load_rows()
	t.eq([bool(rows[0]["used"]), bool(rows[1]["used"])], [true, false],
		"saves: the UW title's Load list, with SAVGAM rules current, still lists MDSGAM")
	t.root.remove_child(ts)
	ts.free()
	TitleScreen.uw_mode = false
	for pfx in ["SAVGAM", "MDSGAM"]:
		for i in range(1, 3):
			DirAccess.remove_absolute("%s/%s%02d.sav" % [SaveGame.slot_dir, pfx, i])
	SaveGame.slot_dir = keep_slots
	ExeRules.current = keep_rules
