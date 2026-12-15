extends RefCounted
#
# The shaman (and the trained type) as a PLACEHOLDER in a trainer —
# docs/engine/decodes/trainer_placeholder.md. run_tests.gd's
# test_trainer_placeholder hands itself in as `t` for check()/eq().

const PopWorld = preload("res://sim/World.gd")
const UnitSprite = preload("res://render/UnitSprite.gd")

const BRAVE := 2
const WARRIOR := 3
const PREACHER := 4
const SPY := 5
const FIREWARRIOR := 6
const SHAMAN := 7
# type -> what it trains (typerec[+0x31], read back from the data below)
const TRAINERS := {5: PREACHER, 6: SPY, 7: WARRIOR, 8: FIREWARRIOR}


func run(t) -> void:
	print("\n[trainer placeholder: the shaman in a training hut]")
	var Buildings = load("res://sim/Buildings.gd")
	var GameConstants = load("res://sim/GameConstants.gd")
	var c = GameConstants.new()
	if not c.load_file():
		t.skipped += 1
		print("  SKIP: no gamedata/constants.json")
		return
	var probe = Buildings.new(c)
	if not probe.has_data() or not probe.types.has_data():
		t.check(false, "footprints.json and building_types.json needed")
		return
	for ty in TRAINERS:
		t.eq(probe.types.trains(ty), TRAINERS[ty], "type %d trains subtype %d" % [ty, TRAINERS[ty]])
		t.check((probe.types.geti(ty, "flags", 0) & 0x800) != 0,
			"type %d carries the queue bit 0x800 (0x434748)" % ty)
	_idle_rule(t, Buildings, c)
	_queue(t, Buildings, c)
	_completion(t, Buildings, c)
	_wiring(t, Buildings, c)
	_arrival(t, Buildings, c)
	_batch_out(t, Buildings, c)
	_door_walks(t, Buildings, c)
	_door_queue_routes(t, Buildings, c)
	_one_at_a_time(t, Buildings, c)
	_training_bit(t, Buildings, c)


# `+0x9c & 0x80` (§1.1): set iff the CONV sum of the non-trained occupants is
# nonzero AND reaches CONV[out] (0x407301..0x40731c). At retail CONV (all 1)
# that is "anyone but the trained type or the shaman"; with CONV[warrior]
# raised to 2 one brave is short of a batch, so the trainer stays in the
# NO-TRAINEE branch and the placeholder rule runs.
func _training_bit(t, Buildings, c) -> void:
	var b = _trainer(Buildings, c, 7)
	var br := _person(BRAVE)
	t.check(b.enter(1, 0, br), "a brave walks into the warrior hut")
	_think(b, 1)
	t.check(bool(b.items[1]["train_active"]), "CONV 1 >= CONV[warrior] 1: +0x9c & 0x80 set")
	var b2 = _trainer(Buildings, c, 7)
	(b2.types.persons[str(WARRIOR)] as Dictionary)["conv"] = 2
	var br2 := _person(BRAVE)
	t.check(b2.enter(1, 0, br2), "a brave walks in where CONV[warrior] is 2")
	_think(b2, 1)
	t.check(not bool(b2.items[1]["train_active"]),
		"CONV sum 1 < CONV[out] 2: the bit stays clear (0x40730d jg)")
	t.eq(int(b2.items[1]["train_price"]), 0, "...and no price is set")


func _person(st: int, owner := 0) -> Dictionary:
	return {"subtype": st, "owner": owner, "flags": 0}


# Capacity 5 here is a TEST capacity (the compiled +0x20) so the generic slot
# and queue logic can be exercised with several inside; the game's trainers
# hold one (§8.1) — see _one_at_a_time, which uses the real table.
func _trainer(Buildings, c, ty: int):
	var b = Buildings.new(c)
	b.register(1, "obj141", 64, 64, 0, ty, 0)
	b.set_capacity(1, 5)
	return b


# One building turn of the trainer's think, at a chosen +0x2e.
func _think(b, age: int) -> Array:
	var r: Dictionary = b.items[1]
	r["age"] = age
	b.events.clear()
	b._train_turn(r, {})
	var out: Array = []
	for e in b.events:
		if String(e.kind) == "eject":
			out.append(e)
	return out


func _idle_rule(t, Buildings, c) -> void:
	for ty in TRAINERS:
		var into: int = TRAINERS[ty]
		var b = _trainer(Buildings, c, ty)
		var sh := _person(SHAMAN)
		t.check(b.enter(1, 0, sh), "type %d: the shaman goes in (room, mask 0xfc)" % ty)
		# Alone she trains nothing: CONV[7] = 0, so +0x9c & 0x80 stays clear.
		t.eq(_think(b, 16).size(), 0, "type %d: alone, on a 16th turn, she stays" % ty)
		t.check(not bool(b.items[1]["train_active"]), "...and nothing is training")
		var br := _person(BRAVE)
		b.queue_join(1, br)
		t.eq(_think(b, 17).size(), 0,
			"type %d: a brave queued, but NOT a 16th turn (+0x2e & 0xf): she stays" % ty)
		var ev: Array = _think(b, 32)
		t.eq(ev.size(), 1, "type %d: a brave queued, 16th turn: ONE eject" % ty)
		if ev.size() == 1:
			t.check(is_same(ev[0].people[0], sh), "...and it is the shaman, slot 0")
		t.eq(int(b.items[1]["occupants"]), 0, "...the trainer is empty")
		t.check((int(sh["flags"]) & Buildings.FLAG_IN_BUILDING) == 0, "...she is out")
		t.eq(int(b.items[1]["door_busy"]), 0xc, "...the door counts 12 (0x40778c)")
		t.check(is_same(b.queue_of(b.items[1])[0], br), "...the brave is still first in line")

	# The trained type is a placeholder too: a warrior sheltering in the
	# warrior hut makes way for a brave.
	var bw = _trainer(Buildings, c, 7)
	var war := _person(WARRIOR)
	bw.enter(1, 0, war)
	bw.queue_join(1, _person(BRAVE))
	var ew: Array = _think(bw, 16)
	t.eq(ew.size(), 1, "a warrior in the warrior hut makes way for a queued brave")
	# ...but not for another warrior: nobody queued is trainable.
	var bq = _trainer(Buildings, c, 7)
	bq.enter(1, 0, _person(WARRIOR))
	bq.queue_join(1, _person(WARRIOR))
	t.eq(_think(bq, 16).size(), 0, "a queued WARRIOR does not evict one (0x406571)")
	# A trainee inside: the trainer is busy (+0x80 set), the idle branch never runs.
	var bt = _trainer(Buildings, c, 5)
	bt.enter(1, 0, _person(SHAMAN))
	bt.enter(1, 0, _person(BRAVE))
	bt.queue_join(1, _person(BRAVE))
	t.eq(_think(bt, 16).size(), 0, "with a trainee inside, no placeholder eviction")
	t.check(bool(bt.items[1]["train_active"]), "...because it is training")
	# Only SLOT 0 is tested: a brave queued behind a temple whose slot 0 is a
	# (non-placeholder) spy — CONV 1, so that one is a trainee; covered above.
	# A head that is the trained type with a trainee behind it: the head goes
	# to the back (sub 0 restart, 0x4065a9) and slot 0 is still ejected.
	var bh = _trainer(Buildings, c, 7)
	bh.enter(1, 0, _person(SHAMAN))
	var qw := _person(WARRIOR)
	var qb := _person(BRAVE)
	bh.queue_join(1, qw)
	bh.queue_join(1, qb)
	t.eq(_think(bh, 16).size(), 1, "queue [warrior, brave]: slot 0 still goes")
	var qq: Array = bh.queue_of(bh.items[1])
	t.check(qq.size() == 2 and is_same(qq[0], qb) and is_same(qq[1], qw),
		"...and the warrior at the head walked back to the tail")
	# A queued SHAMAN counts as not-the-trained-type in that test (0x40653d).
	var bs = _trainer(Buildings, c, 7)
	bs.enter(1, 0, _person(WARRIOR))
	bs.queue_join(1, _person(SHAMAN))
	t.eq(_think(bs, 16).size(), 1, "a queued shaman makes the warrior placeholder go")


