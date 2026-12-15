extends Control
# The world INFO POPUP — how many people are inside a building, and how many
# fit. Decoded 2026-08-08; the full write-up, with every address, is in
# docs/formats/building-info-popup.md. Short version:
#
#   popTB FUN_00411c90 draws it. The layout KIND is byte[thing+0x70], set by
#   the classifier at ~0x004113e8 from the building type record's flag dword
#   +0x48: bit 0x01 -> kind 5 (temple + training huts), bit 0x40 -> kind 6
#   (boat/balloon house), otherwise kind 7 — which is the HUTS and the guard
#   tower. Kind 7 shows the occupants (thing[+0xa6]) against the type's
#   capacity (typerec[+0x20] = 3/4/5 for the three hut sizes) as a row of
#   little unit figures, one slot per place, and up to two progress bars:
#
#     bar 1, when typerec[+0x34] != 0   thing[+0xa0] of typerec[+0x36] (2400)
#            = progress to the UPGRADE. +0x34 is the type this one becomes,
#              so a Large Hut has no such bar.
#     bar 2, when typerec[+0x49] & 4    thing[+0xa4] of FUN_00426220(sub)
#            = progress to the next BRAVE.
#
# Slot art is hfx0-0 75..80, `occupy_brave` ... `occupy_shaman` (16x23), and an
# EMPTY slot is `occupy_brave` drawn under render flag 8 — the ghost0 two-index
# blend, 34% of the sprite over the background (`or [0x009735dc], 8` at
# 0x0041390c, three instructions before an add of 0x258). That is the same
# convention the side panel's empty unit cells already use.
#
# THE ROW, LEFT TO RIGHT, IS DECODED — from the measure pass's own width
# accumulation at 0x004123c7..0x00412521, which adds each element in the order
# it is drawn:
#
#   1. one 6-px column per live bar; kind 7 fills the BIRTH bar's slot
#      ([esp+0x70], 0x00412269) before the UPGRADE bar's ([esp+0x6c],
#      0x00412241), and the paint pass agrees — the birth block at 0x00412ae7
#      tags help id 0x35e "Birth Progress" and runs BEFORE the upgrade block at
#      0x00412c93 (0x361 "Upgrade Progress"). So BIRTH IS THE LEFT COLUMN.
#   2. the occupancy slot run, `(glyph_w + 1) * columns + 4`;
#   3. **only when the building is YOURS** (`thing[+0x2f] == byte[0x884c88]`,
#      0x00412270) and the row has not split, the DISMANTLE BUILDING toggle —
#      see DISMANTLE_GLYPH below;
#   4. rounded up to a multiple of 8.
#
# THERE IS NO BUILDING PICTOGRAM. This file used to draw the planet-overview
# hut icon (`overview_hut_small_0` and friends) in slot 3, and the playtester — who
# recognised it — said so: "that's wrong, the last icon looks to be the icon
# for a 3 person hut that we see on the space map". It is: those sprites
# (hfx 121-170) belong to the space view and nothing else. Enumerated, the
# popup blits exactly 30 sprites and their ids are 2, 39, 40, 46-53, 60-62,
# 75, 80, 81 and the computed `73 + person_subtype` — none of them a building
# glyph, and the only variable-sprite path (the icon strip at 0x00413043) is
# fed by [esp+0xf0]/[esp+0xb0], which are written in exactly two places in the
# whole 11 KB function: the zero-init at 0x00411d3b and the PERSON branch at
# 0x00411f11/0x00411f42. Every building kind (5, 6, 7) leaves the count at 0,
# and 0x00413043 jumps the entire strip on `count == 0`.
#
# THE SCREEN ANCHOR IS DECODED (2026-08-18), and it is NOT the play area's
# corner. `record[+0x0e]`/`[+0x10]` are never written at create time — the
# popup TRACKS ITS BUILDING, so they are recomputed every frame in the draw
# walk, three instructions before the paint call:
#
#   popTB 0x0046cc04   cx = rec.width (+0x12)      ; measured width
#          0x0046cc09  cx >>= 1 (signed)        ; signed halve
#          0x0046cc0d  ax -= cx                   ; ax = item.screen_x - w/2
#          0x0046cc10  rec.x (+0x0e) = ax
#          0x0046cc14  ax = item.screen_y (+0x0c)
#          0x0046cc18  ax -= rec.height (+0x14)  ; minus the measured HEIGHT
#          0x0046cc1c  rec.y (+0x10) = ax
#          0x0046cc20  0x00411b70(...)          ; paint at (+0x0e, +0x10)
#
# i.e. **horizontally CENTRED on the building, with its BOTTOM EDGE on the
# building's projected origin** — the box floats directly above the hut. The
# space view runs the identical code at 0x0042999a-0x004299b2, and D3DPopTB
# has both at 0x0046abe9 and 0x0041eb44. `item+0x0a`/`+0x0c` is the display
# item's screen position, the same bottom-centre anchor every sprite uses
# (0x004298bf subtracts w/2 and the full h from it).
#
# What the item is anchored TO is decoded too: popup create spawns a marker
# thing of category 10 / subtype 3 at EXACTLY the subject's world position
# (a pointer to +0x3d taken at 0x004111ff, handed straight to the thing-create
# 0x4affa0 at 0x00411228 — no offset), and the renderer projects it through
# the main camera matrix (0x00470fd6 feeds its altitude word[+0x41] to the
# projector 0x0046ea30) and files it as display item TYPE 11 (0x0047101f).
#
# THE PAINT GEOMETRY IS DECODED TOO (2026-10-05, §7.3 of the doc): there is no
# box, only abutting bevelled cells — one per column bar, one for the whole slot
# run, one for the dismantle button, one for a trainer's top bar. Column bars
# are a plain 4-px fill rising in a FIXED colour (birth green, upgrade and
# worship red); only the trainer's top bar is a positional display. This file
# used to draw one big gold box with a white/black bevel and every bar as
# digits in tribe colours; the playtester, comparing a head popup with the original:
# "that looks wrong". What stays OPEN is listed in the doc's §7.3.11 (the
# blink gate and the dissolve are decoded and built, ui/PopupDissolve.gd;
# one-popup-per-type is not built).

const PanelChrome = preload("res://ui/PanelChrome.gd")
const LevelStats = preload("res://sim/LevelStats.gd")
const PopupDissolve = preload("res://ui/PopupDissolve.gd")
const DrawClock = preload("res://sim/DrawClock.gd")
const DISSOLVE_SHADER := "res://render/popup_dissolve.gdshader"

# --- decoded design-space geometry -------------------------------------------

# `[esp+0x8c] += 6` per bar column, 0x004123dc and the three `add ... 6` after
# it. DECODED.
const BAR_W := 6.0
# The total width is rounded up to a multiple of 8 at 0x0041259f, and the block
# is centred on the anchor x at 0x0041269c. DECODED.
const WIDTH_QUANTUM := 8.0
# Slots are laid out `sprite_width + 1` apart (0x0041247b: `(w + 1) * count`).
# DECODED.
const SLOT_GAP := 1.0
# a compare of the slot count with 8 at 0x0041242d / 0x00412440: at eight slots or more the row
# splits into two, with `(n + 1) & ~1` halved for the column count. DECODED.
const SLOT_TWO_ROW_AT := 8
# The `+ 4` the layout adds to each measured run (0x00412488, 0x004124ac).
# DECODED.
const RUN_PAD := 4.0

