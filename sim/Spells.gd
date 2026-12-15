extends RefCounted
#
# The shaman's spell book — the SIM half.
#
# >>> DOCUMENTED IN docs/engine/spells.md <<<
# The routing law (and the effect-id != model trap), the per-spell terrain
# arithmetic, the engine RNG and the incantation formula were migrated there on
# 2026-08-18, address for address. The doc is the home for them now; this
# header is kept so the constants have their reasons beside them.
#
# Grid-space arithmetic on PopWorld only, so the headless tests can pin every
# rule (same split as ReincarnationSite.gd and BlastSpell.gd). Main.gd owns the
# orchestration: mana, the shaman, range refusal, dirty chunks, sound, art.
#
# `cast()` IS NOT CALLED FROM THE CLICK. The engine's spell thing counts six
# turns down and throws a shot (sim/SpellShot.gd); state 2 (0x4c1ea0) spawns
# the effect things only once that shot is GONE. So Main queues a subtype-1
# bolt at the cast and calls this from `_spell_shot_impact` when it lands —
# which is why there is now a travelling projectile on every spell, and why
# nothing below moves an altitude until it arrives.
#
# ============================================================================
# HOW THE ENGINE ROUTES A SPELL  (D3DPopTB.exe, decoded 2026-08-03)
# ============================================================================
#
# The 62-byte spell table at `0x5a80d0` (gamedata/spells.json) carries, at
# record offsets `+0x28..+0x2c`, up to FIVE **effect ids**. When the shaman's
# spell thing reaches its target (thing type 11 "spell", think `0x4c1d10`,
# state 2) it spawns one thing of type 7 "effect" per non-zero id:
#
#     FUN_004ed8a0(7, table[spell*62 + 0x28 + i], owner, target_pos)
#
# Effects are then driven by TWO dispatchers, both switching on a byte of the
# thing, and it is important not to confuse them:
#
#   * on-create  `0x509c10`, `switch(thing[+0x2b] - 1)` — indexed by the
#     EFFECT ID. Each case sets the effect's lifetime and its MODEL byte
#     `+0x2c` (usually via `FUN_00401b10(thing, model)`).
#   * per-turn   `0x50a750`, `switch(thing[+0x2c] - 1)` — indexed by the
#     MODEL. This is where the world actually changes.
#
# Effect id != model. Reading the think dispatcher as if it were indexed by
# effect id lands one slot out and swaps Erosion with Land Bridge.
#
# The chain for the five terrain spells, all confirmed by what the handler
# does to the altitude grid (cell array `0x8a03e4`, stride 16, altitude at
# `+4`, 512 position units per cell):
#
#   spell (id)      effect  create      model  think       what it does
#   Erosion   (10)    23    0x509c10-16   24   0x50ff30    hydraulic erosion
#   Land Bridge (12)  24    0x509c10-17   25   0x50ee00    ramp of land
#   Earthquake (14)   26    0x50d910      15   0x50d9a0    rift, lowers land
#   Flatten   (15)    31    0x5126a0      31   0x512700    converging flatten
#   Volcano   (16)    15    0x509c10-0e   16   0x50e060    cone + caldera
#
# Everything below is that arithmetic, transliterated. Where a number is the
# engine's own it is named; where a shape could not be read out of the exe it
# is marked APPROX with what is still undecoded.
#
# NOT IN THIS FILE: the spells that act on PEOPLE live in their own modules.
# Tornado is sim/Tornado.gd, Angel of Death sim/Angel.gd, Armageddon
# sim/Armageddon.gd, Lightning sim/LightningBolt.gd (the bolt; its kills are in
# sim/People.gd), and Swarm, Invisibility,
# Hypnotism, Ghost Army, Swamp, Convert, Magical Shield, Bloodlust and Teleport
# sim/PersonSpells.gd (Firestorm is built here, `_firestorm_turn`). The table
# at the foot of this file records each handler's routing.

