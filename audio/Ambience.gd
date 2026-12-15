extends RefCounted
#
# The ground's ambience — the driver FUN_00489770 and its two helpers,
# DECODED 2026-10-24 (D3DPopTB.exe; docs/formats/sdt-audio.md "The ground's
# ambience"). Pure arithmetic here; audio/SfxPlayer.gd runs it once per drawn
# frame and Main supplies the view census.
#
# THE CENSUS. The landscape painter FUN_00467130 zeroes six word counters at
# the top of every drawn frame and its executor FUN_004673b0 bumps them while
# it paints; at the end it copies them to 0x895dc1..0x895dcb, which is all the
# ambience driver reads. A ground TRIANGLE (draw-list type 0, inserted by
# FUN_0046e930 into the depth buckets) counts as NEAR when its bucket is below
# the midpoint of the frame's lowest and highest ground bucket
# (`esi = (max - min) >> 1 + min; cmp esi, ebp; jbe skip`, 0x46742b):
#
#   near   [0x895dc1]  every near ground triangle                  0x46744f
#   water  [0x895dc5]  ...of an OPEN WATER cell (class flag 2,     0x4678d8
#                      0x5aa328[14 * (cell+0xc & 0xf)] & 2), unless the fog
#                      option [0x895da8] & 4 is on, which sends every cell to
#                      the land counters (0x467899)
#   low    [0x895dc3]  ...any other, cell altitude <= 0x200        0x467bed
#   high   [0x895dc7]  ...any other, cell altitude  > 0x200        0x467be4
#   trees  [0x895dc9]  scenery type 5 subtype 1..6 drawn with      0x46ed32
#                      (FUN_0048b2c0 & ~3) > 0: within 24 cells of the
#                      listener (FUN_0048b2c0 is the listener d2, -1 past
#                      0x9000000) and not ON it
#   shield [0x895dcb]  drawn things with +0x15 & 0x80 (Magical     0x46ee68
#                      Shield) and FUN_0048b2c0 != -1
#
# THE NEAR TEST, per drawn ground triangle (BUILT 2026-11-27, the engine's own
# arithmetic): the triangle insert FUN_0046e930 buckets each ground triangle
# from its three vertices' VIEW DEPTHS d0..d2 (vertex +8, 256 units a cell,
# altitude raw — GlobeMesh.view_depth_units) as `ground_bucket` below:
# k = (d0 + d1 + d2 + 0x15000) * 0x55 >> 8, +0x100 when any of the three
# vertices carries flag 0x40 (0x46e984..0x46e99e; the vertex builder sets it on
# a vertex whose map cell has bit 0x200 — a building's marker cell — and not
# 0x100000, 0x46ce00..0x46ce0e), then 0 below 0x40, else k / 16 capped at
# 0xE00; the frame's lowest and highest bucket are kept in 0x87cbb8 / 0x87cbc4
# (0x46eaca..0x46eae0). The census here walks the cells of Main's drawn region
# for the view, splits each into the engine's two triangles by its split bit
# (FUN_0044df40, EnginePhysics.split_bit: b-c when set, a-d when clear) and
# counts each triangle by its own bucket. Held to the exe by
# gamedata/oracle/painter_buckets.json (the bucket) and test_inferred_r8_u18_r12_r13.
#
# Residuals, named: the region is the engine's drawn region tested per cell
# CENTRE (Main.cam_states[view].region), not its span table; view depths are
# the float frame GlobeMesh's curvature uses, floored, not 0x46de00's 14-bit
# fixed-point rotation (an affine error, so it moves only bucket rounding); the
# 0x100000 exception to vertex flag 0x40 is not modelled; and Main refreshes
# the census every AMB_CENSUS_S of wall time, not every drawn frame.

const GlobeMeshScript = preload("res://render/GlobeMesh.gd")

const THEME_ICE := 0x10       # 'g'  (theme byte 0x895dcd = level header +96)
const THEME_SPOT2 := 0x16     # 'm'
const THEME_HELL := 0x1e      # 'u'

const SEAGULL := 0x50         # SEAGULL_AMBIENT
const SPOT := 0x1c            # SPOT_AMBIENT
const SPOT2 := 0xc2           # SPOT_AMBIENT2 (theme 0x16)
const SPOT3 := 0xc6           # SPOT_AMBIENT3 (theme 0x1e)
const SHIELD := 0xc3          # SHIELD, the Magical Shield hum (Shield, looped)
const HIGH_ALT := 0x200       # `cmp word [eax+4], 0x200; jle` (0x467bdc)

# The five beds, by weight slot (0x489a30). Slot 3 is the space bed, whose
# weight is always 0 on the ground.
const BED_LAND := 0
const BED_COAST := 1
const BED_HIGH := 2
const BED_SPACE := 3
const BED_SEA := 4


