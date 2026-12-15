extends RefCounted
#
# The minimap's CONTENT — the colour of every cell, and the object dots on top.
#
# The GEOMETRY of the minimap (camera centring, bearing rotation, the 1.2x
# rotate-blit, the click handler and the camera marker) is decoded in
# ui/SidePanel.gd and docs/formats/panel-layout.md. This file is the other half:
# what actually gets painted INTO the buffer those transforms then move around.
# Everything here is byte-decoded from popTB.exe; the addresses are in the
# comments, and docs/formats/panel-layout.md carries the write-up.
#
#   0x0042bff0   rasterise the world into the map buffer  (the colour table)
#   0x0042bbe0   walk the object list and plot dots       (the dots)
#   0x00494cf0   the tinted two-pass blit                 (the shaman ring)
#
# --- THE COLOUR TABLE IS bigf0, THE TERRAIN'S OWN ART -------------------------
#
# The rasteriser colours each cell out of a LUT held by the pointer at
# `0x00599ad4`, and that pointer is the LANDSCAPE COLOUR TEXTURE this project
# already converts (tools/convert_bigfade.py). Chained end to end rather than
# guessed from the shape of the table:
#
#   0x0048725a   push 0x48000 ; call malloc ; mov [0x599ad4], eax
#                0x48000 = 294,912 = exactly 1152 x 256, bigf0's file size —
#                and its neighbours allocate 0x2000 (cliff0) and 0x10000
#                (disp0), the same three-table ground pipeline the terrain uses
#   0x004875ba   push 0x87adeb ("data/bigf0-<theme>.dat") ; push 0x48000 ;
#                push [0x599ad4] ; call read
#
# So the minimap and the terrain paint from ONE table, and this renderer had
# been drawing a hand-picked teal/tan ramp beside it for months.
#
# The engine branches per cell on `cell+0xA` — the relief/burn byte, which is
# `GlobeMesh.cell_relief_at` here and is zero EXACTLY over open sea (a land
# cell clamps its own 3x3 up to RELIEF_MIN = 1):
#
#   open sea   LUT[alt*0x100 + 0x7840]                  row alt + 0x78, col 0x40
#   land       LUT[min(alt + 0x8c, 0x47f)*0x100 + L]    L = cell+0xD, the light
#
# Two details worth keeping straight, because they are NOT the terrain's:
#
#  * the land base 0x8c = 140 is the same SEA_ROW the terrain uses, but the sea
#    base 0x78 = 120 is the minimap's own — the terrain's open-sea row is 75
#    (`bigfade_open_sea_row`). Both branches were checked against the 1080p
#    footage: level 1's map sea is (31,93,109), whose nearest palette entry is
#    pal[101] = (39,95,117) = bigf0[120][64], the row-120 answer. Row 75 gives
#    pal[50] = (37,83,103) and ranks worse on the same measurement.
#  * `cell+0xD` is the per-cell LIGHT (bigf0's U axis), which
#    `GlobeMesh.cell_light_at` already decodes for the terrain — NOT an owner
#    byte, and territory is NOT tinted on the minimap. The brief this was
#    implemented from described `+0xD` as the owner and the column as tribe
#    territory tint; the disassembly reads the same field the terrain renderer
#    gathers per corner alongside altitude and relief (0x004887d0), and the
#    flat branch's fixed column 0x40 is exactly the flat-ground light column.
#    The footage agrees: land is plain bigf0 tan/olive with tribe colour only
#    ever appearing as OBJECT DOTS, never as a wash over ground.
#
# There is no fog term here because this project has no fog of war yet. The
# engine's is `if (byte[0x87e340] & 4) and !(cell[0] & 8) -> near-black`.
const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const TerrainMaterial = preload("res://render/TerrainMaterial.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")

