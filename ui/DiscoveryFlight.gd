extends Node2D
#
# THE SPELL GRANT'S GLYPH FLIGHT — block 0x98c5a8, start FUN_004841b0, step
# FUN_00484320, draw FUN_00484870. Decoded 2026-10-04:
# docs/engine/decodes/discovery_swirl.md §3 (the stage arithmetic below is
# that section's, integer for integer).
#
# The granted spell's own glyph leaves the Discovery's screen point, spins and
# grows to 8x while drifting toward the middle of the 3D view, swings back, then
# shrinks and accelerates in a straight line into that spell's tile on the
# panel, landing upright. Screen pixels throughout, NOT scaled with resolution
# (§3.3); one step per drawn frame, and the loop is held to 20 fps while a grant effect is live (§1.2, below).
#
# The 200-spark burst that starts beside it is ui/DiscoveryBurst.gd (§4). The
# SINGLETON SPARKLE on the tile (§6) lives here, because the glyph arms it:
# sprites 1288..1293 in white, armed with ttl 100 at op 5 tick 4 and re-armed
# with ttl 4 when the glyph lands, which in practice cuts it short. It outlives
# the glyph by those four frames. The arrival RING (§6) is compiled out of the
# D3D build — popTB draws it, D3DPopTB only counts it — so it is omitted.
# The building and mana variants are ui/BuildingFlight.gd and ui/ManaRibbon.gd.

signal arrived(disc_id: int)
signal finished

const DrawClock = preload("res://sim/DrawClock.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")

# 20, not the 40 cap: while any grant effect is live the effects set
# `[0x96ead4] |= 4` (FUN_0049cf90(4)), and in the in-game mode
# (`[0x88f000] == 2`, which dispatches to FUN_004a4960 at 0x4a4755) the main
# loop then caps itself at min(cap, FUN_0049cfe0()) = 0x14 = 20 frames a
# second (0x4a4792..0x4a47b7). One step per drawn frame, so the original
# played these at 20 steps a second — ours ran twice as fast (the playtester,
# 2026-10-11: "the animation for granting a spell seems quite fast").
const SIZE_START := 0x34              # 52 -> drawn at size/32 x native
const SIZE_PEAK := 0x100
const SPIN_TARGET := 0x78e
const SPEED_CAP := 0x50

var tex: Texture2D = null
var fx = null                         # EffectSprites, for the singleton sparkle
var src := Vector2i.ZERO
var vc := Vector2i.ZERO               # the 3D view's centre
var dst := Vector2i.ZERO              # the spell tile's centre
var disc_id := -1

var _stage := 0
var _tick := 0
var _script := [[0, 0], [1, 1], [3, 160], [4, 4], [5, 160]]
var _pos := Vector2i.ZERO
var _aim := Vector2i.ZERO
var _speed := 0
var _heading := 0
var _angle := 0
var _spin := 0
var _size := SIZE_START
var _adv := true                      # G[+0x13]: advance the stage next step
var _arrived_sent := false
var _done := false
var _glyph_done := false
const SPARK_BASE := 0x508             # 1288, the six biggest frames of the flash
const SPARK_FRAMES := 6
var _spark_ttl := 0
var _spark_frame := 0


static func _isqrt(v: int) -> int:
	return int(sqrt(float(maxi(v, 0))))


# FUN_00586074 through the engine's own table (EnginePhysics.atan_engine, held
# to the exe over 6000 cases): x += sin a, y += cos a toward (dx, dy). The float
# atan2 this used was 2/2048 off the engine's integer table (599 against 597 on
# the first fixture row) and every later heading inherited it.
static func _bearing(dx: int, dy: int) -> int:
	return EnginePhysics.bearing(dx, dy)


# FUN_004e6a70 without the torus wrap: the sine TABLE (CamShake.sin16 = trunc of
# 65536 sin), an arithmetic >> 16 (floor), kept as a signed 16-bit screen point.
static func _move(p: Vector2i, a: int, s: int) -> Vector2i:
	return Vector2i(EnginePhysics.s16(p.x + ((EnginePhysics.sin16(a) * s) >> 16)),
		EnginePhysics.s16(p.y + ((EnginePhysics.cos16(a) * s) >> 16)))


# `[0x89c669] & 0x40000000`: set by op 1 (0x48438f), cleared when the script
# runs out (0x48483d) — the whole glyph flight, not the sparkle that outlives
# it. Its one reader (0x46e224) zeroes `[0x74a2f0]`, the model drawers' HOVER
# gate (0x4710cb, 0x472451): no hovered model is highlighted while it is set.
func hover_locked() -> bool:
	return _stage >= 1 and not _glyph_done


func _process(_delta: float) -> void:
	if _done:
		return
	# One step per DRAWN frame: sim/DrawClock.gd steps at 20 Hz while this node
	# is live (Main raises the PARTICLES throttle for it), once per Godot frame
	# at most.
	if DrawClock.steps > 0:
		step_once()
	queue_redraw()


