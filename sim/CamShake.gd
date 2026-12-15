extends RefCounted
#
# THE SCREEN SHAKE, byte-decoded from D3DPopTB.exe (2026-08-07).
#
# Earthquake and Volcano both shake the camera, and neither of them does it
# with an amplitude anybody guessed: the whole thing is four small globals and
# three functions, and it is transliterated here rather than fitted.
#
# ============================================================================
# THE GLOBALS
# ============================================================================
#
#   0x89ce82  byte   AMPLITUDE, in world POSITION UNITS (512 per cell)
#   0x89ce83  int8   the x offset CURRENTLY ADDED to the camera
#   0x89ce84  int8   the y offset currently added
#   0x89ce85  int8   the bearing offset currently added, in 2048ths of a turn
#   0x89c665  bits   0x40 = "a shake was requested this turn"
#                    0x20 = "an offset is applied to the camera right now"
#
# The camera itself is the per-player record at `0x89d1c8`, stride 0xc65 = 3173
# (the same record docs/formats/objectives.md counts population in). Its first
# 0x24 bytes are a 3x3 rotation matrix in 14.14 (built by 0x42a070, which
# stores 0x4000 down the diagonal), so the fields the shake moves sit
# immediately after it:
#
#   +0x24  i16  focus X, world position units          <- shaken
#   +0x26  i16  focus Y, world position units          <- shaken
#   +0x2a  i32  eye height           (0x47f689, from the view table 0x88f00c)
#   +0x2e  i16  pitch                (0x47f67f, from 0x88f024)
#   +0x32  i16  bearing, 2048 = a full turn, wrapped   <- shaken
#
# ============================================================================
# WHO ASKS  (per GAME TURN, from the effect's own think handler)
# ============================================================================
#
# Earthquake, effect model 15, think `0x50d9a0` at `0x50da36`:
#
#     eax = life                        ; 120 down to 0, decremented above
#     if (eax > 0x3c) eax = 0x78 - eax  ; a triangle peaking at life == 60
#     eax = (eax << 9) / 0x78           ; -> 0..256
#     eax = (SIN16[eax] << 8) >> 16     ; -> 0..181
#     if ([0x89ce82] < eax) [0x89ce82] = eax
#     [0x89c665] |= 0x40
#
# Volcano, effect model 16, think `0x50e060` at `0x50e0ff`: the same six
# instructions with 160 turns, a peak at life == 80, and `shl eax, 7` instead
# of `shl eax, 8` — so a volcano shakes at exactly HALF an earthquake's
# amplitude. That halving is the kind of thing screenshot-fitting would never
# have produced and the exe states in one nibble.
#
# `SIN16` is the 16.16 sine table at `0x5ddde8`: entry i = trunc(65536 *
# sin(i*PI/1024)). Verified against the file — [0]=0, [1]=201, [39]=7822,
# [256]=46340 — and it is the SAME table Volcano's cone profile reads a quarter
# period into at `0x5de5e8` (= 0x5ddde8 + 512 entries, and sin(x + PI/2) =
# cos x), which is an independent check that the base and the stride are right.
# The peak is therefore sin(PI/4) = 0.707, not 1.0: the envelope only sweeps a
# quarter of the quarter-wave, so it reads as a rise-and-fall, not a full lobe.
#
# ============================================================================
# WHO APPLIES  (per DRAWN FRAME)
# ============================================================================
#
# Two functions, and the order matters because the flags hand off between them:
#
#   `0x47f6d0` — UNDO, at the top of the frame:
#       if (flags & 0x20) { cam[+0x24] -= x; cam[+0x26] -= y;
#                           cam[+0x32] = (cam[+0x32] - roll) & 0x7ff;
#                           flags &= ~0x20; }
#       if (flags & 0x40) { flags |= 0x20; flags &= ~0x40; }
#
#   `0x47f510` — APPLY:
#       if (!(flags & 0x20)) return;
#       A = [0x89ce82]; if (A == 0) { [0x89ce82] = 0; return; }
#       r1 = rnd(seed); r2 = rnd(r1); r3 = rnd(r2)      ; seed NOT written back
#       x    = (r1 % A) - (A >> 1)
#       y    = (r2 % A) - (A >> 1)
#       if ((A >> 4) != 0) roll = (r3 % (A >> 4)) - ((A >> 4) >> 1)
#       cam[+0x24] += x; cam[+0x26] += y;
#       cam[+0x32] = (cam[+0x32] + roll) & 0x7ff
#       ...rebuild the view matrix...
#       [0x89ce82] = 0
#
# Three things in there are worth stating plainly because they are not what a
# hand-written shake would do:
#
#  * the offset is a fresh UNIFORM RANDOM every frame, not a decaying sinusoid;
#    the sine only shapes the AMPLITUDE ENVELOPE over the effect's life.
#  * the amplitude is CONSUMED — zeroed on every frame that applies it — so a
#    turn buys exactly one shaken frame. At the engine's 12 fps turn against
#    its 40 fps draw cap the camera is jolted and re-centred ~12 times a
#    second, which is what makes it read as a shake rather than as a drift.
#  * the applier READS the global RNG seed `0x89d178` and never writes it back,
#    so the shake costs the simulation no randomness at all. Ours must not
#    consume `Spells.seed` either, or a screenshot of a quake would desync the
#    spell that caused it.
#
# `0x477d50` (a third caller) sets a flat amplitude of 0x10 with no envelope,
# and `0x4797f0` ramps one as `(0x113 - t) * 32 / 0x45`; neither is a spell and
# neither is implemented here.
#
# ============================================================================
# WHERE WE DEPART
# ============================================================================
#
# Nowhere in the cadence: the applier is a DRAWN-FRAME routine and Main steps
# it once per main-loop iteration (DrawClock.iter_steps, in _process after the
# frame's turns), so a quake turn's request buys one shaken frame of the draw
# cap's 40 a second, as the engine's does.