# --- the CELLS (docs/formats/building-info-popup.md §7.3.1) ---------------------
# There is no box. The popup is a strip of abutting bevelled cells, one per
# element, each fill [X+1, X+W-1) x [Y+1, Y+H-1) in pal 0x9a, then 1-px lines:
# left and top in 0x9d, right (H-1 long) and bottom in 0x96, drawn in that
# order, all half-open. DECODED (0x0041272d..0x0041280a and its five twins).
const CELL_FILL := Color(223.0 / 255.0, 155.0 / 255.0, 31.0 / 255.0)    # 0x9a
const CELL_LIGHT := Color(247.0 / 255.0, 215.0 / 255.0, 123.0 / 255.0)  # 0x9d
const CELL_DARK := Color(135.0 / 255.0, 75.0 / 255.0, 39.0 / 255.0)     # 0x96
# Render flag 0x10: D3D fills at alpha 256 - 85 = 171; popTB's ghost0 table is
# the same 66/34 split. DECODED.
const CELL_ALPHA := 171.0 / 256.0
# The LINES are where the builds differ: popTB blends them like the fill, D3D's
# line routine (0x005166c0) tests only flag 8 and draws them opaque. The 1080p
# let's play fits the blended ones (edge RMS 12.7 vs 31.1, §7.3.8), so they
# blend here; one variable, so a D3D-faithful path can set it to 1.0.
var line_alpha := CELL_ALPHA

# The COLUMN bars' fills are fixed named colours, not the tribe's: the table at
# 0x884c8c that FUN_00450fc0 resolves per palette (nearest white, black, red,
# green, ...). DECODED, §7.3.3. Opaque.
const COL_BIRTH := Color(47.0 / 255.0, 171.0 / 255.0, 99.0 / 255.0)    # green 0xe4
const COL_RED := Color(255.0 / 255.0, 37.0 / 255.0, 0.0)                # red 0x8b
const COL_WHITE := Color(1.0, 1.0, 1.0)                                 # white 0x82
const COLUMN_COLOUR := {"birth": COL_BIRTH, "upgrade": COL_RED,
	"health": COL_WHITE, "worship": COL_RED}
# "Black" from the same table: (12,12,12)'s nearest, 0xac on pal0-0. The glyph
# drop shadow and every silhouette.
const SHADOW := Color(11.0 / 255.0, 15.0 / 255.0, 11.0 / 255.0)
const COLUMN_W := 6
const SLOT_ROW_PAD := 5               # Hrow = h75 + 5 (0x004125ce)

# The TRAINER top bar's main colour is the LOCAL player's tribe colour,
# `byte[0x005a17ac + 5*[0x884c88]]` — byte +4 of panel-layout.md's stride-5
# tribe record `db df da 04 de`. pal0-0 entries de / f4 / ec / e2. DECODED.
const TRIBE_BAR := [
	Color(103.0 / 255.0, 111.0 / 255.0, 223.0 / 255.0),   # 0xde blue
	Color(163.0 / 255.0, 19.0 / 255.0, 0.0),              # 0xf4 red
	Color(163.0 / 255.0, 119.0 / 255.0, 19.0 / 255.0),    # 0xec yellow
	Color(23.0 / 255.0, 103.0 / 255.0, 63.0 / 255.0),     # 0xe2 green
]

# Its vernier digits climb from `min(0xf0 - k, 0xef)` (0x00412853/0x00412876);
# with the shipped maxima k is 1..4, so only 0xec..0xef are ever reached.
# pal0-0 0xef down to 0xe0.
const DIGIT_RAMP := [
	Color(251.0 / 255.0, 215.0 / 255.0, 95.0 / 255.0),    # 0xef
	Color(219.0 / 255.0, 179.0 / 255.0, 63.0 / 255.0),    # 0xee
	Color(191.0 / 255.0, 147.0 / 255.0, 39.0 / 255.0),    # 0xed
	Color(163.0 / 255.0, 119.0 / 255.0, 19.0 / 255.0),    # 0xec
	Color(135.0 / 255.0, 83.0 / 255.0, 27.0 / 255.0),     # 0xeb
	Color(107.0 / 255.0, 55.0 / 255.0, 31.0 / 255.0),     # 0xea
	Color(79.0 / 255.0, 35.0 / 255.0, 27.0 / 255.0),      # 0xe9
	Color(51.0 / 255.0, 23.0 / 255.0, 23.0 / 255.0),      # 0xe8
	Color(147.0 / 255.0, 243.0 / 255.0, 203.0 / 255.0),   # 0xe7
	Color(99.0 / 255.0, 223.0 / 255.0, 159.0 / 255.0),    # 0xe6
	Color(63.0 / 255.0, 207.0 / 255.0, 119.0 / 255.0),    # 0xe5
	Color(47.0 / 255.0, 171.0 / 255.0, 99.0 / 255.0),     # 0xe4
	Color(35.0 / 255.0, 139.0 / 255.0, 79.0 / 255.0),     # 0xe3
	Color(23.0 / 255.0, 103.0 / 255.0, 63.0 / 255.0),     # 0xe2
	Color(15.0 / 255.0, 71.0 / 255.0, 43.0 / 255.0),      # 0xe1
	Color(7.0 / 255.0, 39.0 / 255.0, 19.0 / 255.0),       # 0xe0
]
# The trainer bar's values are the building's 16-bit fields `<< 12`
# (0x004120fe / 0x00412111), which is what makes it a multi-digit display.
const TOP_BAR_SHIFT := 12

# The ghost0 blend strength — 34% of the sprite over the background, the one
# panel-layout.md pins to `ghost[a][b] = nearest(0.34*a + 0.66*b)`. An EMPTY
# slot is the brave's black SILHOUETTE at this strength (FUN_005123c0 under
# flag 8, 0x00413905), not his art — the footage settles it (blue channel 6,
# where the art at 34% would give ~70). DECODED.
const EMPTY_SLOT_FADE := 0.34
# Render flag 0x10, as the tail draws under it (0x0041487c).
const FLAG10_ALPHA := CELL_ALPHA

# THE TAIL — hfx 52, a 16x34 orange cone thinning to a white wisp, blitted
# centred under the box (`x + (w - tail_w) / 2`, y = the box's bottom;
# 0x00414871..0x004148a3) whenever the popup has slots or icons to show
# (0x00414852..0x0041486b). Its height is part of the MEASURED height
# (an add of [esp+0x7c] at 0x00412649), so box_origin's "bottom edge on the
# anchor" puts the TAIL'S tip on the anchor and the box a tail's length above
# it — the footage shows exactly that over a hut and over a stone head.
const TAIL_GLYPH := "popup_tail"
# The WOOD row (§7.3.6): hfx 40, a 16x15 log, `n40 = F+0x9c` of them, the
# first `F+0xd4` solid (shadow + log), the rest a 34% black silhouette. A
# scenery cell's popup (kind 4) fills both from FUN_004a77d0 — the wood on the
# cell / 100 (FUN_00504060 0x5043c6 -> record +0x6a, measure 0x504fc4) — so a
# tree shows only solid logs.
const WOOD_GLYPH := "popup_wood"

