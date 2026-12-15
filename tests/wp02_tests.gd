extends RefCounted
#
# Work package WP02 (docs/gap-register.md): population dynamics — the drowning
# man's aim, a ghost in the water, spawn draws, celebration and census wiring.
# run_tests.gd's test_wp02 hands itself in as `t`.

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Souls = preload("res://sim/Souls.gd")
const MainScript = preload("res://Main.gd")
const PersonMoverO = preload("res://sim/PersonMover.gd")


func run(t) -> void:
	print("\n[WP02: population dynamics]")
	_drown_aim_oracle(t)
	_drown_aim_live(t)
	_ghost_sinks(t)
	_tutorial_brave(t)
	_draw_chain(t)
	_not_selectable(t)
	_wound_tweets(t)
	_health_bars(t)
	_area_death_runs(t)
	_celebrate_rows(t)


func _flat(h: int):
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = h
	return w


# FUN_004eec80 against the exe, every case (knockback_recovery.md §3.1).
func _drown_aim_oracle(t) -> void:
	var doc: Dictionary = t._oracle("d1_drown_aim")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var owner := int(k[0])
		var view: Array = [0, 0, 0, 0]
		if owner != 0xff:
			view = k[8][owner]
		var got: Array = People.drown_aim_core(owner, int(k[3]), int(k[4]), int(k[5]),
			int(k[6]), int(k[7]), view, int(k[1]) != 0, int(k[2]) != 0)
		var want := [int(k[9]), int(k[10]), int(k[11])]
		if int(got[0]) != want[0] or int(got[1]) != want[1] or int(got[2]) != want[2]:
			bad.append([str(k.slice(0, 8)), str(want), str(got)])
	t._oracle_verdict("d1_drown_aim", doc, bad)


# The live drift: the human's drowner drifts AWAY from the camera (up the
# screen, along the bearing); a computer player's aims at (0, 0xc000); an
# unowned one keeps his facing.
func _drown_aim_live(t) -> void:
	var w = _flat(0)
	for bearing in [0, 0x200, 0x400, 0x600, 0x123]:
		var ppl = People.new()
		var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 60, 60)
		b["facing"] = 0x300
		ppl.view_of = func(o: int) -> Array:
			return [60 * 512 + 256, 60 * 512 + 256, 0, bearing] if o == 0 else [0, 0, 0, 0]
		ppl.turn(w)
		var x0 := int(b["px"])
		var y0 := int(b["py"])
		ppl.turn(w)
		var d := Vector2(Phys.s16(int(b["px"]) - x0), Phys.s16(int(b["py"]) - y0))
		# Up the screen is the camera's forward, (sin b, cos b) in grid units.
		var fwd := Vector2(sin(bearing * TAU / 2048.0), cos(bearing * TAU / 2048.0))
		t.check(d.length() > 38.0 and d.normalized().dot(fwd) > 0.99,
			"bearing 0x%x: the drowning man drifts 40 up the screen (moved %s)" % [bearing, str(d)])
	# A computer player's view record is zero: pt = (0, 0xc000).
	var ppl2 = People.new()
	var c: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 2, 60, 60)
	c["px"] = 60 * 512 + 256
	c["py"] = 60 * 512 + 256
	var want := Phys.atan_engine(Phys.s16(0 - int(c["px"])), -Phys.s16(0xc000 - int(c["py"]))) & 0x7ff
	t.eq(ppl2.drown_aim(c), want, "a computer player's drowner aims at (0, 0xc000)")
	c["owner"] = Person.OWNER_NONE
	c["facing"] = 0x345
	t.eq(ppl2.drown_aim(c), 0x345, "an unowned drowner keeps his facing")


# FUN_004ef100's `+0x10 & 0x800` arm: a GHOST in the water is destroyed, not
# sunk — and the enter's tail still requests the cry and the splash.
func _ghost_sinks(t) -> void:
	var w = _flat(0)
	var ppl = People.new()
	var g: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 50, 50)
	g["flags2"] = int(g.get("flags2", 0)) | Person.FLAG2_GHOST
	var evs: Array = ppl.turn(w)
	var died := false
	var splash := false
	for e in evs:
		if String(e["kind"]) == "death" and e["person"] == g and bool(e.get("ghost", false)):
			died = true
		if String(e["kind"]) == "sink" and e["person"] == g:
			splash = true
	t.check(bool(g.get("dead", false)) and not ppl.list.has(g), "a ghost in the sea is destroyed")
	t.check(died, "...reported as a ghost death (the vanish, sound 0x22)")
	t.check(splash, "...and the enter's splash is still requested")
	var cry := false
	for s in ppl.sound_events:
		if int(s["id"]) == People.SND_DROWN:
			cry = true
	t.check(cry, "...and the drown cry (event 0x11)")
	# A real warrior beside him sinks as before.
	var r: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 1, 52, 50)
	ppl.turn(w)
	t.eq(int(r["state"]), Person.STATE_SINK, "a living warrior sinks")


