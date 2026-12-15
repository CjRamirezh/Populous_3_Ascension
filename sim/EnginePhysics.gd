extends RefCounted
#
# THE ENGINE'S MOVEMENT ARITHMETIC — the pieces a thrown person needs.
#
# Decoded 2026-10-04 from D3DPopTB.exe (docs/engine/decodes/tornado.md §3, plus
# the split bit and the slope push closed in the main session). Pure functions
# over engine units so the tests can pin them:
#
#   x, y   u16, 512 per cell, wrapping for free (65536 = the whole torus)
#   z      s16 RAW ALTITUDE — the level loader copies the file's altitudes into
#          cell+4 unscaled (0x484c04) and every thing's z is compared against
#          them directly (sim/SpellShot.gd's COORDINATES block).
#   vel    (x, z, y) in that ORDER in the engine (`+0x49 / +0x4b / +0x4d`);
#          here kept as named fields vx / vz / vy on the person.
#
# Nothing here touches world space (rule 1): altitude is a grid quantity.

const PopWorld = preload("res://sim/World.gd")
const CamShake = preload("res://sim/CamShake.gd")

const UNITS_PER_CELL := 512
const WRAP := 0x10000

# The movement-class record for every person (`0x5a7b90 + 26*class`, +0x08..),
# compiled — no constant.dat row binds any of them (tornado.md §1.1).
const MC_MAX_H := 192          # +0x08 horizontal clamp, per axis
const MC_MAX_V := 512          # +0x0a vertical clamp
const MC_AIR_H := 192          # +0x0c, the AIRBORNE horizontal clamp (FUN_004e7980 0x4e7999, 17.6)
const MC_AIR_V := 512          # +0x0e, ...and vertical; equal to +0x08/+0x0a for every person class
const MC_STAND_RELIEF := 384   # +0x10, steepest triangle a person may stand on (angel 1024)
const MC_GRAVITY := 32         # +0x12
const MC_FRICTION_LAND := 28   # +0x14
const MC_FRICTION_ROUGH := 72  # +0x16, any class with flags & 0x3e
const AIR_DRAG := 2            # `|v| < 2 ? 0 : v -= sign(v)*2`, x and y only
const TUMBLE := 0x93           # facing turns 147/2048 a turn in the air
const SLOPE_LIMIT := 384       # WALK_ALT_DIFF2, the passability mask A
const VALLEY := 0x4c           # 76 units either side, 0x4ebc20

# FUN_00586074's table: T[k] = trunc(atan(k/256) * 1024/pi), 257 words at
# 0x5861b4 (checked against the image, 0 mismatches — tornado.md §3.5).
static var _atan: PackedInt32Array = PackedInt32Array()


static func _atan_table() -> PackedInt32Array:
	if _atan.is_empty():
		_atan.resize(257)
		for k in range(257):
			_atan[k] = int(atan(float(k) / 256.0) * 1024.0 / PI)
	return _atan


static func sin16(i: int) -> int:
	return CamShake.sin16(i & 0x7ff)


static func cos16(i: int) -> int:
	return CamShake.sin16((i + 0x200) & 0x7ff)


# FUN_00586074(x, y), the engine atan in 2048ths. Ties go to the first branch.
# Held to the engine's own execution over 6000 cases by test_engine_oracle
# (gamedata/oracle/atan.json).
static func atan_engine(x: int, y: int) -> int:
	var t := _atan_table()
	var ax := absi(x)
	var ay := absi(y)
	if ax == 0 and ay == 0:
		# `xor ax, ax` at 0x586089: the zero vector is bearing 0. This said
		# 0x200 — the value the x > 0 branch would give — until the oracle ran
		# the real routine; reading the listing, the early exit is easy to
		# take for "falls into the first branch".
		return 0
	if x >= 0 and y >= 0:
		return 0x200 + t[(ay << 8) / ax] if ax >= ay else 0x400 - t[(ax << 8) / ay]
	if x >= 0:
		return 0x200 - t[(ay << 8) / ax] if ax >= ay else t[(ax << 8) / ay]
	if y >= 0:
		return 0x600 - t[(ay << 8) / ax] if ax >= ay else 0x400 + t[(ax << 8) / ay]
	return (0x600 + t[(ay << 8) / ax]) & 0x7ff if ax >= ay \
		else (0x800 - t[(ax << 8) / ay]) & 0x7ff


