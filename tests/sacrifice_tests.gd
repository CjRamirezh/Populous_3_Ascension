extends RefCounted
#
# SACRIFICE: the Ascension custom spell (sim/SacrificeSpell.gd, OURS). Who is
# gathered, how the blast scales and where it stops, the zero-friendly case,
# the cap, the building damage, that she and the sacrificed die through the
# NORMAL death path (People.damage -> their own thinks -> "death" events), the
# fizzle when she dies first, the three named stages, determinism, the rules
# gate and the registry entry. run_tests.gd's test_sacrifice hands itself in
# as `t`.

const PopWorld = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const SacrificeSpell = preload("res://sim/SacrificeSpell.gd")

const CX := 64
const CY := 64


func run(t) -> void:
	print("\n[sacrifice: gathering, scaling, cap, blast reach, normal death path, stages, determinism]")
	_numbers(t)
	_gathering(t)
	_blast(t)
	_keep_last(t)
	_cap(t)
	_zero(t)
	_buildings(t)
	_death_path(t)
	_invulnerable(t)
	_sounds(t)
	_fizzle(t)
	_stages(t)
	_determinism(t)
	_rules_and_registry(t)


func _setup():
	var ppl = People.new()
	var s = SacrificeSpell.new()
	s.world = PopWorld.new()
	s.people = ppl
	return {"ppl": ppl, "s": s}


# Run the spell to the end of its blast turn; returns the events of that turn.
func _run_to_blast(s) -> Array:
	var last: Array = []
	for _i in range(SacrificeSpell.BLAST_AT):
		last = s.turn()
	return last


func _find(evs: Array, kind: String) -> Variant:
	for e in evs:
		if String(e.get("kind", "")) == kind:
			return e
	return null


func _numbers(t) -> void:
	var S = SacrificeSpell
	t.eq(S.radius_for(0), S.RADIUS_BASE, "numbers: nobody sacrificed gives the base radius")
	t.eq(S.damage_for(0), S.DAMAGE_BASE, "numbers: ...and the base damage")
	t.eq(S.bldg_damage_for(0), S.BLDG_BASE, "numbers: ...and the base building damage")
	var mono := true
	for n in range(1, S.MAX_SACRIFICED + 1):
		if S.radius_for(n) <= S.radius_for(n - 1) or S.damage_for(n) <= S.damage_for(n - 1) \
				or S.bldg_damage_for(n) <= S.bldg_damage_for(n - 1):
			mono = false
	t.check(mono, "numbers: radius and both damages grow with every person sacrificed")
	t.eq(S.radius_for(S.MAX_SACRIFICED + 15), S.radius_for(S.MAX_SACRIFICED),
		"numbers: the radius stops growing at the cap")
	t.eq(S.damage_for(99), S.damage_for(S.MAX_SACRIFICED), "numbers: so does the damage")
	t.eq(S.bldg_damage_for(99), S.bldg_damage_for(S.MAX_SACRIFICED), "numbers: and the building damage")
	t.check(S.damage_for(0) >= 1400, "numbers: even the zero blast kills a full-health brave (1400) at its core")
	t.check(S.radius_for(0) >= 2560 and S.radius_for(S.MAX_SACRIFICED) >= 6000 and S.radius_for(S.MAX_SACRIFICED) <= 6400,
		"numbers: radius 5 cells base, about 12 at the cap")
	t.check(S.bldg_damage_for(0) >= 300, "numbers: the zero blast still destroys a small hut (300 wood) at its core")
	t.check(S.damage_for(10) >= 1800, "numbers: ten sacrificed kill a warrior (1800) at the centre")
	t.check(S.bldg_damage_for(5) >= 300, "numbers: five sacrificed destroy a small hut (300 wood)")
	var R := S.radius_for(10)
	t.eq(S.scaled(1000, 0, R), 1000, "scaled: full damage at the centre")
	t.eq(S.scaled(1000, R * S.FALLOFF_START / 100, R), 1000, "scaled: ...and out to the falloff start")
	t.eq(S.scaled(1000, R, R), 1000 * S.EDGE_PCT / 100, "scaled: EDGE_PCT percent at the rim")
	var falling := true
	var prev := 1 << 30
	for d in range(0, R + 1, 32):
		var v: int = S.scaled(1000, d, R)
		if v > prev:
			falling = false
		prev = v
	t.check(falling, "scaled: never rises with distance")


