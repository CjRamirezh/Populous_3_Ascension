extends RefCounted
#
# THE MIDDLE-BUTTON CAMERA DRAG (sim/MiddleDrag.gd,
# docs/engine/decodes/middle_drag.md) against D3DPopTB.exe's own execution:
# gamedata/oracle/middle_drag.json runs the press (0x4ab558), the drag arm of
# FUN_004adbb0 and the coast FUN_004424b0(0) frame by frame. Then three
# perturbations that must each fail (the check is shown to bite), and the
# wiring in Main: the button, the harness pinning, the cursor frames.

const MiddleDrag = preload("res://sim/MiddleDrag.gd")
const OsPointer = preload("res://ui/OsPointer.gd")


# Replays one case; returns "" when it matches, else what differed.
# `amount_bias` / `mode_bias` are the perturbations.
static func replay(k: Array, amount_bias := 0, mode_bias := 0) -> String:
	var h := int(k[0])
	var mode := MiddleDrag.press_mode(int(k[2]) + mode_bias, h)
	if mode != int(k[6]):
		return "mode %d vs %d" % [mode, int(k[6])]
	var c: Array = k[3]
	var cam := [int(c[0]), int(c[1]), int(c[2])]
	var amount := int(k[4]) + amount_bias
	var mom_on := int(k[5]) != 0
	var st := MiddleDrag.begin(mode, int(k[1]), int(k[2]))
	var mom := MiddleDrag.new_momentum()
	var path: Array = k[7]
	var frames: Array = k[8]
	for i in frames.size():
		if i < path.size():
			MiddleDrag.drag(st, mom, cam, int(path[i][0]), int(path[i][1]), amount, mom_on)
		MiddleDrag.coast(mom, cam, amount, mom_on)
		var got := [cam[0], cam[1], cam[2], mom["c7"], mom["c9"], mom["cb"]]
		var want: Array = frames[i]
		for j in 6:
			if int(got[j]) != int(want[j]):
				return "frame %d: %s vs %s" % [i, str(got), str(want)]
	return ""


# One camera-KEY case (gamedata/oracle/camera_key_glide.json, FUN_004424b0
# run whole): held frames write the channel's word (MiddleDrag.key_word,
# signed by the key) then coast; released frames coast only. Also: the words
# the release leaves are exactly MiddleDrag.key_glide's sequence. "" = match.
static func replay_keys(k: Array, fps_bias := 0) -> String:
	var c: Array = k[0]
	var cam := [int(c[0]), int(c[1]), int(c[2])]
	var amount := int(k[1])
	var mom_on := int(k[2]) != 0
	var fps := int(k[3]) + fps_bias
	var keys := int(k[4])
	var held := int(k[5])
	var frames: Array = k[6]
	var ch := "c7" if keys & 0x30 else ("c9" if keys & 3 else "cb")
	var sgn := 1 if keys & 0x25 else -1
	var w := sgn * MiddleDrag.key_word(ch == "c7", fps, (keys & 0x40) != 0)
	var mom := MiddleDrag.new_momentum()
	var gl: Array = MiddleDrag.key_glide(w, amount, mom_on)
	for i in frames.size():
		if i < held:
			mom[ch] = w
		MiddleDrag.coast(mom, cam, amount, mom_on)
		var got := [cam[0], cam[1], cam[2], mom["c7"], mom["c9"], mom["cb"]]
		var want: Array = frames[i]
		for j in 6:
			if int(got[j]) != int(want[j]):
				return "frame %d: %s vs %s" % [i, str(got), str(want)]
		if i >= held - 1:
			var gi := i - held + 1
			var expect := int(gl[gi]) if gi < gl.size() else 0
			if int(mom[ch]) != expect:
				return "frame %d: key_glide %d vs %d" % [i, expect, int(mom[ch])]
	return ""