# Every caller passes (dx, -dy): the bearing `a` with x += sin a, y += cos a.
static func bearing(dx: int, dy: int) -> int:
	return atan_engine(dx, -dy) & 0x7ff


# A signed 16-bit delta, the torus wrap every engine delta goes through.
static func s16(v: int) -> int:
	v &= 0xffff
	return v - WRAP if v >= 0x8000 else v


# THE LEVEL FILE'S ORIGIN, in engine units (World.recenter_shift * 512). Our
# grid is rolled on load so the land sits mid-map (World.recenter_on_land);
# the engine never rolls it. Translation-invariant arithmetic does not care,
# but the engine's UNFOLDED windows do: `|movsx a - movsx b| < r` breaks where
# a word crosses 0x8000, which is the FILE's line x or y = 0x8000, not ours.
# `fx` / `fy` read a game-frame word as the engine's file-frame movsx, so such
# a window breaks on the engine's line (docs/engine/recentre.md). Main sets the
# origin at every level load (and zeroes it in _ready: a static outlives a
# scene reload); unset, it is (0, 0) and fx/fy are s16.
static var file_origin := Vector2i.ZERO


static func set_file_origin(shift: Vector2i) -> void:
	file_origin = Vector2i((shift.x * 512) & 0xffff, (shift.y * 512) & 0xffff)


static func fx(v: int) -> int:
	return s16(v - file_origin.x)


static func fy(v: int) -> int:
	return s16(v - file_origin.y)


# FUN_0049bcf0(carrier, pos, n) — the tornado's spiral, shared by people,
# Swarm insects and every carried non-person thing (tornado.md §3.2). `rnd` is
# the ONE RNG word the routine draws; (cx, cy, cz) is the carrier's x, y and
# `+0x41` (the tornado's ground altitude), `floor_z` where the thing already
# is — it is never carried down.
static func spiral(cx: int, cy: int, cz: int, floor_z: int, n: int, rnd: int) -> Vector3i:
	var h := (19402 * n) >> 8
	var ang := (323 * n) & 0x7ff
	var zo := h + (int(rnd % 19402) >> 8) - 37
	var r := (h * 255) / 1440
	return Vector3i((cx + ((cos16(ang) * r) >> 16)) & 0xffff,
		(cy + ((sin16(ang) * r) >> 16)) & 0xffff, maxi(floor_z, cz + zo))


# FUN_004e6a70(pos, angle, speed).
static func move(x: int, y: int, angle: int, speed: int) -> Vector2i:
	if speed == 0:
		return Vector2i(x, y)
	return Vector2i((x + ((sin16(angle) * speed) >> 16)) & 0xffff,
		(y + ((cos16(angle) * speed) >> 16)) & 0xffff)


# --- the ground -------------------------------------------------------------

# FUN_0044df40's split bit (0x44e18d..0x44e200): set when the cell's largest
# corner deviation from the mean is at (x,y) or (x+1,y+1), so that outlier
# corner gets a triangle of its own (the cell splits along b-c).
static func split_bit(w, cx: int, cy: int) -> bool:
	var a: int = w.get_alt(cx, cy)
	var b: int = w.get_alt(cx + 1, cy)
	var c: int = w.get_alt(cx, cy + 1)
	var d: int = w.get_alt(cx + 1, cy + 1)
	var m := (a + b + c + d) >> 2
	var da := absi(m - a)
	var dc := absi(m - c)
	var db := absi(m - b)
	var dd := absi(m - d)
	var mx := da if da > 0 else 0
	if dc > mx:
		mx = dc
	if mx < db:
		mx = db
	if mx < dd:
		mx = dd
	return da == mx or mx == dd


# The pad lattice: nearest multiple of 64, a tie going DOWN, clamped 64..1024.
# FUN_004ba600 (0x4ba61f), and the same instructions inline in a building
# plan's think (FUN_004b8220, 0x4b8415..0x4b8448). Arithmetic is on the signed
# value: `down = v & ~63`, `up = (v + 63) & ~63`, `down` wins when
# `v - down <= up - v`.
static func round64_pad(v: int) -> int:
	var down := v & ~63
	var up := (v + 63) & ~63
	var r := down if (v - down) <= (up - v) else up
	return clampi(r, 64, 1024)


