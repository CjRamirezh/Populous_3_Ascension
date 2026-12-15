extends RefCounted
#
# The shore's waves (OURS, Ascension; Settings.shore_waves,
# render/shore_surf.gdshaderinc, docs/ascension/README.md "Shore waves").
# run_tests.gd's test_shore_surf hands itself in as `t`.
#
# Through the real code: the look key, its Options row, the build-time define
# (only with the stylised sea, never on the faithful terrain), and the live flip
# through Main's own material rebuild.
#
# The wave model itself runs on the GPU and cannot be called from here, so the
# last section is a MIRROR of the include's arithmetic, fed the include's own
# uniform defaults (parsed from the file). It certifies the model's properties
# (nothing is born with a visible size, the turn counter's wrap is seamless,
# the sand is dry before the next uprush), not that the GLSL matches it: the
# frame strips in docs/ascension/shore/ are the check on the shader.

const PopWorld = preload("res://sim/World.gd")
const INC := "res://render/shore_surf.gdshaderinc"

var U := {}      # the include's uniform defaults


func run(t) -> void:
	print("\n[shore surf]")
	_key(t)
	_defines(t)
	_live(t)
	_model(t)


func _key(t) -> void:
	var St = load("res://Settings.gd")
	var LR = load("res://ui/LookRows.gd")
	var s = St.new()
	t.eq(s.shore_waves, "surf", "surf is the Ascension default")
	t.check("shore_waves" in St.look_keys(), "shore_waves is a look key")
	t.eq(St.LOOK_FAITHFUL.get("shore_waves"), "lapping", "the faithful look carries the earlier value")
	s.apply_preset("faithful")
	t.eq(s.shore_waves, "lapping", "the faithful preset sets it")
	t.eq(s.water_style, "original", "...beside the original sea, which draws neither")
	s.set_look("ascension")
	t.eq(s.shore_waves, "surf", "flipping back restores surf")
	# No Options row: surf is the only Ascension shore (2026-11-14, "we don't need
	# the old ones"); lapping stays reachable with --gfx shore_waves= for A/B.
	t.check(LR.row_for("shore_waves").is_empty(), "no Options row: surf is the only Ascension shore")
	t.check("shore_waves" in load("res://Main.gd").LOOK_TERRAIN_KEYS,
		"a shore_waves change rebuilds the terrain material live")


func _defines(t) -> void:
	var TM = load("res://render/TerrainMaterial.gd")
	if not TM.bigfade_available("u"):
		t.skipped += 1
		return
	var build := func(water: String, coast: String, shore: String) -> ShaderMaterial:
		return TM.build("u", true, 3.0, "original", "bigfade", 1.0, 0.0,
			"disp0", true, 16.0, true, "bigfade", true, false, water, coast, shore)
	for water in ["original", "stylised", "modern"]:
		for coast in ["original", "stylised"]:
			for shore in ["lapping", "surf"]:
				var m: ShaderMaterial = build.call(water, coast, shore)
				if m == null:
					t.check(false, "theme u builds (%s/%s/%s)" % [water, coast, shore])
					continue
				var want: bool = water == "stylised" and shore == "surf"
				var tag := "%s sea, %s coast, %s" % [water, coast, shore]
				t.eq(TM.defines_for(m).has("TERRAIN_SHORE_SURF"), want,
					"TERRAIN_SHORE_SURF only for surf on the stylised sea (%s)" % tag)
				t.eq(m.shader.code.contains("#define TERRAIN_SHORE_SURF"), want,
					"...and the compiled shader agrees (%s)" % tag)
	# The faithful terrain is the same Shader object whatever the key says.
	var fa: ShaderMaterial = build.call("original", "original", "lapping")
	var fb: ShaderMaterial = build.call("original", "original", "surf")
	if fa != null and fb != null:
		t.check(fa.shader == fb.shader, "the faithful terrain shader does not depend on shore_waves")
	# "lapping" is the stylised sea as it was: no new define reaches it.
	var la: ShaderMaterial = build.call("stylised", "stylised", "lapping")
	if la != null:
		t.eq(Array(TM.defines_for(la)).filter(func(d): return d.contains("SHORE")), [],
			"lapping adds no define to the stylised sea")
	var src: String = TM.SHADER.code
	t.check(src.contains("#ifdef TERRAIN_SHORE_SURF\n#include \"res://render/shore_surf.gdshaderinc\""),
		"the include is compiled only under its define")
	t.check(src.contains("float p = fract(turn_f * foam_laps / 256.0 + n1 * 0.6);"),
		"the lapping line's own code is still in the shader for A/B")


