extends RefCounted
#
# The level FLYBY (sim/Flyby.gd, docs/engine/decodes/flyby.md). Bodies here;
# run_tests.gd's test_flyby hands itself in as `t`.
#
# Two oracle fixtures hold the arithmetic case for case:
#   flyby_plan.json  FUN_0044a070, the channel planner, 3,000 cases (float BIT
#                    patterns, so a one-ulp disagreement is a failure);
#   flyby_run.json   every FLYBY block the campaign ships, run frame by frame
#                    through the engine's own driver (132 runs, 22,722 frames).
# The rest are staged: level 1's whole flyby, SPACE, the input rules.

const Flyby = preload("res://sim/Flyby.gd")

const OP_TOKEN := {
	"ALLOW_INTERRUPT": 1208, "SET_EVENT_POS": 1209, "SET_EVENT_ANGLE": 1210,
	"SET_EVENT_ZOOM": 1211, "SET_EVENT_INT_POINT": 1212,
	"SET_EVENT_TOOLTIP": 1213, "SET_END_TARGET": 1214,
}
const KEPT := ["pause_off", "tooltip", "view0", "cancelled", "message"]


func run(t) -> void:
	print("\n[flyby]")
	_plan(t)
	_run_fixture(t)
	_run_fixture(t, "flyby_look")
	_level1(t)
	_space(t)
	_input_rules(t)
	_setters(t)
	_wiring(t)


static func bits(S: PackedFloat32Array, i: int) -> int:
	return S.to_byte_array().decode_u32(i * 4)


static func from_bits(b: int) -> float:
	var a := PackedByteArray()
	a.resize(4)
	a.encode_u32(0, b)
	return a.decode_float(0)


func _plan(t) -> void:
	var doc: Dictionary = t._oracle("flyby_plan")
	if doc.is_empty():
		return
	var bad := 0
	var shown := 0
	for c in doc["cases"]:
		var S := PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0])
		var T := PackedFloat32Array([0.0, 0.0])
		S[3] = from_bits(int(c[2]))
		Flyby.plan(int(c[0]), int(c[1]), S, T)
		var ours := [bits(S, 0), bits(S, 1), bits(S, 2), bits(S, 3), bits(S, 4),
			bits(T, 0), bits(T, 1)]
		var want := [int(c[3]), int(c[4]), int(c[5]), int(c[6]), int(c[7]),
			int(c[8]), int(c[9])]
		if ours != want:
			bad += 1
			if shown < 3:
				shown += 1
				printerr("    plan(delta=%d, dur=%d, v0=%f): engine %s ours %s"
					% [int(c[0]), int(c[1]), from_bits(int(c[2])), str(want), str(ours)])
	t.eq(bad, 0, "flyby_plan: the planner agrees with FUN_0044a070 in all %d cases (bit for bit)"
		% (doc["cases"] as Array).size())


# One run of the fixture's setup, up to (not including) the frame loop.
func _stage(c: Dictionary) -> Flyby:
	Flyby.avg_fps = int(c["avg"])
	var fb := Flyby.new()
	if bool(c["create"]):
		fb.create()
	for op in c["ops"]:
		var a: Array = []
		for v in op[1]:
			a.append(int(v))
		fb.script_command(int(OP_TOKEN[op[0]]), a)
	fb.cam_x = int(c["cam"][0])
	fb.cam_y = int(c["cam"][1])
	fb.cam_b = int(c["cam"][2])
	fb.cam_z = int(c["cam"][3])
	fb.start()
	fb.take_effects()
	return fb


func _norm_events(effs: Array, frame: int, out: Array) -> void:
	for e in effs:
		if not KEPT.has(e[0]):
			continue
		var row: Array = [frame, String(e[0])]
		for i in range(1, e.size()):
			row.append(int(e[i]))
		out.append(row)


func _fixture_events(c: Dictionary) -> Array:
	var out: Array = []
	for e in c["events"]:
		var row: Array = []
		for v in e:
			row.append(v if v is String else int(v))
		out.append(row)
	return out


