extends RefCounted
#
# Work package WP08 of docs/gap-register.md (Spells B: Armageddon, Angel of
# Death, Volcano, Tornado, Vault, reincarnation). Bodies here; run_tests.gd's
# test_wp08 hands itself in as `t`. Each section names its row and home doc.

const Person = preload("res://sim/Person.gd")
const People = preload("res://sim/People.gd")
const PopWorld = preload("res://sim/World.gd")
const ReincSite = preload("res://sim/ReincarnationSite.gd")


func run(t) -> void:
	print("\n[WP08: spells B]")
	_respawn_rite_enemies(t)
	_prepare_keep_alive(t)
	_prepare_matches_old_schedule(t)
	_respawn_wiring(t)
	_dme_floor_and_eviction(t)
	_pillar_sink_wiring(t)
	_angel_victim_height(t)
	_ghost_deaths(t)
	_volcano_constants(t)


# --- WP08-01: the respawn rite's bit-2 arm (reincarnation-site.md) ------------
func _respawn_rite_enemies(t) -> void:
	var w := PopWorld.new()
	var ppl = People.new()
	# Owner 0's rite at (60, 60). Enemies of every subtype, an ally-less friend,
	# a wild man, a shaman, a locked one, and one already stunned.
	var brave: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 60, 60)
	var warrior: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 2, 61, 60)
	var fw: Dictionary = ppl.spawn(Person.M_PERSON_SUPER_WARRIOR, 3, 60, 61)
	var own: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 61, 61)
	var wild: Dictionary = ppl.spawn(Person.M_PERSON_WILD, Person.OWNER_NONE, 60, 60)
	var shaman: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 1, 60, 60)
	var locked: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 61, 60)
	locked["flags"] = int(locked.get("flags", 0)) | Person.FLAG_LOCKED
	var far: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 64, 60)   # off the disc
	# Keyed by the record's identity, never the record (its hash moves).
	var h0 := {}
	for p in [brave, warrior, fw, own, wild, shaman, locked, far]:
		h0[int(p["thing"])] = int(p["health"])
	var e: Dictionary = ReincSite.prepare_new(60, 60, 0, 0, ReincSite.BIT_HURT_ENEMIES)
	var stuns := 0
	var first_turn := -1
	for k in range(1, 4):
		var evs: Array = ReincSite.prepare_think(e, w, ppl)
		for ev in evs:
			t.check(String(ev["kind"]) == "rite_stun", "a bit-2 rite only stuns")
			stuns += 1
			if first_turn < 0:
				first_turn = k
	# The centre cell's corner is 362 out: reached on the 3rd think (r 480).
	t.eq(first_turn, 3, "the first enemy is reached when the radius passes 362")
	for p in [brave, warrior, fw]:
		t.eq(int(p["state"]), Person.STATE_STUNNED, "%s is knocked down" % Person.type_name(int(p["subtype"])))
		var life: int = int(ppl.type_rec(int(p["subtype"]))["life"])
		t.eq(h0[int(p["thing"])] - int(p["health"]), life >> 1, "%s loses half its type's LIFE" % Person.type_name(int(p["subtype"])))
		t.eq(int(p.get("last_hit_by", -1)), 0, "the kill is credited to the rite's owner")
	t.check(int(locked["state"]) != Person.STATE_STUNNED, "a locked person keeps his state...")
	t.eq(h0[int(locked["thing"])] - int(locked["health"]),
		int(ppl.type_rec(Person.M_PERSON_BRAVE)["life"]) >> 1, "...and is still hurt")
	for p in [own, shaman, far]:
		t.eq(int(p["health"]), h0[int(p["thing"])], "%s owner %d is untouched" % [Person.type_name(int(p["subtype"])), int(p["owner"])])
	t.check(not bool(wild["dead"]), "a bit-2 rite converts nobody")
	t.eq(stuns, 4, "four enemies hit, once each")
	# Already stunned: passed over entirely, damage included (0x50ca5b).
	var hb := int(brave["health"])
	ReincSite.prepare_think(e, w, ppl)
	t.eq(int(brave["health"]), hb, "a stunned enemy is not hurt again")
	# The shield is honoured (last argument 0).
	var shielded: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 60, 60)
	shielded["flags3"] = int(shielded.get("flags3", 0)) | Person.FLAG3_SHIELDED
	var hs := int(shielded["health"])
	ReincSite.prepare_think(e, w, ppl)
	t.eq(int(shielded["state"]), Person.STATE_STUNNED, "a shielded enemy is still knocked down")
	t.eq(int(shielded["health"]), hs, "but Magical Shield refuses the damage")
	# Bit 1 does none of it.
	var e1: Dictionary = ReincSite.prepare_new(30, 30, 0, 0, ReincSite.BIT_CONVERT_WILDS)
	var b2: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 30, 30)
	var hb2 := int(b2["health"])
	for k in range(5):
		ReincSite.prepare_think(e1, w, ppl)
	t.eq(int(b2["health"]), hb2, "the level-start rite (bit 1) never hurts an enemy")


