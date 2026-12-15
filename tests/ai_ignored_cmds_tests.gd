extends RefCounted
#
# The script commands docs/ai-audit.md listed as NO-OP, now run (2026-10-23):
# I_HAVE_ONE_SHOT (held to the exe's 0x4c29a0 / 0x408dd0 by the avail_codes
# fixture), SET_REINCARNATION / SET_NO_BLUE_REINC and the death handler's soul
# gate, SET_BASE_MARKER / SET_BASE_RADIUS / RESET_BASE_MARKER into the brain's
# pre-step, IS_PRISON_ON_LEVEL and the tutorial queries. Through
# GameAISim.command, operand words shaped the way the VM hands them over.

const GameAISim = preload("res://sim/GameAISim.gd")
const SpellCharges = preload("res://sim/SpellCharges.gd")
const Person = preload("res://sim/Person.gd")
const Souls = preload("res://sim/Souls.gd")
const Construction = preload("res://sim/Construction.gd")
const Buildings = preload("res://sim/Buildings.gd")

const T_ON := 1022
const T_OFF := 1023


func _v(n: int) -> Dictionary:
	return {"value": n, "raw": n, "kind": "value"}


func _w(n: int) -> Dictionary:
	return {"value": 0, "raw": n, "kind": "token"}


func run(t) -> void:
	_oracle_avail(t)
	_one_shot(t)
	_reincarnation(t)
	_base_marker(t)
	_prison_and_tutorial(t)
	_vehicle_patrol(t)
	_park_selection(t)
	_collect_discovery(t)


const AIVT = preload("res://sim/AIVehicleTasks.gd")


