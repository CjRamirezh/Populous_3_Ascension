extends RefCounted
#
# Work package WP10 (docs/gap-register.md, "Campaign data: save and load,
# objectives, victory, level headers"). The saved-game engine first
# (sim/SaveState.gd, sim/SaveGame.gd, docs/formats/save-game.md §7): the
# generic snapshot is held to the properties a load depends on — identity,
# types, wiring kept, ids fixed up, the tags it writes taken back out — and a
# real slice of the sim (people + combat + guard orders) is saved mid-fight,
# poured into a fresh copy and run on, turn for turn, against the original.

const SaveState = preload("res://sim/SaveState.gd")
const SaveGame = preload("res://sim/SaveGame.gd")
const GS = preload("res://tests/guard_staged.gd")
const Person = preload("res://sim/Person.gd")
const DynamicLights = preload("res://sim/DynamicLights.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const PauseMenu = preload("res://ui/PauseMenu.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")
const Spells = preload("res://sim/Spells.gd")
const LevelEnd = preload("res://ui/LevelEnd.gd")
const Campaign = preload("res://sim/Campaign.gd")
const Celebration = preload("res://sim/Celebration.gd")
const People = preload("res://sim/People.gd")
const BuildingsS = preload("res://sim/Buildings.gd")
const BuildingDebris = preload("res://render/BuildingDebris.gd")


func run(t) -> void:
	_identity_and_types(t)
	_tags_removed(t)
	_wiring_and_callables(t)
	_id_fixup(t)
	_reuse_fresh(t)
	_statics(t)
	_sim_round_trip(t)
	_slots(t)
	_pause_menu_slots(t)
	_shipped_levels_have_objects(t)
	_effect_ids(t)
	_space_at_level_end(t)
	_objective_types(t)
	_celebration_order_and_eject(t)
	_smoke_roll_ignores_ids(t)
	_debris_round_trip(t)


# ---- the generic snapshot ----------------------------------------------------

class Holder extends RefCounted:
	var a: Array = []
	var b: Array = []
	var d: Dictionary = {}
	var typed: Array[int] = []
	var typed_d: Dictionary[String, int] = {}
	var light = null
	var rng := RandomNumberGenerator.new()
	var hook: Callable = Callable()
	var bound: Callable = Callable()
	var weak = null
	var other = null
	var n := 0

	func add(x: int, y: int) -> int:
		return x + y + n


func _round(src: Object, dst: Object, statics := {}) -> SaveState:
	var s := SaveState.new()
	s.encode(src, statics)
	var bytes := s.to_bytes()
	var s2 := SaveState.new()
	s2.from_bytes(bytes)
	s2.apply(dst)
	return s2


func _identity_and_types(t) -> void:
	var h := Holder.new()
	var shared := {"x": 1, "v": Vector2i(3, 4)}
	h.a = [shared, shared, PackedInt32Array([5, 6])]
	h.b = [shared]
	h.d = {"s": shared, 7: "seven", Vector2i(1, 2): [1.5, "q"]}
	h.typed = [1, 2, 3]
	h.typed_d = {"k": 9}
	h.light = DynamicLights.Light.new()
	h.light.alive = true
	h.rng.seed = 12345
	h.rng.randi()
	var want := h.rng.randi()
	h.rng.seed = 12345
	h.rng.randi()
	var dst := Holder.new()
	_round(h, dst)
	t.check(is_same(dst.a[0], dst.a[1]) and is_same(dst.a[0], dst.b[0]) \
		and is_same(dst.a[0], dst.d["s"]),
		"save: a dictionary held in four places comes back as ONE dictionary")
	t.check(not is_same(dst.a[0], shared), "save: ...a new one, not the saved run's")
	t.eq(dst.a[0]["v"], Vector2i(3, 4), "save: vectors inline")
	t.eq(dst.a[2], PackedInt32Array([5, 6]), "save: packed arrays inline")
	t.eq(dst.d[7], "seven", "save: an int key")
	t.eq(dst.d[Vector2i(1, 2)], [1.5, "q"], "save: a vector key")
	t.check(dst.typed.is_typed() and dst.typed.get_typed_builtin() == TYPE_INT \
		and dst.typed == [1, 2, 3], "save: Array[int] comes back typed")
	t.check(dst.typed_d.is_typed() and dst.typed_d["k"] == 9, "save: Dictionary[String,int] typed")
	t.check(dst.light != null and dst.light.get_script() == DynamicLights.Light \
		and dst.light.alive, "save: an INNER-class object (DynamicLights.Light) is rebuilt")
	t.eq(dst.rng.randi(), want, "save: an RNG resumes exactly where it was")


func _tags_removed(t) -> void:
	var h := Holder.new()
	var shared := {"x": 1}
	h.a = [shared, [shared]]
	h.d = {"s": shared}
	var before := var_to_str([h.a, h.d])
	var s := SaveState.new()
	s.encode(h)
	t.eq(var_to_str([h.a, h.d]), before,
		"save: the identity tags written during the walk are all taken back out")
	t.eq((h.a as Array).size(), 2, "save: ...including each array's tag element")


func _wiring_and_callables(t) -> void:
	var h := Holder.new()
	h.n = 10
	h.hook = func() -> int: return 1           # a lambda: wiring, not state
	h.bound = h.add.bind(5)                  # a bound method: state
	h.other = Holder.new()
	h.weak = weakref(h.other)
	h.a = [h.add.bind(1), func(): pass]
	var dst := Holder.new()
	var live_hook := func() -> int: return 2
	dst.hook = live_hook
	_round(h, dst)
	t.check(dst.hook == live_hook, "save: a lambda keeps the LIVE object's wiring")
	t.eq(dst.bound.call(1), 16, "save: a bound method comes back bound (5 + 1 + n 10)")
	t.check(dst.bound.get_object() == dst, "save: ...on the loaded object")
	t.eq((dst.a[0] as Callable).call(2), 13, "save: a bound method inside an array")
	t.check(not (dst.a[1] as Callable).is_valid(), "save: a lambda inside an array is dropped")
	t.check(dst.weak is WeakRef and dst.weak.get_ref() == dst.other and dst.other != null,
		"save: a WeakRef points at the restored target")


func _id_fixup(t) -> void:
	var h := Holder.new()
	var old_a := 9223372000000001
	var old_b := 9223372000000002
	h.d = {old_a: {"id": old_a, "tower": old_b}, old_b: {"id": old_b}, 5: 5}
	h.a = [old_b, 3]
	h.n = old_a
	var s := SaveState.new()
	s.id_tokens = {old_a: true, old_b: true}
	s.encode(h)
	var s2 := SaveState.new()
	s2.from_bytes(s.to_bytes())
	var dst := Holder.new()
	s2.apply(dst)
	s2.fix_ids({old_a: 11, old_b: 22})
	t.eq(dst.d.keys(), [11, 22, 5], "save: id keys rewritten, order kept")
	t.eq(dst.d[11], {"id": 11, "tower": 22}, "save: id values rewritten")
	t.eq(dst.a, [22, 3], "save: ids inside arrays rewritten, plain ints left")
	t.eq(dst.n, 11, "save: an id property rewritten")


func _reuse_fresh(t) -> void:
	var h := Holder.new()
	h.other = Holder.new()
	h.other.n = 42
	h.other.hook = func(): pass
	var dst := Holder.new()
	var fresh_other := Holder.new()
	var wired := func() -> int: return 7
	fresh_other.hook = wired
	dst.other = fresh_other
	_round(h, dst)
	t.check(dst.other == fresh_other, "save: the object at the same place in the fresh state is REUSED")
	t.eq(dst.other.n, 42, "save: ...its variables replaced")
	t.check(dst.other.hook == wired, "save: ...its wiring kept")


func _statics(t) -> void:
	var keep := [ThingOrder._next_serial, ThingOrder._next_link]
	ThingOrder._next_serial = 777
	ThingOrder._next_link = 888
	var s := SaveState.new()
	s.encode(Holder.new(), {"res://sim/ThingOrder.gd": ["_next_serial", "_next_link"]})
	ThingOrder._next_serial = 1
	ThingOrder._next_link = 1
	var s2 := SaveState.new()
	s2.from_bytes(s.to_bytes())
	s2.apply(Holder.new())
	t.eq([ThingOrder._next_serial, ThingOrder._next_link], [777, 888],
		"save: class statics that are game state (ThingOrder's serials) come back")
	ThingOrder._next_serial = keep[0]
	ThingOrder._next_link = keep[1]


# A real slice of the simulation, saved mid-fight: two tribes of warriors
# brawling on a flat world (tests/guard_staged.gd's rig — People, Combat,
# PersonCommands, GuardOrder over one PopWorld). The saved run and the run
# poured into a fresh rig must agree on every field for the next 40 turns.
func _sim_round_trip(t) -> void:
	var a = GS.Rig.new()
	for i in range(6):
		a.spawn(Person.M_PERSON_WARRIOR, 0, 60 + i, 60)
		a.spawn(Person.M_PERSON_WARRIOR, 1, 60 + i, 63)
		a.spawn(Person.M_PERSON_BRAVE, 1, 58, 58 + i)
	a.run(25)
	var s := SaveState.new()
	# The class statics are part of the game (ThingOrder's link serials name
	# every melee): without SaveGame.STATICS this fails at the first melee link.
	s.encode(a, SaveGame.STATICS)
	var bytes := s.to_bytes()
	a.run(40)
	var b = GS.Rig.new()                     # fresh: same wiring, nobody in it
	var s2 := SaveState.new()
	s2.from_bytes(bytes)
	s2.apply(b)
	b.run(40)
	var da := SaveState.new()
	da.encode(a, SaveGame.STATICS)
	var la_statics := da.dump_lines({}, [".cb.prof"])      # (wall-clock profiler)
	var db := SaveState.new()
	db.encode(b, SaveGame.STATICS)
	var la := la_statics
	var lb := db.dump_lines({}, [".cb.prof"])
	var first := -1
	for i in range(mini(la.size(), lb.size())):
		if la[i] != lb[i]:
			first = i
			break
	var fought := 0
	for u in a.ppl.list:
		if int(u.get("health", 0)) < int(u.get("max_health", 0)) or bool(u.get("dead", false)):
			fought += 1
	t.check(fought > 0, "save rig: the fight actually happened (%d hurt or dead)" % fought)
	t.check(la.size() == lb.size() and first < 0,
		"save rig: saved at turn 25 and run on 40 turns == the unsaved run (first difference: %s)"
		% (la[first] + " | " + lb[first] if first >= 0 else ("sizes %d/%d" % [la.size(), lb.size()])))
	t.check(la.size() > 1000, "save rig: the comparison covers the whole state (%d lines)" % la.size())


# ---- the slots (FUN_004c4040's list) -------------------------------------------

func _slots(t) -> void:
	t.eq([SaveGame.SAVE_ROWS, SaveGame.LOAD_ROWS, SaveGame.QUICK_SLOT, SaveGame.QUICK_SLOT_ALT],
		[8, 9, 9, 10], "slots: Save lists 1..8, Load adds 9; quick slots 9 / 10 (0x4c4040, 0x4ab77d)")
	t.eq([SaveGame.STR_NO_NAME, SaveGame.STR_QUICKSAVE], [284, 1183],
		"slots: [0x973018] / [0x973e24] are lang 284 / 1183")
	var keep := SaveGame.slot_dir
	SaveGame.slot_dir = "user://wp10_test_saves"
	DirAccess.make_dir_recursive_absolute(SaveGame.slot_dir)
	for i in range(1, 11):
		DirAccess.remove_absolute(SaveGame.slot_path(i))
	var h := Holder.new()
	t.eq(SaveGame.write(h, SaveGame.slot_path(2), "Before the volcano"), OK, "slots: write slot 2")
	t.eq(SaveGame.write(h, SaveGame.slot_path(3), ""), OK, "slots: write slot 3 unnamed")
	t.eq(SaveGame.write(h, SaveGame.slot_path(9), "anything"), OK, "slots: write slot 9")
	var lang := {"284": "(No Name)", "1183": "Quicksave"}
	var save_rows := SaveGame.slot_rows(false, lang)
	var load_rows := SaveGame.slot_rows(true, lang)
	t.eq(save_rows.size(), 8, "slots: the Save list has 8 rows")
	t.eq(load_rows.size(), 9, "slots: the Load list has 9")
	t.eq([String(load_rows[1]["name"]), String(load_rows[2]["name"]), String(load_rows[8]["name"]),
		String(load_rows[0]["name"])], ["Before the volcano", "(No Name)", "Quicksave", ""],
		"slots: names, (No Name) for an empty one, slot 9 is Quicksave, a missing file empty")
	t.eq([bool(load_rows[0]["used"]), bool(load_rows[1]["used"])], [false, true], "slots: used flags")
	t.check(SaveGame.read(SaveGame.slot_path(2)) != null, "slots: a written slot reads back")
	t.check(SaveGame.read(SaveGame.slot_path(4)) == null, "slots: a missing slot reads null")
	for i in range(1, 11):
		DirAccess.remove_absolute(SaveGame.slot_path(i))
	SaveGame.slot_dir = keep


func _pause_menu_slots(t) -> void:
	var pm = PauseMenu.new()
	pm._doc = PauseMenu.load_menus()
	if not pm.has_data():
		t.skipped += 1
		print("  SKIP: pause menu slots: no gamedata/menus.json")
		pm.free()
		return
	pm.slot_source = func(for_load: bool) -> Array:
		var out: Array = []
		for i in range(1, (9 if for_load else 8) + 1):
			out.append({"slot": i, "name": "Game %d" % i if i == 2 else "", "used": i == 2})
		return out
	pm._open_menu(PauseMenu.LOAD_MENU)
	var rows: Array = pm._items.filter(func(it): return String(it.get("kind", "")) == "slot_row")
	t.eq(rows.size(), 9, "pause menu: Load Game shows 9 slot rows")
	var load_btn: Array = pm._items.filter(func(it): return String(it.get("callback", "")) == PauseMenu.CB_LOAD)
	t.check(load_btn.size() == 1 and not bool(load_btn[0].get("disabled", false)),
		"pause menu: Load is shown (some row holds a save) and acts on row +0x24 (0x4c4300)")
	pm._activate(pm._items.find(rows[1]))
	t.eq(pm.list_row(), 1, "pause menu: picking row 2 selects it (+0x24 = 1)")
	pm._open_menu(PauseMenu.SAVE_MENU)
	var srows: Array = pm._items.filter(func(it): return String(it.get("kind", "")) == "slot_row")
	t.eq(srows.size(), 8, "pause menu: Save Game shows 8 slot rows")
	var ok_before: Array = pm._items.filter(func(it): return String(it.get("callback", "")) == PauseMenu.CB_OK)
	t.eq(ok_before.size(), 0, "pause menu: OK / Cancel hidden until a row is picked (flags 3)")
	pm._activate(pm._items.find(srows[1]))
	t.check(pm._editing and pm.picked_name == "Game 2",
		"pause menu: picking a used Save row opens its name for typing (0x4c4589)")
	var ok_after: Array = pm._items.filter(func(it): return String(it.get("callback", "")) == PauseMenu.CB_OK)
	t.eq(ok_after.size(), 1, "pause menu: ...and shows OK")
	var got := []
	pm.chosen.connect(func(a): got.append(a))
	for i in range(40):
		var ev := InputEventKey.new()
		ev.pressed = true
		ev.unicode = 65 + (i % 26)
		pm._edit_key(ev)
	t.eq(pm.picked_name.length(), PauseMenu.NAME_MAX, "pause menu: the name stops at 31 characters (0x1f)")
	var bs := InputEventKey.new()
	bs.pressed = true
	bs.keycode = KEY_BACKSPACE
	pm._edit_key(bs)
	t.eq(pm.picked_name.length(), PauseMenu.NAME_MAX - 1, "pause menu: Backspace")
	var en := InputEventKey.new()
	en.pressed = true
	en.keycode = KEY_ENTER
	pm._edit_key(en)
	t.eq(got, ["save_slot"], "pause menu: Enter saves (0x4c44b0)")
	pm.free()


# WP10-08: Main's invented tribe (a shaman, six braves, three huts on a timer)
# is reached only when a level's objects cannot be read. Every shipped level
# parses - so the stand-in serves only synthetic test maps (generated noise),
# and must stay unreachable from a real level.
func _shipped_levels_have_objects(t) -> void:
	var n := 0
	var empty: Array = []
	for f in DirAccess.get_files_at("res://gamedata"):
		if f.begins_with("levl") and f.ends_with(".dat"):
			n += 1
			if LevelObjects.parse("res://gamedata/" + f).is_empty():
				empty.append(f)
	if n == 0:
		t.skipped += 1
		print("  SKIP: no level files in gamedata/")
		return
	t.check(n >= 40 and empty.is_empty(),
		"levels: all %d shipped levels have readable objects (none falls back to the invented tribe): %s" % [n, str(empty)])
	t.check(FileAccess.file_exists("res://gamedata/building_types.json"),
		"levels: building_types.json is there (without it a plan falls back to the 8-second hut)")


# WP10-15: effect id 31 is FLATTEN (spell 15's record lists effect 31;
# 0x509c10 case 31 calls the Flatten create 0x5126a0). The level-object names
# and the spell book's effect ids must agree wherever both name an effect.
func _effect_ids(t) -> void:
	var names := {"erode": "EROSION", "landbridge": "LAND_BRIDGE", "quake": "EARTHQUAKE",
		"flatten": "FLATTEN", "volcano": "VOLCANO", "firestorm": "FIRESTORM"}
	var bad: Array = []
	for k in names:
		var eid := int(Spells.BOOK[k]["effect"])
		if String(LevelObjects.EFFECT_IDS.get(eid, "")) != names[k]:
			bad.append("%s=%d" % [k, eid])
	t.check(bad.is_empty(), "effects: the spell book's effect ids name the same effects as the level objects' (%s)" % str(bad))
	t.eq(String(LevelObjects.EFFECT_IDS.get(31, "")), "FLATTEN", "effects: 31 is FLATTEN (0x509ec7 -> 0x5126a0)")


# WP10-11: SPACE at the level's end (0x4abd86 / 0x4ab498): the caption raises
# the results, the results leave; in the tutorial the caption leaves at once.
func _space_at_level_end(t) -> void:
	t.eq([LevelEnd.space_action(LevelEnd.CAPTION, false), LevelEnd.space_action(LevelEnd.RESULTS, false),
		LevelEnd.space_action(LevelEnd.CAPTION, true), LevelEnd.space_action(LevelEnd.NONE, false)],
		["results", "leave", "leave", ""],
		"level end: SPACE = results / leave; the tutorial skips the results (0x4abd9a -> 0x4abddf)")


# WP10-07: objective types 3, 4, 5, 7, 8 (check_objective 0x4e5030; records 4,
# 5, 6, 8 and 43 of OBJECTIV.DAT carry one of each), each at its boundary.
func _objective_types(t) -> void:
	var c = Campaign.new()
	c.save_path = "user://wp10_test_campaign.cfg"
	var pop_dead := func(_i: int) -> int: return 0
	var pop_alive := func(i: int) -> int: return 0 if i != 2 else 4
	# Type 3, record 4 (p1 5): the local player's kills of tribes 1..n-1.
	var kills := func(i: int) -> int: return [9, 3, 2, 0][i]
	t.check(c.satisfied(4, pop_alive, 3, 0, {"kills": kills}),
		"objective 3: 3 + 2 kills of tribes 1, 2 reach 5 (0x4e511d)")
	t.check(not c.satisfied(4, pop_alive, 2, 0, {"kills": kills}),
		"objective 3: ...a two-player level counts only tribe 1 (3 < 5); tribe 0 never counts")
	# Type 4, record 5: p1 52623 = half-cell (143, 205) = cell (71.5, 102.5),
	# p2 12 capacity, p3 8 cells.
	var cap := func(st: int) -> int: return {1: 5, 4: 3}.get(st, 0)
	var hut := func(x: int, y: int) -> Dictionary: return {"state": 2, "subtype": 1, "gx": x, "gy": y}
	var drum := {"state": 2, "subtype": 4, "gx": 72, "gy": 103}
	var near := [hut.call(71, 102), hut.call(79, 102), drum]
	t.check(c.satisfied(5, pop_alive, 3, 0, {"buildings": near, "capacity": cap}),
		"objective 4: 5 + 5 + 3 = 13 >= 12 within 8 cells, with a Drum Tower (0x4e5187)")
	t.check(not c.satisfied(5, pop_alive, 3, 0, {"buildings": [hut.call(71, 102), hut.call(80, 102), drum], "capacity": cap}),
		"objective 4: a hut 17 half-cells off (2*80 - 143) is out of reach (16)")
	t.check(not c.satisfied(5, pop_alive, 3, 0, {"buildings": [hut.call(71, 102), hut.call(79, 102), hut.call(72, 103)], "capacity": cap}),
		"objective 4: no Drum Tower, no grant (even at 15 capacity)")
	var unbuilt: Dictionary = hut.call(71, 102)
	unbuilt["state"] = 1
	t.check(not c.satisfied(5, pop_alive, 3, 0, {"buildings": [unbuilt, hut.call(79, 102), drum], "capacity": cap}),
		"objective 4: a building not yet OPERATING (state 2) does not count")
	t.check(Campaign.gather_at(2, 3, 4, [{"state": 2, "subtype": 4, "gx": 126, "gy": 0}],
		func(_s): return 3),
		"objective 4: distances wrap the torus (half-cell 252 is 6 from 2)")
	var at := func(gx: int) -> bool:
		return Campaign.gather_at(100 | (100 << 8), 3, 8,
			[{"state": 2, "subtype": 4, "gx": gx, "gy": 50}], func(_s): return 3)
	t.eq([at.call(58), at.call(59)], [true, false],
		"objective 4: exactly 2 * p3 half-cells counts (116 - 100 = 16), one more does not")
	# Type 5, record 6: every enemy dead AND no wild men.
	t.check(c.satisfied(6, pop_dead, 4, 0, {"wild": 0}) and not c.satisfied(6, pop_dead, 4, 0, {"wild": 1})
		and not c.satisfied(6, pop_alive, 4, 0, {"wild": 0}),
		"objective 5: enemies dead and [0x89bc76] == 0 (0x4e52e4)")
	# Type 7, record 8: every enemy dead, never ordered a guard or attack.
	t.check(c.satisfied(8, pop_dead, 4, 0, {"flags": 1}) and not c.satisfied(8, pop_dead, 4, 0, {"flags": 8}),
		"objective 7: record +0x08 bit 3 (guard / attack ordered, 0x433069) refuses it (0x4e53bd)")
	# Type 8, record 43 (p1 4, p2 1): one operating Drum Tower.
	t.check(c.satisfied(43, pop_alive, 3, 0, {"buildings": [drum]})
		and not c.satisfied(43, pop_alive, 3, 0, {"buildings": [hut.call(1, 1)]}),
		"objective 8: >= 1 operating building of subtype 4 (0x4e5433)")


# WP10-06 / WP10-12: the celebration walks a cell's thing list from its head
# (the newest arrival first, mover.md 6.2), and a celebrant inside a building
# is put out of it on his first turn (0x4e0bd8: +0x0e & 0x80 -> FUN_00407490).
func _celebration_order_and_eject(t) -> void:
	var ppl = People.new()
	ppl._world = t._mover_land()
	var cel = Celebration.new(ppl)
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	cel.active = true
	cel.winner = 0
	for q in [a, b]:
		cel.enter(q)
		q["state_sub"] = 3
	a["c_t70"] = 0
	t.check(int(b["link"]) > int(a["link"]), "staging: b arrived in the cell after a")
	t.eq(cel.ring_turn(a), 2, "celebration: two in the ring")
	var slot0: Vector2i = Celebration.ring_slot((int(a["px"]) & 0xfe00) + 0x100,
		(int(a["py"]) & 0xfe00) + 0x100, 0)
	t.eq(b.get("c_dest"), slot0,
		"celebration: the NEWEST arrival in the cell takes the ring's first slot (the cell list's head)")
	# The eject.
	var c: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	c["flags"] = int(c["flags"]) | Celebration.FLAG_IN_BUILDING | Celebration.FLAG_0X10
	var out: Array = []
	cel.eject_indoors = func(q):
		out.append(q)
		q["flags"] = int(q["flags"]) & ~Celebration.FLAG_IN_BUILDING
		ppl.set_state(q, 10)                 # what our tower vacate does
	var d: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 52, 50)
	cel.enter(c)
	cel.enter(d)
	cel.think(c)
	cel.think(d)
	t.check(out.size() == 1 and is_same(out[0], c),
		"celebration: sub-state 0 puts the one INSIDE a building out (0x4e0bd8), and nobody else")
	t.check((int(c["flags"]) & Celebration.FLAG_0X10) == 0, "celebration: ...and clears +0x0c & 0x10 (0x4e0c2c)")
	t.eq(int(c["state"]), Celebration.STATE, "celebration: ...still celebrating (mode 1 leaves +0x2c alone)")


