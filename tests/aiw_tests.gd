extends RefCounted
#
# The AI / worship / person-state residue of 2026-10-21 (briefs B-AIW1..9 of
# docs/engine/decodes/ai_worship_residue.md), each held to its oracle fixture
# through the REAL module:
#
#   aiw_building_census  GameAISim.census_of / _buildings_of     (B-AIW1)
#   vehicle_census       GameAISim.vehicle_census_of + the snapshot read by
#                        AIVehicleTasks (row S7)
#   aiw_base_point       LevelObjects.base_point_word + nav_check (B-AIW3, B-AIW7)
#   aiw_thing_phase      ThingPhase                               (B-AIW6)
#   aiw_victory          Victory + People.kill_all_of             (B-AIW4)
#   aiw_cpatr_load       LevelHeader + AIScript.cpatr_load        (B-AIW5)
#
# run_tests.gd's test_aiw hands itself in as `t`. A missing fixture is a skip.

const GameAISim = preload("res://sim/GameAISim.gd")
const Buildings = preload("res://sim/Buildings.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Victory = preload("res://sim/Victory.gd")
const LevelHeader = preload("res://sim/LevelHeader.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")
const AIScript = preload("res://sim/AIScript.gd")
const ThingPhase = preload("res://sim/ThingPhase.gd")
const Worship = preload("res://sim/Worship.gd")
const AIVehicleTasks = preload("res://sim/AIVehicleTasks.gd")


class _VehStub:
	extends RefCounted
	var items := {}


func run(t) -> void:
	print("\n[AIW residue: census, base point, thing phase, victory, CPATR load, wiring]")
	_census(t)
	_vehicle_census(t)
	_base_point(t)
	_nav_check(t)
	_thing_phase(t)
	_victory(t)
	_cpatr_load(t)
	_one_off(t)
	_attribs(t)
	_commands(t)
	_reserved_train(t)
	_state_flags(t)


func _fixture(t, name: String) -> Dictionary:
	var d: Dictionary = t._oracle(name)
	return d


# --- B-AIW1: the building census (aiw_building_census, 400 cases) ---------------
func _census(t) -> void:
	var doc := _fixture(t, "aiw_building_census")
	if doc.is_empty():
		return
	var bad := 0
	var first := ""
	for c in doc["cases"]:
		var got: Dictionary = GameAISim.census_of(c[0])
		var ok: bool = got["count"] == _ints2(c[1]) and got["all"] == _ints2(c[2]) \
				and got["total"] == _ints1(c[3])
		if not ok:
			bad += 1
			if first == "":
				first = str(c[0])
	t.eq(bad, 0, "census: GameAISim.census_of reproduces the exe's arrays on all %d cases (first bad %s)"
		% [doc["cases"].size(), first])

	# The same cases through real Buildings and the symbol reads a script makes.
	var bad_read := 0
	var n_read := 0
	for ci in range(0, doc["cases"].size(), 8):
		var c: Array = doc["cases"][ci]
		var bs = Buildings.new()
		var id := 1
		for th in c[0]:
			bs.register(id, "obj145", 5 + (id % 100), 5 + (id / 100), 0, int(th[0]), int(th[2]))
			bs.items[id]["state"] = int(th[1])
			id += 1
		var sim = GameAISim.new()
		sim.buildings = bs
		for p in range(4):
			for kind in range(16):
				var sub := kind + GameAISim.BUILDING_SUBTYPE_BASE
				n_read += 1
				if sim._buildings_of(p, 0, kind, false) != int(c[1][p][sub]) \
						or sim._buildings_of(p, 0, kind, true) != int(c[2][p][sub]):
					bad_read += 1
	t.eq(bad_read, 0, "census: the symbol reads (INT_M_BUILDING_* and PARTIAL) agree on %d reads" % n_read)

	# A SNAPSHOT: armed, a script reads last turn's numbers until the next census.
	var bs2 = Buildings.new()
	bs2.register(1, "obj145", 20, 20, 0, 1, 1)
	var sim2 = GameAISim.new()
	sim2.buildings = bs2
	sim2.census_arm_empty()
	t.eq(sim2._buildings_of(1, 0, 0, false), 0, "census: turn 0 reads the empty snapshot")
	sim2.building_census()
	t.eq(sim2._buildings_of(1, 0, 0, false), 1, "census: ...and the next turn sees the hut")
	bs2.items[1]["state"] = Buildings.STATE_BURNING
	t.eq(sim2._buildings_of(1, 0, 0, false), 1, "census: a hut that caught fire still counts until the census runs")
	sim2.building_census()
	t.eq(sim2._buildings_of(1, 0, 0, false), 0, "census: a burning hut is not in the normal array")
	t.eq(sim2._buildings_of(1, 0, 0, true), 1, "census: ...but is in PARTIAL_BUILDING_COUNT's")


# --- Row S7: the vehicle census words +0xba5 (vehicle_census, 400 cases) -------
func _vehicle_census(t) -> void:
	var doc := _fixture(t, "vehicle_census")
	if not doc.is_empty():
		var bad := 0
		for c in doc["cases"]:
			if GameAISim.vehicle_census_of(c[0]) != _ints2(c[1]):
				bad += 1
		t.eq(bad, 0, "vehicle census: words +0xba5 agree with FUN_004ecac0 on %d cases" % doc["cases"].size())
	# The AI pass reads the LAST census: a boat made, or re-owned, after it is
	# counted only once the next census has run (0x4ecc83 clear, 0x4ecfeb add,
	# census at world-turn step 12, AI pass before the next world turn).
	var vs := _VehStub.new()
	vs.items[1] = {"id": 1, "sub": 1, "owner": 0, "census_owner": 0, "count": 0}
	var sim = GameAISim.new()
	sim.vehicles = vs
	sim.building_census()
	t.eq(AIVehicleTasks.vehicle_symbol(sim, 0, 1228), 1, "vehicle census: blue's boat counts after the census")
	vs.items[2] = {"id": 2, "sub": 1, "owner": 0, "census_owner": 0, "count": 0}
	vs.items[1]["census_owner"] = 1
	t.eq(AIVehicleTasks.vehicle_symbol(sim, 0, 1228), 1, "vehicle census: a new boat and a re-owned one are not seen before the next census")
	t.eq(AIVehicleTasks.vehicle_symbol(sim, 0, 1230), 0, "vehicle census: ...red still reads no boat")
	sim.building_census()
	t.eq(AIVehicleTasks.vehicle_symbol(sim, 0, 1228), 1, "vehicle census: the next census counts the new boat, not the re-owned one")
	t.eq(AIVehicleTasks.vehicle_symbol(sim, 0, 1230), 1, "vehicle census: ...and red now has one, by census owner")
	t.eq(AIVehicleTasks.family_vehicles(sim, 1), [1, 0, 0, 0], "vehicle census: the family count reads the same words")


func _ints1(a: Array) -> Array:
	var out: Array = []
	for v in a:
		out.append(int(v))
	return out


func _ints2(a: Array) -> Array:
	var out: Array = []
	for r in a:
		out.append(_ints1(r))
	return out


# --- B-AIW7/3: the +0x5a2 word (aiw_base_point, 600 cases) ----------------------
func _base_point(t) -> void:
	var doc := _fixture(t, "aiw_base_point")
	if doc.is_empty():
		return
	var bad := 0
	for c in doc["cases"]:
		var got: int = LevelObjects.base_point_word(int(c[0]), int(c[2]), int(c[3]), int(c[4]))
		if got != int(c[5]):
			bad += 1
	t.eq(bad, 0, "base point: LevelObjects.base_point_word reproduces the exe on all %d cases"
		% doc["cases"].size())
	# The word names the shaman's CELL (x >> 9, y >> 9).
	t.eq(LevelObjects.base_point_cell(LevelObjects.base_point_word(7, 40 * 512 + 100, 70 * 512 + 300, 0)),
		Vector2i(40, 70), "base point: the word's bytes are the half-cell coordinates, cell = byte >> 1")


# --- B-AIW3: NAV_CHECK measures from the real base ------------------------------
func _nav_check(t) -> void:
	var box := func(w, x0: int, y0: int, wd: int, ht: int, alt: int) -> void:
		for y in range(y0, y0 + ht):
			for x in range(x0, x0 + wd):
				w.set_alt(x, y, alt)
	var nav_args := func(tribe: int, mode: int, what: int, latch: int) -> Array:
		return [
			{"raw": tribe, "kind": "enum", "value": tribe},
			{"raw": mode, "kind": "enum", "value": mode},
			{"raw": 0, "kind": "value", "value": what},
			{"raw": 0, "kind": "value", "value": latch},
			{"raw": 0, "kind": "raw", "value": 0},
		]
	var w = PopWorld.new()
	box.call(w, 20, 20, 10, 10, 400)        # island A
	box.call(w, 60, 60, 10, 10, 400)        # island B
	var ppl = People.new()
	ppl.spawn(Person.M_PERSON_BRAVE, 1, 22, 22)      # the AI's first person: island A
	var bs = Buildings.new()
	bs.register(1, "obj145", 25, 25, 0, 1, 0)        # BLUE hut on island A
	var sim = GameAISim.new()
	sim.people = ppl
	sim.buildings = bs
	sim.world = w
	var ask: Array = nav_args.call(1118, GameAISim.NAV_ATTACK_BUILDING, GameAISim.NAV_NO_SPECIFIC_BUILDING + 0, 0)
	# Model 0 is the engine's "no specific building" bug; ask for the hut by id.
	ask = nav_args.call(1118, GameAISim.NAV_ATTACK_BUILDING, 1, 0)
	t.eq(sim.nav_check(1, ask), 1, "nav_check: with no shaman cell, the first-person stand-in reaches the hut")
	# The shaman's level cell is on island B: the base is THERE, and island A is
	# not reachable from it (0x4f6020 reads +0x5a2, not the first person).
	sim.base_cell_of = func(_p: int) -> Vector2i: return Vector2i(65, 65)
	t.eq(sim.nav_check(1, ask), 0, "nav_check: measures from the shaman's cell (+0x5a2), not the first person")
	# The CONSTRUCT latch (+0x5b4 / +0x36a) overrides it.
	sim.base_latch[1] = Vector2i(23, 23)
	t.eq(sim.nav_check(1, ask), 1, "nav_check: the moved base (+0x36a) wins over +0x5a2")


# --- B-AIW6: the per-type thing phase (aiw_thing_phase, 300 cases) --------------
func _thing_phase(t) -> void:
	var doc := _fixture(t, "aiw_thing_phase")
	if doc.is_empty():
		return
	t.eq(ThingPhase.NO_ADVANCE, _ints1(doc["no_advance_types"]), "thing phase: only the fixture's types stand still")
	var bad := 0
	for c in doc["cases"]:
		var tp = ThingPhase.new()
		tp.ctr = _ints1(c[0])
		var got: Array = []
		for ty in c[1]:
			got.append(tp.create(int(ty)))
		if got != _ints1(c[2]) or tp.ctr != _ints1(c[3]):
			bad += 1
	t.eq(bad, 0, "thing phase: ThingPhase.create reproduces FUN_004ed8a0 on all %d cases" % doc["cases"].size())

	# Wired: the k-th person of a level starts at k-1, even after deaths.
	var ppl = People.new()
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 10, 10)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 12, 10)
	ppl.list.erase(a)
	var c: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 2, 14, 10)
	t.eq([a["phase"], b["phase"], c["phase"]], [0, 1, 2],
		"thing phase: People.spawn takes the type-1 counter (not list.size(), which a death rewinds)")
	var bs = Buildings.new()
	bs.register(1, "obj145", 20, 20, 0, 1, 0)
	bs.register(2, "obj145", 30, 20, 0, 1, 1)
	t.eq([bs.items[1]["age"], bs.items[2]["age"]], [0, 1], "thing phase: Buildings take the type-2 counter")
	# Worship: level objects are created in file order per category; a Vault's
	# t2e and a trigger's gate phase are that start plus their own turns.
	var wo = Worship.new()
	wo.setup([
		{"slot": 1, "cat": LevelObjects.CAT_BUILDING, "type": 1, "x": 5, "y": 5, "owner": 0},
		{"slot": 2, "cat": LevelObjects.CAT_SITE, "type": LevelObjects.SITE_TRIGGER, "x": 9, "y": 9,
			"refs": [], "owner": 255},
		{"slot": 3, "cat": LevelObjects.CAT_BUILDING, "type": LevelObjects.BUILD_VAULT, "x": 7, "y": 7, "owner": 0},
	])
	t.eq(int(wo.vaults[Vector2i(7, 7)]["ph0"]), 1, "thing phase: the Vault is the second building made (+0x2e starts 1)")
	t.eq(int(wo.triggers[0]["ph0"]), 0, "thing phase: the trigger is the first type-6 thing")
	wo.turn_no = 3
	t.eq(wo._thing_phase(wo.vaults[Vector2i(7, 7)]), 4, "thing phase: ...and reads start + turns lived")


