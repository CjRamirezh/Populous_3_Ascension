extends RefCounted
#
# THE CONSTRUCTION SITE'S WOOD LIST — the region cache at 0x93a7a0 and every
# routine that touches it (FUN_00493540..FUN_00495520).
#
# DECODED 2026-10-22, docs/engine/decodes/wood_list.md; this file is a port of
# tools/wood_list_model.py (the spec; each method below names its routine) and
# is held case for case to the four session fixtures gamedata/oracle/wl_build /
# wl_query / wl_eval / wl_session by test_oracle_wood_list.
#
# WHAT IT IS. A cache of 120 SLOTS, one per construction site (or upgrading hut)
# keyed by the site's DOOR cell. A slot lists the 2x2 BLOCKS of wood within ring
# 16 of the door, sorted by `max + min/2` from the door to the block corner and,
# as the background evaluation reaches them, by the planned ROUTE length instead.
# A hauler is sent to the first tree in list order. Nothing beyond ring 16 is
# ever fetched; a block with no route, or one through a live enemy's territory,
# is excluded until the ground moves within 16 cells.
#
# COORDINATES. Everything here is the engine's packed half-cell coordinate
# `x | y << 8` (position >> 8); a CELL is `& 0xfefe`, its record index
# `(x & 0xfe) / 2 + 128 * ((y & 0xfe) / 2)`. The world is injected as an object
# the caller builds (the fixtures' staged world in the test, sim/WoodListWorld.gd
# in the game); it answers the questions the routines ask of the rest of the
# engine:
#
#   visible(owner, c) -> bool         the fog gate every routine repeats
#   on_cell(c) -> Array               thing ids on c's list, head (newest) first
#   wood_source(id) -> bool           scenery row flag 4 (trees 1..6, pile 11)
#   is_full(id) -> bool               FUN_004a8e10: the tree is claimed full
#   wood_of(id) -> int                scenery +0x84
#   thing_pos(id) -> Vector2i         engine position units (512 to a cell)
#   thing_owner(id) -> int            the person's owner (+0x2f)
#   live(id) -> bool                  a live thing of nonzero type
#   bldg_at(cell_index) -> int        cell[+8] & 0x3ff (the caller masks), 0 none
#   bldg_door(id) -> Array            [door x, door y (position units), need, have]
#   step_code(cell_index, person) -> int   FUN_005178d0 at the cell's centre
#   route(key, c, person) -> Array    [code, len, crossed]; code 1 = no route
#
# The territory byte cell[+0xf] bits 4..7 (the `crossed` mask of the route
# report) is written by the base-territory stamp FUN_004f6c20 / FUN_004f6cc0
# (GameAISim.territory_turn) and read through WoodListWorld.territory_reader,
# so the enemy-ground exclusion (class 2) can fire as in the engine
# (wood_list.md §11).

const Idle = preload("res://sim/Idle.gd")

const NSLOT := 120
const POOL := 0x1e00
const STEPS := [[0, 6], [7, 10], [11, 13], [14, 15], [16, 16]]   # s8 pairs at 0x5ca2e0
const REACH := 16                                              # [0x5ca2df + 2*5]
const EXPIRE := 0x140                                          # 320 turns without a query
const MAX_FOUND := 128                                         # 0x494176

# Block flags (+4): 1 in use, 2 route-evaluated, 4 EXCLUDED, 8 re-sort.
# Slot flags (+3): 1 live, 2 pending, 8 expired, 0x10 a usable block,
# 0x20 wood beyond the key cell.


class Block:
	var coord := 0
	var score := 0
	var flags := 1

	func _init(c: int, s: int) -> void:
		coord = c
		score = s

	func code() -> int:
		return coord | ((score & 0xffff) << 16) | (flags << 32)


