extends RefCounted
#
# The small gaps from docs/engine/unmapped/0x401000-0x460000.md (D7, D9-D12):
# worship select/deselect (packet 0x71), the scenery footprint light bias, the
# models that always take owner colours, the eased turn to north and the
# morph-model frame modes. Its own file; run_tests.gd's test_small_gaps hands
# itself in as `t`.

const ModelLoader = preload("res://render/ModelLoader.gd")
const ModelIds = preload("res://render/ModelIds.gd")
const NorthTurn = preload("res://render/NorthTurn.gd")
const KeyTable = preload("res://sim/KeyTable.gd")


func run(t) -> void:
	print("\n[small gaps: D10 owner-tinted models]")
	_d10(t)
	print("\n[small gaps: D7 select a head's worshippers]")
	_d7(t)
	print("\n[small gaps: D9 scenery footprint light bias]")
	_d9(t)
	print("\n[small gaps: D11 eased turn to north]")
	_d11(t)
	print("\n[small gaps: D12 morph frame modes]")
	_d12(t)
	print("\n[small gaps: D13 the discovery tally and the results boxes]")
	_d13(t)
	print("\n[small gaps: the drag band's edge layer (opcode 0x1c)]")
	_drag_edge(t)
	_wp12_band_emit(t)
	_wp12_band_mesh(t)
	_wp12_band_fill_cull(t)


# --- D10: models that always take owner colours -------------------------------

func _d10(t) -> void:
	# The five file models the engine flags after loading any set but objs0-1.
	t.eq(ModelLoader.OWNER_FLAGGED_FILE_MODELS, [30, 62, 69, 143, 144],
		"D10: the engine flags file models 30, 62, 69, 143, 144")
	var want := ["obj030", "obj100", "obj107", "obj181", "obj182"]
	for w in range(2, 8):
		t.eq(ModelLoader.owner_flagged_models(w), want,
			"D10: world %d maps the five flagged file models to their world-0 twins" % w)
	t.eq(ModelLoader.owner_flagged_models(1), [], "D10: the frontend set (objs0-1) is never flagged")
	t.eq(ModelLoader.owner_flagged_models(0), want, "D10: world 0 is redirected to world 2")
	# World 8's set is different: only file model 143 has a world-0 twin (obj070,
	# a tree with no tribe tile, so the flag cannot change a pixel there).
	t.eq(ModelLoader.owner_flagged_models(8), ["obj070"], "D10: world 8 keeps only model 143")

	var ml = ModelLoader.new()
	if not ml.load_models():
		t.skipped += 1
		print("  SKIP: no converted models")
		return
	for n in want:
		t.check(ml.owner_tinted(n), "D10: %s carries the owner flag" % n)
	t.check(not ml.owner_tinted("obj145"), "D10: a hut does not (its tribe is baked into the model id)")
	# Each flagged model really has faces on a tribe tile, so the flag is not a no-op.
	for n in want:
		var on_tribe := 0
		for f in ml._faces(n, "tex"):
			if ml.face_tile(f) in ModelLoader.TRIBE_TILES:
				on_tribe += 1
		t.check(on_tribe > 0, "D10: %s has faces on an owner-flagged tile (%d)" % [n, on_tribe])
	# Boats and airships (models 143 / 144): the red hull is one atlas column right.
	for n in ["obj181", "obj182", "obj100", "obj107"]:
		var blue: ArrayMesh = ml.mesh_for(n, 2.0, 0)
		var red: ArrayMesh = ml.mesh_for(n, 2.0, 1)
		t.eq(blue.get_surface_count() + 1, red.get_surface_count(),
			"D10: %s splits its tribe-tile faces out for a red owner" % n)
		t.close(_max_uv_offset(red), 1.0 / 8.0, 1e-6, "D10: %s red = one atlas column right" % n)
		t.close(_max_uv_offset(ml.mesh_for(n, 2.0, 3)), 3.0 / 8.0, 1e-6, "D10: %s green = three columns" % n)
		# instance() routes through owner_tinted, so a Main caller gets the tint.
		var mi: MeshInstance3D = ml.instance(n, 2.0, 2)
		t.close(_max_uv_offset(mi.mesh), 2.0 / 8.0, 1e-6, "D10: instance(%s, owner 2) is tinted" % n)
		mi.free()
	# The Angel's morph meshes (dive obj100, cruise obj107) tint as well.
	var dive: Array = ["obj101", "obj102", "obj103", "obj104", "obj105", "obj106"]
	var plain: ArrayMesh = ml.mesh_with_morphs("obj100", dive, 2.0)
	var tinted: ArrayMesh = ml.mesh_with_morphs("obj100", dive, 2.0, 1)
	t.eq(tinted.get_blend_shape_count(), plain.get_blend_shape_count(), "D10: a tinted morph keeps its blend shapes")
	t.eq(tinted.get_surface_count(), plain.get_surface_count() + 1, "D10: a tinted morph splits the tribe-tile faces out")
	t.close(_max_uv_offset(tinted), 1.0 / 8.0, 1e-6, "D10: the Angel's dive pose is red for tribe 1")
	t.close(_max_uv_offset(ml.mesh_with_morphs("obj100", dive, 2.0, 0)), -1.0, 1e-6,
		"D10: owner 0 (blue) is the tile as authored")
	ml = null


func _max_uv_offset(mesh: ArrayMesh) -> float:
	var best := -1.0
	for i in range(mesh.get_surface_count()):
		var m = mesh.surface_get_material(i)
		if m is ShaderMaterial and m.get_shader_parameter("uv_offset") is Vector2:
			best = maxf(best, (m.get_shader_parameter("uv_offset") as Vector2).x)
	return best


# --- D11: the eased turn to north ---------------------------------------------

func _fixture(name: String) -> Dictionary:
	var f := FileAccess.open("res://gamedata/oracle/%s.json" % name, FileAccess.READ)
	if f == null:
		return {}
	var d = JSON.parse_string(f.get_as_text())
	return d if d is Dictionary else {}


