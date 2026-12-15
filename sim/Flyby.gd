extends RefCounted
#
# The level FLYBY — the scripted camera. docs/engine/decodes/flyby.md is the
# decode; section numbers below point into it. Pure state and arithmetic, no
# nodes: Main owns one, steps frame() on the engine's own 41 ms flyby clock,
# and turns the camera words it holds into a focus cell / bearing / zoom.
#
# A flyby is a list of up to 32 timed EVENTS (the AI script's FLYBY_SET_EVENT_*)
# that each start one of six CHANNELS — position, bearing, zoom, look-at,
# tooltip, message. A channel moves its camera word along a planned velocity
# profile (accelerate, cruise, decelerate) for its duration. The camera is the
# engine's record: x/y in 512ths of a cell (u16, wrapping), bearing 0..0x7ff,
# zoom +-0x4000.
#
# The arithmetic is held to gamedata/oracle/flyby_plan.json (the planner) and
# flyby_run.json (every shipped FLYBY block, frame for frame) by
# test_flyby_oracle. The engine's floats are SINGLES in memory and wider in
# between (53-bit under the CRT's 0x27f), which is exactly GDScript's double
# with a round-trip through a PackedFloat32Array wherever the exe stores:
# every f32() below marks one such store.

# Event / channel types (record +0x10.., handler table 0x59cd40).
const T_NONE := 0
const T_POS := 1
const T_ANGLE := 2
const T_ZOOM := 3
const T_INT_POINT := 4
const T_TOOLTIP := 5
const T_MESSAGE := 6

# Record flags (+0x05).
const F_RUNNING := 0x01
const F_END_TARGET := 0x04        # set, never read
const F_LAST_STARTED := 0x08      # no more events to dispatch
const F_INTERRUPT := 0x10         # SPACE may cancel
const F_END_PHASE := 0x40         # hand-back armed
const F_HANDED := 0x80            # keys handed back

const MAX_EVENTS := 32
const ZOOM_LIMIT := 0x4000
const HANDBACK_D2 := 0x91         # FUN_00450590 < 0x91: within 6 cells
const PAUSE_REASON := 0x40
const ALLOW_ON := 1022            # the script tokens ON / OFF (1023)

# [0x59cd3c]: the frame-rate average the calibration reads. STATIC in the exe,
# initial 16, never reset — it survives CREATE_NEW and level changes (section 4).
static var avg_fps := 16
static var _scr := PackedFloat32Array([0.0])

# --- the record --------------------------------------------------------------
var events: Array = []            # {type, sub, value, start, dur}, sorted by start
var next := 0                     # +0x00
var calib := 0                    # +0x02 countdown (6 at START)
var scale := 0                    # +0x03, 8..24
var mask := 0                     # +0x04, bit 1 << type
var flags := 0                    # +0x05
var end_pos := 0                  # +0x08 map word
var end_angle := 0                # +0x0a
var end_zoom := 0                 # +0x0c raw script value
var elapsed := 0                  # +0x0e
var chan_t := PackedInt32Array([0, 0, 0, 0, 0, 0, 0])
var chan_d := PackedInt32Array([0, 0, 0, 0, 0, 0, 0])
# Axis states {accel, slope, vmax, v, v0} and times {t1, t2}: PACKED SINGLES, so
# writing one IS the engine's float store.
var ax := {}                      # "x","y","a","z","l" -> PackedFloat32Array(5)
var tm := {}                      # ... -> PackedFloat32Array(2)
var look_target := 0              # +0x19c
var last_pos := 0                 # [0x96aa96]: the hand-back's reference
var look_speed := 0.0             # INT_POINT's second half (flyby_look oracle)
var look_gain := 0.0

# The local player's camera words (+0x24 / +0x26 / +0x32 / +0x34).
var cam_x := 0
var cam_y := 0
var cam_b := 0
var cam_z := 0

# Side effects for the caller, drained by take_effects(): ["pause_on"],
# ["pause_off", 0x40], ["tooltip", kind, pos_word, dur], ["message", value],
# ["view0"], ["cancelled"], ["leave_overview"], ["busy_on"], ["busy_off"].
var effects: Array = []


