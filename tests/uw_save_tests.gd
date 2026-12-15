extends RefCounted
#
# Saved games of the Undiscovered Worlds campaign (docs/formats/save-game.md
# §7.1): the slot files are per campaign (MDSGAM / SAVGAM, ExeRules), and a
# load restores the save's own campaign — set, progress file, level, rules —
# whichever campaign was being played when it was loaded. The field-for-field
# round trip itself is tools/verify_save_roundtrip.sh (CAMPAIGN=uw:K, CROSS=1);
# this holds the pieces a player meets in the menus.
#
# run_tests.gd's test_uw_save hands itself in as `t`.

const SaveGame = preload("res://sim/SaveGame.gd")
const ExeRules = preload("res://sim/ExeRules.gd")
const Campaign = preload("res://sim/Campaign.gd")
const LevelSets = preload("res://sim/LevelSets.gd")

const DIR := "user://uw_save_test"


# Stands for Main's script: the statics a load sets before the scene reload.
class MainStatics extends RefCounted:
	var _campaign_set := "levels"
	var _level_override := ""
	var _standalone_hints := 0


class Holder extends RefCounted:
	var n := 7


func run(t) -> void:
	print("\n[Undiscovered Worlds saves: slots, campaign restore]")
	var keep_rules: Dictionary = ExeRules.current
	var keep_slots := SaveGame.slot_dir
	var keep_cdir := Campaign.file_dir
	SaveGame.slot_dir = DIR + "/save"
	Campaign.file_dir = DIR
	DirAccess.make_dir_recursive_absolute(SaveGame.slot_dir)
	_clean()
	_paths(t)
	_slots(t)
	_restore(t)
	_clean()
	SaveGame.slot_dir = keep_slots
	Campaign.file_dir = keep_cdir
	ExeRules.current = keep_rules


func _clean() -> void:
	for pfx in ["SAVGAM", "MDSGAM"]:
		for i in range(1, 11):
			DirAccess.remove_absolute("%s/%s%02d.sav" % [SaveGame.slot_dir, pfx, i])
	for f in ["campaign.cfg", "campaign_uw.cfg"]:
		DirAccess.remove_absolute(DIR.path_join(f))


# The harness's --save-dir moves both campaign files with the slots, so a
# round trip never rewrites a player's progress.
func _paths(t) -> void:
	t.eq([Campaign.default_path(false), Campaign.default_path(true)],
		[DIR + "/campaign.cfg", DIR + "/campaign_uw.cfg"],
		"uw save: a redirected file dir moves both campaign files")
	var c := Campaign.new()
	t.eq(c.save_path, DIR + "/campaign.cfg", "uw save: a new campaign uses the redirected base file")
	c.use_uw()
	t.eq(c.save_path, DIR + "/campaign_uw.cfg", "uw save: use_uw() takes the redirected UW file")
	var keep := Campaign.file_dir
	Campaign.file_dir = ""
	t.eq([Campaign.default_path(false), Campaign.default_path(true)],
		["user://campaign.cfg", "user://campaign_uw.cfg"], "uw save: default files are the player's")
	Campaign.file_dir = keep


# Saving from a UW level writes MDSGAM; each campaign's Load list shows only
# its own slots (the original: two programs, two prefixes, uw-exe.md §5).
func _slots(t) -> void:
	var h := Holder.new()
	ExeRules.select("res://gamedata/levluw/levl2058.dat")
	t.check(SaveGame.save_slot(h, 2, "uw slot"), "uw save: a save from a UW level succeeds")
	t.check(FileAccess.file_exists(SaveGame.slot_dir + "/MDSGAM02.sav"),
		"uw save: a save from a UW level writes MDSGAM02")
	t.check(not FileAccess.file_exists(SaveGame.slot_dir + "/SAVGAM02.sav"),
		"uw save: ...and no SAVGAM file")
	var uw_rows := SaveGame.slot_rows(true)
	t.eq([bool(uw_rows[1]["used"]), String(uw_rows[1]["name"])], [true, "uw slot"],
		"uw save: the UW Load list shows the UW slot")
	ExeRules.select("res://gamedata/levl2003.dat")
	t.check(SaveGame.save_slot(h, 3, "base slot"), "uw save: a save from a base level succeeds")
	t.check(FileAccess.file_exists(SaveGame.slot_dir + "/SAVGAM03.sav"),
		"uw save: a save from a base level writes SAVGAM03")
	var base_rows := SaveGame.slot_rows(true)
	t.eq([bool(base_rows[1]["used"]), bool(base_rows[2]["used"])], [false, true],
		"uw save: the base Load list hides the UW slot and shows its own")
	ExeRules.select("res://gamedata/levluw/levl2058.dat")
	uw_rows = SaveGame.slot_rows(true)
	t.eq([bool(uw_rows[1]["used"]), bool(uw_rows[2]["used"])], [true, false],
		"uw save: the UW Load list hides the base slot")
	# A shared multiplayer map (both sets ship levl2080) picks the prefix by
	# the SET it was played from, not by its number.
	ExeRules.select("res://gamedata/levl2080.dat")
	t.check(SaveGame.slot_path(1).ends_with("/SAVGAM01.sav"),
		"uw save: a shared map played from the base set saves as SAVGAM")
	ExeRules.select("res://gamedata/levluw/levl2080.dat")
	t.check(SaveGame.slot_path(1).ends_with("/MDSGAM01.sav"),
		"uw save: ...and from the UW set as MDSGAM")


