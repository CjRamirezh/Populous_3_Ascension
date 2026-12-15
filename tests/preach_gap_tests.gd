extends RefCounted
#
# The preacher block: where a preacher may stand (FUN_0043a310, command 0x11), the
# listener's 48 seats (0x429a00 / 0x49bb60 / 0x49bc20), the ATTACK fight's preacher
# arm (0x4ce43d, spot picker 0x4f5770), the firewarrior arm (0x4ce7fd), the
# building FRONT point and the boat house's dock test (0x4f6b50). Its own file;
# run_tests.gd's test_preach_gaps hands itself in as `t`.

const Preaching = preload("res://sim/Preaching.gd")
const Combat = preload("res://sim/Combat.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const Constants = preload("res://sim/GameConstants.gd")
const Idle = preload("res://sim/Idle.gd")
const GameAISim = preload("res://sim/GameAISim.gd")
const Buildings = preload("res://sim/Buildings.gd")
const AIV = preload("res://sim/AIVehicles.gd")


func run(t) -> void:
	print("\n[preachers: standing spot, seats, attack arm, firewarrior arm, front point, dock test]")
	_spot_core(t)
	_spot_world(t)
	_find_spot(t)
	_command(t)
	_under_attack(t)
	_sermon_end(t)
	_scan_start(t)
	_seat_table(t)
	_seat_choice(t)
	_seat_flow(t)
	_spot_picker(t)
	_preacher_arm(t)
	_fw_arm(t)
	_scan_seat(t)
	_unpark_clear(t)
	_front_point(t)
	_dock(t)
	_tower_target(t)
	_oracles(t)


# --- the rig ------------------------------------------------------------------

func _rig(t) -> Dictionary:
	var c = Constants.new()
	c.load_file()
	var w = t._spell_flat_world(400)
	var ppl = People.new(c)
	ppl.wild.world = w                      # the mover's ground (People.turn does this each turn)
	var cb = Combat.new(ppl, w, c)
	var pr = Preaching.new(ppl, cb, c)
	var pc = PersonCommands.new()
	pc.people = ppl
	pc.world = w
	pc.preaching = pr
	pc.rand = func() -> int: return ppl.rand()
	# A walk that ends at once, at the cell's centre (the stand-in for Main's walker).
	pc.walk = func(p, cell: Vector2i) -> void:
		_put(ppl, p, cell)
	pc.walking = func(_p) -> bool: return false
	pr.person_cmds = pc
	return {"w": w, "ppl": ppl, "cb": cb, "pr": pr, "pc": pc}


func _centre(c: Vector2i) -> Vector2i:
	return Vector2i(c.x * 512 + 256, c.y * 512 + 256)


# Put a person at a cell's centre, exactly.
func _put(ppl, p: Dictionary, cell: Vector2i) -> void:
	ppl.move_to(p, cell.x, cell.y)
	var pt := _centre(cell)
	p["px"] = pt.x
	p["py"] = pt.y


func _preacher(ppl, owner: int, cell: Vector2i) -> Dictionary:
	var p: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, owner, cell.x, cell.y)
	_put(ppl, p, cell)
	return p


func _cell_of_pt(pt: Vector2i) -> Vector2i:
	return Vector2i((pt.x >> 9) & 127, (pt.y >> 9) & 127)


# --- D6: the decision ---------------------------------------------------------

func _spot_core(t) -> void:
	for step in range(5):
		for tower in [false, true]:
			for taken in [false, true]:
				for ignore in [false, true]:
					var want: bool = (step == 0 or (step == 1 and tower)) \
						and (ignore or not taken)
					t.eq(Preaching.spot_core(step, tower, taken, ignore), want,
						"0x43a310: step %d tower %s taken %s ignore %s" % [step, tower, taken, ignore])


func _spot_world(t) -> void:
	var g := _rig(t)
	var ppl = g["ppl"]
	var pr = g["pr"]
	var here := Vector2i(40, 40)
	var p1 := _preacher(ppl, 0, here)
	var p2 := _preacher(ppl, 1, here)
	var pt := _centre(here)
	t.check(pr.spot_ok(p2, pt.x, pt.y, false), "an empty cell is a fit place to preach")
	# P1 is preaching on the cell with his own point there: the cell is taken.
	pr._begin(p1)
	t.check(not pr.spot_ok(p2, pt.x, pt.y, false),
		"one preacher per cell: another preaching preacher's point is on it")
	t.check(pr.spot_ok(p2, pt.x, pt.y, true),
		"...but the scan's own spot test (flag set) does not look")
	t.check(pr.spot_ok(p2, pt.x + 512, pt.y, false), "...and the next cell is free")
	t.check(pr.spot_ok(p1, pt.x, pt.y, false), "...and he does not count against himself")
	# Whose cell: the TRIBE does not matter (p2 is the other tribe's).
	# His point, not where he stands.
	p1["pdest"] = _centre(Vector2i(41, 40))
	t.check(pr.spot_ok(p2, pt.x, pt.y, false),
		"the test reads the other preacher's POINT (+0x4f), not his position")
	p1["pdest"] = pt
	# Not preaching (a command that is not 0x11 / 0x1f / 0x20): not counted.
	p1["preach"] = 0
	t.check(pr.spot_ok(p2, pt.x, pt.y, false), "a preacher who is not preaching does not hold the cell")
	# Command 0x11 in hand counts as preaching - from the turn after it was given.
	var pc = g["pc"]
	pc.push(p1, PersonCommands.new_command(PersonCommands.CMD_PREACH, {"x": pt.x, "y": pt.y}))
	t.check(pr.spot_ok(p2, pt.x, pt.y, false),
		"a command 0x11 just handed over is not yet 'preaching' (state 10 comes next think)")
	(p1["cmds"][0] as Dictionary)["age"] = 1
	t.check(not pr.spot_ok(p2, pt.x, pt.y, false),
		"...once it runs, a preacher still WALKING to the cell holds it")
	PersonCommands.clear(p1)
	# Dead preachers, and non-preachers, do not.
	pr._begin(p1)
	p1["dead"] = true
	t.check(pr.spot_ok(p2, pt.x, pt.y, false), "a dead preacher holds nothing")
	p1["dead"] = false
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, here.x, here.y)
	_put(ppl, b, here)
	b["preach"] = 3
	p1["preach"] = 0
	t.check(pr.spot_ok(p2, pt.x, pt.y, false), "only a type-1 SUBTYPE-4 person counts")

	# The step test: a stub says 2 (cell flag 4), 4 (no land), 1 (a footprint).
	pr.step_code_hook = func(_p, _x: int, _y: int) -> int: return 4
	t.check(not pr.spot_ok(p2, pt.x, pt.y, true), "step test 4 (no land): unfit even with the flag")
	pr.step_code_hook = func(_p, _x: int, _y: int) -> int: return 1
	pr.tower_stand_hook = func(_p, _cx: int, _cy: int) -> bool: return false
	t.check(not pr.spot_ok(p2, pt.x, pt.y, true), "step test 1, not a tower: unfit")
	pr.tower_stand_hook = func(_p, _cx: int, _cy: int) -> bool: return true
	t.check(pr.spot_ok(p2, pt.x, pt.y, true), "step test 1 on a guard tower he may stand in: fit")


