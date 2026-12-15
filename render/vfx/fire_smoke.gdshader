// OURS (Ascension Firestorm look). Billowing smoke on a FEW LARGE particles
// (FireKit.billow): every puff is drawn by noise here, not stamped from one
// texture, so no two puffs are alike and none has a hard edge.
//   * SHAPE: a soft round mass whose radius is eaten by two octaves of
//     domain-warped noise that rolls upward as the puff ages (billowing);
//   * LIGHT: lit warm from below by the fire while young (the underside, in
//     screen terms the bottom of the billboard), cooler and grey on top, with a
//     fake self-shadow from the density's own gradient;
//   * AGE (INSTANCE_CUSTOM.y, the particle's life fraction): it starts dense,
//     dark and hot-lit, and thins and greys as it rises and spreads.
// The process material supplies motion (rise, wind drift, growth, spin) and
// COLOR: rgb = the smoke's base tint, a = its opacity envelope.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled;

uniform float warm = 1.0;                 // how strongly the fire lights it from below
uniform vec3 c_fire : source_color = vec3(1.0, 0.42, 0.12);
uniform vec3 c_grey : source_color = vec3(0.38, 0.36, 0.35);
uniform float time_s = 0.0;

varying float v_age;
varying float v_seed;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) {
	float s = vnoise(p) * 0.5;
	s += vnoise(p * 2.07 + vec2(11.3, 4.1)) * 0.3;
	s += vnoise(p * 4.13 + vec2(2.9, 27.7)) * 0.2;
	return s;
}

void vertex() {
	// BILLBOARD_PARTICLES, as StandardMaterial3D writes it (spin = CUSTOM.x).
	mat4 mw = mat4(normalize(INV_VIEW_MATRIX[0]), normalize(INV_VIEW_MATRIX[1]),
			normalize(INV_VIEW_MATRIX[2]), MODEL_MATRIX[3]);
	float a = INSTANCE_CUSTOM.x;
	mw = mw * mat4(vec4(cos(a), -sin(a), 0.0, 0.0), vec4(sin(a), cos(a), 0.0, 0.0),
			vec4(0.0, 0.0, 1.0, 0.0), vec4(0.0, 0.0, 0.0, 1.0));
	MODELVIEW_MATRIX = VIEW_MATRIX * mw;
	MODELVIEW_MATRIX = MODELVIEW_MATRIX * mat4(
			vec4(length(MODEL_MATRIX[0].xyz), 0.0, 0.0, 0.0),
			vec4(0.0, length(MODEL_MATRIX[1].xyz), 0.0, 0.0),
			vec4(0.0, 0.0, length(MODEL_MATRIX[2].xyz), 0.0),
			vec4(0.0, 0.0, 0.0, 1.0));
	MODELVIEW_NORMAL_MATRIX = mat3(MODELVIEW_MATRIX);
	v_age = INSTANCE_CUSTOM.y;
	v_seed = fract(float(INSTANCE_ID) * 0.6180339) * 37.0;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float age = v_age;
	// "Below" on SCREEN, whatever the spin turned the quad to: the screen
	// derivative of UV points down the screen in quad space
	// (taken before any discard, so the derivative is defined).
	vec2 down_q = normalize(vec2(dFdy(UV.x), dFdy(UV.y)) + vec2(1e-6));
	// Roll: the noise field climbs through the puff as it ages.
	vec2 roll = vec2(v_seed, v_seed * 0.7 - age * 1.6 - time_s * 0.05);
	vec2 wv = vec2(fbm(p * 1.3 + roll), fbm(p * 1.3 + roll + vec2(5.1, 2.3))) - 0.5;
	vec2 q = p + wv * (0.55 + 0.35 * age);
	float r = length(q);
	float lump = fbm(q * 2.1 + roll * 1.3);
	// Cauliflower edge: firm enough to read as a mass, soft over ~a fifth of it.
	float dens = smoothstep(0.78, 0.42, r + (lump - 0.5) * 0.85);
	// Thin and patchy as it spreads: holes open in the old smoke.
	dens *= mix(1.0, smoothstep(0.2, 0.65, lump), age * 0.8);
	if (dens < 0.004) {
		discard;
	}
	// Self-shadow: denser toward the lit side reads as volume.
	float shade = 0.62 + 0.7 * (lump - 0.5) + 0.22 * (1.0 - r);
	float low = clamp(dot(p, down_q) * 0.5 + 0.5, 0.0, 1.0);   // 1 = the puff's bottom
	// Dark smoke greys as it rises; pale steam stays pale.
	vec3 base = mix(COLOR.rgb, max(c_grey, COLOR.rgb * 0.92), smoothstep(0.15, 0.9, age));
	// Sky light from above: the tops of the billows catch it.
	vec3 col = base * shade * (1.0 + 0.45 * (1.0 - low) * smoothstep(0.3, 0.8, lump));
	float heat = warm * (1.0 - smoothstep(0.05, 0.4, age)) * low * low * (0.5 + 0.5 * lump);
	col = mix(col, c_fire * 1.4, clamp(heat, 0.0, 0.85));
	ALBEDO = col;
	ALPHA = clamp(dens * COLOR.a, 0.0, 1.0);
}
