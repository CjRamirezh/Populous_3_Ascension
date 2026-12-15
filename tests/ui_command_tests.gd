extends RefCounted
#
# FUN_00479f00's view and panel arms (render/ViewLadder.gd,
# docs/engine/decodes/ui_command.md) held to D3DPopTB.exe (ui_command.json),
# then Main's use of them: the ladder over our cam_states indices, the eased
# re-target from the live state, the paused refusal and the panel command.
# run_tests.gd's test_ui_command hands itself in as `t`.

const VL = preload("res://render/ViewLadder.gd")


func run(t) -> void:
	print("\n[UI command executor FUN_00479f00: ladder, view set, panel]")
	_oracle(t)
	_main(t)


func _oracle(t) -> void:
	var doc: Dictionary = t._oracle("ui_command")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["ladder"]:
		var view := int(c[0])
		var ov := int(c[1]) == 2
		var b := int(c[2])
		var step := VL.zoom_step(view, ov, b)
		# What the engine's state says happened.
		var calls: Array = c[7]
		var eng := VL.NONE
		if calls.has("ov"):
			eng = VL.OV_LEAVE if int(c[4]) == 2 and ov else VL.OV_ENTER
		elif int(c[5]) == 1:
			eng = int(c[3])
		if step != eng:
			bad.append([c.slice(0, 3), eng, step])
		# An eased step saves the view it leaves in 0x89c6eb.
		if step >= 0 and int(c[4]) != view:
			bad.append([c.slice(0, 3), "saved %d" % int(c[4]), "saved %d" % view])
	for c in doc["set"]:
		var a := int(c[0])
		var b := int(c[1])
		var want := VL.view_wrap(a) if b == 0 else (a & 0xff)
		if int(c[2]) != want:
			bad.append([["set", a, b], int(c[2]), want])
		if (b == 0) != (int(c[4]) == 1):
			bad.append([["set", a, b], "ease bit %d" % int(c[4]), "ease %s" % str(b == 0)])
	for c in doc["panel"]:
		var forced := int(c[0]) != 0 or int(c[1]) != 0
		var hid := VL.panel_hidden(int(c[2]) != 0, forced, int(c[3]))
		var eng_hid := (int(c[4]) & 4) != 0
		if hid != eng_hid:
			bad.append([c.slice(0, 4), eng_hid, hid])
		if (int(c[4]) & ~4) != 2:
			bad.append([c.slice(0, 4), "other bits %x" % int(c[4]), "untouched"])
		if not (c[5] as Array).has("relay"):
			bad.append([c.slice(0, 4), str(c[5]), "relay"])
	t._oracle_verdict("ui_command", doc, bad)