# --- WP08-01/27: the effect lives while scenery stands in its disc ------------
func _prepare_keep_alive(t) -> void:
	var w := PopWorld.new()
	var e: Dictionary = ReincSite.prepare_new(40, 40, 0, 0, ReincSite.BIT_HURT_ENEMIES)
	var n := 0
	while not bool(e["done"]) and n < 100:
		ReincSite.prepare_think(e, w, null)
		n += 1
	t.eq(n, ReincSite.PREPARE_TURNS, "a clear disc: the effect dies on its 21st think")
	# A tree at (41, 42) that burns away on turn 50.
	var e2: Dictionary = ReincSite.prepare_new(40, 40, 0, 0, ReincSite.BIT_HURT_ENEMIES)
	var turn := [0]
	var lit := [0]
	var tree := func(c: Vector2i) -> bool:
		if c == Vector2i(41, 42) and turn[0] < 50:
			lit[0] += 1
			return true
		return false
	n = 0
	while not bool(e2["done"]) and n < 200:
		turn[0] = n
		ReincSite.prepare_think(e2, w, null, tree)
		n += 1
	t.eq(n, 51, "a tree in the disc keeps the effect alive until it is gone")
	t.check(lit[0] > 0, "the scenery arm was asked about the tree's cell")
	# Flattening goes on while it lives: a cell raised later is levelled again.
	var e3: Dictionary = ReincSite.prepare_new(40, 40, 0, 256, ReincSite.BIT_HURT_ENEMIES)
	var always := func(c: Vector2i) -> bool: return c == Vector2i(40, 40)
	for i in range(30):
		ReincSite.prepare_think(e3, w, null, always)
	w.set_alt(41, 41, 900)
	ReincSite.prepare_think(e3, w, null, always)
	t.eq(w.get_alt(41, 41), 900 - 128, "a kept-alive effect still flattens, 128 a turn")
	t.check(not bool(e3["done"]), "...and is still alive at think 31")


# --- the merged think reproduces the old flatten + convert schedule -----------
func _prepare_matches_old_schedule(t) -> void:
	var wa := PopWorld.new()
	var wb := PopWorld.new()
	for y in range(30, 52):
		for x in range(30, 52):
			var a := ((x * 37 + y * 11) % 9) * 64
			wa.set_alt(x, y, a)
			wb.set_alt(x, y, a)
	var e: Dictionary = ReincSite.prepare_new(40, 40, 0, 448, ReincSite.BIT_CONVERT_WILDS)
	for k in range(1, ReincSite.PREPARE_TURNS + 1):
		ReincSite.flatten_turn(wa, 40, 40, ReincSite.flatten_radius_units(k), 448)
		ReincSite.prepare_think(e, wb, null)
	var diff := 0
	for y in range(30, 52):
		for x in range(30, 52):
			if wa.get_alt(x, y) != wb.get_alt(x, y):
				diff += 1
	t.eq(diff, 0, "prepare_think flattens exactly as flatten_turn's schedule")
	t.eq(int(e["r74"]), ReincSite.RING_CAP, "the ring radius caps at 0x800")
	t.eq(int(e["r72"]), ReincSite.FLATTEN_CAP, "the flatten radius at 16 x 0xa0")


