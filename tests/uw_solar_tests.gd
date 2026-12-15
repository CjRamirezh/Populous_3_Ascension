extends RefCounted
#
# The Undiscovered Worlds solar system (OURS, Ascension edition only;
# ui/UwSolarSystem.gd, ui/PlanetSelect.gd's `uw` mode, docs/ascension/README.md
# "Undiscovered Worlds solar system"). What must hold:
#
#   1. unlocks: world n is selectable when it is won or world n-1 is (world 1
#      always), over the UW progress file's own `completed` mask; the screen's
#      Progress adapter answers exactly as the static rule does;
#   2. the progress file: a world started from the screen and won is recorded,
#      and a fresh read of the file opens the next world (and only it);
#   3. layouts: each is the sun plus the twelve worlds once each, in descending
#      level order, every parent a real body, nothing overlapping at start;
#   4. planet -> level: every body's world number names the Single Level
#      list's own level file and caption;
#   5. the UW menu 0 per edition: Faithful keeps exactly the decoded rows;
#      Ascension adds "Single Level (Ascension)" right after Single Level, one
#      row step down, ours, and moves only the rows below it;
#   6. the painted planet maps are the shipped plstx's orientation (checked on
#      base levels, where both exist);
#   7. live (run_live, from run_tests.gd _finish): the screen in UW mode — the
#      twelve-stud bar, the cycle over open worlds only, a planet click selects
#      and a second click starts, a locked world ignores the click, and the
#      Ascension set builds one textured planet per world.

const U := preload("res://ui/UwSolarSystem.gd")
const PS := preload("res://ui/PlanetSelect.gd")
const ASC := preload("res://ui/PlanetSelectAscension.gd")
const Campaign := preload("res://sim/Campaign.gd")
const TitleScreen := preload("res://ui/TitleScreen.gd")
const Settings := preload("res://Settings.gd")
const LookRows := preload("res://ui/LookRows.gd")

const DIR := "user://uw_solar_test"


class Ed extends RefCounted:
	var edition := ""

	func _init(e: String) -> void:
		edition = e


static func won(levels: Array):
	var c = Campaign.new()
	c.use_uw(DIR.path_join("unused.cfg"))
	for n in levels:
		c.completed |= 1 << int(n)
	return c


static func open_set(c) -> Array:
	var out: Array = []
	for n in range(0, U.COUNT + 2):
		if U.selectable(c, n):
			out.append(n)
	return out


func run(t) -> void:
	print("\n[Undiscovered Worlds solar system: unlocks, progress, layouts, menu 0]")
	_unlocks(t)
	_progress_file(t)
	_layouts(t)
	_mapping(t)
	_menu0(t)
	_settings(t)
	_maps(t)


# --- 1. unlocks -------------------------------------------------------------
func _unlocks(t) -> void:
	t.eq(open_set(won([])), [1], "unlocks: a fresh UW campaign opens world 1 only")
	t.eq(open_set(won([1])), [1, 2], "unlocks: world 1 won opens world 2")
	t.eq(open_set(won([1, 2, 3])), [1, 2, 3, 4], "unlocks: worlds 1-3 won open 1-4")
	t.eq(open_set(won([7])), [1, 7, 8], "unlocks: a world won from the plain list counts, and opens the next")
	t.eq(open_set(won(range(1, 13))), range(1, 13), "unlocks: all twelve won, all twelve open, no thirteenth")
	t.check(not U.selectable(null, 2) and U.selectable(null, 1), "unlocks: no campaign opens world 1 only")
	t.eq(U.frontier(won([])), 1, "frontier: a fresh campaign opens on world 1")
	t.eq(U.frontier(won([1, 2])), 3, "frontier: worlds 1-2 won open on world 3")
	t.eq(U.frontier(won([7])), 1, "frontier: the first open world not yet won")
	t.eq(U.frontier(won(range(1, 13))), 12, "frontier: everything won opens on world 12")
	var bad := 0
	for set in [[], [1], [2, 3], [1, 2, 3, 4, 5], [5, 9, 12], range(1, 13)]:
		var c = won(set)
		var p := U.Progress.new(c)
		for n in range(-1, 15):
			if p.is_selectable(n) != U.selectable(c, n) or p.is_completed(n) != U.completed(c, n):
				bad += 1
	t.eq(bad, 0, "unlocks: the screen's Progress adapter answers exactly as the static rule")


