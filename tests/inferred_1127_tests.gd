extends RefCounted
#
# Four rows of docs/inferred-audit.md built on 2026-11-27, held here:
#   R8   the popTB-look overview's Ghost Army marks (ghost table, 34%) and its
#        half-open rect / frame coverage (render/PlanetOverview.gd);
#   U18  the planet-select software ring raster compounding over the frame
#        under it (ui/PlanetSelect.gd + ui/RingBrush.gd);
#   R12  the ambience census per drawn ground triangle (audio/Ambience.gd);
#   R13  the painter's depth keys as z-buffer depths (render/PainterDepth.gd,
#        render/swarm_marks.gdshader, render/sunk_sprite.gdshader).
# run_tests.gd's test_inferred_1127 hands itself in as `t`.

const PD = preload("res://render/PainterDepth.gd")
const Amb = preload("res://audio/Ambience.gd")
const GM = preload("res://render/GlobeMesh.gd")
const EP = preload("res://sim/EnginePhysics.gd")
const PO = preload("res://render/PlanetOverview.gd")
const RB = preload("res://ui/RingBrush.gd")


func run(t) -> void:
	print("\n[inferred-audit R8 / U18 / R12 / R13: painter keys, census, ghost table, ring frame]")
	_painter_oracle(t)
	_painter_zbuffer(t)
	_shader_pins(t)
	_census(t)
	_overview_r8(t)
	_ring_u18(t)


# --- R13 / R12: the bucket arithmetic against the exe ------------------------

func _painter_oracle(t) -> void:
	var doc: Dictionary = t._oracle("painter_buckets")
	if doc.is_empty():
		return
	var bad: Array = []
	var kinds := {}
	for c in doc["cases"]:
		var k := String(c[0])
		kinds[k] = true
		var got: int
		var want := int(c[c.size() - 1])
		match k:
			"s":
				got = PD.insert_bucket(int(c[1]), PD.sprite_k(int(c[2]), int(c[3])))
			"m":
				got = PD.insert_bucket(int(c[1]), PD.K_BASE + PD.BIAS_SWARM)
			"g":
				var f40 := ((int(c[4]) | int(c[5]) | int(c[6])) & 0x40) != 0
				got = Amb.ground_bucket(int(c[1]), int(c[2]), int(c[3]), f40)
		if got != want:
			bad.append([c.slice(0, c.size() - 1), want, got])
	t.eq(kinds.size(), 3, "painter_buckets: sprite, Swarm mark and ground rows present")
	t._oracle_verdict("painter_buckets", doc, bad)


