extends RefCounted
# WHAT THE UNDISCOVERED WORLDS EXECUTABLE DOES DIFFERENTLY, per campaign.
#
# DECODED (docs/formats/uw-exe.md): D3DPopTBUW.exe is a later, recompiled link
# of the same engine as D3DPopTB.exe. Matched routine by routine
# (tools/uw_match.py), run side by side on every oracle case
# (tools/uw_oracle.py) and played level against level for thousands of turns
# with identical RNG draw sequences (tools/uw_game.py), the SIMULATION is the
# same program: the binding table, every type table and constant.dat agree,
# and the AI-script interpreter has the same 196 opcodes. What does differ is
# collected here so it is selected per campaign (CLAUDE.md rule 5), the way
# LevelSets picks the directory and Messages.use_uw the text:
#
#   * the save-file prefix: "SAVGAM" (0x0059c1d0) vs "MDSGAM" (0x005a4094) —
#     the two games keep separate save slots and campaign files;
#   * the save / rolling-demo snapshot VERSION pushed to FUN_00428120: 0x6b
#     (0x426ef6, 0x4282b6) vs 0x6c (0x43be56, 0x43d1b6) — the UW game-state
#     block is 8 bytes longer (the second language table's two pointers,
#     0x9c9ada/0x9c9ade), so a save of one cannot be loaded by the other;
#   * the airship automatic re-board FUN_0043d2f0 (UW FUN_00453840) refuses a
#     person who is indoors: UW adds `test byte [esi+0xe], 0x80 / jne` at
#     0x453967, i.e. skips when P[+0x0c] & 0x800000 (the "inside a building"
#     bit, guard-tower.md);
#   * winning or losing a level clears FLAGS2 [0x89c669] & 0x20 (the end-of-
#     level UI suppressor) unless the level was already won/lost: UW 0x440a61,
#     0x440b13, 0x440bdf (base FUN_00418e30 never clears it);
#   * the "no sprite" HFX sentinel is 0x650 in base and 0x651 in UW, at every
#     one of its four uses (0x41ea55/0x46ee98/0x4ee7ca/0x4ee854 vs
#     0x4b8292/0x51ab18/0x4eb13a/0x4eb1c4). Both lie past the end of
#     hfx0-0.dat's 1615 sprites, so with the shipped data the two are the same
#     behaviour; recorded so a reader of either exe is not surprised.
#   * the encyclopaedia's model picture (FUN_0045ddf0, UW FUN_005014a0) anchors
#     a record with id 0x12 — topic 990's building — 20 design units lower:
#     `cmp ecx, 0x12 / jne / add word [esp+0x20], 0x14` at UW 0x5016a9, run by
#     the enc_picture oracle on both builds (36 of 600 cases, all id 18, differ
#     by exactly +20 in cy). Consumer: Encyclopaedia.picture_views.
#   * the pause menu's on-open (base FUN_004581f0, UW 0x0046ec60) switches on
#     the level word ([0x89c6dd], UW [0x9ca555]) through a case-byte table, and
#     in the base build only levels 1-25, 28-30 and 79 reach the full menu
#     (Load / Save / Restart). In the UW build the out-of-range branch and all
#     four jump-table entries land on the full-menu path 0x46ecd4, so every
#     level gets it (still not in a network game, nor level 79 at 0x46ece1).
#     Both lists are read from the bytes by tools/convert_menus.py into
#     gamedata/menus.json; these keys name which one. Consumer:
#     PauseMenu.pause_rows.
#
# Consumers today: the save prefix (SaveGame.slot_path), the encyclopaedia
# picture (Encyclopaedia.picture_views) and the pause menu's items
# (PauseMenu.pause_rows). The re-board
# and the FLAGS2 clear belong to routines this project has not implemented yet
# (the re-board's gate is Vehicles.reboard_ok; the timer display that reads
# FLAGS2 & 0x20 is open in docs/gap-register.json); they are recorded so the
# implementation picks the UW behaviour up from here, not from a guess.

const BASE := {
	"campaign": "levels",
	"save_prefix": "SAVGAM",
	"snapshot_version": 0x6b,
	"reboard_skips_indoors": false,
	"end_clears_flags2_20": false,
	"hfx_sentinel": 0x650,
	"enc_picture_lower_id": -1,
	"enc_picture_lower_dy": 0,
	"pause_levels_key": "pause_full_levels",
	"pause_outside_key": "",
}

const UW := {
	"campaign": "levluw",
	"save_prefix": "MDSGAM",
	"snapshot_version": 0x6c,
	"reboard_skips_indoors": true,
	"end_clears_flags2_20": true,
	"hfx_sentinel": 0x651,
	"enc_picture_lower_id": 0x12,
	"enc_picture_lower_dy": 20,
	"pause_levels_key": "pause_full_levels_uw",
	"pause_outside_key": "pause_full_outside_uw",
}

const LevelSets = preload("res://sim/LevelSets.gd")

# The rules of the campaign currently being played (set when a level loads).
static var current: Dictionary = BASE


static func for_level(level_res: String) -> Dictionary:
	return UW if LevelSets.is_uw(level_res) else BASE


static func select(level_res: String) -> Dictionary:
	current = for_level(level_res)
	return current


static func get_rule(key: String):
	return current.get(key)
