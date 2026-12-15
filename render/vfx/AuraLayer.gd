extends MultiMeshInstance3D
#
# ONE MULTIMESH OF PER-PERSON AURA QUADS (OURS, Ascension people-spell looks).
#
# Shield, Bloodlust, Hypnotism and Invisibility can sit on dozens of people at
# once, so each of those looks is ONE of these nodes: one draw call, one
# material, one camera-facing quad per affected person, every bit of animation
# in the shader. The per-person cost is a list entry here and twenty floats in
# the instance buffer per drawn frame — no node tree per person.
#
# Main hands the layer its people once per sim tick (set_entries, from
# _tick_status_overlays via PeopleVfx); the layer re-reads each person's sprite
# position every DRAWN frame (_process, late priority) so the aura rides the
# interpolated walker and the curvature drop exactly as the sprite does.
#
# Instance data (the shader reads it; see render/vfx/people_aura.gdshaderinc):
#   transform  origin = the sprite's feet (its node's global position);
#              basis x/y lengths = the quad's width/height in world units
#   COLOR      the tribe colour (or the effect's own)
#   CUSTOM     x seed, y fade 0..1, z lift of the quad centre above the feet
#              (world units), w the person's standing height (world units)
#
# RENDER ONLY: nothing here reads or writes the simulation.

const STRIDE := 20                # 12 transform + 4 colour + 4 custom floats

var size_mul := Vector2(1.0, 1.0) # quad size in units of the person's height
var lift_mul := 0.5               # quad centre above the feet, x height
var mat: ShaderMaterial = null
var _entries: Array = []          # [node, colour, seed, fade]
var _cap := 0
var _buf := PackedFloat32Array()


func setup(shader: Shader, w_mul: float, h_mul: float, lift: float) -> void:
	size_mul = Vector2(w_mul, h_mul)
	lift_mul = lift
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	var q := QuadMesh.new()
	q.size = Vector2.ONE
	mm.mesh = q
	multimesh = mm
	mat = ShaderMaterial.new()
	mat.shader = shader
	material_override = mat
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The quads are placed in the shader (billboarded, lifted); give the culler
	# the whole drawn world rather than the instances' raw origins.
	custom_aabb = AABB(Vector3(-4096, -512, -4096), Vector3(8192, 1024, 8192))
	process_priority = 1000           # after Main has moved the walkers
	_grow(8)


func _grow(n: int) -> void:
	if n <= _cap:
		return
	var c := maxi(8, _cap)
	while c < n:
		c *= 2
	_cap = c
	multimesh.instance_count = c
	multimesh.visible_instance_count = 0
	_buf.resize(c * STRIDE)


# entries: Array of [node: Node3D (a UnitSprite), colour: Color, seed: float,
# fade: float]. Replaces the previous list.
func set_entries(list: Array) -> void:
	_entries = list
	visible = not list.is_empty()
	if list.is_empty():
		multimesh.visible_instance_count = 0


func count() -> int:
	return _entries.size()


func _process(_dt: float) -> void:
	if _entries.is_empty():
		return
	_grow(_entries.size())
	var n := 0
	for e in _entries:
		var node = e[0]
		if node == null or not is_instance_valid(node) or not (node as Node3D).is_visible_in_tree():
			continue
		var h := 0.5
		var hv = node.get("height")
		if hv != null:
			h = float(hv)
		var p: Vector3 = (node as Node3D).global_position
		var c: Color = e[1]
		var i := n * STRIDE
		var w := h * size_mul.x
		var hh := h * size_mul.y
		_buf[i] = w; _buf[i + 1] = 0.0; _buf[i + 2] = 0.0; _buf[i + 3] = p.x
		_buf[i + 4] = 0.0; _buf[i + 5] = hh; _buf[i + 6] = 0.0; _buf[i + 7] = p.y
		_buf[i + 8] = 0.0; _buf[i + 9] = 0.0; _buf[i + 10] = 1.0; _buf[i + 11] = p.z
		_buf[i + 12] = c.r; _buf[i + 13] = c.g; _buf[i + 14] = c.b; _buf[i + 15] = c.a
		_buf[i + 16] = float(e[2]); _buf[i + 17] = float(e[3])
		_buf[i + 18] = h * lift_mul; _buf[i + 19] = h
		n += 1
	multimesh.buffer = _buf
	multimesh.visible_instance_count = n
