// OURS (Ascension Earthquake look "rift"; render/vfx/QuakeFireField.gd). The
// sim's burning strip, lit from above the terrain: an additive ember glow over
// every cell the SIM has set burning (burn byte > 128), bright veins in a warped
// Voronoi web so the ground reads as split and glowing rather than tinted, and
// the whole thing flickering on TIME. RENDER ONLY. WHERE and HOW HOT is
// heat_tex (R, one texel per grid cell, uploaded once a game turn); this adds
// only the look, on top of the terrain's own burn rows (cliff0), which stay.
// Mesh: one fixed grid, lifted onto alt_tex in the vertex shader (the quake
// sinks the ground under it), curvature dropped per vertex as lava_flow does.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled,
	world_vertex_coords;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

uniform sampler2D heat_tex : filter_linear, repeat_disable;
uniform sampler2D alt_tex : filter_nearest, repeat_disable;   // R32F, wu
uniform float n_cells = 30.0;
uniform float lift = 0.05;
uniform float glow = 1.0;
uniform float fade = 1.0;

varying vec2 cell;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
vec2 hash2(vec2 p) {
	return fract(sin(vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)))) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float vedge(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 g = vec2(float(x), float(y));
			float d = length(g + hash2(i + g) - f);
			if (d < d1) { d2 = d1; d1 = d; } else if (d < d2) { d2 = d; }
		}
	}
	return d2 - d1;
}
vec2 tuv(vec2 c) {
	return (c + 0.5) / n_cells;
}
float ground_at(vec2 c) {
	int last = int(n_cells) - 1;
	vec2 cl = clamp(c, vec2(0.0), vec2(float(last)));
	ivec2 i0 = ivec2(floor(cl));
	ivec2 i1 = min(i0 + ivec2(1), ivec2(last));
	vec2 f = cl - vec2(i0);
	float a00 = texelFetch(alt_tex, i0, 0).r;
	float a10 = texelFetch(alt_tex, ivec2(i1.x, i0.y), 0).r;
	float a01 = texelFetch(alt_tex, ivec2(i0.x, i1.y), 0).r;
	float a11 = texelFetch(alt_tex, i1, 0).r;
	return mix(mix(a00, a10, f.x), mix(a01, a11, f.x), f.y);
}

void vertex() {
	cell = UV;
	VERTEX.y = ground_at(UV) + lift;
	if (curve_k > 0.0) {
		vec2 d = VERTEX.xz - curve_focus;
		float xv = dot(d, curve_right_w);
		float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * VERTEX.y;
		float drop = curve_k * (xv * xv + zv * zv);
		VERTEX -= drop * vec3(curve_sinp * curve_fwd_w.x, curve_cosp, curve_sinp * curve_fwd_w.y);
	}
}

void fragment() {
	float h = texture(heat_tex, tuv(cell)).r;
	if (h <= 0.01) {
		discard;
	}
	vec2 c = cell;
	vec2 wv = vec2(vnoise(c * 0.8 + TIME * 0.05), vnoise(c * 0.8 + 7.0)) - 0.5;
	float e = vedge(c * 1.9 + wv * 1.6);
	float vein = 1.0 - smoothstep(0.0, 0.26, e);
	float n = vnoise(c * 2.3 + vec2(0.0, -TIME * 0.6));
	float flick = 0.72 + 0.28 * sin(TIME * 6.0 + n * 9.0 + hash(floor(c)) * 6.0);
	float t = clamp(h * (0.55 + 0.7 * n) + vein * 0.35 * h, 0.0, 1.0);
	vec3 col = mix(vec3(0.55, 0.06, 0.01), vec3(1.0, 0.34, 0.05), smoothstep(0.1, 0.5, t));
	col = mix(col, vec3(1.0, 0.72, 0.22), smoothstep(0.5, 0.9, t));
	float lum = (0.22 + 1.5 * vein) * h * flick * glow * fade;
	ALBEDO = pow(col, vec3(2.2)) * lum;
}
