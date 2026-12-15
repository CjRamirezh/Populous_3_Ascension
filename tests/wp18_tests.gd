extends RefCounted
#
# Work package WP18 (audio and front end), docs/gap-register.md.
#   - the ground's ambience, FUN_00489770 / 0x489a30 / 0x4895c0
#     (audio/Ambience.gd, audio/SfxPlayer.gd);
#   - the orbiting voice, FUN_0048a810 (audio/SoundLaw.gd ORBIT_EAR, oracle
#     sound_orbit: the object, the driver's y/z swap, QMixer's mix);
#   - the burning agent's VOLCANO_FIRE loop (sim/Spells.gd SND_FIRE_LOOP).
# `run` is pure; `run_live` needs a tree (players).

const Ambience = preload("res://audio/Ambience.gd")
const SoundLaw = preload("res://audio/SoundLaw.gd")
const SfxPlayer = preload("res://audio/SfxPlayer.gd")
const AudioBank = preload("res://audio/AudioBank.gd")
const Spells = preload("res://sim/Spells.gd")
const PopWorld = preload("res://sim/World.gd")


func run(t) -> void:
	print("\n[WP18: ground ambience, orbiting voice, fire loop]")
	_beds(t)
	_ground_rolls(t)
	_census(t)
	_orbit(t)
	_fire(t)
	_reach(t)


func _beds(t) -> void:
	t.eq(Ambience.bed_events(0), [0x1d, 0x1e, 0x1f, 0x21, 0x20], "beds: default theme")
	t.eq(Ambience.bed_events(Ambience.THEME_ICE), [0x1d, 0x1e, 0x1f, 0x21, 0xd5],
		"beds: theme 0x10 swaps in ICESEA")
	t.eq(Ambience.bed_events(Ambience.THEME_HELL), [0xc7, 0xc8, 0xc9, 0x21, 0xca],
		"beds: theme 0x1e is the HELL set")
	t.eq(Ambience.weights({}), [0, 0, 0, 0, 0], "no near ground: every weight 0")
	# 0x489b8b..: land/high/sea scaled by 256 / near, COAST = 2 min(low, water) raw.
	t.eq(Ambience.weights({"near": 100, "low": 40, "water": 50, "high": 10}),
		[102, 80, 25, 0, 128], "weights: 40*256/100, 2*min(40,50), 10*256/100, 0, 50*256/100")
	t.eq(Ambience.weights({"near": 100, "low": 60, "water": 30, "high": 10})[1], 60,
		"COAST = 2 * the SMALLER of low and water")
	t.eq(Ambience.sorted_slots([102, 80, 25, 0, 128]), [4, 0, 1, 2, 3], "sorted largest first")
	t.eq(Ambience.sorted_slots([5, 5, 5, 0, 5]), [0, 1, 2, 4, 3],
		"ties keep slot order (the swap is on strictly greater)")
	# 0x48a3c0's slot table.
	var slots := {}
	for e in [0x1d, 0x1e, 0x1f, 0x20, 0x21, 0xc7, 0xc8, 0xc9, 0xca, 0xd5]:
		slots[e] = Ambience.bed_slot(e)
	t.eq(slots, {0x1d: 0, 0x1e: 1, 0x1f: 2, 0x20: 4, 0x21: 3, 0xc7: 0, 0xc8: 1,
		0xc9: 2, 0xca: 4, 0xd5: 4}, "each bed event records its weight slot")
	# 0x4895c0: byte 1 of weight * table volume; the theme's mutes.
	t.eq(Ambience.bed_volume(128, 32, 0x20, 0), 16, "sea at half weight: 128*32 >> 8 = 16")
	t.eq(Ambience.bed_volume(2048 + 256, 32, 0x1e, 0), 32,
		"the volume byte WRAPS: (2304*32 >> 8) & 0xff = 32")
	t.eq(Ambience.bed_volume(256, 32, 0x20, Ambience.THEME_ICE), 0, "SEA is muted on ice")
	t.eq(Ambience.bed_volume(256, 32, 0xd5, Ambience.THEME_ICE), 32, "ICESEA plays on ice")
	t.eq(Ambience.bed_volume(256, 32, 0xd5, 0), 0, "...and nowhere else")
	t.eq(Ambience.bed_volume(256, 32, 0x1d, Ambience.THEME_HELL), 0, "LAND muted in hell")
	t.eq(Ambience.bed_volume(256, 32, 0xc7, Ambience.THEME_HELL), 32, "HELLLAND plays in hell")
	t.eq(Ambience.bed_volume(256, 32, 0xc7, 0), 0, "...and nowhere else")


