extends RefCounted
#
# THE GROUND MARKERS — the pale wash the original lays on the cells of a drag
# selection, a building being placed and a site the player has planned.
#
# One mechanism for all of them, decoded from D3DPopTB.exe; the full write-up,
# with every address and its confidence, is docs/formats/ground-markers.md.
#
#   * A marker is FLAG BITS in the cell record's first dword (0x8a03e4 +
#     16*i): 0x80 planned footprint, 0x100 blocked, 0x400 a planned site,
#     0x800 the entrance arrow, 0x1000 the drag region (names from the
#     Multiverse Populous.dll: TEMP_SHAPE, SHAPE_ERROR, SHAPE_IDX,
#     TEMP_SHAPE_ENTRANCE, PLAYER_DRAGGED).
#   * The terrain quad emitter FUN_0046d070 hands a flagged cell to the marker
#     drawer FUN_00474ba0 with a MASK (0x46d8cd..0x46d92c), which tests the
#     four orthogonal neighbours against it, then the four diagonals, and
#     picks one of nine pieces plus a quarter turn — marching squares. The
#     table is `PlacementMarker.case_tile`, pinned by test_placement_marker.
#   * The pieces are BL320 tiles whose bytes are AL0-block|opacity pairs, not
#     colours (table 0x005d2910, blit FUN_0042fb30): an alpha MASK in the
#     theme's AL0 near-white. Straight edges fade 0 -> ~6/15 over 12 of 32
#     texels and an OUTSIDE CORNER IS A QUARTER-CIRCLE FADE, which is where
#     the rounded corners come from. `tools/convert_landscape.py` emits the
#     masks as gamedata/landscape/marker_alpha.png and the colours as
#     markers.json.
#   * The piece is drawn as a translucent copy of the cell's two ground
#     triangles (FUN_0046eb80), UVs inset half a texel (0x46a7e7: 0.5 and -0.5
#     texel at 0x5dd324/0x5dd32c), alpha-blended over the ground in the 8-bit
#     frame buffer. Planned and drag pieces carry shade 0x20 = white (no
#     modulation); a blocked piece is remapped from row 8 to row 6 and its
#     vertices set to 0xffff2020 (0x47500e..0x47506c).
#
# Here the terrain shader draws it (the `marker_*` block in terrain.gdshader):
# this module keeps the per-cell flags, runs the engine's case selection on the
# CPU and writes one 128x128 texel per cell — R the piece's layer in the strip,
# G its quarter turn, B its tint, A whether anything is drawn. The shader then
# does exactly what the engine's poly does, on the ground's own fragments, so
# the wash lies on the cells, hills in front hide it and people stand over it.
#
# THE CELL FLAG 0x1000 (ME_FLAGS_PLAYER_DRAGGED) IS DRAWN BY NOBODY. The
# retail exe carries the drawing half — 0x1000 is in the emitter's gate
# (`test eax, 0x2001c80` at 0x46d8d0) and the drawer has a style for it
# (`test esi, 0x1000` at 0x474ef5: no tile offset, BL320 row 0, a set of its
# own whose isolated piece differs from row 6's) — but neither emitter arm
# dispatches it (the arms are 0x880 and 0x400 and nothing else, 0x46d8cd..
# 0x46d92c; the Multiverse DLL's copy at 0x1007f661 likewise) and nothing in
# the exe writes the bit (ground-markers.md §4, a closed search). The retail
# drag-select is the BAND instead — a mesh, never the cell array (§12, the
# `drag_*` block in terrain.gdshader) — and that is Faithful's only drag
# region (Settings.LOOK_FAITHFUL `drag_region = "band"`). The 0x1000 path here
# is OURS: an Ascension look option (`--gfx drag_region=cells`, the
# "Drag region" row of ui/LookRows.gd) that draws the drawer's unused style.
# Since no binary dispatches it, where its arm sits is our choice: after
# 0x880 / 0x400, so a preview or a planned site keeps its own style.

