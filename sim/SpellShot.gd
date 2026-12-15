extends RefCounted
#
# >>> DOCUMENTED IN docs/engine/spell-shot.md <<<
# The whole chain below — the cast, the six-turn lead, create_shot, the two
# shot subtypes, the arrival instruction by instruction, the coordinate frames
# and Lightning's two strike points — was migrated there on 2026-08-18, address
# for address. The doc is the home for it now; this header is kept so the
# constants have their reasons beside them.
#
# The travelling shot — engine thing TYPE 8 — decoded from D3DPopTB.exe,
# 2026-08-03. This is the missing mechanism behind "the blast appears straight
# away and there is no projectile": a cast does NOT raise its effects. It
# raises a SHOT, and the shot's death is what raises them.
#
# --- THE CHAIN, ADDRESS BY ADDRESS -------------------------------------------
#
# A spell is thing type 11. Create dispatcher `0x4ed580` case 11 -> `0x4c14c0`,
# which for spell ids 1..21 runs `0x4c1b80`; per-turn dispatcher `0x4ed700`
# case 11 -> `0x4c1940`, whose byte table at `0x4c1b18` sends spells 1..21 to
# `0x4c1d10` (and 81..90 to a second think at `0x4c23e0`, the same shape).
#
#   0x4c1b80  THE CAST. Copies the spell thing's own position into its target
#             field (+0x6c), raises the cast sound on the shaman (event
#             `spell_id + 0x74` for the local player, `+0x8a` otherwise),
#             saves `[shaman+0x2c]` into `[shaman+0x7d]` and sets
#             `[shaman+0x2c] = 0x16` — the cast pose — turns her to the target
#             (atan2 -> `[shaman+0x5d]` / `[shaman+0x26]`), and sets the
#             spell's STATE `[spell+0x2d] = 3`.
#
#   0x4c1d10  the per-turn think; state table at `0x4c20ec`:
#             {0: 0x4c1de7, 1: 0x4c1e27, 2: 0x4c1ea0, 3: 0x4c2066, 4: 0x4c20cd}
#
#   0x4c2066  STATE 3 — THE LEAD. On the first turn it writes
#             `word [spell+0x68] = 6` and clears the entry flag; every turn
#             after that it decrements and returns while the count is > 0.
#             At zero it calls create_shot with the shot subtype from the
#             spell record's `+0x27`, source = THE SHAMAN'S position,
#             destination = the spell's target, and then nudges her
#             `[shaman+0x41] += 0x30`.  ==> LAUNCH_DELAY_TURNS = 6, DECODED.
#             (State 0, `0x4c1de7`, is the no-shaman path: it uses `+0x26`
#             and a source position from `FUN_004bb230(owner)`.)
#
#   0x4c21e0  create_shot(spell, subtype, owner, src, dst, target_idx, shooter).
#             Spawns `FUN_004ed8a0(8, subtype, owner, src)`; writes
#             `shot[+0x70..0x75] = *src` (the START), `shot[+0x76..0x7b] = *dst`
#             (the DESTINATION), `shot[+0x74] += 0x60 + shooter[+0x1c]`
#             (a person's `+0x1c` is -32, written at `0x4a6df0`, so the muzzle
#             sits 64 units above her feet); remembers the target thing in
#             `shot[+0x98]` and sets `shot[+0x6e] |= 4` — home on it — when the
#             spell record's `+0x1b & 0x40`; stores the shot's index in
#             `spell[+0x68]`; sets the spell's STATE to 2; and raises sound
#             event 0xa1 = 161 when the subtype is 4 (Blast's launch whoosh).
#
#   0x4c1ea0  STATE 2 — THE IMPACT. Every turn it checks whether the shot in
#             `spell[+0x68]` is still alive and does nothing if it is. Once the
#             shot is GONE it spawns one type-7 effect thing per non-zero id in
#             the spell record's `+0x28..+0x2c` at the target, then destroys
#             the spell thing. THIS is where the explosion comes from.
#
# The spell record is 62 bytes at `0x5a80d0 + 62*id`. Blast is id 2: its shot
# subtypes `+0x26/+0x27` are **4 and 4** and its effect ids `+0x28..+0x2c` are
# {5, 3, 78, 38}. Lightning is id 3: subtypes **2 and 1**, effects {17}. (An
# earlier note in this project had Blast's subtypes as "2 and 1" — those are
# Lightning's; every spell but Blast carries 2/1.)
#
# --- THE SHOT ITSELF ---------------------------------------------------------
#
# Shot create dispatcher `0x4bab10` switches on the SUBTYPE `[+0x2b]` (8 cases,
# table `0x4bada8`); the per-turn `0x4bae30` switches on the MODEL `[+0x2c]`
# the create assigned (7 cases, table `0x4baed8`); the destroy handler
# `0x4bae20` is a bare `ret`.
#
#   subtype 4 (BLAST)  -> create 0x4bb350, model 4, per-turn 0x4bb440
#       `FUN_004ee700(shot+0x33, anim 0x28, sprite 0x460)` then
#       `add word [shot+0x33], 3` -> sprite 1123; `[+0x5f] = 1000` units per
#       turn; `[+0x6a] = 4` trail elements; `[+0x6c] = 0x50 = 80` units of
#       spacing between them; `[+0x6e] |= 1` (smoke).
#       Per-turn phase 0 seeds four type-7 subtype-10 effects whose sprite
#       bases it overwrites with `0x464 + i` = 1124..1127, lifetime 0xffff and
#       `[+0x35] |= 2` (frozen sprite). Phase 1 steps toward the destination
#       and hangs trail element i at `(i+1)*80` units behind.
#
#       THE ARRIVAL, instruction by instruction (0x4bb578..0x4bba19), because
#       reading it loosely is what made our fireball die in mid-air:
#         0x4bb578  the per-axis box, |dest - pos| < 0x408 on x, z, y;
#         0x4bb5c1  then `FUN_00450520(dest, pos)`, the true 3D distance,
#                   against the step in `[esp+0x20]` (= 1000). Both must pass.
#         0x4bb5d4  on arrival the REMAINING distance replaces the step, the
#                   "arrived this turn" flag is set and `[shot+0x2d]` (the
#                   phase) is incremented to 2 — the shot is NOT killed.
#         0x4bb5e1  `jne 0x4bb6be` SKIPS the angle/step arithmetic entirely
#         0x4bb6be  ...and copies the DESTINATION straight into the position
#                   buffer, which 0x4ee580 then moves the thing to. So the
#                   head's last position is the destination EXACTLY, never
#                   wherever the previous step happened to leave it.
#         0x4bb70f  the arrived flag routes to 0x4bb96a, which kills the four
#                   trail elements and the smoke (0x4ef180) but leaves the
#                   head alone; it returns without destroying the shot.
#         0x4bb615  phase 2, the NEXT turn, raises the destroy flag, and
#         0x4bba09  `FUN_004edcf0(shot)` finally destroys it.
#       So a landed fireball SITS ON THE TARGET for one whole game turn with
#       its tail gone, and only then does the spell's state 2 see it missing
#       and raise the explosion. LINGER_TURNS below is that turn.
#
#   subtype 1 (LIGHTNING) -> create 0x4bab30, model 1, per-turn 0x4baf00
#       No sprite at all: `[+0x5f] = 0x578 = 1400`, `[+0x6a] = 20`, and the
#       per-turn's first pass sets `[+0x6c] = 1400/20 = 70`. It then runs 20
#       sub-steps in ONE game turn, spawning a type-7 subtype-4 spark at each
#       (jittered by `8 - (rng & 15)` on x and y), and arrives when |delta| <
#       0x6c = 108 on every axis — at which point it calls the impact and
#       destroys itself in the SAME turn. So the bolt covers 1400 units (2.7
#       cells) a turn and its visible body is the string of sparks, not one
#       sprite.
#
# THE ART CONFIRMS THE TRAIL, and it is a prediction the exe never makes:
# hfx0-0 sprites 1120..1123 are 16x16 and 1124/1125/1126/1127 are 14x14, 11x11,
# 9x9 and 5x5 — four shrinking puffs, exactly the four slots the per-turn fills
# in that order. The head is 1123 and it never animates: the stepper at
# `0x4ee7b0` mode 1 only consults the run table at `0x4eea00`, which lists 1123
# as run INTERIOR (handler 7 = no change), so a Blast fireball is one still
# sprite dragging a four-sprite tail.
#
# --- COORDINATES -------------------------------------------------------------
#
# The engine's world is 128 cells of 512 units = 65536 = 2^16, so its int16
# coordinates ARE our torus: the `if (d >= 0x8000) d -= 0x10000` in every
# delta is the wrap. VERTICALLY THE ENGINE'S z IS THE RAW ALTITUDE, one for one.
# This used to read "256 raw altitude is one cell of height, so one raw step is
# 2 engine units" — an inference from proportions, and wrong. Two witnesses
# (2026-10-04): the level loader copies each u16 of the file's altitude block
# into cell+4 unscaled (`0x484c04..0x484c21`: `mov si,[eax] ; mov [edx-0xc],si`
# with edx stepping 0x10), and the ground sampler FUN_0044e940 returns those
# words interpolated with no scale, which every thing's z is then set to and
# compared against (`T[+0x41] = FUN_0044e940(..)`, the physics' landing test).
# So a decoded vertical offset in engine units — the muzzle lift, Lightning's
# 0x400 cloud — is that many raw altitude steps, and was drawn at half height.
#
# Grid maths only, so the headless tests can pin it — the same split as
# BlastSpell.gd and ReincarnationSite.gd.