# THE PERSON POPUP (kind 2, popTB 0x00411f01; §7.4 of the doc). Only your own
# people get one: the query handler's person arm (0x0048c4de) creates it when
# `thing[+0x2f] == byte[0x884c88]` and sends an enemy down another path. It
# draws two cells and the tail:
#   * the HEALTH column — `[esp+0x94]` = +0x6e (health) of `[esp+0x4c]` =
#     +0x6c (max), white, gated on the max being non-zero (0x004123f6);
#   * the ORDER strip — one hfx 25..39 glyph per command he holds, from
#     FUN_0047bf20 (the current command, then the queue), or hfx 39 alone
#     when `+0xa7` (his current command TYPE) is 0. Measured as
#     `2 + sum(w + 1) + 2` wide (0x00412539..0x00412571) and `h32 + 5` tall
#     (0x0041260a), glyphs from (x + 2, Y0 + 2) stepping `w + 1`, each with a
#     drop shadow in pal 0x96 — the cells' DARK line colour, not the slots'
#     black — at (+1, +1) (0x00413263..0x004132ab).
# The MEASURED width is not the drawn one: it is the columns plus
# `8 * w32 + 12` (0x00412587..0x00412591), i.e. room for the eight icons the
# queue can hold, so the box stays centred on the person however few he has.
const ORDER_GLYPH := "order_%d"
const ORDER_IDLE := 39                 # 0x00411f1c: count 1, icon 0x27
const ORDER_REF := "order_32"          # w32/h32: sprite 32's size is the unit
const ORDER_PAD := 2                   # each side of the run
const ORDER_ROW_PAD := 5               # h32 + 5
const ORDER_RESERVE := 8               # icons' worth of measured width ...
const ORDER_RESERVE_PAD := 12          # ... plus 12
const HELP_DISEMBARK := 861            # 0x35d "Disembark From Vehicle: ..." (popTB 0x413ef7)
const HELP_ORDERS := 852               # 0x354 "Current Followers' Commands: |}zoom to destination."
const HELP_HEALTH := 853               # 0x355 "The health of your Follower."
const WOOD_ROW_PAD := 5               # h40 + 5, as Hrow = h75 + 5
const WOOD_STEP_PAD := 1              # (w40 + 1) per log

# WHICH GLYPH FILLS A FILLED SLOT IS ARITHMETIC, NOT A TABLE: the painter reads
# the occupant thing's subtype at `[edi+0x2b]` (0x00413757) and blits sprite
# `subtype + 0x49` (an add of 0x49 at 0x00413822, then a shift left by 3 into the sprite
# table at 0x00413848). DECODED.
const SLOT_SPRITE_BASE := 73
# The subtypes come from the person type table (D3D `0x005a7060`, stride 50),
# whose +0x00/+0x02 are the own/enemy `lang00` indices. Read out, they are
# 1 Wildman, 2 Brave, 3 Warrior, **4 Preacher, 5 Spy, 6 Firewarrior**,
# 7 Shaman — NOT the 4 spy / 5 firewarrior / 6 preacher this file and
# docs/formats/panel-layout.md both used to claim. That earlier order was read
# off the lang00 STRING ORDER (902 Shaman, 903 Brave, 904 Warrior, 905
# Firewarrior, 906 Preacher, 907 Spy) rather than off the table, and the strings
# are not in subtype order. Four independent witnesses now agree:
#
#   * the person type table's own tooltip pair — subtype 4 -> 906 "Preacher:"
#     and 928 "%s Preacher.", 5 -> 907/930 Spy, 6 -> 905/926 Firewarrior;
#   * the side panel's five unit cells, whose `+0x37` types are 2, 3, 6, 4, 5
#     and whose tooltips 762-766 read Braves, Warriors, Firewarriors,
#     Preachers, Spies in that order (docs/formats/panel-layout.md's own
#     decode, whose prose then names them wrongly);
#   * `sim/Person.gd`'s M_PERSON numbering — RELIGIOUS 4, SPY 5,
#     SUPER_WARRIOR 6 — pinned there from the constant.dat binding table;
#   * `subtype + 73` landing on HFX_Defs.h's own sprite names for all six
#     (75 brave, 76 warrior, 77 preacher, 78 spy, 79 firewarrior, 80 shaman).
#     Under the old order three of the six missed.
#
# Subtype 1 (Wildman) maps to hfx 74, which is a 9x5 mark and not a figure at
# all — and a wildman cannot be housed, so that slot is unreachable. No entry:
# `slot_glyph` returns "" and the painter skips, rather than substituting art
# the engine would never draw. `occupy_other` (hfx 81) is NOT a building's
# fallback either — the per-slot jump table at 0x00414998, indexed through the
# byte table at 0x004149ac by the popup thing's category − 2, sends category 7
# alone to 0x00413930 (sprite 81); a building (category 2) always goes to
# 0x00413747, the subtype path.
# Not a person subtype: the occupant code for a swamp's slot (category 7 goes to
# 0x00413930, sprite 81, instead of the subtype path).
const SLOT_OTHER := 0x100
const SLOT_GLYPH := {
	2: "occupy_brave",         # hfx 75
	3: "occupy_warrior",       # 76
	4: "occupy_preacher",      # 77
	5: "occupy_spy",           # 78
	6: "occupy_firewarrior",   # 79
	7: "occupy_shaman",        # 80
}
const EMPTY_GLYPH := "occupy_brave"

# THE GLYPH AT THE RIGHT END IS THE DISMANTLE TOGGLE — hfx 46-51, a 23x23 gold
# button, and it is drawn ONLY for a building you own (`[esp+0x88]`, set at
# 0x004121e1 when `thing[+0x2f] == byte[0x884c88]`). Its block is 0x00413b4c..
# 0x00413d7c, and it names itself: 0x00413cce writes `word [0x5be204] = 0x35c`,
# and `lang00` 860 is "Dismantle Building: {}toggle deconstruction.". The
# measure pass reserves exactly this element's width — 0x004123b7 reads
# `word [sprite_table + 0x174]`, i.e. sprite 46's width field (46*8 + 4), and
# 0x004124e2 adds it + 4. DECODED.
#
# Two states, chosen by `byte[thing+0x9d] & 0x80` (0x0041228b -> [esp+0x18]):
#
#   flag CLEAR -> hfx 49, or 50 while the pointer is over the button
#                 (`[esp+0x64]`, 0x00413d10)
#   flag SET   -> hfx 46, alternating with 47 on the global blink at
#                 `byte[0x87ff1f]` (0x00413cf5)
#   either     -> +2 (48 / 51) laid over the top when hovered and
#                 `byte[0x87e547]` is set (0x00413d45) — the white flash mask
#
# 49 draws an intact hut with a stack of logs; 46 draws a hollowed-out hut with
# the logs already stacked. That reading — flag set means deconstruction is in
# PROGRESS — is INFERENCE from the art plus the blink; the flag's writer is not
# decoded. Nothing in this repo models it yet, so we always draw the idle pair.
#
# NOT CONVERTED YET. `tools/convert_ui.py` exports `hfx0-0` by name and hfx
# 46-51 are unnamed in HFX_Defs.h, so `gamedata/ui_chrome/` has no PNG for them
# and `_tex` returns null — in which case this draws NOTHING and reserves no
# width, which is the honest state. To ship it, add to `convert_ui.py`'s
# `chrome_named`:
#     chrome_named[46] = "popup_dismantle_busy"
#     chrome_named[47] = "popup_dismantle_busy_alt"
#     chrome_named[48] = "popup_dismantle_busy_lit"
#     chrome_named[49] = "popup_dismantle"
#     chrome_named[50] = "popup_dismantle_hover"
#     chrome_named[51] = "popup_dismantle_lit"
# and rerun the converter (never hand-copy into gamedata/ — CLAUDE.md rule 3).
const DISMANTLE_GLYPH := "popup_dismantle"
const DISMANTLE_GLYPH_HOVER := "popup_dismantle_hover"
const DISMANTLE_GLYPH_BUSY := "popup_dismantle_busy"
const DISMANTLE_GLYPH_BUSY_ALT := "popup_dismantle_busy_alt"

# The vehicle popup's DISEMBARK FROM VEHICLE button (lang00 861), hfx 60 / 61.
# popTB 0x413f00..0x413f35: ENABLED it is sprite 61 while the pointer is inside
# its cell and 60 otherwise; DISABLED it is 60 through render flag 8, the 34%
# ghost (the art itself, via FUN_0050edd0, not a silhouette).
const DISEMBARK_GLYPH := "popup_disembark"
const DISEMBARK_GLYPH_HOVER := "popup_disembark_hover"

