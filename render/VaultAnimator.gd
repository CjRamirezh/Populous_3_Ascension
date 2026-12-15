extends RefCounted
const LaunchArgs = preload("res://LaunchArgs.gd")   # OURS: tester builds ignore harness flags
#
# The Vault of Knowledge's one-shot lifecycle.
#
# The playtester, who knows the game (2026-08-04): "the door does spawn closed, but you
# can see the brazier open at the top with the fire, the shaman prays and then
# the door opens, the shaman goes inside, the grant animation plays, then the
# shaman comes out. as the grant animation plays it looks like the brazier
# closes, then once the shaman walks out the door closes behind her, then the
# whole thing collapses into the ground."
#
#
# TWO MOVING PARTS, ONE PER MORPH LEG — DECODED 2026-08-04
# =======================================================
# This file used to treat the morph chain as ONE swing and call the whole thing
# "the door". It is two independent parts, and the chain separates them
# perfectly: each leg moves exactly one of them and leaves the other still.
# Measured over `gamedata/models/models0-0.obj`, per-vertex, 116 vertices:
#
#   obj190 -> obj191   every vertex moves the SAME -5 in y. Nothing moves
#                      relative to anything else: the two poses are one pose.
#   obj191 -> obj192   EIGHT vertices move (v76..v83, max 487 units); every
#                      other vertex moves at most 1. **THE DOOR.**
#   obj192 -> obj193   SIXTEEN move by 131..209 (v100..v115, the top ring),
#                      then a 7x gap down to two at 17.7 (v69/v70, the collar
#                      just below it) and the rest at 3 or less; the door moves
#                      3. **THE BRAZIER.**
#
# So the four poses are:
#   obj190  door open,  brazier open   (the shape the building table gives)
#   obj191  door open,  brazier open   (obj190 shifted down 5)
#   obj192  door SHUT,  brazier open
#   obj193  door SHUT,  brazier SHUT
#
# WHICH SLAB POSITION IS "SHUT" is not a judgement call — the mesh states it.
# The doorway is a hole in the sloped front wall; in obj192 its four corners
# are v45 (133,-9,-487), v58 (-134,-9,-487), v44 (109,474,-399) and v59
# (-109,474,-399). The door slab's four INNER-face vertices in the same pose
# are v83 (133,-9,-487), v82 (-134,-9,-487), v80 (109,473,-399) and v81
# (-109,473,-399): two of them are the corner EXACTLY and the other two miss by
# one source unit in 1756 — 0.06%. The slab plugs the archway. In obj190/191
# it sits one storey higher (y 474..957), clear above the opening, and the
# opening renders as a black arch. Nothing in the morph table says "door"; the
# coincidence of eight coordinates does.
#
#
# THE LIFECYCLE — DECODED FROM popTB.exe FUN_00481ce0
# ==================================================
# The Vault is used by a PERSON ORDER, not by anything on the building. The
# order dispatcher `FUN_00477b40` runs `switch(order_type - 3)`, and its
# `case 0x1e:` — order type 33 — is `FUN_00481ce0`, which checks its target
# with `FUN_00435760(person, 0x12)` ("the building on this cell, if its subtype
# is 0x12") and drives shapes 152/153/154/155. Those are world 2's numbering
# for the same four models: `models0-2.obj`'s obj152..obj155 are byte-identical
# in structure to world 0's obj190..obj193 and their three legs move the same
# 0/8/16 vertices by the same amounts. World 0 = world 2 + 38, the shift
# docs/formats/models.md already established.
#
# The engine does NOT play the chain as a loop here. `FUN_0049bd10` has a
# DIRECTED mode: with bit 0x1000 of the thing's `+0x35` set (raised by
# `FUN_0049bf50`, which also stores from-shape at `+0x74`, to-shape at `+0x76`,
# step count at `+0x71` and zeroes the phase at `+0x72`) it blends ONE named
# shape into ONE other named shape, skipping whatever lies between them. That
# is the whole mechanism behind "two independent animations in one chain":
# 154 -> 153 moves only the door, 153 -> 155 moves both.
#
# `FUN_004b38d0(thing, base, from, to, steps)` is the setter the vault code
# uses: it puts `base` in the thing's shape field `+0x33`, sets display class 4
# (the morphing-model class — class table `0x59f8d8`, 11-byte records, record 4
# is the one with the 0x8 morph bit), takes the morph slot from the shape
# table, and calls `FUN_0049bf50`.
#
# Person states (`+0x2d`), in order:
#
#   1  Walk to the vault. The vault is untouched — it stands at the shape the
#      building table gives it.
#   2  PRAY. `FUN_004feed0(person, word[0x59fb66 + 2*subtype])` sets her
#      animation from a per-person-type table. Still nothing on the vault.
#      This is also when the Discovery sees her: its own trigger (D3DPopTB
#      0x4facf0) is a person on its cell passing `FUN_004f62c0(person, 0x1d)`,
#      i.e. worship, and she is visible and standing on the cell only here.
#   3  **THE DOOR OPENS.** Sound event 0x9f on the vault
#      (`FUN_00417300(vault, 0x9f, 0)`) and
#      `FUN_004b38d0(vault, 152, 154, 153, 0x28)` — morph 154 -> 153 over
#      **40 steps**, which is the door slab sliding up out of the archway and
#      nothing else. The person counts `+0x70 = 0x28` = 40 turns; at zero the
#      vault is frozen at shape 153 (`FUN_004b0ad0(vault+0x33, class, 0x99)`)
#      and she moves to state 4.
#   4-8 She is INVISIBLE — `+0x10 |= 0x80`, `+0xc |= 0x10000`,
#      `+0x10 &= ~0x100` for exactly states 4..8, and the complementary branch
#      for `< 4 || > 8`. That is "the shaman goes inside".
#   5  After 24 turns (`+0x70 = 0x18`), `FUN_00461820(cell)` flags the site
#      thing standing on the vault's cell (`+0x6d |= 2`).
#   6  24 more turns.
#   7  Walk back to the vault's own position.
#   8  **THE DOOR AND THE BRAZIER CLOSE, AND THE SINK STARTS.** Sound 0x9f
#      again and `FUN_004b38d0(vault, 152, 153, 155, 0x28)` — morph 153 -> 155
#      over 40 steps, which moves BOTH parts at once. In the same breath the
#      vault is put into building state 5 with `+0xa7 = 0x28`. She is still
#      hidden.
#   9  Visible again, and walks 0x400 away on the vault's own bearing + 0x400
#      (a half turn) — "the shaman comes out".
#   The tail (`if (vault+0x33 != 0x9b) FUN_004b38d0(vault, 152, 153, 155,
#   0x28)`) makes any abort leave the vault closing.
#
# THE MORPH CLOCK IS THE DRAWN FRAME — DECODED 2026-10-12, CORRECTING THIS
# FILE. It used to run both morphs at one step a GAME TURN (3.3 s each), argued
# from three 40-turn countdowns in the callers, with the counter that advances
# `+0x72` "not found". It is found: FUN_004ee7b0, the per-thing animation step,
# takes the display record `0x5a6af8 + 11*class` and for kind 4 (byte +4, the
# morphing class 4 `03 00 00 04 04 ...`) with the directed bit (`+0x35 &
# 0x1000`, 0x4ee93b) does `+0x72 += record[+3]` — 4 — and finishes the morph
# (FUN_0040cbd0) once `+0x72 >= steps * 4`: ONE STEP A CALL. Its only caller is
# FUN_004ee770, which walks the type lists from the in-game loop's DRAW block
# (0x4a4c9a, after FUN_004b2670 says a frame is drawn) — so a step per drawn
# frame, 40 steps a second at the stock DrawFrameRateLimit, the same clock as
# the ANIBL flames and every effect sprite. The 40-turn counts in the callers
# are just longer than the morph: the snap to 155 at the state-5 count's end is
# a no-op. The playtester's footage (2026-10-12) has the brazier shut in ~0.6 s, that
# build drawing faster than 40 fps; ours runs `ticks` (Main's anim clock).
#
# THE SINK BELONGS TO THE SIMULATION — sim/Worship.gd, building state 5
# ==================================================================
# FUN_00407060 (D3D; popTB's twin is the FUN_004323d0 this file used to cite):
# 40 turns, 64 standing shut, then `+0x41 -= 6` a turn to an ABSOLUTE floor
# of -800 — so the depth depends on the ground the Vault stands on, and it is
# deleted with part of it still above ground. This file used to run all of
# that itself on render time and sink "one model height" for want of the
# altitude; the sim now owns every count and Main hands this file the offset
# each turn (`set_sink`) and the delete (`finish`). The dirt that sprays off
# it is the model draw's, the same as a sinking head's (Main._sink_dust_draw).
#
#
# THE REST POSE, THE TRIGGER, AND HOW THE MORPH READS
# ---------------------------------------------------
#   * THE REST POSE IS obj192 (engine shape 154: door down, brazier open) —
#     DECODED, see POSE_REST below. The create `FUN_00402ec0` first dresses
#     the Vault with the building table's shape: `SetBuildingShape` `0x40b170`
#     takes the row's first word when `+0x49` has neither 0x20 nor 0x40, and
#     the Vault's row (type 18, D3D `0x5a7228 + 0x4c*18`, `98 00 ...`,
#     `+0x49 = 0x80`) gives 152 (obj190). It then OVERWRITES that at
#     `0x402fe8` with `FUN_004ee700(vault+0x33, class, 0x9a)` — static shape
#     154 (popTB `0x42e358` agrees). Footage of the original shows the door
#     shut at rest, as 154 has it.
#   * WHAT TRIGGERS IT is the Library order in sim/Worship.gd (`vault_open` /
#     `vault_close` events). `--vault-open` is the shaman-less harness: it
#     holds the door open for the order's two inside waits, 0x18 + 0x18 = 48
#     turns, and then closes it through the sim's own state 8 (`timer_closed`).
#   * ONE MORPH CLOSES BOTH. The engine closes the brazier and the door in the
#     one 153 -> 155 morph at state 8, inside the Discovery's 82-turn grant
#     countdown. The brazier's travel (209 units) is under half the door's
#     (487), so it reads as finishing first; there is no second morph.
#
#
# THE REWARD DISPLAY — the icon and the cloud above the vault
# ===========================================================
# DECODED 2026-08-03 from D3DPopTB.exe. The playtester, comparing against the original:
# "looks like a fire on top with the spell or building above it" — a pale
# cloud puff over the vault with a white glyph of the granted thing inside it.
# The reference video confirms it at 03:40: the vault stands with its brazier
# splayed and a colour-cycling puff with a white glyph riding above the tip.
#
# WHICH THING IT IS — CORRECTED 2026-10-12. It is not the building and it is
# not the Discovery either (that is a dormant template until the trigger
# fires, worship.md §3.1). It is a THIRD thing, type 6 subtype **10**, which
# the 6/2 loader makes for every PERMANENT grant (0x485cbe..0x485cfc, kind in
# `+0x7a`, id in `+0x74`) and whose think `FUN_004fc570` (type-6 state 8,
# 0x4fa98f) dresses itself with the very steps below and then simply stands —
# no countdown. It goes when a Discovery of the same (kind, id) is DELETED
# (FUN_004ef180, 0x4ef2bb): at a Vault that is the trigger's last use deleting
# its template, the turn the grant fires (sim/Worship.gd `_delete_marker`,
# event `marker_gone`, which calls hide_display()). The clone the trigger
# makes then dresses at the same spot, so in our render the gem is followed by
# the clone's own glyph and cloud (Main._disc_fx_new).
#
# The dress — the Discovery's FUN_004facf0 (popTB FUN_004605c0) and the
# marker's FUN_004fc570 run the same steps on their FIRST think
# (`thing[+0x2d] == 0`, 0x4fad0c / 0x4fc57f):
#
#   1. THE GLYPH. `thing[+0x7c]` is the grant KIND and `thing[+0x74]` the id —
#      the same `+10`/`+11` pair `docs/formats/level-dat.md` decoded out of the
#      record. The sprite is picked at 0x4fad29:
#        kind 0x0b (spell)    -> word [0x5a80de + 62*id]   spell table +14
#        kind 0x02 (building) -> word [0x5a7232 + 76*id]   building table +10
#        kind 0x06            -> 0x420 = 1056, a literal
#      and handed to `FUN_004ee700(thing+0x33, 0, sprite)` (0x4fad70) — the
#      sprite-animation setter EffectSprites.gd already documents. **Anim 0**,
#      whose 11-byte record at `0x5a6af8` is
#      `01 01 00 00 00 00 00 f0 00 06 00`: ONE frame (a still), and tint byte
#      `+7 = 0xf0 = -16`, which is `EffectSprites.TINT_PLAIN` — the blitter's
#      `al < -15` branch (0x46b9af), a PLAIN palette blit. So the glyph is
#      drawn as the raw art it is, never through the AL0 tint table. That is
#      why these sprites read as white line-drawings and the sparkles do not.
#      Sprite `1056` is a `?` with a gold outline, `1057`-`1074` are the spell
#      glyphs and `1075`-`1083` the building ones (`1075` = a generic
#      building, used for everything without art of its own — the Vault and
#      the Prison included).
#   2. THE HEIGHT. Default is `EBX = 0x320` = 800 units above the ground
#      (0x4fad88) — but if the thing standing on the discovery's cell is a
#      building of subtype `0x12` (18 = M_BUILDING_LIBRARY, which is the
#      engine's internal name for the Vault of Knowledge; the debug table
#      spells it "Library"), the height and the position both come from
#      `FUN_00404540(vault, 1, &pos)` at 0x4fadf8 instead: the building's
#      MARKER POINT 1.
#      That marker table is `objects/SHAPES.DAT`, loaded whole into
#      `DAT_0059df3c` by `FUN_0040c880 @0x40c880` in 0x30-byte records, and
#      indexed per orientation by OBJS record bytes `+0x2c..+0x2f` — a field
#      `tools/convert_models.py` reads past. obj193's are `[59, 60, 61, 62]`,
#      and all four of those SHAPES records carry the same two markers:
#        marker 0 = (0x28, 0x1e, 0x28)   marker 1 = (0x28, 0x43, 0x28)
#      decoded by 0x404540 as x = byte*0x20, HEIGHT = byte*0x10, y = byte*0x20
#      against a record base of -4 cells, so both markers sit at the vault's
#      3x3 centre and marker 1 is **0x43 * 0x10 = 1072 altitude units** up.
#      That is the check this decode did not have to pass: the vault model is
#      1756 source units at draw scale 150, i.e. 1029 units tall, so marker 1
#      floats the glyph 43 units — 4% — clear of the spire's tip. Nothing in
#      SHAPES.DAT knows how tall obj193 is.
#   3. THE CLOUD. A second thing is created below the glyph (0x4fae8f):
#      `FUN_004ed8a0(6, 8, 0xff, pos)`, dressed with
#      `FUN_004ee700(it+0x33, 0x2b, 0x589)` — **anim 0x2b, sprite base
#      0x589 = 1417** — and seated at `glyph_altitude - 0x50` (0x4faefb), 80
#      units lower. Anim 0x2b's record is `01 0e 00 04 01 00 00 00 01 04 00`:
#      **14 frames** (1417..1430) and tint byte 0, so this one DOES go through
#      AL0 — `EffectSprites.white_texture` is exactly the right call.
#      The art is a puff whose colour CYCLES: an AL0-block census over the 14
#      frames runs yellow -> orange -> red -> white -> blue -> green -> yellow,
#      around a near-white core. The playtester's "pale GREEN smoke" is frames 11-14 of
#      that cycle caught mid-phase, not a green sprite.
#      Seat both by the FEET, as Main._fx_run_apply does for every other
#      effect sprite, and the decoded 80-unit drop puts the glyph's centre
#      within 28 units (0.11 wu) of the cloud's — i.e. the glyph lands in the
#      middle of the puff. Under centre-anchoring it would be 80 units high.
#      The 80 is not a free parameter that happens to look right; it is the
#      number that makes feet-anchoring centre the glyph.
#      THE RATE (DECODED 2026-10-12): anim 0x2b's kind byte (+4) is 1, so
#      FUN_004ee7b0 (0x4ee7f8) adds record +3 = 4 to the frame counter `+0x37`
#      per call and wraps at frames*4 — ONE FRAME A DRAWN FRAME (the caller is
#      the draw block's FUN_004ee770, 0x4a4c9a), 14 frames = 0.35 s a colour
#      cycle at 40 fps. This file used to step it once a game turn (1.2 s).
#   4. THE COUNTDOWN (the Discovery only; the marker has none). From then on
#      the discovery watches its own cell for a
#      person (`thing[+0x2a] == 1`) with an owner, not flagged 0x800, and
#      passing `FUN_004f62c0(person, 0x1d)` (0x4faf79) — CORRECTED 2026-10-04:
#      that is the FREE Discovery's claim test (command 0x1d); a Vault's
#      Discovery is a dormant template its trigger clones (worship.md §6). On a hit
#      (0x4faf9e) it stores that player, plays sound event **0x70**, and sets
#      `word [+0x7a] = 0x52` — **82 game turns**. It writes `byte [+0x7f] = 6`
#      and then immediately `= 1` four instructions later (0x4fafa8 /
#      0x4fafbc), so the 6 is dead and the effective value is ONE: the cloud
#      is destroyed on the very next turn (`FUN_004edcf0`, 0x4fb020) and
#      `+0x35 |= 0x10` is raised on the glyph. When the 82 turns run out the
#      grant is applied — `0x408e30`/`0x408e90` for a building, the spell
#      setters for a spell — and the discovery destroys itself (0x4fb07a),
#      taking the glyph with it.
#
# WHAT THIS FILE DOES WITH THAT
#   * The glyph and the cloud are children of the vault's holder and exist
#     from `setup()` — the 6/10 marker is made at load and dresses on its
#     first think. They stand until `hide_display()` (the sim's marker_gone);
#     `begin()` (the door) does not touch them.
#   * The grant is not something a renderer can know. `set_grant()` takes it,
#     `set_grant_from_level()` finds it in the parsed level (the `6/2` record
#     sharing the vault's cell), and with neither the glyph falls back to
#     sprite 1056, the `?` — which is the engine's own literal for a kind it
#     has no art for, not a placeholder of ours.
#   * Sounds (0x70, and 0x9f for the door and the sink) are Main's. A head's
#     Discovery carries the same display and Main draws that one.

