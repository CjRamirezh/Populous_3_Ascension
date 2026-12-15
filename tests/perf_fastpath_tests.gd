extends RefCounted
#
# Fast paths written for frame cost (2026-10-24 perf pass), each held to the
# slow reference it replaced. A fast path that is "nearly" the same is a
# behaviour change; these check EXACT equality over many random cases, and the
# reference functions stay in the tree as the definition. run_tests.gd's
# test_perf_fastpaths hands itself in as `t`.

const PopWorld = preload("res://sim/World.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const SkyBackdrop = preload("res://render/SkyBackdrop.gd")
const SwarmMarks3D = preload("res://render/SwarmMarks3D.gd")
const SpellShot = preload("res://sim/SpellShot.gd")


func run(t) -> void:
	print("\n[perf fast paths]")
	_drawn_ground(t)
	_sky_mesh_memo(t)
	_swarm_points(t)


# GlobeMesh._drawn_ground_y / pick_flat_terrain / _flat_ray_blocked against
# _drawn_ground_at / pick_flat_terrain_reference / flat_ray_blocked_reference.
func _drawn_ground(t) -> void:
	var was := [GlobeMesh.flat, GlobeMesh.origin, GlobeMesh.curve_k,
		GlobeMesh.curve_fwd, GlobeMesh.curve_sinp, GlobeMesh.curve_cosp]
	GlobeMesh.flat = true
	var rng := RandomNumberGenerator.new()
	rng.seed = 0x5eed
	var w := PopWorld.new()
	# Hills of several heights, some straddling the wrap seam.
	for hill in range(14):
		var cx := rng.randi_range(0, 127)
		var cy := rng.randi_range(0, 127)
		var top := rng.randi_range(100, 1024)
		var rad := rng.randf_range(4.0, 18.0)
		for y in range(cy - 20, cy + 21):
			for x in range(cx - 20, cx + 21):
				var d := Vector2(x - cx, y - cy).length()
				var a := int(clampf(float(top) * (1.0 - d / rad), 0.0, float(top)))
				if a > w.get_alt(x, y):
					w.set_alt(x, y, a)
	var y_bad := 0
	var y_n := 0
	var pick_bad := 0
	var pick_hits := 0
	var pick_n := 0
	var occ_bad := 0
	var occ_true := 0
	var occ_n := 0
	for view in range(24):
		GlobeMesh.origin = Vector2(rng.randf_range(0.0, 128.0), rng.randf_range(0.0, 128.0))
		var yaw := rng.randf_range(0.0, TAU)
		GlobeMesh.curve_fwd = Vector2(sin(yaw), cos(yaw))
		var pitch := rng.randf_range(0.15, 1.4)
		GlobeMesh.curve_sinp = sin(pitch)
		GlobeMesh.curve_cosp = cos(pitch)
		GlobeMesh.curve_k = 0.0 if view % 5 == 0 else rng.randf_range(0.0005, 0.01)
		var o := GlobeMesh.origin
		# Samples: the per-sample lookup, exact.
		for i in range(200):
			var p := Vector3(o.x + rng.randf_range(-40, 40), rng.randf_range(-3.0, 9.0),
				-(o.y + rng.randf_range(-40, 40)))
			y_n += 1
			if GlobeMesh._drawn_ground_y(w, p) != float(GlobeMesh._drawn_ground_at(w, p)[1]):
				y_bad += 1
		# Rays: picks and occlusion, exact.
		for i in range(30):
			var eye := Vector3(o.x + rng.randf_range(-20, 20),
				rng.randf_range(2.0, 30.0) if i % 2 == 0 else rng.randf_range(0.5, 5.0),
				-(o.y + rng.randf_range(-20, 20)))
			var aim := Vector3(o.x + rng.randf_range(-30, 30), rng.randf_range(0.0, 4.0) if i % 2 == 0 else 0.1,
				-(o.y + rng.randf_range(-30, 30)))
			var rd := (aim - eye).normalized()
			var a = GlobeMesh.pick_flat_terrain(w, eye, rd)
			var b = GlobeMesh.pick_flat_terrain_reference(w, eye, rd)
			pick_n += 1
			if typeof(a) != typeof(b) or (a != null and a != b):
				pick_bad += 1
			elif a != null:
				pick_hits += 1
			occ_n += 1
			var oa := GlobeMesh.flat_ray_blocked(w, eye, aim)
			if oa != GlobeMesh.flat_ray_blocked_reference(w, eye, aim):
				occ_bad += 1
			elif oa:
				occ_true += 1
	t.eq(y_bad, 0, "_drawn_ground_y equals _drawn_ground_at's y to the bit (%d samples)" % y_n)
	t.eq(pick_bad, 0, "pick_flat_terrain equals the reference march (%d rays, %d hits)"
		% [pick_n, pick_hits])
	t.check(pick_hits > pick_n / 2, "...and most of those rays hit something (%d/%d)" % [pick_hits, pick_n])
	t.eq(occ_bad, 0, "_flat_ray_blocked equals the reference march (%d rays, %d blocked)"
		% [occ_n, occ_true])
	t.check(occ_true > 20 and occ_true < occ_n - 20,
		"...and the rays are a mix of blocked and clear (%d of %d blocked)" % [occ_true, occ_n])
	# The pick's one-entry memo: the same ray twice is one answer, and a raw
	# alt[] write under an unchanged ray is seen (the reference agrees after).
	GlobeMesh.origin = Vector2(64, 50)
	GlobeMesh.curve_fwd = Vector2(0.0, 1.0)
	GlobeMesh.curve_sinp = sin(0.45)
	GlobeMesh.curve_cosp = cos(0.45)
	GlobeMesh.curve_k = 0.004
	var meye := Vector3(64.0, 12.0, -40.0)
	var mrd := (Vector3(64.0, 0.0, -60.0) - meye).normalized()
	var m1 = GlobeMesh.pick_flat_terrain(w, meye, mrd)
	t.eq(GlobeMesh.pick_flat_terrain(w, meye, mrd), m1, "pick memo: the same ray twice, the same cell")
	var hit_g: Vector2 = m1 if m1 != null else Vector2(64, 60)
	for dy in range(-3, 4):
		for dx in range(-3, 4):
			w.alt[PopWorld.idx(int(hit_g.x) + dx, int(hit_g.y) + dy)] = 1600
	var m2 = GlobeMesh.pick_flat_terrain(w, meye, mrd)
	t.eq(m2, GlobeMesh.pick_flat_terrain_reference(w, meye, mrd),
		"pick memo: a raw alt[] write under the same ray is seen")
	t.check(m2 != m1, "...and it moved the answer (%s -> %s)" % [str(m1), str(m2)])
	# The height bound sees ANY writer, not just set_alt.
	var w2 := PopWorld.new()
	GlobeMesh.curve_cosp = 0.8
	t.eq(GlobeMesh.drawn_top_wu(w2), 0.0, "an empty world's ground top is sea level")
	w2.alt[77] = 512
	t.eq(GlobeMesh.drawn_top_wu(w2), 2.0, "a direct alt[] write moves the bound (512 -> 2 wu)")
	w2.set_alt(3, 3, 1024)
	t.eq(GlobeMesh.drawn_top_wu(w2), 4.0, "so does set_alt (1024 -> 4 wu)")
	GlobeMesh.flat = was[0]
	GlobeMesh.origin = was[1]
	GlobeMesh.curve_k = was[2]
	GlobeMesh.curve_fwd = was[3]
	GlobeMesh.curve_sinp = was[4]
	GlobeMesh.curve_cosp = was[5]


# SkyBackdrop.mesh_uniforms is memoised on its quantised inputs: whatever the
# memo returns must equal a fresh build, it must hand back the SAME dict while
# nothing moved (Main skips re-sending on that), and a new one when anything did.
func _sky_mesh_memo(t) -> void:
	var lens: PackedInt32Array = SkyBackdrop.load_lens()
	if lens.is_empty():
		t.skipped += 1
		return
	var sb = SkyBackdrop.new()
	var bad := 0
	var same_ok := true
	var fresh_ok := true
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	for i in range(40):
		sb.angle = rng.randf_range(0.0, 2048.0)
		sb.acc_u = rng.randf_range(-3000.0, 3000.0)
		sb.acc_v = rng.randf_range(-3000.0, 3000.0)
		var w := 640 + 64 * (i % 5)
		var a: Dictionary = sb.mesh_uniforms(lens, w, 480, 195)
		var ang := int(roundf(sb.angle)) & 0x7ff
		var ou: int = (int(floorf(-sb.acc_u)) & 0xffff) << 9
		var ov: int = (int(floorf(-sb.acc_v)) & 0xffff) << 9
		var ref: Dictionary = sb.mesh_uniforms_uncached(lens, ang, ou, ov, w, 480, 195)
		if a != ref:
			bad += 1
		same_ok = same_ok and is_same(sb.mesh_uniforms(lens, w, 480, 195), a)
		# Same angle, moved origin: the zero-origin uv cache is reused.
		sb.acc_u -= 1.0 + float(i)
		sb.acc_v += 3.0 * float(i)
		var moved: Dictionary = sb.mesh_uniforms(lens, w, 480, 195)
		fresh_ok = fresh_ok and not is_same(moved, a)
		ou = (int(floorf(-sb.acc_u)) & 0xffff) << 9
		ov = (int(floorf(-sb.acc_v)) & 0xffff) << 9
		if moved != sb.mesh_uniforms_uncached(lens, ang, ou, ov, w, 480, 195):
			bad += 1
	t.eq(bad, 0, "sky mesh memo: every memoised answer equals a fresh build")
	t.check(same_ok, "sky mesh memo: unchanged inputs hand back the same dict")
	t.check(fresh_ok, "sky mesh memo: a moved origin builds a new one")


# SwarmMarks3D.set_marks_units puts each mark where Main._shot_world_pos would:
# SpellShot.units_to_cell_f / units_to_alt into GlobeMesh.flat_pos, exactly.
func _swarm_points(t) -> void:
	var was := [GlobeMesh.flat, GlobeMesh.origin, GlobeMesh.curve_k,
		GlobeMesh.curve_fwd, GlobeMesh.curve_sinp, GlobeMesh.curve_cosp]
	GlobeMesh.flat = true
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	var mm = SwarmMarks3D.new()
	var bad := 0
	var n := 0
	for view in range(10):
		GlobeMesh.origin = Vector2(rng.randf_range(0.0, 128.0), rng.randf_range(0.0, 128.0))
		var yaw := rng.randf_range(0.0, TAU)
		GlobeMesh.curve_fwd = Vector2(sin(yaw), cos(yaw))
		var pitch := rng.randf_range(0.15, 1.4)
		GlobeMesh.curve_sinp = sin(pitch)
		GlobeMesh.curve_cosp = cos(pitch)
		GlobeMesh.curve_k = 0.0 if view % 4 == 0 else rng.randf_range(0.0005, 0.01)
		var xs := PackedInt32Array()
		var ys := PackedInt32Array()
		var zs := PackedInt32Array()
		var cols := PackedColorArray()
		for i in range(100):
			xs.append(rng.randi_range(0, 0xffff))
			ys.append(rng.randi_range(0, 0xffff))
			zs.append(rng.randi_range(0, 1400))
			cols.append(Color.BLACK)
		mm.set_marks_units(xs, ys, zs, cols, false)
		for i in range(xs.size()):
			n += 1
			var h := SpellShot.units_to_alt(zs[i]) / float(PopWorld.MAX_ALT) * GlobeMesh.height_wu()
			var ref := GlobeMesh.flat_pos(SpellShot.units_to_cell_f(xs[i]),
				SpellShot.units_to_cell_f(ys[i]), h)
			if mm.mark_point(i) != ref:
				bad += 1
	t.eq(bad, 0, "swarm marks: set_marks_units lands every mark on _shot_world_pos's point (%d marks)" % n)
	t.eq(mm.count, 100, "swarm marks: one instance per mark")
	mm.free()
	GlobeMesh.flat = was[0]
	GlobeMesh.origin = was[1]
	GlobeMesh.curve_k = was[2]
	GlobeMesh.curve_fwd = was[3]
	GlobeMesh.curve_sinp = was[4]
	GlobeMesh.curve_cosp = was[5]
