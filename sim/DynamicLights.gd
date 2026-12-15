extends RefCounted
# THE ENGINE'S DYNAMIC POINT LIGHTS — the other tenant of `word [cell+8]`.
#
# DECODED in `docs/formats/dynamic-lights.md`, from D3DPopTB.exe's light module
# at `0x401040`..`0x401783` and cross-witnessed instruction-for-instruction in
# popTB.exe (`0x453cb0`..`0x453e39`, the same three constants and the same
# masked merge). Every number below carries the instruction that sets it.
#
# WHY THIS EXISTS. `render/GlobeMesh.gd`'s land branch has always read
#
#     shade = (word[cell + 8] >> 10) + 0x20
#
# and hardcoded the answer 32 — fade0's identity — because our sim never wrote
# that word, so ordinary land drew UNLIT. This module is the writer. `>> 10`
# takes the word's TOP SIX BITS, and the deposit saturates at 31
# (an unsigned compare of the high byte with 0x7c at 0x401627, at-or-above saturates; on `ah & 0xfc` = the level times 4), so
# the field is a 0..31 accumulator that lands on fade0 rows 32..63 — from 1.0x
# to 3.86x of the ground's own colour.
#
# THE WORD HAS TWO TENANTS AND THEY NEVER MEET. Bits 0..9 are a separate
# per-cell 10-bit id, read as a word test of cell+8 against 0x3ff at 0x439722 /
# 0x49783f / 0x4b8d62 and compared against a thing index at 0x4087d4. Every
# write on the light path preserves it with the same three-instruction merge
# (`xor ; and 0x3ff ; xor`, 0x401762..0x40176d), and the level-load clear at
# 0x4eefaa..0x4eefb6 zeroes the two halves in two separate statements
# (`&= 0xfc00` then `&= 0x3ff`) — which is the structural proof that they are
# two fields and not one number. We model only the light half; the low ten bits
# are OPEN (see the doc).
#
# ============================================================================
# THE POOL  —  0x937c46, 50 records of 0x3d bytes, count at 0x96aa7c
# ============================================================================
#
#   +0x00  u8   in use
#   +0x01  u8   the allocator's fourth argument; every shipped call passes 0
#               and nothing reads it back
#   +0x02  u8   INTENSITY          (0x4010e2)
#   +0x03  u8   FLICKER divisor    (0x4010e9)
#   +0x04  u16  x   \ copied from the owning thing at +0x3d/+0x3f/+0x41 and
#   +0x06  u16  y   / RE-READ from the thing array every turn (0x401438..),
#   +0x08  u16  z   \ so a light follows whatever carries it
#   +0x0a  u16  the owning thing's index
#   +0x0c  u8[49]  what this light added to each of its 7x7 cells last turn
#
# The 49 stored contributions are the whole design: the field is not decayed or
# recomputed from scratch, it is UNDONE. Each turn `0x401230` walks every live
# record and SUBTRACTS its 49 bytes back out of the cells (0x401309), zeroing
# them as it goes, and then the add pass deposits fresh values. Freeing one
# light (`0x401140`) does the same for that record alone. That is why a light
# can move without smearing.
#
# ============================================================================
# THE DEPOSIT  —  0x4015f0, once per cell of the 7x7
# ============================================================================
#
#     if ((cell[8] & 0xfc00) >= 0x7c00) b = 0        ; already at 31
#     else:
#         d2 = dx*dx + dy*dy + dz*dz                 ; dx,dy are TORUS deltas
#         if (d2 >= 0x24c000) b = 0
#         else:
#             q = 31 * (0x24c000 - d2) / 0xc4000     ; 0xc4000 == 0x24c000/3
#             b = 3 * intensity * q / 128
#             b = min(b + flicker_bias, 31)
#             b = min(b, 31 - level)                 ; never overflow the field
#             b = max(b, 0)
#     level += b ; record b
#
# `sqrt(0x24c000)` is 1552 position units — 3.03 cells at 512 units per cell,
# which is exactly why the patch is 7x7 (0x40118a: the loop starts 6 half-cells
# back and steps 2, i.e. -3..+3 cells). The corner of that patch is out of
# range by construction, so the shape on the ground is a disc, not a square.
#
# The flicker is ONE bias for the whole 7x7, re-rolled per light per turn
# (0x40157a):  bias = (prng % flicker) - (flicker >> 1). A flicker of 1 is
# therefore a hard zero, not "a little": `x % 1` is 0 and `1 >> 1` is 0.
#
# ============================================================================
# WHO MAKES LIGHTS  —  the 15 call sites of the allocator 0x4010b0
# ============================================================================
#
# Named in `docs/formats/dynamic-lights.md`. The two that matter here:
#
#   * a BURNING BUILDING's flame, thing type 5 subtype 10 (`0x4a6c1a`,
#     intensity 3, flicker 4) — the fire `render/BuildingFire.gd` already draws
#   * BLAST, both halves: the fireball in flight (shot model 4's per-turn
#     `0x4bb53e`, intensity 4) and effect 38, the impact (`0x509f4e`), which
#     the spell table's `+0x28` column ties to spell 2. Burn (spell 1) gets the
#     same through effect 39 at `0x509fa4`.
#
# THE RANGE GATE. `0x4014dd` skips any light more than `sqrt(0x6910000)` =
# 10480 units — 20.5 cells — from the local player's scroll position
# (`[0x89d1ec + 3173*player]`). It is a culling test, not a look: a light out
# there contributes nothing you could see. `turn()` takes the focus cell for
# it and skips the gate when given none.

