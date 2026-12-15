extends RefCounted
#
# THE SCENERY FOOTPRINT LIGHT BIAS — D3DPopTB.exe FUN_00403c10, with the shade
# sum FUN_00450d50 (docs/engine/unmapped/0x401000-0x460000.md D9).
#
# A scenery thing with table flag +0x15 & 1 (trees, heads, the Reincarnation
# Pillar, the portal, the level's top/sub scenery) casts a shadow on the ground
# it stands on. FUN_00403c10 runs when it is created (0x4a67d0..0x4a68b6, only
# for that flag), when it dies (0x4a6e20, after the thing is unlinked, again only
# for that flag) and on entering state 6 (0x4a7d80, unconditionally; nothing here
# models that state):
#
#   shape = SHAPES[ OBJS[model][+0x2c] or 1 ]          (the first of OBJS +0x2c..+0x2f)
#   for each cell of the shape's w x h mask, starting at the thing's cell minus
#   the shape's origin, in the engine's BYTE arithmetic (doubled cell units, so
#   it wraps at 128 cells):
#       if mask[cell] & 1:
#           cell |= 0x10                                (stamp_flag)
#           cell+0xE = (cell+0xE & 0xf0) | min(shade_sum(cell), 15)   (light_bias)
#   then relight around the thing: FUN_004bdd40(centre, max(w, h) / 2). Ours
#   needs no relight call: World.set_light_bias lists the cell on the terrain's
#   dirty list and the chunks under it rebuild.
#
# shade_sum (FUN_00450d50) is NOT a sum over the footprint. For ONE cell it is
# the building term plus the shade of every type-5 thing whose position is in
# THAT cell, in the cell's list order, stopping once the running total passes 15:
#
#   building term: the building on the cell (word cell+8 & 0x3ff, when cell flag
#       0x200 is set): for a class-1 thing whose type record has flag +0x49 & 1
#       clear, typerec[+0x35] * thing[+0x78] / 3 (a signed divide: the stage
#       scales the shade); for anything else typerec[+0x35]
#   scenery: += scenery table [+0x13] (0x5a79c3 + 24 * subtype)
#
# So a big footprint shades only the cells that actually hold scenery, and the
# rest of its masked cells are RESET to the building term alone (the nibble is
# assigned, not accumulated). Held to the exe by oracle `d9_stamp`.
#
# The nibble is consumed by the terrain light (GlobeMesh.cell_light_at and the
# fast path's bias patch): `L = ... + ((nibble) + 8) * 16`, darker as it grows.

const FOOTPRINTS := "res://gamedata/footprints.json"
const MODEL_IDS := "res://gamedata/models/model_ids.json"
const SHADE_CAP := 15
# Scenery subtype 10, "Fire": a burning building's flames (shade 4, no stamp of
# their own). Main registers each flame in its cell's list.
const FIRE_SUBTYPE := 10

var world = null
var shapes: Array = []
var model_shapes: Dictionary = {}      # "objNNN" -> [4 shape indices]
var scenery_shade: Dictionary = {}     # subtype -> s8 shade (+0x13)
var scenery_stamps: Dictionary = {}    # subtype -> bool (+0x15 & 1)
var building_shade: Dictionary = {}    # subtype -> [shade (+0x35), flag (+0x49 & 1)]
# (cx, cy) -> {"sub": int, "stage": int} of the building on a cell, or {} / null.
# Main installs it from Buildings; unset, the building term is 0 (a scenery
# stamp inside a building's footprint is the only case that differs).
var building_at: Callable = Callable()
# cell key -> Array of scenery subtypes located in that cell, newest FIRST (the
# engine pushes a new thing on the front of its cell's list).
var _at: Dictionary = {}
var _mdl: Dictionary = {}              # the same lists, model names (for the restamp)


func load_data() -> bool:
	var f := FileAccess.open(FOOTPRINTS, FileAccess.READ)
	var g := FileAccess.open(MODEL_IDS, FileAccess.READ)
	if f == null or g == null:
		return false
	var fp = JSON.parse_string(f.get_as_text())
	var mi = JSON.parse_string(g.get_as_text())
	if not (fp is Dictionary) or not (mi is Dictionary):
		return false
	shapes = fp["shapes"]
	model_shapes = fp["models"]
	for r in mi["scenery"]:
		var st := int(r["subtype"])
		scenery_shade[st] = int(r.get("shade", 0))
		scenery_stamps[st] = (int(r.get("table_flags", 0)) & 1) != 0
	for r in mi["buildings"]:
		building_shade[int(r["subtype"])] = [int(r.get("shade", 0)), int(r.get("flags", 0)) & 1]
	return true