const EffectSprites = preload("res://render/EffectSprites.gd")
const SpriteAnchor = preload("res://render/SpriteAnchor.gd")

# REST is obj192, the engine's shape 154: door DOWN, brazier open. The Vault's
# create (FUN_00402ec0, subtype 0x12, 0x402fbf-0x403013) first dresses it with
# the building table's shape 152 (obj190) through the state-2 enter, then
# OVERWRITES that with FUN_004ee700(vault+0x33, class 5, 0x9a) at 0x402fe8 —
# static shape 154. popTB agrees at 0x42e358. An earlier decode stopped at the
# 152 step and rested the vault on obj190, so begin() snapped the door shut and
# raised it again (2026-10-12: "the vault door went from open to fully
# closed then opened"). The playtester's own 2026-08-04 note — "door spawns closed,
# brazier open" — and the let's play at 585-598 s both show the shut door.
#
# The lifecycle: OPENING (obj192 -> obj191, the door only, from the order's
# state 3) -> OPEN, held until close() — the order's state 8, with the shaman
# back outside; there is no timer -> CLOSING (obj191 -> obj193, door and
# brazier together) -> SHUT, until the sim's building state 5 starts moving it
# (set_sink) -> SINKING -> DONE when the sim deletes it (finish).
enum { REST, OPENING, OPEN, CLOSING, SHUT, SINKING, DONE }

