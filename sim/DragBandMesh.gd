extends RefCounted
# The drag-select band's ground-following MESH, as the original builds it
# every frame in FUN_00422fc0 (D3DPopTB.exe). Decode: docs/formats/
# ground-markers.md section 12.10; held field for field (vertex pool, triangle
# template, polygons, fan) by oracle `wp12_band_mesh`, which runs the engine's
# own builder in Unicorn.
#
# The engine does not drape a rectangle over the terrain. It
#   1. lays a TEMPLATE of four triangles per map cell (corner, corner, centre)
#      over the band's bounding quad and makes a vertex at every cell corner
#      and cell centre that lies inside the band (FUN_00423390);
#   2. adds the band's four corners as vertices (FUN_00423e80) and cuts each
#      side at every terrain line it crosses - grid lines x and y = k * 0x200
#      and both diagonal families (FUN_00424320);
#   3. turns every template triangle a boundary point touches into a POLYGON
#      of up to seven vertices (its inside corners plus the boundary points),
#      sorts each polygon by angle round its centroid (FUN_00424ab0) and fans
#      it from its first vertex (FUN_00424900).
# Whole template triangles (all three corners inside, none touched) are drawn
# as they are; the fans fill the rim. Every vertex sits ON the terrain (cell
# altitude at a lattice corner, the bilinear sampler elsewhere), so the mesh
# follows the ground's own triangles.
#
# This class mirrors the engine's arrays one to one - a 1-based vertex pool
# (cap 0x7ce), a template list of 16-bit triangle words where a negative first
# word marks "now polygon n", a polygon table of seven words each (cap 0x18f)
# - because the arithmetic only reproduces exactly with the same quirks: cell
# indices that run off a row end without wrapping, a float32 slope with 53-bit
# intermediates in the cutter, a `+0x1fe` round-up on the diagonals, and
# truncating `_ftol` (0x55bc54) everywhere.
#
# Inputs are ENGINE units (0..0xffff, 0x200 a cell). `ground` is
# Callable(x, y) -> FUN_0044e940; `cell_alt` Callable(cx, cy) -> the cell's
# altitude word; `solid` Callable(cx, cy) -> bool, flag 1 of the class table
# 0x5aa328 (a vertex over a non-solid cell gets flag 0x80, which the emitter
# turns into a 13-bucket depth pull).

const DragBand = preload("res://sim/DragBand.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")

const POOL_CAP := 0x7ce            # 0x4237bb
const POLY_CAP := 0x18f            # 0x4241d7
const FAN_CAP := 0x15df            # 0x42494b
const LIST_TRIS := 0x15e0          # the cleared template, 0x20d0 dwords (0x423019)
const OFF_LAND := 0x80

# Results, in the engine's own layout.
var pool: Array = []               # [x, alt, z, flags], index i+1 in the engine
var tris := PackedInt32Array()     # LIST_TRIS * 3 signed 16-bit words
var template_count := 0            # [0x6513e0] = nx * ny * 4
var polys: Array = []              # PackedInt32Array(7), polygon i+1
var fan_count := 0                 # [0x6513ec] after FUN_00424900
var fan_overflow := false
var nx := 0                        # band +0x5c
var ny := 0                        # band +0x60
var quadrant := 0                  # band +0x9c
var small := false                 # band +0x9d cleared
var corner_index := PackedInt32Array([0, 0, 0, 0])   # band +0x6c..+0x78
var side_flags := PackedInt32Array([0, 0, 0, 0])     # band +0x7c..+0x88
var corner_flags := PackedInt32Array([0, 0, 0, 0])   # band +0x8c..+0x98
var rect := PackedInt32Array()     # band +0x30
var quad := PackedInt32Array()     # band +0x40
var records: Array = []            # band +0x00
var template_tris := PackedInt32Array()   # the template as the first emit sees it

var _ground: Callable
var _cell_alt: Callable
var _solid: Callable


static func s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


static func s32(v: int) -> int:
	v &= 0xffffffff
	return v - 0x100000000 if v >= 0x80000000 else v


