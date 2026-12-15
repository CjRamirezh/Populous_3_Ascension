extends RefCounted
#
# ASCENSION'S CUSTOM SPELLS (sim/CustomSpells.gd's second page: Meteor,
# Hurricane, Thunderstorm) as they plug into the engine's decoded systems: the
# cast goes through the spell shot (Main._custom_shot -> _queue_spell_shot ->
# _spell_shot_impact -> _custom_spell_land), the range ring, the cursor and the
# hover classifier. The spells' own numbers are OUR design; what these hold is
# that the plumbing is the engine's. run_tests.gd's test_custom_spells hands
# itself in as `t`.

const PopWorld = preload("res://sim/World.gd")
const HurricaneSpell = preload("res://sim/HurricaneSpell.gd")
const SpellShot = preload("res://sim/SpellShot.gd")


func run(t) -> void:
	print("\n[custom spells: the cast path, ring, cursor, hover]")
	_shot_path(t)
	_range(t)
	_cursor_hover(t)
	_hurricane_lightning(t)
	_thunderstorm(t)


func _shaman_main(t):
	var MainScript = load("res://Main.gd")
	var m = MainScript.new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 300)
	m.constants = load("res://sim/GameConstants.gd").new()
	m.constants.load_file()
	var ppl = load("res://sim/People.gd").new()
	var sh: Dictionary = ppl.spawn(7, 0, 36, 38)     # the human's shaman, no node
	sh["node"] = null
	sh["kind"] = "shaman"
	m.people = ppl
	m.units = [sh]
	m.set("_rules_override", "ascension")
	m.hurricane = HurricaneSpell.new()
	return m


# 3j: a cast from the shaman queues the engine's spell shot (six-turn lead, the
# bolt) and the storm only starts when the shot arrives.
func _shot_path(t) -> void:
	var m = _shaman_main(t)
	t.check(bool(m.cast_custom("hurricane", 40, 40)), "Hurricane: the shaman's cast is accepted")
	t.check(not m.hurricane.is_busy(), "…but no storm yet: the effect waits for the shot")
	t.eq(m._spell_shots.size(), 1, "…one spell shot is queued")
	var s: Dictionary = m._spell_shots.back() if not m._spell_shots.is_empty() else {}
	t.check(bool(s.get("custom", false)), "…marked as a custom spell's shot")
	t.eq(int(s.get("spell_id", -1)), 0, "…with no engine spell id (the tallies skip it)")
	t.eq(int(s.get("subtype", -1)), SpellShot.SUBTYPE_BOLT, "…flying the bolt (the rope under Ascension)")
	t.eq([int(s.get("gx", -1)), int(s.get("gy", -1))], [40, 40], "…aimed at the target cell")
	if not s.is_empty():
		m._spell_shot_impact(s)
	t.check(m.hurricane.is_busy(), "on the shot's arrival the storm starts")
	if m.hurricane.is_busy():
		var h: Dictionary = m.hurricane.list[0]
		t.eq([int(h["x"]) >> 9, int(h["y"]) >> 9], [40, 40], "…on the target")
	# direct (a harness framing) still lands at once.
	m.hurricane.list.clear()
	m._spell_shots.clear()
	t.check(bool(m.cast_custom("hurricane", 50, 50, true)), "a direct cast is accepted")
	t.check(m.hurricane.is_busy() and m._spell_shots.is_empty(), "…and lands at once, no shot")
	# Faithful rules refuse before any shot.
	m.hurricane.list.clear()
	m.set("_rules_override", "faithful")
	t.check(not bool(m.cast_custom("hurricane", 40, 40)), "Faithful rules refuse it")
	t.check(m._spell_shots.is_empty(), "…and fly nothing")
	m.free()


