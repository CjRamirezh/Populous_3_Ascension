extends RefCounted
#
# BLIZZARD (sim/BlizzardSpell.gd, sim/Frost.gd) — an Ascension spell of ours, so
# these hold the DESIGN, not a decode: the cast gate, who is inside, the damage
# rate and a fresh brave's time to die, the walking slow and its linger, the
# melee slow, every building countdown at half rate while frozen and back to
# full after the linger, determinism, and that a save carries the storm.
# run_tests.gd's test_blizzard hands itself in as `t`.

const World = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Buildings = preload("res://sim/Buildings.gd")
const Blizzard = preload("res://sim/BlizzardSpell.gd")
const Frost = preload("res://sim/Frost.gd")
const PersonMover = preload("res://sim/PersonMover.gd")
const Combat = preload("res://sim/Combat.gd")
const SpellShot = preload("res://sim/SpellShot.gd")

const C := 64 * 512 + 256        # the storm's centre, engine units (cell 64,64)


func run(t) -> void:
	print("\n[blizzard]")
	_gate(t)
	_life(t)
	_area(t)
	_damage(t)
	_slow(t)
	_melee(t)
	_buildings(t)
	_construction(t)
	_determinism(t)
	_save(t)


func _flat_world(alt := 300):
	var w = World.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, alt)
	return w


func _setup() -> Dictionary:
	var w = _flat_world()
	var ppl = People.new()
	var bz = Blizzard.new()
	bz.world = w
	bz.people = ppl
	return {"w": w, "ppl": ppl, "bz": bz}


func _gate(t) -> void:
	t.check(Blizzard.allowed("ascension"), "Blizzard: allowed under Ascension rules")
	t.check(not Blizzard.allowed("faithful"), "…and refused under Faithful rules")
	var bz = Blizzard.new()
	t.check(not bz.is_busy(), "…a fresh module is idle")
	t.eq(bz.turn(), [], "…and an idle turn does nothing")
	# Through Main's dispatcher: Faithful rules refuse it before anything flies.
	var m = load("res://Main.gd").new()
	m.world = _flat_world()
	m.constants = load("res://sim/GameConstants.gd").new()
	m.constants.load_file()
	var ppl = People.new()
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 36, 38)
	sh["node"] = null
	sh["kind"] = "shaman"
	m.people = ppl
	m.units = [sh]
	m.blizzard = Blizzard.new()
	m.blizzard.people = ppl
	m.set("_rules_override", "faithful")
	t.check(not bool(m.cast_custom("blizzard", 40, 40)), "Faithful rules refuse the cast")
	t.check(not bool(m.cast_custom("blizzard", 40, 40, true)), "…a direct one too")
	t.check(not m.blizzard.is_busy() and m._spell_shots.is_empty(), "…no storm, no shot")
	m.set("_rules_override", "ascension")
	t.check(bool(m.cast_custom("blizzard", 40, 40)), "Ascension rules accept the shaman's cast")
	t.check(not m.blizzard.is_busy(), "…the storm waits for the spell shot")
	var s: Dictionary = m._spell_shots.back() if not m._spell_shots.is_empty() else {}
	t.check(bool(s.get("custom", false)), "…a custom spell's shot is queued")
	if not s.is_empty():
		m._spell_shot_impact(s)
	t.check(m.blizzard.is_busy(), "…and on its arrival the storm starts")
	if m.blizzard.is_busy():
		var h: Dictionary = m.blizzard.list[0]
		t.eq([int(h["x"]) >> 9, int(h["y"]) >> 9], [40, 40], "…on the target")
	m.free()
	# The registry entry: Ascension's spell page lists it with its icon.
	var CS = load("res://sim/CustomSpells.gd")
	CS.clear()
	CS.load_modules()
	var e = CS.get_entry("blizzard")
	t.check(e != null, "the custom-spell registry has the Blizzard")
	if e != null:
		t.eq(int(e["range"]), Blizzard.RANGE_UNITS, "…with its reach")
		t.check(FileAccess.file_exists(String(e["icon"])), "…and its icon on disk")
		t.check(FileAccess.file_exists(String(e["cursor"])), "…and its cursor glyph")
	CS.clear()