func _ground_rolls(t) -> void:
	# A scripted RNG: each call returns the next value.
	var seq := []
	var rng := func() -> int: return int(seq.pop_front())
	seq.assign([0x100, 0x80])
	var r := Ambience.ground_frame({"near": 4, "water": 4, "trees": 1}, 0, rng, false)
	t.eq(r, [["start", 0x50, 1], ["start", 0x1c, 1]],
		"all-water near view: seagull on low byte 0, spot on low 7 bits 0")
	seq.assign([0x55, 0x80])
	r = Ambience.ground_frame({"near": 4, "water": 4, "trees": 0}, 0, rng, false)
	t.eq(r, [], "no seagull off a zero byte; no spot without a tree in earshot")
	t.eq(seq.size(), 0, "...both rolls still drawn")
	seq.assign([0x00])
	r = Ambience.ground_frame({"near": 4, "water": 2, "trees": 1}, 0, rng, false)
	t.eq(r, [["start", 0x1c, 1]], "land in the near half: no seagull roll at all (one draw)")
	seq.assign([0x0, 0x0])
	r = Ambience.ground_frame({"near": 2, "water": 2, "trees": 1}, Ambience.THEME_HELL, rng, false)
	t.eq(r, [["start", 0xc6, 1]], "theme 0x1e: no seagulls; spot is SPOT_AMBIENT3")
	seq.assign([0x0])
	r = Ambience.ground_frame({"near": 2, "water": 0, "trees": 1}, Ambience.THEME_SPOT2, rng, false)
	t.eq(r, [["start", 0xc2, 1]], "theme 0x16: spot is SPOT_AMBIENT2")
	seq.assign([0x1])
	r = Ambience.ground_frame({"near": 2, "water": 0, "shield": 3}, 0, rng, false)
	t.eq(r, [["start", 0xc3, 3]], "a shielded thing drawn: the SHIELD hum, global loop")
	seq.assign([0x1])
	r = Ambience.ground_frame({"near": 2, "water": 0, "shield": 3}, 0, rng, true)
	t.eq(r, [], "...not twice")
	seq.assign([0x1])
	r = Ambience.ground_frame({"near": 2, "water": 0, "shield": 0}, 0, rng, true)
	t.eq(r, [["stop", 0xc3]], "...and stopped once none is")
	t.check(Ambience.tree_counts(0x9000000) and not Ambience.tree_counts(0x9000001)
		and not Ambience.tree_counts(3) and Ambience.tree_counts(4),
		"a tree counts within 24 cells and from d2 4 up ((d2 & ~3) > 0)")


