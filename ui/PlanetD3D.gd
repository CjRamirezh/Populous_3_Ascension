extends RefCounted
#
# THE D3D PLANET-SELECT SCREEN'S GEOMETRY — pure functions, no scene.
# D3DPopTB.exe `0x4e3bc0` (the screen-space sphere tessellator), `0x4e35c0`
# (the per-vertex shade), `0x4e36c0` (the vertex writer), `0x4e3890` (the
# triangle zipper), `0x4e42b0` (the corona annulus) and `0x456164` (the orbit
# ring ribbon), decoded 2026-10-22: docs/formats/leftover-files.md, "The D3D
# planet-select screen", and the "Built" note at the end of that section.
# ui/PlanetSelect.gd draws what this builds; tests/run_tests.gd holds every
# function to the `dec4_d3d_body_draw` / `dec4_d3d_sphere_shade` fixtures,
# which are the exe's own routines run in Unicorn.
#
# Arithmetic note: the engine stores most intermediates as float32. `f32()`
# rounds a double to 24 bits (Veltkamp splitting) at the same stores, so the
# ring counts, the segment counts and the shade value land where the exe's do
# on the boundaries.

const PI32 := 3.1415927410125732
# 0x4e3450 fills the LOD table with PI * {1/5, 1/6, 1/7, 1/10, 1/12, 1/14,
# 1/15, 1/16, 1/17} (the constants at 0x58f7b8.., float32).
const LOD_DEN := [5.0, 6.0, 7.0, 10.0, 12.0, 14.0, 15.0, 16.0, 17.0]
const MAX_RINGS := 32                       # `cmp eax, 0x20`
const MAX_SEGS := 128                       # `cmp eax, 0x80`
const NOT_DRAWN_AT := 256.0                 # R >= 256 px: nothing (0x4e3c2f)
const SUN_SHIMMER := 0.03                   # 0x58f814
const SHIMMER_RATE := 0.00078125            # 0x58f810: (rand() % 127) * this

static var _lod: PackedFloat64Array = PackedFloat64Array()


static func f32(x: float) -> float:
	var t := x * 536870913.0                 # 2^29 + 1: keep 24 bits
	return t - (t - x)


static func lod_table() -> PackedFloat64Array:
	if _lod.is_empty():
		for d in LOD_DEN:
			_lod.append(f32(PI32 * f32(1.0 / float(d))))
	return _lod


# 0x4e3bc0's ring plan for a sphere of screen radius R: rings 1..N-1 at sphere
# angles k * (pi/2) / N, each with its own segment count; ring 0 is the centre.
# Returns [] when the routine draws nothing (R < 1, R >= 256, or N < 2).
# Each entry: {"theta": f, "r": f, "n": segments, "start": first vertex index}.
static func layout(R: float) -> Array:
	var ri := int(R)
	if ri < 1:
		return []
	var eb := 0
	var v := ri
	while v > 1:
		v >>= 1
		eb += 1
	if eb + 1 >= 9:
		return []
	var T := lod_table()
	var t := float(ri - (1 << eb)) / float(1 << eb)
	var st := f32(T[eb] + t * (T[eb + 1] - T[eb]))
	var a32 := f32((PI32 / st) * 2.0)
	var n := mini(MAX_RINGS, int(f32(1.2) / (PI32 * 2.0) * a32))
	var out := [{"theta": 0.0, "r": 0.0, "n": 1, "start": 0}]
	if n < 2:
		return []
	var dth := f32(PI32 * 0.5 / float(n))
	var th := dth
	var prev := 0.0
	var start := 1
	for _k in range(1, n):
		var s := f32(sin(th))
		var r := f32(s * R)
		var segs := mini(MAX_SEGS, int(PI32 * 2.0 * (r / (r - prev))))
		out.append({"theta": th, "r": r, "n": segs, "start": start})
		start += segs
		prev = r
		th = f32(th + dth)
	return out