func _init() -> void:
	clear()


# The all-zero record (level load, 0x448ea0): flags 0, so no interrupt until the
# script's own ALLOW_INTERRUPT ON.
func clear() -> void:
	events = []
	next = 0
	calib = 0
	scale = 0
	mask = 0
	flags = 0
	end_pos = 0
	end_angle = 0
	end_zoom = 0
	elapsed = 0
	chan_t = PackedInt32Array([0, 0, 0, 0, 0, 0, 0])
	chan_d = PackedInt32Array([0, 0, 0, 0, 0, 0, 0])
	ax = {}
	tm = {}
	for k in ["x", "y", "a", "z", "l"]:
		ax[k] = PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0])
		tm[k] = PackedFloat32Array([0.0, 0.0])
	look_target = 0
	last_pos = 0
	look_speed = 0.0
	look_gain = 0.0


# --- small helpers -------------------------------------------------------------
static func f32(x: float) -> float:
	_scr[0] = x
	return _scr[0]


static func s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


static func s8(v: int) -> int:
	v &= 0xff
	return v - 0x100 if v >= 0x80 else v


func is_running() -> bool:
	return (flags & F_RUNNING) != 0


# Input is ESC + SPACE only while pause reason 0x40 holds: from START until the
# hand-back (section 8).
func input_locked() -> bool:
	return is_running() and (flags & F_HANDED) == 0


# After the hand-back and before the end: the zoom keys, overview toggle and
# view presets are refused (flags & 1, section 8).
func camera_keys_refused() -> bool:
	return is_running()


# The drawn region while the flyby's zoom is applied — FUN_0041c700(z, 0x4000),
# DECODED 2026-10-24 (decodes/flyby.md §6.3). For z != 0 the live view's radius
# +0x04 is set to 0x32 (`mov ebp, 0x32` / `mov [0x88f008], ebp`, 0x41c773) and
# replaced by the target record's only when z == +-0x4000 (0x41c782..0x41c78d);
# its shape byte +0x54 is cleared (`mov [0x88f058], 0`, 0x41c832), i.e. a
# CIRCLE, and FUN_0046e450 applies the radius. z == 0 copies record 0 whole
# (0x41c857..0x41c885), shape included. Returns the circle as our region
# ({"quad": false, "r": half the VCONFIG radius, the ladder's own scale}), or
# {} for "record 0 as it is".
static func zoom_region(z: int, target_radius: int) -> Dictionary:
	if z == 0:
		return {}
	var rad := 0x32
	if z == 0x4000 or z == -0x4000:
		rad = target_radius
	return {"quad": false, "r": float(rad) * 0.5}


func take_effects() -> Array:
	var e := effects
	effects = []
	return e


# --- setters (section 2) --------------------------------------------------------
func create() -> void:
	clear()
	flags = F_INTERRUPT


# FUN_00449240: refused while running or full; inserted BEFORE the first stored
# event whose start is greater, so equal starts keep script order.
func add(type: int, value: int, start: int, dur: int, sub := 0) -> bool:
	if is_running() or events.size() >= MAX_EVENTS:
		return false
	var e := {"type": type, "sub": sub & 0xff, "value": value & 0xffff,
		"start": s16(start), "dur": s16(dur)}
	var at := events.size()
	for i in range(events.size()):
		if int(events[i]["start"]) > int(e["start"]):
			at = i
			break
	events.insert(at, e)
	return true


func end_target(pos: int, angle: int, zoom: int) -> void:
	end_pos = pos & 0xffff
	end_angle = angle & 0xffff
	end_zoom = zoom & 0xffff
	flags |= F_END_TARGET


func allow_interrupt(on: bool) -> void:
	if on:
		flags |= F_INTERRUPT
	else:
		flags &= ~F_INTERRUPT