const PM = preload("res://render/PlacementMarker.gd")
const PopWorld = preload("res://sim/World.gd")

const F_PLANNED := 0x80
const F_BLOCKED := 0x100
const F_PLOT := 0x400
const F_ANCHOR := 0x800
const F_DRAG := 0x1000
# 0x46d8d0: what reaches the drawer at all (0x2000000 is in it too; its arm
# does not exist either, and nothing here sets it).
const GATE := 0x2001c80

const STRIP_PATH := "res://gamedata/landscape/marker_alpha.png"
const JSON_PATH := "res://gamedata/landscape/markers.json"
const TILE := 32
# The converter's strip order (markers.json "tiles"). Kept literal so the case
# logic is testable without the converted art; test_ground_markers checks the
# two agree.
const TILES := [0, 1, 2, 3, 4, 5, 6, 7, 15,
	48, 49, 50, 51, 52, 53, 54, 55, 63, 242,
	23, 31]          # the drag band's edge strip and corner (opcode 0x1c)
const TILE_ANCHOR := 0xf2

# B channel: 0 = shade 0x20 (white, unmodulated), 1 = 0xffff2020.
const TINT_PLAIN := 0
const TINT_RED := 1

const SIZE := PopWorld.SIZE

var flags := PackedInt32Array()
var anchor_orient := 0            # the build slot record's +0x0a, 0..3
var _cells := PackedByteArray()   # SIZE*SIZE*4, the texture's bytes
var _img: Image = null
var tex: ImageTexture = null
var _dirty := {}                  # cell index -> true, flags changed there
var _drawn := 0                   # cells currently drawing something
var _drag_cells := PackedInt32Array()


func _init() -> void:
	flags.resize(SIZE * SIZE)
	_cells.resize(SIZE * SIZE * 4)
	_img = Image.create_from_data(SIZE, SIZE, false, Image.FORMAT_RGBA8, _cells)
	tex = ImageTexture.create_from_image(_img)


static func idx(x: int, y: int) -> int:
	return PopWorld.wrapc(y) * SIZE + PopWorld.wrapc(x)


static func layer_of(tile: int) -> int:
	return TILES.find(tile)


# --- flags --------------------------------------------------------------------

func set_bits(x: int, y: int, bits: int) -> void:
	var i := idx(x, y)
	if (flags[i] | bits) != flags[i]:
		flags[i] |= bits
		_dirty[i] = true


func clear_bits(x: int, y: int, bits: int) -> void:
	var i := idx(x, y)
	if (flags[i] & bits) != 0:
		flags[i] &= ~bits
		_dirty[i] = true


func flags_at(x: int, y: int) -> int:
	return flags[idx(x, y)]


# The drag region: the whole rectangle from (x0, y0), w x h cells, wrapping.
# Clears the previous one. There is no engine writer to follow (see the
# header), so this is the natural one: the cells inside the rectangle carry
# 0x1000 and nothing else does.
func set_drag_rect(x0: int, y0: int, w: int, h: int) -> void:
	var want := {}
	for dy in range(maxi(h, 0)):
		for dx in range(maxi(w, 0)):
			want[idx(x0 + dx, y0 + dy)] = true
	for i in _drag_cells:
		if not want.has(i):
			flags[i] &= ~F_DRAG
			_dirty[i] = true
	var keep := PackedInt32Array()
	for i in want:
		if (flags[i] & F_DRAG) == 0:
			flags[i] |= F_DRAG
			_dirty[i] = true
		keep.append(i)
	_drag_cells = keep


func clear_drag() -> void:
	set_drag_rect(0, 0, 0, 0)


func drag_cells() -> PackedInt32Array:
	return _drag_cells


# --- the engine's dispatch and case selection --------------------------------