func _life(t) -> void:
	var bz = Blizzard.new()
	var h: Dictionary = bz.cast(0, C, C)
	var kinds := []
	for e in bz.turn():
		kinds.append(String(e["kind"]))
	t.check(kinds.has("blizzard_new"), "the cast reports the new storm")
	var turns := 1
	var gone := false
	var peak := 0
	var at_ramp := -1
	while bz.is_busy() and turns < 1000:
		for e in bz.turn():
			if String(e["kind"]) == "blizzard_gone":
				gone = true
		peak = maxi(peak, int(h["intensity"]))
		if at_ramp < 0 and int(h["intensity"]) >= 256:
			at_ramp = int(h["age"])
		turns += 1
	t.eq(turns, Blizzard.LIFE + 1, "the storm lives LIFE turns (25 s) and goes on the next")
	t.check(gone, "…and reports going")
	t.eq(peak, 256, "…reaching full intensity")
	t.eq(at_ramp, Blizzard.FADE_IN, "…after its 2 s ramp")
	t.eq([int(h["x"]), int(h["y"])], [C, C], "…and it never drifts")
	t.eq(Blizzard.envelope(Blizzard.LIFE - 1), 256 / Blizzard.FADE_OUT, "it fades out at the end")


func _area(t) -> void:
	var h := {"x": C, "y": C}
	t.check(Blizzard.inside(h, C, C), "the centre is inside")
	t.check(Blizzard.inside(h, C + Blizzard.R_AREA - 1, C), "…and a point just inside the rim")
	t.check(not Blizzard.inside(h, C + Blizzard.R_AREA, C), "…the rim itself is out")
	t.check(not Blizzard.inside(h, C, C + 9 * 512), "…9 cells away is out")
	t.check(Blizzard.inside({"x": 127 * 512 + 256, "y": C}, 1 * 512 + 256, C),
		"the disc wraps across the torus seam")
	var s := _setup()
	var ppl = s["ppl"]
	var bz = s["bz"]
	var near: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 70, 64)   # 6 cells
	var far: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 74, 64)    # 10 cells
	var foe_sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 2, 62, 64)
	var own_sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 66, 64)
	var own_b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 64, 66)
	var shield: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 3, 64, 62)
	shield["flags3"] = int(shield["flags3"]) | Person.FLAG3_SHIELDED
	bz.cast(0, C, C)
	for i in range(Blizzard.FADE_IN + 2):
		bz.turn()
	t.check(int(near.get("chill", 0)) > 0, "a brave 6 cells from the centre is chilled")
	t.check(not far.has("chill"), "…one 10 cells away is not")
	t.check(int(foe_sh.get("chill", 0)) > 0, "an enemy shaman is chilled")
	t.check(not own_sh.has("chill"), "…the caster's own shaman stands in her storm unharmed")
	t.check(int(own_b.get("chill", 0)) > 0, "…but the caster's own braves are not spared")
	t.check(not shield.has("chill"), "…and a Magical Shield keeps the cold out")


# A fresh brave in the full storm: health drops by DAMAGE every DAMAGE_PERIOD
# turns, against his own regeneration (People._health_turn), until he dies.
func _damage(t) -> void:
	var s := _setup()
	var ppl = s["ppl"]
	var bz = s["bz"]
	var w = s["w"]
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 64, 64)
	b["max_health"] = 1000
	b["health"] = 1000
	var h: Dictionary = bz.cast(2, C, C)
	h["age"] = Blizzard.FADE_IN                  # already at full strength
	var hp0 := int(b["health"])
	var died_at := -1
	var hits := 0
	var killed_event := false
	for i in range(1, 400):
		var before := int(b["health"])
		ppl.turn_count += 1
		for e in bz.turn():
			if String(e["kind"]) == "frozen_kill" and e["person"] == b:
				killed_event = true
		if int(b["health"]) < before:
			hits += 1
			if hits == 1:
				t.eq(before - int(b["health"]), Blizzard.DAMAGE, "one hit at full strength is DAMAGE (%d)" % Blizzard.DAMAGE)
		ppl._health_turn(b, w)
		if int(b["state"]) == Person.STATE_DEATH:
			died_at = i
			break
		if i == 60:
			t.check(hp0 - int(b["health"]) >= 280 and hp0 - int(b["health"]) <= 330,
				"after 5 s he has lost ~300 health (%d)" % (hp0 - int(b["health"])))
	var secs := float(died_at) / 12.0
	print("  blizzard: a fresh brave dies after %d turns (%.1f s), %d hits" % [died_at, secs, hits])
	t.check(died_at > 0, "a fresh brave standing in the storm dies (turn %d)" % died_at)
	t.check(secs >= 15.0 and secs <= 20.0, "…in 15-20 s (%.1f s)" % secs)
	t.check(killed_event, "…and the storm reports the frozen kill")
	t.eq(String(People.death_cause(b, int(b.get("last_hit_by", -1)))), "frozen",
		"…the death's cause witness says frozen")
	t.eq(int(b.get("last_hit_by", -1)), 2, "…and the kill is credited to the caster's tribe")
	# The caster's own people get no credit line.
	var s2 := _setup()
	var own: Dictionary = s2["ppl"].spawn(Person.M_PERSON_BRAVE, 0, 64, 64)
	var h2: Dictionary = s2["bz"].cast(0, C, C)
	h2["age"] = Blizzard.FADE_IN
	for i in range(Blizzard.DAMAGE_PERIOD + 1):
		s2["bz"].turn()
	t.check(int(own["health"]) < int(own["max_health"]), "the caster's own brave takes the cold too")
	t.eq(int(own.get("last_hit_by", -1)), Person.OWNER_NONE, "…with no kill credit to his own tribe")
	# During the ramp the hits are smaller: half-way up, half.
	var s3 := _setup()
	var b3: Dictionary = s3["ppl"].spawn(Person.M_PERSON_BRAVE, 1, 64, 64)
	b3["health"] = 1000
	s3["bz"].cast(0, C, C)
	var last_hit := 0
	for i in range(12):
		var before3 := int(b3["health"])
		s3["bz"].turn()
		if int(b3["health"]) < before3:
			last_hit = before3 - int(b3["health"])
	t.eq(last_hit, Blizzard.DAMAGE / 2, "half-way up the ramp (turn 12) a hit is half")


