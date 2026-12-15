// THE DRAG BAND'S FILL, drawn from the engine's own mesh (render/DragBandFill.gd,
// geometry sim/DragBandMesh.gd = FUN_00422fc0; docs/formats/ground-markers.md
// 12.10). Only the triangles the emitter keeps reach this pass: the node drops
// every triangle whose screen cross product is <= 0, as FUN_00423900 flags
// +0x43 and the 0x1b drawer skips it (0x46b30d), so the band is one-sided.
//
// Each triangle is poly type 0x1b on BL320 tile 15 (the plain-fill piece, one
// per map cell, unturned, opacity 5..7 / 15), a lerp of the destination toward
// AL0 block 2 done on the 8-bit display frame. As in placement_beam.gdshader,
// that lerp is done here in sRGB on the screen copy, then written back linear;
// a blend_mix in linear light would move the wash's colour.
//
// DEPTH: the vertices sit on the drawn ground, so every fragment is pulled
// `depth_pull` world units toward the camera (ESTIMATED: large enough to clear
// the ground it lies on, small enough that a hill in front still covers it;
// the engine depth-SORTS the triangle by bucket instead of testing per pixel).
shader_type spatial;
render_mode unshaded, cull_disabled, fog_disabled, shadows_disabled, depth_draw_never;

uniform sampler2D screen_tex : hint_screen_texture, filter_nearest;
uniform sampler2D marker_sheet : filter_linear, repeat_disable;
uniform float marker_layers = 21.0;
uniform float marker_fill_layer = 8.0;
uniform vec3 marker_rgb = vec3(0.898, 0.863, 0.839);
uniform float depth_pull = 0.05;

vec3 to_srgb(vec3 c) {
	c = clamp(c, 0.0, 1.0);
	return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), c));
}

vec3 to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

void vertex() {
	vec4 v = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	float d = length(v.xyz);
	if (d > depth_pull * 2.0) {
		v.xyz *= (d - depth_pull) / d;
	}
	POSITION = PROJECTION_MATRIX * v;
}

void fragment() {
	// UV is the grid coordinate (unwrapped across the band): one fill piece
	// per cell, the same lookup as terrain.gdshader's drag fill.
	vec2 ab = fract(mod(UV, 128.0));
	vec2 fuv = (0.5 + vec2(ab.x, 1.0 - ab.y) * 31.0) / 32.0;
	float fa = texture(marker_sheet, vec2(fuv.x, (marker_fill_layer + fuv.y) / marker_layers)).a;
	vec3 dst = to_srgb(textureLod(screen_tex, SCREEN_UV, 0.0).rgb);
	ALBEDO = to_linear(mix(dst, marker_rgb, fa));
}