func _queue(t, Buildings, c) -> void:
	var b = _trainer(Buildings, c, 7)
	var w := _person(WARRIOR)
	var br := _person(BRAVE)
	b.queue_join(1, w)
	b.queue_join(1, br)
	b.queue_join(1, br)
	t.eq(b.queue_of(b.items[1]).size(), 2, "joining twice does not queue twice")
	b.queue_sort(1, WARRIOR)
	var q: Array = b.queue_of(b.items[1])
	t.check(is_same(q[0], br), "the swap (0x434fb4): a trainee moves ahead of the trained type")
	# The swap runs on the QUEUED MAN's clock (+0x2e & 0xf, 0x434f89), not the
	# building's: a warrior whose own phase is 5 stays put on any building turn,
	# and swaps on the turn his phase reaches 16.
	var bc = _trainer(Buildings, c, 7)
	var w2 := _person(WARRIOR)
	w2["phase"] = 5
	var br2 := _person(BRAVE)
	bc.queue_join(1, w2)
	bc.queue_join(1, br2)
	bc.items[1]["age"] = 0
	bc._train_turn(bc.items[1], {})
	t.check(is_same(bc.queue_of(bc.items[1])[0], w2),
		"building turn 0, warrior's own phase 5: no swap")
	w2["phase"] = 16
	bc.items[1]["age"] = 7
	bc._train_turn(bc.items[1], {})
	t.check(is_same(bc.queue_of(bc.items[1])[0], br2),
		"building turn 7, warrior's own phase 16: the swap runs")
	# Admission: room and a quiet door.
	b.items[1]["door_busy"] = 3
	t.check(b.queue_admit(1) == null, "a busy door (+0xab) admits nobody")
	b.items[1]["door_busy"] = 0
	for _i in range(5):
		b.enter(1, 0, _person(BRAVE))
	t.check(b.queue_admit(1) == null, "a full trainer admits nobody")
	b.leave(1)
	var p = b.queue_admit(1)
	t.check(p != null and is_same(p, br), "room and a quiet door: the head is admitted")
	t.eq(int(b.items[1]["door_busy"]), 0x10, "...and the door counts 16 (0x4350e4)")
	t.check(not br.has("queued_at"), "...holding no queue place")
	# A new order (queued_at cleared) drops him, as FUN_00409580 does.
	w.erase("queued_at")
	t.eq(b.queue_of(b.items[1]).size(), 0, "someone given another order leaves the queue")
	# The door-busy count runs down one per building turn (0x4032e0).
	var w0 = PopWorld.new()
	b.items[1]["door_busy"] = 2
	b.turn(w0)
	t.eq(int(b.items[1]["door_busy"]), 1, "+0xab - 1 per building turn")


func _completion(t, Buildings, c) -> void:
	var b = _trainer(Buildings, c, 7)
	var w := _person(WARRIOR)
	var br := _person(BRAVE)
	var sh := _person(SHAMAN)
	b.enter(1, 0, w)
	b.enter(1, 0, br)
	b.enter(1, 0, sh)
	var out: Array = b.remove_non_type(1, WARRIOR)
	t.eq(out.size(), 2, "the batch's tail takes out every NON-warrior (0x40639f)")
	t.check(is_same(out[0], br) and is_same(out[1], sh), "...the brave and the shaman, in slot order")
	t.eq(int(b.items[1]["occupants"]), 1, "...and the warrior STAYS inside")
	t.check(is_same(b.items[1]["lodgers"][0], w), "...in his slot")