# Row bases into bigf0, from the literal displacements at 0x0042bff0. Read from
# the converter's manifest so a converter change cannot silently disagree,
# exactly like TerrainMaterial.bigfade_axes.
const SEA_ROW := 120        # 0x78, the `+ 0x7840` displacement's high half
const LAND_ROW := 140       # 0x8c
const MAX_ROW := 1151       # 0x47f, the clamp — and bigf0's last row
const FLAT_U := 64          # 0x40, the `+ 0x7840` displacement's low half

# --- THE OBJECT DOTS ---------------------------------------------------------
#
# 0x0042bbe0 walks the object list at `DAT_008788bc` (next pointer at obj+0x04)
# and dispatches on obj+0x2a through the jump table at 0x42bfb8, indexed by the
# bytes at 0x42bfcc = `00 01 04 04 04 02 04 04 04 03`. Only four arms draw:
#
#   +0x2a = 1  person    2x2 in the tribe colour, or 1 px in 0xbf if unowned
#   +0x2a = 2  building  2x2 in the tribe colour
#   +0x2a = 6  subtype 2 1 px in the near-black index
#   +0x2a = 10 subtype 8 a sprite from bank 0x5a7d50 index 0x3b
#
# WHICH ID SPACE +0x2a AND +0x2b ARE. They are the LEVEL RECORD's category (+4)
# and model (+3) — not a separate runtime enum, and not pop.h's THING types,
# which is what the numbers 1/2/6/10 invite you to assume. The proof is in the
# level data rather than in the shape of the code: the engine's shaman test is
# `+0x2a == 1 && +0x2b == 7`, and levl2001 holds exactly two records at
# (category 1, model 7) — our shaman and the enemy's. Category 1 and 2 are
# LevelObjects.CAT_PERSON and CAT_BUILDING, so those arms are the obvious ones;
# category 6 is CAT_SITE, so the third arm is NOT scenery. Scenery is category
# 5, which the table sends to the do-nothing arm: TREES AND STONE HEADS DO NOT
# APPEAR ON THE MINIMAP, and the footage's land is bare of dark speckle.
# Category 6 model 2 is the GRANT half of a site marker (see LevelObjects) —
# three of them in level 1, one per prayable structure.
#
# Colours are palette indices from the table at 0x005a17a8, stride 5, whose
# bytes read `db df da 04 de / f4 f6 f2 00 f4 / ed ef ec 01 ec / e3 e5 e2 03 e2`
# for tribes 0..3. Byte +0 is the camera marker's ring (SidePanel draws that),
# +1 a person and +2 a building.
const TRIBE_RING := 0        # byte +0 of the record
const TRIBE_PERSON := 1      # byte +1  (0x005a17a9)
const TRIBE_BUILDING := 2    # byte +2  (0x005a17aa)
const TRIBE_TABLE := [
	[0xdb, 0xdf, 0xda],
	[0xf4, 0xf6, 0xf2],
	[0xed, 0xef, 0xec],
	[0xe3, 0xe5, 0xe2],
]
const UNOWNED_PERSON := 0xbf   # 0x0042bd9a, a person whose owner byte is 0xff

# The shaman's ring: person subtype 7 goes to 0x00494cf0 twice (0x0042be71),
# pass 1 in the tribe colour and pass 0 in the near-black index, at radius
# `(2 >> byte[0x884c15]) + 1`. Drawn INTO the map buffer, so unlike the camera
# marker it translates and rotates with the terrain. The two passes are a fill
# and an outline: pass 0 runs second, so it cannot be a solid disc or it would
# bury the tribe colour, and the footage shows a coloured dot with a dark rim.
# The exact blit SHAPES (banks 0x5dc / 0x5ef, indexed by radius) are NOT decoded.
#
# WHY THIS IS NOT THE ENGINE'S NUMBER. That radius is in BUFFER PIXELS, and the
# engine's map buffer is at SCREEN resolution: 0x0042b950 sizes it from
# 0x0045aa50, which returns the panel rect as 16.16 fractions of the screen —
# 300x216 at 1080p. Our texture is one texel per CELL instead, so no integer
# radius reproduces it at every resolution. Two footage measurements pin the
# reference: the camera ring is `(W >> 4) + 2` buffer pixels, which at W = 300
# predicts 20 px and measures 20 px across four frames (so the buffer really is
# rect-sized); and the shaman's own tribe-coloured fill measures 4-6 px, i.e.
# about 2 cells at that rect's 2.81 px per cell. Radius 1 is the cell-space
# marker closest to it — a 3-cell-wide mark, coloured centre, dark rim.
const SHAMAN_RADIUS := 1


