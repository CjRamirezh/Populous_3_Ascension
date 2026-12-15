extends RefCounted
#
# The title screen's Undiscovered Worlds entry and the expansion's campaign
# (OURS on the faithful front end, CLAUDE.md rule 5; sim/Campaign.gd UW_ORDER,
# ui/TitleScreen.gd UW_CALLBACK, docs/formats/level-sets.md §7,
# docs/formats/menu-system.md §11.9). run_tests.gd's test_uw_campaign hands
# itself in as `t`.

const Campaign = preload("res://sim/Campaign.gd")
const LevelSets = preload("res://sim/LevelSets.gd")
const ExeRules = preload("res://sim/ExeRules.gd")
const LevelStats = preload("res://sim/LevelStats.gd")
const SaveGame = preload("res://sim/SaveGame.gd")
const TitleScreen = preload("res://ui/TitleScreen.gd")
const PM = preload("res://ui/PauseMenu.gd")
const SettingsScript = preload("res://Settings.gd")

const TMP_BASE := "user://test_uwc_base.cfg"
const TMP_UW := "user://test_uwc_uw.cfg"


func run(t) -> void:
	print("\n[Undiscovered Worlds: title entry and campaign]")
	_order(t)
	_progress(t)
	_persistence(t)
	_title_entry(t)


# The twelve levels in the UW exe's own numbering (FUN_004fe7e0 cases 28..39).
func _order(t) -> void:
	t.eq(Campaign.UW_ORDER, [60, 56, 63, 62, 57, 58, 78, 72, 74, 61, 59, 76],
		"UW campaign order: Aftermath .. Natural Disaster, the exe's 01..12")
	# The results title table and the order are one decode: number k is map
	# UW_ORDER[k-1], and its name id is 5001 + k (lang00UW 2..13 in order).
	var agree := 0
	for lv in LevelStats.UW_LEVEL_TITLE:
		var e: Array = LevelStats.UW_LEVEL_TITLE[lv]
		if int(Campaign.UW_ORDER[int(e[0]) - 1]) == int(lv) and int(e[1]) == 5001 + int(e[0]):
			agree += 1
	t.eq(agree, 12, "every UW title entry agrees with UW_ORDER and lang00UW's order")
	var c = Campaign.new()
	c.save_path = TMP_UW
	c.use_uw(TMP_UW)
	t.check(c.is_uw() and c.level == 1, "a new UW campaign starts at number 1")
	t.eq(c.level_file(), "res://gamedata/levluw/levl2060.dat",
		"...whose map is Aftermath, levl2060, from the UW set")
	t.eq(LevelSets.set_of(c.level_file()), "levluw", "...played as the UW level set")
	t.eq(ExeRules.for_level(c.level_file())["campaign"], "levluw", "...under the UW exe's rules")
	var present := 0
	var uw := 0
	for k in range(1, 13):
		if FileAccess.file_exists(c.level_file(k)):
			present += 1
		if LevelSets.is_uw(c.level_file(k)):
			uw += 1
	t.eq(uw, 12, "all twelve campaign maps are UW-set levels")
	if FileAccess.file_exists(LevelSets.SETS_JSON):
		t.eq(present, 12, "all twelve campaign maps are converted (gamedata/levluw/)")
	else:
		t.skipped += 1
	t.check(c.slots_for().is_empty(), "no LEVLSPC2 objective slots on a UW level (OURS)")
	var titles := func(id: int) -> String: return "#%d" % id
	t.eq(LevelStats.level_title(60, titles), "01 : #5002", "results title: '01 : Aftermath'")
	t.eq(LevelStats.level_title(76, titles), "12 : #5013", "...'12 : Natural Disaster'")
	t.eq(LevelStats.level_title(3, titles), "03 : #647", "base titles unchanged")


