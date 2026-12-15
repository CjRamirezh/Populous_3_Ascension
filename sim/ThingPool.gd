extends RefCounted
#
# THE THING POOL - which record (pool index, thing +0x24) every new thing gets,
# and the per-type stagger byte it starts with (+0x2e). Audit row E5.
# DECODED 2026-11-26, docs/engine/decodes/thing_pool.md; held to
# gamedata/oracle/thing_pool.json (the engine's own create, delete, dying pass
# and light delete, run in Unicorn over random op sequences) by
# tests/thing_pool_tests.gd, and to the level start of every campaign level
# (gamedata/oracle/pool_level_start.json).
#
# The engine keeps 2000 thing records of 0xb3 bytes at 0x8e0428 (FUN_004ed880
# numbers them 0..1999 in +0x24). Records 1..1839 are the MAIN pool (FUN_004ed820
# starts the range at 0x8e04db, record 1: index 0 means "no thing"), split by
# index into a LOW free list [0x890320] (index < 640) and a HIGH one
# [0x89031c]; 1840..1999 are the LIGHT pool [0x89032c]. Every list is a
# doubly-linked stack used only at its head:
#
#   * FUN_004ee300 (level set-up) walks the records ASCENDING and head-pushes
#     each free one, so the first creates come out 639, 638, ... (low) and
#     1839, 1838, ... (high), and the light pool 1999, 1998, ...
#   * FUN_004ed8a0 (the create, 188 call sites) picks a half by the type's flag
#     byte f = [0x5a6832 + 3*type] (alloc_half below), takes that list's head,
#     counts it live ([0x89c651]; [0x89c659] too if index < 640), copies the
#     type's stagger byte [0x96eac1 + type] into +0x2e and advances it unless
#     [0x5a6831 + 3*type] & 0x10 (type 10 only). An empty list hands out
#     nothing: no index, no counter step.
#   * FUN_004edbd0 (the light create, 18 sites) takes the light head, counts it
#     ([0x89c655]) and copies the stagger byte WITHOUT advancing it. Its
#     callers first ask FUN_004edae0 for room: 160 - margin(type, sub) >= live.
#   * FUN_004edcf0 (the delete) moves a main record to the head of the DYING
#     list with +0x2e = 3; the turn's dying pass (0x4ec94c, step 13 of
#     turn_order.md) walks it head first, and a record whose count reaches 0 is
#     head-pushed back onto its free list (FUN_00401b40) and only then
#     uncounted. So a deleted record is reusable from the turn after next.
#   * A light record is freed at once (0x4ef4cd: uncount, FUN_004ed530).
#
# One instance per running game: Main owns it (`thing_pool`, saved with Main's
# snapshot) and hands it to every module that creates things (`pool`). A
# module with no pool (a unit test building one subsystem alone) keeps its
# own per-type counter (sim/ThingPhase.gd). `level_start()` is the level set-up.
#
# `exact` says whether every creation since the level start went through this
# pool. A creation we know the engine makes but this port does not route (an
# effect the port draws without a record) calls `unrouted()`, which clears it;
# readers of an index or a stagger byte (Buildings.collapse_tribe, the statue,
# the bolt sparks, the rite burst) still use the pool's answer, which is then
# the best estimate rather than the engine's value.

const MAIN := 1840
const LOW := 640
const LIGHT_FIRST := 1840
const ALL := 2000
const BASE := 0x8e0428          # record k sits at BASE + STRIDE*k
const STRIDE := 0xb3
const DYING_TURNS := 3          # +0x2e = 3 at 0x4eddbe
const TYPES := 12

# [0x5a6830 + 3*type] bytes +1 and +2 (the type table; the fixture carries the
# exe's own bytes and the test holds these to them).
const TYPE_B1 := [0x00, 0x08, 0x08, 0x08, 0x08, 0x08, 0x28, 0x28, 0x20, 0x00, 0x30, 0x20]
const TYPE_B2 := [0x00, 0x00, 0x01, 0x00, 0x00, 0x42, 0x00, 0x02, 0x02, 0x01, 0x00, 0x02]
# Scenery subtypes whose record [0x5a79c4 + 24*sub] carries 0x1000000 (always
# LOW: 11, the wood pile) or 0x2000000 (LOW every other one, by the toggle
# [0x96ead5]: the six trees, 24, 26). Both bits are tested for every scenery
# create; the toggle advances whenever 0x2000000 is set. The engine reads the
# record for any subtype it is handed, so the lists run past the real scenery
# subtypes into whatever the table's neighbours hold (the fixture covers 0..63).
const SCEN_ALWAYS_LOW := [11, 36, 43, 44, 46, 52, 54, 55, 56, 57, 59, 62]
const SCEN_ALTERNATE := [1, 2, 3, 4, 5, 6, 24, 26, 37, 39, 43, 44, 46, 48, 55]