func _census(t) -> void:
	# A flat world: west half sea (class flag 2), east half low land, a high
	# ridge; looking north (+y) from (64, 64) at the default tilt.
	var alt := PackedInt32Array()
	alt.resize(128 * 128)
	for y in range(128):
		for x in range(128):
			alt[(y << 7) | x] = 0 if x < 64 else (600 if y > 90 else 100)
	var shape := {"quad": false, "r": 10.0}
	var c := Ambience.ground_census(alt, Vector2(64.0, 64.0), Vector2(0.0, 1.0),
		cos(0.356), sin(0.356), shape, false)
	t.eq(int(c.tris), 2 * int(c.cells), "census buckets two triangles a cell (0x46e930 per triangle)")
	t.check(int(c.water) > 0 and int(c.low) > 0 and int(c.high) == 0,
		"near half of a circle round the focus: sea and low land, no far ridge (%s)" % str(c))
	t.eq(int(c.near), int(c.water) + int(c.low) + int(c.high), "near = water + low + high")
	var cf := Ambience.ground_census(alt, Vector2(64.0, 64.0), Vector2(0.0, 1.0),
		cos(0.356), sin(0.356), shape, true)
	t.eq(int(cf.water), 0, "fog option on: no cell counts as water (0x467899)")
	t.eq(int(cf.near), int(c.near), "...the same cells are near")
	# The row-interval sweep visits exactly the cells the shape's own per-cell
	# test admits, for both shapes and at awkward bearings.
	var shapes := [{"quad": false, "r": 25.0}, {"quad": false, "r": 12.5},
		{"quad": true, "zn": -16.0, "zf": 39.0, "hn": 10.0, "hf": 16.0},
		{"quad": true, "zn": -20.0, "zf": 54.0, "hn": 18.0, "hf": 32.0}]
	var mism := 0
	for sh in shapes:
		for b in [0.0, 0.3, 1.1, 2.0, 3.7, 5.5]:
			var f := Vector2(sin(b), cos(b))
			var foc := Vector2(70.37, 21.81)
			var got: int = int(Ambience.ground_census(alt, foc, f, 0.94, 0.35, sh, true)["cells"])
			if got != _brute_cells(foc, f, sh):
				mism += 1
	t.eq(mism, 0, "the census's row intervals admit exactly the region's cells (24 views)")
	# open_water is World's class flag 2, cell for cell, on a real level.
	var W = load("res://sim/World.gd")
	var w = W.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 18
	for i in range(128 * 128):
		w.alt[i] = 0
	for k in range(60):
		var cx := rng.randi() % 128
		var cy := rng.randi() % 128
		for dy in range(-3, 4):
			for dx in range(-3, 4):
				if rng.randf() < 0.6:
					w.alt[(((cy + dy) & 127) << 7) | ((cx + dx) & 127)] = rng.randi_range(1, 900)
	var wbad := 0
	for y in range(128):
		for x in range(128):
			if Ambience.open_water(w.alt, x, y) != ((int(w.terrain_class_flags(x, y)) & 2) != 0):
				wbad += 1
	t.eq(wbad, 0, "open_water == World.terrain_class_flags & 2 on all 16384 cells")
	# Near is the half of the depth range nearer the eye: looking SOUTH flips it.
	var cs := Ambience.ground_census(alt, Vector2(64.0, 64.0), Vector2(0.0, -1.0),
		cos(0.356), sin(0.356), shape, false)
	t.check(int(cs.near) > 0, "looking the other way also has a near half")


func _brute_cells(focus: Vector2, fwd: Vector2, sh: Dictionary) -> int:
	var n := 0
	var ox := int(floor(focus.x))
	var oy := int(floor(focus.y))
	for dy in range(-63, 64):
		for dx in range(-63, 64):
			var ex := float(ox + dx) + 0.5 - focus.x
			var ey := float(oy + dy) + 0.5 - focus.y
			var rx := ex * fwd.y - ey * fwd.x
			var along := ex * fwd.x + ey * fwd.y
			if bool(sh.get("quad", false)):
				var hw := lerpf(float(sh.hn), float(sh.hf),
					clampf((along - float(sh.zn)) / (float(sh.zf) - float(sh.zn)), 0.0, 1.0))
				if along >= float(sh.zn) and along <= float(sh.zf) and absf(rx) <= hw:
					n += 1
			elif rx * rx + along * along <= float(sh.r) * float(sh.r):
				n += 1
	return n


