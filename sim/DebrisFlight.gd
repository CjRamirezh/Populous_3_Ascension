extends RefCounted
#
# A FLYING PIECE OF A BUILDING — thing type 10 subtype 7 — in engine units.
#
# Decoded 2026-10-14 from D3DPopTB.exe for the tornado's debris; the whole
# turn is held to the engine's own execution by the `debris_turns` oracle
# fixture (tools/oracle_cases.py, tests/run_tests.gd test_engine_oracle).
#
#   create   FUN_00502460 @0x502460 (+ the burst's "crumble" block 0x407dce
#            and its follow block 0x407d94, both inside FUN_00407860)
#   think    FUN_00502660 @0x502660 (type-10 think 0x500ec0, state 7)
#   follow   FUN_004a8220 @0x4a8220 — up the funnel's spiral, then flung
#   physics  FUN_004e7a80 @0x4e7a80 — the generic ballistic step, with its
#            0x2000 pre-step and its 0x80000 "thrown" branch
#
# THE TORNADO PATH, in one paragraph. The burst gives each piece a link to the
# tornado (`+0x9f`), marks it airborne (`+0x10 |= 0x400`) and starts its carry
# counter at `+0x2d = (its own thing index) & 7` (0x407dbb — the doc said 0).
# Every turn the think calls the follow routine INSTEAD of the physics: the
# piece is held (`+0x0c |= 0x4000`) and set on the spiral round the funnel at
# step n = 0..18 (EnginePhysics.spiral), climbing to ~1360 above the ground
# half a cell out. On the turn the counter reaches 19 it is THROWN exactly like
# a person — a random bearing, FUN_004e93f0 at 0xc0 (slope-scaled), 0xe6 up —
# and `+0x0c |= 0x2000 | 0x80000`. Nothing in the type-10 think ever clears
# 0x2000 again (persons clear it at the foot of their think, 0x4d3cf0; types 3
# and 4 at 0x44651f / 0x463b2c; type 10 has no such line), so from then on
# EVERY turn runs the pre-step AND the thrown branch: the piece moves twice a
# turn under double gravity. Thrown from the top of the spiral it lands about
# seven cells out ten turns later — the band of splashes across the sea in
# The retail 1.02 recording.
#
# The record (a Dictionary): x, y u16 and z s16 (raw altitude); vx, vy, vz
# (`+0x49`, `+0x4d`, `+0x4b`); heading/pitch/speed (`+0x57`, `+0x59`, `+0x5f`);
# v96 (`+0x96`, the bounce reserve); yaw/pitch/roll angles (`+0x26`, `+0x6c`,
# `+0x6e`) and their spins (`+0x98..+0x9c`); follow (`+0x9f`, -1 = none); step
# (`+0x2d`); air (`+0x10 & 0x400`), held (0x4000), pre (0x2000), phys
# (0x80000); frame (`+0x9e`, drawn in the construction FRAME skin).
#
# The RNG is the engine's LCG over a stream Dictionary {"seed": int}. The game
# draws debris from its one global stream; ours draws from a stream of its own
# so a render-only effect can never perturb the simulation (the tornado's own
# draws stay in sim/Tornado.gd's stream).

const Phys = preload("res://sim/EnginePhysics.gd")

# Movement class 0 (`0x5a7b90 + 26*0`; a debris piece's `+0x30` is never
# written after the generic create zeroes the record). No constant.dat row
# binds any of it.
const MC_SPEED := 40              # +0x04, the regain-control speed
const MC_MAX_H := 192             # +0x08, the main clamp, per axis
const MC_MAX_V := 2048            # +0x0a
const MC_PRE_H := 192             # +0x0c, the pre-step's clamp (FUN_004e7980)
const MC_PRE_V := 512             # +0x0e
const MC_GRAVITY := 32            # +0x12
const MC_FRICTION_LAND := 28      # +0x14
const MC_FRICTION_ROUGH := 72     # +0x16, a class with flags & 0x3e
const AIR_DRAG := 2               # x and y only