class Slot:
	var b0 := 0        # +0 builder step
	var b1 := 0        # +1 steps (5, set at every reset)
	var owner := 0     # +2
	var flags := 0     # +3
	var key := 0       # +4
	var angle := 0     # +6
	var n8 := 0        # +8 blocks in the list
	var na := 0        # +0xa blocks not yet route-evaluated
	var nc := 0        # +0xc turns since a query (write-only)
	var ne := 0        # +0xe idle turns
	var person := 0    # +0x10 the thing that last asked
	var blocks: Array = []

	func _init() -> void:
		b1 = 5

	func clear() -> void:
		b0 = 0
		b1 = 0
		owner = 0
		flags = 0
		key = 0
		angle = 0
		n8 = 0
		na = 0
		nc = 0
		ne = 0
		person = 0
		blocks = []


var w = null                 # the injected world (see the header)
var slots: Array = []
var live := 0                # 0x93a770
var pending := 0             # 0x93a774
var U := 0                   # 0x93a778 blocks not yet route-evaluated
var R1 := 1                  # 0x93a77c build period
var R2 := 3                  # 0x93a780 maintenance period
var B1 := 2                  # 0x93a784 build budget
var B2 := 1                  # 0x93a788 maintenance budget
var T1 := 0                  # 0x93a78c
var T2 := 0                  # 0x93a790
var C1 := 0                  # 0x93a794 build cursor
var C2 := 0                  # 0x93a798 maintenance cursor
var pool := 0                # blocks in use, of POOL


func _init(world = null) -> void:
	w = world
	reset()


# FUN_00493a40 — the level start: memset the cache, every slot's +1 = 5, and the
# budgets from U = 0.
func reset() -> void:
	slots = []
	for i in range(NSLOT):
		slots.append(Slot.new())
	live = 0
	pending = 0
	U = 0
	T1 = 0
	T2 = 0
	C1 = 0
	C2 = 0
	pool = 0
	_budgets()


static func s8(v: int) -> int:
	v &= 0xff
	return v - 0x100 if v >= 0x80 else v


static func s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


static func bx(c: int) -> int:
	return c & 0xff


static func by(c: int) -> int:
	return (c >> 8) & 0xff


static func coord(x: int, y: int) -> int:
	return (x & 0xff) | ((y & 0xff) << 8)


# A packed half-cell coord's cell record index.
static func cell_index(c: int) -> int:
	return ((c & 0xfe) >> 1) + ((((c >> 8) & 0xfe) >> 1) << 7)


static func fold(d: int) -> int:
	d = absi(d)
	return 0x100 - d if d > 0x80 else d


# max + min/2 of the byte (half-cell) deltas, each folded at 0x80.
static func score(a: int, key: int) -> int:
	var dx := fold(bx(a) - bx(key))
	var dy := fold(by(a) - by(key))
	var hi := maxi(dx, dy)
	var lo := mini(dx, dy)
	return hi + (lo >> 1)


static func block_of(c: int) -> int:
	return c & 0xfcfc


# FUN_004503f0: isqrt of the torus-folded position deltas (0x10000 wrap).
static func dist_pos(ax: int, ay: int, bx_: int, by_: int) -> int:
	var dx := absi(ax - bx_)
	if dx > 0x8000:
		dx = 0x10000 - dx
	var dy := absi(ay - by_)
	if dy > 0x8000:
		dy = 0x10000 - dy
	return int(sqrt(float(dx * dx + dy * dy)))


# 0x93a77c..0x93a788, re-derived at every alloc / build end / release.
func _budgets() -> void:
	R1 = 1
	R2 = 3
	B1 = 2
	B2 = 1
	if U >= 1000:
		R2 = 1
		B2 = 3
	elif U >= 500:
		R2 = 1
		B2 = 2
	elif U >= 300:
		R2 = 1
		B2 = 1


func _find(cached: int, key: int) -> int:
	if cached >= 0 and cached < NSLOT and (slots[cached] as Slot).flags & 1 \
			and (slots[cached] as Slot).key == key:
		return cached
	for i in range(NSLOT):
		var s: Slot = slots[i]
		if s.flags & 1 and s.key == key:
			return i
	return -1


