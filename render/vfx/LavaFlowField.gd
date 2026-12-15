extends RefCounted
#
# THE "flow" VOLCANO LAVA (OURS; Settings.volcano_vfx = "flow", driven by
# render/vfx/VolcanoVfx.gd, drawn by render/vfx/lava_flow.gdshader).
#
# RENDER ONLY. The sim decides where lava is: the fire agent's spread
# (docs/engine/decodes/volcano_quake_fire.md §3) writes the per-cell burn byte,
# and a cell is molten while that byte is in the fire half (> 128). This field
# reads the byte and the altitudes once per GAME TURN and writes neither.
#
# Once per turn it uploads two small textures over a (2*box+2)^2 region round
# the vent (one texel per grid cell, the cell's value at its grid corner, so
# filtering is bilinear across the cell as the terrain's own burn rows are):
#   heat_tex  R  this turn's heat, (burn - 128) / 127, 0 where burn <= 128
#             G  the previous turn's heat (the front is interpolated from it)
#             B  "has burned": 255 while hot, then down MEM_STEP a turn — the
#                cooled basalt skin left behind, on the sim's turn clock
#   flow_tex  RG the downhill vector, 0.5-biased, in GRID units (x, y): the
#                direction is the sim's own rule (Spells.downhill_dir — the
#                lowest of the 3x3, the engine's tie order; FUN_0044df40's
#                `+0x0e >> 4`), its length the speed from the drop to that
#                neighbour (0 in a pit: the lava pools)
#             B  the speed alone (the slope)
#   alt_tex   R32F the ground height (wu) at each corner: the flow raises and
#                lowers the ground every turn, and the vertex shader follows it
# The mesh is ONE fixed grid over the region (SUB steps per cell), built once;
# the vertex shader lifts it onto alt_tex and the fragment shader discards
# whatever nothing has lit. No per-cell node, no per-turn mesh rebuild.
#
# THE FRONT. The shader draws heat = min(mix(prev, cur, frac), cur), frac the
# drawn-frame fraction of the turn: an advancing cell grows from its old heat to
# the new one over the turn, and the result is never above THIS turn's value
# anywhere (bilinear interpolation is linear, so the min of two bilinears is
# below the bilinear of cur). Where every corner's cur is 0 nothing molten is
# drawn. front_heat() below is the same expression, for the tests.

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PopWorld = preload("res://sim/World.gd")
const FireKit = preload("res://render/vfx/FireKit.gd")
const Spells = preload("res://sim/Spells.gd")

const BURN_FIRE := 128            # the burn byte's fire half (cliff0 rows 32..63)
const SUB := 2                    # mesh sub-steps per cell edge
const LIFT := 0.03                # wu above the ground
# OURS: the cooled skin left where lava stood fades over 255 / MEM_STEP turns
# (~20 s at the engine's 12 turns/s) once the sim's fire there is out. The
# cooling itself (darkening, crusting, slowing) is the burn byte's own decay.
const MEM_STEP := 1
# OURS: the slope that runs at full speed (wu of drop per wu along the step).
const FULL_SLOPE := 0.5

var cx := 0
var cy := 0
var box := 16
var n := 34
var cur := PackedByteArray()
var prev := PackedByteArray()
var mem := PackedByteArray()
var flow := PackedByteArray()      # n*n*4 RGBA8
var heat_tex: ImageTexture = null
var flow_tex: ImageTexture = null
var alt_tex: ImageTexture = null    # R32F: ground height in wu at each corner
var mat: ShaderMaterial = null
var mi: MeshInstance3D = null
var hot := 0.0                     # sum of heats this turn
var any_mem := false
var _hb := PackedByteArray()        # heat_tex's bytes
var _alt_wu := PackedFloat32Array()
var _origin := Vector2(INF, INF)
var _turns := 0


func _init(parent: Node3D, vx: int, vy: int, half := 16) -> void:
	cx = vx
	cy = vy
	box = half
	n = 2 * box + 2
	cur.resize(n * n)
	prev.resize(n * n)
	mem.resize(n * n)
	flow.resize(n * n * 4)
	_hb.resize(n * n * 4)
	_alt_wu.resize(n * n)
	for k in range(n * n):
		flow[4 * k] = 128
		flow[4 * k + 1] = 128
		_hb[4 * k + 3] = 255
	mat = FireKit.material("lava_flow")
	mat.set_shader_parameter("n_cells", float(n))
	_upload()
	mat.set_shader_parameter("heat_tex", heat_tex)
	mat.set_shader_parameter("flow_tex", flow_tex)
	mat.set_shader_parameter("alt_tex", alt_tex)
	mat.set_shader_parameter("lift", LIFT)
	if parent != null:
		mi = MeshInstance3D.new()
		mi.material_override = mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		# The shader drops every vertex with the curvature (and lifts it by the
		# heat), so the culler's undropped AABB must be widened (CLAUDE.md).
		mi.extra_cull_margin = 80.0
		parent.add_child(mi)


# The drawn heat at a point: never above this turn's, growing from last turn's.
static func front_heat(p: float, c: float, f: float) -> float:
	return minf(lerpf(p, c, clampf(f, 0.0, 1.0)), c)


static func heat_of(burn: int) -> int:
	return clampi(int(round(float(burn - BURN_FIRE) * 255.0 / 127.0)), 0, 255) if burn > BURN_FIRE else 0


