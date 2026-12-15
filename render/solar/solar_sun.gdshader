shader_type spatial;
// OURS (Ascension planet select): the sun's surface. Animated convection:
// domain-warped 3D noise on the sphere (granules that churn, brighter plage,
// darker lanes) through a temperature ramp from deep orange to yellow-white,
// with a reddened, darkened limb. (The engine's sun.png does not tile round a
// sphere and showed a seam, so the surface is all noise.) Values sit around
// 1.0-1.6 so the environment's glow blooms the hot spots without washing the
// disc to flat white.
render_mode unshaded, cull_back;

uniform float heat = 1.0;
// Settings.solar_sun: 1 = "fiery" (the intro movie's sun: a near-flat
// yellow-white core, a deep orange-to-red limb), 0 = "plasma" (convection).
uniform float fiery = 1.0;

varying vec3 obj_n;

float h31(vec3 p) {
	p = fract(p * vec3(443.897, 441.423, 437.195));
	p += dot(p, p.yzx + 19.19);
	return fract((p.x + p.y) * p.z);
}

float vnoise(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(h31(i), h31(i + vec3(1, 0, 0)), f.x),
			mix(h31(i + vec3(0, 1, 0)), h31(i + vec3(1, 1, 0)), f.x), f.y),
		mix(mix(h31(i + vec3(0, 0, 1)), h31(i + vec3(1, 0, 1)), f.x),
			mix(h31(i + vec3(0, 1, 1)), h31(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

float fbm(vec3 p) {
	float a = 0.5, s = 0.0;
	for (int i = 0; i < 5; i++) {
		s += a * vnoise(p);
		p = p * 2.07 + vec3(1.3, 7.1, 4.2);
		a *= 0.5;
	}
	return s;
}

void vertex() {
	obj_n = normalize(VERTEX);
}

void fragment() {
	vec3 n = normalize(obj_n);
	float t = TIME * 0.06;
	// Domain warp: the flow field churns the granules.
	vec3 w = vec3(fbm(n * 3.0 + vec3(t, 0.0, 0.0)), fbm(n * 3.0 + vec3(0.0, t, 5.2)),
		fbm(n * 3.0 + vec3(3.7, 1.1, t)));
	float gran = fbm(n * 9.0 + w * 2.5 + vec3(0.0, t * 2.0, 0.0));
	float big = fbm(n * 2.0 + w + vec3(t * 0.5));
	float fine = fbm(n * 26.0 + w * 4.0 - vec3(t * 3.0));
	float temp = clamp(gran * 1.25 - 0.18 + (big - 0.5) * 0.6 + (fine - 0.5) * 0.45, 0.0, 1.0);
	vec3 cool = vec3(0.85, 0.22, 0.02);
	vec3 mid = vec3(1.0, 0.55, 0.10);
	vec3 hot = vec3(1.0, 0.92, 0.62);
	vec3 col = mix(mix(cool, mid, smoothstep(0.1, 0.5, temp)), hot, smoothstep(0.5, 0.9, temp));
	float mu = clamp(dot(normalize(NORMAL), vec3(0.0, 0.0, 1.0)), 0.0, 1.0);
	float limb = 0.45 + 0.55 * pow(mu, 0.5);
	// The limb reddens as well as darkens.
	col = mix(col * vec3(1.0, 0.6, 0.35), col, smoothstep(0.0, 0.6, mu));
	ALBEDO = col * limb * heat * (0.9 + 0.75 * smoothstep(0.55, 0.95, temp));
	if (fiery > 0.5) {
		// The intro's sun: so bright the middle reads as one pale yellow, a
		// faint churn in it, then orange and a red rim over the outer third.
		float churn = (gran - 0.5) * 0.35 + (fine - 0.5) * 0.25;
		// Kept near 1.0 (the glow threshold): brighter would bloom the whole
		// frame orange and clip the yellow core to white.
		vec3 core = vec3(1.0, 0.88, 0.18);
		vec3 orange = vec3(1.0, 0.48, 0.05);
		vec3 red = vec3(0.80, 0.14, 0.02);
		float m = clamp(mu + churn * 0.25, 0.0, 1.0);
		vec3 f = mix(red, orange, smoothstep(0.0, 0.3, m));
		f = mix(f, core, smoothstep(0.25, 0.7, m));
		ALBEDO = f * heat * (0.92 + 0.16 * smoothstep(0.5, 0.95, m) + churn * 0.25);
	}
}
