extends RefCounted
#
# FOOTSTEPS — the wear walkers leave in the ground. docs/formats/footprints.md.
#
# The engine keeps two heap tables while the Options "Footsteps" bit is on
# (bit 0x10000 of 0x895da4 CLEAR; allocated and CLEARED by 0x4bd650(1), freed
# by 0x4bd650(0), so turning the option off and on again starts a fresh map):
#
#   entries  0x9bcd90 -> 0x10000 x 8 B {u16 x, u16 y, i32 next}
#            next: -1 = free slot, -2 = newest point of its cell's list
#   cells    0x9bcfd4 -> 0x4000 x 10 B {i32 head, i32 tail, i16 count}
#            head = newest, tail = oldest; the list runs tail -> head
#   cursor   0x9bcfd0, the ring slot the next point takes, wrapping at 0x10000
#
# FUN_004bf630 stamps FOUR points per call — (x,y), (x-16,y), (x-16,y-16),
# (x,y-16), 16-bit wrapping — each through FUN_004bf740. The engine's
# animation stepper FUN_004ee7b0 calls it on every pass that gets past its
# person gate - once per DRAWN frame in which a game turn ran
# (decodes/pray_pose_clock.md) - for every person
# whose VSTART record is 0, 0x28, 0x48 or 0xd8 (banks 0, 5, 9, 27: the wild
# man's run, the run, the run carrying wood, and an unnamed bank). There is no
# decay pass anywhere: a mark lasts until its ring slot comes round again
# (65,536 points later) or its cell passes 1500 points, when the cell's OWN
# oldest point is recycled instead. "Frequent use shows, rare use fades" is
# that FIFO and nothing else.
#
# The tile builders (low detail 0x4bed18, high 0x4bfdbc) walk a cell's list
# tail -> head and add 3 per point (max 12) to a 16x16 or 32x32 grid — texel
# (x & 0x1e0) >> 5 or (x & 0x1f0) >> 4 — then remap every tile texel through
# fade0 row 32 + level (FUN_004be330's `[0x970ae0 + level*256 + texel]`). Row
# 32 is fade0's identity and rows above it BRIGHTEN, so worn ground is PALER.
#
# Both halves are held to the engine's own execution by
# gamedata/oracle/footprints.json (test_engine_oracle).
#
# What this class adds for the GPU: the shader cannot walk lists, so the same
# levels are kept INCREMENTALLY — every point added or recycled updates one
# fine (16-unit) counter and rewrites one texel of a 64-layer R8 array, one
# layer per 16x16-cell block. `bake()` is the engine's algorithm verbatim and
# the test that the two agree is test_footprints.

const RING := 0x10000           # entries; the cursor wraps here (0x4bf658)
const CELLS := 0x4000
const CELL_CAP := 0x5dc         # 1500: past it a cell recycles its own oldest (0x4bf775)
const OFFSET := 0x10            # the 2x2 stamp: x-16, y-16 (0x4bf681, 0x4bf6bd)
const STEP := 3                 # per point in the builder (0x4bed7c)
const MAX_LEVEL := 12           # ...clamped here (0x4bed81)
const FREE := -1
const END := -2
# VSTART records the stepper stamps for (0x4ee8c6 switch): bank * 8.
const STAMP_BANKS := [0, 5, 9, 27]
# Cells per texture layer side: 8 x 8 layers of 16 x 16 cells.
const BLOCK := 16

var ex := PackedInt32Array()     # point x (engine units, 0..0xffff)
var ey := PackedInt32Array()
var enext := PackedInt32Array()
var head := PackedInt32Array()
var tail := PackedInt32Array()
var count := PackedInt32Array()
var cursor := 0

# Display state: fine (16-unit) point counts, and the level bytes of every
# layer at the current lattice (below).
var lattice := 16
var _fine := {}
var _dirty_layers := {}
var _tex: Texture2DArray = null
var stamps := 0                  # FUN_004bf630 calls since the last clear


func _init(n := 16) -> void:
	lattice = n
	clear()


func layer_px() -> int:
	return BLOCK * lattice