# --- B-AIW4: the endgame test (aiw_victory, 2,500 cases) ------------------------
func _victory(t) -> void:
	var doc := _fixture(t, "aiw_victory")
	if doc.is_empty():
		return
	var bad := 0
	var first := ""
	for c in doc["cases"]:
		var v = Victory.new(null, int(c[1]), int(c[2]))
		var rec: Array = c[3]
		v.population = func(p: int) -> int: return int(rec[p][2])
		v.slot_active = func(p: int) -> bool: return int(rec[p][1]) != 0
		for p in range(4):
			if int(rec[p][0]) != 0:
				v.mark[p] = int(rec[p][0])
			if int(rec[p][3]) != 0:
				v.flags[p] = int(rec[p][3])
		# The REAL kill path: the local player's people, each with his fixture health.
		var ppl = People.new()
		for h in c[4]:
			var m: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, int(c[1]), 10, 10)
			m["health"] = int(h)
			m["flags3"] = int(m["flags3"]) | Person.FLAG3_SHIELDED | Person.FLAG3_BLOODLUST
		v.kill_all = ppl.kill_all_of
		var out := v.evaluate(int(c[0]))
		var marks: Array = []
		for p in range(4):
			marks.append(int(v.mark.get(p, 0)))
		var ok: bool = out == int(c[5]) and marks == _ints1(c[6]) \
				and v.killed_last == int(c[7]) and v.cleanup_calls == _ints1(c[8]) \
				and v.tribes_destroyed == int(c[9])
		if ok and v.killed_last > 0:
			for m in ppl.list:
				if int(m["health"]) > 0:
					ok = false         # every local follower took his own health
		if not ok:
			bad += 1
			if first == "":
				first = "%s -> out %d marks %s killed %d calls %s stat %d" % [str(c), out, str(marks),
					v.killed_last, str(v.cleanup_calls), v.tribes_destroyed]
	t.eq(bad, 0, "victory: Victory reproduces FUN_00418e30 on all %d cases (first bad %s)"
		% [doc["cases"].size(), first])

	# The script's verdict reaches it: TRIGGER_LEVEL_LOST / WON set the LOCAL
	# player's bits 2 / 4 (the seam hands a Callable(won) to Main).
	var sim = GameAISim.new()
	var v2 = Victory.new(null, 0, 2)
	v2.population = func(_p: int) -> int: return 5
	sim.level_trigger = func(won: bool) -> void:
		v2.flags[0] = int(v2.flags.get(0, 0)) | (Victory.FLAG_FORCE_WIN if won else Victory.FLAG_FORCE_LOSE)
	sim.command(2, GameAISim.CMD_TRIGGER_LEVEL_LOST, "TRIGGER_LEVEL_LOST", [])
	t.eq(int(v2.flags.get(0, 0)), 2, "victory: TRIGGER_LEVEL_LOST sets bit 2 on the local player, whoever ran it")
	t.eq(v2.evaluate(32), Victory.OUTCOME_LOST, "victory: ...and the level is lost with people still alive")
	var v3 = Victory.new(null, 0, 2)
	v3.population = func(p: int) -> int: return 5
	sim.level_trigger = func(won: bool) -> void:
		v3.flags[0] = int(v3.flags.get(0, 0)) | (Victory.FLAG_FORCE_WIN if won else Victory.FLAG_FORCE_LOSE)
	sim.command(2, GameAISim.CMD_TRIGGER_LEVEL_WON, "TRIGGER_LEVEL_WON", [])
	t.eq(v3.evaluate(32), Victory.OUTCOME_WON, "victory: TRIGGER_LEVEL_WON wins through a living enemy")


