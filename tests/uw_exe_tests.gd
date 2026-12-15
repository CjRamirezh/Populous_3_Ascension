extends RefCounted
#
# The Undiscovered Worlds executable's rule differences (docs/formats/uw-exe.md,
# sim/ExeRules.gd): selected per campaign off the level, like the directory.
# The constants themselves are held to the exe bytes by tools/test_uw_exe.py;
# this checks the selection and the one consumer (the save-slot prefix).
#
# run_tests.gd's test_uw_exe_rules hands itself in as `t`.

const ExeRules = preload("res://sim/ExeRules.gd")
const LevelSets = preload("res://sim/LevelSets.gd")
const SaveGame = preload("res://sim/SaveGame.gd")


func run(t) -> void:
	print("\n[UW executable: per-campaign rules]")
	var keys: Array = ExeRules.BASE.keys()
	keys.sort()
	var ukeys: Array = ExeRules.UW.keys()
	ukeys.sort()
	t.eq(keys, ukeys, "both campaigns define the same rule keys")
	t.eq(ExeRules.for_level("res://gamedata/levl2001.dat")["campaign"], "levels",
		"campaign level 1 plays by the base rules")
	if FileAccess.file_exists(LevelSets.SETS_JSON):
		t.eq(ExeRules.for_level("res://gamedata/levl2060.dat")["campaign"], "levluw",
			"Aftermath (UW-only number) plays by the UW rules wherever its map sits")
		t.eq(ExeRules.for_level("res://gamedata/levluw/levl2080.dat")["campaign"], "levluw",
			"a shared map played from the UW set plays by the UW rules")
		t.eq(ExeRules.for_level("res://gamedata/levl2080.dat")["campaign"], "levels",
			"the same shared map from the base set plays by the base rules")
	else:
		t.skipped += 1
	var was: Dictionary = ExeRules.current
	ExeRules.select("res://gamedata/levl2001.dat")
	t.check(SaveGame.slot_path(3).ends_with("/SAVGAM03.sav"), "base save slot 3 is SAVGAM03")
	ExeRules.select("res://gamedata/levluw/levl2060.dat")
	t.check(SaveGame.slot_path(3).ends_with("/MDSGAM03.sav"), "UW save slot 3 is MDSGAM03")
	t.check(ExeRules.get_rule("reboard_skips_indoors") == true and
		ExeRules.get_rule("end_clears_flags2_20") == true,
		"UW: re-board skips indoors, the end clears FLAGS2 & 0x20")
	t.eq(int(ExeRules.UW["snapshot_version"]) - int(ExeRules.BASE["snapshot_version"]), 1,
		"snapshot version 0x6b -> 0x6c")
	# The encyclopaedia picture: topic 990 (kind 1, building id 18) anchors 20
	# lower under UW (D3DPopTBUW.exe 0x5016a9; enc_picture oracle, 36/600 cases).
	var Enc = load("res://ui/Encyclopaedia.gd")
	var pane := Rect2i(154, 260, 192, 160)
	var vb: Array = Enc.picture_views(1, 18, 0, 18, pane, 0, 0, ExeRules.BASE)
	var vu: Array = Enc.picture_views(1, 18, 0, 18, pane, 0, 0, ExeRules.UW)
	t.eq(int(vu[0]["cy"]) - int(vb[0]["cy"]), 20, "UW: id 18's picture anchors 20 lower")
	var ob: Array = Enc.picture_views(1, 17, 0, 18, pane, 0, 0, ExeRules.BASE)
	var ou: Array = Enc.picture_views(1, 17, 0, 18, pane, 0, 0, ExeRules.UW)
	t.eq(int(ou[0]["cy"]), int(ob[0]["cy"]), "UW: other ids are unchanged")
	_pause_menu(t)
	ExeRules.current = was


# The pause menu's items per exe (base FUN_004581f0, UW 0x0046ec60; both tables
# read from the bytes into menus.json by tools/convert_menus.py, the bytes
# themselves held by tools/test_uw_exe.py). The reported bug: a UW level
# (levluw/levl2060 -> level 60) showed only Continue / Options / Quit Game.
func _pause_menu(t) -> void:
	var PM = load("res://ui/PauseMenu.gd")
	var path := "res://gamedata/menus.json"
	if not FileAccess.file_exists(path):
		t.skipped += 1
		return
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	var base_full: Array = doc.get(String(ExeRules.BASE["pause_levels_key"]), [])
	var uw_full: Array = doc.get(String(ExeRules.UW["pause_levels_key"]), [])
	var uw_out := bool(doc.get(String(ExeRules.UW["pause_outside_key"]), false))
	t.eq(uw_full.map(func(v): return int(v)), range(1, 80),
		"UW 0x46ec60: every case 1..79 reaches the full-menu path 0x46ecd4")
	t.check(uw_out, "UW: the out-of-range branch reaches it too")
	t.check(not doc.has(String(ExeRules.BASE["pause_outside_key"])),
		"base: no outside flag (its ja lands on eax = 0)")
	var full_ids := [303, 310, 311, 326, 434, 251, 328]
	var short_ids := [303, 326, 251, 328]
	for n in [56, 57, 58, 59, 60, 61, 62, 63, 72, 74, 76, 78]:
		var rows: Array = PM.pause_rows(n, false, true, uw_full, uw_out)
		t.eq(rows.map(func(r): return int(r["id"])), full_ids,
			"UW level %d: Load / Save / Restart, no Quit Level (single level)" % n)
		rows = PM.pause_rows(n, false, true, base_full, false)
		t.eq(rows.map(func(r): return int(r["id"])), short_ids,
			"base table, level %d: the short menu (base exe unchanged)" % n)
	t.eq(PM.pause_rows(79, false, true, uw_full, uw_out).map(func(r): return int(r["id"])),
		short_ids, "UW level 79: still refused (0x46ece1)")
	t.eq(PM.pause_rows(60, true, true, uw_full, uw_out).map(func(r): return int(r["id"])),
		short_ids, "UW network game: still refused (0x46ecd4)")
	t.eq(PM.pause_rows(120, false, true, uw_full, uw_out).size(), 7,
		"UW level past 79: full (out-of-range branch)")
	t.eq(PM.pause_rows(120, false, true, base_full, false).size(), 4,
		"base level past 79: short")
