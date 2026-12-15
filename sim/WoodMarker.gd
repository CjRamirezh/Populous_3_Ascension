extends RefCounted
#
# THE WOOD-DELIVERY MARKER'S TWO PURE ROUTINES (docs/formats/ai-computer-player.md,
# "Wood piles, and what FETCH_WOOD still lacks" -- the marker is thing type 10,
# subtype 0x12). Command 7's sub-states 4 and 5 (the brave hauling a load to a
# plan or building himself, sim/PersonCommands.gd `_haul_pick`) consult it, with
# Main's `_wood_sites` / `_site_info` as 0x40b4f0 (the census's plan and
# building lists, the FUN_004b9fc0 / FUN_004044b0 door points). Held to the exe
# by `test_engine_oracle`: wood_marker_fill 3,000 cases, wood_target_pick 3,000.
#
# A candidate is [idx, x, y, need, have, ground, prio]: the building or plan T,
# its engine position (16-bit words), and what `0x0040b4f0(T, &need, &have,
# &ground, &prio)` reports. That routine's own arithmetic is documented but not
# oracled; `rem = max(need - have - ground, 0)` is its return value.

const MAX_CANDIDATES := 0x40           # the candidate array is 0x40 long
const MAX_ENTRIES := 16
const REACH := 0x2800                  # 20 cells: `cmp d, 0x2800 ; jg skip`


static func s8(v: int) -> int:
	v &= 0xff
	return v - 0x100 if v >= 0x80 else v


