extends RefCounted
# MANA — the player's spell currency, decoded from D3DPopTB.exe.
#
# Reasoning, addresses and the search boundaries behind every OPEN note are in
# docs/engine/mana.md. This header names the address each constant came from so
# a number can be checked without leaving the file.
#
# THE WHOLE RULE, in four lines:
#
#     every 4th game turn          (turn & [0x005aa44c]) == 0, mask 3, 0x4ecad8
#     delta = (SUM person_mana * adj) >> 8            0x4ed470..0x4ed491
#     adj   = player[+0xc1f] == 2 ? 320 : 128         human 125%, computer 50%
#             (HUMAN_/COMPUTER_MANA_ADJUST, read via use_constants)
#     pool  = clamp(pool + delta, 0, 1000000)         0x41ad1c..0x41ad4d
#
# WHERE IT LIVES: `player[+0x94d]` (s32) in the 3173-byte player record at
# 0x0089d1c8. It has exactly ONE inlet — the delta accumulator `player[+0x955]`,
# zeroed at 0x41ad4d after each commit.
#
# `player[+0xc1f]` IS THE PLAYER KIND, 1 = computer and 2 = human, and it is
# the same byte the route planner reads to pick a route-length cap
# (0x00420ab8; docs/engine/pathfinding.md). Two subsystems, one field.
#
# THE BUSY RATE — FUN_0041af80, held to the exe by the `person_mana` oracle
# fixture (6120 staged person records). For a brave (15 v 4) and the warrior,
# spy and firewarrior (5 v 4):
#
#     busy = person[+0x0c] & 0x800000      inside a building (FUN_004d80e0)
#         or person[+0xa7] != 0            holding a command (Person.command_type)
#
# and the PREACHER's arm (0x41b01d) adds one more gate: a command of type
# 0x11/0x1f/0x20 — preaching — that is live and current while he is in state
# 10 or 0x21 (FUN_004df0e0) pays busy ONLY while `+0x76 & 0x40` is set, which
# FUN_0043a4d0 sets each sweep that catches someone (FUN_0043abf0 != 0) and
# clears each sweep that catches nobody. A preacher sitting with no audience
# earns the idle 4; any other command earns 5.
#
# +0xa7 is non-zero exactly while a command is held (written only at the
# command start 0x43335f and the retire 0x43668a; docs/engine/mana.md §4c).
# So a brave the player MOVES earns 15 while he walks and 4 from the turn he
# arrives — the move handler finishes on arrival and is retired — and a crew
# member, a wood gatherer, a worshipper, a hut-bound walker, an attacker and a
# preacher with listeners all earn the busy rate for as long as they work.
# AND `mana_f` IS NOT THE INCOME TABLE. sim/Person.gd carries a `mana_f` column
# from `constant.dat` and it is tempting — it has a plausible number per type.
# `MANA_F_BRAVE`, `_WARR`, `_PREACH`, `_SPY` and `_SWARR` have **zero .text
# references in either executable**; only `MANA_F_SHAMEN` (0x5a71cc) is read,
# at 0x41b092. The live constants are the four below. Do not wire `mana_f` in.

const PopPerson = preload("res://sim/Person.gd")
const Souls = preload("res://sim/Souls.gd")
const Frost = preload("res://sim/Frost.gd")   # OURS: the Blizzard's half-rate gate

# --- the clock (0x004ecad8, mask at [0x005aa44c]) ---
const MANA_TURN_MASK := 3

# --- the pool (0x0041ad1c .. 0x0041ad4d) ---
const MAX_MANA := 1000000                 # [0x005aa408]

# --- the per-kind scale, 8.8 fixed point (0x004ed470 / 0x004ed479) ---
const KIND_COMPUTER := 1
const KIND_HUMAN := 2
const ADJ_HUMAN := 320                    # [0x005aa41c] = 125%
const ADJ_COMPUTER := 128                 # [0x005aa420] =  50%
const ADJ_SHIFT := 8

# --- the per-person contribution (0x0041af80, jump table 0x0041b0a0) ---
# The table is indexed `person[+0x2b] - 2`, so it covers subtypes 2..7 and
# everything outside that range — NONE, WILD, ANGEL — contributes nothing.
const IDLE_BRAVES := 4                    # [0x005aa5bc]
const IDLE_SPECIALS := 4                  # [0x005aa5c0]
const BUSY_BRAVES := 15                   # [0x005aa5c4]
const BUSY_SPECIALS := 5                  # [0x005aa5c8]
const SHAMAN_MANA := 30                   # MANA_F_SHAMEN, [0x005a71cc]

