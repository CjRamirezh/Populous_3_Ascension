extends RefCounted
#
# The guard order and the attack sub-states, STAGED on a flat world (combat.md
# §21; the fixture consumers are in guard_tests.gd). A tiny rig runs the real
# People / GuardOrder / PersonCommands / Combat modules with a one-cell-a-turn
# walker standing in for Main's.

const GuardOrder = preload("res://sim/GuardOrder.gd")
const AttackStates = preload("res://sim/AttackStates.gd")
const SpellRange = preload("res://sim/SpellRange.gd")
const PopWorld = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Combat = preload("res://sim/Combat.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const Constants = preload("res://sim/GameConstants.gd")
const Spy = preload("res://sim/Spy.gd")
const DrumAlarm = preload("res://sim/DrumAlarm.gd")


class FakeConstruction extends RefCounted:
	var plans := {}

	func cancel(id: int) -> void:
		plans.erase(id)


class Rig extends RefCounted:
	var w
	var ppl
	var cb
	var pc
	var go
	var turns := 0

	func _init() -> void:
		var c := Constants.new()
		c.load_file()
		w = PopWorld.new()
		for i in range(PopWorld.CELLS):
			w.alt[i] = 100
		ppl = People.new(c)
		cb = Combat.new(ppl, w, c)
		pc = PersonCommands.new()
		pc.people = ppl
		pc.world = w
		go = GuardOrder.new()
		go.people = ppl
		go.world = w
		go.combat = cb
		go.walkable = func(_cx: int, _cy: int) -> bool: return true
		pc.guard = go
		var walker := func(p, cell: Vector2i) -> void:
			p["_goal"] = cell
			p["ox"] = cell.x                 # Main._order_unit's destination cell
			p["oy"] = cell.y
			p["ordered"] = true
		pc.walk = walker
		go.walk = walker
		cb.states.walk = walker
		go.halt = func(p) -> void:
			p.erase("_goal")
			p["ordered"] = false

	func spawn(sub: int, owner: int, x: int, y: int) -> Dictionary:
		var p: Dictionary = ppl.spawn(sub, owner, x, y)
		p["stand"] = {"sub": 0}
		return p

	# One game turn: the people, the guard ring, the commands, combat, walking.
	func step() -> void:
		turns += 1
		ppl.turn(w)
		go.turn()
		var holders: Array = []
		for u in ppl.list:
			if PersonCommands.has_command(u):
				holders.append(u)
		pc.turn(holders)
		for e in cb.turn():
			if String(e["kind"]) == "walk":
				var wp: Dictionary = e["person"]
				wp["_goal"] = Vector2i(int(e["gx"]), int(e["gy"]))
				wp["ox"] = int(e["gx"])
				wp["oy"] = int(e["gy"])
				wp["ordered"] = true
		for u in ppl.list:
			if int(u.get("fight", 0)) != 0:
				u["ordered"] = false
				u.erase("_goal")
				continue
			var g = u.get("_goal")
			if g == null or not bool(u.get("ordered", false)):
				continue
			var dx: int = PopWorld.wrap_delta(int(u["gx"]), g.x)
			var dy: int = PopWorld.wrap_delta(int(u["gy"]), g.y)
			if dx == 0 and dy == 0:
				u["ordered"] = false
				u.erase("_goal")
				continue
			u.erase("px")
			u.erase("py")
			ppl.move_to(u, PopWorld.wrapc(int(u["gx"]) + signi(dx)),
				PopWorld.wrapc(int(u["gy"]) + signi(dy)))

	func run(n: int) -> void:
		for _i in range(n):
			step()


static func _cmd(p: Dictionary) -> Dictionary:
	return (p["cmds"] as Array)[0]


func run(t) -> void:
	_guard(t)
	_arma_charge(t)
	_leash(t)
	_ignored(t)
	_disguise(t)
	_late_comer(t)
	_scan_late_comer(t)
	_redo_pick(t)
	_melee_hand_off(t)
	_plan(t)
	_alarm(t)


# --- a guard order walks in, fights, returns to its slot -------------------------

func _guard(t) -> void:
	var r := Rig.new()
	var guard: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, 44, 50)
	var foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 52, 50)
	var forced: Dictionary = r.go.order(r.pc, guard, Vector2i(50, 50), 14, 14, false)
	t.eq([int(forced["r8"]), int(forced["r9"])], [6, 6], "an order's +8/+9 are forced to 6 outside Armageddon")
	var arma := GuardOrder.new_command(Vector2i(50, 50), 14, 14, true)
	t.eq([int(arma["r8"]), int(arma["r9"])], [14, 14], "...but Armageddon's 14 stands")
	r.step()
	var sub := int(guard["atk"]["sub"]) if guard.has("atk") else -1
	t.check(sub in [1, 2, 6], "the order STARTS as an attack: the first turn picks the enemy in the square (sub-state %d)" % sub)
	# The marker is made by the order's START (FUN_00432df0's 0xb arm,
	# 0x4330a8..0x43310c), not by the handler's later sub-states, so the ring can
	# count him the turn sub 0 hands over (rng_parity.md §3.4).
	t.check(r.go.markers.size() == 1, "...and the order's start has made its marker")
	var fought := false
	for _i in range(900):
		r.step()
		if int(guard.get("fight", 0)) != 0:
			fought = true
		if fought and int(guard.get("fight", 0)) == 0 and int(foe["health"]) <= 0:
			break
	t.check(fought, "the guard fought the enemy")
	t.check(int(foe["health"]) <= 0 or bool(foe.get("dead", false)), "...and the enemy is down")
	r.run(80)
	var h := _cmd(guard)
	t.check(not r.go.markers.is_empty(), "afterwards the marker exists")
	t.check(int(h["gsub"]) in [1, 2, 3], "...the guard is on the ring (sub-state %d)" % int(h["gsub"]))
	if not r.go.markers.is_empty():
		var m: Dictionary = r.go.markers.values()[0]
		var slots: Array = m["slots"]
		t.eq(slots.size(), 1, "one guard, one ring slot")
		if slots.size() == 1:
			var sp: Vector2i = slots[0]
			t.eq(Vector2i(int(guard["gx"]), int(guard["gy"])), Vector2i(sp.x >> 9, sp.y >> 9),
				"...and he stands on the cell of his slot")
	t.check(not guard.has("atk"), "the attack machine is gone")


