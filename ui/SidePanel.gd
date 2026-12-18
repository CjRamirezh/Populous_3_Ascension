@tool
extends PanelContainer
#
# The Populous: The Beginning side panel.
#
# --- HOW THE ENGINE LAYS THIS OUT (decoded from popTB.exe, 2026-08-02) --------
#
# Every UI rect in the original is a 16.16 FRACTION OF THE SCREEN, turned into
# pixels by two functions:
#
#     FUN_00459570 @0x459570   x_px = (screen_w * fx) >> 16
#     FUN_00459590 @0x459590   y_px = (screen_h * fy + screen_h/2) >> 16
#
# so a rect authored in the 640x480 reference screen scales INDEPENDENTLY on
# each axis: x by screen_w/640, y by screen_h/480. The panel is x 0..99 of that
# reference screen and the full height, which makes its on-screen width
#
#     panel_px = 100 * screen_w / 640            (15.625% of the WINDOW WIDTH)
#
# and NOT a fraction of the height, which is what this file used to assume.
# At 4:3 the two agree, which is why 640x480 retail screenshots could never
# separate them; at 16:9 they differ by a third. Measured on the reference
# playthrough (1920x1080 capture of a 1600x900 run): panel 300 px = 15.6% of
# the width, against 21% predicted by the height rule. See docs/formats/
# panel-ui.md, "The panel is authored in a 640x480 screen".
#
# ART IS NOT SCALED WITH THE LAYOUT. The engine blits panel chrome at its own
# pixel size:
#   - tiling fills step by the sprite's own w/h  (FUN_00405a10 @0x405a10, which
#     tiles hfx sprite 712 = PANEL_2_C — the immediate is 0x1640 = 712*8, the
#     record offset in the sprite table at DAT_005a7d50, which is why searching
#     for a literal 712 anywhere in the exe finds nothing);
#   - nine-slice frames blit each piece at native size and TILE the edges and
#     centre (FUN_00406140 @0x406140), never stretching;
#   - only ICON sprites scale, and by the WIDTH ratio on both axes:
#         scale = (screen_w << 16) / 640;  w = w*scale>>16;  h = h*scale>>16
#     (FUN_004018a0 @0x401974, FUN_00405b10 @0x405bd9).
# So the gold wallpaper stays a 32 px tile at every resolution and the panel
# simply shows more of it — 3 tiles across at 640x480, 7.8 at 1600x900, which
# is exactly what the reference capture measures.
#
# THE ELEMENT LIST IS ALSO IN THE EXE, and half of this file now uses it. The
# in-game panel is window id 1 (`0x00577886`), and its elements are a
# 0x42-strided array at `0x00575668` terminated by an element whose type
# (`+0x04`) is 9. Each record carries its rect as plain int16 DESIGN units at
# +0x19/+0x1b (x, y) and +0x21/+0x23 (w, h), its paint callback at +0x29, its
# lang00.dat tooltip index at +0x2d and a per-frame update at +0x3b. The full
# 25-element table is tabulated in docs/formats/panel-layout.md.
#
# Top to bottom. DECODED rows come from that array; the rest are still
# Panel.cpp's (OpenPopulous), whose 640x480 numbers are confirmed to ±1 px
# against a 2.25x reference capture — the spell grid's seams land on x = 1+32c
# and y = 255+44r and the special pair on x = 17/49. Corroborated, not trusted.
#
#   minimap        (0,0) 100x96, chrome drawn ON TOP        DECODED (idx 24)
#   3 tabs         (0/32/64, 86) 34x27 — overlapping        DECODED (idx 4/3/5)
#                  paint at y=86; the CLICK rect is (+0x1d/+0x1f) y=82
#   shaman row     globe (6,122) 24x18                      DECODED (idx 12)
#                  portrait (33,114) 30x35                  DECODED (idx 1)
#                  help "?" (64,114) 13x12                  DECODED (idx 19)
#                  health   (64,126) 10x22                  DECODED (idx 2)
#                  tribes   (78,114/126/138) 20x11          DECODED (idx 9-11)
#                  wallpaper (0,110) 100x64                 DECODED (idx 22)
#   units row      gauge (0,153) + five cells at 16+16i, all 15x36  DECODED
#                  (idx 13-18), wallpaper (0,149) 100x64  DECODED (idx 21)
#   charge bar     (4,190) 92x13 — the SPELL CHARGE RATE     DECODED (idx 20)
#   tab content    (0,204) 100x272; spell tiles 31x43 at (1+32c, 211+44r)
#
# Icons and chrome are the game's own sprites from hfx0-0 and POINT0-0. The
# people/buildings tab geometry is provisional pending video measurement.

signal mode_selected(mode: String)
# The spell tile under the pointer ("" when it leaves): the panel button
# callback 0x0049e7d0 writes it to [0x5cae78], and the range marker's gate
# previews THAT spell's ring whenever none is armed (pointer-and-markers.md).
signal spell_hovered(id: String)
# A spell tile's RIGHT-click (FUN_0049e650): switch its charging, all spells'
# (Shift), or all but this one (Ctrl). Main applies it to sim/SpellCharges.gd.
signal charge_toggle_requested(id: String, shift: bool, ctrl: bool)
signal map_clicked(yaw: float, pitch: float)
signal globe_toggled                 # (retired: element 12 is the COMMANDEE toggle)
signal commandee_toggled             # the mini-globe button (element 12): command 0x5f
# The portrait is a BUTTON, not a picture — see PORTRAIT_CLICK below.
signal portrait_clicked(unit_type: int)
signal help_clicked                  # element 19 "?" (0x49d150): query mode
# RIGHT click on the portrait: element 1's `+0x11` callback, D3D 0x4a1010 —
# `FUN_004de810(7, 0, shift)`, the same cycling zoom the People rows use, with
# state 0 (any). Feedback, 2026-10-21: "right click zooms to the shaman".
signal portrait_zoom(shift: bool)
# The enemy tribe strips, which double as the spy disguise buttons: the strip
# number 1..3 under the pointer (0 = none), and a left press on one.
signal disguise_strip_clicked(n: int)

# Editable in the Godot editor: open ui/SidePanel.tscn, select the root node,
# and adjust these in the Inspector. (The layout itself is built in code —
# these are the design knobs it reads.)
# The UI zoom (Settings.ui_scale). 1.0 is the original's own sizing: chrome art
# at 1:1 screen pixels and the layout at the engine's screen ratios. Main pushes
# the user's setting in; the Inspector lets you preview it.
@export_range(0.5, 3.0, 0.05) var ui_zoom := 1.0:
	set(v):
		ui_zoom = v
		if _layout != null:
			_rebuild()
# How the mini-globe's glyph is centred (Settings.panel_glyphs): "engine"
# (default, and the faithful preset) is 0x405c80's own box centring; "visible"
# is an OPT-IN departure that centres the opaque art on the frame's opaque
# columns. The two agree at 640 and to half a pixel at 800. See
# globe_glyph_visible_x.
# Lay out against this screen size instead of the viewport's (0 = off). For the
# Inspector and for headless tests, where no real window exists to resize.
@export var layout_screen_override := Vector2i.ZERO
@export_enum("visible", "engine") var glyph_centring := "engine":
	set(v):
		if v == glyph_centring:
			return
		glyph_centring = v
		if _layout != null:
			_rebuild()
# How ICON sprites (spell, building, tab and unit glyphs, the globe, the page-turn
# arrow) are sized (Settings.panel_icon_scale): "width" (default, Faithful) is
# the engine's own rule, art px * screen_w/640 on BOTH axes, which on a wide
# window makes a glyph taller against its tile (tiles scale y by screen_h/480).
# "fit" is OURS: art px * min(screen_w/640, screen_h/480), so the icon keeps the
# proportion to its tile it has at 640x480 at every window shape. Frames,
# wallpaper, fonts and element rects are never touched. The live portrait follows
# the same choice (portrait_k).
@export_enum("fit", "width") var icon_scale_mode := "width":
	set(v):
		if v == icon_scale_mode:
			return
		icon_scale_mode = v
		if _layout != null:
			_rebuild()
# How the COUNT digits are sized (Settings.panel_count_scale): "engine" (the
# Faithful default here) blits the font at 1:1 screen pixels as the engine's
# count paints do, whatever the window; "scaled" (OURS, Ascension) draws it at
# count_k, an integer multiple, so it keeps its 640x480 size against its tile.
@export_enum("engine", "scaled") var count_scale_mode := "engine":
	set(v):
		if v == count_scale_mode:
			return
		count_scale_mode = v
		if _layout != null:
			_rebuild()
# --- Inspector knobs ----------------------------------------------------------
#
# Editable live: open ui/SidePanel.tscn, select the root node, change one of
# these and the panel rebuilds in the viewport (@tool, see _ready).
#
# panel_width and minimap_size are OUTPUTS — _rebuild overwrites them from the
# decoded contract every time, so setting them by hand does nothing. They are
# left visible because reading them is useful.
@export var panel_width := 100.0              # READ-ONLY: 100 * viewport_w/640
@export var minimap_size := Vector2(100, 96)  # READ-ONLY
# Fallback colours only, used on a checkout with no converted panel art in
# gamedata/ui_chrome. With the art present nothing here is drawn.
@export var gold := Color(0.79, 0.60, 0.20):
	set(v):
		gold = v
		_editor_rebuild()
@export var gold_light := Color(0.90, 0.74, 0.38):
	set(v):
		gold_light = v
		_editor_rebuild()
# Which page the panel shows. In the editor this is how you look at the other
# two; at runtime Main and the tab buttons drive it.
@export_enum("spell", "build", "people") var start_tab := "spell":
	set(v):
		start_tab = v
		if _layout != null:
			show_tab(v)

# --- The original's own layout metrics ---------------------------------------
#
# From OpenPopulous's src/game/Panel.cpp, which draws the panel with literal
# coordinates. These are the GAME's proportions, not our approximations:
#
#     panel        100 x 476        minimap      (0,0)   100 x 98
#     tabs         y=85  h=27       each 32 wide at x=3, 33, 63
#     shaman area  y=109 h=70       portrait box (32,113) 30 x 35
#     units panel  y=150 h=70       mana bar     (3,190)  92 x 12
#     tab content  y=204 h=272
#
# Everything is scaled from the viewport height, so the panel keeps the
# original's shape at any resolution. Before this the panel was 168 wide with a
# 146x108 minimap — 32% too wide, since the real one is very nearly square.
#
# DESIGN_W/DESIGN_H are the engine's REFERENCE SCREEN, not the panel: every UI
# rect in popTB is a 16.16 fraction of the window, and 640x480 is the screen
# those fractions were authored against. NATIVE_W is the panel's share of that
# width; the panel is the full height, so NATIVE_H is DESIGN_H. (It read 476
# here for weeks — Panel.cpp's number — which is 4 rows short: the spell grid's
# bottom row runs y 431..473 and the panel keeps going to the window's edge.)
const DESIGN_W := 640.0
const DESIGN_H := 480.0
const NATIVE_W := 100.0
const NATIVE_H := 480.0
# The minimap rect, 100 x 96 — DECODED, not Panel.cpp's. The engine's UI element
# template for the minimap sits at 0x00575c98 in popTB.exe and states its size as
# plain int16 design units at +0x21/+0x23: 100 and 96. FUN_0045bd60 converts them
# to the 16.16 screen fractions FUN_0045aa50 serves — (100<<16)/640 = 10240
# exactly, (96<<16)/480 = 13107 truncated. It read 98 here (Panel.cpp's number)
# until 2026-08-02, and the two rows matter: the camera marker is drawn at this
# rect's centre, so 98 put it 3 px low at 1080p. The footage settles it — see the
# minimap decode below. The same record's +0x29 is the paint callback 0x00401280,
# whose 9-slice descriptor at 0x005752f8 lists sprites 690-693 as the porthole's
# corners, which independently confirms this is the right record.
const NATIVE_MAP := Vector2(100.0, 96.0)

# --- The panel's own element array, DECODED (popTB.exe, 2026-08-03) -----------
#
# The rects the engine ships, straight off the 0x42-strided array at
# 0x00575668: `+0x19`/`+0x1b` are x/y and `+0x21`/`+0x23` are w/h, all plain
# int16 DESIGN units. Keyed by the element's index in that array so any of them
# can be traced back in one step; the full 25-row table with paint callbacks,
# tooltips and glyph sprite ids is in docs/formats/panel-layout.md.
#
# These retire OpenPopulous Panel.cpp's numbers for the tab strip and the whole
# shaman row, and with them the invented 3-unit `bev` this file used to add to
# that row — a single nudge standing in for five independently wrong y values.
# Pinned by test_panel_element_array.
const ELEM := {
	1: Rect2(33, 114, 30, 35),     # shaman portrait   paint 0x00404130
	2: Rect2(64, 126, 10, 22),     # shaman health     paint 0x00404310
	3: Rect2(32, 86, 34, 27),      # tab, spells       -> window 2
	4: Rect2(0, 86, 34, 27),       # tab, buildings    -> window 3
	5: Rect2(64, 86, 34, 27),      # tab, people       -> window 4
	9: Rect2(78, 114, 20, 11),     # enemy tribe strip 1
	10: Rect2(78, 126, 20, 11),    # enemy tribe strip 2
	11: Rect2(78, 138, 20, 11),    # enemy tribe strip 3
	12: Rect2(6, 122, 24, 18),     # mini-globe button paint 0x00405c80
	13: Rect2(0, 153, 15, 36),     # population gauge  paint 0x00404ae0
	19: Rect2(64, 114, 13, 12),    # help "?"          paint 0x004013e0
	20: Rect2(4, 190, 92, 13),     # charge-rate bar   paint 0x00402b70
	21: Rect2(0, 149, 100, 64),    # units-row wallpaper
	22: Rect2(0, 110, 100, 64),    # shaman-row wallpaper
	23: Rect2(0, 90, 100, 32),     # strip under the map, hfx 700 tiled (0x4a1c60)
	24: Rect2(0, 0, 100, 96),      # minimap
}
# The tabs alone carry a SECOND rect at +0x1d/+0x1f, four units higher. It is
# the MOUSE HIT box, not a selected-state position: paint routines read the
# runtime copy of +0x19/+0x1b, while the pointer test at 0x0045bb3e reads the
# copy of +0x1d/+0x1f with the same w/h. So a tab is clickable from y=82 and
# drawn from y=86, overlapping the minimap's bottom rows.
const TAB_HIT_Y := 82.0
# WHO GETS THE POINTER (popTB 0x45a61c..0x45a704, DECODED 2026-11-22): every
# drawn frame the hover walk visits every gadget of every open window in list
# order (head first: element 24, the minimap, down to element 0) and does NOT
# stop at a hit: each gadget whose hit rect (+0x3f/+0x43, w/h +0x47/+0x4b;
# `x <= px < x + w`, likewise y) holds the pointer overwrites the hovered gadget
# [0x5be1e4], so the LAST hit wins, and a click runs that gadget's callback
# (+0x33, 0x45a7e7..0x45a814). The tabs (elements 3..5) come after the minimap,
# so the strip y = 82..85 is the TAB's whatever the minimap's disc says, and a
# tab answers on y = 82..108, not on its painted 109..112. Among the
# overlapping tabs element 3 (spells) is the last hit. `_TabButton` keeps the
# paint rect and answers hits on the hit rect (`_has_point`).

# --- The SHAMAN PORTRAIT, byte-decoded from popTB.exe (2026-08-03) ------------
#
# Element 1's paint callback `FUN @0x00404130`, in order:
#
#   0x404171-0x4041b4  scale the element rect to screen pixels through
#                      FUN_00459570/FUN_00459590, into (x1, y1, x2, y2).
#   0x4041b7-0x4041c7  FUN_00405fc0(gadget, 0x575400, 0x575400, 0x575430) —
#                      the nine-slice FRAME. 0x575400 is hfx [nw 713, n 717,
#                      ne 714, w 719, c 721, e 720, sw 715, s 718, se 716] =
#                      HFX_Defs' PANEL_3 block, NOT small_panel (996-1004),
#                      which is what this file drew until today. Resting and
#                      pressed are the same descriptor; 0x575430 (hfx 722-730,
#                      unnamed in HFX_Defs) is the `+0x0c` variant and the
#                      portrait never sets that bit.
#   0x4041ed-0x4041fc  the INNER box: x1+=2, y1+=2, x2-=3, y2-=3 — and these
#                      are literal adds onto the ALREADY-SCALED coordinates, so
#                      the inset is 2/3 SCREEN pixels at every resolution, not
#                      2/3 design units. (Those numbers were in this file as
#                      "ours"; they are the engine's, in a different space.)
#   0x40429a-0x4042d0  the shaman: FUN_00469fb0(thing, x, y) with
#                          x = (x1 + x2) / 2                  the box centre
#                          y = y2 - (22 * (y2 - y1)) / 256    <- THE LIFT
#                      22/256 = 8.59% of the inner box HEIGHT, measured up from
#                      its bottom edge. This is why the portrait read as "too
#                      low" (2026-08-03): we anchored her feet on the
#                      bottom edge itself.
#
# `FUN_00469fb0 @0x469fb0` then sets `DAT_008856fc = 2` before calling the
# sprite-stack drawer, and mode 2 in `FUN_004e7190 @0x4e72db` is a FIXED scale
# with no reference to the box at all:
#
#   if (screen_w <= 640)  1 art px = 1 screen px            (FUN_0050edd0, raw)
#   else                  sx = ((screen_w << 8) / 640) * 30 / 32
#                         sy = ((screen_h << 8) / 480) * 30 / 32
#                         every element offset and size is (v * s) >> 8
#
# so above 640 the art is the layout's own x/y ratios times exactly 30/32. In
# this panel's design space — where one design unit IS screen_w/640 px
# horizontally and screen_h/480 vertically — that reduces to a flat 0.9375 art
# px per design unit, with the 640-wide case falling back to 1.0.
#
# What this REPLACES: `_portrait_scale = box.y / tallest_element`, an inferred
# fit-to-box "pinned to the first frame seen". The engine never measures the
# frame; the shaman is drawn at UI sprite scale like every other sprite the
# panel blits, and a pose that does not reach the top of the box simply does
# not reach it. The captures that motivated the live portrait still hold — the
# crouch sits low and right BECAUSE the stack is drawn at a fixed scale from a
# fixed anchor.
const PORTRAIT_INSET_TL := 2.0          # screen px, 0x4041ed / 0x4041f7
const PORTRAIT_INSET_BR := 3.0          # screen px, 0x4041f2 / 0x4041fc
const PORTRAIT_FEET_LIFT := 22.0 / 256.0  # 0x4042a5-0x4042ba

# --- THE PORTRAIT IS A BUTTON (decoded 2026-08-07, feedback: "clicking on the
# shamans portrait should select them") --------------------------------------
#
# It is not an inference from the UI, it is in the element record. Side-panel
# element 1 at `0x005756aa` (array 0x00575668, stride 0x42) carries FOUR code
# pointers where an ordinary decorative element carries one:
#
#   +0x0d  0x004051f0   click
#   +0x11  0x00405300   click, second button / alternate
#   +0x29  0x00404130   paint          <- the one this file already used
#   +0x3b  0x00405460   shared tail
#
# Element 2 (the mana bar, the record straight after) has only +0x29 and +0x3b,
# which is what makes the two extra pointers meaningful rather than boilerplate.
#
# Both handlers open `mov eax, [gadget + 0x63]` and compare it against 7 — the
# PERSON SUBTYPE the portrait stands for, and 7 is the shaman, the same subtype
# 0x0042bbe0 draws on the minimap. So the record itself says "this box is the
# shaman, and clicking it does something".
#
# What it does: 0x004051f0 calls `FUN_0046a080(mode, 0, subtype, 0)` with mode
# 1, 5 or 0 chosen by four pairs of key-state bytes (0x96cb53/0x96cc53 and
# friends — the modifier keys). 0x0046a080 reads the local player record, takes
# the CURRENT CAMERA CELL out of `[player+0x24]/[player+0x26]` (>>8, &0xfe),
# and dispatches mode through a 6-entry jump table at 0x0046a1b8 into
# `FUN_0048b000(player, cmd, packed_cell, subtype)` with command 0x7d, 0x53 and
# others — the multiplayer command layer.
#
# DECODED (docs/formats/unit-selection.md, "The panel's one / five / all"):
# the jump table sends mode 0 / 1 (Shift) / 5 (Ctrl) to commands 0x7d / 0x53 /
# 0x72. Main._on_portrait_clicked issues one / all through select_followers;
# with a single shaman, Ctrl's "five" selects the same one.
const PORTRAIT_SUBTYPE := 7             # `cmp eax, 7` @0x4051f5 / 0x405307

# The units row, in the engine's own screen order with the engine's own subtype
# per cell — element records 0x575a04..0x575b0c, tooltips 762-766, hfx glyphs
# 666/668/670/672/674. See the long note where the row is built.
const ROW_UNITS := ["brave", "warrior", "firewarrior", "preacher", "spy"]
const ROW_SUBTYPES := [2, 3, 6, 4, 5]

# A units-row cell was clicked: `subtype` is the cell's own, `mode` is the
# tooltip's grammar — "one" | "five" | "all", chosen by the modifier held at
# the moment of the click. The engine POLLS its key-state array there rather
# than reading a modifier off the event (0x004a0f1a / 0x004a0f4e / 0x004a0f82),
# which is what `Input.is_key_pressed` is.
signal unit_cell_clicked(subtype: int, mode: String)
# RIGHT click on a units-row cell (0x4a1010): the cycling zoom
# `0x4de810(subtype, 0, shift)`; the population gauge's is subtype 0 (0x4a1120).
signal unit_cell_zoom(subtype: int, shift: bool)
signal gauge_clicked(mode: String)
signal gauge_zoom(shift: bool)
# RIGHT click on a building tile (0x49da00 -> 0x40abe0): zoom to your buildings
# of that type, cycling.
signal building_zoom(id: String, shift: bool)
# The dispatcher's generic click sound, played on BUTTON-DOWN by the press
# handler (0x44c3f1..0x44c44e), whether or not the callback then refuses.
signal panel_sound(event: int)
const SND_SELECT_BLDG := 0x60   # building tiles, element ids 2..10
const SND_SPELL_CLICK := 0x73   # spell tiles, ids 13..33
const SND_CONFIRM := 0x6a       # everything else without the silent flag
const SND_PAGETURN := 0x6d      # a tab switch (the window opener, 0x44c650)
const SND_GUI_CLICK := 0x64     # the minimap's own, inside its circle
# The 30/32 in FUN_004e7190's mode-2 scale, and the 640-px width below which the
# engine skips scaling altogether (`CMP word [0x884c67], 0x280; JLE` @0x4e72db).
const ART_SPRITE_NUM := 30
const ART_SPRITE_DEN := 32
const ART_SPRITE_SHRINK := float(ART_SPRITE_NUM) / float(ART_SPRITE_DEN)
const ART_SPRITE_MIN_W := 640.0

# The spell-charge-rate gauge under the units row. Panel.cpp guessed (3,190)
# 92x12; the engine's own element record (idx 20, popTB.exe 0x00575b90) states
# x=4 y=190 w=92 h=13 as plain int16 design units, with paint callback
# 0x00402b70 and lang00.dat tooltip 966. See CHARGE_BAR_* below.
const NATIVE_MANA := Vector2(92.0, 13.0)

# --- The SPELL CHARGE RATE bar, byte-decoded from popTB.exe (2026-08-02) ------
#
# It is not a mana LEVEL bar, and its art is not a sprite. lang00.dat 966 — the
# tooltip the element record itself points at — names it:
#
#   "Spell Charge Rate: How efficiently your spells are charging with Mana."
#
# The paint callback `FUN @0x00402b70` (D3DPopTB.exe `@0x0049e8f0`, the same
# routine instruction for instruction) draws it in four steps, all in SCREEN
# pixels:
#
#   1. the nine-slice frame at descriptor 0x005751a8 over the element rect —
#      sprites [nw 1014, n 1018, ne 1015, w 1020, c *0*, e 1021, sw 1016,
#      s 1019, se 1017]. That is the PRESSED button frame (0x00575388) with its
#      centre id zeroed, so `FUN_00406140` skips the centre tiling and the bar
#      paints its own interior. We call that set `panel_button_down_*`; the
#      descriptor is what confirms convert_ui.py's nw/ne/sw/se/n/s/w/e/c order.
#   2. `FUN_0050ef90` fills the rect INSET BY 2 PX with the palette entry
#      nearest RGB(12,12,12) — one of fourteen named colours the engine
#      resolves once per palette load in `FUN_00450fc0 @0x450fc0`, into the
#      byte table at 0x00884c8c (slot +1). In every campaign palette that is a
#      near-black; in pal0-0..2 and 24 others it is index 172 = (11,15,11).
#   3. a loop over `x = x0+2; x < x1-2; x += 2` drawing a ONE-PIXEL-WIDE
#      vertical line the full inner height (`FUN_0050f0b0`, which clips
#      x..x+1). STRIDE 2 IN SCREEN PIXELS is why the retail bar reads as fine
#      vertical stripes and why the stripe count grows with the resolution: at
#      1920 wide the inner rect is 272 px and there are 136 lines, at 640 wide
#      it is 88 px and 44 lines.
#   4. each line's colour comes from a two-entry table at 0x00577a70
#      (D3D 0x005cd2a8), stride 6: {int16 screen x, int16 fraction of 256,
#      uint8 EMPTY colour, uint8 FULL colour}. The engine recomputes the screen
#      x whenever the resolution changes (`x = x0+2 + (frac*inner_w >> 8)`).
#      The shipped bytes are `00 00 C8 00 AF 82` and `00 00 00 01 E1 E7`:
#
#        zone 0   x < 200/256 of the width   empty 175, full 130
#        zone 1   the remaining 56/256       empty 225, full 231
#
#      (the second entry's fraction is 256/256, so its own boundary is the far
#      end of the bar and its colour pair — the two zero bytes past the table —
#      is unreachable. Two zones, split at 78.125%.)
#
# So the grey/green division is a FIXED ZONE, not the fill: the last 21.875% of
# the bar is drawn in green whether it is lit or not. Zone 0 lit is the engine's
# own WHITE (`FUN_00450fc0` slot +0 resolves RGB(255,255,255) to index 130 —
# the same index), zone 1 lit is a pale mint. That is exactly what the 1080p
# reference capture shows, and it is what the whole model was checked against:
# taking the mean of each zone over 152 sampled frames, an alternating
# line/background pattern predicts
#
#     grey - green  =  ((255,255,255) - (147,243,203)) / 2  =  (54, 6, 26)
#
# with no free parameter, and the capture measures (52.8, 6.1, 26.7). Solving
# the same two means for the background gives (0, 10.5, -3) against the decoded
# (11,15,11) — the video is a 1.2x upscale of a 1600x900 render, which is also
# where its 12-px stripe beat comes from (5 cycles of a 2.4-px pattern).
#
# The four palette entries are byte-identical in ALL 36 shipped `pal0-*.dat`,
# so they are UI-reserved slots and constants here are honest.
const CHARGE_BAR_BG := Color(11.0 / 255.0, 15.0 / 255.0, 11.0 / 255.0)   # pal 172
const CHARGE_BAR_SPLIT := 200.0 / 256.0            # zone table 0x00577a72
const CHARGE_BAR_LOW_EMPTY := Color(47.0 / 255.0, 51.0 / 255.0, 47.0 / 255.0)      # pal 175
const CHARGE_BAR_LOW_FULL := Color(1.0, 1.0, 1.0)                                  # pal 130
const CHARGE_BAR_HIGH_EMPTY := Color(15.0 / 255.0, 71.0 / 255.0, 43.0 / 255.0)     # pal 225
const CHARGE_BAR_HIGH_FULL := Color(147.0 / 255.0, 243.0 / 255.0, 203.0 / 255.0)   # pal 231
# The STARVED bar. When the local player runs out of mana with spells still
# charging, `FUN_004253c0 @0x4256xx` sets bit 0 of 0x00884c05 (and clears it at
# the top of every tick), and the paint routine then takes a second loop that
# paints every stripe in ONE colour — the named-colour table's slot +2, the
# palette entry nearest RGB(255,0,0). pal0-0 resolves that to index 139.
const CHARGE_BAR_STARVED := Color(1.0, 37.0 / 255.0, 0.0)                          # pal 139
# The stripe pitch and the frame inset, in SCREEN pixels. Both are literals in
# the paint routine (`ADD EDI, 0x2` at 0x00402ddb; the four `ADD/SUB ..., 0x2`
# at 0x00402c3c-0x00402c55), not fractions of the rect, so they do NOT scale
# with the window.
const CHARGE_BAR_STRIDE := 2.0
const CHARGE_BAR_INSET := 2.0

# --- The minimap, byte-decoded from popTB.exe (2026-08-02) --------------------
#
# The map is NOT a static picture of the world under a round hole. It is
# CAMERA-CENTRED and CAMERA-ROTATED, over a wrapping world. popTB.exe says so in
# two passes that agree at both ends, draw and click.
#
# SIM-SIDE, once a frame (0x0042b950, called from the game frame 0x004baa40 —
# note it does NOT call the blit; that is the other pass):
#
#   0x0042bff0  rasterise the WHOLE 128x128 world into a W x H 8-bit image,
#               written BOTTOM-UP (image row 0 = highest grid y — the same
#               convention as Main.minimap_row). The world coordinate steps by
#               0x1000000/W per pixel and the code takes bits 16..23, so the
#               full 0..255 coordinate byte — all 128 cells — spans exactly W
#               pixels. Colour is an altitude-indexed LUT; owned land is offset
#               +0x8c rows and indexed by the owner. Rebuilt only when its dirty
#               bit (0x2 of 0x006703b0) is set.
#   0x0042ba10  copy that image into the display buffer with a TOROIDAL
#               translation — four block copies, one per wrapped quadrant —
#               chosen so the player's camera cell lands at (W/2, H/2). The
#               offsets are `W - (((camx - 0x80) & 0xff) * W >> 8)` and
#               `((camy + 0x80) & 0xff) * H >> 8`; substitute the camera's own
#               cell and both come out at exactly half, either side of the 0x80
#               wrap.
#   0x0042bbe0  plot objects into that same buffer, through the same centring —
#               so dots DO rotate with the map. `x = ((ox + 0x80 - camx) & 0xff)
#               * W >> 8` and `y = H - ((((oy - camy) + 0x86) & 0xff) * H >> 8)`;
#               note the y axis is flipped and its bias is 0x86, not 0x80, which
#               is what lands an object at the camera on row H/2 - 1 and absorbs
#               the bottom-up off-by-one. Types 1 (person), 2 (building), 6
#               (scenery) and 10 draw; 3,4,5,7,8,9 draw nothing.
#
# UI-SIDE, when the panel paints (0x00493190, the minimap widget):
#
#   0x0045aa50  fetch the map rect (x, y, W, H) from the UI layout table.
#   0x0042b770  BLIT: take the map quad's four corners, rotate them about the
#               rect centre by the NEGATED camera bearing (`0x7ff - (angle &
#               0x7ff)`, 2048 units per turn, sin table at 0x005ac6a0, cos the
#               same table a quarter turn along at 0x005acea0), MAGNIFY by 1.2
#               (see MAP_ZOOM) and draw two textured triangles. So the direction
#               the camera faces is UP.
#   ...then the camera marker, straight onto the panel — see _draw_marker.
#
# And the click, from the input side:
#
#   0x0046a2a0  circular hit test (radius = min(W,H)/2 - 2), then the offset
#               from the centre is rotated by the camera bearing, scaled by 0.83
#               (see MAP_CLICK_SCALE) and ADDED to the current camera cell as
#               command 0x4d; the pointer is then warped back to the map centre.
#
# Three consequences settle the question this decode was run to answer:
#
#  - nothing is permanently hidden. The wrap is a ROTATION of the whole world,
#    not a crop, so the corners the rock frame covers are simply the far side of
#    the torus, and they turn into view as you move. The old reading — "a third
#    of the radar, all four corners, invisible forever" — was an artefact of
#    stretching a fixed world image under a round hole, which is not what the
#    engine does.
#  - the round aperture is REQUIRED, not decoration. You cannot spin a square
#    map inside a square hole; the corners would sweep outside it — all the more
#    so magnified 1.2x. A disc is the only shape invariant under the rotation the
#    engine applies, which is why five native screenshots show one.
#  - the camera is always dead centre, so the marker can be too.
#
# MEASURED, not just decoded (2026-08-02, the 1080p let's play at the repo root,
# via a Hough circle fit on the marker ring): across 64 gameplay frames spanning
# ten minutes the ring sits at pixel (149.1, 107.1), standard deviation 0.58 and
# 0.37 px. It does not move. Across 25 frames of a level-start FLYBY — where the
# land is visibly sweeping and spinning across the map — it sits at (149.4,
# 107.2), sd 0.56 and 0.49: the same pixel. The centring is not conditional and
# there is no cut-scene special case — the flyby sequencer (0x004dac00, channel
# step 0x004db040) writes the very same camera words at 0x00885784/6 that
# 0x0042ba10 centres on, and 0x00493190 has no conditionals in it at all.
#
# A NOTE ON "THE MARKER LOOKED OFF-CENTRE IN A FLYBY FRAME", because the answer
# is a second marker rather than a special case. 0x0042bbe0 sends person subtype
# 7 — the shaman — through 0x00494cf0, which is NOT a circle routine (it is a
# two-pass tinted SPRITE blit, banks 0x5dc and 0x5ef) and which draws INTO the
# map buffer, so it torus-translates and rotates with the terrain and sits
# wherever the shaman is. During a level-start flyby that is nowhere near the
# camera. It has no triangle. An off-centre blob with no arrow on it is the
# shaman, not the camera.
#
# That measurement also CAUGHT A BUG two rows up: the panel laid the map out at
# Panel.cpp's 100x98, which predicts a marker at y=110.2 on a 1080-row screen
# against 107.1 measured, 8 standard deviations out. The engine's own element
# template (0x00575c98, see NATIVE_MAP) says 96, which predicts 108. So the
# footage found the error and the bytes named the fix — in that order, and
# neither alone would have done it.
#
# What is left is a uniform -0.93 px in BOTH axes (predicted (150, 108), measured
# (149.1, 107.05)). Being the same in x and y, it is an origin, not a scale: most
# likely the parent element's own position, which is data-driven and lives in a
# BSS table that is zero in the file, or a one-pixel convention in the engine's
# Bresenham circle. Recorded rather than tuned away.
const MAP_HIT_INSET := 2.0          # 0x0046a2a0's `min(W, H) / 2 - 2`, screen px
# The map quad is drawn 1.2x MAGNIFIED about the rect centre: between rotating
# the four corners and translating them back, 0x0042b770 multiplies each corner
# offset by the double at 0x0056d1c0, which is exactly 1.2 (FILD/FMUL at
# 0x0042b86c and 0x0042b875). So the rect shows 128/1.2 = 106.7 cells across,
# not 128.
const MAP_ZOOM := 1.2
# ...and THAT is what the click's mystery constant is. 0x0046a2a0 scales the
# click offset by the double at 0x0056d1e0 = 0.83 exactly, and 1/1.2 = 0.8333.
# The two compose to 0.996, so a click lands where it points to within 0.4% —
# it is not, as this was first read, "17% short of the cell under the cursor".
# That reading came from pairing the click's 0.83 with an UNMAGNIFIED map; the
# 1.2 was the missing half. The engine's own rounding is the whole residual.
#
# Keeping both constants separate rather than cancelling them is deliberate:
# they are two independent measurements of the same scale, taken from two
# routines, and writing them out is what makes the agreement checkable. Set this
# to 1.0 only if you also set MAP_ZOOM to 1.0.
const MAP_CLICK_SCALE := 0.83

