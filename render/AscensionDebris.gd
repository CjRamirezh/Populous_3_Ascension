extends RefCounted
#
# THE ASCENSION BUILDING DEBRIS (OURS; Settings.debris_style "chunks",
# docs/ascension/README.md "Debris"). When a Meshy building shatters, each of the
# engine's flying pieces draws a CHUNK of the Meshy building instead of the
# original's flat face polygon.
#
# RENDER ONLY. The engine still throws one piece per face of the ORIGINAL model
# (ModelLoader.burst_pieces) and flies each on its own integer ballistics
# (sim/DebrisFlight.gd, oracle `debris_turns`): how many pieces, where each
# starts, its spin and its tornado carry are all untouched. This only decides
# which chunk mesh a piece draws.
#
# THE CHUNKS: tools/blender/fracture_debris.py cuts every Meshy building (each
# per-tribe set, each tribe; its finished model "f" and its construction "c0..c3"
# and damage "d0..d3" stages) into Voronoi cells, about as many as the original
# throws pieces for that stage. tools/ascension/pack_debris.gd stores them as
# ascension_data/models/debris/<set>_t<k>.scn, one MeshInstance3D per chunk
# ("<stage>_<nnn>", at its centroid, mesh centred on it), surfaces named for
# their material slot; debris.json lists every chunk's centroid.
#
# THE MAPPING (assign): each piece carries its face's centroid in the building's
# model frame (burst_pieces' "centre"), which is the frame the Meshy model is
# drawn in (it replaces the original's mesh on the same node), so the two sets
# of points compare directly. Every (piece, chunk) pair is ranked by distance,
# ties broken by piece then chunk index, and taken greedily while both are free
# - each chunk once while chunks last, and only within REACH (of the model's
# size) of the piece's nearest chunk, so the last pieces are not dragged across
# the building to whatever is left; a piece left over shares its nearest
# chunk. No RNG and no clock: the same burst always draws the same chunks.

const DIR := "res://ascension_data/models/debris/"
const INDEX := DIR + "debris.json"
const STAGES := ["f", "c0", "c1", "c2", "c3", "d0", "d1", "d2", "d3"]
# The curvature drop happens in model_ascension.gdshader: pad each chunk's cull
# box as AscensionModels pads every model (CLAUDE.md, vertex-shader displacement).
const CULL_MARGIN := 12.0
# The mapping's reach, as a fraction of the model's world size (OURS: a Meshy
# model's mass sits where the original's faces do only roughly).
const REACH := 0.35

static var _index = null       # debris.json's "sets", parsed ({} if missing)
var _raw := {}                 # "<set>_t<k>" -> {stage: [[ArrayMesh, centre], ...]} ({} if missing)
var _maps := {}                # assign() results by burst signature


static func index() -> Dictionary:
	if _index == null:
		var d = null
		if FileAccess.file_exists(INDEX):
			d = JSON.parse_string(FileAccess.get_file_as_string(INDEX))
		_index = (d.get("sets", {}) as Dictionary) if typeof(d) == TYPE_DICTIONARY else {}
	return _index


static func scene_path(key: String) -> String:
	return DIR + key + ".scn"


# Which of the building's meshes was on screen when it burst, so the chunks are
# cut from what the player saw: a construction SITE draws its "c" stage; a
# tornado or damage-accumulator burst names the stage BEFORE the hit
# (`override`, FUN_00407860 arg 4), which a hit building was drawn at - "d"; a
# shatter (override -1) takes the damage stage the node is drawn at, if any.
# Stage 4 is the finished model, "f".
static func stage_key(override: int, site_stage: int, damage_stage: int) -> String:
	if site_stage >= 0:
		return "c%d" % clampi(site_stage, 0, 3)
	if override >= 0 and override < 4:
		return "d%d" % override
	if damage_stage >= 0 and damage_stage < 4:
		return "d%d" % damage_stage
	return "f"


# Every chunk centroid of `key` at `stage`, from debris.json ([] if none).
static func centres(key: String, stage: String) -> Array:
	var st: Dictionary = (index().get(key, {}) as Dictionary).get("stages", {})
	var out: Array = []
	for c in (st.get(stage, {}) as Dictionary).get("centres", []):
		out.append(Vector3(float(c[0]), float(c[1]), float(c[2])))
	return out


