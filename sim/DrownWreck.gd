extends RefCounted
#
# A DROWNED BUILDING'S WRECK — thing type 10 subtype 0x13, state 18.
#
# The think `FUN_00503550 @0x503550` (D3DPopTB.exe), DECODED 2026-11-05 and held
# turn by turn by the `drown_wreck` oracle fixture (tools/oracle_cases.py
# case_drown_wreck; tests/run_tests.gd test_oracle_drown_wreck). Write-up:
# docs/formats/building-destruction-visuals.md §2.
#
# The wreck is the building's own graphic record cloned into a type-10 thing
# (create `FUN_00500d1b`). Every turn it:
#
#   1. counts down `+0xa7` (80 at the create) and is removed at 0;
#   2. walks its own footprint mask (the SHAPES record of its model and facing,
#      exactly as the building's ground check reads it) and, for every cell
#      whose mask has bit 1 or 4, samples the ground: a bit-4 cell samples the
#      3x3 block round it (corner (x-1, y+1) first, the cell itself last), a
#      bit-1-only cell samples just itself. Each sample whose terrain class has
#      flag 2 (water, table 0x5aa328) votes for the compass octant of the
#      bearing from the front point's cell centre (FUN_00404420, snapped
#      `& 0xfe00 | 0x100`) to that cell's centre;
#   3. smooths the eight votes with their two neighbours and takes the first
#      maximum. While not every footprint cell's FIRST sample is water, that
#      octant becomes the heading `+0x92` (a tie with last turn's maximum
#      `+0x94` keeps the old heading); once they all are, the heading freezes;
#   4. if pitch or roll is more than 0x38 off level it starts SLIDING (state
#      2): speed `+0x8a` += 2 a turn up to 0x1a, the footprint anchor and the
#      position both moved along `+0x86` (FUN_004e6a70);
#   5. sinks: `+0x8c` += 2 on every eighth turn (`+0x2e & 7 == 0`), up to 0x14,
#      and `z -= +0x8c` — 1 unit a turn at first, accelerating;
#   6. turns its drift bearing `+0x86` toward the heading at 5 a turn
#      (FUN_004e6c80) and spins: `+0x8e` speeds up by 2 while the drift's side
#      of the yaw agrees with `+0x90`, slows by 6 otherwise, and reverses
#      `+0x90` when it reaches 0; yaw `+0x26 += +0x8e * +0x90`;
#   7. tips toward the drift: FUN_00503e60(+0x86, &pitch, &roll), 8 x the
#      octant step on each axis, clamped 0x271 either side of level.
#
# The first think (state 0) instead seeds the drift and heading from the
# octant, `+0x8c = 1`, and picks the spin sense — FUN_004e9ba0's sign of drift
# against yaw, or `+0x2e & 1 ? +1 : -1` when that is 0 or the heading lies a
# half turn or more from the yaw — and only tips; it neither sinks nor spins.
#
# Inputs this port takes from its caller and does not invent:
#   * `t2e`, the thing's `+0x2e`: type 10 never advances its creation counter
#     (ThingPhase.NO_ADVANCE), so a wreck is created with 0 and its k-th think
#     reads k.
#   * `link92`/`link94`: the create copies the building's own `+0x92`/`+0x94`
#     (two thing-pool links in a building record: `+0x94` is the type-6 thing
#     made with it at 0x4037f6). They are read once, on the first think, by the
#     tie test of step 3. Our building records hold no such links; 0 is passed.

const Phys = preload("res://sim/EnginePhysics.gd")
const Rock = preload("res://sim/VolcanoRock.gd")
const Flight = preload("res://sim/CameraFlight.gd")
const Angel = preload("res://sim/Angel.gd")

