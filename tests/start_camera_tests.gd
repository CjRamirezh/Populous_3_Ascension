extends RefCounted
#
# The level-start camera sequence (render/StartCamera.gd,
# docs/engine/decodes/start_camera.md) held to D3DPopTB.exe: the spin set-up
# FUN_0041d2e0 (start_cam_spin.json) and the frame timeline — FUN_0041bae0's
# events, the zoom-in ease and the bearing ease (start_cam_timeline.json).
# run_tests.gd's test_start_camera hands itself in as `t`.

const SC = preload("res://render/StartCamera.gd")
const Messages = preload("res://sim/Messages.gd")


func run(t) -> void:
	print("\n[level-start camera: 0x41ba00 / 0x41bae0 / 0x41d2e0 against the exe]")
	_spin(t)
	_timeline(t)
	_machine(t)
	_caption(t)
	_no_shaman(t)


func _spin(t) -> void:
	var doc: Dictionary = t._oracle("start_cam_spin")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var fps := int(c[0])
		var n := SC.ease_frames(fps)
		var s: Dictionary = SC.spin_setup(int(c[1]), int(c[2]), int(c[3]), int(c[4]), n)
		var ours := [int(s["sx"]), int(s["sy"]), int(s["count"]), int(s["zoom_frames"]), n]
		var eng := [int(c[5]), int(c[6]), int(c[7]), int(c[8]), int(c[9])]
		if ours != eng:
			bad.append([c.slice(0, 5), eng, ours])
	t._oracle_verdict("start_cam_spin", doc, bad)


func _timeline(t) -> void:
	var doc: Dictionary = t._oracle("start_cam_timeline")
	if doc.is_empty():
		return
	var bad: Array = []
	for c in doc["cases"]:
		var fps := int(c[0])
		var n := SC.ease_frames(fps)
		# (a) the machine, from phase 0, against 0x41bae0's events: lock + unpause
		# + spin on frame 4, unlock on frame 20.
		var m = SC.new()
		m.start(Vector2i(int(c[1]) - SC.SPIN_SHIFT, int(c[2])),
			Vector2i(int(c[3]), int(c[4])), 0, 1, n)
		var spin_frame := -1
		var unlock_frame := -1
		var spin_vals: Array = []
		for f in range(1, 25):
			m.step(n)
			if spin_frame < 0 and m.phase == 2:
				spin_frame = f
				spin_vals = [f, m.spin_step.x, m.spin_step.y, m.spin_n, m.zoom_frames]
			if unlock_frame < 0 and spin_frame >= 0 and not m.locked:
				unlock_frame = f
		var ev: Array = c[5]
		var e_lock := -1
		var e_unlock := -1
		for e in ev:
			if String(e[1]) == "lock" and e_lock < 0:
				e_lock = int(e[0])
			if String(e[1]) == "unlock":
				e_unlock = int(e[0])
		var sp: Array = c[6]
		var eng_spin := [int(sp[0]), int(sp[1]), int(sp[2]), int(sp[3]), int(sp[4])]
		if [e_lock, e_unlock, eng_spin] != [spin_frame, unlock_frame, spin_vals]:
			bad.append([["events", fps], [e_lock, e_unlock, eng_spin],
				[spin_frame, unlock_frame, spin_vals]])
		# (b) the zoom-in values.
		var zs: Array = SC.zoom_in_values(int(c[8]), int(c[9]))
		var ez: Array = []
		for z in c[10]:
			ez.append(int(z))
		if zs != ez:
			bad.append([["zoom", c[8], c[9]], ez, zs])
		# (c) the bearing ease, state 14 + 0x417b70.
		var cur := int(c[11])
		var saved := int(c[12])
		var ease: Array = c[13]
		var st := SC.bearing_step(cur, saved, n)
		var bs: Array = SC.bearing_ease_values(cur, saved, n)
		var eb: Array = []
		for b in c[14]:
			eb.append(int(b))
		if int(ease[0]) != n or int(ease[1]) != n or int(ease[2]) != st \
				or int(ease[4]) != 15 or bs != eb:
			bad.append([["bearing", fps, cur, saved], [ease, eb], [n, st, bs]])
	t._oracle_verdict("start_cam_timeline", doc, bad)