# FUN_0046d070 0x46d8cd..0x46d92c: which mask a cell's quad hands the drawer,
# or 0 for none. The 0x400 arm's owner check (0x46d903) is the caller's job —
# only the local player's own sites ever get the bit here.
static func mask_for(f: int) -> int:
	if (f & GATE) == 0:
		return 0
	if (f & 0x880) != 0:
		return f & 0x180
	if (f & F_PLOT) != 0:
		return F_PLOT
	if (f & F_DRAG) != 0:
		return F_DRAG          # OURS: the Ascension `cells` style's arm (header)
	return 0


# FUN_00474ba0's tile offset for a mask (0x474ef5..0x474f1a), before the D3D
# build's blocked remap.
static func style_offset(mask: int) -> int:
	if mask & F_DRAG:
		return 0
	if mask & F_PLOT:
		return 0x30
	if mask & F_BLOCKED:
		return 0x40
	if mask & F_PLANNED:
		return 0x30
	return 0


# Missing-neighbour masks for cell (x, y) against `mask`, in the drawer's bit
# order: orth 1 (x,y-1), 2 (x+1,y), 4 (x,y+1), 8 (x-1,y); diag 0x10 (-x-y),
# 0x20 (+x-y), 0x40 (-x+y), 0x80 (+x+y). Diagonals only when all four
# orthogonals are present, exactly as the engine reads them.
func masks_at(x: int, y: int, mask: int) -> Array:
	var orth := 0
	if (flags[idx(x, y - 1)] & mask) == 0:
		orth |= 1
	if (flags[idx(x + 1, y)] & mask) == 0:
		orth |= 2
	if (flags[idx(x, y + 1)] & mask) == 0:
		orth |= 4
	if (flags[idx(x - 1, y)] & mask) == 0:
		orth |= 8
	var diag := 0
	if orth == 0:
		if (flags[idx(x - 1, y - 1)] & mask) == 0:
			diag |= 0x10
		if (flags[idx(x + 1, y - 1)] & mask) == 0:
			diag |= 0x20
		if (flags[idx(x - 1, y + 1)] & mask) == 0:
			diag |= 0x40
		if (flags[idx(x + 1, y + 1)] & mask) == 0:
			diag |= 0x80
	return [orth, diag]


# What cell (x, y) draws: [bl320_tile, quarter_turn, tint], or [] for nothing.
func piece_at(x: int, y: int) -> Array:
	var f := flags[idx(x, y)]
	var mask := mask_for(f)
	if mask == 0 and (f & 0x880) == 0:
		return []
	if f & F_ANCHOR:
		# The arrow INSTEAD of the outline piece (0x474f1d).
		return [TILE_ANCHOR, PM.anchor_rotation(anchor_orient), TINT_PLAIN]
	var m := masks_at(x, y, mask)
	var tr: Array = PM.case_tile(int(m[0]), int(m[1]))
	var tile: int = int(tr[0]) + style_offset(mask)
	var tint := TINT_PLAIN
	if tile >= 0x40 and tile < 0x50:
		tile -= 0x10           # 0x47500e: the D3D build draws row 6, tinted
		tint = TINT_RED
	return [tile, int(tr[1]), tint]


# --- the texture -----------------------------------------------------------------

# Recompute every cell whose own flags or any neighbour's changed, and push the
# texture. Returns true if anything moved. Cheap: a drag touches its rectangle
# and a one-cell ring, not the world.
func update() -> bool:
	if _dirty.is_empty():
		return false
	var touched := {}
	for i in _dirty:
		var x: int = i % SIZE
		var y: int = i / SIZE
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				touched[idx(x + dx, y + dy)] = true
	_dirty.clear()
	var changed := false
	for i in touched:
		var x: int = i % SIZE
		var y: int = i / SIZE
		var p := piece_at(x, y)
		var o: int = i * 4
		var was_drawn := _cells[o + 3] != 0
		var r := 0
		var g := 0
		var b := 0
		var a := 0
		if not p.is_empty():
			r = layer_of(int(p[0]))
			g = int(p[1]) & 3
			b = int(p[2])
			a = 255 if r >= 0 else 0
			r = maxi(r, 0)
		if _cells[o] != r or _cells[o + 1] != g or _cells[o + 2] != b \
				or _cells[o + 3] != a:
			_cells[o] = r
			_cells[o + 1] = g
			_cells[o + 2] = b
			_cells[o + 3] = a
			changed = true
		if was_drawn != (a != 0):
			_drawn += 1 if a != 0 else -1
	if changed:
		_img.set_data(SIZE, SIZE, false, Image.FORMAT_RGBA8, _cells)
		tex.update(_img)
	return changed


