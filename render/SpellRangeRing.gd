extends Node3D
#
# THE SPELL RANGE RING — the engine's own, not ours.
#
# Self-contained: hand it a world and the effect bank, then call `update` each
# frame with the caster's fractional cell, the spell's range in POSITION UNITS
# and the frame delta. It owns its 170 sprite nodes and nothing else.
#
#   var ring = SpellRangeRing.new()
#   if ring.setup(some_root, world, effect_sprites):
#       ring.update(Vector2(sh.fx, sh.fy), range_units, delta)   # per frame
#       ring.hide_ring()                                         # when disarmed
#
# Everything below is decoded from D3DPopTB.exe (image base 0x400000) and
# checked against the shipped art. `docs/formats/pointer-and-markers.md` is the
# write-up. Nothing here is fitted to footage (CLAUDE.md rule 7).
#
# --- IT IS NOT A RING SPRITE. IT IS 85 PUFFS. (FUN_00475a70 @0x475a70) -------
#
# The playtester, from the original: "it's more of a dotted line circle that rotates",
# and "the grey smoke effect used for the ring is very very similar to the
# smoke projectile". Both are literally true, and the second is why two
# sessions searching for ring-shaped art found nothing: there is no ring art.
# The drawer is one loop laying individual smoke puffs around a circle.
#
# Read off the disassembly of FUN_00475a70, instruction by instruction:
#
#   0x475bae  word[0x0059d9d0] += 8               the rotation phase, PER CALL
#   0x475bba  angle = word[0x0059d9d0]            ...and that is the live angle
#   0x475bc5  angle &= 0x7ff                      2048 steps to a turn
#   0x475c12  0x004e6a70(&pos, angle, r)          the 16.16 sin/cos helper
#   0x475c95  0x0044e940(x, y)                    GROUND HEIGHT, per puff
#   0x475d02  command byte = 0x18                 display-list cmd: the puff
#   0x475d2f  a signed divide by 0xc, remainder    (i + frame_counter) % 12
#   0x475d37  remainder += 0x5ba                  sprite = 1466 + that
#   0x475d6d  command byte = 0x19                 display-list cmd: its shadow
#   0x475dc8  angle += 0x18                       24/2048 of a turn per puff
#   0x475dd5  loop while i <= 0x54 (signed)        i <= 0x54, so EIGHTY-FIVE
#   0x475dda  (loop back to 0x00475bd7)
#
# THE RING DOES NOT CLOSE, and by more than the write-up says. That doc
# reasons "85 x 24 = 2040; a ~1.4 deg gap closes it", which multiplies the puff
# COUNT by the step — but 85 puffs have 84 gaps BETWEEN them. The body runs
# with the counter at 0..0x54 and adds 24 AFTER each, so the last puff sits at
# 84 x 24 = 2016 and the closing gap is 2048 - 2016 = 32 steps = 5.625 degrees.
# That is about 1.3x the normal spacing: a visible notch that travels round
# with the phase, not the invisible seam the doc describes. Pinned in
# test_spell_range_ring.
#
# THE ROTATION IS PER DRAWN FRAME, NOT PER GAME TURN. `0x0059d9d0` has exactly
# two xrefs and both are inside this function (0x475bae read-write, 0x475bba
# read), so the phase advances once per call to the drawer and by nothing else
# — it only turns while the ring is on screen. The engine's draw loop is capped
# by `DrawFrameRateLimit`, which FUN_004a42a0 reads from the registry with a
# default of 40 (a byte store of 0x28 to [0x0089ce62] at 0x4a42ce) clamped to
# 12..60 (0x4a42f9 / 0x4a4306). So the honest conversion for a renderer that is
# NOT locked to 40 fps is 8 * 40 = 320 steps of 2048 per second — 56.25 deg/s —
# driven off the wall clock. Ticking it per rendered frame instead would spin
# the ring at whatever framerate the machine happened to give, which is the
# same "the caller is the clock" trap CLAUDE.md records for the ANIBL flames.
# The sprite cycle is the same clock: `[0x00897981]` has a single INC in the
# program (0x4a4710, inside the per-frame FUN_004a4450), so it too steps once
# per drawn frame.
#
# --- THE ART, AND WHY IT IS PALE -------------------------------------------
#
# 0x5ba = 1466, and hfx0-0 1466..1477 are exactly twelve 32x32 sprites, bounded
# by 16x16 art below (1462..1465) and 30x25 above (1478..1481) — a structural
# check on both the base and the modulus that the table never states.
#
# Their bytes are palette indices 33..42 and nothing else, which is AL0's
# alpha-tint encoding: row >> 4 = 2 selects block 2, target (245, 223, 204),
# and the low nibble is alpha/15. EffectSprites already decodes exactly that,
# so `tint_texture(id, 0)` returns the puff as a pale near-white crescent with
# a real alpha ramp. See EffectSprites.gd's header for the blitter decode.
#
# The ink WANDERS inside the 32x32 frame — measured across the twelve: x spans
# 14..30 on 1466 and 0..20 on 1473, y spans 8..27 on 1466 and 15..31 on 1470.
# So the frame is a fixed window and the puff's drift lives in the texture,
# the same trick the chimney smoke and the ANIBL flames use. Since each puff
# picks a different frame ((i + tick) % 12), that drift is what makes the ring
# read as an irregular scatter of puffs rather than 85 identical stamps — do
# not crop the frames.
#
# --- ANCHORING (opcode handlers 0x46b294 and 0x46acf6) ----------------------
#
# Opcode 0x18, the puff (0x46b294):
#
#   0x46b2b1  w = word[record+0x4]           the hfx record's WIDTH
#   0x46b2b5  w >>= 1
#   0x46b2bc  x -= w/2                       centred
#   0x46b2d1  h = word[record+0x6]           the record's HEIGHT
#   0x46b2d5  y -= h                         BOTTOM anchored
#   0x46b2e7  dword[0x005da074] |= 0x8       the AL0 alpha-blend flag
#
# Opcode 0x19, the shadow (0x46acf6), is a three-way tail shared with 0x0f and
# 0x10: opcode 0xf -> sprite 0x16 (22), opcode 0x10 -> 0x47 (71),
# opcode 0x19 -> 0x46 — SEVENTY, the small drop shadow. Same anchoring,
# with a two-pixel nudge down (an add of 2 at 0x46adfc).
#
# ONE CORRECTION TO THE WRITE-UP. `pointer-and-markers.md` calls sprite 70 "a
# 9x2 flat black ellipse". It is 9x2, but it is not black: its every texel is
# palette index 100, and 100 >> 4 = 6 selects AL0 block 6, target (145,105,70)
# BROWN, at step 100 & 15 = 4, i.e. alpha 4/15 = 0.27. The shadow blends the
# ground a quarter of the way toward brown. Sprites 22 and 71 are the same
# single index at 21x4 and 39x6. It goes through the AL0 path for certain —
# 0x46adf1 raises the same flag-8 the puff does — so this is the blit's own
# arithmetic, not a reading. Nothing here has to special-case it: handing 70
# to EffectSprites.tint_texture gives the right colour and alpha by itself.
#
# --- WHAT THIS MODULE DOES NOT OWN ------------------------------------------
#
# The RADIUS (FUN_004c2e30) and the GATE (armed spell or hovered spell tile, no
# ring for Teleport, none without a shaman) belong to the caller, because both
# read live player and spell state this module has no business reaching into.
# The engine's radius is the spell record's `+0x1e` scaled by the altitude
# band table at 0x5aa538 (ALT_BAND_n_SPELL_INCR: 256 in all eight COMPILED
# entries, but constant.dat patches them to 80%..150%, i.e. 204..384 in 8.8)
# with a x4/3 while the shaman stands on the Temple — SpellRange.engine_range,
# which Main's _cast_range applies before calling here. `update` takes it in
# POSITION UNITS, which is what the record holds and what the trig helper is
# fed; FUN_004c2e00's `>> 9` is the only conversion, and it is UNITS_PER_CELL
# below.

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const EffectSprites = preload("res://render/EffectSprites.gd")
const SpriteAnchor = preload("res://render/SpriteAnchor.gd")
const DrawClock = preload("res://sim/DrawClock.gd")

