extends RefCounted
#
# THE ASCENSION LOOK OF HYPNOTISM (OURS). Settings.hypnotism_vfx:
#   "original"  the decoded yellow dizzy stars over the head (Main, 0x46930b)
#   "stars"     four glowing four-point stars orbiting the head with short
#               trails, near ones larger and brighter, so the orbit reads 3D
#   "swirl"     a hypnotic spiral spinning on a disc over the head, yellow
#               arms over violet, a bright eye at its centre
# One AuraLayer (render/vfx/hypnotism_aura.gdshader) carries every hypnotised
# person. Render only: who is hypnotised, for whom and for how long is the
# sim's (+0x10 & 0x4000, +0xac/+0xad). The original has no expiry blink, so
# neither has this.

const AuraLayer = preload("res://render/vfx/AuraLayer.gd")
const SHADER := "res://render/vfx/hypnotism_aura.gdshader"
const C_YELLOW := Color(1.0, 0.86, 0.30)


static func make_layer() -> MultiMeshInstance3D:
	var l: MultiMeshInstance3D = AuraLayer.new()
	# A quad over the head: 0.9 body heights wide, centred at 1.04.
	l.call("setup", load(SHADER), 1.2, 0.9, 1.04)
	return l


static func configure(layer: MultiMeshInstance3D, variant: String) -> void:
	var m: ShaderMaterial = layer.get("mat")
	m.set_shader_parameter("mode", 1.0 if variant == "swirl" else 0.0)
	m.set_shader_parameter("intensity", 1.0)
	m.render_priority = 33
