extends RefCounted
#
# R.2 / R.3 oracles: the shaman's own spells, the SET_SPELL_ENTRY records and
# Blast-into-the-sea (sim/AICores.gd), held case for case to gamedata/oracle/.

const Cores = preload("res://sim/AICores.gd")
const GameAISim = preload("res://sim/GameAISim.gd")
const WorldV = preload("res://sim/World.gd")


func run(t) -> void:
	_sea_gate(t)
	_castable(t)
	_filter(t)
	_entry_cast(t)
	_sea_blast(t)
	_shaman_spells(t)
	_sim_spells(t)
	_huts(t)


func _defend_spot(t) -> void:
	var doc: Dictionary = t._oracle("ai_defend_spot")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var tried := {}
		for c in k[6]:
			tried[Vector2i(int(c[0]), int(c[1]))] = [int(c[2]), int(c[3]) != 0]
		var got: Array = Cores.defend_spot_core(int(k[0]), int(k[2]), int(k[3]), int(k[4]),
			int(k[5]),
			func(cx: int, cy: int) -> int:
				return int(tried.get(Vector2i(cx, cy), [1, false])[0]),
			func(cx: int, cy: int) -> bool:
				return bool(tried.get(Vector2i(cx, cy), [1, false])[1]),
			func(i: int) -> Vector2i: return GameAISim.spiral_off(i))
		var want := [int(k[7]), int(k[8]), int(k[9]), int(k[10])]
		if str(got) != str(want):
			bad.append([str(k).substr(0, 100), want, got])
	t._oracle_verdict("ai_defend_spot", doc, bad)


func _patrol_world(t, coin: int) -> Dictionary:
	const LevelObjects := preload("res://sim/LevelObjects.gd")
	const Person := preload("res://sim/Person.gd")
	var g: Dictionary = t._dt_world(LevelObjects.BUILD_DRUM_TOWER, 1)
	var sim = g["sim"]
	var script := FakeScript.new()
	script.a[31] = 1                              # USE_PREACHER_FOR_DEFENCE
	script.a[14] = 8                              # DEFENSE_RAD_INCR
	script.a[15] = 2
	sim.scripts[1] = weakref(script)
	sim.set_state(1, 15, true)
	sim.set_state(1, 11, true)
	sim.base_r36c[1] = 12
	sim.stamp_disc(Vector2i(40, 40), 1, 7, false)
	for i in range(4):
		g["people"].spawn(Person.M_PERSON_WARRIOR, 1, 36 + i, 38)
	var seed := 12345
	while (Cores.rng_step(seed) & 1) != coin:
		seed += 1
	sim.rng_seed = seed
	var guards: Array = []
	sim.order_guard = func(p: int, who: Array, a: Vector2i, b: Vector2i, w: bool) -> int:
		guards.append([p, who.size(), a, b, w])
		return who.size()
	g["script"] = script
	g["guards"] = guards
	return g