# --- B-AIW5: per-player scripts and the zeroed attributes (aiw_cpatr_load) ------
func _cpatr_load(t) -> void:
	var doc := _fixture(t, "aiw_cpatr_load")
	if doc.is_empty():
		return
	var bad_hdr := 0
	var bad_rec := 0
	var bad_attr := 0
	var compared := 0
	var first := ""
	for c in doc["cases"]:
		var hdr = LevelHeader.new()
		var path := "res://gamedata/levl2%03d.hdr" % int(c[0])
		if not hdr.load_header(path):
			continue
		var want_n: Array = []
		for k in range(int(c[1]) - 1):
			want_n.append(int(c[2][k]))
		if hdr.player_count != int(c[1]) or hdr.ai_scripts != want_n:
			bad_hdr += 1
			if first == "":
				first = "level %d header" % int(c[0])
			continue
		var all_there := true
		for no in hdr.ai_scripts:
			if not FileAccess.file_exists("res://gamedata/ai/cpatr%03d.dat" % int(no)):
				all_there = false
		var res: Dictionary = AIScript.cpatr_load(hdr.ai_scripts, func(no: int) -> PackedByteArray:
			var f := "res://gamedata/ai/cpatr%03d.dat" % no
			return FileAccess.get_file_as_bytes(f) if FileAccess.file_exists(f) else PackedByteArray())
		# The attribute blocks are ALL ZERO after the load, on every header.
		for p in range(4):
			if (res["attribs"][p] as PackedByteArray) != PackedByteArray(_ints1(c[4][p])):
				bad_attr += 1
		var seen: Array = []
		for r in c[3]:
			var pair := [int(r[0]), int(r[1])]
			if not seen.has(pair):
				seen.append(pair)
		if res["reads"] != seen:
			bad_hdr += 1
			if first == "":
				first = "level %d reads %s vs %s" % [int(c[0]), str(res["reads"]), str(seen)]
		if all_there:
			compared += 1
			for k in range(3):
				if (res["records"][k] as PackedByteArray) != PackedByteArray(_ints1(c[5][k])):
					bad_rec += 1
					if first == "":
						first = "level %d record %d" % [int(c[0]), k]
	t.check(compared > 20, "cpatr load: %d headers had every named CPATR shipped to compare" % compared)
	t.eq(bad_hdr, 0, "cpatr load: header player count, per-player numbers and file reads match (first %s)" % first)
	t.eq(bad_attr, 0, "cpatr load: all four attribute blocks are zero after the load, every header")
	t.eq(bad_rec, 0, "cpatr load: the +0x50 StartingThings records arrive intact")