# THE MOVEMENT CLASS AS DATA (`0x5a7b90 + 26*class`, read by FUN_004e7a80
# through `thing[+0x30]`). Class 0 is the debris piece's; class 11 is the
# Volcano rock's, decoded 2026-10-20 (docs/engine/spells.md "Volcano ROCKS",
# held by the `volcano_rock` oracle fixture). `relief` >= 0 is the record's
# flags-8 case: the ground test is FUN_0044f750 (max - min corner of the
# point's triangle) > relief, in place of the passability mask, for BOTH the
# rock's create check (FUN_004e90e0) and the regain-control test.
# Class 0 is spelled out from the named fields above, so they are what the
# step reads (FUN_004e7980's pre-step clamp is pre_h / pre_v).
const MC0 := {"speed": MC_SPEED, "max_h": MC_MAX_H, "max_v": MC_MAX_V,
	"pre_h": MC_PRE_H, "pre_v": MC_PRE_V, "relief": -1, "gravity": MC_GRAVITY,
	"f_land": MC_FRICTION_LAND, "f_rough": MC_FRICTION_ROUGH}
const MC11 := {"speed": 4, "max_h": 192, "max_v": 512, "pre_h": 192,
	"pre_v": 512, "relief": 24, "gravity": 32, "f_land": 8, "f_rough": 72}

# FUN_00502460, the create.
const PITCH_FLAT := 0x200         # +0x59: horizontal, so all lift is +0x4b
const SPEED_MIN := 0x40           # +0x5f = (rand & 0xff) + 0x40
const SPEED_MASK := 0xff
const VZ_MIN := 0x80              # +0x4b = +0x96 = (rand & 0x7f) + 0x80
const VZ_MASK := 0x7f
const SPIN_MIN := 0x16            # +0x98/+0x9a/+0x9c = rand % 0xaa + 0x16
const SPIN_MOD := 0xaa
# The burst's arg 6 ("crumble", 0x407dce): what the building's own damage
# accumulator throws (FUN_004092a0 passes 1; the tornado passes 0).
const CRUMBLE_SPEED := 0x20
const CRUMBLE_VZ_MIN := 0x40      # (rand & 0x1f) + 0x40
const CRUMBLE_VZ_MASK := 0x1f
const CRUMBLE_V96 := 0x18         # under the bounce floor: no bounce
const CRUMBLE_SPIN_YAW := 0x15    # rand & 0x15, rand & 0xa9, rand & 0x15
const CRUMBLE_SPIN_PITCH := 0xa9
const CRUMBLE_SPIN_ROLL := 0x15

# FUN_004a8220, the follow.
const SPIRAL_STEPS := 19          # `cmp dl, 0x13`
const STEP_MASK := 7              # 0x407dbb / 0x4a82db
const THROW_SPEED := 0xc0         # 0x4a833c
const THROW_UP := 0xe6            # 0x4a834f

# FUN_004e7a80's touchdown in the thrown branch (0x4e7d08..0x4e7d20).
const TOUCHDOWN_MIN := 0x40       # |vz| above this ...
const TOUCHDOWN_SHIFT := 2        # ... comes back up as |vz| >> 2

# FUN_00502660's landing.
const BOUNCE_FLOOR := 0x20        # +0x96 below this: gone
const SND_SHRAPNEL := 0x13        # 19, Shrap01..03, on the dust puff (0x502742)
const FX_DUST := 3                # effect 7/3, sprites 314..317
const FX_SPLASH := 0x41           # effect 7/0x41, sprites 1304..1319


# `s` is a stream Dictionary {"seed": int}, or {"fn": Callable} to draw from
# a caller's RNG instead (the wood pile's flight draws on the game stream,
# sim/WoodPiles.gd).
static func rand(s: Dictionary) -> int:
	if s.has("fn"):
		return int((s["fn"] as Callable).call())
	var v: int = (int(s["seed"]) * 0x24a1 + 0x24df) & 0xffffffff
	var o: int = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	s["seed"] = o
	return o