# One FLYBY_* script command by its token (1205..1215) and its evaluated
# operands. Operand maps are section 2's: positions are the script's map bytes
# (x | y << 8), ZOOM is a PERCENT through (z << 8) / -100 (C division, truncating
# toward zero, which is GDScript's), TOOLTIP's kind maps 0 -> 1, 1 -> 2.
func script_command(token: int, a: Array) -> void:
	match token:
		1205:
			create()
		1206:
			start()
		1207:
			stop()
		1208:
			allow_interrupt(int(a[0]) == 1 or int(a[0]) == ALLOW_ON)
		1209:
			add(T_POS, (int(a[0]) & 0xff) | ((int(a[1]) & 0xff) << 8), int(a[2]), int(a[3]))
		1210:
			add(T_ANGLE, int(a[0]), int(a[1]), int(a[2]))
		1211:
			add(T_ZOOM, (int(a[0]) << 8) / -100, int(a[1]), int(a[2]))
		1212:
			add(T_INT_POINT, (int(a[0]) & 0xff) | ((int(a[1]) & 0xff) << 8), int(a[2]), int(a[3]))
		1213:
			var kind := int(a[2])
			add(T_TOOLTIP, (int(a[0]) & 0xff) | ((int(a[1]) & 0xff) << 8), int(a[3]),
				int(a[4]), 1 if kind == 0 else (2 if kind == 1 else kind))
		1214:
			end_target((int(a[0]) & 0xff) | ((int(a[1]) & 0xff) << 8), int(a[2]), int(a[3]))
		1215:
			add(T_MESSAGE, int(a[0]), int(a[1]), 1)


# --- START (section 5) ------------------------------------------------------------
func start() -> void:
	next = 0
	calib = 6
	flags = (flags & 0x3f) | F_RUNNING
	effects.append(["busy_on"])
	effects.append(["pause_on", PAUSE_REASON])
	effects.append(["leave_overview"])


# --- the planner, FUN_0044a070 (section 6.1) -----------------------------------
# `S` = {accel, slope, vmax, v, v0}, `T` = {t1, t2}, both packed singles. S[3] on
# entry is the axis's CURRENT velocity.
@warning_ignore("integer_division")
static func plan(delta: int, dur: int, S: PackedFloat32Array, T: PackedFloat32Array) -> void:
	if dur < 1:
		dur = 1                          # the exe would trap on the divide; no shipped event gets here
	var v: float = S[3]
	var fd := f32(float(dur))
	var ramp := f32(float(dur) * 64.0 / 256.0)
	if ramp < 1.0:
		ramp = 1.0
	var a := f32(float(delta / dur) / ramp)
	if a == 0.0:
		a = 1.0                          # +1 even for delta < 0
	var stop := f32(v * v / (2.0 * a))
	var d := float(delta)
	var short := (delta > 0 and d < stop) or (delta < 0 and d > stop)
	if short:                            # already moving too fast: constant speed
		v = f32(f32(d) / fd)
		var sl := f32(v / fd)
		S[3] = v
		S[1] = 1.0 if sl == 0.0 else sl
		S[0] = 0.0
		S[2] = 0.0
		T[0] = 0.0
		T[1] = 0.0
	else:
		var t1x := ramp - v / a          # NOT rounded
		T[0] = t1x
		var t1: float = T[0]
		var x := ((fd - t1x) - ramp) + ramp
		var vx := (d + stop) / x         # NOT rounded
		S[2] = vx
		S[0] = (vx - v) / t1
		S[1] = float(S[2]) / ramp
		T[1] = fd - ramp
	S[4] = S[3]


# --- one velocity step (section 6.2) ---------------------------------------------
# Returns the velocity the word moves by; the caller adds it. `t` is the
# channel's elapsed frames, `dur` its D.
static func axis_velocity(S: PackedFloat32Array, T: PackedFloat32Array, t: int, dur: int) -> float:
	if S[0] != 0.0 or S[2] != 0.0:       # the engine tests bits & 0x7fffffff
		var v: float
		if float(t) < T[0]:
			v = S[0] * float(t) + S[4]
		elif T[1] <= float(t):
			v = float(dur - t) * S[1]
		else:
			v = S[2]
		var stored := f32(v)             # the branch's store...
		S[3] = stored + 0.5              # ...then v + 0.5, stored INTO v (the next plan's v)
	return S[3]


