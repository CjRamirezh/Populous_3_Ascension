extends RefCounted
# HOW FAR A SHAMAN CAN CAST — FUN_004c24f0's range test, as the engine does it.
#
#     range = FUN_004c2e30(shaman, owner, spell)
#     dist  = FUN_004503f0(&shaman[+0x3d], &target)
#     dist <= range  ->  legal, else -2 ("out of range")
#
# THE RANGE GROWS WITH THE GROUND SHE STANDS ON. FUN_004c2e30 takes the
# spell's base (the record's +0x1e, which constant.dat's SP_W_RANGE_* patches)
# and scales it by a percentage chosen from the caster's altitude (+0x41):
# bands of 128 altitude units, eight of them, ALT_BAND_n_SPELL_INCR held in
# 8.8 at 0x5aa538 (80% at sea level, 100% at 256, 150% from 896 up), with the
# percentage INTERPOLATED inside a band rather than stepped:
#
#     band = clamp(alt / 128, 0, 7)                  ; signed divides throughout
#     pct  = band == 7 ? T[7]
#          : T[band] + ((((alt - 128*band) << 8) / 128) * (T[band+1] - T[band])) / 256
#     range = (pct * base) / 256
#     if she is inside a guard tower (+0x0e & 0x80, the cell's building is
#     type 2 subtype 4 in state 2): range += range / 3
#
# So a Blast that reaches 6 cells from a hillside at altitude 256 reaches 4.8
# from the beach and 9 from a peak. Ours used the flat base everywhere until
# 2026-10-12 — BlastSpell.in_range's own comment called the altitude scaling
# "future work". Held to the engine case for case by test_engine_oracle
# (gamedata/oracle/spell_range.json, distance.json, isqrt.json).
#
# TWO EARLY EXITS COME FIRST (DECODED, 0x4c2e4a / 0x4c2e58; held by
# gamedata/oracle/spell_range_modes.json), in this order:
#
#     if (player[owner][+0x93f] & 8)  return 0x0fffffff      ; 0x4c2f97
#     if ([0x89d17c] & 0x20)          return spell[+0x22]     ; 0x4c2f78
#
# `+0x93f & 8` is SHAMAN_OMNI (level header +0x62 bit 1, set for every human
# player by FUN_0041c0b0 from 0x4438cf; docs/status.md); it beats the tower
# bonus too. `[0x89d17c] & 0x20` is the multiplayer land-shaping ("Forge
# World") phase, set only by FUN_0041c140 (0x41c159) and cleared at 0x41c5f5
# and 0x42b2de; the second range is the record's +0x22, 7168 (14 cells) for
# every spell after constant.dat, read with no altitude band and no tower.
# `engine_range` is the whole routine; this project runs no multiplayer, so
# Main passes `shaping` false.
const OMNI_RANGE := 0x0fffffff       # `mov ecx, 0xfffffff` at 0x4c2f97

const UNITS_PER_CELL := 512
const WRAP := 0x10000
const BAND_UNITS := 128             # `sar eax, 7` at 0x4c2e8b
const BANDS := 8                    # clamped 0..7 at 0x4c2e97
const TOWER_DIVISOR := 3            # `idiv esi` with esi = 3 at 0x4c2f6a

# ALT_BAND_n_SPELL_INCR as the engine holds them: the binding rows carry
# flags bit 0, so the loader stores (pct << 8) / 100 (0x49c45a).
static func bands_from(constants) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(BANDS)
	var dflt := [80, 90, 100, 110, 120, 130, 140, 150]
	for i in range(BANDS):
		var pct: int = int(dflt[i])
		out[i] = (pct << 8) / 100
		if constants != null:
			# The loader's stored value (GameConstants.runtime), not a recompute.
			var aname := "ALT_BAND_%d_SPELL_INCR" % i
			out[i] = constants.runtime(aname, (constants.geti(aname, pct) << 8) / 100)
	return out


# FUN_004c2e30's arithmetic. `base` is the spell's runtime range in world
# units (512 a cell); `alt` the caster's altitude.
static func range_at(base: int, alt: int, bands: PackedInt32Array,
		in_tower := false) -> int:
	var band := clampi(_sdiv(alt, BAND_UNITS), 0, BANDS - 1)
	var pct: int
	if band < BANDS - 1:
		var lo: int = bands[band]
		var hi: int = bands[band + 1]
		var frac := _sdiv((alt - band * BAND_UNITS) << 8, BAND_UNITS)
		pct = lo + _sdiv(frac * (hi - lo), 256)
	else:
		pct = bands[BANDS - 1]
	var r := _sdiv(pct * base, 256)
	if in_tower:
		r += _sdiv(r, TOWER_DIVISOR)
	return r


# FUN_004c2e30 whole: the two early exits, then the band (range_at).
static func engine_range(base: int, fixed: int, alt: int, bands: PackedInt32Array,
		in_tower := false, omni := false, shaping := false) -> int:
	if omni:
		return OMNI_RANGE
	if shaping:
		return fixed
	return range_at(base, alt, bands, in_tower)


# FUN_00586000: Newton's method from a seed table, which the oracle shows is
# exactly floor(sqrt(n)) over every input it was given — so that is what this
# computes, exactly, in integers.
static func isqrt(n: int) -> int:
	if n <= 0:
		return 0
	var g := int(sqrt(float(n)))
	while g * g > n:
		g -= 1
	while (g + 1) * (g + 1) <= n:
		g += 1
	return g


# FUN_004503f0: the distance between two 16-bit positions, each axis delta
# folded across the torus (`|d| > 0x8000 -> 0x10000 - |d|`).
static func distance(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := absi(_s16(bx) - _s16(ax))
	var dy := absi(_s16(by) - _s16(ay))
	if dx > 0x8000:
		dx = WRAP - dx
	if dy > 0x8000:
		dy = WRAP - dy
	return isqrt(dx * dx + dy * dy)


# A cell's centre in engine units (Combat.cell_centre's convention).
static func cell_centre(c: int) -> int:
	return (((c % 128) + 128) % 128) * UNITS_PER_CELL + UNITS_PER_CELL / 2


# The whole test: is (tx, ty) within the caster's range from (cx, cy)?
static func in_range(cx: int, cy: int, caster_alt: int, tx: int, ty: int,
		base: int, bands: PackedInt32Array, in_tower := false) -> bool:
	return distance(cx, cy, tx, ty) <= range_at(base, caster_alt, bands, in_tower)


# `cdq ; and edx, 2^k-1 ; add ; sar k` and `idiv` both truncate toward zero —
# GDScript's `/` on ints does the same, spelled out so a reader comparing this
# with the listing need not wonder.
static func _sdiv(a: int, b: int) -> int:
	return a / b


# The positions are words, read with `movsx` (0x4503f9): a signed 16-bit view.
static func _s16(v: int) -> int:
	v &= 0xffff
	return v - WRAP if v >= 0x8000 else v