func any_drawn() -> bool:
	return _drawn > 0


# The texel bytes of cell (x, y), for tests: [layer, turn, tint, alpha].
func texel(x: int, y: int) -> Array:
	var o := idx(x, y) * 4
	return [_cells[o], _cells[o + 1], _cells[o + 2], _cells[o + 3]]


# --- the converted art -----------------------------------------------------------

static var _strip: ImageTexture = null
static var _json = null


static func strip_texture() -> ImageTexture:
	if _strip != null:
		return _strip
	if not FileAccess.file_exists(STRIP_PATH):
		push_warning("Missing %s — run tools/convert_landscape.py" % STRIP_PATH)
		return null
	var img := Image.load_from_file(STRIP_PATH)
	if img == null:
		return null
	img.convert(Image.FORMAT_RGBA8)
	_strip = ImageTexture.create_from_image(img)
	return _strip


static func meta():
	if _json != null:
		return _json
	if not FileAccess.file_exists(JSON_PATH):
		return null
	_json = JSON.parse_string(FileAccess.get_file_as_string(JSON_PATH))
	return _json


# The theme's AL0 block-2 colour (every marker piece's block), 0..1 sRGB.
static func theme_colour(theme: String) -> Color:
	var m = meta()
	if m != null and m.has("colours") and m["colours"].has(theme):
		var c: Array = m["colours"][theme]["2"]
		return Color(float(c[0]) / 255.0, float(c[1]) / 255.0, float(c[2]) / 255.0)
	return Color(229.0 / 255.0, 220.0 / 255.0, 214.0 / 255.0)


# The colour the marker texel actually HOLDS, 0..1. The tiles live in the
# device's alpha texture format `+0x1da8`, which FUN_005218d0 picks as
# A4R4G4B4 whenever the device can alpha-blend (or alpha-test) and enumerates
# a 4444 format (`[0xafc2e8]`, the R=G=B=A=4 entry FUN_00521220 finds in the
# format list), A1R5G5B5 only if it has no 4444 (DECODED, ground-markers.md
# section 5). The blit FUN_0042fb30 writes `rgb >> (8 - 4)`, so the AL0 colour
# keeps its top four bits and samples back as n/15: (229,220,214) -> (238,221,221).
static func surface_colour(theme: String) -> Color:
	var c := theme_colour(theme)
	return Color(float(c.r8 >> 4) / 15.0, float(c.g8 >> 4) / 15.0, float(c.b8 >> 4) / 15.0)


# Wire the shader's marker block to this grid.
func bind(mat: ShaderMaterial, theme: String) -> bool:
	var strip := strip_texture()
	if strip == null or mat == null:
		return false
	mat.set_shader_parameter("marker_sheet", strip)
	mat.set_shader_parameter("marker_layers", float(TILES.size()))
	mat.set_shader_parameter("marker_fill_layer", float(layer_of(15)))
	mat.set_shader_parameter("drag_edge_layer", float(layer_of(23)))
	mat.set_shader_parameter("drag_corner_layer", float(layer_of(31)))
	mat.set_shader_parameter("marker_cells", tex)
	var c := surface_colour(theme)
	mat.set_shader_parameter("marker_rgb", Vector3(c.r, c.g, c.b))
	mat.set_shader_parameter("marker_on", any_drawn())
	return true
