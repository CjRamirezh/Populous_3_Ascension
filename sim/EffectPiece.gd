extends RefCounted
#
# EFFECT 7/3 — the small white puff — IN FLIGHT, and effect 9, the emitter that
# throws 32 of them. Decoded 2026-11-09 (docs/engine/decodes/effect_flight.md);
# every number here is held turn by turn to the `effect_flight` oracle fixture
# (tools/oracle_cases.py, tests/run_tests.gd), which runs the exe's own create,
# emitter and type-7 dispatcher in Unicorn.
#
#   create      FUN_0050bf60 @0x50bf60 — z raised to the ground, model 3,
#               movement class 10, anim 1 at sprite 0x13a, life 4, speed 0x14,
#               pitch 0, `+0x0c |= 0x80 | 0x40000 | 0x100`
#   think       FUN_0050a750 (the type-7 dispatcher, switch on `+0x2c`):
#               model 3 = FUN_0050bd70 (the ballistic step, then the life
#               count, FUN_0050beb0 at zero); model 4 = the inline case at
#               0x50a7a0 (the ballistic step, the count, FUN_004ef180 at <= 0)
#   step        FUN_004e7a80, its ORDINARY branch (DebrisFlight.step)
#   emitter     FUN_0050ccd0 (effect 9), no argument record: 32 pieces
#
# THE FLIGHT IN ONE PARAGRAPH. FUN_004e7a80's ordinary branch rebuilds the
# velocity every turn from the stored heading `+0x57`, pitch `+0x59` and speed
# `+0x5f` (`+0x0c & 0x80` is set, so nothing steers it):
#     vz = cos(pitch) * (speed >> 1) >> 16
#     h  = sin(pitch) * speed >> 16 ; vx = sin(heading) * h >> 16 ; vy = cos(heading) * h >> 16
# then 2 off each horizontal axis, the movement class's clamp, and the move.
# `+0x0c & 0x40000`, which the create sets, zeroes vz BEFORE that term
# (0x4e7b3e) and skips gravity (0x4e7c25), so the piece flies a STRAIGHT LINE
# at a constant rate until the ground stops its fall (z is floored to the
# ground every turn, 0x4e7eb2; x and y keep going). Both thinks move it, the
# break-up tail (model 4) as much as the first phase.
#
# A pitch of 0 (every lone puff: the Guard Post's smoke, Earthquake's and Land
# Bridge's dust) is straight up at speed >> 1 a turn. Effect 9's pieces get a
# random heading AND a random pitch, so half of them go down into the ground
# and slide, and a pitch past 0x400 (sin < 0) throws the piece the opposite
# way to its heading.

