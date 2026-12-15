extends SceneTree
# Contact sheet of the 25 Ascension planet-select worlds, each rendered through
# the real shader and per-level data (render/solar/solar_planet.gdshader,
# ui/PlanetSelectAscension.level_data), beside the plstxNNN image it is built
# from. Five rows of five cells; each cell is [plstx | planet], lit from the
# upper left with the eye fill the screen uses. Must run WINDOWED (headless
# renders nothing):
#   tools/godot_window.sh /tmp/log --path . --script res://tools/solar_planet_sheet.gd \
#       -- out.png [map|terrain]
const CELL := 160
const Asc = preload("res://ui/PlanetSelectAscension.gd")
const PlanetShader = preload("res://render/solar/solar_planet.gdshader")

var _out := "/tmp/solar_planets.png"
var _mode := "map"
var _vp: SubViewport
var _mat: ShaderMaterial
var _level := 1
var _frames := 0
var _sheet: Image


func _init() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() > 0:
		_out = a[0]
	if a.size() > 1:
		_mode = a[1]
	_vp = SubViewport.new()
	_vp.size = Vector2i(CELL, CELL)
	_vp.own_world_3d = true
	_vp.transparent_bg = false
	_vp.msaa_3d = Viewport.MSAA_4X
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(_vp)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.02, 0.027, 0.05)
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var we := WorldEnvironment.new()
	we.environment = env
	_vp.add_child(we)
	var cam := Camera3D.new()
	cam.fov = 30.0
	_vp.add_child(cam)
	cam.look_at_from_position(Vector3(0, 0, 4.2), Vector3.ZERO, Vector3.UP)
	cam.current = true
	var sphere := SphereMesh.new()
	sphere.radial_segments = 96
	sphere.rings = 48
	sphere.radius = 1.0
	sphere.height = 2.0
	var mi := MeshInstance3D.new()
	mi.mesh = sphere
	_mat = ShaderMaterial.new()
	_mat.shader = PlanetShader
	_mat.set_shader_parameter("sun_pos", Vector3(-60, 40, 60))
	mi.material_override = _mat
	_vp.add_child(mi)
	_sheet = Image.create(CELL * 2 * 5, CELL * 5, false, Image.FORMAT_RGBA8)
	_set_level(1)


func _set_level(lv: int) -> void:
	_level = lv
	_frames = 0
	var d: Dictionary = Asc.level_data(lv)
	var map := _mode == "map"
	_mat.set_shader_parameter("alt_tex", d["alt"])
	_mat.set_shader_parameter("shelf_tex", d["shelf"])
	if d.has("ground"):
		_mat.set_shader_parameter("ground", d["ground"])
	_mat.set_shader_parameter("ocean_deep", d["deep"])
	_mat.set_shader_parameter("ocean_shallow", d["shallow"])
	_mat.set_shader_parameter("atmo", d["atmo_map"] if map else d["atmo"])
	_mat.set_shader_parameter("map_albedo", 1.0 if map else 0.0)
	_mat.set_shader_parameter("spin", float(lv) * 1.3)
	_mat.set_shader_parameter("seed", float(lv) * 3.7)


func _process(_dt: float) -> bool:
	_frames += 1
	if _frames < 4:
		return false
	var img := _vp.get_texture().get_image()
	img.convert(Image.FORMAT_RGBA8)
	var i := _level - 1
	var ox := (i % 5) * CELL * 2
	var oy := (i / 5) * CELL
	var src := Image.load_from_file(ProjectSettings.globalize_path(
		"res://gamedata/panel/planets/plstx%03d.png" % _level))
	if src != null and not src.is_empty():
		src.convert(Image.FORMAT_RGBA8)
		src.resize(CELL, CELL, Image.INTERPOLATE_BILINEAR)
		_sheet.blit_rect(src, Rect2i(0, 0, CELL, CELL), Vector2i(ox, oy))
	_sheet.blit_rect(img, Rect2i(0, 0, CELL, CELL), Vector2i(ox + CELL, oy))
	if _level >= 25:
		_sheet.save_png(_out)
		print("SHEET_SAVED ", _out)
		quit()
		return true
	_set_level(_level + 1)
	return false