func _wiring(t, Buildings, c) -> void:
	var MainScript = load("res://Main.gd")
	var m = MainScript.new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	var b = _trainer(Buildings, c, 5)
	b.register(2, "obj145", 40, 40, 0, 1, 0)       # a small hut
	b.set_capacity(2, 3)
	b.register(3, "obj141", 90, 90, 0, 13, 0)      # a boat house
	m.buildings = b
	m.units = []
	t.check(m._trainer_queues(b.items[1]), "a temple queues at its door")
	t.check(not m._trainer_queues(b.items[2]), "a hut does not (no 0x800, ends at the door)")
	t.check(m._trainer_queues(b.items[3]),
		"a boat house queues too: the gate is typerec[+0x48] & 0x800 alone (0x434748)")
	# A full temple: the order still goes (a trainer takes no reservations,
	# the engine counts only people inside), and the brave decides at 0x538 from
	# the door - full, so he queues.
	for _i in range(5):
		b.enter(1, 0, _person(BRAVE))
	var node := Node3D.new()
	var br := {"node": node, "gx": 60, "gy": 70, "fx": 60.0, "fy": 70.0,
		"subtype": BRAVE, "owner": 0, "selected": true, "kind": "brave", "flags": 0}
	m.units.append(br)
	t.eq(m._order_house(b.items[1]), 1, "a full temple still takes the order")
	t.eq(int(br.get("to_hut", 0)), 1, "...the brave is walking to it")
	t.check(not b.items[1].has("en_route"), "...with no reservation (no building books a walker)")
	# The window is |s16(door point) - s16(pos)| < 0x538 on each axis, in
	# position units (0x434999..0x4349c3) — not a cell count.
	var dc: Vector2i = b.door_cell(b.items[1])
	var du0: Vector2i = b.door_units(b.items[1])
	br["gx"] = dc.x + 3
	br["gy"] = dc.y
	br["px"] = du0.x + 0x538
	br["py"] = du0.y
	t.check(not m._arrival_queue_check(br, 1, b.items[1]), "0x538 out: not yet inside the window")
	br["px"] = du0.x + 0x537
	br["gx"] = ((du0.x + 0x537) >> 9) & 127
	t.check(m._arrival_queue_check(br, 1, b.items[1]), "0x537 out and the temple is full: he queues")
	t.eq(int(br.get("queued_at", 0)), 1, "...in its queue")
	t.eq(int(br.get("to_hut", 0)), 0, "...no longer walking in")
	m._order_unit(br, 60, 70, false)
	# Joined, then admitted on the turn there is room.
	b.items[1]["entries"] = 0
	m._join_trainer_queue(br, 1)
	t.eq(int(br.get("queued_at", 0)), 1, "joined the temple's queue")
	m._trainer_queue_turn()
	t.eq(int(b.items[1]["occupants"]), 5, "full: still waiting")
	b.leave(1)
	m._trainer_queue_turn()
	# Sub 3 -> 6: admitted, he WALKS back to the door; he is not in yet
	# (0x4350e0: sub 6, door busy 16), and the walk-in count is sub 4's.
	t.eq(int(b.items[1]["occupants"]), 4, "room: the head is admitted, not yet inside")
	t.eq(int(br.get("admitted", 0)), 1, "...walking back in as the admitted head (sub 6/7)")
	t.eq(int(br.get("to_hut", 0)), 1, "...on command 8 to the temple")
	t.eq(int(b.items[1]["door_busy"]), 16, "...the door counts 16 (0x4350e4)")
	t.eq(int(b.items[1]["entries"]), 0, "...and no walk-in is counted yet (that is sub 4, at the door)")
	br["gx"] = dc.x
	br["gy"] = dc.y
	br["ox"] = dc.x
	br["oy"] = dc.y
	m._step_order(br)
	t.eq(int(b.items[1]["occupants"]), 5, "at the door: the head goes in")
	t.check((int(br["flags"]) & Buildings.FLAG_IN_BUILDING) != 0, "...and is inside")
	t.eq(int(b.items[1]["entries"]), 1, "...counted at the door (sub 4, 0x434cc5)")
	t.check(not br.has("admitted"), "...the admission spent")
	m.units = []
	if is_instance_valid(node):
		node.free()
	m.free()


# Which brave queues, and when: trainer_placeholder.md 7.1 / 7.4. The decision
# is made 0x538 from the door on an even turn from three triggers only.
func _arrival(t, Buildings, c) -> void:
	var w0 = PopWorld.new()
	# --- The shaman alone, one brave sent: he walks in beside her. ---------
	var b = _trainer(Buildings, c, 7)
	var sh := _person(SHAMAN)
	b.enter(1, 0, sh)
	var br := _person(BRAVE)
	t.check(b.reserve(1), "a trainer with room takes the order")
	t.check(not b.arrival_queues(1), "alone with the shaman: 1 of 5, no queue, no walk-ins: no queue")
	t.check(b.walk_in_start(1), "...the walk-in starts")
	t.eq(int(b.items[1]["entries"]), 1, "...and counts (+0xad = 1)")
	t.eq(int(b.items[1]["entries_timer"]), 16, "...with a 16-turn window (+0xae)")
	t.check(b.enter(1, 0, br), "...and he is in")
	t.eq(int(b.items[1]["occupants"]), 2, "the shaman and the brave are inside together")
	var ev: Array = _think(b, 16)
	t.eq(ev.size(), 0, "nobody is ejected: a trainee inside makes the trainer busy")
	t.check(is_same(b.items[1]["lodgers"][0], sh), "...she is still in slot 0")
	# The batch tail, as decoded: every non-warrior comes out, the warrior stays.
	var out: Array = b.remove_non_type(1, WARRIOR)
	t.check(out.size() == 2 and is_same(out[0], sh), "the batch tail takes her out with the brave (§3)")

	# --- A queue already present: he queues; she goes at the 16-turn boundary. --
	var b2 = _trainer(Buildings, c, 7)
	var sh2 := _person(SHAMAN)
	b2.enter(1, 0, sh2)
	var first := _person(BRAVE)
	b2.queue_join(1, first)
	t.check(b2.arrival_queues(1), "a queue exists: the next arrival queues (+0xa2 != 0)")
	var second := _person(BRAVE)
	b2.queue_join(1, second)
	t.eq(_think(b2, 17).size(), 0, "she stays through an ordinary turn")
	var ev2: Array = _think(b2, 32)
	t.eq(ev2.size(), 1, "...and is put out at the next 16-turn boundary")
	t.check((int(sh2["flags"]) & Buildings.FLAG_IN_BUILDING) == 0, "...alive (not deleted)")
	t.eq(int(b2.items[1]["door_busy"]), 12, "the door counts 12")
	t.check(b2.queue_admit(1) == null, "he waits out the door-busy count")
	for _i in range(11):
		b2.turn(w0)
	t.check(b2.queue_admit(1) == null, "...still busy with a turn to go")
	b2.turn(w0)
	t.eq(int(b2.items[1]["door_busy"]), 0, "...the count is out")
	var head = b2.queue_admit(1)
	t.check(head != null and is_same(head, first), "...and the head goes in")
	t.eq(int(b2.items[1]["door_busy"]), 16, "...setting the door count to 16")

	# --- Five walk-ins in 16 turns also queue the next one. ---------------
	var b3 = _trainer(Buildings, c, 5)
	b3.enter(1, 0, _person(SHAMAN))
	for _i in range(5):
		t.check(b3.walk_in_start(1), "walk-in %d starts" % (_i + 1))
	t.check(b3.arrival_queues(1), "5 walk-ins inside the window: the next arrival queues")
	t.check(not b3.walk_in_start(1), "...and a walk-in that starts at the count is refused")
	for _i in range(15):
		b3.turn(w0)
	t.check(b3.arrival_queues(1), "15 turns on, still counted")
	b3.turn(w0)
	t.eq(int(b3.items[1]["entries"]), 0, "16 turns on, the window forgets them (+0xae)")
	t.check(not b3.arrival_queues(1), "...no queue")
	# A hut: the same refusal ends the command instead of queueing.
	var hut = Buildings.new(c)
	hut.register(2, "obj145", 40, 40, 0, 1, 0)
	hut.set_capacity(2, 3)
	t.check(not hut.arrival_queues(2), "a hut never queues")
	for _i in range(3):
		t.check(hut.walk_in_start(2), "hut walk-in %d" % (_i + 1))
	t.check(not hut.walk_in_start(2), "a fourth walk-in inside the window is refused")

	# --- A selected shaman ordered into her own trainer stays in (§7.2). ---
	var MainScript = load("res://Main.gd")
	var m = MainScript.new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	var b4 = _trainer(Buildings, c, 5)
	var sh4 := _person(SHAMAN)
	sh4["selected"] = true
	b4.enter(1, 0, sh4)
	m.buildings = b4
	m.units = []
	var node := Node3D.new()
	var mate := {"node": node, "gx": 60, "gy": 70, "fx": 60.0, "fy": 70.0,
		"subtype": BRAVE, "owner": 0, "selected": true, "kind": "brave", "flags": 0}
	m.units.append(mate)
	t.eq(m._order_house(b4.items[1]), 1, "the selected brave is sent")
	t.eq(int(b4.items[1]["occupants"]), 1, "the selected shaman is not ejected by an order into her own trainer")
	t.check(is_same(b4.items[1]["lodgers"][0], sh4), "...she stays a lodger, hidden")
	t.check((int(sh4["flags"]) & Buildings.FLAG_IN_BUILDING) != 0, "...inside")
	m.units = []
	if is_instance_valid(node):
		node.free()
	m.free()


