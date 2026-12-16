extends RefCounted
# OURS: the first-run setup's rules, with no UI - so they can be tested.
#
# A tester build ships without any of the original game's data. On first run the
# player points the game at their own GOG copy; the bundled converter turns it
# into user://gamedata.zip (+ user://gamedata.json), which DataMount mounts over
# res://. docs/release/README.md section 3.2 is the plan this implements.
#
# THE CONVERTER CONTRACT (the converter lives in tools/convert_all.py, frozen as
# converter/convert_all[.exe] beside the game):
#   convert_all --player --src <game dir> --out <dir>
#   writes <dir>/gamedata.zip (stored; entries "gamedata/...") and then
#   <dir>/gamedata.json {"converter_version": int, "exe_sha256": str,
#   "constant_sha256": str, "file_count": int}
#   stdout: "PROGRESS <i>/<n> <step name>" lines, finally "DONE" or "ERROR <msg>";
#   exit code 0 on success.

# Bump with tools/convert_all.py's CONVERTER_VERSION whenever its output changes:
# a stored manifest of another version is stale and the setup runs again.
const CONVERTER_VERSION := 1

# The retail GOG 1.02 build the decoders read at fixed addresses. Another build
# would convert into plausible garbage, so anything else is refused.
const EXE_SHA256 := "815ba8a550f571c38b602cf3386f65aab942667a4a2d9c7096b3660deac2eacd"
const CONSTANT_SHA256 := "e905e513c798171d5540082565b8addc9f54e5851006b56e8d1976687ba42f24"
const EXE_NAME := "D3DPopTB.exe"
const CONSTANT_PATH := "levels/constant.dat"
const REQUIRED_DIRS := ["data", "levels", "objects"]

const ZIP_NAME := "gamedata.zip"
const MANIFEST_NAME := "gamedata.json"

const GOG_REG_KEY := "HKLM\\SOFTWARE\\WOW6432Node\\GOG.com\\Games\\1207659027"
const DEFAULT_DIRS := [
	"C:/GOG Games/Populous - The Beginning",
	"C:/Program Files (x86)/GOG Galaxy/Games/Populous - The Beginning",
	"C:/Program Files/GOG Galaxy/Games/Populous - The Beginning",
	"D:/GOG Games/Populous - The Beginning",
]


# ---- the manifest -------------------------------------------------------------

# "" when `m` (the parsed gamedata.json) describes data this build can use, else
# the reason it cannot. A different converter version, or data made from another
# source build, means convert again.
static func manifest_problem(m: Dictionary, version := CONVERTER_VERSION,
		exe_sha := EXE_SHA256, const_sha := CONSTANT_SHA256) -> String:
	if m.is_empty():
		return "no manifest"
	if not (m.get("converter_version") is int or m.get("converter_version") is float):
		return "manifest has no converter_version"
	if int(m["converter_version"]) != version:
		return "converter version %d, this build needs %d" % [int(m["converter_version"]), version]
	if String(m.get("exe_sha256", "")).to_lower() != exe_sha:
		return "converted from a different %s" % EXE_NAME
	if String(m.get("constant_sha256", "")).to_lower() != const_sha:
		return "converted from a different constant.dat"
	if int(m.get("file_count", 0)) <= 0:
		return "manifest lists no files"
	return ""


