extends RefCounted
#
# SWARM INSECTS — effect 0x1b, the 60 things a Swarm owns (docs/engine/spells.md,
# "Swarm — the insects", decoded 2026-10-21 from D3DPopTB.exe).
#
# They matter to the simulation twice: they cost the GAME RNG (16 draws each at
# creation, 10 or 3 more per insect per raid), and the raid waits on them (the
# swarm sits at the door until EVERY insect is hidden inside, and again until
# every one is shown). The steering arithmetic is held, case for case, to the
# exe by `c2_insect_steps` (3,000 cases through test_engine_oracle).
#
# An insect is a Dictionary:
#   id, x, y (s16 engine units, 512 a cell: the exe reads +0x3d/+0x3f with
#   movsx, which is why the seek "is not torus-wrapped"), z (altitude units),
#   vx, vy, vz, zoff (+0x72), sub (+0x2d: 0 wander, 1 to the approach point,
#   2 to the door, 3 back out), hidden (+0x35 & 0x10), offs[10] (+0x76..+0x88),
#   appr / door (Vector2i, +0x53 / +0x4f), order (its creation serial — each is
#   a thing on the live list), carrier (+0x74, a tornado carrying it: `sub`
#   4..23 while it rides the spiral, sim/Tornado.gd insect_think), gone (the
#   swarm has thinned it).
# own (bool): the colour byte +0x8a's one draw, from the VISUAL rng [0x89bc72]
# (0x510f04..0x510f55): `(v & 0xf) < 1` takes the owner's tribe entry
# `[0x5a89ca + 5 * owner]`, else the named black `[0x89c6f5]`. The palette entry
# itself is the renderer's (Main.swarm_colour); the draw is the sim's, because
# the visual stream also times sim things (People._vrng).

const Phys = preload("res://sim/EnginePhysics.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")

const COUNT := 60                  # +0x72 of the swarm, 0x3c
const NEAR := 200                  # FUN_00511180's arrival test, |dx| + |dy|
const SEEK_CLAMP := 64
const WANDER_CLAMP := 128
const PULL := 32                   # v += 32 * d / L1
const SINK := 35                   # z falls this much a turn toward ground + zoff
const GROUND_FLOOR := 2            # below the ground -> ground + 2 (strict: z == ground stays)
const BIRTH_Z := 0x32              # create 0x509e19: z = ground + 0x32

const SUB_WANDER := 0
const SUB_IN := 1
const SUB_DOOR := 2
const SUB_OUT := 3


static func s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


static func _clamp(v: int, m: int) -> int:
	return clampi(v, -m, m)


# The z rule both movers end with: sink 35 toward ground + zoff (snapping when it
# passes), then never below ground + 2.
static func settle_z(b: Dictionary, ground: int) -> void:
	var t: int = ground + int(b["zoff"])
	var z: int = int(b["z"])
	if z > t:
		z -= SINK
		if z < t:
			z = t
	if z < ground:
		z = ground + GROUND_FLOOR
	b["z"] = z


# FUN_00511180(i, &p, set_vel, near). Returns 1 on arrival (no move), else 0.
# `d = p - pos` is a PLAIN subtraction of two s16 values, NOT torus-wrapped.
static func seek(b: Dictionary, tx: int, ty: int, set_vel: bool, near: int,
		ground: int) -> int:
	var dx: int = tx - int(b["x"])
	var dy: int = ty - int(b["y"])
	if set_vel:
		b["vx"] = dx / 2
		b["vy"] = dy / 2
	var l1: int = absi(dx) + absi(dy)
	if l1 < near:
		return 1
	b["vx"] = _clamp(int(b["vx"]) + PULL * dx / l1, SEEK_CLAMP)
	b["vy"] = _clamp(int(b["vy"]) + PULL * dy / l1, SEEK_CLAMP)
	b["x"] = s16(int(b["x"]) + int(b["vx"]))
	b["y"] = s16(int(b["y"]) + int(b["vy"]))
	settle_z(b, ground)
	return 0


