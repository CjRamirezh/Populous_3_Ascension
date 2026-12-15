extends RefCounted
#
# THE MIDDLE-BUTTON CAMERA DRAG — DECODED 2026-11-14 from D3DPopTB.exe, held to
# the exe's own code by gamedata/oracle/middle_drag.json (tools/oracle_cases.py
# case_middle_drag). Full write-up: docs/engine/decodes/middle_drag.md.
#
#   press   key row 0x5d6448 (button 0xf2, press, check 0x4ff4b0: not in the
#           overview) -> event 0x99 -> 0x4ab558:
#             mode = 2 (ROTATE) if y > H*13/16 else 1 (PAN)      (H = [0x89c6d1])
#           [0x89ce6c] = mode (the cursor), [0x98e910] = mode if it was 0,
#           the pointer recorded as the reference (0x98e911/0x98e915).
#   frame   FUN_004adbb0, once per drawn frame from the input poll 0x4aa4e0:
#             d = pointer - reference; reference = pointer
#             PAN:    FUN_00442920(dy*12) forward, then FUN_00442880(dx*12)
#                     strafe (along bearing - 0x200)
#             ROTATE: FUN_004429c0(dx): bearing += dx (dy is dropped)
#           each also stores the channel's momentum word
#             v = (moved * s) / 256, truncated toward zero
#           with s = clamp(amount*8 + 0x78, 0, 255), amount = the debug option
#           "Scroll Momentum Amount" ([0x895dad], default 4 -> s = 152), and
#           v = 0 when "Scroll Momentum" ([0x895da4] & 0x400, default ON) is off.
#   coast   FUN_004424b0 from 0x442672, run every drawn frame by the frame
#           command 0x43dd20 AFTER the input poll: for rotate, forward, strafe
#           in that order, a non-zero word is applied and replaced by
#           (word * s) / 256. So a moving drag goes d(1 + s/256) per frame and a
#           release glides on s^2/256^2 d, s^3/256^3 d, ...
#   release key row 0x5d6454 -> event 0x9a (0x4ab609) zeroes [0x98e910] and
#           [0x89ce6c]; the raw handler re-dispatches a middle RELEASE ahead
#           of every UI test while the mode is armed (0x4aa3c8), so it always
#           lands.
#
# Units: the camera record's position words (512 to a cell) and bearing (2048
# to a turn); pointer deltas in SCREEN pixels at the running resolution.
# `cam` is [x, y, bearing]; the state is a Dictionary from begin().

const EnginePhysics = preload("res://sim/EnginePhysics.gd")

const MODE_PAN := 1          # POINT0-0 28, the four-way arrows
const MODE_ROTATE := 2       # POINT0-0 29, the curved arrow
const FRAME_PAN := 28
const FRAME_ROTATE := 29
const GAIN := 12             # lea eax, [ecx + ecx*2] ; shl eax, 2  (0x4adcd3 / 0x4adce2)
const DEFAULT_AMOUNT := 4    # compiled defaults row 0x5a9bb4 -> [0x895dad]
const DEFAULT_MOMENTUM := true   # compiled defaults row 0x5a9ba0: [0x895da4] |= 0x400
const OPT_MOMENTUM := 13     # debug-option index (0x5a8ab8 table): "Scroll Momentum"
const OPT_AMOUNT := 14       # "Scroll Momentum Amount", 1..16


# Signed divide toward zero: `cdq ; and edx, 2^k-1 ; add eax, edx ; sar eax, k`.
# `perturb_floor` (tests only) reads it as a plain `sar` - the CLAUDE.md trap -
# so the suite can show the oracle check bites on the rounding.
static var perturb_floor := false


static func _tdiv_pow2(v: int, k: int) -> int:
	if v < 0 and not perturb_floor:
		return -((-v) >> k)
	return v >> k


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# 0x4ab558: movsx eax, H ; *13 ; signed /16 ; cmp eax, y ; jge -> 1
static func press_mode(y: int, h: int) -> int:
	return MODE_ROTATE if _tdiv_pow2(h * 13, 4) < y else MODE_PAN


static func frame_for(mode: int) -> int:
	return FRAME_ROTATE if mode == MODE_ROTATE else FRAME_PAN


# lea esi, [amount*8 + 0x78], clamped to 0..255 (0x4adcb8, 0x442672).
static func sens(amount: int) -> int:
	return clampi(amount * 8 + 0x78, 0, 0xff)


static func begin(mode: int, px: int, py: int) -> Dictionary:
	return {"mode": mode, "rx": px, "ry": py}