# The patrol jobs a clean DEFEND_BASE sweep starts (R.5).
func _patrols(t) -> void:
	var g: Dictionary = _patrol_world(t, 0)
	var sim = g["sim"]
	sim._start_patrol(1)
	t.eq(sim.tasks_of_type(1, 0xf), 1, "coin bit 0 clear: FIREWARRIOR_DEFEND starts")
	for _i in range(12):
		sim.tick_tasks(1)
	t.eq(g["guards"].size(), 1, "...one firewarrior is ordered to guard")
	if not g["guards"].is_empty():
		var spot: Vector2i = g["guards"][0][2]
		t.check(sim.in_territory(1, spot), "...at a point of our own territory (%s)" % str(spot))
		t.eq(g["guards"][0][3], Vector2i(-1, -1), "...a plain GUARD order (no second marker)")
	t.eq(sim.tasks_of_type(1, 0xf), 0, "...and the job ends")
	var g2: Dictionary = _patrol_world(t, 1)
	g2["sim"]._start_patrol(1)
	t.eq(g2["sim"].tasks_of_type(1, 0xb), 1, "coin bit 0 set: PREACH starts")
	for _i in range(12):
		g2["sim"].tick_tasks(1)
	t.eq(g2["sim"].tasks_of_type(1, 0xb), 0, "...and runs to its end")
	var g4: Dictionary = _patrol_world(t, 0)
	g4["sim"].allocate_task_at(1, 0, 9, {"tribe_i": 0, "kind": 0, "radius": 7, "pos": 0,
		"state": 3, "hit": false})
	g4["sim"].tick_tasks(1)
	t.eq(g4["sim"].tasks_of_type(1, 0xf) + g4["sim"].tasks_of_type(1, 0xb), 1,
		"a DEFEND_BASE sweep that finds nobody starts a patrol")
	# Off without the attribute.
	var g3: Dictionary = _patrol_world(t, 0)
	g3["script"].a[31] = 0
	g3["sim"]._start_patrol(1)
	t.eq(g3["sim"].outstanding_tasks(1), 0, "USE_PREACHER_FOR_DEFENCE clear: no patrol")


# The main drum tower and the base (R.6).
func _main_dt(t) -> void:
	const AIScript := preload("res://sim/AIScript.gd")
	const People := preload("res://sim/People.gd")
	const Person := preload("res://sim/Person.gd")
	const Buildings := preload("res://sim/Buildings.gd")
	const Construction := preload("res://sim/Construction.gd")
	const Constants := preload("res://sim/GameConstants.gd")
	var c = Constants.new()
	c.load_file()
	var w = t._spell_flat_world(400)
	var ppl = People.new(c)
	var bl = Buildings.new(c)
	var con = Construction.new(c, bl.types)
	var sim = GameAISim.new()
	sim.people = ppl
	sim.buildings = bl
	sim.construction = con
	sim.world = w
	var sc = AIScript.new()
	sc.attribs = PackedByteArray()
	sc.attribs.resize(48)
	sc.player = 1
	sim.register_script(1, sc)
	sc.buildings_available = (1 << 1) | (1 << 7)
	sim.set_state(1, 0, true)
	sc.set_attrib(9, 2)
	sc.set_attrib(3, 1)
	for i in range(4):
		ppl.spawn(Person.M_PERSON_BRAVE, 1, 40, 40)
	var placed: Array = []
	sim.base_cell_of = func(_p: int) -> Vector2i: return Vector2i(40, 40)
	sim.can_place = func(_p: int, _st: int, gx: int, gy: int, _a: int) -> bool:
		return absi(gx - 40) >= 2 or absi(gy - 40) >= 2
	sim.place_plan = func(p: int, st: int, gx: int, gy: int, a: int) -> int:
		placed.append([st, gx, gy])
		return con.place(st, gx, gy, a, p)
	sim.join_plan = func(pid: int, persons: Array) -> int:
		var n := 0
		for q in persons:
			if con.join(pid, q):
				n += 1
		return n
	# By default the FIRST job is a drum tower at the base...
	sim.brain(1)
	var first: Dictionary = (sim.tasks[1] as Array)[0]
	t.eq(int(first["building"]), 4, "R.6: a computer player's first job is a drum tower (type 4)")
	t.eq(sim._base_cell(1), Vector2i(40, 40), "...the base is the shaman's point until a plan is placed")
	for i in range(8):
		sim.tick_tasks(1, -1)
	t.eq(placed.size() >= 1 and int(placed[0][0]) == 4, true, "...and its plan is placed")
	var site := Vector2i(int(placed[0][1]), int(placed[0][2]))
	# State 3 stores the placed plan's DOOR cell (FUN_004b9fc0 at 0x4c6f97,
	# player[+0x36a] at 0x4c6fd0), not its site cell (ai_build_order.md 4.9).
	var pid0 := int(first.get("plan", -1))
	t.check(pid0 >= 0, "...the task records its plan")
	t.eq(sim._base_cell(1), con.door_cell(con.get_plan(pid0)),
		"...and the base MOVES to the first plan's door cell (site %s)" % str(site))
	t.eq(sim.base_moves, 1, "...exactly once")
	t.eq(int(sim.base_r36c.get(1, -1)), 0, "...with +0x36c reset to 0")
	# The ratchet: a building far off the base widens the radius, only on its phase.
	sim.attrib_of(1, 14)
	sc.set_attrib(14, 8)
	bl.register(77, "obj117", 50, 40, 0, 1, 1)
	sim._base_ratchet(1, 5)
	t.eq(int(sim.base_r36c.get(1, 0)), 0, "the radius ratchet waits for its 64-turn phase")
	sim._base_ratchet(1, 51)                       # the turn-only phase: NOT tribe 1's
	t.eq(int(sim.base_r36c.get(1, 0)), 0, "...and the phase carries the tribe (0x00461684): not turn 51 for tribe 1")
	sim._base_ratchet(1, 50)                       # (tribe 1 + 50 + 0xd) & 0x3f == 0
	t.check(int(sim.base_r36c.get(1, 0)) >= 8, "...then max(+0x36c, isqrt(D)/2 + DEFENSE_RAD_INCR)")
	# ...unless DELAY_MAIN_DRUM_TOWER; then the base moves onto the first plan of ANY kind.
	var sim2 = GameAISim.new()
	sim2.main_dt_delay[1] = true
	sim2.command(1, 1110, "BUILD_MAIN_DRUM_TOWER", [])
	t.check(not sim2.main_dt_delay.has(1), "BUILD_MAIN_DRUM_TOWER clears the delay")
	sim2.command(1, 1109, "DELAY_MAIN_DRUM_TOWER", [])
	t.check(sim2.main_dt_delay.has(1), "DELAY_MAIN_DRUM_TOWER sets it")
	# SET_DRUM_TOWER_POS: a tower with arg3 0 starts its spiral there.
	sim2.command(1, 1069, "SET_DRUM_TOWER_POS", [{"value": 100}, {"value": 60}])
	t.eq(sim2.dt_pos[1], Vector2i(50, 30), "SET_DRUM_TOWER_POS stores the spiral origin (half-cells -> cells)")


