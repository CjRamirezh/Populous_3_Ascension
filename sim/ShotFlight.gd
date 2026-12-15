extends RefCounted
#
# THE MODEL-4 FIREBALL, TURN BY TURN, IN THE ENGINE'S OWN ARITHMETIC
# (FUN_004bb440; docs/engine/spell-shot.md "The companions of a model-4
# fireball", coverage-survey row 13). Held turn for turn to the `shot_trail`
# oracle (tools/oracle_cases.py case_shot_trail), which runs the exe's create
# FUN_004bb350 and this per-turn in Unicorn.
#
# Two shots run it: the Blast fireball (`+0x6e` = 1, the SPARK SPRAY) and the
# Firestorm meteor (`+0x6e` = 2, the FIRESTORM_SMOKE companion, speed 0xfa).
# Everything is in ENGINE units and the ENGINE frame: x, y are 16-bit words on
# the torus (cell c spans c*512 .. c*512+511), z a signed word, the ground
# FUN_0044e940 (EnginePhysics.ground_at). Grid arithmetic only, so the headless
# suite can hold it.
#
# The state (a Dictionary, saved with whoever owns it):
#   phase   +0x2d: 0 before the first turn, 1 in flight, 2 landed (parked on
#           the destination for one turn), then `gone`
#   pos     the head +0x3d..; prev = last turn's (for the draw)
#   start   +0x70 (phase 0 moves the head here), dest +0x76
#   speed   +0x5f, spacing +0x6c (0x50), count +0x6a (4), flags +0x6e
#   trail   four elements (effect 7/10, sprites 0x464 + i): {pos, dead} or null
#   comp    the companion (effect 7/0x4f) {pos, dead} or null
#           (each element and the companion also carry `prev`, where the draw
#           starts its glide from: not engine state, the draw's convenience)
#   yaw / pitch   this turn's step angles (the trail hangs along them)
#
# turn() returns what the turn made, for the caller to draw:
#   {"sparks": [Vector3i...] (effect 7/3, life 0), "arrived": bool (the
#    arrival spawn 0x4bb290 runs this turn), "gone": bool, "light": bool and "light_el" (the
#    light was hung on trail element 0 this turn)}

const EnginePhysics = preload("res://sim/EnginePhysics.gd")
const SpellRange = preload("res://sim/SpellRange.gd")

const MODEL := 4
const SPRITE_HEAD := 0x460 + 3            # FUN_004ee700(+0x33, 0x28, 0x460); add 3 (0x4bb3a5)
const SPRITE_TRAIL := 0x464               # + i (0x4bb4f3)
const SPEED := 0x3e8                      # 0x4bb393
const COUNT := 4                          # 0x4bb39f, and clamped 0..4 at 0x4bb4b5
const SPACING := 0x50                     # 0x4bb3cb
const ARRIVE := 0x408                     # the per-axis box, 0x4bb589
const FLAG_SPARKS := 1                    # +0x6e & 1: the spark spray (0x4bb7d3)
const FLAG_COMPANION := 2                 # +0x6e & 2: the 7/0x4f companion (0x4bb54f)
const FLAG_HOMING := 4                    # +0x6e & 4: home on +0x98 (0x4bae35)
const BLAST_FLAGS := FLAG_SPARKS          # the create's `or byte [+0x6e], 1` (0x4bb426)
const METEOR_FLAGS := FLAG_COMPANION      # 0x5117c4..0x5117d2: & ~1, | 2
const METEOR_SPEED := 0xfa                # 0x51174c
const SPARK_EFFECT := 3                   # effect 7/3, the dust puff
const COMPANION_EFFECT := 0x4f            # FIRESTORM_SMOKE
const SPARKS := 4                         # `cmp ebx, 4 ; jl` (0x4bb8e6)