# FUN_004935c0(&plan+0x66, key, angle, person): find-or-allocate the key's slot.
# Returns [the plan's new cached index byte, the result] — the result is the
# slot (0xff when the table is full, and then the cached byte is left alone).
func alloc(cached: int, key: int, angle: int, person: int) -> Array:
	key &= 0xfefe
	var idx := _find(s8(cached), key)
	if idx == -1:
		var free := -1
		for i in range(NSLOT):
			if not (slots[i] as Slot).flags & 1:
				free = i
				break
		if free == -1:
			return [cached, 0xff]
		var s: Slot = slots[free]
		s.clear()
		s.b1 = 5
		s.flags |= 1
		s.key = key
		s.angle = angle & 0xffff
		live += 1
		s.flags |= 2
		pending += 1
		_budgets()
		idx = free
	var t: Slot = slots[idx]
	if person != 0:
		t.owner = w.thing_owner(person) & 0xff
		t.person = person
	else:
		t.owner = 0xff
		t.person = 0
	return [idx, idx]


func _end_pending(s: Slot) -> void:
	if s.flags & 2:
		s.flags &= ~2
		if pending > 0:
			pending -= 1
		_budgets()


func _unlink(s: Slot, b: Block) -> void:
	if not b.flags & 2:
		s.na -= 1
		U -= 1
	b.flags &= ~1
	s.blocks.erase(b)
	s.n8 -= 1
	pool -= 1


func _drop(s: Slot) -> void:
	_end_pending(s)
	for b in s.blocks.duplicate():
		_unlink(s, b)
	s.flags &= 0xf6
	live -= 1


# FUN_00493770(&plan+0x66, key): release a slot. Returns the plan's new cached
# byte (0xff when a slot was found).
func release(cached: int, key: int) -> int:
	var idx := _find(s8(cached), key & 0xfefe)
	if idx == -1:
		return cached
	_drop(slots[idx])
	return 0xff


# The sorted insert shared by the builder, FUN_00494f50 and the re-sort: after
# the last block whose score is LESS than the new one (ties: newest first).
func _insert(s: Slot, c: int, sc: int) -> Block:
	var after := -1
	var i := 0
	for b in s.blocks:
		if (b as Block).coord == c:
			return null
		if (b as Block).score < sc:
			after = i
		i += 1
	if pool >= POOL:
		return null
	pool += 1
	var nb := Block.new(c, sc)
	s.blocks.insert(after + 1, nb)
	s.n8 += 1
	s.na += 1
	U += 1
	return nb


# FUN_00493fa0, one builder step.
func build(s: Slot) -> void:
	var k := s8(s.b0)
	var r0 := 0
	var r1 := 0
	if k >= 0 and k < STEPS.size():
		r0 = int(STEPS[k][0])
		r1 = int(STEPS[k][1])
	var cells := Idle.walk(r0, r1, s.angle)
	var found: Array = []         # [block, score] in discovery order
	var seen := {}
	var kx := bx(s.key)
	var ky := by(s.key)
	for d in cells:
		var c := coord(kx + 2 * d.x, ky + 2 * d.y)
		if not w.visible(s.owner, c):
			continue
		var hit := false
		for i in w.on_cell(c):
			if not w.wood_source(i):
				continue
			var b := block_of(c)
			if seen.has(b):
				continue
			seen[b] = true
			found.append([b, score(b, s.key)])
			hit = true
			break
		if hit and found.size() >= MAX_FOUND:
			break
	for f in found:
		_insert(s, int(f[0]), int(f[1]))
	s.b0 = (s.b0 + 1) & 0xff
	if not s8(s.b1) > s8(s.b0):
		_end_pending(s)