func _mover_case(chilled: bool) -> int:
	var m := PersonMover.new()
	m.world = _flat_world()
	var p := {"subtype": Person.M_PERSON_BRAVE, "px": 40 * 512 + 256, "py": 40 * 512 + 256,
		"flags": 0, "flags2": 0, "phase": 1, "panic_dir": 0,
		"dest": Vector2i(60 * 512 + 256, 40 * 512 + 256), "facing": 0x200, "speed": 48,
		"side_t": 0, "unblocked": 0, "blocked": 0, "hop": 0}
	if chilled:
		p["chill"] = 10
	for i in range(10):
		m.physics(p)
	return int(p["px"]) - (40 * 512 + 256)


func _slow(t) -> void:
	t.eq(Blizzard.slowed(48), 24, "a chilled walker's speed is halved")
	t.eq(Blizzard.slowed(-48), -24, "…in either sign")
	var free := _mover_case(false)
	var cold := _mover_case(true)
	t.check(free > 300, "the mover walks a free brave east (%d units in 10 turns)" % free)
	t.check(absi(cold * 2 - free) <= free / 40, "…a chilled one covers half the ground (%d vs %d)" % [cold, free])
	# The linger: chilled while inside, counting down once out.
	var s := _setup()
	var ppl = s["ppl"]
	var bz = s["bz"]
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 66, 64)
	var h: Dictionary = bz.cast(0, C, C)
	h["age"] = Blizzard.FADE_IN
	bz.turn()
	t.eq(int(b.get("chill", 0)), Blizzard.CHILL_LINGER, "inside, his chill is topped up to CHILL_LINGER")
	ppl.move_to(b, 90, 64)
	b["px"] = 90 * 512 + 256
	var n := 0
	while b.has("chill") and n < 200:
		bz.turn()
		n += 1
	t.eq(n, Blizzard.CHILL_LINGER, "out of the storm the slow lingers CHILL_LINGER turns (3 s)")
	t.check(not bz.chilled.has(b), "…then he leaves the chilled list")


func _melee(t) -> void:
	var f := {"age": 2}
	var me := {"chill": 5}
	t.check(not Combat._chill_skip(f, me), "a chilled fighter acts on even melee turns")
	f["age"] = 3
	t.check(Combat._chill_skip(f, me), "…and waits on odd ones: half pace")
	t.check(not Combat._chill_skip(f, {}), "…an unchilled one never waits")
	# The blow's countdown: count the melee turns a punch takes.
	var c = Combat.new(People.new(), _flat_world())
	for chilled in [false, true]:
		var a := {"subtype": Person.M_PERSON_BRAVE, "state": Combat.STATE_MELEE, "state_sub": 3,
			"health": 1000, "max_health": 1000, "flags3": 0, "owner": 0, "px": 0, "py": 0,
			"fenter": true}
		if chilled:
			a["chill"] = 99
		var mf := {"age": 0}
		a["melee_target"] = null
		var n := 0
		while int(a["state_sub"]) == 3 and n < 100:
			mf["age"] = int(mf["age"]) + 1
			c._blow_turn(mf, a, 3)
			n += 1
		if not chilled:
			set_meta("blow_free", n)
		else:
			var nf := int(get_meta("blow_free"))
			t.check(n >= 2 * nf - 1 and n <= 2 * nf + 1,
				"a chilled fighter's blow takes twice the turns (%d vs %d)" % [n, nf])


