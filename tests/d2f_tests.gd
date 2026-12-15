extends RefCounted
#
# The 2026-10-21f D2 queue of docs/decode-debt.md (the D3D sky mesh, the smoke
# column, the guard tower occupant, the tutorial popup rule, Atlantis's stored
# z, icon names, the Discovery building flight's face peel). Bodies here;
# run_tests.gd's test_d2f_queue hands itself in as `t`.

const SkyBackdrop = preload("res://render/SkyBackdrop.gd")
const SmokeColumn = preload("res://sim/SmokeColumn.gd")
const EffectSprites = preload("res://render/EffectSprites.gd")
const Buildings = preload("res://sim/Buildings.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")


func run(t) -> void:
	print("\n[D2 queue 2026-10-21f]")
	_sky_lens(t)
	_smoke_column(t)
	_guard_tower(t)
	_convert_smoke(t)
	_tutorial_popup(t)
	_atlantis_z(t)
	_icon_names(t)
	_disc_peel(t)


func _fixture(name: String) -> Dictionary:
	var f := FileAccess.open("res://gamedata/oracle/%s.json" % name, FileAccess.READ)
	if f == null:
		return {}
	var d = JSON.parse_string(f.get_as_text())
	return d if d is Dictionary else {}


# --- 1. the D3D sky mesh (oracle sky_lens, 84 cases) ---------------------------
func _sky_lens(t) -> void:
	var doc := _fixture("sky_lens")
	var lens := SkyBackdrop.load_lens()
	t.check(not doc.is_empty() and lens.size() == 26 * 81 * 2, "sky_lens: fixture and skylens.bin load")
	if doc.is_empty() or lens.is_empty():
		return
	var mesh: Array = []
	for p in SkyBackdrop.MESH_XY:
		mesh.append([p[0], p[1]])
	t.eq(_ints(doc["mesh_0x58f910"]), mesh, "sky_lens: mesh table = 0x58f910")
	t.eq(_ints(doc["triangles_0x58fa08"]), _ints(SkyBackdrop.MESH_TRIS), "sky_lens: triangle table = 0x58fa08")
	var bad := 0
	var n := 0
	for c in doc["cases"]:
		var w: int = int(c[0])
		var hh: int = int(c[1])
		var h: int = int(c[2])
		var layer: bool = c[3] != 0
		var vscale: int = int(c[4])
		var rot := SkyBackdrop.lens_rotate(lens, int(c[8]), int(c[9]), int(c[10]))
		var uvs := SkyBackdrop.mesh_uvs(rot, vscale)
		var scr := SkyBackdrop.mesh_screen(w, hh, h)
		var tris: int = SkyBackdrop.MESH_TRIS.size() - (0 if (int(c[7]) & 4) != 0 else SkyBackdrop.LEFT_STRIP_TRIS)
		t.eq(tris, int(c[11]), "sky_lens: triangle count (left flag %d)" % c[7])
		var pts: Array = c[13]
		for i in range(31):
			if pts[i] == null:
				continue
			n += 1
			var e: Array = pts[i]
			var argb := SkyBackdrop.mesh_argb(scr[i].y, h, layer, c[6] != 0, c[5] != 0)
			if absf(scr[i].x - e[0]) > 1e-4 or absf(scr[i].y - e[1]) > 1e-4 \
					or argb != int(e[2]) or absf(uvs[i].x - e[3]) > 1e-6 \
					or absf(uvs[i].y - e[4]) > 1e-6:
				bad += 1
				if bad <= 3:
					print("   sky_lens miss: case W%d vs%d pt %d got %s %x %s want %s" % [w, vscale, i, scr[i], argb, uvs[i], e])
	t.eq(bad, 0, "sky_lens: x, y, argb, u, v of %d mesh points over %d cases" % [n, doc["cases"].size()])
	# The per-frame fast path (only the cells read) equals the full rotation.
	var fast_bad := 0
	for c in doc["cases"]:
		var full := SkyBackdrop.mesh_uvs(SkyBackdrop.lens_rotate(lens, int(c[8]), int(c[9]), int(c[10])), int(c[4]))
		var fast := SkyBackdrop.mesh_uvs_fast(lens, int(c[8]), int(c[9]), int(c[10]), int(c[4]))
		if full != fast:
			fast_bad += 1
	t.eq(fast_bad, 0, "sky_lens: mesh_uvs_fast == mesh_uvs(lens_rotate) on every case")
	# The D3D lens is the software plane's field NEGATED (rendering.md): at angle
	# 0, origin 0, the top-centre point's forward depth is about -256 texels
	# (the plane's p << 8 at b = 0) — "top row identical to ~5%".
	var top := SkyBackdrop.mesh_uvs_fast(lens, 0, 0, 0, 256)
	t.check(absf(top[3].y * 512.0 + 256.0) < 0.06 * 256.0 and absf(top[3].x) < 1e-3,
			"sky_lens: top-centre point is the mirrored plane (%.1f texels)" % (top[3].y * 512.0))
	# Reachability: the setting exists, defaults to the mesh, faithful keeps it,
	# and the shader consumes the uniforms Main feeds it.
	var s = load("res://Settings.gd").new()
	t.eq(s.sky_lens, "mesh", "sky_lens defaults to the D3D mesh")
	var shader_src := FileAccess.get_file_as_string("res://render/sky_backdrop.gdshader")
	for u in ["lens_mesh", "mesh_uv_a", "mesh_uv_b", "mesh_fade", "mesh_first_tri"]:
		t.check(shader_src.contains("uniform") and shader_src.contains(u), "sky shader declares %s" % u)
		t.check(FileAccess.get_file_as_string("res://Main.gd").contains('"%s"' % u),
				"Main feeds the sky uniform %s" % u)
	# The shader keeps its own copy of the 31 points and 42 triangles (a GLSL
	# const array cannot be fed from GDScript): hold it equal to the decoded
	# tables here, and the strip lead-in to what Main sends.
	var re := RegEx.new()
	re.compile("ivec3\\((\\d+), (\\d+), (\\d+)\\)")
	var shader_tris: Array = []
	for m in re.search_all(shader_src):
		shader_tris.append([int(m.get_string(1)), int(m.get_string(2)), int(m.get_string(3))])
	t.eq(_ints(shader_tris), _ints(SkyBackdrop.MESH_TRIS), "sky shader's triangle table = SkyBackdrop.MESH_TRIS")
	var re2 := RegEx.new()
	re2.compile("vec2\\((\\d+)\\.0, (\\d+)\\.0\\)")
	var shader_xy: Array = []
	for m in re2.search_all(shader_src.get_slice("const ivec3", 0)):
		shader_xy.append([int(m.get_string(1)), int(m.get_string(2))])
	var xy_start := shader_xy.size() - SkyBackdrop.MESH_XY.size()
	t.eq(_ints(shader_xy.slice(maxi(xy_start, 0))), _ints(SkyBackdrop.MESH_XY), "sky shader's point table = SkyBackdrop.MESH_XY")
	t.eq(SkyBackdrop.first_tri(false), SkyBackdrop.LEFT_STRIP_TRIS, "panel shown skips the six strip triangles")
	t.eq(SkyBackdrop.first_tri(true), 0, "panel hidden draws the strip")
	t.check(FileAccess.get_file_as_string("res://Main.gd").contains("SkyBackdrop.first_tri("),
			"Main sends SkyBackdrop.first_tri to the shader")