func _d11(t) -> void:
	# The key: row 0x5d6670, keypad 0 with no modifier held.
	t.check(KeyTable.is_north_key(KEY_KP_0, false, false, false), "D11: keypad 0 turns to north")
	t.check(not KeyTable.is_north_key(KEY_KP_0, true, false, false), "D11: Shift+KP0 matches no row")
	t.check(not KeyTable.is_north_key(KEY_0, false, false, false), "D11: the main-row 0 is not the key")
	# Step count: n = byte(((3 fps)/4) & 0xfe) clamped 8..32 by signed compares.
	t.eq(NorthTurn.step_count(40), 30, "D11: 40 fps -> 30 frames (0.75 s)")
	t.eq(NorthTurn.step_count(12), 8, "D11: 12 fps -> 9 -> even 8")
	t.eq(NorthTurn.step_count(60), 32, "D11: 60 fps clamps to 32")
	t.eq(NorthTurn.step_count(1), 8, "D11: a tiny fps clamps up to 8")
	t.eq(NorthTurn.step_count(171), 8, "D11: the byte goes negative past 170 fps, so it clamps to 8")
	# Hand cases (also in the fixture): the divide truncates toward zero, the
	# distance wraps over half a turn, an increment that truncates to 0 does nothing.
	t.eq(NorthTurn.increment(1024, 0, 30), -34, "D11: half a turn back is -1024/30 = -34 (truncated)")
	t.eq(NorthTurn.increment(1536, 0, 30), 17, "D11: 1536 -> 0 goes the SHORT way, +512 / 30 = 17")
	var nt = NorthTurn.new()
	nt.start(20, 40)
	var b: int = 20
	b = nt.step(b)
	t.eq(b, 20, "D11: a 20-unit offset with 30 frames gives increment 0: the bearing never moves")
	t.eq(nt.count, 0, "D11: ...and the turn ends on that first step")
	t.check(nt.redraw, "D11: ...having set the redraw bit")

	var fx := _fixture("d11_north_turn")
	if fx.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/oracle/d11_north_turn.json")
		return
	var bad := 0
	var bad_msg := ""
	for c in fx["cases"]:
		var fps := int(c[0])
		var bearing := int(c[1])
		var turn = NorthTurn.new()
		turn.start(bearing, fps)
		var ok: bool = turn.count == int(c[3]) and turn.inc == int(c[4]) \
			and NorthTurn.step_count(fps) == int(c[2])
		var cur := bearing
		var want_frames: Array = c[5]
		for i in range(want_frames.size()):
			cur = turn.step(cur)
			if cur != int(want_frames[i]) or int(turn.redraw) != int(c[6][i]):
				ok = false
				break
		if turn.active():
			ok = false              # the engine's loop ended with the count at 0
		if not ok:
			bad += 1
			if bad_msg == "":
				bad_msg = "fps %d bearing %d" % [fps, bearing]
	t.eq(bad, 0, "D11: %d oracle cases (start values and every frame's bearing) match; first miss: %s" % [fx["cases"].size(), bad_msg])


# --- D12: the morph-model frame modes -----------------------------------------

const MorphModes = preload("res://render/MorphModes.gd")
const MorphAnimator = preload("res://render/MorphAnimator.gd")


func _thing_of(c: Array) -> Dictionary:
	return {"flags": int(c[2]), "counter": int(c[3]), "b70": int(c[4]), "b71": int(c[5]),
		"w72": int(c[6]), "w74": int(c[7]), "w76": int(c[8])}


func _d12(t) -> void:
	# The vertex blend truncates toward zero, per axis, into a 16-bit word.
	t.eq(MorphModes.lerp_axis(0, -7, 1, 2), -3, "D12: -7/2 truncates to -3 (a floor would give -4)")
	t.eq(MorphModes.lerp_axis(10, 3, 1, 2), 7, "D12: 10 + (-7)/2 = 10 - 3")
	t.eq(MorphModes.lerp_axis(32000, 33000, 1, 1), -32536, "D12: the word wraps (33000 as s16)")
	# The frame: (counter >> 2) % (last + 1).
	t.eq(MorphModes.loop_frame(0x3ff, 9), 255 % 10, "D12: counter 0x3ff -> frame 255 mod 10")
	# One-shot and pin, on a 3-tuple timeline (obelisk-like: 25, 25, 2 -> last 51).
	var tuples := [[1, 2, 25, 0, 24], [2, 3, 25, 25, 49], [3, 1, 2, 50, 51]]
	var th := {"flags": 0, "counter": 0, "b70": 0, "b71": 0, "w72": 0, "w74": 0, "w76": 0}
	MorphModes.play_once(th, 49)
	t.eq(int(th["flags"]), 0xc00, "D12: play-once sets 0x400 | 0x800")
	th["counter"] = 4 * 47
	var r: Dictionary = MorphModes.resolve(th, tuples)
	t.eq(int(r["t"]) + 25, 47, "D12: frame 47 draws frame 47 (one-shot still running)")
	t.eq(int(r["flags"]), 0xc00, "D12: ...and the bit is still set")
	th["counter"] = 4 * 48
	r = MorphModes.resolve(th, tuples)
	t.eq(int(r["flags"]) & 0x800, 0, "D12: frame 48 = +0x70 - 1 clears the one-shot bit")
	th["flags"] = int(r["flags"])
	th["counter"] = 4 * 3
	r = MorphModes.resolve(th, tuples)
	t.eq(int(r["t"]), 49 - 25, "D12: the next frame is pinned at +0x70 whatever the counter says")
	t.check(MorphModes.held(th), "D12: pinned and no longer one-shot = held (0x40cc10)")
	# Explicit tween: t = +0x72 >> 2, the freeze lands on `to` exactly.
	var tw := {"flags": 0, "counter": 0, "b70": 0, "b71": 0, "w72": 0, "w74": 0, "w76": 0}
	MorphModes.start_tween(tw, 2, 5, 3)
	t.eq(int(tw["flags"]), 0x1000, "D12: starting a tween sets 0x1000")
	for i in range(3):
		MorphModes.tween_clock(tw, 4)
	t.eq(int(tw["flags"]), 0x1400, "D12: after n frames of 4 the tween freezes (0x400 set)")
	r = MorphModes.resolve(tw, tuples)
	t.eq(int(r["t"]), 3, "D12: a frozen tween blends at t = +0x71, i.e. exactly on `to`")
	t.eq(int(r["to"]), 5, "D12: ...of shape 5")

	var fx := _fixture("d12_morph_frame")
	var fc := _fixture("d12_morph_ctl")
	if fx.is_empty() or fc.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/oracle/d12_morph_*.json")
	else:
		var models: Array = fx["models"]
		var bad := 0
		var first_bad := ""
		for c in fx["cases"]:
			var thing := _thing_of(c)
			var res: Dictionary = MorphModes.resolve(thing, c[1])
			var a: Array = _flat(models[int(res["from"])])
			var b: Array = _flat(models[int(res["to"])])
			var got: Array = MorphModes.lerp_vertices(a, b, int(res["t"]), int(res["n"]))
			var w74_out: int = int(res["w74"])
			var ok: bool = int(res["flags"]) == int(c[9]) and w74_out == int(c[10]) \
				and got.size() == (c[11] as Array).size()
			for k in range(got.size() if ok else 0):
				if int(got[k]) != int(c[11][k]):     # JSON numbers parse as floats
					ok = false
					break
			if not ok:
				bad += 1
				if first_bad == "":
					first_bad = "flags %x counter %d b70 %d" % [int(c[2]), int(c[3]), int(c[4])]
		t.eq(bad, 0, "D12: %d oracle cases of 0x40c9f0 (frame mode, flags, +0x74, blended vertices) match; first miss: %s" % [fx["cases"].size(), first_bad])
		_d12_ctl(t, fc)
	_d12_animator(t)


func _flat(m: Array) -> Array:
	var out: Array = []
	for v in m:
		for k in v:
			out.append(int(k))
	return out


