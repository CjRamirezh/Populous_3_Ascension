extends Node
# OURS: the FIRST autoload. Gets the original-derived game data under res://
# before anything else loads, or runs the first-run Setup screen to make it.
#
# A tester build ships with no gamedata/ at all (rule 3: it is derived from the
# player's own copy of the game). The converter writes user://gamedata.zip
# (entries "gamedata/...") and user://gamedata.json on the player's machine;
# mounting the zip with ProjectSettings.load_resource_pack makes
# res://gamedata/... resolve exactly as in a dev checkout, so none of the code's
# res://gamedata references change. docs/release/README.md 3.2.
#
# Order: this is listed before ScreenshotHarness in project.godot, and an
# autoload's _ready runs before the main scene is instanced, so a mount made
# here lands before Main (or anything it preloads) reads a file. When Setup is
# needed Main waits for it (Main._ready: `await DataMount.run_setup()`), so the
# front end is never drawn without data.
#
# In a dev/editor run where res://gamedata/levl2001.dat exists unpacked this does
# nothing. `--force-setup` (harness) pretends it does not and keeps everything
# in user://setup_scratch so the real user:// files are never touched.
#
# OUR OWN ASSETS (ascension_data/, and the runtime parts of ascension/) are read
# raw at runtime (GLTFDocument.append_from_file, Image.load_from_file,
# FileAccess), so Godot's importer is kept off them (ascension_data/.gdignore,
# ascension/.gdignore) and an exported PCK cannot carry them: the export writes
# only imported copies. tools/release/build.sh packs them, raw, into a
# stored ascension_data.zip beside the game (Contents/Resources inside a macOS
# .app), and mount_own_assets() lays it over res:// first, so every
# res://ascension_data/... path resolves exactly as in a dev checkout.

const Model = preload("res://ui/SetupModel.gd")
const SetupScreenScript = preload("res://ui/SetupScreen.gd")
const LaunchArgs = preload("res://LaunchArgs.gd")
const UserDirMove = preload("res://UserDirMove.gd")

signal setup_finished

# True from _ready until run_setup() ends: the data is not mounted yet.
var setup_pending := false
# True once the zip is mounted (or the data is unpacked beside the project).
var mounted := false
# Where gamedata.zip / gamedata.json live.
var data_dir := "user://"
var forced := false


func _init() -> void:
	# Before anything opens user://: bring the pre-rename folder across.
	UserDirMove.run()


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	mount_own_assets()
	log_native_route()
	var args := LaunchArgs.user_args()
	forced = "--force-setup" in args
	if forced:
		data_dir = "user://setup_scratch"
		DirAccess.make_dir_recursive_absolute(data_dir)
		remove_data_files(data_dir)       # a forced run always starts from nothing
	elif unpacked_present():
		mounted = true
		return
	if Model.have_valid_data(data_dir):
		if mount(data_dir):
			return
	setup_pending = true
	print("DATA_MOUNT setup needed (data_dir=%s forced=%s)" % [data_dir, forced])


# A dev checkout: the converted data sits unpacked under res://gamedata.
static func unpacked_present() -> bool:
	return FileAccess.file_exists("res://gamedata/levl2001.dat")


const OWN_ZIP := "ascension_data.zip"


# An exported build: mount ascension_data.zip from beside the executable (or,
# in a macOS .app, Contents/Resources). A dev checkout has the files unpacked
# and mounts nothing. Returns true when a zip was mounted.
static func mount_own_assets() -> bool:
	if not OS.has_feature("template"):
		return false
	var exe_dir := OS.get_executable_path().get_base_dir()
	for p in [exe_dir.path_join(OWN_ZIP),
			exe_dir.path_join("../Resources").path_join(OWN_ZIP).simplify_path()]:
		if FileAccess.file_exists(p):
			var ok := ProjectSettings.load_resource_pack(p)
			print("ASSET_MOUNT %s -> %s" % [p, "ok" if ok else "FAILED"])
			return ok
	print("ASSET_MOUNT no %s beside %s — Ascension assets unavailable" % [OWN_ZIP, exe_dir])
	return false