func _orbit(t) -> void:
	var doc := _fixture("sound_orbit")
	if doc.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/oracle/sound_orbit.json")
		return
	var bad := 0
	var n := 0
	for w in doc["walks"]:
		var a := int(w["start"])
		var d := int(w["dir"])
		for s in w["seq"]:
			n += 1
			var p := SoundLaw.orbit_point(a)
			if a != int(s[0]) or p.x != int(s[1]) or p.y != int(s[2]):
				bad += 1
			a = (a + d * 0x3c) & 0x7ff
	t.eq(bad, 0, "orbit: angle and point match FUN_0047fed0 / 0x47ff40 on all %d steps" % n)
	var sw: Array = doc["swap"]
	t.eq([float(sw[0][1]), float(sw[0][2]), float(sw[0][3])], [1.0, 2.0, 0.0],
		"driver flag bit 0 clear: {x, 0, z} reaches QMixer as {x, z, 0} (0x56fb80)")
	t.eq([float(sw[1][1]), float(sw[1][2]), float(sw[1][3])], [1.0, 0.0, 2.0],
		"...set, it would pass straight through")
	var ebad := 0
	for e in doc["ear"]:
		var k := Vector2i(int(e[0]), int(e[1]))
		var g: Vector2 = SoundLaw.ORBIT_EAR.get(k, Vector2(-1, -1))
		if absf(g.x - float(e[2])) > 1e-6 or absf(g.y - float(e[3])) > 1e-6:
			ebad += 1
	t.eq(ebad, 0, "ORBIT_EAR equals QMixer's mix at all %d points" % (doc["ear"] as Array).size())
	t.eq(SoundLaw.ORBIT_EAR.size(), (doc["ear"] as Array).size(), "...and holds no others")
	var full := SoundLaw.orbit_ear(0, 32767)
	t.close(full.x, 0.5, 1e-6, "angle 0 = point (2, 0): half gain each side (d = 2)")
	t.close(SoundLaw.orbit_ear(0, 16383).x, 0.25, 1e-4, "...scaled by the channel volume")


func _fire(t) -> void:
	var w := PopWorld.new()
	var sp = Spells.new()
	sp.spawn_fire(64, 64, 0, 3)
	var e: Dictionary = sp.active.back()
	var starts := 0
	var stops := 0
	var stop_life := -1
	var turns := 0
	while not bool(e["done"]) and turns < 60:
		var life_before := int(e["life"])
		var ph := int(e.get("phase", 0))
		sp.fx.clear()
		sp._fire_turn(w, e)
		turns += 1
		for f in sp.fx:
			if String(f.get("kind", "")) == "loop_sfx":
				starts += 1
				t.eq(int(f["event"]), 181, "the fire asks for VOLCANO_FIRE (0xb5)")
				t.eq(int(f["sid"]), int(e["sid"]), "...naming its agent")
			elif String(f.get("kind", "")) == "loop_sfx_stop":
				stops += 1
				stop_life = life_before
				t.eq(ph, 1, "...stopped in the cooling phase")
	t.eq(starts, 3, "one ask per BURNING turn (3 here)")
	t.eq(stops, 1, "stopped exactly once")
	t.eq(stop_life, 8, "...on the cooling turn whose life reads 8 before its decrement")
	t.eq(turns, 3 + 16, "3 burning turns, 16 cooling")


