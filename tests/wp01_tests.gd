extends RefCounted
#
# Work package WP01 of docs/gap-register.md (people: gathering, movement,
# routing, door queues). One section per register row; each is staged against
# the real sim code. run_tests.gd's test_wp01 hands itself in as `t`.

const IdleSim = preload("res://sim/Idle.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const DoorQueue = preload("res://sim/DoorQueue.gd")


func run(t) -> void:
	print("\n[WP01: people, gathering, movement, routing]")
	_slot_release(t)
	_gather_walk(t)
	_flatten_pose(t)
	_site_sweep(t)
	_face_camera(t)
	_queue_spot(t)
	_plan_failed(t)
	_pass_ctx(t)
	_formation_speed(t)
	_default_state(t)
	_half_relief(t)


func _idle(t, h := 200) -> Array:
	var ppl = People.new()
	var idle = IdleSim.new()
	idle.people = ppl
	idle.world = t._spell_flat_world(h)
	ppl.idle = idle
	var r := [7]
	idle.rand = func() -> int:
		r[0] = (r[0] * 1103515245 + 12345) & 0x7fffffff
		return r[0] >> 8
	return [ppl, idle]


# WP01-18: the enter prologue FUN_004d2740 calls FUN_004d47d0 on every state
# change; a state whose byte-0 flag 4 is set gives up the standing slot,
# unless the person type has flag 4 (the shaman).
func _slot_release(t) -> void:
	var rig := _idle(t)
	var ppl = rig[0]
	var idle = rig[1]
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	b["node"] = true
	for i in range(3):
		idle.turn()
	t.check(b.has("stand"), "WP01-18: staged: the brave holds a standing slot")
	t.check(Person.state_releases_slot(0x19, Person.M_PERSON_BRAVE), "WP01-18: melee (25) has byte-0 flag 4")
	t.check(not Person.state_releases_slot(1, Person.M_PERSON_BRAVE), "WP01-18: state 1 does not")
	t.check(not Person.state_releases_slot(0x19, Person.M_PERSON_MEDICINE_MAN),
		"WP01-18: the shaman's type flag 4 exempts her")
	ppl.set_state(b, 1)
	t.check(b.has("stand"), "WP01-18: entering state 1 keeps the slot")
	ppl.set_state(b, 0x19)
	t.check(not b.has("stand"), "WP01-18: entering melee releases the slot (0x4d284f)")
	var s: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 44, 44)
	s["stand"] = {"cell": Vector2i(44, 44), "sub": 5, "has": false}
	ppl.set_state(s, 0x19)
	t.check(s.has("stand"), "WP01-18: the shaman keeps hers through the same change")