# THE CONSTANTS ABOVE ARE FALLBACKS, NOT THE NUMBERS THAT RUN. Every one is a
# constant.dat binding row (docs/engine/constants.md), so the live values are
# read from the loaded data by `use_constants` — the value the exe's loader
# FUN_0049c1a0 leaves at each target, flag-1 rows already in 8.8
# (HUMAN_MANA_ADJUST is the file's 125, stored (125 << 8) / 100 = 320). The
# consts stay as what a missing gamedata/ degrades to, and test_bound_constants
# asserts they equal the shipped runtime values. Static, because the rule is
# global (one balance sheet per process) and person_mana is static.
static var max_mana := MAX_MANA                  # MAX_MANA
static var adj_human := ADJ_HUMAN                # HUMAN_MANA_ADJUST (8.8)
static var adj_computer := ADJ_COMPUTER          # COMPUTER_MANA_ADJUST (8.8)
static var idle_braves := IDLE_BRAVES            # MANA_IDLE_BRAVES (no file line)
static var idle_specials := IDLE_SPECIALS        # MANA_IDLE_SPECIALS (no file line)
static var busy_braves := BUSY_BRAVES            # MANA_BUSY_BRAVES (no file line)
static var busy_specials := BUSY_SPECIALS        # MANA_BUSY_SPECIALS (no file line)
static var shaman_mana := SHAMAN_MANA            # MANA_F_SHAMEN, person[7]+0x0a


# Install the loaded balance sheet (a GameConstants). Main calls it once the
# constants are loaded; a null leaves the fallbacks.
static func use_constants(c) -> void:
	if c == null:
		return
	max_mana = c.runtime("MAX_MANA", MAX_MANA)
	adj_human = c.runtime("HUMAN_MANA_ADJUST", ADJ_HUMAN)
	adj_computer = c.runtime("COMPUTER_MANA_ADJUST", ADJ_COMPUTER)
	idle_braves = c.runtime("MANA_IDLE_BRAVES", IDLE_BRAVES)
	idle_specials = c.runtime("MANA_IDLE_SPECIALS", IDLE_SPECIALS)
	busy_braves = c.runtime("MANA_BUSY_BRAVES", BUSY_BRAVES)
	busy_specials = c.runtime("MANA_BUSY_SPECIALS", BUSY_SPECIALS)
	shaman_mana = c.runtime("MANA_F_SHAMEN", SHAMAN_MANA)

var pool := {}                            # player -> mana
var kind := {}                            # player -> KIND_*, default computer
# Injected, like Victory's: `count.call(player, subtype)` returns a head count.
# Keeps the rule testable on a table of numbers with no world and no sprites.
var count: Callable = Callable()


var _people_ref = null
# owner -> {subtype: n} of people carrying FLAG_IN_BUILDING; refreshed once per
# mana turn by `refresh_busy`, which `turn` calls.
var busy := {}
const FLAG_IN_BUILDING := 0x800000


func _init(people_source = null) -> void:
	if people_source != null:
		var people = people_source
		_people_ref = people_source
		count = func(p: int, st: int) -> int: return people.count(p, st)


func refresh_busy() -> void:
	busy.clear()
	if _people_ref == null:
		return
	for q in _people_ref.list:
		if bool(q.get("dead", false)) or not is_busy(q):
			continue
		var o := int(q.get("owner", -1))
		var st := int(q.get("subtype", 0))
		if not busy.has(o):
			busy[o] = {}
		busy[o][st] = int(busy[o].get(st, 0)) + 1


# FUN_0041af80's choice for one of OUR people: the engine's inputs derived from
# the fields our modules keep. The shaman's row never asks (flat rate).
static func is_busy(q: Dictionary) -> bool:
	var inside := (int(q.get("flags", 0)) & FLAG_IN_BUILDING) != 0
	var a7 := PopPerson.command_type(q)
	# Our preacher runs his sermon from his idle state (10), the state
	# FUN_004df0e0 asks for; the sermon IS the current, live command.
	var live := preach_live(PopPerson.STATE_IDLE, a7, false)
	var st := int(q.get("subtype", 0))
	return engine_busy(st, inside, a7, live, bool(q.get("preach_hit", false)))