# --- 2. the progress file ---------------------------------------------------
func _progress_file(t) -> void:
	DirAccess.make_dir_recursive_absolute(DIR)
	var path := DIR.path_join("campaign_uw.cfg")
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
	var c = Campaign.new()
	c.use_uw(path)
	c.load_save()
	var pick := U.frontier(c)
	t.eq(pick, 1, "progress: no file yet, the screen opens on world 1")
	# The launch, as Main does for a Single Level start (_uw_pick): that world,
	# opened, saved; then the win (Main._campaign_outcome -> on_victory, save).
	c.level = pick
	c.opened |= 1 << pick
	c.save()
	c.on_victory(c.spells, c.buildings)
	c.save()
	var back = Campaign.new()
	back.use_uw(path)
	t.check(back.load_save(), "progress: the UW progress file reads back")
	t.check(back.is_uw() and back.save_path == path, "progress: it is the UW campaign's own file")
	t.check(back.is_completed(1), "progress: world 1's win is recorded")
	t.eq(open_set(back), [1, 2], "progress: back on the screen, world 2 is open and world 3 is not")
	t.eq(U.frontier(back), 2, "progress: the screen reopens on world 2")
	t.check(Campaign.default_path(true) != Campaign.default_path(false),
		"progress: the UW file is not the base campaign's")
	DirAccess.remove_absolute(path)
	# The return mark: a level started from the screen comes back to it (in the
	# Ascension edition only); anything else clears the mark.
	var asc := Ed.new("ascension")              # Settings.edition is read-only
	var fai := Ed.new("faithful")
	TitleScreen.uw_solar = true
	t.check(TitleScreen.uw_solar_return(true, asc), "return: a solar start comes back to the solar system")
	t.check(TitleScreen.uw_solar, "return: ...and keeps the mark for the next world")
	t.check(not TitleScreen.uw_solar_return(true, fai) and not TitleScreen.uw_solar,
		"return: never in the Faithful edition (the mark clears)")
	TitleScreen.uw_solar = true
	t.check(not TitleScreen.uw_solar_return(false, asc) and not TitleScreen.uw_solar,
		"return: a fresh entry from the base title shows menu 0 and clears the mark")
	TitleScreen.uw_solar = false
	t.check(not TitleScreen.uw_solar_return(true, asc), "return: unmarked, a level returns to the Single Level list")