const LIFE := 0x50              # `+0xa7 = 0x50` (FUN_00500d1b)
const SLIDE_TILT := 0x38        # `cmp edx, 0x38` 0x503ae0
const SLIDE_STEP := 2           # 0x503b22
const SLIDE_MAX := 0x1a         # 0x503b3f
const SINK_STEP := 2            # 0x503c0c
const SINK_MAX := 0x14          # 0x503c29
const TURN_RATE := 5            # `push 5` 0x503c43
const SPIN_UP := 2              # 0x503c9f
const SPIN_DOWN := 6            # 0x503cd2
const SPIN_MAX := 0x38          # 0x503cfb


# A fresh wreck from a building. `front` is the building's FUN_00404420 point
# offset from its anchor corner (engine units), `rec` its SHAPES record
# (w, h, org, mask).
static func create(ax: int, ay: int, x: int, y: int, z: int, yaw: int,
		pitch: int, roll: int) -> Dictionary:
	return {"a7": LIFE, "t2e": 0, "st": 0,
		"ax": ax & 0xffff, "ay": ay & 0xffff,
		"x": x & 0xffff, "y": y & 0xffff, "z": z,
		"yaw": yaw & 0x7ff, "pitch": pitch & 0x7ff, "roll": roll & 0x7ff,
		"f86": 0, "f88": 0, "f8a": 0, "f8c": 0, "f8e": 0, "f90": 0,
		"link92": 0, "link94": 0}


static func _s16(v: int) -> int:
	return Phys.s16(v)


static func _w16(v: int) -> int:
	return v & 0xffff