# --- B-AIW2: per-player one-off charges -----------------------------------------
func _one_off(t) -> void:
	var sim = GameAISim.new()
	var arg := func(tribe: int, spell: int) -> Array:
		return [{"raw": tribe, "kind": "enum", "value": tribe}, {"raw": spell, "kind": "value", "value": spell}]
	# Every shipped CPATR has zeros at +0x64..+0x83, so every computer player starts at 0.
	var rec := PackedByteArray()
	rec.resize(AIScript.CPATR_RECORD_BYTES)
	sim.set_one_off_from_record(1, rec)
	t.eq(sim.num_one_off_spells(arg.call(1, 5)), 0, "one-off: a computer player with a zero CPATR starts at 0")
	# A synthetic record: +0x14 + spell. The low nibble only.
	rec[0x14 + 5] = 0x23
	sim.set_one_off_from_record(2, rec)
	t.eq(sim.num_one_off_spells(arg.call(2, 5)), 3, "one-off: player 2 reads its own CPATR byte & 0xf")
	t.eq(sim.num_one_off_spells(arg.call(1, 5)), 0, "one-off: ...and player 1's array is not player 2's")
	# Player 0 from the header bytes (the old property).
	var hb := PackedByteArray()
	hb.resize(32)
	hb[7] = 2
	sim.spell_charges = hb
	t.eq(sim.num_one_off_spells(arg.call(0, 7)), 2, "one-off: player 0 reads the level header's bytes")
	# A Vault / head grant goes to the worshipping tribe only. The query reads
	# the LOW nibble (0x004c2b40), which add_charge (0x4c2cd0) raises; the
	# single-shot mark (add_single, the HIGH nibble) is not what it counts.
	var sc = preload("res://sim/SpellCharges.gd").new()
	sim.charges_mod = sc
	sc.add_single(1, 7)
	t.eq(sim.num_one_off_spells(arg.call(1, 7)), 0, "one-off: a single-shot mark alone is the HIGH nibble, not counted")
	sc.add_charge(1, 7)
	t.eq(sim.num_one_off_spells(arg.call(1, 7)), 1, "one-off: a grant to tribe 1 counts for tribe 1")
	t.eq(sim.num_one_off_spells(arg.call(0, 7)), 2, "one-off: ...and not for tribe 0")
	sim.one_off_clear(0, 7)
	t.eq(sim.num_one_off_spells(arg.call(0, 7)), 0, "one-off: REMOVE_PLAYER_THING zeroes the byte")
	# ONE NIBBLE (0x4f4e8a..0x4f4eb1): a start byte is spent like any charge.
	# The start bytes are seeded into SpellCharges when it is attached (or when
	# a record arrives after it), so a cast that spends one leaves one fewer.
	var s2 = GameAISim.new()
	var hb2 := PackedByteArray()
	hb2.resize(32)
	hb2[3] = 2
	s2.spell_charges = hb2
	var sc2 = preload("res://sim/SpellCharges.gd").new()
	s2.charges_mod = sc2
	t.eq(sc2.charges(0, 3), 2, "one-off: the header's start byte is seeded into the counter")
	t.check(sc2.spend(0, 3), "one-off: ...so a cast can spend a START charge")
	t.eq(s2.num_one_off_spells(arg.call(0, 3)), 1, "one-off: ...and the nibble reads one lower")
	var rec2 := PackedByteArray()
	rec2.resize(AIScript.CPATR_RECORD_BYTES)
	rec2[0x14 + 5] = 0x21
	s2.set_one_off_from_record(3, rec2)
	t.eq(sc2.charges(3, 5), 1, "one-off: a CPATR record arriving after the counter is seeded too")
	s2.one_off_clear(3, 5)
	t.eq(sc2.charges(3, 5), 0, "one-off: REMOVE zeroes the counter's nibble for a computer player")
	# A saved game's pour (SaveState.pouring) restores _seeded and the counters
	# as saved: the setters must not re-seed or wipe them. Without the guard the
	# pour's charges_mod assignment emptied _seeded, so after a load
	# one_off_count added the start nibble AGAIN on top of the counter (the
	# round trip on 2006 differed in `_seeded`).
	const SaveStateS = preload("res://sim/SaveState.gd")
	var s3 = GameAISim.new()
	var hb3 := PackedByteArray()
	hb3.resize(32)
	hb3[4] = 3
	s3.spell_charges = hb3
	var sc3 = preload("res://sim/SpellCharges.gd").new()
	s3.charges_mod = sc3
	t.check(sc3.spend(0, 4), "load pour: a start charge spent before the save")
	SaveStateS.pouring = true
	s3.charges_mod = null                # the pour sets every variable in turn...
	s3.spell_charges = hb3
	s3.charges_mod = sc3
	SaveStateS.pouring = false
	t.check(s3._seeded.has(0), "load pour: _seeded survives the setters")
	t.eq(sc3.charges(0, 4), 2, "load pour: the counter is not re-seeded over the saved value")
	t.eq(s3.num_one_off_spells(arg.call(0, 4)), 2, "load pour: the nibble reads the saved count, not start + count")