# --- 3. layouts -------------------------------------------------------------
func _layouts(t) -> void:
	t.eq(U.DEFAULT_LAYOUT, "chapters", "layouts: groups of 4, 3, 2, 3 is the default")
	# The chapters: each group is its moons then its world, sizes 4, 3, 2, 3.
	var cb: Array = U.bodies("chapters")
	var by_level := {}
	for x in cb:
		by_level[int(x["level"])] = x
	var groups: Array = []
	for n in range(1, 13):
		if int(cb[int(by_level[n]["parent"])]["level"]) == 0:   # a world orbiting the sun
			var size := 1
			for x in cb:
				if int(x["parent"]) == int(by_level[n]["index"]):
					size += 1
			groups.append([n, size])
	t.eq(groups, [[4, 4], [7, 3], [9, 2], [12, 3]],
		"chapters: worlds 4, 7, 9, 12 head groups of 4, 3, 2, 3 (moons first, the world last)")
	t.eq(U.layout_or_default("nonsense"), U.DEFAULT_LAYOUT, "layouts: an unknown name is the default")
	for lay in U.LAYOUTS:
		var b: Array = U.bodies(lay)
		t.eq(b.size(), 13, "%s: the sun and twelve worlds" % lay)
		t.eq([int(b[0]["level"]), int(b[0]["parent"])], [0, -1], "%s: body 0 is the sun (level 0, no parent)" % lay)
		var levels: Array = []
		var bad_parent := 0
		for i in range(b.size()):
			if int(b[i]["index"]) != i:
				t.eq(int(b[i]["index"]), i, "%s: body %d carries its own index" % [lay, i])
			if i > 0:
				levels.append(int(b[i]["level"]))
				var p := int(b[i]["parent"])
				if p < 0 or p >= b.size() or p == i or float(b[i]["orbit"]) <= 0.0:
					bad_parent += 1
		t.eq(levels, range(12, 0, -1), "%s: the worlds in descending level order, each once" % lay)
		t.eq(bad_parent, 0, "%s: every world orbits a real body" % lay)
		# Start positions (the screen's own placement walk), nothing touching.
		var pos := {}
		for i in range(b.size()):
			_place(b, i, pos)
		var touching := []
		for i in range(b.size()):
			for j in range(i + 1, b.size()):
				var gap: float = (pos[i] as Vector3).distance_to(pos[j]) \
					- float(b[i]["radius"]) - float(b[j]["radius"])
				if gap < 5.0:
					touching.append([int(b[i]["level"]), int(b[j]["level"])])
		t.eq(touching, [], "%s: no two bodies touch at the start" % lay)
		# Progression runs inward: world 1 is the farthest from the sun.
		var far := -1
		var far_d := -1.0
		for i in range(1, b.size()):
			var d: float = (pos[i] as Vector3).length()
			if d > far_d:
				far_d = d
				far = int(b[i]["level"])
		t.eq(far, 1, "%s: world 1 is the farthest from the sun (the journey runs inward)" % lay)


static func _place(b: Array, i: int, pos: Dictionary) -> void:
	if pos.has(i):
		return
	var p := int(b[i]["parent"])
	if p < 0:
		pos[i] = Vector3.ZERO
		return
	_place(b, p, pos)
	var d := PS.orbit_dir(float(b[i]["angle"]))
	var r := float(b[i]["orbit"])
	pos[i] = (pos[p] as Vector3) + Vector3(d.x * r, 0.0, d.y * r)


# --- 4. planet -> level -----------------------------------------------------
func _mapping(t) -> void:
	var fe := TitleScreen.load_json(TitleScreen.UW_FE_PATH)
	var rows: Array = (fe.get("single_level", {}) as Dictionary).get("list", [])
	if rows.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/uw_frontend.json")
		return
	var bad := []
	for r in rows:
		var n := int(r["number"])
		if U.map_number(n) != 2000 + int(r["level"]) or "levl%d" % U.map_number(n) != String(r["file"]) \
				or U.caption(n) != String(r["text"]) or not FileAccess.file_exists(U.level_path(n)):
			bad.append(n)
	t.eq(rows.size(), 12, "mapping: the Single Level list holds the twelve worlds")
	t.eq(bad, [], "mapping: each world number -> the list's own level file and caption")
	t.eq([U.map_number(1), U.map_number(12)], [2060, 2076],
		"mapping: world 1 is levl2060 (Aftermath), world 12 levl2076 (Natural Disaster)")
	t.eq(U.caption(6), "06 : No Man's Land", "mapping: the caption is the list's own label")


# --- 5. the UW menu 0 per edition -------------------------------------------
static func menu0(fe: Dictionary, ascension: bool) -> Array:
	var menus := TitleScreen.uw_as_base(fe.get("menus", []), fe.get("callback_twins", {}))
	var items := TitleScreen.uw_menu0_items(menus[0].get("items", []), fe.get("menu0_open", {}),
		{"328": "Back"}, fe.get("version_label", {}), ascension)
	items.sort_custom(func(a, b): return int(a["fy"]) < int(b["fy"]))
	return items