var low_free: Array = []     # stack, head at the END
var high_free: Array = []
var light_free: Array = []
var dying: Array = []        # [[idx, count], ...], head at index 0
var live := 0                # [0x89c651] (dying records still count)
var live_low := 0            # [0x89c659]
var light_live := 0          # [0x89c655]
var toggle := 0              # [0x96ead5]
var ctr: Array = []          # [0x96eac1 + type], bytes
var exact := false
var unrouted_n := 0
var made := 0                # creations since the level start (diagnostic)
# The +0x2e the last create gave its thing (-1 when it handed out nothing).
var last_t2e := -1
# Optional trace for the lockstep tool: each create/delete appended as an
# Array when `tracing` is on (Main --pool-trace).
var tracing := false
var trace: Array = []
var turn := 0                   # stamped into each trace entry (Main sets it)
# Things the port does not keep a record for but whose engine life is a fixed
# count of its own thinks (a trail sparkle, a birth glow): [turn, idx, serial].
# The main pass walks NEWEST first (turn_order.md §1), so such a thing dies
# after the thinks of everything created after it and before the older ones:
# `think(idx)` (called as a thing we do model starts its think) first kills
# every due timer thing newer than it; `turn_end()` kills the rest.
var timers: Array = []
var ser := {}                   # idx -> creation serial (this level)
var _serial := 0


# FUN_0042bfa0 (counters, toggle) + FUN_004ee300 over an empty pool.
func level_start() -> void:
	low_free = []
	high_free = []
	light_free = []
	for i in range(1, MAIN):        # 0x89037c = record 1: index 0 is "no thing"
		if i < LOW:
			low_free.append(i)
		else:
			high_free.append(i)
	for i in range(LIGHT_FIRST, ALL):
		light_free.append(i)
	dying = []
	live = 0
	live_low = 0
	light_live = 0
	toggle = 0
	ctr = []
	ctr.resize(TYPES)
	ctr.fill(0)
	exact = true
	unrouted_n = 0
	made = 0
	last_t2e = -1
	trace = []
	timers = []
	ser = {}
	_serial = 0


func _ensure() -> void:
	if ctr.size() != TYPES:
		level_start()
		exact = false


# 0x4ed8b9..0x4ed95f: true = take the LOW list, false = HIGH. Advances the
# scenery toggle as the engine does (only when f has 0x40 and the type is 5).
func _take_low(ty: int, sub: int) -> bool:
	var f: int = TYPE_B2[ty] if ty >= 0 and ty < TYPES else 0
	var low := false
	if f & 1:
		low = true
	elif (f & 0x40) and ty == 5:
		if SCEN_ALWAYS_LOW.has(sub):
			low = true
		if SCEN_ALTERNATE.has(sub):
			toggle = (toggle + 1) & 0xff
			if toggle & 1:
				low = true
	if low:
		return true
	if live - live_low > 1100:
		if f & 2:
			if live_low > 0x250:
				return false
			return not low_free.is_empty()
		if not high_free.is_empty():
			return false
		return (f & 4) != 0
	return false


# FUN_004ed8a0's pool half: the new thing's index, or -1. `last_t2e` is its
# +0x2e.
func alloc(ty: int, sub: int = 0) -> int:
	_ensure()
	var stack: Array = low_free if _take_low(ty, sub) else high_free
	if stack.is_empty():
		last_t2e = -1
		_note(["M", ty, sub, -1, -1])
		return -1
	var idx: int = stack.pop_back()
	live += 1
	if idx < LOW:
		live_low += 1
	var t := ty if ty >= 0 and ty < TYPES else 0
	last_t2e = int(ctr[t])
	if not (TYPE_B1[t] & 0x10):
		ctr[t] = (int(ctr[t]) + 1) & 0xff
	made += 1
	_serial += 1
	ser[idx] = _serial
	_note(["M", ty, sub, idx, last_t2e])
	return idx


