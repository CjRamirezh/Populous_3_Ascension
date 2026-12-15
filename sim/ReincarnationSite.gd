extends RefCounted
#
# The reincarnation site — the SIM half of the creation sequence.
#
# Everything here is grid-space arithmetic on PopWorld, decoded from
# D3DPopTB.exe and written up in docs/formats/reincarnation-site.md. The
# orchestration (who walks where, when a stone node spawns, the beam) lives in
# Main.gd; this file holds the numbers and the per-turn terrain morph so the
# headless tests can pin them without a scene tree.
#
# "Turn" throughout means the engine's ~12 fps game turn, which is Main's
# simulation step (sim/TurnClock.gd).

const PopWorld = preload("res://sim/World.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")
const Idle = preload("res://sim/Idle.gd")
const Person = preload("res://sim/Person.gd")
const PersonSpells = preload("res://sim/PersonSpells.gd")

# One Populous cell is 512 engine units.
const UNITS_PER_CELL := 512

# The 8 talon-stone offsets from the site centre, in CELLS, in the engine's
# table order (static table 0x5a9f10; signed byte pairs in half-cells). A
# rounded octagon: radius 3 on the cardinals, 2*sqrt(2) on the diagonals.
# Ground truth: levl2072 ships a complete ring matching this cell-for-cell.
# The CREATION sequence walks this table in REVERSE (slot 7 first).
const OFFSETS: Array[Vector2i] = [
	Vector2i(0, 3), Vector2i(2, 2), Vector2i(3, 0), Vector2i(2, -2),
	Vector2i(0, -3), Vector2i(-2, -2), Vector2i(-3, 0), Vector2i(-2, 2),
]

const CAST_TURNS := 12         # the levitate anim (0x5d), 12 turns
const PREPARE_TURNS := 21      # PREPARE_RS_LAND effect lifetime
const FLATTEN_GROW := 160      # flatten radius growth, units/turn, for 16 turns
const FLATTEN_CAP := 2560      # = 5.0 cells — the RADIUS; see PREPARE_RINGS
const FLATTEN_STEP := 128      # alt-units each in-radius cell moves per turn

# =============================================================================
# THE PREPARE_RS_LAND THINK — effect 8, model 7, FUN_0050c840 @0x50c840
# (D3DPopTB.exe; created by the order-18 handler FUN_00433a10's state 2 at
# 0x433d40, which then sets the think's "convert wilds" bit via FUN_0050c820).
# Decoded 2026-10-14. Per think (+0x2d = k, 0-based):
#
#   k == 0: radius +0x72 = ring +0x74 = 0xa0; create 32 SPARKLEs (effect 60)
#           chained through +0x6e, angles 0, 0x40, ... (0x50c8a9..0x50c933)
#   list = FUN_0049c7a0(&pos)           ; the ring walker, rings 0..3
#   for each listed cell:
#       if dist2(pos, cell corner) > (+0x72)^2: skip          ; FUN_00450450
#       if cell alt != +0x41: FUN_0044fde0(cell, +0x41, 0x80, 1) ; the flatten
#       for each thing on the cell (cell+6, then thing+0x20):
#           PERSON, owner 0xff, subtype 1 (WILD), and +0x76 & 1:
#               FUN_004d7fd0(wild, owner, &wild.pos)          ; 0x50cabe
#               FUN_004ed8a0(7, 0x3a, owner, &wild.pos)       ; effect 58
#           PERSON of another tribe, +0x76 & 2 (the RESPAWN rite only,
#               FUN_0050c830 from the soul at 0x502d51): state 0x1a and
#               FUN_004da080 — NOT this rite, NOT modelled here
#           SCENERY with table flag 0x20 (trees): effect 5, and the effect
#               stays alive while any remain (the 0x50cb02 flag) — NOT modelled
#   if k < 16: +0x72 += 0xa0, +0x74 += 0xa0; clamp 0xa00 / 0x800
#   each sparkle: drop a SMALL_SPARKLE (61) where it stands, angle += 0x5b,
#                 move to radius +0x74 at the new angle
#   if ++k > 20: destroy the sparkles, and self unless a tree was seen
#
# THE CELL SET IS THE RING WALKER'S, NOT THE RADIUS'S. FUN_0049c7a0 is the
# list Flatten (spell 13) uses too: FUN_0049a2f0(2, 0, 0, 3), rings 0..3 of
# data/MWSEARCH.DAT — the isqrt(d^2) <= 3 disc, 45 cells, with (0,0), (0,1)
# and (0,2) listed TWICE (sim/Idle.gd walk(), held by the ring_walk oracle).
# So the 2560-unit radius cap never reaches its own 5 cells: from turn 12 on
# every listed cell is inside it and nothing outside the disc is ever touched.
# An earlier revision here iterated the whole 5-cell radius (81 cells); the
# disc is the engine's. The duplicated three step TWICE a turn, exactly as the
# spell's do.
const PREPARE_RINGS := 3