static func f32(v: float) -> float:
	var a := PackedFloat32Array([v])
	return a[0]


# The whole builder, FUN_00422fc0 up to the projection loop (0x4232e3), then
# the fan (FUN_00424900, which the engine runs after the first emit).
func build(ax: int, ay: int, cx: int, cy: int, bearing: int, ground: Callable,
		cell_alt: Callable, solid: Callable) -> void:
	_ground = ground
	_cell_alt = cell_alt
	_solid = solid
	pool = []
	polys = []
	tris = PackedInt32Array()
	tris.resize(LIST_TRIS * 3)
	fan_count = 0
	fan_overflow = false
	bearing &= 0x7ff
	var b: Dictionary = DragBand.band(ax, ay, cx, cy, bearing)
	var heading: int = b["heading"]
	rect = b["rect"]
	small = b["small"]
	# 0x4230d1..0x423133: the drag's quadrant in the camera frame
	quadrant = 3
	for c in range(3):
		if quadrant_test(heading, (bearing + 0x200 * c) & 0x7ff):
			quadrant = c
			break
	quad = DragBand.quad(rect, bearing)
	_grid()
	# FUN_00425060: side and corner codes on corners rotated by the quadrant
	var arr := PackedInt32Array()
	for k in range(4):
		arr.append((k - quadrant) & 3)
	side_flags[arr[0]] = 0x200
	side_flags[arr[1]] = 0x400
	side_flags[arr[2]] = 0x800
	side_flags[arr[3]] = 0x100
	corner_flags[arr[0]] = 0x1300
	corner_flags[arr[1]] = 0x2600
	corner_flags[arr[2]] = 0x4c00
	corner_flags[arr[3]] = 0x8900
	var before := pool.size()
	for k in range(4):
		_link(rect[k * 2] & 0xffff, rect[k * 2 + 1] & 0xffff, 0, corner_flags[k])
	for k in range(4):
		corner_index[k] = before + k + 1
	for k in range(4):
		var n := (k + 1) & 3
		_cut(rect[k * 2] & 0xffff, rect[k * 2 + 1] & 0xffff,
			rect[n * 2] & 0xffff, rect[n * 2 + 1] & 0xffff, side_flags[k])
	_sort_polys()
	template_tris = tris.slice(0, template_count * 3)
	_fan()


# FUN_004443f0(h, b): is h in [b, b + 0x200), cyclically, as signed words.
static func quadrant_test(h: int, b: int) -> bool:
	var si := (b + 0x200) & 0x7ff
	if b >= 0x600:
		return b <= h or h < si
	return b <= h and h < si


# --- FUN_00423700: one vertex -------------------------------------------------------------------

func _add_vertex(wx: int, wy: int, kind: int, flags: int) -> int:
	var x := s16(wx)
	var y := s16(wy)
	if kind == 0 and (x & 0xff) == 0 and (y & 0xff) == 0:
		var lattice := (x & 0x1ff) == 0 and (y & 0x1ff) == 0
		var centre := ((x + 0x100) & 0x1ff) == 0 and ((y + 0x100) & 0x1ff) == 0
		if lattice or centre:
			for i in range(pool.size()):
				var v: Array = pool[i]
				if v[0] == x and v[2] == y:
					v[3] = v[3] | flags
					return i + 1
	if pool.size() >= POOL_CAP:
		return 0
	var cx := (wx & 0xffff) >> 9
	var cy := (wy & 0xffff) >> 9
	var alt := 0
	if kind == 1:
		alt = s16(_cell_alt.call(cx, cy))
	elif kind == 0 or kind == 2:
		alt = _ground.call(x, y)
	else:
		alt = y                   # 0x423802 reads the stored y for any other kind
	var fl := flags
	if not bool(_solid.call(cx, cy)):
		fl |= OFF_LAND
	pool.append([x, alt, y, fl])
	return pool.size()


func _set_slot(t: int, slot: int, v: int) -> void:
	t = s16(t)
	if t < 0 or t >= LIST_TRIS:
		return
	tris[t * 3 + slot] = v


