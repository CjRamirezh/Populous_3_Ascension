extends RefCounted
#
# THE INFO-POPUP DISSOLVE MASK - popTB.exe FUN_00414a50 (init) + FUN_00414b60
# (step), docs/formats/building-info-popup.md 7.3.13. popTB ONLY: D3DPopTB
# builds and steps the same masks but its paint never reads them, so the D3D
# popup is fully drawn from its first frame (`--gfx popup_dissolve=off`).
#
# A popup's three phases are open (3 drawn frames, mask built all-CLEAR) / hold
# (20, or 16 for a building, effect or shape; Main already times that) / close
# (3, mask built all-SET). Each phase frame steps the mask once and the paint
# blits the popup only where the mask bit is SET. The mask is a byte buffer W*H
# long (the pool allocation) read with a row stride of W/8 TRUNCATING, so for
# W % 8 != 0 a row's tail bits come from the next row's bytes - the quirk the
# fixture keeps and this reproduces by writing and reading through the SAME
# index arithmetic. A pixel past the allocation is dropped (the engine writes
# into its pool there; nothing reads it).
#
# Held to gamedata/oracle/popup_dissolve.json (popTB in Unicorn, 96 cases) by
# tests/d2e_tests.gd. Per style (CREATE cycles 1..13; 1 and 9 and any other value
# are the 0xaa fill: vertical 1-px stripes):
#   0,2   per 8x8 block, pixels whose bearing from the block centre is <= a
#         threshold that grows 0x800/(len+1) a step (a pie wedge in every block)
#   3     8x8 lattice, a square growing 2 px a step from each block's corner
#   4     columns step*q..(step+1)*q, even rows, and the same from the right on
#         odd rows (q = W/(len+1))
#   5     8x8 blocks, two opposite wedges (0 < a <= t1, 0x400 < a <= t2)
#   6     4x4 blocks chosen by the visual RNG word [0x885710] (a LOCAL copy,
#         never written back: no desync), count = (step+1)*n/(len+1)
#   7     as 6 with count (step+1)*n/len; a closing mask resets each step and is
#         BLANK once step+2 >= len
#   8     diagonal streaks: row y starts at a running offset, one streak per 12
#         px of 3*(step+1) + r%6 pixels
#   10    6-px column groups sweeping in from the left
#   11    a zigzag (amplitude 27, 3 a row) wedge from the left and the right
#   12    8x8 blocks, a wedge around bearing 0 (a <= t1, t2 <= a <= 0x800);
#         NB its vertical axis is the opposite of 0 and 5's
#   13    15x15 blocks, five 409-wide wedges (a pinwheel)

var style := 0
var closing := false        # the engine's `in == 0`
var w := 0
var h := 0
var length := 3             # CREATE's phase length
var rng0 := 0               # [0x885710], copied at every step
var step_no := 0            # [rec+0x52]
var buf := PackedByteArray()

var _rb := 0                # row stride in bytes, W / 8 truncating
var _f5c := 0
var _f60 := 0
var _f64 := 0
var _f68 := 0
var _f70 := 0
var _f74 := 0
var _rng := 0

# Atan table of FUN_00586074 (EnginePhysics), shared.
const EnginePhysics = preload("res://sim/EnginePhysics.gd")


# FUN_00414a50: allocate W*H and fill 0x00 (opening) / 0xff (closing).
func init(st: int, opening: bool, width: int, height: int, len: int, rng_word: int) -> void:
	style = st
	closing = not opening
	w = width
	h = height
	length = len
	rng0 = rng_word & 0xffffffff
	step_no = 0
	_rb = w / 8
	buf = PackedByteArray()
	buf.resize(maxi(w * h, 0))
	buf.fill(0x00 if opening else 0xff)


# The paint's read, exactly as FUN_00416110 does: bit 7-(x&7) of byte
# y*(W/8) + (x>>3).
func bit(x: int, y: int) -> int:
	var idx := y * _rb + (x >> 3)
	if idx < 0 or idx >= buf.size():
		return 0
	return (int(buf[idx]) >> (7 - (x & 7))) & 1


