extends RefCounted
#
# The person / idle / path residue of 2026-10-21 (idle_movement.md 17). One
# section per brief item; each is staged against the real sim code. Its own
# file; run_tests.gd's test_idle_residue hands itself in as `t`.

const IdleSim = preload("res://sim/Idle.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const PassThrough = preload("res://sim/PassThrough.gd")
const RoutePlanner = preload("res://sim/RoutePlanner.gd")


func run(t) -> void:
	print("\n[idle residue 17: pulses, keep-off cells, fidgets, ...]")
	_pulses(t)
	_keep_off(t)
	_fidgets(t)
	_speeds(t)
	_pass_through(t)
	_route_report(t)
	_heading(t)
	_tornado_pickup(t)


func _idle(t, h := 200) -> Array:
	var ppl = People.new()
	var idle = IdleSim.new()
	idle.people = ppl
	idle.world = t._spell_flat_world(h)
	var r := [7]
	idle.rand = func() -> int:
		r[0] = (r[0] * 1103515245 + 12345) & 0x7fffffff
		return r[0] >> 8
	return [ppl, idle]


# 17.2: +0x0c bits 0x4 / 0x2000 are pulses; state 19 and state 17 read them.
func _pulses(t) -> void:
	var rig := _idle(t)
	var ppl = rig[0]
	var idle = rig[1]
	# --- the pulse is the think's view, cleared at its foot
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	b["node"] = true
	ppl.notify(People.AREA_GROUND_MOVED, 40, 40, 1)
	t.check((int(b["flags"]) & Person.FLAG_GROUND_MOVED) != 0, "17.2: a land notice sets 0x4 on him")
	ppl.turn()
	t.eq(int(b["pulse"]), Person.FLAG_GROUND_MOVED, "17.2: his think sees the pulse")
	t.eq(int(b["flags"]) & Person.FLAG_PULSES, 0, "17.2: ...and the foot of the think clears it")
	ppl.turn()
	t.eq(int(b["pulse"]), 0, "17.2: seen exactly once")

	# --- state 19, far from his target: knocked / ground moved -> back to 17
	for i in range(3):
		idle.turn()
	t.check(b.has("stand"), "17.2: staged: he is in a standing slot")
	var sl: Dictionary = b["stand"]
	sl["sub"] = 5
	sl["has"] = true
	sl["cell"] = Vector2i(40, 40)
	sl["slot"] = 1
	b["px"] = 40 * 512 + 256 + 0x400            # two cells' worth off
	b["pulse"] = Person.FLAG_KNOCKED
	idle.turn()
	t.check(not b.has("stand"), "17.2: a knock far from the slot drops the slot (state 19 -> 17)")

	# --- ...but within 0x238 of the target only the turn is skipped
	idle.turn()
	var s2: Dictionary = b["stand"]
	s2["sub"] = 5
	s2["has"] = true
	s2["cell"] = Vector2i(40, 40)
	s2["slot"] = 1
	var c := IdleSim.cell_centre(Vector2i(40, 40))
	b["px"] = c.x
	b["py"] = c.y
	b["pulse"] = Person.FLAG_GROUND_MOVED
	idle.turn()
	t.check(b.has("stand") and int(b["stand"]["sub"]) == 5,
		"17.2: near the slot a pulse only skips the sub-state's work")

	# --- state 17 (the cross-cell walk, sub 11): destination gone bad -> re-think AT ONCE
	var dst := Vector2i(44, 40)
	b["stand"] = {"sub": 11, "cell": dst, "slot": 1, "lay": 1, "has": true,
		"reslot": false, "timer": 0, "speed": 0, "pause": 0, "bored": 0}
	b["ordered"] = true
	b["phase"] = 3                               # NOT the 1-in-16 turn
	b["pulse"] = 0
	idle.turn()
	t.check(bool(b["ordered"]) and b.has("stand"), "17.2: a good destination keeps walking")
	for dy in range(-3, 5):
		for dx in range(-3, 5):
			idle.world.set_alt(dst.x + dx, dst.y + dy, 0)   # lowered into the sea
	t.check(not idle.standable(dst), "17.2: staged: the destination is no longer standable")
	idle.turn()
	t.check(bool(b["ordered"]) and b.has("stand"),
		"17.2: ...but with no pulse and not the 16th turn he does not look")
	b["pulse"] = Person.FLAG_GROUND_MOVED
	idle.turn()
	t.check(not bool(b["ordered"]) and not b.has("stand"),
		"17.2: land moved this turn: the walk is dropped on the SAME turn")

	# --- the sidestep clause: once in 16 turns
	idle.turn()
	b["stand"] = {"sub": 11, "cell": dst, "slot": 1, "lay": 1, "has": true,
		"reslot": false, "timer": 0, "speed": 0, "pause": 0, "bored": 0}
	b["ordered"] = true
	b["pulse"] = 0
	b["flags"] = int(b["flags"]) | 0x800
	b["phase"] = 5
	idle.turn()
	t.check(bool(b["ordered"]), "17.2: sidestepping, off-beat: no re-check")
	b["phase"] = 16
	idle.turn()
	t.check(not bool(b["ordered"]), "17.2: sidestepping, (+0x2e & 0xf) == 0: re-check")


# 17.3: cell flag 0x4000.
func _keep_off(t) -> void:
	const Construction = preload("res://sim/Construction.gd")
	var GameConstants = load("res://sim/GameConstants.gd")
	var Buildings = load("res://sim/Buildings.gd")
	var c = GameConstants.new()
	if not c.load_file():
		t.skipped += 1
		print("  (skip: no gamedata/constants.json)")
		return
	var rig := _idle(t)
	var ppl = rig[0]
	var idle = rig[1]
	var bld = Buildings.new(c)
	var con = Construction.new(c, bld.types)
	idle.buildings = bld
	var id: int = con.place(1, 64, 64, 0, 0, bld, "obj145")
	var door: Vector2i = bld.door_cell(con.get_plan(id))
	t.check(door.x >= 0, "17.3: staged: the plan has a door cell")
	t.check(idle.takes_slots(door), "17.3: before the shape exists the door cell takes slots")
	idle.plan_event({"kind": "placed", "plan": id}, con)
	t.check(idle.world.keep_off_at(door.x, door.y), "17.3: the plan's shape sets 0x4000 on its door cell")
	t.check(not idle.takes_slots(door), "17.3: ...and the slot test refuses it")
	t.check(idle.standable(door), "17.3: ...while FUN_00518200 (standable) does not read 0x4000")
	# a brave standing there finds a slot somewhere else
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, door.x, door.y)
	b["node"] = true
	var f: Array = idle.find_slot(b)
	t.check(not f.is_empty() and f[0] != door, "17.3: idlers stay off the doorway")
	idle.plan_event({"kind": "abandoned", "plan": id}, con)
	t.check(not idle.world.keep_off_at(door.x, door.y), "17.3: the shape's delete clears it")
	t.check(idle.takes_slots(door), "17.3: ...and the cell takes slots again")
	# job 4's mark is never cleared
	idle.plan_event({"kind": "shoo", "plan": id, "gx": 70, "gy": 70}, con)
	t.check(idle.world.keep_off_at(70, 70) and not idle.takes_slots(Vector2i(70, 70)),
		"17.3: a cell a crew member just cleared of idlers is marked")
	idle.plan_event({"kind": "complete", "plan": id}, con)
	t.check(idle.world.keep_off_at(70, 70), "17.3: ...and nothing clears the job-4 mark (the leak)")
	# the NO_ENTRY half of 0x4206
	idle.world.no_entry.resize(PopWorld.CELLS)
	idle.world.no_entry[PopWorld.idx(80, 80)] = 1
	idle.world.no_entry_count = 1
	t.check(not idle.takes_slots(Vector2i(80, 80)), "17.3: 0x4 (the fence) is in the same refusal")


