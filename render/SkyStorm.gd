extends RefCounted
#
# THE LIGHTNING SKY — the software build's storm flicker, byte-decoded.
#
# The playtester, from their 1.02 software build (populous_menu_screenshots/v102_popTB/
# burn_and_victory/02, 03): during a Lightning strike the whole sky turns a flat
# grey with greenish-teal patches, darker than normal, then returns to blue.
# docs/formats/lightning.md "The storm sky" has the write-up; this is the code.
#
# THE ARM — effect 17's create (popTB.exe 0x4f9100, the twin of D3DPopTB.exe
# 0x511ef0) ends in `call 0x4c4dd0` (0x4f916c), skipped only for a thing with
# `+0x13 & 0x40` and not `+0x14 & 4`. In D3DPopTB.exe the same call goes to
# 0x4a2950, which is a bare `ret`: THE D3D BUILD HAS NO STORM SKY. It is a
# software-renderer effect, which is why nobody saw it in the GOG footage.
#
# FUN_004c4dd0 programs a little palette-effect script (records of
# {u8 cmd, u8 turns, 2 pad} at 0x853d74) and starts it, but only once the game
# turn counter `[0x885720]` is past 8 and no OTHER script is running
# (`[0x853d70]` must be 0 or 1 — re-striking restarts the storm):
#
#     0x853d74  {10, 2}   two frames: the FLASH        fade row 50
#     0x853d78  {11, 10}  ten frames: FLICKER          fade row 32 - rand % 24
#     0x853d7c  {12, 10}  ten frames: EASE BACK        row += (32 - row) / left
#     0x853d80  {13, 0}   end: storm off
#
# THE EXECUTOR — FUN_004c4e70, called once per MAIN-LOOP iteration from the
# frame body FUN_004baa40 (0x4bad61), i.e. on the same clock as the elimination
# flash's tick (FUN_00426500, called from the same body): the engine's
# DrawFrameRateLimit, default 40. Per call: `--countdown`, and when it drops
# below 1 step to the next record and load its turns; then run the record's
# command. 10/11/12 set `[0x599ecc] = 1` and a fade row in `[0x599ed0]`
# (as row << 8); 13 clears both and the script flag. So a storm lasts 22 frames,
# ~0.55 s at the default cap, and RE-ROLLS its row every frame of the flicker.
#
# THE DRAW — while `[0x599ecc]` is set, the sky rasteriser (FUN_004dc0e0's
# span routines FUN_004dc930 / FUN_004dcc30 / FUN_004dd790) reads every sky
# texel through `[0x957078 + row + texel]` (0x4dd83a) — the 64x256 FADE table,
# fade0-<x>.dat. Only the sky: those are the only three readers of 0x599ecc /
# 0x599ed0 (popxref), all inside the cloud renderer, so the ground keeps its
# colours exactly as the frames show.
#
# Why GREY AND TEAL: the sky sheet's sixteen colours are palette entries
# 112..127 (pale blues and whites), and the fade table maps a darkened colour to
# the NEAREST palette entry. Under theme c, rows 24..28 send the white entries
# to one grey (168,176,186) and the three bluest (115, 119, 120) to a teal
# (99,147,143). Mean over sky0-c's texels at row 26: (161.9, 177.0, 185.0)
# against the capture's sky band (~160, 177, 184); at row 32 (198.5, 215.9,
# 234.3) against (~196, 214, 234). That agreement is a prediction the table
# makes and the footage checks — tests/run_tests.gd pins it.
#
# Commands 1..6 of the same executor (sky-palette brighten/darken/tint/ease,
# with a palette REWRITE of entries 112..127 rather than a fade row) are decoded
# alongside and never programmed by anything in the binary but this one arm,
# which uses only 10..13 — so they are not modelled.

const CMD_FLASH := 10                 # 0x4c5348: row 0x32
const CMD_FLICKER := 11               # 0x4c535e: row 0x20 - rand % 0x18
const CMD_EASE := 12                  # 0x4c53b2
const CMD_END := 13                   # 0x4c53ea

# 0x4c4def..0x4c4e66, record by record.
const PROGRAM := [[CMD_FLASH, 2], [CMD_FLICKER, 10], [CMD_EASE, 10], [CMD_END, 0]]

const ROW_UNITY := 0x20               # fade0 row 32: the identity
const ROW_FLASH := 0x32               # `mov [0x599ed0], 0x3200`
const FLICKER_SPAN := 0x18            # `div esi` with esi = 0x18
const MIN_TURN := 8                   # `cmp [0x885720], 8 ; jbe skip`
# The executor's clock: once per main-loop ITERATION - DrawClock.iter_steps,
# the same clock Main's flash uses (clocks.md §3, brief B6). It is no longer a
# 40 Hz wall timer of ours.

var active := false                   # [0x853d70]
var on := false                       # [0x599ecc]
var row := ROW_UNITY                  # [0x599ed0] >> 8
var _index := -1                      # [0x853d72], 0xff at the arm
var _countdown := 0                   # [0x853d73], a signed byte
# The executor's own stream, [0x88420a] (the engine LCG, ror 13).
var seed: int = 0x5d0f7a11


func rand() -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return seed


# FUN_004c4dd0 — effect 17's create. `turn` is the game turn counter. Returns
# whether the storm was (re)started.
func arm(turn: int) -> bool:
	if turn <= MIN_TURN:
		return false
	active = true
	_index = -1
	_countdown = 0
	return true


# One call of FUN_004c4e70. Returns the fade row the sky draws through this
# frame, or -1 when the sky draws plain.
func step() -> int:
	if not active:
		return -1
	_countdown -= 1
	if _countdown < 1:
		_index += 1
		_countdown = int(PROGRAM[mini(_index, PROGRAM.size() - 1)][1])
	var cmd := int(PROGRAM[mini(_index, PROGRAM.size() - 1)][0])
	match cmd:
		CMD_FLASH:
			on = true
			row = ROW_FLASH
		CMD_FLICKER:
			on = true
			row = ROW_UNITY - rand() % FLICKER_SPAN
		CMD_EASE:
			on = true
			# `(0x200000 - (row << 16)) idiv countdown + (row << 16)`, then
			# `and 0xffff00ff ; sar 8` — the integer part of the row moves
			# (32 - row) / countdown of the way home, truncated.
			var acc := (row << 16) + _trunc_div((ROW_UNITY - row) << 16, _countdown)
			row = acc >> 16
		CMD_END:
			active = false
			on = false
			row = ROW_UNITY
	return row if on else -1


static func _trunc_div(a: int, b: int) -> int:
	if b == 0:
		return 0
	@warning_ignore("integer_division")
	var q := absi(a) / absi(b)
	return q if (a >= 0) == (b > 0) else -q
