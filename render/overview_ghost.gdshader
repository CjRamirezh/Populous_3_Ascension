// popTB'S PRIMITIVE FLAG 8 ON THE OVERVIEW: the GHOST TABLE (render/PlanetOverview.gd
// _draw_ghosts; docs/engine/decodes/overview_d3d.md 6.4).
//
// popTB's 8-bit rect fill and sprite blit, under flag 8, rewrite each pixel
// as dst = T[(colour << 8) | dst] (0x51886e..0x51889a), T the 64 KB ghost
// table from data/ghost0-<theme>.dat: ghost[a][b] is the palette entry nearest
// (34 pal[a] + 66 pal[b]) / 100. A pixel two primitives of the mark cover is
// rewritten twice, the second over the first's result.
//
// Each pixel of a ghost mark arrives as a 1-px quad: COLOR's four channels are
// the indices that draw over it, in order (index / 255), UV.x how many. The
// frame under the mark is read back (hint_screen_texture), snapped to its
// nearest palette entry (the frame here is true colour; on the original it IS
// an index), and folded through the table.
shader_type canvas_item;
render_mode blend_disabled;

uniform sampler2D screen_tex : hint_screen_texture, filter_nearest;
uniform sampler2D pal_tex : filter_nearest;     // 256 x 1, the theme's pal0
uniform sampler2D ghost_tex : filter_nearest;   // 256 x 256 R8, row drawn, column under

void fragment() {
	vec3 d = texture(screen_tex, SCREEN_UV).rgb;
	int idx = 0;
	float best = 1e9;
	for (int i = 0; i < 256; i++) {
		vec3 e = texelFetch(pal_tex, ivec2(i, 0), 0).rgb - d;
		float q = dot(e, e);
		if (q < best) {
			best = q;
			idx = i;
		}
	}
	int n = int(UV.x + 0.5);
	vec4 c = COLOR;
	for (int k = 0; k < 4; k++) {
		if (k >= n) {
			break;
		}
		int s = int(c[k] * 255.0 + 0.5);
		idx = int(texelFetch(ghost_tex, ivec2(idx, s), 0).r * 255.0 + 0.5);
	}
	COLOR = vec4(texelFetch(pal_tex, ivec2(idx, 0), 0).rgb, 1.0);
}
