# Per-model ATTACHMENT POINTS for Ascension models (OURS; draw-only).
# docs/ascension/README.md "Attachment points".
#
# An Ascension model is fitted into its original's frame, so most decoded
# points (the building seat, the door, the footprint) line up with no help. A
# few do not: the Meshy guard tower's lookout floor is not the original's SHAPES
# marker, the Meshy balloon's basket is deeper than the original's, the Meshy
# firewarrior hut's gate posts are not where the original's torches stand. For
# those, each glb may carry a sidecar `<glb>.anchors.json`
# (tools/blender/measure_anchors.py measures every point from the geometry):
#
#   {"nodes": {"obj117": {"occupant": [x, y, z], "popup": [x, y, z]}, ...}}
#
# Points are in the node's MESH frame (the frame the glb is exported in: game
# axes, mirrored like ModelLoader's meshes, base y = 0, cells). AscensionModels
# tags every mesh it builds from a node with that node's entry (mesh meta
# `anchors`), so a consumer only ever asks the drawn MeshInstance3D: an
# original mesh carries no tag, every lookup on it returns null, and the caller
# falls back to the original's decoded point. So the Faithful look never reads a
# sidecar, a live look flip changes the answer with the mesh, and nothing here
# can reach the simulation.
extends RefCounted

const META := &"anchors"

static var _files := {}          # sidecar path -> {"nodes": {...}} ({} when absent)


static func sidecar_path(glb_path: String) -> String:
	return glb_path.get_basename() + ".anchors.json"


# The sidecar of `glb_path`, read once.
static func file_nodes(glb_path: String) -> Dictionary:
	var p := sidecar_path(glb_path)
	if not _files.has(p):
		var d = null
		if FileAccess.file_exists(p):
			d = JSON.parse_string(FileAccess.get_file_as_string(p))
		_files[p] = (d.get("nodes", {}) if typeof(d) == TYPE_DICTIONARY else {})
	return _files[p]


# Tag `mesh` (built from node `node` of `glb_path`) with that node's anchors.
static func tag(mesh: Mesh, glb_path: String, node: String) -> void:
	if mesh == null:
		return
	var nodes := file_nodes(glb_path)
	if nodes.has(node):
		mesh.set_meta(META, nodes[node])
	elif mesh.has_meta(META):
		mesh.remove_meta(META)


# The anchors of a mesh ({} for any untagged mesh, i.e. every original).
static func of_mesh(mesh: Mesh) -> Dictionary:
	if mesh == null or not mesh.has_meta(META):
		return {}
	return mesh.get_meta(META)


# The model MeshInstance3D of a drawn node: the node itself, or its first
# MeshInstance3D child (a building or vehicle node holds its model there).
static func model_instance(n: Node) -> MeshInstance3D:
	if n == null:
		return null
	if n is MeshInstance3D:
		return n
	for c in n.get_children():
		if c is MeshInstance3D:
			return c
	return null


static func _v(a) -> Variant:
	if typeof(a) == TYPE_ARRAY and (a as Array).size() >= 3:
		return Vector3(float(a[0]), float(a[1]), float(a[2]))
	return null


# Anchor `key` of the model drawn under `n`, in `n`'s LOCAL frame (the model
# instance's own transform applied), or null when the drawn mesh has none.
static func point(n: Node, key: String) -> Variant:
	var mi := model_instance(n)
	if mi == null:
		return null
	var v = _v(of_mesh(mi.mesh).get(key, null))
	if v == null:
		return null
	return (mi.transform * (v as Vector3)) if mi != n else (v as Vector3)


# A scalar anchor (`occupant_pull`) of the model drawn under `n`, `dflt` if none.
static func value(n: Node, key: String, dflt: float) -> float:
	var mi := model_instance(n)
	if mi == null:
		return dflt
	return float(of_mesh(mi.mesh).get(key, dflt))


# A list anchor (`riders`: one point per slot) as local points; [] if none.
static func points(n: Node, key: String) -> Array:
	var mi := model_instance(n)
	if mi == null:
		return []
	var out: Array = []
	for a in of_mesh(mi.mesh).get(key, []):
		var v = _v(a)
		if v != null:
			out.append((mi.transform * (v as Vector3)) if mi != n else v)
	return out


# The `flames` entries of a node of `glb_path` ({"from", "at"} in the mesh
# frame), straight from the sidecar: the model builder moves fire panels with
# them before any instance exists.
static func flames_of(glb_path: String, node: String) -> Array:
	var e: Dictionary = file_nodes(glb_path).get(node, {})
	var out: Array = []
	for f in e.get("flames", []):
		var a = _v(f.get("from", null))
		var b = _v(f.get("at", null))
		if a != null and b != null:
			out.append([a, b])
	return out
