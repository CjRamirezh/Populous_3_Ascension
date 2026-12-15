extends RefCounted
#
# THE DRAWN-FRAME CLOCK (docs/engine/decodes/frame_clock.md).
#
# The original's main loop (FUN_004a4450) draws one frame per iteration and
# runs ONE animation-stepper pass (FUN_004ee770, 0x4a4c9a) per iteration, after
# the frame's game turns and its draw. Everything the stepper advances is
# therefore clocked by DRAWN frames: persons' sprite frames, effect sprites,
# the preacher's gesture, the guard-tower sit, the smoke plume. Game turns
# (12/s) are a separate, wall-time accumulator.
#
# The iteration period is 1000 / cap ms measured from the iteration's START,
# with NO catch-up: the drawn rate is min(cap, what the machine manages). So
# the stepper can never run faster than the screen draws — AT MOST ONE step per
# Godot frame (a 30 fps Godot gives 30 steps/s, a 144 fps one 40).
#
# The cap is DrawFrameRateLimit (default 40, clamped 12..60), overridden by the
# in-game THROTTLE (FUN_0049cfe0): 60, bit 1 -> 24, then bit 4 -> 20, then
# bit 2 -> 14 (later tests win). Owners: bit 1 the level flyby, bit 4 any UI
# particle system live (the Discovery ribbons and the shaman-death swirl),
# bit 2 the rolling demo (set with its 14 turns a second at the start and each
# replay open, cleared on every stop; rolling-demo.md §5, frame_clock.md §1).
#
# STATE IS STATIC: the render nodes (UnitSprite, BuildingSmoke) step from it
# without being handed a reference, exactly as the engine's stepper reads
# globals. Main calls `advance` once per Godot frame in _process, after that
# frame's game turns (Main._sim_frame) - the engine's order: turns, then the
# step.

const DEFAULT_CAP := 40
const MIN_CAP := 12
const MAX_CAP := 60
const FLYBY := 1
const PARTICLES := 4
const DEMO := 2                        # the rolling demo (was named TUTORIAL)
const THROTTLE_BASE := 60

static var limit := DEFAULT_CAP        # DrawFrameRateLimit
static var throttle := 0               # bits 1 / 2 / 4
static var steps := 0                  # stepper passes taken THIS Godot frame (0 or 1)
static var frames := 0                 # total stepper passes (not paused)
static var iter_steps := 0             # main-loop ITERATIONS taken THIS Godot frame (0 or 1), PAUSED TOO
static var iterations := 0             # total iterations = [0x897981], the engine's drawn-frame counter
# THE PERSON GATE (docs/engine/decodes/pray_pose_clock.md). FUN_004ee7b0 steps
# a kind-1/kind-2 thing only when `+0x18 == [0x897981]` (it THOUGHT during this
# iteration - the think dispatcher FUN_004ed700 stamps +0x18 with the drawn-
# frame counter after every think, 0x4ed724) or when `+0x16 & 4` is clear. Every
# person carries that bit from its init (FUN_004d23d0 @0x4d23ed: +0x14 |=
# 0x40100), so a PERSON's sprite frame advances on a stepper pass only if a
# game turn ran in the same iteration: once per turn-bearing frame, at most one
# step however many turns the iteration ran. `note_turn` is called for every
# game turn; the turns that fall between two passes belong to the iteration of
# the NEXT pass (a frame's turns run before its pass, and a frame the draw cap
# gives no pass carries them on), so the flag is carried until a pass consumes
# it. `turned` is the verdict for THIS pass.
static var turn_pending := false
static var turned := false             # this Godot frame's pass, if any, follows a turn
static var person_steps := 0           # steps * turned: 0 or 1
static var _acc := 0.0
static var _iter_acc := 0.0
static var measured_fps := DEFAULT_CAP  # [0x5ca850]: iterations counted over the last whole second
static var _fps_acc := 0.0
static var _fps_n := 0


