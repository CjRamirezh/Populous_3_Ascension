extends RefCounted
#
# Audit R1 / R2 (docs/audit/batch-remaining/triage.md): the tutorial's opening
# and its buildings tab, held to D3DPopTB.exe.
#   * level_open.json — which level-start path arms the camera sequence
#     0x41ba00 and which enters the instant overview 0x41d4b0(1): the two
#     wrappers 0x42c6d0 / 0x42c730, the campaign tail 0x485a8e, the tutorial
#     start 0x4b1e10 (docs/engine/decodes/start_camera.md §9);
#   * panel_building_avail.json — FUN_0040ab50, the buildings tab's own
#     availability, which hides the Guard Post while the tutorial bit is up
#     (docs/formats/level-hdr-masks.md item 7a).
# run_tests.gd's test_tutorial_open hands itself in as `t`.

const SC = preload("res://render/StartCamera.gd")
const LevelHeader = preload("res://sim/LevelHeader.gd")
const GameAISim = preload("res://sim/GameAISim.gd")
const GameSpeed = preload("res://sim/GameSpeed.gd")


func run(t) -> void:
	print("\n[tutorial opening and buildings tab: 0x4b1e10 / 0x40ab50 against the exe]")
	_level_open(t)
	_panel_avail(t)
	_headers(t)
	_restart(t)
	_reachable(t)


func _level_open(t) -> void:
	var doc: Dictionary = t._oracle("level_open")
	if doc.is_empty():
		return
	var bad: Array = []
	var seen := {}
	for c in doc["cases"]:
		var entry := String(c[0])
		seen[entry] = true
		var arm := int(c[3])
		match entry:
			"campaign_wrapper", "frontend_wrapper", "campaign_tail":
				# The skip byte (the campaign's is [0x89c666] & 2, slot 99 =
				# the planet select) is the ONLY thing between a level and the
				# descent; 0 on every playable level, so every one of them
				# opens with it — which is level_open's DESCENT.
				var want := 1 if int(c[1]) == 0 else 0
				if arm != want or (arm == 1 and int(c[4]) != 1):
					bad.append([str(c), "arm %d mode %d" % [arm, int(c[4])], "want arm %d mode 1" % want])
				if entry == "campaign_tail" and int(c[1]) == 0:
					t.eq(SC.level_open(1), SC.OPEN_DESCENT,
						"a campaign level (slot-99 bit clear) gets the descent, as 0x485aa5 arms it")
				if entry == "frontend_wrapper" and int(c[7]) != int(c[2]):
					bad.append([str(c), "view_after %d" % int(c[7]), "0x42c730 stores its view arg"])
			"tutorial_start":
				var lvl := int(c[8]) >> 8
				t.eq(arm, 0, "the tutorial start 0x4b1e10 never arms 0x41ba00 (0x42c730 skip = 1)")
				t.eq(int(c[5]), 1, "...and calls FUN_0041d4b0 once")
				t.eq(int(c[6]), 1, "...with 1: the INSTANT overview, entered at once")
				t.eq(lvl, SC.TUTORIAL_LEVEL, "...for level 0x4f, levl2079")
				t.check(int(c[8]) & 4 != 0, "...and sets the tutorial bit [0x89c668] & 4")
				t.eq(SC.level_open(lvl), SC.OPEN_OVERVIEW,
					"ours: level_open(0x4f) is the held overview, not the descent")
				t.check(GameSpeed.TUTORIAL_LEVELS.has(lvl),
					"ours: the tutorial bit is up on that level (GameSpeed.TUTORIAL_LEVELS)")
	for e in ["campaign_wrapper", "frontend_wrapper", "campaign_tail", "tutorial_start"]:
		t.check(seen.has(e), "level_open fixture covers %s" % e)
	# Every other level number keeps the descent (Faithful: nothing else moves).
	var others := 0
	for lv in range(0, 100):
		if lv != SC.TUTORIAL_LEVEL and SC.level_open(lv) != SC.OPEN_DESCENT:
			others += 1
	t.eq(others, 0, "only level 0x4f opens on the held overview")
	t._oracle_verdict("level_open", doc, bad)


