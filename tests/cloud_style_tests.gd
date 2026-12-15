extends RefCounted
#
# The Ascension cloud styles (Settings.cloud_style, render/CloudLook.gd,
# sky_backdrop.gdshader "ASCENSION CLOUDS") and the sky shader's build-time
# specialisation (SkyBackdrop.defines_for / specialised). Bodies here;
# run_tests.gd's test_cloud_style hands itself in as `t`.

const Settings = preload("res://Settings.gd")
const LookRows = preload("res://ui/LookRows.gd")
const CloudLook = preload("res://render/CloudLook.gd")
const SkyBackdrop = preload("res://render/SkyBackdrop.gd")
const MainScript = preload("res://Main.gd")


func run(t) -> void:
	print("\n[cloud styles / sky shader specialisation]")
	_settings(t)
	_live(t)
	_palette(t)
	_shader(t)


func _settings(t) -> void:
	var s = Settings.new()
	t.eq(s.cloud_style, "lit", "the Ascension default is B, sunlit cumulus")
	t.eq(Settings.LOOK_FAITHFUL["cloud_style"], "original", "LOOK_FAITHFUL pins cloud_style original")
	t.eq(Settings.LOOK_FAITHFUL["sky_style"], "original", "...and sky_style original")
	t.check("cloud_style" in s.look_keys(), "cloud_style is a look key")
	s.cloud_style = "lit"
	s.set_look("faithful")
	t.eq(s.cloud_style, "original", "the Faithful look draws the original clouds")
	s.set_look("ascension")
	t.eq(s.cloud_style, "lit", "...and flipping back restores the player's choice")
	s.apply_preset("faithful")
	t.eq(s.cloud_style, "original", "--gfx preset=faithful draws the original clouds")
	var row := {}
	for r in LookRows.ROWS:
		if r["key"] == "cloud_style":
			row = r
	t.eq(String(row.get("group", "")), "Sky", "a LookRows row in the Sky group")
	t.eq(row.get("choices", []), Settings.CLOUD_STYLE_ROW, "the row offers Faithful and Ascension (B)")
	t.eq(row.get("names", []), ["Faithful", "Ascension"], "...named so")
	var srow: Dictionary = LookRows.row_for("sky_style")
	t.eq(srow.get("choices", []), Settings.SKY_STYLE_ROW, "the sky style row offers Faithful and the sun glow")
	var old = Settings.new()
	var ocfg := ConfigFile.new()
	ocfg.set_value("look", "values", {"cloud_style": "painterly", "sky_style": "all"})
	old.load_look(ocfg)
	t.eq([old.cloud_style, old.sky_style], ["lit", "original"], "a saved style no longer on the rows reads as the default")
	for c in Settings.CLOUD_STYLE_CHOICES:
		t.check(CloudLook.MODES.has(c), "style %s has a shader mode" % c)
	t.eq(CloudLook.mode_of("original"), 0, "original is mode 0 (the engine's sheets)")
	t.eq(CloudLook.mode_of("whatever"), 0, "an unknown style is mode 0")


# The live switch: a changed look key is applied by Main._apply_look_live, and
# the sky keys go through LOOK_ENV_KEYS (rebuild the environment in place, no
# level reload). cloud_style has to be on that list or a change does nothing.
func _live(t) -> void:
	t.check("cloud_style" in MainScript.LOOK_ENV_KEYS, "cloud_style applies live (LOOK_ENV_KEYS)")
	t.check("sky_style" in MainScript.LOOK_ENV_KEYS, "sky_style applies live")