# FUN_0044e940(x, y): the ground under an engine point — a TWO-TRIANGLE planar
# interpolation chosen by the split bit, not bilinear. Each term floored on its
# own (arithmetic shifts).
static func ground_at(w, x: int, y: int) -> int:
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	var fx := (x & 0x1fe) >> 1
	var fy := (y & 0x1fe) >> 1
	var a: int = w.get_alt(cx, cy)
	var b: int = w.get_alt(cx + 1, cy)
	var c: int = w.get_alt(cx, cy + 1)
	var d: int = w.get_alt(cx + 1, cy + 1)
	if not split_bit(w, cx, cy):
		if fy < fx:
			return a + (((d - b) * fy) >> 8) + (((b - a) * fx) >> 8)
		return a + (((d - c) * fx) >> 8) + (((c - a) * fy) >> 8)
	if fx + fy < 256:
		return a + (((b - a) * fx) >> 8) + (((c - a) * fy) >> 8)
	return d + (((b - d) * (256 - fy)) >> 8) + (((c - d) * (256 - fx)) >> 8)


# FUN_0044f750(&pos): the relief of the triangle under an engine point — the
# largest minus the smallest of its three corner altitudes, the triangle chosen
# exactly as ground_at chooses it (the split bit, then the quadrant). The
# running minimum is seeded 0x400 and the maximum 0, so an altitude past 1024
# cannot lower the one or a negative one raise the other. Disassembled
# 2026-10-20 (0x44f750..0x44f96b) for the Volcano rock's flat-ground test and
# held by the `volcano_rock` fixture, which runs it on every create and turn.
static func relief_at(w, x: int, y: int) -> int:
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	var fx := (x & 0x1fe) >> 1
	var fy := (y & 0x1fe) >> 1
	var a: int = w.get_alt(cx, cy)
	var b: int = w.get_alt(cx + 1, cy)
	var c: int = w.get_alt(cx, cy + 1)
	var d: int = w.get_alt(cx + 1, cy + 1)
	var v: Array
	if not split_bit(w, cx, cy):
		v = [a, b, d] if fy < fx else [a, c, d]
	elif fx + fy < 256:
		v = [a, c, b]
	else:
		v = [c, d, b]
	var lo := 0x400
	var hi := 0
	for q in v:
		lo = mini(lo, int(q))
		hi = maxi(hi, int(q))
	return hi - lo


# FUN_004ebd10: the slope push at a point, same triangle choice, 3/8 of the
# corner difference along each axis (`lea eax,[eax+eax*2] ; sar eax,3`).
static func slope_at(w, x: int, y: int) -> Vector2i:
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	var fx := (x & 0x1fe) >> 1
	var fy := (y & 0x1fe) >> 1
	var a: int = w.get_alt(cx, cy)
	var b: int = w.get_alt(cx + 1, cy)
	var c: int = w.get_alt(cx, cy + 1)
	var d: int = w.get_alt(cx + 1, cy + 1)
	var ox := 0
	var oy := 0
	if not split_bit(w, cx, cy):
		if fy < fx:
			ox = a - b
			oy = b - d
		else:
			ox = c - d
			oy = a - c
	elif fx + fy < 256:
		ox = a - b
		oy = a - c
	else:
		ox = c - d
		oy = b - d
	return Vector2i((3 * s16(ox)) >> 3, (3 * s16(oy)) >> 3)


# FUN_004ebc20: the push, with an axis zeroed where its gradient changes sign
# across +-76 units on that axis (the floor of a valley holds you).
static func slope_push(w, x: int, y: int) -> Vector2i:
	var up_y := slope_at(w, x, (y + VALLEY) & 0xffff)
	var up_x := slope_at(w, (x + VALLEY) & 0xffff, y)
	var dn_y := slope_at(w, x, (y - VALLEY) & 0xffff)
	var dn_x := slope_at(w, (x - VALLEY) & 0xffff, y)
	var s := slope_at(w, x, y)
	if up_x.x < 0 and dn_x.x > 0:
		s.x = 0
	if up_y.y < 0 and dn_y.y > 0:
		s.y = 0
	return s


