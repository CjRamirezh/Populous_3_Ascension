extends RefCounted
#
# WHOLE FIGHTS against the original game (docs/engine/combat.md §29).
#
# gamedata/oracle/fight_whole.json is D3DPopTB.exe's own testimony: small
# fights staged on level 1 emptied and flattened, and the scheduler's whole
# turn body run turn after turn in Unicorn (tools/oracle_cases.py
# `fight_whole`, every routine in the image live). Each case records, per turn
# and per fighter, the position, health, state, sub-state and fight, and the
# game RNG after the turn.
#
# Here the same people are made on a flat world at the same points from the
# same seed (People.spawn draws the heading and the health roll exactly as
# FUN_004d5920 does, so the created records are themselves a check) and our
# sim is stepped in MAIN'S per-turn order, copied from Main._tick_people and
# Main._person_think (Main.gd, "_tick_people" / "_person_think"):
#
#     combat.fights_turn()          # fights_first: the duel and melee lists
#                                   # (turn steps 6-7) before the main pass
#     people.turn(world)            # the main pass, newest first; each
#        person_think(p):           #   person's think runs in his slot:
#          the engine walker's move (Main._ew_turn_one)
#          his command step       (PersonCommands.step)
#          the attack command     (Combat.person_think_tail)
#          Idle's think           (IdleSim.think)
#     combat.turn()                 # the scans, the approach, the attack
#                                   # sub-states (fights skipped: fights_first)
#     Main._apply_combat_events     # the parts that touch the sim: a "duel",
#                                   # "melee", "joined" or "halt" halts the walk
#                                   # (_halt_for_fight); "walk" orders one
#
# The engine walker here is Main's, reduced to what an open flat field needs:
# Main._attack_walk -> _order_unit -> _ew_begin plans a route and starts
# EngineWalk. The route is Main's RoutePlanner on the open field: from another
# cell it is ONE waypoint, the goal's cell (the exe's +0x53 = +0x57 = that
# cell's centre, `warrior_2braves` turn 17), and the route stepper hands over
# to the point +0x4f on release; from the goal's own cell, no route. The walk
# is EngineWalk.start with the attack's own speed (`atk_spd`, rolled by the
# attack command) and EngineWalk.turn each think.
#
# A case may be marked EXPECTED_DIVERGE with a named cause: its comparison
# still runs and the first divergent turn is printed, and the test fails if
# the divergence moves EARLIER than recorded (a regression) or disappears (so
# the mark is removed).

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Combat = preload("res://sim/Combat.gd")
const GameConstants = preload("res://sim/GameConstants.gd")
const IdleSim = preload("res://sim/Idle.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const EngineWalk = preload("res://sim/EngineWalk.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const Census = preload("res://sim/Census.gd")
const FireWarriors = preload("res://sim/FireWarriors.gd")
const RoutePlanner = preload("res://sim/RoutePlanner.gd")

# name -> [first divergent turn as recorded, cause]. Empty: every case must
# match turn for turn to its last recorded turn.
const EXPECTED_DIVERGE := {
	# After the fight (combat.md 29.3, DECODED and BUILT): the hand-back roll
	# (turn 320), the step on the fight's heading and the re-pick (321); the
	# 0x15 ends, +0x68 = the centre of the cell the scan was made from, and
	# state 17 walks him there (321-326), 19 on entering the cell (327), the
	# entry step toward its centre on the 19 roll (328), the slot walk by the
	# person physics (328-330), standing. Turn 332: the level is decided and
	# the celebration (state 0x29) claims the survivor (not in this rig).
	"brave_1v1": [332, "the game is decided: the celebration (state 0x29) claims the survivor (not in this rig)"],
	# The same post-fight walk (49-57) and slot walk; turn 60 the celebration.
	"warrior_brave": [60, "the game is decided: the celebration (state 0x29) claims the survivor (not in this rig)"],
	# brave_1v1_cell and braves_3v3 match every recorded turn: the whole
	# fight, three survivors' state-17 walks home and their slot walks.
	# The third man's approach on the engine route: one waypoint, the goal
	# cell's centre (+0x53 = +0x57), turned toward at 1/+0x7e of the gap a turn
	# (the fidget's countdown), matched; the fight to its end. Turn 60: the
	# level is decided and the celebration (state 0x29) claims the survivor,
	# which this rig does not run (as duel_warrior_brave).
	"warrior_2braves": [60, "the game is decided: the celebration (state 0x29) claims the survivor (not in this rig)"],
	# The fireball lands on turn 7 and its knockback throws the brave; the
	# exe flies him from turn 8. Main hands that "knock" to the thrown-person
	# flight (Tornado.on_thrown), which this rig does not run.
	"fw_brave": [8, "the landing's knockback flight (Main's thrown-person driver, not in this rig)"],
	# The fixture empties the level, so the brave's death (turn 35) decides
	# the game: on turn 44 the celebration claims the survivor (state 0x29,
	# FUN_004e32a0's default state). A staging effect; the rig runs no
	# Celebration.
	"duel_warrior_brave": [44, "the game is decided: the celebration (state 0x29) claims the survivor (not in this rig)"],
}

const FIELDS := ["x", "y", "health", "state", "sub", "fight"]
# Cases that also compare the facing and the drawn angle (see the loop).
const FACING_CASES := ["fw_brave"]


class Rig extends RefCounted:
	var c
	var w
	var ppl
	var cb
	var idle
	var pc
	var fw
	var fid := {}          # our fight id -> the case's fight serial
	var planner            # Main's RoutePlanner on the open field

	func _init(alt: int) -> void:
		c = GameConstants.new()
		c.load_file()
		w = PopWorld.new()
		for i in range(PopWorld.CELLS):
			w.alt[i] = alt
		planner = RoutePlanner.new()
		planner.passable = func(hx: int, hy: int, limit: int) -> bool:
			return RoutePlanner.terrain_passable(w, hx, hy, limit)
		ppl = People.new(c)
		cb = Combat.new(ppl, w, c)
		cb.fights_first = true            # Main.gd: combat.fights_first = true
		fw = FireWarriors.new(ppl, w, cb, c)   # Main.gd: the firewarrior's scan and shots
		# Owner 0 is the level's human, owner 1 a computer player (level 1).
		cb.owner_is_computer = func(o: int) -> bool: return o != 0
		idle = IdleSim.new()
		idle.people = ppl
		ppl.idle = idle
		idle.world = w
		idle.rand = func() -> int: return ppl.rand()
		idle.anim_len = func(aid: int) -> int: return cb.anim_id_len(aid)
		idle.is_computer = func(o: int) -> bool: return o != 0
		idle.pray_len = func(st: int) -> int: return cb.anim_len(st, Combat.ACTION_PRAY)
		for st in [[2, "BRAVE"], [3, "WARRIOR"], [4, "RELIGIOUS"], [5, "SPY"],
				[6, "SUPER_WARRIOR"], [7, "MEDICINE_MAN"]]:
			idle.speed_base[int(st[0])] = c.geti(String(st[1]) + "_SPEED",
				int(Combat.SPEED.get(int(st[0]), 64)))
		pc = PersonCommands.new()
		pc.world = w
		pc.people = ppl
		pc.constants = c
		pc.rand = func() -> int: return ppl.rand()
		pc.walking = func(p) -> bool: return bool(p.get("ordered", false))
		pc.anim_len = func(st: int, action: int) -> int: return cb.anim_len(st, action)
		pc.is_computer = func(o: int) -> bool: return o != 0
		pc.attack_states = cb.states
		pc.roll_speed = func(p) -> void: p["cmd_speed"] = idle.roll_speed(p)
		# Main: combat.walk_pt / states.walk_pt -> _attack_walk.
		cb.walk_pt = func(p: Dictionary, pt: Vector2i, straight: bool) -> bool:
			return _attack_walk(p, pt, straight)
		cb.states.walk_pt = func(p: Dictionary, pt: Vector2i) -> bool:
			return _attack_walk(p, pt, false)
		# Main: combat.drawn_point — a finished walk leaves no engine point,
		# only the drawn one (EngineWalk.finish), and the fight takes that.
		cb.drawn_point = func(p: Dictionary) -> Variant:
			if p.get("node") == null or not p.has("fx") or not p.has("fy"):
				return null
			var fx := float(p["fx"])
			var fy := float(p["fy"])
			if absf(fposmod(fx - float(p["gx"]) + 64.0, 128.0) - 64.0) > 1.0 \
					or absf(fposmod(fy - float(p["gy"]) + 64.0, 128.0) - 64.0) > 1.0:
				return null
			return Vector2i((int(round(fx * 512.0)) + 256) & 0xffff,
				(int(round(fy * 512.0)) + 256) & 0xffff)

	# Main._attack_walk on an open flat field (see the header).
	func _attack_walk(p: Dictionary, pt: Vector2i, _straight: bool) -> bool:
		var pt16 := Vector2i(pt.x & 0xffff, pt.y & 0xffff)
		var cl := Vector2i((pt16.x >> 9) & 127, (pt16.y >> 9) & 127)
		# Main: only the box route_point set for THIS walk is kept.
		if not bool(p.get("atk_r_fresh", false)):
			p.erase("atk_r")
		p.erase("atk_r_fresh")
		if bool(p.get("ordered", false)) and bool(p.get("ew", false)) and p.has("atk_goal") \
				and int(p.get("ox", -1)) == cl.x and int(p.get("oy", -1)) == cl.y:
			_atk_goal_set(p, pt16, cl)
			return false
		p["ordered"] = true
		p["ox"] = cl.x
		p["oy"] = cl.y
		p["atk_goal"] = pt16
		# Main._ew_begin plans the route (FUN_004e9e80 -> the planner) unless he
		# already stands in the goal's cell: on the open field it is the goal
		# CELL itself, one waypoint, so the mover steers at that cell's centre
		# (+0x53 = +0x57) and the route stepper hands over to +0x4f on release.
		var from: Vector2i = EngineWalk.WalkCast.engine_pos(p)
		var fc := Vector2i((from.x >> 9) & 127, (from.y >> 9) & 127)
		var path: Array = []
		if not _straight and fc != cl:
			if int(planner.find(fc * 2, cl * 2)) == RoutePlanner.R_REACHED:
				path = planner.route_cells()
				if not path.is_empty() and path[0] == fc:
					path.remove_at(0)
		p["path"] = path
		p["path_i"] = 0
		var r := int(p.get("atk_r", 0x118))
		var base: int = int(idle.speed_base.get(int(p["subtype"]), 48))
		var atk_spd := int(p.get("atk_spd", -1))
		EngineWalk.start(ppl, p, pt16, base, ppl.rand() if atk_spd < 0 else 0, r, false)
		if Person.command_type(p) != Person.CMD_NONE:
			p["flags"] = int(p["flags"]) | EngineWalk.MoverO.F_ARRIVE
		if atk_spd >= 0:
			p["speed"] = atk_spd
		p["ew_cell"] = cl
		return (int(p.get("flags2", 0)) & 0x10000000) != 0

	func _atk_goal_set(p: Dictionary, pt16: Vector2i, cl: Vector2i) -> void:
		p["atk_goal"] = pt16
		p["ew_goal"] = pt16
		p["ew_r"] = int(p.get("atk_r", 0x118))
		p["ew_gate"] = false
		p["ew_cell"] = cl
		if (p.get("path", []) as Array).is_empty():
			p["dest"] = pt16

	# Main._ew_turn_one, the open-field arms.
	func _ew_turn_one(u: Dictionary) -> void:
		u["ew_turned"] = ppl.turn_count
		if not bool(u.get("ew", false)):
			return
		if bool(u.get("dead", false)) or not bool(u.get("ordered", false)) \
				or not u.has("px") or bool(u.get("thrown", false)) or int(u.get("fight", 0)) != 0:
			EngineWalk.finish(ppl, u, Vector2i(-1, -1))
			return
		EngineWalk.turn(ppl, u, w)
		if EngineWalk.arrived(u):
			if bool(u.get("ew_s17", false)) and not u.has("pt_goal"):
				# Main: state 17 -> 19 here, one enter draw left (Idle._begin).
				u["s17_arrived"] = true
				EngineWalk.finish(ppl, u, u.get("ew_cell", Vector2i(int(u["ox"]), int(u["oy"]))))
				u.erase("ew_cell")
				u["ordered"] = false
				return
			# Main: the walk ends ON THE ORDERED CELL (EngineWalk.finish at
			# ew_cell), and Main._step_order then re-begins an attack walk
			# whose point lies there (`atk_goal`, gx == ox): he steers on.
			EngineWalk.finish(ppl, u, u.get("ew_cell", Vector2i(int(u["ox"]), int(u["oy"]))))
			u.erase("ew_cell")
			if u.has("atk_goal") and int(u["gx"]) == int(u["ox"]) and int(u["gy"]) == int(u["oy"]):
				_attack_walk(u, u["atk_goal"], false)
			else:
				u["ordered"] = false

	# Main._person_think.
	func _person_think(p: Dictionary) -> void:
		_ew_turn_one(p)
		if PersonCommands.has_command(p):
			var st := int(p.get("state", 0))
			if st != Person.STATE_SINK and st != Person.STATE_DEATH:
				pc.step(p)
		cb.person_think_tail(p)
		idle.think(p)

	func _halt(p: Dictionary) -> void:          # Main._halt_for_fight
		p["ordered"] = false
		p["path"] = []
		p["tx"] = int(p["gx"])
		p["ty"] = int(p["gy"])
		p["t"] = 1.0

	func _apply(evs: Array) -> void:            # Main._apply_combat_events, sim parts
		for e in evs:
			match String(e["kind"]):
				"duel":
					_halt(e["fight"]["a"])
					_halt(e["fight"]["b"])
				"melee":
					for q in e["fight"]["slots"]:
						if q != null:
							_halt(q)
				"joined", "batk_halt", "halt":
					_halt(e["person"])
				"attack_done":
					if e.has("why") and bool(e["person"].get("ordered", false)):
						_halt(e["person"])

	# One game turn, in Main._tick_people's order.
	func turn() -> void:
		_apply(cb.fights_turn())
		idle.world = w
		idle.in_walk = true
		ppl.person_think = _person_think
		ppl.turn(w)
		ppl.person_think = Callable()
		_apply(cb.turn())
		for ie in idle.turn():
			_idle_event(ie)

	# Main._tick_people's handling of Idle's events, the open-field part: a
	# "walk" with no point is STATE 17's walk (FUN_004d6f90 -> FUN_004e9d80):
	# Main._order_unit (with _idle_walking) -> _plan_order_route (+0x0c |=
	# 0x1000, &= ~0x80; on the open field the route is the goal cell, one
	# waypoint) -> _ew_begin (EngineWalk.start at the cell's centre, the 17
	# enter's roll drawn there, `ew_s17`: it ends on entering the cell).
	func _idle_event(ie: Dictionary) -> void:
		var p: Dictionary = ie["person"]
		if p.get("node") == null or String(ie.get("kind", "")) != "walk" or ie.has("x"):
			return
		var cl := Vector2i(int(ie["gx"]), int(ie["gy"]))
		p["ox"] = cl.x
		p["oy"] = cl.y
		p["ordered"] = true
		p["order_idle"] = true
		p["flags"] = (int(p.get("flags", 0)) | 0x1000) & ~0x80
		var from: Vector2i = EngineWalk.WalkCast.engine_pos(p)
		var fc := Vector2i((from.x >> 9) & 127, (from.y >> 9) & 127)
		var path: Array = []
		if fc != cl and int(planner.find(fc * 2, cl * 2)) == RoutePlanner.R_REACHED:
			path = planner.route_cells()
			if not path.is_empty() and path[0] == fc:
				path.remove_at(0)
		p["path"] = path
		p["path_i"] = 0
		var base: int = int(idle.speed_base.get(int(p["subtype"]), 48))
		var r := (12 * 0x200 >> 4) + 0x38          # Main.ARRIVE_BYTE: 12 (not a shaman)
		EngineWalk.start(ppl, p, EngineWalk.centre(cl), base, ppl.rand(), r, true)
		p["ew_s17"] = true
		p.erase("s17_arrived")
		p["ew_cell"] = cl


func run(t) -> void:
	print("\n[whole fights: our sim in Main's turn order against the exe's own turns]")
	var path := "res://gamedata/oracle/fight_whole.json"
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s — run tools/oracle_cases.py)" % path)
		return
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	var only := OS.get_environment("POP_FIGHT_CASE")
	for k in doc["cases"]:
		if only != "" and String(k["name"]) != only:
			continue
		_case(t, doc, k)