# The z-buffer twin decides "the command covers this ground" as the painter's
# integer buckets do, up to the /16 quantum (and the head-insert tie order).
func _painter_zbuffer(t) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 0x13
	for bias in [PD.BIAS_SPRITE, PD.BIAS_SWARM, PD.BIAS_SHADOW]:
		var far := 0
		var wrong_stand_in := 0
		for i in range(4000):
			var dm := rng.randi_range(-6000, 6000)
			var g := [rng.randi_range(-6000, 6000), 0, 0]
			g[1] = g[0] + rng.randi_range(-200, 200)
			g[2] = g[0] + rng.randi_range(-200, 200)
			var bm := PD.insert_bucket(dm, PD.K_BASE + bias)
			var bg := Amb.ground_bucket(int(g[0]), int(g[1]), int(g[2]))
			var mean := float(int(g[0]) + int(g[1]) + int(g[2])) / 3.0
			var eff := PD.effective_units(float(dm), bias)
			var painter := bm < bg
			if painter != (mean > eff) and absf(mean - eff) > 17.0:
				far += 1
			# The old swarm stand-in: a flat 1.5 wu (384 units) pull.
			if painter != (mean > float(dm) - 384.0) and absf(mean - eff) > 17.0:
				wrong_stand_in += 1
		t.eq(far, 0, "R13: the z-buffer depth 256/255*(d+112%+d) agrees with the bucket compare outside one bucket" % bias)
		t.check(wrong_stand_in > 20, "R13: ...where a flat 1.5 wu pull disagrees (%d of 4000, bias %d)" % [wrong_stand_in, bias])
	t.eq(snappedf(PD.zbuffer_depth_wu(10.0, 10.0, PD.BIAS_SPRITE), 1e-5), snappedf(10.0 - 188.0 * 256.0 / 255.0 / 256.0, 1e-5),
		"R13: at the pivot a thing sprite tests 188/255 cell nearer (0x46f1c9)")
	t.eq(snappedf(PD.zbuffer_depth_wu(10.0, 10.0, PD.BIAS_SWARM), 1e-5), snappedf(10.0 - 16.0 / 255.0, 1e-5),
		"R13: ...a Swarm mark 16/255 cell (0x474145)")
	# 1/255 of the depth further out: 25.5 cells behind the pivot it is 0.1 cell less.
	var far_pull := 35.5 - PD.zbuffer_depth_wu(35.5, 10.0, PD.BIAS_SWARM)
	t.eq(snappedf(far_pull, 1e-5), snappedf((16.0 - 25.5) / 255.0, 1e-5),
		"R13: the ground key's 255/256 shrinks the pull by 1/255 of the depth past the pivot")
	t.eq(PD.sprite_k(4, 0xe8), 0x7000 - 24 * 16, "R13: the +0x15 & 4 arm uses (s8)+0x3b << 4 (the worship puff's 0xe8)")


func _shader_pins(t) -> void:
	var sm := FileAccess.get_file_as_string("res://render/swarm_marks.gdshader")
	var ss := FileAccess.get_file_as_string("res://render/sunk_sprite.gdshader")
	for pair in [[sm, "swarm_marks", "-128.0"], [ss, "sunk_sprite", "-300.0"]]:
		var src: String = pair[0]
		t.check(src.contains("uniform float bias_units = %s;" % pair[2]),
			"R13: %s's bias is the insert's (%s)" % [pair[1], pair[2]])
		t.check(src.contains("(dd + 112.0 + bias_units) * (256.0 / 255.0) / 256.0"),
			"R13: %s writes PainterDepth.zbuffer_depth_wu's depth" % pair[1])
		t.check(src.contains("CAMERA_POSITION_WORLD.y / -fy"),
			"R13: %s measures the pivot from the camera (it looks at sea level)" % pair[1])
	t.check(not sm.contains("depth_pull_wu"), "R13: the 1.5 wu swarm stand-in is gone")
	t.check(not ss.contains("PULL_MARGIN") and not ss.contains("sin_el"),
		"R13: the sunk sprite's margin and elevation floor are gone")
	var main := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main.contains("PainterDepth.BIAS_SHADOW)") and main.contains("set_shader_parameter(\"bias_units\""),
		"R13: the ground shadow's material carries opcode 0x0f's bias (-192, 0x46f969)")


# --- R12: the census per triangle --------------------------------------------