# The engine's own "is this mine" test is `thing[+0x2f] == byte[0x884c88]`, the
# LOCAL player; Main computes it and passes `"mine"` (and `"local"`, the tribe
# whose colour the trainer top bar uses, 0x412270) on every info dict.

# The lang00.dat tooltip index is the type record's +0x04 (own) / +0x06 (enemy),
# read by FUN_004f0f90 @0x004f0f90. The strings themselves are not converted
# into gamedata/ yet, so the titles below are transcribed from lang00.dat and
# are the engine's own words. DECODED (the mapping), TRANSCRIBED (the text).
const TITLE := {
	1: "Small Hut", 2: "Medium Hut", 3: "Large Hut", 4: "Guard Tower",
	5: "Temple", 6: "Spy Training Hut", 7: "Warrior Training Hut",
	8: "Firewarrior Training Hut", 13: "Boat House", 14: "Boat House",
	15: "Balloon Hut", 16: "Balloon Hut", 17: "Guard Post",
}

# --- state --------------------------------------------------------------------

var design_scale := 1.0          # screen px per design unit; Main sets it
# The ANCHOR POINT, in design units: the building's own projected screen
# position (`item+0x0a`/`+0x0c`). NOT the box's top-left — `box_origin` below
# applies the engine's centre-and-lift. Main refreshes it every frame.
var anchor := Vector2.ZERO
# The rect the last `_draw` actually painted, in the UI layer's own space.
# Verification only — `--hover` prints it so a render can be checked against a
# number instead of by eye (CLAUDE.md: resolve the whole field to screen
# coordinates, not a count).
var last_box := Rect2()
# Where the tail sprite's top-left was drawn (design px). For a not-mine
# two-row popup its tip lands 28 px below the marker (§7.3.12, faithful).
var last_tail := Vector2.ZERO
# THE CLICKABLE PARTS (0x5066a8 / 0x506b9c, decoded 2026-10-11): each OWN
# occupant's slot `[gx, gx+16] x [gy, gy+23]` (17x24, inclusive) and the
# dismantle cell, in screen pixels, refreshed by every paint so the hit test
# and the picture can never disagree. [{slot: i | dismantle: true, rect}]
var _hits: Array = []
const SLOT_HIT := Vector2(17, 24)
const SELECTED_GLYPH := "popup_selected"      # hfx 53
# THE HOVERED PATCH AND THE SELECTED ARROW, DECODED (D3D 0x5066cc..0x506721 and
# 0x506780..0x5067be; popTB 0x4137ca): a hovered own occupant sits on an
# OPAQUE rect of palette index 0x9a (CELL_FILL; flag 0x10 was cleared at
# 0x50644e) from (gx + 1, gy + 1) to (gx + 1 + W, gy + 2 + H), W = 16 the slot,
# H = 23 the glyph — [gx+1, gx+17) x [gy+1, gy+25). A selected one gets hfx 53
# at (gx + (16 - 9) / 2, gy - 1), over the cell's top line. Oracle
# popup_slot_marks.
const HOVER_PATCH := CELL_FILL
const SLOT_W := 16
const SLOT_GLYPH_H := 23
const SELECTED_DY := -1

static func hover_patch_rect(gx: int, gy: int) -> Rect2i:
	return Rect2i(gx + 1, gy + 1, SLOT_W, SLOT_GLYPH_H + 1)

static func selected_arrow_pos(gx: int, gy: int, arrow_w: int) -> Vector2i:
	var d := SLOT_W - arrow_w
	return Vector2i(gx + (d / 2 if d >= 0 else -((-d) / 2)), gy + SELECTED_DY)


# What the pointer is over: {"slot": i} / {"dismantle": true} / {}.
func hit(pos: Vector2) -> Dictionary:
	if _target.is_empty():
		return {}
	for h in _hits:
		if (h["rect"] as Rect2).has_point(pos):
			return h
	return {}
var _target: Dictionary = {}
static var _tex_cache := {}

# --- the open / close DISSOLVE (building-info-popup.md 7.3.13, popTB only) --------
#
# CREATE (FUN_00411040) gives a record three phases: open (mode 1, 3 drawn
# frames), hold (20; 16 for buildings - Main times that), close (3). In a mode-1
# phase the popup is blitted through a mask that FUN_00414b60 steps once per
# drawn frame; style = a global counter, +1 per CREATE, cycling 1..13. The driver
# runs once per DRAWN frame (DrawClock). `dissolve_on` is Settings.popup_dissolve
# ("off" = the D3D build's look: shown and hidden at once, no mask).
static var dissolve_on := true
static var _style_counter := 0          # [0x87e546]
const PHASE_FRAMES := 3
const PHASE_NONE := 0
const PHASE_OPEN := 1
const PHASE_CLOSE := 2
var _phase := PHASE_NONE
var _style := 0
var _shown := 0                         # masked frames drawn so far
var _mask: PopupDissolve = null
var _mask_rect := Rect2()               # the CREATE box, design units
var _mask_size := Vector2i.ZERO         # W x H of the last drawn box
var _mat: ShaderMaterial = null
var _mask_tex: ImageTexture = null
var _dissolve_draws := 0                # masked paints made (tests, --hover)


# The next style: +1 per CREATE, wrapping 14 -> 1, so 1..13 and never 0.
static func next_style() -> int:
	_style_counter += 1
	if _style_counter >= 14:
		_style_counter = 1
	return _style_counter


func in_dissolve() -> bool:
	return _phase != PHASE_NONE


func dissolve_phase() -> int:
	return _phase


func dissolve_style() -> int:
	return _style


func _begin_phase(phase: int) -> void:
	_phase = phase
	# One style per CREATE: the open and close phases of a record both carry the
	# counter's value at the time it was made.
	if phase == PHASE_OPEN:
		_style = next_style()
	_shown = 0
	_mask = null
	if phase == PHASE_CLOSE:
		# A close builds at once from the size of the last drawn box.
		_build_mask(_mask_size.x, _mask_size.y)


func _build_mask(width: int, height: int) -> void:
	if width <= 0 or height <= 0:
		_phase = PHASE_NONE
		return
	_mask = PopupDissolve.new()
	_mask.init(_style, _phase == PHASE_OPEN, width, height, PHASE_FRAMES, randi())
	_mask.step()                        # the first masked frame's mask
	_shown = 1
	_upload_mask()


func _upload_mask() -> void:
	if _mask == null:
		return
	var img := _mask.to_image()
	if _mask_tex == null or _mask_tex.get_size() != Vector2(img.get_size()):
		_mask_tex = ImageTexture.create_from_image(img)
	else:
		_mask_tex.update(img)


func _ensure_material() -> void:
	if _mat != null:
		return
	var sh = load(DISSOLVE_SHADER)
	if sh == null:
		return
	_mat = ShaderMaterial.new()
	_mat.shader = sh
	material = _mat


# One DrawClock step of the driver FUN_00411900: phase 3 deletes the record.
func _phase_step() -> void:
	if _phase == PHASE_NONE or _mask == null:
		return
	if _shown >= PHASE_FRAMES:
		var was := _phase
		_phase = PHASE_NONE
		_mask = null
		if was == PHASE_CLOSE:
			_target = {}
			visible = false
		if _mat != null:
			_mat.set_shader_parameter("active", false)
		queue_redraw()
		return
	_mask.step()
	_shown += 1
	_upload_mask()
	queue_redraw()


func _process(_delta: float) -> void:
	if _phase != PHASE_NONE and DrawClock.steps > 0:
		_phase_step()


