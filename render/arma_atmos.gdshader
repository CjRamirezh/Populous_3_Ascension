shader_type spatial;
// OURS (Ascension look of Armageddon; render/ArmageddonVfx.gd). The world's
// atmosphere while the endgame runs: a full-screen quad that reads the depth
// buffer and grades the frame toward a blood-red, smoky dusk — strongest on the
// SKY (no depth), then as a haze that thickens with distance, the near ground
// only warmed and darkened a little so the arena stays readable.
// TWO passes from this one file (ArmageddonVfx swaps the render_mode text, as
// BlastVfx does): pass 0 is blend_mul (a colour grade that keeps every cloud's
// and sprite's shape), pass 1 is blend_mix (the haze and the fiery sky flicker
// laid over it). No screen texture is read, so nothing drawn in the transparent
// pass before this (sprites, particles) is lost.
// `amount` 0..1 fades it in and out; `flash` 0..1 is the apocalypse flicker.
render_mode unshaded, blend_mul, depth_draw_never, depth_test_disabled, cull_disabled, fog_disabled;

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform float pass_id = 0.0;
uniform float amount : hint_range(0.0, 1.0) = 0.0;
uniform float flash = 0.0;
uniform float time_s = 0.0;
uniform float haze_near = 14.0;
uniform float haze_far = 70.0;
uniform vec3 c_sky_top : source_color = vec3(0.30, 0.07, 0.07);
uniform vec3 c_sky_low : source_color = vec3(1.0, 0.42, 0.20);
uniform vec3 c_ground : source_color = vec3(0.92, 0.72, 0.62);
uniform vec3 c_haze : source_color = vec3(0.36, 0.08, 0.05);
uniform vec3 c_flash : source_color = vec3(1.0, 0.50, 0.16);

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

void vertex() {
	// A 2x2 quad straight into clip space: the whole screen, every frame.
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

void fragment() {
	float depth = texture(depth_tex, SCREEN_UV).r;
	vec3 ndc = vec3(SCREEN_UV * 2.0 - 1.0, depth);
	vec4 view = INV_PROJECTION_MATRIX * vec4(ndc, 1.0);
	view.xyz /= view.w;
	float dist = -view.z;
	bool sky = depth <= 1e-6;
	float v = clamp(SCREEN_UV.y * 1.3, 0.0, 1.0);       // 0 top, 1 lower screen
	float n = vnoise(vec2(SCREEN_UV.x * 4.0 + time_s * 0.05, SCREEN_UV.y * 3.0 - time_s * 0.07));
	if (pass_id < 0.5) {
		vec3 m;
		if (sky) {
			m = mix(c_sky_top, c_sky_low, v * v) * (0.8 + 0.4 * n);
		} else {
			m = c_ground;
		}
		ALBEDO = mix(vec3(1.0), m, amount);
		ALPHA = 1.0;
	} else {
		float a = 0.0;
		vec3 col = c_haze;
		if (sky) {
			a = flash * (0.25 + 0.5 * n) * (1.0 - v * 0.6);
			col = c_flash;
		} else {
			float h = smoothstep(haze_near, haze_far, dist);
			a = h * 0.6;
			col = mix(c_haze, c_flash, flash * 0.5);
		}
		ALBEDO = col;
		ALPHA = clamp(a * amount, 0.0, 1.0);
	}
}