# Where the effect stands inside its own cell, in units. DECODED 2026-10-21
# (reincarnation-site.md "Who orders the rite"): the level-start pass
# (FUN_00419810 + FUN_00419880, 0x42b436) sets the site to the shaman's own
# cell centre (`(x & 0xfe00) + 0x100`, both axes) and sends order 18 there; its
# handler creates PREPARE at that unsnapped target (0x433d40). So the cell
# CENTRE is the engine's value, not an estimate. It moves only WHEN a listed
# cell enters the radius - never WHICH cells are listed, because every one of
# the 45 is inside 2560 units of any point in the centre cell.
const CENTRE_OFF := 256

# The site centre `player[+0x911/+0x913]` has exactly two writers in code
# (formats/reincarnation-site.md "Who writes the site centre", DECODED
# 2026-10-24): the level-start FUN_00419810 (the shaman's cell centre, or 0
# when the slot has no shaman — the snap is inside the `if shaman`) and the
# order-18 handler's state-2 entry (0x433e04..0x433e8a: dismantle, then the
# ORDER'S TARGET, z from FUN_004ba600). So a slot below the header's player
# count with no shaman has its site at file cell (0,0).
static func shamanless_slots(homes: Dictionary, player_count: int) -> Array:
	var out := []
	for p in range(clampi(player_count, 0, 4)):
		if not homes.has(p):
			out.append(p)
	return out


# File cell (0,0) in the game frame (World.recenter_shift moved every object).
static func site_of_no_shaman(shift: Vector2i) -> Vector2i:
	return Vector2i(PopWorld.wrapc(shift.x), PopWorld.wrapc(shift.y))
# ORDER 18's SUB 0 VERDICT (FUN_00433a10 case 0, 0x433b57..0x433bea; oracle
# `rite_sub0`, rng_parity.md §3.2). At her point (fx, fy) relative to the site
# centre cmd+6/+8: arrived is |d| < 0x78 on BOTH axes, each folded the
# engine's way (`> 0x7fff -> 0xffff - d`, 0x433b7f), and only once the human's
# start delay [0x6841ec] has run out (always 0 for a computer player, and
# [0x5aa5dc] = 0 on the retail data). Arrived with reincarnation off
# (player+0x93f & 1) the order ends at once (0x434046); arrived otherwise she
# goes to sub 1, the cast; else she walks on. Returns SUB0_WALK / SUB0_CAST /
# SUB0_END. The first think rolls her walking speed FUN_004d4f40 BEFORE this,
# whatever the verdict.
const SUB0_ARRIVE := 0x78
const SUB0_WALK := 0
const SUB0_CAST := 1
const SUB0_END := 2


static func sub0_verdict(fx: int, fy: int, reinc_off: bool, delay := 0) -> int:
	var ax := absi(fx)
	var ay := absi(fy)
	if ax > 0x7fff:
		ax = 0xffff - ax
	if ay > 0x7fff:
		ay = 0xffff - ay
	if ax >= SUB0_ARRIVE or ay >= SUB0_ARRIVE or delay != 0:
		return SUB0_WALK
	return SUB0_END if reinc_off else SUB0_CAST


const STONE_INTERVAL := 2     # one stone fired every 2nd turn
const RISE_TURNS := 16         # scenery state 6: +16/turn against a 256 sink