static func _sw(v: int) -> int:                  # a signed 16-bit word
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# FUN_00502460 at engine point (x, y, z). Six draws, in this order: heading,
# speed, vertical speed, three spins. `crumble` then overwrites the launch the
# way the accumulator's burst asks for (four more draws).
static func create(s: Dictionary, x: int, y: int, z: int, crumble := false) -> Dictionary:
	var d := {"x": x & 0xffff, "y": y & 0xffff, "z": _sw(z),
		"vx": 0, "vy": 0, "vz": 0, "yaw": 0, "pitch": 0, "roll": 0,
		"follow": -1, "step": 0, "air": false, "held": false, "pre": false,
		"phys": false, "frame": false}
	d["heading"] = rand(s) & 0x7ff
	d["climb"] = PITCH_FLAT
	d["speed"] = (rand(s) & SPEED_MASK) + SPEED_MIN
	var vz := (rand(s) & VZ_MASK) + VZ_MIN
	d["vz"] = vz
	d["v96"] = vz
	d["spin"] = [int(rand(s) % SPIN_MOD) + SPIN_MIN, int(rand(s) % SPIN_MOD) + SPIN_MIN,
		int(rand(s) % SPIN_MOD) + SPIN_MIN]
	if crumble:
		d["speed"] = CRUMBLE_SPEED
		d["vz"] = (rand(s) & CRUMBLE_VZ_MASK) + CRUMBLE_VZ_MIN
		d["v96"] = CRUMBLE_V96
		d["spin"] = [rand(s) & CRUMBLE_SPIN_YAW, rand(s) & CRUMBLE_SPIN_PITCH,
			rand(s) & CRUMBLE_SPIN_ROLL]
	return d


# THE THING INDEX a burst's pieces get (DECODED 2026-10-23,
# building-destruction-visuals.md §3.9): FUN_004ed8a0 pops the HEAD of a free
# list, and FUN_004ee300 builds each free list by walking the records in
# ascending index order and HEAD-inserting, so an untouched list hands out
# DESCENDING indices — a burst of n pieces gets i, i-1, ..., i-n+1, and their
# carry counters (index & 7) step down by one. A deleted thing goes back on the
# head (via the 3-turn dying list), so after deletions the order is LIFO; a
# render-only port has no pool, and models the untouched case. Returns the
# index the piece after `index` gets.
static func next_free_index(index: int) -> int:
	return (index - 1) & 0xffff


# The burst's follow block (0x407d94..0x407dbd): `+0x9f` = the carrier,
# airborne, and the carry counter from the piece's OWN thing index.
static func attach(d: Dictionary, carrier_id: int, thing_index: int) -> void:
	d["follow"] = carrier_id
	d["air"] = true
	d["step"] = thing_index & STEP_MASK


# FUN_00502660: one turn. `carrier` is the followed tornado's {x, y, z} ({} if
# it is gone — the follow throws from where the piece is), `blocks(cx, cy)` the
# footprint test. Returns {} while it flies, else {"fx": FX_DUST | FX_SPLASH,
# "gone": bool, "x", "y", "z"}.
static func think(w, d: Dictionary, carrier: Dictionary, s: Dictionary,
		blocks: Callable = Callable()) -> Dictionary:
	if int(d["follow"]) >= 0:
		if not carry(w, d, carrier, s):
			d["follow"] = -1
	else:
		step(w, d, blocks)
	var sp: Array = d["spin"]
	d["yaw"] = (int(d["yaw"]) + int(sp[0])) & 0x7ff
	d["pitch"] = (int(d["pitch"]) + int(sp[1])) & 0x7ff
	d["roll"] = (int(d["roll"]) + int(sp[2])) & 0x7ff
	if bool(d["air"]):
		return {}
	var ev := {"x": int(d["x"]), "y": int(d["y"]), "z": int(d["z"])}
	if Phys.is_water(w, int(d["x"]), int(d["y"])):
		ev["fx"] = FX_SPLASH                  # 0x5027b4: gone, splash
		ev["gone"] = true
		return ev
	ev["fx"] = FX_DUST                        # 0x502734, sound 0x13 on it
	if (rand(s) & 1) != 0 or int(d["v96"]) < BOUNCE_FLOOR:
		ev["gone"] = true
		return ev
	d["v96"] = int(d["v96"]) >> 1             # `sar ax, 1`
	d["vz"] = int(d["v96"])
	ev["gone"] = false
	return ev


# FUN_004a8220(thing, carrier): true while carried, false on the turn it is
# thrown (the caller then clears its link).
static func carry(w, d: Dictionary, t: Dictionary, s: Dictionary) -> bool:
	var c := int(d["step"])
	var live := not t.is_empty()
	if c != SPIRAL_STEPS and live:
		if c < SPIRAL_STEPS:
			d["held"] = true
			var p := Phys.spiral(int(t["x"]), int(t["y"]), int(t["z"]), int(d["z"]),
				c, rand(s))
			d["x"] = p.x
			d["y"] = p.y
			d["z"] = _sw(p.z)
			d["step"] = (c + 1) & 0xff
		return true
	if not live:
		d["step"] = rand(s) & STEP_MASK       # RESEED, then the throw
	d["pre"] = true
	d["phys"] = true
	var a := rand(s) & 0x7ff
	var v := Phys.impulse(w, int(d["x"]), int(d["y"]), THROW_SPEED, a)
	d["vx"] = _sw(v.x)
	d["vy"] = _sw(v.y)
	d["held"] = false
	d["vz"] = THROW_UP
	d["step"] = (int(d["step"]) + 1) & 0xff
	return false


