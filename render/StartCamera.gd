extends RefCounted
#
# THE LEVEL-START CAMERA SEQUENCE — FUN_0041ba00(1) arms it, FUN_0041bae0 steps
# it once per DRAWN frame (frame loop 0x4a4b74). DECODED 2026-10-23 from
# D3DPopTB.exe; the write-up is docs/engine/decodes/start_camera.md.
#
# What the player sees: the level opens on the planet overview at full zoom-out,
# north up, with the focus 16 cells EAST of the start view; four frames later the
# globe spins back to the start focus over n frames, zooming in over the second
# half until it is a flat map; the game cuts to the 3D OVERHEAD view and eases
# down to the play view over n frames while the bearing turns from north to the
# start bearing. Input is locked (reason 8) until frame 20.
#
#   n = clamp(even(3 * fps / 4), 8, 32)          0x417470 (the view-ease count)
#
# This file is the pure arithmetic, frame by frame, in the engine's own units:
# focus in world units (512 per cell, 16-bit words), bearing 0..0x7ff, zoom
# 0..0x100. Main.gd drives it on DrawClock's iteration clock and applies the
# result to the camera and the overview. Held to the exe by
# gamedata/oracle/start_cam_spin.json and start_cam_timeline.json
# (tests/test_start_camera.gd).

const SPIN_SHIFT := 0x2000        # phase 0: player+0x24 += 0x2000 (16 cells east)
const PHASE1_FRAMES := 4          # 0x41bb45: timer 4
const PHASE2_FRAMES := 16         # 0x41bd69: timer 0x10
const ZOOM_MIN_FRAMES := 6        # 0x41d304: [0x5fe428] >= 6
const ZOOM_FULL := 0x100          # [0x5fe404] = 0x100 on the zoom-in
const OVERVIEW_STATE_IN := 11     # [0x89ce36] = 11: 0x418890's "enter the overview"
const PENDING_BACK := 14          # [0x5fe430] = 14: the view change after a zoom-in

# --- Pure pieces (static so the oracle test calls the real code) -------------

# 0x417470: [0x89d172] = clamp(even(3 * fps / 4), 8, 32), as the engine's
# byte arithmetic does it (`sar 2` of a non-negative, `and al, 0xfe`, SIGNED
# byte compares).
# WHICH OPENING a level gets — DECODED 2026-11-17 (start_camera.md §9).
# Every level-start path calls one of two thin wrappers, 0x42c6d0 (campaign,
# load) or 0x42c730 (front end, tutorial), and each arms the sequence below
# (0x41ba00(1)) only when its skip byte is 0 (0x42c71a / 0x42c777). The campaign
# passes `[0x89c666] & 2` (slot 99, the planet select) — 0 on every playable
# level. The TUTORIAL never comes through there: its own start 0x4b1e10 (the
# title menu's Tutorial 0x4c5a40, and the restart path 0x45845b when the level
# is 0x4f) calls 0x42c730 with skip = 1 (0x4b1ee9) and then FUN_0041d4b0(1)
# (0x4b1ef5) — the INSTANT overview toggle. So the tutorial opens on the planet,
# north up, on the player's own focus (the header's start view hdr[612..615]
# is applied only by 0x41ba00, so it is never read), with no spin, no input
# lock and no "Flyby mode" caption, and it stays there until the player leaves.
const OPEN_DESCENT := 0           # 0x41ba00(1): this file's sequence
const OPEN_OVERVIEW := 1          # 0x41d4b0(1): the planet, held for the player
const TUTORIAL_LEVEL := 0x4f      # 0x45845b's `cmp word [0x89c6dd], 0x4f`; levl2079


static func level_open(level_no: int) -> int:
	return OPEN_OVERVIEW if level_no == TUTORIAL_LEVEL else OPEN_DESCENT


# The pause menu's RESTART, FUN_004583e0 (start_camera.md §10). Level 0x4f goes
# back through the tutorial start 0x4b1e10 (the held overview again); any other
# level is rebuilt in place and arms NOTHING: command 12 IMMEDIATE to view
# record 0 (0x479f00(0xc, 0, 1)), the build's setup 0x42bfa0 zeroing the view
# mode [0x89c6c1] (3D) and [0x89c6ec], and 0x419790 putting the focus on the
# shaman at bearing 0x100. So the play view at once: no globe, no spin, and no
# header start view (only 0x41ba00 reads hdr[612..615]).
const OPEN_PLAY := 2              # 0x4583e0's in-place rebuild: the play view


static func restart_open(level_no: int) -> int:
	return OPEN_OVERVIEW if level_no == TUTORIAL_LEVEL else OPEN_PLAY


