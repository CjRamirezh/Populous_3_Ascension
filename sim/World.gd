extends RefCounted
#
# THE SIMULATION. A flat 128x128 toroidal grid of cells. Nothing in this file
# knows or cares that the world is drawn as a globe — the sphere is a rendering
# projection only (see render/GlobeMesh.gd).
#
# Altitudes are kept in RAW POPULOUS UNITS (as stored in levl####.dat), not
# world-space metres. Sea level is 0. Observed range across the 42 campaign
# levels is 0..1024. Keeping raw units means land/water tests are exact
# integer comparisons instead of float threshold guesses.

const SIZE := 128                 # grid is SIZE x SIZE, wrapping on BOTH axes
const CELLS := SIZE * SIZE
const MAX_ALT := 1024             # highest altitude seen in campaign data
const SEA_LEVEL := 0
const ALT_STEP := 64              # one "step" of terrain deformation

var alt := PackedInt32Array()

# --- The FIRE tenant of the engine's cell byte +0xA ---------------------------
#
# `cell+0xA` is one byte with two tenants (CLAUDE.md, and the header over
# `GlobeMesh.cell_relief_at`): the terrain writes LOCAL RELIEF into 0..127, the
# fire system writes BURN INTENSITY into 128..255, and `byte [cell+0xd] = 0x80`
# is the flag that hands the byte over (D3DPopTB.exe 0x50e8ff / 0x50e93a, in
# Volcano's own lava loop). cliff0's 64 rows are that byte >> 2: rows 0..31 are
# the cliff half, 32..63 the charring-and-lava half.
#
# Here the flag and the value are one array: **0 means the terrain still owns
# the cell**, anything else is the fire system's byte and wins.
#
# THE BURN COOLS AND HANDS THE CELL BACK — see `scorch`/`decay_turn` below.
# That used to say "UNDECODED", because the arithmetic was plainly visible at
# 0x450baa and its CLOCK was not, and picking a rate would have been exactly
# the fitted constant rule 7 forbids. The clock is now read
# (docs/formats/spell-damage.md 4.7): a byte test of [0x89d188] against 0xf at 0x450a70,
# one game turn in sixteen.
var burn := PackedByteArray()

# --- The LIGHT tenant of the engine's cell word +8 ---------------------------
#
# `word [cell+8]` is packed: bits 0..9 are a 10-bit per-cell id we do not model
# (see `sim/DynamicLights.gd`), bits 10..15 are a DYNAMIC LIGHT accumulator that
# saturates at 31 and lands on fade0 rows 32..63 through the terrain vertex
# builder's `(word[cell+8] >> 10) + 0x20` (0x46cd38). Here the accumulator has
# its own byte per cell, holding 0..31 — the top-six-bits packing is the
# engine's storage trick, not part of the arithmetic.
#
# The writer is `sim/DynamicLights.gd`; this is only where the field lives,
# because it is per-cell simulation state like `burn` above.
var dyn_light := PackedByteArray()


# --- FOG OF WAR: cell flag 0x8, E2_ME_FLAGS_PLAYER_SEEN ----------------------
#
# docs/engine/decodes/visibility.md. ONE explored bit per cell, for the LOCAL
# player only (there is no per-player state); set by `reveal`, never cleared
# (a level set-up zeroes the whole cell array, i.e. a fresh World), and it only
# means anything while `fog_on` — the level header's byte +0x62 bit 0 (USE_FOG),
# which Main copies in. 0/1 per cell here; the renderer's 0/32 per-corner fog
# value is its business (GlobeMesh.explored_image). Cells are GAME-frame
# (recenter_shift already applied).
var fog_on := false
var explored := PackedByteArray()
var fog_version := 0                # bumps whenever a cell becomes explored
var _fog_new := PackedInt32Array()  # cells revealed since take_fog_revealed
static var _discs := {}             # radius -> PackedInt32Array of dx,dy pairs


func _init() -> void:
	alt.resize(CELLS)
	explored.resize(CELLS)
	burn.resize(CELLS)
	dyn_light.resize(CELLS)


# The offsets of every cell with isqrt(dx^2 + dy^2) <= r — the engine's rings
# 0..r of MWSEARCH.DAT (FUN_00450610 modes 2 and 5; held to
# gamedata/oracle/fog_reveal.json). isqrt(n) <= r  <=>  n < (r+1)^2.
static func fog_disc(r: int) -> PackedInt32Array:
	if _discs.has(r):
		return _discs[r]
	var out := PackedInt32Array()
	var lim := (r + 1) * (r + 1)
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			if dx * dx + dy * dy < lim:
				out.append(dx)
				out.append(dy)
	_discs[r] = out
	return out


# FUN_00450610(mode, pos) — set the explored bit. mode 1 = every cell, 2 = the
# r = 5 disc (every unit reveal), 3/4 = the one cell, 5 = the r = 14 disc (level
# start). Mode 0 (clear all) has no caller in the exe and is not offered.
# UNGATED: the callers test `fog_on` first (`reveal_if_fog`). Returns how many
# cells were newly explored; those are queued for take_fog_revealed.
func reveal(mode: int, cx: int, cy: int) -> int:
	var n := 0
	if mode == 1:
		for i in range(CELLS):
			if explored[i] == 0:
				n += _mark_seen(i)
		return n
	if mode == 3 or mode == 4:
		var one := idx(cx, cy)
		return _mark_seen(one) if explored[one] == 0 else 0
	var d := fog_disc(14 if mode == 5 else 5)
	for k in range(0, d.size(), 2):
		var i := idx(cx + d[k], cy + d[k + 1])
		if explored[i] == 0:
			n += _mark_seen(i)
	return n


# FUN_0049a2f0(2, 0, 0, r) + mode 3 on each cell: the reincarnation site's own
# r = 7 disc (FUN_0044ff80 mode 1, 0x45028e..0x450339), and any other "every
# cell within r" reveal. Fog-gated like the callers.
func reveal_radius_if_fog(cx: int, cy: int, r: int) -> int:
	if not fog_on:
		return 0
	var n := 0
	var d := fog_disc(r)
	for k in range(0, d.size(), 2):
		n += reveal(3, cx + d[k], cy + d[k + 1])
	return n


# REVEAL_FOG_AREA (effect 81) and the portal (scenery 14): mode 2 on the 3x3
# round the cell, i.e. every cell within r = 5 of that block (0x50a750 case
# 0x41 via FUN_0050b110; 0x4a68be). Any owner; gated on the option only.
func reveal_area_if_fog(cx: int, cy: int) -> int:
	if not fog_on:
		return 0
	var n := 0
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			n += reveal(2, cx + dx, cy + dy)
	return n


func reveal_if_fog(mode: int, cx: int, cy: int) -> int:
	return reveal(mode, cx, cy) if fog_on else 0


func _mark_seen(i: int) -> int:
	explored[i] = 1
	_fog_new.append(i)
	fog_version += 1
	return 1


# Cells revealed since the last call (the renderer's dirty set).
func take_fog_revealed() -> PackedInt32Array:
	var out := _fog_new
	_fog_new = PackedInt32Array()
	return out


# True when a thing standing on this cell must not be drawn, picked, plotted on
# the minimap or searched for: fog is on and the cell is unexplored.
func fog_hides(x: int, y: int) -> bool:
	return fog_on and explored[idx(x, y)] == 0


func get_burn(x: int, y: int) -> int:
	return burn[idx(x, y)]


func set_burn(x: int, y: int, v: int) -> void:
	_put_burn(idx(x, y), clampi(v, 0, 255))


# Every burn write goes through here, so the renderer can learn which relief
# texels the fire system moved — see take_burn_changed_cells. Before this, a
# scar COOLING (decay_turn, for thousands of turns after a volcano) changed
# relief_byte on cells no edit ever covered, and the relief texture kept
# drawing them at their old cliff0 row.
func _put_burn(i: int, v: int) -> void:
	if burn[i] == v:
		return
	burn[i] = v
	if _burn_changed_mark.size() != CELLS:
		_burn_changed_mark.resize(CELLS)
		_burn_changed_mark.fill(0)
	if _burn_changed_mark[i] == 0:
		_burn_changed_mark[i] = 1
		_burn_changed.append(i)


