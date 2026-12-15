extends RefCounted
#
# WOOD PILES — scenery subtype 11, wood lying on the ground as a thing.
#
# Decoded 2026-10-15 from D3DPopTB.exe (docs/engine/construction.md §3.10,
# docs/formats/lightning.md "Scenery set alight"). The engine's scenery table
# row (0x5a79b4 + 24*11) is `64 00 00 00 00 00 17 00 ...`:
#
#   +0x00  100      the wood a pile holds (and its MAX — FUN_004a79f0 caps at it)
#   +0x04  0        no DORMANT_TIME: a pile that loses wood is simply deleted
#   +0x06  0x17     graphic VALUE 23, with graphic KIND 0 (the word at
#                   0x5a79b0 + 24*11) -> anim record 0 (`01 01 00 00 ...`,
#                   class 1, one frame, tint 0xf0): HFX sprite 23, a 17x11
#                   stack of logs — a BILLBOARD, not a model
#   +0x10  0x64     flag 4 (a wood source the hauler's search accepts — the
#                   same bit the trees carry), 0x20 (BURNABLE), 0x40
#   +0x12  0x41     no 0x04: the Blast shockwave does not mark it; no 0x80
#
# THE CREATE, FUN_004a6cc0 (via the scenery create switch at 0x4a6035):
#   owner 0xff; FUN_004a8660 moves the point to the first cell of rings 0..16
#   (the ring walker FUN_0049a2f0(2, 0, 0, 0x10), data/MWSEARCH.DAT) that is
#   either WATER (terrain class without the solid bit and without a coast
#   shape) or solid ground carrying none of cell flags 0x606 and passing the
#   slope mask on all four half-cells; snapped to that cell's centre; nudged
#   TOWARD a neighbouring building or plan whose door point lies in this cell
#   by FUN_004a8ce0 (`door_nudge`); jittered
#   `0x20 - (rand & 0x3f)` on x then y (two game-RNG draws); state 4;
#   `+0x14 |= 0x300` (knockable); wood = the row's 100 (FUN_004a79f0 from 0).
#
# ITS LIFE. State 4's think (FUN_004a73d0) only drops it to the ground and,
# when the ground under it is NOT solid (FUN_0044f980 == 0), sends it to state
# 2, whose think (FUN_004a6fd0) sinks it: z += row[+8] = 0, then
# `z <= ground + row[+0xa] (0)` kills it (FUN_004a6e20) — so a pile on water is
# gone in two turns. On land a pile STAYS in state 4: it never reaches the
# state-1 think, which is why it never grows (FUN_004a6f40) and why a FIRE's
# kill bit cannot light it (FUN_004a80b0 is only called from state 1) — only
# the direct ignitions (FUN_004a7b60: Blast's effect 5, Lightning) burn a pile.
# The scenery think's tail ages EVERY subtype-11 thing: `+0x99` counts up and
# at 0x2a30 = 10800 turns (15 minutes) it dies (0x4a6657..0x4a6676).
#
# WHO MAKES ONE (every `FUN_004ed8a0(5, 0xb, 0xff, pos)` in the exe):
#   0x4980fb  FUN_004980a0 — the TORNADO's building hit: one pile, then -100
#             wood off the building (wired: Main on the tornado's hit event)
#   0x4d58e3  FUN_004d58c0 — command 9, a person dropping what he carries,
#             one pile per 100 (the AI's FETCH_WOOD; not run here)
#   0x4d7869, 0x4d7b77  FUN_004d73e0 — state 19, the standing slot: a person
#             still carrying wood puts it down when he settles (modelled:
#             Idle's settle -> PersonCommands.drop_carried_here; 0x4d7b77,
#             the shaman's stand, is not)
#   0x432fe7  FUN_00432df0 — the command START of a gather (type 7) drops a
#             held load at his feet unless the command retired before it was
#             a gather (`+0x77 & 0x80`): PersonCommands.command_start
#   0x4d8c86  FUN_004d83b0 — state 23 (a preacher's listener); 0x4e0b58
#             FUN_004e0af0 — state 41: both drop carried wood the same way
#   0x502c70  FUN_005029d0 — a thing whose +0x77 counts loads (`push 0xb` per
#             load at the ground); unread beyond the call
#
# WHO TAKES ONE. It is a wood source like a tree (row flag 4): the hauler's
# claim (FUN_004a8e20) and take (FUN_004a7860 -> FUN_004a79f0) are the
# generic scenery routines, so a brave lifts all 100 in one stroke and the
# pile, below 100, is deleted with no dormant successor (`cmp eax, 0xb` at
# 0x4a7a4f). Job 7's step 0x16 checks for a pile on the site cell first
# (FUN_00493f10). sim/Construction.gd `_seek_source` asks this module.
#
# THE TORNADO CARRIES A PILE (tornado.md §3.7). Its scenery case links any
# pile on a cell it scans (`if (!live(t[+0x91])) { t[+0x91] = T; +0x10 |=
# 0x400 }`, 0x50f923..), and a pile on land never leaves state 4, whose think
# (FUN_004a73d0) runs, while airborne (`+0x11 & 4`): the follow FUN_004a8220
# (up the 19-step spiral, then thrown; the link cleared at the throw) and the
# physics; on landing it stays in state 4 on land, and on water goes to state 2
# and sinks (0x4a7443..0x4a7456). `capture` / `_fly_turn`, on DebrisFlight's
# port of the same follow and ballistic step (movement class 0, the record's
# cleared `+0x30`). The link makes NO draw: the record is the pile's own, as
# its create left it (carry counter 0, no velocity), so `capture` builds the
# flight record without any; the follow's draws (the spiral's FUN_0049bcf0, the
# reseed and the throw angle) are on the GAME stream (`rand`). Held turn by
# turn to FUN_004a73d0 by the `pile_flight_turns` oracle.
#
# STACKING (wood_visuals.md §5, DECODED 2026-10-26): there is none in the
# data. Every load is its own 100-wood thing (FUN_004a79f0 clamps the field to
# the row's 100, and the scenery create switch 0x4a6035 calls FUN_004a6cc0 with
# no search for a pile already there); its z is the dropper's (0x4eda57 copies
# the point's x, y, z) and its graphic is the row's 23 for life. Several loads
# dropped on one spot land on ONE cell, each jittered 1/16 cell, and the
# overlapping billboards read on screen as a heap.