# VEHICLE_PATROL (task 27, 0x4cf970), staged on the vehicle-AI rig: a stowed,
# parked, empty boat and three idle firewarriors; the patrol claims the boat,
# gathers them, boards them and gives the DRIVER the four marker legs.
func _vehicle_patrol(t) -> void:
	t.eq(AIVT.patrol_need(3, 5), 1, "need = ceil(3 / 5) = 1")
	t.eq(AIVT.patrol_need(5, 5), 1, "...ceil(5 / 5) = 1")
	t.eq(AIVT.patrol_need(6, 5), 2, "...ceil(6 / 5) = 2")
	t.eq(AIVT.patrol_kind(AIVT.T_BOAT_TYPE, 9), 1, "BOAT_TYPE -> kind 1")
	t.eq(AIVT.patrol_kind(AIVT.T_BALLOON_TYPE, 9), 3, "BALLOON_TYPE -> kind 3")
	t.eq(AIVT.patrol_kind(1234, 9), 9, "any other word passes the first marker through (0x4924b7)")
	var g: Dictionary = t._veh_ai_world()
	var sim = g["sim"]
	var vs = g["vehicles"]
	sim.markers = [Vector2i(70, 50), Vector2i(80, 60), Vector2i(70, 80)]
	var B: Dictionary = vs.create(1, 1, 75 * 512 + 256, 64 * 512 + 256)
	t.check(vs.available(B), "setup: the boat is parked on the east shore")
	B["flags92"] = int(B["flags92"]) | 0x200            # stowed (task 19's mark)
	var fws: Array = []
	for i in range(3):
		fws.append(g["people"].spawn(Person.M_PERSON_SUPER_WARRIOR, 1, 60, 62 + i))
	# Boarding is instant on this rig; the patrol's legs are recorded.
	sim.order_board = func(_p: int, who: Dictionary, vid: int) -> bool:
		(g["log"]["boards"] as Array).append([who, vid])
		who["ordered"] = false
		return vs.board(who, vs.get_vehicle(vid))
	var legs: Array = []
	sim.order_patrol = func(_p: int, d: Dictionary, cells: Array) -> void:
		legs.append([d, cells])
	var r: int = sim.command(1, GameAISim.CMD_VEHICLE_PATROL, "VEHICLE_PATROL",
		[_v(3), _v(0), _v(1), _v(2), _v(255), _w(AIVT.T_BOAT_TYPE)])
	var task: Dictionary = sim.tasks[1][0]
	t.eq(int(task["type"]), 27, "VEHICLE_PATROL allocates task 27 (0x4e68a5 push 0x1b), no gate")
	t.eq(int(task["people0"]), 3, "...+0x36 = the people operand")
	t.eq(task["markers"], [0, 1, 2, 255], "...the four marker bytes +0x23..+0x26")
	t.eq(int(task["kind"]), 1, "...+0x1d the kind")
	t._run_tasks(sim, 1, 3)
	t.eq(int(B.get("ai_claim", 0)), 1, "state 2: the stowed, parked, empty boat is claimed (slot 0 + 1)")
	for _i in range(30):
		if sim.tasks[1][0] == null:
			break
		t._run_tasks(sim, 1, 1)
	t.eq((g["log"]["boards"] as Array).size(), 3, "the boarding pass orders all three firewarriors aboard")
	t.eq(int(B["count"]), 3, "...and they are aboard")
	t.eq(legs.size(), 1, "state 9: one driver gets the patrol")
	if legs.size() == 1:
		t.check(is_same(legs[0][0], B["slots"][0]), "...the boat's DRIVER (seat 0)")
		t.eq(legs[0][1], [Vector2i(70, 50), Vector2i(80, 60), Vector2i(70, 80)],
			"...command 3 to each marker in order, the 0xff one skipped")
	t.check(sim.tasks[1][0] == null, "state 0xa frees the slot")
	t.eq(int(B.get("ai_claim", 0)), 0, "...and unclaims the boat")
	# Too few vehicles: state 0x12, past the jump table — the slot never frees.
	var g2: Dictionary = t._veh_ai_world()
	var s2 = g2["sim"]
	g2["vehicles"].create(1, 1, 75 * 512 + 256, 64 * 512 + 256)
	s2.command(1, GameAISim.CMD_VEHICLE_PATROL, "VEHICLE_PATROL",
		[_v(6), _v(0), _v(1), _v(2), _v(3), _w(AIVT.T_BOAT_TYPE)])
	t._run_tasks(s2, 1, 40)
	t.check(s2.tasks[1][0] != null and int(s2.tasks[1][0]["state"]) == 0x12,
		"6 people need 2 boats, 1 owned: state 0x12 (0x4cfa1e)")
	t.eq(s2.tasks_of_type(1, 27), 1, "...and the slot leaks for the rest of the level")
	# Pass 2's put-off takes the FIRST occupied seat (0x4659d0(V, 0)), even when
	# that is the firewarrior it just kept.
	var g3: Dictionary = t._veh_ai_world()
	var s3 = g3["sim"]
	var v3 = g3["vehicles"]
	var C: Dictionary = v3.create(1, 1, 75 * 512 + 256, 64 * 512 + 256)
	C["flags92"] = int(C["flags92"]) | 0x200
	var fw: Dictionary = g3["people"].spawn(Person.M_PERSON_SUPER_WARRIOR, 1, 74, 64)
	var br: Dictionary = g3["people"].spawn(Person.M_PERSON_BRAVE, 1, 74, 64)
	v3.board(fw, C)
	v3.board(br, C)
	fw["ordered"] = false
	br["ordered"] = false
	C["flags92"] = int(C["flags92"]) | 0x200            # boarding cleared it
	var off: Array = []
	s3.order_disembark = func(_p: int, who: Dictionary, _c: Vector2i) -> void:
		off.append(who)
		v3.unload(C, who, Vector2i(int(C["x"]), int(C["y"])))
	s3.command(1, GameAISim.CMD_VEHICLE_PATROL, "VEHICLE_PATROL",
		[_v(1), _v(0), _v(1), _v(2), _v(3), _w(AIVT.T_BOAT_TYPE)])
	t._run_tasks(s3, 1, 2)
	t.eq(off.size(), 1, "pass 2: one put-off ends the keep loop")
	if off.size() == 1:
		t.check(is_same(off[0], fw), "...and it is the first seat: the kept FIREWARRIOR, not the brave (quirk)")
	t.check(fw in (s3.tasks[1][0]["party"] as Array) if s3.tasks[1][0] != null else false,
		"...who stays claimed")


