extends RefCounted
#
# BOAT_HUT_REPAIR - effect 7/0x53, the owner of `0x515c33` / `0x515ccb`
# (docs/formats/building-destruction-visuals.md "OWNER FOUND 2026-10-21").
#
# A boat hut whose water side is not all sea spawns this effect; each turn it
# DREDGES the 3 x 6 strip in front of every water-side footprint cell back to
# sea level, its reach (`+0x6c`, from 0) growing 0x40, 0xa0, 0x100 ... a turn;
# when the strip is sea it deletes itself, and a neighbouring building whose
# DOOR the dredge sank is primed to burn down (`+0x9c |= 0x40`).
#
# Two halves: the pure strip test `FUN_0040b860` (held to the exe, case for case,
# by oracle `d1_boat_strip`) and the effect's think `FUN_00515710`, state 69.
#
# `cell &= ~0x4000000` and `cell+0xa = 0` (0x515ad9) are modelled as
# `World.set_burn(c, 0)` (damaged_ground.md §1). NOT MODELLED, named:
# `[0x89c661] |= 0x80` (a redraw flag)
# and the footprint-rebuild queue `FUN_0044ddf0` / `FUN_0044df40` (the chunk
# mesh follows `World.set_alt`'s change list already). The per-cell notification
# of `FUN_0044fde0(.., notify)` is `FUN_0044f2f0(1, coord, 1, -1)`, 3x3 cells
# (DECODED, spell-damage.md; docs/engine/decodes/mover.md §6.1): radius 1 IS
# the engine's.

const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

const FRONT_BACK := -0x300        # FUN_004e6a70(front, angle, -0x300)
const REACH_BASE := 0x300         # R = (+0x6c + 0x300)^2
const REACH_STEP0 := 0x40         # +0x70 at birth
const REACH_ACCEL := 0x60         # +0x70 += 0x60 each turn
const LOWER_STEP := 8             # FUN_0044fde0(cell, 0, 8, notify)
const PRIME_BACKOFF := 0x80       # +0x9e = typerec[+0x2e] - 0x80
const STRIP_ROWS := 6
const STRIP_WIDTH := 3


# `_d1_step` of tools/oracle_cases.py: one cell (2 half-cells) in direction d.
static func step(x: int, y: int, d: int, n := 2) -> Vector2i:
	match d & 3:
		0: return Vector2i(x, (y + n) & 0xff)
		1: return Vector2i((x + n) & 0xff, y)
		2: return Vector2i(x, (y - n) & 0xff)
		_: return Vector2i((x - n) & 0xff, y)


# The 18 cells of one water-side element's strip, in the engine's walk order
# (row by row; centre, facing+1 side, facing-1 side). `coord` is the footprint
# word +4 (x half-cells low byte, y high), cells come back as grid cells.
static func strip_cells(coord: int, facing: int) -> Array:
	var out: Array = []
	var bx := coord & 0xff
	var by := (coord >> 8) & 0xff
	for _row in range(STRIP_ROWS):
		for k in range(STRIP_WIDTH):
			var p := Vector2i(bx, by)
			if k == 1:
				p = step(bx, by, facing + 1)
			elif k == 2:
				p = step(bx, by, facing - 1)
			out.append(Vector2i((p.x >> 1) & 127, (p.y >> 1) & 127))
		var nx := step(bx, by, facing)
		bx = nx.x
		by = nx.y
	return out


# FUN_0040b860(footprint, n, facing): 1 iff every element flagged 0x80 has an
# all-sea strip (altitude <= 0). `elems` = [[coord, flags], ...], `alt` a
# Callable (cx, cy) -> altitude.
static func strip_ok_core(elems: Array, facing: int, alt: Callable) -> bool:
	for e in elems:
		if (int(e[1]) & 0x80) == 0:
			continue
		for c in strip_cells(int(e[0]), facing):
			if int(alt.call(c.x, c.y)) > 0:
				return false
	return true


static func coord_of(cell: Vector2i) -> int:
	return ((cell.x * 2) & 0xff) | (((cell.y * 2) & 0xff) << 8)


# The hut's water-side cells (SHAPES mask 0x80) as `[coord, 0x80]` elements.
static func elems_of(b: Dictionary) -> Array:
	var out: Array = []
	for c in (b.get("sea_ok", {}) as Dictionary).keys():
		out.append([coord_of(c), 0x80])
	return out