# The four poses, world 0's numbering. Which of them is the mesh's BASE and
# which are blend shapes depends on how the caller spelled the chain; setup()
# works that out from the blend-shape names.
const POSE_REST := "obj192"       # engine shape 154 — the standing vault (0x402fe8)
const POSE_DOOR_OPEN := "obj191"  # engine 153 — door up, brazier open
const POSE_DOOR_SHUT := "obj192"  # engine 154 — door down, brazier open
const POSE_ALL_SHUT := "obj193"   # engine 155 — door down, brazier shut

# The engine's ~12 Hz GAME TURN — only the shaman-less harness's hold is timed
# in turns here; everything that moves runs on the anim clock. Mirrors
# Main.REINC_TURN_S, which is the same constant for the same reason.
const GAME_TURN_S := 0.083

# `0x28` — the step count passed to FUN_004f14b0 at person states 3 and 8. One
# step per call of FUN_004ee7b0, i.e. per DRAWN FRAME — Main's anim tick (see
# the header): a second at the stock 40 fps.
const MORPH_STEPS := 40
# Person states 5 and 6, `+0x70 = 0x18` each: how long she is inside with the
# door standing open — the harness's hold when there is no shaman.
const INSIDE_TURNS := 48

# Altitude units per world unit — the engine's 256-per-cell, which this
# project renders as 1 cell = 1 wu (CLAUDE.md, GlobeMesh's flat-world header).
const ALT_PER_WU := 256.0
# SHAPES.DAT records 59-62, marker 1: 0x43 * 0x10.
const ICON_ALT := 1072.0
# `sub ax, 0x50` at 0x4faefb.
const CLOUD_DROP := 80.0