# The accumulated float32 angle table of one ring (the zipper compares these).
static func ring_angles(n: int) -> PackedFloat64Array:
	var dphi := f32((PI32 / float(n)) * 2.0)
	var a := PackedFloat64Array([0.0])
	for _m in range(n):
		a.append(f32(a[a.size() - 1] + dphi))
	return a


# The whole sphere: vertex positions, the per-vertex (theta, screen direction)
# the texture mapping needs, and the triangle list. Vertex j of a ring is at
# (cx + r cos(a_j), cy - r sin(a_j)) (screen y down: counter-clockwise).
static func tessellate(cx: float, cy: float, R: float) -> Dictionary:
	var rg := layout(R)
	if rg.is_empty():
		return {}
	var pts := PackedVector2Array()
	var theta := PackedFloat64Array()
	var dir := PackedVector2Array()
	var angs: Array = []
	for ring in rg:
		var n := int(ring["n"])
		var ang := ring_angles(n)
		angs.append(ang)
		if n == 1 and float(ring["r"]) == 0.0:
			pts.append(Vector2(cx, cy))
			theta.append(0.0)
			dir.append(Vector2.ZERO)
			continue
		var r := float(ring["r"])
		for j in range(n):
			var c := cos(ang[j])
			var s := sin(ang[j])
			pts.append(Vector2(cx + r * c, cy - r * s))
			theta.append(float(ring["theta"]))
			dir.append(Vector2(c, -s))
	var idx := PackedInt32Array()
	for k in range(rg.size() - 1):
		var ni := int(rg[k]["n"])
		var no := int(rg[k + 1]["n"])
		var bi := int(rg[k]["start"])
		var bo := int(rg[k + 1]["start"])
		var ai: PackedFloat64Array = angs[k]
		var ao: PackedFloat64Array = angs[k + 1]
		var i := 0
		var j := 0
		while not (i == ni and j == no):
			var inner := false
			if i < ni:
				if j == no or (ni - i == 1 and no - j == 1):
					inner = true
				elif ni == 1:
					inner = (j == no - 1)
				else:
					inner = ai[i + 1] < ao[j + 1]
			if inner:
				idx.append(bi + (i + 1) % ni)
				idx.append(bo + j % no)
				idx.append(bi + i % ni)
				i += 1
			else:
				idx.append(bi + i % ni)
				idx.append(bo + (j + 1) % no)
				idx.append(bo + j % no)
				j += 1
	return {"pts": pts, "theta": theta, "dir": dir, "idx": idx, "rings": rg}


# 0x4e35c0: the vertex shade from the vertex's SCREEN position, 56..170.
static func shade(sx: float, sy: float, cx: float, cy: float, r: float) -> int:
	var inv := 1.0 / f32(r)
	var x := (f32(sx) - f32(cx)) * inv
	var y := (f32(sy) - f32(cy)) * inv
	var rr := x * x + y * y
	var z := sqrt(1.05 - rr)
	var d := z * f32(0.8) - f32(0.4) * y + f32(0.4) * x
	var d32 := f32(d)
	var spec := f32((d * d32) * (d * d32))
	var rim := f32((rr - f32(0.9)) * 4.0)
	if rim < 0.0:
		rim = 0.0
	var dp := f32(d32 * f32(0.4))
	if dp < f32(-0.2):
		dp = f32(-0.2)
	spec = f32(spec * f32(0.2))
	var v := int((((spec + dp) + rim) + f32(0.4)) * 170.0)
	return clampi(v, 56, 170)


# 0x4e36c0's colour: diffuse = grey 2*shade (255 above 127); on a device with
# Gouraud specular the excess 2*shade - 256 goes in the specular colour.
# Returns [diffuse grey 0..255, specular grey 0..255].
static func vertex_grey(s: int, gouraud_specular: bool) -> Array:
	var diff := 255 if s > 127 else 2 * s
	var spec := 0
	if gouraud_specular and s > 127:
		spec = 2 * s - 256
	return [diff, spec]


# The sphere's texture coordinate (0x4e36c0): u = U0 - s*theta*dx, v = V0 +
# s*theta*dy, (dx, dy) the vertex's screen direction from the centre.
static func sphere_uv(theta: float, dir: Vector2, u0: float, v0: float, scale: float) -> Vector2:
	return Vector2(u0 - scale * theta * dir.x, v0 + scale * theta * dir.y)


