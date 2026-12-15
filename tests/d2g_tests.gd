extends RefCounted
#
# The 2026-10-22 D2 queue (docs/decode-debt.md): the Swarm insect's six marks,
# the sound variant pick (Magical Shield's chime), the tutorial's ZOOM_TO /
# TURN_PANEL_ON, and the re-route consumer (B-MV7). Bodies here; run_tests.gd's
# test_d2g_queue hands itself in as `t`.

const SwarmMarks = preload("res://ui/SwarmMarks.gd")
const SwarmMarks3D = preload("res://render/SwarmMarks3D.gd")
const Insects = preload("res://sim/Insects.gd")
const PopWorld = preload("res://sim/World.gd")
const AudioBank = preload("res://audio/AudioBank.gd")
const GameAISim = preload("res://sim/GameAISim.gd")
const PersonMover = preload("res://sim/PersonMover.gd")


func run(t) -> void:
	print("\n[D2 queue 2026-10-22]")
	_swarm_marks(t)
	_sound_variant(t)
	_zoom_and_panel(t)
	_reroute(t)


# --- (a) the Swarm insect: SIX marks, a 2x2 block / the D3D moth ----------------
func _swarm_marks(t) -> void:
	var w := PopWorld.new()
	var seed := [0x2545f491]
	var rnd := func() -> int:
		seed[0] = (int(seed[0]) * 1103515245 + 12345) & 0x7fffffff
		return int(seed[0]) >> 8
	var bugs: Array = Insects.birth(w, 0, 0, rnd)
	t.eq(bugs.size(), 60, "swarm: sixty insects")
	var marks := 0
	var same := true
	for b in bugs:
		var o: Array = SwarmMarks.offsets(b)
		marks += o.size()
		same = same and o[0] == Vector2i.ZERO
		for j in range(5):
			# each offset pair is added to the ORIGINAL position, never cumulatively
			same = same and o[j + 1] == Vector2i(int(b["offs"][2 * j]), int(b["offs"][2 * j + 1]))
	t.check(same, "swarm: a mark is the insect's own point, then each of its five offset pairs")
	t.eq(marks, 360, "swarm: a fresh swarm of 60 draws 360 marks (display command 0x11 x 6)")
	# popTB's mark: a 2x2 block whose top-left is the projected point - (5, 10).
	var p := Vector2(100.0, 200.0)
	t.eq(SwarmMarks.block_rect(p, 1.0), Rect2(95.0, 190.0, 2.0, 2.0), "swarm: a 2x2 block at (x-5, y-10)")
	t.eq(SwarmMarks.block_rect(p, 1.5), Rect2(92.5, 185.0, 3.0, 3.0),
		"swarm: the block and its anchor scale with the window (k = height / 480)")
	# D3D's triangle: (x-5, y-10) (x+2, y-10) (x-5, y-3).
	t.eq(SwarmMarks.moth_tri(p, 1.0), PackedVector2Array([Vector2(95, 190), Vector2(102, 190),
		Vector2(95, 197)]), "swarm: the moth is a 7x7 right triangle at (x-5, y-10)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("SwarmMarks.offsets(bug)") and src.contains("_swarm_marks.set_marks("),
		"swarm: Main draws every insect through the six-mark offsets (reachability pin)")
	t.check(FileAccess.file_exists("res://gamedata/misc/d3d/insect.png"),
		"swarm: the D3D moth texture is converted")
	# The marks are drawn by ONE MultiMesh at their world points, sized in
	# screen pixels and depth-tested on the GPU (render/SwarmMarks3D.gd), so no
	# per-insect ground march is left on the CPU.
	t.check(src.contains("SwarmMarks3D.new()") and not src.contains("_swarm_occ"),
		"swarm: Main draws the marks through render/SwarmMarks3D.gd, no CPU occlusion march")
	var mm = SwarmMarks3D.new()
	var wp := PackedVector3Array([Vector3(1, 2, -3), Vector3(4, 5, -6)])
	var wc := PackedColorArray([Color.BLACK, Color(0.9, 0.14, 0.1)])
	mm.set_marks(wp, wc, false)
	t.eq(mm.multimesh.visible_instance_count, 2, "swarm 3D: one instance per mark")
	# (Read back from the buffer the node sends: the headless dummy renderer
	# answers zeros for get_instance_transform.)
	var b: PackedFloat32Array = mm._buf.slice(SwarmMarks3D.FLOATS, 2 * SwarmMarks3D.FLOATS)
	t.eq(Vector3(b[3], b[7], b[11]), Vector3(4, 5, -6),
		"swarm 3D: an instance sits at its mark's world point, identity basis")
	t.check(b[0] == 1.0 and b[5] == 1.0 and b[10] == 1.0 and b[1] == 0.0,
		"swarm 3D: ...with an identity basis")
	t.eq(Color(b[12], b[13], b[14], b[15]), Color(PackedFloat32Array([0.9])[0],
		PackedFloat32Array([0.14])[0], PackedFloat32Array([0.1])[0], 1.0),
		"swarm 3D: and carries its colour as custom data")
	var mat: ShaderMaterial = mm.material_override
	t.eq(mat.get_shader_parameter("anchor"), SwarmMarks.ANCHOR, "swarm 3D: anchor (5, 10) design px")
	t.eq(float(mat.get_shader_parameter("leg")), SwarmMarks.BLOCK, "swarm 3D: the popTB block is 2 design px")
	mm.set_marks(wp, wc, true)
	t.eq(float(mat.get_shader_parameter("leg")), SwarmMarks.MOTH, "swarm 3D: the moth's legs are 7 design px")
	mm.clear()
	t.eq(mm.multimesh.visible_instance_count, 0, "swarm 3D: clear draws nothing")
	mm.free()


func _fixture(name: String) -> Dictionary:
	var f := FileAccess.open("res://gamedata/oracle/%s.json" % name, FileAccess.READ)
	if f == null:
		return {}
	var d = JSON.parse_string(f.get_as_text())
	return d if d is Dictionary else {}


# --- (b) the sound variant pick (oracle dec4_sound_variant, 3,664 cases) ------------
func _sound_variant(t) -> void:
	var b := AudioBank.new()
	if not b.load_manifest() or b.event_table.is_empty():
		t.skipped += 1
		print("  (skip: no audio manifest / event table)")
		return
	var doc := _fixture("dec4_sound_variant")
	if doc.is_empty():
		t.skipped += 1
		print("  (skip: no gamedata/oracle/dec4_sound_variant.json)")
		return
	var bad := 0
	var first_bad := []
	for c in doc["cases"]:
		var row: Dictionary = b.event(int(c[0]))
		var r := AudioBank.variant_next(int(c[1]))
		var sample := AudioBank.variant_sample(int(row["first"]), int(row["count"]), r)
		if sample != int(c[3]) or r != int(c[4]):
			bad += 1
			if first_bad.is_empty():
				first_bad = [c, sample, r]
	t.check(bad == 0, "sound variant: %d of %d engine cases disagree (first %s)"
		% [bad, (doc["cases"] as Array).size(), str(first_bad)])
	# Magical Shield's incantation (135 / 157, first 0, count 2) plays `convert`
	# one start in two - and nothing else; the 19 count-1 silences stay silent.
	for ev in [135, 157]:
		t.check(b.event_can_play(ev), "sound variant: event %d can sound" % ev)
		var names := {}
		b.sound_seed = 12345
		var played := 0
		for i in range(400):
			var n := b.pick_sfx_for_event(ev)
			names[n] = true
			if n != "":
				played += 1
		t.check(names.keys().size() == 2 and names.has("") and names.has("convert"),
			"sound variant: event %d plays `convert` or nothing (%s)" % [ev, str(names.keys())])
		t.check(played > 140 and played < 260,
			"sound variant: ...about one start in two (%d of 400)" % played)
	for ev in [0, 89, 160, 223]:
		t.check(not b.event_can_play(ev) and b.pick_sfx_for_event(ev) == "",
			"sound variant: event %d (first 0, count 1) is silent" % ev)
	# A first > 0 row is unchanged: every start names one of its samples.
	var chop: Array = b.event_samples(1)
	var all_in := true
	for i in range(200):
		all_in = all_in and chop.has(b.pick_sfx_for_event(1))
	t.check(all_in and not chop.is_empty(), "sound variant: a first>0 row still picks only its own samples")
	var src := FileAccess.get_file_as_string("res://audio/SfxPlayer.gd")
	t.check(src.contains("bank.event_can_play(id)"), "sound variant: SfxPlayer asks event_can_play, not 'has samples'")
	t.check(not FileAccess.get_file_as_string("res://Main.gd").contains(
		"sfx_voices != null and sfx_voices.play_event(event)"),
		"sound variant: Main's fallback no longer rolls a second time after a silent start")


# --- (c) the tutorial's ZOOM_TO and TURN_PANEL_ON (oracles d1_zoom_to 400, d1_panel_on 300) --
func _zoom_and_panel(t) -> void:
	var zd := _fixture("d1_zoom_to")
	var pd := _fixture("d1_panel_on")
	if zd.is_empty() or pd.is_empty():
		t.skipped += 1
		print("  (skip: no gamedata/oracle/d1_zoom_to.json / d1_panel_on.json)")
		return
	var bad := 0
	var first_bad := []
	for c in zd["cases"]:
		var ops: Array = c[0]
		var got: Array = GameAISim.zoom_to_cut(int(ops[0][1]), int(ops[1][1]), int(ops[2][1]), int(c[1]) != 0)
		var want: Array = [] if c[2] == null else c[2]
		var same := got.size() == want.size()
		if same:
			for i in range(got.size()):
				same = same and int(got[i]) == int(want[i])
		if not same:
			bad += 1
			if first_bad.is_empty():
				first_bad = [c, got]
	t.check(bad == 0, "ZOOM_TO: %d of %d engine cases disagree (first %s)"
		% [bad, (zd["cases"] as Array).size(), str(first_bad)])
	bad = 0
	first_bad = []
	for c in pd["cases"]:
		var r: Dictionary = GameAISim.panel_on(int(c[0]), c[1])
		var want_states: Array = c[2]
		var want_pressed: String = "" if (c[3] as Array).is_empty() else String(c[3][0])
		var same := (r["states"] as Array).size() == want_states.size() and String(r["pressed"]) == want_pressed
		if same:
			for i in range(want_states.size()):
				same = same and int(r["states"][i]) == int(want_states[i])
		if not same:
			bad += 1
			if first_bad.is_empty():
				first_bad = [c, r]
	t.check(bad == 0, "TURN_PANEL_ON: %d of %d engine cases disagree (first %s)"
		% [bad, (pd["cases"] as Array).size(), str(first_bad)])
	# The script seam: both commands reach the game through `message_command`
	# (they own the human's screen), and are logged like any command.
	var ai := GameAISim.new()
	var seen := []
	ai.message_command = func(player: int, token: int, args: Array) -> int:
		seen.append([player, token, args.size()])
		return 0
	ai.command(0, GameAISim.CMD_ZOOM_TO, "ZOOM_TO", [{"value": 32}, {"value": 80}, {"value": 2016}])
	ai.command(0, GameAISim.CMD_TURN_PANEL_ON, "TURN_PANEL_ON", [{"value": 2}])
	t.eq(seen, [[0, 1111, 3], [0, 1143, 1]], "ZOOM_TO / TURN_PANEL_ON reach the game's message seam")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("GameAISim.zoom_to_cut(") and src.contains("_msg_zoom(_script_cell(v.call(0), v.call(1))")
		and src.contains("GameAISim.panel_on(") and src.contains("panel.show_tab("),
		"ZOOM_TO flies the camera and TURN_PANEL_ON presses the tab (reachability pin)")