const PopWorld = preload("res://sim/World.gd")
const Idle = preload("res://sim/Idle.gd")
const CamShake = preload("res://sim/CamShake.gd")
const VolcanoRock = preload("res://sim/VolcanoRock.gd")
const VolcanoFireball = preload("res://sim/VolcanoFireball.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const ShotFlight = preload("res://sim/ShotFlight.gd")   # FUN_004bb440, the meteor's flight
const ThingOrder = preload("res://sim/ThingOrder.gd")

# One Populous cell is 512 engine position units (same constant as
# ReincarnationSite and BlastSpell).
const UNITS_PER_CELL := 512

# --- THE SHAMAN'S INCANTATION ------------------------------------------------
#
# DECODED from the cast handler, D3DPopTB.exe `0x4c1b80`. Every spell in the
# game raises its spoken incantation from the same six instructions, and the
# event id is a plain OFFSET on the spell id rather than a table:
#
#   0x4c1bdf  al = byte[0x89c6f0]          ; the local player's id
#   0x4c1be6  compare byte[thing+0x2f] with al ; the spell thing's owner
#   0x4c1be9  ax = byte[thing+0x2b]        ; the SPELL ID (the same byte that
#                                       ;  indexes 0x5a80d0 + 62*id at 0x4c1d65)
#   0x4c1bf0  ax += 0x74                ; ...ours
#   0x4c1bf6  ax += 0x8a                  ; ...anyone else's
#   0x4c1bfc  0x48a050(shaman, event, 0)   ; -> 0x5acf60 + 12*event
#
# WHEN: at the CAST. Those instructions sit between the spell thing's creation
# and `[shaman+0x2c] = 0x16` (the cast pose, 0x4c1c19) / `[spell+0x2d] = 3`
# (state 3, 0x4c1caf) — so the incantation leads the shot by the whole
# six-turn countdown, not by nothing and not by six turns' delay.
#
# The formula is a PREDICTION the sound table never states, and it holds for
# all 18 named incantations: `audio/SoundEvents.gd` names 117..135 SHAM_BURN,
# SHAM_BLAST, SHAM_LGHTNG, SHAM_WIND, SHAM_INSECT, SHAM_INVIS, SHAM_HYPNO,
# SHAM_FSTORM, SHAM_GHOST, SHAM_ERODE, SHAM_SWAMP, SHAM_BRDGE, SHAM_ANGEL,
# SHAM_QUAKE, SHAM_FLATTEN, SHAM_VOLCANO, SHAM_CONVERT, SHAM_WRATH,
# SHAM_SHIELD, and spells 1..19 are Burn, Blast, Lightning, Tornado, Swarm,
# Invisibility, Hypnotism, Firestorm, Ghost Army, Erosion, Swamp, Land Bridge,
# Angel of Death, Earthquake, Flatten, Volcano, Convert, Armageddon, Magical
# Shield — in that order, with no gaps. That roster was assembled by the audio
# session from the community's Script4 names without reference to 0x4c1b80,
# so the two agree by an independent route. test_spell_incantation pins it.
const SPELL_INCANT_BASE := 0x74        # 116: the local player's shaman
const SPELL_INCANT_ENEMY_BASE := 0x8a  # 138: anyone else's

# The engine spell ids for everything this project can cast. The five land
# spells carry theirs in BOOK below; Blast and Lightning have their own cast
# paths in Main and are named here so one formula serves the lot.
# (gamedata/spells.json, record `id`/`id_echo`.)
const SPELL_ID_BURN := 1
const SPELL_ID_BLAST := 2
const SPELL_ID_LIGHTNING := 3

# The sound events the two SHAKING spells raise from inside their own think
# handlers, rather than from the cast (audio/SoundEvents.gd names them all):
#   0xad = 173 SP_QUAKE       per turn, 0x50da2e
#   0x15 =  21 LANDSPLIT      the rift turn only, 0x50dba6
#   0xaf = 175 SP_VOLC_START  per turn, 0x50e0f7
#   0xb0 = 176 SP_VOLC_RISE   the turn the cone starts, 0x50e157
const SND_QUAKE := 173
const SND_LANDSPLIT := 21
const SND_VOLC_START := 175
const SND_VOLC_RISE := 176
# Land Bridge is the ONE land spell whose CREATE raises sound, and it raises
# two (0x509ded..0x509e02, effect subtype 24's create body):
#     FUN_0048a050(thing, 0xab, 0)    ; 171 SP_LND_BRDGE  "Landb2"
#     FUN_0048a050(thing, 0x29, 0)    ; 41  BUILD_BRIDGE  "l_bridge"
# Both ids are already named in audio/SoundEvents.gd, which is what confirms
# the reading: the sound table arrived from a different decode entirely.
# Checked the neighbours while in there — Erosion's create (0x509dc8) and
# Volcano's (0x509d3f) raise nothing, so Volcano's rumble really does live only
# in its think, and Land Bridge really was the one silent spell.
const SND_BRIDGE := 171
const SND_BRIDGE_BUILD := 41


# The sound event id for a spell's incantation, straight off 0x4c1bf0/0x4c1bf6.
static func incantation_event(spell_id: int, local := true) -> int:
	return spell_id + (SPELL_INCANT_BASE if local else SPELL_INCANT_ENEMY_BASE)
# The engine clamps every spell-written altitude to this, NOT to World's
# 2*MAX_ALT headroom (a compare against 0x400 in every handler).
const ALT_CAP := 1024

# --- The spell book we can cast ---------------------------------------------
#
# `cost`/`range` name constant.dat entries (gamedata/constants.json); the
# fallbacks are that file's shipped values. `range` also appears in the spell
# table at `+0x1e` and the two agree for every spell here, which is what pins
# the field.
const BOOK := {
	"erode": {
		"spell_id": 10, "effect": 23, "model": 24,
		"cost": "SPELL_EROSION", "cost_default": 210000,
		"range": "SP_W_RANGE_EROSION", "range_default": 4096,
	},
	"landbridge": {
		"spell_id": 12, "effect": 24, "model": 25,
		"cost": "SPELL_LBRIDGE", "cost_default": 70000,
		"range": "SP_W_RANGE_LBRIDGE", "range_default": 5120,
	},
	"quake": {
		"spell_id": 14, "effect": 26, "model": 15,
		"cost": "SPELL_QUAKE", "cost_default": 175000,
		"range": "SP_W_RANGE_QUAKE", "range_default": 4096,
	},
	"flatten": {
		"spell_id": 15, "effect": 31, "model": 31,
		"cost": "SPELL_FLATTEN", "cost_default": 125000,
		"range": "SP_W_RANGE_FLATTEN", "range_default": 4096,
	},
	"volcano": {
		"spell_id": 16, "effect": 15, "model": 16,
		"cost": "SPELL_VOLCANO", "cost_default": 800000,
		"range": "SP_W_RANGE_VOLCANO", "range_default": 3072,
	},
	"firestorm": {
		"spell_id": 8, "effect": 22, "model": 23,
		"cost": "SPELL_FIREST", "cost_default": 400000,
		"range": "SP_W_RANGE_FIREST", "range_default": 4096,
	},
}

# =============================================================================
# FIRESTORM — spell 8 -> effect 22 -> model 23, think FUN_00511640
# =============================================================================
#
# create (0x509dab): model 0x17, life +0x6c = FIRESTORM_DURATION (220), its own
#   position kept at +0x72.
# think: life counts down and the effect dies at 0. The first turn only
#   advances +0x2d; from then on, every turn with `life & 3 == 0` drops ONE
#   meteor — a type-8 shot of subtype 4 — at the target plus `rand % 0xc00 -
#   0x600` on each axis (three cells either way), starting at z 0x4b0 and aimed
#   straight down at the ground there less 0x14, speed 0xfa, with sound 0xb3.
#   That is 54 meteors over 220 turns (new life 216, 212, ..., 4).
# the meteor (create 0x4bb350, think 0x4bb440): the Blast fireball's art
#   (anim 0x28 from sprite 0x460, +3 — sprite 1123 — with a trail of four
#   pieces from 0x464), flying at its speed toward the landing point and
#   arriving within 0x408 on every axis and closer than one step.
# the landing (0x4bb290 -> effect 28, create 0x511800), at the landing cell:
#   * land: a FLAME (thing type 5 subtype 10 — the burning building's own
#     model) with sound 0xb6, cut to 22 turns of life by FUN_004a8c60(f, 0x16);
#   * water (the terrain class's water bit): effect 0x2b with sound 0x55;
#   * a building on the cell: FUN_00408cb0 — set burning (state 4) unless its
#     type is fire-proof, with the caster as the attacker;
#   * a spray of debris (0x50ccd0) and a smoke emitter (effect 1).
# HOW IT HURTS PEOPLE (DECODED 2026-10-20, docs/engine/spells.md "Firestorm - how
# it hurts people"): the third thing every landing creates, filed once as "a
# smoke emitter", is a thing 7/1 - the SHOCKWAVE (FUN_00511800 0x511956) - with
# its `+0x7a |= 1` STUN bit. `_meteor_land` posts it as a `meteor_shock` notice
# and Main spawns `Shockwave.spawn(x, y, owner, true, true)`: every non-friend
# the sweep reaches is knocked AND stunned (state 26, 64 turns) and takes 50 per
# visit; sim/Shockwave.gd is held to the `shockwave` / `shockwave_stun` oracles.
const FIRESTORM_SPREAD := 0xc00
const FIRESTORM_HALF := 0x600
const FIRESTORM_TOP := 0x4b0           # meteor start z, 0x511713
const FIRESTORM_SINK := 0x14           # landing z = ground - 0x14, 0x51176d
const METEOR_SPEED := 0xfa             # +0x5f, 0x51174c
const METEOR_ARRIVE := 0x408
const FIRESTORM_FLAME_LIFE := 0x16     # FUN_004a8c60(f, 0x16), 0x5118e6
const SND_METEOR := 0xb3
const SND_FLAME := 0xb6
const SND_SPLASH := 0x55
const SND_W_SPLASH := 0x2c        # effect 43's own create on water (0x513776)
const SPLASH43_TINT_WATER := 5    # +0x3c = 5 on a water cell (0x513770)
var _meteor_id := 0
var _flatten_fx_seq := 0

# --- Per-spell engine constants ---------------------------------------------

# Flatten (create 0x5126a0, think 0x512700).
const FLATTEN_TURNS := 15        # +0x6c = 0xf
const FLATTEN_R0 := 380          # +0x72 = 0x17c, the radius on turn 1, units
const FLATTEN_GROW := 5120       # +0x7a = 0x1400, total radius budget, units
# The cells: FUN_0049c7a0 lists every result of the ring walker
# FUN_0049a2f0(2, 0, 0, 3) — rings 0..3 of data/MWSEARCH.DAT from angle 0 —
# and Flatten works the list in order. That is the isqrt(d^2) <= 3 disc (45
# cells) with rings 0, 1 and 2's first cells (0,0), (0,1), (0,2) listed TWICE,
# so those three step twice a turn. Decoded 2026-10-12 (the table is a FILE,
# not built at runtime as this said) and held by the `ring_walk` oracle.
const FLATTEN_RINGS := 3

# Erosion (create 0x509c10 case 0x16, think 0x50ff30, worker 0x4983a0).
const ERODE_TURNS := 64          # +0x6c = 0x40
const ERODE_BOX_R := 4           # FUN_004983a0(cell, 4): a 2*4 = 8 cell box
const ERODE_SEA_H := -50         # sea cells enter the sim at -50 (`-0x320000`)
const ERODE_BAND := 2            # flow accumulation walks 2 alt units a pass
const ERODE_DIAG := 0xb505       # 1/sqrt(2) in 16.16, diagonal slope scale
const ERODE_FLOW_GAIN := 50000   # the flow-driven cut
const ERODE_SLOPE_GAIN := 4000   # the slope-driven cut
const ERODE_DEPOSIT := 0xc000    # 0.75: how much of the slope cut lands below

# Earthquake (create 0x50d910, think 0x50d9a0).
const QUAKE_TURNS := 120         # +0x6c = 0x78
const QUAKE_RIFT_AT := 60        # the terrain moves once, at life == 0x3c
const QUAKE_REACH := 4096        # 8 cells: a compare against 0x1000
const QUAKE_DROP := 600          # peak drop at the centre
const QUAKE_LONG := 20           # the rift box: 20 cells along...
const QUAKE_SHORT := 10          # ...by 10 cells across, on one of 4 sides
# Effect id 3 (create 0x50bf60) at each rift cell: `0x4ed8a0(7, 3, owner,
# &pos)` at 0x50dcd4, with `word [eax+0x6c] = 4` written by the caller. Its
# create sets model 3, anim 1 and sprite base 0x13a = 314 — anim 1's tint byte
# is 0xf0 = -16 read signed, so those four 15x16 frames are PLAIN palette art,
# not an AL0 ramp (render/EffectSprites.gd's two draw paths).
const QUAKE_DUST_TURNS := 4

# Volcano (create 0x509c10 case 0x0e, think 0x50e060).
const VOLCANO_TURNS := 160       # +0x6c = 0xa0
const VOLCANO_FIRST := 81        # terrain moves on elapsed turns 81..139
const VOLCANO_LAST := 140
const VOLCANO_BOX := 7           # a 14x14 cell box, i.e. +-7
const VOLCANO_OUTER := 2560      # 5.0 cells: nothing beyond this moves
const VOLCANO_RIM := 1280        # 2.5 cells: the rim, altitude 1024
const VOLCANO_CRATER := 640      # 1.25 cells: inside this the floor is 1

# --- Volcano's LAVA (think 0x50e060, the block at 0x50e64b) ------------------
#
# The cone is only half the spell. From phase 30 of 59 onward the handler builds
# a 3x3 of cell pointers around the cast point (0x50e673 lays out the ring, one
# cell apart in the engine's half-cell byte coordinates) and every turn:
#
#   0x50e896  flow = 944 * (phase - 30) / 30      ; the lava LEVEL, 0 -> 912
#   0x50e8c5  centre[+0xa] = min(255, centre[+0xa] + 10)
#   0x50e8ff  centre[+0xd] = 0x80                 ; the fire owns the byte now
#   0x50e902  for each of the 9 cells (the centre included, it is the last
#             entry of the ring):
#                 if (cell[+4] < flow) {          ; altitude
#                     cell[+4] = flow
#                     cell[+0xa] = min(255, cell[+0xa] + 16)
#                     cell[+0xd] = 0x80
#                 }
#
# So the caldera the cone carved down to altitude 1 FILLS BACK UP with a molten
# plug that stops just short of the rim (912 against 1024), and the nine cells'
# `+0xA` climbs out of cliff0's terrain half into its fire half — which is what
# turns them red. `tools/engine_ground.py --relief 0 400 128 180 240` prints
# that ramp: (72,57,41) at the boundary through (153,48,9) to (225,93,10).
#
# THE LAVA IS GROUND, NOT SPRITES. That was worth checking before writing any:
# no handler in Volcano's chain animates a texture page (the ANIBL mechanism the
# Vault's braziers use) and none of its sprites tile the crater. The colour is
# the cell byte, and the only sprite work is the splat below.
const VOLCANO_LAVA_FROM := 30    # a compare with 0x1e at 0x50e549/0x50e64b
const VOLCANO_LAVA_SPAN := 30    # the divisor at 0x50e8a5
const VOLCANO_LAVA_TOP := 944    # a shift left by 3 on 118q at 0x50e8b6
const VOLCANO_BURN_CENTRE := 10  # an add of 0xa at 0x50e8cb
const VOLCANO_BURN_RING := 16    # an add of 0x10 at 0x50e915

# The visible eruption: effect id 64 (create 0x50a2ce -> model 51, anim 0x29,
# sprite base 0x500 = 1280, `word [+0x6c] = 8`), spawned once a turn from phase
# 40 at a random point within half a cell of the crater (0x50e490). Model 51's
# per-turn (0x50ac74) only counts the lifetime down, so it is a static 8-frame
# run on the ground. Sprites 1280..1287 are the LARGEST frames in the effect
# bank at 160x120, and their texels sit in AL0 blocks 0/1/5 only — red, orange
# and yellow, 0% of the white block 2 that dominates the Blast fireball. That
# is the check that they are lava and not smoke.
const VOLCANO_SPLAT_FROM := 40   # a compare with 0x28 at 0x50e490
const VOLCANO_SPLAT_JITTER := 0x7f  # radius `(rand & 0x7f) * 2` units, 0x50e506/0x50e50e
const VOLCANO_SPLAT_TURNS := 8   # `word [esi+0x6c] = 8` at 0x50a2ff

# --- Volcano's ERUPTION SWEEP (0x50e552) ------------------------------------
#
# The Volcano does not trust the ground check to kill anything. On the single
# turn its lava starts it sweeps a block and destroys everything standing in
# it outright — buildings straight to state 3, people straight to the die bit,
# with the CASTER'S OWN SHAMAN spared (`subtype == 7 && owner == mine`).
#
# The arithmetic really is `start -= 6` then six `+2` steps in the engine's
# half-cell byte coordinates, so the block is 6x6 cells offset half a cell:
# cx-3 .. cx+2, NOT a 7x7 centred one.
const VOLCANO_ERUPT_BACK := 3    # `sub, 6` in half-cells
const VOLCANO_ERUPT_SPAN := 6    # six iterations, step 2 = one cell

# --- FIRE: effect type 7 subtype 34 (0x22), the burning agent ----------------
#
# This is what actually sets ground alight and what carries the KILL bit — the
# only land effect that passes `flags = 3` to the area notification, and so the
# only route by which a spell burns a building down rather than shaking it.
#
# Create `FUN_00512a00`: state 0x21, radius `+0x74 = 3`, life `+0x6c = +0x70 =
# 0xc0`. Think `FUN_00512a60 @0x512a60`, per turn:
#
#   centre cell (0x512b55):
#       [+0xa] = min(255, [+0xa] + 8)          ; the burn byte
#       [+0x4] = min(1024, [+0x4] + 1)         ; burning ground RISES
#       [+0xd] = 0x80 ; flags |= 0x4000000 | 0x8000000
#       FUN_0044ddf0(coord, 3, 1)              ; dirty a 7x7
#       FUN_0044f2f0(3, coord, 0, owner)       ; <-- SHAKE **and KILL**
#
#   then every cell of the (2r+1)^2 block:
#       if ([+0xa] > 0xc4)  [+0x4] += 10 (cap 1024), mark alight, and on a
#                           1-in-128 roll spawn a decorative flame (0x2b/0x40)
#       if ([+0xa] > 0x9f)  FUN_0044f2f0(3, thiscell, 0, owner)   ; 0x512f56
#
# So the kill bit lands on every cell already burning above 159, which is how
# one agent burns a whole crater's worth of huts. Only TWO sites in the binary
# create subtype 34: Volcano at phase 30 (0x50e95b) and Earthquake (0x50df61).
# Firestorm does NOT — see docs/formats/spell-damage.md 7.
const FIRE_TURNS := 192          # `+0x6c = +0x70 = 0xc0` in the create
const FIRE_RADIUS := 3           # `+0x74 = 3`
const FIRE_CENTRE_BURN := 8      # an add of 8   at 0x512b65
const FIRE_CENTRE_RISE := 1      # an increment   at 0x512b7c
const FIRE_ALIGHT_MIN := 0xc4    # an unsigned compare of +0xa with 0xc4, at-or-below skips, at 0x512c2d
const FIRE_KILL_MIN := 0x9f      # an unsigned compare of +0xa with 0x9f, at-or-below skips, at 0x512f43
const FIRE_SPREAD_RISE := 10     # an add of 0xa at 0x512d4b
const FIRE_DEATH_COOL := 8       # `sub 8` above 0x7f per COOLING turn, 0x513024
const FIRE_FX_SPLAT := 0x40      # effect 64, the lava splat (0x512d00)
const FIRE_FX_SPLASH := 0x2b     # effect 43, the splash (0x512d04)
const FIRE_COOL_TURNS := 16     # a store of 0x10 to +0x70 entering phase 1, 0x512aab
const FIRE_ALT_CAP := 1024
const FIRE_FLOW_SHED := 2        # a flowing cell loses 2 (0x512d..)
const FIRE_FLOW_GAIN := 4        # ...its lowest neighbour gains 4
const FIRE_FLOW_BURN := 0x20     # ...and 0x20 of burn
const FIRE_VOLUME_OUT := 8       # `+0x76 -= 8` for every cell that acts
const FIRE_VOLUME_IN := 0x18     # `+0x76 += 0x18` for the neighbour
const FIRE_VOLUME_MAX := 0x20000 # the phase ends past this volume

# Land Bridge (create 0x509c10 case 0x17, think 0x50ee00, worker 0x50ecc0).
# Both numbers are constant.dat's, patched over the compiled defaults.
const BRIDGE_DURATION := 64      # P3CONST_LAND_BRIDGE_DURATION
const BRIDGE_MAX_CHANGE := 256   # P3CONST_LAND_BRIDGE_MAX_CHANGE
const BRIDGE_MIN_ALT := 90       # a compare against 0x5a — the ramp never sits in the sea
const BRIDGE_BAND := [-1, 0, 1, 2]   # the 4 cells laid across the direction
# The worker drops one dust puff (effect 7/3) on EVERY band cell it visits,
# every turn, before it decides whether the cell moves at all
# (0x4ed8a0(7, 3, owner, &corner) at 0x50ed3e), and cuts the puff's
# create life of 4 to 2 (a 16-bit store of 2 to +0x6c at 0x50ed4a). Re-laid each
# turn, that is the grid of white dots that covers a bridge while it rises
# (docs/formats/land-bridge-dust.md).
const BRIDGE_DUST_LIFE := 2
const QUAKE_DUST_LIFE := 4       # Earthquake's caller forces 4 (0x50dcd4 site)
# Effect 3's climb: +10 altitude units per phase-1 turn and never a fall
# (movement class 10, set at 0x50bfad; the ballistic step 0x4e7a80 run from
# the think 0x50bd70). Measured by running the engine's own create 0x50bf60
# and think in Unicorn: z, z+10, z+20, ... over flat ground at 0 and 300, and
# from a z 300 above the ground alike — so a puff left in the air by the
# quake's drop STAYS in the air. Phase 2 (model 4, the dispatcher's inline
# case 0x50a7a0) runs the same step, so it keeps climbing for its 3 turns
# (decodes/effect_flight.md, the `effect_flight` and `post_fire` oracles).
const DUST_RISE := 10
const DUST_TAIL_TURNS := 3       # FUN_0050beb0(thing, 4, ...): +0x6c = 3


# The puff's height turn by turn, index 0 = the turn it is created (DECODED,
# docs/engine/decodes/turn_order.md rule 3): the puff is made inside the
# Earthquake effect's think, i.e. DURING the main pass, and FUN_004ed8a0 links
# it at the HEAD of the live list, behind the walker — and effect 3's enter
# (FUN_004ed640 -> FUN_0050a740) is a bare `ret`, so no think runs inline. Its
# first think, and so its first rise, is the NEXT turn. The phase-1 think
# 0x50bd70 rises (0x4e7a80) BEFORE it counts the life down, so the think that
# hands over to phase 2 (0x50beb0) has risen too, and phase 2 keeps rising
# (model 4's think 0x50a7a0 runs 0x4e7a80 before its count; its third think
# deletes it undrawn):
#     [z, z + r, ..., z + r*(life-1)]  phase 1 as drawn,
#     [z + r*life, .., z + r*(life+2)] phase 2 as drawn.
# The post_fire oracle shows the same shape for the Guard Post's puff (its r
# is its speed); test_spells1 holds this to it.
static func dust_rise_seq(z: int, life: int, rise := DUST_RISE) -> Array:
	var out: Array = []
	for k in range(life + DUST_TAIL_TURNS):
		out.append(z + rise * k)
	return out


# --- The engine's random number generator ------------------------------------
#
# `DAT_0089d178`, read/written inline everywhere:
#     v = seed*0x24a1 + 0x24df ; out = v >> 13 ; seed = out | (v << 19)
# — a multiplicative step followed by a rotate-right-13. Reproducing it
# exactly is what makes Erosion and Earthquake testable at all: both pick
# cells and jitter with it, so a hand-rolled RNG would give a spell that can
# only be eyeballed.
var seed: int = 0x1234abcd
var buildings = null             # sim/Buildings.gd — the Earthquake pulse (0x50da78)


# Returns the WHOLE rotated word, which is also the new seed — every engine
# site reads it back that way (a rotate right by 0xd of the stack copy, then a reload of it,
# e.g. 0x4d59e0). This returned `v >> 13`, the low 19 bits, until the x86
# oracle caught it (2026-10-12): identical under any `& mask` narrower than
# 2^19, different under every `%`, which is how the spawn health roll, the
# Firestorm spread and the combat throws all use it.
func rand() -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return seed


# --- Running effects ---------------------------------------------------------
#
# One dictionary per live effect, advanced by turn(). "Turn" means the
# engine's ~12 fps game turn, which is Main's simulation step.
var active: Array = []

# Cells written since the last turn(), so the caller can mark chunks dirty.
var _touched := {}

# What the RENDER layer owes an effect this turn, drained by Main after turn().
# One dictionary each, and every one of them is something the engine's own
# handler does at that point in the effect's life:
#   {"kind": "splat", "x", "y", "ox", "oy"}  Volcano's lava blob (effect 64)
#   {"kind": "dust",  "x", "y", "life"[, "z"]}  effect 3, the dust puff:
#                                            Earthquake's rift (z = the
#                                            PRE-DROP altitude) and Land Bridge
#   {"kind": "sfx",   "event"}               a decoded sound event id
var fx: Array = []

# The engine's AREA NOTIFICATIONS raised this turn — every `FUN_0044f2f0` call
# a live effect made — drained by Main into sim/Buildings.gd and sim/People.gd.
# Keeping them as data rather than calling across modules is what preserves the
# engine's own split: the deform side only ever raises a flag, and the thing
# standing on the ground decides for itself (docs/formats/spell-damage.md).
#
#   {"kind": "notify", "flags", "cx", "cy", "r", "owner"}
#       flags bit 0 = "your ground moved", bit 1 = "die". Radius in CELLS, and
#       the block is SQUARE, (2r+1)^2 — not a disc (0x44f370).
#   {"kind": "erupt", "cx", "cy", "back", "span", "owner"}
#       Volcano's explicit one-shot sweep, which is NOT a notification: it puts
#       buildings straight into state 3 and people straight into the die bit.
var notices: Array = []

# The screen-shake amplitude asked for this turn, in world position units —
# `0x89ce82`, combined with max() across every live effect exactly as the
# engine's `if ([0x89ce82] < eax)` does. Main hands it to sim/CamShake.gd.
var shake_amp := 0


func is_busy() -> bool:
	return not active.is_empty() or not rocks.is_empty() or not fireballs.is_empty()


# --- VOLCANO ROCKS ------------------------------------------------------------
#
# Scenery 5/13 things the Volcano throws out of its crater, one a game turn at
# elapsed 105..130 (docs/engine/spells.md "Volcano ROCKS", sim/VolcanoRock.gd,
# held by the `volcano_rock` oracle fixture). They outlive the spell: a rock
# rests 128 turns and is deleted, or sinks if it lands in the sea — and one on
# ground that is steep everywhere never rests at all. Each is a Dictionary the
# renderer reads (x, y, z, sprite, state) plus an "id".
var rocks: Array = []
var _rock_id := 0

# The rocks' steer point (+0x57/+0x59/+0x5b): (0, 0, 0) in LEVEL-FILE
# coordinates, i.e. the file's origin corner, which in this game's frame is
# the recentre shift in cells. Main sets it once the world is loaded.
var rock_target := Vector3i.ZERO


func set_file_origin(shift: Vector2i) -> void:
	rock_target = Vector3i((shift.x * UNITS_PER_CELL) & 0xffff,
		(shift.y * UNITS_PER_CELL) & 0xffff, 0)


# One rock thrown by the volcano at engine point (vx, vy), altitude vz.
func spawn_rock(w, vx: int, vy: int, vz: int) -> Dictionary:
	var s := {"seed": seed}
	var sp := VolcanoRock.spawn_point(s, vx, vy)
	var d := VolcanoRock.create(w, s, int(sp["x"]), int(sp["y"]), vz, rock_target)
	seed = int(s["seed"])
	_rock_id += 1
	d["id"] = _rock_id
	d["order"] = ThingOrder.stamp()
	d["link"] = ThingOrder.link_stamp()   # FUN_004ee470: the head of its cell's list
	d["px"] = int(d["x"])
	d["py"] = int(d["y"])
	d["pz"] = int(d["z"])
	rocks.append(d)
	return d


# --- VOLCANO FIREBALLS --------------------------------------------------------
#
# Shot things 8/7 (small) and 8/8 (big) the Volcano throws while its phase is
# 35..59 (docs/engine/spells.md "Volcano FIREBALLS", sim/VolcanoFireball.gd,
# held by the `volcano_fireball` oracle fixture). Every landing is a stunning
# Blast shockwave owned by the caster plus a BURN_CELL_OBSTACLES on its cell,
# posted as the `fireball_shock` / `burn_cell` notices Main turns into
# Shockwave.spawn and SceneryFire.ignite_cell. Each is a Dictionary the
# renderer reads (x, y, z, px/py/pz, sub, sprite) plus an "id".
var fireballs: Array = []
var _fireball_id := 0
const SND_FIREBALL := VolcanoFireball.SND_CREATE   # the shot create, 0x4bc646
const SND_FB_SHOCK := 0xa1           # the shockwave create (0x50b6d9)
const SND_FB_BURST := 0xb2           # effect 62/63's create (0x50a258)


# The volcano's fireball block for one turn (0x50e353..0x50e48b).
func spawn_fireballs(e: Dictionary, phase: int) -> Array:
	var s := {"seed": seed}
	var made: Array = VolcanoFireball.spawn(s,
		int(e.cx) * UNITS_PER_CELL + UNITS_PER_CELL / 2,
		int(e.cy) * UNITS_PER_CELL + UNITS_PER_CELL / 2,
		int(e.get("z", 0)), phase, int(e.get("owner", -1)))
	seed = int(s["seed"])
	for d in made:
		_fireball_id += 1
		d["id"] = _fireball_id
		d["px"] = int(d["x"])
		d["py"] = int(d["y"])
		d["pz"] = int(d["z"])
		# A thing created during the pass is linked at the HEAD of the list
		# (0x4ed9c0) and the pass walks on from where it is, so a new shot
		# first steps next turn (DECODED, docs/engine/decodes/turn_order.md §1).
		d["fresh"] = true
		d["order"] = ThingOrder.stamp()
		fireballs.append(d)
		fx.append({"kind": "sfx", "event": SND_FIREBALL})
	return made


# One fireball's step (model 7's per-turn, FUN_004bc660). A shot made this
# turn is not in the walk's snapshot; "fresh" is kept for the renderer's lerp
# bookkeeping and cleared on its first think.
func _fireball_think(w, d: Dictionary) -> void:
	d["fresh"] = false
	d["px"] = int(d["x"])
	d["py"] = int(d["y"])
	d["pz"] = int(d["z"])
	for ef in VolcanoFireball.step(w, d):
		_fireball_effect(ef)


func _fireball_effect(ef: Dictionary) -> void:
	var x := int(ef["x"])
	var y := int(ef["y"])
	match int(ef["sub"]):
		VolcanoFireball.FX_SHOCK:
			notices.append({"kind": "fireball_shock", "x": x, "y": y,
				"owner": int(ef["owner"])})
			fx.append({"kind": "sfx", "event": SND_FB_SHOCK})
		VolcanoFireball.FX_BURN:
			notices.append({"kind": "burn_cell", "cx": (x >> 9) & 127,
				"cy": (y >> 9) & 127})
		VolcanoFireball.FX_BURST_SMALL, VolcanoFireball.FX_BURST_BIG:
			fx.append({"kind": "fb_burst", "x": x, "y": y, "z": int(ef["z"]),
				"big": int(ef["sub"]) == VolcanoFireball.FX_BURST_BIG})
			fx.append({"kind": "sfx", "event": SND_FB_BURST})
		_:
			# 7/3 smoke or 7/66 cloud: a trail puff (life 0) or the landing's.
			fx.append({"kind": "fb_puff", "x": x, "y": y, "z": int(ef["z"]),
				"cloud": int(ef["sub"]) == VolcanoFireball.FX_CLOUD,
				"trail": int(ef["life"]) == 0, "k": int(ef["sprite_add"])})


# One rock's think (the type-5 think, FUN_004a6480). "px/py/pz" keep the
# previous turn's point for the renderer's lerp. True when the rock is gone.
func _rock_think(w, d: Dictionary) -> bool:
	d["px"] = int(d["x"])
	d["py"] = int(d["y"])
	d["pz"] = int(d["z"])
	var s := {"seed": seed}
	var gone: bool = VolcanoRock.think(w, d, s)
	seed = int(s["seed"])
	# FUN_004ee580 relinks on a CELL change only (mover.md 6.2): the order the
	# shockwave meets a rock among the cell's other things.
	if ((int(d["x"]) ^ int(d["px"])) | (int(d["y"]) ^ int(d["py"]))) & 0xfe00 != 0:
		d["link"] = ThingOrder.link_stamp()
	return gone


# Every thing this file owns, as [kind, record], in the order the engine's main
# pass reaches them: newest first by creation serial (sim/ThingOrder.gd; the
# perturbation switch NEWEST_FIRST flips it). A record from before serials were
# kept (an old save) is given one now, in its list's order.
func _walk_order() -> Array:
	var items: Array = []
	for pair in [["a", active], ["r", rocks], ["f", fireballs]]:
		for e in pair[1]:
			if not e.has("order"):
				e["order"] = ThingOrder.stamp()
			items.append([pair[0], e])
	items.sort_custom(func(p, q): return int(p[1]["order"]) < int(q[1]["order"]))
	return ThingOrder.newest_first(items)


# Start a spell. (tx, ty) is the target cell; (sx, sy) the caster's cell,
# which only Land Bridge reads (it ramps from the target back to the shaman).
# Returns false for a spell this file does not implement.
func cast(w, spell: String, tx: int, ty: int, sx: int = -1, sy: int = -1,
		owner: int = -1) -> bool:
	if not BOOK.has(spell):
		return false
	tx = PopWorld.wrapc(tx)
	ty = PopWorld.wrapc(ty)
	# `owner` is the casting tribe, `thing[+0x2f]`. Everything that passes the
	# kill bit hands it on so the caster's own shaman can be spared and the kill
	# credited (FUN_004da0d0); -1 is the engine's "nobody".
	var e := {"spell": spell, "cx": tx, "cy": ty, "sx": sx, "sy": sy,
		"owner": owner, "turn": 0, "done": false, "order": ThingOrder.stamp()}
	match spell:
		"flatten":
			e["life"] = FLATTEN_TURNS
			e["radius"] = FLATTEN_R0
			e["grow"] = FLATTEN_GROW
			# Fixed at CREATION from the terrain as it stands, like the
			# reincarnation site's flatten (0x5126a0 stores it in +0x76).
			e["target"] = flatten_target(w, tx, ty)
		"erode":
			e["life"] = ERODE_TURNS
		"quake":
			e["life"] = QUAKE_TURNS
			e["dir"] = rand() & 3
		"volcano":
			e["life"] = VOLCANO_TURNS
			# The volcano thing's own `+0x41`, which its think never rewrites:
			# every rock it throws starts at this altitude (0x50e2c4).
			e["z"] = Phys.ground_at(w, tx * UNITS_PER_CELL + UNITS_PER_CELL / 2,
				ty * UNITS_PER_CELL + UNITS_PER_CELL / 2) if w != null else 0
		"landbridge":
			e["life"] = 0        # this one counts UP, like the engine's +0x6c
			e["ready"] = false
		"firestorm":
			e["life"] = firestorm_duration
			e["sub"] = 0
	active.append(e)
	return true


# Advance every live effect by one GAME TURN. Returns the regions whose
# terrain moved, as Vector3i(cx, cy, radius) — compacted into 8x8 blocks so a
# 200-cell edit does not become 200 _mark_dirty calls.
func turn(w) -> Array:
	_touched.clear()
	fx.clear()
	notices.clear()
	shake_amp = 0
	# THE ENGINE'S ORDER (docs/engine/decodes/turn_order.md §1, DECODED;
	# docs/engine/decodes/volcano_quake_fire.md §5). Every land effect, every
	# fire agent and effect 40, every rock (5/13) and every fireball (8/7, 8/8)
	# is a thing on the ONE live list [0x890324], head-inserted by
	# FUN_004ed8a0, and the pass walks it head to tail: the NEWEST thing thinks
	# first. So from the turn after phase 30 the Volcano's fire agent thinks
	# BEFORE the Volcano that made it — it reads the flow direction and the
	# burn bytes as the previous turn left them, before this turn's plug raise
	# — and the rocks and fireballs thrown since interleave with both by
	# creation time, which is also the order their game-RNG draws come in.
	# Walk a SNAPSHOT: a thing made during the pass went to the head behind
	# the walker and first thinks next turn.
	for item in _walk_order():
		var kind: String = item[0]
		var e: Dictionary = item[1]
		if kind == "r":
			if _rock_think(w, e):
				e["gone"] = true
			continue
		if kind == "f":
			_fireball_think(w, e)
			continue
		match e.spell:
			"flatten": _flatten_turn(w, e)
			"erode": _erode_turn(w, e)
			"quake": _quake_turn(w, e)
			"volcano": _volcano_turn(w, e)
			"landbridge": _bridge_turn(w, e)
			"fire": _fire_turn(w, e)
			"rift40": _rift40_turn(w, e)
			"firestorm": _firestorm_turn(w, e)
			"meteor": _meteor_turn(w, e)
	active = active.filter(func(e): return not e.done)
	rocks = rocks.filter(func(d): return not bool(d.get("gone", false)))
	fireballs = fireballs.filter(func(d): return not bool(d.get("gone", false)))
	var regions := _dirty_regions()
	# Every altitude that moved this turn announces itself, exactly once per
	# dirty region. The engine notifies radius 1 around each individual write
	# (`FUN_0044fde0`) and radius 2/7/10 around the spell centre for Land
	# Bridge / Volcano / Earthquake; a per-region notice covers the same
	# buildings for a fraction of the calls, and the building judges itself
	# either way — the radius only decides who is ASKED to look.
	for r in regions:
		notices.append({"kind": "notify", "flags": 1, "cx": r.x, "cy": r.y,
			"r": r.z, "owner": -1})
	return regions


# The cells written this turn, grouped into 8x8 blocks and reduced to the
# TIGHT bounding box of each block's own cells.
#
# The tightness is not tidiness — a terrain chunk rebuild costs ~20 ms here, so
# every cell of slop in a region is chunks the renderer rebuilds for nothing.
# Erosion writes one 8x8 patch a turn, twelve turns a second, for five seconds;
# a fixed radius-4 region per block made that six chunks and 118 ms a turn.
func _dirty_regions() -> Array:
	var blocks := {}
	for c in _touched.keys():
		var key := Vector2i(c.x & ~7, c.y & ~7)
		var b: Rect2i = blocks.get(key, Rect2i(c, Vector2i.ZERO))
		blocks[key] = b.expand(c)
	var out: Array = []
	for b in blocks.values():
		var half: Vector2i = (b.size + Vector2i.ONE) / 2
		out.append(Vector3i(b.position.x + half.x, b.position.y + half.y,
			maxi(half.x, half.y)))
	return out


# Distance between two cells in POSITION units, the engine's own way round
# (`FUN_00450370`: square the unit deltas, then a truncating integer sqrt).
# Doing it in cells and scaling afterwards rounds differently at the rim.
static func dist_units(dx: int, dy: int) -> int:
	var ux := dx * UNITS_PER_CELL
	var uy := dy * UNITS_PER_CELL
	return int(sqrt(float(ux * ux + uy * uy)))


# `if ([0x89ce82] < eax) [0x89ce82] = eax` (0x50da6a, 0x50e131) — the screen
# shake is the LOUDEST live effect's, never the sum of them.
func _shake(a: int) -> void:
	if a > shake_amp:
		shake_amp = a


# The per-turn rumble. The engine raises its event on EVERY turn of the effect
# (0x50da2e for Earthquake's 0xad, 0x50e0f7 for Volcano's 0xaf), positioned at
# one of four random offsets from a table at 0x5da060 — a looping bed that its
# mixer keeps voice-limited. Ours is a one-shot sampler, so 120 overlapping
# copies would be noise: we raise it once, on the effect's first turn. DEPARTURE
# — the event ids and the timing of everything else here are the engine's; the
# repeat is not.
func _rumble_once(e: Dictionary, event: int) -> void:
	if int(e.turn) == 1:
		fx.append({"kind": "sfx", "event": event})


func _write(w, gx: int, gy: int, v: int) -> void:
	gx = PopWorld.wrapc(gx)
	gy = PopWorld.wrapc(gy)
	w.set_alt(gx, gy, clampi(v, 0, ALT_CAP))
	_touched[Vector2i(gx, gy)] = true


# =============================================================================
# FLATTEN  —  spell 15 -> effect 31 -> model 31, think 0x512700
# =============================================================================
#
# On create (0x5126a0): 15 turns, target = the ground altitude AT the cast
# point (`FUN_0044e940`, the bilinear ground sampler — at a cell corner that
# is just the cell's altitude), radius budget +0x7a = 0x1400.
#
# Each turn, for every candidate cell within the CURRENT radius:
#     alt += (target - alt) / turns_left            [C truncating division]
# then the radius grows by `budget / turns_left` and the budget shrinks by
# the same, so the disc opens over the first five turns and the whole of it
# converges exactly on the last turn (divisor 1).
#
# The radius test is in POSITION UNITS squared (`FUN_00450450`), which is why
# it is written that way here rather than in cells.
static func flatten_target(w, cx: int, cy: int) -> int:
	return w.get_alt(cx, cy)


static func flatten_radius_on_turn(t: int) -> int:
	# The engine keeps radius and budget as running state; this reproduces
	# them for a test that wants turn t's radius (t is 1-based).
	var r := FLATTEN_R0
	var grow := FLATTEN_GROW
	var life := FLATTEN_TURNS
	for i in range(t - 1):
		var step: int = grow / life
		r += step
		grow -= step
		life -= 1
	return r


func _flatten_turn(w, e: Dictionary) -> void:
	var life: int = e.life
	var r: int = e.radius
	var r2: int = r * r
	var target: int = e.target
	for o in Idle.walk(0, FLATTEN_RINGS, 0):
		var dx: int = o.x
		var dy: int = o.y
		var d2 := (dx * dx + dy * dy) * UNITS_PER_CELL * UNITS_PER_CELL
		if d2 > r2:
			continue
		var a: int = w.get_alt(e.cx + dx, e.cy + dy)
		if a == target:
			continue
		_write(w, e.cx + dx, e.cy + dy, a + (target - a) / life)
	# The sparkle field (0x5128ce..0x51297b, sim/FlattenSparkles.gd): on this
	# think the 32 heads drop their SMALL_SPARKLE trail copies and move; on the
	# last (+0x6c reaching 0) they are destroyed with the effect. Main draws it.
	if not e.has("fx_id"):
		_flatten_fx_seq += 1
		e["fx_id"] = _flatten_fx_seq
	fx.append({"kind": "flatten_sparkles", "id": int(e.fx_id), "cx": int(e.cx),
		"cy": int(e.cy), "turn": int(e.turn) + 1, "z": target, "last": life <= 1})
	var step: int = e.grow / life
	e["radius"] = r + step
	e["grow"] = int(e.grow) - step
	e["life"] = life - 1
	e["turn"] = int(e.turn) + 1
	if e.life <= 0:
		e["done"] = true


# =============================================================================
# EROSION  —  spell 10 -> effect 23 -> model 24, think 0x50ff30
# =============================================================================
#
# 64 turns. Each turn picks a cell within ~2 of the target and runs ONE pass
# of `FUN_004983a0` — a real hydraulic-erosion solver — over the 8x8 cell box
# around it.
#
# The jitter is `(rand & 7) - 4` added to the engine's HALF-CELL coordinate,
# so in whole cells it is `((rand & 7) >> 1) - 2`.
func _erode_turn(w, e: Dictionary) -> void:
	e["life"] = int(e.life) - 1
	e["turn"] = int(e.turn) + 1
	if e.life <= 0:
		e["done"] = true
		return
	var dx: int = ((rand() & 7) >> 1) - 2
	var dy: int = ((rand() & 7) >> 1) - 2
	erode_box(w, e.cx + dx, e.cy + dy, ERODE_BOX_R, self)


# One pass of the engine's erosion solver over the `2*r` x `2*r` cell box whose
# top-left corner is (cx - r, cy - r). `rng` supplies rand(); pass null for a
# deterministic pass with the jitter pinned at 1.0.
#
# Everything is 16.16 fixed point, as in the original: heights are `alt << 16`.
static func erode_box(w, cx: int, cy: int, r: int, rng) -> void:
	var n := 2 * r
	var x0 := cx - r
	var y0 := cy - r
	var h := PackedInt64Array()       # 16.16 height
	var slope := PackedInt64Array()   # steepest drop to a neighbour, 16.16
	var down := PackedInt32Array()    # index of that neighbour
	var acc := PackedInt32Array()     # flow accumulated into the cell
	h.resize(n * n); slope.resize(n * n); down.resize(n * n); acc.resize(n * n)

	var maxh: int = -99999
	for j in range(n):
		for i in range(n):
			var k := j * n + i
			var a0: int = w.get_alt(x0 + i, y0 + j)
			var v: int = a0 << 16
			h[k] = v
			if v <= maxh:
				if v < 1:
					h[k] = ERODE_SEA_H * 65536
			else:
				maxh = v
			slope[k] = -1
			down[k] = -1
			acc[k] = 0
	if maxh <= 0:
		return

	# Steepest descent. Neighbour order is the engine's: N W E S NW NE SW SE,
	# with the four diagonals scaled by 1/sqrt(2) before they compete.
	var nb := [Vector2i(0, -1), Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, 1),
		Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(1, 1)]
	for j in range(1, n - 1):
		for i in range(1, n - 1):
			var k := j * n + i
			var best: int = -99999
			var bi := 0
			for t in range(8):
				var o: Vector2i = nb[t]
				var d: int = h[k] - h[(j + o.y) * n + (i + o.x)]
				if t >= 4:
					d = (d * ERODE_DIAG) >> 16
				if d > best:
					best = d
					bi = t
			var o2: Vector2i = nb[bi]
			down[k] = (j + o2.y) * n + (i + o2.x)
			slope[k] = best

	# Flow accumulation, walking the box from its highest cell downward in
	# bands of 2 altitude units so every cell drains before its receiver does.
	var maxacc := 0
	var level := maxh
	var band: int = ERODE_BAND << 16
	while level >= 0:
		var low := level - band
		for j in range(1, n - 1):
			for i in range(1, n - 1):
				var k := j * n + i
				if h[k] <= level and h[k] > low and slope[k] >= 0:
					acc[down[k]] += acc[k] + 1
					maxacc = maxi(maxacc, acc[down[k]])
				maxacc = maxi(maxacc, acc[k])
		level = low

	var recip := 0
	if maxacc > 0:
		recip = 0x100000000 / (maxacc << 16)

	for j in range(1, n - 1):
		for i in range(1, n - 1):
			var k := j * n + i
			if h[k] <= 0 or slope[k] < 0:
				continue
			var flow_cut := 0
			if acc[k] > 1:
				var t2: int = ((acc[k] << 16) * recip) >> 16
				t2 = ((t2 + 0x8000) * slope[k]) >> 16
				t2 = (t2 * ERODE_FLOW_GAIN) >> 16
				flow_cut = (t2 * _jitter(rng)) >> 16
			var slope_cut: int = ((slope[k] * ERODE_SLOPE_GAIN) >> 16)
			slope_cut = (slope_cut * _jitter(rng)) >> 16
			h[k] -= (flow_cut + slope_cut)
			h[down[k]] += (slope_cut * ERODE_DEPOSIT) >> 16

	for j in range(n):
		for i in range(n):
			var k := j * n + i
			if h[k] < 0:
				h[k] = 0
			var a: int = h[k] >> 16
			if a != w.get_alt(x0 + i, y0 + j):
				w.set_alt(x0 + i, y0 + j, clampi(a, 0, ALT_CAP))
				if rng != null:
					rng._touched[Vector2i(PopWorld.wrapc(x0 + i),
						PopWorld.wrapc(y0 + j))] = true