const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const ShotFlight = preload("res://sim/ShotFlight.gd")

const UNITS_PER_CELL := 512
const WORLD_UNITS := UNITS_PER_CELL * PopWorld.SIZE   # 65536, and it wraps
const UNITS_PER_ALT := 1                              # z == raw altitude (0x484c04)

# 0x4c2066: `mov word ptr [esi+0x68], 6` on entry to state 3, decremented once
# a turn, the shot launched when it reaches zero.
const LAUNCH_DELAY_TURNS := 6

# 0x4c2240-0x4c2257: the muzzle. `+0x60` on the shooter's own altitude, plus
# the shooter's `+0x1c`, which every person carries as -32 (`0x4a6df0`).
const LAUNCH_LIFT_UNITS := 0x60
const PERSON_Z_UNITS := -32

# Spell record 0x5a80d0 + 62*id, bytes +0x26 (no shaman) and +0x27 (from the
# shaman).
const SUBTYPE_BLAST := 4
const SUBTYPE_BOLT := 1

# --- WHICH SUBTYPE EVERY SPELL THROWS ----------------------------------------
#
# The whole `+0x26`/`+0x27` column of the 62-byte table at `0x5a80d0`, read off
# D3DPopTB.exe on 2026-08-04 rather than sampled: `+0x26` is what the NO-SHAMAN
# state 0 hands create_shot (`(&DAT_005a80f6)[id*62]`, 0x4c1de7) and `+0x27` is
# what the SHAMAN's state 3 hands it (`(&DAT_005a80f7)[id*62]`, 0x4c2093).
#
#   id  spell            26 27      id  spell             26 27
#    1  Burn              2  1      12  Land Bridge        2  1
#    2  Blast             4  4      13  Angel Of Death     2  1
#    3  Lightning         2  1      14  Earthquake         2  1
#    4  Tornado           2  1      15  Flatten            2  1
#    5  Swarm             2  1      16  Volcano            2  1
#    6  Invisibility      2  1      17  Convert            2  1
#    7  Hypnotism         2  1      18  Armageddon         2  1
#    8  Firestorm         2  1      19  Magical Shield     2  1
#    9  Ghost Army        2  1      20  Bloodlust          2  1
#   10  Erosion           2  1      21  Teleport           2  1
#   11  Swamp             2  1
#
# BLAST IS THE ONLY 4 IN THE TABLE. Every other spell in the game — guest
# spells included — throws subtype 1 from a shaman, so the bolt is the DEFAULT
# projectile and the fireball is the one exception. That is the fact behind
# "the projectile I can see on lightning should be on the other spells": it is
# not a family resemblance between two spells, it is twenty spells sharing one
# shot and one of them differing.
#
# And nothing branches on the spell id anywhere between the click and the
# launch. The create dispatcher `0x4c14c0` sends ids 1..21 to the same cast
# `0x4c1b80`; the per-turn byte table at `0x4c1b18` sends the same 21 to the
# same think `0x4c1d10`; state 3 reads the subtype out of the record and calls
# the same `0x4c21e0`. So routing every spell through a shot is not an
# extrapolation from the two we had — it is what the dispatchers do.
const SHOT_SUBTYPE := {
	1: [2, 1], 2: [4, 4], 3: [2, 1], 4: [2, 1], 5: [2, 1], 6: [2, 1],
	7: [2, 1], 8: [2, 1], 9: [2, 1], 10: [2, 1], 11: [2, 1], 12: [2, 1],
	13: [2, 1], 14: [2, 1], 15: [2, 1], 16: [2, 1], 17: [2, 1], 18: [2, 1],
	19: [2, 1], 20: [2, 1], 21: [2, 1],
}


