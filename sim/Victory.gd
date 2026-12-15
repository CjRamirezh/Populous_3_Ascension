extends RefCounted
# WIN AND LOSE — the engine's `check_win_lose`, `D3DPopTB.exe 0x00418e30`.
#
# Decoded in docs/formats/victory-and-endgame.md section C (and first sketched
# in docs/formats/objectives.md). That document is the home for the reasoning;
# this header only names the addresses each constant came from, so a reader
# here can check a number without leaving the file.
#
# THE SHAPE, and the two things about it that surprise people:
#
#   * It never consults OBJECTIV.DAT. Those records are permanent CAMPAIGN
#     UNLOCKS — satisfying one ORs a bit into the spell/building mask. Victory
#     itself is the generic "every other tribe is gone" test below. Anything a
#     level wants beyond that comes from its AI script's TRIGGER_LEVEL_WON /
#     TRIGGER_LEVEL_LOST.
#   * The enemy scan starts at player 1 and does NOT skip the local player
#     (`0x00418efc` seeds the index at 1). The engine is assuming the human is
#     player 0. We reproduce that rather than "fixing" it — see `_scan_from`.
#
# THE CLOCK: every 16th turn, and never before turn 17.
#     0x00418e39   test byte [0x89d188], 0xf   -> return if non-zero
#     0x00418e46   cmp dword [0x89d188], 0x10  -> return if <= 0x10
#
# THE PLAYER RECORD: base 0x0089d1c8, stride 3173 (0xc65), four slots. The
# stride is worth remembering — it also identifies the array the route planner
# indexes (docs/engine/pathfinding.md).
#     +0x881 (2177)  the player's PEOPLE LIST head (next at +8; the census pushes
#                    every person on it) — NOT the shaman, who is +0x89d
#                    (armageddon.md §2.5; corrected 2026-10-20)
#     +0x91d (2333)  POPULATION — the quantity both tests read
#     +0x93f (2367)  flags: bit 2 suppresses the whole test, bit 4 forces a win
#     +0x949 (2377)  the eliminated marker, which is also a post-death timer
#     +0xc20 (3104)  slot active
#
# THE MARKER `+0x949` does double duty and the order matters: it is set to 1 at
# the moment of elimination, and then every 16-turn call bumps it by 0x10 up to
# a ceiling of 0x60 (0x00418e91..0x00418e99). So it is both "this tribe is out"
# and "how long ago", which is what the endgame flash and the camera jump read.
#
# A SLOT THE LEVEL NEVER FILLS STARTS AT 0x61, not 0. The header's player count
# ([0x96eac0], .hdr +0x58) can exceed the tribes placed — level 2 says 4 and
# places only blue and green — and the slot init 0x42b660 (from 0x42b7f0, every
# p < [0x96eac0]) activates all of them (+0xc20 = 1, +0x949 = 0). The object
# loader that runs next, FUN_00484a10 (from 0x42b3c8), tallies the records per
# owner (0x484f35) and then sets +0x949 = 0x61 for every slot whose tally is
# zero (0x485137..0x48513c, through ecx = 0x89db11, which is why a search for
# a store to `+0x949` does not find it). 0x61 is already past the ramp's
# ceiling, so such a slot is never eliminated, never flashes the sky, never
# counts as a tribe destroyed, and its panel gem is never drawn (0x419480:
# marker > 0x60). See `mark_absent` and LevelObjects.owner_counts; oracle
# `level_owner_counts`.

const PopPeople = preload("res://sim/People.gd")

# --- the clock (0x00418e39, 0x00418e46) ---
const TURN_MASK := 0xf
const FIRST_TURN := 0x11

# --- the marker ramp (0x00418e91, 0x00418e96) ---
const MARK_ELIMINATED := 1
const MARK_STEP := 0x10
const MARK_CAP := 0x60
# --- a slot with no level objects (FUN_00484a10, 0x48513c) ---
const MARK_ABSENT := 0x61