static func row_for(gy: int) -> int:
	# Grid y=0 draws at the BOTTOM: the engine's rasteriser starts at row H-1
	# and steps back by 2*W per row (0x0042c12f), so image row 0 is the highest
	# grid y. Main.minimap_row delegates here so the convention has one home.
	return PopWorld.SIZE - 1 - gy


# --- Loading the two converted tables ----------------------------------------
static var _bigfade: Image = null
static var _palette: Image = null
static var _loaded_theme := ""
static var _near_black := 160

# The two tables as RAW RGB BYTES. Going through Image.get_pixel per cell cost
# 360 ms for one 128x128 build — and this runs on every chunk rebuild, so every
# sculpt paid it. Indexing a PackedByteArray instead is the same arithmetic
# without a Color allocation per texel.
static var _big_rgb := PackedByteArray()
static var _big_w := 0
# bigf0's raw palette INDEX per texel (the converter's alpha channel), kept for
# the planet overview, which shades by index through fade0 rather than by RGB.
static var _big_idx := PackedByteArray()
static var _pal_rgb := PackedByteArray()

const MANIFEST := "res://gamedata/landscape/bigfade.json"


static func load_theme(theme: String) -> bool:
	if _loaded_theme == theme and _bigfade != null:
		return true
	_bigfade = _load_image(TerrainMaterial.bigfade_path(theme))
	_palette = _load_image(_palette_path(theme))
	_near_black = _theme_manifest(theme).get("near_black_index", 160)
	_big_rgb = PackedByteArray()
	_big_idx = PackedByteArray()
	_pal_rgb = PackedByteArray()
	_big_w = 0
	if _bigfade != null:
		if _bigfade.get_format() == Image.FORMAT_RGBA8:
			var raw := _bigfade.get_data()
			_big_idx.resize(raw.size() >> 2)
			for i in range(_big_idx.size()):
				_big_idx[i] = raw[i * 4 + 3]
		# RGB8 so a texel is exactly 3 bytes. bigf0's alpha is the raw palette
		# INDEX (convert_bigfade.py), which the terrain shader wants and this
		# does not — dropping it here is deliberate, not a lossy convert.
		_bigfade.convert(Image.FORMAT_RGB8)
		_big_rgb = _bigfade.get_data()
		_big_w = _bigfade.get_width()
	if _palette != null:
		_palette.convert(Image.FORMAT_RGB8)
		_pal_rgb = _palette.get_data()
	_loaded_theme = theme if _bigfade != null else ""
	return _bigfade != null


# The converter's per-theme entry. `near_black_index` is per-theme because the
# palette is: every theme resolves "nearest to black" to its own index.
static func _theme_manifest(theme: String) -> Dictionary:
	if not FileAccess.file_exists(MANIFEST):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST))
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	var themes = parsed.get("themes", {})
	if typeof(themes) != TYPE_DICTIONARY:
		return {}
	var entry = themes.get(theme, {})
	return entry if typeof(entry) == TYPE_DICTIONARY else {}


static func _palette_path(theme: String) -> String:
	return "res://gamedata/landscape/palette_%s.png" % theme


# Converted assets are NOT importable — Godot's import pipeline only runs in the
# editor, so a CLI run cannot `load()` these. CLAUDE.md, "Things that have
# bitten us".
static func _load_image(path: String) -> Image:
	if not FileAccess.file_exists(path):
		return null
	return Image.load_from_file(path)


static func available() -> bool:
	return _bigfade != null


