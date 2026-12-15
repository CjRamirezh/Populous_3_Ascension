extends Node2D
#
# LIGHTNING'S FORKS — FUN_00475350(x1, y1, 0x80, 0x64), called by the
# display-list executor after every bolt segment's line (opcode 0x13,
# 0x46b16a), at the SEGMENT'S OWN POSITION (display-list +6/+8: the thing's
# `+0x3d`, the generator's point i — the apex-side end). The whole decode, with
# the texture and the blend, is docs/engine/decodes/lightning_forks.md; held to
# the exe by gamedata/oracle/lightning_forks.json (test_oracle_lightning_forks).
#
#   len <= 4: stop.  side = draw & 1.  half = len >> 1 (a BYTE).
#   n = half + draw % half              (50..99 px for the shipped len 0x64)
#   steps = (n + 11) / 12, each a line (x, y) -> (x ± draw % 12, y + 12)
#   after each step, a 1-in-4 draw ((draw & 3) == 0) forks a child at the step's
#   end with len = half and alpha = (alpha * 7) >> 3
#   every draw is the render RNG [0x89bc72]: s = ror(s * 9377 + 0x24df, 13)
#
# EACH STEP IS A TEXTURED QUAD, NOT A LINE. FUN_00516500(.., 0xAAffffff, 2,
# 0x992ff0, 2) makes a quad 2^2 = 4 px across (half-width 2^(2-1)) in RAW
# render-target pixels — the projected bolt points are in the same pixels and
# nothing in the path carries a resolution term — textured with the procedural
# 32x32 glow 0x992ff0 (FUN_004b7de0: texel = dx*dy with dx, dy the distance to
# the nearest edge, R = G = A = that, B = 0xc0 + that/4, stored A4R4G4B4) over
# u 0.2..0.8 at v 0.5 (the static vertex slots 0x5da0f0..), and drawn in bucket
# 2: alpha TEST (> 0x7f) + Gouraud + TEXTUREMAPBLEND MODULATE. Under DX5's
# MODULATE a texture WITH alpha supplies the alpha, so the vertex alpha the
# routine decays per generation, (a * 7) >> 3, changes no pixel in this build;
# what shows is the texel alpha > 127, i.e. the middle ~73% of the 4 px quad,
# blue-white at the core.
#
# The previous version here scaled every pixel size by window height / 480 —
# the "fork pixel scale", INFERRED — which drew the forks 2.25x too long and
# 2.25x too wide at 1080p; with raw pixels the retail footage's short forks
# come out at the right size (docs/engine/decodes/lightning_forks.md §5).
#
# THE BOLT'S OWN SEGMENTS go through the same routine (docs/engine/decodes/
# lightning_forks.md §3): FUN_00516500(.., 0xc8ffffff, 3, 0x992ff0, 0x42), an
# 8 px quad (half-width 2^(3-1) = 4 px) with the same texture and UVs, in
# bucket 0x42 = alpha test + MODULATEALPHA: alpha = texel alpha x vertex alpha
# (200/255), so only texels with alpha x 200/255 > 127/255 survive, about the
# middle half of the 8 px. The Faithful look (lightning_stroke = "flat") draws
# them here, in raw screen pixels, instead of as a 3D ribbon (Main._draw_bolts).

const ALPHA := 0x80
const LENGTH := 0x64
const STEP_PX := 12
const SIDE_MOD := 12
const MIN_LEN := 4
const WIDTH_LOG2 := 2                      # push 2 @0x4754b2: a 4 px quad
const TEX_U0 := 0.2                        # 0x5da0f0.. static UVs
const TEX_U1 := 0.8
const TEX_V := 0.5
const SEG_WIDTH_LOG2 := 3                  # push 3 @0x46b13c: an 8 px quad
const SEG_ALPHA := 200.0 / 255.0           # 0xc8ffffff @0x46b142, bucket 0x42
const ALPHA_REF := 0x7f                    # render state 24, ALPHAFUNC GREATER

var starts := PackedVector2Array()         # segment first ends, screen px
var segments := PackedVector2Array()       # bolt segments, screen px, a/b pairs
var seed := 0                              # our copy of the render RNG 0x89bc72

static var _tex: ImageTexture = null

# THE ASCENSION LOOK (OURS, Settings.lightning_vfx != "original"): the same forks,
# same random draw, drawn additive as a white core over a wide blue halo.
# `alpha_scale` fades them with the strike.
var glow := false:
	set(v):
		if v == glow:
			return
		glow = v
		if v:
			var m := CanvasItemMaterial.new()
			m.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
			material = m
		else:
			# NOT null: the faithful fork is drawn by the alpha-test shader.
			material = _faithful_material()