# FUN_00511020(i, swarm): the same pull toward the swarm with the WRAPPED delta,
# the L1 floored at 1, a clamp of 128 and no arrival test.
static func wander(b: Dictionary, sx: int, sy: int, ground: int) -> int:
	var dx: int = s16(sx - int(b["x"]))
	var dy: int = s16(sy - int(b["y"]))
	var l1: int = maxi(absi(dx) + absi(dy), 1)
	b["vx"] = _clamp(int(b["vx"]) + PULL * dx / l1, WANDER_CLAMP)
	b["vy"] = _clamp(int(b["vy"]) + PULL * dy / l1, WANDER_CLAMP)
	b["x"] = s16(int(b["x"]) + int(b["vx"]))
	b["y"] = s16(int(b["y"]) + int(b["vy"]))
	settle_z(b, ground)
	return 0


# FUN_005112d0: each non-zero offset falls by 2, and one that goes below 0 is 0 at
# once (a negative offset snaps to 0).
static func decay_offsets(b: Dictionary) -> void:
	var o: Array = b["offs"]
	for k in range(o.size()):
		var v: int = int(o[k])
		if v != 0:
			v -= 2
			if v < 0:
				v = 0
			o[k] = v


# FUN_00510d40 — the swarm's first think. Sixty insects about (sx, sy), in this
# draw order per insect: x, y, zoff (3), then vx, vy, vz (3), then the five offset
# pairs (10): 16 game draws, 960 in all. `rand` is the engine's rotating LCG.
# Between the velocities and the offsets each insect takes ONE draw of the
# visual rng (`vrand`, 0x510f04..0x510f34) for its colour: 60 in all, in insect
# order. With no `vrand` (stand-alone tests) every insect is black.
static func birth(w, sx: int, sy: int, rand: Callable, vrand := Callable()) -> Array:
	var out: Array = []
	for i in range(COUNT):
		var x := s16(sx + (int(rand.call()) & 0x1ff) - 0x100)
		var y := s16(sy + (int(rand.call()) & 0x1ff) - 0x100)
		var zoff := (int(rand.call()) & 0x7f) - 0x40
		var b := {"id": i, "x": x, "y": y, "order": ThingOrder.stamp(),
			"z": Phys.ground_at(w, x & 0xffff, y & 0xffff) + BIRTH_Z,
			"zoff": zoff, "sub": SUB_WANDER, "hidden": false,
			"appr": Vector2i.ZERO, "door": Vector2i.ZERO, "offs": []}
		b["vx"] = int(rand.call()) & 0x7f
		b["vy"] = int(rand.call()) & 0x7f
		b["vz"] = int(rand.call()) & 0x7f
		b["own"] = vrand.is_valid() and own_colour(int(vrand.call()))
		reroll_offsets(b, rand)
		out.append(b)
	return out


# The colour test on one visual draw: `and cl, 0xf ; cmp cl, 1 ; jae black`
# (0x510f3a..0x510f40), so the owner's colour one time in sixteen.
static func own_colour(v: int) -> bool:
	return (v & 0xf) < 1


# Five offset pairs, (r & 0x1ff) - 0x100 each: ten draws.
static func reroll_offsets(b: Dictionary, rand: Callable) -> void:
	var o: Array = []
	for k in range(10):
		o.append((int(rand.call()) & 0x1ff) - 0x100)
	b["offs"] = o


# The swarm's steering of one insect for one turn (0x510af0..0x510b60).
# `sub` 4 and above (a tornado has it) matches no case: the jump table at
# 0x510afa covers 0..3 and `ja 0x510b74` skips the rest.
static func steer(w, b: Dictionary, sx: int, sy: int) -> void:
	var ground: int = Phys.ground_at(w, int(b["x"]) & 0xffff, int(b["y"]) & 0xffff)
	match int(b["sub"]):
		SUB_WANDER:
			wander(b, sx, sy, ground)
		SUB_IN:
			decay_offsets(b)
			var ap: Vector2i = b["appr"]
			if seek(b, ap.x, ap.y, true, NEAR, ground) == 1:
				b["sub"] = SUB_DOOR
		SUB_DOOR:
			var d: Vector2i = b["door"]
			if seek(b, d.x, d.y, false, NEAR, ground) == 1:
				b["hidden"] = true
		SUB_OUT:
			var ap2: Vector2i = b["appr"]
			if seek(b, ap2.x, ap2.y, false, NEAR, ground) == 1:
				b["hidden"] = false
				b["sub"] = SUB_WANDER


static func all_hidden(bugs: Array) -> bool:
	for b in bugs:
		if not bool(b["hidden"]):
			return false
	return true


static func all_shown(bugs: Array) -> bool:
	for b in bugs:
		if bool(b["hidden"]):
			return false
	return true