static func read_manifest(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var j := JSON.new()      # not parse_string: a broken file must not print an engine error
	if j.parse(FileAccess.get_file_as_string(path)) != OK:
		return {}
	return j.data if j.data is Dictionary else {}


# True when `dir` (user://, or a scratch folder) holds a mountable conversion.
static func have_valid_data(dir: String, version := CONVERTER_VERSION) -> bool:
	if not FileAccess.file_exists(dir.path_join(ZIP_NAME)):
		return false
	return manifest_problem(read_manifest(dir.path_join(MANIFEST_NAME)), version) == ""


# ---- checking a game folder ---------------------------------------------------

# {"ok": bool, "error": String, "uw": bool}. Names the first thing wrong.
static func check_game_dir(dir: String, exe_sha := EXE_SHA256,
		const_sha := CONSTANT_SHA256) -> Dictionary:
	var out := {"ok": false, "error": "", "uw": false}
	if dir == "" or not DirAccess.dir_exists_absolute(dir):
		out["error"] = "That folder does not exist."
		return out
	var missing: Array = []
	for d in REQUIRED_DIRS:
		if not DirAccess.dir_exists_absolute(dir.path_join(d)):
			missing.append(d + "/")
	if not missing.is_empty():
		out["error"] = ("This is not the game folder: it has no %s. Choose the folder that "
			+ "contains data, levels and objects.") % ", ".join(missing)
		return out
	var exe := dir.path_join(EXE_NAME)
	if not FileAccess.file_exists(exe):
		out["error"] = "%s is missing from this folder." % EXE_NAME
		return out
	if FileAccess.get_sha256(exe) != exe_sha:
		out["error"] = ("This %s is not the GOG version 1.02 the converter reads, so "
			+ "converting it would give broken data. Install the GOG release of Populous: "
			+ "The Beginning and choose that folder.") % EXE_NAME
		return out
	var cpath := dir.path_join(CONSTANT_PATH)
	if not FileAccess.file_exists(cpath):
		out["error"] = "%s is missing from this folder." % CONSTANT_PATH
		return out
	if FileAccess.get_sha256(cpath) != const_sha:
		out["error"] = "%s is not the GOG 1.02 file (the game data is a different version)." \
			% CONSTANT_PATH
		return out
	out["ok"] = true
	out["uw"] = FileAccess.file_exists(dir.path_join("D3DPopTBUW.exe"))
	return out


# Whether Browse may open the system's own folder dialog. Never on macOS: Godot
# 4.6.3's file_dialog_show opens the panel there, but the panel closes without the
# callback ever running (2026-12-15, macOS 26.4; the same in a bare project, with a
# lambda or a method), so the choice was lost and setup could not go on. Godot's
# own FileDialog is used instead.
static func use_native_dialog(os_name: String, has_native: bool) -> bool:
	return has_native and os_name != "macOS"


# ---- finding the game ---------------------------------------------------------

# The install path out of `reg query ... /v path` output, or "".
#     path    REG_SZ    C:\GOG Games\Populous - The Beginning
static func parse_reg_path(text: String) -> String:
	for line in text.split("\n"):
		var t := line.strip_edges()
		if not t.to_lower().begins_with("path"):
			continue
		var k := t.find("REG_SZ")
		if k >= 0:
			return t.substr(k + 6).strip_edges()
	return ""


# Linux: where a Wine prefix, Heroic or Lutris usually puts the GOG install,
# relative to $HOME. Browse covers anything else.
const LINUX_HOME_DIRS := [
	".wine/drive_c/GOG Games/Populous - The Beginning",
	".wine/drive_c/Program Files (x86)/GOG Galaxy/Games/Populous - The Beginning",
	"Games/Heroic/Populous - The Beginning",
	"Games/Heroic/Populous The Beginning",
	"Games/populous-the-beginning/drive_c/GOG Games/Populous - The Beginning",
	"Games/gog/populous-the-beginning/drive_c/GOG Games/Populous - The Beginning",
]

# Steam (app 2616430) ships the same D3DPopTB.exe and constant.dat as GOG 1.02,
# in <library>/steamapps/common/Populous 3. The Steam roots, relative to $HOME:
# ~/.steam/steam is the link Steam keeps to its real root on every distro; the
# second is the Flatpak. Each root's steamapps/libraryfolders.vdf lists every
# library, the root's own included.
const STEAM_ROOTS := [
	".steam/steam",
	".var/app/com.valvesoftware.Steam/.local/share/Steam",
]
const STEAM_GAME_DIR := "steamapps/common/Populous 3"


# The library paths in a libraryfolders.vdf:
#     "0"  {  "path"  "/home/me/.local/share/Steam"  ... }
# VDF escapes a backslash as \\ (a Windows path); quotes cannot occur in a path.
static func parse_steam_libraries(text: String) -> Array:
	var out: Array = []
	var re := RegEx.create_from_string("\"path\"\\s+\"((?:[^\"\\\\]|\\\\.)*)\"")
	for m in re.search_all(text):
		var p := m.get_string(1).replace("\\\\", "\\")
		if p != "" and not out.has(p):
			out.append(p)
	return out


# `path` with every symlink in it resolved, like realpath(3), so two spellings
# of one folder compare equal. The first missing part ends the resolving; the
# rest is kept as it is. Relative link targets are read against the link's
# folder.
static func resolve_links(path: String) -> String:
	if not path.is_absolute_path():
		return path.simplify_path()
	var todo := Array(path.simplify_path().split("/", false))
	var cur := "/"
	var hops := 0
	while not todo.is_empty():
		var part: String = todo.pop_front()
		var da := DirAccess.open(cur)
		if da == null or not (da.dir_exists(part) or da.file_exists(part)):
			todo.push_front(part)
			break
		if da.is_link(part) and hops < 40:
			hops += 1
			var target := da.read_link(part)
			if not target.begins_with("/"):
				target = cur.path_join(target)
			todo = Array(target.simplify_path().split("/", false)) + todo
			cur = "/"
			continue
		cur = cur.path_join(part)
	for part in todo:
		cur = cur.path_join(part)
	return cur.simplify_path()


# The Linux candidates under `home`, best first: every Steam library the Steam
# roots list (each root itself first, in case its .vdf is missing), then the
# Wine/Heroic/Lutris folders. A library reached twice, such as the Debian
# package's ~/.steam/steam link and the real root it points to, is listed once,
# under the first name seen.
static func linux_candidate_dirs(home: String) -> Array:
	var out: Array = []
	var seen := {}
	if home == "":
		return out
	for r in STEAM_ROOTS:
		var root := home.path_join(r)
		var libs: Array = [root]
		var vdf := root.path_join("steamapps/libraryfolders.vdf")
		if FileAccess.file_exists(vdf):
			libs.append_array(parse_steam_libraries(FileAccess.get_file_as_string(vdf)))
		for lib in libs:
			var d := String(lib).path_join(STEAM_GAME_DIR)
			var key := resolve_links(d)
			if not seen.has(key):
				seen[key] = true
				out.append(d)
	for d in LINUX_HOME_DIRS:
		out.append(home.path_join(d))
	return out


# Folders the game may be in, best first. Windows, plus the usual Steam, Wine,
# Heroic and Lutris locations on Linux; GOG ships no Mac build.
static func candidate_dirs() -> Array:
	var out: Array = []
	if OS.get_name() == "Linux":
		return linux_candidate_dirs(OS.get_environment("HOME"))
	if OS.get_name() != "Windows":
		return out
	var o: Array = []
	if OS.execute("reg", ["query", GOG_REG_KEY, "/v", "path"], o, true) == 0 and not o.is_empty():
		var p := parse_reg_path(String(o[0]))
		if p != "":
			out.append(p.replace("\\", "/"))
	for d in DEFAULT_DIRS:
		if not out.has(d):
			out.append(d)
	return out


# The first candidate that passes check_game_dir, as {"dir": String, "uw": bool};
# {} when none does.
static func find_game(candidates: Array = []) -> Dictionary:
	var c: Array = candidates if not candidates.is_empty() else candidate_dirs()
	for d in c:
		var r := check_game_dir(String(d))
		if r["ok"]:
			return {"dir": String(d), "uw": r["uw"]}
	return {}


# ---- the converter ------------------------------------------------------------

# {"exe": String, "args": PackedStringArray} to run the converter, or {} when
# there is none. `override` is the harness's `--converter <path>`: a .py runs
# under python3. An exported build uses converter/convert_all[.exe] beside the
# game; a dev run falls back to python3 tools/convert_all.py.
static func converter_command(src: String, out_dir: String, override := "") -> Dictionary:
	var tail := PackedStringArray(["--player", "--src", src, "--out", out_dir])
	if override != "":
		return _wrap_script(override, tail)
	var exe_name := "convert_all.exe" if OS.has_feature("windows") else "convert_all"
	var exe_dir := OS.get_executable_path().get_base_dir()
	var beside := exe_dir.path_join("converter").path_join(exe_name)
	if FileAccess.file_exists(beside):
		return {"exe": beside, "args": tail}
	# macOS: inside the .app it lives in Contents/Resources/converter, because
	# codesign cannot seal PyInstaller's folder layout under Contents/MacOS.
	var mac := exe_dir.path_join("../Resources/converter").path_join(exe_name).simplify_path()
	if OS.has_feature("macos") and FileAccess.file_exists(mac):
		return {"exe": mac, "args": tail}
	var script := ProjectSettings.globalize_path("res://tools/convert_all.py")
	if not OS.has_feature("template") and FileAccess.file_exists(script):
		return _wrap_script(script, tail)
	return {}


static func _wrap_script(path: String, tail: PackedStringArray) -> Dictionary:
	if path.get_extension().to_lower() == "py":
		var py := "python" if OS.has_feature("windows") else "python3"
		var args := PackedStringArray([path])
		args.append_array(tail)
		return {"exe": py, "args": args}
	return {"exe": path, "args": tail}


# One converter stdout line -> {"kind": "progress"|"done"|"error"|"log", ...}.
static func parse_line(line: String) -> Dictionary:
	var t := line.strip_edges()
	if t == "DONE":
		return {"kind": "done"}
	if t.begins_with("ERROR"):
		return {"kind": "error", "message": t.substr(5).strip_edges()}
	if t.begins_with("PROGRESS "):
		var rest := t.substr(9)
		var sp := rest.find(" ")
		var frac := rest if sp < 0 else rest.substr(0, sp)
		var name := "" if sp < 0 else rest.substr(sp + 1).strip_edges()
		var parts := frac.split("/")
		if parts.size() == 2 and parts[0].is_valid_int() and parts[1].is_valid_int() \
				and int(parts[1]) > 0:
			return {"kind": "progress", "i": int(parts[0]), "n": int(parts[1]), "name": name}
	return {"kind": "log", "text": t}