# FUN_00489a30's event block 0x98ce90..0x98cea0, by theme.
static func bed_events(theme: int) -> Array:
	if theme == THEME_HELL:
		return [0xc7, 0xc8, 0xc9, 0x21, 0xca]      # HELL land / coast / high / - / sea
	if theme == THEME_ICE:
		return [0x1d, 0x1e, 0x1f, 0x21, 0xd5]      # ...ICESEA
	return [0x1d, 0x1e, 0x1f, 0x21, 0x20]          # LAND / COAST / HIGH_LAND / SPACE / SEA


# FUN_00489a30's weights 0x98ce78..0x98ce88 from the census (0x489b7d..):
# zero unless some near ground was drawn. COAST is NOT scaled by the near
# count: `2*min(low, water)` raw (edi = water - |water - low| + low).
static func weights(c: Dictionary) -> Array:
	var near: int = int(c.get("near", 0))
	if near == 0:
		return [0, 0, 0, 0, 0]
	var low: int = int(c.get("low", 0))
	var water: int = int(c.get("water", 0))
	var high: int = int(c.get("high", 0))
	return [(low << 8) / near, water - absi(water - low) + low,
		(high << 8) / near, 0, (water << 8) / near]


# 0x489799..0x489836: a bubble sort of the five weights, LARGEST first, the
# event and slot arrays swapped in step; `cmp ebp, eax; jbe` is unsigned and
# swaps only on strictly greater, so ties keep slot order. Returns the slots.
static func sorted_slots(w: Array) -> Array:
	var v := w.duplicate()
	var idx := [0, 1, 2, 3, 4]
	var swapped := true
	while swapped:
		swapped = false
		for i in range(4):
			for j in range(i + 1, 5):
				if int(v[j]) > int(v[i]):
					swapped = true
					var t = v[i]
					v[i] = v[j]
					v[j] = t
					var s = idx[i]
					idx[i] = idx[j]
					idx[j] = s
	return idx


# play_event 0x48a3c0: a flag-4 (ambient) start records its weight slot in
# +0x1a, from the event id (byte table 0x48a6b0 into jump table 0x48a68c).
static func bed_slot(event: int) -> int:
	match event:
		0x1e, 0xc8: return BED_COAST
		0x1f, 0xc9: return BED_HIGH
		0x21: return BED_SPACE
		0x20, 0xca, 0xd5: return BED_SEA
	return BED_LAND


# FUN_004895c0: the bed's volume byte +0x16 = byte 1 of (weight * table
# volume) (`imul eax, ecx ; mov [esi+0x16], ah`), so it WRAPS at 256, then
# zeroed if the bed does not belong to the theme (jump table 0x489694).
static func bed_volume(weight: int, table_vol: int, event: int, theme: int) -> int:
	var v: int = ((weight * table_vol) >> 8) & 0xff
	match event:
		0x1d, 0x1e, 0x1f:
			if theme == THEME_HELL:
				v = 0
		0x20:
			if theme == THEME_HELL or theme == THEME_ICE:
				v = 0
		0xc7, 0xc8, 0xc9, 0xca:
			if theme != THEME_HELL:
				v = 0
		0xd5:
			if theme != THEME_ICE:
				v = 0
	return v


# 0x489940: the spot ambience by theme.
static func spot_event(theme: int) -> int:
	if theme == THEME_SPOT2:
		return SPOT2
	if theme == THEME_HELL:
		return SPOT3
	return SPOT


# The ground half of FUN_00489770 for one drawn frame, given the census and
# the sound RNG. `rng.call() -> int` steps [0x89bc72] and returns the new
# (rotated) value. Returns the requests in the engine's order:
#   ["start", event, flags]  or  ["stop", event]  or  ["shield", event, flags]
# `shield_live` = some instance of 0xc3 is alive (event row live count, the
# byte at 0x5ad88d).
static func ground_frame(c: Dictionary, theme: int, rng: Callable,
		shield_live: bool) -> Array:
	var out := []
	# 0x48989d: seagulls, only while every near triangle is open water.
	if int(c.get("near", 0)) == int(c.get("water", 0)):
		var r: int = rng.call()
		if (r & 0xff) == 0 and theme != THEME_HELL:
			out.append(["start", SEAGULL, 1])
	# 0x4898fc: the spot ambience, one frame in 128 while a tree is in earshot.
	var r2: int = rng.call()
	if (r2 & 0x7f) == 0 and int(c.get("trees", 0)) > 0:
		out.append(["start", spot_event(theme), 1])
	# 0x48996b: the shield hum, a global loop while a shielded thing is drawn.
	if int(c.get("shield", 0)) > 0:
		if not shield_live:
			out.append(["start", SHIELD, 3])
	elif shield_live:
		out.append(["stop", SHIELD])
	return out


# --- the census -------------------------------------------------------------

