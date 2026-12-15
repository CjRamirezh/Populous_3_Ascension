extends RefCounted
#
# THE DRAG-SELECT BAND, in the engine's own arithmetic.
# docs/engine/unmapped/0x401000-0x460000.md D8 and docs/formats/ground-markers.md
# section 12; every routine here is held to D3DPopTB.exe's own execution by
# `test_engine_oracle` (gamedata/oracle/drag_band.json, tools/oracle_cases.py).
#
# WHAT THE ENGINE DOES. Mouse mode 9 is the drag. Pressing issues local command
# 0x6a (anchor = the pressed cell); every frame in mode 9 command 0x6b moves the
# band's far CORNER to the cell under the pointer; release is 0x6c, which sends
# ONE synced command (0x6d, or 0x79 when a modifier is down) carrying the
# anchor and a packed (bearing, heading, distance). Three consumers read the
# same two points:
#   * the DRAWER (0x422fc0) builds a camera-aligned rotated rectangle from them
#     and drapes it on the ground;
#   * the SELECTION (0x4449d0) rebuilds the rectangle from the PACKED command —
#     so it is quantised: bearing and heading to 2/2048, distance to 8 units —
#     and tests each thing's position against the rectangle's two triangles;
#   * the LIGHT BEAM (0x474870) takes the rectangle's leftmost and rightmost
#     screen corners.
#
# UNITS. Positions are 16-bit words, 512 to a cell, wrapping at 0x10000. Angles
# are 2048 to a turn. `grid_to_engine` is the one place a render-grid
# coordinate G becomes a word: G = (word - 256) / 512, the relation
# Main._draw_fighter already draws every unit with.
#
# THE RECTANGLE (0x4440a0). The camera-aligned rectangle whose DIAGONAL runs
# from the anchor along `heading` for `dist`. Its sides lie along the camera's
# screen-right (cos b, -sin b) and forward (sin b, cos b) on the grid, so it is
# a rectangle on screen whatever the bearing. Corners p0 = anchor, p1 along
# screen-right, p2 = the far corner, p3 along forward; p1 and p3 swap if the
# winding comes out the wrong way round.
#
# The drawer's MESH (template 0x423390, vertex pool 0x423700, boundary links
# 0x423e80, edge cutting 0x424320, polygon sort 0x424ab0, fan 0x424900) is
# ported in sim/DragBandMesh.gd and drawn under Settings.drag_fill "mesh";
# "shader" evaluates the band per fragment instead (ground-markers.md 12.6,
# 12.10).

const EnginePhysics = preload("res://sim/EnginePhysics.gd")
const SpellRange = preload("res://sim/SpellRange.gd")
const Census = preload("res://sim/Census.gd")

const WRAP := 0x10000
const MAX_REACH := 0x2800      # 0x443ece: 20 cells either way, per camera axis
const SMALL_SQ := 0x400        # 0x4232b2/0x4232cb: SQUARED sides at or under this draw no edge layer


# --- units ---------------------------------------------------------------------

static func grid_to_engine(g: float) -> int:
	return int(round(g * 512.0 + 256.0)) & 0xffff


# --- 0x443d30 command 0x6b: the far corner ---------------------------------------

# The corner the band is built to: the raw cursor corner when the diagonal's
# camera-frame components are within 0x2800 each, otherwise the anchor moved
# along the camera's right by the clamped u and along its forward-back axis by
# the clamped v (the polar moves at 0x443f2e / 0x443f3f).
static func clamp_corner(ax: int, ay: int, cx: int, cy: int, bearing: int) -> Vector2i:
	var dx := EnginePhysics.s16(cx - ax)
	var dy := EnginePhysics.s16(cy - ay)
	var heading := EnginePhysics.atan_engine(dx, -dy) & 0x7ff
	var dist := SpellRange.distance(ax, ay, cx, cy)
	var th := (heading - bearing - 0x200) & 0x7ff
	var u := (dist * EnginePhysics.cos16(th)) >> 16
	var v := (dist * EnginePhysics.sin16(th)) >> 16
	if absi(u) <= MAX_REACH and absi(v) <= MAX_REACH:
		return Vector2i(cx & 0xffff, cy & 0xffff)
	var au := mini(absi(u), MAX_REACH)
	var av := mini(absi(v), MAX_REACH)
	if u <= 0:
		au = -au
	if v <= 0:
		av = -av
	var p := EnginePhysics.move(ax, ay, (bearing + 0x200) & 0x7ff, au)
	return EnginePhysics.move(p.x, p.y, (bearing + 0x400) & 0x7ff, av)