func _attribs(t) -> void:
	var hdr = LevelHeader.new()
	if not hdr.load_header("res://gamedata/levl2012.hdr"):
		t.skipped += 1
		return
	t.eq(hdr.ai_scripts, [60, 61, 62], "attribs: levl2012 gives its three computer players three different scripts")
	var sc = AIScript.parse(FileAccess.get_file_as_bytes("res://gamedata/ai/cpscr060.dat"), 1)
	if sc == null:
		t.skipped += 1
		return
	sc.set_attribs(FileAccess.get_file_as_bytes("res://gamedata/ai/cpatr060.dat"))     # the old reading
	sc.engine_init_attribs()
	var nz := 0
	for i in range(AIScript.ATTRIB_COUNT):
		if sc.attribs[i] != 0:
			nz += 1
	t.eq(nz, 1, "attribs: the engine start state has exactly one non-zero INT_ATTR_*")
	t.eq(int(sc.attribs[43]), 12, "attribs: ...INT_ATTR_SPELL_DELAY = 12 (0x461dfd)")
	var rec := PackedByteArray()
	rec.resize(0x88)
	rec.encode_u32(0x54, 1 << 7)
	sc.set_cpatr_record(rec)
	t.eq(int(sc.buildings_available), 1 << 7, "attribs: the StartingThings record still feeds building availability")
	t.eq(int(sc.attribs[0]), 0, "attribs: ...without touching the attributes")
	# WP06-01: FUN_00485e60 copies the whole 56-byte record (0x485f15) to the
	# computer player's own availability record, so its +0 spell mask is what
	# 0x004c29a0 calls OWNED and +4/+8/+0xc are 0x00408dd0's three masks.
	var sim = GameAISim.new()
	var r56 := FileAccess.get_file_as_bytes("res://gamedata/ai/cpatr010.dat").slice(0x50, 0x88)
	sim.set_start_record(2, r56)
	t.eq(sim._spell_avail(2, 2), 1, "start record: cpatr010's +0x50 mask owns Blast (code 1, 0x4c2a32)")
	t.eq(sim._spell_avail(2, 3), 0, "start record: ...and not spell 3 (bit clear in 0x20404)")
	t.eq(sim._spell_avail(1, 2), 0, "start record: ...for that player only")
	var rb := PackedByteArray()
	rb.resize(56)
	rb.encode_u32(4, 1 << 3)          # permanent
	rb.encode_u32(8, 1 << 5)          # level
	rb.encode_u32(0xc, 1 << 6)        # once
	sim.set_start_record(3, rb)
	var ty := {"raw": GameAISim.T_BUILDING_TYPE, "kind": "value", "value": GameAISim.T_BUILDING_TYPE}
	var one := func(v: int) -> Dictionary: return {"raw": v, "kind": "value", "value": v}
	t.eq(sim.i_have_one_shot(3, [ty, one.call(3)]), 0, "start record: a PERMANENT building is code 1, not a one-shot")
	t.eq(sim.i_have_one_shot(3, [ty, one.call(5)]), 1, "start record: a LEVEL building is code 2 (0x408e19)")
	t.eq(sim.i_have_one_shot(3, [ty, one.call(6)]), 1, "start record: a ONCE building is code 3 (0x408e10)")
	t.eq(sim.i_have_one_shot(3, [ty, one.call(7)]), 0, "start record: an absent building is code 0")