# `(rand & 0x7fff) + 0xc000` — a 0.75..1.25 multiplier in 16.16.
static func _jitter(rng) -> int:
	if rng == null:
		return 0x10000
	return (rng.rand() & 0x7fff) + 0xc000


# =============================================================================
# EARTHQUAKE  —  spell 14 -> effect 26 -> model 15, think 0x50d9a0
# =============================================================================
#
# 120 turns of shaking, but the terrain moves ONCE, on the turn the life
# counter reaches 60. The rift is a 20x10 cell block hanging off ONE of the
# four sides of the cast point, chosen by `rand & 3` when the effect spawns.
# Inside it, every cell within 8 cells of the cast point drops by
#     (4096 - dist_units) * 600 / 4096
# so up to 600 altitude units at the centre, tapering to nothing at the rim.
#
# THE SHAKE IS THE OTHER HALF OF THIS SPELL, and it runs for the whole 120
# turns whether or not the terrain moves. `sim/CamShake.gd` carries the decode;
# the amplitude is read off the DECREMENTED life, as the handler does at
# 0x50da36, so it climbs a quarter-sine to 181 position units at life == 60 —
# the same turn the rift opens — and falls back to nothing.
func _quake_turn(w, e: Dictionary) -> void:
	e["life"] = int(e.life) - 1
	e["turn"] = int(e.turn) + 1
	if e.life <= 0:
		e["done"] = true
		return
	_shake(CamShake.amplitude(int(e.life), QUAKE_TURNS, CamShake.GAIN_QUAKE))
	_rumble_once(e, SND_QUAKE)
	# 0x50da78: every 32nd turn (life & 0x1f == 0) the building pulse.
	if (int(e.life) & 0x1f) == 0 and buildings != null:
		buildings.quake_pulse(int(e.cx), int(e.cy), Callable(self, "rand"), int(e.owner))
	if e.life == QUAKE_RIFT_AT:
		# 0x50dba6: `0x48a050(thing, 0x15, 0)` — LANDSPLIT, at the rift
		# turn and only there.
		fx.append({"kind": "sfx", "event": SND_LANDSPLIT})
		# The strip's terrain classes are read BEFORE the drop (0x50de57 comes
		# after the drop loop in the code but before FUN_0044df40 reclassifies;
		# our classes derive from altitude, so they must be captured first).
		var strip := quake_strip(int(e.cx), int(e.cy), int(e.dir))
		for c in strip:
			c["cls"] = w.terrain_class(int(c["x"]), int(c["y"]))
		quake_rift(w, e.cx, e.cy, e.dir, self)
		_rift_fire(w, e, strip)