func _huts(t) -> void:
	_main_dt(t)
	_patrols(t)
	_defend_spot(t)
	_huts_sim(t)
	var doc: Dictionary = t._oracle("ai_hut_shuffle")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var got: Array = Cores.hut_shuffle_core(int(k[0]), int(k[1]), k[2], doc["caps"], doc["work"])
		var want: Array = []
		for m in k[3]:
			want.append([int(m[0]), int(m[1])])
			if int(m[2]) != 1:
				want = [-1]
		if str(got) != str(want):
			bad.append([str(k).substr(0, 300), want, got])
	t._oracle_verdict("ai_hut_shuffle", doc, bad)


class FakeScript:
	extends RefCounted
	var a := {}
	func attrib(i: int) -> int:
		return int(a.get(i, 0))
	func set_attrib(i: int, v: int) -> void:
		a[i] = v


# A one-shaman world: tribe 1's shaman at (40,40), a blue shaman at (44,40).
# Returns {sim, casts, script, ppl}.
func _world(t) -> Dictionary:
	const LevelObjects := preload("res://sim/LevelObjects.gd")
	const Person := preload("res://sim/Person.gd")
	var g: Dictionary = t._dt_world(LevelObjects.BUILD_DRUM_TOWER, 1)
	var sim = g["sim"]
	var casts: Array = []
	sim.cast_spell = func(p: int, name: String, x: int, y: int) -> bool:
		casts.append([p, name, x, y])
		return true
	sim.spell_cost = func(name: String) -> int:
		return {"blast": 10000, "lightning": 50000, "swarm": 90000}.get(name, 50000)
	sim.spell_range = func(_name: String) -> int: return 4096
	sim.mana_of = func(_p: int) -> float: return 1.0
	var script := FakeScript.new()
	sim.scripts[1] = weakref(script)
	var ppl = g["people"]
	var sh: Dictionary = ppl.list[2]
	sh["gx"] = 40
	sh["gy"] = 40
	return {"sim": sim, "casts": casts, "script": script, "ppl": ppl, "sh": sh, "t": t,
		"Person": Person}