func _reach(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var phys := src.split("func _view_frame(")[1].split("\nfunc ")[0]
	t.check(phys.contains("_ambience_census()"), "Main refreshes the ambience census every AMB_CENSUS_S of frame time")
	var cen := src.substr(src.find("func _ambience_census("), 2400)
	t.check(cen.contains("sfx_voices.census = c") and cen.contains("sfx_voices.theme")
		and cen.contains("sound_quality_high"), "...hands census, theme and quality to the driver")
	var ps := src.substr(src.find("func _open_planet_select("), 3200)
	t.check(ps.contains("space_select = true"), "the planet select runs the space branch")
	t.check(src.contains("_event_sfx_orbit(SND_DISCOVERY_START")
		and src.contains("_event_sfx_orbit(SND_DISCOVERY_END")
		and src.contains("_event_sfx_orbit(SND_SHAMDIE_SWIRL"),
		"the discovery and swirl sounds orbit (0x4815bd, 0x48277a, 0x481e0e)")
	var fx := src.substr(src.find("func _spell_fx("), 4000)
	t.check(fx.contains("\"loop_sfx\"") and fx.contains("\"loop_sfx_stop\""),
		"the fire's loop requests reach a voice")
	var sfx := FileAccess.get_file_as_string("res://audio/SfxPlayer.gd")
	t.check(sfx.contains("SoundLaw.GLOBAL_ATT"), "GLOBAL_ATT is read by the global start")


# Menu 21 over the planet select (FUN_0042cde0 / on-open 0x42cf30).
func _planet_menu(t) -> void:
	var PM = load("res://ui/PauseMenu.gd")
	var doc: Dictionary = PM.load_menus()
	if doc.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/menus.json")
		return
	var m21: Dictionary = {}
	for m in doc["menus"]:
		if int(m["index"]) == 21:
			m21 = m
	var rows: Array = PM.planet_rows(m21.get("items", []))
	t.eq(rows.map(func(r): return int(r["id"])), [303, 310, 311, 251],
		"menu 21: Continue, Load, Save, Quit Game")
	t.eq(rows.map(func(r): return int(r["fy"])), [0x5555, 0x6555, 0x7555, 0x8555],
		"...laid at 0x5555 + i * 0x1000 by 0x42cf30 (Quit Game's record says 0xb555)")
	t.eq(String(PM.CALLBACK_ACTION.get("0x0042cf90", "")), "continue", "Continue (0x42cf90) closes")
	t.check(not PM.restarts_fade(21), "0x42cf30 ends in ret: no fade restart")
	var pm = PM.new()
	t.root.add_child(pm)
	var got: Array = []
	pm.chosen.connect(func(a): got.append(a))
	pm.open({"menu": 21})
	t.eq(pm.current_menu(), 21, "open({menu: 21}) shows menu 21")
	t.eq(pm._items.size(), 4, "...four items, none hidden")
	t.eq(int(pm._items[3]["fy"]), 0x8555, "...Quit Game at 0x8555")
	pm._open_menu(19)
	pm._back()
	t.eq(pm.current_menu(), 21, "a confirmation's No returns to menu 21 (0x4c3800, bit 0x100 set)")
	pm._back()
	t.check(not pm.is_open() and got == ["continue"], "ESC / back on menu 21 closes it (0x42cf00)")
	pm.open()
	t.eq(pm.current_menu(), 16, "...and the in-level open is still menu 16")
	pm.close()
	t.root.remove_child(pm)
	pm.free()
	var ps := FileAccess.get_file_as_string("res://ui/PlanetSelect.gd")
	t.check(ps.contains("KEY_ESCAPE:") and ps.contains("menu_requested.emit()"),
		"the planet select's ESC asks for the menu")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("menu_requested.connect(_open_planet_menu)")
		and src.contains("pause_menu.open({\"menu\": pause_menu.PLANET_MENU})"),
		"Main opens menu 21 over the planet select")