# =============================================================================
# THE RITE'S SOUNDS — DECODED 2026-10-15 (D3DPopTB.exe). EVERY sound goes
# through FUN_0048a050(thing, event, flags) (the only caller of the instance
# allocator 0x48abb0), so the rite's complete sound list is the set of its
# routines that call it — enumerated with tools/popcalls.py on 0x48a050:
#
#   158 "sitespel"  FUN_0050c780 @0x50c7ef — PREPARE_RS_LAND's CREATE, i.e. the
#                   first think of the order-18 handler's state 2, on the turn
#                   AFTER its 12-turn cast countdown reaches zero (CAST_TURNS
#                   turns after the cast began). Played AT the effect (the
#                   circle's centre). Once: a second create finds the player's
#                   +0x93d bit 0 set and destroys itself silently (0x50c809).
#   159 "rokrise"   0x4a7f1f — scenery state 6's FIRST think (the stone rising
#       x3          out of the ground, entered from the shot's arrival: 0x4bb290
#                   -> effect 7 create 0x50c690 -> scenery 5/12). Gate:
#                   `inc [0x98e7e4]; test [0x98e7e4], 1; je skip` — a
#                   PROCESS-GLOBAL counter (.bss, so 0 at start, never reset)
#                   that counts every state-6 entry, so the 1st, 3rd, 5th, 7th
#                   stone to ARRIVE play it and the 2nd, 4th, 6th, 8th do not.
#                   (Eight stones per rite keeps the parity.) Played AT the
#                   stone. Variant: sample = first + rand % 3 (0x48a398), the
#                   sound RNG, uniform; volume 96, pitch spread +-10%.
#   5   "convert"   FUN_004d7fd0 @0x4d806f — once per wild man converted, AT
#                   him, whether the Convert Wild spell or this rite calls it.
#
# NOT sounded, each checked: the order-18 handler (0x433a10..0x434080, no
# call), its anim set FUN_004d4040, the stone's SHOT (create_thing(8,1) direct,
# so create_shot's Blast-only event 161 at 0x4c23c2 never runs), the shot's
# arrival 0x4bb290, the creates of effects 5/7/9/51/58/60/61, and the thinks
# of 5/51/58/60/61 (models 6/42/45/47/48 — none is among the 16 think cases of
# dispatcher 0x50a750 that reach a play call at call depth 3: {7,14,15,16,19..
# 24,33,35,44,60,71,76}), nor FUN_0050c840 itself apart from the conversion it
# calls. (Effect 9's smoke particles take their models from the caller's
# argument block and were not traced one by one.) The
# shaman has NO cast voice here: SHAM_FLATTEN (131) and its siblings are
# raised from the SPELL cast path (0x489c.. switch), which order 18 never
# enters. 174 (also "sitespel") belongs to Flatten the SPELL's effect
# (0x5126ee). The respawn rite's bit-2 arm (an enemy standing in the site,
# 0x50ca23..0x50caa4: stunned, then FUN_004da080 for half his life) raises
# event 34 only by killing a GHOST: the death's destroy plays it (0x4d4c0f,
# Main._person_died -> _ghost_vanish), which ours reaches through
# people.damage like any death. Not the level start.
const SND_PREPARE := 158       # sitespel, at the circle's centre
const SND_STONE_RISE := 159    # rokrise x3, at the stone
const SND_CONVERT := 5         # convert, at the wild man

# Does the stone whose state-6 entry makes the counter `entries_so_far + 1`
# sound? `entries_so_far` is [0x98e7e4] BEFORE this stone's increment.
static func stone_rise_event(entries_so_far: int) -> int:
	return SND_STONE_RISE if ((entries_so_far + 1) & 1) == 1 else 0


# The rite's sound timeline as (cast_clock, event) pairs, for a rite whose
# eight stones arrive on `arrival_clocks` (turns after the cast began, in
# ARRIVAL order) with the global counter at `counter0`. Wild-man conversions
# (event 5) are the scan's and are listed by the caller.
static func sound_timeline(arrival_clocks: Array, counter0: int = 0) -> Array:
	# 158 is FUN_0050c780's, the create of effect 8 on state 2's entry think,
	# the turn after the cast's last (0x433cf0..0x433d58).
	var out: Array = [[CAST_TURNS + 1, SND_PREPARE]]
	var n := counter0
	for t in arrival_clocks:
		var ev := stone_rise_event(n)
		n += 1
		if ev != 0:
			out.append([int(t), ev])
	return out

# The PREPARE_RS_LAND sparkle ring: 32 chained SPARKLE things spaced 64/2048
# of a turn apart (32 * 64 = 2048 — the chain closes the circle exactly).
# Each think the whole ring advances +91/2048 of a turn, so it visibly
# rotates, and every sparkle is re-seated at the CURRENT ring radius, which
# grows with the flatten but caps at 0x800 = 4.0 cells — one cell inside the
# 5.0-cell flatten cap.
const SPARKLE_COUNT := 32
const SPARKLE_SPACING := 64    # angle step between chained sparkles, /2048
const SPARKLE_ADVANCE := 91    # ring rotation per think, /2048 of a turn
const ANGLE_UNITS := 2048      # engine angle units per full turn
const RING_CAP := 0x800        # sparkle ring radius cap: 2048 units = 4 cells


# A stone's facing angle in FILE units (2048 to a turn) — the engine's own
# bearing convention (x += sin a, y += cos a), the SAME angle scenery stores and
# `_place_building_node` consumes. Facing is DERIVED, not stored: the engine
# computes `atan_engine(dx, -dy) & 0x7ff` of (pillar - centre) at
# 0x4a7e0e..0x4a7e6a (`call 0x586074` = EnginePhysics.bearing), so
# (0,+3) -> 0, (+3,0) -> 512, (0,-3) -> 1024 (docs/formats/models.md "Model
# orientation"). levl2072's shipped ring carries exactly these values. The old
# `atan2 - PI` form was a half-turn off, cancelled by a scenery +1024 in Main
# that the engine does not have (both gone 2026-10-20).
static func stone_angle_for(off: Vector2i) -> int:
	return EnginePhysics.bearing(off.x, off.y)