# A destroyed building's smoke column rolls its fire point and life from the
# building's creation order and age — never its id, which is a node instance
# id and differs between the run that saved and the run that loaded (the
# level-2025 round trip diverged on exactly this).
func _smoke_roll_ignores_ids(t) -> void:
	var cols: Array = []
	for id in [1234567, 987654321987]:
		var b = BuildingsS.new()
		var rec := {"id": id, "born": 7, "age": 300,
			"cells": [Vector2i(1, 1), Vector2i(2, 1), Vector2i(1, 2), Vector2i(2, 2)]}
		b._drop_smoke(rec)
		cols.append(b.smoke_columns[0])
	t.eq(cols[0], cols[1], "smoke column: the same building (born, age) rolls the same column whatever its id")


# Building debris in flight is saved and drawn again after a load: its flight
# draws on Main._debris_rng, so a load that dropped the pieces would also drop
# the stream's consumption and the next shatter after the load would roll other
# throws (level 2025's round trip diverged on exactly this, via landing puffs
# and shrapnel sounds). The piece comes back from its provenance (`src`).
class DebrisRoot extends Node:
	var _debris: Array = []


class DebrisHost extends Node:
	var models = null


class StubModels extends RefCounted:
	func has_model(_n: String) -> bool:
		return true

	func world_size(_n: String) -> float:
		return 1.0

	func burst_pieces(_n: String, _s: float, _o: int, _st: int, _m := 0) -> Array:
		var out: Array = []
		for i in 3:
			var m := ArrayMesh.new()
			out.append({"mesh": m, "centre": Vector3.ZERO, "frame": false})
		return out