func _find_spot(t) -> void:
	var g := _rig(t)
	var ppl = g["ppl"]
	var pr = g["pr"]
	var here := Vector2i(40, 40)
	var p1 := _preacher(ppl, 0, here)
	var p2 := _preacher(ppl, 0, Vector2i(50, 50))
	var walk := _distinct_walk()
	t.eq(Idle.walk(0, 16, 0)[0], Vector2i(0, 0), "MWSEARCH ring 0 is the command cell itself")
	t.eq(Idle.walk(0, 16, 0)[1], Vector2i(0, 0), "...and ring 0's element comes round again at the ring change")
	t.eq(pr.find_spot(p2, _centre(here)), _centre(here), "a free command cell is the answer")
	pr._begin(p1)
	var got: Vector2i = pr.find_spot(p2, _centre(here))
	var want := _centre(Vector2i(here.x + walk[0].x, here.y + walk[0].y))
	t.eq(got, want, "the cell is held: the first MWSEARCH cell after it, as its CENTRE")
	t.check(got != _centre(here), "...and not the same cell")
	# Hold that one too: the next in the walk.
	var p3 := _preacher(ppl, 0, _cell_of_pt(want))
	pr._begin(p3)
	got = pr.find_spot(p2, _centre(here))
	t.eq(got, _centre(Vector2i(here.x + walk[1].x, here.y + walk[1].y)),
		"two held cells: the third of the walk")
	# Nothing fits anywhere: (-1, -1).
	pr.step_code_hook = func(_p, _x: int, _y: int) -> int: return 4
	t.eq(pr.find_spot(p2, _centre(here)), Vector2i(-1, -1), "no fit cell in rings 0..16: none")
	# The torus: a command point at the seam still lands on cells 0..127.
	pr.step_code_hook = Callable()
	var edge := Vector2i(127, 0)
	var p4 := _preacher(ppl, 0, edge)
	pr._begin(p4)
	var w2: Vector2i = pr.find_spot(p2, _centre(edge))
	t.check(w2.x >= 0 and (w2.x >> 9) < 128 and (w2.y >> 9) < 128, "wraps at the seam: %s" % str(w2))


# --- command 0x11 -------------------------------------------------------------

# MWSEARCH rings 0..16 with the cell itself and the ring-change repeats removed:
# index 0 is the first cell that is not the command cell.
func _distinct_walk() -> Array:
	var out: Array = []
	for d in Idle.walk(0, 16, 0):
		if d != Vector2i(0, 0) and not out.has(d):
			out.append(d)
	return out


func _turn(g: Dictionary, persons: Array) -> void:
	for p in persons:
		p["phase"] = int(p["phase"]) + 1
	g["pc"].turn(persons)
	g["pr"].turn()


func _command(t) -> void:
	var g := _rig(t)
	var ppl = g["ppl"]
	var pr = g["pr"]
	var pc = g["pc"]
	var here := Vector2i(40, 40)
	var walk := _distinct_walk()
	# One TRIBE: the one-per-cell test counts any preacher (FUN_004df0e0 has no
	# owner test), and an ENEMY preacher in his square would be attacked by
	# p2's scan instead, his 0x11 waiting under it (`_under_attack`).
	var p1 := _preacher(ppl, 1, here)
	pr._begin(p1)
	var p2 := _preacher(ppl, 1, Vector2i(50, 50))
	pc.push(p2, PersonCommands.new_command(PersonCommands.CMD_PREACH,
		{"x": _centre(here).x, "y": _centre(here).y}))
	var started := false
	for i in range(40):
		_turn(g, [p1, p2])
		if int(p2.get("preach", 0)) != 0:
			started = true
			break
	t.check(started, "command 0x11 ends in a sermon")
	t.eq(_cell_of_pt(p2["pdest"]), Vector2i(here.x + walk[0].x, here.y + walk[0].y),
		"...not on the held cell but on the first fit cell round it")
	t.eq(_cell_of_pt(Vector2i(int(p2["px"]), int(p2["py"]))), _cell_of_pt(p2["pdest"]),
		"...where he stands")
	t.check(PersonCommands.head(p2).get("type", -1) == PersonCommands.CMD_PREACH,
		"...the command stays in hand for the sermon")
	# The command ends with the sermon.
	pr._stop(p2)
	_turn(g, [p1, p2])
	t.check(not PersonCommands.has_command(p2), "...and is retired when the sermon ends")

	# Three preachers sent to ONE empty cell: three cells, three sermons.
	var g3 := _rig(t)
	var ps: Array = []
	for k in range(3):
		var q := _preacher(g3["ppl"], 0, Vector2i(20 + k, 20))
		g3["pc"].push(q, PersonCommands.new_command(PersonCommands.CMD_PREACH,
			{"x": _centre(Vector2i(30, 30)).x, "y": _centre(Vector2i(30, 30)).y}))
		ps.append(q)
	var began := {}
	for i in range(25):
		_turn(g3, ps)
		for q in ps:
			if int(q.get("preach", 0)) != 0:
				began[q["thing"]] = true
	t.eq(began.size(), 3, "all three began a sermon")
	var cells := {}
	for q in ps:
		cells[_cell_of_pt(q["pdest"])] = true
	t.eq(cells.size(), 3, "one sermon per cell: three preachers, three different cells")


# The scan's 0x15 goes in the SPECIAL slot (FUN_00436d00(p, cmd, -1),
# preacher_stack.md §2), which runs INSTEAD of the queue's head: a PREACH order
# (0x11) under it waits and restarts from its start when the attack is over.
# Ours ran the 0x11 beneath the attack, walking him back to his spot every turn
# (play-test 2026-11-15, level 7: a counter-preacher beside an enemy preacher
# stood still until the approach clock dropped her).
func _under_attack(t) -> void:
	var g := _rig(t)
	var ppl = g["ppl"]
	var pc = g["pc"]
	var here := Vector2i(40, 40)
	var start := Vector2i(50, 50)
	var p := _preacher(ppl, 0, start)
	var foe := _preacher(ppl, 1, Vector2i(60, 60))
	pc.push(p, PersonCommands.new_command(PersonCommands.CMD_PREACH,
		{"x": _centre(here).x, "y": _centre(here).y}))
	p["attack"] = foe
	for i in range(6):
		p["phase"] = int(p["phase"]) + 1
		pc.turn([p])
	t.eq(Vector2i(int(p["gx"]), int(p["gy"])), start,
		"0x11 under the scan's attack: the order does not walk him (the special slot runs instead)")
	t.check(PersonCommands.head(p).get("type", -1) == PersonCommands.CMD_PREACH,
		"...and it waits in its slot")
	p["fight"] = 1
	p["attack"] = null
	for i in range(4):
		p["phase"] = int(p["phase"]) + 1
		pc.turn([p])
	t.eq(Vector2i(int(p["gx"]), int(p["gy"])), start, "...nor during the fight the attack led to")
	p["fight"] = 0
	var began := false
	for i in range(40):
		p["phase"] = int(p["phase"]) + 1
		pc.turn([p])
		g["pr"].turn()
		if int(p.get("preach", 0)) != 0:
			began = true
			break
	t.check(began, "...then it restarts from its start and ends in a sermon")
	t.check(Idle.cell_dist2(Vector2i(int(p["gx"]), int(p["gy"])), here) <= 2,
		"...at the order's point")


