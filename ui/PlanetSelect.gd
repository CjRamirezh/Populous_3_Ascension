extends Control
#
# THE PLANET SELECT — game state 10, the solar system between levels.
# popTB.exe `process_pls` FUN_0041fab0 (D3D 0x410e20); decoded 2026-10-14,
# reasoning in docs/formats/panel-ui.md ("The planet-select screen, decoded").
#
# The engine draws this screen with a small software 3D renderer of its own
# into a 640x480 8-bit frame (FUN_0041fc50: 0x6701a0/a4 = 640x480, centre
# 320,240, focal [0x65403c] = 400). So does this: every point is projected by
# the engine's arithmetic in 2D, primitives are depth-sorted far to near
# (FUN_004102b0's bucket walk), and the finished 640x480 frame is scaled to
# the window, letterboxed, like ui/TitleScreen.gd.
#
#   THE SYSTEM   gamedata/panel/plsdata.json (deciphered plsdata.dat): 25
#                bodies, one per level — the sun is level 25 — each orbiting its
#                parent in the y = 0 plane: pos = parent + R(angle) * orbit,
#                angle += velocity * dt * 10 degrees (FUN_00421140)
#   THE CAMERA   FUN_00420d90 + FUN_0040e640: it sits on the line from the sun
#                through the selected planet, d = 150 * (k + 10) / 30 beyond
#                it and d/3 above, looking at it; both the eye and the look
#                point CHASE their targets with a constant jerk (accel += 30 or
#                60 * dt) from (0, 2500, 200) / the sun on entry. k = 30, and
#                launching counts it down a frame at a time — the zoom in.
#   THE RINGS    one per (parent, orbit) group, coloured by plscv ramp: dim for
#                rings with no level played, blue for one holding an earlier
#                level, white for the selected level's (FUN_00420d90 0x420e2b)
#   THE BAR      plspanel sprite 0 at the bottom, a stud per selectable level
#                (table 0x57b978), the selected one ringed, the eye button,
#                and the caption "%02d : %s" at y = 400 (FUN_00419e50)
#
# DECODED AS A NEGATIVE: the 1000 stars' and the sprites' random placement
# uses the engine's RNG with OUR seed, and no fixed seed exists to copy — the
# engine draws from the live sound/visual RNG [0x88420a] (popTB's twin of D3D
# 0x89bc72 — not the game RNG, corrected 2026-10-22), never reseeded on this screen
# (docs/engine/globe-renderer.md "Star and sprite seeds"; render_ui_r1.md 4).
# (The unselected bodies are LIT — LIT_BODIES below; the black 1.02 frames were
# a CRLF-damaged plsnoise.dat in one install, DECODED from code 2026-10-22,
# globe-renderer.md §7.) The ring brush is DECODED and drawn per pixel by the
# engine's own DDA and lookups (ui/RingBrush.gd, oracle ring_line), over an
# 8-bit frame that holds what the screen drew under the rings (see
# _ring_raster_prims for the residuals).
#
# THE SELECTED GLOBE IS DECODED (docs/engine/globe-renderer.md, popTB 0x40e9e0):
# the very object that draws the in-game overview — the flat 128x128 torus
# around a focus, `d * 2Rc / (|d|^2 + c^2)`, c = 40 — with `plstx` as a 2x2
# array of 256x256 blocks at FOUR texels per cell, shaded in screen space
# through `plsft0` rows 20..63, the focus sliding ONE CELL per drawn frame
# (focus x -= 0x200, y = 0). The centre and radius are the projected centre and
# silhouette radius of the plssphr sphere it replaces. render/planet_shade
# .gdshader draws it into a SubViewport, which is then depth-sorted as one item.
# The one OURS here: the spin is time-based at 40 cells/s (the main loop's
# DrawFrameRateLimit default 40 is the frames-per-second the engine's
# per-frame step implies).

# THE D3D LOOK (the default, `Settings.planets == "d3d"`): everything above is
# popTB.exe's software screen, kept for the software-build footage under
# `--gfx planets=poptb`. D3DPopTB.exe — the executable a GOG install runs —
# draws every body (selected or not) as a screen-space sphere textured with its
# own level's world map and the sun from sun.png, and the orbit rings as
# ring.png ribbons; there is no selected-planet globe. Geometry in
# ui/PlanetD3D.gd, held to the engine's own routines by tests/planet_d3d_tests.gd;
# docs/formats/leftover-files.md "The D3D planet-select screen". The frame is
# ALWAYS 640x480, DECODED: process_pls sets 640x480x16 on entry (0x410e20,
# "setting 640x480x16") and pins the projection to (320, 240), so drawing the
# 640x480 design frame scaled to the window is the engine's behaviour at any
# game resolution.

signal launched(level: int)
# ESC (FUN_0042cde0 from the key handler, popTB FUN_004e80f0): Main opens the
# engine's menu 21 over this screen (ui/PauseMenu.gd PLANET_MENU). While it is
# up the menu owns input and the hardware pointer (`menu_open`).
signal menu_requested

const BitmapFont = preload("res://ui/BitmapFont.gd")
const RingBrush = preload("res://ui/RingBrush.gd")
const PlanetD3D = preload("res://ui/PlanetD3D.gd")
const LevelStats = preload("res://sim/LevelStats.gd")
const PlanetSelectAscension = preload("res://ui/PlanetSelectAscension.gd")
const UwSolarSystem = preload("res://ui/UwSolarSystem.gd")

const W := 640
const H := 480
const CX := 320
const CY := 240
const FOCAL := 400.0                       # [0x65403c]
const NEAR := 10.0                         # `<= 10.0` culls (FUN_0040eac0)

# The level bar's hit table, popTB 0x57b978: {kind, x, y} per level 1..25,
# relative to the bar; kind 0/1/2 = small/medium/large stud.
const SLOTS := [
	[0, 34, 27], [0, 54, 27], [0, 74, 27], [0, 94, 27], [1, 114, 25],
	[2, 137, 23], [1, 168, 25], [2, 191, 23], [1, 224, 25], [1, 249, 25],
	[2, 270, 23], [2, 298, 23], [1, 329, 25], [1, 354, 25], [1, 379, 25],
	[1, 408, 8], [1, 412, 19], [1, 412, 30], [1, 408, 41], [1, 442, 12],
	[1, 442, 38], [2, 466, 23], [2, 495, 23], [2, 523, 23], [2, 551, 23],
]
# The ring around the selected stud: sprite by kind, offset 0x57bc50.
const GLOW_SPRITE := [9, 8, 7]
const GLOW_OFF := [Vector2i(7, 5), Vector2i(8, 6), Vector2i(5, 6)]
const EYE_AT := Vector2i(0x241, 0x1ae)     # (577, 430), FUN_00419e50
const CAPTION_Y := 400
const K_START := 30                        # [0x664ba4] = 0x1e, FUN_004202f0

var campaign = null                        # sim/Campaign.gd
var text: Callable = Callable()            # lang00 id -> String
var pointer_override := Vector2(-1, -1)    # verification: a pinned pointer (real px)

var bodies: Array = []
var rings: Array = []
var sphere_v: Array = []
var sphere_f: Array = []
var stars: Array = []                      # Vector3
var sprites: Array = []                    # [Vector3, Texture2D]
var shades := {}
var _ring_ok := -1                         # -1 not built, 0 no data, 1 ready
var _ring_tabs: Array = []                 # PackedByteArray per ramp (plscv closure)
var _ring_rgb := PackedColorArray()
var _ring_raster = null                    # ui/RingBrush.gd
var _ring_letter := ""                     # the theme the tables were built for
var _letter_level := -1                    # _screen_letter's cache
var _letter_cached := ""
var _ring_full := false                    # whole 256-entry tables (else the closure)
var _ring_index := {}                      # Color8 key -> palette index (exact)
var _ring_pal := PackedColorArray()        # the screen's palette, when full
var _ring_bodies: Array = []               # this frame's [z, centre, r, index, globe]
var _ring_spr_idx := {}                    # texture id -> [w, h, PackedInt32Array]
var sel := 0                               # [0x664ba0], a body index
var next_pick := 0                         # [0x664b9c]
var sun := 0                               # [0x664b98]
var k := K_START
var launching := false
var menu_open := false
var _launch_t := 0.0
var _k_accum := 0.0
var _sun_spin := 0.0                       # [0x57c270]
var _globe_spin := 0.0                     # [0x5781d4], in CELLS (512 world units each)
var cam := {}
var look := {}
var _f := Vector3.FORWARD
var _r := Vector3.RIGHT
var _u := Vector3.UP
var _tex := {}
var _panel := {}
var _caption_font = null
var _hover_slot := -1
var _hover_eye := false
var _pressed_eye := false
var _pressed_slot := -1
# The tooltip (FUN_0041a4a0): the help id last asked for and when it changed.
var _tip_id := -1
var _tip_t0 := 0
var _tip_font = null
var _tip_tiles := {}
var now_ms_override := -1                  # tests: a pinned clock
var _rng := 0x75bcd15

# THE D3D LOOK (Settings.planets == "d3d", the default: D3DPopTB.exe's own
# screen, leftover-files.md "The D3D planet-select screen"). Three children draw
# BEHIND this control (so the bar, drawn here, stays on top): the sky (stars and
# sprites, nearest-filtered), the bodies and rings (bilinear + WRAP, as the
# engine's textures are), and an additive pass for the specular colour that the
# canvas cannot add per vertex. ui/PlanetD3D.gd builds the geometry.
var d3d_look := true                       # Main: settings.planets == "d3d"
var corona_pls := false                    # Main: settings.planet_corona == "pls"
var _frame_adv := 0.0                      # drawn frames (at 40/s) since the sun's shimmer last advanced
var _d3d_phase := 0.0                     # the bodies' U0 (+8): += 0.02 per drawn frame
var _sky: Control = null
var _scene: Control = null
var _items: Array = []                     # RS canvas items under _scene, reused per frame
var _items_used := 0
var _add_mat: CanvasItemMaterial = null    # the specular pass's additive blend
var _ring_mat: ShaderMaterial = null       # ring.png + the z-test against the bodies
# This frame's drawn bodies as depth occluders for the rings, one entry each:
# [cx, cy, R, cover, z2, dz, corona] (PlanetD3D.body_depth / occluder_depth).
var occluders: Array = []
var _d3d_tex := {}                         # level -> ImageTexture, the plstx box-reduced to 256x256
var _shim_pu := PackedFloat64Array()       # the sun's per-vertex shimmer phases / rates
var _shim_pv := PackedFloat64Array()
var _shim_ru := PackedFloat64Array()
var _shim_rv := PackedFloat64Array()
const SHIM_SLOTS := 2048                   # 0x8000 / 4: the engine's table size
const SPEC_DEVICE := true                  # [cfg+0x6dc]: Gouraud specular, any device since ~1999
const D3D_FRAME_RATE := 40.0               # DrawFrameRateLimit's default: the +0.02 phase is per DRAWN frame
const D3D_SPIN_PER_FRAME := 0.02           # 0x455810's body +8 advance