func _menu0(t) -> void:
	if not TitleScreen.uw_have_data():
		t.skipped += 1
		return
	var fe := TitleScreen.load_json(TitleScreen.UW_FE_PATH)
	var fai := menu0(fe, false)
	var asc := menu0(fe, true)
	var ft: Array = fai.map(func(it): return String(it["text"]))
	var at: Array = asc.map(func(it): return String(it["text"]))
	t.eq(ft, ["Single Level", "Load Game", "Multiplayer", "Options", "Back",
		"Version 1.02 @ Feb 19 1999 11:11:36"], "menu 0 (Faithful): exactly the decoded rows")
	t.eq(fai.filter(func(it): return String(it.get("ours", "")) == "uw_solar"), [],
		"menu 0 (Faithful): no solar row")
	t.eq(at, ["Single Level", "Single Level (Ascension)", "Load Game", "Multiplayer", "Options",
		"Back", "Version 1.02 @ Feb 19 1999 11:11:36"],
		"menu 0 (Ascension): Single Level (Ascension) right after Single Level")
	var sol: Dictionary = asc[1]
	t.eq([String(sol.get("ours", "")), TitleScreen.action_for(sol), int(sol["type"])],
		["uw_solar", "uw_solar", 5], "menu 0 (Ascension): the row is ours and opens the solar system")
	var sl: Dictionary = asc[0]
	var step := int(fai[1]["fy"]) - int(fai[0]["fy"])
	t.eq(step, 0x1000, "menu 0: the on-open's row step (0x1000)")
	t.eq(int(sol["fy"]), int(sl["fy"]) + step, "menu 0 (Ascension): one row step below Single Level")
	t.eq([int(sol["slot"]), sol["anchor"], sol["align"], int(sol["style_select"])],
		[int(sl["slot"]), sl["anchor"], sl["align"], int(sl["style_select"])],
		"menu 0 (Ascension): drawn in Single Level's own font slot, anchor, alignment and style")
	var moved := 0
	for i in range(1, fai.size()):
		var f: Dictionary = fai[i]
		var a: Dictionary = asc[i + 1]
		var want := int(f["fy"]) + (step if int(f["type"]) in [4, 5] else 0)
		if String(f["text"]) == String(a["text"]) and int(a["fy"]) == want:
			moved += 1
	t.eq(moved, fai.size() - 1, "menu 0 (Ascension): only the buttons below move, one step each; the version line stays")
	t.eq(int(asc[0]["fy"]), int(fai[0]["fy"]), "menu 0 (Ascension): Single Level keeps its decoded row")


func _settings(t) -> void:
	var s := Settings.new()
	t.eq(s.uw_solar_layout, U.DEFAULT_LAYOUT, "settings: uw_solar_layout defaults to the recommended layout")
	t.eq(Settings.SOLAR_KEYS["uw_solar_layout"], U.LAYOUTS, "settings: its choices are the layouts")
	var row := {}
	for r in LookRows.ROWS:
		if r["key"] == "uw_solar_layout":
			row = r
	t.check(row.is_empty(), "settings: no LookRows row (the 4-3-2-3 layout is fixed; --gfx still reaches the others)")
	t.eq(Settings.LOOK_FAITHFUL.get("uw_solar_layout", ""), U.DEFAULT_LAYOUT,
		"settings: the Faithful look keeps the default (the layout has no original)")