static func hut_strip_ok(b: Dictionary, world, facing: int) -> bool:
	return strip_ok_core(elems_of(b), facing,
		func(x: int, y: int) -> int: return world.get_alt(x, y))


# 0x00450450: squared torus distance on u16 position words.
static func dist2(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := (bx & 0xffff) - (ax & 0xffff)
	if absi(dx) > 0x8000:
		dx = 0x10000 - absi(dx)
	var dy := (by & 0xffff) - (ay & 0xffff)
	if absi(dy) > 0x8000:
		dy = 0x10000 - absi(dy)
	return dx * dx + dy * dy


# One turn of FUN_00515710 for the effect `rec` {"hut", "reach", "step"} on
# `buildings`' hut. Returns true when the effect deletes itself.
static func think(buildings, world, rec: Dictionary) -> bool:
	var id := int(rec["hut"])
	if not buildings.items.has(id):
		return true
	var b: Dictionary = buildings.items[id]
	if int(b["state"]) != buildings.STATE_NORMAL:
		return true
	var fp = buildings.door_point(b, "front_grid")
	if fp == null:
		return true
	var facing: int = buildings.facing_of(int(b["angle"]))
	var front := Phys.move(int(round((fp as Vector2).x * 512.0)) & 0xffff,
		int(round((fp as Vector2).y * 512.0)) & 0xffff, int(b["angle"]), FRONT_BACK)
	var reach := int(rec["reach"]) + REACH_BASE
	var r2 := reach * reach
	var elems := elems_of(b)
	# 2. BLOCKERS: per side, the first other building within 3 cells laterally.
	var blockers := [-1, -1]
	var blocked := false
	for e in elems:
		for side in range(2):
			var lat: int = facing + 1 if side == 0 else facing - 1
			var px := int(e[0]) & 0xff
			var py := (int(e[0]) >> 8) & 0xff
			for _i in range(STRIP_WIDTH):
				var q := step(px, py, lat)
				px = q.x
				py = q.y
				var o: int = buildings.building_on_cell((px >> 1) & 127, (py >> 1) & 127)
				if o >= 0 and o != id:
					blocked = true
					if blockers[side] < 0:
						blockers[side] = o
	# 3. DREDGE.
	for e in elems:
		for c in strip_cells(int(e[0]), facing):
			if dist2(c.x * 512 + 256, c.y * 512 + 256, front.x, front.y) > r2:
				continue
			# 0x515ad9: `cell &= ~0x4000000 ; cell+0xa = 0` before the
			# lowering - the dredge un-damages every cell it reaches. Ours keeps
			# the flag as `burn != 0`, so zeroing the byte is both writes
			# (docs/engine/decodes/damaged_ground.md §1).
			if world.has_method("set_burn"):
				world.set_burn(c.x, c.y, 0)
			var before: int = world.get_alt(c.x, c.y)
			buildings._step_alt_toward(world, c.x, c.y, 0, LOWER_STEP)
			if not blocked and world.get_alt(c.x, c.y) != before:
				buildings.notify_ground_moved(c.x, c.y, 1)
	# 4. the reach grows, accelerating.
	rec["reach"] = int(rec["reach"]) + int(rec["step"])
	rec["step"] = int(rec["step"]) + REACH_ACCEL
	# 5. done?
	if not strip_ok_core(elems, facing, func(x: int, y: int) -> int: return world.get_alt(x, y)):
		return false
	var span := 4
	var sr: Dictionary = buildings._shape_rec(String(b["model"]), int(b["angle"]))
	if not sr.is_empty():
		span = maxi(int(sr.get("w", 3)), int(sr.get("h", 3))) + 1
	if blocked:
		for o in blockers:
			if int(o) < 0 or not buildings.items.has(int(o)):
				continue
			var nb: Dictionary = buildings.items[int(o)]
			var dc: Vector2i = buildings.door_cell(nb)
			if dc.x < 0:
				continue
			if (world.terrain_class_flags(dc.x, dc.y) & PopWorld.CLASS_SOLID) == 0:
				buildings.prime_burn_down(nb, PRIME_BACKOFF)
	else:
		buildings.notify_ground_moved(int(b["gx"]), int(b["gy"]), span)
	return true
