extends RefCounted
#
# Fog of war (docs/engine/decodes/visibility.md). Kept in its own file so the
# 30k-line runner does not grow another block; run_tests.gd's test_fog_of_war
# hands itself in as `t` for check()/eq().

const PopWorld = preload("res://sim/World.gd")
const Fog = preload("res://sim/Fog.gd")
const LevelHeader = preload("res://sim/LevelHeader.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const TerrainMaterial = preload("res://render/TerrainMaterial.gd")
const MinimapPaint = preload("res://ui/MinimapPaint.gd")
const Placement = preload("res://sim/Placement.gd")
const Probe = preload("res://sim/PlacementProbe.gd")


func _fixture(t, name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s — run tools/oracle_cases.py)" % path)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	return doc if doc is Dictionary else {}


func run(t) -> void:
	print("\n[fog of war]")
	_oracle_reveal(t)
	_oracle_lookahead(t)
	_header_flag(t)
	_reveal_shapes(t)
	_walking(t)
	_placement(t)
	_tree_search(t)
	_things_hidden(t)
	_minimap(t)
	_terrain_material(t)
	_wiring(t)


# FUN_00450610 case for case: stage `before`, reveal, compare the whole bit set.
func _oracle_reveal(t) -> void:
	var doc := _fixture(t, "fog_reveal")
	if doc.is_empty():
		return
	var bad := 0
	var n := 0
	for k in doc["cases"]:
		var mode := int(k[0])
		if mode == 0:
			continue               # no caller in the exe; not offered
		n += 1
		var w := PopWorld.new()
		for i in k[2]:
			w.explored[int(i)] = 1
		var pos := int(k[1])
		w.reveal(mode, (pos & 0xff) >> 1, ((pos >> 8) & 0xff) >> 1)
		var ok := true
		if mode == 1:
			var cnt := 0
			for i in range(PopWorld.CELLS):
				cnt += w.explored[i]
			ok = cnt == int((k[3] as Array)[1])
		else:
			var want := {}
			for i in k[3]:
				want[int(i)] = true
			for i in range(PopWorld.CELLS):
				if (w.explored[i] != 0) != want.has(i):
					ok = false
					break
		if not ok:
			bad += 1
	t.check(n > 0 and bad == 0,
		"fog_reveal: %d of %d engine cases disagree with World.reveal" % [bad, n])


# FUN_004e69c0 case for case.
func _oracle_lookahead(t) -> void:
	var doc := _fixture(t, "fog_lookahead")
	if doc.is_empty():
		return
	var bad := 0
	for k in doc["cases"]:
		var w := PopWorld.new()
		for i in k[3]:
			w.explored[int(i)] = 1
		var got := 1 if Fog.lookahead(w, int(k[0]), int(k[1]), int(k[2])) else 0
		if got != int(k[4]):
			bad += 1
	t.check((doc["cases"] as Array).size() > 0 and bad == 0,
		"fog_lookahead: %d of %d engine cases disagree with Fog.lookahead"
		% [bad, (doc["cases"] as Array).size()])


# --- staged ------------------------------------------------------------------

# Fog is on for exactly the seven levels whose header byte +0x62 has bit 0.
func _header_flag(t) -> void:
	var on: Array = []
	for n in range(2001, 2200):
		var path := "res://gamedata/levl%d.hdr" % n
		if not FileAccess.file_exists(path):
			continue
		var h := LevelHeader.new()
		if h.load_header(path) and h.use_fog:
			on.append(n)
	t.eq(on, [2009, 2018, 2057, 2062, 2074, 2076, 2102],
		"USE_FOG (hdr +0x62 bit 0) is set on exactly the seven levels the exe names")


func _count(w) -> int:
	var n := 0
	for i in range(PopWorld.CELLS):
		n += w.explored[i]
	return n


# Level start (r = 14 + the site's r = 7), the area reveal, and the gate.
func _reveal_shapes(t) -> void:
	var w := PopWorld.new()
	w.fog_on = true
	w.reveal(5, 64, 64)
	w.reveal_radius_if_fog(64, 64, 7)
	var want := 0
	for dy in range(-20, 21):
		for dx in range(-20, 21):
			if int(sqrt(float(dx * dx + dy * dy))) <= 14:
				want += 1
	t.eq(_count(w), want, "level start: the r = 14 disc round the site (the r = 7 is inside it)")
	t.check(w.explored[PopWorld.idx(64 + 14, 64)] == 1 and w.explored[PopWorld.idx(64 + 15, 64)] == 0,
		"...isqrt(d2) <= 14 and not 15")
	# Wraps both axes.
	var w2 := PopWorld.new()
	w2.fog_on = true
	w2.reveal(2, 1, 126)
	t.check(w2.explored[PopWorld.idx(126, 3)] == 1 and w2.explored[PopWorld.idx(1 - 4, 126 + 3)] == 1,
		"a reveal at the seam wraps the torus")
	# The 3x3 area (REVEAL_FOG_AREA, portal): every cell within r5 of the block.
	var w3 := PopWorld.new()
	w3.fog_on = true
	w3.reveal_area_if_fog(40, 40)
	var brute := 0
	for y in range(30, 51):
		for x in range(30, 51):
			var hit := false
			for j in range(-1, 2):
				for i in range(-1, 2):
					var d2 := (x - 40 - i) * (x - 40 - i) + (y - 40 - j) * (y - 40 - j)
					if int(sqrt(float(d2))) <= 5:
						hit = true
			if hit:
				brute += 1
	t.eq(_count(w3), brute, "REVEAL_FOG_AREA: the 3x3 x r5 union")
	# Fog off: every gated entry point is inert.
	var off := PopWorld.new()
	off.reveal_if_fog(5, 64, 64)
	off.reveal_radius_if_fog(64, 64, 7)
	off.reveal_area_if_fog(64, 64)
	t.eq(_count(off), 0, "fog off: the gated reveals do nothing")
	t.check(not off.fog_hides(64, 64), "...and nothing is hidden")
	t.check(w3.fog_hides(0, 0) and not w3.fog_hides(40, 40),
		"fog on: an unexplored cell hides, an explored one does not")
	t.eq(w3.take_fog_revealed().size(), brute, "the reveal queue holds exactly the new cells")
	t.eq(w3.take_fog_revealed().size(), 0, "...and drains")


# A local person entering a cell whose look-ahead meets fog reveals r = 5.
func _walking(t) -> void:
	var People = load("res://sim/People.gd")
	var Person = load("res://sim/Person.gd")
	var w := PopWorld.new()
	w.fog_on = true
	for y in range(20, 41):
		for x in range(20, 36):
			w.explored[PopWorld.idx(x, y)] = 1
	var ppl = People.new()
	ppl.fog_world = w
	ppl.local_player = 0
	var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 30, 30)
	p["px"] = 31 * 512 + 256
	p["py"] = 30 * 512 + 256
	p["facing"] = 0x200                    # sin = 1: due +x
	var before := _count(w)
	ppl.move_to(p, 31, 30)                 # looks at cells 31..35: all explored
	t.eq(_count(w), before, "walking east inside the explored block reveals nothing")
	p["px"] = 32 * 512 + 256
	ppl.move_to(p, 32, 30)                 # now reaches x = 36: unexplored
	t.check(_count(w) > before and w.explored[PopWorld.idx(37, 30)] == 1,
		"the step whose look-ahead meets fog reveals the r = 5 disc round him")
	t.check(w.explored[PopWorld.idx(38, 30)] == 0, "...and no further than r = 5")
	# Another tribe's person never reveals.
	var w2 := PopWorld.new()
	w2.fog_on = true
	var ppl2 = People.new()
	ppl2.fog_world = w2
	var q: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 2, 50, 50)
	ppl2.move_to(q, 51, 50)
	t.eq(_count(w2), 0, "an enemy walking reveals nothing (the bit is the local player's)")
	# A Main walker has no px/py/facing: the step's own bearing is used.
	var w3 := PopWorld.new()
	w3.fog_on = true
	var ppl3 = People.new()
	ppl3.fog_world = w3
	var m: Dictionary = ppl3.spawn(Person.M_PERSON_BRAVE, 0, 60, 60)
	ppl3.move_to(m, 61, 60)
	t.check(w3.explored[PopWorld.idx(61, 60)] == 1 and w3.explored[PopWorld.idx(66, 60)] == 1,
		"a walker without engine coordinates reveals from his cell centre")
	# The angel reveals its own cell, no look-ahead.
	var w4 := PopWorld.new()
	w4.fog_on = true
	var ppl4 = People.new()
	ppl4.fog_world = w4
	var a: Dictionary = ppl4.spawn(Person.M_PERSON_ANGEL, 0, 70, 70)
	ppl4.move_to(a, 71, 70)
	t.check(w4.explored[PopWorld.idx(71, 70)] == 1, "the local angel of death reveals where it flies")
	# Off: inert.
	var ppl5 = People.new()
	var w5 := PopWorld.new()
	var f: Dictionary = ppl5.spawn(Person.M_PERSON_BRAVE, 0, 10, 10)
	ppl5.move_to(f, 11, 10)
	t.eq(_count(w5), 0, "with no fog world wired, nothing is touched")


