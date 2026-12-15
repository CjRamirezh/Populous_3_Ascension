extends RefCounted
# PEOPLE ATTACKING A BUILDING — FUN_0051a2a0 sub-state 3, and what it does to a
# manned guard tower. docs/engine/guard-tower.md §6 carries every address; this
# header says what the code below does and where it departs.
#
# HOW AN ATTACK ON A BUILDING STARTS (both DECODED):
#
#   * The enemy SCAN (FUN_0051e5e0 -> FUN_0051eab0) of a person whose state has
#     flag 8 (1, 13, 17, 18, 19, 21, 30 — the idle family, and state 21, the
#     guard-tower occupant) and who is in no vehicle runs with `flagA` set: a
#     cell with no fightable person on it whose OWNER nibble is an enemy and
#     which is a building footprint (`cell & 0x200`) answers 3. The command it
#     mints is 0x15 with flag 2, and FUN_0051c4c0 turns that into target kind
#     3 — the building. (`Combat.search(me, r, true)`.)
#   * The player's click on an enemy operating building issues command 0x13
#     ("attack place", pointer_actions.md); FUN_0051c4c0 picks the building as
#     kind 3 when no enemy person is nearer.
#
# WHAT THE ATTACKER THEN DOES — `person[+0xa8]`, the sub-sub-state (DECODED):
#
#   0x1e  walk to the building's DOOR (FUN_00438f20(p, 0x38): FUN_004044b0's
#         point, arrival within 0x70 on both axes, tested on even turns);
#         +0x70 = 0x40 turns to get there or the attack is dropped.
#   0x1f  walk on to its FRONT point (FUN_00439030 -> FUN_00404420, a direct
#         walk once within 0x138 of the door; arrival within 0x6f); another
#         0x40 turns. On arrival FUN_0051e300 asks "anyone inside?"
#         (`b[+0xa6]` for an operating building): nobody -> 0x17, the strike
#         loop; a building under construction with enemies round it -> drop;
#         otherwise -> 0x25.
#   0x25  THE PULL. WORK animation (FUN_004d50d0, action 6), speed 0; every
#         turn the building SHAKES (FUN_00407810(b, 6)) and is marked attacked
#         (FUN_0040bae0). After 16 turns, each turn: empty -> 0x17; else if
#         the building's eject-ready bit `+0x9c & 4` is up (set by its own
#         think one turn in 32) -> FUN_00407490(b, 0) takes the FIRST occupant
#         out and the attacker starts a DUEL in MODE 1 with him
#         (FUN_0051e150(attacker, occupant, 1), sim/Combat.gd) — the occupant
#         is thrown out of the door. So a building gives up at most one person
#         a 32-turn cycle however many hammer at it.
#   0x17  walk to a random point `typerec[+0x22]` from the FRONT point
#         (one `rand & 0x7ff` for the angle; the shaman uses the front point
#         itself); arrival within 0x6f -> 0x2e. No timeout.
#   0x2e  HAMMER: WORK animation, sound event 1, `+0x70 = (rand & 0xf) + 8`
#         turns; every turn the building shakes, is marked attacked and takes
#         FUN_00409140 — `person_type[+0x12] >> 2` into its damage
#         accumulator (Buildings.strike) unless the attacker is a Ghost Army
#         copy (`+0x11 & 8`). Then back to 0x17.
#
# There is no exit from the 0x17/0x2e loop but the building's going (the target
# test at the top of FUN_0051a2a0) — the attackers hammer until it falls.
#
# WHAT INTERRUPTS IT (DECODED): a 0x15 attacker re-picks every fourth turn
# (0x51a801) over his OWN cell only (the fresh command's radius bytes are 0),
# so an enemy standing on his cell is fought instead; a 0x13 attacker is
# scanned by the ordinary epilogue with the command's engage mode 2 (his own
# cell, again) — except while hammering, which FUN_004d44e0 refuses
# (`+0xa8 == 0x2e`). After the fight the command resumes at sub-state 0 and
# re-picks the building.
#
# DEPARTURES, ours and named:
#   1. Cells outside the building's reach. The walk to the door is Main's
#      ordinary order walker (cells), as for every attack in sim/Combat.gd; at
#      the door cell the attacker takes real engine positions (`batk_pos`) and
#      from there every step is the generic mover's (Combat.mover_turn, at the
#      top of his turn as at 0x4d32d6), aimed by each sub-state's entry with
#      the engine's own steer, face and speed roll (0x1e FUN_00438f20, 0x1f
#      FUN_00439030, 0x17 0x51b149..0x51b1fd, 0x34 FUN_00439480); the work
#      poses stand him (`+0x5f = 0`). combat.md §24.1a.
#   2. The command place. A clicked attack (0x13) first walks to the door cell
#      (`A8_APPROACH`, the walk sub-state 0 does to the command's place) with
#      no timeout; 0x1e's 64 turns begin within a cell of it. The engine's
#      arrival box for 0x13's place (FUN_00438af0, the command's own radius
#      bytes) is not read.
#   3. The resume after a fight restarts at that same approach, where the
#      engine re-picks through FUN_0051c4c0 over the command's square.
#   4. Plans (cell flag 0x400, target kind 4 — the attackers stamp out an
#      enemy's building PLAN, sub-states 4/5) are not here.
#
# THE MAGICAL PRISON (subtype 0x13) — DECODED 2026-10-24 (prison.md §3):
# the first turn of case 3 picks `+0xa8 = (-(subtype == 0x13) & 0x16) + 0x1e`
# (0x51b10f), i.e. 0x34 for a prison, so its attackers never go near the door:
#   0x34  entry (0x51b438..0x51b5a1): the prison's point snapped to its cell
#         centre, one game-RNG draw for the angle, FUN_004e6a70 out by
#         typerec[+0x22] (word 0x5a77ee = 360 for type 19), then out 0x20 at a
#         time while that cell holds a building id (`cell u16 +8 & 0x3ff`),
#         and the walk there (FUN_004e9d80). Every turn FUN_00439480: arrival on
#         an even turn within 0x70 on both axes -> 0x35.
#   0x35  entry (0x51b5d4..0x51b65b): the WORK pose (FUN_004d50d0) and a face
#         to the prison (FUN_00586074(dx, -dy)). Every turn: the shake
#         FUN_00407810(b, 6), the attacked mark FUN_0040bae0, FUN_00409140
#         unless a Ghost Army copy — which refuses a STONE building, so no damage
#         ever lands — and a spy unmasks (0x51b689). It ends only with the target.
#   Ours: the walk to the ring point is Main's cell walker to its cell, then a
#   positional step (departure 1, as for the door).

