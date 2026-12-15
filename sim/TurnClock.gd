extends RefCounted
#
# THE TURN SCHEDULER (docs/engine/decodes/clocks.md §1, §2; rule 4).
#
# The original runs ONE game-turn clock for everything in the turn: people,
# buildings, spells, the mana economy, the computer players, the endgame check,
# the message timers. Its scheduler, FUN_004a5590, runs once per drawn frame
# (main-loop iteration) against the wall clock:
#
#   period = 1000 idiv [0x89d161]                ; 12 turns a second -> 83 ms
#   if [0x89d184] == 0: deadline = now - 1        ; level start
#   while now > deadline:                         ; strictly greater
#       if gather():                              ; one INPUT turn
#           execute the gathered orders
#           repeat speed + 1: one GAME turn       ; (or the message box's turn)
#       deadline += period                        ; also when the gather failed
#
# With a computer player in play the gather succeeds at most once per frame (a
# computer's ring entry is pushed once per iteration, 0x4a4b65), so the second
# and later overdue deadlines of one frame are LOST: their time is spent and no
# turn runs. A machine drawing under 12 fps therefore slows the game.
#
# This class is that scheduler, run by Main once per Godot frame (`frame`) on
# the frame's own wall time. Main then runs each input turn it returns: the
# orders, then `speed + 1` game turns, each ONE call of Main._sim_turn. Nothing
# accumulates time below the turn: a game turn is the simulation step.
#
# The clock `now_us` is the sum of the frames' deltas, not the OS clock, so a
# run whose frame times are synthetic (Godot's --fixed-fps N gives every frame
# exactly 1/N s) runs exactly the same turns every time.

const INPUT_TURN_MS := 83                                  # 1000 idiv [0x89d161] (= 12)
const PERIOD_S := float(INPUT_TURN_MS) / 1000.0            # one game turn of game time

var input_turns := 0          # [0x89d184], one per gathered deadline, never speed-scaled
var game_turns := 0           # [0x89d188], speed + 1 per gathered deadline
# 1 while a game turn is being run (Main's per-turn systems were written as
# `for _t in range(due)` loops when a step could hold 0 or 1 turns; a step now
# IS one turn, so they run once).
var due := 0
# THE PERIOD in ms: `1000 idiv Turns Per Second`. 83 in play; the Rolling Demo
# sets 71 because 0x4b36e0 raises Turns Per Second to 14 while it plays
# (docs/formats/rolling-demo.md §5).
var period_ms := INPUT_TURN_MS
var now_us := 0               # the scheduler's wall clock: frame deltas summed, µs
var deadline_ms := INPUT_TURN_MS - 1   # an unseeded clock waits one period
var gate_drops := 0           # deadlines lost to the one-per-frame gather rule
var _start_pending := false
# When the newest input turn and the newest GAME turn nominally happened (ms on
# `now_us`'s clock: the deadline they consumed, + 1, so the level's first turn
# is at the first frame's `now`), and the speed it ran at.
var input_ms := 0
var game_ms := 0
var game_speed := 0


# The main loop's BLINK BYTES (FUN_004a4450, 0x4a470b..0x4a472b, every
# iteration): byte [0x897985 + k] = (input_turn / k) & 1 for k = 1..7 — a
# square wave of period 2k input turns at 50% duty. k = 3 ([0x897988]) is the
# Armageddon caption; k = 2 ([0x897987]) the D3D hover shade; k = 6
# ([0x89798b]) the starved spell gauge. Oracle: gamedata/oracle/blink_bytes.json
# (docs/engine/decodes/armageddon.md §8.5).
static func blink(input_turn: int, k: int) -> bool:
	@warning_ignore("integer_division")
	return ((input_turn / k) & 1) != 0


func reset() -> void:
	input_turns = 0
	game_turns = 0
	due = 0
	now_us = 0
	deadline_ms = period_ms - 1
	gate_drops = 0
	_start_pending = false
	input_ms = 0
	game_ms = 0


# LEVEL START (FUN_004a5590, 0x4a55b2): while the input-turn counter is 0 the
# scheduler sets the deadline to `now - 1`, so the level's FIRST turn runs in
# its first frame, not one period later; load time is never simulated
# (docs/engine/decodes/level_start_order.md §2). Armed here, applied by the
# next `frame`.
func start_level() -> void:
	_start_pending = true


# ONE MAIN-LOOP ITERATION of wall time `delta_s`. Returns how many input turns
# to run in it. `one_per_frame` is the gather rule with a computer player in
# play (every campaign level): after the first, an overdue deadline is lost.
# False (a harness --time-scale fast-forward) runs every overdue deadline, as
# the exe does with no computer player.
func frame(delta_s: float, one_per_frame := true) -> int:
	now_us += int(round(maxf(delta_s, 0.0) * 1000000.0))
	@warning_ignore("integer_division")
	var now := now_us / 1000                               # timeGetTime: whole ms
	if _start_pending:
		_start_pending = false
		deadline_ms = now - 1
	var n := 0
	while now > deadline_ms:
		if n == 0 or not one_per_frame:
			n += 1
			input_ms = deadline_ms + 1
		else:
			gate_drops += 1                                # the failed gather
		deadline_ms += period_ms
	return n