# WP01-01: command 7 sub-state 0 (0x4340ba). Entry: the walk pose and speed
# roll 0x4d4f40 (the route itself is the command start's, 0x4332ec). The window
# is strict `<` 0x838 on both axes, tested on the entry turn and on turns with
# the person's own +0x2e even.
func _gather_walk(t) -> void:
	var r: Dictionary = t._pc_rig()
	var PC = r["PC"]
	var pc = r["pc"]
	r["k"].add_tree(30, 30, -1, 1)
	var rolled := [0]
	pc.roll_speed = func(_p) -> void: rolled[0] += 1
	pc.walk = func(_p, _c) -> void: pass       # he stands where he is put
	pc.walking = func(_p) -> bool: return true   # ...still walking (no ARRIVAL FALLBACK)
	var tx := 30 * 512 + 256
	var ty := 30 * 512 + 256
	var b: Dictionary = t._pc_spawn(r, 2, 0, 20, 30)
	b["px"] = tx - 0x838                         # exactly on the boundary
	b["py"] = ty
	b["phase"] = 2
	pc.push(b, PC.new_command(PC.CMD_GATHER, {"x": tx, "y": ty, "flags": 0}))
	pc.step(b)
	t.eq(rolled[0], 1, "WP01-01: sub 0's entry rolls the walking speed (0x4340cd)")
	t.eq(int(PC.head(b)["sub"]), 0, "WP01-01: 0x838 off is NOT inside (strict <, 0x4340f4)")
	b["px"] = tx - 0x837
	b["phase"] = 3                               # odd, and not the entry turn
	pc.step(b)
	t.eq(int(PC.head(b)["sub"]), 0, "WP01-01: inside, but +0x2e odd: no test (0x4340db)")
	b["phase"] = 4
	pc.step(b)
	t.eq(int(PC.head(b)["sub"]), 1, "WP01-01: inside on an even +0x2e: sub 1")
	t.eq(rolled[0], 1, "WP01-01: ...the roll is the entry's only")
	# Sub 2: the 0x70 window on +0x2e even only, the entry turn included.
	pc.step(b)                                   # sub 1: the search finds the tree
	t.eq(int(PC.head(b)["sub"]), 2, "WP01-01: staged: sub 2")
	b["px"] = tx - 0x6f
	b["phase"] = 5
	pc.step(b)
	t.eq(rolled[0], 2, "WP01-01: sub 2's entry rolls the speed too (0x4341f0)")
	t.eq(int(PC.head(b)["sub"]), 2, "WP01-01: sub 2 on an odd +0x2e waits, entry or not (0x434202)")
	b["px"] = tx - 0x70
	b["phase"] = 6
	pc.step(b)
	t.eq(int(PC.head(b)["sub"]), 2, "WP01-01: 0x70 off the source is not inside (strict)")
	b["px"] = tx - 0x6f
	b["phase"] = 8
	pc.step(b)
	t.eq(int(PC.head(b)["sub"]), 3, "WP01-01: inside 0x70 on an even turn: the chop")


# WP01-13: job 8 step 7's first turn (0x49734f..0x497358) is the straight steer
# and then FUN_004d4f40, whose pose is run row 5 for a man carrying wood.
func _flatten_pose(t) -> void:
	var Buildings = load("res://sim/Buildings.gd")
	var Construction = load("res://sim/Construction.gd")
	var Constants = load("res://sim/GameConstants.gd")
	var c = Constants.new()
	c.load_file()
	var b = Buildings.new(c)
	var con = Construction.new(c, b.types)
	if not b.has_data() or not con.has_data():
		t.check(false, "WP01-13: footprints.json / building_types.json needed")
		return
	con.speed_base = {2: 70}
	var w = t._spell_flat_world(400)
	w.set_alt(65, 65, 520)
	var ppl = People.new()
	ppl._world = w
	var id: int = con.place(1, 64, 64, 0, 0, b, "obj145")
	var p: Dictionary = con.get_plan(id)
	p["pad"] = 400
	p["pad_set"] = true
	con._buildings = b
	var m: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 64, 63)
	con.join(id, m)
	m["job"] = Construction.JOB_FLATTEN
	m["job_step"] = 0
	m["rejob"] = true
	m["carrying"] = 100
	var pose := ""
	for _i in range(40):
		m["phase"] = (int(m["phase"]) + 1) & 0xff
		con.turn(w, ppl, b)
		if int(m.get("job_step", 0)) == Construction.FL_PICK and not bool(m.get("job_entry", true)):
			pose = String(m.get("fanim", ""))      # step 7 has run its first turn
			break
	t.eq(pose, "run_wood", "WP01-13: a carrier walks to his stomp point in run_wood (0x497358)")


# WP01-04: FUN_004e3300, called by the plan placement (0x4b93ab): AVAILABLE,
# unlocked people on cells cx-4..cx+3 (each axis) go into stand-aside 0x23.
func _site_sweep(t) -> void:
	var rig := _idle(t)
	var ppl = rig[0]
	var idle = rig[1]
	var inside: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 63, 63)    # cx+3
	var low: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 56, 59)       # cx-4: any owner
	var past: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 64, 60)      # cx+4: outside
	var busy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 61, 61)      # state 10, no slot
	var locked: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 59, 61)
	for q in [inside, low, past, locked]:
		q["node"] = true
	for _i in range(3):
		idle.turn()
	t.check(inside.has("stand") and low.has("stand") and past.has("stand"),
		"WP01-04: staged: the idle three hold standing slots (state 19)")
	busy["ordered"] = true
	busy.erase("stand")
	locked["flags"] = int(locked.get("flags", 0)) | Person.FLAG_LOCKED
	var n: int = ppl.stand_aside_box(60, 60, [])
	t.eq(int(inside["state"]), Person.STATE_STAND_ASIDE, "WP01-04: a standing man at cx+3 stands aside")
	t.eq(int(low["state"]), Person.STATE_STAND_ASIDE, "WP01-04: ...and one of another tribe at cx-4")
	t.check(int(past["state"]) != Person.STATE_STAND_ASIDE, "WP01-04: cx+4 is outside the 8x8")
	t.check(int(busy["state"]) != Person.STATE_STAND_ASIDE, "WP01-04: state 10 is not AVAILABLE (flag 8)")
	t.check(int(locked["state"]) != Person.STATE_STAND_ASIDE, "WP01-04: a locked person (+0x0c & 0x100000) is left")
	t.eq(n, 2, "WP01-04: two swept")


