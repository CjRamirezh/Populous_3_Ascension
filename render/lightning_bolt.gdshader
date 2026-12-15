shader_type spatial;
// OURS (Ascension Lightning look, Settings.lightning_vfx = glow/strike/storm).
// One camera-facing ribbon per bolt segment, UV.x across the stroke (0..1). The
// cross-section is the whole look: a white-hot core, a violet-blue body and a
// long soft halo, summed additively so overlapping joints glow brighter, as a
// real discharge does. `intensity` carries the per-frame flicker and the fade.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float intensity = 1.0;
uniform vec3 c_glow : source_color = vec3(0.40, 0.55, 1.0);
uniform vec3 c_core : source_color = vec3(1.0, 1.0, 1.0);

void fragment() {
	float x = abs(UV.x * 2.0 - 1.0);
	float core = exp(-pow(x / 0.085, 2.0));
	float body = exp(-pow(x / 0.20, 2.0));
	float halo = exp(-x * 3.2);
	float edge = smoothstep(1.0, 0.7, x);
	vec3 col = c_core * core * 1.6 + c_glow * (body * 1.1 + halo * 0.55);
	ALBEDO = col * edge * intensity;
	ALPHA = 1.0;
}