# TWO BRAVES SENT TOGETHER, AND WHAT COMES OUT (2026-10-22: "2 were in
# the queue, the first training then both were kicked out. They have the brave
# skin but register as warriors"). trainer_placeholder.md §8.
func _batch_out(t, Buildings, c) -> void:
	# --- The batch ARITHMETIC at a hypothetical capacity of 5 (the compiled
	# byte, which the loader overwrites with 1 — §8.1 and _one_at_a_time): with
	# room for two, neither queues and ONE batch trains both. The real trainer
	# never holds two; this pins q = have / CONV and the per-head price. ---
	var b = _trainer(Buildings, c, 7)
	var one := _person(BRAVE)
	var two := _person(BRAVE)
	t.check(not b.arrival_queues(1), "the first of two braves: no trigger, no queue (§7.1)")
	t.check(b.walk_in_start(1) and b.enter(1, 0, one), "...he walks in")
	t.check(not b.arrival_queues(1), "the second, a turn later: 1 of 5 inside, 1 walk-in, empty queue - no queue")
	t.check(b.walk_in_start(1) and b.enter(1, 0, two), "...he walks in beside him")
	b.items[1]["age"] = 1
	b.items[1]["train_paid"] = 0
	b.events.clear()
	b._train_turn(b.items[1], {})
	var price := int(b.items[1]["train_price"])
	t.eq(price, b.train_price(WARRIOR, 0, 2), "the price is PER HEAD: two trainees, n = 2 (0x405cb1)")
	t.eq(price, 2 * b.train_price(WARRIOR, 0, 1), "...twice one trainee's")
	b.items[1]["train_paid"] = price
	b._train_turn(b.items[1], {})
	var trained: Array = []
	for e in b.events:
		if String(e.get("kind", "")) == "trained":
			trained.append(e)
	t.eq(trained.size(), 1, "...paid: ONE batch event")
	t.eq(int(trained[0].get("count", 0)) if trained.size() == 1 else -1, 2,
		"...converting BOTH trainees (q = have / CONV = 2, 0x405fc7): the engine's batch, not two")
	# A brave who QUEUED is not an occupant, so the batch does not see him.
	var b2 = _trainer(Buildings, c, 7)
	b2.enter(1, 0, _person(BRAVE))
	var waiting := _person(BRAVE)
	b2.queue_join(1, waiting)
	b2.items[1]["age"] = 1
	b2.items[1]["train_paid"] = 0xffff
	b2.events.clear()
	b2._train_turn(b2.items[1], {})
	var n2 := 0
	for e in b2.events:
		if String(e.get("kind", "")) == "trained":
			n2 = int(e.get("count", 0))
	t.eq(n2, 1, "with one inside and one QUEUED, the batch trains the one inside")
	t.check(is_same((b2.items[1]["queue"] as Array)[0], waiting), "...and the queued brave keeps his place")

	# --- Main: the trained men are WARRIORS, drawn as warriors, at the door. ---
	if not FileAccess.file_exists("res://gamedata/sprites.json") \
			or not FileAccess.file_exists("res://gamedata/animations.json"):
		t.skipped += 1
		print("  SKIP: no converted sprites/animations")
		return
	var atlas = load("res://render/SpriteAtlas.gd").new()
	var anim = load("res://render/UnitAnimation.gd").new()
	if not atlas.load_atlas() or not anim.load_animations():
		t.check(false, "atlas and animations load")
		return
	var MainScript = load("res://Main.gd")
	var People = load("res://sim/People.gd")
	var IdleSim = load("res://sim/Idle.gd")
	var Person = load("res://sim/Person.gd")
	var m = MainScript.new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	var b3 = _trainer(Buildings, c, 7)
	m.people = People.new(c)
	m.buildings = b3
	m.idle_sim = IdleSim.new()
	m.idle_sim.people = m.people
	m.idle_sim.world = m.world
	m.idle_sim.buildings = b3
	m.atlas = atlas
	m.unit_anim = anim
	m.units_root = Node3D.new()
	m.units = []
	var ins: Array = []
	for _i in range(2):
		var p: Dictionary = m.people.spawn(BRAVE, 0, 64, 64)
		t.check(b3.enter(1, 0, p), "a brave goes in to train")
		ins.append(p)
	var gx := int(b3.items[1]["gx"])
	var gy := int(b3.items[1]["gy"])
	m._finish_training({"id": 1, "into": WARRIOR, "count": 2, "braves": 0,
		"gx": gx, "gy": gy, "owner": 0, "price": 7000})
	t.eq(m.units.size(), 2, "the batch puts two people on the map")
	var door: Vector2i = b3.door_cell(b3.items[1])
	t.check(door.x >= 0, "the warrior hut has a door")
	# 0x405e89..0x405f32: the batch's one command is a MOVE to the door point
	# stepped 0x200 along angle + 0x200 (FUN_004e6a70) - the same step as the
	# hut's door call, whose last cell IdleSim.recruit_cells returns.
	var out_cell: Vector2i = IdleSim.recruit_cells(b3.door_units(b3.items[1]),
		int(b3.items[1].get("angle", 0)), false)[8]
	for u in m.units:
		t.eq(int(u["subtype"]), WARRIOR, "a trained man is subtype 3")
		t.check(u["node"] is UnitSprite,
			"...drawn by the composited UnitSprite (the picker's `node is UnitSpriteScene`), not the plain fallback")
		if u["node"] is UnitSprite:
			t.eq(u["node"].layers, {2: 4}, "...wearing the warrior kit, layer class 2 id 4 (unit-anim.md)")
			t.eq(int(u["node"].stand_bank), MainScript.BANK_BRAVE_STAND, "...on the shared body's stand bank")
		t.eq(String(u["kind"]), "brave", "...render class 'brave' (follower_kind), whatever his profession")
		t.eq(int(u["state"]), Person.idle_state(WARRIOR), "...in the warrior's idle state")
		t.check((int(u["flags"]) & Buildings.FLAG_IN_BUILDING) == 0 and not u.has("to_hut")
			and not u.has("queued_at"), "...outside, with no walk-in and no queue place")
		t.check(int(u["max_health"]) > 0 and int(u["health"]) == int(u["max_health"]),
			"...at full health from his own type's roll")
		var fpt: Vector2i = b3.side_markers(b3.items[1])[1]
		t.eq(Vector2i(int(u["px"]), int(u["py"])), fpt,
			"...created at the FRONT point, SHAPES +4/+5 inside the footprint (0x405dc7)")
		t.check(bool(u.get("ordered", false)), "...walking: the batch's MOVE, not standing in the doorway")
		t.eq(Vector2i(int(u.get("ox", -1)), int(u.get("oy", -1))), out_cell,
			"...to one cell along the door's wall (door + 0x200 at angle + 0x200, 0x405f00)")
	t.check(bool(ins[0].get("dead", false)) and bool(ins[1].get("dead", false)),
		"the two braves who went in are gone from the roster")
	t.eq(int(b3.items[1]["occupants"]), 0, "...and from the hut")
	# Orderable: a walk order takes.
	var w: Dictionary = m.units[0]
	m._order_unit(w, gx + 6, gy, false)
	t.check(bool(w.get("ordered", false)), "a trained warrior takes a walk order")
	for u in m.units:
		if u["node"] != null and is_instance_valid(u["node"]):
			u["node"].free()
	m.units = []
	m.units_root.free()
	m.free()


