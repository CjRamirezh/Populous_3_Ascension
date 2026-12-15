shader_type spatial;
// OURS (Ascension Convert halo / Teleport beam). A thin wall of light: the
// mesh is an open cylinder (render/vfx/VfxMesh.gd) with UV.x round it and
// UV.y up it. Bright at the foot, fading upward, broken into soft vertical
// streaks that drift up (or down with `dir` -1). `level` 0..1 fades it.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

float sq(float x) {
	return x * x;
}

uniform float time_s = 0.0;
uniform float level = 1.0;
uniform float intensity = 1.0;
uniform float streaks = 24.0;
uniform float dir = 1.0;
uniform vec3 c_foot : source_color = vec3(1.0, 0.82, 0.40);
uniform vec3 c_top : source_color = vec3(1.0, 0.95, 0.80);

float hash(float n) {
	return fract(sin(n * 91.345) * 47453.123);
}

void fragment() {
	float u = UV.x * streaks;
	float id = floor(u);
	float fu = fract(u);
	float h = hash(id);
	float lane = exp(-sq((fu - 0.5) / (0.18 + 0.2 * h)));
	float y = UV.y;
	float run = fract(y * (0.8 + h) - time_s * (0.35 + 0.4 * h) * dir + h * 7.0);
	float pulse = smoothstep(0.0, 0.25, run) * smoothstep(1.0, 0.45, run);
	float vfade = sq(1.0 - y);
	float base = exp(-y * 10.0) * 0.8;
	float k = (lane * pulse * (0.35 + 0.65 * h) * vfade + base) * level;
	ALBEDO = mix(c_foot, c_top, y) * k * intensity;
	ALPHA = 1.0;
}