# How a sermon ENDS, 0x43a4d0 (combat.md 11): the lonely end at 0x43ab9f is
# `+0xa7 == 0x20` only - the scan's sit-down - and the 840-turn mark is sub-state
# 4 (0x43aa7c), which ends the sermon only when a later live command is queued
# and otherwise takes the book out again.
func _sermon_end(t) -> void:
	# The pure test, both sides of every operand.
	t.check(Preaching.lonely_end(0x20, 0x21, 0), "0x20, +0x70 = 0x21, nobody caught: over")
	t.check(not Preaching.lonely_end(0x20, 0x20, 0), "...+0x70 = 0x20 is not past it (`jle`)")
	t.check(not Preaching.lonely_end(0x20, 0x21, 1), "...somebody caught this sweep: goes on")
	t.check(not Preaching.lonely_end(0x11, 0x300, 0), "a PREACH order's sermon (0x11) never ends lonely")
	t.check(not Preaching.lonely_end(0x1f, 0x300, 0), "...nor a guard tower's (0x1f)")
	# In the sim: three lone preachers, nobody to listen.
	var g := _rig(t)
	var ppl = g["ppl"]
	var pr = g["pr"]
	var pc = g["pc"]
	var scan := _preacher(ppl, 0, Vector2i(20, 20))
	pr._begin(scan)                                     # the scan's own (command 0x20)
	var order := _preacher(ppl, 0, Vector2i(40, 40))
	pc.push(order, PersonCommands.new_command(PersonCommands.CMD_PREACH,
		{"x": _centre(Vector2i(40, 40)).x, "y": _centre(Vector2i(40, 40)).y}))
	var queued := _preacher(ppl, 0, Vector2i(60, 60))
	pc.push(queued, PersonCommands.new_command(PersonCommands.CMD_PREACH,
		{"x": _centre(Vector2i(60, 60)).x, "y": _centre(Vector2i(60, 60)).y}))
	pc.push(queued, PersonCommands.new_command(PersonCommands.CMD_MOVE,
		{"x": _centre(Vector2i(62, 60)).x, "y": _centre(Vector2i(62, 60)).y}))
	var tower := _preacher(ppl, 0, Vector2i(80, 80))
	tower["tower"] = 99
	pr._start(tower)                                    # state 21's entry: command 0x1f
	t.eq(int(tower.get("preach_cmd", 0)), Preaching.SERMON_TOWER, "a tower sermon runs under 0x1f")
	t.eq(int(scan.get("preach_cmd", 0)), Preaching.SERMON_SCAN, "...the scan's under 0x20")
	var tower_starts := 0
	pr.events.clear()
	var scan_end := -1
	var order_book := 0
	var queued_end := -1
	var queued_next := -1
	var last_sermon := 0
	var all := [scan, order, queued, tower]
	for i in range(Preaching.SERMON_TURNS + pr._book_out_len + 80):
		_turn(g, all)
		if scan_end < 0 and int(scan.get("preach", 0)) == 0:
			scan_end = i
		if int(order.get("sermon", 0)) < last_sermon and int(order.get("preach", 0)) == 2:
			order_book += 1
		last_sermon = int(order.get("sermon", 0))
		if queued_end < 0 and int(queued.get("preach", 0)) == 0 and i > 5:
			queued_end = i
			var qq: Array = queued.get("cmds", [])
			queued_next = int(qq[qq.size() - 1].get("type", -1)) if not qq.is_empty() else -1
		if int(tower.get("preach", 0)) == 0:
			tower_starts += 1                           # ended: the next IDLE pass restarts it
	t.check(scan_end > Preaching.LONELY_TURNS and scan_end < Preaching.LONELY_TURNS
		+ pr._book_out_len + 6, "the scan's sermon with nobody listening ends past turn 32 (%d)" % scan_end)
	t.eq(tower_starts, 0, "a guard tower's sermon never lapses for want of listeners (no 70-turn restarts)")
	t.check(int(order.get("preach", 0)) != 0,
		"a command-0x11 sermon with nobody listening is still going after 840+ turns")
	t.eq(order_book, 1, "...it took the book out again at the 840 mark (sub-state 4 -> 2)")
	t.check(PersonCommands.head(order).get("type", -1) == PersonCommands.CMD_PREACH,
		"...and its command is still in hand")
	t.check(queued_end > Preaching.SERMON_TURNS,
		"with a later command queued, the 840 mark ENDS the sermon (%d)" % queued_end)
	t.eq(queued_next, PersonCommands.CMD_MOVE, "...with the queued command still waiting behind it")


func _scan_start(t) -> void:
	var g := _rig(t)
	var ppl = g["ppl"]
	var pr = g["pr"]
	var pc = g["pc"]
	var here := Vector2i(40, 40)
	# Sub-state 5: a fit spot starts the sermon AT ONCE, even where another
	# preacher already stands (the flag skips the one-per-cell test).
	var p1 := _preacher(ppl, 0, here)
	pr._begin(p1)
	var p2 := _preacher(ppl, 1, here)
	pr._start(p2)
	t.check(int(p2.get("preach", 0)) != 0, "the scan's sermon starts where he stands, flag set")
	t.eq(p2["pdest"], _centre(here), "...his point is where he stands")
	t.check(not PersonCommands.has_command(p2), "...and no walk is raised")
	# An unfit spot raises sub-state 1: a command 0x11 at the spot he stands on.
	var p3 := _preacher(ppl, 0, Vector2i(60, 60))
	pr.step_code_hook = func(_p, _x: int, _y: int) -> int: return 2
	pr._start(p3)
	t.check(int(p3.get("preach", 0)) == 0, "an unfit spot: no sermon yet")
	t.eq(PersonCommands.head(p3).get("type", -1), PersonCommands.CMD_PREACH,
		"...a command 0x11 at his own spot instead")
	t.eq(PersonCommands.head(p3)["x"], _centre(Vector2i(60, 60)).x, "...pointed at where he stands")
	pr._start(p3)
	t.eq((p3["cmds"] as Array).size(), 1, "...and a second scan does not queue another")
	# A guard tower's preacher goes straight in (state 21 mints 0x1f, not this path).
	pr.step_code_hook = Callable()


# --- the seats ---------------------------------------------------------------

func _seat_table(t) -> void:
	var tab: Array = Preaching.seat_table()
	t.eq(tab.size(), 48, "48 seats")
	t.eq(tab[0], Vector2i(0x100, 0), "seat 0: one cell east of the preacher")
	t.eq(tab[2], Vector2i(0, 0x100), "...a quarter turn on is +y")
	t.eq(tab[8], Vector2i(0x200, 0), "the second ring (16 seats) starts at radius 0x200")
	t.eq(tab[24], Vector2i(0x300, 0), "the third (24 seats) at 0x300")
	t.eq(tab[12], Vector2i(0, 0x200), "...ring 2, seat 4: a quarter turn")
	t.eq(tab[36], Vector2i(-0x300, 0), "...ring 3, seat 12: a half turn")
	# `sar` of a negative product rounds toward minus infinity: -182 but +181.
	t.eq(tab[3], Vector2i(-182, 181), "seat 3: the negative side is one short (sar, not a divide)")
	t.eq(tab[7], Vector2i(181, -182), "seat 7: so is a negative y")
	for k in range(48):
		var r := 0x100 if k < 8 else (0x200 if k < 24 else 0x300)
		var len := Vector2(tab[k]).length()
		t.check(absf(len - float(r)) < 2.0, "seat %d is on its ring" % k)


func _seat_choice(t) -> void:
	var always := func(_i: int) -> bool: return true
	t.eq(Preaching.choose_seat(0x100, 0, always, always), 0, "he is nearest the seat on his own offset")
	var not_zero := func(i: int) -> bool: return i != 0
	# seat 1 (181,181) and 7 (181,-182) are 256 / 257 away; ring-2 seat 8 (512, 0)
	# is 256 away: the lowest index wins a tie (strict `<`).
	t.eq(Preaching.choose_seat(0x100, 0, not_zero, always), 1, "seat 0 taken: the nearest, the lowest index on a tie")
	var only_47 := func(i: int) -> bool: return i == 47
	t.eq(Preaching.choose_seat(0, 0, only_47, always), 47, "any free seat beats none")
	var none := func(_i: int) -> bool: return false
	t.eq(Preaching.choose_seat(0, 0, none, always), -1, "every seat taken: -1 (he sits where he is)")
	t.eq(Preaching.choose_seat(0, 0, always, none), -1, "every seat unfit ground: -1")
	var no_east := func(i: int) -> bool: return i != 0 and i != 8 and i != 24
	t.eq(Preaching.choose_seat(0x300, 0, always, no_east), 25,
		"an unfit seat is passed over for the next nearest (25 is 224 away, 47 is 225)")
	t.eq(Preaching.fold_offset(0x0001, 0xffff), 2, "the offset folds the short way round the torus")
	t.eq(Preaching.fold_offset(0xffff, 0x0001), -2, "...either way")
	t.eq(Preaching.fold_offset(0x8000, 0), -0x8000, "+0x8000 flips (the jg is on the raw difference)")
	t.eq(Preaching.fold_offset(0, 0x8000), 0x8000, "...and -0x8000 does too")