# --- the heading and distance between the two points ---------------------------------

static func heading_of(ax: int, ay: int, cx: int, cy: int) -> int:
	return EnginePhysics.atan_engine(EnginePhysics.s16(cx - ax),
		-EnginePhysics.s16(cy - ay)) & 0x7ff


static func dist_of(ax: int, ay: int, cx: int, cy: int) -> int:
	return SpellRange.distance(ax, ay, cx, cy)


# --- 0x443d30 command 0x6c: the packed release ------------------------------------

# `(dist / 8) << 20 | (heading / 2) << 10 | (bearing / 2) & 0x3ff`, the third
# argument of the synced command (0x444000..0x44406a). `bearing` is the camera
# record's +0x32.
static func pack(bearing: int, heading: int, dist: int) -> int:
	return (((dist + (7 if dist < 0 else 0)) >> 3) << 20) \
		| (((heading >> 1) << 10) & 0xffc00) | ((bearing >> 1) & 0x3ff)


# What 0x4449d0 recovers (0x4449f7..0x444a30): bearing and heading are
# doubled back, the distance is a multiple of 8.
static func unpack(packed: int) -> Vector3i:
	return Vector3i((packed & 0x3ff) * 2, ((packed & 0xffc00) >> 10) * 2,
		(packed >> 20) << 3)


# The synced command id: 0x79 when the press or the release carried the
# modifier, else 0x6d (0x443f77..0x443f94).
static func release_cmd(modifier: bool) -> int:
	return 0x79 if modifier else 0x6d


# --- 0x4440a0: the rotated rectangle ---------------------------------------------------

# Eight words: x0 y0 x1 y1 x2 y2 x3 y3.
static func rect(ax: int, ay: int, bearing: int, heading: int, dist: int) -> PackedInt32Array:
	var far := EnginePhysics.move(ax, ay, heading, dist)
	var b1 := (heading - bearing - 0x200) & 0x7ff
	var e := (0x200 - bearing) & 0x7ff
	var a_ := (dist * EnginePhysics.cos16(b1)) >> 16
	var b_ := (dist * EnginePhysics.sin16(b1)) >> 16
	var p := (a_ * EnginePhysics.sin16(e)) >> 16
	var q := (a_ * EnginePhysics.cos16(e)) >> 16
	var r := (b_ * EnginePhysics.cos16(e)) >> 16
	var s := (b_ * EnginePhysics.sin16(e)) >> 16
	var out := PackedInt32Array([ax & 0xffff, ay & 0xffff,
		(ax + p) & 0xffff, (ay - q) & 0xffff,
		far.x, far.y,
		(ax - r) & 0xffff, (ay - s) & 0xffff])
	# 0x44421f..0x44425a: with the corners unwrapped (0x444430), a positive
	# cross product of (p1 - p0) and (p2 - p1) swaps p1 and p3.
	var rc := records(out)
	var x0: int = rc[0][2]
	var y0: int = rc[0][3]
	var x1: int = rc[1][2]
	var y1: int = rc[1][3]
	var x2: int = rc[2][2]
	var y2: int = rc[2][3]
	if (x1 - x2) * (y1 - y0) + (y2 - y1) * (x1 - x0) > 0:
		var tx := out[2]
		var ty := out[3]
		out[2] = out[6]
		out[3] = out[7]
		out[6] = tx
		out[7] = ty
	return out


# --- 0x444270: the grid-aligned bounding quad --------------------------------------------

