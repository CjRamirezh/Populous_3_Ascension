extends Node3D
#
# VERIFICATION ONLY — render/BuildingSmoke.gd against a real hut, without
# touching Main.gd (another session owns it while this was written).
#
#   tools/smoke_preview.sh out.png [frames] [-- args]
#
# Builds the same node shape Main._dress_from_level does — a Node3D at the
# building's stand point with the model as its child, rotated by the file
# angle — then attaches the smoke module to it exactly as the recommended
# wiring would. What it proves is what a unit test cannot: that the plume
# lands on the CHIMNEY of the drawn model, at a believable size.
#
# User args: --model obj145  --occupants N  --angle A  --turns T
#            --spin (orbit the camera)  --all (a row of models)

const ModelLoader = preload("res://render/ModelLoader.gd")
const BuildingSmoke = preload("res://render/BuildingSmoke.gd")
const EffectSprites = preload("res://render/EffectSprites.gd")
const DrawClock = preload("res://sim/DrawClock.gd")

var _smokes: Array = []


# The plume's frames ride the drawn-frame clock (Main steps it in-game).
func _process(delta: float) -> void:
	DrawClock.advance(delta)


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var model := _arg(args, "--model", "obj145")
	var occupants := int(_arg(args, "--occupants", "3"))
	var angle := int(_arg(args, "--angle", "0"))
	var subtype := int(_arg(args, "--subtype", "1"))
	var yaw := float(_arg(args, "--yaw", "0.6"))
	var show_all := args.has("--all")

	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.32, 0.40, 0.30)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(1, 1, 1)
	e.ambient_light_energy = 0.9
	env.environment = e
	add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation = Vector3(-1.0, 0.6, 0.0)
	sun.shadow_enabled = false
	add_child(sun)

	var models = ModelLoader.new()
	if not models.load_models():
		printerr("SMOKE_PREVIEW: no models in gamedata/ — run the converter")
		return
	var fx = EffectSprites.new()
	if not fx.load_bank():
		printerr("SMOKE_PREVIEW: no effect bank")
		return

	# (model, subtype, occupants) — a full hut, a part-full hut, the tower.
	var jobs := [[model, subtype, occupants]]
	if show_all:
		jobs = [["obj145", 1, 3], ["obj146", 2, 2], ["obj147", 3, 5],
				["obj117", 4, 1], ["obj148", 1, 3]]
	var span := 0.0
	for j in jobs:
		var name: String = j[0]
		var size: float = models.world_size(name)
		if size <= 0.0:
			printerr("SMOKE_PREVIEW: no model ", name)
			continue
		var node := Node3D.new()
		var mi: MeshInstance3D = models.instance(name, size)
		if mi == null:
			continue
		node.add_child(mi)
		node.position = Vector3(span, 0.0, 0.0)
		node.rotation.y = -float(angle) / 2048.0 * TAU
		add_child(node)
		# ---- THE WIRING UNDER TEST -------------------------------------
		var smoke = BuildingSmoke.new()
		if smoke.setup(node, name, int(j[1]), angle, fx):
			smoke.set_occupants(int(j[2]))
			_smokes.append(smoke)
			print("SMOKE_ON %s subtype=%d occupants=%d -> subtype 0x%02x at %s"
				% [name, int(j[1]), int(j[2]), smoke.subtype(), smoke.position])
		else:
			print("SMOKE_OFF %s subtype=%d (no chimney or no attach data)"
				% [name, int(j[1])])
		span += size * 1.6

	# A patch of ground so the hut is not floating in the void.
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(maxf(span, 8.0) + 8.0, 16.0)
	ground.mesh = pm
	var gm := StandardMaterial3D.new()
	gm.albedo_color = Color(0.36, 0.42, 0.24)
	gm.roughness = 1.0
	ground.material_override = gm
	ground.position = Vector3(maxf(span - 4.0, 0.0) * 0.5, -0.005, 0.0)
	add_child(ground)

	var cam := Camera3D.new()
	cam.near = 0.05
	cam.far = 200.0
	cam.fov = 45.0
	var centre := Vector3(maxf(span - 4.0, 0.0) * 0.5, 1.2, 0.0)
	var dist: float = maxf(span * 0.8, 6.0)
	add_child(cam)
	cam.position = centre + Vector3(sin(yaw), 0.55, cos(yaw)) * dist
	cam.look_at(centre, Vector3.UP)
	cam.make_current()


func _arg(args: PackedStringArray, key: String, dflt: String) -> String:
	for i in range(args.size() - 1):
		if args[i] == key:
			return args[i + 1]
	return dflt
