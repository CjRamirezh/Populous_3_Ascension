extends RefCounted
# The Ascension edition's solar system (OURS, ui/PlanetSelectAscension.gd)
# over the decoded planet select (ui/PlanetSelect.gd). Runs from the live tree
# (run_tests.gd _finish), like eye_click: the screen needs a viewport.
#
# What must hold:
#  - Faithful is untouched: with no `asc_wanted` predicate the decoded screen
#    draws its own sky and scene and no Ascension node exists; the faithful
#    look preset names the original screen and the Look row offers it.
#  - The Ascension set builds one planet per level body and one ring node per
#    host ring, and every level's textures load.
#  - Selection maps to the right level: the halo lights exactly the selected
#    body, the selected ring carries the comet head, and a stud click on the
#    bar with the Ascension screen showing selects that stud's level.
#  - The swap is live both ways (the look toggle flips it mid-screen).

const PS := preload("res://ui/PlanetSelect.gd")
const ASC := preload("res://ui/PlanetSelectAscension.gd")
const Campaign := preload("res://sim/Campaign.gd")
const Settings := preload("res://Settings.gd")
const LookRows := preload("res://ui/LookRows.gd")


func run(t) -> void:
	var tree: SceneTree = Engine.get_main_loop()
	var root: Window = tree.root
	var keep := root.size
	root.size = Vector2i(1280, 720)

	# --- registry ---------------------------------------------------------
	t.eq(Settings.LOOK_FAITHFUL.get("planet_screen", ""), "original",
		"asc planets: the faithful look preset names the original screen")
	var row := {}
	for r in LookRows.ROWS:
		if r["key"] == "planet_screen":
			row = r
	t.check(not row.is_empty(), "asc planets: a Look row exists for planet_screen")
	if not row.is_empty():
		t.check("original" in row["choices"] and "ascension" in row["choices"],
			"asc planets: the Look row offers original and ascension")
	t.eq(Settings.new().planet_screen, "ascension", "asc planets: the key defaults to ascension")

	# A campaign that has won levels 1..4 and stands at 5.
	var c = Campaign.new()
	c.completed = 0
	for lv in range(1, 5):
		c.completed |= 1 << lv
	c.opened |= 1 << 5
	var cl := CanvasLayer.new()
	cl.layer = 120
	root.add_child(cl)
	var ps = PS.new()
	ps.campaign = c
	ps.d3d_look = true
	cl.add_child(ps)
	if not ps.have_data():
		t.check(false, "asc planets: plsdata.json loads")
		cl.free()
		root.size = keep
		return
	ps.open(5)

	# --- Faithful: no predicate, the decoded screen draws ------------------
	ps.step(1.0 / 60.0)
	t.check(ps.asc == null, "asc planets: no Ascension node without the predicate")
	for n in ["_sky", "_scene"]:
		var ctl: Control = ps.get(n)
		if ctl != null:
			t.check(ctl.visible, "asc planets: the faithful %s stays visible" % n)
	ps.asc_wanted = func() -> bool: return false
	ps.step(1.0 / 60.0)
	t.check(ps.asc == null, "asc planets: a false predicate shows no Ascension node")

	# --- Ascension: the set builds ------------------------------------------
	ps.asc_wanted = func() -> bool: return true
	ps.step(1.0 / 60.0)
	var asc = ps.asc
	t.check(asc != null, "asc planets: a true predicate builds the Ascension screen")
	if asc == null:
		cl.free()
		root.size = keep
		return
	var level_bodies := 0
	for i in range(ps.bodies.size()):
		if i != ps.sun:
			level_bodies += 1
	t.eq(asc.built_bodies, level_bodies, "asc planets: one planet per level body")
	t.eq(asc.built_bodies, 24, "asc planets: 24 planets built")
	t.eq(asc._ring_nodes.size(), ps.rings.size(), "asc planets: one ring node per host ring")
	for n in ["_sky", "_scene"]:
		var ctl: Control = ps.get(n)
		if ctl != null:
			t.check(not ctl.visible, "asc planets: the faithful %s is hidden under Ascension" % n)
	var missing := []
	for lv in range(1, 26):
		var d: Dictionary = ASC.level_data(lv)
		for k in ["alt", "shelf", "ground", "deep", "shallow", "atmo"]:
			if not d.has(k):
				missing.append("%d:%s" % [lv, k])
	t.check(missing.is_empty(), "asc planets: every level's textures load (missing %s)" % [missing])

	# --- selection -----------------------------------------------------------
	for lv in [2, 4, 5]:
		ps.select_level(lv)
		ps.step(1.0 / 60.0)
		t.eq(ps.selected_level(), lv, "asc planets: select_level(%d) selects it" % lv)
		var lit := []
		for i in range(asc.halo_sel.size()):
			if asc.halo_sel[i] > 0.5:
				lit.append(i)
		t.eq(lit, [ps.sel], "asc planets: level %d - the halo lights only its body" % lv)
		t.eq(int(ps.bodies[ps.sel]["level"]), lv, "asc planets: the halo's body is level %d" % lv)
		var heads := []
		for k in range(asc.ring_head.size()):
			if asc.ring_head[k] >= 0.0:
				heads.append(k)
		var want_ring := int(ps.bodies[ps.sel].get("ring", -1))
		t.eq(heads, [want_ring], "asc planets: level %d - only its ring carries the comet head" % lv)

	# A stud click on the bar, with the Ascension screen showing.
	ps.select_level(5)
	ps.step(1.0 / 60.0)
	var r: Rect2i = ps.slot_rect(1)             # level 2's stud
	var p: Vector2 = ps.design_xform() * Vector2(r.get_center())
	var b := InputEventMouseButton.new()
	b.button_index = MOUSE_BUTTON_LEFT
	b.pressed = true
	b.position = p
	b.global_position = p
	root.push_input(b)
	t.eq(ps.selected_level(), 2, "asc planets: a click on level 2's stud selects it under Ascension")
	var up := InputEventMouseButton.new()
	up.button_index = MOUSE_BUTTON_LEFT
	up.pressed = false
	up.position = p
	up.global_position = p
	root.push_input(up)

	# --- the three sub-looks (Settings.solar_*), registry and live switch -----
	var fresh = Settings.new()
	for k in ["solar_sun", "solar_sky", "solar_planets"]:
		var lr := {}
		for rr in LookRows.ROWS:
			if rr["key"] == k:
				lr = rr
		t.check(not lr.is_empty(), "asc planets: a Look row exists for %s" % k)
		t.check(Settings.LOOK_FAITHFUL.has(k), "asc planets: %s is a look key" % k)
		t.eq(fresh.get(k), Settings.SOLAR_KEYS[k][0], "asc planets: %s defaults to the new look" % k)
	# The default look (no asc_look predicate): every switch on the new look.
	t.eq(asc.applied, {"fiery": 1.0, "cool": 1.0, "map_albedo": 1.0},
		"asc planets: the default pushes fiery sun, cool sky, own-map planets")
	t.eq(asc.ring_colour[0], Color("6FA8C8") if int(ps.rings[0]["state"]) == 0 else Color("B8E0F0"),
		"asc planets: cool rings wear the steel/ice colours")
	var lk := {"sun": "plasma", "sky": "nebula", "planets": "terrain"}
	ps.asc_look = func() -> Dictionary: return lk
	ps.step(1.0 / 60.0)
	t.eq(asc.applied, {"fiery": 0.0, "cool": 0.0, "map_albedo": 0.0},
		"asc planets: flipping every sub-look applies live, no rebuild")
	t.eq(asc.ring_colour[0], ASC.RING_COLOUR[int(ps.rings[0]["state"])],
		"asc planets: the nebula look restores the first ring colours")
	t.check(ps.asc == asc, "asc planets: the sub-look flip kept the same scene")
	lk = {"sun": "fiery", "sky": "cool", "planets": "map"}
	ps.asc_look = func() -> Dictionary: return lk
	ps.step(1.0 / 60.0)
	t.eq(asc.applied["map_albedo"], 1.0, "asc planets: and back")
	# Stars: mostly cool white, about one in five warm white, a few orange.
	var counts := {}
	for i in range(1000):
		var sc: Color = ASC.star_colour((float(i) + 0.5) / 1000.0, true)
		counts[sc.to_html(false)] = counts.get(sc.to_html(false), 0) + 1
	t.eq(counts.get("dce6ff", 0), 760, "asc planets: 76% cool-white stars")
	t.eq(counts.get("ffe9c8", 0), 200, "asc planets: 20% warm-white stars")
	t.eq(counts.get("ffb070", 0), 40, "asc planets: 4% orange stars")
	# Each planet's atmosphere takes its OWN sea's hue: the lava worlds glow
	# warm, the grid world violet, the teal worlds teal - not one shared blue.
	for lv in [1, 2, 21, 23, 25]:
		var d2: Dictionary = ASC.level_data(lv)
		var sea: Color = d2["sea"]
		var am: Color = d2["atmo_map"]
		var dh := absf(am.h - sea.h)
		dh = minf(dh, 1.0 - dh)
		t.check(dh < 0.02, "asc planets: level %d's atmosphere has its sea's hue (%.3f vs %.3f)" % [lv, am.h, sea.h])
	var lava: Color = ASC.level_data(21)["atmo_map"]
	t.check(lava.r > lava.b, "asc planets: level 21's (lava) atmosphere is warm, %s" % [lava])
	var grid: Color = ASC.level_data(25)["atmo_map"]
	t.check(grid.b > grid.g, "asc planets: level 25's (grid) atmosphere is violet-blue, %s" % [grid])

	# --- the swap is live, both ways ---------------------------------------
	ps.asc_wanted = func() -> bool: return false
	ps.step(1.0 / 60.0)
	t.check(ps.asc == null, "asc planets: turning the predicate off drops the Ascension node")
	for n in ["_sky", "_scene"]:
		var ctl: Control = ps.get(n)
		if ctl != null:
			t.check(ctl.visible, "asc planets: the faithful %s comes back" % n)
	t.eq(ps.selected_level(), 2, "asc planets: the selection survives the swap")
	cl.free()
	root.size = keep