# =============================================================================
# EARTHQUAKE'S RIFT FIRE  —  the 10 x 2 strip, effect 40 and the two fire agents
# =============================================================================
#
# DECODED 2026-10-20 (docs/engine/spells.md "the rift-fire STRIP"; 0x50dd51..
# 0x50dfa0, create FUN_005134c0, think FUN_00513570). On the rift turn, after
# the drop, the think walks a 10 x 2 strip centred on the cast cell that
# straddles the fault: one row (column) inside the dropped box, one outside.
const RIFT_STRIP_LONG := 10
const RIFT_STRIP_SHORT := 2
const RIFT_BYTE := 0xc4          # effect 40's create: burn byte := 196 (overwrite)
const RIFT_COOL := 2             # think: byte -= 2 a turn
const RIFT_FLOOR := 0x7f         # below this: set 127 and delete
const RIFT_KILL_ABOVE := 0x9f    # kill bit on its own cell while the byte > 159
const RIFT_FIRE_TURNS := 24      # fire agent +0x70 = trunc(192 / 8)  (0x50df6f)


# The strip's cells in the engine's order (y outer, x inner), each
# {x, y, far} with `far` true on the four cells that can host a fire agent: the
# two ends of the strip's FAR line (the line beyond the fault, per `dir`).
static func quake_strip(cx: int, cy: int, dir: int) -> Array:
	var x0 := cx - 5
	var y0 := cy - 1
	var cols := RIFT_STRIP_LONG
	var rows := RIFT_STRIP_SHORT
	if dir == 1 or dir == 3:
		x0 = cx - 1
		y0 = cy - 5
		cols = RIFT_STRIP_SHORT
		rows = RIFT_STRIP_LONG
	var out: Array = []
	for j in range(rows):
		for i in range(cols):
			var far := false
			match dir:
				0: far = j == 1 and (i == 0 or i == cols - 1)
				2: far = j == 0 and (i == 0 or i == cols - 1)
				1: far = i == 1 and (j == 0 or j == rows - 1)
				_: far = i == 0 and (j == 0 or j == rows - 1)
			out.append({"x": PopWorld.wrapc(x0 + i), "y": PopWorld.wrapc(y0 + j),
				"far": far, "rect": Rect2i(x0, y0, cols, rows)})
	return out