const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const TowerOccupant = preload("res://sim/TowerOccupant.gd")
const Buildings = preload("res://sim/Buildings.gd")
const Spy = preload("res://sim/Spy.gd")

const CMD_ATTACK := 0x15          # the scan's own command (FUN_0051e5e0)
const CMD_ATTACK_PLACE := 0x13    # the click (pointer action 0x13)

const A8_APPROACH := 0            # ours: sub-state 0's walk to the command place
const A8_DOOR := 0x1e             # (-(subtype == 0x13) & 0x16) + 0x1e, 0x51b10f
const A8_FRONT := 0x1f
const A8_PULL := 0x25
const A8_SPOT := 0x17
const A8_STRIKE := 0x2e
const A8_RING := 0x34             # the prison: walk to the ring round it
const A8_CAGE := 0x35             # the prison: shake it, for nothing
# FUN_0040ba20 (popTB inner 0x436da0), "is P attacking b": P[+0xa8] must be
# one of these (building-info-popup.md 7.5, prison.md 3). 0x34, the walk to the
# prison's ring, is not one; 0x35, the hammering at it, is.
const A8_ATTACKING := [A8_SPOT, A8_FRONT, A8_PULL, A8_STRIKE, A8_CAGE]
const PRISON_SUBTYPE := 0x13
const RING_OUT := 0x20            # FUN_004e6a70(&pt, ang, 0x20) at 0x51b509
const RING_ARRIVE := 0x70         # FUN_00439480: `< 0x70` on both axes