# `0x004503f0(a, b)`: isqrt of the squared WRAPPED word deltas (0x10000 torus).
static func dist(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := absi((ax & 0xffff) - (bx & 0xffff))
	if dx > 0x8000:
		dx = 0x10000 - dx
	var dy := absi((ay & 0xffff) - (by & 0xffff))
	if dy > 0x8000:
		dy = 0x10000 - dy
	return int(sqrt(float(dx * dx + dy * dy)))


# C's signed `/ 100` on a byte already widened to int.
static func _div100(v: int) -> int:
	return int(v / 100) if v >= 0 else -int(-v / 100)


# `0x005032a0(marker)`: the list fill. `lists` = [plans, buildings] (the owner's
# `+0x889` then `+0x885` lists), each a list of candidates. Returns
# {"count": marker+0x61, "entries": [[thing, quota, sent] x16]}.
static func fill(mx: int, my: int, lists: Array) -> Dictionary:
	var cand: Array = []
	for lst in lists:
		for c in lst:
			var d := dist(mx, my, int(c[1]), int(c[2]))
			if d > REACH:
				continue
			var need := int(c[3])
			var have := int(c[4])
			var ground := int(c[5])
			var rem := maxi(need - have - ground, 0)
			if need == 0:
				continue
			if cand.size() >= MAX_CANDIDATES:
				continue
			cand.append({"t": int(c[0]), "need": need, "rem": rem, "have": have,
				"ground": ground, "key": int(c[6]) * d})
	# bubble sort, ascending, swapping only on strictly greater (stable)
	var swapped := true
	while swapped:
		swapped = false
		for i in range(cand.size() - 1):
			if int(cand[i]["key"]) > int(cand[i + 1]["key"]):
				var tmp = cand[i]
				cand[i] = cand[i + 1]
				cand[i + 1] = tmp
				swapped = true
	var ents: Array = []
	var k := 0
	for c in cand:                                       # pass 0: still wanted
		if k >= MAX_ENTRIES:
			break
		if int(c["rem"]) != 0:
			ents.append([int(c["t"]), s8(int(c["rem"])), 0])
			k += 1
	for c in cand:                                       # pass 1: what it holds
		if k >= MAX_ENTRIES:
			break
		ents.append([int(c["t"]), 0, s8(int(c["have"]) + int(c["ground"]))])
		k += 1
	while ents.size() < MAX_ENTRIES:
		ents.append([0, 0, 0])
	for e in ents:                                       # each byte b -> (b + 99) / 100
		e[1] = s8(_div100(int(e[1]) + 99))
		e[2] = s8(_div100(int(e[2]) + 99))
	return {"count": mini(cand.size(), MAX_ENTRIES), "entries": ents}


# `0x005034e0(marker, p)`: the pick. Over the first (s16)count entries: the
# FIRST with (s8)quota > (s8)sent -> sent += 1 and its thing; else the entry with
# the LEAST (s8)sent (first of equals) -> sent += 1. A null thing (index 0) on
# the first arm still bumps that entry's `sent` and falls through to the
# least-sent arm. Mutates `entries`; returns the thing index (0 = none).
static func pick(count: int, entries: Array) -> int:
	var n := mini(maxi(count, 0), entries.size())
	var least := -1
	for i in range(n):
		var e: Array = entries[i]
		if s8(int(e[1])) > s8(int(e[2])):
			e[2] = s8(int(e[2]) + 1)
			if int(e[0]) != 0:
				return int(e[0])
			break
		if least < 0 or s8(int(e[2])) < s8(int((entries[least] as Array)[2])):
			least = i
	if least < 0:
		return 0
	var l: Array = entries[least]
	l[2] = s8(int(l[2]) + 1)
	return int(l[0])


# --- THE MARKER AS A THING (command 7 sub-states 4 and 5, built 2026-10-21) ---
# `PersonCommands._haul_pick` keeps one per command: `count` is marker+0x61,
# `entries` the 16 [thing, quota, sent] rows, `rebuild` marker+0x66 (refill on
# the next ask). The statics above are what the oracles hold; these two wrap them.
# The pick's rule (corrected by the oracle, 3000/3000): ONE loop; a dead slot
# ends the scan after its bump and the least-sent fallback only sees the entries
# BEFORE it, bumped even when dead (a dead winner answers 0).
var count := 0
var entries: Array = []
var rebuild := true
# The command record's USE COUNT (`rec+2`, [0x938832 + 10*id]) and the marker's
# destruction (ai-computer-player.md S.7): FUN_004364d0 decrements it when a
# holder retires the command and at zero destroys `things[rec+4]` - this marker.
# Nothing else frees it (its own think never does).
var uses := 0
var destroyed := false


# One more command holds the record (FUN_00436d10, the increment side).
func attach() -> void:
	uses += 1


# A holder retires (0x436631..0x43664a); the last one destroys the marker.
# Returns true on the release that destroys it.
func release() -> bool:
	if destroyed:
		return false
	uses -= 1
	if uses <= 0:
		uses = 0
		destroyed = true
		return true
	return false


func _init() -> void:
	entries = []
	for _i in range(MAX_ENTRIES):
		entries.append([0, 0, 0])


# The marker's own state-0x11 think (FUN_00500ec0 -> 0x500f67), run once a
# game turn from the turn AFTER its create (a thing made during the pass first
# thinks next turn, turn_order.md §1 rule 3; PersonCommands.markers_turn runs
# at the top of the next turn's command pass): if `+0x66` is set, clear it and
# refill the list at its own point for its owner; then zero the thing index of
# every entry whose thing is gone (16 slots). A zeroed entry is a null slot to
# the pick: its bump ends the first arm and the least-sent fallback sees only
# the entries before it - where a dead index the think has not yet reached
# answers 0 through `take`. `sites` = the owner's [plans, buildings] candidate
# lists, `exists(thing)` = the thing-table test.
var mx := 0
var my := 0
var owner := -1


func think(sites: Callable, exists: Callable) -> void:
	if destroyed:
		return
	if rebuild and sites.is_valid():
		refill(mx, my, sites.call(owner))
	if not exists.is_valid():
		return
	for e in entries:
		if int(e[0]) != 0 and not bool(exists.call(int(e[0]))):
			e[0] = 0


func refill(mx: int, my: int, lists: Array) -> void:
	var r := fill(mx, my, lists)
	count = int(r["count"])
	entries = r["entries"]
	rebuild = false


# `live` (thing -> bool) is the thing-table test; a dead pick answers 0.
func take(live: Callable = Callable()) -> int:
	var t := pick(count, entries)
	if t != 0 and live.is_valid() and not bool(live.call(t)):
		return 0
	return t
