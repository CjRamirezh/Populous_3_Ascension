extends RefCounted
# THE NATIVE ROUTE CORE, loaded if it was built (native/README.md).
#
# The route planner's search (sim/RoutePlanner.gd) costs 130-230 ms per failing
# search in GDScript (docs/battle_soak.md row 9). native/src/route_core.cpp is
# a line-for-line C++ port of its hot core that must answer BYTE-IDENTICALLY:
# same route, same flags, same memo contents, same stats. The GDScript stays
# the reference and the fallback.
#
# Selection (Settings.route_native, `--gfx route_native=auto|off`):
#   auto  native when the library loads, else GDScript (the default)
#   off   GDScript always
# `--route-native-check` (harness) runs EVERY search both ways and prints
# ROUTE_NATIVE_MISMATCH on any difference (RoutePlanner._drive_checked).
#
# The library is loaded at RUNTIME, from a config that is deliberately not
# named *.gdextension: the editor auto-loads those and logs an engine ERROR
# when the library is missing, which would fail the suite on a checkout that
# has not built it. A missing library is silent here: GDScript runs.

const CFG := "res://native/populous_native.gdext.cfg"
const CLASS := "RouteCore"

static var _tried := false
static var _ok := false
static var load_note := ""


# The library file this platform would load, or "" if the config names none.
static func library_path() -> String:
	var cfg := ConfigFile.new()
	if cfg.load(CFG) != OK:
		return ""
	var arch := Engine.get_architecture_name()
	var dbg := "debug" if OS.is_debug_build() else "release"
	var os_name := OS.get_name().to_lower()
	if os_name == "macos":
		return str(cfg.get_value("libraries", "macos." + dbg, ""))
	if os_name == "linux" or os_name.ends_with("bsd"):
		os_name = "linux"
	return str(cfg.get_value("libraries", "%s.%s.%s" % [os_name, dbg, arch], ""))


static func available() -> bool:
	if _tried:
		return _ok
	_tried = true
	if ClassDB.class_exists(CLASS):
		_ok = true
		load_note = "already loaded"
		return true
	var lib := library_path()
	if lib == "" or not (FileAccess.file_exists(lib) or beside_exe(lib) != ""):
		load_note = "no library (%s)" % (lib if lib != "" else "no config entry")
		return false
	var st := GDExtensionManager.load_extension(CFG)
	_ok = ClassDB.class_exists(CLASS)
	load_note = "load_extension=%d" % st
	return _ok


# An exported build cannot load a library out of its PCK, so the release builds
# ship it beside the executable (tools/release/build.sh): Godot's loader
# (open_dynamic_library) falls back to <exe dir>/<file name> when the res://
# path is missing, and on macOS also to <exe dir>/../Frameworks/<file name>,
# where a signed .app keeps its libraries. Returns the path found, or "".
# (After D. Can Celasun's Linux build, Josh-Ascension/Populous_3_Ascension#1.)
static func beside_exe(lib: String) -> String:
	if not OS.has_feature("template"):
		return ""
	var dir := OS.get_executable_path().get_base_dir()
	for d in [dir, dir.path_join("../Frameworks")]:
		var p: String = (d as String).path_join(lib.get_file())
		if FileAccess.file_exists(p):
			return p
	return ""


# A fresh core, or null when the library is absent or `mode` is "off".
static func make(mode := "auto"):
	if mode == "off" or not available():
		return null
	return ClassDB.instantiate(CLASS)
