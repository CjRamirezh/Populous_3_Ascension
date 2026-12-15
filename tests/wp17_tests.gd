extends RefCounted
#
# Work package WP17 (docs/gap-register.md, "AI wiring: decoded AI constants,
# stand-ins and cost"), plus WP06-21 (the computer player's selection bit).
# Each check is held to the routine its doc names.

const GameAISim = preload("res://sim/GameAISim.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Buildings = preload("res://sim/Buildings.gd")
const World = preload("res://sim/World.gd")


func run(t) -> void:
	_sulk_charge(t)
	_finder_rows(t)
	_pray_task(t)
	_wander_target(t)
	_stand_code(t)
	_player_list(t)


func _world() -> Dictionary:
	var w = World.new()
	for y in range(30, 50):
		for x in range(30, 50):
			w.set_alt(x, y, 400)
	var ppl = People.new()
	var bld = Buildings.new()
	var sim = GameAISim.new()
	sim.people = ppl
	sim.buildings = bld
	sim.world = w
	return {"sim": sim, "people": ppl, "buildings": bld}


func _on() -> Array:
	return [{"raw": GameAISim.T_ON, "kind": "enum", "value": GameAISim.T_ON}]


# WP17-02: GIVE_UP_AND_SULK's charge 0x0041cc20 — ONE command 0x1c on the local
# player's shaman for every person whose state's flags1 byte lacks 0x20, and the
# driver skips a sulking player from then on (0x461599), so it is never re-sent.
func _sulk_charge(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	var her: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 45, 45)
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 35, 35)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 36, 35)
	var dying: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 37, 35)
	dying["state"] = 2                     # flags1 0x20: not given the charge
	ppl.spawn(Person.M_PERSON_BRAVE, 2, 38, 35)
	var got: Array = []
	var target: Array = []
	sim.order_attack_person = func(_pl: int, party: Array, foe: Dictionary) -> int:
		got.append_array(party)
		target.append(foe)
		return party.size()
	var walked: Array = []
	sim.order_party_to = func(_pl: int, party: Array, _x: int, _y: int, _w := "") -> int:
		walked.append_array(party)
		return party.size()
	sim.give_up_and_sulk(1, _on())
	t.check(got.has(a) and got.has(b), "sulk 0x41cc20: the tribe's people are given command 0x1c")
	t.check(not got.has(dying), "sulk 0x41cc20: a person in a flags1-0x20 state is skipped")
	t.eq(got.size(), 2, "sulk 0x41cc20: only the sulking tribe charges")
	t.check(target.size() == 1 and is_same(target[0], her),
		"sulk 0x41cc20: the target is the local player's shaman")
	t.check(walked.is_empty(), "sulk 0x41cc20: with her alive nobody is given a walk")
	t.check(bool(sim.sulk_targets_shaman.get(1, false)),
		"sulk 0x41cc20: +0x941 |= 0x80 with the shaman targeted")
	t.check(not GameAISim.player_thinks(true, 0, sim.sulking.has(1)),
		"driver 0x461599: a sulking player does not think")
	t.check(GameAISim.player_thinks(true, 0, false), "driver: a live, unsulking player thinks")
	# Her gone: command 3 to the local player's first person (no building).
	var g2 := _world()
	var sim2 = g2["sim"]
	var ppl2 = g2["people"]
	ppl2.spawn(Person.M_PERSON_BRAVE, 0, 44, 46)
	ppl2.spawn(Person.M_PERSON_BRAVE, 1, 35, 35)
	var to := []
	sim2.order_attack_person = func(_pl: int, _party: Array, _foe: Dictionary) -> int:
		to.append("attack")
		return 0
	sim2.order_party_to = func(_pl: int, party: Array, x: int, y: int, _w := "") -> int:
		to.append(Vector2i(x, y))
		return party.size()
	sim2.give_up_and_sulk(1, _on())
	t.eq(to, [Vector2i(44, 46)], "sulk 0x41cc20: no shaman -> command 3 to his first person")
	t.check(not sim2.sulk_targets_shaman.has(1), "sulk 0x41cc20: +0x941 &= ~0x80 without her")