func _d12_ctl(t, fc: Dictionary) -> void:
	var bad := 0
	var first_bad := ""
	var by_fn := {}
	for c in fc["cases"]:
		var fn := int(c[0])
		var th := {"flags": int(c[1]), "b70": int(c[2]), "b71": int(c[3]), "w72": int(c[4]),
			"w74": int(c[5]), "w76": int(c[6]), "counter": int(c[7])}
		var args: Array = c[8]
		var ret := 0
		match fn:
			0x40cb90:
				MorphModes.pin(th, int(args[0]))
			0x40cbb0:
				MorphModes.play_once(th, int(args[0]))
			0x40cbd0:
				MorphModes.freeze(th)
			0x40cbf0:
				MorphModes.release(th)
			0x40cc10:
				ret = 1 if MorphModes.held(th) else 0
			0x40cc30:
				MorphModes.start_tween(th, int(args[0]), int(args[1]), int(args[2]))
			0x4ee93b:
				if int(th["flags"]) & MorphModes.F_EXPLICIT:
					MorphModes.tween_clock(th, int(args[0]))
				elif MorphModes.clock_allowed(int(args[2]), int(args[1]), int(args[3])):
					# The loop's wrap uses the sequence's last step (args[5]).
					MorphModes.loop_clock(th, int(args[0]), int(args[5]))
		var w: Array = c[9]
		var ok: bool = int(th["flags"]) == int(w[0]) and int(th["b70"]) == int(w[1]) \
			and int(th["b71"]) == int(w[2]) and int(th["w72"]) == int(w[3]) \
			and int(th["w74"]) == int(w[4]) and int(th["w76"]) == int(w[5]) \
			and ret == int(w[6]) and int(th["counter"]) == int(w[7])
		by_fn[fn] = int(by_fn.get(fn, 0)) + 1
		if not ok:
			bad += 1
			if first_bad == "":
				first_bad = "fn %x flags %x" % [fn, int(c[1])]
	t.eq(bad, 0, "D12: %d oracle cases of the mode setters and clocks match; first miss: %s" % [fc["cases"].size(), first_bad])
	t.eq(by_fn.size(), 7, "D12: all seven routines are covered by the fixture")


# MorphAnimator over a real mesh: the default is the old loop, and the modes work.
func _d12_animator(t) -> void:
	var ml = ModelLoader.new()
	if not ml.load_models():
		t.skipped += 1
		return
	var frames: Array = ["obj101", "obj102", "obj103", "obj104", "obj105", "obj106"]
	var mesh: ArrayMesh = ml.mesh_with_morphs("obj100", frames, 2.0)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	var an = MorphAnimator.new()
	t.check(an.setup(mi, [2, 2, 2, 2, 2, 2]), "D12: the Angel's morph mesh sets up")
	t.close(mi.get_blend_shape_value(0), 1.0, 1e-6, "D12: frame 0 sits on keyframe 0")
	an.advance_ticks(4)
	t.close(mi.get_blend_shape_value(0), 0.5, 1e-6, "D12: one draw frame later the leg is half way (2-step legs)")
	an.advance_ticks(4)
	t.close(mi.get_blend_shape_value(1), 1.0, 1e-6, "D12: two frames on it has reached keyframe 1")
	# Pinned: the loop no longer moves the pose.
	an.pin(5)
	var held_before := [mi.get_blend_shape_value(2), mi.get_blend_shape_value(3)]
	an.advance_ticks(40)
	t.eq([mi.get_blend_shape_value(2), mi.get_blend_shape_value(3)], held_before, "D12: a pinned thing ignores the clock")
	t.close(mi.get_blend_shape_value(2), 0.5, 1e-6, "D12: frame 5 is leg 2, half way (2 steps per leg)")
	t.check(an.is_held(), "D12: pinned is held")
	an.release()
	an.advance_ticks(4)
	t.check(not an.is_held(), "D12: released resumes the loop")
	# Play once to frame 8: runs, then holds there.
	an.play_once_to(8)
	an.advance_ticks(4 * 40)
	t.check(an.is_held(), "D12: play-once ends held")
	t.close(mi.get_blend_shape_value(4), 1.0, 1e-6, "D12: ...on frame 8 = keyframe 4 exactly")
	# Explicit tween 0 -> 3 over 4 frames.
	var an2 = MorphAnimator.new()
	an2.setup(mi, [2, 2, 2, 2, 2, 2])
	an2.start_tween(0, 3, 4)
	an2.advance_ticks(8)
	t.close(mi.get_blend_shape_value(0), 0.5, 1e-6, "D12: halfway through a 4-frame tween")
	t.close(mi.get_blend_shape_value(3), 0.5, 1e-6, "D12: ...the target has the other half")
	an2.advance_ticks(8)
	t.close(mi.get_blend_shape_value(3), 1.0, 1e-6, "D12: the tween ends exactly on its target")
	t.check(an2.is_held(), "D12: and the thing freezes there")
	an2.advance_ticks(40)
	t.close(mi.get_blend_shape_value(3), 1.0, 1e-6, "D12: a frozen tween stays put")
	mi.free()
	ml = null


# --- D7: select / deselect a stone head's worshippers ---------------------------

const Worship = preload("res://sim/Worship.gd")
const Person = preload("res://sim/Person.gd")


# The minimum of People the enumerator reads: cell_people(gx, gy).
class FakePeople:
	extends RefCounted
	var cells := {}

	func add(p: Dictionary) -> void:
		var key := (((int(p["py"]) >> 9) & 127) << 7) | ((int(p["px"]) >> 9) & 127)
		if not cells.has(key):
			cells[key] = []
		(cells[key] as Array).push_front(p)         # the engine pushes on the front

	func cell_people(gx: int, gy: int):
		return cells.get(((gy & 127) << 7) | (gx & 127))


func _person(px: int, py: int, owner := 0, speed := 0) -> Dictionary:
	return {"px": px, "py": py, "gx": px >> 9, "gy": py >> 9, "owner": owner, "speed": speed,
		"subtype": 2, "dead": false, "selected": false}


func _d7(t) -> void:
	var fx := _fixture("d7_standing")
	if fx.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/oracle/d7_standing.json")
	else:
		# Our fan table is the engine's own (the fixture ran FUN_00429ad0).
		var fan: Array = fx["fan"]
		var ours: Array = Worship.slot_table()
		var fan_bad := 0
		for i in range(50):
			if int(fan[i][0]) != ours[i].x or int(fan[i][1]) != ours[i].y:
				fan_bad += 1
		t.eq(fan_bad, 0, "D7: all 50 fan slots equal what FUN_00429ad0 builds")
		var bad := 0
		var first_bad := ""
		var hits := 0
		for c in fx["cases"]:
			var ppl := FakePeople.new()
			for r in c[4]:
				if int(r[3]) == 1:                           # only type-1 things are people
					ppl.add(_person(int(r[1]), int(r[2]), int(r[4]), int(r[5])))
					(ppl.cells.values().back() as Array)[0]["id"] = int(r[0])
			# the ids live on the dicts: re-tag precisely
			var w = Worship.new()
			w.people = ppl
			var h := {"cell": Vector2i(int(c[0][0]), int(c[0][1])), "angle": int(c[1])}
			var res: Array = w.standing_on_slot(h, int(c[3]), int(c[2]))
			var got_id := 0
			if res[0] != null:
				got_id = _id_of(c[4], res[0])
				hits += 1
			var ok: bool = got_id == int(c[5]) and int(res[1]) == int(c[6])
			if not ok:
				bad += 1
				if first_bad == "":
					first_bad = "head %s facing %d start %d: got %d@%d want %d@%d" % [
						str(c[0]), int(c[1]), int(c[3]), got_id, int(res[1]), int(c[5]), int(c[6])]
		t.eq(bad, 0, "D7: %d oracle cases of FUN_0043c600 (%d with a hit) match; first miss: %s" % [fx["cases"].size(), hits, first_bad])
	_d7_packet(t)


