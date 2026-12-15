extends RefCounted
#
# THE ASCENSION LOOK OF BLOODLUST (OURS). Settings.bloodlust_vfx:
#   "original"  the decoded red flame sprite over the head (Main, 0x4691f4)
#   "pulse"     a heartbeat: a red glow hugging the body and a pool of red
#               light at the feet throbbing lub-dub, a ring thrown off each beat
#   "rage"      the pulse plus flame licking up the whole figure and embers
# One AuraLayer (render/vfx/bloodlust_aura.gdshader) carries every lusted
# person. Render only: who is lusted, the doubled speed and damage are the
# sim's (+0x14 & 0x80000, +0xb1).

const AuraLayer = preload("res://render/vfx/AuraLayer.gd")
const SHADER := "res://render/vfx/bloodlust_aura.gdshader"
const STATUS_BLINK := 0x10


static func make_layer() -> MultiMeshInstance3D:
	var l: MultiMeshInstance3D = AuraLayer.new()
	l.call("setup", load(SHADER), 1.1, 1.4, 0.55)
	return l


static func configure(layer: MultiMeshInstance3D, variant: String) -> void:
	var m: ShaderMaterial = layer.get("mat")
	m.set_shader_parameter("mode", 1.0 if variant == "rage" else 0.0)
	m.set_shader_parameter("intensity", 0.88)   # was 1.2: about 27% less
	# Over the body, like the original's flame: the figure itself glows red.
	m.render_priority = 33


static func fade(turns_left: int) -> float:
	if turns_left >= STATUS_BLINK:
		return 1.0
	return 0.3 + 0.7 * float(maxi(turns_left, 0)) / float(STATUS_BLINK)
