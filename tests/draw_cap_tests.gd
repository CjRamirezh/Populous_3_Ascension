extends RefCounted
#
# The drawn-frame cap as a LOOK key (Settings.draw_cap: Faithful 40, Ascension
# 60) and Ascension's smooth flyby camera (Settings.flyby_smooth). Bodies here;
# run_tests.gd's test_draw_cap hands itself in as `t`.

const DrawClock = preload("res://sim/DrawClock.gd")
const TurnClock = preload("res://sim/TurnClock.gd")
const Flyby = preload("res://sim/Flyby.gd")
const Settings = preload("res://Settings.gd")
const LookRows = preload("res://ui/LookRows.gd")


func run(t) -> void:
	print("\n[draw cap 60 / smooth flyby]")
	_settings(t)
	_clock(t)
	_turns_unchanged(t)
	_interp_math(t)
	_flyby_through_main(t)
	DrawClock.reset()


func _settings(t) -> void:
	var s = Settings.new()
	t.eq(s.draw_cap, 60, "Ascension default cap is 60")
	t.eq(Settings.LOOK_FAITHFUL["draw_cap"], 40, "LOOK_FAITHFUL restores the original's 40")
	t.eq(Settings.LOOK_FAITHFUL["flyby_smooth"], false, "Faithful steps the flyby bare")
	s.set_look("faithful")
	t.eq(s.draw_cap, 40, "the Faithful look sets 40")
	s.set_look("ascension")
	t.eq(s.draw_cap, 60, "...and flipping back restores 60")
	var keys := []
	for r in LookRows.ROWS:
		keys.append(r["key"])
		if r["key"] == "draw_cap":
			t.check(40 in r["choices"] and 60 in r["choices"], "the row offers 40 and 60")
	t.check("draw_cap" in keys and "flyby_smooth" in keys, "both keys have a LookRows line")
	t.eq(DrawClock.MAX_CAP, 60, "the engine's clamp is 12..60")


func _steps(seconds: float, dt: float) -> int:
	var n := 0
	var acc := 0.0
	while acc < seconds - 1e-9:
		n += DrawClock.advance(dt)
		acc += dt
	return n


func _clock(t) -> void:
	for cap in [40, 60]:
		DrawClock.reset()
		DrawClock.set_limit(cap)
		t.eq(DrawClock.cap_hz(), cap, "cap %d is live at once" % cap)
		var expect := 1000.0 / float(1000 / cap) * 10.0     # integer-ms period
		var got := _steps(10.0, 1.0 / 240.0)
		t.check(absf(float(got) - expect) <= 3.0,
			"DrawClock steps at the cap: %d in 10 s at 240 Hz (want ~%d)" % [got, int(expect)])
	# the throttle still wins at 60
	DrawClock.reset()
	DrawClock.set_limit(60)
	DrawClock.set_throttle(DrawClock.FLYBY)
	t.eq(DrawClock.cap_hz(), 24, "flyby throttle overrides a 60 cap")
	DrawClock.set_throttle(DrawClock.PARTICLES)
	t.eq(DrawClock.cap_hz(), 20, "particles override")
	DrawClock.set_throttle(DrawClock.DEMO)
	t.eq(DrawClock.cap_hz(), 14, "tutorial overrides")
	DrawClock.clear_throttle(0xf)
	t.eq(DrawClock.cap_hz(), 60, "...and the cap returns")
	t.eq(DrawClock.fps(), 60, "fps() follows a live change of the cap")


func _turns_unchanged(t) -> void:
	var counts := []
	for cap in [40, 60]:
		DrawClock.reset()
		DrawClock.set_limit(cap)
		var tc := TurnClock.new()
		tc.start_level()
		var turns := 0
		for i in range(60 * 30):                     # 30 s of 60 Hz frames
			var dt := float(((i + 1) * 1000) / 60 - (i * 1000) / 60) / 1000.0
			turns += tc.frame(dt)
			DrawClock.advance(dt)
		counts.append(turns)
	t.eq(counts[0], counts[1], "game turns in 30 s are identical at caps 40 and 60 (%s)" % str(counts))
	var src := FileAccess.get_file_as_string("res://sim/TurnClock.gd")
	t.check(not src.contains("DrawClock"), "the turn clock never reads the draw cap")


