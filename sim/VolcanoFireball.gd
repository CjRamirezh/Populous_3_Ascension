extends RefCounted
#
# A VOLCANO FIREBALL — shot thing 8/7 (small) or 8/8 (big) — in engine units.
#
# Decoded 2026-10-22 from D3DPopTB.exe (docs/engine/spells.md "Volcano
# FIREBALLS") and held, spawn + create + every turn, by the `volcano_fireball`
# oracle fixture (tools/oracle_cases.py case_volcano_fireball, tests/run_tests.gd
# _oracle_volcano_fireball_bad).
#
#   spawn    the Volcano's think 0x50e353..0x50e48b, phase (ebp) 35..70 (the
#            cone block only runs to 59): a polar point from two draws, then a
#            branch draw: `& 7` < 2 -> a count draw, `& 7` small shots;
#            2..3 -> ONE big shot raised 100 after its create; else none.
#   create   FUN_004bc500 (shot create cases 7 and 8): speed, bearing, climb —
#            three more draws, in that order.
#   step     FUN_004bc660 (model 7): sub-state 0 -> 1 and fly; 1: gravity 32,
#            move, land when below the ground (snapped to it), else four trail
#            puffs; a landing makes its four effects THE SAME turn and the shot
#            is deleted on the next (sub-state 2).
#
# The RNG is the GAME'S stream, passed as a Dictionary {"seed": int}. Nothing
# after the create draws from it: none of the effect creates the step makes
# (7/1, 7/3, 7/5, 7/62, 7/63, 7/66) touches the seed (run in the oracle).

