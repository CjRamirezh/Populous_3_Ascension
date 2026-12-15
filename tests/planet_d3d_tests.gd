extends RefCounted
#
# The D3D planet-select screen (ui/PlanetD3D.gd, ui/PlanetSelect.gd): the
# sphere tessellator, the vertex shade, the corona annuli and the ring ribbon,
# held to D3DPopTB.exe's own routines (gamedata/oracle/dec4_d3d_body_draw.json
# and dec4_d3d_sphere_shade.json, made by tools/oracle_cases.py), plus the
# reachability pins for the four textures. Bodies here; run_tests.gd's
# test_planet_d3d hands itself in as `t`.

const PlanetD3D = preload("res://ui/PlanetD3D.gd")


func run(t) -> void:
	print("\n[D3D planet select]")
	_f32(t)
	_shade_oracle(t)
	_body_oracle(t)
	_ribbon(t)
	_wiring(t)
	_orbits(t)
	_body_depth_oracle(t)
	_sphere_depth(t)
	_ring_ztest(t)


func _f32(t) -> void:
	t.close(PlanetD3D.f32(0.1), 0.10000000149011612, 1e-15, "f32(0.1) is the float32 nearest 0.1")
	t.close(PlanetD3D.f32(1.0 / 3.0), 0.3333333432674408, 1e-15, "f32(1/3)")
	t.close(PlanetD3D.f32(3.14159265358979), 3.1415927410125732, 1e-15, "f32(pi)")
	var lod := PlanetD3D.lod_table()
	t.eq(lod.size(), 9, "the LOD table has nine rows (0x4e3450)")
	t.close(lod[3], 0.3141592741012573, 1e-12, "row 3 is pi/10 as the exe stores it")


# 0x4e35c0 against the engine, 3,000 screen points.
func _shade_oracle(t) -> void:
	var doc: Dictionary = t._oracle("dec4_d3d_sphere_shade")
	if doc.is_empty():
		return
	var bad := 0
	var first := ""
	for c in doc["cases"]:
		var got := PlanetD3D.shade(float(c[3]), float(c[4]), float(c[0]), float(c[1]), float(c[2]))
		if got != int(c[5]):
			bad += 1
			if first == "":
				first = "%s -> ours %d engine %d" % [str(c), got, int(c[5])]
	t.eq(bad, 0, "the vertex shade agrees with 0x4e35c0 on all %d cases %s" % [(doc["cases"] as Array).size(), first])