# Our half of 0x0042ba10 + 0x0042b770: sample the world map camera-centred and
# camera-rotated. `focus` is the camera cell in image UV, `bearing` its heading.
# UV outside 0..1 wraps (the TextureRect sets TEXTURE_REPEAT_ENABLED), which is
# the four-quadrant copy expressed as a sampler mode.
#
# `rect_px` is the map's REAL on-screen size, not its native 100x96, and only
# its aspect reaches the result (the shader multiplies by it and divides by it
# again). That matters at 16:9: the engine rotates the map QUAD's corners in
# SCREEN pixels (0x0042b770), so the rotation has to be rigid in screen space —
# feeding it the native aspect while the click handler reads back through the
# scaled rect would shear the map as it turned. At 4:3 the two agree, which is
# the same trap the panel's own width fell into (see the file header).
#
# `wrap_v` is the one place the two world models differ: the flat torus wraps
# north-south and the legacy sphere does not (its poles are not a seam), so
# there `v` clamps instead of repeating.
const MAP_SHADER := """
shader_type canvas_item;
uniform vec2 focus = vec2(0.5, 0.5);
uniform float bearing = 0.0;
uniform vec2 rect_px = vec2(100.0, 96.0);
uniform float zoom = 1.2;
uniform bool wrap_v = true;
void fragment() {
	vec2 d = (UV - vec2(0.5)) * rect_px;
	float s = sin(bearing);
	float c = cos(bearing);
	vec2 m = vec2(d.x * c - d.y * s, d.x * s + d.y * c);
	vec2 uv = focus + m / (rect_px * zoom);
	if (!wrap_v) {
		uv.y = clamp(uv.y, 0.0, 1.0);
	}
	COLOR = texture(TEXTURE, uv);
}
"""

# Which nine-slice draws a spell slot — DECODED 2026-08-03, and the answer
# retires the question as posed.
#
# The in-game gadget array was found: the spell page is WINDOW 2 of the window
# table at 0x00577848 (stride 0x3e; +0x06 and +0x0a are its two element arrays,
# picked by `(_DAT_00884bf9 & 8)` at `FUN_0045b930 @0x45ba9c`). Normal video
# mode uses 0x00575ff8 — SEVENTEEN 31x43 gadgets — and the alternate mode
# 0x005764a0, which has eighteen. Every one of them carries the same paint
# callback `FUN_00401d10 @0x401d10`, and at `0x00402046` it picks a nine-slice
# TRIPLE and hands it to the generic frame painter:
#
#   the player OWNS this spell   0x00575490 = hfx 821-829 SPELL_BUTTON
#                                (pressed 0x5754a8 = 839-847,
#                                 `+0x0c` variant 0x5754c0 = 830-838)
#   the player does NOT          0x005754d8 = hfx 510-518
#                                SPELL_BUTTON_TEMPORARY_2
#                                (pressed 0x5754f0 = 528-536,
#                                 variant 0x575508 = 519-527 = _TEMPORARY)
#
# and the ownership test is `(&DAT_00948ca2)[player * 0xe] & (1 << spell_id)`,
# the permanent-spell mask.
#
# So there is no border-only "empty slot" set at all, and no SMALL_PANEL: every
# slot always paints a full plate. The old reading here inferred SMALL_PANEL by
# profiling a 1.2x-upscaled video strip for "a 3-art-px dark groove with no
# bright overshoot", which is precisely the measurement CLAUDE.md warns cannot
# survive that source's pixel budget.
#
# WHICH plate, and whether it is GHOSTED, is a FOUR-state rule, and the states
# come from the gadget's per-frame update `FUN_00402ac0 @0x402ac0`. It opens by
# clearing everything — `+0x08 = 0` (enable), `+0x4f = 0` (glyph), `+0x5a = 0`
# (mode) — and then fills them in from two predicates on the slot's spell id:
#
#   FUN_00497090 @0x497090   what the player HOLDS. `bVar3` is the per-player
#                            per-spell nibble at 0x00948cb6 + player*0x38 + id
#                            (charges in hand); `uVar2` is the PERMANENT mask
#                            bit at 0x00948ca2. Returns 1 = permanently owned,
#                            3 = holding charges, 0 = neither. Non-zero also
#                            sets `+0x08 = 1` and `+0x4f = 1`.
#   FUN_00497160 @0x497160   `(_DAT_0095301a >> id) & 1` — the level will REVEAL
#                            this spell later. Returns 4 into `+0x5a` and sets
#                            `+0x4f = 1`, but leaves `+0x08` at ZERO.
#
# and `FUN_00405fc0 @0x40600f` sets render flag 8 — the 34% ghost blend, see
# EMPTY_CELL_FADE — on the WHOLE nine-slice whenever `+0x08` is 0:
#
#   +0x5a  meaning                    +0x08  plate                    ghost?
#   0      nothing at all             0      0x575490 gold            YES
#   1      permanently owned          1      0x575490 gold            no
#   3      charges in hand            1      0x5754d8 temporary_2     no
#   4      the level reveals it later 0      0x575490 gold            YES  + "?"
#
# The khaki temporary_2 set is chosen by `bVar3` at 0x00401fd0, which requires
# `+0x4f != 0`, `+0x5a != 4` AND the permanent bit CLEAR — i.e. exactly "you
# hold this spell but do not own it". An EMPTY slot never reaches it, because
# `+0x4f` is still 0.
#
# THIS CORRECTS A REGRESSION (2026-08-03): an earlier pass today read "not
# owned" as "temporary_2" and dropped the ghost, which painted every unowned
# slot as a solid pale khaki plate. The reference shows gold WALLPAPER with
# faint seams through those slots — which is what a gold plate at 34% over gold
# wallpaper looks like. The 0.34 is not fitted to that; it is the decoded
# `ghost0` blend, already in this file.
const SLOT_FRAME := "spell_button"
# The plate for a spell you HOLD but do not permanently own — a stone head's or
# a Vault's grant — is "spell_button_temporary_2", chosen by SpellTile.plate_for
# (the tile draws its own plate).
# The BUILDING page's slots are a different block again — `FUN_004018a0
# @0x40190f` pushes 0x00575448 / 0x00575460 / 0x00575478 = hfx 794-802 /
# 812-820 / 803-811, none of them named in HFX_Defs. Same three-state shape as
# the spell tile, but keyed on the gadget's own enable/press flags rather than
# on ownership, so only the resting set is needed here.
const BUILD_SLOT_FRAME := "build_button"

# --- STATE 4, "the level reveals this LATER" — DECODED (popTB.exe, 2026-08-03)
#
# The fourth state in the table above is the `?` tile, and its source bit is a
# level's DISCOVERY things — the stone heads and the Vault of Knowledge. The
# whole chain is now byte-decoded; see docs/formats/panel-layout.md, "The `?`
# slots".
#
#   FUN_00452dd0 @0x452dd0   builds the masks, ONCE, from the level's live
#                            thing list at `0x008788bc` (linked through `+0x04`).
#                            For every thing with `+0x2a == 6` (GENERAL) and
#                            `+0x2b == 2` (Discovery) it reads the grant id
#                            `[+0x74]` and kind `[+0x7c]` — the same `+10`/`+11`
#                            pair `LevelObjects.grants` reads out of the `6/2`
#                            record — and sets one bit:
#                              kind 0x02 (building) -> `0x0095301e |= 1 << id`
#                              kind 0x0b (spell)    -> `0x0095301a |= 1 << id`
#                            Called from level init at `0x004516c8` with arg 0
#                            ("do both"); that is its ONLY xref.
#   FUN_00497160 @0x497160   `(0x0095301a >> id) & 1` -> 4     (spell page)
#   FUN_00435f30 @0x435f30   `(0x0095301e >> id) & 1` -> 4     (building page)
#
# TWO THINGS THE MASK BUILDER DOES NOT DO, both of which matter here:
#
#  - it never tests whether the player already HOLDS the grant. A stone head
#    that hands out a spell the level already granted still sets the bit. The
#    precedence lives in the per-frame gadget updates instead, and it is
#    strict: `FUN_00402ac0 @0x402afd` calls `FUN_00497090` (what you hold)
#    FIRST and only reaches `FUN_00497160` at `0x402b4a` when that returns 0;
#    `FUN_00401c60 @0x401c88` does the identical thing with `FUN_00435ec0` and
#    `FUN_00435f30` at `0x401cc0`. So OWNED WINS OVER `?`, which is what
#    `_reveals_later` below implements.
#  - it never re-runs. A consumed discovery leaves its bit set, and the panel
#    stops drawing the `?` only because praying gave you the spell and the
#    ownership test now wins. The two facts are the same fact.
#
# WHAT STATE 4 DRAWS. `+0x08` (enable) is left at ZERO, so `FUN_00405fc0
# @0x40600f` (spells) and `FUN_004018a0 @0x401908` (buildings) both raise
# render flag 8 — the 34% `ghost0` blend, EMPTY_CELL_FADE — over the whole
# plate; and the plate is the ORDINARY one, because `0x00402014` excludes mode
# 4 from the khaki temporary set. On top of that each page blits its own glyph,
# centred in the gadget rect, with flag 8 still raised:
#
#   spells    `[0x5a7d50] + 0x2100`  = sprite 1056  `discovery_unknown`
#             (0x402734-0x4027e5) — the same `?` the Discovery floats over a
#             Vault for a grant it has no art for (render/VaultAnimator.gd)
#   buildings `[0x5a7d50] + 0x20f8`  = sprite 1055  `button_building_unknown`
#             (0x401b17-0x401bb6)
#
# And the engine NAMES the state, which is the confirmation this decode did not
# have to pass: the gadget's tooltip field `+0x57` is set to 0x342 = lang00.dat
# **834 "This spell is not available yet."** (0x402b64) and 0x384 = **900
# "This building is not available yet."** (0x401cdc). Two different literals,
# two different sprites, one state.
const SLOT_LATER_GLYPH := "discovery_unknown"          # hfx 1056
const BUILD_LATER_GLYPH := "button_building_unknown"   # hfx 1055
const SLOT_LATER_TIP := "This spell is not available yet."      # lang00 834
const BUILD_LATER_TIP := "This building is not available yet."  # lang00 900

# --- The spell page's slot grid, DECODED (popTB.exe, 2026-08-03) --------------
#
# The spell page is WINDOW 2 of the table at 0x00577848 — rect (0,204) 100x277
# — and its gadgets are the 0x42-strided array at 0x00575ff8, SEVENTEEN of them,
# every rect a plain int16 pair at +0x19/+0x1b relative to the window origin:
#
#   +0x37 (slot)  0  1  2 | 3  4  5 | 6  7  8 | 9 10 11 |12 13 14 |  15  16
#   design x      2 34 66 | 2 34 66 | 2 34 66 | 2 34 66 | 2 34 66 |  18  50
#   design y    432 432 432 388 ...   344 ...   300 ...   256 ...     212
#
# all 31x43. This CORRECTS the measured numbers that stood here (x = 1+32c,
# y = 255+44r, top pair at x=17/49, y=211): every one was low by exactly one
# design px, which is the residual a ±1 profile of a 1.2x-upscaled capture
# cannot resolve. Panel.cpp agreed with the measurement, so it was wrong too.
#
# The alternate video mode has its own array at 0x005764a0 with EIGHTEEN slots —
# a full third top cell at x=2 — chosen by `(_DAT_00884bf9 & 8)` in
# FUN_0045b930 @0x45ba9c. See SPELL_TOP/SPELL_GRID for what fills them.
const TAB_CONTENT_Y := 204.0
const SLOT := Vector2(31.0, 43.0)      # one spell cell
const SPELL_GRID_ORIGIN := Vector2(2.0, 256.0)
const SPELL_GRID_STRIDE := Vector2(32.0, 44.0)
const SPELL_GRID_COLS := 3
const SPELL_GRID_ROWS := 5
# The pair above the grid: two cells, not three, centred. Slots 15 and 16 — the
# two most EXPENSIVE spells, not a special class (see SPELL_TOP).
const SPELL_TOP_Y := 212.0
const SPELL_TOP_X := [18.0, 50.0]
# The BUILDING page is window 3, elements 0x00576c20: nine 46x52 gadgets at
# x = 3 + 46*col, y = 207 + 54*row, two per row with the last row half empty.
# Also decoded, also one design px off what was measured here (3 + 47*col,
# 211 + 52*row, 45x48). Each element's +0x37 is the M_BUILDING id, which is
# what pins the ORDER: 1 Small Hut, 4 Drum Tower, 7 Warrior Hut, 5 Temple,
# 6 Spy Hut, 8 Firewarrior Hut, 13 Boat Hut, 15 Airship Hut, 17 Guard Post —
# exactly the BUILDINGS roster below, which was read off footage.
const BUILD_SLOT := Vector2(46.0, 52.0)
const BUILD_ORIGIN := Vector2(3.0, 207.0)
const BUILD_STRIDE := Vector2(46.0, 54.0)


# Where a fixed-grid spell cell sits, in design pixels.
static func spell_cell(col: int, row: int) -> Rect2:
	return Rect2(SPELL_GRID_ORIGIN + SPELL_GRID_STRIDE * Vector2(col, row), SLOT)


# Where one of the two special cells sits, in design pixels.
static func spell_top_cell(i: int) -> Rect2:
	return Rect2(Vector2(SPELL_TOP_X[i], SPELL_TOP_Y), SLOT)


# Every cell on the spell page, as `[design rect, spell id]`, in the engine's
# own gadget order. SEVENTEEN of them — the exact count of the 0x42-strided
# array at 0x00575ff8 — because the guest cell (grid col 0 of the bottom row)
# is a real gadget with no spell of ours in it, and comes back as "".
#
# This is the one place the page's geometry and its roster meet, which is what
# lets the empty-grid pass know which cell belongs to which spell. Drawing the
# `?` state needs that; nothing before it did.
static func spell_slots(guest := "") -> Array:
	var out: Array = []
	for i in range(SPELL_TOP.size()):
		out.append([spell_top_cell(i), String(SPELL_TOP[i][0])])
	for i in range(SPELL_GRID.size()):
		out.append([spell_cell(i % SPELL_GRID_COLS, i / SPELL_GRID_COLS),
			String(SPELL_GRID[i][0])])
	# The guest cell: slot 0 of FUN_004c2fe0's order, `[0x5d467c]` — the level's
	# guest spell, or "" when it has none.
	out.append([spell_cell(0, SPELL_GRID_ROWS - 1), guest])
	for i in range(SPELL_BOTTOM.size()):
		out.append([spell_cell(i + 1, SPELL_GRID_ROWS - 1),
			String(SPELL_BOTTOM[i][0])])
	return out

const MenuStyle = preload("res://ui/MenuStyle.gd")   # D3D_GHOST_ALPHA
const SpriteAtlas = preload("res://render/SpriteAtlas.gd")
const Spells = preload("res://sim/Spells.gd")
const DrawClock = preload("res://sim/DrawClock.gd")
const TurnClockScript = preload("res://sim/TurnClock.gd")
const PersonSpells = preload("res://sim/PersonSpells.gd")
const CustomSpells = preload("res://sim/CustomSpells.gd")
const PanelChrome = preload("res://ui/PanelChrome.gd")
const LevelHeaderRef = preload("res://sim/LevelHeader.gd")
const GroundMarkersRef = preload("res://render/GroundMarkers.gd")
const PeopleCensus = preload("res://sim/Census.gd")
const SpyRef = preload("res://sim/Spy.gd")
const MessagesRef = preload("res://sim/Messages.gd")

const GOLD := Color(0.79, 0.60, 0.20)
const GOLD_LIGHT := Color(0.90, 0.74, 0.38)
const GOLD_DARK := Color(0.45, 0.31, 0.09)
const GLYPH := Color(0.30, 0.18, 0.03)
const PIP_BLUE := Color(0.15, 0.35, 0.95)   # spell cost
const PIP_RED := Color(0.85, 0.15, 0.10)    # terrain tool cost
const TEAL := Color(0.11, 0.34, 0.40)

# --- Buildings ---------------------------------------------------------------
#
# The original's building page is a FIXED 2-wide grid — each building owns a
# slot, and you see a gap where you lack it rather than the list closing up.
# Slot order identified by feedback, 2026-07-27, from a capture with the full set
# present (docs/formats/level-dat.md):
#
#     Hut                  | Guard Tower
#     Warrior Training Hut | Temple
#     Spy Training Hut     | Firewarrior Training Hut
#     Boat House           | Balloon Hut
#     Guard Post           | -
#
# Nine buildings. The wiki also names a Prison, which has no slot on this page.
#
# Independently confirmed 2026-07-28: the game's own string table lists these
# nine in exactly this order at indices 368-376 of language/lang00.dat, inside
# the level editor's restriction UI (docs/formats/text-data.md). That run is
# also where the display names below come from -- Bullfrog calls the preacher
# building the "Temple" and the boat building the "Boat House", so those two
# labels were wrong. The ids stay as they are; only the labels changed.
#
# Entry: [id, name, icon file or "" if we have no extracted glyph yet]
# Icons are the game's own panel glyphs from hfx0-0. Same three-series
# colour-state structure as the spell glyphs (see SPELL_GLYPH):
# BUTTON_BUILDING_* 1028-1036 is DARK, BUTTON_2_BUILDING_* 1037-1045 GOLD,
# BUTTON_3_BUILDING_* 1046-1054 WHITE. The RESTING state is the DARK one —
# measured across four retail buildings-tab captures (m4, m9, m14 twice), whose
# Hut cell reads rgb(104,50,6) in its darkest fifth: 57 from 1028's (138,85,36),
# 148 from 1037's (201,148,63), 265 from 1046's. We drew the gold series, and
# the note that used to sit here called it "the GOLD/available series ... purple
# unavailable, gold available, white highlighted" — that was a guess about what
# the three states MEAN, never a measurement of which one rests, and it was
# wrong in exactly the same way for spells.
# POINT0-0's 58-66 are the teal PLACEMENT PREVIEW art, not these.
const BUILDINGS := [
	["hut", "Hut", "button_building_hut"],
	["guardtower", "Guard Tower", "button_building_tower"],
	["warriorhut", "Warrior Training Hut", "button_building_warrior"],
	["preacherhut", "Temple", "button_building_temple"],
	["spyhut", "Spy Training Hut", "button_building_spy"],
	["firewarriorhut", "Firewarrior Training Hut", "button_building_firewarrior"],
	["boathut", "Boat House", "button_building_boat"],
	["balloonhut", "Balloon Hut", "button_building_balloon"],
	["guardpost", "Guard Post", "button_building_post"],
]
# What the game can actually place today. The Guard Post is free (Wood: 0) and
# available on every level in the original, but we do not implement it yet.

# --- The spell panel ---------------------------------------------------------
#
# Entry: [id, name, mana cost, max charges, incantation]
# Costs, charges and incantations are the WIKI's, via docs/reference-gamedata.md.
# A 0 means the wiki does not document it — not that it is free. Those tiles
# draw no sockets rather than inventing a number.
#
# SLOT ORDER IS THE GAME'S, identified by the playtester (2026-07-27) from the original's
# spell page. Sixteen slots: a pair at the top, four rows of three, a pair at the
# bottom. Each spell OWNS its slot — a spell you lack leaves a hole rather than
# the list closing up, so the same spell is always in the same place.
#
#     Angel of Death | Volcano
#     Earthquake | Erode      | Firestorm
#     Tornado    | Swamp      | Flatten
#     Raise      | Lightning  | Hypnotise
#     Swarm      | Invisibility | Magical Shield
#     Blast      | Convert
#
# THE PAGE IS ORDERED BY MANA COST, exactly: cheapest at the BOTTOM, rising to
# the top, ascending left-to-right within each row.
#
#     10k 10k | 40k 50k 60k | 70k 80k 85k | 90k 100k 125k | 175k 210k 400k | 510k 800k
#
# Sixteen slots, strictly non-decreasing, no exceptions. The playtester read the slot
# order off the original without reference to costs and the wiki's costs then
# fit it — independent confirmation, asserted in tests/run_tests.gd.
#
# --- AND THE ENGINE AGREES, BYTE FOR BYTE (DECODED 2026-08-03) ----------------
#
# The order is not a table at all: the panel SORTS at runtime.
# `FUN_00496f60 @0x496f60` rebuilds `0x007fda58[0..30]` whenever
# `0x0059a004` is dirty:
#
#     slot 0        = DAT_0059a008, the MATCH's guest spell (below)
#     slots 1..N    = every M_SPELL id 1..21 whose table `+0x00` class is
#                     non-zero, bubble-sorted ASCENDING by the table's `+0x04`
#                     (0x496fd3-0x497026, comparing `[0x5a0eb4 + id*0x3e]`)
#
# and each gadget's paint calls `FUN_00496f60(its +0x63 slot index)` to find
# which spell it holds. `+0x04` is the compiled cost, which `constant.dat`
# then PATCHES (P3CONST_SPELL_*, see tools/convert_constants.py) — so the live
# key is the wiki's cost, which is why the wiki's numbers reproduce the page
# and the exe's compiled 18000/27000/... do not.
#
# That leaves 16 spells for slots 1..16, and they come out in exactly the order
# above — a 16-for-16 prediction from data that never states a slot. Blast and
# Convert both cost 10000 and the sort only swaps on strict `<`, so Blast keeps
# the lower slot; the page shows Blast left of Convert.
#
# WHY FIVE NAMED SPELLS HAVE NO SLOT, all three reasons decoded:
#
#   Burn (1)          class 0 — cut before release, filtered by the class test.
#   Ghost Army (9)    the table's `+0x02` is 1 for this spell alone, and
#                     `FUN_00497180 @0x497180` sets its class to
#                     `(_DAT_00884bf9 & 8) >> 3` — 1 in the ALTERNATE mode, 0
#                     otherwise. So it exists only in the mode whose gadget
#                     array has the eighteenth slot. 33 of the 67 shipped
#                     `.hdr` files set its mask bit anyway; in normal mode the
#                     player owns a spell with nowhere to cast it from.
#   Armageddon (18)   class 2, "guest". `FUN_00452c10 @0x452cae` CLEARS every
#   Bloodlust (20)    class-0 and class-2 spell from every player's mask at
#   Teleport (21)     init, then in the alternate mode grants exactly one of
#                     0x12/0x14/0x15 — chosen by `DAT_008841f9` bits 1/2/3, or
#                     at random on bit 4 — and passes it to `FUN_00496f40`,
#                     which is what puts it in SLOT 0. In the campaign branch
#                     the call is `FUN_00496f40(0)`: the bottom-left cell is
#                     EMPTY and the three guest bits in the level header are
#                     discarded. So a campaign `.hdr` setting bit 18/20/21 —
#                     22 of them do — grants nothing.
#
# This also retires two open questions in this file. The top pair is not a
# "special class": slots 15/16 are simply the two priciest spells. And "Lower
# Land has no slot" was the wrong question — there is no Lower Land in M_SPELL;
# the land spells are Erosion, Flatten and Land Bridge, all of which have one.
const SPELL_TOP := [
	["aod", "Angel of Death", 510000, 1, "Mortaza"],
	["volcano", "Volcano", 800000, 1, "Padatanka"],
]
const SPELL_GRID := [
	["quake", "Earthquake", 175000, 2, "Lakaii"],
	["erode", "Erode", 210000, 2, "Da-sanko"],
	["firestorm", "Firestorm", 400000, 2, "Tu-maga"],
	["tornado", "Tornado", 90000, 3, "Cheenak"],
	["swamp", "Swamp", 100000, 3, "Othenga"],
	["flatten", "Flatten", 125000, 3, "Panheathu"],
	# NOT Raise. The playtester corrected this: the slot is Landbridge. That correction
	# is what makes the cost ordering exact — Raise is free and broke the
	# sequence, needing a carve-out; Landbridge at 70k sits perfectly between
	# Magical Shield (60k) and Lightning (80k).
	# The extracted icon file is called spell_raise.png, but the glyph it holds
	# is Landbridge's. Our converter named it wrong, not the game.
	["landbridge", "Landbridge", 70000, 4, "Tuscatsi"],
	["lightning", "Lightning", 80000, 4, "Shoka"],
	["hypno", "Hypnotise", 85000, 3, "Noctana"],
	["swarm", "Swarm", 40000, 4, "Wunaga"],
	["invis", "Invisibility", 50000, 4, "Sethanko"],
	["shield", "Magical Shield", 60000, 4, "SSsssppp"],
]
# The GUEST cell (grid column 0 of the bottom row) holds slot 0 of the gadget
# order, `[0x5d467c]` (D3D; popTB DAT_0059a008): set to 0 by the campaign's
# level init (0x42caee) and to a class-2 spell by the discovery tally
# (FUN_0042cbc0 0x42cc82) and by the grant when a discovery is taken
# (0x4fb114) — FUN_004c2fc0(id). Its gadget state is every slot's: a held
# charge draws the tile, a spell a discovery will reveal draws `?`, else
# nothing. Cost 999,999 is never paid; a charge is (spells.json class 2,
# max charges 1 / 4 / 4).
const GUEST_SPELLS := {
	18: ["armageddon", "Armageddon", 999999, 1, "Armageddon"],
	20: ["bloodlust", "Bloodlust", 999999, 4, ""],
	21: ["teleport", "Teleport", 999999, 4, ""],
}
const SPELL_GUEST: Array = GUEST_SPELLS[18]
var _guest_id := -1                     # [0x5d467c]; -1 / 0 = no guest spell


# FUN_004c2fc0(id): the guest slot's spell (Main, from LevelStats.guest_spell).
func set_guest(id: int) -> void:
	var g := id if GUEST_SPELLS.has(id) else -1
	if g == _guest_id:
		return
	_guest_id = g
	if _content != null and _current_tab == "spell":
		_show_tab(_current_tab)


# The guest slot's roster entry, or [] when the level has none. A charge of
# Armageddon held with no guest set (a debug grant, nothing the campaign does)
# still shows it there — OURS, so a debug Armageddon stays castable.
func guest_entry() -> Array:
	if _guest_id >= 0:
		return GUEST_SPELLS[_guest_id]
	if _held_charges(String(SPELL_GUEST[0])) > 0:
		return SPELL_GUEST
	return []
const SPELL_BOTTOM := [
	["blast", "Blast", 10000, 4, "Ta-ka"],
	["convert", "Convert Wild", 10000, 4, "Tsunama"],
]
# What the game can actually CAST today. Everything else draws locked, because
# a tile you can press that does nothing is worse than one that says "not yet".
# Every one of the sixteen now has a glyph. Blast is POINT0-0 41 (the playtester) and
# Magical Shield is 39, the latter placed by POSITION — a grey fist appears in
# the Magical Shield slot in a level 8 capture. See docs/formats/panel-ui.md.
const SPELL_NO_ICON: Array = []
# --- Availability ------------------------------------------------------------
#
# What the CURRENT LEVEL grants, decoded from its .hdr masks by
# sim/LevelHeader.gd. The defaults are what a level with no header would give.
var _spells_available: Array = ["blast", "lightning"]
var _buildings_available: Array = ["hut"]
# ...and what the level will REVEAL LATER: the ids its stone heads and Vaults
# of Knowledge hand out when a shaman prays at them. These draw the `?` state
# (see SLOT_LATER_GLYPH). Empty by default, which is the "no discoveries on
# this level" case, not a fallback.
var _spells_later: Array = []
var _buildings_later: Array = []

# Which of those the engine can actually cast or place yet. A spell the level
# grants but we have not built still draws locked — a tile that presses and does
# nothing is worse than one that says "not yet".
# Which spells actually DO something in the sim, so the panel can tell a
# granted-but-inert tile (ghosted) from a usable one (lit, with charge pips).
#
# DERIVED, not listed. This used to be a hand-kept list of the seven land and
# bolt spells, and it went stale the moment sim/PersonSpells.gd landed: Convert,
# Swamp, Swarm, Hypnotise, Invisibility, Shield and Firestorm all worked in the
# sim (the computer player was casting Firestorm) and drew ghosted here, so the
# player could not pick them. A spell is castable exactly when Main's cast path
# can route it: Blast and Lightning by name, everything else through one of the
# two books — so ask the books.
const SPELL_CAST_BY_NAME := ["blast", "lightning", "tornado", "aod", "armageddon"]


static func spell_implemented(id: String) -> bool:
	return id in SPELL_CAST_BY_NAME or Spells.BOOK.has(id) \
		or PersonSpells.BOOK.has(id)


# Every implemented id on the panel, in roster order (tests and the docs).
static func spells_implemented() -> Array:
	var out: Array = []
	for row in [SPELL_TOP, SPELL_GRID, SPELL_BOTTOM]:
		for e in row:
			if spell_implemented(String(e[0])):
				out.append(String(e[0]))
	return out


# Buildings the player can place, and the runtime SUBTYPE each panel id plans
# (`gamedata/building_types.json`, keyed by subtype; M_BUILDING = subtype - 1).
# Every one of these goes through the same decoded plan, crew and wood loop
# (sim/Construction.gd) and is drawn by its own model per construction stage.
# The Boat House and Balloon Hut are open since the vehicles landed (sim/Yards.gd,
# docs/engine/decodes/vehicles.md): the panel's Boat House plans type 13 and its
# Balloon Hut type 15 - the two the computer player builds (BUILD_BOAT_HUT /
# BUILD_BALLOON_HUT count 0xd and 0xf, ai-computer-player.md). 14 and 16 are the
# second variants, not on the panel. DECODED (vehicles.md 11.4): the building
# page's gadget template (0x5cc458 + 0x42*i + 0x37) holds 15 for this tile and
# FUN_0040aaa0 maps it through the placement table 0x5a8858 unchanged, so retail
# places a type-15 Balloon Hut. constant.dat's WOOD_AIR_1 (800) is bound to type
# 16, so it costs the compiled 1100 (construction.md 5.1), as here.
# The Guard Post (wood 0, no SHAPES footprint) is not a plan at all; it is
# not in BUILDING_SUBTYPE and Main's click arm sends it to sim/GuardPost.gd.
const BUILDING_SUBTYPE := {"hut": 1, "guardtower": 4, "preacherhut": 5,
		"spyhut": 6, "warriorhut": 7, "firewarriorhut": 8,
		"boathut": 13, "balloonhut": 15}
# The Guard Post is open since 2026-10-21: it plans no building, it sends the
# selection the guard order 0xb (sim/GuardPost.gd, combat.md 22.5).
const BUILDINGS_IMPLEMENTED := ["hut", "guardtower", "warriorhut",
		"preacherhut", "spyhut", "firewarriorhut", "boathut", "balloonhut",
		"guardpost"]

var ui_atlas
var mana := 0.35