# The corona: the number of segments is int(2 pi / step) of the same LOD step
# as the sphere (fixture: 29 for R = 60, 32 for R = 140), pairs k = 0..N at
# screen angle (k + 1) * 2 pi / N, clockwise on screen. Returns
# {"n": N} or {} when nothing is drawn.
static func corona_segments(R: float) -> int:
	var ri := int(R)
	if ri < 1:
		return 0
	var eb := 0
	var v := ri
	while v > 1:
		v >>= 1
		eb += 1
	if eb + 1 >= 9:
		return 0
	var T := lod_table()
	var t := float(ri - (1 << eb)) / float(1 << eb)
	var st := f32(T[eb] + t * (T[eb + 1] - T[eb]))
	var a32 := f32((PI32 / st) * 2.0)
	return int(a32)


# One annulus strip: vertex pairs (inner, outer) at radius r_in / r_out.
# Returns {"pts", "idx"}; indices as the exe emits them (0x4e42b0):
# (2k, 2k+1, 2k+2) and (2k+1, 2k+3, 2k+2).
static func annulus(cx: float, cy: float, r_in: float, r_out: float, n: int) -> Dictionary:
	var pts := PackedVector2Array()
	var idx := PackedInt32Array()
	if n < 1:
		return {"pts": pts, "idx": idx}
	var dphi := PI32 * 2.0 / float(n)
	for k in range(n + 1):
		var a := float(k + 1) * dphi
		var c := cos(a)
		var s := sin(a)
		pts.append(Vector2(cx + r_in * c, cy + r_in * s))
		pts.append(Vector2(cx + r_out * c, cy + r_out * s))
	for k in range(n):
		idx.append_array(PackedInt32Array([2 * k, 2 * k + 1, 2 * k + 2,
			2 * k + 1, 2 * k + 3, 2 * k + 2]))
	return {"pts": pts, "idx": idx}


# --- the orbit ring ribbon (0x456164) ----------------------------------------
const RING_BAND := [0.0078125, 0.2578125, 0.5078125]    # ring state 0 / 1 / 2
const RING_V_LO := 0.0625                               # 0x58f408
const RING_V_HI := 0.171875                             # 0x58f404 - 0x58f408
const RING_U := 0.3
const RING_Z_FADE := 0x7cf                              # grey fade clamp / 2000

# Per-point grey: 255 - ((min(round(z), 1999) << 8) / 2000).
static func ring_grey(z: float) -> int:
	var zi := clampi(roundi(z), 0, RING_Z_FADE)
	return 255 - (zi << 8) / 2000


# The ribbon vertices for one ring. `q` holds the PROJECTED loop (101 entries,
# the 100 points then point 0 again; Vector3(sx, sy, z), z <= 0 = culled),
# `focal` the projection's focal length. Returns {"pts", "uv", "grey", "quads"}:
# two vertices per entry (A = point - side at index 2i, B = point + side at
# 2i + 1), and `quads` lists the i whose two ends are both in front of the eye.
static func ribbon(q: Array, state: int, focal: float) -> Dictionary:
	var n := q.size() - 1
	var pts := PackedVector2Array()
	var uv := PackedVector2Array()
	var grey := PackedInt32Array()
	var band: float = RING_BAND[clampi(state, 0, 2)]
	var v_lo := band + RING_V_LO
	var v_hi := band + RING_V_HI
	for i in range(n + 1):
		var cur := i if i < n else 0
		var nxt := cur + 1
		if nxt >= n:
			nxt = 0
		var prv := cur - 1
		if prv < 0:
			prv = n - 1
		var p: Vector3 = q[cur]
		var pn: Vector3 = q[nxt]
		var pp: Vector3 = q[prv]
		var sy := pn.y - pp.y
		var sx := -(pn.x - pp.x)
		var a := absf(sy)
		var b := absf(sx)
		var est := (a * 0.5 + b) if b >= a else (b * 0.5 + a)
		var hw := focal / p.z if p.z != 0.0 else 0.0
		if est != 0.0 and hw != 0.0:
			var f := hw / est
			sy *= f
			sx *= f
		else:
			sy = 0.0
			sx = 0.0
		var g := ring_grey(p.z)
		var base := Vector2(p.x, p.y)
		var off := Vector2(sy, sx)               # (x += [0x94], y += [0x98])
		pts.append(base - off)
		pts.append(base + off)
		grey.append(g)
		grey.append(g)
		if hw > 1.0:
			uv.append(Vector2(RING_U, v_lo))
			uv.append(Vector2(RING_U, v_hi))
		else:
			var mid := (v_lo + v_hi) * 0.5
			uv.append(Vector2(RING_U, mid))
			uv.append(Vector2(RING_U, mid))
	var quads := PackedInt32Array()
	for i in range(n):
		var nxt := i + 1 if i + 1 < n else 0
		if (q[i] as Vector3).z > 0.0 and (q[nxt] as Vector3).z > 0.0:
			quads.append(i)
	return {"pts": pts, "uv": uv, "grey": grey, "quads": quads}