# A WARRIOR HUT ON LEVEL 2, PLAYED (2026-10-23): "teleported into it", "queued
# outside and ran off", "two warriors spawned outside instantly", "I can send
# warriors back in". trainer_placeholder.md §9. Each block names the engine
# address it holds ours to.
func _door_walks(t, Buildings, c) -> void:
	var MainScript = load("res://Main.gd")
	var People = load("res://sim/People.gd")
	var IdleSim = load("res://sim/Idle.gd")
	var EngineWalk = load("res://sim/EngineWalk.gd")
	var m = MainScript.new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	var b = _trainer(Buildings, c, 7)
	m.buildings = b
	m.units = []
	var dc: Vector2i = b.door_cell(b.items[1])
	var du: Vector2i = b.door_units(b.items[1])
	var fp = b.door_point(b.items[1], "front_grid")
	t.check(dc.x >= 0 and fp != null, "the warrior hut has a door and a front point")

	# --- 9.1 Sub 1's parity is +0x2e & 1 alone (0x43494e). `phase` moves by
	# one a person turn and the game turn by one too: over two consecutive
	# turns he must take the test exactly once. (phase + game_turns never
	# changes parity, so a walker whose sum started odd never queued en route.)
	for _i in range(5):
		b.enter(1, 0, _person(BRAVE))
	var walker := {"gx": dc.x + 2, "gy": dc.y, "subtype": BRAVE, "owner": 0,
		"kind": "brave", "flags": 0, "to_hut": 1}
	var took := 0
	for k in range(2):
		walker["phase"] = 5 + k
		m.turn_clock.game_turns = 10 + k
		if m._arrival_queue_check(walker, 1, b.items[1]):
			took += 1
	t.eq(took, 1, "full, 2 cells out: over two consecutive turns he queues on the even one (+0x2e & 1)")

	# --- 9.2 A queued man is command 8 at sub 3, not idle (0x434ab6). ---------
	var idle = IdleSim.new()
	var ppl = People.new(c)
	var q: Dictionary = ppl.spawn(BRAVE, 0, dc.x + 2, dc.y)
	q["node"] = true
	t.check(idle.eligible(q), "a jobless brave is idle-eligible")
	b.queue_join(1, q)
	t.check(not idle.eligible(q), "...in a trainer's door queue he is not: Idle cannot walk him off")

	# --- 9.3 The admitted head goes straight to sub 4 (sub 7, 0x434db4):
	# a queue still standing behind him does not re-queue him at the door.
	var b2 = _trainer(Buildings, c, 7)
	m.buildings = b2
	for _i in range(5):
		b2.enter(1, 0, _person(BRAVE))
	var n1 := Node3D.new()
	var n2 := Node3D.new()
	var head := {"node": n1, "gx": dc.x + 2, "gy": dc.y, "fx": float(dc.x + 2), "fy": float(dc.y),
		"subtype": BRAVE, "owner": 0, "kind": "brave", "flags": 0}
	var back := {"node": n2, "gx": dc.x + 2, "gy": dc.y + 1, "fx": float(dc.x + 2), "fy": float(dc.y + 1),
		"subtype": BRAVE, "owner": 0, "kind": "brave", "flags": 0}
	m.units = [head, back]
	b2.queue_join(1, head)
	b2.queue_join(1, back)
	b2.leave(1)
	m._trainer_queue_turn()
	t.eq(int(head.get("admitted", 0)), 1, "the head is admitted and walks to the door (sub 6)")
	t.eq(int(b2.items[1]["occupants"]), 4, "...he is not inside from where he queued")
	head["gx"] = dc.x
	head["gy"] = dc.y
	head["ox"] = dc.x
	head["oy"] = dc.y
	m._step_order(head)
	t.check((int(head["flags"]) & Buildings.FLAG_IN_BUILDING) != 0,
		"...at the door he goes in although another man still queues (no sub-1 test for him)")
	var left: Array = b2.queue_of(b2.items[1])
	t.check(left.size() == 1 and is_same(left[0], back), "...and the man behind keeps his place")
	m.units = []
	n1.free()
	n2.free()

	# --- 9.4 The arrival box is round the door POINT (0x434a07: < 0x70 on
	# both axes), and the way in is a straight walk to the FRONT point before
	# the entry (sub 4 -> 5, 0x434bfc / 0x434d34). On the engine walker.
	var b3 = _trainer(Buildings, c, 7)
	m.buildings = b3
	m.people = People.new(c)
	var n3 := Node3D.new()
	var u: Dictionary = m.people.spawn(BRAVE, 0, dc.x, dc.y)
	u.merge({"node": n3, "kind": "brave", "fx": float(dc.x), "fy": float(dc.y), "t": 1.0}, true)
	m.units = [u]
	u["to_hut"] = 1
	u["ordered"] = true
	u["ox"] = dc.x
	u["oy"] = dc.y
	u["hx"] = dc.x
	u["hy"] = dc.y
	# Put him on the door CELL but 0xc0 off the door point on x.
	u["px"] = (du.x + 0xc0) & 0xffff
	u["py"] = du.y
	m._step_order(u)
	t.eq(int(b3.items[1]["occupants"]), 0, "on the door cell but 0xc0 from the door point: not in yet")
	t.check(bool(u.get("ew", false)) and u.get("ew_goal") == du,
		"...he walks to the door point first (command 8's goal +0x4f = FUN_004044b0)")
	# Arrived at the point: sub 4 counts him and aims him at the front point.
	EngineWalk.finish(m.people, u, dc)
	u["px"] = du.x
	u["py"] = du.y
	m._step_order(u)
	var fu := Vector2i(int(round((fp as Vector2).x * 512.0)) & 0xffff,
		int(round((fp as Vector2).y * 512.0)) & 0xffff)
	t.eq(int(b3.items[1]["occupants"]), 0, "at the door point: still not inside")
	t.eq(int(b3.items[1]["entries"]), 1, "...the walk-in is counted here (sub 4, +0xad)")
	t.check(u.has("walk_in") and bool(u.get("ew", false)) and u.get("ew_goal") == fu,
		"...and he walks STRAIGHT to the front point (FUN_00404420, FUN_004e9dd0)")
	t.check((u.get("path", [1]) as Array).is_empty(), "...with no route (no planner on the way in)")
	var fc := Vector2i(int(floor((fp as Vector2).x)), int(floor((fp as Vector2).y)))
	EngineWalk.finish(m.people, u, fc)
	m._step_order(u)
	t.check((int(u["flags"]) & Buildings.FLAG_IN_BUILDING) != 0 and int(b3.items[1]["occupants"]) == 1,
		"...at the front point the entry runs (FUN_00407150): in")
	t.eq(int(b3.items[1]["entries"]), 1, "...counted once")
	m.units = []
	if is_instance_valid(n3):
		n3.free()

	# --- 9.4b FULL AT THE FRONT POINT (0x434bd8 at sub 5): a 0x800 type
	# (trainer) goes to sub 8, back to the door and its queue; any other
	# building ENDS the command where he stands (0x43511f) - the no-command
	# tail walks him out (Idle.idle_door_cell) - with no door walk of ours.
	for ty in [7, 1]:
		var b4 = _trainer(Buildings, c, ty)
		m.buildings = b4
		var n4 := Node3D.new()
		var u4: Dictionary = m.people.spawn(BRAVE, 0, dc.x, dc.y)
		u4.merge({"node": n4, "kind": "brave", "fx": float(dc.x), "fy": float(dc.y), "t": 1.0}, true)
		m.units = [u4]
		u4["to_hut"] = 1
		u4["ordered"] = true
		u4["ox"] = dc.x
		u4["oy"] = dc.y
		u4["px"] = du.x
		u4["py"] = du.y
		m._step_order(u4)
		t.check(u4.has("walk_in"), "type %d: at the door point he walks in (sub 4)" % ty)
		b4.items[1]["occupants"] = 5                  # filled meanwhile
		EngineWalk.finish(m.people, u4, fc)
		m._step_order(u4)
		t.eq(int(b4.items[1]["occupants"]), 5, "type %d: full at the front point, not admitted" % ty)
		if ty == 7:
			t.check(int(u4.get("queue_for", 0)) == 1 and bool(u4.get("ordered", false)),
				"a trainer: back to the door and into its queue (sub 8)")
		else:
			t.check(not bool(u4.get("ordered", false)) and not u4.has("queue_for")
					and not u4.has("door_walk"),
				"a hut: the command ends where he stands, no walk of ours to the door")
		m.units = []
		if is_instance_valid(n4):
			n4.free()
	m.buildings = b3

	# --- 9.5 A warrior may be ordered into the warrior hut (DECODED: the
	# chooser offers command 8 to any of 2..7 over an own building, 0x437c42,
	# and neither the validator 0x4384d9, the executor's sub 0 (only a vehicle
	# yard's subtype mask 0x5a7e48, 0x4346d9) nor the entry 0x407150 tests the
	# trained type). Inside he is a placeholder: no CONV, no training.
	t.eq(m._choose_action(MainScript.F_BUILDING | MainScript.F_OWN, 1 << WARRIOR), 8,
		"warriors selected, own warrior hut under the pointer: the cursor offers ENTER (8)")
	var b5 = _trainer(Buildings, c, 7)
	var w5 := _person(WARRIOR)
	t.check(b5.enter(1, 0, w5), "the entry admits the warrior")
	b5.items[1]["age"] = 1
	b5._train_turn(b5.items[1], {})
	t.check(not bool(b5.items[1]["train_active"]),
		"...and he trains nothing: the CONV sum skips the trained type (0x4072d1)")
	m.people = null
	m.free()