# THE ASCENSION SCREEN (OURS, ui/PlanetSelectAscension.gd): a 3D scene that
# replaces only the sky, bodies and rings; this script keeps the system, the
# camera, the input and the bar. `asc_wanted` (Main: the Ascension edition
# with Settings.planet_screen == "ascension") is polled every frame, so the
# look toggle swaps the two screens live.
var asc_wanted: Callable = Callable()
var asc = null                             # the PlanetSelectAscension node while shown
# The Ascension screen's sub-looks, {"sun", "sky", "planets"} -> the
# Settings.solar_* values; polled by the node each frame (Main sets it).
var asc_look: Callable = Callable()

# THE UNDISCOVERED WORLDS SOLAR SYSTEM (OURS, Ascension edition only; set
# before the node enters the tree — ui/UwSolarSystem.gd, docs/ascension/
# README.md "Undiscovered Worlds solar system"). The same screen over the
# expansion's twelve worlds: the bodies come from a layout instead of
# plsdata.json, `level` is the world's NUMBER 1..12 (the sun is 0), the
# planet maps are painted from each world's own level, the bar is a twelve-stud
# cut of plspanel's own bar, and a click on a planet selects it (a second click
# on the selected one starts it). `campaign` is then a UwSolarSystem.Progress
# (the in-order unlocks). With `uw` false nothing here changes the base screen.
var uw := false
var uw_layout := UwSolarSystem.DEFAULT_LAYOUT
# Drive step() from this node's own _process (the front end, where Main's own
# _process is off). The in-level screen is stepped by Main.
var self_step := false
var _uw_bar: Texture2D = null
var _hover_body := -1
# The UW bar: plspanel's 638-wide bar cut to its first twelve holes (x < 322,
# slot 12's large stud ends at x 319) and its eye end (x >= 574, slot 25's
# stud ends at 572): 386 px, the eye 324 px into it at the bar's own y.
const UW_BAR_LEFT := 322
const UW_BAR_RIGHT := 574
const UW_EYE_IN_BAR := Vector2i(UW_BAR_LEFT + 576 - UW_BAR_RIGHT, 11)


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	# AND offsets: set_anchors_preset alone left this control 0x0 under its
	# CanvasLayer, so the GUI never routed a single click to it (keys still
	# arrived through _unhandled_key_input) - the eye button could not be
	# clicked. tests/planet_d3d_tests.gd clicks it at 720p and 1080p.
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_load()
	if d3d_look:
		_make_d3d_nodes()


static func _json(path: String):
	if not FileAccess.file_exists(path):
		return null
	return JSON.parse_string(FileAccess.get_file_as_string(path))


func _png(path: String) -> Texture2D:
	if _tex.has(path):
		return _tex[path]
	var t: Texture2D = null
	if FileAccess.file_exists(path):
		var img := Image.load_from_file(path)
		if img != null and not img.is_empty():
			t = ImageTexture.create_from_image(img)
	_tex[path] = t
	return t


func have_data() -> bool:
	return not bodies.is_empty() and not sphere_v.is_empty()


func _load() -> void:
	var d = _json("res://gamedata/panel/plsdata.json")
	if uw:
		d = {"bodies": UwSolarSystem.bodies(uw_layout)}
	if d is Dictionary:
		for b in d.get("bodies", []):
			bodies.append({"index": int(b["index"]), "radius": float(b["radius"]),
				"parent": int(b["parent"]), "orbit": float(b["orbit"]),
				"angle": float(b["angle"]), "velocity": float(b["velocity"]),
				"level": int(b["level"]), "pos": Vector3.ZERO})
	for i in range(bodies.size()):
		if int(bodies[i]["parent"]) < 0:
			sun = i
	# The rings: bodies sharing a parent and an orbit radius (within 0.1)
	# are ONE ring (FUN_004202f0 0x420... the `local_260 - 0.1 < r < +0.1`
	# merge). Members in file order.
	for i in range(bodies.size()):
		var b: Dictionary = bodies[i]
		if int(b["parent"]) < 0:
			continue
		var found := false
		for rg in rings:
			if int(rg["parent"]) == int(b["parent"]) \
					and absf(float(rg["radius"]) - float(b["orbit"])) < 0.1:
				(rg["members"] as Array).append(i)
				b["ring"] = rings.find(rg)
				found = true
				break
		if not found:
			b["ring"] = rings.size()
			rings.append({"parent": int(b["parent"]), "radius": float(b["orbit"]),
				"members": [i], "state": 0})
	var s = _json("res://gamedata/panel/plssphr.json")
	if s is Dictionary:
		for v in s.get("vertices", []):
			sphere_v.append(Vector3(float(v[0]), float(v[1]), float(v[2])))
		sphere_f = s.get("faces", [])
	var sh = _json("res://gamedata/panel/planet_shades.json")
	if sh is Dictionary:
		shades = sh
	var p = _json("res://gamedata/panel/panel.json")
	if p is Dictionary:
		_panel = p
	_caption_font = BitmapFont.load_font("res://gamedata/fe_fonts/", 3, "fe")
	_make_sky()


# --- the engine's RNG, for the sky ---------------------------------------
func _rand() -> int:
	var t := (_rng * 0x24a1 + 0x24df) & 0xffffffff
	_rng = ((t >> 13) | (t << 19)) & 0xffffffff
	return _rng


# FUN_00410640(1000): a point cloud in a 10000 cube; FUN_004202f0's sprites:
# 12 of plsspace 0..5 in a 1,000,000 cube (|p| >= 100000) and 100 of 6..13
# in a 100,000 cube (|p| >= 1000). Drawn 1:1, centred on the projection.
func _make_sky() -> void:
	for _i in range(1000):
		var x := (_rand() % 10000) - 5000
		var y := (_rand() % 10000) - 5000
		var z := (_rand() % 10000) - 5000
		stars.append(Vector3(x, y, z))
	var space: Dictionary = _panel.get("space", {})
	for i in range(12):
		var v := Vector3.ZERO
		while v.length() < 100000.0:
			v = Vector3((_rand() % 1000000) - 500000, (_rand() % 1000000) - 500000,
				(_rand() % 1000000) - 500000)
		sprites.append([v, _space_tex(space, i % 6)])
	for _i in range(100):
		var v := Vector3.ZERO
		while v.length() < 1000.0:
			v = Vector3((_rand() % 100000) - 50000, (_rand() % 100000) - 50000,
				(_rand() % 100000) - 50000)
		sprites.append([v, _space_tex(space, 6 + (_rand() & 7))])


func _space_tex(space: Dictionary, i: int) -> Texture2D:
	var e = space.get(str(i), null)
	if e == null:
		return null
	return _png("res://gamedata/panel/" + String(e["file"]))


func _panel_tex(i: int) -> Texture2D:
	var e = (_panel.get("panel", {}) as Dictionary).get(str(i), null)
	if e == null:
		return null
	return _png("res://gamedata/panel/" + String(e["file"]))


# --- opening --------------------------------------------------------------

func body_of_level(level: int) -> int:
	for i in range(bodies.size()):
		if int(bodies[i]["level"]) == level:
			return i
	return -1


# Enter the screen with `level` chosen (the chooser's [0x664b9c]).
func open(level: int) -> void:
	next_pick = maxi(0, body_of_level(level))
	sel = next_pick
	k = K_START
	launching = false
	_launch_t = 0.0
	# FUN_0040e360: the eye starts high over the sun, the look point AT it;
	# a selection the chase has not seen yet starts the flight (state 1).
	cam = {"pos": Vector3(0, 2500, 200), "target": Vector3.ZERO, "speed": 0.0,
		"accel": 0.0, "state": 1, "rate": 30.0}
	look = {"pos": Vector3.ZERO, "target": Vector3.ZERO, "speed": 0.0,
		"accel": 0.0, "state": 1, "rate": 60.0}
	_positions(0.0)
	_targets(0.0)


func selected_level() -> int:
	return int(bodies[sel]["level"]) if sel >= 0 and sel < bodies.size() else 0


# The levels the bar and the cycle run over: 25, or the expansion's 12.
func level_count() -> int:
	return UwSolarSystem.COUNT if uw else SLOTS.size()


func _selectable(level: int) -> bool:
	if campaign == null:
		return level == selected_level()
	return campaign.is_selectable(level)


func _completed(level: int) -> bool:
	return campaign != null and campaign.is_completed(level)


# --- the frame ------------------------------------------------------------

func step(dt: float) -> void:
	if not have_data():
		return
	dt = minf(dt, 1.0)                       # 0x41fe0e: capped at 1000 ms
	if launching:
		_launch_t += dt
		if k < 1:
			launching = false
			launched.emit(selected_level())
			return
		if _launch_t > 0.2:                  # 0x420dcf: 200 ms, then a frame a step
			_k_accum += dt
			while _k_accum >= 1.0 / 40.0 and k > 0:
				_k_accum -= 1.0 / 40.0
				k -= 1
	_positions(dt)
	_targets(dt)
	_chase(cam, dt)
	_chase(look, dt)
	_basis()
	_sync_ascension()
	if asc != null:
		asc.step(dt)
	_globe_spin -= dt * GLOBE_SPIN_CELLS_PER_S   # [0x5781d4] -= 0x200 a frame
	_d3d_phase = fposmod(_d3d_phase + dt * D3D_FRAME_RATE * D3D_SPIN_PER_FRAME, 1.0)
	_frame_adv += dt * D3D_FRAME_RATE
	queue_redraw()
	if _scene != null and asc == null:
		_sky.queue_redraw()
		_scene.queue_redraw()


# Show the Ascension screen exactly while it is wanted (live, both ways).
func _sync_ascension() -> void:
	var want: bool = asc_wanted.is_valid() and bool(asc_wanted.call())
	if want and asc == null:
		asc = PlanetSelectAscension.new(self)
		add_child(asc)
		move_child(asc, 0)
		asc.step(0.0)
	elif not want and asc != null:
		asc.queue_free()
		asc = null
	for c in [_sky, _scene]:
		if c != null:
			(c as Control).visible = asc == null


# FUN_00421140 (D3D 0x4125a0), ONE tree walk a frame from the sun
# ([0x5f13a8]; the caller 0x412297): each body is placed exactly once — from its
# orbit GROUP's parent (group+0, already placed this frame) and the group's
# radius (group+0xc), at the CURRENT angle, then its angle moves on
# (`+= velocity * dt * 10`, wrapped into 0..360) and its children's groups are
# walked (body+4 count, body+8 group list; group+4/+8 the members). The ring of
# the same group is then built from the same parent position (0x4122b1..), so
# a body is always ON its ring. Our earlier walk restarted at every body and
# re-placed (and re-advanced) every ancestor once per descendant, which moved
# the worlds with moons 3-5x too fast and left each moon placed against its
# parent's position of a few re-placements earlier — off its own ring.
func _positions(dt: float) -> void:
	var done := {}
	for i in range(bodies.size()):
		_place(i, dt, done)