# --- 2. the 7/0x4c smoke column (oracle smoke_column_scale, 70 runs) ------------
func _smoke_column(t) -> void:
	var doc := _fixture("smoke_column_scale")
	t.check(not doc.is_empty(), "smoke_column_scale fixture loads")
	if doc.is_empty():
		return
	var bad := 0
	var turns_n := 0
	for c in doc["cases"]:
		var cs: Array = c[0]
		var st := {"life": int(cs[0]), "scale": int(cs[1]), "flags35": int(cs[2]),
			"flag0c": int(cs[3]), "z": int(cs[4])}
		for e in c[1]:
			st = SmokeColumn.turn(st, 679)
			turns_n += 1
			if int(e[0]) != int(st["scale"]) or int(e[1]) != int(st["scale"]) \
					or int(e[2]) != int(st["life"]) or int(e[3]) != int(st["z"]) \
					or int(e[4]) != (int(st["flag0c"]) & 4) \
					or int(e[5]) != (1 if st["destroyed"] else 0):
				bad += 1
				if bad <= 3:
					print("   smoke miss: case %s got %s want %s" % [cs, st, e])
	t.eq(bad, 0, "smoke column: scale, life, ground snap, destroy over %d turns of %d runs" % [turns_n, doc["cases"].size()])
	t.eq(SmokeColumn.create_life(0), 96, "create life floor 0x60")
	t.eq(SmokeColumn.create_life(0xffff), 159, "create life ceiling 0x60 + 0x3f")
	# The draw: sprites 1345..1360, tint 7, in the effects bank.
	var fx := EffectSprites.new()
	t.check(fx.load_bank(), "effect bank loads")
	var all_there := true
	for f in range(SmokeColumn.SPRITE_FRAMES):
		all_there = all_there and fx.has_sprite(SmokeColumn.SPRITE_BASE + f)
	t.check(all_there, "all 16 frames of anim 48 (1345..1360) are in the bank")
	# Sim population: a column is grown by the rule; cut to 16 it shrinks away.
	var b = Buildings.new(null)
	b.smoke_columns.append({"cell": Vector2i(3, 3), "life": 120})
	for _i in range(20):
		b._smoke_turn()
	t.eq(int(b.smoke_columns[0]["scale"]), 256, "a sim column has grown to 1:1 after 15+ turns")
	b.cut_footprint_smoke([Vector2i(3, 3)])
	b._smoke_turn()
	t.eq(int(b.smoke_columns[0]["scale"]), 256, "cut to 16 turns: still full on the first turn (life 16)")
	b._smoke_turn()
	t.eq(int(b.smoke_columns[0]["scale"]), 240, "...then life*16 (15 -> 240)")
	for _i in range(20):
		b._smoke_turn()
	t.eq(b.smoke_columns.size(), 0, "...and it is gone")
	# The end mark: a flame with the 0x10 flag drops a column 4 turns before it dies.
	var fire_src := FileAccess.get_file_as_string("res://render/BuildingFire.gd")
	var FireT = load("res://render/BuildingFire.gd")
	var fm: Array = FireT.turn_fields(5, 50, 100, -3)
	t.check(fire_src.contains("end_mark") and bool(fm[4]) and int(fm[0]) == 4, "BuildingFire raises the end mark at cx == 4")
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("SmokeColumnView") and main_src.contains("add_end_mark"), "Main spawns and draws the columns")