func _hut(bld, id: int, subtype: int, occ: int) -> Dictionary:
	bld.items[id] = {"id": id, "gx": 64, "gy": 64, "owner": 0, "state": Buildings.STATE_NORMAL,
		"flags": 0, "subtype": subtype, "age": 0, "occupants": occ, "variant": 0,
		"sprog": 0, "upgrade": 0, "lodgers": [], "no_wood": false}
	return bld.items[id]


# Each building countdown, unfrozen against frozen over the same turns.
func _buildings(t) -> void:
	var bld = Buildings.new()
	bld.pop_by_owner = {0: 2, 1: 0, 2: 0, 3: 0}
	var warm := _hut(bld, 1, Buildings.BuildingTypes.SMALL_HUT, 3)
	var cold := _hut(bld, 2, Buildings.BuildingTypes.SMALL_HUT, 3)
	bld.take_census()
	cold["frost"] = 999
	for i in range(64):
		warm["age"] = i
		cold["age"] = i
		bld._produce_turn(warm)
		bld._produce_turn(cold)
	t.check(int(warm["sprog"]) > 0, "a warm hut's breeding accumulator rises (%d)" % int(warm["sprog"]))
	t.eq(int(cold["sprog"]) * 2, int(warm["sprog"]), "…a frozen one's at exactly half the rate")
	# Upgrade progress (one turn in 16, 8 per occupant).
	warm["upgrade"] = 0
	cold["upgrade"] = 0
	for i in range(0, 256):
		warm["age"] = i
		cold["age"] = i
		bld._upgrade_turn(warm)
		bld._upgrade_turn(cold)
	t.check(int(warm["upgrade"]) > 0, "a warm hut's upgrade progresses (%d)" % int(warm["upgrade"]))
	t.eq(int(cold["upgrade"]) * 2, int(warm["upgrade"]), "…a frozen one's at half the rate")
	# The thaw: the frost runs out through the storm module's linger.
	var bz = Blizzard.new()
	bz.buildings = bld
	var h: Dictionary = bz.cast(0, C, C)
	h["age"] = Blizzard.FADE_IN
	cold.erase("frost")
	bz.turn()
	t.eq(int(cold.get("frost", 0)), Blizzard.FROST_LINGER, "a building in the storm is frozen for FROST_LINGER")
	bz.list.clear()                               # the storm passes
	var n := 0
	while cold.has("frost") and n < 200:
		bz.turn()
		n += 1
	t.eq(n, Blizzard.FROST_LINGER, "…the frost lingers FROST_LINGER turns (5 s) after")
	t.check(not cold.has("frz_sprog") and not cold.has("frz_upgrade"), "…and the thaw leaves no toggle behind")
	warm["sprog"] = 0
	cold["sprog"] = 0
	for i in range(64):
		warm["age"] = i
		cold["age"] = i
		bld._produce_turn(warm)
		bld._produce_turn(cold)
	t.eq(int(cold["sprog"]), int(warm["sprog"]), "…after which it breeds at the full rate again")
	# Training: the mana diverted into a frozen trainer comes every other payment.
	var Mana = load("res://sim/Mana.gd")
	var m = Mana.new()
	var ta := {"train_price": 3500, "train_paid": 0, "train_active": true}
	var tb := {"train_price": 3500, "train_paid": 0, "train_active": true, "frost": 99}
	var tr := [ta]
	m.trainers = func(_pl: int) -> Array: return tr
	for i in range(8):
		m.pay_trainers(0, 200)
	tr.clear()                                    # (the lambda holds this same array)
	tr.append(tb)
	for i in range(8):
		m.pay_trainers(0, 200)
	t.check(int(ta["train_paid"]) > 0, "a warm trainer is paid (%d)" % int(ta["train_paid"]))
	t.eq(int(tb["train_paid"]) * 2, int(ta["train_paid"]), "…a frozen one at half the rate")
	t.eq(m.pay_trainers(0, 200) + m.pay_trainers(0, 200), 300,
		"…and the share it skips stays with the tribe")
	# The gate itself.
	var r := {"frost": 3}
	var seq := []
	for i in range(6):
		seq.append(Frost.step(r, "x"))
	t.eq(seq, [false, true, false, true, false, true], "Frost.step: every second ask while frozen")
	t.check(Frost.step({}, "x") and Frost.step({"frost": 0}, "x"), "…every ask when not")


