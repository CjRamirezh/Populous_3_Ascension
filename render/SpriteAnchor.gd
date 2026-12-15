extends RefCounted
# WHERE A SPRITE STANDS ON ITS POINT — the class-1 sprite arm's screen anchor.
# docs/formats/hspr.md "The anchor", DECODED 2026-10-27.
#
# A PSFB sprite (hfx0-0.dat, HSPR0-0.DAT, ...) carries NO pivot or hotspot:
# the loader 0x5275d0 rewrites each 8-byte directory entry into {u32 ptr,
# u16 w, u16 h} and that is the whole runtime record. Where a sprite sits
# relative to its thing is decided by the DRAW, from w and h alone:
#
#   display command (0x470030):  +0x0a sx, +0x0c sy = projection of the thing's
#                                (x, y, z + [+0x1c]) — one point, nothing 3D
#   class-1 arm (display opcodes 1 and 0x1a; dispatch table 0x46d8b8)
#     D3DPopTB 0x468aec..0x468b37, popTB 0x46b945..0x46b991 (identical):
#       left = sx - w / 2              (signed divide, truncating)
#       top  = sy - h                  BOTTOM-CENTRE on the projected point
#       if word [thing+0x33] == 0x518: top = sy - (20 * h) / 32
#
# w and h are the sprite's own (or the depth-scaled pair under [0x89c669] &
# 0x380 / opcode 0x1a — the anchor rule is applied after scaling either way).
# `[thing+0x33]` is the run's BASE sprite: the arm draws `+0x33 + (+0x37 >> 2)`
# for an anim whose record +1 frame count is >= 2, and the mode-1 stepper
# 0x4ee7f8 only moves +0x37, so the 0x518 test holds for every frame of the
# water splash (1304..1319), not only its first.
#
# The splash exception is the one place the file never states the answer and
# the art does: frame 1304's lit texels have their centroid on row 62.3 of 100,
# and (20 * 100) / 32 = 62. The engine puts the impact disc ON the water.
#
# Every effect, shot and sprite-scenery anim uses class 1 (anim table 0x5a6af8
# byte +0, 19 of 53 records, every animated effect run among them); classes 17
# (smoke column, tornado funnel) and 19 (swamp) have their own drawers.

const SPLASH_BASE := 0x518            # 1304, the one special case (0x468b15)
const SPLASH_NUM := 20                # top = sy - (20 * h) >> 5 for it
const SPLASH_SHIFT := 5


# Pixels from the anchor UP to the frame's top row.
static func rise_px(base: int, h: int) -> int:
	if base == SPLASH_BASE:
		return (SPLASH_NUM * h) >> SPLASH_SHIFT      # h >= 0: >> is the truncating divide
	return h


# Pixels from the anchor LEFT to the frame's first column.
static func left_px(w: int) -> int:
	return w >> 1


# The engine's frame rect relative to the anchor, screen pixels, y DOWN:
# position = (left - sx, top - sy), size = (w, h).
static func frame_rect(base: int, w: int, h: int) -> Rect2i:
	return Rect2i(-left_px(w), -rise_px(base, h), w, h)


# Sprite3D.offset (pixels, y UP, applied to a CENTRED quad in the billboard's
# own plane — i.e. in screen space, as the engine's 2D quad is) that puts the
# node's origin on the engine's anchor point. `drop_px` moves the frame DOWN
# the screen: the ground-shadow opcodes 0x0f/0x10/0x19 (popTB 0x46cd12..
# 0x46ce16) use the same bottom-centre with `top = sy - h + 2`.
static func sprite3d_offset(base: int, w: int, h: int, drop_px := 0) -> Vector2:
	return Vector2(float(w) * 0.5 - float(left_px(w)),
		float(rise_px(base, h) - drop_px) - float(h) * 0.5)
