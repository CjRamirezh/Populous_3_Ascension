extends RefCounted
#
# FLATTEN'S SPARKLE FIELD — the second half of Flatten's think 0x512700,
# DECODED (docs/engine/decodes/flatten_sparkles.md). Pure functions of the
# effect's own state; Main draws them (`_flatten_sparkle_turn`).
#
# First think (+0x2d == 0, 0x512738..0x5127ca): 32 HEADS, each an effect 7/60
# (SPARKLE, 16 frames) created AT the Flatten's own position, put in state 0xb
# (the dormant state: the head's own life never runs, the Flatten destroys it),
# chained through +0x6e, with `+0x57 = 64 k`; every 5th (k % 5 == 0) carries a
# dynamic light (FUN_004010b0, the 50-slot table 0x937c46).
#
# Every think (0x5128ce..0x51297b), after the altitude pass, per head in chain
# order:
#     create(7, 0x3d = SMALL_SPARKLE, owner, &head.pos)    ; 0x5128f8 — the TRAIL
#         copy +0x5f = 0x30, +0x57 = head.+0x57
#     pos = Flatten.pos ; FUN_004e6a70(&pos, head.+0x57, Flatten.+0x74)
#     FUN_004ee580(head, &pos)                              ; the head moves
#     head.+0x57 += 0x5b ; head.+0x59 += 0xd8               ; both & 0x7ff
# then the radius step (0x512981): s = +0x7a / +0x6c; +0x72 += s; +0x74 += s;
# +0x7a -= s; --+0x6c, and at 0 every head is destroyed with the Flatten.
#
# +0x74 starts at 0 (the create 0x5126a0 never writes it), so on think t
# (1-based) the heads move to distance `+0x74 = radius_t - 0x17c`, which is
# Spells.flatten_radius_on_turn(t) - FLATTEN_R0: 0, 341, 682, ... units. The
# trail copies keep the create's 6-turn life (0x50a210) and loop SMALL_SPARKLE
# on the draw clock, exactly as the reincarnation rite's (whose think is the
# same code with the angle advanced BEFORE the move; Flatten moves first).

const Phys = preload("res://sim/EnginePhysics.gd")
const SpellsS = preload("res://sim/Spells.gd")

const HEADS := 32
const SPACING := 0x40          # add edi, 0x40 @0x5127be
const ADVANCE := 0x5b          # add ax, 0x5b @0x51294c
const LIGHT_EVERY := 5         # idiv 5, call 0x4010b0 on a zero remainder
const TRAIL_LIFE := 6          # SMALL_SPARKLE create 0x50a210
const UNITS_PER_CELL := 512


# Flatten.+0x74 on think t (before that think's increment).
static func dist_on_turn(t: int) -> int:
	return SpellsS.flatten_radius_on_turn(t) - SpellsS.FLATTEN_R0


# Head i's position (engine units, relative to the Flatten) after think t;
# t = 0 is its creation point, the Flatten itself.
static func head_offset(i: int, t: int) -> Vector2i:
	if t <= 0:
		return Vector2i.ZERO
	var ang := (i * SPACING + (t - 1) * ADVANCE) & 0x7ff
	var d := dist_on_turn(t)
	if d == 0:                  # FUN_004e6a70's early exit
		return Vector2i.ZERO
	return Vector2i((Phys.sin16(ang) * d) >> 16, (Phys.cos16(ang) * d) >> 16)


# Where think t drops head i's trail copy: where the head stood before it moved.
static func trail_offset(i: int, t: int) -> Vector2i:
	return head_offset(i, t - 1)


# As fractional grid coordinates around the Flatten at cell (cx, cy) — the
# effect sits on the cell's corner, x*512 (Spells.flatten_target reads the
# altitude there).
static func to_cells(cx: int, cy: int, off: Vector2i) -> Vector2:
	return Vector2(float(cx) + float(off.x) / UNITS_PER_CELL,
		float(cy) + float(off.y) / UNITS_PER_CELL)