# `flyby_look`: synthetic INT_POINT blocks through the same driver (no shipped
# script uses type 4), which holds the look channel's D/2 plan (0x449d50).
func _run_fixture(t, name := "flyby_run") -> void:
	var doc: Dictionary = t._oracle(name)
	if doc.is_empty():
		return
	var bad_frames := 0
	var bad_events := 0
	var bad_len := 0
	var total := 0
	var shown := 0
	for c in doc["cases"]:
		var fb := _stage(c)
		var fps := int(c["fps"])
		var inter := int(c["interrupt"])
		var want_frames: Array = c["frames"]
		var events: Array = []
		var i := 0
		while i < 3000:
			if i == inter:
				fb.interrupt()
			fb.frame(fps)
			_norm_events(fb.take_effects(), i, events)
			if i < want_frames.size():
				var w: Array = want_frames[i]
				var got := [fb.cam_x, fb.cam_y, fb.cam_b, Flyby.s16(fb.cam_z), fb.mask, fb.flags]
				total += 1
				var ok := true
				for k in range(6):
					if got[k] != int(w[k]):
						ok = false
				if not ok:
					bad_frames += 1
					if shown < 4:
						shown += 1
						printerr("    %s block %d frame %d: engine %s ours %s"
							% [c["script"], int(c["block"]), i, str(w), str(got)])
			i += 1
			if not fb.is_running():
				break
		if i != want_frames.size():
			bad_len += 1
			if shown < 4:
				shown += 1
				printerr("    %s block %d: ran %d frames, engine %d"
					% [c["script"], int(c["block"]), i, want_frames.size()])
		if events != _fixture_events(c):
			bad_events += 1
			if shown < 6:
				shown += 1
				printerr("    %s block %d events: engine %s ours %s" % [c["script"],
					int(c["block"]), str(_fixture_events(c)), str(events)])
	t.eq(bad_frames, 0, name + ": camera, channel mask and flags agree on all %d frames" % total)
	t.eq(bad_len, 0, name + ": every run ends on the engine's frame")
	t.eq(bad_events, 0, name + ": pause_off / tooltip / view0 / cancelled land on the engine's frames")


# The fixture's cpscr010 block 0 is level 1's flyby.
func _level1_case(t) -> Dictionary:
	var doc: Dictionary = t._oracle("flyby_run")
	for c in doc.get("cases", []):
		if c["script"] == "cpscr010" and int(c["block"]) == 0:
			return c
	return {}


# Level 1 as Main drives it: avg 16, fps 24 -> scale 23; 618 frames; keys back
# at frame 567.
func _level1(t) -> void:
	var c := _level1_case(t)
	if c.is_empty():
		return
	c = c.duplicate()
	c["avg"] = 16
	var fb := _stage(c)
	var frames := 0
	var handback := -1
	var stop_frame := -1
	var locked_until := -1
	while fb.is_running() and frames < 3000:
		fb.frame(24)
		for e in fb.take_effects():
			if e[0] == "pause_off" and handback < 0:
				handback = frames
		if fb.input_locked():
			locked_until = frames
		frames += 1
	stop_frame = frames
	t.eq(fb.scale, 23, "level 1: the six calibration frames settle scale 23")
	t.eq(stop_frame, 618, "level 1: the flyby runs 618 frames (about 25.3 s at the 24.4 fps cap)")
	t.eq(handback, 567, "level 1: the keys come back at frame 567, before the end")
	t.eq(locked_until, 566, "level 1: input is locked until then and not after")
	t.eq(Flyby.avg_fps, 23, "the calibration average is static state and ends at 23")
	t.eq(fb.cam_z, 0, "the end leaves the zoom at the default view")


func _space(t) -> void:
	var c := _level1_case(t)
	if c.is_empty():
		return
	c = c.duplicate()
	c["avg"] = 16
	var fb := _stage(c)
	for i in range(100):
		fb.frame(24)
	fb.take_effects()
	var before_mask := fb.mask
	t.check(before_mask != 0, "SPACE mid-flyby: channels are live")
	fb.interrupt()
	var eff := fb.take_effects()
	t.eq(eff.size(), 1, "SPACE posts exactly one effect")
	t.eq(String(eff[0][0]) if eff.size() > 0 else "", "cancelled", "...'Flyby Cancelled'")
	t.eq(fb.mask, 2 | 4 | 8, "...and drops every channel but position, bearing and zoom")
	fb.interrupt()
	t.eq(fb.take_effects().size(), 0, "a second SPACE does nothing")
	var n := 0
	while fb.is_running() and n < 400:
		fb.frame(24)
		n += 1
	# Flight over D = 2 * scale = 46 frames (+1 for the step's t = 0..D), to the
	# END_TARGET (20, 216): cell (10, 108), bearing 1438.
	t.check(n >= 46 and n <= 60, "the cancel flight lasts about 46 frames (%d)" % n)
	# (the integer steps stop a few 2048ths short of the target, as the engine's do)
	t.check(absi(fb.cam_b - 1438) <= 10, "...arriving at the end target's bearing (%d vs 1438)" % fb.cam_b)
	var w := ((fb.cam_x >> 8) & 0xfe) | (((fb.cam_y >> 8) & 0xfe) << 8)
	t.check(Flyby.map_dist2(w, (20 | (216 << 8))) < Flyby.HANDBACK_D2,
		"...within the hand-back radius of the end target (cell 10,108)")
	# SPACE with the interrupt OFF does nothing.
	var c2 := c.duplicate()
	c2["ops"] = [["ALLOW_INTERRUPT", [0]]] + (c["ops"] as Array).slice(1)
	var fb2 := _stage(c2)
	for i in range(20):
		fb2.frame(24)
	fb2.take_effects()
	fb2.interrupt()
	t.eq(fb2.take_effects().size(), 0, "FLYBY_ALLOW_INTERRUPT OFF: SPACE is ignored")
	# SPACE after the last event started (the end phase) does nothing.
	var fb3 := _stage(c)
	for i in range(560):
		fb3.frame(24)
	fb3.take_effects()
	fb3.interrupt()
	t.eq(fb3.take_effects().size(), 0, "SPACE in the end phase does nothing")