# Everything below survives a rebuild — the layout itself is torn down and
# rebuilt whenever the viewport size changes, because every coordinate in it
# is a Panel.cpp native position times the current scale.
var _sx := 1.0                      # screen px per design column (screen_w/640)
var _sy := 1.0                      # screen px per design row    (screen_h/480)
var _s := 1.0                       # legacy uniform scale; == _sy
var _k := 1                         # art upscale for the chrome — decoded as 1
# The screen the engine would be laying this panel out on, in LOCAL px (real
# viewport px over the zoom). engine_rect() turns design rects into pixels
# against it with the engine's own integer arithmetic.
var _screen := Vector2i(640, 480)
var _layout: Control                # absolute-positioned root
var _content: Control               # the tab page area, native (0,204)..(100,476)
var _minimap: TextureRect
var _minimap_tex: Texture2D
var _map_mat: ShaderMaterial        # the camera-centred, camera-rotated sampler
var _wedge: Control
var _portrait: TextureRect
var _portrait_tex: Texture2D
var _portrait_live: Control          # the live animation-frame stack
var _portrait_frame: Array = []      # VELE elements for the current frame
# Local units per SPRITE ART PIXEL, for the sprite-stack draws the panel makes
# (the shaman portrait). DECODED, see ART_SPRITE_SHRINK — this is the engine's
# `DAT_008856fc == 2` scale, not a fit-to-box factor.
var _art_px := Vector2.ONE
var _globe_sprite: TextureRect      # the mini-globe button's glyph
var _globe_on := false              # (retired) was: overview open?
# Element 12's state, `player[+0x93d] & 0x80` — the Commandee toggle: ON =
# the People tab and every selection command are restricted to the followers
# within 12 cells of the camera, OFF = global (panel-layout.md "[2026-10-21b]").
var _commandee_on := false
var _globe_hot := false             # hovered or held: the C frame (776-784)
var _globe_held := false            # a button held on it: glyph +1 (panel-draw.md 4.5)
var _pop_gauge: _PopGauge          # the population bar (idx 13)
var _pop_cur := 1                    # 1 + weighted population
var _pop_max := 1                    # Buildings.population_limit
var _theme_letter := "0"             # the level's palette (NAMED[] per theme)
var gauge_frame := -1                # >= 0 pins the drawn-frame counter (tests)
var _pop_count: _Digits
var _charge_bar: _ChargeBar         # the striped spell-charge-rate gauge
var _charge_starved := false        # engine flag 0x00884c05 bit 0 (D3D [0x89c66d] & 1)
var _charge_blink := false          # blink byte [0x89798b] = (input_turn / 6) & 1
var _tab_buttons: Array[Button] = []
var _tab_glyphs: Array[TextureRect] = []
var _unit_buttons := {}             # unit id -> {"btn": Button, "glyph": TextureRect}
var _enemy_tribes: Array = ["red"]  # which enemy strips to draw; red until Main knows better
var _tab_group := ButtonGroup.new()
var _group := ButtonGroup.new()   # allow_unpress set in _ready: click again to deselect
var _current_tab := "spell"
var _follower_counts := {}
var _view_yaw := 0.0
var _view_bearing := 0.0
# The camera marker's ring. The engine picks it from the tribe table at
# 0x005a17a8 (stride 5, field +0): tribe 0 is palette 0xDB = 219, and 219 is the
# mid tone of the blue ramp (docs/formats/tribe-colours.md, palette entries
# 216-223). So the marker is the LOCAL PLAYER'S tribe colour, blue only because
# the player is blue — a per-tribe lookup this panel does not have yet.
const DISC_COLOUR := Color(0.16, 0.35, 0.80, 1.0)
# The marker's geometry, DECODED from popTB.exe FUN_00493190 (see _draw_marker).
# These are SCREEN pixels, not native panel pixels: the engine sizes the marker
# from the map rect's own pixel width and draws it straight onto the panel, so
# nothing here is scaled by _s.
const MARK_R_DIV := 16.0            # ring radius = floor(W / 16) + 2
const MARK_R_ADD := 2.0
const MARK_TIP := 4.0               # apex sits at radius r + 4
# The arrow's base corners, at radius r, ±0x50 of the engine's 2048-unit turn.
const MARK_HALF_ANGLE := TAU * 80.0 / 2048.0
# The ring is ONE DEVICE PIXEL wide, and an outline. FUN_0050f180 dispatches
# through the 8bpp renderer vtable at 0x0056eac8 slot +0x14 to FUN_005161c0,
# which is a textbook Bresenham midpoint circle — `d = 3 - 2r`, eight symmetric
# points per step, no span fill anywhere in it. The arrowhead's primitive (slot
# +0x28, FUN_005183a0) IS a filled scanline triangle, so the contrast between
# the two is deliberate in the original, not an artefact of our drawing.
const MARK_RING_W := 1.0
var _view_pitch := 0.0
var _wraps_v := false               # does the world wrap north-south? (flat: yes)


# --- Running inside the Godot editor (@tool) ---------------------------------
#
# The panel builds every child in code, so without @tool `ui/SidePanel.tscn`
# opens as an empty grey box and there is nothing to look at or nudge. With it,
# the editor draws the real thing. What the editor CANNOT show is anything the
# running game feeds in — mana level, unit counts, the level's spell/building
# grants, the live minimap texture and the shaman portrait — so those fall back
# to their defaults and the pages render in their "nothing granted yet" state.
#
# Three traps this has to avoid, all of them CLAUDE.md's:
#  - gamedata/*.png are NOT importable resources. They must keep going through
#    Image.load_from_file in the editor exactly as at runtime, and must FAIL
#    SOFT when missing, or opening the scene on a fresh clone throws.
#  - there is no game viewport and no scaled CanvasLayer in the editor, so
#    _rebuild falls back to the engine's own 640x480 reference screen. What you
#    see in the editor is therefore the 1:1 case, which is the useful one: it is
#    the resolution the layout was authored against.
#  - nothing here may write to user:// or touch Settings. It does not: the panel
#    reads its knobs from @export vars and its art from res://.
func _ready() -> void:
	_group.allow_unpress = true
	ui_atlas = SpriteAtlas.new()
	if not ui_atlas.load_atlas("res://gamedata/ui.png", "res://gamedata/ui.json"):
		ui_atlas = null
	if Engine.is_editor_hint():
		# The editor has no size_changed worth listening to and no deferred
		# layer scale to wait for; build immediately so the scene is populated
		# the moment it opens.
		_rebuild()
		return
	var vp := get_viewport()
	if vp != null:
		vp.size_changed.connect(_on_viewport_resized)
	# DEFERRED, for the same reason _on_viewport_resized defers: our design-space
	# height is the viewport height divided by the UI layer's scale, and Main
	# does not set that scale until after this node is in the tree. Laying out
	# immediately reads scale 1.0, so the panel sizes itself to the FULL viewport
	# height and the layer then scales it again — 1.5x too wide at 1080p and
	# taller than the window, so the bottom of the panel is cut off.
	#
	# Invisible at exactly 720p, where the layer scale is 1.0 and the double
	# scaling is the identity. Every screenshot this project takes is 720p, which
	# is why it survived until the playtester ran the game at 1080p (2026-07-30).
	#
	# Safe to defer: every setter caches its value and null-guards the node, so
	# calls made before the first layout are picked up when it runs.
	call_deferred("_rebuild")


# Re-lay-out after an Inspector change. Guarded on _layout so the setters are
# safe to fire before the node is in the tree (Godot calls them while loading
# the scene), and cheap enough to run synchronously — the whole panel is a few
# dozen Controls.
func _editor_rebuild() -> void:
	if _layout != null:
		_rebuild()


func _on_viewport_resized() -> void:
	# Deferred: Main also listens to this signal to rescale the UI layer, and
	# our design-space height depends on that scale. Deferring guarantees we
	# read the layer's NEW scale regardless of signal connection order.
	call_deferred("_rebuild")


# --- Layout ------------------------------------------------------------------
#
# The whole panel is laid out at OpenPopulous Panel.cpp's literal coordinates
# in the native 100x476 space, times one scale factor. No containers, no
# margins, no centring: the original had none, which is why every
# container-based approximation of it read as "off". Draw order follows
# Panel.cpp too — the tabs really do overlap the minimap's bottom rows, and
# the region backgrounds overlap each other with the later one winning.

# A 640x480-design rect in this panel's own pixels — which ARE screen pixels,
# because _rebuild cancels the UI layer's scale on this node. The two axes have
# their own factors: the engine's FUN_00459570/FUN_00459590 scale x by
# screen_w/640 and y by screen_h/480 (see the header).
func _r(x: float, y: float, w: float, h: float) -> Rect2:
	return Rect2(x * _sx, y * _sy, w * _sx, h * _sy)


# A design rect in SCREEN PIXELS, with the engine's own integer arithmetic
# (DECODED 2026-10-22, popTB.exe; D3DPopTB's twins are 0x44a1f0/0x44a210):
#
#   FUN_0045bd60 @0x45bde4  builds the runtime gadget from the int16 template:
#                           fx = (x << 16) / 640, fw = (w << 16) / 640,
#                           fy = (y << 16) / 480, fh = (h << 16) / 480 — four
#                           `idiv`s, so each is TRUNCATED on its own (plus the
#                           window's own fraction, 0 for the side panel)
#   FUN_00459570 @0x459570  x_px = (screen_w * f) >> 16
#   FUN_00459590 @0x459590  y_px = (screen_h * f + screen_h / 2) >> 16
#
# and every paint routine asks for (fx, fy) and (fx + fw, fy + fh), so x2 is
# NOT x1 + w_px. 65536/640 is 102.4, so any x that is not a multiple of 5 loses
# a fraction at the first step and lands one pixel LEFT of x * screen_w/640:
# the enemy strips at design x=78 start at 77 at 640x480 and their x2 (98)
# comes out 97, exactly where the retail 1.02 capture puts them (green 78..95, a
# light rim at 77 and the shadow at 96). y has a half-pixel bias but the
# fraction is truncated first, so it can land a row high too: strip 3's y=138 is
# 18841/65536ths of 480 = 137.99 -> row 137, which the capture shows as the
# strip's top rim.
static func engine_rect(r: Rect2, screen: Vector2i) -> Rect2i:
	var fx: int = (int(r.position.x) << 16) / 640
	var fy: int = (int(r.position.y) << 16) / 480
	var fw: int = (int(r.size.x) << 16) / 640
	var fh: int = (int(r.size.y) << 16) / 480
	var half: int = screen.y / 2
	var x1: int = (screen.x * fx) >> 16
	var x2: int = (screen.x * (fx + fw)) >> 16
	var y1: int = (screen.y * fy + half) >> 16
	var y2: int = (screen.y * (fy + fh) + half) >> 16
	return Rect2i(x1, y1, x2 - x1, y2 - y1)


# engine_rect() in this panel's local units (which ARE screen px at zoom 1).
func _er(r: Rect2) -> Rect2:
	return Rect2(engine_rect(r, _screen))


# The panel's on-screen width, in real viewport pixels, WITHOUT laying anything
# out: 100 of the engine's 640 reference columns, times the UI zoom.
#
# This exists because reading it off the node cannot be done early enough.
# `_rebuild()` is deferred (it has to be — see _ready), so `panel_width` still
# holds its @export default and `size.x` reads 0 for the first frames, and
# Main's camera/sky code runs in that window. The old expression
# `panel.panel_width * _ui_layer.scale.x` therefore reported 168 design units
# where the panel painted 151 px, which mis-centred the 3D view and fed the sky
# backdrop a wrong left edge. A pure function of the viewport cannot drift.
static func screen_width(viewport_size: Vector2, ui_zoom := 1.0) -> float:
	return NATIVE_W / DESIGN_W * maxf(viewport_size.x, 1.0) * maxf(ui_zoom, 0.01)


# A gadget's INNER area, in this panel's local units.
#
# The engine insets in SCREEN PIXELS, not design units: `FUN_00404130`'s
# `ADD [x1], 2` / `SUB [x2], 3` land on coordinates FUN_00459570 has already
# scaled (0x4041ed-0x4041fc), and the shaman health bar does the same with 2 on
# all four sides (`FUN_00404310 @0x4043a6-0x4043be`). Local units are screen px
# over the zoom, so divide once.
func _inset_r(r: Rect2, tl: float, br: float) -> Rect2:
	var zoom: float = maxf(ui_zoom, 0.01)
	# The insets land on the ENGINE's integer rect (the paint routines add them
	# to FUN_00459570's output), so start from that, not from x * _sx.
	var a := _er(r)
	return Rect2(a.position + Vector2(tl, tl) / zoom,
			a.size - Vector2(tl + br, tl + br) / zoom)


func _portrait_inner() -> Rect2:
	return _inset_r(ELEM[1], PORTRAIT_INSET_TL, PORTRAIT_INSET_BR)


func _place(c: Control, x: float, y: float, w: float, h: float) -> void:
	var rect := _r(x, y, w, h)
	c.position = rect.position
	c.custom_minimum_size = rect.size
	c.size = rect.size


# A nine-slice chrome region, mouse-transparent. `centre` overrides the centre
# piece; PanelChrome.BORDER_ONLY suppresses it, which is what a shipped
# descriptor with a centre id of 0 asks for (see PanelChrome).
#
# Drawn the way FUN_00406140 draws it: composited at the gadget's EXACT pixel
# rect (engine_rect), each edge piece flush with the rect's own edge and the
# centre filling the rest (PanelChrome.nine_slice_exact — see there for the
# doubled bevel this retired). Falls back to the tiled box only when the exact
# composite is refused (no art, or a rect smaller than its corner, where the
# engine itself draws nothing).
func _chrome(prefix: String, x: float, y: float, w: float, h: float,
		centre: String = "") -> Panel:
	var p := Panel.new()
	var rr := _er(Rect2(x, y, w, h))
	var sb: StyleBoxTexture = _exact_box(prefix, rr, centre)
	if sb == null:
		sb = PanelChrome.nine_slice(prefix, centre, _k)
	if sb != null:
		p.add_theme_stylebox_override("panel", sb)
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	p.position = rr.position
	p.custom_minimum_size = rr.size
	p.size = rr.size
	_layout.add_child(p)
	return p


# The exact-size frame for a rect already in local px.
func _exact_box(prefix: String, rr: Rect2, centre: String = "") -> StyleBoxTexture:
	return PanelChrome.nine_slice_exact(prefix,
		Vector2i(roundi(rr.size.x), roundi(rr.size.y)), centre)


# One sprite from the chrome set, placed at a design-space position and drawn
# at ICON scale: art pixels times screen_w/640 on BOTH axes, which is what the
# engine does (`scale = (screen_w << 16)/640; w = w*scale>>16; h = h*scale>>16`
# at popTB 0x401974 and 0x405bd9 — note the height uses the WIDTH ratio too, so
# the art never squashes even though the layout does).
func _sprite(name: String, x: float, y: float, w: float = -1.0, h: float = -1.0) -> TextureRect:
	var t := TextureRect.new()
	var tex: ImageTexture = PanelChrome.texture(name)
	if tex != null:
		t.texture = tex
		if w < 0.0:
			w = float(tex.get_width())
		if h < 0.0:
			h = float(tex.get_height())
	t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	t.stretch_mode = TextureRect.STRETCH_SCALE
	t.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	t.position = Vector2(x * _sx, y * _sy)
	t.custom_minimum_size = Vector2(maxf(w, 0.0), maxf(h, 0.0)) * _ik()
	t.size = t.custom_minimum_size
	_layout.add_child(t)
	return t


# Screen px per art px for ICON sprites (see icon_scale_mode).
func _ik() -> float:
	return icon_k(_sx, _sy, icon_scale_mode)


static func icon_k(sx: float, sy: float, mode: String) -> float:
	return minf(sx, sy) if mode == "fit" else sx


# Screen px per art px for the live portrait figure. "width": the engine's rule,
# each axis by its own window ratio, so the shaman widens with the window (1.33x
# at 16:9, 1.79x at 21:9). "fit" (OURS): the smaller ratio on both axes, so she
# keeps her drawn shape on any screen.
static func portrait_k(vw: float, vh: float, mode: String) -> Vector2:
	if vw <= ART_SPRITE_MIN_W:
		return Vector2.ONE
	var sx8 := float(int(int(vw * 256.0 / DESIGN_W) * ART_SPRITE_NUM) / ART_SPRITE_DEN)
	var sy8 := float(int(int(vh * 256.0 / DESIGN_H) * ART_SPRITE_NUM) / ART_SPRITE_DEN)
	if mode == "fit":
		sx8 = minf(sx8, sy8)
		sy8 = sx8
	return Vector2(sx8, sy8) / 256.0


# The screen width the engine's icon-scale formula `(w << 16) / 640` is fed:
# the real width under "width", the width of the 4:3 box that fits the window
# under "fit" (so the ratio is min(w/640, h/480)).
static func icon_screen_w(screen: Vector2i, mode: String) -> int:
	return mini(screen.x, screen.y * 4 / 3) if mode == "fit" else screen.x


# The same, taking a decoded element rect straight out of ELEM.
func _chrome_r(prefix: String, r: Rect2, centre: String = "") -> Panel:
	return _chrome(prefix, r.position.x, r.position.y, r.size.x, r.size.y, centre)


# The same sprite, CENTRED in a design-space rect the way the tab glyphs'
# paint centres them (FUN_00405b10 @0x405bd9). NOT the help "?" — 0x4013e0 does
# not scale its glyph (help_glyph_box) — and no longer the mini-globe, which has
# its own integer transcription (globe_glyph_box):
#
#     w, h = sprite size * screen_w/640          (icon scale, BOTH axes)
#     x    = (x1 + x2)/2 - w/2
#     y    = (y1 + y2)/2 - h/2
#
# The centring happens in SCREEN pixels, and the icon's height is scaled by the
# WIDTH ratio while the rect's height is scaled by the HEIGHT ratio — so at a
# non-4:3 window the two do not cancel and the y term has to be computed in
# pixels, not in design units.
func _sprite_centred(name: String, x: float, y: float, w: float, h: float) -> TextureRect:
	var tex: ImageTexture = PanelChrome.texture(name)
	var aw := 0.0
	var ah := 0.0
	if tex != null:
		aw = float(tex.get_width())
		ah = float(tex.get_height())
	var px := x + 0.5 * w - 0.5 * aw * _ik() / maxf(_sx, 0.0001)
	var py := y + 0.5 * h - 0.5 * ah * _ik() / maxf(_sy, 0.0001)
	return _sprite(name, px, py)


# An empty slot: the frame WITHOUT its centre fill, so the panel wallpaper shows
# through. The original's tab pages are a full grid of these, which is why an
# empty page reads as seams rather than as unbroken gold — see PanelChrome's
# BORDER_ONLY note for the engine routine that draws it.
# One tab-page slot's frame, in the state where the slot holds nothing.
#
# The engine draws the FULL plate — centre included — for every slot on both
# pages (FUN_00401d10 @0x402046, FUN_004018a0 @0x40190f); it never uses a
# border-only set here. But an empty slot's gadget has its enable flag clear, so
# `FUN_00405fc0 @0x40600f` (spells) and `FUN_004018a0 @0x401908` (buildings)
# both raise render flag 8 first and the whole plate goes down at 34% over the
# wallpaper. Modulating the composited nine-slice is the same operation: the
# engine's blend is `ghost0[(src << 8) | dst]`, a 34/66 mix in palette space.
#
# Drawing it opaque is what turned the spell page into a grid of blank tiles.
#
# MEASURED RESIDUAL, RECORDED NOT TUNED (2026-08-03, the repo-root 1080p
# capture at 00:05:00 against our own 1920x1080 render, both sampled in design
# space against the wallpaper band at y 205..211 that no gadget covers):
#
#   whole empty cell vs wallpaper   reference  +1.8 +3.9 +4.2
#                                   ours       +0.7 +1.7 +1.9
#
# So our ghosted plate is roughly half the tint the original shows, and on the
# plate's side bands alone it is fainter still. **Do not close that by moving
# EMPTY_CELL_FADE** — 0.34 is the decoded blend and the gap is a MECHANISM
# difference, the same one this file already records for the units row: the
# engine mixes 34/66 in PALETTE space per texel and snaps to the nearest entry,
# while `modulate` is a linear-space alpha over an already-composited texture.
# Between two near-identical bright golds those two operations do not agree,
# and the reference's empty cell is even DARKER than the wallpaper on its side
# bands (-1.2 -2.6 -3.3) where a plain alpha can only ever move toward the
# plate. Closing it properly means running `popdata.generate_ghost_table`'s
# blend against what is actually behind each texel, not picking a new number.
#
# `glyph` draws state 4 — the `?` for a slot the level will reveal later —
# centred in the cell, as a SIBLING of the plate rather than a child, because
# the plate and the glyph do NOT share a ghost state. See `glyph_ghost`.
#
# --- WHICH `?` IS GHOSTED, and why it is not both (DECODED 2026-08-03) --------
#
# Both paint routines raise render flag 8 (the 34% `ghost0` blend) for a slot
# whose enable flag is clear, and both then draw a plate and a glyph. Only the
# SPELL glyph comes out ghosted, because of one instruction inside the shared
# nine-slice painter:
#
#   FUN_00405fc0 @0x40606b   `and dword [0x9735dc], 0xfffffff7` — it CLEARS
#                            flag 8 on the way out, unconditionally, having set
#                            it itself at 0x406034 for the frame it just drew.
#
# So whatever the caller raised before calling it is gone afterwards:
#
#   buildings  FUN_004018a0 raises flag 8 at 0x401908, calls the painter at
#              0x40191f, and blits sprite 1055 at 0x401b17-0x401bb6 with the
#              flag now CLEAR. The `?` is OPAQUE.
#   spells     FUN_00401d10 calls the painter at 0x402055 and then RE-RAISES
#              flag 8 at 0x402744, four instructions into the mode-4 branch,
#              before blitting sprite 1056. The `?` is GHOSTED.
#
# That lone `or` at 0x402744 reads as redundant until you know 0x40606b exists;
# it is the whole difference between the two pages. MEASURED on the retail
# captures, which is what sent us looking for it — sampling the darkest 12% of
# each `?` cell against a wallpaper of (228,170,54):
#
#                          reference     predicted opaque   predicted 34%
#   buildings (m09)        ( 77, 27, 47)  ( 79, 36, 75)      (177,125, 61)
#   spells    (m01)        (189,128, 30)  ( 80, 36, 76)      (178,125, 62)
#
# — each landing on the opposite prediction, and not marginally. (The building
# `?`'s blue is 28 low because a small saturated purple does not survive a
# 640x360 YouTube encode upscaled 4x; red and green are within 2 and 9.)
func _slot_frame(parent: Control, prefix: String, r: Rect2,
		centre: String = "", glyph: String = "", glyph_ghost: bool = false) -> Panel:
	var p := Panel.new()
	p.modulate = Color(1, 1, 1, EMPTY_CELL_FADE)
	var sb: StyleBoxTexture = PanelChrome.nine_slice(prefix, centre, _k)
	if sb == null:
		return null
	p.add_theme_stylebox_override("panel", sb)
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	p.position = r.position
	p.custom_minimum_size = r.size
	p.size = r.size
	parent.add_child(p)
	if glyph != "":
		var tex: ImageTexture = PanelChrome.texture(glyph)
		if tex != null:
			var t := TextureRect.new()
			t.texture = tex
			t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			t.stretch_mode = TextureRect.STRETCH_SCALE
			t.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
			t.mouse_filter = Control.MOUSE_FILTER_IGNORE
			if glyph_ghost:
				t.modulate = Color(1, 1, 1, EMPTY_CELL_FADE)
			# ICON scale, like every other glyph the panel blits: art px times
			# screen_w/640 on BOTH axes (see _sprite). The engine's floor —
			# no scaling at or below 640 columns — is the identity at _sx = 1,
			# which is exactly where that floor bites.
			var sz := Vector2(float(tex.get_width()), float(tex.get_height())) * _ik()
			t.custom_minimum_size = sz
			t.size = sz
			t.position = r.position + ((r.size - sz) * 0.5).floor()
			parent.add_child(t)
	return p


func _rebuild() -> void:
	# In the EDITOR, always lay out against the engine's own 640x480 reference
	# screen: get_viewport() there is the editor's own viewport, whose size has
	# nothing to do with the game window, and 1:1 is the case the coordinates
	# were authored for anyway.
	var vw := DESIGN_W
	var vh := DESIGN_H
	var vp := get_viewport()
	if not Engine.is_editor_hint() and vp != null \
			and vp.get_visible_rect().size.y > 0.0:
		vw = float(vp.get_visible_rect().size.x)
		vh = float(vp.get_visible_rect().size.y)
	if layout_screen_override.x > 0 and layout_screen_override.y > 0:
		vw = float(layout_screen_override.x)
		vh = float(layout_screen_override.y)
	# Main scales the whole UI layer (settings.ui_scale * vh / 720). The panel
	# has to work in REAL SCREEN PIXELS — the engine's chrome is blitted at its
	# own pixel size and never stretched (FUN_00406140/FUN_00405a10) — so cancel
	# the layer's scale on this node and re-apply only the user's zoom. At
	# ui_zoom 1 the wallpaper and every bevel are then exactly 1:1, as shipped.
	var layer_k := 1.0
	var parent_layer := get_parent()
	if parent_layer is CanvasLayer and (parent_layer as CanvasLayer).scale.y > 0.0:
		layer_k = (parent_layer as CanvasLayer).scale.y
	var zoom: float = maxf(ui_zoom, 0.01)
	scale = Vector2(zoom / layer_k, zoom / layer_k)
	# Local px = screen px / zoom, so the design->local factors are the engine's
	# own screen ratios with the zoom divided out.
	_sx = vw / (DESIGN_W * zoom)
	_sy = vh / (DESIGN_H * zoom)
	_screen = Vector2i(maxi(1, roundi(vw / zoom)), maxi(1, roundi(vh / zoom)))
	# The chrome is NEVER upscaled: art pixel = screen pixel. Kept as a variable
	# because PanelChrome takes it, and because a future "chunky UI" option is
	# the only honest place to depart from the original here.
	_k = 1
	_s = _sy
	# The sprite-stack scale for the portrait, exactly as FUN_004e7190 @0x4e72db
	# computes it: integer 8.8 fixed point, and NO scaling at all at or below 640
	# columns. Divided by `zoom` because this node's local units are screen px
	# over the zoom (see the `scale =` above).
	_art_px = portrait_k(vw, vh, icon_scale_mode) / zoom
	panel_width = NATIVE_W * _sx
	minimap_size = NATIVE_MAP * Vector2(_sx, _sy)
	custom_minimum_size = Vector2(panel_width, DESIGN_H * _sy)
	size = custom_minimum_size

	if _layout != null:
		_layout.queue_free()
	_tab_buttons.clear()
	_tab_glyphs.clear()
	_unit_buttons.clear()
	_people_cells.clear()                       # they go with the old layout
	_charge_bar = null

	# The panel body: the game's own 32x32 tiling fill (hfx0-0 PANEL_2_C),
	# falling back to flat gold on a checkout with no converted assets.
	var bg: StyleBox = PanelChrome.tiling("panel_2_c", _k)
	if bg == null:
		var flat := StyleBoxFlat.new()
		flat.bg_color = gold
		bg = flat
	bg.set_content_margin_all(0)
	add_theme_stylebox_override("panel", bg)

	_layout = Control.new()
	_layout.name = "Layout"
	add_child(_layout)

	_build_chrome()

	_content = Control.new()
	_content.name = "TabContent"
	_place(_content, 0.0, 204.0, 100.0, DESIGN_H - 204.0)
	_layout.add_child(_content)

	# FLASH_BUTTON's highlight paints after every gadget (0x44af2e): on top.
	_flash_layer = Control.new()
	_flash_layer.name = "FlashHighlight"
	_flash_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_flash_layer.size = Vector2(_screen)
	_flash_layer.draw.connect(_draw_flash.bind(_flash_layer))
	_layout.add_child(_flash_layer)

	var tab_index := {"build": 0, "spell": 1, "people": 2}
	if Engine.is_editor_hint():
		_current_tab = start_tab
	if _tab_buttons.size() == 3:
		_tab_buttons[int(tab_index[_current_tab])].button_pressed = true
	_show_tab(_current_tab)

	# Re-apply state that predates the rebuild.
	set_minimap(_minimap_tex)
	set_portrait(_portrait_tex)
	set_portrait_frame(_portrait_frame)
	set_mana(mana)
	_apply_population()
	_apply_follower_counts()


