extends RefCounted
#
# The eased turn to north — dispatcher action 0xae (D3DPopTB.exe 0x4ab90e:
# `push 0 / call 0x417aa0`), stepped by 0x417b70 once per DRAWN frame from the
# main loop (0x4a4b8d, right after the view ease 0x417510). Held to the exe by
# the oracle `d11_north_turn` (700 cases, tools/oracle_cases.py). The key that
# raises it is row 0x5d6670 of the key table: scancode 0x52 (keypad 0), press,
# no modifiers (docs/engine/unmapped/0x401000-0x460000.md D11).
#
# START (0x417aa0, target bearing in 2048ths of a turn):
#
#   n     = byte( ((3 * fps) / 4) & 0xfe ), clamped to 8..32 by SIGNED byte
#           compares (the divide is signed; fps = [0x5ca850], the measured
#           frames per second). Above ~170 fps the byte goes negative and the
#           clamp returns 8.
#   delta = sign * dist, 16 bits, where 0x4e9b70 is the shortest distance
#           (|a-b|, or 0x800 minus it when over 0x400) and 0x4e9ba0 its
#           direction: +1 when the raw difference is >= 0, but a raw
#           difference past half a turn is first wrapped by 0x800.
#   inc   = delta / n, a SIGNED divide that truncates toward zero, kept in the
#           word [0x89c6c9]; the count byte [0x89ce35] = n.
#
# STEP (0x417b70), each drawn frame while the count is non-zero:
#
#   count -= 1
#   if inc == 0:        count = 0, bearing untouched      <- the quirk below
#   elif count != 0:    bearing = (bearing + inc) & 0x7ff
#   else:               bearing = target                  <- the snap
#   (every branch sets [0x87ca1c] |= 0x80, a redraw bit)
#
# So the ease is n-1 equal increments and a snap: LINEAR, not smoothed, like the
# view ease. And an increment that truncates to zero (a bearing within n units
# of north, i.e. under ~5 degrees at 40 fps) ends the turn at once WITHOUT
# moving the bearing at all — the engine never snaps those; reproduced, not
# fixed. The rolling-demo branch (0x417af6: `[0x89c66b] & 0x10`, i.e.
# [0x89c669] & 0x100000, scales n by 256 / [0x89c6a9]) is UNREACHABLE, so it
# is not built: only a replay open sets the flag (with [0x89c6a9] = 0x30,
# 0x4b277e / 0x4b2788, 0x4b2b6a, 0x4b2e65, 0x4b2f93) and its end clears it,
# the only caller of 0x417aa0 is key action 0xae (0x4ab910), and the replay's
# input lock 0x4af0a0(0x20) drops every key but Esc / Space
# (sim/InputLock.gd) for exactly that window.

const TURN := 0x800

var count := 0          # [0x89ce35]
var inc := 0            # [0x89c6c9]
var target := 0         # [0x89c6c7]
var redraw := false     # [0x87ca1c] & 0x80, set by every step that ran


static func s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# C-style signed divide, truncating toward zero (GDScript's / on ints already
# does, but state it so a reader does not have to wonder).
static func idiv(a: int, b: int) -> int:
	var q := absi(a) / absi(b)
	return q if (a < 0) == (b < 0) else -q


# n: the number of frames the turn lasts.
static func step_count(fps: int) -> int:
	var b := (idiv(3 * fps, 4)) & 0xfe
	if b >= 0x80:
		b -= 0x100                          # a signed byte compare
	if b < 8:
		b = 8
	if b > 32:
		b = 32
	return b


# 0x4e9b70: the shortest distance between two bearings.
static func distance(a: int, b: int) -> int:
	var d := absi(s16(a) - s16(b))
	if d > 0x400:
		d = TURN - d
	return d


# 0x4e9ba0: the direction from `b` to `a`: 0, +1 or -1.
static func direction(a: int, b: int) -> int:
	var d := s16(a) - s16(b)
	if d == 0:
		return 0
	if absi(d) > 0x400:
		d = d + TURN if d < 0 else d - TURN
	return 1 if d >= 0 else -1


# The per-frame increment for a turn from `bearing` to `to` over `n` frames.
static func increment(bearing: int, to: int, n: int) -> int:
	var delta := s16(direction(to, bearing) * distance(to, bearing))
	return s16(idiv(delta, n))


# 0x417aa0: begin a turn to `to` (north is 0) from `bearing`.
func start(bearing: int, fps: int, to := 0) -> void:
	var n := step_count(fps)
	count = n & 0xff
	target = to & 0xffff
	inc = increment(bearing, to, n)


func active() -> bool:
	return count != 0


# 0x417b70: one drawn frame; returns the new bearing (2048ths, 0..0x7ff).
func step(bearing: int) -> int:
	redraw = false
	if count == 0:
		return bearing
	count -= 1
	redraw = true
	if inc == 0:
		count = 0
		return bearing
	if count != 0:
		return (bearing + inc) & 0x7ff
	return target & 0xffff