# --- FUN_00423390: the template and the inside lattice -------------------------------------------

static func _fold(a: int, b: int) -> int:
	var d := absi(a - b)
	if d > 0x80:
		d = 0x100 - d
	return d


func _grid() -> void:
	records = DragBand.records(rect)
	var qx := (quad[0] >> 8) & 0xfe
	var qy := (quad[1] >> 8) & 0xfe
	var ex := (quad[4] >> 8) & 0xfe
	var ey := (quad[5] >> 8) & 0xfe
	nx = (_fold(ex, qx) >> 1) + 1
	ny = (_fold(ey, qy) >> 1) + 1
	template_count = nx * ny * 4
	for j in range(ny):
		var by := (qy + 2 * j) & 0xff
		for i in range(nx):
			var bx := (qx + 2 * i) & 0xff
			var esi := 4 * (nx * j + i)
			var ebp := 4 * (nx * (j - 1) + (i - 1))
			for k in range(2):
				var px := (bx & 0xfe) << 8
				var py := (by & 0xfe) << 8
				var kind := 1
				if k == 1:
					px = (px & 0xfe00) + 0x100
					py = (py & 0xfe00) + 0x100
					kind = 2
				if not DragBand.contains(records, px, py):
					continue
				var v := _add_vertex(px, py, kind, 0)
				if v == 0:
					continue
				if kind == 1:
					_set_slot(ebp + 1, 1, v)
					_set_slot(ebp + 2, 1, v)
					_set_slot(ebp + 4, 1, v)
					_set_slot(ebp + 5, 0, v)
					_set_slot(esi - 2, 2, v)
					_set_slot(esi - 1, 2, v)
					_set_slot(esi, 0, v)
					_set_slot(esi + 3, 0, v)
				else:
					_set_slot(esi, 2, v)
					_set_slot(esi + 1, 2, v)
					_set_slot(esi + 2, 0, v)
					_set_slot(esi + 3, 1, v)


# --- FUN_00423e80: a boundary point and the triangles it turns into polygons -----------------------

static func _quarter(fx: int, fy: int) -> int:
	if fx + fy >= 0x200:
		return 2 if fx - fy >= 0 else 1
	return 0 if fx - fy < 0 else 3


func _link(wx: int, wy: int, typ: int, flags: int) -> void:
	var v := _add_vertex(wx, wy, 0, flags)
	if v == 0:
		return
	wx &= 0xffff
	wy &= 0xffff
	var ebx := _fold((wx >> 8) & 0xfe, (quad[0] >> 8) & 0xfe) >> 1
	var eax := _fold((wy >> 8) & 0xfe, (quad[1] >> 8) & 0xfe) >> 1
	var lattice := false
	var centre := false
	if (wx & 0xff) == 0 and (wy & 0xff) == 0:
		if (wx & 0x1ff) == 0 and (wy & 0x1ff) == 0:
			lattice = true
		elif ((s16(wx) + 0x100) & 0x1ff) == 0 and ((s16(wy) + 0x100) & 0x1ff) == 0:
			centre = true
	var base := (eax * nx + ebx) * 4
	var list: Array = []
	if lattice:
		var e := eax * nx + ebx
		var d := (eax - 1) * nx + ebx
		list = [e * 4, e * 4 + 3, d * 4 - 3, d * 4 - 2, e * 4 - 2, e * 4 - 1, d * 4, d * 4 + 1]
	elif centre:
		list = [base, base + 1, base + 2, base + 3]
	else:
		var fx := wx & 0x1fe
		var fy := wy & 0x1fe
		match typ:
			0:
				list = [base + _quarter(fx, fy)]
			1:
				list = [base, base - 2]
			2:
				list = [((eax - 1) * nx + ebx) * 4 + 1, base + 3]
			3, 4:
				var q := _quarter(fx, fy)
				var o := 0
				if typ == 3:
					o = q - 1 if (q & 1) else q + 1
				else:
					o = (-1 - q) & 3
				list = [base + q, base + o]
	for t in list:
		if t < 0 or t >= LIST_TRIS:
			continue
		var head := s16(tris[t * 3])
		var p := 0
		if head >= 0:
			if polys.size() < POLY_CAP:
				polys.append(PackedInt32Array([0, 0, 0, 0, 0, 0, 0]))
				p = polys.size()
			if p == 0:
				continue
			for slot in range(3):
				var w := tris[t * 3 + slot]
				if w != 0:
					_poly_add(p, w)
			tris[t * 3] = -p
		else:
			p = -head
		if p != 0:
			_poly_add(p, v)


