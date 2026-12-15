extends Node3D
#
# VERIFICATION ONLY — look at render/LandSparkles.gd without touching Main.gd
# (another session owns it while this was written; same reason
# tools/SmokePreview.gd exists).
#
#   godot --path <proj> --resolution 1280x720 res://render/land_sparkles_preview.tscn \
#         -- --shot out.png --frames 40 [--radius 5] [--frame 0]
#
# Draws the marker field the module produces — one SMALL_SPARKLE per cell of
# the brush disc, at the decoded sink of 0xa0 engine units — over a plain
# ground plane at one cell per world unit, which is the flat renderer's own
# scale. What it proves is what a unit test cannot: that the marks read as
# small pale-white dots on a cell lattice, at the size and density the retail
# footage shows, and not as a carpet of white blobs.
#
# It is NOT the game: no terrain texture, no curvature, no camera decode. For
# the real thing, apply the Main.gd hook and use tools/screenshot.sh.

const LandSparkles = preload("res://render/LandSparkles.gd")
const EffectSprites = preload("res://render/EffectSprites.gd")

# Main.gd's own constants, copied because Main is not loadable from here.
const FX_WORLD_PER_PX := 6500.0 / (8.0 * 40786.0)   # SPRITE_WORLD_PER_TEXEL
const ALT_PER_CELL := 256.0                          # engine ratio
const CELL_WU := 1.0                                 # flat world: 1 cell = 1 wu


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var radius := int(_arg(args, "--radius", "5"))
	var frame := int(_arg(args, "--frame", "0"))

	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.20, 0.34, 0.48)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(1, 1, 1)
	e.ambient_light_energy = 1.0
	env.environment = e
	add_child(env)

	# A tan ground plane at the level of the raised land, so the dots are read
	# against something like the freshly-raised tan of the screenshot.
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(40, 40)
	ground.mesh = pm
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color8(163, 128, 88)
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ground.material_override = mat
	add_child(ground)

	var fx = EffectSprites.new()
	if not fx.load_bank():
		printerr("LAND_SPARKLES_PREVIEW: no effect bank — run the converter")
		return

	# The module's own footprint, drawn at the flat world's scale. The sink is
	# `SINK_UNITS` engine units; 512 units = one cell = one world unit here.
	var sink := float(LandSparkles.SINK_UNITS) / 512.0 * CELL_WU
	var n := 0
	for c in LandSparkles.brush_cells(0, 0, radius):
		var tex: ImageTexture = fx.tint_texture(
			LandSparkles.BASE + (frame % LandSparkles.FRAMES),
			LandSparkles.TINT)
		if tex == null:
			continue
		var s := Sprite3D.new()
		s.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		s.shaded = false
		s.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		s.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
		s.pixel_size = FX_WORLD_PER_PX
		s.texture = tex
		# Bottom-centre on its point in screen space, as Main._fx_anchor
		# (render/SpriteAnchor.gd), then the decoded sink.
		s.offset = preload("res://render/SpriteAnchor.gd").sprite3d_offset(-1,
			tex.get_width(), tex.get_height())
		# brush_cells wraps, so re-centre on the origin for the preview.
		var cx := float(c.x if c.x < 64 else c.x - 128)
		var cy := float(c.y if c.y < 64 else c.y - 128)
		s.position = Vector3(cx * CELL_WU, -sink, -cy * CELL_WU)
		add_child(s)
		n += 1

	var cam := Camera3D.new()
	cam.fov = 30.0
	cam.position = Vector3(0.0, 7.0, 11.0)
	cam.rotation = Vector3(deg_to_rad(-28.0), 0.0, 0.0)
	cam.near = 0.3
	cam.far = 140.0
	add_child(cam)
	cam.current = true
	print("LAND_SPARKLES_PREVIEW: radius=%d cells=%d sink=%.3f wu"
		% [radius, n, sink])


func _arg(args: PackedStringArray, key: String, dflt: String) -> String:
	for i in range(args.size()):
		if args[i] == key and i + 1 < args.size():
			return args[i + 1]
	return dflt
