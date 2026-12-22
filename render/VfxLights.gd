extends RefCounted
#
# THE VFX LIGHT FIELD (OURS, Ascension look only; CLAUDE.md rule 5, key
# `vfx_lights`; docs/ascension/research_cinematic_spells.md 5.1).
#
# Terrain, models and units are all UNLIT shaders, so no Godot light can touch
# them and a fireball beside a stone head used to leave the head exactly as it
# was. This is a render-only, coloured, fake light layer on top: up to MAX_LIGHTS
# lights, each (grid position, radius in cells, linear colour * intensity),
# written once per drawn frame to GLOBAL shader uniforms that
# render/vfx_lights.gdshaderinc evaluates in the vertex stage of the terrain,
# model and unit shaders. It is NOT sim/DynamicLights.gd, the original's field
# (white, quantised to fade rows, turn-stepped, part of the Faithful picture):
# that keeps running untouched.
#
# Effects call the STATIC helpers (add / move / kill); they are no-ops while the
# key is off (no instance, or `enabled` false), so a call site needs no check
# and Faithful pays nothing: with the key off the shaders do not even contain
# the code (with_define / TerrainMaterial.defines_for).
#
# The lights age on the GAME clock (Main._vfx_frame's game_dt), like the effect
# nodes whose light they are, so a held game freezes them and a same-tick
# screenshot is reproducible. Each frame the MAX_LIGHTS strongest AT THE CAMERA
# FOCUS survive (|intensity| scaled by a distance falloff from the focus).
#
# Negative intensity is a shadow (a tornado's foot, a swarm).

const MAX_LIGHTS := 8
const MIN_RADIUS := 1.5            # below ~1.5 cells a per-vertex light shows facets
const RELEASE_S := 0.25            # a sustained light's fade once it is killed
const LEASE_S := 0.4               # a tracked light dies this long after its owner stops asking
const GRID := 128.0
const INC_PATH := "res://render/vfx_lights.gdshaderinc"

# Main's manager while the key is on; null otherwise (every static no-ops).
static var shared = null
static var _globals_ready := false
static var _next_id := 1

# The material-side half: one lit Shader per base Shader (and back), so a
# toggle swaps a material's shader in place and both stay compiled/cached.
static var _lit_of := {}          # base shader instance id -> lit Shader
static var _base_of := {}         # lit shader instance id -> base Shader

var enabled := false
var _lights: Array = []           # of Dictionary, see add()
var _last_n := -1                 # what the globals currently say (-1 = never written)
var counters := {"added": 0, "dropped": 0, "peak_live": 0}


# --- the shader side's globals ---------------------------------------------------

static func ensure_globals() -> void:
	if _globals_ready:
		return
	# project.godot declares them; a scene run without it adds its own. Once per
	# process: a second add of a name is an error.
	if not ProjectSettings.has_setting("shader_globals/vfx_n"):
		RenderingServer.global_shader_parameter_add(&"vfx_n",
			RenderingServer.GLOBAL_VAR_TYPE_FLOAT, 0.0)
		for k in range(MAX_LIGHTS):
			RenderingServer.global_shader_parameter_add(StringName("vfx_p%d" % k),
				RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(0, 0, 1, 1))
			RenderingServer.global_shader_parameter_add(StringName("vfx_c%d" % k),
				RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4.ZERO)
	_globals_ready = true


# `sh` with `#define VFX_LIGHTS` injected after its shader_type line (on) or the
# plain original back (off). A shader that already carries other defines
# (model_ascension's ASC_*) keeps them: the define goes in beside them. Cached,
# so a repeat toggle reuses the compiled variant.
static func with_define(sh: Shader, on: bool) -> Shader:
	if sh == null:
		return null
	var id := sh.get_instance_id()
	if not on:
		return _base_of.get(id, sh)
	if _base_of.has(id):
		return sh                          # already a lit variant
	if _lit_of.has(id):
		return _lit_of[id]
	ensure_globals()
	var code: String = sh.code
	var head := "shader_type spatial;"
	var at := code.find(head)
	if at < 0:
		return sh
	at += head.length()
	var lit := Shader.new()
	lit.code = code.substr(0, at) + "\n#define VFX_LIGHTS" + code.substr(at)
	_lit_of[id] = lit
	_base_of[lit.get_instance_id()] = sh
	return lit


# Whether `sh` is a lit variant (a test, the sweep).
static func is_lit(sh: Shader) -> bool:
	return sh != null and _base_of.has(sh.get_instance_id())


# Put `mat` on or off the light field. Returns true if its shader changed.
static func set_material(mat: Material, on: bool) -> bool:
	if not (mat is ShaderMaterial):
		return false
	var sm := mat as ShaderMaterial
	var cur: Shader = sm.shader
	var want := with_define(cur, on)
	if want == cur:
		return false
	sm.shader = want
	return true


# --- the manager ------------------------------------------------------------------

func set_enabled(on: bool) -> void:
	enabled = on
	if on:
		ensure_globals()
	else:
		_lights.clear()
		_write(PackedVector4Array(), PackedVector4Array(), 0)