# 0x4bd650(1): every slot free, every cell empty, cursor 0.
func clear() -> void:
	ex.resize(RING)
	ey.resize(RING)
	enext.resize(RING)
	ex.fill(0)
	ey.fill(0)
	enext.fill(FREE)
	head.resize(CELLS)
	tail.resize(CELLS)
	count.resize(CELLS)
	head.fill(-1)
	tail.fill(-1)
	count.fill(0)
	cursor = 0
	stamps = 0
	_fine.clear()
	_alloc_layers()


func _alloc_layers() -> void:
	var px := layer_px()
	levels = PackedByteArray()
	levels.resize(64 * px * px)
	for i in range(64):
		_dirty_layers[i] = true


static func cell_of(x: int, y: int) -> int:
	return (((y >> 9) & 127) << 7) | ((x >> 9) & 127)


# WHERE a runner stamps: the position word +0x3d only moves ONCE A GAME TURN
# (12 a second), and the stepper FUN_004ee7b0 stamps a person at most once a
# turn (its turn gate, decodes/pray_pose_clock.md) — so each turn stamps the
# point he stood on at that turn, and a running brave (BRAVE_SPEED 70 units a turn, against a
# 16-unit stamp offset) lays dots 70 units apart, not a continuous line.
# Our people are DRAWN gliding between turns, so Main keeps each runner's
# position LATCHED at the last turn edge and stamps that: `edge` is true once
# a game turn has run. A runner not yet latched latches at once.
# Returns the engine position (x | y << 16 is NOT used; a Vector2i) to stamp.
static func latch(u: Dictionary, x: int, y: int, edge: bool) -> Vector2i:
	if edge or not u.has("foot_x"):
		u["foot_x"] = x
		u["foot_y"] = y
	return Vector2i(int(u["foot_x"]), int(u["foot_y"]))


# FUN_004bf630: four points around (x, y).
func stamp(x: int, y: int) -> void:
	stamps += 1
	x &= 0xffff
	y &= 0xffff
	var xl := (x - OFFSET) & 0xffff
	var yl := (y - OFFSET) & 0xffff
	_add(x, y)
	_add(xl, y)
	_add(xl, yl)
	_add(x, yl)


# One point: the ring slot, FUN_004bf740's recycle, then the link.
func _add(x: int, y: int) -> void:
	var idx := cursor
	cursor += 1
	if cursor >= RING:
		cursor = 0
	var c := cell_of(x, y)
	var e := idx if count[c] < CELL_CAP else tail[c]
	if enext[e] != FREE:
		# Unlink the TAIL of the cell the slot's old point lives in. When the
		# slot is not that tail (it can happen once a cell has recycled out of
		# ring order), the engine reuses the tail and leaves the slot linked.
		var oc := cell_of(ex[e], ey[e])
		var t := tail[oc]
		if head[oc] == t:
			head[oc] = -1
			tail[oc] = -1
		else:
			e = t
			tail[oc] = enext[t]
		enext[e] = FREE
		count[oc] -= 1
		_count_point(ex[e], ey[e], -1)
	ex[e] = x
	ey[e] = y
	enext[e] = END
	if head[c] == -1:
		head[c] = e
		tail[c] = e
	else:
		enext[head[c]] = e
		head[c] = e
	count[c] += 1
	_count_point(x, y, 1)


# The builder's footprint pass for one cell, verbatim: n = 16 (low detail,
# 32-unit texels) or 32 (high, 16-unit texels). Row-major, y down the rows.
func bake(c: int, n: int) -> PackedByteArray:
	var buf := PackedByteArray()
	buf.resize(n * n)
	var e := tail[c]
	while e >= 0:
		var sx: int
		var sy: int
		if n == 16:
			sx = (ex[e] & 0x1e0) >> 5
			sy = (ey[e] & 0x1e0) >> 5
		else:
			sx = (ex[e] & 0x1f0) >> 4
			sy = (ey[e] & 0x1f0) >> 4
		var i := sy * n + sx
		buf[i] = mini(MAX_LEVEL, buf[i] + STEP)
		e = enext[e]
	return buf


