extends RefCounted
# The stand-in for the engine's thing pool behind the rolling demo's check word
# (sim/DemoCheck.gd explains what it does and does not mirror;
# docs/formats/rolling-demo.md section 4.1 the pool layout it follows).
#
# The pool is 2000 records of 0xb3 bytes, but only records 1..1839 are the MAIN
# pool whose free lists the check word walks: FUN_004ed820 sets the main pool
# [0x89037c] = 0x8e04db (record 1) .. [0x890388] = 0x930ab8 (record 1840), and
# the LIGHT pool [0x890380] = 0x930ab8 .. [0x89038c] = 0x937a98 (records
# 1840..1999) has its own free list [0x89032c]. Record 0 is in neither.
#
# The split between the two main free lists is where the RECORDING build put
# it: 1.02 splits at index 640 (`cmp [+0x24], 0x280` at 0x4ee375, 0x401b66,
# 0x4ed96d), but the shipped replays were recorded by a September-1998 build
# whose low list ends at 256 - rebuilt at 256 the snapshots' low lists give the
# first recorded order's two low-list nibbles in 6 of 6 replays; at 640, 4 of
# 6 (replays 5 and 6 fail). INFERRED from that, the threshold itself is not in
# any binary we hold.

const Check := preload("res://sim/DemoCheck.gd")

const MAIN_FIRST := 1                 # [0x89037c] = 0x8e04db
const MAIN_END := 1840                # [0x890388] = 0x930ab8: the light pool starts here
const RECORDED_LOW_LIMIT := 256       # the September build's split (see above)

var rows: Array = []                  # per index [type, rest, wheel, hx, dying]
var low: Array = []                   # free indices, head first
var high: Array = []
var dying: Array = []                 # the dying list [0x890328], head first
var low_limit := RECORDED_LOW_LIMIT
var allocs := 0
var frees := 0
var starved := 0                      # allocations with no free record left
var _turn := -1                       # the last turn whose step 13 has run


# `pool` = the converter's 2000 rows [type, rest, wheel, hx, dying]. As
# FUN_004ee300 rebuilds them: ascending walk over the main pool, a type-0
# record with +0x0c bit 0 linked at the head of the DYING list (0x4ee349), any
# other type-0 record at the head of its half. `turn` = the snapshot's turn
# counter (its step 13 has run).
func load_snapshot(pool: Array, turn := -1) -> void:
	rows = pool.duplicate(true)
	low = []
	high = []
	dying = []
	_turn = turn
	for i in range(MAIN_FIRST, mini(MAIN_END, pool.size())):
		if int(pool[i][0]) != 0:
			continue
		if pool[i].size() > 4 and int(pool[i][4]) != 0:
			dying.push_front(i)
		elif i < low_limit:
			low.push_front(i)
		else:
			high.push_front(i)


# FUN_004edcf0: type 0, +0x0c |= 1, wheel +0x2e = 3, pushed at the head of the
# dying list; the state and the rest of the record are left as they were.
func free_thing(idx: int, _turn_unused := 0) -> void:
	if idx < MAIN_FIRST or idx >= mini(MAIN_END, rows.size()):
		return
	rows[idx][0] = 0
	rows[idx][2] = Check.DYING_TURNS
	dying.push_front(idx)
	frees += 1


# Step 13 of the game turn (0x4ec94c..0x4ec98b): walk the dying list head to
# tail, `dec byte [+0x2e]`, and at 0 clear +0x0c bit 0 and free the record
# (FUN_00401b40: unlink, then the head of its half). So a record deleted in
# turn T rejoins a free list at the end of turn T + 2, with wheel 0.
func step() -> void:
	var keep: Array = []
	for idx in dying:
		var w := (int(rows[idx][2]) - 1) & 0xff
		rows[idx][2] = w
		if w != 0:
			keep.append(idx)
			continue
		if rows[idx].size() > 4:
			rows[idx][4] = 0
		if idx < low_limit:
			low.push_front(idx)
		else:
			high.push_front(idx)
	dying = keep


# Run step 13 for every turn up to `turn` not yet run.
func advance(turn: int) -> void:
	if _turn < 0:
		_turn = turn
		return
	while _turn < turn:
		_turn += 1
		step()


# FUN_004ed8a0's half choice, reduced to what we model: a building (and a
# plan) takes the LOW list, everything else the HIGH one; an empty half
# falls back to the other. Returns the index taken, -1 if both are empty.
func alloc(want_low: bool) -> int:
	allocs += 1
	var first: Array = low if want_low else high
	var second: Array = high if want_low else low
	var src: Array = first if not first.is_empty() else second
	if src.is_empty():
		starved += 1
		return -1
	var idx := int(src.pop_front())
	rows[idx][0] = 1                  # live; its residue no longer sums
	return idx


func list_rows(lst: Array) -> Array:
	var out: Array = []
	for i in lst:
		var r: Array = rows[int(i)]
		out.append([int(i), int(r[0]), int(r[1]), int(r[2]), int(r[3])])
	return out


func word(rng: int, pop: int) -> int:
	return Check.word(rng, pop, list_rows(low), list_rows(high))