static func _row(r: Rig, p: Dictionary) -> Array:
	if bool(p.get("dead", false)) and not r.ppl.list.has(p):
		return [0, 0, 0, -1, 0, 0]
	var f := int(p.get("fight", 0))
	var serial := 0
	if f != 0:
		if not r.fid.has(f):
			r.fid[f] = r.fid.size() + 1
		serial = int(r.fid[f])
	# Our people never leave state 10 for the idle states: a standing record
	# is the engine's 19 (17 on its cross-cell walk, 1 with no slot) —
	# Census.engine_state, the same mapping the AI census reads. The sub-state
	# is compared in the two fight states only, where `state_sub` IS +0x2d.
	var st := Census.engine_state(p)
	# ...and an idle person on Main's state-17 walk (`ew_s17`, no slot point)
	# IS in state 17 (FUN_004d6f90 walks him; FUN_004d3dd0 ends it).
	if st == Person.STATE_IDLE and bool(p.get("ordered", false)) and bool(p.get("ew_s17", false)) \
			and not p.has("pt_goal") and Person.command_type(p) == Person.CMD_NONE:
		st = 0x11
	return [int(p.get("px", int(p["gx"]) * 512 + 256)) & 0xffff,
		int(p.get("py", int(p["gy"]) * 512 + 256)) & 0xffff,
		int(p["health"]), st, _fight_sub(st, int(p.get("state_sub", 0))), serial]


