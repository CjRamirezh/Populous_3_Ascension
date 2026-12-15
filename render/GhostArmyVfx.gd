extends RefCounted
#
# THE ASCENSION LOOK OF GHOST ARMY (OURS). Settings.ghost_army_vfx =
#   "original"  the decoded draw: the caster's own ghosts at the engine's
#               85/255 translucent blend (Main.PERSON_FLAG4_ALPHA), the dust of
#               turn 1 and the tribe-tinted sparkle when a ghost is destroyed.
#   "glow"      + a cold halo round each of the caster's own ghosts, a pale flash
#               where the army appears and where a ghost is destroyed.
#   "wisps"     + spectral wisps rising off each ghost and trailing behind it;
#               the army is called down in a column of cold light with a ring of
#               mist running out over the ground; a destroyed ghost bursts into
#               wisps.
#   "spectral"  + a low mist curling round each ghost's feet and a brighter,
#               slowly breathing core, for the strongest read at a distance.
#
# RENDER ONLY. The sim (sim/PersonSpells.gd _ghost_turn) decides when, where
# and how many; this reads the "ghosts" / ghost-destroyed events and the units
# Main already draws. The sprite itself is untouched in every variant: the
# 85/255 blend stays the engine's, and the glow is a separate additive
# attachment (a Sprite3D's modulate cannot brighten — CLAUDE.md).
#
# WHO SEES IT: only the LOCAL player's ghosts carry anything, exactly as only
# they carry the translucent blit in the original (0x50d84f, +0x36 |= 0x40).
# To every other tribe a ghost looks like the real thing — that deception is
# the spell, so an enemy's ghosts get no glow either.

