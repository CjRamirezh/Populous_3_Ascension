extends RefCounted
#
# DEATH AND THE SPIRIT, the Ascension look (OURS; Settings.death_vfx,
# render/vfx/SpiritVfx.gd, docs/ascension/README.md "Death and the spirit").
# run_tests.gd's test_death_vfx hands itself in as `t`.
#
# Through the real code: the look key and its Options row; the clock SpiritVfx
# reads off a soul against the soul's own think (sim/Souls.gd), turn by turn,
# on land and in water; that adopting and drawing a soul changes nothing the
# sim keeps (phase, timer, z, events - the same 500 turns with and without the
# look); the body handed back to the brave's real renderer plays the death
# clip and is drawn as a model; the flip back to "original" returns the sprite;
# and Main's hooks (Faithful keeps the hand-off to the soul's sprites).

const PopWorld = preload("res://sim/World.gd")
const Souls = preload("res://sim/Souls.gd")
const Person = preload("res://sim/Person.gd")
const SpiritVfx = preload("res://render/vfx/SpiritVfx.gd")
const UnitModels = preload("res://render/UnitModels.gd")
const UnitSprite = preload("res://render/UnitSprite.gd")
const UnitAnimation = preload("res://render/UnitAnimation.gd")
const Settings = preload("res://Settings.gd")
const LookRows = preload("res://ui/LookRows.gd")


func run(t) -> void:
	print("\n[death vfx]")
	_key(t)
	_clock(t)
	_sim_untouched(t)
	_renderer(t)
	_main_hooks(t)


func _key(t) -> void:
	var k := "death_vfx"
	var s = Settings.new()
	t.eq(s.get(k), "spirit", "death_vfx: spirit is the Ascension default")
	t.eq(Settings.DEATH_VFX_CHOICES, ["original", "spirit", "light"], "...its choices")
	t.check(k in Settings.look_keys(), "death_vfx is a look key")
	s.apply_preset("faithful")
	t.eq(s.get(k), "original", "the faithful preset hands a death to the original's soul sprites")
	s.set_look("ascension")
	t.eq(s.get(k), "spirit", "flipping back restores the Ascension value")
	s.set_look("faithful")
	t.eq(s.get(k), "original", "...and the live toggle flips it again")
	for v in Settings.DEATH_VFX_CHOICES:
		t.check(s.set_look_value(k, v), "the row can set %s" % v)
		t.eq(s.get(k), v, "...and it sticks")
	var row: Dictionary = LookRows.row_for(k)
	t.check(not row.is_empty(), "an Options row exists for death_vfx")
	if not row.is_empty():
		t.eq(row["group"], "Effects", "...in the Effects group")
		t.eq(row["choices"], ["spirit", "light", "original"], "...offering Spirit, Light only and Original")
	t.check(SpiritVfx.uses("spirit") and SpiritVfx.uses("light") and not SpiritVfx.uses("original"),
		"only the Ascension values take a death from the sprites")
	t.check(SpiritVfx.draws_figure("spirit") and not SpiritVfx.draws_figure("light"),
		"only \"spirit\" draws the spectral figure")