static func _drag(v: int) -> int:
	if absi(v) < AIR_DRAG:
		return 0
	return v - AIR_DRAG if v > 0 else v + AIR_DRAG


static func _friction(v: int, f: int) -> int:
	if f > absi(v):
		return 0
	return v - f if v > 0 else v + f


# FUN_004e7f00: the AIMED heading and pitch (`+0x0c & 0x80` clear). Wrapped
# 16-bit deltas to the steer target (`+0x57/+0x59/+0x5b`), then
# `heading = atan(dx, -dy)` and `pitch = atan(max(|dx|,|dy|), 2*(z - tz))`,
# both & 0x7ff. A rock's target is never written, so it is (0, 0, 0) in
# ENGINE (file) coordinates — the caller converts the map's origin corner.
static func aim(x: int, y: int, z: int, t: Vector3i) -> Vector2i:
	var dx := Phys.s16(t.x - x)
	var dy := Phys.s16(t.y - y)
	var m := maxi(absi(dx), absi(dy))
	return Vector2i(Phys.atan_engine(dx, -dy) & 0x7ff,
		Phys.atan_engine(m, 2 * (z - t.z)) & 0x7ff)


# True when the ground at the point is too rough for this movement class to
# regain control on: the flags-8 relief test, else the passability mask.
static func _rough(w, x: int, y: int, mc: Dictionary) -> bool:
	var lim := int(mc["relief"])
	if lim >= 0:
		return Phys.relief_at(w, x, y) > lim
	return not Phys.passable_at(w, x, y)