func _census(t) -> void:
	var W = load("res://sim/World.gd")
	var w = W.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 12
	for i in range(128 * 128):
		w.alt[i] = rng.randi_range(0, 900) if rng.randf() < 0.5 else 0
	var bad := 0
	for y in range(0, 128, 3):
		for x in range(128):
			var s := Amb.split_raw(w.get_alt(x, y), w.get_alt(x + 1, y),
				w.get_alt(x, y + 1), w.get_alt(x + 1, y + 1))
			if s != EP.split_bit(w, x, y):
				bad += 1
	t.eq(bad, 0, "R12: the census's split equals FUN_0044df40's (EnginePhysics.split_bit)")
	t.eq(GM.view_depth_units(1.0, 0, 1.0, 0.0), 256, "R12: one cell along is 256 depth units")
	t.eq(GM.view_depth_units(0.0, 1024, 0.0, 1.0), -1024, "R12: altitude is raw units (1024 = 4 cells)")
	# A flat world, all land: every cell's two triangles share their depths'
	# arrangement, and the near/far split is the triangle buckets' midpoint.
	var alt := PackedInt32Array()
	alt.resize(128 * 128)
	alt.fill(100)
	var shape := {"quad": false, "r": 12.0}
	var cp := cos(0.356)
	var sp := sin(0.356)
	var c: Dictionary = Amb.ground_census(alt, Vector2(64.5, 64.5), Vector2(0.0, 1.0), cp, sp, shape, false)
	t.eq(int(c.tris), 2 * int(c.cells), "R12: two triangles a drawn cell")
	t.check(int(c.near) > 0 and int(c.near) < int(c.tris), "R12: some, not all, triangles are near (%s)" % str(c))
	t.eq(int(c.near), int(c.low), "R12: flat low land: every near triangle counts low")
	# Brute force over the same region: the near rule on the buckets.
	t.eq([int(c.bmin), int(c.bmax), int(c.near)], _flat_brute(cp, sp, Callable()),
		"R12: the census is the per-triangle bucket rule over the region (min, max, near)")
	# Building marker cells push their triangles 0x100 units (16 buckets)
	# farther (vertex flag 0x40, 0x46e99e).
	var marked := func(gx: int, gy: int) -> bool: return gy < 64
	var cm: Dictionary = Amb.ground_census(alt, Vector2(64.5, 64.5), Vector2(0.0, 1.0), cp, sp, shape, false, -1, marked)
	t.eq([int(cm.bmin), int(cm.bmax), int(cm.near)], _flat_brute(cp, sp, marked),
		"R12: marked (building) vertices push their triangles 16 buckets farther")
	t.check(int(cm.near) != int(c.near) or int(cm.bmin) != int(c.bmin), "R12: ...which moves the census")
	# One cell can be split between near and far: an odd count is possible
	# (the old per-cell-centre census always counted in twos).
	var odd := false
	for fy in range(0, 16):
		var foc := Vector2(64.5, 64.0 + float(fy) / 16.0)
		var cc: Dictionary = Amb.ground_census(alt, foc, Vector2(0.0, 1.0), cp, sp, shape, false)
		if int(cc.near) % 2 == 1:
			odd = true
	t.check(odd, "R12: a cell's two triangles can fall on either side of the midpoint")


# The flat-world reference for _census: the region r = 12 round (64.5, 64.5),
# looking +y, every corner at altitude 100 (split clear: triangles (a, c, d)
# and (a, d, b)). Returns [bmin, bmax, near].
func _flat_brute(cp: float, sp: float, marked: Callable) -> Array:
	var bmin := 1 << 30
	var bmax := 0
	var bs: Array = []
	for dy in range(-13, 14):
		for dx in range(-13, 14):
			var x := 64 + dx
			var y := 64 + dy
			var ex := float(x) + 0.5 - 64.5
			var ey := float(y) + 0.5 - 64.5
			if ex * ex + ey * ey > 144.0:
				continue
			var l0 := ey - 0.5
			var da := GM.view_depth_units(l0, 100, cp, sp)
			var dc := GM.view_depth_units(l0 + 1.0, 100, cp, sp)
			var fr0 := marked.is_valid() and bool(marked.call(x, y))
			var fr1 := marked.is_valid() and bool(marked.call(x, y + 1))
			var b1 := Amb.ground_bucket(da, dc, dc, fr0 or fr1)
			var b2 := Amb.ground_bucket(da, dc, da, fr0 or fr1)
			bs.append(b1)
			bs.append(b2)
			bmin = mini(bmin, mini(b1, b2))
			bmax = maxi(bmax, maxi(b1, b2))
	var mid := Amb.near_mid(bmin, bmax)
	var near := 0
	for b in bs:
		if int(b) < mid:
			near += 1
	return [bmin, bmax, near]


