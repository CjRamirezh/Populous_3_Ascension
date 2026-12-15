extends RefCounted
# What a swamp looks like: nine mist sprites and five reed clumps.
# docs/engine/spells.md "The swamp's visual", DECODED 2026-10-20b from the class
# 0x13 drawer FUN_0046f290 (anim 0x34) and the executor 0x46c088.
#
# The swamp thing draws no sprite of its own. Per DRAWN frame it queues
#   * MIST, 9 commands 0x1e - one per cell of the 3x3 round its cell, in
#     MIST_ORDER, at the cell CENTRE, 32 altitude units INTO the ground, frame
#     (drawn_frame + i) % 10 of hfx 1574..1583 (97x57), AL0 table, tint 0;
#   * REEDS, 5 commands 0x1f - at the swamp's point plus REED_OFFSETS[variant]
#     (variant = the GAME-RNG & 3 rolled at creation), ground height at that
#     point, hfx 537..548 (twelve 15..24 x 16..31 clumps) with
#     k = (index + i * variant) % 12, i the reed's position: STATIC (no time
#     term), plain keyed blit.
# A command is skipped when the cell it lands in is burning ([+0xa] >= 0x80)
# or open water (terrain class flag 2).
#
# Kept free of scene state so tests call the very code Main draws with.

const PopWorld = preload("res://sim/World.gd")

const MIST_BASE := 1574
const MIST_FRAMES := 10
const MIST_SINK_UNITS := 32          # `ground - 0x20`
const REED_BASE := 537               # 0x219
const REED_KINDS := 12
const BURNING_MIN := 0x80
const FLAG_OPEN_WATER := 2           # 0x5aa328[14 * class] & 2

# (x-1,y+1) (x,y+1) (x+1,y+1) (x+1,y) (x+1,y-1) (x,y-1) (x-1,y-1) (x-1,y) (x,y)
const MIST_ORDER := [Vector2i(-1, 1), Vector2i(0, 1), Vector2i(1, 1),
	Vector2i(1, 0), Vector2i(1, -1), Vector2i(0, -1), Vector2i(-1, -1),
	Vector2i(-1, 0), Vector2i(0, 0)]

# 4 variants x 5 reeds, (dx, dy) in world units (512 per cell), table 0x59d980.
const REED_OFFSETS := [
	[Vector2i(-384, 512), Vector2i(0, -384), Vector2i(640, 128), Vector2i(-512, -128), Vector2i(128, 384)],
	[Vector2i(-384, -384), Vector2i(128, 0), Vector2i(512, -512), Vector2i(0, 640), Vector2i(-384, 512)],
	[Vector2i(0, 0), Vector2i(384, 256), Vector2i(-128, 512), Vector2i(512, -512), Vector2i(-512, -256)],
	[Vector2i(0, 256), Vector2i(384, 512), Vector2i(-128, 640), Vector2i(-384, -384), Vector2i(128, -512)],
]


static func mist_sprite(drawn_frame: int, i: int) -> int:
	# `([0x897981] + i) div 10` on 32-bit unsigned (0x46f65f..0x46f668).
	return MIST_BASE + ((drawn_frame + i) & 0xffffffff) % MIST_FRAMES


static func reed_sprite(thing_index: int, i: int, variant: int) -> int:
	return REED_BASE + posmod(thing_index + i * variant, REED_KINDS)


# True when a drawing command landing in cell (gx, gy) is dropped.
static func skipped(w, gx: int, gy: int) -> bool:
	if w.get_burn(gx, gy) >= BURNING_MIN:
		return true
	return (w.terrain_class_flags(PopWorld.wrapc(gx), PopWorld.wrapc(gy)) & FLAG_OPEN_WATER) != 0


# The nine mist points: [{"i", "cell", "px", "py", "ox", "oy"}] (engine units,
# cell centres), skipped or not.
static func mist_points(cx: int, cy: int) -> Array:
	var out: Array = []
	for i in range(MIST_ORDER.size()):
		var o: Vector2i = MIST_ORDER[i]
		var gx := PopWorld.wrapc(cx + o.x)
		var gy := PopWorld.wrapc(cy + o.y)
		out.append({"i": i, "cell": Vector2i(gx, gy),
			"px": gx * 512 + 256, "py": gy * 512 + 256, "ox": 0.0, "oy": 0.0})
	return out


# The five reed points: [{"i", "sprite", "cell", "px", "py", "ox", "oy"}], where
# (ox, oy) is the sub-cell offset in cells from the centre of the cell it lands in.
static func reed_points(cx: int, cy: int, variant: int, thing_index: int) -> Array:
	var out: Array = []
	var v := variant & 3
	for i in range(5):
		var o: Vector2i = REED_OFFSETS[v][i]
		var px := cx * 512 + 256 + o.x
		var py := cy * 512 + 256 + o.y
		out.append({"i": i, "sprite": reed_sprite(thing_index, i, v),
			"cell": Vector2i(PopWorld.wrapc(px >> 9), PopWorld.wrapc(py >> 9)),
			"px": px, "py": py,
			"ox": float(px - ((px >> 9) * 512 + 256)) / 512.0,
			"oy": float(py - ((py >> 9) * 512 + 256)) / 512.0})
	return out


# What is actually drawn this frame: the points minus the skipped cells.
static func mist_commands(w, cx: int, cy: int) -> Array:
	return mist_points(cx, cy).filter(func(c): return not skipped(w, c["cell"].x, c["cell"].y))


static func reed_commands(w, cx: int, cy: int, variant: int, thing_index: int) -> Array:
	return reed_points(cx, cy, variant, thing_index).filter(
		func(c): return not skipped(w, c["cell"].x, c["cell"].y))


# FUN_0046f290 whole, in the engine's own units, for the oracle
# (gamedata/oracle/swamp_draw.json, docs/engine/decodes/swamp_visual.md):
# every display command the drawer queues, in queue order, as
# [opcode, byte6, x, y, z] — x, y the drawn point (u16 world units), z the
# height handed to the projector. `x`, `y` are the thing's +0x3d/+0x3f,
# `index` its +0x24, `variant` its +0x72, `frame` [0x897981].
# `skip` is Callable(cell_x, cell_y) -> bool (burning or open-water class);
# `ground` is Callable(x, y) -> int (FUN_0044e940).
static func engine_commands(x: int, y: int, index: int, variant: int, frame: int,
		skip: Callable, ground: Callable) -> Array:
	var out: Array = []
	# Cell bytes are 2 x cell (`(word >> 8) & 0xfe`), stepped in byte arithmetic.
	var bx := (x >> 8) & 0xfe
	var by := (y >> 8) & 0xfe
	for i in range(MIST_ORDER.size()):
		var o: Vector2i = MIST_ORDER[i]
		var cxb := (bx + 2 * o.x) & 0xff
		var cyb := (by + 2 * o.y) & 0xff
		if skip.call(cxb >> 1, cyb >> 1):
			continue
		var px := ((cxb & 0xfe) + 1) << 8
		var py := ((cyb & 0xfe) + 1) << 8
		var z: int = _s16(int(ground.call(px, py))) - MIST_SINK_UNITS
		out.append([0x1e, ((frame + i) & 0xffffffff) % MIST_FRAMES, px, py, z])
	var v := variant & 3
	var u := index & 0xffff
	for i in range(5):
		var off: Vector2i = REED_OFFSETS[v][i]
		var px := (x + off.x) & 0xffff
		var py := (y + off.y) & 0xffff
		if not skip.call(px >> 9, py >> 9):
			out.append([0x1f, u % REED_KINDS, px, py, _s16(int(ground.call(px, py)))])
		u += v
	return out


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v