const WALK_TURNS := 0x40          # `+0x70 = 0x40` at the 0x1e and 0x1f entries
const PULL_TURNS := 0x10          # `mov word [esi+0x70], 0x10` at 0x51b2ed
const STRIKE_TURNS_MIN := 8       # `(rand & 0xf) + 8` at 0x51b3db
const STRIKE_TURNS_MASK := 0xf
const DOOR_BOX := 0x70            # FUN_00438f20(p, 0x38): `< 0x38 + 0x38`
const ARRIVE_BOX := 0x6f          # FUN_00439030 / FUN_00439480: `> 0x6f` fails
const REPICK_MASK := 3            # `test byte [esi+0x2e], 3` at 0x51a801
const SOUND_STRIKE := 1           # FUN_0048a050(p, 1, 0x10) at the 0x2e entry
# FUN_004d50d0's *_WORK pose (row 6 of 0x5a6d50) is `fanim = "work"` below;
# Main's action table maps "work" to row 6.

# WEAK back-reference # sim/Combat.gd — people, buildings, the duel: the owner holds this object, so a strong
# ref here is a cycle RefCounted never frees (2026-11-18 leak hunt). A
# non-Object (a test's stand-in) is held strongly.
var _combat_w: WeakRef = null
var _combat_s = null
var combat:
	get: return _combat_w.get_ref() if _combat_w != null else _combat_s
	set(v):
		if v is Object:
			_combat_w = weakref(v)
			_combat_s = null
		else:
			_combat_w = null
			_combat_s = v


func _init(combat_ = null) -> void:
	combat = combat_


# Begin an attack on building `bid`. `cmd` is 0x15 (the scan) or 0x13 (a click).
func start(p: Dictionary, bid: int, cmd := CMD_ATTACK) -> void:
	p["batk"] = {"id": bid, "cmd": cmd, "enter": true, "timer": 0,
		"a8": A8_DOOR if cmd == CMD_ATTACK else A8_APPROACH, "paused": false}
	# A clicked attack on a PRISON remembers its SHAPES cells: when it falls,
	# FUN_0040c3a0 (dismantle.md) sends its 0x13 attackers on them to cheer.
	var bs = combat.buildings if combat != null else null
	var b = bs.get_building(bid) if bs != null else null
	if cmd == CMD_ATTACK_PLACE and b != null and int(b.get("subtype", 0)) == PRISON_SUBTYPE \
			and bs.has_method("shape_cells_abs"):
		p["batk"]["prison_cells"] = bs.shape_cells_abs(b)
	p["attack"] = null
	combat.events.append({"kind": "batk_start", "person": p, "building": bid,
		"cmd": cmd})


func stop(p: Dictionary, why := "") -> void:
	if not p.has("batk"):
		return
	var bid := int(p["batk"]["id"])
	p.erase("batk")
	p.erase("batk_pos")
	p.erase("batk_dest")
	for k in ["fwalk", "fspeed", "fdest", "fsteer"]:
		p.erase(k)
	combat.drop_fight_pass_ctx(p)
	p["fanim"] = ""
	combat.events.append({"kind": "batk_done", "person": p, "building": bid,
		"why": why})


func turn() -> void:
	if combat == null or combat.people == null:
		return
	for p in combat.people.list.duplicate():
		if p.has("batk"):
			_turn(p)


# The target test at the head of FUN_0051a2a0's switch (0x51b0e7..): the thing
# at +0x89 must still be a building (`+0x2a == 2`) of another tribe.
func _target(p: Dictionary) -> Variant:
	var bs = combat.buildings
	if bs == null:
		return null
	var b = bs.get_building(int(p["batk"]["id"]))
	if b == null:
		return null
	var o := int(b.get("owner", -1))
	if o < 0 or o > 3 or o == int(p["owner"]):
		return null
	return b