func _listener(ppl, owner: int, cell: Vector2i, pr: Dictionary, off := Vector2i.ZERO) -> Dictionary:
	var v: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, owner, cell.x, cell.y)
	_put(ppl, v, cell)
	v["px"] = int(v["px"]) + off.x
	v["py"] = int(v["py"]) + off.y
	ppl.set_state(v, Preaching.STATE_LISTEN)
	v["preacher"] = pr
	return v


# Main's walker for a seat walk: it aims at the seat's point (+0x4f) and ends
# inside the walk's 0x70 box, short of the point itself (16 units here). Not ON
# it: FUN_0049bc20 counts anyone in state 0x17 standing exactly on a seat's
# point, himself included, as its occupant.
func _land_seat_walks(pr) -> void:
	for e in pr.events:
		if String(e["kind"]) == "seat_walk" and e.has("x"):
			var v: Dictionary = e["person"]
			v["px"] = int(e["x"]) + 16
			v["py"] = int(e["y"])
	pr.events.clear()


func _seat_flow(t) -> void:
	var g := _rig(t)
	var ppl = g["ppl"]
	var pr = g["pr"]
	var P := _preacher(ppl, 0, Vector2i(60, 60))
	pr._begin(P)
	P["preach"] = 3
	# Two cells east, a little off the cell's centre (so he is not ON a seat).
	var L := _listener(ppl, 1, Vector2i(62, 60), P, Vector2i(40, 40))
	pr._enter_listen(L)
	L["state_timer"] = 1000
	var evs: Array = []
	var guard := 0
	while int(L["lsub"]) != 2 and guard < 30:
		L["phase"] = int(L["phase"]) + 1
		pr.events.clear()
		pr._listen_turn(L)
		evs.append_array(pr.events)
		_land_seat_walks(pr)
		guard += 1
	t.eq(int(L["lseat"]), 24, "two cells east he takes the third ring's east seat")
	var kinds: Array = []
	for e in evs:
		kinds.append(String(e["kind"]))
	t.check(kinds.has("seat_walk") and kinds.has("seat_snap"),
		"he is sent to walk, and is placed on arrival: %s" % str(kinds))
	var pt: Vector2i = pr.seat_point(P, 24)
	t.eq(pt, Vector2i(P["px"] + 0x300, P["py"]), "seat 24 is the preacher's point plus (0x300, 0)")
	t.eq(L["seat_pt"], pt, "he is placed EXACTLY on it")
	t.eq(pr._at(L), pt, "...and is read there")
	t.eq(String(L["fanim"]), "", "...and is not sitting yet: the sit is sub-state 3's roll (0x4d8b58)")
	t.eq(Vector2i(L["gx"], L["gy"]), _cell_of_pt(pt), "...in the cell of the seat")

	# A second listener from the same place: seat 24 is taken, he takes the next.
	var L2 := _listener(ppl, 1, Vector2i(62, 60), P, Vector2i(40, 40))
	pr._enter_listen(L2)
	L2["state_timer"] = 1000
	L2["phase"] = 1
	pr._listen_turn(L2)
	_land_seat_walks(pr)
	t.eq(int(L2["lseat"]), 25, "the occupied seat is passed over: the next nearest, 25")
	t.eq(int(L2["lsub"]), 1, "...and he is walking to it")

	# The seat is stolen while he walks (0x4d8aba): back to choosing.
	var spt: Vector2i = pr.seat_point(P, 25)
	var thief := _listener(ppl, 1, _cell_of_pt(spt), P)
	thief["seat_pt"] = spt
	for i in range(8):
		L2["phase"] = int(L2["phase"]) + 1
		pr._listen_turn(L2)
		_land_seat_walks(pr)
		if int(L2["lsub"]) != 1:
			break
	t.eq(int(L2["lsub"]), 0, "he arrives, finds it taken, and goes back to sub-state 0")
	t.check(not L2.has("seat_pt"), "...not seated")
	for i in range(20):
		L2["phase"] = int(L2["phase"]) + 1
		pr._listen_turn(L2)
		_land_seat_walks(pr)
	t.check(int(L2["lsub"]) >= 2, "...and ends seated (sub-state %d)" % int(L2["lsub"]))
	t.check(int(L2["lseat"]) != 25 and int(L2["lseat"]) != 24, "...on a seat neither taken one")
	t.check(L2["seat_pt"] != L["seat_pt"] and L2["seat_pt"] != spt, "...a point of his own")

	# No seat at all (everything unfit): he sits where he stands.
	var g2 := _rig(t)
	var P2 := _preacher(g2["ppl"], 0, Vector2i(60, 60))
	g2["pr"]._begin(P2)
	g2["pr"].point_blocked_hook = func(_pt: Vector2i) -> bool: return true
	var L3 := _listener(g2["ppl"], 1, Vector2i(62, 60), P2)
	g2["pr"]._enter_listen(L3)
	L3["state_timer"] = 1000
	L3["phase"] = 1
	g2["pr"].events.clear()
	g2["pr"]._listen_turn(L3)
	t.eq(int(L3["lsub"]), 2, "no seat: sub-state 2 at once, sitting where he is")
	t.check(not L3.has("seat_pt"), "...not moved")
	t.eq(g2["pr"].events.size(), 0, "...and no walk raised")


# --- the AI's spot picker ----------------------------------------------------

func _spot_picker(t) -> void:
	var free := func(_c: Vector2i) -> bool: return false
	var used: Array = []
	used.resize(10)
	var c := Vector2i(50, 50)
	var r := GameAISim.preach_spot_core(c, used, free, free)
	t.eq(r, [true, c], "a free cell is its own answer")
	t.eq(used[0], c, "...recorded in the first free slot")
	r = GameAISim.preach_spot_core(c, used, free, free)
	var ring0 := Vector2i(c.x - 1, c.y + 1)
	t.eq(r, [true, ring0], "taken this step: the first ring cell, (-1, +1) from the target")
	t.eq(used[1], ring0, "...recorded too")
	r = GameAISim.preach_spot_core(c, used, free, free)
	t.eq(r[1], Vector2i(c.x, c.y + 1), "the third preacher: the next of the spiral, x + 1")
	r = GameAISim.preach_spot_core(c, used, free, free)
	t.eq(r[1], Vector2i(c.x + 1, c.y + 1), "...then x + 1 again")
	r = GameAISim.preach_spot_core(c, used, free, free)
	t.eq(r[1], Vector2i(c.x + 1, c.y), "...then the ring turns down the east side")
	# Blocked and preached cells are skipped.
	var used2: Array = []
	used2.resize(10)
	var blocked := func(q: Vector2i) -> bool: return q == c or q == Vector2i(c.x - 1, c.y + 1)
	var preached := func(q: Vector2i) -> bool: return q == Vector2i(c.x, c.y + 1)
	r = GameAISim.preach_spot_core(c, used2, blocked, preached)
	t.eq(r, [true, Vector2i(c.x + 1, c.y + 1)],
		"blocked centre, blocked (-1,+1), preached (0,+1): the third ring cell")
	# All 24 unfit: no.
	var all_bad := func(q: Vector2i) -> bool: return q != Vector2i(99, 99)
	var used3: Array = []
	used3.resize(10)
	t.eq(GameAISim.preach_spot_core(c, used3, all_bad, free), [false, c], "nothing fits: 0")
	# The ring is 24 cells: a cell two rings out is reachable, three is not.
	var only_far := func(q: Vector2i) -> bool: return q != Vector2i(c.x + 2, c.y - 2)
	t.eq(GameAISim.preach_spot_core(c, used3, only_far, free)[1], Vector2i(c.x + 2, c.y - 2),
		"the 5x5 square's corner is the 24th cell")
	var beyond := func(q: Vector2i) -> bool: return q != Vector2i(c.x + 3, c.y)
	t.eq(GameAISim.preach_spot_core(c, used3, beyond, free)[0], false, "...three out is beyond it")
	# A full list: a free cell still answers yes, unrecorded; a ring cell is
	# written but not recorded.
	var full: Array = []
	for i in range(10):
		full.append(Vector2i(i, i))
	r = GameAISim.preach_spot_core(c, full, free, free)
	t.eq(r, [true, c], "full list, free cell: yes")
	t.check(not full.has(c), "...not recorded")
	full[0] = c
	r = GameAISim.preach_spot_core(c, full, free, free)
	t.eq(r, [true, ring0], "full list, cell already in it: the ring cell, written")
	t.check(not full.has(ring0), "...and not recorded")


