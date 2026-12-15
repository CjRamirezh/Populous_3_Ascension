extends RefCounted
#
# THE ASCENSION LOOK OF INVISIBILITY (OURS). Settings.invisibility_vfx:
#   "original"  the decoded draw: the owner sees his own invisible people at
#               the 85/255 translucent blend, nobody else sees them at all
#   "shimmer"   the owner's view: a faint figure (alpha SHIMMER_ALPHA) inside
#               a pane of refracting air, rippling like heat haze, cool edge
#   "cloak"     fainter still, the air bends harder, the colour channels part
#               at the edge and glints crawl over the figure
# Who may see an invisible person is NOT a look: enemies' invisible people stay
# undrawn in every variant, as in the original (0x41dee7), and the owner's
# end-of-spell flicker (0x4d3bc0) still shows the solid figure on its "off"
# beats — this only changes how the "on" beats look.
# One AuraLayer (render/vfx/invisibility_aura.gdshader, screen-texture
# refraction) carries every visible invisible person. Render only.

const AuraLayer = preload("res://render/vfx/AuraLayer.gd")
const SHADER := "res://render/vfx/invisibility_aura.gdshader"
const SHIMMER_ALPHA := 0.35
const CLOAK_ALPHA := 0.18


static func make_layer() -> MultiMeshInstance3D:
	var l: MultiMeshInstance3D = AuraLayer.new()
	l.call("setup", load(SHADER), 0.85, 1.25, 0.5)
	return l


static func configure(layer: MultiMeshInstance3D, variant: String) -> void:
	var m: ShaderMaterial = layer.get("mat")
	m.set_shader_parameter("mode", 1.0 if variant == "cloak" else 0.0)
	m.set_shader_parameter("pull", 0.0)
	# BEFORE the body (its elements are priorities 0..n): the refraction
	# samples the opaque scene, and the faint sprite then draws over it.
	m.render_priority = -2


# The sprite's alpha on a ghosted beat.
static func body_alpha(variant: String) -> float:
	return CLOAK_ALPHA if variant == "cloak" else SHIMMER_ALPHA