# 17.4: every subtype's fidget runs on the brave scratch record's 12 frames.
func _fidgets(t) -> void:
	var rig := _idle(t)
	var ppl = rig[0]
	var idle = rig[1]
	idle.anim_len = func(aid: int) -> int:
		return {0xa1: 12, 0xa2: 14, 0xa3: 29}[aid]
	var want := {Person.M_PERSON_BRAVE: 13, Person.M_PERSON_WARRIOR: 13,
		Person.M_PERSON_SUPER_WARRIOR: 25}
	for st in want:
		var p: Dictionary = ppl.spawn(st, 0, 40, 40)
		p["node"] = true
		var s := {"sub": 10, "cell": Vector2i(40, 40), "slot": 1, "lay": 1, "has": true,
			"reslot": false, "timer": 0, "speed": 0, "pause": 0, "bored": 0}
		p["stand"] = s
		idle._fidget(p, s)
		t.eq(int(s["timer"]), int(want[st]), "17.4: subtype %d fidget timer" % st)
		t.eq(String(p["fanim"]), "fidget", "17.4: ...and it plays the fidget anim")
		# run the timer out
		var turns := 0
		var stood_early := -1
		p["phase"] = 1
		while int(s["sub"]) == 10 and turns < 60:
			idle._stand_turn(p)
			turns += 1
			if stood_early < 0 and String(p["fanim"]) == "stand" and int(s["sub"]) == 10:
				stood_early = turns
		t.eq(turns, int(want[st]), "17.4: subtype %d fidgets exactly %d turns" % [st, int(want[st])])
		if st == Person.M_PERSON_BRAVE:
			t.eq(stood_early, 11, "17.4: the brave's 12-frame play ends two turns early: stand row, keep waiting")
		else:
			t.eq(stood_early, -1, "17.4: the press-up is cut off by the timer, never finishes")