static func make(start: Vector3i, dest: Vector3i, flags: int, speed := SPEED) -> Dictionary:
	return {"phase": 0, "pos": start, "prev": start, "start": start, "dest": dest,
		"speed": speed, "spacing": SPACING, "count": COUNT, "flags": flags,
		"trail": [null, null, null, null], "comp": null, "yaw": 0, "pitch": 0,
		"gone": false}


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# FUN_004e6ac0(pos, yaw, pitch, step): the vertical takes cos(pitch) of HALF
# the step (`sar ebx, 1`), the horizontal sin(pitch) of all of it, every
# product shifted arithmetically; nothing moves sideways when that is 0.
static func step6(p: Vector3i, yaw: int, pitch: int, step: int) -> Vector3i:
	if step == 0:
		return p
	var a := pitch & 0x7ff
	var z := _s16(p.z + ((EnginePhysics.cos16(a) * (step >> 1)) >> 16))
	var h := (EnginePhysics.sin16(a) * step) >> 16
	if h == 0:
		return Vector3i(p.x, p.y, z)
	var b := yaw & 0x7ff
	return Vector3i((p.x + ((EnginePhysics.sin16(b) * h) >> 16)) & 0xffff,
		(p.y + ((EnginePhysics.cos16(b) * h) >> 16)) & 0xffff, z)


# FUN_00450520(a, b): the 3D distance, x and y folded across the torus
# (`|d| > 0x8000 -> 0x10000 - |d|`), z not, isqrt of the squared sum.
static func dist3(a: Vector3i, b: Vector3i) -> int:
	var dx := absi(_s16(b.x) - _s16(a.x))
	var dy := absi(_s16(b.y) - _s16(a.y))
	if dx > 0x8000:
		dx = 0x10000 - dx
	if dy > 0x8000:
		dy = 0x10000 - dy
	var dz := _s16(b.z) - _s16(a.z)
	return SpellRange.isqrt((dx * dx + dy * dy + dz * dz) & 0xffffffff)


static func _alive(e) -> bool:
	return e != null and not bool(e["dead"])


