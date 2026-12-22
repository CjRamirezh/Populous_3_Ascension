extends RefCounted
#
# Cast shadows on the UNLIT ground (OURS, Settings.shadows; terrain.gdshader
# TERRAIN_SHADOWS). Bodies here; run_tests.gd's test_ground_shadows hands
# itself in as `t`. The picture is checked by render (a same-tick A/B differs
# only under the casters); these hold the variant's guards.

const TerrainMaterial = preload("res://render/TerrainMaterial.gd")
const SettingsScript = preload("res://Settings.gd")


func run(t) -> void:
	print("\n[ground shadows]")
	_defines(t)
	_source(t)
	_wiring(t)


func _unlit_material() -> ShaderMaterial:
	return TerrainMaterial.build("c", true, 3.0, "enhanced", "bigfade", 1.0, 0.0,
		"disp0", true, 16.0, true, "bigfade", true, false)


func _defines(t) -> void:
	var m := _unlit_material()
	if m == null:
		t.skipped += 1
		print("  (skip: no converted terrain)")
		return
	if not TerrainMaterial.defines_for(m).has("TERRAIN_UNLIT"):
		t.skipped += 1
		print("  (skip: this build is not the unlit variant)")
		return
	t.check(not TerrainMaterial.defines_for(m).has("TERRAIN_SHADOWS"),
		"no flag on the material: no shadow variant")
	m.set_shader_parameter("ground_shadows", true)
	t.check(TerrainMaterial.defines_for(m).has("TERRAIN_SHADOWS"),
		"flag on an unlit material: TERRAIN_SHADOWS")
	# The pass that draws them over the unshaded ground (TERRAIN_SHADOW_PASS).
	m.set_shader_parameter("curve_k", 0.25)
	var sp: ShaderMaterial = TerrainMaterial.shadow_pass_for(m)
	t.check(sp.shader.code.contains("\n#define TERRAIN_SHADOW_PASS"), "the shadow pass compiles its own variant")
	t.eq(sp.get_shader_parameter("curve_k"), 0.25, "...and starts on the ground's own curvature")
	t.eq(sp.render_priority, Material.RENDER_PRIORITY_MIN, "...under every other blended mark")
	m.next_pass = sp
	m.set_shader_parameter("curve_k", 0.5)
	m.set_shader_parameter("water_turn", 7.0)
	TerrainMaterial.sync_shadow_pass(m)
	t.check(sp.get_shader_parameter("curve_k") == 0.5 and sp.get_shader_parameter("water_turn") == 7.0,
		"...and follows it from frame to frame")
	m.next_pass = null
	# Sun and sky on the sea (Settings.sea_light): only beside the stylised sea.
	m.set_shader_parameter("sea_light_on", true)
	m.set_shader_parameter("water_stylised", false)
	t.check(not TerrainMaterial.defines_for(m).has("TERRAIN_SEA_LIGHT"), "sea light without the stylised sea: nothing")
	m.set_shader_parameter("water_stylised", true)
	t.check(TerrainMaterial.defines_for(m).has("TERRAIN_SEA_LIGHT"), "sea light on the stylised sea: compiled in")
	m.set_shader_parameter("sea_light_on", false)
	t.check(not TerrainMaterial.defines_for(m).has("TERRAIN_SEA_LIGHT"), "key off: gone")
	m.set_shader_parameter("water_stylised", false)
	var St = preload("res://Settings.gd")
	for k in ["one_sun", "sea_light", "wind", "unit_pop"]:
		t.eq(St.LOOK_FAITHFUL.get(k, "?"), "off", "%s: the Faithful look is off" % k)
		t.eq(str(St.new().get(k)), "on", "%s: on in Ascension" % k)
	m.set_shader_parameter("ground_shadows", false)
	t.check(not TerrainMaterial.defines_for(m).has("TERRAIN_SHADOWS"), "flag off: gone again")
	# A shaded (not unlit) terrain keeps the old meaning: no shadow variant.
	m.set_shader_parameter("ground_shadows", true)
	m.set_shader_parameter("engine_shading", 0.5)
	var d := TerrainMaterial.defines_for(m)
	t.check(not d.has("TERRAIN_UNLIT") and not d.has("TERRAIN_SHADOWS"),
		"shaded terrain: the flag compiles nothing")


func _source(t) -> void:
	var code: String = TerrainMaterial.SHADER.code
	# Every block of ours sits under the pair, so the default unlit variant's
	# code is the old one (unshaded, no light()).
	var guard := "if defined(TERRAIN_UNLIT) && defined(TERRAIN_SHADOWS)"
	t.eq(code.count("TERRAIN_SHADOWS)"), code.count(guard),
		"every TERRAIN_SHADOWS test is the UNLIT+SHADOWS pair")
	t.check(code.count(guard) >= 3, "render mode, output and light() are all guarded")
	var li := code.rfind("void light()")   # the first is the shadow pass's own
	t.check(li > code.rfind(guard), "light() lives inside the last guarded block")
	t.check(code.contains("DIFFUSE_LIGHT -=") and not code.contains("DIFFUSE_LIGHT +="),
		"light() only ever darkens: unshadowed ground keeps today's colour")
	t.check(code.contains("ambient_light_disabled, specular_disabled"),
		"no ambient or specular can brighten the shadow variant")


func _wiring(t) -> void:
	var main := FileAccess.get_file_as_string("res://Main.gd")
	var ring := main.find("mi.extra_cull_margin = 80.0")
	var cast := main.find("mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF", ring)
	t.check(ring > 0 and cast > ring and cast - ring < 600,
		"the terrain ring never casts (land shaping must not dirty cascades)")
	t.check(main.contains("_unit_model_cast(um)"), "3D people follow the shadow setting")
	var f = SettingsScript.new()
	t.check(f.shadows, "default (Ascension): shadows on")
	f.apply_preset("faithful")
	t.check(not f.shadows, "faithful: shadows off (the original casts none)")
	_migration(t)


# Every save before 2026-11-18 wrote shadows=false; that stale value must not
# keep the new default off, but a choice saved since must stick.
func _migration(t) -> void:
	var p := "user://test_shadows_rev.cfg"
	for rev in [0, SettingsScript.SHADOWS_REV]:
		var cfg := ConfigFile.new()
		cfg.set_value("graphics", "shadows", false)
		if rev > 0:
			cfg.set_value("graphics", "shadows_rev", rev)
		cfg.save(p)
		var s = SettingsScript.new()
		s.path = p
		s.load_or_default()
		# A test run is the Faithful edition, which forces shadows off over
		# the loaded value and keeps the player's own in the look snapshot.
		var mine: bool = s.look_snapshot.get("shadows", s.shadows) if s.look == "faithful" \
			else s.shadows
		if rev == 0:
			t.check(mine, "an old save's shadows=false is ignored: the new default wins")
		else:
			t.check(not mine, "a shadows=false saved since the change sticks")
	var c2 := ConfigFile.new()
	var s2 = SettingsScript.new()
	s2.path = p
	s2.save()
	c2.load(p)
	t.eq(int(c2.get_value("graphics", "shadows_rev", 0)), SettingsScript.SHADOWS_REV,
		"every save writes the marker")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(p))
