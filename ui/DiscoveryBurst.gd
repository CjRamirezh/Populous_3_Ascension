extends Node2D
#
# THE GRANT'S SPARKLE BURST — the particle block 0x988a88 started by
# FUN_00481490 beside the glyph (spell) or model (building) flight, stepped by
# FUN_00482290. Decoded 2026-10-04: docs/engine/decodes/discovery_swirl.md §4
# (the script) and §5 (the particle system it runs on).
#
# 200 sparkles leave the glyph's own screen point in a ±45° cone toward the
# middle of the 3D view, fly STRAIGHT (nothing steers ops 7 and 8) at their
# spawn speed, are whitened 14 a frame from frame 9, and die 10 a frame from
# frame 3. Script {0,0},{7,1},{8,20}: op 7 with dur 1 runs TWICE (its end test
# is `dur <= tick` after the first frame), so frame 1 throws a batch at the
# attractor's initial (0,0) — the screen's top-left — and frame 2 re-throws
# all 200 at the view centre; frame 1's batch survives only as trail specks.
# Screen pixels, NOT scaled with resolution (§5.4); one step per drawn frame
# while the loop is held to 20 fps for a live grant effect (§1.2).
#
# The trail specks are NOT an AL0 ramp: they blit with `[0x5da074] |= 8` and no
# table selected, i.e. the sprite's SHAPE in white at the global alpha (§5.4).
# That alpha (`[0x5d570c]`) is 0x55 = 85/255 outside a menu (DECODED 2026-10-21d,
# messages.md "D3D flag-8"): the flag-8 sprite builder (0x4f960a..0x4f9632) emits
# it as the vertex alpha and its only writer other than the menu fade restores
# 0x55 - TRAIL_ALPHA below. The RNG
# is Godot's, not the engine's rng2 (the draw ORDER per particle is the
# engine's, so a seeded port could swap it in).

signal finished

const EffectSprites = preload("res://render/EffectSprites.gd")

# 20, not the 40 cap: while any grant effect is live the effects set
# `[0x96ead4] |= 4` (FUN_0049cf90(4)), and in the in-game mode
# (`[0x88f000] == 2`, which dispatches to FUN_004a4960 at 0x4a4755) the main
# loop then caps itself at min(cap, FUN_0049cfe0()) = 0x14 = 20 frames a
# second (0x4a4792..0x4a47b7). One step per drawn frame, so the original
# played these at 20 steps a second — ours ran twice as fast (the playtester,
# 2026-10-11: "the animation for granting a spell seems quite fast").
const DrawClock = preload("res://sim/DrawClock.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")
const COUNT := 200                       # +0x5d = 0 -> 200
const BIG := 0x508                       # 1288, (r1 & 0xf) == 1
const SMALL := 0x50e                     # 1294
const FRAMES := 6
const TRAIL_BASE := 0x13e                # 318 + age, 15x16 specks
const TRAILS := 4
const TRAIL_SPEED_KEEP := 6              # speed * 6 >> 4 per frame
const KILL_FRAMES := 20                  # op 8 dur: 200/20 = 10 a frame
const TINT_START := 8                    # tint entry {start 8, dur 14, tint 0}
const TINT_DUR := 14
# byte[0x5a89cb + 5t] - 2 for tribes 0..3: the tribe's AL0 block as a shift
# from the art's block 2 (§5.5) — blue +2, red -2, orange -1, green +1.
const TRIBE_TINT := [2, -2, -1, 1]
const TRAIL_ALPHA := 85.0 / 255.0        # [0x5d570c], .data 0x55 (0x4f9625)
static var _silhouettes := {}            # sprite id -> white-shape texture

var fx = null                            # EffectSprites, loaded
var src := Vector2i.ZERO
var vc := Vector2i.ZERO                  # the 3D view's centre
var view_w := 640                        # VP.w for the wobble range

var _rng := RandomNumberGenerator.new()
var _p: Array = []                       # {x, y, speed, heading, sprite, frame, tint}
var _trails: Array = []                  # 4 rings of {age, pts: [[x, y, h, s]]}
var _cursor := 0
var _att := Vector2i.ZERO                # starts at (0,0): the first batch
var _wobble := 0
var _stage := 0
var _tick := 0
var _frame := 0                          # +0x3b, the tint script's clock
var _tint_active := false
var _tint_done := false
var _adv := true
var _done := false


func _ready() -> void:
	_rng.randomize()
	# FUN_00481900 leaves the attractor's x wobble at a random offset in
	# [-VP.w/8, VP.w/8); direction 0, so it never moves afterwards (§4).
	var w8 := maxi(view_w >> 3, 1)
	_wobble = _rng.randi_range(-w8, w8 - 1)
	for _r in range(TRAILS):
		_trails.append({"age": TRAILS, "pts": []})


# The engine's integer atan and sine table (EnginePhysics: oracle-held), not
# float atan2 / sin: the float form is 2/2048 off the exe's bearing, which
# gamedata/oracle/spell_ribbon.json caught on the glyph flight's first row.
static func _aim(dx: int, dy: int) -> int:
	return EnginePhysics.bearing(dx, dy)


static func _move(x: int, y: int, a: int, s: int) -> Vector2i:
	return Vector2i(EnginePhysics.s16(x + ((EnginePhysics.sin16(a) * s) >> 16)),
		EnginePhysics.s16(y + ((EnginePhysics.cos16(a) * s) >> 16)))


func _process(_delta: float) -> void:
	if _done:
		return
	# One step per DRAWN frame (sim/DrawClock.gd: 20 Hz while this is live).
	if DrawClock.steps > 0:
		_step()
	queue_redraw()


