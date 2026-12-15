shader_type sky;
// OURS (Ascension planet select): the far sky at infinity. Three hashed star
// layers of different densities and brightness (colour by temperature,
// twinkle), a faint galactic band, and a subtle two-colour nebula. Stars are
// sized in PIXELS through px_angle (radians per pixel, set from the camera),
// so they are crisp points at 800x600 and at 4K alike.
render_mode use_debanding;

uniform float px_angle = 0.002;
// Settings.solar_sky: 1 = "cool" (cool_sky below), 0 = "nebula" (the first sky).
uniform float cool = 1.0;
uniform vec3 sun_dir = vec3(0.0, 0.0, -1.0);   // world direction, eye to sun

float h31(vec3 p) {
	p = fract(p * vec3(443.897, 441.423, 437.195));
	p += dot(p, p.yzx + 19.19);
	return fract((p.x + p.y) * p.z);
}

vec3 h33(vec3 p) {
	return vec3(h31(p), h31(p + 17.3), h31(p + 41.7));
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
		p = p * 2.02 + vec3(3.1, 1.7, 5.3);
		a *= 0.5;
	}
	return s;
}

vec3 star_colour(float t) {
	// Cool red through white to hot blue.
	return mix(mix(vec3(1.0, 0.72, 0.5), vec3(1.0, 0.97, 0.92), smoothstep(0.0, 0.45, t)),
		vec3(0.68, 0.8, 1.0), smoothstep(0.55, 1.0, t));
}

// One layer: cells of `scale` across the unit sphere, one star per cell with
// probability `density`.
vec3 layer(vec3 d, float scale, float density, float bright, float size_px) {
	// The eight cells nearest the point, so a star near a cell wall is never
	// clipped by it.
	vec3 p = d * scale;
	vec3 base = floor(p - 0.5);
	vec3 acc = vec3(0.0);
	for (int i = 0; i < 8; i++) {
		vec3 cell = base + vec3(float(i & 1), float((i >> 1) & 1), float((i >> 2) & 1));
		vec3 rnd = h33(cell);
		if (rnd.x > density) { continue; }
		vec3 sp = cell + h33(cell + 7.0);
		vec3 sd = normalize(sp);
		float ang = acos(clamp(dot(sd, d), -1.0, 1.0));
		float px = ang / px_angle;
		if (px > 6.0) { continue; }
		float b = bright * (0.3 + 0.7 * rnd.y * rnd.y * rnd.y);
		float s = size_px * (0.7 + 0.6 * rnd.z);
		float tw = 0.75 + 0.25 * sin(TIME * (1.0 + 3.0 * rnd.z) + rnd.y * 40.0);
		acc += star_colour(rnd.z) * b * tw * (exp(-px * px / (s * s)) + 0.06 * exp(-px / s));
	}
	return acc;
}

vec3 lin(vec3 c) { return pow(c, vec3(2.2)); }

// Settings.solar_sky "cool": a blue-black base (#05070D) over most of the
// sky; deep teal (#0E3A4A) and dusky blue (#1A2A55) nebulae away from the sun;
// an ember haze (#5A2210) round the sun; purple (#3A1F5C) only as a rare
// accent; stars mostly cool white (#DCE6FF), one in five warm white (#FFE9C8),
// a few orange (#FFB070). Opacities are the share of each colour over the
// base, so the backdrop stays dark behind the fiery sun.
vec3 cool_star(float t) {
	if (t < 0.04) { return vec3(1.0, 0.69, 0.44); }
	if (t < 0.24) { return vec3(1.0, 0.91, 0.78); }
	return vec3(0.86, 0.90, 1.0);
}