# --- 6. the planet maps -----------------------------------------------------
# The shipped plstx (base levels) is the minimap buffer flipped to grid-y row
# order with no shift: our painter, at one texel a cell, must correlate with a
# box-reduced plstx far better as built than mirrored.
func _maps(t) -> void:
	for lv in [7, 13]:
		var src := "res://gamedata/levl20%02d.dat" % lv
		var hdr = load("res://sim/LevelHeader.gd").new()
		if not hdr.load_header(load("res://sim/LevelSets.gd").header_path(src)):
			t.skipped += 1
			continue
		var ours: Image = U.map_cells(src, hdr.theme_letter)
		var ref := Image.load_from_file("res://gamedata/panel/planets/plstx%03d.png" % lv)
		if ours == null or ref == null:
			t.skipped += 1
			continue
		ref.convert(Image.FORMAT_RGB8)
		ref.resize(128, 128, Image.INTERPOLATE_BILINEAR)
		var flipped := ours.duplicate() as Image
		flipped.flip_y()
		var c0 := _corr(ours, ref)
		var c1 := _corr(flipped, ref)
		t.check(c0 > 0.6 and c0 > c1 + 0.2,
			"maps: level %d's painted map lines up with its shipped plstx (r %.2f, mirrored %.2f)" % [lv, c0, c1])
	var m: Image = U.planet_map(1)
	t.check(m != null and m.get_size() == Vector2i(512, 512), "maps: world 1's map is plstx-sized (512x512)")
	t.check(U.planet_map(1) == m, "maps: built once, then cached")


static func _corr(a: Image, b: Image) -> float:
	var n := 128 * 128
	var xa := PackedFloat32Array()
	var xb := PackedFloat32Array()
	xa.resize(n)
	xb.resize(n)
	var ma := 0.0
	var mb := 0.0
	for y in range(128):
		for x in range(128):
			var i := y * 128 + x
			xa[i] = a.get_pixel(x, y).get_luminance()
			xb[i] = b.get_pixel(x, y).get_luminance()
			ma += xa[i]
			mb += xb[i]
	ma /= n
	mb /= n
	var sab := 0.0
	var saa := 0.0
	var sbb := 0.0
	for i in range(n):
		sab += (xa[i] - ma) * (xb[i] - mb)
		saa += (xa[i] - ma) * (xa[i] - ma)
		sbb += (xb[i] - mb) * (xb[i] - mb)
	return sab / sqrt(maxf(saa * sbb, 1e-12))