# A raw palette index -> colour. Falls back to magenta so a missing palette is
# visible rather than silently black.
static func palette_colour(index: int) -> Color:
	if _pal_rgb.size() < 768:
		return Color.MAGENTA
	var o := clampi(index, 0, 255) * 3
	return Color8(_pal_rgb[o], _pal_rgb[o + 1], _pal_rgb[o + 2])


static func near_black() -> Color:
	# 0x00884c8d. Reconstructed as nearest-to-black by the converter — the byte
	# is bulk-filled in the engine (49 references, not one store), so this is
	# the one constant here that is not read straight out of an instruction.
	# STILL TO DECODE: whatever writes that block.
	return palette_colour(_near_black)


# --- The terrain layer -------------------------------------------------------
#
# One texel per SIM CELL. Returns null when bigf0 has not been converted, so the
# caller can keep its own fallback ramp.
# `relief` is the field Main has already built for the terrain shader — the
# SAME cell+0xA this branches on. Passing it in turns the 9-sample relief
# lookup per cell into one texel read, which is most of this loop's cost; it is
# optional because the ramp path leaves relief_img null.
static func build_terrain(world, relief: Image = null) -> Image:
	if _big_rgb.is_empty():
		return null
	var n: int = PopWorld.SIZE
	var rel := PackedByteArray()
	if relief != null and relief.get_width() == n and relief.get_height() == n:
		var r := relief.duplicate() as Image
		r.convert(Image.FORMAT_R8)
		rel = r.get_data()
	var buf := PackedByteArray()
	buf.resize(n * n * 3)
	for y in range(n):
		var base := row_for(y) * n * 3
		var rrow := y * n
		for x in range(n):
			_blit_cell(world, x, y, buf, base + x * 3,
				-1 if rel.is_empty() else rel[rrow + x])
	return Image.create_from_data(n, n, false, Image.FORMAT_RGB8, buf)


# Repaint only the cells an edit could have moved, into the cached terrain
# layer. ONE RING WIDER THAN THE EDIT, for the same reason
# GlobeMesh.update_relief_region is: the branch reads cell+0xA, which is
# computed from a 3x3, so moving one altitude changes its neighbours' colours
# too. Both axes wrap — the world is a torus and that is never optional.
static func update_terrain_region(world, img: Image,
		gx: int, gy: int, radius: int) -> void:
	if img == null or _big_rgb.is_empty():
		return
	var n: int = PopWorld.SIZE
	var buf := PackedByteArray()
	buf.resize(3)
	for dy in range(-radius - 1, radius + 2):
		for dx in range(-radius - 1, radius + 2):
			var x := PopWorld.wrapc(gx + dx)
			var y := PopWorld.wrapc(gy + dy)
			_blit_cell(world, x, y, buf, 0)
			img.set_pixel(x, row_for(y),
				Color8(buf[0], buf[1], buf[2]))


# Repaint EXACTLY the cells whose colour can have moved, from the world's own
# changed-cell lists (World.take_changed_cells / take_burn_changed_cells, which
# Main._drain_terrain_changes already drains for the chunk rebuild and the
# relief texture). A cell's colour reads its altitude, its relief byte (a 3x3 of
# altitudes, or its burn byte) and its light (itself, x+1 and y+1), so the
# footprint is the 3x3 round every altitude that moved plus every burn byte that
# moved — the same set GlobeMesh.update_relief_cells refreshes.
#
# This replaced update_terrain_region from Main._mark_dirty, which repainted a
# (2r+3)^2 square per CALL whether or not those cells had moved — 1.5-2.5 ms a
# call, twice a turn under Land Bridge — and could not see writers that never
# call _mark_dirty (a building re-levelling its footprint left the map stale).
# `relief` is the relief image those same lists just refreshed: with it, the
# open-sea test is one texel read instead of nine altitude lookups. Pass null
# to compute it from the world. test_minimap_terrain holds the result equal to
# a full rebuild.
static func update_terrain_cells(world, img: Image, alt_cells: PackedInt32Array,
		burn_cells := PackedInt32Array(), relief: Image = null) -> int:
	if img == null or _big_rgb.is_empty():
		return 0
	var size: int = PopWorld.SIZE
	var seen := {}
	for i in alt_cells:
		@warning_ignore("integer_division")
		var y: int = i / size
		var x: int = i - y * size
		for dy in range(-1, 2):
			var wy := posmod(y + dy, size)
			for dx in range(-1, 2):
				seen[wy * size + posmod(x + dx, size)] = true
	for i in burn_cells:
		seen[i] = true
	var buf := PackedByteArray()
	buf.resize(3)
	var use_relief := relief != null and relief.get_width() == size \
		and relief.get_height() == size
	for k in seen:
		@warning_ignore("integer_division")
		var y: int = k / size
		var x: int = k - y * size
		_blit_cell(world, x, y, buf, 0,
			relief.get_pixel(x, y).r8 if use_relief else -1)
		img.set_pixel(x, row_for(y), Color8(buf[0], buf[1], buf[2]))
	return seen.size()