# The whole body draw: ring plan, vertices, triangles, texture coordinates,
# colours, and the sun's corona annuli.
func _body_oracle(t) -> void:
	var doc: Dictionary = t._oracle("dec4_d3d_body_draw")
	if doc.is_empty():
		return
	var checked := 0
	var bad_verts := 0
	var bad_tris := 0
	var bad_uv := 0
	var bad_col := 0
	var bad_cor := 0
	var drew_none_ok := true
	for case in doc["cases"]:
		var spec: Array = case[0]
		var log: Array = case[1]
		var tex := int(spec[0])
		var sx := float(spec[1])
		var sy := float(spec[2])
		var R := float(spec[3])
		var phase := float(spec[6])
		var v0 := float(spec[7])
		var gspec := int(spec[9]) != 0
		var draws: Array = []
		for e in log:
			if e[0] == "draw":
				draws.append(e)
		if R >= PlanetD3D.NOT_DRAWN_AT or draws.is_empty():
			drew_none_ok = drew_none_ok and draws.is_empty() and PlanetD3D.tessellate(sx, sy, R).is_empty() \
				and R >= PlanetD3D.NOT_DRAWN_AT
			continue
		var tess := PlanetD3D.tessellate(sx, sy, R)
		var sphere: Array = draws[0]
		var verts: Array = sphere[4]
		var pts: PackedVector2Array = tess["pts"]
		if pts.size() != verts.size():
			bad_verts += 1
			continue
		var theta: PackedFloat64Array = tess["theta"]
		var dir: PackedVector2Array = tess["dir"]
		for k in range(verts.size()):
			var v: Array = verts[k]
			if absf(pts[k].x - float(v[0])) > 0.01 or absf(pts[k].y - float(v[1])) > 0.01:
				bad_verts += 1
				break
		# texture coordinates: a planet's are U0 - s*theta*dx; the sun's carry
		# +-0.03 of shimmer on top of (0 - 0.5*theta*dx).
		var sc := 0.5 if tex == 0 else 0.25
		var u0 := 0.0 if tex == 0 else phase
		var vv0 := 0.0 if tex == 0 else v0
		var tol := 0.0301 if tex == 0 else 0.002
		for k in range(verts.size()):
			var uv := PlanetD3D.sphere_uv(theta[k], dir[k], u0, vv0, sc)
			var v: Array = verts[k]
			if absf(uv.x - float(v[6])) > tol or absf(uv.y - float(v[7])) > tol:
				bad_uv += 1
				break
		for k in range(verts.size()):
			var v: Array = verts[k]
			var s := PlanetD3D.shade(pts[k].x, pts[k].y, sx, sy, R)
			var g := PlanetD3D.vertex_grey(s, gspec)
			var diff := int(v[4]) & 0xff
			var spc := int(v[5]) & 0xff
			if diff != int(g[0]) or spc != int(g[1]):
				bad_col += 1
				break
		var want_tris := _tri_set(sphere[5])
		var mine_tris := _tri_set(tess["idx"])
		if want_tris != mine_tris:
			bad_tris += 1
		checked += 1
		if tex == 0:
			bad_cor += _corona_bad(t, draws, sx, sy, R)
	t.check(checked >= 8, "body draw: %d fixture cases checked" % checked)
	t.check(drew_none_ok, "body draw: R >= 256 draws nothing, and ours tessellates nothing")
	t.eq(bad_verts, 0, "body draw: ring plan and every vertex position match 0x4e3bc0")
	t.eq(bad_tris, 0, "body draw: the zipper's triangles match (as unordered triples)")
	t.eq(bad_uv, 0, "body draw: u = U0 - s*theta*dx, v = V0 + s*theta*dy match the vertices")
	t.eq(bad_col, 0, "body draw: shade, diffuse grey and specular match the vertices")
	t.eq(bad_cor, 0, "body draw: the corona's segment count, annuli and indices match")
	# Nothing below one pixel: R < 2 draws no triangles (the fixture sweep found
	# R = 1.0 and 1.5 empty).
	t.check(PlanetD3D.tessellate(0.0, 0.0, 1.5).is_empty(), "a body under 2 px tessellates nothing")
	t.check(PlanetD3D.tessellate(0.0, 0.0, 255.9).size() > 0, "255.9 px is the largest drawn")
	t.check(PlanetD3D.tessellate(0.0, 0.0, 256.0).is_empty(), "256 px draws nothing")


static func _tri_set(idx) -> Dictionary:
	var out := {}
	for i in range(0, idx.size(), 3):
		var tri := [int(idx[i]), int(idx[i + 1]), int(idx[i + 2])]
		tri.sort()
		var key := "%d,%d,%d" % [tri[0], tri[1], tri[2]]
		out[key] = int(out.get(key, 0)) + 1
	return out


func _corona_bad(t, draws: Array, sx: float, sy: float, R: float) -> int:
	var n := PlanetD3D.corona_segments(R)
	var bad := 0
	if draws.size() != 3:
		return 1
	var S := 0.2 * R
	for ann in range(2):
		var d: Array = draws[1 + ann]
		var verts: Array = d[4]
		if verts.size() != 2 * (n + 1):
			return 1
		var r_in := R - 0.2 * S if ann == 0 else R - S
		var r_out := R + S if ann == 0 else R - 0.2 * S
		var a := PlanetD3D.annulus(sx, sy, r_in, r_out, n)
		var ap: PackedVector2Array = a["pts"]
		for k in range(ap.size()):
			var v: Array = verts[k]
			if absf(ap[k].x - float(v[0])) > 0.02 or absf(ap[k].y - float(v[1])) > 0.02:
				bad += 1
				break
		var want := PackedInt32Array(d[5])
		if want != a["idx"]:
			bad += 1
	return bad


