extends RefCounted
#
# A dead shaman, end to end: every way she can die reaches the engine's one
# death routine (FUN_004d5cf0: the soul, then the destroy FUN_004d4b50 that
# clears player[+0x89d] at 0x4d4cde), her soul drives the respawn countdown,
# and the panel portrait shows NO figure while player[+0x89d] is 0
# (0x49fe70: `test esi, esi ; je 0x4a0025` at 0x49ff50 skips the figure call).
# run_tests.gd's test_dead_shaman hands itself in as `t`.

const PopWorld = preload("res://sim/World.gd")
const SHAMAN := 7


func run(t) -> void:
	print("\n[dead shaman: every death raises her soul; the portrait empties]")
	var People = load("res://sim/People.gd")
	var Person = load("res://sim/Person.gd")
	for cause in ["damage", "drown", "swamp", "area_death", "zapped", "stunned",
			"scatter"]:
		_cause(t, People, Person, cause)
	_main_death(t, Person)
	_site_light_gate(t)
	_portrait(t)
	_omni_panel(t)


func _flat(h: int):
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = h
	return w


# One cause, through the sim: the shaman must leave the roster through a
# "death" event flagged `shaman` (People._die / enter_area_death) — never by a
# bare remove() and never by sticking in a state with health < 1.
func _cause(t, People, Person, cause: String) -> void:
	var w = _flat(400)
	var ppl = People.new()
	var sh: Dictionary = ppl.spawn(SHAMAN, 0, 40, 40)
	match cause:
		"damage":
			# Melee, Blast, Lightning, Firestorm, a fall: all go through damage().
			ppl.damage(sh, int(sh["health"]) + 1, 1)
		"drown":
			for dy in range(-2, 3):
				for dx in range(-2, 3):
					w.set_alt(40 + dx, 40 + dy, 0)
		"swamp":
			ppl.set_state(sh, Person.STATE_SWAMPED)
		"area_death":
			# An ENEMY area effect (the caster's own shaman is exempt).
			ppl.notify(3, 40, 40, 1, 1)
		"zapped":
			ppl.set_state(sh, Person.STATE_ZAPPED)
		"stunned", "scatter":
			# Swarm's sting / a shockwave knock her into state 26 (or 0x2b), and
			# the damage that empties her health lands in that state: its flags
			# byte has bit 0 clear, so the health check still runs (0x4d3b21).
			ppl.set_state(sh, Person.STATE_STUNNED if cause == "stunned"
				else Person.STATE_SCATTER)
			sh["state_timer"] = 64
			ppl.damage(sh, int(sh["health"]) + 1, 1)
	var died := -1
	var flagged := false
	for turn in range(400):
		for e in ppl.turn(w):
			if String(e.kind) == "death" and e.person == sh:
				died = turn
				flagged = bool(e.get("shaman", false))
		if died >= 0:
			break
	t.check(died >= 0, "%s: the shaman's death reaches the death event" % cause)
	t.check(flagged, "%s: ...flagged as the shaman's" % cause)
	t.check(bool(sh.get("dead", false)) and not ppl.list.has(sh),
		"%s: ...and she is off the roster (FUN_004d4b50)" % cause)


# Main's half: the death event raises her soul, the countdown reads it, the unit
# is gone, and nothing that held her (cast pose, selection) still drives the
# sprite the soul now owns.
func _main_death(t, Person) -> void:
	var Souls = load("res://sim/Souls.gd")
	var m = load("res://Main.gd").new()
	m.world = _flat(400)
	m.souls = Souls.new()
	var p := {"subtype": SHAMAN, "owner": 0, "gx": 30, "gy": 30, "kind": "shaman",
		"flags2": 0, "selected": true, "node": null}
	m.units = [p]
	m.selected_unit = p
	m._cast_pose = {"shaman": p, "left": 3, "time": 0.0}
	t.check(m._player_shaman() == p, "alive: the portrait's lookup finds her")
	t.eq(m._shaman_respawn_turns(0), -1, "alive: no countdown")
	m._person_died(p, 1)
	t.eq(m.souls.list.size(), 1, "her death raises one soul")
	t.eq(int(m.souls.list[0]["reinc_owner"]), 0, "...that will re-place her for tribe 0")
	t.eq(m._shaman_respawn_turns(0), 4 + 128 + 3 + 32 + 300,
		"the countdown starts at the whole soul (467 turns)")
	t.check(m._player_shaman() == null, "the unit is gone: player[+0x89d] reads 0")
	t.check(m._cast_pose == null,
		"a cast pose still holding her is dropped (it would stand her soul back up)")
	t.check(m.selected_unit == null, "...and so is the selection")
	# Phase by phase the countdown stays defined until she returns.
	var alive := func(_o: int) -> bool: return false
	var site_of := func(_o: int) -> Vector2i: return Vector2i(10, 10)
	var last: int = m._shaman_respawn_turns(0)
	var back := false
	for turn in range(470):
		for e in m.souls.turn(alive, site_of):
			if String(e.kind) == "reincarnate":
				back = true
		if back:
			break
		var now: int = m._shaman_respawn_turns(0)
		if now < 0 or now > last:
			t.check(false, "countdown broke at soul turn %d (%d after %d)" % [turn, now, last])
			break
		last = now
	t.check(back, "the soul re-places her")
	t.check(last <= 1, "...as the countdown reaches zero (last %d)" % last)
	m.free()


