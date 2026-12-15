extends Node2D
#
# THE SHAMAN-DEATH SWIRL — FUN_00481da0 (one of the two players is the local
# one), the particle block 0x988a88 stepped and drawn by FUN_00482290. Decoded:
# docs/formats/unit-state-visuals.md §E.2-E.3. A SCREEN-SPACE effect: 200
# sparkles leave one panel widget, plume toward the middle of the view, sweep
# sideways into a curving ribbon, then home on the other widget and are
# absorbed there.
#
#   you killed a shaman: from the dead tribe's strip (element 0x22+i, our
#                        elements 9/10/11) into your portrait (0x29, elem 1)
#   your shaman died:    from your portrait out to the killer's strip
#
# The script (stage count 5; slot 0 is skipped because the stage index is
# bumped before the opcode is read):
#   1  op 6, 1 tick   emit 200 in a ±45° cone at the attractor
#   2  op 3, 8 ticks  fly at the attractor (view centre + wobble)
#   3  op 4           as op 3, wobble += 8 a tick, ends past (vw/8)*5/2 — the
#                     sideways sweep that turns the plume into a RIBBON
#   4  op 5, 22 ticks home on the destination: speed cap 100, turn
#                     tick*0x1a + 0x0b, bias tick*3 + 2; within 9 px in both
#                     axes a particle is absorbed
# and every tick, after the op, each live particle is steered (the common
# tail): it speeds UP when heading at the attractor (k = 0x40 + bias) and
# slows when heading away (0x40 - bias), clamped 12..cap, turns toward the
# attractor by at most its max turn (FUN_004e6bc0), and moves (FUN_004e6a70).
#
# Sprites: 1 in 16 the big 0x508 sparkle, else the small 0x50e twinkle, 6
# frames, drawn through the DEAD tribe's AL0 block — white stars for blue,
# orange-red for red. Sounds: 0xd0 "swirl" (you killed one) / 0xd1 "badswirl"
# (yours died) at the start, 0x72 "discoend" as the ribbon lands (tick 10 of
# the homing stage, where FUN_004811a0 fires and player[+0xa05] is cleared).
#
# OURS, named: the RNG is Godot's (draw ORDER per particle follows the decode);
# trail specks are the burst's white silhouettes (DiscoveryBurst.gd), not a
# tinted ramp; speeds are engine screen pixels at 20 steps a second, the rate
# the in-game loop is held to while such an effect is live (DiscoveryBurst).

signal landed

const EffectSprites = preload("res://render/EffectSprites.gd")
const DiscoveryBurst = preload("res://ui/DiscoveryBurst.gd")

const DrawClock = preload("res://sim/DrawClock.gd")
const COUNT := 200                       # +0x5d = 0 -> 200
const BIG := 0x508
const SMALL := 0x50e
const FRAMES := 6
const MIN_SPEED := 12
const CAP_START := 0x1c                  # +0x53
const CAP_HOMING := 100
const BIAS_START := 0x0c                 # +0x55
const ABSORB := 9                        # px, both axes
const STAGE_TICKS := [0, 1, 8, -1, 22]   # slot k's duration; -1 = op 4's sweep
const WOBBLE_STEP := 8
const LAND_TICK := 10                    # FUN_004811a0, +0xa05 cleared
const SPARK_TICKS := [4]                 # op 5: re-arm at the destination (0x482807)
# THE SINGLETON SPARKLE (block 0x988a68, discovery_swirl.md §6): ONE white
# 6-frame flash, 1288..1293, drawn by the clock FUN_00480ea0 BEFORE the block
# steps, ttl-- per drawn frame. This script arms it three times, each arm
# REPLACING the last (rep stosd over the block, frame 0):
#   op 6's FIRST tick at the SOURCE, ttl 100 (0x4829a7 case 5, ecx = "stage
#     just advanced"; FUN_004811a0 at the same point draws nothing in D3D) —
#     when YOUR shaman dies this is the white STARBURST in the empty portrait
#     box, from D until op 5's tick 4 (retail footage: ~2.6-2.9 s);
#   op 5's tick 4 at the attractor (= the destination), ttl 100 (0x482815);
#   the end of op 5 at the attractor, ttl 4 (0x48294c -> 0x483268).
const SPARK_SRC_TTL := 100
const SPARK_ARRIVE_TTL := 100
const SPARK_END_TTL := 4
const STAGE_OPS := [0, 6, 3, 4, 5]       # the shaman script's op per slot
# {start frame, duration, tint}: whiten 200/12 = 16 a frame from frame 8, so 192
# turn white and 8 keep the dead tribe's colour (discovery_swirl.md §5.3, §9 —
# the second entry {16,10,killer} can never fire, so it is left out).
const SHAMAN_TINTS := [[8, 12, 0]]