var _burn_changed := PackedInt32Array()
var _burn_changed_mark := PackedByteArray()


# Flat indices of every cell whose burn byte changed since the last call,
# each once — and forget them. The burn half of the relief dirty list; the
# altitude half is take_changed_cells.
func take_burn_changed_cells() -> PackedInt32Array:
	var out := _burn_changed
	_burn_changed = PackedInt32Array()
	for i in out:
		_burn_changed_mark[i] = 0
	return out


# The TERRAIN tenant, written by the engine at 0x44e26e whenever an altitude
# moves (it recomputes the 3x3 around every cell it writes, 0x44df40):
#
#     relief = clamp((max - min of the 3x3 altitude neighbourhood) >> 3, 1, 127)
#
# with 0 — not 1 — when the whole neighbourhood is at altitude 0, which the
# engine tests as `max == 0` at 0x44e23f. That zero is what marks OPEN SEA, and
# it is also what selects bigf0's alt+75 row base rather than alt+150.
#
# THE FLOOR OF 1 MATTERS. Flat LAND is relief 1, not 0, and 1 >> 2 is still
# cliff row 0 — the identity — so flat ground keeps exactly the colour it had.
# Getting the floor wrong would not show up as a wrong colour anywhere; it would
# only shift where the first cliff band starts.
const RELIEF_SHIFT := 3     # (max - min) >> 3            0x44e253
const RELIEF_MIN := 1       # ...clamped up to 1          0x44e260
const RELIEF_MAX := 127     # ...and down to 127          0x44e256


func local_relief(x: int, y: int) -> int:
	var mx := -1
	var mn := 1 << 30
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var a := get_alt(x + dx, y + dy)
			if a > mx:
				mx = a
			if a < mn:
				mn = a
	if mx <= 0:
		return 0
	return clampi((mx - mn) >> RELIEF_SHIFT, RELIEF_MIN, RELIEF_MAX)


# --- THE TERRAIN-TYPE NIBBLE, `cell[+0xC] & 0xf` -----------------------------
#
# DECODED. Written at 0x44e635 (`al ^= [cell+0xC] ; al &= 0xf ; al ^= [cell+0xC]
# ; [cell+0xC] = al` — a masked merge that keeps the high nibble), from a
# 16-byte lookup table at 0x5aa318 indexed by which of the QUAD's four corner
# cells are OPEN SEA. It is a property of the quad drawn from (x,y), not of the
# cell alone:
#
#     b(c) = 1 if relief(c) != 0                  ; a compare of the byte at c+0xa with 1 followed by subtract-with-borrow
#     i    = 8*b(x+1, y) + 4*b(x+1, y+1) + 2*b(x, y+1) + b(x, y)
#     nibble = CLASS_LUT[i]
#
# The four corner pointers are built at 0x44e52f / 0x44e55c / 0x44e589 /
# 0x44e5b6 and the index is assembled by the three `lea`/`sbb` pairs at
# 0x44e601..0x44e624. `relief != 0` is exactly "not open sea" (the 3x3 max
# altitude is above sea level), so the quad's corners are classified by the
# same rule that picks bigf0's row base.
#
# THE TABLE AT 0x5aa318 IS A PERMUTATION INTO A SHAPE-ORDERED ENUMERATION, and
# that is the check that makes this a decode rather than a reading. The
# 16-entry, 14-byte property table at 0x5aa328 carries a flag byte at +0, and
# grouping the nibbles by it against the popcount of their preimage index gives
# a perfect partition that neither table states:
#
#     0x01  nibble 0        all four corners solid   -> SOLID LAND
#     0x02  nibble 1        no corner solid          -> OPEN WATER
#     0x08  nibbles 6..9    exactly ONE corner       (4 rotations)
#     0x04  nibbles 2..5    two ADJACENT corners     (4 rotations)
#     0x20  nibbles 14,15   two DIAGONAL corners     (2 of them)
#     0x10  nibbles 10..13  exactly THREE corners    (4 rotations)
#
# 4/4/2/4 orientations, in the only grouping the geometry allows.
#
# WHAT IT IS FOR. Two consumers that share no code:
#   * the terrain vertex builder's water predicate (0x46cfc0) — bit 0 -> land,
#     `(flags & 0x3c) == 0` -> water, otherwise byte +13 bit 7 decides, and all
#     sixteen cases collapse to "the vertex's OWN cell is open sea" (see
#     docs/formats/water.md);
#   * the route planner's per-step passability (0x422188) — a test of bit 1 of the class, so a
#     walker may stand on class 0 and nothing else (sim/AINav.gd).
#
# So `is_walkable` below is the engine's own walkable set, and it is NOT
# `alt > 0`: a sea-level BEACH cell whose whole quad is land-or-shore is class
# 0 and can be walked on. Land is a strict subset by construction — a land
# cell's four quad corners all lie in its own 3x3, so none of them can be open
# sea.
const CLASS_LUT := [1, 8, 9, 5, 6, 14, 2, 11, 7, 4, 15, 10, 3, 13, 12, 0]

# Byte +0 of each 14-byte record at 0x5aa328, in nibble order.
const CLASS_FLAGS := [0x01, 0x02, 0x04, 0x04, 0x04, 0x04, 0x08, 0x08,
	0x08, 0x08, 0x10, 0x10, 0x10, 0x10, 0x20, 0x20]

# Byte +13 of the same records. The vertex builder's water predicate falls
# through to it for the fourteen coast shapes, and the index arithmetic at
# 0x46cfef..0x46d044 collapses to exactly this byte and exactly bit 7 (every
# term it computes is masked to zero on the way — `and byte [esp+6], 0xfe` then
# `and ax, 1`).
const CLASS_TAIL := [0xff, 0x00, 0x00, 0x03, 0xff, 0xc0, 0x00, 0x03,
	0xc0, 0x00, 0xff, 0xc0, 0x03, 0xff, 0xc0, 0x03]