const PopWorld = preload("res://sim/World.gd")

# --- decoded constants, each with the instruction that sets it ---------------

const MAX_LIGHTS := 50          # a 16-bit compare of [0x96aa7c] with 0x32 @0x4010b3
const RECORD_CELLS := 49        # 7x7, the 49 bytes at record +0x0c
const PATCH := 7                # the constant 7 loaded @0x401199 / @0x401594
const PATCH_BACK := 3           # a byte subtract of 6 from a local @0x401185, half-cells
const RADIUS2 := 0x24c000       # a compare with 0x24c000 @0x4016ea
const FALLOFF_DIV := 0xc4000    # the constant 0xc4000 loaded @0x401700 — RADIUS2 / 3
const FALLOFF_NUM := 31         # (x << 5) - y @0x401705
const GAIN_NUM := 3             # x*3 by address arithmetic @0x401710
const GAIN_SHIFT := 7           # an arithmetic shift right by 7 @0x401719
const LEVEL_MAX := 31           # a compare with 0x1f @0x401724 and @0x40173c
const CULL2 := 0x6910000        # a compare with 0x6910000 @0x4014dd
const UNITS_PER_CELL := 512     # `(w >> 8) & 0xfe` is 2*cell, so 512 per cell
const UNITS_WRAP := 65536       # 128 cells x 512 — a u16 wraps the torus free

# The engine's global PRNG, `x = ror32(9377*x + 9439, 13)` at 0x89d178, reached
# here as the lea chain at 0x401529..0x401558. Same generator as
# render/BuildingSmoke.gd and sim/LightningBolt.gd.
const PRNG_MUL := 9377
const PRNG_ADD := 0x24df
const PRNG_ROT := 13


class Light extends RefCounted:
	var alive := false
	var intensity := 0
	var flicker := 1
	var x := 0                  # position units, 512 per cell, u16 (wraps)
	var y := 0
	var z := 0                  # raw Populous altitude
	# WHERE THE 49 STORED CONTRIBUTIONS WERE ACTUALLY LAID. The engine gets
	# this for free from its ORDER: `0x401350` runs the undo pass (0x401230)
	# BEFORE re-reading each light's position from its thing (0x401438), so
	# the record still holds last turn's coordinates while it is being undone.
	# Here the owner may call `move` at any moment, so the deposit origin is
	# kept explicitly. Getting this wrong smears a moving light across the map
	# and is invisible on a stationary one.
	var px := 0
	var py := 0
	var contrib := PackedByteArray()

	func _init() -> void:
		contrib.resize(RECORD_CELLS)


