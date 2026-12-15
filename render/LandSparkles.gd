extends RefCounted
#
# THE LITTLE WHITE LIGHTS THE SHAMAN LEAVES WHEN SHE SHAPES LAND.
# Decoded 2026-08-08 from D3DPopTB.exe (image base 0x400000).
#
# The playtester, with a retail screenshot: "i think we're still missing these little
# lights when raising land." He is right — our sculpt path spawned nothing.
# The full write-up, including the leads that were killed, is in
# docs/formats/land-shaping-sparkles.md. The short version:
#
# --- 1. THE MARKER IS AN EFFECT THING, SUBTYPE 0x3d --------------------------
#
# The raise/lower ORDER handler (the 0xc3/0xc4 cases of the player-action
# switch, at 0x004ad339) does four things, in this order:
#
#   0x4ad339  0x4c2830(...)             is the cursor within LSME_WRANGE_
#                                        RAISE_LOWER (0x5aa5e0) of the shaman?
#   0x4ad34f  ax = [0x87cada]            the picked cursor world position,
#   0x4ad355  ax >>= 8 (signed); al += 1 snapped to a CELL (byte coords are
#   0x4ad35b  al &= 0xfe                cell*2, so `& 0xfe` is the cell)
#   0x4ad388  0x479cf0(0x85)            queue player order 0x85 (raise/lower)
#   0x4ad3d4  arguments: &pos, owner,
#             0x3d, 7 for
#             0x4edbd0(...)              CREATE type 7 (effect) subtype 0x3d
#   0x4ad3e4  word[thing+0x41] -= 0xa0   sink it 0xa0 engine units
#   0x4ad3ea  word[thing+0x6c] = 4       lifetime 4 turns
#   0x4ad405  arguments 1, 0x6a          sound event 106
#             0x48a050(0, ...)
#
# The same block, factored into a helper, is `FUN_004afff0` @0x4afff0 — six
# other order paths call it (0x4ac394, 0x4ac514, 0x4ac8c1, 0x4ad282, 0x4ad55c,
# 0x4b0045), all with the identical `-0xa0` / `4 turns` pair, so this is THE
# engine's "your order landed here" marker, and land-shaping is one user of it.
#
# --- 2. THE ART --------------------------------------------------------------
#
# Effect subtype 0x3d = 61, create body 0x50a1df:
#
#     0x50a1e9  0x44e940(...)                 [+0x41] = ground altitude here
#     0x50a1f5  0x401b10(0x30)                model 0x30 (48)
#     0x50a203  arguments 0x50e, 0x2e for
#               0x4ee700(...)                 anim 0x2e, sprite base 0x50e
#     0x50a210  word[thing+0x6c] = 6          default lifetime 6 turns
#
# Base 0x50e = 1294 is SMALL_SPARKLE, already decoded in EffectSprites.gd, and
# anim record 46 at 0x5a6af8 is `01 06 00 04 01 00 00 00 01 04 00` — SIX
# frames, tint byte 0x00, so it takes the AL0 white ramp (block 2, the near
# white (245,223,204)), which is why the marks read as pale white dots.
#
# A prediction the tables never state, and it holds: the immediate 0x50e as a pushed argument occurs
# EXACTLY ONCE in the whole binary (0x50a203), so subtype 61 is the only thing
# in the game that can draw SMALL_SPARKLE, and every one of those pale dots in
# the footage is one of these. (0x508 pushed likewise, the big SPARKLE, occurs three
# times: subtype 60, subtype 71, and 0x514cb4.)
#
# The order marker OVERRIDES the create's 6-turn lifetime with 4, so only
# frames 0..3 of the six are ever drawn by this user.
#
# --- 3. ONE MARKER PER ORDER, AT THE TARGET CELL -----------------------------
#
# The 1080p let's play (535.0-546.0 s) shows a REGULAR CELL LATTICE of ~30
# marks. That lattice is several PRESSES, not one press marking its footprint:
# the producer chain is decoded end to end (land-shaping-sparkles.md section 5,
# third sweep) — the Alt+click binding fires once per button transition, the
# handler at 0x4ad339 queues ONE order 0x85 and creates ONE marker at the
# picked cursor point (0x87cada/0x87cadc, 0x4ad39f..0x4ad3d8), and the order's
# executor (FUN_0043e8e0 case 0x85) creates ONE raise/lower element, which
# walks its 13-cell disc and spawns nothing. So `emit` drops one marker on the
# target cell. (This module used to drop one per brush cell — an inference
# from that footage, retired once the chain was read.)
#
# --- 4. THE HEIGHT IS NEGATIVE, AND THAT IS NOT A TYPO -----------------------
#
# `+0x41` is a thing's altitude in the same 512-units-per-cell space
# `sim/SpellShot.gd` already uses (Lightning's cloud adds to +0x41
# 0x400 at 0x511f18 to hang two cells UP), so the subtract of 0xa0 puts the marker
# 0xa0 units = 0.3125 of a cell BELOW the ground it was just placed on. The
# sprite is 20-24 texels of a 100x100 frame, anchored at its feet, so what
# that buys is a dot that sits IN the ground rather than hovering over it —
# which is what the footage shows.
#
# --- 5. IF THEY SPAWN AND NOTHING IS ON SCREEN, IT IS NOT THIS FILE ----------
#
# 2026-08-08: this module shipped correct and drew nothing, and every suspect
# in it was innocent. One print settled the whole thing —
#
#   air=(32768, 32768, 440)  shot_world.y=0.858669  cell_pos.y=1.170562
#
# — a 0.3119 wu difference against the decoded 160/512 = 0.3125, i.e. the right
# cell, the right sink, a valid texture, `visible == true`. Raising TURNS to
# 400 and re-shooting drew the full lattice first time.
#
# What kills them is the CLOCK. The field lives TURNS/12 = 0.333 s of SIM
# time, and Godot answers a long frame by running up to
# `Engine.max_physics_steps_per_frame` (8) physics ticks back to back before it
# draws anything — at Main's SIM_HZ 20 that is 0.400 s of sim time inside ONE
# un-rendered frame. So a field spawned during a stall (the ~2.6 s level-load
# frame, where `--deform-notify` used to fire from `call_deferred`) is born,
# aged out and freed with no frame in between: 49 runs at the call, 0 by the
# next `process_frame`, `Engine.get_physics_frames()` 1 -> 8.
#
# The hook now runs on the sim clock (`Main._pending_deforms`,
# `--deform-notify x,y,r,amt[,tick]`, default tick 30). Before touching
# anything HERE because "the sparkles are missing", check how many runs are
# live IN THE CAPTURED FRAME — a spawn-time count proves the spawn, not the
# display. docs/formats/land-shaping-sparkles.md §6; the premise is pinned by
# `test_land_sparkle_stall_window`.

