shader_type canvas_item;
// OURS (Ascension Lightning look, "storm"). The strike lights its surroundings:
// an additive wash over the 3D view, strongest round the strike's screen
// position (the land near it) with a lesser lift toward the top of the frame
// (sky and cloud). The terrain and sprites are unlit in this engine, so a
// screen-space term is the cheap way to light them; it is one rect, one pass.
render_mode blend_add;

uniform vec2 centre = vec2(0.5, 0.6);
uniform float aspect = 1.78;
uniform float amount = 0.0;
uniform vec3 tint : source_color = vec3(0.55, 0.68, 1.0);

void fragment() {
	vec2 d = (UV - centre) * vec2(aspect, 1.0);
	float r2 = dot(d, d);
	float local = exp(-r2 * 5.0);
	float sky = smoothstep(0.8, 0.0, UV.y);
	float k = amount * (0.08 + 0.75 * local + 0.25 * sky);
	COLOR = vec4(tint * k, 1.0);
}