# Armageddon Phase C: the charge IS a guard order {0xb, centre, 14, 14}.
func _arma_charge(t) -> void:
	const Arma := preload("res://sim/Armageddon.gd")
	var r := Rig.new()
	var A = Arma.new()
	A.people = r.ppl
	A.player_count = 2
	A.x = 50 * 512 + 256
	A.y = 50 * 512 + 256
	A.active = true
	A.scan_off = true
	r.cb.arma = A
	A.order_guard = func(p: Dictionary, cell: Vector2i, r8: int, r9: int, arma: bool) -> void:
		r.go.order(r.pc, p, cell, r8, r9, arma)
	var mine: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, 44, 50)
	var shaman: Dictionary = r.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 44, 52)
	var foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 56, 50)
	foe["health"] = 600
	foe["max_health"] = 600
	A._charge()
	t.check(PersonCommands.has_command(mine), "the charged warrior holds a command")
	var h := _cmd(mine)
	t.eq([int(h["type"]), h["cell"], int(h["r8"]), int(h["r9"])], [0xb, Vector2i(50, 50), 14, 14],
		"...a 0xb at the centre with the Armageddon area bytes 14, 14")
	t.check(not PersonCommands.has_command(shaman), "the shaman is not charged")
	var fought := false
	for _i in range(900):
		r.step()
		if int(mine.get("fight", 0)) != 0:
			fought = true
		if fought and (int(foe["health"]) <= 0 or bool(foe.get("dead", false))):
			break
	t.check(fought, "the charge fights through the guard order's attack, with the ordinary scan off")
	t.check(int(foe["health"]) <= 0 or bool(foe.get("dead", false)),
		"...an enemy 6 cells from the centre, outside any ordinary guard square, goes down")


func _leash(t) -> void:
	var r := Rig.new()
	var guard: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	r.go.order(r.pc, guard, Vector2i(50, 50))
	r.run(30)
	t.check(int(_cmd(guard)["gsub"]) in [2, 3], "on station after the walk in")
	# Dragged six cells away: beyond the 9x9 ring window and the 4-cell leash —
	# on the turn before the 16-turn leash clock (+0x2e & 0xf) comes round.
	while ((int(guard["phase"]) + 1) & 0xf) != 0:
		r.step()
	r.ppl.move_to(guard, 56, 50)
	guard.erase("px")
	guard.erase("py")
	var back := false
	for _i in range(60):
		r.step()
		if PopWorld.torus_dist(int(guard["gx"]), int(guard["gy"]), 50, 50) <= 2.0:
			back = true
			break
	t.check(back, "the leash plans a route back to the marker (back after %d turns)" % r.turns)