# The ring ribbon (0x456164) against the object painter 0x455810 run in Unicorn
# (dec4_d3d_ring: 15 loops, three ring states, points behind the eye, ribbons
# thinner and wider than a pixel), then the DECODED rules on synthetic loops.
func _ring_oracle(t) -> void:
	var doc: Dictionary = t._oracle("dec4_d3d_ring")
	if doc.is_empty():
		return
	var bad_pos := 0
	var bad_col := 0
	var bad_uv := 0
	var bad_idx := 0
	var compared := 0
	for case in doc["cases"]:
		var state := int(case[0])
		var q: Array = []
		for p in case[1]:
			q.append(Vector3(float(p[0]), float(p[1]), float(p[2])))
		q.append(q[0])
		var verts: Array = case[2]
		var rb := PlanetD3D.ribbon(q, state, 400.0)
		var pts: PackedVector2Array = rb["pts"]
		var uv: PackedVector2Array = rb["uv"]
		var grey: PackedInt32Array = rb["grey"]
		var n := q.size() - 1
		for i in range(n + 1):
			var cur := i if i < n else 0
			var nxt := (cur + 1) % n
			var prv := (cur - 1 + n) % n
			if (q[cur] as Vector3).z <= 0.0:
				continue
			for side in range(2):
				var v: Array = verts[2 * i + side]
				var ok_nb := (q[nxt] as Vector3).z > 0.0 and (q[prv] as Vector3).z > 0.0
				if ok_nb and (absf(pts[2 * i + side].x - float(v[0])) > 0.03
						or absf(pts[2 * i + side].y - float(v[1])) > 0.03):
					bad_pos += 1
				if grey[2 * i + side] != (int(v[2]) & 0xff):
					bad_col += 1
				if absf(uv[2 * i + side].x - float(v[3])) > 1e-4 \
						or absf(uv[2 * i + side].y - float(v[4])) > 1e-4:
					bad_uv += 1
				compared += 1
		var want := PackedInt32Array()
		for i in rb["quads"]:
			var k: int = 2 * int(i)
			want.append_array(PackedInt32Array([k, k + 2, k + 1, k + 2, k + 3, k + 1]))
		if want != PackedInt32Array(case[3]):
			bad_idx += 1
	t.check(compared > 2000, "ring ribbon: %d vertices compared" % compared)
	t.eq(bad_pos, 0, "ring ribbon: both side vertices match 0x456164 (perpendicular, octagonal length, half-width focal/z)")
	t.eq(bad_col, 0, "ring ribbon: the depth-faded grey matches")
	t.eq(bad_uv, 0, "ring ribbon: u = 0.3 and the band's v (thin ribbons take the middle) match")
	t.eq(bad_idx, 0, "ring ribbon: the triangle indices match, culled segments dropped")


