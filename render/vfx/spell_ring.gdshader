shader_type spatial;
// OURS (Ascension spell-shot look "sparkle", Settings.sparkle_plus "burst").
// The landing ring: a flat quad on the ground at the arrival, drawn as a thin
// expanding circle of light broken into glints, in the spell's colour. The
// node's scale grows it (render/vfx/SpellShotVfx.gd _burst); `age` 0..1 thins
// and fades it.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float age = 0.0;
uniform float intensity = 1.0;
uniform float glints = 14.0;          // bright beads round the ring
uniform vec3 c_core : source_color = vec3(1.0, 0.96, 0.80);
uniform vec3 c_glow : source_color = vec3(1.0, 0.72, 0.22);

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float d = length(p);
	float w = mix(0.10, 0.03, age);
	float ring = exp(-pow((d - 0.82) / w, 2.0));
	float fill = smoothstep(0.82, 0.0, d) * 0.12 * (1.0 - age);
	float ang = atan(p.y, p.x);
	float bead = pow(0.5 + 0.5 * sin(ang * glints + age * 3.0), 6.0);
	float fade = (1.0 - age) * (1.0 - age);
	vec3 col = c_glow * (ring * (0.45 + 0.55 * bead) + fill)
			+ c_core * ring * bead * 0.9;
	ALBEDO = col * fade * intensity;
	ALPHA = 1.0;
}