# Winning advances; losing retries; the twelfth ends it.
func _progress(t) -> void:
	var c = Campaign.new()
	c.use_uw(TMP_UW)
	var maps: Array = [c.level_number() - 2000]
	for _i in range(11):
		c.on_victory(0, 0)
		maps.append(c.level_number() - 2000)
	t.eq(maps, Campaign.UW_ORDER, "eleven wins walk the twelve worlds in order")
	t.eq(c.level_file(), "res://gamedata/levluw/levl2076.dat", "...ending on Natural Disaster")
	c.on_victory(0, 0)
	t.check(c.level == 12 and c.is_completed(12), "the twelfth won: stays on 12, marked won")
	t.eq(c.next_level(true), -1, "...and no next world")
	var d = Campaign.new()
	d.use_uw(TMP_UW)
	d.on_victory(0, 0)
	d.on_victory(0, 0)
	t.eq(d.level, 3, "two wins: Soul Survivor is next")
	t.eq(d.next_level(false), 3, "a loss retries the first unwon world")
	t.check(d.is_selectable(3) and not d.is_selectable(4) and not d.is_selectable(13),
		"opened: up to the current world, never past 12")
	# The base campaign's chooser is untouched by the mode.
	var b = Campaign.new()
	b.level = 15
	t.eq(b.next_level(true), 16, "base: 15 won still goes to the 16..19 branch")


# Progress lives in its own file and survives a reload; the base file is
# never touched by the UW campaign.
func _persistence(t) -> void:
	t.eq(Campaign.UW_SAVE_PATH, "user://campaign_uw.cfg", "the UW progress file")
	t.check(Campaign.UW_SAVE_PATH != Campaign.SAVE_PATH, "...is not the base campaign's")
	var fresh = Campaign.new()
	fresh.use_uw()
	t.eq(fresh.save_path, Campaign.UW_SAVE_PATH, "use_uw() points the campaign at it")
	for p in [TMP_BASE, TMP_UW]:
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(p))
	var b = Campaign.new()
	b.save_path = TMP_BASE
	b.level = 7
	b.save()
	var u = Campaign.new()
	u.use_uw(TMP_UW)
	u.rules = "ascension"
	u.on_victory(0, 0)
	u.on_victory(0, 0)
	u.on_victory(0, 0)
	u.save()
	var u2 = Campaign.new()
	u2.use_uw(TMP_UW)
	t.check(u2.load_save(), "the UW progress file loads back")
	t.eq([u2.level, u2.level_number(), u2.rules, u2.completed], [4, 2062, "ascension", 0b1110],
		"continuing resumes at World Wide Web with its rules and won worlds")
	var b2 = Campaign.new()
	b2.save_path = TMP_BASE
	t.check(b2.load_save() and b2.level == 7 and not b2.is_uw(),
		"the base campaign's progress is untouched by the UW one")
	var cf := ConfigFile.new()
	cf.load(TMP_UW)
	t.eq(String(cf.get_value("campaign", "set", "")), "levluw", "the UW file records its set")
	var blk: Dictionary = SaveGame._campaign_block(u2)
	t.eq(String(blk.get("set_name", "")), "levluw",
		"a saved game's campaign block says which campaign it continues")
	for p in [TMP_BASE, TMP_UW]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(p))


func _menu0(edition: String) -> Array:
	var ts = TitleScreen.new()
	var st = SettingsScript.new()
	st._edition = edition
	ts.settings = st
	ts._fe = TitleScreen.load_json(TitleScreen.FE_PATH)
	for m in PM.load_menus().get("menus", []):
		ts._menus[int(m.get("index", -1))] = m
	var items: Array = ts._build_items(0)
	var others := 0
	for idx in ts._menus:
		if int(idx) == 0 or int(idx) == TitleScreen.OPTIONS_MENU:
			continue
		for it in ts._build_items(int(idx)):
			if it.has("ours") or String(it.get("callback", "")) == TitleScreen.UW_CALLBACK:
				others += 1
	ts.free()
	return [items, others]