# FUN_00493af0, once per game turn (turn step 4, before every think).
func turn() -> void:
	if live <= 0:
		return
	T1 -= 1
	if T1 <= 0:
		var budget := B1
		var c := 0
		if budget != 0 and pending > 0:
			var guard := 0
			while true:
				if pending <= 0:
					break
				c = C1
				var seen := 0
				while budget != 0 and pending > 0 and seen < live:
					if c >= NSLOT:
						c = 0
					var s: Slot = slots[c]
					if s.flags & 1:
						seen += 1
						if s.flags & 2:
							budget -= 1
							build(s)
					c += 1
				if budget == 0:
					break
				guard += 1
				if guard > 1000:
					break
		C1 = c
		T1 = R1
	T2 -= 1
	if T2 <= 0:
		C2 = maintain(C2, B2)
		T2 = R2
	var counted := 0
	var expire := false
	for s in slots:
		if counted >= live:
			break
		if not s.flags & 1:
			continue
		s.nc = (s.nc + 1) & 0xffff
		counted += 1
		if s.person != 0 and not w.live(s.person):
			s.person = 0
		s.ne = (s.ne + 1) & 0xffff
		if s16(s.ne) > EXPIRE:
			s.flags |= 8
			expire = true
	if expire:
		for s in slots:
			if s.flags & 8:
				_drop(s)


# FUN_00494d10(key, block, person, &score, owner): 1 nothing reachable, 0 a
# route through own / neutral ground, 2 through a live enemy's. Returns
# [result, length] (length -1 when nothing was routed).
func evaluate(key: int, blk: int, person: int, owner: int) -> Array:
	for e in cell_order(key, blk):
		var c: int = e[1]
		if w.step_code(cell_index(c), person) != 0:           # FUN_005178d0 at the centre
			continue
		if first_source(c, owner) == 0:
			continue
		var r: Array = w.route(key, c, person)
		if int(r[0]) == 1:
			continue
		var enemy: int = int(r[2]) & ~(1 << (w.thing_owner(person) & 31)) & 0xff
		return [2 if enemy != 0 else 0, int(r[1]) & 0xffff]
	return [1, -1]


# FUN_00494a20(cursor, budget), the background route evaluation.
func maintain(cursor: int, budget: int) -> int:
	var c := 0
	if budget == 0 or U <= 0:
		return 0
	var passes := 0
	while true:
		var seen := 0
		c = cursor
		if budget == 0:
			return c
		passes += 1
		if passes > 100000:
			return c          # a safety stop; unreachable on a consistent cache
		while true:
			if U <= 0 or live <= seen:
				break
			if c >= NSLOT:
				c = 0
			var s: Slot = slots[c]
			if s.flags & 1:
				seen += 1
				if s.person == 0:
					budget -= 1
					if budget == 0:
						c += 1
				else:
					var resort := false
					if budget != 0:
						var e: Block = null
						if s.na > 0:
							for b in s.blocks:
								if not (b as Block).flags & 2:
									e = b
									break
						if e != null:
							var old := e.score
							var res := evaluate(s.key, e.coord, s.person, s.owner)
							if int(res[1]) >= 0:
								# FUN_00494d10 writes the length for an enemy-ground
								# route (2) as well as a good one
								e.score = s16(int(res[1]))
							if int(res[0]) == 0:
								if e.score != old:
									resort = true
									e.flags |= 8
							else:
								e.flags |= 4
							e.flags |= 2
							s.na -= 1
							U -= 1
							refresh(s)
							budget -= 1
					if resort:
						var e2: Block = null
						for b in s.blocks:
							if (b as Block).flags & 8:
								e2 = b
								break
						var fl := e2.flags
						var cd := e2.coord
						var sc := e2.score
						_unlink(s, e2)
						var nb := _insert(s, cd, sc)
						if nb != null:
							s.na -= 1
							U -= 1
							nb.flags = fl & 0xf7
			if budget == 0:
				return c
			c += 1
			if budget == 0:
				break
		if budget == 0 or U <= 0:
			return c
	return c


# FUN_00495390: slot flags 0x10 (a usable block) / 0x20 (wood beyond the slot's
# own cell).
func refresh(s: Slot) -> void:
	s.flags &= 0xcf
	var own := s.key & 0xfcfc
	for b in s.blocks:
		var blk: Block = b
		if blk.flags & 4:
			continue
		s.flags |= 0x10
		if blk.coord != own:
			s.flags |= 0x20
			return
		var x := bx(blk.coord)
		var y := by(blk.coord)
		for c in [blk.coord, coord(x, y + 2), coord(x + 2, y + 2), coord(x + 2, y)]:
			if c == s.key:
				continue
			if first_source(c, s.owner) != 0:
				s.flags |= 0x20
				return


