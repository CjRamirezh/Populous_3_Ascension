extends CanvasLayer
#
# THE PLANET OVERVIEW — the original's globe view, toggled by the panel's
# mini-globe button (NOT a fifth zoom stage; the ladder ends at overhead).
#
# DECODED 2026-10-20/21 (docs/engine/globe-renderer.md, popTB.exe): there is NO
# 3D SPHERE. The overview is the flat 128x128 torus around a FOCUS cell, bent
# onto a disc by a rational map and Gouraud-shaded in screen space. This file
# is that renderer; the previous one (a lit sphere with a night-side floor and
# billboarded gold icons lifted off the surface) was built on the wrong
# renderer and is gone.
#
#   projection  FUN_004d3900   a cell at grid offset d from the focus lands
#                              d * 2Rc / (|d|^2 + c^2) px from the disc centre,
#                              grid +y UP, c = 40 cells, cells further than 40
#                              not drawn, NO rotation: grid-north is up. The
#                              view "orbits" by panning the focus.
#   shade       0x4d4040       per vertex in SCREEN space: light from the upper
#                              right + specular + rim glow, rows clamped 20..63
#                              through `fade0-<theme>`. No black night side.
#   halo        FUN_00427d10   eight filled discs in palette 0xd8..0xdf.
#   stars       FUN_004d4930   the engine's generator, seed 0x75bcd15 EVERY
#                              frame, 16 parallax layers driven by focus motion.
#   icons       0x4285b0       hfx0-0 sprites 1:1 at the projected object, NO
#               0x429370       lift, shrinking linearly in d^2 to half size at
#               0x42a430       the rim; people are small fixed-size vector
#                              shapes; trees two triangles.
#
# HOW IT COEXISTS WITH THE FLAT GAME: a CanvasLayer BELOW the HUD layer, drawn
# over the 3D world, which is switched off (Viewport.disable_3d) while the mode
# is up. The sim keeps running — icons move as units walk. Everything here is
# laid out in LOGICAL pixels (the engine's screen pixels): the layer is scaled
# by the HUD's own factor, so R = 0.4 * H, the 1:1 sprites and the fixed-size
# people are all "engine pixels" scaled by the project's UI rule.
#
# DECODED 2026-10-21b (globe-renderer.md §10, implemented here):
#   ground     the 8-texel GROUND-TILE CACHE (popTB FUN_00488920, fog twin
#              0x488cb0; `ground_texels`, held to gamedata/oracle/ground_tile.json
#              case for case). The globe samples it at 8 texels per cell, so the
#              land's grain AND the sea's magenta-brown come out of the decode.
#   rings      the ground ring 0x42a300: the armed / hovered spell's range
#              round the shaman, and a guard tower's occupant range (+ filled
#              disc, 0x42a060). There is NO selected-unit marker.
#   tint       plots, footprints and tower discs are an AL0 tint, opacity 3/15.
#   monuments  the head icon follows Worship.head_kind.
#
# INPUT AND THE SMALLER DECODES (2026-11-05, docs/engine/decodes/overview_d3d.md):
#   * the key pan is the decoded 15 cells/s (x4 fast, a fixed 0x180 a frame
#     under 20 fps) — `key_pan_step`; the D3D drag is 0x42d1f0/0x42d240/
#     0x42d380 with inertia (`drag_focus`, oracle ov_d3d_drag). The SOFTWARE
#     build has no mouse drag at all: every caller of popTB `0x4d3050` passes
#     velocity (0, 0) — entry `0x48bcf0`, the key pan `0x429db0` (callers
#     `0x4ab7f4`/`0x4ab89a` only), the jump `0x429e00`, the spin `0x427d74` —
#     so `overview_build = "poptb"` moves only by those;
#   * the plot tint is the D3D build's (the block's pure target at alpha 3/15
#     over the shaded ground, `0x42d390`), which is the Faithful look. popTB's
#     per-pixel palette snap `AL0[code][dst]` belongs to the software look
#     option only and is not reproduced there (a canvas blend cannot snap);
#     `tint_mix` keeps its arithmetic;
#   * a guard tower with no live occupant draws only the disc, at N = 2 cells
#     (FUN_004367c0 returns 0 then and FUN_0042a060 substitutes 2,
#     docs/engine/decodes/render_ui_r1.md 3);
#   * the placement PREVIEW's cells (map bit 0x80, D3D 0x41edb0 / popTB
#     0x429c30): the local tribe's tint, and a cell that also refuses the site
#     (0x100) drawn SOLID in named colour 9 (`[0x89c6fd]`, quad 0x42d5b0) on
#     every ODD input turn `[0x89d184]` — the refused cells blink;
#   * a hut's occupancy variant: `0x86/0x8a/0x8f + i`, `i = +0xa6` only when the
#     owner is the local player `[0x884c88]`, else 0 (popTB 0x428966..
#     0x4289b6); the engine adds no clamp, the capacities 3/4/5 bound it.

const TowerCoverage = preload("res://sim/TowerCoverage.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")
const PopWorld = preload("res://sim/World.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")
const MinimapPaint = preload("res://ui/MinimapPaint.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const SpyScript = preload("res://sim/Spy.gd")
const SwarmMarks = preload("res://ui/SwarmMarks.gd")
const PersonFlags = preload("res://sim/Person.gd")
const Settings = preload("res://Settings.gd")
const SHADE_SHADER := "res://render/planet_shade.gdshader"
const GHOST_SHADER := "res://render/overview_ghost.gdshader"
const CHROME_DIR := "res://gamedata/ui_chrome/"
const LANDSCAPE_DIR := "res://gamedata/landscape/"
const PANEL_JSON := "res://gamedata/panel/panel.json"
const NAMED_JSON := "res://gamedata/named_colours.json"

# --- decoded constants -------------------------------------------------------

# FUN_00427d10: `0x4d3190(pw + ((W - pw) >> 1), H >> 1, (H << 2) / 10, 0x5000)`.
# R = (H << 2) / 10 is `disc_radius` below, in the engine's integer form (a
# 0.4 fraction would round differently).
const VIEW_V := 0x5000          # the V argument; c = V / 512
const WORLD_UNITS := 512        # world units per cell
const SHADE_ROW_MIN := 20       # s clamps to 0x140000 ..
const SHADE_ROW_MAX := 63       # .. 0x3f0000
const HALO_FIRST := 0xd8        # palette entries of the eight halo discs
const HALO_RADII := [0, -1, -2, -3, -4, -6, -8, -10]   # added to R + H/48
# The shade's rim gain: popTB `0x56d2ac` 4.0; D3DPopTB `0x58f21c` 2.0 (0x42e559).
const POPTB_RIM_GAIN := 4.0
const D3D_RIM_GAIN := 2.0
const STAR_COUNT := 1000
const STAR_SEED := 0x75bcd15
const STAR_SHADES := 8
const STAR_LAYERS := 16
const STAR_PAGE := 0x4000

# The tribe colours of the overview's people and plots: byte [0x57c411 +
# tribe*4] (a palette entry) — the table at 0x57c410 reads `df dc d9 43 / f6 f4
# f1 03 / ef ec e9 13 / e6 e3 e1 33`. +1 is the person fill (used here), +3 is
# the plot quad's argument — an AL0 CODE, its blend DECODED in
# docs/engine/globe-renderer.md 10.5 (TRIBE_CODE below).
const TRIBE_FILL := [0xdc, 0xf4, 0xec, 0xe3]
const PLAYER := 0               # the human is tribe 0 (blue)

# The AL0 tint codes at 0x57c413 + tribe*4: (block << 4) | opacity. Opacity 3 of
# 15 is a ~20% wash toward the block's target colour (globe-renderer.md §10.5).
const TRIBE_CODE := [0x43, 0x03, 0x13, 0x33]
# AL0's eight fixed targets (tools/popdata.ALPHA_TARGETS); blocks 8+ are black.
const ALPHA_TARGETS := [
	[245, 49, 37], [247, 175, 0], [245, 223, 204], [0, 255, 0],
	[0, 0, 255], [251, 215, 51], [145, 105, 70], [175, 185, 255]]

# The ground-tile cache (landscape.md "The 8x8 ground-tile cache").
const TEXELS := 8               # texels per cell side
const CACHE_SIDE := 1024        # 128 cells * 8
const T_SIZE := 1152            # entries of the V -> row-slope table
const FOG_EXPLORED := 32        # F on an explored corner (fade0 row 32 = identity)
const REBUILD_MS := 250         # throttle for dirty-block rebuilds while visible

# The key pan: popTB FUN_004ab6e0 / D3D FUN_004424b0 step 0x1e00 / fps world
# units per drawn frame on each axis = 7680 units/s = 15 cells/s (512 units a
# cell), x4 with the fast key (shl ax, 2), and a FIXED 0x180 (0x600 fast) per
# frame when the measured fps is under 20 (globe-renderer.md 10 item 1).
const PAN_CELLS_PER_S := 15.0
const PAN_FAST_MULT := 4.0
const PAN_SLOW_FPS_STEP := 384.0 / 512.0    # 0x180 units, in cells, per frame under 20 fps
const PAN_SLOW_FPS := 20.0

# Named colours (FUN_00450fc0 slots): 1 = nearest (12,12,12) — the clear byte
# and the people's outline, 3 = pure green, 10 = (117,117,117).
const NC_DARK := 1
const NC_GREEN := 3
const NC_GREY := 10
# Named colour 9, (170,170,170) asked: [0x89c6fd] = 0x89c6f4 + 9, the refused
# preview cell's solid fill (0x41ee12).
const NC_PREVIEW_REFUSED := 9

# --- hfx0-0 sprite ids (0x4285b0), and the converted file each is ------------

const HUT_SMALL := 0x86         # + occupants 0..3
const HUT_MEDIUM := 0x8a        # + occupants 0..4
const HUT_LARGE := 0x8f         # + occupants 0..5
const SPR_TOWER_EMPTY := 0x78
const SPR_TEMPLE := 0xa6
const SPR_SPY_HUT := 0xa7
const SPR_WARRIOR_HUT := 0xa4
const SPR_FIREWARRIOR_HUT := 0xa5
const SPR_BOAT_HUT := 0xa8
const SPR_BALLOON_HUT := 0xa9
const SPR_VAULT := 0x79
const SPR_PRISON := 0x95
const SPR_OTHER := 0x434
const SPR_OTHER_17 := 0x43b
const SPR_BOAT := 0x7d          # + tribe
const SPR_BALLOON := 0x81       # + tribe
const SPR_TOTEM := 0x7a
const SPR_OBELISK := 0x7b
const SPR_HEAD := 0x7c
# Tower sprite by the occupant's person subtype (building 4, +0xa6 != 0).
const TOWER_BY_OCCUPANT := {2: 0xa3, 3: 0x74, 4: 0x76, 5: 0x77, 6: 0x75, 7: 0x85}
# The converted PNGs (tools/convert_ui.py -> gamedata/ui_chrome/), by hfx id.
const SPRITE_FILE := {
	0x78: "overview_tower_empty", 0x74: "overview_tower_warrior",
	0x75: "overview_tower_firewarrior", 0x76: "overview_tower_preacher",
	0x77: "overview_tower_spy", 0x85: "overview_tower_shaman",
	0xa3: "overview_guard_tower", 0xa4: "overview_warrior_hut",
	0xa5: "overview_firewarrior_hut", 0xa6: "overview_temple",
	0xa7: "overview_spy_hut", 0xa8: "overview_boat_hut",
	0xa9: "overview_balloon_hut", 0x79: "overview_vault",
	0x95: "overview_magic_prison", 0x7a: "overview_totem_pole",
	0x7b: "overview_obelisk", 0x7c: "overview_stone_head",
	0x434: "discovery_building_tower", 0x43b: "discovery_building_post",
}

var _main = null                 # Main.gd — the overview reads its live state
var _world: PopWorld = null

var focus := Vector2(64.0, 64.0)         # grid cells (the engine's [+0x18/+0x1c])
# The zoom transition [+0x20] = [0x59bc0c], 0..256 (D3DPopTB.exe; only the
# level-start sequence drives it here, render/StartCamera.gd): every point lerps
# from its globe position toward the flat-map callback 0x41d260's, FLAT_PX
# engine pixels per cell, by z/256; the shade fades toward fade0 row 32; the
# halo is not drawn and the pick refuses (globe-renderer.md sections 2 and 4).
var zoom := 0
const FLAT_PX := 18             # 0x41d260: (s16)(p - focus) * 0x12 >> 9 (zoom-IN target 0x100)
const FLAT_PX_OUT := 21         # 0x41d1e0: (s16)(p - focus) * 0x15 >> 9 (any other target)
# Which callback the globe holds: 0x41cee0 hands it 0x41d260 while the zoom
# TARGET [0x5fe404] is 0x100 (flattening, on the way out of the overview) and
# 0x41d1e0 otherwise (the zoom-out that opens it). Set by Main from the machine.
var flat_px := FLAT_PX

# WHICH BUILD'S OVERVIEW (Settings.overview_build): "d3d" — D3DPopTB.exe, the
# reference build (docs/engine/decodes/overview_d3d.md): integer blend of the
# globe toward the flat map, left-drag with inertia, right-click flies there,
# drawn as the hardware path draws it — the cache as bilinear-filtered texture
# COLOURS, the decoded vertex diffuse + specular, the rim term at D3D's gain
# 2.0, and NO halo (the D3D object stores the halo colour at +0xf8 and nothing
# reads it); "poptb" — popTB.exe's software globe (FADE rows per texel, rim
# 4.0, the eight-disc halo; left-click drops to the ground, drag without
# inertia). "d3d_vertex" (the hardware shading without the filter) is retired.
var build := "d3d"
# The D3D globe's drag (0x42d1f0 / 0x42d240 / 0x42d380), in the engine's units:
# the focus as the object's DWORD (+0x18/+0x1c, world units, never wrapped — the
# projection takes s16 of the difference), the anchor mouse (+0x3c/+0x40, engine
# pixels = our logical px), the anchor focus (+0x44/+0x48) and the velocity
# (+0x50/+0x54) the globe keeps spinning at once the button is let go.
const DRAG_GAIN := 0x320000     # 0x42d2b3: k = 0x320000 idiv R
const VEL_MAX := 0x800          # [+0x58]: every 0x42d060 call passes 0x800
var drag_on := false
var vel := Vector2i.ZERO
var _fdw := Vector2i.ZERO
var _drag_anchor_m := Vector2i.ZERO
var _drag_anchor_f := Vector2i.ZERO
var _root: Control = null
var _bg: Control = null
var _globe: ColorRect = null
var _icons: Control = null
var _ghost_ci: Control = null      # the popTB look's Ghost Army marks (R8)
var _ghost_mat: ShaderMaterial = null
var _ghost_ok := false            # the theme's ghost table is loaded
var _globe_mat: ShaderMaterial = null
var _index_tex: ImageTexture = null
# The ground-tile cache (see "The ground-tile cache, kept up to date").
var _tabs := {}                   # bigf / cliff / disp / fade / T for the theme
var _buf := PackedByteArray()     # CACHE_SIDE^2 palette indices
var _alt := PackedInt32Array()    # per cell: altitude, relief, light, explored
var _rel := PackedInt32Array()
var _lit := PackedInt32Array()
var _exp := PackedByteArray()
var _fog_built := false
var _all_dirty := true
var _dirty_src := {}              # cell index -> true, fed by mark_cells
var _job_rows: Array = []
var _job_masks := {}
var _job_fog := false
var _job_out: Array = []
var _job_mutex := Mutex.new()
var _fade_tex: ImageTexture = null
var _built_at := 0.0
var _theme := ""
var _palette := PackedColorArray()
var _named: Variant = []
var _tex_cache := {}
var _logical := Vector2(1280.0, 720.0)
var _pw := 0.0                    # side-panel width, logical px
var _k := 1.0
# The star layers' parallax offsets (the engine's [+0x5c + 4k] / [+0x9c + 4k]).
var _star_x := PackedInt32Array()
var _star_y := PackedInt32Array()
var _focus_wu := Vector2i.ZERO
var _star_dirty := true
var _star_ramp_cols: Array = []
var _star_pts: Array = []        # [Vector2, Color] built from the generator


func setup(main) -> void:
	_main = main
	_world = main.world
	layer = maxi(0, (main._ui_layer.layer if main._ui_layer != null else 1) - 1)
	_root = Control.new()
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)
	_bg = Control.new()
	_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bg.draw.connect(_draw_bg.bind(_bg))
	_root.add_child(_bg)
	_globe = ColorRect.new()
	_globe.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_globe_mat = ShaderMaterial.new()
	_globe_mat.shader = load(SHADE_SHADER)
	_globe.material = _globe_mat
	_root.add_child(_globe)
	_icons = Control.new()
	_icons.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_icons.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_icons.draw.connect(_draw_icons.bind(_icons))
	_root.add_child(_icons)
	# popTB's flag-8 marks read the frame under them, so they draw last, through
	# the ghost table, on a canvas item of their own (render/overview_ghost.gdshader).
	_ghost_ci = Control.new()
	_ghost_ci.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ghost_mat = ShaderMaterial.new()
	_ghost_mat.shader = load(GHOST_SHADER)
	_ghost_ci.material = _ghost_mat
	_ghost_ci.draw.connect(_draw_ghosts.bind(_ghost_ci))
	_root.add_child(_ghost_ci)
	_star_x.resize(STAR_LAYERS)
	_star_y.resize(STAR_LAYERS)
	visible = false