func _ribbon(t) -> void:
	_ring_oracle(t)
	# A circle of 100 points, radius 100 at depth 500, centred on (320, 240).
	var q: Array = []
	for i in range(100):
		var a := TAU * float(i) / 100.0
		q.append(Vector3(320.0 + 100.0 * cos(a), 240.0 + 100.0 * sin(a), 500.0))
	q.append(q[0])
	var rb := PlanetD3D.ribbon(q, 2, 400.0)
	var pts: PackedVector2Array = rb["pts"]
	t.eq(pts.size(), 202, "ribbon: two vertices for each of the 101 loop entries")
	t.eq((rb["quads"] as PackedInt32Array).size(), 100, "ribbon: a quad per segment, 100 in all")
	# half width = focal / z = 0.8 px, so BOTH edges take the band's middle (<= 1 px)
	var uv: PackedVector2Array = rb["uv"]
	t.close(uv[0].y, 0.5078125 + (0.0625 + 0.171875) * 0.5, 1e-9, "ribbon: a hair-thin ribbon samples the band's middle")
	t.close(uv[0].x, 0.3, 1e-6, "ribbon: u = 0.3 across")
	# near enough to be wider than a pixel: edges differ
	var q2: Array = []
	for i in range(100):
		var a := TAU * float(i) / 100.0
		q2.append(Vector3(320.0 + 100.0 * cos(a), 240.0 + 100.0 * sin(a), 100.0))
	q2.append(q2[0])
	var rb2 := PlanetD3D.ribbon(q2, 0, 400.0)
	var uv2: PackedVector2Array = rb2["uv"]
	t.close(uv2[0].y, 0.0078125 + 0.0625, 1e-9, "ribbon: the -side edge is band + 0.0625")
	t.close(uv2[1].y, 0.0078125 + 0.171875, 1e-9, "ribbon: the +side edge is band + 0.1719")
	var p2: PackedVector2Array = rb2["pts"]
	# the ribbon is 2 * (focal / z) = 8 px wide, centred on the loop, side-on to it
	var width := p2[0].distance_to(p2[1])
	t.close(width, 8.0, 0.2, "ribbon: 2 * 400 / 100 = 8 px across (octagonal estimate within 6%)")
	var mid := (p2[0] + p2[1]) * 0.5
	t.close(mid.distance_to(Vector2(q2[0].x, q2[0].y)), 0.0, 1e-6, "ribbon: centred on the projected point")
	# Colour: 255 - ((z << 8) / 2000), z clamped to 1999.
	t.eq(PlanetD3D.ring_grey(0.0), 255, "ribbon: nearest is white")
	t.eq(PlanetD3D.ring_grey(1000.0), 255 - 128, "ribbon: z 1000 is 127")
	t.eq(PlanetD3D.ring_grey(5000.0), 255 - (1999 << 8) / 2000, "ribbon: z clamps at 1999")
	# A culled point removes the quads it touches.
	q2[10] = Vector3(0, 0, -1)
	var rb3 := PlanetD3D.ribbon(q2, 0, 400.0)
	var quads: PackedInt32Array = rb3["quads"]
	t.check(not quads.has(9) and not quads.has(10), "ribbon: a point behind the eye drops its two quads")
	t.eq(quads.size(), 98, "ribbon: ...and no others")


func _wiring(t) -> void:
	for f in ["sun", "pls", "ring", "insect"]:
		t.check(FileAccess.file_exists("res://gamedata/misc/d3d/%s.png" % f), "d3d: %s.png is converted" % f)
	var sel := FileAccess.get_file_as_string("res://ui/PlanetSelect.gd")
	# A converted asset is not a used asset: every texture has a consumer.
	t.check(sel.contains("gamedata/misc/d3d/sun.png"), "reachability: the sun body binds sun.png")
	t.check(sel.contains("gamedata/misc/d3d/ring.png"), "reachability: the orbit rings bind ring.png")
	t.check(sel.contains("gamedata/misc/d3d/pls.png") and sel.contains("corona_pls"),
		"reachability: the corona can take pls.png's gradient column")
	# The specular is the body's own (0x429350 draws the sphere with
	# SPECULARENABLE in one call, z-buffered, bodies before rings): it is drawn
	# in the body's depth slot, never as one pass over the finished frame.
	var scene := sel.substr(sel.find("func _draw_scene()"))
	scene = scene.substr(0, scene.find("\nfunc ", 10))
	t.check(scene.contains("_next_item(true)") and scene.contains("m.get(\"spec\", false)"),
		"d3d: each body's additive specular sits in the body's own depth slot")
	t.check(not sel.contains("_draw_spec"), "d3d: no separate specular pass over the finished frame")
	var main := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main.contains("planet_select.d3d_look = settings.planets") and main.contains("planet_select.corona_pls"),
		"reachability: Main hands the screen the settings")
	var Settings = load("res://Settings.gd")
	var s = Settings.new()
	t.eq(s.planets, "d3d", "settings: the D3D planet screen is the default")
	s.planets = "poptb"
	t.check(s.apply_preset("faithful"), "settings: faithful applies")
	t.eq(s.planets, "d3d", "settings: the faithful preset pins the D3D screen (the exe a GOG install runs)")
	t.eq(s.planet_corona, "vertex", "settings: ...and the vertex-alpha corona")


