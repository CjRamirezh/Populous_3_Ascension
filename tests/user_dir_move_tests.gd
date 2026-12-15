extends RefCounted
# UserDirMove (the one-time move of the pre-rename user folder): entries move,
# a name already present in the new folder is left alone (and wins), and the
# old folder is removed only once empty. Runs on scratch folders under user://,
# never on the real old folder. run_tests.gd's test_user_dir_move hands itself
# in as `t`.

const UserDirMove = preload("res://UserDirMove.gd")


func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func _rm_tree(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	d.include_hidden = true
	for n in d.get_files():
		DirAccess.remove_absolute(path.path_join(n))
	for n in d.get_directories():
		_rm_tree(path.path_join(n))
	DirAccess.remove_absolute(path)


func run(t) -> void:
	print("\n[user dir move]")
	var root := OS.get_user_data_dir().path_join("user_dir_move_test")
	_rm_tree(root)
	var old := root.path_join("old")
	var new := root.path_join("new")
	DirAccess.make_dir_recursive_absolute(old.path_join("recordings/rec_1"))
	DirAccess.make_dir_recursive_absolute(new.path_join("logs"))
	DirAccess.make_dir_recursive_absolute(old.path_join("logs"))
	_write(old.path_join("settings_v2.cfg"), "old settings")
	_write(old.path_join("recordings/rec_1/f.png"), "frame")
	_write(old.path_join("logs/godot.log"), "old log")
	_write(old.path_join(".hidden"), "h")
	_write(new.path_join("logs/godot.log"), "new log")
	var r: Array = UserDirMove.move_entries(old, new)
	t.check(FileAccess.get_file_as_string(new.path_join("settings_v2.cfg")) == "old settings",
		"user dir move: a file moves across")
	t.check(FileAccess.file_exists(new.path_join("recordings/rec_1/f.png")),
		"user dir move: a folder moves across whole")
	t.check(FileAccess.file_exists(new.path_join(".hidden")), "user dir move: hidden files move too")
	t.check(FileAccess.get_file_as_string(new.path_join("logs/godot.log")) == "new log",
		"user dir move: an entry already in the new folder is not overwritten")
	t.check(FileAccess.get_file_as_string(old.path_join("logs/godot.log")) == "old log",
		"user dir move: the clashing old entry is left where it was")
	t.check(DirAccess.dir_exists_absolute(old), "user dir move: old folder kept while it holds anything")
	t.check(r[1] == ["logs"], "user dir move: reports the kept entry (%s)" % [r[1]])
	_rm_tree(old.path_join("logs"))
	r = UserDirMove.move_entries(old, new)
	t.check(not DirAccess.dir_exists_absolute(old), "user dir move: an emptied old folder is removed")
	t.check(r[0].is_empty() and r[1].is_empty(), "user dir move: a second pass has nothing to do")
	t.check(UserDirMove.old_dir().ends_with("Godot/app_userdata/Populous Godot Prototype"),
		"user dir move: looks for the pre-rename folder (%s)" % UserDirMove.old_dir())
	t.check(ProjectSettings.get_setting("application/config/use_custom_user_dir", false)
		and ProjectSettings.get_setting("application/config/custom_user_dir_name", "") == "Populous Ascension",
		"user dir move: the project uses the colon-free custom folder")
	_rm_tree(root)