func _live(t) -> void:
	var TM = load("res://render/TerrainMaterial.gd")
	if not TM.bigfade_available("u"):
		t.skipped += 1
		return
	var MainScript = load("res://Main.gd")
	var St = load("res://Settings.gd")
	var mm = MainScript.new()
	mm.settings = St.new()
	mm.settings.terrain_theme = "u"
	mm.settings.terrain_quality = "original"
	mm.settings.ground_colour = "bigfade"
	mm.settings.ground_grain = "disp0"
	mm.world = PopWorld.new()
	mm._build_terrain_material()
	var sm := mm.terrain_mat as ShaderMaterial
	t.check(sm != null, "Main builds the terrain material")
	if sm == null:
		mm.free()
		return
	t.check(sm.shader.code.contains("#define TERRAIN_SHORE_SURF"), "Ascension default: surf is compiled")
	mm.settings.shore_waves = "lapping"
	mm._build_terrain_material()
	sm = mm.terrain_mat as ShaderMaterial
	t.check(not sm.shader.code.contains("#define TERRAIN_SHORE_SURF")
		and sm.shader.code.contains("#define TERRAIN_WATER_STYLISED"),
		"flipped live to lapping: the define is out, the stylised sea stays")
	mm.settings.shore_waves = "surf"
	mm.settings.set_look("faithful")
	mm._build_terrain_material()
	sm = mm.terrain_mat as ShaderMaterial
	t.check(not sm.shader.code.contains("TERRAIN_SHORE_SURF\n#define")
		and not sm.shader.code.contains("#define TERRAIN_SHORE_SURF")
		and not sm.shader.code.contains("#define TERRAIN_WATER_STYLISED"),
		"the Faithful look compiles none of it")
	mm.settings.set_look("ascension")
	mm._build_terrain_material()
	sm = mm.terrain_mat as ShaderMaterial
	t.check(sm.shader.code.contains("#define TERRAIN_SHORE_SURF"), "...and back to Ascension restores surf")
	mm.free()


# --- the mirror ----------------------------------------------------------------

func _load_uniforms() -> void:
	var src := FileAccess.get_file_as_string(INC)
	var re := RegEx.new()
	re.compile("uniform\\s+(float|vec2)\\s+(\\w+)[^=;]*=\\s*(?:vec2\\()?([0-9.]+)(?:,\\s*([0-9.]+)\\))?;")
	for m in re.search_all(src):
		if m.get_string(1) == "vec2":
			U[m.get_string(2)] = Vector2(float(m.get_string(3)), float(m.get_string(4)))
		else:
			U[m.get_string(2)] = float(m.get_string(3))


static func _ss(a: float, b: float, x: float) -> float:
	var k := clampf((x - a) / (b - a), 0.0, 1.0)
	return k * k * (3.0 - 2.0 * k)


func _g() -> float:
	return 1.0 - pow(U.surf_run / (U.surf_reach + U.surf_run), 1.0 / U.surf_shoal)


func _pos(p: float) -> float:
	return (U.surf_reach + U.surf_run) * pow(1.0 - p * _g(), U.surf_shoal) - U.surf_run


func _p_pass(e: float) -> float:
	return (1.0 - pow(clampf((e + U.surf_run) / (U.surf_reach + U.surf_run), 0.0, 1.0),
		1.0 / U.surf_shoal)) / _g()