const EffectSprites = preload("res://render/EffectSprites.gd")
const PopWorld = preload("res://sim/World.gd")
const SpellShot = preload("res://sim/SpellShot.gd")

# Sprite run: SMALL_SPARKLE, from subtype 61's create at 0x50a1df.
const BASE := EffectSprites.SMALL_SPARKLE_BASE        # 0x50e = 1294
const FRAMES := EffectSprites.SMALL_SPARKLE_FRAMES    # anim 0x2e record +1 = 6

# The order marker's own overrides (0x4ad3e4/0x4ad3ea, and 0x4b0051/0x4b0057).
const TURNS := 4              # a 16-bit store of 4 to +0x6c
const SINK_UNITS := 0xa0      # a 16-bit subtract of 0xa0 from +0x41

# Anim record 46's tint byte is 0x00 — the AL0 base, i.e. white.
const TINT := 0

# Sound event 106 (the argument 0x6a at 0x4ad405 / 0x4b006c): SND_EVENT_CONFIRM
# ("confirm"), played globally (thing 0) once per executed order. Consumed by
# `Main._sculpt`, which fires it on the first element of each press. It is the
# chain's ONLY sound (DECODED 2026-11-23): of the 211 calls to play_event
# 0x48a050, none lies in the raise/lower think FUN_00513d20 (whose calls are the
# distance, building damage, terrain change 0x44ddf0, delete and solid-ground
# helpers) or in the terrain change itself; the dispatcher's other 0x6a pushes
# (0x4ad1dd / 0x4ad2a9 / 0x4ad587) confirm other orders.
const SOUND_EVENT := 106