# 17.6: the movement-class fields.
func _speeds(t) -> void:
	const Combat = preload("res://sim/Combat.gd")
	const Phys = preload("res://sim/EnginePhysics.gd")
	var GameConstants = load("res://sim/GameConstants.gd")
	var c = GameConstants.new()
	var have_c: bool = c.load_file()
	# the brave walk: 70 + rng % 17 (the compiled 64 is patched at load)
	var rig := _idle(t)
	var idle = rig[1]
	var lo := 999
	var hi := 0
	var b0: Dictionary = (rig[0] as People).spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	for i in range(400):
		var v: int = idle.roll_speed(b0)
		lo = mini(lo, v)
		hi = maxi(hi, v)
	t.eq(lo, 70, "17.6: the brave's walk roll starts at the PATCHED base 70, not the compiled 64")
	t.eq(hi, 86, "17.6: ...and spans 70 + rng % 17 (70..86)")
	t.eq(int(Combat.SPEED[Person.M_PERSON_BRAVE]), 70, "17.6: Combat's walk base is the patched one")
	if have_c:
		t.eq(c.geti("BRAVE_SPEED", 0), 70, "17.6: staged: constant.dat says 70")
		for st in [2, 3, 4, 5, 6, 7]:
			var nm: String = ["", "", "BRAVE", "WARRIOR", "RELIGIOUS", "SPY", "SUPER_WARRIOR",
				"MEDICINE_MAN"][st]
			t.eq(int(Combat.SPEED[st]), c.geti(nm + "_SPEED", -1),
				"17.6: Combat.SPEED[%s] = constant.dat's %s_SPEED" % [st, nm])
	# +0x06: the duel's close-in rolls from the RUN speed
	var ppl2 = People.new()
	var w = t._spell_flat_world(200)
	var combat = Combat.new(ppl2, w, c if have_c else null)
	var lo2 := 999
	var hi2 := 0
	var sw := ppl2.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, 30, 30)
	for i in range(300):
		var v2: int = combat.duel_run_speed(b0)
		lo2 = mini(lo2, v2)
		hi2 = maxi(hi2, v2)
	t.eq(lo2, 110, "17.6: a brave's duel run starts at 110")
	t.eq(hi2, 110 + 26, "17.6: ...110 + rng % 27")
	var sw_hi := 0
	b0["flags3"] = int(b0.get("flags3", 0)) | Person.FLAG3_BLOODLUST
	for i in range(300):
		sw_hi = maxi(sw_hi, combat.duel_run_speed(b0))
	t.eq(sw_hi, 136, "17.6: Bloodlust does not double the roll")
	var sw_lo := 999
	var sw_hi2 := 0
	for i in range(300):
		var v3: int = combat.duel_run_speed(sw)
		sw_lo = mini(sw_lo, v3)
		sw_hi2 = maxi(sw_hi2, v3)
	t.eq(sw_lo, 64, "17.6: a super warrior's run is 64")
	t.eq(sw_hi2, 79, "17.6: ...64 + rng % 16")
	# live: the attacker closes at the rolled speed in the duel's first turn
	var a: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 0, 20, 40)
	var d: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 1, 30, 40)
	a["node"] = true
	d["node"] = true
	combat._ensure_pos(a)
	combat._ensure_pos(d)
	var x0 := int(a["px"])
	combat.start_duel(a, d)
	var run := int(a.get("duel_run", -1))
	t.check(run >= 110 and run <= 136, "17.6: the duel rolled its run speed from +0x06 (%d)" % run)
	# The come-on only AIMS him (FUN_004e9dd0); the generic mover walks him on
	# the next turn at that speed (combat.md 24.1a).
	t.eq(int(a["px"]) - x0, 0, "17.6: the entry turn aims him, it does not move him")
	t.eq(int(a.get("speed", -1)), run, "17.6: ...his +0x5f is the rolled run")
	var y0 := int(a["py"])
	combat.fights_turn()
	var mx := float(int(a["px"]) - x0)
	var my := float(int(a["py"]) - y0)
	# Flat ground: the slope impulse's floor m = 1 adds speed/16 (FUN_004e6d00
	# via EnginePhysics.impulse), so the step is run + (16 * run >> 8).
	var want := run + ((16 * run) >> 8)
	t.check(absf(sqrt(mx * mx + my * my) - float(want)) <= 1.5,
		"17.6: ...and the mover advanced him run * 17/16 next turn (%.1f, want %d)"
		% [sqrt(mx * mx + my * my), want])
	# +0x0c / +0x0e and +0x10
	var v := {"vx": 999, "vy": -999, "vz": 9999}
	Phys._clamp_air(v)
	t.eq([v["vx"], v["vy"], v["vz"]], [192, -192, 512], "17.6: the airborne clamp is 192 / 512")
	t.eq(Phys.MC_STAND_RELIEF, 384, "17.6: the steepest standable triangle is 384")
	t.eq(IdleSim.MAX_RELIEF, 384, "17.6: ...which is the standing-slot relief limit")