static func key(cx: int, cy: int) -> int:
	return ((cy & 127) << 7) | (cx & 127)


# The cells FUN_00403c10 stamps for a shape standing at engine position (px, py):
# [Vector2i], in the engine's order (row by row), only those whose mask has bit 1.
static func footprint_cells(shape: Dictionary, px: int, py: int) -> Array:
	var out: Array = []
	var w := int(shape["w"])
	var h := int(shape["h"])
	var org: Array = shape["org"]
	var mask: Array = shape["mask"]
	var sx := (((px & 0xffff) >> 8) & 0xfe) - int(org[0])
	var sy := (((py & 0xffff) >> 8) & 0xfe) - int(org[1])
	var y := sy & 0xff
	var k := 0
	for _row in range(h):
		var x := sx & 0xff
		for _col in range(w):
			if k < mask.size() and (int(mask[k]) & 1) != 0:
				out.append(Vector2i((x & 0xfe) >> 1, (y & 0xfe) >> 1))
			k += 1
			x = (x + 2) & 0xff
		y = (y + 2) & 0xff
	return out


# FUN_00450d50's building term. `cls` is the thing's +0x2c (1 = a building).
static func building_term(shade: int, flag1: int, cls: int, stage: int) -> int:
	if cls == 1 and flag1 == 0:
		@warning_ignore("integer_division")
		return (shade * stage) / 3          # signed divide, truncating
	return shade


# FUN_00450d50 for one cell: `bterm` is the building term, `subtypes` the scenery
# on the cell in list order. The caller takes min(result, 15).
static func shade_sum(bterm: int, subtypes: Array, shade_of: Dictionary) -> int:
	var eax := bterm
	for st in subtypes:
		if eax > SHADE_CAP:
			break
		eax += int(shade_of.get(int(st), 0))
	return eax


func shade_at(cx: int, cy: int) -> int:
	var bterm := 0
	var k := key(cx, cy)
	if _bld.has(k):
		# cell+8 & 0x3ff under flag 0x200, as stamp_building wrote it. The
		# building is skipped when its thing +0x0c bit 0 is set (0x450d79).
		var bb: Dictionary = _bld[k]
		if not bool(bb.get("thing_bit0", false)):
			var bs: Array = building_shade.get(int(bb.get("subtype", 0)), [0, 0])
			# A HIT building is in engine state 1 (FUN_00498140, 0x4982c7; the
			# burn's end, 0x408c8c), which Buildings keeps as state 2 + `damaged`.
			var st := int(bb.get("state", 2))
			if st == 2 and bool(bb.get("damaged", false)):
				st = 1
			bterm = building_term(int(bs[0]), int(bs[1]), st, int(bb.get("stage", 4)))
	elif building_at.is_valid():
		var b = building_at.call(cx, cy)
		if b is Dictionary and not (b as Dictionary).is_empty():
			var bs: Array = building_shade.get(int(b["sub"]), [0, 0])
			bterm = building_term(int(bs[0]), int(bs[1]), int(b.get("cls", 1)), int(b.get("stage", 4)))
	return shade_sum(bterm, _at.get(k, []), scenery_shade)


# --- THE BUILDING STAMP, FUN_00403a00(building, mode) ---------------------------
#
# (docs/engine/unmapped/0x401000-0x460000.md D9b.) The building's own footprint
# stamp, the writer of `cell+8 & 0x3ff` (its pool index) and of the 0x200 bit
# FUN_00450d50's building term reads:
#
#   shape = SHAPES[ (s8) OBJS[model][+0x2c + facing] ]   facing = (s16 angle) >> 9
#       (NO "0 means 1" here — that default is the scenery stamp's)
#   from the building's cell minus the shape origin (byte arithmetic, as above),
#   for every mask byte with bit 1:
#       cell+0xB = (cell+0xB & 0xf0) | (mode == 1 ? owner + 1 : 0)
#       cell+8   = ... | (mode == 1 ? pool index : 0)
#       cell |= 0x10 ; mode 0: &= ~0x200 ; mode 1: |= 0x200 ; mode 4: &= ~0x20000
#       modes 0 and 1 only: cell+0xE low nibble = min(FUN_00450d50(cell), 15)
#   then FUN_004bdd40(centre, max(h >> 1, w >> 1) + 1).
#
# Callers: mode 1 at creation (FUN_00403610, 0x4036e1, or the first turn after a
# level-stack record, 0x4032bc), on entering OPERATING (FUN_004049d0, 0x404be6),
# and whenever the stage +0x78 changes (FUN_004ba2c0, 0x4ba37d: construction and
# wood damage alike); destroy (FUN_00403860) runs mode 0 then mode 4.
#
# `_bld` is our cell+8/0x200 for this purpose: cell key -> the building record
# (Buildings' dict, read live for subtype / state / stage). Ours keeps no owner
# nibble or 0x20000 bit; nothing in this module reads them.
var _bld: Dictionary = {}


