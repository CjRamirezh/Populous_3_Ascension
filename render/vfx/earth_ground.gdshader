shader_type spatial;
// OURS (Ascension look of the EARTH spells; render/vfx/EarthFx.gd). One ground
// patch per effect: a grid mesh whose vertices sit on the cell corners at the
// terrain's own altitudes (rebuilt by the CPU on the turns the ground moves), in
// the flat world's UNDROPPED frame relative to the patch node. The curvature drop
// is done here, per vertex, exactly as render/model.gdshader does it for a model
// whose origin the CPU already dropped: P - (drop(P) - drop(A)) * view_up, A the
// node origin. Every curve_* uniform is copied from the terrain material each
// time the camera frame moves (EarthVfx.on_frame).
//
// Drawn UNLIT and alpha blended over the (unlit) terrain, pulled a little toward
// the camera so the coplanar patch never z-fights the ground. Values above 1.0
// in ALBEDO are deliberate: the Ascension scene's glow picks them up (the rift's
// magma).
//
// UV  = the vertex's grid offset from the effect's anchor, in cells (+y = grid y).
// UV2 = the ground's downhill gradient at the vertex (grid axes, alt units/cell /
//       1024), which only Erosion reads.
// COLOR.a = 1 on land, 0 at sea level (the patch fades out over the water).
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix, world_vertex_coords,
	fog_disabled;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;
uniform float depth_pull = 0.30;

// 0 quake rift, 1 erosion (torrent), 2 flatten (press), 3 bridge soil, 4 swamp water
uniform int kind = 0;
uniform float fade = 1.0;        // overall opacity
uniform float prog = 0.0;        // the spell's own progress 0..1
uniform float open = 0.0;        // quake: 0 hairline .. 1 opened rift
uniform float heat = 0.0;        // quake rift: magma glow 0..1 (0 in the dust look)
uniform float settle = 0.0;      // quake: 0 fresh dust on the ground .. 1 settled away
uniform float radius = 3.0;      // flatten: the disc radius now, cells
uniform vec2 fault_n = vec2(0.0, -1.0);   // quake: into the dropped side (grid axes)
uniform float fault_off = 0.5;            // quake: the fault's distance along fault_n
uniform vec2 line_a = vec2(0.0);          // bridge: target end, cells from anchor
uniform vec2 line_b = vec2(4.0, 0.0);     // bridge: caster end
uniform float seed = 0.0;

varying vec2 v_g;
varying vec2 v_grad;
varying float v_land;

float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

void vertex() {
	v_g = UV;
	v_grad = UV2;
	v_land = COLOR.a;
	if (curve_k > 0.0) {
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
		VERTEX -= (curve_drop(VERTEX) - curve_drop(MODEL_MATRIX[3].xyz)) * up_view;
	}
	VERTEX += normalize(CAMERA_POSITION_WORLD - VERTEX) * depth_pull;
}

// --- noise ---------------------------------------------------------------------
float h21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}
vec2 h22(vec2 p) {
	float n = h21(p);
	return vec2(n, h21(p + n + 17.0));
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = h21(i);
	float b = h21(i + vec2(1.0, 0.0));
	float c = h21(i + vec2(0.0, 1.0));
	float d = h21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}
float fbm(vec2 p) {
	float s = 0.0;
	float a = 0.5;
	for (int i = 0; i < 4; i++) {
		s += a * vnoise(p);
		p = p * 2.03 + vec2(1.7, 9.2);
		a *= 0.5;
	}
	return s;
}
// Distance to the nearest Voronoi EDGE (the crack network), in cell units of p.
float vedge(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 mr = vec2(0.0);
	float md = 8.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 g = vec2(float(x), float(y));
			vec2 r = g + h22(i + g) - f;
			float d = dot(r, r);
			if (d < md) { md = d; mr = r; }
		}
	}
	md = 8.0;
	for (int y = -2; y <= 2; y++) {
		for (int x = -2; x <= 2; x++) {
			vec2 g = vec2(float(x), float(y));
			vec2 r = g + h22(i + g) - f;
			if (dot(mr - r, mr - r) > 0.00001) {
				md = min(md, dot(0.5 * (mr + r), normalize(r - mr)));
			}
		}
	}
	return md;
}