func _ignored(t) -> void:
	var r := Rig.new()
	var guard: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	var foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 56, 50)
	r.go.order(r.pc, guard, Vector2i(50, 50))
	r.run(80)
	t.eq(int(guard.get("fight", 0)), 0, "an enemy six cells from the marker (in neither 7x7) is ignored")
	t.check(int(foe["health"]) > 0, "...and untouched")
	var r2 := Rig.new()
	var g2: Dictionary = r2.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	r2.go.order(r2.pc, g2, Vector2i(50, 50))
	r2.run(30)
	var f2: Dictionary = r2.spawn(Person.M_PERSON_BRAVE, 1, 53, 50)
	var raised := false
	var engaged := false
	for _i in range(40):
		r2.step()
		for m in r2.go.markers.values():
			if int(m["flag"]) != 0:
				raised = true
		if g2.has("atk") or int(g2.get("fight", 0)) != 0:
			engaged = true
	t.check(raised and f2 != null, "an enemy inside the 7x7 raises the marker's flag")
	t.check(engaged, "...and the standing guard drops into sub-state 0 and fights")


func _disguise(t) -> void:
	var r := Rig.new()
	var guard: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	r.go.order(r.pc, guard, Vector2i(50, 50))
	r.run(10)
	var m: Dictionary = r.go.markers.values()[0]
	var spy: Dictionary = r.spawn(Spy.SPY, 1, 52, 50)
	t.eq(r.go.marker_search(m), 1, "an enemy spy in the square raises the marker")
	Spy.disguise(spy, 0, 0)
	t.eq(r.go.marker_search(m), 0, "...a disguised one passing for the owner's tribe does not")
	Spy.unmask(spy)
	spy["flags2"] = int(spy.get("flags2", 0)) | Person.FLAG2_INVISIBLE
	t.eq(r.go.marker_search(m), 0, "...nor does an invisible one")


# --- a full melee's late-comer ----------------------------------------------------

func _late_comer(t) -> void:
	var r := Rig.new()
	var a: Array = []
	for i in range(3):
		a.append(r.spawn(Person.M_PERSON_BRAVE, 0, 50 + i, 50))
	var b0: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 51, 52)
	var f = r.cb.create_melee(a[0], b0)
	for q in [a[1], a[2]]:
		r.cb.join_melee(f, q)
	# The engine splits any melee with two or more on BOTH sides, so a melee
	# is 1 against up to 3 — and "full" for the three's tribe.
	t.eq(int(f["count"]), 4, "a full melee for owner 0: three of his, one of theirs")
	for q in a + [b0]:
		q["health"] = 100000
		q["max_health"] = 100000
	var late: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 57, 53)
	r.go.order(r.pc, late, Vector2i(52, 51))
	var waited := false
	var spot_ok := false
	for _i in range(160):
		r.step()
		var s = late.get("atk")
		if s != null and int(s["sub"]) == 1 and int(s["a8"]) in [AttackStates.A_SHUFFLE, AttackStates.A_SHUFFLE_AWAY]:
			waited = true
			var sp: Vector2i = s["spot"]
			spot_ok = absi(SpellRange.distance(sp.x, sp.y, int(f["x"]), int(f["y"])) - 0x1c0) <= 2
			break
	t.check(waited, "a late-comer to a full melee ends up shuffling at a waiting spot")
	t.check(spot_ok, "...which is 0x1c0 from the melee's centre")
	t.eq(int(late.get("fight", 0)), 0, "...and is not in the fight")
	# One of his tribe leaves: the head count changes and he joins.
	var gone: Dictionary = a[2]
	for i in range(6):
		if is_same(f["slots"][i], gone):
			f["slots"][i] = null
	f["count"] = int(f["count"]) - 1
	gone["fight"] = 0
	gone["state"] = Person.STATE_IDLE
	# ...and walks far off: standing idle beside it, his own scan would find
	# the melee (the search's melee arm, combat.md §4.2) and take the slot back.
	gone.erase("px")
	gone.erase("py")
	r.ppl.move_to(gone, 90, 90)
	var joined := false
	for _i in range(80):
		r.step()
		if int(late.get("fight", 0)) == int(f["id"]):
			joined = true
			break
	t.check(joined, "when the head count changes he retries and joins (turn %d)" % r.turns)