# --- 3. the guard tower occupant ------------------------------------------------
func _guard_tower(t) -> void:
	var bl = Buildings.new()
	if not bl.has_data():
		t.check(false, "guard tower: Buildings data loads")
		return
	bl.register(9, "obj118", 80, 80, 0, 4, 0)
	bl.set_capacity(9, 1)
	var ppl = People.new()
	var mine: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 80, 80)
	var theirs: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 80, 80)
	t.check(not bl.pick_vetoed(mine), "outside the tower: pickable")
	bl.enter(9, 0, mine)
	t.check(bl.pick_vetoed(mine), "our occupant is never sprite-pickable")
	# An enemy tower with its own tribe's shaman in it.
	bl.register(10, "obj118", 100, 100, 0, 4, 1)
	bl.set_capacity(10, 1)
	var theirs2: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 100, 100)
	bl.enter(10, 1, theirs2)
	t.check(bl.pick_vetoed(theirs2), "an ENEMY occupant is never sprite-pickable either (FUN_004de610 has no owner test)")
	bl.items[10]["state"] = Buildings.STATE_BURNING
	t.check(not bl.pick_vetoed(theirs2), "...but only while the tower operates")
	# Main applies it on every path, and the faithful path draws him at true depth.
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("\t\tif buildings != null and buildings.pick_vetoed(u):\n\t\t\tcontinue\n\t\tvar b := HoverBracket.box_for(camera, node)"),
		"the frame-box pick every person pick uses applies the veto for every owner")
	var s = load("res://Settings.gd").new()
	t.check(not s.tower_pull, "the 1.17-cell depth pull is OFF by default (faithful: true depth)")
	t.check(src.contains("if settings.tower_pull:"), "Main._place_tower_occupant honours it")


# --- 4. convert_smoke.py reads twelve attach slots ------------------------------
func _convert_smoke(t) -> void:
	var src := FileAccess.get_file_as_string("res://tools/convert_smoke.py")
	t.check(src.contains("SHAPES_ATTACH_COUNT = 12"), "convert_smoke.py: twelve attach slots (the 13th is the mask offset)")
	t.check(not src.contains("SHAPES_ATTACH_COUNT = 13"), "...and the phantom thirteenth is gone")
	# 8 + 3*12 = 44: the SHAPES record's +0x2c is the mask offset, not a point.
	t.eq(8 + 3 * 12, 44, "slot 11 ends at +0x2c, where the mask offset begins")
	var d = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/smoke/smoke.json"))
	var worst := 0
	for m in d["models"].values():
		for orient in m.get("attach_cells", []):
			if orient != null:
				worst = maxi(worst, orient.size())
	t.check(worst <= 12, "smoke.json carries no more than twelve attach slots per orientation (%d)" % worst)


