// THE SPELL CLOUD's SHADOW ON THE GROUND (OURS, Ascension; render/SpellCloud.gd).
// One 32x32 grid mesh, scaled to `extent` and seated on the terrain in the
// vertex shader from a small height texture (the same trick the Hurricane's
// rain uses), dropped with the original's curvature. The fragment is a soft
// dark mask: a radial profile (with an optional clear eye) broken up by tiling
// noise that turns with the cloud's own swirl, so the shadow drifts and shifts
// as the cloud does. Not a Decal on purpose: the first Decal in a scene
// recompiles every scene shader (a measured 12 s stall, TornadoVfx.gd).
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D hmap : filter_nearest;
uniform float hmap_n = 21.0;
uniform vec2 hmap_org = vec2(0.0);    // grid offset of texel (0,0) from the cloud's centre
uniform float extent = 6.0;           // half size of the mesh, wu
uniform float radius = 5.0;           // shadow radius, wu
uniform float clear_r = 0.0;
uniform float strength = 0.0;         // 0..0.7 darkness at full
uniform float age = 0.0;
uniform float swirl = 0.0;
uniform float seed = 0.0;
uniform float lift = 0.07;

varying vec2 v_l;

float texel(vec2 i) {
	ivec2 ii = clamp(ivec2(floor(i)), ivec2(0), ivec2(int(hmap_n) - 1));
	return texelFetch(hmap, ii, 0).r;
}

void vertex() {
	vec3 v = vec3(VERTEX.x * extent, 0.0, VERTEX.z * extent);
	vec2 gp = vec2(v.x, -v.z) - hmap_org;
	vec2 f = fract(gp);
	vec2 i0 = floor(gp);
	float h = mix(mix(texel(i0), texel(i0 + vec2(1.0, 0.0)), f.x),
		mix(texel(i0 + vec2(0.0, 1.0)), texel(i0 + vec2(1.0, 1.0)), f.x), f.y);
	v.y = h + lift;
	v_l = v.xz;
	vec3 w = (MODEL_MATRIX * vec4(v, 1.0)).xyz;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(dropped(w), 1.0);
}

void fragment() {
	float r = length(v_l);
	float ang = cloud_swirl_angle(swirl, age, r);
	vec2 q = cloud_rot(v_l, -ang);
	float n = texture(noise_tex, q * 0.085 + vec2(seed * 1.3, seed * 0.7)).r * 0.62
		+ texture(noise_tex, q * 0.2 + vec2(0.37, seed)).g * 0.38;
	float rad = 1.0 - smoothstep(radius * 0.5, radius, r + (n - 0.5) * radius * 0.55);
	float eye = smoothstep(clear_r * 0.7, clear_r * 1.6 + 0.01, r);
	float a = rad * eye * clamp(0.45 + (n - 0.35) * 1.4, 0.0, 1.0);
	ALBEDO = vec3(0.01, 0.015, 0.035);
	ALPHA = clamp(a * strength, 0.0, 0.8);
}