func _gathering(t) -> void:
	var st: Dictionary = _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var near: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 2, CY)
	var near2: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, CX, CY - 5)
	var edge: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX - 6, CY)
	var far: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 9, CY)
	var enemy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 1, CY + 1)
	var wild: Dictionary = ppl.spawn(Person.M_PERSON_WILD, Person.OWNER_NONE, CX - 1, CY)
	var other_sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX + 3, CY + 3)
	var ghost: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX - 2, CY - 2)
	ghost["flags2"] = int(ghost["flags2"]) | Person.FLAG2_GHOST
	var aboard: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 1, CY - 1)
	aboard["veh"] = 5
	var h: Dictionary = s.cast(0, sh)
	var got: Array = []
	for v in h["victims"]:
		got.append(v["p"])
	var has := func(p) -> bool:
		for g in got:
			if is_same(g, p):
				return true
		return false
	t.check(has.call(near) and has.call(near2), "gather: the tribe's people within the radius are gathered")
	t.check(has.call(edge), "gather: ...out to 6 cells")
	t.check(not has.call(far), "gather: ...not 9 cells away")
	t.check(not has.call(enemy), "gather: an enemy is never gathered")
	t.check(not has.call(wild), "gather: nor a wild man")
	t.check(not has.call(sh) and not has.call(other_sh), "gather: nor a shaman (hers or another)")
	t.check(not has.call(ghost), "gather: nor a ghost copy")
	t.check(not has.call(aboard), "gather: nor someone aboard a vehicle")
	t.eq(got.size(), 3, "gather: exactly the three eligible people")
	t.check(is_same(got[0], near), "gather: nearest first")
	t.check(is_same(got[2], edge), "gather: ...farthest last")
	# A shaman who is not alive casts nothing.
	var dead_sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 20, 20)
	dead_sh["dead"] = true
	var s2 = SacrificeSpell.new()
	s2.people = ppl
	t.check(s2.cast(0, dead_sh).is_empty(), "gather: a dead shaman cannot cast")
	t.check(not s2.is_busy(), "gather: ...and nothing is started")


# The spell never wipes its own tribe: with every follower in reach the
# farthest one is spared.
func _keep_last(t) -> void:
	var st: Dictionary = _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 1, CY)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 2, CY)
	var c: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 5, CY)
	var h: Dictionary = s.cast(0, sh)
	t.eq((h["victims"] as Array).size(), 2, "keep-last: three followers all in reach, two are gathered")
	var got: Array = []
	for v in h["victims"]:
		got.append(v["p"])
	t.check(is_same(got[0], a) and is_same(got[1], b), "keep-last: the farthest is the one spared")
	_run_to_blast(s)
	t.check(int(c["health"]) > 0, "keep-last: the tribe keeps its last follower")


func _blast(t) -> void:
	var st: Dictionary = _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	for i in range(4):
		ppl.spawn(Person.M_PERSON_BRAVE, 0, CX - 2 + i, CY + 1)
	var radius := SacrificeSpell.radius_for(4)
	var cells := radius / 512
	var e_in: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, CX, CY - 1)
	var e_edge: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 2, CX + cells - 1, CY)
	var e_out: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, CX + cells + 3, CY)
	var friend_out: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 8, CY)
	var wild: Dictionary = ppl.spawn(Person.M_PERSON_WILD, Person.OWNER_NONE, CX, CY + 1)
	var h0 := int(e_in["health"])
	var wild0 := int(wild["health"])
	var friend0 := int(friend_out["health"])
	s.cast(0, sh)
	var evs := _run_to_blast(s)
	var b = _find(evs, "sacrifice_blast")
	t.check(b != null, "blast: it goes off on turn BLAST_AT")
	if b == null:
		return
	t.eq(int(b["n"]), 4, "blast: four sacrificed")
	t.eq(int(b["radius"]), radius, "blast: the radius for four")
	var dmg := h0 - int(e_in["health"])
	t.eq(dmg, SacrificeSpell.scaled(SacrificeSpell.damage_for(4), SacrificeSpell.dist(0, 512), radius),
		"blast: an enemy near the centre takes the scaled damage for four")
	t.check(int(e_in["health"]) < h0, "blast: an enemy in the area is hurt")
	t.check(int(e_edge["health"]) < int(e_edge["max_health"]) and int(e_edge["health"]) > int(e_in["health"]),
		"blast: ...less at the rim than at the centre")
	t.eq(int(e_out["health"]), int(e_out["max_health"]), "blast: an enemy outside the radius is untouched")
	t.eq(int(friend_out["health"]), friend0, "blast: a friend outside the gather is never hurt")
	t.eq(int(wild["health"]), wild0, "blast: a wild man is not hurt")
	t.eq(int(e_in.get("last_hit_by", -9)), 0, "blast: the damage is credited to the caster's tribe")