# Called by both painters once the measured box is known: the mask (built on
# the first draw of an opening popup) and the shader's view of it.
func _dissolve_paint(box: Rect2, s: float) -> void:
	_mask_rect = box
	_mask_size = Vector2i(int(box.size.x), int(box.size.y))
	if _phase == PHASE_NONE:
		return
	if _mask == null:
		_build_mask(_mask_size.x, _mask_size.y)
		if _mask == null:
			return
	_ensure_material()
	if _mat == null or _mask_tex == null:
		return
	var origin := get_global_transform_with_canvas() * (box.position * s)
	_mat.set_shader_parameter("mask", _mask_tex)
	_mat.set_shader_parameter("origin", origin)
	_mat.set_shader_parameter("px", s)
	_mat.set_shader_parameter("msize", Vector2(_mask_size))
	_mat.set_shader_parameter("active", true)
	_dissolve_draws += 1


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Scaled pixel art stays crisp (Settings.popup_scale may be fractional).
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	visible = false


# `info` is what Main hands us, all of it already in Buildings.gd's terms:
#   subtype     int    the building type, 1..19 (unused by the paint — the
#                      popup has no per-type art; kept for the caller's sake)
#   occupants   Array  one PERSON SUBTYPE per person inside (2 = brave)
#   capacity    int    typerec[+0x20]
#   tribe       int    0..3, for the bar's most significant digit
#   bars        Array  of {"value": int, "max": int}, in the engine's own
#                      LEFT-TO-RIGHT order: BIRTH first, UPGRADE second (kind
#                      7 fills [esp+0x70] then [esp+0x6c], and the paint pass
#                      runs them in that order — see the file header)
#   top_bar     Dict   optional {"value", "max"}: kind 5's horizontal bar
#   mine        bool   optional; the engine's `thing[+0x2f] == byte[0x884c88]`.
#                      Gates the dismantle toggle. Defaults to tribe == 0.
#   dismantling bool   optional; `byte[thing+0x9d] & 0x80`. Nothing models it.
#   wood        Dict   optional {"max": n40, "have": delivered}: the WOOD row
func set_target(info: Dictionary) -> void:
	# A CREATE: nothing was showing, or it was already on its way out.
	var fresh := (_target.is_empty() or _phase == PHASE_CLOSE) and not info.is_empty()
	_target = info
	visible = not info.is_empty()
	if dissolve_on and fresh:
		_begin_phase(PHASE_OPEN)
	elif info.is_empty():
		_phase = PHASE_NONE
		_mask = null
	queue_redraw()


func clear_target() -> void:
	# popTB: the hold ends and the popup CLOSES through the mask (3 frames)
	# before the record is deleted; D3D hides it at once.
	if dissolve_on and visible and not _target.is_empty() and _phase != PHASE_CLOSE \
			and _mask_size.x > 0 and _mask_size.y > 0:
		_begin_phase(PHASE_CLOSE)
		queue_redraw()
		return
	_target = {}
	visible = false
	_phase = PHASE_NONE
	_mask = null
	if _mat != null:
		_mat.set_shader_parameter("active", false)
	queue_redraw()


static func _tex(name: String) -> Texture2D:
	if _tex_cache.has(name):
		return _tex_cache[name]
	var t := PanelChrome.texture(name)
	_tex_cache[name] = t
	return t


# Which glyph fills slot `i`. Filled slots take the occupant's own unit glyph
# (sprite SLOT_SPRITE_BASE + subtype); empty ones are `occupy_brave` at
# EMPTY_SLOT_FADE (0x0041390c's render flag 8). A subtype we have no art for
# returns "" and the painter skips it — see SLOT_GLYPH for why there is no
# fallback glyph.
# Kind 6 (the boat / balloon house, 0x505065) sets "mine" to 1 UNCONDITIONALLY -
# only kind 7 tests the owner (building-info-popup.md kind table). The flag
# gates the Dismantle toggle, so an enemy's yard shows it too.
static func mine_flag(is_yard: bool, owner: int, local: int) -> bool:
	return true if is_yard else owner == local


static func slot_glyph(occupants: Array, i: int) -> String:
	if i < occupants.size():
		if int(occupants[i]) == SLOT_OTHER:
			return "occupy_other"          # hfx 81: category 7 (a swamp), 0x00413930
		return SLOT_GLYPH.get(int(occupants[i]), "")
	return EMPTY_GLYPH


# Is the toggle at the right end drawn? `[esp+0x88]` only — the engine draws it
# for every building type you own, hut or not, and for none you do not.
# THE TUTORIAL BIT (`[0x89c668] & 4`, level 79 / 54; D3DPopTB 0x5052c1:
# a byte test of [0x89c668] against 4, zero skips; then mine = 0 and dismantle_set = 0, DECODED
# 2026-10-21, building-info-popup.md): in the tutorial every popup is drawn as
# NOT MINE, every kind, before it is measured - no dismantle toggle, its set
# state forced clear, the one-row not-mine layout.
static func tutorial_view(info: Dictionary) -> Dictionary:
	var out := info.duplicate()
	out["mine"] = false
	out["dismantling"] = false
	return out


static func shows_dismantle(info: Dictionary) -> bool:
	return bool(info.get("mine", false))


# The popup's two blink bytes come off the GAME-TURN counter ([0x88571c], the
# main loop's table at 0x4ba7bb: [0x87ff1c + d + 1] = (turn / d) & 1), NOT wall
# time. [0x87ff1f] (d = 2) swaps the busy toggle's sprites 46 / 47: 2 turns on,
# 2 off. [0x87ff21] (d = 4) gates the STARVED rows: a thing with
# `+0x14 & 0x1000` set draws its upgrade column, trainer top bar and the wood
# row's missing logs only while the phase is 1 - 4 turns on, 4 off.
static func busy_alt(turn: int) -> bool:
	return LevelStats.blink(turn, 2)


static func starved_hidden(starved: bool, turn: int) -> bool:
	return starved and not LevelStats.blink(turn, 4)


# Which of the toggle's two states. `byte[thing+0x9d] & 0x80`, which nothing in
# this repo models yet, so `dismantling` is false everywhere for now.
static func dismantle_glyph(dismantling: bool, hovered: bool, turn := 0) -> String:
	if dismantling:
		return DISMANTLE_GLYPH_BUSY_ALT if busy_alt(turn) else DISMANTLE_GLYPH_BUSY
	return DISMANTLE_GLYPH_HOVER if hovered else DISMANTLE_GLYPH


static func slot_is_empty(occupants: Array, i: int) -> bool:
	return i >= occupants.size()


# 0x0041242d..0x00412479: below eight slots one row, otherwise `(n + 1) & ~1`
# halved. Returns [columns, rows].
static func slot_grid(capacity: int) -> Array:
	if capacity < SLOT_TWO_ROW_AT:
		return [maxi(capacity, 0), 1 if capacity > 0 else 0]
	return [((capacity + 1) & ~1) / 2, 2]


# The measured width in DESIGN units, the engine's own accumulation: one 6-px
# column per bar, then the slot run `(glyph_w + 1) * columns + 4`, then the
# dismantle toggle's `sprite46_w + 4` (0x004124e2) — but ONLY below eight slots,
# because at eight the row splits and the toggle moves INTO the end of row 1
# (a compare of the slot count with 8 at 0x004124ec; §7.3.12 - NOT the second row). The full
# measure, with the mine column, is `layout()`; this is the one-row shorthand. Then round up to a multiple of 8
# (0x0041259f). `button_w` of 0 means no toggle: not ours, or no art for it.
static func measure_width(capacity: int, bars: int, glyph_w: float,
		button_w: float = 0.0) -> float:
	var grid := slot_grid(capacity)
	var w := float(bars) * BAR_W
	if int(grid[0]) > 0:
		w += (glyph_w + SLOT_GAP) * float(grid[0]) + RUN_PAD
	if button_w > 0.0 and capacity < SLOT_TWO_ROW_AT:
		w += button_w + RUN_PAD
	return ceilf(w / WIDTH_QUANTUM) * WIDTH_QUANTUM