# FUN_004df0e0: is he in state 10 or 0x21 with a live current command of type
# 0x11, 0x1f or 0x20 (the preaching commands, all run by FUN_0043a4d0)?
static func preach_live(state: int, cmd_type: int, cmd_done: bool) -> bool:
	if state != PopPerson.STATE_IDLE and state != 0x21:
		return false
	if cmd_type == 0 or cmd_done:
		return false
	return cmd_type == 0x11 or cmd_type == 0x1f or cmd_type == 0x20


# FUN_0041af80's busy test, on the engine's own inputs: `inside` is
# +0x0c & 0x800000, `a7` the current command type, `live` FUN_004df0e0's
# answer, `f40` +0x76 & 0x40. Only the preacher's row reads the last two.
static func engine_busy(subtype: int, inside: bool, a7: int, live: bool, f40: bool) -> bool:
	if inside:
		return true
	if a7 == 0:
		return false
	if subtype == PopPerson.M_PERSON_RELIGIOUS and live:
		return f40
	return true


# The engine's `0x0041af80`: what one person of this subtype is worth this turn.
# `busy` is FUN_0041af80's choice — `engine_busy` above (see the header).
static func person_mana(subtype: int, busy := false) -> int:
	match subtype:
		PopPerson.M_PERSON_BRAVE:
			return busy_braves if busy else idle_braves
		PopPerson.M_PERSON_WARRIOR, PopPerson.M_PERSON_RELIGIOUS, \
		PopPerson.M_PERSON_SPY, PopPerson.M_PERSON_SUPER_WARRIOR:
			return busy_specials if busy else idle_specials
		PopPerson.M_PERSON_MEDICINE_MAN:
			# Flat — the shaman's row does not consult the busy flag at all.
			return shaman_mana
	# Outside the jump table's range: WILD, ANGEL, NONE, and any ghost.
	return 0


func player_kind(player: int) -> int:
	return int(kind.get(player, KIND_COMPUTER))


func adjust_for(player: int) -> int:
	return adj_human if player_kind(player) == KIND_HUMAN else adj_computer


func mana(player: int) -> int:
	return int(pool.get(player, 0))


func set_mana(player: int, v: int) -> void:
	pool[player] = clampi(v, 0, max_mana)


# GIVE_MANA_TO_PLAYER (0x41a4f0): `player[+0x955] += n`, the delta accumulator —
# it lands, through the trainers' split like any income, on the next mana tick.
var pending: Dictionary = {}

# `player[+0x95d]`: the last mana update's income (0x4ed499), what the panel's
# charge-rate bar and hint 605 compare the estimate against.
var last_income := {}
# The building-training draw of the last commit, `(delta * 128) >> 8` (0x41a753)
# when any training building was receiving, else 0 — the `half` that
# `player[+0x961]` adds (SpellCharges.charge_rate_estimate).
var last_half := {}
# `[0x89d161]`, the turns-per-second byte; 12 at the default speed.
const TURNS_PER_SECOND := 12


func give(player: int, n: int) -> void:
	pending[player] = int(pending.get(player, 0)) + n