var fx = null                            # EffectSprites, loaded
var src := Vector2i.ZERO
var dst := Vector2i.ZERO
var vc := Vector2i.ZERO                  # the 3D view's centre
var view_w := 640
var tint := 2                            # the DEAD tribe's AL0 block shift

var _rng := RandomNumberGenerator.new()
var _p: Array = []
var _trails: Array = []
var _cursor := 0
var _stage := 0
var _tick := 0
var _adv := true
var _wobble := 0
var _cap := CAP_START
var _bias := BIAS_START
var _att := Vector2i.ZERO
var _spark_pos := Vector2i.ZERO          # +0x00/+0x02
var _spark_ttl := 0                      # +0x15; live while >= 1
var _spark_frame := 0                    # +0x0f
var _spark_draw: Array = []              # [x, y, frame] drawn this frame, or []
var _done := false
var tint_script: Array = SHAMAN_TINTS.duplicate(true)
var _dir := 1                            # +0x5f
var _wobble_timer := 16                  # +0x60
var _frame_counter := 0                  # +0x3b
var _tint_cur := 0                       # +0x37
var _tint_active := false                # +0x39


func _ready() -> void:
	_rng.randomize()
	var w8 := maxi(view_w >> 3, 1)
	_wobble = _rng.randi_range(-w8, w8 - 1)  # +0x59, random ±VP.w/8
	_att = vc
	for _r in range(DiscoveryBurst.TRAILS):
		_trails.append({"age": DiscoveryBurst.TRAILS, "pts": []})


func _process(_delta: float) -> void:
	# One step per DRAWN frame (sim/DrawClock.gd: 20 Hz while this is live).
	if DrawClock.steps > 0:
		step_frame()
	queue_redraw()


# One drawn frame in FUN_00480ea0's order: the singleton sparkle is drawn and
# aged FIRST (0x480ed0..0x480fa5), then the particle block steps (0x480fb5),
# so an arm made by this frame's step is first drawn on the next frame.
func step_frame() -> void:
	_spark_draw = []
	if _spark_ttl >= 1:
		_spark_draw = [_spark_pos.x, _spark_pos.y, _spark_frame]
		_spark_ttl -= 1
		if _spark_ttl >= 1:
			_spark_frame = (_spark_frame + 1) % FRAMES
	if not _done:
		_block_step()
	elif _spark_ttl < 1:
		queue_free()


# The particle block's pass (FUN_00482290); ManaRibbon runs its own script.
func _block_step() -> void:
	_step()


func _arm_spark(at: Vector2i, ttl: int) -> void:
	_spark_pos = at
	_spark_ttl = ttl
	_spark_frame = 0


func spark_live() -> bool:
	return _spark_ttl >= 1


func _emit(n: int) -> void:
	var base := DiscoveryBurst._aim(_att.x - src.x, _att.y - src.y)
	while _p.size() < COUNT and n > 0:
		n -= 1
		var big := ((_rng.randi() >> 13) & 0xf) == 1
		var speed := 0x0e + _rng.randi() % 0x1e
		var heading := (base - 0x100 + (_rng.randi() & 0x1ff)) & 0x7ff
		var turn := 0x44 + _rng.randi() % 0x44
		_rng.randi()                         # drag: used by op 2 only
		_p.append({"x": src.x, "y": src.y, "speed": speed, "heading": heading,
			"turn": turn, "sprite": BIG if big else SMALL,
			"frame": _rng.randi() % FRAMES})