# The fixture's person list is [[id, x, y, type, owner, speed]]; a found dict is
# identified by its exact position, owner and speed (persons sharing a point are
# told apart by list order, which the dict identity cannot express, so the id is
# looked up by the FIRST row that matches position, owner and speed).
func _id_of(rows: Array, p: Dictionary) -> int:
	for k in range(rows.size() - 1, -1, -1):          # the engine pushes on the front
		var r: Array = rows[k]
		if int(r[3]) == 1 and int(r[1]) == int(p["px"]) and int(r[2]) == int(p["py"]) \
				and int(r[4]) == int(p["owner"]) and int(r[5]) == int(p["speed"]):
			return int(r[0])
	return 0


func _d7_packet(t) -> void:
	var ppl := FakePeople.new()
	var w = Worship.new()
	w.people = ppl
	var h := {"cell": Vector2i(40, 50), "angle": 0}           # quarter 0
	var centre := Worship.cell_centre(h["cell"])
	var slots := Worship.slot_table()
	var mk := func(i: int, owner := 0, speed := 0) -> Dictionary:
		var s: Vector2i = Worship.slot_pos(h, i)
		var p := _person(s.x, s.y, owner, speed)
		ppl.add(p)
		return p
	var a: Dictionary = mk.call(0)
	var b: Dictionary = mk.call(5)
	var c: Dictionary = mk.call(9)
	var other: Dictionary = mk.call(7, 1)                      # another tribe
	var walking: Dictionary = mk.call(11, 0, 40)               # still moving
	var order := w.packet_select_worshippers(h, true, 0)
	t.eq(order.size(), 3, "D7: select takes the three stopped followers on the fan")
	t.check(is_same(order[0][0], a) and is_same(order[1][0], b) and is_same(order[2][0], c),
		"D7: ...in slot order")
	t.check(bool(order[0][1]) and bool(order[2][1]), "D7: ...all marked ON")
	var any_other := false
	for e in order:
		any_other = any_other or is_same(e[0], other)
	t.check(not any_other, "D7: another tribe's man is left alone")
	# A man who cannot be selected (+0x10 & 0x80) is skipped on select, taken on deselect.
	b["flags2"] = Person.FLAG2_NOT_SELECTABLE
	order = w.packet_select_worshippers(h, true, 0)
	t.eq(order.size(), 2, "D7: a not-selectable worshipper is skipped on select")
	order = w.packet_select_worshippers(h, false, 0)
	t.eq(order.size(), 3, "D7: ...but deselect takes him regardless")
	t.check(not bool(order[0][1]), "D7: deselect marks OFF")
	# Ghost Army ghosts are allowed (FUN_004e3430 is called with 1).
	b["flags2"] = Person.FLAG2_GHOST
	t.eq(w.packet_select_worshippers(h, true, 0).size(), 3, "D7: a ghost is selectable by packet 0x71")
	# Two on one point: only the first in the cell's list is ever seen.
	var twin := _person(a["px"], a["py"])
	ppl.add(twin)
	var seen := w.packet_select_worshippers(h, true, 0).map(func(e): return e[0])
	var has_twin := false
	var has_a := false
	for e in seen:
		has_twin = has_twin or is_same(e, twin)
		has_a = has_a or is_same(e, a)
	t.check(has_twin and not has_a, "D7: of two men on one point the first in the list is seen, not both")
	# Mates (a vehicle's passengers) follow the man, without a selectable test.
	var passenger := _person(10, 10)
	passenger["flags2"] = Person.FLAG2_NOT_SELECTABLE
	w.mates_of = func(p): return [p, passenger] if is_same(p, c) else []
	var with_mates := w.packet_select_worshippers(h, true, 0)
	t.check(with_mates.any(func(e): return is_same(e[0], passenger) and bool(e[1])),
		"D7: his vehicle's passengers are marked too")
	t.eq(slots.size(), 50, "D7: the fan has 50 slots")
	t.eq(centre.x, (40 << 9) + 256, "D7: (the test head sits on cell 40)")


# --- D9: the scenery footprint light bias ----------------------------------------

const SceneryLight = preload("res://sim/SceneryLight.gd")
const PopWorldD9 = preload("res://sim/World.gd")
const GlobeMeshD9 = preload("res://render/GlobeMesh.gd")


# Records what the stamp writes, in World's own terms.
class FakeWorld:
	extends RefCounted
	var flags := {}
	var bias := {}

	func set_stamp_flag(x: int, y: int) -> void:
		flags[Vector2i(x, y)] = true

	func set_light_bias(x: int, y: int, v: int) -> void:
		bias[Vector2i(x, y)] = v & 0xf


