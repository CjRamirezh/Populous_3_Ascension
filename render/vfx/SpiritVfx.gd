extends Node3D
#
# DEATH AND THE SPIRIT'S ASCENT, the Ascension look (OURS; Settings.death_vfx,
# docs/ascension/README.md "Death and the spirit"). DRAW ONLY: every beat is
# the soul's (sim/Souls.gd, thing type 10, think FUN_005029d0), whose phases
# and timers this reads and never writes:
#
#   phase  turns  the original draws            Ascension ("spirit") draws
#   FALL     4    *_FALL bank                    the 3D body's death clip, squeezed
#   LAY    128    *_LAY bank                       into those 4 turns (0.33 s), then
#                                                  held, lying
#                                                  (last 16 LAY turns: the light
#                                                  gathers; the spirit sits up
#                                                  out of the body)
#   RISE     3    *_RISE bank                    the spirit finishes standing
#   ASCENT  32    last RISE frame frozen at 50%  the spirit rises with the soul's
#                 blend, 40 units a turn           own z (40 units a turn, 1280 in
#                                                  all = 5 wu), fading over the
#                                                  top 40%; the body sinks into
#                                                  the ground
#   WAIT   300    nothing                        nothing
#
# A death in water and every wild man skip to ASCENT (Souls.on_death): there is
# no body to draw (the drowned man sank with his swim clip while alive), and the
# spirit rises from the soul's z - from where the body sank to, under the water,
# so the sea's surface hides it until it breaks through.
#
# What is drawn, all on the GPU, nothing rebuilt per frame:
#   * the BODY - the person's own VAT model, fed back to his unit's UnitModels
#     renderer as a pseudo-unit ({node, subtype, owner, kind, model_bank,
#     model_phase}) by corpse_feed(), so it is the same instance path as a
#     living person (heading, scale, tribe colours, curvature drop);
#   * the SPIRIT ("spirit" only) - the same mesh and VAT on a second MultiMesh
#     per unit with render/vfx/spirit_vat.gdshader: additive, a fresnel rim in
#     the tribe's colour over a faint core, shimmer bands, the feet fading out;
#   * the LIGHT - one quad MultiMesh (render/vfx/spirit_fx.gdshader) holding,
#     per soul, a soft vertical shaft, a pool of light on the ground and
#     MOTES motes spiralling up to the spirit, all animated in the shader.
#
# "light" draws the body and the light without the spectral figure.