static func _fight_sub(state: int, sub: int) -> int:
	return sub if state == Combat.STATE_MELEE or state == Combat.STATE_DUEL else 0


func _case(t, doc: Dictionary, k: Dictionary) -> void:
	var name := String(k["name"])
	var r := Rig.new(int(doc["stage"]["alt"]))
	r.ppl.seed = int(k["seed"])
	var ps: Array = []
	var created_bad := 0
	for i in range((k["people"] as Array).size()):
		var s: Array = k["people"][i]
		var p: Dictionary = r.ppl.spawn(int(s[0]), int(s[1]), (int(s[2]) >> 9) & 127,
			(int(s[3]) >> 9) & 127)
		p["px"] = int(s[2])
		p["py"] = int(s[3])
		var cr: Array = k["created"][i]
		if int(p["health"]) != int(cr[0]) or int(p["max_health"]) != int(cr[1]) \
				or int(p["panic_dir"]) != int(cr[2]):
			created_bad += 1
			printerr("    %s person %d created: exe health %d/%d heading %d, ours %d/%d %d"
				% [name, i, int(cr[0]), int(cr[1]), int(cr[2]), int(p["health"]),
					int(p["max_health"]), int(p["panic_dir"])])
		p["phase"] = int(cr[3])           # +0x2e: the per-type creation stagger
		# Main's sprite: Idle (and the attack walk) act only for a person who
		# has one (IdleSim._jobless). Freed with the case.
		p["node"] = Node3D.new()
		ps.append(p)
	t.eq(created_bad, 0, "%s: the people are created as the exe creates them (health, heading)" % name)
	t.eq(r.ppl.seed, int(k["rng_created"]), "%s: the creates draw what the exe's draw" % name)
	r.ppl.seed = int(k["rng_created"])
	# The game turn [0x89d188] the exe stood on: the regeneration gate is
	# `(turn & 7) == 0` for everybody (People.turn_count).
	r.ppl.turn_count = int(k["turn0"])
	r.ppl.rng_trace_on = true
	if k["duel"] != null:
		r.cb.start_duel(ps[int(k["duel"][0])], ps[int(k["duel"][1])], 0)
	if OS.get_environment("POP_FIGHT_TRACE") != "":
		for d in r.ppl.rng_trace:
			print("      staging draw %s 0x%x" % [String(d[1]), int(d[2])])
	var first := -1
	var face_first := -1
	var fw_attack_seen := false
	var what := ""
	var turns: Array = k["turns"]
	r.ppl.rng_trace_on = true
	var sh := OS.get_environment("POP_FIGHT_SHOW").split(",")
	var show_from := int(sh[0]) if sh.size() == 2 else 0
	var show_to := int(sh[1]) if sh.size() == 2 else 0
	for ti in range(turns.size()):
		r.ppl.rng_trace.clear()
		r.turn()
		# Main applies the firewarriors' events once, after combat.turn: the
		# volley's (taken in his own think, inside People.turn) must still
		# be in the list then.
		for e in r.fw.events:
			if String(e.get("kind", "")) == "attack":
				fw_attack_seen = true
		var row: Array = turns[ti]
		var per: Array = row[2]
		# POP_FIGHT_DRAWS=<turn>: our draws in that turn, with their callers.
		if OS.get_environment("POP_FIGHT_DRAWS") == str(ti + 1):
			for d in r.ppl.rng_trace:
				print("      t%d draw %s 0x%x" % [ti + 1, String(d[1]), int(d[2])])
		if show_to > 0 and ti + 1 >= show_from and ti + 1 <= show_to:
			for i in range(ps.size()):
				print("      t%d p%d exe %s ours %s facing %d speed %d flags 0x%x" % [ti + 1, i,
					str((per[i] as Array).map(func(v): return int(v))), str(_row(r, ps[i])),
					int(ps[i].get("facing", -1)), int(ps[i].get("speed", 0)), int(ps[i].get("flags", 0))]
					+ " dest %s phase %d" % [str(ps[i].get("fdest", ps[i].get("dest"))), int(ps[i].get("phase", 0))])
			print("      t%d fights exe %s ours %s" % [ti + 1, str(row[3]),
				str(r.cb.melees.map(func(f): return [int(f["x"]), int(f["y"]), int(f["ring"])])
					+ r.cb.duels.map(func(f): return [int(f["x"]), int(f["y"])]))])
		for i in range(ps.size()):
			var ours := _row(r, ps[i])
			var exe: Array = (per[i] as Array).duplicate()
			exe[4] = _fight_sub(int(exe[3]), int(exe[4]))
			for f in range(FIELDS.size()):
				if int(ours[f]) != int(exe[f]):
					first = ti + 1
					what = "person %d %s: exe %s ours %s (exe row %s, ours %s)" % [i, FIELDS[f],
						str(exe[f]), str(ours[f]), str(exe.slice(0, 8)), str(ours)]
					break
			if first >= 0:
				break
			# FACING (+0x5d, exe row index 7) is COMPARED in the cases named in
			# FACING_CASES, and with it the angle Main DRAWS (`drawn`, +0x26:
			# the facing, +0x400 under the drawn flip 0x8000 - the exe's
			# flags show no flip in these cases). A firewarrior once shot one
			# way while drawn along his last walk.
			if FACING_CASES.has(name) and exe.size() > 7 and int(exe[3]) != 3 and int(exe[3]) >= 0:
				var want := int(exe[7]) & 0x7ff
				if (int(ps[i].get("facing", -1)) & 0x7ff) != want:
					first = ti + 1
					what = "person %d facing: exe %d ours %d" % [i, want, int(ps[i].get("facing", -1))]
					break
				if ps[i].has("drawn") and (int(ps[i]["drawn"]) & 0x7ff) != want:
					first = ti + 1
					what = "person %d drawn angle: exe facing %d ours drawn %d" % [i, want, int(ps[i]["drawn"])]
					break
			# POP_FIGHT_FACING=1: also report the first turn the facing +0x5d
			# (exe row index 7) differs - a diagnostic, not a compared field.
			if face_first < 0 and OS.get_environment("POP_FIGHT_FACING") != "" \
					and exe.size() > 7 and (int(ps[i].get("facing", 0)) & 0x7ff) != (int(exe[7]) & 0x7ff):
				face_first = ti + 1
				print("    %s: facing first differs at turn %d, person %d: exe %d ours %d"
					% [name, ti + 1, i, int(exe[7]), int(ps[i].get("facing", 0))])
		if first < 0 and int(row[0]) != r.ppl.seed:
			first = ti + 1
			what = "the game RNG after the turn: exe 0x%x ours 0x%x (exe drew %d)" % [
				int(row[0]), r.ppl.seed, int(row[1])]
		if first >= 0:
			break
	if name == "fw_brave":
		t.check(fw_attack_seen, "fw_brave: the volley's events survive to Main's read after combat.turn")
	var n := turns.size()
	if first >= 0 and OS.get_environment("POP_FIGHT_TRACE") != "":
		print("    our draws in turn %d (exe drew %d):" % [first, int(turns[first - 1][1])])
		for d in r.ppl.rng_trace:
			print("      %s 0x%x" % [String(d[1]), int(d[2])])
	r.ppl.rng_trace_on = false
	for p in ps:
		if p.get("node") is Node:
			(p["node"] as Node).free()
		p["node"] = null
	if EXPECTED_DIVERGE.has(name):
		var exp: Array = EXPECTED_DIVERGE[name]
		print("  %s: diverges at turn %d (recorded %d, %s): %s" % [name, first,
			int(exp[0]), String(exp[1]), what])
		t.check(first >= int(exp[0]), "%s: no earlier than its recorded divergence (turn %d)"
			% [name, int(exp[0])])
		t.check(first >= 0, "%s: still diverges (remove the EXPECTED_DIVERGE mark if not)" % name)
	else:
		if first >= 0:
			printerr("    %s: first divergence at turn %d of %d: %s" % [name, first, n, what])
		t.check(first < 0, "%s: %d turns match the exe turn for turn" % [name, n])
