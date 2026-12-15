extends RefCounted
#
# A VOLCANO ROCK — scenery thing 5/13 — in engine units.
#
# Decoded 2026-10-20 from D3DPopTB.exe (docs/engine/spells.md "Volcano ROCKS")
# and held, create and every turn, by the `volcano_rock` oracle fixture
# (tools/oracle_cases.py case_volcano_rock, tests/run_tests.gd
# _oracle_volcano_rock_bad).
#
#   spawn    the Volcano's think 0x50e2a2..0x50e34b: one a turn at elapsed
#            105..130, two game-RNG draws, FUN_004e6a70 polar, z = the
#            volcano's own z
#   create   FUN_004a5ef0 case 0xd: FUN_004a67d0 (state 7, the speed roll,
#            cell-centre snap, FUN_004a80b0), the sub-cell offset, FUN_004e90e0
#   think    FUN_004a6480: state 7 FUN_004e7a80 (movement class 11, AIMED at
#            the origin) + the 22/32 speed decay, state 1 FUN_004a6f40 (rest
#            128 turns, then FUN_004a6e20 deletes), state 2 FUN_004a6fd0 (sink)
#
# THE ROCK HAS NO LAUNCH VELOCITY. Its record is zeroed, so it drops from the
# volcano's z and rolls downhill under the thrown branch's slope push (the
# 0x80000 "steep ground" bit); once the ground under it is flat (triangle
# relief <= 24) and it is slow it is AIMED each turn at the steer target
# (`+0x57/+0x59/+0x5b`), which nothing ever writes: (0, 0, 0), the map's ORIGIN
# CORNER in engine (file) coordinates. `target` carries it so the game can pass
# the recentred position. Its speed then decays by 22/32 a turn and below 3 it
# rests. No damage anywhere in the chain.
#
# The RNG is the GAME'S stream, passed as a Dictionary {"seed": int}.

