shader_type spatial;
// OURS (Ascension look of the SUMMONS spells; render/SummonFx.gd). A light or
// mist on the GROUND. The mesh is a disc whose every vertex was seated on the
// terrain (and dropped by the world's curvature) when it was built, as
// blast_ring's is; this shader only decides what is lit. mode 0: a pool of
// light that fades out from the centre; mode 1: a ring that runs outward with
// `prog`; mode 2: a slow churning mist (a band of it, at `ring_r`).
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float prog : hint_range(0.0, 1.0) = 0.0;
uniform float radius = 3.0;
uniform float mode = 0.0;
uniform float energy = 1.0;
uniform float time_s = 0.0;
uniform float ring_r = 0.6;
uniform float seed = 0.0;
uniform vec3 c_core : source_color = vec3(0.70, 0.85, 1.0);
uniform vec3 c_edge : source_color = vec3(0.25, 0.40, 1.0);

varying vec2 lp;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7)) + seed * 3.3) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

void vertex() {
	lp = VERTEX.xz;
}

void fragment() {
	float r = length(lp) / radius;
	float a = 0.0;
	vec3 col = c_core;
	if (mode < 0.5) {
		float fade = sin(clamp(prog, 0.0, 1.0) * 3.14159);
		a = pow(clamp(1.0 - r, 0.0, 1.0), 2.0) * fade;
		col = mix(c_edge, c_core, clamp(1.0 - r * 1.5, 0.0, 1.0));
	} else if (mode < 1.5) {
		float rr = 1.0 - pow(1.0 - prog, 2.4);
		float w = mix(0.16, 0.05, prog);
		a = smoothstep(w, 0.0, abs(r - rr)) * (1.0 - prog * prog);
		col = c_edge;
	} else {
		float ang = atan(lp.y, lp.x);
		float n = vnoise(vec2(ang * 3.0 + time_s * 0.25, r * 6.0 - time_s * 0.4) + seed)
				* vnoise(lp * 1.7 + vec2(time_s * 0.15, -time_s * 0.1));
		float band = smoothstep(0.5, 0.0, abs(r - ring_r)) * smoothstep(1.0, 0.85, r);
		a = band * (0.25 + n * 1.4) * clamp(prog, 0.0, 1.0);
		col = mix(c_edge, c_core, n);
	}
	ALBEDO = col * energy * clamp(a, 0.0, 4.0);
	ALPHA = 1.0;
}
