extends RefCounted
#
# The 2026-10-21d D2 queue of docs/decode-debt.md. Bodies here; run_tests.gd's
# test_d2c_queue hands itself in as `t`.

const CameraFlight = preload("res://sim/CameraFlight.gd")


func run(t) -> void:
	print("\n[D2 queue 2026-10-21d]")
	_camera_flight(t)
	_waypoint0(t)
	_health_bar(t)
	_sparkle_trail(t)
	_overview_pan(t)
	_popup_blink(t)
	_swirl_anchor(t)
	_count_digit(t)
	_pray_skip(t)


# --- 1. the eased camera flight (camera_flight.md) -------------------------------
func _camera_flight(t) -> void:
	var doc: Dictionary = t._oracle("camera_flight")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var cam := [int(k[0]), int(k[1]), int(k[2])]
		var st := CameraFlight.plan(cam[0], cam[1], cam[2], int(k[3]), int(k[4]), int(k[5]))
		var want_plan: Array = k[6]
		var mine_plan := [st["acc"], st["dec"], st["aacc"], st["adec"], st["S"], st["B"]]
		var ok := true
		for i in 6:
			if int(mine_plan[i]) != int(want_plan[i]):
				ok = false
		var frames: Array = k[7]
		var n := 0
		while bool(st["active"]) and n < 400:
			CameraFlight.step(st, cam)
			if n >= frames.size() or [cam[0], cam[1], cam[2]] != [int(frames[n][0]), int(frames[n][1]), int(frames[n][2])]:
				ok = false
				break
			n += 1
		if ok and n != frames.size():
			ok = false
		if not ok:
			bad.append([k.slice(0, 6), want_plan, mine_plan])
	t._oracle_verdict("camera_flight", doc, bad)


# --- 2. waypoint 0 (vehicles.md 3.3, d1_waypoint0.json) ---------------------------
# The fixture stubs the step test, so the rule is held on the REAL planner by
# staging each of its three first-step cases: a free step never records the
# start; a refused step (0x4212c0) and a land/sea transition (0x4216c9) both do,
# as route[0] with the start's own flag.
class WpWorld:
	const PopWorld = preload("res://sim/World.gd")
	func terrain_class_flags(cx: int, _cy: int) -> int:
		if cx <= 25:
			return PopWorld.CLASS_SOLID
		if cx == 26:
			return PopWorld.CLASS_WATER | 0x04
		return PopWorld.CLASS_WATER


class WpBoats:
	func boat_count() -> int:
		return 1
	func any_boat_at(_c: Vector2i) -> int:
		return 0
	func boat_for(_w, c: Vector2i) -> int:
		return 7 if c.x == 26 else 0
	func may_berth(_v: int, _c: Vector2i) -> bool:
		return true
	func may_enter(_c: Vector2i, _v: int) -> bool:
		return true


func _waypoint0(t) -> void:
	var doc: Dictionary = t._oracle("d1_waypoint0")
	if not doc.is_empty():
		var modes := {"free": 0, "block": 0, "trans": 0}
		for k in doc["cases"]:
			var is_start: bool = k[4] != null and k[4] == k[1]
			modes[k[0]] += 1 if is_start else 0
		t.eq(modes, {"free": 0, "block": 200, "trans": 200},
			"d1_waypoint0: the engine's waypoint 0 is the start exactly when the first step is refused or crosses the shore")
	var RoutePlanner = preload("res://sim/RoutePlanner.gd")
	# (a) foot, free first step: the route is just the goal.
	var rp = RoutePlanner.new()
	rp.passable = func(_x: int, _y: int, _l: int) -> bool: return true
	t.eq(rp.find(Vector2i(50, 50), Vector2i(60, 50)), RoutePlanner.R_REACHED, "free: reaches")
	t.eq(rp.route[0], Vector2i(60, 50), "free first step: route[0] is the goal, never the start")
	# (b) foot, first step refused: the start is waypoint 0 (flag 0).
	var rb = RoutePlanner.new()
	rb.pull_enabled = false          # the fixture pins the TRACER's output; the string-pull may drop a duplicate start later
	rb.passable = func(x: int, y: int, _l: int) -> bool: return not (x == 51 and y == 50)
	t.eq(rb.find(Vector2i(50, 50), Vector2i(60, 50)), RoutePlanner.R_REACHED, "blocked: reaches round the post")
	t.eq(rb.route[0], Vector2i(50, 50), "refused first step: route[0] IS the start")
	t.eq(int(rb.route_flag[0]), 0, "...with the start's own flag")
	# (c) the first step boards a boat: start (flag 0), then the stepped point (flag 1).
	var rt = RoutePlanner.new()
	rt.pull_enabled = false
	rt.world = WpWorld.new()
	rt.vehicles = WpBoats.new()
	rt.passable = func(x: int, _y: int, _l: int) -> bool: return (x >> 1) <= 25
	var r: int = rt.find(Vector2i(51, 50), Vector2i(60, 50), true, true)
	t.eq(r, RoutePlanner.R_REACHED, "transition: reaches by boat")
	t.eq(rt.route[0], Vector2i(51, 50), "a first step across the shore: route[0] IS the start")
	t.eq(int(rt.route_flag[0]), 0, "...flag 0 (on foot)")
	t.eq(int(rt.route_flag[1]), 1, "...then the stepped point, afloat")