# WP01-15: FUN_004eee50 held to the exe case by case (gamedata/oracle/face_camera.json).
func _face_camera(t) -> void:
	var fx: Dictionary = t._oracle("face_camera")
	if fx.is_empty():
		t.check(false, "WP01-15: gamedata/oracle/face_camera.json missing")
		return
	var bad := 0
	var first := ""
	for c in fx["cases"]:
		var p := {"flags": int(c[0]), "px": int(c[1]), "py": int(c[2]),
			"panic_dir": 0x1234, "facing": 0x1234, "drawn": 0x1234}
		var a := People.face_camera_angle(int(c[1]), int(c[2]), Vector2i(int(c[3]), int(c[4])), int(c[5]))
		People.face_camera_writes(p, a, int(c[6]) != 0)
		if int(p["panic_dir"]) != int(c[7]) or int(p["facing"]) != int(c[8]) or int(p["drawn"]) != int(c[9]):
			bad += 1
			if first == "":
				first = "%s -> %s %s %s" % [str(c), p["panic_dir"], p["facing"], p["drawn"]]
	t.eq(bad, 0, "WP01-15: face_camera, %d engine cases (first miss: %s)" % [fx["cases"].size(), first])


# WP01-07: FUN_00409710 held to the exe case by case (gamedata/oracle/queue_spot.json).
func _queue_spot(t) -> void:
	var fx: Dictionary = t._oracle("queue_spot")
	var fp = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/footprints.json"))
	if fx.is_empty() or not (fp is Dictionary):
		t.check(false, "WP01-07: queue_spot.json / footprints.json missing")
		return
	var shapes: Array = fp["shapes"]
	var bo: Array = DoorQueue.blob_for(shapes)
	t.eq((bo[0] as PackedByteArray).size(), int(fp["mask_bytes"]), "WP01-07: the packed masks are SHAPES.DAT's mask array")
	var bad := 0
	var first := ""
	for c in fx["cases"]:
		var sid := int(c[0])
		var got: Vector2i = DoorQueue.spot(shapes[sid], bo[0], int(bo[1][sid]), int(c[2]), int(c[3]), int(c[4]))
		if got != Vector2i(int(c[5]), int(c[6])):
			bad += 1
			if first == "":
				first = "%s -> %s" % [str(c), got]
	t.eq(bad, 0, "WP01-07: queue_spot, %d engine cases (first miss: %s)" % [fx["cases"].size(), first])

	# Wiring (command 8 sub 3, 0x434865..0x434928): a man joining a trainer's
	# queue walks to spot(+0xaa); when the head is admitted the others' places
	# move up and each re-aims at his new spot.
	var c = load("res://sim/GameConstants.gd").new()
	if not c.load_file():
		t.skipped += 1
		return
	var m = load("res://Main.gd").new()
	m.world = t._spell_flat_world(200)
	m.people = People.new(c)
	m._engine_walker = true
	var Buildings = load("res://sim/Buildings.gd")
	var bl = Buildings.new(c)
	bl.register(1, "obj141", 64, 64, 0, 7, 0)
	bl.set_capacity(1, 1)
	m.buildings = bl
	m.units = []
	var bb: Dictionary = bl.items[1]
	var men: Array = []
	for i in range(3):
		var u: Dictionary = m.people.spawn(Person.M_PERSON_BRAVE, 0, 70 + i, 70)
		u.merge({"kind": "brave", "hx": 70 + i, "hy": 70, "t": 1.0, "tx": 70 + i, "ty": 70,
			"pause": 0.0, "phase": 0}, true)
		m.units.append(u)
		m._join_trainer_queue(u, 1)
		men.append(u)
	var ok := 0
	for i in range(3):
		var sp: Vector2i = DoorQueue.spot_for(bl, bb, i)
		if men[i].get("queue_goal", Vector2i(-1, -1)) == sp and bool(men[i].get("ordered", false)) \
				and int(men[i]["ox"]) == (sp.x >> 9) & 127 and int(men[i]["oy"]) == (sp.y >> 9) & 127:
			ok += 1
	t.eq(ok, 3, "WP01-07: each of three queuers walks to his own spot (place 0, 1, 2)")
	t.check(DoorQueue.spot_for(bl, bb, 0) == bl.door_units(bb),
		"WP01-07: spot 0 is the door point (FUN_004044b0)")
	t.check(DoorQueue.spot_for(bl, bb, 1) != DoorQueue.spot_for(bl, bb, 2),
		"WP01-07: places 1 and 2 are different spots")
	bl.queue_admit(1)
	# E1 (hut_walk_in.md 1.1a): the admission's rebuild hands +0xa9 = 2 to the
	# new place 0 (0x43475b); each countdown runs out on its owner's second
	# turn, re-reads the place from his predecessor and hands 2 behind him
	# (0x434af9..0x434b92) — thing order is newest first, so one person every
	# two turns.
	var places: Array = []
	for _turn in range(4):
		m._queue_countdowns(1, bb)
		places.append([int(men[1].get("q_place", -1)), int(men[2].get("q_place", -1))])
	t.eq(places, [[1, 2], [0, 2], [0, 2], [0, 1]],
		"WP01-07: the head admitted, the second man becomes place 0 on turn 2, the third place 1 on turn 4")
	t.check(men[1].get("queue_goal") == DoorQueue.spot_for(bl, bb, 0),
		"WP01-07: ...the second walks to spot 0")
	t.check(men[2].get("queue_goal") == DoorQueue.spot_for(bl, bb, 1),
		"WP01-07: ...and the third re-aims at spot 1")
	m.free()