func _sim_spells(t) -> void:
	const Person := preload("res://sim/Person.gd")
	# A preacher of blue's with a listener, beside a computer shaman holding a
	# SET_SPELL_ENTRY record: the scan notes her and Blast answers.
	var w: Dictionary = _world(t)
	var sim = w["sim"]
	sim.script_spell_mask[1] = (1 << 2)               # she owns Blast (0x4c29a0 != 0)
	sim.set_spell_entry(1, [{"value": 0}, {"value": 3}, {"value": 0}, {"value": 64},
		{"value": 0}, {"value": 0}])
	var pr: Dictionary = w["ppl"].spawn(Person.M_PERSON_RELIGIOUS, 0, 43, 40)
	pr["preach_hit"] = true
	sim.shaman_own_turn(1, 5)
	var blasts := 0
	for c in w["casts"]:
		if c[1] == "blast" and c[2] == 43 and c[3] == 40:
			blasts += 1
	t.eq(blasts, 1, "a blue preacher with a listener beside her draws Blast on his cell")
	# Casting without owning the spell: the SET_SPELL_ENTRY record alone (Swarm,
	# which aims at the position as given) spends itself on the noted cell.
	var w2: Dictionary = _world(t)
	w2["sim"].set_spell_entry(1, [{"value": 0}, {"value": 5}, {"value": 0}, {"value": 64},
		{"value": 0}, {"value": 0}])
	w2["ppl"].spawn(Person.M_PERSON_WARRIOR, 0, 44, 41)
	w2["sim"].shaman_own_turn(1, 16)              # turn & 0xf == 0: spend the entries
	t.eq(w2["casts"], [[1, "swarm", 44, 41]], "an entry spell is cast at the noted enemy without being owned")
	# Melee: Blast her own cell on the 4A-turn phase.
	var w3: Dictionary = _world(t)
	w3["script"].a[32] = 1                         # SHAMEN_BLAST
	w3["sh"]["state"] = 0x19
	w3["sim"].shaman_own_turn(1, 4)
	t.eq(w3["casts"], [[1, "blast", 40, 40]], "a computer shaman in melee Blasts her own cell")
	var w3b: Dictionary = _world(t)
	w3b["script"].a[32] = 1
	w3b["sh"]["state"] = 0x19
	w3b["sim"].shaman_own_turn(1, 5)
	t.check(w3b["casts"].is_empty(), "...only on the 4A phase")
	# TARGET_BLUE_SHAMAN: Lightning at blue's shaman in range.
	var w4: Dictionary = _world(t)
	w4["script"].a[32] = 1
	w4["ppl"].spawn(Person.M_PERSON_MEDICINE_MAN, 0, 44, 40)
	w4["sim"].set_target_flag(1, 1125)
	w4["sim"].shaman_own_turn(1, 3)               # (tribe 1 + 3) & 3 == 0
	t.eq(w4["casts"], [[1, "lightning", 44, 40]], "TARGET_BLUE_SHAMAN: Lightning at blue's shaman")
	# Blast into the sea: an enemy on the beach, the sea one cell east.
	var w6: Dictionary = _world(t)
	w6["sh"]["gx"] = 46
	w6["ppl"].spawn(Person.M_PERSON_WARRIOR, 0, 49, 40)
	w6["sim"].shaman_own_turn(1, 24)              # (1 + 24 + 7) & 0x1f == 0
	t.check(w6["casts"].size() >= 1 and w6["casts"][0][1] == "blast",
		"enemy at the water's edge: the shaman Blasts (cast %s)" % str(w6["casts"]))
	if not w6["casts"].is_empty():
		t.eq([w6["casts"][0][2], w6["casts"][0][3]], [48, 40],
			"...at the cell one step on the side AWAY from the sea")
	var w7: Dictionary = _world(t)
	w7["sh"]["gx"] = 46
	w7["ppl"].spawn(Person.M_PERSON_WARRIOR, 0, 49, 40)
	w7["sim"].shaman_own_turn(1, 25)
	t.check(w7["casts"].is_empty(), "...and only on its 32-turn phase")
	# SET_SPELL_ENTRY / TARGET_* are stored by command().
	var w5: Dictionary = _world(t)
	w5["sim"].command(1, 1108, "SET_SPELL_ENTRY", [{"value": 2}, {"value": 7}, {"value": 100},
		{"value": 128}, {"value": 4}, {"value": 1}])
	var e: Dictionary = w5["sim"]._entries_of(1)[2]
	t.eq([e["spell"], e["margin"], e["w"], e["op4"], e["op5"]], [7, 100, 128, 4, 1],
		"SET_SPELL_ENTRY stores the record")
	w5["sim"].command(1, 1127, "TARGET_BLUE_DRUM_TOWERS", [])
	t.eq(int(w5["sim"].target_flags[1]), 0x8000, "TARGET_BLUE_DRUM_TOWERS sets its bit")
	w5["sim"].command(1, 1128, "DONT_TARGET_BLUE_DRUM_TOWERS", [])
	t.eq(int(w5["sim"].target_flags[1]), 0, "...and DONT_ clears it")