# One game turn: read the sim, refill the textures. Returns the summed heat
# (0 when nothing burns). Reads the world's arrays directly (wrapped row and
# column indices precomputed): this runs every turn while a volcano is live.
func update_turn(w: PopWorld) -> float:
	_turns += 1
	var x0 := cx - box
	var y0 := cy - box
	var m := n + 2
	var A: PackedInt32Array = w.alt
	var B: PackedByteArray = w.burn
	var cols := PackedInt32Array()
	cols.resize(m)
	var rows := PackedInt32Array()
	rows.resize(m)
	for i in range(m):
		cols[i] = PopWorld.wrapc(x0 - 1 + i)
		rows[i] = PopWorld.wrapc(y0 - 1 + i) * PopWorld.SIZE
	# Altitudes with a one-cell ring, for the 3x3 downhill rule at the edge.
	var alts := PackedInt32Array()
	alts.resize(m * m)
	for j in range(m):
		var r := rows[j]
		for i in range(m):
			alts[j * m + i] = A[r + cols[i]]
	var hs := GlobeMesh.height_wu() / float(PopWorld.MAX_ALT)
	var offs := PackedInt32Array()
	for o in Spells.DOWNHILL_OFFSETS:
		offs.append((o as Vector2i).y * m + (o as Vector2i).x)
	hot = 0.0
	any_mem = false
	for j in range(n):
		var r := rows[j + 1]
		for i in range(n):
			var k := j * n + i
			var c := (j + 1) * m + i + 1
			_alt_wu[k] = float(alts[c]) * hs
			prev[k] = cur[k]
			var b := int(B[r + cols[i + 1]])
			var h := heat_of(b)
			cur[k] = h
			hot += float(h) / 255.0
			if h > 0:
				mem[k] = 255
			elif mem[k] > 0:
				mem[k] = maxi(0, mem[k] - MEM_STEP)
			_hb[4 * k] = h
			_hb[4 * k + 1] = prev[k]
			_hb[4 * k + 2] = mem[k]
			if mem[k] == 0:
				flow[4 * k] = 128
				flow[4 * k + 1] = 128
				flow[4 * k + 2] = 0
				continue
			any_mem = true
			# The sim's downhill rule on the altitudes as they stand now: the
			# lowest of the 3x3, the cell itself first, strict <.
			var best := 0x401
			var dir := 0
			for d in range(9):
				var a := alts[c + offs[d]]
				if a < best:
					best = a
					dir = d
			var vx := 0.0
			var vy := 0.0
			var spd := 0.0
			if dir != 0:
				var o2: Vector2i = Spells.DOWNHILL_OFFSETS[dir]
				var dist := 1.0 if dir <= 4 else 1.41421356
				var slope := float(alts[c] - best) / 256.0 / dist
				spd = clampf(sqrt(maxf(slope, 0.0) / FULL_SLOPE), 0.0, 1.0)
				vx = float(o2.x) / dist * spd
				vy = float(o2.y) / dist * spd
			flow[4 * k] = clampi(int(round(127.5 + vx * 127.0)), 0, 255)
			flow[4 * k + 1] = clampi(int(round(127.5 + vy * 127.0)), 0, 255)
			flow[4 * k + 2] = int(round(spd * 255.0))
	_upload()
	if mi != null:
		mi.visible = any_mem
		if mi.mesh == null or (GlobeMesh.origin - _origin).length() > 24.0:
			_origin = GlobeMesh.origin
			mi.mesh = _build_mesh()
	return hot


func _upload() -> void:
	var hi := Image.create_from_data(n, n, false, Image.FORMAT_RGBA8, _hb)
	var fi := Image.create_from_data(n, n, false, Image.FORMAT_RGBA8, flow)
	var ai := Image.create_from_data(n, n, false, Image.FORMAT_RF, _alt_wu.to_byte_array())
	if heat_tex == null:
		heat_tex = ImageTexture.create_from_image(hi)
		flow_tex = ImageTexture.create_from_image(fi)
		alt_tex = ImageTexture.create_from_image(ai)
	else:
		heat_tex.update(hi)
		flow_tex.update(fi)
		alt_tex.update(ai)


# Per drawn frame: the turn fraction, the clock and the curvature frame.
func set_frame(frac: float, time_s: float, terrain_mat: Material, glow := 1.0) -> void:
	if terrain_mat != null:
		FireKit.copy_curve(terrain_mat, mat)
	mat.set_shader_parameter("turn_frac", clampf(frac, 0.0, 1.0))
	mat.set_shader_parameter("time_s", time_s)
	mat.set_shader_parameter("glow", glow)


# One fixed grid over the whole region, built once (and again when the world
# rebases far): its heights come from alt_tex in the vertex shader, and the
# fragment shader discards every texel nothing has lit — so no rebuild per turn.
func _build_mesh() -> ArrayMesh:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()
	var g := (n - 1) * SUB + 1
	for j in range(g):
		for i in range(g):
			var fx := float(i) / float(SUB)
			var fy := float(j) / float(SUB)
			verts.append(FireKit.flat_raw_cell(float(cx - box) + fx, float(cy - box) + fy, 0.0))
			uvs.append(Vector2(fx, fy))
	for j in range(g - 1):
		for i in range(g - 1):
			var a := j * g + i
			var b := a + 1
			var c := a + g
			var d := c + 1
			idx.append_array(PackedInt32Array([a, c, b, b, c, d]))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_INDEX] = idx
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return am