# FUN_004c29a0 / FUN_00408dd0 against the exe's own execution.
func _oracle_avail(t) -> void:
	var doc: Dictionary = t._oracle("avail_codes")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var got := 0
		if String(k[0]) == "spell":
			got = GameAISim.avail_code_spell(int(k[3]) != 0, int(k[4]) & 15,
				int(k[5]) != 0, int(k[6]) != 0, int(k[7]))
		else:
			got = GameAISim.avail_code_building(int(k[3]))
		if got != int(k[8]):
			bad.append([str(k.slice(0, 8)), int(k[8]), got])
	t._oracle_verdict("avail_codes", doc, bad)


func _one_shot(t) -> void:
	var g: Dictionary = t._people_sim(1)
	var sim = g["sim"]
	var sc := SpellCharges.new()
	sim.charges_mod = sc
	var q := func(kind: int, id: int) -> int:
		return int(sim.command(1, GameAISim.CMD_I_HAVE_ONE_SHOT, "I_HAVE_ONE_SHOT",
			[_w(kind), _v(id), {"value": 14, "raw": 14, "kind": "user"}]))
	const TORNADO := 8
	t.eq(q.call(GameAISim.T_SPELL_TYPE, TORNADO), 0, "I_HAVE_ONE_SHOT: no charge, not owned -> 0")
	sim.script_spell_mask[1] = 1 << TORNADO
	t.eq(sim._spell_avail(1, TORNADO), 1, "...owned with no charge is code 1")
	t.eq(q.call(GameAISim.T_SPELL_TYPE, TORNADO), 0, "...and code 1 is NOT a one-shot")
	sim.command(1, 1115, "GIVE_ONE_SHOT", [_v(TORNADO), _v(1118 + 1)])
	t.eq(sim._spell_avail(1, TORNADO), 3, "GIVE_ONE_SHOT: the charge makes it code 3")
	t.eq(q.call(GameAISim.T_SPELL_TYPE, TORNADO), 1, "I_HAVE_ONE_SHOT SPELL_TYPE: a charge in hand -> 1")
	t.eq(q.call(GameAISim.T_SPELL_TYPE, 9), 0, "...another spell's is still 0")
	t.eq(int(sim.num_one_off_spells([_v(1118 + 1), _v(TORNADO)])), 1,
		"GET_NUM_ONE_OFF_SPELLS reads the same nibble the grant raised")
	sc.spend(1, TORNADO)
	t.eq(q.call(GameAISim.T_SPELL_TYPE, TORNADO), 0, "...spent: back to 0")
	# A single-shot mark alone (high nibble) is not a charge.
	sc.add_single(1, TORNADO)
	t.eq(q.call(GameAISim.T_SPELL_TYPE, TORNADO), 0, "a single-shot mark without a charge is not a one-shot")
	# BUILDING_TYPE: permanent 1 (no), once 3 (yes).
	t.eq(q.call(GameAISim.T_BUILDING_TYPE, 17), 0, "BUILDING_TYPE: the Guard Post is permanent (code 1) -> 0")
	sc.once_buildings[1] = 1 << 5
	t.eq(q.call(GameAISim.T_BUILDING_TYPE, 5), 1, "...a ONCE building (code 3) -> 1")
	t.eq(q.call(1234, TORNADO), 0, "any other kind word answers 0")
	t.check(not sim.unhandled_cmds.has(GameAISim.CMD_I_HAVE_ONE_SHOT),
		"I_HAVE_ONE_SHOT no longer reaches the default arm")


