extends RefCounted
#
# The engine's morph-model FRAME MODES — D3DPopTB.exe 0x40c9f0 (which pose a
# morph model draws this frame), 0x40cc60 (the vertex blend), the setters
# 0x40cb90..0x40cc30 and the per-frame clock at 0x4ee93b. Pure arithmetic, held
# to the exe by oracles `d12_morph_frame` (900 cases) and `d12_morph_ctl` (700),
# tools/oracle_cases.py. docs/engine/unmapped/0x401000-0x460000.md D12 has the
# decode and the list of things that use each mode.
#
# A morph thing carries: +0x35 FLAGS (word), +0x37 the animation counter (word),
# +0x3b the sequence id, +0x70 a pinned frame (byte), +0x71 an explicit tween's
# length (byte), +0x72 its clock (word), +0x74 / +0x76 its from / to models.
# A sequence (the 368-byte morph0 record, table 0x87cc08) has N tuples
# (from, to, steps, first, last) and steps-1 beside each; models.md has the file
# layout. The three mode bits:
#
#   0x400  PINNED   the frame is +0x70, not the counter's.
#   0x800  ONE-SHOT with 0x400: the loop runs, and the frame +0x70 - 1 clears the
#                   bit, so the NEXT frame is pinned at +0x70 ("run to there and
#                   hold"). Without 0x400 it only clears itself the same way.
#   0x1000 EXPLICIT the blend is +0x74 -> +0x76 at t = +0x72 >> 2, over +0x71,
#                   ignoring the sequence; +0x72 is stepped by the caller, and
#                   when it reaches +0x71 * 4 the thing freezes (0x400 set) with
#                   t = +0x71, i.e. exactly on +0x76.

const F_PINNED := 0x400
const F_ONESHOT := 0x800
const F_EXPLICIT := 0x1000


static func s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# C `idiv`: truncates toward zero (GDScript's `/` on ints does too; named so a
# reader does not have to wonder, and because the vertex blend depends on it).
static func idiv(a: int, b: int) -> int:
	var q := absi(a) / absi(b)
	return q if (a < 0) == (b < 0) else -q


# --- 0x40c9f0 -----------------------------------------------------------------

# The frame the counter selects: (counter >> 2) % (last + 1), with `last` the
# final tuple's last step. The counter is a 16-bit word.
static func loop_frame(counter: int, last: int) -> int:
	return ((counter & 0xffff) >> 2) % (last + 1)


# Which tuple holds `frame`: the first with first <= frame <= last, or -1 (the
# engine would read one past the table; a real timeline has no gaps).
static func tuple_for(tuples: Array, frame: int) -> int:
	for i in range(tuples.size()):
		var t: Array = tuples[i]
		if int(t[3]) <= frame and frame <= int(t[4]):
			return i
	return -1


# One call of FUN_0040c9f0 for a thing, returning what it decided:
#   {"flags": new +0x35, "explicit": bool, "from": id, "to": id, "t": int, "n": int,
#    "w74": new +0x74 (unchanged in explicit mode)}
# `thing` = {"flags", "counter", "b70", "b71", "w72", "w74", "w76"}; `tuples` is the
# sequence's [from, to, steps, first, last] rows (steps-1 is stored beside each in
# the engine and `n` is that + 1, which is `steps` in every shipped record).
static func resolve(thing: Dictionary, tuples: Array) -> Dictionary:
	var flags := int(thing["flags"]) & 0xffff
	if flags & F_EXPLICIT:
		var t: int
		if flags & F_PINNED:
			t = int(thing["b71"]) & 0xff
		else:
			t = s16(s16(int(thing["w72"])) >> 2)      # `sar ax, 2` on a signed word
		return {"flags": flags, "explicit": true, "from": int(thing["w74"]) & 0xffff,
			"to": int(thing["w76"]) & 0xffff, "t": t, "n": int(thing["b71"]) & 0xff,
			"w74": int(thing["w74"]) & 0xffff}
	var last := int(tuples[tuples.size() - 1][4])
	var frame := loop_frame(int(thing["counter"]), last)
	var b70 := int(thing["b70"]) & 0xff
	if flags & F_ONESHOT:
		if b70 - frame == 1:
			flags &= ~F_ONESHOT & 0xffff
	elif flags & F_PINNED:
		frame = b70
	var i := tuple_for(tuples, frame)
	if i < 0:
		return {"flags": flags, "explicit": false, "from": -1, "to": -1, "t": 0, "n": 1,
			"w74": int(thing["w74"]) & 0xffff}
	var tp: Array = tuples[i]
	return {"flags": flags, "explicit": false, "from": int(tp[0]), "to": int(tp[1]),
		"t": frame - int(tp[3]), "n": int(tp[2]), "w74": int(tp[0])}