# One effect-40 per non-water strip cell, ONE game-RNG draw per such cell, and
# at most two fire agents (coin flip, burnable ground, a far-line end).
func _rift_fire(w, e: Dictionary, strip: Array) -> void:
	var owner: int = int(e.get("owner", -1))
	for c in strip:
		var flags: int = int(PopWorld.CLASS_FLAGS[int(c["cls"]) & 15])
		if (flags & PopWorld.CLASS_WATER) != 0:
			continue                       # 0x50de65: flat water, nothing
		w.set_burn(int(c["x"]), int(c["y"]), RIFT_BYTE)
		active.append({"spell": "rift40", "cx": int(c["x"]), "cy": int(c["y"]),
			"sx": -1, "sy": -1, "owner": owner, "turn": 0, "done": false,
			"order": ThingOrder.stamp()})
		var r: int = rand()
		if (r & 1) == 0 and (flags & PopWorld.CLASS_COAST) == 0 and bool(c["far"]):
			spawn_fire(int(c["x"]), int(c["y"]), owner, RIFT_FIRE_TURNS)
	if not strip.is_empty():
		var rc: Rect2i = strip[0]["rect"]
		w.scorch_rect(rc.position.x, rc.position.y, rc.size.x, rc.size.y)


# Effect 40, FUN_00513570, from the turn AFTER the rift: while the cell still
# belongs to the fire system the byte cools by 2; below 127 it is set to 127
# and the effect deletes. While the byte is above 159 the effect passes the KILL
# bit on its own cell (turns 1..18), so a person or hut standing on the strip
# dies on the rift's far side without anything "burning" them.
func _rift40_turn(w, e: Dictionary) -> void:
	e["turn"] = int(e.turn) + 1
	var cx: int = int(e.cx)
	var cy: int = int(e.cy)
	var b: int = w.get_burn(cx, cy)
	if b == 0:
		e["done"] = true                   # the cell was handed back; nothing to cool
		return
	b -= RIFT_COOL
	if b < RIFT_FLOOR:
		b = RIFT_FLOOR
		e["done"] = true
	w.set_burn(cx, cy, b)
	if b > RIFT_KILL_ABOVE:
		notices.append({"kind": "notify", "flags": 2, "cx": cx, "cy": cy, "r": 0,
			"owner": int(e.get("owner", -1))})