# Min x/y corner minus 8 then max, as x0 y0 x1 y1 x2 y2 x3 y3. The selection
# sweeps the cells under it; the rectangle itself is what a thing is tested
# against.
static func quad(rc: PackedInt32Array, bearing: int) -> PackedInt32Array:
	var dx := EnginePhysics.s16(rc[4] - rc[0])
	var dy := EnginePhysics.s16(rc[5] - rc[1])
	var ang := EnginePhysics.atan_engine(dx, -dy) & 0x7ff
	var k := 0
	for i in range(3):
		if ((ang - ((bearing + 0x200 * i) & 0x7ff)) & 0x7ff) < 0x200:
			k = i
			break
		k = 3 if i == 2 else k
	var r := bearing >> 9
	var c := (-(k + r)) & 3
	var d := (-1 - r - k) & 3
	var xa := _sx(rc[((c + 2) & 3) * 2])
	var xb := _sx(rc[c * 2]) - 8
	var ya := _sx(rc[d * 2 + 1]) - 8
	var yb := _sx(rc[((d + 2) & 3) * 2 + 1])
	return PackedInt32Array([xb & 0xffff, ya & 0xffff, xa & 0xffff, ya & 0xffff,
		xa & 0xffff, yb & 0xffff, xb & 0xffff, yb & 0xffff])


static func _sx(w: int) -> int:
	w &= 0xffff
	return w - 0x10000 if w >= 0x8000 else w


# --- 0x444430: the four corners as unwrapped records ---------------------------------------

# Each record is [flag_x, flag_y, x, y]: the corner as unsigned dwords, with the
# lower of any two corners more than 0x8000 apart on an axis moved up by 0x10000
# and flagged. The flag stops a corner being moved twice.
static func records(rc: PackedInt32Array) -> Array:
	var r: Array = []
	for i in range(4):
		r.append([0, 0, rc[i * 2] & 0xffff, rc[i * 2 + 1] & 0xffff])
	for i in range(4):
		if r[i][0] == 0:
			for j in range(i):
				if r[j][0] == 0 and absi(r[j][2] - r[i][2]) > 0x8000:
					var t: int = i if r[j][2] >= r[i][2] else j
					r[t][2] += WRAP
					r[t][0] = 1
	for i in range(4):
		if r[i][1] == 0:
			for j in range(i):
				if r[j][1] == 0 and absi(r[j][3] - r[i][3]) > 0x8000:
					var t: int = i if r[j][3] >= r[i][3] else j
					r[t][3] += WRAP
					r[t][1] = 1
	return r


# --- 0x4445d0: is a position inside the band? --------------------------------------------------

# Two triangles, (0, 2, 1) then (0, 3, 2), an edge function per side, boundary
# inclusive. A flagged (unwrapped) corner is retried with the point moved up by
# 0x10000 on that axis — x, y, then both — so a band across the seam still
# catches what stands on either side of it.
static func contains(r: Array, px: int, py: int) -> bool:
	px &= 0xffff
	py &= 0xffff
	if r[0][2] == r[1][2] and r[2][2] == r[1][2] and r[0][3] == r[1][3] \
			and r[2][3] == r[1][3]:
		# A band with no extent: only its own point is in it (0x4445fe..0x44461c).
		return px == r[0][2] and py == r[0][3]
	var fx_any: bool = r[0][0] != 0 or r[2][0] != 0
	var fy_any: bool = r[0][1] != 0 or r[2][1] != 0
	for t in range(2):
		var b: Array = r[2] if t == 0 else r[3]
		var c: Array = r[1] if t == 0 else r[2]
		var a: Array = r[0]
		# The flags the engine reads here: the third vertex's for the first
		# triangle, the second's for the next (0x44467c..0x4446ab).
		var fxc: bool = (r[1][0] if t == 0 else r[3][0]) != 0
		var fyc: bool = (r[1][1] if t == 0 else r[3][1]) != 0
		if _in_tri(a, b, c, px, py):
			return true
		if (fx_any or fxc) and _in_tri(a, b, c, px + WRAP, py):
			return true
		if (fy_any or fyc) and _in_tri(a, b, c, px, py + WRAP):
			return true
		if (fx_any or fxc) and (fy_any or fyc) and _in_tri(a, b, c, px + WRAP, py + WRAP):
			return true
	return false