# --- the PENDING POOL and its drip (FUN_0041a500; FUN_0041a590 0x41a5e1..0x41a68f) ---
#
# A second inlet beside the delta: `player[+0x951]`, a store of mana that is fed
# into the delta a few at a time. FUN_0041a500(player, n) adds to it and arms a
# HOLD, `player[+0xa05] = 1000` turns (50 when `[0x89c661] & 8`, the network-game bit).
# Its callers are the shaman-death credit (FUN_004d5fe0, 0x4d6075) and the
# Discovery's mana grant (0x4fb037 case 6), which zeroes the hold again at
# 0x4fb0e6 so its drip starts at once. The only other thing that touches the
# hold is the death swirl's LANDING (FUN_00482290, 0x482927), which zeroes the
# LOCAL player's ([0x89c6f0]) — so a credit to a computer player waits out the
# whole 1000 turns. (Searched: the absolute operand 0x89dbcd, +0xa05 of player
# 0, occurs at exactly 0x48292b and 0x4fb0ea in .text.)
#
# The drip, at the top of every commit, before the `delta != 0` test:
#
#     if hold != 0:  hold -= 1                                  0x41a686 (word)
#     elif pend != 0:
#         if step == 0:                                         0x41a5ff
#             q = pend / 1500                                   0x41a609
#             step = q < 24 ? max(1, (word)(pend / 24)) : 1500  0x41a613..0x41a63c
#             if q > 240:  step = (word)(pend / 240)            0x41a645..0x41a657
#         n = min((s16)step, pend)                              0x41a65e
#         delta += n ; pend -= n                                0x41a66b..0x41a673
#         if pend == 0:  step = 0                               0x41a679
#
# so a credit of any size reaches the delta in at most 24..240 equal steps (a
# step of 1500 in between), and the step is chosen once and kept until the
# store empties. Held to the exe by the `mana_commit` oracle fixture.
const HOLD_TURNS := 1000                  # a 16-bit store of 0x3e8 to +0xa05 at 0x41a52e
const HOLD_TURNS_FAST := 50               # ... 0x32 at 0x41a538, `[0x89c661] & 8`
const DRIP_QUANTUM := 1500                # the constant 0x5dc at 0x41a609
const DRIP_MIN_STEPS := 24                # the bound 0x18 compared and loaded (0x41a609 region)
const DRIP_MAX_STEPS := 240               # the bound 0xf0 compared
var drip_pool: Dictionary = {}            # player -> `+0x951`
var drip_hold: Dictionary = {}            # player -> `+0xa05`
var drip_step: Dictionary = {}            # player -> `+0xa07`
var hold_fast := false                    # `[0x89c661] & 8`


# FUN_0041a500 @0x41a500.
func grant_pending(player: int, n: int) -> void:
	drip_pool[player] = int(drip_pool.get(player, 0)) + n
	drip_hold[player] = HOLD_TURNS_FAST if hold_fast else HOLD_TURNS


# a 16-bit store of 0 to +0xa05: the swirl's landing (0x482927, the LOCAL player's)
# and the Discovery grant (0x4fb0e6, the receiving tribe's).
func release_hold(player: int) -> void:
	drip_hold[player] = 0


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# The drip stage of FUN_0041a590 for one player: feeds `pending` (the delta).
func drip(player: int) -> void:
	var hold := int(drip_hold.get(player, 0))
	if hold != 0:
		drip_hold[player] = (hold - 1) & 0xffff               # 0x41a686: a decrement
		return
	var pend := int(drip_pool.get(player, 0))
	if pend == 0:
		return
	var step := _s16(int(drip_step.get(player, 0)))
	if step == 0:
		var q := _sdiv(pend, DRIP_QUANTUM)
		if q < DRIP_MIN_STEPS:
			step = _s16(_sdiv(pend, DRIP_MIN_STEPS))
			if step < 1:
				step = 1
		else:
			step = DRIP_QUANTUM
		if q > DRIP_MAX_STEPS:
			step = _s16(_sdiv(pend, DRIP_MAX_STEPS))
		drip_step[player] = step & 0xffff
	var n := mini(step, pend)
	pending[player] = int(pending.get(player, 0)) + n
	pend -= n
	drip_pool[player] = pend
	if pend == 0:
		drip_step[player] = 0


# --- the SHAMAN'S DEATH (FUN_004d5fe0 @0x4d5fe0; mana.md §6a) ----------------
#
#     v = kind == human ? p959 + FUN_0041ae60(p)  : pool       0x4d6003..0x4d6025
#     FUN_0041a4f0(owner, -((LOST * v) >> 8))                 0x4d603f  the DELTA
#     if GAIN != 0 and killer != 0xff and killer != owner:
#         FUN_0041a500(killer, (GAIN * v) >> 8)               0x4d6075  the DRIP
#
# `p959` is the human's banked spell mana, `player[+0x959]` (SpellCharges.
# acc_sum), and FUN_0041ae60 the mana held in his training buildings (`held`).
# Returns [loss, gain, credited] and applies both through the engine's inlets.
func shaman_death(owner: int, killer: int, lost_pct: int, gain_pct: int,
		p959: int, held: int) -> Array:
	var v := p959 + held if player_kind(owner) == KIND_HUMAN else mana(owner)
	var lg: Array = Souls.shaman_death_mana(v, lost_pct, gain_pct, owner, killer)
	give(owner, -int(lg[0]))
	var credited := Souls.shaman_death_credits(gain_pct, owner, killer)
	if credited:
		grant_pending(killer, int(lg[1]))
	return [int(lg[0]), int(lg[1]), credited]


