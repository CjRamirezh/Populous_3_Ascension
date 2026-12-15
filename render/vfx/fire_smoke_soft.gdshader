// OURS (Ascension Firestorm, Settings.firestorm_detail = on; the sibling of
// fire_smoke.gdshader and drawn through the same FireKit.billow). The smoke is
// FEWER, DARKER and more opaque than the classic billows, and it is
//   * PREMULTIPLIED (blend_premul_alpha): one draw that both occludes (the dark
//     body) and ADDS light (the fire's orange under-light), so the fire inside
//     the smoke is not greyed out by the smoke's own alpha;
//   * DEPTH-FADED (one tap of the depth texture, which the stylised sea already
//     forces every frame): where a puff meets a hill or a hut it dissolves over
//     `soft` world units instead of cutting a hard line.
// Shape, roll and age behave exactly as fire_smoke.gdshader (noise-drawn mass,
// cauliflower edge, thinning as it rises); only the lighting and the blend
// differ. The process material supplies motion and COLOR (rgb tint, a opacity).
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled;

uniform float warm = 1.0;                 // how strongly the fire lights it from below
uniform vec3 c_fire : source_color = vec3(1.0, 0.40, 0.10);
uniform vec3 c_grey : source_color = vec3(0.26, 0.25, 0.25);
uniform float soft = 1.8;                 // depth-fade distance, world units
uniform float time_s = 0.0;
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
#include "res://render/vfx_soft.gdshaderinc"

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
	vec2 down_q = normalize(vec2(dFdy(UV.x), dFdy(UV.y)) + vec2(1e-6));
	vec2 roll = vec2(v_seed, v_seed * 0.7 - age * 1.6 - time_s * 0.05);
	vec2 wv = vec2(fbm(p * 1.3 + roll), fbm(p * 1.3 + roll + vec2(5.1, 2.3))) - 0.5;
	vec2 q = p + wv * (0.55 + 0.35 * age);
	float r = length(q);
	float lump = fbm(q * 2.1 + roll * 1.3);
	// A firmer, heavier mass than the classic puff (the edge band is narrower).
	float dens = smoothstep(0.74, 0.46, r + (lump - 0.5) * 0.85);
	dens *= mix(1.0, smoothstep(0.2, 0.65, lump), age * 0.7);
	if (dens < 0.004) {
		discard;
	}
	// DEPTH FADE: scene depth behind this fragment, in view-space units.
	float fade = vfx_soft_fade(depth_tex, SCREEN_UV, INV_PROJECTION_MATRIX, VERTEX.z, soft);
	float shade = 0.55 + 0.7 * (lump - 0.5) + 0.22 * (1.0 - r);
	float low = clamp(dot(p, down_q) * 0.5 + 0.5, 0.0, 1.0);   // 1 = the puff's bottom
	vec3 base = mix(COLOR.rgb, max(c_grey, COLOR.rgb * 0.9), smoothstep(0.2, 0.95, age));
	vec3 body = base * shade * (1.0 + 0.4 * (1.0 - low) * smoothstep(0.3, 0.8, lump));
	// The fire's light from below: young smoke's underside glows orange.
	float heat = warm * (1.0 - smoothstep(0.05, 0.45, age)) * low * low * (0.5 + 0.5 * lump);
	float a = clamp(dens * COLOR.a, 0.0, 1.0) * fade;
	float occl = a * (1.0 - 0.45 * clamp(heat, 0.0, 1.0));
	ALBEDO = body * occl + c_fire * 1.5 * clamp(heat, 0.0, 1.0) * a * 0.55;
	ALPHA = occl;
}