# --- B-AIW8: script commands ----------------------------------------------------
func _commands(t) -> void:
	var sim = GameAISim.new()
	var arg := func(v: int) -> Dictionary: return {"raw": v, "kind": "value", "value": v}
	# DELETE_SMOKE_STUFF x y r: the (2r+1)^2 cells, the four effect subtypes.
	var got := {"cells": [], "subs": []}
	sim.delete_smoke = func(cells: Array, subs: Array) -> int:
		got["cells"] = cells
		got["subs"] = subs
		return 3
	sim.command(1, GameAISim.CMD_DELETE_SMOKE_STUFF, "DELETE_SMOKE_STUFF", [arg.call(80), arg.call(100), arg.call(2)])
	t.eq((got["cells"] as Array).size(), 25, "DELETE_SMOKE_STUFF: a (2r+1)^2 block of cells")
	t.check((got["cells"] as Array).has(Vector2i(40, 50)), "DELETE_SMOKE_STUFF: centred on the byte point (x>>1, y>>1)")
	t.eq(got["subs"], [0x42, 0x4b, 0x4f, 0x55], "DELETE_SMOKE_STUFF: effects 0x42, 0x4b, 0x4f and 0x55")
	# REMOVE_HEAD_AT_POS: the worship trigger on that cell goes - and the
	# delete's 6/6 arm (0x4ef382 -> FUN_004a6e20 at 0x4ef39b) sinks the head on
	# its cell (monument_spells.md §5).
	var wo = Worship.new()
	wo.triggers = [{"cell": Vector2i(10, 12), "dead": false, "head": 5}, {"cell": Vector2i(11, 12), "dead": false, "head": 6}]
	wo.heads = {5: {"cell": Vector2i(10, 12)}}
	sim.remove_head = func(c: Vector2i) -> int: return 1 if wo.remove_trigger_at(c) else 0
	sim.command(1, GameAISim.CMD_REMOVE_HEAD_AT_POS, "REMOVE_HEAD_AT_POS", [arg.call(20), arg.call(24)])
	t.eq(wo.triggers.size(), 1, "REMOVE_HEAD_AT_POS: the trigger on the cell is deleted")
	t.eq(Vector2i(wo.triggers[0]["cell"]), Vector2i(11, 12), "REMOVE_HEAD_AT_POS: only that one")
	t.eq(wo.heads.size(), 0, "REMOVE_HEAD_AT_POS: the head on that cell leaves the standing list")
	var sank := false
	for ev in wo.events:
		if String(ev.get("kind", "")) == "head_sink":
			sank = true
	t.check(sank, "REMOVE_HEAD_AT_POS: ...and sinks, as a spent head does")
	# The script timer: n SECONDS = n * 12 turns, one off per turn; no display.
	t.eq(sim.command(1, GameAISim.CMD_HAS_TIMER_REACHED_ZERO, "HAS_TIMER_REACHED_ZERO", [arg.call(0)]), 0,
		"timer: unarmed at level start (the footage question is open)")
	sim.command(1, GameAISim.CMD_SET_TIMER_GOING, "SET_TIMER_GOING", [arg.call(2)])
	t.eq(int(sim.script_timer["count"]), 24, "timer: SET_TIMER_GOING 2 = 24 turns")
	for _i in range(23):
		sim.timer_turn()
	t.eq(sim.command(1, GameAISim.CMD_HAS_TIMER_REACHED_ZERO, "HAS_TIMER_REACHED_ZERO", [arg.call(0)]), 0,
		"timer: 23 turns in, not yet")
	sim.timer_turn()
	sim.timer_turn()
	t.eq(int(sim.script_timer["count"]), 0, "timer: the count stops at zero")
	t.eq(sim.command(1, GameAISim.CMD_HAS_TIMER_REACHED_ZERO, "HAS_TIMER_REACHED_ZERO", [arg.call(0)]), 1,
		"timer: running and zero = reached")
	sim.command(1, GameAISim.CMD_REMOVE_TIMER, "REMOVE_TIMER", [])
	t.eq(sim.command(1, GameAISim.CMD_HAS_TIMER_REACHED_ZERO, "HAS_TIMER_REACHED_ZERO", [arg.call(0)]), 0,
		"timer: REMOVE_TIMER stops it")
	# The visual-RNG seed and the hypnotism way-back marker.
	t.eq(preload("res://sim/Preaching.gd").VSEED_LEVEL_START, 0x09d78afe, "visual RNG: the level-start seed 0x09d78afe")
	t.eq(preload("res://sim/Preaching.gd").new()._vseed, 0x09d78afe, "visual RNG: a fresh Preaching starts from it")
	# NAV_CHECK mode 2 targets the enemy SHAMAN, not his first person.
	var ppl = People.new()
	ppl.spawn(Person.M_PERSON_BRAVE, 0, 20, 20)
	ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 33, 31)
	var sim2 = GameAISim.new()
	sim2.people = ppl
	var tg: Dictionary = sim2._nav_target(0, GameAISim.NAV_ATTACK_PERSON, 0)
	t.eq(tg.get("cell", Vector2i(-1, -1)), Vector2i(33, 31), "NAV_CHECK mode 2: the enemy shaman's cell")