# WP17-04: the free-person finder 0x4f7dc0 reads the person's CURRENT command
# (flag 2: 0xb / 0x19, or 0x11 / 0x1f / 0x20 inside byte(+0x36c) of the base
# word, 0x4f55d0), the ghost bit +0x11 & 8, and the base record.
func _finder_rows(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	sim.base_cell_of = func(_pl: int) -> Vector2i: return Vector2i(40, 40)
	sim.base_r36c[1] = 4
	var pr: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 1, 42, 41)
	pr["cmds"] = [{"type": 0x11}]          # preaching at a point, 2-3 cells from base
	t.check(sim.person_find(1, 4, 4, -1, 0, Vector2i(40, 40), 0).is_empty(),
		"finder: a preacher on command 0x11 is not idle (state 10 with a record)")
	t.check(is_same(sim.person_find(1, 4, 4, -1, 0, Vector2i(40, 40), 2), pr),
		"finder 0x4f55d0: flag 2 takes a 0x11 preacher inside byte(+0x36c) of the base")
	sim.base_r36c[1] = 1
	t.check(sim.person_find(1, 4, 4, -1, 0, Vector2i(40, 40), 2).is_empty(),
		"finder 0x4f55d0: ...and not outside it")
	var gd: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 30, 30)
	gd["cmds"] = [{"type": 0xb}]
	t.check(sim.person_find(1, 3, 3, -1, 0, Vector2i(40, 40), 0).is_empty(),
		"finder: a guard (command 0xb) is not idle")
	t.check(is_same(sim.person_find(1, 3, 3, -1, 0, Vector2i(40, 40), 2), gd),
		"finder 0x4f39d0: flag 2 takes a guard")
	var gh: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	gh["flags2"] = int(gh.get("flags2", 0)) | Person.FLAG2_GHOST
	gh["ai_ordered"] = true
	gh["to_hut"] = 7                       # even with +0x14 & 1 set
	t.check(sim.person_find(1, 2, 2, -1, 0, Vector2i(40, 40), 0).is_empty(),
		"finder: a ghost (+0x11 & 8) is never a candidate")
	var br: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 33, 33)
	t.check(is_same(sim.person_find(1, 2, 2, -1, 0, Vector2i(40, 40), 0), br),
		"finder: an idle brave is found")
	t.check(sim._is_jobless(br) and not sim._is_jobless(gd) and not sim._is_jobless(pr),
		"0x4f25b0 jobless: a guard / a preacher on a command is not (state 10)")