var lights: Array = []
# The engine seeds its stream from the level; any value works, and the flicker
# is the only thing that reads it. 1 keeps a fresh sim deterministic.
var prng := 1
# How many deposits the last `turn()` made. Purely for tests — the engine has
# no such counter.
var deposits := 0


func _init() -> void:
	lights.resize(MAX_LIGHTS)
	for i in range(MAX_LIGHTS):
		lights[i] = Light.new()


# --- the pool ----------------------------------------------------------------

# `FUN_004010b0`: first free slot, or -1 when all 50 are taken. The engine
# bails on a full pool without any fallback, and so do we.
func add(x_units: int, y_units: int, alt: int, intensity: int,
		flicker: int) -> int:
	for i in range(MAX_LIGHTS):
		var l: Light = lights[i]
		if not l.alive:
			l.alive = true
			l.intensity = intensity
			l.flicker = maxi(1, flicker)
			l.x = posmod(x_units, UNITS_WRAP)
			l.y = posmod(y_units, UNITS_WRAP)
			l.z = alt
			l.px = l.x
			l.py = l.y
			for k in range(RECORD_CELLS):
				l.contrib[k] = 0
			return i
	return -1


# Convenience for callers that think in cells: the engine's own light-bearing
# things sit at a thing position, and a thing at the centre of cell (gx, gy)
# has x = gx * 512 (its corner) — the same convention sim/SpellShot.gd uses.
func add_at_cell(w, gx: int, gy: int, alt: int, intensity: int,
		flicker: int) -> int:
	return add(gx * UNITS_PER_CELL, gy * UNITS_PER_CELL, alt, intensity,
		flicker)


# `FUN_00401140`: undo this light's 49 contributions, then free the slot.
func remove(w, slot: int) -> void:
	if slot < 0 or slot >= MAX_LIGHTS:
		return
	var l: Light = lights[slot]
	if not l.alive:
		return
	_undo(w, l)
	l.alive = false


func live_count() -> int:
	var n := 0
	for i in range(MAX_LIGHTS):
		if (lights[i] as Light).alive:
			n += 1
	return n


func move(slot: int, x_units: int, y_units: int, alt: int) -> void:
	if slot < 0 or slot >= MAX_LIGHTS:
		return
	var l: Light = lights[slot]
	l.x = posmod(x_units, UNITS_WRAP)
	l.y = posmod(y_units, UNITS_WRAP)
	l.z = alt


# --- the turn ----------------------------------------------------------------

# `FUN_00401350`: undo every live light, then deposit every live light. The
# engine re-reads each light's position from its thing first; here the owner
# has already called `move`.
#
# `focus` is the local player's scroll position in CELLS, for the 20.5-cell
# cull at 0x4014dd. Pass `null` to run every light — which is what an offline
# test wants, since the cull is a property of where the camera is, not of the
# light.
func turn(w, focus = null) -> void:
	deposits = 0
	if w == null:
		return
	_ensure(w)
	for i in range(MAX_LIGHTS):
		var l: Light = lights[i]
		if l.alive:
			_undo(w, l)
	for i in range(MAX_LIGHTS):
		var l: Light = lights[i]
		if not l.alive:
			continue
		if focus != null and not _in_range(l, focus):
			continue
		_deposit(w, l)


# a compare with 0x6910000 at 0x4014dd, over the torus deltas of x and y only —
# the engine does not use z here.
func _in_range(l: Light, focus) -> bool:
	var fx := int(round(float(focus.x) * UNITS_PER_CELL))
	var fy := int(round(float(focus.y) * UNITS_PER_CELL))
	var dx := _wrap_units(l.x - fx)
	var dy := _wrap_units(l.y - fy)
	return dx * dx + dy * dy < CULL2


# The engine's signed 16-bit torus delta (the `neg`/`0x10000` dance at
# 0x401017..0x401034 and inlined at every distance site).
static func _wrap_units(d: int) -> int:
	d = posmod(d, UNITS_WRAP)
	return d - UNITS_WRAP if d >= UNITS_WRAP / 2 else d