# The subtype a SHAMAN's cast throws (`+0x27`). Unknown ids fall back to the
# bolt, which is what twenty of the twenty-one records carry.
static func shaman_subtype(spell_id: int) -> int:
	if not SHOT_SUBTYPE.has(spell_id):
		return SUBTYPE_BOLT
	return int((SHOT_SUBTYPE[spell_id] as Array)[1])


# ...and the subtype a cast with NO shaman throws (`+0x26`, spell state 0,
# 0x4c1de7, whose whole arm `_queue_spell_shot` builds for a cast under
# SHAMAN_OMNI; the shot's draw bit is NEAR_BUCKET_FAR below).
static func unattended_subtype(spell_id: int) -> int:
	if not SHOT_SUBTYPE.has(spell_id):
		return 2
	return int((SHOT_SUBTYPE[spell_id] as Array)[0])

# --- the no-shaman launch point (DECODED 2026-10-24) -------------------------
# A cast with no shaman (SHAMAN_OMNI after the shaman is destroyed) launches
# subtype `unattended_subtype` from FUN_004bb230(owner): the centre of the half-
# cell word player[+0xa09], at absolute z 0xa80 (oracle launch_point). For the
# human that word is written by the CAST packet's handler (0x43fc54) from the
# packet's low word, which the UI (0x4ac248..0x4ac26a) takes from
# FUN_004bb160 — the VIEW position player[+0x24] moved 0x1c00 units at the view
# bearing player[+0x32] + 0x438 or + 0x3c7 (sound-RNG bit 0), so the shot comes
# from behind the viewer, a little to one side (oracle cast_from_view). The
# spell then has no pose lead: create 0x4c1cbf puts it in state 0, whose
# first think (the same turn: commands run before the main pass) creates the
# shot (0x4c1de7).

# THE NO-SHAMAN SHOT'S DRAW BIT (DECODED 2026-11-23). Spell state 0 (0x4c1de7)
# is the whole no-shaman arm: FUN_004bb230's point, create_shot with the
# record's `+0x26` subtype and NO shaman (last argument 0, where state 3 passes
# her), then `shot[+0x35] |= 0x40` (0x4c1e1e) — which the shaman arm never sets.
# The bolt's per-turn copies that bit onto every trail spark (0x4baf14, `e.+0x35
# |= 0x40`) and the fireball's spray onto every dust puff (0x4bb7d3), and the
# sprite emitter FUN_0046f080 turns it into display-list OPCODE 0x1a in place of
# the walker's class opcode (0x46f1fe..0x46f204). The executor's 0x1a arm
# (0x468a49..0x468ae4) does not use the depth scaler 0x476090 the class-1 arm
# may call: it draws the sprite at its own pixel size, MAGNIFIED as its depth
# bucket falls below 0x690 (`near_px`), capped at 200 px — the shot comes from
# behind the viewer, so its sparks swell as they pass the lens.
const NEAR_BUCKET_FAR := 0x690          # 0x468a5f: at or past it, 1:1
const NEAR_BUCKET_MID := 0x540          # 0x468a69: at or nearer, the near branch
const NEAR_PX_CAP := 0xc8               # 0x468ac6 / 0x468ad3


# FUN_0046f080's depth bucket for a sprite (0x46f1af..0x46f1ea): view depth `d`
# (engine units past the pivot, 256 a cell) + 0x7000, minus 300 — or plus
# `+0x3b * 16` when `+0x15 & 4` — then 0 under 0x40, else >> 4 capped at 0xe00.
static func sprite_bucket(d: int, own_bias := false, b3b := 0) -> int:
	var e := d + 0x7000
	e = e + b3b * 16 if own_bias else e - 300
	if e < 0x40:
		return 0
	return mini(e >> 4, 0xe00)


# Opcode 0x1a's size for one axis (0x468a49..0x468ae4), `w` the sprite's
# pixels: in 1/16 px, +50/336 of itself per bucket nearer than 0x690 down to
# 0x540, x336 nearer than that (both idiv, truncating), then >> 4 and capped
# at 200.
static func near_px(w: int, bucket: int) -> int:
	var v := w << 4
	if bucket < NEAR_BUCKET_FAR:
		if bucket > NEAR_BUCKET_MID:
			v += ((NEAR_BUCKET_FAR - bucket) * v * 50) / 0x150
		else:
			v = (v * 21) << 4
	return mini(v >> 4, NEAR_PX_CAP)

const VIEW_CAST_DIST := 0x1c00          # 0x4bb1c4
const VIEW_CAST_ANGLE_A := 0x438        # sound-RNG bit 0 set
const VIEW_CAST_ANGLE_B := 0x3c7        # ... clear (0x438 - 0x71)
const SHAPING_CAST_DIST := 0x1000       # 0x4bb1f5, [0x89d17c] & 0x20
const UNATTENDED_Z := 0xa80             # FUN_004bb230