func _build_chrome() -> void:
	_shaman_elem_nodes.clear()
	# --- Minimap: full-bleed 100x96 at (0,0), like DrawSprite 690-693 ----------
	var map_holder := Control.new()
	map_holder.name = "MapHolder"
	_place(map_holder, 0.0, 0.0, NATIVE_MAP.x, NATIVE_MAP.y)
	map_holder.gui_input.connect(_on_map_input)
	_layout.add_child(map_holder)

	var sea := ColorRect.new()
	sea.color = TEAL
	sea.set_anchors_preset(Control.PRESET_FULL_RECT)
	sea.mouse_filter = Control.MOUSE_FILTER_IGNORE
	map_holder.add_child(sea)

	_minimap = TextureRect.new()
	_minimap.name = "Minimap"
	_minimap.set_anchors_preset(Control.PRESET_FULL_RECT)
	_minimap.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_minimap.stretch_mode = TextureRect.STRETCH_SCALE
	_minimap.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	# The world wraps, so the map does: sampling past an edge must come back on
	# the other side rather than clamp, or the seam smears the edge row across
	# whatever the rotation drags into view. This is 0x0042ba10's four-quadrant
	# block copy expressed as a sampler mode.
	_minimap.texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	_minimap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var map_shader := Shader.new()
	map_shader.code = MAP_SHADER
	_map_mat = ShaderMaterial.new()
	_map_mat.shader = map_shader
	_minimap.material = _map_mat
	_push_map_uniforms()
	map_holder.add_child(_minimap)

	_wedge = Control.new()
	_wedge.name = "Wedge"
	_wedge.set_anchors_preset(Control.PRESET_FULL_RECT)
	_wedge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# NOT clipped, and it no longer needs to be. It used to be: the marker was
	# drawn at the focus cell's position on a fixed world picture, a Control's
	# own draw calls are NOT bounded by its rect in Godot, and so at focus cell
	# x=127 the disc's right half drew over the 3D viewport, past the panel's
	# stone border (2026-08-02: "it's also possible to see the map camera
	# icon outside of the minimap").
	#
	# That whole failure mode is gone with the decode above. The engine centres
	# the map on the camera (0x0042ba10), so the marker sits at the map's exact
	# centre — 50x49 native px from the nearest edge against a marker that
	# reaches under 8 — and it cannot approach an edge at any focus cell. The
	# clip was guarding against a placement rule the engine does not use.
	# test_minimap_centred pins the containment as a MEASUREMENT (reach against
	# the clickable disc) rather than as a clip that would hide a regression.
	# Bound to ITS node, not read off `_wedge`: a rebuild replaces `_wedge`
	# while the outgoing node can still receive one last draw before it is
	# freed, and drawing through the member then paints onto the NEW node
	# from outside its draw — the stream of "Drawing is only allowed inside
	# this node's _draw()" errors in the playtester's log, one per rebuild.
	_wedge.draw.connect(_draw_wedge.bind(_wedge))
	map_holder.add_child(_wedge)

	# The porthole, drawn ON TOP of the map — it is what makes the minimap a
	# window in rock rather than a bare rectangle.
	#
	# It is a NINE-SLICE at 1:1 art scale, filling the map's own 100x96 rect:
	# sprites 690-693 are the four 50x49/50x50 corners and 694-697 are 3-px edge
	# strips tiled between them (FUN_00401280 @0x401280 ->
	# FUN_00406140 @0x406140, descriptor 0x005752f8). Because the art never
	# scales, the SHAPE depends on the rect's pixel size: at 640x480 the corners
	# alone fill 100x96 and it is a circle, which is what the five native retail
	# screenshots show; at 1920x1080 the rect is 300x216 and 200 px of thin
	# straight edge appear between the corners, which is what the HD gameplay
	# videos show. Both sources were right; the frame was being SCALED here, and
	# a scaled 100x99 corner block is the oval the playtester reported as "too much rock".
	#
	# Built at the map rect's exact pixel size, so it must be rebuilt whenever
	# the panel is. It goes in _layout rather than in map_holder purely so the
	# tab strip, added later, still draws over its bottom rows.
	var map_px := _r(0.0, 0.0, NATIVE_MAP.x, NATIVE_MAP.y).size
	var porthole: ImageTexture = PanelChrome.minimap_porthole(
			Vector2i(int(round(map_px.x)), int(round(map_px.y))))
	if porthole != null:
		var frame := TextureRect.new()
		frame.name = "MapPorthole"
		frame.texture = porthole
		frame.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		frame.stretch_mode = TextureRect.STRETCH_SCALE
		frame.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_place(frame, 0.0, 0.0, NATIVE_MAP.x, NATIVE_MAP.y)
		_layout.add_child(frame)

	# Element 23, the strip under the map: hfx 700 (MINIMAP_BACKGROUND) tiled 1:1
	# over (0,90) 100x32, painted AFTER the minimap so it covers the porthole's
	# bottom six rows; the wallpaper (from 110) and the tabs cover the rest
	# (panel-draw.md 4.2).
	var strip := Panel.new()
	var st: StyleBoxTexture = PanelChrome.tiling("minimap_background", _k)
	if st != null:
		strip.add_theme_stylebox_override("panel", st)
	strip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_place(strip, ELEM[23].position.x, ELEM[23].position.y, ELEM[23].size.x, ELEM[23].size.y)
	_layout.add_child(strip)

	# --- Shaman area background: element idx 22, (0,110) 100x64 ----------------
	# DECODED. Panel.cpp's (0,109) 100x70 is one unit high and six too tall; the
	# element array's own int16s say 110 and 64, the same 100x64 wallpaper block
	# the units row uses at y=149.
	_chrome_r("panel_1", ELEM[22])

	# --- Tabs: DECODED, elements idx 4 / 3 / 5 (popTB.exe, 2026-08-03) --------
	#
	# All three are 34x27 at y=86, x = 0 (buildings), 32 (spells), 64 (people),
	# so they overlap their neighbours by 2 and touch both panel edges. That
	# retires Panel.cpp's (3/33/63, 85) 32x27, which left a 3-unit gutter at each
	# end. The tab's TYPE is 5 and its `+0x2f` is the child window id it opens —
	# 3 (buildings), 2 (spells), 4 (people) — which is what names each rect;
	# tooltips 754/755/756 agree.
	#
	# The SECOND rect at +0x1d/+0x1f is y=82, and it is the MOUSE HIT box, not a
	# "raised when selected" position: FUN_0045b930 @0x45baf6 tests the pointer
	# against +0x3f/+0x43 (the runtime copy of +0x1d/+0x1f) with the SAME w/h,
	# while every paint routine takes its rect from +0x37/+0x3b (the copy of
	# +0x19/+0x1b). So a tab is clickable 4 units higher than it is drawn,
	# reaching up into the minimap's bottom rows. (docs/formats/panel-layout.md
	# used to read this as a selected-state offset.)
	#
	# `+0x0c` is set on the SPELLS element alone, and FUN_0045b930 opens the
	# first type-5 element that has it — so the spells page is the engine's own
	# default page, which is what start_tab already defaults to.
	#
	# Paint order is the reverse of array order, so people paints first and
	# spells last: the middle tab wins both overlaps. Built in that order here
	# so Godot's child order matches; the arrays stay indexed build/spell/people
	# because show_tab() addresses them by that index.
	var tab_defs := [["build", "tab_buildings", 4],
			["spell", "tab_spells", 3],
			["people", "tab_units", 5]]
	var tab_up: StyleBoxTexture = PanelChrome.nine_slice("tab_back", "", _k)
	var tab_sel: StyleBoxTexture = PanelChrome.nine_slice("tab_front", "", _k)
	var tab_hov: StyleBoxTexture = PanelChrome.nine_slice("tab_back_highlighted", "", _k)
	_tab_buttons.resize(3)
	_tab_glyphs.resize(3)
	for i in [2, 0, 1]:
		var b := _TabButton.new()
		b.toggle_mode = true
		b.button_group = _tab_group
		b.focus_mode = Control.FOCUS_NONE
		# A type-5 gadget acts on the press edge (left button only).
		b.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS
		if tab_up != null:
			b.add_theme_stylebox_override("normal", tab_up)
			b.add_theme_stylebox_override("hover", tab_hov if tab_hov != null else tab_up)
			b.add_theme_stylebox_override("pressed", tab_sel if tab_sel != null else tab_up)
			# FUN_00406080 @0x4060fb: the SELECTED bit `+0x2a` is tested first,
			# so the open tab keeps its front frame under the pointer too.
			b.add_theme_stylebox_override("hover_pressed", tab_sel if tab_sel != null else tab_up)
		else:
			_gold_button(b, true)
		var tr: Rect2 = ELEM[int(tab_defs[i][2])]
		_place(b, tr.position.x, tr.position.y, tr.size.x, tr.size.y)
		b.hit_dy = (TAB_HIT_Y - tr.position.y) * _k      # +0x1d/+0x1f's y, same w/h
		var tab_id: String = String(tab_defs[i][0])
		b.pressed.connect(func():
			# Already open: no callback, no sound (0x44b890). Otherwise the
			# window opener plays PAGETURN and nothing else (panel-draw.md 1.8).
			if tab_id == _current_tab:
				return
			if tab_id == "build" and not build_tab_allowed():
				# Refused (0x44bfd8 -> 0x44c3ef): no sound, no page change.
				show_tab(_current_tab)
				return
			panel_sound.emit(SND_PAGETURN)
			_show_tab(tab_id))
		_layout.add_child(b)
		_tab_buttons[i] = b
		# The glyph is CENTRED in the gadget rect at icon scale — FUN_00405b10
		# @0x405bd9: x = (x1+x2)/2 - w/2, y = (y1+y2)/2 - h/2, with w/h the
		# sprite's own size times screen_w/640 on both axes.
		_tab_glyphs[i] = _sprite_centred(String(tab_defs[i][1]),
				tr.position.x, tr.position.y, tr.size.x, tr.size.y)
		var gi: int = i
		# The glyph is `+0x4f + held` (0x405bb0): ONLY a held button lights it.
		# Hover changes the frame alone, and so does being the open tab.
		b.button_down.connect(func(): _tab_glyph_state(gi, true))
		b.button_up.connect(func(): _tab_glyph_state(gi, false))
		b.mouse_exited.connect(func(): _tab_glyph_state(gi, false))

	# --- Shaman row widgets: ALL DECODED from the element array ----------------
	#
	# Every rect below is the int16 pair at +0x19/+0x1b and +0x21/+0x23 of the
	# element it names, read out of popTB.exe's 0x00575668 array (2026-08-03).
	# They replace Panel.cpp's numbers AND the invented 3-unit `bev` that used to
	# be added to each of them — the fudge existed because Panel.cpp's y values
	# for this row are one to three units high, so nudging the whole row down
	# hid it. Individually decoded, no nudge is left to apply:
	#
	#   idx 12  globe    (6,122) 24x18   Panel.cpp said (5,122) 22x18
	#   idx  1  portrait (33,114) 30x35  Panel.cpp said (32,113) 30x35
	#   idx 19  help "?" (64,114) 13x12  Panel.cpp said (63,113) 13x12
	#   idx  2  health   (64,126) 10x22  Panel.cpp said (63,126) 10x21
	#   idx 9-11 tribes  (78,114/126/138) 20x11  Panel.cpp said x=77
	#
	# Mini globe button — idx 12, paint FUN_00405c80 @0x405c80. Its glyph sprite
	# is `+0x25 + 2 + (toggle ? 0 : -2) + pressed` = hfx 875 off / 877 on, its
	# 19x16 box centred in the gadget rect at icon scale (globe_glyph_box).
	var globe := Button.new()
	globe.focus_mode = Control.FOCUS_NONE
	# Gadget type 3: no press callback and no generic 106 (0x44c08f skips the
	# sound gate); the callback runs on every RELEASE (0x44c4fe).
	globe.action_mode = BaseButton.ACTION_MODE_BUTTON_RELEASE
	_globe_btn = globe
	# Its FRAME is its own three sets, not panel_3: popTB FUN_00405c80 @0x405cef
	# hands FUN_00406080 0x5753b8 / 0x5753d0 / 0x5753e8 = hfx 767-775 resting,
	# 785-793 when `+0x2a` (the latched Commandee state) is set, 776-784 when
	# hovered / held / `+0x0c` — `+0x2a` tested first (0x4060fb). panel_3, the
	# portrait's INSET frame, drew a sunken box with a dark rim round the
	# globe that the 1.02 captures do not have (feedback: "spills over").
	# Sized first: the frame is composited at the button's exact pixel rect.
	var gpx := _er(ELEM[12])
	globe.position = gpx.position
	globe.custom_minimum_size = gpx.size
	globe.size = gpx.size
	if PanelChrome.nine_slice("globe_button", "", _k) == null:
		_gold_button(globe, false)
	_refresh_globe_frame()
	# DECODED 2026-10-21b: element 12 (template 0x5cb1b8, click 0x4a1680, update
	# 0x4a16f0, paint 0x4a1a30) is the COMMANDEE toggle, not the planet
	# overview's door. Tooltip lang00 758 "Commandee Toggle"; the glyph is
	# 875 + 2 * on + held = off / off_to_on / on / on_to_off.
	globe.tooltip_text = lang_text(758)
	globe.pressed.connect(func(): commandee_toggled.emit())
	globe.mouse_entered.connect(func(): _set_globe_hot(true))
	globe.mouse_exited.connect(func():
		_globe_held = false
		_set_globe_hot(false))
	# HOVER lights the frame only (776); the glyph's +1 is a HELD button.
	globe.button_down.connect(func():
		_globe_held = true
		_set_globe_hot(true))
	globe.button_up.connect(func():
		_globe_held = false
		_set_globe_hot(globe.is_hovered()))
	_layout.add_child(globe)
	# The glyph, placed by 0x405c80's own arithmetic (globe_glyph_box) and then,
	# unless glyph_centring is "engine", re-centred on what is VISIBLE (see
	# globe_glyph_visible_x for why the engine's rule drifts left above 800).
	var gtex: ImageTexture = PanelChrome.texture(_globe_glyph())
	if gtex != null:
		var art := Vector2i(gtex.get_width(), gtex.get_height())
		var gbox := globe_glyph_box(engine_rect(ELEM[12], _screen), art, icon_screen_w(_screen, icon_scale_mode))
		if glyph_centring != "engine":
			# The RESTING glyph's art columns, for every state, so the globe does
			# not shuffle sideways as the hover/on frames swap in.
			var used := Rect2i(0, 0, art.x, art.y)
			var rest_path := PanelChrome.DIR + "miniglobe_off.png"
			if FileAccess.file_exists(rest_path):
				var rest_img := Image.load_from_file(rest_path)
				if rest_img != null:
					used = rest_img.get_used_rect()
			var vis := _frame_visible_span(globe)
			if vis.y > vis.x:
				gbox.position.x = globe_glyph_visible_x(gbox, art.x,
					used.position.x, used.end.x, vis.x, vis.y)
		var gs := TextureRect.new()
		gs.name = "GlobeGlyph"
		gs.texture = gtex
		gs.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		gs.stretch_mode = TextureRect.STRETCH_SCALE
		gs.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		gs.mouse_filter = Control.MOUSE_FILTER_IGNORE
		gs.position = Vector2(gbox.position)
		gs.custom_minimum_size = Vector2(gbox.size)
		gs.size = Vector2(gbox.size)
		_layout.add_child(gs)
		_globe_sprite = gs

	# Portrait — idx 1, (33,114) 30x35, paint FUN_00404130 @0x404130: the game's
	# inset frame around a BLACK box, with the shaman drawn on the black, not on
	# gold. Frame, insets and anchor are all DECODED — see PORTRAIT_* above.
	_portrait_frame_panel = _chrome_r("panel_3", ELEM[1])
	_shaman_elem_nodes.append(_portrait_frame_panel)
	var pin := _portrait_inner()
	var black := ColorRect.new()
	_portrait_bg = black
	_shaman_elem_nodes.append(black)
	black.color = Color(0, 0, 0)
	black.mouse_filter = Control.MOUSE_FILTER_IGNORE
	black.position = pin.position
	black.custom_minimum_size = pin.size
	black.size = pin.size
	_layout.add_child(black)
	# The LIVE portrait: the shaman's current animation frame, drawn as a stack
	# of VELE elements exactly like the world sprite (render/UnitSprite.gd).
	#
	# That it is LIVE was read off captures — six retail portraits show five
	# different poses of the same shaman, including a crouch sat low and right of
	# centre, which a centred still cannot do. The exe agrees and says more: the
	# stack is drawn through the ordinary sprite-stack blitter at a FIXED UI
	# scale from a fixed anchor, which is exactly why a crouch sits low.
	# Main pushes the frame; see set_portrait_frame.
	#
	# NO CLIP, and painted OVER the rest of the panel. The paint callback
	# (0x404130) fills the inner box (0x50ef90 is a filled rect, not a clip) and
	# calls FUN_00469fb0 with no clip rectangle anywhere on the path, and the
	# panel paints its elements in REVERSE array order (FUN_0045bd60 links each
	# at the head), so element 1 paints second to last — over the tabs, the
	# globe button, the unit row and both wallpapers. The retail 1.02 recording of a
	# Tornado cast (2026-10-14) shows exactly that: she rises with her headdress
	# over the spells tab and her arms and the magic past the box sides. This
	# was `clip_contents = true` until then, which cut her staff off.
	_portrait_live = Control.new()
	_portrait_live.name = "PortraitLive"
	_portrait_live.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_portrait_live.clip_contents = false
	_portrait_live.z_index = 1
	_portrait_live.draw.connect(_draw_portrait.bind(_portrait_live))
	_portrait_live.position = pin.position
	_portrait_live.custom_minimum_size = pin.size
	_portrait_live.size = pin.size
	_layout.add_child(_portrait_live)

	_portrait = TextureRect.new()
	_portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_portrait.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_portrait.position = pin.position
	_portrait.custom_minimum_size = pin.size
	_portrait.size = pin.size
	_layout.add_child(_portrait)
	_shaman_elem_nodes.append(_portrait_live)   # the still follows _refresh_portrait_figure

	# The hit area, LAST so it sits above the black, the live frame and the
	# still — see PORTRAIT_CLICK. It covers the element's OUTER rect, not the
	# inset interior: the engine hit-tests gadgets by the record's own
	# `+0x19/+0x1b`+`+0x21/+0x23` rect, and the 2/3 px inset is a paint-time
	# detail of the frame rather than a smaller button.
	var hit := Control.new()
	hit.name = "PortraitHit"
	hit.mouse_filter = Control.MOUSE_FILTER_STOP
	hit.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	hit.tooltip_text = portrait_tip(_shaman_present)   # element 1 +0x2d = 0x2f7
	_portrait_hit = hit
	var hr := _r(ELEM[1].position.x, ELEM[1].position.y,
			ELEM[1].size.x, ELEM[1].size.y)
	hit.position = hr.position
	hit.custom_minimum_size = hr.size
	hit.size = hr.size
	hit.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed:
			var mb := ev as InputEventMouseButton
			if mb.button_index == MOUSE_BUTTON_LEFT:
				portrait_clicked.emit(PORTRAIT_SUBTYPE)
			elif mb.button_index == MOUSE_BUTTON_RIGHT:
				portrait_zoom.emit(mb.shift_pressed))
	_layout.add_child(hit)
	_shaman_elem_nodes.append(hit)
	_portrait_state = _track(hit, _refresh_portrait_look)
	_portrait_boxes = {"rest": _portrait_frame_panel.get_theme_stylebox("panel"),
		"held": _portrait_frame_panel.get_theme_stylebox("panel"),   # B == A
		"hover": PanelChrome.nine_slice("panel_3_alt", "", _k)}
	_refresh_portrait_look()

	# Help "?" — idx 19, (64,114) 13x12. Its paint FUN_004013e0 @0x4013e0 opens
	# with the GENERIC BUTTON FRAME (FUN_00405fc0 with 0x00575370/88/a0 = hfx
	# 1005-1013 / 1014-1022 / 996-1004), not the small inset panel this used to
	# draw, and then centres hfx sprite `+0x25 + (screen_w > 800)` - 105, or 106
	# on a wide screen: the engine's own glyph (4x6 / 8x12 px), exported as
	# `help_glyph` / `help_glyph_wide` by tools/convert_ui.py. It was a font
	# Label until 2026-10-21, when the two sprites were found in the hfx0-0 atlas.
	#
	# THE GLYPH IS NOT SCALED (re-read 2026-10-22, feedback: "a large black ? with
	# no button"). The tail of 0x4013e0 (D3D twin 0x49d1d0, byte-identical in
	# shape) is
	#     ecx = (word [0x884c67] > 0x320) ? 1 : 0        screen_w > 800
	#     spr = table[(+0x4f + ecx) * 8]                  hfx 105 / 106
	#     x   = (x1 + x2) / 2 - (spr.w >> 1)
	#     y   = (y1 + y2) / 2 - (spr.h >> 1)
	#     FUN_0050edd0(x, y, spr)                         the 1:1 blit
	# with no icon-scale step at all: unlike the tab and unit glyphs
	# (FUN_00405b10's `w * screen_w / 640`) and the mini-globe (0x405d82), the
	# "?" goes down at its own 4x6 or 8x12 pixels — the wide sprite IS the
	# engine's whole answer to resolution. We drew it through _sprite_centred,
	# i.e. 8x12 times screen_w/640: 16x24 at 1280, spilling out of a 26x18
	# button and covering its bevel, which is the "large black ?" The playtester saw.
	_chrome_r("panel_button", ELEM[19])
	_tip_hit("HelpTip", ELEM[19], lang_text(965))   # element 19 +0x2d = 965
	# Left = right = 0x49d150, on PRESS: enter query mode (Main, ui/Encyclopaedia.gd).
	var help_hit := _tip_hit("HelpHit", ELEM[19], "")
	help_hit.mouse_filter = Control.MOUSE_FILTER_STOP
	help_hit.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed and (ev.button_index == MOUSE_BUTTON_LEFT \
				or ev.button_index == MOUSE_BUTTON_RIGHT):
			help_clicked.emit())
	var help_name := help_glyph_name(_screen.x)
	var help_tex: ImageTexture = PanelChrome.texture(help_name)
	if help_tex != null:
		var hbox := help_glyph_box(engine_rect(ELEM[19], _screen),
			Vector2i(help_tex.get_width(), help_tex.get_height()))
		var hg := TextureRect.new()
		hg.texture = help_tex
		hg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		hg.stretch_mode = TextureRect.STRETCH_SCALE
		hg.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		hg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		hg.position = Vector2(hbox.position)
		hg.custom_minimum_size = Vector2(hbox.size)
		hg.size = Vector2(hbox.size)
		hg.name = "HelpGlyph"
		_layout.add_child(hg)
	else:
		# A checkout whose gamedata predates the converter change.
		var help := Label.new()
		help.text = "?"
		help.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		help.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		help.add_theme_font_size_override("font_size", maxi(7, roundi(7.0 * _s)))
		help.add_theme_color_override("font_color", GLYPH)
		help.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_place(help, ELEM[19].position.x, ELEM[19].position.y, ELEM[19].size.x, ELEM[19].size.y)
		_layout.add_child(help)

	# Shaman health — idx 2, (64,126) 10x22, paint FUN_00404310 @0x404310 (D3D
	# twin 0x4a0050). DECODED 2026-08-03: the frame is nine-slice descriptor
	# 0x005751a8 (hfx [nw 1014, n 1018, ne 1015, w 1020, c *0*, e 1021, sw 1016,
	# s 1019, se 1017]) — the pressed-button block with a zeroed centre, the same
	# border-only set the charge-rate bar uses, NOT HFX_Defs' `health_*`
	# (987-995). The interior is inset 2 SCREEN px on all four sides
	# (0x4043a6-0x4043be). FILL (decoded 2026-10-21, panel-layout.md): black,
	# then white from the BOTTOM `trunc(h * health / max)` px high, the whole
	# interior white when health > max, all black with no shaman / max 0.
	_shaman_elem_nodes.append(_chrome_r("panel_button_down", ELEM[2], PanelChrome.BORDER_ONLY))
	var hin := _inset_r(ELEM[2], 2.0, 2.0)
	_hp_rect = hin
	_hp_bg = ColorRect.new()
	_hp_bg.color = Color(0, 0, 0)
	_hp_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hp_bg.position = hin.position
	_hp_bg.size = hin.size
	_layout.add_child(_hp_bg)
	_hp_fill = ColorRect.new()
	_hp_fill.color = Color(1, 1, 1)
	_hp_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layout.add_child(_hp_fill)
	_shaman_elem_nodes.append(_hp_bg)
	_apply_health()
	_shaman_elem_nodes.append(_tip_hit("HealthTip", ELEM[2], lang_text(968)))  # element 2 +0x2d = 968
	_apply_shaman_elems_hidden()

	# Enemy tribe strips — idx 9/10/11, (78,114), (78,126), (78,138), each
	# 20x11, paint FUN_004014b0 @0x4014b0, tooltip 952, `+0x37` = the tribe 1/2/3
	# that owns the slot. The array ALSO holds idx 6/7/8 at the identical rects
	# with paint FUN_004015f0 and tooltip 953: elements carry a video-mode filter
	# in their `+0x41` flags, and FUN_0045b930 @0x45bb3e skips bit 1 when
	# `_DAT_00884bf9 & 8` is clear and bit 0 when it is set. 9-11 are flags 0x21
	# (normal mode) and 6-8 are 0x22 (the alternate mode), so the ordinary panel
	# uses 9-11. Which strips SHOW depends on who is in the level; Main wires
	# that via set_enemy_tribes, defaulting to red (the mission-1 enemy).
	var strip_e := {"red": 9, "yellow": 10, "green": 11}
	_strips = {}
	for t in _enemy_tribes:
		if strip_e.has(t):
			# Placed by engine_rect, so at 640x480 it covers x 77..96 (the playtester's
			# capture to the pixel) and ends a pixel short of the shaman row's
			# right rim, which since the exact nine-slice is ONE bevel at 96..99.
			# Its paint (popTB FUN_004014b0 @0x4015bc / D3D 0x49d2a0) is nothing
			# but FUN_00406140 over the element rect with the tribe's descriptor
			# from the 12-byte table at 0x577a38 (+4 = the lit one): no offset,
			# no inset, no glyph — so the rect IS the strip.
			var sel: Rect2 = ELEM[int(strip_e[t])]
			var spn: Panel = _chrome_r("%s_enemy_icon" % String(t), sel)
			# The LIT frame FUN_0049d2a0 swaps in (see update_strips).
			var lit_sb: StyleBoxTexture = _exact_box(
				"%s_highlighted_icon" % String(t), _er(sel))
			if lit_sb == null:
				lit_sb = PanelChrome.nine_slice("%s_highlighted_icon" % String(t), "", _k)
			_strips[String(t)] = {"panel": spn,
				"norm": spn.get_theme_stylebox("panel"),
				"lit": lit_sb,
				"state": 0}
			# Each strip is also the spy DISGUISE button (docs/engine/decodes/
			# spy.md 5): hover callback 0x49d5f0 sets the target, a click with
			# spies selected issues command 0x10. n = `+0x37`, 1..3.
			var strip_n: int = int(strip_e[t]) - 8
			var sr: Rect2 = ELEM[int(strip_e[t])]
			var shit := Control.new()
			shit.name = "DisguiseStrip%d" % strip_n
			# Tooltip 952, format mode 2 (template flags 0x21 -> 0x20):
			# `fmt(name[FUN_004a25b0(+0x63)])` at 0x44d552, the name array
			# filled by 0x42bf20 from lang 296/298/297 (Messages.TRIBE_NAME).
			shit.tooltip_text = strip_tip(strip_n)
			shit.mouse_filter = Control.MOUSE_FILTER_STOP
			var shr := _er(sr)         # the same integer rect the strip draws in
			shit.position = shr.position
			shit.custom_minimum_size = shr.size
			shit.size = shr.size
			shit.gui_input.connect(func(ev: InputEvent) -> void:
				if ev is InputEventMouseButton and ev.pressed \
						and ev.button_index == MOUSE_BUTTON_LEFT:
					disguise_strip_clicked.emit(strip_n))
			_layout.add_child(shit)

	# --- Units row wallpaper, drawn over the shaman area's tail -----------------
	# DECODED: element idx 21 of the panel window, (0,149) 100x64.
	_chrome_r("panel_1", ELEM[21])

	# --- The units row is DECODED, not measured (popTB.exe, 2026-08-02) --------
	#
	# Six gadgets, all 15x36 at y=153, in the panel window's element array at
	# 0x00575668 (stride 0x42; x/y/w/h are plain int16 DESIGN units at +0x19,
	# +0x1b, +0x21, +0x23):
	#
	#   idx 13  x=0   paint 0x00404ae0   tooltip 761  population gauge
	#   idx 14  x=16  paint 0x004047e0   tooltip 762  unit type 2  brave
	#   idx 15  x=32  paint 0x004047e0   tooltip 763  unit type 3  warrior
	#   idx 16  x=48  paint 0x004047e0   tooltip 764  unit type 6  FIREWARRIOR
	#   idx 17  x=64  paint 0x004047e0   tooltip 765  unit type 4  PREACHER
	#   idx 18  x=80  paint 0x004047e0   tooltip 766  unit type 5  SPY
	#
	# THE ROW IS NOT IN SUBTYPE ORDER, and this comment used to name the last
	# three wrongly (preacher / spy / firewarrior) while carrying the correct
	# type bytes beside them — so the cells were drawn with two glyphs swapped.
	# Three independent sources say 2/3/6/4/5, and they are worth listing
	# because any two of them could have been the same mistake twice:
	#   * the element records themselves — the type byte at record +0x38 reads
	#     02 03 06 04 05 across 0x575a04..0x575b0c;
	#   * the game's own tooltip strings, 762-766 in language/lang00.dat:
	#     "Braves:", "Warriors:", "Firewarriors:", "Preachers:", "Spies:",
	#     each ending "{}select one. Ctrl+{}select 5. Shift+{}select all.";
	#   * the hfx glyph series, which ascends in the SAME order —
	#     666 brave, 668 warrior, 670 firewarrior, 672 preacher, 674 spy.
	# Person.gd agrees (RELIGIOUS = 4, SPY = 5, SUPER_WARRIOR = 6), as does the
	# retraction CLAUDE.md already records for the info popup's glyph order,
	# which was the same string-list-order error in another element.
	#
	# so the stride is 16 with the FIRST unit cell at 16, not at 15. Panel.cpp's
	# x = 15, 31, 47, 63, 80 (which this file used) is one unit left on four of
	# the five, and its 80 makes the last stride 17.
	#
	# BOTH paint routines open by calling FUN_00405fc0 @0x405fc0 — the generic
	# panel-button frame — with the same three nine-slice descriptors:
	#     up   0x00575370 = hfx 1005..1013   (drawn normally)
	#     down 0x00575388 = hfx 1014..1022   (while pressed/hovered)
	#     alt  0x005753a0 = hfx  996..1004   (SMALL_PANEL; a gadget flag we
	#                                         never set)
	# FUN_00405fc0 draws NOTHING when the gadget's visible flag (+0x10) is 0,
	# and sets render flag 8 — the fade-table draw — when its enable flag
	# (+0x08) is 0. The unit buttons' per-frame update FUN_00405460 @0x405460
	# sets visible = 1 UNCONDITIONALLY and enable = (count > 0), so an empty
	# unit cell still paints its frame, just faded.
	#
	# That is why this row has read as bare gold: the frames were here, then an
	# earlier pass removed them after profiling |dI/dx| across the curated 4x
	# crops and finding no 16-stride lattice. In the 4x crops the frame is 4 art
	# px at 0.4 scale — 1.6 video px — and does not survive. In the 1080p let's
	# play it does: the units-row edge profile peaks at design x = 45.7, 61.7,
	# 78.0 and 94.0 with nothing between, against a prediction of a right-hand
	# frame edge at cell_right - 4 art px = 45.4, 61.4, 77.4 and 93.4 for cells
	# at 32/48/64/80. Five for five, including the brave's own cell at 29.7
	# (predicted 29.4). Their strength is 8-14 against 27-44 for the two
	# occupied cells, which is the faded draw.
	var cell_up := "panel_button"
	var cell_w: float = ELEM[13].size.x     # 15, element idx 13's own width
	var cell_y: float = ELEM[13].position.y # 153
	var cell_h: float = ELEM[13].size.y     # 36

	# Population gauge (idx 13). It has no per-frame update callback at all, so
	# it is always visible and always enabled: full-strength frame, every level.
	_pop_frame_panel = _chrome(cell_up, 0.0, cell_y, cell_w, cell_h)
	# The bar itself is the gauge paint routine's tail (popTB 0x00404ae0, D3D
	# 0x004a0800), DECODED 2026-10-20 (docs/formats/panel-layout.md, "The
	# population gauge, byte-decoded"): a pressed-button frame without its
	# centre at the element rect inset by (4, 4, 4, 10) SCREEN px, a 2-px
	# inner inset, white headroom with a green fill from the bottom, or solid
	# red at the cap. All of it lives in _PopGauge.
	_pop_gauge = _PopGauge.new()
	_pop_gauge.px = 1.0 / maxf(ui_zoom, 0.01)
	_pop_gauge.foot = 10 * _ck()
	_pop_gauge.small_screen = _sx * 640.0 < 640.0 and _sy * 480.0 < 480.0
	_pop_gauge.frame_box = PanelChrome.nine_slice("panel_button_down",
			PanelChrome.BORDER_ONLY, _k)
	_pop_gauge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_place(_pop_gauge, 0.0, cell_y, cell_w, cell_h)
	_layout.add_child(_pop_gauge)
	_apply_population()
	# The gauge carries a count too, in the same band and the same font: the
	# paint routine sums the player's five unit-type counts (0x404b9a-0x404bd1,
	# five int16s from the player block) and prints that.
	_pop_count = _unit_count_label()
	_place(_pop_count, 0.0, cell_y, cell_w, cell_h)
	_layout.add_child(_pop_count)
	# The gauge is a generic-frame gadget with click callbacks of its own
	# (0x4a1090 left, 0x4a1120 right): hover 996 / held 1014 like a cell, sound
	# 106 on any press, and always enabled (it has no update).
	var gauge_hit := Control.new()
	gauge_hit.name = "GaugeHit"
	gauge_hit.mouse_filter = Control.MOUSE_FILTER_STOP
	gauge_hit.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_place(gauge_hit, 0.0, cell_y, cell_w, cell_h)
	gauge_hit.gui_input.connect(func(ev: InputEvent) -> void:
		var mb := ev as InputEventMouseButton
		if mb == null or not mb.pressed:
			return
		if mb.button_index == MOUSE_BUTTON_LEFT:
			panel_sound.emit(SND_CONFIRM)
			gauge_clicked.emit("all" if mb.shift_pressed else ("five" if mb.ctrl_pressed else "one"))
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			panel_sound.emit(SND_CONFIRM)
			gauge_zoom.emit(mb.shift_pressed))
	_layout.add_child(gauge_hit)
	_pop_state = _track(gauge_hit, _refresh_gauge_frame)
	_pop_boxes = {"rest": _pop_frame_panel.get_theme_stylebox("panel"),
		"held": PanelChrome.nine_slice("panel_button_down", "", _k),
		"hover": PanelChrome.nine_slice("small_panel", "", _k)}

	# Five unit-type cells (idx 14-18): brave, warrior, preacher, spy,
	# firewarrior, 15x36 at x = 16 + 16i, each framed like the gauge.
	#
	# The glyph is CENTRED in the cell and lifted, straight out of the paint
	# routine's tail (0x4049b6-0x4049e6):
	#     x = (left + right)/2 - w/2
	#     y = (top + bottom)/2 - (h + 8)/2
	# with w/h the sprite's own size times the icon scale (screen_w<<16)/640 on
	# BOTH axes — the same rule every other panel icon follows. The 8 is raw
	# screen pixels and is the gap the count digits are drawn into.
	var row_units := ROW_UNITS
	for i in range(row_units.size()):
		var uid: String = row_units[i]
		var cx := 16.0 + 16.0 * float(i)
		var frame := _chrome(cell_up, cx, cell_y, cell_w, cell_h)
		var empty_box: StyleBoxTexture = PanelChrome.nine_slice(
				cell_up, PanelChrome.BORDER_ONLY, _k)
		var ub := Button.new()
		ub.disabled = true
		ub.focus_mode = Control.FOCUS_NONE
		ub.flat = true
		var empty := StyleBoxEmpty.new()
		for st_name in ["normal", "hover", "pressed", "disabled"]:
			ub.add_theme_stylebox_override(st_name, empty)
		_place(ub, cx, cell_y, cell_w, cell_h)
		_layout.add_child(ub)
		var glyph := _sprite("button_unit_%s" % uid, cx, cell_y)
		_centre_in_cell(glyph, cx, cell_y, cell_w, cell_h)
		glyph.visible = false
		# The count, drawn into the 8-px band the glyph was lifted out of. The
		# engine sprintf's it (0x404933; "%d" at 0x577a98, a wider form at
		# 0x577aa4 once the count passes 99) and blits it with a BITMAP font
		# picked from the table at 0x00865168 — index 4 normally, 6 for a
		# three-digit count or a sub-640x480 screen. Two fixed fonts, never
		# scaled with the resolution.
		#
		# data/font0-*.dat is NOT DECODED, so the placement, the size band and
		# the "unscaled" rule here are the engine's and the glyph shapes are
		# Godot's default font. Measured on the 1080p let's play for the size:
		# the digits stand 10 frame px = ~8 render px tall and sit on the cell's
		# inner bottom edge, overlapping the glyph's feet.
		var count := _unit_count_label()
		_place(count, cx, cell_y, cell_w, cell_h)
		_layout.add_child(count)

		# The hit area, LAST so it sits over the frame, the glyph and the
		# digits — the same ordering the portrait needs, and the same outer
		# rect: the engine hit-tests a gadget by its record's own rect.
		#
		# The cell's own subtype travels with the closure rather than being
		# looked up by name, so the row order and the subtype cannot drift
		# apart the way the comment above them did.
		var subtype: int = ROW_SUBTYPES[i]
		var held_box: StyleBoxTexture = PanelChrome.nine_slice("panel_button_down", "", _k)
		var hover_box: StyleBoxTexture = PanelChrome.nine_slice("small_panel", "", _k)
		var cell_hit := Control.new()
		cell_hit.name = "UnitCellHit_%s" % uid
		cell_hit.mouse_filter = Control.MOUSE_FILTER_STOP
		cell_hit.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		_place(cell_hit, cx, cell_y, cell_w, cell_h)
		cell_hit.gui_input.connect(func(ev: InputEvent) -> void:
			if not (ev is InputEventMouseButton and ev.pressed
					and (ev.button_index == MOUSE_BUTTON_LEFT
						or ev.button_index == MOUSE_BUTTON_RIGHT)):
				return
			# `FUN_00405460` sets enable = (count > 0), and `FUN_00405fc0`
			# refuses to act on a disabled gadget: an empty cell is a
			# no-op, not a select-nobody.
			if int(_follower_counts.get(uid, 0)) <= 0:
				return
			panel_sound.emit(SND_CONFIRM)       # on button-down, either button
			if ev.button_index == MOUSE_BUTTON_RIGHT:
				unit_cell_zoom.emit(subtype, (ev as InputEventMouseButton).shift_pressed)
				return
			# The modifier comes off the EVENT, not from polling `Input`.
			# The engine polls its own key-state array at 0x004a0f1a /
			# 0x004a0f4e / 0x004a0f82, and a mouse event's modifier flags are
			# that same instant's state — but they arrive WITH the click, so
			# the widget can be driven by a test or a harness hook without
			# reaching into global input. The portrait still polls; it was
			# written before this had a second caller.
			var mb := ev as InputEventMouseButton
			var mode := "one"
			if mb.shift_pressed:
				mode = "all"
			elif mb.ctrl_pressed:
				mode = "five"
			unit_cell_clicked.emit(subtype, mode))
		_layout.add_child(cell_hit)

		_unit_buttons[uid] = {"btn": ub, "glyph": glyph, "frame": frame,
				"count": count, "full_box": frame.get_theme_stylebox("panel"),
				"empty_box": empty_box, "hit": cell_hit, "subtype": subtype,
				"held_box": held_box, "hover_box": hover_box}
		_unit_buttons[uid]["state"] = _track(cell_hit,
				func() -> void: _refresh_unit_frame(uid))

	# --- Spell charge rate: DECODED (4,190) 92x13, idx 20, paint 0x00402b70 ----
	# Fine vertical stripes, 1 px on / 1 px off in SCREEN pixels, over a
	# near-black track, inside the PRESSED-button frame with its centre id
	# zeroed. Grey for the first 200/256 of the width, mint-green for the rest —
	# a fixed zone, not the fill. The whole decode is written up at
	# CHARGE_BAR_* near the top of this file and in docs/formats/panel-layout.md.
	#
	# The old code here drew a flat grey ColorRect on a near-black track inside
	# the `health` frame, and its comment said the twelve hfx sprites 1603-1614
	# (convert_ui.py's "mana_%02d") "match no retail capture". Both halves were
	# wrong about this element and one half was right about those sprites: the
	# bar IS striped, and nothing in either exe draws those twelve here — the
	# paint routine blits no sprite at all except the frame.
	var cb: Rect2 = Rect2(ELEM[20].position, NATIVE_MANA)
	_chrome("panel_button_down", cb.position.x, cb.position.y, cb.size.x, cb.size.y,
		PanelChrome.BORDER_ONLY)
	_charge_bar = _ChargeBar.new()
	_charge_bar.px = maxf(ui_zoom, 0.01)
	_charge_bar.starved = _charge_starved
	_charge_bar.blink_on = _charge_blink
	_charge_bar.frac = mana
	_place(_charge_bar, cb.position.x, cb.position.y, cb.size.x, cb.size.y)
	_layout.add_child(_charge_bar)

	# --- Tab page background (D3D 0x4a1720 / popTB 0x405a10, DECODED) -----------
	# The page window's rect is (0,204) 100x277 design — it runs past the bottom
	# of the screen. Its paint tiles hfx 712 (panel_2_c) 1:1 from the rect's own
	# top-left, then draws the frame descriptor with NO centre (D3D 0x5caa40:
	# 707 709 708 / 710 . 711 / 559 562 560). See panel-draw.md 4.12.
	var page_r := Rect2(0.0, 204.0, 100.0, 277.0)
	var page_fill := Panel.new()
	page_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var page_tile: StyleBox = PanelChrome.tiling("panel_2_c", _k)
	if page_tile != null:
		page_fill.add_theme_stylebox_override("panel", page_tile)
	var page_px := _er(page_r)
	page_fill.position = page_px.position
	page_fill.size = page_px.size
	_layout.add_child(page_fill)
	_chrome("panel_2", page_r.position.x, page_r.position.y, page_r.size.x,
		page_r.size.y, PanelChrome.BORDER_ONLY)