# --- R8 and U18: filled in below ---------------------------------------------

func _overview_r8(t) -> void:
	# popTB's rect fill 0x518720: the half-open [l, r) x [t, b).
	t.eq(PO.poptb_rect(10, 20, 18, 24), Rect2(10, 20, 8, 4),
		"R8: popTB's preacher bar {x-4, y-2, x+4, y+2} fills 8 x 4 (0x518720)")
	# Its frame 0x5157c0: four spans, a pinwheel covering the border once.
	var cover := {}
	var dup := 0
	for q in PO.poptb_frame_rects(10, 20, 18, 24):
		for p in PO._rect_px(q):
			if cover.has(p):
				dup += 1
			cover[p] = true
	var border := 0
	for j in range(20, 24):
		for i in range(10, 18):
			var on := i == 10 or i == 17 or j == 20 or j == 23
			if on:
				border += 1
			if on != cover.has(Vector2i(i, j)):
				dup += 1000
	t.eq([dup, cover.size(), border], [0, 20, 20],
		"R8: popTB's frame covers the border of [l, r) x [t, b) once per pixel (0x5157c0)")
	# Flag 8 compounds where two primitives cover a pixel: the preacher's
	# bars cross, and both frames run through the corner of the crossing.
	var ch: Dictionary = PO.ghost_chains(PO.poptb_mark_layers(4, 50, 50, 0xdc, 172))
	t.eq(Array(ch[Vector2i(48, 48)]), [0xdc, 0xdc, 172, 172],
		"R8: the preacher's crossing corner is rewritten fill, fill, frame, frame")
	t.eq(Array(ch[Vector2i(47, 49)]), [0xdc],
		"R8: ...a bar's interior once")
	t.check(not ch.has(Vector2i(54, 49)), "R8: ...and nothing at x+4 (half-open)")
	# The ghost table is converted and oriented row = drawn, column = under:
	# its entries sit near (34 pal[row] + 66 pal[col]) / 100.
	var img := Image.load_from_file("res://gamedata/landscape/ghostidx_0.png")
	var pimg := Image.load_from_file("res://gamedata/landscape/palette_0.png")
	t.check(img != null and pimg != null, "R8: ghostidx_0.png (tools/convert_landscape.py) and palette_0.png load")
	if img == null or pimg == null:
		return
	img.convert(Image.FORMAT_R8)
	var tab := img.get_data()
	t.eq(tab.size(), 65536, "R8: the ghost table is 256 x 256")
	var err := 0.0
	var err_t := 0.0
	var rng := RandomNumberGenerator.new()
	rng.seed = 8
	for k in range(600):
		var a := rng.randi_range(0, 255)
		var b := rng.randi_range(0, 255)
		var pa := pimg.get_pixel(a, 0)
		var pb := pimg.get_pixel(b, 0)
		var mix := Color(floorf((34.0 * pa.r8 + 66.0 * pb.r8) / 100.0),
			floorf((34.0 * pa.g8 + 66.0 * pb.g8) / 100.0), floorf((34.0 * pa.b8 + 66.0 * pb.b8) / 100.0))
		var g := pimg.get_pixel(PO.ghost_apply(tab, b, PackedInt32Array([a])), 0)
		var gt := pimg.get_pixel(tab[(b << 8) | a], 0)
		err += absf(g.r8 - mix.r) + absf(g.g8 - mix.g) + absf(g.b8 - mix.b)
		err_t += absf(gt.r8 - mix.r) + absf(gt.g8 - mix.g) + absf(gt.b8 - mix.b)
	t.check(err / 600.0 < 24.0 and err_t > 2.0 * err,
		"R8: ghost_apply(T, under, [drawn]) lands near 34%% drawn over 66%% under (mean |d| %.1f; transposed %.1f)" % [err / 600.0, err_t / 600.0])
	var src := FileAccess.get_file_as_string("res://render/PlanetOverview.gd")
	var pm := src.substr(src.find("func _person_mark("), 1600)
	t.check(pm.contains("poptb_rect(") and pm.contains("poptb_frame_rects(") and not pm.contains("+ 1)"),
		"R8: the popTB look's rects and frames use the half-open boxes")
	var pr := src.substr(src.find("func _person(ci"), 1800)
	t.check(pr.contains("if _ghost_ok:") and pr.contains("GHOST_ALPHA_POPTB") and not pr.contains("= GHOST_ALPHA\n"),
		"R8: a popTB ghost goes through the ghost table, else 34%, never D3D's 85/255")
	var gs := FileAccess.get_file_as_string("res://render/overview_ghost.gdshader")
	t.check(gs.contains("texelFetch(ghost_tex, ivec2(idx, s), 0)"),
		"R8: the shader folds T[drawn][under] (row drawn, column under) as ghost_apply")