# elapsed_turns, read off the soul's phase and timer after every think, is the
# number of thinks run; the land ascent starts at FALL+LAY+RISE (135 turns) on
# the first turn z has moved; the spirit's envelope opens before it and closes
# by the top.
func _clock(t) -> void:
	for wet in [false, true]:
		var so := Souls.new()
		var s: Dictionary = so.on_death({"subtype": Person.M_PERSON_BRAVE, "owner": 1,
			"gx": 5, "gy": 6, "z": -64 if wet else 0}, wet)
		var start := int(s["phase"])
		var bad := []
		var asc_first := -1
		t.close(SpiritVfx.elapsed_turns(int(s["phase"]), int(s["timer"]), bool(s["enter"]), start, 0.0),
			0.0, 1e-6, "%s: no turn has run at the death" % ("water" if wet else "land"))
		for turn in range(1, 200):
			so.turn(Callable(), Callable())
			var ph := int(s["phase"])
			if ph >= Souls.PHASE_WAIT:
				break
			var e := SpiritVfx.elapsed_turns(ph, int(s["timer"]), bool(s["enter"]), start, 0.0)
			if absf(e - float(turn)) > 1e-6:
				bad.append([turn, ph, int(s["timer"]), e])
			if asc_first < 0 and ph == Souls.PHASE_ASCENT and not bool(s["enter"]):
				asc_first = turn
		t.eq(bad, [], "%s: elapsed_turns counts the soul's own thinks" % ("water" if wet else "land"))
		if not wet:
			t.eq(asc_first, SpiritVfx.ascent_start_land() + 1,
				"land: the first ascent think is turn 136 (4 + 128 + 3, then one step)")
	var a0 := float(SpiritVfx.ascent_start_land())
	t.eq(SpiritVfx.ascent_start_land(), 135, "the land ascent starts 135 turns after the death")
	t.close(SpiritVfx.spirit_alpha(a0 - 30.0, false), 0.0, 1e-6, "no spirit while the body lies")
	t.check(SpiritVfx.spirit_alpha(a0 - 5.0, false) > 0.5, "it is leaving the body in the last LAY turns")
	t.close(SpiritVfx.spirit_alpha(a0 + 5.0, false), 1.0, 1e-6, "whole early in the ascent")
	t.close(SpiritVfx.spirit_alpha(a0 + 32.0, false), 0.0, 1e-6, "gone at the top of the ascent")
	t.check(SpiritVfx.spirit_alpha(a0 + 25.0, false) < 0.6, "...fading over the top 40%")
	t.close(SpiritVfx.spirit_alpha(0.0, true), 0.0, 1e-6, "water: fades in from nothing")
	t.close(SpiritVfx.spirit_alpha(10.0, true), 1.0, 1e-6, "...over its first six turns")


func _fake_world() -> PopWorld:
	var w := PopWorld.new()
	for i in range(w.alt.size()):
		w.alt[i] = 200
	return w


func _sprite(anim) -> Node3D:
	var us = UnitSprite.new()
	us._anim = anim
	us.bank = 6
	us.height = 0.5
	return us


# The same deaths run twice, once drawn by SpiritVfx: every soul's phase,
# timer, z and every event agree, turn for turn. SpiritVfx only ever ADDS the
# soul's "asc" key; the sim reads none of it.
func _sim_untouched(t) -> void:
	var um = UnitModels.new()
	if not um.load_unit("brave"):
		t.check(false, "the brave renderer loads")
		um.free()
		return
	var anim = UnitAnimation.new()
	anim.load_animations()
	var w := _fake_world()
	var runs := []
	for drawn in [false, true]:
		var so := Souls.new()
		var fx: Node3D = SpiritVfx.new()
		fx.mode = "spirit"
		var nodes := []
		var trace := []
		for k in range(3):
			var wet := k == 2
			var p := {"subtype": Person.M_PERSON_BRAVE, "kind": "brave", "owner": k,
				"gx": 10 + k, "gy": 12, "fx": 10.25 + k, "fy": 12.5, "z": -48 if wet else 0,
				"drawn": 512 * k}
			var s: Dictionary = so.on_death(p, wet)
			var n = _sprite(anim)
			nodes.append(n)
			s["node"] = n
			if drawn:
				t.check(fx.adopt(s, p, [um], wet), "a brave's death is adopted (%d)" % k)
		for turn in range(500):
			var ev: Array = so.turn(Callable(), Callable())
			var row := []
			for s in so.list:
				row.append([int(s["phase"]), int(s["timer"]), int(s["z"]), bool(s["enter"])])
			for e in ev:
				row.append(String(e["kind"]))
			trace.append(row)
			if drawn:
				for f in [0.0, 0.5]:
					var feed: Array = fx.frame(so.list, w, f, [um], [])
					um.update(feed, f)
		runs.append(trace)
		for n in nodes:
			um.forget(n)
			n.free()
		fx.free()
	t.eq(runs[0].size(), 500, "500 turns ran")
	var first_diff := -1
	for i in range(runs[0].size()):
		if str(runs[0][i]) != str(runs[1][i]):
			first_diff = i
			break
	t.eq(first_diff, -1, "the soul's phases, timers, z and events are identical with the spirit drawn")
	um.free()


