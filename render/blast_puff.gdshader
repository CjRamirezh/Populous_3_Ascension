shader_type spatial;
// OURS (Ascension Blast look). A smoke puff on a camera-facing quad. toon = 0:
// a soft noisy blob. toon = 1: a cel-shaded ball (two lit bands, a dark outline,
// a wobbly silhouette). Alpha-blended, unlit.
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled;

uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float toon = 0.0;
uniform float seed = 0.0;
uniform float opacity = 0.7;
uniform vec3 c_light : source_color = vec3(0.86, 0.80, 0.72);
uniform vec3 c_dark : source_color = vec3(0.38, 0.33, 0.32);
uniform vec3 c_line : source_color = vec3(0.16, 0.12, 0.14);

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7)) + seed) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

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

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	float fade = 1.0 - age * age;
	if (toon > 0.5) {
		float ang = atan(p.y, p.x);
		float edge = 0.86 + 0.07 * sin(ang * 5.0 + seed * 6.0);
		if (r > edge) {
			discard;
		}
		vec3 nrm = normalize(vec3(p, sqrt(max(0.0, 1.0 - r * r))));
		float l = dot(nrm, normalize(vec3(-0.45, 0.6, 0.65)));
		vec3 col = l > 0.18 ? c_light : c_dark;
		if (r > edge - 0.08) {
			col = c_line;
		}
		ALBEDO = col;
		ALPHA = fade;
	} else {
		float n = vnoise(p * 3.0 + vec2(seed * 7.0, 0.0));
		float a = smoothstep(1.0, 0.15, r + (n - 0.5) * 0.5);
		ALBEDO = mix(c_dark, c_light, 0.5 + 0.5 * (1.0 - r));
		ALPHA = a * opacity * fade;
	}
}