# EVERY BODY SITS ON ITS OWN RING (D3D 0x4125a0 places each body once a frame
# from its group's parent; 0x4122b1 builds that group's ring from the same
# parent position). For every level selected, after frames at 60 and at 4 fps:
# in world space the body is exactly its ring's radius from the ring's centre;
# on screen its projected centre lies on the projected ring; and one step moves
# every body's angle by exactly velocity * dt * 10 — once, not once per
# descendant.
func _orbits(t) -> void:
	var PS = load("res://ui/PlanetSelect.gd")
	var ps = PS.new()
	ps._load()
	if not ps.have_data():
		t.check(false, "orbits: plsdata.json loads")
		ps.free()
		return
	var worst_world := 0.0
	var worst_px := 0.0
	var worst_at := ""
	var bad_adv := 0
	var first_adv := ""
	var checked := 0
	for level in range(1, 26):
		ps.open(level)
		for f in range(120):
			ps.step(1.0 / 60.0 if f < 100 else 0.25)
		var before: Array = []
		for b in ps.bodies:
			before.append(float(b["angle"]))
		ps.step(1.0 / 60.0)
		for i in range(ps.bodies.size()):
			var b: Dictionary = ps.bodies[i]
			var want := fposmod(float(before[i]) + float(b["velocity"]) * (1.0 / 60.0) * 10.0, 360.0)
			if absf(float(b["angle"]) - want) > 1e-6:
				bad_adv += 1
				if first_adv == "":
					first_adv = "(level %d body %d: %.4f, want %.4f)" % [level, i, float(b["angle"]), want]
		for rg in ps.rings:
			var c: Vector3 = ps.bodies[int(rg["parent"])]["pos"]
			var pts: Array = ps.ring_points(rg)
			var q: Array = []
			for w in pts:
				q.append(ps.project(w))
			for m in rg["members"]:
				var p: Vector3 = ps.bodies[int(m)]["pos"]
				var dw := absf(Vector2(p.x - c.x, p.z - c.z).length() - float(rg["radius"])) + absf(p.y - c.y)
				if dw > worst_world:
					worst_world = dw
					worst_at = "level %d body %d" % [level, int(m)]
				var pc: Vector3 = ps.project(p)
				if pc.z <= 0.0 or pc.x < 0 or pc.x > 640 or pc.y < 0 or pc.y > 480:
					continue
				var best := INF
				for j in range(q.size()):
					var a: Vector3 = q[j]
					var bq: Vector3 = q[(j + 1) % q.size()]
					if a.z <= 0.0 or bq.z <= 0.0:
						continue
					best = minf(best, Geometry2D.get_closest_point_to_segment(Vector2(pc.x, pc.y),
						Vector2(a.x, a.y), Vector2(bq.x, bq.y)).distance_to(Vector2(pc.x, pc.y)))
				if best < INF:
					checked += 1
					if best > worst_px:
						worst_px = best
						worst_at = "level %d body %d (screen)" % [level, int(m)]
	t.check(worst_world < 1e-3, "orbits: every body is exactly its ring's radius from the ring's centre, all 25 selections (worst %.4f units, %s)" % [worst_world, worst_at])
	t.check(worst_px < 0.25, "orbits: every on-screen body's projected centre lies on its projected ring (worst %.3f design px over %d, %s)" % [worst_px, checked, worst_at])
	t.check(checked > 100, "orbits: ...measured %d on-screen bodies" % checked)
	t.eq(bad_adv, 0, "orbits: one frame advances each body's angle once, by velocity * dt * 10 %s" % first_adv)
	# The engine's lookup: trunc(angle * 16), 1/16-degree steps.
	t.eq(PS.orbit_dir(90.06), PS.orbit_dir(90.0), "orbits: angles are looked up in 1/16-degree steps, truncated")
	t.check(PS.orbit_dir(90.07).x < PS.orbit_dir(90.0).x, "orbits: ...and the next step starts at 90.0625")
	ps.free()