func _panel_avail(t) -> void:
	var doc: Dictionary = t._oracle("panel_building_avail")
	if doc.is_empty():
		return
	var bad: Array = []
	var hidden := 0
	for c in doc["cases"]:
		var tut := int(c[1]) != 0
		var id := int(c[2])
		var got := LevelHeader.panel_avail(id, GameAISim.avail_code_building(int(c[3])), tut)
		if got != int(c[4]):
			bad.append([str(c), int(c[4]), got])
		if tut and id == 17 and int(c[3]) != 0 and int(c[4]) == 0:
			hidden += 1
	t.eq(hidden, 14, "0x40ab50 hides the Guard Post under every non-empty mask, both locals, tutorial only")
	t._oracle_verdict("panel_building_avail", doc, bad)


func _headers(t) -> void:
	var tut = LevelHeader.new()
	t.check(tut.load_header("res://gamedata/levl2079.hdr"), "the tutorial header loads")
	# The sim still holds the Guard Post (0x42caae ran; 0x408dd0 says so) ...
	t.check("guardpost" in tut.buildings, "levl2079: the sim's list keeps the Guard Post (set_permanent 0x42caae)")
	# ... and only the tab drops it.
	t.eq(LevelHeader.panel_buildings(tut.buildings, true), ["hut"],
		"levl2079's buildings tab: the Hut alone, as the footage shows (150/190/300 s)")
	var l1 = LevelHeader.new()
	t.check(l1.load_header("res://gamedata/levl2001.hdr"), "level 1 header loads")
	t.eq(LevelHeader.panel_buildings(l1.buildings, false), ["hut", "guardpost"],
		"level 1's tab keeps the Guard Post (no tutorial bit)")
	# The header's start view is never read on the tutorial (only 0x41ba00
	# reads hdr[612..615], and the tutorial never calls it) — and it is set.
	t.check(tut.start_cam_cell.x >= 0, "levl2079 names a start view that the engine ignores")


# The pause menu's Restart (start_camera.md §10): 0x4583e0 rebuilds an ordinary
# level in place with command 12 IMMEDIATE to view 0 and arms nothing; level
# 0x4f goes back through the tutorial start.
func _restart(t) -> void:
	var doc: Dictionary = t._oracle("restart_view")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		match String(c[0]):
			"restart":
				var lv := int(c[1])
				var calls := String(c[2])
				var want_calls := "tutorial_start" if lv == SC.TUTORIAL_LEVEL else "-"
				var want_mode := SC.OPEN_OVERVIEW if lv == SC.TUTORIAL_LEVEL else SC.OPEN_PLAY
				if calls != want_calls:
					bad.append([str(c), calls, want_calls])
				var a12: Array = (c[3] as Array).map(func(x): return int(x))
				if lv != SC.TUTORIAL_LEVEL and a12 != [12, 0, 1]:
					bad.append([str(c), str(c[3]), "command 12 (0, 1): immediate view 0"])
				if SC.restart_open(lv) != want_mode:
					bad.append([str(c), "exe %d" % want_mode, "ours %d" % SC.restart_open(lv)])
			"cmd12":
				if int(c[5]) != 0 or String(c[2]) != "copy":
					bad.append([str(c), "view %d %s" % [int(c[5]), String(c[2])], "view 0, copied at once"])
			"setup":
				if int(c[4]) != 0 or int(c[5]) != 0:
					bad.append([str(c), "mode %d view %d" % [int(c[4]), int(c[5])], "3D (0), view 0"])
	# Ours: view record 0 is ladder index 1 (Main.LADDER_RECORDS [3, 0, 2, 4]).
	t.eq([3, 0, 2, 4].find(0), 1, "view record 0 is our ladder index 1, which OPEN_PLAY sets")
	t.check(SC.restart_open(1) != SC.level_open(1),
		"a restarted campaign level opens differently from a fresh one (no descent)")
	t._oracle_verdict("restart_view", doc, bad)


# A decode with no consumer is a decode that never shipped (CLAUDE.md).
func _reachable(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("StartCamera.level_open(_level_number())"),
		"Main's level open asks StartCamera.level_open")
	t.check(src.contains("_ov_instant\", true)"), "the tutorial branch enters the instant overview")
	t.check(src.contains("StartCamera.restart_open(_level_number()) if _restart_pending"),
		"the level open asks StartCamera.restart_open after a Restart")
	t.check(src.contains("_restart_pending = true      # ...opened without the descent"),
		"the pause menu's Restart sets the flag before its reload")
	t.check(src.contains("get_viewport().disable_3d = false"),
		"the load re-enables 3D that an overview left disabled on the root viewport")
	t.check(src.contains("LevelHeader.panel_buildings(builds,"),
		"the panel push filters through LevelHeader.panel_buildings")