# Where slot i's stone stands, wrapped.
static func stone_cell(cx: int, cy: int, slot: int) -> Vector2i:
	var off := OFFSETS[slot]
	return Vector2i(PopWorld.wrapc(cx + off.x), PopWorld.wrapc(cy + off.y))


# The flatten's fixed target altitude, `FUN_0044fcb0` + `FUN_0044eb40` + 10
# then `FUN_004ba600` (callers 0x41c2a1 and 0x433cd7). The engine passes the
# corners 2c-5 and 2c+5 in half-cell BYTES; the box routine masks both to even
# (2c-6, 2c+4), and its width is 10 BYTES, which the summing loop (one cell per
# 2 bytes) then reads as 10 CELLS. So the window is the 10x10 block c-3..c+6 on
# each axis, wrapping on the torus, with one TRUNCATING integer divide by 100.
# +10 goes on BEFORE the 64-lattice rounding (ties down, clamped 64..1024).
# Computed ONCE when the PREPARE_RS_LAND effect spawns, from the terrain as it
# stands.
static func flatten_mean(w: PopWorld, cx: int, cy: int) -> int:
	var sum := 0
	for dy in range(-3, 7):
		for dx in range(-3, 7):
			sum += w.get_alt(cx + dx, cy + dy)
	# idiv truncates toward zero (GDScript's int division does too).
	@warning_ignore("integer_division")
	return sum / 100


static func flatten_target(w: PopWorld, cx: int, cy: int) -> int:
	return EnginePhysics.round64_pad(flatten_mean(w, cx, cy) + 10)


# WHAT THE PREPARE EFFECT ACTUALLY FLATTENS TO (DECODED 2026-11-14,
# rng_parity.md §3.4). Order 18 creates effect 8 at the site centre with z =
# flatten_target (0x433d1e..0x433d40, kept in player+0xa0b before rounding);
# the effects' common create FUN_0050bcd0 then RAISES z to the ground under the
# point when it is below it (0x50bcec..0x50bcff), and only then does effect 8's
# own create round THAT z (FUN_004ba600 at 0x50c7d4) into its flatten target and
# the site's +0x915. So a site whose centre stands above the 10x10 mean is
# flattened to its own height, rounded: level 1's blue site (centre 101, mean
# 45) goes to 128, not 64. Measured in the whole game run in Unicorn (the
# ground there reads 128 from turn 20); ours flattened it to 64, which also put
# every stone shot's destination 64 units low and landed one a turn late.
static func prepare_target(w: PopWorld, cx: int, cy: int) -> int:
	var z := flatten_target(w, cx, cy)
	var g := EnginePhysics.ground_at(w, (PopWorld.wrapc(cx) << 9) + CENTRE_OFF,
		(PopWorld.wrapc(cy) << 9) + CENTRE_OFF)
	return EnginePhysics.round64_pad(maxi(z, g))


# The flatten radius on a given 1-based turn of the prepare effect: grows
# FLATTEN_GROW units/turn and caps at FLATTEN_CAP (5 cells) on turn 16, while
# the effect itself lives PREPARE_TURNS turns.
static func flatten_radius_units(turn: int) -> int:
	return mini(turn * FLATTEN_GROW, FLATTEN_CAP)


# The sparkle ring's radius on the same 1-based turn: same 160 units/turn
# growth as the flatten, lower cap (4 cells inside the flatten's 5) — and ONE
# STEP AHEAD of it. The think scans with +0x72 as it stands, then grows both
# radii (0x50cb58), and only THEN moves the sparkles to +0x74 (0x50cc09): so
# the first drawn ring is already 320 units out while the flatten's first
# scan is 160. (Was `turn * 160`, which drew every turn's ring one step short.)
static func ring_radius_units(turn: int) -> int:
	return mini((turn + 1) * FLATTEN_GROW, RING_CAP)