var alpha_scale := 1.0


func _ready() -> void:
	seed = randi()
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	material = _faithful_material()


func _faithful_material() -> ShaderMaterial:
	var sh := Shader.new()
	sh.code = SHADER
	var m := ShaderMaterial.new()
	m.shader = sh
	return m


# Forks (bucket 2, MODULATE, vertex alpha 1.0 here): colour = texel x vertex
# colour (white), alpha = the TEXEL's. Bolt segments (bucket 0x42, MODULATEALPHA,
# vertex alpha 200/255): alpha = texel alpha x vertex alpha. Then the alpha test
# drops alpha <= 0x7f. One shader, the vertex alpha tells the two apart.
const SHADER := """
shader_type canvas_item;
// In fragment() Godot's COLOR already holds vertex colour x texture (see
// render/planet_ring.gdshader), so the bare vertex colour is carried from
// vertex() — multiplying t.a by COLOR.a would square the texel alpha.
varying vec4 vcol;
void vertex() {
	vcol = COLOR;
}
void fragment() {
	vec4 t = texture(TEXTURE, UV);
	float a = t.a * vcol.a;
	if (a <= 127.0 / 255.0) {
		discard;
	}
	COLOR = vec4(t.rgb * vcol.rgb, a);
}
"""


func _process(_delta: float) -> void:
	if not starts.is_empty() or not segments.is_empty():
		queue_redraw()


func _draw() -> void:
	if starts.is_empty() and segments.is_empty():
		return
	var tex := glow_texture()
	for i in range(0, segments.size() - 1, 2):
		draw_polygon(segment_quad(segments[i], segments[i + 1]),
			PackedColorArray([Color(1, 1, 1, SEG_ALPHA), Color(1, 1, 1, SEG_ALPHA),
				Color(1, 1, 1, SEG_ALPHA), Color(1, 1, 1, SEG_ALPHA)]),
			quad_uvs(), tex)
	# The window/480 scale k exists ONLY in the Ascension glow path (ours,
	# rule 5); the faithful quads are raw pixels.
	var k := get_viewport_rect().size.y / 480.0
	var halo := Color(0.40, 0.55, 1.0, 0.30 * alpha_scale)
	var hot := Color(1, 1, 1, 0.85 * alpha_scale)
	for p in starts:
		var r: Dictionary = fork_lines(seed, int(round(p.x)), int(round(p.y)), ALPHA, LENGTH)
		seed = int(r.seed)
		for ln in r.lines:
			if glow:
				# Same decoded lines, scaled about the segment start by k.
				var o := Vector2(p.x, p.y)
				var a := o + (Vector2(float(ln[0]), float(ln[1])) - o) * k
				var b := o + (Vector2(float(ln[2]), float(ln[3])) - o) * k
				draw_line(a, b, halo, 2.0 * 3.0 * k)
				draw_line(a, b, hot, 2.0 * 0.8 * k)
			else:
				_quad(ln, tex)


func _quad(ln: Array, tex: Texture2D) -> void:
	var pts := quad_points(Vector2(float(ln[0]), float(ln[1])),
		Vector2(float(ln[2]), float(ln[3])), int(ln[5]))
	if pts.is_empty():
		return
	var c := PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE, Color.WHITE])
	draw_polygon(pts, c, quad_uvs(), tex)


# FUN_00516500's quad: the +d edge (u 0.2) then the -d edge (u 0.8), d the
# perpendicular of the segment scaled to 2^(w-1) px. Empty for a zero-length line.
static func quad_points(a: Vector2, b: Vector2, w_log2: int) -> PackedVector2Array:
	var d := b - a
	if d.length_squared() <= 0.0:
		return PackedVector2Array()
	var half := float(1 << (w_log2 - 1))
	var perp := Vector2(d.y, -d.x).normalized() * half
	return PackedVector2Array([a + perp, b + perp, b - perp, a - perp])


static func segment_quad(a: Vector2, b: Vector2) -> PackedVector2Array:
	return quad_points(a, b, SEG_WIDTH_LOG2)


static func quad_uvs() -> PackedVector2Array:
	return PackedVector2Array([Vector2(TEX_U0, TEX_V), Vector2(TEX_U0, TEX_V),
		Vector2(TEX_U1, TEX_V), Vector2(TEX_U1, TEX_V)])


