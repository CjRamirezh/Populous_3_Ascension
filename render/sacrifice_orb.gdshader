shader_type spatial;
// OURS (the Ascension spell Sacrifice). The blast's energy ball: a SOLID sphere
// of light, hot (pale blue-white) at its middle where the surface faces the
// viewer and saturated blue-violet at its limb, so it reads as a glowing 3D body
// that swells and thins away, not a ring or a dome. `prog` runs 0..1.
render_mode unshaded, blend_add, depth_draw_never, cull_back, fog_disabled;

uniform float prog = 0.0;
uniform float amount = 1.0;
uniform vec3 col_core : source_color = vec3(0.40, 0.55, 1.0);
uniform vec3 col_limb : source_color = vec3(0.40, 0.25, 1.0);

void fragment() {
	float facing = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
	float core = pow(facing, 2.2);
	float limb = pow(1.0 - facing, 1.6);
	vec3 c = col_core * core * 1.2 + col_limb * limb * 0.9;
	c += vec3(1.0) * pow(facing, 12.0) * 0.25 * (1.0 - prog);    // a white-hot heart that cools
	float fade = pow(1.0 - prog, 1.4);
	ALBEDO = c * fade * amount;
	ALPHA = 1.0;
}
