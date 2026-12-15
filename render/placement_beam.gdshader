// THE PLACEMENT BEAM, depth-sorted (render/PlacementBeam3D.gd).
//
// docs/formats/ground-markers.md 9: FUN_00474870 queues the beam's sixteen
// triangles as ONE display-list item at the depth bucket of the preview's two
// extreme vertices, so it is sorted with the ghost's ground: models and ground
// nearer than the ghost are drawn after it and cover it. Each triangle is
// poly type 8 on BL320 tile 9: a lerp of the destination toward AL0 block 2
// by a 4-bit opacity, done on the 8-bit (display-space) frame.
//
// So this pass does two things a plain transparent material cannot:
//  * DEPTH: every fragment is placed at the ghost's depth (the mesh origin is
//    the ghost point; its corners are screen positions), depth-tested and not
//    written, so whatever the depth buffer holds nearer than the ghost covers
//    the beam and everything farther is drawn over.
//  * BLEND IN DISPLAY SPACE: it reads the frame under it (the screen texture,
//    linear light with the linear exposure-1 tonemap, so sRGB(texel) is the
//    displayed colour), lerps toward the wash in sRGB exactly as the engine's
//    ALPHA table does, and writes the result back as linear. A blend_mix in
//    linear light would move the wash's colour.
shader_type spatial;
render_mode unshaded, cull_disabled, fog_disabled, shadows_disabled, depth_draw_never;

uniform sampler2D screen_tex : hint_screen_texture, filter_nearest;
uniform vec3 wash_srgb = vec3(0.898, 0.863, 0.839);   // AL0 block 2, authored sRGB
uniform float peak_alpha = 0.64;                       // tile 9's opacity at u = 1

varying float opac;

vec3 to_srgb(vec3 c) {
	c = clamp(c, 0.0, 1.0);
	return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), c));
}

vec3 to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

void vertex() {
	// VERTEX.xy: the corner in viewport fractions (0..1, y DOWN); UV.x: the
	// weight toward the apex C (1 at C, 0 on the outline).
	opac = UV.x * peak_alpha;
	vec4 o = PROJECTION_MATRIX * (MODELVIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0));
	if (o.w <= 0.0) {
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	} else {
		float ysgn = PROJECTION_MATRIX[1][1] < 0.0 ? -1.0 : 1.0;
		vec2 ndc = vec2(VERTEX.x * 2.0 - 1.0, (1.0 - VERTEX.y * 2.0) * ysgn);
		POSITION = vec4(ndc, o.z / o.w, 1.0);
	}
}

void fragment() {
	vec3 dst = to_srgb(textureLod(screen_tex, SCREEN_UV, 0.0).rgb);
	ALBEDO = to_linear(mix(dst, wash_srgb, opac));
}
