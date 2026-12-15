extends RefCounted
#
# WHICH MODEL A THING DRAWS — the engine's own tables, through the per-world
# remap (docs/formats/models.md "Which model a thing draws", DECODED
# 2026-10-20). gamedata/models/model_ids.json is emitted by
# tools/convert_model_ids.py straight from D3DPopTB.exe's building / scenery /
# vehicle tables and a byte-for-byte match of every shipped world's OBJS meshes
# against world 0:
#
#   1. the engine id for a thing (dwellings by the SetBuildingShape formula,
#      per-tribe families add the owner, scenery from its table row — except
#      subtypes 18/19, which take the level record's byte +18);
#   2. `world_remap[world or 2][id]` -> the world-0 OBJS index, i.e. the
#      `objNNN` of models0-0.obj, which is the only set this project renders.
#
# The id is WORLD-RELATIVE: header byte +97 (LevelHeader.objs_world), with 0
# redirected to 2. World 6 (campaign 3, 5, 16, 22, 2120) carries its own trees.
#
# Returns "" for "draw no model": sprite scenery (Plant 1/2, Wood Pile, Rock are
# drawn from the sprite bank, not a mesh), the cut features whose OBJS slot is
# empty (Wall, Gate, Portal, Island), and dormant records.

const PATH := "res://gamedata/models/model_ids.json"
# A level's objects world 0 is redirected to world 2 by the loader
# (FUN_0040c670) — world_alias in the JSON says the same.
const DEFAULT_WORLD := 2

static var _doc: Dictionary = {}
static var _buildings: Dictionary = {}
static var _scenery: Dictionary = {}


static func _ensure() -> void:
	if not _doc.is_empty():
		return
	if not FileAccess.file_exists(PATH):
		return
	var d = JSON.parse_string(FileAccess.get_file_as_string(PATH))
	if not d is Dictionary:
		return
	_doc = d
	for r in _doc.get("buildings", []):
		_buildings[int(r["subtype"])] = r
	for r in _doc.get("scenery", []):
		_scenery[int(r["subtype"])] = r


static func has_data() -> bool:
	_ensure()
	return not _doc.is_empty()


# The effective world: header +97, 0 -> 2.
static func world_of(objs_world: int) -> int:
	return objs_world if objs_world > 0 else DEFAULT_WORLD


# engine id -> world-0 OBJS index in `objs_world`'s numbering, or -1 (empty
# slot / no twin).
static func world0_index(engine_id: int, objs_world: int) -> int:
	_ensure()
	if engine_id < 0:
		return -1
	var row: Dictionary = _doc.get("world_remap", {}).get(str(world_of(objs_world)), {})
	var v = row.get(str(engine_id), null)
	if v is Array:
		v = v[0] if not (v as Array).is_empty() else null
	return int(v) if v != null else -1


static func name_of(index: int) -> String:
	return "obj%03d" % index if index >= 0 else ""


static func building_row(subtype: int) -> Dictionary:
	_ensure()
	return _buildings.get(subtype, {})


static func scenery_row(subtype: int) -> Dictionary:
	_ensure()
	return _scenery.get(subtype, {})


# SetBuildingShape (0x40b170): a dwelling is base[variant] + size + 3*owner; any
# other building is its table shape, plus the owner when the record's per-tribe
# flag (0x40) is set. A neutral owner (255) adds nothing.
static func building_engine_id(subtype: int, owner: int, variant: int = 0) -> int:
	var r := building_row(subtype)
	if r.is_empty():
		return -1
	var o := owner if owner >= 0 and owner < 4 else 0
	if bool(r.get("dwelling", false)):
		var bases: Array = r.get("dwelling_variant_bases", [])
		if bases.is_empty():
			return -1
		return int(bases[posmod(variant, bases.size())]) \
			+ int(r.get("dwelling_size", 0)) + 3 * o
	var shape := int(r.get("shape", -1))
	if bool(r.get("per_tribe", false)) and owner >= 0 and owner < 4:
		shape += owner
	return shape


static func building_model(subtype: int, owner: int, objs_world: int,
		variant: int = 0) -> String:
	var id := building_engine_id(subtype, owner, variant)
	return name_of(world0_index(id, objs_world))


# Scenery that is drawn from the sprite bank, not a mesh (Plant 1/2, Wood Pile,
# Rock). The sprite id is the table's `sprite`.
static func scenery_sprite(subtype: int) -> int:
	var r := scenery_row(subtype)
	if r.is_empty() or r.get("sprite", null) == null:
		return -1
	return int(r["sprite"])


# The engine model id of a scenery subtype. 18/19 take `rec18` (the level
# record's byte +18) when given (>= 0), else the table default.
static func scenery_engine_id(subtype: int, rec18: int = -1) -> int:
	var r := scenery_row(subtype)
	if r.is_empty() or r.get("model", null) == null:
		return -1
	if subtype == 18 or subtype == 19:
		return rec18 if rec18 > 0 else int(r["model"])
	return int(r["model"])


# Draw classes the engine does NOT send through the ordinary model drawer are
# left to their own systems: 15 (Island/Bridge: no tilt, alternate shade LUT)
# is not wired in yet.
static func scenery_model(subtype: int, objs_world: int, rec18: int = -1) -> String:
	var r := scenery_row(subtype)
	# 17 is the unnamed dormant tree (model 0): never placed, never drawn.
	if r.is_empty() or int(r.get("draw_class", 0)) != 3 or subtype == 17:
		return ""
	return name_of(world0_index(scenery_engine_id(subtype, rec18), objs_world))


# word [0x5a7938 + 23*subtype + 4], the vehicle's engine model id, or -1.
static func vehicle_engine_id(subtype: int) -> int:
	_ensure()
	for r in _doc.get("vehicles", []):
		if int(r["subtype"]) == subtype:
			return int(r["model"])
	return -1


static func vehicle_model(subtype: int, objs_world: int) -> String:
	_ensure()
	for r in _doc.get("vehicles", []):
		if int(r["subtype"]) == subtype:
			return name_of(world0_index(int(r["model"]), objs_world))
	return ""
