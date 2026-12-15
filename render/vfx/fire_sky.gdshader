// OURS (Ascension "skyfire" Firestorm / "inferno" Volcano). One screen rect over
// the 3D view, PREMULTIPLIED: alpha darkens what is behind it (the smoke pall,
// heaviest at the top of the frame and away from the fire) and rgb ADDS a red
// under-glow centred on the fire's screen point. amount 0 = no effect at all.
shader_type canvas_item;
render_mode blend_premul_alpha;

uniform vec2 centre = vec2(0.5, 0.6);
uniform float aspect = 1.7778;
uniform float amount = 0.0;
uniform float radius = 0.35;
uniform vec3 c_smoke : source_color = vec3(0.11, 0.07, 0.06);
uniform vec3 c_glow : source_color = vec3(1.0, 0.32, 0.07);

void fragment() {
	vec2 d = (UV - centre) * vec2(aspect, 1.0);
	float r = length(d);
	float glow = exp(-pow(r / max(radius, 0.01), 2.0));
	float dark = amount * 0.62 * (0.55 + 0.45 * smoothstep(0.0, 1.1, r));
	dark *= mix(1.25, 0.8, UV.y);
	dark *= 1.0 - 0.7 * glow;
	vec3 add = c_glow * glow * amount * 0.16;
	COLOR = vec4(c_smoke * dark + add, clamp(dark, 0.0, 0.85));
}