# --- 3. the shaman health bar (panel-layout.md "Shaman area", FUN_00404310) ---------
func _health_bar(t) -> void:
	var SP = load("res://ui/SidePanel.gd")
	t.eq(SP.health_fill_px(18, 500, 1000), 9, "half health: half the bar")
	t.eq(SP.health_fill_px(18, 999, 1000), 17, "imul/idiv truncates: 999/1000 of 18 px is 17, the bar rounds DOWN")
	t.eq(SP.health_fill_px(18, 1000, 1000), 18, "full health: the whole bar")
	t.eq(SP.health_fill_px(18, 1500, 1000), 18, "health above max: the whole interior white")
	t.eq(SP.health_fill_px(18, 0, 1000), 0, "zero health: black")
	t.eq(SP.health_fill_px(18, 500, 0), 0, "max 0: all black")
	t.eq(SP.health_fill_px(18, 500, 1000, false), 0, "no shaman: all black")
	var panel: Control = load("res://ui/SidePanel.tscn").instantiate()
	t.root.add_child(panel)
	panel._rebuild()
	var zoom: float = maxf(panel.ui_zoom, 0.01)
	var inner_px := int(round(panel._hp_rect.size.y * zoom))
	panel.set_shaman_health(250, 1000)
	t.eq(int(round(panel._hp_fill.size.y * zoom)), (inner_px * 250) / 1000, "the live fill is health/max of the interior, in screen pixels")
	t.check(absf(panel._hp_fill.position.y + panel._hp_fill.size.y - (panel._hp_rect.position.y + panel._hp_rect.size.y)) < 0.01,
		"...growing from the BOTTOM")
	panel.set_shaman_health(0, 0)
	t.check(not panel._hp_fill.visible, "no shaman: nothing white")
	t.eq(panel._hp_bg.color, Color(0, 0, 0), "the background is black")
	panel.queue_free()
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("panel.set_shaman_health(int(sh.get(\"health\", 0)), int(sh.get(\"max_health\", 0)))")
		and src.contains("\t_push_shaman_health()\n"), "Main feeds the local shaman's health to the bar every turn")


# --- 4. the reincarnation sparkle trail (reincarnation-site.md "trail cadence") -------
func _sparkle_trail(t) -> void:
	var m = load("res://Main.gd").new()
	m._sparkle_frame = 17
	var e := {"base": 1294, "frames": 6, "f0": 10}
	t.eq(m._trail_frame_id(e), 1294 + 7 % 6, "a trail copy loops its six frames from its own creation on the draw clock")
	m._sparkle_frame = 10
	t.eq(m._trail_frame_id(e), 1294, "frame 0 on the frame it was created")
	m._sparkle_frame = 16
	t.eq(m._trail_frame_id(e), 1294, "...and wraps every 6 drawn frames")
	m.free()
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var age := src.substr(src.find("for e in aging:"), 900)
	t.check(age.contains("if bool(e.get(\"trail\", false)):") and age.contains("s.modulate = Color(1, 1, 1, 1)\n\t\telse:"),
		"the ageing pass draws a trail copy at full strength: no per-copy fade")
	t.check(src.contains("SPARKLE_TRAIL_TURNS, EffectSprites.SMALL_SPARKLE_BASE,\n\t\t\t\t\t\tEffectSprites.SMALL_SPARKLE_FRAMES, true)"),
		"the ring's trail drops are flagged as trail copies")
	t.eq(int(load("res://Main.gd").SPARKLE_TRAIL_TURNS), 6, "life 6 (the create's own lifetime)")


