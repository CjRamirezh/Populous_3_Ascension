extends RefCounted
#
# The D3D build's model face shade, as integers (docs/engine/decodes/
# model_shade_d3d.md, DECODED, held to gamedata/oracle/model_shade_d3d.json by
# test_model_shade_d3d). render/model.gdshader runs the same arithmetic per
# face in float; this is the reference it is checked against.
#
# The chain, per face (D3DPopTB.exe):
#   s  = LUT[normal]                       0x89bc8e: 28 + 15*max(0, N.L)
#   if z > -3328:                          FUN_00471c40 0x47274a, z = v0's view z
#       s += trunc((-3328 - z) * 32 / 8192)   i.e. -floor((z + 3328) / 256)
#       s  = max(s, 1)
#   diffuse = s < 32 ? 8*s : 255           FUN_004673b0 case 6, 0x469c46
#   pixel   = texel * diffuse / 255        D3D MODULATE, 8-bit (gamma) space
# The converter also builds a warm specular for s >= 32, but the model batch's
# render flags (0x80 | {0, 0x10, 0x12, 0x40}) never carry bit 3, which the state
# cache 0x47d6f0 turns into SPECULARENABLE (0x47d7a3), so it is never drawn.
#
# A word with its top byte set is an ARGB colour (the hover mark, 0x47251e) and
# skips both the haze and the converter.

const KNEE_Z := -3328        # 0xfffff300, 0x47274a
const EYE_UNITS := 6500.0    # the eye's slant distance from the focus (rendering.md)
const UNITS_PER_CELL := 256.0


# The hazed face shade word (0x472746..0x472780).
static func haze_d3d(shade: int, view_z: int) -> int:
	if (shade & 0xff000000) != 0 or view_z <= KNEE_Z:
		return shade
	var d := (KNEE_Z - view_z) * 32          # negative here
	var q := -((-d) >> 13)                   # signed divide, truncating toward 0
	return maxi(shade + q, 1)


# The vertex diffuse grey 0..255 for a plain shade (0x469c46..0x469ce0).
static func diffuse_d3d(s: int) -> int:
	return mini(8 * s, 255) if s < 32 else 255


# The packed ARGB diffuse the converter writes, for the oracle comparison.
static func diffuse_word_d3d(s: int) -> int:
	if (s & 0xff000000) != 0:
		return s
	var g := (8 * s) & 0xff if s < 32 else 0xff
	return 0xff000000 | (g << 16) | (g << 8) | g


# Camera depth in world units (1 wu = 1 cell = 256 engine units) -> the
# engine's view z, measured from the focus with the eye 6500 units back.
static func view_z_from_depth(depth_wu: float) -> int:
	return int(floor(depth_wu * UNITS_PER_CELL - EYE_UNITS))