# Repaint exactly the cells a reveal just explored (World.take_fog_revealed).
# `relief` is the same optional shortcut update_terrain_cells takes.
static func update_fog_cells(world, img: Image, cells: PackedInt32Array,
		relief: Image = null) -> void:
	if img == null or _big_rgb.is_empty():
		return
	var size: int = PopWorld.SIZE
	var buf := PackedByteArray()
	buf.resize(3)
	var use_relief := relief != null and relief.get_width() == size \
		and relief.get_height() == size
	for k in cells:
		@warning_ignore("integer_division")
		var y: int = k / size
		var x: int = k - y * size
		_blit_cell(world, x, y, buf, 0,
			relief.get_pixel(x, y).r8 if use_relief else -1)
		img.set_pixel(x, row_for(y), Color8(buf[0], buf[1], buf[2]))


# The engine's per-cell choice, writing three bytes at `out`.
static func _blit_cell(world, x: int, y: int,
		buf: PackedByteArray, out: int, relief := -1) -> void:
	# FOG: an unexplored cell is one flat index, [0x89c6f5] (popTB 0x884c8d, the
	# reconstructed near-black), instead of the bigf0 lookup — D3D FUN_004206e0
	# 0x4207b2; visibility.md §4.3.
	if world.fog_hides(x, y):
		var nb := near_black()
		buf[out] = nb.r8
		buf[out + 1] = nb.g8
		buf[out + 2] = nb.b8
		return
	var alt: int = world.get_alt(x, y)
	var o: int
	# cell+0xA == 0 is open sea and nothing else: cell_relief_at clamps any
	# neighbourhood containing land up to RELIEF_MIN = 1, so a flat inland
	# plateau does NOT fall into this branch.
	if (GlobeMesh.cell_relief_at(world, x, y) if relief < 0 else relief) == 0:
		o = (clampi(alt + SEA_ROW, 0, MAX_ROW) * _big_w + FLAT_U) * 3
	else:
		var light: int = clampi(GlobeMesh.cell_light_at(world, x, y), 0, 255)
		o = (mini(alt + LAND_ROW, MAX_ROW) * _big_w + light) * 3
	buf[out] = _big_rgb[o]
	buf[out + 1] = _big_rgb[o + 1]
	buf[out + 2] = _big_rgb[o + 2]


# The same per-cell choice, but returning bigf0's PALETTE INDEX instead of the
# RGB it resolves to (-1 without the converted table). The planet overview
# shades by index (`fade0[row][index]`), and snapping an RGB back to "the"
# index would be ambiguous wherever a palette repeats a colour.
#
# `open_sea_row` >= 0 selects the TERRAIN's open-sea rule instead of the
# minimap's: a fixed row (bigf0 row 75, `bigfade_open_sea_row`, 0x4be8ea) with
# no altitude term — the ground-tile cache the planet overview samples is built
# by the terrain's tile builder, whose water is not the minimap's (row alt+120).
static func cell_index(world, x: int, y: int, relief := -1,
		open_sea_row := -1) -> int:
	if _big_idx.is_empty():
		return -1
	var alt: int = world.get_alt(x, y)
	var o: int
	if (GlobeMesh.cell_relief_at(world, x, y) if relief < 0 else relief) == 0:
		if open_sea_row >= 0:
			o = clampi(open_sea_row, 0, MAX_ROW) * _big_w + FLAT_U
		else:
			o = clampi(alt + SEA_ROW, 0, MAX_ROW) * _big_w + FLAT_U
	else:
		var light: int = clampi(GlobeMesh.cell_light_at(world, x, y), 0, 255)
		o = mini(alt + LAND_ROW, MAX_ROW) * _big_w + light
	return _big_idx[o]