# THE DOOR CELL ON A FOOTPRINT'S EDGE ROW (the playtester, level 2, 2026-10-23: "5 went
# in and 3 more followed, then came out but stood in the doorway, a bit
# stuck"; then every trained warrior ordered away: "can't get there").
# trainer_placeholder.md 9.8. On facings 2/3 the door point lies on the 4x4
# footprint's edge row but OFF its 3x3 marker; the planner's wall is the 0x200
# obstruction bit (`cellp[+1] & 2`), which FUN_00403a00 stamps on the marker
# cells only. Ours walled the whole footprint, so the queue and the batch -
# both standing on the door cell - could be routed nowhere.
func _door_queue_routes(t, Buildings, c) -> void:
	if not FileAccess.file_exists("res://gamedata/sprites.json") \
			or not FileAccess.file_exists("res://gamedata/animations.json"):
		t.skipped += 1
		print("  SKIP: no converted sprites/animations")
		return
	var atlas = load("res://render/SpriteAtlas.gd").new()
	var anim = load("res://render/UnitAnimation.gd").new()
	if not atlas.load_atlas() or not anim.load_animations():
		t.check(false, "atlas and animations load")
		return
	var MainScript = load("res://Main.gd")
	var People = load("res://sim/People.gd")
	var IdleSim = load("res://sim/Idle.gd")
	var CGT = load("res://sim/CantGetThere.gd")
	var EngineWalk = load("res://sim/EngineWalk.gd")

	# --- Every facing: a brave on the door cell ordered 10 cells away, to each
	# side, gets a route (the planner may start where he stands, or from the
	# door when that cell is an obstruction cell, FUN_004e9e80 0x4e9fe3).
	var edge_doors := 0
	for ang in [0, 0x200, 0x400, 0x600]:
		var m = MainScript.new()
		m.world = PopWorld.new()
		for y in range(128):
			for x in range(128):
				m.world.set_alt(x, y, 200)
		m.people = People.new(c)
		m.planner = m._make_planner()
		m._wire_cant_get_there()
		var b = Buildings.new(c)
		b.register(1, "obj141", 64, 64, ang, 7, 0)
		b.set_capacity(1, 5)
		m.buildings = b
		m.units = []
		var bb: Dictionary = b.items[1]
		var dc: Vector2i = b.door_cell(bb)
		if dc in bb["cells"] and not b.blocks_cell(dc.x, dc.y):
			edge_doors += 1
		for goal in [Vector2i(54, 64), Vector2i(74, 64), Vector2i(64, 54), Vector2i(64, 74)]:
			var u: Dictionary = m.people.spawn(BRAVE, 0, dc.x, dc.y)
			u.merge({"kind": "brave", "hx": dc.x, "hy": dc.y, "t": 1.0, "tx": dc.x, "ty": dc.y,
				"pause": 0.0, "phase": 0}, true)
			u["player_order"] = true
			m._order_unit(u, goal.x, goal.y, false)
			t.check(int(u["state"]) != CGT.STATE and not (u.get("path", []) as Array).is_empty(),
				"facing %d: from the door cell %s to %s there is a route, not can't-get-there (state %d)"
					% [ang >> 9, dc, goal, int(u["state"])])
		m.people = null
		m.free()
	t.eq(edge_doors, 2, "the warrior hut's door cell is a footprint cell off the marker on facings 2 and 3")

	# --- The played sequence on facing 3 (the playtester's hut: door to +x). ---------
	var m = MainScript.new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	m.people = People.new(c)
	m.planner = m._make_planner()
	m._wire_cant_get_there()
	var b = Buildings.new(c)
	b.register(1, "obj141", 64, 64, 0x600, 7, 0)
	b.set_capacity(1, 5)
	m.buildings = b
	m.idle_sim = IdleSim.new()
	m.idle_sim.people = m.people
	m.idle_sim.world = m.world
	m.idle_sim.buildings = b
	m.atlas = atlas
	m.unit_anim = anim
	m.units_root = Node3D.new()
	m.units = []
	var bb: Dictionary = b.items[1]
	var dc: Vector2i = b.door_cell(bb)
	# 8 sent: five walk in (sub 4's count, then the entry) and fill it.
	for _i in range(5):
		var p: Dictionary = m.people.spawn(BRAVE, 0, 64, 64)
		t.check(b.walk_in_start(1) and b.enter(1, 0, p), "one of the first five walks in")
	# Three more, two cells out from the door on an even turn: they queue there
	# (sub 1, 0x434986: full) and hold that spot (OURS: no FUN_00409710 walk).
	var nodes: Array = []
	var queued: Array = []
	for k in range(3):
		var n := Node3D.new()
		nodes.append(n)
		# Rows dc.y..dc.y+2, all on the door's side of y = 0x8000: the
		# window is |s16 - s16| (0x434999), so a man at row 63 with the door
		# at 64.4 is 65 088 units "away" and decides nothing.
		var at := Vector2i(dc.x + 2, dc.y + k)
		var q: Dictionary = m.people.spawn(BRAVE, 0, at.x, at.y)
		q.merge({"node": n, "kind": "brave", "fx": float(at.x), "fy": float(at.y), "t": 1.0,
			"tx": at.x, "ty": at.y, "hx": at.x, "hy": at.y, "pause": 0.0, "phase": 0,
			"to_hut": 1, "ordered": true, "ox": dc.x, "oy": dc.y}, true)
		m.units.append(q)
		t.check(m._arrival_queue_check(q, 1, bb), "brave %d of the last three queues two cells out" % (k + 6))
		t.eq(Vector2i(int(q.gx), int(q.gy)), at, "...where the decision fired")
		queued.append(q)
	t.eq(b.queue_of(bb).size(), 3, "5 in, 3 in the door queue")
	# The batch: five warriors at the door, walking out one cell along the wall.
	m._finish_training({"id": 1, "into": WARRIOR, "count": 5, "braves": 0,
		"gx": 64, "gy": 64, "owner": 0, "price": 17500})
	var warriors: Array = []
	for u in m.units:
		if int(u.get("subtype", 0)) == WARRIOR:
			warriors.append(u)
	t.eq(warriors.size(), 5, "the batch puts five warriors on the map")
	t.eq(int(bb["occupants"]), 0, "...and the hut is empty")
	# The batch took hundreds of turns; the walk-in counter has aged out
	# through the building think's rule (0x40335f..0x40339c) meanwhile.
	for age in range(1, 200):
		var r: Array = Buildings.walk_ins_aged(int(bb["entries"]), int(bb["entries_timer"]),
			bool(bb["entries_flag"]), age)
		bb["entries"] = r[0]
		bb["entries_timer"] = r[1]
		bb["entries_flag"] = r[2]
	t.eq(int(bb["entries"]), 0, "...and the walk-in count has run out")
	for w in warriors:
		t.check(bool(w.get("ordered", false)) and int(w["state"]) != CGT.STATE,
			"a warrior walks out (the batch's MOVE), not can't-get-there")
	# A trained warrior, ordered 10 cells away, gets a route and walks.
	var w0: Dictionary = warriors[0]
	var fq: Vector2i = b.side_markers(bb)[1]
	t.eq(Vector2i(int(w0.gx), int(w0.gy)), Vector2i((fq.x >> 9) & 127, (fq.y >> 9) & 127),
		"the warrior starts on the front point's cell, inside (0x405dc7)")
	w0["player_order"] = true
	m._order_unit(w0, dc.x - 12, dc.y, false)
	t.check(int(w0["state"]) != CGT.STATE and bool(w0.get("ordered", false))
		and not (w0.get("path", []) as Array).is_empty(),
		"...ordered 10+ cells away round the hut: a route, not can't-get-there")
	# The queue is admitted one at a time as the door quietens (sub 3, +0xab).
	var entered := 0
	for k in range(3):
		bb["door_busy"] = 0                  # the 16-turn count, run out (0x4032e0)
		m._trainer_queue_turn()
		var head: Dictionary = queued[k]
		t.eq(int(head.get("admitted", 0)), 1, "queue head %d is admitted (sub 3 -> 6)" % k)
		t.check(int(head["state"]) != CGT.STATE, "...and walks back to the door, not can't-get-there")
		# At the door: sub 7 -> 4 -> the entry (no engine walker in this rig).
		t.eq(Vector2i(int(head.get("ox", -1)), int(head.get("oy", -1))), dc,
			"...his walk is to the door cell")
		# He arrives where the engine walk stops: inside sub 1's 0x70 box round
		# the door POINT (EngineWalk.finish keeps that point in fx/fy).
		var dpu: Vector2i = b.door_units(bb)
		m.people.move_to(head, dc.x, dc.y)
		head.merge({"tx": dc.x, "ty": dc.y, "fx": float(dpu.x - 256) / 512.0,
			"fy": float(dpu.y - 256) / 512.0, "t": 1.0}, true)
		m._step_order(head)
		t.eq(int(bb["entries"]), k + 1, "...counted as a walk-in at the door (sub 4, +0xad)")
		# Sub 5: the straight walk to the front point, then the entry.
		if head.has("walk_in"):
			var fc := Vector2i(int(head["ox"]), int(head["oy"]))
			EngineWalk.finish(m.people, head, fc)
			m.people.move_to(head, fc.x, fc.y)
			m._step_order(head)
		if (int(head["flags"]) & Buildings.FLAG_IN_BUILDING) != 0:
			entered += 1
	t.eq(entered, 3, "all three queued braves walk in")
	t.eq(int(bb["occupants"]), 3, "...three inside")
	bb["age"] = 1
	bb["train_paid"] = 0xffff
	b.events.clear()
	b._train_turn(bb, {})
	var made := 0
	for e in b.events:
		if String(e.get("kind", "")) == "trained":
			made = int(e.get("count", 0))
	t.eq(made, 3, "...and they train: a batch of three")
	for u in m.units:
		if u.get("node") is Node and is_instance_valid(u["node"]) and not (u["node"] in nodes):
			u["node"].free()
	for n in nodes:
		if is_instance_valid(n):
			n.free()
	m.units = []
	m.units_root.free()
	m.people = null
	m.free()