# FUN_004e93f0(vel, pos, speed, angle): a slope-scaled additive impulse.
# Returns the (vx, vy) to ADD.
static func impulse(w, x: int, y: int, speed: int, angle: int) -> Vector2i:
	if speed == 0:
		return Vector2i.ZERO
	var a := angle & 0x7ff
	var z0 := ground_at(w, x, y)
	var z1 := ground_at(w, (x + ((sin16(a) << 5) >> 16)) & 0xffff,
		(y + ((cos16(a) << 5) >> 16)) & 0xffff)
	var dz := z0 - z1
	var m := clampi(absi(dz), 1, 16)
	var k := ((((m << 8) / 16) * speed) >> 8)
	speed += -k if dz < 0 else k
	if speed < 3:
		speed = 3
	return Vector2i((sin16(a) * speed) >> 16, (cos16(a) * speed) >> 16)


# FUN_00422bd0(hxy, limit), one HALF-CELL of the passability bitmaps
# (0x96aaba, mask A, limit [0x5aa450] = 384; 0x96caba, mask B, [0x5aa454] =
# 210; built by FUN_00422a60). DECODED 2026-10-24, held case for case to
# gamedata/oracle/half_relief.json. The half-cell's quadrant q (x even/y even
# 0, x even/y odd 1, x odd/y odd 2, x odd/y even 3) and the cell's split bit
# (cell+0 & 1, FUN_0044df40's, `split_bit` here) pick the corners whose
# relief is tested: split set, q0 {a,c,b} and q2 {c,d,b}; split clear, q1
# {a,c,d} and q3 {a,d,b}; the two quadrants the split diagonal crosses take
# all four. a..d = (cx,cy) (cx+1,cy) (cx,cy+1) (cx+1,cy+1). The minimum is
# seeded 0x400 and the maximum 0 (as relief_at), and the answer is
# `max - min <= limit`, signed.
static func half_relief_ok_raw(a: int, b: int, c: int, d: int, split: bool,
		qx: int, qy: int, limit: int) -> bool:
	var q := (2 if qy != 0 else 3) if qx != 0 else (1 if qy != 0 else 0)
	var v: Array
	if split:
		v = [a, c, b] if q == 0 else ([c, d, b] if q == 2 else [a, c, d, b])
	else:
		v = [a, c, d] if q == 1 else ([a, d, b] if q == 3 else [a, c, d, b])
	var lo := 0x400
	var hi := 0
	for e in v:
		lo = mini(lo, int(e))
		hi = maxi(hi, int(e))
	return hi - lo <= limit


static func half_relief_ok(w, hx: int, hy: int, limit: int) -> bool:
	var cx := (hx >> 1) & 127
	var cy := (hy >> 1) & 127
	return half_relief_ok_raw(w.get_alt(cx, cy), w.get_alt(cx + 1, cy),
		w.get_alt(cx, cy + 1), w.get_alt(cx + 1, cy + 1), split_bit(w, cx, cy),
		hx & 1, hy & 1, limit)


# One bit of mask A: FUN_00422a60 stores 0x422bd0's answer, or clears the bit
# for a cell carrying 0x80004 (0x422b05: flag 0x4 only once a local rebuild
# has run — World.no_entry_in_masks; the load-time build precedes the layer).
static func mask_a_bit(w, hx: int, hy: int) -> bool:
	if w.no_entry_masked_half(hx & 255, hy & 255):
		return false
	return half_relief_ok(w, hx, hy, SLOPE_LIMIT)


# The passability mask A at `[0x96aa74]` at an engine point: the bit of the
# point's HALF-cell (the SLOPE bitmap alone). The route planner's oracle
# (0x00422020) asks the terrain class's solid bit as a separate question; the
# physics does not, so flat sea passes — a victim landing in the water slows
# on its friction, gets control back, and then drowns through the ordinary
# health check.
static func passable_at(w, x: int, y: int) -> bool:
	return mask_a_bit(w, (x >> 8) & 255, (y >> 8) & 255)


# FUN_00518200's slope arm (0x5182af..0x518352): a CELL passes only when all
# four of its half-cell bits are set in mask A, else the answer is 3. Since two
# quadrants always take all four corners, this is the whole cell's relief.
static func cell_mask_ok(w, cx: int, cy: int) -> bool:
	for q in 4:
		if not mask_a_bit(w, cx * 2 + (q & 1), cy * 2 + (q >> 1)):
			return false
	return true


static func is_water(w, x: int, y: int) -> bool:
	return (int(w.terrain_class_flags((x >> 9) & 127, (y >> 9) & 127))
		& PopWorld.CLASS_WATER) != 0