# Drive the panel from the level's own availability masks. Main calls this
# after the level loads. See docs/formats/level-dat.md for the decode.
#
# `later_spells` / `later_buildings` are the ids the level will REVEAL later —
# what its DISCOVERY things (stone heads, Vaults of Knowledge) grant when a
# shaman prays at them. They draw the engine's fourth slot state: a ghosted
# gold plate with a `?` on it (see SLOT_LATER_GLYPH for the decode).
#
# Deliberately ID STRINGS rather than level records: the panel has never known
# what a `.dat` looks like and this is not the place to start. Whoever calls
# this owns the mapping from the level's `6/2` grant records to panel ids.
#
# All four lists arrive together, in one call, so a level change cannot leave
# half the state stale — the reason this extends set_availability instead of
# adding a second setter beside it.
# Charges the local player HOLDS, by spell name -> [charges, single-shot marks]
# (sim/SpellCharges.gd). A spell held only as charges is drawn on the khaki
# SPELL_BUTTON_TEMPORARY plate with red pips — a stone head's grant.
var _charges := {}
var _spell_tiles := {}       # spell id -> its live tile, for in-place bar updates
# The local player's pending-mana drip `+0x951` and its hold `+0xa05` (Main,
# from sim/Mana.gd, before each set_charges): the spell bar's twinkle reads them.
var drip_pool := 0
var drip_hold := 0
# The tool the player picked on this panel, kept across rebuilds so the tile
# comes back PRESSED: a rebuild frees the pressed button without a toggled
# signal, and the new tile would otherwise show the tool as unselected.
var _selected_id := ""


# Called every game turn the income moves an accumulator (Main), i.e. ~12
# times a second. REBUILDING THE PAGE EACH TIME LOST CLICKS: the tile under the
# pointer was freed between press and release, so a spell could be selected
# only by luck (2026-10-05: "I can't select any spell ... then it worked
# then it didn't"). Only a change in what a tile SHOWS structurally — its
# charge count or its single-shot mark, which also decide granted/khaki —
# rebuilds; the accumulator's fraction is pushed into the live bars, and a
# page that is not on screen is not rebuilt at all.
func set_charges(c: Dictionary) -> void:
	var structural := _charge_structure(c) != _charge_structure(_charges)
	_charges = c
	if _content == null or _current_tab != "spell":
		return
	if structural:
		_show_tab(_current_tab)
		return
	for id in _spell_tiles:
		var t = _spell_tiles[id]
		if t != null and is_instance_valid(t):
			var held: Array = _charges.get(id, [0, 0, 0.0])
			t.set_charge_frac(float(held[2]) if held.size() > 2 else 0.0)
			t.set_charge_state(_tile_state(id))


# What the engine's tile paint reads, from Main's charge row
# [charges, singles, frac, acc, cost, charging, cap, chargeable, sid]. A short
# row (a panel-only test) leaves the tile on its legacy layout.
func _tile_state(id: String) -> Dictionary:
	var h: Array = _charges.get(id, [])
	if h.size() < 9:
		return {}
	return {"sid": int(h[8]), "charges": int(h[0]), "singles": int(h[1]),
		"cap": int(h[6]), "acc": int(h[3]), "cost": int(h[4]),
		"charging": bool(h[5]), "owned": id in _spells_available,
		"chargeable": bool(h[7]), "tribe": 0,
		"drip": drip_pool, "drip_hold": drip_hold}


static func _charge_structure(c: Dictionary) -> Dictionary:
	var out := {}
	for id in c:
		var h: Array = c[id]
		out[id] = [int(h[0]) if h.size() > 0 else 0, int(h[1]) if h.size() > 1 else 0]
	return out


func _held_charges(id: String) -> int:
	var h: Array = _charges.get(id, [0, 0])
	return int(h[0])


func set_availability(spells: Array, buildings: Array,
		later_spells: Array = [], later_buildings: Array = []) -> void:
	# Main pushes this with the charges every turn; a rebuild only when the
	# lists actually change, for the same lost-click reason as set_charges.
	var same := spells == _spells_available and buildings == _buildings_available \
		and later_spells == _spells_later and later_buildings == _buildings_later
	_spells_available = spells
	_buildings_available = buildings
	_spells_later = later_spells
	_buildings_later = later_buildings
	if _content != null and not same:
		_show_tab(_current_tab)


# The engine's mode-4 test for one slot, precedence and all: a discovery's
# grant draws `?` only while the player does not already have it. Owned wins,
# because `FUN_00402ac0 @0x402afd` and `FUN_00401c60 @0x401c88` both ask "do
# you hold this" first and only fall through to the reveal mask on a zero.
static func reveals_later(id: String, available: Array, later: Array) -> bool:
	return id != "" and not (id in available) and (id in later)


# The disguise strip (1..3) under a viewport point, 0 for none - the hover
# callback 0x49d5f0 as a per-frame query, which is how the engine uses it (the
# target is reset every frame by 0x49d040 and re-set by whatever is hovered).
func strip_at(viewport_pos: Vector2) -> int:
	if _layout == null:
		return 0
	for n in range(1, 4):
		var c := _layout.get_node_or_null("DisguiseStrip%d" % n) as Control
		if c == null or not c.is_inside_tree():
			continue
		var local := c.get_global_transform_with_canvas().affine_inverse() * viewport_pos
		if Rect2(Vector2.ZERO, c.size).has_point(local):
			return n
	return 0


# Which enemy tribes are in this level — draws one indicator strip per colour.
# The health bar's white height in SCREEN pixels (FUN_00404310 / D3D 0x4a0050):
# `imul / cdq / idiv` truncates, so the bar rounds DOWN; health above max fills
# the lot; no shaman or max 0 fills nothing.
static func health_fill_px(inner_h_px: int, health: int, max_health: int, has_shaman := true) -> int:
	if not has_shaman or max_health == 0:
		return 0
	if health > max_health:
		return inner_h_px
	return clampi((inner_h_px * health) / max_health, 0, inner_h_px)


var _hp_health := 0
var _hp_max := 0
var _hp_rect := Rect2()
var _hp_bg: ColorRect
var _hp_fill: ColorRect


func set_shaman_health(health: int, max_health: int) -> void:
	_hp_health = health
	_hp_max = max_health
	_apply_health()
	_refresh_portrait_look()


func _apply_health() -> void:
	if _hp_fill == null or not is_instance_valid(_hp_fill):
		return
	var zoom: float = maxf(ui_zoom, 0.01)
	var px := int(round(_hp_rect.size.y * zoom))
	var w := health_fill_px(px, _hp_health, _hp_max)
	var hl := float(w) / zoom
	_hp_fill.position = Vector2(_hp_rect.position.x, _hp_rect.position.y + _hp_rect.size.y - hl)
	_hp_fill.size = Vector2(_hp_rect.size.x, hl)
	_hp_fill.visible = w > 0 and not _portrait_hidden


# FUN_0049d2a0, the opponent-icon paint, on the DRAWN-FRAME counter
# ([0x897981], DrawClock.frames; docs/engine/people.md "What is still open",
# DECODED and built):
#   * a tribe that is out of the game draws NOTHING on frames with bit 1 set
#     (2 on / 2 off);
#   * otherwise the LIT nine-slice while the tribe's grief timer runs (40 turns
#     after any of its people dies) on frames with bit 4 set - the icon
#     alternates normal / lit every 4 drawn frames.
static func strip_lit(grief: bool, frame: int) -> bool:
	return grief and (frame & 4) != 0


static func strip_hidden(beaten: bool, frame: int) -> bool:
	return beaten and (frame & 2) != 0


var _strips: Dictionary = {}


# `grief` / `beaten`: tribe name ("red"...) -> bool. Cheap: touches a strip only
# when its state changed.
func update_strips(grief: Dictionary, beaten: Dictionary, frame: int) -> void:
	for name in _strips:
		var st: Dictionary = _strips[name]
		var hidden := strip_hidden(bool(beaten.get(name, false)), frame)
		var lit := strip_lit(bool(grief.get(name, false)), frame)
		var code := (2 if hidden else 0) | (1 if lit else 0)
		if code == int(st["state"]):
			continue
		st["state"] = code
		var pn: Panel = st["panel"]
		pn.visible = not hidden
		var sb: StyleBox = st["lit"] if lit and st["lit"] != null else st["norm"]
		if sb != null:
			pn.add_theme_stylebox_override("panel", sb)


func strip_state(name: String) -> int:
	return int(_strips.get(name, {}).get("state", -1))


func set_enemy_tribes(tribes: Array) -> void:
	_enemy_tribes = tribes
	if _layout != null:
		_rebuild()


# The screen centre (viewport pixels) of the spell page's tile for `id`, for
# the Discovery's glyph flight (FUN_0044be00 finds the tile by the spell a page
# slot shows). Zero when the tile is not on the page — the engine's glyph then
# flies to the screen's top-left corner, and so does ours.
# A panel element's centre in screen pixels — the shaman-death swirl's source
# and destination are element rects (FUN_0044bc10 reduces both to centres).
func element_centre(idx: int) -> Vector2:
	if not ELEM.has(idx):
		return Vector2.ZERO
	var r: Rect2 = ELEM[idx]
	return get_global_transform_with_canvas() * _r(r.position.x, r.position.y,
		r.size.x, r.size.y).get_center()


func spell_tile_centre(id: String) -> Vector2:
	if _content == null:
		return Vector2.ZERO
	var stack: Array = [_content]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		for c in n.get_children():
			stack.append(c)
		var sid = n.get("spell_id") if n is Control else null
		if sid is String and sid == id and n != _content:
			var xf := (n as Control).get_global_transform_with_canvas()
			return xf * ((n as Control).size * 0.5)
	return Vector2.ZERO


# The centre (viewport pixels) of the buildings page's tile for a building
# SUBTYPE - FUN_0044bc10(typerec[+0x0e]), the building flight's destination
# (discovery_swirl.md §7.1). The page is a fixed 2-wide grid, so this is
# geometry, valid whether or not that tab is the one showing.
func building_tile_centre(subtype: int) -> Vector2:
	var key: String = String(LevelHeaderRef.BUILDING_BY_ID.get(subtype, ""))
	for i in range(BUILDINGS.size()):
		if String(BUILDINGS[i][0]) == key:
			var r := _r(BUILD_ORIGIN.x + BUILD_STRIDE.x * float(i % 2),
				BUILD_ORIGIN.y + BUILD_STRIDE.y * float(i / 2), BUILD_SLOT.x, BUILD_SLOT.y)
			return get_global_transform_with_canvas() * r.get_center()
	return Vector2.ZERO


# The panel's right edge in viewport pixels — where the 3D view begins.
func screen_right_edge() -> float:
	var xf := get_global_transform_with_canvas()
	return (xf * Vector2(size.x, 0.0)).x


# Switch tab programmatically — the verification harness uses this to
# screenshot each page (Main's --tab argument).
# SET_SPECIAL_NO_BLDG_PANEL (AI command 1188): the local player's
# `+0x93d & 0x200000`, read by `0x0049a190`. The Buildings tab's click
# (`0x0044bfd8`: tab id `+0x5b == 3`) is refused while it is set AND the local
# player's brave count `+0xa2b` is 0. `local_braves` answers that count.
var no_bldg_panel := false
var local_braves: Callable = Callable()


func build_tab_allowed() -> bool:
	if not no_bldg_panel:
		return true
	return local_braves.is_valid() and int(local_braves.call()) != 0


func show_tab(tab: String) -> void:
	var tab_index := {"build": 0, "spell": 1, "people": 2}
	if not tab_index.has(tab):
		return
	if _tab_buttons.size() == 3:
		_tab_buttons[int(tab_index[tab])].button_pressed = true
	_show_tab(tab)


func _show_tab(tab: String) -> void:
	_current_tab = tab
	_spell_tiles.clear()
	# The outgoing tiles leave the ButtonGroup NOW, not when queue_free gets to
	# them. A cast spends a charge, the charge push rebuilds this page in the
	# SAME call (Main._pay_cast -> _push_availability), and the new tile comes
	# back pressed from _selected_id; Main then disarms, and clear_selection's
	# `get_pressed_button()` found the OLD, still-pressed, about-to-die tile
	# and released that one. The live tile stayed pressed for as long as the
	# page lived — drawn lit (pale plate, white glyph, and the charge bar, which
	# the engine hides on a lit tile, gone) until the next charge rebuilt it.
	# Feedback, 2026-10-21: Blast "goes pale ... I can't see the mana bar ... once
	# the charge is back then I can see it"; the same for Lightning.
	for b in _group.get_buttons():
		b.button_group = null
	for c in _content.get_children():
		c.queue_free()
	# The followers cells die with the page. Left in the map, every census
	# after a tab switch wrote into freed nodes (288 script errors in one
	# session, feedback, 2026-10-22, after opening the huts page).
	_people_cells.clear()
	# The glyph is NOT the selection's witness: FUN_00405b10 @0x405bb0 draws
	# sprite `+0x4f + (hovered +0x18 || held +0x1c)`, so the light "down"
	# glyph shows only under the pointer, and the open tab keeps the dark one
	# on its front frame — as all six of the retail 1.02 captures show. This used
	# to give the selected tab the down glyph permanently.
	for i in range(_tab_glyphs.size()):
		_tab_glyph_state(i, _tab_buttons.size() == 3 and _tab_buttons[i] != null
			and is_instance_valid(_tab_buttons[i]) and _tab_buttons[i].is_hovered()
			and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT))
	match tab:
		"build":
			_fill_buildings()
		"spell":
			_fill_spells()
		"people":
			_fill_followers()


const SpellTileScene = preload("res://ui/SpellTile.tscn")
const TAB_GLYPHS := ["tab_buildings", "tab_spells", "tab_units"]
const TAB_GLYPHS_LIT := ["tab_down_buildings", "tab_down_spells", "tab_down_units"]


# Which glyph a tab shows: the lit one only while the pointer is on it.
static func tab_glyph(i: int, hovered: bool) -> String:
	return String((TAB_GLYPHS_LIT if hovered else TAB_GLYPHS)[i])


func _tab_glyph_state(i: int, hovered: bool) -> void:
	if i < 0 or i >= _tab_glyphs.size() or _tab_glyphs[i] == null \
			or not is_instance_valid(_tab_glyphs[i]):
		return
	var tex: ImageTexture = PanelChrome.texture(tab_glyph(i, hovered))
	if tex != null:
		_tab_glyphs[i].texture = tex
		_tab_glyphs[i].set_meta("glyph", tab_glyph(i, hovered))


# Place a tile at a native-space rect inside the tab content area. Coordinates
# arrive in PANEL space (Panel.cpp's numbers); the content control sits at
# y=204, so the y is shifted here rather than at every call site.
# Put an already-sized icon where the engine puts a panel-button glyph: centred
# in the cell horizontally, and centred vertically about a box 8 SCREEN pixels
# taller than the icon, so it rides 4 px high and leaves the count digits room
# underneath. Transcribed from the unit-button paint's tail, 0x4049b6-0x4049e6:
#     x = (left + right)/2 - w/2
#     y = (top + bottom)/2 - (h + 8)/2
# The 8 is not scaled — the engine's own fonts are picked per resolution class
# rather than stretched, so the gap is a fixed pixel band.
const UNIT_COUNT_PX := 10        # the engine's font 4/6 line height, DECODED

# The engine's own BITMAP DIGITS, decoded 2026-08-03.
#
# `data/f00t<n>-0.dat` is a plain PSFB bank (see tools/convert_ui.py for the
# decode and for the pointer table at 0x00865168 that names the index). The
# unit-count paint chooses it at 0x004048e4-0x00404912:
#
#     idx = (count < 100 and screen_h >= 480) ? 4 : 6
#
# — index 6 being the CONDENSED cut, which is how three digits fit in the same
# 15-unit cell. Neither font is ever scaled: the engine picks a size class
# instead, so these blit at 1:1 screen pixels like every other piece of panel
# art. Placement is the paint routine's too (0x00404a12-0x00404a5d): the string
# is centred in the cell (`x = x1 + (x2 - textw - x1)/2`) with its TOP ten
# pixels above the cell's bottom edge, i.e. sitting on that edge, inside the
# 8-px band the cell's glyph was lifted out of.
#
# This replaces Godot's default font, which is what drew every number on the
# panel until today.
# A tab gadget: painted on its +0x19/+0x1b rect, hit on +0x1d/+0x1f's
# (`hit_dy` pixels higher, the same size). Above the map holder in the tree, as
# the tabs are after the minimap in the hover walk.
class _TabButton extends Button:
	var hit_dy := 0.0

	func _has_point(point: Vector2) -> bool:
		return Rect2(0.0, hit_dy, size.x, size.y).has_point(point)


class _Digits extends Control:
	# Preloaded here rather than reached through the outer script: an inner class
	# has its own constant scope.
	const Chrome = preload("res://ui/PanelChrome.gd")
	# The engine's font-index rule, evaluated per string.
	var text := "":
		set(t):
			if t == text:
				return
			text = t
			_pick_font()
			queue_redraw()
	var px := 1.0                 # local units per art pixel (1/ui_zoom)
	var small_screen := false     # W < 640 or H < 480: the engine's other index-6 case
	# The Commandee toggle's font: every count paint adds `local` (0/1) to the
	# 4-or-6 index (0x404909 units row, 0x404bf8 gauge), so 5/7 — the cyan
	# digits — mark counts restricted to the camera's 12-cell disc.
	var local := false:
		set(v):
			if v == local:
				return
			local = v
			_pick_font()
			queue_redraw()
	var _font: Dictionary = {}

	func _pick_font() -> void:
		_font = Chrome.bitmap_font(font_index())

	# The index the paint selects — selected whether or not the count draws
	# (a zero count still runs the select; spell-cursors.md).
	func font_index() -> int:
		var wide := small_screen or text.length() > 2
		return (6 if wide else 4) + (1 if local else 0)

	func _text_width() -> float:
		var w := 0.0
		var rects: Dictionary = _font.get("rects", {})
		for i in range(text.length()):
			var r: Variant = rects.get(text.unicode_at(i) - 32)
			if r != null:
				w += float(r[2])
		return w * px

	func _draw() -> void:
		if _font.is_empty():
			_pick_font()
		var tex: Texture2D = _font.get("texture")
		if tex == null or text.is_empty():
			return
		var rects: Dictionary = _font.get("rects", {})
		var h := float(_font.get("line_height", 10))
		# x centred, y flush with the bottom edge — the engine's `ESI - 0xa`.
		var x := floorf((size.x - _text_width()) * 0.5)
		var y := floorf(size.y - h * px)
		for i in range(text.length()):
			var r: Variant = rects.get(text.unicode_at(i) - 32)
			if r == null:
				continue
			var src := Rect2(float(r[0]), float(r[1]), float(r[2]), float(r[3]))
			draw_texture_rect_region(tex,
				Rect2(x, y, src.size.x * px, src.size.y * px), src)
			x += src.size.x * px


# THE GADGET STATE (panel-draw.md 1.7): runtime +0x0c is HOVERED, +0x18 / +0x1c
# are the LEFT / RIGHT button HELD counters. A hold is cancelled when the
# pointer leaves the gadget (0x44b3a0). `st` is {"hover": bool, "held": bits}
# and `on_change` runs after every change.
func _track(hit: Control, on_change: Callable) -> Dictionary:
	var st := {"hover": false, "held": 0}
	hit.mouse_entered.connect(func() -> void:
		st["hover"] = true
		on_change.call())
	hit.mouse_exited.connect(func() -> void:
		st["hover"] = false
		st["held"] = 0
		on_change.call())
	hit.gui_input.connect(func(ev: InputEvent) -> void:
		var mb := ev as InputEventMouseButton
		if mb == null:
			return
		var bit := 0
		if mb.button_index == MOUSE_BUTTON_LEFT:
			bit = 1
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			bit = 2
		if bit == 0:
			return
		if mb.pressed:
			st["hover"] = true
		st["held"] = (int(st["held"]) | bit) if mb.pressed else (int(st["held"]) & ~bit)
		on_change.call())
	return st


# The generic three-state frame painter's choice (FUN_00405fc0): held ? B :
# hovered ? C : A. A disabled gadget has no hover and no hold.
static func gadget_frame_state(st: Dictionary, enabled := true) -> String:
	if not enabled:
		return "rest"
	if int(st.get("held", 0)) != 0:
		return "held"
	return "hover" if bool(st.get("hover", false)) else "rest"


# Verification hook (`--panel-gadget NAME:STATE[,NAME:STATE]`, STATE hover or
# held): force a gadget into a state a screenshot harness cannot reach with a
# pointer. NAME is a hit control (UnitCellHit_brave, GaugeHit, PortraitHit,
# PeopleCellHit_r_c), a spell/building id (blast, hut), `tab_N`, or `globe`.
func debug_gadget(spec: String) -> void:
	for _i in range(12):
		await get_tree().process_frame
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	for part in spec.split(",", false):
		var kv := part.split(":")
		if kv.size() != 2:
			continue
		var held: bool = kv[1] == "held"
		var n: Node = find_child(kv[0], true, false)
		if n == null:
			for c in _content.get_children():
				if c is Button and String(c.get("spell_id")) == kv[0]:
					n = c
		if kv[0].begins_with("tab_"):
			n = _tab_buttons[int(kv[0].substr(4))]
		if kv[0] == "globe":
			n = _globe_btn
		if n == null:
			print("PANEL_GADGET unknown %s" % kv[0])
			continue
		if n is Button and n.has_method("plate_state"):
			n.debug_hover = true
			if held:
				n._gui_input(press)
			n._restyle()
			n.queue_redraw()
		elif n is Button:
			if kv[0] == "globe":
				_set_globe_hot(true)
				_globe_held = held
				_refresh_globe_glyph()
			else:
				if held:
					n.button_down.emit()
		elif n is Control:
			(n as Control).mouse_entered.emit()
			if held:
				(n as Control).gui_input.emit(press)
		print("PANEL_GADGET %s -> %s" % [kv[0], kv[1]])


# The count string the engine sprintf's (`"%02d"`, D3D 0x5cd2c8; a third digit
# past 99): zero-padded, so a count of 4 reads "04".
# The count font: 6 (else 4) when `n >= 100 or W < 640 or H < 480`
# (0x4a0619, 0x4a08f8, 0x4a032c, 0x4a0ca2; panel-draw.md 1.3) — EITHER axis.
static func count_font_small(screen_w: float, screen_h: float) -> bool:
	return screen_w < DESIGN_W or screen_h < DESIGN_H


# Screen px per font px for the count digits: 1 under "engine" (the engine's
# 1:1 blit), else the largest INTEGER not above min(w/640, h/480) — integer so
# the bitmap font stays crisp, min so a wide window does not outgrow its band.
static func count_k(vw: float, vh: float, mode: String) -> int:
	if mode != "scaled":
		return 1
	return maxi(1, floori(minf(vw / DESIGN_W, vh / DESIGN_H)))


# The live panel's count scale (count_k for this window). The 8-px band a
# count sits in under a glyph, and the gauge's 10-px foot, grow by it too, so
# scaled digits never overlap the art (the engine's own bands are 1:1 px).
func _ck() -> int:
	var zoom := maxf(ui_zoom, 0.01)
	return count_k(_sx * zoom * DESIGN_W, _sy * zoom * DESIGN_H, count_scale_mode)


static func count_text(n: int) -> String:
	return "%02d" % n


func _unit_count_label() -> _Digits:
	var count := _Digits.new()
	count.mouse_filter = Control.MOUSE_FILTER_IGNORE
	count.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	count.px = float(_ck()) / maxf(ui_zoom, 0.01)
	count.small_screen = count_font_small(_sx * maxf(ui_zoom, 0.01) * DESIGN_W,
		_sy * maxf(ui_zoom, 0.01) * DESIGN_H)
	count.local = _commandee_on
	count.visible = false
	return count


func _centre_in_cell(icon: Control, x: float, y: float, w: float, h: float) -> void:
	var cell := _r(x, y, w, h)
	var sz := icon.size
	icon.position = Vector2(
		floorf(cell.position.x + (cell.size.x - sz.x) * 0.5),
		floorf(cell.position.y + (cell.size.y - sz.y - 8.0 * _ck()) * 0.5))


func _place_tile(tile: Control, x: float, y: float, w: float, h: float) -> void:
	var rect := _r(x, y - TAB_CONTENT_Y, w, h)
	# Minimum FIRST: a Control caches its combined minimum, and outside the tree
	# a later custom_minimum_size does not invalidate it, so `size` is clamped to
	# whatever the cache last held (the scene's old 46x46 made 31x43 spell cells
	# draw 46 wide — test_spell_tile_rects).
	tile.custom_minimum_size = rect.size
	tile.position = rect.position
	tile.size = rect.size

# THE PEOPLE TAB (window 4) — DECODED 2026-10-20 from the window's gadget array
# (popTB 0x00576eb8, 36 elements, stride 0x42; docs/formats/panel-layout.md,
# "People (followers) tab - THE GADGET ARRAY"). ROWS are statuses, COLUMNS are
# unit types: the columns sit under the units-row buttons above, which is why
# the page has no headers.
#
#     rows   y = 204 + {6, 47, 88, 129, 190, 231}    Selected Idle Housed Busy Boats Balloons
#     cols   x = 16*col, 15x34                        all, brave, warrior, firewarrior, preacher, spy
#
# Every cell is a framed button (the units row's frame) with a flat gold status
# icon (hfx 1084-1087, or the boat 655 / balloon 1088) in columns 1-5 and a
# glyph + pressed twin in column 0, placed exactly like a units-row glyph, with
# the count in the 8-px band beneath. Rows 4/5 exist only once the tribe owns a
# boat / balloon; a column ghosts (34%) while the tribe has none of that type.
# The numbers come from sim/Census.gd via set_census; the page is built once and
# the census is PUSHED into these widgets (a per-turn rebuild loses clicks).
#
# Clicks: every cell emits through `people_cell_clicked` / `people_cell_zoom`;
# Main hands them to sim/PeopleSelect.gd (DECODED, panel-layout.md "Clicks").
const PEOPLE_ROW_Y := [210.0, 251.0, 292.0, 333.0, 394.0, 435.0]
const PEOPLE_GLYPH := [639, 641, 643, 645, 653, 647]      # column 0, +1 pressed
const PEOPLE_FLAT := [1084, 1085, 1086, 1087, 655, 1088]  # columns 1-5
const PEOPLE_COL_W := 15.0
const PEOPLE_CELL_H := 34.0

signal people_cell_clicked(row: int, subtype: int, mode: String)
signal people_cell_zoom(row: int, subtype: int, shift: bool)

var _people_cells := {}        # Vector2i(row, col) -> {frame, glyph, count, hit, ...}
var _people_hover := Vector2i(-1, -1)
var _people_pressed := Vector2i(-1, -1)
var _census: Dictionary = {}
static var _lang_strings: Array = []


# lang00.dat string `id`, with the mouse-button glyph escapes spelled out.
# Tooltip 952 for strip n (1..3, = +0x37 = +0x63): the k-th non-local tribe's
# NAME (0x42bf20: tribe 1 lang 296 Dakini, 2 lang 298 Chumara, 3 lang 297
# Matak — both exes; the playtester's installed lang00.dat is the v1.6 community file,
# which swaps 297/298, so that capture says "Chumara" on green).
static func strip_tip(n: int) -> String:
	var t := SpyRef.strip_tribe(n)
	if t == 0xff:
		return ""
	return lang_text(952).replace("%s", lang_text(int(MessagesRef.TRIBE_NAME.get(t, 296))))


# The units-row cell tooltips, lang 762..766 in ROW_UNITS order (element
# records idx 14..18), and the total cell's 761 in format mode 3:
# `sprintf(fmt, [0x5cae98] - 1, [0x5cae94] - 1)` (0x44d58f..0x44d5cd), i.e.
# (cur - 1, max - 1) of the gauge's last paint — the weighted population and
# one less than the limit; each 0 when not positive.
static func unit_cell_tip(index: int) -> String:
	return lang_text(762 + index) if index >= 0 and index < ROW_UNITS.size() else ""


static func total_cell_tip(cur: int, limit: int) -> String:
	return fmt2(lang_text(761), cur - 1 if cur > 0 else 0, limit - 1 if limit > 0 else 0)


static func fmt2(f: String, a: int, b: int) -> String:
	var i := f.find("%d")
	if i < 0:
		return f
	f = f.substr(0, i) + str(a) + f.substr(i + 2)
	var j := f.find("%d")
	if j < 0:
		return f
	return f.substr(0, j) + str(b) + f.substr(j + 2)


# A hover-only box over an element rect: carries the element's tooltip and
# nothing else (clicks fall through).
func _tip_hit(nm: String, r: Rect2, text: String) -> Control:
	var c := Control.new()
	c.name = nm
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var rr := _r(r.position.x, r.position.y, r.size.x, r.size.y)
	c.position = rr.position
	c.size = rr.size
	c.tooltip_text = text
	_layout.add_child(c)
	return c


# The panel's help tip under a viewport point: the TOPMOST visible control
# whose rect holds it and that carries text. Main hands it to the engine's own
# tooltip bar (ui/MessageLayer.gd, FUN_0044a2f0), so panel tips get the game's
# font, its inline mouse glyphs ('{' left button, '|' right, '}' a gap — font
# glyphs 0x7b..0x7d, no code expands them), its wrap and its one-second delay;
# Godot's own tooltips are switched off in project.godot.
func tip_at(viewport_pos: Vector2) -> String:
	var c := tip_node_at(viewport_pos)
	return c.tooltip_text if c != null else ""


# The help bar's hover delay restarts when the GADGET under the pointer
# changes, not its text (panel-draw.md 7.2, row 21): two elements with the
# same tip (the three tribe gems) each wait their own second.
# 0 when no element carries a tip.
func tip_key_at(viewport_pos: Vector2) -> int:
	var c := tip_node_at(viewport_pos)
	return c.get_instance_id() if c != null else 0


func tip_node_at(viewport_pos: Vector2) -> Control:
	if _layout == null or not visible:
		return null
	var best: Control = null
	var stack: Array = [_layout]
	var order: Array = []
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is CanvasItem and not (n as CanvasItem).visible:
			continue                      # a hidden node hides its subtree
		order.append(n)
		var kids := n.get_children()
		for i in range(kids.size() - 1, -1, -1):
			stack.append(kids[i])
	# `order` is a pre-order walk, i.e. draw order: the last hit is on top.
	for n in order:
		var c := n as Control
		if c == null or c == _layout or c.tooltip_text == "":
			continue
		var local := c.get_global_transform_with_canvas().affine_inverse() * viewport_pos
		if Rect2(Vector2.ZERO, c.size).has_point(local):
			best = c
	return best