func _turn(p: Dictionary) -> void:
	var t: Dictionary = p["batk"]
	if bool(p.get("dead", false)) or int(p.get("health", 1)) <= 0:
		p.erase("batk")
		p.erase("batk_pos")
		return
	var b = _target(p)
	if b == null:
		stop(p, "gone")
		# (FUN_0040c3a0, the prison's own teardown, is prison_teardown below,
		# run by Main as the building goes; this is the target vanishing any
		# other way, or an attacker the teardown did not find on its cells.)
		return
	# A fight has him: the command waits under it (the duel and the melee own
	# +0x2d while they last), and starts again at sub-state 0 afterwards.
	if int(p.get("fight", 0)) != 0 or p.get("attack") != null:
		t["paused"] = true
		p.erase("batk_pos")
		return
	if bool(t.get("paused", false)):
		t["paused"] = false
		t["a8"] = A8_APPROACH
		t["enter"] = true
		t.erase("walk_to")
	# 0x51b10f: a fresh case 3 on a PRISON goes to 0x34, not the door.
	if int(b.get("subtype", 0)) == PRISON_SUBTYPE \
			and (int(t["a8"]) == A8_APPROACH or int(t["a8"]) == A8_DOOR):
		_to(t, A8_RING)
	# A NEW ORDER replaces the command (the player's or a computer player's
	# command 3 clears the queue, FUN_0043b2a0): any walk we did not ask for.
	if bool(p.get("ordered", false)):
		var wt = t.get("walk_to", null)
		if bool(p.get("batk_pos", false)) or wt == null \
				or Vector2i(int(p.get("ox", -1)), int(p.get("oy", -1))) != wt:
			stop(p, "new order")
			return
	if bool(p.get("batk_pos", false)):
		combat._ensure_pos(p)
		# The mover first (0x4d32d6), on the steer point and speed the last
		# entry wrote: every positional step below is the generic mover's.
		if not aboard(p):
			# The pass-through bit the attack sets (`+0x10 &= 0xfffefff8 ;
			# |= 4` with `+0x89` = the building, 0x439050..0x439063; Main's
			# planner derives the same, _walker_pass_ctx): the step test lets
			# him onto HIS TARGET's footprint, where its door and front lie.
			p["pass_ctx"] = combat.fight_pass_ctx(p, int(t["id"]))
			combat.mover_turn(p)
	var a8 := int(t["a8"])
	var phase := int(p.get("phase", 0))
	# 0x51a801: one turn in four, a 0x15 attacker re-picks over his OWN cell;
	# a 0x13 one is scanned the same way (engage mode 2) unless he is
	# hammering (FUN_004d44e0 refuses `+0xa8 == 0x2e`).
	if (phase & REPICK_MASK) == 0 and not (int(t["cmd"]) == CMD_ATTACK_PLACE
			and a8 == A8_STRIKE):
		var q = combat.search(p, 0)
		# A melee on his cell is a hit too (the search's melee arm); the
		# re-pick's J candidate means JOIN it, through the man at its centre.
		if q != null and q is Dictionary and String(q.get("kind", "")) == "melee":
			q = combat._melee_person(q)
		if q != null and q is Dictionary:
			p["attack"] = q
			t["paused"] = true
			p.erase("batk_pos")
			combat.events.append({"kind": "attack", "person": p, "target": q})
			return
	var id := int(b["id"])
	var bs = combat.buildings
	if a8 == A8_RING or a8 == A8_CAGE:
		_prison_turn(p, t, b, a8, phase)
		return
	match a8:
		A8_APPROACH:
			var dc: Vector2i = bs.door_cell(b)
			if dc.x < 0:
				stop(p, "no door")
				return
			if _cheb(p, dc) <= 1:
				_to(t, A8_DOOR)
			elif bool(t["enter"]) or not bool(p.get("ordered", false)):
				t["enter"] = false
				t["walk_to"] = dc
				combat.events.append({"kind": "walk", "person": p,
					"gx": dc.x, "gy": dc.y})
		A8_DOOR:
			var door := _point(b, "door_grid")
			if bool(t["enter"]):
				t["enter"] = false
				t["timer"] = WALK_TURNS
				p["fanim"] = "run"
				# FUN_00438f20's entry (0x438f38..0x438feb): the walk at the
				# door point, a direct face to it, FUN_004d4f40's speed roll.
				if bool(p.get("batk_pos", false)):
					combat.face_point(p, door.x, door.y)
				combat.walk_roll(p)
				t["steer"] = true
			t["timer"] = int(t["timer"]) - 1
			if int(t["timer"]) < 0:
				stop(p, "door timeout")
				return
			var dc := Vector2i((door.x >> 9) & 127, (door.y >> 9) & 127)
			if not bool(p.get("batk_pos", false)):
				# Departure 1: the routed walk is Main's, by cells; the last
				# cell is a direct positional step (the door of a facing-2/3
				# building lies ON the footprint's edge row, which the cell
				# walker will not enter).
				if _cheb(p, dc) > 1:
					if not bool(p.get("ordered", false)):
						t["walk_to"] = dc
						combat.events.append({"kind": "walk", "person": p,
							"gx": dc.x, "gy": dc.y})
					return
				_go_positional(p)
			if bool(t.get("steer", false)):
				t.erase("steer")
				_steer(p, door.x, door.y)
			_step(p, door.x, door.y)
			if (phase & 1) == 0 and _within(p, door, DOOR_BOX - 1):     # `< 0x70`
				_to(t, A8_FRONT)
		A8_FRONT:
			var front := _point(b, "front_grid")
			var entry := bool(t["enter"])
			if entry:
				t["enter"] = false
				t["timer"] = WALK_TURNS
				p["fanim"] = "run"
				_go_positional(p)
			bs.mark_attacked(id)
			t["timer"] = int(t["timer"]) - 1
			if int(t["timer"]) < 0:
				stop(p, "front timeout")
				return
			if entry:
				# FUN_00439030's entry: the steer, the direct face, the roll.
				_steer(p, front.x, front.y)
				combat.face_point(p, front.x, front.y)
				combat.walk_roll(p)
			_step(p, front.x, front.y)
			if (phase & 1) == 0 and _within(p, front, ARRIVE_BOX):
				if _inside_count(b, p) == 0:
					_to(t, A8_SPOT)                  # local_71
				elif int(b.get("state", 0)) == Buildings.STATE_UNDER_CONSTRUCTION:
					stop(p, "site defended")         # +0x2c == 1, 0x51b2b6
				else:
					_to(t, A8_PULL)
		A8_PULL:
			if bool(t["enter"]):
				t["enter"] = false
				t["timer"] = PULL_TURNS
				p["fanim"] = "work"                  # FUN_004d50d0
				combat.stand_still(p)
			bs.shake(id)
			bs.mark_attacked(id)
			if int(t["timer"]) < 1:
				if _inside_count(b, p) == 0:
					_to(t, A8_SPOT)                  # local_71, 0x51b368
				elif bool(b.get("eject_ready", false)):
					var q = bs.pull_first(id)
					if q == null:
						stop(p, "empty slot")        # 0x51b35e
						return
					_pull_out(p, q, b)
			else:
				t["timer"] = int(t["timer"]) - 1
		A8_SPOT:
			if bool(t["enter"]):
				t["enter"] = false
				var front := _point(b, "front_grid")
				var ang := int(combat.people.rand()) & 0x7ff
				var dest := front
				if int(p["subtype"]) != Person.M_PERSON_MEDICINE_MAN:
					var off: Vector2i = combat.offset(ang,
						bs.types.strike_offset(int(b["subtype"])) if bs.types != null else 0)
					dest = Vector2i((front.x + off.x) & 0xffff, (front.y + off.y) & 0xffff)
				p["batk_dest"] = dest
				p["fanim"] = "run"
				_go_positional(p)
				# 0x51b1c3..0x51b1ef: FUN_004e9dd0 at the spot, facing = the
				# drawn angle; then FUN_00439480's entry rolls the speed.
				_steer(p, dest.x, dest.y)
				p["facing"] = ang
				combat.walk_roll(p)
			bs.mark_attacked(id)
			var d: Vector2i = p.get("batk_dest", _point(b, "front_grid"))
			_step(p, d.x, d.y)
			if (phase & 1) == 0 and _within(p, d, ARRIVE_BOX):
				_to(t, A8_STRIKE)
		A8_STRIKE:
			if bool(t["enter"]):
				t["enter"] = false
				p["fanim"] = "work"
				combat.stand_still(p)                # FUN_004d50d0 (0x51b38e)
				combat.events.append({"kind": "sound", "person": p,
					"event": SOUND_STRIKE, "flags": 0x10})
				t["timer"] = (int(combat.people.rand()) & STRIKE_TURNS_MASK) \
					+ STRIKE_TURNS_MIN
			bs.shake(id)
			bs.mark_attacked(id)
			if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) == 0:
				# Hitting a building drops a spy's disguise (0x51b689).
				if int(p.get("subtype", 0)) == Spy.SPY:
					Spy.unmask(p)
				var hit: int = bs.strike(id, p)
				if hit > 0:
					combat.events.append({"kind": "batk_strike", "person": p,
						"building": id, "damage": hit})
			t["timer"] = int(t["timer"]) - 1
			if int(t["timer"]) < 1:
				_to(t, A8_SPOT)