# surf_sea with tex = 1 (no lace holes): [foam, swell].
func _sea(e: float, p: float, a_now: float, a_prev: float) -> Vector2:
	var pos := _pos(p)
	var sig: float = lerpf(0.45, 0.16, p)
	var u := (e - pos) / sig
	var v := u - 1.7
	var swell: float = (exp(-u * u) - 0.5 * exp(-v * v)) * _ss(0.0, 0.4, p) \
		* (1.0 - _ss(0.85, 1.0, p)) * a_now
	var p_pass := _p_pass(e)
	var s := p - p_pass
	var front := _ss(-0.1, 0.0, e - pos)
	var zn: float = 1.0 - _ss(0.15 * U.surf_break * a_now, U.surf_break * a_now, e)
	var zo: float = 1.0 - _ss(0.15 * U.surf_break * a_prev, U.surf_break * a_prev, e)
	var f_now: float = front * zn * a_now * exp(-maxf(s, 0.0) / (U.surf_linger * lerpf(0.3, 1.0, zn)))
	var f_old: float = zo * a_prev * exp(-(s + 1.0) / (U.surf_linger * lerpf(0.3, 1.0, zo)))
	return Vector2(maxf(f_now, f_old), swell)


# surf_swash with tex = 1: [wet, foam].
func _swash(ld: float, p: float, amp: float, laps: float) -> Vector2:
	const UP := 0.3
	var T: float = minf(0.8, U.surf_swash_time * laps / 3.0)
	var q := p / T
	var live := 1.0 if q <= 1.0 else 0.0
	var reach: float = U.surf_swash_reach * amp
	var qu := 1.0 - clampf(q / UP, 0.0, 1.0)
	var shape: float = 1.0 - qu * qu if q < UP \
		else 0.5 + 0.5 * cos(PI * clampf((q - UP) / (1.0 - UP), 0.0, 1.0))
	var front := reach * shape * live
	var cover := (1.0 - _ss(front - 0.05, front + 0.04, ld)) * live * _ss(0.0, 0.05, front)
	var x_out := acos(clampf(2.0 * ld / maxf(reach, 1e-3) - 1.0, -1.0, 1.0)) / PI
	var p_out := T * (UP + (1.0 - UP) * x_out)
	var age := fposmod(p - p_out, 1.0)
	var dried: float = (1.0 - _ss(0.0, minf(U.surf_dry_time, 1.0 - T), age)) \
		* (1.0 - _ss(0.8 * reach, reach, ld))
	var fade: float = 1.0 - _ss(0.55 * U.surf_swash_reach, U.surf_swash_reach, ld)
	var lu := (ld - front) / 0.11
	var line := exp(-lu * lu) * (1.0 - _ss(UP, UP + 0.4, q)) * live * _ss(0.0, 0.05, front)
	var film := cover * (1.0 - q) * 0.3
	return Vector2(maxf(cover, dried), 0.5 * line + film) * fade