func _cap(t) -> void:
	var st: Dictionary = _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	for i in range(30):
		ppl.spawn(Person.M_PERSON_BRAVE, 0, CX - 4 + i % 9, CY - 3 + i / 9)
	var h: Dictionary = s.cast(0, sh)
	t.eq((h["victims"] as Array).size(), SacrificeSpell.MAX_SACRIFICED, "cap: 30 people near her, 20 gathered")
	var evs := _run_to_blast(s)
	var b = _find(evs, "sacrifice_blast")
	t.check(b != null and int(b["n"]) == SacrificeSpell.MAX_SACRIFICED, "cap: the blast counts twenty")
	t.check(b != null and int(b["radius"]) == SacrificeSpell.radius_for(SacrificeSpell.MAX_SACRIFICED),
		"cap: ...at the capped radius")
	# The ten left over are untouched by the sacrifice.
	var alive := 0
	for p in ppl.list:
		if int(p["subtype"]) == Person.M_PERSON_BRAVE and int(p["health"]) > 0:
			alive += 1
	t.eq(alive, 10, "cap: the ten not gathered keep their health")


func _zero(t) -> void:
	var st: Dictionary = _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var enemy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 1, CY)
	var enemy2: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, CX + 4, CY)
	var hp := int(enemy["health"])
	var h: Dictionary = s.cast(0, sh)
	t.eq((h["victims"] as Array).size(), 0, "zero: nobody to gather")
	var evs := _run_to_blast(s)
	var b = _find(evs, "sacrifice_blast")
	t.check(b != null, "zero: it still goes off")
	if b != null:
		t.eq(int(b["n"]), 0, "zero: n is 0")
		t.eq(int(b["radius"]), SacrificeSpell.RADIUS_BASE, "zero: the modest radius")
	t.eq(hp - int(enemy["health"]), SacrificeSpell.DAMAGE_BASE, "zero: DAMAGE_BASE at the core")
	t.check(int(enemy["health"]) < 1, "zero: ...which kills a brave at the core")
	t.check(int(enemy2["health"]) > 0 and int(enemy2["health"]) < int(enemy2["max_health"]),
		"zero: ...while a warrior near the rim of its 5 cells is hurt but lives")
	t.check(int(sh["health"]) < 1, "zero: she is still spent")