# --- channel starts ---------------------------------------------------------------
func _map_delta(target_byte: int, cam: int) -> int:
	var target := s16((((target_byte & 0xfe) + 1) << 8))
	var d := target - s16(cam)
	var ad := absi(d)
	if (ad & 0x8000) != 0:
		d = d - 0x10000 if d >= 1 else 0x10000 - ad
	return d


static func _bearing_delta(target: int, bearing: int, sub: int) -> int:
	var d := (target - bearing) & 0x7ff
	var diff := d if d <= 0x400 else 0x800 - d
	var sgn := 0 if d == 0 else (1 if d < 0x400 else -1)
	var delta := sgn * diff
	if sub != 0:
		# UNEXERCISED (the setter always writes sub 0): sub > 0 wants a delta >= 0,
		# else the turn is taken the long way round (section 6.2).
		if delta < 0:
			delta = 0x800 - diff
	return delta


func _start_pos(value: int, dur: int) -> void:
	last_pos = value & 0xffff
	var dx := _map_delta(value & 0xff, cam_x)
	var dy := _map_delta((value >> 8) & 0xff, cam_y)
	plan(dx, dur, ax["x"], tm["x"])
	plan(dy, dur, ax["y"], tm["y"])


func _start_angle(value: int, sub: int, dur: int) -> void:
	var S: PackedFloat32Array = ax["a"]
	S[3] = (ax["l"] as PackedFloat32Array)[3]         # replaced by the look-at velocity
	mask &= ~(1 << T_INT_POINT)                        # ...and that channel is cancelled
	plan(_bearing_delta(value, cam_b, sub), dur, S, tm["a"])


# Returns the shifted value (the engine shifts the EVENT's value in place).
func _start_zoom(value: int, dur: int) -> int:
	var shifted := s16(s16(value) << 6)
	plan(shifted - s16(cam_z), dur, ax["z"], tm["z"])
	return shifted


func _start_channel(e: Dictionary) -> void:
	var type := int(e["type"])
	var dur := chan_d[type]
	match type:
		T_POS:
			_start_pos(int(e["value"]), dur)
		T_ANGLE:
			_start_angle(int(e["value"]), int(e["sub"]), dur)
		T_ZOOM:
			e["value"] = _start_zoom(int(e["value"]), dur) & 0xffff
		T_INT_POINT:
			_start_look(int(e["value"]), dur)
		T_TOOLTIP:
			effects.append(["tooltip", int(e["sub"]), int(e["value"]), dur])
		T_MESSAGE:
			effects.append(["message", int(e["value"])])


# INT_POINT (look at a point): READ from the exe, not oracle-held — no script
# uses it. The turn is planned over HALF the channel's D: the start reads the
# channel's own D word `[0x969cf4]` (0x969ce2 + 4*type + 2, type 4) and halves
# it signed (`cdq ; sub eax, edx ; sar eax, 1`, 0x449d50..0x449d5d) before the
# planner 0x44a070, and the step's first half runs the velocity against that
# same D/2 (0x449d80..0x449e10). The second half re-aims at a capped speed.
@warning_ignore("integer_division")
func _start_look(value: int, dur: int) -> void:
	look_target = value & 0xffff
	look_speed = 0.0
	look_gain = 0.0
	# 0x449c48..0x449c53: the look velocity starts as the ANGLE channel's
	# (`[0x969d7e] = [0x969d42]`) and that channel is cancelled (mask & ~4) —
	# the mirror of _start_angle.
	var L: PackedFloat32Array = ax["l"]            # the dict's own array (a cast would copy)
	L[3] = (ax["a"] as PackedFloat32Array)[3]
	mask &= ~(1 << T_ANGLE)
	var dx := s16((((value & 0xff) & 0xfe) << 8) - cam_x)
	var dy := s16(((((value >> 8) & 0xff) & 0xfe) << 8) - cam_y)
	var tgt := _atan(dx, -dy) & 0x7ff
	plan(_bearing_delta(tgt, cam_b, 0), dur / 2, ax["l"], tm["l"])


