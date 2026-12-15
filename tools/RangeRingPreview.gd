extends Node3D
#
# VERIFICATION ONLY — render/SpellRangeRing.gd against real terrain, without
# touching Main.gd (other sessions own it while this was written).
#
#   tools/range_ring_preview.sh out.png [frames] [-- args]
#
# Builds a small flat-world scene with a hill in it, seats the ring on the
# decoded arithmetic, and looks at it from roughly the engine's camera angle.
# What this proves that a unit test cannot: that 85 puffs at the DECODED radius
# read as a dotted circle rather than a solid band, that they ride the terrain,
# and that the pale AL0 colour survives the renderer.
#
# User args:
#   --range 3072   spell range in POSITION UNITS (Blast's SP_W_RANGE_BLAST)
#   --advance 0.0  seconds of rotation to run before the shot, for A/B pairs
#   --pitch 0.36   camera elevation in radians
#   --yaw 0.0      camera bearing in radians
#   --flat         no hill, so puff spacing can be measured without relief

const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const EffectSprites = preload("res://render/EffectSprites.gd")
const SpellRangeRing = preload("res://render/SpellRangeRing.gd")

var _ring = null
var _centre := Vector2(64.0, 64.0)
var _range_units := 3072.0


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	_range_units = float(_arg(args, "--range", "3072"))
	var advance := float(_arg(args, "--advance", "0.0"))
	var pitch := float(_arg(args, "--pitch", "0.36"))
	var yaw := float(_arg(args, "--yaw", "0.0"))

	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.12, 0.16, 0.22)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(1, 1, 1)
	# Deliberately dim: the puffs are an ALPHA BLEND toward near-white, so a
	# blown-out backdrop hides exactly the thing under test.
	e.ambient_light_energy = 0.35
	env.environment = e
	add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation = Vector3(-1.0, 0.6, 0.0)
	sun.shadow_enabled = false
	add_child(sun)

	# The FLAT world, which is what Main runs — the ring's placement goes
	# through cell_pos_f, and on the sphere that means something else.
	GlobeMesh.flat = true
	GlobeMesh.origin = _centre
	GlobeMesh.region_on = false

	var world := PopWorld.new()
	var hilly := not args.has("--flat")
	for y in range(PopWorld.SIZE):
		for x in range(PopWorld.SIZE):
			var a := 200
			if hilly:
				# One ridge crossing the ring, so "does it ride the terrain"
				# has something to answer with.
				var d := float(x) - 64.0
				a = 200 + int(420.0 * exp(-d * d / 18.0))
			world.set_alt(x, y, a)

	var fx = EffectSprites.new()
	if not fx.load_bank():
		printerr("RANGE_RING_PREVIEW: no effect bank — run the converter")
		return

	_ground(world)

	_ring = SpellRangeRing.new()
	if not _ring.setup(self, world, fx):
		printerr("RANGE_RING_PREVIEW: ring setup failed")
		return
	# Advance in DRAW-SIZED steps so the reconstructed frame tick lands where
	# it would in play, rather than in one big jump.
	var step := 1.0 / SpellRangeRing.DRAW_FPS
	var t := 0.0
	while t < advance:
		_ring.update(_centre, _range_units, step)
		t += step
	_ring.update(_centre, _range_units, step)
	print("RANGE_RING radius=%.2f cells  phase=%d  tick=%d  spacing=%.3f cells"
		% [_range_units / SpellRangeRing.UNITS_PER_CELL, _ring.phase(),
			_ring.tick(),
			TAU * (_range_units / SpellRangeRing.UNITS_PER_CELL)
				/ float(SpellRangeRing.PUFFS)])

	var centre3 := GlobeMesh.cell_pos_f(world, _centre.x, _centre.y)
	var cam := Camera3D.new()
	cam.near = 0.30
	cam.far = 140.0
	cam.fov = 45.0
	add_child(cam)
	var r := _range_units / SpellRangeRing.UNITS_PER_CELL
	var dist: float = maxf(r * 2.6, 8.0)
	cam.position = centre3 + Vector3(sin(yaw) * cos(pitch), sin(pitch),
		cos(yaw) * cos(pitch)) * dist
	cam.look_at(centre3, Vector3.UP)
	cam.make_current()


# A plain lit mesh of the same grid the ring samples, so the puffs have
# something to sit on. Deliberately NOT the real terrain material: this scene
# is testing the ring, and a flat matte ground is the clearest backdrop for
# judging whether the puffs are discrete.
func _ground(world) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var lo := 48
	var hi := 80
	for y in range(lo, hi):
		for x in range(lo, hi):
			var p00 := GlobeMesh.cell_pos_f(world, float(x), float(y))
			var p10 := GlobeMesh.cell_pos_f(world, float(x + 1), float(y))
			var p11 := GlobeMesh.cell_pos_f(world, float(x + 1), float(y + 1))
			var p01 := GlobeMesh.cell_pos_f(world, float(x), float(y + 1))
			for v in [p00, p10, p11, p00, p11, p01]:
				st.set_color(Color(0.30, 0.38, 0.22))
				st.add_vertex(v)
	st.generate_normals()
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.roughness = 1.0
	# CULL_DISABLED on purpose: this is a throwaway backdrop and its winding is
	# not the thing under test. CLAUDE.md's rule about the globe needing
	# CULL_BACK is about the real terrain, which this is not.
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	mi.material_override = m
	add_child(mi)


func _arg(args: PackedStringArray, key: String, dflt: String) -> String:
	for i in range(args.size() - 1):
		if args[i] == key:
			return args[i + 1]
	return dflt