class FogProbe extends "res://sim/PlacementProbe.gd":
	var fog := true
	var seen := {}
	func fog_on() -> bool:
		return fog
	func cell_flags(x: int, y: int) -> int:
		return 0x8 if seen.has(Vector2i(x, y)) else 0
	func alt(_x: int, _y: int) -> int:
		return 100


# Rule c: a human may not build on an unexplored cell; the computer may.
func _placement(t) -> void:
	var probe := FogProbe.new()
	var pl := Placement.new(probe)
	var cx := 40
	var cy := 40
	t.eq(pl.site_cell(0, false, 1, cx, cy), Placement.WHY_FOG,
		"a human's building on an unexplored cell is refused: PLF_BUILD_ERROR_FOG")
	t.eq(pl.site_cell(1, true, 1, cx, cy), 0,
		"...the computer player is never fogged")
	probe.seen[Vector2i(cx, cy)] = true
	t.eq(pl.site_cell(0, false, 1, cx, cy), 0, "an explored cell is fine")
	probe.fog = false
	probe.seen.clear()
	t.eq(pl.site_cell(0, false, 1, cx, cy), 0, "fog off: unexplored does not matter")


# Command 7's tree search FUN_004a74e0 has no fog test (WP01-03): a human's
# brave finds an unexplored tree exactly as a computer player's does.
func _tree_search(t) -> void:
	var r: Dictionary = t._pc_rig()
	var w = r["w"]
	var pc = r["pc"]
	var k = r["k"]
	w.fog_on = true
	k.add_tree(30, 30, -1, 1)
	var b: Dictionary = t._pc_spawn(r, 2, 0, 28, 30)
	var pos := Vector2i(30 * 512 + 256, 30 * 512 + 256)
	t.check(not pc.find_source(b, pos, 0, 8, 1).is_empty(),
		"gather: an unexplored tree IS found by the human's search (0x4a74e0 reads no fog)")
	pc.is_computer = func(o: int) -> bool: return o == 0
	t.check(not pc.find_source(b, pos, 0, 8, 1).is_empty(),
		"...as by a computer player's")
	pc.is_computer = Callable()
	w.reveal(3, 30, 30)
	t.check(not pc.find_source(b, pos, 0, 8, 1).is_empty(),
		"...and once the cell is explored, still")
	# The site's wood list (the builders' search).
	# (sim/WoodList.gd: the slot is built from explored cells at build time, and
	# the reveal hook - FUN_00450610 -> FUN_00494f50 - adds a newly seen cell's
	# wood. Another tribe's record is not fogged: only the local player's is.)
	var w2 := PopWorld.new()
	w2.fog_on = true
	var K = load("res://sim/Construction.gd")
	var k2 = K.new()
	k2.wood_world.world = w2
	k2.add_tree(30, 30, -1, 1)
	var pid2: int = k2.place(1, 28, 30, 0, 0)
	var p2: Dictionary = k2.get_plan(pid2)
	var h2 := {"id": 1, "owner": 0, "gx": 28, "gy": 30, "health": 100, "subtype": 2}
	k2._seek_source(w2, p2, h2)                     # the slot is made (pending)
	for i in range(5):
		k2.wood_list.turn()
	t.check(k2._seek_source(w2, p2, h2) == null,
		"construction: the human's wood list holds no unexplored tree")
	w2.reveal(3, 30, 30)
	k2.wl_insert(k2.wood_world.first_on_cell(PopWorld.idx(30, 30)))   # Main's reveal hook
	t.eq(k2._seek_source(w2, p2, h2), Vector2i(30, 30),
		"...and holds it once revealed")
	var w3 := PopWorld.new()
	w3.fog_on = true
	var k3 = K.new()
	k3.wood_world.world = w3
	k3.add_tree(30, 30, -1, 1)
	var pid3: int = k3.place(1, 28, 30, 0, 1)
	var p3: Dictionary = k3.get_plan(pid3)
	var h3 := {"id": 2, "owner": 1, "gx": 28, "gy": 30, "health": 100, "subtype": 2}
	k3._seek_source(w3, p3, h3)
	for i in range(5):
		k3.wood_list.turn()
	t.eq(k3._seek_source(w3, p3, h3), Vector2i(30, 30),
		"...a computer tribe's list is not fogged")