func _d9(t) -> void:
	var fx := _fixture("d9_stamp")
	if fx.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/oracle/d9_stamp.json")
	else:
		var bad := 0
		var first_bad := ""
		var relight_bad := 0
		for c in fx["cases"]:
			var sl = SceneryLight.new()
			if not sl.load_data():
				t.skipped += 1
				return
			var shp: Array = [{}]
			for s in c[12]:
				shp.append(s)
			sl.shapes = shp
			sl.model_shapes = {"objM": [int(c[1])]}
			var fw := FakeWorld.new()
			sl.world = fw
			for l in c[8]:
				sl._at[SceneryLight.key(int(l[0]), int(l[1]))] = (l[2] as Array).map(func(v): return int(v))
			var blds := {}
			for b in c[9]:
				blds[SceneryLight.key(int(b[0]), int(b[1]))] = {"sub": int(b[2]), "cls": int(b[3]), "stage": int(b[4])}
			sl.building_at = func(cx: int, cy: int): return blds.get(SceneryLight.key(cx, cy), {})
			sl.stamp("objM", int(c[3]), int(c[4]))
			var ok := true
			var win: Array = c[7]
			var after: Array = c[10]
			for i in range(win.size()):
				var cell := Vector2i(int(win[i][0]), int(win[i][1]))
				var f0 := int(win[i][2])
				var e0 := int(win[i][3])
				var stamped := fw.flags.has(cell)
				var want_f := f0 | (0x10 if stamped else 0)
				var want_e := (e0 & 0xf0) | (int(fw.bias[cell]) if stamped else (e0 & 0xf))
				if int(after[i][0]) != want_f or int(after[i][1]) != want_e:
					ok = false
					if first_bad == "":
						first_bad = "cell %s f0 %x e0 %x stamped %s want %x/%x got %x/%x bld %s list %s" % [str(cell), f0, e0, str(stamped), want_f, want_e, int(after[i][0]), int(after[i][1]), str(blds.get(SceneryLight.key(cell.x, cell.y), {})), str(sl._at.get(SceneryLight.key(cell.x, cell.y), []))]
			# The relight call: centre = the thing's doubled cell, radius max(w, h) / 2.
			var shape: Dictionary = sl.shape_for("objM")
			var cen := (((int(c[3]) >> 8) & 0xfe)) | ((((int(c[4]) >> 8) & 0xfe)) << 8)
			var rad := maxi(int(shape["w"]) >> 1, int(shape["h"]) >> 1)
			var rl: Array = c[11]
			if rl.size() != 1 or int(rl[0][0]) != cen or int(rl[0][1]) != rad:
				relight_bad += 1
			if not ok:
				bad += 1
				if first_bad == "":
					first_bad = "model %d shape %d head %s dead %d" % [int(c[0]), int(c[1]), str(c[2]), int(c[5])]
		t.eq(bad, 0, "D9: %d oracle cases of FUN_00403c10 (flags and nibbles over the window) match; first miss: %s" % [fx["cases"].size(), first_bad])
		t.eq(relight_bad, 0, "D9: ...and so does the relight call it makes (centre and max(w, h) / 2)")
	# The table values the converter reads out of the exe.
	var sl2 = SceneryLight.new()
	if sl2.load_data():
		t.eq(int(sl2.scenery_shade.get(1, -1)), 6, "D9: a tree adds shade 6 (0x5a79c3)")
		t.eq(int(sl2.scenery_shade.get(11, -1)), 2, "D9: a wood pile adds 2")
		t.check(bool(sl2.scenery_stamps.get(1, false)) and not bool(sl2.scenery_stamps.get(7, true)),
			"D9: trees stamp, plants do not (+0x15 & 1)")
	# The sum: truncating signed divide for the building term, the early cut-off.
	t.eq(SceneryLight.building_term(6, 0, 1, 4), 8, "D9: a stage-4 building casts 6 * 4 / 3 = 8")
	t.eq(SceneryLight.building_term(6, 1, 1, 4), 6, "D9: a type with flag 1 casts its plain shade")
	t.eq(SceneryLight.building_term(-5, 0, 1, 1), -1, "D9: the divide truncates toward zero")
	t.eq(SceneryLight.shade_sum(0, [1, 1, 1, 1, 1], {1: 6}), 18, "D9: the sum stops once it passes 15 (three trees reach 18, the fourth is never added)")
	# The footprint walk, in byte arithmetic: a 3x3 shape with origin 2 (one cell).
	var shape := {"w": 3, "h": 3, "org": [2, 2], "mask": [0, 1, 0, 1, 3, 1, 0, 1, 0]}
	var cells := SceneryLight.footprint_cells(shape, (10 << 9) + 5, (20 << 9) + 5)
	t.eq(cells.size(), 5, "D9: five masked cells")
	t.eq(cells[0], Vector2i(10, 19), "D9: the first is above the centre (origin 2 = one cell back)")
	t.eq(SceneryLight.footprint_cells(shape, 0, 0)[0], Vector2i(0, 127), "D9: the walk wraps at the seam")
	# The consumer: the bias darkens the terrain light by 16 per point.
	var w = PopWorldD9.new()
	w.alt.resize(PopWorldD9.CELLS)
	w.alt.fill(0)
	var base: int = GlobeMeshD9.cell_light_at(w, 5, 5)
	w.set_light_bias(5, 5, 3)
	t.eq(GlobeMeshD9.cell_light_at(w, 5, 5), base + 48, "D9: bias 3 adds 48 to the cell's light (U column)")
	t.eq(GlobeMeshD9.cell_light_at(w, 6, 5), base, "D9: its neighbour is untouched")
	t.check(w.take_changed_cells().has(5 * PopWorldD9.SIZE + 5), "D9: the change is on the terrain's dirty list")
	# ...and so does the mesh the game draws: fast path vs reference path.
	var patch := GlobeMeshD9.bias_patch(w, 4, 4, 3, 3)
	t.eq(patch.size(), 36, "D9: the bias window is as wide as the altitude window (6 x 6)")
	t.eq(int(patch[(1 + 1) * 6 + 1 + 1]), 3, "D9: ...and carries the nibble at its cell")
	t.eq(GlobeMeshD9.bias_patch(PopWorldD9.new(), 0, 0, 2, 2).size(), 0, "D9: a world with nothing stamped sends no window")
	_d9b(t)


# --- D9b: the BUILDING footprint stamp, FUN_00403a00 --------------------------