static func ease_frames(fps: int) -> int:
	var v := (3 * fps) >> 2
	if 3 * fps < 0:
		v = -((-3 * fps) >> 2)          # cdq / and 3 / add / sar 2: truncate
	v &= 0xfe
	if v >= 0x80:
		v -= 0x100
	if v < 8:
		v = 8
	if v > 0x20:
		v = 0x20
	return v


static func _tdiv(a: int, b: int) -> int:          # idiv: truncate toward zero
	if b == 0:
		return 0
	var q := absi(a) / absi(b)
	return q if (a >= 0) == (b > 0) else -q


static func _wrap_byte_delta(d: int) -> int:        # 0x41d369..0x41d38d
	if d > 0x80:
		d -= 0x100
	if d < -0x80:
		d += 0x100
	return d


# FUN_0041d2e0(tx, ty): the overview SPIN set-up. `fx`/`fy` are the local
# player's focus words (+0x24/+0x26); `tx`/`ty` the target as half-cell BYTES
# (`(pos >> 8) & 0xfe`); `n` is [0x89d172] (0x417470 has just refreshed it).
# Returns {sx, sy}: the per-frame focus step in world units ([0x5fe418/41c]),
# `count`: frames to spin ([0x5fe434] = n), `zoom_frames`: [0x5fe428].
static func spin_setup(fx: int, fy: int, tx: int, ty: int, n: int) -> Dictionary:
	var cx := ((fx & 0xffff) >> 8) & 0xfe
	var cy := ((fy & 0xffff) >> 8) & 0xfe
	var dx := _wrap_byte_delta(cx - (tx & 0xff))
	var dy := _wrap_byte_delta(cy - (ty & 0xff))
	var zf := _tdiv(4 * n, 8)
	if zf < ZOOM_MIN_FRAMES:
		zf = ZOOM_MIN_FRAMES
	return {"sx": _tdiv(-(dx << 8), n), "sy": _tdiv(-(dy << 8), n),
		"count": n, "zoom_frames": zf}


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# 0x4e9b70 / 0x4e9ba0 (signed words, NOT masked): the short-way difference
# |b - a| and the sign of the turn from a to b. A half turn is +1 when
# b - a = +0x400 and -1 when it is -0x400.
static func turn_abs(b: int, a: int) -> int:
	var d := absi(_s16(b) - _s16(a))
	return 0x800 - d if d > 0x400 else d


static func turn_sign(b: int, a: int) -> int:
	var d := _s16(b) - _s16(a)
	if d == 0:
		return 0
	if absi(d) > 0x400:
		d = d + 0x800 if d < 0 else d - 0x800
	return 1 if d >= 0 else -1


# 0x418ac6..0x418af4 / 0x418c6a..0x418c96: the bearing ease step, a SIGNED WORD
# `(sign * |diff|) idiv n`.
static func bearing_step(from_b: int, to_b: int, n: int) -> int:
	var prod := turn_sign(to_b, from_b) * turn_abs(to_b, from_b)
	return _tdiv(prod, n)


# The zoom-in, 0x41cf68..0x41d05b inline in the overview's draw (the same
# instructions as 0x41d450 + 0x41d680): step = ((0x100 - start) << 8) idiv F,
# then zoom = start + (i * step) / 256 (cdq / and 0xff / sar 8: truncating) for
# i = 0, 1, ... F, and on the frame i reaches F + 1 the zoom snaps to 0x100.
static func zoom_step(start: int, frames: int) -> int:
	return _tdiv((ZOOM_FULL - start) << 8, frames)


static func zoom_at(start: int, step: int, i: int) -> int:
	return start + _tdiv(i * step, 256)


# The zoom-OUT, 0x41d410 (armed by state 12 of 0x418950): start 0x100, target
# 0, step = -0x10000 idiv F (0xffff0000 cdq / idiv); the same per-frame rule,
# snapping to 0 on the frame i reaches F + 1. Held to ov_d3d_zoom_out.json.
static func zoom_out_values(frames: int) -> Array:
	var out: Array = []
	var st := _tdiv(-0x10000, frames)
	var i := 0
	while true:
		var z := zoom_at(ZOOM_FULL, st, i)
		i += 1
		if frames - i == -1:
			out.append(0)
			break
		out.append(z)
		if i > 1000:
			break
	return out


# Every zoom value 0x41d680 writes, frame by frame, the last being 0x100.
static func zoom_in_values(start: int, frames: int) -> Array:
	var out: Array = []
	var st := zoom_step(start, frames)
	var i := 0
	while true:
		var z := zoom_at(start, st, i)
		i += 1
		if frames - i == -1:
			out.append(ZOOM_FULL)
			break
		out.append(z)
		if i > 1000:
			break
	return out