# The rift box for a direction, as (x0, y0, cols, rows) offsets from the cast
# cell. Straight out of the four-case switch at 0x50dcf0.
static func quake_box(dir: int) -> Rect2i:
	match dir:
		0: return Rect2i(-QUAKE_LONG / 2, -QUAKE_SHORT, QUAKE_LONG, QUAKE_SHORT)
		1: return Rect2i(0, -QUAKE_LONG / 2, QUAKE_SHORT, QUAKE_LONG)
		2: return Rect2i(-QUAKE_LONG / 2, 0, QUAKE_LONG, QUAKE_SHORT)
		_: return Rect2i(-QUAKE_SHORT, -QUAKE_LONG / 2, QUAKE_SHORT, QUAKE_LONG)


static func quake_rift(w, cx: int, cy: int, dir: int, sink) -> void:
	var b := quake_box(dir)
	for j in range(b.size.y):
		for i in range(b.size.x):
			var gx := cx + b.position.x + i
			var gy := cy + b.position.y + j
			var d := dist_units(PopWorld.wrap_delta(cx, gx),
				PopWorld.wrap_delta(cy, gy))
			if d >= QUAKE_REACH:
				continue
			var drop: int = (QUAKE_REACH - d) * QUAKE_DROP / QUAKE_REACH
			var a: int = w.get_alt(gx, gy)
			if sink != null:
				# One type-7 subtype-3 puff per rift cell — `call
				# 0x4ed8a0(7, 3, owner, &pos)` at 0x50dcd4, with the caller
				# forcing `word [eax+0x6c] = 4` over the create's own 4.
				#
				# `z` is the altitude the puff is MADE at: the ground at the
				# cell's corner sampled at 0x50dcba, BEFORE this cell's drop
				# lands at 0x50dd0b — so the puffs hang where the surface
				# WAS, up to 600 above the new floor at the centre, a dome of
				# dust over the hole rather than a lattice of dots on its
				# floor (render: Main._spawn_dust_puff). The create's snap
				# (0x50bf72, z = max(z, ground)) is a no-op here, the ground
				# still being the pre-drop one.
				sink.fx.append({"kind": "dust", "life": QUAKE_DUST_LIFE,
					"x": PopWorld.wrapc(gx), "y": PopWorld.wrapc(gy),
					"z": a})
				sink._write(w, gx, gy, a - drop)
			else:
				w.set_alt(PopWorld.wrapc(gx), PopWorld.wrapc(gy),
					clampi(a - drop, 0, ALT_CAP))


# =============================================================================
# VOLCANO  —  spell 16 -> effect 15 -> model 16, think 0x50e060
# =============================================================================
#
# 160 turns; the mountain grows over elapsed turns 81..139 (59 of them). The
# target profile, by distance from the cast point in position units:
#
#     d <  640   crater floor, altitude 1
#     d <= 1280  the inner wall: 1024 * cos((1280-d) * PI/1280)  — the engine
#                reads a 16.16 quarter-cosine table at 0x5de5e8 and takes
#                `(entry * 1024) >> 16`; the closed form below reproduces its
#                first sixteen entries exactly (65536 65535 65534 65533 65531
#                65528 65524 65520 65516 65511 65505 65498 65491 65483 65475
#                65466 — all `floor(65536*cos(i*PI/1024))`).
#     d <  2560  the outer slope: (2560 - d) * 1024 / 1280, RAISE ONLY
#     d >= 2560  untouched
#
# Each turn every cell moves `(target - alt) / (60 - phase)` toward it, so the
# cone converges exactly on the last turn.
static func volcano_target(d: int) -> int:
	if d >= VOLCANO_OUTER:
		return -1                     # outside the spell
	var t := d - VOLCANO_RIM
	if t < 0:
		if -t > VOLCANO_CRATER:
			return 1                  # the caldera floor
		var idx: int = (-t * 1024) / VOLCANO_RIM
		var cosv := int(floor(65536.0 * cos(float(idx) * PI / 1024.0)))
		return (cosv * 1024) >> 16
	return (VOLCANO_RIM - t) * 1024 / VOLCANO_RIM


func _volcano_turn(w, e: Dictionary) -> void:
	e["life"] = int(e.life) - 1
	e["turn"] = int(e.turn) + 1
	if e.life <= 0:
		e["done"] = true
		return
	# The shake runs for the WHOLE 160 turns, including the 80 before any
	# ground moves — the mountain is heard coming. Half an earthquake's
	# amplitude, and that halving is one nibble in the exe (a shift left by 7
	# against a shift left by 8); see sim/CamShake.gd.
	_shake(CamShake.amplitude(int(e.life), VOLCANO_TURNS, CamShake.GAIN_VOLCANO))
	_rumble_once(e, SND_VOLC_START)
	var elapsed: int = VOLCANO_TURNS - int(e.life)
	if elapsed == VOLCANO_FIRST - 1:
		# 0x50e157: `0x48a050(thing, 0xb0, 0)` on the turn the cone starts.
		fx.append({"kind": "sfx", "event": SND_VOLC_RISE})
	if elapsed < VOLCANO_FIRST or elapsed >= VOLCANO_LAST:
		return
	var phase := elapsed - 80          # 1..59
	var divisor := 60 - phase          # 59..1
	for dy in range(-VOLCANO_BOX, VOLCANO_BOX):
		for dx in range(-VOLCANO_BOX, VOLCANO_BOX):
			var d := dist_units(dx, dy)
			var target := volcano_target(d)
			if target < 0:
				continue
			var a: int = w.get_alt(e.cx + dx, e.cy + dy)
			# Inside the rim the ground is CARVED as well as raised; outside
			# it, the spell only ever builds up.
			if d >= VOLCANO_RIM and a >= target:
				continue
			if a == target:
				continue
			_write(w, e.cx + dx, e.cy + dy, a + (target - a) / divisor)
	# One ROCK a turn while phase is 25..50 (elapsed 105..130, 26 of them), from
	# the tail of the cone loop (0x50e2a2..0x50e34b) — before the lava's own
	# draws, which come after the loop.
	if phase >= VolcanoRock.SPAWN_FIRST and phase <= VolcanoRock.SPAWN_LAST:
		spawn_rock(w, int(e.cx) * UNITS_PER_CELL + UNITS_PER_CELL / 2,
			int(e.cy) * UNITS_PER_CELL + UNITS_PER_CELL / 2, int(e.get("z", 0)))
	# Then the FIREBALLS (0x50e353..0x50e48b, the block between the rock and
	# the splat): phase 35..70 by its own gate, so 35..59 here, ~28 shots.
	spawn_fireballs(e, phase)
	# The lava runs AFTER the cone, as it does in the handler (0x50e64b sits
	# past the cone loop), so the molten plug wins the crater floor the cone
	# just carved.
	_volcano_lava(w, e, phase)


# The molten plug, 0x50e64b onward. `phase` is the handler's `ebp`, 1..59; the
# lava only starts at 30 and the level it fills to climbs linearly from there.
#
# The engine's own ring walk is (-1,+1) (0,+1) (+1,+1) (+1,0) (+1,-1) (0,-1)
# (-1,-1) (-1,0) and then the CENTRE as the ninth entry, which is why the
# centre takes the +10 first and can then take the +16 as well: it is in both
# the standalone write and the loop. Reproduced rather than tidied, because the
# doubled centre is the difference between the plug's middle saturating a
# couple of turns early and not.
func _volcano_lava(w, e: Dictionary, phase: int) -> void:
	if phase < VOLCANO_LAVA_FROM:
		return
	if phase == VOLCANO_LAVA_FROM:
		# The single turn the lava starts, and both of these fire exactly once:
		# the explicit 6x6 sweep (0x50e552) and the ONE burning agent that will
		# carry the kill bit for the rest of the eruption (0x50e95b).
		notices.append({"kind": "erupt", "cx": int(e.cx), "cy": int(e.cy),
			"back": VOLCANO_ERUPT_BACK, "span": VOLCANO_ERUPT_SPAN,
			"owner": int(e.get("owner", -1))})
		spawn_fire(int(e.cx), int(e.cy), int(e.get("owner", -1)))
	if phase >= VOLCANO_SPLAT_FROM:
		# One lava blob a turn, at a random point within half a cell of the
		# crater (0x50e490: radius `(rand & 0x7f) * 2` units at a `rand & 0x7ff`
		# angle, so it lands on the ground the create then samples).
		var r: float = float((rand() & VOLCANO_SPLAT_JITTER) * 2) / float(UNITS_PER_CELL)
		var ang: float = float(rand() & 0x7ff) / 2048.0 * TAU
		fx.append({"kind": "splat", "x": int(e.cx), "y": int(e.cy),
			"ox": r * cos(ang), "oy": r * sin(ang)})
	var q: int = phase - VOLCANO_LAVA_FROM          # 0..29
	var flow: int = VOLCANO_LAVA_TOP * q / VOLCANO_LAVA_SPAN
	w.add_burn(e.cx, e.cy, VOLCANO_BURN_CENTRE)
	_touched[Vector2i(PopWorld.wrapc(e.cx), PopWorld.wrapc(e.cy))] = true
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var gx: int = e.cx + dx
			var gy: int = e.cy + dy
			if w.get_alt(gx, gy) >= flow:
				continue
			# The byte first, then the altitude: the engine's `+= 0x10` lands
			# on the relief the TERRAIN system last wrote, which predates this
			# turn's raise (nothing in the lava loop recomputes it).
			w.add_burn(gx, gy, VOLCANO_BURN_RING)
			_write(w, gx, gy, flow)


# =============================================================================
# FIRE  —  effect type 7 subtype 34 (0x22), create 0x512a00, think 0x512a60
# =============================================================================
#
# Not a spell: nothing casts it. Volcano and Earthquake create it, and it is
# the ONLY thing in the land-effect chain that passes the kill bit. See the
# constants block above for the decoded per-turn body.

# Start a burning agent. `active` carries it like any other effect, so it lives
# and dies on the same turn clock.
var firestorm_duration := 220          # P3CONST_FIRESTORM_DURATION; Main sets it


func _firestorm_turn(w, e: Dictionary) -> void:
	if not e.has("ux"):
		# The effect stands where the shot landed: the target cell's CENTRE in
		# the ENGINE frame (cell c spans [c*512, c*512 + 512); sim/Shockwave.gd
		# and the people's px use the same frame, and Main spawns Blast's and
		# Lightning's shockwaves at c*512 + 256). This was `cx * 512`, the
		# cell's corner, which put the whole carpet half a cell off on both
		# axes (WP07-01, 2026-10-27).
		e["ux"] = int(e["cx"]) * UNITS_PER_CELL + UNITS_PER_CELL / 2
		e["uy"] = int(e["cy"]) * UNITS_PER_CELL + UNITS_PER_CELL / 2
	var m := firestorm_step(e, Callable(self, "rand"),
		func(x: int, y: int) -> int: return Phys.ground_at(w, x, y) if w != null else 0)
	if m.is_empty():
		return
	_meteor_id += 1
	var x := int(m["x"])
	var y := int(m["y"])
	active.append({"spell": "meteor", "id": _meteor_id, "order": ThingOrder.stamp(), "owner": e.get("owner", -1),
		"cx": (x >> 9) & 127, "cy": (y >> 9) & 127, "sx": -1, "sy": -1, "turn": 0,
		"done": false,
		"pos": Vector3i(x, y, FIRESTORM_TOP), "prev": Vector3i(x, y, FIRESTORM_TOP),
		"dest": Vector3i(x, y, int(m["to_z"]))})
	fx.append({"kind": "sfx", "event": SND_METEOR})