func run(t) -> void:
	print("\n[middle-button camera drag]")
	var kd: Dictionary = t._oracle("camera_key_glide")
	if not kd.is_empty():
		var kbad: Array = []
		var kp := 0
		for k in kd["cases"]:
			var why := replay_keys(k)
			if why != "":
				kbad.append([k.slice(0, 6), why, "-"])
			if replay_keys(k, 1) != "":
				kp += 1
		t._oracle_verdict("camera_key_glide", kd, kbad)
		t.check(kp > 100, "camera_key_glide: an fps off by one breaks %d cases (the check bites)" % kp)
	var doc: Dictionary = t._oracle("middle_drag")
	if not doc.is_empty():
		var bad: Array = []
		var rot := 0
		var glide := 0
		for k in doc["cases"]:
			var why := replay(k)
			if why != "":
				bad.append([k.slice(0, 7), why, "-"])
			if int(k[6]) == MiddleDrag.MODE_ROTATE:
				rot += 1
			if (k[8] as Array).size() > (k[7] as Array).size() + 1:
				glide += 1
		t._oracle_verdict("middle_drag", doc, bad)
		t.check(rot > 100 and rot < (doc["cases"] as Array).size() - 100,
			"middle_drag: the fixture covers both modes (%d rotate)" % rot)
		t.check(glide > 50, "middle_drag: the fixture has releases that glide (%d)" % glide)
		# Perturbations: each must break the replay somewhere.
		var p_amount := 0
		var p_mode := 0
		var p_floor := 0
		MiddleDrag.perturb_floor = true
		for k in doc["cases"]:
			if replay(k) != "":
				p_floor += 1
		MiddleDrag.perturb_floor = false
		for k in doc["cases"]:
			if replay(k, 1) != "":
				p_amount += 1
			if replay(k, 0, 1) != "":
				p_mode += 1
		print("  middle_drag: %d cases, %d rotate, %d glide; perturbed amount %d, line %d, floor %d"
			% [(doc["cases"] as Array).size(), rot, glide, p_amount, p_mode, p_floor])
		t.check(p_amount > 300, "middle_drag perturbed: amount + 1 breaks %d cases" % p_amount)
		t.check(p_mode > 10, "middle_drag perturbed: the 13/16 line one pixel off breaks %d cases" % p_mode)
		t.check(p_floor > 100, "middle_drag perturbed: floor for trunc breaks %d cases" % p_floor)

	# Pure rules, stated at their edges.
	t.eq(MiddleDrag.press_mode(390, 480), MiddleDrag.MODE_PAN, "y = 13H/16 still pans (jge)")
	t.eq(MiddleDrag.press_mode(391, 480), MiddleDrag.MODE_ROTATE, "y past 13H/16 rotates")
	t.eq(MiddleDrag.sens(MiddleDrag.DEFAULT_AMOUNT), 152, "default momentum factor 4*8+0x78")
	t.eq(MiddleDrag.sens(30), 255, "factor clamps at 255")
	t.eq(MiddleDrag.frame_for(MiddleDrag.MODE_PAN), 28, "pan shows POINT0-0 28")
	t.eq(MiddleDrag.frame_for(MiddleDrag.MODE_ROTATE), 29, "rotate shows POINT0-0 29")
	for f in [28, 29]:
		t.check(OsPointer.frame_image(f) != null, "cursor frame %d is a converted file that loads" % f)

	# Wiring in Main (source checks: the paths need a live viewport).
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var arm := src.substr(src.find("MOUSE_BUTTON_MIDDLE:"), 600)
	t.check(arm.contains("_mmb_press("), "the middle button arms the camera drag")
	t.check(not arm.contains("_begin_sculpt_hold"),
		"the middle button no longer lowers land (that binding was ours)")
	var press := src.substr(src.find("func _mmb_press("), 1400)
	t.check(press.contains("--shot") and press.contains("overview_on"),
		"a press is refused in a harness shot and in the overview (event 0x9f)")
	var step := src.substr(src.find("func _step_middle_drag("), 2400)
	t.check(step.contains("_mmb_locked()"), "an input lock cancels the drag (0x4af18a)")
	var lk := src.substr(src.find("func _mmb_locked("), 400)
	t.check(lk.contains("_input_disabled()"),
		"the lock test is the input-disabled bit (every pause reason, the flyby)")
	t.check(step.contains("DrawClock.period_s()"), "the drag and coast step per DRAWN frame")
	var edge := src.substr(src.find("func _edge_scroll_allowed("), 800)
	t.check(edge.contains("_mmb"), "edge scroll is off while the drag is armed (0x4adbe5)")
	var esc := src.substr(src.find("func _action_9b("), 1600)
	t.check(esc.contains("_mmb_release("), "ESC issues action 0x9a: the drag ends")
