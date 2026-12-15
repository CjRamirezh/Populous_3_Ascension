extends RefCounted
# OURS: which build is this. A tester build carries res://build_info.json
# ({"id": "<git short hash>", "date": "YYYY-MM-DD"}), written at export time by
# tools/release/write_build_info.sh (git-ignored, so a dev checkout has none and
# reads "dev"). Shown small on the title screen (ui/TitleScreen.gd) and printed
# at the top of every session log (sim/SessionLog.gd).

const PATH := "res://build_info.json"


# {"id": String, "date": String}; "dev" / "" when no file was written.
static func info(path: String = PATH) -> Dictionary:
	var out := {"id": "dev", "date": ""}
	if FileAccess.file_exists(path):
		var j := JSON.new()
		var d = j.data if j.parse(FileAccess.get_file_as_string(path)) == OK else null
		if d is Dictionary:
			var i := String(d.get("id", "")).strip_edges()
			if i != "":
				out["id"] = i
				out["date"] = String(d.get("date", "")).strip_edges()
	return out


# "abc1234 2026-11-29", or "dev".
static func label(path: String = PATH) -> String:
	var d := info(path)
	return d["id"] if d["date"] == "" else "%s %s" % [d["id"], d["date"]]


# The line a session log starts with.
static func log_line() -> String:
	return "BUILD %s | godot %s | %s | tester=%s" % [label(),
		Engine.get_version_info().get("string", "?"), OS.get_name(),
		str(OS.has_feature("tester"))]