func _palette(t) -> void:
	# half the sheet opaque white, a quarter opaque dark blue, the rest clear
	var img := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	img.fill_rect(Rect2i(0, 0, 64, 32), Color(1, 1, 1, 1))
	img.fill_rect(Rect2i(0, 32, 64, 16), Color(0.1, 0.1, 0.4, 1))
	var p: Dictionary = CloudLook.palette_of([img])
	t.check((p["lit"] as Color).is_equal_approx(Color(1, 1, 1)), "lit = the brightest of the cloud")
	var dk: Color = p["dark"]
	t.check(absf(dk.r - 0.1) < 0.01 and absf(dk.g - 0.1) < 0.01 and absf(dk.b - 0.4) < 0.01,
		"dark = the darkest third (%s)" % dk)
	t.check(absf(float(p["cover"]) - 0.75) < 0.01, "cover = mean alpha (%.3f)" % p["cover"])
	var none := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	none.fill(Color(0, 0, 0, 0))
	t.eq(CloudLook.palette_of([none])["cover"], CloudLook.DEFAULT["cover"], "no cloud at all -> the default palette")
	# the real art: every theme with D3D sheets gives a lit colour brighter than its dark
	var n := 0
	var bad := 0
	for th in "0123456789abcdefghijklmnopqrstuvwxyz":
		if not FileAccess.file_exists("res://gamedata/backgrounds/dsky_%s_1.png" % th):
			continue
		n += 1
		var q: Dictionary = CloudLook.palette_for(th, true)
		if (q["lit"] as Color).get_luminance() <= (q["dark"] as Color).get_luminance():
			bad += 1
	t.check(n >= 20, "the D3D cloud sheets are there (%d themes)" % n)
	t.eq(bad, 0, "every theme's lit colour is brighter than its dark")


func _shader(t) -> void:
	var code: String = SkyBackdrop.SHADER.code
	t.check(code.contains("uniform int cloud_mode = 0;"), "the shader defaults to mode 0")
	for f in ["clouds_soft(", "clouds_lit(", "clouds_cirrus(", "painterly_over("]:
		t.check(code.contains(f), "the shader has %s" % f)
	# what a built sky can never reach is compiled out
	var d := SkyBackdrop.defines_for(true, 0, 0)
	t.eq(Array(d), ["SKY_NO_STYLES", "SKY_NO_CLOUDS", "SKY_ONLY_MESH"], "the Faithful sky's defines")
	t.eq(Array(SkyBackdrop.defines_for(false, 4, 2)), ["SKY_ONLY_PLANE"], "styles + clouds on the plane")
	var sh: Shader = SkyBackdrop.specialised(d)
	t.check(sh != SkyBackdrop.SHADER, "a specialised shader is its own resource")
	t.check(sh.code.begins_with("shader_type sky;\n#define SKY_NO_STYLES"), "the defines follow shader_type")
	t.check(sh == SkyBackdrop.specialised(d), "...and it is cached per define set")
	t.check(SkyBackdrop.specialised(PackedStringArray()) == SkyBackdrop.SHADER, "no defines = the base shader")
	for name in ["SKY_NO_STYLES", "SKY_NO_CLOUDS", "SKY_ONLY_MESH", "SKY_ONLY_PLANE"]:
		t.check(code.contains(name), "the shader guards on %s" % name)
	# the mesh lookup's cell table against the triangle table itself: every
	# triangle must lie inside the one cell that lists it
	var xs := [0.0, 70.0, 200.0, 320.0, 440.0, 570.0, 640.0]
	var ys := [0.0, 80.0, 120.0, 192.0]
	var cells := {}
	for band in range(3):
		for col in range(6):
			var c: Array = []
			if col == 0:
				c = [band * 2, band * 2 + 1]
			elif band > 0:
				var t0: int = (22 if band == 1 else 32) + (col - 1) * 2
				c = [t0, t0 + 1]
			else:
				c = [[6, 12, 13], [7, 8, 14, 15], [9, 10, 16, 17], [11, 18, 19], [20, 21]][col - 1]
			cells[Vector2i(col, band)] = c
	var seen := {}
	var outside := 0
	for key in cells:
		for ti in cells[key]:
			seen[ti] = int(seen.get(ti, 0)) + 1
			for vi in SkyBackdrop.MESH_TRIS[ti]:
				var x := float(SkyBackdrop.MESH_XY[vi][0])
				var y := float(SkyBackdrop.MESH_XY[vi][1])
				if x < xs[key.x] or x > xs[key.x + 1] or y < ys[key.y] or y > ys[key.y + 1]:
					outside += 1
	t.eq(seen.size(), 42, "the cell table lists all 42 triangles")
	t.eq(outside, 0, "every triangle lies inside its cell")
	var dup := 0
	for ti in seen:
		if seen[ti] != 1:
			dup += 1
	t.eq(dup, 0, "...each exactly once")
	# and the shader carries the same table
	for frag in ["ivec4(6, 12, 13, -1)", "ivec4(7, 8, 14, 15)", "ivec4(9, 10, 16, 17)",
			"ivec4(11, 18, 19, -1)", "ivec2(20, 21)", "(band == 1 ? 22 : 32) + (col - 1) * 2"]:
		t.check(code.contains(frag), "shader cell table: %s" % frag)