func _ensure(w) -> void:
	if w.dyn_light.size() != PopWorld.CELLS:
		w.dyn_light.resize(PopWorld.CELLS)


# `FUN_00401230`'s inner body, per light: subtract each stored contribution
# from the top six bits and zero the store.
func _undo(w, l: Light) -> void:
	_ensure(w)
	var cx := l.px / UNITS_PER_CELL
	var cy := l.py / UNITS_PER_CELL
	var k := 0
	for j in range(PATCH):
		for i in range(PATCH):
			var b: int = l.contrib[k]
			if b != 0:
				var idx := PopWorld.idx(cx - PATCH_BACK + i,
					cy - PATCH_BACK + j)
				w.dyn_light[idx] = maxi(0, w.dyn_light[idx] - b)
				l.contrib[k] = 0
			k += 1


# `FUN_004015f0` over the 7x7, with the per-light flicker bias rolled once
# (0x40155d..0x401587) exactly as the engine does.
func _deposit(w, l: Light) -> void:
	var bias := _flicker_bias(l.flicker)
	# The engine's add pass re-reads the thing's position into the record here
	# (0x401441/0x40145d), which is what makes the NEXT undo use this turn's
	# patch and not the last one's.
	l.px = l.x
	l.py = l.y
	var cx := l.px / UNITS_PER_CELL
	var cy := l.py / UNITS_PER_CELL
	var k := 0
	for j in range(PATCH):
		for i in range(PATCH):
			var gx := cx - PATCH_BACK + i
			var gy := cy - PATCH_BACK + j
			var b := _contribution(w, l, gx, gy, bias)
			if b > 0:
				var idx := PopWorld.idx(gx, gy)
				w.dyn_light[idx] = mini(LEVEL_MAX, w.dyn_light[idx] + b)
				deposits += 1
			l.contrib[k] = b
			k += 1


# One cell's contribution. Split out so a test can assert the curve without
# touching the world's array.
func _contribution(w, l: Light, gx: int, gy: int, bias: int) -> int:
	var level: int = w.dyn_light[PopWorld.idx(gx, gy)]
	if level >= LEVEL_MAX:
		return 0                                    # compare of the high byte with 0x7c @0x401627
	# The cell's own corner position, and the GROUND under it — the engine
	# calls its altitude sampler here (FUN_0044e940 at 0x401653), so a light
	# above a hill is nearer to it than its raw z suggests.
	var dx := _wrap_units(PopWorld.wrapc(gx) * UNITS_PER_CELL - l.x)
	var dy := _wrap_units(PopWorld.wrapc(gy) * UNITS_PER_CELL - l.y)
	var ground: int = w.get_alt(gx, gy)
	var dz: int = ground - l.z
	var d2: int = dx * dx + dy * dy + dz * dz
	if d2 >= RADIUS2:
		return 0                                    # compare with 0x24c000
	@warning_ignore("integer_division")
	var q: int = (FALLOFF_NUM * (RADIUS2 - d2)) / FALLOFF_DIV
	var b: int = (GAIN_NUM * l.intensity * q) >> GAIN_SHIFT
	b = mini(b + bias, LEVEL_MAX)
	b = mini(b, LEVEL_MAX - level)                  # 0x401741: 31 - level
	return maxi(b, 0)


# `bias = (prng % flicker) - (flicker >> 1)`, 0x40157a..0x401587.
func _flicker_bias(flicker: int) -> int:
	prng = (prng * PRNG_MUL + PRNG_ADD) & 0xffffffff
	prng = ((prng >> PRNG_ROT) | (prng << (32 - PRNG_ROT))) & 0xffffffff
	var d := maxi(1, flicker)
	@warning_ignore("integer_division")
	return (prng % d) - (d >> 1)


# --- what the renderer asks ---------------------------------------------------

# The fade0 ROW for a land vertex: `(word[cell+8] >> 10) + 0x20` at 0x46cd38
# (and again at 0x46ceac; popTB 0x46ddbc / 0x46df30).
static func land_shade(level: int) -> int:
	return clampi(level, 0, LEVEL_MAX) + 32