# --- WP08-01: Main runs the respawn rite from the soul's site_light event ----
func _respawn_wiring(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("_prep_respawn(int(e[\"owner\"]), int(e[\"gx\"]), int(e[\"gy\"]))"),
		"the soul's site_light creates effect 8 (0x502d44)")
	t.check(src.contains("ReincSite.BIT_HURT_ENEMIES"), "...with bit 2 (FUN_0050c830)")
	t.check(src.contains("construction.stumps.has(c)"),
		"a dormant stump (scenery 0x11, row 0x410000) is seen by the scenery arm")
	t.check(src.contains("bool(prep[\"done\"])"), "order 18 state 2 waits for the effect to die")


# --- WP08-02: the 0x5c floor, the frozen low burn, and eviction ---------------
func _dme_floor_and_eviction(t) -> void:
	var w := PopWorld.new()
	# A flagged cell below the floor is left alone by the decay (0x450c81).
	w.set_burn(10, 10, 0x30)
	w.set_burn(11, 10, 0x60)
	w.scorch_rect(10, 10, 2, 1)
	w.scars[-1]["phase"] = 2
	for i in range(16 * 3):
		w.decay_turn()
	t.eq(w.get_burn(10, 10), 0x30, "a flagged byte below 0x5c is frozen, not handed back")
	t.eq(w.get_burn(11, 10), 0, "0x60 -> 0x5e -> 0x5c: handed back to the terrain at the floor")
	t.eq(w.scars.size(), 0, "...and the slot counts as cool")
	# Slots: first free; full table evicts the greatest age, LAST of equals.
	var w2 := PopWorld.new()
	for i in range(PopWorld.DME_SLOTS):
		w2.set_burn(i, 50, 0xc0)
		w2.scorch_rect(i, 50, 1, 1)
	t.eq(int(w2.scars[0]["slot"]), 0, "the first scar takes slot 0")
	t.eq(int(w2.scars[-1]["slot"]), PopWorld.DME_SLOTS - 1, "the 100th slot 99")
	w2.set_burn(5, 60, 0xc0)
	w2.scorch_rect(5, 60, 1, 1)
	t.eq(w2.scars.size(), PopWorld.DME_SLOTS, "a full table stays at 100")
	t.eq(w2.get_burn(99, 50), 0, "the evicted scar (equal ages: the last slot) is handed back at once")
	t.eq(w2.get_burn(98, 50), 0xc0, "...and only that one")
	t.eq(int(w2.scars[-1]["slot"]), 99, "the new scar takes the evicted slot")
	# An older scar wins over slot order.
	w2.scars[3]["age"] = 0x40
	w2.set_burn(6, 60, 0xc0)
	w2.scorch_rect(6, 60, 1, 1)
	t.eq(w2.get_burn(3, 50), 0, "the oldest scar is the one evicted")
	t.eq(int(w2.scars[-1]["slot"]), 3, "...into its slot")


# --- WP08-05: effect 77 sinks the talon stones (player+0xa0d) ------------------
func _pillar_sink_wiring(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("armageddon.sink_pillar = _pillar_sink"),
		"effect 77's slot goes to the stone sink, not to a soul")
	t.check(src.contains("site_pillars[_reinc_owner(r)][slot] = stone"),
		"MOVE_RS_PILLAR's create fills the owner's slot (0x50c759)")
	t.check(src.contains("const PILLAR_SINK_TURNS := 0x20") and src.contains("const PILLAR_SINK_STEP := 8")
		and src.contains("const SND_PILLAR_SINK := 0xc5"), "the sink's constants (0x4a8019, 0x4a808f, 0x4a7ffc)")
	t.check(src.contains("armageddon.fx77.append({\"owner\": tribe"),
		"the elimination cleanup runs effect 77 too (0x41b942)")
	var Souls = load("res://sim/Souls.gd")
	t.check(not Souls.new().has_method("force_rise"), "no soul is forced to rise by effect 77")
	t.eq(PILLAR_SINK_DEPTH, 256, "32 thinks of 8 units: one stone-height, the rise in reverse")