# ONE pass of FUN_00484320 (or, once the glyph is done, the sparkle's ttl).
# Public so the suite can hold it to gamedata/oracle/spell_ribbon.json.
func step_once() -> void:
	if _done:
		return
	if _glyph_done:
		# Only the sparkle is left: ttl--, done below 1 (§6).
		_spark_ttl -= 1
		if _spark_ttl < 1:
			_done = true
			finished.emit()
			queue_free()
	else:
		_step()


func _step() -> void:
	if _adv:
		_adv = false
		_stage += 1
		_tick = 0
		if _stage >= _script.size():
			_glyph_done = true
			if _spark_ttl < 1:
				_done = true
				finished.emit()
				queue_free()
			return
	var op := int(_script[_stage][0])
	var dur := int(_script[_stage][1])
	var first := _tick == 0
	var mv := true
	var sp := false
	match op:
		1:
			_pos = src
			_aim = vc
			_heading = _bearing(_aim.x - src.x, _aim.y - src.y)
			_speed = 0
			mv = false
			_adv = true
			_angle = 0
			_spin = 0
			_size = SIZE_START
		3:
			var d0 := _isqrt((src.x - _aim.x) * (src.x - _aim.x) + (src.y - _aim.y) * (src.y - _aim.y))
			var v := ((d0 * 180) >> 8) / 5
			if _tick >= 5:
				v = (11 - _tick) * v / 7
			_speed = maxi(v, 2)
			sp = true
			if _tick < 9:
				_spin = (SPIN_TARGET - _angle) / (9 - _tick)
			else:
				_spin -= 0x33
			if _tick < 5:
				_size += (SIZE_PEAK - _size) / (5 - _tick)
			if _tick >= 12:
				_adv = true
		4:
			if first:
				_speed = 2
			_spin -= 0x2d
			sp = true
			if _tick >= dur:
				_adv = true
		5:
			if first:
				_spin -= 0x1c
				_aim = dst
				_heading = _bearing(dst.x - _pos.x, dst.y - _pos.y)
			if _tick < 6:
				_spin -= 0x22
			elif _tick == 6:
				_spin = _spin / 2
			else:
				_spin -= 0x16
			_size = maxi(_size - 0x14, SIZE_START)
			sp = true
			if _tick == 4:
				_spark_ttl = 100              # singleton_sparkle(dst, 100)
				_spark_frame = 0
			_speed = mini((_speed * 48) >> 5, SPEED_CAP)
			var d := _isqrt((_pos.x - _aim.x) * (_pos.x - _aim.x) + (_pos.y - _aim.y) * (_pos.y - _aim.y))
			if d <= _speed * 3 and not _arrived_sent:
				_arrived_sent = true
				arrived.emit(disc_id)          # D[+0x7a] = 1: the grant next think
			if _speed > d:
				_speed = d
				sp = false
				_angle = 0
				_tick = dur
			if _tick >= dur:
				_adv = true
				_spark_ttl = 4                # re-armed short on landing
	if mv:
		_pos = _move(_pos, _heading, _speed)
	_tick += 1
	if sp and _spin != 0:
		_angle = (_angle + _spin) & 0x7ff


func _draw() -> void:
	if _done:
		return
	_draw_sparkle()
	if tex == null or _glyph_done or _stage < 1:
		return
	var sc := float(_size) / 32.0
	var w := float(tex.get_width()) * sc
	var h := float(tex.get_height()) * sc
	if _angle == 0:
		# angle exactly 0 draws with its TOP-LEFT at (x, y) (FUN_004f9bc0) — the
		# engine's quirk on the first and the landing frame.
		draw_texture_rect(tex, Rect2(Vector2(_pos), Vector2(w, h)), false)
		return
	# Otherwise centred and rotated; increasing angle turns COUNTER-clockwise
	# on screen, i.e. a negative Godot rotation (y points down).
	var rad := -float(_angle) * TAU / 2048.0
	draw_set_transform(Vector2(_pos), rad, Vector2.ONE)
	draw_texture_rect(tex, Rect2(Vector2(-w * 0.5, -h * 0.5), Vector2(w, h)), false)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


# The singleton sparkle at the tile: base + frame in white (tint 0) at
# (x - w/2, y - h*0xb0/256), frame cycling per draw. Drawn before the glyph,
# as the clock function draws it before the glyph block (§1.2).
func _draw_sparkle() -> void:
	if _spark_ttl < 1 or fx == null:
		return
	var t: Texture2D = fx.white_texture(SPARK_BASE + _spark_frame)
	if t != null:
		var sz := t.get_size()
		draw_texture(t, Vector2(float(dst.x) - sz.x * 0.5,
			float(dst.y) - floorf(sz.y * 176.0 / 256.0)))
	_spark_frame = (_spark_frame + 1) % SPARK_FRAMES
