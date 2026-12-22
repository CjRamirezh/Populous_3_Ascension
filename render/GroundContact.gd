extends RefCounted
#
# THE GROUND CONTACT FIELD (OURS, Ascension look key `ground_contact`;
# docs/ascension/research_ground.md 6.1, docs/ascension/README.md "Ground v2").
# What stands on the ground marks it: a building sits on a ragged apron of the
# theme's bare soil with soft shade at its walls, and trees and standing stones
# darken the ground under them, leaning a little away from the sun.
#
# The terrain is UNLIT, so no screen-space or shadow effect of Godot's can do
# this; and a Decal cannot follow the ring or the curvature. So it is a FIELD,
# like the wear, disturbance and scar fields: one 256x256 RG8 torus texture,
# two texels a cell (texel i sits on grid coordinate i / 2), read by the
# terrain's second ground pass (render/ground_plus.gdshaderinc, TERRAIN_CONTACT)
# with one bilinear tap.
#
#   R  occlusion  the shade (0..255)
#   G  apron      trodden bare ground round a building (0..255)
#
# RENDER ONLY. Nothing in sim/ reads it and it is never saved: it is rebuilt
# from what stands on the map. Stamps are MAX-blended, so the field is a pure
# function of the set of things standing - stamping one twice changes nothing,
# and removing one clears its rectangle and restamps its neighbours.
#
# Cost: nothing per frame. `sync` runs when the caller sees the set change (a
# building or tree appears or leaves): a building is ~1,500 texel writes, a
# tree ~50, and the texture uploads once per sync that changed something.

const SIZE := 256
const PER_CELL := 2
# The sun the models are shaded by, on the grid: world (1, 1, 1) is grid
# (+x, -y) (grid y runs along -Z). Shade leans the other way.
const SUN_GX := 0.7071

const KIND_BUILDING := 0
const KIND_TREE := 1
const KIND_STONE := 2

# Building: how far past its footprint the apron and the shade reach (cells),
# the shade's strength and how far it leans. The footprint is the whole yard
# (the fence line), and the engine's own object shadow already darkens the yard
# cells, so both are kept short and the shade light: a first version (apron to
# 1.25 cells, full shade) drew a dark diamond round every hut.
const B_APRON_IN := 0.0
const B_APRON_OUT := 0.75
const B_SHADE := 0.55
const B_SHADE_OUT := 0.70
const B_LEAN := 0.30
const B_MARGIN := 1.5
# Tree and stone: shade radius, strength, lean; a stone also wears an apron.
const T_RADIUS := 1.05
const T_SHADE := 0.72
const T_LEAN := 0.22
const S_RADIUS := 1.35
const S_SHADE := 0.85
const S_APRON := 0.62
const S_LEAN := 0.25

# The sun's grid y: -0.7071 is the engine's model sun, +0.7071 the shared
# north-east one (look key one_sun, GroundPlus.apply).
var sun_gy := -0.7071
var tex: ImageTexture
var counters := {"syncs": 0, "stamps": 0, "clears": 0, "uploads": 0}
var _px := PackedByteArray()     # RG8, (y * SIZE + x) * 2
var _img: Image
var _items := {}                 # key -> {kind, x, y, reach, cells}
var _dirty := false


func _init() -> void:
	_px.resize(SIZE * SIZE * 2)
	_img = Image.create_from_data(SIZE, SIZE, false, Image.FORMAT_RG8, _px)
	tex = ImageTexture.create_from_image(_img)


# Move the sun; everything standing is stamped again on the next sync.
func set_sun_gy(v: float) -> void:
	if v != sun_gy:
		sun_gy = v
		clear()


func clear() -> void:
	_px.fill(0)
	_items.clear()
	_dirty = true
	_upload()