static func _in_tri(a: Array, b: Array, c: Array, px: int, py: int) -> bool:
	if (b[2] - a[2]) * (py - b[3]) + (a[3] - b[3]) * (px - b[2]) < 0:
		return false
	if (c[2] - b[2]) * (py - c[3]) + (b[3] - c[3]) * (px - c[2]) < 0:
		return false
	return (a[2] - c[2]) * (py - a[3]) + (c[3] - a[3]) * (px - a[2]) >= 0


# --- the whole selection, as the synced command runs it -----------------------------------------

# What 0x4449d0 tests against: the records of the rectangle rebuilt from a
# packed release.
static func selection_records(ax: int, ay: int, packed: int) -> Array:
	var u := unpack(packed)
	return records(rect(ax, ay, u.x, u.y, u.z))


# --- the drawn band, for the renderer ---------------------------------------------------------------

# The UNQUANTISED rectangle the drawer builds each frame (0x4230cf..0x423150):
# the player's own bearing, the exact heading and distance. Returns
# {rect, heading, dist, w, h, small}; w and h are the side lengths (|A|, |B|,
# 0x424ef4..0x424f36). `small` is the 0x4232aa test that clears the band's
# +0x9d byte, which gates the drawer's edge layer (0x423b96): the SQUARED
# distances p0-p1 and p1-p2 (FUN_00450450, not 0x4503f0) must both exceed 0x400
# - sides of more than 32 units, a sixteenth of a cell - or only the plain fill
# is emitted.
static func band(ax: int, ay: int, cx: int, cy: int, bearing: int) -> Dictionary:
	var heading := heading_of(ax, ay, cx, cy)
	var dist := dist_of(ax, ay, cx, cy)
	var rc := rect(ax, ay, bearing, heading, dist)
	var b1 := (heading - bearing - 0x200) & 0x7ff
	var w := absi((dist * EnginePhysics.cos16(b1)) >> 16)
	var h := absi((dist * EnginePhysics.sin16(b1)) >> 16)
	var s01 := Census.sq_dist(rc[0], rc[1], rc[2], rc[3])
	var s12 := Census.sq_dist(rc[2], rc[3], rc[4], rc[5])
	return {"rect": rc, "heading": heading, "dist": dist, "w": w, "h": h,
		"small": s01 <= SMALL_SQ or s12 <= SMALL_SQ}


# --- the EDGE LAYER: display-list opcode 0x1c ------------------------------------------------------
#
# (ground-markers.md section 12.8.) The emitter (0x423bbe..0x423e5a) runs per
# triangle of the cut mesh, after its fill, only when the band is not `small`.
# Each mesh vertex carries side bits 0x100..0x800 and corner bits
# 0x1000..0x8000 from FUN_00425060, rotated by the drag's camera-frame
# quadrant (band +0x9c, 0x4230e2..0x423133) so that bit 0x100 is always the
# side lowest on screen, 0x200 the left, 0x400 the top, 0x800 the right, and
# corner 0x1000 the lower-left, 0x2000 upper-left, 0x4000 upper-right, 0x8000
# lower-right. For each side bit two of the triangle's vertices share, one
# item of kind 0 (+0x2f) with those two screen vertices and side index +0x2e;
# for each corner bit a vertex holds, one item of kind 1 with that vertex,
# and the bit is cleared so a corner is drawn once.
#
# The drawer (0x46b745..0x46c083, run in Unicorn: oracle `drag_edge_1c`) turns
# each item into a screen quad of two triangles, white (shade 0x20), blend
# flags 0x82, on BL320 tile 23 (sides) or 31 (corners), K = 8.0 SCREEN pixels
# (float 0x58f484):
#
#   side:    A (0, .5)  B (1, .5)  B+d (1, 1)  A+d (0, 1)
#            d = (0,+K) / (-K,0) / (0,-K) / (+K,0) for side 0 / 1 / 2 / 3
#   corner:  P (0, .5)  P+e (1, .5)  P+e+f (1, 1)  P+f (0, 1)
#            (e, f) = ((0,+K), (-K,0)) / ((-K,0), (0,-K)) / ((0,-K), (+K,0)) /
#                     ((+K,0), (0,+K)) for corner 0 / 1 / 2 / 3
#
# triangles (q0, q1, q2) and (q0, q2, q3). Screen y runs DOWN.
const EDGE_K_PX := 8.0
const EDGE_TILE := 23
const CORNER_TILE := 31