# The sound RNG's step (the shared ROR-13 LCG on [0x89bc72]).
static func sound_step(seed: int) -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	return ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff

# FUN_004bb160: [pos (Vector3i), seed after]. The land-shaping phase draws no
# random number.
static func cast_from_view(x: int, y: int, z: int, bearing: int, seed: int,
		shaping := false) -> Array:
	if shaping:
		var q := Phys.move(x, y, (bearing + 0x400) & 0x7ff, SHAPING_CAST_DIST)
		return [Vector3i(q.x, q.y, z), seed]
	var s2 := sound_step(seed)
	var a := VIEW_CAST_ANGLE_A if (s2 & 1) == 1 else VIEW_CAST_ANGLE_B
	var p := Phys.move(x, y, (bearing + a) & 0x7ff, VIEW_CAST_DIST)
	return [Vector3i(p.x, p.y, z), s2]

# The packet's low word: two half-cell bytes, `(v >> 8) & 0xfe` (0x4ac255).
static func half_cell_word(x: int, y: int) -> int:
	return ((x >> 8) & 0xfe) | (((y >> 8) & 0xfe) << 8)

# FUN_004bb230: the centre of that word's cell at z 0xa80.
static func unattended_launch(word: int) -> Vector3i:
	return Vector3i((((word & 0xfe) + 1) << 8), ((((word >> 8) & 0xfe) + 1) << 8),
		UNATTENDED_Z)


# --- subtype 4, the Blast fireball (create 0x4bb350, per-turn 0x4bb440) ------
const BLAST_SPEED_UNITS := 1000        # word [shot+0x5f] = 0x3e8
const BLAST_ARRIVE_AXIS := 0x408       # the per-axis gate at 0x4bb589
const BLAST_TRAIL_COUNT := 4           # word [shot+0x6a] = 4
const BLAST_TRAIL_SPACING := 80        # word [shot+0x6c] = 0x50
# Phase 2 (0x4bb615) raises the destroy flag on the turn AFTER the arrival, so
# the landed head is drawn on the target for exactly one game turn.
const BLAST_LINGER_TURNS := 1

# --- subtype 1, the Lightning bolt (create 0x4bab30, per-turn 0x4baf00) ------
const BOLT_TOTAL_UNITS := 0x578        # word [shot+0x5f] = 1400
const BOLT_SUBSTEPS := 20              # word [shot+0x6a] = 0x14
const BOLT_STEP_UNITS := BOLT_TOTAL_UNITS / BOLT_SUBSTEPS   # 1400/20 = 70
const BOLT_ARRIVE_AXIS := 0x6c         # the per-axis gate at 0x4bb04b


# Wrap an engine coordinate into 0..65535. The engine gets this for free from
# int16 arithmetic; we do it explicitly so the torus is never optional (the
# same discipline as PopWorld.wrapc).
static func wrap_u(v: int) -> int:
	return ((v % WORLD_UNITS) + WORLD_UNITS) % WORLD_UNITS


# Shortest signed delta from -> to on a wrapping axis, in engine units. This is
# the engine's own `movzx; cmp 0x8000; lea reg-0x10000` (0x4bb62e).
static func delta_u(from: int, to: int) -> int:
	var d := wrap_u(to - from)
	return d - WORLD_UNITS if d >= WORLD_UNITS / 2 else d


# Cell -> the engine coordinate this project draws that cell AT.
#
# THE TWO FRAMES ARE HALF A CELL APART AND MIXING THEM WAS A REAL BUG.
# The engine takes a cell index by FLOORING a position (`u >> 9`), so its cell
# c spans units [c*512, (c+1)*512) and its centre is `c*512 + 256` — that is
# what `0x4bb3f7`'s `((v & 0xfe) + 1) << 8` computes on a doubled cell index,
# and it is a true statement about the ENGINE.
#
# This project's grid is a lattice of cell CENTRES, not corners. `_pick_cell`
# ROUNDS the fractional grid coordinate; `GlobeMesh.cell_pos(w, gx, gy)` is
# where a unit, a building, a hut and an effect billboard are drawn; and the
# terrain heightfield realises a cell's altitude AT vertex (gx, gy). So our
# fractional grid coordinate g is the engine's `u / 512`, and our cell c sits
# at `u = c * 512` exactly, with no half-cell bias.
#
# Using the engine's `+256` in our frame therefore threw every shot half a cell
# on BOTH axes — 0.71 cells diagonally — so the fireball flew past the cell the
# player clicked, while the explosion, the braves it throws and the cell marker
# all drew at (gx, gy). That was the constant half of "the blast does not land
# where I clicked"; the scattering half is the arrival, above.
static func cell_units(gx: int, gy: int) -> Vector2i:
	return Vector2i(PopWorld.wrapc(gx) * UNITS_PER_CELL,
			PopWorld.wrapc(gy) * UNITS_PER_CELL)


# Engine units -> fractional grid coordinate, the inverse of the above.
static func units_to_cell_f(u: int) -> float:
	return float(wrap_u(u)) / float(UNITS_PER_CELL)


static func alt_to_units(alt: int) -> int:
	return alt * UNITS_PER_ALT


static func units_to_alt(u: int) -> float:
	return float(u) / float(UNITS_PER_ALT)


# Where the shot leaves the caster: her cell at her ground altitude, raised by
# the decoded muzzle offset.
static func muzzle(w: PopWorld, gx: int, gy: int) -> Vector3i:
	var c := cell_units(gx, gy)
	return Vector3i(c.x, c.y,
			alt_to_units(w.get_alt(gx, gy)) + LAUNCH_LIFT_UNITS + PERSON_Z_UNITS)