func _interp_math(t) -> void:
	t.check(absf(Flyby.interp_cell(10.0, 12.0, 0.5) - 11.0) < 1e-9, "midpoint of a cell move")
	t.check(absf(Flyby.interp_cell(127.0, 1.0, 0.5) - 128.0) < 1e-9, "interpolation crosses the torus seam the short way")
	t.check(absf(Flyby.interp_bearing(6.0, 0.2, 0.5) - (6.0 + (0.2 + TAU - 6.0) * 0.5)) < 1e-9, "bearing takes the short way")
	t.check(absf(Flyby.interp_bearing(0.1, TAU - 0.1, 0.5)) < 1e-9, "bearing short way across 0")
	t.eq(Flyby.interp_cell(3.0, 9.0, 0.0), 3.0, "t=0 is the previous step")
	t.eq(Flyby.interp_cell(3.0, 9.0, 1.0), 9.0, "t=1 is the latest step")


# A level's SECOND flyby must start from the live camera (QUEUE 2r: level 5's
# statue flyby). The smooth camera keeps the last step pair in Main._fi; left
# over from the first flyby, the first drawn frame of the second one (before
# its first step) interpolated toward the first flyby's last camera and the
# step's restore wrote that into the record, zoom included.
func _second_flyby_starts_here(t, ft, c: Dictionary) -> void:
	for smooth in [false, true]:
		Flyby.avg_fps = 16
		var m = load("res://Main.gd").new()
		m.flat_world = true
		m.settings = Settings.new()
		m.settings.flyby_smooth = smooth
		m._flyby = ft._stage(c)
		var guard := 0
		while m._flyby.is_running() and guard < 200000:
			m._flyby_advance(1.0 / 144.0)
			guard += 1
		# The player is now somewhere else, at the default zoom.
		var here := Vector2(10.5, 20.5)
		m.focus_cell = here
		m.cam_bearing = 0.0
		var fb := Flyby.new()
		fb.create()
		for op in c["ops"]:
			var a: Array = []
			for v in op[1]:
				a.append(int(v))
			fb.script_command(int(ft.OP_TOKEN[op[0]]), a)
		m._flyby = fb
		m._flyby_seed_start()
		fb.start()
		fb.take_effects()
		var held := true
		guard = 0
		while m._flyby_frames < 6 and guard < 10000:   # the 6 calibration frames
			m._flyby_advance(1.0 / 144.0)
			guard += 1
			if m.focus_cell.distance_to(here) > 1e-4:
				held = false
		t.check(held, "second flyby (smooth=%s): the camera stays put through calibration" % smooth)
		t.eq(int(fb.cam_z), 0, "second flyby (smooth=%s): starts at the player's zoom, 0" % smooth)
		t.eq(Vector2i(fb.cam_x, fb.cam_y), Vector2i(int(here.x * 512.0), int(here.y * 512.0)),
			"second flyby (smooth=%s): record seeded from the live camera" % smooth)
		m.free()


# Level 1's flyby through Main._flyby_advance, 144 Hz wall frames, with and
# without smoothing: same step count, same wall duration, and the drawn camera
# lies between consecutive step positions.
func _flyby_through_main(t) -> void:
	var ft = preload("res://tests/flyby_tests.gd").new()
	var c: Dictionary = ft._level1_case(t)
	if c.is_empty():
		return
	c = c.duplicate()
	c["avg"] = 16
	var res := {}
	var between_ok := true
	var seen_mid := 0
	for smooth in [false, true]:
		Flyby.avg_fps = 16
		var m = load("res://Main.gd").new()
		m.flat_world = true
		m.settings = Settings.new()
		m.settings.flyby_smooth = smooth
		m._flyby = ft._stage(c)
		var wall := 0.0
		var dt := 1.0 / 144.0
		var guard := 0
		while m._flyby.is_running() and guard < 200000:
			m._flyby_advance(dt)
			wall += dt
			guard += 1
			if smooth and not m._fi.is_empty() and m._flyby.is_running():
				var p0: Vector2 = m._fi["p0"]
				var p1: Vector2 = m._fi["p1"]
				var f: Vector2 = m.focus_cell
				for ax in [0, 1]:
					var a: float = p0[ax]
					var b: float = p1[ax]
					var d: float = wrapf(b - a, -64.0, 64.0)
					var off: float = wrapf(f[ax] - a, -64.0, 64.0)
					if off < -1e-6 or off > d + 1e-6 if d >= 0.0 else (off > 1e-6 or off < d - 1e-6):
						between_ok = false
				if f != p1 and f != p0:
					seen_mid += 1
		res[smooth] = [m._flyby_frames, wall]
		m.free()
	_second_flyby_starts_here(t, ft, c)
	t.eq(res[true][0], res[false][0], "smooth flyby: same step count (%d)" % res[false][0])
	t.check(absf(res[true][1] - res[false][1]) < 1e-6, "...and same wall duration (%.2f s)" % res[false][1])
	t.check(between_ok, "the drawn camera lies between consecutive step positions")
	t.check(seen_mid > 100, "...and really is between steps on many frames (%d)" % seen_mid)