const PILLAR_SINK_DEPTH := 0x20 * 8


# --- WP08-08: the angel aims at v.z + v[+0x1c] (a tower top's floor height) ----
func _angel_victim_height(t) -> void:
	var Angel = load("res://sim/Angel.gd")
	t.eq(Angel._v_height({"tower_h": 440}), 440, "+0x1c is TowerOccupant's tower_h")
	t.eq(Angel._v_height({}), 0, "...and 0 on open ground")
	var src := FileAccess.get_file_as_string("res://sim/Angel.gd")
	t.check(src.contains("a[\"tgt_alt\"] = _v_height(vd) + vz"), "the carry's steer adds it (0x4dc525)")
	t.check(src.contains("a[\"tgt_alt\"] = _v_height(v) + vz + 0x10 + (0x249 if on_tower else 0x30c)"),
		"the approach adds it (0x4dae4d), 0x249 above a drum-tower man and 0x30c above anyone else")


# --- WP08-18: a ghost's two ways out -----------------------------------------
func _ghost_deaths(t) -> void:
	var Shock = load("res://sim/Shockwave.gd")
	var w := PopWorld.new()
	for y in range(30, 52):
		for x in range(30, 52):
			w.set_alt(x, y, 200)
	var ppl = People.new()
	var ghost: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	ghost["flags2"] = int(ghost["flags2"]) | Person.FLAG2_GHOST
	var real: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 40, 41)
	var sw = Shock.new()
	sw.world = w
	sw.people = ppl
	sw.spawn(40 * 512 + 256, 40 * 512 + 256, 0, true)
	for i in range(4):
		sw.turn()
	t.check(bool(ghost.get("dead", false)), "Blast destroys a ghost outright (0x50b5f0)")
	t.check(not bool(real.get("dead", false)), "...where a real brave only takes the damage")
	var ge := []
	for e in ppl.events:
		if String(e.get("kind", "")) == "death" and is_same(e["person"], ghost):
			ge.append(e)
	t.eq(ge.size(), 1, "one death event for the ghost")
	t.check(ge.size() == 1 and bool(ge[0].get("ghost", false)), "...marked destroyed (no death routine, no soul)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("func _person_died(p: Dictionary, killer: int, destroyed := false)"),
		"Main tells a destroyed ghost from one whose health ran out")
	t.check(src.contains("\t\tif destroyed:\n\t\t\t_retire_unit(p)\n\t\t\treturn"),
		"...and only the destroyed one skips the soul and the mana (FUN_004d5cf0 has no ghost test)")


# --- WP08-03 / WP08-29: the volcano constants reach their consumers ------------
func _volcano_constants(t) -> void:
	var Spells = load("res://sim/Spells.gd")
	var VF = load("res://sim/VolcanoFireball.gd")
	t.eq(Spells.SND_FIREBALL, VF.SND_CREATE, "the fireball's create sound is VolcanoFireball's 0xbc")
	t.eq(VF.SND_CREATE, 0xbc, "...event 0xbc (0x4bc646)")
	var src := FileAccess.get_file_as_string("res://sim/Spells.gd")
	t.check(src.contains("(rand() & VOLCANO_SPLAT_JITTER) * 2"), "the splat radius reads its mask (0x50e506)")
	t.eq(Spells.VOLCANO_SPLAT_JITTER, 0x7f, "...0x7f, so 0..254 units")
