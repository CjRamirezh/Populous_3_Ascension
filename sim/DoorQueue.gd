extends RefCounted
#
# A DOOR QUEUE'S STANDING SPOTS — FUN_00409710(building, n, &out), D3DPopTB.exe.
# DECODED 2026-10-23 (docs/engine/decodes/hut_walk_in.md §1.1); held case for
# case to the exe by gamedata/oracle/queue_spot.json (test_wp01).
#
# Command 8's queue (sub 3, 0x434865..0x434928) walks every waiting person to
# spot(b, +0xaa), +0xaa being his 0-based place in the building's list (+0xa2
# head, +0x85 next); sub 7 aims an admitted man at spot(+0xaa - 1), or the way
# in when he was the head. Spot 0 is the door point itself. Spot n starts from
# the door point snapped beside the footprint by the door's quadrant and then
# takes n steps of 0x80 that follow the building's outline:
#
#   D   = door point (FUN_004044b0): anchor - org*0x100 + s8(rec+6|+7)*0x40
#   F   = anchor - org*0x100 + s8(rec+4|+5)*0x40         (the front point)
#   q   = ((atan(fold(F-D).x, -fold(F-D).y) & 0x7ff) + 0x100) >> 9 & 3
#   rot = ((q - 1) & 3) << 9
#   n == 0: D.
#   C   = D, then by q (16-bit words; snap(v) = ((trunc(s16 v / 64) - 1) | 1) << 6):
#         0: y = (D.y & 0xfe00) + 0x1c0, x = snap(D.x)
#         1: x = (D.x & 0xfe00) + 0x1c0, y = snap(D.y)
#         2: y = (D.y & 0xfe00) + 0x40,  x = snap(D.x)
#         3: x = (D.x & 0xfe00) + 0x40,  y = snap(D.y)
#   n < 0 (a signed byte): C, no steps.
#   n times:  T = move(C, rot + 0x200, 0x80); if mask(T) & 1 == 0: rot += 0x200
#             T = move(C, rot, 0x80);         if mask(T) & 4 == 0: rot -= 0x200
#             C = move(C, rot, 0x80)
#   mask(T) = byte [mask + w * (|fold(oy - T.y)| >> 9) + (|fold(ox - T.x)| >> 9)],
#   o = anchor - org*0x100, w = rec+0, read through the record's mask pointer:
#   an index past the record runs on into the next record's mask (SHAPES.DAT
#   packs them in record order), and past the last one reads 0.

const Phys = preload("res://sim/EnginePhysics.gd")

const STEP := 0x80
static var _blob := PackedByteArray()
static var _offs: Array = []
static var _blob_src = null


# The masks of every SHAPES record, packed in record order as the file holds
# them (decoded: each record's +0x2c offset is the running sum of the w*h
# before it), and each record's offset into that blob.
static func blob_for(shapes: Array) -> Array:
	if not is_same(_blob_src, shapes):
		_blob = PackedByteArray()
		_offs = []
		for r in shapes:
			_offs.append(_blob.size())
			if r is Dictionary:
				for v in (r as Dictionary).get("mask", []):
					_blob.append(int(v) & 0xff)
		_blob_src = shapes
	return [_blob, _offs]


static func _s8(v: int) -> int:
	v &= 0xff
	return v - 0x100 if v >= 0x80 else v


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# FUN_00401000 and its inline twins: (a - b) on 16-bit words, folded at 0x8000.
static func fold(a: int, b: int) -> int:
	var d := (a & 0xffff) - (b & 0xffff)
	var m := absi(d)
	if (m & 0x8000) != 0:
		return m - 0x10000 if d > 0 else 0x10000 - m
	return d


static func _snap(v: int) -> int:
	var s := _s16(v)
	var q := absi(s) >> 6
	if s < 0:
		q = -q                                 # `cdq ; and edx, 0x3f ; add ; sar 6`: toward zero
	return ((((q - 1) & 0xffff) | 1) << 6) & 0xffff


static func _mask_at(blob: PackedByteArray, off: int, w: int, ox: int, oy: int, t: Vector2i) -> int:
	var i := absi(fold(ox, t.x)) >> 9
	var j := absi(fold(oy, t.y)) >> 9
	var k := off + w * j + i
	return int(blob[k]) if k >= 0 and k < blob.size() else 0


# rec: a footprints.json SHAPES record {w, org, sides}; off: its mask offset
# in `blob`; (bx, by): the building's +0x7a/+0x7c; n: the queue place.
static func spot(rec: Dictionary, blob: PackedByteArray, off: int, bx: int, by: int, n: int) -> Vector2i:
	var org: Array = rec["org"]
	var sd: Array = rec["sides"]
	var w := int(rec["w"])
	var ox := (bx - (int(org[0]) << 8)) & 0xffff
	var oy := (by - (int(org[1]) << 8)) & 0xffff
	var d := Vector2i((ox + _s8(int(sd[2])) * 0x40) & 0xffff, (oy + _s8(int(sd[3])) * 0x40) & 0xffff)
	var f := Vector2i((((_s8(int(sd[0])) - int(org[0]) * 4) << 6) + bx) & 0xffff,
		(((_s8(int(sd[1])) - int(org[1]) * 4) << 6) + by) & 0xffff)
	var a := Phys.atan_engine(fold(f.x, d.x), -fold(f.y, d.y)) & 0x7ff
	var q := ((a + 0x100) >> 9) & 3
	var rot := ((q - 1) & 3) << 9
	if n == 0:
		return d
	var c := d
	match q:
		0:
			c = Vector2i(_snap(d.x), ((d.y & 0xfe00) + 0x1c0) & 0xffff)
		1:
			c = Vector2i(((d.x & 0xfe00) + 0x1c0) & 0xffff, _snap(d.y))
		2:
			c = Vector2i(_snap(d.x), ((d.y & 0xfe00) + 0x40) & 0xffff)
		_:
			c = Vector2i(((d.x & 0xfe00) + 0x40) & 0xffff, _snap(d.y))
	for _k in range(maxi(n, 0)):
		var a1 := (rot + 0x200) & 0x7ff
		if (_mask_at(blob, off, w, ox, oy, Phys.move(c.x, c.y, a1, STEP)) & 1) == 0:
			rot = a1
		if (_mask_at(blob, off, w, ox, oy, Phys.move(c.x, c.y, rot, STEP)) & 4) == 0:
			rot = (rot - 0x200) & 0x7ff
		c = Phys.move(c.x, c.y, rot, STEP)
	return c


# The spot for building record `b` of sim/Buildings.gd (its model's SHAPES
# record at its facing; the anchor +0x7a/+0x7c is gx*512, gy*512 as
# Buildings.side_markers reads it). Vector2i(-1, -1) for a model with no
# SHAPES record.
static func spot_for(buildings, b: Dictionary, n: int) -> Vector2i:
	var model := String(b.get("model", ""))
	if buildings == null or not buildings._models.has(model):
		return Vector2i(-1, -1)
	var sid: int = int((buildings._models[model] as Array)[buildings.facing_of(int(b.get("angle", 0)))])
	var shapes: Array = buildings._shapes
	if sid <= 0 or sid >= shapes.size():
		return Vector2i(-1, -1)
	var bo: Array = blob_for(shapes)
	return spot(shapes[sid], bo[0], int(bo[1][sid]), (int(b["gx"]) * 512) & 0xffff,
		(int(b["gy"]) * 512) & 0xffff, n)