# Where chained sparkle i stands after prepare think `turn` (1-based), as a
# FRACTIONAL grid coordinate (unwrapped — cell_pos_f and get_alt wrap for
# themselves). DECODED 2026-10-24, FUN_0050c840: the first think creates the 32
# heads AT the effect (0x50c8a9..0x50c933, `+0x57 = 64 k`), and every think
# (that first one included) then, per head, drops its trail copy where the head
# stands NOW, does `+0x57 += 0x5b` and puts the head at
# FUN_004e6a70(centre, +0x57, +0x74):
#
#     x += (sin[a] * r) sar 16,   y += (cos[a] * r) sar 16     (0x4e6a87..0x4e6ab1)
#
# — the engine's own polar (x on SIN). So increasing angle runs +y -> +x, the
# OPPOSITE sense to the stone sequence (which walks its table in reverse,
# i.e. decreasing angle). `turn` 0 is the creation position: the centre.
static func sparkle_pos(cx: int, cy: int, i: int, turn: int) -> Vector2:
	if turn <= 0:
		return Vector2(float(cx), float(cy))
	var ang := (turn * SPARKLE_ADVANCE + i * SPARKLE_SPACING) & 0x7ff
	var r := ring_radius_units(turn)
	var dx := (EnginePhysics.sin16(ang) * r) >> 16
	var dy := (EnginePhysics.cos16(ang) * r) >> 16
	return Vector2(float(cx) + float(dx) / float(UNITS_PER_CELL),
		float(cy) + float(dy) / float(UNITS_PER_CELL))


# Where head i's TRAIL copy (SMALL_SPARKLE, effect 61) is dropped on think
# `turn`: the head's position before that think moves it (0x50cbb8..0x50cbe0 —
# create(7, 0x3d) at `head+0x3d`, copying +0x41, +0x57, and +0x5f = 0x30, a
# speed the copy's state 0x30 never reads). One copy per head per think; on the
# first think all 32 stand at the centre.
static func trail_pos(cx: int, cy: int, i: int, turn: int) -> Vector2:
	return sparkle_pos(cx, cy, i, turn - 1)


# A trail copy's life, DECODED (create 0x50a1df: state 0x30, anim 0x2e base
# 0x50e, `+0x6c = 6`; think 0x50abdb: `--+0x6c`, delete at <= 0). Created
# during the PREPARE think it first thinks NEXT turn (turn_order.md §1 rule
# 3): it is drawn on 6 turns and deleted by its 6th think.
const TRAIL_LIFE := 6


# The think's cell list, FUN_0049c7a0: every result of the ring walker over
# rings 0..PREPARE_RINGS, in walk order, duplicates and all (see the header).
static func prepare_cells() -> Array:
	return Idle.walk(0, PREPARE_RINGS, 0)


# FUN_00450450: squared distance in units from the effect (at CENTRE_OFF inside
# cell (cx, cy)) to listed cell (cx+dx, cy+dy)'s CORNER — the point
# FUN_0049c7a0 hands back is `(byte & 0xfe) << 8`, a whole-cell multiple of 512.
static func corner_dist2(off: Vector2i) -> int:
	var ux := off.x * UNITS_PER_CELL - CENTRE_OFF
	var uy := off.y * UNITS_PER_CELL - CENTRE_OFF
	return ux * ux + uy * uy


# Is listed offset `off` inside the scan on a turn whose radius is
# radius_units? `cmp eax, [r2] ; jg skip` at 0x50c9c6 — on the rim is IN.
static func in_scan(off: Vector2i, radius_units: int) -> bool:
	return corner_dist2(off) <= radius_units * radius_units


# One turn of the converging morph: every LISTED cell whose corner is within
# radius_units of the effect moves FLATTEN_STEP alt-units toward the target
# (FUN_0044fde0(cell, target, 0x80, 1)); a cell listed twice moves twice. All
# writes go through set_alt — the caller marks dirty chunks and reseats
# standing things, exactly as for any other terrain edit. Returns true if any
# cell moved, so callers (and tests) can see convergence.
static func flatten_turn(w: PopWorld, cx: int, cy: int, radius_units: int,
		target: int) -> bool:
	var moved := false
	for o in prepare_cells():
		var off: Vector2i = o
		if not in_scan(off, radius_units):
			continue
		var a := w.get_alt(cx + off.x, cy + off.y)
		if a == target:
			continue
		var step := clampi(target - a, -FLATTEN_STEP, FLATTEN_STEP)
		w.set_alt(cx + off.x, cy + off.y, a + step)
		moved = true
	return moved