# --- decoded constants -------------------------------------------------------

# A signed compare of the loop counter with 0x54, at-or-below loops — i runs 0..0x54 inclusive.
const PUFFS := 85
# an add of 0x18, masked with 0x7ff.
const ANGLE_STEP := 24
const ANGLE_STEPS := 2048
# a 16-bit add of 8 to [0x0059d9d0], once per drawn frame.
const PHASE_PER_FRAME := 8
# FUN_004a42a0: registry `DrawFrameRateLimit`, default 0x28, clamped 12..60.
# Only the wall-clock REFERENCE forms below (phase_rate, tick_of) use it; the
# live ring steps on DrawClock's iterations, which is what the engine counts.
const DRAW_FPS := 40.0
# An add of 0x5ba after the signed divide by 0xc.
const PUFF_BASE := 1466
const PUFF_FRAMES := 12
# Opcode 0x19's arm of the shared tail at 0x46acf6: a store of 0x46.
const SHADOW_SPRITE := 70
# Neither opcode sets a tint index, so both blit at the AL0 base.
const TINT := 0
# FUN_004c2e00 wraps the radius with an arithmetic shift right by 9.
const UNITS_PER_CELL := 512.0

# Same 1:1 blit ratio every sprite here uses — see Main's
# SPRITE_WORLD_PER_TEXEL and BuildingSmoke's copy of the derivation.
const SPRITE_WORLD_PER_TEXEL_FALLBACK := 6500.0 / (8.0 * 40786.0)
const CAMERA_PATH := "res://gamedata/camera.json"

