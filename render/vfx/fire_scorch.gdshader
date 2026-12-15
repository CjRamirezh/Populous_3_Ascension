// OURS (Ascension Firestorm look, render/vfx/FirestormVfx.gd). The scorch a
// meteor leaves: a charred, ragged-edged patch on a seated disc (UV = offset in
// cells), with embers in it that glow and die out first. Alpha-blended; dropped
// with the terrain's curvature uniforms. It is a mark only: the sim's flame and
// its scorch logic are untouched.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled,
	world_vertex_coords;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float radius = 0.8;
uniform float seed = 0.0;
uniform float time_s = 0.0;
uniform vec3 c_char : source_color = vec3(0.06, 0.045, 0.035);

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
	if (curve_k > 0.0) {
		vec2 d = VERTEX.xz - curve_focus;
		float xv = dot(d, curve_right_w);
		float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * VERTEX.y;
		float drop = curve_k * (xv * xv + zv * zv);
		VERTEX -= drop * vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
	}
}

void fragment() {
	vec2 p = UV / radius;
	// The outline is not a circle: the radius is read through a domain warp
	// and the burn is lobed by angle-free noise, so every scorch has its own
	// splash shape (seeded) with spatters thrown past the edge.
	vec2 wv = vec2(vnoise(p * 1.7 + vec2(seed, 0.0)), vnoise(p * 1.7 + vec2(0.0, seed + 4.1))) - 0.5;
	vec2 q = p + wv * 0.75;
	float r = length(q);
	float n = vnoise(q * 3.0) * 0.65 + vnoise(q * 7.0) * 0.35;
	float body = 1.0 - smoothstep(0.35, 0.95, r + (n - 0.5) * 0.7);
	// Spatter: dark flecks just outside the body.
	float fleck = smoothstep(0.72, 0.85, vnoise(p * 6.0 + vec2(seed * 2.3, 1.7)))
			* (1.0 - smoothstep(0.7, 1.05, r)) * smoothstep(0.45, 0.7, r);
	float fade = 1.0 - smoothstep(0.55, 1.0, age);
	// Embers: specks in the burnt middle, flickering, gone by half its life.
	float speck = smoothstep(0.80, 0.95, vnoise(p * 9.0 + vec2(seed * 3.0, 0.0)));
	float live = (1.0 - smoothstep(0.0, 0.5, age)) * body
			* (0.6 + 0.4 * vnoise(p * 5.0 + vec2(time_s * 3.0, 0.0)));
	float ember = speck * live;
	vec3 col = mix(c_char * (0.7 + 0.6 * n), vec3(1.0, 0.45, 0.08) * 3.0, ember);
	// A hot fringe fresh off the impact: broken into licks along the warped
	// edge, not a ring.
	float fringe = exp(-pow((r - 0.5) / 0.2, 2.0))
			* smoothstep(0.35, 0.75, vnoise(q * 4.5 + vec2(time_s * 2.0, seed)))
			* (1.0 - smoothstep(0.0, 0.15, age));
	col += vec3(1.0, 0.5, 0.12) * fringe * 2.0;
	ALBEDO = col;
	ALPHA = clamp(max(body * 0.78, fleck * 0.6) + ember + fringe * 0.5, 0.0, 1.0) * fade
			* (1.0 - smoothstep(1.15, 1.38, length(p)));
}