# The ground triangle's depth bucket, FUN_0046e930 0x46e96c..0x46e9c3: the sum
# and the `lea` multiply by 0x55 are 32-bit, the shift and the /16 signed
# (`cdq ; and edx, 0xf ; add ; sar 4`, truncation toward zero, reached only
# for k >= 0x40). `flag40` = any vertex has flag 0x40.
static func ground_bucket(d0: int, d1: int, d2: int, flag40 := false) -> int:
	var s := _s32(d0 + d1 + d2 + 0x15000)
	var k := _s32(s * 0x55) >> 8
	if flag40:
		k += 0x100
	if k < 0x40:
		return 0
	return mini(k >> 4, 0xe00)


static func _s32(v: int) -> int:
	v &= 0xffffffff
	return v - 0x100000000 if v & 0x80000000 else v


# The executor's near test (0x46742b..0x46744d): `esi = ((max - min) >> 1) +
# min ; cmp esi, ebp ; jbe skip` — near when the bucket is strictly below.
static func near_mid(bmin: int, bmax: int) -> int:
	return ((bmax - bmin) >> 1) + bmin


# FUN_0044df40's split bit from the four corner altitudes (the same arithmetic
# as EnginePhysics.split_bit, which reads a World; a test holds them equal).
static func split_raw(a: int, b: int, c: int, d: int) -> bool:
	var m := (a + b + c + d) >> 2
	var da := absi(m - a)
	var dc := absi(m - c)
	var db := absi(m - b)
	var dd := absi(m - d)
	var mx := da if da > 0 else 0
	if dc > mx:
		mx = dc
	if mx < db:
		mx = db
	if mx < dd:
		mx = dd
	return da == mx or mx == dd


# The four ground counters over one view. `alt` is the world's 128x128
# altitude array, `focus` the camera focus in grid cells, `fwd` the unit look
# direction in grid axes, `cosp`/`sinp` the view tilt, `shape` the engine's
# drawn region ({quad, zn, zf, hn, hf} or {r}), `fog` the fog option,
# `marked` (gx, gy) -> bool the map's 0x200 bit (a building's marker cell,
# Buildings.blocks_cell), or an empty Callable for none. Returns {near, low,
# water, high} counting TRIANGLES, plus `cells` and `tris` (the drawn totals)
# and `bmin`/`bmax` (the frame's ground bucket range).
#
# Each grid row's inside cells form one interval (both shapes are convex), so
# the row is solved for it rather than every cell of the bounding box tested:
# four linear inequalities in the cell's x for the trapezoid, |ex| <=
# sqrt(r^2 - ey^2) for the circle. Open water is terrain class 1 (flag 2),
# which World.terrain_class gives exactly when NO cell of the 4x4 window
# x-1..x+2, y-1..y+2 is above sea level (its four masks OR to 0xFFFF).
#
# Cost: only NEAR sea-level cells are classed, and each answer is kept in a
# 128x128 cache until the ground changes (`alt_version`), so a still or slowly
# moving view re-classes almost nothing.
static var _wcache := PackedByteArray()      # 0 unknown, 1 land, 2 open water
static var _wcache_ver := -1