# 0x34's point (0x51b438..0x51b54a): from the prison's cell centre, out by
# `r` at `ang`, then on 0x20 at a time while the cell holds a building.
# `occupied(cx, cy)` is the cell's building-id test.
static func ring_point(bx: int, by: int, ang: int, r: int, occupied: Callable) -> Vector2i:
	const C = preload("res://sim/Combat.gd")
	var pt := Vector2i((bx & 0xfe00) + 0x100, (by & 0xfe00) + 0x100)
	var o: Vector2i = C.offset(ang, r)
	pt = Vector2i((pt.x + o.x) & 0xffff, (pt.y + o.y) & 0xffff)
	var guard := 0
	while bool(occupied.call((pt.x >> 9) & 127, (pt.y >> 9) & 127)) and guard < 64:
		var o2: Vector2i = C.offset(ang, RING_OUT)
		pt = Vector2i((pt.x + o2.x) & 0xffff, (pt.y + o2.y) & 0xffff)
		guard += 1
	return pt


func _prison_turn(p: Dictionary, t: Dictionary, b: Dictionary, a8: int, phase: int) -> void:
	var bs = combat.buildings
	var id := int(b["id"])
	var centre := Vector2i(_cell_centre(int(b["gx"])), _cell_centre(int(b["gy"])))
	if a8 == A8_RING:
		if bool(t["enter"]):
			t["enter"] = false
			var ang := int(combat.people.rand()) & 0x7ff
			var r: int = bs.types.strike_offset(PRISON_SUBTYPE) if bs.types != null else 360
			p["batk_dest"] = ring_point(centre.x, centre.y, ang, r,
				func(cx: int, cy: int) -> bool: return bs.building_on_cell(cx, cy) >= 0)
			p["fanim"] = "run"
			combat.walk_roll(p)                  # FUN_00439480's entry
			t["steer"] = true
		var d: Vector2i = p["batk_dest"]
		var dc := Vector2i((d.x >> 9) & 127, (d.y >> 9) & 127)
		if not bool(p.get("batk_pos", false)):
			if _cheb(p, dc) > 1:
				if not bool(p.get("ordered", false)) or t.get("walk_to") != dc:
					t["walk_to"] = dc
					combat.events.append({"kind": "walk", "person": p,
						"gx": dc.x, "gy": dc.y})
				return
			_go_positional(p)
		if bool(t.get("steer", false)):
			t.erase("steer")
			_steer(p, d.x, d.y)
		_step(p, d.x, d.y)
		if (phase & 1) == 0 and _within(p, d, RING_ARRIVE - 1):
			_to(t, A8_CAGE)
		return
	# A8_CAGE
	if bool(t["enter"]):
		t["enter"] = false
		p["fanim"] = "work"                      # FUN_004d50d0
		combat.stand_still(p)
		var me := Vector2i(int(p.get("px", centre.x)), int(p.get("py", centre.y)))
		p["facing"] = combat.bearing(combat.wrap_d(me.x, centre.x), combat.wrap_d(me.y, centre.y))
	bs.shake(id, 6)
	bs.mark_attacked(id)
	if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) == 0:
		bs.strike(id, p)                         # stone: FUN_00409140 refuses
	if int(p.get("subtype", 0)) == Spy.SPY:
		Spy.unmask(p)                            # 0x51b689


