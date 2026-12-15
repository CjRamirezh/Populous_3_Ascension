extends Node3D
#
# VERIFICATION ONLY — render/PlacementMarker.gd against real ground, without
# touching Main.gd (another session owns it while this was written).
#
#   tools/placement_preview.sh out.png [frames] [-- args]
#
# Builds a small terrain patch from sim/World.gd through the same
# GlobeMesh.cell_pos_f the marker itself uses, then drives the marker exactly
# as the recommended Main wiring would. What it proves is what a unit test
# cannot: that the outline lands on the footprint's OWN border, with square
# corners and one flat colour, and that an L-shaped region draws as a region
# rather than as nine separate squares.
#
# User args:
#   --shape rect|L|plus|big|line   which footprint to draw
#   --blocked none|all|half|corner what the buildable predicate refuses
#   --angle A                      raw orientation for the anchor arrow
#   --anchor 0|1                   draw the anchor arrow at all
#   --hill 0|1                     put a slope under it (terrain-hugging check)
#   --theme <x>                    landscape theme letter
#   --yaw R --pitch P --dist D     camera

const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PlacementMarker = preload("res://render/PlacementMarker.gd")
const TerrainMaterial = preload("res://render/TerrainMaterial.gd")

const CX := 64
const CY := 64
const PATCH := 11          # cells drawn around the centre


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	var shape := _arg(args, "--shape", "rect")
	var blocked := _arg(args, "--blocked", "none")
	var angle := int(_arg(args, "--angle", "0"))
	var want_anchor := int(_arg(args, "--anchor", "1")) != 0
	var hill := int(_arg(args, "--hill", "1")) != 0
	var theme := _arg(args, "--theme", "c")
	var ground := _arg(args, "--ground", "tile")
	var yaw := float(_arg(args, "--yaw", "0.7"))
	var pitch := float(_arg(args, "--pitch", "0.62"))
	var dist := float(_arg(args, "--dist", "13.0"))

	GlobeMesh.flat = true
	GlobeMesh.origin = Vector2(CX, CY)
	GlobeMesh.curve_k = 0.0            # no curvature: this is a bench, not a view

	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.10, 0.12, 0.16)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(1, 1, 1)
	e.ambient_light_energy = 1.0
	env.environment = e
	add_child(env)

	var world := PopWorld.new()
	for y in range(PopWorld.SIZE):
		for x in range(PopWorld.SIZE):
			var a := 120
			if hill:
				# A ridge running north-south through the footprint, so the
				# marker has to follow a real slope and a crease.
				a = 120 + int(90.0 * maxf(0.0, 3.0 - absf(float(x - CX - 2))))
			world.set_alt(x, y, a)

	_ground(world, theme if ground == "tile" else "")

	var marker = PlacementMarker.new()
	if not marker.setup(self, world, theme):
		printerr("PLACEMENT_PREVIEW: no terrain atlas for theme %s" % theme)
		return
	marker.set_buildable(_predicate(blocked))
	if blocked == "all":
		marker.set_blocked_all(true)
	var fp := _shape(shape)
	var anchor = fp[1] if want_anchor else null
	marker.show_at(CX, CY, fp[0], anchor, angle)

	# Print the case each cell resolved to: the numbers a human can check
	# against the engine's table without reading pixels.
	for c in marker.cells():
		var cell: Vector2i = c
		var m: Array = marker.masks_at(cell.x, cell.y)
		var tr: Array = PlacementMarker.case_tile(int(m[0]), int(m[1]))
		print("MARK cell=(%d,%d) orth=0x%x diag=0x%x -> tile %d (atlas %d) rot %d"
			% [cell.x - CX, cell.y - CY, int(m[0]), int(m[1]), int(tr[0]),
			PlacementMarker.atlas_tile(int(tr[0])), int(tr[1])])

	var centre := GlobeMesh.cell_pos_f(world, float(CX) + 0.5, float(CY) + 0.5)
	var cam := Camera3D.new()
	cam.near = 0.05
	cam.far = 400.0
	cam.fov = 45.0
	add_child(cam)
	cam.position = centre + Vector3(
		sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) * dist
	cam.look_at(centre, Vector3.UP)
	cam.make_current()


# Footprints. [offsets, anchor offset]
func _shape(name: String) -> Array:
	match name:
		"L":
			# Not a rectangle: this is what exercises marching squares.
			var l: Array = []
			for y in range(3):
				l.append(Vector2i(-1, y - 1))
			for x in range(2):
				l.append(Vector2i(x, 1))
			return [l, Vector2i(-1, 0)]
		"plus":
			return [[Vector2i(0, -1), Vector2i(-1, 0), Vector2i(0, 0),
				Vector2i(1, 0), Vector2i(0, 1)], Vector2i(0, 0)]
		"big":
			return [PlacementMarker.rect_footprint(5, 4), Vector2i(0, 0)]
		"line":
			return [PlacementMarker.rect_footprint(4, 1), Vector2i(0, 0)]
		"hole":
			# A ring with a one-cell hole: forces the inside-corner pieces.
			var r: Array = []
			for y in range(-2, 3):
				for x in range(-2, 3):
					if x != 0 or y != 0:
						r.append(Vector2i(x, y))
			return [r, Vector2i(-2, -2)]
	return [PlacementMarker.rect_footprint(3, 3), Vector2i(0, 0)]


func _predicate(kind: String) -> Callable:
	match kind:
		"half":
			return func(x: int, _y: int) -> bool: return x <= CX
		"corner":
			return func(x: int, y: int) -> bool: return not (x > CX and y > CY)
	return Callable()


# A plain terrain patch, drawn through the marker's own projection so any
# disagreement between the two is visible rather than hidden.
func _ground(world: PopWorld, theme: String) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for y in range(CY - PATCH, CY + PATCH):
		for x in range(CX - PATCH, CX + PATCH):
			var p := [
				GlobeMesh.cell_pos_f(world, x, y),
				GlobeMesh.cell_pos_f(world, x + 1, y),
				GlobeMesh.cell_pos_f(world, x, y + 1),
				GlobeMesh.cell_pos_f(world, x + 1, y + 1)]
			var uv := [Vector2(0, 0), Vector2(1, 0), Vector2(0, 1), Vector2(1, 1)]
			for i in [0, 2, 1, 1, 2, 3]:
				st.set_uv(uv[i])
				st.add_vertex(p[i])
	st.generate_normals()
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	# The theme's own plain ground fill (BL320 slot +4 of row 6), so the marker
	# is judged against ground of the right colour rather than a grey plane.
	var atlas_path := "res://gamedata/landscape/terrain_%s.png" % theme
	if FileAccess.file_exists(atlas_path):
		var img := Image.load_from_file(atlas_path)
		if img != null:
			img.convert(Image.FORMAT_RGBA8)
			m.albedo_texture = TerrainMaterial.tile_texture(img, 63)
	else:
		m.albedo_color = Color(0.36, 0.42, 0.24)
	add_child(mi)
	mi.material_override = m


func _arg(args: PackedStringArray, key: String, dflt: String) -> String:
	for i in range(args.size() - 1):
		if args[i] == key:
			return args[i + 1]
	return dflt