# --- 5. the tutorial popup rule ([0x89c668] & 4) --------------------------------
func _tutorial_popup(t) -> void:
	var Pop = load("res://ui/BuildingInfoPopup.gd")
	for kind in [5, 6, 3]:
		var info := {"kind": kind, "mine": true, "dismantling": true, "tribe": 0}
		t.check(Pop.shows_dismantle(info), "kind %d: an own building shows the dismantle cell outside the tutorial" % kind)
		var v: Dictionary = Pop.tutorial_view(info)
		t.check(not Pop.shows_dismantle(v) and not bool(v["mine"]) and not bool(v["dismantling"]),
			"kind %d: in the tutorial it is NOT MINE, no toggle, set state clear" % kind)
		t.check(bool(info["mine"]), "...and the caller's record is untouched")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("GameSpeed.TUTORIAL_LEVELS.has(_level_number()):\n\t\tinfo = BuildingInfoPopup.tutorial_view(info)"),
		"Main applies it to every popup before set_target")


# --- 6. Atlantis's stored z, b[+0x1c] --------------------------------------------
func _atlantis_z(t) -> void:
	var FireWarriors = load("res://sim/FireWarriors.gd")
	var Combat = load("res://sim/Combat.gd")
	var Constants = load("res://sim/GameConstants.gd")
	var c = Constants.new()
	c.load_file()
	var w = t._spell_flat_world(400)
	var ppl = People.new(c)
	var cb = Combat.new(ppl, w, c)
	var fw = FireWarriors.new(ppl, w, cb, c)
	var bl = Buildings.new(c)
	t.check(bl.has_data(), "Atlantis z: Buildings data loads")
	bl.register(5, "obj060", 60, 50, 0, 1, 0)
	var b: Dictionary = bl.items[5]
	var ground: int = fw._ground_u(60 * 512 + 256, 50 * 512 + 256)
	t.eq(fw.building_z(b, 60 * 512 + 256, 50 * 512 + 256), ground + 0x10, "an ordinary building: ground + 0x10 (b[+0x1c] = 0)")
	bl.set_stored_z(5, 300)
	t.eq(fw.building_z(b, 60 * 512 + 256, 50 * 512 + 256), ground + 300 + 0x10, "a building riding Atlantis: ground + stored z + 0x10")
	bl.clear_stored_z(5)
	t.eq(fw.building_z(b, 60 * 512 + 256, 50 * 512 + 256), ground + 0x10, "the ride clear (0x4f15c5) puts it back")
	var fsrc := FileAccess.get_file_as_string("res://sim/FireWarriors.gd")
	t.eq(fsrc.count("building_z("), 3, "both b[+0x1c] sites (flight, arrival) read it through building_z")


# --- 7. icon renames and spell-table records 22..30 -------------------------------
func _icon_names(t) -> void:
	var d = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/spells.json"))
	var forge: Array = d.get("forge_records", [])
	t.eq(forge.size(), 9, "spells.json carries records 22..30")
	var names := {}
	for r in forge:
		if int(r["icon"]) > 0:
			names[int(r["id"])] = String(r["icon_name"])
	t.eq(names, {23: "spell_hill", 24: "spell_raise", 25: "spell_valley",
		26: "spell_lower", 27: "spell_trees", 30: "spell_wildmen"},
		"records 23..30 land on the Forge World spell glyphs (+0x0c)")
	var tips := {}
	for r in forge:
		if int(r["tooltip"]) > 0:
			tips[int(r["id"])] = int(r["tooltip"])
	t.eq(tips, {23: 972, 24: 974, 25: 973, 26: 975, 27: 977, 30: 976}, "...with their tooltip ids (+0x18)")
	for n in ["spell_hill", "spell_valley", "spell_raise", "spell_lower", "spell_wildmen",
			"spell_trees", "build_hut", "build_guardtower", "build_warrior",
			"build_firewarrior", "build_temple", "build_spy", "build_boathouse",
			"build_balloonhut", "build_guardpost"]:
		t.check(FileAccess.file_exists("res://gamedata/ui_icons/%s.png" % n), "icon %s exists" % n)
	for old in ["overview_troop", "overview_tree"]:
		t.check(not FileAccess.file_exists("res://gamedata/ui_icons/%s.png" % old), "the wrong name %s is gone" % old)
	t.check(FileAccess.file_exists("res://gamedata/ui_chrome/overview_tower_shaman.png")
		and not FileAccess.file_exists("res://gamedata/ui_chrome/overview_stone_talon.png"),
		"hfx 0x85 is overview_tower_shaman")
	var po := FileAccess.get_file_as_string("res://render/PlanetOverview.gd")
	t.check(po.contains('0x85: "overview_tower_shaman"') and not po.contains("stone_talon"),
		"PlanetOverview maps the shaman-in-tower id to the new name")