static func lang_text(id: int) -> String:
	if _lang_strings.is_empty():
		var doc: Variant = JSON.parse_string(
				FileAccess.get_file_as_string("res://gamedata/lang00.json"))
		if doc is Dictionary:
			_lang_strings = (doc as Dictionary).get("strings", [])
	if id < 0 or id >= _lang_strings.size():
		return ""
	# RAW: '{' '|' '}' are font glyphs (the mouse icons), drawn by the tip bar.
	return String(_lang_strings[id])


func _fill_followers() -> void:
	_people_cells.clear()
	var up: StyleBoxTexture = PanelChrome.nine_slice("panel_button", "", _k)
	var down: StyleBoxTexture = PanelChrome.nine_slice("panel_button_down", "", _k)
	var hov: StyleBoxTexture = PanelChrome.nine_slice("small_panel", "", _k)
	var empty: StyleBoxTexture = PanelChrome.nine_slice("panel_button",
			PanelChrome.BORDER_ONLY, _k)
	for row in range(6):
		for col in range(6):
			var key := Vector2i(row, col)
			var x := 16.0 * float(col)
			var y: float = PEOPLE_ROW_Y[row]
			var frame := Panel.new()
			frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_place_tile(frame, x, y, PEOPLE_COL_W, PEOPLE_CELL_H)
			_content.add_child(frame)
			var glyph := TextureRect.new()
			glyph.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			glyph.stretch_mode = TextureRect.STRETCH_SCALE
			glyph.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
			glyph.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_content.add_child(glyph)
			var count := _unit_count_label()
			_place_tile(count, x, y, PEOPLE_COL_W, PEOPLE_CELL_H)
			_content.add_child(count)
			var hit := Control.new()
			hit.name = "PeopleCellHit_%d_%d" % [row, col]
			hit.mouse_filter = Control.MOUSE_FILTER_STOP
			hit.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			_place_tile(hit, x, y, PEOPLE_COL_W, PEOPLE_CELL_H)
			var subtype: int = PeopleCensus.COL_SUBTYPE[col]
			hit.gui_input.connect(_on_people_cell_input.bind(row, subtype, key))
			hit.mouse_entered.connect(func() -> void:
				_people_hover = key
				_refresh_people_cell(key))
			hit.mouse_exited.connect(func() -> void:
				if _people_hover == key:
					_people_hover = Vector2i(-1, -1)
				if _people_pressed == key:
					_people_pressed = Vector2i(-1, -1)
				_refresh_people_cell(key))
			_content.add_child(hit)
			_people_cells[key] = {"frame": frame, "glyph": glyph, "count": count,
				"hit": hit, "up": up, "down": down, "hover": hov, "empty": empty,
				"subtype": subtype, "on": col == 0}
	_apply_people()


func _on_people_cell_input(ev: InputEvent, row: int, subtype: int, key: Vector2i) -> void:
	if not (ev is InputEventMouseButton):
		return
	var mb := ev as InputEventMouseButton
	var cell: Dictionary = _people_cells.get(key, {})
	if cell.is_empty() or not bool(cell.get("on", true)):
		return                           # a disabled gadget refuses (FUN_00405fc0)
	if (mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_RIGHT) \
			and mb.pressed:
		panel_sound.emit(SND_CONFIRM)           # any enabled press, either button
	if mb.button_index == MOUSE_BUTTON_RIGHT:
		if mb.pressed:
			_people_pressed = key
		else:
			_people_pressed = Vector2i(-1, -1)
		_refresh_people_cell(key)
	if mb.button_index == MOUSE_BUTTON_LEFT:
		if mb.pressed:
			_people_pressed = key
			_refresh_people_cell(key)
			var mode := "one"
			if mb.shift_pressed:
				mode = "all"
			elif mb.ctrl_pressed:
				mode = "five"
			people_cell_clicked.emit(row, subtype, mode)
		else:
			_people_pressed = Vector2i(-1, -1)
			_refresh_people_cell(key)
	elif mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
		people_cell_zoom.emit(row, subtype, mb.shift_pressed)


# Push a census (sim/Census.gd `to_dict`) into the live page.
func set_census(d: Dictionary) -> void:
	if d == _census:
		return
	_census = d
	_apply_people()


func _apply_people() -> void:
	for key in _people_cells:
		_refresh_people_cell(key)


func _refresh_people_cell(key: Vector2i) -> void:
	var cell: Dictionary = _people_cells.get(key, {})
	if cell.is_empty() or not is_instance_valid(cell.get("frame")):
		return
	var row: int = key.x
	var col: int = key.y
	var counts: Array = _census.get("counts", [])
	var en: Array = _census.get("enabled", [])
	var rows: Array = _census.get("rows", [true, true, true, true, false, false])
	var vis: bool = bool(rows[row]) if row < rows.size() else true
	var n := 0
	var on := col == 0
	if row < counts.size():
		n = int((counts[row] as Array)[col])
		on = bool((en[row] as Array)[col])
	var frame: Panel = cell["frame"]
	var glyph: TextureRect = cell["glyph"]
	var count: _Digits = cell["count"]
	var hit: Control = cell["hit"]
	cell["on"] = on and vis
	frame.visible = vis
	glyph.visible = vis
	count.visible = vis and n > 0
	hit.mouse_filter = Control.MOUSE_FILTER_STOP if (vis and on) \
			else Control.MOUSE_FILTER_IGNORE
	hit.tooltip_text = lang_text(777 + 6 * row + col) if (vis and on) else ""
	# Frame: held 1014, else hovered 996, else rest 1005; the column-0 glyph
	# lights only while a button is HELD (panel-draw.md 5.3).
	var lit := on and key == _people_pressed
	var hovered := on and key == _people_hover
	var box: StyleBoxTexture = cell["empty"]
	if on:
		box = cell["down"] if lit else (cell["hover"] if hovered else cell["up"])
	frame.set_meta("frame_state", "held" if lit else ("hover" if hovered else "rest"))
	if box != null:
		frame.add_theme_stylebox_override("panel", box)
	frame.modulate = Color(1, 1, 1, 1.0 if on else EMPTY_CELL_FADE)
	glyph.modulate = Color(1, 1, 1, 1.0 if on else EMPTY_CELL_FADE)
	count.text = count_text(n)
	# Column 0 wears its own glyph (+1 while hovered or pressed); the rest the
	# flat status icon of the row.
	var id: int = PEOPLE_FLAT[row]
	if col == 0:
		id = PEOPLE_GLYPH[row] + (1 if lit else 0)
	var tex: ImageTexture = PanelChrome.texture("people_%d" % id)
	glyph.texture = tex
	if tex != null:
		# Placement is the units row's: size * screen_w/640, centred in the
		# cell horizontally and about a box 8 screen px taller than the icon.
		var cellr := _r(16.0 * float(col), PEOPLE_ROW_Y[row] - TAB_CONTENT_Y,
				PEOPLE_COL_W, PEOPLE_CELL_H)
		var sz := Vector2(tex.get_width(), tex.get_height()) * _ik()
		glyph.size = sz
		glyph.custom_minimum_size = sz
		glyph.position = Vector2(
			floorf(cellr.position.x + (cellr.size.x - sz.x) * 0.5),
			floorf(cellr.position.y + (cellr.size.y - sz.y - 8.0 * _ck()) * 0.5))


# A unit silhouette centred in a native-space cell on the people page.
func _unit_glyph(id: String, x: float, y: float, w: float, h: float) -> TextureRect:
	var t := TextureRect.new()
	var tex: ImageTexture = PanelChrome.texture("button_unit_%s" % id)
	if tex != null:
		t.texture = tex
	t.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	t.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	t.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_place_tile(t, x, y, w, h)
	_content.add_child(t)
	return t


# Live counts by unit id, pushed by Main.
func set_follower_counts(counts: Dictionary) -> void:
	if counts == _follower_counts:
		return                     # pushed every turn now; values only
	_follower_counts = counts
	_apply_follower_counts()


# The five unit cells all exist at every moment of every level — the engine's
# per-frame update FUN_00405460 @0x405460 sets each gadget's visible flag to 1
# unconditionally and its ENABLE flag to (count > 0), and then blanks the sprite
# id when the count is zero. So an empty cell keeps its frame and loses its
# glyph, rather than disappearing.
#
# A disabled gadget is drawn with render flag 8 (`OR [0x009735dc], 8` at
# 0x40484e for the unit cells, 0x404b76 for the gauge, and generically in
# FUN_00405fc0 @0x40600f whenever a gadget's enable flag `+0x08` is 0).
#
# WHAT FLAG 8 IS — DECODED end to end, popTB.exe, 2026-08-03. There is no fade
# LEVEL: flag 8 is Bullfrog's `Lb_SPRITE_TRANSPAR4`, a two-index palette blend.
#
#   FUN_00405fc0 @0x405fc0  sets bit 3 of the draw flags `DAT_009735dc`
#   FUN_00406140 @0x406140  nine-slice, one piece per FUN_0050edd0 call
#   FUN_0050edd0 @0x50edd0  (*vtable[0x38])(x, y, sprite);  vtable @0x0056eac8
#   0x00514b20              snapshots the state — `DAT_00973624 = DAT_009735dc`
#                           (0x514b4d) and `DAT_0097362c = DAT_00973610`
#                           (0x514b5e) — then calls the RLE blit
#   FUN_00566760 @0x566760  three inner loops, chosen by those flags:
#                             & 0x08 -> *dst = T[(src << 8) | *dst]
#                             & 0x10 -> *dst = T[(*dst << 8) | src]
#                             else   -> *dst = src
#
# T is `DAT_00973610`, and it is the 65,536-byte buffer at `DAT_0095caf8` that
# FUN_0044ff20 @0x450014 fills from `data/ghost0-<theme>.dat` (FUN_004066e0
# @0x4067ad restores it there after the one effect that borrows the pointer).
# That table is already decoded in tools/popdata.generate_ghost_table:
#
#     ghost[a][b] = nearest_palette((34*pal[a] + 66*pal[b]) / 100)
#
# so flag 8 draws the sprite at **34% over the background**, and flag 0x10 is
# the same table transposed, i.e. 66%. Re-verified here against the shipped
# files: 34 is the only mix percentage with ZERO collision inconsistencies on
# themes 0, c and 5 (33 gives 9/7/10, 35 gives 12/3/4, 50 gives ~3500).
#
# DECODED, and it matches what was MEASURED on the 1080p let's play: an empty
# cell keeps the panel WALLPAPER MOTIF right through its interior (occupied
# cells show flat gold — centre piece 1013 — with the brave standing on it), so
# the empty cell gets an outline and no fill here. Its edges profile at 8-14
# against 27-44 for the two occupied cells, and its interior reads luma
# 112.3-113.5 against 115.6 in the wallpaper gap beside it.
#
# One residual, RECORDED not tuned away: at 1080p our ghosted cell edges profile
# at 17-23 |dI/dx| (they were 20-26 at the fitted 0.4) against 8-14 measured on
# the let's play. So we are still roughly 1.7x too strong. Two candidates, both
# unverified: the engine blends in PALETTE space and snaps to the nearest entry,
# which loses contrast that a linear alpha blend keeps; and the capture is
# YouTube-compressed, which flattens 4-px features. Do not close the gap by
# moving this number — it is the decoded one.
#
# (The earlier note here pointed at a fade level on the stack at [ESP+0x34] of
# 0x00514b20. That address is vtable slot +0x3c, 0x00514bb0 — a DIFFERENT
# primitive that stencils a constant palette index through a sprite's shape, and
# nothing on a panel path calls it. 0x00514b20 itself takes three arguments and
# has no stack fade level at all.)
# The D3D build draws flag 8 as a plain 85/255 alpha (MenuStyle.D3D_GHOST_ALPHA,
# oracle sprite_blend_d3d), so the palette-space candidate above is the
# software build's, not the one the 1080p capture shows.
const EMPTY_CELL_FADE := MenuStyle.D3D_GHOST_ALPHA

func _apply_follower_counts() -> void:
	if _pop_count != null and is_instance_valid(_pop_count):
		var total := 0
		for k in _follower_counts:
			total += int(_follower_counts[k])
		_pop_count.text = count_text(total)
		_pop_count.visible = total > 0
	for uid in _unit_buttons:
		var e: Dictionary = _unit_buttons[uid]
		var n: int = int(_follower_counts.get(uid, 0))
		var glyph: TextureRect = e["glyph"]
		glyph.visible = n > 0
		_refresh_unit_frame(uid)
		var count: _Digits = e["count"]
		if count != null and is_instance_valid(count):
			count.visible = n > 0
			count.text = count_text(n)
		var btn: Button = e["btn"]
		btn.tooltip_text = ""
		# The tooltip belongs on the thing the mouse actually meets, and its
		# wording is the game's own (lang00 762-766) rather than a paraphrase:
		# it is where a player reads the one/five/all grammar.
		var hit = e.get("hit")
		if hit != null and is_instance_valid(hit):
			# The cell's update (D3D FUN_004a1170) sets the tip word +0x57 only
			# when the type's head count is above zero (unit_cell_state).
			(hit as Control).tooltip_text = unit_cell_tip(ROW_UNITS.find(uid)) \
				if bool(unit_cell_state(n, 0, false)[2]) else ""


# THE UNITS-ROW CELL'S PER-FRAME UPDATE, D3D FUN_004a1170 (popTB 0x405460),
# DECODED: n = word player[+0xa27 + 2 * subtype], the tribe's head count of the
# cell's type (gadget +0x63). Visible and enabled are set, then enabled is
# cleared for n <= 0; the tooltip word +0x57 = the cell's own (+0x5f) when
# n > 0, else 0, so an empty cell raises no tip. Subtype 7 under player
# [+0x93f] & 8 hides the cell outright (no shipped row uses subtype 7).
# Returns [enabled, visible, has_tip]. Oracle unit_cell_update.
static func unit_cell_state(n: int, subtype: int, omni: bool) -> Array:
	if subtype == 7 and omni:
		return [false, false, n > 0]
	return [n > 0, true, n > 0]


# A units-row cell's frame (generic painter, panel-draw.md 1.5): rest 1005,
# HELD 1014, HOVERED 996; an empty (disabled) cell is the ghosted outline and
# takes no hover or hold.
var _pop_frame_panel: Panel
var _pop_state := {}
var _pop_boxes := {}


func _refresh_gauge_frame() -> void:
	if _pop_frame_panel == null or not is_instance_valid(_pop_frame_panel):
		return
	var which := gadget_frame_state(_pop_state)
	var box: StyleBox = _pop_boxes.get(which)
	if box == null:
		box = _pop_boxes.get("rest")
	if box != null:
		_pop_frame_panel.add_theme_stylebox_override("panel", box)
	_pop_frame_panel.set_meta("frame_state", which)


func _refresh_unit_frame(uid: String) -> void:
	var e: Dictionary = _unit_buttons.get(uid, {})
	if e.is_empty():
		return
	var frame: Panel = e["frame"]
	if frame == null or not is_instance_valid(frame):
		return
	var n: int = int(_follower_counts.get(uid, 0))
	var box: StyleBox = e["empty_box"]
	if n > 0:
		box = e["full_box"]
		var which := gadget_frame_state(e.get("state", {}))
		if which == "held" and e["held_box"] != null:
			box = e["held_box"]
		elif which == "hover" and e["hover_box"] != null:
			box = e["hover_box"]
	if box != null:
		frame.add_theme_stylebox_override("panel", box)
	frame.set_meta("frame_state", gadget_frame_state(e.get("state", {}), n > 0))
	frame.modulate = Color(1, 1, 1, 1) if n > 0 else Color(1, 1, 1, EMPTY_CELL_FADE)


# The building page: a fixed 2-wide grid where each building owns a slot, so a
# building you lack leaves a HOLE rather than the list closing up. That is how
# the original reads, and it is why the roster order above is the slot order.
#
# Geometry MEASURED from retail footage (docs/formats/panel-layout.md):
# 45x48 tiles at x = 3 + 47*col, y = 211 + 52*row, 2 cols x 5 rows, the last
# cell empty. The cell map matches lang00.dat's tooltip order exactly.
func _fill_buildings() -> void:
	# Ten cells, nine of them owned by a building — index = row*2 + col, the
	# same mapping the tiles below use. The empty grid is laid first and under
	# everything, and a cell whose building this level will REVEAL later gets
	# the `?` glyph on its ghosted plate (see SLOT_LATER_GLYPH).
	for i in range(10):
		var slot_id: String = String(BUILDINGS[i][0]) if i < BUILDINGS.size() else ""
		var mark: String = BUILD_LATER_GLYPH if reveals_later(
				slot_id, _buildings_available, _buildings_later) else ""
		_slot_frame(_content, BUILD_SLOT_FRAME,
			_r(BUILD_ORIGIN.x + BUILD_STRIDE.x * float(i % 2),
				BUILD_ORIGIN.y + BUILD_STRIDE.y * float(i / 2) - TAB_CONTENT_Y,
				BUILD_SLOT.x, BUILD_SLOT.y), "", mark, false)   # opaque `?`
	for i in range(BUILDINGS.size()):
		var b: Array = BUILDINGS[i]
		var id: String = b[0]
		var granted: bool = id in _buildings_available
		var unlocked: bool = granted and id in BUILDINGS_IMPLEMENTED
		var tile: Button = SpellTileScene.instantiate()
		tile.art_scale = _ik()
		tile.plate_base = BUILD_SLOT_FRAME
		_place_tile(tile, BUILD_ORIGIN.x + BUILD_STRIDE.x * float(i % 2),
			BUILD_ORIGIN.y + BUILD_STRIDE.y * float(i / 2),
			BUILD_SLOT.x, BUILD_SLOT.y)
		tile.button_group = _group
		tile.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS   # type 1: fires on press
		tile.press_sound.connect(func(): panel_sound.emit(SND_SELECT_BLDG))
		tile.charge_toggle.connect(func(_sid: String, shift: bool, _ctrl: bool):
			if unlocked:
				building_zoom.emit(id, shift))
		if id == _selected_id:
			tile.set_pressed_no_signal(true)
		tile.toggled.connect(func(on: bool):
			if on:
				_selected_id = id
				mode_selected.emit(id)
			elif _group.get_pressed_button() == null:
				_selected_id = ""
				mode_selected.emit("none"))
		var later: bool = reveals_later(id, _buildings_available, _buildings_later)
		tile.ready.connect(func():
			# Buildings carry no charge sockets and no charge bar — they cost
			# wood, not mana, so the spell chrome does not apply. An ungranted
			# slot draws bare, same as the spell page.
			tile.setup(id, String(b[1]), 0, 0, false, granted, unlocked,
				String(b[2]), false, 0.0)
			# The `?` cell keeps the engine's own words for it (lang00 900).
			if later:
				tile.tooltip_text = BUILD_LATER_TIP)
		_content.add_child(tile)


# The spell page, per the retail measurements in docs/formats/panel-layout.md:
#
# - A SPECIAL TOP ROW of two 31x43 tiles centred at x=17 and x=49, y=211 —
#   NOT three grid cells. This hosts the campaign's stone-head single-shot
#   specials; AoD was seen in the left slot, Volcano in the right (the exact
#   assignment rule is UNRESOLVED — best fit, one mission disagrees).
# - The FIXED 3x5 GRID below it: 31x43 tiles at x = 1+32*col, y = 255+44*row.
#   Bottom row is [guest, Blast, Convert]: the bottom-left cell is the
#   per-level GUEST SPELL slot (Bloodlust's skull in m16, Armageddon's scales
#   in m18). The ids ARE decoded (18 Armageddon, 20 Bloodlust, 21 Teleport;
#   see the slot-order block near line 900: slot 0 is DAT_0059a008). The
#   campaign's level init empties it (FUN_00496f40(0)), and then the discovery
#   tally and the taking of a discovery set it to a class-2 spell (D3D
#   0x42cc82, 0x4fb114) — which is the guest icon footage shows in m16/m18
#   (GUEST_SPELLS, set_guest; formats/panel-layout.md).
# --- The SECOND SPELL PAGE (Ascension edition only; OURS) ---------------------
#
# A stop-gap until the Ascension panel exists (sim/CustomSpells.gd has the
# registry and the charge model). `spell_pages_enabled` is false in the Faithful
# edition, and then _fill_spells draws not one extra node: the panel is the
# original's, pixel for pixel. When true, the spell page carries a small
# page-turn tile in the free strip RIGHT of the special pair (design x 83..98,
# y 212..255 — the pair ends at x=81, nothing of the original lives there), and
# page 2 shows the 17 empty sockets with one tile per registered custom spell.
const PAGE_TURN_RECT := Rect2(83.0, 212.0, 15.0, 43.0)
signal spell_page_changed(page: int)
var spell_pages_enabled := false
var _spell_page := 0                    # 0 = the original's page, 1 = custom
var _custom_rows := {}                  # id -> [charges, cap, frac] (Main's push)
var _custom_tiles := {}                 # id -> live tile, for in-place bar updates


func set_spell_pages_enabled(on: bool) -> void:
	if on == spell_pages_enabled:
		return
	spell_pages_enabled = on
	if not on:
		_spell_page = 0
	if _content != null and _current_tab == "spell":
		_show_tab("spell")


func spell_page() -> int:
	return _spell_page


func set_spell_page(page: int) -> void:
	var p := clampi(page, 0, 1) if spell_pages_enabled else 0
	if p == _spell_page:
		return
	_spell_page = p
	spell_page_changed.emit(p)
	if _content != null and _current_tab == "spell":
		_show_tab("spell")


func toggle_spell_page() -> void:
	if spell_pages_enabled:
		set_spell_page(1 - _spell_page)


# Main pushes every custom spell's [charges, cap, frac] each game turn. Only a
# change in the charge COUNTS rebuilds (and only while page 2 is showing); the
# recharge bar is pushed into the live tiles. Same lost-click rule as
# set_charges.
func set_custom_charges(rows: Dictionary) -> void:
	var structural := false
	for id in rows:
		var old: Array = _custom_rows.get(id, [-1, -1, 0.0])
		if int(old[0]) != int(rows[id][0]) or int(old[1]) != int(rows[id][1]):
			structural = true
	structural = structural or rows.size() != _custom_rows.size()
	_custom_rows = rows
	if _content == null or _current_tab != "spell" or _spell_page != 1:
		return
	if structural:
		_show_tab("spell")
		return
	for id in _custom_tiles:
		var t = _custom_tiles[id]
		if t != null and is_instance_valid(t) and _custom_rows.has(id):
			t.set_charge_state(_custom_state(_custom_rows[id]))


# Cell rect (design px) of page slot `i`: 0,1 are the top pair, 2.. the grid.
static func custom_slot_rect(i: int) -> Rect2:
	if i < SPELL_TOP.size():
		return spell_top_cell(i)
	var g := i - SPELL_TOP.size()
	return spell_cell(g % SPELL_GRID_COLS, g / SPELL_GRID_COLS)


func _add_page_turn() -> void:
	var tile: Button = SpellTileScene.instantiate()
	tile.art_scale = _ik()
	tile.toggle_mode = false
	tile.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS
	tile.press_sound.connect(func(): panel_sound.emit(SND_PAGETURN))
	_place_tile(tile, PAGE_TURN_RECT.position.x, PAGE_TURN_RECT.position.y,
		PAGE_TURN_RECT.size.x, PAGE_TURN_RECT.size.y)
	var to_custom := _spell_page == 0
	tile.pressed.connect(func(): toggle_spell_page())
	tile.ready.connect(func():
		tile.setup("__page", "Spells, page %d of 2  ( ] / [ )" % (2 if to_custom else 1),
			0, 0, false, true, true, "", false, 0.0)
		# A small arrow centred on the card: 5x9 art pixels at the panel's
		# icon scale, not stretched over the whole tile.
		var arrow: Image = CustomSpells.arrow_icon(to_custom)
		var k := maxi(1, int(round(_ik())))
		arrow.resize(arrow.get_width() * k, arrow.get_height() * k, Image.INTERPOLATE_NEAREST)
		tile.set_icon_texture(ImageTexture.create_from_image(arrow), true))
	_content.add_child(tile)


func _fill_custom_spells() -> void:
	_custom_tiles.clear()
	for e in spell_slots(""):
		var sr: Rect2 = e[0]
		_slot_frame(_content, SLOT_FRAME,
			_r(sr.position.x, sr.position.y - TAB_CONTENT_Y, sr.size.x, sr.size.y),
			"", "", true)
	var entries := CustomSpells.entries()
	var slots := CustomSpells.slot_order(entries)
	for ent in entries:
		var id := String(ent["id"])
		if not slots.has(id):
			continue
		var row: Array = _custom_rows.get(id, [0, int(ent["cap"]), 0.0])
		var r := custom_slot_rect(int(slots[id]))
		var tile: Button = SpellTileScene.instantiate()
		tile.art_scale = _ik()
		tile.button_group = _group
		tile.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS
		tile.press_sound.connect(func(): panel_sound.emit(SND_SPELL_CLICK))
		if id == _selected_id:
			tile.set_pressed_no_signal(true)
		_custom_tiles[id] = tile
		tile.toggled.connect(func(on: bool):
			if on:
				_selected_id = id
				mode_selected.emit(id)
			elif _group.get_pressed_button() == null:
				_selected_id = ""
				mode_selected.emit("none"))
		tile.mouse_entered.connect(func(): spell_hovered.emit(id))
		tile.mouse_exited.connect(func(): spell_hovered.emit(""))
		_place_tile(tile, r.position.x, r.position.y, r.size.x, r.size.y)
		var tip := String(ent["name"])
		if int(ent["cost"]) > 0:
			tip += "\nMana %s   Charges %d" % [_comma(int(ent["cost"])), int(ent["cap"])]
		if String(ent["desc"]) != "":
			tip += "\n" + String(ent["desc"])
		tile.ready.connect(func():
			tile.setup(id, tip, int(row[1]), int(row[0]), false, true, true,
				"", true, float(row[2]))
			var gl := _custom_glyphs(ent)
			tile.set_custom_glyphs(gl[0], gl[1], gl[2])
			tile.set_charge_state(_custom_state(row)))
		_content.add_child(tile)


# A page-2 tile is painted by the ENGINE's tile code (SpellTile._draw: round
# socket sprites, the pressed-frame recharge bar, plate states). The model's
# [charges, cap, frac] becomes the same state dict the original tiles get; the
# bar's `acc / cost` is frac over 1000 and the spell is always chargeable.
static func _custom_state(row: Array) -> Dictionary:
	return {"sid": -1, "charges": int(row[0]), "singles": 0, "cap": int(row[1]),
		"acc": int(clampf(float(row[2]), 0.0, 1.0) * 1000.0), "cost": 1000,
		"charging": int(row[0]) < int(row[1]), "owned": true,
		"chargeable": true, "tribe": 0}


# [rest, dim, lit] glyph textures for a custom spell (the placeholder if the art
# file is missing).
static func _custom_glyphs(ent: Dictionary) -> Array:
	var path := String(ent["icon"])
	var img: Image = null
	if path != "" and FileAccess.file_exists(path):
		img = Image.load_from_file(path)
	if img == null:
		img = CustomSpells.placeholder_icon(String(ent["id"]))
	img.convert(Image.FORMAT_RGBA8)
	var out: Array = []
	for st in range(3):
		out.append(ImageTexture.create_from_image(CustomSpells.glyph_variant(img, st)))
	return out


func _fill_spells() -> void:
	if spell_pages_enabled and _spell_page == 1:
		_fill_custom_spells()
		_add_page_turn()
		return
	_fill_spells_original()
	if spell_pages_enabled:
		_add_page_turn()


func _fill_spells_original() -> void:
	# THE EMPTY GRID, drawn first and under everything. Every slot position gets
	# a border-only frame whether or not a spell lives there, which is what makes
	# the original's spell page read as a lattice of faint seams instead of plain
	# wallpaper. MEASURED, not guessed: on a 2.25x reference capture un-stretched
	# to the 640x480 design space, the column gradient of the tab area peaks at
	# x=32 and x=64 and the row gradient at y=255/299/343/387/431 — exactly
	# x = 1+32c (31 wide) and y = 255+44r (43 tall) — while the top row's peaks
	# sit at x=16/48/80, i.e. the two 31-wide specials at x=17 and x=49.
	#
	# Every cell is laid out through spell_slots(), which pairs each rect with
	# the spell that owns it, so a slot the level will REVEAL later can carry
	# the `?` glyph on its ghosted plate (see SLOT_LATER_GLYPH).
	var guest := guest_entry()
	for e in spell_slots(String(guest[0]) if not guest.is_empty() else ""):
		var sr: Rect2 = e[0]
		var mark: String = SLOT_LATER_GLYPH if reveals_later(
				String(e[1]), _spells_available, _spells_later) \
				and _held_charges(String(e[1])) == 0 else ""
		_slot_frame(_content, SLOT_FRAME,
			_r(sr.position.x, sr.position.y - TAB_CONTENT_Y, sr.size.x, sr.size.y),
			"", mark, true)   # spells re-raise flag 8 over the glyph: ghosted

	# Special pair: single-shot specials, red charge dots, centred.
	for i in range(SPELL_TOP.size()):
		var special := _spell_tile(SPELL_TOP[i], true, false)
		var sr := spell_top_cell(i)
		_place_tile(special, sr.position.x, sr.position.y, sr.size.x, sr.size.y)
		_content.add_child(special)

	# The fixed grid: 12 roster spells in rows 0-3, then Blast and Convert in
	# the bottom row's columns 1-2. Column 0 of that row is the guest cell.
	for i in range(SPELL_GRID.size()):
		var tile := _spell_tile(SPELL_GRID[i], false, false)
		var gr := spell_cell(i % SPELL_GRID_COLS, i / SPELL_GRID_COLS)
		_place_tile(tile, gr.position.x, gr.position.y, gr.size.x, gr.size.y)
		_content.add_child(tile)
	# The guest cell: the guest spell's tile while a charge is held (its `?`,
	# when a discovery will grant it, is the frame pass above).
	if not guest.is_empty() and _held_charges(String(guest[0])) > 0:
		var gt := _spell_tile(guest, true, false)
		var gc := spell_cell(0, SPELL_GRID_ROWS - 1)
		_place_tile(gt, gc.position.x, gc.position.y, gc.size.x, gc.size.y)
		_content.add_child(gt)
	for i in range(SPELL_BOTTOM.size()):
		var bt := _spell_tile(SPELL_BOTTOM[i], false, false)
		var br := spell_cell(i + 1, SPELL_GRID_ROWS - 1)
		_place_tile(bt, br.position.x, br.position.y, br.size.x, br.size.y)
		_content.add_child(bt)


# `single_shot` draws RED charge dots — the original's mark for charges that
# cannot be recharged with mana (lang00 868-887). The specials row is always
# single-shot; grid spells can be too when a stone head grants them, but the
# sim does not track that yet.
func _spell_tile(s: Array, single_shot: bool, charge_bar: bool) -> Button:
	var id: String = s[0]
	var held: Array = _charges.get(id, [0, 0, 0.0])
	var owned: bool = id in _spells_available
	var granted: bool = owned or int(held[0]) > 0
	var temporary: bool = not owned and int(held[0]) > 0
	var unlocked: bool = granted and spell_implemented(id)
	var tile: Button = SpellTileScene.instantiate()
	tile.art_scale = _ik()
	tile.button_group = _group
	tile.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS   # type 1: fires on press
	tile.press_sound.connect(func(): panel_sound.emit(SND_SPELL_CLICK))
	if id == _selected_id and unlocked:
		tile.set_pressed_no_signal(true)
	_spell_tiles[id] = tile
	tile.toggled.connect(func(on: bool):
		if on:
			_selected_id = id
			mode_selected.emit(id)
		elif _group.get_pressed_button() == null:
			_selected_id = ""
			mode_selected.emit("none"))
	if unlocked:
		tile.mouse_entered.connect(func(): spell_hovered.emit(id))
		tile.mouse_exited.connect(func(): spell_hovered.emit(""))
	# setup() touches @onready children, so it has to wait for the tile to
	# enter the tree — instantiate() alone does not run _ready().
	# Castable spells show the blue charge bar under the glyph — mission 8's
	# Blast and Convert both carry one, so it is not reserved for the pair rows.
	var later: bool = reveals_later(id, _spells_available, _spells_later) and not granted
	# Real charges now (sim/SpellCharges.gd): the pips are what you hold and the
	# bar is the accumulator's way to the next one. Without charge data (a
	# panel-only test) an owned tile shows full, as it always did.
	var shown: int = int(held[0]) if _charges.has(id) else (int(s[3]) if unlocked else 0)
	var red: bool = single_shot or int(held[1]) > 0
	var frac: float = float(held[2]) if held.size() > 2 else (1.0 if unlocked else 0.0)
	tile.charge_toggle.connect(func(sid: String, shift: bool, ctrl: bool):
		charge_toggle_requested.emit(sid, shift, ctrl))
	tile.ready.connect(func():
		tile.setup(id, _spell_tooltip(s), maxi(int(s[3]), int(held[0])),
			shown, red, granted, unlocked,
			_spell_icon(id), charge_bar or unlocked, frac, temporary)
		tile.set_charge_state(_tile_state(id))
		# The `?` cell keeps the engine's own words for it (lang00 834).
		if later:
			tile.tooltip_text = SLOT_LATER_TIP)
	return tile