# The raw per-turn sum, BEFORE the per-kind scale — the engine's inner loop.
func raw_income(player: int) -> int:
	if count.is_null():
		return 0
	var total := 0
	for st in range(PopPerson.M_PERSON_BRAVE, PopPerson.M_PERSON_MEDICINE_MAN + 1):
		var n := int(count.call(player, st))
		if n > 0:
			var b := mini(n, int((busy.get(player, {}) as Dictionary).get(st, 0)))
			total += b * person_mana(st, true) + (n - b) * person_mana(st, false)
	return total


# One person's-worth of accrual for a player, scaled and shifted. Kept separate
# from `turn` so a test can assert the arithmetic without the clock.
func income(player: int) -> int:
	return (raw_income(player) * adjust_for(player)) >> ADJ_SHIFT


# Is this game turn a mana turn? `(turn & 3) == 0` — every 4th.
static func is_mana_turn(game_turn: int) -> bool:
	return (game_turn & MANA_TURN_MASK) == 0


# --- the level start (FUN_0042b660, called for every player at 0x42b8e3) ------
#
#     player[+0x94d] = 0                  the pool            0x42b701 / 0x42b71f
#     player[+0x955] = 0                  the delta           0x42b70d
#     player[+0x969 .. +0x9e8] = 0        spell accumulators  0x42b736 rep stosd
#     FUN_0041a4f0(player, START_MANA)    +0x955 += 30 000    0x42b752 / 0x42b75a
#
# START_MANA is `[0x005aa40c]`, compiled 42 000 and patched to 30 000 by
# constant.dat through the binding table; it has exactly one code reader (the
# load at 0x42b752) and no level-header override. It reaches NEITHER pool
# directly: it waits in the delta, and the first commit (the next `turn`, game
# turn 1) splits it like income — a human's owned charging spells buy charges
# out of it (SpellCharges.charge_turn), a computer's goes to the pool. Level 2
# (Blast alone, 10 000 a charge) therefore opens with 3 Blast charges and an
# EMPTY pool. Held by the `start_mana` oracle fixture (docs/engine/mana.md §5a).
const START_MANA_DEFAULT := 30000         # constant.dat; compiled 42 000


func level_start(player: int, start_mana: int) -> void:
	pool[player] = 0
	pending[player] = start_mana


# Run one game turn for every player we know about.
#
# The ACCRUAL runs on every 4th turn only, but the COMMIT (FUN_0041a550,
# called unconditionally at 0x4eca0e) runs on every turn and processes
# whatever the delta holds; with nothing in it the whole split is skipped
# (a test of +0x955 against 0 skipping to 0x41ad57, at 0x41a691). So a non-mana turn commits
# exactly the players with something pending — START_MANA on turn 1, a
# GIVE_MANA_TO_PLAYER the turn after the script gives it.
func turn(game_turn: int, players: Array) -> void:
	var mana_turn := is_mana_turn(game_turn)
	if mana_turn:
		refresh_busy()
	for p in players:
		var player := int(p)
		drip(player)                  # 0x41a5e1: before the `delta != 0` test
		var inc := 0
		if mana_turn:
			inc = income(player)
			last_income[player] = inc              # player[+0x95d] (0x4ed499)
		var delta := inc + int(pending.get(player, 0))
		pending.erase(player)
		if not mana_turn and delta == 0:
			continue
		delta = pay_trainers(player, delta)
		# The human player's spell charging takes its share next (§8c).
		#
		# THE HUMAN'S DELTA NEVER REACHES THE POOL. The pool commit at 0x41ad1c
		# (`+0x94d += +0x955`, clamp) has exactly one way in: a jump to 0x41ad1c when equal, at
		# 0x41a812, taken when `+0xc1f == 1`, a computer player. Every human
		# exit — after the split (0x41abaf), from the negative-delta arm
		# (0x41abb4/0x41abc4), from "nothing charging" (0x41ab59) — runs on to
		# 0x41acd1, sums the accumulators into +0x959 and jumps PAST the commit
		# (the jump at 0x41ad1a to 0x41ad57), which zeroes the delta. So whatever the
		# split does not spend — the `delta mod on` remainder, a turn's income
		# with every spell full or switched off — is lost, which is the whole
		# reason the "wasting Mana" advice exists. The human casts on charges.
		# Held by the `start_mana` oracle fixture (docs/engine/mana.md §5a).
		if player_kind(player) == KIND_HUMAN and charge.is_valid():
			wasting[player] = false             # 0x41a5da: `[0x89c66d] &= ~1`
			var left := int(charge.call(player, delta))
			# "Nothing charging" (on == 0, 0x41a93d -> 0x41aa7c) tops the
			# trainers up once more from what is left, counting the owed ones
			# BEFORE paying — that pre-payment count is the [esp+0x1c] the
			# advice reads.
			var owed := -1
			if delta > 0 and _scan_on(player) == 0:
				owed = trainers_owed(player)
				top_up_trainers(player, left, owed)
			wasting[player] = is_wasting(player, owed)
			continue
		set_mana(player, mana(player) + delta)


