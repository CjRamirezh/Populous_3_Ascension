extends RefCounted
#
# THE ASCENSION LOOK OF THE ANGEL OF DEATH (OURS). Settings.angel_vfx =
#   "original"   the decoded draw: the morph model (obj107 cruise / obj100 dive)
#                and the arrival sparkles, fire breath and vanish dust.
#   "glow"       + an ethereal rim light on the model (an additive fresnel
#                OVERLAY pass over the model's own surfaces) and a faint violet
#                halo, so the creature reads as lit from within.
#   "shroud"     + a dark smoke aura that churns round the body and a trail of
#                smoke it sheds as it flies; it arrives out of a dark vortex.
#   "harbinger"  both, plus embers smouldering in the trail and the vortex.
#
# RENDER ONLY. Angel.gd flies it, picks its victims and throws them; Main's
# _angel_draw seats the body. This hangs pieces off that body (Main._angel_fx
# holder) and reads nothing else. The trail is world-space particles, so it
# stays where it was shed.

const SummonFx = preload("res://render/SummonFx.gd")
const VfxLights = preload("res://render/VfxLights.gd")

const ORIGINAL := "original"
const GLOW := "glow"
const SHROUD := "shroud"
const HARBINGER := "harbinger"
const NODE_NAME := "AngelVfx"

const C_RIM := Color(0.78, 0.58, 1.0)
const C_HOT := Color(1.0, 0.42, 0.22)
const C_SMOKE_L := Color(0.26, 0.17, 0.30)
const C_SMOKE_D := Color(0.03, 0.01, 0.05)

static var _rim_mat: ShaderMaterial = null


static func _rim() -> ShaderMaterial:
	if _rim_mat == null:
		_rim_mat = SummonFx.material("angel_rim", {"energy": 0.55, "power": 3.6,
			"c_rim": C_RIM, "c_hot": C_HOT})
	return _rim_mat


# The body's box in HOLDER space: the drawn mesh's AABB through its node
# transform (a Meshy creature carries a scale). Models are anchored at their
# LOWEST point (ModelLoader._origin_scale: lo.y), so the holder origin is the
# angel's underside - centring the look there drew the aura and the smoke
# trail below the body, "a bit off away from the angel".
static func body_box(fx: Dictionary) -> AABB:
	for k in ["cruise", "dive"]:
		if fx.has(k) and is_instance_valid(fx[k]):
			var mi: MeshInstance3D = fx[k]
			if mi.mesh != null:
				return mi.transform * mi.mesh.get_aabb()
	return AABB()


static func size_of(fx: Dictionary) -> float:
	var bb := body_box(fx)
	if bb.size == Vector3.ZERO:
		return 2.0
	return maxf(0.5, bb.size.length() * 0.5)


# Bring one angel's pieces in line with the look in force (every drawn frame of
# _angel_draw; cheap when unchanged).
static func sync(fx: Dictionary, v: String) -> void:
	if String(fx.get("vfx_variant", ORIGINAL)) == v:
		return
	fx["vfx_variant"] = v
	var holder: Node3D = fx.get("holder")
	if holder == null or not is_instance_valid(holder):
		return
	var cur := holder.get_node_or_null(NODE_NAME)
	if cur != null:
		holder.remove_child(cur)
		cur.queue_free()
	var rim := v == GLOW or v == HARBINGER
	for k in ["cruise", "dive"]:
		if fx.has(k) and is_instance_valid(fx[k]):
			(fx[k] as GeometryInstance3D).material_overlay = _rim() if rim else null
	if v == ORIGINAL or v == "":
		return
	var r := size_of(fx)
	var root := Node3D.new()
	root.name = NODE_NAME
	root.position = body_box(fx).get_center()      # the body's middle, not its underside
	holder.add_child(root)
	if rim:
		var halo := SummonFx.material("summon_glow", {"age": 0.3, "time_rate": 1.0,
			"energy": 0.35, "c_core": Color(0.9, 0.75, 1.0), "c_edge": Color(0.45, 0.2, 0.8),
			"swirl": 0.4, "pulse_amt": 0.3, "seed": 1.7})
		root.add_child(SummonFx.billboard(halo, r * 2.0))
	if v == SHROUD or v == HARBINGER:
		var aura := SummonFx.material("summon_smoke", {"age": 0.3, "time_rate": 1.0,
			"opacity": 0.95, "hollow": 0.3, "c_light": C_SMOKE_L, "c_dark": C_SMOKE_D,
			"swirl": 0.35, "ember": 0.25 if v == HARBINGER else 0.0, "seed": 3.0})
		root.add_child(SummonFx.billboard(aura, r * 2.4))
		# The trail: dark smoke shed into the world as it flies.
		var pm := SummonFx.process_material(Vector3(0, 1, 0), 180.0, 0.05, 0.35,
				Vector3(0, 0.15, 0),
				[Color(0.12, 0.07, 0.15, 0.0), Color(0.09, 0.05, 0.12, 0.5),
					Color(0.05, 0.03, 0.07, 0.0)], [0.0, 0.2, 1.0], r * 0.35)
		pm.scale_curve = SummonFx.curve([Vector2(0, 0.5), Vector2(0.3, 1.0), Vector2(1, 1.6)])
		var trail := SummonFx.particles(60, 1.8, pm, r * 0.5, false)
		root.add_child(trail)
		trail.emitting = true
	if v == HARBINGER:
		var pe := SummonFx.process_material(Vector3(0, 1, 0), 180.0, 0.1, 0.6,
				Vector3(0, 0.4, 0),
				[Color(1.0, 0.85, 0.5, 0.0), Color(1.0, 0.45, 0.12, 1.0),
					Color(0.6, 0.08, 0.02, 0.0)], [0.0, 0.15, 1.0], r * 0.3)
		var embers := SummonFx.particles(50, 1.4, pe, 0.09, true)
		root.add_child(embers)
		embers.emitting = true


