shader_type spatial;
// OURS (Settings.unit_outline "on", render/UnitSprite.gd): the HIGH-VISIBILITY
// OUTLINE of a SPRITE person. One twin quad per body element, drawn behind
// every person: it billboards like a Sprite3D, grows by a constant number of
// SCREEN pixels on every side, and paints only the pixels OUTSIDE the art's
// silhouette that lie within OUT_PX of it - an optional dark inner edge, then the
// owner's solid colour. Nothing it draws overlaps the sprite's own texels, so
// the art is never touched. The quad needs no UVs: it derives the texel it is
// on from its own corner, in the art's pixels, and reads the atlas with
// texelFetch, so a texture region and a whole image are the same thing to it.
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never, skip_vertex_transform;

uniform sampler2D tex : filter_nearest, repeat_disable;
uniform vec4 region = vec4(0.0, 0.0, 1.0, 1.0);   // the element's texels in tex: x y w h
uniform vec4 rect = vec4(0.0, 0.0, 1.0, 1.0);     // billboard rect in world units, y up: x y w h
uniform vec2 flip = vec2(0.0);                    // 1 = mirrored (flip_h / flip_v)
uniform vec3 col = vec3(1.0);                     // LINEAR owner colour

// The STRENGTH (width, opacity, softness) is not set here: UnitSprite.OUTLINE_STYLE
// is the one place it is tuned, and it feeds these through uniforms.
uniform float out_px = 3.0;                      // whole ring, screen px at 1080 high
uniform float dark_px = 1.0;                     // dark inner edge, px (0 = none)
uniform float dark_a = 1.0;                      // its opacity
uniform vec4 ramp = vec4(1.0);                   // colour opacity at ring step 1..4, inner to outer

varying vec2 v_t;             // the fragment's position in the art, texels, y down
varying float v_tpp;          // art texels per screen pixel
varying float v_sc;           // resolution scale

void vertex() {
	vec2 corner = VERTEX.xy;   // 0..1, y 1 = top
	mat4 mv = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1],
		INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
	vec4 c = PROJECTION_MATRIX * (mv * vec4(rect.xy + corner * rect.zw, 0.0, 1.0));
	vec4 c0 = PROJECTION_MATRIX * (mv * vec4(rect.xy + 0.5 * rect.zw, 0.0, 1.0));
	float sc = VIEWPORT_SIZE.y / 1080.0;
	float wpx = abs(rect.z * PROJECTION_MATRIX[0][0] / max(c0.w, 0.0001)) * VIEWPORT_SIZE.x * 0.5;
	float tpp = region.z / max(wpx, 0.0001);
	float pad = (out_px + 1.0) * sc;
	vec2 dir = corner * 2.0 - 1.0;
	c.xy += vec2(dir.x, dir.y * sign(PROJECTION_MATRIX[1][1])) * pad * 2.0 / VIEWPORT_SIZE * c.w;
	v_t = vec2(corner.x * region.z, (1.0 - corner.y) * region.w) + vec2(dir.x, -dir.y) * pad * tpp;
	v_tpp = tpp;
	v_sc = sc;
	POSITION = c;
}

float alpha_at(vec2 t) {
	if (t.x < 0.0 || t.y < 0.0 || t.x >= region.z || t.y >= region.w) {
		return 0.0;
	}
	vec2 f = floor(t);
	f = vec2(flip.x > 0.5 ? region.z - 1.0 - f.x : f.x, flip.y > 0.5 ? region.w - 1.0 - f.y : f.y);
	return texelFetch(tex, ivec2(region.xy + f), 0).a;
}

void fragment() {
	if (alpha_at(v_t) > 0.3) {
		discard;
	}
	float hit = 0.0;   // 1 = within DARK_PX, 2 = within the colour ring
	float step_px = out_px * v_sc / 4.0;
	for (int i = 1; i <= 4; i++) {
		float r = float(i) * step_px * v_tpp;
		float h = alpha_at(v_t + vec2(r, 0.0)) + alpha_at(v_t - vec2(r, 0.0))
			+ alpha_at(v_t + vec2(0.0, r)) + alpha_at(v_t - vec2(0.0, r))
			+ alpha_at(v_t + vec2(r, r) * 0.7071) + alpha_at(v_t - vec2(r, r) * 0.7071)
			+ alpha_at(v_t + vec2(r, -r) * 0.7071) + alpha_at(v_t - vec2(r, -r) * 0.7071);
		if (h > 0.3) {
			hit = float(i);
			break;
		}
	}
	if (hit < 0.5) {
		discard;
	}
	bool dark = hit * out_px / 4.0 <= dark_px + 0.01;
	ALBEDO = dark ? vec3(0.004, 0.004, 0.006) : col;
	ALPHA = dark ? dark_a : ramp[int(hit) - 1];
}