# Through the brave's real renderer: during LAY the body is a model instance
# on the death clip's last pose, the sprite's art is hidden; during the ascent
# a spectral figure and the light are drawn and the body has sunk; a drowned
# soul has no body; the flip to "original" hands everything back.
func _renderer(t) -> void:
	var um = UnitModels.new()
	if not um.load_unit("brave"):
		um.free()
		return
	var anim = UnitAnimation.new()
	anim.load_animations()
	var w := _fake_world()
	var so := Souls.new()
	var fx: Node3D = SpiritVfx.new()
	fx.mode = "spirit"
	fx.varied = false        # the older single fall; the varied picks are tests/death_clips_tests.gd's
	var p := {"subtype": Person.M_PERSON_BRAVE, "kind": "brave", "owner": 1,
		"gx": 20, "gy": 21, "fx": 20.0, "fy": 21.0, "drawn": 0}
	var s: Dictionary = so.on_death(p, false)
	var n = _sprite(anim)
	s["node"] = n
	t.check(fx.adopt(s, p, [um], false), "the death is adopted")
	var a: Dictionary = s["asc"]
	t.check(a["corpse"] != null, "a land death keeps a body")
	t.eq(int(a["corpse"]["model_bank"]), 38, "...drawn on the brave's FALL bank (its death clip)")
	var death: Dictionary = um.clips["death"]
	var feed: Array = []
	# THE FALL TAKES THE ORIGINAL'S TIME: the body's death clip spans the soul's
	# FALL phase (4 game turns of 83 ms = 0.33 s, 0x5029f9), not the clip's baked
	# length (the Mixamo death is 4.5 s) and not at 20 turns a second (a turn is
	# 83 ms; that stale rate made it 5.5 s of play).
	t.eq(SpiritVfx.die_turns(), float(Souls.PHASE_TURNS[Souls.PHASE_FALL]), "the death clip spans the FALL phase")
	t.close(float(a["die_turns"]), 4.0, 1e-6, "...4 turns on the soul")
	t.check(float(a["die_turns"]) * 0.083 < 0.5, "...under half a second of play (%.2f s)" % (float(a["die_turns"]) * 0.083))
	var c0: Dictionary = a["corpse"]
	fx.frame(so.list, w, 0.0, [um], [])
	t.close(float(c0["model_phase"]), 0.0, 1e-6, "the body starts the clip standing on the death turn")
	for turn in range(2):
		so.turn(Callable(), Callable())
	fx.frame(so.list, w, 0.0, [um], [])
	t.check(float(c0["model_phase"]) > 0.3 and float(c0["model_phase"]) < 0.8, "...is mid-fall two turns in (%.2f)" % float(c0["model_phase"]))
	for turn in range(2):
		so.turn(Callable(), Callable())
	fx.frame(so.list, w, 0.0, [um], [])
	t.close(float(c0["model_phase"]), 1.0, 1e-6, "...and on the ground when LAY begins, four turns in")
	t.eq(int(s["phase"]), Souls.PHASE_LAY, "(the soul is in LAY)")
	for turn in range(56):
		so.turn(Callable(), Callable())
	feed = fx.frame(so.list, w, 0.0, [um], [])
	t.eq(feed.size(), 1, "the body is fed to the renderer while it lies")
	um.update(feed, 0.0)
	t.eq(um.drawn, 1, "...and drawn as a model")
	t.check(n.art_hidden, "...with the sprite's art hidden")
	for turn in range(100):
		so.turn(Callable(), Callable())
	t.eq(int(s["phase"]), Souls.PHASE_ASCENT, "160 turns in, the soul ascends")
	feed = fx.frame(so.list, w, 0.0, [um], [])
	um.update(feed, 0.0)
	var last := int(death["row"]) + int(death["frames"]) - 1
	t.eq(int(um._buf[12]), last, "the body holds the death clip's last pose")
	t.eq(fx.spirits_drawn, 1, "one spectral figure rises")
	t.eq(fx.fx_drawn, SpiritVfx.FX_PER, "...with its shaft, pool and motes")
	var ground := 200.0 / float(PopWorld.MAX_ALT) * 4.0
	t.check(n.position.y < ground - 0.01, "the body has begun to sink (%.3f < %.3f)" % [n.position.y, ground])
	fx.mode = "light"
	feed = fx.frame(so.list, w, 0.0, [um], [])
	t.eq(fx.spirits_drawn, 0, "\"light\" draws no figure")
	t.check(fx.fx_drawn > 0, "...but keeps the light")
	fx.mode = "original"
	feed = fx.frame(so.list, w, 0.0, [um], [])
	t.check(feed.is_empty() and not s.has("asc"), "\"original\" hands the soul back")
	t.check(not n.art_hidden, "...and the sprite's art returns")
	# A drowned soul: no body, the sprite's art hidden, a spirit from the water.
	fx.mode = "spirit"
	var so2 := Souls.new()
	var p2 := {"subtype": Person.M_PERSON_BRAVE, "kind": "brave", "owner": 0,
		"gx": 30, "gy": 31, "z": -80}
	var s2: Dictionary = so2.on_death(p2, true)
	var n2 = _sprite(anim)
	s2["node"] = n2
	t.check(fx.adopt(s2, p2, [um], true), "a drowning is adopted")
	t.check(s2["asc"]["corpse"] == null, "...with no body")
	t.check(n2.art_hidden, "...and no sprite")
	for turn in range(8):
		so2.turn(Callable(), Callable())
	fx.frame(so2.list, w, 0.0, [um], [])
	t.eq(fx.spirits_drawn, 1, "...its spirit rises from the water")
	# A person no renderer draws keeps the original's soul.
	var p3 := {"subtype": Person.M_PERSON_BRAVE, "kind": "brave", "owner": 0, "gx": 1, "gy": 1}
	var s3: Dictionary = so2.on_death(p3, false)
	var n3 = _sprite(anim)
	s3["node"] = n3
	t.check(not fx.adopt(s3, p3, [], false) and not s3.has("asc"), "no renderer: not adopted")
	for x in [n, n2, n3]:
		um.forget(x)
		x.free()
	fx.free()
	um.free()