# The same, from the caster's EXACT position rather than her cell. The engine
# hands create_shot `lea edx, [edi+0x3d]` (0x4c2097) — the shaman thing's own
# 16-bit coordinates — so a caster caught mid-stride launches from where she is
# standing, not from the cell she is nearest. Her altitude still comes from the
# cell she is over; the engine samples the bilinear ground (`FUN_0044e940`),
# which differs by less than one raw altitude step.
static func muzzle_f(w: PopWorld, fx: float, fy: float) -> Vector3i:
	var ux := wrap_u(int(round(fx * float(UNITS_PER_CELL))))
	var uy := wrap_u(int(round(fy * float(UNITS_PER_CELL))))
	var gx := int(round(fx))
	var gy := int(round(fy))
	return Vector3i(ux, uy,
			alt_to_units(w.get_alt(gx, gy)) + LAUNCH_LIFT_UNITS + PERSON_Z_UNITS)


# Where it is going: the target cell, on the ground. The engine freezes this at
# the CAST — 0x4c1bc9 copies the spell thing's own position into `[spell+0x6c]`
# and every later reader (the launch at 0x4c2093, the effects at 0x4c1f66) uses
# that same field, so the impact point cannot drift with the flight.
static func target_point(w: PopWorld, gx: int, gy: int) -> Vector3i:
	var c := cell_units(gx, gy)
	return Vector3i(c.x, c.y, alt_to_units(w.get_alt(gx, gy)))


# LIGHTNING DOES NOT FLY AT ITS TARGET. It flies to a point in the SKY short of
# the target, and the bolt descends from there — which is why the original shows
# a small cloud hanging above the ground and a forked bolt coming down out of
# it, and why our flat caster-to-target beam never looked right.
#
# `FUN_004c21e0` @0x4c22c1 takes this branch for spell id 3 alone:
#
#   0x4c22c1  MOV AL,[EDI+0x2b] ; CMP EAX,3 ; JNZ 0x4c239c   ; LIGHTNING ONLY
#   0x4c22d1  ADD word [ESI+0x7a], 0x400        ; dest z += 1024 units
#   0x4c2338  PUSH 0x600                        ; 1536 units
#   0x4c233f  CALL 0x586074(dx, -dy)            ; bearing from dest to the SOURCE
#   0x4c2351  CALL 0x4e6a70(&pt, angle, 0x600)  ; slide the dest back that far
#
# 1024 units is 1024 raw altitude — FOUR cells of height (z is raw altitude,
# see COORDINATES; this said "two cells" while UNITS_PER_ALT was misread as 2);
# 1536 is three cells of ground. Note 0x4e6a70 takes an angle and a distance and no pitch — unlike the
# 0x4e6ac0 that `advance` transliterates — so the slide is purely HORIZONTAL and
# the lift survives it. The bearing is the engine's own integer atan on the
# SOURCE minus the destination (DECODED 2026-10-21, engine/spell-shot.md,
# oracle lightning_aim): there is no near-caster guard, a caster nearer than
# 1536 units is slid past, and a caster on the target's own cell slides +y.
const LIGHTNING_LIFT_UNITS := 0x400      # 0x4c22d1
const LIGHTNING_BACKOFF_UNITS := 0x600   # 0x4c2338
const SPELL_ID_LIGHTNING := 3            # 0x4c22c1


# 0x4c22e7..0x4c2356, integer engine arithmetic, held case for case to
# gamedata/oracle/lightning_aim.json: the destination moves 0x600 along
# `FUN_00586074(s16(src.x - dst.x), -s16(src.y - dst.y)) & 0x7ff` by
# `FUN_004e6a70` (x += sin a * 0x600 >> 16, y += cos a * 0x600 >> 16; z is
# untouched). There is NO guard for a near caster (the slide overshoots her)
# and coincident src/dst give bearing 0, which slides +y.
static func lightning_aim(src: Vector3i, dest: Vector3i) -> Vector3i:
	var a: int = Phys.bearing(Phys.s16(src.x - dest.x), Phys.s16(src.y - dest.y))
	var m: Vector2i = Phys.move(dest.x, dest.y, a, LIGHTNING_BACKOFF_UNITS)
	return Vector3i(m.x, m.y, dest.z + LIGHTNING_LIFT_UNITS)


# --- THE TAIL OF create_shot, AND THE TWO ENDS OF THE STRIKE -----------------
#
# Decoded 2026-08-08, and it is what "Lightning's area is very concentrated,
# it looks like a single strike" turned out to be.
#
# The slide above does not just move the SHOT. Reading `0x4c21e0` to its end,
# with `edi` the spell thing, `esi` the shot and `ebx = &shot[+0x76]` (the
# shot's destination), the general tail writes THREE position fields:
#
#   0x4c228a  [spell+0x57] = *dst          ; the argument destination
#   0x4c229a  [spell+0x72] = *(shot+0x70)  ; the source / muzzle
#   0x4c22a1  [spell+0x6c] = *(shot+0x76)  ; the shot's destination
#
# and then, for spell id 3 alone, it REWRITES two of them around the slide:
#
#   0x4c22d7  [esp+0x10] = a copy of the shot's destination (z already +0x400)
#   0x4c2351  ...slid 0x600 units along the bearing back toward the source
#   0x4c2360  [spell+0x57] = *ebx            ; the ORIGINAL target, unslid
#   0x4c2382  *ebx         = the slid copy   ; so the SHOT flies to the slid
#                                            ; point — `lightning_aim` above
#   0x4c2396  [spell+0x6c] = the slid copy
#
# Those two spell fields are exactly the two the effect-spawn loop in state 2
# reads (`0x4c1ea0`): `[spell+0x6c]` is where the type-7 effect is CREATED
# (0x4c1f66 -> 0x4c1fb6) and `[spell+0x57]` is copied into the new thing's own
# `[+0x57]` immediately afterwards (0x4c1fc2), overwriting whatever the
# create handler put there.
#
# For Lightning that means:
#
#   apex = lightning_aim(muzzle, target)   1536 units back toward the caster,
#                                          1024 units up   -> `[spell+0x6c]`
#   foot = the struck target                               -> `[spell+0x57]`
#
# and sim/LightningBolt.gd's generator draws its polyline BETWEEN them. Our
# renderer used to put the apex directly above the foot, which makes the
# engine's `dist`/`hstep` arithmetic (0x511cf1/0x511d00) identically zero and
# collapses the whole strike into one narrow vertical column. Three cells of
# horizontal run is where the spread comes from.
#
# `foot`'s z is the target's ground PLUS the same 0x400 (it is copied from the
# shot's already-lifted destination at 0x4c2360). Nothing reads it — the
# generator builds its z ramp from the ground under the APEX (0x511c60) and
# the damage walk takes only x/y (0x51202d) — but it is carried here rather
# than silently zeroed, because a field we invent is a field a later reader
# cannot check.
static func lightning_foot(dest: Vector3i) -> Vector3i:
	return Vector3i(dest.x, dest.y, dest.z + LIGHTNING_LIFT_UNITS)