# THE BUILDING-POPUP LAYOUT, §7.3.2 + §7.3.12, as one pure function so the
# painter and the tests read the same numbers. Everything is in engine pixels
# RELATIVE TO the content's top-left (x0, y0). Inputs:
#   capacity  crew/slot count (rounded to even here when >= 8, 0x0041242d)
#   own       `mine` (`F+0x88`): for a plan, a SHELL is up (plan[+0x92] != 0)
#   button_w  the dismantle/disembark art's width, 0 for none
#   ncols     bar columns; n40 logs; gw/gh glyph size; w40/h40 log size; top bar
# THE ONE THING WORTH KNOWING: the measure doubles the height only when `own`
# (Hrow' = 28 * (own and two ? 2 : 1), 0x004125b3) but the paint always draws
# both rows, so a NOT-mine two-row popup is drawn 28 px taller than the box was
# sized for and its tail tip lands 28 px below the marker. Faithful (both
# builds); `drawn_h` vs `hc` is that gap.
static func layout(capacity: int, own: bool, button_w: int, ncols: int,
		n40: int, gw: int, gh: int, w40: int, h40: int,
		has_top: bool = false, tail_w: int = 16) -> Dictionary:
	var cap := capacity
	if cap >= SLOT_TWO_ROW_AT:
		cap = (cap + 1) & ~1                                   # 0x0041242d
	var two := cap >= SLOT_TWO_ROW_AT                          # 0x00412440
	var cols := cap
	if two:
		cols = cap / 2 + (1 if own else 0)                     # 0x00412447..76
	var wslot := (gw + int(SLOT_GAP)) * cols + int(RUN_PAD) if cap > 0 else 0
	var wwood := (w40 + WOOD_STEP_PAD) * n40 + int(RUN_PAD) if n40 > 0 else 0
	var warea := maxi(wslot, wwood)
	var bcell := button_w + int(RUN_PAD) if button_w > 0 else 0   # 27
	var wbtn := bcell if not two else 0       # added to Wc ONLY with one row
	var wc := COLUMN_W * ncols + warea + wbtn
	var w8 := (wc + 7) & ~7
	var hrow := gh + SLOT_ROW_PAD if cap > 0 else 0
	var hwood := h40 + WOOD_ROW_PAD if n40 > 0 else 0
	var top := 6 if has_top else 0
	# MEASURED height: two rows counted only when mine.
	var hc := hrow * (2 if (own and two) else 1) + hwood + top
	var cut := bcell if (own and two) else 0
	var n1 := cap
	if two:
		n1 = cap / 2 - (1 if own else 0)                       # 0x004133c5
	var w1 := warea - cut                                      # 0x00413404
	var off := ((warea - wslot) >> 1) + 1
	# DRAWN rows: a running y, not the measured height.
	var y := top
	var row1_y := y
	y += hrow                    # after row 1 (the dismantle shares row 1's y)
	var row2_y := y
	if two:
		y += hrow
	var wood_y := y
	y += hwood
	return {
		"cap": cap, "two": two, "cols": cols, "wslot": wslot, "wwood": wwood,
		"warea": warea, "wbtn": wbtn, "bcell": bcell, "wc": wc, "w8": w8,
		"ox": (w8 - wc) >> 1, "hrow": hrow, "hwood": hwood, "hc": hc,
		"n1": n1, "n2": cap - n1 if two else 0, "w1": w1, "off": off,
		"row1_y": row1_y, "row2_y": row2_y, "dismantle_x": w1,
		"dismantle_y": row1_y,      # the END OF ROW 1, never row 2
		"wood_y": wood_y, "wood_w": warea + (0 if two else wbtn),
		"wood_first_x": ((warea - wwood) >> 1) + 2,
		"tail_x": (wc - tail_w) >> 1, "tail_y": y,
		"has_tail": cap > 0 or n40 > 0, "drawn_h": y,
	}


# Every slot's glyph position (relative to row 1's cell origin) and whether it is EMPTY, for a
# `layout()` result. Row 2 continues the GLOBAL slot index - slot i >= n1 sits
# at column i - n1 of row 2, but is filled or empty by `i` against the whole
# occupant list (0x004140d4), so delivered crew fill row 1 and then row 2.
static func slots(L: Dictionary, occupants: Array, gw: int) -> Array:
	var out: Array = []
	var n1 := int(L["n1"])
	for i in range(int(L["cap"])):
		var in1 := i < n1
		out.append({"i": i,
			"x": int(L["off"]) + (gw + int(SLOT_GAP)) * (i if in1 else i - n1),
			"y": 1 + (0 if in1 else int(L["hrow"])),
			"empty": slot_is_empty(occupants, i)})
	return out


# The box's TOP-LEFT from the anchor point and the measured box size — the
# engine's `record[+0x0e]/[+0x10]` write, decoded (see the file header):
#
#   +0x0e = anchor_x - (width sar 1)     0x0046cc04..0x0046cc10
#   +0x10 = anchor_y -  height           0x0046cc14..0x0046cc1c
#
# Only the WIDTH is shifted, and a measured width is never negative, so `sar`
# and a truncating divide agree here; floorf is the literal transcription. The
# consequence worth pinning is that an ODD width leaves its spare pixel on the
# RIGHT. DECODED, both call sites, both builds.
static func box_origin(at: Vector2, total: Vector2) -> Vector2:
	return Vector2(at.x - floorf(total.x * 0.5), at.y - total.y)


# The trainer TOP BAR, §7.3.4 verbatim: every digit is drawn into the same
# strip from the same left edge, least significant first, then the main bar in
# the local tribe's colour last — so what shows is the main bar plus, past its
# end, whichever finer digit is longer (a vernier). `value`/`maximum` are the
# already-shifted numbers; `length` is L = Wc - 2. Returns
# [{"len": px, "colour": Color}] in DRAW ORDER (the main bar last).
static func top_bar_segments(value: int, maximum: int, length: int,
		tribe: int) -> Array:
	var out: Array = []
	if length <= 0:
		return out
	var k := 0
	var q := maximum / length
	var e := q
	while length < q:                          # 0x00412837..0x00412851
		e = q
		k += 1
		q = q / length
	var c := 0xf0 - k
	while maximum > e and e > 0:               # 0x00412876..0x004128f4
		c = mini(c, 0xef)
		out.append({"len": mini(((value % e) * length) / e, length),
			"colour": DIGIT_RAMP[clampi(0xef - c, 0, DIGIT_RAMP.size() - 1)]})
		c += 1
		e *= length
	var main := mini(value * length / maximum, length) if maximum > 0 else length
	out.append({"len": main,
		"colour": TRIBE_BAR[clampi(tribe, 0, TRIBE_BAR.size() - 1)]})
	return out


# A column bar's fill height, §7.3.3: `max(v, 0) * (Hc - 2) / max`, truncating
# and NOT clamped (the sim keeps its values in range).
static func column_fill(value: int, maximum: int, hc: int) -> int:
	if maximum <= 0:
		return 0
	return maxi(value, 0) * (hc - 2) / maximum


# The person popup's measure, §7.4: [Wc, W8, Hc, strip_w] in engine pixels.
# `icon_widths` are the order glyphs' own widths, in strip order.
static func person_measure(has_health: bool, icon_widths: Array, w32: int,
		h32: int) -> Array:
	var wc0 := COLUMN_W if has_health else 0
	if icon_widths.is_empty():
		return [wc0, (wc0 + 7) & ~7, 0, 0]
	var strip := ORDER_PAD * 2
	for w in icon_widths:
		strip += int(w) + 1
	return [wc0 + strip,
		(wc0 + ORDER_RESERVE * w32 + ORDER_RESERVE_PAD + 7) & ~7,
		h32 + ORDER_ROW_PAD, strip]