# --- 5. the overview key pan (globe-renderer.md 10 item 1, FUN_004ab6e0) ----------
func _overview_pan(t) -> void:
	var PO = load("res://render/PlanetOverview.gd")
	# 0x1e00 / fps units a frame, 512 units a cell: 15 cells a second.
	t.check(absf(PO.key_pan_step(1.0 / 60.0) - 15.0 / 60.0) < 1e-9, "60 fps: 15 cells/s (0x1e00/fps units a frame)")
	t.check(absf(PO.key_pan_step(1.0 / 40.0) * 40.0 - 15.0) < 1e-9, "40 fps: still 15 cells/s")
	t.check(absf(PO.key_pan_step(1.0 / 40.0, true) / PO.key_pan_step(1.0 / 40.0) - 4.0) < 1e-9, "the fast key is x4 (shl ax, 2)")
	t.eq(PO.key_pan_step(1.0 / 19.0), 0.75, "under 20 fps a FIXED 0x180 units (0.75 cell) a frame")
	t.eq(PO.key_pan_step(1.0 / 10.0, true), 3.0, "...0x600 with the fast key")
	t.eq(PO.PAN_CELLS_PER_S, 15.0, "no longer our 30")
	t.check(FileAccess.get_file_as_string("res://Main.gd").contains("overview.key_pan(pan, delta, Input.is_key_pressed(KEY_SHIFT))"),
		"Main hands the fast modifier to the overview's key pan")


# --- 6. the building-info popup's blink rates (building-info-popup.md 7.3.11) -------
func _popup_blink(t) -> void:
	var P = load("res://ui/BuildingInfoPopup.gd")
	# [0x87ff1f]: (turn / 2) & 1 - 2 on, 2 off.
	var seq := []
	for turn in range(16):
		seq.append(1 if P.busy_alt(turn) else 0)
	t.eq(seq, [0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1], "[0x87ff1f]: 2 turns off, 2 on")
	# [0x87ff21]: (turn / 4) & 1 gates a STARVED row - 4 on, 4 off.
	var hid := []
	for turn in range(16):
		hid.append(1 if P.starved_hidden(true, turn) else 0)
	t.eq(hid, [1, 1, 1, 1, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0, 0, 0], "[0x87ff21]: a starved row is hidden 4 turns, shown 4")
	t.check(not P.starved_hidden(false, 0), "a thing that is not starved never blinks")
	t.eq(P.dismantle_glyph(true, false, 0), P.DISMANTLE_GLYPH_BUSY, "busy toggle: sprite 46 on the off phase")
	t.eq(P.dismantle_glyph(true, false, 2), P.DISMANTLE_GLYPH_BUSY_ALT, "...47 on the on phase")
	t.eq(P.dismantle_glyph(false, false, 2), P.DISMANTLE_GLYPH, "an idle toggle does not blink")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("\"starved\": bool(b.get(\"no_wood\", false)),") and src.contains("\"turn\": _level_end_turns,"),
		"Main feeds the popup the starved flag and the turn counter")


# --- 7. the discovery swirl's anchor (discovery_swirl.md section 7) -------------------
func _swirl_anchor(t) -> void:
	var m = load("res://Main.gd").new()
	var s := Sprite3D.new()
	var img := Image.create(40, 100, false, Image.FORMAT_RGBA8)
	s.texture = ImageTexture.create_from_image(img)
	s.position = Vector3(3.0, 5.0, -2.0)
	# The node stands ON the foot (WP16-01: the frame hangs off it through
	# Sprite3D.offset, bottom-centre in screen space — render/SpriteAnchor.gd).
	var foot: Vector3 = m._disc_glyph_foot(s)
	t.check((s.position - foot).length() < 1e-6,
		"the swirl's source is the glyph's FOOT, which is the billboard node's own point")
	s.offset = load("res://render/SpriteAnchor.gd").sprite3d_offset(-1, 40, 100)
	t.check(absf(s.get_item_rect().position.y) < 1e-4,
		"...and the glyph's bottom row sits on it (bottom-centre)")
	t.check(FileAccess.get_file_as_string("res://Main.gd").contains("spot = _disc_glyph_foot(gg as Sprite3D)"),
		"the glyph flight and its burst start from that point")
	s.free()
	m.free()


