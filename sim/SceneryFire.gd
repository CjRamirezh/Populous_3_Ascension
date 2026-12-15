extends RefCounted
#
# SCENERY SET ALIGHT — scenery state 5, for trees and wood piles alike.
#
# Decoded 2026-10-15 from D3DPopTB.exe; the write-up is
# docs/formats/lightning.md "Scenery set alight". Four routines:
#
# THE IGNITION, FUN_004a7b60(thing, flag, timer) @0x4a7b60. A fire (subtype
# 10) only gets `+0x90 |= 4, +0x7c = timer`. Anything else, unless already
# burning (`+0x90 & 4`) or locked (`+0x0e & 0x10`), enters state 5 — and the
# state-5 ENTER (FUN_004a6210 case 4, reached through FUN_004ed640) is what
# sets it burning: `+0x90 = (+0x90 & ~6) | 4`, `+0x7c = 0x4c` (76 turns),
# `+0x2d = 0`, z re-seated. Back in FUN_004a7b60, a positive `timer` replaces
# the 76 and a non-zero `flag` sets `+0x90 |= 2`. Every shipped caller but one
# passes (0, 0):
#   0x50c595  effect state 6 (effect 5's create, 0x509ca3) — BLAST's impact
#             cell: every type-5 thing on the cell, not burning, whose row has
#             0x20; then the effect deletes itself
#   0x511bc2  Lightning's bolt generator, turn 1, on the foot cell (same test;
#             it also flags "burnt something", which withholds the scorch)
#   0x495f95  crew job 3 (clearing the footprint) — not modelled here
#   0x439bf9  command 0xd, the SPY setting a tree on fire: flag 1 — the only
#             caller that asks for the regrow-on-expiry path
# The FIRE's kill bit reaches trees too: FUN_0044f2f0 with flags & 2 ORs
# `+0x0c |= 8` into every thing in its block, and the state-1 think's first
# call, FUN_004a80b0, turns that bit into state 5 for a burnable (row 0x20)
# non-burning scenery thing that is not `+0x0c & 0x100000`. A wood pile rests
# in state 4 and never runs FUN_004a80b0, so the kill bit cannot light it.
#
# THE BURN, FUN_004a7bd0 @0x4a7bd0 (scenery state 5's think):
#   first turn (`+0x2d == 0`): `+0x2d = 1`; push the create record
#       {1, 0, 0x20, 1, 0} — light on, NOT snapped to the cell centre, size
#       0x20, `+0x90 |= 0x10` (the end mark) — and create a FIRE, scenery
#       5/10, at the thing's own position; FUN_004a8c60(fire, 0x4c): 76 > 0x25,
#       so that only writes the fire's life — it runs the ordinary course
#       (grow ~10 turns, burn, shrink over the last 28).
#   every later turn: `if (--+0x7c >= 0)`: a wood type (row `+0x10 & 5`) with
#       more than 7 wood loses 4 through FUN_004a79f0(t, -4, -1) — which
#       deletes it below 100, with a dormant tree (4000 turns) behind a tree
#       and nothing behind a pile; then the `+0x0c & 4` re-seat (and, off solid
#       ground, state 2 — the sink, below: ground_arm / sink_turn);
#   timer gone negative: with `+0x90 & 2` (the spy's flag) it goes to the
#       row's `+0x0d` state (1 for a tree) and FUN_004a79f0(t, 5 - wood, -1)
#       fells it — dormant tree and all; WITHOUT the flag FUN_004ef180 deletes
#       it outright, no dormant tree.
#
# So a full tree (400) is gone at the 76th wood turn (400 - 4*76 = 96), the
# same turn its timer reaches 0 — the "burns for a few seconds and is gone" of
# The retail 1.02 recording, at 12 turns a second ~6.4 s, the tree SHRINKING the
# whole time because FUN_004a79f0 re-scales it on every loss (scale =
# base/6 + 5/6 base * wood/400). A wood pile (100) is gone on its first wood
# turn — the second turn of the burn — while its 76-turn fire burns on.
#
# The fire's end mark (`+0x90 & 0x10` -> effect 7/0x4c four turns before the
# fire dies) is the smoke column: Main sets the flame's `end_mark` hook, which
# feeds Buildings.add_end_mark (sim/SmokeColumn.gd, render/SmokeColumnView.gd).
# FUN_004a7b60's `+0x0e & 0x10` lock (the state lock `+0x0c & 0x100000`; a
# locked thing keeps its state, so it does not catch fire) has two writers that
# reach scenery (DECODED 2026-11-23): the first turn of a scenery think in
# states 0xb / 0xc, the sink and rise (0x4a8970..0x4a897b), and the mark on a
# thing RIDING a level rise / sink effect (0x4f1500..0x4f1527). Neither reaches
# a burnable here: our Atlantis riders are model scenery and buildings (trees
# and piles are created at the release, Main._atlantis_make_riders), and the
# scenery sink states 0xb / 0xc are not modelled. So `ignite` passes
# locked = false, and so does the sink below.
#
# OFF SOLID GROUND — THE BURN'S SINK (DECODED 2026-11-25, docs/formats/
# lightning.md "Off solid ground", oracle `scenery_burn_sink`, held by
# test_scenery_burn_sink_fixture). Ground moved under a burning thing
# (FUN_0044f2f0, flags & 1 -> `+0x0c |= 4`, `ground_moved`) is read in the burn
# turn AFTER that turn's -4 wood: the mark is cleared, z re-seated, and unless
# the row has `+0x12 & 0x80`, the point is land (FUN_0044f980) or the thing is
# locked, it enters state 2 (`ground_arm`, `enter_sink`): no longer burning, no
# regrow. State 2 (FUN_004a6fd0, shared with the Volcano rock:
# VolcanoRock.sink_core) sinks it each turn — trees -16 / -500 (deleted on sink
# turn 32), piles 0 / 0 (deleted on the first), plants -16 / -192 — tilting
# toward water, and goes back to state 1 if the ground returns. The delete
# (FUN_004a6e20) leaves NO dormant tree and returns no wood; the cell's
# OBSTACLE bit and a tree's light stamp follow from the tree leaving
# Construction.trees (World.obstacle_flag is live; Construction.on_tree_wood
# removes the stamp, 0x4a6f25).
# PLANTS (rows 7/8) burn too - set alight by a construction crew's job 3
# (FUN_00495d70 step 0x14, row flag 0x80) - keyed Vector3i(x, y, 7): no wood,
# so the timer runs out and FUN_004ef180 deletes it (Construction.eat_plant).