# --- player flag bits at +0x93f (0x00418eef, 0x00418f93) ---
# DECODED 2026-10-21 (ai_worship_residue.md §5, oracle aiw_victory): bit 2 is
# TRIGGER_LEVEL_LOST's FORCE LOSE (`0x49a1f0`: `+0x93d |= 0x20000`) - every
# local follower is killed first (0x41905e..), then the LOSE branch runs. It
# was read as "suppress the endgame" until B-AIW4. Bit 4 is TRIGGER_LEVEL_WON
# (`0x49a1c0`: `+0x93d |= 0x40000`).
const FLAG_FORCE_LOSE := 2
const FLAG_FORCE_WIN := 4       # win even while an enemy still stands

const OUTCOME_NONE := 0
const OUTCOME_WON := 1
const OUTCOME_LOST := 2

# The engine walks four slots unconditionally when ramping the marker
# (`mov eax, 4` at 0x00418e69) even though the level may use fewer.
const SLOTS := 4

var local_player := 0
var player_count := 2            # the engine's [0x0096eac0]
var outcome := OUTCOME_NONE

# player -> +0x949. Absent means zero, i.e. still in the game.
var mark := {}
# player -> +0x93f. Absent means no flags.
var flags := {}
# Players eliminated this run, oldest first. The engine keeps only the most
# recent (0x0089d165, the camera jump's argument); the whole order is cheap
# and a test can assert on it.
var eliminated := []
# `[0x00969dce + 0x30*me]` — "tribes destroyed" by the local player.
var tribes_destroyed := 0

# Injected rather than reaching into People directly, so the rule can be tested
# on a table of numbers with no world, no sprites and no level. `population`
# takes a player id and returns a head count; `slot_active` mirrors +0xc20.
var population: Callable = Callable()
var slot_active: Callable = Callable()
# Callable(player) -> int: kill every one of that player's people with his own
# health as damage (`FUN_004da080(t, -1, hp, 1)` after clearing +0x14 bits
# 0x8000 shield and 0x80000 bloodlust, 0x41905e..). Returns how many.
var kill_all: Callable = Callable()
# Players handed to the elimination cleanup (`FUN_0041b8b0`) on THIS call,
# in call order - the LOSE branch's own tribe included (0x41b8b0(me)).
var cleanup_calls := []
# How many local people the force-lose branch killed on this call.
var killed_last := 0

# Set when a tribe is eliminated on this call, so the caller can arm the flash
# (`FUN_0041b8b0`) without Victory knowing anything about rendering.
var just_eliminated := []


func _init(pop_source = null, local := 0, players := 2) -> void:
	local_player = local
	player_count = players
	if pop_source != null and pop_source is PopPeople:
		var people = pop_source
		population = func(p: int) -> int: return people.count(p)


# The object loader's last step, 0x485132..0x485151: for all four slots, a
# zero per-owner tally (LevelObjects.owner_counts) sets +0x949 = 0x61. Call it
# once at level load, after the slot init and before the first evaluation.
func mark_absent(counts: Array) -> void:
	for p in range(SLOTS):
		if p < counts.size() and int(counts[p]) == 0:
			mark[p] = MARK_ABSENT


func _flag(player: int) -> int:
	return int(flags.get(player, 0))


func _mark(player: int) -> int:
	return int(mark.get(player, 0))


# Player record `+0x949` - the ELIMINATED marker, any nonzero value
# (victory-and-endgame.md C.1). Public for `People.home_gone`: FUN_004d92b0 tests
# `dword [0x89db11 + 3173 * home] != 0` (mover.md §4.2).
func marker(player: int) -> int:
	return _mark(player)


# People.home_gone: a hypnotised man's home tribe has been eliminated.
func home_gone(player: int) -> bool:
	return _mark(player) != 0