# =============================================================================
# "WILDS INSIDE CONVERT" — the same scan's person arm (0x50caa9..0x50cada)
# =============================================================================
#
# A thing on a scanned cell is converted when it is a PERSON (+0x2a == 1),
# belongs to NOBODY (+0x2f == -1), is a WILD MAN (+0x2b == 1), and the effect
# carries bit 1 of +0x76. Nothing else is asked: no population cap, no once-
# per-eight-turns scan, no nearest-only — Convert Wild's spell (effect 73,
# sim/PersonSpells.gd) has all three, the rite has none of them. Every wild
# man on every listed cell inside the radius goes on the turn the radius
# reaches his cell, and one who walks in later goes on the turn he arrives,
# for as long as the effect lives.
#
# Bit 1 is set by exactly two callers, both found with tools/popcalls.py on
# FUN_0050c820: the order-18 rite (0x433d58, this one) and FUN_0041c520's
# instant build (0x41c58d). The shaman's RESPAWN at her site creates the same
# effect with bit 2 instead (FUN_0050c830 at 0x502d51), so a reincarnating
# shaman converts nobody.
#
# Each conversion is the same routine Convert Wild's spell calls,
# FUN_004d7fd0 — a BRAVE of the effect's owner replaces the wild man
# (PersonSpells.convert_wild) — and the routine makes its own effect 58,
# owner 0xff, whose +0x72 is set to the new brave so it FOLLOWS him
# (0x4d807b; think 0x5138d4). Then the rite makes a SECOND effect 58 itself,
# owner = the rite's, at the wild man's spot (0x50cad2). Both draw the same
# one-shot starburst (render/EffectSprites.gd CONVERT_BURST_*).
#
# Events: {"kind": "convert", "person": brave, "was": wild, "gx", "gy",
# "rite": true} — Main's convert handler draws 0x4d7fd0's half (the sound and
# the following burst) for the spell and the rite alike, and "rite" asks for
# the second burst.
static func convert_turn(people, cx: int, cy: int, radius_units: int,
		owner: int) -> Array:
	var events: Array = []
	if people == null:
		return events
	for o in prepare_cells():
		var off: Vector2i = o
		if not in_scan(off, radius_units):
			continue
		for p in people.at_cell(cx + off.x, cy + off.y):
			if not is_convertible(p):
				continue
			var made: Dictionary = PersonSpells.convert_wild(people, p, owner, "rite")
			events.append({"kind": "convert", "person": made, "was": p,
				"gx": int(made["gx"]), "gy": int(made["gy"]), "rite": true})
	return events


# The three tests at 0x50ca04 / 0x50ca29 / 0x50caa9 — and no state test: a
# wild man mid-way through dying is still a type-1 owner-0xff subtype-1 thing,
# and converts. `dead` here is our REMOVED flag (People.remove), which also
# takes him off the cell index, so it never fires from at_cell(); it is only a
# guard for a caller handing in a stale record.
static func is_convertible(p: Dictionary) -> bool:
	return int(p.get("owner", -2)) == Person.OWNER_NONE \
		and int(p.get("subtype", -1)) == Person.M_PERSON_WILD \
		and not bool(p.get("dead", false))