func _px(x: int, y: int) -> void:
	var idx := _rb * y + (x >> 3)
	if idx < 0 or idx >= buf.size():
		return
	var b := 1 << (7 - (x & 7))
	if closing:
		buf[idx] = buf[idx] & (~b & 0xff)
	else:
		buf[idx] = buf[idx] | b


func _set1(x: int, y: int) -> void:
	var idx := _rb * y + (x >> 3)
	if idx >= 0 and idx < buf.size():
		buf[idx] = buf[idx] | (1 << (7 - (x & 7)))


func _clr(x: int, y: int) -> void:
	var idx := _rb * y + (x >> 3)
	if idx >= 0 and idx < buf.size():
		buf[idx] = buf[idx] & (~(1 << (7 - (x & 7))) & 0xff)


func _next_rng() -> int:
	var v := (_rng * 9377 + 0x24df) & 0xffffffff
	v = ((v >> 13) | (v << 19)) & 0xffffffff
	_rng = v
	return v


# Per block of (bw x bh): the bearing from the block centre to each pixel
# decides it. `flip`: the vertical argument is (y - cy) instead of (cy - y).
func _blocks_angle(kind: int) -> void:
	var y0 := 0
	while h > y0:
		var x0 := 0
		while w > x0:
			var cx := x0 + _f64 / 2
			var cy := y0 + _f68 / 2
			for x in range(x0, x0 + _f64):
				for y in range(y0, y0 + _f68):
					var flip := kind == 12 or kind == 13
					var a := EnginePhysics.atan_engine(cx - x, (y - cy) if flip else (cy - y)) & 0x7ff
					if _angle_hit(kind, a):
						_px(x, y)
			x0 += _f64
		y0 += _f68


func _angle_hit(kind: int, a: int) -> bool:
	match kind:
		0:
			return _f5c >= a
		5:
			return (_f70 >= a and a > 0) or (_f74 >= a and a > 0x400)
		12:
			return _f70 >= a or (_f74 <= a and a <= 0x800)
		_:
			var t := _f5c
			if a <= t:
				return true
			for base in [0x199, 0x333, 0x4cc, 0x666]:
				if t + base >= a and a >= base:
					return true
			return false


