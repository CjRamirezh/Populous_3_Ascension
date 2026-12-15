extends SceneTree
#
# Renders tools/LevelPreviewBuilder.gd's level through a camera and saves a PNG:
# the same scene the @tool node (tools/LevelPreview.tscn) puts in the editor
# viewport, for runs where the editor is not available. Use tools/level_preview_shot.sh.
#
#   --script res://tools/level_preview_shot.gd -- <level> <look> <out.png>
#       [--frames N] [--dist D] [--yaw DEG] [--pitch DEG] [--focus X,Y]
#       [--no-buildings] [--no-trees] [--units]

const Builder = preload("res://tools/LevelPreviewBuilder.gd")

var _frames := 0
var _want := 30
var _out := ""
var _built := false


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() < 3:
		print("SCREENSHOT_FAILED: usage: <level> <look> <out.png> [opts]")
		quit(2)
		return
	var level := a[0]
	var look := a[1]
	_out = a[2]
	var dist := 30.0
	var yaw := 0.0
	var pitch := 38.0
	var focus_arg := ""
	var bld := true
	var trees := true
	var units := false
	var i := 3
	while i < a.size():
		match a[i]:
			"--frames": _want = int(a[i + 1]); i += 1
			"--dist": dist = float(a[i + 1]); i += 1
			"--yaw": yaw = float(a[i + 1]); i += 1
			"--pitch": pitch = float(a[i + 1]); i += 1
			"--focus": focus_arg = a[i + 1]; i += 1
			"--no-buildings": bld = false
			"--no-trees": trees = false
			"--units": units = true
		i += 1
	var root3d := Node3D.new()
	root3d.name = "LevelPreview"
	root.add_child(root3d)
	var b = Builder.new()
	if not b.build(root3d, level, look, bld, trees, units):
		print("SCREENSHOT_FAILED: level %s did not load" % level)
		quit(3)
		return
	print("LEVEL_PREVIEW level=%s look=%s %s focus=%s" % [level, look, str(b.stats), str(b.focus)])
	# Orbit camera round the start focus (or --focus, game-frame cells).
	var f: Vector2 = b.focus
	if focus_arg != "":
		var p := focus_arg.split(",")
		f = Vector2(float(p[0]), float(p[1]))
	var at = Builder.GlobeMesh.cell_pos(b.world, int(f.x), int(f.y))
	var cam: Camera3D = root3d.get_node("EditorCameraHint")
	var dir := Vector3(sin(deg_to_rad(yaw)) * cos(deg_to_rad(pitch)), sin(deg_to_rad(pitch)),
		cos(deg_to_rad(yaw)) * cos(deg_to_rad(pitch)))
	cam.look_at_from_position(at + dir * dist, at, Vector3.UP)
	cam.make_current()
	_built = true


func _process(_delta: float) -> bool:
	if not _built:
		return false
	_frames += 1
	if _frames < _want:
		return false
	var img := root.get_viewport().get_texture().get_image()
	if img == null or img.save_png(_out) != OK:
		print("SCREENSHOT_FAILED: could not save ", _out)
		quit(4)
		return true
	print("SHOT_SAVED ", _out, " ", img.get_size())
	quit(0)
	return true
