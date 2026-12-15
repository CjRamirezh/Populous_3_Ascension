extends Logger
#
# THE SESSION LOG (OURS) — every line Godot prints during a played game, copied
# to its own file under user://sessions/, one file per launch, kept for
# KEEP_FILES launches.
#
# Godot's own log (user://logs/godot.log) keeps only five files, and every
# headless test or harness run that does not pass --log-file rotates one of
# them out — a busy afternoon of agent test runs pushed a whole play session's
# log out of existence within minutes. This logger is attached only for a
# windowed, non-harness run (Main._ready), so test runs never touch it and a
# tester's session survives however many suites run beside it.

const DIR := "user://sessions"
const KEEP_FILES := 40

var _f: FileAccess = null
var _mutex := Mutex.new()
var path := ""


static func open_new() -> Logger:
	DirAccess.make_dir_recursive_absolute(DIR)
	_prune()
	var l = load("res://sim/SessionLog.gd").new()
	var stamp := Time.get_datetime_string_from_system().replace(":", "-")
	l.path = "%s/session_%s.log" % [DIR, stamp]
	l._f = FileAccess.open(l.path, FileAccess.WRITE)
	if l._f == null:
		return null
	# The build id first, so a pasted log always says which build wrote it.
	l._f.store_string(preload("res://BuildInfo.gd").log_line() + "\n")
	l._f.flush()
	return l


static func _prune() -> void:
	var names: Array = []
	for n in DirAccess.get_files_at(DIR):
		if n.begins_with("session_") and n.ends_with(".log"):
			names.append(n)
	names.sort()
	while names.size() >= KEEP_FILES:
		DirAccess.remove_absolute("%s/%s" % [DIR, names.pop_front()])


func _log_message(message: String, error: bool) -> void:
	_mutex.lock()
	if _f != null:
		_f.store_string(message if message.ends_with("\n") else message + "\n")
		_f.flush()
	_mutex.unlock()


func _log_error(function: String, file: String, line: int, code: String,
		rationale: String, editor_notify: bool, error_type: int,
		script_backtrace: Array[ScriptBacktrace]) -> void:
	_mutex.lock()
	if _f != null:
		var what := rationale if rationale != "" else code
		_f.store_string("ERROR: %s (%s:%d %s)\n" % [what, file, line, function])
		_f.flush()
	_mutex.unlock()
