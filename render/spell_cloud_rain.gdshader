// THE SPELL CLOUD's RAIN CURTAINS (OURS, Ascension; render/SpellCloud.gd).
// A handful of tall soft veils hanging from under the cloud (ONE MultiMesh,
// ONE draw call). Each is a vertical quad that turns about the vertical axis to
// face the camera. The fragment is noise stretched DOWN the veil (fine across,
// long down) scrolling downward, so it reads as streaks of falling rain; the
// veil fades in under the cloud, thins to mist toward the ground, and is
// feathered at its sides. Veils near the middle of the cloud (where it is
// thickest and darkest) are denser; each sways and its foot trails the wind.
// Opacity is capped for readability like the cloud's (spell_cloud.gdshaderinc).
//
// Per-instance: transform origin = the veil's top centre (node-local);
// INSTANCE_CUSTOM = (half width wu, height wu, seed 0..1, density 0..1 = how
// dark the cloud is over this veil).
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform float age = 0.0;
uniform float shown = 1.0;
uniform float fade = 1.0;
uniform float flash = 0.0;
uniform float wind = 0.5;          // wu the foot trails the top
uniform vec4 col : source_color = vec4(0.66, 0.72, 0.82, 1.0);

varying vec2 v_uv;      // x -1..1 across, y 0 (top) .. 1 (foot)
varying vec4 v_info;

void vertex() {
	vec4 cu = INSTANCE_CUSTOM;
	vec3 top = MODEL_MATRIX[3].xyz;
	vec3 rgt = INV_VIEW_MATRIX[0].xyz;
	rgt.y = 0.0;
	rgt = normalize(rgt);
	float t = 0.5 - 0.5 * VERTEX.y;
	float sway = sin(age * 0.35 + cu.z * 25.0) * 0.35;
	vec3 w = top + rgt * (VERTEX.x * cu.x) + vec3(0.0, -t * cu.y, 0.0);
	w += rgt * (sway * t * 0.6) + vec3(wind * t * t, 0.0, wind * 0.4 * t * t);
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(dropped(w), 1.0);
	v_uv = vec2(VERTEX.x, t);
	v_info = cu;
}

void fragment() {
	float x = v_uv.x;
	float t = v_uv.y;
	float seed = v_info.z;
	vec2 uv = vec2(x * 0.55 + seed * 7.3, t * 0.16 - age * (0.55 + 0.25 * seed));
	float s1 = texture(noise_tex, uv * vec2(3.0, 1.0)).g;
	float s2 = texture(noise_tex, vec2(uv.x * 7.0 + 0.4, uv.y * 1.7 + seed)).r;
	float streak = smoothstep(0.32, 0.82, s1 * 0.65 + s2 * 0.5 - 0.1);
	float side = 1.0 - smoothstep(0.35, 1.0, abs(x));
	float vert = smoothstep(0.0, 0.18, t) * (1.0 - smoothstep(0.45, 1.0, t));
	float a = streak * side * vert * v_info.w * 0.5;
	vec3 c = col.rgb * (0.55 + 0.45 * (1.0 - t)) + vec3(0.55, 0.68, 1.0) * flash * 0.8;
	ALBEDO = c;
	ALPHA = clamp(a * fade * shown, 0.0, 1.0) * cloud_readable(SCREEN_UV, VIEWPORT_SIZE, -VERTEX.z);
}