# FUN_004e7a80(thing): the ballistic step, all three halves. `d["mc"]` is the
# movement class (default class 0); `d["aimed"]` makes the ordinary step steer
# at `d["target"]` every turn (FUN_004e7f00) instead of reading the stored
# heading/climb (`+0x0c & 0x80`).
static func step(w, d: Dictionary, blocks: Callable = Callable()) -> void:
	if bool(d["held"]):
		return
	var mc: Dictionary = d.get("mc", MC0)
	var gravity := int(mc["gravity"])
	var x := int(d["x"])
	var y := int(d["y"])
	var z := int(d["z"])
	if bool(d["pre"]):
		# The 0x2000 pre-step (0x4e7ac5..0x4e7b25): clamp to +0x0c/+0x0e,
		# move, fall, step off a footprint WITHOUT a bounce, floor on the
		# ground and relink — and then fall through to the branch below.
		d["vx"] = clampi(int(d["vx"]), -int(mc["pre_h"]), int(mc["pre_h"]))
		d["vy"] = clampi(int(d["vy"]), -int(mc["pre_h"]), int(mc["pre_h"]))
		d["vz"] = clampi(int(d["vz"]), -int(mc["pre_v"]), int(mc["pre_v"]))
		x = (x + int(d["vx"])) & 0xffff
		y = (y + int(d["vy"])) & 0xffff
		z = _sw(z + int(d["vz"]))
		d["vz"] = int(d["vz"]) - gravity
		var sb := Phys._step_back(d, x, y, blocks, false)
		x = sb.x
		y = sb.y
		z = maxi(z, Phys.ground_at(w, x, y))
	if not bool(d["phys"]):
		# The ordinary step (0x4e7b32..0x4e7cda): the horizontal velocity is
		# REBUILT every turn from heading and speed, so its "drag" is a
		# constant 2 off the launch speed, not a decay.
		d["vx"] = 0
		d["vy"] = 0
		# `+0x0c & 0x40000` (d["float"], set by effect 3's create): vz is
		# zeroed BEFORE the launch term (0x4e7b3e) and gravity is skipped
		# (0x4e7c25), so the climb is the launch term alone, every turn.
		var floats := bool(d.get("float", false))
		if floats:
			d["vz"] = 0
		var spd := _sw(int(d["speed"]))
		if spd >= 0:
			var head := int(d["heading"])
			var pt := int(d["climb"])
			if bool(d.get("aimed", false)):
				var h := aim(x, y, z, d["target"])
				head = h.x
				pt = h.y
			var dx := 0
			var dy := 0
			var dz := 0
			if spd != 0:
				pt &= 0x7ff
				dz = (Phys.cos16(pt) * (spd >> 1)) >> 16
				var hz := (Phys.sin16(pt) * spd) >> 16
				if hz != 0:
					var hd := head & 0x7ff
					dx = (Phys.sin16(hd) * hz) >> 16
					dy = (Phys.cos16(hd) * hz) >> 16
			d["vx"] = _sw(int(d["vx"]) + dx)
			d["vz"] = _sw(int(d["vz"]) + dz - (0 if floats else gravity))
			d["vy"] = _sw(int(d["vy"]) + dy)
			d["vx"] = _drag(int(d["vx"]))
			d["vy"] = _drag(int(d["vy"]))
			_clamp(d)
			x = (x + int(d["vx"])) & 0xffff
			z = _sw(z + int(d["vz"]))
			y = (y + int(d["vy"])) & 0xffff
		d["air"] = true
		if Phys.ground_at(w, x, y) >= z:
			d["air"] = false
			d["vz"] = 0
	else:
		# The thrown branch (0x4e7ce5..0x4e7eaf).
		if Phys.ground_at(w, x, y) < z:
			d["air"] = true
			d["vz"] = int(d["vz"]) - gravity
			d["vx"] = _drag(int(d["vx"]))
			d["vy"] = _drag(int(d["vy"]))
		else:
			if bool(d["air"]):
				# Where it came down, after the pre-step: the person physics
				# makes its landing dust puff here (0x4e73f1, Tornado.branch_think).
				d["touch"] = Vector2i(x, y)
			# FUN_004e6d00 (the person physics, `d["e6d00"]`) has no touchdown
			# bounce: its landing arm (0x4e7324..0x4e7403) leaves vz alone.
			if bool(d["air"]) and int(d["vz"]) < 0 and not bool(d.get("e6d00", false)):
				var a := -int(d["vz"])
				if a > TOUCHDOWN_MIN:
					d["vz"] = a >> TOUCHDOWN_SHIFT
			d["air"] = false
			var sl := Phys.slope_push(w, x, y)
			d["vx"] = _sw(int(d["vx"]) + sl.x)
			d["vy"] = _sw(int(d["vy"]) + sl.y)
			# FUN_004e6d00 rubs only on a half-cell whose bit is set in the
			# current passability mask (0x4e747f); FUN_004e7a80 always does.
			if not bool(d.get("e6d00", false)) or Phys.passable_at(w, x, y):
				var cls := int(w.terrain_class_flags((x >> 9) & 127, (y >> 9) & 127))
				var f := int(mc["f_rough"]) if (cls & 0x3e) != 0 else int(mc["f_land"])
				d["vx"] = _friction(int(d["vx"]), f)
				d["vy"] = _friction(int(d["vy"]), f)
		_clamp(d)
		x = (x + int(d["vx"])) & 0xffff
		z = _sw(z + int(d["vz"]))
		y = (y + int(d["vy"])) & 0xffff
		var sb2 := Phys._step_back(d, x, y, blocks, true)
		x = sb2.x
		y = sb2.y
		# FUN_004e9160, regain control: a type-10 thing just leaves the
		# thrown branch (0x4e927c), and the ordinary step takes over. A
		# movement class with the flags-8 bit asks the relief of the triangle
		# instead of the passability mask (the rock: relief <= 24).
		var sp := int(mc["speed"])
		if not bool(d["air"]) and not _rough(w, x, y, mc):
			var v2 := int(d["vx"]) * int(d["vx"]) + int(d["vy"]) * int(d["vy"])
			if v2 <= sp * sp + sp / 4:
				d["phys"] = false
	z = maxi(z, Phys.ground_at(w, x, y))            # 0x4e7eb2
	d["x"] = x
	d["y"] = y
	d["z"] = z


static func _clamp(d: Dictionary) -> void:          # FUN_004e78f0
	var mc: Dictionary = d.get("mc", MC0)
	d["vx"] = clampi(int(d["vx"]), -int(mc["max_h"]), int(mc["max_h"]))
	d["vy"] = clampi(int(d["vy"]), -int(mc["max_h"]), int(mc["max_h"]))
	d["vz"] = clampi(int(d["vz"]), -int(mc["max_v"]), int(mc["max_v"]))