# Things on unexplored cells are not drawn (GlobeMesh.sweep_vis).
func _things_hidden(t) -> void:
	var w := PopWorld.new()
	w.fog_on = true
	w.reveal(3, 10, 10)
	GlobeMesh.sweep_fog = w
	GlobeMesh.sweep_begin()
	var hidden := not GlobeMesh.sweep_vis(11.5, 11.5)
	var shown := GlobeMesh.sweep_vis(10.5, 10.5)
	GlobeMesh.sweep_fog = null
	GlobeMesh.sweep_begin()
	t.check(hidden and shown, "a thing on an unexplored cell is culled, an explored one drawn")
	t.check(GlobeMesh.sweep_vis(11.5, 11.5), "with no fog world the cull is the old one")
	var img := GlobeMesh.fog_image(w)
	t.check(img.get_pixel(10, 10).r8 == 32 and img.get_pixel(11, 10).r8 == 0,
		"the terrain's fog texture is 32 explored / 0 not")
	# The gate is the thing's OWN cell bit, not the ground shade under it
	# (0x46d0f8 tests `[cell] & 8` once; the fade is per corner, §4.1). A lone
	# explored cell with every neighbour unexplored draws its ground from
	# corners 32/0/0/0 - three quarters dark - yet a thing anywhere inside it
	# is drawn, and one a hair past its +x/+y edge is not. This is the "tree on
	# dark ground" of retail level 9 footage (visibility.md 4.2.2).
	GlobeMesh.sweep_fog = w
	GlobeMesh.sweep_begin()
	var corners := [img.get_pixel(10, 10).r8, img.get_pixel(11, 10).r8,
		img.get_pixel(11, 11).r8, img.get_pixel(10, 11).r8]
	var lone_in := GlobeMesh.sweep_vis(10.0, 10.0) and GlobeMesh.sweep_vis(10.99, 10.99)
	var lone_out := not GlobeMesh.sweep_vis(11.0, 10.5) \
		and not GlobeMesh.sweep_vis(10.5, 11.0) and not GlobeMesh.sweep_vis(9.99, 10.5)
	GlobeMesh.sweep_fog = null
	GlobeMesh.sweep_begin()
	t.eq(corners, [32, 0, 0, 0], "a lone explored cell's ground corners are 32/0/0/0")
	t.check(lone_in and lone_out,
		"a thing on that mostly-dark cell is drawn; one on any neighbour is not")