func _title_entry(t) -> void:
	t.eq(TitleScreen.action_for({"callback": TitleScreen.UW_CALLBACK}), "uw_front_end",
		"the entry's pick opens the UW front end (menu-system.md §13)")
	t.check(not TitleScreen.LOADING_ACTIONS.has("uw_front_end"),
		"...which builds no level, so no loading screen")
	t.check(TitleScreen.LOADING_ACTIONS.has("uw_single_level"),
		"the UW Single Level Start draws the loading screen first, like New Game")
	t.eq(TitleScreen.action_for({"callback": "0x004c3520"}), "new_game", "New Game unchanged")
	if not TitleScreen.have_data():
		t.skipped += 1
		print("  SKIP: no gamedata/frontend.json")
		return
	t.eq(TitleScreen.uw_title(), "Undiscovered Worlds",
		"the text is lang00UW string 0 without the base game's name")
	t.eq(TitleScreen.uw_title("res://no/such.json"), "Undiscovered Worlds", "...or the literal")
	var fe := TitleScreen.load_json(TitleScreen.FE_PATH)
	for edition in ["faithful", "ascension"]:
		var r: Array = _menu0(edition)
		var items: Array = r[0]
		var at := -1
		var soon := 0
		for i in range(items.size()):
			if String(items[i].get("callback", "")) == TitleScreen.UW_CALLBACK:
				at = i
			if String(items[i].get("callback", "")) == TitleScreen.UW_SLOT_CALLBACK:
				soon += 1
		t.eq(soon, 0, "%s: Coming Soon is gone from menu 0" % edition)
		t.check(at >= 0, "%s: the entry is on menu 0" % edition)
		if at < 0:
			continue
		t.check(TitleScreen._sel(items[at]), "%s: selectable by mouse and keyboard" % edition)
		t.eq(r[1], 0, "%s: no other menu carries anything of ours" % edition)
	# Every decoded item is the decoded record's, in its decoded place; the
	# one that was Coming Soon keeps everything but its text and callback.
	var plain: Array = _menu0("faithful")[0]
	var rows := TitleScreen.title_rows(fe)
	var m0: Array = []
	for m in PM.load_menus().get("menus", []):
		if int(m.get("index", -1)) == 0:
			m0 = m.get("items", [])
	var decoded: Array = []
	var k_of: Array = []
	for k in range(m0.size()):
		var tp := int(m0[k].get("type", 0))
		if tp in [2, 3, 4, 5]:
			decoded.append(m0[k])
			k_of.append(k)
	t.eq(plain.size(), decoded.size(), "menu 0: exactly the decoded items, none added")
	var same := 0
	var replaced := 0
	for i in range(mini(plain.size(), decoded.size())):
		var rec: Dictionary = decoded[i]
		var it: Dictionary = plain[i]
		var want_fy := int(rows.get(k_of[i], rec.get("fy", 0)))
		var ok := int(it["fy"]) == want_fy and int(it["type"]) == int(rec["type"])
		if String(rec.get("callback", "")) == TitleScreen.UW_SLOT_CALLBACK:
			replaced += 1
			ok = ok and String(it["callback"]) == TitleScreen.UW_CALLBACK \
				and String(it["text"]) == TitleScreen.uw_title()
		elif int(rec.get("type", 0)) != 3:
			ok = ok and String(it["text"]) == String(rec.get("text", "")) \
				and int(it["id"]) == int(rec.get("string_id", -1)) \
				and String(it["callback"]) == String(rec.get("callback", "")) \
				and int(it["submenu"]) == int(rec.get("submenu", -1))
		if ok:
			same += 1
	t.eq(replaced, 1, "the decoded menu 0 has one Coming Soon button, and it became ours")
	t.eq(same, decoded.size(), "every menu-0 item sits in its decoded place, no row moved")
	var bottom := 0
	for it in plain:
		if String(it.get("kind", "")) == "button":
			bottom = maxi(bottom, (int(it["fy"]) * 480) >> 16)
	t.check(bottom < 459 - 20, "the last button (Quit, y %d) stays clear of the version line" % bottom)