# --- standing on an enemy plan for 18 turns deletes it ------------------------------

func _plan(t) -> void:
	for ghost in [false, true]:
		var r := Rig.new()
		var fc := FakeConstruction.new()
		fc.plans[5] = {"id": 5, "subtype": 1, "owner": 1, "gx": 33, "gy": 30,
			"cells": [Vector2i(33, 30)]}
		r.cb.construction = fc
		r.cb.states.construction = fc
		var brave: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 31, 30)
		if ghost:
			brave["flags2"] = int(brave.get("flags2", 0)) | Person.FLAG2_GHOST
		var on := -1
		var gone := -1
		for _i in range(200):
			r.step()
			if on < 0 and int(brave["gx"]) == 33 and int(brave["gy"]) == 30 \
					and brave.has("atk") and int(brave["atk"]["sub"]) == 5:
				on = r.turns
			if gone < 0 and fc.plans.is_empty():
				gone = r.turns
				break
		if ghost:
			t.check(not fc.plans.is_empty() and on > 0, "a ghost stands on the plan and cannot delete it")
		else:
			t.check(on > 0, "he walks onto the enemy plan (sub-state 5)")
			t.check(gone > 0 and gone - on >= 17 and gone - on <= 19,
				"...and 18 turns on it deletes it (stood from %d, gone at %d)" % [on, gone])
			t.eq(r.cb.plans_deleted, 1, "...counted once")


# --- the drum-tower alarm (combat.md 22.12) ------------------------------------------

class FakeTowers extends RefCounted:
	var items := {}
	var types = null

	func building_on_cell(_x: int, _y: int) -> int:
		return -1

	func door_units(b: Dictionary) -> Vector2i:
		return Vector2i(int(b["gx"]) * 512 + 256, int(b["gy"]) * 512 + 256)


func _alarm(t) -> void:
	var r := Rig.new()
	var c := Constants.new()
	c.load_file()
	var guard: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, 50, 46)
	var order_b := Vector2i(50, 56)
	r.go.order(r.pc, guard, Vector2i(50, 46))
	r.pc.push(guard, GuardOrder.new_command(order_b))
	var lodger: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, 50, 50)
	var ft := FakeTowers.new()
	ft.items[1] = {"id": 1, "owner": 0, "subtype": 4, "gx": 50, "gy": 50, "z": 0, "lodgers": [lodger]}
	var da := DrumAlarm.new()
	da.buildings = ft
	da.people = r.ppl
	da.combat = r.cb
	da.world = r.w
	da.constants = c
	r.cb.states.special_done = func(p) -> void: r.go.special_done(p)
	r.run(60)
	# The legs end only on arrival (0x4328bc), so after 60 turns of walking
	# between A and B he holds whichever leg he is on; the alarm keeps it.
	var h0 := _cmd(guard)
	var h0_cell: Vector2i = h0["cell"]
	var other: Vector2i = order_b if h0_cell == Vector2i(50, 46) else Vector2i(50, 46)
	t.check(h0_cell == Vector2i(50, 46) or h0_cell == order_b,
		"(before the alarm) the guard holds one of his two patrol legs (%s)" % str(h0_cell))
	t.eq(da.sound(0).size(), 0, "no enemy in the square: the alarm is silent")
	var foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 55, 50)
	foe["health"] = 20
	var given: Array = da.sound(0)
	t.check(given.has(guard), "an enemy within R of a warrior-manned tower: the guard in the square is given the 0x13")
	t.check(guard.has("atk") and bool(guard["atk"].get("special", false)), "...in the special slot")
	t.eq(int(guard["atk"]["cmd"]["type"]), 0x13, "...a place attack")
	t.check(guard.has("atk_scan"), "...which his own order yields to")
	# S10: FUN_00436d00(p, cmd, -1) records +0x83 = his cell (0x436da2), and the
	# alarm then sets +0x14 |= 0x2000000 (0x40c37e), so a later special command
	# keeps it; FUN_0043d0e0 reads it when the special ends.
	var gcell := Vector2i(int(guard["px"]) >> 9 & 127, int(guard["py"]) >> 9 & 127) if guard.has("px") \
		else Vector2i(int(guard["gx"]), int(guard["gy"]))
	t.eq(guard.get("sp_home"), gcell, "S10: the special slot records his cell (+0x83)")
	t.check(bool(guard.get("sp_keep", false)), "S10: ...and the alarm sets the keep bit after it")
	var home0 = guard["sp_home"]
	var key := "px" if guard.has("px") else "gx"
	var dx := 3 * 512 if key == "px" else 3
	guard[key] = int(guard[key]) + dx
	r.cb.states.begin_special(guard, (guard["atk"]["cmd"] as Dictionary).duplicate())
	t.eq(guard["sp_home"], home0, "S10: a later special command does not overwrite it (0x436d72)")
	guard[key] = int(guard[key]) - dx
	var returns: Array = []
	r.cb.states.special_return = func(p, cell) -> void: returns.append([p, cell])
	t.eq(int(guard["atk"]["cmd"]["rx"]), 2 * 8 - 4, "...radius 2R - 4 with R = 8 (a warrior's DT_RADIUS, z = 0)")
	# A brave outside the square is not touched; a non-warrior tower is silent.
	lodger["subtype"] = Person.M_PERSON_BRAVE
	t.eq(da.sound(0).size(), 0, "a tower whose first occupant is not a warrior does not sound")
	lodger["subtype"] = Person.M_PERSON_WARRIOR
	var done_at := -1
	for _i in range(900):
		r.step()
		if not guard.has("atk_scan"):
			done_at = r.turns
			break
	t.check(done_at > 0, "the special command finishes (turn %d)" % done_at)
	t.eq(_cmd(guard)["cell"], other, "...and the guard has moved on to his NEXT marker")
	var mine := returns.filter(func(rr): return is_same(rr[0], guard))
	t.eq(mine.size(), 1, "S10: the guard's end runs FUN_0043d0e0 with the kept cell")
	if mine.size() == 1:
		t.eq(mine[0][1], home0, "S10: ...the cell he was called from")
	t.check(not guard.has("sp_home") and not guard.has("sp_keep"), "S10: ...and both are cleared (0x43d2c8)")
	var MainS = load("res://Main.gd")
	t.eq([MainS.special_return_command({}, 4, true), MainS.special_return_command({}, 2, false),
		MainS.special_return_command({}, 3, false), MainS.special_return_command({}, 1, true)],
		[8, 6, 0, 0], "S10: 8 for a finished building (subtypes 2..7), 6 for a site (braves only)")