# FUN_004d23d0's brave arm: a tutorial brave of player 0 rolls again from
# twice his LIFE (oracle wp02_tutorial_brave), and nobody else does.
func _tutorial_brave(t) -> void:
	var doc: Dictionary = t._oracle("wp02_tutorial_brave")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var owner := int(k[0])
			var tut := (int(k[1]) & 4) != 0
			var want := [int(k[5]), int(k[6]), int(k[7])]
			var got := [int(k[3]), int(k[3]), int(k[2])]
			if tut and owner == 0:
				var ppl = People.new()
				ppl.seed = int(k[2])
				var r: int = ppl.rand()
				var h := People.tutorial_brave_health(int(k[4]), r)
				got = [h, h, ppl.seed]
			if got != want:
				bad.append([str(k.slice(0, 5)), str(want), str(got)])
		t._oracle_verdict("wp02_tutorial_brave", doc, bad)
	# Live: the spawn uses it, for player 0's braves only, in a tutorial only.
	for case in [[true, 0, true], [false, 0, false], [true, 1, false]]:
		var ppl = People.new()
		ppl.tutorial = bool(case[0])
		var life: int = int(ppl.type_rec(Person.M_PERSON_BRAVE)["life"])
		var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, int(case[1]), 10, 10)
		var hi := int(b["max_health"]) >= (life * 2 * 3) / 4
		t.check(hi == bool(case[2]),
			"tutorial %s owner %d: a brave's max health %d (life %d) %s doubled"
			% [str(case[0]), int(case[1]), int(b["max_health"]), life,
			"is" if case[2] else "is not"])
		var w: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, 12, 10)
		t.check(int(w["max_health"]) <= int(ppl.type_rec(Person.M_PERSON_WARRIOR)["life"]),
			"...and a warrior never is")


# The person draw chain's last two items (unit-anim.md, implementation notes
# 4-5): the profession kit is the selector record's +5/+6, and a shaman's soul
# uses her tribe's bank only while falling.
func _draw_chain(t) -> void:
	var d = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/animations.json"))
	var sel: Dictionary = d["selectors"]
	var rows: Array = d["actions"]["rows"]
	for st in [Person.M_PERSON_BRAVE, Person.M_PERSON_WARRIOR, Person.M_PERSON_RELIGIOUS,
			Person.M_PERSON_SPY, Person.M_PERSON_SUPER_WARRIOR]:
		var aid := int(rows[0][st - 1])
		var sid := int(d["anims"][str(aid)]["selector"])
		var r: Dictionary = sel[str(sid)]
		var want := {} if int(r["kit_class"]) == 0 else {int(r["kit_class"]): 2 * int(r["kit_id"])}
		var have: Dictionary = MainScript.PROFESSION_LAYERS.get(st, {})
		t.check(have == want, "subtype %d: PROFESSION_LAYERS %s = selector %d's kit %s"
			% [st, str(have), sid, str(want)])
	# The soul: FALL only, and it agrees with which banks have tribe copies.
	var bv: Dictionary = d["bank_variant_of"]
	var bases := {}
	for k in bv:
		if bv[k] != null:
			bases[int(bv[k])] = true
	var shaman_col := Person.M_PERSON_MEDICINE_MAN - 1
	for ph in [Souls.PHASE_FALL, Souls.PHASE_LAY, Souls.PHASE_RISE, Souls.PHASE_ASCENT]:
		var row := Souls.ACTION_FALL
		if ph == Souls.PHASE_LAY:
			row = Souls.ACTION_LAY
		elif ph >= Souls.PHASE_RISE:
			row = Souls.ACTION_RISE
		var b := int(d["anims"][str(int(rows[row][shaman_col]))]["bank"])
		t.eq(MainScript._soul_tribe_banked(ph), bases.has(b),
			"soul phase %d (bank %d): tribe-banked iff FALL, and that bank has tribe copies" % [ph, b])