# Bytes +6..+13 of the same records: an 8x8 LAND-COVERAGE bitmap of the quad,
# read by FUN_0044f980 (land at a point, finer than a cell) — row 0 is the
# cell's HIGH-y edge, bit 7 its low-x column. Row 7 is CLASS_TAIL above. Held
# to the exe point for point by the `land_point` oracle.
const CLASS_COVER := [
	[0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff],
	[0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
	[0xff, 0xff, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
	[0x03, 0x03, 0x03, 0x03, 0x03, 0x03, 0x03, 0x03],
	[0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff],
	[0xc0, 0xc0, 0xc0, 0xc0, 0xc0, 0xc0, 0xc0, 0xc0],
	[0x03, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
	[0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x03],
	[0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc0, 0xc0],
	[0xc0, 0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
	[0xc0, 0xc0, 0xc0, 0xc0, 0xc0, 0xc0, 0xff, 0xff],
	[0xff, 0xff, 0xc0, 0xc0, 0xc0, 0xc0, 0xc0, 0xc0],
	[0xff, 0xff, 0x03, 0x03, 0x03, 0x03, 0x03, 0x03],
	[0x03, 0x03, 0x03, 0x03, 0x03, 0x03, 0xff, 0xff],
	[0x03, 0x03, 0x03, 0x03, 0x03, 0x03, 0xc0, 0xc0],
	[0xc0, 0xc0, 0x03, 0x03, 0x03, 0x03, 0x03, 0x03],
]

const CLASS_SOLID := 0x01       # a test of bit 1 @0x42218f and @0x46cfe0
const CLASS_WATER := 0x02
const CLASS_COAST := 0x3c       # a test against 0x3c @0x46cfe4 — the 14 shapes


# The quad's four "not open sea" bits, read straight off the 4x4 block
# (x-1..x+2, y-1..y+2): each bit is "the 3x3 round that corner holds land",
# because `local_relief` is non-zero exactly when its maximum is above 0
# (RELIEF_MIN is 1). Sixteen reads in place of thirty-six get_alt calls — the
# route planner and every Combat scan ask this per probed cell, and on a
# 400-person level that was most of a turn. `terrain_class_slow` is the
# definition; `test_world_walkable_fast` holds the two equal cell for cell.
func _quad_bits(x: int, y: int) -> int:
	var m := SIZE - 1
	var land := 0
	for j in range(4):
		var row := ((y + j - 1) & m) * SIZE
		for i in range(4):
			if alt[row + ((x + i - 1) & m)] > SEA_LEVEL:
				land |= 1 << (j * 4 + i)
	var k := 0
	if land & 0xEEE:
		k |= 8
	if land & 0xEEE0:
		k |= 4
	if land & 0x7770:
		k |= 2
	if land & 0x777:
		k |= 1
	return k


func terrain_class(x: int, y: int) -> int:
	return CLASS_LUT[_quad_bits(x, y)]


func terrain_class_slow(x: int, y: int) -> int:
	var i := 0
	if local_relief(x + 1, y) != 0:
		i |= 8
	if local_relief(x + 1, y + 1) != 0:
		i |= 4
	if local_relief(x, y + 1) != 0:
		i |= 2
	if local_relief(x, y) != 0:
		i |= 1
	return CLASS_LUT[i]


func terrain_class_flags(x: int, y: int) -> int:
	return CLASS_FLAGS[terrain_class(x, y)]


# FUN_0044f980 given the cell's class: is the engine point (x, y) on land?
# Solid land yes, open water no, and a shore quad by its coverage bitmap at
# 1/8-cell resolution (`(0xff - ((y & 0x1fe) >> 1)) >> 5` picks the row,
# `(x >> 6) & 7` the bit from the top).
static func class_land_at(cls: int, x: int, y: int) -> bool:
	var f: int = CLASS_FLAGS[cls & 15]
	if (f & CLASS_SOLID) != 0:
		return true
	if (f & CLASS_COAST) == 0:
		return false
	var row := (0xff - ((y & 0x1fe) >> 1)) >> 5
	var bit := 7 - (((x & 0xffff) >> 6) & 7)
	return ((int(CLASS_COVER[cls & 15][row]) >> bit) & 1) != 0


# FUN_0044f980 itself, on this world.
func land_at(x: int, y: int) -> bool:
	return class_land_at(terrain_class((x >> 9) & (SIZE - 1), (y >> 9) & (SIZE - 1)), x, y)


# The engine's walkable test, minus the building check it also makes
# (a byte test of cell+1 against 2 at 0x422172 — occupancy, which sim/AINav.gd
# documents as a deliberate omission).
func is_walkable(x: int, y: int) -> bool:
	return (int(CLASS_FLAGS[terrain_class(x, y)]) & CLASS_SOLID) != 0


func is_walkable_slow(x: int, y: int) -> bool:
	return (int(CLASS_FLAGS[terrain_class_slow(x, y)]) & CLASS_SOLID) != 0


# --- A WALK THAT ENDS ON THE COAST ENDS ONE STEP INLAND ----------------------
#
# DECODED. Byte +1 of each 14-byte class record at 0x5aa328 (read by
# `FUN_004655f0 @0x4655f0`, `movsx` of `[0x5aa329 + 14*class]`) is a LANDWARD
# DIRECTION, -1 for the two classes with none (solid land, open water). The
# walk setter `FUN_004e9e80 @0x4e9e80` uses it on both ends of every walk
# (the call to 0x4655f0 at 0x4ea0ab for the start, 0x4ea10e for the destination):
# when the destination cell's class carries a coast bit (`& 0x3c`), the target is
# moved by `angle = dir*0x100 + 0x400` through the sine/cosine tables at
# 0x5ddde8/0x5de5e8 (16.16, so `<< 9 >> 16` is 512 units — exactly one cell),
# and `person[+0x4f]`, the point every arrival test measures against, is that
# moved target. So anything standing on a coast cell — one whose quad reaches
# open sea, which no walker may enter — is walked to from the ground beside it.
# (The sea-level BEACH ring is not coast: its quads are all land-or-shore,
# class 0, and is_walkable already lets a walker stand there.)
#
#     dir: 0 -y  1 -x-y  2 -x  3 -x+y  4 +y  5 +x+y  6 +x  7 +x-y
#
# A level's scenery stands at cell centres (+256 within the 512-unit cell), so
# a 512 move along an axis, or 362 on both for a diagonal, always lands in the
# neighbouring cell DIR_STEP names.
#
# The check that makes it a decode and not a reading: under this repo's own
# quad-corner geometry (CLASS_LUT above, decoded from a different routine),
# every coast class's dir points at its land — the twelve with a land side
# (one, two adjacent or three corners) straight at the land's centroid, and
# the two diagonal pairs at one of their two land corners. Fourteen for
# fourteen against a 1-in-8 chance each; neither table states it
# (test_coast_landward pins it).
const CLASS_DIR := [-1, -1, 4, 6, 0, 2, 5, 7, 1, 3, 1, 3, 5, 7, 1, 3]
const DIR_STEP := [Vector2i(0, -1), Vector2i(-1, -1), Vector2i(-1, 0),
	Vector2i(-1, 1), Vector2i(0, 1), Vector2i(1, 1), Vector2i(1, 0),
	Vector2i(1, -1)]


# --- THE SHORE ORIENTATION AND THE DOCK FLAG (vehicles.md 1.3, 4.5, 4.6) ----
#
# CLASS_DIR above IS the orientation byte of a shore class (`0x5aa329 + 14*class`,
# `movsx` at 0x4655f0): the direction of the LAND beside the cell, -1 for the two
# classes with none. The vehicle code reads it through `((o + 4) & 7) << 8` as a
# HEADING (0 = +y, 0x200 = +x, 0x400 = -y, 0x600 = -x), which is the heading that
# points at the land: checked against the landing offsets of FUN_00466190, which
# step 0x180 from the cell centre in exactly the DIR_STEP direction for all eight
# values (0x4663a0).
func orientation(x: int, y: int) -> int:
	return int(CLASS_DIR[terrain_class(x, y)])


static func landward_heading(o: int) -> int:
	return ((o + 4) & 7) << 8 if o >= 0 else 0


# What the cell dword bit 0x200 stands for in `FUN_0044df40`'s dock test: "a
# building stands on this cell". The world does not own buildings, so Main hands
# in `Buildings.blocks_cell`; unset, no cell has one.
var building_at: Callable = Callable()

# Cell bit 0x2 (OBSTACLE, FUN_0044fad0 / sim/CellObstacle.gd): a tree, stone
# head, pillar, portal, island or bridge stands on the cell. LIVE at runtime
# (vehicles.md 13.1). Main hands in People.cell_obstacle; unset, no cell has one.
var obstacle_at: Callable = Callable()


func obstacle_flag(x: int, y: int) -> bool:
	return obstacle_at.is_valid() and bool(obstacle_at.call(wrapc(x), wrapc(y)))

# `WALK_ALT_DIFF2` (binding row 149), 384 at runtime. The dock flag's ring limit
# is WALK_ALT_DIFF2 * 7 / 8 = 336 (`0x44e488`).
var walk_alt_diff2 := 384


# THE DOCK FLAG, cell dword bit 0x1000000, `FUN_0044df40` (vehicles.md 4.6).
# DECODED. First pass: all four corners of the cell at raw altitude 0, no building
# on any of the eight neighbouring cells (0x44e2d7), and none of the 12 vertices
# ringing the 2x2 corner block above the limit. Second pass, after the class is
# recomputed: the cell's class must carry a shore bit (`flags & 0x3c`). So a
# berth is a sea-level shore cell on a gently sloping beach with no building
# beside it. (The engine stores it per cell and recomputes it for every dirty
# cell; evaluating on demand is the same function of the same inputs.)
func dock_ring_limit() -> int:
	return walk_alt_diff2 * 7 / 8


# Cells whose dock flag FUN_0040b6d0 cleared (cell dword &= ~0x1000000): the
# engine stores the flag per cell, so the clear sticks until FUN_0044df40
# re-derives the cell on a terrain edit (vehicles.md 13.2). Keyed by cell index.
var dock_cleared := {}


# FUN_0040b6d0(B, p): MWSEARCH rings 0..4 (isqrt(dx²+dy²) <= 4: 69 cells) round
# the building's cell, torus-wrapped. Returns the cells it cleared.
func dock_clear_disc(cx: int, cy: int) -> Array:
	var out: Array = []
	for dy in range(-4, 5):
		for dx in range(-4, 5):
			if int(sqrt(float(dx * dx + dy * dy))) <= 4:
				var x := wrapc(cx + dx)
				var y := wrapc(cy + dy)
				dock_cleared[idx(x, y)] = true
				out.append(Vector2i(x, y))
	return out


func dock_flag(x: int, y: int) -> bool:
	if not dock_cleared.is_empty() and dock_cleared.has(idx(x, y)):
		return false
	if get_alt(x, y) != 0 or get_alt(x + 1, y) != 0 \
			or get_alt(x, y + 1) != 0 or get_alt(x + 1, y + 1) != 0:
		return false
	if building_at.is_valid():
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				if (dx != 0 or dy != 0) and bool(building_at.call(x + dx, y + dy)):
					return false
	var lim := dock_ring_limit()
	for i in range(-1, 3):
		if get_alt(x + i, y - 1) > lim or get_alt(x + i, y + 2) > lim:
			return false
	for j in range(0, 2):
		if get_alt(x - 1, y + j) > lim or get_alt(x + 2, y + j) > lim:
			return false
	return (int(CLASS_FLAGS[terrain_class(x, y)]) & CLASS_COAST) != 0


# Where a walk aimed at (x, y) actually ends: the cell itself, unless it is a
# coast cell, in which case the cell one step toward the land.
func walk_target(x: int, y: int) -> Vector2i:
	var cls := terrain_class(x, y)
	if (int(CLASS_FLAGS[cls]) & CLASS_COAST) == 0:
		return Vector2i(wrapc(x), wrapc(y))
	var d: Vector2i = DIR_STEP[int(CLASS_DIR[cls])]
	return Vector2i(wrapc(x + d.x), wrapc(y + d.y))


# Where an order to walk to (x, y) goes, or (-1, -1) if it goes nowhere: the
# coast nudge, then the engine's ground test. NOT `is_land` — the sea-level
# beach ring is walkable (class 0), and refusing it stranded gatherers and
# builders sent to the trees that grow there (Main._order_unit).
func order_destination(x: int, y: int) -> Vector2i:
	var t := walk_target(x, y)
	return t if is_walkable(t.x, t.y) else Vector2i(-1, -1)


# `FUN_0046cfc0`, the terrain vertex builder's water predicate, run the long
# way: bit 0 -> land, no coast bit -> water, otherwise byte +13's bit 7. All
# sixteen classes collapse to "this cell is open sea", which is what
# `GlobeMesh.wave_wets_cell` evaluates by the short route — and a test asserts
# the two agree cell for cell on a shipped level, because the collapse is a
# claim about the tables and not an identity.
func terrain_waves(x: int, y: int) -> bool:
	var cls := terrain_class(x, y)
	var f: int = CLASS_FLAGS[cls]
	if (f & CLASS_SOLID) != 0:
		return false
	if (f & CLASS_COAST) == 0:
		return true
	return (int(CLASS_TAIL[cls]) & 0x80) == 0


# The whole byte, with the hand-over rule: once the fire system owns a cell the
# terrain may not write it. This is what cliff0's row operand is sampled from.
func relief_byte(x: int, y: int) -> int:
	var b: int = burn[idx(x, y)]
	return b if b != 0 else local_relief(x, y)


# The engine's `cl = [cell+0xa]; cl += amount; if (cl > 0xff) cl = 0xff` — a
# SATURATING add onto whatever the byte already held, which is the TERRAIN
# RELIEF the first time a cell catches. That is what makes a cliff go straight
# to lava (its relief is already near 127, so +10 clears the 128 boundary in one
# turn) while flat ground takes several, exactly as the original does.
func add_burn(x: int, y: int, amount: int) -> void:
	var i := idx(x, y)
	var cur: int = burn[i]
	if cur == 0:
		cur = local_relief(x, y)
	_put_burn(i, mini(255, cur + amount))


# --- The DAMAGED MAP ELEMENT registry — how a scar heals ---------------------
#
# DECODED 2026-08-08, docs/formats/spell-damage.md 4.7. Burned ground is not
# cooled cell by cell: the fire agent hands a RECTANGLE to a 100-slot registry
# (table 0x969e9f, stride 8, count 0x969e9d) when it dies, and a single tick
# walks every live slot:
#
#     FUN_00450a70 @0x450a70, called from the per-turn housekeeping at 0x4eca09
#     0x450a70  if (DAT_0089d188 & 0xf) return       ; ONE TURN IN SIXTEEN
#     0x450aad  slot.age += 0x10
#     0x450ac8  phase 1 (growing) -> phase 2 once age >= DME_RESTORE_TIME
#     0x450ad9  phase 2 (decaying) -> phase 3 when the rectangle is fully cool
#
# and the decay itself (FUN_00450b30 mode 2, 0x450c52) is, per cell:
#
#     if (burn >= 0x5c) { burn -= 2 ; if (burn <= 0x5c) hand back to terrain }
#
# So a cell driven to 255 by a volcano takes (255-92)/2 = 82 decay steps of 16
# turns = 1312 game turns to cool, AFTER DME_RESTORE_TIME turns of sitting
# there. Without this a volcano scars the map forever, which is what ours did.
#
# The floor is 0x5c = 92, BELOW the 128 that divides cliff0's terrain half from
# its fire half, and it is NOT a scar (DECODED 2026-10-24, spell-damage.md 4.7):
# every decay call ends by queueing its whole rectangle for the relief writer
# (FUN_0044ddf0(centre, max(w,h)+1, 1) at 0x450d2f), which runs in the next
# turn's housekeeping (FUN_0044df40 at 0x4ec9f5) and rewrites `cell+0x0a` on
# every cell whose 0x4000000 flag is now clear. So 0x5c is only the hand-back
# threshold; one turn later the cell shows its terrain relief again. While a
# cell is still flagged, 92..127 is read as cliff0's terrain rows 23..31 - the
# cooling fire fades through the darkest relief shades. The engine's
# discriminator is the per-cell flag, which is what `burn != 0` stands for.
#
# Two rules of the same code that matter:
#   * the decay (arg mode 2) touches a cell only if its byte is >= 0x5c AND
#     flagged (0x450c7e / 0x450c83). A flagged cell BELOW 0x5c - a flat cell a
#     fire caught only lightly, relief 1 + a few - is left alone, flag and all,
#     and counts as cool; the relief writer keeps off it (0x44e249) until its
#     slot is evicted. Its byte stays frozen.
#   * EVICTION (FUN_004509d0, 0x4509fd..0x450a2f): with all 100 slots live, the
#     slot of greatest age (a signed less-than compare of the ages - the LAST of equals, in slot
#     order) is run once in arg mode 1, which clears the flag on every cell of
#     it unconditionally (0x450ca4 / 0x450bb7) and queues the relief writer -
#     the evicted scar is handed back at once - and the new one takes its slot.
#     New scars otherwise take the FIRST free slot (0x4509e0).
const DME_SLOTS := 100            # the table's own capacity
const DME_TICK_MASK := 0xf        # a byte test of [0x89d188] against 0xf at 0x450a70
const DME_AGE_STEP := 0x10        # add 0x10 to the slot           at 0x450aad
const DME_RESTORE_TIME := 6000    # P3CONST_DME_RESTORE_TIME, 0x5aa59c (fallback)
# The live value: Main sets it from GameConstants.runtime("DME_RESTORE_TIME"),
# what the exe's loader leaves at 0x5aa59c (docs/engine/constants.md).
var dme_restore_time := DME_RESTORE_TIME
const DME_COOL_STEP := 2          # subtract 2                  at 0x450baa
const DME_COOL_FLOOR := 0x5c      # compare with 0x5c           at 0x450ba4

# One dictionary per live scar: {x0, y0, w, h, age, phase}.
var scars: Array = []
var _dme_turn := 0


# Register a burned rectangle. `FUN_004509d0(2, topleft, w, h)` at 0x513096,
# which EVICTS THE OLDEST slot when the table is full rather than refusing.
func scorch(cx: int, cy: int, radius: int) -> void:
	scorch_rect(cx - radius, cy - radius, radius * 2 + 1, radius * 2 + 1)


# The general rectangle (FUN_004509d0 mode 2 takes the top-left corner and a
# width and height): Earthquake registers its 10 x 2 rift strip with it.
func scorch_rect(x0: int, y0: int, w: int, h: int) -> void:
	_dme_register({"x0": wrapc(x0), "y0": wrapc(y0), "w": w, "h": h, "age": 0, "phase": 1})


# FUN_004509d0's slot choice: the first free slot, else evict the oldest
# (greatest age, the LAST such in slot order) after handing its cells back.
# `scars` keeps registration order; each entry carries its engine `slot`.
func _dme_register(s: Dictionary) -> void:
	var used := {}
	for t in scars:
		used[int(t.get("slot", -1))] = true
	var slot := -1
	for i in range(DME_SLOTS):
		if not used.has(i):
			slot = i
			break
	if slot < 0:
		var oldest := 0
		for i in range(1, scars.size()):
			var a := int(scars[i]["age"])
			var b := int(scars[oldest]["age"])
			if a > b or (a == b and int(scars[i]["slot"]) > int(scars[oldest]["slot"])):
				oldest = i
		slot = int(scars[oldest]["slot"])
		for k in _scar_cells(scars[oldest]):
			_put_burn(k, 0)          # arg mode 1: every flag cleared, no test
		scars.remove_at(oldest)
	s["slot"] = slot
	scars.append(s)


func _scar_cells(s: Dictionary) -> PackedInt32Array:
	var ks := PackedInt32Array()
	if s.has("cells"):
		for c in s["cells"]:
			ks.append(idx(int(c.x), int(c.y)))
	else:
		for j in range(int(s["h"])):
			for i in range(int(s["w"])):
				ks.append(idx(int(s["x0"]) + i, int(s["y0"]) + j))
	return ks


# Register a burned FOOTPRINT — `FUN_004509d0(1, corner, shape, 0)` at
# 0x40b2f6, the slot a building leaves when its wood runs out (FUN_0040b230,
# sim/Buildings.gd _scorch_footprint). Mode 1 keeps a SHAPES id instead of a
# rectangle and its cooler (FUN_00450b30 mode 1, via FUN_004b9ef0) walks that
# shape's cells; the per-cell rule is the same as the rectangle's. We keep the
# footprint's cells themselves, which is the shape resolved once.
func scorch_cells(cells: Array) -> void:
	_dme_register({"cells": cells.duplicate(), "age": 0, "phase": 1})


# One GAME TURN of the registry. Gated internally, so the caller just calls it
# every turn exactly as the engine's housekeeping does.
func decay_turn() -> void:
	_dme_turn += 1
	if _dme_turn & DME_TICK_MASK:
		return
	if scars.is_empty():
		return
	var keep: Array = []
	for s in scars:
		s["age"] = int(s["age"]) + DME_AGE_STEP
		if int(s["phase"]) == 1:
			if int(s["age"]) >= dme_restore_time:
				s["phase"] = 2
			keep.append(s)
			continue
		if _cool_rect(s):
			continue                  # phase 3: fully cool, slot freed
		keep.append(s)
	scars = keep


# FUN_00450b30 mode 2. Returns true once nothing in the rectangle is still hot.
func _cool_rect(s: Dictionary) -> bool:
	var done := true
	for k in _scar_cells(s):
		var b: int = burn[k]
		if b < DME_COOL_FLOOR:
			# Unflagged (0), or flagged below the floor: arg mode 2 leaves it
			# alone, flag and byte (0x450c81 `jb` skips the clear too).
			continue
		b -= DME_COOL_STEP
		if b <= DME_COOL_FLOOR:
			_put_burn(k, 0)       # handed back to the terrain
		else:
			_put_burn(k, b)
		# 0x450c9b: "not finished" is set for EVERY cell the pass cooled,
		# including the one it just handed back — so the slot outlives its
		# last hot cell by one tick (the pass after finds nothing to cool).
		done = false
	return done


# --- Toroidal coordinate helpers -------------------------------------------
# Every grid access goes through these. Wrapping is not optional.

static func wrapc(v: int) -> int:
	return ((v % SIZE) + SIZE) % SIZE


static func idx(x: int, y: int) -> int:
	return wrapc(y) * SIZE + wrapc(x)


func get_alt(x: int, y: int) -> int:
	return alt[idx(x, y)]


# --- CELL FLAG 0x4, E2_ME_FLAGS_NO_ENTRY (docs/formats/level-dat.md) ---------
#
# The level file's 0x10000..0x14000 layer: one byte per cell, non-zero sets
# cell flag 0x4 (loader 0x484da9..0x484dc6). Purely level-authored — nothing in
# play writes it — so it is a FENCE the level draws (levl2002's diagonal line,
# levl2079's tutorial coast bands). Read by the person step test (0x5178d0,
# answer 2), the stand/place test (0x518200), vehicles, the melee spot, the
# angel heading, the guard walkable test and tree spots; see the consumers'
# comments for the ones we do not model.
var no_entry := PackedByteArray()
var no_entry_count := 0
# THE LOAD-ORDER QUIRK. The passability masks (0x422a60, which clears a cell's
# half-cell bit when flag 0x4 is set) are built at 0x484ccc BEFORE the flag
# layer is read, so at level start masks A/B do NOT carry the fence; a later
# LOCAL rebuild (the terrain-damage path, 0x44f54e / 0x44fbbc) does. We do not
# keep the bitmaps (everything is evaluated per probe), so this array is the
# set of fence HALF-CELLS a local rebuild has already folded in: empty at
# load, filled by rebuild_masks around any altitude change.
#
# THE REBUILD RECTANGLE (DECODED 2026-10-21, level-dat.md; 0x422a60(coord, r)):
# half-cells 2c-2r .. 2c+2r per axis (4r+1 of them, toroidal), so cells
# c-r..c+r-1 whole and cell c+r ONLY its low half-cell row/column. The one-cell
# altitude setter (FUN_0044fde0, 0x44fe6c) notifies with r = 1 about the cell
# whose corner it wrote. The array is therefore HALF-CELL resolution
# (HALF x HALF, index hy * HALF + hx) - the planner's own probe coordinates.
const HALF := SIZE * 2
var no_entry_in_masks := PackedByteArray()


func _half_idx(hx: int, hy: int) -> int:
	return (hy & (HALF - 1)) * HALF + (hx & (HALF - 1))


# CELL FLAG 0x4000, "keep idlers off" (idle_movement.md 17.3). Unnamed in
# Populous.dll. SET on a building plan's DOOR cell when its shape is created
# (FUN_004b8070 0x4b8135), cleared when the shape is deleted (FUN_004ba410
# 0x4ba459); and SET on the cell a construction worker has just cleared of
# idlers (job 4, FUN_00496220 0x4965ff), NEVER cleared (faithful to the leak:
# the footprint cell is covered by the building's 0x200 once it is built).
# Its one reader we model is the standing-slot refusal FUN_004d55a0
# (`flags & 0x4206`), sim/Idle.gd `takes_slots`. Writers: Idle.plan_event.
var keep_off := PackedByteArray()
var keep_off_count := 0


func keep_off_at(x: int, y: int) -> bool:
	return keep_off_count > 0 and keep_off[idx(x, y)] != 0


func set_keep_off(x: int, y: int, on: bool) -> void:
	if keep_off.size() != CELLS:
		keep_off.resize(CELLS)
		keep_off.fill(0)
	var i := idx(x, y)
	var was := keep_off[i] != 0
	if was == on:
		return
	keep_off[i] = 1 if on else 0
	keep_off_count += 1 if on else -1


# Flag 0x4 on this cell, as the step / stand / spot tests read it directly.
func no_entry_at(x: int, y: int) -> bool:
	return no_entry_count > 0 and no_entry[idx(x, y)] != 0


# Flag 0x4 AS MASK A SEES IT at one HALF-CELL (0x422b05) - what the route
# planner (hx, hy are half-cell coordinates, cell * 2 + 0/1) and the physics
# probe.
func no_entry_masked_half(hx: int, hy: int) -> bool:
	return no_entry_count > 0 and no_entry_in_masks[_half_idx(hx, hy)] != 0


# ...and for "this cell": true if any of its four half-cells carries it.
func no_entry_masked_at(x: int, y: int) -> bool:
	if no_entry_count == 0:
		return false
	for dy in 2:
		for dx in 2:
			if no_entry_in_masks[_half_idx(x * 2 + dx, y * 2 + dy)] != 0:
				return true
	return false


# 0x422a60(coord, r) about cell (cx, cy): walk half-cells 2c-2r .. 2c+2r and
# fold in every one whose CELL (hx >> 1) carries flag 0x4 (0x422b05 clears the
# bit for it). Byte-wrapped, i.e. toroidal.
func rebuild_masks(cx: int, cy: int, r: int) -> void:
	if no_entry_count == 0:
		return
	for hy in range(2 * cy - 2 * r, 2 * cy + 2 * r + 1):
		for hx in range(2 * cx - 2 * r, 2 * cx + 2 * r + 1):
			if no_entry[idx(hx >> 1, hy >> 1)] != 0:
				no_entry_in_masks[_half_idx(hx, hy)] = 1


func set_no_entry(x: int, y: int, on: bool) -> void:
	if no_entry.size() != CELLS:
		no_entry.resize(CELLS)
		no_entry.fill(0)
		no_entry_in_masks.resize(HALF * HALF)
		no_entry_in_masks.fill(0)
	var i := idx(x, y)
	var was := no_entry[i] != 0
	no_entry[i] = 1 if on else 0
	if not on:
		for dy in 2:
			for dx in 2:
				no_entry_in_masks[_half_idx(x * 2 + dx, y * 2 + dy)] = 0
	no_entry_count += (1 if on else 0) - (1 if was else 0)


# Bumped ONLY when a cell crosses sea level, i.e. when the LAND MASK changes.
# `sim/AINav.gd` stamps its flood fill with this, so ordinary sculpting that
# leaves every cell on the same side of the waterline costs nothing — and a
# single Land Bridge that joins two islands invalidates it exactly once.
# Altitude alone is not enough to stamp on: it moves every tick a spell runs.
var land_version := 0
# Bumped on EVERY altitude change. The route planner's passability depends on
# local relief, not just the waterline, so its cross-search memo is stamped
# with this (and the building footprints' version).
var alt_version := 0

# WHICH cells changed altitude since the renderer last asked — the terrain
# mesh's dirty list, recorded at the one place every write goes through.
#
# The renderer used to learn about edits only from explicit `_mark_dirty`
# calls, and anything that called set_alt without one stayed stale on screen:
# a building re-levelling its footprint after the ground moved under it
# (Buildings._ground_check, several turns after every land spell, crew stomp
# or level-open flatten) changed altitudes that no chunk was ever rebuilt for,
# until some unrelated edit happened to cover that chunk. Recording here makes
# a silent writer impossible. Each cell is listed once however often it moves
# (the mark array dedupes), so the list is bounded by CELLS even in a headless
# run where nothing ever drains it. `take_changed_cells` drains it.
var _changed := PackedInt32Array()
var _changed_mark := PackedByteArray()


func set_alt(x: int, y: int, v: int) -> void:
	var i := idx(x, y)
	var nv := clampi(v, 0, MAX_ALT * 2)
	if (alt[i] > SEA_LEVEL) != (nv > SEA_LEVEL):
		land_version += 1
	if alt[i] != nv:
		alt_version += 1
		if _changed_mark.size() != CELLS:
			_changed_mark.resize(CELLS)
			_changed_mark.fill(0)
		if _changed_mark[i] == 0:
			_changed_mark[i] = 1
			_changed.append(i)
	var moved := alt[i] != nv
	alt[i] = nv
	if moved and not dock_cleared.is_empty():
		# The terrain re-derive (FUN_0044df40) over the cells the vertex touches
		# brings their dock flag back (the 12-vertex ring: x-2..x+1).
		for dy in range(-2, 2):
			for dx in range(-2, 2):
				dock_cleared.erase(idx(x + dx, y + dy))
	if moved and no_entry_count > 0:
		rebuild_masks(x, y, 1)


# THE OBJECT-SHADOW NIBBLE, `cell+0xE & 0xF` (docs/engine/unmapped/0x401000-
# 0x460000.md D9). Written by the scenery footprint stamp (FUN_00403c10, via
# sim/SceneryLight.gd) and read by the terrain's per-cell LIGHT:
#     L = clamp(trunc(num / 350) + ((nibble) + 8) * 16, 0, 255)      (0x4be230)
# so each point of bias moves the cell 16 columns along bigf0's U column, toward
# DARKER (flat ground at 128 is the engine's lit reference; the sun term is
# trunc(147 * (1 + gx + gy) / 350)). Empty ground is 0 (flat
# terrain 128). Lazily allocated: an empty array means "all zero", which is
# what every level without stamped scenery keeps.
#
# A change goes through the same dirty list as an altitude change, so the chunks
# under it rebuild (the light rides in the mesh's vertex colour alpha).
var light_bias := PackedByteArray()
# `cell |= 0x10` — set by the same stamp on every masked cell. Its readers are
# NOT decoded (nothing here consumes it); kept so the stamp is complete.
var stamp_flag := PackedByteArray()


func get_light_bias(x: int, y: int) -> int:
	if light_bias.is_empty():
		return 0
	return light_bias[idx(x, y)]


func set_light_bias(x: int, y: int, v: int) -> void:
	var i := idx(x, y)
	if light_bias.is_empty():
		if v == 0:
			return
		light_bias.resize(CELLS)
		light_bias.fill(0)
	var nv := v & 0xf
	if light_bias[i] == nv:
		return
	light_bias[i] = nv
	if _changed_mark.size() != CELLS:
		_changed_mark.resize(CELLS)
		_changed_mark.fill(0)
	if _changed_mark[i] == 0:
		_changed_mark[i] = 1
		_changed.append(i)


func set_stamp_flag(x: int, y: int) -> void:
	if stamp_flag.is_empty():
		stamp_flag.resize(CELLS)
		stamp_flag.fill(0)
	stamp_flag[idx(x, y)] = 1


# The flat indices (y * SIZE + x) of every cell set_alt has changed since the
# last call, each once, in first-change order — and forget them.
func take_changed_cells() -> PackedInt32Array:
	var out := _changed
	_changed = PackedInt32Array()
	for i in out:
		_changed_mark[i] = 0
	return out


func is_land(x: int, y: int) -> bool:
	return get_alt(x, y) > SEA_LEVEL


# Shortest signed delta from a to b on a wrapping axis (for pathfinding later).
static func wrap_delta(a: int, b: int) -> int:
	var d := wrapc(b - a)
	return d - SIZE if d > SIZE / 2 else d


# The same on a continuous coordinate, for anything holding a sub-cell
# position — a walking person, a building's door test. render/GlobeMesh.gd has
# its own copy for the projection; this is the SIM's, so gameplay code never
# has to reach into the renderer for torus arithmetic.
static func wrap_deltaf(a: float, b: float) -> float:
	var d := fposmod(b - a, float(SIZE))
	return d - float(SIZE) if d > float(SIZE) * 0.5 else d


# Toroidal distance between two cells, in cells.
static func torus_dist(ax: int, ay: int, bx: int, by: int) -> float:
	var dx := float(wrap_delta(ax, bx))
	var dy := float(wrap_delta(ay, by))
	return sqrt(dx * dx + dy * dy)


# --- Loading ----------------------------------------------------------------

const NO_ENTRY_OFFSET := 0x10000

# Read a real level: 128x128 little-endian uint16 altitudes at offset 0.
# See docs/formats/level-dat.md. Returns false if the file can't be used.
func load_level(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	if f.get_length() < CELLS * 2:
		f.close()
		return false
	for i in range(CELLS):
		alt[i] = f.get_16()
	# 0x8000..0x10000 is a stale save buffer the engine reads and drops (66 of
	# 66 shipped files: two copies of the first 0x4000 bytes). Nothing to load.
	# 0x10000..0x14000: the NO_ENTRY layer, a byte per cell, row-major.
	no_entry = PackedByteArray()
	no_entry_in_masks = PackedByteArray()
	no_entry_count = 0
	if f.get_length() >= NO_ENTRY_OFFSET + CELLS:
		f.seek(NO_ENTRY_OFFSET)
		var layer := f.get_buffer(CELLS)
		for i in range(CELLS):
			if layer[i] != 0:
				set_no_entry(i % SIZE, i / SIZE, true)
	f.close()
	land_version += 1
	alt_version += 1
	return true


# Roll the grid so the landmass sits at the centre (64, 64).
#
# The torus has no privileged origin, so arithmetic on DIFFERENCES is unchanged
# — but the engine's unfolded `movsx` windows, the route planner's tie and any
# fixed file cell are not: docs/engine/recentre.md lists every such place and
# how it reads the file frame (EnginePhysics.file_origin, fx / fy). It
# mattered enormously for the sphere projection, where grid rows 0 and
# 127 collapse to the POLES. Campaign level 1's island straddles both seams,
# so unrolled it is torn across both poles and unusable.
#
# Uses a circular mean on both axes, since a straddling island's arithmetic
# mean lands on the opposite side of the world.
#
# How far the map has been rolled from the file's own frame. Add it to any
# coordinate that came out of the level file — object positions especially —
# or it will be off by exactly this much.
var recenter_shift := Vector2i.ZERO


func recenter_on_land() -> void:
	var sx := 0.0
	var sy := 0.0
	var cx_ := 0.0
	var cy_ := 0.0
	var n := 0
	for y in range(SIZE):
		for x in range(SIZE):
			if alt[idx(x, y)] <= SEA_LEVEL:
				continue
			var ax := float(x) / float(SIZE) * TAU
			var ay := float(y) / float(SIZE) * TAU
			sx += cos(ax); cx_ += sin(ax)
			sy += cos(ay); cy_ += sin(ay)
			n += 1
	if n == 0:
		return
	var mx := int(round(fposmod(atan2(cx_ / n, sx / n), TAU) / TAU * SIZE))
	var my := int(round(fposmod(atan2(cy_ / n, sy / n), TAU) / TAU * SIZE))
	var dx := SIZE / 2 - mx
	var dy := SIZE / 2 - my
	if dx == 0 and dy == 0:
		return
	var rolled := PackedInt32Array()
	rolled.resize(CELLS)
	for y in range(SIZE):
		for x in range(SIZE):
			rolled[idx(x + dx, y + dy)] = alt[idx(x, y)]
	alt = rolled
	if no_entry_count > 0:
		var r_ne := PackedByteArray()
		r_ne.resize(CELLS)
		var r_nm := PackedByteArray()
		r_nm.resize(HALF * HALF)
		for y in range(SIZE):
			for x in range(SIZE):
				r_ne[idx(x + dx, y + dy)] = no_entry[idx(x, y)]
		for hy in range(HALF):
			for hx in range(HALF):
				r_nm[_half_idx(hx + 2 * dx, hy + 2 * dy)] = no_entry_in_masks[_half_idx(hx, hy)]
		no_entry = r_ne
		no_entry_in_masks = r_nm
	land_version += 1
	alt_version += 1
	# Anything else read from the SAME level file — the object list above all —
	# is in the file's frame, not this one, and has to be rolled by the same
	# amount or it lands in the sea. Accumulated, since nothing stops a caller
	# recentring twice.
	recenter_shift = Vector2i(wrapc(recenter_shift.x + dx), wrapc(recenter_shift.y + dy))


func generate_noise(noise_seed: int = 1337) -> void:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_PERLIN
	n.seed = noise_seed
	n.frequency = 0.035
	for y in range(SIZE):
		for x in range(SIZE):
			# Sample on a torus in 4D-ish fashion so the noise wraps seamlessly.
			var a := float(x) / SIZE * TAU
			var b := float(y) / SIZE * TAU
			var v := n.get_noise_3d(cos(a) * 20.0, sin(a) * 20.0, cos(b) * 20.0 + sin(b) * 20.0)
			alt[idx(x, y)] = int(maxf(0.0, v) * 2.0 * MAX_ALT)
	land_version += 1
	alt_version += 1


# --- Terrain deformation ----------------------------------------------------
#
# TWO brushes live here and they are NOT the same thing.
#
# `lsme_alter` below is the ENGINE's raise/lower, decoded instruction by
# instruction from `FUN_00513d20`. That is the one the sculpt tool wants.
#
# `deform` is OURS: an ADDITIVE smoothstep falloff with a free radius and a
# free amount, invented early and never in the original. Nothing in
# D3DPopTB.exe computes a smoothstep, and no engine brush takes an "amount"
# — the engine's step is the fixed `LSME_ALT_ALTER_AMT`. It stays because
# several callers (the land spells, `--deform-notify`, `--raise`) need a
# general-purpose "move this area by this much" that the engine's fixed
# 13-cell / 32-unit brush cannot express, and porting the cosine profile into
# this signature would silently change all of them. Use it for scenery and
# test fixtures; use `lsme_alter` for anything claiming to be the shaman.

func deform(cx: int, cy: int, radius: int, amount: int) -> void:
	for dy in range(-radius, radius + 1):
		for dx in range(-radius, radius + 1):
			var d := sqrt(float(dx * dx + dy * dy))
			if d > float(radius):
				continue
			var falloff := 1.0 - d / float(radius + 1)
			# Smoothstep-ish so the centre moves most and edges feather.
			falloff = falloff * falloff * (3.0 - 2.0 * falloff)
			var delta := int(round(float(amount) * falloff))
			if delta != 0:
				set_alt(cx + dx, cy + dy, get_alt(cx + dx, cy + dy) + delta)


# --- The ENGINE's raise/lower brush (LSME), decoded --------------------------
#
# `FUN_00513d20` @0x513d20 in D3DPopTB.exe, the create body for effect
# subtypes 44 (raise) and 45 (lower) — reached through the effect-create table
# at 0x50a59c, slots 43/44 (`0x50a010`/`0x50a01c` are one-line thunks into it).
# It writes altitudes, notifies, marks a 9x9 block for redraw, and DESTROYS
# ITSELF: one element is one step, and nothing repeats it from inside.
#
#   0x513d28  esi = 1 for subtype 44 (raise), 0 for 45 (lower)
#   0x513d77  ecx = [0x5aa5d8]  LSME_ALT_ALTER_AMT             (= 32)
#   0x513d88  if lowering: ecx = -ecx
#   0x513d8a  eax = the CENTRE cell's altitude
#   0x513d8e  edi = eax + ecx, clamped to 0 .. 0x400           the TARGET
#   0x513da4  5 rows x 5 columns of cells (the byte coord steps by 2)
#   0x513dd9  eax = dist(centre, cur)  via 0x450370            EUCLIDEAN
#   0x513de1  if eax > 0x400 skip (signed)                      two cells
#   0x513e2c  ebp = cos_table[(dist << 9) >> 10 & 0x7ff]       0x5de5e8
#   0x513e33  ebp = (ebp * edi) >> 16                          the PROFILE
#   0x513e3c  raise: apply only if the cell is BELOW it (`jl`)
#   0x513e79  lower: apply only if the cell is ABOVE it (`jg`)
#   0x513e88  cell.altitude = ebp, clamped to 0 .. 0x400
#
# THREE THINGS THIS IS NOT, all of which we had wrong:
#
# (a) It is not ADDITIVE. The profile is an ABSOLUTE cone whose apex is the
#     centre cell's altitude plus one step, so a raise on high flat ground
#     moves the CENTRE only — the ring is already above `cos(r) * target` and
#     the `jl` gate skips it. That is where Populous's conical hills come
#     from, and an additive falloff cannot produce them at any amount.
# (b) The step is 32 raw units — an EIGHTH of a cell (256 raw = 1 cell). Our
#     `Main.BRUSH_STEP` was 256, eight times too big.
# (c) The footprint is 13 cells, not 25 and not 81: the 5x5 is culled by
#     Euclidean distance at exactly 0x400 units with a `jg`, so (2,0) at
#     1024 units survives and (2,1) at 1144 does not.
#
# The cosine table at 0x5de5e8 is 2048 entries of 16.16, and it is EXACTLY
# `int(65536 * cos(TAU * i / 2048))` — truncation toward zero, 0 mismatches
# over all 2048 entries (`round()` misses 976 of them, and the difference is
# not cosmetic: it moves the written altitude by one unit for 2933 of the
# (index, target) pairs the brush can reach). Only indices 0..512 are ever
# read, i.e. a QUARTER cosine falling 1 -> 0 across the two-cell radius.
const LSME_ALT_ALTER_AMT := 32        # [0x5aa5d8], read ONLY at 0x513d79
const LSME_BRUSH_CELLS := 5           # 0x513da4 rows / 0x513dca columns
const LSME_RANGE_UNITS := 0x400       # 0x513de1 signed compare, greater skips (0x400)
const LSME_UNITS_PER_CELL := 512      # (2 byte coords) << 8, in FUN_00450370
const LSME_COS_ENTRIES := 2048        # the table at 0x5de5e8
const LSME_COS_SHIFT := 16            # an arithmetic shift right by 0x10 at 0x513e39

# `LSME_WRANGE_RAISE_LOWER` [0x5aa5e0] = 7168 units = 14 cells, enforced by
# FUN_004c2830 before the order is even queued (0x4ad339). The anchor is the
# LOCAL PLAYER'S REINCARNATION SITE, not the shaman: 0x89dad9 is player record
# 0x89d1c8 + 0x911 (stride 0xc65, index [0x89c6f0]), the site centre that
# FUN_00419810 writes at level start. The same routine also refuses outright
# unless the multiplayer land-shaping phase is on (`[0x89d17c] & 0x20`) and
# the pointer is on the world (`[0x87cabc] & 1`). It is a property of the
# player, not of the brush, so it lives here as a constant and the caller
# (Main._sculpt_in_range) applies it — see `lsme_in_range`.
const LSME_WRANGE_RAISE_LOWER := 7168


# The engine's table at 0x5de5e8, computed rather than shipped. Verified
# entry-for-entry against the binary in `test_lsme_brush`.
static func lsme_cos(i: int) -> int:
	return int(65536.0 * cos(TAU * float(i & (LSME_COS_ENTRIES - 1))
			/ float(LSME_COS_ENTRIES)))


# FUN_00586000: Newton's method on an integer seed table, and it lands on
# floor(sqrt(n)) for every value tested. Godot has no integer sqrt, and a
# float one is off by one either side near a perfect square — which is exactly
# where the brush's boundary test lives.
static func isqrt(n: int) -> int:
	if n <= 0:
		return 0
	var r := int(sqrt(float(n)))
	while r > 0 and r * r > n:
		r -= 1
	while (r + 1) * (r + 1) <= n:
		r += 1
	return r


# FUN_00450370: the distance the brush culls on, in engine position units.
# The engine works in BYTE coordinates (cell * 2), folds each |delta| to at
# most 0x80 — the torus wrap, 0x100 byte coords being the whole 128-cell
# axis — then shifts both by 8, squares, sums and roots. So one cell is
# (2 << 8) = 512 units and the whole thing is 512 * sqrt(dx^2 + dy^2), taken
# as an integer.
static func lsme_dist_units(ax: int, ay: int, bx: int, by: int) -> int:
	# (|d| * 2) << 8 == |d| * LSME_UNITS_PER_CELL: the byte coordinate is two
	# per cell, and the shift lifts it to position units.
	var dx := absi(wrap_delta(ax, bx)) * LSME_UNITS_PER_CELL
	var dy := absi(wrap_delta(ay, by)) * LSME_UNITS_PER_CELL
	return isqrt(dx * dx + dy * dy)


# Is a cell within the player's land-shaping reach (measured from the
# reincarnation site, see above)? FUN_004c2830 measures with
# FUN_004503f0 (the same wrap-folded metric, one coordinate width up) and
# fails on a signed compare of [0x5aa5e0] with the distance, less-than rejects — so equality passes.
static func lsme_in_range(shaman_x: int, shaman_y: int, cx: int, cy: int) -> bool:
	return lsme_dist_units(shaman_x, shaman_y, cx, cy) <= LSME_WRANGE_RAISE_LOWER


# The cells one element touches: the 5x5 block culled to the Euclidean disc.
# `jg`, not `jge` — (2,0) sits exactly on the limit and stays.
static func lsme_brush_cells(cx: int, cy: int) -> Array:
	var out: Array = []
	var half := (LSME_BRUSH_CELLS - 1) / 2
	for dy in range(-half, half + 1):
		for dx in range(-half, half + 1):
			if lsme_dist_units(cx, cy, cx + dx, cy + dy) > LSME_RANGE_UNITS:
				continue
			out.append(Vector2i(wrapc(cx + dx), wrapc(cy + dy)))
	return out


# ONE raise/lower element. Returns the cells whose altitude actually moved, so
# a caller can mark chunks dirty and drop one order marker per cell without
# re-deriving the footprint.
#
# NOTE the profile is computed from the centre cell's altitude BEFORE the walk
# (the engine reads it at 0x513d8a, outside the loop), so the order the 25
# candidates are visited in cannot matter.
func lsme_alter(cx: int, cy: int, raise_land: bool) -> Array:
	var step := LSME_ALT_ALTER_AMT if raise_land else -LSME_ALT_ALTER_AMT
	var target := clampi(get_alt(cx, cy) + step, 0, MAX_ALT)
	var moved: Array = []
	var half := (LSME_BRUSH_CELLS - 1) / 2
	for dy in range(-half, half + 1):
		for dx in range(-half, half + 1):
			var d := lsme_dist_units(cx, cy, cx + dx, cy + dy)
			if d > LSME_RANGE_UNITS:
				continue
			var f := lsme_cos((d >> 1) & (LSME_COS_ENTRIES - 1))
			var cur := get_alt(cx + dx, cy + dy)
			var profile := 0
			if raise_land:
				profile = (f * target) >> LSME_COS_SHIFT
				if cur >= profile:
					continue
			else:
				profile = MAX_ALT - ((f * (MAX_ALT - target)) >> LSME_COS_SHIFT)
				if cur <= profile:
					continue
			set_alt(cx + dx, cy + dy, clampi(profile, 0, MAX_ALT))
			moved.append(Vector2i(wrapc(cx + dx), wrapc(cy + dy)))
	return moved


# --- Movement ----------------------------------------------------------------

# One greedy walking step toward (ox, oy): the neighbouring LAND cell that gets
# strictly closer, toroidally, to the goal. Returns (-1, -1) when no land
# neighbour improves on standing still — the caller should DROP the order
# rather than keep asking, or a unit facing a shoreline paces forever.
#
# Deliberately greedy, not A*: strict progress means every walk terminates, and
# "walk over there" on open ground is what a move order needs. A unit ordered
# around a large obstacle stops at the water's edge instead of routing around
# it; real pathfinding is future work.
func step_toward(gx: int, gy: int, ox: int, oy: int) -> Vector2i:
	var best := Vector2i(-1, -1)
	var best_d := torus_dist(gx, gy, ox, oy)
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if dx == 0 and dy == 0:
				continue
			var nx := wrapc(gx + dx)
			var ny := wrapc(gy + dy)
			# The ENGINE's ground test, not `alt > 0`: the route planner's
			# oracle and the drown check (People.drowns) both stand on
			# is_walkable, which counts the beach ring round every island as
			# ground. With `is_land` here the planner routed along the beach,
			# the walker refused the first step, and Combat re-ordered the
			# chase every tick — 2158 times in a 2000-tick soak of level 2010.
			if not is_walkable(nx, ny):
				continue
			# 0x5178d0 answers 2 for a cell carrying flag 0x4 (level fence).
			if no_entry_at(nx, ny):
				continue
			# A cell-hopping walker could squeeze a diagonal step between two
			# diagonal-adjacent fence cells; the engine's point-based step
			# cannot (the corner point lands in a fence cell). Refuse it.
			if dx != 0 and dy != 0 and no_entry_at(gx + dx, gy) and no_entry_at(gx, gy + dy):
				continue
			var d := torus_dist(nx, ny, ox, oy)
			if d < best_d - 1e-6:
				best_d = d
				best = Vector2i(nx, ny)
	return best


# Land coverage 0..1 — cheap sanity metric, used by tests and diagnostics.
func land_fraction() -> float:
	var n := 0
	for i in range(CELLS):
		if alt[i] > SEA_LEVEL:
			n += 1
	return float(n) / float(CELLS)


func alt_max() -> int:
	var m := 0
	for i in range(CELLS):
		m = maxi(m, alt[i])
	return m