func _block(set_name: String, level: int, rules: String) -> Dictionary:
	return {"level": level, "spells": 0x4, "buildings": 0x12, "completed": (1 << level) - 2,
		"opened": (1 << (level + 1)) - 2, "rules": rules, "hints": 0x100, "set_name": set_name}


# A load restores the save's own campaign, from either side.
func _restore(t) -> void:
	# A UW save loaded while playing the base campaign.
	var m := MainStatics.new()
	var c = SaveGame.restore_campaign({"level_res": "res://gamedata/levluw/levl2058.dat",
		"campaign": _block("levluw", 6, "ascension")}, m)
	t.eq(m._campaign_set, "levluw", "uw save: a UW save switches the campaign to UW")
	t.check(c != null and c.is_uw() and c.save_path == Campaign.default_path(true),
		"uw save: ...restoring the UW progress file")
	var back := Campaign.new()
	back.use_uw()
	t.check(back.load_save(), "uw save: the UW progress file was written")
	t.eq([back.level, back.rules, back.completed, back.is_uw()], [6, "ascension", (1 << 6) - 2, true],
		"uw save: Restart Level reads back the save's level, rules and progress")
	t.eq(back.level_file(), "res://gamedata/levluw/levl2058.dat",
		"uw save: the restored level is the UW set's file")
	t.eq(ExeRules.for_level(back.level_file())["save_prefix"], "MDSGAM",
		"uw save: the rebuilt level selects the UW exe rules")
	t.check(not FileAccess.file_exists(Campaign.default_path(false)),
		"uw save: the base progress file is untouched")
	# The next level carries on in the UW campaign (UW_ORDER: 6 -> 7, map 78).
	t.eq(back.next_level(true), 7, "uw save: a win moves to the next UW level")
	t.eq(back.level_number(7), 2078, "uw save: ...which is a UW map")

	# A base save loaded while playing the UW campaign.
	var m2 := MainStatics.new()
	m2._campaign_set = "levluw"
	SaveGame.restore_campaign({"level_res": "res://gamedata/levl2003.dat",
		"campaign": _block("levels", 3, "faithful")}, m2)
	t.eq(m2._campaign_set, "levels", "uw save: a base save switches the campaign back to base")
	var bb := Campaign.new()
	t.check(bb.load_save() and bb.level == 3 and not bb.is_uw(),
		"uw save: ...restoring the base progress file at its level")
	var uw_after := Campaign.new()
	uw_after.use_uw()
	uw_after.load_save()
	t.eq(uw_after.level, 6, "uw save: ...leaving the UW progress file as it was")

	# An older save with no set_name is the base campaign.
	var m3 := MainStatics.new()
	m3._campaign_set = "levluw"
	var old_block := _block("levels", 2, "faithful")
	old_block.erase("set_name")
	SaveGame.restore_campaign({"level_res": "res://gamedata/levl2002.dat", "campaign": old_block}, m3)
	t.eq(m3._campaign_set, "levels", "uw save: a block with no set_name is the base campaign")

	# A standalone UW level (the debug picker): rebuilt by its own path, so the
	# UW copy of a shared map stays the UW copy.
	var m4 := MainStatics.new()
	var none = SaveGame.restore_campaign({"level_res": "res://gamedata/levluw/levl2080.dat",
		"campaign": {}, "hints": 5}, m4)
	t.check(none == null and m4._level_override == "res://gamedata/levluw/levl2080.dat"
		and m4._standalone_hints == 5, "uw save: a standalone UW level is rebuilt by its UW path")