# One turn of FUN_004bb440. `ground` is Callable(x, y) -> FUN_0044e940; `rng`
# Callable() -> the engine RNG's whole rotated word (drawn only by the spark
# spray, two per spark, x first).
static func turn(st: Dictionary, ground: Callable, rng: Callable) -> Dictionary:
	var out := {"sparks": [], "arrived": false, "gone": false, "light": false, "light_el": -1}
	if bool(st["gone"]):
		return out
	st["prev"] = st["pos"]
	var ph := int(st["phase"])
	if ph == 2:
		# 0x4bb615: the destroy flag, then 0x4bba09 deletes the shot.
		st["gone"] = true
		out["gone"] = true
		return out
	if ph > 2:
		return out                  # unreachable: phase 2 always deletes
	if ph == 0:
		# 0x4bb494: phase 1, move to the start, +0x14 |= 0x100, the trail (count
		# clamped 0..4) with the light on its first element, the companion.
		st["phase"] = 1
		st["pos"] = st["start"]
		st["count"] = clampi(int(st["count"]), 0, COUNT)
		var tr: Array = st["trail"]
		for i in range(int(st["count"])):
			tr[i] = {"pos": st["pos"], "dead": false}
			if i == 0:
				out["light"] = true
				out["light_el"] = i         # the element that owns it (0x4bb533)
		if int(st["flags"]) & FLAG_COMPANION:
			st["comp"] = {"pos": st["pos"], "dead": false}
	var pos: Vector3i = st["pos"]
	var dest: Vector3i = st["dest"]
	var step := _s16(int(st["speed"]))
	var arrived := false
	# 0x4bb578: the box on the raw signed words (no torus fold), then the 3D
	# distance against the step.
	if absi(EnginePhysics.fx(dest.x) - EnginePhysics.fx(pos.x)) < ARRIVE and absi(_s16(dest.z) - _s16(pos.z)) < ARRIVE \
			and absi(EnginePhysics.fy(dest.y) - EnginePhysics.fy(pos.y)) < ARRIVE:
		var d := dist3(dest, pos)
		if d < step:
			step = d
			arrived = true
			st["phase"] = int(st["phase"]) + 1
	var np: Vector3i
	if not arrived:
		# 0x4bb5e7: yaw = atan(dx, -dy), pitch = atan(max(|dx|,|dy|), -2dz).
		var dx := _s16(dest.x - pos.x)
		var dy := _s16(dest.y - pos.y)
		var dz2 := 2 * (_s16(dest.z) - _s16(pos.z))
		var cheb := maxi(absi(dx), absi(dy))
		st["yaw"] = EnginePhysics.atan_engine(dx, -dy) & 0x7ff
		st["pitch"] = EnginePhysics.atan_engine(cheb, -dz2) & 0x7ff
		np = step6(pos, int(st["yaw"]), int(st["pitch"]), step)
	else:
		np = dest                   # 0x4bb6be: the destination itself
	# 0x4bb6ce: never under the ground, the arrival point included.
	var g := int(ground.call(np.x, np.y))
	if _s16(np.z) < g:
		np = Vector3i(np.x, np.y, g)
	st["pos"] = np
	var tr: Array = st["trail"]
	if arrived:
		# 0x4bb96a: the arrival spawn, then the companion slots and the trail die.
		out["arrived"] = true
		if st["comp"] != null:
			st["comp"]["dead"] = true
		for i in range(tr.size()):
			if tr[i] != null:
				tr[i]["dead"] = true
		return out
	var travelled := dist3(np, st["start"])
	var edi := 0
	var spacing := int(st["spacing"])
	var last: Vector3i = np
	var yaw := int(st["yaw"])
	var pitch := int(st["pitch"])
	for i in range(int(st["count"])):
		if not _alive(tr[i]):
			continue
		tr[i]["prev"] = tr[i]["pos"]        # for the draw (below)
		edi += spacing
		last = step6(np, yaw, pitch, -(i + 1) * spacing)
		if edi < travelled:
			tr[i]["pos"] = last
	# Not on the phase-0 turn: its `push eax ; ... mov dword [esp+0x30], 0`
	# (0x4bb499/0x4bb49d) clears the frame's spray flag [esp+0x2c], which every
	# other turn enters as 1 (0x4bb455).
	if int(st["flags"]) & FLAG_SPARKS and ph != 0:
		for k in range(1, SPARKS + 1):
			edi += 2 * spacing
			var p := step6(last, yaw, pitch, -2 * k * spacing)
			if edi < travelled:
				var r1 := int(rng.call())
				p.x = (p.x + 8 - (r1 & 15)) & 0xffff
				var r2 := int(rng.call())
				p.y = (p.y + 8 - (r2 & 15)) & 0xffff
				(out["sparks"] as Array).append(p)
	if int(st["flags"]) & FLAG_COMPANION and _alive(st["comp"]):
		st["comp"]["pos"] = last
		# 0x4bb956: it takes the HEAD's move delta, so it is drawn gliding in
		# step with the head (the draw's `pos - vel + vel * frac`, 0x46f08a).
		st["comp"]["prev"] = Vector3i((last.x - _s16(np.x - pos.x)) & 0xffff,
			(last.y - _s16(np.y - pos.y)) & 0xffff, last.z - (_s16(np.z) - _s16(pos.z)))
	return out