func _to(t: Dictionary, a8: int) -> void:
	t["a8"] = a8
	t["enter"] = true


# FUN_0051e300(attacker, b) for an operating building is just `b[+0xa6]`. For a
# building still under construction (`+0x2c == 1`) it asks instead whether any
# person not of the attacker's tribe stands on the plan's cells.
func _inside_count(b: Dictionary, p: Dictionary) -> int:
	var bs = combat.buildings
	if int(b.get("state", 0)) != Buildings.STATE_UNDER_CONSTRUCTION:
		return int(b.get("occupants", 0))
	var n := 0
	for c in b.get("cells", []):
		for q in combat.people.at_cell(int(c.x), int(c.y)):
			if int(q.get("owner", -1)) >= 0 and int(q["owner"]) != int(p["owner"]):
				n += 1
	return n


# The building attack's pull (0x51b337..0x51b359): FUN_00407490(b, 0) has
# already emptied the first slot (Buildings.pull_first); the occupant is put
# back on the map WHERE HE IS (FUN_004d80e0 mode 1: `FUN_004ee470(P, &P.pos)`,
# z to the ground, velocity zeroed) — the tower's man at his marker, a hut's
# lodger where he stood when he went in. DECODED (guard-tower.md 8): mode 0
# writes no position for anything but a tower, and the FROZEN bit 0x4000 keeps
# the mover off him while inside, so his position is the entry's — for command
# 8, sub-state 5's point within 0x70 of the FRONT point (0x434d02). Ours keeps
# it as `in_pt` (Buildings.enter, the same rule as Buildings.out_point); a
# record with no `in_pt` uses its own position, which is the engine's rule
# outright — no engine lodger lacks one, since only FUN_00407150 (0x407211)
# raises +0xa6 and both its callers are command walks. His re-think bit is cleared, and
# FUN_0051e150(attacker, occupant, 1) starts the door fight.
func _pull_out(p: Dictionary, q: Dictionary, b: Dictionary) -> void:
	var on_tower := q.has("tower")
	if on_tower:
		var x := int(q.get("px", _cell_centre(int(q["gx"]))))
		var y := int(q.get("py", _cell_centre(int(q["gy"]))))
		TowerOccupant.vacate(q, combat.people)
		q["px"] = x
		q["py"] = y
	else:
		var f: Vector2i = q["in_pt"] if q.get("in_pt") is Vector2i \
			else (Vector2i(int(q["px"]), int(q["py"])) if q.has("px") and q.has("py")
				else _point(b, "front_grid"))
		q["px"] = f.x
		q["py"] = f.y
		q["state"] = Person.idle_state(int(q.get("subtype", 0)))
		if combat.people != null:
			combat.people.set_state(q, Person.idle_state(int(q.get("subtype", 0))))
	if combat.people != null:
		combat.people.move_to(q, (int(q["px"]) >> 9) & 127, (int(q["py"]) >> 9) & 127)
	q["ordered"] = false
	q["attack"] = null
	combat.events.append({"kind": "pulled_out", "person": q, "attacker": p,
		"building": int(b["id"]), "tower": on_tower})
	combat.start_duel(p, q, 1, int(b["id"]))


