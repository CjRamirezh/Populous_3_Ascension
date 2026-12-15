extends RefCounted
#
# Spell rows closed in the decode campaign (docs/inferred-audit.md, batch
# "spells I"), each held to D3DPopTB.exe through a Unicorn fixture in
# gamedata/oracle/ (tools/oracle_cases.py). run_tests.gd's test_spells1 hands
# itself in as `t`.

const PersonSpells = preload("res://sim/PersonSpells.gd")
const W = preload("res://sim/World.gd")
const SpellRange = preload("res://sim/SpellRange.gd")
const Spells = preload("res://sim/Spells.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")


func run(t) -> void:
	_swamp_land(t)
	_range_modes(t)
	_scorch_and_dust(t)
	_convert_find(t)


func _fixture(t, name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s - run tools/oracle_cases.py)" % path)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	return doc if doc is Dictionary else {}


# S1: FUN_00511400's land test (0x5114af..0x5114fd).
func _swamp_land(t) -> void:
	print("\n[spells I: the Swamp's land test, FUN_00511400]")
	var doc := _fixture(t, "swamp_land")
	if doc.is_empty():
		return
	var cases: Array = doc["cases"]
	t.check(cases.size() >= 500, "swamp_land: the fixture has its cases")
	var bad := 0
	for c in cases:
		if PersonSpells.swamp_drowns(c[2]) != (int(c[3]) == 1):
			bad += 1
			if bad <= 3:
				printerr("    swamp_land %s: engine deleted=%d" % [str(c[2]), int(c[3])])
	t.check(bad == 0, "swamp_land (FUN_00511400): %d of %d engine cases disagree with PersonSpells.swamp_drowns"
		% [bad, cases.size()])
	# The two places the old `alt > 0` reading differs, on a real World.
	var w = W.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, 0)
	# A one-cell island: its eight sea-level neighbours are coast quads.
	w.set_alt(40, 40, 300)
	var beach := 0
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if PersonSpells.swamp_cell_is_land(w.relief_byte(40 + dx, 40 + dy),
					w.terrain_class(40 + dx, 40 + dy)):
				beach += 1
	t.check(beach > 1, "a sea-level beach round land counts as LAND for the swamp (%d of 9; alt > 0 gives 1)" % beach)
	# Burning land is WATER to the swamp.
	t.check(PersonSpells.swamp_cell_is_land(0x7f, 0), "relief 0x7f on solid land is land")
	t.check(not PersonSpells.swamp_cell_is_land(0x80, 0), "a burn byte of 0x80 on solid land counts as water")
	t.check(not PersonSpells.swamp_cell_is_land(0, 1), "class 1 (open water) is water")


# S6: FUN_004c2e30's early exits (0x4c2e4a omni, 0x4c2e58 land-shaping) and
# the guard-tower third.
func _range_modes(t) -> void:
	print("\n[spells I: FUN_004c2e30's range modes]")
	var doc := _fixture(t, "spell_range_modes")
	if doc.is_empty():
		return
	var bands := SpellRange.bands_from(null)
	var cases: Array = doc["cases"]
	t.check(cases.size() >= 1000, "spell_range_modes: the fixture has its cases")
	var bad := 0
	for c in cases:
		var got := SpellRange.engine_range(int(c[6]), int(c[7]), int(c[5]), bands,
			int(c[4]) == 1, int(c[2]) == 1, int(c[3]) == 1)
		if got != int(c[8]):
			bad += 1
			if bad <= 3:
				printerr("    spell_range_modes %s: ours %d" % [str(c), got])
	t.check(bad == 0, "spell_range_modes (FUN_004c2e30): %d of %d engine cases disagree with SpellRange.engine_range"
		% [bad, cases.size()])
	t.eq(SpellRange.engine_range(2048, 7168, 0, bands, true, true, true), 0x0fffffff,
		"the omni flag beats the land-shaping phase and the tower")


