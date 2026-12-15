extends RefCounted
# The rolling demo's CHECK WORD, FUN_004439d0 (docs/formats/rolling-demo.md
# section 4), computed from our state so the replay can compare all six nibbles
# of every recorded order, not just the population one.
#
#   bits 0..3    the game RNG [0x89d178]
#   bits 4..7    over players with +0xc20: followers +0x91d + buildings +0x925
#   bits 8..11   free list [0x890320] (thing index < 640), head first, ordinal
#                from 0:  sum(index * ordinal)
#   bits 12..15  the same list: sum(+2a +2b +2c +2e +2f(s8) +5d +3d +3f +41 +24)
#   bits 16..19  free list [0x89031c] (index >= 640): sum(index * ordinal)
#   bits 20..23  that list: the field sum plus +5f +61
#
# Each sum is masked to its nibble. `word` is held to the exe by
# test_oracle_check_word (gamedata/oracle/check_word.json, 400 staged states
# run through the real routine in Unicorn).
#
# WHAT WE CANNOT SAY. Our simulation has no thing pool. sim/DemoShadowPool.gd stands in:
# it starts EXACTLY as the snapshot's pool is (every record's index, type and
# field ingredients, free lists rebuilt as FUN_004ee300 does: ascending walk
# over the main pool, records 1..1839, head insertion, dying records back on
# the dying list) and then follows the engine's allocation rules for the
# things we DO model (people, buildings): a death goes on the dying list and
# frees at the head of its list when step 13 has counted it down, a birth
# takes the head of a list. Everything
# else the engine allocates and frees every turn - spell effects, shots, wood
# piles, trees, plans, the rest of the light pool's neighbours - is NOT mirrored,
# and neither is a freed record's changed state/subtype residue (ESTIMATED: the
# snapshot values with +0x2a = 0, and the wheel +0x2e = 0 it reaches before
# the free).

const NAMES := ["rng", "pop", "free_lo_idx", "free_lo_sum", "free_hi_idx", "free_hi_sum"]
const LOW_LIMIT := 640          # 1.02's split; the replays' recording build used 256 (DemoShadowPool)
const POOL_COUNT := 2000
const DYING_TURNS := 3          # FUN_004edcf0: +0x2e = 3, dying list


static func s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


static func s8(v: int) -> int:
	v &= 0xff
	return v - 0x100 if v >= 0x80 else v


# A staged engine record [index, +2a, +2b, +2c, +2e, +2f, +5d, +3d, +3f, +41,
# +5f, +61] (raw stored values) as a row [index, type, rest, wheel, hx]:
# rest = +2b +2c +2f(s8) +5d +3d +3f +41 (s16), hx = +5f +61 (s16).
static func row_of(r: Array) -> Array:
	return [int(r[0]), int(r[1]),
		int(r[2]) + int(r[3]) + s8(int(r[5])) + s16(int(r[6])) + s16(int(r[7]))
			+ s16(int(r[8])) + s16(int(r[9])),
		int(r[4]), s16(int(r[10])) + s16(int(r[11]))]


# [index sum, field sum] of one free list (rows head first, ordinal from 0).
static func list_sums(rows: Array, hi: bool) -> Array:
	var isum := 0
	var fsum := 0
	var k := 0
	for r in rows:
		var idx := int(r[0])
		isum += idx * k
		k += 1
		fsum += int(r[1]) + int(r[2]) + int(r[3]) + idx + (int(r[4]) if hi else 0)
	return [isum, fsum]


static func pack(n: Array) -> int:
	var w := 0
	for i in range(6):
		w |= (int(n[i]) & 0xf) << (4 * i)
	return w & 0xffffffff


static func unpack(w: int) -> Array:
	var out: Array = []
	for i in range(6):
		out.append((w >> (4 * i)) & 0xf)
	return out


# The whole word: `rng` the 32-bit seed, `pop` the in-play followers+buildings
# sum, `low` / `high` the free lists as rows, head first.
static func word(rng: int, pop: int, low: Array, high: Array) -> int:
	var a := list_sums(low, false)
	var b := list_sums(high, true)
	return pack([rng, pop, a[0], a[1], b[0], b[1]])


# Which nibbles differ, as names (empty = the whole word agrees).
static func differing(want: int, ours: int) -> Array:
	var out: Array = []
	var a := unpack(want)
	var b := unpack(ours)
	for i in range(6):
		if a[i] != b[i]:
			out.append(NAMES[i])
	return out
