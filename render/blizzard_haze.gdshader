// THE BLIZZARD's WHITEOUT (OURS; render/BlizzardFx.gd). A few stacked discs
// over the storm, each lifted a fixed height above the GROUND under it (the
// height texture BlizzardFx fills), drawn unshaded and alpha-blended: seen
// through several layers at once the area reads as a pale grey-blue haze that
// thickens toward the middle and frays at the rim, with wind-blown streaks of
// denser snow scrolling through it. The original's curvature drop is applied
// per vertex, as every storm layer does.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

uniform float r_area = 8.0;
uniform float lift = 0.6;            // wu above the ground
uniform float opacity = 0.16;
uniform float strength = 1.0;
uniform float age = 0.0;             // the storm's age in seconds
uniform vec2 wind = vec2(1.0, 0.0);
uniform float seed = 0.0;
uniform vec4 col : source_color = vec4(0.84, 0.88, 0.94, 1.0);
uniform sampler2D hmap : filter_linear, repeat_disable;
uniform vec2 hmap_origin = vec2(-10.0);
uniform float hmap_n = 21.0;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

varying vec2 v_g;

float ground(vec2 g) {
	return texture(hmap, (g - hmap_origin + 0.5) / hmap_n).r;
}

vec3 dropped(vec3 w) {
	if (curve_k <= 0.0) return w;
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	float dr = curve_k * (xv * xv + zv * zv);
	return w - dr * vec3(curve_sinp * curve_fwd_w.x, curve_cosp, curve_sinp * curve_fwd_w.y);
}

float hash(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x),
		mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), f.x), f.y);
}

void vertex() {
	// VERTEX.xz is the disc in local wu: g = (x, -z).
	vec2 g = vec2(VERTEX.x, -VERTEX.z);
	v_g = g;
	VERTEX.y = ground(g) + lift;
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	w = dropped(w);
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(w, 1.0);
}

void fragment() {
	float r = length(v_g);
	float fall = 1.0 - smoothstep(r_area * 0.45, r_area * 1.08, r);
	// Streaks along the wind: noise stretched along it, scrolled downwind.
	vec2 side = vec2(-wind.y, wind.x);
	vec2 q = vec2(dot(v_g, wind) * 0.35, dot(v_g, side) * 1.4) - vec2(age * 1.3, 0.0) + seed * 7.0;
	float n = vnoise(q) * 0.6 + vnoise(q * 2.3 + 11.0) * 0.4;
	float fray = vnoise(v_g * 0.45 + seed * 3.0 + age * 0.05);
	float a = opacity * strength * fall * (0.55 + 0.9 * n) * smoothstep(0.0, 0.35, fall + fray * 0.4 - 0.2);
	ALBEDO = col.rgb * (0.92 + 0.12 * n);
	ALPHA = clamp(a, 0.0, 1.0);
}