func _step() -> void:
	if _adv:
		_adv = false
		_stage += 1
		_tick = 0
		_cap = CAP_START                 # +0x53 reset to 0x1c on each advance
		_bias = BIAS_START               # +0x55 reset to 0x0c
		if _stage >= STAGE_TICKS.size():
			_finish()
			return
	var op: int = int(STAGE_OPS[_stage])
	var homing := false
	match _stage:
		1:
			if _tick == 0:
				_arm_spark(src, SPARK_SRC_TTL)   # 0x4829a7: the starburst at the source
			_emit(COUNT)                     # count / duration(1)
			if _tick >= int(STAGE_TICKS[1]):
				_adv = true
		2:
			if _tick >= int(STAGE_TICKS[2]):
				_adv = true
		3:
			if _tick == 0:
				_wobble = 0                  # op 4's first frame
			# the test reads the wobble BEFORE this frame's +8 (the tail adds it)
			if _wobble > ((view_w >> 3) * 5) / 2:
				_adv = true
		4:
			homing = true
			_cap = CAP_HOMING
			_bias = _tick * 3 + 2
			if SPARK_TICKS.has(_tick):
				_arm_spark(_att, SPARK_ARRIVE_TTL)
			if _tick == LAND_TICK:
				landed.emit()
			var live := 0
			for p in _p:
				if int(p["sprite"]) == 0:
					continue
				if absi(int(p["x"]) - _att.x) < ABSORB and absi(int(p["y"]) - _att.y) < ABSORB:
					p["sprite"] = 0
				else:
					live += 1
			if live == 0 or _tick >= int(STAGE_TICKS[4]):
				_arm_spark(_att, SPARK_END_TTL)
				_adv = true
	_tail(op, op != 6, homing)       # op 6 emits; only ops 3/4/5 steer


# THE COMMON TAIL of FUN_00482290 (discovery_swirl.md §5.3), shared with the
# mana ribbon (ui/ManaRibbon.gd) because the engine shares it: one particle
# block, one stepper, different scripts. Steer (ops 3/4/5 only), wobble with
# its flip timer, trail ring, move, tint script.
#
# THE HOMING SNAP: a homing particle facing within 0x138 of the attractor and
# closer than one step lands EXACTLY on it (`s = isqrt(d²)`). This file used to
# carry its own copy of the tail WITHOUT the snap (and with the attractor
# switched a frame early, no wobble bounce, and trails still drifting while
# homing), so a particle at the homing cap of 100 px a frame jumped straight
# over the 9 px absorb box and kept going — past the portrait to the LEFT, off
# the panel. Feedback, 2026-10-21: "it didn't fly into the mana crystal icon, it
# went too far to the left". Measured before the fix at 720p: 72 of 200
# particles still alive when the homing stage timed out, the leftmost at screen
# x = 1; at 1080p 186 of 200. The endpoint itself (element 0x29, our ELEM[1])
# was right all along.
func _tail(op: int, steer: bool, homing: bool) -> void:
	var max_turn_h := _tick * 0x1a + 0x0b
	if steer:
		for p in _p:
			if int(p["sprite"]) == 0:
				continue
			var x := int(p["x"])
			var y := int(p["y"])
			var h := int(p["heading"])
			var sp := int(p["speed"])
			var away := DiscoveryBurst._aim(x - _att.x, y - _att.y)
			var k := 0x42
			if sp >= MIN_SPEED:
				var d := absi(((away - h + 0x400) & 0x7ff) - 0x400)
				k = 0x40 - _bias if d < 0x200 else 0x40 + _bias
			sp = clampi((sp * k) >> 6, MIN_SPEED, _cap)
			var want := DiscoveryBurst._aim(_att.x - x, _att.y - y)
			var turn := max_turn_h if homing else int(p["turn"])
			var dd := ((want - h + 0x400) & 0x7ff) - 0x400
			p["heading"] = (h + clampi(dd, -turn, turn)) & 0x7ff
			p["speed"] = sp
	_tick += 1
	# the wobble: a 16..31-frame timer, odd rolls flip the direction
	_wobble_timer -= 1
	if _wobble_timer < 1:
		_wobble_timer = 16 + (_rng.randi() & 0xf)
		if (_rng.randi() & 1) == 1:
			_dir = -_dir
	var next_att := _att
	if homing:
		next_att = dst                           # takes effect NEXT frame
	else:
		if op == 4:
			_wobble += WOBBLE_STEP
		else:
			_wobble += 8 * _dir
			var w8 := view_w >> 3
			if _wobble > w8:
				_wobble = w8
				_dir = -1
			elif _wobble < -w8:
				_wobble = -w8
				_dir = 1
		next_att = Vector2i(vc.x + _wobble, vc.y)
	# the trail ring: this frame's live particles, then the older three aged
	var pts: Array = []
	for p in _p:
		if int(p["sprite"]) != 0:
			pts.append([int(p["x"]), int(p["y"]), int(p["heading"]), int(p["speed"]) / 2])
	_trails[_cursor] = {"age": 0, "pts": pts}
	_cursor = (_cursor + 1) & (DiscoveryBurst.TRAILS - 1)
	for p in _p:
		if int(p["sprite"]) == 0:
			continue
		var s := int(p["speed"])
		var h2 := int(p["heading"])
		if homing:
			var dx := _att.x - int(p["x"])
			var dy := _att.y - int(p["y"])
			var d2 := dx * dx + dy * dy
			var want2 := DiscoveryBurst._aim(dx, dy)
			var ang := absi(((h2 - want2 + 0x400) & 0x7ff) - 0x400)
			if ang < 0x138 and d2 > 0 and d2 < s * s:
				s = int(sqrt(float(d2)))
				h2 = want2
		var m := DiscoveryBurst._move(int(p["x"]), int(p["y"]), h2, s)
		p["x"] = m.x
		p["y"] = m.y
	_tint_pass()
	for r in range(DiscoveryBurst.TRAILS):
		if r == (_cursor - 1) & (DiscoveryBurst.TRAILS - 1):
			continue
		var ring: Dictionary = _trails[r]
		ring["age"] = int(ring["age"]) + 1
		if not homing:
			for pt in ring["pts"]:
				var m2 := DiscoveryBurst._move(int(pt[0]), int(pt[1]), int(pt[2]), int(pt[3]))
				pt[0] = m2.x
				pt[1] = m2.y
				pt[3] = (int(pt[3]) * DiscoveryBurst.TRAIL_SPEED_KEEP) >> 4
	_att = next_att