# --- the +0x76 & 0x800 'reserved for training' bit ------------------------------
func _reserved_train(t) -> void:
	var sim = GameAISim.new()
	var ppl = People.new()
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 20, 20)
	sim.people = ppl
	sim.world = PopWorld.new()
	var row: Array = sim._pf_row(1, a)
	t.eq(int(row[3]), 0, "reserved: an ordinary brave's +0x76 & 0x804 column is 0")
	a[Person.RESERVED_TRAIN] = true
	row = sim._pf_row(1, a)
	t.eq(int(row[3]), 0x800, "reserved: ...and 0x800 once he is reserved")
	t.eq(sim._collect_people(1, Person.M_PERSON_BRAVE, 1, []).size(), 0, "reserved: the gather sweeps refuse him")
	ppl.set_state(a, Person.STATE_SCATTER)
	t.check(not a.has(Person.RESERVED_TRAIN), "reserved: cleared by the next state entry")
	t.eq(sim._collect_people(1, Person.M_PERSON_BRAVE, 1, []).size(), 1, "reserved: ...and he can be gathered again")


# --- B-AIW9: the per-state flag names -------------------------------------------
func _state_flags(t) -> void:
	var names := [Person.STATEFLAG_NO_HEALTH_CHECK, Person.STATEFLAG_MAY_BORED, Person.STATEFLAG_RELEASES_SLOT,
		Person.STATEFLAG_AVAILABLE, Person.STATEFLAG_KEEPS_FIGHT_TARGET, Person.STATEFLAG_NOT_CONVERTIBLE,
		Person.STATEFLAG_NO_SCAN, Person.STATEFLAG_UNUSED]
	t.eq(names, [1, 2, 4, 8, 0x10, 0x20, 0x40, 0x80], "state flags: all eight bits named, in order")
	var seen := 0
	for f in Person.STATE_FLAGS:
		seen |= int(f)
	t.eq(seen, 0xff, "state flags: the table uses every one of the eight bits (0x80 only by state 0x21)")
	var uses80 := 0
	for s in range(Person.STATE_FLAGS.size()):
		if (int(Person.STATE_FLAGS[s]) & Person.STATEFLAG_UNUSED) != 0:
			uses80 += 1
	t.eq(uses80, 1, "state flags: 0x80 is set for one state and read by nobody")