func _minimap(t) -> void:
	if not MinimapPaint.load_theme("c"):
		t.skipped += 1
		return
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 200
	w.fog_on = true
	w.reveal(3, 40, 40)
	var img: Image = MinimapPaint.build_terrain(w)
	var nb := MinimapPaint.near_black()
	t.eq(img.get_pixel(41, MinimapPaint.row_for(40)), nb,
		"minimap: an unexplored cell is the one flat colour")
	t.check(img.get_pixel(40, MinimapPaint.row_for(40)) != nb,
		"...an explored cell is the ordinary bigf0 lookup")
	var base := img.duplicate() as Image
	w.take_fog_revealed()
	w.reveal(3, 41, 40)
	MinimapPaint.update_fog_cells(w, base, w.take_fog_revealed())
	t.eq(base.get_pixel(41, MinimapPaint.row_for(40)),
		MinimapPaint.build_terrain(w).get_pixel(41, MinimapPaint.row_for(40)),
		"update_fog_cells repaints exactly what a rebuild would")
	# Dots and shaman circles: nothing on an unexplored cell.
	var d := Image.create(128, 128, false, Image.FORMAT_RGB8)
	d.fill(Color.BLACK)
	var units := [{"gx": 90, "gy": 90, "owner": 1, "kind": "shaman"},
		{"gx": 91, "gy": 91, "owner": 1, "kind": "brave"},
		{"gx": 40, "gy": 40, "owner": 0, "kind": "brave"}]
	MinimapPaint.draw_dots(d, units, [], w)
	var lit_far := false
	for y in range(MinimapPaint.row_for(98), MinimapPaint.row_for(84) + 1):
		for x in range(84, 98):
			if d.get_pixel(x, y) != Color.BLACK:
				lit_far = true
	t.check(not lit_far, "no dot, no enemy shaman circle on unexplored cells")
	t.check(d.get_pixel(40, MinimapPaint.row_for(40)) != Color.BLACK,
		"...an own unit on explored ground still plots")


func _terrain_material(t) -> void:
	var mat := ShaderMaterial.new()
	mat.shader = TerrainMaterial.specialised(PackedStringArray())
	t.check(not TerrainMaterial.defines_for(mat).has("TERRAIN_FOG"),
		"a non-fog material does not compile the fog branch in")
	var img := GlobeMesh.fog_image(PopWorld.new())
	var tex := TerrainMaterial.set_fog(mat, img)
	t.check(tex != null and TerrainMaterial.defines_for(mat).has("TERRAIN_FOG"),
		"set_fog specialises the shader with TERRAIN_FOG")
	t.check(mat.shader.code.contains("#define TERRAIN_FOG")
		and mat.shader.code.contains("fog_tex"), "...and the injected source carries it")


# A decode with no consumer is a decode that never shipped: pin the wiring.
func _wiring(t) -> void:
	var main := FileAccess.get_file_as_string("res://Main.gd")
	for needle in ["TerrainMaterial.set_fog(", "GlobeMesh.sweep_fog = world",
			"people.fog_world = world", "update_fog_cells(", "world.fog_on = level_header",
			"reveal_area_if_fog(", "messages.text(0x349)", "world.reveal(5,"]:
		t.check(main.contains(needle), "Main wires fog: %s" % needle)
