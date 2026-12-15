shader_type spatial;
// OURS (Ascension Blast look, render/BlastVfx.gd). A camera-facing quad of
// animated noise fire: a radial body eaten by scrolling fbm, mapped through a
// hot -> mid -> cold ramp. Unlit, depth-tested, never writes depth. Additive by
// default; BlastVfx rewrites `blend_add` to `blend_mix` for the toon variant,
// where the same code draws bold bands and a dark rim.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float age : hint_range(0.0, 1.0) = 0.0;   // 0 birth .. 1 gone
uniform float time_s = 0.0;
uniform float toon = 0.0;                          // 1 = banded + rim
uniform float seed = 0.0;
uniform float intensity = 1.0;
uniform float rise = 0.6;
uniform vec3 c_hot : source_color = vec3(1.0, 0.97, 0.80);
uniform vec3 c_mid : source_color = vec3(1.0, 0.58, 0.10);
uniform vec3 c_cold : source_color = vec3(0.70, 0.10, 0.02);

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
float fbm(vec2 p) {
	float a = 0.5;
	float s = 0.0;
	for (int i = 0; i < 4; i++) {
		s += a * vnoise(p);
		p = p * 2.03 + vec2(1.7, 9.2);
		a *= 0.5;
	}
	return s;
}

void vertex() {
	mat4 mv = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1],
			INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
	mv = mv * mat4(vec4(length(MODEL_MATRIX[0].xyz), 0.0, 0.0, 0.0),
			vec4(0.0, length(MODEL_MATRIX[1].xyz), 0.0, 0.0),
			vec4(0.0, 0.0, length(MODEL_MATRIX[2].xyz), 0.0),
			vec4(0.0, 0.0, 0.0, 1.0));
	MODELVIEW_MATRIX = mv;
	MODELVIEW_NORMAL_MATRIX = mat3(mv);
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float rim = 1.0;
	if (toon < 0.5) {
		// Ascension: the outline wanders (domain warp, drifting with time) and
		// nothing reaches the quad's own edge, so no round disc shows.
		vec2 wv = vec2(fbm(p * 1.4 + vec2(seed, time_s * 0.4)),
				fbm(p * 1.4 + vec2(4.1 - seed, -time_s * 0.35))) - 0.5;
		rim = 1.0 - smoothstep(0.62, 0.98, length(p));
		p += wv * 0.7;
	}
	float r = length(p);
	vec2 q = p * 2.0 + vec2(seed * 3.1, -time_s * rise * 2.0);
	float n = fbm(q);
	// Body: radial falloff eaten by the noise; it thins as it ages.
	float d = r * (1.0 + age * 0.35) - (n - 0.5) * 0.75;
	float heat = clamp(1.0 - d, 0.0, 1.0);
	heat = heat * heat * (3.0 - 2.0 * heat);
	heat *= 1.0 - age * age;
	heat *= rim;
	vec3 col;
	float alpha;
	if (toon > 0.5) {
		float b = floor(heat * 3.0 + 0.999) / 3.0;
		col = b > 0.9 ? c_hot : (b > 0.6 ? c_mid : c_cold);
		if (heat < 0.04) {
			discard;
		}
		// bold dark rim on the outer band
		if (heat < 0.2) {
			col = vec3(0.30, 0.05, 0.02);
		}
		alpha = 1.0;
	} else {
		col = mix(c_cold, c_mid, smoothstep(0.05, 0.45, heat));
		col = mix(col, c_hot, smoothstep(0.55, 0.95, heat));
		alpha = smoothstep(0.0, 0.3, heat);
	}
	ALBEDO = col * intensity;
	ALPHA = alpha;
}