# An input turn runs (the gather succeeded): [0x89d184] += 1 (0x43e871).
func begin_input() -> void:
	input_turns += 1


# A game turn runs: [0x89d188] += 1 (0x4ec703, the top of FUN_004ec6f0).
func advance_game(speed := 0) -> void:
	game_turns += 1
	due = 1
	game_ms = input_ms
	game_speed = speed


# HOW FAR THE DRAWN WORLD IS PAST THE NEWEST GAME TURN, in turns of game time:
# the wall time since that turn's deadline, times `speed + 1` (at game speed s
# an input turn carries s + 1 turns of game time). Not clamped: a reader that
# extrapolates the last move (the engine's walker draw) runs on past 1 when the
# next turn is late. 0 before any turn.
func age_turns() -> float:
	if game_turns == 0:
		return 0.0
	var since := float(now_us) / 1000.0 - float(game_ms)
	return maxf(since, 0.0) * float(game_speed + 1) / float(period_ms)


# The same in INPUT turns: the wall time since the newest turn's deadline over
# the period, never scaled by game speed. This is the engine's share for the
# walker draw: FUN_0046f080 scales the move by frames-since x [0x5ca84c] /
# [0x5ca850], and [0x5ca84c] counts INPUT turns a second ([0x89d184],
# FUN_0049c9f0), so at game speed s the figure slides along the LAST of the
# s + 1 moves for one input turn and then jumps the rest
# (docs/engine/decodes/walker_draw.md §1, §4).
func age_input_turns() -> float:
	return age_turns() / float(game_speed + 1)


# The same in game seconds.
func age_s() -> float:
	return age_turns() * PERIOD_S


# How far through the current game turn we are, 0..1 - what a smoothly gliding
# thing interpolates its last move by (prev -> pos).
func frac() -> float:
	return clampf(age_turns(), 0.0, 1.0)


# THE ENGINE'S DRAWN POINT, one axis (FUN_0046f080's prologue, D3DPopTB
# 0x46f08a..0x46f101; docs/engine/decodes/walker_draw.md, oracle draw_lerp):
# the position `p` LESS the last move `v` (+0x43.., the set-position's new - old)
# plus `v * num idiv den`, where num = frames since the think stamp x the input
# turns counted last second ([0x5ca84c]) and den = the frames counted last
# second ([0x5ca850]). `lerp` false (no +0x14 & 0x100, paused, a zero frame
# count or a zero den) leaves the bare `p - v`. All s16: the result is 16-bit.
# GDScript's int `/` truncates toward zero, as `idiv` does.
static func engine_lerp(p: int, v: int, num: int, den: int, lerp := true) -> int:
	var d := p - v
	if lerp and num != 0 and den != 0:
		d += (v * num) / den
	return d & 0xffff


# The same in game time, for Main: `k` is `age_turns()`, never clamped - the
# engine runs past 1 when a think is late, along the last move. Measured from
# the turn's DEADLINE rather than from the frame that ran it, a steady walker's
# drawn point is continuous across the up-to-one-frame delay between the two.
static func engine_lerp_f(p: int, v: int, k: float) -> int:
	return (p - v + int(float(v) * k)) & 0xffff


# DRAWING A WALKER EVERY FRAME, the "lag" reading (Main._replace_walkers,
# `--gfx walker_draw=lag`). A turn's move is known from the first frame after
# its deadline, so a reader drawing DRAW_LAG_S (one turn) behind the newest
# deadline always lies inside one of the last two steps and never has to
# extrapolate.
const DRAW_LAG_S := PERIOD_S


# Which of the last two steps the lagged moment `age - DRAW_LAG_S` falls in,
# and how far along: Vector2(0, f) = the newest (opx -> px), Vector2(1, f) = the
# one before (oopx -> opx). f is clamped to 0..1.
static func lagged_step(age: float) -> Vector2:
	var s := age - DRAW_LAG_S                    # relative to the newest turn, <= 0
	if s >= -PERIOD_S:
		return Vector2(0, clampf((s + PERIOD_S) / PERIOD_S, 0.0, 1.0))
	return Vector2(1, clampf((s + 2.0 * PERIOD_S) / PERIOD_S, 0.0, 1.0))


# The harness's sim tick (`sim_ticks`) after game turn `g`: GAME TIME x 20.
# Every harness flag, script and doc counts 20 Hz ticks (--ticks, --quit-tick,
# --spawn's turn, --click, ...), so the count is kept, defined exactly as the
# old 20 Hz loop reached it: that loop had run game turn g by its tick
# ceil(period * g / 50) - 1 (its first tick ran turn 1). Strictly increasing,
# by 1 or 2 a turn.
static func ticks_at(g: int, period := INPUT_TURN_MS) -> int:
	if g <= 0:
		return 0
	@warning_ignore("integer_division")
	return (period * g - 1) / 50