static var _silhouettes := {}

# A glyph's opaque pixels as plain white, for modulating to one flat colour —
# FUN_005123c0's "paint a sprite in ONE palette index" (vtable +0x3c).
static func _silhouette(name: String) -> Texture2D:
	if _silhouettes.has(name):
		return _silhouettes[name]
	var t := _tex(name)
	var out: Texture2D = null
	if t != null:
		var img := t.get_image()
		img.convert(Image.FORMAT_RGBA8)
		for yy in range(img.get_height()):
			for xx in range(img.get_width()):
				var c := img.get_pixel(xx, yy)
				if c.a > 0.0:
					img.set_pixel(xx, yy, Color(1, 1, 1, c.a))
		out = ImageTexture.create_from_image(img)
	_silhouettes[name] = out
	return out


# One bevelled cell, §7.3.1, at engine pixels (the canvas is scaled once).
func _cell(x: int, y: int, w: int, h: int) -> void:
	if w < 2 or h < 2:
		return
	var fill := CELL_FILL
	fill.a = CELL_ALPHA
	draw_rect(Rect2(x + 1, y + 1, w - 2, h - 2), fill, true)
	var lc := CELL_LIGHT
	lc.a = line_alpha
	var dc := CELL_DARK
	dc.a = line_alpha
	draw_rect(Rect2(x, y, 1, h), lc, true)               # left,  y in [Y, Y+H)
	draw_rect(Rect2(x, y, w, 1), lc, true)               # top,   x in [X, X+W)
	draw_rect(Rect2(x + w - 1, y, 1, h - 1), dc, true)   # right, y in [Y, Y+H-1)
	draw_rect(Rect2(x, y + h - 1, w, 1), dc, true)       # bottom


func _draw() -> void:
	if _target.is_empty():
		return
	if _target.has("person"):
		_draw_person()
		return
	var capacity := int(_target.get("capacity", 0))
	var occupants: Array = _target.get("occupants", [])
	var bars: Array = _target.get("bars", [])
	var tribe := int(_target.get("tribe", 0))
	var top_bar: Dictionary = _target.get("top_bar", {})

	var glyph := _tex(EMPTY_GLYPH)
	if glyph == null:
		return                      # assets missing: draw nothing, not a guess
	var gw := int(glyph.get_width())        # 16, w75
	var gh := int(glyph.get_height())       # 23, h75
	var own := bool(_target.get("mine", false))

	# The dismantle toggle, for a building you own (see DISMANTLE_GLYPH) - or, on
	# a VEHICLE's popup, the disembark button in the same cell (kinds 9+,
	# `[esp+0x17]`; no kind has both).
	var button: Texture2D = null
	var disembark: Dictionary = _target.get("disembark", {})
	if not disembark.is_empty():
		button = _tex(DISEMBARK_GLYPH_HOVER if bool(disembark.get("enabled", false))
			and bool(disembark.get("hover", false)) else DISEMBARK_GLYPH)
	elif shows_dismantle(_target):
		button = _tex(dismantle_glyph(bool(_target.get("dismantling", false)),
			false, int(_target.get("turn", 0))))

	# The MEASURE, §7.3.2 + §7.3.12, in engine pixels (see `layout`).
	var wood: Dictionary = _target.get("wood", {})
	var n40 := maxi(int(wood.get("max", 0)), 0)
	var log_tex := _tex(WOOD_GLYPH) if n40 > 0 else null
	if log_tex == null:
		n40 = 0
	var w40 := int(log_tex.get_width()) if log_tex != null else 0
	var h40 := int(log_tex.get_height()) if log_tex != null else 0
	var has_top := int(top_bar.get("max", 0)) > 0
	var tail := _tex(TAIL_GLYPH) if capacity > 0 or n40 > 0 else null
	var tail_h := int(tail.get_height()) if tail != null else 0
	var tail_w := int(tail.get_width()) if tail != null else 16
	var L := layout(capacity, own, int(button.get_width()) if button != null else 0,
		bars.size(), n40, gw, gh, w40, h40, has_top, tail_w)
	capacity = int(L["cap"])
	var warea := int(L["warea"])
	var wc := int(L["wc"])
	var w8 := int(L["w8"])
	var hrow := int(L["hrow"])
	var hwood := int(L["hwood"])
	var hc := int(L["hc"])          # MEASURED: places the box, sizes the bars

	# The anchor rule (§1.1) on the MEASURED box (W8, Hc + tail), then the
	# content centred inside it: ox = (W8 - Wc) >> 1. Nothing is drawn for W8.
	var s := maxf(design_scale, 0.01)
	var org := box_origin(anchor / s, Vector2(w8, hc + tail_h))
	var x0 := int(floorf(org.x)) + ((w8 - wc) >> 1)
	var y0 := int(floorf(org.y))
	draw_set_transform(Vector2.ZERO, 0.0, Vector2(s, s))
	last_box = Rect2(Vector2(x0, y0) * s, Vector2(wc, hc) * s)
	_dissolve_paint(Rect2(Vector2(floorf(org.x), floorf(org.y)), Vector2(w8, hc + tail_h)), s)
	_hits.clear()
	var selected: Array = _target.get("selected_slots", [])
	var hover_slot := int(_target.get("hover_slot", -1))

	var y := y0
	var blink_hide := starved_hidden(bool(_target.get("starved", false)), int(_target.get("turn", 0)))
	# 1. The trainer TOP BAR, then everything below starts 6 lower.
	if has_top:
		_cell(x0, y0, wc, 6)
		for seg in top_bar_segments(
				int(top_bar.get("value", 0)) << TOP_BAR_SHIFT,
				int(top_bar.get("max", 0)) << TOP_BAR_SHIFT, wc - 2, int(_target.get("local", 0))):
			if int(seg["len"]) > 0 and not blink_hide:
				draw_rect(Rect2(x0 + 1, y0 + 1, int(seg["len"]), 3), seg["colour"], true)
		y = y0 + 6

	# 2..5. The column bars, left to right, each its own cell of full height.
	var x := x0
	for i in range(bars.size()):
		var b: Dictionary = bars[i]
		var kind := String(b.get("kind", "birth" if i == 0 else "upgrade"))
		_cell(x, y, COLUMN_W, hc)
		var seg := column_fill(int(b.get("value", 0)), int(b.get("max", 0)), hc)
		if seg > 0 and not (kind == "upgrade" and blink_hide):
			draw_rect(Rect2(x + 1, y + hc - 1 - seg, 4, seg),
				COLUMN_COLOUR.get(kind, COL_BIRTH), true)
		x += COLUMN_W

	# 7./10. The slot cells (§7.3.12). ROW 1 is `n1` figures (cap/2 - 1 when
	# mine and two-row, leaving the dismantle cell at its right end), ROW 2 is
	# the rest, one cell Warea wide. The occupant index is GLOBAL: row 2 carries
	# on down the list. Rows are drawn from a RUNNING y, not from the measured
	# height - a not-mine two-row popup therefore overflows its box by 28.
	var two := bool(L["two"])
	var y_row1 := y
	if capacity > 0:
		_cell(x, y, int(L["w1"]), hrow)
		if two:
			_cell(x, y + hrow, warea, hrow)
		var empty_name := String(_target.get("empty_glyph", EMPTY_GLYPH))
		var regen := bool(_target.get("regen", false))
		var sil_empty := _silhouette(empty_name)
		for e in slots(L, occupants, gw):
			var i := int(e["i"])
			var gx := x + int(e["x"])
			var gy := y + int(e["y"])
			if not bool(e["empty"]):
				var name := slot_glyph(occupants, i)
				var g := _tex(name)
				if g == null:
					continue
				if own:
					_hits.append({"slot": i, "rect": Rect2(Vector2(gx, gy) * s, SLOT_HIT * s)})
					if i == hover_slot:
						draw_rect(Rect2(hover_patch_rect(gx, gy)), HOVER_PATCH, true)
				# Its opaque black drop shadow at (+1,+1), then the glyph.
				var sh := _silhouette(name)
				if sh != null:
					draw_texture(sh, Vector2(gx + 1, gy + 1), SHADOW)
				draw_texture(g, Vector2(gx, gy))
				if i < selected.size() and bool(selected[i]):
					var arrow := _tex(SELECTED_GLYPH)
					if arrow != null:
						draw_texture(arrow, Vector2(selected_arrow_pos(gx, gy, arrow.get_width())))
			elif sil_empty != null:
				if regen:
					# A regenerating head: a SOLID silhouette plus its shadow
					# (0x0041398c..0x004139e0).
					draw_texture(sil_empty, Vector2(gx + 1, gy + 1), SHADOW)
					draw_texture(sil_empty, Vector2(gx, gy), SHADOW)
				else:
					var ghost := SHADOW
					ghost.a = EMPTY_SLOT_FADE
					draw_texture(sil_empty, Vector2(gx, gy), ghost)
		y += hrow                 # after row 1; the toggle shares row 1's y

	# 8. The DISMANTLE cell at the right end of ROW 1, button at (+3, +3):
	# x + w1 = x + Warea for one row, x + Warea - 27 for two.
	if button != null and int(L["bcell"]) > 0:
		var bx := x + int(L["dismantle_x"])
		var bw := int(L["bcell"])
		var by := y_row1 + int(L["dismantle_y"]) - int(L["row1_y"])
		_cell(bx, by, bw, hrow)
		if not disembark.is_empty():
			# 9. The DISEMBARK cell: the art itself at 34% when disabled.
			var tint := Color(1, 1, 1, 1.0 if bool(disembark.get("enabled", false))
				else EMPTY_SLOT_FADE)
			draw_texture(button, Vector2(bx + 3, by + 3), tint)
			# The hover writes help id 0x35d whether the button is enabled or
			# not (0x413eac..0x413ef7 tests only the pointer in the cell).
			_hits.append({"disembark": true, "help": HELP_DISEMBARK,
				"enabled": bool(disembark.get("enabled", false)),
				"rect": Rect2(Vector2(bx, by) * s, Vector2(bw, hrow) * s)})
		else:
			draw_texture(button, Vector2(bx + 3, by + 3))
			_hits.append({"dismantle": true,
				"rect": Rect2(Vector2(bx, by) * s, Vector2(bw, hrow) * s)})
	if two:
		y += hrow                 # after row 2

	# 11. The WOOD row at the running y, Warea (+ Wbtn with one row) wide; logs
	# from x + ((Warea - Wwood) >> 1) + 2, step w40 + 1, at y + 2.
	var wwood := int(L["wwood"])
	if n40 > 0:
		_cell(x, y, int(L["wood_w"]), hwood)
		var have := clampi(int(wood.get("have", n40)), 0, n40)
		var sil := _silhouette(WOOD_GLYPH)
		for i in range(n40):
			var lx := x + ((warea - wwood) >> 1) + 2 + (w40 + WOOD_STEP_PAD) * i
			var ly := y + 2
			if i < have:
				if sil != null:
					draw_texture(sil, Vector2(lx + 1, ly + 1), SHADOW)
				draw_texture(log_tex, Vector2(lx, ly))
			elif sil != null and not blink_hide:
				var ghost := SHADOW
				ghost.a = EMPTY_SLOT_FADE
				draw_texture(sil, Vector2(lx, ly), ghost)
		y += hwood

	# 12. The TAIL, centred on Wc (not W8), its top at the RUNNING y - NOT at
	# y0 + Hc (§7.3.12 step 8). For a not-mine two-row popup that is 28 px below
	# the marker, which is what the original draws.
	if tail != null:
		last_tail = Vector2(x0 + ((wc - tail_w) >> 1), y)
		draw_texture(tail, last_tail, Color(1, 1, 1, FLAG10_ALPHA))
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


