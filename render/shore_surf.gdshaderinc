// SHORE SURF (OURS, Ascension; Settings.shore_waves = "surf").
// Included by terrain.gdshader only under TERRAIN_SHORE_SURF, which
// TerrainMaterial.defines_for sets only alongside TERRAIN_WATER_STYLISED. The
// faithful sea compiles none of it, and "lapping" (the stylised sea's earlier
// shore line, kept for A/B) compiles the earlier code instead.
//
// What it replaces. The lapping line was one thin foam crest that faded in a
// cell offshore, ran to the beach in 1.8 s, twelve times per 256 turns, with a
// phase that changed quickly along the coast (so the crest closed into loops
// and blobs in open water), and a swash that ran up and back in 0.8 s.
//
// The model here is a real beach's, reduced to distance-field arithmetic:
//
//   1. SWELL. A wave starts surf_reach cells offshore at ZERO amplitude: a
//      broad, faint brightening of the water with a darker trough behind it,
//      no foam. It grows and narrows (steepens) as it comes in.
//   2. SHOALING. Its position follows (1 - p * g)^surf_shoal: quick in deep
//      water, slowing toward the beach, the way a real wave slows as it feels
//      the bottom; the curve is aimed surf_run cells past the waterline so the
//      crest still has speed when it lands instead of creeping the last
//      stretch. Because the phase p varies slowly ALONG the coast
//      (surf_spread laps of static, low-frequency value noise), crests arrive
//      obliquely and at different moments on different beaches, and the same
//      exponent turns them parallel to the shore as they land (refraction).
//   3. THE BREAK. The crest whitens only inside surf_break cells of the
//      waterline (further out for a bigger wave). Foam is not a moving line:
//      it is what the crest LEAVES. Every point remembers how long ago the
//      crest passed it (closed form, no state), and the foam there dissolves
//      into lace over surf_linger of a lap.
//   4. SWASH. When the crest lands the water runs up the sand: a quick uprush
//      (30% of the swash), a slow drain back, a foam edge on the way up, a
//      film that thins on the way down, and sand that stays wet and dries.
//   5. SETS. Two trains with different whole numbers of waves per 256 turns
//      (surf_laps: 3 and 4, i.e. about 7.1 s and 5.3 s at normal game speed;
//      the second starts closer in, surf_minor_reach, so it travels no faster),
//      and every wave has its own size (a hash of its index), so arrivals are
//      irregular and some waves barely reach the sand.
//
// The crest travels on the SMOOTH waterline field (sea_field's B), not the
// wobbled / eroded drawn waterline, so an offshore crest is a clean line
// parallel to the coast rather than a copy of every islet.
//
// Everything is a function of the sea's turn counter (0..255 + frac) with whole
// waves per 256 turns, so the low-byte wrap is seamless, and a point's state
// is closed-form: nothing spawns, so nothing can pop in.

uniform vec2 surf_laps = vec2(3.0, 4.0);                    // waves per 256 turns (integers)
uniform float surf_reach : hint_range(1.0, 6.0) = 3.2;      // cells: where a swell first shows
uniform float surf_shoal : hint_range(1.0, 3.0) = 1.7;      // slowing toward the beach
uniform float surf_run : hint_range(0.1, 2.0) = 0.6;        // cells: keeps speed at landing
uniform float surf_break : hint_range(0.2, 2.0) = 1.0;      // cells: where the crest whitens
uniform float surf_spread : hint_range(0.0, 2.0) = 0.6;     // laps of phase along the coast
uniform float surf_swell : hint_range(0.0, 1.0) = 0.3;      // brightness of the unbroken swell
uniform float surf_linger : hint_range(0.05, 0.6) = 0.2;    // foam life, of a lap
uniform float surf_minor : hint_range(0.0, 1.0) = 0.6;      // the second train's size
uniform float surf_minor_reach : hint_range(0.3, 1.0) = 0.7;   // ...and its share of surf_reach
uniform float surf_swash_reach : hint_range(0.0, 2.0) = 0.55;  // cells up the sand
uniform float surf_swash_time : hint_range(0.1, 0.8) = 0.36;   // of a 3-per-256 lap
uniform float surf_dry_time : hint_range(0.05, 1.0) = 0.5;     // of a lap


// One train at a point. x = phase (0 = a swell is born offshore and the last
// crest has just landed; 1 = this crest lands), y = this wave's size,
// z = the size of the wave before it.
vec3 surf_train(float turn, float laps, float phi, float seed) {
	float tl = turn * laps / 256.0 + phi;
	float i = floor(tl);
	float a0 = 0.5 + 0.5 * sea_hash(vec2(mod(i, laps), seed));
	float a1 = 0.5 + 0.5 * sea_hash(vec2(mod(i - 1.0, laps), seed));
	return vec3(tl - i, a0, a1);
}