# FUN_00417b70, one frame: [bearing, left]. `dec left; step ? (left ? add :
# snap to target) : left = 0`.
static func bearing_tick(b: int, left: int, step_v: int, tgt: int) -> Array:
	left -= 1
	if step_v != 0:
		if left != 0:
			b = (b + step_v) & 0x7ff
		else:
			b = tgt
	else:
		left = 0
	return [b, left]


# State 14 then 0x417b70 to the end: the bearing after every frame.
static func bearing_ease_values(cur: int, tgt: int, n: int) -> Array:
	var out: Array = []
	var st := bearing_step(cur, tgt, n)
	var left := n
	var b := cur
	while left != 0:
		var r := bearing_tick(b, left, st, tgt)
		b = r[0]
		left = r[1]
		out.append(b)
	return out


# --- The machine --------------------------------------------------------------

var active := false
var frame := 0                 # drawn frames since phase 0
var phase := 0                 # [0x89bbf8] (mode [0x89bbf7] = 1 while 1..2)
var timer := 0                 # [0x89bbfb]
var locked := false            # input lock reason 8 (0x4af0a0 / 0x4af1c0)
var target := Vector2i.ZERO    # [0x89bbf3/f5], world units
var saved_bearing := 0         # [0x5fe42c] (0x41cdc0 at state 11)
var bearing := 0               # player+0x32
var saved_view := 1            # [0x89c6eb]: the view to come back to (OUR ladder index)
# The overview (0x89c6c1 == 2) and its globe object 0x5fe2f0.
var overview := false
var globe := Vector2i.ZERO     # [0x5fe2f0 + 0x18/+0x1c], dwords; the focus follows (0x41ecc0)
var zoom := 0                  # [0x59bc0c] 0..0x100
var spin_count := 0            # [0x5fe434]
var spin_n := 0                # [0x89d172] as 0x41cf4b reads it
var spin_step := Vector2i.ZERO # [0x5fe418/41c]
var zoom_frames := ZOOM_MIN_FRAMES   # [0x5fe428]
var _z_active := false         # [0x5fe420]
var _z_start := 0              # [0x5fe410]
var _z_step := 0               # [0x5fe414]
var _z_i := 0                  # [0x5fe424]
var _exit_after_draw := false
var zoom_target := 0           # [0x5fe404]; 0x100 = flattening (callback 0x41d260)
var _z_pending := PENDING_BACK # [0x5fe430]: 0 = no view change at the end
var ease_to_overhead := false  # which way the current view ease runs (state 11 vs 14)
var spin_moved := false        # the spin stepped the globe this frame
# The view-change state machine 0x418950 ([0x89ce36] 14 -> 15 -> 16 -> 0), the
# view ease 0x417510 ([0x89ce34]) and the bearing ease 0x417b70 ([0x89ce35]).
var ce36 := 0
var ease_left := 0             # [0x89ce34]
var ease_n := 0
var ease_t := 1.0              # 0..1 along the overhead -> saved-view ease
var bearing_left := 0          # [0x89ce35]
var bearing_step_v := 0        # [0x89c6c9]
var bearing_target := 0        # [0x89c6c7]
var events: Array = []         # [frame, name] for the log


# Phase 0, synchronous inside FUN_0041ba00 (0x41bb30..0x41bd41). `focus` is the
# local player's focus words, `tgt` the target words (header start camera or the
# focus itself), `start_bearing` the player's bearing after the header store,
# `n` the ease count. Everything state 11 eases (view -> overhead, bearing ->
# north) and the zoom-out run to completion in the drain loops (0x41bc61,
# 0x41bd05) before any frame is drawn, so only their END state is visible.
func start(focus: Vector2i, tgt: Vector2i, start_bearing: int, view_now: int, n: int) -> void:
	active = true
	frame = 0
	phase = 1
	timer = PHASE1_FRAMES
	target = Vector2i(tgt.x & 0xffff, tgt.y & 0xffff)
	saved_bearing = start_bearing & 0x7ff
	saved_view = view_now
	# State 11's bearing ease to north, run dry: `dec; step ? (left ? add : snap) : stop`.
	# A turn smaller than n has a ZERO step, and then the bearing is never touched.
	bearing = saved_bearing
	if bearing_step(bearing, 0, n) != 0:
		bearing = 0
	globe = Vector2i((focus.x + SPIN_SHIFT) & 0xffff, focus.y & 0xffff)
	overview = true            # state 12: 0x47a930(2), zoom-out 0x41d410 drained to 0
	zoom = 0
	zoom_target = 0
	locked = true              # 0x4af0a0(8) at 0x41bd1f
	ce36 = 0
	ease_left = 0
	ease_t = 1.0
	bearing_left = 0
	spin_count = 0
	_z_active = false
	_exit_after_draw = false
	events = [[0, "phase0"]]