func _ints(a: Array) -> Array:
	var out: Array = []
	for x in a:
		out.append(int(x))
	return out


func _sea_gate(t) -> void:
	var doc: Dictionary = t._oracle("ai_sea_gate")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var res: int = Cores.reserved_core(int(k[3]), int(k[2]) != 0, k[4], doc["costs"])
		var g: bool = Cores.sea_gate_core(int(k[0]), int(k[1]), res, int(doc["blast_cost"]))
		if (1 if g else 0) != int(k[5]):
			bad.append([str(k).substr(0, 80), k[5], g])
	t._oracle_verdict("ai_sea_gate", doc, bad)


func _castable(t) -> void:
	var doc: Dictionary = t._oracle("ai_entry_castable")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var res: int = Cores.reserved_core(int(k[3]), int(k[2]) != 0, k[4], doc["costs"])
		var rng := {}
		for i in range(8):
			rng[int(k[5][i][0])] = int(k[6][i])
		var got: Array = Cores.entry_castable_core(int(k[0]) != 0, int(k[1]), res, k[5],
			doc["costs"], func(sp: int) -> int: return int(rng.get(sp, 0)))
		if got != _ints(k[7]):
			bad.append([str(k).substr(0, 80), k[7], got])
	t._oracle_verdict("ai_entry_castable", doc, bad)


func _filter(t) -> void:
	var doc: Dictionary = t._oracle("ai_entry_filter")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var got: Array = Cores.entry_filter_core(int(k[0]), int(k[1]), k[2], k[3])
		if got != _ints(k[4]):
			bad.append([str(k).substr(0, 80), k[4], got])
	t._oracle_verdict("ai_entry_filter", doc, bad)


func _entry_cast(t) -> void:
	var doc: Dictionary = t._oracle("ai_entry_cast")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var info := {}
		for cell in k[2]:
			info[int(cell[0])] = {"own": bool(cell[1]), "cls": int(cell[2]),
				"worth": int(cell[3]), "counts": cell[4]}
		var slots: Array = _ints(k[1])
		var casts: Array = []
		Cores.entry_cast_core(int(k[0]), slots, k[3], WorldV.CLASS_FLAGS,
			func(w: int) -> Dictionary: return info[w],
			func(sp: int) -> bool: return int(k[4][sp]) != 0,
			func(sp: int, _w: int) -> bool: return int(k[5][sp]) != 0,
			func(sp: int, w: int) -> int: return (w ^ 0x0202) if int(k[6][sp]) != 0 else -1,
			func(sp: int, w: int) -> void: casts.append([sp, w]))
		var want_casts: Array = []
		for cc in k[7]:
			want_casts.append([int(cc[0]), int(cc[1])])
		if casts != want_casts or slots != _ints(k[8]):
			bad.append([str(k).substr(0, 80), [want_casts, k[8]], [casts, slots]])
	t._oracle_verdict("ai_entry_cast", doc, bad)