# --- 0x40cc60 -----------------------------------------------------------------

# One axis of the vertex blend: a + ((b - a) * t) / n, a signed truncating
# divide, stored back as a 16-bit word. (The 32-bit multiply cannot overflow for
# model coordinates, which are within a few thousand.)
static func lerp_axis(a: int, b: int, t: int, n: int) -> int:
	return s16(a + idiv((b - a) * t, n))


# Blend two vertex arrays (flat [x, y, z, ...] of s16) into a new one.
static func lerp_vertices(a: Array, b: Array, t: int, n: int) -> Array:
	var out: Array = []
	out.resize(a.size())
	for i in range(a.size()):
		out[i] = lerp_axis(int(a[i]), int(b[i]), t, n)
	return out


# --- the setters, 0x40cb90..0x40cc30 --------------------------------------------

# Each takes and returns a thing dictionary's flag word / fields.
static func pin(thing: Dictionary, frame: int) -> void:         # 0x40cb90
	thing["b70"] = frame & 0xff
	thing["flags"] = (int(thing["flags"]) | F_PINNED) & ~F_ONESHOT & 0xffff


static func play_once(thing: Dictionary, frame: int) -> void:   # 0x40cbb0
	thing["b70"] = frame & 0xff
	thing["flags"] = (int(thing["flags"]) | F_PINNED | F_ONESHOT) & 0xffff


static func freeze(thing: Dictionary) -> void:                  # 0x40cbd0
	thing["flags"] = (int(thing["flags"]) | F_PINNED) & ~F_ONESHOT & 0xffff


static func release(thing: Dictionary) -> void:                 # 0x40cbf0
	if not (int(thing["flags"]) & F_EXPLICIT):
		thing["flags"] = int(thing["flags"]) & ~F_PINNED & 0xffff


static func held(thing: Dictionary) -> bool:                    # 0x40cc10
	var f := int(thing["flags"])
	return (f & F_PINNED) != 0 and (f & F_ONESHOT) == 0


static func start_tween(thing: Dictionary, a: int, b: int, n: int) -> void:   # 0x40cc30
	thing["w74"] = a & 0xffff
	thing["w72"] = 0
	thing["flags"] = (int(thing["flags"]) | F_EXPLICIT) & 0xffff
	thing["w76"] = b & 0xffff
	thing["b71"] = n & 0xff


# --- the per-frame clock, 0x4ee93b -----------------------------------------------

# One drawn frame of an EXPLICIT tween: +0x72 += step; at (+0x71 << 2) <= +0x72
# (signed) the thing freezes. Returns nothing; mutates `thing`.
static func tween_clock(thing: Dictionary, step: int) -> void:
	thing["w72"] = (int(thing["w72"]) + step) & 0xffff
	if (int(thing["b71"]) & 0xff) << 2 <= s16(int(thing["w72"])):
		freeze(thing)


# One drawn frame of a LOOPING thing: unless held, counter += step and, once it
# reaches 4 * (last + 1), back to 0. (The engine only does this when the thing's
# draw stamp matches the frame counter or +0x16 & 4; the caller owns that guard.)
static func loop_clock(thing: Dictionary, step: int, last: int) -> void:
	if held(thing):
		return
	var c := (int(thing["counter"]) + step) & 0xffff
	if 4 * (last + 1) <= c:
		c = 0
	thing["counter"] = c


# The guard around the loop clock (0x4ee976..0x4ee984): the thing advances when its
# draw stamp [+0x18] equals the frame counter [0x897981] OR its +0x16 bit 4 is
# CLEAR (a set bit with a stale stamp skips the frame).
static func clock_allowed(stamp18: int, frame_counter: int, b16: int) -> bool:
	return stamp18 == frame_counter or (b16 & 4) == 0