func done() -> bool:
	return not active


# --- The in-game toggles (docs/engine/decodes/overview_d3d.md) -----------------

# FUN_00418890 from the 3D view: [0x89ce36] = 11. Nothing else happens until
# the next 0x418950 pass (step). `view_now` is OUR ladder index of the view to
# come back to, `bearing_now` the player's +0x32.
func begin_enter(focus: Vector2i, bearing_now: int, view_now: int) -> void:
	active = true
	frame = 0
	phase = 0
	locked = false
	globe = Vector2i(focus.x & 0xffff, focus.y & 0xffff)
	bearing = bearing_now & 0x7ff
	saved_view = view_now
	overview = false
	zoom = ZOOM_FULL
	zoom_target = ZOOM_FULL
	ce36 = OVERVIEW_STATE_IN
	ease_left = 0
	bearing_left = 0
	spin_count = 0
	_z_active = false
	_exit_after_draw = false
	events = [[0, "toggle in"]]


# An overview that is already up with no transition running (opened by the
# instant toggle 0x41d4b0(1), or a zoom-out that has finished): what that
# routine leaves — view 4, bearing 0, the saved view and bearing.
func adopt_overview(focus: Vector2i, view_back: int, bearing_back: int, bearing_now := 0) -> void:
	active = true
	frame = 0
	phase = 0
	locked = false
	globe = focus
	overview = true
	zoom = 0
	zoom_target = 0
	saved_view = view_back
	saved_bearing = bearing_back & 0x7ff
	bearing = bearing_now & 0x7ff
	ce36 = 0
	ease_left = 0
	bearing_left = 0
	spin_count = 0
	_z_active = false
	_exit_after_draw = false
	events = [[0, "adopt"]]


# FUN_0041d450(_, 14): flatten and go back to 3D. Refused while a zoom runs
# ([0x5fe420]); the caller has already called 0x41fb10 (drag stop).
func begin_leave() -> bool:
	if _z_active or not overview:
		return false
	_z_pending = PENDING_BACK
	_z_start = zoom
	zoom_target = ZOOM_FULL
	_z_i = 0
	_z_step = zoom_step(zoom, zoom_frames)
	_z_active = true
	events.append([frame, "zoom-in from %d over %d" % [zoom, zoom_frames]])
	return true


# FUN_0041d2e0(tx, ty) from the overview's right click (0x41ceca): spin to the
# target bytes over n frames; halfway, the zoom-in to 3D starts (0x41cf57).
func begin_jump(tx: int, ty: int, n: int) -> void:
	var sp := spin_setup(globe.x, globe.y, tx, ty, n)
	spin_step = Vector2i(int(sp["sx"]), int(sp["sy"]))
	spin_count = int(sp["count"])
	spin_n = n
	zoom_frames = int(sp["zoom_frames"])
	events.append([frame, "jump n=%d step=(%d,%d)" % [n, spin_step.x, spin_step.y]])


# The callback the globe holds this frame (0x41d18d): 0x41d260 (18 px a cell)
# while the zoom target is 0x100, else 0x41d1e0 (21).
func flat_px() -> int:
	return 18 if zoom_target == ZOOM_FULL else 21


