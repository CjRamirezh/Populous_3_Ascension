shader_type spatial;
// OURS (Ascension look of the SUMMONS spells: Ghost Army, Angel of Death,
// Armageddon; render/SummonFx.gd). A soft additive glow on a camera-facing quad.
// shape 0: a radial blob with a slow noisy swirl. shape 1: a thin ring (a
// shock or a halo edge). `stretch` > 1 makes it a tall flame-like wisp.
// Energy above 1 feeds the Ascension bloom.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

// SOFT EDGE against the scene (OURS): a camera-facing quad that passes into the
// ground was cut there by the depth test in one hard straight line ("the hard
// horizontal cut" in the Angel's shroud). The quad now fades out over `soft_wu`
// world units in front of whatever is behind it.
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
#include "res://render/vfx_soft.gdshaderinc"
uniform float soft_wu = 1.5;
uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float energy = 1.0;
uniform float seed = 0.0;
uniform float time_s = 0.0;
uniform float shape = 0.0;
uniform float swirl = 0.6;
uniform float stretch = 1.0;
uniform float fade_in = 0.08;
uniform float time_rate = 0.0;
uniform float pulse_amt = 0.0;
uniform vec3 c_core : source_color = vec3(0.85, 0.95, 1.0);
uniform vec3 c_edge : source_color = vec3(0.35, 0.55, 1.0);

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7)) + seed * 13.1) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

void vertex() {
	// Face the camera, keep the node's scale (the billboard of blast_puff).
	mat4 mv = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1],
			INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
	mv = mv * mat4(vec4(length(MODEL_MATRIX[0].xyz), 0.0, 0.0, 0.0),
			vec4(0.0, length(MODEL_MATRIX[1].xyz) * stretch, 0.0, 0.0),
			vec4(0.0, 0.0, length(MODEL_MATRIX[2].xyz), 0.0),
			vec4(0.0, 0.0, 0.0, 1.0));
	MODELVIEW_MATRIX = mv;
	MODELVIEW_NORMAL_MATRIX = mat3(mv);
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	float ang = atan(p.y, p.x);
	// A persistent attachment shares one material and runs on TIME (time_rate
	// 1); a short-lived item is stepped through time_s from the game clock.
	float tt = time_s + TIME * time_rate;
	// Seamless round the centre (OURS): sampled at (atan * 1.6, ...) the noise
	// jumped along atan's -pi/+pi cut (a hard line from the centre to the left);
	// the angle now enters as a point on a circle. See summon_smoke.gdshader.
	float a2 = ang + tt * swirl / 1.6;
	float n = vnoise(vec2(cos(a2), sin(a2)) * 1.6 + vec2(1.0, 0.7) * (r * 3.0 - tt * 0.9) + seed);
	float n2 = vnoise(p * 4.0 + vec2(seed * 3.0, -tt * 1.3));
	float pulse = 1.0 - pulse_amt * (0.5 + 0.5 * sin(tt * 2.3 + seed));
	float a;
	if (shape > 0.5) {
		float w = 0.10 + 0.05 * n;
		a = smoothstep(w, 0.0, abs(r - 0.82)) * (0.65 + 0.35 * n2);
	} else {
		float rr = r + (n - 0.5) * 0.35;
		a = pow(clamp(1.0 - rr, 0.0, 1.0), 1.8) * (0.7 + 0.3 * n2) * smoothstep(1.0, 0.8, r);
	}
	float life = smoothstep(0.0, max(fade_in, 1e-4), age) * (1.0 - smoothstep(0.55, 1.0, age));
	vec3 col = mix(c_edge, c_core, clamp(1.0 - r * 1.3, 0.0, 1.0));
	ALBEDO = col * energy * a * life * pulse;
	ALPHA = 1.0;
	if (soft_wu > 0.0) {
		float soft = vfx_soft_fade(depth_tex, SCREEN_UV, INV_PROJECTION_MATRIX, VERTEX.z, soft_wu);
		ALBEDO *= soft;              // additive: scale the light itself
		ALPHA *= soft;
	}
}