func _model(t) -> void:
	_load_uniforms()
	for k in ["surf_laps", "surf_reach", "surf_shoal", "surf_run", "surf_break", "surf_linger",
			"surf_swash_reach", "surf_swash_time", "surf_dry_time"]:
		t.check(U.has(k), "the include declares %s with a default" % k)
		if not U.has(k):
			return
	var laps: Vector2 = U.surf_laps
	# Whole waves per 256 turns: the engine's low-byte turn wrap is seamless.
	t.check(laps.x == floor(laps.x) and laps.y == floor(laps.y) and laps.x >= 1.0 and laps.y >= 1.0,
		"both trains run a whole number of waves per 256 turns: %s" % laps)
	t.check(laps.x != laps.y, "...and different numbers, so arrivals are irregular")
	# Slower than the lapping line (12 per 256 turns).
	t.check(maxf(laps.x, laps.y) <= 6.0, "the quicker train is at most half the lapping line's rate")
	# The crest slows toward the beach.
	var v_far := _pos(0.10) - _pos(0.15)
	var v_near := _pos(0.90) - _pos(0.95)
	t.check(v_far > 1.6 * v_near, "the crest slows as it shoals (%.3f -> %.3f cells per 5%%)" % [v_far, v_near])
	t.check(v_near > 0.25 * v_far, "...but still has speed when it lands")
	t.close(_pos(0.0), U.surf_reach, 1e-5, "it is born surf_reach cells out")
	t.close(_pos(1.0), 0.0, 1e-5, "...and lands on the waterline at phase 1")
	t.close(_pos(_p_pass(0.7)), 0.7, 1e-4, "the passing phase is the position's inverse")
	# Nothing spawns: across the phase wrap (crest i lands, crest i+1 is born
	# offshore) every point's foam and swell are continuous, for any sizes.
	var worst_f := 0.0
	var worst_s := 0.0
	var born := 0.0
	for amps in [[1.0, 0.5, 1.0], [0.5, 1.0, 0.7], [1.0, 1.0, 1.0]]:
		for i in 80:
			var e := float(i) * 0.05
			var before := _sea(e, 0.9995, amps[0], amps[1])      # wave i about to land
			var after := _sea(e, 0.0005, amps[2], amps[0])       # wave i+1 just born
			worst_f = maxf(worst_f, absf(before.x - after.x))
			worst_s = maxf(worst_s, absf(before.y - after.y))
			born = maxf(born, absf(after.y))
	t.check(worst_f < 0.03, "foam is continuous where one wave lands and the next is born (max step %.4f)" % worst_f)
	t.check(worst_s < 0.01 and born < 0.01, "a swell is born at zero size (max step %.4f, newborn %.4f)" % [worst_s, born])
	# It builds: the crest's swell grows over the first part of its run.
	var peak := func(p: float) -> float:
		var m := 0.0
		for i in 200:
			m = maxf(m, _sea(float(i) * 0.02, p, 1.0, 1.0).y)
		return m
	var p1: float = peak.call(0.05)
	var p2: float = peak.call(0.2)
	var p3: float = peak.call(0.5)
	t.check(p1 < p2 and p2 < p3 and p1 < 0.1 and p3 > 0.9, "the swell builds as it comes in (%.2f, %.2f, %.2f)" % [p1, p2, p3])
	# Foam forms only at the break: an offshore crest carries none.
	var off := 0.0
	for i in 100:
		var p := float(i) / 100.0
		if _pos(p) > U.surf_break + 0.1:
			off = maxf(off, _sea(_pos(p) + 0.02, p, 1.0, 1.0).x)
	t.check(off < 0.01, "an unbroken crest outside the break zone has no foam (%.4f)" % off)
	t.check(_sea(0.1, _p_pass(0.1) + 0.01, 1.0, 1.0).x > 0.8,
		"...and is white just behind the crest near the waterline")
	# It lingers and fades: behind the crest the foam decays with age.
	var f0 := _sea(0.2, 0.02, 1.0, 1.0).x      # the last wave landed 2% of a lap ago
	var f1 := _sea(0.2, 0.25, 1.0, 1.0).x
	var f2 := _sea(0.2, 0.6, 1.0, 1.0).x
	t.check(f0 > f1 and f1 > f2 and f0 > 0.5 and f2 < 0.1, "foam lingers, then fades (%.2f, %.2f, %.2f)" % [f0, f1, f2])
	# The swash: up fast, back slowly, dry before the next wave.
	for lp in [laps.x, laps.y]:
		var T: float = minf(0.8, U.surf_swash_time * lp / 3.0)
		var wet_end := 0.0
		var foam_end := 0.0
		var step := 0.0
		for i in 40:
			var ld := 0.02 + float(i) * 0.02
			var a := _swash(ld, 0.9995, 1.0, lp)
			var b := _swash(ld, 0.0005, 0.6, lp)
			wet_end = maxf(wet_end, a.x)
			foam_end = maxf(foam_end, a.y)
			step = maxf(step, maxf(absf(a.x - b.x), absf(a.y - b.y)))
		t.check(wet_end < 1e-3 and foam_end < 1e-3,
			"the sand is dry and bare before the next uprush (%d per 256: wet %.4f, foam %.4f)" % [int(lp), wet_end, foam_end])
		t.check(step < 0.02, "...so nothing steps when the next wave takes over (%.4f)" % step)
		# Furthest reach is at 30% of the swash; covered there, not beyond.
		var top: float = U.surf_swash_reach
		t.check(_swash(top * 0.5, 0.3 * T, 1.0, lp).x > 0.9, "at its peak the swash covers half its reach")
		t.check(_swash(top * 1.05, 0.3 * T, 1.0, lp).x < 1e-3, "...and never passes its reach")
		t.check(_swash(top * 0.5, 0.3 * T, 0.5, lp).x < _swash(top * 0.5, 0.3 * T, 1.0, lp).x,
			"a small wave runs less far up the sand")
		# Wet sand outlasts the water: after the front has drained past, still wet.
		var after_drain := _swash(top * 0.4, T * 0.98, 1.0, lp)
		t.check(after_drain.x > 0.2 and after_drain.y < 0.05, "the sand stays wet after the water drains off it")