# =============================================================================
# THE WHOLE THINK, AS ONE EFFECT — FUN_0050c840 per turn, both callers
# =============================================================================
#
# Effect 8 has two creators, and both run THIS think (docs/formats/
# reincarnation-site.md "The respawn rite"):
#   * the order-18 rite at level start (0x433d40), bit 1 of +0x76 (convert
#     wilds, FUN_0050c820 at 0x433d58);
#   * the soul of a dead shaman, five turns before she comes back
#     (0x502d44, FUN_0050c830 at 0x502d51), bit 2 (hurt enemies), at the
#     player's site +0x911 — whose altitude +0x915 is the round64'd flatten
#     target the LAST create stored (0x50c7e0). So a respawn re-flattens the
#     site to the altitude it was built at, burns what grew on it, and knocks
#     down every enemy standing in it.
#
# The create (FUN_0050c780) refuses a second effect while the player's
# +0x93d bit 0 is set (0x50c7a6 -> destroy, silently); the think clears it
# when it destroys itself. Main owns that bit (one live effect per owner).
#
# Per listed cell whose corner is inside +0x72 (0x50c9c6), in walk order:
#   1. the flatten step, FUN_0044fde0(cell, +0x41, 0x80, 1)    0x50c9dc
#   2. every thing on the cell (0x50c9ef .. 0x50cb37):
#      PERSON, owner -1, subtype 1, bit 1     -> convert (0x50caa9)
#      PERSON, owner != -1, bit 2, owner != the effect's, subtype 2..6 (NOT the
#        shaman, NOT the angel), state != 0x1a (0x50ca2e..0x50ca5d):
#          unless +0x0e & 0x10: +0x7d = state, state = 0x1a through the
#          leave/enter pair FUN_004ed6f0 / FUN_004ed640 (0x50ca6a..0x50ca7a;
#          FUN_004ed640 dispatches a person to the enter prologue 0x4d2740)
#          FUN_004da080(p, effect owner, TYPE[sub].LIFE >> 1, 0)  0x50ca9f
#          - half the type's LIFE (dword [0x5a7070 + 50*sub], `shr eax, 1`,
#          the same field the area-death think reads at 0x4d9113), the
#          shield honoured (last argument 0), the kill credited to the rite's
#          owner. No alliance test: an ally is "another tribe" here.
#      SCENERY (type 5) whose row flags (0x5a79c4 + 24*sub) lack 0x200
#          (0x50caeb): the turn's "obstacle seen" byte [esp+0x11] = 1; and if
#          not burning (+0x90 & 4) and the row has 0x20, effect 5
#          (BURN_CELL_OBSTACLES) at the cell's corner (0x50cb0f).
#          Rows WITH 0x200: fire 10, the site's own pillar 12, rock 13. Every
#          other scenery type counts as seen - trees, stumps (17), wood piles,
#          stone heads, portals, bridges.
#      EFFECT subtype 0x12 (a swamp): destroyed (0x50cb20).
# then: k < 16 grows both radii by 0xa0 (0x50cb52), clamps 0..0xa00 /
# 0..0x800; the sparkles step; `++k` (a BYTE, 0x50cc60) and if k > 20 the
# sparkles are destroyed and, ONLY IF NOTHING WAS SEEN this turn, the bit is
# cleared and the effect destroys itself (0x50cc9c..0x50ccb5).
#
# So a tree (or a stump, a pile, a head) anywhere in the disc keeps the effect
# alive, flattening, converting or knocking down, every turn — and the
# order-18 handler's state 2 waits for the effect to die before the stones
# (0x433da4..0x433dcb), so the stones wait too. A burning tree falls below
# 100 wood on its 76th burn turn (sim/SceneryFire.gd) - and FUN_004a79f0 then
# leaves a DORMANT STUMP, scenery 0x11 (create(5, 0x11) at 0x4a7af3), on the
# same cell. The stump's row (0x410000) lacks 0x200, so it is seen too, and
# keeps the effect alive for its whole TREEn_DORMANT_TIME (4000 turns) until it
# regrows - outside the disc, since the regrow spot refuses cell bit 0x10000.
# So a tree in the disc holds the stones back by ~4080 turns, not ~78. A head
# never burns: the effect would live for ever. No shipped CAMPAIGN level puts
# scenery in player 0's disc (all 25 checked with tools/dump_objects.py); the
# multiplayer map levl3 does (two trees beside the shaman); and it is the
# RESPAWN that meets trees, stumps and wood piles in ordinary play.
#
# The byte k wraps at 256, and k == 0 runs the setup arm again (0x50c87b):
# radii back to 0xa0, 32 new sparkles. Kept.
#
# DEPARTURES, named: the swamp arm (Main's swamps are not on the people
# cell index; the flatten under them is the effect's either way); effect 5 is
# lit in the same pass rather than created to think a turn later.
const PREPARE_GROW_TURNS := 16        # `cmp byte [edi+0x2d], 0x10 ; jae` 0x50cb52
# A trail copy's life (7/61: its think counts +0x6c down from 6 and deletes
# itself, 0x4ef50c) - pool bookkeeping only, the drawn trail is Main's.
const SPARKLE_TRAIL_LIFE := 6
const PREPARE_LAST_K := 0x14          # `cmp al, 0x14 ; jbe` 0x50cc65
const PREPARE_RADIUS_CAP := 0xa00     # 0x50cb71
const BIT_CONVERT_WILDS := 1          # FUN_0050c820
const BIT_HURT_ENEMIES := 2           # FUN_0050c830
const STATE_WAIT_TURNS := 10          # order 18 state 2: +0x70 = 10 (0x433d8a)


# `pool` (sim/ThingPool.gd, audit E5): the effect's own record (7/8, created by
# the rite order at 0x433d40) and, in prepare_think, its 32 ring heads (7/60,
# 0x50c8b5, first think), the 32 trail copies a think (7/61, 0x50cbc4, six
# thinks each) and the deletes at 0x50cc84 (heads) / 0x50ccba (itself).
static func prepare_new(cx: int, cy: int, owner: int, alt: int, bits: int,
		pool = null) -> Dictionary:
	var e := {"cx": cx, "cy": cy, "owner": owner, "alt": alt, "bits": bits,
		"k": 0, "r72": 0, "r74": 0, "done": false, "seen": false}
	if pool != null:
		e["pool"] = pool.alloc(7, 8)
		e["heads"] = []
	return e


# The bit-2 person arm's test (0x50ca23..0x50ca5d), without the action.
static func is_rite_enemy(p: Dictionary, owner: int) -> bool:
	var o := int(p.get("owner", Person.OWNER_NONE))
	if o == Person.OWNER_NONE or o == owner or bool(p.get("dead", false)):
		return false
	var st := int(p.get("subtype", 0))
	if st < Person.M_PERSON_BRAVE or st > Person.M_PERSON_SUPER_WARRIOR:
		return false
	return int(p.get("state", 0)) != Person.STATE_STUNNED