static var _texel := 0.0


static func world_per_texel() -> float:
	if _texel > 0.0:
		return _texel
	_texel = SPRITE_WORLD_PER_TEXEL_FALLBACK
	if FileAccess.file_exists(CAMERA_PATH):
		var cam = JSON.parse_string(FileAccess.get_file_as_string(CAMERA_PATH))
		if typeof(cam) == TYPE_DICTIONARY and cam.has("modes"):
			var m = cam["modes"][0][0]
			var zoom := float(m.get("zoom", 0.0))
			var d := float(m.get("slant_dist", 0.0))
			if zoom > 0.0 and d > 0.0:
				_texel = d / (8.0 * zoom)
	return _texel


# --- the pure arithmetic, so a test can pin it without a scene ---------------

# Phase steps per SECOND, the wall-clock form of "+8 per drawn frame at the
# 40 fps draw cap". 320/2048 of a turn = 56.25 deg/s, toward increasing angle.
static func phase_rate() -> float:
	return float(PHASE_PER_FRAME) * DRAW_FPS


# The phase after `delta` seconds, wrapped into the engine's 0..2047. Pulled
# out of `update` so a headless test can prove the wall-clock form and the
# decoded per-frame form agree: exactly one 1/40 s step must move it by 8.
static func advance_phase(phase: float, delta: float) -> float:
	return fposmod(phase + phase_rate() * delta, float(ANGLE_STEPS))


# The live form: `iters` drawn frames of the ring's drawer, +8 each.
static func step_phase(phase: float, iters: int) -> float:
	return fposmod(phase + float(PHASE_PER_FRAME * iters), float(ANGLE_STEPS))


# `[0x00897981]` reconstructed off wall time at the default cap (reference).
static func tick_of(elapsed: float) -> int:
	return int(floor(elapsed * DRAW_FPS))


# Puff i's angle in the engine's own 0..2047, given the current phase.
static func angle_of(i: int, phase: int) -> int:
	return (phase + i * ANGLE_STEP) & (ANGLE_STEPS - 1)


# FUN_004e6a70: `x += (SIN[a] * r) >> 16`, `y += (COS[a] * r) >> 16`. So angle
# 0 points along +grid y and angle 512 along +grid x — NOT the other way round,
# and not the usual maths convention.
static func offset_of(angle: int, radius_cells: float) -> Vector2:
	var th := float(angle) / float(ANGLE_STEPS) * TAU
	return Vector2(sin(th) * radius_cells, cos(th) * radius_cells)


# an add of 0x5ba after dividing (i + frame_counter) by 12.
static func sprite_of(i: int, tick: int) -> int:
	return PUFF_BASE + posmod(i + tick, PUFF_FRAMES)


# --- instance ----------------------------------------------------------------
var _fx = null                  # EffectSprites
var _world = null               # sim/World.gd
var _puffs: Array[Sprite3D] = []
var _shadows: Array[Sprite3D] = []
var _phase := 0.0               # [0x0059d9d0]; wrapped into 0..2047 on read
var _ready_ok := false