# --- the "wasting Mana" condition -------------------------------------------
#
# FUN_0041a590 0x41aa7c..0x41ab78. When the spell split finds NOTHING charging
# (FUN_0041ad70's `on` == 0, its out-param at [esp+0x14]), the commit falls to
# 0x41aa7c, tops the trainers up once more, throws the rest of the turn's delta
# away (`player[+0x955] = 0`, 0x41ab59) and then, for the LOCAL player only
# ([esp+0x34]), asks three questions:
#     [esp+0x1c] <= 0     no training building still owes mana: the recount at
#                         0x41aa87..0x41aac6 counts the chain's `+0x96 > +0x98`
#     [esp+0x38] >  0     FUN_0041ad70's `off`: an owned chargeable spell below
#                         its cap that the player has switched OFF
# and, both true, sets `[0x89c66d] |= 1` -- the flag `wasting` mirrors -- and
# lets the once-only gate (Messages.wasting_gate, 0x499970) decide on the advice.
# So it is "you could be charging a spell and are not", not "the pool is full".
# The trainers' second top-up (0x41aad1..0x41ab57) is `top_up_trainers`. What
# is left after it is discarded, as `turn` discards every human leftover.
var wasting := {}                         # player -> `[0x89c66d] & 1`, per mana turn
# `last_scan.call(player) -> {"on", "off"}` (SpellCharges.last_scan), {} if none.
var last_scan: Callable = Callable()


# `owed` is the recount the top-up made before paying (-1: count now).
func is_wasting(player: int, owed := -1) -> bool:
	if last_scan.is_null():
		return false
	var sc: Dictionary = last_scan.call(player)
	if sc.is_empty() or int(sc["on"]) != 0 or int(sc["off"]) <= 0:
		return false
	return (trainers_owed(player) if owed < 0 else owed) <= 0


# The final FUN_0041ad70 scan's `on`, or -1 when the split never scanned.
func _scan_on(player: int) -> int:
	if last_scan.is_null():
		return -1
	var sc: Dictionary = last_scan.call(player)
	return -1 if sc.is_empty() else int(sc["on"])


# THE TRAINERS' SECOND TOP-UP, FUN_0041a590 0x41aa7c..0x41ab57 (DECODED,
# docs/engine/mana.md §8g). The human's split found nothing charging, so before
# the rest of the delta is thrown away the receiving trainers that still owe
# (`+0x96 > +0x98`, recounted at 0x41aa87..0x41aac6) get one more payment:
#     share = delta / owed                    0x41aad8 idiv (truncates)
#     if share <= 0: stop                     0x41aade
#     each owed trainer: pay = min(share, price >> 5)   0x41ab15..0x41ab20
#                        pay = min(pay, price - paid)   0x41ab22..0x41ab36
#                        paid += pay ; delta -= pay     0x41ab3a / 0x41ab41
# `share` is fixed for the pass, so the order of the chain does not matter.
# Returns what is left (the caller discards it, 0x41ab59).
func top_up_trainers(player: int, delta: int, owed: int) -> int:
	if owed <= 0 or trainers.is_null():
		return delta
	var share := _sdiv(delta, owed)
	if share <= 0:
		return delta
	for b in trainers.call(player):
		if not bool(b.get("train_active", false)):
			continue
		var price := int(b.get("train_price", 0))
		var paid := int(b.get("train_paid", 0))
		if price <= paid:
			continue
		if not Frost.step(b, "train"):
			continue                   # OURS (Ascension): a frozen trainer takes every other share
		var pay := mini(share, price >> TRAIN_PRICE_SHIFT)
		pay = mini(pay, price - paid)
		b["train_paid"] = paid + pay
		delta -= pay
	return delta