# An exported build says once, at start-up, whether the route planner's C++
# library loaded from beside the executable (sim/NativeRoute.gd beside_exe), so
# a player's log and the CI smoke tests can tell; a dev checkout says nothing
# here (Main logs ROUTE_PLANNER when the first level builds its planner).
static func log_native_route() -> void:
	if not OS.has_feature("template"):
		return
	var nr = load("res://sim/NativeRoute.gd")
	print("ROUTE_LIB %s (%s)" % ["native" if nr.available() else "missing", nr.load_note])


# The log line for data converted from a MODIFIED copy (a community patch such
# as 1.6, or a partial install), from the manifest's "modified" record
# (tools/convert_all.py modified_copy); "" for an untouched 1.02 copy. Nothing
# on screen: a patch's own players see what they always see; the log is for
# bug reports, where "this icon looks wrong" may be the patch's icon.
static func modified_note(m: Dictionary) -> String:
	var mod = m.get("modified")
	if not (mod is Dictionary):
		return ""
	var first: Array = (mod.get("changed", []) as Array).slice(0, 5)
	return "DATA_MODIFIED_COPY %d changed, %d added, %d missing vs retail 1.02 (first changed: %s)" % [
		int(mod.get("changed_count", 0)), int(mod.get("added_count", 0)),
		int(mod.get("missing_count", 0)), ", ".join(first)]


# Mount `dir`/gamedata.zip over res://. False if Godot refused it.
func mount(dir: String) -> bool:
	var zip := dir.path_join(Model.ZIP_NAME)
	var ok := ProjectSettings.load_resource_pack(zip)
	print("DATA_MOUNT %s -> %s" % [zip, "ok" if ok else "FAILED"])
	var note := modified_note(Model.read_manifest(dir.path_join(Model.MANIFEST_NAME)))
	if note != "":
		print(note)
	mounted = ok
	return ok


static func remove_data_files(dir: String) -> void:
	for f in [Model.ZIP_NAME, Model.MANIFEST_NAME]:
		var p: String = dir.path_join(f)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	remove_temp_dirs(dir)


# The converter's own work folders (convert_tmp/, and installer_tmp/ for the
# installer route, ~500 MB). It deletes them itself when it ends, but a killed
# converter (Cancel, quitting mid-conversion) cannot, so Setup sweeps them.
const TEMP_DIRS := ["convert_tmp", "installer_tmp"]


static func remove_temp_dirs(dir: String) -> void:
	for d in TEMP_DIRS:
		_remove_tree(dir.path_join(d))


static func _remove_tree(path: String) -> void:
	var da := DirAccess.open(path)
	if da == null:
		return
	da.include_hidden = true
	for f in da.get_files():
		DirAccess.remove_absolute(path.path_join(f))
	for sub in da.get_directories():
		_remove_tree(path.path_join(sub))
	DirAccess.remove_absolute(path)


# Debug menu "Re-run conversion": forget the converted data so the next launch
# runs Setup again (a mounted pack cannot be unmounted, so it takes a restart).
# Returns true when files were removed.
func rerun_conversion() -> bool:
	var had := Model.have_valid_data(data_dir) \
		or FileAccess.file_exists(data_dir.path_join(Model.MANIFEST_NAME))
	remove_data_files(data_dir)
	print("DATA_MOUNT conversion cleared (had data: %s)" % had)
	return had


# Run the Setup screen to completion, mount the result, return. Main awaits it.
func run_setup() -> void:
	if not setup_pending:
		return
	var layer := CanvasLayer.new()
	layer.layer = 128
	add_child(layer)
	var screen: Control = SetupScreenScript.new()
	screen.data_dir = data_dir
	layer.add_child(screen)
	await screen.finished
	if not mount(data_dir) and not forced:
		push_error("DataMount: the converted data would not mount")
	setup_pending = false
	layer.queue_free()
	setup_finished.emit()


# The program is closing (an autoload leaves the tree only then; Main's
# _exit_tree also runs on every level change). Drop the Ascension models' parse
# cache, a static of meshes and textures, while the renderer is still up, rather
# than leaving it to GDScript's own teardown after the rendering server is gone.
func _exit_tree() -> void:
	const AM_PATH := "res://render/AscensionModels.gd"
	if ResourceLoader.has_cached(AM_PATH):
		load(AM_PATH).clear_parse_cache()