# The engine's sin/cos lookup: the angle times 16 (0x58f064), truncated
# (`_ftol`, 0x55bc54), indexes 5,760-entry float tables — cos at 0x5f15a8 (x),
# sin at 0x5f6fa8 (z); both bodies (0x412610..0x412643) and ring points
# (0x412344..0x412396) go through it. The tables are filled once, on the
# planet select's first open (0x41106d..0x4110a2, guarded by [0x599a38]):
# entry i = float32 of cos / sin (x87 fcos / fsin) of i * the double at
# 0x58f020, 0.001090830781875 — pi / 2880 cut short, one sixteenth of a
# degree. DECODED 2026-11-05; oracle planet_trig runs the filler.
const TRIG_STEP := 0.001090830781875


static func trig_entry(i: int) -> Vector2:
	var f := PackedFloat32Array([cos(float(i) * TRIG_STEP), sin(float(i) * TRIG_STEP)])
	return Vector2(f[0], f[1])


static func orbit_dir(angle_deg: float) -> Vector2:
	return trig_entry(int(angle_deg * 16.0))


func _place(i: int, dt: float, done: Dictionary) -> void:
	if done.has(i):
		return
	done[i] = true
	var b: Dictionary = bodies[i]
	if int(b["parent"]) < 0:
		b["pos"] = Vector3.ZERO
	else:
		var pi := int(b["parent"])
		_place(pi, dt, done)
		var pp: Vector3 = bodies[pi]["pos"]
		var r := float(rings[int(b["ring"])]["radius"]) if b.has("ring") else float(b["orbit"])
		var d := orbit_dir(float(b["angle"]))
		b["pos"] = Vector3(pp.x + d.x * r, pp.y, pp.z + d.y * r)
	b["angle"] = fposmod(float(b["angle"]) + float(b["velocity"]) * dt * 10.0, 360.0)


# One orbit ring's points in WORLD space, as 0x4122b1..0x4123c9 rebuilds them
# every frame: n = 100 (FUN_00410580), point j at parent + (cos, 0, sin)(a_j) *
# radius, a_j accumulated in 1/16-degree units by (360 / n) * 16 on the FPU
# stack and truncated per point — the same lookup the bodies use.
func ring_points(rg: Dictionary, n: int = 100) -> Array:
	var c: Vector3 = bodies[int(rg["parent"])]["pos"]
	var r := float(rg["radius"])
	var stp := 360.0 / float(n) * 16.0
	var acc := 0.0
	var out: Array = []
	for _j in range(n):
		var a := deg_to_rad(float(int(acc)) / 16.0)
		out.append(Vector3(c.x + cos(a) * r, c.y, c.z + sin(a) * r))
		acc += stp
	return out


# FUN_00420d90's targets, and the rings' and spheres' states.
func _targets(dt: float) -> void:
	for rg in rings:
		rg["state"] = 0
		for m in rg["members"]:
			if next_pick < int(m):
				rg["state"] = 1
				break
			if next_pick == int(m):
				rg["state"] = 2
				break
	var S: Vector3 = bodies[sun]["pos"]
	var T: Vector3 = bodies[sel]["pos"]
	var base := 150.0
	var L := T
	if sel == sun:
		_sun_spin = fposmod(_sun_spin + dt * 5.0, 360.0)
		var a := deg_to_rad(_sun_spin)
		L = Vector3(S.x + cos(a) * 800.0, 200.0, S.z + sin(a) * 800.0)
		base = 500.0
	var dirv := (S - L)
	dirv = dirv / maxf(dirv.length(), 0.001)
	var d := base * float(k + 10) / 30.0
	cam["target"] = L - dirv * d + Vector3(0, base / 3.0 * float(k + 10) / 30.0, 0)
	look["target"] = L
	if int(cam.get("sel", -2)) != sel:
		cam["sel"] = sel
		cam["state"] = 1
	if int(look.get("sel", -2)) != sel:
		look["sel"] = sel
		look["state"] = 1


# FUN_0040e640: a constant-jerk chase that snaps the frame it would overshoot.
func _chase(c: Dictionary, dt: float) -> void:
	if int(c["state"]) != 1:
		c["pos"] = c["target"]
		return
	var pos: Vector3 = c["pos"]
	var tgt: Vector3 = c["target"]
	var diff := tgt - pos
	var dist := diff.length()
	var arrive := 1e8 if float(c["speed"]) == 0.0 else dist / float(c["speed"])
	if dist > 0.0 and dt <= arrive:
		c["accel"] = float(c["accel"]) + float(c["rate"]) * dt
		c["speed"] = float(c["speed"]) + float(c["accel"]) * dt
		var stepv := float(c["speed"]) * dt * 0.9
		c["pos"] = pos + diff / dist * stepv
		return
	c["pos"] = tgt
	c["state"] = 2
	c["accel"] = 0.0
	c["speed"] = float(c["speed"]) * 0.8


# FUN_0040e7f0: forward, right = (f.z, 0, -f.x) normalised, up = f x r.
# Left-handed: x right, y up, z into the screen.
func _basis() -> void:
	var f: Vector3 = (look["pos"] as Vector3) - (cam["pos"] as Vector3)
	if f.length() < 0.0001:
		return
	f = f.normalized()
	var r := Vector3(f.z, 0.0, -f.x)
	if r.length() < 0.0001:
		r = Vector3.RIGHT
	r = r.normalized()
	_f = f
	_r = r
	# 0x654024..2c: (r.z f.y, r.x f.z - r.z f.x, -f.y r.x), normalised.
	_u = Vector3(r.z * f.y, r.x * f.z - r.z * f.x, -f.y * r.x).normalized()


# The projection: (sx, sy, depth); depth <= NEAR is culled.
func project(p: Vector3) -> Vector3:
	var d := p - (cam["pos"] as Vector3)
	var z := d.dot(_f)
	if z <= NEAR:
		return Vector3(0, 0, -1)
	return Vector3(CX + d.dot(_r) * FOCAL / z, CY - d.dot(_u) * FOCAL / z, z)


# --- input ----------------------------------------------------------------

func design_xform() -> Transform2D:
	var vs := get_viewport_rect().size
	var s := minf(vs.x / W, vs.y / H)
	var off := (vs - Vector2(W, H) * s) * 0.5
	return Transform2D(0.0, Vector2(s, s), 0.0, off)


func pointer() -> Vector2:
	var p := pointer_override if pointer_override.x >= 0.0 \
		else get_viewport().get_mouse_position()
	return design_xform().affine_inverse() * p


func bar_origin() -> Vector2i:
	var bar := _bar_tex()
	var bw := 638
	var bh := 61
	if bar != null:
		bw = int(bar.get_width())
		bh = int(bar.get_height())
	return Vector2i(W / 2 - bw / 2, H - bh)


func slot_rect(i: int) -> Rect2i:
	var s: Array = SLOTS[i]
	var o := bar_origin()
	var x := o.x + int(s[1]) - 1
	var y := o.y + int(s[2]) - 1
	if int(s[0]) == 2:
		x -= 1
		y -= 1
	var t := _panel_tex(_stud_sprite(i))
	var sz := Vector2i(t.get_size()) if t != null else Vector2i(10, 10)
	return Rect2i(x, y, sz.x, sz.y)


func _stud_sprite(i: int) -> int:
	var kind := int(SLOTS[i][0])
	var spr := 3 if kind == 1 else (1 if kind == 2 else 5)
	if _completed(i + 1):
		spr += 1
	return spr


func eye_rect() -> Rect2i:
	var t := _panel_tex(10)
	var sz := Vector2i(t.get_size()) if t != null else Vector2i(37, 37)
	return Rect2i(eye_at(), sz)


func eye_at() -> Vector2i:
	return bar_origin() + UW_EYE_IN_BAR if uw else EYE_AT


# OURS: the bar is LIT — ~109 luma around column 320, ~70 from 480 on — so the
# cut butts a bright edge against a dark one. Per row and channel, ramp the
# left part's last UW_BAR_BLEND columns towards the gain that meets the right
# part's first columns (each side averaged over 6 columns, so the texture's
# grain does not set the gain). The studs are drawn over the bar, untouched.
const UW_BAR_BLEND := 96

static func uw_bar_blend(src: Image, out: Image) -> void:
	var h := out.get_height()
	for y in range(h):
		var l := Color(0, 0, 0, 0)
		var r := Color(0, 0, 0, 0)
		for k in range(6):
			l += src.get_pixel(UW_BAR_LEFT - 1 - k, y)
			r += src.get_pixel(UW_BAR_RIGHT + k, y)
		if l.a <= 0.0 or r.a <= 0.0:
			continue
		var g := Vector3(r.r / maxf(l.r, 0.01), r.g / maxf(l.g, 0.01), r.b / maxf(l.b, 0.01))
		g = g.clamp(Vector3(0.3, 0.3, 0.3), Vector3(1.5, 1.5, 1.5))
		for i in range(UW_BAR_BLEND):
			var x := UW_BAR_LEFT - UW_BAR_BLEND + i
			var t := float(i + 1) / UW_BAR_BLEND
			var c := out.get_pixel(x, y)
			out.set_pixel(x, y, Color(c.r * lerpf(1.0, g.x, t), c.g * lerpf(1.0, g.y, t),
				c.b * lerpf(1.0, g.z, t), c.a))


# The bar art: plspanel sprite 0, or (UW) its twelve-stud cut.
func _bar_tex() -> Texture2D:
	if not uw:
		return _panel_tex(0)
	if _uw_bar == null:
		var full := _panel_tex(0)
		if full == null:
			return null
		var img := full.get_image()
		img.convert(Image.FORMAT_RGBA8)
		var w := img.get_width()
		var h := img.get_height()
		var out := Image.create(UW_BAR_LEFT + w - UW_BAR_RIGHT, h, false, Image.FORMAT_RGBA8)
		out.blit_rect(img, Rect2i(0, 0, UW_BAR_LEFT, h), Vector2i.ZERO)
		out.blit_rect(img, Rect2i(UW_BAR_RIGHT, 0, w - UW_BAR_RIGHT, h), Vector2i(UW_BAR_LEFT, 0))
		uw_bar_blend(img, out)
		_uw_bar = ImageTexture.create_from_image(out)
	return _uw_bar


func _hover(at = null) -> void:
	var p: Vector2 = pointer() if at == null else at
	_hover_slot = -1
	_hover_body = body_at(p) if uw else -1
	for i in range(level_count()):
		if not _selectable(i + 1):
			continue
		var r := slot_rect(i)
		# FUN_00419e50: x0 < px <= x1 and y0 < py <= y1.
		if p.x > r.position.x and p.x <= r.end.x and p.y > r.position.y and p.y <= r.end.y:
			_hover_slot = i
	var e := eye_rect()
	_hover_eye = p.x > e.position.x and p.x <= e.end.x and p.y > e.position.y and p.y <= e.end.y


func select_level(level: int) -> void:
	if launching or not _selectable(level):
		return
	var b := body_of_level(level)
	if b >= 0:
		sel = b


