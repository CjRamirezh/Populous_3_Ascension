extends "res://tests/run_tests.gd"
#
# Server half of tools/perturb_sweep.py. Started as
#   POP_TEST_ONLY=__perturb_server__ godot --headless --path . --script res://tools/perturb_server.gd
# The inherited _init runs no test (nothing is named __perturb_server__) and
# defers _finish, which this script overrides: once the tree is live it reads
# one JSON command per record (ending in ASCII RS, 0x1e) from stdin and answers one "PRES {...}" line on
# stderr (unbuffered).
#
#   {"op": "run", "tests": [...], "patch": {"path": "res://sim/X.gd", "src_file": "/abs/p.gd"},
#    ("src_file": the perturbed text, "path": the res:// file it replaces)
#    "reload_also": ["res://sim/Y.gd", ...], "stop_on_fail": true}
#
# Run it with --path pointing at a SCRATCH COPY of the tree (the driver makes
# one per worker): the patch is written into that copy's file and restored
# before the answer. reload_also re-compiles scripts that name a perturbed
# constant: GDScript folds `Other.CONST` into the referencing script at compile
# time, so they must be rebuilt to see it (and rebuilt again after the
# restore). That includes tests/run_tests.gd, this script's base: reloading it
# with keep_state works while this loop runs.

class ErrCount extends Logger:
	var n := 0
	var first := ""
	func _log_error(function: String, file: String, line: int, code: String,
			rationale: String, editor_notify: bool, error_type: int,
			script_backtraces: Array[ScriptBacktrace]) -> void:
		# Warnings are not failures; everything else (script errors, engine
		# errors) is, exactly as tools/run_tests.sh treats them.
		if error_type == ERROR_TYPE_WARNING:
			return
		n += 1
		if first == "":
			first = "%s:%d %s %s" % [file, line, code, rationale]

	func _log_message(message: String, error: bool) -> void:
		pass


var _errs := ErrCount.new()
const RS := "\u001e"


func _finish() -> void:
	await process_frame
	OS.add_logger(_errs)
	printerr("PRES {\"ready\": true}")
	var buf := ""
	while true:
		# read_string_from_stdin returns at most a buffer's worth and DROPS the
		# newlines, so commands end with ASCII RS (0x1e) instead.
		while buf.find(RS) < 0:
			var chunk := OS.read_string_from_stdin(65536)
			if chunk == "":
				break
			buf += chunk
		if buf == "":
			break
		var nl := buf.find(RS)
		var line := buf if nl < 0 else buf.substr(0, nl)
		buf = "" if nl < 0 else buf.substr(nl + 1)
		line = line.strip_edges()
		if line == "":
			continue
		var cmd = JSON.parse_string(line)
		if not (cmd is Dictionary):
			printerr("PRES " + JSON.stringify({"error": "bad command", "line": line.substr(0, 200)}))
			continue
		if cmd.get("op", "") == "quit":
			break
		printerr("PRES " + JSON.stringify(_do_run(cmd)))
	quit(0)


func _reload(path: String, src: String) -> int:
	var s: GDScript = load(path)
	s.source_code = src
	return s.reload(true)


func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()


# The perturbed file is WRITTEN into this worker's scratch tree (never the
# repo), so that scripts recompiled after it fold its constants from the new
# text: GDScript's cache reads a dependency's constants from the FILE, not
# from the in-memory source_code. Then: run, write the original back, reload.
func _do_run(cmd: Dictionary) -> Dictionary:
	var res := {"id": cmd.get("id", ""), "results": [], "compile": OK}
	var patch: Dictionary = cmd.get("patch", {})
	var orig := ""
	var also: Array = cmd.get("reload_also", [])
	var t_reload := Time.get_ticks_usec()
	if not patch.is_empty():
		orig = FileAccess.get_file_as_string(patch["path"])
		var src: String = FileAccess.get_file_as_string(patch["src_file"])
		_write(patch["path"], src)
		var e0 := _errs.n
		var err := _reload(patch["path"], src)
		for p in also:
			var e2 := _reload(p, FileAccess.get_file_as_string(p))
			if e2 != OK and err == OK:
				err = e2
		if err != OK:
			res["compile"] = err
			res["compile_msg"] = _errs.first if _errs.n > e0 else ""
	res["reload_us"] = Time.get_ticks_usec() - t_reload
	if int(res["compile"]) == OK:
		for t in cmd.get("tests", []):
			var p0 := passed
			var f0 := failed
			var s0 := skipped
			var e0 := _errs.n
			_errs.first = ""
			_only = PackedStringArray([t])
			var t0 := Time.get_ticks_usec()
			_run(t)
			var r := {"t": t, "p": passed - p0, "f": failed - f0, "s": skipped - s0,
				"e": _errs.n - e0, "us": Time.get_ticks_usec() - t0}
			if r["e"] > 0:
				r["msg"] = _errs.first
			res["results"].append(r)
			if cmd.get("stop_on_fail", true) and (r["f"] > 0 or r["e"] > 0):
				break
			if cmd.has("budget_us") and Time.get_ticks_usec() - t_reload > int(cmd["budget_us"]):
				res["partial"] = true
				break
	if not patch.is_empty():
		_write(patch["path"], orig)
		var rr := _reload(patch["path"], orig)
		for p in also:
			rr = rr | _reload(p, FileAccess.get_file_as_string(p))
		res["restore"] = rr
	return res