# S9: the fire create's size (FUN_004a6b20: default scale 0x10, a record's
# field 2 otherwise) for Lightning's scorch and the Firestorm meteor's flame,
# and the dust puff's first rise one turn after its create.
func _scorch_and_dust(t) -> void:
	print("\n[spells I: scorch size and dust rise]")
	var doc := _fixture(t, "fire_scale")
	if not doc.is_empty():
		var MS = load("res://Main.gd")
		var bad := 0
		for c in doc["cases"]:
			var rec := int(c[0])
			if rec == 2:
				continue
			# rec 0: no record, as Lightning's scorch (0x511bec); rec 1: the
			# meteor's (1, 0, 0x20, 0, 0) at 0x5118c0.
			var scale: int = int(MS.LIGHTNING_FLAME_SIZE) if rec == 0 else int(MS.FIRESTORM_FLAME_SIZE)
			if (scale * int(c[2])) >> 4 != int(c[3]):
				bad += 1
		t.check(bad == 0, "fire_scale (FUN_004a6b20): %d cases disagree with Main's LIGHTNING/FIRESTORM_FLAME_SIZE" % bad)
	var pf := _fixture(t, "post_fire")
	if pf.is_empty():
		return
	var n := 0
	var bad2 := 0
	for c in pf["cases"]:
		var f: Array = c[2]
		if f.is_empty():
			continue
		var turns: Array = f[6]
		# Phase 1 is the create's life of 4 thinks; state 4 from the 4th.
		var z0 := int(turns[0][2])
		var r := int(turns[1][2]) - z0
		var want: Array = Spells.dust_rise_seq(z0, 4, r)
		# Phase 2 (model 4, 0x50a7a0) climbs too, and its third think deletes
		# it undrawn: 4 + 3 drawn turns, every one on the sequence.
		if turns.size() != want.size():
			bad2 += 1
		for k in range(mini(want.size(), turns.size())):
			if int(turns[k][2]) != int(want[k]):
				bad2 += 1
		n += 1
	t.check(n > 0 and bad2 == 0, "post_fire puffs (0x50a750: 0x50bd70, then 0x50a7a0): %d of %d disagree with Spells.dust_rise_seq" % [bad2, n])
	var seq: Array = Spells.dust_rise_seq(300, 4)
	t.eq(int(seq[0]), 300, "the creation turn draws the puff where it was made (no rise until the next turn)")
	t.eq(int(seq[4]), 340, "the hand-over think has risen too: z + 10 * life")
	t.eq(seq.size(), 7, "the tail is drawn 3 turns, still rising (z + 10 * 6 last)")
	t.eq(int(seq[6]), 360, "the tail's last drawn turn")


# S2: FUN_00512350's scan - a wild man on a non-solid class (FUN_00518200 == 4)
# is pushed into state 8 sub 3, the nearest other is converted, and a sulking
# owner (player +0x941 & 0x40) zeroes the life on the find instead.
func _convert_find(t) -> void:
	print("\n[spells I: Convert's find, push-out and sulk]")
	var doc := _fixture(t, "convert_find")
	if doc.is_empty():
		return
	var bad := 0
	var n := 0
	for c in doc["cases"]:
		var coast := int(c[0])
		var sulk := int(c[1]) == 1
		var w = W.new()
		for y in range(128):
			for x in range(128):
				w.set_alt(x, y, 200 if (x >= 40 and x <= coast and y >= 40 and y <= 90) else 0)
		var ppl = People.new()
		var recs: Array = []
		for wd in c[3]:
			var p: Dictionary = ppl.spawn(Person.M_PERSON_WILD, -1, int(wd[0]), int(wd[1]))
			p["px"] = int(wd[0]) * 512 + 256
			p["py"] = int(wd[1]) * 512 + 256
			p["state"] = int(wd[2])
			if int(wd[3]) == 1:
				p["flags"] = int(p["flags"]) | Person.FLAG_LOCKED
			recs.append(p)
		var sp = PersonSpells.new()
		sp.sulking = func(_o: int) -> bool: return sulk
		sp.active.append({"spell": "convert", "cx": 64, "cy": 64, "owner": 0,
			"phase": 7, "life": int(c[2]), "radius": 2, "converted": 0, "done": false})
		var ev: Array = sp.turn(w, ppl)
		var picked := -1
		for e in ev:
			if String(e.get("kind", "")) == "convert":
				picked = recs.find(e["was"])
		var ok := picked == int(c[4])
		var life_out := 0 if sp.active.is_empty() else int(sp.active[0]["life"])
		ok = ok and life_out == int(c[6])
		for i in range(recs.size()):
			var a: Array = c[5][i]
			if int(a[1]) == 3:
				var r: Dictionary = recs[i]
				ok = ok and int(r["state"]) == int(a[0]) and int(r.get("state_sub", 0)) == 3
		if not ok:
			bad += 1
			if bad <= 3:
				printerr("    convert_find %s: ours picked %d life %d" % [str(c), picked, life_out])
		n += 1
	t.check(bad == 0, "convert_find (FUN_00512350): %d of %d engine cases disagree with PersonSpells._convert_turn" % [bad, n])