# OURS (UW): the selectable body whose projected disc holds design point `p`
# (the nearest to the eye when two overlap), -1 for none. The disc is the
# body's own projected radius, never less than 6 design px so a far world is
# still a target. Picks through the screen's projection, which the Ascension
# 3D camera shares (same eye, look point and 400 px focal).
func body_at(p: Vector2) -> int:
	if not have_data() or cam.is_empty():
		return -1
	var best := -1
	var best_z := INF
	for i in range(bodies.size()):
		if i == sun or not _selectable(int(bodies[i]["level"])):
			continue
		var q := project(bodies[i]["pos"])
		if q.z <= 0.0:
			continue
		var r := maxf(float(bodies[i]["radius"]) * FOCAL / q.z, 6.0)
		if Vector2(q.x, q.y).distance_to(p) <= r and q.z < best_z:
			best = i
			best_z = q.z
	return best


# OURS (UW): a click on a planet selects it; on the one already selected it
# starts it, as the eye does.
func click_body(i: int) -> void:
	if i < 0 or i >= bodies.size() or launching:
		return
	if i == sel:
		_pressed_eye = true
		launch()
	else:
		select_level(int(bodies[i]["level"]))


# The caption under the system: "%02d : %s" (FUN_00419e50), the UW Single
# Level list's own label in UW mode.
func caption_text() -> String:
	if uw:
		return UwSolarSystem.caption(selected_level())
	return "%02d : %s" % [selected_level(), String(text.call(_name_id(selected_level())))]


# A planet's map image: the shipped plstx, or (UW) the world's painted map.
# A fresh copy each call (callers resize it).
func planet_map_image(level: int) -> Image:
	if uw:
		var m := UwSolarSystem.planet_map(level)
		return m.duplicate() as Image if m != null else null
	var path := "res://gamedata/panel/planets/plstx%03d.png" % level
	return Image.load_from_file(path) if FileAccess.file_exists(path) else null


func _process(delta: float) -> void:
	if self_step and not menu_open:
		step(delta)


# Enter, or the eye: FUN_00419d10 — flag 4, the zoom in begins.
func launch() -> void:
	if launching:
		return
	launching = true
	_launch_t = 0.0
	_k_accum = 0.0


# Left / Right (0xcb / 0xcd): the previous / next SELECTABLE level, wrapping
# over 1..25 (FUN_0041ff40).
func cycle(dir: int) -> void:
	if launching:
		return
	var lv := selected_level()
	var n := level_count()
	for _i in range(n):
		lv += dir
		if lv < 1:
			lv = n
		elif lv > n:
			lv = 1
		if _selectable(lv):
			select_level(lv)
			return


# The event's own position (local to this full-rect control) is the pointer,
# mapped into the 640x480 design frame; the viewport's polled mouse position is
# only the fallback for the drawn pointer. A pinned --planet-pointer wins.
func _event_design(event: InputEventMouse) -> Vector2:
	if pointer_override.x >= 0.0:
		return pointer()
	return design_xform().affine_inverse() * event.position


func _gui_input(event: InputEvent) -> void:
	if menu_open:
		return
	if event is InputEventMouseMotion:
		_hover(_event_design(event))
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_hover(_event_design(event))
		if event.pressed:
			# FUN_00419d30: a click on a lit stud selects its level; on the
			# eye it launches.
			if _hover_slot >= 0:
				select_level(_hover_slot + 1)
				_pressed_slot = _hover_slot     # rec+0x18: drawn (1, 1) lower once
			elif _hover_eye:
				_pressed_eye = true
				launch()
			elif _hover_body >= 0:
				click_body(_hover_body)          # OURS (UW): the planets are buttons
		accept_event()


func _unhandled_key_input(event: InputEvent) -> void:
	if not visible or menu_open or not (event is InputEventKey) or not event.pressed:
		return
	match event.keycode:
		KEY_ESCAPE:
			if launching:
				return
			menu_requested.emit()
		KEY_ENTER, KEY_KP_ENTER:
			launch()
		KEY_LEFT:
			cycle(-1)
		KEY_RIGHT:
			cycle(1)
		_:
			return
	get_viewport().set_input_as_handled()


# --- drawing --------------------------------------------------------------

func _draw() -> void:
	if asc != null or (d3d_look and _scene != null):
		# The sky, bodies and rings are the children's (behind this control);
		# only the bar is drawn here, over them.
		if have_data():
			draw_set_transform_matrix(design_xform())
			_draw_bar()
			draw_set_transform_matrix(Transform2D.IDENTITY)
		return
	draw_rect(Rect2(Vector2.ZERO, get_viewport_rect().size), Color.BLACK)
	if not have_data():
		return
	draw_set_transform_matrix(design_xform())
	var prims: Array = []                   # [depth, kind, payload]
	var sr: Array = shades.get("star_ramp", [])
	for s in stars:
		var q := project(s)
		if q.z > 0 and q.x >= 0 and q.x < W and q.y >= 0 and q.y < H:
			var row := 63 - clampi((int(q.z) >> 6) - 0x53, 0, 63)
			if row < sr.size():
				prims.append([q.z, 0, Vector2(q.x, q.y), _rgb(sr[row])])
	for sp in sprites:
		var q := project(sp[0])
		if q.z > 0 and sp[1] != null:
			var t: Texture2D = sp[1]
			prims.append([q.z, 1, Vector2(q.x - t.get_width() / 2, q.y - t.get_height() / 2), t])
	_ring_bodies.clear()
	for i in range(bodies.size()):
		_sphere_prims(i, prims)
	_ring_raster_prims(prims)
	prims.sort_custom(func(a, b): return float(a[0]) > float(b[0]))
	for p in prims:
		match int(p[1]):
			0:
				draw_rect(Rect2(p[2], Vector2.ONE), p[3])
			1:
				draw_texture(p[3], p[2])
			2:
				# The ring pixels this segment owns, one unit-wide dash each.
				draw_multiline_colors(p[2], p[3], 1.0)
			3:
				draw_primitive(p[2], p[3], PackedVector2Array())
			4:
				draw_primitive(p[2], p[3], p[4], p[5])
			5:
				_draw_globe(p[2], float(p[3]))
	_draw_bar()
	draw_set_transform_matrix(Transform2D.IDENTITY)


static func _rgb(c) -> Color:
	return Color8(int(c[0]), int(c[1]), int(c[2]))


# THE ORBIT BRUSH, byte for byte (ui/RingBrush.gd, popTB FUN_004b9a80; held to
# the exe by gamedata/oracle/ring_line.json). Every frame the ring segments are
# rasterised by the engine's own DDA into an 8-bit frame that starts as the
# black of space, in the engine's draw order — bucket clamp((z0+z1)>>2, 0,
# 1023) far to near, the newest entry of a bucket first (FUN_0040eac0 pushes
# each segment at the head, 0x40f74e) — so every lookup compounds over what the
# earlier stamps and rings left, exactly as on the original screen. Each
# pixel's final colour is then handed to the LAST segment that wrote it, which
# keeps the depth sort against the bodies and sprites.
# Vertices are the engine's ints (0x40f5c3..0x40f60b): x = 320 + trunc(xc *
# f/z), y = 240 - trunc(yc * f/z), z = trunc(z), z <= 10 culled; a segment is
# dropped when both ends lie off the same side of 0..639 / 0..479.
# THE FRAME UNDER THE RINGS (BUILT 2026-11-27, inferred-audit U18): the engine
# runs those lookups over its whole 8-bit frame, so a ring crossing a star, a
# sprite or a body rewrites that pixel's own index. The raster here starts from
# the index each touched pixel holds before the rings: the stars and sprites
# (their exact palette indices), every other body over its projected disc (the
# palette index nearest the mean colour of its drawn faces, as ours are drawn
# a flat-ish mean; the engine's texel-exact poly mode 5 is not reproduced), and
# the selected globe read back from its SubViewport (exact palette colours,
# one frame late). With the theme's whole tables (plscv_<L>.png, plspl_<L>.png,
# tools/convert_panel.py) the lookups run over all 256 entries; without them
# the frame starts black as before (the closure tables only cover black).
# RESIDUAL: things are painted into the frame in depth order but all before
# every ring, so where a body sits BETWEEN two ring segments the farther
# segment compounds over the body (in the engine the body covers it first).
func _ring_tables() -> void:
	var letter := _screen_letter()
	if _ring_ok >= 0 and letter == _ring_letter:
		return
	_ring_ok = 0
	_ring_letter = letter
	_ring_full = false
	_ring_tabs.clear()
	if not _load_ring_full(letter):
		var rb = shades.get("ring_brush", null)
		if not (rb is Dictionary) or not rb.has("lookup"):
			return
		var idx: Array = rb["index"]
		var lk: Array = rb["lookup"]
		for kr in range(3):
			var t := PackedByteArray()
			t.resize(32 * 256)
			for l in range(1, 32):
				var row: Array = lk[kr][l]
				for j in range(idx.size()):
					t[l * 256 + int(idx[j])] = int(idx[int(row[j])])
			_ring_tabs.append(t)
		_ring_rgb = PackedColorArray()
		_ring_rgb.resize(256)
		for j in range(idx.size()):
			_ring_rgb[int(idx[j])] = _rgb(rb["rgb"][j])
	_ring_spr_idx.clear()
	_ring_raster = RingBrush.new()
	_ring_raster.setup(W, H, W)
	_ring_raster.owner.resize(W * H)
	_ring_raster.owner.fill(-1)
	_ring_ok = 1


# The theme's whole brush tables and palette (tools/convert_panel.py): the
# three plscv ramps as 32 x 256 lookups and plspl as the screen's palette.
func _load_ring_full(letter: String) -> bool:
	var cp := "res://gamedata/panel/planets/plscv_%s.png" % letter
	var pp := "res://gamedata/panel/planets/plspl_%s.png" % letter
	if letter == "" or not FileAccess.file_exists(cp) or not FileAccess.file_exists(pp):
		return false
	var cvi := Image.load_from_file(cp)
	var pli := Image.load_from_file(pp)
	if cvi == null or pli == null or cvi.get_width() != 256 or cvi.get_height() != 96:
		return false
	cvi.convert(Image.FORMAT_R8)
	var raw := cvi.get_data()
	_ring_tabs.clear()
	for kr in range(3):
		_ring_tabs.append(raw.slice(kr * 32 * 256, (kr + 1) * 32 * 256))
	_ring_pal = PackedColorArray()
	_ring_index = {}
	for i in range(256):
		var c := pli.get_pixel(i, 0)
		_ring_pal.append(c)
		var key := c.to_rgba32() | 0xff
		if not _ring_index.has(key):
			_ring_index[key] = i
	_ring_rgb = _ring_pal
	_ring_full = true
	return true


# The screen's theme letter: the selected level's (FUN_00421320 loads the
# planet-select palette by the level's theme), from panel.json's planets.
func _screen_letter() -> String:
	if uw:
		return ""
	var lv := selected_level()
	if lv == _letter_level:
		return _letter_cached
	_letter_level = lv
	_letter_cached = ""
	for e in (_json("res://gamedata/panel/panel.json") as Dictionary).get("planets", []):
		if int(e.get("level", -1)) == lv:
			var f := String(e.get("fade_file", ""))
			if f.ends_with(".png") and f.length() >= 5:
				_letter_cached = f.substr(f.length() - 5, 1)
	return _letter_cached