func _queue_icons() -> void:
	_icons.queue_redraw()
	if _ghost_ci != null:
		_ghost_ci.queue_redraw()


# --- Mode entry/exit ---------------------------------------------------------

func enter(_cam, focus_grid: Vector2) -> void:
	set_focus(focus_grid)
	# 0x47a930(2) seeds the globe through 0x42d060(focus, 0, 0, 0x800): no spin.
	vel = Vector2i.ZERO
	drag_on = false
	set_build(_main.settings.overview_build if _main.settings != null else "d3d")
	_load_theme()
	_rebuild_index()
	visible = true
	_main.get_viewport().disable_3d = true
	place_camera()


# Jump the focus (no parallax: the stars only move when the focus is PANNED).
func set_focus(f: Vector2) -> void:
	focus = Vector2(fposmod(f.x, float(PopWorld.SIZE)),
		fposmod(f.y, float(PopWorld.SIZE)))
	_focus_wu = _focus_to_wu()
	_fdw = _focus_wu
	if _globe_mat != null:
		_apply_focus()


func exit() -> void:
	visible = false
	drag_on = false
	set_zoom(0)
	if _main != null and _main.get_viewport() != null:
		_main.get_viewport().disable_3d = false


# The zoom transition, 0..256 (see `zoom`).
func set_zoom(z: int) -> void:
	zoom = clampi(z, 0, 256)
	if _globe_mat != null:
		_globe_mat.set_shader_parameter("zoom", float(zoom))
		_globe_mat.set_shader_parameter("flat_ppc", flat_ppc())
		_globe_mat.set_shader_parameter("fill_window", _fill_window())
	if _bg != null:
		_bg.queue_redraw()
	if _icons != null:
		_queue_icons()


# FLAT_PX is in the engine's SCREEN pixels, and the engine's screen is the
# resolution MODE it runs in (VCONFIG0 ref_w x ref_h: 640x480 .. 1280x1024),
# not our window. Everything else here already maps that screen onto the
# window by HEIGHT: the globe radius is (H << 2) / 10 of the live height, and
# the 3D camera takes its fov from the mode's ref_h, so one engine pixel is
# window_h / ref_h window pixels in both. The flat map must use the same
# factor, or it stops meeting the views on either side of it: 0x41d1e0's 21 px
# a cell (zoom-out entry) and 0x41d260's 18 (zoom-in exit) sit beside the
# overhead record 4's f / slant = 554.6 / 25.4 = 21.8 px a cell, in every mode
# (start_camera.md 4; rendering.md "The camera, byte-decoded"). Reading FLAT_PX
# as WINDOW pixels instead drew the level-start flat map as a small disc in
# black space at large windows (2880x1544: 18 px a cell beside a 3D overhead
# at 33, the disc's whole rim in view) that then cut to a 3D view almost twice
# its scale; at 640x480 the two readings agree.
# Settings.region_fill (OURS): the flat map covers a window wider than the
# original's 4:3 instead of showing its disc's rim (planet_shade fill_window).
func _fill_window() -> bool:
	if _main == null:
		return false
	var st = _main.get("settings")
	return st != null and bool(st.get("region_fill"))


func flat_ppc() -> float:
	var ref_h := 0
	if _main != null:
		ref_h = int(_main.get("_cam_mode_h"))
	return flat_ppc_for(flat_px, _logical.y, ref_h, _k)


# logical px a cell: the engine's `px` per cell on a screen ref_h tall, shown
# on a window logical_h logical units tall. Without a mode yet (ref_h 0), the
# old window-pixel reading.
static func flat_ppc_for(px: int, logical_h: float, ref_h: int, k: float) -> float:
	if ref_h <= 0 or logical_h <= 0.0:
		return float(px) / maxf(k, 0.01)
	return float(px) * logical_h / float(ref_h)


# Whether the globe's cache texels are filtered. The D3D globe's triangles go
# out through 0x47d8a0 with command state 0 (`push 0` at 0x42e9b3), so they
# never carry the "no filtering" bit 0x20 of their own: under the Options
# Filtering = Bilinear (static default) the device samples them LINEAR, under
# Off the per-frame mask 0x517100 forces the bit on every command and they are
# NEAREST (docs/formats/menu-system.md "Filtering", Settings.nfilt). popTB
# indexes FADE per texel (nearest) whatever the option.
static func globe_bilinear(b: String, filtering_value: int) -> bool:
	return b != "poptb" and not Settings.nfilt(filtering_value, false)


func filtering() -> int:
	if _main != null and _main.settings != null:
		return int(_main.settings.filtering)
	return 1


# Re-read the Filtering option (Main._apply_filtering calls this live).
func apply_filtering() -> void:
	if _globe_mat != null:
		_globe_mat.set_shader_parameter("bilinear", globe_bilinear(build, filtering()))


# Switch the build live (the look key): the shading and the drawing rule.
func set_build(b: String) -> void:
	build = "poptb" if b == "poptb" else "d3d"
	if _globe_mat != null:
		var d3d := build != "poptb"
		_globe_mat.set_shader_parameter("d3d_shade", d3d)
		_globe_mat.set_shader_parameter("bilinear", globe_bilinear(build, filtering()))
		_globe_mat.set_shader_parameter("rim_gain", D3D_RIM_GAIN if d3d else POPTB_RIM_GAIN)
	if _bg != null:
		_bg.queue_redraw()
	if _icons != null:
		_queue_icons()


# Move the focus to `wu` world units AS A PAN (the stars scroll by the delta):
# the start sequence's spin goes through 0x42d060, the same setter a drag uses.
func spin_to_wu(wu: Vector2i) -> void:
	focus = Vector2(fposmod(float(wu.x & 0xffff) / WORLD_UNITS, float(PopWorld.SIZE)),
		fposmod(float(wu.y & 0xffff) / WORLD_UNITS, float(PopWorld.SIZE)))
	_after_pan()
	_fdw = wu


# The globe's focus as the engine's dword (+0x18/+0x1c).
func focus_dword() -> Vector2i:
	return _fdw


# --- The D3D globe's drag and inertia (0x42d1f0 / 0x42d240 / 0x42d380) --------

# 0x42d1f0: a left press ON the globe (0x42de90 picks; it refuses while
# zooming) anchors the drag and zeroes the velocity. False off the globe.
func drag_start(screen_pos: Vector2) -> bool:
	var l := layout()
	var p := screen_pos / _k
	var r := pick_wu(int(floor(p.x)), int(floor(p.y)), int(l["cx"]), int(l["cy"]),
		int(l["r"]), VIEW_V, _fdw.x, _fdw.y, zoom)
	if int(r[0]) == 0:
		return false
	drag_on = true
	_drag_anchor_m = Vector2i(int(floor(p.x)), int(floor(p.y)))
	_drag_anchor_f = _fdw
	vel = Vector2i.ZERO
	return true


# 0x42d380 (also 0x41fb10): the button is up; the velocity is KEPT.
func drag_stop() -> void:
	drag_on = false


# 0x42d240, once per drawn overview frame with the live pointer (viewport px).
func d3d_frame(screen_mouse: Vector2) -> void:
	if drag_on:
		var p := screen_mouse / _k
		var nf := drag_focus(_drag_anchor_f, _drag_anchor_m,
			Vector2i(int(floor(p.x)), int(floor(p.y))), int(layout()["r"]))
		vel = clamp_vel(nf - _fdw, VEL_MAX)
		_pan_dword(nf)
	elif vel != Vector2i.ZERO:
		_pan_dword(_fdw + vel)


func _pan_dword(f: Vector2i) -> void:
	spin_to_wu(f)


# 0x42d2b3..0x42d2eb: the dragged focus. k = 0x320000 idiv R, so a pixel of
# drag moves 25/R cells — 1.25x the ground's own speed at the disc centre
# (R/20 px a cell). x follows the mouse the other way; y the same way (screen
# y is down, grid +y up).
@warning_ignore("integer_division")
static func drag_focus(anchor_f: Vector2i, anchor_m: Vector2i, m: Vector2i, radius: int) -> Vector2i:
	var k := _tdiv(DRAG_GAIN, maxi(radius, 1))
	return Vector2i(anchor_f.x + (((anchor_m.x - m.x) * k) >> 8),
		anchor_f.y + (((m.y - anchor_m.y) * k) >> 8))


# 0x42d2fb..0x42d31b: each axis clamped to +-max, high side first.
static func clamp_vel(v: Vector2i, vmax: int) -> Vector2i:
	return Vector2i(clampi(v.x, -vmax, vmax), clampi(v.y, -vmax, vmax))


static func _tdiv(a: int, b: int) -> int:          # idiv: truncate toward zero
	if b == 0:
		return 0
	@warning_ignore("integer_division")
	var q := absi(a) / absi(b)
	return q if (a >= 0) == (b > 0) else -q


# FUN_0042dae0 (D3DPopTB.exe) with its zoom blend, whole: `dwx`/`dwy` are
# p - focus in world units (s16 is taken here, as the engine does on both
# paths), `w`/`h`/`pw` the screen and side panel, `ppc` the flat callback's
# pixels per cell (18 or 21 in engine pixels). Returns the SCREEN point (y
# down). The globe half is FUN_004d3900's arithmetic (project_wu: identical
# x87 order in both builds); the flat callback is integer,
# `pw + ((W - pw) >> 1) + (d.x * ppc >> 9)`, `(H >> 1) + (d.y * ppc >> 9)`; the
# blend `((256 - z) * globe + z * flat) >> 8` is integer too, and only THEN is
# y flipped (`[+0xc] - y`, 0x42dbd4), so both ends keep grid +y up. Held to
# gamedata/oracle/ov_d3d_project.json.
static func d3d_project(dwx: int, dwy: int, w: int, h: int, pw: int, z: int,
		ppc: float) -> Vector2i:
	var g := project_wu(sext16(dwx), sext16(dwy), radius_for(h))
	var x := centre_x_for(w, pw) + g.x
	var y := centre_y_for(h) + g.y
	if z != 0:
		var fx := pw + ((w - pw) >> 1) + int(floor(float(sext16(dwx)) * ppc / 512.0))
		var fy := (h >> 1) + int(floor(float(sext16(dwy)) * ppc / 512.0))
		x = ((256 - z) * x + z * fx) >> 8
		y = ((256 - z) * y + z * fy) >> 8
	return Vector2i(x, h - y)


# A globe offset (px, y UP) lerped toward the flat map by the zoom.
static func zoom_lerp(globe_off: Vector2, d_cells: Vector2, z: int, ppc: float) -> Vector2:
	if z <= 0:
		return globe_off
	return globe_off.lerp(d_cells * ppc, float(z) / 256.0)


# Kept for the harness hook and callers that re-frame: recompute the layout
# from the live viewport and panel.
func place_camera() -> void:
	_update_layout()
	_star_dirty = true
	_apply_focus()
	_queue_icons()
	_bg.queue_redraw()


# --- Pure maths (held to the engine by the suite) -----------------------------
#
# Everything below is static so the tests call the REAL code.

static func view_cells(v := VIEW_V) -> float:
	return float(v) / float(WORLD_UNITS)          # c = V / 512


@warning_ignore("integer_division")
static func radius_for(h: int) -> int:
	return (h << 2) / 10                          # (H << 2) / 10


@warning_ignore("integer_division")
static func centre_x_for(w: int, pw: int) -> int:
	return pw + ((w - pw) >> 1)


static func centre_y_for(h: int) -> int:
	return h >> 1


# Round to a 32-bit float, as the x87 stores in FUN_004d3900 do.
static func f32(x: float) -> float:
	var a := PackedFloat32Array([x])
	return a[0]


# fistp under the default rounding control: round half to EVEN.
static func rne(x: float) -> int:
	var f := floorf(x)
	var d := x - f
	if d < 0.5:
		return int(f)
	if d > 0.5:
		return int(f) + 1
	return int(f) if int(f) % 2 == 0 else int(f) + 1


