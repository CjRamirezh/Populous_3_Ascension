extends RefCounted
#
# PERSON COMMANDS — the engine's per-person command queue, for the commands
# that were missing: 3 (move, minimal), 7 (gather wood), 9 (drop), 0xf (the
# spy's sabotage) and 0x10 (the spy's disguise).
#
# DECODED 2026-10-20, docs/formats/ai-computer-player.md ("wood piles, and what
# FETCH_WOOD still lacks", "SABOTAGE and the spy's two commands"). A person
# holds a queue `p["cmds"]` of command records; the head runs one step per game
# turn, finishes by being popped, and the next takes over. Every record is
# {"type", "sub", "entry", "age", ...}: `sub` is `person[+0x2d]`, `entry` is the
# engine's "first step after a sub-state change" (`person[+0xc] & 0x40000000`),
# and a sub-state change takes effect on the NEXT step.
#
# Every sub-state that waits does it the same way: `if entry: init(timer)`,
# then `timer -= 1; if timer <= 0: transition`, so a sub-state with timer N
# lasts exactly N steps.
#
# WHO WALKS. The engine's command mover walks a person toward a command's
# destination (for gather: the command START's route to cmd[+6], DECODED,
# ai-computer-player.md "Command 7"). Ours has no
# mover in this module: the caller injects `walk` (start a walk to a cell) and
# `walking` (is the walk still going), and `pos_of` (engine position). Every
# walk aims at the command's exact point (`_walk_exact`, +0x4f) and ends by
# the command's own window on it; a walk that stops short is started again
# (`_rewalk`), because no engine command gives a walk up.
#
# COMMAND 7 SUB-STATES 4 AND 5 (the person hauls the load to a site himself) are
# DECODED 2026-10-20 (docs/formats/ai-computer-player.md "Wood piles, and what
# FETCH_WOOD still lacks"): the wood-delivery marker (sim/WoodMarker.gd, held to
# the oracles wood_marker_fill / wood_target_pick) picks the site, the need test
# 0x40b4f0 and the door step 0x409dd0 come from the caller's `wood_sites` /
# `site_info`. With those unset (a headless module test) the record still parks
# at sub-state 4 and raises "gather_haul" for a caller with a stand-in.
#
# The marker's own per-turn think is built (`markers_turn`, WoodMarker.think:
# refill on +0x66, zero the dead entries), its removal is the record release
# (WoodMarker.release, S.7), and the yard row of 0x40b4f0 reaches the list
# through Main's `_built_wood_need` (Yards.need_args).
# The done bit's per-type tests of types 0xb..0x1b are `record_done`'s, and
# sabotage sub 0's door choice on `p[+0x10] & 0x10000000` is built (sabotage
# sub-state 3's `p[+0x76] |= 0x10` is the step flag that runs FUN_004d4f40 the
# same turn, built; its `p[+0xa8] = 0` has no reader) (the approach
# point 0x0040a6b0, the SPOTTED test's 0x800000 and `[0x89c661] & 8` are done:
# ai-computer-player.md S.1, S.3, S.4).