# §8.1: ONE AT A TIME. The constant loader's last step (0x49c50b, popTB
# 0x41eebb) sets every trainer's capacity to CONV of what it trains — 1 after
# constant.dat — so with the REAL table five braves sent together are one inside
# and four queued, and every training period converts and lets out exactly one.
# The perturbation runs the same sequence at the compiled capacity 5, the
# reading this replaced, and must give one batch of five instead.
func _five_sent(t, Buildings, c, cap: int) -> Array:
	var b = Buildings.new(c)
	b.register(1, "obj141", 64, 64, 0, 7, 0)
	b.set_capacity(1, cap)
	var counts: Array = []
	var queued := 0
	for _i in range(5):
		var p := _person(BRAVE)
		if b.arrival_queues(1):
			b.queue_join(1, p)
			queued += 1
		elif b.walk_in_start(1):
			b.enter(1, 0, p)
	counts.append(queued)
	for _period in range(8):
		if int(b.items[1]["occupants"]) == 0 and b.queue_of(b.items[1]).is_empty():
			break
		b.items[1]["age"] = 1
		b.items[1]["train_paid"] = 0xffff
		b.events.clear()
		b._train_turn(b.items[1], {})
		for e in b.events:
			if String(e.get("kind", "")) == "trained":
				counts.append(int(e.get("count", 0)))
				b.remove_non_type(1, WARRIOR)
		# the queue head walks in (sub 3 -> 6 -> 7 -> 4): quiet door, room
		b.items[1]["door_busy"] = 0
		b.items[1]["entries"] = 0
		var h = b.queue_admit(1)
		if h != null and b.walk_in_start(1):
			b.enter(1, 0, h)
	return counts