const PopWorld = preload("res://sim/World.gd")
const DebrisFlight = preload("res://sim/DebrisFlight.gd")
const Idle = preload("res://sim/Idle.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

const PILE_SUBTYPE := 11
const PILE_WOOD := 100                 # [0x5a79b4 + 24*11]
# The pile's look (HFX sprite 23, anim record 0's plain tint 0xf0, sunk 32
# units, the hfx-22 ground decal) lives with the other sprite scenery in
# render/ScenerySprites.gd (GRAPHIC[PILE], TINT), which Main draws from.
const PLACE_RINGS := 0x10              # FUN_004a8660: FUN_0049a2f0(2, 0, 0, 0x10)
const JITTER := 0x20                   # `0x20 - (rand & 0x3f)`, 0x4a6d0b / 0x4a6d33
const EXPIRE_TURNS := 0x2a30           # `cmp eax, 0x2a30` at 0x4a6669
const SINK_TURNS := 2                  # state 4 -> 2 -> FUN_004a6e20 on water
const LEASE_TURNS := 0x40              # FUN_004a8e20's `+0x32 = 0x40`, as a tree's

var piles := {}                        # id -> pile Dictionary
var events: Array = []
var world = null
var buildings = null                   # blocks_cell(x, y): cell flag 0x200
var planned: Callable = Callable()     # (cell) -> bool: cell flag 0x400
# (id) -> void: a pile was just made - the site wood lists take it in
# (FUN_004a61ac calls FUN_00494f50 for every wood source the scenery creator makes).
var on_new: Callable = Callable()
var rand: Callable = Callable()        # the game RNG (People.rand)
# (hx, hy) -> bool: one half-cell bit of mask A. A test seam for the pile_spot
# oracle, which stages the bitmap itself; unset, EnginePhysics answers.
var half_ok: Callable = Callable()
# () -> int: the cell-list arrival stamp (Construction.arrive_stamp). The
# engine pushes a thing on the HEAD of its cell's list when it is placed
# (FUN_004ee470) and again whenever it moves to another cell (FUN_004ee580),
# so a cell's list is newest ARRIVAL first across every kind (mover.md 6.2).
# Unset (the unit tests), the pile id stands in for it.
var arrive_fn: Callable = Callable()
var _next_id := 1


func _arrive(id: int) -> int:
	return int(arrive_fn.call()) if arrive_fn.is_valid() else id


# FUN_004a6cc0 at the engine point (x, y). Returns the pile, or {} when the ring
# search found nowhere at all (FUN_004a8660 answered 0; the engine still makes
# the thing where it was asked — we do the same).
#
# `fresh` is for a pile made by a think that runs BEFORE this module's pass in
# the same sim tick (the tornado's building hit, from `_tick_people`): the
# engine pushes the new thing at the HEAD of the live list, behind the walker,
# so it does not think that turn (turn_order.md §1 rule 3, §5) - its sink, its
# lease and its age all start next turn. A pile made after the pass (the
# build loop, `_tick_buildings`) needs no flag: the next pass IS its next turn.
# () -> int: the type-5 creation counter (Construction.scenery_phase) - a pile
# is a scenery thing and advances it like any other (0x4eda35).
var phase_tick: Callable = Callable()
# (cell) -> Vector2i or null: the door point of the building or plan named by
# the cell's +8 when it carries 0x200 / 0x400 (Construction.door_of_cell).
var door_at: Callable = Callable()
# (tornado id) -> {x, y, z} of a live tornado, {} when gone (Tornado.find).
var tornado_find: Callable = Callable()

# FUN_004a8ce0: neighbours +y, +x, -y, -x (jump table 0x4a8df8) and the push
# toward each (0x4a8d26..0x4a8d58).
const NUDGE := [[0, 1, 0, 0xc8], [1, 0, 0xc8, 0], [0, -1, 0, -0xc8], [-1, 0, -0xc8, 0]]


# FUN_004a8ce0(pt), pt the snapped cell centre: the FIRST neighbour carrying a
# building or plan (cell+1 & 6, cell+8 a live thing) whose door point
# (FUN_004b9fc0 for a plan, FUN_004044b0 for a building) lies in pt's own cell
# (`(pt ^ door) & 0xfe00 == 0` on both axes) pushes pt 0xc8 toward it.
func door_nudge(px: int, py: int) -> Vector2i:
	if not door_at.is_valid():
		return Vector2i(px, py)
	var c := Vector2i((px >> 9) & 127, (py >> 9) & 127)
	for nb in NUDGE:
		var d = door_at.call(Vector2i(PopWorld.wrapc(c.x + int(nb[0])), PopWorld.wrapc(c.y + int(nb[1]))))
		if not (d is Vector2i):
			continue
		var dv: Vector2i = d
		if ((px ^ dv.x) & 0xfe00) == 0 and ((py ^ dv.y) & 0xfe00) == 0:
			return Vector2i((px + int(nb[2])) & 0xffff, (py + int(nb[3])) & 0xffff)
	return Vector2i(px, py)


func create(x: int, y: int, fresh := false) -> Dictionary:
	var cell := place_cell(Vector2i((x >> 9) & 127, (y >> 9) & 127))
	var px: int = cell.x * 512 + 0x100
	var py: int = cell.y * 512 + 0x100
	var nd := door_nudge(px, py)
	px = nd.x
	py = nd.y
	px = (px + JITTER - (_rand() & 0x3f)) & 0xffff
	py = (py + JITTER - (_rand() & 0x3f)) & 0xffff
	var id := _next_id
	_next_id += 1
	if phase_tick.is_valid():
		phase_tick.call()
	var p := {"id": id, "x": px, "y": py, "wood": PILE_WOOD, "age": 0,
		"claims": 0, "lease": 0, "full": false, "sink": -1, "fresh": fresh,
		"arr": _arrive(id)}
	if world != null and not _solid(cell):
		p["sink"] = SINK_TURNS
	piles[id] = p
	events.append({"kind": "pile_new", "pile": p})
	if on_new.is_valid():
		on_new.call(id)
	return p


# FUN_004d58c0(person, scatter): a person drops what he carries at his feet,
# ONE PILE PER STARTED 100 (the loop is `while w > 0`, `sub ebp, 0x64` at
# 0x4d58fd), so a remainder still makes a whole pile: 150 carried -> two piles,
# 200 wood on the ground. A create that fails stops the loop and the wood left
# stays on him. Sound 0xb per pile, the "scatter" 0x4ee580 per pile when asked.
# DECODED 2026-10-21 (ai-computer-player.md): 0x4ee580 is the engine's generic
# SET-POSITION onto the person's EXACT x, y, z (`&person[+0x3d]`) - no offset,
# no randomness - so there is nothing to move; it is counted only. Held case for case to the exe by
# test_oracle_drop_carried (gamedata/oracle/drop_carried.json).
#
# `create_fn` (x, y) -> Dictionary replaces `create` — a test seam for the
# oracle's "create fails at call #n" cases ({} = failed). Returns
# {piles, attempts, sounds, scatters, left}: `left` is the new `+0x78`.
func drop_carried(x: int, y: int, wood: int, scatter := false,
		create_fn := Callable()) -> Dictionary:
	var out := {"piles": [], "attempts": 0, "sounds": 0, "scatters": 0, "left": 0}
	var w := wood
	while w > 0:
		out["attempts"] = int(out["attempts"]) + 1
		var t: Dictionary = create_fn.call(x, y) if create_fn.is_valid() else create(x, y)
		if t.is_empty():
			break
		(out["piles"] as Array).append(t)
		if scatter:
			out["scatters"] = int(out["scatters"]) + 1     # 0x4ee580 = set-position to the person's own x, y, z: no offset
		w -= PILE_WOOD
		out["sounds"] = int(out["sounds"]) + 1
	out["left"] = maxi(w, 0)
	return out


# FUN_004a8660's spot: rings 0..16 from `c`, the first cell that is water, or
# solid ground free of a building and a planned site and passable.
func place_cell(c: Vector2i) -> Vector2i:
	if world == null:
		return c
	for o in Idle.walk(0, PLACE_RINGS, 0):
		var n := Vector2i(PopWorld.wrapc(c.x + o.x), PopWorld.wrapc(c.y + o.y))
		var fl: int = int(world.terrain_class_flags(n.x, n.y))
		if (fl & PopWorld.CLASS_COAST) != 0:
			continue
		if (fl & PopWorld.CLASS_SOLID) == 0:
			return n
		if buildings != null and buildings.blocks_cell(n.x, n.y):
			continue
		# FUN_004a8660's `& 0x606` includes 0x4, the level's NO_ENTRY fence...
		if world.no_entry_at(n.x, n.y):
			continue
		# ...and 0x2, OBSTACLE (FUN_0044fad0, sim/CellObstacle.gd): a cell
		# holding a tree, head, pillar, portal, island or bridge takes no pile.
		# A pile is NOT an obstacle itself (row flag 0x80000 clear), so it never
		# keeps a second pile off its cell: loads dropped on one spot all land
		# on that one cell (docs/engine/decodes/wood_visuals.md §5).
		if world.has_method("obstacle_flag") and world.obstacle_flag(n.x, n.y):
			continue
		if planned.is_valid() and bool(planned.call(n)):
			continue
		# ALL FOUR half-cells of mask A `[0x96aa74]` (0x4a8788, 0x4a87af,
		# 0x4a87d9, 0x4a87f6: (2x, 2y), (2x+1, 2y), (2x, 2y+1), (2x+1, 2y+1)),
		# not the one at the cell corner. Held by test_oracle_pile_spot.
		if not _cell_mask_ok(n):
			continue
		return n
	return c


func _cell_mask_ok(n: Vector2i) -> bool:
	if not half_ok.is_valid():
		return Phys.cell_mask_ok(world, n.x, n.y)
	for q in 4:
		if not bool(half_ok.call(n.x * 2 + (q & 1), n.y * 2 + (q >> 1))):
			return false
	return true


func _solid(c: Vector2i) -> bool:
	return (int(world.terrain_class_flags(c.x, c.y)) & PopWorld.CLASS_SOLID) != 0


func _rand() -> int:
	return int(rand.call()) if rand.is_valid() else 0


func has(id: int) -> bool:
	return piles.has(id)


func wood_of(id: int) -> int:
	return int(piles[id]["wood"]) if piles.has(id) else 0


func cell_of(id: int) -> Vector2i:
	if not piles.has(id):
		return Vector2i(-1, -1)
	var p: Dictionary = piles[id]
	return Vector2i((int(p["x"]) >> 9) & 127, (int(p["y"]) >> 9) & 127)


# The piles on a cell in the cell list's order: newest ARRIVAL first.
func at_cell(c: Vector2i) -> Array:
	var out: Array = []
	for id in piles:
		if cell_of(int(id)) == c:
			out.append(int(id))
	out.sort_custom(func(a, b): return int(piles[a].get("arr", a)) > int(piles[b].get("arr", b)))
	return out


# FUN_004a8e10 — the hauler's "may I go to this one": not FULL.
func available(id: int) -> bool:
	return wood_of(id) > 0 and not bool(piles[id]["full"])


# FUN_004a8e20 — a hauler claims it: FULL at max(1, wood / 100) claims.
func claim(id: int) -> void:
	if not piles.has(id):
		return
	var p: Dictionary = piles[id]
	if bool(p["full"]) or int(p["wood"]) <= 0:
		return
	p["lease"] = LEASE_TURNS
	p["claims"] = int(p["claims"]) + 1
	if int(p["claims"]) >= maxi(1, int(p["wood"]) / 100):
		p["full"] = true


# FUN_004a79f0(pile, delta, -1): the generic wood change. Below 100 the pile is
# deleted, never with a dormant successor (subtype 11). Returns the wood left
# (0 when it went).
func change(id: int, delta: int) -> int:
	if not piles.has(id):
		return 0
	var p: Dictionary = piles[id]
	var w := clampi(int(p["wood"]) + delta, 0, PILE_WOOD)
	if delta < 0:
		p["full"] = false
		if int(p["claims"]) > 0:
			p["claims"] = int(p["claims"]) - 1
	if w < 100:
		remove(id, "taken" if delta < 0 else "gone")
		return 0
	p["wood"] = w
	return w


# FUN_004a7860(pile, person, amount): what a hauler's stroke lifts.
func take(id: int, amount: int) -> int:
	var have := wood_of(id)
	var t := mini(amount, have)
	if t <= 0:
		return 0
	change(id, -t)
	return t


# FUN_004ef180 / FUN_004a6e20 — the thing is gone.
func remove(id: int, why := "gone") -> void:
	if not piles.has(id):
		return
	var p: Dictionary = piles[id]
	piles.erase(id)
	events.append({"kind": "pile_gone", "pile": p, "why": why})


# The events raised outside `turn` (a create, a hauler's take), for a caller
# that wants them drawn this turn.
func take_events() -> Array:
	var out := events
	events = []
	return out


# The tornado's scenery case on a pile (0x50fa05..): `if (!live(t[+0x91]))
# { t[+0x91] = T; t[+0x10] |= 0x400 }`. The link `+0x91` belongs to the PILE,
# not to one flight: it is cleared only when the follow throws (0x4a73f9), and
# landing leaves it alone. So a pile that was re-linked in mid-flight and then
# came down still names the live funnel, and that funnel never lifts it again
# (its scans see a live link, and nothing else sets the airborne bit). A pile
# resting with no link, or a dead one, is lifted from spiral step 0: the
# landing's `+0x2d = 0` (0x4a741a) is our dropping of `fl`.
func capture(id: int, tid: int, ground_z: int) -> void:
	if not piles.has(id):
		return
	var p: Dictionary = piles[id]
	if _link_live(p):
		return
	var fl = p.get("fl", null)
	if not (fl is Dictionary):
		# The pile's own record: z its +0x41 (the ground under its point -
		# `ground_z` only when there is no world), no velocity, carry counter
		# +0x2d 0 (cleared at create, and again at every landing, 0x4a741a),
		# and its physics FUN_004e6d00 (no touchdown bounce). No draw.
		var px := int(p["x"])
		var py := int(p["y"])
		fl = {"x": px, "y": py,
			"z": Phys.ground_at(world, px, py) if world != null else ground_z,
			"vx": 0, "vy": 0, "vz": 0, "heading": 0, "climb": 0, "speed": 0,
			"spin": [0, 0, 0], "follow": -1, "step": 0, "air": false,
			"held": false, "pre": false, "phys": false, "frame": false,
			"e6d00": true}
		p["fl"] = fl
	p["link"] = tid
	fl["air"] = true


func _link_live(p: Dictionary) -> bool:
	var l := int(p.get("link", -1))
	return l >= 0 and tornado_find.is_valid() \
		and not (tornado_find.call(l) as Dictionary).is_empty()


func piles_on(c: Vector2i) -> Array:
	var out: Array = []
	for id in piles:
		var p: Dictionary = piles[id]
		if ((int(p["x"]) >> 9) & 127) == c.x and ((int(p["y"]) >> 9) & 127) == c.y:
			out.append(int(id))
	return out


# FUN_004a73d0's airborne arm (0x4a73d5..0x4a741a):
#
#     if (t[+0x91]) { if (!FUN_004a8220(t, t[+0x91])) t[+0x91] = 0; }
#     FUN_004e6d00(t);              // EVERY airborne turn, carried or not
#     if (!(t[+0x11] & 4)) { t[+0x2d] = 0; on water: state 2, the sink }
#
# The physics is not an "else" of the follow: it runs whatever the follow
# answered. While the spiral holds the pile (`+0x0c & 0x4000`) it returns at
# once (0x4e6d17); on the throw turn it moves the pile; and when the follow
# answers 1 WITHOUT holding it — a pile the scan re-linked after its throw,
# whose step is already past 19 (`jae 0x4a829c`, "leave it alone") — the
# pile simply keeps flying and lands. Read as an else, such a pile froze in
# mid-air at the top of the spiral for the funnel's whole remaining life
# (into the 24 dissipating turns, after the funnel had visibly gone), until
# the follow's dead-carrier arm threw it again.
# (The physics stand-in is DebrisFlight.step, FUN_004e7a80's port — the pile's
# own routine is FUN_004e6d00; see tornado.md §3.7.)
func _fly_turn(id: int, p: Dictionary) -> void:
	var fl: Dictionary = p["fl"]
	var was := Vector2i((int(p["x"]) >> 9) & 127, (int(p["y"]) >> 9) & 127)
	if int(p.get("link", -1)) >= 0:
		var t: Dictionary = tornado_find.call(int(p["link"])) if tornado_find.is_valid() else {}
		if not DebrisFlight.carry(world, fl, t, {"fn": Callable(self, "_rand")}):
			p["link"] = -1                # 0x4a73f9
	DebrisFlight.step(world, fl)          # returns at once while held
	p["x"] = int(fl["x"]) & 0xffff
	p["y"] = int(fl["y"]) & 0xffff
	if Vector2i((int(p["x"]) >> 9) & 127, (int(p["y"]) >> 9) & 127) != was:
		p["arr"] = _arrive(int(p["id"]))      # FUN_004ee580: relinked on the new cell's head
	if bool(fl["air"]):
		events.append({"kind": "pile_move", "pile": p, "z": int(fl["z"])})
		return
	p.erase("fl")                         # +0x2d = 0 (0x4a741a); the link stays
	events.append({"kind": "pile_move", "pile": p, "z": -1})
	var cell := Vector2i((int(p["x"]) >> 9) & 127, (int(p["y"]) >> 9) & 127)
	if world != null and not _solid(cell):
		p["sink"] = SINK_TURNS            # state 2 on water (0x4a7456)


# One game turn: the sink on water, the scenery think's tail (the lease) and
# the 10800-turn expiry.
func turn() -> Array:
	for id in piles.keys():
		if not piles.has(id):
			continue
		var p: Dictionary = piles[id]
		if bool(p.get("fresh", false)):
			p["fresh"] = false              # born this turn: first think next turn
			continue
		if p.get("fl", null) is Dictionary and bool(p["fl"]["air"]):
			_fly_turn(int(id), p)
		if int(p["sink"]) >= 0:
			p["sink"] = int(p["sink"]) - 1
			if int(p["sink"]) <= 0:
				remove(int(id), "sank")
				continue
		# The tail, 0x4a6628..0x4a6650: a lease above 1 counts down and
		# clears FULL on reaching 1; at 1 the claims go back one a turn, and
		# with none left the lease ends.
		var l := int(p["lease"])
		if l >= 2:
			l -= 1
			p["lease"] = l
			if l == 1:
				p["full"] = false
		elif l == 1:
			if int(p["claims"]) > 0:
				p["claims"] = int(p["claims"]) - 1
			else:
				p["lease"] = 0
		p["age"] = int(p["age"]) + 1
		if int(p["age"]) >= EXPIRE_TURNS:
			remove(int(id), "expired")
	var out := events
	events = []
	return out