const CLOUD_BASE := 1417        # 0x589, pushed at 0x4fae9d
const CLOUD_FRAMES := 14        # anim 0x2b record +1 = 0x0e
const ICON_UNKNOWN := 1056      # 0x420, the engine's own literal for kind 6

# Grant KINDS, as `docs/formats/level-dat.md` reads them out of the `6/2`
# record's `+10` and the think function switches on them at 0x4fb041.
const GRANT_BUILDING := 2
const GRANT_SPELL := 11
# The level record that carries the grant: CAT_SITE (6) type 2, the Discovery.
const SITE_CAT := 6
const SITE_GRANT_TYPE := 2

# word [0x5a80de + 62*id] — the spell table's +14, one row below the panel
# glyph at +12 that gamedata/spells.json already carries. Ids 19 and 20
# (Magical Shield, Bloodlust) really do point outside the 1056-1083 band, at
# 414/415; those are the same 28x25 size as the rest and sit one atlas row
# above them, so the band is two rows, not one. Neither is reachable from a
# campaign Vault (both are guest spells).
const SPELL_ICON := [0, 1057, 1058, 1059, 1060, 1061, 1062, 1063, 1064, 1065,
	1066, 1067, 1068, 1069, 1070, 1071, 1072, 1073, 1056, 414, 415, 1074]