# The pair, for a cast that flew from `src` at `dest`. `apex` is where the
# cloud forms and the bolt hangs from; `foot` is the cell it strikes.
static func lightning_strike_points(src: Vector3i, dest: Vector3i) -> Dictionary:
	return {"apex": lightning_aim(src, dest), "foot": lightning_foot(dest)}


# --- THE CAST POINT `[spell+0x6c]`, TURN BY TURN -------------------------------
#
# Held to gamedata/oracle/lightning_strike.json, which runs the whole spell
# (begin FUN_004c1b80, per-turn FUN_004c1d10, create_shot FUN_004c21e0) in
# Unicorn. The cloud's position is whatever `[spell+0x6c]` holds on the turn
# state 2 raises effect 17 (0x4c1f66), and three writers decide it:
#
#   begin   0x4c1bc6  [+0x6c] = the spell's own +0x3d — the click's point,
#                     which for a click on a THING is that thing's +0x3d
#                     (0x4ac2e5; cast_click_target below)
#   track   0x4c1dc8  every turn, BEFORE the state runs: if the target
#                     `[+0x6a]` is alive (+0x0c bit 0 clear, type != 0),
#                     [+0x6c] = its live +0x3d — any thing type, not only a
#                     person (a building, a tree, a pile all qualify)
#   launch  0x4c2396  on the launch turn, after the track copy: [+0x57] =
#                     [+0x6c] lifted 0x400, [+0x6c] = that slid 0x600 back
#                     toward the caster (lightning_launch)
#
# So with a live target the track copy overwrites the slid point on the very
# next turn and the cloud forms over the target; with no target (or one gone
# before the first turn after the launch) nothing overwrites it and the cloud
# hangs three cells back toward the caster. A target lost later leaves the
# point where it was last seen.
static func track_cast_point(cast_pt: Vector3i, target_pos) -> Vector3i:
	return cast_pt if target_pos == null else (target_pos as Vector3i)


# create_shot's Lightning tail (0x4c22c1..0x4c2398): {"cast_pt" -> the new
# [+0x6c], "foot" -> [+0x57]}.
static func lightning_launch(src: Vector3i, cast_pt: Vector3i) -> Dictionary:
	return {"cast_pt": lightning_aim(src, cast_pt), "foot": lightning_foot(cast_pt)}


# Which picked thing a cast click carries (0x4ac26e..0x4ac2ad, held to
# gamedata/oracle/cast_click_target.json): PICK A (the sprite pick — people,
# the wood pile) if any, else PICK B (the model pick — buildings, trees,
# vehicles) unless that is a type 10 subtype 0x10 thing. 0 none, 1 A, 2 B.
# The cast point is then that thing's +0x3d (0x4ac2e5), else the pointer's
# ground point [0x87cae2] (0x4ac2f5).
static func cast_click_target(a_type: int, a_sub: int, b_type: int, b_sub: int) -> int:
	if a_type != 0:
		return 1
	if b_type == 0 or (b_type == 10 and b_sub == 0x10):
		return 0
	return 2


# 0x4bb578 / 0x4baf9a: arrival is a per-axis box test FOLLOWED by a true 3D
# distance against the step. Both halves matter — the box alone would fire a
# corner early, and the distance alone would run the (expensive, in 1998) 3D
# call on every shot in the world every turn.
static func arrived(pos: Vector3i, dest: Vector3i, axis: int,
		step: int) -> bool:
	if absi(delta_u(pos.x, dest.x)) >= axis:
		return false
	if absi(dest.z - pos.z) >= axis:
		return false
	if absi(delta_u(pos.y, dest.y)) >= axis:
		return false
	return dist3(pos, dest) < float(step)


static func dist3(a: Vector3i, b: Vector3i) -> float:
	var dx := float(delta_u(a.x, b.x))
	var dy := float(delta_u(a.y, b.y))
	var dz := float(b.z - a.z)
	return sqrt(dx * dx + dy * dy + dz * dz)


# One step along the line to the destination, exactly as the engine composes
# it (0x4bb5e7 computes the angles, `FUN_004e6ac0` @0x4e6ac0 applies them):
#
#   yaw   = atan2(dx, dy)                       [0x4bb667]
#   pitch = atan2(max(|dx|,|dy|), 2*dz)          [0x4bb67a] — vertical DOUBLED
#   z += cos(pitch) * step/2                     [0x4e6aef] — and HALVED again
#   h  = sin(pitch) * step
#   x += sin(yaw) * h ;  y += cos(yaw) * h       [0x4e6b1e/0x4e6b2d]
#
# Two engine quirks survive that and are kept: the pitch's horizontal reference
# is the CHEBYSHEV max(|dx|,|dy|), not the Euclidean length, so a diagonal shot
# covers slightly less ground per turn; and the doubling-then-halving of the
# vertical means the direction is exactly (dx, dy, dz) while the SPEED is
# measured against sqrt(h^2 + 4dz^2). The engine reads its angles out of two
# 16.16 tables of 2048 steps (0x5ddde8 sine, 0x5de5e8 = the same table a
# quarter turn on, i.e. cosine); we use float trig, which differs from the
# table by well under one unit.
static func advance(pos: Vector3i, dest: Vector3i, step: int) -> Vector3i:
	var dx := float(delta_u(pos.x, dest.x))
	var dy := float(delta_u(pos.y, dest.y))
	var dz := float(dest.z - pos.z)
	var h := maxf(absf(dx), absf(dy))
	var norm := sqrt(h * h + 4.0 * dz * dz)
	if norm <= 0.0:
		return dest
	var horiz := float(step) * h / norm
	var vert := float(step) * dz / norm
	var r := sqrt(dx * dx + dy * dy)
	var nx := 0.0
	var ny := 0.0
	if r > 0.0:
		nx = horiz * dx / r
		ny = horiz * dy / r
	return Vector3i(wrap_u(pos.x + int(round(nx))),
			wrap_u(pos.y + int(round(ny))),
			pos.z + int(round(vert)))