# A BODY'S DEPTH (0x455810 case 5 -> 0x429350's z and dz), held to the
# painter run whole in Unicorn (dec4_d3d_body_depth: 60 bodies, cameras pitched
# up and down): z2 = z + radius * forward.y, dz = z - z2, each * 2^-14.
func _body_depth_oracle(t) -> void:
	var doc: Dictionary = t._oracle("dec4_d3d_body_depth")
	if doc.is_empty():
		return
	var bad := 0
	var first := ""
	var n := 0
	for c in doc["cases"]:
		if c[1] == null:
			continue
		var fy := float(c[0][0])
		var cen: Array = c[0][1]
		var rad := float(c[0][2])
		var args: Array = c[1]
		var zc := float(c[0][3])
		var bd := PlanetD3D.body_depth(zc, rad, fy)
		var k := pow(2.0, -14.0)
		n += 1
		if absf(float(bd[0]) * k - float(args[4])) > 1e-7 or absf(float(bd[1]) * k - float(args[5])) > 1e-7:
			bad += 1
			if first == "":
				first = "(f.y %.3f: ours %s, engine %s)" % [fy, str(bd), str(args)]
	t.check(n >= 50, "body depth: %d engine bodies to compare" % n)
	t.eq(bad, 0, "body depth: z2 = z + radius * forward.y and dz = z - z2, as 0x455810 passes them %s" % first)
	t.eq(PlanetD3D.body_depth(100.0, 20.0, -0.5), [90.0, 10.0], "body depth: looking down, the centre is nearer than the limb")
	t.eq(PlanetD3D.body_depth(100.0, 20.0, 0.0), [100.0, 0.0], "body depth: level, the whole disc lies at the centre's depth")
	t.eq(PlanetD3D.body_depth(15.0, 20.0, -0.5), [-1.0, 16.0], "body depth: z2 <= 10 is cut to -1 (0x4569ad)")


# The depth the sphere writes, against every vertex 0x429350 emits in the
# body-draw oracle: sz = z + dz * rho / R on the sphere, z flat on the corona.
func _sphere_depth(t) -> void:
	var doc: Dictionary = t._oracle("dec4_d3d_body_draw")
	if doc.is_empty():
		return
	var bad := 0
	var n := 0
	var first := ""
	for case in doc["cases"]:
		var spec: Array = case[0]
		var sx := float(spec[1])
		var sy := float(spec[2])
		var R := float(spec[3])
		var z := float(spec[4])
		var dz := float(spec[5])
		var cover := PlanetD3D.cover_radius(R)
		var draw_k := 0
		for op in case[1]:
			if op[0] != "draw":
				continue
			for v in op[4]:
				var rho := Vector2(float(v[0]) - sx, float(v[1]) - sy).length()
				var want := float(v[2])
				var got: float
				if draw_k == 0:
					got = PlanetD3D.occluder_depth(minf(rho, cover), R, cover, z, dz, false)
				else:
					got = PlanetD3D.occluder_depth(clampf(rho, 0.8 * R, 1.2 * R), R, cover, z, dz, true)
				n += 1
				if absf(got - want) > 1e-6:
					bad += 1
					if first == "":
						first = "(R %.1f rho %.2f: ours %f, engine %f)" % [R, rho, got, want]
			draw_k += 1
	t.check(n > 1000, "sphere depth: %d engine vertices" % n)
	t.eq(bad, 0, "sphere depth: the sphere writes z + dz * rho / R and the corona z, every vertex %s" % first)
	t.check(PlanetD3D.ring_visible(5.0, 5.0) and not PlanetD3D.ring_visible(5.01, 5.0),
		"sphere depth: a ring fragment passes at LESSEQUAL")