const Souls = preload("res://sim/Souls.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const UnitSpriteScene = preload("res://render/UnitSprite.gd")
const Person = preload("res://sim/Person.gd")
const SPIRIT_SHADER = preload("res://render/vfx/spirit_vat.gdshader")
const FX_SHADER = preload("res://render/vfx/spirit_fx.gdshader")
const DeathClips = preload("res://render/vfx/DeathClips.gd")

const CHOICES := ["original", "spirit", "light"]
const STRIDE := 16                 # 12 transform + 4 custom (UnitModels.STRIDE)
const MOTES := 14                  # motes per soul
const FX_PER := 2 + MOTES          # shaft + ground pool + motes

# Timeline, in turns (20 a second), all OURS (by eye) except the soul's phases.
const SPIRIT_LEAD := 16            # the spirit starts leaving this long before LAY ends
const LIGHT_LEAD := 24             # the shaft and pool gather this long before LAY ends
const WET_FADE_IN := 6.0           # a drowned spirit fades in over its first turns
const FADE_TOP := 0.4              # the spirit fades over the top 40% of the ascent
const SINK_DEPTH := 0.35           # the body sinks this many unit heights in the ascent
# The body's death clip is timed to the ORIGINAL's fall: the soul's FALL phase
# (Souls.PHASE_TURNS[FALL] = 4 game turns, 0x5029f9) is when its *_FALL bank
# plays, and LAY starts with the body on the ground. The clip is stretched or
# squeezed to that, whatever its baked fps; DEATH_START skips the first share
# of a clip (a stagger or a wind-up before the drop), 0 = play it from the top.
# (feedback: "5 seconds to collapse" - the old clock converted the clip's seconds
# at 20 turns a second, and a game turn is 83 ms, 12.05 a second.)
const DEATH_START := 0.0

var mode := "original"
var forced_phases := []            # Main's --death-phases: hold each adopted body at one phase
var _adopt_n := 0
var forced_clip := ""              # Main's --death-clip: every body plays this clip
var varied := true                 # Settings.death_clips == "varied" (Main keeps it live)
var _figs := {}                    # renderer instance id -> [mm, mmi, mat, buf, cap, renderer]
var fx_mm: MultiMesh
var fx_mmi: MultiMeshInstance3D
var fx_mat: ShaderMaterial
var _fx_buf := PackedFloat32Array()
var _fx_cap := 0
var spirits_drawn := 0             # spectral figures drawn last frame
var fx_drawn := 0                  # light quads drawn last frame
var _feed := []                    # reused: units + corpses
var debug := false                 # Main's --soul-debug: one SPIRIT_DBG line per soul per frame


static func uses(v: String) -> bool:
	return v == "spirit" or v == "light"


static func draws_figure(v: String) -> bool:
	return v == "spirit"


# Turns since the soul was made, from its phase and timer alone (the sim's
# clock, so a pause or a slow frame cannot move it), plus the turn fraction.
# `start` is the phase the soul began in (FALL on land, ASCENT in water).
static func elapsed_turns(phase: int, timer: int, entering: bool, start: int, frac: float) -> float:
	var e := 0
	for i in range(start, mini(phase, Souls.PHASE_RETURN)):
		e += int(Souls.PHASE_TURNS[i])
	if phase < Souls.PHASE_RETURN and not entering:
		e += int(Souls.PHASE_TURNS[phase]) - timer
	return float(e) + clampf(frac, 0.0, 1.0)


# When, in elapsed turns, a LAND soul's ascent starts and ends.
static func ascent_start_land() -> int:
	return int(Souls.PHASE_TURNS[Souls.PHASE_FALL]) + int(Souls.PHASE_TURNS[Souls.PHASE_LAY]) \
		+ int(Souls.PHASE_TURNS[Souls.PHASE_RISE])


# The spirit's envelope 0..1 at elapsed `e` (land: fades in over the last
# SPIRIT_LEAD LAY turns and RISE; water: over WET_FADE_IN) times the fade over
# the top of the ascent.
static func spirit_alpha(e: float, wet: bool) -> float:
	var a0 := 0.0 if wet else float(ascent_start_land())
	var asc := float(Souls.PHASE_TURNS[Souls.PHASE_ASCENT])
	var a_in: float
	if wet:
		a_in = clampf(e / WET_FADE_IN, 0.0, 1.0)
	else:
		var lead := float(SPIRIT_LEAD + int(Souls.PHASE_TURNS[Souls.PHASE_RISE]))
		a_in = clampf((e - (a0 - lead)) / lead, 0.0, 1.0)
	var p := clampf((e - a0) / asc, 0.0, 1.0)
	var a_out := clampf((1.0 - p) / FADE_TOP, 0.0, 1.0)
	return a_in * a_out


# ------------------------------------------------------------------ adoption

# At the death (Main._person_died, after Souls.on_death made `s`): take the
# soul's drawing from the original sprites. Returns false when no 3D renderer
# draws this person (he keeps the original's soul sprites).
func adopt(s: Dictionary, p: Dictionary, renderers: Array, wet: bool) -> bool:
	var node = s.get("node")
	if node == null or not is_instance_valid(node) or not (node is UnitSpriteScene):
		return false
	var probe := {"subtype": int(p.get("subtype", -1)), "owner": int(p.get("owner", 0)),
		"kind": String(p.get("kind", ""))}
	var r = null
	for c in renderers:
		if c.loaded and not c.stress and c.owns(probe):
			r = c
			break
	if r == null:
		return false
	var sp := node as UnitSpriteScene
	var a := {
		"r": r, "wet": wet, "start": int(s["phase"]),
		"fx": float(p.get("fx", float(s["gx"]))), "fy": float(p.get("fy", float(s["gy"]))),
		"sc": sp.height * float(r.screen_match),
		"hd": _heading(p, r), "owner": clampi(int(s.get("owner", 0)), 0, 3),
		"seed": float(posmod(sp.get_instance_id() * 2654435761, 1000)) / 1000.0,
		"corpse": null, "die_turns": 1.0, "fig": [], "rise": [], "done": false,
	}
	# The spirit's two clips: getting up out of the body (land, when the unit
	# has one) and standing while it rises.
	a["fig"] = _clip(r, "stand")
	a["rise"] = _clip(r, "getup")
	if int(s["phase"]) == Souls.PHASE_FALL:
		var fb := _fall_bank(r, p)
		var dc := ""
		if fb >= 0:
			dc = String((r.table.get("banks", {}) as Dictionary).get(str(fb), {}).get("clip", ""))
		if dc != "" and r.clips.has(dc):
			a["die_turns"] = die_turns()
			# which fall: the cause's clip, or a generic one by the person's own id
			# (DeathClips: a pure function, never the sim's RNG)
			a["pick"] = DeathClips.pick(DeathClips.cause_of(p), DeathClips.id_of(p), r.clips)
			if forced_clip != "" and r.clips.has(forced_clip):
				a["pick"] = forced_clip
			if debug:
				print("DEATH_CLIP cause=%s (%s) id=%d clip=%s" % [DeathClips.cause_of(p),
					String(p.get("death_cause", "")), DeathClips.id_of(p), String(a["pick"])])
			if not forced_phases.is_empty():
				a["fph"] = float(forced_phases[_adopt_n % forced_phases.size()])
				print("DEATH_SHEET i=%d cell=(%d,%d) phase=%.2f clip=%s" % [_adopt_n,
					int(p.get("gx", -1)), int(p.get("gy", -1)), float(a["fph"]), String(a["pick"])])
				_adopt_n += 1
			var c := {"node": node, "subtype": probe["subtype"], "owner": probe["owner"],
				"kind": probe["kind"], "model_bank": fb, "model_phase": 0.0}
			for k in ["px", "py", "drawn", "facing"]:
				if p.has(k):
					c[k] = p[k]
			if String(r.heading_key) != "" and p.has(r.heading_key):
				c[r.heading_key] = p[r.heading_key]
			a["corpse"] = c
	if a["corpse"] == null:
		# no body to draw (drowned, wild, or no death clip): the sprite's art
		# goes too - the spirit is the whole of this soul
		r.forget(node)
		sp.set_art_hidden(true)
	s["asc"] = a
	return true


# Game turns the body's death clip takes: the original's FALL phase.
static func die_turns() -> float:
	return float(Souls.PHASE_TURNS[Souls.PHASE_FALL])


# The bank whose table entry is the unit's death clip: FALL's (row 19 of the
# action table), tribe-banked for the shaman exactly as Main draws her soul.
func _fall_bank(r, p: Dictionary) -> int:
	var banks: Dictionary = r.table.get("banks", {})
	for k in banks:
		var an := String((banks[k] as Dictionary).get("anim", ""))
		if an.ends_with("_FALL"):
			var b := int(k)
			# the shaman's FALL has one bank per tribe (85 + tribe, Main's
			# _soul_tribe_banked); every other unit's is one bank
			if int(p.get("subtype", -1)) == Person.M_PERSON_MEDICINE_MAN and b >= 85 and b <= 88:
				var want := 85 + clampi(int(p.get("owner", 0)), 0, 3)
				if banks.has(str(want)):
					return want
			return b
	return -1


static func _clip(r, name: String) -> Array:
	var c = r.clips.get(name)
	if c == null:
		return []
	return [int(c["row"]), int(c["frames"]), bool(c.get("loop", false))]


static func _heading(p: Dictionary, r) -> Vector2:
	var ang := -1
	if String(r.heading_key) != "" and p.has(r.heading_key):
		ang = int(p[r.heading_key])
	elif p.has("drawn") or p.has("facing"):
		ang = int(p.get("drawn", p.get("facing", 0)))
	if ang < 0:
		return Vector2(0, 1)
	var hr := float(ang & 0x7ff) * PI / 1024.0
	return Vector2(sin(hr), cos(hr))


# Hand every soul back to the original's sprites (the look flipped to
# "original", or the 3D people went off).
func release_all(souls_list: Array, renderers: Array) -> void:
	for s in souls_list:
		var a = s.get("asc")
		if a == null:
			continue
		_release_one(s, a, renderers)
		s.erase("asc")
	spirits_drawn = 0
	fx_drawn = 0
	for k in _figs:
		(_figs[k][0] as MultiMesh).visible_instance_count = 0
	if fx_mm != null:
		fx_mm.visible_instance_count = 0


func _release_one(s: Dictionary, a: Dictionary, renderers: Array) -> void:
	var node = s.get("node")
	if node == null or not is_instance_valid(node):
		return
	for r in renderers:
		r.forget(node)               # also gives the sprite its art back
	# _tick_souls re-places the node from the next frame on.


# ------------------------------------------------------------------ per frame

# Every drawn frame, BEFORE the renderers' update: place the bodies, write the
# spirits and the light, and return what the renderers should draw (`units`,
# plus the bodies while there are any).
func frame(souls_list: Array, world, frac: float, renderers: Array, units: Array) -> Array:
	if not uses(mode):
		release_all(souls_list, renderers)
		return units
	_feed.clear()
	var nfx := 0
	var counts := {}
	var fig_on := draws_figure(mode)
	var any_r = null
	for s in souls_list:
		var a = s.get("asc")
		if a == null:
			continue
		var node = s.get("node")
		if node == null or not is_instance_valid(node):
			continue
		var ph := int(s["phase"])
		if ph >= Souls.PHASE_WAIT:
			if not bool(a["done"]):
				a["done"] = true
				for r in renderers:
					r.forget(node)
				(node as UnitSpriteScene).set_art_hidden(true)
			continue
		var r = a["r"]
		if not is_instance_valid(r) or not r.loaded:
			continue
		any_r = r
		var e := elapsed_turns(ph, int(s["timer"]), bool(s["enter"]), int(a["start"]), frac)
		var wet: bool = a["wet"]
		var sc: float = a["sc"]
		var base := GlobeMesh.cell_pos_f(world, float(a["fx"]), float(a["fy"]))
		var up := GlobeMesh.surf_up(base)
		var a0 := 0.0 if wet else float(ascent_start_land())
		var asc_p := clampf((e - a0) / float(Souls.PHASE_TURNS[Souls.PHASE_ASCENT]), 0.0, 1.0)
		# THE BODY
		var c = a["corpse"]
		if c != null:
			var sink := SINK_DEPTH * sc * asc_p * asc_p
			(node as Node3D).position = base - up * sink
			(node as Node3D).visible = true
			if varied and String(a.get("pick", "")) != "":
				c["model_clip"] = a["pick"]
			else:
				c.erase("model_clip")
			c["model_phase"] = lerpf(DEATH_START, 1.0, clampf(e / float(a["die_turns"]), 0.0, 1.0))
			if a.has("fph"):
				c["model_phase"] = a["fph"]
			_feed.append(c)
		else:
			(node as Node3D).position = base
		# THE SPIRIT: z is the soul's own (ASCENT adds 40 a turn; a drowned
		# soul starts below the surface), eased between turns by frac.
		var z := float(int(s["z"]))
		if ph == Souls.PHASE_ASCENT and not bool(s["enter"]) and asc_p < 1.0:
			z += float(Souls.ASCENT_STEP) * frac
		var lift := Souls.lift_wu(int(round(z)), GlobeMesh.height_wu())
		var alpha := spirit_alpha(e, wet)
		if debug:
			print("SPIRIT_DBG phase=%d timer=%d e=%.2f alpha=%.2f lift=%.3f body=%s" % [
				ph, int(s["timer"]), e, alpha, lift, str(c != null)])
		if fig_on and alpha > 0.002:
			_write_figure(r, a, base + up * lift, e, a0, alpha, counts)
		# THE LIGHT: gathers LIGHT_LEAD turns before the ascent, fades with it
		var l_in := 1.0 if wet else clampf((e - (a0 - float(LIGHT_LEAD))) / float(LIGHT_LEAD), 0.0, 1.0)
		var l_env := l_in * clampf((1.0 - asc_p) / 0.5, 0.0, 1.0)
		if l_env > 0.002:
			nfx = _write_fx(nfx, base, sc, lift, l_env, asc_p, a)
	# close every MultiMesh at its count
	spirits_drawn = 0
	for k in _figs:
		var f: Array = _figs[k]
		var n := int(counts.get(k, 0))
		spirits_drawn += n
		if n > 0:
			(f[0] as MultiMesh).buffer = (f[3] as PackedFloat32Array)
			_push_curve(f[2], (f[5]).mat)
		(f[0] as MultiMesh).visible_instance_count = n
	fx_drawn = nfx
	if fx_mm != null:
		if nfx > 0:
			fx_mm.buffer = _fx_buf
			if any_r != null:
				_push_curve(fx_mat, any_r.mat)
		fx_mm.visible_instance_count = nfx
	if _feed.is_empty():
		return units
	var out := units.duplicate()
	out.append_array(_feed)
	return out


# One spectral figure: the getup clip while it leaves the body, then stand.
func _write_figure(r, a: Dictionary, o: Vector3, e: float, a0: float, alpha: float, counts: Dictionary) -> void:
	var key: int = r.get_instance_id()
	var f = _figs.get(key)
	if f == null:
		f = _make_fig(r)
		_figs[key] = f
	var n := int(counts.get(key, 0))
	if n >= int(f[4]):
		f[4] = maxi(n + 1, maxi(8, int(f[4]) * 2))
		# A packed array is a VALUE: resizing `f[3] as PackedFloat32Array`
		# resized a copy, so a ninth spirit at once wrote past the end (seen
		# when a Blizzard killed a crowd). Resize a local and store it back.
		var grown: PackedFloat32Array = f[3]
		grown.resize(int(f[4]) * STRIDE)
		f[3] = grown
		(f[0] as MultiMesh).instance_count = int(f[4])
	var rows := Vector3.ZERO
	var rise: Array = a["rise"]
	var fig: Array = a["fig"]
	var lead := float(SPIRIT_LEAD + int(Souls.PHASE_TURNS[Souls.PHASE_RISE]))
	if not bool(a["wet"]) and not rise.is_empty() and e < a0:
		rows = _rows(rise, clampf((e - (a0 - lead)) / lead, 0.0, 1.0))
	elif not fig.is_empty():
		# a slow breath of the idle while it floats, from its own seed
		rows = _rows(fig, fposmod(e / 60.0 + float(a["seed"]), 1.0))
	var hd: Vector2 = a["hd"]
	var sc: float = a["sc"] * (1.0 + 0.06 * clampf((e - a0) / 32.0, 0.0, 1.0))
	var buf: PackedFloat32Array = f[3]
	var i := n * STRIDE
	buf[i] = -hd.y * sc
	buf[i + 1] = 0.0
	buf[i + 2] = hd.x * sc
	buf[i + 3] = o.x
	buf[i + 4] = 0.0
	buf[i + 5] = sc
	buf[i + 6] = 0.0
	buf[i + 7] = o.y
	buf[i + 8] = -hd.x * sc
	buf[i + 9] = 0.0
	buf[i + 10] = -hd.y * sc
	buf[i + 11] = o.z
	buf[i + 12] = rows.x
	buf[i + 13] = rows.y
	buf[i + 14] = rows.z
	# tribe in the integer part, the envelope in the fraction
	buf[i + 15] = float(int(a["owner"])) + clampf(alpha, 0.0, 0.998)
	f[3] = buf
	counts[key] = n + 1


static func _rows(c: Array, ph: float) -> Vector3:
	var row: int = c[0]
	var fr: int = c[1]
	var loop: bool = c[2]
	var x := ph * float(fr if loop else fr - 1)
	var ra := int(x)
	var t := x - float(ra)
	var rb: int
	if loop:
		ra = posmod(ra, fr)
		rb = row + (ra + 1) % fr
	else:
		ra = clampi(ra, 0, fr - 1)
		rb = row + mini(ra + 1, fr - 1)
	return Vector3(row + ra, rb, t)


# The light for one soul: [0] the shaft, [1] the pool, [2..] the motes. Each
# instance: origin at the body's ground point, basis X/Z = the unit height,
# basis Y = the spirit's lift + a body height (the shaft's top); custom =
# (kind, envelope, seed, tribe + ascent progress / 2).
func _write_fx(n: int, base: Vector3, sc: float, lift: float, env: float, asc_p: float, a: Dictionary) -> int:
	if fx_mm == null:
		_make_fx()
	if n + FX_PER > _fx_cap:
		_fx_cap = maxi(n + FX_PER, maxi(FX_PER * 4, _fx_cap * 2))
		_fx_buf.resize(_fx_cap * STRIDE)
		fx_mm.instance_count = _fx_cap
	var top := maxf(lift, 0.0) + sc * 1.3
	var seed: float = a["seed"]
	for k in range(FX_PER):
		var i := (n + k) * STRIDE
		_fx_buf[i] = sc
		_fx_buf[i + 1] = 0.0
		_fx_buf[i + 2] = 0.0
		_fx_buf[i + 3] = base.x
		_fx_buf[i + 4] = 0.0
		_fx_buf[i + 5] = top
		_fx_buf[i + 6] = 0.0
		_fx_buf[i + 7] = base.y
		_fx_buf[i + 8] = 0.0
		_fx_buf[i + 9] = 0.0
		_fx_buf[i + 10] = sc
		_fx_buf[i + 11] = base.z
		_fx_buf[i + 12] = float(mini(k, 2))
		_fx_buf[i + 13] = env
		_fx_buf[i + 14] = fposmod(seed + float(k) * 0.6180339, 1.0)
		_fx_buf[i + 15] = float(int(a["owner"])) + asc_p * 0.499
	return n + FX_PER


func _make_fig(r) -> Array:
	var m := ShaderMaterial.new()
	m.shader = SPIRIT_SHADER
	for nm in [&"vat_pos", &"vat_nrm", &"albedo_tex"]:
		var v = r.mat.get_shader_parameter(nm)
		if v != null:
			m.set_shader_parameter(nm, v)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = r.mm.mesh
	mm.instance_count = 8
	mm.visible_instance_count = 0
	var mi := MultiMeshInstance3D.new()
	mi.name = "Spirits_" + String(r.unit)
	mi.multimesh = mm
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = AABB(Vector3(-400, -100, -400), Vector3(800, 300, 800))
	add_child(mi)
	var buf := PackedFloat32Array()
	buf.resize(8 * STRIDE)
	return [mm, mi, m, buf, 8, r]


static func quad_mesh() -> ArrayMesh:
	var v := PackedVector3Array([Vector3(-0.5, 0, 0), Vector3(0.5, 0, 0),
		Vector3(0.5, 1, 0), Vector3(-0.5, 1, 0)])
	var uv := PackedVector2Array([Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), Vector2(0, 0)])
	var idx := PackedInt32Array([0, 2, 1, 0, 3, 2])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


func _make_fx() -> void:
	fx_mat = ShaderMaterial.new()
	fx_mat.shader = FX_SHADER
	fx_mm = MultiMesh.new()
	fx_mm.transform_format = MultiMesh.TRANSFORM_3D
	fx_mm.use_custom_data = true
	fx_mm.mesh = quad_mesh()
	fx_mm.instance_count = 0
	fx_mmi = MultiMeshInstance3D.new()
	fx_mmi.name = "SpiritLight"
	fx_mmi.multimesh = fx_mm
	fx_mmi.material_override = fx_mat
	fx_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	fx_mmi.custom_aabb = AABB(Vector3(-400, -100, -400), Vector3(800, 300, 800))
	add_child(fx_mmi)


# The camera frame the shaders curve by: the renderer's own uniforms
# (UnitModels._push_frame wrote them this frame or last).
static func _push_curve(dst: ShaderMaterial, src: ShaderMaterial) -> void:
	if dst == null or src == null:
		return
	for nm in [&"curve_k", &"curve_focus", &"curve_right_w", &"curve_fwd_w",
			&"curve_sinp", &"curve_cosp"]:
		var v = src.get_shader_parameter(nm)
		if v != null:
			dst.set_shader_parameter(nm, v)