# 3: the registry carries each spell's reach; Main draws the engine's range ring
# for it and tests the cast against it.
func _range(t) -> void:
	var CS = load("res://sim/CustomSpells.gd")
	CS.clear()
	CS.load_modules()
	for id in ["meteor", "hurricane"]:
		var e = CS.get_entry(id)
		t.check(e != null and int(e["range"]) > 0, "%s: the registry carries a range" % id)
	t.eq(int(CS.get_entry("hurricane")["range"]), HurricaneSpell.RANGE_UNITS, "…Hurricane's is its 10 cells")
	var m = _shaman_main(t)
	m.custom_spells = CS.State.new()
	t.eq(m._spell_range_units("hurricane"), HurricaneSpell.RANGE_UNITS,
		"Main's ring/range lookup answers for a custom spell")
	t.eq(m._spell_range_units("no_such_spell"), 0, "…and 0 for an unknown mode")
	m.custom_spells = null
	t.eq(m._spell_range_units("hurricane"), 0, "…and nothing outside Ascension (no custom state)")
	m.free()
	CS.clear()      # a static Callable left in the registry crashes Godot's exit


# 3a: each custom spell's armed-spell cursor glyph, and the hover classifier's
# per-spell target class.
func _cursor_hover(t) -> void:
	var CS = load("res://sim/CustomSpells.gd")
	CS.clear()
	CS.load_modules()
	for id in ["meteor", "hurricane"]:
		var tex: Texture2D = CS.cursor_texture(id)
		t.check(tex != null, "%s: a cursor glyph" % id)
		if tex != null:
			t.eq([tex.get_width(), tex.get_height()], [22, 20],
				"…its own drawn cursor (ascension/spell_cursors), engine-glyph size")
	CS.register({"id": "zz_nocursor", "icon": "res://ascension/spell_icons/meteor.png"})
	var fb: Texture2D = CS.cursor_texture("zz_nocursor")
	t.check(fb != null and fb.get_width() == 28, "no `cursor`: the icon, recoloured gold, stands in")
	CS.register({"id": "zz_bare"})
	t.check(CS.cursor_texture("zz_bare") != null, "no art at all: the placeholder glyph")
	t.check(CS.target_lights("hurricane", "building") and CS.target_lights("hurricane", "person")
		and CS.target_lights("hurricane", "tree"), "Hurricane (target any) lights every target")
	t.check(CS.target_lights("meteor", "building") and not CS.target_lights("meteor", "person")
		and not CS.target_lights("meteor", "tree"), "Meteor (target building) lights buildings only")
	CS.clear()


# 3c: about one Hurricane thunder clap in four is a REAL Lightning strike, and
# Main lands it through the same code as the decoded Lightning's impact.
func _hurricane_lightning(t) -> void:
	var claps := 0
	var real := 0
	for sd in [0x4a77c4e5, 0x1234567, 0x7654321, 0x5a5a5a5]:
		var h = HurricaneSpell.new()
		h.seed = sd
		var w = PopWorld.new()
		h.world = w
		h.cast(0, 64 * 512 + 256, 64 * 512 + 256)
		for i in range(HurricaneSpell.LIFE + 2):
			for e in h.turn():
				if String(e.get("kind", "")) == "thunder":
					claps += 1
					if bool(e.get("real", false)):
						real += 1
	t.check(claps >= 16,"Hurricane: thunder claps over four storms (%d)" % claps)
	t.check(real * 8 > claps and real * 8 < claps * 4,
		"…about one in four is a real strike (%d of %d)" % [real, claps])
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("_storm_strike(int(e[\"x\"]), int(e[\"y\"])"), "…which Main lands as a storm strike")
	t.check(src.contains("_lightning_land(gx, gy, agx, agy, apex, s.get(\"foot\", null)"),
		"…through _lightning_land, the decoded Lightning impact's own body")
	var strike := src.split("func _lightning_strike(")[1].split("\nfunc ")[0]
	t.check(strike.contains("if spare_own_shaman and st == Person.M_PERSON_MEDICINE_MAN"),
		"…the own-shaman exemption is switchable (spare_own_shaman)")
	t.check(src.contains("\"thunderstorm snapped=%s\" % str(e[\"snapped\"]), false)"),
		"…and the Thunderstorm's strikes turn it off: they hit the caster's own shaman")
	t.check(src.contains("_storm_strike(int(e[\"x\"]), int(e[\"y\"]), int(e.get(\"owner\", 0)), \"hurricane\")"),
		"…while the Hurricane's real claps keep the decoded exemption")