# The engine's own LSME raise/lower footprint, for reference and for the test:
# `FUN_00513d20` walks a 5x5 block of cells (0x513da4 a loop count of 5,
# 0x513dca a loop count of 5, stepping the byte coordinate by 2 = one cell) and
# culls any cell whose EUCLIDEAN distance from the centre exceeds 0x400 units
# (0x513dd9 calls 0x450370, 0x513de1 skips when the distance exceeds 0x400 (signed);
# `FUN_00450370` squares dx<<8 and dy<<8 and roots the sum). 0x400 = two
# cells, so the 5x5 loses its four corners AND the eight knight-move cells:
# what is left is the 13-cell disc `dx*dx + dy*dy <= 4`.
const LSME_BRUSH_CELLS := 5
const LSME_RANGE_UNITS := 0x400
# 0x400 units is two cells, which is what makes the 5x5 a 13-cell disc.
const LSME_BRUSH_RADIUS := LSME_RANGE_UNITS / SpellShot.UNITS_PER_CELL


# The cells one land-shaping stroke marks, written in the engine's own terms:
# every cell of the `(2r+1)^2` block whose EUCLIDEAN distance in engine units
# is not GREATER than `r` cells' worth. `radius = LSME_BRUSH_RADIUS` therefore
# reproduces `FUN_00513d20`'s 13-cell brush exactly, boundary included, and any
# other radius is the same disc `PopWorld.deform` writes (`d > radius` -> skip)
# so a stroke marks exactly the cells it moved.
#
# Returned as game-frame Vector2i cells, already wrapped.
static func brush_cells(gx: int, gy: int, radius: int) -> Array:
	var out: Array = []
	var u := SpellShot.UNITS_PER_CELL
	var limit := radius * u
	for dy in range(-radius, radius + 1):
		for dx in range(-radius, radius + 1):
			# `jg`, not `jge`: (2,0) sits exactly on 0x400 and stays.
			if (dx * dx + dy * dy) * u * u > limit * limit:
				continue
			out.append(Vector2i(PopWorld.wrapc(gx + dx),
					PopWorld.wrapc(gy + dy)))
	return out


# Where one marker sits, as an engine-unit point for `Main._shot_world_pos`:
# the cell, at its ground altitude, sunk by the decoded 0xa0.
static func air_point(w: PopWorld, gx: int, gy: int) -> Vector3i:
	var c := SpellShot.cell_units(gx, gy)
	return Vector3i(c.x, c.y,
			SpellShot.alt_to_units(w.get_alt(gx, gy)) - SINK_UNITS)


# Drop the ONE marker for one land-shaping order at (gx, gy) — section 3.
#
# `main` is the Main node — this calls back into its `_spawn_fx_run`, the one
# place that owns effect billboards, rather than growing a second one. Returns
# how many were spawned (always 1) so a caller (or a test) can see it did
# something.
#
# CALL IT **BEFORE** THE DEFORM, like the engine: it creates its marker at
# 0x4ad3d4 while the order is still only QUEUED, so the mark sits on the ground
# as it WAS. That is harmless because `LSME_ALT_ALTER_AMT` (0x5aa5d8) is 32, an
# eighth of a cell.
#
# The engine places it at the exact pointer point; ours uses the picked cell
# (the same cell-centre reading as the spell range, inferred-audit.md C14).
static func emit(main, w: PopWorld, gx: int, gy: int) -> int:
	var cx := PopWorld.wrapc(gx)
	var cy := PopWorld.wrapc(gy)
	main._spawn_fx_run(cx, cy, BASE, FRAMES, TURNS, TINT,
			Vector2.ZERO, air_point(w, cx, cy))
	return 1
