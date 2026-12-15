shader_type spatial;
// OURS (Ascension planet select): one orbit ring as a flat ribbon in the
// orbital plane, drawn as an anti-aliased line of CONSTANT SCREEN WIDTH plus a
// soft glow. UV.x runs once round the ring (the engine's orbit angle / 360),
// UV.y across the ribbon. The line's width comes from fwidth of the distance
// across, so it stays crisp and the same thickness at every resolution and at
// any tilt; the ribbon itself is only the canvas it is drawn on.
// Additive, depth-tested and never depth-written: rings pass behind planets
// by the z-buffer and dive INTO them where they cross.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;

uniform vec3 colour : source_color = vec3(0.5, 0.35, 0.2);
uniform float core = 0.6;          // line brightness
uniform float glow = 0.25;         // halo brightness
uniform float line_px = 1.4;       // core width in pixels
uniform float half_width = 4.0;    // the ribbon's half width in world units
uniform float head = -1.0;         // a body's orbit position (0..1), < 0 none
uniform float trail = 0.0;         // the comet trail's strength behind it
uniform float trail_dir = 1.0;     // +1: the body moves to increasing u

void fragment() {
	float d = (UV.y - 0.5) * 2.0 * half_width;    // world units from the centre line
	float px = fwidth(d);
	float dp = abs(d) / max(px, 1e-6);               // pixels from the centre line
	float c = 1.0 - smoothstep(line_px * 0.5, line_px * 0.5 + 1.0, dp);
	// The glow falls off in pixels too, so far rings do not turn into smears;
	// fade at the ribbon's own edge so its border never shows.
	float g = exp(-dp / 5.0) * (1.0 - smoothstep(0.7, 1.0, abs(d) / half_width));
	float t = 0.0;
	if (head >= 0.0) {
		float behind = fract((head - UV.x) * trail_dir);
		t = exp(-behind * 14.0) * trail;
	}
	vec3 col = colour * (c * core + g * glow) * (1.0 + t * 3.0);
	ALBEDO = col;
	ALPHA = 1.0;
}
