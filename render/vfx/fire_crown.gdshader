// OURS (Ascension Firestorm, Settings.firestorm_detail = on). The CROWN a meteor
// throws up where it lands: a low, flaring cone of fire (an open cone MESH, not
// a sprite: a crisp silhouette that fills only the pixels it covers) that sits
// on the ground for ~0.35 s. Drawn by noise: the tongues climb the cone, an
// erosion threshold that rises with `age` eats it from the tip down, and the
// colour goes white-hot at the base to orange to red at the ragged top.
// Additive and HDR (bodies 1-1.5, the base core up to ~3, so only it blooms).
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float intensity = 1.6;
uniform float seed = 0.0;
uniform float time_s = 0.0;
uniform vec3 c_hot : source_color = vec3(1.0, 0.92, 0.7);
uniform vec3 c_mid : source_color = vec3(1.0, 0.45, 0.10);
uniform vec3 c_tip : source_color = vec3(0.7, 0.12, 0.03);

varying float v_h;                  // 0 at the base ring, 1 at the rim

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

void vertex() {
	// CylinderMesh: bottom ring y = -h/2, top ring y = +h/2.
	v_h = clamp(VERTEX.y / 0.7 + 0.5, 0.0, 1.0);
}

void fragment() {
	float h = v_h;
	// Tongues: noise stretched up the cone, scrolling upward and around.
	vec2 p = vec2(UV.x * 9.0 + seed, h * 2.2 - time_s * 3.0);
	float n = 0.65 * vnoise(p) + 0.35 * vnoise(p * 2.3 + 7.0);
	// Erosion from the tip down: the surviving height falls with age.
	float keep = 1.0 - smoothstep(0.0, 1.0, age) * 1.25;
	float body = smoothstep(0.0, 0.5, keep - h * 0.8 + (n - 0.5) * 0.9);
	if (body < 0.01) {
		discard;
	}
	float up = h;
	vec3 col = mix(mix(c_hot * 2.2, c_mid, smoothstep(0.0, 0.45, up)), c_tip, smoothstep(0.45, 1.0, up));
	float fade = 1.0 - age * age;
	ALBEDO = col * body * fade * intensity;
	ALPHA = 1.0;
}