# WP01-11: the cant-get-there mark +0x10 & 0x10000000. A commanded walk whose
# plan fails raises it (FUN_004ea970 0x4ead8e; Main._order_unit) and the
# close-in FUN_00439850 answers 3 for it whatever else it found, clearing it
# (0x4399e2..0x4399f3); the close-in's fresh walk start clears it first.
func _plan_failed(t) -> void:
	var Combat = load("res://sim/Combat.gd")
	var AttackStates = load("res://sim/AttackStates.gd")
	var AttackCommand = load("res://sim/AttackCommand.gd")
	var cb = Combat.new()
	var st = AttackStates.new(cb)
	var fails := [false]
	st.walk = func(p, _c) -> void:
		if fails[0]:
			p["flags2"] = int(p["flags2"]) | AttackCommand.FLAG_PLAN_FAILED
	var p := {"gx": 40, "gy": 40, "flags2": AttackCommand.FLAG_PLAN_FAILED, "ordered": true}
	var s := {"close_fresh": true, "t70": 0, "goal": Vector2i(0, 0), "walk_cell": Vector2i(-1, -1)}
	var tgt := {"subtype": 2, "gx": 50, "gy": 40, "px": 50 * 512 + 256, "py": 40 * 512 + 256}
	t.eq(st._close(p, s, tgt, 0xe0), 0, "WP01-11: a stale bit is cleared by the fresh walk start: walking (0)")
	fails[0] = true
	s["close_fresh"] = true
	s["walk_cell"] = Vector2i(-1, -1)          # a new walk (the target moved cell)
	t.eq(st._close(p, s, tgt, 0xe0), 3, "WP01-11: a failed plan on the close-in's walk answers 3")
	t.eq(int(p["flags2"]) & AttackCommand.FLAG_PLAN_FAILED, 0, "WP01-11: ...and the answer clears the bit")
	p["flags2"] = AttackCommand.FLAG_PLAN_FAILED
	t.eq(st._close(p, s, null, 0xe0), 3, "WP01-11: the bit outranks 'target gone' (2): the test runs on every path")
	# Main raises it on a failed commanded plan, and a fresh walk start clears it.
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("if bool(pr.get(\"failed\", false)) and Person.command_type(u) != Person.CMD_NONE:\n\t\t\tf2 |= AttackCommand.FLAG_PLAN_FAILED"),
		"WP01-11: Main._order_unit raises the bit on a failed commanded plan")