# FUN_0041b5e0: the surviving-player count. All four slots (`mov edx, 4`),
# counting one whose `+0xc20` is set and whose `+0x949` marker is still 0.
# FUN_004e32a0 lets the survivors of a LOST game celebrate only once this is
# <= 1 (victory-and-endgame.md B.2).
func surviving_players() -> int:
	var n := 0
	for p in range(4):
		if _active(p) and _mark(p) == 0:
			n += 1
	return n


func _pop(player: int) -> int:
	if population.is_null():
		return 0
	return int(population.call(player))


func _active(player: int) -> bool:
	# +0xc20. With no source injected every slot inside player_count counts as
	# active, which is what a level with no spectators looks like.
	if slot_active.is_null():
		return player < player_count
	return bool(slot_active.call(player))


# The engine's own scan bound. It starts at 1 and never skips the local player,
# so a local player of 0 is assumed. Split out and named so the assumption is
# visible rather than buried in a loop, and so a test can state it.
func _scan_from() -> int:
	return 1


# Run one evaluation. `turn` is the game turn counter (the engine's
# [0x0089d188]). Returns the outcome, which is also left in `outcome`.
func evaluate(turn: int) -> int:
	just_eliminated = []
	cleanup_calls = []
	killed_last = 0
	# 0x00418e39 / 0x00418e46 — the 16-turn cadence and the warm-up.
	if (turn & TURN_MASK) != 0 or turn <= FIRST_TURN - 1:
		return outcome

	# 0x00418e7f — ramp every already-eliminated ACTIVE slot's marker. This
	# runs unconditionally, before any win or lose test, over all four slots —
	# and it runs AFTER THE GAME IS DECIDED too. The evaluator has no outcome
	# gate of its own (0x418e30 starts with the cadence test and goes straight
	# into this loop) and its one caller, 0x4ec79d, is gated only on the
	# slot-99 bit [0x89c666]&2 and the land-shaping phase [0x89d17c]&0x20. So
	# while "Level Complete" blinks and the sim still runs, the beaten tribe's
	# marker keeps climbing 1 -> 0x11 .. 0x51 -> 0x61, and at 0x61 its panel
	# icon is gone (0x49d630 / 0x419480: drawn while mark <= 0x60). The outcome
	# latch used to sit ABOVE this loop, which froze the marker at 1 and left
	# the icon flickering forever (2026-10-21).
	for p in range(SLOTS):
		var m := _mark(p)
		if m != 0 and _active(p) and m < MARK_CAP:
			mark[p] = m + MARK_STEP

	if outcome != OUTCOME_NONE:
		return outcome

	# 0x00418eb5 — I am already out; nothing further is decided for me.
	if _mark(local_player) != 0:
		return OUTCOME_NONE

	var me_flag := _flag(local_player)
	# 0x00418ee9 / 0x00418ef6 - LOSE: my population is gone, or bit 2 (the
	# script's TRIGGER_LEVEL_LOST) says so. Bit 2 first kills every local
	# person (0x41905e); the test runs BEFORE the enemy scan, so a mutual
	# wipe-out is a loss.
	if _pop(local_player) == 0 or (me_flag & FLAG_FORCE_LOSE) != 0:
		if (me_flag & FLAG_FORCE_LOSE) != 0 and not kill_all.is_null():
			killed_last = int(kill_all.call(local_player))
		mark[local_player] = _mark(local_player) + 1
		cleanup_calls.append(local_player)
		outcome = OUTCOME_LOST
		return outcome

	# 0x00418f15 — the elimination scan.
	var any_alive := false
	for p in range(_scan_from(), player_count):
		if _mark(p) != 0:
			continue
		if _pop(p) == 0:
			mark[p] = MARK_ELIMINATED
			cleanup_calls.append(p)
			eliminated.append(p)
			just_eliminated.append(p)
			tribes_destroyed += 1
		else:
			any_alive = true

	# 0x00418f7a — someone is left, and I have no force-win flag.
	if any_alive and (me_flag & FLAG_FORCE_WIN) == 0:
		return OUTCOME_NONE

	outcome = OUTCOME_WON
	return outcome