# [esp+0x1c] after the recount: training buildings that receive mana (the
# chain) and have not yet been paid in full (`+0x96 > +0x98`).
func trainers_owed(player: int) -> int:
	if trainers.is_null():
		return 0
	var n := 0
	for b in trainers.call(player):
		if bool(b.get("train_active", false)) \
				and int(b.get("train_price", 0)) > int(b.get("train_paid", 0)):
			n += 1
	return n


# THE TRAINING PAYER — the building walk inside the mana commit, FUN_0041a590
# 0x41a69d..0x41a805. DECODED 2026-10-03, and it closes the one OPEN note on
# training (docs/engine/construction.md 4.3): nobody PAYS for a batch — the
# tribe's income is DIVERTED into it, at the moment the turn's delta is
# committed to the pool.
#
#   if (delta != 0)                                          0x41a691
#     for each building with the trainer bit (typerec+0x48 & 1):
#       if it is not training (b[+0x9c] & 0x80 clear):       0x41a6d6
#           refund min(b[+0x98], 100) into the delta         0x41a6eb
#       else: chain it, n++
#     share = ((delta << 7) >> 8) / n                        0x41a74d..0x41a767
#     for each training one:
#       if share > 0:  pay = min(share, price >> 5, price - paid)
#       else:          pay = max(share, -paid)               ; withdraw
#       b[+0x98] += pay ; delta -= pay                       0x41a7e8
#
# So HALF of every turn's income goes to the trainers that have somebody in
# them, split evenly, each taking at most a thirty-second of its price per mana
# turn; a trainer standing empty gives its money back a hundred at a time.
# `<< 7 >> 8` is the signed-divide idiom again (`cdq ; and edx, 0xff`), so it
# truncates toward zero.
#
# A cast reaches the delta like everything else (`give(player, -cost)`, the
# engine's 0x4c16e5), so the negative-share arm — a cast in the same turn
# withdrawing from the trainers — is live. Not modelled: the
# `b[+0x14] |= 0x1000` flag set when a payment is 32 or less (0x41a7ca), whose
# reader was not searched.
#
# `trainers.call(player)` returns that player's training-building records
# (sim/Buildings.gd), each with "train_price", "train_paid", "train_active".
var trainers: Callable = Callable()
# `charge.call(player, delta) -> delta`: the human's spell-charge split
# (sim/SpellCharges.gd `charge_turn`), applied after the trainers.
var charge: Callable = Callable()
const TRAIN_REFUND_STEP := 100            # the constant 0x64 at 0x41a6eb
const TRAIN_PRICE_SHIFT := 5              # a 16-bit shift right by 5 at 0x41a7b4


func pay_trainers(player: int, delta: int) -> int:
	last_half[player] = 0
	if delta == 0 or trainers.is_null():
		return delta
	var active: Array = []
	for b in trainers.call(player):
		if bool(b.get("train_active", false)):
			active.append(b)
			continue
		var paid := int(b.get("train_paid", 0))
		if paid != 0:
			var r := mini(paid, TRAIN_REFUND_STEP)
			delta += r
			b["train_paid"] = paid - r
	if active.is_empty():
		return delta
	var half := _sdiv(delta * 128, 256)
	last_half[player] = half
	var share := _sdiv(half, active.size())
	if share == 0:
		return delta
	for b in active:
		var price := int(b.get("train_price", 0))
		var paid := int(b.get("train_paid", 0))
		var pay := 0
		# OURS (Ascension, sim/Frost.gd): a frozen trainer takes every other
		# positive share; what it skips stays in the tribe's delta.
		if share > 0 and not Frost.step(b, "train"):
			continue
		if share > 0:
			pay = mini(share, price >> TRAIN_PRICE_SHIFT)
			pay = mini(pay, price - paid)
		else:
			pay = maxi(share, -paid)
		b["train_paid"] = paid + pay
		delta -= pay
	return delta


static func _sdiv(a: int, b: int) -> int:
	# x86 idiv: truncation toward zero.
	var q := absi(a) / absi(b)
	return -q if (a < 0) != (b < 0) else q


# Can this player afford `cost`? The engine's own predicate is 0x004c28a0;
# this is only the pool half of it, which is what a caster needs.
func can_afford(player: int, cost: int) -> bool:
	return mana(player) >= cost


func spend(player: int, cost: int) -> bool:
	if not can_afford(player, cost):
		return false
	set_mana(player, mana(player) - cost)
	return true
