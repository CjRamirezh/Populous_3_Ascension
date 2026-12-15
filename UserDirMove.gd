extends RefCounted
# OURS: a one-time move of the user-data folder after the app was renamed.
#
# Until 2026-12-05 the project was called "Populous Godot Prototype" with no
# custom user folder, so Godot kept user:// at
#   <data dir>/Godot/app_userdata/Populous Godot Prototype/
# (macOS: ~/Library/Application Support, Windows: %APPDATA%). The project is now
# "Populous: Ascension" with a custom user folder, "Populous Ascension" (no
# colon: Windows forbids it in a file name), so user:// is
#   <data dir>/Populous Ascension/
# Without this move a player would lose their settings, saves and the converted
# game data (user://gamedata.zip, so Setup would run again).
#
# Each top-level entry of the old folder is RENAMED into the new one (same
# volume, so nothing is copied or read), unless the new folder already has an
# entry of that name: the engine creates a few of its own (logs, shader cache)
# before any script runs, and anything already there is newer than the old
# copy. Skipped entries stay where they are; the old folder is removed only
# when it ends up empty. Called first thing by DataMount (the first autoload),
# so it lands before anything opens a user:// file.

const OLD_NAME := "Populous Godot Prototype"


static func old_dir() -> String:
	return OS.get_data_dir().path_join("Godot").path_join("app_userdata").path_join(OLD_NAME)


# Moves what it can from `from` into `to`. Returns [moved, kept] name lists.
static func move_entries(from: String, to: String) -> Array:
	var moved: Array = []
	var kept: Array = []
	var d := DirAccess.open(from)
	if d == null:
		return [moved, kept]
	d.include_hidden = true
	DirAccess.make_dir_recursive_absolute(to)
	var names: Array = []
	names.append_array(d.get_files())
	names.append_array(d.get_directories())
	for n in names:
		var dst: String = to.path_join(n)
		if FileAccess.file_exists(dst) or DirAccess.dir_exists_absolute(dst):
			kept.append(n)
		elif DirAccess.rename_absolute(from.path_join(n), dst) == OK:
			moved.append(n)
		else:
			kept.append(n)
	if kept.is_empty():
		DirAccess.remove_absolute(from)
	return [moved, kept]


static func run() -> void:
	var from := old_dir()
	var to := OS.get_user_data_dir()
	if from.simplify_path() == to.simplify_path() or not DirAccess.dir_exists_absolute(from):
		return
	var r := move_entries(from, to)
	var moved: Array = r[0]
	if moved.size() > 0:
		print("USER_DIR_MOVE: moved %d entries from %s to %s (left %d already present: %s)"
			% [moved.size(), from, to, r[1].size(), ", ".join(PackedStringArray(r[1]))])