func _attack_task(sim, g: Dictionary, party: Array, target: Vector2i) -> Dictionary:
	var tk := {"state": 0x10, "party": party, "target": target, "orig_target": target,
		"steps": 1, "damage_budget": 100000, "damage": 0, "wander": 0, "count": party.size(),
		"retreat": 0, "var": -1, "target_tribe": 0, "spells": []}
	return tk


func _preacher_arm(t) -> void:
	var g: Dictionary = t._attack_world(0)
	var sim = g["sim"]
	var ppl = g["people"]
	var w = g["w"]
	var calls: Array = []
	var preaching_now := {}
	sim.order_preach = func(pl: int, p: Dictionary, cell: Vector2i) -> void:
		calls.append([pl, p, cell])
	sim.person_preaching = func(q: Dictionary) -> bool: return preaching_now.has(q["thing"])
	var party: Array = []
	for i in range(3):
		party.append(ppl.spawn(Person.M_PERSON_RELIGIOUS, 1, 38, 40))
	var enemy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 45, 46)
	var target := Vector2i(45, 46)
	var tk := _attack_task(sim, g, party, target)
	sim._attack_fight(1, tk)
	t.eq(calls.size(), 3, "each attacking preacher is ordered to preach (command 0x11)")
	var want: Array = [target]
	var used_cells := {target: true}
	var hut := {}
	for hc in g["buildings"].items[1]["cells"]:
		hut[hc] = true
	for k in range(40):
		if want.size() >= 3:
			break
		var o := GameAISim.spiral_off(k)
		var q := Vector2i(target.x + o.x, target.y + o.y)
		if w.is_walkable(q.x, q.y) and not hut.has(q) and not used_cells.has(q):
			used_cells[q] = true
			want.append(q)
	var got: Array = []
	for cl in calls:
		got.append(cl[2])
	t.eq(got, want, "...on the target's cell, then the spiral round it: nobody shares a cell")
	var distinct := {}
	for q in got:
		distinct[q] = true
	t.eq(distinct.size(), 3, "...three different cells")
	t.check(bool(party[0].get(GameAISim.PREACH_SEEN, false)), "the first-time latch is set")
	# A cell the tribe already preaches on is passed over.
	var held: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 1, target.x, target.y)
	preaching_now[held["thing"]] = true
	calls.clear()
	var tk2 := _attack_task(sim, g, [party[0]], target)
	sim._attack_fight(1, tk2)
	t.eq(calls.size(), 1, "one preacher, one order")
	t.check(calls[0][2] != target, "the target cell is worked by one of ours already: he takes a neighbour")
	ppl.remove(held)
	preaching_now.clear()

	# The latch: the second step re-picks for an idle preacher who is not preaching.
	calls.clear()
	sim._attack_fight(1, tk)
	t.eq(calls.size(), 3, "a later step: every idle, non-preaching preacher is ordered again")
	# ...but a preacher who IS preaching is left alone, until the 64-turn gate.
	for q in party:
		preaching_now[q["thing"]] = true
		q["preach_hit"] = true
	calls.clear()
	tk["steps"] = (64 - (int(party[0]["thing"]) & 63)) & 63
	sim._attack_fight(1, tk)
	t.eq(calls.size(), 0, "preaching AND somebody is listening (+0x76 & 0x40): left alone")
	for q in party:
		q["preach_hit"] = false
	calls.clear()
	sim._attack_fight(1, tk)
	var due := 0
	for cl in calls:
		if (((int(cl[1]["thing"]) & 0xffff) + int(tk["steps"])) & 0x3f) == 0:
			due += 1
	t.eq(calls.size(), due, "no listener: only those whose (thing + steps) & 0x3f is 0 move the sermon")
	t.check(calls.size() >= 1, "...and at least the one we aligned moved: %d" % calls.size())
	if calls.size() >= 1:
		var near_enemy: bool = absi(int(calls[0][2].x) - enemy["gx"]) <= 2 \
			and absi(int(calls[0][2].y) - enemy["gy"]) <= 2
		t.check(near_enemy, "...to a cell on or next to the nearest enemy person")
	# Off the gate: nobody.
	calls.clear()
	tk["steps"] = (64 - (int(party[0]["thing"]) & 63) + 1) & 63
	var off := 0
	for q in party:
		if (((int(q["thing"]) & 0xffff) + int(tk["steps"])) & 0x3f) == 0:
			off += 1
	sim._attack_fight(1, tk)
	t.eq(calls.size(), off, "off the gate nobody is re-sited (only %d align)" % off)

	# Still on the soldiers' order (walking): turned into a preacher next to the enemy.
	preaching_now.clear()
	var g2: Dictionary = t._attack_world(0)
	var s2 = g2["sim"]
	var calls2: Array = []
	s2.order_preach = func(pl: int, p: Dictionary, cell: Vector2i) -> void:
		calls2.append([pl, p, cell])
	var pw: Dictionary = g2["people"].spawn(Person.M_PERSON_RELIGIOUS, 1, 38, 40)
	g2["people"].spawn(Person.M_PERSON_BRAVE, 0, 45, 46)
	pw[GameAISim.PREACH_SEEN] = true
	pw["ordered"] = true
	var tk3 := _attack_task(s2, g2, [pw], Vector2i(45, 46))
	# 0x004f62c0(person, 0x13) asks for the CURRENT command to be 0x13: walking
	# is not enough (his walk may be his own command 0x11).
	s2._attack_fight(1, tk3)
	t.eq(calls2.size(), 0, "a preacher merely walking (not idle, no 0x13 in hand) is left alone")
	pw["atk_scan"] = true                           # the special slot's 0x13
	calls2.clear()
	s2._attack_fight(1, tk3)
	t.eq(calls2.size(), 1, "one with ATTACK AREA (0x13) as his current command is made to preach (0x13 -> 0x11)")
	if calls2.size() == 1:
		t.check(absi(int(calls2[0][2].x) - 45) <= 2 and absi(int(calls2[0][2].y) - 46) <= 2,
			"...next to the nearest enemy person")
	pw.erase("atk_scan")
	pw["ordered"] = false
	calls2.clear()
	s2._attack_fight(1, tk3)
	t.eq(calls2.size(), 1, "...an idle one is re-picked the other way (once)")
	# The first step's order is not followed by a second in the SAME step: on
	# the turn command 0x11 is handed over he is neither "preaching" (0x004df0e0
	# wants state 10, next think) nor on a 0x13. Ours: the order's walk sets
	# `ordered` and queues 0x11 at age 0.
	var g4: Dictionary = t._attack_world(0)
	var s4 = g4["sim"]
	var calls4: Array = []
	s4.order_preach = func(pl: int, p: Dictionary, cell: Vector2i) -> void:
		calls4.append([pl, p, cell])
		p["ordered"] = true
		if not p.has("cmds"):
			p["cmds"] = []
		(p["cmds"] as Array).append(PersonCommands.new_command(PersonCommands.CMD_PREACH,
			{"x": cell.x * 512 + 256, "y": cell.y * 512 + 256}))
	var pf: Dictionary = g4["people"].spawn(Person.M_PERSON_RELIGIOUS, 1, 38, 40)
	g4["people"].spawn(Person.M_PERSON_BRAVE, 0, 45, 46)
	var tk4 := _attack_task(s4, g4, [pf], Vector2i(45, 46))
	s4._attack_fight(1, tk4)
	t.eq(calls4.size(), 1, "the first fight step orders him ONCE (no same-step second order)")