func _buildings(t) -> void:
	var Buildings = load("res://sim/Buildings.gd")
	var GameConstants = load("res://sim/GameConstants.gd")
	var c = GameConstants.new()
	if not c.load_file():
		t.skipped += 1
		return
	var st: Dictionary = _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var b = Buildings.new(c)
	b.register(1, "obj145", CX + 2, CY, 0, 1, 1)          # an enemy small hut, 2 cells out
	b.enter(1, 0)
	b.register(2, "obj145", CX - 1, CY + 1, 0, 1, 0)      # her own hut, right beside her
	b.enter(2, 0)
	b.register(3, "obj145", CX + 30, CY, 0, 1, 1)         # an enemy hut far away
	b.enter(3, 0)
	s.buildings = b
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 30, CY)
	for i in range(8):
		ppl.spawn(Person.M_PERSON_BRAVE, 0, CX - 3 + i % 4, CY - 2 + i / 4)
	var hp1 := int(b.get_building(1).get("hp", b.max_hp(b.get_building(1))))
	s.cast(0, sh)
	var ev = _find(_run_to_blast(s), "sacrifice_blast")
	t.check(ev != null and (ev["building_hits"] as Array).size() == 1, "buildings: exactly the one enemy hut in the radius is hit")
	t.check(int(b.get_building(1).get("dmg", 0)) > 0, "buildings: the damage goes into the engine's ACCUMULATOR (+0x9e), as a Blast's does")
	t.eq(int(b.get_building(2).get("dmg", 0)), 0, "buildings: her own hut is spared")
	t.eq(int(b.get_building(3).get("dmg", 0)), 0, "buildings: a far enemy hut is spared")
	# the normal turn path then takes the wood a load at a time and destroys it
	var w = PopWorld.new()
	var hit_events := 0
	for _i in range(120):
		for e in b.turn(w):
			if String(e.get("kind", "")) == "building_hit":
				hit_events += 1
	t.check(hit_events > 0, "buildings: Buildings.turn raises the normal building_hit events")
	t.check(b.get_building(1) == null or int(b.get_building(1)["state"]) == Buildings.STATE_GONE
		or int(b.get_building(1).get("hp", hp1)) < hp1, "buildings: the hut loses its wood by the normal rules")
	var src := FileAccess.get_file_as_string("res://sim/SacrificeSpell.gd")
	t.check(not src.contains("damage_building("), "buildings: the spell never calls the direct damage routine")
	t.check(src.contains("blast_hit(") and src.contains("mark_bend("), "buildings: it uses the Blast's own accumulator and bend mark")
	_tower(t, c)


# The user's bug: a guard tower's roof was blown off (a part-built stage) with
# the warrior still standing on it. Through the normal path the tower is
# damaged or destroyed by the usual rules and its occupant is EJECTED on the
# stage change, never left housed in a tower drawn as a part-built stage.
func _tower(t, c) -> void:
	var Buildings = load("res://sim/Buildings.gd")
	var st: Dictionary = _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var b = Buildings.new(c)
	b.register(7, "obj118", CX + 3, CY, 0, 4, 1)           # an enemy guard tower
	b.set_capacity(7, 1)
	var guard: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, CX + 3, CY)
	t.check(b.enter(7, 1, guard), "tower: the enemy warrior is housed on top of it")
	t.eq(int(b.get_building(7)["occupants"]), 1, "tower: one occupant")
	s.buildings = b
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 30, CY)
	for i in range(4):
		ppl.spawn(Person.M_PERSON_BRAVE, 0, CX - 2 + i, CY + 1)
	s.cast(0, sh)
	_run_to_blast(s)
	var w = PopWorld.new()
	var ejected := false
	var never_part_built_housed := true
	var stage_seen := 4
	for _i in range(200):
		for e in b.turn(w):
			if String(e.get("kind", "")) == "eject":
				ejected = true
		var tb = b.get_building(7)
		if tb != null and int(tb["state"]) != Buildings.STATE_GONE:
			stage_seen = mini(stage_seen, int(tb.get("stage", 4)))
			if int(tb["occupants"]) > 0 and int(tb.get("stage", 4)) < 4:
				never_part_built_housed = false
	var tb = b.get_building(7)
	var gone: bool = tb == null or int(tb["state"]) == Buildings.STATE_GONE or (int(tb["flags"]) & Buildings.FLAG_DESTROYED) != 0
	t.check(gone or stage_seen < 4, "tower: the blast damages or destroys it by the normal rules")
	t.check(never_part_built_housed, "tower: never housing an occupant in a part-built stage")
	t.check(ejected, "tower: its occupant was EJECTED when it took damage")
	t.check(gone or int(tb["occupants"]) == 0, "tower: and nobody is left in it")