# The tint script (§5.3): an EQUALITY test on the frame counter starts an entry,
# then each frame the first n/dur live particles whose tint differs are recoloured.
func _tint_pass() -> void:
	if _tint_cur >= tint_script.size():
		return
	var e: Array = tint_script[_tint_cur]
	if int(e[0]) == _frame_counter:
		_tint_active = true
	_frame_counter += 1
	if not _tint_active:
		return
	var quota := COUNT / maxi(int(e[1]), 1)
	for p in _p:
		if quota <= 0:
			break
		if int(p["sprite"]) != 0 and int(p.get("tint", tint)) != int(e[2]):
			p["tint"] = int(e[2])
			quota -= 1
	if int(e[0]) + int(e[1]) == _frame_counter:
		_tint_active = false
		_tint_cur += 1


func _finish() -> void:
	_done = true
	if _spark_ttl < 1:
		queue_free()                     # else freed when the sparkle runs out


func _draw() -> void:
	if fx == null:
		return
	# The singleton first, as the clock draws it before the block (§6).
	if not _spark_draw.is_empty():
		var st: Texture2D = fx.white_texture(BIG + int(_spark_draw[2]))
		if st != null:
			var ss := st.get_size()
			draw_texture(st, Vector2(float(_spark_draw[0]) - ss.x * 0.5,
				float(_spark_draw[1]) - floorf(ss.y * 176.0 / 256.0)))
	if _done:
		return
	for ring in _trails:
		var age := int(ring["age"])
		if age >= DiscoveryBurst.TRAILS:
			continue
		var tex: Texture2D = _silhouette(DiscoveryBurst.TRAIL_BASE + age)
		if tex == null:
			continue
		var sz := tex.get_size()
		var mod := Color(1, 1, 1, DiscoveryBurst.TRAIL_ALPHA)
		for pt in ring["pts"]:
			draw_texture(tex, Vector2(float(pt[0]) - sz.x * 0.5,
				float(pt[1]) - sz.y * 0.5), mod)
	for p in _p:
		var sid := int(p["sprite"])
		if sid == 0:
			continue
		_blit(sid + int(p["frame"]), int(p["x"]), int(p["y"]), int(p.get("tint", tint)))
		p["frame"] = (int(p["frame"]) + 1) % FRAMES


# x - w/2, y - h*0xb0/0x100 — the anchor of every blit in the block (§E.3).
func _blit(id: int, x: int, y: int, tint_shift := 999) -> void:
	var t: Texture2D = fx.tint_texture(id, tint if tint_shift == 999 else tint_shift)
	if t == null:
		return
	var s2 := t.get_size()
	draw_texture(t, Vector2(float(x) - s2.x * 0.5, float(y) - floorf(s2.y * 176.0 / 256.0)))


static var _sil := {}


func _silhouette(id: int) -> Texture2D:
	if _sil.has(id):
		return _sil[id]
	var b = DiscoveryBurst.new()
	b.fx = fx
	var t: Texture2D = b._silhouette(id)
	b.free()
	_sil[id] = t
	return t
