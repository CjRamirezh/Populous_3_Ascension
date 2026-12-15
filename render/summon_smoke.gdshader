shader_type spatial;
// OURS (Ascension look of the SUMMONS spells; render/SummonFx.gd). Dark,
// slowly churning smoke on a camera-facing quad, alpha-blended: the Angel of
// Death's shroud and trail, the summoning's dark vortex. An optional ember
// glow (`ember`) burns in the smoke's thin edges.
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled;

// SOFT EDGE against the scene (OURS): a camera-facing quad that passes into the
// ground was cut there by the depth test in one hard straight line ("the hard
// horizontal cut" in the Angel's shroud). The quad now fades out over `soft_wu`
// world units in front of whatever is behind it.
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
#include "res://render/vfx_soft.gdshaderinc"
uniform float soft_wu = 1.5;
uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float opacity = 0.75;
uniform float seed = 0.0;
uniform float time_s = 0.0;
uniform float swirl = 0.5;
uniform float ember = 0.0;
uniform float fade_in = 0.1;
uniform float time_rate = 0.0;
uniform float hollow = 0.0;     // > 0: thin the centre out (an aura round a body)
uniform vec3 c_light : source_color = vec3(0.30, 0.20, 0.34);
uniform vec3 c_dark : source_color = vec3(0.04, 0.02, 0.06);
uniform vec3 c_ember : source_color = vec3(1.0, 0.30, 0.08);

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7)) + seed * 7.3) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) {
	return 0.55 * vnoise(p) + 0.3 * vnoise(p * 2.1 + 3.7) + 0.15 * vnoise(p * 4.3 + 9.1);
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
	float r = length(p);
	float ang = atan(p.y, p.x);
	float tt = time_s + TIME * time_rate;
	// SEAMLESS ROUND THE CENTRE (OURS): the noise used to be sampled at
	// (atan * 1.2, ...), and atan jumps from -pi to +pi along the quad's
	// negative-x axis, so the smoke was cut along one hard horizontal line
	// from the centre out to the left edge ("the hard horizontal cut" in the
	// Angel's aura). The angle now enters as a point on a circle, which has no
	// seam; its radius (1.9*1.5 = 2.85) matches the old circumference's span.
	float a2 = ang + tt * swirl / 1.2;
	vec2 q = vec2(cos(a2), sin(a2)) * 1.9 + vec2(1.0, 0.7) * (r * 2.5 - tt * 0.6);
	float n = fbm(q * 1.5 + seed);
	float d = r + (n - 0.5) * 0.6;
	float a = smoothstep(1.0, 0.25, d) * smoothstep(0.0, max(hollow, 1e-4), d)
			* smoothstep(1.0, 0.8, r);     // never reach the quad's edge
	float life = smoothstep(0.0, max(fade_in, 1e-4), age) * (1.0 - smoothstep(0.5, 1.0, age));
	vec3 col = mix(c_dark, c_light, clamp(n * 1.2 - r * 0.4, 0.0, 1.0));
	// Embers live where the smoke thins out.
	float edge = smoothstep(0.35, 0.0, abs(d - 0.75)) * smoothstep(0.55, 0.85, n);
	col += c_ember * ember * edge * 3.0;
	ALBEDO = col;
	ALPHA = clamp(a * opacity * life, 0.0, 1.0);
	if (soft_wu > 0.0) {
		ALPHA *= vfx_soft_fade(depth_tex, SCREEN_UV, INV_PROJECTION_MATRIX, VERTEX.z, soft_wu);
	}
}