# FUN_00511640, one think of the Firestorm effect, held to the exe turn by turn
# by the `firestorm_think` oracle (tools/oracle_cases.py). `e` carries "life"
# (+0x6c, a word), "sub" (+0x2d) and the effect's own position "ux"/"uy"
# (+0x3d/+0x3f, ENGINE units). Returns {} or the meteor it makes —
# {"x", "y"}: its start and landing point (z 0x4b0 down to "to_z").
#   life -= 1; at 0 the effect is deleted (e.done)   0x51164b..0x511655
#   sub 0: sub = 1 and nothing else                  0x511673
#   sub 1 and (life & 3) == 0: one meteor            0x511680 (a test of al against 3)
#   sub >= 2: nothing
# Each offset is a draw of the game RNG (x first): the WHOLE rotated word
# divided UNSIGNED by 0xc00, less 0x600, added as a 16-bit word, so the carpet
# wraps the torus. The destination z is ground(x, y) - 0x14, as a word.
static func firestorm_step(e: Dictionary, rng: Callable, ground: Callable) -> Dictionary:
	var life := (int(e["life"]) - 1) & 0xffff
	e["life"] = life
	if life == 0:
		e["done"] = true
		return {}
	var sub := int(e.get("sub", 0))
	if sub == 0:
		e["sub"] = 1
		return {}
	if sub != 1 or (life & 3) != 0:
		return {}
	var x := (int(e["ux"]) + int(rng.call()) % FIRESTORM_SPREAD - FIRESTORM_HALF) & 0xffff
	var y := (int(e["uy"]) + int(rng.call()) % FIRESTORM_SPREAD - FIRESTORM_HALF) & 0xffff
	var to_z := Phys.s16(int(ground.call(x, y)) - FIRESTORM_SINK)
	return {"x": x, "y": y, "to_z": to_z}


# FUN_004bb440's flight, in the engine's own arithmetic (sim/ShotFlight.gd,
# held to the `shot_trail` oracle): straight at the landing point, 0xfa a turn,
# never under the ground; on the arrival turn the head is parked on the
# destination (raised to the ground), the landing (0x4bb290 -> effect 28) runs
# and the tail and the FIRESTORM_SMOKE companion die; the NEXT turn deletes it
# (phase 2), so the head is drawn on the landing point for one turn ("landed").
# `e.flight` also carries the four trail puffs and the companion for the draw.
func _meteor_turn(w, e: Dictionary) -> void:
	if not e.has("flight"):
		e["flight"] = ShotFlight.make(e["pos"], e["dest"], ShotFlight.METEOR_FLAGS,
			ShotFlight.METEOR_SPEED)
	var ground := func(x: int, y: int) -> int:
		return Phys.ground_at(w, x, y) if w != null else 0
	var r: Dictionary = ShotFlight.turn(e["flight"], ground, Callable(self, "rand"))
	e["prev"] = e["flight"]["prev"]
	e["pos"] = e["flight"]["pos"]
	e["light_on"] = bool(r["light"])
	if bool(r["arrived"]):
		e["landed"] = true
		_meteor_land(w, e)
	if bool(r["gone"]):
		e["done"] = true


func _meteor_land(w, e: Dictionary) -> void:
	var d: Vector3i = e["dest"]
	# `d` is in the ENGINE frame (cell c's centre at c*512 + 256): its cell is
	# `u >> 9`. The flame is drawn in this project's grid frame, where cell c
	# sits at c exactly (SpellShot.cell_units), so half a cell back.
	var gx := (d.x >> 9) & 127
	var gy := (d.y >> 9) & 127
	var fxp := float(d.x - UNITS_PER_CELL / 2) / UNITS_PER_CELL
	var fyp := float(d.y - UNITS_PER_CELL / 2) / UNITS_PER_CELL
	if w == null or w.is_land(gx, gy):
		fx.append({"kind": "fs_flame", "fx": fxp, "fy": fyp,
			"life": FIRESTORM_FLAME_LIFE})
		fx.append({"kind": "sfx", "event": SND_FLAME})
	else:
		# 0x511914..0x51193c: effect 7/0x2b at the landing point, owned by
		# the meteor's owner, then sound 0x55 ON it. Its create FUN_005136d0
		# (tornado.md 4.2) tints a water cell 5 and plays 0x2c (W_SPLASH) on
		# itself first: sprites 1152..1159, life 8.
		fx.append({"kind": "fs_splash", "x": gx, "y": gy, "px": d.x & 0xffff,
			"py": d.y & 0xffff, "tint": SPLASH43_TINT_WATER,
			"sounds": [SND_W_SPLASH, SND_SPLASH]})
	notices.append({"kind": "ignite", "cx": gx, "cy": gy,
		"owner": int(e.get("owner", -1))})
	# 0x511956: EVERY landing (land or water) raises the stunning shockwave at
	# the destination in engine units, not snapped to the cell centre.
	notices.append({"kind": "meteor_shock", "x": d.x, "y": d.y,
		"owner": int(e.get("owner", -1))})


# `burning` is the agent's BURNING phase in turns (+0x70, which the create sets
# to 192): Earthquake's strip cuts it to 24 (0x50df6f).
# THE FIRE'S SOUND (FUN_00512a60, 0x512a79..0x512ac0): each BURNING turn,
# before the life count, `if !(agent+0x10 & 0x10) play_event(agent, 181, 2)` -
# VOLCANO_FIRE ("Volcfire") as a positional loop-forever attached to the agent,
# asked again whenever it has no sound; in the COOLING phase, on the turn `+0x70`
# reads 8 (before its decrement), `stop_event(181, agent)` (0x48a770). Raised as
# render-side requests: {"kind": "loop_sfx" | "loop_sfx_stop", "event", "sid",
# "x", "y"}; `sid` names the agent for Main's emitter (a dict is no key).
const SND_FIRE_LOOP := 0xb5
const FIRE_SOUND_STOP_LIFE := 8
var _fire_sid := 0


func spawn_fire(gx: int, gy: int, owner: int = -1, burning: int = FIRE_TURNS) -> void:
	_fire_sid += 1
	active.append({
		"spell": "fire", "cx": PopWorld.wrapc(gx), "cy": PopWorld.wrapc(gy),
		"sx": -1, "sy": -1, "owner": owner, "turn": 0, "done": false,
		"life": burning, "radius": FIRE_RADIUS, "volume": 0, "sid": _fire_sid,
		"order": ThingOrder.stamp(),
	})


func _fire_turn(w, e: Dictionary) -> void:
	e["turn"] = int(e.turn) + 1
	var owner: int = int(e.get("owner", -1))
	# The agent has TWO phases, `+0x2d` (0x512a73): 0 = BURNING, 1 = COOLING.
	# Phase 0 counts `+0x70` down at the top of the turn and switches to phase
	# 1 with `+0x70 = 0x10` once it reaches 0 or the volume passes 0x20000
	# (0x512a8f..0x512aab) — and runs the COOLING body that same turn
	# (0x512adf -> 0x512f8a). Phase 1 counts the same field down; the turn it
	# reaches 0 does no cooling and instead registers the DME rect and deletes
	# the agent (0x512ac8..0x512ad7 -> 0x513058). So the block is cooled on
	# SIXTEEN turns, 8 a turn above 0x7f: 16 x 8 = 128 takes a saturated 255
	# to exactly 0x7f, cliff0's last TERRAIN row — the lava goes out within 16
	# turns of the fire's end, and what the DME registry later cools is a
	# dark scar, not glowing ground.
	if int(e.get("phase", 0)) == 0:
		fx.append({"kind": "loop_sfx", "event": SND_FIRE_LOOP, "sid": int(e.get("sid", 0)),
			"x": float(e.cx) + 0.5, "y": float(e.cy) + 0.5})
		e["life"] = int(e.life) - 1
		if int(e.life) <= 0 or int(e.get("volume", 0)) > FIRE_VOLUME_MAX:
			e["phase"] = 1
			e["life"] = FIRE_COOL_TURNS
			_fire_cool(w, e)
			return
	else:
		if int(e.life) == FIRE_SOUND_STOP_LIFE:
			fx.append({"kind": "loop_sfx_stop", "event": SND_FIRE_LOOP,
				"sid": int(e.get("sid", 0))})
		e["life"] = int(e.life) - 1
		if int(e.life) <= 0:
			# 0x513058: hand the (2r+1)^2 rectangle to the damaged-map-element
			# registry, which is what eventually gives the ground back to the
			# terrain (World.scorch), then delete the agent (0x4edcf0).
			w.scorch(int(e.cx), int(e.cy), int(e.radius))
			e["done"] = true
			return
		_fire_cool(w, e)
		return

	# Two things this pass READS are not live: the flow direction
	# `cell[+0x0e] >> 4` and an unflagged cell's `+0x0a` (its terrain relief,
	# which the flow's `+= 0x20` lands on). Both are written by the dirty-cell
	# pass FUN_0044df40 in the housekeeping at the END of the previous turn
	# (0x4ec9f5), so they answer from the altitudes as they stood before this
	# think moved any of them. Snapshot the altitudes first (the block plus the
	# two-cell ring a flow neighbour's relief reaches) and derive both from
	# that, or a cell the pass has just raised would steer its neighbours'
	# flow within the same turn.
	var r: int = int(e.radius)
	var sh: int = r + _SNAP_RING
	var snap := _snap_alts(w, int(e.cx), int(e.cy), sh)

	# --- the centre cell, 0x512b55 --------------------------------------
	w.add_burn(e.cx, e.cy, FIRE_CENTRE_BURN)
	var a: int = w.get_alt(e.cx, e.cy)
	_write(w, e.cx, e.cy, mini(FIRE_ALT_CAP, a + FIRE_CENTRE_RISE))
	notices.append({"kind": "notify", "flags": 3, "cx": int(e.cx),
		"cy": int(e.cy), "r": 0, "owner": owner})

	# --- the block, 0x512c01 --------------------------------------------
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			var gx: int = PopWorld.wrapc(int(e.cx) + dx)
			var gy: int = PopWorld.wrapc(int(e.cy) + dy)
			var burn: int = w.get_burn(gx, gy)
			if burn > FIRE_ALIGHT_MIN:
				# 1 in 128 (a test of al against 0x7f at 0x512c69) an effect is dropped at
				# the cell centre, and a SECOND draw picks which (0x512cc1..
				# 0x512d06): odd -> 7/0x40 (64, the Volcano's lava splat), even
				# -> 7/0x2b (43, the splash the tornado also raises; on a hot
				# cell its create tints it 0xfe, red — tornado.md 4.2). Both
				# draws are the GAME RNG, so the second one is not optional.
				if (rand() & 0x7f) == 0:
					var sub: int = FIRE_FX_SPLAT if (rand() & 1) != 0 else FIRE_FX_SPLASH
					fx.append({"kind": "flame", "x": gx, "y": gy, "sub": sub})
				# The spread rule, DECODED 2026-10-20b (docs/formats/level-dat.md
				# "LAVA_FLOW"): `cell[+0x0e] >> 4` is the DOWNHILL direction
				# FUN_0044df40 writes (`downhill_dir`). A pit (0) rises by 10;
				# anything else sheds 2 here and hands 4 plus a burn of 0x20 to
				# the lowest neighbour, which is how a flow travels.
				var dir: int = _snap_downhill(snap, sh, dx, dy)
				if dir == 0:
					_write(w, gx, gy, mini(FIRE_ALT_CAP, w.get_alt(gx, gy) + FIRE_SPREAD_RISE))
					e["volume"] = int(e.get("volume", 0)) - FIRE_VOLUME_OUT
				else:
					_write(w, gx, gy, maxi(0, w.get_alt(gx, gy) - FIRE_FLOW_SHED))
					var off: Vector2i = DOWNHILL_OFFSETS[dir]
					var nx := PopWorld.wrapc(gx + off.x)
					var ny := PopWorld.wrapc(gy + off.y)
					# `[ebx+0xa] += 0x20` (0x512e88) onto whatever the byte
					# held: the cell's terrain RELIEF the first time it
					# catches — as the last dirty pass left it (the snapshot).
					if w.get_burn(nx, ny) == 0:
						w.set_burn(nx, ny, mini(255, _snap_relief(snap, sh, dx + off.x, dy + off.y) + FIRE_FLOW_BURN))
					else:
						w.add_burn(nx, ny, FIRE_FLOW_BURN)
					_write(w, nx, ny, mini(FIRE_ALT_CAP, w.get_alt(nx, ny) + FIRE_FLOW_GAIN))
					e["volume"] = int(e.get("volume", 0)) - FIRE_VOLUME_OUT + FIRE_VOLUME_IN
					# The block grows to the neighbour's Chebyshev distance.
					var reach := maxi(absi(PopWorld.wrap_delta(int(e.cx), nx)),
						absi(PopWorld.wrap_delta(int(e.cy), ny)))
					if reach > int(e.radius):
						e["radius"] = reach
			if burn > FIRE_KILL_MIN:
				notices.append({"kind": "notify", "flags": 3, "cx": gx,
					"cy": gy, "r": 0, "owner": owner})
	# The phase ends early once the volume passes 0x20000 (`+0x76`) — tested
	# at the top of the NEXT turn, above.