# FUN_004edae0: room in the light pool for this (type, subtype)? The margin
# is a byte-indexed jump table over subtype - 3 (0x4edb78 -> 0x4edb60).
func light_room(ty: int, sub: int) -> bool:
	var margin := 0
	if ty == 7:
		match sub:
			3: margin = 0x14
			0x33: margin = 0x20
			0x41: margin = 0x14
			0x4a: margin = 0x0a
			0x4b: margin = 0x14
	elif ty == 10:
		if sub == 3:
			margin = 1
		elif sub == 0x10:
			margin = 4
	return 160 - margin >= light_live


# FUN_004edbd0: a light-pool thing (no stagger step), or -1.
func alloc_light(ty: int, sub: int = 0) -> int:
	_ensure()
	if light_free.is_empty():
		last_t2e = -1
		_note(["L", ty, sub, -1, -1])
		return -1
	var idx: int = light_free.pop_back()
	light_live += 1
	var t := ty if ty >= 0 and ty < TYPES else 0
	last_t2e = int(ctr[t])
	made += 1
	_serial += 1
	ser[idx] = _serial
	_note(["L", ty, sub, idx, last_t2e])
	return idx


# The room test and the create together, as the callers do them.
func alloc_light_checked(ty: int, sub: int = 0) -> int:
	_ensure()
	if not light_room(ty, sub):
		last_t2e = -1
		return -1
	return alloc_light(ty, sub)


# FUN_004edcf0 (main: onto the dying list) or the light delete (at once).
func kill(idx: int) -> void:
	if idx < 0 or ctr.size() != TYPES:
		return
	_note(["K", idx])
	if idx >= LIGHT_FIRST:
		light_live -= 1
		light_free.append(idx)
		return
	dying.push_front([idx, DYING_TURNS])


# Kill `idx` on its `turns`-th think from now (a thing made this turn first
# thinks next turn, so its life counter reaches 0 `turns` turns later).
func kill_after(idx: int, turns: int) -> void:
	if idx >= 0:
		timers.append([turn + turns, idx, int(ser.get(idx, 0))])


# A modelled thing `idx` begins its think this turn.
func think(idx: int) -> void:
	if idx >= 0 and ser.has(idx):
		_flush(int(ser[idx]))


func turn_end() -> void:
	_flush(-1)


func _flush(newer_than: int) -> void:
	if timers.is_empty():
		return
	var keep: Array = []
	var due: Array = []
	for t in timers:
		if int(t[0]) <= turn and int(t[2]) > newer_than:
			due.append(t)
		else:
			keep.append(t)
	if due.is_empty():
		return
	timers = keep
	due.sort_custom(func(a, b): return int(a[2]) > int(b[2]))
	for t in due:
		kill(int(t[1]))


# The turn's dying pass (0x4ec94c..0x4ec98b), step 13 of the game turn.
func dying_pass() -> void:
	if dying.is_empty():
		return
	var keep: Array = []
	for d in dying:
		d[1] = int(d[1]) - 1
		if int(d[1]) != 0:
			keep.append(d)
			continue
		var idx := int(d[0])
		if idx < LOW:
			low_free.append(idx)
		else:
			high_free.append(idx)
		live -= 1
		if idx < LOW:
			live_low -= 1
	dying = keep


# The record's address: the rite burst's stone z reads its low word
# (effect_flight.md "The stone's z").
static func addr(idx: int) -> int:
	return BASE + STRIDE * idx


# The next +0x2e a create of `ty` would hand out (no create).
func peek_ctr(ty: int) -> int:
	_ensure()
	return int(ctr[ty]) if ty >= 0 and ty < TYPES else 0


# A creation the engine makes that this port does not route through alloc.
func unrouted(_why: String = "") -> void:
	exact = false
	unrouted_n += 1


func _note(e: Array) -> void:
	if tracing:
		e.insert(1, turn)
		trace.append(e)


# The free-list heads, for the fixture comparison.
func heads() -> Array:
	return [low_free.back() if not low_free.is_empty() else -1,
		high_free.back() if not high_free.is_empty() else -1,
		light_free.back() if not light_free.is_empty() else -1]
