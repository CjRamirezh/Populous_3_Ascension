extends RefCounted
# The four SPRITE-drawn scenery subtypes — Plant 1/2, Wood Pile, Rock — and the
# pure numbers behind how Main stands them on the map.
# docs/formats/models.md "Sprite scenery — plants, wood pile, rock", DECODED
# 2026-10-20 (scenery table 0x5a79b0 +0xa graphic, FUN_004a66c0, the class-1
# draw arm 0x4689a4).
#
# All four draw ONE plain-palette hfx0-0.dat billboard (anim record 0: tint
# 0xf0 = -16, one frame, no stepper): no owner tint, no per-world variant, no
# sway, no facing. The engine anchors it bottom-centre on the projected point.
# Kept free of scene state so tests call the very code Main draws with.

const PLANT1 := 7
const PLANT2 := 8
const PILE := 11
const ROCK := 13

const TINT := -16                  # anim record 0's 0xf0: plain palette blit

# scenery table +0xa (the `graphic` handed to FUN_004ee700).
const GRAPHIC := {PLANT1: 2, PLANT2: 3, PILE: 23, ROCK: 346}

# +0x15 & 0x10: the ground shadow. Pile and rock, NOT the plants (0x4a66c0).
const SHADOW_SUBTYPES := [PILE, ROCK]
const SHADOW_SPRITE := 22           # hfx 21x4, every texel 0xa0 (0x46ad07 case 0x0f)
const SHADOW_DROP_PX := 2           # drawn bottom-centre at py + 2
# DECODED 2026-10-20b (docs/formats/models.md "The ground shadow"): the executor
# draws it with flag 8 against the default table 0x974560, which the D3D build
# turns into primitive type 0x51 with vertex colour [0x5d570c] << 24 | 0xffffff;
# [0x5d570c] is 0x55 in a level. The texel is palette index 0xa0 = (0, 0, 0) in
# all 36 palettes, so the shadow is BLACK at 85/255 over the sprite's own mask
# (the art's rounded 21x4 blob; its corners are index 0, transparent).
const SHADOW_ALPHA_8 := 0x55
const SHADOW_ALPHA := float(SHADOW_ALPHA_8) / 255.0

# +0x1c = -32 (mov word [esi+0x1c], 0xffe0, 0x4a6df0): the sprite command adds
# it to the altitude it projects, so a pile is drawn 32 altitude units into the
# ground. Altitude 1024 = FLAT_HEIGHT_WU (4 wu): 32 units = 0.125 wu.
const PILE_SINK_UNITS := 32


static func is_sprite_scenery(subtype: int) -> bool:
	return GRAPHIC.has(subtype)


static func has_shadow(subtype: int) -> bool:
	return SHADOW_SUBTYPES.has(subtype)


# Signed `short >> 6` of one coordinate, as FUN_004a66c0's rock rotation reads
# +0x3d / +0x3f (an arithmetic shift of the low 16 bits taken as signed).
static func _sar6(v: int) -> int:
	var s := v & 0xffff
	if s >= 0x8000:
		s -= 0x10000
	return s >> 6


# The hfx sprite id for a subtype at an ENGINE point. Only the rock reads the
# position: graphic += ((y >> 6) + (x >> 6)) & 3 (+0x15 & 0x20), so a rock
# tumbles through 346..349 as it moves.
static func sprite_id(subtype: int, x: int = 0, y: int = 0) -> int:
	var g: int = int(GRAPHIC.get(subtype, -1))
	if g < 0:
		return -1
	if subtype == ROCK:
		g += (_sar6(y) + _sar6(x)) & 3
	return g


# Where the engine puts the thing. Plants snap to the CELL CENTRE
# ((v & 0xfe00) + 0x100, 0x4a6823) and drop any sub-cell offset in the level
# record; the others keep their point.
static func engine_point(subtype: int, x: int, y: int) -> Vector2i:
	if subtype == PLANT1 or subtype == PLANT2:
		return Vector2i((x & 0xfe00) + 0x100, (y & 0xfe00) + 0x100)
	return Vector2i(x & 0xffff, y & 0xffff)


# World units the sprite sits BELOW its ground point.
static func sink_wu(subtype: int, height_wu: float) -> float:
	if subtype == PILE:
		return float(PILE_SINK_UNITS) / 1024.0 * height_wu
	return 0.0


# The shadow decal as pixels: black at SHADOW_ALPHA_8/255 wherever the sprite's
# OWN image (`mask`, the converted hfx 22, any RGBA image) is opaque.
static func shadow_image(mask: Image) -> Image:
	var img := Image.create(maxi(mask.get_width(), 1), maxi(mask.get_height(), 1),
		false, Image.FORMAT_RGBA8)
	for y in range(mask.get_height()):
		for x in range(mask.get_width()):
			var a := 0.0
			if mask.get_pixel(x, y).a > 0.0:
				a = SHADOW_ALPHA
			img.set_pixel(x, y, Color(0, 0, 0, a))
	return img