// --- the looks -------------------------------------------------------------------

// EARTHQUAKE. The fault runs along the dropped box's inner edge (half a cell
// from the cast cell, across fault_n); the subsidence is a half disc of 8 cells.
// Before the rift: hairline cracks creep out along the fault as the shaking
// builds. On the rift turn they open into a jagged main fissure, a web of
// branch cracks across the sunk ground and concentric slump cracks. The rift
// look fills them with magma that cools to dull red, then dark.
vec4 quake(vec2 g) {
	vec2 n = normalize(fault_n);
	vec2 t = vec2(-n.y, n.x);
	float s = dot(g, n) - fault_off;      // > 0 on the sunk side
	float a = dot(g, t);
	float r = length(g);
	float tip = 9.5 * mix(0.25 + 0.6 * prog, 1.0, open);
	float along = smoothstep(tip, tip - 2.5, abs(a));
	// Main fissure, wandering about the fault line.
	float wob = (fbm(vec2(a * 0.55, seed)) - 0.5) * 0.9
		+ (vnoise(vec2(a * 3.1, seed + 2.0)) - 0.5) * 0.22;
	float dm = abs(s - wob);
	float wm = mix(0.035 + 0.05 * prog, 0.13, open) * along;
	float main = 1.0 - smoothstep(wm * 0.6, wm, dm);
	float lip = (1.0 - smoothstep(wm, wm + 0.35 + 0.5 * open, dm)) * along;
	// Branch web on the sunk side (and a little over the lip), opened only.
	// The web: Voronoi edges warped by noise so no cell reads as a polygon,
	// kept only where a second noise says "cracked" (broken, not a lattice), and
	// thickest near the fault.
	vec2 wg = g * 0.75 + seed + vec2(fbm(g * 0.9), fbm(g * 0.9 + 5.2)) * 1.4;
	float e = vedge(wg);
	float zone = smoothstep(8.4, 5.5, r) * smoothstep(-0.8, 0.3, s) * open;
	float keep = smoothstep(0.42, 0.6, fbm(g * 0.55 + 11.0)) * smoothstep(7.0, 0.5, s);
	float wb = 0.035 * zone * keep * (0.5 + 0.9 * fbm(g * 1.7));
	float web = (1.0 - smoothstep(wb * 0.4, wb, e)) * step(0.001, wb);
	// Concentric slump cracks, broken into arcs.
	float rr = r + (fbm(g * 0.6 + 3.0) - 0.5) * 0.8;
	float ring = 0.0;
	for (int k = 0; k < 3; k++) {
		float rk = 3.2 + float(k) * 2.2;
		float wr = 0.07 * open * step(0.55, vnoise(vec2(atan(g.y, g.x) * 2.5, float(k) * 7.0 + seed)));
		ring = max(ring, 1.0 - smoothstep(wr * 0.4, wr, abs(rr - rk)));
	}
	ring *= smoothstep(0.0, 0.6, s) * smoothstep(8.4, 7.5, r);
	float crack = max(main, max(web, ring));
	// Dust settled round the opened fault: a pale wash over the lip.
	float dust = (lip * 0.2 * open + zone * 0.07 * (fbm(g * 1.3) * 0.8 + 0.2)) * (1.0 - settle);
	vec3 col = vec3(0.70, 0.62, 0.50);
	float alpha = dust;
	// Crack interior: dark earth, or magma.
	vec3 dark = vec3(0.05, 0.035, 0.025);
	float flick = 0.75 + 0.25 * sin(TIME * 3.0 + fbm(g * 2.0 + TIME * 0.4) * 6.0);
	float core = main * (1.0 - smoothstep(0.0, wm * 0.5 + 0.001, dm));
	vec3 hot = mix(vec3(0.85, 0.12, 0.02), vec3(1.0, 0.55, 0.15), core) * (0.85 + 0.55 * heat * flick);
	// Magma lies deep in the main fissure; the web shows only a glow near the
	// fault, darker further out.
	float near = smoothstep(3.0, 0.0, abs(s));
	float hotness = heat * max(main * (0.55 + 0.45 * core), web * near * 0.6);
	vec3 inside = mix(dark, hot, clamp(hotness, 0.0, 1.0));
	col = mix(col, inside, crack);
	alpha = max(alpha, crack * 0.95);
	// Heat bleeding onto the lip: a narrow ember-red stain.
	if (heat > 0.0) {
		float halo = (1.0 - smoothstep(0.0, 0.45, dm)) * along * heat * 0.4;
		col = mix(col, vec3(0.7, 0.18, 0.04), halo * (1.0 - crack));
		alpha = max(alpha, halo);
	}
	return vec4(col, alpha);
}