# A light at grid position (gx, gy) (fractional cells; wrap handled by the
# shader). Intensity ramps 0 -> peak over `attack` s, holds `hold` s, then fades
# smoothly to 0 over `decay` s. decay < 0 = SUSTAINED: it stays at `peak` until
# kill(id) (then fades over RELEASE_S). `flicker` (0..1) modulates the peak with
# a fast irregular beat, as fire does. Returns an id (-1 if the field is off).
func add_light(gx: float, gy: float, colour: Color, radius: float, peak: float,
		attack := 0.03, hold := 0.0, decay := 0.4, height := 1.0, flicker := 0.0) -> int:
	if not enabled or radius <= 0.0 or is_zero_approx(peak):
		return -1
	var id := _next_id
	_next_id += 1
	counters["added"] += 1
	# colour is authored as sRGB, the shader works in linear
	var lin := colour.srgb_to_linear()
	_lights.append({"id": id, "x": gx, "y": gy, "r": maxf(radius, MIN_RADIUS),
		"h": height, "c": Vector3(lin.r, lin.g, lin.b), "peak": peak,
		"attack": maxf(attack, 0.001), "hold": hold, "decay": decay,
		"flicker": flicker, "age": 0.0, "kill_at": -1.0, "lease": -1.0,
		"phase": float(id) * 1.7})
	return id


# A light that FOLLOWS a moving thing (the Angel, a lava bomb): the owner calls
# this every drawn frame. First call (or after the light has died) it makes a
# sustained light under a LEASE; later calls move it, re-aim its radius and peak
# and renew the lease. If the owner is freed or simply stops calling, the lease
# lapses after LEASE_S and the light releases by itself - so a freed node can
# never leave a sustained light burning for ever. Returns the (possibly new) id.
func track_light(id: int, gx: float, gy: float, colour: Color, radius: float, peak: float,
		attack := 0.15, height := 1.0, flicker := 0.0) -> int:
	if not enabled:
		return -1
	if id >= 0:
		for l in _lights:
			if int(l["id"]) == id and float(l["kill_at"]) < 0.0:
				l["x"] = gx
				l["y"] = gy
				l["r"] = maxf(radius, MIN_RADIUS)
				l["peak"] = peak
				l["lease"] = LEASE_S
				return id
	var nid := add_light(gx, gy, colour, radius, peak, attack, 0.0, -1.0, height, flicker)
	if nid >= 0:
		for l in _lights:
			if int(l["id"]) == nid:
				l["lease"] = LEASE_S
				break
	return nid


func move_light(id: int, gx: float, gy: float) -> void:
	for l in _lights:
		if int(l["id"]) == id:
			l["x"] = gx
			l["y"] = gy
			return


func set_peak(id: int, peak: float) -> void:
	for l in _lights:
		if int(l["id"]) == id:
			l["peak"] = peak
			return


func set_radius(id: int, radius: float) -> void:
	for l in _lights:
		if int(l["id"]) == id:
			l["r"] = maxf(radius, MIN_RADIUS)
			return


func kill_light(id: int) -> void:
	for l in _lights:
		if int(l["id"]) == id and float(l["kill_at"]) < 0.0:
			l["kill_at"] = float(l["age"])
			return


# A light's intensity at its current age (before the focus ranking).
static func intensity_of(l: Dictionary) -> float:
	var age: float = l["age"]
	var peak: float = l["peak"]
	var a: float = clampf(age / float(l["attack"]), 0.0, 1.0)
	a = a * a * (3.0 - 2.0 * a)
	var v := peak * a
	var kill: float = l["kill_at"]
	var decay: float = l["decay"]
	if kill >= 0.0:
		var t := clampf((age - kill) / RELEASE_S, 0.0, 1.0)
		v *= 1.0 - t * t * (3.0 - 2.0 * t)
	elif decay >= 0.0:
		var t := clampf((age - float(l["attack"]) - float(l["hold"])) / maxf(decay, 0.001), 0.0, 1.0)
		v *= 1.0 - t * t * (3.0 - 2.0 * t)
	var fl: float = l["flicker"]
	if fl > 0.0:
		var p: float = l["phase"]
		var w := 0.5 + 0.25 * sin(age * 31.0 + p) + 0.25 * sin(age * 53.0 + p * 2.3)
		v *= 1.0 - fl * (1.0 - w)
	return v


static func finished(l: Dictionary) -> bool:
	var age: float = l["age"]
	var kill: float = l["kill_at"]
	if kill >= 0.0:
		return age - kill >= RELEASE_S
	var decay: float = l["decay"]
	if decay < 0.0:
		return false
	return age >= float(l["attack"]) + float(l["hold"]) + decay