// The static phase offsets (laps) of the two trains along the coast.
vec2 surf_phi(vec2 g) {
	float n = sea_vnoise(g, 0.3);
	return vec2(n, 1.37 - n) * surf_spread;
}


// One train on the WATER, `e` cells off the smooth waterline (>= 0), born
// `reach` cells out. x = foam (0..1), y = the swell's signed brightness. `tex`
// is foam texture noise (0..1).
vec2 surf_sea(float e, vec3 tr, float tex, float reach) {
	float p = tr.x;
	float rc = reach + surf_run;
	float g = 1.0 - pow(surf_run / rc, 1.0 / surf_shoal);
	float pos = rc * pow(1.0 - p * g, surf_shoal) - surf_run;
	// 1. The swell: born at zero, steepening as it shoals, gone once it breaks.
	float sig = mix(0.45, 0.16, p);
	float u = (e - pos) / sig;
	float v = u - 1.7;
	float swell = (exp(-u * u) - 0.5 * exp(-v * v))
		* smoothstep(0.0, 0.4, p) * (1.0 - smoothstep(0.85, 1.0, p)) * tr.y;
	// 3. Foam the crest leaves. p_pass: the phase at which it crossed `e`.
	float p_pass = (1.0 - pow(clamp((e + surf_run) / rc, 0.0, 1.0), 1.0 / surf_shoal)) / g;
	float s = p - p_pass;                        // > 0: passed this lap
	float age_now = max(s, 0.0);
	float front = smoothstep(-0.1, 0.0, e - pos);
	// The break zone: the crest whitens gradually as the water shallows, and
	// what it leaves lasts longest in the shallows (out where it has only
	// just started to spill, a whitecap is a thin line that is gone at once).
	float zone_now = 1.0 - smoothstep(0.15 * surf_break * tr.y, surf_break * tr.y, e);
	float zone_old = 1.0 - smoothstep(0.15 * surf_break * tr.z, surf_break * tr.z, e);
	float f_now = front * zone_now * tr.y
		* exp(-age_now / (surf_linger * mix(0.3, 1.0, zone_now)));
	float f_old = zone_old * tr.z * exp(-(s + 1.0) / (surf_linger * mix(0.3, 1.0, zone_old)));
	float age = f_now > f_old ? age_now : s + 1.0;
	// Dissolve into lace: the texture breaks the crest along its length, and
	// holes open in it as the foam ages.
	float th = mix(-0.05, 0.55, clamp(age / (2.0 * surf_linger), 0.0, 1.0));
	float foam = max(f_now, f_old) * smoothstep(th, th + 0.4, tex);
	return vec2(foam, swell);
}


// One train on the SAND, `ld` cells inland of the drawn waterline.
// x = wetness (0..1), y = foam (0..1).
vec2 surf_swash(float ld, vec3 tr, float laps, float tex) {
	const float UP = 0.3;                        // share of the swash spent running up
	float T = min(0.8, surf_swash_time * laps / 3.0);   // about the same seconds per train
	float q = tr.x / T;
	float live = step(q, 1.0);
	float reach = surf_swash_reach * tr.y;
	float qu = 1.0 - clamp(q / UP, 0.0, 1.0);
	float shape = q < UP ? 1.0 - qu * qu
		: 0.5 + 0.5 * cos(3.14159265 * clamp((q - UP) / (1.0 - UP), 0.0, 1.0));
	float front = reach * shape * live;
	float cover = (1.0 - smoothstep(front - 0.05, front + 0.04, ld)) * live
		* smoothstep(0.0, 0.05, front);
	// When the draining front uncovered this point, and how dry it is since.
	// The window never exceeds 1 - T of a lap, so the sand is dry again before
	// the next wave's uprush: no step when the wave index changes.
	float x_out = acos(clamp(2.0 * ld / max(reach, 1e-3) - 1.0, -1.0, 1.0)) / 3.14159265;
	float p_out = T * (UP + (1.0 - UP) * x_out);
	float age = fract(tr.x - p_out);
	float dried = (1.0 - smoothstep(0.0, min(surf_dry_time, 1.0 - T), age))
		* (1.0 - smoothstep(0.8 * reach, reach, ld));   // only sand this wave covered
	float fade = 1.0 - smoothstep(0.55 * surf_swash_reach, surf_swash_reach, ld);
	// A soft, broken foam edge on the way up; a thinning film on the way down.
	float lu = (ld - front) / 0.11;
	float lace = smoothstep(0.2, 0.65, tex);
	float line = exp(-lu * lu) * (1.0 - smoothstep(UP, UP + 0.4, q)) * live
		* smoothstep(0.0, 0.05, front) * (0.35 + 0.65 * lace);
	float film = cover * (1.0 - q) * 0.3 * lace;
	return vec2(max(cover, dried), 0.5 * line + film) * fade;
}