const UNITS_PER_CELL := 512        # world position units per cell
const ANGLE_TURN := 2048           # bearing units in a full turn (`and ax,0x7ff`)

# `shl eax, 8` (Earthquake) and `shl eax, 7` (Volcano) before the `sar eax,0x10`.
const GAIN_QUAKE := 256
const GAIN_VOLCANO := 128


# The 16.16 sine table at 0x5ddde8, closed form. Spells.volcano_target reads the
# same table a quarter period along and documents the identical check.
#
# TRUNCATED TOWARD ZERO, not floored (2026-10-14). All 2048 dwords were
# compared with both closed forms: `trunc(65536 * sin(i*PI/1024))` matches
# 2048 of 2048, `floor(...)` misses 1022 — every entry of the NEGATIVE half
# (i = 1025..2047), each one too low by 1. The old note verified four entries,
# all in the positive half, where the two forms agree. Found because the
# debris oracle's tornado spiral came out one unit short on y at its widest
# radius; the table is `0x5ddde8` (sin) and `0x5de5e8` = the same shifted a
# quarter turn (cos, 0 mismatches).
static func sin16(i: int) -> int:
	return int(65536.0 * sin(float(i) * PI / 1024.0))


# `0x50da36` / `0x50e0ff`, both of them. `life` is the effect's counter AFTER
# the handler's own decrement; `turns` its full lifetime.
static func amplitude(life: int, turns: int, gain: int) -> int:
	if turns <= 0:
		return 0
	var p := life
	if p > turns / 2:
		p = turns - p
	if p < 0:
		p = 0
	var idx: int = (p * 512) / turns
	return (sin16(idx) * gain) >> 16


# One step of the engine's RNG: `v = s*0x24a1 + 0x24df` then a rotate-right-13,
# identical to Spells.rand()'s arithmetic — but this one is PURE, because the
# applier never stores its result back into 0x89d178.
static func _rnd(s: int) -> int:
	var v: int = (s * 0x24a1 + 0x24df) & 0xffffffff
	return ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff


var amp := 0            # 0x89ce82
var pending := false    # 0x89c665 & 0x40
var armed := false      # 0x89c665 & 0x20
var off := Vector3i.ZERO  # 0x89ce83 / 84 / 85, the offset currently APPLIED


func request(a: int) -> void:
	if a > amp:
		amp = a
	pending = true


func is_shaking() -> bool:
	return armed or pending or amp > 0 or off != Vector3i.ZERO


# One engine draw frame: 0x47f6d0 followed by 0x47f510. Returns the DELTA the
# caller must add to the camera — (x, y) in position units, z in 2048ths of a
# turn — so the undo and the apply arrive as one move and no consumer of the
# camera ever sees a half-applied state.
func step(rng_seed: int) -> Vector3i:
	var delta := Vector3i.ZERO
	# 0x47f6d0: take the previous frame's offset back off the camera...
	if armed:
		delta -= off
		off = Vector3i.ZERO
		armed = false
	# ...then promote this turn's request into an armed shake.
	if pending:
		armed = true
		pending = false
	# 0x47f510: roll a fresh offset and add it.
	if armed and amp > 0:
		var r1 := _rnd(rng_seed)
		var r2 := _rnd(r1)
		var r3 := _rnd(r2)
		var half: int = amp >> 1
		var roll: int = off.z
		var q: int = amp >> 4
		if q != 0:
			roll = (r3 % q) - (q >> 1)
		off = Vector3i((r1 % amp) - half, (r2 % amp) - half, roll)
		delta += off
	amp = 0
	return delta
