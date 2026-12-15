shader_type spatial;
// OURS (Ascension planet select): the sun's corona, a camera-facing quad of
// 8 sun radii at the sun's centre. Three layers: a tight bright chromosphere
// rim, a soft inner glow, and long faint streamers whose lengths drift with
// noise in angle. Additive, depth-tested (planets in front hide it; the sun's
// own sphere covers its middle).
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;

uniform float strength = 1.0;
// Settings.solar_sun: 1 = "fiery" (flame tongues, warm glow, lens ring),
// 0 = "plasma" (rim, inner glow and drifting streamers).
uniform float fiery = 1.0;

float h31(vec3 p) {
	p = fract(p * vec3(443.897, 441.423, 437.195));
	p += dot(p, p.yzx + 19.19);
	return fract((p.x + p.y) * p.z);
}

float vn3(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(h31(i), h31(i + vec3(1, 0, 0)), f.x),
			mix(h31(i + vec3(0, 1, 0)), h31(i + vec3(1, 1, 0)), f.x), f.y),
		mix(mix(h31(i + vec3(0, 0, 1)), h31(i + vec3(1, 0, 1)), f.x),
			mix(h31(i + vec3(0, 1, 1)), h31(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

float fbm3(vec3 p) {
	float a = 0.5, s = 0.0;
	for (int i = 0; i < 4; i++) {
		s += a * vn3(p);
		p = p * 2.03 + vec3(1.7, 9.2, 3.1);
		a *= 0.5;
	}
	return s;
}

void vertex() {
	mat4 mv = VIEW_MATRIX * MODEL_MATRIX;
	float s = length(MODEL_MATRIX[0].xyz);
	vec4 c = mv * vec4(0.0, 0.0, 0.0, 1.0);
	c.xy += VERTEX.xy * s;
	POSITION = PROJECTION_MATRIX * c;
}

float h11(float x) { return fract(sin(x * 127.1) * 43758.5453); }

// Smooth periodic noise round the circle: `cells` values, cubic-blended.
float ang_noise(float a01, float cells, float seed) {
	float x = a01 * cells;
	float i = floor(x);
	float f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(h11(mod(i, cells) + seed), h11(mod(i + 1.0, cells) + seed), f);
}

void fragment() {
	vec2 p = (UV - 0.5) * 2.0;
	float r = length(p) * 4.0;            // in sun radii
	float a01 = atan(p.y, p.x) / 6.2831853 + 0.5;
	float e = max(r - 1.0, 0.0);
	float rim = exp(-e * 9.0) * 1.2;
	float inner = exp(-e * 2.2) * 0.55;
	float t = TIME * 0.05;
	float s1 = mix(ang_noise(a01, 23.0, floor(t)), ang_noise(a01, 23.0, floor(t) + 1.0), fract(t));
	float s2 = ang_noise(fract(a01 + t * 0.1), 61.0, 7.0);
	float reach = 0.6 + 1.6 * s1 * s1 + 0.4 * s2;
	float streamers = exp(-e / reach) * 0.28 * (0.6 + 0.4 * s2);
	float glow = (rim + inner + streamers) * (1.0 - smoothstep(2.8, 4.0, r));
	vec3 col = mix(vec3(1.0, 0.32, 0.04), vec3(1.0, 0.78, 0.42), exp(-e * 3.0));
	ALBEDO = col * glow * strength;
	if (fiery > 0.5) {
		// The intro's sun: flame tongues licking off the rim (3D noise over
		// the rim direction and height, flowing outward), a warm orange glow
		// and a faint lens ring.
		vec2 dir = p / max(length(p), 1e-5);
		float ft = TIME * 0.35;
		float n = fbm3(vec3(dir * 5.0, e * 7.0 - ft));
		float n2 = fbm3(vec3(dir * 13.0 + 3.1, e * 15.0 - ft * 1.7));
		float reach = 0.05 + 0.32 * smoothstep(0.35, 0.75, n) + 0.08 * n2;
		float tongue = 1.0 - smoothstep(reach * 0.35, reach, e);
		vec3 fcol = mix(vec3(0.95, 0.18, 0.02), vec3(1.0, 0.62, 0.12),
			1.0 - smoothstep(0.0, max(reach, 1e-3), e));
		float warm = exp(-e * 1.8) * 0.5 + exp(-e * 0.7) * 0.06;
		float lr = (r - 3.25) / 0.05;
		float lens = exp(-lr * lr) * 0.012;   // feedback: the ring was too strong (was 0.05)
		vec3 lcol = mix(vec3(1.0, 0.5, 0.2), vec3(0.4, 0.7, 1.0), smoothstep(-1.5, 1.5, lr));
		ALBEDO = (fcol * tongue * 1.4 + vec3(1.0, 0.42, 0.08) * warm) * strength
			* (1.0 - smoothstep(3.4, 4.0, r)) + lcol * lens;
	}
	ALPHA = 1.0;
}