# --- 8. the Discovery building flight's face peel (oracle d1_disc_detach) --------
func _disc_peel(t) -> void:
	var DP = load("res://sim/DiscoveryPeel.gd")
	var doc := _fixture("d1_disc_detach")
	t.check(not doc.is_empty() and not DP.table().is_empty(), "d1_disc_detach loads")
	var bad := 0
	var capped := true
	for c in doc["cases"]:
		var ts: Array = []
		for v in c[4]:
			ts.append(int(v))
		var r: Dictionary = DP.run(ts)
		if int(r["frames"]) != int(c[6]) or bool(r["cut"]) != bool(c[5]):
			bad += 1
			if bad <= 3:
				print("   peel miss: type %d got %s want cut %s frames %d" % [int(c[1]), r, c[5], int(c[6])])
		# At most four faces a draw.
		var per := {}
		for v in ts:
			per[v] = int(per.get(v, 0)) + 1
		for k in per:
			if int(per[k]) > 4:
				capped = false
	t.eq(bad, 0, "peel: the t == 30 cut and the whole-flight frame count over %d cases" % doc["cases"].size())
	t.check(capped, "the fixture never detaches more than four faces in one draw")
	# The brief's table: the cut runs only for types 3, 5, 8, 13-16.
	var yes := []
	for ty in DP.table().keys():
		if bool(DP.run(DP.table()[ty])["cut"]):
			yes.append(int(ty))
	yes.sort()
	t.eq(yes, [3, 5, 8, 13, 14, 15, 16], "the countdown cut runs for exactly types 3, 5, 8, 13-16")
	# The stage rules the machine encodes.
	t.eq(DP.detach_step(7), 8, "a flag-4 draw at t detaches in step t + 1")
	t.eq([DP.spin_at(0), DP.spin_at(1), DP.spin_at(8), DP.spin_at(9), DP.spin_at(12)], [9, 8, 1, 0, 0],
		"a detached face is drawn at spin 9..1, invisible at 0")
	t.eq(int(DP.run([])["frames"]), 97, "no faces: the 97-frame path")
	# The model's own face order and counts match the fixture (so the t lists
	# index the right faces) - hut, temple and a model with pick faces.
	var ML = load("res://render/ModelLoader.gd")
	var ModelIds = load("res://render/ModelIds.gd")
	var ml = ML.new()
	t.check(ml.load_models(), "models load")
	for c in doc["cases"]:
		if int(c[0]) != 2 or not [1, 3, 5, 17].has(int(c[1])):
			continue
		var name: String = ModelIds.name_of(ModelIds.world0_index(int(c[2]), 2))
		var pieces: Array = ml.ordered_pieces(name, 2.0)
		t.eq(pieces.size(), int(c[3]), "type %d (%s): %d faces in engine order, pick faces included" % [int(c[1]), name, int(c[3])])
	# The flight itself, stepped to its end with no model: the landed signal
	# (the t == 30 cut) fires for exactly the table's "yes" types, and the
	# number of stepper passes is the fixture's frame count.
	var BF = load("res://ui/BuildingFlight.gd")
	for c in doc["cases"]:
		if int(c[0]) != 2:
			continue
		var f = BF.new()
		f.gid = int(c[1])
		f.src = Vector2i(900, 400)
		f.vc = Vector2i(640, 360)
		f.dst = Vector2i(52, 430)
		var landed := [0]
		f.landed.connect(func(): landed[0] += 1)
		f._ready()
		var n := 0
		while not f._done and n < 400:
			f.step_once()
			n += 1
		t.eq([landed[0], n - 1], [1 if bool(c[5]) else 0, int(c[6])],
			"flight type %d: landed %s, %d stepper passes (fixture frames)" % [int(c[1]), bool(c[5]), int(c[6])])
		f.free()
	var src := FileAccess.get_file_as_string("res://ui/BuildingFlight.gd")
	t.check(src.contains("DiscoveryPeel") and not src.contains("A STAND-IN, and marked"),
		"the flight reads the peel table and the whole-model stand-in is gone")


# JSON numbers are floats; compare tables as ints.
func _ints(a: Array) -> Array:
	var out: Array = []
	for r in a:
		var row: Array = []
		for v in r:
			row.append(int(v))
		out.append(row)
	return out
