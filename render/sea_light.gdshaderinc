// SUN AND SKY ON THE SEA (OURS, Ascension; Settings.sea_light). Included by
// terrain.gdshader under TERRAIN_SEA_LIGHT, only beside the stylised sea.
//
// The stylised sea keeps bigf0's own colour; this adds the two things a surface
// of water does to light. Small ripples tilt the surface, and through them:
//   * the SKY, by Fresnel: more of its colour the flatter you look;
//   * the SUN: sparkles that gather into a path on the water when you face it.
//
// The ripples are three octaves of periodic noise, each turned its own way and sliding
// round a small circle a whole number of times over the sea's 256 turns, so
// neither the map seam nor the counter's wrap shows; sliding past each other
// they make and break crests, which is the twinkle. (Sine waves were tried:
// however they are mixed, the sparkles line up in a lattice.) A ripple too fine
// for a pixel fades out and its slope goes into the highlight's WIDTH instead,
// so distant water glows softly where near water sparkles, and nothing shimmers.

uniform vec3 sea_sun = vec3(0.5774, 0.5774, -0.5774);   // toward the sun, world
uniform vec3 sea_refl_rgb = vec3(0.5, 0.6, 0.7);        // the sky it mirrors, linear
uniform vec3 sea_sun_rgb = vec3(1.0, 0.88, 0.66);
uniform float sea_refl = 0.5;                           // share of the Fresnel term
uniform float sea_glitter = 0.65;

const vec2 SEA_LATTICE[3] = vec2[3](     // turn and scale (sea_ripple_grad): 1.4, 3.2, 8.1 points a cell
	vec2(1.0, 1.0), vec2(3.0, 1.0), vec2(7.0, -4.0));
const vec3 SEA_RIPPLE[3] = vec3[3](      // slope, slide radius (cells), laps
	vec3(0.072, 0.55, 3.0), vec3(0.085, 0.40, -4.0), vec3(0.10, 0.28, 5.0));
const float SEA_GLOSS = 1800.0;          // the sharpest highlight's exponent


// The gradient of a Perlin noise at grid point g, along g's axes, in lattice
// units. The lattice is m.x, m.y turned and scaled: p = (a x - b y, b x + a y).
// Whole numbers a, b keep it periodic over the 128-cell map at any angle.
// (Value noise will not do: its slope is zero along every lattice line, and the
// sparkles then draw the lattice as a grid of straight strokes.)
vec2 sea_pgrad(vec2 i) {
	float h = sea_hash(mod(i, 128.0));
	return vec2(h, fract(h * 61.0)) * 2.0 - 1.0;
}


vec2 sea_ripple_grad(vec2 g, vec2 m) {
	vec2 p = vec2(m.x * g.x - m.y * g.y, m.y * g.x + m.x * g.y);
	vec2 i = floor(p);
	vec2 f = p - i;
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	vec2 du = 30.0 * f * f * (f * (f - 2.0) + 1.0);
	vec2 ga = sea_pgrad(i);
	vec2 gb = sea_pgrad(i + vec2(1.0, 0.0));
	vec2 gc = sea_pgrad(i + vec2(0.0, 1.0));
	vec2 gd = sea_pgrad(i + vec2(1.0, 1.0));
	float va = dot(ga, f);
	float vb = dot(gb, f - vec2(1.0, 0.0));
	float vc = dot(gc, f - vec2(0.0, 1.0));
	float k = va - vb - vc + dot(gd, f - vec2(1.0, 1.0));
	vec2 r = ga + u.x * (gb - ga) + u.y * (gc - ga) + u.x * u.y * (ga - gb - gc + gd)
		+ du * (u.yx * k + vec2(vb, vc) - va);
	return vec2(m.x * r.x + m.y * r.y, m.x * r.y - m.y * r.x) / length(m);
}


// xy: the ripples' slope at grid point g; z: the slope variance lost to pixels
// `fw` cells wide.
vec3 sea_ripples(vec2 g, float fw) {
	float t = 6.2831853 * (water_turn + water_turn_frac) / 256.0;
	vec3 r = vec3(0.0);
	for (int i = 0; i < 3; i++) {
		vec3 w = SEA_RIPPLE[i];
		float keep = 1.0 - smoothstep(0.2, 0.6, length(SEA_LATTICE[i]) * fw);
		if (keep > 0.0) {
			float a = t * w.z + 2.1 * float(i);
			r.xy += sea_ripple_grad(g + w.y * vec2(cos(a), sin(a)) + 0.37 * float(i),
				SEA_LATTICE[i]) * (w.x * keep);
		}
		r.z += 0.42 * w.x * w.x * (1.0 - keep * keep);
	}
	return r;
}


// `c` (linear) with the light on it. v: unit, surface to eye, world. open: 0 at
// the waterline, 1 offshore.
vec3 sea_light(vec3 c, vec2 g, vec3 v, float fw, float open) {
	vec3 r = sea_ripples(g, fw);
	vec3 n = normalize(vec3(-r.x, 1.0, r.y));               // grid y runs along -Z
	float ndv = clamp(dot(n, v), 0.0, 1.0);
	float fres = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);
	c = mix(c, sea_refl_rgb, clamp(fres * sea_refl, 0.0, 1.0) * open);
	float gloss = SEA_GLOSS / (1.0 + SEA_GLOSS * r.z);
	float ndh = max(dot(n, normalize(v + normalize(sea_sun))), 0.0);
	// The gain falls with the width, so spreading a highlight does not add light.
	float sun = pow(ndh, gloss) * (0.12 + 0.88 * gloss / SEA_GLOSS);
	return c + sea_sun_rgb * (sun * sea_glitter * open);
}