# The whole machine at the default 40 fps (n = 30): the frame table the doc
# quotes, and the focus landing within the step's truncation of the target.
func _machine(t) -> void:
	var n := SC.ease_frames(40)
	t.check(n == 30, "start camera: n = 30 at 40 fps")
	var focus := Vector2i(69 * 512, 52 * 512 + 256)
	var rows: Array = SC.timeline(focus, focus, 0x100, n)
	var first_3d := -1
	var unlock := -1
	for r in rows:
		if first_3d < 0 and not bool(r[1]):
			first_3d = int(r[0])
		if unlock < 0 and not bool(r[7]):
			unlock = int(r[0])
	# Spin set up on frame 4 and stepped in that frame's draw (frames 4..33),
	# zoom-in from the 15th spin frame (frame 18) over 15+1 frames, so the last
	# overview frame is 33 (z = 0x100) and frame 34 is the first 3D one.
	t.check(first_3d == 34, "start camera: first 3D frame at 40 fps is 34 (got %d)" % first_3d)
	t.check(unlock == 20, "start camera: input unlocked on frame 20 (got %d)" % unlock)
	var last: Array = rows[rows.size() - 1]
	t.check(int(last[5]) == 0x100, "start camera: the bearing ends at the start bearing 0x100")
	t.check(float(last[6]) == 1.0, "start camera: the view ease completes")
	var dx := absi(((int(last[3]) - focus.x + 0x8000) & 0xffff) - 0x8000)
	t.check(dx <= n, "start camera: the spin lands within n units of the target (off %d)" % dx)
	t.check(int(rows[0][2]) == 0 and bool(rows[0][1]), "start camera: frame 1 is the overview at zoom 0")
	t.check(int(rows[0][3]) == (focus.x + SC.SPIN_SHIFT) & 0xffff,
		"start camera: the overview opens 16 cells east of the start focus")


# The lock is reason 0x08 of the shared pause word: "Flyby mode" is captioned
# on drawn frames 1..19 and gone on 20, and a message box does not pause it.
func _caption(t) -> void:
	t.eq(Messages.PAUSE_START_CAM, 0x08, "start camera: reason is bit 0x08")
	t.check((Messages.PAUSE_START_CAM & Messages.CAPTION_MASK) != 0,
		"...inside the caption mask 0xce")
	var mn = load("res://Main.gd").new()
	mn.messages = Messages.new()
	var focus := Vector2i(69 * 512, 52 * 512 + 256)
	var n := SC.ease_frames(40)
	var m = SC.new()
	m.start(focus, focus, 0x100, 0, n)
	mn._set_start_cam_lock(m.locked)
	t.check(mn.messages.caption_on(), "start camera: caption is on once armed, before frame 1")
	var ok := true
	var unlock_at := -1
	for f in range(1, 24):
		m.step(n)
		mn._set_start_cam_lock(m.locked)
		if f == 10:
			mn.messages.pause_reasons |= Messages.PAUSE_BOX   # a box opens mid-count
		var want: bool = f < 20
		if mn.messages.caption_on() != want:
			ok = false
		if unlock_at < 0 and not m.locked:
			unlock_at = f
	t.check(ok, "start camera: caption on for frames 1..19, off from 20")
	t.eq(unlock_at, 20, "start camera: the lock lifts on frame 20 with a box up (count unpaused)")
	t.check(not bool(mn._start_cam_locked), "...and Main's input lock follows")
	mn._set_start_cam_lock(true)
	mn._set_start_cam_lock(false)    # cancel
	t.check((mn.messages.pause_reasons & Messages.PAUSE_START_CAM) == 0, "cancel clears the bit")
	mn.free()


# A level with no shaman (2025): the focus is engine (0,0) = file cell (0,0)
# through recenter_shift, with no half cell, and the arming target is the same
# cell in position units. A shaman keeps the cell + half-cell rule.
func _no_shaman(t) -> void:
	var Main = load("res://Main.gd")
	var shift := Vector2i(-20, 17)      # any recentre; wraps like the world
	var f: Vector2 = Main.start_view_focus(Vector2i(-1, -1), shift)
	t.check(f == Vector2(108.0, 17.0), "start camera: no shaman -> file (0,0) in the game frame (got %s)" % str(f))
	t.check(Main._cells_to_wu(f) == Vector2i(108 * 512, 17 * 512), "start camera: no-shaman arming target")
	t.check(Main.start_view_focus(Vector2i(70, 52), shift) == Vector2(70.0, 52.5),
		"start camera: a shaman keeps cell + half a cell in y")