# The field's value at grid coordinate (gx, gy): Vector2(occlusion, apron) 0..1
# at the nearest texel (tests, the debug print).
func value_at(gx: float, gy: float) -> Vector2:
	var i := posmod(roundi(gx * PER_CELL), SIZE)
	var j := posmod(roundi(gy * PER_CELL), SIZE)
	var o := (j * SIZE + i) * 2
	return Vector2(_px[o] / 255.0, _px[o + 1] / 255.0)


func item_count() -> int:
	return _items.size()


# --- the set of things standing ------------------------------------------------

# Bring the field to exactly: every building in `building_items` (Buildings.items:
# id -> {"cells": [Vector2i...]}), a tree on every key of `trees` and a stone on
# every key of `stones` (Vector2i cells). Returns true if anything changed.
func sync(building_items: Dictionary, trees: Dictionary, stones: Dictionary) -> bool:
	counters["syncs"] += 1
	var want := {}
	for id in building_items:
		var cells: Array = building_items[id].get("cells", [])
		if not cells.is_empty():
			want["b%s" % str(id)] = [KIND_BUILDING, cells]
	for c in trees:
		want["t%d,%d" % [c.x, c.y]] = [KIND_TREE, c]
	for c in stones:
		want["s%d,%d" % [c.x, c.y]] = [KIND_STONE, c]
	var removed: Array = []
	for k in _items:
		if not want.has(k):
			removed.append(k)
	var added: Array = []
	for k in want:
		if not _items.has(k):
			added.append(k)
	if removed.is_empty() and added.is_empty():
		return false
	# Removals: clear each one's rectangle, then restamp what it overlapped.
	var gone: Array = []
	for k in removed:
		gone.append(_items[k])
		_items.erase(k)
	for it in gone:
		_clear_rect(it)
	if not gone.is_empty():
		for k in _items:
			var it2: Dictionary = _items[k]
			for it in gone:
				if _near(it, it2):
					_stamp(it2)
					break
	for k in added:
		var w: Array = want[k]
		var rec := _record(int(w[0]), w[1])
		_items[k] = rec
		_stamp(rec)
	_dirty = true
	_upload()
	return true


func _record(kind: int, what) -> Dictionary:
	if kind == KIND_BUILDING:
		var cells: Array = what
		# Centre and reach from the cells, unwrapped round the first one.
		var c0: Vector2i = cells[0]
		var lo := Vector2(0, 0)
		var hi := Vector2(1, 1)
		var rel: Array = []
		for c in cells:
			var dx := _wrap_d(c.x - c0.x)
			var dy := _wrap_d(c.y - c0.y)
			rel.append(Vector2i(c0.x + dx, c0.y + dy))
			lo = Vector2(minf(lo.x, dx), minf(lo.y, dy))
			hi = Vector2(maxf(hi.x, dx + 1), maxf(hi.y, dy + 1))
		var mid := (lo + hi) * 0.5
		return {"kind": kind, "x": c0.x + mid.x, "y": c0.y + mid.y,
			"reach": maxf(hi.x - lo.x, hi.y - lo.y) * 0.5 + B_MARGIN, "cells": rel}
	var c: Vector2i = what
	var r := T_RADIUS if kind == KIND_TREE else S_RADIUS
	return {"kind": kind, "x": c.x + 0.5, "y": c.y + 0.5, "reach": r + 0.4, "cells": []}


static func _wrap_d(d: int) -> int:
	return posmod(d + 64, 128) - 64


static func _wrap_df(d: float) -> float:
	return fposmod(d + 64.0, 128.0) - 64.0


func _near(a: Dictionary, b: Dictionary) -> bool:
	var r: float = float(a["reach"]) + float(b["reach"])
	return absf(_wrap_df(float(a["x"]) - float(b["x"]))) < r \
		and absf(_wrap_df(float(a["y"]) - float(b["y"]))) < r