# FUN_004e7980, the thrown pre-step's clamp: the AIRBORNE pair +0x0c / +0x0e.
static func _clamp_air(p: Dictionary) -> void:
	p["vx"] = clampi(int(p["vx"]), -MC_AIR_H, MC_AIR_H)
	p["vy"] = clampi(int(p["vy"]), -MC_AIR_H, MC_AIR_H)
	p["vz"] = clampi(int(p["vz"]), -MC_AIR_V, MC_AIR_V)


static func _clamp_vel(p: Dictionary) -> void:                 # FUN_004e78f0
	p["vx"] = clampi(int(p["vx"]), -MC_MAX_H, MC_MAX_H)
	p["vy"] = clampi(int(p["vy"]), -MC_MAX_H, MC_MAX_H)
	p["vz"] = clampi(int(p["vz"]), -MC_MAX_V, MC_MAX_V)


# FUN_004e9be0(P, pos, bounce) @0x4e9be0, re-read 2026-10-14 for the tornado
# debris and held to the engine by the `debris_turns` oracle fixture:
#
#   if (!(cell(pos) & 0x80200)) return;          // 0x200 = a footprint
#   sx = vx > 0 ? -8 : 8;  sy = vy > 0 ? -8 : 8;  // fixed ONCE, 0x4e9c69..
#   do { prev = (x, y); x += sx; y += sy; } while (cell(x, y) & 0x80200);
#   if (bounce) { if (cell column of prev != of x) vx = -vx; else vy = -vy; }
#
# The version this replaces stepped by `-sign(v) * 8`, so an axis at rest did
# not move (the engine steps it +8), and it negated a velocity on EVERY step,
# which also flipped the direction it was stepping in mid-loop. The engine's
# `+0x10 & 0x10007` exception (FUN_00517f10) and the cell flag 0x80000 are not
# modelled; neither is reachable from a footprint test.
const STEP_BACK_GUARD := 0x2000       # 65536 / 8: once round the torus
static func _step_back(p: Dictionary, x: int, y: int, blocks: Callable,
		bounce: bool) -> Vector2i:
	if not blocks.is_valid():
		return Vector2i(x, y)
	if not bool(blocks.call((x >> 9) & 127, (y >> 9) & 127)):
		return Vector2i(x, y)
	var sx := -8 if int(p["vx"]) > 0 else 8
	var sy := -8 if int(p["vy"]) > 0 else 8
	var ox := x
	var guard := 0
	while true:
		# 0x4e9caf saves the position BEFORE each step, so the bounce test
		# below compares the last blocked point with the first clear one:
		# whichever axis crossed out of the footprint on the final step.
		ox = x
		x = (x + sx) & 0xffff
		y = (y + sy) & 0xffff
		guard += 1
		if guard >= STEP_BACK_GUARD or not bool(blocks.call((x >> 9) & 127, (y >> 9) & 127)):
			break
	if bounce:
		if (ox >> 9) != (x >> 9):
			p["vx"] = -int(p["vx"])
		else:
			p["vy"] = -int(p["vy"])
	return Vector2i(x, y)


static func _air_drag(v: int) -> int:                        # 0x4e7620..
	if absi(v) < AIR_DRAG:
		return 0
	return v - AIR_DRAG if v > 0 else v + AIR_DRAG


static func _drag(v: int, f: int) -> int:
	if absi(v) <= f:
		return 0
	return v - f if v > 0 else v + f