// EROSION (torrent). Wet, darkened soil over the box the solver works, with
// rivulets running DOWNHILL (UV2) and a glint of water on them.
vec4 erosion(vec2 g) {
	float r = length(g);
	float m = smoothstep(6.0, 3.0, r + (fbm(g * 0.5 + seed) - 0.5) * 2.5);
	vec2 dn = v_grad;
	float sl = length(dn);
	vec2 dir = sl > 0.0001 ? dn / sl : vec2(0.0, 1.0);
	vec2 perp = vec2(-dir.y, dir.x);
	float u = dot(g, perp) * 3.2 + fbm(g * 0.8) * 2.0;
	float v = dot(g, dir) * 0.9 - TIME * (0.8 + 2.5 * clamp(sl * 4.0, 0.0, 1.0));
	float streak = smoothstep(0.62, 0.86, vnoise(vec2(u, v)) * 0.7 + vnoise(vec2(u * 2.1, v * 1.7)) * 0.3);
	float wet = m * (0.55 + 0.25 * fbm(g * 1.7));
	vec3 col = vec3(0.13, 0.09, 0.06);
	float alpha = wet * 0.55;
	vec3 water = vec3(0.15, 0.18, 0.19) + vec3(0.30, 0.32, 0.30) * smoothstep(0.85, 0.97, vnoise(vec2(u * 3.0, v * 2.0 + 5.0)));
	col = mix(col, water, streak * m);
	alpha = max(alpha, streak * m * 0.6);
	return vec4(col, alpha * clamp(prog * 6.0, 0.0, 1.0));
}

// FLATTEN (press). The levelled disc lightens to tamped dust, and a shallow
// ground ripple runs out from the cast point to the disc's current rim.
vec4 flatten(vec2 g) {
	float r = length(g);
	float rim = radius;
	float inside = smoothstep(rim + 0.4, rim - 0.6, r + (fbm(g + seed) - 0.5) * 0.6);
	float grain = fbm(g * 2.5);
	vec3 col = vec3(0.66, 0.57, 0.43) * (0.85 + 0.3 * grain);
	float alpha = inside * 0.18 * (0.6 + 0.8 * grain);
	float wave = exp(-pow((r - rim * 0.98) / 0.35, 2.0)) * (1.0 - prog * 0.7);
	float rip = 0.5 + 0.5 * sin((r - TIME * 2.5) * 7.0);
	rip *= inside * 0.15 * (1.0 - prog);
	col = mix(col, vec3(0.88, 0.80, 0.62), clamp(wave + rip, 0.0, 1.0));
	alpha = max(alpha, wave * 0.6 + rip);
	return vec4(col, alpha);
}

float seg_dist(vec2 p, vec2 a, vec2 b, out float h) {
	vec2 pa = p - a;
	vec2 ba = b - a;
	h = clamp(dot(pa, ba) / max(dot(ba, ba), 0.0001), 0.0, 1.0);
	return length(pa - ba * h);
}