vec3 cool_layer(vec3 d, float scale, float density, float bright, float size_px) {
	vec3 p = d * scale;
	vec3 base = floor(p - 0.5);
	vec3 acc = vec3(0.0);
	for (int i = 0; i < 8; i++) {
		vec3 cell = base + vec3(float(i & 1), float((i >> 1) & 1), float((i >> 2) & 1));
		vec3 rnd = h33(cell);
		if (rnd.x > density) { continue; }
		vec3 sd = normalize(cell + h33(cell + 7.0));
		float px = acos(clamp(dot(sd, d), -1.0, 1.0)) / px_angle;
		if (px > 6.0) { continue; }
		float b = bright * (0.3 + 0.7 * rnd.y * rnd.y * rnd.y);
		float s = size_px * (0.7 + 0.6 * rnd.z);
		float tw = 0.8 + 0.2 * sin(TIME * (1.0 + 3.0 * rnd.z) + rnd.y * 40.0);
		acc += lin(cool_star(fract(rnd.z * 7.31))) * b * tw
			* (exp(-px * px / (s * s)) + 0.06 * exp(-px / s));
	}
	return acc;
}

vec3 cool_sky(vec3 d) {
	vec3 col = lin(vec3(0.020, 0.027, 0.051));                  // #05070D
	float away = smoothstep(0.2, -0.3, dot(d, sun_dir));        // 1 opposite the sun
	float near = smoothstep(0.90, 0.995, dot(d, sun_dir));      // within ~25 deg of the sun
	float n1 = fbm(d * 2.0 + vec3(4.0, 1.0, 0.0));
	float n2 = fbm(d * 3.3 + vec3(9.0, 3.0, 2.0));
	float n3 = fbm(d * 5.0 + vec3(2.0, 8.0, 5.0));
	float lane = 0.65 + 0.35 * smoothstep(0.35, 0.7, fbm(d * 8.0 + vec3(1.0)));
	float teal = smoothstep(0.52, 0.72, n1) * (0.35 + 0.65 * away) * lane;
	float blue = smoothstep(0.55, 0.75, n2) * lane;
	float purple = smoothstep(0.70, 0.80, n3) * smoothstep(0.5, 0.7, n1);
	col = mix(col, lin(vec3(0.055, 0.227, 0.29)), teal * 0.32);   // #0E3A4A
	col = mix(col, lin(vec3(0.102, 0.165, 0.333)), blue * 0.25);  // #1A2A55
	col = mix(col, lin(vec3(0.227, 0.122, 0.361)), purple * 0.12); // #3A1F5C
	col = mix(col, lin(vec3(0.353, 0.133, 0.063)),                // #5A2210
		near * (0.6 + 0.4 * n2) * 0.22);
	col += cool_layer(d, 150.0, 0.05, 0.30, 0.6);
	col += cool_layer(d, 70.0, 0.08, 0.55, 0.8);
	col += cool_layer(d, 28.0, 0.12, 1.1, 1.0);
	return col;
}

void sky() {
	if (AT_CUBEMAP_PASS) {
		COLOR = vec3(0.0);
	} else if (cool > 0.5) {
		COLOR = cool_sky(normalize(EYEDIR));
	} else {
		vec3 d = normalize(EYEDIR);
		// The nebula: two colours in slow 3D noise, faint, with dark lanes.
		float n1 = fbm(d * 2.2 + vec3(4.0, 1.0, 0.0));
		float n2 = fbm(d * 4.5 + vec3(9.0, 3.0, 2.0));
		float lane = smoothstep(0.35, 0.7, fbm(d * 7.0 + vec3(1.0)));
		vec3 neb = vec3(0.30, 0.10, 0.42) * smoothstep(0.45, 0.85, n1)
			+ vec3(0.05, 0.22, 0.38) * smoothstep(0.5, 0.9, n2);
		neb *= 0.22 * (0.6 + 0.4 * lane);
		// A faint galactic band across the sky, tilted.
		vec3 gal_n = normalize(vec3(0.3, 1.0, 0.45));
		float bq = dot(d, gal_n) * 3.2;
		float band = exp(-bq * bq);
		vec3 col = neb + vec3(0.06, 0.06, 0.09) * band * (0.5 + n2);
		col += layer(d, 150.0, 0.05, 0.35, 0.6) * (0.4 + 1.6 * band);
		col += layer(d, 70.0, 0.08, 0.6, 0.8);
		col += layer(d, 28.0, 0.12, 1.2, 1.0);
		COLOR = col;
	}
}