# She and the gathered people die through the NORMAL path: damage, their own
# think enters the death state, `_die` emits a "death" event (shaman flagged).
func _death_path(t) -> void:
	var st: Dictionary = _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 1, CY)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, CX - 1, CY)
	ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 30, CY)                  # the tribe's last follower, out of reach
	sh["flags3"] = int(sh["flags3"]) | Person.FLAG3_SHIELDED          # a shield does not save her
	s.cast(0, sh)
	var turns := 0
	var deaths: Array = []
	for i in range(SacrificeSpell.BLAST_AT):
		s.turn()
		turns += 1
		if i < SacrificeSpell.BLAST_AT - 1:
			t.check(int(sh["health"]) > 0 and int(a["health"]) > 0, "death: nobody dies before the blast turn")
	t.check(int(sh["health"]) < 1 and int(a["health"]) < 1 and int(b["health"]) < 1,
		"death: on the blast turn all three are dealt their health in damage")
	t.eq(int(sh.get("last_hit_by", Person.OWNER_NONE)), Person.OWNER_NONE,
		"death: no killer is credited (no tribe is paid for the sacrifice)")
	for _i in range(400):
		for e in ppl.turn():
			if String(e.get("kind", "")) == "death":
				deaths.append(e)
		if deaths.size() >= 3:
			break
	t.eq(deaths.size(), 3, "death: all three go through the normal death event")
	var shaman_events := 0
	for e in deaths:
		if bool(e.get("shaman", false)):
			shaman_events += 1
			t.check(is_same(e["person"], sh), "death: the shaman's event is hers")
	t.eq(shaman_events, 1, "death: exactly one shaman death (Main._person_died then starts her reincarnation)")
	t.check(bool(sh.get("dead", false)), "death: she is off the roster")
	# No refund: nothing in the spell's events touches mana.
	var src := FileAccess.get_file_as_string("res://sim/SacrificeSpell.gd")
	t.check(not src.contains("mana_econ") and not src.contains(".mana"),
		"death: the spell never touches mana (no refund)")
	# Main sends her through the same path: the cast reaches no death routine of its own.
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("_person_died(e[\"person\"] as Dictionary, int(e[\"killer\"])"),
		"death: Main's one death handler is still the road for a person event")


# From the cast to the blast she cannot be hurt, killed, drowned or burned by
# anything (the guard is central: People.damage, _die_bit, drowns), and the
# blast then kills her by the normal path and releases the guard.
func _invulnerable(t) -> void:
	var st: Dictionary = _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var control: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 1, CX + 20, CY)
	ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 1, CY)
	ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 25, CY + 5)
	var hp := int(sh["health"])
	var control_hp := int(control["health"])
	t.check(ppl.damage(control, 500, 1) > 0, "invulnerable: control (unguarded) takes damage")
	t.eq(int(control["health"]), control_hp - 500, "invulnerable: ...and loses the health")
	s.cast(0, sh)
	t.check(bool(sh.get("sac_guard", false)), "invulnerable: the cast guards her")
	t.eq(ppl.damage(sh, 5000, 1), 0, "invulnerable: an ordinary hit does nothing")
	t.eq(ppl.damage(sh, 5000, 1, true), 0, "invulnerable: ...nor a shield-ignoring one (melee, falls)")
	t.eq(ppl.damage(sh, 5000, Person.OWNER_NONE, true), 0, "invulnerable: ...nor an unattributed one")
	t.eq(int(sh["health"]), hp, "invulnerable: her health has not moved")
	# the fire / area kill bit is eaten
	sh["flags"] = int(sh["flags"]) | Person.FLAG_DIE
	for _i in range(3):
		s.turn()
		ppl.turn()
	t.check(int(sh["state"]) != Person.STATE_AREA_DEATH and int(sh["health"]) > 0,
		"invulnerable: the area-death kill bit does not take her")
	# the sea: she is never sunk
	t.check(ppl.drowns(control, s.world), "invulnerable: (control: the test sea does drown someone)")
	t.check(not ppl.drowns(sh, s.world), "invulnerable: she cannot drown")
	# the ordinary Magical Shield bit is up too, for every path that respects one
	t.check((int(sh["flags3"]) & Person.FLAG3_SHIELDED) != 0, "invulnerable: the shield bit is up (shockwave, tornado, lightning)")
	# turns run to the blast; the guard holds until then
	for _i in range(SacrificeSpell.BLAST_AT - 4):
		s.turn()
	t.check(int(sh["health"]) > 0 and bool(sh.get("sac_guard", false)), "invulnerable: still guarded the turn before the blast")
	var evs: Array = s.turn()
	t.check(_find(evs, "sacrifice_blast") != null, "invulnerable: the blast goes off")
	t.check(not sh.has("sac_guard") and int(sh["health"]) < 1, "invulnerable: the guard lifts and she is dealt her health")
	t.check((int(sh["flags3"]) & Person.FLAG3_SHIELDED) == 0, "invulnerable: the borrowed shield bit is gone")
	var died := false
	for _i in range(400):
		for e in ppl.turn():
			if String(e.get("kind", "")) == "death" and bool(e.get("shaman", false)) and is_same(e["person"], sh):
				died = true
		if died:
			break
	t.check(died, "invulnerable: the blast still kills her through the normal death event (Main._person_died starts the reincarnation)")
	# a shield she already had comes back out of it as it went in
	var sh2: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 2, 30, 30)
	sh2["flags3"] = int(sh2["flags3"]) | Person.FLAG3_SHIELDED
	var s2 = SacrificeSpell.new()
	s2.people = ppl
	s2.world = s.world
	s2.cast(2, sh2)
	SacrificeSpell.release(sh2)
	t.check((int(sh2["flags3"]) & Person.FLAG3_SHIELDED) != 0 and not sh2.has("sac_guard"),
		"invulnerable: a real shield she held before survives the release")
	# the level ending (force-lose) still strikes through the guard
	var sh3: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 3, 40, 40)
	var s3 = SacrificeSpell.new()
	s3.people = ppl
	s3.world = s.world
	s3.cast(3, sh3)
	ppl.kill_all_of(3)
	t.check(int(sh3["health"]) < 1, "invulnerable: a force-lose (level end) is the one thing that gets through")
	var fizzled = false
	for e in s3.turn():
		fizzled = fizzled or String(e.get("kind", "")) == "sacrifice_abort"
	t.check(fizzled and not sh3.has("sac_guard"), "invulnerable: ...and the spell fizzles, guard released (the safety net)")
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("sacrifice.release_all()"), "invulnerable: Main drops every guard on a level reset")