func _debris_round_trip(t) -> void:
	t.check(SaveGame.NODE_STATE.has("res://render/BuildingDebris.gd"),
		"debris: the piece's variables (flight record, base rotation, provenance) are saved")
	var host_a := DebrisHost.new()
	var root := DebrisRoot.new()
	host_a.add_child(root)
	var rec := {"x": 1234, "y": 5678, "z": 90, "yaw": 11, "pitch": 22, "roll": 33}
	var piece = BuildingDebris.make(ArrayMesh.new(), Basis(Vector3.UP, 0.5), rec)
	piece.src = ["obj111", -1, 4, 0, 0, -1, 2]
	piece.set_meta("turns", 7)
	piece.set_meta("born", 41)
	host_a.add_child(piece)
	root._debris.append(piece)
	var s := SaveState.new()
	s.node_state["res://render/BuildingDebris.gd"] = true
	s.encode(root, {})
	var s2 := SaveState.new()
	s2.from_bytes(s.to_bytes())
	var fresh := DebrisRoot.new()
	s2.apply(fresh)
	t.eq(s2.unresolved_nodes.size(), 1, "debris: the piece comes back as a node to rebuild")
	var host_b := DebrisHost.new()
	host_b.models = StubModels.new()
	var made: Array = []
	SaveGame._rebuild_debris(host_b, s2, made)
	SaveGame._refill_nodes(s2)          # the load's own next step: the saved variables
	t.eq(made.size(), 1, "debris: rebuilt from its provenance")
	if made.size() == 1:
		var q = made[0]
		t.eq(q.rec, rec, "debris: the flight record is the saved one")
		t.eq(q.src, ["obj111", -1, 4, 0, 0, -1, 2], "debris: provenance kept")
		t.eq(int(q.get_meta("turns")), 7, "debris: turn counter kept")
		t.eq(int(q.get_meta("born")), 41, "debris: birth turn kept")
		t.check(q.get_parent() == host_b, "debris: hangs under the host again")
		t.check(q.basis.is_equal_approx(piece.basis), "debris: orientation restored")
	host_a.free()
	host_b.free()
	fresh.free()
