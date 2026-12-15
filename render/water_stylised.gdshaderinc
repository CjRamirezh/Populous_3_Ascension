// THE STYLISED SEA (OURS, Ascension; Settings.water_style = "stylised").
// Included by terrain.gdshader only under TERRAIN_WATER_STYLISED, so the
// faithful sea (water_style "original") compiles none of this and pays nothing.
//
// Four layers on one waterline, each built FROM the original's own sea rather than painted over
// it, so every theme keeps its own water (Inferno stays orange):
//
//   0. THE WATERLINE. The water ends at the OUTER edge of the walkable shore
//      ring (sea-level points touching land, which the original draws from
//      bigf0's land row and people walk on): sea_field's B channel. That ring
//      stays land, and because the contour only crosses quads whose corners are
//      all at sea level the water can never climb a slope.
//   1. SHALLOWS. The colour is still bigf0's open-sea row (75) per fragment,
//      disp0 grain and all; a pseudo-depth (distance offshore from that
//      waterline, render/SeaDistance.gd -> sea_dist_tex) scales it by
//      per-theme gains that TerrainMaterial.stylised_sea_tints derives from
//      that same bigf0 colour: lighter and nudged toward green near land, a
//      little darker far out.
//   2. FOAM. A soft band at the waterline whose width breathes with COHERENT
//      value noise, plus a broken line that runs in toward the beach and fades
//      as it lands. Never per-cell white noise: that dithers into stipple at
//      grazing angles (CLAUDE.md). Both fade to their mean when a pixel spans
//      more than about half a cell.
//   3. THE WAVE, SMOOTH. The decoded watdisp shade (`s >> 4` + 16, clamped
//      16..32), with the clamp and the fade0 multiply done PER PIXEL on an
//      unquantised `s`, and `s` interpolated between game turns
//      (water_turn_frac). Same field, same scroll, same turn rate; no
//      quantisation facets, no 12 fps steps. By default `s` itself comes from
//      the vertices (v_wave_s): the mesh's 2x2 subdivision already samples the
//      engine's bilinear field, and the linear interpolation between those
//      samples is indistinguishable from bilinear on screen, at none of the
//      per-pixel cost. wave_exact_px evaluates the corners per fragment
//      instead (16 watdisp fetches a pixel; ~5 ms a frame at 2x render scale
//      on an M1, so off by default). The vertex HEIGHT wave is untouched.
//   4. LIGHT. A restrained grazing-angle sky tint and small glints on the
//      wave's crests.
//
// Everything animated is driven by the sea's own turn counter (water_turn,
// 0..255, + frac), with integer cycles per 256 turns so the engine's low-byte
// wrap is seamless.

// sea_dist_tex / sea_dist / sea_vnoise / water_turn_frac: sea_field.gdshaderinc.
// Per-theme tints, LINEAR, from TerrainMaterial.stylised_sea_tints.
uniform vec3 sea_mean_rgb = vec3(0.02, 0.05, 0.07);
uniform vec3 sea_shallow_gain = vec3(1.8, 2.0, 1.9);
uniform vec3 sea_deep_gain = vec3(0.8);
uniform vec3 sea_foam_rgb = vec3(0.8, 0.85, 0.85);
uniform vec3 sea_sky_rgb = vec3(0.55, 0.6, 0.65);
// Knobs.
uniform float shallow_reach : hint_range(0.5, 8.0) = 3.5;   // cells to the bigf0 colour
uniform float foam_strength : hint_range(0.0, 1.0) = 0.65;
uniform float foam_width : hint_range(0.0, 3.0) = 0.55;     // cells off the coastline
uniform float foam_reach : hint_range(0.0, 4.0) = 1.3;      // where the lapping line starts
uniform float foam_laps = 12.0;                             // laps per 256 turns (integer)
uniform float sky_tint : hint_range(0.0, 1.0) = 0.12;
uniform float glint_strength : hint_range(0.0, 2.0) = 0.2;
uniform bool wave_per_pixel = true;     // false: the vertex shade, as original
uniform bool wave_exact_px = false;     // true: corners fetched per fragment

varying vec2 v_wave_s;                  // s at this turn, s at the next
uniform bool wave_smooth_time = true;


// The engine's `s = a + b` at one integer cell for an explicit turn.
float sea_wave_cell(vec2 c, float turn) {
	float idx = wave_cell_step * (256.0 * c.y + c.x);
	float t = wave_scroll * turn;
	return watdisp_at(idx + t) + watdisp_at(idx - t + wave_phase);
}


// `s` bilerped from the four corners (the engine's own interpolant), for a turn.
float sea_wave_sum(vec2 g, float turn) {
	vec2 b = floor(g);
	vec2 f = g - b;
	vec2 c0 = mod(b, 128.0);
	vec2 c1 = mod(b + 1.0, 128.0);
	float s00 = sea_wave_cell(vec2(c0.x, c0.y), turn);
	float s10 = sea_wave_cell(vec2(c1.x, c0.y), turn);
	float s01 = sea_wave_cell(vec2(c0.x, c1.y), turn);
	float s11 = sea_wave_cell(vec2(c1.x, c1.y), turn);
	return mix(mix(s00, s10, f.x), mix(s01, s11, f.x), f.y);
}


// The same from the vertex-interpolated pair.
float sea_wave_shine_v(vec2 s01) {
	float s = wave_smooth_time ? mix(s01.x, s01.y, water_turn_frac) : s01.x;
	return clamp(s / 16.0 + 16.0, wave_shade_min, wave_shade_max);
}


// The wave's raw shade level (16..32, unquantised) at g, smooth in time.
float sea_wave_shine(vec2 g) {
	float s = sea_wave_sum(g, water_turn);
	if (wave_smooth_time) {
		s = mix(s, sea_wave_sum(g, mod(water_turn + 1.0, 256.0)), water_turn_frac);
	}
	return clamp(s / 16.0 + 16.0, wave_shade_min, wave_shade_max);
}