# WP17-05: task 26's executor FUN_004cf4c0 — one non-zero class gathered per
# state-3 turn, and a round that falls short goes round again from state 0
# with the reduced count, which the already-sent recount then satisfies.
func _pray_task(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var ppl = g["people"]
	sim.markers = [Vector2i(40, 40)]
	sim.head_at = func(c: Vector2i) -> int: return 7 if c == Vector2i(40, 40) else -1
	var sent: Array = []
	sim.worship_order = func(_pl: int, party: Array, hs: int) -> int:
		for q in party:
			q["worship"] = {"head": hs}
			sent.append(q)
		return party.size()
	for i in range(2):
		ppl.spawn(Person.M_PERSON_BRAVE, 1, 38 + i, 38)
		ppl.spawn(Person.M_PERSON_WARRIOR, 1, 38 + i, 42)
	t.eq(sim.pray_at_head(1, 6, 0), "task0", "PRAY_AT_HEAD -> task 26")
	var pt: Dictionary = sim.tasks[1][0]
	pt["away"] = [50, 50, 0, 0, 0, 0]      # the bytes the allocator copied
	sim._tick_pray(1, 0, pt)
	t.eq(int(pt["state"]), 3, "state 0 -> 3 with the lock")
	t.eq(int(pt["quota"][2]), 3, "AWAY_BRAVE 50 of 6 -> 3 braves")
	sim._tick_pray(1, 0, pt)
	t.eq([int(pt["state"]), int(pt["cursor"]), int(pt["got"])], [3, 1, 2],
		"turn 1 of state 3: the brave class only (2 of 3 found)")
	sim._tick_pray(1, 0, pt)
	t.eq([int(pt["state"]), int(pt["cursor"]), int(pt["got"])], [3, 2, 4],
		"turn 2: the warrior class only")
	sim._tick_pray(1, 0, pt)
	t.eq([int(pt["state"]), int(pt["cursor"])], [4, 7],
		"turn 3: the four zero classes, the shaman step and the top-up -> 4")
	sim._tick_pray(1, 0, pt)
	sim._tick_pray(1, 0, pt)
	t.eq(sent.size(), 4, "state 5 orders the four it gathered")
	t.eq([int(pt["state"]), int(pt["count"])], [0, 2],
		"6 - 4 = 2 short: round again from state 0 with count 2")
	t.check(not sim.attention.has(1), "...and the lock is let go (FUN_004f6840)")
	sim._tick_pray(1, 0, pt)
	t.eq(int(pt["state"]), 6, "state 0: four already sent >= 2 -> 6")
	sim._tick_pray(1, 0, pt)
	t.check(sim.tasks[1][0] == null, "state 6 frees the slot")


# WP17-10: the ATTACK wander step 0x004cc1bb — `(r & 0x3f) - 0x20` added as a
# BYTE to the half-cell target, so the cell moves by FLOOR(d/2) and wraps.
func _wander_target(t) -> void:
	t.eq(GameAISim.wander_target(Vector2i(10, 10), 31, 63), Vector2i(9, 25),
		"wander: d = -1 byte floors to one cell west; d = +31 is 15 cells")
	t.eq(GameAISim.wander_target(Vector2i(0, 127), 0, 0x3f), Vector2i(112, 14),
		"wander: the byte add wraps the torus both ways")
	t.eq(GameAISim.wander_target(Vector2i(50, 50), 0x20 | 0x1c0, 0x21), Vector2i(50, 50),
		"wander: only the low six bits of each draw count")


# WP17-11: the AI's stand test is FUN_00518200(centre, 0), not "walkable":
# the NO_ENTRY fence answers 2 and a cell steeper than mask A's 384 answers 3.
func _stand_code(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var w = g["sim"].world
	t.eq(sim.stand_code(Vector2i(40, 40)), 0, "518200: flat land stands")
	t.eq(sim.stand_code(Vector2i(10, 10)), 4, "518200: the sea is not solid land (4)")
	w.set_alt(46, 46, 400 + 385)
	t.eq(sim.stand_code(Vector2i(45, 45)), 3, "518200: a corner 385 above the rest fails mask A (3)")
	w.set_alt(46, 46, 400 + 384)
	t.eq(sim.stand_code(Vector2i(45, 45)), 0, "518200: ...384 passes")
	if w.has_method("set_no_entry"):
		w.set_no_entry(42, 42, true)
		t.eq(sim.stand_code(Vector2i(42, 42)), 2, "518200: the NO_ENTRY fence (2)")
	t.check(sim._stand_blocked(Vector2i(45, 45)) == false and sim._stand_blocked(Vector2i(10, 10)),
		"_stand_blocked is stand_code != 0")


# WP17-12: player+0x885 runs OLDEST FIRST by creation (the census pushes each
# building of the newest-first live list at its owner's head) and never holds
# the Vault (0x12) or subtype 0x13.
func _player_list(t) -> void:
	var g := _world()
	var sim = g["sim"]
	var bld = g["buildings"]
	bld.register(9, "obj117", 40, 40, 0, 1, 1, 7)       # made later, lower id below
	bld.register(4, "obj117", 44, 40, 0, 1, 1, 30)
	bld.register(2, "obj117", 36, 40, 0, 1, 1, 3)
	bld.register(6, "obj117", 36, 44, 0, 0x12, 1, 1)    # a Vault: not on the list
	var ids: Array = []
	for b in sim.player_buildings(1):
		ids.append(int(b["id"]))
	t.eq(ids, [2, 9, 4], "player+0x885: creation order (born), not id or insertion order; no Vault")
	t.eq(int(sim._nav_first_building(1, 1)["thing"]), 2, "the first building of a model is the oldest")