func _sea_blast(t) -> void:
	var doc: Dictionary = t._oracle("ai_sea_blast")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var cx0 := (int(k[3]) & 0xfe) >> 1
		var cy0 := (int(k[4]) & 0xfe) >> 1
		var cls: String = k[8]
		var flags_at := func(cx: int, cy: int) -> int:
			var ox: int = ((cx - cx0 + 64) & 127) - 64
			var oy: int = ((cy - cy0 + 64) & 127) - 64
			if absi(ox) > 6 or absi(oy) > 6:
				return 0
			return int(WorldV.CLASS_FLAGS[("0x" + cls[(oy + 6) * 13 + ox + 6]).hex_to_int()])
		var score_at := func(cx: int, cy: int) -> int:
			var ox: int = ((cx - cx0 + 64) & 127) - 64
			var oy: int = ((cy - cy0 + 64) & 127) - 64
			return int(k[9][(oy + 6) * 13 + ox + 6])
		var casts: Array = []
		var mode := String(k[6])
		var can := func() -> bool:
			if mode == "once":
				return casts.is_empty()
			return mode == "1"
		var did: bool = Cores.sea_blast_core(int(k[0]), int(k[1]), int(k[2]) != 0, cx0 * 2, cy0 * 2,
			func() -> bool: return int(k[5]) != 0, can,
			func(_sp: int) -> bool: return int(k[7]) != 0, flags_at, score_at,
			func(i: int) -> Vector2i: return GameAISim.spiral_off(i),
			func(sp: int, w: int) -> void: casts.append([sp, w]))
		var want: Array = []
		for cc in k[11]:
			want.append([int(cc[0]), int(cc[1])])
		if (1 if did else 0) != int(k[10]) or casts != want:
			bad.append([str(k).substr(0, 60), [k[10], want], [did, casts]])
	t._oracle_verdict("ai_sea_blast", doc, bad)


func _shaman_spells(t) -> void:
	var doc: Dictionary = t._oracle("ai_shaman_spells")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var r: Array = _run_case(k, doc["costs"])
		if not r.is_empty():
			bad.append(r)
	t._oracle_verdict("ai_shaman_spells", doc, bad)