const SummonFx = preload("res://render/SummonFx.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const PopWorld = preload("res://sim/World.gd")

const ORIGINAL := "original"
const GLOW := "glow"
const WISPS := "wisps"
const SPECTRAL := "spectral"
const NODE_NAME := "GhostVfx"

const C_CORE := Color(0.82, 0.93, 1.0)
const C_EDGE := Color(0.30, 0.52, 1.0)

static var _mats := {}          # shared per-variant materials (one draw state)


static func _halo_mat(v: String) -> ShaderMaterial:
	var key := "halo:" + v
	if not _mats.has(key):
		_mats[key] = SummonFx.material("summon_glow", {
			"age": 0.3, "time_rate": 1.0, "c_core": C_CORE, "c_edge": C_EDGE,
			"energy": 0.3 if v == GLOW else (0.38 if v == WISPS else 0.5),
			"swirl": 0.8, "pulse_amt": 0.35 if v == SPECTRAL else 0.12,
			"stretch": 1.35})
	return _mats[key]


static func _wisp_particles() -> GPUParticles3D:
	var pm := SummonFx.process_material(Vector3(0, 1, 0), 25.0, 0.15, 0.4,
			Vector3(0, 0.25, 0),
			[Color(0.75, 0.9, 1.0, 0.0), Color(0.6, 0.8, 1.0, 0.55),
				Color(0.35, 0.55, 1.0, 0.0)], [0.0, 0.3, 1.0], 0.1)
	pm.turbulence_enabled = true
	pm.turbulence_noise_strength = 0.6
	pm.turbulence_noise_scale = 2.0
	pm.turbulence_influence_min = 0.05
	pm.turbulence_influence_max = 0.15
	var p := SummonFx.particles(10, 1.4, pm, 0.13, true)
	return p


static func _mist_particles() -> GPUParticles3D:
	var pm := SummonFx.process_material(Vector3(1, 0, 0), 180.0, 0.05, 0.15,
			Vector3(0, 0.02, 0),
			[Color(0.55, 0.7, 1.0, 0.0), Color(0.5, 0.65, 1.0, 0.22),
				Color(0.4, 0.5, 0.9, 0.0)], [0.0, 0.4, 1.0], 0.18)
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
	pm.emission_ring_axis = Vector3(0, 1, 0)
	pm.emission_ring_radius = 0.2
	pm.emission_ring_inner_radius = 0.05
	pm.emission_ring_height = 0.02
	pm.scale_min = 0.8
	pm.scale_max = 1.3
	return SummonFx.particles(6, 1.8, pm, 0.32, true)


# Bring one ghost's attachment in line with the look in force (called by Main
# every sim tick for each of the local player's ghosts; cheap when unchanged).
static func sync(n: Node3D, v: String) -> void:
	var cur := n.get_node_or_null(NODE_NAME)
	if cur != null and String(cur.get_meta("variant", "")) == v:
		return
	if cur != null:
		n.remove_child(cur)
		cur.queue_free()
	if v == ORIGINAL or v == "":
		return
	var root := Node3D.new()
	root.name = NODE_NAME
	root.set_meta("variant", v)
	# The body's middle: the unit node stands at the feet; a brave is ~0.5 wu.
	var h := 0.45
	var fh = n.get("frame_h")
	var fp = n.get("frame_px")
	if fh != null and fp != null and float(fh) * float(fp) > 0.05:
		h = clampf(float(fh) * float(fp), 0.2, 1.2)
	var halo := SummonFx.billboard(_halo_mat(v), h * (1.25 if v == SPECTRAL else 1.1))
	halo.position = Vector3(0, h * 0.5, 0)
	root.add_child(halo)
	if v == WISPS or v == SPECTRAL:
		var w := _wisp_particles()
		w.position = Vector3(0, h * 0.45, 0)
		root.add_child(w)
		w.emitting = true
	if v == SPECTRAL:
		var m := _mist_particles()
		m.position = Vector3(0, 0.05, 0)
		root.add_child(m)
		m.emitting = true
	n.add_child(root)


static func drop(n: Node3D) -> void:
	if n == null or not is_instance_valid(n):
		return
	var cur := n.get_node_or_null(NODE_NAME)
	if cur != null:
		n.remove_child(cur)
		cur.queue_free()


# The army appears (the think's turn 5, the "ghosts" event). `at` is the target
# cell's seated centre.
static func summon(world, gx: int, gy: int, v: String) -> Node3D:
	var fx = SummonFx.new()
	var gd: Dictionary = SummonFx.ground_disc(world, float(gx), float(gy), 2.2)
	fx.position = gd["centre"]
	# A cold flash where they stand.
	var flash := SummonFx.material("summon_glow", {"c_core": C_CORE, "c_edge": C_EDGE,
		"energy": 1.6 if v != GLOW else 1.1, "seed": 2.0, "fade_in": 0.12})
	fx.add_item(SummonFx.billboard(flash, 1.0), flash, 0.9, 1.0, 2.0, 0.35, 0.55)
	# A pool of light on the ground.
	var pool := SummonFx.material("summon_disc", {"radius": 2.2, "mode": 0.0,
		"energy": 0.9, "c_core": C_CORE, "c_edge": C_EDGE})
	var pmi := MeshInstance3D.new()
	pmi.mesh = gd["mesh"]
	pmi.extra_cull_margin = 40.0
	pmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var pd: Dictionary = fx.add_item(pmi, pool, 1.6, 1.0, 1.0, 0.0, 0.0, 0.0, "prog")
	pd["fixed_scale"] = true
	if v == GLOW:
		return fx
	# The column of light they are called down in.
	var beam := SummonFx.material("summon_beam", {"energy": 1.8, "c_core": C_CORE,
		"c_edge": C_EDGE, "seed": 1.0})
	var bmi := MeshInstance3D.new()
	bmi.mesh = SummonFx.beam_mesh()
	bmi.extra_cull_margin = 40.0
	bmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var bd: Dictionary = fx.add_item(bmi, beam, 1.3, 1.1, 1.6, 0.0, 0.0, 0.0, "prog")
	bd["sy"] = 6.0
	# A ring of mist running out over the ground.
	var ring := SummonFx.material("summon_disc", {"radius": 2.2, "mode": 1.0,
		"energy": 1.4, "c_core": C_CORE, "c_edge": Color(0.55, 0.75, 1.0)})
	var rmi := MeshInstance3D.new()
	rmi.mesh = gd["mesh"]
	rmi.extra_cull_margin = 40.0
	rmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var rd: Dictionary = fx.add_item(rmi, ring, 1.1, 1.0, 1.0, 0.0, 0.0, 0.1, "prog")
	rd["fixed_scale"] = true
	# Wisps boiling up out of the ground.
	var pm := SummonFx.process_material(Vector3(0, 1, 0), 35.0, 0.6, 1.6,
			Vector3(0, 0.3, 0),
			[Color(0.8, 0.92, 1.0, 0.0), Color(0.65, 0.82, 1.0, 0.8),
				Color(0.3, 0.5, 1.0, 0.0)], [0.0, 0.2, 1.0], 0.6)
	pm.turbulence_enabled = true
	pm.turbulence_noise_strength = 1.0
	pm.turbulence_influence_min = 0.05
	pm.turbulence_influence_max = 0.2
	fx.add_particles(SummonFx.particles(48 if v == SPECTRAL else 32, 1.3, pm, 0.2, true), 0.6)
	return fx


# A ghost destroyed (the sim's tribe-coloured sparkle stays; this is extra).
static func vanish(world, fx_: float, fy_: float, v: String) -> Node3D:
	var fx = SummonFx.new()
	var hc: float = GlobeMesh.alt_bilinear(world, fx_, fy_) \
			/ float(PopWorld.MAX_ALT) * GlobeMesh.height_wu()
	fx.position = GlobeMesh.flat_pos(fx_, fy_, hc)
	var flash := SummonFx.material("summon_glow", {"c_core": C_CORE, "c_edge": C_EDGE,
		"energy": 1.3, "seed": 4.0, "fade_in": 0.05})
	fx.add_item(SummonFx.billboard(flash, 0.5), flash, 0.5, 0.6, 1.1, 0.25, 0.4)
	if v == GLOW:
		return fx
	var pm := SummonFx.process_material(Vector3(0, 1, 0), 70.0, 0.3, 1.1,
			Vector3(0, 0.5, 0),
			[Color(0.85, 0.95, 1.0, 0.0), Color(0.65, 0.82, 1.0, 0.85),
				Color(0.3, 0.5, 1.0, 0.0)], [0.0, 0.15, 1.0], 0.15)
	var p := SummonFx.particles(18, 1.0, pm, 0.14, true, true)
	p.position = Vector3(0, 0.25, 0)
	fx.add_particles(p, 0.1)
	return fx