# --- depth: what hides a ring behind a body ----------------------------------
#
# DECODED 2026-10-25 (docs/formats/leftover-files.md, "The D3D frame: ... a
# body's depth"). The frame is z-buffered and every body is drawn before any
# ring (0x455810 walks the object table in creation order), so whether a ring
# shows over a planet is decided per pixel by the depth the BODY wrote.
#
# The body's two depth arguments (0x455810 case 5, 0x4567fe..0x456a41): the
# object's local frame is radius * Ry(0) * Rx(90 deg) * Rz(spin) (+0x5c the
# radius, angles +0x4c/+0x44/+0x48 set by 0x456b80 to 0 / 90 / 0, the spin
# +0x48 advancing 1.5 a frame), so its local -z axis is world UP; the routine
# takes the view depth of the centre, z = f.(c - eye), and of the local
# point (0,0,-1)*radius — the top pole — z2 = z + radius * f.y (0x45699d:
# `fld [M col3 . f]; fchs; fadd z`), cut to -1 when <= 10.0 (0x58f3e8). It
# passes z2 and z - z2 (each * 2^-14) to 0x429350.
# Returns [z2, dz] in world depth units (the 2^-14 scale dropped).
static func body_depth(z_centre: float, radius: float, fwd_y: float) -> Array:
	var z2 := z_centre + radius * fwd_y
	if z2 <= 10.0:
		z2 = -1.0
	return [z2, z_centre - z2]


# 0x4e3bc0: every sphere vertex at screen distance rho from the centre carries
# sz = z2 + dz * rho / R (held to dec4_d3d_body_draw: centre z2, edge ring
# z2 + dz * sin(theta_edge)); between vertices the card interpolates it
# linearly. The sun's corona annuli (0x4e42b0) go down after the sphere at
# sz = z2 flat, with z WRITE still on and alpha test off, so even their
# transparent fringe writes z2 over 0.8 R .. 1.2 R. Returns the depth a body
# left at that pixel, or INF where it wrote nothing. `cover` is the radius of
# the sphere's outermost tessellated ring (the drawn disc stops there).
static func occluder_depth(rho: float, R: float, cover: float, z2: float,
		dz: float, corona: bool) -> float:
	var d := INF
	if rho <= cover:
		d = z2 + dz * rho / R
	if corona and rho >= 0.8 * R and rho <= 1.2 * R:
		d = minf(d, z2)
	return d


# The drawn disc's radius: the last ring of `layout(R)` (0.92 - 0.96 R).
static func cover_radius(R: float) -> float:
	var lay := layout(R)
	if lay.is_empty():
		return 0.0
	return float(lay[lay.size() - 1]["r"])


# D3D's default ZFUNC is LESSEQUAL and the planet screen never sets render
# state 23, so a ring fragment survives where its depth <= the body's.
static func ring_visible(ring_z: float, body_z: float) -> bool:
	return ring_z <= body_z