func _main(t) -> void:
	var main_script = load("res://Main.gd")
	t.check(main_script != null, "ui_command: Main.gd loads")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	# Every panel write in Main goes through _panel_cmd (command 8), bar the
	# pause menu's own direct bit flip (0x458060 / 0x458710, which set and
	# clear bit 4 without the command) and the helper itself.
	var direct := 0
	for line in src.split("\n"):
		if line.strip_edges().begins_with("#"):
			continue
		if "panel.visible = " in line:
			direct += 1
	t.check(direct == 2, "ui_command: panel.visible is written only by _panel_cmd and the pause menu (found %d writes)" % direct)
	# The ladder index <-> record map Main uses.
	t.check(main_script.LADDER_RECORDS == [3, 0, 2, 4],
		"ui_command: Main's ladder indices are VCONFIG records 3, 0, 2, 4")
	# The Armageddon camera rung (armageddon.md 8.1), held to the exe: the
	# create's camera block run in Unicorn always lands on VCONFIG record 0,
	# copied whole for the current resolution mode, and Main must pick the
	# ladder index that holds that record (index 1, the default view).
	var av_txt := FileAccess.get_file_as_string("res://gamedata/oracle/arma_view.json")
	var av = JSON.parse_string(av_txt) if av_txt != "" else null
	t.check(av is Dictionary and (av["cases"] as Array).size() == 100,
		"ui_command: oracle arma_view loads (100 cases)")
	var cam_json = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/camera.json"))
	if av is Dictionary and cam_json is Dictionary:
		var bad := 0
		for c in av["cases"]:
			var rec: int = int(c[3])
			var mv = cam_json["modes"][int(c[0])]
			var views: Array = mv["views"] if mv is Dictionary else mv
			var v: Dictionary = views[rec]
			if rec != int(c[4]) or main_script.LADDER_RECORDS[main_script.arma_ladder_view()] != rec \
					or int(v["curvature_k"]) != int(c[5]) or int(v["pitch_raw"]) != int(c[6]):
				bad += 1
		t.check(bad == 0, "ui_command: Armageddon's rung is the exe's record in all %d oracle cases (%d disagree)"
			% [(av["cases"] as Array).size(), bad])
	t.check(main_script.arma_ladder_view() == 1,
		"ui_command: Armageddon forces ladder index 1 (record 0, the default view), not the zoomed-in rung")
	var m = main_script.new()
	m.world = preload("res://sim/World.gd").new()
	m.flat_world = true
	var cam := Camera3D.new()
	m.camera = cam
	t.root.add_child(cam)
	# '+' from record 0 -> record 3 (index 0), eased.
	m.cam_view = 1
	m._cam_prev = 1
	m._cam_ease = 1.0
	m._zoom(-1.0)
	t.check(m.cam_view == 0 and m._cam_ease == 0.0 and m._cam_prev == 1,
		"ui_command: zoom in from record 0 eases to record 3")
	# '+' again at record 3: not a rung further in, nothing moves.
	m._cam_ease = 1.0
	m._zoom(-1.0)
	t.check(m.cam_view == 0 and m._cam_ease == 1.0, "ui_command: zoom in at record 3 does nothing")
	# Record 4 (overhead) is not a rung: both keys do nothing.
	m.cam_view = 3
	m._cam_prev = 3
	m._zoom(-1.0)
	m._zoom(1.0)
	t.check(m.cam_view == 3 and m._cam_ease == 1.0, "ui_command: zoom at record 4 does nothing either way")
	# An interrupted ease re-targets from the LIVE view (FUN_00417510 steps the
	# live record): out to record 2, half way, then back in to record 0.
	m.cam_view = 1
	m._cam_prev = 1
	m._cam_ease = 1.0
	m._flyby_from_state = {}
	m._zoom(1.0)
	t.check(m.cam_view == 2 and m._cam_ease == 0.0, "ui_command: zoom out from record 0 eases to record 2")
	m._cam_ease = 0.5
	var live: Dictionary = m._cam_state()
	m._zoom(-1.0)
	t.check(m.cam_view == 1 and m._cam_ease == 0.0, "ui_command: ...and back in, eased to record 0")
	var from: Dictionary = m._cam_state()
	t.check(is_equal_approx(float(from.tilt), float(live.tilt)) \
		and is_equal_approx(float(from.f_px), float(live.f_px)),
		"ui_command: the new ease starts from where the camera was (tilt %.4f vs %.4f), not from record 2"
		% [float(from.tilt), float(live.tilt)])
	# Paused ([0x89c661] & 2): the zoom keys are second-stage arms, refused.
	m._cam_ease = 1.0
	m._flyby_from_state = {}
	m._key_paused = true
	m._zoom(-1.0)
	t.check(m.cam_view == 1, "ui_command: no zoom while paused (0x4abbea)")
	m._key_paused = false
	# The panel command: forced hidden in Armageddon mode, shown at its end.
	var p := Control.new()
	m.panel = p
	m._panel_cmd(1)
	t.check(not p.visible, "ui_command: command 8 with +1 hides the panel")
	m._panel_cmd(0)
	t.check(p.visible, "ui_command: command 8 with 0 toggles it back")
	m._arma_mode_on = true
	m._panel_cmd(-1)
	t.check(not p.visible, "ui_command: in Armageddon mode a 'show' still hides it")
	m._panel_cmd(0)
	t.check(not p.visible, "ui_command: ...and F10's toggle cannot show it")
	m._arma_mode_on = false
	m._panel_cmd(-1)
	t.check(p.visible, "ui_command: out of Armageddon mode -1 shows it")
	m.panel = null
	p.free()
	m.camera = null
	cam.queue_free()
	m.free()
