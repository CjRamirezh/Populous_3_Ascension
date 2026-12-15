extends MeshInstance3D
#
# THE SHAMAN'S CAST LIGHTNING (OURS; Settings.cast_lightning, the Effects page).
# The original paints purple lightning into the cast sprites (S_ANIM_FSHAMEN_CAST,
# banks 65-68 per tribe): arcs off both hands, along the staff and down the legs,
# redrawn every frame. The 3D shaman hides the sprite, so this puts them back as
# geometry: one mesh per renderer, rebuilt only while somebody casts.
#
# UnitModels finds the anchors (hands, staff, torso, feet) as rest-pose vertex
# clusters and tracks them through the baked cast rows; this file owns the arc
# shapes and the mesh. Every EPOCH_FRAMES drawn frames each caster rolls a new
# set of jagged arcs (offsets relative to the anchors, so they ride the moving
# hands), which is the flicker.

const SHADER = preload("res://render/cast_lightning.gdshader")

const EPOCH_FRAMES := 3
# authored as sRGB (the screen colours) and converted: ALBEDO is linear
const HALO := Color(0.50, 0.12, 0.80, 0.42)
const MID := Color(0.75, 0.31, 0.88, 0.97)
const CORE := Color(1.0, 0.82, 1.0, 1.0)
# half widths in model units (x the person's scale)
const W_HALO := 0.040
const W_MID := 0.020
const W_CORE := 0.008

# anchor slots
const A_HAND_L := 0
const A_HAND_R := 1
const A_TIP := 2
const A_STAFF := 3
const A_TORSO := 4
const A_FOOT_L := 5
const A_FOOT_R := 6
const A_COUNT := 7
# per slot: arcs per epoch at full intensity
const ARCS := [2, 2, 2, 2, 1, 1, 1]

var _mesh := ArrayMesh.new()
var _arrays := []
var _state := {}            # person id -> [epoch, arcs]
var _used := {}
var shown := false
var arcs_drawn := 0
var _verts := PackedVector3Array()
var _norms := PackedVector3Array()
var _uvs := PackedVector2Array()
var _uv2s := PackedVector2Array()
var _cols := PackedColorArray()
var _idx := PackedInt32Array()
var _nv := 0
var _ni := 0


func _init() -> void:
	name = "CastLightning"
	mesh = _mesh
	var m := ShaderMaterial.new()
	m.shader = SHADER
	material_override = m
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	custom_aabb = AABB(Vector3(-400, -100, -400), Vector3(800, 200, 800))
	visible = false


# The envelope over the cast clip's phase: crackle ramps in as the arms rise,
# holds through the release, and dies away at the end (the original's arcs are
# sparse in the first frames, full mid-cast and gone by the last).
static func envelope(ph: float) -> float:
	return clampf(minf(ph / 0.25, (1.0 - ph) / 0.2) , 0.0, 1.0) * 0.8 + 0.2 * clampf(minf(ph / 0.1, (1.0 - ph) / 0.05), 0.0, 1.0)


# A new set of arcs for one caster: each an Array of Vector3 offsets (model
# units, relative to its start), the start's anchor pair and blend.
static func roll_arcs(rng: RandomNumberGenerator, intensity: float) -> Array:
	var arcs := []
	for slot in range(A_COUNT):
		for k in range(int(ARCS[slot])):
			if rng.randf() > intensity:
				continue
			var a1 := slot
			var t := 0.0
			if slot == A_STAFF:
				a1 = A_TIP                 # along the staff: anywhere from its middle to its tip
				t = rng.randf()
			var dir := Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.6, 1.0), rng.randf_range(-1, 1)).normalized()
			if slot == A_FOOT_L or slot == A_FOOT_R:
				dir = Vector3(rng.randf_range(-1, 1), rng.randf_range(0.2, 1.0), rng.randf_range(-1, 1)).normalized()
			var n := 5 + rng.randi() % 3
			var step := rng.randf_range(0.045, 0.075)
			var pts := PackedVector3Array()
			var p := Vector3.ZERO
			pts.append(p)
			var fork_at := -1
			if rng.randf() < 0.4:
				fork_at = 2 + rng.randi() % 2
			var fork := PackedVector3Array()
			for i in range(n):
				var jit := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * step * 0.9
				dir = (dir + jit * 0.8).normalized()
				p += dir * step + jit * 0.5
				pts.append(p)
				if i == fork_at:
					var fd := (dir + Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1))).normalized()
					var fp := p
					fork.append(fp)
					for j in range(3):
						var fj := Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * step * 0.8
						fd = (fd + fj).normalized()
						fp += fd * step * 0.8
						fork.append(fp)
			arcs.append({"a0": slot, "a1": a1, "t": t, "pts": pts, "fork": fork})
	return arcs


func begin() -> void:
	_nv = 0
	_ni = 0
	arcs_drawn = 0
	_used = {}
	arcs_drawn = 0