func _input_rules(t) -> void:
	var fb := Flyby.new()
	t.check(not fb.input_locked() and not fb.camera_keys_refused(), "idle: nothing refused")
	fb.create()
	fb.add(Flyby.T_POS, 10 | (10 << 8), 0, 20)
	fb.start()
	t.check(fb.input_locked() and fb.camera_keys_refused(), "START: keys locked at once")
	t.check(fb.take_effects().any(func(e): return e[0] == "pause_on"), "START raises pause reason 0x40")
	fb.stop_if_running()
	t.check(not fb.input_locked() and not fb.camera_keys_refused(), "a camera jump stops it silently")
	var eff := fb.take_effects()
	t.check(eff.any(func(e): return e[0] == "pause_off"), "...clearing the pause reason")
	fb.stop_if_running()
	t.eq(fb.take_effects().size(), 0, "...and only once")
	# Setters refuse while it runs and at 32 events.
	var f2 := Flyby.new()
	for i in range(40):
		f2.add(Flyby.T_ANGLE, i, i, 5)
	t.eq(f2.events.size(), 32, "the event list stops at 32")
	f2.start()
	t.check(not f2.add(Flyby.T_ANGLE, 1, 1, 5), "...and takes no event while running")


func _setters(t) -> void:
	var fb := Flyby.new()
	fb.add(Flyby.T_POS, 1, 10, 5)
	fb.add(Flyby.T_POS, 2, 5, 5)
	fb.add(Flyby.T_POS, 3, 10, 5)
	fb.add(Flyby.T_POS, 4, 7, 5)
	var order: Array = []
	for e in fb.events:
		order.append(int(e["value"]))
	t.eq(order, [2, 4, 1, 3], "events sort by start; equal starts keep script order")
	fb.create()
	t.eq(fb.flags, Flyby.F_INTERRUPT, "CREATE_NEW leaves the interrupt allowed")
	t.eq(Flyby.new().flags, 0, "the level-load record has flags 0: no interrupt until ALLOW ON")
	fb.script_command(1211, [-100, 0, 10])
	t.eq(int(fb.events[0]["value"]), 256, "ZOOM -100 % -> +256 ((z << 8) / -100)")
	fb.script_command(1211, [80, 0, 10])
	t.eq(Flyby.s16(int(fb.events[1]["value"])), -204, "ZOOM 80 % -> -204, truncating toward zero")
	fb.script_command(1213, [1, 2, 0, 0, 5])
	fb.script_command(1213, [1, 2, 1, 0, 5])
	t.eq([int(fb.events[2]["sub"]), int(fb.events[3]["sub"])], [1, 2], "TOOLTIP kind 0 -> 1, 1 -> 2")


# Reachability: a decoded module nobody calls is not shipped.
func _wiring(t) -> void:
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("Flyby.new()") and main_src.contains("_flyby.frame(") \
		and main_src.contains("_flyby.script_command("), "Main owns a Flyby, steps it and feeds it script commands")
	t.check(main_src.contains("FLYBY_FRAME_S"), "Main steps it on its own flyby clock")
	t.check(main_src.contains("stop_if_running()"), "a camera jump stops it")
	var ai_src := FileAccess.get_file_as_string("res://sim/GameAISim.gd")
	t.check(ai_src.contains("1205") and ai_src.contains("flyby_command"),
		"the FLYBY_* tokens are routed out of the AI sim")