func _reincarnation(t) -> void:
	var g: Dictionary = t._people_sim(2)
	var sim = g["sim"]
	var gone: Array = []
	sim.dismantle_site = func(tribe: int) -> void: gone.append(tribe)
	t.check(not sim.reincarnation_off(2), "reincarnation starts ON (0x42b46b clears the bit)")
	sim.command(2, GameAISim.CMD_SET_REINCARNATION, "SET_REINCARNATION", [_w(T_OFF)])
	t.check(sim.reincarnation_off(2), "SET_REINCARNATION OFF sets player+0x93d & 0x10000")
	t.eq(gone, [2], "...and dismantles THAT player's site (FUN_0044ff80(site, -1, 0))")
	t.check(not sim.reincarnation_off(0), "...nobody else's")
	sim.command(2, GameAISim.CMD_SET_REINCARNATION, "SET_REINCARNATION", [_w(T_ON)])
	t.check(not sim.reincarnation_off(2), "SET_REINCARNATION ON clears it")
	t.eq(gone.size(), 1, "...and does not touch the site")
	sim.command(2, GameAISim.CMD_SET_REINCARNATION, "SET_REINCARNATION", [_w(1234)])
	t.check(not sim.reincarnation_off(2) and gone.size() == 1, "any other word does nothing")
	sim.command(2, GameAISim.CMD_SET_NO_BLUE_REINC, "SET_NO_BLUE_REINC", [])
	t.check(sim.reincarnation_off(0) and not sim.reincarnation_off(2),
		"SET_NO_BLUE_REINC switches PLAYER 0's off, whoever runs it")
	t.eq(gone, [2, 0], "...and dismantles player 0's site")
	# The death handler's gate (0x4d5d31).
	t.check(not Souls.death_leaves_soul(Person.M_PERSON_MEDICINE_MAN, true),
		"a shaman whose reincarnation is off leaves no soul")
	t.check(Souls.death_leaves_soul(Person.M_PERSON_MEDICINE_MAN, false), "...on: she does")
	t.check(Souls.death_leaves_soul(Person.M_PERSON_BRAVE, true),
		"...and the bit never stops a follower's soul")


func _base_marker(t) -> void:
	var g: Dictionary = t._people_sim(1)
	var sim = g["sim"]
	sim.markers = [Vector2i(3, 4), Vector2i(10, 20), Vector2i(40, 50)]
	sim.set_state(1, GameAISim.TASK_TYPE_DEFEND_BASE, true)
	sim.command(1, GameAISim.CMD_SET_BASE_MARKER, "SET_BASE_MARKER", [_v(2)])
	sim.command(1, GameAISim.CMD_SET_BASE_RADIUS, "SET_BASE_RADIUS", [_v(9)])
	t.check(sim._brain_defend_base(1, 0), "the pre-step allocates DEFEND_BASE")
	var task: Dictionary = sim.tasks[1][0]
	t.eq(int(task["pos"]), GameAISim.gather_pos_word(Vector2i(40, 50)),
		"SET_BASE_MARKER: the task's position is marker 2's word (+0x5b7)")
	t.eq(int(task["radius"]), 9, "SET_BASE_RADIUS: ...and its radius +0x5b8")
	sim.command(1, GameAISim.CMD_RESET_BASE_MARKER, "RESET_BASE_MARKER", [])
	sim.tasks[1][0] = null
	t.check(sim._brain_defend_base(1, 0), "...again after RESET_BASE_MARKER")
	t.eq(int(sim.tasks[1][0]["radius"]), 7, "RESET_BASE_MARKER: back to the base and radius 7")