const Flight = preload("res://sim/DebrisFlight.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

# Movement class 10 (`0x5a7b90 + 26*10`, constant.dat binds none of it). Only
# the clamp (+0x08 / +0x0a) is reached on this path: gravity is masked by
# `+0x0c & 0x40000`, and the pre-step and thrown branch never run.
const MC10 := {"speed": 100, "max_h": 192, "max_v": 512, "pre_h": 192,
	"pre_v": 512, "relief": -1, "gravity": 32, "f_land": 28, "f_rough": 72}

# FUN_0050bf60.
const MODEL_FLY := 3              # 0x50bf98
const MODEL_TAIL := 4             # FUN_0050beb0, 0x50bed7
const SPRITE := 0x13a             # anim 1 at 314 (0x50bfa5)
const LIFE := 4                   # 0x50bfb9
const SPEED := 0x14               # 0x50bffb
# FUN_0050bd70's hand-over: FUN_0050beb0(thing, 4, anim 1, +0x33 + 4), whose
# `+0x6c = life - 1` (0x50bf49).
const TAIL_LIFE := 4
const TAIL_SPRITE_STEP := 4

# FUN_0050ccd0's defaults (0x50ccd3..0x50ccec), taken with no argument record.
const BURST_COUNT := 0x20
const BURST_LIFT := 0x5a          # `add [ebx+0x41], cx` at 0x50cd41, before the loop
const BURST_SPEED := 0x3c
const BURST_LIFE_MOD := 2         # +0x6c = rand % 2 + 1 (0x50cd89..0x50cdc1)
const BURST_EMITTER_LIFE := 2     # the emitter's own +0x6c, model 8 (draws nothing)


# The engine LCG on a stream {"seed": int} (DebrisFlight.rand).
static func rand(s: Dictionary) -> int:
	return Flight.rand(s)


# FUN_0050bf60 on a thing the generic create has just zeroed, at engine point
# (x, y, z). Its one visual-RNG draw (`rand % 24 + 8`, 0x50bfc2) is never
# stored, so it is not taken here.
static func create(w, x: int, y: int, z: int) -> Dictionary:
	x &= 0xffff
	y &= 0xffff
	var zz := Phys.s16(z)
	var g := Phys.ground_at(w, x, y)
	if zz < g:
		zz = g
	return {"x": x, "y": y, "z": zz, "vx": 0, "vy": 0, "vz": 0,
		"heading": 0, "climb": 0, "speed": SPEED, "life": LIFE,
		"model": MODEL_FLY, "sprite": SPRITE, "mc": MC10, "float": true,
		"air": false, "held": false, "pre": false, "phys": false}


# FUN_0050ccd0 with no argument record, at the emitter's point: 32 pieces at
# z + 0x5a (each then raised to the ground by its create), and per piece
# three game-RNG draws in this order: the life, r1, r2 — `+0x59 = r1 & 0x7ff`,
# `+0x57 = r2 & 0x7ff` (0x50ce48..0x50ce58).
# `game_rand` (People.rand, the game stream) replaces the stream in `s` when
# given: the engine takes these 96 draws from the game RNG.
static func burst(s: Dictionary, w, x: int, y: int, z: int,
		game_rand: Callable = Callable()) -> Array:
	var pz := Phys.s16(z + BURST_LIFT)
	var out: Array = []
	var g := game_rand.is_valid()
	for k in range(BURST_COUNT):
		var p := create(w, x, y, pz)
		p["life"] = int((int(game_rand.call()) if g else rand(s)) % BURST_LIFE_MOD) + 1
		p["speed"] = BURST_SPEED
		var r1: int = int(game_rand.call()) if g else rand(s)
		var r2: int = int(game_rand.call()) if g else rand(s)
		p["heading"] = r2 & 0x7ff
		p["climb"] = r1 & 0x7ff
		out.append(p)
	return out


# One think of FUN_0050a750 on a 7/3 thing. True when it deleted the thing.
static func think(w, d: Dictionary) -> bool:
	Flight.step(w, d)
	var l := int(d["life"])
	if int(d["model"]) == MODEL_FLY:
		if l < 0:                                  # `jl` at 0x50bd85: never hands over
			return false
		l = Phys.s16(l - 1)
		d["life"] = l
		if l <= 0:
			# FUN_0050beb0: model 4, the animation restarted on the next
			# record (anim 1 again: the tint byte -16 is under -15), life 3.
			d["model"] = MODEL_TAIL
			d["sprite"] = int(d["sprite"]) + TAIL_SPRITE_STEP
			d["life"] = TAIL_LIFE - 1
		return false
	l = Phys.s16(l - 1)                            # 0x50a7a6..0x50a7bd
	d["life"] = l
	return l <= 0


# The whole flight as drawn: index 0 is the turn it was made (its first think
# is the next turn), then one entry per think that did not delete it —
# [x, y, z, model, sprite]. A model-3 piece whose life starts negative never
# hands over; `cap` bounds such a path.
static func path(w, d: Dictionary, cap := 64) -> Array:
	var out: Array = [[int(d["x"]), int(d["y"]), int(d["z"]), int(d["model"]),
		int(d["sprite"])]]
	for k in range(cap):
		if think(w, d):
			break
		out.append([int(d["x"]), int(d["y"]), int(d["z"]), int(d["model"]),
			int(d["sprite"])])
	return out