# Construction: the crew's job countdown (chop, hammer, waits) at half rate
# while the plan is frozen, so the wood comes in half as fast.
func _construction(t) -> void:
	var cons = load("res://sim/Construction.gd").new()
	var counts := []
	for frozen in [false, true]:
		cons._haul_frozen = frozen
		var mm := {"job_timer": 20}
		var n := 0
		while not cons._haul_tick(mm) and n < 100:
			n += 1
		counts.append(n + 1)
	cons._haul_frozen = false
	t.eq(counts[0], 20, "a crew member's 20-turn stroke takes 20 turns")
	t.eq(counts[1], 40, "…40 on a frozen site")
	var mm2 := {"job_timer": 5, "frz_haul": 1}
	cons._haul_tick(mm2)
	t.check(not mm2.has("frz_haul"), "…and the thawed site drops the toggle")
	# The storm freezes a plan inside it.
	var bz = Blizzard.new()
	bz.construction = cons
	cons.plans[7] = {"id": 7, "gx": 66, "gy": 64}
	cons.plans[8] = {"id": 8, "gx": 90, "gy": 64}
	var h: Dictionary = bz.cast(0, C, C)
	h["age"] = Blizzard.FADE_IN
	bz.turn()
	t.check(Frost.frozen(cons.plans[7]), "a construction plan in the storm is frozen")
	t.check(not Frost.frozen(cons.plans[8]), "…one outside is not")
	cons.plans.clear()


func _run_trace() -> Array:
	var s := _setup()
	var ppl = s["ppl"]
	var bz = s["bz"]
	var bld = Buildings.new()
	bz.buildings = bld
	_hut(bld, 5, Buildings.BuildingTypes.SMALL_HUT, 2)
	var men := []
	for i in range(12):
		men.append(ppl.spawn(Person.M_PERSON_BRAVE, i % 4, 58 + (i % 6) * 2, 60 + (i / 6) * 6))
	bz.cast(1, C - 300, C + 200)
	var log := []
	for i in range(Blizzard.LIFE + 80):
		ppl.turn_count += 1
		for e in bz.turn():
			log.append("%d:%s" % [i, String(e["kind"])])
		var row := []
		for p in men:
			row.append("%d/%d" % [int(p["health"]), int(p.get("chill", 0))])
		row.append(int(bld.items[5].get("frost", 0)))
		log.append(str(row))
	return log


func _determinism(t) -> void:
	var a := _run_trace()
	var b := _run_trace()
	t.check(a.size() > Blizzard.LIFE, "the determinism run logs every turn (%d lines)" % a.size())
	t.eq(a, b, "two runs of one storm are identical, turn for turn")


# A saved game carries the storm: the generic snapshot (sim/SaveState.gd) of a
# mid-storm module, poured into a fresh one, plays on exactly as the original.
class _Root:
	extends RefCounted
	var bz = null
	var men: Array = []


func _save(t) -> void:
	var SaveState = load("res://sim/SaveState.gd")
	var s := _setup()
	var ppl = s["ppl"]
	var bz = s["bz"]
	var root := _Root.new()
	root.bz = bz
	for i in range(6):
		root.men.append(ppl.spawn(Person.M_PERSON_BRAVE, 1, 60 + i * 2, 64))
	bz.cast(0, C, C)
	for i in range(120):
		ppl.turn_count += 1
		bz.turn()
	var snap = SaveState.new()
	snap.encode(root)
	var bytes: PackedByteArray = snap.to_bytes()
	# Play the original on.
	for i in range(100):
		bz.turn()
	var want := []
	for p in root.men:
		want.append([int(p["health"]), int(p.get("chill", 0))])
	want.append(int(bz.list[0]["age"]) if not bz.list.is_empty() else -1)
	# Pour the snapshot into a fresh root and play the same turns.
	var s2 := _setup()
	var root2 := _Root.new()
	root2.bz = s2["bz"]
	var snap2 = SaveState.new()
	t.check(snap2.from_bytes(bytes), "the mid-storm snapshot decodes")
	snap2.apply(root2)
	t.eq(root2.bz.list.size(), 1, "…the storm comes back")
	t.eq(root2.bz.chilled.size(), bz.chilled.size(), "…with its chilled list")
	var same_rec: bool = root2.bz.chilled.size() > 0 and root2.men.has(root2.bz.chilled[0])
	t.check(same_rec, "…holding the SAME person records the roster holds (identity kept)")
	for i in range(100):
		root2.bz.turn()
	var got := []
	for p in root2.men:
		got.append([int(p["health"]), int(p.get("chill", 0))])
	got.append(int(root2.bz.list[0]["age"]) if not root2.bz.list.is_empty() else -1)
	t.eq(got, want, "…and plays on exactly as the unsaved storm")
