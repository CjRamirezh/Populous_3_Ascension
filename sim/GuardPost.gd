extends RefCounted
#
# THE GUARD POST (building 17) - docs/engine/combat.md 22.4 and 22.5.
#
# The Guard Post is not a building. Clicking it onto the ground sends command
# 0x62 (`0x4acbad`, handler `0x440822`): every SELECTED follower is given the
# guard order 0xb at that cell (`FUN_004ba9b0(player, 1, 0, cell)`, a 6x6 area,
# the same record the computer player's GUARD job issues - sim/GuardOrder.gd),
# and the LOCAL player gets a campfire, thing type 10 subtype 16, which is a
# per-viewer visual (nobody else sees your posts).
#
#   click        the world-click arm: a cell that refuses a post but holds a
#                fire DELETES the fire (locally, no command; its guards stay);
#                otherwise command 0x62.
#   handler      free land (FUN_004b98f0(.., 1)) -> the group order; the post's
#                own cell's bystanders enter state 0x2b (they scatter);
#                the local fire when the cell also holds no type-10 thing.
#   fire         FUN_00500a30 case 16 / FUN_00502eb0: age +1 a turn, gone on
#                the think whose age was already >= 3001 or when the cell's
#                terrain class has any of 0x3e, a smoke puff every 2/4/8 turns
#                by population, the loop GUARD_POST (192).
#   population   FUN_005030c0: the count of fires sets the smoke period and,
#                past 63, removes the OLDEST.
#   keep_alight  FUN_0043d050: the guard handler zeroes the age of the first
#                fire on the order's cell every 256 turns of the guard's turn
#                counter, so a post burns while anyone guards it.
#
#   preview      FUN_004b8f50, every frame while the Guard Post is armed: NO
#                plan marker (the 0x11 test skips FUN_004b9190) - instead a
#                real 10/16 fire, `[0x8922d8]`, stands on the pointer's cell
#                (snapped to its centre), is deleted when the cell refuses
#                (FUN_004b98f0(cell, _, 0), which skips the preview itself)
#                and left where it was while the pointer is off the land. It
#                is in the population, smokes and sounds like any fire, never
#                dies of age or terrain (0x50306a) and is never pickable
#                (`+0x35 &= ~0x80`). The placing click deletes it
#                (FUN_004ba5d0 at 0x4acd7e), as does leaving the mode.
#   look         every fire, preview or not, draws ENGINE MODEL 7 (draw type
#                2, `FUN_004ee700(+0x33, 2, 7)` at 0x500ca8) at its OBJS scale
#                (300; +0x35 lacks 0x200, so +0x68 is not read, 0x4709fe) -
#                world-0 obj000, the ring of logs with two crossed fire panels.
#                Plus a dynamic light, FUN_004010b0(t, 3, 4, 0) at 0x500cb7.
#                docs/engine/combat.md 22.4a.
#
#   sound        the fire's think asks for GUARD_POST (192) with call flags
#                0x40 EVERY turn unless the thing already has a sound
#                (`+0x10 & 0x10`) — a re-triggering loop attached to the fire,
#                preview included, so it crackles for as long as it burns
#                (0x502ff8..0x503006). The placing click itself plays
#                BLDG_STAMP (36) before it issues command 0x62, a refused one
#                NOBLDG_STAMP (37) (0x4acc95 / 0x4acd66); deleting a fire plays
#                nothing. There is NO acknowledgement voice: FUN_004ba9b0 never
#                reaches the "yes" routine FUN_00436330 (whose only callers are
#                the two ordinary order loops, 0x435eaf / 0x436314).
#   site         FUN_004b98f0(cell, me, ignore_type10) — `site_free` below,
#                held to gamedata/oracle/post_site.json. No range, fog,
#                territory or ownership test: free land is the whole rule.
#   smoke        two visual-RNG draws EVERY think (the jitter), and on the
#                period a puff 7/3 at the jittered point 0x6e above the fire's
#                ground, speed (r & 0x1f) + 4 — `smoke_think` and `puff_path`,
#                held to gamedata/oracle/post_fire.json.
#
# docs/engine/decodes/guard_post.md has the whole decode.