# OURS (vfx_lights): the Angel as a moving light. A violet pool of light under the
# body that follows it (stronger and tighter in the dive, when it is nearest the
# ground) and a flicker of its own; called every drawn frame from Main._angel_draw
# with the body's grid point. A tracked light, so it lapses by itself once the
# angel is gone. Returns the light's id (-1 while the field is off).
static func fly_light(id: int, gx: float, gy: float, size: float, dive: bool) -> int:
	return VfxLights.track(id, gx, gy, Color(0.62, 0.35, 1.0), 5.0 + size * 1.6,
		2.8 if dive else 2.0, 0.4, 1.8, 0.2)


# OURS (vfx_lights): the fire breath's light, one tracked light per flame run.
# `t` is the run's life fraction (0..1): it brightens fast, thins with the flame.
static func breath_light(id: int, gx: float, gy: float, t: float) -> int:
	return VfxLights.track(id, gx, gy, Color(1.0, 0.5, 0.16), 3.2,
		1.5 * (1.0 - 0.6 * clampf(t, 0.0, 1.0)), 0.05, 1.2, 0.35)


# The angel arrives ("angel_new"): a dark vortex tears open where it appears.
static func summon(at: Vector3, size: float, v: String) -> Node3D:
	var fx = SummonFx.new()
	fx.position = at
	# OURS: the vortex tears open with a violet light over the ground round it.
	var ag := VfxLights.grid_of(at)
	VfxLights.add(ag.x, ag.y, Color(0.62, 0.35, 1.0), 4.0 + size * 2.0, 2.4,
		0.05, 0.1, 1.2, 1.5, 0.2)
	var flash := SummonFx.material("summon_glow", {"energy": 1.4, "c_core": Color(0.95, 0.8, 1.0),
		"c_edge": Color(0.5, 0.15, 0.9), "seed": 6.0, "fade_in": 0.06})
	fx.add_item(SummonFx.billboard(flash, 1.0), flash, 0.7, size * 1.0, size * 2.6)
	if v == GLOW:
		var ring := SummonFx.material("summon_glow", {"energy": 1.2, "shape": 1.0,
			"c_core": Color(0.95, 0.85, 1.0), "c_edge": C_RIM, "seed": 2.0, "fade_in": 0.02})
		fx.add_item(SummonFx.billboard(ring, 1.0), ring, 0.8, size * 0.8, size * 3.2)
		return fx
	var vortex := SummonFx.material("summon_smoke", {"opacity": 0.85, "swirl": 1.6,
		"c_light": C_SMOKE_L, "c_dark": C_SMOKE_D, "ember": 0.9 if v == HARBINGER else 0.0,
		"seed": 9.0, "fade_in": 0.15, "hollow": 0.2})
	fx.add_item(SummonFx.billboard(vortex, 1.0), vortex, 2.0, size * 1.2, size * 3.0)
	var pm := SummonFx.process_material(Vector3(0, 1, 0), 180.0, 1.0, 3.0,
			Vector3(0, -0.6, 0),
			[Color(0.12, 0.06, 0.14, 0.0), Color(0.10, 0.05, 0.12, 0.7),
				Color(0.04, 0.02, 0.05, 0.0)], [0.0, 0.15, 1.0], size * 0.4)
	pm.scale_curve = SummonFx.curve([Vector2(0, 0.6), Vector2(0.3, 1.0), Vector2(1, 1.8)])
	fx.add_particles(SummonFx.particles(40, 1.8, pm, size * 0.6, false, true), 0.1)
	if v == HARBINGER:
		var pe := SummonFx.process_material(Vector3(0, 1, 0), 180.0, 1.5, 4.0,
				Vector3(0, -1.5, 0),
				[Color(1.0, 0.9, 0.6, 0.0), Color(1.0, 0.45, 0.12, 1.0),
					Color(0.5, 0.06, 0.02, 0.0)], [0.0, 0.1, 1.0], size * 0.3)
		fx.add_particles(SummonFx.particles(60, 1.3, pe, 0.12, true, true), 0.1)
	return fx