# The readable form of the same rule, for tests and single lookups.
static func cell_colour(world, x: int, y: int) -> Color:
	var buf := PackedByteArray()
	buf.resize(3)
	_blit_cell(world, x, y, buf, 0)
	return Color8(buf[0], buf[1], buf[2])


# --- The dots ----------------------------------------------------------------
#
# Plotted into the TEXTURE, not onto the panel, because the engine plots them
# into the map buffer BEFORE the rotate-blit — so they translate and rotate with
# the terrain. SidePanel's shader already applies that transform to this texture.
#
# The engine's dot position is camera-relative and wraps:
#
#     X = ((ox + 0x80 - camx) & 0xff) * W >> 8
#     Y = H - ((((oy - camy) + 0x86) & 0xff) * H >> 8)
#
# (0x0042be06..0x0042be63; note the y axis is FLIPPED and biased 0x86, not
# 0x80.) That whole expression is the camera centring, which our texture does
# NOT bake in — it is absolute world space and the shader centres it. Writing a
# camera-relative formula into an absolute-space texture would double the
# transform, so a dot goes at its own cell, through the same `row_for` the
# terrain uses. That is what keeps a dot on top of its own island.
static func draw_dots(img: Image, units: Array, level_objects: Array,
		world = null, unit_shown: Callable = Callable()) -> void:
	if img == null:
		return
	# FOG (`world` given and its fog on): nothing on an unexplored cell is
	# plotted, any owner (FUN_004202d0 0x4203d3; the overlay lists skip it
	# too, and an enemy shaman's circle with them) — visibility.md §4.3.
	var fog: bool = world != null and bool(world.fog_on)
	# Buildings and site markers first, so a unit standing on one still shows.
	for o in level_objects:
		var cat: int = int(o["cat"])
		if fog and world.fog_hides(int(o["x"]), int(o["y"])):
			continue
		if cat == LevelObjects.CAT_BUILDING:
			# The engine leaves its 1px/2x2 flag UNINITIALISED on this arm
			# (0x0042bdaa sets the colour and falls through), so a real
			# building's dot size is whatever the previously drawn object left
			# behind. We draw the 2x2 it plainly intends — a deliberate
			# departure under CLAUDE.md rule 5, not an oversight.
			_dot2(img, int(o["x"]), int(o["y"]),
				tribe_colour(int(o["owner"]), TRIBE_BUILDING))
		elif cat == LevelObjects.CAT_SITE and int(o["type"]) == 2:
			_dot1(img, int(o["x"]), int(o["y"]), near_black())
	for u in units:
		if fog and world.fog_hides(int(u["gx"]), int(u["gy"])):
			continue
		var owner: int = int(u.get("owner", 0))
		# FUN_004f1370 / FUN_004f1280: the radar (a manned guard tower's
		# coverage) and the spy cloak. Shaman circles are a separate routine
		# (FUN_0041efb0) that only the fog gates, so they are not asked.
		if unit_shown.is_valid() and String(u.get("kind", "")) != "shaman" \
				and not bool(unit_shown.call(u)):
			continue
		if String(u.get("kind", "")) == "shaman":
			shaman_ring(img, int(u["gx"]), int(u["gy"]), owner)
		elif owner < 0 or owner >= TRIBE_TABLE.size():
			_dot1(img, int(u["gx"]), int(u["gy"]),
				palette_colour(UNOWNED_PERSON))
		else:
			_dot2(img, int(u["gx"]), int(u["gy"]),
				tribe_colour(owner, TRIBE_PERSON))