# 17.9: FUN_00517f10, the planner's pass-through table.
func _pass_through(t) -> void:
	var base := {"owner": 0, "has_job": false, "job_building": -1, "job_shell": -1,
		"target_building": -1}
	var ctx := func(bits: int, extra := {}) -> Dictionary:
		var d := base.duplicate()
		d["bits"] = bits
		d.merge(extra, true)
		return d
	# no bits: a wall
	t.check(not PassThrough.passes(ctx.call(0), 5, false, 0), "17.9: no capability bit: a wall")
	# bit 0x1
	t.check(PassThrough.passes(ctx.call(1), 5, true, 1),
		"17.9: bit 1, B under construction, I have no job thing: pass (any owner)")
	t.check(not PassThrough.passes(ctx.call(1, {"has_job": true, "job_shell": 9}), 5, true, 0),
		"17.9: bit 1, under construction, but not MY shell: a wall")
	t.check(PassThrough.passes(ctx.call(1, {"has_job": true, "job_shell": 5}), 5, true, 1),
		"17.9: bit 1, B is my job's shell: pass")
	t.check(PassThrough.passes(ctx.call(1), 5, false, 0), "17.9: bit 1, finished and MINE: pass")
	t.check(not PassThrough.passes(ctx.call(1), 5, false, 2), "17.9: bit 1, finished and theirs: a wall")
	# bit 0x2
	t.check(PassThrough.passes(ctx.call(2, {"has_job": true, "job_building": 5}), 5, false, 3),
		"17.9: bit 2, B is my +0x89 and finished: pass")
	t.check(not PassThrough.passes(ctx.call(2, {"has_job": true, "job_building": 5}), 5, true, 3),
		"17.9: bit 2 refuses a building still under construction")
	t.check(not PassThrough.passes(ctx.call(2, {"has_job": true, "job_building": 6}), 5, false, 3),
		"17.9: bit 2: not my building: a wall")
	# bit 0x4
	t.check(PassThrough.passes(ctx.call(4, {"has_job": true, "job_building": 5}), 5, true, 3),
		"17.9: bit 4: my +0x89 in ANY state")
	# bit 0x10000
	t.check(PassThrough.passes(ctx.call(0x10000, {"target_building": 5}), 5, false, 3),
		"17.9: bit 0x10000: B stands on my target's cell")
	t.check(not PassThrough.passes(ctx.call(0x10000, {"target_building": 6}), 5, false, 3),
		"17.9: ...another building does not")
	# the planner: a wall of building cells across the whole torus row band
	var rp = RoutePlanner.new()
	rp.epoch = 7                                 # the memo OUTLIVES a search, as in Main
	rp.passable = func(hx: int, hy: int, _limit: int) -> bool:
		# building 5's footprint, all rows - and a second band the other way
		# round the torus, or the planner's second wrap candidate walks round
		# (0x00420dd0)
		if (hx >= 20 and hx <= 27) or (hx >= 140 and hx <= 147):
			return PassThrough.passes(rp.pass_ctx, 5, false, 0) if not rp.pass_ctx.is_empty() \
				else false
		return true
	var from := Vector2i(10, 10)
	var to := Vector2i(40, 10)
	var r0: int = rp.find(from, to, false)
	t.check(r0 != RoutePlanner.R_REACHED, "17.9: an impassable band of buildings stops an ordinary walker")
	rp.pass_ctx = ctx.call(2, {"has_job": true, "job_building": 5})
	var r1: int = rp.find(from, to, false)
	t.eq(r1, RoutePlanner.R_REACHED, "17.9: the walker whose JOB it is routes straight through")
	rp.pass_ctx = ctx.call(2, {"has_job": true, "job_building": 6})
	var r2: int = rp.find(from, to, false)
	t.check(r2 != RoutePlanner.R_REACHED, "17.9: ...and one bound for a different building does not")
	rp.pass_ctx = {}
	var r3: int = rp.find(from, to, false)
	t.check(r3 != RoutePlanner.R_REACHED, "17.9: the per-walker answers did not leak into the shared memo")
	# Main derives the context from order state
	var m = load("res://Main.gd").new()
	var Buildings = load("res://sim/Buildings.gd")
	var GameConstants = load("res://sim/GameConstants.gd")
	var gc = GameConstants.new()
	if gc.load_file():
		m.buildings = Buildings.new(gc)
		m.buildings.register(1, "obj145", 64, 64, 0, 1, 0)
		var u := {"owner": 0, "to_hut": 1}
		var d: Dictionary = m._walker_pass_ctx(u)
		t.eq(int(d.get("bits", 0)), 2, "17.9: a walk into a building carries bit 2")
		t.eq(int(d.get("job_building", -2)), 1, "17.9: ...and names that building as its job")
		t.check(m._walker_pass_ctx({"owner": 0}).is_empty(), "17.9: an idle walker has no bits")
	m.free()