# A fresh momentum record (the three words 0x8926c7 rotate / c9 forward /
# cb strafe), kept apart from the drag so a glide outlives the release.
static func new_momentum() -> Dictionary:
	return {"c7": 0, "c9": 0, "cb": 0}


static func _carry(moved: int, s: int, momentum: bool) -> int:
	return _s16(_tdiv_pow2(moved * s, 8)) if momentum else 0


static func _forward(cam: Array, d: int) -> void:
	var m := EnginePhysics.move(int(cam[0]), int(cam[1]), int(cam[2]) & 0xffff, d)
	cam[0] = m.x
	cam[1] = m.y


static func _strafe(cam: Array, d: int) -> void:
	var m := EnginePhysics.move(int(cam[0]), int(cam[1]), (int(cam[2]) - 0x200) & 0x7ff, d)
	cam[0] = m.x
	cam[1] = m.y


static func _rotate(cam: Array, d: int) -> void:
	cam[2] = (int(cam[2]) + d) & 0x7ff


# One drawn frame of FUN_004adbb0's drag arm, pointer at (px, py).
static func drag(st: Dictionary, mom: Dictionary, cam: Array, px: int, py: int,
		amount: int, momentum: bool) -> void:
	var s := sens(amount)
	var dx := px - int(st["rx"])
	var dy := py - int(st["ry"])
	st["rx"] = px
	st["ry"] = py
	if int(st["mode"]) == MODE_PAN:
		_forward(cam, dy * GAIN)
		mom["c9"] = _carry(dy * GAIN, s, momentum)
		_strafe(cam, dx * GAIN)
		mom["cb"] = _carry(dx * GAIN, s, momentum)
	elif int(st["mode"]) == MODE_ROTATE:
		_rotate(cam, dx)
		mom["c7"] = _carry(dx, s, momentum)


# One drawn frame of the coast (0x442672..): rotate, forward, strafe.
static func coast(mom: Dictionary, cam: Array, amount: int, momentum: bool) -> void:
	var s := sens(amount)
	var v := int(mom["c7"])
	if v != 0:
		_rotate(cam, v)
		mom["c7"] = _carry(v, s, momentum)
	v = int(mom["c9"])
	if v != 0:
		_forward(cam, v)
		mom["c9"] = _carry(v, s, momentum)
	v = int(mom["cb"])
	if v != 0:
		_strafe(cam, v)
		mom["cb"] = _carry(v, s, momentum)


static func moving(mom: Dictionary) -> bool:
	return int(mom["c7"]) != 0 or int(mom["c9"]) != 0 or int(mom["cb"]) != 0


# ---- the camera KEYS' words (FUN_004424b0's key arm, 0x4424cf..0x44266a) ----
# A held key OVERWRITES its channel's word each drawn frame and the coast then
# applies it (the key arm itself moves only the overview globe, 0x41ef30), so
# a held key moves the word once a frame and its decayed carry is overwritten
# again; on release the carry is left, and the coast glides on it.
#   rotate (bits 0x30) [0x8926c7]: 0x280 idiv fps, 0x20 under 20 fps
#   forward / strafe (bits 3, 0xc) [0x8926c9] / [0x8926cb]: 0x1e00 idiv fps,
#     `shl ax, 2` with the fast bit 0x40; under 20 fps 0x180, fast 0x600
const KEY_SLOW_FPS := 20                # `cmp [0x5ca850], 0x14 ; jge`
const KEY_ROT := 0x280
const KEY_ROT_SLOW := 0x20
const KEY_MOVE := 0x1e00
const KEY_MOVE_SLOW := 0x180
const KEY_MOVE_SLOW_FAST := 0x600


# The magnitude a held key writes this frame (`rotate`: the bearing word).
static func key_word(rotate: bool, fps: int, fast: bool) -> int:
	if rotate:
		if fps < KEY_SLOW_FPS:
			return KEY_ROT_SLOW
		return _s16(KEY_ROT / fps)
	if fps < KEY_SLOW_FPS:
		return KEY_MOVE_SLOW_FAST if fast else KEY_MOVE_SLOW
	var v := KEY_MOVE / fps
	return _s16(v << 2) if fast else _s16(v)


# The word left for the frames after a release: the held frame's coast carry.
static func key_release_carry(word: int, amount: int, momentum: bool) -> int:
	return _carry(word, sens(amount), momentum)


# The glide that carry makes, frame by frame (what the coast moves each
# frame until the truncation reaches zero).
static func key_glide(word: int, amount: int, momentum: bool) -> Array:
	var out: Array = []
	var v := key_release_carry(word, amount, momentum)
	while v != 0:
		out.append(v)
		v = _carry(v, sens(amount), momentum)
	return out