func _fw_arm(t) -> void:
	var g: Dictionary = t._attack_world(0)
	var sim = g["sim"]
	var ppl = g["people"]
	var moves: Array = []
	sim.order_party_to = func(_pl: int, party: Array, x: int, y: int, why := "") -> int:
		moves.append([why, party.size(), Vector2i(x, y)])
		return party.size()
	var fw: Dictionary = ppl.spawn(Person.M_PERSON_SUPER_WARRIOR, 1, 38, 40)
	var brave: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 45, 46)
	var tk := _attack_task(sim, g, [fw], Vector2i(45, 46))
	sim._attack_fight(1, tk)
	t.eq(moves.size() >= 1 and moves[0][2] == Vector2i(45, 46), true,
		"no preacher in sight: a firewarrior goes for the first enemy person")
	# An enemy preacher in sight, listed AFTER the brave: he takes the preacher first.
	var pr: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 0, 47, 47)
	fw.erase("ai_goal")
	moves.clear()
	tk["steps"] = 1
	sim._attack_fight(1, tk)
	var scan: Dictionary = sim._enemy_scan(1, Vector2i(45, 46))
	t.eq(scan["persons"][0], brave, "(the brave is first in the scan)")
	t.eq(moves[0][2], Vector2i(47, 47), "...but a firewarrior aims at the enemy PREACHER first (0x4f2c10)")
	# A warrior in the same place does not care.
	var war: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 38, 41)
	moves.clear()
	tk["party"] = [war]
	sim._attack_fight(1, tk)
	t.eq(moves[0][2], Vector2i(45, 46), "a warrior takes the nearest person, preacher or not")
	# Two preachers? The first preacher in list order.
	ppl.remove(brave)
	var pr2: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 0, 46, 46)
	fw.erase("ai_goal")
	tk["party"] = [fw]
	moves.clear()
	sim._attack_fight(1, tk)
	var sc2: Dictionary = sim._enemy_scan(1, Vector2i(45, 46))
	t.eq(moves[0][2], Vector2i(int(sc2["persons"][0]["gx"]), int(sc2["persons"][0]["gy"])),
		"with only preachers about, the first one scanned")
	ppl.remove(pr)
	ppl.remove(pr2)


# A5: the enemy scan (0x4f5950) walks cell THING LISTS (cell +6, 0x4f5b11),
# where a building is linked at its seat alone (FUN_004ee580,
# Buildings.thing_cell), not on every footprint cell.
func _scan_seat(t) -> void:
	var g: Dictionary = t._attack_world(0)
	var sim = g["sim"]
	var bld = g["buildings"]
	var b: Dictionary = bld.items[1]
	var seats: Dictionary = sim.building_seat_cells()
	var seat: Vector2i = bld.thing_cell(b)
	t.check(seats.has(seat) and is_same(seats[seat], b), "A5: the scan meets the building on its seat cell %s" % str(seat))
	var others := 0
	for c in b.get("cells", []):
		if c != seat and seats.has(c):
			others += 1
	t.eq(others, 0, "A5: ...and on none of its other %d footprint cells" % (b.get("cells", []) as Array).size())
	var src := FileAccess.get_file_as_string("res://sim/GameAISim.gd")
	var a := src.find("func _enemy_scan(")
	t.check(a >= 0 and src.substr(a, 200).contains("building_seat_cells()"),
		"A5: _enemy_scan reads the seat map")


# A9: FUN_004f65e0 (the HOUSE refusal 0x4c845a, the CONSTRUCT restore
# 0x4c70e5 / 0x4c7131, 0x4f6840's inline copy) clears each parked man's queue
# (0x436ca0) before his default state, so nothing is drawn; a locked man stays
# parked. 0x418ce0 (unpark_all) keeps the command and rolls for it.
func _unpark_clear(t) -> void:
	var g: Dictionary = t._attack_world(0)
	var sim = g["sim"]
	var ppl = g["people"]
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 30, 30)
	var lk: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 31, 30)
	for q in [a, lk]:
		sim.park_person(q)
		q["cmds"] = [{"type": 3}]
	lk["flags"] = int(lk.get("flags", 0)) | 0x100000
	lk[sim.AI_PARK] = true                    # parked before the lock was set
	var seed0 := int(ppl.seed)
	sim.unpark_clear(1)
	t.check(not a.has("cmds") and not bool(a.get(sim.AI_PARK, false)),
		"A9: 0x4f65e0 clears the queue (0x436ca0) and un-parks")
	t.eq(int(ppl.seed), seed0, "A9: ...and draws nothing (state 10's enter has no command to roll for)")
	t.check(not lk.has("cmds") and bool(lk.get(sim.AI_PARK, false)),
		"A9: a locked man (+0x0e & 0x10) has his queue cleared but stays in state 0xe")


func _front_point(t) -> void:
	var g: Dictionary = t._attack_world(0)
	var sim = g["sim"]
	var ppl = g["people"]
	var bld = g["buildings"]
	var b: Dictionary = bld.items[1]
	var anchor := Vector2i(int(b["gx"]), int(b["gy"]))
	var fp = bld.door_point(b, "front_grid")
	t.check(fp != null, "the staged hut has a front point (SHAPES data loaded)")
	var front: Vector2i = sim.building_front_cell(b)
	if fp != null:
		t.eq(front, Vector2i(int(floor((fp as Vector2).x)), int(floor((fp as Vector2).y))),
			"the front cell is the cell of SHAPES +4/+5")
	# Move the front point away from the anchor (a stand-in table) and aim again.
	var stub := GDScript.new()
	stub.source_code = "extends RefCounted\nvar items = {}\nfunc door_point(_b, _k):\n\treturn Vector2(47.5, 41.5)\n"
	stub.reload()
	var fake = stub.new()
	fake.items = bld.items
	sim.buildings = fake
	front = Vector2i(47, 41)
	t.eq(sim.building_front_cell(b), front, "the aim cell follows the FRONT point")
	t.check(front != anchor, "...which is not the anchor cell %s" % str(anchor))
	var moves: Array = []
	sim.order_party_to = func(_pl: int, party: Array, x: int, y: int, why := "") -> int:
		moves.append([why, party.size(), Vector2i(x, y)])
		return party.size()
	var sold: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 38, 40)
	var fw: Dictionary = ppl.spawn(Person.M_PERSON_SUPER_WARRIOR, 1, 38, 41)
	var tk := _attack_task(sim, g, [sold, fw], Vector2i(44, 44))
	sim._attack_fight(1, tk)
	var goals: Array = []
	for m in moves:
		if String(m[0]) == "engage":
			goals.append(m[2])
	t.eq(goals, [front, front], "soldier AND firewarrior aim at the building's front point")
	# The preacher's re-site next to a building uses the building's own position.
	var calls: Array = []
	sim.order_preach = func(pl: int, p: Dictionary, cell: Vector2i) -> void:
		calls.append(cell)
	var pr: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 1, 38, 42)
	pr["preach"] = 3
	pr["preach_hit"] = false
	pr[GameAISim.PREACH_SEEN] = true
	sim.person_preaching = func(q: Dictionary) -> bool: return int(q.get("preach", 0)) != 0
	tk["party"] = [pr]
	tk["steps"] = (64 - (int(pr["thing"]) & 63)) & 63
	calls.clear()
	sim._attack_fight(1, tk)
	t.eq(calls.size(), 1, "the sermon is re-sited next to the building when no person is in sight")
	if calls.size() == 1:
		t.check(absi(calls[0].x - anchor.x) <= 2 and absi(calls[0].y - anchor.y) <= 2,
			"...beside the building's own cell (%s)" % str(calls[0]))


# --- the boat house's dock test ------------------------------------------------