func _clear_rect(it: Dictionary) -> void:
	counters["clears"] += 1
	var r: float = it["reach"]
	var i0 := int(floorf((float(it["x"]) - r) * PER_CELL))
	var i1 := int(ceilf((float(it["x"]) + r) * PER_CELL))
	var j0 := int(floorf((float(it["y"]) - r) * PER_CELL))
	var j1 := int(ceilf((float(it["y"]) + r) * PER_CELL))
	for j in range(j0, j1 + 1):
		var row := posmod(j, SIZE) * SIZE
		for i in range(i0, i1 + 1):
			var o := (row + posmod(i, SIZE)) * 2
			_px[o] = 0
			_px[o + 1] = 0


static func _smooth(e0: float, e1: float, x: float) -> float:
	var t := clampf((x - e0) / (e1 - e0), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


func _put(i: int, j: int, occ: float, apron: float) -> void:
	var o := (posmod(j, SIZE) * SIZE + posmod(i, SIZE)) * 2
	var a := int(occ * 255.0)
	if a > _px[o]:
		_px[o] = a
	var b := int(apron * 255.0)
	if b > _px[o + 1]:
		_px[o + 1] = b


func _stamp(it: Dictionary) -> void:
	counters["stamps"] += 1
	var kind: int = it["kind"]
	if kind == KIND_BUILDING:
		# One soft square per footprint cell (a cell covers [cx, cx+1] on the
		# grid): the apron falls off with the distance to the cell, the shade
		# with the distance from a point moved toward the sun, so it reaches
		# further on the side away from it.
		var m := int(ceilf(B_MARGIN * PER_CELL))
		for c in it["cells"]:
			var i0: int = c.x * PER_CELL - m
			var i1: int = (c.x + 1) * PER_CELL + m
			var j0: int = c.y * PER_CELL - m
			var j1: int = (c.y + 1) * PER_CELL + m
			for j in range(j0, j1 + 1):
				var gy := float(j) / PER_CELL
				for i in range(i0, i1 + 1):
					var gx := float(i) / PER_CELL
					var dx := maxf(maxf(c.x - gx, gx - (c.x + 1)), 0.0)
					var dy := maxf(maxf(c.y - gy, gy - (c.y + 1)), 0.0)
					var d := sqrt(dx * dx + dy * dy)
					var sx := gx + SUN_GX * B_LEAN
					var sy := gy + sun_gy * B_LEAN
					var ex := maxf(maxf(c.x - sx, sx - (c.x + 1)), 0.0)
					var ey := maxf(maxf(c.y - sy, sy - (c.y + 1)), 0.0)
					var ds := sqrt(ex * ex + ey * ey)
					_put(i, j, B_SHADE * (1.0 - _smooth(0.0, B_SHADE_OUT, ds)),
						1.0 - _smooth(B_APRON_IN, B_APRON_OUT, d))
		return
	var stone := kind == KIND_STONE
	var rad := S_RADIUS if stone else T_RADIUS
	var lean := S_LEAN if stone else T_LEAN
	var shade := S_SHADE if stone else T_SHADE
	var x: float = it["x"]
	var y: float = it["y"]
	var i0 := int(floorf((x - rad - lean) * PER_CELL))
	var i1 := int(ceilf((x + rad + lean) * PER_CELL))
	var j0 := int(floorf((y - rad - lean) * PER_CELL))
	var j1 := int(ceilf((y + rad + lean) * PER_CELL))
	for j in range(j0, j1 + 1):
		var gy := float(j) / PER_CELL
		for i in range(i0, i1 + 1):
			var gx := float(i) / PER_CELL
			var ex := gx + SUN_GX * lean - x
			var ey := gy + sun_gy * lean - y
			var ds := sqrt(ex * ex + ey * ey)
			var d := sqrt((gx - x) * (gx - x) + (gy - y) * (gy - y))
			_put(i, j, shade * (1.0 - _smooth(0.1, rad, ds)),
				S_APRON * (1.0 - _smooth(0.3, rad, d)) if stone else 0.0)


func _upload() -> void:
	if not _dirty:
		return
	_dirty = false
	counters["uploads"] += 1
	_img.set_data(SIZE, SIZE, false, Image.FORMAT_RG8, _px)
	tex.update(_img)