static func sext16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# FUN_004d3900 (zoom 0), the part after the focus subtraction: dwx/dwy are the
# sext16 WORLD-UNIT deltas (512 per cell), R the globe radius in px. Returns
# the offset from the disc centre in pixels, x right and y UP (grid +y).
# Mirrors the x87 order: k's float rounding is used for y but not for x.
static func project_wu(dwx: int, dwy: int, radius: int, v := VIEW_V) -> Vector2i:
	var c := view_cells(v)
	var dx := f32(float(dwx) / float(WORLD_UNITS))
	var dy := f32(float(dwy) / float(WORLD_UNITS))
	var c2 := f32(c * c)
	var two_rc := f32(2.0 * float(radius) * c)
	var k := two_rc / (dy * dy + dx * dx + c2)
	var px := rne(f32(k * dx))
	var py := rne(f32(f32(k) * dy))
	return Vector2i(px, py)


# FUN_004d38c0: is the point inside the drawn disc? |d| < V/512 cells, with the
# engine's own >> 4 quantisation.
static func visible_wu(dwx: int, dwy: int, v := VIEW_V) -> bool:
	var a := sext16(dwx) >> 4
	var b := sext16(dwy) >> 4
	return a * a + b * b < (v >> 4) * (v >> 4)


# World-unit delta from the focus, sext16-wrapped (the 16-bit torus).
static func delta_wu(world_wu: int, focus_wu: int) -> int:
	return sext16(world_wu - focus_wu)


# The inverse (the picker, FUN_004d3cb0, and the shader): the cell OFFSET from
# the focus of the pixel at (ox, oy) from the disc centre (oy UP). Null outside
# the disc. r = c (R - sqrt(R^2 - rho^2)) / rho.
static func unproject(ox: float, oy: float, radius: float, v := VIEW_V):
	var rho := sqrt(ox * ox + oy * oy)
	if rho >= radius:
		return null
	if rho < 0.0001:
		return Vector2.ZERO
	var r := view_cells(v) * (radius - sqrt(radius * radius - rho * rho)) / rho
	return Vector2(ox, oy) / rho * r


# 0x4d4040..0x4d414b: the shade S for a point at disc coordinates (X right,
# Y DOWN, in units of R), as the engine's integer — clamped to rows 20..63;
# the fade0 row is S >> 16. The engine's x87 code stores several intermediates
# as float32 and its constants 0.8 / 0.4 / 0.2 / 0.9 are float32 literals
# (1.05 and 2^22 are doubles), so those are reproduced here; the final
# `_ftol` TRUNCATES. Held to popTB case for case (test_overview_oracle).
static func shade_s(x: float, y: float) -> int:
	var c08 := f32(0.8)
	var c04 := f32(0.4)
	var c02 := f32(0.2)
	var c09 := f32(0.9)
	var r2 := x * x + y * y
	var a := c08 * sqrt(1.05 - r2) - c04 * y + c04 * x
	var af := f32(a)                               # fst [esp+0x30]
	var a4 := f32((a * af) * (a * af))             # fstp [esp+0x7c]
	var rim := f32((r2 - c09) * 4.0)               # fstp [esp+0x2c]
	if rim < 0.0:
		rim = 0.0
	var diffuse := f32(af * c04)                   # fstp [esp+0x18]
	if diffuse < -0.2 and absf(diffuse) > f32(0.2) - 1e-12:
		diffuse = f32(-0.2)    # the unsigned compare with 0xbe4ccccd
	var spec := f32(a4 * c02)                      # fstp [esp+0x78]
	var s := int((spec + diffuse + rim + c04) * 4194304.0)
	return clampi(s, SHADE_ROW_MIN << 16, SHADE_ROW_MAX << 16)


# The same, from the INTEGER pixel offsets the engine feeds it: X = xi * (1/R)
# and Y = yi * (1/R), `yi` measured DOWN from the disc centre.
static func shade_s_px(xi: int, yi: int, radius: int) -> int:
	var inv := 1.0 / float(radius)
	return shade_s(float(xi) * inv, float(yi) * inv)


static func shade_row(x: float, y: float) -> int:
	return shade_s(x, y) >> 16


# The sprite scale law (0x4285b0 -> FUN_0050f6e0): 1:1 while d^2 <= R^2/2, then
# linear in d^2 from 1.0 down to 0.5 at the rim. `d2` is the squared distance
# of the sprite's screen point from the disc centre, in px.
static func sprite_scale(d2: float, radius: float) -> float:
	var r2 := radius * radius
	if d2 <= r2 * 0.5:
		return 1.0
	return ((r2 - minf(d2, r2)) * 32768.0 / (r2 * 0.5) + 32768.0) / 65536.0


# The engine's star generator step (FUN_004d4930): x * 0x24a1 + 0x24df, rotated
# right by 13 in 32 bits.
static func star_step(x: int) -> int:
	var v := (x * 0x24a1 + 0x24df) & 0xffffffff
	return ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff


static func star_bits(x: int) -> int:
	return (x & 0x7fff80) >> 7


# (a * b) >> 16 as the engine's imul / shl / shr / or sequence computes it:
# bits 16..47 of the signed 64-bit product, as a 32-bit signed value.
static func mul16(a: int, b: int) -> int:
	var v := (a * b) >> 16
	v &= 0xffffffff
	return v - 0x100000000 if v >= 0x80000000 else v


# FUN_004d3a10: fold a layer coordinate pair out of the central page and map it
# to a screen pixel, `cx, cy` the globe centre, `big` = max(W, H). The jcc chain
# at 0x4d3a2b..0x4d3aad is followed branch for branch (u == 0 falls into the
# last case, like the engine).
static func star_to_screen(u0: int, v0: int, cx: int, cy: int, big: int) -> Vector2i:
	var u := sext16(u0)
	var v := sext16(v0)
	if u > 0:
		if v > 0:
			if u < STAR_PAGE and v < STAR_PAGE:
				u += STAR_PAGE
				v += STAR_PAGE
		else:
			if u < STAR_PAGE and v > -STAR_PAGE:
				u += STAR_PAGE
				v -= STAR_PAGE
	elif u < 0 and v > 0:
		if u > -STAR_PAGE and v < STAR_PAGE:
			u -= STAR_PAGE
			v += STAR_PAGE
	else:
		if u > -STAR_PAGE and v > -STAR_PAGE:
			u -= STAR_PAGE
			v -= STAR_PAGE
	var u2 := u * 2
	var v2 := v * 2
	var q := mul16(u2, u2)
	var r := mul16(v2, v2)
	var sum := (r + q) >> 1
	var s := mul16(sum + STAR_PAGE, big)
	return Vector2i(cx + mul16(u2, s), cy + mul16(v2, s))


# One frame of stars: returns [[x, y, ramp_step], ...] for the in-buffer ones.
# `off_x/off_y` are the 16 parallax offsets, `w/h` the screen, `cx/cy` the
# globe centre, seed 0x75bcd15 EVERY frame.
static func star_field(off_x: PackedInt32Array, off_y: PackedInt32Array,
		w: int, h: int, cx: int, cy: int, seed := STAR_SEED) -> Array:
	var out: Array = []
	var s := seed
	var big := maxi(w, h)
	for i in range(1, STAR_COUNT + 1):
		var layer_i := i & 15
		var r1 := star_step(s)
		var r2 := star_step(r1)
		var r3 := star_step(r2)
		s = r3
		var u := star_bits(r1) + off_x[layer_i]
		var v := star_bits(r2) + off_y[layer_i]
		var p := star_to_screen(u, v, cx, cy, big)
		if p.x < 0 or p.y < 0 or p.x >= w or p.y >= h:
			continue
		out.append([p.x, p.y, star_bits(r3) & 7])
	return out


# 0x4d3050: the parallax offsets follow the focus. dwx/dwy are the focus
# movement in world units (sext16-wrapped).
static func star_scroll(off_x: PackedInt32Array, off_y: PackedInt32Array,
		dwx: int, dwy: int) -> void:
	for k in range(STAR_LAYERS):
		var gain := 0x2000 + 0x600 * k
		off_x[k] = sext16(off_x[k] + ((dwx * gain) >> 16))
		off_y[k] = sext16(off_y[k] - ((dwy * gain) >> 16))


# Occupancy-variant index for a hut sprite (popTB 0x428966..0x4289b6): +0xa6
# for the local player's huts, 0 for anyone else's. The clamp is ours and inert:
# the engine adds +0xa6 unclamped and the capacities (3/4/5) never exceed the
# series.
static func hut_sprite(subtype: int, occupants: int, owner: int) -> int:
	var i: int = occupants if owner == PLAYER else 0
	match subtype:
		1: return HUT_SMALL + clampi(i, 0, 3)
		2: return HUT_MEDIUM + clampi(i, 0, 4)
		3: return HUT_LARGE + clampi(i, 0, 5)
	return -1


# 0x4285b0's choice of hfx sprite for a finished building. `occupant` is the
# tower occupant's person subtype (0 when empty).
static func building_sprite(subtype: int, occupants: int, owner: int,
		occupant := 0) -> int:
	match subtype:
		1, 2, 3:
			return hut_sprite(subtype, occupants, owner)
		4:
			if occupants != 0 and TOWER_BY_OCCUPANT.has(occupant):
				return int(TOWER_BY_OCCUPANT[occupant])
			return SPR_TOWER_EMPTY
		5: return SPR_TEMPLE
		6: return SPR_SPY_HUT
		7: return SPR_WARRIOR_HUT
		8: return SPR_FIREWARRIOR_HUT
		13: return SPR_BOAT_HUT
		15: return SPR_BALLOON_HUT
		0x11: return SPR_OTHER_17
		0x12: return SPR_VAULT
		0x13: return SPR_PRISON
	return SPR_OTHER


# The tower icon's occupant (popTB 0x4289e0..0x428a52, D3D 0x41db4f..0x41dbc6,
# the same loop in both builds): every slot 0..[0x5a0158]-1 is visited and each
# LIVE occupant (not `+0xc & 1`, class != 0) of subtype 2..7 OVERWRITES the
# choice, so the LAST such slot wins. An empty slot or another subtype leaves
# the previous choice standing. Returns the subtype, 0 when none qualifies.
static func tower_icon_occupant(subtypes: Array) -> int:
	var occ := 0
	for s in subtypes:
		var v := int(s)
		if v >= 2 and v <= 7:
			occ = v
	return occ


# --- The D3D build's icon primitives (overview_d3d.md section 6) ------------
#
# D3DPopTB draws the overview's marks with flat-coloured D3D primitives whose
# corners are the integer screen coordinates, no half-pixel offset
# (0x516a00 rect, 0x516040 triangle). Under Direct3D's pre-10 rule a pixel's
# CENTRE sits on the integer, so a fill from l to r covers pixels l..r-1. In
# Godot a pixel's centre is at +0.5, so the same coverage is Rect2(l, t, r-l,
# b-t) for a rect and the corners + 0.5 for a triangle (the mapping is
# INFERRED from the convention; the coordinates are DECODED).

# 0x5169e0 / 0x516a00: fill {l, t, r, b}.
static func d3d_rect(l: int, t: int, r: int, b: int) -> Rect2:
	return Rect2(l, t, r - l, b - t)


# 0x5168c0 / 0x5168e0: the outline is FOUR one-pixel fills inside the rect's
# own [l, r) x [t, b): {l,t,r,t+1}, {r-1,t,r,b}, {l,b-1,r,b}, {l,t,l+1,b}.
static func d3d_rect_outline(l: int, t: int, r: int, b: int) -> Array:
	return [d3d_rect(l, t, r, t + 1), d3d_rect(r - 1, t, r, b),
		d3d_rect(l, b - 1, r, b), d3d_rect(l, t, l + 1, b)]


# The D3D line 0x5166c0 -> FUN_00516500(x1, y1, x2, y2, argb, 0, 0, bucket):
# a quad about the segment, half-width vector d = (-sin t, cos t) * 2^0 *
# 2^-17 from the 16.16 tables (0x5ddde8 / 0x5de5e8) — length 0.5 px — with
# t = (atan(x2 - x1, y2 - y1) - 0x200) & 0x7ff, and every corner put through
# 0x55cb50, which runs under the control word [0x5e23c0] = 0x1b3f (RC = 2,
# round UP): ceil. Corners, in vertex-slot order: ceil(p1 + d), ceil(p2 + d),
# ceil(p2 - d), ceil(p1 - d) (0x51654b..0x51667b). In Godot pixel space, as
# d3d_tri: + 0.5.
static func d3d_line(x1: int, y1: int, x2: int, y2: int) -> PackedVector2Array:
	var t := (EnginePhysics.atan_engine(x2 - x1, y2 - y1) - 0x200) & 0x7ff
	var dx := float(-EnginePhysics.sin16(t)) / 131072.0
	var dy := float(EnginePhysics.cos16(t)) / 131072.0
	var o := Vector2(0.5, 0.5)
	return PackedVector2Array([
		Vector2(ceilf(x1 + dx), ceilf(y1 + dy)) + o,
		Vector2(ceilf(x2 + dx), ceilf(y2 + dy)) + o,
		Vector2(ceilf(x2 - dx), ceilf(y2 - dy)) + o,
		Vector2(ceilf(x1 - dx), ceilf(y1 - dy)) + o])


static func quad_area(q: PackedVector2Array) -> float:
	var a := 0.0
	for k in range(q.size()):
		var p: Vector2 = q[k]
		var n: Vector2 = q[(k + 1) % q.size()]
		a += p.x * n.y - n.x * p.y
	return a * 0.5