# The FILL item (opcode 0x1b, 0x4239a7..0x423b92): BL320 tile 15 with UVs
# (0,0) (1,1) (0,1) - u, v as 16.16 `(1 << 21) - 1` - when BOTH band sides
# (+0x64 |A|, +0x68 |B|, written by 0x424eb0) are non-zero; tile 0 and all-zero
# UVs otherwise (0x423a89). A zero side is a zero-area band, so the tile-0
# branch never shows a pixel; it is held anyway (oracle wp12_band_emit).
# Those two sides are the ONLY consumers of 0x424eb0's work: the per-vertex
# band-frame distances it stores at vertex +0x14 / +0x1c are read by nothing
# (the emitter reads +0x8, +0xc, +0x10, +0x18 only; 0x424d30 copies them into
# the beam records, whose +0x14 / +0x1c nobody reads). docs/formats/
# ground-markers.md 12.5.
const FILL_TILE := 15
const FILL_UV_MAX := 0x1fffff


static func fill_tile_uvs(side_a: int, side_b: int) -> Array:
	if side_a != 0 and side_b != 0:
		return [FILL_TILE, [0, 0, FILL_UV_MAX, FILL_UV_MAX, 0, FILL_UV_MAX]]
	return [0, [0, 0, 0, 0, 0, 0]]


# FUN_00423900's per-triangle work, ported for the oracle (our band is a
# terrain-shader departure, 12.6, so nothing on screen calls this yet; it is
# what a port of the engine mesh would emit per triangle). `verts` are three
# Dictionaries {z (vertex +8, view depth), sx, sy (+0xc/+0x10 screen floats),
# flags (+0x18)}; the corner bits it consumes are CLEARED in them, as the
# engine clears them in the pool so a shared corner is drawn once. Returns
# the items in emission order: [0x1b, bucket, tile, uvs, backface, [3 pts]]
# and [0x1c, bucket, kind, index, [1 or 2 pts]]. view = (W, H) words
# [0x87ca90]/[0x87ca92]. Held by oracle wp12_band_emit.
const OFF_LAND := 0x80          # vertex flag: cell class not solid (0x42386c, table 0x5aa328 bit 1)
const BUCKET_MAX := 0xe00


# 0x46daa0: culled only when all three vertices share an outcode. x < 0 (a set
# sign bit, so -0.0 is not "left"), x >= W, y >= H. There is no top outcode.
static func emit_visible(verts: Array, view: Vector2i) -> bool:
	var common := 0x16
	for v in verts:
		var c := 0
		var x: float = v["sx"]
		if x < 0.0:
			c = 2
		elif float(view.x) <= x:
			c = 4
		if float(view.y) <= float(v["sy"]):
			c |= 0x10
		common &= c
	return common == 0


# 0x4239c7..0x423a23: the deepest vertex (+0x7000), less 0x160, then a signed
# /16 clamped to 0..0xe00 (under 0x40 is bucket 0); an off-land vertex pulls the
# triangle 13 buckets NEARER (drawn later), floored at 0.
static func emit_bucket(verts: Array) -> int:
	var m: int = int(verts[0]["z"]) + 0x7000
	for i in [1, 2]:
		m = maxi(m, int(verts[i]["z"]) + 0x7000)
	m -= 0x160
	var b := 0
	if m >= 0x40:
		b = mini(m >> 4, BUCKET_MAX)      # m >= 0x40 here, so the signed bias is 0
	for v in verts:
		if int(v["flags"]) & OFF_LAND:
			return maxi(b - 0xd, 0)
	return b