# =============================================================================
# THE BOLT — shot models 1 and 2, FUN_004baf00, in the engine's own arithmetic
# =============================================================================
#
# Every spell but Blast, the no-shaman cast (subtype 2) and the reincarnation
# rite's stone bolt fly this (docs/engine/spell-shot.md "Subtype 1 — the
# Lightning bolt", "When a shot moves"). Held turn for turn, RNG included, to
# the `shot_bolt` oracle (tools/oracle_cases.py case_shot_bolt). One game turn:
#
#   phase 0 (0x4baf20): phase 1, the head straight onto the start (+0x70, no
#       relink), spacing +0x6c = +0x5f idiv +0x6a (1400 / 20 = 70)
#   for i in 0 .. count-1, while not arrived (0x4baf5f):
#       +0x9a++                                              0x4baf6a
#       x = head.x + 8 - (rand() & 15)                       0x4baf71..0x4bafb2
#       y = head.y + 8 - (rand() & 15)  (z = head.z)         0x4bafc4..0x4bb007
#       spark = create(7, 4, owner, (x, y, z)); +0x6c = +0x7f  0x4bb016
#       if |dest - head| < 0x6c on x, z and y (raw signed words): arrived
#       else head = step6(head, yaw, pitch, spacing)          0x4bb0f4..0x4bb11f
#   if arrived: the arrival spawn 0x4bb290, then the delete    0x4bb140
#
# The two draws are the GAME RNG [0x89d178], x first, before the spark's
# create; the spark is made at the head BEFORE that sub-step's arrival test, so
# an arriving bolt's last spark sits at the head, not on the destination. No
# ground clamp on the head (the spark's own create raises the spark,
# 0x50c39e). The step is the fireball's: yaw = atan(dx, -dy), pitch =
# atan(max(|dx|,|dy|), -2dz) on 16-bit-folded deltas.
#
# State: {phase, pos, prev, start, dest, speed (+0x5f), count (+0x6a),
# spacing (+0x6c), n9a (+0x9a), gone}. turn_bolt returns
# {"sparks": [Vector3i ...] (the jittered create points, before the create's
# ground clamp), "arrived": bool} — `arrived` is also the turn the shot is
# deleted.

const BOLT_SPEED := 0x578                 # 0x4bab3a
const BOLT_COUNT := 0x14                  # 0x4bab55
const BOLT_ARRIVE := 0x6c                 # 0x4bb04b / 0x4bb05f / 0x4bb073
const BOLT_SPARK_EFFECT := 4              # create(7, 4, ...) at 0x4bb016
const BOLT_SPARK_LIFE := 4                # +0x7f = 4 (0x4bab36); the rite writes 0


static func make_bolt(start: Vector3i, dest: Vector3i, speed := BOLT_SPEED,
		count := BOLT_COUNT) -> Dictionary:
	return {"phase": 0, "pos": start, "prev": start, "start": start, "dest": dest,
		"speed": speed, "count": count, "spacing": 0, "n9a": 0, "gone": false}


static func turn_bolt(st: Dictionary, rng: Callable) -> Dictionary:
	var out := {"sparks": [], "arrived": false}
	if bool(st["gone"]):
		return out
	st["prev"] = st["pos"]
	if int(st["phase"]) == 0:
		st["phase"] = 1
		st["pos"] = st["start"]
		# `cwd ; idiv word [+0x6a]`: signed, truncating toward zero.
		var c := _s16(int(st["count"]))
		@warning_ignore("integer_division")
		st["spacing"] = _s16(_s16(int(st["speed"])) / c) if c != 0 else 0
	var dest: Vector3i = st["dest"]
	var arrived := false
	var n := _s16(int(st["count"]))
	var i := 0
	while i < n and not arrived:
		st["n9a"] = (int(st["n9a"]) + 1) & 0xffff
		var p: Vector3i = st["pos"]
		var r1 := int(rng.call())
		var r2 := int(rng.call())
		(out["sparks"] as Array).append(Vector3i((p.x + 8 - (r1 & 15)) & 0xffff,
			(p.y + 8 - (r2 & 15)) & 0xffff, p.z))
		if absi(EnginePhysics.fx(dest.x) - EnginePhysics.fx(p.x)) < BOLT_ARRIVE \
				and absi(_s16(dest.z) - _s16(p.z)) < BOLT_ARRIVE \
				and absi(EnginePhysics.fy(dest.y) - EnginePhysics.fy(p.y)) < BOLT_ARRIVE:
			arrived = true
		else:
			var dx := _s16(dest.x - p.x)
			var dy := _s16(dest.y - p.y)
			var dz2 := 2 * (_s16(dest.z) - _s16(p.z))
			var yaw := EnginePhysics.atan_engine(dx, -dy) & 0x7ff
			var pitch := EnginePhysics.atan_engine(maxi(absi(dx), absi(dy)), -dz2) & 0x7ff
			st["pos"] = step6(p, yaw, pitch, int(st["spacing"]))
		i += 1
	if arrived:
		out["arrived"] = true
		st["gone"] = true
	return out