# THE MAPPING: piece i -> chunk out[i] (see the header). Distances are ranked
# as integers (squared distance in 1e-6 cell^2, then piece, then chunk), so the
# order is total and platform-independent. `reach` keeps the one-each rule
# from dragging a piece across the building: a piece takes a FREE chunk only
# within its nearest chunk's distance plus `reach`, else (like a piece left
# over when chunks run out) it shares its nearest.
static func assign(pieces: Array, chunks: Array, reach := INF) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(pieces.size())
	out.fill(-1)
	if chunks.is_empty():
		return out
	var np := pieces.size()
	var nc := chunks.size()
	var near := PackedInt32Array()
	near.resize(np)
	var lim := PackedInt64Array()
	lim.resize(np)
	var keys: Array = []
	keys.resize(np * nc)
	var k := 0
	for i in range(np):
		var p: Vector3 = pieces[i]
		var best := -1
		var bd := INF
		for j in range(nc):
			var d2 := p.distance_squared_to(chunks[j])
			if d2 < bd:
				bd = d2
				best = j
			var dq := int(round(d2 * 1.0e6))
			keys[k] = (dq << 20) | (i << 10) | j
			k += 1
		near[i] = best
		var l := sqrt(bd) + reach
		lim[i] = int(round(l * l * 1.0e6)) if l < 1.0e6 else 0x7fffffffffff
	keys.sort()
	var used := PackedByteArray()
	used.resize(nc)
	var left := np
	var free_chunks := nc
	for key in keys:
		if left == 0 or free_chunks == 0:
			break
		var i: int = (key >> 10) & 1023
		var j: int = key & 1023
		if out[i] >= 0 or used[j] != 0 or (key >> 20) > lim[i]:
			continue
		out[i] = j
		used[j] = 1
		left -= 1
		free_chunks -= 1
	# chunks ran out, or none free within reach: the rest share their nearest
	for i in range(np):
		if out[i] < 0:
			out[i] = near[i]
	return out


# The chunks of `key` at `stage`: [[mesh, centre], ...] in chunk order, their
# surfaces still without materials. [] when the set or stage has none.
func raw(key: String, stage: String) -> Array:
	if not _raw.has(key):
		var per := {}
		_raw[key] = per
		var path := scene_path(key)
		if ResourceLoader.exists(path):
			var ps = load(path)
			if ps is PackedScene:
				var root: Node = (ps as PackedScene).instantiate()
				for n in root.get_children():
					if not (n is MeshInstance3D):
						continue
					var nm := String(n.name)
					var st := nm.get_slice("_", 0)
					var i := nm.get_slice("_", 1).to_int()
					var list: Array = per.get(st, [])
					while list.size() <= i:
						list.append(null)
					var m: ArrayMesh = (n as MeshInstance3D).mesh
					if m.custom_aabb.size == Vector3.ZERO:
						m.custom_aabb = m.get_aabb().grow(CULL_MARGIN)
					list[i] = [m, (n as MeshInstance3D).position]
					per[st] = list
				root.free()
		else:
			push_warning("Ascension debris missing: " + path)
	var out: Array = (_raw[key] as Dictionary).get(stage, [])
	return out.filter(func(e): return e != null)


# The chunk meshes a burst draws: for each piece (its centre in `piece_centres`)
# [mesh, chunk index], the mesh's surfaces given `mats` - [tribe, wood]: the
# building's own faces take `tribe`, its wood and the cut faces `wood`. [] when
# `key` has no chunks at `stage`. `sig` caches the mapping (a burst's arguments
# fix its piece list).
func burst(key: String, stage: String, piece_centres: Array, mats: Array, sig := "",
		reach := INF) -> Array:
	var ch := raw(key, stage)
	if ch.is_empty() or mats.size() < 2:
		return []
	for e in ch:
		_dress(e[0], mats)
	var map: PackedInt32Array
	var ck := "%s|%s|%s" % [key, stage, sig]
	if sig != "" and _maps.has(ck):
		map = _maps[ck]
	else:
		var cc: Array = []
		for e in ch:
			cc.append(e[1])
		map = assign(piece_centres, cc, reach)
		if sig != "":
			_maps[ck] = map
	var out: Array = []
	for i in range(piece_centres.size()):
		var j := map[i]
		out.append([ch[j][0], j] if j >= 0 else [null, -1])
	return out


# One chunk by index, materials set as burst() sets them (a loaded game's piece).
func chunk(key: String, stage: String, j: int, mats: Array) -> ArrayMesh:
	var ch := raw(key, stage)
	if j < 0 or j >= ch.size() or mats.size() < 2:
		return null
	_dress(ch[j][0], mats)
	return ch[j][0]


# Give a chunk's surfaces their materials by slot name.
static func _dress(m: ArrayMesh, mats: Array) -> void:
	for si in range(m.get_surface_count()):
		var mat: Material = mats[0] if m.surface_get_name(si) == "tribe" else mats[1]
		if m.surface_get_material(si) != mat:
			m.surface_set_material(si, mat)