# THE `+0x0c & 0x80000` BRANCH OF FUN_004e6d00 — one turn of a thrown person.
# `p` carries px/py/pz, vx/vy/vz, `airborne`. Returns an event Dictionary:
# {"landed": bool, "fall_damage": bool, "water": bool, "settled": bool} — the
# caller applies damage, sounds and the return to the default state, so this
# stays free of People.
#
# `walk_speed` is the person's movement-class speed (`mc+0x04`, BRAVE_SPEED etc.)
# for the regain-control test FUN_004e9160.
static func thrown_turn(w, p: Dictionary, walk_speed: int,
		blocks: Callable = Callable()) -> Dictionary:
	var ev := {"landed": false, "fall_damage": false, "water": false,
		"settled": false, "takeoff": false}
	var x := int(p["px"])
	var y := int(p["py"])
	var z := int(p["pz"])
	# THE 0x2000 PRE-STEP (0x4e6d4e..0x4e6dbd). The Blast shockwave throws with
	# `+0x0c |= 0x2000 | 0x80000` (sim/Shockwave.gd), and the person think only
	# clears 0x2000 at its foot, AFTER the physics — so a Blast victim's first
	# physics call moves him once before the thrown branch below runs in the
	# same call: clamp (FUN_004e7980, mc+0x0c/+0x0e = 192/512, the main
	# clamp's values for every person class), pos += v, vz -= gravity, the
	# footprint step-back WITHOUT a bounce (arg 0), and the ground floor
	# (0x463750). That is what lifts a man knocked from standing: he enters the
	# branch below already above the ground, so it reads as a take-off. A
	# tornado victim never has it (released mid-think, cleared the same turn).
	if bool(p.get("prestep", false)):
		p.erase("prestep")
		_clamp_air(p)
		x = (x + int(p["vx"])) & 0xffff
		y = (y + int(p["vy"])) & 0xffff
		z += int(p["vz"])
		p["vz"] = int(p["vz"]) - MC_GRAVITY
		var st := _step_back(p, x, y, blocks, false)
		x = st.x
		y = st.y
		z = maxi(z, ground_at(w, x, y))
	var g := ground_at(w, x, y)
	if g < z:
		# --- IN THE AIR ---------------------------------------------- 0x4e75db
		if not bool(p.get("airborne", false)):
			ev["takeoff"] = true
		p["airborne"] = true
		p["vz"] = int(p["vz"]) - MC_GRAVITY
		p["vx"] = _air_drag(int(p["vx"]))
		p["vy"] = _air_drag(int(p["vy"]))
		_clamp_vel(p)
		x = (x + int(p["vx"])) & 0xffff
		y = (y + int(p["vy"])) & 0xffff
		z += int(p["vz"])
		p["facing"] = (int(p.get("facing", 0)) + TUMBLE) & 0x7ff
	else:
		# --- ON THE GROUND ---------------------------------------------- 0x4e7311
		if bool(p.get("airborne", false)):
			p["airborne"] = false
			ev["landed"] = true
			var vz := int(p["vz"])
			var water := is_water(w, x, y)
			ev["water"] = water
			if vz <= -100 and not water:
				ev["fall_damage"] = vz <= -200       # FALL_OUT_OF_WW_DAMAGE
				ev["oof"] = true
		var s := slope_push(w, x, y)
		p["vx"] = int(p["vx"]) + s.x
		p["vy"] = int(p["vy"]) + s.y
		if passable_at(w, x, y):
			var cls := int(w.terrain_class_flags((x >> 9) & 127, (y >> 9) & 127))
			var f := MC_FRICTION_ROUGH if (cls & 0x3e) != 0 else MC_FRICTION_LAND
			p["vx"] = _drag(int(p["vx"]), f)
			p["vy"] = _drag(int(p["vy"]), f)
		_clamp_vel(p)
		var nx := (x + int(p["vx"])) & 0xffff
		var ny := (y + int(p["vy"])) & 0xffff
		# `P[+0x5d] = atan(pos - P.pos)` EVERY ground turn (0x4e7590..): a man
		# lying still faces bearing 0, the engine atan's answer for the zero
		# vector (oracle mv_slide: a slide that regains on its first turn).
		p["facing"] = bearing(s16(nx - x), s16(ny - y))
		x = nx
		y = ny
		z += int(p["vz"])
	# FUN_004e9be0, the bounce off a building footprint: step back 8 units per
	# axis against the velocity until clear, and negate the axis whose cell
	# column/row changed.
	var sb := _step_back(p, x, y, blocks, true)
	x = sb.x
	y = sb.y
	# FUN_004e9160, regain control: not airborne (`+0x10 & 0x400`), on
	# passable ground, and slow. It has no height test.
	if not bool(p.get("airborne", false)) and passable_at(w, x, y):
		var v2 := int(p["vx"]) * int(p["vx"]) + int(p["vy"]) * int(p["vy"])
		if v2 <= walk_speed * walk_speed + walk_speed / 4:
			ev["settled"] = true
	var gz := ground_at(w, x, y)
	if z < gz:
		z = gz
	p["px"] = x
	p["py"] = y
	p["pz"] = z
	return ev