func _prison_and_tutorial(t) -> void:
	var g: Dictionary = t._people_sim(1)
	var sim = g["sim"]
	var bl = g["buildings"]
	var ppl = g["people"]
	var ask := func(tok: int) -> int:
		return int(sim.command(1, tok, "Q", [{"value": 3, "raw": 3, "kind": "user"}]))
	t.eq(ask.call(GameAISim.CMD_IS_PRISON_ON_LEVEL), 0, "IS_PRISON_ON_LEVEL: no prison -> 0")
	bl.register(7, "obj117", 20, 20, 0, Buildings.PRISON, 0)
	t.eq(ask.call(GameAISim.CMD_IS_PRISON_ON_LEVEL), 1, "...a prison on the level -> 1")
	# The overview and the selection, through Main's hooks.
	t.eq(ask.call(GameAISim.CMD_IS_PLAYER_IN_WORLD_VIEW), 0, "IS_PLAYER_IN_WORLD_VIEW: no hook -> 0")
	sim.in_world_view = func() -> bool: return true
	t.eq(ask.call(GameAISim.CMD_IS_PLAYER_IN_WORLD_VIEW), 1, "...the zoomed-out view -> 1")
	var cleared := [0]
	sim.deselect_blue = func() -> void: cleared[0] += 1
	sim.command(1, GameAISim.CMD_DESELECT_ALL_BLUE_PEOPLE, "DESELECT_ALL_BLUE_PEOPLE", [])
	t.eq(cleared[0], 1, "DESELECT_ALL_BLUE_PEOPLE clears the human's selection")
	# Plans: player 0's with no shell count, a shell or another owner does not.
	var con := Construction.new()
	sim.construction = con
	var a: int = con.place(1, 30, 30, 0, 0)
	con.place(1, 34, 30, 0, 2)
	var b: int = con.place(1, 38, 30, 0, 0)
	con.plans[b]["building"] = 99
	t.eq(ask.call(GameAISim.CMD_COUNT_BLUE_SHAPES), 1, "COUNT_BLUE_SHAPES: blue's plans with no shell (+0x92 == 0)")
	# In houses: a hut (typerec +0x48 & 0x20) counts, a drum tower does not.
	bl.register(8, "obj117", 50, 50, 0, 1, 0)
	bl.register(9, "obj117", 60, 60, 0, 4, 0)
	var in_hut: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	in_hut["flags"] = int(in_hut.get("flags", 0)) | Buildings.FLAG_IN_BUILDING
	var in_dt: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 60, 60)
	in_dt["flags"] = int(in_dt.get("flags", 0)) | Buildings.FLAG_IN_BUILDING
	ppl.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)               # standing outside
	var red: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 2, 50, 50)
	red["flags"] = int(red.get("flags", 0)) | Buildings.FLAG_IN_BUILDING
	t.eq(ask.call(GameAISim.CMD_COUNT_BLUE_IN_HOUSES), 1,
		"COUNT_BLUE_IN_HOUSES: blue inside a hut; not a drum tower, not outside, not red")
	# On a building order: a crew member of a live plan.
	in_hut["plan"] = a
	t.eq(ask.call(GameAISim.CMD_COUNT_BLUE_WITH_BUILD_COMMAND), 1,
		"COUNT_BLUE_WITH_BUILD_COMMAND: blue on a live plan's crew")
	for tok in [GameAISim.CMD_IS_PRISON_ON_LEVEL, GameAISim.CMD_COUNT_BLUE_SHAPES,
			GameAISim.CMD_COUNT_BLUE_IN_HOUSES, GameAISim.CMD_COUNT_BLUE_WITH_BUILD_COMMAND,
			GameAISim.CMD_IS_PLAYER_IN_WORLD_VIEW, GameAISim.CMD_DESELECT_ALL_BLUE_PEOPLE]:
		t.check(not sim.unhandled_cmds.has(tok), "token %d no longer reaches the default arm" % tok)


# Person state 0xe as a flag (ai_vehicles.md 3.5): the ring dispatch reaches
# every parked person of the player, whichever task parked him. The boat
# attack's state 4 un-parks its own party and drops the lock (0x4f6840), so its
# state-6 muster reaches only what another task holds parked, and un-parks it.
func _park_selection(t) -> void:
	var g: Dictionary = t._veh_ai_world()
	var sim = g["sim"]
	var a: Dictionary = g["people"].spawn(Person.M_PERSON_BRAVE, 1, 60, 62)
	var b: Dictionary = g["people"].spawn(Person.M_PERSON_WARRIOR, 1, 60, 63)
	var locked: Dictionary = g["people"].spawn(Person.M_PERSON_BRAVE, 1, 60, 64)
	locked["flags"] = int(locked.get("flags", 0)) | Person.FLAG_LOCKED
	sim.park_person(a)
	sim.park_person(locked)
	t.check(bool(a.get(GameAISim.AI_PARK, false)), "park: state 0xe sets the selection bit (0x4d2b78)")
	t.check(not locked.has(GameAISim.AI_PARK), "...but never a +0xe & 0x10 person (every park site skips him)")
	t.eq(sim.parked_selection(1).size(), 1, "0x4359b0(-1): every parked person of the player")
	t.eq(sim.parked_selection(1, 3, 3, 3).size(), 0, "...filtered by subtype (0x435ab1)")
	# A boat attack in state 6 with its own party standing (un-parked in 4).
	sim.allocate_task_at(1, 2, GameAISim.TASK_TYPE_ATTACK,
		{"state": 6, "party": [b], "by_vehicle": 1, "vkind": 1})
	var task: Dictionary = sim.tasks[1][2]
	AIVT.tick_vehicle_attack(sim, 1, 2, task)
	var moves: Array = g["log"]["moves"]
	t.eq(moves.size(), 1, "boat state 6: the muster is dispatched once")
	if moves.size() == 1:
		t.eq(int(moves[0][1]), 1, "...to the ONE parked person, another task's, not its own party")
	t.check(not a.has(GameAISim.AI_PARK), "...and 0x418ce0 un-parks him")
	moves.clear()
	task["state"] = 6
	AIVT.tick_vehicle_attack(sim, 1, 2, task)
	t.eq(moves.size(), 0, "nobody parked: the boat muster orders no one (its party is not the selection)")
	# 0x4f6840 un-parks only when it gets the lock.
	sim.park_person(a)
	sim.attention[1] = 5
	sim.lock_unpark(1, 2, task)
	t.check(a.has(GameAISim.AI_PARK), "0x4f6840 with another slot holding the lock does nothing")
	sim.attention.erase(1)
	sim.lock_unpark(1, 2, task)
	t.check(not a.has(GameAISim.AI_PARK), "...and with the lock free it un-parks everyone")
	t.check(not sim.attention.has(1), "...and lets the lock go")


