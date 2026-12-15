shader_type spatial;
// OURS (Ascension look of the Angel of Death; render/AngelVfx.gd). An OVERLAY
// pass (GeometryInstance3D.material_overlay) over the angel's own morph model:
// an additive fresnel rim with a slow shimmer, so the body reads as lit from
// within against any ground. The model and its morph targets are untouched;
// blend shapes are applied before this pass's vertex stage like any other.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float energy = 1.2;
uniform float power = 2.4;
uniform vec3 c_rim : source_color = vec3(0.75, 0.55, 1.0);
uniform vec3 c_hot : source_color = vec3(1.0, 0.45, 0.25);

void fragment() {
	float f = pow(1.0 - clamp(abs(dot(NORMAL, VIEW)), 0.0, 1.0), power);
	float wave = 0.75 + 0.25 * sin(TIME * 3.1 + VERTEX.y * 2.0 + VERTEX.x * 1.3);
	vec3 col = mix(c_rim, c_hot, smoothstep(0.6, 1.0, f));
	ALBEDO = col * f * energy * wave;
	ALPHA = 1.0;
}