# word [0x5a7232 + 76*id]. Index is the engine's own building id, the one the
# debug name table at 0x00454050 spells out (7 = Warrior Train, 18 = Library).
# 1075 is the generic building glyph every id without art of its own uses.
const BUILDING_ICON := [0, 1075, 1075, 1075, 1076, 1079, 1080, 1077, 1078,
	1075, 1075, 1075, 1075, 1081, 1081, 1082, 1082, 1083, 1075, 1075, 0]

# World units per art pixel: DECODED (Main.SPRITE_WORLD_PER_TEXEL, the sprite
# scaler 0x476090 inverted at the pivot: D / (8 * zoom_ref) with VCONFIG's
# slant 6500 and zoom 40786). Every effect and unit sprite takes the one engine
# sprite path, so the glyph uses the same number. Duplicated rather than
# imported because Main owns that constant and a RefCounted cannot reach it.
# (It was BRAVE_WORLD_HEIGHT / 26 = 0.01923, an estimate 3.5% small.)
const FX_WORLD_PER_PX := 6500.0 / (8.0 * 40786.0)

var state := REST
var _holder: Node3D
var _mi: MeshInstance3D
var _shapes := 0
# Pose name -> blend shape index, with -1 meaning "this pose IS the mesh's
# base". Filled in setup() from the blend-shape names, so the animator works
# whichever way round the caller spelled the chain.
var _slot := {}