# Its own sounds: all four load at runtime from the WAVs, with the lengths the
# README gives, and Main plays them where the design says.
func _sounds(t) -> void:
	var Sfx = load("res://audio/CustomSfx.gd")
	var want := {"charge": [4.0, 5.0], "blast": [7.5, 9.0], "boom": [12.0, 14.0], "tail": [15.0, 16.5]}
	for k in want:
		var path := "res://ascension/sounds/sacrifice/%s.wav" % k
		var secs: float = Sfx.seconds_of(path)
		t.check(secs >= float(want[k][0]) and secs <= float(want[k][1]),
			"sounds: %s.wav loads at runtime and is %.1f s long" % [k, secs])
		var st: AudioStreamWAV = Sfx.load_wav(path)
		var peak := 0
		if st != null:
			# `st.data` is a getter that COPIES the whole PackedByteArray: read it ONCE,
			# not per sample (600k copies of a multi-MB wav ran this test for hours).
			var pcm: PackedByteArray = st.data
			for i in range(0, mini(pcm.size() - 1, 2000000), 2):
				peak = maxi(peak, absi(pcm.decode_s16(i)))
		t.check(peak > 3000, "sounds: %s.wav is not silent (peak %d)" % [k, peak])
	t.check(Sfx.load_wav("res://ascension/sounds/sacrifice/nothing.wav") == null, "sounds: a missing file is a refusal, not a crash")
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("_sac_sound(\"charge\"") and main_src.contains("for snd in [\"blast\", \"boom\", \"tail\"]"),
		"sounds: charge at the cast; blast, boom and tail at the blast")
	t.check(main_src.contains("_sfx_attenuate(fx, fy)") and main_src.contains("\"boom\": [\"res://ascension/sounds/sacrifice/boom.wav\", 0.70]")
		and main_src.contains("\"blast\": [\"res://ascension/sounds/sacrifice/blast.wav\", 1.00]"),
		"sounds: placed by the engine's distance law, the boom lower than the blast")
	var cs := FileAccess.get_file_as_string("res://audio/CustomSfx.gd")
	t.check(cs.contains("AudioOptions.SFX_BUS"), "sounds: through the SFX bus, so the Options volume and Sound on/off apply")