# `+0x10 & 0x80` (combat.md 22.6): the register-store entrants.
func _not_selectable(t) -> void:
	var w = _flat(0)
	var ppl = People.new()
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	b["selected"] = true
	ppl.turn(w)
	t.eq(int(b["state"]), Person.STATE_SINK, "a brave in the sea sinks")
	t.check((int(b["flags2"]) & Person.FLAG2_NOT_SELECTABLE) != 0,
		"...and FUN_004ef100 makes him not selectable")
	t.check(bool(b["selected"]), "...without deselecting him")
	var w2 = _flat(300)
	var ppl2 = People.new()
	var c: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	for s in [0x28, 0x2a]:
		c["selected"] = true
		ppl2.set_state(c, Person.idle_state(Person.M_PERSON_BRAVE))
		ppl2.set_state(c, s)
		t.check((int(c["flags2"]) & Person.FLAG2_NOT_SELECTABLE) != 0 and not bool(c["selected"]),
			"state 0x%x: deselected and not selectable" % s)
	ppl2.set_state(c, Person.idle_state(Person.M_PERSON_BRAVE))
	t.check((int(c["flags2"]) & Person.FLAG2_NOT_SELECTABLE) == 0, "...cleared again on the next entry")
	var a: Dictionary = ppl2.spawn(Person.M_PERSON_ANGEL, 0, 50, 50)
	t.check((int(a["flags2"]) & Person.FLAG2_NOT_SELECTABLE) != 0 \
		and (int(a["flags2"]) & Person.FLAG2_SPAWNED) == 0,
		"the angel is created not selectable, 0x800000 cleared")
	t.check(FileAccess.get_file_as_string("res://sim/Prison.gd").contains(
		"p[\"flags2\"] = int(p.get(\"flags2\", 0)) | Person.FLAG2_NOT_SELECTABLE"),
		"the prison's own enter sets it too (0x4e27b0)")


