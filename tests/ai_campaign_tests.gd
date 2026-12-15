extends RefCounted
#
# Decode campaign, batch "ai" (docs/inferred-audit.md rows A2, A3, ...).
#
# A3: every executor that calls the attention lock `0x004f5c80` /
# `0x004f63a0` in D3DPopTB.exe waits on it at the engine's own state, and drops
# it where the engine does (the 29 + 4 call sites mapped through the task
# dispatch table 0x00462568; the state numbers are each executor's own jump
# table). Before, HOUSE, FETCH_WOOD, GET_WILDS, TRAIN, GUARD, DEFEND,
# PREACH_AT_MARKER, SEND_ALL and DEFEND_SHAMEN passed straight through.
#
# A2: GET_WILDS state 8 (`0x004c75b4`) — the clock gains the busy-slot count,
# the moving shaman casts on five wild men round HER, and the range is her
# altitude-scaled `0x004c2e00` squared against the squared cell distance.

const GameAISim = preload("res://sim/GameAISim.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Buildings = preload("res://sim/Buildings.gd")
const World = preload("res://sim/World.gd")

const P := 1          # the computer player under test
const OTHER := 9      # a slot number standing for "some other task holds it"


func run(t) -> void:
	_lock_house(t)
	_lock_fetch_wood(t)
	_lock_train(t)
	_lock_guard(t)
	_lock_preach(t)
	_lock_defend(t)
	_lock_send_all(t)
	_lock_defend_shamen(t)
	_lock_get_wilds(t)
	_wilds_state8(t)
	_vehicle_walk_order(t)


func _world() -> Dictionary:
	var w = World.new()
	for y in range(20, 70):
		for x in range(20, 70):
			w.set_alt(x, y, 400)
	var ppl = People.new()
	var bld = Buildings.new()
	var sim = GameAISim.new()
	sim.people = ppl
	sim.buildings = bld
	sim.world = w
	return {"sim": sim, "people": ppl, "buildings": bld, "world": w}


# Step `fn` once with the lock held by another slot, then once with it free.
# Returns [state while refused, state once granted, holder once granted].
func _gate(sim, fn: Callable, slot: int) -> Array:
	sim.attention[P] = OTHER
	fn.call()
	var refused := int(sim.tasks[P][slot]["state"]) if sim.tasks[P][slot] != null else -1
	sim.attention.erase(P)
	fn.call()
	var granted := int(sim.tasks[P][slot]["state"]) if sim.tasks[P][slot] != null else -1
	return [refused, granted, int(sim.attention.get(P, -1))]


func _lock_house(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var man: Dictionary = g["people"].spawn(Person.M_PERSON_BRAVE, P, 40, 40)
	sim.allocate_task_at(P, 2, GameAISim.TASK_TYPE_HOUSE, {"state": 4, "person": man, "home": 999})
	var tk: Dictionary = sim.tasks[P][2]
	var r := _gate(sim, func(): sim._tick_house(P, 2, tk), 2)
	t.eq(r, [4, 5, 2], "A3 HOUSE: state 4 waits on the lock (0x4c82f8 `0x004f5c80(.., 5)`), then takes it")
	tk["state"] = 7                              # the dwelling is gone: no command
	sim._tick_house(P, 2, tk)
	t.check(not sim.attention.has(P), "A3 HOUSE: state 7 drops the lock (0x4c8451)")
	t.eq(int(tk["state"]), 3, "...and goes to 3, not straight to the free")
	t.check(sim.tasks[P][2] != null, "...so the slot is still taken this step")
	sim._tick_house(P, 2, tk)
	t.check(sim.tasks[P][2] == null, "...and freed on the next (0x4c82d9)")


func _lock_fetch_wood(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var carrier: Dictionary = g["people"].spawn(Person.M_PERSON_BRAVE, P, 41, 40)
	sim.allocate_task_at(P, 0, GameAISim.TASK_TYPE_FETCH_WOOD, {"state": 4, "next": 5,
		"origin": Vector2i(40, 40), "start": 0, "end": 10, "idx": 0, "people": [carrier]})
	var tk: Dictionary = sim.tasks[P][0]
	var r := _gate(sim, func(): sim._tick_fetch_wood(P, 0, tk), 0)
	t.eq(r, [4, 5, 0], "A3 FETCH_WOOD: state 4 waits on the lock, then goes to task+0x44 (0x4c7b21)")
	sim._tick_fetch_wood(P, 0, tk)
	t.eq([int(tk["state"]), int(tk["next"])], [6, 9], "...the carrier: state 5 -> 6 with +0x44 = 9 (0x4c7b57)")
	sim._tick_fetch_wood(P, 0, tk)
	t.eq(int(tk["state"]), 9, "...the one-turn step (0x004f5d10) -> 9")
	sim._tick_fetch_wood(P, 0, tk)
	t.check(not sim.attention.has(P), "...state 9 drops the lock after the commands (0x4c7fd6)")
	t.eq(int(tk["state"]), 3, "...and goes to 3")
	sim._tick_fetch_wood(P, 0, tk)
	t.check(sim.tasks[P][0] == null, "...which frees the slot (0x4c7afd)")
	# State 0 runs on into the search in the same step (table 0x004c8040[0]).
	var g2 := _world()
	var s2 = g2["sim"]
	var c2: Dictionary = g2["people"].spawn(Person.M_PERSON_BRAVE, P, 41, 40)
	c2["carrying"] = 100
	s2.allocate_task_at(P, 0, GameAISim.TASK_TYPE_FETCH_WOOD, {"origin": Vector2i(40, 40),
		"start": 0, "end": 30, "idx": 0, "people": []})
	s2._tick_fetch_wood(P, 0, s2.tasks[P][0])
	t.eq([int(s2.tasks[P][0]["state"]), int(s2.tasks[P][0].get("next", -1))], [4, 5],
		"A3 FETCH_WOOD: state 0 falls into the search and finds the carrier in one step")


func _lock_train(t) -> void:
	var g := _world()
	var sim = g["sim"]
	g["buildings"].register(9, "obj117", 36, 36, 0, 7, P)
	sim.allocate_task_at(P, 1, GameAISim.TASK_TYPE_TRAIN, {"state": 3, "building": 9,
		"want": 2, "got": 0, "party": []})
	var tk: Dictionary = sim.tasks[P][1]
	var r := _gate(sim, func(): sim._tick_train(P, 1, tk), 1)
	t.eq(r[0], 3, "A3 TRAIN: state 3 waits on the lock (0x4c8517 `0x004f5c80(.., 4)`)")
	t.check(int(r[1]) != 3, "...and leaves it once the lock is free")
	t.check(not sim.attention.has(P) or int(sim.attention[P]) == 1,
		"...holding it, or (nobody to gather) having dropped it again (0x4c861f)")


func _lock_guard(t) -> void:
	var g := _world()
	var sim = g["sim"]
	sim.markers = [Vector2i(45, 45)]
	sim.allocate_task_at(P, 3, GameAISim.TASK_TYPE_GUARD, {"entries": [
		{"a": 0, "b": -1, "counts": [1, 0, 0, 0]}], "entry": 0})
	var tk: Dictionary = sim.tasks[P][3]
	sim.attention[P] = OTHER
	sim._tick_guard(P, 3, tk)
	t.eq(int(tk["state"]), 2, "A3 GUARD: state 0 runs on into state 2's lock and waits there (0x4ceef6)")
	sim.attention.erase(P)
	sim._tick_guard(P, 3, tk)
	t.eq([int(tk["state"]), int(sim.attention.get(P, -1))], [3, 3], "...and takes it -> 3")


func _lock_preach(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var pr: Dictionary = g["people"].spawn(Person.M_PERSON_RELIGIOUS, P, 40, 40)
	sim.allocate_task_at(P, 4, GameAISim.TASK_TYPE_PREACH, {"state": 4, "mode": 0,
		"pos": Vector2i(44, 44), "preacher": pr, "party": [pr]})
	var tk: Dictionary = sim.tasks[P][4]
	var r := _gate(sim, func(): sim._tick_preach(P, 4, tk), 4)
	t.eq(r, [4, 5, 4], "A3 PREACH_AT_MARKER (not only the patrol) waits on the lock at state 4 (0x4c8ce3)")


func _lock_defend(t) -> void:
	var g := _world()
	var sim = g["sim"]
	sim.allocate_task_at(P, 5, GameAISim.TASK_TYPE_DEFEND, {"state": 2, "target": Vector2i(45, 45),
		"party": []})
	var tk: Dictionary = sim.tasks[P][5]
	var r := _gate(sim, func(): sim._tick_defend(P, 5, tk), 5)
	t.eq(r[0], 2, "A3 DEFEND: state 2 waits on `0x004f63a0` (0x4c5ffc)")
	t.eq(int(r[1]), 3, "...and sets up the gather once it holds it")


func _lock_send_all(t) -> void:
	var g := _world()
	var sim = g["sim"]
	sim.markers = [Vector2i(45, 45)]
	sim.allocate_task_at(P, 6, GameAISim.TASK_TYPE_SEND_ALL, {"marker": 0, "party": []})
	var tk: Dictionary = sim.tasks[P][6]
	var r := _gate(sim, func(): sim._tick_send_all(P, 6, tk), 6)
	t.eq(r, [2, 3, 6], "A3 SEND_ALL: 0 -> 2 and the lock (0x4cf317), waiting while it is held")
	tk["state"] = 5
	sim._tick_send_all(P, 6, tk)
	t.check(not sim.attention.has(P), "...state 5 drops it (0x4cf428)")


func _lock_defend_shamen(t) -> void:
	var g := _world()
	var sim = g["sim"]
	g["people"].spawn(Person.M_PERSON_MEDICINE_MAN, P, 40, 40)
	sim.allocate_task_at(P, 7, GameAISim.TASK_TYPE_DEFEND_SHAMEN, {"n": 4, "party": [],
		"gathered": 0, "class": 0})
	var tk: Dictionary = sim.tasks[P][7]
	var r := _gate(sim, func(): sim._tick_defend_shamen(P, 7, tk), 7)
	t.eq(r, [2, 3, 7], "A3 DEFEND_SHAMEN: 0 -> 2 and the lock (0x4d05fa), waiting while it is held")


func _lock_get_wilds(t) -> void:
	var g := _world()
	var sim = g["sim"]
	g["people"].spawn(Person.M_PERSON_MEDICINE_MAN, P, 40, 40)
	sim.allocate_task_at(P, 8, GameAISim.TASK_TYPE_GET_WILDS, {"state": 4, "pos": Vector2i(45, 45),
		"timer": 0})
	var tk: Dictionary = sim.tasks[P][8]
	var r := _gate(sim, func(): sim._tick_get_wilds(P, 8, tk), 8)
	t.eq(r, [4, 5, 8], "A3 GET_WILDS: state 4 waits on the lock (0x4c74f5 `0x004f5c80(.., 5)`)")
	tk["state"] = 7
	sim._tick_get_wilds(P, 8, tk)
	t.check(not sim.attention.has(P), "...state 7 drops it after the walk order (0x4c757e)")
	t.eq(int(tk["state"]), 8, "...-> 8")


func _wilds_rig() -> Dictionary:
	var g := _world()
	var sim = g["sim"]
	var sh: Dictionary = g["people"].spawn(Person.M_PERSON_MEDICINE_MAN, P, 30, 30)
	var casts: Array = []
	sim.mana_of = func(_p: int) -> float: return 1.0
	sim.cast_spell = func(_p: int, name: String, x: int, y: int) -> bool:
		casts.append([name, Vector2i(x, y)])
		return true
	g["sh"] = sh
	g["casts"] = casts
	return g


func _wilds_state8(t) -> void:
	# (a) On the way: five wild men round HER and a moving shaman cast at the
	# target, whatever the range (0x4c77cc..0x4c7851). The target is 20 cells
	# off, past the 16 cells SP_W_RANGE_CONVERT_WILD gives on flat ground.
	var g := _wilds_rig()
	var sim = g["sim"]
	var sh: Dictionary = g["sh"]
	sh["ordered"] = true
	for i in range(5):
		g["people"].spawn(Person.M_PERSON_WILD, -1, 31, 30 + (i % 3))
	g["people"].spawn(Person.M_PERSON_WILD, -1, 50, 30)
	sim.allocate_task_at(P, 0, GameAISim.TASK_TYPE_GET_WILDS, {"state": 8, "pos": Vector2i(50, 30),
		"timer": 0})
	sim._tick_get_wilds(P, 0, sim.tasks[P][0])
	t.eq(g["casts"].size(), 1, "A2: a MOVING shaman with five wild men round her casts (0x4c77fa `cmp eax, 4`)")
	if not g["casts"].is_empty():
		eq_cell(t, g["casts"][0][1], Vector2i(50, 30), "...at the TARGET, not at her")
	t.eq(int(sim.tasks[P][0]["state"]), 3, "...and the job goes to 3")
	# ...four is not enough.
	var g4 := _wilds_rig()
	var s4 = g4["sim"]
	g4["sh"]["ordered"] = true
	for i in range(4):
		g4["people"].spawn(Person.M_PERSON_WILD, -1, 31, 30 + (i % 3))
	g4["people"].spawn(Person.M_PERSON_WILD, -1, 50, 30)
	s4.allocate_task_at(P, 0, GameAISim.TASK_TYPE_GET_WILDS, {"state": 8, "pos": Vector2i(50, 30),
		"timer": 0})
	s4._tick_get_wilds(P, 0, s4.tasks[P][0])
	t.eq(g4["casts"].size(), 0, "A2: ...four round her do not (`jle` on 4)")

	# (b) Standing still: her range is FUN_004c2e30's (altitude-scaled) >> 9,
	# squared, against the squared cell distance. With her range 4 cells a
	# target 10 cells off is out (the flat 16-cell base would have cast).
	var gb := _wilds_rig()
	var sb = gb["sim"]
	sb.cast_range_of = func(_sh, _base: int) -> int: return 4 * 512
	gb["people"].spawn(Person.M_PERSON_WILD, -1, 40, 30)
	sb.allocate_task_at(P, 0, GameAISim.TASK_TYPE_GET_WILDS, {"state": 8, "pos": Vector2i(40, 30),
		"timer": 0})
	sb._tick_get_wilds(P, 0, sb.tasks[P][0])
	t.eq(gb["casts"].size(), 0, "A2: a still shaman 10 cells off with a 4-cell range does not cast")
	sb.cast_range_of = func(_sh, _base: int) -> int: return 10 * 512 + 511
	sb._tick_get_wilds(P, 0, sb.tasks[P][0])
	t.eq(gb["casts"].size(), 1, "A2: ...with range 10 (r*r = 100 >= d2 = 100) she does (0x4c79fc `jl`)")

	# (c) The clock gains the busy-slot count (0x00462750): with three slots
	# busy, 600 is passed on the 201st step, not the 601st.
	var gc := _wilds_rig()
	var sc = gc["sim"]
	gc["sh"]["ordered"] = true                   # moving, best <= 3: never casts here
	gc["people"].spawn(Person.M_PERSON_WILD, -1, 60, 60)
	sc.allocate_task_at(P, 0, GameAISim.TASK_TYPE_GET_WILDS, {"state": 8, "pos": Vector2i(60, 60),
		"timer": 0})
	sc.allocate_task_at(P, 1, GameAISim.TASK_TYPE_FETCH_WOOD, {"state": 99})
	sc.allocate_task_at(P, 2, GameAISim.TASK_TYPE_FETCH_WOOD, {"state": 99})
	var steps := 0
	while steps < 1000 and int(sc.tasks[P][0]["state"]) == 8:
		sc._tick_get_wilds(P, 0, sc.tasks[P][0])
		steps += 1
	t.eq(steps, 201, "A2: three busy slots run the 600-turn clock out in 201 steps (`add [edi+8], ax`)")
	t.check(not bool(gc["sh"].get("ordered", true)), "...and she is STOPPED when it does (0x4c760d)")


# A5 (part): every AI walk of the vehicles reads the live thing list
# `[0x890324]`, head-inserted (FUN_004ed8a0), so the NEWEST vehicle comes first.
func _vehicle_walk_order(t) -> void:
	const AIVT = preload("res://sim/AIVehicleTasks.gd")
	const Vehicles = preload("res://sim/Vehicles.gd")
	var sim = GameAISim.new()
	var veh = Vehicles.new()
	sim.vehicles = veh
	veh.items[3] = {"id": 3, "sub": 1, "owner": P}
	veh.items[7] = {"id": 7, "sub": 1, "owner": P}
	veh.items[9] = {"id": 9, "sub": 3, "owner": P, "dead": true}
	veh.items[12] = {"id": 12, "sub": 1, "owner": P}
	var ids: Array = []
	for V in AIVT.vehicle_list(sim):
		ids.append(int(V["id"]))
	t.eq(ids, [12, 7, 3], "A5: the AI's vehicle walk runs newest first, the dead skipped (0x4ed9b8 head insert)")


func eq_cell(t, a, b, msg: String) -> void:
	t.eq(a, b, msg)
