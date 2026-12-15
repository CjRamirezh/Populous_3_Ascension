extends RefCounted
#
# The lava crust (docs/formats/landscape.md, alavaa) — an ENHANCEMENT: the D3D
# build never draws it. Bodies here; run_tests.gd's test_lava hands itself in
# as `t`.

const TerrainMaterial = preload("res://render/TerrainMaterial.gd")
const SettingsScript = preload("res://Settings.gd")


func run(t) -> void:
	print("\n[lava crust]")
	_asset(t)
	_clock(t)
	_flag(t)
	_defines(t)
	_wiring(t)


func _asset(t) -> void:
	t.check(TerrainMaterial.lava_available(), "lava_alpha.png is converted")
	var img := Image.load_from_file(TerrainMaterial.LAVA_PATH)
	t.check(img != null, "...and loads at runtime")
	if img == null:
		return
	t.eq(Vector2i(img.get_width(), img.get_height()), Vector2i(256, 512),
		"256x512: eight 128x128 phase tiles")
	img.convert(Image.FORMAT_RGBA8)
	# Every phase tile is a 2x2 repeat of a 64x64 pattern (the documented check).
	var bad := 0
	for tile in range(8):
		var ox: int = 128 * (tile & 1)
		var oy: int = 128 * (tile >> 1)
		for y in range(128):
			for x in range(128):
				var a := img.get_pixel(ox + x, oy + y).a8
				if a != img.get_pixel(ox + (x & 63), oy + (y & 63)).a8:
					bad += 1
	t.eq(bad, 0, "every phase tile is an exact 2x2 repeat of 64x64")
	# Opacity codes are (b & 15) * 17 -> multiples of 17.
	var off17 := 0
	for y in range(0, 512, 3):
		for x in range(0, 256, 3):
			if img.get_pixel(x, y).a8 % 17 != 0:
				off17 += 1
	t.eq(off17, 0, "alpha is block-15 opacity, (b & 15) * 17")
	var s := 0
	for y in range(512):
		for x in range(256):
			s += img.get_pixel(x, y).a8
	var mean := float(s) / (256.0 * 512.0 * 255.0)
	t.check(absf(mean - 0.315) < 0.02, "mean opacity ~0.315 (got %.3f)" % mean)


func _clock(t) -> void:
	# Phase tile (T & 1, (T >> 1) & 3), repeating every 8 turns.
	var want := [Vector2i(0, 0), Vector2i(128, 0), Vector2i(0, 128),
		Vector2i(128, 128), Vector2i(0, 256), Vector2i(128, 256),
		Vector2i(0, 384), Vector2i(128, 384)]
	for T in range(17):
		t.eq(TerrainMaterial.lava_phase_origin(T), want[T & 7],
			"phase origin at T=%d" % T)
	# The swim repeats every 64 turns and every 8 cells, steps 1/8 per cell.
	t.check(TerrainMaterial.lava_wobble(3, 5, 10).is_equal_approx(
		TerrainMaterial.lava_wobble(3, 5, 74)), "wobble period is 64 turns")
	t.check(TerrainMaterial.lava_wobble(3, 5, 10).is_equal_approx(
		TerrainMaterial.lava_wobble(11, 13, 10)), "...and 8 cells")
	t.check(TerrainMaterial.lava_wobble(0, 0, 0).is_equal_approx(Vector2(0.0, 8.0)),
		"wobble(0,0,0) = (8 sin 0, 8 cos 0)")
	t.check(absf(TerrainMaterial.LAVA_TURN_S - 0.083) < 1e-9,
		"input turn is 83 ms (12.05/s), not game-speed scaled")


func _flag(t) -> void:
	t.check(TerrainMaterial.lava_quad_flag(171, 0, 0, 0), "burn 171 on one corner: crust")
	t.check(not TerrainMaterial.lava_quad_flag(170, 170, 170, 170), "burn 170: no crust (engine tests > 0xAA)")
	t.check(TerrainMaterial.lava_quad_flag(0, 0, 0, 255), "any one corner of the four")
	t.check(not TerrainMaterial.lava_quad_flag(0, 127, 100, 50), "plain relief: no crust")


func _defines(t) -> void:
	var args := ["c", true, 3.0, "enhanced", "bigfade", 1.0, 0.0, "disp0", true,
		16.0, true, "bigfade", true]
	var on: ShaderMaterial = TerrainMaterial.build(args[0], args[1], args[2], args[3],
		args[4], args[5], args[6], args[7], args[8], args[9], args[10], args[11],
		args[12], true)
	var off: ShaderMaterial = TerrainMaterial.build(args[0], args[1], args[2], args[3],
		args[4], args[5], args[6], args[7], args[8], args[9], args[10], args[11],
		args[12], false)
	if on == null or off == null:
		t.skipped += 1
		print("  (skip: no converted terrain)")
		return
	t.check(TerrainMaterial.defines_for(on).has("TERRAIN_LAVA"),
		"lava on: the define is present")
	t.check(on.shader.code.contains("#define TERRAIN_LAVA"), "...and compiled in")
	t.check(not TerrainMaterial.defines_for(off).has("TERRAIN_LAVA"),
		"lava off: no define")
	t.check(not off.shader.code.contains("#define TERRAIN_LAVA"),
		"...so the default/faithful shader carries none of it")
	var f = SettingsScript.new()
	# Default OFF since 2026-10-24: the retail D3D game's lava is cliff0's
	# burn ramp alone (footage: level 21, a whole flow with no black mottle).
	t.eq(f.lava, "off", "default: crust off (opt-in with --gfx lava=crust)")
	f.apply_preset("faithful")
	t.eq(f.lava, "off", "faithful preset: no crust (the D3D build never draws it)")


func _wiring(t) -> void:
	var main := FileAccess.get_file_as_string("res://Main.gd")
	for needle in ["_tick_lava(delta)", "LAVA_TURN_S", "settings.lava == \"crust\""]:
		t.check(main.contains(needle), "Main wires: " + needle)
	var sh := FileAccess.get_file_as_string("res://render/terrain.gdshader")
	t.check(sh.contains("lava_alpha(UV)"), "the shader consumes the crust")
