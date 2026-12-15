shader_type spatial;
// OURS (Ascension planet select): the near starfield, one MultiMesh of
// camera-facing points in a shell around the system, so they PARALLAX as the
// camera glides. Each point is a fixed size in PIXELS (crisp at any
// resolution); INSTANCE_CUSTOM = (colour rgb, size px + twinkle phase).
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;

varying vec4 custom;

void vertex() {
	custom = INSTANCE_CUSTOM;
	vec4 c = VIEW_MATRIX * MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0);
	vec4 clip = PROJECTION_MATRIX * c;
	float size_px = floor(custom.a);
	clip.xy += VERTEX.xy * 2.0 * size_px * 2.0 / VIEWPORT_SIZE * clip.w;
	POSITION = clip;
}

void fragment() {
	float size_px = floor(custom.a);
	float phase = fract(custom.a) * 6.2831;
	vec2 p = (UV - 0.5) * 2.0 * 2.0 * size_px;    // pixels from the centre
	float r = length(p);
	float core = exp(-r * r / max(size_px * 0.35, 0.35));
	float halo = exp(-r / max(size_px * 0.9, 0.6)) * 0.25;
	float tw = 0.75 + 0.25 * sin(TIME * (1.3 + fract(phase * 3.1) * 2.0) + phase);
	ALBEDO = custom.rgb * (core + halo) * tw;
	ALPHA = 1.0;
}