func _d9b(t) -> void:
	var fx := _fixture("d9_bstamp")
	if fx.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/oracle/d9_bstamp.json")
		return
	var bad := 0
	var relight_bad := 0
	var first_bad := ""
	var lit := 0
	for c in fx["cases"]:
		var sl = SceneryLight.new()
		if not sl.load_data():
			t.skipped += 1
			return
		sl.shapes = c[16]
		sl.model_shapes = {"objM": c[1]}
		var fw := FakeWorld.new()
		sl.world = fw
		for l in c[12]:
			sl._at[SceneryLight.key(int(l[0]), int(l[1]))] = (l[2] as Array).map(func(v): return int(v))
		var win: Array = c[11]
		var others := {}
		for ob in c[13]:
			var ok_ := SceneryLight.key(int(ob[0]), int(ob[1]))
			others[ok_] = true
			sl._bld[ok_] = {"subtype": int(ob[2]), "state": int(ob[3]), "stage": int(ob[4]),
				"thing_bit0": int(ob[5]) != 0, "tno": -2}
		var mode := int(c[5])
		var b := {"model": "objM", "angle": int(c[2]), "px": int(c[3]), "py": int(c[4]),
			"subtype": int(c[8]), "state": int(c[9]), "stage": int(c[10]), "tno": int(c[6])}
		var walked: Array = sl.stamp_building(b, mode)
		var after: Array = c[14]
		var ok := true
		for i in range(win.size()):
			var cell := Vector2i(int(win[i][0]), int(win[i][1]))
			var k := SceneryLight.key(cell.x, cell.y)
			var f0 := int(win[i][2])
			var w0 := int(win[i][3])
			var b0 := int(win[i][4])
			var e0 := int(win[i][5])
			var hit := walked.has(cell)
			# Our model's answers, in the engine's bytes: 0x200 and the id word
			# from `_bld`, the light nibble from what reached the world.
			var want_f := f0
			var want_w := w0
			var want_b := b0
			var want_e := e0
			if hit:
				want_f |= 0x10
				if sl._bld.has(k) and sl._bld[k] == b:
					want_f |= 0x200
					want_w = (w0 & 0xfc00) | int(b["tno"])
					want_b = (b0 & 0xf0) | (int(c[7]) + 1)
				else:
					if mode == 0:
						want_f &= ~0x200
					want_w = w0 & 0xfc00
					want_b = b0 & 0xf0
				if mode == 4:
					want_f &= ~0x20000
				if fw.bias.has(cell):
					want_e = (e0 & 0xf0) | int(fw.bias[cell])
			var got: Array = after[i]
			if int(got[0]) != want_f or int(got[1]) != want_w or int(got[2]) != want_b \
					or int(got[3]) != want_e:
				ok = false
				if first_bad == "":
					first_bad = "mode %d cell %s hit %s want %x/%x/%x/%x got %x/%x/%x/%x" % [
						mode, str(cell), str(hit), want_f, want_w, want_b, want_e,
						int(got[0]), int(got[1]), int(got[2]), int(got[3])]
			if hit and (int(got[3]) & 0xf) != 0:
				lit += 1
		if not ok:
			bad += 1
		var shape: Dictionary = sl.building_shape("objM", int(c[2]))
		var rl: Array = c[15]
		var want_rl: Array = SceneryLight.building_relight(shape, int(c[3]), int(c[4])) \
			if not shape.is_empty() else []
		if rl.size() != 1 or want_rl.is_empty() or int(rl[0][0]) != int(want_rl[0]) \
				or int(rl[0][1]) != int(want_rl[1]):
			relight_bad += 1
	t.eq(bad, 0, "D9b: %d oracle cases of FUN_00403a00 (flags, id word, owner and light nibbles over the window) match; first miss: %s" % [fx["cases"].size(), first_bad])
	t.eq(relight_bad, 0, "D9b: ...and so does its relight call (centre, max(h >> 1, w >> 1) + 1)")
	t.check(lit > 500, "D9b: the fixture exercises the light term (%d lit stamped cells)" % lit)
	# The term itself on real tables: a finished hut casts 6; a hut shell at
	# stage 2 casts 6 * 2 / 3 = 4; a Tepee Stage 2 (flag 1) shell casts a flat 6.
	var sl3 = SceneryLight.new()
	if sl3.load_data():
		var fw3 := FakeWorld.new()
		sl3.world = fw3
		sl3.shapes = [{}, {"w": 2, "h": 1, "org": [0, 0], "mask": [1, 2]}]
		sl3.model_shapes = {"hut": [1, 1, 1, 1]}
		var hut := {"model": "hut", "angle": 0, "gx": 40, "gy": 50, "subtype": 1, "state": 2, "stage": 4}
		sl3.stamp_building(hut, 1)
		t.eq(int(fw3.bias.get(Vector2i(40, 50), -1)), 6, "D9b: an operating hut stamps shade 6 on its marker cell")
		t.check(not fw3.bias.has(Vector2i(41, 50)), "D9b: ...and nothing on a mask cell without bit 1")
		hut["state"] = 1
		hut["stage"] = 2
		sl3.stamp_building(hut, 1)
		t.eq(int(fw3.bias[Vector2i(40, 50)]), 4, "D9b: a stage-2 shell under construction casts 6 * 2 / 3 = 4")
		hut["subtype"] = 2
		sl3.stamp_building(hut, 1)
		t.eq(int(fw3.bias[Vector2i(40, 50)]), 6, "D9b: a type with flag +0x49 & 1 ignores its stage")
		sl3._at[SceneryLight.key(40, 50)] = [1]
		sl3.stamp_building(hut, 0)
		t.eq(int(fw3.bias[Vector2i(40, 50)]), 6, "D9b: the unstamp leaves only the scenery on the cell (a tree, 6)")
		t.check(not sl3._bld.has(SceneryLight.key(40, 50)), "D9b: ...and clears the cell's building")
		t.eq(SceneryLight.facing_of(0x3ff), 1, "D9b: facing 0x3ff >> 9 = 1 (truncating)")
	# Buildings drives it: register stamps, unregister unstamps.
	var Bm = load("res://sim/Buildings.gd")
	var bs = Bm.new()
	var sl4 = SceneryLight.new()
	if bs.has_data() and sl4.load_data():
		var fw4 := FakeWorld.new()
		sl4.world = fw4
		bs.light = sl4
		var model := ""
		for m in sl4.model_shapes:
			if not bs.marker_offsets(m, 0).is_empty() and not sl4.building_shape(m, 0).is_empty():
				model = m
				break
		bs.register(77, model, 30, 30, 0, 1, 0)
		var lit4 := 0
		for v in fw4.bias.values():
			if int(v) == 6:
				lit4 += 1
		t.check(lit4 > 0, "D9b: Buildings.register stamps the footprint (%d cells at 6, %s)" % [lit4, model])
		bs.unregister(77)
		var left := 0
		for v in fw4.bias.values():
			left += int(v)
		t.eq(left, 0, "D9b: Buildings.unregister unstamps it (mode 0, then 4)")


# --- D13: FUN_0042cbc0, the level-load discovery tally -----------------------

const LevelStatsD13 = preload("res://sim/LevelStats.gd")


func _d13(t) -> void:
	var fx := _fixture("d13_disc_tally")
	if fx.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/oracle/d13_disc_tally.json")
		return
	var classes := {}
	var sp = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/spells.json"))
	for r in sp["spells"]:
		classes[int(r["id"])] = int(r.get("class", 0))
	var bad := 0
	var first_bad := ""
	var guests := 0
	for c in fx["cases"]:
		var disc: Array = []
		for th in c[0]:
			# only the live 6/2 things are Discoveries (0x42cc1d)
			if int(th[0]) == 6 and int(th[1]) == 2:
				disc.append({"kind": int(th[2]), "gid": int(th[3]), "avail": int(th[4])})
		var s = LevelStatsD13.new()
		s.set_knowledge(disc, classes)
		var m: Array = c[1]
		var want_guest := int(c[5]) if int(c[4]) != 0 else -1
		if want_guest >= 0:
			guests += 1
		var got := [s.all_spells, s.all_buildings, s.box_spells, s.box_buildings,
			s.all_count, s.box_count, s.guest_spell]
		var want := [int(m[0]), int(m[1]), int(m[2]), int(m[3]), int(c[2]), int(c[3]), want_guest]
		if got != want:
			bad += 1
			if first_bad == "":
				first_bad = "things %s want %s got %s" % [str(c[0]), str(want), str(got)]
	t.eq(bad, 0, "D13: %d oracle cases of FUN_0042cbc0 (all/permanent masks, both counts, the guest slot) match; first miss: %s" % [fx["cases"].size(), first_bad])
	t.check(guests > 50, "D13: the fixture reaches the guest-spell call (%d cases)" % guests)
	# The squeeze divides by the ALL count: three discoveries (one permanent) on
	# a panel with room for two at the natural step.
	t.eq(LevelStatsD13.box_step(4, 20, 100, 1), 24, "D13: one discovery keeps the natural step")
	t.eq(LevelStatsD13.box_step(4, 20, 60, 3), 20, "D13: three discoveries in 60 px squeeze to 60 / 3 = 20")
	t.eq(LevelStatsD13.box_step(4, 20, 60, 2), 24, "D13: two fit unsqueezed ((2 - 1) * 24 + 20 = 44)")