# The directed morph's phase, `+0x72 >> 2`: whole steps, one per anim tick.
var _step := 0
var _held := 0.0            # seconds OPEN, for the harness's hold only

# The OPEN door is held until close() — the Library order's state 8 calls it
# when the shaman is back at the door. A harness run with no shaman
# (`--vault-open`) sets this >= 0 to close on a timer instead; -1 means
# "wait for close()", the engine's behaviour. A timer close raises
# `timer_closed` so Main can run the sim's state 8 for it.
var hold_seconds := -1.0
var timer_closed := false

# --- the reward display -------------------------------------------------------
var _icon: Sprite3D = null
var _cloud: Sprite3D = null
var _grant_kind := 0
var _grant_id := 0
var _grant_forced := false  # --vault-grant wins over whatever the sim says
var _cloud_frame := 0

# The effect bank and the atlas image are process-wide: every vault on the map
# draws the same fourteen cloud frames, and tinting one is a per-texel GDScript
# pass, so they must be built once and shared.
static var _fx = null
static var _atlas_img: Image = null
static var _plain_cache := {}


func setup(holder: Node3D, mi: MeshInstance3D) -> bool:
	if holder == null or mi == null or mi.mesh == null:
		return false
	var mesh := mi.mesh as ArrayMesh
	if mesh == null:
		return false
	_holder = holder
	_mi = mi
	_shapes = mesh.get_blend_shape_count()
	# ModelLoader names each blend shape after the frame it came from, so the
	# poses that are NOT named are the base. Either spelling reaches all four.
	# (POSE_REST IS POSE_DOOR_SHUT — the engine rests on shape 154 — so it is
	# keyed once.) obj190, the building table's 152, stays a slot because it
	# is still the mesh chain's base on the caller's side.
	_slot = {"obj190": -1, POSE_DOOR_OPEN: -1, POSE_DOOR_SHUT: -1,
		POSE_ALL_SHUT: -1}
	for i in range(_shapes):
		var n := mesh.get_blend_shape_name(i)
		if _slot.has(n):
			_slot[n] = i
	_set_pose(POSE_REST, POSE_REST, 0.0)
	_read_grant_override()
	_build_display()
	return true


# What this Vault hands out: `kind` is the `6/2` record's `+10` (2 = building,
# 11 = spell) and `id` its `+11`. Safe to call before or after `setup()`.
func set_grant(kind: int, id: int) -> void:
	if _grant_forced:
		return
	_grant_kind = kind
	_grant_id = id
	_apply_icon()


# The same thing, found in a parsed level. `objs` is `LevelObjects.parse`'s
# output; the grant is the `6/2` record sharing the vault's cell (level-dat.md:
# "a site is two records at one cell", and level 1's three markers each point
# at exactly the grant on their own cell). Returns true if one was found.
func set_grant_from_level(objs: Array, gx: int, gy: int) -> bool:
	for o in objs:
		if int(o.get("cat", 0)) != SITE_CAT:
			continue
		if int(o.get("type", 0)) != SITE_GRANT_TYPE:
			continue
		if int(o.get("x", -1)) != gx or int(o.get("y", -1)) != gy:
			continue
		set_grant(int(o.get("grant_type", 0)), int(o.get("grant_model", 0)))
		return true
	return false


# The hfx sprite the engine picks for a grant — the whole of step 1 in the
# header, as one function. Returns ICON_UNKNOWN for anything it has no table
# for, which is what the engine does for kind 6.
static func icon_for_grant(kind: int, id: int) -> int:
	if kind == GRANT_SPELL and id >= 0 and id < SPELL_ICON.size():
		return SPELL_ICON[id]
	if kind == GRANT_BUILDING and id >= 0 and id < BUILDING_ICON.size():
		return BUILDING_ICON[id]
	return ICON_UNKNOWN


