extends RefCounted
#
# The hover REST before a world popup opens (popTB FUN_0045c390 / D3D
# FUN_0044d0c0 -> 0x4163f0, docs/formats/building-info-popup.md 7.5.6). The playtester,
# 2026-10-21: ours opened the tree popup the instant the pointer touched it.
# run_tests.gd's test_hover_rest hands itself in as `t`.

const HoverRest = preload("res://ui/HoverRest.gd")


func run(t) -> void:
	print("\n[hover rest]")
	_rule(t)
	_wiring(t)


# The counter itself, frame by frame.
func _rule(t) -> void:
	var r = HoverRest.new()
	var fired_at := -1
	var fires := 0
	for i in 100:
		if r.step("tree", 40.0):
			fires += 1
			if fired_at < 0:
				fired_at = i
	# Frame 0 lands (count = 0), frames 1..40 count to thr = 40, frame 41 is
	# the first with count == thr: tip drawn AND popup opened, then count = 41.
	t.eq(fired_at, 41, "popup opens on frame thr + 1 = 41 after landing (40 fps)")
	t.eq(fires, 1, "exactly once per rest, however long it lasts")
	t.eq(r.threshold, 40, "threshold = measured fps")

	# Pointer MOTION is not an input: only the key is. A different thing, or
	# nothing, restarts the count from zero.
	r = HoverRest.new()
	for i in 30:
		r.step("a", 40.0)
	r.step("b", 40.0)
	var at := -1
	for i in 60:
		if r.step("b", 40.0):
			at = i + 1
			break
	t.eq(at, 41, "a different thing restarts the rest")
	r.reset()
	for i in 30:
		r.step("a", 40.0)
	r.step(null, 40.0)            # FUN_0045a370: nothing hovered this frame
	at = -1
	for i in 60:
		if r.step("a", 40.0):
			at = i
			break
	t.eq(at, 41, "leaving and coming back restarts the rest")

	# max(fps, 12), latched once ([0x575658] is never written 0 again).
	r = HoverRest.new()
	at = -1
	for i in 40:
		if r.step("a", 5.0):
			at = i
			break
	t.eq(at, 13, "below 12 fps the threshold is 12 frames")
	r.reset()
	at = -1
	for i in 80:
		if r.step("a", 60.0):
			at = i
			break
	t.eq([at, r.threshold], [13, 12], "the threshold is latched at its first use")


# Main: pointer motion never OPENS a popup; resting does, after the rest.
func _wiring(t) -> void:
	var Buildings = load("res://sim/Buildings.gd")
	var MainScript = load("res://Main.gd")
	var Popup = load("res://ui/BuildingInfoPopup.gd")
	var m = MainScript.new()
	m.buildings = Buildings.new()
	m._info_popup = Popup.new()
	m._hover_at = Vector2(500, 300)       # the pinned pointer _hover_pointer reads
	var na := Node3D.new()
	var nb := Node3D.new()
	var pa := {"owner": 0, "node": na, "gx": 10, "gy": 12, "kind": "brave"}
	var pb := {"owner": 0, "node": nb, "gx": 11, "gy": 12, "kind": "brave"}
	m.hovered_unit = pa
	m._update_info_popup(Vector2(500, 300))
	t.check(m._info_popup_subject.is_empty(), "pointer motion onto a person opens nothing")
	# One rest step per main-loop ITERATION (DrawClock.iter_steps, brief B6): a
	# frame here is one Godot frame of exactly one 25 ms iteration.
	var DC = load("res://sim/DrawClock.gd")
	DC.reset()
	var dt := 0.025
	for i in 41:
		DC.advance(dt)
		m._tick_popup_rest(dt)
	t.check(m._info_popup_subject.is_empty(), "41 frames of rest: still nothing")
	DC.advance(dt)
	m._tick_popup_rest(dt)
	t.eq(int(m._info_popup_subject.get("person", 0)), na.get_instance_id(),
		"frame 42 (thr + 1 after landing): the popup opens")
	# Onto another person: A's popup is not replaced until B has been rested on.
	m.hovered_unit = pb
	for i in 41:
		DC.advance(dt)
		m._tick_popup_rest(dt)
	t.eq(int(m._info_popup_subject.get("person", 0)), na.get_instance_id(),
		"another thing: the old popup stays until the new rest completes")
	DC.advance(dt)
	m._tick_popup_rest(dt)
	t.eq(int(m._info_popup_subject.get("person", 0)), nb.get_instance_id(),
		"then the new one opens")
	DC.reset()
	na.free()
	nb.free()
	m._info_popup.free()
	m.free()