# The respawn rite (the site light, effect 7/8 at the site) is lit only while
# the tribe still has a population: `cmp [player+0x91d], 0 ; je` at 0x502d30,
# the count FUN_004ecac0 rebuilds every turn (zeroed 0x4ecbac, incremented
# 0x4ecdb5). A tribe with nobody left gets no rite.
func _site_light_gate(t) -> void:
	var Souls = load("res://sim/Souls.gd")
	var alive := func(_o: int) -> bool: return false
	var site_of := func(_o: int) -> Vector2i: return Vector2i(10, 10)
	for pop in [0, 3]:
		var s = Souls.new()
		s.population = func(_o: int) -> int: return pop
		s.on_death({"subtype": SHAMAN, "owner": 0, "gx": 30, "gy": 30, "z": 0,
			"flags2": 0}, false)
		var lit := 0
		for _turn in range(470):
			for e in s.turn(alive, site_of):
				if String(e.kind) == "site_light":
					lit += 1
		if pop == 0:
			t.eq(lit, 0, "population 0 (player[+0x91d]): no site light, no respawn rite")
		else:
			t.eq(lit, 1, "population %d: the site lights once" % pop)


# The box: no figure while there is no shaman — neither her last frame nor the
# static fallback — and the figure comes back with her.
func _portrait(t) -> void:
	var panel: Control = load("res://ui/SidePanel.tscn").instantiate()
	t.root.add_child(panel)
	panel._rebuild()
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	var tex := ImageTexture.create_from_image(img)
	panel.set_portrait(tex)
	panel.set_portrait_frame([{"texture": tex, "x": -2, "y": -4, "w": 4, "h": 4,
		"flip_h": false, "flip_v": false, "half_alpha": false}])
	panel.set_portrait_status(true, false, 0)
	t.check(panel.portrait_has_figure(), "with a shaman the box draws her")
	panel.set_portrait_status(false, false, 0)
	t.check(not panel.portrait_has_figure(), "no shaman: no figure (0x49ff50)")
	panel.set_portrait_frame([])
	t.check(not panel.portrait_has_figure(),
		"...and the static fallback does not stand in for her")
	t.check(not panel._portrait.visible, "the fallback TextureRect is hidden")
	panel.set_portrait_status(true, false, 0)
	t.check(panel.portrait_has_figure(), "she returns: the figure returns")
	panel.queue_free()

	# Main's push: with no shaman it drops the last frame it sent.
	var m = load("res://Main.gd").new()
	m.panel = load("res://ui/SidePanel.tscn").instantiate()
	t.root.add_child(m.panel)
	m.panel._rebuild()
	m.units = []
	m.panel.set_portrait_frame([{"texture": tex, "x": 0, "y": 0, "w": 4, "h": 4,
		"flip_h": false, "flip_v": false, "half_alpha": false}])
	m._portrait_node_id = 12345            # as if a frame had been pushed
	m._refresh_portrait()
	t.check(m.panel._portrait_frame.is_empty(), "Main clears the pushed frame when she is gone")
	t.check(not m.panel.portrait_has_figure(), "...and the box is empty")
	m.panel.queue_free()
	m.free()


# SHAMAN_OMNI (header +0x62 bit 1 -> player[+0x93f] & 8, levl2025): the
# shared subtype-7 update 0x4a1170 sets visible = enabled = 0 on BOTH the
# portrait (element 1) and the health gauge (element 2), so neither frame,
# box, gauge nor hit area is drawn (retail L25: the row under the tabs holds
# only the globe, the "?" and the gems). It survives a layout rebuild.
func _omni_panel(t) -> void:
	var panel: Control = load("res://ui/SidePanel.tscn").instantiate()
	t.root.add_child(panel)
	panel._rebuild()
	panel.set_shaman_health(100, 200)
	t.check(panel.shaman_elements_visible(), "normal level: portrait and gauge drawn")
	panel.set_portrait_hidden(true)
	t.check(not panel.shaman_elements_visible(),
		"SHAMAN_OMNI: portrait and health hidden (0x4a119d, +0x10 = 0)")
	t.check(not panel._portrait_hit.visible, "...and the portrait takes no clicks")
	t.check(not panel._hp_fill.visible, "...and the gauge fill is not drawn")
	panel.set_shaman_health(150, 200)
	t.check(not panel._hp_fill.visible, "a health push does not bring the gauge back")
	panel._rebuild()
	t.check(not panel.shaman_elements_visible(), "a layout rebuild keeps them hidden")
	panel.set_portrait_hidden(false)
	t.check(panel.shaman_elements_visible(), "cleared: both come back")
	panel.queue_free()