static func _cell_centre(c: int) -> int:
	return PopWorld.wrapc(c) * 512 + 256


# A person ABOARD a vehicle (`+0x0c & 0x4000` from the boarding, our `held`)
# is frozen by the person physics (FUN_004e6d00's first test, 0x4e6d14): the
# sub-states' steers (FUN_004e9e50) write a target nobody flies him to, so he
# keeps his seat, the arrival tests never pass and 0x1e / 0x1f time out after
# their 0x40 turns. Without this a balloon's crew ordered onto a building was
# stepped off the basket every turn and re-seated by the vehicle: a man
# gliding from the basket toward the door over and over.
static func aboard(p: Dictionary) -> bool:
	return int(p.get("held", 0)) != 0


# With a mover the step is the mover's, already taken at the top of the turn;
# the bare tests (no People) step straight, the old stand-in.
func _step(p: Dictionary, x: int, y: int) -> void:
	if aboard(p):
		return
	if combat.people != null and combat.people.get("mover") != null:
		return
	combat._step_toward(p, x, y)


# FUN_004e9dd0 / FUN_004e9e50: the steer point (Combat.steer_point).
func _steer(p: Dictionary, x: int, y: int) -> void:
	if aboard(p):
		return
	combat.steer_point(p, x, y)


func _go_positional(p: Dictionary) -> void:
	if aboard(p):
		return
	if not bool(p.get("batk_pos", false)):
		combat._ensure_pos(p)
		p["batk_pos"] = true
		p["ordered"] = false
		combat.events.append({"kind": "batk_halt", "person": p})