# A colour as the screen's palette index: exact when it is one, else nearest.
func ring_index_of(c: Color) -> int:
	var key := c.to_rgba32() | 0xff
	if _ring_index.has(key):
		return int(_ring_index[key])
	var best := 0
	var bd := INF
	for i in range(_ring_pal.size()):
		var p: Color = _ring_pal[i]
		var d := (p.r - c.r) * (p.r - c.r) + (p.g - c.g) * (p.g - c.g) + (p.b - c.b) * (p.b - c.b)
		if d < bd:
			bd = d
			best = i
	_ring_index[key] = best
	return best


# What the frame holds under the rings before they are drawn: `need` are the
# pixels the rings touch (the bodies and the globe are resolved only there).
func _prefill_ring_frame(buf: PackedByteArray, prims: Array, need: PackedInt32Array) -> void:
	var items: Array = []
	for p in prims:
		var k := int(p[1])
		if k == 0 or k == 1:
			items.append(p)
	for b in _ring_bodies:
		items.append([b[0], 9, b])
	items.sort_custom(func(a, b): return float(a[0]) > float(b[0]))
	var globe_img: Image = null
	for it in items:
		match int(it[1]):
			0:
				var q: Vector2 = it[2]
				var x := int(q.x)
				var y := int(q.y)
				if x >= 0 and x < W and y >= 0 and y < H:
					buf[y * W + x] = ring_index_of(it[3])
			1:
				var tex: Texture2D = it[3]
				var e: Array = _sprite_indices(tex)
				if e.is_empty():
					continue
				var o: Vector2 = it[2]
				var ox := int(o.x)
				var oy := int(o.y)
				var sw := int(e[0])
				var sh := int(e[1])
				var ix: PackedInt32Array = e[2]
				for j in range(sh):
					var y := oy + j
					if y < 0 or y >= H:
						continue
					for i in range(sw):
						var v: int = ix[j * sw + i]
						var x := ox + i
						if v >= 0 and x >= 0 and x < W:
							buf[y * W + x] = v
			9:
				var b: Array = it[2]
				var c: Vector2 = b[1]
				var r := float(b[2])
				var r2 := r * r
				if bool(b[4]):
					if globe_img == null and _globe_vp != null:
						globe_img = _globe_vp.get_texture().get_image()
					if globe_img == null:
						continue
					var go := (c - Vector2(GLOBE_VP, GLOBE_VP) * 0.5).round()
					for i in need:
						var px := float(i % W) + 0.5
						var py := float(i / W) + 0.5
						var gx := int(px - go.x)
						var gy := int(py - go.y)
						if gx < 0 or gy < 0 or gx >= globe_img.get_width() or gy >= globe_img.get_height():
							continue
						var gc := globe_img.get_pixel(gx, gy)
						if gc.a > 0.5:
							buf[i] = ring_index_of(Color(gc.r, gc.g, gc.b))
				else:
					var v := ring_index_of(b[3])
					for i in need:
						var dx := float(i % W) + 0.5 - c.x
						var dy := float(i / W) + 0.5 - c.y
						if dx * dx + dy * dy <= r2:
							buf[i] = v


# A sprite texture as palette indices (-1 where transparent), cached.
func _sprite_indices(tex: Texture2D) -> Array:
	if tex == null:
		return []
	var id := tex.get_instance_id()
	if _ring_spr_idx.has(id):
		return _ring_spr_idx[id]
	var img := tex.get_image()
	if img == null:
		_ring_spr_idx[id] = []
		return []
	var sw := img.get_width()
	var sh := img.get_height()
	var ix := PackedInt32Array()
	ix.resize(sw * sh)
	for j in range(sh):
		for i in range(sw):
			var c := img.get_pixel(i, j)
			ix[j * sw + i] = ring_index_of(Color(c.r, c.g, c.b)) if c.a > 0.5 else -1
	_ring_spr_idx[id] = [sw, sh, ix]
	return _ring_spr_idx[id]


func _project_i(p: Vector3) -> Vector3i:
	var d := p - (cam["pos"] as Vector3)
	var z := d.dot(_f)
	if z <= NEAR:
		return Vector3i(0, 0, -1)
	var f := FOCAL / z
	return Vector3i(CX + int(d.dot(_r) * f), CY - int(d.dot(_u) * f), int(z))


func _raster_segs(rr, segs: Array) -> void:
	for si in range(segs.size()):
		var sg: Array = segs[si]
		rr.tab = _ring_tabs[clampi(int(sg[2]), 0, 2)]
		rr.seg_id = si
		var p0: Vector3i = sg[3]
		var p1: Vector3i = sg[4]
		rr.line(p0.x, p0.y, p0.z, p1.x, p1.y, p1.z)


func _ring_raster_prims(prims: Array) -> void:
	_ring_tables()
	if _ring_ok != 1:
		return
	var segs: Array = []                     # [bucket, -order, ramp, a, b]
	var order := 0
	for rg in rings:
		var n := 100                         # FUN_00410580: 100 points
		var pts: Array = []
		for w in ring_points(rg, n):
			pts.append(_project_i(w))
		for i in range(n):
			var p0: Vector3i = pts[i]
			var p1: Vector3i = pts[(i + 1) % n]
			order += 1
			if p0.z <= 0 or p1.z <= 0:
				continue
			if (p0.x < 0 and p1.x < 0) or (p0.x > W - 1 and p1.x > W - 1):
				continue
			if (p0.y < 0 and p1.y < 0) or (p0.y > H - 1 and p1.y > H - 1):
				continue
			segs.append([clampi((p0.z + p1.z) >> 2, 0, 0x3ff), order,
				int(rg["state"]), p0, p1])
	segs.sort_custom(func(x, y):
		return int(x[0]) > int(y[0]) or (int(x[0]) == int(y[0]) and int(x[1]) > int(y[1])))
	var rr = _ring_raster
	rr.clear_frame()
	_raster_segs(rr, segs)
	if _ring_full:
		# Pass 2: the same rings over what the frame holds under them.
		var need: PackedInt32Array = rr.touched.duplicate()
		rr.clear_frame()
		_prefill_ring_frame(rr.buf, prims, need)
		_raster_segs(rr, segs)
	var per: Dictionary = {}                 # segment -> [points Array, colours Array]
	var buf: PackedByteArray = rr.buf
	var own: PackedInt32Array = rr.owner
	for i in rr.touched:
		var v: int = buf[i]
		if v == 0:
			continue
		var o: int = own[i]
		if not per.has(o):
			per[o] = [[], []]
		var x := float(i % W)
		var y := float(i / W) + 0.5
		var e: Array = per[o]
		(e[0] as Array).append(Vector2(x, y))
		(e[0] as Array).append(Vector2(x + 1.0, y))
		(e[1] as Array).append(_ring_rgb[v])
	for o in per:
		var sg: Array = segs[int(o)]
		var e: Array = per[o]
		prims.append([float((sg[3] as Vector3i).z + (sg[4] as Vector3i).z) * 0.5,
			2, PackedVector2Array(e[0]), PackedColorArray(e[1])])


# A planet: the GeoSphere (plssphr.json), back faces off, depth-sorted with
# everything else. The SELECTED planet is the textured globe (FUN_0040e9e0 ->
# the globe renderer FUN_004d3190.., the in-game overview's), lit by the
# formula render/planet_shade.gdshader decodes: level = (n.L + 0.2) * -0.95
# * 64, read as a multiply of level / 32 — with L the light FUN_00410c70
# rebuilds every frame (below), not FUN_0040e360's initial (1, -1, 1)/sqrt 3.
#
# EVERY OTHER BODY — the sun included — is Gouraud-lit in WORLD space
# (FUN_0040eac0 case 3, n_obj . M^T L, with the light FUN_00410c70 rebuilds
# every frame from the camera, L = -normalize(C + 500 C^ + 500 (-C^z, 0, C^x)
# /|C^xz| + (0, 1000, 0)), which lights the hemisphere facing the camera) and
# rasterised by poly mode 5 (FUN_0097c000) over a 32x32 plsnoise block (rows
# from 0x5c4ff8, 0x5c5018, or a random one of 0x5c5038.. for the selected / the
# sun) through the plsft0 fade table.
#
# They used to be drawn BLACK, and that was written down as "observed, not
# decoded" - a contradiction with the decode that was never closed until
# 2026-10-21 (globe-renderer.md §7): the black frames came from the playtester's INSTALL.
# His `plsnoise.dat` is an 8,846-byte CRLF-mangled copy (every 0x0a rewritten
# 0x0d 0x0a) and popTB's loader refuses a file larger than its 0x2000 buffer,
# so the noise buffer stayed zero for the whole run and every body mapped
# texel 0 to palette 0 - exact black. With a correct file the bodies are LIT.
# LIT_BODIES = true is therefore the faithful setting; `lit_bodies = false`
# (`--gfx planet_noise=zero`, Main) reproduces the damaged-install look.
#
# THERE IS NO REVEAL RULE (decoded 2026-10-23, panel-ui.md "Which bodies are
# drawn"): FUN_004202f0 makes a mesh object for EVERY plsdata body
# (FUN_004104d0 at 0x420547) and the walk 0x421215..0x42125b only picks its
# texture column per frame: the selected body -> 0 (and flag 2: the globe is
# drawn instead), the sun (body 0) -> 0, a body index > the chooser's pick
# [0x664b9c] (a LOWER level: the worlds already behind you) -> 1, the pick
# itself and every higher level -> 2. FUN_004102b0 case 3 maps 0 -> a random
# block 2..5 (gold), 1 -> block 1 (blue), 2 -> block 0 (grey). On the damaged
# install all three blocks are zero, so every body is black: invisible against
# space, a dark gap where it covers its ring, a silhouette where it covers the
# selected globe or its white ring — which reads as "fog of war".
const LIGHT := Vector3(0.57735, -0.57735, 0.57735)
const LIT_BODIES := true
var lit_bodies := LIT_BODIES

const GLOBE_SHADER := "res://render/planet_shade.gdshader"
const GLOBE_VP := 512                      # the SubViewport's side, design px
const GLOBE_SPIN_CELLS_PER_S := 40.0       # one cell per frame at 40 fps

var _globe_vp: SubViewport = null
var _globe_mat: ShaderMaterial = null
var _globe_level := -1
var _globe_ok := false
var _globe_r := 0.0


# FUN_00410c70: the light the bodies are shaded with, from the eye.
func body_light() -> Vector3:
	var C: Vector3 = cam["pos"]
	var inv := 1.0 / maxf(C.length(), 0.001)
	var cx := C.x * inv
	var cz := -(C.z * inv)
	var k := 1.0 / maxf(sqrt(cz * cz + cx * cx), 0.001)
	var l := Vector3(-(cx * 500.0 + C.x + cz * k * 500.0),
		-(C.y * inv * 500.0 + C.y + 1000.0),
		-(C.z + inv * C.z * 500.0 + k * cx * 500.0))
	return l.normalized()

# The texture column a body is drawn with, 0x421215..0x42125b: 0 for the
# selected body and the sun, 1 for a body index past the chooser's pick (a lower
# level — one already behind you), 2 for the pick and every higher level.
# Nothing here hides a body; every one is drawn every frame.
func body_kind(i: int) -> int:
	if i == sel or i == sun:
		return 0
	return 1 if i > next_pick else 2