# A shot never goes underground: 0x4bb6e8 compares the stepped position's z
# against `FUN_0044e940(x, y)` — the terrain height — and raises it to match,
# and effect subtypes 3/4/10 do the same on create (0x50c39e, 0x50bf81,
# 0x50c42e). We read the cell altitude where the engine interpolates inside
# the cell; the difference is under one raw altitude step.
static func clamp_to_ground(w: PopWorld, p: Vector3i) -> Vector3i:
	var gx := int(floor(units_to_cell_f(p.x)))
	var gy := int(floor(units_to_cell_f(p.y)))
	return Vector3i(p.x, p.y, maxi(p.z, alt_to_units(w.get_alt(gx, gy))))


# The Blast fireball's whole turn: one 1000-unit step, or arrival.
# Returns {pos, arrived}.
static func step_blast(w: PopWorld, pos: Vector3i, dest: Vector3i) -> Dictionary:
	if arrived(pos, dest, BLAST_ARRIVE_AXIS, BLAST_SPEED_UNITS):
		return {"pos": dest, "arrived": true}
	return {"pos": clamp_to_ground(w, advance(pos, dest, BLAST_SPEED_UNITS)),
			"arrived": false}


# One turn of a bolt from `pos` already in flight (a stateless convenience for
# the tests; the game runs turn_bolt below): up to 20 sub-steps of 70 units,
# stopping the moment it arrives, in the engine's arithmetic
# (ShotFlight.turn_bolt, FUN_004baf00, held by the `shot_bolt` oracle).
# `trail` collects the spark points, which is where the engine drops one
# type-7 subtype-4 spark each (0x4bb016) — jittered by `8 - (rng & 15)` on x
# and y (0x4bafaf/0x4baffd) and raised to the ground by the spark's create
# (0x50c39e). That jitter is +-8 of 512 units per cell, so it is a shimmer
# rather than a zigzag; the bolt really is a straight dotted line. With no
# `rng` there is no jitter. `pos` is the destination once arrived (the turn the
# shot dies; the engine's head stops one sub-step short, where its last spark
# is).
static func step_bolt(w: PopWorld, pos: Vector3i, dest: Vector3i,
		rng: Callable = Callable()) -> Dictionary:
	var st: Dictionary = ShotFlight.make_bolt(pos, dest)
	st["phase"] = 1
	st["spacing"] = BOLT_STEP_UNITS
	var none := func() -> int: return 8          # 8 - (8 & 15) = 0: no jitter
	var r: Dictionary = ShotFlight.turn_bolt(st, rng if rng.is_valid() else none)
	var trail: Array[Vector3i] = []
	for p in r["sparks"]:
		trail.append(_bolt_spark_ground(w, p))
	var arr := bool(r["arrived"])
	return {"pos": dest if arr else st["pos"], "arrived": arr, "trail": trail}


# The spark's create raises it to the ground (0x50c39e, FUN_0044e940, the
# bilinear height). This frame puts cell c at c*512, the engine's less half a
# cell, so the ground is sampled half a cell on (as turn_blast does).
static func _bolt_spark_ground(w: PopWorld, p: Vector3i) -> Vector3i:
	if w == null:
		return p
	var g: int = Phys.ground_at(w, (p.x + UNITS_PER_CELL / 2) & 0xffff,
		(p.y + UNITS_PER_CELL / 2) & 0xffff)
	return Vector3i(p.x, p.y, maxi(p.z, g))


# One game turn of a bolt (shot models 1 and 2) on a shot record: the flight is
# ShotFlight.turn_bolt (FUN_004baf00) on `f.flight`, made from `f.start` /
# `f.dest` on the first turn; `f.dest` is copied in first (the homing copy,
# 0x4bae6e). `rng` is the GAME RNG [0x89d178], two draws a spark, x first —
# Main passes People.rand; with none, a stream of the shot's own (tests).
# Leaves `f.sparks` (ground-raised points in this frame), `f.prev`/`f.pos`
# and, on the arrival turn (which is also the turn the shot is deleted),
# `f.landed` = `f.dead` = true.
static func turn_bolt(w: PopWorld, f: Dictionary, rng: Callable = Callable()) -> void:
	f["sparks"] = []
	if bool(f.get("dead", false)):
		return
	if not f.has("flight"):
		f["flight"] = ShotFlight.make_bolt(f.start, f.dest)
	var fl: Dictionary = f["flight"]
	fl["dest"] = f.dest
	if not rng.is_valid():
		rng = _own_stream(f)
	var r: Dictionary = ShotFlight.turn_bolt(fl, rng)
	f["prev"] = fl["prev"]
	f["pos"] = fl["pos"]
	var pts: Array = []
	for p in r["sparks"]:
		pts.append(_bolt_spark_ground(w, p))
	f["sparks"] = pts
	if bool(r["arrived"]):
		f["landed"] = true
		f["linger"] = 0
		f["dead"] = true


# The engine's LCG on a seed the shot record carries, for a caller with no
# game RNG (headless tests).
static func _own_stream(f: Dictionary) -> Callable:
	return func() -> int:
		var v: int = (int(f.get("spark_seed", 0x4bb826)) * 0x24a1 + 0x24df) & 0xffffffff
		var sd := ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
		f["spark_seed"] = sd
		return sd


# Interpolate between two engine points on the wrapping plane. NOT part of the
# engine's arithmetic — a shot moves once a game turn there and here — but the
# original drew at ~40 fps against our 140, so the DRAWN position is smoothed
# across the turn it is in. The simulated positions are untouched, which is
# what keeps this a rendering choice rather than a change to the decode.
static func lerp_point(a: Vector3i, b: Vector3i, t: float) -> Vector3i:
	return Vector3i(
		wrap_u(a.x + int(round(float(delta_u(a.x, b.x)) * t))),
		wrap_u(a.y + int(round(float(delta_u(a.y, b.y)) * t))),
		a.z + int(round(float(b.z - a.z) * t)))