func _point(b: Dictionary, which: String) -> Vector2i:
	var v = combat.buildings.door_point(b, which)
	if v == null:
		return Vector2i(_cell_centre(int(b["gx"])), _cell_centre(int(b["gy"])))
	var pt: Vector2 = v
	return Vector2i(int(round(pt.x * 512.0)) & 0xffff, int(round(pt.y * 512.0)) & 0xffff)


# The arrival windows of FUN_00438f20 (0x438ff4), FUN_00439030 (0x43915e) and
# FUN_00439480 (0x4394a7): signed FILE-frame words, no torus fold
# (Combat.ux / uy; docs/engine/recentre.md item 9).
func _within(p: Dictionary, at: Vector2i, box: int) -> bool:
	return combat.ux(int(p["px"]), at.x) <= box \
		and combat.uy(int(p["py"]), at.y) <= box


static func _cheb(p: Dictionary, c: Vector2i) -> int:
	return maxi(absi(PopWorld.wrap_delta(int(p["gx"]), c.x)),
		absi(PopWorld.wrap_delta(int(p["gy"]), c.y)))


# FUN_0040ba20's per-person test on our records: the building's attacked bit
# (b[+0x9c] & 0x10), and a building-attack state on `bid` in one of the
# A8_ATTACKING sub-states. (Ours keeps the attack in `batk`; the state-10 /
# command-type / sub-step-3 operands are what `batk` stands for.)
static func is_attacking(p: Dictionary, bid: int, b: Dictionary) -> bool:
	if not bool(b.get("attacked", false)) or not p.has("batk"):
		return false
	var t: Dictionary = p["batk"]
	return int(t.get("id", -1)) == bid and int(t.get("a8", 0)) in A8_ATTACKING


# FUN_0040c3a0 at the prison's teardown (dismantle.md, 0x40c3a0..0x40c4db),
# called inside FUN_00403860 as the building goes (both the dismantle and the
# destroy path): every person on its SHAPES cells executing a 0x13 on it
# (state 10, command type 0x13, target +0x89 = the prison) has the command
# ended (FUN_00436ca0); unless LOCKED (`+0x0e & 0x10` = our 0x100000) he enters
# the celebration 0x29; in every case `+0x10 &= ~0x80` (0x40c4ab), so he stays
# selectable. Returns the persons, each as a `prison_cheer` event for Main.
func prison_teardown(bid: int, cells: Array) -> Array:
	var out: Array = []
	if combat == null or combat.people == null or cells.is_empty():
		return out
	for p in combat.people.list.duplicate():
		if not p.has("batk") or bool(p.get("dead", false)):
			continue
		var t: Dictionary = p["batk"]
		if int(t.get("id", -1)) != bid or int(t.get("cmd", 0)) != CMD_ATTACK_PLACE:
			continue
		if not (Vector2i(int(p["gx"]), int(p["gy"])) in cells):
			continue
		stop(p, "gone")
		out.append({"kind": "prison_cheer", "person": p,
			"celebrate": (int(p.get("flags", 0)) & 0x100000) == 0})
	return out