func _fizzle(t) -> void:
	var st: Dictionary = _setup()
	var ppl = st["ppl"]
	var s = st["s"]
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 1, CY)
	var enemy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 2, CY)
	s.cast(0, sh)
	for _i in range(5):
		s.turn()
	SacrificeSpell.release(sh)            # (she cannot be hurt now: lift the guard for the safety-net path)
	sh["health"] = 0                      # the level ended / she was removed
	var evs: Array = s.turn()
	t.check(_find(evs, "sacrifice_abort") != null, "fizzle: her death mid-charge aborts the spell")
	t.check(not s.is_busy(), "fizzle: nothing is left running")
	t.check(int(a["health"]) > 0 and int(enemy["health"]) == int(enemy["max_health"]),
		"fizzle: nobody is sacrificed and nobody is blasted")
	# An enemy blast is not triggered after the abort either.
	var later: Array = []
	for _i in range(30):
		later.append_array(s.turn())
	t.check(_find(later, "sacrifice_blast") == null, "fizzle: and it never explodes later")


func _stages(t) -> void:
	var S = SacrificeSpell
	t.eq(S.stage_at(0), S.STAGE_CHARGE, "stages: turn 0 is the charge")
	t.eq(S.stage_at(S.FLOAT_FROM - 1), S.STAGE_CHARGE, "stages: ...until FLOAT_FROM")
	t.eq(S.stage_at(S.FLOAT_FROM), S.STAGE_FLOAT, "stages: then the float")
	t.eq(S.stage_at(S.CAST_FROM - 1), S.STAGE_FLOAT, "stages: ...until CAST_FROM")
	t.eq(S.stage_at(S.CAST_FROM), S.STAGE_CAST, "stages: then the cast beat")
	t.eq(S.stage_at(S.BLAST_AT - 1), S.STAGE_CAST, "stages: ...up to the blast turn")
	t.check(S.BLAST_AT == S.STAGGER_TURNS + S.FLOW_TURNS, "stages: the last stream lands as the blast goes off")
	var Vfx = load("res://render/SacrificeVfx.gd")
	t.eq(Vfx.lift_at(0.0, 0.0), 0.0, "lift: none at the cast")
	t.eq(Vfx.lift_at(float(S.FLOAT_FROM), 0.0), 0.0, "lift: none until the float stage begins")
	t.check(Vfx.lift_at(float(S.FLOAT_FROM + 2), 0.0) > 0.0, "lift: she rises in the float stage")
	t.check(absf(Vfx.lift_at(float(S.CAST_FROM), 0.0) - Vfx.LIFT_HEIGHT) < 0.001, "lift: at full height by the cast beat")
	var rising := true
	var prev := -1.0
	for k in range(S.FLOAT_FROM * 10, S.CAST_FROM * 10 + 1):
		var v: float = Vfx.lift_at(float(k) / 10.0, 0.0)
		if v < prev:
			rising = false
		prev = v
	t.check(rising, "lift: eased, never falling through the float stage")
	# Main maps every stage to a bank the shaman's clip tables know.
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("const SAC_STAGE_BANKS") and main_src.contains("\"charge\": {\"model\": 201")
		and main_src.contains("\"float\": {\"model\": 201") and main_src.contains("\"cast\": {\"model\": 205")
		and main_src.contains("\"sprite\": 93") and main_src.contains("\"sprite\": 65"),
		"stages: Main.SAC_STAGE_BANKS: model banks 201 (charge, float holds) / 205 (cast), sprite fallbacks 93 / 65")
	t.check(main_src.contains("sh[\"model_bank\"]") and main_src.contains("sh[\"model_phase\"]"),
		"stages: the model bank and phase go on her record, the sprite node keeps the fallback bank")
	var um := FileAccess.get_file_as_string("res://render/UnitModels.gd")
	t.check(um.contains("u.get(\"model_bank\", s.bank)") and um.contains("u.has(\"model_phase\")"),
		"stages: UnitModels reads model_bank and model_phase")
	# the clip phases: charge once, float holds, the cast thrust lands on the blast
	t.eq(S.clip_phase(0.0), 0.0, "clip: the charge clip starts at 0")
	t.eq(S.clip_phase(float(S.FLOAT_FROM)), 1.0, "clip: ...is at its last pose when the float begins")
	t.eq(S.clip_phase(float(S.FLOAT_FROM + 3)), 1.0, "clip: ...and the float HOLDS it")
	t.eq(S.clip_phase(float(S.CAST_FROM - 1)), 1.0, "clip: ...to the last float turn")
	t.eq(S.clip_phase(float(S.CAST_FROM)), 0.0, "clip: the cast clip starts with the cast stage")
	t.check(absf(S.clip_phase(float(S.BLAST_AT)) - S.CAST_THRUST) < 0.0001, "clip: the blast lands on the thrust (45% in)")
	t.check(S.clip_phase(float(S.BLAST_AT + 5)) <= S.CAST_THRUST, "clip: nothing runs on past the thrust")
	var ph_ok := true
	var pp := -1.0
	for k in range(S.CAST_FROM * 10, S.BLAST_AT * 10 + 1):
		var v: float = S.clip_phase(float(k) / 10.0)
		if v < pp:
			ph_ok = false
		pp = v
	t.check(ph_ok, "clip: the cast phase rises monotonically to the blast")
	var tbl = JSON.parse_string(FileAccess.get_file_as_string("res://ascension_data/units/shaman_blue_clips.json"))
	if tbl is Dictionary:
		var banks: Dictionary = tbl["banks"]
		t.check(banks.has("93") and banks.has("65"), "stages: both banks have a clip in the shaman's model table")
		t.check(banks.has("201") and String(banks["201"].get("clip", "")) == "sac_charge"
			and banks.has("205") and String(banks["205"].get("clip", "")) == "sac_cast",
			"stages: the blue table maps 201 to sac_charge and 205 to sac_cast")