static func facing_of(angle: int) -> int:
	var a := angle & 0xffff
	if a >= 0x8000:
		a -= 0x10000
	@warning_ignore("integer_division")
	return a / 512                          # cdq / and 0x1ff / sar 9: truncating


# The SHAPES record a building stands on, or {} (no record, or a facing outside
# 0..3, which no shipped angle produces).
func building_shape(model: String, angle: int) -> Dictionary:
	var arr = model_shapes.get(model, null)
	var f := facing_of(angle)
	if not (arr is Array) or f < 0 or f >= (arr as Array).size():
		return {}
	var idx := int(arr[f])
	if idx < 0 or idx >= shapes.size():
		return {}
	return shapes[idx]


# FUN_00403a00(b, mode). `b` needs model, angle, gx/gy (or px/py: the engine
# position, snapped to the cell by FUN_00403d50), subtype, state, stage. Returns
# the cells it walked, in the engine's order.
func stamp_building(b: Dictionary, mode: int) -> Array:
	var shape := building_shape(String(b.get("model", "")), int(b.get("angle", 0)))
	if shape.is_empty():
		return []
	var px := int(b.get("px", int(b.get("gx", 0)) << 9))
	var py := int(b.get("py", int(b.get("gy", 0)) << 9))
	var cells := footprint_cells(shape, px, py)
	for c in cells:
		var k := key(c.x, c.y)
		if mode == 1:
			_bld[k] = b
		else:
			_bld.erase(k)
		if world == null:
			continue
		world.set_stamp_flag(c.x, c.y)
		if mode == 0 or mode == 1:
			world.set_light_bias(c.x, c.y, mini(shade_at(c.x, c.y), SHADE_CAP))
	return cells


# The relight call FUN_00403a00 ends with: (centre word, radius).
static func building_relight(shape: Dictionary, px: int, py: int) -> Array:
	var cen := ((px & 0xffff) >> 8 & 0xfe) | (((py & 0xffff) >> 8 & 0xfe) << 8)
	return [cen, maxi(int(shape["h"]) >> 1, int(shape["w"]) >> 1) + 1]


# The shape a model stamps: OBJS[+0x2c] (0 means 1).
func shape_for(model: String) -> Dictionary:
	var arr = model_shapes.get(model, null)
	if not (arr is Array) or (arr as Array).is_empty():
		return {}
	var idx := int(arr[0])
	if idx == 0:
		idx = 1
	return shapes[idx] if idx < shapes.size() else {}


# FUN_00403c10(thing): stamp (or, after a removal, restamp) the footprint.
func stamp(model: String, px: int, py: int) -> void:
	if world == null:
		return
	var shape := shape_for(model)
	if shape.is_empty():
		return
	for c in footprint_cells(shape, px, py):
		world.set_stamp_flag(c.x, c.y)
		world.set_light_bias(c.x, c.y, mini(shade_at(c.x, c.y), SHADE_CAP))


# A scenery thing is created: it joins its cell's list, and stamps when its table
# flag says so (0x4a68a4).
func add(subtype: int, model: String, px: int, py: int) -> void:
	var k := key(px >> 9, py >> 9)
	if not _at.has(k):
		_at[k] = []
		_mdl[k] = []
	(_at[k] as Array).push_front(subtype)
	(_mdl[k] as Array).push_front(model)
	if bool(scenery_stamps.get(subtype, false)):
		stamp(model, px, py)


# It dies: unlinked first (0x4edcf0), then restamped, again only for the flag
# (0x4a6f16). The nibble of every masked cell is recomputed without it.
func remove(subtype: int, model: String, px: int, py: int) -> void:
	var k := key(px >> 9, py >> 9)
	if _at.has(k):
		var a: Array = _at[k]
		var i := a.find(subtype)
		if i >= 0:
			a.remove_at(i)
			(_mdl[k] as Array).remove_at(i)
	if bool(scenery_stamps.get(subtype, false)):
		stamp(model, px, py)


# A tree (scenery subtypes 1..6) standing in the cell is felled or blown away:
# the first one in its list dies. A no-op when none is registered.
func remove_tree_at(cx: int, cy: int) -> void:
	var k := key(cx, cy)
	if not _at.has(k):
		return
	var a: Array = _at[k]
	for i in range(a.size()):
		if int(a[i]) >= 1 and int(a[i]) <= 6:
			var sub := int(a[i])
			var model := String((_mdl[k] as Array)[i])
			remove(sub, model, (cx << 9) + 256, (cy << 9) + 256)
			return