// LAND BRIDGE (earthworks). Fresh-turned soil along the band the ramp lays
// (4 cells across: offsets -1..+2, so centred half a cell off the line).
vec4 bridge(vec2 g) {
	vec2 ab = line_b - line_a;
	vec2 dir = length(ab) > 0.001 ? normalize(ab) : vec2(1.0, 0.0);
	vec2 ax = abs(dir.x) >= abs(dir.y) ? vec2(0.0, 1.0) : vec2(1.0, 0.0);
	vec2 off = ax * 0.5;
	float h;
	float d = seg_dist(g, line_a + off, line_b + off, h);
	float edge = 2.1 + (fbm(g * 1.3 + seed) - 0.5) * 0.9;
	float band = smoothstep(edge, edge - 0.9, d);
	float clods = fbm(g * 3.1 + seed);
	vec3 col = mix(vec3(0.20, 0.13, 0.07), vec3(0.42, 0.30, 0.18), clods);
	col *= 0.85 + 0.3 * smoothstep(0.55, 0.75, vnoise(g * 6.0));
	float alpha = band * (0.55 + 0.25 * clods);
	return vec4(col, alpha);
}

// SWAMP. A bog pool over the 3x3: dark peaty water with a slow ripple sheen,
// floating scum, a muddy rim and the odd bubble ring.
vec4 swamp(vec2 g) {
	float r = length(g);
	float edge = 1.55 + (fbm(g * 0.9 + seed) - 0.5) * 0.9;
	float pool = smoothstep(edge + 0.35, edge - 0.25, r);
	float rim = smoothstep(edge + 0.75, edge + 0.1, r) * (1.0 - pool);
	vec3 water = vec3(0.075, 0.085, 0.045);
	// Ripple normal from two drifting noise fields; a glint where it faces the sky.
	vec2 q = g * 2.2;
	float n1 = vnoise(q + vec2(TIME * 0.25, TIME * 0.11));
	float n2 = vnoise(q * 1.7 - vec2(TIME * 0.18, -TIME * 0.21));
	float sheen = smoothstep(0.62, 0.95, n1 * 0.6 + n2 * 0.4);
	vec3 col = water + vec3(0.10, 0.12, 0.10) * sheen;
	// Scum and duckweed, drifting slowly.
	float scum = smoothstep(0.58, 0.72, fbm(g * 1.6 + vec2(TIME * 0.03, 0.0) + seed));
	col = mix(col, vec3(0.20, 0.26, 0.07), scum * 0.85);
	// Bubble rings: each 0.6-cell cell of a jittered grid pops on its own clock.
	vec2 bc = floor(g * 1.6);
	vec2 bo = (h22(bc + seed) - 0.5) * 0.5 + 0.5;
	float ph = fract(TIME * 0.35 + h21(bc * 1.3 + seed));
	float br = length(fract(g * 1.6) - bo) / 1.6;
	float ring = exp(-pow((br - ph * 0.28) / 0.018, 2.0)) * (1.0 - ph) * step(h21(bc + 4.0), 0.55);
	col += vec3(0.16, 0.18, 0.12) * ring * pool;
	vec3 mud = vec3(0.16, 0.12, 0.07) * (0.8 + 0.4 * fbm(g * 3.0));
	col = mix(mud, col, pool);
	float alpha = max(pool * 0.92, rim * 0.7);
	return vec4(col, alpha);
}

void fragment() {
	vec4 c;
	if (kind == 0) {
		c = quake(v_g);
	} else if (kind == 1) {
		c = erosion(v_g);
	} else if (kind == 2) {
		c = flatten(v_g);
	} else if (kind == 3) {
		c = bridge(v_g);
	} else {
		c = swamp(v_g);
	}
	float a = c.a * fade * smoothstep(0.0, 1.0, v_land);
	if (a < 0.004) {
		discard;
	}
	// Colours above are authored in sRGB, like the art round them; ALBEDO is linear.
	ALBEDO = pow(max(c.rgb, vec3(0.0)), vec3(2.2));
	ALPHA = clamp(a, 0.0, 1.0);
}
