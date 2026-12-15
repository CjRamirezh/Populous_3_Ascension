shader_type canvas_item;
//
// THE PLANET OVERVIEW'S GLOBE, as the engine draws it — NOT a 3D sphere.
//
// DECODED 2026-10-20/21 from popTB.exe (docs/engine/globe-renderer.md; every
// address below is popTB's). The in-game overview (`FUN_00427d10`) hands the
// flat 128x128 torus to the globe object at 0x670260, which
//
//   * bends it onto a disc with a RATIONAL MAP (`FUN_004d3900`): a cell at
//     grid distance d from the focus lands d * 2Rc / (|d|^2 + c^2) pixels from
//     the disc centre (grid +y UP), c = 40 cells, and cells further than 40
//     are not drawn. There is no bearing term anywhere: grid-north is up.
//   * shades it in SCREEN SPACE per vertex (`0x4d4040..0x4d4130`): a fixed
//     light from the upper right plus a rim glow, quantised to fade0 rows
//     20..63 — there is no black night side.
//   * looks each texel up as `FADE[row][palette index]` (rasteriser mode 5).
//
// This shader inverts the first step per FRAGMENT: from the pixel's offset
// rho from the disc centre it recovers the cell offset r = c (R - sqrt(R^2 -
// rho^2)) / rho (the stereographic inverse of `rho = 2Rc r / (r^2 + c^2)`),
// reads the palette index of the 8-texel ground-tile cache (FUN_00488920,
// built in render/PlanetOverview.gd: bigf0 + disp0 grain + cliff0), computes the section-4 shade from the
// PIXEL's own disc coordinates (the engine does it per vertex and interpolates;
// per pixel is the same function sampled finely), and reads `fade0` for the
// colour.
//
// Everything is in LOGICAL pixels — the engine's screen pixels, before the UI
// layer scales them up — so R = 0.4 * H and the 1.05 / 0.9 constants below
// act on X = (px - cx) / R exactly as the engine's do.
//
// The previous version of this file described `0x40eac0` (the planet-SELECT
// screen's small bodies: AMB 0.2, GAIN -0.95, light (1,-1,1)/sqrt(3), `plsft0`
// row/32) and applied it to a 3D sphere with a night-side floor. That was the
// wrong renderer; nothing of it survives.

uniform sampler2D index_tex : filter_nearest, repeat_enable;  // R8: palette index per TEXEL (overview: 8/cell, popTB's ground-tile cache)
uniform sampler2D fade_tex : filter_nearest, repeat_disable;  // 256 x 64: (index, row) -> colour
uniform vec2 screen_size = vec2(1280.0, 720.0);               // logical px
uniform vec2 centre = vec2(640.0, 360.0);                     // logical px
uniform float radius = 288.0;                                 // R
uniform float view_cells = 40.0;                              // c = V / 512
uniform vec2 focus = vec2(64.0, 64.0);                        // grid cells
uniform float world_size = 128.0;
// The level-start zoom-in (D3DPopTB.exe 0x41cf68, docs/engine/decodes/start_camera.md):
// z = [0x59bc0c] 0..256 lerps every point from its globe position toward the
// flat-map callback's (0x41d260: 18 engine px per cell), and fades the shade
// toward fade0 row 32 (globe-renderer.md section 4). z = 0 is the plain globe.
uniform float zoom = 0.0;
uniform float flat_ppc = 18.0;                                // logical px per cell at z = 256
// OURS (Settings.region_fill, the 3D views' "Fill the window"): the original has
// no mode wider than 4:3, so on a wide window the flat map's 40-cell disc shows
// its left and right rim on the last zoom frames. true carries the flat map past
// the rim (same scale as at the rim) and fades it in over FILL_T0..FILL_T1 of the
// zoom, so the globe is still a round globe early on. false = the decoded disc.
uniform bool fill_window = false;
const float FILL_T0 = 0.6;
const float FILL_T1 = 0.9;
// D3DPopTB.exe's shading of the same S (docs/engine/decodes/overview_d3d.md §5,
// 0x42e5e2..0x42e741): the zoom fade is applied to S itself, then c = S >> 13
// (8 per fade row), the vertex DIFFUSE is grey min(c, 255) modulating the
// texel's palette colour, and the SPECULAR is (c - 0x160)^2 / 200 (max 255)
// added on top once c > 0x160. No FADE table. false = popTB's FADE lookup.
uniform bool d3d_shade = false;
// The rim term's gain: popTB 4.0 (0x56d2ac), D3DPopTB 2.0 (0x58f21c - the D3D
// shade's `fsub 0.9 ; fmul [0x58f21c]` at 0x42e553..0x42e559; overview_d3d.md 5).
uniform float rim_gain = 4.0;
// D3D draws the cache as hardware TEXTURES (each 4x4-cell block one 32x32
// texture of palette COLOURS, overview_d3d.md 5), so the texture unit filters
// the colours bilinearly; popTB indexes FADE per texel (nearest). true =
// fetch the four neighbouring texels, look each up as a colour, and blend.
uniform bool bilinear = false;

// section 4, evaluated at a disc coordinate (X right, Y DOWN, units of R).
// Returns the fade0 row, 20..63. Mirrors PlanetOverview.shade_row(); the suite
// holds the GDScript to the engine and checks this text for the same constants.
float shade_s(vec2 xy) {
	float r2 = dot(xy, xy);
	float a = 0.8 * sqrt(max(1.05 - r2, 0.0)) + 0.4 * xy.x - 0.4 * xy.y;
	float diffuse = max(0.4 * a, -0.2);
	float specular = 0.2 * a * a * a * a;
	float rim = max(0.0, rim_gain * (r2 - 0.9));
	float s = trunc((specular + diffuse + rim + 0.4) * 4194304.0);
	return clamp(s, 1310720.0, 4128768.0);   // 0x140000 .. 0x3f0000
}