static func _atan(x: int, y: int) -> int:
	return preload("res://sim/EnginePhysics.gd").atan_engine(x, y)


# --- the steps ----------------------------------------------------------------------
# Each returns done (D <= t, with t before the increment).
func _step(type: int) -> bool:
	var t := chan_t[type]
	var dur := chan_d[type]
	match type:
		T_POS:
			cam_x = int(float(s16(cam_x)) + axis_velocity(ax["x"], tm["x"], t, dur)) & 0xffff
			cam_y = int(float(s16(cam_y)) + axis_velocity(ax["y"], tm["y"], t, dur)) & 0xffff
		T_ANGLE:
			cam_b = int(float(cam_b) + axis_velocity(ax["a"], tm["a"], t, dur)) & 0x7ff
		T_ZOOM:
			var z := s16(int(float(s16(cam_z)) + axis_velocity(ax["z"], tm["z"], t, dur)))
			cam_z = clampi(z, -ZOOM_LIMIT, ZOOM_LIMIT)
		T_INT_POINT:
			_step_look(t, dur)
		T_TOOLTIP, T_MESSAGE:
			return true
	return dur <= t


# The step (0x449d80). First half (t < D/2): the planned turn, the bearing
# word += the velocity (fild / ftol, 0x449e4a..0x449e60). At t == D/2 the
# speed `S[2]` = |v| and the gain `S[0]` = |accel| (0x449e6a..0x449e80). After
# that every frame: aim at the target cell's CENTRE (`((b & 0xfe) + 1) << 8`,
# 0x449eba..0x449ed8 — the start used the corner), speed += gain capped at 256
# (f32, 0x449f74..0x449f99), step = the folded difference FUN_004e9b70 or
# trunc(speed) if that is smaller, times the sign FUN_004e9ba0, ADDED to the
# bearing word (0x449fde); the bearing is kept `& 0x7ff` like every channel's
# (held by the flyby_look fixture).
@warning_ignore("integer_division")
func _step_look(t: int, dur: int) -> void:
	var half := dur / 2
	if t < half:
		cam_b = int(float(cam_b) + axis_velocity(ax["l"], tm["l"], t, half)) & 0x7ff
		return
	var L: PackedFloat32Array = ax["l"]
	if t == half:
		look_speed = absf(L[3])
		look_gain = absf(L[0])
	var dx := s16(((((look_target & 0xff) & 0xfe) + 1) << 8) - cam_x)
	var dy := s16((((((look_target >> 8) & 0xff) & 0xfe) + 1) << 8) - cam_y)
	var tgt := _atan(dx, -dy) & 0x7ff
	look_speed = f32(look_speed + look_gain)
	if look_speed > 256.0:
		look_speed = 256.0
	var diff := bearing_fold(tgt, cam_b)
	var step := diff if float(diff) <= look_speed else int(look_speed)
	cam_b = (cam_b + step * bearing_sign(tgt, cam_b)) & 0x7ff


# FUN_004e9b70(a, b): |s16(a) - s16(b)|, folded past 0x400 to 0x800 minus it.
static func bearing_fold(a: int, b: int) -> int:
	var d := absi(s16(a) - s16(b))
	return 0x800 - d if d > 0x400 else d


# FUN_004e9ba0(a, b): 0 when equal, else the sign of s16(a) - s16(b) after
# a wrap by 0x800 when it exceeds 0x400 — so exactly +0x400 turns positive and
# -0x400 negative.
static func bearing_sign(a: int, b: int) -> int:
	var d := s16(a) - s16(b)
	if d == 0:
		return 0
	if absi(d) > 0x400:
		d += 0x800 if d < 0 else -0x800
	return 1 if d >= 0 else -1


# FUN_00450590: squared distance of two map words in half-cell bytes, wrapped.
static func map_dist2(a: int, b: int) -> int:
	var dx := s8((a & 0xff) - (b & 0xff))
	var dy := s8(((a >> 8) & 0xff) - ((b >> 8) & 0xff))
	return dx * dx + dy * dy


