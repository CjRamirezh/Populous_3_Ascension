extends RefCounted
#
# Work package WP15 of docs/gap-register.md (effect drawing: fire, smoke,
# lightning, swirl, souls, sparkles). Bodies here; run_tests.gd's test_wp15
# hands itself in as `t`. Each section names its row and home doc.

const Person = preload("res://sim/Person.gd")
const People = preload("res://sim/People.gd")
const Souls = preload("res://sim/Souls.gd")


func run(t) -> void:
	print("\n[WP15: effect drawing]")
	_soul_ascent(t)
	_draw_clocked_effects(t)
	_discovery_flight_gates(t)
	_sink_dust_offscreen(t)
	_flames_shade(t)
	_light_producers(t)
	_flight_matrices(t)
	t.check(is_equal_approx(load("res://render/VaultAnimator.gd").FX_WORLD_PER_PX,
		load("res://Main.gd").SPRITE_WORLD_PER_TEXEL),
		"WP15-29: the Vault glyph uses the decoded world units per texel (D / 8 zoom_ref)")


# --- WP15-35: more dynamic-light producers wired (dynamic-lights.md) ---------
func _light_producers(t) -> void:
	var MainS = load("res://Main.gd")
	t.eq(MainS.SABOTAGE_LIGHT, [4, 4], "effect 29's light is (4, 4), 0x509e8c")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("_attach_light(sab[\"holder\"]"),
		"the sabotage flame carries its light for its 64 turns")
	var i0 := src.find("if name == \"blast\":")
	var blk := src.substr(i0, 1400)
	t.check(blk.contains("_attach_light(bs, bs.position, 4, 4)"),
		"Blast's impact (effect 38, 0x509f4e) lights the ground for its 9 turns")


# --- WP15-20: a burning building's flames are type-5 shade sources -----------
func _flames_shade(t) -> void:
	var SL = load("res://sim/SceneryLight.gd")
	var PopWorld = load("res://sim/World.gd")
	var sl = SL.new()
	t.check(sl.load_data(), "SceneryLight loads its tables")
	sl.world = PopWorld.new()
	t.eq(int(sl.scenery_shade.get(SL.FIRE_SUBTYPE, -1)), 4, "scenery 10 (Fire) has table shade 4 (+0x13)")
	t.check(not bool(sl.scenery_stamps.get(SL.FIRE_SUBTYPE, true)),
		"...and no stamp of its own (+0x15 & 1 clear), so its create and death leave the nibble")
	var px := 40 * 512 + 100
	var py := 41 * 512 + 300
	sl.add(SL.FIRE_SUBTYPE, "", px, py)
	t.eq(sl.shade_at(40, 41), 4, "a re-stamp of the flame's cell counts it: +4")
	t.eq(sl.shade_at(41, 41), 0, "...and only that cell")
	sl.add(SL.FIRE_SUBTYPE, "", px, py)
	t.eq(sl.shade_at(40, 41), 8, "two flames in one cell sum")
	sl.remove(SL.FIRE_SUBTYPE, "", px, py)
	sl.remove(SL.FIRE_SUBTYPE, "", px, py)
	t.eq(sl.shade_at(40, 41), 0, "gone with the flames")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var i0 := src.find("func _light_building(")
	var body := src.substr(i0, src.find("\nfunc ", i0 + 10) - i0)
	t.check(body.contains("_flame_shade_source(f, world)"), "every building flame is registered as one")


# --- WP15-18: an off-screen sinking head throws no dirt (worship.md) ----------
func _sink_dust_offscreen(t) -> void:
	var GM = load("res://render/GlobeMesh.gd")
	var MainS = load("res://Main.gd")
	var keep := [GM.region_on, GM.region_b, GM.origin, GM.curve_fwd]
	GM.region_on = true
	GM.region_b = {"r": 10.0}
	GM.origin = Vector2(50.0, 50.0)
	GM.curve_fwd = Vector2(0.0, 1.0)
	t.check(MainS.sink_dust_drawn({"px": 52 * 512 + 256, "py": 50 * 512}),
		"a head inside the drawn region throws dirt")
	t.check(not MainS.sink_dust_drawn({"px": 80 * 512, "py": 50 * 512}),
		"a head outside it is not drawn, so it throws none (the spawner is in FUN_004708d0)")
	GM.region_on = keep[0]
	GM.region_b = keep[1]
	GM.origin = keep[2]
	GM.curve_fwd = keep[3]
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("or not sink_dust_drawn(h):"), "_sink_dust_frame skips an undrawn head")