# The cell's list tail -> head, as (x | y << 16) — what the builder walks.
func walk(c: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	var e := tail[c]
	while e >= 0 and out.size() <= RING:
		out.append(ex[e] | (ey[e] << 16))
		e = enext[e]
	return out


# --- the GPU copy -------------------------------------------------------------
#
# Kept in FLAT members on purpose: a packed array inside an Array or Dictionary
# is copy-on-write, so editing one texel through a container copies the whole
# layer. `levels` is layer-major (one contiguous slice per layer) and `_fine`
# is a Dictionary of plain ints keyed (cell << 10) | (fy << 5) | fx, at most one
# key per live point.

var levels := PackedByteArray()


func _count_point(x: int, y: int, d: int) -> void:
	var c := cell_of(x, y)
	var fx := (x & 0x1f0) >> 4
	var fy := (y & 0x1f0) >> 4
	var k := (c << 10) | (fy << 5) | fx
	var v: int = int(_fine.get(k, 0)) + d
	if v == 0:
		_fine.erase(k)
	else:
		_fine[k] = v
	_write_texel(c, fx, fy)


func _fine_at(c: int, fx: int, fy: int) -> int:
	return int(_fine.get((c << 10) | (fy << 5) | fx, 0))


func _write_texel(c: int, fx: int, fy: int) -> void:
	var cx := c & 127
	var cy := c >> 7
	var n := lattice
	var sx: int
	var sy: int
	var pts: int
	if n == 32:
		sx = fx
		sy = fy
		pts = _fine_at(c, fx, fy)
	else:
		# A low-detail texel is exactly 2x2 fine texels ((x & 0x1e0) >> 5 is
		# ((x & 0x1f0) >> 4) >> 1), so its point count is their sum.
		sx = fx >> 1
		sy = fy >> 1
		pts = _fine_at(c, sx * 2, sy * 2) + _fine_at(c, sx * 2 + 1, sy * 2) \
			+ _fine_at(c, sx * 2, sy * 2 + 1) + _fine_at(c, sx * 2 + 1, sy * 2 + 1)
	var layer := (cy / BLOCK) * 8 + cx / BLOCK
	var px := layer_px()
	var lx := (cx % BLOCK) * n + sx
	var ly := (cy % BLOCK) * n + sy
	levels[layer * px * px + ly * px + lx] = mini(MAX_LEVEL, STEP * pts)
	_dirty_layers[layer] = true


# The level the shader will read for one display texel of cell c — for tests.
func level_at(c: int, sx: int, sy: int) -> int:
	var cx := c & 127
	var cy := c >> 7
	var px := layer_px()
	var layer := (cy / BLOCK) * 8 + cx / BLOCK
	return levels[layer * px * px + ((cy % BLOCK) * lattice + sy) * px
		+ (cx % BLOCK) * lattice + sx]


# Change the display lattice (Landscape Detail): the points are kept — they are
# positions, not pixels — and every layer is rebuilt from them.
func set_lattice(n: int) -> void:
	if n == lattice:
		return
	lattice = n
	_alloc_layers()
	for k in _fine:
		_write_texel(int(k) >> 10, int(k) & 31, (int(k) >> 5) & 31)
	_tex = null


func _layer_image(i: int) -> Image:
	var px := layer_px()
	return Image.create_from_data(px, px, false, Image.FORMAT_R8,
		levels.slice(i * px * px, (i + 1) * px * px))


# The texture the terrain shader samples, created on first use; flush() pushes
# the layers that changed since the last call.
func texture() -> Texture2DArray:
	if _tex == null:
		var imgs: Array[Image] = []
		for i in range(64):
			imgs.append(_layer_image(i))
		_tex = Texture2DArray.new()
		_tex.create_from_images(imgs)
		_dirty_layers.clear()
	return _tex


# Returns the layers pushed, or -1 when the texture had to be REBUILT because
# the layers no longer match its size (a save load pours a lattice from the
# run that wrote it over this one): the caller must rebind the new texture.
func flush() -> int:
	if _tex == null:
		texture()
		return 64
	if _tex.get_width() != layer_px():
		_tex = null
		texture()
		return -1
	var n := 0
	for i in _dirty_layers:
		_tex.update_layer(_layer_image(int(i)), int(i))
		n += 1
	_dirty_layers.clear()
	return n


func live_points() -> int:
	var n := 0
	for c in range(CELLS):
		n += count[c]
	return n
