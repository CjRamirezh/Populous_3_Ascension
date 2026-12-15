extends RefCounted
# The launch arguments the game is allowed to see.
#
# OURS (tester build, docs/release/README.md 3.1 item 3). In a normal run this
# is exactly OS.get_cmdline_user_args(). In an exported tester build
# (`OS.has_feature("tester")`) only a player's arguments pass (Settings.PLAYER_ARGS:
# --edition, --dev, --open-save, --gfx), so a harness flag such as --shot,
# --deterministic, --level or --rolling-demo is IGNORED instead of silently
# switching the game into a verification run. Every runtime read of the user
# args goes through here; the harness-only tools/ scripts and tests do not.
const SettingsScript = preload("res://Settings.gd")


static func user_args() -> PackedStringArray:
	return SettingsScript.user_args()


static func filter_player(args: PackedStringArray) -> PackedStringArray:
	return SettingsScript.filter_player_args(args)