# --- the drag band's edge layer, display-list opcode 0x1c --------------------

const DragBandE = preload("res://sim/DragBand.gd")


func _drag_edge(t) -> void:
	var fx := _fixture("drag_edge_1c")
	if fx.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/oracle/drag_edge_1c.json")
		return
	var bad := 0
	var first_bad := ""
	var tile_bad := 0
	var style_bad := 0
	for c in fx["cases"]:
		var kind := int(c[0])
		var idx := int(c[1])
		var a := Vector2(float(c[2][0]), float(c[2][1]))
		var b := Vector2(float(c[3][0]), float(c[3][1]))
		var want_tile := DragBandE.EDGE_TILE if kind == 0 else DragBandE.CORNER_TILE
		if int(c[4]) != want_tile:
			tile_bad += 1
		var ours: Array = DragBandE.edge_item_quad(kind, idx, a, b)
		var theirs: Array = c[5]
		if theirs.size() != ours.size():
			bad += 1
			continue
		for ti in range(theirs.size()):
			var tv: Array = theirs[ti][0]
			if int(theirs[ti][2]) != 0x82 or int(theirs[ti][1]) != 0:
				style_bad += 1
			for vi in range(3):
				var e: Array = tv[vi]
				var o: Array = ours[ti][vi]
				var p: Vector2 = o[0]
				var uv: Vector2 = o[1]
				# tu/tv come back through (u * (2^21 - 1)) / 2^21: within 1e-6
				if absf(float(e[0]) - p.x) > 1e-3 or absf(float(e[1]) - p.y) > 1e-3 \
						or absf(float(e[2]) - uv.x) > 1e-5 or absf(float(e[3]) - uv.y) > 1e-5 \
						or int(e[4]) != 0xffffffff:
					bad += 1
					if first_bad == "":
						first_bad = "kind %d idx %d tri %d v %d: exe %s ours %s %s" % [kind, idx, ti, vi, str(e), str(p), str(uv)]
	t.eq(bad, 0, "0x1c: %d oracle items of the edge-layer drawer (screen quads, UVs, white) match DragBand.edge_item_quad; first miss: %s" % [fx["cases"].size(), first_bad])
	t.eq(tile_bad, 0, "0x1c: sides draw BL320 tile 23, corners tile 31")
	t.eq(style_bad, 0, "0x1c: every triangle goes out with blend flags 0x82")
	t.check(DragBandE.corner_u_along_x(Vector2(-3, -2)) and DragBandE.corner_u_along_x(Vector2(3, 2))
		and not DragBandE.corner_u_along_x(Vector2(-3, 2)) and not DragBandE.corner_u_along_x(Vector2(3, -2)),
		"0x1c: a corner square's u runs along x upper-left and lower-right, along y otherwise")


# --- gap register WP12-26: the band emitter's inputs (oracle wp12_band_emit) ---

func _wp12_band_emit(t) -> void:
	var fx := _fixture("wp12_band_emit")
	if fx.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/oracle/wp12_band_emit.json")
		return
	var reads_dist := 0
	var not_identical := 0
	var fill_bad := 0
	var fills := 0
	var first_bad := ""
	var emit_bad := 0
	var first_emit := ""
	for c in fx["cases"]:
		var offs: Array = c["offsets_read"]
		if offs.has(0x14) or offs.has(0x1c):
			reads_dist += 1
		if not bool(c["identical_when_poisoned"]):
			not_identical += 1
		var want: Array = DragBandE.fill_tile_uvs(int(c["sides"][0]), int(c["sides"][1]))
		for it in c["items"]:
			if int(it[0]) != 0x1b:
				continue
			fills += 1
			var uv: Array = []
			for u in it[3]:
				uv.append(int(u))
			if int(it[2]) != int(want[0]) or uv != want[1]:
				fill_bad += 1
				if first_bad == "":
					first_bad = "sides %s: exe tile %d uv %s, ours %s" % [str(c["sides"]), int(it[2]), str(uv), str(want)]
		# the whole emitter: every item, in order, with its bucket and points
		var pool: Array = []
		for v in c["verts"]:
			pool.append({"z": int(v[0]), "sx": float(v[1]), "sy": float(v[2]), "flags": int(v[3])})
		var ours: Array = []
		for tri in c["tris"]:
			var tv: Array = [pool[int(tri[0]) - 1], pool[int(tri[1]) - 1], pool[int(tri[2]) - 1]]
			ours.append_array(DragBandE.emit_triangle(tv, int(c["sides"][0]), int(c["sides"][1]),
				int(c["small"]) != 0, Vector2i(640, 480)))
		var theirs: Array = c["items"]
		var same := ours.size() == theirs.size()
		for k in range(mini(ours.size(), theirs.size())):
			var a: Array = ours[k]
			var e: Array = theirs[k]
			if int(a[0]) != int(e[0]) or int(a[1]) != int(e[1]):
				same = false
				break
			var ep: Array = e[5] if int(e[0]) == 0x1b else e[4]
			var ap: Array = a[5] if int(a[0]) == 0x1b else a[4]
			if int(e[0]) == 0x1b:
				if int(a[2]) != int(e[2]) or (1 if a[4] else 0) != int(e[4]):
					same = false
			elif int(a[2]) != int(e[2]) or int(a[3]) != int(e[3]):
				same = false
			if ep.size() != ap.size():
				same = false
			else:
				for q in range(ep.size()):
					if Vector2(float(ep[q][0]), float(ep[q][1])) != ap[q]:
						same = false
		var fl_after: Array = []
		for v in pool:
			fl_after.append(int(v["flags"]))
		var want_after: Array = []
		for f in c["flags_after"]:
			want_after.append(int(f))
		if fl_after != want_after:
			same = false
		if not same:
			emit_bad += 1
			if first_emit == "":
				first_emit = "case %s: exe %s ours %s" % [str(c["tris"]), str(theirs), str(ours)]
	t.eq(reads_dist, 0, "WP12-26: FUN_00423900 never reads vertex +0x14/+0x1c (%d cases, read hook on the pool)" % fx["cases"].size())
	t.eq(not_identical, 0, "WP12-26: poisoning vertex +0x14/+0x1c leaves the display list byte-identical")
	t.check(fills > 100, "WP12-26: the fixture holds fill items (%d)" % fills)
	t.eq(fill_bad, 0, "WP12-26: %d fill items take tile 15 + UVs (0,0)(1,1)(0,1) only when both band sides are non-zero (DragBand.fill_tile_uvs); first miss: %s" % [fills, first_bad])
	t.eq(emit_bad, 0, "WP12-26/30: DragBand.emit_triangle matches FUN_00423900 item for item (bucket, tile, back-face, edge kind/index, points, cleared corner bits) in all %d cases; first miss: %s" % [fx["cases"].size(), first_emit])


# --- gap register WP12-30: the band's mesh cut (oracle wp12_band_mesh) ---------

const DragBandMeshT = preload("res://sim/DragBandMesh.gd")
const EnginePhysicsT = preload("res://sim/EnginePhysics.gd")