# The same late-comer, but on the scan's own attack (a 0x15 whose target fights
# in a full melee) and on a clicked 0x1c: FUN_0051c3c0's kind 1 is sub-state 1
# for every command (combat.md §27.3), so he too waits at a spot and rejoins.
# Ours used to send these straight to `join_melee`, which refused the full
# melee and left him standing with no attack at all.
func _scan_late_comer(t) -> void:
	for ctype in [0x15, 0x1c]:
		var r := Rig.new()
		var a: Array = []
		for i in range(3):
			a.append(r.spawn(Person.M_PERSON_BRAVE, 0, 50 + i, 50))
		var b0: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 51, 52)
		var f = r.cb.create_melee(a[0], b0)
		for q in [a[1], a[2]]:
			r.cb.join_melee(f, q)
		for q in a + [b0]:
			q["health"] = 100000
			q["max_health"] = 100000
		var late: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 55, 53)
		late.erase("stand")
		late["attack"] = b0
		late["acmd"] = {"type": ctype, "flags": 0, "auto": ctype == 0x15, "first": false,
			"picked": true, "hx": 110, "hy": 106, "rx": 4, "ry": 4}
		var nm := "a scan 0x15" if ctype == 0x15 else "a clicked 0x1c"
		var waited := false
		for _i in range(160):
			r.step()
			var s = late.get("atk")
			if s != null and int(s["sub"]) == 1 \
					and int(s["a8"]) in [AttackStates.A_SHUFFLE, AttackStates.A_SHUFFLE_AWAY]:
				waited = true
				break
		t.check(waited, "%s at a man in a full melee: sub-state 1, shuffling at a waiting spot" % nm)
		t.eq(int(late.get("fight", 0)), 0, "...not in the fight")
		var gone: Dictionary = a[2]
		for i in range(6):
			if is_same(f["slots"][i], gone):
				f["slots"][i] = null
		f["count"] = int(f["count"]) - 1
		gone["fight"] = 0
		gone["state"] = Person.STATE_IDLE
		gone.erase("px")
		gone.erase("py")
		r.ppl.move_to(gone, 90, 90)
		var joined := false
		for _i in range(80):
			r.step()
			if int(late.get("fight", 0)) == int(f["id"]):
				joined = true
				break
		t.check(joined, "...and joins when the head count changes (turn %d)" % r.turns)