# WP01-10: the walker's pass-through context (FUN_00517f10's bits) for a
# dismantler (bit 0x4, FUN_00497a30) and a close-in (bit 0x10000 alone,
# FUN_00439850's entry `& 0xfffefff8 | 0x10000`).
func _pass_ctx(t) -> void:
	var c = load("res://sim/GameConstants.gd").new()
	if not c.load_file():
		t.skipped += 1
		return
	var PT = load("res://sim/PassThrough.gd")
	var PCmd = load("res://sim/PersonCommands.gd")
	var m = load("res://Main.gd").new()
	var bl = load("res://sim/Buildings.gd").new(c)
	bl.register(1, "obj141", 64, 64, 0, 7, 0)
	m.buildings = bl
	var cell: Vector2i = (bl.items[1]["cells"] as Array)[0]
	var d := {"owner": 0, "subtype": 2, "gx": 60, "gy": 60}
	d["cmds"] = [PCmd.new_command(PCmd.CMD_DISMANTLE, {"building": 1})]
	var cx: Dictionary = m._walker_pass_ctx(d)
	t.eq(int(cx.get("bits", 0)), PT.BIT_JOB_ANY, "WP01-10: a dismantler carries bit 0x4 (0x497bb0)")
	t.eq(int(cx.get("job_building", -1)), 1, "WP01-10: ...with +0x89 = the building")
	var tgt := {"gx": cell.x, "gy": cell.y}
	var a := {"owner": 0, "subtype": 3, "gx": 60, "gy": 60, "to_hut": 1,
		"atk": {"sub": 2, "target": tgt}}
	var ca: Dictionary = m._walker_pass_ctx(a)
	t.eq(int(ca.get("bits", 0)), PT.BIT_TARGET, "WP01-10: a close-in carries 0x10000 alone (& 0xfffefff8)")
	t.eq(int(ca.get("target_building", -1)), 1, "WP01-10: ...and the building on the target's cell")
	t.check(PT.passes(ca, 1, false, 1), "WP01-10: ...which he may cross")
	a["atk"]["sub"] = 0
	t.eq(int(m._walker_pass_ctx(a).get("bits", 0)), PT.BIT_JOB_IDLE, "WP01-10: sub-state 0's walk is no close-in")
	var s2 := {"owner": 0, "subtype": 3, "gx": 60, "gy": 60, "attack": tgt}
	t.eq(int(m._walker_pass_ctx(s2).get("target_building", -1)), 1, "WP01-10: the scan's approach is a close-in too")
	m.free()