func _sphere_prims(i: int, prims: Array) -> void:
	var b: Dictionary = bodies[i]
	var c: Vector3 = b["pos"]
	var rad := float(b["radius"])
	var level := int(b["level"])
	var state := body_kind(i)
	var noise: Array = (shades.get("noise_rgb", {}) as Dictionary).get(
		str(selected_level() if not uw else 1), [])
	var base := Color.BLACK
	if lit_bodies and noise.size() >= 6:
		base = _rgb(noise[2 + (int(Time.get_ticks_msec() / 100) & 3)] if state == 0 \
			else noise[1 if state == 1 else 0])
	if i == sel and not uw and _globe_ready(level):
		# The decoded globe: ONE item, at the projected centre, radius the
		# silhouette of the plssphr sphere (FUN_0040eac0's tail).
		var qg := project(c)
		if qg.z > 0:
			var g := globe_geometry(c, rad)
			prims.append([qg.z, 5, g[0], g[1]])
			_ring_bodies.append([qg.z, g[0], g[1], Color.BLACK, true])
		return
	var tex: Texture2D = null
	if i == sel:
		tex = _png("res://gamedata/panel/planets/plstx%03d.png" % level) if not uw \
			else _d3d_texture(level)
	# A planet smaller than a couple of pixels is one dot (OURS: the
	# engine rasterises its 320 faces regardless).
	var qc0 := project(c)
	if qc0.z <= 0:
		return
	var pr := rad * FOCAL / qc0.z
	if pr < 1.5:
		if lit_bodies and qc0.x >= 0 and qc0.x < W and qc0.y >= 0 and qc0.y < H:
			prims.append([qc0.z, 0, Vector2(qc0.x, qc0.y), _shade(base, 0.5)])
		return
	var mean := Color(0, 0, 0)
	var nmean := 0
	var proj: Array = []
	var lit: Array = []
	# FUN_00410c70 overwrites the light global 0x654198 every frame from the
	# eye, so the globe — whose constants planet_shade.gdshader read from
	# FUN_0040e360's INITIAL value — is lit from the camera side here.
	var L := body_light()
	for v in sphere_v:
		var vv: Vector3 = v
		proj.append(project(c + vv * rad))
		var lvl := clampf((vv.dot(L) + 0.2) * -0.95 * 64.0, 0.0, 63.0)
		lit.append(lvl / 32.0)
	for f in sphere_f:
		var ia := int(f[0])
		var ib := int(f[1])
		var ic := int(f[2])
		var qa: Vector3 = proj[ia]
		var qb: Vector3 = proj[ib]
		var qc: Vector3 = proj[ic]
		if qa.z <= 0 or qb.z <= 0 or qc.z <= 0:
			continue
		# Back faces off — FUN_0040eac0's test on the face stored as (A, C, B)
		# (FUN_00410870): draw when (y1-y2)(x3-x1) + (y3-y1)(x2-x1) < 0, which
		# in the file's (A, B, C) order is this cross product being POSITIVE.
		var cross := (qb.x - qa.x) * (qc.y - qa.y) - (qb.y - qa.y) * (qc.x - qa.x)
		if cross <= 0.01:
			continue
		var pts := PackedVector2Array([Vector2(qa.x, qa.y), Vector2(qb.x, qb.y), Vector2(qc.x, qc.y)])
		var cols := PackedColorArray([_shade(base, lit[ia]), _shade(base, lit[ib]), _shade(base, lit[ic])])
		mean += cols[0] + cols[1] + cols[2]
		nmean += 3
		var z := (qa.z + qb.z + qc.z) / 3.0
		if tex != null:
			var uvs := PackedVector2Array([_uv(sphere_v[ia]), _uv(sphere_v[ib]), _uv(sphere_v[ic])])
			# Seam: keep a triangle's u within one wrap.
			for m in range(3):
				if absf(uvs[m].x - uvs[0].x) > 0.5:
					uvs[m].x += 1.0 if uvs[m].x < uvs[0].x else -1.0
			# level / 32 may pass 1: the ramp brightens toward white above row
			# 32, so the vertex colour carries the unclipped factor (the
			# canvas keeps float vertex colours; the texel clips at white).
			var wc := PackedColorArray([Color(lit[ia], lit[ia], lit[ia]),
				Color(lit[ib], lit[ib], lit[ib]), Color(lit[ic], lit[ic], lit[ic])])
			prims.append([z, 4, pts, wc, uvs, tex])
		else:
			prims.append([z, 3, pts, cols])
	if nmean > 0 and tex == null:
		# The frame under the rings (_prefill_ring_frame): this body's disc in
		# the mean colour of its drawn faces.
		_ring_bodies.append([qc0.z, Vector2(qc0.x, qc0.y), pr,
			Color(mean.r / nmean, mean.g / nmean, mean.b / nmean), false])


# The projected centre and silhouette radius of a body's sphere: R =
# isqrt(max over its projected vertices of |p - centre|^2) (FUN_00564000), the
# centre the body's own projected position. Returns [Vector2, float].
func globe_geometry(c: Vector3, rad: float) -> Array:
	var q0 := project(c)
	var centre := Vector2(q0.x, q0.y)
	var best := 0
	for v in sphere_v:
		var q := project(c + (v as Vector3) * rad)
		var dx := int(q.x) - int(centre.x)
		var dy := int(q.y) - int(centre.y)
		best = maxi(best, dx * dx + dy * dy)
	return [centre, float(int(sqrt(float(best))))]


# Build the SubViewport + shader once, and (re)load the level's textures:
# `plstx<NNN>_idx.png` (the raw palette index per texel) and `plsft_<L>.png`
# (plsft0-<L> resolved through plspl0-<L>), both from tools/convert_panel.py.
func _globe_ready(level: int) -> bool:
	if _globe_vp == null:
		if not ResourceLoader.exists(GLOBE_SHADER) and not FileAccess.file_exists(GLOBE_SHADER):
			return false
		_globe_vp = SubViewport.new()
		_globe_vp.size = Vector2i(GLOBE_VP, GLOBE_VP)
		_globe_vp.transparent_bg = true
		_globe_vp.disable_3d = true
		_globe_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_globe_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		var rect := ColorRect.new()
		rect.size = Vector2(GLOBE_VP, GLOBE_VP)
		_globe_mat = ShaderMaterial.new()
		_globe_mat.shader = load(GLOBE_SHADER)
		rect.material = _globe_mat
		_globe_vp.add_child(rect)
		add_child(_globe_vp)
	if _globe_level != level:
		var entry := {}
		for e in (_json("res://gamedata/panel/panel.json") as Dictionary).get("planets", []):
			if int(e.get("level", -1)) == level:
				entry = e
		if entry.is_empty() or not entry.has("index_file"):
			_globe_level = level
			_globe_ok = false
			return false
		var idx := Image.load_from_file("res://gamedata/panel/" + String(entry["index_file"]))
		var fade := Image.load_from_file("res://gamedata/panel/" + String(entry["fade_file"]))
		if idx == null or fade == null:
			_globe_level = level
			_globe_ok = false
			return false
		idx.convert(Image.FORMAT_R8)
		fade.convert(Image.FORMAT_RGB8)
		_globe_mat.set_shader_parameter("index_tex", ImageTexture.create_from_image(idx))
		_globe_mat.set_shader_parameter("fade_tex", ImageTexture.create_from_image(fade))
		_globe_mat.set_shader_parameter("world_size", 128.0)
		_globe_mat.set_shader_parameter("screen_size", Vector2(GLOBE_VP, GLOBE_VP))
		_globe_mat.set_shader_parameter("view_cells", 40.0)
		_globe_level = level
		_globe_ok = true
	return _globe_ok


# Draw the globe item: the viewport texture, centred on the projected centre.
# The shader's focus is the engine's `[0x5781d4]`: x slides one cell a frame,
# y = 0, and the surface moves RIGHTWARDS (the focus falls).
func _draw_globe(centre: Vector2, r: float) -> void:
	if _globe_vp == null:
		return
	r = minf(r, float(GLOBE_VP) * 0.5 - 1.0)
	_globe_r = r
	_globe_mat.set_shader_parameter("centre", Vector2(GLOBE_VP, GLOBE_VP) * 0.5)
	_globe_mat.set_shader_parameter("radius", r)
	_globe_mat.set_shader_parameter("focus", Vector2(fposmod(_globe_spin, 128.0), 0.0))
	draw_texture(_globe_vp.get_texture(), (centre - Vector2(GLOBE_VP, GLOBE_VP) * 0.5).round())


func _uv(v: Vector3) -> Vector2:
	var u := 0.5 + atan2(v.z, v.x) / TAU + _globe_spin / 360.0
	return Vector2(u, 0.5 - asin(clampf(v.y, -1.0, 1.0)) / PI)


# plsft-style: below 32 toward black, above toward white.
# plsft as planet_shade.gdshader measured it: a multiply by level / 32 that
# clips at white.
static func _shade(c: Color, s: float) -> Color:
	return Color(minf(c.r * s, 1.0), minf(c.g * s, 1.0), minf(c.b * s, 1.0))


# --- the D3D look ------------------------------------------------------------

func _make_d3d_nodes() -> void:
	_sky = Control.new()
	_scene = Control.new()
	for c in [_sky, _scene]:
		var ctl: Control = c
		ctl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ctl.show_behind_parent = true
		ctl.set_anchors_preset(Control.PRESET_FULL_RECT)
		add_child(ctl)
	_sky.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	# 0x429350 / 0x4287c0: TEXTUREADDRESS = WRAP, MAGFILTER/MINFILTER = LINEAR.
	_scene.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	_scene.texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	_add_mat = CanvasItemMaterial.new()
	_add_mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	_ring_mat = ShaderMaterial.new()
	_ring_mat.shader = preload("res://render/planet_ring.gdshader")
	_ring_mat.set_shader_parameter("ring_u", PlanetD3D.RING_U)
	_sky.draw.connect(_draw_sky)
	_scene.draw.connect(_draw_scene)


func _exit_tree() -> void:
	for it in _items:
		RenderingServer.free_rid(it)
	_items.clear()


# The next child canvas item of _scene, in draw order: the scene is drawn as a
# SEQUENCE of items so a body's additive specular can sit in its own depth
# slot (the canvas has no per-call blend mode).
func _next_item(additive: bool, mat: RID = RID()) -> RID:
	if _items_used == _items.size():
		var it := RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_parent(it, _scene.get_canvas_item())
		RenderingServer.canvas_item_set_default_texture_filter(it,
			RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_LINEAR)
		RenderingServer.canvas_item_set_default_texture_repeat(it,
			RenderingServer.CANVAS_ITEM_TEXTURE_REPEAT_ENABLED)
		_items.append(it)
	var rid: RID = _items[_items_used]
	_items_used += 1
	RenderingServer.canvas_item_clear(rid)
	RenderingServer.canvas_item_set_draw_index(rid, _items_used)
	RenderingServer.canvas_item_set_material(rid,
		_add_mat.get_rid() if additive else mat)
	RenderingServer.canvas_item_add_set_transform(rid, design_xform())
	return rid