# 3d: the Thunderstorm (sim/ThunderstormSpell.gd) — OUR design: a calm,
# stationary storm, a bolt every 2-4 s for a minute, biased toward things,
# friendly fire on, deterministic, Ascension only.
func _thunderstorm(t) -> void:
	var TS = load("res://sim/ThunderstormSpell.gd")
	t.check(TS.allowed("ascension") and not TS.allowed("faithful"), "Thunderstorm: Ascension rules only")
	var runs: Array = []
	for run in range(2):
		var ts = TS.new()
		var ppl = load("res://sim/People.gd").new()
		ts.people = ppl
		ts.world = PopWorld.new()
		# The caster's own braves stand in the storm: friendly fire is on.
		for i in range(6):
			ppl.spawn(2, 0, 62 + i, 64)
		var h: Dictionary = ts.cast(0, 64 * 512 + 256, 64 * 512 + 256)
		var x0 := int(h["x"])
		var strikes: Array = []
		var gone_at := -1
		for turn in range(TS.LIFE + 5):
			for e in ts.turn():
				if String(e["kind"]) == "strike":
					strikes.append([turn, int(e["x"]), int(e["y"]), bool(e["snapped"]), int(e["owner"])])
				if String(e["kind"]) == "thunderstorm_gone":
					gone_at = turn
			if turn == 300 and run == 0 and not ts.list.is_empty():
				t.eq(int(ts.list[0]["x"]), x0, "…stationary")
		runs.append(strikes)
		if run == 0:
			t.eq(gone_at, TS.LIFE, "it lasts LIFE turns (60 s)")
			t.check(strikes.size() >= 14 and strikes.size() <= 28,
				"a bolt every 2-4 s: %d over the minute" % strikes.size())
			var gaps_ok := true
			for i in range(1, strikes.size()):
				var g: int = int(strikes[i][0]) - int(strikes[i - 1][0])
				if g < TS.STRIKE_GAP or g > TS.STRIKE_GAP + TS.STRIKE_SPREAD:
					gaps_ok = false
			t.check(gaps_ok, "…every gap is 24..48 turns")
			var inside := true
			var snapped := 0
			var on_own := 0
			for s in strikes:
				var d: int = TS.dist(int(s[1]) - 64 * 512 - 256, int(s[2]) - 64 * 512 - 256)
				if d > TS.R_STORM + TS.SNAP_R:
					inside = false
				if bool(s[3]):
					snapped += 1
				if bool(s[3]) and (int(s[2]) >> 9) == 64:
					on_own += 1
			t.check(inside, "…every bolt lands in the disc (or snapped from it)")
			t.check(snapped > strikes.size() / 3 and snapped < strikes.size(),
				"…biased, not a sniper: %d of %d snapped to a target" % [snapped, strikes.size()])
			t.check(on_own > 0, "…and the caster's own people are fair game (%d bolts on them)" % on_own)
			t.check(int(strikes[0][4]) == 0, "…each strike credited to the caster")
	t.eq(runs[0], runs[1], "two runs from the same seed strike the same places at the same turns")
	# The registry: cost and charges as Hurricane, its range, icon and cursor.
	var CS = load("res://sim/CustomSpells.gd")
	CS.clear()
	CS.load_modules()
	var e = CS.get_entry("thunderstorm")
	var hc = CS.get_entry("hurricane")
	t.check(e != null, "the Thunderstorm is on the second page")
	if e != null and hc != null:
		t.eq([int(e["cost"]), int(e["cap"]), int(e["charges"]), int(e["recharge_turns"])],
			[int(hc["cost"]), int(hc["cap"]), int(hc["charges"]), int(hc["recharge_turns"])],
			"…costed and charged like the Hurricane")
		t.eq(int(e["range"]), TS.RANGE_UNITS, "…with its range ring")
		t.check(FileAccess.file_exists(String(e["icon"])), "…its icon exists")
		var cur: Texture2D = CS.cursor_texture("thunderstorm")
		t.check(cur != null and cur.get_width() == 22, "…and its own cursor glyph")
	CS.clear()