# FUN_00414b60: ONE step of the phase.
func step() -> void:
	var st := step_no
	var ln := length
	var st_style := style
	match st_style:
		0, 2:
			if st == 0:
				_f5c = 0x800 / (ln + 1)
				_f60 = _f5c
				_f64 = 8
				_f68 = 8
			_blocks_angle(0)
			_f5c = (_f5c + _f60) & 0x7ff
		3:
			if st == 0 or closing:
				_f64 = 8
				_f68 = 8
				_f5c = 8 / (ln + 1)
				_f60 = _f5c
				if _f5c == 0:
					_f5c = 1
					_f60 = 1
			var lim := (st + 1) * _f5c
			var y0 := 0
			while h > y0:
				var x0 := 0
				while w > x0:
					var y := y0
					while y0 + lim >= y:
						var x := x0
						while x0 + lim >= x:
							_px(x, y)
							x += 1
						y += 1
					x0 += _f64
				y0 += _f68
		4:
			var q := w / (ln + 1)
			_f5c = q
			for x in range(st * q, (st + 1) * q):
				for k in range((h + 1) >> 1):
					_px(x, 2 * k)
			var xr := w - st * q
			while w - (st + 1) * q < xr:
				for k in range(h >> 1):
					_px(xr, 1 + 2 * k)
				xr -= 1
		5:
			if st == 0:
				_f60 = 0x400 / (ln + 1)
				_f70 = _f60
				_f64 = 8
				_f68 = 8
				_f74 = _f60 + 0x400
			_blocks_angle(5)
			_f70 = (_f70 + _f60) & 0x7ff
			_f74 = (_f74 + _f60) & 0x7ff
		6, 7:
			_random_blocks(st, ln)
		8:
			_f60 = 12
			_f5c = 12 / (ln + 1)
			var k := 0
			_rng = rng0
			for y in range(h):
				var old := k
				if _f60 == k:
					k = 0
				k += 1
				var x0 := old
				while w > x0:
					var r := _next_rng()
					var streak := (st + 1) * _f5c + (r % 6)
					if streak > 0:
						for j in range(1, streak + 1):
							_px(x0 + j, y)
					x0 += _f60
		10:
			_f60 = 6
			var x := 0
			while w > x:
				for j in range(maxi(ln, 0)):
					if (st + j - 1) * w > ln * x and h > 0:
						var m := ((ln - j) * _f60) / ln
						for y in range(h):
							for e in range(maxi(m, 0)):
								_px(x + e, y)
				x += _f60
		11:
			var q := (w >> 1) / (ln + 1)
			_f5c = q
			var d := 0
			var dr := 3
			for y in range(h):
				d += dr
				if d >= 0x19:
					dr = -dr
				if d <= 0:
					dr = -dr
				for x in range(0, st * q + d):
					_px(x, y)
			d = 0
			dr = 3
			for y in range(h):
				d += dr
				if d >= 0x19:
					dr = -dr
				if d <= 0:
					dr = -dr
				var xx := w
				while w - st * q - d < xx:
					_px(xx, y)
					xx -= 1
		12:
			if st == 0:
				_f60 = 0x400 / (ln + 1)
				_f70 = _f60
				_f74 = 0x800 - _f60
				_f64 = 8
				_f68 = 8
			_blocks_angle(12)
			_f70 = (_f70 + _f60) & 0x7ff
			_f74 = (_f74 - _f60) & 0x7ff
		13:
			if st == 0:
				_f60 = 0x199 / (ln + 1)
				_f5c = _f60
				_f64 = 15
				_f68 = 15
			_blocks_angle(13)
			_f5c = (_f60 + _f5c) & 0x7ff
		_:
			buf.fill(0xaa)           # styles 1, 9 and anything past 13
	step_no += 1


# Styles 6 and 7 (0x415244 / 0x415405).
func _random_blocks(st: int, ln: int) -> void:
	if st == 0:
		_f64 = 4
		_f68 = 4
	var nbx := w / _f64
	var nby := h / _f68
	var denom := ln + 1 if style == 6 else ln
	var cnt := ((st + 1) * nbx * nby) / denom
	_f60 = cnt if not closing else nbx * nby - cnt
	if style == 7 and ln - 1 > st:
		# The reset: a closing mask is refilled, an opening mask cleared, before
		# the blocks go on.
		for y in range(h):
			for x in range(w):
				if closing:
					_set1(x, y)
				else:
					_clr(x, y)
	var n := 0
	var y0 := 0
	_rng = rng0
	while h > y0 and _f60 > n:
		var x0 := 0
		while w > x0 and _f60 > n:
			var r := _next_rng()
			if r % (ln + 1) < st + 1:
				n += 1
				for y in range(y0, y0 + _f68):
					for x in range(x0, x0 + _f64):
						_px(x, y)
			x0 += _f64
		y0 += _f68
	if style == 7 and st + 2 >= ln and closing and h > 0:
		for y in range(h):
			for x in range(w):
				_clr(x, y)


# The mask as a W x H R8 image (255 = draw), read the way the paint reads it.
func to_image() -> Image:
	var img := Image.create(maxi(w, 1), maxi(h, 1), false, Image.FORMAT_R8)
	for y in range(h):
		for x in range(w):
			img.set_pixel(x, y, Color(1, 1, 1) if bit(x, y) == 1 else Color(0, 0, 0))
	return img


# The fixture's string form: W*H bits row-major MSB first, zero-padded to a nibble.
func hex() -> String:
	var bits := ""
	for y in range(h):
		for x in range(w):
			bits += str(bit(x, y))
	while bits.length() % 4 != 0:
		bits += "0"
	var out := ""
	var i := 0
	while i < bits.length():
		out += "%x" % bits.substr(i, 4).bin_to_int()
		i += 4
	return out