# The tweets (sdt-audio.md lifecycle): call flag 2 is a LOOP, guarded by the
# person's one-sound bit, stopped by name when he is drawn unwounded.
func _wound_tweets(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var body := src.split("func _wound_tweet(u: Dictionary, n) -> void:")[1].split("\nfunc ")[0]
	t.check(body.contains("sfx_voices.has_sound(n)") and body.contains("SfxPlayerScript.FLAG_LOOP"),
		"the tweets start as ONE looping voice behind the has-a-sound guard")
	var stop := src.split("func _wound_tweet_stop(u: Dictionary, n) -> void:")[1].split("\nfunc ")[0]
	t.check(stop.contains("stop_event(SND_TWEETS, n)"), "...and are stopped by name (0x469001)")
	var ov := src.split("func _tick_status_overlays() -> void:")[1].split("\nfunc ")[0]
	t.check(ov.contains("_wound_tweet_stop(u, n)"), "...from the overlay pass when he is no longer wounded")


# The health bars (render/HealthBars.gd): FUN_00525450's calls, case for case.
func _health_bars(t) -> void:
	var HB = load("res://render/HealthBars.gd")
	var doc: Dictionary = t._oracle("wp02_health_bar")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var g: Dictionary = HB.rects(int(k[0]), int(k[1]), 0, int(k[2]), int(k[3]))
			var calls: Array = []
			for c in k[4]:
				var row: Array = [c[0]]
				for v in c.slice(1):
					row.append(int(v))
				calls.append(row)
			# [colour, back rect, colour, left, colour, top, colour, right, colour,
			# bottom, colour, fill rect] — rects {x0, y0, x1, y1}.
			var back: Rect2i = g["back"]
			var box: Rect2i = g["box"]
			var fill: Rect2i = g["fill"]
			var ok: bool = int(calls[0][1]) == HB.COL_FILL and int(calls[2][1]) == HB.COL_LIT \
				and int(calls[4][1]) == HB.COL_LIT and int(calls[6][1]) == HB.COL_DARK \
				and int(calls[8][1]) == HB.COL_DARK
			ok = ok and calls[1].slice(1) == [back.position.x, back.position.y, back.end.x, back.end.y]
			# left column / top row / right column / bottom row of the box
			ok = ok and calls[3].slice(1) == [box.position.x, box.position.y, box.position.x, box.end.y]
			ok = ok and calls[5].slice(1) == [box.position.x, box.position.y, box.end.x, box.position.y]
			ok = ok and calls[7].slice(1) == [box.end.x - 1, box.position.y, box.end.x - 1, box.end.y - 1]
			ok = ok and calls[9].slice(1) == [box.position.x, box.end.y - 1, box.end.x, box.end.y - 1]
			var fr: Array = calls[11].slice(1)
			if fill.size.y > 0:
				ok = ok and fr == [fill.position.x, fill.position.y, fill.end.x, fill.end.y]
			else:
				ok = ok and int(fr[1]) >= int(fr[3])       # an empty (or inverted) rect
			if not ok:
				bad.append([str(k.slice(0, 4)), str(calls), str(g)])
		t._oracle_verdict("wp02_health_bar", doc, bad)
	# The 3/4-frame lift: a 40-pixel frame puts the bar's bottom 30 px up.
	var g2: Dictionary = HB.rects(100, 200, 40, 50, 100)
	t.eq((g2["box"] as Rect2i).end.y, 170, "the bar's bottom is (24*H)/32 above the feet")
	t.eq((g2["fill"] as Rect2i).size.y, 12, "half health fills 12 of 24 rows")
	# The gate (0x468e1c..0x468e5a).
	t.check(HB.shows(true, true, 0, 0, false, false, 50, 100), "own, hurt, not wounded: shown")
	t.check(not HB.shows(false, true, 0, 0, false, false, 50, 100), "...only while the key is held")
	t.check(not HB.shows(true, true, 1, 0, false, false, 50, 100), "...only the local player's")
	t.check(not HB.shows(true, true, 0, 0, true, false, 20, 100), "...not the wounded (they get the lights)")
	t.check(not HB.shows(true, true, 0, 0, false, true, 50, 100), "...not a ghost")
	t.check(not HB.shows(true, true, 0, 0, false, false, 100, 100), "...not at full health")
	# The apostrophe's rows 92/93 are CHEAT rows (flags 2): events 0x64 / 0x65
	# only with the cheat bit (sim/CheatKeys.gd; tests/cheat_keys_tests.gd).
	var CK = preload("res://sim/CheatKeys.gd")
	var none := func(n: String) -> bool: return CK.callback(n, 0)
	var ap: int = CK.scancode_of(KEY_APOSTROPHE)
	t.eq(CK.lookup(ap, 0, CK.EDGE_PRESS, true, none), CK.EV_BARS_ON,
		"the apostrophe holds them (action 0x64 on press, cheats on)")
	t.eq(CK.lookup(ap, 3, CK.EDGE_RELEASE, true, none), CK.EV_BARS_OFF,
		"...0x65 on release with any modifiers")
	t.eq(CK.lookup(ap, 0, CK.EDGE_PRESS, false, none), 0, "...and nothing without cheats")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("CheatKeys.EV_BARS_ON:") and src.contains("_set_health_bars(false)"),
		"Main applies them")


# State 31 (FUN_004d8fc0 / FUN_004d9080): the burning person RUNS.
func _area_death_runs(t) -> void:
	var w = _flat(300)
	var ppl = People.new()
	ppl._world = w
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 60, 60)
	b["px"] = 60 * 512 + 256
	b["py"] = 60 * 512 + 256
	t.check(ppl.enter_area_death(b), "a brave enters state 31")
	t.eq(String(b.get("fanim", "")), "flee", "...in the FLEE run (row 25, word[0x5a6f12 + 2*subtype])")
	var x0 := int(b["px"])
	var y0 := int(b["py"])
	ppl.turn(w)
	var d := Vector2(Phys.s16(int(b["px"]) - x0), Phys.s16(int(b["py"]) - y0)).length()
	t.check(d > 20.0, "...and runs along his heading at speed 0x6e (moved %.0f)" % d)
	ppl.set_state(b, Person.idle_state(Person.M_PERSON_BRAVE))
	t.check((int(b["flags"]) & PersonMoverO.F_ANGLE) == 0, "leaving 31 drops the angle mode")


# The celebration's enter pose (0x4e0b82..0x4e0bd0).
func _celebrate_rows(t) -> void:
	var C = load("res://sim/Celebration.gd")
	t.eq(C.stand_row_name({}), "stand", "row 0 STAND")
	t.eq(C.stand_row_name({"carrying": 100}), "stand_wood", "row 4 with wood still carried")
	t.eq(C.stand_row_name({"thrown": true, "airborne": true}), "fly", "row 12 while airborne")
	t.eq(C.stand_row_name({"thrown": true}), "roll", "row 2 under physics on the ground")