func _ring_u18(t) -> void:
	# The whole tables agree with the closure the black-start raster used:
	# plscv[ramp][lvl][idx[j]] == idx[lookup[ramp][lvl][j]] (themes agree there).
	var sh = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/panel/planet_shades.json"))
	var rbr: Dictionary = (sh as Dictionary).get("ring_brush", {}) if sh is Dictionary else {}
	var PS = load("res://ui/PlanetSelect.gd")
	var ps = PS.new()
	t.check(ps._load_ring_full("1"), "U18: plscv_1.png / plspl_1.png (tools/convert_panel.py) load")
	var bad := 0
	var idx: Array = rbr.get("index", [])
	var lk: Array = rbr.get("lookup", [])
	for kr in range(3):
		var tab: PackedByteArray = ps._ring_tabs[kr]
		for l in range(1, 32):
			for j in range(idx.size()):
				if tab[l * 256 + int(idx[j])] != int(idx[int(lk[kr][l][j])]):
					bad += 1
	t.check(idx.size() == 39 and bad == 0, "U18: the whole plscv ramps hold the black-start closure (%d of %d entries differ)" % [bad, 3 * 31 * idx.size()])
	# A star under a ring: the frame holds its index, and the stamp's lookup
	# runs over it, not over black.
	var star_idx := 0x72
	var star_col: Color = ps._ring_pal[star_idx]
	var want_idx: int = ps.ring_index_of(star_col)
	var buf := PackedByteArray()
	buf.resize(640 * 480)
	var need := PackedInt32Array([240 * 640 + 320])
	ps._ring_bodies = [[100.0, Vector2(400.5, 300.5), 6.0, ps._ring_pal[0x30], false]]
	ps._prefill_ring_frame(buf, [[500.0, 0, Vector2(320, 240), star_col]], need)
	t.eq(buf[240 * 640 + 320], want_idx, "U18: a star's pixel enters the frame as its palette index")
	var need2 := PackedInt32Array([300 * 640 + 400, 300 * 640 + 420])
	ps._prefill_ring_frame(buf, [], need2)
	t.eq([buf[300 * 640 + 400], buf[300 * 640 + 420]], [ps.ring_index_of(ps._ring_pal[0x30]), 0],
		"U18: a body's disc enters the frame where a ring will touch it, nothing beyond it")
	var rr = RB.new()
	rr.setup(640, 480, 640)
	rr.buf = buf
	rr.tab = ps._ring_tabs[2]
	rr.line(320, 240, 16000, 320, 240, 16000)                # one stamp at zq = 250
	var l := 256 - (32000 >> 7)                               # the centre's level, 6
	var want: int = rr.tab[l * 256 + want_idx]
	t.eq(rr.buf[240 * 640 + 320], want, "U18: the stamp's centre rewrites the star's index (T[6][star]), not black's")
	t.check(want != int(rr.tab[l * 256]), "U18: ...which differs from the ring over black (%d vs %d)" % [want, int(rr.tab[l * 256])])
	ps.free()