const Flight = preload("res://sim/DebrisFlight.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

const SUB_SMALL := 7
const SUB_BIG := 8

const PHASE_FIRST := 35            # `cmp ebp, 0x23 ; jl` at 0x50e353
const PHASE_LAST := 70             # `cmp ebp, 0x46 ; jg` at 0x50e35c
const JITTER_MASK := 0x7f          # (r1 & 0x7f) * 2 units, 0x50e3c6
const SMALL_BELOW := 2             # (r3 & 7) < 2: a volley of small ones
const BIG_BELOW := 4               # (r3 & 7) < 4: one big one
const COUNT_MASK := 7              # r4 & 7 small shots (0 is none)
const BIG_LIFT := 100              # `add word [eax+0x41], 0x64` at 0x50e48b

const SPEED_MIN := 0x60            # (rand & 0x7f) + 0x60, 0x4bc589
const CLIMB_MIN := 0x100           # (rand & 0x7f) + 0x100, 0x4bc63e
const GRAVITY := 0x20              # `sub cx, 0x20` at 0x4bc696
const TRAIL := 4                   # `mov ebx, 4` at 0x4bc72a
const TRAIL_DROP := 0x10           # `sub ebp, 0x10` at 0x4bc7ce
const TRAIL_SPRITE_STEP := 4       # `add di, 4` at 0x4bc7ca (big trail only)

const SPRITE_SMALL := 0x460        # 1120, anim 0x1d (4 frames, tint 15)
const SPRITE_BIG := 0x4e0          # 1248, anim 0x1d
const SND_CREATE := 0xbc           # FUN_0048a050(shot, 0xbc, 0), 0x4bc646

# Effect subtypes the step creates (type 7).
const FX_SHOCK := 1                # the Blast shockwave, FUN_0050b6f0'd
const FX_SMOKE := 3                # small: trail + landing puff (sprites 314..)
const FX_BURN := 5                 # BURN_CELL_OBSTACLES
const FX_BURST_SMALL := 0x3e       # 62: 14-frame burst 1180.., light, sound 0xb2
const FX_BURST_BIG := 0x3f         # 63: 16-frame burst 1194.., light, sound 0xb2
const FX_CLOUD := 0x42             # 66: big: trail + landing cloud (1224..)

# FUN_0050b6f0(e, 3, 2, 5, 0x62, 0x8c, 1, 1) at 0x4bc846: life 3, radius 2 ->
# 5 (step 2), R = 5 << 8, lift 0x62, push 0x8c, friends 1, CENTRE STUN 1 — the
# effect-1 create's own defaults with `+0x7d = 1`, i.e. Blast's effect 78.
const SHOCK := {"life": 3, "r": 2, "rmax": 5, "up": 0x62, "lateral": 0x8c,
	"step": 2, "friends": 1, "stun_centre": 1, "R": 5 << 8}


static func rand(s: Dictionary) -> int:
	return Flight.rand(s)


static func _sw(v: int) -> int:
	return Phys.s16(v)


# The volcano's block, one turn. (vx, vy, vz) is the volcano's own point
# (+0x3d/+0x3f/+0x41), `phase` the handler's ebp. Returns the shots CREATED,
# in creation order (each one's three create draws already taken).
# `s["block"]` is left holding the seed after the block's OWN draws.
static func spawn(s: Dictionary, vx: int, vy: int, vz: int, phase: int,
		owner: int) -> Array:
	var out: Array = []
	s["block"] = int(s["seed"])
	if phase < PHASE_FIRST or phase > PHASE_LAST:
		return out
	var r1 := rand(s)
	var r2 := rand(s)
	var p := Phys.move(vx, vy, r2 & 0x7ff, (r1 & JITTER_MASK) * 2)
	var r3 := rand(s) & 7
	s["block"] = int(s["seed"])
	if r3 < SMALL_BELOW:
		var n := rand(s) & COUNT_MASK
		s["block"] = int(s["seed"])
		for i in range(n):
			out.append(create(s, SUB_SMALL, owner, p.x, p.y, vz))
	elif r3 < BIG_BELOW:
		var d := create(s, SUB_BIG, owner, p.x, p.y, vz)
		d["z"] = _sw(int(d["z"]) + BIG_LIFT)
		out.append(d)
	return out


# FUN_004bc500.
static func create(s: Dictionary, sub: int, owner: int, x: int, y: int,
		z: int) -> Dictionary:
	var d := {"sub": sub, "owner": owner, "x": x & 0xffff, "y": y & 0xffff,
		"z": _sw(z), "state": 0, "gone": false, "landed": false,
		"sprite": SPRITE_SMALL if sub == SUB_SMALL else SPRITE_BIG}
	var speed := (rand(s) & 0x7f) + SPEED_MIN
	var h := rand(s) & 0x7ff
	d["speed"] = speed
	d["heading"] = h
	d["vx"] = _sw((Phys.sin16(h) * speed) >> 16)
	d["vy"] = _sw((Phys.cos16(h) * speed) >> 16)
	d["vz"] = _sw((rand(s) & 0x7f) + CLIMB_MIN)
	d["seed"] = int(s["seed"])            # the stream after this create
	return d


# FUN_004bc660 for one shot, one turn. Returns the effects it created, each a
# Dictionary {sub, owner, x, y, z, sprite_add, life (-1 = the create's own),
# f400000, f100} — plus "shock" (the FUN_0050b6f0 parameters) on the 7/1.
# `d["gone"]` is set on the turn the shot deletes itself.
static func step(w, d: Dictionary) -> Array:
	var out: Array = []
	match int(d["state"]):
		0, 1:
			d["state"] = 1
		2:
			d["gone"] = true
			return out
		_:
			return out
	var vz := _sw(int(d["vz"]) - GRAVITY)
	d["vz"] = vz
	var nx := (int(d["x"]) + int(d["vx"])) & 0xffff
	var ny := (int(d["y"]) + int(d["vy"])) & 0xffff
	var nz := _sw(int(d["z"]) + vz)
	var g := _sw(Phys.ground_at(w, nx, ny))
	var landed := false
	if nz < g:
		nz = g
		landed = true
		d["state"] = 2
	d["x"] = nx
	d["y"] = ny
	d["z"] = nz
	var owner := int(d["owner"])
	var small := int(d["sub"]) == SUB_SMALL
	if landed:
		d["landed"] = true
		out.append(_fx(FX_BURN, 0, nx, ny, nz, 0, -1, false, false))
		out.append(_fx(FX_SMOKE if small else FX_CLOUD, 0, nx, ny, nz, 0, -1, true, false))
		var sh := _fx(FX_SHOCK, owner, nx, ny, nz, 0, -1, false, false)
		sh["shock"] = SHOCK.duplicate()
		out.append(sh)
		out.append(_fx(FX_BURST_SMALL if small else FX_BURST_BIG, 0, nx, ny, nz,
			0, -1, true, false))
		return out
	# The trail: each puff steps back half the velocity (signed, truncating —
	# cdq ; sub ; sar 1) from the last, and its z by -vz/2 - 16k cumulatively.
	var hx := int(d["vx"]) / 2
	var hy := int(d["vy"]) / 2
	var dz := -(vz / 2)
	var px := nx
	var py := ny
	var pz := nz
	for k in range(TRAIL):
		pz = _sw(pz + dz)
		px = (px - hx) & 0xffff
		py = (py - hy) & 0xffff
		if small:
			out.append(_fx(FX_SMOKE, owner, px, py, pz, 0, 0, false, true))
		else:
			out.append(_fx(FX_CLOUD, owner, px, py, pz, TRAIL_SPRITE_STEP * k, 0,
				true, true))
		dz -= TRAIL_DROP
	return out


static func _fx(sub: int, owner: int, x: int, y: int, z: int, sprite_add: int,
		life: int, f400000: bool, f100: bool) -> Dictionary:
	return {"sub": sub, "owner": owner, "x": x, "y": y, "z": z,
		"sprite_add": sprite_add, "life": life, "f400000": f400000, "f100": f100}