# One drawn frame, in the frame loop's order: 0x41bae0, 0x418950, 0x417510,
# 0x417b70, then the overview's draw 0x41cee0. `n_now` is the live
# clamp(even(3 fps / 4), 8, 32).
func step(n_now: int) -> void:
	if not active:
		return
	frame += 1
	if _exit_after_draw:
		_exit_after_draw = false
		overview = false
	# FUN_0041bae0, mode 1.
	if phase == 1:
		timer -= 1
		if timer <= 0:
			phase = 2
			timer = PHASE2_FRAMES
			locked = true                  # 0x4af0a0(8); 0x479f00(10) = unpause
			var s := spin_setup(globe.x, globe.y, (target.x >> 8) & 0xfe,
				(target.y >> 8) & 0xfe, n_now)
			spin_step = Vector2i(int(s["sx"]), int(s["sy"]))
			spin_count = int(s["count"])
			spin_n = n_now
			zoom_frames = int(s["zoom_frames"])
			events.append([frame, "spin n=%d step=(%d,%d) zoom_frames=%d"
				% [n_now, spin_step.x, spin_step.y, zoom_frames]])
	elif phase == 2:
		timer -= 1
		if timer <= 0:
			phase = 0
			locked = false                 # 0x4af1c0(8); mode [0x89bbf7] = 0
			events.append([frame, "unlock"])
	# FUN_00418950: state 11 (toggle in) -> 12 -> 0.
	if ce36 == OVERVIEW_STATE_IN:
		# 0x41896e: save the view, set view 4 (OVERHEAD) and ease to it over n;
		# save the bearing (0x41cdc0) and ease it to 0 (north) over n.
		ease_left = n_now
		ease_n = n_now
		ease_t = 0.0
		ease_to_overhead = true
		saved_bearing = bearing
		bearing_left = n_now
		bearing_target = 0
		bearing_step_v = bearing_step(bearing, 0, n_now)
		ce36 = 12
		events.append([frame, "ease to overhead n=%d bearing %d->0 step %d"
			% [n_now, bearing, bearing_step_v]])
	elif ce36 == 12:
		# 0x418aff: on the pass that sees the ease at 1 (before 0x417510 snaps
		# it), enter the overview and start the zoom-OUT 0x41d410.
		if ease_left == 1:
			overview = true
			_z_active = true
			_z_i = 0
			_z_start = ZOOM_FULL
			zoom = ZOOM_FULL
			zoom_target = 0
			_z_pending = 0
			_z_step = _tdiv(-0x10000, zoom_frames)
			ce36 = 0
			events.append([frame, "enter overview, zoom-out over %d" % zoom_frames])
	# FUN_00418950: state 14 (leave the overview) -> 15 -> 16 -> 0.
	elif ce36 == 14:
		ease_left = n_now
		ease_n = n_now
		ease_t = 0.0
		bearing_left = n_now
		bearing_target = saved_bearing
		bearing_step_v = bearing_step(bearing, saved_bearing, n_now)
		ce36 = 15
		ease_to_overhead = false
		events.append([frame, "ease n=%d bearing %d->%d step %d"
			% [n_now, bearing, saved_bearing, bearing_step_v]])
	elif ce36 == 15:
		if ease_left == 0:
			ce36 = 16
	elif ce36 == 16:
		ce36 = 0
	# FUN_00417510: (target - cur) / (left - 1) per frame, a snap at left == 1.
	if ease_left != 0:
		if ease_left > 1 and ease_n > 1:
			ease_t = float(ease_n - ease_left + 1) / float(ease_n - 1)
		else:
			ease_t = 1.0
		ease_left -= 1
	# FUN_00417b70.
	if bearing_left != 0:
		var bt := bearing_tick(bearing, bearing_left, bearing_step_v, bearing_target)
		bearing = bt[0]
		bearing_left = bt[1]
	# FUN_0041cee0, the overview's draw (only while [0x89c6c1] == 2).
	spin_moved = false
	if overview:
		if spin_count != 0:
			spin_count -= 1
			globe += spin_step
			spin_moved = true
			@warning_ignore("integer_division")
			if spin_count == spin_n / 2 and not _z_active:
				_z_active = true
				_z_i = 0
				_z_start = zoom
				zoom_target = ZOOM_FULL
				_z_pending = PENDING_BACK
				_z_step = zoom_step(zoom, zoom_frames)
				events.append([frame, "zoom-in from %d over %d" % [zoom, zoom_frames]])
		if _z_active:
			zoom = zoom_at(_z_start, _z_step, _z_i)
			_z_i += 1
			if zoom_frames - _z_i == -1:
				_z_active = false
				zoom = zoom_target
				if _z_pending != 0:
					_exit_after_draw = true    # 0x47a930(0) after this frame's globe
					ce36 = _z_pending
					_z_pending = 0
					events.append([frame, "exit overview"])
				else:
					events.append([frame, "zoom-out done"])
	if phase == 0 and ce36 == 0 and ease_left == 0 and bearing_left == 0 \
			and not overview and not _exit_after_draw and spin_count == 0:
		active = false
		events.append([frame, "done"])


# Run a whole sequence to completion, for tests and the doc's frame table.
static func timeline(focus: Vector2i, tgt: Vector2i, start_bearing: int, n: int) -> Array:
	var m = load("res://render/StartCamera.gd").new()
	m.start(focus, tgt, start_bearing, 1, n)
	var rows: Array = []
	var guard := 0
	while m.active and guard < 400:
		m.step(n)
		rows.append([m.frame, m.overview, m.zoom, m.globe.x & 0xffff,
			m.globe.y & 0xffff, m.bearing, m.ease_t, m.locked])
		guard += 1
	return rows