# The 6/10 marker is deleted (sim/Worship.gd `marker_gone`, at the grant's
# fire): the glyph and the cloud go with it.
func hide_display() -> void:
	for s in [_icon, _cloud]:
		if s != null and is_instance_valid(s):
			(s as Node3D).queue_free()
	_icon = null
	_cloud = null


# The order's state 3 — the door morph 154 -> 153. Idempotent while running.
func begin() -> void:
	if state == REST:
		state = OPENING
		_step = 0


# The order's state 8 (and its tail): FUN_004f14b0(vault, 152, 153, 155, 40)
# — the morph 153 -> 155, both parts at once. A directed morph RESTARTS from
# its from-shape, so a call mid-opening, mid-closing or at rest jumps to the
# door-up pose 153 first, exactly as the engine's would; a Vault already at
# 155 is left alone (the tail tests `+0x33 != 0x9b`).
func close() -> void:
	if state in [REST, OPENING, OPEN, CLOSING]:
		state = CLOSING
		_step = 0
		_set_pose(POSE_DOOR_OPEN, POSE_ALL_SHUT, 0.0)


# The sim's building state 5 has moved the Vault: `alt` is its altitude
# relative to the ground under it (`+0x41 - ground`, <= 0), applied to the
# CHILD so a terrain reseat of the holder cannot pop it back up.
func set_sink(alt: int) -> void:
	if state == DONE:
		return
	if state != SINKING:
		_set_pose(POSE_ALL_SHUT, POSE_ALL_SHUT, 0.0)
		state = SINKING
	if _mi != null:
		_mi.position = Vector3(0.0, float(mini(alt, 0)) / ALT_PER_WU, 0.0)


# The sim deleted it (FUN_004edcf0 at -800): the whole holder goes.
func finish() -> void:
	state = DONE
	if _holder != null and is_instance_valid(_holder):
		_holder.queue_free()
	_holder = null
	_mi = null


# `ticks` is Main's anim-tick count — the DRAWN-FRAME clock the engine steps
# morphs and effect sprites on (FUN_004ee770 from the draw block, 0x4a4c9a).
# `delta` only times the harness's hold.
func advance(delta: float, ticks: int) -> void:
	_advance_display(ticks)
	_advance_life(delta, ticks)


func _advance_life(delta: float, ticks: int) -> void:
	match state:
		OPENING:
			# Person state 3: morph 154 -> 153 over 40 steps. The DOOR only.
			_step += ticks
			if _step >= MORPH_STEPS:
				_set_pose(POSE_DOOR_OPEN, POSE_DOOR_OPEN, 0.0)
				state = OPEN
				_held = 0.0
			else:
				_set_pose(POSE_DOOR_SHUT, POSE_DOOR_OPEN, float(_step) / float(MORPH_STEPS))
		OPEN:
			# Person states 4-7: held until close() (state 8); only a
			# shaman-less harness run closes on a timer.
			_held += delta
			if hold_seconds >= 0.0 and _held >= hold_seconds:
				timer_closed = true
				close()
		CLOSING:
			# Person state 8: morph 153 -> 155 over 40 steps. The door AND the
			# brazier, in one blend, because that is the one call the engine
			# makes.
			_step += ticks
			if _step >= MORPH_STEPS:
				_set_pose(POSE_ALL_SHUT, POSE_ALL_SHUT, 0.0)
				state = SHUT
			else:
				_set_pose(POSE_DOOR_OPEN, POSE_ALL_SHUT, float(_step) / float(MORPH_STEPS))


# Blend directly from pose `a` to pose `b`, as the engine's directed morph does
# (FUN_0049bf80 takes a FROM shape and a TO shape and interpolates between them,
# skipping whatever keyframes lie between). Godot's blend shapes are RELATIVE —
# vertex(pose) = base + delta(pose) — so (1-t)*pose_a + t*pose_b is exactly
# weight (1-t) on a's shape and t on b's, with the base contributing the rest.
# A pose that IS the base has no shape and simply contributes nothing.
func _set_pose(a: String, b: String, t: float) -> void:
	if _mi == null or _shapes == 0:
		return
	var u: float = clampf(t, 0.0, 1.0)
	var sa: int = int(_slot.get(a, -1))
	var sb: int = int(_slot.get(b, -1))
	for i in range(_shapes):
		var w := 0.0
		if i == sa:
			w += 1.0 - u
		if i == sb:
			w += u
		_mi.set_blend_shape_value(i, w)


func is_finished() -> bool:
	return state == DONE


# --- the reward display -------------------------------------------------------


# The shared effect bank. `null` if there is no converted gamedata, in which
# case the whole display is skipped and the vault animates exactly as before.
static func _bank():
	if _fx == null:
		_fx = EffectSprites.new()
		_fx.load_bank()
	return _fx if _fx.loaded else null