static func reset() -> void:
	limit = DEFAULT_CAP
	throttle = 0
	steps = 0
	frames = 0
	iter_steps = 0
	iterations = 0
	_acc = 0.0
	_iter_acc = 0.0
	turn_pending = false
	turned = false
	person_steps = 0
	measured_fps = DEFAULT_CAP
	_fps_acc = 0.0
	_fps_n = 0


static func set_limit(hz: int) -> void:
	limit = clampi(hz, MIN_CAP, MAX_CAP)
	# [0x5ca850] is the cap until a whole second has been counted; a live
	# change of the cap restarts that sample so fps() follows at once.
	measured_fps = limit
	_fps_acc = 0.0
	_fps_n = 0


static func set_throttle(bits: int) -> void:      # FUN_0049cf90
	throttle |= bits


static func clear_throttle(bits: int) -> void:    # FUN_0049cfa0
	throttle &= ~bits


# FUN_0049cfe0 then FUN_0049cfc0: the throttle only applies in game with any
# bit set; the cap it names is 60 unless a bit lowers it (last test wins).
static func cap_hz() -> int:
	if throttle == 0:
		return limit
	var c := THROTTLE_BASE
	if (throttle & FLYBY) != 0:
		c = 24
	if (throttle & PARTICLES) != 0:
		c = 20
	if (throttle & DEMO) != 0:
		c = 14
	return c


# The iteration period in INTEGER milliseconds: `1000 idiv cap` (0x4a45a1..
# 0x4a45d5, held by the clk_frame_cap fixture): 60 -> 16 ms (62.5/s), 40 -> 25,
# 24 -> 41 (24.39/s), 14 -> 71 (14.08/s), 12 -> 83. Truncated, never rounded.
static func period_ms(cap: int) -> int:
	return 1000 / maxi(cap, 1)


static func period_s() -> float:
	return float(period_ms(cap_hz())) / 1000.0


# [0x5ca850] as the engine reads it: the measured rate, clamped down to the cap
# on the throttled branch (0x4a47af) - and never above the cap in practice.
static func fps() -> int:
	return mini(measured_fps, cap_hz())


# pointer_actions.md §4.3: the action glyph steps when
# `256 * (iteration - last) > (256 * fps) / 12`, i.e. every fps/12 + 1 drawn
# frames (4 at the default 40: 10 Hz).
static func glyph_step_due(iteration: int, last: int, fps_now: int) -> bool:
	return 256 * (iteration - last) > (256 * fps_now) / 12


# One Godot frame of wall time. Returns the stepper passes to run: 0 or 1,
# NEVER more (the engine cannot step faster than it draws). `paused` is the
# stepper's own gate ([0x89c661] & 2): no pass, and the accumulator is not
# charged for the time spent paused.
static func note_turn() -> void:
	turn_pending = true


static func advance(delta: float, paused := false) -> int:
	steps = 0
	iter_steps = 0
	turned = false
	person_steps = 0
	var period := period_s()
	# The ITERATION clock ([0x897981]; clocks.md §3) never stops for pause: the
	# blink table, the info-popup driver, the camera flight, the victory flash,
	# the sky storm and the sink dust's model draw all run on it.
	_iter_acc += delta
	if _iter_acc >= period:
		_iter_acc = minf(_iter_acc - period, period)
		iter_steps = 1
		iterations += 1
		_fps_n += 1
	# FUN_0049c9f0 (0x4a46e1, every iteration): once >= 1000 ms have passed,
	# store the iterations counted since the last sample.
	_fps_acc += delta
	if _fps_acc >= 1.0:
		_fps_acc -= 1.0
		measured_fps = _fps_n
		_fps_n = 0
	if paused:
		_acc = 0.0
		return 0
	_acc += delta
	if _acc >= period:
		_acc = minf(_acc - period, period)
		steps = 1
		frames += 1
		turned = turn_pending
		turn_pending = false
		person_steps = 1 if turned else 0
	return steps
