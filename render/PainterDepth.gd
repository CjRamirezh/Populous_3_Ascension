extends RefCounted
#
# THE D3D PAINTER'S DEPTH KEYS, and their z-buffer twin.
#
# DECODED (docs/rendering.md "The display-list buckets in D3DPopTB"; held to
# D3DPopTB.exe by gamedata/oracle/painter_buckets.json). The engine draws its
# world through one array of 0xE01 depth buckets painted from 0xE00 down, with
# no per-pixel depth. A thing-like insert files its command under
#     key = depth + K,  K = 0x7000 + bias,
#     bucket = key < 0x40 ? 0 : min(key / 16, 0xE00)   (signed, truncating)
# with `depth` the point's view depth in units of 1/256 cell (the halved
# world, GlobeMesh.view_depth_units). A ground triangle files under
#     ((d0 + d1 + d2 + 0x15000) * 0x55 >> 8) / 16
# (audio/Ambience.gd ground_bucket), i.e. key 255/256 * (mean depth + 0x7000).
#
# So, before the /16, a command at depth d with bias b paints over a ground
# triangle of mean depth g exactly when
#     d + 0x7000 + b < 255/256 * (g + 0x7000)
#     g > 256/255 * (d + 112 + b)          (0x7000 / 256 = 112)
# which is a depth test of g against an EFFECTIVE depth for the command:
#     d_eff = 256/255 * (d + 112 + b).
# That is what render/swarm_marks.gdshader and render/sunk_sprite.gdshader
# write as the fragment depth (`zbuffer_depth_wu` below is their CPU twin, same
# operations, so a test can hold the arithmetic). At the pivot (d = 0) an
# ordinary sprite (b = -300) tests 188.7 units (0.737 cell) nearer than it
# stands, a Swarm mark (b = -128) 16.1 units (1/16 cell).
#
# What a z-buffer cannot reproduce (RESIDUAL, named): the painter compares the
# command against each ground triangle's MEAN depth, the z-buffer against the
# ground's depth at that pixel, which differs by up to half the triangle's own
# depth extent; and the /16 bucketing with its head-insert tie order (a tie in
# one bucket paints the earlier insert last) is continuous here.

const BUCKET_MAX := 0xE00
const K_BASE := 0x7000
const BIAS_SPRITE := -300      # 0x46f1c9 `sub eax, 0x12c` (the class-1 thing sprite)
const BIAS_SWARM := -128       # 0x474145 `add eax, 0x6f80` (opcode 0x11, the Swarm mark)
const BIAS_SHADOW := -192      # 0x46f969 `add eax, 0x6f40` (opcode 0x0f, the ground shadow)


static func _s32(v: int) -> int:
	v &= 0xffffffff
	return v - 0x100000000 if v & 0x80000000 else v


# The insert's bucket for key = depth + k (0x46f1ce..0x46f1ea; 0x47414a..0x474166).
static func insert_bucket(depth: int, k: int) -> int:
	var key := _s32(depth + k)
	if key < 0x40:
		return 0
	return mini(key >> 4, BUCKET_MAX)


# The class-1 thing sprite's K (0x46f1b3..0x46f1c9): its own bucket offset
# (s8)+0x3b << 4 when +0x15 & 4, else the -300 pull.
static func sprite_k(flags15: int, b3b: int) -> int:
	if flags15 & 4:
		var o := b3b & 0xff
		if o >= 0x80:
			o -= 0x100
		return K_BASE + (o << 4)
	return K_BASE + BIAS_SPRITE


# The effective depth (units) a command at view depth d with bias b is tested
# at against a continuous ground depth.
static func effective_units(d: float, bias: int) -> float:
	return (d + 112.0 + float(bias)) * (256.0 / 255.0)


# The shaders' arithmetic on the CPU: eye depth `eye_d` (wu, along the view
# axis) of the anchor, `pivot_d` the eye's distance to the sea-level pivot
# along the same axis (the camera looks at the focus at sea level). Returns the
# eye depth (wu) the fragment is written at.
static func zbuffer_depth_wu(eye_d: float, pivot_d: float, bias: int) -> float:
	var d := (eye_d - pivot_d) * 256.0
	return maxf(pivot_d + effective_units(d, bias) / 256.0, 0.05)
