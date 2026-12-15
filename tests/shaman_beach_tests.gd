extends RefCounted
#
# A SHAMAN BLASTED ONTO THE BEACH (play test: "I blasted the enemy shaman to
# near the water; she's standing there and not coming back or doing
# anything"). Reproduced headless on level 2002 (`--blast 24,67,80
# --shaman-watch 3,1`): she slides to rest on (24,63), a sea-level cell whose
# four corners all have land within a cell — terrain class 0, walkable for the
# engine (World.is_walkable). AINav labelled land by `alt > 0`, so her cell had
# no label, every `reachable` from it failed, and the computer player's
# spell-defence machine (FUN_00460420's tower and spot searches) never found
# anywhere to send her.
#
#  1. AINav fills over the walkable set (`walkable_map` == `is_walkable`, cell
#     for cell, on shipped levels), so a beach cell joins its island.
#  2. The shaman's pass through IDLE (FUN_004d6f90, idle_movement.md §1.1):
#     she stays where she is only if she can stand there; otherwise she walks
#     to the first standable cell round her.

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const AINav = preload("res://sim/AINav.gd")
const Idle = preload("res://sim/Idle.gd")


func run(t) -> void:
	print("\n[shaman on the beach: AINav's walkable fill, the shaman's IDLE pass]")
	_walkable_map(t)
	_beach(t)
	_level_2002(t)
	_shaman_idle(t)


func _walkable_map(t) -> void:
	var bad := 0
	var cells := 0
	for lv in ["2002", "2005", "2014", "2025"]:
		var w = PopWorld.new()
		if not w.load_level("res://gamedata/levl%s.dat" % lv):
			t.skip("level %s absent" % lv)
			continue
		var m: PackedByteArray = AINav.walkable_map(w)
		for y in range(PopWorld.SIZE):
			for x in range(PopWorld.SIZE):
				cells += 1
				if (m[y * PopWorld.SIZE + x] != 0) != w.is_walkable(x, y):
					bad += 1
	t.eq(bad, 0, "walkable_map agrees with World.is_walkable on every cell (%d cells)" % cells)


# A square island of alt 200 in a sea of 0: the ring just outside it is the
# beach (sea level, class 0); two cells out is open water.
func _island() -> PopWorld:
	var w = PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 0
	for y in range(40, 46):
		for x in range(40, 46):
			w.set_alt(x, y, 200)
	return w


func _beach(t) -> void:
	var w := _island()
	t.check(w.get_alt(39, 42) == 0 and w.is_walkable(39, 42),
		"control: (39,42) is a sea-level BEACH cell the engine walks (class 0)")
	t.check(not w.is_walkable(37, 42), "control: (37,42) is not walkable")
	var nav = AINav.new()
	t.check(nav.reachable(w, 39, 42, 42, 42), "a beach cell reaches its island's interior")
	t.check(nav.reachable(w, 42, 42, 39, 42), "...and the other way round")
	t.check(not nav.reachable(w, 37, 42, 42, 42), "open water reaches nothing")
	t.eq(nav.component_count(w), 1, "one landmass, beach included")


# The level the report was reproduced on: her resting cell and the tower's door.
func _level_2002(t) -> void:
	var w = PopWorld.new()
	if not w.load_level("res://gamedata/levl2002.dat"):
		t.skip("level 2002 absent")
		return
	w.recenter_on_land()
	var here := Vector2i(24, 63)
	t.check(w.get_alt(here.x, here.y) <= PopWorld.SEA_LEVEL and w.is_walkable(here.x, here.y),
		"level 2002: (24,63), where the Blast left her, is a sea-level beach cell she may stand on")
	var nav = AINav.new()
	t.check(nav.reachable(w, here.x, here.y, 24, 66),
		"...and it reaches the islet's middle (24,66), where the spell defence sends her")


func _shaman_idle(t) -> void:
	var ppl = People.new()
	var w := _island()
	var idle = Idle.new()
	idle.people = ppl
	idle.world = w
	# On a coast-shaped cell (not class 0): she walks to the first standable cell.
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 1, 38, 42)
	sh["node"] = RefCounted.new()
	t.check(not w.is_walkable(38, 42), "control: (38,42) cannot be stood on")
	var walks: Array = []
	for _i in range(3):
		for e in idle.turn():
			if String(e["kind"]) == "walk" and is_same(e["person"], sh):
				walks.append(Vector2i(int(e["gx"]), int(e["gy"])))
	t.eq(walks.size(), 1, "shaman off standable ground: ONE walk per pass through IDLE")
	if walks.size() == 1:
		t.check(w.is_walkable(walks[0].x, walks[0].y),
			"...to a cell she can stand on %s (rings out from her cell)" % str(walks[0]))
	# Standing where she can: no walk (the type flag 4 arm).
	var sh2: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 2, 42, 42)
	sh2["node"] = RefCounted.new()
	var w2 := 0
	for _i in range(3):
		for e in idle.turn():
			if String(e["kind"]) == "walk" and is_same(e["person"], sh2):
				w2 += 1
	t.eq(w2, 0, "a shaman on standable ground stands where she is (0x4d6fd0)")
	# Her stand (state 19 sub 8): its first turn puts a carried load down
	# (0x4d7b59..0x4d7b93); the entry turn itself does not.
	var drops: Array = []
	idle.drop_wood = func(q: Dictionary) -> void:
		drops.append(int(q.get("carrying", 0)))
		q["carrying"] = 0
	var sh3: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 3, 44, 42)
	sh3["node"] = RefCounted.new()
	sh3["carrying"] = 250
	idle._shaman_idle(sh3)
	t.eq(drops, [], "shaman stand: the entry turn (0x4d73c7) drops nothing yet")
	idle._shaman_idle(sh3)
	t.eq(drops, [250], "shaman stand: its first turn (0x4d7b01) puts the load down")
	idle._shaman_idle(sh3)
	t.eq(drops, [250], "...once")
	# P5 (rng_parity.md 3.2): standing on the spot is 10 -> 17 -> 19, two
	# state-enter rolls; the end of a restand walk is 17 -> 19, one.
	var draws := [0]
	idle.rand = func() -> int:
		draws[0] += 1
		return 7
	for case in [[false, 2], [true, 1]]:
		var sh4: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 3, 44, 42)
		sh4["node"] = RefCounted.new()
		if bool(case[0]):
			sh4["s17_arrived"] = true
		draws[0] = 0
		idle._shaman_idle(sh4)
		t.eq(draws[0], int(case[1]), "shaman stand: %d state-enter roll(s) %s" % [int(case[1]),
			"after a restand walk (17 -> 19)" if case[0] else "on the spot (10 -> 17 -> 19)"])
		ppl.list.erase(sh4)
	idle.rand = Callable()
