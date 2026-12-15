shader_type spatial;
// OURS (Ascension Lightning look). The strike flash: a camera-facing radial
// burst, white-hot at the centre and blue at the rim, with four faint rays.
// Additive and unlit. `age` runs 0 (birth) .. 1 (gone).
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float time_s = 0.0;
uniform float intensity = 1.0;
uniform float rays = 0.5;
uniform vec3 c_hot : source_color = vec3(1.0, 1.0, 1.0);
uniform vec3 c_rim : source_color = vec3(0.35, 0.50, 1.0);

void vertex() {
	mat4 mv = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1],
			INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
	mv = mv * mat4(vec4(length(MODEL_MATRIX[0].xyz), 0.0, 0.0, 0.0),
			vec4(0.0, length(MODEL_MATRIX[1].xyz), 0.0, 0.0),
			vec4(0.0, 0.0, length(MODEL_MATRIX[2].xyz), 0.0),
			vec4(0.0, 0.0, 0.0, 1.0));
	MODELVIEW_MATRIX = mv;
	MODELVIEW_NORMAL_MATRIX = mat3(mv);
}

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float edge = smoothstep(1.0, 0.7, length(p));
	// The glow's outline wanders (domain warp) and its rays are uneven.
	vec2 wv = vec2(vnoise(p * 2.2 + vec2(time_s * 1.5, 0.0)),
			vnoise(p * 2.2 + vec2(5.3, -time_s * 1.3))) - 0.5;
	p += wv * 0.55;
	float r = length(p);
	float ang = atan(p.y, p.x);
	float ray = pow(abs(cos(ang * 2.0 + 0.4)), 24.0) * rays
			* (0.4 + 1.2 * vnoise(vec2(ang * 3.0, time_s * 6.0)));
	float k = exp(-r * r * 6.0) + exp(-r * 3.0) * 0.25 + ray * exp(-r * 3.5);
	k *= edge;
	float f = 1.0 - age;
	k *= f * f;
	vec3 col = mix(c_rim, c_hot, clamp(exp(-r * r * 9.0) * 1.3, 0.0, 1.0));
	ALBEDO = col * k * intensity;
	ALPHA = 1.0;
}