func _dock(t) -> void:
	var count := {"n": 0, "args": []}
	var fn := func(c: int) -> Callable:
		return func(x: int, y: int) -> int:
			count["args"].append(Vector2i(x, y))
			return c
	t.eq(GameAISim.dock_accept_core(Vector2i(10, 20), [], fn.call(500)), false,
		"a footprint with no launch cell is rejected")
	t.eq(GameAISim.dock_accept_core(Vector2i(10, 20), [[2, 3]], fn.call(99)), false, "99 cells of sea: rejected")
	t.eq(GameAISim.dock_accept_core(Vector2i(10, 20), [[2, 3]], fn.call(100)), true, "100: accepted")
	t.eq(GameAISim.dock_accept_core(Vector2i(10, 20), [[2, 3]], fn.call(101)), true, "101 (queue full): accepted")
	t.eq(GameAISim.dock_accept_core(Vector2i(10, 20), [[2, 3]], fn.call(-1)), false, "-1 (no water at all): rejected")
	t.eq(count["args"][count["args"].size() - 1], Vector2i(24, 46),
		"the sea count is asked at the LAUNCH cell (12, 23) as half-cell bytes")
	count["args"].clear()
	GameAISim.dock_accept_core(Vector2i(127, 127), [[1, 2]], fn.call(100))
	t.eq(count["args"][0], Vector2i(0, 2), "...wrapping at the seam")

	# The whole search: a pond next to the base and a real sea further off.
	var w = PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 400
	for y in range(40, 43):
		for x in range(30, 33):
			w.set_alt(x, y, 0)                 # the 3x3 pond
	for y in range(20, 80):
		for x in range(42, 90):
			w.set_alt(x, y, 0)                 # the sea
	var sim = GameAISim.new()
	sim.world = w
	var ppl = People.new()
	var brave: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 28, 41)
	sim.people = ppl
	sim.can_place = func(_pl: int, _sub: int, _x: int, _y: int, _a: int) -> bool: return true
	var plans: Array = []
	sim.place_plan = func(_pl: int, _sub: int, x: int, y: int, a: int) -> int:
		plans.append([Vector2i(x, y), a >> 9])
		return plans.size()
	# Every facing's launch cell is two cells south of the anchor.
	sim.launch_offsets_of = func(_pl: int, _sub: int, _x: int, _y: int, _a: int) -> Array:
		return [[0, 2]]
	var seed_at := Vector2i(31, 41)
	var tk := {"building": 0xd, "pos": seed_at, "arg3": 1, "state": 2, "budget": 0xdac, "idx": 0,
		"tries": 10, "side": 1, "orient": 0, "crew": [], "dock_test": true}
	sim.base_latch[1] = Vector2i(28, 41)
	var steps := 0
	while int(tk["state"]) == 2 and steps < 400:
		sim._construct_search_body(1, 0, tk)
		steps += 1
	t.eq(int(tk["state"]), 4, "the boat-house search finds a site")
	var site: Vector2i = tk["site"]
	t.check(site.x >= 40, "...on the SHORE of the sea, not at the pond (site %s)" % str(site))
	var launch := Vector2i(site.x, site.y + 2)
	t.check(w.terrain_class_flags(launch.x, launch.y) & 2 != 0, "...its launch cell is open water")
	# The control: the same search with the dock test off sits down at the pond.
	var plans0: Array = plans.duplicate()
	plans.clear()
	var tk2 := {"building": 0xd, "pos": seed_at, "arg3": 1, "state": 2, "budget": 0xdac, "idx": 0,
		"tries": 10, "side": 1, "orient": 0, "crew": [], "dock_test": false}
	sim.base_latch[1] = Vector2i(28, 41)
	steps = 0
	while int(tk2["state"]) == 2 and steps < 400:
		sim._construct_search_body(1, 0, tk2)
		steps += 1
	var site2: Vector2i = tk2["site"]
	t.check(site2.x <= 36, "(without the test the first reachable cell by the pond is taken: %s)" % str(site2))
	t.check(plans0.size() == 1, "(one plan placed)")


# --- the engine's own answers ---------------------------------------------------

func _oracles(t) -> void:
	_oracle_preach_spot(t)
	_oracle_seats(t)
	_oracle_spot_ok(t)
	_oracle_dock(t)


func _wc(w: int) -> Vector2i:
	return Vector2i((w & 0xff) >> 1, ((w >> 8) & 0xff) >> 1)


func _ww(c: Vector2i) -> int:
	return ((c.x * 2) & 0xfe) | (((c.y * 2) & 0xfe) << 8)


func _oracle_preach_spot(t) -> void:
	var doc: Dictionary = t._oracle("preach_spot")
	if doc.is_empty():
		return
	var bad: Array = []
	var yes := 0
	for k in doc["cases"]:
		var blocked := {}
		for c in k["blocked"]:
			blocked[Vector2i(int(c[0]), int(c[1]))] = true
		var pre := {}
		for c in k["preached"]:
			pre[Vector2i(int(c[0]), int(c[1]))] = true
		var used: Array = []
		for v in k["used"]:
			used.append(null if int(v) < 0 else _wc(int(v)))
		var cell := _wc(int(k["cell"]))
		var r := GameAISim.preach_spot_core(cell, used,
			func(c: Vector2i) -> bool: return blocked.has(c),
			func(c: Vector2i) -> bool: return pre.has(c))
		var after: Array = []
		var want_after: Array = []
		for u in used:
			after.append(-1 if u == null else _ww(u))
		for v2 in k["used_after"]:
			want_after.append(int(v2))
		var ours := [1 if bool(r[0]) else 0, _ww(r[1])]
		var want_cell: int = int(k["out"][1])
		if ours[0] != int(k["out"][0]) or (ours[0] == 1 and ours[1] != want_cell) \
				or after != want_after:
			bad.append([str(k["cell"]), [k["out"], k["used_after"]], [ours, after]])
		yes += int(k["out"][0])
	t._oracle_verdict("preach_spot", doc, bad)
	t.check(yes > 1000, "preach_spot: the fixture finds a cell in %d cases" % yes)


func _oracle_seats(t) -> void:
	var doc: Dictionary = t._oracle("listener_seat")
	if doc.is_empty():
		return
	var tab: Array = Preaching.seat_table()
	var tbad: Array = []
	for i in range(48):
		var e: Array = doc["table"][i]
		if tab[i] != Vector2i(int(e[0]), int(e[1])):
			tbad.append([i, e, tab[i]])
	t.check(tbad.is_empty(), "listener_seat: all 48 table entries match the engine (%d off)" % tbad.size())
	var ppl = People.new()
	var pr = Preaching.new(ppl)
	var bad: Array = []
	var fbad: Array = []
	var none := 0
	for k in doc["cases"]:
		var made: Array = []
		var px := int(k["pr"][0])
		var py := int(k["pr"][1])
		var P: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 0, (px >> 9) & 127, (py >> 9) & 127)
		P["px"] = px
		P["py"] = py
		made.append(P)
		for i in k["taken"]:
			var pt: Vector2i = pr.seat_point(P, int(i))
			var v: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, (pt.x >> 9) & 127, (pt.y >> 9) & 127)
			v["px"] = pt.x
			v["py"] = pt.y
			ppl.set_state(v, 0x17)
			made.append(v)
		for d in k["decoys"]:
			var i2 := int(d[0])
			var pt2: Vector2i = pr.seat_point(P, i2)
			# A person ONE UNIT off the point in state 0x17, or ON it in another
			# state: neither occupies the seat (kind-0 decoys are not people).
			var off := 1 if (i2 % 2) == 0 else 0
			var v2: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1,
				((pt2.x + off) >> 9) & 127, (pt2.y >> 9) & 127)
			v2["px"] = (pt2.x + off) & 0xffff
			v2["py"] = pt2.y
			ppl.set_state(v2, 0x17 if off != 0 else 0x08)
			made.append(v2)
		var blocked := {}
		for c in k["blocked"]:
			blocked[Vector2i(int(c[0]), int(c[1]))] = true
		pr.point_blocked_hook = func(pt3: Vector2i) -> bool:
			return blocked.has(Vector2i((pt3.x >> 9) & 127, (pt3.y >> 9) & 127))
		var got: int = Preaching.choose_seat(int(k["dx"]), int(k["dy"]),
			func(i3: int) -> bool: return pr.seat_free(P, i3),
			func(i3: int) -> bool: return pr._seat_standable(P, i3))
		if got != int(k["out"]):
			bad.append([str(k["pr"]) + str(k["dx"]) + "," + str(k["dy"]), k["out"], got])
		if got < 0:
			none += 1
		if not (k["free"] as Array).is_empty():
			for i4 in range(48):
				var f: int = 1 if pr.seat_free(P, i4) else 0
				if f != (int(k["free"][i4]) & 1):
					fbad.append([i4, k["free"][i4], f])
					break
		for m in made:
			ppl.remove(m)
	t._oracle_verdict("listener_seat", doc, bad)
	t.check(fbad.is_empty(), "listener_seat: FUN_0049bc20 agrees seat by seat (%d off)" % fbad.size())
	t.check(none > 0 and none < 450, "listener_seat: the fixture has seatless cases (%d) and seated ones" % none)