# --- 7. live: the screen in UW mode ------------------------------------------
func run_live(t) -> void:
	print("\n[Undiscovered Worlds solar system: the screen]")
	var tree: SceneTree = Engine.get_main_loop()
	var root: Window = tree.root
	var keep := root.size
	root.size = Vector2i(1280, 720)
	var cl := CanvasLayer.new()
	cl.layer = 120
	root.add_child(cl)
	var ps = PS.new()
	ps.uw = true
	ps.d3d_look = true
	ps.campaign = U.Progress.new(won([1, 2]))
	cl.add_child(ps)
	if not ps.have_data():
		t.check(false, "screen: the UW system loads")
		cl.free()
		root.size = keep
		return
	ps.open(U.frontier(ps.campaign.campaign))
	for _i in range(600):
		ps.step(1.0 / 60.0)
	t.eq(ps.selected_level(), 3, "screen: opens on the frontier (worlds 1-2 won -> world 3)")
	t.eq(ps.level_count(), 12, "screen: the bar and the cycle run over twelve worlds")
	t.eq(ps.bodies.size(), 13, "screen: the sun and twelve worlds")
	t.eq(ps.caption_text(), "03 : Soul Survivor", "screen: the caption is the list's label")
	var bar: Rect2i = ps.bar_rect()
	t.eq(bar.size, Vector2i(386, 61), "screen: the twelve-stud bar is plspanel's bar cut to 386 px")
	t.eq(bar.position.x, 320 - 193, "screen: centred on the frame")
	var inside := 0
	for i in range(12):
		if bar.encloses(ps.slot_rect(i)):
			inside += 1
	t.eq(inside, 12, "screen: all twelve studs sit on the bar")
	t.check(bar.encloses(ps.eye_rect()) and ps.eye_rect().position.x > ps.slot_rect(11).end.x,
		"screen: the eye sits on the bar, right of the last stud")
	# The cycle visits open worlds only: 3 -> 1 -> 2 -> 3.
	var seen := []
	for _k in range(3):
		ps.cycle(1)
		seen.append(ps.selected_level())
	t.eq(seen, [1, 2, 3], "screen: Right cycles over the open worlds only (1-3), wrapping")
	ps.select_level(7)
	t.eq(ps.selected_level(), 3, "screen: a locked world cannot be selected")
	# Clicks on the planets themselves.
	ps.select_level(3)
	for _i in range(600):
		ps.step(1.0 / 60.0)
	var locked := -1
	var other := -1                          # an open world other than the selected one
	for i in range(ps.bodies.size()):
		var lv := int(ps.bodies[i]["level"])
		var q: Vector3 = ps.project(ps.bodies[i]["pos"])
		if q.z <= 0.0 or q.x < 0 or q.x > 640 or q.y < 0 or q.y > 400:
			continue
		if lv in [1, 2] and other < 0:
			other = i
		if lv > 4:
			locked = i
	t.check(other >= 0, "screen: another open world is on screen from world 3")
	if other >= 0:
		var olv := int(ps.bodies[other]["level"])
		var q2: Vector3 = ps.project(ps.bodies[other]["pos"])
		t.eq(ps.body_at(Vector2(q2.x, q2.y)), other, "screen: body_at finds world %d under its projected centre" % olv)
		_click(root, ps, Vector2(q2.x, q2.y))
		t.eq(ps.selected_level(), olv, "screen: a click on world %d selects it" % olv)
		t.check(not ps.launching, "screen: ...and does not start it")
		for _i in range(600):
			ps.step(1.0 / 60.0)
		var q3: Vector3 = ps.project(ps.bodies[ps.sel]["pos"])
		_click(root, ps, Vector2(q3.x, q3.y))
		t.check(ps.launching, "screen: a second click on the selected world starts it")
		var got := []
		ps.launched.connect(func(lv: int) -> void: got.append(lv))
		for _i in range(200):
			ps.step(1.0 / 40.0)
		t.eq(got, [olv], "screen: the zoom-in ends by launching that world")
	if locked >= 0:
		var ql: Vector3 = ps.project(ps.bodies[locked]["pos"])
		t.eq(ps.body_at(Vector2(ql.x, ql.y)) == locked, false, "screen: a locked world is no click target")
	cl.free()
	# The Ascension set over the UW worlds.
	var cl2 := CanvasLayer.new()
	root.add_child(cl2)
	var ps2 = PS.new()
	ps2.uw = true
	ps2.uw_layout = "spiral"
	ps2.campaign = U.Progress.new(won([]))
	ps2.asc_wanted = func() -> bool: return true
	cl2.add_child(ps2)
	ps2.open(1)
	ps2.step(1.0 / 60.0)
	t.check(ps2.asc != null, "screen (Ascension): the 3D set builds over the UW system")
	if ps2.asc != null:
		t.eq(ps2.asc.built_bodies, 12, "screen (Ascension): one planet per world")
	var missing := []
	for n in range(1, 13):
		var d: Dictionary = ASC.level_data(n, true)
		for k in ["alt", "shelf", "ground", "deep", "shallow", "atmo"]:
			if not d.has(k):
				missing.append("%d:%s" % [n, k])
	t.eq(missing, [], "screen (Ascension): every world's textures load from its own level")
	t.check(ASC.level_data(1, true) != ASC.level_data(1, false),
		"screen (Ascension): UW world 1 and base level 1 are cached apart")
	cl2.free()
	root.size = keep


static func _click(root: Window, ps, design: Vector2) -> void:
	var p: Vector2 = ps.design_xform() * design
	for pressed in [true, false]:
		var b := InputEventMouseButton.new()
		b.button_index = MOUSE_BUTTON_LEFT
		b.pressed = pressed
		b.position = p
		b.global_position = p
		root.push_input(b)
