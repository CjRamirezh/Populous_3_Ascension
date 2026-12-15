// THE STYLISED COAST (OURS, Ascension; Settings.coast_style = "stylised").
// Included by terrain.gdshader only under TERRAIN_COAST_STYLISED, so the
// faithful coast (coast_style "original") compiles none of this and pays
// nothing. It reads the shared field (sea_field.gdshaderinc: G = signed
// distance from the half-way coastline, render/SeaDistance.gd) and changes
// COLOUR only: the simulation's coast is still exactly alt > 0, no vertex
// moves, and picking never sees any of it.
//
// The original's coast is the land side of a cell-stepped edge: the land mask
// switches half-way along each triangle that joins a land point to a sea point,
// so the visible shoreline is a staircase of the grid, and the ground right at
// it is bigf0's lowest land rows, whose dithered grain reads as a ragged,
// blocky fringe. Five layers replace that, each built from the level's own
// bigf0 low-ground colour (TerrainMaterial.stylised_coast_tints keeps its HUE
// and moves only value and saturation, so Inferno's shore stays in its own
// colours):
//
//   1. THE WATERLINE (with the stylised sea only). The visible coastline is the
//      zero contour of the WATERLINE field (sea_field's B), wobbled by coherent
//      value noise (coast_wobble cells). B is measured from the outer edge of
//      the WALKABLE shore: land plus the one-cell ring of sea-level points
//      touching it, which people walk on and the original draws from bigf0's
//      land row. So the original's sandy ring stays land (a beach), and the
//      water ends half-way across the quad beyond it, where the original's
//      ring meets its sea; at the grid's staircase corners the contour cuts
//      across. Because an open-sea point never neighbours land, that quad is
//      always flat at sea level: the water cannot climb a cliff, and a person
//      on any walkable point is drawn on sand. Antialiased by the field's own
//      screen derivative. (Under the original and modern seas, which draw
//      their own shore, the land layers are measured from the alt > 0
//      mid-line instead: G.)
//   2. THE BEACH. On low land (below beach_alt) within beach_width cells of
//      the waterline, the ground fades to its own GRAINLESS colour (bigf0 at
//      the fragment's altitude and baked-sun column, no disp0, averaged down
//      the dithered axis: terrain.gdshader coast_ground_smooth), tinted
//      beach_tint of the way toward the theme's dry sand at that brightness,
//      and keeps beach_grain of the ground's own grain. So the ragged fringe
//      is smoothed, not repainted: the beach has the tone of the land beside
//      it. Never on rock (the cliff blend), never far above the sea.
//   3. WET SAND. A darker strip right at the waterline (wet_width cells), on
//      low ground (wet_alt; with the stylised sea, sea_reach_alt, so on a
//      cliff only its very foot).
//   4. THE SWASH (with the stylised sea only). The sea's lapping foam line
//      (foam_laps per 256 turns, the same phase and noise, so it arrives where
//      the sea's line lands) runs up the beach to swash_reach cells, over
//      ground below sea_reach_alt only (it cannot climb a cliff), leaves a
//      thin foam front, and wets the sand it covered; that sand dries over
//      dry_time of a lap.
//   5. DETAIL, close views only. Faint ripples parallel to the waterline and
//      a sparse pebble speckle, both from coherent noise and both faded out
//      before a pixel spans their period, the way the sea's foam fades.

uniform vec3 coast_dry_rgb = vec3(0.30, 0.22, 0.15);   // LINEAR, per theme
uniform vec3 coast_wet_gain = vec3(0.6, 0.58, 0.55);   // LINEAR wet / dry, per theme
// Knobs. Distances in cells, altitudes in raw Populous units (1024 = full).
uniform float coast_wobble : hint_range(0.0, 0.5) = 0.28;
uniform float beach_width : hint_range(0.0, 4.0) = 1.5;
uniform float beach_alt0 = 40.0;
uniform float beach_alt1 = 120.0;
uniform float beach_strength : hint_range(0.0, 1.0) = 0.85;
uniform float beach_grain : hint_range(0.0, 1.0) = 0.45;  // ground grain kept
uniform float beach_tint : hint_range(0.0, 1.0) = 0.35;   // toward the sand hue
uniform float beach_lift : hint_range(0.8, 1.3) = 1.05;   // sun-bleached
uniform float wet_width : hint_range(0.0, 2.0) = 0.3;
uniform float wet_alt0 = 30.0;
uniform float wet_alt1 = 75.0;
uniform float wet_strength : hint_range(0.0, 1.0) = 0.85;
uniform float swash_reach : hint_range(0.0, 2.0) = 0.5;
// With the stylised sea, raw ALTITUDE (not distance) bounds what the sea wets
// and washes over: on a gentle beach this sits a cell or more inland, on a
// cliff a few pixels up its foot, so neither the swash nor the wet strip can
// climb a cliff face.
uniform float sea_reach_alt0 = 6.0;
uniform float sea_reach_alt1 = 24.0;
uniform float swash_time : hint_range(0.1, 0.9) = 0.45;  // of a lap
uniform float dry_time : hint_range(0.02, 1.0) = 0.3;    // of a lap
uniform float swash_foam : hint_range(0.0, 1.0) = 0.8;
uniform float coast_detail : hint_range(0.0, 1.0) = 0.6;