static func tribe_colour(owner: int, which: int) -> Color:
	if owner < 0 or owner >= TRIBE_TABLE.size():
		return palette_colour(UNOWNED_PERSON)
	return palette_colour(TRIBE_TABLE[owner][which])


# A filled disc in the tribe colour with a one-pixel rim in near-black, at the
# shaman's own cell. Wraps, like everything else on a torus.
static func shaman_ring(img: Image, gx: int, gy: int, owner: int) -> void:
	var fill := tribe_colour(owner, TRIBE_PERSON)
	var rim := near_black()
	var r := SHAMAN_RADIUS
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			var d2 := dx * dx + dy * dy
			if d2 > r * r:
				continue
			# The rim is the outermost ring of the disc — pass 0 runs after
			# pass 1 in the engine, so the dark colour lands on top.
			var edge := d2 > (r - 1) * (r - 1)
			_plot(img, gx + dx, gy + dy, rim if edge else fill)


static func _dot1(img: Image, gx: int, gy: int, c: Color) -> void:
	_plot(img, gx, gy, c)


# The engine's 2x2 grows in +x and +y from the plotted pixel (0x0042bf26
# onward: (X,Y), (X+1,Y+1), (X,Y+1), (X+1,Y)).
static func _dot2(img: Image, gx: int, gy: int, c: Color) -> void:
	for dy in range(2):
		for dx in range(2):
			_plot(img, gx + dx, gy - dy, c)


# Grid -> texel, wrapping both axes. y grows UP the image, so a +y neighbour is
# a row EARLIER: `row_for` already negates, and going through it keeps that in
# one place.
static func _plot(img: Image, gx: int, gy: int, c: Color) -> void:
	img.set_pixel(PopWorld.wrapc(gx), row_for(PopWorld.wrapc(gy)), c)


# THE MELEE MARK — the third arm of the dot pass (D3D 0x4204de..0x4205e3,
# popTB 0x42bdee..0x42bef3): an object of category 10 model 8 (the MELEE
# thing, created by FUN_0051de60) blits hfx sprite 0x3b (59, crossed swords,
# `gamedata/ui_chrome/minimap_melee.png`) 1:1 into the map buffer, centred on
# its cell (`x - (w >> 1)`, `y - (h >> 1)`), only while the INPUT turn counter
# has bit 2 set (`test [0x89d184], 4`: four 83 ms turns on, four off). The
# buffer is the element's W screen px across 128 cells, so one sprite pixel is
# 128 / W of our texels; the blit is nearest, colour-keyed.
static func melee_mark_scale(screen_w: int) -> float:
	var w := maxi(1, (100 * screen_w) / 640)          # element 24 is 100 wide
	return 128.0 / float(w)


static func melee_blink_on(input_turns: int) -> bool:
	return (input_turns & 4) != 0


static func draw_melee_marks(img: Image, cells: Array, sprite: Image, scale: float,
		world = null) -> void:
	if img == null or sprite == null or cells.is_empty():
		return
	var fog: bool = world != null and bool(world.fog_on)
	var sw := sprite.get_width()
	var sh := sprite.get_height()
	var tw := maxi(1, roundi(sw * scale))
	var th := maxi(1, roundi(sh * scale))
	for c in cells:
		var gx := int(c.x)
		var gy := int(c.y)
		if fog and world.fog_hides(gx, gy):
			continue
		var x0 := gx - (tw >> 1)
		var r0 := row_for(PopWorld.wrapc(gy)) - (th >> 1)
		for ty in range(th):
			for tx in range(tw):
				var px := sprite.get_pixel(mini(sw - 1, int(tx / scale)), mini(sh - 1, int(ty / scale)))
				if px.a < 0.5:
					continue
				img.set_pixel(PopWorld.wrapc(x0 + tx), PopWorld.wrapc(r0 + ty), Color(px, 1.0))
