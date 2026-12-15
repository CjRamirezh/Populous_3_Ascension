// OURS (Ascension Volcano look "flow"; render/vfx/LavaFlowField.gd builds the
// mesh and the two per-turn textures, render/vfx/VolcanoVfx.gd drives it).
//
// A liquid lava surface over the cells the SIM has set burning. Everything about
// WHERE and HOW HOT comes from heat_tex (one texel per grid cell, uploaded once a
// game turn); everything about which WAY it runs comes from flow_tex (the sim's
// downhill rule, its length the slope). This shader adds only the look:
//   * FLOW-MAP ADVECTION: the surface pattern is sampled twice, each copy
//     pushed down the local flow vector by a phase that runs 0..1 and resets,
//     half a cycle apart, and cross-faded so neither reset shows. Fast on steep
//     cells, still in a pit (vector 0), slowing as the heat falls.
//   * molten colour by local temperature: white-yellow core, orange, dull red;
//     ropy folds in the skin (pahoehoe), in HDR so the scene's bloom picks it up;
//   * as the burn decays, crust plates (warped Voronoi) take over, their cracks
//     narrowing and dimming with the heat;
//   * the FRONT: heat = min(mix(prev, cur, turn_frac), cur) — it creeps toward
//     this turn's state and never past it — with a glowing lip where hot lava
//     stands behind a thin edge, and the surface lifted a little by the heat so
//     the edge bulges.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled,
	world_vertex_coords;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

uniform sampler2D heat_tex : filter_linear, repeat_disable;
uniform sampler2D flow_tex : filter_linear, repeat_disable;
uniform sampler2D alt_tex : filter_nearest, repeat_disable;   // R32F, wu
uniform float lift = 0.03;                // wu above the ground
uniform float n_cells = 34.0;
uniform float turn_frac = 0.0;
uniform float time_s = 0.0;
uniform float glow = 1.0;
uniform float fade = 1.0;
uniform float bulge = 0.08;               // wu the surface rises at full heat
uniform float flow_len = 1.5;             // wu travelled per advection cycle at speed 1
uniform float flow_rate = 0.4;            // advection cycles per second
uniform vec3 c_hot : source_color = vec3(1.0, 0.9, 0.55);
uniform vec3 c_yel : source_color = vec3(1.0, 0.62, 0.12);
uniform vec3 c_mid : source_color = vec3(0.95, 0.28, 0.03);
uniform vec3 c_deep : source_color = vec3(0.45, 0.05, 0.01);
uniform vec3 c_crust : source_color = vec3(0.085, 0.06, 0.05);