# Where trail element `i` hangs: `(i+1) * 80` units back along the flight
# direction (0x4bb783 builds `-(ebp+1) * [esi+0x6c]` and steps the head's
# position by it). Only shown once the head has flown that far, which is the
# `edi < distance-travelled` guard at 0x4bb7a3.
static func trail_point(pos: Vector3i, dest: Vector3i, start: Vector3i,
		i: int) -> Dictionary:
	var back := (i + 1) * BLAST_TRAIL_SPACING
	if dist3(start, pos) <= float(back):        # `edi < travelled`, strict
		return {"shown": false, "pos": pos}
	return {"shown": true, "pos": advance(pos, dest, -back)}


# =============================================================================
# THE FIREBALL'S LIFE, as a state machine  —  `[shot+0x2d]`, the phase byte
# =============================================================================
#
# This lives here rather than in Main because the phase byte is the ONLY thing
# standing between "the shot lands on the target" and "the shot vanishes
# somewhere within two cells of it": the arrival turn does not end the shot, it
# parks it on the destination (0x4bb6be) and hands the kill to the next turn
# (0x4bb615 -> 0x4bba09). Written as grid arithmetic on a plain Dictionary, so
# the headless suite can fly a shot from every caster cell in a block and check
# that they all finish in the SAME place — which is the regression this file
# exists to hold, and which nothing outside a running game could otherwise see.
#
# Fields, which Main's shot record carries directly:
#   prev/pos  the head's position last turn and this turn, engine units
#   dest      the frozen target (0x4c1bc9 -> [spell+0x6c])
#   landed    the arrival has happened; the head is ON dest, the tail is gone
#   linger    turns left before the phase-2 destroy
#   dead      destroyed — this is the tick on which the effects are raised
static func start_flight(start: Vector3i, dest: Vector3i) -> Dictionary:
	return {"start": start, "prev": start, "pos": start, "dest": dest,
		"landed": false, "linger": BLAST_LINGER_TURNS, "dead": false}


# One game turn of a Blast fireball. Mutates `f` in place; check `f.dead`.
#
# The flight is FUN_004bb440 in the engine's own arithmetic, sim/ShotFlight.gd
# (held turn for turn to the `shot_trail` oracle): `f.flight` carries its state,
# including the four trail elements, so the draw reads where the engine put
# them. This frame (cell c at c*512) is the engine's less half a cell, which
# changes nothing on the torus but the ground lookup, so the ground is sampled
# half a cell on. `rng` jitters the SPARK SPRAY (+0x6e & 1, two draws a spark):
# the GAME RNG [0x89d178] (0x4bb826), which Main passes as People.rand — the
# shot flies on the game turn, in the live list's newest-first walk
# (docs/engine/spell-shot.md "When a shot moves"); with none, a stream of the
# shot's own (tests).
# Each turn leaves `f.sparks` (points in this frame, effect 7/3 life 0) and
# `f.light_on` (the light was hung on trail element 0 this turn).
static func turn_blast(w: PopWorld, f: Dictionary, rng: Callable = Callable()) -> void:
	f["sparks"] = []
	f["light_on"] = false
	if f.dead:
		return
	if not f.has("flight"):
		f["flight"] = ShotFlight.make(f.start, f.dest, ShotFlight.BLAST_FLAGS)
	var fl: Dictionary = f["flight"]
	fl["dest"] = f.dest                     # the homing copy (0x4bae6e) lands first
	if not rng.is_valid():
		rng = _own_stream(f)
	var ground := func(x: int, y: int) -> int:
		return Phys.ground_at(w, (x + UNITS_PER_CELL / 2) & 0xffff,
			(y + UNITS_PER_CELL / 2) & 0xffff) if w != null else 0
	var r: Dictionary = ShotFlight.turn(fl, ground, rng)
	f["prev"] = fl["prev"]
	f["pos"] = fl["pos"]
	f["sparks"] = r["sparks"]
	f["light_on"] = bool(r["light"])
	if bool(r["arrived"]):
		f["landed"] = true
		f["linger"] = BLAST_LINGER_TURNS
	if bool(r["gone"]):
		f["linger"] = 0
		f["dead"] = true


# Trail element `i` as the engine left it this turn, `t` of the way through
# the drawn turn: each element interpolates from its own last position (it has
# `+0x14 & 0x100` and 0x4ee580 writes its move delta). `{}` before the first
# turn or once the arrival has killed it (0x4bb9c1).
static func trail_element(f: Dictionary, i: int, t: float) -> Dictionary:
	if not f.has("flight"):
		return {}
	var e = (f["flight"]["trail"] as Array)[i]
	if e == null or bool(e["dead"]):
		return {}
	return {"pos": lerp_point(e.get("prev", e["pos"]), e["pos"], t)}


# Where the head is DRAWN, `t` of the way through the current turn.
#
# Once landed there is nothing to interpolate: 0x4bb5e1 jumps clean over the
# angle arithmetic and 0x4bb6be writes the DESTINATION into the position
# buffer, so the engine's own head hops the last (at most one step's worth of)
# distance in one turn and then sits still. Interpolating from `prev` here is
# what left our fireball hanging in the air up to 1.93 cells short of the
# target, at a distance that moved with wherever the shaman happened to be
# standing — the reported "it doesn't land in the same place twice".
static func head_point(f: Dictionary, t: float) -> Vector3i:
	if bool(f.landed):
		return f.pos
	return lerp_point(f.prev, f.pos, t)


# The tail is destroyed on the arrival turn (0x4bb9c1..0x4bb9ff walks
# `[shot+0x88..]` and kills each element through 0x4ef180), so a landed
# fireball shows its head alone.
static func trail_visible(f: Dictionary) -> bool:
	return not bool(f.landed)