# --- 8. the cursor count digit (spell-cursors.md, pointer_actions.md 4.2) --------------
func _count_digit(t) -> void:
	var AC = load("res://ui/ActionCursor.gd")
	t.eq([AC.DIGIT_DX, AC.DIGIT_DY, AC.DIGIT_PAD], [15, -2, 12], "the digit at (mx + 15, my - 2), the glyph shifted by textwidth + 12")
	for lang in range(0, 16):
		t.eq(AC.wide_language(lang), lang >= 9 and lang <= 11, "FUN_00493210: language %d is wide iff 9..11" % lang)
	t.eq(AC.digit_tint(10), Color8(255, 37, 0), "wide path: the named red")
	t.eq(AC.digit_tint(0), Color.WHITE,
		"western path: the plain font drivers 0x527a00/0x516c80 drop the colour argument, so the font's own colours")
	# The font is table slot [0x87cbd4] = f00t1 (0x525347); the shift is
	# measured in the font current BEFORE that (0x525193), INFERRED font 4.
	t.eq([AC.DIGIT_FONT, AC.DIGIT_WIDTH_FONT], [1, 4], "digit drawn in f00t1, glyph shift measured in font 4")
	var Chrome = load("res://ui/PanelChrome.gd")
	var f1: Dictionary = Chrome.bitmap_font(1)
	t.check(not f1.is_empty(), "font 1 (f00t1) loads")
	if f1.is_empty():
		return
	# f00t1's "1" is the capture's digit: a black rim around a cream-to-gold
	# stroke (populous_menu_screenshots/v102_popTB/level1_tree_tooltip.png).
	var r: Array = f1["rects"][ord("1") - 32]
	var img: Image = (f1["texture"] as Texture2D).get_image()
	var top := img.get_pixel(int(r[0]) + 2, int(r[1]) + 9)
	var bot := img.get_pixel(int(r[0]) + 2, int(r[1]) + 19)
	var rim := img.get_pixel(int(r[0]) + 1, int(r[1]) + 12)
	t.check(top.r > 0.85 and top.b > 0.75, "f00t1 '1' is cream at the top (%s)" % top)
	t.check(bot.r > 0.8 and bot.b < 0.4, "...gold at the foot (%s)" % bot)
	t.check(rim.a > 0.9 and rim.r < 0.05, "...inside a black rim (%s)" % rim)


# --- 9. PRAY_AT_HEAD's gather skips tower guards (worship.md 1.3, FUN_004f3200) -------
class TowerBuildings:
	var tower_cell := Vector2i(-1, -1)
	func building_on_cell(gx: int, gy: int) -> int:
		return 77 if Vector2i(gx, gy) == tower_cell else -1
	func get_building(id: int):
		return {"subtype": 4} if id == 77 else null


func _pray_skip(t) -> void:
	var g: Dictionary = t._attack_world(6)       # 2 warriors, 2 braves, a preacher, a firewarrior
	var sim = g["sim"]
	var tb := TowerBuildings.new()
	sim.buildings = tb
	var warriors: Array = []
	for q in g["people"].list:
		if int(q["subtype"]) == 3:
			warriors.append(q)
	t.eq(warriors.size(), 2, "the fixture has two warriors")
	t.check(not sim.manning_drum_tower(warriors[0]), "a warrior in the open is not manning a tower")
	# Put the first one in a drum tower: in-building flag, a subtype-4 building on his cell.
	var w0: Dictionary = warriors[0]
	w0["flags"] = int(w0.get("flags", 0)) | 0x800000
	tb.tower_cell = Vector2i(int(w0["gx"]), int(w0["gy"]))
	t.check(sim.manning_drum_tower(w0), "in a building, on a subtype-4 building: manning a drum tower")
	w0["flags"] = int(w0["flags"]) & ~0x800000
	t.check(not sim.manning_drum_tower(w0), "on the tower's cell but not inside: not manning")
	w0["flags"] = int(w0["flags"]) | 0x800000
	tb.tower_cell = Vector2i(-1, -1)
	t.check(not sim.manning_drum_tower(w0), "inside something that is not a tower: not manning")
	tb.tower_cell = Vector2i(int(w0["gx"]), int(w0["gy"]))
	# The class step (flags 0x40) never takes him; the top-up (flags 0) may.
	var cls: Array = sim._collect_people(1, 3, 2, [], Vector2i(40, 40), true)
	t.check(not (w0 in cls), "a class step (flags 0x40) leaves the tower guard on his tower")
	var any_step: Array = sim._collect_people(1, 3, 2, [], Vector2i(40, 40), false)
	t.check(w0 in any_step, "...while the flags-0 sweep (the top-up) may take him")
	t.eq(cls.size(), 1, "the other warrior is still taken")
	var src := FileAccess.get_file_as_string("res://sim/GameAISim.gd")
	t.check(not src.contains("(a radius limit inside"), "the comment calling 0x40 a radius limit is gone")
	t.check(src.contains("_pray_gather(player, t, st, int(quota[st]), true)")
		and src.contains("_pray_gather(player, t, -1, rest, false)"),
		"the six class steps skip, the any-subtype top-up does not")