# --- WP15-07 / 09: the glyph flight's source and its hover lock ---------------
func _discovery_flight_gates(t) -> void:
	var DF = load("res://ui/DiscoveryFlight.gd")
	var f = DF.new()
	t.check(not f.hover_locked(), "before op 1 runs the hover gate is untouched")
	f._stage = 1
	t.check(f.hover_locked(), "op 1 sets [0x89c669] & 0x40000000: no model hover mark")
	f._glyph_done = true
	t.check(not f.hover_locked(), "...cleared when the script runs out (0x48483d), sparkle or not")
	f.free()
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("_flight.hover_locked():\n\t\tin_play = false"),
		"the hover outline's gate drops out while the glyph flies ([0x74a2f0], 0x46e224)")
	var i0 := src.find("func _start_glyph_flight(")
	var body := src.substr(i0, src.find("\nfunc ", i0 + 10) - i0)
	t.check(body.contains("panel.element_centre(24)"),
		"an off-screen Discovery's glyph starts from the minimap centre (FUN_00481900)")
	t.check(not body.contains("var src := Vector2i(int((left + vp.x) * 0.5)"),
		"...not from the middle of the 3D view")


# --- WP15-12 / 25 / 33: draw-clocked effects on DrawClock (frame_clock.md §6) -
func _draw_clocked_effects(t) -> void:
	var DrawClock = load("res://sim/DrawClock.gd")
	var Ring = load("res://render/SpellRangeRing.gd")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(not src.contains("var anim_ticks :="),
		"no anim_advance_hz / SIM_HZ estimate drives the ANIBL blocks, sparkle bank or stone heads")
	t.check(src.contains("_draw_clock_effects(_draw_steps, DrawClock.iter_steps)"),
		"_process hands this frame's stepper passes and iterations to the effects")
	var i0 := src.find("func _draw_clock_effects(")
	var body := src.substr(i0, src.find("\nfunc ", i0 + 10) - i0)
	t.check(body.contains("models.advance_texture_blocks(iters)"),
		"ANIBL blocks step per ITERATION (0x4ea0e0, unconditional at popTB 0x4ba7c8)")
	t.check(body.contains("_sparkle_frame += steps") and body.contains("sh.advance_ticks(steps)"),
		"the sparkle bank and the stone heads step per STEPPER pass")
	var p0: int = body.find("advance_texture_blocks")
	var g0: int = body.find("if steps <= 0")
	t.check(p0 >= 0 and g0 > p0, "...and the ANIBL step comes BEFORE the stepper's pause gate")
	# The range ring: +8 per drawn iteration, its frame tick IS the counter.
	t.check(is_equal_approx(Ring.step_phase(2044.0, 1), 4.0), "ring phase +8 per iteration, wrapped at 2048")
	t.check(is_equal_approx(Ring.step_phase(100.0, 0), 100.0), "no iteration this frame: the ring holds")
	var ring = Ring.new()
	var keep: int = DrawClock.iterations
	DrawClock.iterations = 4321
	t.eq(ring.tick(), 4321, "the ring's sprite tick reads [0x897981] = DrawClock.iterations")
	DrawClock.iterations = keep
	ring.free()
	var rsrc := FileAccess.get_file_as_string("res://render/SpellRangeRing.gd")
	t.check(rsrc.contains("step_phase(_phase, DrawClock.iter_steps)"), "the live ring steps on DrawClock")
	for f in ["res://render/HoverBracket.gd", "res://render/HoverOutline.gd"]:
		t.check(not FileAccess.get_file_as_string(f).contains("DRAW_FPS"),
			"%s carries no 40 Hz stand-in" % f.get_file())


# --- WP15-03: the soul ascent (unit-state-visuals.md A.4) ---------------------
func _soul_ascent(t) -> void:
	# A drowned body's soul starts where the body sank to: the allocator copies
	# the corpse's z (FUN_004ed8a0 0x4eda5d) and a wet death goes straight to
	# the ascent, which only ever ADDS to +0x41.
	var sl = Souls.new()
	var s: Dictionary = sl.on_death({"subtype": Person.M_PERSON_BRAVE, "owner": 0,
		"gx": 3, "gy": 3, "z": People.SINK_FLOOR}, true)
	t.eq(int(s["phase"]), Souls.PHASE_ASCENT, "a drowned body skips straight to the ascent")
	t.eq(int(s["z"]), People.SINK_FLOOR, "...from the depth the body sank to (-256), not the surface")
	var dry: Dictionary = sl.on_death({"subtype": Person.M_PERSON_BRAVE, "owner": 0,
		"gx": 4, "gy": 4, "z": -40}, false)
	t.eq(int(dry["z"]), 0, "a land death's soul sits on the ground (phase 1 re-seats it, 0x502a76)")
	# 32 turns of 40: the drowned soul ends 1024 above the sea.
	sl.list.erase(dry)
	var alive := func(_o): return true
	var site := func(_o): return Vector2i(-1, -1)
	for i in range(32):
		sl.turn(alive, site)
	t.eq(int(s["z"]), People.SINK_FLOOR + 32 * Souls.ASCENT_STEP,
		"after the 32-turn ascent it is 1280 above where it started")
	# Units: thing z is altitude units, so 1024 = height_wu (4 wu flat): 256/wu.
	t.check(is_equal_approx(Souls.lift_wu(1280, 4.0), 5.0),
		"the whole ascent is 1280 altitude units = 5 wu on the flat world (256 a wu)")
	t.check(is_equal_approx(Souls.lift_wu(-256, 4.0), -1.0), "a drowned soul starts 1 wu under the sea")
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("Souls.lift_wu(int(s[\"z\"]), GlobeMesh.height_wu())"),
		"Main draws the soul's height through Souls.lift_wu and the active projection")