int shade_row(vec2 xy) {
	float r2 = dot(xy, xy);
	float a = 0.8 * sqrt(max(1.05 - r2, 0.0)) + 0.4 * xy.x - 0.4 * xy.y;
	float diffuse = max(0.4 * a, -0.2);
	float specular = 0.2 * a * a * a * a;
	float rim = max(0.0, rim_gain * (r2 - 0.9));
	float s = trunc((specular + diffuse + rim + 0.4) * 4194304.0);
	s = clamp(s, 1310720.0, 4128768.0);      // 0x140000 .. 0x3f0000
	return int(floor(s / 65536.0));
}

// The zoomed radial map: rho(r) = (1 - t) 2Rc r / (r^2 + c^2) + t s r, rising
// on 0..c. Inverted by bisection (the closed form above is the t = 0 case).
float zoom_rho(float r, float t) {
	float c = view_cells;
	return (1.0 - t) * 2.0 * radius * c * r / (r * r + c * c) + t * flat_ppc * r;
}

// The palette colour (fade0 row 32, the identity row) of the cache at `cell`,
// filtered bilinearly as D3D's texture unit does it: texel centres at
// (i + 0.5) texels, the torus wrapping the fetch.
vec3 cache_colour_bilinear(vec2 cell) {
	ivec2 sz = textureSize(index_tex, 0);
	vec2 tc = cell / world_size * vec2(sz) - 0.5;
	ivec2 i0 = ivec2(floor(tc));
	vec2 f = tc - floor(tc);
	vec3 col[4];
	for (int k = 0; k < 4; k++) {
		ivec2 q = i0 + ivec2(k & 1, k >> 1);
		q = ((q % sz) + sz) % sz;
		int ix = int(texelFetch(index_tex, q, 0).r * 255.0 + 0.5);
		col[k] = texelFetch(fade_tex, ivec2(ix, 32), 0).rgb;
	}
	return mix(mix(col[0], col[1], f.x), mix(col[2], col[3], f.x), f.y);
}

void fragment() {
	vec2 p = UV * screen_size;
	vec2 o = vec2(p.x - centre.x, centre.y - p.y);       // grid +y is screen UP
	float rho = length(o);
	float t = zoom / 256.0;
	vec2 d = vec2(0.0);
	bool beyond = false;
	if (t <= 0.0) {
		if (rho >= radius) {
			discard;
		}
		if (rho > 0.0001) {
			float r = view_cells * (radius - sqrt(radius * radius - rho * rho)) / rho;
			d = o / rho * r;
		}
	} else {
		float rim = zoom_rho(view_cells, t);
		if (rho >= rim) {
			// |d| < 40 cells bounds the decoded disc. Past it, only with fill_window:
			// the map's slope at the rim is t * flat_ppc (the globe term is flat there).
			if (!fill_window || t <= FILL_T0) {
				discard;
			}
			beyond = true;
			d = o / rho * (view_cells + (rho - rim) / max(t * flat_ppc, 0.001));
		} else if (rho > 0.0001) {
			float lo = 0.0;
			float hi = view_cells;
			for (int i = 0; i < 24; i++) {
				float mid = 0.5 * (lo + hi);
				if (zoom_rho(mid, t) < rho) { lo = mid; } else { hi = mid; }
			}
			d = o / rho * (0.5 * (lo + hi));
		}
	}
	vec2 cell = focus + d;
	// `index_tex` is sampled NEAREST at cell / world_size, so a 1024-wide texture
	// (the overview: 8 texels per cell) and a 512-wide one (the planet-select
	// globe: plstx, four texels per cell) are read by the same line.
	int idx = int(texture(index_tex, cell / world_size).r * 255.0 + 0.5);
	// The shade is taken at the point's GLOBE position (equal to o at t = 0).
	float rr = beyond ? view_cells : length(d);
	vec2 dd = beyond ? d / length(d) * view_cells : d;
	vec2 og = dd * (2.0 * radius * view_cells / (rr * rr + view_cells * view_cells));
	vec2 xy = vec2(og.x, -og.y) / radius;
	if (d3d_shade) {
		float sd = shade_s(xy);
		if (t > 0.0) {
			sd += floor(zoom * 256.0 * (2097152.0 - sd) / 65536.0);
		}
		float c = floor(sd / 8192.0);                 // sar 13
		float dif = min(c, 255.0) / 255.0;
		float spec = c > 352.0 ? min(floor((c - 352.0) * (c - 352.0) / 200.0), 255.0) / 255.0 : 0.0;
		vec3 base = bilinear ? cache_colour_bilinear(cell)
			: texelFetch(fade_tex, ivec2(idx, 32), 0).rgb;            // row 32 = the palette
		COLOR = vec4(min(base * dif + vec3(spec), vec3(1.0)), beyond ? smoothstep(FILL_T0, FILL_T1, t) : 1.0);
	} else {
		int row = shade_row(xy);
		if (t > 0.0) {
			float s = float(row) * 65536.0;
			s += floor(zoom * 256.0 * (2097152.0 - s) / 65536.0);
			row = int(floor(s / 65536.0));
		}
		COLOR = vec4(texelFetch(fade_tex, ivec2(idx, row), 0).rgb, beyond ? smoothstep(FILL_T0, FILL_T1, t) : 1.0);
	}
}