# The sky: black, the 1000-point star cloud (kind 1) and the sprites (kind 4),
# drawn exactly as the popTB path draws them (the engine's own object table).
func _draw_sky() -> void:
	_sky.draw_rect(Rect2(Vector2.ZERO, get_viewport_rect().size), Color.BLACK)
	if not have_data():
		return
	_sky.draw_set_transform_matrix(design_xform())
	var sr: Array = shades.get("star_ramp", [])
	for s in stars:
		var q := project(s)
		if q.z > 0 and q.x >= 0 and q.x < W and q.y >= 0 and q.y < H:
			var row := 63 - clampi((int(q.z) >> 6) - 0x53, 0, 63)
			if row < sr.size():
				_sky.draw_rect(Rect2(q.x, q.y, 1, 1), _rgb(sr[row]))
	var sp: Array = []
	for e in sprites:
		var q := project(e[0])
		if q.z > 0 and e[1] != null:
			var t: Texture2D = e[1]
			sp.append([q.z, Vector2(q.x - t.get_width() / 2, q.y - t.get_height() / 2), t])
	sp.sort_custom(func(a, b): return float(a[0]) > float(b[0]))
	for e in sp:
		_sky.draw_texture(e[2], (e[1] as Vector2).round())
	_sky.draw_set_transform_matrix(Transform2D.IDENTITY)


# The bodies, then the rings — the engine's own order (0x455810 walks the
# object table: every body, then every ring), DECODED 2026-10-23/25
# (leftover-files.md, "The D3D frame"). Each body is its sphere (and the sun's
# corona) and then its additive specular (0x429350 draws the sphere with
# SPECULARENABLE on in one DrawIndexedPrimitive, so the specular is part of
# the body's own fragments). The bodies go down far to near (they never
# intersect, so a painter matches the z-buffer between them).
#
# The rings then go through render/planet_ring.gdshader, which repeats the
# engine's z-test against the depth every body wrote (PlanetD3D.body_depth /
# occluder_depth): a ring passes in front of a planet only where it is nearer
# than the sphere's surface there, so it dives INTO the planet at the centre
# rather than being painted over half of it. Between rings ours is still a
# painter (far to near by segment) — the named departure below.
func _draw_scene() -> void:
	_items_used = 0
	occluders.clear()
	if not have_data():
		_clear_unused_items()
		return
	var bprims: Array = []                  # [depth, kind, payload]
	var rprims: Array = []
	for i in range(bodies.size()):
		_d3d_body(i, bprims)
	for rg in rings:
		_d3d_ring(rg, rprims)
	_frame_adv = 0.0
	bprims.sort_custom(func(a, b): return float(a[0]) > float(b[0]))
	rprims.sort_custom(func(a, b): return float(a[0]) > float(b[0]))
	for p in bprims:
		var body := _next_item(false)
		for m in p[2]:                        # a body: sphere, its corona, its specular
			if m.get("spec", false):
				# 0x4e36c0: 2*shade - 256 above shade 127, ADDED to the
				# body's fragments.
				RenderingServer.canvas_item_add_triangle_array(_next_item(true),
					m["idx"], m["pts"], m["col"])
				body = _next_item(false)       # the corona comes after (0x4e3bc0)
				continue
			var tex: Texture2D = m["tex"]
			RenderingServer.canvas_item_add_triangle_array(body, m["idx"], m["pts"],
				m["col"], m["uv"], PackedInt32Array(), PackedFloat32Array(),
				tex.get_rid() if tex != null else RID())
	var ring_tex := _png("res://gamedata/misc/d3d/ring.png")
	if rprims.is_empty() or ring_tex == null:
		_clear_unused_items()
		return
	var rp := PackedVector2Array()
	var ru := PackedVector2Array()
	var rc := PackedColorArray()
	var ri := PackedInt32Array()
	for p in rprims:
		var q: Dictionary = p[2]
		var base := rp.size()
		rp.append_array(q["pts"])
		ru.append_array(q["uv"])
		rc.append_array(q["col"])
		ri.append_array(PackedInt32Array([base, base + 2, base + 1, base + 2, base + 3, base + 1]))
	_set_ring_occluders()
	RenderingServer.canvas_item_add_triangle_array(_next_item(false, _ring_mat.get_rid()),
		ri, rp, rc, ru, PackedInt32Array(), PackedFloat32Array(), ring_tex.get_rid())
	_clear_unused_items()


const MAX_OCCLUDERS := 32                  # planet_ring.gdshader MAX_OCC


func _set_ring_occluders() -> void:
	var geo := PackedVector4Array()
	var zz := PackedVector4Array()
	for o in occluders:
		if geo.size() >= MAX_OCCLUDERS:
			break
		geo.append(Vector4(o[0], o[1], o[2], o[3]))
		zz.append(Vector4(o[4], o[5], 1.0 if o[6] else 0.0, 0.0))
	while geo.size() < MAX_OCCLUDERS:
		geo.append(Vector4.ZERO)
		zz.append(Vector4.ZERO)
	_ring_mat.set_shader_parameter("occ_count", mini(occluders.size(), MAX_OCCLUDERS))
	_ring_mat.set_shader_parameter("occ_geo", geo)
	_ring_mat.set_shader_parameter("occ_z", zz)


# Whether the ring point at design pixel `at`, view depth `ring_z`, survives
# the z-test against this frame's bodies — the shader's test, for tests.
func ring_pixel_visible(at: Vector2, ring_z: float) -> bool:
	for o in occluders:
		var d := PlanetD3D.occluder_depth(at.distance_to(Vector2(o[0], o[1])),
			o[2], o[3], o[4], o[5], o[6])
		if not PlanetD3D.ring_visible(ring_z, d):
			return false
	return true


func _clear_unused_items() -> void:
	for k in range(_items_used, _items.size()):
		RenderingServer.canvas_item_clear(_items[k])


# The plstx world map the way 0x428b90 hands it to the card: box-reduced to
# 256x256 (0x4306d0(img, 2, 2)).
func _d3d_texture(level: int) -> Texture2D:
	if _d3d_tex.has(level):
		return _d3d_tex[level]
	var t: ImageTexture = null
	var path := "res://gamedata/panel/planets/plstx%03d.png" % level
	if uw or FileAccess.file_exists(path):
		var img := planet_map_image(level)
		if img != null and not img.is_empty():
			img.convert(Image.FORMAT_RGBA8)
			img.resize(256, 256, Image.INTERPOLATE_BILINEAR)
			t = ImageTexture.create_from_image(img)
	_d3d_tex[level] = t
	return t


# One orbit ring as the engine builds it (0x456164): the 100-point loop in the
# y = 0 plane, projected, stroked as a ribbon, one quad per segment (sorted
# far to near among the rings; the bodies hide them by z, see _draw_scene).
func _d3d_ring(rg: Dictionary, prims: Array) -> void:
	var q: Array = []
	for w in ring_points(rg, 100):
		q.append(project(w))
	q.append(q[0])
	var rb := PlanetD3D.ribbon(q, int(rg["state"]), FOCAL)
	var pts: PackedVector2Array = rb["pts"]
	var uv: PackedVector2Array = rb["uv"]
	var grey: PackedInt32Array = rb["grey"]
	for i in rb["quads"]:
		var o: int = 2 * int(i)
		var g0 := float(grey[o]) / 255.0
		var g1 := float(grey[o + 2]) / 255.0
		var z0 := (q[i] as Vector3).z
		var z1 := (q[(i + 1) % 100] as Vector3).z
		prims.append([((q[i] as Vector3).z + (q[(i + 1) % 100] as Vector3).z) * 0.5, 0, {
			"pts": PackedVector2Array([pts[o], pts[o + 1], pts[o + 2], pts[o + 3]]),
			# u carries the vertex's view depth to the shader's z-test (the
			# ribbon samples ring.png at the constant u = 0.3; the shader puts
			# it back); both edges of a loop point share its depth (0x456164).
			"uv": PackedVector2Array([Vector2(z0, uv[o].y), Vector2(z0, uv[o + 1].y),
				Vector2(z1, uv[o + 2].y), Vector2(z1, uv[o + 3].y)]),
			"col": PackedColorArray([Color(g0, g0, g0), Color(g0, g0, g0),
				Color(g1, g1, g1), Color(g1, g1, g1)])}])


# One body (0x429350): the screen-space sphere and, for the sun, the corona.
func _d3d_body(i: int, prims: Array) -> void:
	var b: Dictionary = bodies[i]
	var qc := project(b["pos"])
	if qc.z <= 0.0:
		return
	var R := float(b["radius"]) * FOCAL / qc.z
	if R >= PlanetD3D.NOT_DRAWN_AT:
		return
	var tess := PlanetD3D.tessellate(qc.x, qc.y, R)
	if tess.is_empty():
		return
	var is_sun := i == sun
	var tex: Texture2D = _png("res://gamedata/misc/d3d/sun.png") if is_sun \
		else _d3d_texture(int(b["level"]))
	var u0 := 0.0 if is_sun else _d3d_phase
	var sc := 0.5 if is_sun else 0.25
	var pts: PackedVector2Array = tess["pts"]
	var theta: PackedFloat64Array = tess["theta"]
	var dir: PackedVector2Array = tess["dir"]
	var n := pts.size()
	var uvs := PackedVector2Array()
	var cols := PackedColorArray()
	var spec_cols := PackedColorArray()
	var spec_here := false
	if is_sun and _shim_pu.is_empty():
		_init_shimmer()
	for v in range(n):
		var uv := PlanetD3D.sphere_uv(theta[v], dir[v], u0, 0.0, sc)
		if is_sun and v < SHIM_SLOTS:
			_shim_pu[v] += _shim_ru[v] * _frame_adv
			_shim_pv[v] += _shim_rv[v] * _frame_adv
			uv.x += PlanetD3D.SUN_SHIMMER * cos(_shim_pu[v])
			uv.y += PlanetD3D.SUN_SHIMMER * cos(_shim_pv[v])
		uvs.append(uv)
		var sh := PlanetD3D.shade(pts[v].x, pts[v].y, qc.x, qc.y, R)
		var g := PlanetD3D.vertex_grey(sh, SPEC_DEVICE)
		var gd := float(g[0]) / 255.0
		cols.append(Color(gd, gd, gd))
		var gs := float(g[1]) / 255.0
		spec_cols.append(Color(gs, gs, gs))
		if int(g[1]) > 0:
			spec_here = true
	var items: Array = [{"pts": pts, "uv": uvs, "col": cols, "idx": tess["idx"], "tex": tex}]
	if spec_here:
		items.append({"pts": pts, "col": spec_cols, "idx": tess["idx"], "spec": true})
	if is_sun:
		var ncor := PlanetD3D.corona_segments(R)
		var S := 0.2 * R
		var pls: Texture2D = _png("res://gamedata/misc/d3d/pls.png") if corona_pls else null
		for ann in range(2):
			var r_in := R - 0.2 * S if ann == 0 else R - S
			var r_out := R + S if ann == 0 else R - 0.2 * S
			var a := PlanetD3D.annulus(qc.x, qc.y, r_in, r_out, ncor)
			var ap: PackedVector2Array = a["pts"]
			var ac := PackedColorArray()
			var au := PackedVector2Array()
			for k in range(ap.size()):
				var inner := k % 2 == 0
				# annulus 0: opaque at its inner edge (0.96 R), clear outside;
				# annulus 1: clear at its inner edge (0.8 R), opaque at 0.96 R.
				var opaque := inner if ann == 0 else not inner
				if pls != null:
					ac.append(Color8(0x80, 0, 0, 255))
					au.append(Vector2(0.0, 0.5 if opaque else 0.0))
				else:
					ac.append(Color8(0x80, 0, 0, 255 if opaque else 0))
					au.append(Vector2.ZERO)
			items.append({"pts": ap, "uv": au, "col": ac, "idx": a["idx"], "tex": pls})
	# Its depth for the rings' z-test: z2 at the centre, z2 + dz at the
	# limb, and the sun's corona flat at z2 (PlanetD3D.body_depth).
	var bd := PlanetD3D.body_depth(qc.z, float(b["radius"]), _f.y)
	occluders.append([qc.x, qc.y, R, PlanetD3D.cover_radius(R), bd[0], bd[1], is_sun])
	prims.append([qc.z, 1, items])