const PersonCommands = preload("res://sim/PersonCommands.gd")
const GuardOrder = preload("res://sim/GuardOrder.gd")
const Person = preload("res://sim/Person.gd")
const Idle = preload("res://sim/Idle.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

const SUBTYPE_BUILDING := 17           # M_BUILDING of the Guard Post
const COMMAND := 0x62
const MAX_AGE := 3001                  # 0xbb9: gone on the think that sees it
const MAX_FIRES := 63                  # past this the oldest goes
const TERRAIN_KILL := 0x3e             # class flags: water or any coast shape
const MAX_ORDERS := 8                  # the human's chain of 0xb orders
const SOUND := 192                     # GUARD_POST
const MODEL_ID := 7                    # engine model of every 10/16 (0x500ca8)
const SND_PLACE := 36                  # BLDG_STAMP, the placing click (0x4acc95)
const SND_REFUSED := 37                # NOBLDG_STAMP, a refused click (0x4acd66)
const SOUND_FLAGS := 0x40              # the loop's call flags (0x502ffe)
const SMOKE_LIFT := 0x6e               # the puff's height over the fire's ground
const SMOKE_JITTER_MASK := 0x3f        # x, y += (r & 0x3f) - 0x20
const SMOKE_JITTER_HALF := 0x20
const PUFF_SPEED_MASK := 0x1f          # +0x5f = (r & 0x1f) + 4 (0x502fe3)
const PUFF_SPEED_MIN := 4
const PUFF_FIRST := 314                # anim 1 base 0x13a, 4 turns (FUN_0050bf60)
const PUFF_TAIL := 318                 # then 0x13a + 4 for 3 (FUN_0050beb0)
const PUFF_FLY_TURNS := 4              # +0x6c = 4: the thinks that move it
const PUFF_TURNS := 7                  # drawn turns, 314..320
const PUFF_MAX_V := 512                # its +0x0a clamp

var world = null
var people = null
var buildings = null
# (cell: Vector2i) -> bool: FUN_004b98f0(cell, me, 1) - free land for a post.
# The legacy hook; `cell_view` below supersedes it when set.
var cell_free: Callable = Callable()
# (cell: Vector2i) -> Dictionary: what FUN_004b98f0 reads of the cell, minus
# the fires this module owns — {flags, class, bld, half, things} as `site_free`
# takes them. Main installs it from the world, buildings, plans and scenery.
var cell_view: Callable = Callable()
# () -> int: the VISUAL rng [0x89bc72] (People._vrng) the smoke draws on —
# never the game's, or a visual would move the simulation.
var vrand: Callable = Callable()
var fires: Array = []                  # {id, gx, gy, age, t[, preview]}
# The placement preview `[0x8922d8]` - one of `fires`, or empty.
var preview: Dictionary = {}
# `[0x89c661] & 0x200000`: the last preview frame found the cell refusing.
var preview_blocked := false
var events: Array = []                 # {kind: fire_new | fire_gone | smoke, ...}
# player[+0xc5c], the chained-order counter of FUN_004ba9b0 (a BYTE): 0 means
# the next post placed is the FIRST link of a chain and clears every selected
# follower's queue; each placement that orders someone increments it, up to 8.
# Only command 0x7a resets it (0x441607, the sole write besides the `inc` at
# 0x4baa9d), and the only issuer of 0x7a is the panel's building-tile click
# (0x49d9eb) - so ARMING the Guard Post starts a new chain. Main calls
# `reset_chain` there.
var chain_n := 0
var smoke_period := 0
var _next_id := 1


# FUN_005030c0's smoke period: 2 under 13, 4 under 22, 8 under 33, else none.
static func period_for(n: int) -> int:
	if n < 13:
		return 2
	if n < 22:
		return 4
	if n < 33:
		return 8
	return 0


func take_events() -> Array:
	var e := events
	events = []
	return e


# FUN_004ba640: the first fire on the cell - never the preview (0x4ba684).
func fire_at(cell: Vector2i) -> Dictionary:
	for f in fires:
		if bool(f.get("preview", false)):
			continue
		if int(f["gx"]) == cell.x and int(f["gy"]) == cell.y:
			return f
	return {}


# The pointer classifier's Guard Post row, FUN_00437010 0x437473..0x4374be:
# any thing 10/0x10 on the cell (the fires are on the cell's +6 list) raises
# 0x1000 ("guard") and 0x800000 ("free land") and targets the fire, OUTSIDE the
# building/plan "claimed" gate. With people selected the chooser's row 11 then
# offers command 0xb, and the click sends them to guard the post. The preview
# is not on a cell list while the pointer classifies (placement is its own
# mode), so fire_at's skip of it changes nothing.
const HOVER_GUARD := 0x1000
const HOVER_FREE_LAND := 0x800000


func hover_flags(cell: Vector2i) -> int:
	return HOVER_GUARD | HOVER_FREE_LAND if not fire_at(cell).is_empty() else 0


# FUN_004b98f0(cell, _, ignore_type10): free land, and with ignore_type10 == 0
# a FIRE (type 10 subtype 0x10, `cmp [esi+0x2b], bl` with bl = 0x10 at
# 0x4b99f4) refuses - not the preview (0x4b99cb), and not a guard MARKER
# (10/10): an earlier reading had markers refusing too, which the subtype
# compare rules out. Its second argument is never read.
func cell_ok(cell: Vector2i, ignore_type10: bool) -> bool:
	if cell_view.is_valid():
		var v: Dictionary = (cell_view.call(cell) as Dictionary).duplicate()
		var things: Array = (v.get("things", []) as Array).duplicate()
		for f in fires:
			if int(f["gx"]) == cell.x and int(f["gy"]) == cell.y:
				things.append([TYPE_EFFECT_THING, SUB_FIRE, bool(f.get("preview", false))])
		v["things"] = things
		return site_free(v, ignore_type10)
	if cell_free.is_valid() and not bool(cell_free.call(cell)):
		return false
	if ignore_type10:
		return true
	return fire_at(cell).is_empty()


# --- FUN_00518200 and FUN_004b98f0, the site rule — DECODED 2026-10-22 ---------
#
# FUN_00518200(point, mode) asks whether a person may stand at the point: the
# cell's flag dword `& 0x200` (a building's footprint) answers 1, `& 0x4` (the
# level's NO_ENTRY fence) 2, a terrain class whose record byte fails (`& 1`,
# solid, for mode 0; `& 0x3d` otherwise) 4, any of the cell's four half-cell
# bits clear in the passability bitmap [0x96aa74] (mask A outside a search:
# relief <= 384, the fence cleared in after a rebuild) 3, else 0.
const CELL_BUILDING := 0x200
const CELL_NO_ENTRY := 0x4
const TYPE_SCENERY := 5
const TYPE_EFFECT_THING := 10
const SUB_FIRE := 0x10
const SUB_STUMP := 0x11                # the dormant tree: the only scenery a post may share
const SUB_VOLCANO_ROCK := 13           # the Volcano's rocks (sim/VolcanoRock.gd), scenery 5/13


# The Volcano's rocks on a cell, as site_free's `things` rows: a rock is a
# type-5 thing linked into the map cell under its point (`(x >> 9) & 127`), so
# FUN_004b98f0's scenery test refuses it like any other non-stump scenery.
# `rocks` is Spells.rocks (engine points x, y).
static func rock_things(rocks: Array, cell: Vector2i) -> Array:
	var out: Array = []
	for d in rocks:
		if ((int(d["x"]) >> 9) & 127) == cell.x and ((int(d["y"]) >> 9) & 127) == cell.y:
			out.append([TYPE_SCENERY, SUB_VOLCANO_ROCK, false])
	return out


static func stand_code(flags: int, class_flags: int, half: int, mode := 0) -> int:
	if flags & CELL_BUILDING:
		return 1
	if flags & CELL_NO_ENTRY:
		return 2
	if mode == 0:
		if (class_flags & 1) == 0:
			return 4
	elif (class_flags & 0x3d) == 0:
		return 4
	if (half & 15) != 15:
		return 3
	return 0


# FUN_004b98f0(cell, me, ignore_type10): the cell's corner stands (above, mode
# 0), its `u16 +8 & 0x3ff` names no building or plan, and no thing on its list
# but the preview refuses — scenery (type 5) unless subtype 0x11, and with
# ignore_type10 clear a Guard Post fire (10/0x10; a guard MARKER, 10/10, never).
# The second argument is never read. `v`: {flags, class (nibble), bld (the +8
# word), half (bit k = half-cell (0,0),(1,0),(0,1),(1,1)), things [[type,
# subtype, preview]]}.
static func site_free(v: Dictionary, ignore_type10: bool) -> bool:
	const W = preload("res://sim/World.gd")
	var cf: int = int(W.CLASS_FLAGS[int(v.get("class", 0)) & 15])
	if stand_code(int(v.get("flags", 0)), cf, int(v.get("half", 15)), 0) != 0:
		return false
	if (int(v.get("bld", 0)) & 0x3ff) != 0:
		return false
	for t in v.get("things", []):
		if bool(t[2]):
			continue                       # the preview [0x8922d8] (0x4b99cb)
		var ty := int(t[0])
		var st := int(t[1])
		if ty == TYPE_SCENERY and st != SUB_STUMP:
			return false
		if ty == TYPE_EFFECT_THING and not ignore_type10 and st == SUB_FIRE:
			return false
	return true


# The placement click. `selected` is the local player's selected people; `keep`
# is event 0x78 (Ctrl/Alt: keep placing, and chain the orders). Returns
# {"result": "deleted" | "refused" | "placed", "ordered": n, "fire": bool}.
func click(pc, go, selected: Array, cell: Vector2i, keep: bool, local := true,
		owner := 0) -> Dictionary:
	if not cell_ok(cell, false) and not fire_at(cell).is_empty():
		var n := 0
		for f in fires.duplicate():
			if bool(f.get("preview", false)):
				continue                     # 0x4acd30: the preview is skipped
			if int(f["gx"]) == cell.x and int(f["gy"]) == cell.y:
				_remove(f)
				n += 1
		return {"result": "deleted", "ordered": 0, "fire": false, "deleted": n}
	# The command path deletes the preview (FUN_004ba5d0 at 0x4acd7e); the next
	# preview frame makes a new one if the pointer's cell is still free.
	clear_preview()
	# Command 0x62's handler.
	if not cell_ok(cell, true):
		return {"result": "refused", "ordered": 0, "fire": false}
	var ordered := _order_group(pc, go, selected, cell)
	for p in bystanders(cell, owner):
		p.erase("stand")                 # OURS: Idle's standing record yields to the run
		people.set_state(p, Person.STATE_SCATTER)
		events.append({"kind": "bystander", "person": p})
	var made := false
	if local and cell_ok(cell, false):
		create_fire(cell)
		made = true
	return {"result": "placed", "ordered": ordered, "fire": made}


# A world click with the 0xb cursor - Alt+Ctrl anywhere, or the pointer over a
# post's fire (pointer_actions.md 1.1, 0x437473) - (combat.md 23.3,
# pointer_actions.md 10.5): no guard-specific path. A Ctrl click (event 0x7f;
# Alt+Ctrl always is one) is a chain link, APPENDED up to the chain's eight; a
# plain click (0x7e) replaces the queue. Returns how many followers took it.
func order_chain(pc, go, selected: Array, cell: Vector2i, chained := true) -> int:
	return _order_selected(pc, go, selected, cell, chained)


# Command 0x7a (FUN_00441600): `player[+0xc5c] = 0`.
func reset_chain() -> void:
	chain_n = 0


# FUN_004ba9b0(player, 1, 0, cell) — command 0x62's group order, DECODED
# (unit-selection.md; 0x4ba9b0..0x4baaaa):
#   nothing selected -> return; chain_n >= 8 -> return
#   for each selected follower: if chain_n == 0, clear his queue (0x436ca0),
#   +0x0c |= 0x10, +0xa6 = 0; attach the ONE shared 0xb record at slot chain_n
#   chain_n++
# The first post after arming REPLACES whatever each follower was doing even on
# a Ctrl click. Keying "append" on the Ctrl key instead left every follower
# who was busy (chopping, building, walking) on his old job with the guard
# order queued behind it, so of five selected only the idle ones walked.
func _order_group(pc, go, selected: Array, cell: Vector2i) -> int:
	if chain_n >= MAX_ORDERS:
		return 0
	var n := 0
	for p in selected:
		if bool(p.get("dead", false)):
			continue
		if chain_n == 0:
			go.order(pc, p, cell)
		else:
			pc.push(p, GuardOrder.new_command(cell))
		n += 1
	if n > 0:
		chain_n = (chain_n + 1) & 0xff
	return n


# The world click's 0xb (below): a plain click clears each queue; a Ctrl
# click chains up to MAX_ORDERS.
func _order_selected(pc, go, selected: Array, cell: Vector2i, keep: bool) -> int:
	var n := 0
	for p in selected:
		if bool(p.get("dead", false)):
			continue
		if keep and PersonCommands.has_command(p):
			var q: Array = p["cmds"]
			if q.size() >= MAX_ORDERS:
				continue
			pc.push(p, GuardOrder.new_command(cell))
		else:
			go.order(pc, p, cell)
		n += 1
	return n


# Followers of the player standing on the post's cell who scatter: the handler's
# loop (type 1, owner me, NOT selected (+0x7a & 0x80 - the selection bit; the
# selected got the order), state flag 8 = a standing state, not locked
# `+0xc & 0x100000`). They enter state 0x2b (FUN_004e2fe0, combat.md 22.11).
func bystanders(cell: Vector2i, owner: int) -> Array:
	var out: Array = []
	if people == null:
		return out
	for p in people.list:
		if bool(p.get("dead", false)) or int(p["owner"]) != owner or bool(p.get("selected", false)):
			continue
		if int(p.get("gx", -1)) != cell.x or int(p.get("gy", -1)) != cell.y:
			continue
		if int(p.get("held", 0)) != 0 or (int(p.get("flags", 0)) & Person.FLAG_LOCKED) != 0:
			continue
		var s := Idle.engine_state(p)
		if s < 0 or s >= Person.STATE_FLAGS.size() or (int(Person.STATE_FLAGS[s]) & Person.STATEFLAG_AVAILABLE) == 0:
			continue
		out.append(p)
	return out


func create_fire(cell: Vector2i, is_preview := false) -> Dictionary:
	var f := {"id": _next_id, "gx": cell.x, "gy": cell.y, "age": 0, "t": 0}
	if is_preview:
		f["preview"] = true
	_next_id += 1
	fires.append(f)
	events.append({"kind": "fire_new", "id": int(f["id"]), "gx": cell.x, "gy": cell.y,
		"preview": is_preview})
	_recount(f)
	return f


# FUN_004b8f50's Guard Post arm, once a frame while the post is armed.
# `over_land` is `[0x87cac0] & 1` (the pointer is over the map): off it,
# nothing changes. A refusing cell deletes the preview; a free one makes it
# (age 0) or moves it there. Returns whether a preview stands.
func update_preview(cell: Vector2i, over_land: bool) -> bool:
	# `and [0x89c661], 0xffdfffff` first, every frame in mode 7 (0x4b8f6d): the
	# bit is THIS frame's refusal, read by the placement cursor (0x524dd7) —
	# the Guard Post's own click arm re-tests FUN_004b98f0 instead (0x4acbfd).
	preview_blocked = false
	if not over_land:
		return not preview.is_empty()
	var c := Vector2i(PopWorld.wrapc(cell.x), PopWorld.wrapc(cell.y))
	if not cell_ok(c, false):
		preview_blocked = true
		clear_preview()
		return false
	preview_blocked = false
	if preview.is_empty():
		preview = create_fire(c, true)
	elif int(preview["gx"]) != c.x or int(preview["gy"]) != c.y:
		preview["gx"] = c.x                  # FUN_004ee580: move, nothing else
		preview["gy"] = c.y
		events.append({"kind": "fire_move", "id": int(preview["id"]), "gx": c.x, "gy": c.y})
	return not preview.is_empty()


# FUN_004ba5d0: delete the preview, if any.
func clear_preview() -> void:
	if preview.is_empty():
		return
	var f := preview
	preview = {}
	_remove(f)


# FUN_005030c0: the population sets the smoke period; past 63 the oldest (the
# largest age; with every age 0 the one farthest from the new fire) is removed
# and the count recurses.
func _recount(newest: Dictionary) -> void:
	while fires.size() > MAX_FIRES:
		var worst: Dictionary = {}
		var best_age := -1
		for f in fires:
			if int(f["age"]) > best_age:
				best_age = int(f["age"])
				worst = f
		if best_age == 0:
			var far := -1
			for f in fires:
				var d := PopWorld.wrap_delta(int(f["gx"]), int(newest["gx"]))
				var e := PopWorld.wrap_delta(int(f["gy"]), int(newest["gy"]))
				var d2 := d * d + e * e
				if d2 > far:
					far = d2
					worst = f
		_remove(worst)
	smoke_period = period_for(fires.size())


# The census FUN_00503230 (and `FUN_005030c0`): recount the campfires and reset
# the smoke period from it. The Vault's delete runs it (0x4070b7).
func recount() -> void:
	smoke_period = period_for(fires.size())


# The Vault's dirt step writes `[0x89ce61] = 2` (0x4070fb) - a stray reset:
# every campfire smokes every 2 turns until the next census.
func vault_dirt_reset() -> void:
	smoke_period = 2


func _remove(f: Dictionary) -> void:
	if is_same(f, preview):
		preview = {}                     # the population cap can take it too
	for i in range(fires.size()):
		if is_same(fires[i], f):
			fires.remove_at(i)
			break
	events.append({"kind": "fire_gone", "id": int(f["id"]), "gx": int(f["gx"]), "gy": int(f["gy"])})
	smoke_period = period_for(fires.size())


# FUN_0043d050: the first fire on the order's cell burns afresh.
func keep_alight(cell: Vector2i) -> void:
	var f := fire_at(cell)
	if not f.is_empty():
		f["age"] = 0


# One game turn of every fire (FUN_00502eb0): the smoke (two visual draws
# always, a puff on the period), the loop sound's request, the age, the end.
func turn() -> void:
	for f in fires.duplicate():
		var cell_flags := 0
		if world != null:
			cell_flags = int(world.terrain_class_flags(int(f["gx"]), int(f["gy"])))
		var gone: bool = int(f["age"]) >= MAX_AGE or (cell_flags & TERRAIN_KILL) != 0
		if is_same(f, preview):
			gone = false                     # 0x50306a: never the preview
		var fx := int(f["gx"]) * 512 + 256
		var fy := int(f["gy"]) * 512 + 256
		var fz := Phys.ground_at(world, fx, fy) if world != null else 0
		var sm: Dictionary = smoke_think(_vrand_or_own, fx, fy, fz, smoke_period,
			int(f["t"]) & 0xff, true)
		if not sm.is_empty():
			sm["kind"] = "smoke"
			sm["gx"] = int(f["gx"])
			sm["gy"] = int(f["gy"])
			events.append(sm)
		# 0x502ff8: FUN_0048a050(fire, GUARD_POST, 0x40) unless it already has
		# a sound — Main's _loop_sound is that guard.
		events.append({"kind": "loop", "id": int(f["id"]), "gx": int(f["gx"]),
			"gy": int(f["gy"]), "flags": SOUND_FLAGS})
		f["age"] = int(f["age"]) + 1
		f["t"] = int(f["t"]) + 1
		if gone:
			_remove(f)


# The visual stream: Main's (People._vrng) when installed, else our own LCG on
# its own seed, so a bare GuardPost (tests) still draws the engine's sequence.
var vseed := 0x2d1b


func _vrand_or_own() -> int:
	if vrand.is_valid():
		return int(vrand.call())
	vseed = lcg(vseed)
	return vseed


# The engine's LCG step, `ror(seed * 0x24a1 + 0x24df, 13)` — the visual
# stream's inlined copy at 0x502ed5.
static func lcg(seed: int) -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	return ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff


# The smoke block of FUN_00502eb0 (0x502ed5..0x502fef) as a pure function of
# the visual RNG. Two draws EVERY think — the jitter, x then y, `(r & 0x3f) +
# p - 0x20` in 16 bits — and then, when the period byte is non-zero, `(period
# - 1) & turn == 0` and the effect pool has room, a puff 7/3 at the jittered
# point and `ground + 0x6e`: its create draws once (FUN_0050bf60 0x50bfc2, a
# value it never stores) and the think then gives it speed `(r & 0x1f) + 4`.
# Returns {x, y, z, speed} or {}. Held to gamedata/oracle/post_fire.json.
static func smoke_think(rnd: Callable, fx: int, fy: int, fz: int, period: int,
		turn8: int, room: bool) -> Dictionary:
	var px := (fx + (int(rnd.call()) & SMOKE_JITTER_MASK) - SMOKE_JITTER_HALF) & 0xffff
	var py := (fy + (int(rnd.call()) & SMOKE_JITTER_MASK) - SMOKE_JITTER_HALF) & 0xffff
	var pz := Phys.s16(fz + SMOKE_LIFT)
	if period == 0 or ((period - 1) & turn8) != 0 or not room:
		return {}
	rnd.call()                                   # the create's own draw
	var sp := (int(rnd.call()) & PUFF_SPEED_MASK) + PUFF_SPEED_MIN
	return {"x": px, "y": py, "z": pz, "speed": sp}


# The scenery FIRE's smoke (FUN_004a7170 0x4a729a..0x4a7394, DECODED
# 2026-10-24) — a flame not on a building (a Firestorm meteor's, Lightning's
# scorch): the same 7/3 puff, but its jitter and speed come from the GAME
# stream, three draws a puff (x, y, then the speed after the create), and the
# create's one draw is the visual stream's. z is the fire's own `+0x41` (its
# ground) + 0x6e. Returns {x, y, z, speed}.
# The fire thing's `+0x90` bit 0 stops its smoke (0x4a728d). Set by a
# building's flames (0x408999) and a Firestorm meteor's (0x5118f2); a tree's
# fire (0x4a7bb3/0x4a7bc1: bits 2, 4) and Lightning's scorch leave it clear.
const FIRE_NO_SMOKE := 1
const FIRESTORM_FLAME_90 := FIRE_NO_SMOKE
const SCORCH_FLAME_90 := 0

static func fire_smokes(flags90: int) -> bool:
	return (flags90 & FIRE_NO_SMOKE) == 0


static func flame_smoke(grand: Callable, vrand: Callable, fx: int, fy: int,
		fz: int) -> Dictionary:
	var px := (fx + (int(grand.call()) & SMOKE_JITTER_MASK) - SMOKE_JITTER_HALF) & 0xffff
	var py := (fy + (int(grand.call()) & SMOKE_JITTER_MASK) - SMOKE_JITTER_HALF) & 0xffff
	if vrand.is_valid():
		vrand.call()                             # the create's own draw (0x50bfc2)
	var sp := (int(grand.call()) & PUFF_SPEED_MASK) + PUFF_SPEED_MIN
	return {"x": px, "y": py, "z": Phys.s16(fz + SMOKE_LIFT), "speed": sp}


# The puff's life (FUN_0050bf60, then the type-7 think FUN_0050a750: model 3
# FUN_0050bd70 four times, model 4's inline case 0x50a7a0 until it deletes) as
# the height it is drawn at on each of its PUFF_TURNS turns: index 0 is the
# create (z raised to the ground if below it), then the ballistic step
# FUN_004e7a80 on EVERY think, both phases — movement class 10, steered by its
# stored heading and climb (both 0, `+0x0c & 0x80`), `+0x0c & 0x40000` zeroing
# vz and skipping gravity, so the step's only motion is the climb term
# `cos(0) * (speed >> 1) >> 16`: the puff RISES speed >> 1 (2..17) a turn for
# all six of its thinks, the three on the tail sprites included (the third
# tail think deletes it before it is drawn). x and y never change. `ground` is
# the engine ground under the puff's point. Held to post_fire.json, all 600
# cases (decodes/effect_flight.md; an earlier fixture ran FUN_0050bdd0 — model
# 52's think — for the tail and had the puff HOLD there).
static func puff_path(z0: int, ground: int, speed: int) -> Array:
	var z := maxi(z0, ground)
	var out: Array = [z]
	var vz := clampi((Phys.cos16(0) * (speed >> 1)) >> 16, -PUFF_MAX_V, PUFF_MAX_V)
	for k in range(PUFF_TURNS - 1):
		z = maxi(Phys.s16(z + vz), ground)
		out.append(z)
	return out