# Kind 2, popTB 0x00412d17 (health) and 0x00413043..0x004133b2 (orders).
func _draw_person() -> void:
	var ref := _tex(ORDER_REF)
	if ref == null:
		return                      # assets missing: draw nothing, not a guess
	var w32 := int(ref.get_width())
	var h32 := int(ref.get_height())
	var idle := bool(_target.get("idle", false))
	var ids: Array = [ORDER_IDLE] if idle else _target.get("icons", [])
	var glyphs: Array = []
	var widths: Array = []
	for id in ids:
		var t := _tex(ORDER_GLYPH % int(id))
		if t != null:
			glyphs.append([ORDER_GLYPH % int(id), t])
			widths.append(int(t.get_width()))
	var maxh := int(_target.get("max_health", 0))
	var m := person_measure(maxh != 0, widths, w32, h32)
	var wc := int(m[0])
	var w8 := int(m[1])
	var hc := int(m[2])
	var tail := _tex(TAIL_GLYPH) if not glyphs.is_empty() else null
	var tail_h := int(tail.get_height()) if tail != null else 0

	var s := maxf(design_scale, 0.01)
	var org := box_origin(anchor / s, Vector2(w8, hc + tail_h))
	var x0 := int(floorf(org.x)) + ((w8 - wc) >> 1)
	var y0 := int(floorf(org.y))
	draw_set_transform(Vector2.ZERO, 0.0, Vector2(s, s))
	last_box = Rect2(Vector2(x0, y0) * s, Vector2(wc, hc) * s)
	_dissolve_paint(Rect2(Vector2(floorf(org.x), floorf(org.y)), Vector2(w8, hc + tail_h)), s)
	_hits.clear()

	var x := x0
	if maxh != 0 and hc > 0:
		_cell(x, y0, COLUMN_W, hc)
		var seg := column_fill(int(_target.get("health", 0)), maxh, hc)
		if seg > 0:
			draw_rect(Rect2(x + 1, y0 + hc - 1 - seg, 4, seg), COL_WHITE, true)
		_hits.append({"help": HELP_HEALTH,
			"rect": Rect2(Vector2(x, y0) * s, Vector2(COLUMN_W, hc) * s)})
		x += COLUMN_W
	if glyphs.is_empty():
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		return
	_cell(x, y0, int(m[3]), hc)
	var hover := int(_target.get("hover_icon", -1))
	var ix := x + ORDER_PAD
	var iy := y0 + ORDER_PAD
	for i in range(glyphs.size()):
		var name := String(glyphs[i][0])
		var g: Texture2D = glyphs[i][1]
		var w := int(g.get_width())
		# The hovered glyph sits on a 34% patch of the cell fill (flag 8,
		# 0x00413211..0x00413259) — the commands path only; the idle Zzz
		# (0x00413312) sets the help id and nothing else.
		if i == hover and not idle:
			var patch := CELL_FILL
			patch.a = EMPTY_SLOT_FADE
			draw_rect(Rect2(ix, iy, w, h32), patch, true)
		var sh := _silhouette(name)
		if sh != null:
			draw_texture(sh, Vector2(ix + 1, iy + 1), CELL_DARK)
		draw_texture(g, Vector2(ix, iy))
		# The hit box is inclusive on both edges (0x004131b5..0x004131dd).
		var hit := {"help": HELP_ORDERS,
			"rect": Rect2(Vector2(ix, iy) * s, Vector2(w + 1, h32 + 1) * s)}
		if not idle:
			hit["icon"] = i
		_hits.append(hit)
		ix += w + 1
	if tail != null:
		draw_texture(tail, Vector2(x0 + ((wc - int(tail.get_width())) >> 1),
			y0 + hc), Color(1, 1, 1, FLAG10_ALPHA))
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