# One caster. anchors: A_COUNT model-space points at this pose. o / hd / sc:
# the person's placement exactly as UnitModels' instance transform.
func add_caster(pid: int, epoch: int, ph: float, anchors: PackedVector3Array, o: Vector3, hd: Vector2, sc: float) -> void:
	var inten := envelope(ph)
	if inten <= 0.01:
		return
	var st = _state.get(pid)
	if st == null or int(st[0]) != epoch:
		var rng := RandomNumberGenerator.new()
		rng.seed = pid * 7919 + epoch * 104729
		st = [epoch, roll_arcs(rng, inten)]
	_used[pid] = st
	var rx := -hd.y * sc
	var rz := -hd.x * sc
	var fx := hd.x * sc
	var fz := -hd.y * sc
	for arc in st[1]:
		var s: Vector3 = (anchors[int(arc["a0"])] as Vector3).lerp(anchors[int(arc["a1"])], float(arc["t"]))
		_ribbon(arc["pts"], s, o, rx, rz, fx, fz, sc, inten)
		if not (arc["fork"] as PackedVector3Array).is_empty():
			_ribbon(arc["fork"], s, o, rx, rz, fx, fz, sc, inten * 0.8)
		arcs_drawn += 1
	# a soft glow on each hand and on the staff tip
	for g in [A_HAND_L, A_HAND_R, A_TIP]:
		var q: Vector3 = anchors[g]
		_glow(_w(q, o, rx, rz, fx, fz, sc), 0.07 * sc, inten)


static func _w(p: Vector3, o: Vector3, rx: float, rz: float, fx: float, fz: float, sc: float) -> Vector3:
	return Vector3(o.x + rx * p.x + fx * p.z, o.y + sc * p.y, o.z + rz * p.x + fz * p.z)


func _ribbon(pts: PackedVector3Array, start: Vector3, o: Vector3, rx: float, rz: float, fx: float, fz: float, sc: float, inten: float) -> void:
	var n := pts.size()
	if n < 2:
		return
	# world points and tangents once, then the three layers write into
	# pre-sized arrays by index (appending was the cost).
	var wp := PackedVector3Array()
	wp.resize(n)
	for i in range(n):
		var q := start + pts[i]
		wp[i] = Vector3(o.x + rx * q.x + fx * q.z, o.y + sc * q.y, o.z + rz * q.x + fz * q.z)
	var v0 := _nv
	var i0 := _ni
	_ensure(v0 + n * 2, i0 + (n - 1) * 6)
	# ONE ribbon per arc: the shader grades halo -> body -> white core across its width
	for layer in 1:
		var col := Color(1.0, 1.0, 1.0, inten)
		var hw: float = W_HALO * sc
		var base := _nv
		for i in range(n):
			var tan_ := wp[mini(i + 1, n - 1)] - wp[maxi(i - 1, 0)]
			# taper toward the far end so it reads as a bolt dying out
			var w := hw * (1.0 - 0.7 * float(i) / float(n - 1))
			var k := base + i * 2
			_verts[k] = wp[i]
			_verts[k + 1] = wp[i]
			_norms[k] = tan_
			_norms[k + 1] = tan_
			_uvs[k] = Vector2(0.0, -1.0)
			_uvs[k + 1] = Vector2(0.0, 1.0)
			_uv2s[k] = Vector2(0.0, w)
			_uv2s[k + 1] = Vector2(0.0, w)
			_cols[k] = col
			_cols[k + 1] = col
		for i in range(n - 1):
			var a := base + i * 2
			var j := _ni
			_idx[j] = a
			_idx[j + 1] = a + 1
			_idx[j + 2] = a + 2
			_idx[j + 3] = a + 1
			_idx[j + 4] = a + 3
			_idx[j + 5] = a + 2
			_ni += 6
		_nv += n * 2


func _glow(p: Vector3, r: float, inten: float) -> void:
	_ensure(_nv + 4, _ni + 6)
	var base := _nv
	var col := Color(0.62, 0.20, 0.95, 0.55 * inten)
	var cs := [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]
	for q in range(4):
		_verts[base + q] = p
		_norms[base + q] = Vector3.RIGHT
		_uvs[base + q] = cs[q]
		_uv2s[base + q] = Vector2(1.0, r)
		_cols[base + q] = col
	var j := _ni
	_idx[j] = base
	_idx[j + 1] = base + 1
	_idx[j + 2] = base + 2
	_idx[j + 3] = base
	_idx[j + 4] = base + 2
	_idx[j + 5] = base + 3
	_ni += 6
	_nv += 4


func _ensure(nv: int, ni: int) -> void:
	if nv > _verts.size():
		var cap := maxi(nv, _verts.size() * 2)
		_verts.resize(cap)
		_norms.resize(cap)
		_uvs.resize(cap)
		_uv2s.resize(cap)
		_cols.resize(cap)
	if ni > _idx.size():
		_idx.resize(maxi(ni, _idx.size() * 2))


# Push the built geometry (or hide the node when nobody cast).
func finish() -> void:
	_state = _used
	if _nv == 0:
		if shown:
			_mesh.clear_surfaces()
			visible = false
			shown = false
		return
	_mesh.clear_surfaces()
	_arrays.resize(Mesh.ARRAY_MAX)
	# the arrays keep their capacity; the mesh gets exactly the written part
	_arrays[Mesh.ARRAY_VERTEX] = _verts.slice(0, _nv)
	_arrays[Mesh.ARRAY_NORMAL] = _norms.slice(0, _nv)
	_arrays[Mesh.ARRAY_TEX_UV] = _uvs.slice(0, _nv)
	_arrays[Mesh.ARRAY_TEX_UV2] = _uv2s.slice(0, _nv)
	_arrays[Mesh.ARRAY_COLOR] = _cols.slice(0, _nv)
	_arrays[Mesh.ARRAY_INDEX] = _idx.slice(0, _ni)
	_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _arrays)
	visible = true
	shown = true