# FUN_00494720: the block's four cells, nearest the key first (a stable sort).
# Returns [[score, cell], ...].
func cell_order(key: int, blk: int) -> Array:
	var x := bx(blk)
	var y := by(blk)
	var es: Array = []
	for c in [blk, coord(x, y + 2), coord(x + 2, y + 2), coord(x + 2, y)]:
		es.append([score(c, key), c])
	# stable insertion sort on the score (the engine's bubble sort)
	for i in range(1, es.size()):
		var e: Array = es[i]
		var j := i - 1
		while j >= 0 and int((es[j] as Array)[0]) > int(e[0]):
			es[j + 1] = es[j]
			j -= 1
		es[j + 1] = e
	return es


# The cell's first visible wood source (optionally not FULL), or 0.
func first_source(c: int, owner: int, need_free := false) -> int:
	if not w.visible(owner, c):
		return 0
	for i in w.on_cell(c):
		if w.wood_source(i) and (not need_free or not w.is_full(i)):
			return i
	return 0


# FUN_00494490(cell, owner): the cell is the door of a neighbouring
# building/plan whose outstanding wood its free trees cannot exceed.
func reserved(c: int, owner: int) -> bool:
	var x := bx(c)
	var y := by(c)
	var ids: Array = []
	var any := false
	for n in [coord(x + 2, y), coord(x - 2, y), coord(x, y + 2), coord(x, y - 2)]:
		var i: int = int(w.bldg_at(cell_index(n)))
		ids.append(i)
		if i != 0:
			any = true
	if not any:
		return false
	var need := 0
	for i in ids:
		if i != 0 and w.live(i):
			var d: Array = w.bldg_door(i)
			if coord((int(d[0]) >> 8) & 0xfe, (int(d[1]) >> 8) & 0xfe) == c:
				need += int(d[2]) - int(d[3])
	var wood := 0
	if w.visible(owner, c):
		for i in w.on_cell(c):
			if w.wood_source(i) and not w.is_full(i):
				wood += s16(w.wood_of(i))
	return wood <= need


# FUN_00494360(slot, block, skip_own, first_pass)
func pick(s: Slot, blk: int, skip_own: bool, first: bool) -> int:
	for e in cell_order(s.key, blk):
		var c: int = e[1]
		if skip_own and c == s.key:
			continue
		if first and reserved(c, s.owner):
			continue
		var t := first_source(c, s.owner, true)
		if t != 0:
			return t
	return 0


# FUN_00493d50(block, owner): any of the four cells holds a wood source.
func has_wood(blk: int, owner: int) -> bool:
	var x := bx(blk)
	var y := by(blk)
	for c in [blk, coord(x, y + 2), coord(x + 2, y + 2), coord(x + 2, y)]:
		if first_source(c, owner) != 0:
			return true
	return false


# FUN_00493910(slot, &out, person, wait, skip_own) -> [ret, thing]: ret 0 found
# (thing is the tree), 1 pending, 2 no slot, 3 nothing.
func query(idx: int, person: int, wait: bool, skip_own: bool, out := 0) -> Array:
	if idx == -1 or idx == 0xff or not (s8(idx) >= 0 and s8(idx) < NSLOT):
		return [2, out]
	var s: Slot = slots[s8(idx)]
	if not s.flags & 1:
		return [2, out]
	s.ne = 0
	s.person = person
	if wait and s.flags & 2:
		return [1, out]
	for b in s.blocks.duplicate():
		if not has_wood((b as Block).coord, s.owner):
			_unlink(s, b)
	refresh(s)
	s.nc = 0
	if s.n8 == 0:
		return [3, out]
	for first in [true, false]:
		for b in s.blocks:
			if (b as Block).flags & 4:
				continue
			out = pick(s, (b as Block).coord, skip_own, first)
			if out != 0:
				return [0, out]
	return [3, out]