# Command 0x1d and the Discovery's claim test (decodes/worship.md 2.3, 4.2, 6),
# on levl2101's free-standing Discovery (slot 18, no trigger names it): it is a
# LIVE thing from load, unclaimed; a person sent with 0x1d stands on its cell and
# the claim test (every fourth think) gives it to his tribe — 82 turns, then
# the grant. Before, nothing could ever claim it.
func _collect_discovery(t) -> void:
	const Worship := preload("res://sim/Worship.gd")
	const People := preload("res://sim/People.gd")
	const LevelObjects := preload("res://sim/LevelObjects.gd")
	var objs: Array = LevelObjects.parse("res://gamedata/levl2101.dat")
	if objs.is_empty():
		t.skipped += 1
		return
	var w = Worship.new()
	w.world = t._spell_flat_world(75)
	w.people = People.new()
	w.charges = SpellCharges.new(null)
	w.setup(objs)
	var live: Array = []
	for d in w.discoveries:
		live.append(d)
	t.eq(live.size(), 1, "levl2101: one LIVE Discovery at load (the untemplated 6/2)")
	if live.size() != 1:
		return
	var d: Dictionary = live[0]
	t.eq(int(d["countdown"]), 0, "...unclaimed: no auto-grant outside a trigger's clone")
	var cell: Vector2i = d["cell"]
	t.eq(w.discovery_at(cell), int(d["id"]), "the 0x1d target: a live unclaimed Discovery on its cell")
	t.eq(w.discovery_at(cell, func(_c: Vector2i) -> bool: return true), -1,
		"...refused on a cell with a building (FUN_004fb180)")
	var wild: Dictionary = w.people.spawn(Person.M_PERSON_WILD, 1, cell.x, cell.y)
	t.check(not w.order_collect(wild, int(d["id"])), "person mask 0xfc: a wild man cannot be sent")
	var p: Dictionary = w.people.spawn(Person.M_PERSON_BRAVE, 1, cell.x, cell.y)
	t.check(w.order_collect(p, int(d["id"])), "a brave takes command 0x1d")
	var claimed := -1
	var granted := -1
	for i in range(1, 200):
		for e in w.turn():
			match String(e["kind"]):
				"discovery_claimed":
					claimed = i
				"granted":
					granted = i
		if granted > 0:
			break
	t.check(claimed > 0 and claimed <= 4, "claimed within four thinks (the D[+0x2e] & 3 gate): turn %d" % claimed)
	t.eq(int(d["tribe"]), 1, "...for the person's tribe")
	t.eq(granted - claimed, 82, "the grant lands 82 turns after the claim")
	t.check(not w.is_collecting(p), "the claim ends the command (D[+0x7a] != 0 releases everyone sent)")
