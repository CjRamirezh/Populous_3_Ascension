extends RefCounted
#
# THE PLANET-SELECT ORBIT BRUSH — popTB.exe FUN_004b9a80(x0, y0, z0, x1, y1, z1),
# DECODED 2026-10-23 and held to the exe by gamedata/oracle/ring_line.json
# (docs/formats/panel-ui.md, "The orbit brush, byte for byte").
#
# One ring segment, drawn into the screen's 8-bit frame:
#   * a point (x0 == x1 and y0 == y1) is one stamp at zq = (z0 + z1) >> 7;
#   * otherwise a DDA in 16.16: SHALLOW when -1 < dy/dx <= 1 (x steps by one,
#     y and z by trunc((d << 16) / |dx|)), else STEEP (y steps, x and z by
#     trunc((d << 16) / |dy|)); both endpoints inclusive; zq = z16 >> 22;
#   * a stamp is skipped unless its centre lies at least 4 px inside every
#     edge (4 <= x < W - 4, 4 <= y < H - 4; on the fixed-point axis the test
#     is (v & 0xffff0000) >= 0x40000, signed);
#   * the stamp: for each of the 25 kernel entries K (0x59abd0, rows top to
#     bottom), lvl = K - zq; if lvl > 0, lvl = min(lvl, 31) and the pixel
#     becomes T[lvl * 256 + pixel] — T is the plscv ramp the caller selects
#     (0x410339: ramp 1 -> 0x804398, 2 -> 0x806398, else 0x802398).
# Every lookup reads the pixel the previous one wrote, so overlapping stamps —
# the same segment's neighbours, the shared endpoint of two segments, another
# ring — COMPOUND. All arithmetic is 32-bit and wraps like the exe's.

const KERNEL := [7, 10, 11, 10, 7, 10, 14, 16, 14, 10, 11, 18, 256, 18, 11,
	10, 14, 16, 14, 10, 7, 10, 11, 10, 7]

var w := 640
var h := 480
var pitch := 640
var buf := PackedByteArray()          # the 8-bit frame
var tab := PackedByteArray()          # the selected ramp, 32 * 256 bytes
var owner := PackedInt32Array()       # optional: last segment id per pixel
var seg_id := -1
var touched := PackedInt32Array()     # pixels written since clear_touched()


func setup(width: int, height: int, stride: int) -> void:
	w = width
	h = height
	pitch = stride
	buf.resize(stride * height)
	buf.fill(0)


# Back to the black of space, forgetting who wrote what.
func clear_frame() -> void:
	buf.fill(0)
	for i in touched:
		owner[i] = -1
	touched = PackedInt32Array()


static func s32(v: int) -> int:
	v &= 0xffffffff
	return v - 0x100000000 if v & 0x80000000 else v


# x86 idiv: truncate toward zero.
static func idiv(n: int, d: int) -> int:
	var q := absi(n) / absi(d)
	return q if (n < 0) == (d < 0) else -q


func _stamp(x: int, y: int, zq: int) -> void:
	var o := (y - 2) * pitch + x - 2
	var track := owner.size() > 0
	for r in range(5):
		for c in range(5):
			var l: int = KERNEL[r * 5 + c] - zq
			if l > 0:
				if l > 31:
					l = 31
				var i := o + r * pitch + c
				buf[i] = tab[l * 256 + buf[i]]
				if track:
					if owner[i] < 0:
						touched.append(i)
					owner[i] = seg_id


func line(x0: int, y0: int, z0: int, x1: int, y1: int, z1: int) -> void:
	if x0 == x1 and y0 == y1:
		if x0 >= 4 and x0 < w - 4 and y0 >= 4 and y0 < h - 4:
			_stamp(x0, y0, s32(z0 + z1) >> 7)
		return
	var dx := x1 - x0
	var dy := y1 - y0
	var dz := s32((z1 - z0) << 16)
	var zf := s32(z0 << 16)
	# fild dy / fidiv dx, then fcom -1.0 (0x56d1f0) and fcomp 1.0: shallow iff
	# -1 < dy/dx <= 1 (a zero dx divides to an infinity, which is steep).
	var shallow := false
	if dx > 0:
		shallow = dy > -dx and dy <= dx
	elif dx < 0:
		shallow = dy < -dx and dy >= dx
	if shallow:
		var a := s32(absi(dx) << 16)
		var ys := s32(idiv(s32(dy << 16) * 65536, a))
		var zs := s32(idiv(dz * 65536, a))
		var yf := s32(y0 << 16)
		var x := x0
		var st := 1 if x1 > x0 else -1
		while true:
			if x >= 4 and x < w - 4 and s32(yf & 0xffff0000) >= 0x40000 \
					and (yf >> 16) < h - 4:
				_stamp(x, yf >> 16, zf >> 22)
			x += st
			yf = s32(yf + ys)
			zf = s32(zf + zs)
			if (st == 1 and x > x1) or (st == -1 and x < x1):
				break
	else:
		var a := s32(absi(dy) << 16)
		var xs := s32(idiv(s32(dx << 16) * 65536, a))
		var zs := s32(idiv(dz * 65536, a))
		var xf := s32(x0 << 16)
		var y := y0
		var st := 1 if y1 > y0 else -1
		while true:
			if s32(xf & 0xffff0000) >= 0x40000 and (xf >> 16) < w - 4 \
					and y >= 4 and y < h - 4:
				_stamp(xf >> 16, y, zf >> 22)
			y += st
			xf = s32(xf + xs)
			zf = s32(zf + zs)
			if (st == 1 and y > y1) or (st == -1 and y < y1):
				break