# Op 7: every particle re-emitted at the source in the ±45° cone around the
# current attractor. Per-particle draw order is the engine's: sprite select,
# speed, heading, max turn, drag, frame, tint (§5.2).
func _emit_all() -> void:
	_p.clear()
	var base := _aim(_att.x - src.x, _att.y - src.y)
	for _i in range(COUNT):
		var big := (_rng.randi() & 0xf) == 1
		var speed := 14 + _rng.randi() % 30
		var heading := (base - 0x100 + (_rng.randi() & 0x1ff)) & 0x7ff
		_rng.randi()                     # max turn: unused, nothing steers
		_rng.randi()                     # drag: unused
		var frame := _rng.randi() % FRAMES
		var tint: int = TRIBE_TINT[_rng.randi() & 3]   # +0x65 > 99: a random tribe
		_p.append({"x": src.x, "y": src.y, "speed": speed, "heading": heading,
			"sprite": BIG if big else SMALL, "frame": frame, "tint": tint})


func _step() -> void:
	if _adv:
		_adv = false
		_stage += 1
		_tick = 0
		if _stage >= 3:                  # count 3: {0,0},{7,1},{8,20}
			_done = true
			finished.emit()
			queue_free()
			return
	# Every op ends on `tick >= dur`, tested BEFORE the tick advances: op 7
	# (dur 1) therefore runs at tick 0 and tick 1, op 8 (dur 20) at 0..20.
	if _stage == 1:
		_emit_all()
		if _tick >= 1:
			_adv = true
	elif _stage == 2:
		# Op 8: clear the first n/dur LIVE particles, in array order.
		var k := COUNT / KILL_FRAMES
		for p in _p:
			if k <= 0:
				break
			if int(p["sprite"]) != 0:
				p["sprite"] = 0
				k -= 1
		if _tick >= KILL_FRAMES:
			_adv = true
	_tick += 1
	# The attractor update (not a homing op): the view centre plus the wobble.
	_att = Vector2i(vc.x + _wobble, vc.y)
	# Trail ring: this frame's live particles, then age the older three.
	var pts: Array = []
	for p in _p:
		if int(p["sprite"]) != 0:
			pts.append([int(p["x"]), int(p["y"]), int(p["heading"]), int(p["speed"]) / 2])
	_trails[_cursor] = {"age": 0, "pts": pts}
	_cursor = (_cursor + 1) & (TRAILS - 1)
	for p in _p:
		if int(p["sprite"]) == 0:
			continue
		var m := _move(int(p["x"]), int(p["y"]), int(p["heading"]), int(p["speed"]))
		p["x"] = m.x
		p["y"] = m.y
	# The tint script: EQUALITY start test, then n/dur a frame to tint 0.
	if not _tint_done:
		if _frame == TINT_START:
			_tint_active = true
		_frame += 1
		if _tint_active:
			var k2 := COUNT / TINT_DUR
			for p in _p:
				if k2 <= 0:
					break
				if int(p["sprite"]) != 0 and int(p["tint"]) != 0:
					p["tint"] = 0
					k2 -= 1
			if TINT_START + TINT_DUR == _frame:
				_tint_active = false
				_tint_done = true
	for r in range(TRAILS):
		if r == (_cursor - 1) & (TRAILS - 1):
			continue
		var ring: Dictionary = _trails[r]
		ring["age"] = int(ring["age"]) + 1
		for pt in ring["pts"]:
			var m2 := _move(int(pt[0]), int(pt[1]), int(pt[2]), int(pt[3]))
			pt[0] = m2.x
			pt[1] = m2.y
			pt[3] = int(pt[3]) * TRAIL_SPEED_KEEP >> 4


func _draw() -> void:
	if fx == null or _done:
		return
	# Trails first (0x4837b6..), sprite 318 + age, centred.
	for ring in _trails:
		var age := int(ring["age"])
		if age >= TRAILS:
			continue
		var tex: Texture2D = _silhouette(TRAIL_BASE + age)
		if tex == null:
			continue
		var sz := tex.get_size()
		var mod := Color(1, 1, 1, TRAIL_ALPHA)
		for pt in ring["pts"]:
			draw_texture(tex, Vector2(float(pt[0]) - sz.x * 0.5,
				float(pt[1]) - sz.y * 0.5), mod)
	# Particles: base + frame, at (x - w/2, y - h*0xb0/256); the frame advances
	# per DRAW (§5.4).
	for p in _p:
		var sid := int(p["sprite"])
		if sid == 0:
			continue
		var t: Texture2D = fx.tint_texture(sid + int(p["frame"]), int(p["tint"]))
		if t != null:
			var s2 := t.get_size()
			draw_texture(t, Vector2(float(p["x"]) - s2.x * 0.5,
				float(p["y"]) - floorf(s2.y * 176.0 / 256.0)))
		p["frame"] = (int(p["frame"]) + 1) % FRAMES


# The sprite's shape in white: every opaque texel becomes (255,255,255).
func _silhouette(id: int) -> Texture2D:
	if _silhouettes.has(id):
		return _silhouettes[id]
	var plain: Texture2D = fx.plain_texture(id)
	var out: Texture2D = null
	if plain != null:
		var img := plain.get_image()
		img.convert(Image.FORMAT_RGBA8)
		for y in range(img.get_height()):
			for x in range(img.get_width()):
				var c := img.get_pixel(x, y)
				if c.a > 0.0:
					img.set_pixel(x, y, Color(1, 1, 1, c.a))
		out = ImageTexture.create_from_image(img)
	_silhouettes[id] = out
	return out