const RouteProbe = preload("res://sim/RouteProbe.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Idle = preload("res://sim/Idle.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Spy = preload("res://sim/Spy.gd")
const TowerOcc = preload("res://sim/TowerOccupant.gd")
const WoodMarker = preload("res://sim/WoodMarker.gd")

const CMD_MOVE := 3
const CMD_GATHER := 7
const CMD_DROP := 9
const CMD_SPY_BURN := 0xd             # SPY_BURN_WOOD, FUN_00439a00 (pointer_actions.md 10.2)
const CMD_SABOTAGE := 0xf
const CMD_DISGUISE := 0x10
const CMD_PREACH := 0x11              # PREACH at a point, FUN_0043a4d0 sub-state 1 on (sim/Preaching.gd)
const CMD_GUARD := 0xb                # sim/GuardOrder.gd
const CMD_ATTACK_AREA := 0x13          # attack-area at a point, FUN_0051a2a0 (sim/AttackStates.gd)
# GUARD_AREA_PATROL (vehicles.md 13.3): the leg a chain of queued 0xb orders is
# rewritten into by FUN_0043b010. A plain walk to the cell CORNER, sticky.
const CMD_PATROL := 0x19
# FUN_004336c0 / FUN_0043bb60, the MOVE arrival test (person-states.md 9.1, the
# oracle a_move_arrival). Strict `<` on both axes. NOTE the doc's prose is off
# by 0x38 and the shaman's subtype (it says 0x1f0 / 0x110 and "5"): the fixture
# puts the thresholds at 0x1b8 for everyone and 0xd8 for subtype 7 (the shaman).
const ABOARD_REACH := 0x161           # the VEHICLE within this of +0x4f (cell centre when afloat)
const LOOSE_REACH := 0x238            # walker +0x10 & 0x4000000: within this of his own +0x4f
const FOOT_REACH := 0x1b8             # (12 * 0x200 >> 4) + 0x38
const SHAMAN_REACH := 0xd8            # (5 * 0x200 >> 4) + 0x38
const LOOSE_BIT := 0x4000000
# Command 0x1e, follow the shaman (FUN_0043daa0; person-states.md 9.2).
const CMD_FOLLOW := 0x1e
const FOLLOW_NEAR := 0x338            # both axes: close enough to stop re-routing
const FOLLOW_REAIM := 0x1b7           # re-aim when her point is further than this from +0x4f
const CMD_DISMANTLE := 0xa            # FUN_00497a30, docs/engine/decodes/dismantle.md
# Command 8, GO INTO A BUILDING, as a QUEUED command: the hut upgrade's FETCH
# arm queues 7 (gather) -> 8 (into this hut) -> 6 (build at its cell)
# (FUN_004050c0 0x40534b.., building-info-popup.md section 4). Our command 8 is
# Main's walk-in (`to_hut`, `_order_into_building`), so the queued record only
# hands over to it: {"building": id}. Its arrival drops the carried wood on the
# door first (FUN_004d58c0 at 0x434a42, `drop_at_door`) and the man goes back
# inside, where command 8 stays his current command (FUN_0043d510 keeps a
# lodger for 8 into the building he is in) - so the queued 6 behind it never
# starts while he is indoors. If the 8 ends WITHOUT an entry (its building
# died, or it refused him) the 6 does start: Main._fetch_c6_after_enter
# (level1_hut_race.md 10).
const CMD_ENTER := 8

# Command 0xa (FUN_00497a30) arrival windows (engine units, both axes).
const DISM_DOOR := 0x6f               # sub 1, 5
const DISM_FRONT := 0x237             # sub 2
const DISM_LEAVE := 0x38              # sub 4
const DISM_WORK_BASE := 32            # sub 3: 32 + (rng & 0x1f) turns
# Command 0xa's record in the table at 0x5a7db8 (gamedata/commands.json): the
# person mask `dword [0x5a7dc4 + 22*0xa]` = 0x04 (braves) and the flags
# 0x400184, whose byte +3 (`0x5a7dcd`) lacks the ghost bit 4.
const DISM_MASK := 0x04
const DISM_GHOST_OK := false


# FUN_00436b90(p, 0xa) @0x436b90: a ghost (+0x11 & 8 = flags2 0x800) may hold
# the command iff its flags byte +3 has bit 4; anyone else iff his subtype is
# in the mask. For 0xa: a non-ghost brave.
static func may_dismantle(p: Dictionary) -> bool:
	if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
		return DISM_GHOST_OK
	return (DISM_MASK & (1 << clampi(int(p.get("subtype", 0)), 0, 31))) != 0

# Command 7 (FUN_004340a0).
const GATHER_NEAR := 0x838            # sub 0: within this of the target on both axes
const GATHER_RINGS := 8               # sub 1: 0x004a74e0(p, pos, 0, 8, kind)
const REACH := 0x70                   # sub 2 / command 9: arrival window
const PILE_CHOP_TURNS := 3            # sub 3: a pile takes 3 turns, a tree the type's byte
const SND_CHOP := 1                   # 0x0048a050(p, 1, 0x10)
const SND_PILE := 0xa                 # every step of a pile pickup
const SND_DROP := 0xb                 # WoodPiles.drop_carried's per-pile sound

# Command 0xf (FUN_00439d30).
const ARRIVE := 0xc                   # sub 0: within this of the destination
const LOOK_TURNS := 10                # sub 1
const LOOK_ANGLE := 0x155             # +-60 degrees, left then right
const SET_FIRE_ACTION := 14           # animation 0x65 = column 4 (spy), row 'set_fire'
const EFFECT_DISTANCE := 0x50         # effect 29 lands this far along the bearing
const EFFECT_SABOTAGE := 29
const SND_SABOTAGE := 0x36
const SND_REVEALED := 0x35
const TURN_AWAY_TURNS := 8            # sub 3
const AFTERMATH_TURNS := 0x18         # sub 4
const DISCOVER_DICE := 100            # rand() % 100 < SPY_DISCOVER_CHANCE

var world = null
var people = null                     # sim/People.gd — the SPOTTED test's cell scan
var construction = null               # sim/Construction.gd — trees, the take, the carry room
var piles = null                      # sim/WoodPiles.gd
var scenery_fire = null               # sim/SceneryFire.gd — command 0xd lights with it
var buildings = null                  # sim/Buildings.gd
var constants = null                  # sim/GameConstants.gd — SPY_DISGUISE_DELAY
var rand: Callable = Callable()       # the game RNG, whole word (People.rand)
var walk: Callable = Callable()       # (p, cell: Vector2i) -> void
var walking: Callable = Callable()    # (p) -> bool
var pos_of: Callable = Callable()     # (p) -> Vector2i engine position
# (p, cell) -> void: the source search's route probe (FUN_004ea6b0 +
# FUN_004ea970). Its answer is DISCARDED by the engine; it runs for its side
# effects only (the failure cache, the pool cursor, the bit it clears).
var probe_source: Callable = Callable()
var is_computer: Callable = Callable()    # (owner) -> bool
var discover_chance: Callable = Callable()    # (owner) -> int: SPY_DISCOVER_CHANCE, attribute 40
var anim_len: Callable = Callable()   # (subtype, action) -> int: Combat.anim_len
var vehicle_owner: Callable = Callable()      # (p, owner) -> void: a spy's boat takes his look
var guard = null                      # sim/GuardOrder.gd — command 0xb
var attack_states = null              # sim/AttackStates.gd — command 0x13 at a point
var preaching = null                  # sim/Preaching.gd — command 0x11's spot test and sermon
# (cell: Vector2i) -> void: a patrol leg arrived — GuardPost.keep_alight, which
# zeroes the age of the Guard Post fire on that cell (0x43292e).
var patrol_arrive: Callable = Callable()
# Command 7's haul. (owner) -> [plans, buildings], each a list of
# [thing, x, y, need, have, ground, prio] (the 0x40b4f0 answers; x, y engine
# units); and (thing, p) -> {} when the thing is gone, else {door: Vector2i
# engine units (FUN_004044b0 / 0x4b9fc0), angle: int, need: int (0x40b4f0's
# return)}.
var wood_sites: Callable = Callable()
var site_info: Callable = Callable()
# (p, building id) -> void: command 8 for him into that building (Main's walk-in).
var enter_building: Callable = Callable()
# (p, vehicle id) -> bool: command 0x16's START (FUN_00435160's first turn) -
# Main's board walk, the queue kept. False when he may not board it.
var board: Callable = Callable()
var events: Array = []
# sim/Vehicles.gd, for state 10's once-in-8 vehicle bit (exec_vehicle_bit).
var vehicles = null


# --- the queue ---------------------------------------------------------------

# THE COMMAND POOL, FUN_00436c20 (DECODED 2026-11-26, 0x436c20..0x436c9f):
# 800 records of 10 bytes at 0x938830; a record is free when its word +2 (the
# use count) is 0. The search starts at the cursor word [0x96aa78], wraps from
# the end back to record ONE (0x93883a: record 0 is never reached after a wrap,
# and index 0 is what the caller reads as "no slot"), tries 800 records, and on
# a hit clears bytes +0/+1 and word +4, leaves the cursor at index+1 (wrapping
# to 1 at 800) and returns the index; none free returns 0. So at most 799
# records are live at once, and every allocating site (`if (!slot) return`)
# silently does nothing when the pool is full.
const POOL_RECORDS := 799


# How many command records are live across `persons` — every record in a
# queue, a shared one counted once (`is_same`, never a content hash). This
# counts only the records our queues hold: the port runs some orders without a
# record (Main's walks, `to_hut`), so it can only UNDER-count the engine's pool,
# and a gate on it fires only when the engine's would too.
static func live_records(persons: Array) -> int:
	var n := 0
	var shared: Array = []
	for p in persons:
		if not (p is Dictionary):
			continue
		for c in (p as Dictionary).get("cmds", []):
			if bool(c.get("shared", false)):
				var seen := false
				for s in shared:
					if is_same(s, c):
						seen = true
						break
				if seen:
					continue
				shared.append(c)
			n += 1
	return n


# FUN_00436c20's answer: is there a record free for one more command?
static func slot_free(persons: Array) -> bool:
	return live_records(persons) < POOL_RECORDS


# The record's done bit `[0x938830 + 10*id + 1] & 1` as FUN_00436db0 keeps it
# (run every turn from the game turn, 0x4ec7b6; DECODED 2026-11-26): every live
# record whose type has a THING target (type flags `& 0x246`, commands.json:
# 4, 6, 8, 0xa, 0xe, 0x16, 0x1b, 0x1c, 0x1d, 0x1e, 0x21) gets the bit the turn
# the thing at `cmd+6` is gone (0x436de8..0x436e24; the `test al, 4` there is
# dead, clobbered by the next `xor`). Point commands (3 move, 9 drop, 7 gather)
# never get it from this rule. Ours keys the target by the fields our records
# carry: `building` (8, 0xa), else `target` (a person's thing id).
#
# THE PER-TYPE TESTS (DECODED 2026-11-27): a record still not done goes through
# `switch (type - 0xb)` (index 0x436fd4, jumps 0x436fc0):
#   0xb, 0x19  (0x436e51) FUN_004389c0 gives the record's point (the cell's
#              centre half-cell, `(b & 0xfe) + 1`), and FUN_0043d960 on it -
#              the guard order's stand test (GuardOrder.walkable_43d960) -
#              failing sets the bit, and every type-10 subtype-0x10 thing (the
#              guard marker) on that cell is deleted (FUN_004ef180, 0x436edd).
#   0x1a       (0x436f0b) the bit, unconditionally. 0x1a has no minter
#              (idle_movement.md 17.1), so it is never seen.
#   0x1b       (0x436ef8) the bit when the target thing's state `+0x2c` is 0xc:
#              the head is SINKING (worship.md 5.5). Ours holds a worshipper's
#              0x1b as `worship`, not a queue record, and a sinking head leaves
#              Worship.heads, whose person turn then cancels it (the same end).
#   0xc..0x18  no test (index 4 -> 0x436f10).
const THING_TARGET_TYPES := [4, 6, 8, 0xa, 0xe, 0x16, 0x1b, 0x1c, 0x1d, 0x1e, 0x21]
const CMD_NO_MINTER_1A := 0x1a


func record_done(c: Dictionary) -> bool:
	if bool(c.get("done", false)):
		return true
	var t := int(c.get("type", -1))
	if THING_TARGET_TYPES.has(t):
		if c.has("building"):
			if buildings != null and buildings.get_building(int(c["building"])) == null:
				return true
		elif c.has("target") and people != null:
			var q = _thing(int(c["target"]))
			if q == null or bool(q.get("dead", false)):
				return true
	match t:
		CMD_GUARD, CMD_PATROL:
			if guard != null and c.get("cell") is Vector2i:
				var cell: Vector2i = c["cell"]
				return not bool(guard._cell_walkable(cell.x & 127, cell.y & 127))
		CMD_NO_MINTER_1A:
			return true
	return false


static func new_command(type: int, fields := {}) -> Dictionary:
	var c := {"type": type, "sub": 0, "entry": true, "age": 0}
	for k in fields:
		c[k] = fields[k]
	return c


# FUN_00436c20: ONE command slot handed to many people (packet 0x82, the G key).
# Every holder pushes the SAME dictionary; `uses` is the slot's use count, dropped
# by `retire` as each holder lets go. Per-person progress therefore cannot live in
# the command - `_follow` keeps its first-turn latch on the person (`fol_cmd`).
static func new_shared(type: int, fields := {}, uses := 0) -> Dictionary:
	var c := new_command(type, fields)
	c["shared"] = true
	c["uses"] = uses
	return c


# Append a command (FUN_00435730's ring push). A new PLAYER order clears the
# queue first (FUN_00436ca0) - `clear` is the caller's to call for that.
func push(p: Dictionary, c: Dictionary) -> void:
	if not p.has("cmds"):
		p["cmds"] = []
	(p["cmds"] as Array).append(c)
	# FUN_00436d00 with a queue slot (0x436d33..0x436d3a): `+0x14 &=
	# ~0x2000000`, `+0x83 = 0` - the special slot's home cell is forgotten.
	p.erase("sp_keep")
	p.erase("sp_home")
	rewrite_guards(p)                 # FUN_00436d00 -> FUN_0043b010 on every slot attach


# FUN_0043b010: with no override command, the first queued guard order (0xb or
# 0x19) opens a run that extends over following guard orders; when the run holds
# two or more, EVERY 0xb in it — first and last included — is rewritten in place
# to 0x19, its target the cell corner, and the person is flagged to re-think
# (`+0x0c |= 0x10`). Any other command type ends the run. 0x19 is sticky
# (see `step`), so the chain becomes a patrol that cycles for ever.
static func rewrite_guards(p: Dictionary) -> void:
	var q: Array = p.get("cmds", [])
	var first := -1
	for i in range(q.size()):
		var t := int(q[i]["type"])
		if t == CMD_GUARD or t == CMD_PATROL:
			first = i
			break
	if first < 0:
		return
	var last := first
	var i := first
	while i < q.size() and (int(q[i]["type"]) == CMD_GUARD or int(q[i]["type"]) == CMD_PATROL):
		last = i
		i += 1
	if last == first:
		return
	for k in range(first, last + 1):
		var c: Dictionary = q[k]
		if int(c["type"]) == CMD_GUARD:
			c["type"] = CMD_PATROL
			c["entry"] = true
			c["sub"] = 0
	p["rethink"] = true


# The click on a disguise strip (spy.md 5; world-click issuer 0x431140 sends
# command 0x10 with the tribe): every selected SPY disguises as `tribe`. The
# command goes to the FRONT of each queue - it does not walk, so it must not
# cancel an order he is already carrying out. Returns how many spies took it.
func order_disguise(selected: Array, tribe: int) -> int:
	var n := 0
	for u in selected:
		if int(u.get("subtype", 0)) != Spy.SPY or bool(u.get("dead", false)):
			continue
		if not u.has("cmds"):
			u["cmds"] = []
		(u["cmds"] as Array).push_front(new_command(CMD_DISGUISE, {"tribe": tribe}))
		n += 1
	return n


# A command leaves its holder's queue (FUN_004364d0, the retire; the same release
# is inlined in FUN_0043dc20's queue strip): drop the use count of its record
# and, when it reaches zero, destroy the wood-delivery marker (S.7).
# FUN_004364d0, the RETIRE (called per slot by the mass clear FUN_00436ca0 too):
# retiring a type-7 record sets `p[+0x77] |= 0x80` (0x436568) — "the command
# just let go of was a gather", read by the next command START (`command_start`).
static func retire(c: Dictionary, p = null) -> void:
	if p is Dictionary and int(c.get("type", -1)) == CMD_GATHER:
		(p as Dictionary)["after_gather"] = true
	if bool(c.get("shared", false)):
		c["uses"] = maxi(int(c.get("uses", 0)) - 1, 0)
	var m = c.get("marker", null)
	if m is WoodMarker:
		(m as WoodMarker).release()
		c.erase("marker")


# THE COMMAND START, FUN_00432df0, as far as carried wood goes. Its per-type
# switch (index table 0x433470, jump table 0x433440; only type 7 maps to case
# 1, 0x432fda) drops everything a GATHERER holds at his feet before he sets
# off — `FUN_004d58c0(p, 0)` at 0x432fe7 — unless `p[+0x77] & 0x80` is set,
# i.e. unless the command retired just before this one was itself a gather.
# Every start then clears that bit (`and ax, 0x7fff` at 0x4333dc, reached with
# or without a command). So a brave holding a load who is sent to another pile
# or tree puts the load down first, unless the order replaced a gather.
# `type` < 0: a start with no command record of ours (a player move or attack
# that Main's own walker runs) — it only clears the bit.
func command_start(p: Dictionary, type: int) -> void:
	if type == CMD_GATHER and not bool(p.get("after_gather", false)) \
			and int(p.get("carrying", 0)) > 0:
		_drop_here(p)
	p["after_gather"] = false


# FUN_004d58c0(p, 0) for a caller outside a command: Idle's state-19 settle
# (0x4d7869, the same loop inlined), the command start above.
func drop_carried_here(p: Dictionary) -> void:
	if int(p.get("carrying", 0)) > 0:
		_drop_here(p)


# FUN_0043dc20(P, V), called when P boards V (vehicles.md 3.4) - HUMAN players
# only (it returns at once for an owner whose `[0x89dde7 + 0xc65*owner]` is 1,
# a computer player). It walks the SEVEN queue slots after the current one
# (`P[+0xa6]+1 ...` of the 8-slot ring; here q[1..7], q[0] being the current
# order) and unhooks every record of type 0x16 whose target is a live vehicle
# of V's SUBTYPE other than V itself: the slot is freed and the record's use
# count drops (`retire`, which deletes a marker at zero). The current order is
# never touched. `sub_of(vehicle id)` -> the vehicle's subtype, or -1 when the
# thing is gone. A record is {type: 0x16, target: vehicle id}. Returns how many
# were unhooked.
const CMD_BOARD := 0x16
const QUEUE_SLOTS_AFTER := 7


static func strip_board_orders(p: Dictionary, vehicle_id: int, v_sub: int,
		sub_of: Callable, human: bool) -> int:
	if not human:
		return 0
	var q: Array = p.get("cmds", [])
	var n := 0
	var i := 1
	var scanned := 0
	while i < q.size() and scanned < QUEUE_SLOTS_AFTER:
		scanned += 1
		var c: Dictionary = q[i]
		if int(c.get("type", -1)) == CMD_BOARD:
			var t := int(c.get("target", 0))
			if t != vehicle_id and int(sub_of.call(t)) == v_sub:
				retire(c)
				q.remove_at(i)
				n += 1
				continue
		i += 1
	return n


static func clear(p: Dictionary) -> void:
	release_pose(p)
	for c in p.get("cmds", []):
		retire(c, p)
	p.erase("cmds")
	p.erase("src")
	p.erase("fol_cmd")
	# 0x436ce0 / 0x436ce7: the stay-aboard mark `+0x0c & 0x8000000` and the
	# human-order bit `+0x10 & 0x200` go with the queue (vehicles.md 3.3a).
	p.erase("stay")
	p.erase("boat_ok")
	# The hut fetch's trailing command 6 (Main._fetch_c6_after_enter) is a
	# record in this queue too: a new order replaces it with the rest.
	p.erase("fetch_c6")


# THE POSE GOES WITH THE COMMAND THAT SET IT. Gather's sub 3 (FUN_004d50d0,
# the *_WORK pose), the dismantle's work and the spy's set-fire put a pose on
# the person that only their own end event ("chop_end", "work_end", ...) takes
# off. A queue cleared under them (a new order, FUN_00436ca0) never reaches that
# event, and in the engine the replacing command's start sets its own anim (the
# walk pose FUN_004d4f40 for every walk). Ours kept the stale pose, and Main's
# per-frame draw holds a posed person in place WITHOUT stepping his order, so a
# brave ordered away mid-chop chopped the air on that cell for the rest of the
# level and refused every later order. Only a pose the head command owns is
# released: a crew member's hammer is Construction.leave's.
const _POSE_CMDS := [CMD_GATHER, CMD_DISMANTLE, CMD_SABOTAGE, CMD_SPY_BURN]


static func release_pose(p: Dictionary) -> void:
	var q: Array = p.get("cmds", [])
	if q.is_empty() or not _POSE_CMDS.has(int((q[0] as Dictionary).get("type", -1))):
		return
	var f := String(p.get("fanim", ""))
	if f == "work" or f == "set_fire":
		p["fanim"] = ""


static func has_command(p: Dictionary) -> bool:
	return not (p.get("cmds", []) as Array).is_empty()


static func head(p: Dictionary) -> Dictionary:
	var q: Array = p.get("cmds", [])
	return q[0] if not q.is_empty() else {}


func take_events() -> Array:
	var out := events
	events = []
	return out


# One game turn for every person that holds a command.
#
# The executor is STATE 10's think (FUN_00432590, person-states.md §2), so a
# person whose think is another state's does not run his queue — he keeps it.
# Drowning (state 2, FUN_004d5b60: drift, sink, save-or-die) and dying (state
# 3) are skipped here. Without that a patroller knocked into the sea re-started
# his leg, the walk failed to plan from the water and put him in state 0x21,
# and the next health check sank him again from z 0 with a fresh splash — for
# ever (the sink can only end at z -256 or on land).
func turn(persons: Array) -> void:
	markers_turn()
	for p in persons:
		if bool(p.get("dead", false)) or not has_command(p):
			continue
		var st := int(p.get("state", 0))
		if st == Person.STATE_SINK or st == Person.STATE_DEATH:
			continue
		step(p)


# Every live wood-delivery marker's own think (WoodMarker.think, 0x500f67).
# OURS: run once at the top of the command pass, so a marker thinks before
# every person; the engine runs it in live-list order (newest first), i.e.
# before its creator and everyone older but after anyone made since.
var markers: Array = []


func markers_turn() -> void:
	var keep: Array = []
	for m in markers:
		if bool(m.destroyed):
			continue
		m.think(wood_sites, Callable(self, "site_exists"))
		keep.append(m)
	markers = keep


# The thing-table test for a marker entry: Main's site encoding (a plan is
# `1 << 20 | id`, a building `2 << 20 | id` or its node's instance id). Unknown
# encodings and an unwired rig count as live.
func site_exists(thing: int) -> bool:
	if (thing & ~0xfffff) == (1 << 20):
		return construction == null or construction.get_plan(thing & 0xfffff) != null
	var bid := thing if thing >= (4 << 20) else (thing & 0xfffff if (thing & ~0xfffff) == (2 << 20) else -1)
	if bid < 0:
		return true
	return buildings == null or buildings.get_building(bid) != null


func step(p: Dictionary) -> void:
	var q: Array = p["cmds"]
	if q.is_empty():
		return
	# The SPECIAL slot (+0x9b) runs INSTEAD of the queue's head while it holds a
	# command (the drum-tower alarm's 0x13, sim/DrumAlarm.gd; AttackStates marks it
	# `atk_scan`).
	if p.has("atk_scan"):
		return
	# A GUARD or PATROL record whose cell fails the stand test is done (the
	# per-turn sweep, record_done): the executor finishes it at once
	# (0x4325e7), the next-command pick retires a done record it passes
	# (FUN_004364d0 from 0x43670f, and 0x436802 on the sticky patrol's own
	# pick) and starts the next live one in the same think. A done patrol leg
	# is therefore dropped from the cycle, not put back at the end.
	_retire_done_guards(p, q)
	if q.is_empty():
		return
	var c: Dictionary = q[0]
	# ...and the PREACHER'S scan attack is one too: FUN_0051e7b0 mints its
	# 0x15 into the special slot (FUN_00436d00(p, cmd, -1), preacher_stack.md
	# §2), so a PREACH order (0x11) under it waits, and becomes current again
	# from its start when the attack (and any fight it led to) is over
	# (DECODED 2026-11-23: the done handler 0x432b58 retires the special,
	# which zeroes +0xa7, then FUN_004366b0 takes the next live slot cyclically
	# from +0xa6 + 1 - the waiting command itself when it is the only one - and
	# runs the command START 0x432df0 and a speed roll on it, 0x43677b; with
	# more queued it would take the one after it first, not modelled). Preaching._scan
	# holds that attack as `attack`, not as an AttackStates special, and the
	# 0x11 used to keep running beneath it: its sub-state 1 walked him back to
	# his spot every turn against the approach, so a counter-preacher stood
	# beside an enemy preacher until the 64-turn approach clock dropped her
	# (play-test 2026-11-15, level 7).
	if int(c["type"]) == CMD_PREACH and (p.get("attack") != null or p.has("atk") \
			or int(p.get("fight", 0)) != 0):
		c["age"] = 0
		c["entry"] = true
		c["sub"] = 1
		return
	c["age"] = int(c["age"]) + 1
	if int(c["age"]) == 1:
		command_start(p, int(c["type"]))
		if int(c["type"]) == CMD_GUARD and guard != null:
			guard.start(p, c)
	_vehicle_bit(p, int(c["type"]))
	var done := false
	match int(c["type"]):
		CMD_MOVE: done = _move(p, c)
		CMD_GATHER: done = _gather(p, c)
		CMD_DROP: done = _drop(p, c)
		CMD_SPY_BURN: done = _spy_burn(p, c)
		CMD_SABOTAGE: done = _sabotage(p, c)
		CMD_DISGUISE: done = _disguise(p, c)
		CMD_PREACH: done = _preach(p, c)
		CMD_GUARD: done = guard.step(p, c) if guard != null else true
		CMD_ATTACK_AREA: done = _attack_area(p, c)
		CMD_PATROL: done = _patrol(p, c)
		CMD_FOLLOW: done = _follow(p, c)
		CMD_DISMANTLE: done = _dismantle(p, c)
		CMD_ENTER: done = _enter(p, c)
		CMD_BOARD: done = _board(p, c)
		_: done = true                 # a command nobody implemented ends at once
	if done and not q.is_empty() and is_same(q[0], c) and int(c["type"]) == CMD_PATROL:
		# STICKY (0x432b72: cmdtype flag 0x80 skips the retire 0x4364d0): the leg
		# stays in the queue and the executor starts the next one, so the legs
		# cycle for ever.
		q.pop_front()
		c["entry"] = true
		c["age"] = 0
		q.append(c)
		_retire_done_guards(p, q)          # the pick 0x436797 passes them over
	elif done and not q.is_empty() and is_same(q[0], c):
		q.pop_front()
		retire(c, p)
		if q.is_empty() or int(c["type"]) == CMD_GATHER:
			p.erase("src")


func _retire_done_guards(p: Dictionary, q: Array) -> void:
	while not q.is_empty() and (int(q[0]["type"]) == CMD_PATROL or int(q[0]["type"]) == CMD_GUARD) \
			and record_done(q[0]):
		retire(q.pop_front(), p)


# State 10's once-in-8 block (FUN_00432590 0x432613 / 0x4326b0..0x432721,
# RouteProbe.exec_vehicle_bit, oracle exec_vehicle_bit): on a turn with
# `+0x2e & 7 == 0`, a GUARD / PATROL command keeps (or sets) `P[+0x10] & 8`,
# which turns the route probe's vehicle use off for him; any other command
# clears it. Aboard, he is put off a parked vehicle that has a landing point
# (FUN_00466f30(V, 1, 0) then FUN_00466c80(P, 0)) and only then gets the bit.
# The order on the start turn is the engine's (DECODED 2026-11-22): the
# command start FUN_00432df0 is never called from the think FUN_00432590 but
# from state 10's enter (0x432307) and the queue paths (0x43677b, 0x4367e4,
# 0x43d7a7), so it has run before the think's once-in-8 block (0x432613..
# 0x432721), which runs before the handler switch (0x43272b) and reads the NEW
# command's type. Ours: start (`age == 1`), this, then the handler.
func _vehicle_bit(p: Dictionary, type: int) -> void:
	if (int(p.get("phase", 0)) & 7) != 0:
		return
	var veh := int(p.get("veh", 0))
	var V = vehicles.get_vehicle(veh) if vehicles != null and veh != 0 else null
	var f := RouteProbe.exec_vehicle_bit(int(p.get("flags2", 0)), type, veh,
		func() -> bool: return V != null and not bool(V.get("dead", false)),
		func() -> bool: return vehicles.can_unload(V, false, true),
		func() -> bool: return vehicles.guard_get_off(p))
	if f != int(p.get("flags2", 0)):
		p["flags2"] = f


# --- command 0x16, BOARD a vehicle (FUN_00435160) ---------------------------
#
# A QUEUED board, as FETCH_LOST_PEOPLE's ring hands it to the ferry's driver
# (0x4c9f47: `0x435730(player, 0x16, ferry, ferry cell)`, then the two moves).
# The first turn starts Main's board walk without touching the queue; the
# command is over once he is aboard that vehicle, or once the walk has let the
# order go (`!FUN_004666f0`: the vehicle may not take him, or it is gone).
# The walk and the close test are Main's (`_board_step`), as for the human's
# board order. Record: {type: 0x16, target: vehicle id}.
func _board(p: Dictionary, c: Dictionary) -> bool:
	var vid := int(c.get("target", 0))
	if int(p.get("veh", 0)) == vid and vid != 0:
		return true
	if bool(c["entry"]):
		c["entry"] = false
		if not board.is_valid() or not bool(board.call(p, vid)):
			return true
		return false
	return int(p.get("board", 0)) != vid


# --- helpers -----------------------------------------------------------------

static func cell_centre(c: Vector2i) -> Vector2i:
	return Vector2i(((c.x & 127) << 9) + 256, ((c.y & 127) << 9) + 256)


# Command 7's point (cmd[+6/+8], fetch_wood_stall.md 1.3/5.1): the cell word
# doubled, plus 0x80 - a quarter cell in, not the centre.
static func command_point(c: Vector2i) -> Vector2i:
	return Vector2i(((c.x & 127) << 9) + 0x80, ((c.y & 127) << 9) + 0x80)


static func cell_of(pos: Vector2i) -> Vector2i:
	return Vector2i((pos.x >> 9) & 127, (pos.y >> 9) & 127)


# Command 0x13 at a point (the AI's `0x0043b540` and the assault's ring push):
# FUN_0051a2a0's sub-states, run by AttackStates as a queued machine. The first
# turn starts it; the record retires when the machine says the command is done.
func _attack_area(p: Dictionary, c: Dictionary) -> bool:
	if attack_states == null:
		return true
	var s = p.get("atk")
	if s == null or not is_same(s.get("cmd"), c):
		attack_states.begin_queued(p, c)
	return attack_states.turn_queued(p)


func _pos(p: Dictionary) -> Vector2i:
	if pos_of.is_valid():
		return pos_of.call(p)
	if p.has("px") and p.has("py"):
		return Vector2i(int(p["px"]), int(p["py"]))
	return cell_centre(Vector2i(int(p.get("gx", 0)), int(p.get("gy", 0))))


# The torus is 65536 engine units wide; a delta is the short way round.
static func _d16(a: int, b: int) -> int:
	return ((a - b + 0x8000) & 0xffff) - 0x8000


# "Within r of the target on BOTH axes" - the engine's square window.
func _within(p: Dictionary, pt: Vector2i, r: int) -> bool:
	var me := _pos(p)
	return absi(_d16(me.x, pt.x)) <= r and absi(_d16(me.y, pt.y)) <= r


# The level FILE's origin in engine units (`recenter_shift * 512`). The engine
# never recentres the map, so its unfolded movsx windows break where the FILE's
# word crosses 0x8000; ours holds game-frame positions, so the windows subtract
# this first (docs/engine/decodes/fetch_wood_stall.md section 2). Main sets it
# once the world is loaded.
var file_origin := Vector2i.ZERO


func set_file_origin(shift: Vector2i) -> void:
	file_origin = Vector2i(shift.x * 512, shift.y * 512)


# movsx of a game-frame word as the engine's FILE-frame word.
static func _f16(v: int, origin: int) -> int:
	return _s16(v - origin)


# The engine's inline window: `abs(movsx a - movsx b) < r` on both axes, no
# torus fold (0x4340e5..0x43410f) — near the 0x8000 seam it never matches, as
# in the exe.
func _box(p: Dictionary, pt: Vector2i, r: int) -> bool:
	var me := _pos(p)
	return absi(_f16(pt.x, file_origin.x) - _f16(me.x, file_origin.x)) < r \
		and absi(_f16(pt.y, file_origin.y) - _f16(me.y, file_origin.y)) < r


func _walk(p: Dictionary, cell: Vector2i) -> void:
	if walk.is_valid():
		walk.call(p, cell)


# Command 7's walk to an exact point (FUN_004e9d80 on cmd[+6] / the source's
# position): Main._cmd_walk reads `c7_point`, walks to the point itself with no
# arrival box and marks the unit `c7_goal`.
# Main writes `c7_dest`, the walk's goal +0x4f after FUN_004e9e80's rewrite
# (a point on a building's marker cell becomes its door; docs/engine/decodes/
# vault_tree.md); a rig with no such walk leaves it unset.
func _walk_point(p: Dictionary, pt: Vector2i) -> void:
	p.erase("c7_dest")
	p["c7_point"] = pt
	_walk(p, cell_of(pt))
	p.erase("c7_point")


# Every other command walk: FUN_004e9d80 sets +0x4f to the command's point,
# and the command's own window on +0x4f (`|+0x4f - pos| < r` on both axes)
# is what ends it. Main._cmd_walk reads `pt_point`/`pt_r`: the walk aims at
# the point itself with `r` as its arrival box, so the engine mover's arrival
# clamp (+0x0c & 0x200, set by the executor's think every turn) slows him
# onto it and the command's test passes.
#
# `on_goal`: the handler measures its window against +0x4f as FUN_004e9e80
# leaves it (a point on a blocked building marker cell becomes the building's
# door, a coast point moves one cell landward): command 9 (0x432789), the
# preacher (0x43a5b7), the haul. Main records the rewritten goal and
# `_goal(p, pt)` hands it back. Without it the point is the goal as given.
func _walk_exact(p: Dictionary, pt: Vector2i, r: int, on_goal := true) -> void:
	p["pt_point"] = Vector2i(pt.x & 0xffff, pt.y & 0xffff)
	p["pt_r"] = r
	p["pt_rewrite"] = on_goal
	_walk(p, cell_of(pt))
	p.erase("pt_point")
	p.erase("pt_rewrite")


# +0x4f for a walk `_walk_exact` aimed at `pt` (the rewritten goal Main
# recorded), else `pt` itself.
func _goal(p: Dictionary, pt: Vector2i) -> Vector2i:
	var d = p.get("pt_dest", null)
	if d is Array and (d[0] as Vector2i) == Vector2i(pt.x & 0xffff, pt.y & 0xffff):
		return d[1]
	return pt


# A command walk that has STOPPED short of its window. The engine has no such
# case: no command gives a walk up. The mover keeps steering at +0x4f until
# the window is met, a blocked step sidesteps and asks for a re-route every 32
# turns (FUN_004e9950), and a route that cannot be planned is state 0x21's to
# retry (FUN_004d9650) with the order kept. So a walk of ours that ends short
# (the mover's backstop, or a walk that ran on the cell glide) is started
# again at the same point, and the command waits for its own window.
func _rewalk(p: Dictionary, c: Dictionary, pt: Vector2i, r: int, on_goal := true) -> void:
	if int(c["age"]) > 1 and not _walking(p):
		_ev("rewalk", p, {"x": pt.x, "y": pt.y})
		_walk_exact(p, pt, r, on_goal)


func _walking(p: Dictionary) -> bool:
	return walking.is_valid() and bool(walking.call(p))


func _rand() -> int:
	return int(rand.call()) if rand.is_valid() else 0


func _sub(c: Dictionary, n: int) -> void:
	c["sub"] = n
	c["entry"] = true


func _ev(kind: String, p: Dictionary, extra := {}) -> void:
	var e := {"kind": kind, "person": p}
	for k in extra:
		e[k] = extra[k]
	events.append(e)


func _sound(p: Dictionary, id: int) -> void:
	_ev("sound", p, {"id": id})


# --- command 3, move (minimal: walk there, finish when it ends) --------------

func _move(p: Dictionary, c: Dictionary) -> bool:
	var tgt := Vector2i(int(c["x"]), int(c["y"]))
	if bool(c["entry"]):
		c["entry"] = false
		_walk(p, cell_of(tgt))
	if move_arrived(p, c):
		return true
	return int(c["age"]) > 1 and not _walking(p)


# --- command 0x11, PREACH at a point (FUN_0043a4d0 from sub-state 1) ---------
#
# Walk to the point; every 4th turn, once within 0x538 of it, re-test the spot
# (FUN_0043a310, one preacher per cell); within 0xc of it and the spot fit, the
# sermon begins (sub-state 2). A failing spot - when near, or on arrival - is
# replaced by the first fit cell of MWSEARCH rings 0..16 round the COMMAND
# point (Preaching.find_spot), and he walks to that. Sub-state 1 acts on even
# turns only. The command ends when the sermon does.

func _preach(p: Dictionary, c: Dictionary) -> bool:
	if preaching == null:
		return true
	var cmd_pt := Vector2i(int(c["x"]), int(c["y"]))
	if bool(c["entry"]):
		c["entry"] = false
		c["sub"] = 1
		c["dest"] = cmd_pt
		p["pdest"] = cmd_pt
		_walk_exact(p, cmd_pt, preaching.SPOT_ARRIVE)
	if int(c["sub"]) == 2:
		return not preaching.is_preaching(p)
	var ph := int(p.get("phase", 0))
	if (ph & 1) != 0:
		return false
	var dest: Vector2i = c["dest"]
	var g4f := _goal(p, dest)                # +0x4f
	var me := _pos(p)
	var ax := absi(_s16(g4f.x - me.x))
	var ay := absi(_s16(g4f.y - me.y))
	var bad := false
	if (ph & 3) == 0 and ax < preaching.SPOT_NEAR and ay < preaching.SPOT_NEAR \
			and not preaching.spot_ok(p, g4f.x, g4f.y, false):
		bad = true
	if not bad:
		var arrived: bool = ax < preaching.SPOT_ARRIVE and ay < preaching.SPOT_ARRIVE
		if not arrived:
			_rewalk(p, c, dest, preaching.SPOT_ARRIVE)
		if arrived:
			if preaching.spot_ok(p, g4f.x, g4f.y, false):
				c["sub"] = 2
				preaching.begin_sermon(p, g4f, int(c.get("sermon", CMD_PREACH)))
				return false
			bad = true
	if bad:
		c["dest"] = cmd_pt
		p["pdest"] = cmd_pt
		var pt: Vector2i = preaching.find_spot(p, cmd_pt)
		if pt.x >= 0:
			c["dest"] = pt
			p["pdest"] = pt
			_walk_exact(p, pt, preaching.SPOT_ARRIVE)
	return false


# --- command 0x3's arrival test, FUN_004336c0 --------------------------------

# s16 sign extension of a 16-bit engine coordinate.
static func _s16(v: int) -> int:
	return ((v & 0xffff) ^ 0x8000) - 0x8000


# FUN_0043bb60's torus fold: |a - b| as 16-bit signed values, then `0xffff - d`
# (not 0x10000) when it exceeds 0x7fff.
# `o`: the file origin on that axis (EnginePhysics.file_origin).
static func _fold(a: int, b: int, o := 0) -> int:
	var d := absi(_s16(a - o) - _s16(b - o))
	return 0xffff - d if d > 0x7fff else d


static func _centre_of_pair(w: int) -> Vector2i:
	return Vector2i((((w & 0xfe) + 1) << 8), ((((w >> 8) & 0xfe) + 1) << 8))


# The whole of the engine's arrival test with every input explicit (the fixture
# calls this). `ctype` picks the order's point: 3 = raw dword `c6` (x low word,
# y high word); 0x13 = cell-pair centre of `c6`'s low word; 0x16 = cell-pair
# centre of `c8`. `dest` is the walker's own +0x4f; `open_sea` is "the class
# of the destination's cell has bit 1" (class 1 only).
static func arrival_test(subtype: int, phase: int, veh: int, airship_rider: bool,
		loose: bool, ctype: int, pos: Vector2i, dest: Vector2i, vpos: Vector2i,
		c6: int, c8: int, open_sea: bool, origin := Vector2i.ZERO) -> bool:
	if (phase & 3) != 0:
		return false                          # one turn in four
	if veh != 0:
		var t := dest
		if airship_rider or open_sea:
			t = Vector2i((t.x & 0xfe00) + 0x100, (t.y & 0xfe00) + 0x100)
		return absi(_f16(t.x, origin.x) - _f16(vpos.x, origin.x)) < ABOARD_REACH \
			and absi(_f16(t.y, origin.y) - _f16(vpos.y, origin.y)) < ABOARD_REACH
	if loose:
		return absi(_f16(dest.x, origin.x) - _f16(pos.x, origin.x)) < LOOSE_REACH \
			and absi(_f16(dest.y, origin.y) - _f16(pos.y, origin.y)) < LOOSE_REACH
	var pt: Vector2i
	match ctype:
		0x13: pt = _centre_of_pair(c6 & 0xffff)
		0x16: pt = _centre_of_pair(c8 & 0xffff)
		_: pt = Vector2i(c6 & 0xffff, (c6 >> 16) & 0xffff)
	var r := SHAMAN_REACH if subtype == Person.M_PERSON_MEDICINE_MAN else FOOT_REACH
	return _fold(pos.x, pt.x, Phys.file_origin.x) < r and _fold(pos.y, pt.y, Phys.file_origin.y) < r


# The live form. The order's point is `c.x/c.y` (engine units, raw). Hooks:
# `vehicle_pos(p)` (engine units of his vehicle), `dest_of(p)` (+0x4f),
# `airship_rider(p)`, `open_sea_at(pt)`; each has a plain fallback.
var vehicle_pos: Callable = Callable()
var dest_of: Callable = Callable()
var airship_rider: Callable = Callable()
var open_sea_at: Callable = Callable()


func move_arrived(p: Dictionary, c: Dictionary) -> bool:
	var pos := _pos(p)
	var pt := Vector2i(int(c["x"]) & 0xffff, int(c["y"]) & 0xffff)
	var veh := int(p.get("veh", 0))
	var dest := pt
	if dest_of.is_valid():
		dest = dest_of.call(p)
	var vp := pos
	if veh != 0 and vehicle_pos.is_valid():
		vp = vehicle_pos.call(p)
	var rider: bool = airship_rider.is_valid() and bool(airship_rider.call(p))
	var sea: bool = open_sea_at.is_valid() and bool(open_sea_at.call(dest))
	return arrival_test(int(p.get("subtype", 0)), int(p.get("phase", 0)), veh, rider,
		(int(p.get("f10", 0)) & LOOSE_BIT) != 0 or bool(p.get("loose", false)),
		CMD_MOVE, pos, dest, vp, pt.x | (pt.y << 16), 0, sea, file_origin)


# --- command 0x1e, follow the shaman (FUN_0043daa0) --------------------------

# `c["target"]` is the followed person's `thing` (p[+0x72]). The order never
# ends while she lives on foot: it finishes the turn she dies, vanishes or
# boards a vehicle. A follower acts one turn in four after the first; within
# 0x338 of her (both axes, no torus fold) he stops re-routing; beyond it he
# re-aims only when she has moved > 0x1b7 from his own destination, and rolls a
# new speed when he has stopped. p["plan_routes"] is +0x0c & 0x2000000 and
# p["chasing"] is +0x76 & 8 (nothing reads either yet).
# Hooks: `door_of(building id) -> Vector2i` engine units; `roll_speed(p)`.
var roll_speed: Callable = Callable()


func _thing(id: int):
	if people == null:
		return null
	for q in people.list:
		if int(q.get("thing", -1)) == id:
			return q
	return null


func _follow(p: Dictionary, c: Dictionary) -> bool:
	var S = _thing(int(c.get("target", 0))) if int(c.get("target", 0)) != 0 else null
	if S == null or bool(S.get("dead", false)):
		return true                              # nobody to follow
	if int(S.get("veh", 0)) != 0:
		return true                              # she boarded a vehicle
	# `entry` is the command's own first-turn latch; a SHARED command is one
	# record for many people, so the latch is also kept per person (`fol_cmd`).
	var first := bool(c["entry"]) or not is_same(p.get("fol_cmd", null), c)
	c["entry"] = false
	p["fol_cmd"] = c
	if not first and (int(p.get("phase", 0)) & 3) != 0:
		return false
	p["plan_routes"] = true
	p["chasing"] = false
	var goal := _pos(S)
	if buildings != null:
		var sc := cell_of(goal)
		var bid: int = buildings.building_on_cell(sc.x, sc.y)
		if bid >= 0:
			var d: Vector2i = buildings.door_units(buildings.items[bid])
			if d.x >= 0:
				goal = d
	if first:
		_roll_speed(p)
		_walk(p, cell_of(goal))
		return false
	var me := _pos(p)
	if _box(p, goal, FOLLOW_NEAR):
		p["plan_routes"] = false
		return false
	p["chasing"] = true
	var dest: Vector2i = dest_of.call(p) if dest_of.is_valid() else me
	var fo := file_origin
	if absi(_f16(dest.x, fo.x) - _f16(goal.x, fo.x)) > FOLLOW_REAIM \
			or absi(_f16(dest.y, fo.y) - _f16(goal.y, fo.y)) > FOLLOW_REAIM:
		_walk(p, cell_of(goal))
	if not _walking(p):
		_roll_speed(p)
	return false


# FUN_00443b40's nobody-selected branch (packet 0x82, the G key): every person
# whose current command is a follow (state 0xa, `+0xa7` == 0x1e) is stopped.
# FUN_00433490 aims him at the centre of the cell he stands in - command type
# 0x1e's flags (0x5a7dca) carry 0x20 but no coordinate bit (0x4/0x8), so
# FUN_004389c0 leaves its output as his own position - swapping a building cell
# for its door (0x4044b0), then FUN_00436ca0 clears the command. Returns how
# many were stopped.
func stop_followers(list: Array) -> int:
	var n := 0
	for p in list:
		var h := head(p)
		if h.is_empty() or int(h["type"]) != CMD_FOLLOW:
			continue
		var at := cell_of(_pos(p))
		if buildings != null:
			var bid: int = buildings.building_on_cell(at.x, at.y)
			if bid >= 0:
				var d: Vector2i = buildings.door_units(buildings.items[bid])
				if d.x >= 0:
					at = cell_of(d)
		_walk(p, at)
		clear(p)
		p.erase("fol_cmd")
		n += 1
	return n


func _roll_speed(p: Dictionary) -> void:
	if roll_speed.is_valid():
		roll_speed.call(p)


# --- command 0xd, a spy sets a tree or a wood pile alight (FUN_00439a00) -----

# FUN_00439a00's target search at the order's cell: the wood pile there first
# (FUN_0044fe80(5, 0xb)), else the first scenery that burns — a tree (cell bit
# 0x2 is its gate, FUN_004a7730). Returns a SceneryFire key (pile id | tree
# cell) or null.
func burn_target(cell: Vector2i):
	if piles != null:
		for id in piles.at_cell(cell):
			if piles.wood_of(int(id)) > 0:
				return int(id)
	if construction != null and construction.tree_wood(cell.x, cell.y) > 0:
		return cell
	return null


func _burn_pos(key) -> Vector2i:
	if key is Vector2i:
		return cell_centre(key)
	var pl: Dictionary = piles.piles[int(key)]
	return Vector2i(int(pl["x"]), int(pl["y"]))


func _burn_alive(key) -> bool:
	if key is Vector2i:
		return construction != null and construction.tree_wood(key.x, key.y) > 0
	return piles != null and piles.has(int(key))


func _spy_burn(p: Dictionary, c: Dictionary) -> bool:
	var cell := cell_of(Vector2i(int(c["x"]), int(c["y"])))
	var first := bool(c["entry"])
	match int(c["sub"]):
		0:   # walk to the point; the move test ends it
			if first:
				c["entry"] = false
				_walk(p, cell)
			if _within(p, Vector2i(int(c["x"]), int(c["y"])), GATHER_NEAR) \
					or (int(c["age"]) > 1 and not _walking(p)):
				_sub(c, 1)
		1:   # find the target at the point; nothing there: the order ends
			var key = burn_target(cell)
			if key == null:
				return true
			c["key"] = key
			_sub(c, 2)
		2:   # walk to it; within REACH on both axes
			var key = c["key"]
			if not _burn_alive(key):
				_sub(c, 0)
				return false
			var pt := _burn_pos(key)
			if first:
				c["entry"] = false
				_walk(p, cell_of(pt))
			if _within(p, pt, REACH):
				_sub(c, 3)
			elif int(c["age"]) > 1 and not _walking(p):
				_walk(p, cell_of(pt))
		3:   # animation 101 for one play, then the ignition
			if first:
				c["entry"] = false
				var n := int(anim_len.call(Person.M_PERSON_SPY, SET_FIRE_ACTION)) if anim_len.is_valid() else 1
				c["timer"] = maxi(1, n)
				_face(p, _burn_pos(c["key"]))
				_ev("anim", p, {"name": "set_fire", "turns": c["timer"]})
			c["timer"] = int(c["timer"]) - 1
			if int(c["timer"]) <= 0:
				var key = c["key"]
				var lit: bool = scenery_fire != null and scenery_fire.ignite(key, true)       # FUN_004a7b60(t, 1, 0): the spy's flag
				_ev("burned", p, {"key": key, "lit": lit})
				return true
		_:
			return true
	return false


# --- command 0x19, a patrol leg (0x4328bc: FUN_004336c0 then the fire relight) ---
#
# The handler's whole verdict is the arrival test: `ebx` (the "finished" flag
# the executor tail at 0x432a3e reads) is set ONLY at 0x4328cf, after
# FUN_004336c0 said "arrived"; both other exits (0x432923, 0x432934) load it
# from the same byte, still 0 when the test failed. So a leg ends on arrival
# and on nothing else — there is no "the walk stopped short" exit. A walk that
# cannot be PLANNED is the state-0x21 machinery's (CantGetThere: he keeps this
# leg, re-plans on its schedule, and the executor re-STARTs it); one that plans
# but stops short of the corner holds the leg too. The legs only cycle when
# somebody reaches a corner.

func _patrol(p: Dictionary, c: Dictionary) -> bool:
	var cell: Vector2i = c["cell"]
	var corner := Vector2i((cell.x & 127) << 9, (cell.y & 127) << 9)
	if bool(c["entry"]):
		c["entry"] = false
		_walk(p, Vector2i(cell.x & 127, cell.y & 127))
	if move_arrived(p, {"type": CMD_MOVE, "x": corner.x, "y": corner.y}):
		if patrol_arrive.is_valid():
			patrol_arrive.call(Vector2i(cell.x & 127, cell.y & 127))
		return true
	return false


# --- command 7, gather wood (FUN_004340a0, sub-states 0..3) ------------------

# FUN_004a74e0(p, &pos, r0, r1, kind): the first wood source in the ring
# walker's order from `pos` (engine units). kind 0 = trees and piles, 1 = trees
# only, 2 = piles only. A pile's row flags (0x64) carry bit 4 ("a wood source")
# and no 0x10; a growing tree's carry 0x10, so a tree needs kind 0 or 1 and a
# pile kind 0 or 2. Returns {} or {"kind": "tree", "cell"} / {"kind": "pile",
# "id"}. The route probe (0x004ea6b0/0x004ea970) is the injected `probe_source`,
# and the source is taken WHATEVER it answers: both branches after the call
# reach `0x4a76ef` (`mov ebx, edi`), a failure only clears P's "last plan
# failed" bit (0x4a76a8). So the first source in ring order wins even when it
# is unreachable, and his walk to it then fails (the probe has cached the pair)
# into can't-get-there (docs/engine/pathfinding.md "The route probe").
func find_source(p: Dictionary, pos: Vector2i, r0: int, r1: int, kind: int) -> Dictionary:
	var c0 := cell_of(pos)
	var facing := int(p.get("facing", 0)) & 0x7ff           # +0x5d
	for o in Idle.walk(r0, r1, facing):
		var c := Vector2i(PopWorld.wrapc(c0.x + o.x), PopWorld.wrapc(c0.y + o.y))
		var hit := _source_on_cell(c, kind)
		if hit.is_empty():
			continue
		# NO FOG TEST: FUN_004a74e0 reads no fog state (no [0x895da8] operand in
		# 0x4a74e0..0x4a7724, aligned listing; its callees 0x49a2f0/0x49a3f0/
		# 0x49a5d0 are the ring iterator, 0x4ea6b0/0x4ea970 the route check,
		# 0x44e940/0x5178d0 the cell lookup and relink, and none of
		# visibility.md §6's 37 `& 4` sites lies there). A human's brave sent to
		# gather beside unexplored land takes an unexplored tree like any other.
		# The fog-gated wood search is the site wood list 0x93a7a0
		# (wood_list.md), which the hut upgrade uses.
		if probe_source.is_valid():
			probe_source.call(p, c)
		return hit
	return {}


# The cell's first scenery thing the kind accepts (FUN_004a74e0's per-cell
# walk), in the cell list's own order: newest ARRIVAL first across trees, plants
# and piles (mover.md 6.2, `Construction.cell_scenery`). A tree (row flag 0x10)
# needs kind 0 or 1, a pile (flag 4, no 0x10) kind 0 or 2; a plant has neither
# flag and is passed over.
func _source_on_cell(c: Vector2i, kind: int) -> Dictionary:
	if construction != null and construction.has_method("cell_scenery"):
		for e in construction.cell_scenery(c):
			var key = e["key"]
			if key is Vector3i:
				continue                                   # a plant
			if key is Vector2i:
				if (kind == 0 or kind == 1) and construction.tree_wood(key.x, key.y) > 0:
					return {"kind": "tree", "cell": key}
			elif (kind == 0 or kind == 2) and piles != null and piles.wood_of(int(key)) > 0:
				return {"kind": "pile", "id": int(key)}
		return {}
	# No Construction (a module test): piles, newest first, then the tree.
	if kind == 0 or kind == 2:
		if piles != null:
			for id in piles.at_cell(c):
				if piles.wood_of(int(id)) > 0:
					return {"kind": "pile", "id": int(id)}
	if kind == 0 or kind == 1:
		if construction != null and construction.tree_wood(c.x, c.y) > 0:
			return {"kind": "tree", "cell": c}
	return {}


func source_cell(src: Dictionary) -> Vector2i:
	if String(src.get("kind", "")) == "pile":
		return piles.cell_of(int(src["id"])) if piles != null else Vector2i(-1, -1)
	return src.get("cell", Vector2i(-1, -1))


func source_wood(src: Dictionary) -> int:
	if String(src.get("kind", "")) == "pile":
		return piles.wood_of(int(src["id"])) if piles != null else 0
	var c: Vector2i = src.get("cell", Vector2i(-1, -1))
	return construction.tree_wood(c.x, c.y) if construction != null else 0


func _source_pos(src: Dictionary) -> Vector2i:
	if String(src.get("kind", "")) == "pile" and piles != null and piles.has(int(src["id"])):
		var pl: Dictionary = piles.piles[int(src["id"])]
		return Vector2i(int(pl["x"]), int(pl["y"]))
	return cell_centre(source_cell(src))


# The order the kinds are tried in (0x00434146..): `cmd[+1]` bit 4 = trees
# first, bit 8 = piles first, only when exactly one is set; then kind 0.
static func kind_order(flags: int) -> Array:
	var f := flags & 12
	if f == 4:
		return [1, 0]
	if f == 8:
		return [2, 0]
	return [0]


func _gather(p: Dictionary, c: Dictionary) -> bool:
	var first := bool(c["entry"])
	var tgt := Vector2i(int(c["x"]), int(c["y"]))
	match int(c["sub"]):
		0:   # 0x004340ba
			# The walk is the command START's (FUN_00432df0 0x4332ec: type flag 1
			# set, 0x200000 clear -> FUN_004e9d80(p, &cmd[+6]), a route to the
			# exact point); it runs on the command's first step, as here. Sub 0's
			# entry is the walk pose and speed roll FUN_004d4f40 (0x4340cd). The
			# test runs on the entry turn and on every turn with +0x2e even
			# (0x4340db), strict `<` 0x838 on both axes, movsx differences.
			if first:
				c["entry"] = false
				if bool(c.get("walked", false)):
					# The start already routed him and the mover has run this
					# think (the hut fetcher's first think, Main._fetch_first_
					# thinks): sub 0's entry roll is the walk's speed from the
					# next turn on (level1_hut_race.md §19).
					_roll_speed(p)
					if p.has("cmd_speed") and bool(p.get("ew", false)):
						p["speed"] = int(p["cmd_speed"])
				else:
					_walk_point(p, tgt)
					_roll_speed(p)
			if (first or (int(p.get("phase", 0)) & 1) == 0) and _box(p, tgt, GATHER_NEAR):
				_sub(c, 1)
			elif not first and int(p.get("state", 0)) != 0x21 and (int(c["age"]) & 15) == 0 \
					and not _walking(p):
				# OURS: the engine's walk is the person's own movement and a state
				# change cannot drop it; ours is an `ordered` flag that a state
				# change (a plan's stand-aside timing out, state 0x23 -> default)
				# clears, leaving sub 0 waiting on a walk that no longer exists.
				# Re-issue it, at most every 16 turns, never from can't-get-there.
				_ev("gather_rewalk", p, {})
				_walk_point(p, tgt)
		1:   # 0x0043412c
			var src := {}
			for k in kind_order(int(c.get("flags", 0))):
				src = find_source(p, tgt, 0, GATHER_RINGS, int(k))
				if not src.is_empty():
					break
			if src.is_empty():
				p.erase("src")                # p[+0x72] = 0
				return true
			p["src"] = src
			c["src"] = src
			_sub(c, 2)
		2:   # 0x004341b3
			var src: Dictionary = c["src"]
			if source_wood(src) <= 0:
				_sub(c, 1)                    # the source is gone: search again
				return false
			# 0x4341da: on entry the walk pose and speed roll (0x4d4f40), then a
			# route to the source's position (0x4e9d80). Every turn with +0x2e
			# even (0x434202, the entry turn included) he arrives when his
			# DESTINATION +0x4f/+0x51 — the source point the route aimed at — is
			# within 0x70 of him, strict, on both axes (0x43420c..0x434232).
			if first:
				c["entry"] = false
				_roll_speed(p)
				_walk_point(p, _source_pos(src))
			if (int(p.get("phase", 0)) & 1) == 0:
				# +0x4f, not the source: on a building's marker cell the walk's
				# goal is that building's door (FUN_004e9e80 0x4ea025..0x4ea062).
				var at: Vector2i = p.get("c7_dest", _source_pos(src))
				if _box(p, at, REACH):
					_sub(c, 3)
				elif int(c["age"]) > 1 and not _walking(p):
					_ev("rewalk", p, {"x": at.x, "y": at.y})   # see _rewalk
					_walk_point(p, _source_pos(src))
		3:   # 0x00434260
			var src: Dictionary = c["src"]
			var pile := String(src.get("kind", "")) == "pile"
			# EVERY turn, before anything else (0x434260..0x434285, the same
			# test as sub 2's): the source `p[+0x72]` null, dead (`+0xc & 1`)
			# or emptied (`+0x2a == 0`) -> sub 1, a fresh search round the
			# command point (0x434384). A tree felled by someone else under his
			# axe is let go at once: he re-targets, or the command ends — he
			# does not finish the stroke and take nothing.
			if source_wood(src) <= 0:
				_ev("work_end", p)            # the stroke's pose goes with it
				_sub(c, 1)
				return false
			if first:
				c["entry"] = false
				# The WORK pose first (FUN_004d50d0), THEN the sound: the call
				# records the animation id the pose just set (0x48a050 +0x1a).
				_ev("chop_start", p, {"src": src})
				_ev("sound", p, {"id": SND_CHOP, "flags": 0x10})
				c["timer"] = PILE_CHOP_TURNS if pile else _chop_turns(p)
			if pile:
				_sound(p, SND_PILE)
			c["timer"] = int(c["timer"]) - 1
			if int(c["timer"]) > 0:
				return false
			# 0x004a7860(source, p, word [0x5a7074 + 50*type]): the generic
			# take, min(capacity room, what is there).
			var got := 0
			if construction != null:
				got = int(construction._src_take(
					src["id"] if pile else src["cell"],
					construction._carry_room(p), int(p.get("owner", -1))))
			p["carrying"] = int(p.get("carrying", 0)) + got
			_ev("chop_end", p, {"src": src, "taken": got})
			# A LATER command (FUN_004340a0 reads words +0x8d from +0xa6)
			# whose record flag is clear takes over: FUN_00434394 only runs for
			# a person with nothing live queued after the gather.
			var q: Array = p["cmds"]
			for k in range(1, q.size()):
				if not record_done(q[k]):
					return true
			_sub(c, 4)
		4:   # 0x00434394 — haul it himself
			if not (wood_sites.is_valid() and site_info.is_valid()):
				if first:
					c["entry"] = false
					_ev("gather_haul", p, {"src": c.get("src", {})})
				return false
			return _haul_pick(p, c, first)
		_:   # 5 - 0x00434538: drop at the door, step one cell aside
			return _haul_drop(p, c, first)
	return false


# Sub-state 4. On entry: make the wood-delivery marker if the command has none
# (a thing of type 10 subtype 0x12 at the command's point, its list filled by
# 0x5032a0), take `T = 0x5034e0(marker, p)`; none -> the command finishes.
# Later turns: T gone -> fail; every 16 turns (+0x2e & 0xf == 0) a need test
# `<= 0` -> fail; every other turn within 0x70 of its door -> sub-state 5. A
# fail sets the marker's rebuild byte (+0x66) and re-enters 4 fresh; a fail and
# an arrival on one turn is a fail.
func _haul_pick(p: Dictionary, c: Dictionary, first: bool) -> bool:
	var owner := int(p.get("owner", 0))
	if first:
		c["entry"] = false
		var cc := Vector2i(int(c["x"]) & 0xffff, int(c["y"]) & 0xffff)   # cmd[+6/+8], engine units
		var m = c.get("marker", null)
		if m == null:
			m = WoodMarker.new()
			m.attach()
			c["marker"] = m
			m.mx = cc.x
			m.my = cc.y
			m.owner = owner
			m.refill(cc.x, cc.y, wood_sites.call(owner))   # the create's fill, 0x500cef
			markers.append(m)
		elif bool(m.rebuild):
			m.refill(cc.x, cc.y, wood_sites.call(owner))
		var live := func(th: int) -> bool: return not (site_info.call(th, p) as Dictionary).is_empty()
		var t: int = m.take(live)
		if t == 0:
			p.erase("site")
			return true
		c["site"] = t
		p["site"] = t                              # p[+0x72]
		var info: Dictionary = site_info.call(t, p)
		_walk_exact(p, info["door"], REACH + 1)
		return false
	var t2 := int(c.get("site", 0))
	var info2: Dictionary = site_info.call(t2, p) if t2 != 0 else {}
	var fail := info2.is_empty()
	if not fail and (int(c["age"]) & 0xf) == 0 and int(info2["need"]) <= 0:
		fail = true
	if fail:
		(c["marker"] as RefCounted).rebuild = true
		_sub(c, 4)
		return false
	if (int(c["age"]) & 1) == 0:
		var at: Vector2i = info2["door"]
		if _within(p, _goal(p, at), REACH):
			_sub(c, 5)
		else:
			_rewalk(p, c, at, REACH + 1)
	return false


# Sub-state 5. On entry: `0x4d58c0(p, 0)` — drop what he carries as piles where
# he stands (the door); walk to `0x409dd0(T)`: T's door point stepped 0x200 along
# `T[+0x26] + 0x200` (0x4e6a70), off the piles. Every other turn within 0x70
# of it -> finished.
func _haul_drop(p: Dictionary, c: Dictionary, first: bool) -> bool:
	if first:
		c["entry"] = false
		_drop_here(p)
		var info: Dictionary = site_info.call(int(c.get("site", 0)), p) \
			if site_info.is_valid() else {}
		if info.is_empty():
			return true
		var d: Vector2i = info["door"]
		var step := Phys.move(d.x, d.y, (int(info["angle"]) + 0x200) & 0x7ff, 0x200)
		c["aside"] = step
		_walk_exact(p, step, REACH + 1)
		return false
	if (int(c["age"]) & 1) != 0:
		return false
	var at: Vector2i = c["aside"]
	if _within(p, _goal(p, at), REACH):
		return true
	_rewalk(p, c, at, REACH + 1)
	return false


func _drop_here(p: Dictionary) -> void:
	if piles == null:
		return
	var here := _pos(p)
	var r: Dictionary = piles.drop_carried(here.x, here.y, int(p.get("carrying", 0)), false)
	p["carrying"] = int(r["left"])
	for _i in range(int(r["sounds"])):
		_sound(p, SND_DROP)
	_ev("dropped", p, {"piles": r["piles"]})


# COMMAND 8 AT THE DOOR (FUN_00434610 sub 1, 0x434a07..0x434a42): a walker
# who arrives within 0x70 of the door with room inside goes to sub 4 and calls
# `FUN_004d58c0(P, 0)` first - so whatever he carries is left as piles ON THE
# DOOR, which is how the hut upgrade's wood comes to lie outside the hut
# (docs/engine/decodes/wood_visuals.md section 3). True when he held any.
func drop_at_door(p: Dictionary) -> bool:
	if int(p.get("carrying", 0)) <= 0:
		return false
	_drop_here(p)
	return true


func _chop_turns(p: Dictionary) -> int:
	if construction != null and construction.types != null:
		return int(construction.types.person_chop_turns(int(p.get("subtype", 2))))
	return 20


# --- command 8 as a queued hand-over (see CMD_ENTER) -------------------------
func _enter(p: Dictionary, c: Dictionary) -> bool:
	if enter_building.is_valid():
		enter_building.call(p, int(c.get("building", 0)))
	return true


# --- command 9, drop (0x0043277e -> 0x004d58c0) ------------------------------

func _drop(p: Dictionary, c: Dictionary) -> bool:
	var tgt := Vector2i(int(c["x"]), int(c["y"]))
	if bool(c["entry"]):
		c["entry"] = false
		_walk_exact(p, tgt, REACH + 1)
	if (int(c["age"]) & 1) != 0:            # every OTHER turn
		return false
	if not _within(p, _goal(p, tgt), REACH):    # |+0x4f - pos| (0x432789)
		_rewalk(p, c, tgt, REACH + 1)
		return false
	_drop_here(p)
	return true


# --- command 0xa, dismantle (FUN_00497a30; docs/engine/decodes/dismantle.md) --
#
# The record is {"building": id}. Six sub-states: 0 accept, 1 to the door (drop
# what he carries), 2 to the front, 5 to a work spot (eject the occupants; ONE
# game draw for the spot), 3 work (ONE draw for the timer) then take, 4 leave.
# Each walk aims at its point (`_walk_exact`) and ends by the sub-state's own
# window; one that stops short is started again (`_rewalk`).

func _arrived(p: Dictionary, c: Dictionary, pt: Vector2i, r: int) -> int:
	# 1 arrived, 0 keep walking (never "gave up": no engine command does).
	if _within(p, pt, r):
		return 1
	_rewalk(p, c, pt, r + 1, false)
	return 0


func _carry_cap(p: Dictionary) -> int:
	var t = buildings.types if buildings != null else null
	return int(t.person_wood(int(p.get("subtype", 2)))) if t != null else 100


func _dismantle(p: Dictionary, c: Dictionary) -> bool:
	if buildings == null:
		return true
	var id := int(c["building"])
	var b = buildings.get_building(id)
	var first := bool(c["entry"])
	var gone: bool = b == null or int(b["state"]) == buildings.STATE_GONE
	# Sub 4 outlives the building: he walks the last load to the door that was.
	if gone and int(c["sub"]) != 4:
		return true                          # the building is gone: the order ends
	var door: Vector2i
	var front: Vector2i
	if gone:
		door = c["door"]
		front = c["front"]
	else:
		door = buildings.door_units(b)
		if door.x < 0:
			return true
		var fp = buildings.door_point(b, "front_grid")
		front = door
		if fp != null:
			front = Vector2i(int(round((fp as Vector2).x * 512.0)) & 0xffff,
				int(round((fp as Vector2).y * 512.0)) & 0xffff)
		c["door"] = door
		c["front"] = front
	var even := (int(c["age"]) & 1) == 0
	match int(c["sub"]):
		0:   # accept: a building of his own tribe
			# FUN_00436b90(p, 0xa) first (0x497a71): a NON-GHOST BRAVE only
			# (pointer_actions.md 13.5) - anyone else the toggle's rewrite or
			# ejection handed 0xa drops it here.
			if not may_dismantle(p):
				return true
			if int(b.get("owner", -1)) != int(p.get("owner", -2)):
				return true
			var here := cell_of(_pos(p))
			if buildings.building_on_cell(here.x, here.y) == id \
					and int(p.get("carrying", 0)) == 0:
				_sub(c, 2)
			else:
				_sub(c, 1)
		1:   # to the door; drop everything carried
			if first:
				c["entry"] = false
				_walk_exact(p, door, DISM_DOOR + 1, false)
			if even:
				var a := _arrived(p, c, door, DISM_DOOR)
				if a > 0:
					if int(p.get("carrying", 0)) > 0 and piles != null:
						var here := _pos(p)
						var r: Dictionary = piles.drop_carried(here.x, here.y,
							int(p.get("carrying", 0)), false)
						p["carrying"] = int(r["left"])
						for _i in range(int(r["sounds"])):
							_sound(p, SND_DROP)
						_ev("dropped", p, {"piles": r["piles"]})
					_sub(c, 2)
		2:   # to the front point
			if first:
				c["entry"] = false
				_walk_exact(p, front, DISM_FRONT + 1, false)
			if even:
				var a := _arrived(p, c, front, DISM_FRONT)
				if a > 0:
					_sub(c, 5)
		5:   # to a work spot round the front; everyone inside comes out
			if first:
				c["entry"] = false
				buildings.dismantle_eject(id)
				var off: int = buildings.types.strike_offset(int(b["subtype"])) \
					if buildings.types != null else 256
				var ang := _rand() & 0x7ff
				var spot := Phys.move(front.x, front.y, ang, off)
				c["spot"] = spot
				c["angle"] = ang
				_walk_exact(p, spot, DISM_DOOR + 1, false)
			if even:
				var a := _arrived(p, c, c["spot"], DISM_DOOR)
				if a > 0:
					p["facing"] = int(c["angle"])
					_sub(c, 3)
		3:   # work, then take
			if first:
				c["entry"] = false
				_ev("work_start", p, {"building": id})
				c["timer"] = DISM_WORK_BASE + (_rand() & 0x1f)
			c["timer"] = int(c["timer"]) - 1
			if int(c["timer"]) > 0:
				return false
			_ev("work_end", p, {"building": id})
			if int(b.get("dmg_delay", 0)) > 1:
				_sub(c, 2)                   # damaged too recently: go round
			else:
				var carry := _carry_cap(p)
				var have := int(p.get("carrying", 0))
				if have < carry:
					var r: Dictionary = buildings.dismantle_take(id, carry - have)
					p["carrying"] = have + int(r["taken"])
					_ev("dismantled", p, {"building": id, "taken": int(r["taken"]),
						"gone": bool(r["gone"])})
					_sub(c, 4 if bool(r["gone"]) else 1)
				else:
					_sub(c, 1)               # hands full: back to the door
		4:   # leave: walk to the door; he KEEPS the last load
			if first:
				c["entry"] = false
				_walk_exact(p, door, DISM_LEAVE + 1, false)
			if even:
				var a := _arrived(p, c, door, DISM_LEAVE)
				if a > 0:
					return true
		_:
			return true
	return false


# --- command 0x10, the disguise (0x00432814 -> 0x004de760) -------------------

func _disguise(p: Dictionary, c: Dictionary) -> bool:
	Spy.disguise(p, int(c["tribe"]), Spy.delay_from(constants))
	# A spy in a vehicle: the boat counts as the enemy's from this moment.
	if p.has("veh") and vehicle_owner.is_valid():
		vehicle_owner.call(p, Spy.looks_as(p))
	_ev("disguised", p, {"tribe": int(c["tribe"])})
	return true


# --- command 0xf, sabotage (FUN_00439d30) ------------------------------------

# The target is looked up afresh every step: the building whose footprint holds
# the front point's cell. None there -> the command finishes at once. It does
# NOT check that the building is an enemy's.
func _target(c: Dictionary):
	if buildings == null:
		return null
	var cell: Vector2i = c["cell"]
	var id: int = buildings.building_on_cell(cell.x, cell.y)
	if id < 0:
		return null
	return buildings.get_building(id)


# The cell of a building's FRONT point (FUN_00404420; SHAPES +4/+5) - what the
# order record carries. (-1, -1) with no footprint data.
func front_cell(b: Dictionary) -> Vector2i:
	var fp = buildings.door_point(b, "front_grid") if buildings != null else null
	if fp == null:
		return Vector2i(int(b["gx"]), int(b["gy"]))
	return Vector2i(PopWorld.wrapc(int(floor((fp as Vector2).x))),
		PopWorld.wrapc(int(floor((fp as Vector2).y))))


func _front_units(b: Dictionary) -> Vector2i:
	var fp = buildings.door_point(b, "front_grid") if buildings != null else null
	if fp == null:
		return cell_centre(Vector2i(int(b["gx"]), int(b["gy"])))
	return Vector2i(int(floor((fp as Vector2).x * 512.0)) & 0xffff,
		int(floor((fp as Vector2).y * 512.0)) & 0xffff)


func _face(p: Dictionary, toward: Vector2i, add := 0) -> void:
	var me := _pos(p)
	p["cmd_face"] = (Phys.atan_engine(_d16(toward.x, me.x), _d16(toward.y, me.y)) + add) & 0x7ff


func _sabotage(p: Dictionary, c: Dictionary) -> bool:
	var b = _target(c)
	if b == null:
		return true
	var first := bool(c["entry"])
	var front := _front_units(b)
	match int(c["sub"]):
		0:   # 0x00439dbb: the approach
			if first:
				c["entry"] = false
				_roll_speed(p)                # FUN_004d4f40 at 0x439dce, before the route
				# FUN_0040a6b0 (ai-computer-player.md S.1): the footprint's 0x20 cell
				# (else the door's), pushed against the wall facing the front point.
				var ap: Array = buildings.sabotage_approach_of(b)
				if not ap.is_empty():
					c["dest"] = Vector2i(int(ap[0]), int(ap[1]))
				else:
					var du: Vector2i = buildings.door_units(b)
					c["dest"] = du if du.x >= 0 else front
				_walk_exact(p, c["dest"], ARRIVE + 1, false)
				# 0x439df2..0x439e1d: the route request just made (FUN_004e9d80
				# -> FUN_004e9e80 clears the bit, FUN_004ea970's failure arm
				# sets it) left `+0x10 & 0x10000000` - no route to the approach
				# point: clear it and walk to the DOOR (FUN_004044b0) instead.
				if (int(p.get("flags2", 0)) & RouteProbe.F_PLAN_FAILED) != 0:
					p["flags2"] = int(p["flags2"]) & ~RouteProbe.F_PLAN_FAILED
					var dd: Vector2i = buildings.door_units(b)
					c["dest"] = dd if dd.x >= 0 else front
					_walk_exact(p, c["dest"], ARRIVE + 1, false)
			var dest: Vector2i = c["dest"]
			if _within(p, dest, ARRIVE):
				_sub(c, 1)
			else:
				_rewalk(p, c, dest, ARRIVE + 1, false)
		1:   # 0x00439e69: he glances left and right
			if first:
				c["entry"] = false
				c["timer"] = LOOK_TURNS
				_ev("anim", p, {"name": "stand"})
				_face(p, front, -LOOK_ANGLE)
			c["timer"] = int(c["timer"]) - 1
			if int(c["timer"]) > 0:
				if (int(c["age"]) & 3) == 0:
					_face(p, front, LOOK_ANGLE if (int(c["age"]) & 4) != 0 else -LOOK_ANGLE)
			else:
				_sub(c, 2)
			_spotted(p)
		2:   # 0x00439fb5: the strike
			if first:
				c["entry"] = false
				_face(p, front)
				var n := int(anim_len.call(Person.M_PERSON_SPY, SET_FIRE_ACTION)) if anim_len.is_valid() else 1
				# DECODED (0x439fd1..0x43a021): anim 0x65, `+0x39 = 0`,
				# `+0x37 = 1`, `+0x70 = frames * (selector[+3] + 1)` — one play
				# — counted down from this same turn; at <= 0 the strike.
				c["timer"] = maxi(1, n)
				_ev("anim", p, {"name": "set_fire", "turns": c["timer"]})
			c["timer"] = int(c["timer"]) - 1
			if int(c["timer"]) <= 0:
				var me := _pos(p)
				var ang := Phys.atan_engine(_d16(front.x, me.x), _d16(front.y, me.y))
				var pt := Phys.move(me.x, me.y, ang, EFFECT_DISTANCE)
				_ev("effect", p, {"id": EFFECT_SABOTAGE, "pos": pt, "tribe": int(p.get("owner", -1))})
				_sound(p, SND_SABOTAGE)
				_sub(c, 3)
			_spotted(p)
		3:   # 0x0043a107: back turned, then the match
			if first:
				c["entry"] = false
				c["timer"] = TURN_AWAY_TURNS
				# The entry sets the step flag `+0x76 |= 0x10` (and `+0xa8 = 0`,
				# which nothing in the handler or its callees reads), and the
				# block that consumes the flag runs the SAME turn (0x43a12f):
				# FUN_004d4f40, the walk pose and speed roll (one game-RNG
				# draw), then the turn-about to `+0x5d + 0x400`.
				_roll_speed(p)
				_face(p, front, 0x400)
			c["timer"] = int(c["timer"]) - 1
			if int(c["timer"]) <= 0:
				_face(p, front)
				var began: bool = buildings.set_burning(b, int(p.get("owner", -1)), true)
				_ev("sabotaged", p, {"building": int(b["id"]), "burning": began})
				_sub(c, 4)
		4:   # 0x0043a1f8: the aftermath and the discovery roll
			if first:
				c["entry"] = false
				c["timer"] = AFTERMATH_TURNS
				_face(p, front)
				_discovery_roll(p, b)
			c["timer"] = int(c["timer"]) - 1
			if int(c["timer"]) <= 0:
				return true
		_:
			return true
	return false


# `[0x89c661] & 8` = a NETWORK GAME (ai-computer-player.md S.4; set only by the
# front end's game-start handler on the network branch). We have no network
# game, so it is false; sabotage sub 4's discovery roll never runs when set.
var network_game := false

# The discovery roll: skipped for a computer player's spy and in a network
# game (`[0x89c661] & 8`, S.4); `rand() % 100 < attribs[owner of B][SPY_DISCOVER_CHANCE]`
# unmasks him; then 0x004da170 - an invisible spy becomes visible (sound 0x35).
func _discovery_roll(p: Dictionary, b: Dictionary) -> void:
	var computer := is_computer.is_valid() and bool(is_computer.call(int(p.get("owner", -1))))
	if not computer and not network_game:
		var chance := int(discover_chance.call(int(b.get("owner", -1)))) if discover_chance.is_valid() else 0
		var roll := _rand() % DISCOVER_DICE
		if roll < chance:
			Spy.unmask(p)
			_ev("unmasked", p, {"why": "discovered"})
	if int(p.get("invisible_turns", 0)) > 0:
		p["invisible_turns"] = 0
		p["flags2"] = int(p.get("flags2", 0)) & ~Person.FLAG2_INVISIBLE
		_ev("visible", p)
		_sound(p, SND_REVEALED)


# FUN_00439c30, the SPOTTED test (sub-states 1 and 2): any person on the 3x3
# cells round the spy owned by the tribe he LOOKS like gives him away
# (DECODED, ai-computer-player.md S.3); on a hit 0x43a0f5 unmasks him and the
# handler returns its running value, so the sabotage carries on. In play: a
# spy is caught by brushing past the very people he imitates.
func _spotted(p: Dictionary) -> void:
	if people == null or Spy.b2(p) == ((int(p.get("owner", 0)) & 3) << 6):
		return                               # nothing to give away: already himself
	var look := Spy.looks_as(p)
	var here := cell_of(_pos(p))
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			for q in people.at_cell(PopWorld.wrapc(here.x + dx), PopWorld.wrapc(here.y + dy)):
				if is_same(q, p) or bool(q.get("dead", false)):
					continue
				# S.3: 0x439c30 skips anyone with +0xc & 0x800000 (inside a
				# building) - the tower guard and trainees who stay LINKED to the
				# cell lists. A tower's man (`tower`) is such a person.
				if (int(q.get("flags", 0)) & TowerOcc.FLAG_IN_BUILDING) != 0 \
						or q.get("tower", null) != null:
					continue
				if int(q.get("owner", -1)) == look:
					Spy.unmask(p)
					_ev("unmasked", p, {"why": "spotted", "by": q})
					return