static func ground_census(alt: PackedInt32Array, focus: Vector2,
		fwd: Vector2, cosp: float, sinp: float, shape: Dictionary, fog: bool,
		alt_version := -1, marked := Callable()) -> Dictionary:
	if alt_version < 0 or alt_version != _wcache_ver or _wcache.size() != 128 * 128:
		_wcache.resize(128 * 128)
		_wcache.fill(0)
		_wcache_ver = alt_version
	var quad := bool(shape.get("quad", false))
	var zn := float(shape.get("zn", 0.0))
	var zf := float(shape.get("zf", 0.0))
	var hn := float(shape.get("hn", 0.0))
	var hf := float(shape.get("hf", 0.0))
	var r := float(shape.get("r", 25.0))
	var kk := (hf - hn) / (zf - zn) if quad and zf != zn else 0.0
	var ext: float = sqrt(maxf(absf(zf), absf(zn)) ** 2 + maxf(hn, hf) ** 2) if quad else r
	var half := mini(int(ceil(ext)) + 1, 63)
	var ox := int(floor(focus.x))
	var oy := int(floor(focus.y))
	var use_mark := marked.is_valid()
	var buckets := PackedInt32Array()     # two per drawn cell
	var cells := PackedInt32Array()       # cell index, or -1 - index for high ground
	var bmin := 0x7fffffff
	var bmax := 0
	var base := float(ox) + 0.5 - focus.x
	for dy in range(-half, half + 1):
		var gy := (oy + dy) & 127
		var gy1 := (gy + 1) & 127
		var ey := float(oy + dy) + 0.5 - focus.y
		var lo := -INF
		var hi := INF
		if quad:
			# a * ex + b <= 0 (along = ex fx + ey fy, rx = ex fy - ey fx)
			var cons := [
				Vector2(-fwd.x, zn - ey * fwd.y),
				Vector2(fwd.x, ey * fwd.y - zf),
				Vector2(fwd.y - kk * fwd.x, -ey * fwd.x - hn - kk * (ey * fwd.y - zn)),
				Vector2(-fwd.y - kk * fwd.x, ey * fwd.x - hn - kk * (ey * fwd.y - zn))]
			var empty := false
			for c2 in cons:
				var v2: Vector2 = c2
				if absf(v2.x) < 1e-9:
					empty = empty or v2.y > 0.0
				elif v2.x > 0.0:
					hi = minf(hi, -v2.y / v2.x)
				else:
					lo = maxf(lo, -v2.y / v2.x)
			if empty or lo > hi:
				continue
		else:
			var q := r * r - ey * ey
			if q < 0.0:
				continue
			hi = sqrt(q)
			lo = -hi
		var dx0 := maxi(int(ceil(lo - base)), -half)
		var dx1 := mini(int(floor(hi - base)), half)
		# Corner (x, y) of cell (x, y) is its vertex; the corners sit half a
		# cell before the centre the region test uses.
		var ey0 := ey - 0.5
		for dx in range(dx0, dx1 + 1):
			var gx := (ox + dx) & 127
			var gx1 := (gx + 1) & 127
			var ex0 := base + float(dx) - 0.5
			var ci := (gy << 7) | gx
			var aa: int = alt[ci]
			var ab: int = alt[(gy << 7) | gx1]
			var ac: int = alt[(gy1 << 7) | gx]
			var ad: int = alt[(gy1 << 7) | gx1]
			var la := ex0 * fwd.x + ey0 * fwd.y
			var da := GlobeMeshScript.view_depth_units(la, aa, cosp, sinp)
			var db := GlobeMeshScript.view_depth_units(la + fwd.x, ab, cosp, sinp)
			var dc := GlobeMeshScript.view_depth_units(la + fwd.y, ac, cosp, sinp)
			var dd := GlobeMeshScript.view_depth_units(la + fwd.x + fwd.y, ad, cosp, sinp)
			var fa := false
			var fb := false
			var fc := false
			var fd := false
			if use_mark:
				fa = bool(marked.call(gx, gy))
				fb = bool(marked.call(gx1, gy))
				fc = bool(marked.call(gx, gy1))
				fd = bool(marked.call(gx1, gy1))
			var b1: int
			var b2: int
			if split_raw(aa, ab, ac, ad):
				# diagonal b-c: triangles (a, c, b) and (c, d, b)
				b1 = ground_bucket(da, dc, db, fa or fc or fb)
				b2 = ground_bucket(dc, dd, db, fc or fd or fb)
			else:
				# diagonal a-d: triangles (a, c, d) and (a, d, b)
				b1 = ground_bucket(da, dc, dd, fa or fc or fd)
				b2 = ground_bucket(da, dd, db, fa or fd or fb)
			buckets.append(b1)
			buckets.append(b2)
			bmin = mini(bmin, mini(b1, b2))
			bmax = maxi(bmax, maxi(b1, b2))
			cells.append(-1 - ci if aa > HIGH_ALT else ci)
	var c := {"near": 0, "low": 0, "water": 0, "high": 0, "cells": cells.size(),
		"tris": buckets.size(), "bmin": 0, "bmax": 0}
	if cells.is_empty():
		return c
	c["bmin"] = bmin
	c["bmax"] = bmax
	var mid := near_mid(bmin, bmax)
	for i in range(cells.size()):
		var n := int(buckets[2 * i] < mid) + int(buckets[2 * i + 1] < mid)
		if n == 0:
			continue
		c["near"] += n
		var ci: int = cells[i]
		if ci < 0:
			c["high"] += n
			continue
		if not fog and alt[ci] <= 0:
			var wv: int = _wcache[ci]
			if wv == 0:
				wv = 2 if open_water(alt, ci & 127, ci >> 7) else 1
				_wcache[ci] = wv
			if wv == 2:
				c["water"] += n
				continue
		c["low"] += n
	return c


# Terrain class 1 (flag 2, OPEN WATER): no cell of the 4x4 window above sea.
static func open_water(alt: PackedInt32Array, x: int, y: int) -> bool:
	for j in range(-1, 3):
		var row := ((y + j) & 127) << 7
		for i in range(-1, 3):
			if alt[row | ((x + i) & 127)] > 0:
				return false
	return true


# FUN_0048b2c0's test as the tree counter uses it: d2 (world units squared,
# 512 a cell) in earshot, and `(d2 & ~3) > 0`.
static func tree_counts(d2: int) -> bool:
	return d2 <= 0x9000000 and (d2 & ~3) > 0