func _oracle_spot_ok(t) -> void:
	var doc: Dictionary = t._oracle("preach_spot_ok")
	if doc.is_empty():
		return
	var ppl = People.new()
	var pr = Preaching.new(ppl)
	var bad: Array = []
	var fits := 0
	for k in doc["cases"]:
		var cell := Vector2i(int(k["cell"][0]), int(k["cell"][1]))
		var made: Array = []
		var me: Dictionary = _preacher(ppl, 0, cell)
		made.append(me)
		var pt := _centre(cell)
		var step: int = int(k["step"])
		var tower: bool = int(k["bld"]) != 0 and int(k["bsub"]) == 4 and int(k["b70"]) == 0
		pr.step_code_hook = func(_p, _x: int, _y: int) -> int: return step
		pr.tower_stand_hook = func(_p, _cx: int, _cy: int) -> bool: return tower
		for o in k["others"]:
			if int(o[0]) != 1:
				continue                       # a non-person thing: not a preacher
			var q: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS if int(o[1]) == 4 else Person.M_PERSON_SPY,
				1, cell.x, cell.y)
			_put(ppl, q, cell)
			made.append(q)
			q["preach"] = 3 if int(o[2]) != 0 else 0
			match String(o[3]):
				"same":
					q["pdest"] = Vector2i(cell.x * 512 + 100, cell.y * 512 + 300)
				"near":
					q["pdest"] = Vector2i((cell.x + 1) * 512 + 100, cell.y * 512 + 300)
				_:
					q["pdest"] = Vector2i(((cell.x + 40) & 127) * 512, ((cell.y + 9) & 127) * 512)
		var ours: int = 1 if pr.spot_ok(me, pt.x, pt.y, int(k["flag"]) != 0) else 0
		if ours != int(k["out"]):
			bad.append([str(k), k["out"], ours])
		fits += int(k["out"])
		for m in made:
			ppl.remove(m)
	t._oracle_verdict("preach_spot_ok", doc, bad)
	t.check(fits > 400 and fits < (doc["cases"] as Array).size() - 400,
		"preach_spot_ok: the fixture has fit (%d) and unfit spots" % fits)


func _oracle_dock(t) -> void:
	var doc: Dictionary = t._oracle("dock_test")
	if doc.is_empty():
		return
	var bad: Array = []
	var rejects := 0
	for k in doc["cases"]:
		var anchor := _wc(int(k["cell"]))
		var launch: Array = []
		for e in k["ents"]:
			if (int(e[1]) & 0x10) != 0:
				var lc := _wc(int(e[0]))
				launch = [[((lc.x - anchor.x + 64) & 127) - 64, ((lc.y - anchor.y + 64) & 127) - 64]]
				break
		var seen := []
		var accept := GameAISim.dock_accept_core(anchor, launch, func(x: int, y: int) -> int:
			seen.append(x | (y << 8))
			return int(k["count"]))
		var ours: int = 0 if accept else 1
		var dock_ok := true
		if int(k["dock"]) != -1:
			dock_ok = seen.size() == 1 and int(seen[0]) == (int(k["dock"]) & 0xffff)
		else:
			dock_ok = seen.is_empty()
		if ours != int(k["out"]) or not dock_ok:
			bad.append([str(k["cell"]) + "/" + str(k["ents"]), [k["out"], k["dock"]], [ours, seen]])
		rejects += int(k["out"])
	t._oracle_verdict("dock_test", doc, bad)
	t.check(rejects > 300 and rejects < (doc["cases"] as Array).size() - 100,
		"dock_test: the fixture has rejections (%d) and acceptances" % rejects)


# docs/battle_soak.md 4d (level 6, tick ~14,500): a preacher's scan attack on an
# enemy preacher INSIDE a guard tower. The preacher picker takes a tower man
# (FUN_0051ce50, 0x51d349) and the attack's live test reads only "deleted" and
# the type (0x51a8db..0x51a903, combat.md §31), so the attack keeps him and goes
# on to sub-state 2's footprint test: sub-state 6, the tower's door, a mode-2
# duel. Ours dropped him through the PICKER's indoors test on the first turn,
# the scan re-minted the attack on its next turn, and every mint ended the
# preacher's own sermon on the tick it began (569 times in one soak).
func _tower_target(t) -> void:
	const TowerOcc := preload("res://sim/TowerOccupant.gd")
	var c = Constants.new()
	if not c.load_file():
		t.skipped += 1
		return
	var w = t._spell_flat_world(400)
	var ppl = People.new(c)
	var bl = Buildings.new(c)
	bl.register(7, "obj118", 60, 60, 0, TowerOcc.BUILDING_TOWER, 1)
	bl.set_capacity(7, 1)
	var cb = Combat.new(ppl, w, c)
	cb.buildings = bl
	var occ: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 1, 60, 60)
	occ["flags"] = int(occ.get("flags", 0)) | 0x800000 | 0x4000      # inside, held
	occ["state"] = 21
	t.check(cb._bld_at(60, 60) == 7, "tower target: the occupant's cell is the tower's footprint")
	t.check(not cb.is_target({"owner": 0, "subtype": Person.M_PERSON_RELIGIOUS}, occ),
		"tower target: the PICKERS' test still skips an occupant (0x51eb9b)")
	var pr: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 0, 60, 57)
	pr["attack"] = occ
	var cmd := {"type": 0x15, "flags": 0x20, "auto": true, "hx": 120, "hy": 114, "rx": 4, "ry": 4}
	pr["acmd"] = cmd.duplicate()
	pr["phase"] = 0
	cb.events.clear()
	cb._approach_one(pr)
	var kinds: Array = cb.events.map(func(e): return String(e["kind"]))
	t.check(not kinds.has("attack_done"),
		"tower target: the attack walk does not drop a held target who is inside (live test 0x51a903) %s" % str(kinds))
	t.check(kinds.has("footprint_attack") and cb.states.has_machine(pr),
		"tower target: ...it hands him to sub-state 6, the tower's door (0x51aead) %s" % str(kinds))
	# Control: a DEAD occupant is dropped (the live test's "deleted" half).
	var pr2: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 0, 61, 57)
	var occ2: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 1, 60, 60)
	occ2["flags"] = int(occ2.get("flags", 0)) | 0x800000 | 0x4000
	occ2["dead"] = true
	pr2["attack"] = occ2
	pr2["acmd"] = cmd.duplicate()
	pr2["phase"] = 0
	cb.events.clear()
	cb._approach_one(pr2)
	var kinds2: Array = cb.events.map(func(e): return String(e["kind"]))
	t.check(kinds2.has("attack_done") and not is_same(pr2.get("attack"), occ2),
		"tower target: control - a dead occupant is dropped (and the re-pick may take the live one) %s" % str(kinds2))