# The spell page's own glyph for a spell id.
#
# These are hfx0-0's, not POINT0-0's. Both exist and they are different art:
# POINT0-0's are gold line drawings used for cursors and the discovery popup,
# hfx's are the 28x25 plates engraved into the panel tile.
#
# THERE ARE THREE PARALLEL 18-ENTRY SERIES, and they are COLOUR STATES, not
# different spell sets. Rendering 354-407 as a contact sheet shows it at a
# glance, and the 29-wide Volcano lands at 369, 387 and 405 — exactly +15 into
# each series, which pins the stride at 18 and the bases at 354/372/390:
#
#     354-371  DARK PURPLE   mean rgb (95,61,60) for Armageddon
#     372-389  GOLD          (194,150,41)
#     390-407  WHITE         (249,223,140)
#
# THE PANEL'S RESTING GLYPH IS THE PURPLE SERIES. Measured on the mission-1
# capture: the Blast tile's glyph (darkest quartile) is rgb(75,39,40), which is
# 30 away from 355 `button_shot_spell_blast` (87,56,62), 174 from 373
# `button_spell_blast` (202,150,62) and 320 from 391. We drew 373 and it read
# as a tan flame against the original's purple one.
#
# HFX_Defs.h's names mislead here: `BUTTON_SHOT_SPELL_*` does NOT mean
# single-shot, it is simply the first (resting) colour state, and
# `BUTTON_SPELL_*` is the highlighted one. The engine steps between them with
# `sprite = base + 18*state` — the `iVar5 * 0x12` term in popTB's button
# drawer (FUN_004018a0 @0x4019xx), whose `iVar5` is 1 when the gadget's hover
# or press field is set. Only the resting state is wired up here.
#
# Magical Shield is the one gap: HFX_Defs.h's 18 spells do not include it
# (they are Armageddon, Blast, Lightning, Tornado, Swarm, Invisibility,
# Hypnotise, Firestorm, Ghost Army, Erode, Swamp, Landbridge, Angel of Death,
# Earthquake, Flatten, Volcano, Convert, Teleport), so it keeps the POINT0-0
# fist here. RESOLVED 2026-10-05: the spell table names it (hfx 408/409/410),
# and the engine-mode tile (SpellTile, FUN_0049daf0) draws from that table.
#
# CORRECTION (same decode): the GOLD series is not "highlighted". D3DPopTB's
# tile paint draws gold for a disabled tile or a spell switched off with no
# charge held (the "engraved" look), and WHITE (390..) while hovered/pressed.
# Exported by hfx id (tools/convert_ui.py names 354-413 `spell_tile_<id>`,
# because the spell table selects them by id); HFX_Defs.h's name beside each.
const SPELL_GLYPH := {
	"aod": "spell_tile_366",  # button_shot_spell_angel_of_death
	"armageddon": "spell_tile_354",  # button_shot_spell_armageddon
	"volcano": "spell_tile_369",  # button_shot_spell_volcano
	"quake": "spell_tile_367",  # button_shot_spell_earthquake
	"erode": "spell_tile_363",  # button_shot_spell_erode
	"firestorm": "spell_tile_361",  # button_shot_spell_firestorm
	"tornado": "spell_tile_357",  # button_shot_spell_tornado
	"swamp": "spell_tile_364",  # button_shot_spell_swamp
	"flatten": "spell_tile_368",  # button_shot_spell_flatten
	"landbridge": "spell_tile_365",  # button_shot_spell_landbridge
	"lightning": "spell_tile_356",  # button_shot_spell_lightning
	"hypno": "spell_tile_360",  # button_shot_spell_hypnotise
	"swarm": "spell_tile_358",  # button_shot_spell_swarm
	"invis": "spell_tile_359",  # button_shot_spell_invisibillity
	"blast": "spell_tile_355",  # button_shot_spell_blast
	"convert": "spell_tile_370",  # button_shot_spell_convert
}


func _spell_icon(id: String) -> String:
	if id in SPELL_NO_ICON:
		return ""
	return String(SPELL_GLYPH.get(id, "spell_" + id))


# Cost and incantation come straight from the wiki table; saying "cost not
# documented" is better than printing a number nobody checked.
func _spell_tooltip(s: Array) -> String:
	var txt: String = s[1]
	var cost: int = int(s[2])
	if cost > 0:
		txt += "\nMana %s" % _comma(cost)
		if int(s[3]) > 0:
			txt += "   Charges %d" % int(s[3])
	else:
		txt += "\nCost not documented"
	if String(s[4]) != "":
		txt += "\n\"%s\"" % String(s[4])
	return txt


func _comma(n: int) -> String:
	var s := str(n)
	var out := ""
	for i in range(s.length()):
		if i > 0 and (s.length() - i) % 3 == 0:
			out += ","
		out += s[i]
	return out


# Maps a tool id to its editable icon filename in gamedata/ui_icons/.
func _icon_file_for(id: String) -> String:
	for b in BUILDINGS:
		if b[0] == id:
			return String(b[2])
	for defs in [SPELL_TOP, SPELL_GRID, SPELL_BOTTOM]:
		for t in defs:
			if t[0] == id:
				return _spell_icon(id)
	return id


func _gold_button(b: Button, enabled: bool) -> void:
	var normal := StyleBoxFlat.new()
	normal.bg_color = gold_light if enabled else gold.darkened(0.10)
	normal.border_color = GOLD_DARK
	normal.set_border_width_all(2)
	normal.set_corner_radius_all(3)
	var pressed := normal.duplicate()
	pressed.bg_color = Color(0.99, 0.88, 0.55)
	pressed.border_color = Color(0.25, 0.14, 0.02)
	pressed.set_border_width_all(3)
	var hover := normal.duplicate()
	hover.bg_color = gold_light.lightened(0.12)
	b.add_theme_stylebox_override("normal", normal)
	b.add_theme_stylebox_override("pressed", pressed)
	b.add_theme_stylebox_override("hover", hover)
	b.add_theme_stylebox_override("disabled", normal)
	b.add_theme_color_override("font_color", GLYPH)
	b.add_theme_color_override("font_pressed_color", GLYPH)
	b.add_theme_color_override("font_disabled_color", GLYPH.lightened(0.35))


# Click (or drag) the minimap to fly the camera there, like the original.
#
# 0x0046a2a0: the click is an OFFSET FROM THE MAP CENTRE, rotated by the camera
# bearing and added to the camera's current cell — not an absolute position on a
# fixed world picture. Which follows from the map being camera-centred: the cell
# under the centre is already where you are, so only the offset carries
# information. Outside the disc the engine ignores the click entirely.
# THE MINIMAP GADGET (type 2, panel-draw.md 1.8 / 4.1). Left press only starts
# a counter (+0x18 = 1). Released within 5 frames: the callback fires ONCE, on
# release. Held longer: it fires EVERY frame from frame 6 and nothing on
# release. The callback (0x46a2a0) is RELATIVE: the pointer's offset from the
# map centre moves the camera, then the pointer is WARPED BACK to the centre, so
# a held button drags the view by each frame's mouse motion. Dragging off the
# map zeroes the counter. Right button: the shared cancel-action-mode routine
# (0x418890), not World View.
signal map_cancel
const MAP_HOLD_FRAMES := 6
var _map_held := 0              # frames the left button has been down on the map


func _on_map_input(ev: InputEvent) -> void:
	var mb := ev as InputEventMouseButton
	if mb == null:
		return
	if mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
		map_cancel.emit()
		return
	if mb.button_index != MOUSE_BUTTON_LEFT:
		return
	if mb.pressed:
		_map_held = 1
	else:
		var was := _map_held
		_map_held = 0
		if was > 0 and was < MAP_HOLD_FRAMES:
			map_fire(mb.position)


# One call of the map callback with the pointer at `local` (the map holder's own
# coordinates). The disc test gates the move, the sound and the warp alike
# (D3D FUN_00451150: `jg 0x451321` skips command 0x4d, the warp 0x49d010 and
# the sound 0x48a050; oracle map_click). Returns true when it acted.
func map_fire(local: Vector2) -> bool:
	if _minimap == null or not is_instance_valid(_minimap):
		return false
	var holder := _minimap.get_parent() as Control
	var sz: Vector2 = holder.size
	var d: Vector2 = local - sz * 0.5          # offset from the map centre
	if not map_hit(local, sz):
		return false
	# Screen offset -> map offset -> world fraction, the exact inverse of what
	# MAP_SHADER draws: un-rotate, then divide by the rect (0x0042bff0 puts the
	# whole coordinate byte across W pixels, so dividing by the rect's own size
	# is its `* W >> 8` read backwards) and by the 1.2 magnification, which is
	# what MAP_CLICK_SCALE is. Draw and click therefore compose to 0.996 — a
	# click lands on the cell drawn under the cursor.
	#
	# One departure, deliberate. The engine's literal expression scales its cos
	# terms by 128/W and its sin terms by 128/H, which is a rotation only when
	# W == H; at the engine's own 4:3 rect those differ by 2% and it never
	# mattered, but this panel scales x and y independently (see the file
	# header), so at 16:9 the literal formula would shear the click away from the
	# cell it points at. Taking the true inverse of the draw is what the engine
	# is plainly trying to do and achieves at its own aspect.
	var m := map_offset(d, _view_bearing) * MAP_CLICK_SCALE
	var uv := _focus_uv() + m / sz            # relative to the CURRENT focus
	var yaw := fposmod(uv.x, 1.0) * TAU
	var pitch := (1.0 - uv.y) * PI - PI * 0.5
	# Emitted UNCLAMPED: the flat world can focus any row (its y wraps), and
	# Main clamps for the sphere, whose poles are the reason the clamp existed.
	map_clicked.emit(yaw, pitch)
	panel_sound.emit(SND_GUI_CLICK)
	# 0x49d010(x + W/2, y + H/2 + 1): the pointer goes back to the map centre.
	if is_inside_tree() and DisplayServer.window_is_focused():
		Input.warp_mouse(holder.get_global_transform_with_canvas()
			* Vector2(int(sz.x) >> 1, (int(sz.y) >> 1) + 1))
	return true


# The held-button half of the gadget, once per drawn frame.
func _map_hold_tick() -> void:
	if _map_held <= 0 or _minimap == null or not is_instance_valid(_minimap):
		return
	var holder := _minimap.get_parent() as Control
	var local := holder.get_local_mouse_position()
	if not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) \
			or not Rect2(Vector2.ZERO, holder.size).has_point(local):
		_map_held = 0                   # released elsewhere / dragged off: cancelled
		return
	_map_held += 1
	if _map_held >= MAP_HOLD_FRAMES:
		map_fire(local)


# A screen-space offset from the map centre, expressed in the map's own axes
# (+x = east, +y = DOWN the image, i.e. decreasing grid y). The map is drawn
# rotated so the camera's heading is up (0x0042b770 rotates the quad by the
# negated bearing), so reading a screen offset back out means rotating it by
# +bearing.
#
# This is the same rotation the shader applies, and it is `wedge_apex_dir` in
# disguise: map_offset(Vector2(0, -1), b) == wedge_apex_dir(b), so straight up
# on the minimap is exactly the grid direction the camera faces. That identity
# is what ties this to the camera-derived test in test_minimap_wedge_heading —
# the rotation is certified by the same measurement that certified the arrow,
# rather than restating a formula.
static func map_offset(screen_delta: Vector2, bearing: float) -> Vector2:
	var s := sin(bearing)
	var c := cos(bearing)
	return Vector2(screen_delta.x * c - screen_delta.y * s,
			screen_delta.x * s + screen_delta.y * c)


# THE DISC TEST of FUN_00451150 (popTB 0x0046a2a0), in the gadget's own pixels:
# dx = mx - x - (W/2 - 2), dy = my - y - (H/2 - 2), hit when dx*dx + dy*dy
# <= r*r with r = min(W/2, H/2) - 2 (`sar 1` halves). The disc's centre sits 2 px
# up and left of the point the click offset is measured from (x + W/2,
# y + ceil(H/2)) — the engine's own arithmetic, kept. Oracle map_click.
static func map_hit(local: Vector2, sz: Vector2) -> bool:
	var hw := int(sz.x) >> 1
	var hh := int(sz.y) >> 1
	var r := mini(hw, hh) - int(MAP_HIT_INSET)
	var dx := int(floor(local.x)) - (hw - int(MAP_HIT_INSET))
	var dy := int(floor(local.y)) - (hh - int(MAP_HIT_INSET))
	return dx * dx + dy * dy <= r * r


# The clickable disc's radius, `min(W, H) / 2 - 2` (map_hit has the test).
static func map_hit_radius(sz: Vector2) -> float:
	return maxf(0.0, minf(sz.x, sz.y) * 0.5 - MAP_HIT_INSET)


# Where a camera pitch sits on the minimap vertically: 0.0 = top, 1.0 = bottom.
# North (pitch +PI/2) is at the top. The click handler above is this inverted,
# and Main.minimap_row must agree with it or the map reads upside down under a
# correctly-placed wedge.
static func map_v_for_pitch(pitch: float) -> float:
	return 1.0 - ((pitch + PI * 0.5) / PI)


# The camera marker, DECODED from popTB.exe FUN_00493190 @0x00493190 — the
# minimap widget's paint routine, and the thing an earlier pass over this file
# said did not exist. It is the routine that calls the rotate-blit, so it sits
# one layer ABOVE the map buffer and draws straight onto the panel:
#
#     FUN_0045aa50(&x, &y, &W, &H);      // the map rect
#     FUN_0042b770(x, y, W, H);          // rotate-blit the map into it
#     r  = (W >> 4) + 2;
#     cx = x + W / 2;  cy = y + H / 2;
#     FUN_00402800(byte[0x5a17a8 + player * 5]);   // the player's tribe colour
#     FUN_0050f180(cx, cy, r);                     // the ring
#     FUN_0041e4c0(r + 4, 0x800, 0x7ff - ((bearing + 0x200) & 0x7ff), &p1);
#     FUN_0041e4c0(r,     0x800, 0x7ff - ((bearing + 0x250) & 0x7ff), &p2);
#     FUN_0041e4c0(r,     0x800, 0x7ff - ((bearing + 0x1b0) & 0x7ff), &p3);
#     FUN_00402800(byte[0x00884c8c]);              // white
#     FUN_0050f1f0(p1, p2, p3);                    // the arrowhead
#
# So: a ring at the map rect's CENTRE, radius floor(W/16)+2, in the local
# player's tribe colour, with a white arrowhead whose apex is 4 px outside the
# ring along the camera bearing and whose base corners sit ON the ring at
# ±0x50/2048 of a turn = ±14.06°. The playtester's description of the original — "a blue
# circle with a white triangle on the edge that indicates which way the camera
# is pointing" — is this routine, field by field.
#
# Two things the marker being drawn HERE rather than into the map buffer settle:
# it does not rotate with the map (the ring stays put and only the arrow spins),
# and it is hard-coded to the rect centre, which is the same claim the toroidal
# blit makes from the other end. Measured in the 1080p footage at the repo root:
# across 64 gameplay frames spanning ten minutes the ring sits at pixel
# (149.1, 107.1) with a standard deviation of 0.58 and 0.37 px — it never moves —
# and its radius measures 20-21 px against floor(300/16)+2 = 20 predicted.
func _draw_wedge(node: Control) -> void:
	var sz := node.size
	_draw_marker(node, sz * 0.5, marker_radius(sz))


# The engine's `r = (W >> 4) + 2`, in SCREEN pixels off the map rect's width.
static func marker_radius(sz: Vector2) -> float:
	return floorf(sz.x / MARK_R_DIV) + MARK_R_ADD


# WHICH WAY THE ARROWHEAD POINTS, and it is not what this panel drew for months.
#
# The engine's arrow is FIXED RELATIVE TO THE MAP, so on a heading-up map it is a
# NORTH NEEDLE, not a heading arrow. That falls straight out of the arithmetic
# once both halves are written in the same terms. The blit draws a buffer
# direction `u` at screen `Rot(phi)·u` with `phi = 0x7ff - bearing`; the arrow's
# own angle is `phi - 0x200`, and 0x200 is exactly a quarter turn — which is the
# polar helper's axis convention, since it measures from screen-RIGHT and the
# buffer's "up" is a quarter turn back. Substitute and the arrow's screen
# direction is `Rot(phi)·(0,-1)`: the screen direction of the buffer's own up,
# whatever the bearing. And buffer row 0 is the highest grid y (0x0042bff0 writes
# bottom-up), which is north.
#
# That is a surprising enough claim to be worth falsifying, so it was measured
# two ways in the 1080p footage:
#  - the arrow's screen angle is spread right around the circle across 85
#    gameplay frames, so it is NOT pinned to screen-up. A heading arrow on a
#    heading-up map would never leave the top.
#  - between frame pairs, the angle the arrow turns equals the angle the LAND
#    turns: mean discrepancy 1.5°, median 0.9°, over the pairs where the land
#    correlation was confident. The opposite sign would have shown ~189°.
#
# North's screen direction on our map is the inverse of the shader's rotation
# applied to uv (0,-1) — i.e. `wedge_apex_dir(-bearing)`. Ours used
# `wedge_apex_dir(+bearing)`, which was right while the map was static and north
# was always up, and became a direction with no meaning at all once the map
# started rotating underneath it (it swept at twice the bearing).
func marker_apex_dir() -> Vector2:
	return wedge_apex_dir(-_view_bearing)


func _draw_marker(canvas: CanvasItem, p: Vector2, rad: float) -> void:
	# An OUTLINE, not a filled disc — feedback: "the circle isn't filled, only the
	# edge"; the footage agrees (pixels inside the ring sample as sea and land,
	# never as tribe colour); and the primitive is a Bresenham circle, see
	# MARK_RING_W. Three independent witnesses, which is what it took: the first
	# read of the decompile called it a filled circle, because the vtable slot
	# had not been followed down to its rasteriser.
	canvas.draw_arc(p, rad, 0.0, TAU, 32, DISC_COLOUR, MARK_RING_W, true)
	# The arrowhead, from the engine's three polar points. Its base corners sit ON
	# the ring at ±14.06°, NOT on a chord perpendicular to the axis, so the base
	# bows inward — that is the engine's own construction, not an approximation.
	var a := -_view_bearing                  # see marker_apex_dir
	canvas.draw_colored_polygon(PackedVector2Array([
		p + wedge_apex_dir(a) * (rad + MARK_TIP),
		p + wedge_apex_dir(a + MARK_HALF_ANGLE) * rad,
		p + wedge_apex_dir(a - MARK_HALF_ANGLE) * rad,
	]), Color(1, 1, 1, 1))


# The screen-space direction (y down) of a camera bearing on the minimap.
# Bearing 0 is north, which is UP here: the bitmap's row is `127 - grid_y` and
# Main's `north = up.cross(east)` points along INCREASING grid y.
#
# Two callers now, and they want different arguments, which is worth stating
# plainly: `map_offset` uses it as the map's rotation (up the map is the camera's
# heading), while the marker's arrowhead passes the NEGATED bearing, because the
# engine's arrow marks north rather than the heading — see marker_apex_dir.
#
# This drew downward for a few hours on 2026-07-30, and the story is worth
# keeping. The playtester reported the arrow pointing opposite to the view; `north` did
# measurably run along DECREASING grid y, so the arrow was flipped to match.
# That was treating a symptom. The globe itself was MIRRORED — GlobeMesh built
# the sphere with +z east, which renders east on the LEFT — and `north` came
# out backwards *because* of it. With the projection corrected (see
# GlobeMesh.dir_for) north is north again and the arrow points up at bearing 0.
#
# The lesson: a derived quantity measuring backwards is evidence about what
# produced it. test_minimap_wedge_heading now rebuilds Main's frame from
# GlobeMesh's own helpers rather than restating the formulas, so a change to
# the projection cannot leave this out of step again — which is exactly what
# happened here, since the test kept passing while Main's convention moved.
static func wedge_apex_dir(bearing: float) -> Vector2:
	return Vector2(sin(bearing), -cos(bearing))


# How far from its centre the marker can draw, in screen pixels, for a map rect
# of `sz`. The furthest point is the arrowhead's apex; the ring's own line
# straddles its radius, so half a line width counts too.
#
# The marker is drawn at the map's centre now, so this no longer decides where
# to put wrapped copies — it is the measurement test_minimap_centred uses to
# show the marker sits well inside the clickable disc, and therefore inside the
# porthole's aperture, at any bearing and any focus cell.
static func wedge_reach(sz: Vector2) -> float:
	var rad := marker_radius(sz)
	return maxf(rad + MARK_TIP, rad + MARK_RING_W * 0.5)


# `wraps_v` says whether the world wraps north-south. It used to decide where to
# draw wrapped copies of the marker; with the marker centred that is gone, but
# the fact is still load-bearing one layer down — the map SAMPLER wraps v on the
# flat torus and clamps it on the legacy sphere, whose poles are not a seam.
func set_view_dir(yaw: float, pitch: float, bearing := 0.0,
		wraps_v := false) -> void:
	_view_yaw = yaw
	_view_pitch = pitch
	_view_bearing = bearing
	_wraps_v = wraps_v
	_push_map_uniforms()
	if _wedge:
		_wedge.queue_redraw()


# Where the camera sits on the world map, in image UV. u runs with grid x; v is
# the image row, so it runs AGAINST grid y — Main.minimap_row's convention, and
# map_v_for_pitch is the shared statement of it.
func _focus_uv() -> Vector2:
	return Vector2(fposmod(_view_yaw / TAU, 1.0), map_v_for_pitch(_view_pitch))


func _push_map_uniforms() -> void:
	if _map_mat == null:
		return
	_map_mat.set_shader_parameter("focus", _focus_uv())
	_map_mat.set_shader_parameter("bearing", _view_bearing)
	# The rect's on-screen SHAPE. Only the aspect reaches the result (the shader
	# multiplies by this and divides by it again), and it has to be the SCALED
	# rect rather than the native 100x96 — see MAP_SHADER. Computed from _sx/_sy
	# rather than read off the node, so it does not depend on when the layout
	# pass last ran.
	_map_mat.set_shader_parameter("rect_px", NATIVE_MAP * Vector2(_sx, _sy))
	_map_mat.set_shader_parameter("zoom", MAP_ZOOM)
	_map_mat.set_shader_parameter("wrap_v", _wraps_v)


# Deselect whatever tool is active (Esc key).
func clear_selection() -> void:
	_selected_id = ""
	# Every pressed member, not just the first one found (see _show_tab).
	for b in _group.get_buttons():
		if b.button_pressed:
			b.button_pressed = false
	mode_selected.emit("none")


# The mini-globe button's state glyph follows the overview mode. Main calls
# this from enter/exit so the button always tells the truth, whichever of the
# three doors (button, ESC, click-the-planet) changed the mode.
func set_globe_state(_on: bool) -> void:
	pass         # retired: the overview no longer has a button (it was element 12)


# hfx 875 + 2 * on + held: only a HELD button changes the glyph; hover changes the frame (D3D 0x4a1a30).
func _globe_glyph() -> String:
	if _commandee_on:
		return "miniglobe_on_to_off" if _globe_held else "miniglobe_on"
	return "miniglobe_off_to_on" if _globe_held else "miniglobe_off"


func _refresh_globe_glyph() -> void:
	if _globe_sprite != null and is_instance_valid(_globe_sprite):
		var tex: ImageTexture = PanelChrome.texture(_globe_glyph())
		if tex != null:
			_globe_sprite.texture = tex


func _set_globe_hot(hot: bool) -> void:
	_globe_hot = hot
	_refresh_globe_glyph()
	_refresh_globe_frame()


var _globe_btn: Button


# FUN_00406080's choice for the globe: on (+0x2a) > hot > resting.
static func globe_frame(on: bool, hot: bool) -> String:
	if on:
		return "globe_button_on"
	return "globe_button_hot" if hot else "globe_button"


# The help glyph's sprite: hfx 105 (4x6) unless the screen is WIDER than 800
# (`cmp word [0x884c67], 0x320 ; jg` at popTB 0x401448 / D3D 0x49d238), then
# hfx 106 (8x12). 800 itself takes the small one — the playtester's 800x600 capture shows
# a 4x6 "?".
static func help_glyph_name(screen_w: int) -> String:
	return "help_glyph_wide" if screen_w > 800 else "help_glyph"


# Where 0x4013e0 blits the help glyph inside the element's engine rect, in
# screen px: centred with C's truncating halves, at the sprite's OWN size.
static func help_glyph_box(rect: Rect2i, art: Vector2i) -> Rect2i:
	var x1 := rect.position.x
	var y1 := rect.position.y
	var x2 := rect.end.x
	var y2 := rect.end.y
	return Rect2i((x1 + x2) / 2 - (art.x >> 1), (y1 + y2) / 2 - (art.y >> 1), art.x, art.y)


# Where 0x405c80 (D3D 0x4a1a30) blits the mini-globe glyph, in screen px. Its
# tail, DECODED 2026-10-22:
#
#   0x405d45  if screen_w == 640: size = the sprite's own w, h
#   0x405d54  else: k = (screen_w << 16) / 640 (cached at 0x575114),
#             w' = (w * k) >> 16, h' = (h * k) >> 16 — BOTH by the width ratio
#   0x405d96  if w' == w or h' == h: the 1:1 blit FUN_0050edd0 at
#             ((x1+x2)/2 - (w >> 1), (y1+y2)/2 - (h >> 1))
#   0x405dab  else the scaled blit FUN_0050f6e0(x, y, spr, w', h') at
#             ((x1+x2)/2 - w'/2, (y1+y2)/2 - h'/2)
#
# i.e. the sprite's whole 19x16 BOX is centred on the element rect.
static func globe_glyph_box(rect: Rect2i, art: Vector2i, screen_w: int) -> Rect2i:
	var w := art.x
	var h := art.y
	var ws := w
	var hs := h
	if screen_w != 640:
		var k: int = (screen_w << 16) / 640
		ws = (w * k) >> 16
		hs = (h * k) >> 16
	var cx: int = (rect.position.x + rect.end.x) / 2
	var cy: int = (rect.position.y + rect.end.y) / 2
	if ws == w or hs == h:
		return Rect2i(cx - (w >> 1), cy - (h >> 1), w, h)
	return Rect2i(cx - ws / 2, cy - hs / 2, ws, hs)


# An OPT-IN departure (Settings.panel_glyphs = "visible"; the default and the
# faithful preset are "engine"). The globe sits off-centre on its tile in the
# original too, and this is the mechanism:
#
#   - hfx 875-878 are 19x16 boxes whose art fills only the left 16 columns
#     (3 transparent columns on the right), and 0x405c80 centres the BOX;
#   - the frame (hfx 767-793) has 2 transparent columns down its right edge
#     (the east piece is `######..`), drawn at 1:1 at every resolution.
#
# At 640x480 the two cancel exactly: frame 5..28 shows 5..26, globe art 8..23,
# both centred on 15.5 — the retail 640x480 capture, pixel for pixel. Above 640
# the glyph scales and its 3 dead columns become 3*k while the frame's 2 stay 2,
# so the art drifts left by ~(1.5k - 1) px: half a pixel at 800 (the retail
# 800x600 capture), 2 at 1280, 3.5 at 1920. "visible" centres the glyph's
# OPAQUE columns on the frame's OPAQUE columns instead, which reproduces the
# engine at 640 and 800 and holds that look at every other size. Vertical is untouched: the
# art fills its 16 rows and the frame is opaque top to bottom.
static func globe_glyph_visible_x(box: Rect2i, art_w: int, used_x0: int,
		used_x1: int, vis_x0: int, vis_x1: int) -> int:
	var k := float(box.size.x) / float(maxi(art_w, 1))
	var content_mid := 0.5 * float(used_x0 + used_x1) * k
	return roundi(0.5 * float(vis_x0 + vis_x1) - content_mid)


# The [first, last+1) opaque columns of a frame set composited at `size`, at its
# middle row, relative to the rect's left edge — what the player sees of the
# tile. Vector2i.ZERO when the set cannot be composited at that size.
static func frame_visible_span(prefix: String, size: Vector2i) -> Vector2i:
	var img: Image = PanelChrome.nine_slice_composite(prefix, size, prefix + "_c", true)
	if img == null:
		return Vector2i.ZERO
	var row := img.get_height() / 2
	var x0 := -1
	var x1 := -1
	for x in range(img.get_width()):
		if img.get_pixel(x, row).a > 0.0:
			if x0 < 0:
				x0 = x
			x1 = x + 1
	if x0 < 0:
		return Vector2i.ZERO
	return Vector2i(x0, x1)


func _frame_visible_span(b: Control) -> Vector2i:
	var span := frame_visible_span(String(b.get_meta("frame", "globe_button")),
		Vector2i(roundi(b.size.x), roundi(b.size.y)))
	if span.y <= span.x:
		return Vector2i.ZERO
	var base := roundi(b.position.x)
	return Vector2i(base + span.x, base + span.y)


func _refresh_globe_frame() -> void:
	if _globe_btn == null or not is_instance_valid(_globe_btn):
		return
	var nm := globe_frame(_commandee_on, _globe_hot)
	var sb: StyleBoxTexture = _exact_box(nm, Rect2(Vector2.ZERO, _globe_btn.size))
	if sb == null:
		sb = PanelChrome.nine_slice(nm, "", _k)
	if sb == null:
		return
	for st_name in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		_globe_btn.add_theme_stylebox_override(st_name, sb)
	_globe_btn.set_meta("frame", nm)


# The latched Commandee state (update 0x4a16f0: elem[+0x2a] = +0x93d & 0x80).
func set_commandee_state(on: bool) -> void:
	_commandee_on = on
	_refresh_globe_glyph()
	_refresh_globe_frame()
	for c in count_labels():
		c.local = on


# Every live count label the Commandee font applies to: the population gauge,
# the units row and the People tab's cells.
func count_labels() -> Array:
	var out: Array = []
	if _pop_count != null and is_instance_valid(_pop_count):
		out.append(_pop_count)
	for uid in _unit_buttons:
		var c = (_unit_buttons[uid] as Dictionary).get("count")
		if c != null and is_instance_valid(c):
			out.append(c)
	for key in _people_cells:
		var c = (_people_cells[key] as Dictionary).get("count")
		if c != null and is_instance_valid(c):
			out.append(c)
	return out


# THE FONT THE WINDOW MANAGER LEAVES CURRENT (FUN_0044ac00, every frame the
# panel is up; docs/formats/spell-cursors.md "The glyph shift's font"). Every
# count paint selects its font before it tests the count, so the last count
# paint of the frame decides [0x5e0904] — whatever it draws. Window 1 paints
# before the tab page, gadgets in reverse array order: the units row's LAST
# count paint is the population gauge (element 13, 0x4a093a; its gate is only
# +0x10), and of the tab pages only People paints counts, its last being the
# column-0 "currently selected" cell (array[0], 0x4a036e; column 0's update is
# a bare `ret`, so it is never disabled). Spells and Buildings select none.
func last_count_font() -> int:
	if _current_tab == "people":
		var c = (_people_cells.get(Vector2i(0, 0), {}) as Dictionary).get("count")
		if c != null and is_instance_valid(c):
			return (c as _Digits).font_index()
	if _pop_count != null and is_instance_valid(_pop_count):
		return _pop_count.font_index()
	return 4


# The bar under the units row. Kept named `mana` because that is what Main
# feeds it, but the engine's own tooltip (lang00.dat 966) calls it the SPELL
# CHARGE RATE, and the value it draws is a ratio, not a level:
#
#     numerator   = player[+0x95d]              the mana available to charge with
#     denominator = player[+0x961] * 456 / 256  the demand of what is charging
#     bar         = min(numerator, denominator) / denominator
#
# `player` is `&DAT_00885760 + player_index * 0xc65`, this project's established
# per-player base. `+0x961` is written once a tick by `FUN_004253c0 @0x4253c0`
# as `(spell_cost * count) / rate + pool/2`, and the same function plays the
# low-mana warning (sound 0x25d) when `+0x95d` falls below 38/256 of it.
#
# The two defaults matter and are the reason the reference capture never moves:
# when `+0x961 <= 0` — nothing charging — the routine leaves numerator and
# denominator both at 256, so the bar reads FULL. It is a rate gauge that sits
# pinned at 100% until your spells actually start drawing on the pool.
func set_mana(v: float) -> void:
	mana = clampf(v, 0.0, 1.0)
	if _charge_bar != null and is_instance_valid(_charge_bar):
		_charge_bar.frac = mana
		_charge_bar.queue_redraw()


# The out-of-mana state: every stripe goes red. `FUN_004253c0` sets bit 0 of
# 0x00884c05 for the local player when a charging spell finds an empty pool and
# clears it at the top of the next tick, and the paint routine's second loop
# (0x00402d3a) then ignores the zone table entirely.
func set_charge_starved(on: bool) -> void:
	if on == _charge_starved:
		return
	_charge_starved = on
	if _charge_bar != null and is_instance_valid(_charge_bar):
		_charge_bar.starved = on
		_charge_bar.queue_redraw()


# The red BLINKS (FUN_0049e8b0 at 0x49ea5a..0x49ea6a, D3D): the red loop runs only
# while `[0x89c66d] & 1` AND the main loop's blink byte `[0x89798b]` is 0; with the
# byte 1 the routine falls through to the ordinary two-zone stripes. The byte is
# `(input_turn / 6) & 1` (armageddon.md 8.5): six input turns red, six normal.
func set_input_turns(input_turn: int) -> void:
	var b: bool = TurnClockScript.blink(input_turn, 6)
	if b == _charge_blink:
		return
	_charge_blink = b
	if _charge_bar != null and is_instance_valid(_charge_bar):
		_charge_bar.blink_on = b
		_charge_bar.queue_redraw()