func _wpm_ground(x: int, y: int) -> int:
	return ((((x & 0xffff) * 7 + (y & 0xffff) * 3) >> 7) & 0x3ff) - 40


func _wpm_cell_alt(cx: int, cy: int) -> int:
	return (cx * 37 + cy * 91) % 1100 - 50


func _wp12_band_mesh(t) -> void:
	var fx := _fixture("wp12_band_mesh")
	if fx.is_empty():
		t.skipped += 1
		print("  SKIP: no gamedata/oracle/wp12_band_mesh.json")
		return
	var table: Array = fx["class_table"]
	var solid := func(cx: int, cy: int) -> bool:
		var cls := (cx * 5 + cy * 11 + (cx * cy) % 3) % 16
		return (int(table[cls]) & 1) != 0
	var bad := {"pool": 0, "band": 0, "template": 0, "polys": 0, "fan": 0}
	var first := ""
	for c in fx["cases"]:
		var i: Array = c["in"]
		var m = DragBandMeshT.new()
		m.build(int(i[0]), int(i[1]), int(i[2]), int(i[3]), int(i[4]),
			_wpm_ground, _wpm_cell_alt, solid)
		var why := ""
		# the pool
		var pool: Array = c["pool"]
		var pool_ok: bool = pool.size() == m.pool.size()
		if pool_ok:
			for k in range(pool.size()):
				for f in range(4):
					if int(pool[k][f]) != int(m.pool[k][f]):
						pool_ok = false
						if why == "":
							why = "vertex %d field %d: exe %s ours %s" % [k + 1, f, str(pool[k]), str(m.pool[k])]
						break
				if not pool_ok:
					break
		elif why == "":
			why = "pool size exe %d ours %d" % [pool.size(), m.pool.size()]
		if not pool_ok:
			bad["pool"] += 1
		# the band fields
		var b: Dictionary = c["band"]
		var mine := {"nx": m.nx, "ny": m.ny, "quadrant": m.quadrant, "small": m.small,
			"corners": Array(m.corner_index), "sides": Array(m.side_flags),
			"corner_flags": Array(m.corner_flags)}
		for key in mine:
			var e = b[key]
			var o = mine[key]
			var same := false
			if e is Array:
				same = e.size() == o.size()
				for q in range(mini(e.size(), o.size())):
					same = same and int(e[q]) == int(o[q])
			elif e is bool:
				same = e == o
			else:
				same = int(e) == int(o)
			if not same:
				bad["band"] += 1
				if why == "":
					why = "band %s: exe %s ours %s" % [key, str(e), str(o)]
				break
		# the template, non-empty entries
		var tpl: Array = []
		for k in range(m.template_count):
			if k * 3 + 2 >= m.template_tris.size():
				break
			var w := [m.template_tris[k * 3], m.template_tris[k * 3 + 1], m.template_tris[k * 3 + 2]]
			if w != [0, 0, 0]:
				tpl.append([k, w[0], w[1], w[2]])
		var etpl: Array = []
		for e in c["template"]:
			etpl.append([int(e[0]), int(e[1]), int(e[2]), int(e[3])])
		if tpl != etpl or int(c["ntemplate"]) != m.template_count:
			bad["template"] += 1
			if why == "":
				var at := 0
				while at < mini(tpl.size(), etpl.size()) and tpl[at] == etpl[at]:
					at += 1
				why = "template (n %d/%d) differs at entry %d: exe %s ours %s" % [int(c["ntemplate"]), m.template_count, at,
					str(etpl[at]) if at < etpl.size() else "-", str(tpl[at]) if at < tpl.size() else "-"]
		# the polygons
		var ep: Array = c["polys"]
		var polys_ok: bool = ep.size() == m.polys.size()
		for k in range(mini(ep.size(), m.polys.size())):
			var mp: Array = Array(m.polys[k])
			var ee: Array = []
			for v in ep[k]:
				ee.append(int(v))
			if mp != ee:
				polys_ok = false
				if why == "":
					why = "polygon %d: exe %s ours %s" % [k + 1, str(ee), str(mp)]
				break
		if not polys_ok:
			bad["polys"] += 1
			if why == "" :
				why = "polygon count exe %d ours %d" % [ep.size(), m.polys.size()]
		# the fan
		var ef: Array = []
		for v in c["fan"]:
			ef.append(int(v))
		if Array(m.fan_tris()) != ef:
			bad["fan"] += 1
			if why == "":
				why = "fan: exe %d tris ours %d" % [ef.size() / 3, m.fan_count]
		if why != "" and first == "":
			first = "in %s: %s" % [str(i), why]
	var n: int = fx["cases"].size()
	t.eq(bad["pool"], 0, "WP12-30: vertex pool [x, alt, z, flags] matches FUN_00422fc0 in all %d drags; first miss: %s" % [n, first])
	t.eq(bad["band"], 0, "WP12-30: band fields (nx, ny, quadrant, small, corner indices, side/corner codes) match")
	t.eq(bad["template"], 0, "WP12-30: the triangle template (with its polygon marks) matches")
	t.eq(bad["polys"], 0, "WP12-30: the polygons, angle-sorted by FUN_00424ab0, match")
	t.eq(bad["fan"], 0, "WP12-30: the fan (FUN_00424900) matches")


# DragBandFill keeps a triangle exactly when the emitter would (screen cross
# product > 0, y down). Seen from above with north up the screen, the engine's
# winding makes every band triangle front-facing except the sub-unit fan
# slivers (ground-markers.md 12.9); a mirrored view must drop them instead.
func _wp12_band_fill_cull(t) -> void:
	const Fill := preload("res://render/DragBandFill.gd")
	var m = DragBandMeshT.new()
	var flat := func(_x: int, _y: int) -> int: return 100
	var solid := func(_cx: int, _cy: int) -> bool: return true
	var ax := 0x8137
	var ay := 0x7f91
	m.build(ax, ay, ax + 0x9a0, ay - 0x6f3, 0x0a3, flat, func(_cx: int, _cy: int) -> int: return 100, solid)
	var up := func(i: int):
		var v: Array = m.pool[i]
		return Vector2(float(EnginePhysicsT.s16(int(v[0]) - ax)), -float(EnginePhysicsT.s16(int(v[2]) - ay)))
	var mirror := func(i: int):
		var v: Array = m.pool[i]
		return Vector2(-float(EnginePhysicsT.s16(int(v[0]) - ax)), -float(EnginePhysicsT.s16(int(v[2]) - ay)))
	var a: Array = Fill.kept_triangles(m, up)
	var b: Array = Fill.kept_triangles(m, mirror)
	var ka := 0
	var kb := 0
	for x in a:
		ka += 1 if x[3] else 0
	for x in b:
		kb += 1 if x[3] else 0
	t.check(a.size() > 50, "WP12-30: the test band has triangles (%d)" % a.size())
	t.check(ka >= a.size() - 4, "WP12-30: seen from above, the fill keeps every band triangle but sub-unit slivers (%d of %d)" % [ka, a.size()])
	t.check(kb <= 4, "WP12-30: in a mirrored view the emitter's test drops them (%d kept)" % kb)