# --- (d) B-MV7: the re-route request's consumer (oracle d1_reroute, 2,400 cases) -------
# The fixture runs the whole person-think prologue FUN_004d42a0; this holds the
# CONSUMER to it on what it alone decides: bit 31 is gone, a route request is
# made iff bit 31 was up and the walk is in POINT mode (0x80 clear), it is handed
# the stored destination (+0x4f), and the straight steer is re-asserted (0x1000
# up, 0x80 down) after it - and angle mode drops the request without a call.
func _reroute(t) -> void:
	var doc := _fixture("d1_reroute")
	if doc.is_empty():
		t.skipped += 1
		print("  (skip: no gamedata/oracle/d1_reroute.json)")
		return
	var bad := 0
	var routed_cases := 0
	var first_bad := []
	for c in doc["cases"]:
		var f_in := int(c[2])
		var dest := int(c[6])
		var want_calls: Array = []
		for k in c[18]:
			if String(k[0]) == "route":
				want_calls.append(int(k[1]))
		var calls: Array = []
		var m := PersonMover.new()
		m.route_request = func(_p: Dictionary, d: Vector2i) -> void:
			calls.append(int(d.x) | (int(d.y) << 16))
		var p := {"flags": f_in, "dest": Vector2i(dest & 0xffff, (dest >> 16) & 0xffff)}
		var did := m.consume_reroute(p)
		var f_out := int(c[11])
		var want := (f_in & 0x80000000) != 0 and (f_in & 0x80) == 0
		var ok := did == want and calls == want_calls and (int(p["flags"]) & 0x80000000) == 0 \
			and (f_out & 0x80000000) == 0
		if want:
			routed_cases += 1
			ok = ok and (int(p["flags"]) & 0x1000) != 0 and (int(p["flags"]) & 0x80) == 0 \
				and (f_out & 0x1000) != 0 and (f_out & 0x80) == 0
		if not ok:
			bad += 1
			if first_bad.is_empty():
				first_bad = [c.slice(0, 7), c[11], calls, int(p["flags"])]
	t.check(bad == 0, "re-route consumer: %d of %d engine cases disagree (first %s)"
		% [bad, (doc["cases"] as Array).size(), str(first_bad)])
	t.check(routed_cases > 200, "re-route consumer: the fixture exercises the route request (%d cases)" % routed_cases)
	# Wired: People consumes the request at the top of the person's turn, and Main
	# answers it for the plan-bit walker only.
	var ps := FileAccess.get_file_as_string("res://sim/People.gd")
	t.check(ps.contains("mover.consume_reroute(p)"), "re-route consumer: People serves it at the top of the turn")
	var ms := FileAccess.get_file_as_string("res://Main.gd")
	t.check(ms.contains("people.mover.route_request = ") and ms.contains("func _reroute_request("),
		"re-route consumer: Main answers the route request")
	# The hook's no-op arm: a walker with no plan bit (no crew job) is left alone.
	var q := {"flags": PersonMover.F_REROUTE, "dest": Vector2i(1000, 2000)}
	var m2 := PersonMover.new()
	var asked := [0]
	m2.route_request = func(_p: Dictionary, _d: Vector2i) -> void:
		asked[0] += 1
	m2.consume_reroute(q)
	t.check(asked[0] == 1 and q["dest"] == Vector2i(1000, 2000)
		and (int(q["flags"]) & PersonMover.F_REROUTE) == 0 and (int(q["flags"]) & PersonMover.F_STEER) != 0,
		"re-route consumer: the request is made once, clears the bit, re-asserts the steer and leaves dest alone")