# --- WP15-05: the building flight's tumble, view and push, against the exe ----
# (render_ui_r1.md §5; fixtures r1_face_tumble / r1_face_push.) Godot's Basis
# keeps COLUMNS, so row i col j of the engine's row-major matrix is b[j][i].
func _flight_matrices(t) -> void:
	var EM = load("res://render/EngineMatrix.gd")
	var tum = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/oracle/r1_face_tumble.json"))
	var worst := {"face": 0.0, "view": 0.0, "debris": 0.0}
	var n := {"face": 0, "view": 0, "debris": 0}
	for c in tum["cases"]:
		var kind := String(c[0])
		var b: Basis
		if kind == "face":
			b = EM.face_tumble(int(c[1]), int(c[2]), int(c[3]))
		elif kind == "view":
			b = EM.flight_view(int(c[1]), int(c[2]))
		elif kind == "debris":
			b = EM.debris(int(c[3]), int(c[1]), int(c[2]))   # fields: +0x6c, +0x6e, +0x26
		else:
			continue
		var m: Array = c[4]
		for i in range(3):
			for j in range(3):
				worst[kind] = maxf(worst[kind], absf(b[j][i] * 16384.0 - float(m[i * 3 + j])))
		n[kind] += 1
	t.check(n["face"] > 0 and worst["face"] <= 4.0,
		"face tumble = Z(+6).X(+4).Y(+2) over %d chains (worst %.2f LSB)" % [n["face"], worst["face"]])
	t.check(n["view"] > 0 and worst["view"] <= 3.0,
		"flight view = X(pitch).Ry(yaw) over %d cases (worst %.2f LSB)" % [n["view"], worst["view"]])
	print("  flight matrices: face %d worst %.2f, view %d worst %.2f, debris %d worst %.2f" % [
		n["face"], worst["face"], n["view"], worst["view"], n["debris"], worst["debris"]])
	if n["debris"] > 0:
		t.check(worst["debris"] <= 9.0,
			"debris = Ry(+0x26).Rz(+0x6e).Rx(+0x6c) over %d cases (worst %.2f LSB)" % [n["debris"], worst["debris"]])
	var push = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/oracle/r1_face_push.json"))
	var bad := 0
	var cnt := 0
	for c in push["cases"]:
		var pv := int(c[0])
		var off := int(c[1])
		var flags := int(c[2])
		var vin: Array = c[3]
		var vout: Array = c[4]
		var d := Vector2i.ZERO
		if (flags & 3) == 0 and pv != 0:
			d = EM.face_push(int(vin[0][0]), int(vin[0][2]), pv, off)
		for k in range(vin.size()):
			cnt += 1
			if int(vin[k][0]) + d.x != int(vout[k][0]) or int(vin[k][1]) != int(vout[k][1]) \
					or int(vin[k][2]) + d.y != int(vout[k][2]):
				bad += 1
	t.eq(bad, 0, "the face push is exact over %d vertices of %d runs" % [cnt, push["cases"].size()])
	t.check(EM.to_mesh(EM.rx(300)).is_equal_approx(EM.rx(300)), "S.Rx.S keeps the turn about x")
	t.check(EM.to_mesh(EM.ry(300)).is_equal_approx(EM.ry(-300)), "S.Ry.S reverses the turn about y")
	var src := FileAccess.get_file_as_string("res://ui/BuildingFlight.gd")
	t.check(src.contains("EM.face_tumble(") and src.contains("EM.flight_view(") and src.contains("EM.face_push("),
		"BuildingFlight draws with the engine's tumble, view and push")
	t.check(not src.contains("Basis.from_euler"), "...not Godot's Euler order")
	t.check(FileAccess.get_file_as_string("res://render/BuildingDebris.gd").contains("EM.debris("),
		"debris pieces spin in the engine's order")