# WP01-17: an engine walker's formation view takes his own commanded speed
# (FUN_004d4f40's roll) and leaves +0x65 to his mover; the hop lasts one play
# of the JUMP animation, (selector.step + 1) * frames turns.
func _formation_speed(t) -> void:
	var FW = load("res://sim/FormationWalk.gd")
	var ppl = People.new()
	var fw = FW.new(ppl)
	fw.speed_base = {2: 48}
	var u: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	u.merge({"ordered": true, "ox": 50, "oy": 40, "path": [], "path_i": 0,
		"ew": true, "speed": 53, "unblocked": 7, "px": 40 * 512 + 256, "py": 40 * 512 + 256}, true)
	var v: Dictionary = fw._view(u, true)
	t.eq(int(v["spd"]), 53, "WP01-17: an engine walker's +0x5f is his walk start's roll, not the speed word")
	fw._views.clear()
	u.erase("ew")
	t.eq(int(fw._view(u, true)["spd"]), 48, "WP01-17: a cell-glide walker keeps the speed word stand-in")
	var Combat = load("res://sim/Combat.gd")
	var cb = Combat.new()
	var want: int = cb.anim_id_len(38)
	t.check(want > 0, "WP01-17: staged: S_ANIM_BRAVE_JUMP has a length (%d turns)" % want)
	fw.hop_len = func(aid: int) -> int: return cb.anim_id_len(aid)
	t.eq(int(fw.f.hop_frames.call({"sub": 2})), want, "WP01-17: the hop lasts one JUMP play")
	t.eq(int(fw.f.hop_frames.call({"sub": 6})), cb.anim_id_len(42),
		"WP01-17: ...the firewarrior's (step 1) twice his frames")
	# +0x65: a member's or an engine walker's is the mover's; the pass adds none.
	u["ew"] = true
	u["unblocked"] = 7
	fw.world = t._spell_flat_world(200)
	u["cmds"] = [{"type": 3}]
	fw.turn()
	t.eq(int(u.get("unblocked", 0)), 7, "WP01-17: the formation pass does not count an engine walker's +0x65")
	u.erase("ew")
	fw.turn()
	t.eq(int(u.get("unblocked", 0)), 8, "WP01-17: ...a cell-glide walker's is counted there (the stand-in)")


# WP01-23: FUN_004e32a0 default_state_for — 0x29 when celebrating, else the
# person type's byte +1, held against the exe's own table bytes.
func _default_state(t) -> void:
	var bt = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/building_types.json"))
	if not (bt is Dictionary):
		t.check(false, "WP01-23: building_types.json needed")
		return
	var bad := 0
	for k in range(9):
		var raw: PackedByteArray = String(bt["persons"][str(k)]["raw"]).hex_decode()
		if Person.default_state_for(k, false) != int(raw[1]):
			bad += 1
	t.eq(bad, 0, "WP01-23: default_state_for = byte +1 of every person record (0x5a7065 + 0x32*model)")
	t.eq(Person.default_state_for(Person.M_PERSON_BRAVE, true), 0x29, "WP01-23: celebrating: 0x29")
	t.eq(Person.default_state_for(Person.M_PERSON_BRAVE, false), 0x11, "WP01-23: a brave's job done: 17")


# WP01-08: FUN_00422bd0, one half-cell of the passability bitmaps, held to the
# exe case by case; and the consumers: a point reads its half-cell's bit, a cell
# (FUN_00518200) needs all four.
func _half_relief(t) -> void:
	var Phys = load("res://sim/EnginePhysics.gd")
	var fx: Dictionary = t._oracle("half_relief")
	if fx.is_empty():
		t.check(false, "WP01-08: half_relief.json missing")
		return
	var bad := 0
	var first := ""
	for c in fx["cases"]:
		var v: Array = []
		for k in 4:
			var a := int(c[k]) & 0xffff
			v.append(a - 0x10000 if a >= 0x8000 else a)
		var got: bool = Phys.half_relief_ok_raw(v[0], v[1], v[2], v[3], int(c[4]) != 0,
			int(c[5]), int(c[6]), int(c[7]))
		if got != (int(c[8]) != 0):
			bad += 1
			if first == "":
				first = str(c)
	t.eq(bad, 0, "WP01-08: half_relief, %d engine cases (first miss: %s)" % [fx["cases"].size(), first])
	# A cell with one high corner: the split bit gives that corner a triangle of
	# its own, so the far half-cell is flat and passes while the cell does not.
	var w = t._spell_flat_world(200)
	w.set_alt(41, 41, 200 + 600)                   # corner d of cell (40,40)
	t.check(Phys.split_bit(w, 40, 40), "WP01-08: staged: the outlier corner takes the split")
	t.check(Phys.passable_at(w, 40 * 512 + 64, 40 * 512 + 64), "WP01-08: the half-cell at corner a is flat (triangle a,c,b)")
	t.check(not Phys.passable_at(w, 40 * 512 + 448, 40 * 512 + 448), "WP01-08: ...the one at the high corner is not")
	t.check(not Phys.cell_mask_ok(w, 40, 40), "WP01-08: FUN_00518200 needs all four bits: the cell fails")