# One hfx sprite as the PLAIN palette art it is — no AL0 tint. The discovery's
# glyph is anim 0, tint byte 0xf0 = -16, which is `EffectSprites.TINT_PLAIN`:
# the blitter's `al < -15` branch copies the palette colour straight through.
#
# This belongs in EffectSprites beside `white_texture`, behind the TINT_PLAIN
# it already declares and nothing yet reads — that file is owned by another
# session in this working copy, so the helper lives here for now and reads the
# bank's own atlas path and rects rather than inventing either.
static func _plain_texture(id: int) -> ImageTexture:
	var fx = _bank()
	if fx == null or not fx.rects.has(id):
		return null
	if _plain_cache.has(id):
		return _plain_cache[id]
	if _atlas_img == null:
		_atlas_img = Image.load_from_file(EffectSprites.ATLAS_PNG)
		if _atlas_img == null:
			return null
		if _atlas_img.get_format() != Image.FORMAT_RGBA8:
			_atlas_img.convert(Image.FORMAT_RGBA8)
	var tex := ImageTexture.create_from_image(
		_atlas_img.get_region(fx.rects[id]))
	_plain_cache[id] = tex
	return tex


# Verification hook, in the same family as Main's `--vault-open` and
# `--vault-hold`: `--vault-grant <kind>:<id>` forces what the vault is showing
# so a screenshot can check a real glyph before the sim can name one. Nothing
# in the game path reads it.
func _read_grant_override() -> void:
	var a := LaunchArgs.user_args()
	for i in range(a.size()):
		if a[i] == "--vault-grant" and i + 1 < a.size():
			var bits: PackedStringArray = a[i + 1].split(":")
			if bits.size() == 2:
				_grant_kind = int(bits[0])
				_grant_id = int(bits[1])
				_grant_forced = true


func _build_display() -> void:
	var fx = _bank()
	if fx == null or _holder == null:
		return
	_icon = _make_sprite(ICON_ALT, 1)
	if _icon != null:
		_apply_icon()
	if fx.has_sprite(CLOUD_BASE):
		_cloud = _make_sprite(ICON_ALT - CLOUD_DROP, 0)
		if _cloud != null:
			# Build every frame now. Tinting is a per-texel GDScript pass and
			# doing it lazily lands the cost inside the animation it draws —
			# the same reason Main warms Blast and Lightning at bank load.
			for f in range(CLOUD_FRAMES):
				fx.white_texture(CLOUD_BASE + f)
			_apply_cloud()


# One billboard of the display, seated by its FEET at `alt` altitude units
# above the holder's origin (which sits on the ground under the vault).
func _make_sprite(alt: float, priority: int) -> Sprite3D:
	var s := Sprite3D.new()
	s.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	# Unlit and never a caster, for the reasons Main._make_fx_sprite decodes:
	# effects go down the engine's sprite path, which has no shade field.
	s.shaded = false
	s.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	s.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	s.pixel_size = FX_WORLD_PER_PX
	s.render_priority = priority
	s.position = Vector3(0.0, alt / ALT_PER_WU, 0.0)
	_holder.add_child(s)
	return s


# Seat a sprite by its feet: the node ON the point, the frame hung off it
# bottom-centre in screen space by the class-1 arm's rule (render/SpriteAnchor.gd,
# docs/formats/hspr.md "The anchor") — the same as Main._fx_anchor.
func _seat(s: Sprite3D, alt: float) -> void:
	if s.texture != null:
		s.offset = SpriteAnchor.sprite3d_offset(-1, s.texture.get_width(),
			s.texture.get_height())
	s.position = Vector3(0.0, alt / ALT_PER_WU, 0.0)


func _apply_icon() -> void:
	if not is_instance_valid(_icon):
		return
	var tex := _plain_texture(icon_for_grant(_grant_kind, _grant_id))
	if tex == null:
		tex = _plain_texture(ICON_UNKNOWN)
	_icon.texture = tex
	_seat(_icon, ICON_ALT)


func _apply_cloud() -> void:
	if not is_instance_valid(_cloud):
		return
	var fx = _bank()
	if fx == null:
		return
	_cloud.texture = fx.white_texture(CLOUD_BASE + _cloud_frame)
	_seat(_cloud, ICON_ALT - CLOUD_DROP)


# The marker's clock: the cloud cycles its fourteen frames forever, one frame
# a DRAWN FRAME (anim 0x2b, kind 1, +3 = 4 into `+0x37` per call of
# FUN_004ee7b0) — `ticks` anim ticks this call. Nothing counts down: the
# marker stands until hide_display().
func _advance_display(ticks: int) -> void:
	if not is_instance_valid(_cloud) or ticks <= 0:
		return
	_cloud_frame = (_cloud_frame + ticks) % CLOUD_FRAMES
	_apply_cloud()