# --- the driver, FUN_00449320: once per flyby frame (section 4) --------------------
# `fps` is the frames-in-the-last-second figure the engine calibrates from; Main
# passes 24 (the cap the flyby sets on the loop).
@warning_ignore("integer_division")
func frame(fps: int) -> void:
	if not is_running():
		return
	if calib > 0:
		avg_fps = (avg_fps + fps) / 2
		calib -= 1
		if calib == 0:
			scale = clampi(s8(avg_fps), 8, 24)
			elapsed = 0
			for e in events:
				e["start"] = s16(scale * int(e["start"]) / 10)
				e["dur"] = s16(scale * int(e["dur"]) / 10)
			effects.append(["leave_overview"])
			cam_z = s16(cam_z << 6)
		return
	while (flags & F_LAST_STARTED) == 0 and next < events.size() \
			and int(events[next]["start"]) <= elapsed:
		var e: Dictionary = events[next]
		var type := int(e["type"])
		mask |= 1 << type
		chan_d[type] = int(e["dur"])
		chan_t[type] = 0
		_start_channel(e)
		next += 1
	if next >= events.size():                    # events[next].type == 0
		flags |= F_LAST_STARTED | F_END_PHASE
	for type in range(1, 7):
		if (mask & (1 << type)) != 0:
			var done := _step(type)
			chan_t[type] += 1
			if done:
				mask &= ~(1 << type)
	elapsed += 1
	if (flags & F_LAST_STARTED) != 0 and mask == 0:
		stop()
	if (flags & F_END_PHASE) != 0 and (flags & F_HANDED) == 0:
		var w := ((cam_x >> 8) & 0xfe) | (((cam_y >> 8) & 0xfe) << 8)
		if map_dist2(w, last_pos) < HANDBACK_D2:
			effects.append(["pause_off", PAUSE_REASON])
			flags |= F_HANDED


# The shared stop tail (section 7): FLYBY_STOP, the natural end and the camera
# movers' silent stop. The zoom is eased back to view 0.
func stop() -> void:
	flags &= ~F_RUNNING
	effects.append(["busy_off"])
	if cam_z != 0:
		cam_z = 0
		effects.append(["view0"])
	effects.append(["pause_off", PAUSE_REASON])


# FUN_00448fa0: the camera movers' stop — only if running, and silent.
func stop_if_running() -> void:
	if is_running():
		stop()


# SPACE (section 7.1).
@warning_ignore("integer_division")
func interrupt() -> void:
	if (flags & F_INTERRUPT) == 0 or not is_running():
		return
	if calib > 0:
		stop()
		return
	if (flags & F_END_PHASE) != 0:
		return                       # a second SPACE, or SPACE after the last event: nothing
	for k in ["x", "y", "z"]:
		var S: PackedFloat32Array = ax[k]      # the dict's own array (a cast would copy)
		S[3] = 0.0
	var dur := scale * 3 if scale < 11 else scale * 2
	for type in [T_POS, T_ANGLE, T_ZOOM]:
		chan_d[type] = dur
		chan_t[type] = 0
	mask = (1 << T_POS) | (1 << T_ANGLE) | (1 << T_ZOOM)
	_start_pos(end_pos, dur)
	_start_angle(end_angle, 0, dur)
	_start_zoom(end_zoom, dur)
	flags |= F_LAST_STARTED | F_END_PHASE
	effects.append(["cancelled"])


# --- Ascension's smooth flyby camera --------------------------------------------
# The flyby steps 24 times a second (the throttle, decoded) and Faithful shows
# exactly those steps. Ascension draws every frame and shows the camera at
# `t` (0..1, the fraction of the step interval elapsed) between the previous
# step's position and the latest. Pure arithmetic, wrap-aware (the world is a
# torus of `size` cells; bearings wrap at TAU).
static func interp_cell(a: float, b: float, t: float, size := 128.0) -> float:
	return a + wrapf(b - a, -size * 0.5, size * 0.5) * clampf(t, 0.0, 1.0)


static func interp_bearing(a: float, b: float, t: float) -> float:
	return a + wrapf(b - a, -PI, PI) * clampf(t, 0.0, 1.0)