func run_live(t) -> void:
	print("\n[WP18 live: beds, shield hum, orbit, planet-select whoosh]")
	_planet_menu(t)
	var b = AudioBank.new()
	if not FileAccess.file_exists("res://gamedata/audio.json") or not b.load_manifest():
		t.skipped += 1
		print("  SKIP: no converted audio")
		return
	var sp = SfxPlayer.new()
	t.root.add_child(sp)
	t.check(sp.setup(b), "sfx player sets up")
	var clock := [0]
	sp.now_ms = func() -> int:
		clock[0] += 1000
		return clock[0]
	# Beds: a near view of mostly sea and some low land.
	sp.census = {"near": 100, "low": 40, "water": 60, "high": 0}
	sp.high_quality = true
	sp.theme = 0
	b.sound_seed = 1        # rolls that start nothing on the ground
	sp.overview_frame()
	var beds := []
	for i in range(10):
		if sp._voices[i].playing and [0x1d, 0x1e, 0x20].has(sp._voice_event[i]):
			beds.append(sp._voice_event[i])
	beds.sort()
	t.eq(beds, [0x1d, 0x1e, 0x20], "High quality: the top three beds start (sea, coast, land)")
	var sea := -1
	for i in range(10):
		if sp._voice_event[i] == 0x20 and sp._voices[i].playing:
			sea = i
	t.eq(int(sp._voice_vol[sea]), (((60 << 8) / 100) * 32 >> 8) & 0xff,
		"the sea bed starts at FUN_004895c0's byte, not the table's 32")
	sp.overview_frame()
	var n_sea := 0
	for i in range(10):
		if sp._voice_event[i] == 0x20 and sp._voices[i].playing:
			n_sea += 1
	t.eq(n_sea, 1, "a bed already live is not started again")
	sp.census = {"near": 100, "low": 90, "water": 10, "high": 0}
	sp.overview_frame()
	sp.pump_pending()
	t.eq(int(sp._voice_vol[sea]), (((10 << 8) / 100) * 32 >> 8) & 0xff,
		"the bed's volume is re-sent every pass as the view changes (0x48aa86)")
	sp.stop_all()
	sp.high_quality = false
	sp.census = {"near": 100, "low": 40, "water": 60, "high": 0}
	sp.overview_frame()
	var any := false
	for i in range(10):
		any = any or (sp._voices[i].playing and [0x1d, 0x1e, 0x20].has(sp._voice_event[i]))
	t.check(not any, "Low quality: no beds (0x48977e)")
	sp.stop_all()
	# The shield hum.
	sp.census = {"near": 2, "water": 0, "shield": 1}
	sp.overview_frame()
	t.eq(sp.live_count(0xc3), 1, "a shielded thing in view starts the SHIELD hum")
	sp.overview_frame()
	t.eq(sp.live_count(0xc3), 1, "...once")
	sp.census = {"near": 2, "water": 0, "shield": 0}
	sp.high_quality = true
	sp.overview_frame()
	var fading := false
	for i in range(10):
		if sp._voice_event[i] == 0xc3:
			fading = sp.fade_left(i) > 0.0
	t.check(fading, "...and silenced (High: faded) once none is")
	sp.stop_all()
	# The orbit: a discovery start, global, orbiting.
	sp.census = {}
	b.sound_seed = 7
	t.check(sp.play_event(0x71, 1.0, 0.0, null, SfxPlayer.FLAG_GLOBAL, Callable(), true),
		"an orbiting start plays")
	var slot := -1
	for i in range(10):
		if sp._voice_event[i] == 0x71 and sp._voices[i].playing:
			slot = i
	var rec = sp._voice_rec[slot]
	t.check(rec != null and rec.has("orbit"), "...with an orbit on its record")
	var a0: int = int(rec["orbit"]["a"])
	var d: int = int(rec["orbit"]["d"])
	t.check(d == 1 or d == -1, "...direction +-1")
	t.eq(a0, ((0 if d == 1 else 0x400) + d * 0x3c) & 0x7ff,
		"the start sent its first point and stepped once (0x48af82)")
	sp._orbit_pass()
	var want := SoundLaw.orbit_ear(a0, SoundLaw.channel_volume(sp._voice_vol[slot]))
	var got: Vector2 = sp.slot_ear(slot)
	t.close(got.x, want.x, 1e-3, "a drawn frame plays QMixer's ear pair for the orbit point (L)")
	t.close(got.y, want.y, 1e-3, "...(R)")
	t.eq(int(rec["orbit"]["a"]), (a0 + d * 0x3c) & 0x7ff, "...and steps by 0x3c")
	sp.stop_all()
	# The planet select: the space branch, no beds, no ground rolls.
	sp.space_select = true
	sp.census = {"near": 100, "low": 40, "water": 60, "high": 0, "trees": 5}
	var r0: int = sp.space_rolls
	for i in range(256):
		sp.overview_frame()
	t.eq(sp.space_rolls - r0, 256, "planet select: one space roll per drawn frame")
	for i in range(10):
		t.check(not (sp._voices[i].playing and sp._voice_event[i] != SfxPlayer.SPACE_AMB),
			"planet select: nothing but the space whoosh starts (voice %d)" % i)
	sp.space_select = false
	sp.stop_all()
	t.root.remove_child(sp)
	sp.free()


func _fixture(name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		return {}
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	return d if d is Dictionary else {}