func _init_shimmer() -> void:
	# 0x4e36c0: per-vertex phase rates, `(rand() % 127) * 0.00078125`, rolled
	# the first time a slot is used and never again; the phases start at 0.
	# ESTIMATED: the exe's rand() has no fixed seed to copy.
	_shim_pu.resize(SHIM_SLOTS)
	_shim_pv.resize(SHIM_SLOTS)
	_shim_ru.resize(SHIM_SLOTS)
	_shim_rv.resize(SHIM_SLOTS)
	for k in range(SHIM_SLOTS):
		var ru := 0
		var rv := 0
		while ru == 0:
			ru = _rand() % 127
		while rv == 0:
			rv = _rand() % 127
		_shim_ru[k] = float(ru) * PlanetD3D.SHIMMER_RATE
		_shim_rv[k] = float(rv) * PlanetD3D.SHIMMER_RATE


func _draw_bar() -> void:
	var o := bar_origin()
	var bar := _bar_tex()
	if bar != null:
		draw_texture(bar, Vector2(o))
	var glow := -1
	for i in range(level_count()):
		var lv := i + 1
		if not (_selectable(lv) or _completed(lv)):
			continue
		var t := _panel_tex(_stud_sprite(i))
		var r := slot_rect(i)
		if t != null:
			# A stud clicked last frame is drawn one pixel down and right,
			# once (rec+0x18, set by FUN_00419d30, cleared here at 0x419f52).
			var press := Vector2i(1, 1) if i == _pressed_slot else Vector2i.ZERO
			draw_texture(t, Vector2(r.position + press))
		if lv == selected_level():
			glow = i
	if glow >= 0:
		var kind := int(SLOTS[glow][0])
		var gt := _panel_tex(GLOW_SPRITE[kind])
		var r := slot_rect(glow)
		if gt != null:
			# A shade blit (FUN_0041a2a0): it brightens what is under it.
			draw_texture(gt, Vector2(r.position - GLOW_OFF[kind]), Color(1, 1, 1, 0.85))
	_pressed_slot = -1
	if _hover_eye or _pressed_eye:
		var et := _panel_tex(10)
		if et != null:
			draw_texture(et, Vector2(eye_at() + (Vector2i(1, 1) if _pressed_eye else Vector2i.ZERO)))
	var help := help_at(pointer())
	_pressed_eye = false                     # [0x664258] = 0 once drawn (0x41a14a)
	# The caption: "%02d : %s", centred on 320 at y = 400.
	if _caption_font != null and (text.is_valid() or uw):
		var s := caption_text()
		var w := 0
		for ch in s:
			var g = _caption_font.rects.get(ch.unicode_at(0) - 32, null)
			if g != null:
				w += int((g as Rect2).size.x)
		_draw_font_string(_caption_font, s, Vector2((W >> 1) - (w >> 1), CAPTION_Y))
	# The tooltip, last before the pointer (0x41a28a: not while launching).
	if menu_open:
		return                      # the menu's pointer replaces ours (0x4fca00)
	if not launching and tip_visible(help, _now_ms()):
		_draw_tip(help, Vector2i(pointer().floor()))
	# The pointer: plspanel sprite 12, hotspot top-left.
	var pt := _panel_tex(12)
	if pt != null:
		draw_texture(pt, pointer().floor())


func _draw_font_string(f, s: String, at: Vector2) -> void:
	var x := at.x
	for ch in s:
		var g = f.rects.get(ch.unicode_at(0) - 32, null)
		if g == null:
			continue
		var r: Rect2 = g
		if r.size.x > 0 and r.size.y > 0:
			draw_texture_rect_region(f.texture, Rect2(Vector2(x, at.y), r.size), r)
		x += r.size.x


# --- the tooltips (decoded 2026-10-23, panel-ui.md "The tooltips") ---------
#
# popTB FUN_00419e50 picks ONE help id a frame, later tests overriding earlier:
# -1; the bar's rect -> 982 "Your progress through the Solar System"
# (0x419ec4; popTB only - D3D's bar 0x47f2c0 has no hover); a DRAWN stud (open
# or conquered) under the pointer -> 980 "You have conquered this world: {}select"
# if conquered, else 979 "An unconquered world: {}select" (0x41a054..0x41a060);
# the eye hovered or pressed -> 978 "Begin World: {}start" (0x41a164). Every
# hit is x0 < px <= x1, y0 < py <= y1 on the 640x480 pointer. FUN_0041a4a0
# (D3D 0x47ea90) then shows it once the same id has been asked for 500 ms
# (timeGetTime, `jbe` at 0x41a506: strictly more), in fettwe.spr (front-end
# font 11, descriptor 11 +0x20 = [0x5780c8]) over a box of feboxes.spr 4x4
# tiles. `{` is that font's left-mouse glyph, `}` a 4-px space.
const HELP_BEGIN := 0x3d2                  # 978
const HELP_UNCONQUERED := 0x3d3            # 979
const HELP_CONQUERED := 0x3d4              # 980
const HELP_BAR := 0x3d6                    # 982
const TIP_REST_MS := 500                   # 0x1f4
const TIP_LIFT := 0x1e                     # the box's top = pointer y - 30
const TIP_FONT := 11                       # fettwe.spr


static func _hit(p: Vector2, r: Rect2i) -> bool:
	return p.x > r.position.x and p.x <= r.end.x and p.y > r.position.y and p.y <= r.end.y


func bar_rect() -> Rect2i:
	var bar := _bar_tex()
	var sz := Vector2i(bar.get_size()) if bar != null else Vector2i(638, 61)
	return Rect2i(bar_origin(), sz)


# The help id FUN_00419e50 would pass to the tooltip for a pointer at `p`.
func help_at(p: Vector2) -> int:
	var help := -1
	if not d3d_look and _hit(p, bar_rect()):
		help = HELP_BAR
	for i in range(level_count()):
		var lv := i + 1
		if not (_selectable(lv) or _completed(lv)):
			continue
		if _hit(p, slot_rect(i)):
			help = HELP_CONQUERED if _completed(lv) else HELP_UNCONQUERED
	if uw:
		# OURS: a selectable planet under the pointer reads as its stud does.
		var bi := body_at(p)
		if bi >= 0:
			var blv := int(bodies[bi]["level"])
			help = HELP_CONQUERED if _completed(blv) else HELP_UNCONQUERED
	if _hit(p, eye_rect()) or _pressed_eye:
		help = HELP_BEGIN
	return help


func _now_ms() -> int:
	return now_ms_override if now_ms_override >= 0 else Time.get_ticks_msec()


# FUN_0041a4a0's rest: a new id restarts the clock and draws nothing that
# frame; the same id draws once more than 500 ms have passed; -1 never draws.
func tip_visible(id: int, now: int) -> bool:
	if id != _tip_id:
		_tip_id = id
		_tip_t0 = now
		return false
	return now > _tip_t0 + TIP_REST_MS and id >= 0


# The box for a text of `tw` x `th` px at pointer `m`: [box Rect2i, text
# top-left Vector2i]. cols = (tw >> 2) + 3, rows = (th >> 2) + 2 tiles of 4 px;
# x = m.x - box_w / 2 and y = m.y - 30, each clamped into the 640x480 frame
# (0x41a5e3..0x41a65c); the text centred in the box (0x41a713..0x41a736).
static func tip_layout(tw: int, th: int, m: Vector2i) -> Array:
	var bw := ((tw >> 2) + 3) * 4
	var bh := ((th >> 2) + 2) * 4
	var x := m.x - (bw >> 1)
	if x < 0:
		x = 0
	elif x + bw > W:
		x = W - bw
	var y := m.y - TIP_LIFT
	if y < 0:
		y = 0
	elif y + bh > H:
		y = H - bh
	return [Rect2i(x, y, bw, bh), Vector2i(x + (bw >> 1) - (tw >> 1), y + (bh >> 1) - (th >> 1))]


# feboxes sprite for tile (c, r) of a cols x rows box: corners 19/21/23/25,
# edges 20 (top) 22 (right) 24 (bottom) 26 (left), fill 27 (0x41a681..0x41a6e1).
static func tip_tile(c: int, r: int, cols: int, rows: int) -> int:
	var last_r := r == rows - 1
	if c == 0:
		return 19 if r == 0 else (25 if last_r else 26)
	if c == cols - 1:
		return 21 if r == 0 else (23 if last_r else 22)
	return 20 if r == 0 else (24 if last_r else 27)


# The text's width (sum of glyph widths) and height (the tallest glyph).
static func text_size(f, s: String) -> Vector2i:
	var w := 0
	var h := 0
	if f == null:
		return Vector2i.ZERO
	for ch in s:
		var gi := clampi(ch.unicode_at(0) - 32, 0, maxi(0, int(f.count) - 1))
		var g = f.rects.get(gi, null)
		if g != null:
			w += int((g as Rect2).size.x)
			h = maxi(h, int((g as Rect2).size.y))
	return Vector2i(w, h)


func tip_font():
	if _tip_font == null:
		_tip_font = BitmapFont.load_font("res://gamedata/fe_fonts/", TIP_FONT, "fe")
	return _tip_font


func _draw_tip(id: int, m: Vector2i) -> void:
	if not text.is_valid() or tip_font() == null:
		return
	var s := String(text.call(id))
	var ts := text_size(_tip_font, s)
	var lay := tip_layout(ts.x, ts.y, m)
	var box: Rect2i = lay[0]
	var cols := box.size.x / 4
	var rows := box.size.y / 4
	for r in range(rows):
		for c in range(cols):
			var n := tip_tile(c, r, cols, rows)
			if not _tip_tiles.has(n):
				_tip_tiles[n] = _png("res://gamedata/panel/feboxes/box_%02d.png" % n)
			var t: Texture2D = _tip_tiles[n]
			if t != null:
				draw_texture(t, Vector2(box.position + Vector2i(c * 4, r * 4)))
	_draw_font_string(_tip_font, s, Vector2(lay[1]))


static func _name_id(level: int) -> int:
	return int(LevelStats.LEVEL_NAME.get(level, 0))