# The fraction of the quad's width that survives the alpha test at vertex alpha
# `va` (1.0 for a fork, SEG_ALPHA for a bolt segment): the middle row (v 0.5 is
# the seam of rows 15 and 16, which are equal) of the glow, bilinear across
# u 0.2..0.8, tested as texel alpha x va > 0x7f/255. Returns [lo, hi] as
# fractions of the width, [0, 0] if nothing survives.
static func surviving_band(va: float, samples := 960) -> Array:
	var lo := -1.0
	var hi := -1.0
	for k in range(samples):
		var f := (float(k) + 0.5) / float(samples)
		var tx := (TEX_U0 + (TEX_U1 - TEX_U0) * f) * 32.0 - 0.5
		var x0 := clampi(int(floor(tx)), 0, 31)
		var x1 := mini(x0 + 1, 31)
		var w := clampf(tx - float(x0), 0.0, 1.0)
		var al := lerpf(glow_texel(x0, 15).a, glow_texel(x1, 15).a, w)
		if al * va > float(ALPHA_REF) / 255.0:
			if lo < 0.0:
				lo = f
			hi = f
	if lo < 0.0:
		return [0.0, 0.0]
	return [lo, hi]


# Which look draws the bolt's segments as this screen-pixel quad: the Faithful
# (flat) stroke on the original-ribbon VFX. The Ascension glow look and its soft
# stroke keep the 3D ribbon.
static func segments_as_quads(stroke: String, glow_look: bool) -> bool:
	return stroke == "flat" and not glow_look


# The render RNG's draw, as every call site in FUN_00475350 inlines it.
static func rng_next(s: int) -> int:
	var v := (s * 9377 + 0x24df) & 0xffffffff
	return ((v >> 13) | (v << 19)) & 0xffffffff


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# FUN_00475350, every line it submits: [x1, y1, x2, y2, argb, log2 width,
# texture flag, bucket], plus the RNG afterwards and the global [0x5da07c]
# (the last alpha written; a child's write is never restored, so a parent's
# later steps carry the child's decayed alpha in their unused vertex alpha).
static func fork_lines(s: int, x: int, y: int, alpha: int, length: int,
		glob_alpha := 0) -> Dictionary:
	var lines: Array = []
	var st := {"seed": s & 0xffffffff, "glob": glob_alpha}
	_fork(st, lines, _s16(x), _s16(y), alpha & 0xff, length & 0xff)
	return {"lines": lines, "seed": st.seed, "glob": st.glob}


static func _fork(st: Dictionary, lines: Array, x: int, y: int, alpha: int,
		length: int) -> void:
	if length <= MIN_LEN:
		return
	st.seed = rng_next(int(st.seed))
	var side := int(st.seed) & 1
	st.seed = rng_next(int(st.seed))
	var half := length >> 1
	var n := half + int(st.seed) % half
	var a := ((alpha * 7) >> 3) & 0xff
	st.glob = a
	var steps := (n + 11) / 12
	for _s in range(steps):
		st.seed = rng_next(int(st.seed))
		var dx := int(st.seed) % SIDE_MOD
		if side == 0:
			dx = _s16(-dx)
		var argb := ((int(st.glob) << 24) | 0xffffff) & 0xffffffff
		lines.append([x, y, x + dx, y + STEP_PX, argb, WIDTH_LOG2, 0x992ff0, 2])
		x = _s16(x + dx)
		y = _s16(y + STEP_PX)
		st.seed = rng_next(int(st.seed))
		if (int(st.seed) & 3) == 0:
			_fork(st, lines, x, y, a, half)


# FUN_004b7de0's 32x32 glow, built as the engine builds it: texel (x, y) holds
# i = dx * dy, dx = x <= 15 ? x : 31 - x (likewise dy), through the ramp
# R = G = A = i, B = 0xc0 + (i >> 2), each kept to its top four bits (the
# device's A4R4G4B4 alpha format, docs/formats/ground-markers.md) and read back
# as n/15.
static func glow_texel(x: int, y: int) -> Color:
	var dx := x if x <= 15 else 31 - x
	var dy := y if y <= 15 else 31 - y
	var i := dx * dy
	var rg := float(i >> 4) / 15.0
	var bl := float(((0xc0 + (i >> 2)) & 0xff) >> 4) / 15.0
	return Color(rg, rg, bl, rg)


static func glow_texture() -> ImageTexture:
	if _tex == null:
		var img := Image.create(32, 32, false, Image.FORMAT_RGBA8)
		for y in range(32):
			for x in range(32):
				img.set_pixel(x, y, glow_texel(x, y))
		_tex = ImageTexture.create_from_image(img)
	return _tex