varying vec3 wp;
varying vec2 cell;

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
float fbm3(vec2 p) {
	float a = 0.5;
	float s = 0.0;
	for (int i = 0; i < 3; i++) {
		s += a * vnoise(p);
		p = p * 2.07 + vec2(3.1, 1.7);
		a *= 0.5;
	}
	return s / 0.875;
}
float voronoi_edge(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 g = vec2(float(x), float(y));
			float d = length(g + hash2(i + g) - f);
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

// The drawn heat: toward this turn's value, never above it.
float front_heat(vec4 ht) {
	return min(mix(ht.g, ht.r, turn_frac), ht.r);
}

vec2 tuv(vec2 c) {
	return (c + 0.5) / n_cells;
}

// One advected copy of the surface: x the melt field, y the ropy folds,
// z fine grain, w the crust's plate edges.
vec4 surf(vec2 q) {
	vec2 wv = vec2(fbm3(q * 0.6 + vec2(1.3, 7.1)), fbm3(q * 0.6 + vec2(8.2, 2.6))) - 0.5;
	vec2 qw = q + wv * 1.5;
	float nbig = fbm3(qw * 0.85);
	float rope = 0.5 + 0.5 * sin(fbm3(qw * 1.6 + vec2(3.0, 9.0)) * 30.0);
	float fine = vnoise(qw * 6.5);
	float edge = voronoi_edge(qw * 2.3 + wv * 1.2);
	return vec4(nbig, rope, fine, edge);
}

vec3 ramp(float t) {
	vec3 c = mix(c_deep, c_mid, smoothstep(0.08, 0.4, t));
	c = mix(c, c_yel, smoothstep(0.4, 0.72, t));
	return mix(c, c_hot, smoothstep(0.78, 1.0, t));
}

// The ground height under a point of the region, bilinear between corners
// (the mesh is a fixed grid; the flow moves the ground under it every turn).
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
	float h = front_heat(textureLod(heat_tex, tuv(UV), 0.0));
	VERTEX.y = ground_at(UV) + lift + bulge * smoothstep(0.0, 0.35, h);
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
	vec2 c = cell;
	vec4 ht = texture(heat_tex, tuv(c));
	// Nothing has lit any corner here (not burning, no skin): draw nothing,
	// before paying for the surface.
	if (ht.r <= 0.0 && ht.b <= 0.0) {
		discard;
	}
	float h = front_heat(ht);
	vec4 fl = texture(flow_tex, tuv(c));
	vec2 fg = (fl.rg * 255.0 - 127.5) / 127.0;       // grid units
	vec2 fw = vec2(fg.x, -fg.y);                        // world xz (grid y -> -Z)
	float spd = fl.b;
	// Cooling slows it; a pit (fw 0) only churns.
	vec2 v = fw * smoothstep(0.04, 0.5, h);
	vec2 p = wp.xz;
	float t = time_s * flow_rate;
	float ph0 = fract(t);
	float ph1 = fract(t + 0.5);
	float w1 = abs(ph0 * 2.0 - 1.0);
	vec4 s = mix(surf(p - v * ph0 * flow_len),
			surf(p - v * ph1 * flow_len + vec2(5.3, 2.9)), w1);
	// Molten fraction: nearly all of it when hot, veins when cooling.
	// (Real flows are mostly crust; the hot colours show on the fast channel
	// centres and through the gaps between plates.)
	// hh: the heat as the surface shows it — saturating early, so a one-cell
	// streak (bilinear heat that peaks only on its centre line) still runs bright.
	float hh = smoothstep(0.0, 0.55, h);
	float thr = 0.75 - 0.25 * hh - 0.1 * spd * hh;
	float melt = smoothstep(thr - 0.07, thr + 0.07, s.x + (s.z - 0.5) * 0.08);
	// Local temperature: hotter on the fast channel centre and at the heat peak.
	float T = clamp(hh * (0.55 + 0.7 * (s.x - 0.5)) + 0.28 * spd * hh, 0.0, 1.0);
	vec3 mol = ramp(T) * mix(0.66, 1.1, s.y) * (0.92 + 0.16 * s.z);
	mol *= 1.0 + 1.1 * T * T;                           // HDR for the bloom
	// Crust: dark plates; cracks glow while hot and close as it cools.
	float cw = (0.025 + 0.11 * hh) * (0.6 + 0.8 * s.z);
	float crack = (1.0 - smoothstep(0.0, cw, s.w)) * smoothstep(0.02, 0.2, h);
	vec3 crust = c_crust * (0.7 + 0.6 * s.z) + c_deep * (0.25 * smoothstep(0.0, 0.4, h) + 0.35 * hh * hh);
	crust = mix(crust, ramp(hh * 0.75) * (1.0 + hh), crack);
	vec3 col = mix(crust, mol, melt);
	// The edge: where the heat field falls through a noisy threshold (so the
	// rim is ragged, not the cell grid), never outside the burning corners.
	float e = h - 0.11 - (s.x - 0.5) * 0.3;
	// The lip: the toe of the flow glows where hot lava stands just upstream,
	// broken into lobes.
	vec4 hu = texture(heat_tex, tuv(c - fg * 0.9));
	float up = front_heat(hu);
	float lip = smoothstep(0.0, 0.03, e) * (1.0 - smoothstep(0.06, 0.2, e))
			* smoothstep(0.25, 0.6, up) * smoothstep(0.3, 0.6, s.z * 0.5 + s.x * 0.6);
	col = mix(col, ramp(0.45 + 0.25 * s.y) * 1.7, lip * 0.8);
	// Box edge: fade out over the last two cells.
	float ex = min(min(c.x, n_cells - 1.0 - c.x), min(c.y, n_cells - 1.0 - c.y));
	float boxf = clamp(ex / 2.0, 0.0, 1.0);
	// Lava where the sim burns (never where every corner is out), then the
	// cooled skin it leaves, fading on the turn clock.
	float body = smoothstep(0.0, 0.035, e) * step(0.0005, ht.r);
	float skin = 0.82 * smoothstep(0.0, 0.3, ht.b) * smoothstep(0.25, 0.45, s.x * 0.5 + ht.b * 0.5);
	// The cooled skin: basalt, its cracks still dull red for the first few
	// seconds after the sim's fire there went out (OURS: B falls 1 a turn).
	vec3 sk = c_crust * (0.8 + 0.5 * s.z) * mix(0.75, 1.25, s.y);
	sk = mix(sk, c_deep * 1.6, (1.0 - smoothstep(0.0, 0.08, s.w)) * smoothstep(0.65, 1.0, ht.b));
	col = mix(sk, col, body);
	ALBEDO = col * glow;
	ALPHA = max(body, skin) * boxf * fade;
}