# A D3D triangle's corners, in Godot pixel space.
static func d3d_tri(pts: Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for q in pts:
		out.append(Vector2(q) + Vector2(0.5, 0.5))
	return out


# The D3D tree (list 0x75d514, 0x41e638..0x41e6bf): a FILLED triangle in named
# colour 1, then a smaller one inset in named colour 3 (green). popTB draws the
# green one first and its OUTLINE 1 px left instead (0x4293f8..0x429489), so the
# two builds differ. Returns [[corners, named slot], ...] in engine pixels.
static func d3d_tree_shape(x: int, y: int) -> Array:
	return [[[Vector2i(x - 4, y + 3), Vector2i(x - 1, y - 4), Vector2i(x + 3, y + 3)], NC_DARK],
		[[Vector2i(x - 3, y + 2), Vector2i(x, y - 3), Vector2i(x + 2, y + 2)], NC_GREEN]]


# The person marks' rects (D3D 0x41f680, popTB 0x42a430 - one routine, ported):
# preacher (4) two crossing bars, each filled then OUTLINED; firewarrior (6) a
# square filled then outlined. {l, t, r, b} in engine pixels.
static func person_rects(shape: int, x: int, y: int) -> Array:
	match shape:
		4:
			return [[x - 4, y - 2, x + 4, y + 2], [x - 2, y - 4, x + 2, y + 4]]
		6:
			return [[x - 4, y - 4, x + 4, y + 4]]
	return []


# The Swarm on the D3D overview (list 0x75d528, built at 0x41e172 / 0x41e4e0,
# drawn at 0x41e816): each insect gives SIX points, its own and its five offset
# pairs +0x76.. (the same six as the 3D marks, ui/SwarmMarks.gd), each a 2x2
# fill {x, y, x+2, y+2} in named colour 1 - NOT the insect's own colour +0x8a.
static func swarm_dot(x: int, y: int) -> Rect2:
	return d3d_rect(x, y, x + 2, y + 2)


# Own Ghost Army people (owner == local and +0x11 & 8, i.e. flags2 & 0x800) are
# drawn with primitive flag 8 set (D3D 0x41f69c, popTB 0x42a44c). On D3D that is
# an alpha blend at [0x5da07c] for fills (0x516a5d) and [0x5d570c] for sprites
# such as the disc marks (0x4f9625, mode 0x51): both are 0x55 in the image and
# every writer restores it before returning (0x46b178; 0x4fdffc), so 85/255.
# popTB's flag 8 is a different blend, the GHOST TABLE (overview_d3d.md 6.4):
# its rect fill writes dst = T[(colour << 8) | dst] (0x51886e..0x51889a) and
# its sprite blit the same with the texel, T = [0x973610] = the ghost table
# 0x95caf8 from data/ghost0-<theme>.dat, ghost[a][b] the palette entry nearest
# (34 pal[a] + 66 pal[b]) / 100. The popTB look draws those marks through
# render/overview_ghost.gdshader (_draw_ghosts); GHOST_ALPHA_POPTB is its
# fallback for a theme with no converted table.
const GHOST_ALPHA := 85.0 / 255.0
const GHOST_ALPHA_POPTB := 0.34

# PRIMITIVE RECORDS — what the engine's mark drawers call, one array each,
# ints only (gamedata/oracle/ov_d3d_marks.json holds them to the exe):
#   [PRIM_DISC,  x, y, r, colour, filled, flags]      0x5255b0 (hfx 1500+r / 1519+r)
#   [PRIM_TRI,   x1, y1, x2, y2, x3, y3, colour, flags] 0x516040
#   [PRIM_RECT,  l, t, r, b, colour, flags]           0x5169e0
#   [PRIM_FRAME, l, t, r, b, colour, flags]           0x5168c0
#   [PRIM_LINE,  x1, y1, x2, y2, colour, flags]       0x5166c0
# `colour` is a palette index 0..255, or COL_NAMED + slot for a named colour
# ([0x89c6f4 + slot]). `flags` is [0x5da074] & 0xc at the call: 4 = outline
# only (a triangle drawn as its three edges), 8 = translucent (GHOST_ALPHA).
const PRIM_DISC := 0
const PRIM_TRI := 1
const PRIM_RECT := 2
const PRIM_FRAME := 3
const PRIM_LINE := 4
const COL_NAMED := 0x100
const PFLAG_OUTLINE := 4
const PFLAG_GHOST := 8


# 0x41f680(thing, x, y, shape, colour, outline=1): one person's mark. Every
# caller in the overview passes outline 1. `ghost` = own Ghost Army person.
static func person_prims(shape: int, x: int, y: int, fill: int, ghost := false) -> Array:
	var g := PFLAG_GHOST if ghost else 0
	var dk := COL_NAMED + NC_DARK
	match shape:
		3:
			return [[PRIM_TRI, x - 3, y, x, y - 3, x + 3, y, fill, g],
				[PRIM_TRI, x - 3, y, x, y + 3, x + 3, y, fill, g],
				[PRIM_LINE, x - 3, y, x, y - 3, dk, g],
				[PRIM_LINE, x, y - 3, x + 3, y, dk, g],
				[PRIM_LINE, x + 3, y, x, y + 3, dk, g],
				[PRIM_LINE, x, y + 3, x - 3, y, dk, g]]
		4, 6:
			var out: Array = []
			var rs := person_rects(shape, x, y)
			for r in rs:
				out.append([PRIM_RECT, r[0], r[1], r[2], r[3], fill, g])
			for r in rs:
				out.append([PRIM_FRAME, r[0], r[1], r[2], r[3], dk, g])
			return out
		5:
			return [[PRIM_TRI, x - 4, y + 4, x, y - 4, x + 4, y + 4, fill, g],
				[PRIM_TRI, x - 5, y + 4, x - 1, y - 4, x + 3, y + 4, dk, g | PFLAG_OUTLINE]]
	var r := 3
	if shape == 7:
		r = 4
	elif shape == 8:
		r = 6
	return [[PRIM_DISC, x, y, r, fill, 1, g], [PRIM_DISC, x, y, r, dk, 0, g]]


# 0x41e5b0's trees, people and Swarm (at a screen wider than 320 px), in its
# order. trees: [[x, y], ...]; people: [[x, y, subtype, owner, ghost, seen],
# ...] where `seen` is the tribe a SPY shows (0x4de720 for an enemy spy,
# 0x4de700 / 0x4de740 / [0x89d188] for one's own - the caller resolves it);
# swarm: [[x, y], ...], one per mark. Lists the scenery-0xc rings, creatures and
# effects draw nothing here (none are passed).
static func d3d_list_prims(trees: Array, people: Array, swarm: Array, local := PLAYER) -> Array:
	var out: Array = []
	for t in trees:
		for part in d3d_tree_shape(int(t[0]), int(t[1])):
			var c: Array = part[0]
			out.append([PRIM_TRI, c[0].x, c[0].y, c[1].x, c[1].y, c[2].x, c[2].y,
				COL_NAMED + int(part[1]), 0])
	for p in people:
		var sub := int(p[2])
		var owner := int(p[3])
		var shape := sub
		var col: int
		if sub == 1:
			col = COL_NAMED + NC_GREY
		elif sub == 5:
			if owner != local:
				shape = 2
			col = int(TRIBE_FILL[clampi(int(p[5]), 0, 3)])
		else:
			col = int(TRIBE_FILL[clampi(owner, 0, 3)])
		out.append_array(person_prims(shape, int(p[0]), int(p[1]), col,
			owner == local and bool(p[4])))
	for s in swarm:
		var x := int(s[0])
		var y := int(s[1])
		out.append([PRIM_RECT, x, y, x + 2, y + 2, COL_NAMED + NC_DARK, 0])
	return out


# --- The mouse pick (FUN_004d3cb0), held to globe_pick.json -------------------

# Screen point -> world point under the disc. Returns [ok, wx, wy]: ok 0 outside
# the disc (or while zooming), else the focus plus the TRUNCATED world-unit
# offset, NOT wrapped to 16 bits (the caller masks). c2 and K are float32 as
# 0x4d3190 stores them; r = 0 is 0/0 = NaN whose __ftol is 0, so the pick is the
# focus itself.
static func pick_wu(px: int, py: int, cx: int, cy: int, radius: int, v: int,
		fx: int, fy: int, zoom := 0) -> Array:
	if zoom != 0:
		return [0, 0, 0]
	var c := f32(float(v) * (1.0 / 512.0))
	var c2 := f32(c * c)
	var k := f32(2.0 * float(radius) * c)
	var u := float(px - cx) / k
	var vv := -float(py - cy) / k
	var r := sqrt(u * u + vv * vv)
	var t := r * c2 * r * -4.0 + 1.0
	if t < 0.0:
		return [0, 0, 0]
	if r == 0.0:
		return [1, fx, fy]
	var rho := (1.0 - sqrt(t)) / (2.0 * r) * 512.0
	var th := atan2(u, vv)
	return [1, fx + int(rho * sin(th)), fy + int(rho * cos(th))]


# --- Worship heads on the overview (globe-renderer.md §10.6) -----------------

# Worship.head_kind -> the hfx sprite. Obelisk and gargoyle share 0x7b, the stone
# head is 0x7c, the totem 0x7a; the vault-presenting head (3) and an UNBOUND head
# (0) draw nothing. Returns -1 for those.
static func monument_sprite(kind: int) -> int:
	match kind:
		1, 5: return SPR_OBELISK
		2: return SPR_HEAD
		4: return SPR_TOTEM
	return -1


# --- The AL0 tint (globe-renderer.md §10.5) ----------------------------------

static func tint_target(code: int) -> Array:
	var blk := code >> 4
	return ALPHA_TARGETS[blk] if blk < 8 else [0, 0, 0]


# popTB's per-channel arithmetic, `pal + trunc((target - pal) * step / 15)`
# (before the nearest-palette snap), for an 8-bit destination colour.
static func tint_mix(dst: Array, code: int) -> Array:
	var tgt: Array = tint_target(code)
	var step := code & 15
	var out: Array = []
	for ch in range(3):
		var d: int = (int(tgt[ch]) - int(dst[ch])) * step
		var q: int = absi(d) / 15
		out.append(int(dst[ch]) + (q if d >= 0 else -q))
	return out


# D3D's quad (0x42d390): the vertex colour is `pal[AL0[(code | 0xf) * 256]]`
# (0x42d461..0x42d48c: the block's pure target, SNAPPED to the level palette by
# AL0's nearest-entry rule) and its alpha byte is `(code & 0xf) << 4` (the
# code shifted left 20 then 8: 0x30 for opacity 3). `pal` empty = unsnapped.
static func tint_colour(code: int, pal := PackedColorArray()) -> Color:
	var tgt: Array = tint_target(code)
	var c := Color8(int(tgt[0]), int(tgt[1]), int(tgt[2]))
	if not pal.is_empty():
		c = snapped_target(tgt, pal)
	c.a8 = (code & 15) << 4
	return c


# AL0's nearest palette entry to an RGB target (tools/popdata.
# generate_alpha_table): the lexicographic key (squared distance, Manhattan
# distance, 16r + 15g + 2b, index) — the same rule as EffectSprites.
static func snapped_target(tgt: Array, pal: PackedColorArray) -> Color:
	var tr := int(tgt[0])
	var tg := int(tgt[1])
	var tb := int(tgt[2])
	var best: Array = []
	var out := Color8(tr, tg, tb)
	for j in range(pal.size()):
		var r := int(pal[j].r8)
		var g := int(pal[j].g8)
		var b := int(pal[j].b8)
		var key := [(r - tr) * (r - tr) + (g - tg) * (g - tg) + (b - tb) * (b - tb),
			absi(r - tr) + absi(g - tg) + absi(b - tb), 16 * r + 15 * g + 2 * b, j]
		var less := best.is_empty()
		if not less:
			for i in range(4):
				if int(key[i]) != int(best[i]):
					less = int(key[i]) < int(best[i])
					break
		if less:
			best = key
			out = Color8(r, g, b)
	return out


# The plot tint for the live theme, cached (the palette changes with the theme).
var _tint_cache := {}
func plot_colour(code: int) -> Color:
	if not _tint_cache.has(code):
		_tint_cache[code] = tint_colour(code, _palette)
	return _tint_cache[code]


# --- The ground ring 0x42a300 and the tower disc (§10.3, §10.4) ---------------

# The ring's rim: n points at pos + polar(r, i * 2048 / n), world units, the
# engine's int16 add wrap (`0x41e4c0`: 16.16 sine/cosine tables, `* r >> 16`).
static func ring_points(px: int, py: int, r: int, n: int) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in range(n):
		var a := TAU * float(i) / float(n)
		var dx: int = (roundi(cos(a) * 65536.0) * r) >> 16
		var dy: int = (roundi(sin(a) * 65536.0) * r) >> 16
		pts.append(Vector2(float(sext16(px + dx)), float(sext16(py + dy))))
	return pts


# FUN_0042a060's disc radius in CELLS for a local tower: the LAST live occupant
# sets N = D + ((alt * 32 * D) >> 16) (D = its *_DT_RADIUS, alt = the tower's
# +0x41); with none, 2 — FUN_004367c0 returns 0 and its caller FUN_0042a060
# substitutes 2 (`0x42a07a`; DECODED, docs/engine/decodes/render_ui_r1.md 3).
static func tower_disc_cells(tower_z: int, occupant_dt_radius: int) -> int:
	if occupant_dt_radius <= 0:
		return 2
	# The same arithmetic as the coverage radius FUN_0040b450 (oracle-held
	# there): one formula, one place.
	return TowerCoverage.radius_one(occupant_dt_radius, tower_z)


# The occupant ring's radius in WORLD UNITS by the FIRST occupant: a preacher
# 0x500, a firewarrior `FireWarriors.range_radius(z, on_tower, mode2) << 8`
# (half-cells), anyone else none (0).
static func tower_ring_wu(first_subtype: int, fw_range: int) -> int:
	if first_subtype == 4:
		return 0x500
	if first_subtype == 6:
		return fw_range << 8
	return 0


# --- The 8-texel ground-tile cache (FUN_00488920 / fog twin 0x488cb0) --------

# The V -> row-slope table [0x599ac4], built by the loop 0x48729a..0x4872e5.
static func tile_table_t() -> PackedInt32Array:
	var t := PackedInt32Array()
	t.resize(T_SIZE)
	for i in range(T_SIZE):
		t[i] = 320 if i < 128 else (1024 if i > 362 else 3 * i - 64)
	return t


# Per-corner V as the builder reads it: altitude + 75, and for a corner whose
# relief byte is non-zero 75 more, capped at 0x3fe.
static func tile_v(alt: int, relief: int) -> int:
	var v := alt + 75
	if relief != 0:
		v = mini(v + 75, 0x3fe)
	return v


# One cell's 8x8 texels. `k` is 16 ints: V, L, R, F for corners c0..c3 as
# four runs of four (k[0..3] = V, [4..7] = L, [8..11] = R, [12..15] = F;
# c0 = (x, y), c1 = (x+1, y), c2 = (x+1, y+1), c3 = (x, y+1)). Each is stepped
# the engine's way in 16.16 (row start c0 << 16, row step (c3 - c0) << 13,
# x-step (c1 - c0) << 13 changing by (((c2 - c3) << 13) - ((c1 - c0) << 13)) >> 3
# per row); then per texel, d = every 4th disp0 texel of the cell's 32x32 block,
#   idx = cliff0[(R>>18)*128 + bigf0[(V>>16) + ((T[V>>16]*d) >> 10)][clamp(
#         (L>>16) + (d>>2), 0, 255)]]            (+ fade0[F>>16][idx] under fog)
# `tabs` = {"bigf","cliff","disp","fade","T"}. Texel (i, j) lands at
# out[off + j*stride + i].
static func ground_texels(tabs: Dictionary, x: int, y: int, k: PackedInt32Array,
		fog: bool, out: PackedByteArray, off: int, stride: int) -> void:
	var bigf: PackedByteArray = tabs["bigf"]
	var cliff: PackedByteArray = tabs["cliff"]
	var disp: PackedByteArray = tabs["disp"]
	var fade: PackedByteArray = tabs["fade"]
	var tt: PackedInt32Array = tabs["T"]
	var v_row := k[0] << 16
	var v_rs := (k[3] - k[0]) << 13
	var v_xs := (k[1] - k[0]) << 13
	var v_dx := (((k[2] - k[3]) << 13) - v_xs) >> 3
	var l_row := k[4] << 16
	var l_rs := (k[7] - k[4]) << 13
	var l_xs := (k[5] - k[4]) << 13
	var l_dx := (((k[6] - k[7]) << 13) - l_xs) >> 3
	var r_row := k[8] << 16
	var r_rs := (k[11] - k[8]) << 13
	var r_xs := (k[9] - k[8]) << 13
	var r_dx := (((k[10] - k[11]) << 13) - r_xs) >> 3
	var f_row := k[12] << 16
	var f_rs := (k[15] - k[12]) << 13
	var f_xs := (k[13] - k[12]) << 13
	var f_dx := (((k[14] - k[15]) << 13) - f_xs) >> 3
	var dbase := ((y & 7) * 32) * 256 + (x & 7) * 32
	var nb := bigf.size()
	var nc := cliff.size()
	for j in range(TEXELS):
		var vp := v_row
		var lp := l_row
		var rp := r_row
		var fp := f_row
		var di := dbase + 4 * j * 256
		var o := off + j * stride
		for i in range(TEXELS):
			var d: int = int(disp[di + 4 * i]) - 128
			var vi := vp >> 16
			var row: int = vi + ((tt[vi] * d) >> 10)
			var col: int = clampi((lp >> 16) + (d >> 2), 0, 255)
			var bi := row * 256 + col
			var idx: int = bigf[bi] if bi >= 0 and bi < nb else 0
			var ci: int = (rp >> 18) * 128 + idx
			idx = cliff[ci] if ci >= 0 and ci < nc else 0
			if fog:
				idx = fade[(fp >> 16) * 256 + idx]
			out[o + i] = idx
			vp += v_xs
			lp += l_xs
			rp += r_xs
			fp += f_xs
		v_row += v_rs
		l_row += l_rs
		r_row += r_rs
		f_row += f_rs
		v_xs += v_dx
		l_xs += l_dx
		r_xs += r_dx
		f_xs += f_dx


# The fixture's own shape: corners as [alt, relief, light, flag] x4 -> 64 texels.
static func ground_cell(tabs: Dictionary, x: int, y: int, corners: Array,
		fog: bool) -> PackedByteArray:
	var k := PackedInt32Array()
	k.resize(16)
	for q in range(4):
		var c: Array = corners[q]
		k[q] = tile_v(int(c[0]), int(c[1]))
		k[4 + q] = int(c[2])
		k[8 + q] = int(c[1])
		k[12 + q] = FOG_EXPLORED if (int(c[3]) & 8) != 0 else 0
	var out := PackedByteArray()
	out.resize(TEXELS * TEXELS)
	ground_texels(tabs, x, y, k, fog, out, 0, TEXELS)
	return out


# One ROW of cells (all 128 x) from per-cell arrays (index y * 128 + x): 8 texel
# rows of 1024. Only cells with mask[x] != 0 are computed when a mask is given.
static func ground_row(tabs: Dictionary, y: int, alt: PackedInt32Array,
		rel: PackedInt32Array, lit: PackedInt32Array, expl: PackedByteArray,
		fog: bool, mask := PackedByteArray()) -> PackedByteArray:
	var n: int = PopWorld.SIZE
	var out := PackedByteArray()
	out.resize(CACHE_SIDE * TEXELS)
	var k := PackedInt32Array()
	k.resize(16)
	var y1 := (y + 1) % n
	for x in range(n):
		if not mask.is_empty() and mask[x] == 0:
			continue
		var x1 := (x + 1) % n
		var ci := PackedInt32Array([y * n + x, y * n + x1, y1 * n + x1, y1 * n + x])
		for q in range(4):
			var c: int = ci[q]
			k[q] = tile_v(alt[c], rel[c])
			k[4 + q] = lit[c]
			k[8 + q] = rel[c]
			k[12 + q] = FOG_EXPLORED if expl[c] != 0 else 0
		ground_texels(tabs, x, y, k, fog, out, x * TEXELS, CACHE_SIDE)
	return out


# The converted tables for a theme (alpha channels carry bigf0 / cliff0; fade0's
# raw index is fadeidx's R; disp0's R is the signed byte + 128), or {} when any
# is missing.
static func load_ground_tables(theme: String) -> Dictionary:
	var tabs := {}
	var spec := [["bigf", "bigfade_%s.png", 3, 256 * T_SIZE],
		["cliff", "cliff_%s.png", 3, 128 * 64],
		["disp", "disp0_%s.png", 0, 65536],
		["fade", "fadeidx_%s.png", 0, 256 * 64]]
	for e in spec:
		var path: String = LANDSCAPE_DIR + String(e[1]) % theme
		if not FileAccess.file_exists(path):
			return {}
		var img := Image.load_from_file(path)
		if img == null:
			return {}
		img.convert(Image.FORMAT_RGBA8)
		var d := img.get_data()
		var n: int = d.size() / 4
		if n != int(e[3]):
			return {}
		var ch: int = e[2]
		var b := PackedByteArray()
		b.resize(n)
		for i in range(n):
			b[i] = d[i * 4 + ch]
		tabs[e[0]] = b
	tabs["T"] = tile_table_t()
	return tabs


# --- Layout -------------------------------------------------------------------

func _update_layout() -> void:
	if _main == null:
		return
	var vp: Vector2 = _main.get_viewport().get_visible_rect().size
	_k = 1.0
	if _main._ui_layer != null and is_instance_valid(_main._ui_layer):
		_k = maxf(_main._ui_layer.scale.x, 0.01)
	scale = Vector2(_k, _k)
	_logical = vp / _k
	_pw = _main._panel_px() / _k
	_root.size = _logical
	_bg.size = _logical
	_globe.size = _logical
	_icons.size = _logical
	_globe_mat.set_shader_parameter("screen_size", _logical)
	var w := int(round(_logical.x))
	var h := int(round(_logical.y))
	var cx := centre_x_for(w, int(round(_pw)))
	var cy_screen := h - centre_y_for(h)
	_globe_mat.set_shader_parameter("centre", Vector2(float(cx), float(cy_screen)))
	_globe_mat.set_shader_parameter("radius", float(radius_for(h)))
	_globe_mat.set_shader_parameter("view_cells", view_cells())
	_globe_mat.set_shader_parameter("flat_ppc", flat_ppc())


# The engine's globe centre and radius for the live screen, as ints.
func layout() -> Dictionary:
	var w := int(round(_logical.x))
	var h := int(round(_logical.y))
	return {"w": w, "h": h, "r": radius_for(h),
		"cx": centre_x_for(w, int(round(_pw))), "cy": centre_y_for(h)}


func _apply_focus() -> void:
	_globe_mat.set_shader_parameter("focus", focus)


func _focus_to_wu() -> Vector2i:
	return Vector2i(sext16(int(round(focus.x * WORLD_UNITS))),
		sext16(int(round(focus.y * WORLD_UNITS))))


# --- Input --------------------------------------------------------------------

# Pan the focus by `d` CELLS (arrow keys); the view never rotates.
func pan_cells(d: Vector2) -> void:
	focus = Vector2(fposmod(focus.x + d.x, float(PopWorld.SIZE)),
		fposmod(focus.y + d.y, float(PopWorld.SIZE)))
	_after_pan()


# Cells moved on ONE axis this frame (`delta` seconds long).
static func key_pan_step(delta: float, fast := false) -> float:
	var mult := PAN_FAST_MULT if fast else 1.0
	if delta > 1.0 / PAN_SLOW_FPS:
		return PAN_SLOW_FPS_STEP * mult
	return PAN_CELLS_PER_S * delta * mult


func key_pan(dir: Vector2, delta: float, fast := false) -> void:
	vel = Vector2i.ZERO          # D3D 0x41ef30: a key pan goes through 0x42d060(.., 0, 0, 0x800)
	pan_cells(dir * key_pan_step(delta, fast))


func _after_pan() -> void:
	var now := _focus_to_wu()
	_fdw = now
	var d := Vector2i(sext16(now.x - _focus_wu.x), sext16(now.y - _focus_wu.y))
	_focus_wu = now
	star_scroll(_star_x, _star_y, d.x, d.y)
	_star_dirty = true
	_apply_focus()


# Screen click (viewport px) -> the grid cell under it, or (-1,-1) outside the
# disc. FUN_004d3cb0's inverse map; no bearing.
func pick_cell(screen_pos: Vector2) -> Vector2i:
	var l := layout()
	var p := screen_pos / _k
	var f := _focus_wu
	var r := pick_wu(int(floor(p.x)), int(floor(p.y)), int(l["cx"]), int(l["cy"]),
		int(l["r"]), VIEW_V, f.x & 0xffff, f.y & 0xffff, zoom)
	if int(r[0]) == 0:
		return Vector2i(-1, -1)
	return Vector2i(PopWorld.wrapc(((int(r[1]) & 0xffff) >> 9) & 127),
		PopWorld.wrapc(((int(r[2]) & 0xffff) >> 9) & 127))


# --- Data ---------------------------------------------------------------------

func _load_theme() -> void:
	var theme: String = _main.settings.terrain_theme
	if theme == _theme and _fade_tex != null:
		return
	_theme = theme
	MinimapPaint.load_theme(theme)
	_tabs = load_ground_tables(theme)
	_buf = PackedByteArray()
	_all_dirty = true
	var fimg := Image.load_from_file(LANDSCAPE_DIR + "fade_%s.png" % theme)
	if fimg != null:
		fimg.convert(Image.FORMAT_RGB8)
		_fade_tex = ImageTexture.create_from_image(fimg)
	else:
		_fade_tex = null
	_palette = PackedColorArray()
	_tint_cache.clear()
	var pimg := Image.load_from_file(LANDSCAPE_DIR + "palette_%s.png" % theme)
	if pimg != null:
		for i in range(mini(256, pimg.get_width())):
			_palette.append(pimg.get_pixel(i, 0))
	if _fade_tex == null and not _palette.is_empty():
		# A theme no shipped level uses has no converted fade0: fall back to the
		# measured row/32 multiply of the palette (identity at row 32), which is
		# the same ramp one step less exact. Never reached by a campaign level.
		var fb := Image.create(256, 64, false, Image.FORMAT_RGB8)
		for row in range(64):
			for i in range(mini(256, _palette.size())):
				var c: Color = _palette[i]
				var m := float(row) / 32.0
				fb.set_pixel(i, row, Color(minf(c.r * m, 1.0), minf(c.g * m, 1.0),
					minf(c.b * m, 1.0)))
		_fade_tex = ImageTexture.create_from_image(fb)
	_globe_mat.set_shader_parameter("fade_tex", _fade_tex)
	_load_ghost_table(theme)
	_named = []
	if FileAccess.file_exists(NAMED_JSON):
		var doc = JSON.parse_string(FileAccess.get_file_as_string(NAMED_JSON))
		if doc is Dictionary:
			var themes: Dictionary = doc.get("themes", {})
			_named = themes.get(theme, [])
	_star_ramp_cols = star_ramp(theme)
	_tex_cache.clear()


func pal(i: int) -> Color:
	if i < 0 or i >= _palette.size():
		return Color.MAGENTA
	return _palette[i]


func named(slot: int) -> Color:
	if _named is Array and slot < (_named as Array).size():
		var e: Array = _named[slot]
		return Color8(int(e[1]), int(e[2]), int(e[3]))
	return Color8(12, 12, 12) if slot == NC_DARK else Color.MAGENTA


# The eight star brightnesses for a theme: fade0 rows 31,35,..,59 of the
# nearest-(aa,aa,aa) palette entry, under pal0 (tools/convert_panel.py).
static func star_ramp(theme: String) -> Array:
	var out: Array = []
	if FileAccess.file_exists(PANEL_JSON):
		var doc = JSON.parse_string(FileAccess.get_file_as_string(PANEL_JSON))
		if doc is Dictionary:
			var ramps: Dictionary = doc.get("star_ramp", {})
			var e: Dictionary = ramps.get(theme, ramps.get("0", {}))
			for rgb in e.get("rgb", []):
				out.append(Color8(int(rgb[0]), int(rgb[1]), int(rgb[2])))
	while out.size() < STAR_SHADES:
		out.append(Color.WHITE)
	return out


# --- The ground-tile cache, kept up to date ------------------------------------
#
# `_buf` is the engine's 1 MB cache as one 1024x1024 index image. The first
# build is the whole torus (16,384 cells x 64 texels, on the worker pool, one
# task per cell ROW); after that Main feeds the cells whose altitude, burn or
# explored bit changed (mark_cells) and only the blocks they reach are rebuilt,
# the way FUN_00487870 / FUN_00487b00 rebuild round an edit. A changed cell c
# moves its own light and relief and its neighbours' (light reads +1, relief
# the 3x3), and a block (bx, by) reads corners bx..bx+1, so it is blocks
# c-2 .. c+1 that go stale.

func mark_cells(cells: PackedInt32Array) -> void:
	if _buf.is_empty():
		return                       # nothing built yet: enter() builds it all
	for c in cells:
		_dirty_src[c] = true
	if _dirty_src.size() > 3000:
		_all_dirty = true
		_dirty_src.clear()


func _refresh_cell(i: int) -> void:
	var n: int = PopWorld.SIZE
	var x := i % n
	var y := i / n
	_alt[i] = _world.get_alt(x, y)
	_rel[i] = GlobeMesh.cell_relief_at(_world, x, y)
	_lit[i] = GlobeMesh.cell_light_at(_world, x, y)
	_exp[i] = _world.explored[i]


func _refresh_all() -> void:
	var cells: int = PopWorld.CELLS
	_alt.resize(cells)
	_rel.resize(cells)
	_lit.resize(cells)
	_exp.resize(cells)
	for i in range(cells):
		_refresh_cell(i)


# The worker-pool task: row _job_rows[i] (with its mask, if any).
func _row_task(i: int) -> void:
	var y: int = _job_rows[i]
	var mask: PackedByteArray = _job_masks.get(y, PackedByteArray())
	var r := ground_row(_tabs, y, _alt, _rel, _lit, _exp, _job_fog, mask)
	_job_mutex.lock()
	_job_out[i] = r
	_job_mutex.unlock()


func _run_rows(rows: Array, masks: Dictionary, fog: bool, threaded := true) -> Array:
	_job_rows = rows
	_job_masks = masks
	_job_fog = fog
	_job_out = []
	_job_out.resize(rows.size())
	if threaded:
		# HIGH priority: a low-priority group (the default) runs on at most
		# threads * 0.3 workers and parks the rest of its tasks in Godot's
		# low-priority queue, which outlives this wait - and a quit while that
		# queue is non-empty hangs Godot 4.6.3 (ui/RecordingWriter.gd).
		var gid := WorkerThreadPool.add_group_task(_row_task, rows.size(), -1, true,
			"planet overview rows")
		WorkerThreadPool.wait_for_group_task_completion(gid)
	else:
		for i in range(rows.size()):
			_row_task(i)
	return _job_out


# (Re)build whatever is stale and upload it. `threaded` false runs the identical
# rows on the calling thread (the test separates "exact" from "thread-safe").
func rebuild_cache(threaded := true) -> void:
	if _tabs.is_empty():
		_fallback_cache()
		return
	var n: int = PopWorld.SIZE
	var fog: bool = _world.fog_on
	if _buf.is_empty() or _all_dirty or fog != _fog_built:
		_refresh_all()
		var rows: Array = range(n)
		var out := _run_rows(rows, {}, fog, threaded)
		_buf = PackedByteArray()
		for r in out:
			_buf.append_array(r)
		_all_dirty = false
		_dirty_src.clear()
		_fog_built = fog
	elif not _dirty_src.is_empty():
		var refreshed := {}
		var masks := {}
		for c in _dirty_src:
			var cx: int = int(c) % n
			var cy: int = int(c) / n
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var q := PopWorld.wrapc(cy + dy) * n + PopWorld.wrapc(cx + dx)
					if not refreshed.has(q):
						refreshed[q] = true
						_refresh_cell(q)
			for dy in range(-2, 2):
				var by := PopWorld.wrapc(cy + dy)
				if not masks.has(by):
					var m := PackedByteArray()
					m.resize(n)
					masks[by] = m
				var mk: PackedByteArray = masks[by]
				for dx in range(-2, 2):
					mk[PopWorld.wrapc(cx + dx)] = 1
		_dirty_src.clear()
		var rows2: Array = masks.keys()
		var out2 := _run_rows(rows2, masks, fog, threaded)
		for ri in range(rows2.size()):
			var y: int = rows2[ri]
			var mk2: PackedByteArray = masks[y]
			var r2: PackedByteArray = out2[ri]
			for x in range(n):
				if mk2[x] == 0:
					continue
				for j in range(TEXELS):
					var src := j * CACHE_SIDE + x * TEXELS
					var dst := (y * TEXELS + j) * CACHE_SIDE + x * TEXELS
					for i in range(TEXELS):
						_buf[dst + i] = r2[src + i]
	_upload()


# A theme with no converted tables: the old one-index-per-cell colour, expanded
# to the cache's layout (a flat colour per block, no grain). Never reached by a
# campaign level.
func _fallback_cache() -> void:
	var n: int = PopWorld.SIZE
	_dirty_src.clear()
	_buf = PackedByteArray()
	_buf.resize(CACHE_SIDE * CACHE_SIDE)
	for y in range(n):
		for x in range(n):
			var idx := maxi(MinimapPaint.cell_index(_world, x, y), 0)
			for j in range(TEXELS):
				for i in range(TEXELS):
					_buf[(y * TEXELS + j) * CACHE_SIDE + x * TEXELS + i] = idx
	_upload()


func _upload() -> void:
	var img := Image.create_from_data(CACHE_SIDE, CACHE_SIDE, false,
		Image.FORMAT_R8, _buf)
	if _index_tex == null:
		_index_tex = ImageTexture.create_from_image(img)
	else:
		_index_tex.update(img)
	if _globe_mat != null:
		_globe_mat.set_shader_parameter("index_tex", _index_tex)
		_globe_mat.set_shader_parameter("world_size", float(PopWorld.SIZE))
	_built_at = Time.get_ticks_msec() / 1000.0


func _rebuild_index() -> void:
	rebuild_cache()


func _chrome(name: String) -> Texture2D:
	if _tex_cache.has(name):
		return _tex_cache[name]
	var tex: Texture2D = null
	var path := CHROME_DIR + name + ".png"
	if FileAccess.file_exists(path):
		# Runtime load, never load("res://...") — gamedata/ is outside the
		# import pipeline (CLAUDE.md).
		var img := Image.load_from_file(path)
		if img != null:
			tex = ImageTexture.create_from_image(img)
	_tex_cache[name] = tex
	return tex


# The converted sprite for an hfx id (or null).
func sprite_tex(id: int) -> Texture2D:
	if SPRITE_FILE.has(id):
		return _chrome(SPRITE_FILE[id])
	if id >= HUT_SMALL and id < HUT_SMALL + 4:
		return _chrome("overview_hut_small_%d" % (id - HUT_SMALL))
	if id >= HUT_MEDIUM and id < HUT_MEDIUM + 5:
		return _chrome("overview_hut_medium_%d" % (id - HUT_MEDIUM))
	if id >= HUT_LARGE and id < HUT_LARGE + 6:
		return _chrome("overview_hut_large_%d" % (id - HUT_LARGE))
	var tribes := ["blue", "red", "yellow", "green"]
	if id >= SPR_BOAT and id < SPR_BOAT + 4:
		return _chrome("overview_boat_%s" % tribes[id - SPR_BOAT])
	if id >= SPR_BALLOON and id < SPR_BALLOON + 4:
		return _chrome("overview_balloon_%s" % tribes[id - SPR_BALLOON])
	return null


# --- Per frame ----------------------------------------------------------------

func _process(_delta: float) -> void:
	if not visible or _main == null:
		return
	var probe := Vector3(_pw, _logical.x, _logical.y)
	var vp: Vector2 = _main.get_viewport().get_visible_rect().size
	if Vector3(_main._panel_px() / _k, vp.x / _k, vp.y / _k).distance_to(probe) > 0.5 \
			or _main._ui_layer.scale.x != _k:
		place_camera()
	# The terrain may be sculpted (or the fog lifted) while the mode is open:
	# Main feeds the changed cells (mark_cells); rebuild their blocks, at most
	# four times a second.
	if (_all_dirty or not _dirty_src.is_empty()) \
			and Time.get_ticks_msec() / 1000.0 - _built_at > REBUILD_MS / 1000.0:
		_rebuild_index()
	if _star_dirty:
		_bg.queue_redraw()
	_queue_icons()


# --- Drawing: backdrop, stars, halo -------------------------------------------

func _draw_bg(ci: Control) -> void:
	var l := layout()
	var w: int = l["w"]
	var h: int = l["h"]
	# The clear colour: named colour 1, the palette entry nearest (12,12,12).
	ci.draw_rect(Rect2(Vector2.ZERO, _logical), named(NC_DARK))
	if _star_dirty:
		_star_pts = star_field(_star_x, _star_y, w, h, l["cx"], l["cy"])
		_star_dirty = false
	for s in _star_pts:
		ci.draw_rect(Rect2(float(s[0]), float(s[1]), 1.0, 1.0),
			_star_ramp_cols[int(s[2])])
	# The halo: eight filled discs, palette 0xd8..0xdf, drawn before the globe.
	# popTB only: D3D's overview draw sets the colour (0x42d160 -> +0xf8, from
	# 0x41d10d) but no code of the D3D object reads +0xf8, so D3DPopTB draws
	# no halo (overview_d3d.md 5; the D3D captures show none).
	if build != "poptb":
		return
	var centre := Vector2(float(l["cx"]), float(h - int(l["cy"])))
	var a: int = h / 48
	if zoom != 0:
		return                       # no halo while zooming (globe-renderer.md 4)
	for i in range(8):
		ci.draw_circle(centre, float(int(l["r"]) + a + int(HALO_RADII[i])),
			pal(HALO_FIRST + i))


# --- Drawing: icons -----------------------------------------------------------

# A world position in CELLS -> screen px (logical), or null beyond the disc.
func _to_screen(cell: Vector2):
	var l := layout()
	var dwx := sext16(int(round(cell.x * WORLD_UNITS)) - _focus_wu.x)
	var dwy := sext16(int(round(cell.y * WORLD_UNITS)) - _focus_wu.y)
	if not visible_wu(dwx, dwy):
		return null
	return _place(l, dwx, dwy)


func _place(l: Dictionary, dwx: int, dwy: int) -> Vector2:
	if build != "poptb":
		return Vector2(d3d_project(dwx, dwy, int(l["w"]), int(l["h"]),
			int(round(_pw)), zoom, flat_ppc()))
	var o := Vector2(project_wu(dwx, dwy, int(l["r"])))
	o = zoom_lerp(o, Vector2(float(dwx), float(dwy)) / WORLD_UNITS, zoom, flat_ppc())
	return Vector2(float(int(l["cx"])) + o.x, float(int(l["h"]) - int(l["cy"])) - o.y)


# The same for a position already in world units (the rings' rim points).
func _wu_to_screen(wx: int, wy: int):
	var l := layout()
	var dwx := sext16(wx - _focus_wu.x)
	var dwy := sext16(wy - _focus_wu.y)
	if not visible_wu(dwx, dwy):
		return null
	return _place(l, dwx, dwy)


func _centre_px() -> Vector2:
	var l := layout()
	return Vector2(float(l["cx"]), float(int(l["h"]) - int(l["cy"])))


func _sprite(ci: Control, id: int, p: Vector2) -> void:
	var tex := sprite_tex(id)
	if tex == null:
		return
	var l := layout()
	var d2 := (p - _centre_px()).length_squared()
	var s := sprite_scale(d2, float(l["r"]))
	var sz := Vector2(maxf(1.0, round(tex.get_width() * s)),
		maxf(1.0, round(tex.get_height() * s)))
	ci.draw_texture_rect(tex, Rect2((p - sz * 0.5).round(), sz), false)


func _draw_icons(ci: Control) -> void:
	if _main == null or _world == null:
		return
	var dark := named(NC_DARK)
	if build == "poptb":
		# popTB (0x429b40): cells, tower discs, trees, buildings / monuments /
		# vehicles, people, then the spell ring.
		var plotted := _draw_plot_cells(ci)
		_draw_preview_cells(ci)
		_draw_tower_discs(ci)
		_draw_trees(ci, dark)
		_draw_sprites(ci, plotted)
		_draw_people(ci, dark)
		_spell_ring(ci)
		return
	# D3D (0x41ecc0 -> 0x41d730, then 0x41e5b0): the tower discs (0x41efb0 /
	# 0x41f160) and the spell ring (0x41f370) come FIRST, then the cell pass
	# (0x41edb0 tint, 0x41deb0 collects the lists), then the building / vehicle /
	# monument sprites (the thing list 0x890324), then the lists: trees, people,
	# the Swarm. Scenery 0xc, creatures, effects 2/3/4/10 and type-10 things are
	# decoded (overview_d3d.md 6) and have nothing to draw here.
	_draw_tower_discs(ci)
	_spell_ring(ci)
	var plotted := _draw_plot_cells(ci)
	_draw_preview_cells(ci)
	_draw_sprites(ci, plotted)
	_draw_prims(ci, d3d_list_prims(_tree_points(), _people_rows(), _swarm_points()))


# Footprint / plot cells (0x4d33a0): the owner's AL0 tint, opacity 3/15.
# Drawing a footprint cell sets its building's +0x35 |= 1, which gates the
# building's ICON: no footprint cell drawn this frame, no icon. A building with
# no footprint record at all is not gated (nothing to draw). Returns id -> gate.
func _draw_plot_cells(ci: Control) -> Dictionary:
	var plotted := {}
	for id in _main.buildings.items:
		var b: Dictionary = _main.buildings.items[id]
		var owner: int = int(b.get("owner", -1))
		var cells: Array = b.get("cells", [])
		if owner < 0 or owner >= TRIBE_CODE.size():
			plotted[id] = true
			continue
		# The cells the overview walks are the MAP cells whose 0x200 bit is set
		# (D3D 0x41ee2c `test ah, 2`; popTB 0x429c30 likewise), and the
		# building stamp sets that bit on the SHAPES MARKER cells only
		# (FUN_00403a00, Buildings.blocks_cell) — a dwelling's 3x3, not its
		# 4x4 footprint. A model with no marker falls back to its footprint.
		var mk: Array = b.get("marker_cells", [])
		if not mk.is_empty():
			cells = mk
		var col := plot_colour(int(TRIBE_CODE[owner]))
		var any := cells.is_empty()
		for c in cells:
			if _cell_quad(ci, c, col):
				any = true
		plotted[id] = any
	return plotted


# Guard-tower range discs (0x4285b0 -> 0x42a060 / 0x429e30).
func _draw_tower_discs(ci: Control) -> void:
	for id in _main.buildings.items:
		var b: Dictionary = _main.buildings.items[id]
		if int(b.get("subtype", 0)) == 4 and int(b.get("state", 0)) == 2:
			_tower_disc(ci, b)


func _draw_trees(ci: Control, dark: Color) -> void:
	var green := named(NC_GREEN)
	for tc in _main._tree_nodes:
		var p = _to_screen(Vector2(float(tc.x), float(tc.y)))
		if p == null:
			continue
		var ip: Vector2 = p.round()
		# popTB (0x4293f8): fill named colour 3, then the same shape 1 px left
		# as an outline (flag 4) in colour 1.
		var tri := PackedVector2Array([ip + Vector2(-3, 3), ip + Vector2(0, -3),
			ip + Vector2(3, 3)])
		ci.draw_colored_polygon(tri, green)
		var o2 := PackedVector2Array([tri[0] + Vector2(-1, 0), tri[1] + Vector2(-1, 0),
			tri[2] + Vector2(-1, 0), tri[0] + Vector2(-1, 0)])
		ci.draw_polyline(o2, dark, 1.0)


# Buildings (finished only: +0x2c == 2), monuments and vehicles: the hfx
# sprites, scaled toward the rim (both builds: popTB 0x4285b0, D3D 0x41da09).
func _draw_sprites(ci: Control, plotted: Dictionary) -> void:
	for id in _main.buildings.items:
		var b: Dictionary = _main.buildings.items[id]
		if int(b.get("state", 0)) != 2 or not bool(plotted.get(id, true)):
			continue
		var occ := 0
		if int(b.get("subtype", 0)) == 4 and int(b.get("occupants", 0)) > 0:
			var subs: Array = []
			for q in b.get("lodgers", []):
				if q is Dictionary:
					subs.append(int(q.get("subtype", 0)))
			occ = tower_icon_occupant(subs)
		var sid := building_sprite(int(b.get("subtype", 0)), int(b.get("occupants", 0)),
			int(b.get("owner", -1)), occ)
		var p = _to_screen(Vector2(float(b["gx"]), float(b["gy"])))
		if p != null:
			_sprite(ci, sid, p)
	# Monuments (class 5, subtype 9): the icon follows the head's KIND
	# (Worship.head_kind, FUN_004fbd20's choice) — obelisk and gargoyle 0x7b,
	# stone head 0x7c, totem 0x7a; the vault head and an UNBOUND head (the
	# engine's +0x97 = 0: no trigger ever set it) draw nothing.
	if _main.worship != null:
		for hs in _main.worship.heads:
			var h: Dictionary = _main.worship.heads[hs]
			if not h.has("trigger"):
				continue
			var sid := monument_sprite(int(h["kind"]))
			if sid < 0:
				continue
			var p = _to_screen(Vector2(float(int(h["px"])) / WORLD_UNITS,
				float(int(h["py"])) / WORLD_UNITS))
			if p != null:
				_sprite(ci, sid, p)
	if _main.vehicles != null:
		for id in _main.vehicles.items:
			var v: Dictionary = _main.vehicles.items[id]
			if bool(v.get("dead", false)):
				continue
			var air: bool = bool(_main.vehicles.type_rec(int(v["sub"]))["air"])
			var tribe := clampi(int(v.get("owner", 0)), 0, 3)
			var p = _to_screen(Vector2(float(int(v["x"])) / WORLD_UNITS,
				float(int(v["y"])) / WORLD_UNITS))
			if p != null:
				_sprite(ci, (SPR_BALLOON if air else SPR_BOAT) + tribe, p)


func _draw_people(ci: Control, dark: Color) -> void:
	for u in _main.units:
		var node = u.get("node")
		if node == null or not is_instance_valid(node) or not node.visible:
			continue
		var p = _to_screen(Vector2(float(u.get("fx", u.get("gx", 0))),
			float(u.get("fy", u.get("gy", 0)))))
		if p != null:
			_person(ci, u, p, dark)


func _tree_points() -> Array:
	var out: Array = []
	for tc in _main._tree_nodes:
		var p = _to_screen(Vector2(float(tc.x), float(tc.y)))
		if p != null:
			var ip: Vector2 = p.round()
			out.append([int(ip.x), int(ip.y)])
	return out


# The people list's rows for d3d_list_prims: [x, y, subtype, owner, ghost, seen].
func _people_rows() -> Array:
	var out: Array = []
	for u in _main.units:
		var node = u.get("node")
		if node == null or not is_instance_valid(node) or not node.visible:
			continue
		var p = _to_screen(Vector2(float(u.get("fx", u.get("gx", 0))),
			float(u.get("fy", u.get("gy", 0)))))
		if p == null:
			continue
		var kind := String(u.get("kind", "brave"))
		var sub: int = int(u.get("subtype", 2))
		if kind == "shaman":
			sub = 7
		elif kind == "wild":
			sub = 1
		var owner: int = int(u.get("owner", 0))
		if sub != 1 and (owner < 0 or owner > 3):
			sub = 1          # ours: an ownerless non-wild person reads as wild grey
		var seen := owner
		if sub == 5:
			seen = SpyScript.apparent(u)
		var ghost := (int(u.get("flags2", 0)) & PersonFlags.FLAG2_GHOST) != 0
		var ip: Vector2 = p.round()
		out.append([int(ip.x), int(ip.y), sub, owner, ghost, seen])
	return out


# The Swarm's insects (D3D list 0x75d528), one row per mark. A hidden insect
# (+0x35 & 0x10, inside a building during a raid) takes 0x41deb0's other branch
# and is not listed. The list entry passes 0x4f1280 like every other: an enemy
# swarm only on an explored cell when fog is on.
func _swarm_points() -> Array:
	var out: Array = []
	if _main.person_spells == null:
		return out
	for e in _main.person_spells.active:
		if not e.has("bugs"):
			continue
		var owner := int(e.get("owner", PLAYER))
		for bug in (e["bugs"] as Array):
			if bool(bug.get("hidden", false)) or bool(bug.get("gone", false)):
				continue
			var bx := int(bug["x"])
			var by := int(bug["y"])
			if owner != PLAYER and _world.fog_on:
				var cx := PopWorld.wrapc((bx & 0xffff) >> 9)
				var cy := PopWorld.wrapc((by & 0xffff) >> 9)
				if _world.explored[cy * PopWorld.SIZE + cx] == 0:
					continue
			for d: Vector2i in SwarmMarks.offsets(bug):
				var p = _wu_to_screen((bx + d.x) & 0xffff, (by + d.y) & 0xffff)
				if p != null:
					var ip: Vector2 = p.round()
					out.append([int(ip.x), int(ip.y)])
	return out


func _prim_colour(c: int, flags: int) -> Color:
	var col := named(c - COL_NAMED) if c >= COL_NAMED else pal(c)
	if flags & PFLAG_GHOST:
		col.a = GHOST_ALPHA
	return col


# Draw primitive records with D3D's pixel coverage (d3d_rect / d3d_tri /
# d3d_line).
func _draw_prims(ci: Control, prims: Array) -> void:
	for q in prims:
		match int(q[0]):
			PRIM_DISC:
				var fill := _prim_colour(int(q[4]), int(q[6]))
				_disc_layer(ci, Vector2(q[1], q[2]), int(q[3]), fill, int(q[5]) != 0)
			PRIM_TRI:
				var tp := d3d_tri([Vector2i(q[1], q[2]), Vector2i(q[3], q[4]),
					Vector2i(q[5], q[6])])
				var c := _prim_colour(int(q[7]), int(q[8]))
				if int(q[8]) & PFLAG_OUTLINE:
					ci.draw_polyline(PackedVector2Array([tp[0], tp[1], tp[2], tp[0]]), c, 1.0)
				else:
					ci.draw_colored_polygon(tp, c)
			PRIM_RECT:
				ci.draw_rect(d3d_rect(q[1], q[2], q[3], q[4]), _prim_colour(int(q[5]), int(q[6])))
			PRIM_FRAME:
				var c := _prim_colour(int(q[5]), int(q[6]))
				for e in d3d_rect_outline(q[1], q[2], q[3], q[4]):
					ci.draw_rect(e, c)
			PRIM_LINE:
				var lq := d3d_line(int(q[1]), int(q[2]), int(q[3]), int(q[4]))
				if absf(quad_area(lq)) > 0.0:          # a zero-area quad lights nothing
					ci.draw_colored_polygon(lq, _prim_colour(int(q[5]), int(q[6])))


# 0x4285b0's ring: spell = the armed one, else the hovered panel tile (Main's
# _range_ring_spell is exactly that gate); radius = the spell's range at the
# shaman's altitude (FUN_00496db0, world units); 32 segments, blinking between
# named colour 1 and the tribe fill with bit 1 of the turn counter. Returns {}
# when there is nothing to draw, else {"rim": world-unit points, "col": Color,
# "r": radius in world units}.
func spell_ring_plan() -> Dictionary:
	var spell: String = _main._range_ring_spell
	if spell == "":
		return {}
	var sh = _main._player_shaman()
	if sh == null:
		return {}
	var base: int = _main._spell_range_units(spell)
	if base <= 0:
		return {}
	var r: int = _main._cast_range(sh, base)
	var pos: Vector2i = _main._caster_pos(sh)
	var col := named(NC_DARK) if (int(_main.sim_ticks) & 2) != 0 \
		else pal(int(TRIBE_FILL[PLAYER]))
	return {"rim": ring_points(pos.x, pos.y, r, 32), "col": col, "r": r}


func _spell_ring(ci: Control) -> void:
	var plan := spell_ring_plan()
	if not plan.is_empty():
		_ground_ring(ci, plan["rim"], plan["col"])


# 0x42a300: join consecutive rim points with 1-px lines, each drawn if EITHER
# end is inside the 40-cell disc (an end we cannot project skips its segment).
func _ground_ring(ci: Control, rim: PackedVector2Array, col: Color) -> void:
	var n := rim.size()
	var scr: Array = []
	for q in rim:
		scr.append(_wu_to_screen(int(q.x), int(q.y)))
	for i in range(n):
		var a = scr[i]
		var b = scr[(i + 1) % n]
		if a != null and b != null:
			ci.draw_line(a, b, col, 1.0)


# 0x42a060 (the local player's tower) / 0x429e30 (everyone else's), as data:
# {} when nothing is drawn, else {"code": the tribe's AL0 code, "cells": the
# filled disc's radius in cells, "ring_wu": the occupant ring's radius in world
# units (0 = none), "ring_col": its colour, "centre": world units}.
func tower_plan(b: Dictionary) -> Dictionary:
	var owner: int = int(b.get("owner", -1))
	if owner < 0 or owner >= TRIBE_CODE.size():
		return {}
	var gx: int = int(b["gx"])
	var gy: int = int(b["gy"])
	var cells := 2
	var ring_r := 0
	if owner == PLAYER:
		var lodgers: Array = b.get("lodgers", [])
		var last_dt := 0
		for q in lodgers:
			if q is Dictionary:
				last_dt = int(_main.people.types[int(q.get("subtype", 2))]["dt_radius"])
		cells = tower_disc_cells(int(b.get("z", 0)), last_dt)
		if not lodgers.is_empty() and lodgers[0] is Dictionary:
			var first: int = int((lodgers[0] as Dictionary).get("subtype", 2))
			var fw := 0
			if first == 6 and _main.firewarriors != null:
				fw = _main.firewarriors.range_radius(int(b.get("z", 0)), true,
					_main.combat.arma_on(), _main.firewarriors._band_8_8,
					_main.firewarriors._range_base)
			ring_r = tower_ring_wu(first, fw)
	elif _world.fog_hides(gx, gy):
		return {}                      # another player's tower: gated on fog only
	return {"code": int(TRIBE_CODE[owner]), "cells": cells, "ring_wu": ring_r,
		"ring_col": pal(int(TRIBE_FILL[owner])),
		"centre": Vector2i(gx * WORLD_UNITS + WORLD_UNITS / 2,
			gy * WORLD_UNITS + WORLD_UNITS / 2)}


func _tower_disc(ci: Control, b: Dictionary) -> void:
	var plan := tower_plan(b)
	if plan.is_empty():
		return
	var cw: Vector2i = plan["centre"]
	var rim := ring_points(cw.x, cw.y, int(plan["cells"]) * WORLD_UNITS, 32)
	var centre = _wu_to_screen(cw.x, cw.y)
	var pts: Array = []
	for q in rim:
		pts.append(_wu_to_screen(int(q.x), int(q.y)))
	var tint := plot_colour(int(plan["code"]))
	if centre != null:
		# A triangle fan from the centre, skipping degenerate slivers: the
		# projected rim can fold or self-intersect near the globe's limb, and
		# draw_colored_polygon then fails Godot's triangulation (audit E34:
		# "Invalid polygon data, triangulation failed"). The fan's triangles
		# never overlap, so the coverage is the same as the whole polygon's.
		for i in range(32):
			var a = pts[i]
			var c2 = pts[(i + 1) % 32]
			if a == null or c2 == null:
				continue
			var e1: Vector2 = a - centre
			var e2: Vector2 = c2 - centre
			if absf(e1.cross(e2)) < 0.01:
				continue               # degenerate sliver: nothing to fill
			ci.draw_colored_polygon(PackedVector2Array([centre, a, c2]), tint)
	if int(plan["ring_wu"]) > 0:
		_ground_ring(ci, ring_points(cw.x, cw.y, int(plan["ring_wu"]), 32),
			plan["ring_col"])


# The placement preview's arm of the cell walk (D3D 0x41edb0, popTB 0x429c30):
# a cell with map bit 0x80 takes the LOCAL tribe's code (0x41edf0); with 0x100
# too (the site is refused there) it is drawn solid in named colour 9
# ([0x89c6fd], the solid quad 0x42d5b0) whenever the input-turn counter
# [0x89d184] is odd (0x41ee05), and tinted like the rest on even turns.
static func preview_cell_style(flags: int, input_turns: int) -> int:
	if (flags & 0x80) == 0:
		return 0                       # not a preview cell
	if (flags & 0x100) != 0 and (input_turns & 1) != 0:
		return 2                       # solid grey
	return 1                           # the local tribe's tint


func _draw_preview_cells(ci: Control) -> void:
	var gm = _main.get("ground_markers")
	if gm == null:
		return
	var flags: PackedInt32Array = gm.flags
	var turns := 0
	if _main.get("turn_clock") != null:
		turns = int(_main.turn_clock.input_turns)
	var tint := plot_colour(int(TRIBE_CODE[PLAYER]))
	var grey := named(NC_PREVIEW_REFUSED)
	for i in flags.size():
		var st := preview_cell_style(int(flags[i]), turns)
		if st == 0:
			continue
		var c := Vector2i(i % PopWorld.SIZE, i / PopWorld.SIZE)
		_cell_quad(ci, c, grey if st == 2 else tint)


# A one-cell quad through the projection.
func _cell_quad(ci: Control, c: Vector2i, col: Color) -> bool:
	var q := cell_quad(c)
	if not (q["pts"] as PackedVector2Array).is_empty():
		ci.draw_colored_polygon(q["pts"], col)
	return bool(q["seen"])


# The data under _cell_quad: {"seen": any corner inside the 40-cell disc (what
# counts as "this footprint cell was drawn", gating the building's icon),
# "pts": the four projected corners when ALL are inside, else empty}.
func cell_quad(c: Vector2i) -> Dictionary:
	var pts := PackedVector2Array()
	var seen := false
	var whole := true
	for corner in [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]:
		var p = _to_screen(Vector2(float(c.x), float(c.y)) + corner)
		if p == null:
			whole = false
			continue
		seen = true
		pts.append(p)
	# A cell far from the focus is foreshortened to a sliver, and the projection
	# lands its corners on whole pixels, so the quad can collapse to a line
	# (coincident corners, level 2018 cell (73,66)) or fold over itself with
	# ~zero area (level 2020 cell (91,76): corners 3 and 4 doubling back).
	# Godot cannot triangulate those ("Invalid polygon data") and they cover
	# no visible pixel, so ask Godot's own triangulator and skip what it
	# refuses - the cell still counts as "seen" for the icon gate.
	if whole and Geometry2D.triangulate_polygon(pts).is_empty():
		whole = false
	return {"seen": seen, "pts": pts if whole else PackedVector2Array()}


# Rasterise a filled disc of diameter 2r-1 (the hfx 1500+r discs) with a
# one-pixel rim in the outline colour.
func _disc(ci: Control, p: Vector2, r: int, fill: Color, rim: Color) -> void:
	var ip := p.round()
	var lim := (float(r) - 0.5) * (float(r) - 0.5)
	var inside := {}
	for j in range(-(r - 1), r):
		for i in range(-(r - 1), r):
			if float(i * i + j * j) <= lim:
				inside[Vector2i(i, j)] = true
	for q in inside:
		var edge := false
		for n in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
			if not inside.has(q + n):
				edge = true
		ci.draw_rect(Rect2(ip + Vector2(q), Vector2.ONE), rim if edge else fill)


# One of the two disc sprites 0x5255b0 blits: filled (hfx 1500+r) covers the
# whole disc, the outline (1519+r) only its rim pixels — the same raster as
# _disc, drawn as separate layers so a translucent mark blends each in turn.
func _disc_layer(ci: Control, p: Vector2, r: int, col: Color, filled: bool) -> void:
	var ip := p.round()
	var lim := (float(r) - 0.5) * (float(r) - 0.5)
	var inside := {}
	for j in range(-(r - 1), r):
		for i in range(-(r - 1), r):
			if float(i * i + j * j) <= lim:
				inside[Vector2i(i, j)] = true
	for q in inside:
		if not filled:
			var edge := false
			for n in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
				if not inside.has(q + n):
					edge = true
			if not edge:
				continue
		ci.draw_rect(Rect2(ip + Vector2(q), Vector2.ONE), col)


func _person(ci: Control, u: Dictionary, p: Vector2, dark: Color) -> void:
	var kind := String(u.get("kind", "brave"))
	var sub: int = int(u.get("subtype", 2))
	if kind == "shaman":
		sub = 7
	elif kind == "wild":
		sub = 1
	var owner: int = int(u.get("owner", 0))
	var tribe := owner
	var shape := sub
	if sub == 5:
		var seen: int = SpyScript.apparent(u)
		if owner != PLAYER:
			# An enemy spy is drawn as a BRAVE in the colour he is disguised as.
			shape = 2
			tribe = seen
		else:
			tribe = seen
	var fill: Color
	if sub == 1 or owner < 0 or owner > 3:
		fill = named(NC_GREY)
	else:
		fill = pal(int(TRIBE_FILL[clampi(tribe, 0, 3)]))
	# Own Ghost Army people are drawn with primitive flag 8: through the ghost
	# table on their own canvas item (_draw_ghosts), or, with no table for the
	# theme, at popTB's 34% as a plain blend.
	var rim := dark
	if owner == PLAYER and (int(u.get("flags2", 0)) & PersonFlags.FLAG2_GHOST) != 0:
		if _ghost_ok:
			return
		fill.a = GHOST_ALPHA_POPTB
		rim.a = GHOST_ALPHA_POPTB
	_person_mark(ci, shape, p.round(), fill, rim)


# One person mark on the popTB look (popTB 0x42a430; the D3D look draws the
# same routine's records through _draw_prims). popTB's rect fill and frame
# cover the half-open [l, r) x [t, b) (overview_d3d.md 6.4: the fill 0x518720
# runs r - l columns by b - t rows; the frame 0x5157c0 is the pinwheel of four
# spans poptb_frame_px lists), 8 x 4 for the preacher's bars. Its triangle
# 0x5183a0 and line are unread; they keep Godot's polygon and polyline here.
func _person_mark(ci: Control, shape: int, ip: Vector2, fill: Color, dark: Color) -> void:
	var x := int(ip.x)
	var y := int(ip.y)
	match shape:
		1, 2:
			_disc(ci, ip, 3, fill, dark)
		3:   # warrior: a diamond, outlined by four lines
			var d := PackedVector2Array([ip + Vector2(-3, 0), ip + Vector2(0, -3),
				ip + Vector2(3, 0), ip + Vector2(0, 3)])
			ci.draw_colored_polygon(d, fill)
			ci.draw_polyline(PackedVector2Array([d[0], d[1], d[2], d[3], d[0]]), dark, 1.0)
		4, 6:   # preacher: two crossing bars; firewarrior: a square. Every rect
			# is filled, then every rect is outlined (0x42a648.., 0x42a7a0..).
			var rects := person_rects(shape, x, y)
			for r in rects:
				ci.draw_rect(poptb_rect(r[0], r[1], r[2], r[3]), fill)
			for r in rects:
				for q in poptb_frame_rects(r[0], r[1], r[2], r[3]):
					ci.draw_rect(q, dark)
		5:   # (own) spy: a triangle, outline 1 px left (flag 4)
			var t := PackedVector2Array([ip + Vector2(-4, 4), ip + Vector2(0, -4),
				ip + Vector2(4, 4)])
			ci.draw_colored_polygon(t, fill)
			var o := Vector2(-1, 0)
			ci.draw_polyline(PackedVector2Array([t[0] + o, t[1] + o, t[2] + o, t[0] + o]),
				dark, 1.0)
		7:
			_disc(ci, ip, 4, fill, dark)
		8:
			_disc(ci, ip, 6, fill, dark)
		_:
			_disc(ci, ip, 3, fill, dark)



# --- popTB's rect / frame coverage and the ghost table (R8) -------------------

# 0x518720 (vtable +0x0c): fill r - l columns by b - t rows from (l, t),
# after clipping (0x52b770); the half-open [l, r) x [t, b).
static func poptb_rect(l: int, t: int, r: int, b: int) -> Rect2:
	return Rect2(l, t, maxi(r - l, 0), maxi(b - t, 0))


# 0x5157c0 (vtable +0x08), with w = r - l and h = b - t (0x52b8c0 / 0x52b8d0):
# hspan(l, t, w - 1), vspan(r - 1, t, h - 1), hspan(l + 1, b - 1, w - 1),
# vspan(l, t + 1, h - 1) through the object's span primitives (+0x20 / +0x24)
# — a pinwheel that covers the border of [l, r) x [t, b) once per pixel.
static func poptb_frame_rects(l: int, t: int, r: int, b: int) -> Array:
	var w := r - l
	var h := b - t
	return [Rect2(l, t, w - 1, 1), Rect2(r - 1, t, 1, h - 1),
		Rect2(l + 1, b - 1, w - 1, 1), Rect2(l, t + 1, 1, h - 1)]


static func _rect_px(q: Rect2) -> Array:
	var out: Array = []
	for j in range(int(q.position.y), int(q.end.y)):
		for i in range(int(q.position.x), int(q.end.x)):
			out.append(Vector2i(i, j))
	return out


# Pixels whose centre lies in the triangle (edges included): the reading the
# canvas's own polygon fill gives, standing in for popTB's unread triangle
# 0x5183a0.
static func _tri_px(a: Vector2i, b: Vector2i, c: Vector2i) -> Array:
	var out: Array = []
	var x0 := mini(a.x, mini(b.x, c.x))
	var x1 := maxi(a.x, maxi(b.x, c.x))
	var y0 := mini(a.y, mini(b.y, c.y))
	var y1 := maxi(a.y, maxi(b.y, c.y))
	var fa := Vector2(a)
	var fb := Vector2(b)
	var fc := Vector2(c)
	var area := (fb - fa).cross(fc - fa)
	if absf(area) < 1e-9:
		return out
	for j in range(y0, y1 + 1):
		for i in range(x0, x1 + 1):
			var p := Vector2(i + 0.5, j + 0.5)
			var w0 := (fb - fa).cross(p - fa) / area
			var w1 := (fc - fb).cross(p - fb) / area
			var w2 := (fa - fc).cross(p - fc) / area
			if w0 >= 0.0 and w1 >= 0.0 and w2 >= 0.0:
				out.append(Vector2i(i, j))
	return out


# A one-pixel line, endpoints included (Bresenham), standing in for popTB's
# unread line primitive.
static func _line_px(a: Vector2i, b: Vector2i) -> Array:
	var out: Array = []
	var dx := absi(b.x - a.x)
	var dy := -absi(b.y - a.y)
	var sx := 1 if a.x < b.x else -1
	var sy := 1 if a.y < b.y else -1
	var e := dx + dy
	var p := a
	while true:
		out.append(p)
		if p == b:
			break
		var e2 := 2 * e
		if e2 >= dy:
			e += dy
			p.x += sx
		if e2 <= dx:
			e += dx
			p.y += sy
	return out


# The disc sprites 0x5255b0 blits (hfx 1500 + r filled, 1519 + r outline):
# [all pixels, rim pixels], offsets from the centre.
static func _disc_px(r: int) -> Array:
	var lim := (float(r) - 0.5) * (float(r) - 0.5)
	var inside := {}
	for j in range(-(r - 1), r):
		for i in range(-(r - 1), r):
			if float(i * i + j * j) <= lim:
				inside[Vector2i(i, j)] = true
	var rim: Array = []
	for q in inside:
		for n in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
			if not inside.has(q + n):
				rim.append(q)
				break
	return [inside.keys(), rim]


# One popTB person mark (0x42a430) as the primitives it draws, in order, each
# a list of pixels: [[pixels, colour index], ...]. Under flag 8 every one of
# them rewrites what is already in the frame, so a pixel two primitives cover
# compounds: dst = T[c2][T[c1][dst]].
static func poptb_mark_layers(shape: int, x: int, y: int, fill: int, dark: int) -> Array:
	var p := Vector2i(x, y)
	match shape:
		3:
			return [[_tri_px(p + Vector2i(-3, 0), p + Vector2i(0, -3), p + Vector2i(3, 0)), fill],
				[_tri_px(p + Vector2i(-3, 0), p + Vector2i(0, 3), p + Vector2i(3, 0)), fill],
				[_line_px(p + Vector2i(-3, 0), p + Vector2i(0, -3)), dark],
				[_line_px(p + Vector2i(0, -3), p + Vector2i(3, 0)), dark],
				[_line_px(p + Vector2i(3, 0), p + Vector2i(0, 3)), dark],
				[_line_px(p + Vector2i(0, 3), p + Vector2i(-3, 0)), dark]]
		4, 6:
			var out: Array = []
			var rs := person_rects(shape, x, y)
			for r in rs:
				out.append([_rect_px(poptb_rect(r[0], r[1], r[2], r[3])), fill])
			for r in rs:
				for q in poptb_frame_rects(r[0], r[1], r[2], r[3]):
					out.append([_rect_px(q), dark])
			return out
		5:
			var a := p + Vector2i(-4, 4)
			var b := p + Vector2i(0, -4)
			var c := p + Vector2i(4, 4)
			var o := Vector2i(-1, 0)
			return [[_tri_px(a, b, c), fill], [_line_px(a + o, b + o), dark],
				[_line_px(b + o, c + o), dark], [_line_px(c + o, a + o), dark]]
	var rr := 3
	if shape == 7:
		rr = 4
	elif shape == 8:
		rr = 6
	var d := _disc_px(rr)
	var all: Array = []
	for q in d[0]:
		all.append(p + q)
	var rim: Array = []
	for q in d[1]:
		rim.append(p + q)
	return [[all, fill], [rim, dark]]


# The layers folded per pixel: pixel -> PackedInt32Array of the colour indices
# that rewrite it, in draw order.
static func ghost_chains(layers: Array) -> Dictionary:
	var out := {}
	for L in layers:
		for q in (L[0] as Array):
			if not out.has(q):
				out[q] = PackedInt32Array()
			var ch: PackedInt32Array = out[q]
			ch.append(int(L[1]))
			out[q] = ch
	return out


# The CPU twin of render/overview_ghost.gdshader's fold: `table` is ghost0
# (row = drawn index, column = index under it).
static func ghost_apply(table: PackedByteArray, dst: int, chain: PackedInt32Array) -> int:
	var v := dst
	for c in chain:
		v = table[(c << 8) | v]
	return v


func _load_ghost_table(theme: String) -> void:
	_ghost_ok = false
	var gimg := Image.load_from_file(LANDSCAPE_DIR + "ghostidx_%s.png" % theme) \
		if FileAccess.file_exists(LANDSCAPE_DIR + "ghostidx_%s.png" % theme) else null
	if gimg == null or _palette.size() < 256 or _ghost_mat == null:
		return
	gimg.convert(Image.FORMAT_R8)
	var pimg := Image.create(256, 1, false, Image.FORMAT_RGB8)
	for i in range(256):
		pimg.set_pixel(i, 0, _palette[i])
	_ghost_mat.set_shader_parameter("ghost_tex", ImageTexture.create_from_image(gimg))
	_ghost_mat.set_shader_parameter("pal_tex", ImageTexture.create_from_image(pimg))
	_ghost_ok = true


# The palette INDEX of a named colour slot ([0x884c8c + n], named_colours.json
# entry [index, r, g, b]).
func _named_index(slot: int) -> int:
	if _named is Array and slot < (_named as Array).size():
		return int((_named[slot] as Array)[0])
	return -1


# popTB's own Ghost Army marks (flag 8, 0x42a44c): each pixel a 1-px quad whose
# COLOUR carries up to four drawn indices (r, g, b, a = index / 255, in draw
# order) and UV.x their count; the shader finds the palette index under the
# pixel and folds the chain through the ghost table. Drawn after every other
# icon (residual: a ghost under a later mark, or two overlapping ghosts, does
# not compound with it as the engine's single frame would).
func _draw_ghosts(ci: Control) -> void:
	if build != "poptb" or not _ghost_ok or _main == null or _world == null:
		return
	var dark := _named_index(NC_DARK)
	if dark < 0:
		return
	for u in _main.units:
		var node = u.get("node")
		if node == null or not is_instance_valid(node) or not node.visible:
			continue
		if int(u.get("owner", 0)) != PLAYER \
				or (int(u.get("flags2", 0)) & PersonFlags.FLAG2_GHOST) == 0:
			continue
		var p = _to_screen(Vector2(float(u.get("fx", u.get("gx", 0))),
			float(u.get("fy", u.get("gy", 0)))))
		if p == null:
			continue
		var kind := String(u.get("kind", "brave"))
		var sub: int = int(u.get("subtype", 2))
		if kind == "shaman":
			sub = 7
		elif kind == "wild":
			sub = 1
		var shape := sub
		var tribe := PLAYER
		if sub == 5:
			tribe = SpyScript.apparent(u)
		var fill: int = _named_index(NC_GREY) if sub == 1 \
			else int(TRIBE_FILL[clampi(tribe, 0, 3)])
		var ip: Vector2 = (p as Vector2).round()
		var chains := ghost_chains(poptb_mark_layers(shape, int(ip.x), int(ip.y), fill, dark))
		for q in chains:
			var ch: PackedInt32Array = chains[q]
			var n := mini(ch.size(), 4)
			var col := Color(0, 0, 0, 0)
			for k in range(n):
				col[k] = float(ch[k]) / 255.0
			var o := Vector2(q)
			var pts := PackedVector2Array([o, o + Vector2(1, 0), o + Vector2(1, 1), o + Vector2(0, 1)])
			var uv := Vector2(float(n), 0.0)
			ci.draw_primitive(pts, PackedColorArray([col, col, col, col]),
				PackedVector2Array([uv, uv, uv, uv]))
