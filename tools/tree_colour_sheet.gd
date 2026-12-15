extends SceneTree
#
# Renders a row of tree models, the ORIGINALS' meshes or the Ascension (Meshy)
# ones, standing on nothing against a flat neutral background, through the
# game's own model shading (tools/LevelPreviewBuilder.gd's ascension look: the
# same ModelLoader, AscShade defines, LevelDress.ascension_mesh path). Used by
# tools/ascension/match_tree_colours.py to measure what each tree's foliage
# really shows on screen, and to build the contact sheets.
#
#   godot --path . --script res://tools/tree_colour_sheet.gd -- <out.png> <original|meshy> <obj013,obj014,...>
#       [--frames N] [--pitch DEG] [--yaw DEG] [--bg 0.43]
#
# Trees stand 2.2 world units apart along X (centre column 0), orthographic
# camera 6.2 units tall, so one tree owns one screen column of width H*16/9/5
# (a fifth of the frame at 5 trees). Prints TREE_SHEET with the column centres
# in pixels.

const Builder = preload("res://tools/LevelPreviewBuilder.gd")

var _frames := 0
var _want := 20
var _out := ""
var _built := false


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	_out = a[0]
	var mode := a[1]
	var names := a[2].split(",")
	var pitch := 30.0
	var yaw := 0.0
	var bg := 0.43
	var i := 3
	while i < a.size():
		match a[i]:
			"--frames": _want = int(a[i + 1]); i += 1
			"--pitch": pitch = float(a[i + 1]); i += 1
			"--yaw": yaw = float(a[i + 1]); i += 1
			"--bg": bg = float(a[i + 1]); i += 1
		i += 1
	var root3d := Node3D.new()
	root.add_child(root3d)
	var b = Builder.new()
	if not b.build(root3d, 2001, "ascension", false, false, false):
		print("SCREENSHOT_FAILED: level")
		quit(3)
		return
	for ch in root3d.get_children():
		if ch.name == "Terrain":
			(ch as Node3D).visible = false
		elif ch is WorldEnvironment:
			var env: Environment = (ch as WorldEnvironment).environment
			env.background_mode = Environment.BG_COLOR
			env.background_color = Color(bg, bg, bg)
	var n := names.size()
	var sp := 2.2
	for k in range(n):
		var name := names[k]
		var size: float = b.models.world_size(name)
		var mi: MeshInstance3D = b.models.instance(name, size, 0)
		if mode == "meshy":
			var am = Builder.LevelDress.ascension_mesh(b, name, size, 0)
			if am != null:
				mi.mesh = am
			else:
				print("NO_ASC_MESH ", name)
		var node := Node3D.new()
		node.add_child(mi)
		node.position = Vector3((k - (n - 1) * 0.5) * sp, 0.0, 0.0)
		root3d.add_child(node)
	var cam: Camera3D = root3d.get_node("EditorCameraHint")
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = 6.2
	cam.near = 0.1
	cam.far = 100.0
	var d := Vector3(sin(deg_to_rad(yaw)) * cos(deg_to_rad(pitch)), sin(deg_to_rad(pitch)),
		cos(deg_to_rad(yaw)) * cos(deg_to_rad(pitch)))
	var at := Vector3(0, 0.8, 0)
	cam.look_at_from_position(at + d * 20.0, at, Vector3.UP)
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
		print("SCREENSHOT_FAILED: save")
		quit(4)
		return true
	print("SHOT_SAVED ", _out, " ", img.get_size())
	quit(0)
	return true