# PROGRESS residual: an OLDER person a funnel picks up takes only the state-24
# think that turn, never the ordinary think before it.
func _tornado_pickup(t) -> void:
	const Tornado = preload("res://sim/Tornado.gd")
	var res: Array = []
	for hooked in [true, false]:
		var w = t._spell_flat_world(300)
		var tor = Tornado.new()
		tor.world = w
		var ppl = People.new()
		tor.people = ppl
		var older: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 60, 60)
		var funnel: Dictionary = tor.cast(1, 60 * 512 + 256, 60 * 512 + 256, 50 * 512, 60 * 512)
		var younger: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 60, 60)
		funnel["x"] = 60 * 512 + 256
		funnel["y"] = 60 * 512 + 256
		funnel["speed"] = 0
		for sg in funnel["segs"]:
			sg["x"] = int(funnel["x"])
			sg["y"] = int(funnel["y"])
		# stunned people run: the ordinary think MOVES them (px), so it is visible
		for q in [older, younger]:
			ppl.set_state(q, Person.STATE_STUNNED)
			q["px"] = 60 * 512 + 256
			q["py"] = 60 * 512 + 256
		if hooked:
			tor.begin_pass()
			ppl.think_hook = Callable(tor, "run_until")
		ppl.turn(w)
		ppl.think_hook = Callable()
		res.append([int(older["px"]) != 60 * 512 + 256 or int(older["py"]) != 60 * 512 + 256,
			int(younger["px"]) != 60 * 512 + 256 or int(younger["py"]) != 60 * 512 + 256,
			int(older["state"]), int(younger["state"])])
		tor.turn()
		t.eq(int(older["state"]), Tornado.STATE_WHIRLWIND, "tornado: the older victim is taken")
		t.check(int(older["pz"]) > 300, "tornado: ...and gets his state-24 think the same turn")
		t.eq(int(younger["pz"]), 300, "tornado: the younger one starts next turn")
	t.check(not bool(res[0][0]), "tornado: interleaved, the older victim takes NO ordinary think before the pickup")
	t.check(bool(res[0][1]), "tornado: ...the younger victim already had his (he sits before the funnel)")
	t.eq(int(res[0][2]), Tornado.STATE_WHIRLWIND, "tornado: staged: picked up inside people.turn")
	t.check(bool(res[1][0]), "tornado: control: without the interleave the older one moved first")