# THE RING DIVES INTO THE PLANET, it is not painted over it. With every body
# placed as the screen places it, for each on-screen body: its ring's point at
# the body's centre (depth z) is hidden there when the camera looks down
# (the sphere wrote z2 < z), a point well outside every disc is drawn, and the
# shader that applies this holds the same test.
func _ring_ztest(t) -> void:
	var PS = load("res://ui/PlanetSelect.gd")
	var ps = PS.new()
	ps._load()
	if not ps.have_data():
		t.check(false, "ring z-test: plsdata.json loads")
		ps.free()
		return
	var hidden := 0
	var shown := 0
	var looked := 0
	var bad := ""
	for level in range(1, 26):
		ps.open(level)
		for f in range(200):
			ps.step(1.0 / 60.0)
		ps.occluders.clear()
		for i in range(ps.bodies.size()):
			ps._d3d_body(i, [])
		for o in ps.occluders:
			if float(o[5]) <= 0.0 or float(o[2]) < 4.0:
				continue
			looked += 1
			var c := Vector2(float(o[0]), float(o[1]))
			var zc := float(o[4]) + float(o[5])
			if ps.ring_pixel_visible(c, zc):
				bad = "level %d: a ring at the centre of a body (R %.1f) was drawn over it" % [level, float(o[2])]
			else:
				hidden += 1
		if ps.ring_pixel_visible(Vector2(-500, -500), 50.0):
			shown += 1
	t.check(looked > 10, "ring z-test: %d bodies looked at" % looked)
	t.eq(bad, "", "ring z-test: a ring through a body's centre is hidden by the sphere there")
	t.eq(shown, 25, "ring z-test: a ring outside every disc is drawn")
	var sh := FileAccess.get_file_as_string("res://render/planet_ring.gdshader")
	t.check(sh.contains("z.x + z.y * rho / g.z") and sh.contains("0.8 * g.z") and sh.contains("ring_z > d"),
		"ring z-test: the shader applies occluder_depth / ring_visible")
	var sel := FileAccess.get_file_as_string("res://ui/PlanetSelect.gd")
	t.check(sel.contains("_next_item(false, _ring_mat.get_rid())") and sel.contains("_set_ring_occluders()"),
		"reachability: the rings are drawn through the z-test shader")
	ps.free()


# THE EYE BUTTON TAKES A CLICK (FUN_00419d30 / FUN_00419e50, popTB: the rect
# is (0x241, 0x1ae) + sprite 11's 37x37 in the 640x480 frame, hit when
# x0 < x <= x1 and y0 < y <= y1). The control hosting the screen must cover
# the window, or the GUI routes it no mouse event at all. Clicked at the
# button's centre through the real GUI path, at 720p and at 1080p. Needs a
# live tree, so run_tests.gd runs it from _finish (test_planet_eye_click).
func eye_click(t) -> void:
	var tree: SceneTree = t
	var root: Window = tree.root
	var keep := root.size
	for sz in [Vector2i(1280, 720), Vector2i(1920, 1080)]:
		root.size = sz
		var cl := CanvasLayer.new()
		cl.layer = 120                        # Main._open_planet_select
		root.add_child(cl)
		var ps = load("res://ui/PlanetSelect.gd").new()
		cl.add_child(ps)
		if not ps.have_data():
			t.check(false, "eye click: plsdata.json loads")
			cl.free()
			break
		ps.open(3)
		t.eq(Vector2i(ps.size), sz, "eye click %dx%d: the screen's control covers the window" % [sz.x, sz.y])
		var e: Rect2i = ps.eye_rect()
		t.eq(e, Rect2i(0x241, 0x1ae, 37, 37), "eye click: the button rect is (0x241, 0x1ae) 37x37")
		var c: Vector2 = ps.design_xform() * (Vector2(e.position) + Vector2(e.size) * 0.5)
		var b := InputEventMouseButton.new()
		b.button_index = MOUSE_BUTTON_LEFT
		b.pressed = true
		b.position = c
		b.global_position = c
		root.push_input(b)
		t.check(ps.launching, "eye click %dx%d: a left click at the button's centre (%.0f, %.0f) launches" % [sz.x, sz.y, c.x, c.y])
		# ...and a click beside it does not.
		ps.launching = false
		var off := InputEventMouseButton.new()
		off.button_index = MOUSE_BUTTON_LEFT
		off.pressed = true
		off.position = ps.design_xform() * Vector2(e.position.x - 4, e.position.y + 18)
		off.global_position = off.position
		root.push_input(off)
		t.check(not ps.launching, "eye click %dx%d: a click 4 px left of the button does not" % [sz.x, sz.y])
		cl.free()
	root.size = keep
