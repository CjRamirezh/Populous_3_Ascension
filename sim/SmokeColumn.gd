extends RefCounted
#
# THE 7/0x4c SMOKE COLUMN'S TURN (D3DPopTB.exe `FUN_0050be00`; think-table state
# 0x3e; DECODED 2026-10-21, docs/formats/building-destruction-visuals.md 4.1;
# held to gamedata/oracle/smoke_column_scale.json, 70 runs / 4,494 turns of the
# engine's own routine, by tests/d2f_tests.gd).
#
# The create (`FUN_005119d0`): life `+0x6c = (rand & 0x3f) + 0x60` (96..159),
# `+0x68 = +0x6a = 0x10` (the 8.8 scale, 0x100 = 1:1), `+0x35 |= 0x200`,
# state 0x3e. Per turn:
#
#     if (+0x35 & 0x200):
#         s = life >= 16 ? min(+0x68 + 16, 0x100) : (life << 8) / 16
#         +0x68 = +0x6a = s
#     if (+0x0c & 4): +0x41 = ground(x, y); +0x0c &= ~4      ; snap z ONCE
#     if (--life <= 0): FUN_004ef180(thing)                   ; destroyed
#
# so a column grows 1/16 -> 1:1 in 15 turns, holds, and shrinks to nothing over
# its last 16 turns (`life * 16`) — which is also what `FUN_0040afd0`'s "cut the
# footprint's smoke to 16 turns" looks like on screen.
#
# The draw (class 17, display item 0x12, executor `0x46ae97`): sprite
# `1345 + (frame)` of the 16-frame anim 48, W/H = sprite size * scale >> 8,
# BOTTOM-CENTRE on the projected point (z = +0x41 only, no lift), tint 7 through
# the AL0 path — render/SmokeColumnView.gd.

const SPRITE_BASE := 1345        # anim 48's base (0x541)
const SPRITE_FRAMES := 16
const TINT := 7
const SCALE_START := 0x10
const SCALE_FULL := 0x100
const GROW := 16
const SHRINK_LIFE := 16          # below this the scale is life * 16
const FLAG_SCALES := 0x200       # +0x35 bit: the scale rule runs
const FLAG_SNAP := 4             # +0x0c bit: snap z to the ground once


# `(rand & 0x3f) + 0x60`: the end mark's create (FUN_005119d0).
static func create_life(r: int) -> int:
	return (r & 0x3f) + 0x60


# The scale after one turn's `+0x68 = +0x6a` rule, from the life the turn STARTS
# with (the decrement comes after). `(life << 8) / 16` truncates toward zero, as
# the engine's signed divide does for the lives below 0 the fixture also runs.
static func next_scale(life: int, scale: int) -> int:
	if life >= SHRINK_LIFE:
		# Already at or above 1:1 (the oracle starts runs at up to 0x11f): HELD,
		# not clamped down — the doc's `min(s + 16, 0x100)` alone would pull
		# 284 back to 256, and the engine leaves it.
		if scale >= SCALE_FULL:
			return scale
		return mini(scale + GROW, SCALE_FULL)
	return int(float(life << 8) / 16.0)


# One whole turn of FUN_0050be00 on a state record
# {life, scale, flags35, flag0c, z}. `ground` is what FUN_0044e940(x, y) answers.
# Returns the record after the turn plus `destroyed`.
static func turn(st: Dictionary, ground: int) -> Dictionary:
	var out := st.duplicate()
	if (int(st["flags35"]) & FLAG_SCALES) != 0:
		out["scale"] = next_scale(int(st["life"]), int(st["scale"]))
	if (int(st["flag0c"]) & FLAG_SNAP) != 0:
		out["z"] = ground
		out["flag0c"] = int(st["flag0c"]) & ~FLAG_SNAP
	# The oracle's one negative-life run (life -1: scale -16, life stays -1,
	# never destroyed over 200 turns) shows the decrement and the destroy test
	# are skipped below zero. Unreachable in play (creates are 96..159 and the
	# column is gone at 0); recorded because the fixture holds it.
	if int(st["life"]) >= 0:
		out["life"] = int(st["life"]) - 1
		out["destroyed"] = int(out["life"]) <= 0
	else:
		out["destroyed"] = false
	return out
