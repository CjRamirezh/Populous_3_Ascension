extends RefCounted
#
# The eased camera flight: FUN_00417d80 (the plan) and FUN_00418270 (the step
# the frame loop runs once per DRAWN frame). Decoded in
# docs/engine/decodes/camera_flight.md and held case for case to the exe's own
# execution by test_oracle_camera_flight (gamedata/oracle/camera_flight.json,
# 1,400 whole flights: the six plan words and the camera after EVERY frame).
#
# Integers only. The camera is [x, y, bearing] in ENGINE units: x and y are
# words (0..0xffff, 512 per cell), the bearing 0..0x7ff. `plan` returns the
# flight state, `step` advances it one frame and returns true when it landed.
#
# CLOCK: the original steps this per drawn frame (DrawFrameRateLimit, default
# 40, Ascension 60), so callers step it on DrawClock.period_s(); STEP_SECONDS
# is the 40 fps period, kept for the tests.

const EnginePhysics = preload("res://sim/EnginePhysics.gd")

const STEP_SECONDS := 0.025

# 0x59bbd0 / 0x59bbd8, percent, rescaled once at 0x417dfa to 4.12 fixed point
# (w << 12) / 100 - positive, so a floor.
const ACC_PCT := [6, 25, 65, 90]
const DEC_PCT := [100, 95, 85, 60, 45, 25, 12, 10, 6, 4, 2]


static func _acc(i: int) -> int:
	return ((ACC_PCT[i] as int) << 12) / 100


static func _dec(i: int) -> int:
	return ((DEC_PCT[i] as int) << 12) / 100


# cdq / and edx,0xfff / add / sar 12: a TRUNCATING divide by 4096.
static func t12(v: int) -> int:
	return -((-v) >> 12) if v < 0 else v >> 12


static func _s16(v: int) -> int:
	return EnginePhysics.s16(v)


static func _sums(m: int) -> Vector2i:
	var a := 0
	var d := 0
	for i in 4:
		a += t12(_acc(i) * m)
	for i in 11:
		d += t12(_dec(i) * m)
	return Vector2i(a, d)


# GDScript's / on ints truncates toward zero, which is the engine's idiv.
static func _tdiv(a: int, b: int) -> int:
	return a / b