const Flight = preload("res://sim/DebrisFlight.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const PopWorld = preload("res://sim/World.gd")

const SUBTYPE := 13

# thing[+0x2c]
const STATE_REST := 1
const STATE_SINK := 2
const STATE_FLY := 7

const SPEED_MIN := 0x80            # state 7's enter (0x4a63a8): (rand & 0x7f) + 0x80
const SPEED_MASK := 0x7f
const OFFSET_MASK := 0x1ff         # 0x4a6092 / 0x4a60c7
const DECAY_MUL := 22              # lea/add chain at 0x4a6560: 22x ...
const DECAY_BIAS := 0x1f           # ... cdq; and edx, 0x1f; add; sar 5
const STOP_SPEED := 2              # `cmp ax, 2 ; jg` at 0x4a6579
const REST_TURNS := 0x80           # `+0x7c = 0x80` (0x4a65a3)
const SINK_STEP := -64             # scenery row +0x0c
const SINK_DEPTH := -192           # scenery row +0x0e
const SPRITE_BASE := 346           # hfx 346..349, ScenerySprites.GRAPHIC[ROCK]

# The Volcano's spawn window: `ebp = 0x50 - life` is 25..50 on the think that
# makes a rock, ebp = elapsed - 80 (so elapsed 105..130, 26 rocks).
const SPAWN_FIRST := 25
const SPAWN_LAST := 50
const SPAWN_DIST_MIN := 0x600      # 3 cells
const SPAWN_DIST_MASK := 0x1ff     # (r & 0x1ff) * 2


static func rand(s: Dictionary) -> int:
	return Flight.rand(s)


# The volcano's block 0x50e2b4..0x50e336: dist then angle, then FUN_004e6a70.
# Returns {"dist", "angle", "x", "y"}.
static func spawn_point(s: Dictionary, vx: int, vy: int) -> Dictionary:
	var dist := (rand(s) & SPAWN_DIST_MASK) * 2 + SPAWN_DIST_MIN
	var angle := rand(s) & 0x7ff
	var p := Phys.move(vx, vy, angle, dist)
	return {"dist": dist, "angle": angle, "x": p.x, "y": p.y}


# Enter state 7 (0x4a63a8): the rock's speed.
static func _enter_fly(d: Dictionary, s: Dictionary) -> void:
	d["state"] = STATE_FLY
	d["speed"] = (rand(s) & SPEED_MASK) + SPEED_MIN


static func _sw(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# FUN_004e90e0: set the steep bit when the triangle under the point is rougher
# than the movement class allows; returns whether it did.
static func _steep(w, d: Dictionary) -> bool:
	if Phys.relief_at(w, int(d["x"]), int(d["y"])) > int((d["mc"] as Dictionary)["relief"]):
		d["phys"] = true
		return true
	return false


# FUN_004a80b0 (0x4a80b0..0x4a8217) for the bits a rock can carry: it runs
# only when `+0x0c & 0x200c` is set. `& 4` (`recheck`) is the ground re-check;
# `& 8` (the fire's kill bit) needs scenery row `+0x14 & 0x20`, which the rock's
# row lacks; `& 0x2000` (`pre`) is a KNOCK — the Blast's shockwave
# (Shockwave.knock_rock, 0x50b92c) — and its arm (0x4a819d) clears it, sets the
# physics bit 0x80000 and, unless locked, re-enters state 7 (a fresh speed
# roll). Then the land test.
static func _recheck(w, d: Dictionary, s: Dictionary) -> void:
	if not bool(d["recheck"]) and not bool(d.get("pre", false)):
		return
	if bool(d["recheck"]):
		d["recheck"] = false
		if _steep(w, d):
			_enter_fly(d, s)               # a second speed roll (0x4a80ff..0x4a8111)
		else:
			d["phys"] = false
			d["z"] = Phys.ground_at(w, int(d["x"]), int(d["y"]))
			d["air"] = false
	if bool(d.get("pre", false)):
		d["pre"] = false                   # 0x4a81a5: and eax, ~0x2000
		d["phys"] = true                   # 0x4a81ad: or eax, 0x80000
		_enter_fly(d, s)                   # 0x4a81c5: state 7 (speed roll 0x4a63a8)
	# 0x4a81d2: not airborne, off land -> state 2 (the sink), whatever the state.
	if not bool(d["air"]) and not w.land_at(int(d["x"]), int(d["y"])):
		_enter_sink(w, d)


static func _enter_sink(w, d: Dictionary) -> void:
	d["state"] = STATE_SINK
	d["z"] = Phys.ground_at(w, int(d["x"]), int(d["y"]))        # 0x4a6287
	d["air"] = false


static func _enter_rest(w, d: Dictionary) -> void:
	d["state"] = STATE_REST
	d["z"] = Phys.ground_at(w, int(d["x"]), int(d["y"]))        # 0x4a6240
	d["air"] = false


# FUN_004a5ef0 case 0xd at engine point (x, y, z). `target` is the steer point
# (+0x57/+0x59/+0x5b) in the same coordinates as the positions.
static func create(w, s: Dictionary, x: int, y: int, z: int,
		target := Vector3i.ZERO) -> Dictionary:
	var d := {"x": x & 0xffff, "y": y & 0xffff, "z": _sw(z), "vx": 0, "vy": 0,
		"vz": 0, "heading": 0, "climb": 0, "speed": 0, "state": 0,
		"held": false, "pre": false, "phys": false, "air": false,
		"recheck": false, "rest": 0, "mc": Flight.MC11, "aimed": true,
		"target": target, "gone": false, "pitch": 0, "roll": 0}
	# FUN_004a67d0: state 7 (the speed roll), snap to the cell centre,
	# +0x0c |= 4, FUN_004a80b0.
	_enter_fly(d, s)
	d["x"] = ((int(d["x"]) & 0xfe00) + 0x100) & 0xffff
	d["y"] = ((int(d["y"]) & 0xfe00) + 0x100) & 0xffff
	d["recheck"] = true
	_recheck(w, d, s)
	# The sprite is picked by FUN_004a67d0 at the cell CENTRE and not again
	# until the first think.
	d["sprite"] = sprite_id(int(d["x"]), int(d["y"]))
	# Then a random point inside the cell, and the steep test again at that
	# point (it can only SET the bit). THE TWO DRAWS DO NOT ADVANCE THE GAME
	# SEED: 0x4a6061..0x4a60cf computes both rotated words into stack slots and
	# never stores either to 0x89d178 (every other site stores it), which the
	# fixture shows as the seed after a create being the one left by the speed
	# roll(s). So the next consumer repeats the very words the offset used.
	var peek := {"seed": int(s["seed"])}
	d["x"] = (int(d["x"]) & ~OFFSET_MASK & 0xffff) | (rand(peek) & OFFSET_MASK)
	d["y"] = (int(d["y"]) & ~OFFSET_MASK & 0xffff) | (rand(peek) & OFFSET_MASK)
	_steep(w, d)
	return d


# The sprite 346 + (((y >> 6) + (x >> 6)) & 3), re-picked every turn from the
# position (FUN_004a66c0; signed 16-bit shifts).
static func sprite_id(x: int, y: int) -> int:
	return SPRITE_BASE + (((_sw(y) >> 6) + (_sw(x) >> 6)) & 3)


# FUN_004a6480 for one rock, one turn. Returns true when the rock was deleted
# this turn (state 1's countdown, or the sink running out).
static func think(w, d: Dictionary, s: Dictionary) -> bool:
	match int(d["state"]):
		STATE_FLY:
			_fly(w, d, s)
		STATE_REST:
			_rest(w, d, s)
		STATE_SINK:
			_sink(w, d, s)
	return bool(d["gone"])


static func _fly(w, d: Dictionary, s: Dictionary) -> void:
	Flight.step(w, d)
	d["sprite"] = sprite_id(int(d["x"]), int(d["y"]))
	if bool(d["phys"]):
		return                          # steep ground: no decay (0x4a654a)
	# speed * 22 / 32, a signed divide (cdq ; and edx, 0x1f ; add ; sar 5).
	var sp := _sw(int(d["speed"])) * DECAY_MUL
	sp = (sp + ((sp >> 31) & DECAY_BIAS)) >> 5
	d["speed"] = _sw(sp)
	if int(d["speed"]) > STOP_SPEED:
		return
	d["recheck"] = true
	_enter_rest(w, d)
	d["rest"] = REST_TURNS


# FUN_004a6f40.
static func _rest(w, d: Dictionary, s: Dictionary) -> void:
	if int(d["z"]) == 0:
		d["recheck"] = true
	_recheck(w, d, s)
	d["sprite"] = sprite_id(int(d["x"]), int(d["y"]))
	if int(d["rest"]) != 0:
		d["rest"] = int(d["rest"]) - 1
		if int(d["rest"]) == 0:
			d["gone"] = true            # FUN_004a6e20


# FUN_004a6fd0.
static func _sink(w, d: Dictionary, s: Dictionary) -> void:
	var ground := Phys.ground_at(w, int(d["x"]), int(d["y"]))
	var flags_at := func(cx: int, cy: int) -> int: return w.terrain_class_flags(cx, cy)
	if sink_core(d, w.land_at(int(d["x"]), int(d["y"])), ground, flags_at,
			SINK_STEP, SINK_DEPTH):
		d["state"] = STATE_REST         # land again (0x4a712a)
		_enter_rest(w, d)


# The body of FUN_004a6fd0 shared by every scenery thing in state 2: the Volcano
# rock (row step -64 / depth -192) and a burning tree, pile or plant that lost
# its ground (sim/SceneryFire.gd, rows -16/-500, 0/0, -16/-192). `d` carries
# x, y, z, pitch, roll (engine units); `land` is FUN_0044f980 at its point,
# `ground` FUN_0044e940, `flags_at(cx, cy)` the class flags of a cell. Returns
# true when the thing is on land again (the CALLER decides what follows: the
# rock rests, a tree goes to state 1 unless locked); otherwise z drops by
# `step`, `d["gone"]` is set once ground + depth >= z (FUN_004a6e20), and the
# tilt runs — on the deleting turn too, the delete does not return.
static func sink_core(d: Dictionary, land: bool, ground: int, flags_at: Callable,
		step: int, depth: int) -> bool:
	if land:
		return true
	d["z"] = _sw(int(d["z"]) + step)
	if ground + depth >= int(d["z"]):
		d["gone"] = true
	# 0x4a7075..0x4a711a: the first of the eight compass points 0x200 out
	# (direction k << 8, FUN_004e6a70) whose cell has class flag 2 (water) tips
	# the thing toward it, FUN_00503e60(k << 8, &pitch +0x6c, &roll +0x6e).
	for k in 8:
		var a := k << 8
		var px := (int(d["x"]) + ((Phys.sin16(a) * 0x200) >> 16)) & 0xffff
		var py := (int(d["y"]) + ((Phys.cos16(a) * 0x200) >> 16)) & 0xffff
		if int(flags_at.call((px >> 9) & 127, (py >> 9) & 127)) & 2:
			var t := tilt_kick(a, int(d["pitch"]), int(d["roll"]))
			d["pitch"] = t.x
			d["roll"] = t.y
			break
	return false


# FUN_00503e60(angle, &pitch, &roll) — DECODED, held by the `tilt_kick` oracle.
# The angle's octant (angle >> 8, 0..7) picks a step of (2,0) (1,-1) (0,-2)
# (-1,-1) (-2,0) (-1,1) (0,2) (1,1) (jump table 0x503f40), times 8, added to
# pitch and roll; each is wrapped to 11 bits and clamped to the 0x271 either
# side of level that is nearer (0x272..0x400 -> 0x271, 0x401..0x58d -> 0x58e).
# Not a ripple: a tilt nudge. Its other caller is the sinking building wreck
# (0x503dc3, docs/formats/building-destruction-visuals.md).
const TILT_STEP := [Vector2i(2, 0), Vector2i(1, -1), Vector2i(0, -2), Vector2i(-1, -1),
	Vector2i(-2, 0), Vector2i(-1, 1), Vector2i(0, 2), Vector2i(1, 1)]
const TILT_MAX := 0x271
const TILT_MIN := 0x58e

static func tilt_kick(angle: int, pitch: int, roll: int) -> Vector2i:
	var st: Vector2i = TILT_STEP[(angle & 0xffff) >> 8 & 7]
	return Vector2i(_tilt_clamp(pitch + st.x * 8), _tilt_clamp(roll + st.y * 8))


static func _tilt_clamp(v: int) -> int:
	v &= 0x7ff
	if v <= 0x400:
		return mini(v, TILT_MAX)
	return maxi(v, TILT_MIN)