# One think. `scenery` is Callable(cell: Vector2i) -> bool: does the cell
# hold a scenery thing whose row lacks 0x200 — and, for each one that is
# burnable (row 0x20) and not burning, light it (effect 5). Unset: no
# scenery. Returns the turn's events (the same "convert" records convert_turn
# makes, plus {"kind": "rite_stun", "person", "damage"}); `e.done` turns true
# on the think that destroys the effect.
static func prepare_think(e: Dictionary, w: PopWorld, people,
		scenery: Callable = Callable(), pool = null) -> Array:
	var events: Array = []
	if bool(e.get("done", false)):
		return events
	if pool != null:
		pool.think(int(e.get("pool", -1)))
	if pool != null and int(e["k"]) == 0 and e.has("heads") and (e["heads"] as Array).is_empty():
		for _i in SPARKLE_COUNT:
			(e["heads"] as Array).append(pool.alloc(7, 0x3c))
	var cx := int(e["cx"])
	var cy := int(e["cy"])
	var owner := int(e["owner"])
	var bits := int(e["bits"])
	var alt := int(e["alt"])
	if int(e["k"]) == 0:
		e["r72"] = FLATTEN_GROW
		e["r74"] = FLATTEN_GROW
	var r: int = int(e["r72"])
	var seen := false
	for o in prepare_cells():
		var off: Vector2i = o
		if not in_scan(off, r):
			continue
		var gx := PopWorld.wrapc(cx + off.x)
		var gy := PopWorld.wrapc(cy + off.y)
		if w != null:
			var a := w.get_alt(gx, gy)
			if a != alt:
				w.set_alt(gx, gy, a + clampi(alt - a, -FLATTEN_STEP, FLATTEN_STEP))
				# FUN_0044fde0's tail (0x44fe2b..0x44fe6c): a cell that moved,
				# with its last argument 1, raises FUN_0044f2f0(1, cell, 1, -1)
				# - "your ground moved" on everything in the 3x3 round it. A
				# person takes it as the +0x0c & 4 pulse, which skips a standing
				# follower's turn while he is near his slot (Idle._stand_turn).
				if people != null and people.has_method("notify"):
					people.notify(1, gx, gy, 1)        # People.AREA_GROUND_MOVED
		if people != null:
			# The cell's thing list from its head (0x50c9ef..0x50cb37): newest
			# arrival first (FUN_004ee470 head-pushes), which is the order the
			# conversions make their braves in.
			var here: Array = people.at_cell(gx, gy)
			here.sort_custom(func(a, b): return int(a.get("link", 0)) > int(b.get("link", 0)))
			for p in here:
				if (bits & BIT_CONVERT_WILDS) != 0 and is_convertible(p):
					var made: Dictionary = PersonSpells.convert_wild(people, p, owner, "rite")
					if pool != null:                 # the scan's own 7/58 (0x50cad2)
						pool.kill_after(pool.alloc(7, PersonSpells.CONVERT_SPARKLE),
							PersonSpells.CONVERT_SPARKLE_LIFE)
					events.append({"kind": "convert", "person": made, "was": p,
						"gx": int(made["gx"]), "gy": int(made["gy"]), "rite": true})
				elif (bits & BIT_HURT_ENEMIES) != 0 and is_rite_enemy(p, owner):
					if (int(p.get("flags", 0)) & Person.FLAG_LOCKED) == 0:
						people.set_state(p, Person.STATE_STUNNED)
					var life: int = int(people.type_rec(int(p["subtype"]))["life"])
					var d: int = people.damage(p, life >> 1, owner, false)
					events.append({"kind": "rite_stun", "person": p, "damage": d,
						"gx": gx, "gy": gy})
		if scenery.is_valid() and bool(scenery.call(Vector2i(gx, gy))):
			seen = true
	var k := int(e["k"])
	if pool != null and e.has("heads") and not (e["heads"] as Array).is_empty():
		for _i in SPARKLE_COUNT:
			pool.kill_after(pool.alloc(7, 0x3d), SPARKLE_TRAIL_LIFE)
	if k < PREPARE_GROW_TURNS:
		e["r72"] = int(e["r72"]) + FLATTEN_GROW
		e["r74"] = int(e["r74"]) + FLATTEN_GROW
	e["r72"] = clampi(int(e["r72"]), 0, PREPARE_RADIUS_CAP)
	e["r74"] = clampi(int(e["r74"]), 0, RING_CAP)
	k = (k + 1) & 0xff
	e["k"] = k
	e["seen"] = seen
	if pool != null and k > PREPARE_LAST_K and e.has("heads"):
		for h in e["heads"]:
			pool.kill(int(h))
		e["heads"] = []
	if k > PREPARE_LAST_K and not seen:
		e["done"] = true
		if pool != null:
			pool.kill(int(e.get("pool", -1)))
	return events