# Into the first empty slot of seven, unless the vertex (or one at the same
# x, z) is already there.
func _poly_add(p: int, w: int) -> void:
	var slots: PackedInt32Array = polys[p - 1]
	var a: Array = pool[w - 1]
	for i in range(7):
		var s := slots[i]
		if s == 0:
			slots[i] = w
			polys[p - 1] = slots
			return
		if s == w:
			return
		var c: Array = pool[s - 1]
		if c[0] == a[0] and c[2] == a[2]:
			return


# --- FUN_00424320: cut one side at every terrain line it crosses ----------------------------------

func _cut(ax: int, ay: int, bx: int, by: int, flags: int) -> void:
	if ax == bx and ay == by:
		return
	# FUN_00444530: unwrap the pair
	var A := [ax, ay]
	var B := [bx, by]
	if absi(bx - ax) > 0x8000:
		if bx >= ax:
			A[0] += 0x10000
		else:
			B[0] += 0x10000
	if absi(B[1] - A[1]) > 0x8000:
		if B[1] >= A[1]:
			A[1] += 0x10000
		else:
			B[1] += 0x10000
	# pass 1: x = k * 0x200 (type 1)
	var P0: Array = A
	var P1: Array = B
	if A[0] > B[0]:
		P0 = B
		P1 = A
	var dx: int = P1[0] - P0[0]
	var dy: int = P1[1] - P0[1]
	var slope := f32(float(dy) / float(dx)) if dx != 0 else 0.0
	var g: int = (P0[0] + 0x1ff) & ~0x1ff
	var end: int = P1[0] & ~0x1ff
	while g <= end:
		var z := int(float(g - P0[0]) * slope + 0.5 + float(P0[1]))
		_link(g & 0xffff, z & 0xffff, 1, flags)
		g += 0x200
	# pass 2: y = k * 0x200 (type 2)
	P0 = A
	P1 = B
	if B[1] < A[1]:
		P0 = B
		P1 = A
	dx = P1[0] - P0[0]
	dy = P1[1] - P0[1]
	slope = f32(float(dx) / float(dy)) if dy != 0 else 0.0
	g = (P0[1] + 0x1ff) & ~0x1ff
	end = P1[1] & ~0x1ff
	while g <= end:
		var x := int(float(g - P0[1]) * slope + 0.5 + float(P0[0]))
		_link(x & 0xffff, g & 0xffff, 2, flags)
		g += 0x200
	# pass 3: the x - y diagonals (type 4), in doubled units
	P0 = A
	P1 = B
	if A[0] - A[1] > B[0] - B[1]:
		P0 = B
		P1 = A
	var x0: int = P0[0]
	var y0: int = P0[1]
	dx = P1[0] - x0
	dy = P1[1] - y0
	if dy != dx:
		var ebx: int = (((x0 - y0) + 0x1fe) & ~0x1ff) * 2
		var stop: int = ((P1[0] - P1[1]) & ~0x1ff) * 2
		if stop >= ebx:
			var acc := s32((2 * (x0 - y0) - ebx) * dy)
			var step := s32(dy << 10)
			var den := f32(float(dy - dx))
			var y2 := f32(float(2 * y0))
			while true:
				var z2 := float(acc) / den + 0.5 + y2
				var x2 := float(ebx) + z2
				_link(int(x2 * 0.5) & 0xffff, int(z2 * 0.5) & 0xffff, 4, flags)
				acc = s32(acc - step)
				ebx += 0x400
				if ebx > stop:
					break
	# pass 4: the x + y diagonals (type 3)
	P0 = A
	P1 = B
	if A[0] + A[1] > B[0] + B[1]:
		P0 = B
		P1 = A
	x0 = P0[0]
	y0 = P0[1]
	dx = P1[0] - x0
	dy = P1[1] - y0
	if (y0 - P1[1]) != dx:
		var ebp: int = (((y0 + x0) + 0x1fe) & ~0x1ff) * 2
		var stop: int = ((P1[1] + P1[0]) & ~0x1ff) * 2
		if stop >= ebp:
			var acc := s32((2 * (x0 + y0) - ebp) * dy)
			var step := s32(dy << 10)
			var den := f32(float((y0 - P1[1]) - dx))
			var y2 := f32(float(2 * y0))
			while true:
				var z2 := float(acc) / den + 0.5 + y2
				var x2 := float(ebp) - z2
				_link(int(x2 * 0.5) & 0xffff, int(z2 * 0.5) & 0xffff, 3, flags)
				acc = s32(acc - step)
				ebp += 0x400
				if ebp > stop:
					break