func _run_case(k: Array, costs: Array) -> Array:
	var tribe := int(k[0])
	var heads := {}
	for p in k[12]:
		var key := Vector2i(int(p[1]), int(p[2]))
		if not heads.has(key):
			heads[key] = []
		(heads[key] as Array).push_front({"type": int(p[3]), "sub": int(p[4]),
			"owner": int(p[5]), "f11": int(p[6]), "f76": int(p[7]), "id": int(p[0])})
	var disg := {}
	for d in k[13]:
		disg[int(d)] = true
	var ens = k[10]
	var casts: Array = []
	var ncalls := [0]
	var cancast := int(k[24])
	var st := {"cursor": int(k[14]), "limit": 0, "b53a": int(k[15]), "slots": _ints(k[16])}
	var entries: Array = []
	for sp in k[17]:
		entries.append({"spell": int(sp), "margin": 0, "castable": 0, "op4": 0, "op5": 0})
	var ally := {}
	for a in k[23]:
		ally[int(a)] = true
	var c := {
		"tribe": tribe, "target": int(k[1]), "turn": int(k[2]), "A": int(k[3]),
		"flags": int(k[4]), "mana": int(k[5]), "has_shaman": int(k[6]) != 0,
		"sx": int(k[7]), "sy": int(k[8]), "sstate": int(k[9]), "costs": costs,
		"st": st, "entries": entries, "reserved": 0,
		"can": func() -> bool: return cancast != 0 and casts.is_empty(),
		"bucket": func(sp: int) -> bool: return int(k[19][sp]) != 0,
		"in_range": func(sp: int, _w: int) -> bool: return int(k[20][sp]) != 0,
		"aim": func(sp: int, w: int) -> int: return (w ^ 0x0404) if int(k[21][sp]) != 0 else -1,
		"avail": func(sp: int) -> int: return int(k[22][sp]),
		"allied": func(tr: int) -> bool: return ally.has(tr),
		"range_cells": func(sp: int) -> int: return int(k[18][sp]),
		"cast": func(sp: int, w: int) -> void: casts.append([sp, w]),
		"entry_cast": func() -> void: ncalls[0] += 1,
		"spiral": func(i: int) -> Vector2i: return GameAISim.spiral_off(i),
		"disguised": func(p: Dictionary) -> bool: return disg.has(int(p["id"])),
		"people_at": func(cx: int, cy: int) -> Array:
			return heads.get(Vector2i(cx, cy), []),
		"enemy_shaman": func(_tr: int) -> Dictionary:
			if ens == null:
				return {}
			return {"fc": int(ens[0]), "f11": int(ens[1]),
				"pos": Cores.pos_word(int(ens[2]), int(ens[3]))},
		"target_buildings": func(_tr: int) -> Array:
			var out: Array = []
			for b in k[11]:
				out.append({"sub": int(b[1]), "state": int(b[2]), "occ": int(b[3]),
					"first": int(b[4]), "pos": Cores.pos_word(int(b[5]), int(b[6]))})
			return out,
	}
	var fl: int = Cores.shaman_spells_core(c)
	var want_casts: Array = []
	for cc in k[25]:
		want_casts.append([int(cc[0]), int(cc[1])])
	var got_castable: Array = []
	for e in entries:
		got_castable.append(int(e["castable"]))
	var got := [casts, ncalls[0], st["slots"], st["cursor"], st["limit"], fl, got_castable]
	var want := [want_casts, int(k[26]), _ints(k[27]), int(k[28]), int(k[29]),
		int(k[30]), _ints(k[31])]
	if str(got) != str(want):
		return [str(k.slice(0, 10)), want, got]
	return []


# The hut shuffle wired to the sim: a large hut's brave goes to a small hut with
# a bed free, on the 64-turn phase only.
func _huts_sim(t) -> void:
	const LevelObjects := preload("res://sim/LevelObjects.gd")
	const Person := preload("res://sim/Person.gd")
	var g: Dictionary = t._dt_world(LevelObjects.BUILD_HUT_UPGRADED, 1)
	var sim = g["sim"]
	var bld = g["buildings"]
	bld.register(2, "obj117", 44, 40, 0, LevelObjects.BUILD_HUT_BASIC, 1)
	bld.items[1]["subtype"] = 3                    # a large hut
	var brave: Dictionary = g["people"].spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	bld.items[1]["capacity"] = 6
	bld.enter(1, 1, brave)
	var moved: Array = []
	sim.order_person_into = func(p: int, u: Dictionary, b: int) -> bool:
		moved.append([p, int(u.get("subtype", 0)), b])
		return true
	sim.hut_shuffle(1, 5)
	t.check(moved.is_empty(), "the hut shuffle waits for its 64-turn phase")
	sim.hut_shuffle(1, 60)                         # (1 + 60 + 3) & 0x3f == 0
	t.eq(moved, [[1, Person.M_PERSON_BRAVE, 2]], "a large hut's brave is sent to the small hut with a bed free")
	t.eq(bld.items[1]["occupants"], 0, "...and has left the large hut")
	t.check(bool(brave.get("ai_ordered", false)), "...marked AI-ordered (+0x14 |= 1)")