# FUN_004503f0: the torus distance, isqrt of the squared wrapped deltas.
static func dist(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := absi(_s16(bx) - _s16(ax))
	var dy := absi(_s16(by) - _s16(ay))
	if dx > 0x8000:
		dx = 0x10000 - dx
	if dy > 0x8000:
		dy = 0x10000 - dy
	return _isqrt(dx * dx + dy * dy)


static func _isqrt(n: int) -> int:
	if n <= 0:
		return 0
	var r := int(sqrt(float(n)))
	while r > 0 and r * r > n:
		r -= 1
	while (r + 1) * (r + 1) <= n:
		r += 1
	return r


# FUN_004e9b70: |difference| the short way round, 0..0x400.
static func adiff(a: int, b: int) -> int:
	var d := absi(_s16(a) - _s16(b))
	return 0x800 - d if d > 0x400 else d


# FUN_004e9ba0: its sign, -1 / 0 / +1.
static func asign(a: int, b: int) -> int:
	var d := _s16(a) - _s16(b)
	if d == 0:
		return 0
	if absi(d) > 0x400:
		d = d + 0x800 if d < 0 else d - 0x800
	return -1 if d < 0 else 1


# FUN_00417d80(pos, angle). `angle` is the raw word: 0xffff (negative as a
# s16) keeps the camera's bearing.
static func plan(cx: int, cy: int, cb: int, tx: int, ty: int, angle: int) -> Dictionary:
	var tb := angle & 0xffff if _s16(angle) >= 0 else cb
	var D := dist(tx, ty, cx, cy)
	var ad := adiff(tb, cb)
	var asg := asign(tb, cb)
	var S := 0x100 if D <= 0x800 else (0x300 if D <= 0x1800 else (0x600 if D <= 0x3800 else 0x800))
	var sm := _sums(S)
	var A := sm.x
	var Dc := sm.y
	if A + Dc > D and S > 0:
		while true:
			sm = _sums(S)
			A = sm.x
			Dc = sm.y
			if A + Dc < D:
				break
			S -= 16
			if S <= 0:
				break
	var cr := _tdiv(D - Dc - A, S) if S != 0 else 0
	var B := 0x5b
	sm = _sums(B)
	var Ca := sm.x
	var Da := sm.y
	if Ca + Da > ad:
		while true:
			sm = _sums(B)
			Ca = sm.x
			Da = sm.y
			if Ca + Da < ad:
				break
			B -= 4
			if B <= 0:
				break
	var ca := _tdiv(ad - Da - Ca, B) if B != 0 else 0
	var N := cr if cr > ca else ca
	if cr != 0 and N != cr:
		var acc := N * S
		while true:
			sm = _sums(S)
			A = sm.x
			Dc = sm.y
			if A + Dc + acc > D:
				S = maxi(S - 16, 0)
				break
			S += 16
			acc += N * 16
	if ca != 0 and N != ca:
		var acc2 := N * B
		while true:
			sm = _sums(B)
			Ca = sm.x
			Da = sm.y
			if Ca + Da + acc2 > ad:
				B = maxi(B - 4, 0)
				break
			B += 4
			acc2 += N * 4
	return {"tx": tx, "ty": ty, "tb": tb,
		"acc": _s16(A), "dec": _s16(Dc), "aacc": _s16(Ca * asg), "adec": _s16(Da * asg),
		"S": _s16(S), "B": _s16(B * asg),
		"phase": 0, "sub": 0, "pi": 0, "ai": 0, "pc": 0, "ac": 0,
		"ps": [], "as": [], "active": true}


# Does a new request match the running flight (FUN_00417ca0 then skips the
# re-plan)? Target and the resolved bearing.
static func same_request(st: Dictionary, tx: int, ty: int, cb: int, angle: int) -> bool:
	if st.is_empty() or not bool(st["active"]):
		return false
	var tb := angle & 0xffff if _s16(angle) >= 0 else cb
	return int(st["tx"]) == tx and int(st["ty"]) == ty and int(st["tb"]) == tb


# One FUN_00418270. `cam` = [x, y, bearing], moved in place. `world_view`
# ([0x89c6c1] == 2) snaps at once. Returns true on the frame it landed.
static func step(st: Dictionary, cam: Array, world_view := false) -> bool:
	if not bool(st["active"]):
		return false
	var D := dist(int(st["tx"]), int(st["ty"]), int(cam[0]), int(cam[1]))
	if D < 4:
		D = 0
	var dx := (int(st["tx"]) - int(cam[0])) & 0xffff
	var dy := (int(st["ty"]) - int(cam[1])) & 0xffff
	if dx >= 0x8000:
		dx -= 0x10000
	if dy >= 0x8000:
		dy -= 0x10000
	var head := EnginePhysics.atan_engine(dx, -dy) & 0x7ff
	var ad := adiff(int(st["tb"]), int(cam[2]))
	var asg := asign(int(st["tb"]), int(cam[2]))
	var ps := 0
	var as_ := 0
	var done := world_view
	if not done:
		if int(st["phase"]) == 0:
			var a := _acc(int(st["sub"]))
			ps = t12(int(st["S"]) * a)
			as_ = t12(int(st["B"]) * a)
			st["sub"] = int(st["sub"]) + 1
			if int(st["sub"]) >= 4:
				st["sub"] = 0
				st["phase"] = 1
		else:
			if int(st["sub"]) == 0:
				_build(st, D, ad, asg)
			st["sub"] = (int(st["sub"]) + 1) & 0xff
			var res := []
			for ch in [["ps", "pi", "pc"], ["as", "ai", "ac"]]:
				var t: Array = st[ch[0]]
				var ik: String = ch[1]
				var ck: String = ch[2]
				if int((t[int(st[ik])] as Array)[1]) == 0:
					while int(st[ik]) < 10:
						st[ik] = int(st[ik]) + 1
						if int((t[int(st[ik])] as Array)[1]) != 0:
							break
				res.append(int((t[int(st[ik])] as Array)[0]))
				st[ck] = (int(st[ck]) + 1) & 0xff
				var c8 := int(st[ck])
				if c8 >= 0x80:
					c8 -= 0x100
				if int((t[int(st[ik])] as Array)[1]) <= c8:
					st[ck] = 0
					if int(st[ik]) < 10:
						st[ik] = int(st[ik]) + 1
			ps = res[0]
			as_ = res[1]
		var pos_ok := false
		var ang_ok := false
		if ps > D:
			ps = D
			if D <= 4:
				pos_ok = true
		if ad < absi(as_):
			as_ = asg * ad
			if absi(as_) <= 2:
				ang_ok = true
		done = (ps == 0 and as_ == 0) or (pos_ok and ang_ok)
		if not done:
			if _s16(ps) != 0:
				var m := EnginePhysics.move(int(cam[0]), int(cam[1]), head, _s16(ps))
				cam[0] = m.x
				cam[1] = m.y
			if as_ != 0:
				cam[2] = (int(cam[2]) + as_) & 0x7ff
			return false
	st["active"] = false
	if int(st["aacc"]) == 0 and int(st["adec"]) == 0:
		st["tb"] = cam[2]
	cam[0] = int(st["tx"])
	cam[1] = int(st["ty"])
	if _s16(int(st["tb"])) >= 0:
		cam[2] = int(st["tb"]) & 0xffff
	return true


# The deceleration schedules, rebuilt from what is LEFT (phase 1, sub 0, and
# again every 256th phase-1 frame).
static func _build(st: Dictionary, D: int, ad: int, asg: int) -> void:
	var zero: Array = []
	for i in 11:
		zero.append([0, 0])
	st["ps"] = zero.duplicate(true)
	st["as"] = zero.duplicate(true)
	if int(st["S"]) != 0:
		var rem := D
		var budget := int(st["dec"])
		var out: Array = []
		for i in 11:
			var stp := maxi(t12(_dec(i) * int(st["S"])), 4)
			var n := 0
			while rem > 0 and rem - budget >= stp:
				n += 1
				rem -= stp
			out.append([_s16(stp), _s16(n)])
			budget -= stp
		st["ps"] = out
	if int(st["B"]) != 0:
		var m := absi(int(st["B"]))
		var rem2 := ad
		var budget2 := absi(int(st["adec"]))
		var out2: Array = []
		for i in 11:
			var stp2 := maxi(t12(_dec(i) * m), 2)
			var n2 := 0
			while rem2 > 0 and rem2 - budget2 >= stp2:
				n2 += 1
				rem2 -= stp2
			budget2 -= stp2
			out2.append([_s16(stp2 * asg), _s16(n2)])
		st["as"] = out2
	st["pi"] = 0
	st["ai"] = 0
	st["pc"] = 0
	st["ac"] = 0