const Construction = preload("res://sim/Construction.gd")
const Rock = preload("res://sim/VolcanoRock.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const PopWorld = preload("res://sim/World.gd")

const BURN_TURNS := 0x4c          # FUN_004a6210 case 4: `+0x7c = 0x4c`
const BURN_LOSS := 4              # `push -4` at 0x4a7c10
const BURN_KEEP := 7              # `cmp word [esi+0x84], 7 ; jle` at 0x4a7c04
const EXPIRE_WOOD := 5            # `5 - wood` at 0x4a7ce1
const FLAME_SIZE := 0x20          # the create record's third word
const FLAME_LIFE := 0x4c          # FUN_004a8c60(fire, 0x4c)
const FLAME_OFF_LAND_LIFE := 10   # FUN_004a7170 0x4a71cf: `+0x7c = 10`
const ROW_NO_SINK := 0x80         # scenery row `+0x12 & 0x80`: never enters the sink
const SINK_STATE := 2
const LAND_STATE := 1             # FUN_004a6fd0 0x4a712a: hard-coded, not the row's +0x0d
# The rows (`0x5a79b4` + 24 * subtype, constant.dat applied; oracle fixture):
# step `+8`, depth `+0xa`, `+0x11`, `+0x12`. Trees 1..6 and the pile 11 are the
# fixture's rows; the plants (7/8) take the doc's -16 / -192 (their flags are
# not in the fixture: no row 1..19 burnable thing has 0x80, so none sinks less).
const ROW_TREE := {"step": -16, "depth": -500, "f11": 0x81, "f12": 0x0c}
const ROW_PILE := {"step": 0, "depth": 0, "f11": 0x94, "f12": 0x41}
const ROW_PLANT := {"step": -16, "depth": -192, "f11": 0x80, "f12": 0x0c}

var burning := {}                 # key -> {"timer", "first", "regrow"}
var pending := {}                 # tree cell -> true: `+0x0c & 8` not yet read
# WEAK back-reference # the trees (Vector2i keys): the owner holds this object, so a strong
# ref here is a cycle RefCounted never frees (2026-11-18 leak hunt). A
# non-Object (a test's stand-in) is held strongly.
var _construction_w: WeakRef = null
var _construction_s = null
var construction:
	get: return _construction_w.get_ref() if _construction_w != null else _construction_s
	set(v):
		if v is Object:
			_construction_w = weakref(v)
			_construction_s = null
		else:
			_construction_w = null
			_construction_s = v
var piles = null                  # sim/WoodPiles.gd (int keys)
var world = null                  # the ground: land_at, EnginePhysics.ground_at
var events: Array = []
var moved := {}                   # burning key -> true: `+0x0c & 4`, not yet read
var sinking := {}                 # key -> {x, y, z, pitch, roll, state}: scenery state 2


# FUN_004a7b60 and the state-5 enter (FUN_004a6210 case 4) on the record's
# own fields, for the oracle: [state +0x2c, flags +0x90, timer +0x7c, +0x2d].
# `locked` is `+0x0e & 0x10`. A fire (subtype 10) is only re-armed.
static func ignite_fields(subtype: int, state: int, b90: int, b7c: int, b2d: int,
		locked: bool, flag: int, timer: int) -> Array:
	if subtype == 10:
		return [state, b90 | 4, timer & 0xffff, b2d]
	if (b90 & 4) == 0 and not locked:
		state = 5
		b90 = (b90 & ~6) | 4
		b7c = BURN_TURNS
		b2d = 0
	if timer > 0:
		b7c = timer & 0xffff
	if flag != 0:
		b90 |= 2
	return [state, b90 & 0xff, b7c, b2d]


# A HEAD'S RUMBLE IN MODE 0 lights the cell's scenery (FUN_004a9030,
# 0x4a92de..0x4a9365; docs/engine/decodes/head_rise.md §4): every thing on the
# cell's list that is scenery (type 5), not the wood pile (0xb), not burning
# (`+0x90 & 4`) and burnable (row `+0x14 & 0x20`: trees 1..6, plants 7/8, the
# fire 10). A fire gets `+0x7c = 0`, `+0x90 |= 4`; anything else, unless
# locked (`+0x0e & 0x10`), is put in state 5 through the leave/enter pair —
# the state-5 enter then does what FUN_004a7b60(t, 0, 0) does (ignite_fields).
# Returns [state, +0x7c, +0x90, entered] as the routine itself leaves them
# (the enter excluded), which is what oracle `head_rumble` reads back;
# `entered` is 1 when it took the leave/enter path, i.e. set the thing alight.
static func rumble_fields(type: int, subtype: int, state: int, b90: int, b7c: int,
		locked: bool) -> Array:
	const Construction := preload("res://sim/Construction.gd")
	if type != 5 or subtype == 0xb or (b90 & 4) != 0:
		return [state, b7c, b90, 0]
	var row: int = Construction.SCENERY_ROW_FLAGS[subtype] \
		if subtype < Construction.SCENERY_ROW_FLAGS.size() else 0
	if (row & 0x20) == 0:
		return [state, b7c, b90, 0]
	if subtype == 10:
		return [state, 0, b90 | 4, 0]
	if locked:
		return [state, b7c, b90, 0]
	return [5, b7c, b90, 1]


# One think of FUN_004a7bd0 as arithmetic. `timer` is +0x7c, `regrow` the
# `+0x90 & 2` flag. Returns what the think does: the FIRE on the first turn;
# else the new timer and either the wood change (-4 when wood > 7, a wood type)
# or, past the timer, the expiry — `delta = 5 - wood` with the spy's flag (the
# row's +0x0d state first), FUN_004ef180 without it.
static func burn_think(first: bool, timer: int, wood: int, regrow: bool,
		wood_type := true) -> Dictionary:
	var out := {"flame": false, "timer": timer, "delta": 0, "expire": false,
		"delete": false}
	if first:
		out["flame"] = true
		return out
	var t := timer - 1
	if t < -0x8000:
		t += 0x10000                       # a word
	out["timer"] = t
	if t < 0:
		out["expire"] = true
		if regrow:
			if wood_type:
				out["delta"] = EXPIRE_WOOD - wood
		else:
			out["delete"] = true
		return out
	if wood_type and wood > BURN_KEEP:
		out["delta"] = -BURN_LOSS
	return out


# The `+0x0c & 4` arm of the burn (FUN_004a7bd0 0x4a7c1b..0x4a7c95), after
# that turn's wood step. `moved_bit` is the bit, `row_f12` the row's `+0x12`,
# `land` FUN_0044f980 at the point, `locked` `+0x0e & 0x10`. `clear`: the bit
# goes and z is re-seated to the ground (and `+0x10 & 0x400` clears); `sink`:
# the thing leaves for state 2.
static func ground_arm(moved_bit: bool, row_f12: int, land: bool, locked: bool) -> Dictionary:
	return {"clear": moved_bit,
		"sink": moved_bit and (row_f12 & ROW_NO_SINK) == 0 and not land and not locked}


# FUN_004a6210's head and case 1 (state 2) on the burning thing's own fields:
# `d` is a record {b90, b2d, z, flag14, b35, pitch, roll}; `ground` is
# FUN_0044e940 at the point. Burn and regrow end (`+0x90 &= 0xf9`), the burn
# counter is zero, `+0x14 |= 0x200000`, level, `+0x35 &= ~0x20`.
static func enter_sink(d: Dictionary, ground: int) -> void:
	d["b90"] = int(d["b90"]) & 0xf9
	d["b2d"] = 0
	d["z"] = ground
	d["flag14"] = 1
	d["pitch"] = 0
	d["roll"] = 0
	d["b35"] = int(d["b35"]) & ~0x20


# One burn turn on the later-turn record the oracle stages (state 5, `+0x90` 4,
# `+0x2d` 1, `+0x10 & 0x400` set, `+0x35` 0x20, pitch 0x123, roll 0x321):
# the wood step (burn_think: -4 on a wood type over 7, the thing deleted below
# 100), then ground_arm and enter_sink. Returns [state, z, +0x0c, +0x90,
# +0x10 & 0x400, +0x14 & 0x200000, +0x35, pitch, roll, +0x2d, wood, deleted].
# `row_f10 & 5` is the wood-type test (row `+0x10`). timer must still be >= 1
# (the expiry arm is burn_think's own).
static func burn_turn_record(row_f10: int, row_f12: int, c0c: int, locked: bool,
		wood: int, timer: int, land: bool, ground: int, z: int) -> Array:
	var r := burn_think(false, timer, wood, false, (row_f10 & 5) != 0)
	var w := wood
	var deleted := 0
	if int(r["delta"]) != 0:
		w = maxi(0, wood + int(r["delta"]))
		deleted = 1 if w < Construction.TREE_DIES_BELOW else 0
	var d := {"state": 5, "z": z, "b90": 4, "b2d": 1, "flag14": 0, "b35": 0x20,
		"pitch": 0x123, "roll": 0x321, "air": 1}
	var arm := ground_arm((c0c & 4) != 0, row_f12, land, locked)
	if bool(arm["clear"]):
		c0c &= ~4
		d["z"] = ground
		d["air"] = 0
		if bool(arm["sink"]):
			d["state"] = SINK_STATE
			enter_sink(d, ground)
	return [d["state"], d["z"], c0c, d["b90"], d["air"], d["flag14"], d["b35"],
		d["pitch"], d["roll"], d["b2d"], w, deleted]


# FUN_004a6fd0 for a thing in state 2: one turn. `d` is {x, y, z, pitch, roll,
# state}; returns "land" (back on land: state 1 and z re-seated, unless locked,
# which keeps state 2 — the engine's `+0x0e & 0x10` test), "gone" (FUN_004a6e20
# runs: the caller deletes it) or "sinking". `row` is a ROW_* record.
static func sink_turn(d: Dictionary, row: Dictionary, land: bool, ground: int,
		flags_at: Callable, locked: bool) -> String:
	if Rock.sink_core(d, land, ground, flags_at, int(row["step"]), int(row["depth"])):
		if not locked:
			d["state"] = LAND_STATE
			d["z"] = ground               # the state-1 enter re-seats (0x4a626f)
			return "land"
		return "sinking"
	if bool(d.get("gone", false)):
		return "gone"
	return "sinking"


# FUN_004a7170's `+0x0c & 4` arm (0x4a7199..0x4a71d5) on a flame: the mark is
# consumed, z re-seated; a flame whose point is not land gets life 10 at once
# (a raw `+0x7c` write, not FUN_004a8c60). Returns the new life, or -1 for "no
# change".
static func flame_ground_life(moved_bit: bool, land: bool) -> int:
	return FLAME_OFF_LAND_LIFE if moved_bit and not land else -1


# FUN_0044f2f0 with flags & 1 over the (2r+1)^2 block: every BURNING thing
# standing there gets `+0x0c |= 4`, read in its next burn turn.
func ground_moved(cx: int, cy: int, r: int) -> void:
	for key in burning.keys():
		if not _exists(key):
			continue
		var p := _point(key)
		var kx := (p.x >> 9) & 127
		var ky := (p.y >> 9) & 127
		if absi(PopWorld.wrap_delta(cx, kx)) <= r and absi(PopWorld.wrap_delta(cy, ky)) <= r:
			moved[key] = true


static func row_of(key) -> Dictionary:
	if key is Vector3i:
		return ROW_PLANT
	if key is Vector2i:
		return ROW_TREE
	return ROW_PILE


# FUN_004a7b60(thing, flag, timer). `key` is a tree's cell (Vector2i) or a
# pile's id (int). Returns true when this call set it alight.
func ignite(key, flag := false, timer := 0) -> bool:
	if not _exists(key):
		return false
	var fresh := not burning.has(key)
	if fresh:
		sinking.erase(key)           # state 5 again (FUN_004ed640 re-seats z)
	var b: Dictionary = burning.get(key, {"timer": 0, "first": false, "regrow": false})
	var f := ignite_fields(1, 5 if not fresh else 1, 4 if not fresh else 0,
		int(b["timer"]), 0 if bool(b["first"]) else 1, false, 1 if flag else 0, timer)
	if fresh:
		b = {"timer": int(f[2]), "first": true, "regrow": (int(f[1]) & 2) != 0}
		burning[key] = b
	else:
		b["timer"] = int(f[2])
		if (int(f[1]) & 2) != 0:
			b["regrow"] = true
	return fresh


func is_burning(key) -> bool:
	return burning.has(key)


# Effect 5's think (FUN_0050c510) and Lightning's turn-1 loop (0x511b97): every
# burnable scenery thing on the cell that is not burning yet. Returns how many
# were lit — Lightning's "burnt something".
func ignite_cell(c: Vector2i) -> int:
	var n := 0
	if construction != null and construction.tree_wood(c.x, c.y) > 0 \
			and not burning.has(c):
		if ignite(c):
			n += 1
	if piles != null:
		for id in piles.at_cell(c):
			if not burning.has(int(id)) and ignite(int(id)):
				n += 1
	return n


# FUN_0044f2f0 with the kill bit (flags & 2) over the (2r+1)^2 block: every
# TREE there gets `+0x0c |= 8`, read on its next state-1 think.
func notify_kill(cx: int, cy: int, r: int) -> void:
	if construction == null:
		return
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			var c := Vector2i((cx + dx) & 127, (cy + dy) & 127)
			if construction.tree_wood(c.x, c.y) > 0:
				pending[c] = true


func _exists(key) -> bool:
	if key is Vector3i:
		return construction != null and construction.plants.has(Vector2i(key.x, key.y))
	if key is Vector2i:
		return construction != null and construction.tree_wood(key.x, key.y) > 0
	return piles != null and piles.has(int(key))


func _wood(key) -> int:
	if key is Vector3i:
		return 0
	if key is Vector2i:
		return construction.tree_wood(key.x, key.y)
	return piles.wood_of(int(key))


# The engine point the fire is created at — the thing's own position. A tree
# stands at its cell centre; a pile at its jittered point.
func _point(key) -> Vector2i:
	if key is Vector2i or key is Vector3i:
		return Vector2i(key.x * 512 + 256, key.y * 512 + 256)
	var p: Dictionary = piles.piles[int(key)]
	return Vector2i(int(p["x"]), int(p["y"]))


# FUN_004a79f0(t, delta, -1).
func _change(key, delta: int) -> void:
	if key is Vector3i:
		return
	if key is Vector2i:
		construction.tree_delta(key, delta, -1)
	else:
		piles.change(int(key), delta)


# Effect 7/5, BURN_CELL_OBSTACLES (create 0x509ca3 -> effect state 6, think
# FUN_0050c510: every scenery thing on its cell that is not burning and whose
# row has 0x20 is set alight, then the effect deletes itself). It is CREATED
# during another thing's think — a Blast shot's impact, a Volcano fireball's
# landing — and a thing created during the main pass goes to the head of the
# live list, behind the walker, so its first think is the NEXT turn
# (docs/engine/decodes/turn_order.md §1, DECODED). `queue_burn_effect` is the
# create; the ignition happens at the start of the next turn's `turn()`.
var fx5_new: Array = []           # created this turn
var fx5_due: Array = []           # created last turn: think now

func queue_burn_effect(c: Vector2i) -> void:
	fx5_new.append(c)


# One game turn of every burning thing (FUN_004a7bd0), after the trees' kill
# bits are read (FUN_004a80b0, the head of their state-1 think).
func turn() -> Array:
	# Effect 5s made last turn think first: they are newer than every tree
	# and pile, so they come earlier on the list.
	for c in fx5_due:
		ignite_cell(c)
	fx5_due = fx5_new
	fx5_new = []
	for c in pending.keys():
		pending.erase(c)
		if _exists(c) and not burning.has(c):
			ignite(c)
	# Things already in state 2 think now; one that enters it in the loop below
	# first sinks NEXT turn (the enter is inside the burn's think).
	_sink_turn_all()
	for key in burning.keys():
		if not burning.has(key):
			continue
		if not _exists(key):
			burning.erase(key)
			moved.erase(key)
			continue
		var b: Dictionary = burning[key]
		var r := burn_think(bool(b["first"]), int(b["timer"]), _wood(key),
			bool(b["regrow"]), not (key is Vector3i))
		if bool(r["flame"]):
			b["first"] = false
			var pt := _point(key)
			events.append({"kind": "flame", "key": key, "x": pt.x, "y": pt.y,
				"size": FLAME_SIZE, "life": FLAME_LIFE})
			continue
		b["timer"] = int(r["timer"])
		if bool(r["expire"]):
			burning.erase(key)
		if bool(r["delete"]):
			if key is Vector3i:
				construction.eat_plant(Vector2i(key.x, key.y))
			elif key is Vector2i:
				construction.remove_tree(key)
			else:
				piles.remove(int(key), "burnt")
		elif int(r["delta"]) != 0:
			_change(key, int(r["delta"]))
		if bool(r["expire"]) or not _exists(key):
			burning.erase(key)
			moved.erase(key)
			events.append({"kind": "burnt_out", "key": key})
			continue
		# The `+0x0c & 4` arm: only on a turn whose timer stayed >= 0, after the
		# wood step, and only if the thing still exists (checked above).
		if moved.has(key):
			moved.erase(key)
			_ground_arm_turn(key)
	var out := events
	events = []
	return out


# The re-check arm of one burning thing (FUN_004a7bd0 0x4a7c1b): re-seat, and
# off solid ground enter state 2 — it stops burning, with no expiry and no
# regrow, and sinks from the next think.
func _ground_arm_turn(key) -> void:
	if world == null:
		return
	var p := _point(key)
	var land: bool = world.land_at(p.x, p.y)
	# `locked` is `+0x0e & 0x10`: no writer reaches a burnable (see ignite).
	var arm := ground_arm(true, int(row_of(key)["f12"]), land, false)
	if not bool(arm["sink"]):
		return
	var ground: int = Phys.ground_at(world, p.x, p.y)
	var d := {"x": p.x, "y": p.y, "pitch": 0, "roll": 0, "state": SINK_STATE,
		"b90": 4, "b2d": 1, "z": ground, "flag14": 0, "b35": 0x20, "gone": false}
	enter_sink(d, ground)
	burning.erase(key)
	sinking[key] = d
	events.append({"kind": "sink_start", "key": key})


# State 2 of every sinking thing (FUN_004a6fd0), one turn.
func _sink_turn_all() -> void:
	if world == null:
		sinking.clear()
		return
	var flags_at := func(cx: int, cy: int) -> int: return world.terrain_class_flags(cx, cy)
	for key in sinking.keys():
		if not _exists(key):
			sinking.erase(key)           # chopped or felled by someone else
			continue
		var d: Dictionary = sinking[key]
		var row := row_of(key)
		var x := int(d["x"])
		var y := int(d["y"])
		var res := sink_turn(d, row, world.land_at(x, y),
			Phys.ground_at(world, x, y), flags_at, false)
		match res:
			"land":
				sinking.erase(key)       # an ordinary living thing again
				events.append({"kind": "sink_end", "key": key})
			"gone":
				sinking.erase(key)
				_delete_sunk(key)
				events.append({"kind": "sunk", "key": key})


# FUN_004a6e20: the thing goes. NO dormant tree and no wood returned. The
# cell's OBSTACLE bit (FUN_0044fad0) is re-derived live from the lists, and a
# tree's light stamp (row +0x11 & 1, FUN_00403c10) comes off through
# Construction.on_tree_wood.
func _delete_sunk(key) -> void:
	if key is Vector3i:
		construction.eat_plant(Vector2i(key.x, key.y))
	elif key is Vector2i:
		construction.remove_tree(key)
	else:
		piles.remove(int(key), "sunk")