func _determinism(t) -> void:
	var outs: Array = []
	for _r in range(2):
		var st: Dictionary = _setup()
		var ppl = st["ppl"]
		var s = st["s"]
		var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, CX, CY)
		ppl.spawn(Person.M_PERSON_BRAVE, 0, CX + 30, CY)
		for i in range(9):
			ppl.spawn(Person.M_PERSON_BRAVE, 0, CX - 3 + i % 4, CY - 2 + i / 4)
		for i in range(5):
			ppl.spawn(Person.M_PERSON_BRAVE, 1, CX + 1 + i, CY + 1)
		var h: Dictionary = s.cast(0, sh)
		var order: Array = []
		for v in h["victims"]:
			order.append([int(v["p"]["gx"]), int(v["p"]["gy"]), int(v["start"])])
		var b = _find(_run_to_blast(s), "sacrifice_blast")
		var hp: Array = []
		for p in ppl.list:
			hp.append(int(p["health"]))
		outs.append([order, int(b["n"]), int(b["radius"]), hp])
	t.eq(outs[0], outs[1], "determinism: two casts from the same state gather, blast and hurt identically")


func _rules_and_registry(t) -> void:
	t.check(SacrificeSpell.allowed("ascension") and not SacrificeSpell.allowed("faithful"),
		"rules: Ascension only")
	var CS = load("res://sim/CustomSpells.gd")
	CS.clear()
	CS.load_modules()
	var e = CS.get_entry("sacrifice")
	t.check(e != null, "registry: Sacrifice is on the second page")
	if e != null:
		var m = CS.get_entry("meteor")
		t.check(int(e["cost"]) >= int(m["cost"]), "registry: dearer than the Meteor")
		t.eq(int(e["cap"]), 1, "registry: one held at a time")
		t.eq(int(e["charges"]), 0, "registry: none at level start")
		t.check(int(e["recharge_turns"]) >= int(m["recharge_turns"]), "registry: recharges no faster than the Meteor")
		t.check(FileAccess.file_exists(String(e["icon"])), "registry: its icon exists")
		var cur: Texture2D = CS.cursor_texture("sacrifice")
		t.check(cur != null and cur.get_width() == 22, "registry: and its own cursor glyph")
		var slots: Dictionary = CS.slot_order()
		var taken := {}
		var unique := true
		for id in slots:
			if taken.has(slots[id]):
				unique = false
			taken[slots[id]] = true
		t.check(unique and slots.has("sacrifice"), "registry: it has its own page cell")
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("if not SacrificeSpell.allowed(rules()):"), "rules: Main's cast refuses outside Ascension rules")
	CS.clear()