# FUN_00494f50(thing): a wood source appeared (created / revealed) — into every
# live slot whose key-cell centre is within 16 cells.
func insert(thing: int) -> void:
	var p: Vector2i = w.thing_pos(thing)
	var tc := coord((p.x >> 8) & 0xff, (p.y >> 8) & 0xff)
	var counted := 0
	for s in slots:
		if counted >= live:
			break
		if not s.flags & 1:
			continue
		counted += 1
		if not w.visible(s.owner, tc):
			continue
		var cx := ((bx(s.key) & 0xfe) + 1) * 0x100
		var cy := ((by(s.key) & 0xfe) + 1) * 0x100
		if not dist_pos(cx, cy, p.x, p.y) < REACH * 0x200:
			continue
		var b := tc & 0xfcfc
		_insert(s, b, score(b, s.key))


# FUN_004951b0(coord, r): ground moved — forget every evaluation of a slot
# within 16 cells of the edit (r < 2: nothing; r >= 7: four points).
func invalidate(c: int, r: int) -> void:
	r = s16(r)
	if live <= 0 or r <= 1:
		return
	c &= 0xfefe
	var x := bx(c)
	var y := by(c)
	var pts: Array = []
	if r <= 6:
		pts = [c]
	else:
		var d := (2 * r) & 0xff
		pts = [coord(x - d, y + d), coord(x + d, y + d), c, coord(x - 2 * d, y)]
	var counted := 0
	for s in slots:
		if counted >= live:
			break
		if not s.flags & 1:
			continue
		counted += 1
		var cx := ((bx(s.key) & 0xfe) + 1) * 0x100
		var cy := ((by(s.key) & 0xfe) + 1) * 0x100
		for p in pts:
			if dist_pos(cx, cy, (bx(p) & 0xfe) << 8, (by(p) & 0xfe) << 8) < REACH * 0x200:
				for b in s.blocks:
					var blk: Block = b
					if blk.flags & 2:
						blk.flags &= ~2
						s.na += 1
						U += 1
					blk.flags &= ~4
				break


# --- the hut's three small helpers (READ, no fixture) --------------------------

# FUN_00493540(slot): every block route-evaluated (`+0xa < 1`); 0xff -> false.
func all_evaluated(idx: int) -> bool:
	if idx == 0xff or idx == -1:
		return false
	var i := s8(idx)
	if i < 0 or i >= NSLOT:
		return false
	return s16((slots[i] as Slot).na) <= 0


# FUN_00493560(slot, which): slot flag 0x20 (which != 0) or 0x10.
func slot_flag(idx: int, which: bool) -> bool:
	if idx == 0xff or idx == -1:
		return false
	var i := s8(idx)
	if i < 0 or i >= NSLOT:
		return false
	var f: int = (slots[i] as Slot).flags
	return (f & 0x20) != 0 if which else (f & 0x10) != 0


# FUN_004935a0(slot): the keepalive — idle turns back to 0.
func keepalive(idx: int) -> void:
	if idx == 0xff or idx == -1:
		return
	var i := s8(idx)
	if i >= 0 and i < NSLOT:
		(slots[i] as Slot).ne = 0


# The whole cache state in the fixtures' encoding: [globals, plan bytes, live
# slots [i, b0, b1, owner, flags, key, angle, n8, na, nc, ne, person, [blocks]]].
func dump(plans: Array) -> Array:
	var g := [live, pending, U, R1, R2, B1, B2, T1, T2, C1, C2]
	var sl: Array = []
	for i in range(NSLOT):
		var s: Slot = slots[i]
		if s.flags & 1:
			var bl: Array = []
			for b in s.blocks:
				bl.append((b as Block).code())
			sl.append([i, s.b0, s.b1, s.owner, s.flags, s.key, s.angle, s.n8,
				s.na & 0xffff, s.nc, s.ne, s.person, bl])
	return [g, plans.duplicate(), sl]