# 17.8: +0x0c & 0x80 is ONE bit, "steer by heading".
func _heading(t) -> void:
	const CGT = preload("res://sim/CantGetThere.gd")
	const WildO = preload("res://sim/Wild.gd")
	t.eq(Person.FLAG_STEER_HEADING, 0x80, "17.8: the bit is 0x80")
	t.eq(WildO.F_ANGLE, Person.FLAG_STEER_HEADING, "17.8: the wild man's 'angle' flag is that bit")
	t.eq(CGT.F_HEADING, Person.FLAG_STEER_HEADING, "17.8: so is can't-get-there's sub-2 skip")
	var mk := func(fl: int) -> Dictionary:
		return {"subtype": 2, "kind": 2, "f941": 0, "f93d": 0x20, "f17c": 0, "f668": 0,
			"sub": 2, "a8": 3, "aa": 0, "flags0c": fl, "t2e": 1, "t70": 0, "hp": 100,
			"bad_ground": false, "on_building": false, "x": 0, "y": 0, "tx": 0, "ty": 0}
	var plan := func(_a8, _fx, _fy, _tx, _ty): return 1
	var r1: Dictionary = mk.call(CGT.F_FRESH | 0x80)
	CGT.think_record(r1, plan)
	t.eq(int(r1["sub"]), 3, "17.8: a heading-walker skips sub 2 (no point to re-plan to)")
	var r2: Dictionary = mk.call(CGT.F_FRESH)
	CGT.think_record(r2, plan)
	t.eq(int(r2["sub"]), 2, "17.8: a point-walker does not")


# 0x422df0: the route's length and the territory it crosses.
func _route_report(t) -> void:
	var rp = RoutePlanner.new()
	rp.passable = func(_hx: int, _hy: int, _limit: int) -> bool: return true
	var terr := func(hx: int, _hy: int) -> int:
		return 0x2 if hx >= 10 and hx <= 12 else 0       # tribe 1's disc (cell[+0xf] >> 4)
	var live_all := func(_t: int) -> bool: return true
	var r: int = rp.find(Vector2i(0, 20), Vector2i(30, 20), false)
	t.eq(r, RoutePlanner.R_REACHED, "report: staged: an open route")
	var rep: Dictionary = rp.report(terr, live_all, 0)
	t.eq(int(rep["len"]), 30, "report: the length is the half-cell steps walked")
	t.eq(int(rep["crossed"]), 2, "report: tribe 1's disc is crossed")
	t.eq(int(rep["class"]), 2, "report: tribe 0 crossing tribe 1's ground: class 2")
	t.eq(int(rp.report(terr, live_all, 1)["class"]), 0, "report: crossing your OWN territory: class 0")
	var dead1 := func(tt: int) -> bool: return tt != 1
	t.eq(int(rp.report(terr, dead1, 0)["crossed"]), 0, "report: an eliminated tribe is masked off")
	t.eq(int(rp.report(terr, dead1, 0)["class"]), 0, "report: ...and no longer counts as an enemy")
	rp.passable = func(hx: int, _hy: int, _limit: int) -> bool:
		return (hx < 20 or hx > 22) and (hx < 140 or hx > 142)    # both ways round
	rp.find(Vector2i(0, 20), Vector2i(30, 20), false)
	t.eq(int(rp.report(terr, live_all, 0)["class"]), 1, "report: a failed search is class 1 (no route)")
