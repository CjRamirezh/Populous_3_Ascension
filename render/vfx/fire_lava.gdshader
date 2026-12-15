// OURS (Ascension Volcano look, render/vfx/VolcanoVfx.gd). Flowing lava over the
// cells whose burn byte is in the fire half (>= 128). The mesh is built UNDROPPED
// in world coordinates, one vertex per grid corner and sub-step, its COLOR.r the
// heat ((burn - 128) / 127, bilinear across the cell as the terrain's cliff0
// burn rows are) — this shader drops it with the terrain's curvature uniforms
// (render/vfx/FireKit.gd copy_curve) and draws:
//   * molten lava as a FLOW: a domain-warped field (world space, so no cell
//     grid or tile seam shows), stretched along the downhill direction (away
//     from the crater) and advected along it in two phases so it never
//     stretches; its ridged form is a network of veins that branch and merge,
//     thin when cool and broadening into channels as the heat rises;
//     white-yellow cores, orange, dull red at the edges, in HDR for the bloom;
//   * a CRUST of dark basalt plates on a warped Voronoi (curved, irregular
//     cracks), whose cracks glow only near the melt and in broken runs.
// Alpha-blended: the terrain's own burn colours show at the edges.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled,
	world_vertex_coords;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

uniform float time_s = 0.0;
uniform vec2 centre = vec2(0.0);          // the crater, world xz
uniform float glow = 1.0;                 // overall emissive gain
uniform float fade = 1.0;                 // whole-field opacity (look switch)
uniform vec3 c_hot : source_color = vec3(1.0, 0.86, 0.42);
uniform vec3 c_mid : source_color = vec3(1.0, 0.34, 0.04);
uniform vec3 c_deep : source_color = vec3(0.55, 0.06, 0.01);
uniform vec3 c_crust : source_color = vec3(0.09, 0.06, 0.05);

uniform float cold_fade = 1.0;            // the cooled skin's opacity

varying vec3 wp;
varying float heat;
varying float v_mem;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
vec2 hash2(vec2 p) {
	return fract(sin(vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3))))
			* 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) {
	float a = 0.5;
	float s = 0.0;
	for (int i = 0; i < 4; i++) {
		s += a * vnoise(p);
		p = p * 2.07 + vec2(3.1, 1.7);
		a *= 0.5;
	}
	return s;
}
// Distance to the nearest Voronoi cell EDGE (F2 - F1), for the crust seams.
float voronoi_edge(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 g = vec2(float(x), float(y));
			vec2 o = hash2(i + g);
			float d = length(g + o - f);
			if (d < d1) {
				d2 = d1;
				d1 = d;
			} else if (d < d2) {
				d2 = d;
			}
		}
	}
	return d2 - d1;
}

void vertex() {
	heat = COLOR.r;
	v_mem = COLOR.g;
	if (curve_k > 0.0) {
		vec2 d = VERTEX.xz - curve_focus;
		float xv = dot(d, curve_right_w);
		float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * VERTEX.y;
		float drop = curve_k * (xv * xv + zv * zv);
		VERTEX -= drop * vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
	}
	wp = VERTEX;
}

void fragment() {
	vec2 p = wp.xz;
	vec2 away = p - centre;
	float ra = length(away);
	// Flow direction: away from the crater, i.e. down the cone. Smooth
	// everywhere but the crater itself (a per-triangle slope would put a seam in
	// the advected noise at every triangle edge).
	vec2 dir = away / max(ra, 0.001);
	float h = clamp(heat, 0.0, 1.0);
	// 1. Domain warp in world space: nothing below lines up with the cell grid.
	vec2 wv = vec2(fbm(p * 0.55 + vec2(1.3, 7.1)), fbm(p * 0.55 + vec2(8.2, 2.6))) - 0.5;
	vec2 pw = p + wv * 1.6;
	// 2. Stretch the field ALONG the flow, so features run downhill as channels.
	// Relative to the crater: the projection must be of a SMALL vector, or a
	// tiny turn of `dir` swings it by whole cells (radial streaks).
	vec2 pr = pw - centre;
	vec2 ps = pr - dir * dot(pr, dir) * 0.6;
	// 3. Two-phase advection downhill (~0.3 cells/s), so the melt visibly moves
	//    and never stretches.
	float t = time_s * 0.2;
	float ph0 = fract(t);
	float ph1 = fract(t + 0.5);
	float r0 = fbm(ps * 1.15 - dir * ph0 * 1.4);
	float r1 = fbm(ps * 1.15 - dir * ph1 * 1.4 + vec2(4.3, 1.9));
	float n = mix(r0, r1, abs(ph0 * 2.0 - 1.0));
	// Ridged: 1 on the noise's mid-line, a network of veins that branch and merge.
	// (fbm piles up round 0.5: stretch it first, or everything is a "vein".)
	float nc = clamp((n - 0.5) * 2.6 + 0.5, 0.0, 1.0);
	float ridge = 1.0 - abs(2.0 * nc - 1.0);
	ridge = ridge * ridge * ridge;
	// 4. How much is molten: thin veins when cool, broad channels when hot.
	float melt = smoothstep(0.9 - 0.72 * h * h, 1.0 - 0.3 * h * h, ridge + h * h * 0.1);
	// 5. Molten colour: white-yellow core, orange, dull red at the edges.
	float core = clamp(melt * ridge * (0.45 + 0.65 * h), 0.0, 1.0);
	vec3 molten = mix(c_deep, c_mid, smoothstep(0.1, 0.55, core));
	molten = mix(molten, c_hot, smoothstep(0.7, 1.0, core));
	molten *= 1.0 + 1.0 * h * core;
	// 6. Crust: plates on a WARPED Voronoi, so cracks are irregular and curved,
	//    drifting slowly downhill. A crack glows only where the melt is near and
	//    is broken into runs by noise: no continuous net of lines.
	vec2 cp = (pw + wv * 1.2) * 2.4 - dir * time_s * 0.04;
	float edge = voronoi_edge(cp);
	float crack_w = (0.04 + 0.12 * h) * (0.4 + vnoise(cp * 0.9));
	float crack = (1.0 - smoothstep(0.0, crack_w, edge))
			* smoothstep(0.4, 0.7, vnoise(cp * 0.7 + vec2(3.3, 0.0)))
			* smoothstep(0.05, 0.3, h) * smoothstep(0.15, 0.6, ridge);
	vec3 crust = c_crust * (0.65 + 0.7 * vnoise(cp * 2.3)) * (0.8 + 0.4 * wv.x + 0.2);
	// The crust beside a vein is still hot: a dull red sheen.
	crust += c_deep * 0.55 * smoothstep(0.35, 0.95, ridge) * h;
	vec3 col = mix(crust, molten, melt);
	col = mix(col, mix(c_deep, c_mid, h) * (0.8 + 1.4 * h), crack * (1.0 - melt) * 0.8);
	ALBEDO = col * glow;
	// Burning ground draws by its heat, its rim eaten by the same warped field;
	// ground that HAS burned (COLOR.g, the field's memory) keeps a ragged skin
	// of cooled basalt until cold_fade.
	float body = smoothstep(0.02, 0.22, h + (n - 0.5) * 0.12);
	float skin = clamp(v_mem, 0.0, 1.0) * cold_fade
			* smoothstep(0.35, 0.6, fbm(pw * 0.9) * 0.6 + v_mem * 0.4) * 0.38;
	ALPHA = max(body * mix(0.88, 1.0, 1.0 - melt), skin) * fade;
}