# A DROPPED 0x15 RE-PICKS (combat.md 27.8 item 1): the scan's command is not
# retired when its target is lost - sub-state 0 runs its first turn again and
# picks over the command's square. Ours used to end the attack and leave the
# next target to the idle scan. Also the routine's speed rolls (27.7): one at
# the close-in's entry, none while he walks, two on the re-pick's turn (the
# pick's FUN_00520300, then the new close-in's entry).
func _redo_pick(t) -> void:
	var r := Rig.new()
	var me: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	var e1: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 56, 50)
	var e2: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 51, 52)
	for q in [me, e1, e2]:
		q.erase("stand")
		q["health"] = 100000
		q["max_health"] = 100000
	# The enemies run no scan of their own (the scan gate's `+0x10 & 0x400`
	# mark, which no target test reads), so every roll counted is the attacker's.
	e1["airborne"] = true
	e2["airborne"] = true
	me["attack"] = e1
	me["acmd"] = {"type": 0x15, "flags": 0, "auto": true, "first": false, "picked": true,
		"hx": 100, "hy": 100, "rx": 8, "ry": 8}
	var rolls0 := int(r.cb.attack_rolls)
	r.step()
	t.eq(int(r.cb.attack_rolls) - rolls0, 1, "the close-in's entry rolls one speed")
	r.step()
	r.step()
	t.eq(int(r.cb.attack_rolls) - rolls0, 1, "...and a walking turn rolls none")
	t.check(is_same(me.get("attack"), e1), "he is closing on the first enemy")
	# The target is lost: a DROP.
	e1["dead"] = true
	e1["health"] = 0
	r.ppl.list.erase(e1)
	r.step()
	t.check(me.has("atk") and int(me["atk"]["sub"]) == 0,
		"a dropped 0x15 is back in sub-state 0 (a machine), not ended")
	var rolls1 := int(r.cb.attack_rolls)
	var took := -1
	for i in range(6):
		r.step()
		var s = me.get("atk")
		if s != null and is_same(s.get("target"), e2):
			took = i
			break
	t.check(took >= 0 and took <= 4,
		"...and its pick over the command's square takes the second enemy (turn +%d)" % took)
	t.eq(int(r.cb.attack_rolls) - rolls1, 2,
		"the re-pick's turn rolls twice: the pick's, then the new close-in's entry")
	t.check(me.has("atk") and int(me["atk"]["sub"]) == 2 and me.get("attack") == null,
		"...and runs sub-state 2 in that same turn")


# A TARGET WHO JOINS A MELEE DURING THE APPROACH (combat.md 27.8 item 2) is
# still closed on as a person: the engine reads his fight only when the
# close-in answers. Ours used to hand the attack to sub-state 1 the turn the
# melee formed.
func _melee_hand_off(t) -> void:
	var r := Rig.new()
	var me: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 50)
	var foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 52, 50)
	var pal: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 53, 50)
	for q in [me, foe, pal]:
		q.erase("stand")
		q["health"] = 100000
		q["max_health"] = 100000
	foe["airborne"] = true          # no scan of his own (as above)
	pal["airborne"] = true
	me["attack"] = foe
	me["acmd"] = {"type": 0x15, "flags": 0, "auto": true, "first": false, "picked": true,
		"hx": 80, "hy": 100, "rx": 14, "ry": 14}
	r.run(2)
	var f = r.cb.create_melee(pal, foe)
	t.check(f != null, "the target is in a melee now")
	r.step()
	r.step()
	t.check(is_same(me.get("attack"), foe) and not me.has("atk"),
		"far from him, the attacker still closes on the PERSON (no hand-over yet)")
	var handed := -1
	for i in range(60):
		r.step()
		if me.has("atk") or int(me.get("fight", 0)) != 0:
			handed = i
			break
	t.check(handed >= 4, "...and the melee takes him over only when he is near (turn +%d)" % handed)
	var joined := false
	for _i in range(60):
		if int(me.get("fight", 0)) == int(f["id"]):
			joined = true
			break
		r.step()
	t.check(joined, "...then he joins it")