func _one_at_a_time(t, Buildings, c) -> void:
	var types = Buildings.new(c).types
	for ty in TRAINERS:
		t.eq(types.capacity(ty), 1,
			"trainer %d holds ONE: capacity = CONV of its trained type (loader 0x49c50b)" % ty)
		t.eq(types.geti(ty, "capacity_compiled", -1), 5,
			"...over a compiled +0x20 of 5 that never runs")
	var real := _five_sent(t, Buildings, c, types.capacity(7))
	t.eq(real, [4, 1, 1, 1, 1, 1],
		"five braves sent: four queue, then five periods each train ONE (retail: one at a time)")
	var price_one: int = Buildings.new(c).train_price(WARRIOR, 0, 1)
	var b = Buildings.new(c)
	b.register(1, "obj141", 64, 64, 0, 7, 0)
	b.set_capacity(1, types.capacity(7))
	b.enter(1, 0, _person(BRAVE))
	b.items[1]["age"] = 1
	b._train_turn(b.items[1], {})
	t.eq(int(b.items[1]["train_price"]), price_one, "...each period priced for one (n = 1)")
	# The shaman alone inside fills a trainer, so a brave sent QUEUES — the
	# placeholder rule then puts her out (§2, the 2026-10-22 observation).
	var s = Buildings.new(c)
	s.register(1, "obj141", 64, 64, 0, 5, 0)
	s.set_capacity(1, types.capacity(5))
	s.enter(1, 0, _person(SHAMAN))
	t.check(s.arrival_queues(1), "the shaman alone fills a Temple: the arriving brave queues")
	# PERTURBATION: the compiled capacity batches all five.
	var compiled := _five_sent(t, Buildings, c, 5)
	t.eq(compiled, [0, 5], "PERTURBATION: at the compiled capacity 5 all five train in one batch")