func _main_hooks(t) -> void:
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var died: String = t._func_body(src, "_person_died")
	var at := died.find("if not _spirit_adopt(s, p, wet):")
	t.check(at >= 0 and died.find("r.forget(s[\"node\"])") > at,
		"a death not taken by the look is handed to the soul's sprites at once, as before")
	var ad: String = t._func_body(src, "_spirit_adopt")
	t.check(ad.contains("SpiritVfx.uses(_summon_v(\"death_vfx\"))") and ad.contains("flat_world")
		and ad.contains("\"meshy\""), "the look is on only under death_vfx spirit/light, 3D people, flat world")
	var umf: String = t._func_body(src, "_unit_models_frame")
	t.check(umf.contains("spirit_vfx.frame(souls.list, world, frac, rs, units)")
		and umf.contains("r.update(feed, frac)"), "the bodies reach the renderers each frame")
	t.check(umf.contains("spirit_vfx.release_all("), "3D people off hands every soul back")
	var ts: String = t._func_body(src, "_tick_souls")
	t.check(ts.contains("if s.has(\"asc\"):"), "_tick_souls leaves an adopted soul to SpiritVfx")
	# draw only: nothing in SpiritVfx writes a soul's sim keys
	var code := FileAccess.get_file_as_string("res://render/vfx/SpiritVfx.gd")
	for key in ["phase", "timer", "z", "enter", "gone", "wood"]:
		t.check(not code.contains("s[\"%s\"] =" % key), "SpiritVfx never writes s[\"%s\"]" % key)
