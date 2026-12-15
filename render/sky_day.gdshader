shader_type sky;
//
// World-1 daytime sky, matched to the playthrough video: blue-grey gradient,
// broken white cloud bands near the horizon, darker moody zenith.
// Deterministic (hash noise), so verification screenshots stay comparable.

uniform vec3 zenith_color : source_color = vec3(0.25, 0.32, 0.45);
uniform vec3 mid_color : source_color = vec3(0.55, 0.66, 0.76);
uniform vec3 horizon_color : source_color = vec3(0.78, 0.80, 0.78);
uniform float cloud_amount : hint_range(0.0, 1.0) = 0.62;

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = hash12(i);
	float b = hash12(i + vec2(1.0, 0.0));
	float c = hash12(i + vec2(0.0, 1.0));
	float d = hash12(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	float amp = 0.55;
	for (int i = 0; i < 4; i++) {
		v += vnoise(p) * amp;
		p = p * 2.1 + vec2(17.3, 9.1);
		amp *= 0.5;
	}
	return v;
}

void sky() {
	vec3 dir = normalize(EYEDIR);
	float h = clamp(dir.y, -0.05, 1.0);

	// Vertical gradient: pale at the horizon, moodier up high.
	vec3 col;
	if (h < 0.25) {
		col = mix(horizon_color, mid_color, smoothstep(0.0, 0.25, h));
	} else {
		col = mix(mid_color, zenith_color, smoothstep(0.25, 0.9, h));
	}

	// Clouds: stretched horizontally, densest in a band above the horizon.
	vec2 uv = vec2(atan(dir.z, dir.x) * 3.0, dir.y * 9.0);
	float band = smoothstep(0.02, 0.10, h) * (1.0 - smoothstep(0.45, 0.95, h));
	float wisp = smoothstep(0.5, 0.9, h) * 0.5;
	float n = fbm(uv);
	float clouds = smoothstep(1.0 - cloud_amount, 1.0, n) * (band + wisp);
	col = mix(col, vec3(0.92, 0.93, 0.94), clamp(clouds, 0.0, 1.0) * 0.85);

	// Slight darkening straight down (below the horizon you see ocean anyway).
	col = mix(col, vec3(0.20, 0.28, 0.34), smoothstep(0.0, -0.05, dir.y));

	COLOR = col;
}