# One think. Returns false on the turn the wreck is removed. `front` is the
# FUN_00404420 point's offset from the anchor CORNER (+0x7a & 0xfe00 …), as a
# Vector2i in engine units; `water` a Callable(cx, cy) -> bool (class flag 2).
static func think(d: Dictionary, rec: Dictionary, front: Vector2i, water: Callable) -> bool:
	d["t2e"] = (int(d["t2e"]) + 1) & 0xff          # the thing loop, before the think
	var a7 := (int(d["a7"]) - 1) & 0xff
	d["a7"] = a7
	if a7 == 0 or a7 >= 0x80:                       # `dec al ; jle` (signed byte)
		return false

	# The front point, snapped to its cell's centre (0x503593..0x5035c1).
	var fx := ((((int(d["ax"]) + front.x) & 0xfe00) + 0x100)) & 0xffff
	var fy := ((((int(d["ay"]) + front.y) & 0xfe00) + 0x100)) & 0xffff
	# The footprint's first cell, in half-cell bytes (0x5035c6..0x503635).
	var org: Array = rec.get("org", [0, 0])
	var sx0 := ((((int(d["ax"]) >> 8) & 0xfe) - int(org[0])) & 0xff)
	var sy := ((((int(d["ay"]) >> 8) & 0xfe) - int(org[1])) & 0xff)
	var w := int(rec.get("w", 0))
	var h := int(rec.get("h", 0))
	var mask: Array = rec.get("mask", [])
	var hist := [0, 0, 0, 0, 0, 0, 0, 0]
	var total := 0
	var wet_first := 0
	var mi := 0
	for _r in h:
		var sx := sx0
		for _c in w:
			var m := int(mask[mi]) if mi < mask.size() else 0
			mi += 1
			if m & 5:
				total += 1
				var samples: Array
				if m & 4:
					var cx := sx & 0xfe
					var cy := sy & 0xfe
					samples = [Vector2i(cx - 2, cy + 2), Vector2i(cx, cy + 2),
						Vector2i(cx + 2, cy + 2), Vector2i(cx + 2, cy),
						Vector2i(cx + 2, cy - 2), Vector2i(cx, cy - 2),
						Vector2i(cx - 2, cy - 2), Vector2i(cx - 2, cy),
						Vector2i(cx, cy)]
				else:
					samples = [Vector2i(sx, sy)]
				for k in samples.size():
					var s: Vector2i = samples[k]
					var bx := s.x & 0xfe
					var by := s.y & 0xfe
					if not bool(water.call(bx >> 1, by >> 1)):
						continue
					if k == 0:
						wet_first += 1
					var dx := _s16(((bx + 1) << 8) - fx)
					var dy := _s16(((by + 1) << 8) - fy)
					var a := Phys.atan_engine(dx, -dy) & 0xffff
					hist[(((a & 0x7ff) + 0x80) & 0x700) >> 8] += 1
			sx = (sx + 2) & 0xff
		sy = (sy + 2) & 0xff
	# Smooth (0x503a14) and take the first maximum (0x503a40). With no votes
	# at all `esi` keeps smooth[0]'s VALUE, which is then 0 — octant 0.
	var sm := []
	for i in 8:
		sm.append(int(hist[(i + 7) & 7]) + int(hist[i]) + int(hist[(i + 1) & 7]))
	var best := 0
	var head := int(sm[0])
	for i in 8:
		if best < int(sm[i]):
			best = int(sm[i])
			head = i
	if wet_first < total:
		if int(d["link94"]) == best:
			head = _s16(int(d["link92"]))
		d["link92"] = head & 0xffff
		d["link94"] = best & 0xffff
	else:
		head = _s16(int(d["link92"]))

	# Tilted past 0x38 either way -> slide (0x503a97..0x503af1).
	var p := int(d["pitch"]) & 0xffff
	var q := int(d["roll"]) & 0xffff
	if p > 0x200:
		p = 0x800 - p
	if q > 0x200:
		q = 0x800 - q
	if p > SLIDE_TILT or q > SLIDE_TILT:
		d["st"] = 2

	var st := int(d["st"])
	if st == 0:
		_first(d, head)
	else:
		if st == 2:
			var v := _s16(int(d["f8a"]) + SLIDE_STEP)
			v = clampi(v, 0, SLIDE_MAX)
			d["f8a"] = v
			var dir := _s16(int(d["f86"]))
			var na := Phys.move(int(d["ax"]), int(d["ay"]), dir, v)
			d["ax"] = na.x
			d["ay"] = na.y
			var np := Phys.move(int(d["x"]), int(d["y"]), dir, v)
			d["x"] = np.x
			d["y"] = np.y
		d["f88"] = _w16(head << 8)
		if (int(d["t2e"]) & 7) == 0:
			d["f8c"] = clampi(_s16(int(d["f8c"]) + SINK_STEP), 0, SINK_MAX)
		d["z"] = _s16(int(d["z"]) - int(d["f8c"]))
		d["f86"] = Angel.step_angle(int(d["f86"]), int(d["f88"]), TURN_RATE) & 0xffff
		_spin(d)
	var t := Rock.tilt_kick(int(d["f86"]), int(d["pitch"]), int(d["roll"]))
	d["pitch"] = t.x
	d["roll"] = t.y
	return true


static func _first(d: Dictionary, head: int) -> void:
	var a := _w16(head << 8)
	d["f88"] = a
	d["f86"] = a
	d["f8a"] = 0
	d["st"] = 1
	d["f8c"] = 1
	d["f8e"] = 0
	var sg := Flight.asign(a, int(d["yaw"]))
	d["f90"] = sg
	if sg == 0 or Flight.adiff(int(d["f88"]), int(d["yaw"])) >= 0x400:
		d["f90"] = 1 if (int(d["t2e"]) & 1) else -1


static func _spin(d: Dictionary) -> void:
	var sg := Flight.asign(int(d["f86"]), int(d["yaw"]))
	var f90 := _s16(int(d["f90"]))
	var e := _s16(int(d["f8e"]))
	if (sg > 0 and f90 > 0) or (sg <= 0 and f90 < 0):
		e = _s16(e + SPIN_UP)
	else:
		e = _s16(e - SPIN_DOWN)
	if e <= 0:
		f90 = _s16(-f90)
		if e < 0:
			e = 0
	e = mini(e, SPIN_MAX)
	d["f8e"] = e
	d["f90"] = f90
	d["yaw"] = (int(d["yaw"]) + _s16(e * f90)) & 0x7ff