# `parent` is where the sprites hang (Main's world root). `w` is the sim world,
# consulted only for ground height under each puff. `fx` is a loaded
# EffectSprites; one is made if none is handed over.
func setup(parent: Node3D, w, fx = null) -> bool:
	if parent == null or w == null:
		return false
	_world = w
	_fx = fx
	if _fx == null:
		_fx = EffectSprites.new()
		if not _fx.load_bank():
			return false
	elif not _fx.loaded:
		return false
	# The whole run has to be present or the modulus is drawing something else.
	for i in range(PUFF_FRAMES):
		if not _fx.has_sprite(PUFF_BASE + i):
			return false
	if not _fx.has_sprite(SHADOW_SPRITE):
		return false

	parent.add_child(self)
	for _i in range(PUFFS):
		# The shadow is queued AFTER the puff into the same depth bucket, and
		# the bucket is a head-insert list (0x475cfb, 0x475d66), so the shadow
		# is walked FIRST and the puff lands on top of it.
		var sh := _make_sprite(-1)
		sh.texture = _fx.tint_texture(SHADOW_SPRITE, TINT)
		_shadows.append(sh)
		_puffs.append(_make_sprite(0))
	visible = false
	_ready_ok = true
	return true


# One billboard, drawn like every other effect sprite in this project: unlit
# (the engine never lights a sprite — no shade field in the display-list
# command), and never a shadow caster (sprite shadows are stored as ART, and a
# moving caster re-renders the directional cascades).
func _make_sprite(priority: int) -> Sprite3D:
	var s := Sprite3D.new()
	s.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	s.shaded = false
	s.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	s.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	s.pixel_size = world_per_texel()
	s.render_priority = priority
	add_child(s)
	return s


func hide_ring() -> void:
	visible = false


func shown() -> bool:
	return visible


# The live phase in the engine's 0..2047, for the debug HUD and for tests.
func phase() -> int:
	return int(floor(_phase)) & (ANGLE_STEPS - 1)


# The frame counter [0x00897981]: the main-loop iteration counter itself
# (DrawClock.iterations, clocks.md §3), as HoverBracket reads it.
func tick() -> int:
	return DrawClock.iterations


# Call every frame while the ring should be on screen. `centre` is the caster's
# fractional cell, `radius_units` the spell's range in POSITION UNITS
# (FUN_004c2e30's return), `delta` the frame time in seconds.
func update(centre: Vector2, radius_units: float, delta: float) -> void:
	if not _ready_ok or radius_units <= 0.0:
		visible = false
		return
	visible = true
	# a 16-bit add of 8 to [0x59d9d0] at 0x475bae is in the ring's own drawer
	# FUN_00475a70, so it runs once per main-loop iteration that DRAWS the
	# ring: DrawClock.iter_steps (0 or 1 this Godot frame), not wall time.
	_phase = step_phase(_phase, DrawClock.iter_steps)
	var r := radius_units / UNITS_PER_CELL
	var ph := phase()
	var t := tick()
	for i in range(PUFFS):
		var off := offset_of(angle_of(i, ph), r)
		var gx := centre.x + off.x
		var gy := centre.y + off.y
		# Ground height RE-SAMPLED per puff (0x475c95), which is what makes the
		# ring ride the terrain instead of sitting on a plane. cell_pos_f also
		# carries this frame's curvature drop, so the ring stays seated when
		# the camera moves — the same reason the anchor refresh re-derives
		# every standing node.
		var g := GlobeMesh.cell_pos_f(_world, gx, gy)
		# The engine only draws what stands inside the per-view region; a puff
		# past the rim must vanish with its ground.
		var inside := GlobeMesh.region_contains(
			GlobeMesh.wrap_deltaf(GlobeMesh.origin.x, gx),
			GlobeMesh.wrap_deltaf(GlobeMesh.origin.y, gy))

		var puff: Sprite3D = _puffs[i]
		puff.visible = inside
		var shadow: Sprite3D = _shadows[i]
		shadow.visible = inside
		if not inside:
			continue
		var tex: ImageTexture = _fx.tint_texture(sprite_of(i, t), TINT)
		puff.texture = tex
		# Bottom-centre on the ground point, the engine's `x -= w/2, y -= h`
		# in screen pixels (render/SpriteAnchor.gd): Sprite3D.offset lives in
		# the billboard's plane, so the node stays ON the point.
		if tex != null:
			puff.offset = SpriteAnchor.sprite3d_offset(-1, tex.get_width(), tex.get_height())
		puff.position = g
		if shadow.texture != null:
			shadow.offset = SpriteAnchor.sprite3d_offset(-1, shadow.texture.get_width(),
				shadow.texture.get_height())
		shadow.position = g