# --- FUN_00424ab0: sort each polygon by angle round its centroid ------------------------------------

func _sort_polys() -> void:
	for p in range(polys.size()):
		var slots: PackedInt32Array = polys[p]
		var hix := false
		var lox := false
		var hiy := false
		var loy := false
		for i in range(7):
			var s := slots[i]
			if s == 0:
				continue
			var v: Array = pool[s - 1]
			var x: int = v[0] & 0xffff
			var y: int = v[2] & 0xffff
			if x >= 0xf800:
				hix = true
			elif x <= 0x800:
				lox = true
			if y >= 0xf800:
				hiy = true
			elif y <= 0x800:
				loy = true
		var wx := hix and lox
		var wy := hiy and loy
		var ent: Array = []
		var sx := 0
		var sy := 0
		for i in range(7):
			var s := slots[i]
			if s == 0:
				break
			var v: Array = pool[s - 1]
			var x: int = v[0] & 0xffff
			var y: int = v[2] & 0xffff
			if wx and x <= 0x800:
				x += 0x10000
			if wy and y <= 0x800:
				y += 0x10000
			sx += x
			sy += y
			ent.append([0, s, v[0] & 0xffff, v[2] & 0xffff])
		var n := ent.size()
		if n == 0:
			continue
		var mx := _idiv(sx, n) & 0xffff
		var my := _idiv(sy, n) & 0xffff
		for e in ent:
			var ddx := s16(e[2] - mx)
			var ddy := s16(e[3] - my)
			e[0] = EnginePhysics.atan_engine(ddx, -ddy) & 0x7ff
		var swapped := true
		while swapped:
			swapped = false
			for i in range(n - 1):
				if ent[i][0] > ent[i + 1][0]:
					var t: Array = ent[i]
					ent[i] = ent[i + 1]
					ent[i + 1] = t
					swapped = true
		for i in range(n):
			slots[i] = ent[i][1]
		polys[p] = slots


static func _idiv(a: int, b: int) -> int:
	var q := absi(a) / b
	return q if a >= 0 else -q


# --- FUN_00424900: fan each polygon from its first vertex --------------------------------------------

func _fan() -> void:
	for p in range(polys.size()):
		var slots: PackedInt32Array = polys[p]
		var n := 0
		while n < 7 and slots[n] != 0:
			n += 1
		var count := n - 2
		var idx := PackedInt32Array()
		for k in range(maxi(count, 0)):
			if fan_overflow:
				break
			if fan_count >= FAN_CAP:
				fan_overflow = true
				break
			idx.append(fan_count)
			fan_count += 1
		if fan_overflow or count < 1 or count > 5:
			continue
		for k in range(count - 1, -1, -1):
			var t := idx[k]
			tris[t * 3] = slots[0]
			tris[t * 3 + 1] = slots[k + 1]
			tris[t * 3 + 2] = slots[k + 2]


# The fan as the second emit sees it.
func fan_tris() -> PackedInt32Array:
	return tris.slice(0, fan_count * 3)