# One game-clock step: age, retire, rank by contribution at the focus, write.
func tick(dt: float, focus: Vector2) -> void:
	if not enabled:
		return
	if _lights.is_empty():
		if _last_n != 0:
			_write(PackedVector4Array(), PackedVector4Array(), 0)
		return
	var live: Array = []
	for l in _lights:
		l["age"] = float(l["age"]) + dt
		var lease: float = l["lease"]
		if lease >= 0.0 and float(l["kill_at"]) < 0.0:
			lease -= dt
			l["lease"] = lease
			if lease < 0.0:
				l["kill_at"] = float(l["age"])
		if not finished(l):
			live.append(l)
	_lights = live
	counters["peak_live"] = maxi(int(counters["peak_live"]), live.size())
	var ranked: Array = []
	for l in live:
		var iv := intensity_of(l)
		var dx := wrap_d(float(l["x"]) - focus.x)
		var dy := wrap_d(float(l["y"]) - focus.y)
		var r2: float = float(l["r"]) * float(l["r"])
		var score: float = absf(iv) * r2 / (r2 + dx * dx + dy * dy)
		ranked.append([score, iv, l])
	ranked.sort_custom(func(a, b): return a[0] > b[0])
	if ranked.size() > MAX_LIGHTS:
		counters["dropped"] += ranked.size() - MAX_LIGHTS
	var n := mini(ranked.size(), MAX_LIGHTS)
	var ps := PackedVector4Array()
	var cs := PackedVector4Array()
	for i in range(n):
		var iv: float = ranked[i][1]
		var l: Dictionary = ranked[i][2]
		var c: Vector3 = l["c"]
		ps.append(pack_pos(l))
		cs.append(Vector4(c.x * iv, c.y * iv, c.z * iv, 0.0))
	_write(ps, cs, n)


static func pack_pos(l: Dictionary) -> Vector4:
	return Vector4(float(l["x"]), float(l["y"]), float(l["r"]), float(l["h"]))


static func wrap_d(d: float) -> float:
	return d - GRID * floorf(d / GRID + 0.5)


func _write(ps: PackedVector4Array, cs: PackedVector4Array, n: int) -> void:
	_last_n = n
	if not _globals_ready:
		return
	RenderingServer.global_shader_parameter_set(&"vfx_n", float(n))
	for k in range(MAX_LIGHTS):
		var p := ps[k] if k < ps.size() else Vector4(0, 0, 1, 1)
		var c := cs[k] if k < cs.size() else Vector4.ZERO
		RenderingServer.global_shader_parameter_set(StringName("vfx_p%d" % k), p)
		RenderingServer.global_shader_parameter_set(StringName("vfx_c%d" % k), c)


func live_count() -> int:
	return _lights.size()


# The packed uniform words the shader would read for the current lights - the
# same ranking and packing tick() writes, so a test can pin the contract
# without a renderer. Returns {"n", "p": PackedVector4Array, "c": ...}.
func packed(focus: Vector2) -> Dictionary:
	var ranked: Array = []
	for l in _lights:
		var iv := intensity_of(l)
		var dx := wrap_d(float(l["x"]) - focus.x)
		var dy := wrap_d(float(l["y"]) - focus.y)
		var r2: float = float(l["r"]) * float(l["r"])
		ranked.append([absf(iv) * r2 / (r2 + dx * dx + dy * dy), iv, l])
	ranked.sort_custom(func(a, b): return a[0] > b[0])
	var ps := PackedVector4Array()
	var cs := PackedVector4Array()
	for i in range(mini(ranked.size(), MAX_LIGHTS)):
		var l: Dictionary = ranked[i][2]
		var c: Vector3 = l["c"]
		var iv: float = ranked[i][1]
		ps.append(pack_pos(l))
		cs.append(Vector4(c.x * iv, c.y * iv, c.z * iv, 0.0))
	return {"n": ps.size(), "p": ps, "c": cs}


# --- static call-site helpers (no-ops while the key is off) -----------------------

static func add(gx: float, gy: float, colour: Color, radius: float, peak: float,
		attack := 0.03, hold := 0.0, decay := 0.4, height := 1.0, flicker := 0.0) -> int:
	if shared == null:
		return -1
	return shared.add_light(gx, gy, colour, radius, peak, attack, hold, decay, height, flicker)


static func move(id: int, gx: float, gy: float) -> void:
	if shared != null and id >= 0:
		shared.move_light(id, gx, gy)


static func track(id: int, gx: float, gy: float, colour: Color, radius: float, peak: float,
		attack := 0.15, height := 1.0, flicker := 0.0) -> int:
	if shared == null:
		return -1
	return shared.track_light(id, gx, gy, colour, radius, peak, attack, height, flicker)


static func kill(id: int) -> void:
	if shared != null and id >= 0:
		shared.kill_light(id)


static func peak(id: int, v: float) -> void:
	if shared != null and id >= 0:
		shared.set_peak(id, v)


static func set_radius_of(id: int, r: float) -> void:
	if shared != null and id >= 0:
		shared.set_radius(id, r)


# A world position (flat world: x = grid x, z = -grid y) -> grid cells.
static func grid_of(world_pos: Vector3) -> Vector2:
	return Vector2(fposmod(world_pos.x, GRID), fposmod(-world_pos.z, GRID))