# The population gauge. DECODED 2026-10-20 (panel-layout.md): the value is
# `(1 + weighted population) / population limit`, full when `max <= cur`.
# `cur` is `1 + People.weighted_population(owner)` and `max` is
# `Buildings.population_limit(owner)`; Main pushes both.
func set_population_gauge(cur: int, limit: int) -> void:
	_pop_cur = cur
	_pop_max = limit
	_apply_population()


# The palette the NAMED[] colours resolve against: the level's theme letter.
func set_theme_letter(t: String) -> void:
	_theme_letter = t
	_apply_population()


func _apply_population() -> void:
	if _pop_gauge == null or not is_instance_valid(_pop_gauge):
		return
	_pop_gauge.cur = _pop_cur
	_pop_gauge.limit = _pop_max
	_pop_gauge.white = named_colour(0, _theme_letter)
	_pop_gauge.green = named_colour(3, _theme_letter)
	_pop_gauge.red = named_colour(2, _theme_letter)
	_pop_gauge.tooltip_text = total_cell_tip(_pop_cur, _pop_max)   # idx 13, tip 761
	_pop_gauge.queue_redraw()


func _process(_delta: float) -> void:
	_map_hold_tick()
	if _flash_id >= 0 and _flash_layer != null and is_instance_valid(_flash_layer):
		_flash_layer.move_to_front()      # nothing added since may paint over it
		_flash_layer.queue_redraw()       # the pulse runs on the drawn-frame counter
	# The full bar flickers on the drawn-frame counter; only then does it need
	# a redraw every frame.
	if _pop_gauge != null and is_instance_valid(_pop_gauge) and _pop_gauge.is_full():
		_pop_gauge.frame = gauge_frame if gauge_frame >= 0 \
				else DrawClock.iterations    # the drawn-frame counter, [0x897981]
		_pop_gauge.queue_redraw()



# --- FLASH_BUTTON's highlight (DECODED 2026-11-14; panel-draw.md 4.14) -------
#
# The script command FLASH_BUTTON id ON|OFF (0x491810) writes ONE byte,
# [0x68c6c9]: a gadget id, or 0xff for none. The window loop (0x44ae59) paints
# each open window's gadgets and then, while the byte is >= 0 (signed), looks
# for the first gadget of that window that has a paint callback (+0x53), is
# visible (+0x10) and alive (+0x04) and has that id (+0x00), and calls
# FUN_00525bd0 with its screen rect (0x44afaf: x = (frac * W) >> 16,
# y = (frac * H + H/2) >> 16, the same sums engine_rect does).
#
# Gadget ids and template rects (popTB arrays 0x575668 panel, 0x575ff8
# spells, 0x576c20 buildings; rects relative to their window, the pages at
# (0,204)). The blocker (37) has no paint callback, so it can never flash;
# the network game's spells array (0x5764a0) is not ours.
const FLASH_PAGE_Y := 204
const FLASH_GADGETS := {
	41: ["panel", Rect2(33, 114, 30, 35)],     # shaman portrait
	38: ["panel", Rect2(32, 86, 34, 27)],      # spells tab
	39: ["panel", Rect2(0, 86, 34, 27)],       # buildings tab
	40: ["panel", Rect2(64, 86, 34, 27)],      # People tab
	34: ["panel", Rect2(78, 114, 20, 11)],     # tribe gems (single-player set)
	35: ["panel", Rect2(78, 126, 20, 11)],
	36: ["panel", Rect2(78, 138, 20, 11)],
	2: ["build", Rect2(3, 3, 46, 52)], 3: ["build", Rect2(49, 3, 46, 52)],
	6: ["build", Rect2(3, 57, 46, 52)], 4: ["build", Rect2(49, 57, 46, 52)],
	5: ["build", Rect2(3, 111, 46, 52)], 7: ["build", Rect2(49, 111, 46, 52)],
	8: ["build", Rect2(3, 165, 46, 52)], 9: ["build", Rect2(49, 165, 46, 52)],
	10: ["build", Rect2(3, 219, 46, 52)],
	# Spell gadgets by +0x37 slot 0..16: ids 13..20, 22..27, 29, 28, 31 (21
	# and 30 are network-only; slots 14/15 hold 29/28 — FLASH_BUTTON's own
	# 28/29 swap).
	13: ["spell", Rect2(2, 228, 31, 43)], 14: ["spell", Rect2(34, 228, 31, 43)],
	15: ["spell", Rect2(66, 228, 31, 43)], 16: ["spell", Rect2(2, 184, 31, 43)],
	17: ["spell", Rect2(34, 184, 31, 43)], 18: ["spell", Rect2(66, 184, 31, 43)],
	19: ["spell", Rect2(2, 140, 31, 43)], 20: ["spell", Rect2(34, 140, 31, 43)],
	22: ["spell", Rect2(66, 140, 31, 43)], 23: ["spell", Rect2(2, 96, 31, 43)],
	24: ["spell", Rect2(34, 96, 31, 43)], 25: ["spell", Rect2(66, 96, 31, 43)],
	26: ["spell", Rect2(2, 52, 31, 43)], 27: ["spell", Rect2(34, 52, 31, 43)],
	29: ["spell", Rect2(66, 52, 31, 43)], 28: ["spell", Rect2(18, 8, 31, 43)],
	31: ["spell", Rect2(50, 8, 31, 43)],
}
var _flash_id := -1                    # [0x68c6c9] as a signed byte; -1 = none
var _flash_layer: Control


func set_flash_gadget(id: int) -> void:
	var g := id if FLASH_GADGETS.has(id) else -1
	if g == _flash_id:
		return
	_flash_id = g
	if _flash_layer != null and is_instance_valid(_flash_layer):
		_flash_layer.queue_redraw()


func flash_gadget() -> int:
	return _flash_id


# The gadget's screen rect (x0, y0, x1, y1) in px: the template's fractions
# (window fraction + (v << 16) / 640 or / 480) through 0x44afaf's sums.
static func flash_gadget_px(id: int, screen: Vector2i) -> Array:
	var e: Array = FLASH_GADGETS[id]
	var r: Rect2 = e[1]
	var oy := 0 if String(e[0]) == "panel" else FLASH_PAGE_Y
	var fx: int = (int(r.position.x) << 16) / 640
	var fy: int = ((oy << 16) / 480) + ((int(r.position.y) << 16) / 480)
	var fw: int = (int(r.size.x) << 16) / 640
	var fh: int = (int(r.size.y) << 16) / 480
	var half: int = screen.y / 2
	return [(screen.x * fx) >> 16, (screen.y * fy + half) >> 16,
		(screen.x * (fx + fw)) >> 16, (screen.y * (fy + fh) + half) >> 16]


# FUN_00525bd0's pulse: c = 15 - |f % 12 - 2 (f % 6)|, f the drawn-frame
# counter [0x897981] (an unsigned dword).
static func flash_level(frame: int) -> int:
	var f := frame & 0xffffffff
	return 15 - absi(f % 12 - 2 * (f % 6))


# The four rings as [x0, y0, x1, y1, colour byte]: ring k is the rect with
# x0, y0 lowered by 1 + k and x1, y1 raised by k, colour c - 3k (oracle
# flash_highlight).
static func flash_rings(x0: int, y0: int, x1: int, y1: int, frame: int) -> Array:
	var c := flash_level(frame)
	var out: Array = []
	for k in 4:
		out.append([x0 - 1 - k, y0 - 1 - k, x1 + k, y1 + k, c - 3 * k])
	return out


# What FUN_00516a00 makes of a ring's byte with the AL0 table 0x881000
# selected (0x516a65..0x516abb): RGB = pal[AL0[(c | 15) << 8]], i.e. AL0 block
# 0 (gamedata/landscape/markers.json, (255,75,22) in 34 themes), and alpha
# byte (c & 15) << 4 — so the rings fade outward and the outermost vanishes
# at the dim end of the pulse.
static func flash_ring_colour(c: int, theme: String) -> Color:
	var rgb := [255, 75, 22]
	var m = GroundMarkersRef.meta()
	if m != null and m.has("colours"):
		var t: Dictionary = (m["colours"] as Dictionary).get(theme,
			(m["colours"] as Dictionary).get("0", {}))
		if t.has("0"):
			rgb = t["0"]
	return Color8(int(rgb[0]), int(rgb[1]), int(rgb[2]), (c & 15) << 4)


# FUN_005168e0's outline: four 1-px fills inside [x0, x1) x [y0, y1) — top,
# right, bottom, left — each blended on its own, so a corner takes two coats.
static func flash_outline_rects(r: Array) -> Array:
	var x0: int = r[0]
	var y0: int = r[1]
	var x1: int = r[2]
	var y1: int = r[3]
	return [Rect2i(x0, y0, x1 - x0, 1), Rect2i(x1 - 1, y0, 1, y1 - y0),
		Rect2i(x0, y1 - 1, x1 - x0, 1), Rect2i(x0, y0, 1, y1 - y0)]


# Is the flashed gadget painted right now? 0x44af2e takes only a VISIBLE
# gadget (+0x10). That bit is set when the gadget is built (popTB 0x45befc)
# and cleared, among the flashable panel gadgets, only for the shaman portrait
# under SHAMAN_OMNI (the update 0x4a1170: `player[+0x93f] & 8` zeroes +0x10
# and +0x08, 0x4a11a8; DECODED 2026-11-23 — the other clearer, 0x4a14e0's
# bit-0x100/0x200 test, serves the units-row cells, which never flash). A page
# gadget glows only while its page is the open window, and spell gadgets only
# on the original's page.
func _flash_visible(id: int) -> bool:
	var page := String(FLASH_GADGETS[id][0])
	if page == "panel":
		return not (id == 41 and _portrait_hidden)
	if page == "spell":
		return _current_tab == "spell" and _spell_page == 0
	return _current_tab == page


func _draw_flash(layer: Control) -> void:
	if _flash_id < 0 or not FLASH_GADGETS.has(_flash_id) or not _flash_visible(_flash_id):
		return
	var g: Array = flash_gadget_px(_flash_id, _screen)
	var frame: int = gauge_frame if gauge_frame >= 0 else DrawClock.iterations
	for ring in flash_rings(g[0], g[1], g[2], g[3], frame):
		var col := flash_ring_colour(int(ring[4]), _theme_letter)
		for e in flash_outline_rects(ring):
			layer.draw_rect(Rect2(e), col)


# The gadget a FLASH_BUTTON for a SPELL lands on (0x44bd80): the spells-page
# gadget whose slot holds that spell, found here by the slot's design cell;
# -1 when the spell has no slot on the page (the engine then writes nothing).
static func flash_gadget_for_spell(spell: String, guest := "") -> int:
	if spell == "":
		return -1
	for e in spell_slots(guest):
		if String(e[1]) != spell:
			continue
		var rel := Rect2((e[0] as Rect2).position - Vector2(0, FLASH_PAGE_Y),
			(e[0] as Rect2).size)
		for id in FLASH_GADGETS:
			if String(FLASH_GADGETS[id][0]) == "spell" and FLASH_GADGETS[id][1] == rel:
				return int(id)
	return -1


# GameAISim.flash_button (-1 or {"id", "mapped", "spell"}) -> the byte the
# engine would hold: the mapped id, the spell's gadget for script ids
# 0x11..0x23, or -2 = "leave the byte alone" (an ON for a spell with no slot,
# 0x49195e). OFF always clears here; the engine skips an OFF whose spell has
# no slot too, which no shipped script can reach (cpscr057 flashes 0 and 16).
static func flash_byte_for(flash, guest := "") -> int:
	if not (flash is Dictionary):
		return -1
	var sp := int(flash.get("spell", -1))
	if sp < 0:
		return int(flash.get("mapped", -1))
	var key := String(LevelHeaderRef.SPELL_BY_ID.get(sp,
		LevelHeaderRef.GUEST_BY_ID.get(sp, "")))
	var id := flash_gadget_for_spell(key, guest)
	return id if id >= 0 else -2

# NAMED[slot] for a palette theme, from gamedata/named_colours.json (emitted by
# tools/convert_named_colours.py from the engine's own nearest-colour rule).
static var _named: Dictionary = {}

static func named_colour(slot: int, theme: String) -> Color:
	if _named.is_empty():
		var txt := FileAccess.get_file_as_string("res://gamedata/named_colours.json")
		var doc: Variant = JSON.parse_string(txt)
		if doc is Dictionary:
			_named = (doc as Dictionary).get("themes", {})
	var t: Array = _named.get(theme, _named.get("0", []))
	if slot < 0 or slot >= NAMED_ASKED.size():
		push_error("SidePanel.named_colour: no NAMED[%d] (the engine has 14)" % slot)
		return Color.WHITE
	if t.size() <= slot:
		# gamedata/named_colours.json is committed and covers all 36 themes x
		# 14 slots, so this is a broken checkout: say so, and fall back to the
		# literal the engine ASKS FUN_0050f7f0 for (the nearest palette entry
		# is what it would actually draw, and that needs the converter).
		if not _named_warned:
			_named_warned = true
			push_error("SidePanel.named_colour: gamedata/named_colours.json missing "
				+ "or short; rerun tools/convert_named_colours.py")
		var a: Array = NAMED_ASKED[slot]
		return Color8(int(a[0]), int(a[1]), int(a[2]))
	var e: Array = t[slot]
	return Color8(int(e[1]), int(e[2]), int(e[3]))


# The fourteen RGB triples FUN_00450fc0 (D3D FUN_0042adc0) resolves to palette
# indices on every palette load — tools/convert_named_colours.py's ASKED.
const NAMED_ASKED := [[255, 255, 255], [12, 12, 12], [255, 0, 0], [0, 255, 0],
	[0, 0, 255], [255, 255, 0], [255, 0, 255], [0, 255, 255], [0, 0, 194],
	[170, 170, 170], [117, 117, 117], [85, 40, 72], [125, 4, 4], [125, 4, 4]]
static var _named_warned := false


# The gauge's mask: `(frame & 0x124) == 0x124` turns the full bar green
# (bits 8, 5 and 2 of the drawn-frame counter, popTB 0x404e0b..).
static func gauge_flickers(frame: int) -> bool:
	return _PopGauge.flickers(frame)


# The test suite's door to the fill rule (see _PopGauge.fill_top).
static func gauge_fill_top(top: int, bottom: int, cur: int, limit: int) -> int:
	return _PopGauge.fill_top(top, bottom, cur, limit)


class _PopGauge extends Control:
	var px := 1.0                  # local units per screen pixel
	var small_screen := false      # screen_w < 640 AND screen_h < 480: c = 1
	var foot := 10                 # the bottom inset; 10 * count_k when scaled
	var frame_box: StyleBox
	var cur := 1
	var limit := 1
	var frame := 0
	var white := Color.WHITE
	var green := Color.GREEN
	var red := Color.RED

	const FLICKER_MASK := 0x124

	static func flickers(f: int) -> bool:
		return (f & FLICKER_MASK) == FLICKER_MASK

	func is_full() -> bool:
		return limit <= cur

	# A gauge's fill top in screen px: `bottom + trunc((top - bottom) * cur /
	# max)` with C idiv truncation, and never less than one row (0x4a0afc /
	# 0x404ddb).
	static func fill_top(top: int, bottom: int, cur: int, limit: int) -> int:
		var num := (top - bottom) * cur
		var q: int = num / limit if num >= 0 else -((-num) / limit)
		var t := bottom + q
		return t - 1 if t == bottom else t

	# The colour of the whole bar when full, for tests and the paint alike.
	func full_colour() -> Color:
		return green if flickers(frame) else red

	func _draw() -> void:
		var p := maxf(px, 0.001)
		var w := int(floor(size.x / p))
		var h := int(floor(size.y / p))
		# outer = (x0+4, y0+4) - (x1-4, y1-10), literal screen px.
		var ox0 := 4
		var oy0 := 4
		var ox1 := w - 4
		var oy1 := h - foot
		if ox1 <= ox0 or oy1 <= oy0:
			return
		if frame_box != null:
			draw_style_box(frame_box, Rect2(Vector2(ox0, oy0) * p,
					Vector2(ox1 - ox0, oy1 - oy0) * p))
		var c := 1 if small_screen else 2
		var x0 := ox0 + c
		var y0 := oy0 + c
		var x1 := ox1 - c
		var y1 := oy1 - c
		if x1 <= x0 or y1 <= y0:
			return
		if limit > cur:
			draw_rect(Rect2(Vector2(x0, y0) * p, Vector2(x1 - x0, y1 - y0) * p), white)
			var top: int = fill_top(y0, y1, cur, limit)
			draw_rect(Rect2(Vector2(x0, top) * p, Vector2(x1 - x0, y1 - top) * p), green)
		else:
			draw_rect(Rect2(Vector2(x0, y0) * p, Vector2(x1 - x0, y1 - y0) * p),
					full_colour())


func set_minimap(tex: Texture2D) -> void:
	_minimap_tex = tex
	if _minimap:
		_minimap.texture = tex


func set_portrait(tex: Texture2D) -> void:
	if tex != null:
		_portrait_tex = tex
	if _portrait and tex:
		_portrait.texture = tex


# The shaman's current animation frame, as VELE elements in the same shape
# render/UnitSprite.gd builds them:
#     {texture, x, y, w, h, flip_h, flip_v, half_alpha}
# with (x, y) the element's TOP-LEFT relative to the FEET anchor, y growing
# down. Pass an empty array to fall back to the static portrait.
func set_portrait_frame(elements: Array) -> void:
	_portrait_frame = elements
	_refresh_portrait_figure()
	if _portrait_live != null and is_instance_valid(_portrait_live):
		_portrait_live.visible = not _portrait_hidden
		_portrait_live.queue_redraw()


# THE PORTRAIT'S FRAME AND BOX (panel-draw.md 4.6, FUN_00404130 / D3D 0x49fe70):
#   frame  generic painter, A = B = 713 (PANEL_3), C = 722 when HOVERED;
#          ghosted at 34% with no shaman;
#   box    no shaman: black; a button HELD on it: WHITE; health < max - 225:
#          black; melee (0x19) or duel (0x1d) on a drawn frame with bit 4 set:
#          dark red (125,4,4); else black.
var _portrait_frame_panel: Panel
var _portrait_bg: ColorRect
var _portrait_state := {}
var _portrait_boxes := {}
var _shaman_present := true
var _shaman_fighting := false
var _portrait_hit: Control = null


# Row 20 of panel-draw.md 7.2: a DISABLED gadget's update zeroes its tooltip
# id `+0x57`, so the portrait — disabled (ghosted) with no shaman — raises no tip.
static func portrait_tip(present: bool) -> String:
	return lang_text(759) if present else ""
var _draw_frame := 0
const PORTRAIT_FLASH := Color8(125, 4, 4)


# Main pushes this each drawn frame: is there a shaman, is her state melee or
# duel, and the drawn-frame counter ([0x897981], DrawClock.iterations).
func set_portrait_status(present: bool, fighting: bool, frame: int) -> void:
	if present == _shaman_present and fighting == _shaman_fighting \
			and (frame & 4) == (_draw_frame & 4):
		_draw_frame = frame
		return
	var was_present := _shaman_present
	_shaman_present = present
	_shaman_fighting = fighting
	_draw_frame = frame
	_refresh_portrait_look()
	if present != was_present:
		_refresh_portrait_figure()


# The box colour the paint chooses, as a pure function of its inputs.
static func portrait_box_colour(present: bool, held: bool, health: int,
		max_health: int, fighting: bool, frame: int) -> Color:
	if not present:
		return Color(0, 0, 0)
	if held:
		return Color(1, 1, 1)
	if health < max_health - 225:
		return Color(0, 0, 0)
	if fighting and (frame & 4) != 0:
		return PORTRAIT_FLASH
	return Color(0, 0, 0)


var portrait_log := false
var _portrait_logged := Color(-1, -1, -1)


func _refresh_portrait_look() -> void:
	if _portrait_frame_panel == null or not is_instance_valid(_portrait_frame_panel):
		return
	var which := gadget_frame_state(_portrait_state, _shaman_present)
	var box: StyleBox = _portrait_boxes.get(which)
	if box == null:
		box = _portrait_boxes.get("rest")
	if box != null:
		_portrait_frame_panel.add_theme_stylebox_override("panel", box)
	_portrait_frame_panel.set_meta("frame_state", which)
	_portrait_frame_panel.modulate = Color(1, 1, 1, 1) if _shaman_present \
			else Color(1, 1, 1, EMPTY_CELL_FADE)
	if _portrait_hit != null and is_instance_valid(_portrait_hit):
		_portrait_hit.tooltip_text = portrait_tip(_shaman_present)
	if _portrait_bg != null and is_instance_valid(_portrait_bg):
		_portrait_bg.color = portrait_box_colour(_shaman_present, which == "held",
				_hp_health, _hp_max, _shaman_fighting, _draw_frame)
		if portrait_log and _portrait_bg.color != _portrait_logged:
			# --portrait-box-log: the box colour as it changes, with its inputs.
			_portrait_logged = _portrait_bg.color
			print("PORTRAIT_BOX colour=(%d,%d,%d) fighting=%s health=%d/%d frame=%d" % [
				int(_portrait_bg.color.r * 255), int(_portrait_bg.color.g * 255),
				int(_portrait_bg.color.b * 255), str(_shaman_fighting), _hp_health, _hp_max,
				_draw_frame])


# SHAMAN_OMNI: BOTH panel elements whose parameter is subtype 7 — element 1
# (the portrait) and element 2 (the health gauge) — are hidden whatever her
# head count. Their shared update 0x4a1170 (popTB 0x405460) runs
#     n = word player[+0xa27 + 2*par]
#     if par == 7 and (player[+0x93f] & 8): +0x10 = +8 = 0     (0x4a119d)
#     else: +0x10 = 1, +8 = (n > 0)
# and the paint dispatcher skips an element whose `+0x10` (visible) is 0, so
# neither the frame, the black box, the gauge nor its tooltip/click area is
# drawn: the slot shows the shaman-row wallpaper (element 22) behind it.
# `+0x93f & 8` is header +0x62 bit 1 copied into every human player
# (`player[+0x93d] |= 0x80000`); only levl2025 sets it. No element moves:
# the rects are fixed in the template (0x575668), so the "?", the gems and
# the units row keep their places. docs/formats/panel-draw.md 4.6/4.7.
var _portrait_hidden := false
var _shaman_elem_nodes: Array = []


func set_portrait_hidden(hidden: bool) -> void:
	_portrait_hidden = hidden
	_refresh_portrait_figure()
	if _portrait_live != null and is_instance_valid(_portrait_live):
		_portrait_live.visible = not hidden
	_apply_shaman_elems_hidden()


func _apply_shaman_elems_hidden() -> void:
	for n in _shaman_elem_nodes:
		if n != null and is_instance_valid(n):
			n.visible = not _portrait_hidden
	_apply_health()


# Is the subtype-7 pair (portrait + health) drawn at all? Tests and the
# shamanless-panel check read this.
func shaman_elements_visible() -> bool:
	for n in _shaman_elem_nodes:
		if n != null and is_instance_valid(n) and n.visible:
			return true
	return _hp_fill != null and is_instance_valid(_hp_fill) and _hp_fill.visible


# WITH NO SHAMAN THE BOX IS EMPTY. D3D 0x49fe70 (popTB 0x404130) loads the
# shaman thing from player[+0x89d] (`mov esi, [0x89da65 + 0xc65*p]`, 0x49fe95)
# and, when it is null (`test esi, esi ; je 0x4a0025`, 0x49ff50), only fills
# the black inner box (0x415f70 + 0x516890) and returns — the figure call
# 0x450e60 at 0x4a0016 is never reached. The same branch is taken while the
# element is disabled (`[edi+8] == 0`, 0x49ff43: her head count is 0). That slot is cleared in exactly one gameplay place, the person
# destroy FUN_004d4b50 (`mov [0x89da65 + 0xc65*owner], 0` at 0x4d4cde, for
# subtype 7), which the death handler FUN_004d5cf0 reaches at the END of her
# death; it is set again only by the person create (0x4d25f0) when the soul
# re-places her. So from the last turn of her death until her reincarnation —
# the whole soul: fall, lie, rise, ascent and the 300-turn wait — the box shows
# NO figure: neither her last frame nor the static fallback.
func _refresh_portrait_figure() -> void:
	if _portrait != null and is_instance_valid(_portrait):
		_portrait.visible = _portrait_frame.is_empty() and not _portrait_hidden \
				and _shaman_present
	if _portrait_live != null and is_instance_valid(_portrait_live):
		_portrait_live.queue_redraw()


# Is a shaman figure drawn in the box (live frame or static fallback)? The
# verification hook and the dead-shaman tests read this.
func portrait_has_figure() -> bool:
	if _portrait_hidden or not _shaman_present:
		return false
	return not _portrait_frame.is_empty() or (_portrait != null
			and is_instance_valid(_portrait) and _portrait.texture != null)


func _draw_portrait(node: Control) -> void:
	if _portrait_frame.is_empty() or not _shaman_present:
		return
	var box: Vector2 = node.size
	# Scale is the engine's UI sprite scale (see ART_SPRITE_SHRINK) — a fixed
	# number of local units per ART pixel, with no reference to the box or to
	# the frame. Nothing here measures the pose, which is what lets a crouch sit
	# low and a raised-arms pose reach the top.
	var px := _art_px
	# The anchor: horizontally the box centre, vertically 22/256 of the box
	# height ABOVE its bottom edge (0x4042a5-0x4042d0). The lift is the whole
	# reason the portrait used to read as sitting too low.
	var anchor := Vector2(box.x * 0.5, box.y - box.y * PORTRAIT_FEET_LIFT)
	for e in _portrait_frame:
		var tex: Texture2D = e["texture"]
		if tex == null:
			continue
		var r := Rect2(
			anchor + Vector2(float(e["x"]), float(e["y"])) * px,
			Vector2(float(e["w"]), float(e["h"])) * px)
		var mod := Color(1, 1, 1, 0.5) if bool(e["half_alpha"]) else Color(1, 1, 1, 1)
		_draw_portrait_element(node, tex, r, bool(e["flip_h"]), bool(e["flip_v"]), mod)


# One element of the portrait stack, mirrored IN PLACE when the direction is one
# of VSTART's mirror links (5..7).
#
# A NEGATIVE-EXTENT Rect2 DOES NOT FLIP HERE, AND THE FAILURE LOOKS LIKE A
# LAYOUT BUG. This used to do the obvious `r.position.x += r.size.x;
# r.size.x = -r.size.x`, which is how you flip a Sprite2D region, and the result
# was that `draw_texture_rect` ignored the negative extent and drew the sprite
# at the SHIFTED position at full positive width — so a west-facing shaman was
# translated a whole sprite-width to the right, ran off the box, and got clipped
# to a sliver by `clip_contents`. Feedback, 2026-08-07, with a screenshot of exactly
# that: the portrait empty but for a strip of her down the right-hand edge.
#
# It cost time because every number involved was RIGHT. The VELE element bbox
# stayed centred on the anchor through the whole cast (x within [-12, 12], which
# is what `--portrait-debug` prints), and the computed rects were inside the box
# too (12.5..44.4 of 55). Only the pixels disagreed. **When the geometry you
# print and the pixels you see disagree, stop re-deriving the geometry and
# instrument the draw call itself** — the difference between the eastward cast
# (fine) and the westward one (broken) was one bool, and that named the culprit
# in one run.
#
# The second, quieter half: with the flip silently dropped, mirrored directions
# were also drawing the WRONG-FACING art — the same defect CLAUDE.md records for
# the world walkers, where the fix was `Sprite3D.flip_h`. The portrait never got
# an equivalent because its negative extent *looked* like one.
#
# Mirroring about the rect's own centre keeps the element's span exactly where
# the layout put it: with origin 2*cx and scale -1, x maps to 2*cx - x, so the
# edges swap and nothing moves.
func _draw_portrait_element(node: CanvasItem, tex: Texture2D, r: Rect2,
		flip_h: bool, flip_v: bool, mod: Color) -> void:
	if not flip_h and not flip_v:
		node.draw_texture_rect(tex, r, false, mod)
		return
	node.draw_set_transform(mirror_origin(r, flip_h, flip_v), 0.0,
		mirror_scale(flip_h, flip_v))
	node.draw_texture_rect(tex, r, false, mod)
	node.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


# The mirroring transform, split out so the suite can assert the property that
# actually matters — that a mirrored element lands on exactly the same span the
# layout computed for it. That is the guarantee the negative-extent version
# silently broke.
static func mirror_origin(r: Rect2, flip_h: bool, flip_v: bool) -> Vector2:
	var c := r.position + r.size * 0.5
	return Vector2(2.0 * c.x if flip_h else 0.0, 2.0 * c.y if flip_v else 0.0)


static func mirror_scale(flip_h: bool, flip_v: bool) -> Vector2:
	return Vector2(-1.0 if flip_h else 1.0, -1.0 if flip_v else 1.0)


# The spell-charge-rate gauge's interior, drawn exactly as popTB.exe's
# `FUN @0x00402b70` draws it — see CHARGE_BAR_* at the top of this file for the
# full decode and the addresses.
#
# Everything here is in SCREEN PIXELS and then divided back into the control's
# local units, because the engine's stripe pitch and frame inset are literal
# 2s in the paint routine rather than fractions of the rect. Drawing this with
# a design-space stride would give the same *look* at 640x480 and a bar with a
# quarter as many stripes at 1080p, which is not what the capture shows.
#
# `px` is screen pixels per local unit. SidePanel scales itself by
# `ui_zoom / layer_scale` inside a CanvasLayer scaled by `layer_scale`, so the
# product is exactly `ui_zoom` — at the default zoom of 1 a local unit IS a
# screen pixel and every rect below lands on an integer boundary.
class _ChargeBar extends Control:
	var frac := 1.0            # min(mana, demand) / demand, 0..1
	var starved := false       # 0x00884c05 bit 0: charging with an empty pool
	var blink_on := false      # [0x89798b]: while 1 the starved red is NOT drawn
	var px := 1.0              # screen pixels per local unit

	# 0x49ea5a..0x49ea6a: the red loop runs only while the flag is set AND the
	# blink byte is 0; otherwise the ordinary stripes.
	func paints_red() -> bool:
		return starved and not blink_on

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		# lang00.dat 966, the index the element record itself carries at +0x2d.
		tooltip_text = "Spell Charge Rate: How efficiently your spells are " \
				+ "charging with Mana."

	# The stripe colours this gauge paints, left to right, for an inner width in
	# SCREEN pixels. This IS the engine's loop (popTB.exe 0x00402d67-0x00402dea):
	# one entry per drawn line, `x` advancing 2 screen pixels at a time, the
	# colour chosen by which zone `x` falls in and whether `x` is short of the
	# lit length.
	#
	# Split out from _draw so the test suite can assert it directly, because the
	# count and the two boundaries ARE the decode: a design-space stride would
	# give 44 stripes at every resolution instead of 44 / 90 / 136 at 640 /
	# 1280 / 1920, and a moving zone boundary would contradict the reference
	# capture, where the grey/green split sits in the same place ten minutes
	# apart.
	static func colours(inner_width_px: int, frac_in: float,
			starved_in := false) -> Array[Color]:
		var out: Array[Color] = []
		if inner_width_px <= 0:
			return out
		var iw := float(inner_width_px)
		# `x0 + (200 * inner_w >> 8)`, with the engine's truncating shift.
		var split: float = floor(CHARGE_BAR_SPLIT * iw)
		# `x0 + inner_w * mana / demand`, an integer IDIV at 0x00402d7b.
		var lit: float = floor(iw * clampf(frac_in, 0.0, 1.0))
		var x := 0.0
		while x < iw:
			if starved_in:
				out.append(CHARGE_BAR_STARVED)
			elif x < split:
				out.append(CHARGE_BAR_LOW_FULL if x < lit \
						else CHARGE_BAR_LOW_EMPTY)
			else:
				out.append(CHARGE_BAR_HIGH_FULL if x < lit \
						else CHARGE_BAR_HIGH_EMPTY)
			x += CHARGE_BAR_STRIDE
		return out

	func _draw() -> void:
		var p: float = maxf(px, 0.001)
		# The element rect in screen pixels, then inset by 2 on every side
		# (0x00402c3c-0x00402c55).
		var inset: float = CHARGE_BAR_INSET
		var iw := int(floor(size.x * p) - inset * 2.0)
		var ih: float = floor(size.y * p) - inset * 2.0
		if iw <= 0 or ih <= 0.0:
			return
		# 1. the track: FUN_0050ef90 fills the inset rect with the palette's
		#    named near-black before a single stripe is drawn.
		draw_rect(Rect2(inset / p, inset / p, float(iw) / p, ih / p),
				CHARGE_BAR_BG)
		# 2. the stripes.
		var cols := colours(iw, frac, paints_red())
		for i in cols.size():
			draw_rect(Rect2((inset + float(i) * CHARGE_BAR_STRIDE) / p,
					inset / p, 1.0 / p, ih / p), cols[i])


# The test suite's door to the loop above (an inner class's statics are not
# reachable from outside the script).
static func charge_bar_colours(inner_width_px: int, frac: float,
		starved := false) -> Array[Color]:
	return _ChargeBar.colours(inner_width_px, frac, starved)


# The inner (striped) width in screen pixels for a given window width: the
# element's 92 design columns scaled by the engine's 16.16 screen ratio, less
# the 2-px inset on each side.
static func charge_bar_inner_width(window_width: int) -> int:
	var x0 := int(floor(4.0 * float(window_width) / DESIGN_W))
	var x1 := int(floor(96.0 * float(window_width) / DESIGN_W))
	return maxi((x1 - int(CHARGE_BAR_INSET)) - (x0 + int(CHARGE_BAR_INSET)), 0)