# 0x46dbb0 against 0.0 (float 0x58f138): a fill whose screen cross product is
# <= 0 is flagged +0x43 and the 0x1b drawer skips it (0x46b30d) - the band is
# one-sided.
static func emit_backface(verts: Array) -> bool:
	var ax: float = verts[1]["sx"] - verts[0]["sx"]
	var ay: float = verts[1]["sy"] - verts[0]["sy"]
	var bx: float = verts[2]["sx"] - verts[1]["sx"]
	var by: float = verts[2]["sy"] - verts[1]["sy"]
	return ax * by - ay * bx <= 0.0


static func emit_triangle(verts: Array, side_a: int, side_b: int, small: bool, view: Vector2i) -> Array:
	var out: Array = []
	if not emit_visible(verts, view):
		return out
	var b := emit_bucket(verts)
	var pts: Array = []
	for v in verts:
		pts.append(Vector2(v["sx"], v["sy"]))
	var tu := fill_tile_uvs(side_a, side_b)
	var back := emit_backface(verts)
	out.append([0x1b, b, tu[0], tu[1], back, pts])
	if small or (back and b > 0x8c0):
		return out
	var s: Array = []
	var c: Array = []
	for v in verts:
		s.append(int(v["flags"]) & 0xf00)
		c.append(int(v["flags"]) & 0xf000)
	# 0x423c11: the side pass runs only if vertex 0 or 1 holds a side bit
	if s[0] != 0 or s[1] != 0:
		for i in range(4):
			var bit := 0x100 << i
			var e0: int = s[0] & bit
			var e1: int = s[1] & bit
			var e2: int = s[2] & bit
			var pair := 0
			if e0 != 0 and e1 == e0:
				pair = 1
			elif e0 != 0 and e2 == e0:
				pair = 2
			elif e1 != 0 and e1 == e2:
				pair = 3
			if pair == 1:
				out.append([0x1c, b, 0, i, [pts[0], pts[1]]])
			elif pair == 2:
				out.append([0x1c, b, 0, i, [pts[0], pts[2]]])
			elif pair == 3:
				out.append([0x1c, b, 0, i, [pts[1], pts[2]]])
	# 0x423d55: corner squares one bucket band nearer (depth - 8), the bit cleared
	for j in range(3):
		if c[j] == 0:
			continue
		for i in range(4):
			var bit := 0x1000 << i
			if c[j] & bit:
				out.append([0x1c, maxi(b - 8, 0), 1, i, [pts[j]]])
				verts[j]["flags"] = int(verts[j]["flags"]) & ~bit
	return out


static func edge_item_quad(kind: int, idx: int, a: Vector2, b: Vector2) -> Array:
	var k := EDGE_K_PX
	var q: Array = []
	if kind == 0:
		var d: Vector2 = [Vector2(0, k), Vector2(-k, 0), Vector2(0, -k), Vector2(k, 0)][idx & 3]
		q = [[a, Vector2(0, 0.5)], [b, Vector2(1, 0.5)], [b + d, Vector2(1, 1)], [a + d, Vector2(0, 1)]]
	else:
		var e: Vector2 = [Vector2(0, k), Vector2(-k, 0), Vector2(0, -k), Vector2(k, 0)][idx & 3]
		var f: Vector2 = [Vector2(-k, 0), Vector2(0, -k), Vector2(k, 0), Vector2(0, k)][idx & 3]
		q = [[a, Vector2(0, 0.5)], [a + e, Vector2(1, 0.5)], [a + e + f, Vector2(1, 1)], [a + f, Vector2(0, 1)]]
	return [[q[0], q[1], q[2]], [q[0], q[2], q[3]]]


# Which way a corner square's u runs, from the corner's screen offset to the
# band's centre-of-corners (y down): along x for upper-left (-, -) and
# lower-right (+, +), along y for the other two — the four cases above.
static func corner_u_along_x(off: Vector2) -> bool:
	return off.x * off.y > 0.0
