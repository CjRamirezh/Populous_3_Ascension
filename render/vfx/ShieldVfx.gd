extends RefCounted
#
# THE ASCENSION LOOK OF MAGICAL SHIELD (OURS). Settings.shield_vfx:
#   "original"  the decoded three hfx0 rings riding the body (Main, 0x469021)
#   "rings"     the same three rings on the same 16-step orbit, redrawn as
#               glowing tribe-coloured hoops, near half bright, far half dim
#   "flames"    the three rings as soft additive bands of flame: noise licking
#               up off each ring, a hot core, embers shed along the orbit
#   "wards"     the three rings as thin runic bands (dashes and ticks turning
#               round them) inside a faint glow shell with a slow ripple
#   "bubble"    a fresnel sphere round the body with a hex lattice lit by a
#               band sweeping up and down on that orbit
# One AuraLayer (one MultiMesh, render/vfx/shield_aura.gdshader) carries every
# shielded person. Render only: who is shielded and for how long is the sim's
# (+0x14 & 0x8000, +0xa5).

const AuraLayer = preload("res://render/vfx/AuraLayer.gd")
const SHADER := "res://render/vfx/shield_aura.gdshader"
const STATUS_BLINK := 0x10           # the original blinks its last 16 steps


static func make_layer() -> MultiMeshInstance3D:
	var l: MultiMeshInstance3D = AuraLayer.new()
	l.call("setup", load(SHADER), 1.15, 1.40, 0.5)
	return l


static func configure(layer: MultiMeshInstance3D, variant: String) -> void:
	var m: ShaderMaterial = layer.get("mat")
	var modes := {"rings": 0.0, "bubble": 1.0, "flames": 2.0, "wards": 3.0}
	m.set_shader_parameter("mode", float(modes.get(variant, 1.0)))
	m.set_shader_parameter("intensity", 0.85 if variant == "bubble" else 1.0)
	m.render_priority = 33           # over the body, like the original rings


# The expiry cue: where the original blinks in its last 16 steps, this dims
# smoothly toward a third, so the player still sees it running out.
static func fade(turns_left: int) -> float:
	if turns_left >= STATUS_BLINK:
		return 1.0
	return 0.3 + 0.7 * float(maxi(turns_left, 0)) / float(STATUS_BLINK)