// Sand in a theme colour, keeping `beach_grain` of the ground's own luminance
// variation about the dry colour (clamped, so a stray dark texel cannot punch
// a hole in the beach).
vec3 coast_sand(vec3 smooth_ground, vec3 ground) {
	const vec3 Y = vec3(0.299, 0.587, 0.114);
	float ls = max(dot(smooth_ground, Y), 1e-4);
	// The theme's dry sand at this point's own brightness, nudged in.
	vec3 tone = coast_dry_rgb * (ls / max(dot(coast_dry_rgb, Y), 1e-4)) * beach_lift;
	vec3 base = mix(smooth_ground, tone, beach_tint);
	float k = clamp(dot(ground, Y) / ls, 0.55, 1.6);
	return base * mix(1.0, k, beach_grain);
}


// The swash over land at `ld` cells inland of the waterline, lap phase `p`
// (0 = the sea's lapping line has just reached the waterline), front reach
// `reach`. x = wetness it leaves (0..1), y = foam on its front.
vec2 coast_swash(float ld, float p, float reach) {
	float T = swash_time;
	float q = clamp(p / T, 0.0, 1.0);
	float live = step(p, T);
	float front = reach * sin(3.14159265 * q) * live;
	// Everything fades out toward the reach, so no line marks where it stops.
	float fade = 1.0 - smoothstep(0.5 * reach, reach, ld);
	// Under the water now (a soft front, not a pixel step).
	float cover = (1.0 - smoothstep(front - 0.03, front + 0.05, ld)) * live;
	// How long ago (in laps) the receding front left this point.
	float p_out = T * (1.0 - asin(clamp(ld / max(reach, 1e-3), 0.0, 1.0)) / 3.14159265);
	float dried = exp(-fract(p - p_out) / dry_time);
	float u = (ld - front) / 0.1;     // x*x, not pow(): pow of a negative base is undefined
	float line = 0.7 * exp(-u * u) * (1.0 - smoothstep(0.35, 0.6, q)) * live;
	float film = cover * 0.25 * (1.0 - q);
	return vec2(max(cover, dried), line + film) * fade;
}


// RAGGED COAST VARIANTS (exploration, 2026-10-27). 0 = the smooth wobble
// above. Every mode keeps the inland push <= coast_rag_in (< 0.5), so a
// walkable point (B <= -0.5) stays land; the seaward push can be larger
// because every quad beyond the waterline is flat at sea level.
//   1 FBM      three octaves, asymmetric: headlands and coves.
//   2 ERODED   1 plus a high-frequency speckle in a thin band at the line,
//              which breaks it into islets and bites like the original's
//              dithered fringe.
//   3 STEPPED  the field read part-way toward the nearest grid point, so the
//              line keeps a memory of the original's cell staircase, with
//              noise rounding the corners.
//   4 STEPPED + ERODED.
uniform int coast_rag_mode = 0;
uniform float coast_rag_out : hint_range(0.0, 1.5) = 0.8;
uniform float coast_rag_in : hint_range(0.0, 0.49) = 0.42;
uniform float coast_rag_freq = 1.6;
uniform float coast_rag_step : hint_range(0.0, 1.0) = 0.75;
uniform float coast_rag_speckle : hint_range(0.0, 1.0) = 0.6;
uniform float coast_rag_contrast = 2.4;

float coast_fbm(vec2 g, float f) {
	return 0.5 * sea_vnoise(g, f) + 0.3 * sea_vnoise(g + 31.0, f * 2.17)
		+ 0.2 * sea_vnoise(g + 57.0, f * 4.63);
}

float coast_push(float d) {
	return d > 0.0 ? d * coast_rag_out : d * coast_rag_in;
}

float coast_ragged(vec2 g, float field, float lod, float fw, bool waterline) {
	float base = field;
	if (coast_rag_mode >= 3) {
		vec2 gs = mix(g, round(g), coast_rag_step);
		vec3 f = sea_field(gs);
		base = waterline ? f.z : f.y;
		// keep the sharp step only where a pixel is smaller than a cell
		base = mix(base, field, lod);
	}
	float n = coast_fbm(g, coast_rag_freq);
	float d = clamp((n - 0.5) * coast_rag_contrast, -1.0, 1.0) * (1.0 - lod);
	float amp = coast_rag_mode >= 3 ? 0.5 : 1.0;
	float s = base - coast_push(d * amp);
	if (coast_rag_mode == 2 || coast_rag_mode == 4) {
		float sp = sea_vnoise(g + 71.0, coast_rag_freq * 5.3);
		float band = exp(-(s * s) / 0.12);
		float fade = 1.0 - smoothstep(0.05, 0.25, fw);
		float k = (sp - 0.5) * 2.0 * coast_rag_speckle * band * fade;
		s -= k > 0.0 ? k * 0.7 : k * 0.4;
	}
	// never push the sea more than half a cell inland: walkable points stay land
	return min(s, base + 0.49);
}