# One turn of the COOLING phase (0x512f8a..0x51304f): every cell of the
# current (2r+1)^2 block (r = `+0x74`, which the flow may have grown) whose
# burn byte is above 0x7f loses 8 (a subtract of 8 at 0x513024) and is queued for
# the relief writer (FUN_0044ddf0(c, 2, 1) — our burn writes notify the
# renderer themselves). No kill notice is sent in this phase.
func _fire_cool(w, e: Dictionary) -> void:
	var r0: int = int(e.radius)
	for dy in range(-r0, r0 + 1):
		for dx in range(-r0, r0 + 1):
			var b: int = w.get_burn(e.cx + dx, e.cy + dy)
			if b > 0x7f:
				w.set_burn(e.cx + dx, e.cy + dy, b - FIRE_DEATH_COOL)


# `cell[+0x0e] >> 4`: the index of the LOWEST of the 3x3, first minimum wins in
# the engine's order, the cell itself first (strict `<` from 0x401), so a pit
# or a flat cell answers 0. FUN_0044df40 stores it for every dirty cell; this
# computes it fresh, which agrees whenever the cell has been settled.
const DOWNHILL_OFFSETS := [Vector2i(0, 0), Vector2i(0, 1), Vector2i(1, 0),
	Vector2i(0, -1), Vector2i(-1, 0), Vector2i(1, 1), Vector2i(1, -1),
	Vector2i(-1, -1), Vector2i(-1, 1)]


static func downhill_dir(w, gx: int, gy: int) -> int:
	var best := 0x401
	var dir := 0
	for i in range(DOWNHILL_OFFSETS.size()):
		var o: Vector2i = DOWNHILL_OFFSETS[i]
		var a: int = w.get_alt(gx + o.x, gy + o.y)
		if a < best:
			best = a
			dir = i
	return dir


# The altitudes round a fire's block as they stood when its think began, and
# the two quantities the dirty-cell pass FUN_0044df40 derives from them: the
# downhill direction (`+0x0e >> 4`, same order and strict `<` as downhill_dir)
# and the local relief (World.local_relief's formula, 0x44e24f).
const _SNAP_RING := 3    # block radius + 2 (a flow neighbour's 3x3) + 1


static func _snap_alts(w, cx: int, cy: int, h: int) -> PackedInt32Array:
	var n := 2 * h + 1
	var a := PackedInt32Array()
	a.resize(n * n)
	for dy in range(-h, h + 1):
		for dx in range(-h, h + 1):
			a[(dy + h) * n + dx + h] = w.get_alt(cx + dx, cy + dy)
	return a


static func _snap_at(a: PackedInt32Array, h: int, dx: int, dy: int) -> int:
	return a[(dy + h) * (2 * h + 1) + dx + h]


static func _snap_downhill(a: PackedInt32Array, h: int, dx: int, dy: int) -> int:
	var best := 0x401
	var dir := 0
	for i in range(DOWNHILL_OFFSETS.size()):
		var o: Vector2i = DOWNHILL_OFFSETS[i]
		var v := _snap_at(a, h, dx + o.x, dy + o.y)
		if v < best:
			best = v
			dir = i
	return dir


static func _snap_relief(a: PackedInt32Array, h: int, dx: int, dy: int) -> int:
	var mx := -1
	var mn := 1 << 30
	for j in range(-1, 2):
		for i in range(-1, 2):
			var v := _snap_at(a, h, dx + i, dy + j)
			mx = maxi(mx, v)
			mn = mini(mn, v)
	if mx <= 0:
		return 0
	return clampi((mx - mn) >> PopWorld.RELIEF_SHIFT, PopWorld.RELIEF_MIN,
		PopWorld.RELIEF_MAX)


# =============================================================================
# LAND BRIDGE  —  spell 12 -> effect 24 -> model 25, think 0x50ee00
# =============================================================================
#
# The ramp runs FROM the target cell BACK TO the caster. On its first turn the
# effect picks the major axis (the bigger of the two cell deltas), works out
# how many cells that is, and divides the minor-axis travel and the altitude
# difference by it. Every turn after that it re-walks the whole line, laying a
# band FOUR cells wide (offsets -1, 0, +1, +2 across the direction) at the
# interpolated altitude — never below 90, so the ramp always clears the sea.
#
# Per cell (worker 0x50ecc0):
#     want = max(want, 90)
#     want = clamp(want, alt - 256, alt + 256)      P3CONST_LAND_BRIDGE_MAX_CHANGE
#     alt += (want - alt) / (64 - turn)             P3CONST_LAND_BRIDGE_DURATION
# so the whole ramp converges exactly on turn 63, when the divisor is 1.
func _bridge_turn(w, e: Dictionary) -> void:
	e["life"] = int(e.life) + 1
	e["turn"] = int(e.turn) + 1
	var t: int = e.life
	if t == 1:
		# Both of the create's sound events (0x509ded, 0x509e02). Our first
		# turn IS the engine's create — the effect is spawned and thinks on the
		# same pass — so they belong here, not on the turn the ramp starts.
		fx.append({"kind": "sfx", "event": SND_BRIDGE})
		fx.append({"kind": "sfx", "event": SND_BRIDGE_BUILD})
		_bridge_plan(w, e)
		return
	if not e.ready:
		e["done"] = true
		return
	_bridge_lay(w, e, t)
	if t - BRIDGE_DURATION == -1:
		e["done"] = true


func _bridge_plan(w, e: Dictionary) -> void:
	if e.sx < 0 or e.sy < 0:
		e["done"] = true
		return
	var dcx := PopWorld.wrap_delta(e.cx, e.sx)
	var dcy := PopWorld.wrap_delta(e.cy, e.sy)
	var major_x: bool = absi(dcy) < absi(dcx)
	var n: int = dcx if major_x else dcy
	var steps: int = absi(n)
	if steps == 0:
		e["done"] = true
		return
	var minor: int = dcy if major_x else dcx
	e["major_x"] = major_x
	e["steps"] = steps
	e["major_step"] = 1 if n > 0 else -1
	# The minor axis is interpolated in POSITION units (+0x82), truncated ONCE
	# at planning time and then accumulated — not re-divided per step, which
	# would drift by up to a cell on a shallow diagonal.
	e["minor_step_units"] = (minor * UNITS_PER_CELL) / steps
	e["h_from"] = w.get_alt(e.cx, e.cy)
	e["h_step"] = (w.get_alt(e.sx, e.sy) - int(e["h_from"])) / steps
	e["ready"] = true


func _bridge_lay(w, e: Dictionary, t: int) -> void:
	var steps: int = e.steps
	var major_x: bool = e.major_x
	var ms: int = e.major_step
	var minor_step: int = e.minor_step_units
	# The near end is re-read from the CURRENT terrain every turn, as the
	# engine does (FUN_0044e940 at the top of 0x50f010) — so the ramp's foot
	# rises with the ground it is building.
	var want: int = int(w.get_alt(e.cx, e.cy))
	var divisor: int = BRIDGE_DURATION - t
	if divisor < 1:
		divisor = 1
	for k in range(steps + 1):
		var along := k * ms
		# floor, not truncate: the engine reads the cell out of an unsigned
		# wrapping 16-bit coordinate, so a negative offset rounds DOWN.
		var across: int = int(floor(float(minor_step * k)
			/ float(UNITS_PER_CELL)))
		var gx: int = e.cx + (along if major_x else across)
		var gy: int = e.cy + (across if major_x else along)
		for b in BRIDGE_BAND:
			var bx: int = gx if major_x else gx + b
			var by: int = gy + b if major_x else gy
			_bridge_cell(w, bx, by, want, divisor)
		want += int(e.h_step)


func _bridge_cell(w, gx: int, gy: int, want: int, divisor: int) -> void:
	# The puff comes first and unconditionally (0x50ed3e), at the cell's
	# CORNER (`& 0xfe` then `<< 8`, no half-cell added) — so a cell that has
	# already reached its height still shows its dot until the spell ends.
	fx.append({"kind": "dust", "life": BRIDGE_DUST_LIFE,
		"x": PopWorld.wrapc(gx), "y": PopWorld.wrapc(gy)})
	var a: int = w.get_alt(gx, gy)
	var target: int = maxi(want, BRIDGE_MIN_ALT)
	target = clampi(target, a - BRIDGE_MAX_CHANGE, a + BRIDGE_MAX_CHANGE)
	if target == a:
		return
	_write(w, gx, gy, a + (target - a) / divisor)


# =============================================================================
# THE REST OF THE BOOK — routing table (the behaviour lives in the modules named at the top of this file)
# =============================================================================
#
# Every spell's chain was read out of D3DPopTB.exe in the same pass as the five
# above, so the next session does not have to re-find it. Effect id is the byte
# at spell-record `+0x28`; the create handler is `0x509c10` case (id - 1); the
# model is what that case stores in `+0x2c`; the think handler is `0x50a750`
# case (model - 1).
#
#   spell        (id)  effect  create handler  model  think handler
#   Burn          1     5,3,39   —               —      —   (a 3-effect combo)
#   Blast         2     5,3,78,38 —              —      —   (sim/BlastSpell.gd)
#   Lightning     3     17      0x511ef0         —      —
#   Tornado       4     20      0x50f270         —      —
#   Swarm         5     21      0x510020         —      —
#   Invisibility  6     13      0x509c10-0c     14     0x50a750-0d
#   Hypnotism     7     16      0x50e9e0         —      —
#   Firestorm     8     22      0x509c10-15     23     0x511640
#   Ghost Army    9     12      0x509c10-0b     13     0x50d1a0
#   Swamp        11     18      0x511340        19     0x511400
#   Angel of Death 13   19      0x5121c0         —      —
#   Convert      17     73      0x5122e0        60     0x512350
#   Armageddon   18     86      0x477060         —      —
#   Magical Shield 19   82      0x509c10-51     68     —
#   Bloodlust    20     87      0x509c10-56     72     —
#   Teleport     21     88      0x509c10-57     73     —
#
# (A dash means that half of the chain was not followed, not that it is absent.)
#
# Two notes on the arithmetic read on the way past (both now built):
#
#   Firestorm's think (0x511640) spawns one falling shot (thing type 8, model 4)
#   every 4th turn at a random offset of +-0x600 units from the target, dropped
#   from z = 0x4b0, for P3CONST_FIRESTORM_DURATION (220) turns (`_firestorm_turn`
#   above; the meteor and its landing are `firestorm_step`, `_meteor_turn` and
#   `_meteor_land`).
#
#   Swamp's create (0x511340) caps a player at 30 live swamps, killing the
#   oldest; its think (0x511400) walks the 3x3 cells around itself, swallows
#   people standing there, and dies when more of that 3x3 is water/burnt than
#   land (sim/PersonSpells.gd). It never moves an altitude — Swamp is a trap,
#   not a land spell.
