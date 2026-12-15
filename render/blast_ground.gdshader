shader_type spatial;
// OURS (Ascension Blast and Lightning looks, render/BlastVfx.gd `_add_ground`).
// What an impact does to the GROUND, replacing the old thin expanding circle:
//   * an uneven, DUST-LADEN SHOCKWAVE that expands, thickens, breaks up into
//     clumps and thins to nothing (the front outruns or lags by direction);
//   * a SCORCH SPLASH: a ragged char patch with spatter flung past its edge
//     (Blast), or a small char point with RADIAL BURN STREAKS (Lightning);
//   * a HEAT GLOW that flares and then cools unevenly, patch by patch, with
//     embers that die one at a time (Lightning adds a bright ground flash that
//     decays unevenly and a few blue-white arcs along the streaks).
// None of it is a circle: every radius is read through a domain warp, and the
// MESH (BlastVfx builds it ~1.9x the shock's radius) is larger than anything
// drawn, with a fade before its rim, so no mesh edge ever shows.
// The mesh is seated on the ground and dropped with the curvature when built
// (as the old ring was); this shader only decides what is lit. Premultiplied
// alpha: ALBEDO is the colour already multiplied by coverage, so the char and
// the dust darken/cover the ground while the glow adds light on top.
// RENDER ONLY: `prog` and `life` come from the existing look's own clock.
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled;

uniform float prog : hint_range(0.0, 1.0) = 0.0;   // 0 .. 1 over `life`
uniform float life = 1.5;                          // seconds
uniform float radius = 2.2;                        // the shock's nominal radius, cells
uniform float seed = 0.0;
uniform float mode = 0.0;                          // 0 blast, 1 lightning
uniform float shock_t = 0.75;                      // seconds the shock takes to spread
uniform float scorch_r = 0.62;                      // char patch radius / radius
uniform vec3 c_char : source_color = vec3(0.07, 0.05, 0.04);
uniform vec3 c_dust : source_color = vec3(0.74, 0.60, 0.44);
uniform vec3 c_glow : source_color = vec3(1.0, 0.40, 0.08);
uniform vec3 c_hot : source_color = vec3(1.0, 0.80, 0.45);
uniform float glow_amt = 1.0;
uniform float dust_amt = 1.0;

varying vec2 lp;

void vertex() {
	lp = VERTEX.xz;
}

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7)) + seed * 1.37) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) {
	float s = vnoise(p) * 0.5;
	s += vnoise(p * 2.03 + vec2(17.1, 9.3)) * 0.25;
	s += vnoise(p * 4.07 + vec2(3.7, 41.9)) * 0.125;
	return s / 0.875;
}

void fragment() {
	float t = prog * life;
	bool lit = mode > 0.5;
	vec2 p = lp / radius;
	float rl = length(p);
	// The domain warp every radius below is read through.
	vec2 wv = vec2(fbm(p * 1.5 + vec2(seed, 0.0)), fbm(p * 1.5 + vec2(5.2, seed + 2.0))) - 0.5;
	vec2 q = p + wv * 0.6;
	float r = length(q);
	vec2 dir = q / max(r, 0.001);
	float nrm = fbm(q * 2.3 + vec2(seed * 3.0, 1.3));

	// --- 1. The shockwave: an uneven front, dust clumped and broken.
	float s = clamp(t / shock_t, 0.0, 1.0);
	float rr = (lit ? 1.05 : 0.95) * (1.0 - pow(1.0 - s, 2.2));
	float lag = (fbm(dir * 2.2 + vec2(seed * 2.0, 4.0)) - 0.5) * 0.4 * s;
	float d = r - (rr + lag);
	float wd = mix(lit ? 0.07 : 0.10, lit ? 0.16 : 0.26, s);
	float band = exp(-pow(d / wd, 2.0));
	// Dust hangs behind the front and drifts outward with it.
	float trail = smoothstep(-0.55, 0.0, d) * (1.0 - smoothstep(0.0, 0.08, d));
	float clump = fbm(q * 4.2 + vec2(-t * 0.9, seed * 1.9));
	clump = smoothstep(0.30 + 0.35 * s, 0.72 + 0.28 * s, clump);
	float sfade = (1.0 - s * s) * smoothstep(0.0, 0.05, s);
	float dust = (band * 0.85 + trail * (lit ? 0.18 : 0.42)) * clump * sfade * dust_amt;
	// A hot, thin lead edge while the shock is young, in licks not a line.
	float lead = exp(-pow((d + 0.02) / (wd * 0.45), 2.0))
			* smoothstep(0.35, 0.7, vnoise(q * 5.0 + vec2(seed, t * 2.0)))
			* (1.0 - s) * (1.0 - s);

	// --- 2. The scorch.
	float grow = smoothstep(0.0, 0.14, t);
	float sr = scorch_r * (0.55 + 0.45 * grow);
	float reach = 1.0;
	float streak = 0.0;
	if (lit) {
		// Burn streaks: lobes of reach picked out by angle-free noise of the
		// direction, so a few long scorched rays and short gaps between them.
		float sn = vnoise(dir * 4.6 + vec2(seed, r * 0.8));
		reach = 0.45 + 1.9 * sn * sn;
		streak = smoothstep(0.55, 0.85, vnoise(dir * 11.0 + vec2(r * 2.0, seed + 6.0)));
	}
	float body = 1.0 - smoothstep(0.32 * sr * reach, 0.95 * sr * reach,
			r + (nrm - 0.5) * 0.6 * sr);
	float inner = 1.0 - smoothstep(0.0, 0.5 * sr, r);
	if (lit) {
		body = max(body * 0.9, inner * 0.8) + streak * body * 0.2;
	}
	// Spatter flung past the edge, thrown outward in streaks.
	float thrown = smoothstep(0.62, 0.8, vnoise(dir * 7.0 + vec2(r * 1.8, seed * 2.3)));
	float speck = smoothstep(0.66, 0.82, vnoise(q * 15.0 + vec2(seed, 2.0)));
	float ring = smoothstep(0.45 * sr, 0.85 * sr, r) * (1.0 - smoothstep(1.1 * sr, 1.9 * sr, r));
	float fleck = thrown * speck * ring * (lit ? 0.5 : 1.0);
	float sfade2 = 1.0 - smoothstep(0.55, 1.0, prog);
	float scorch = clamp(body * 0.95 + fleck * 0.8, 0.0, 1.0) * grow * sfade2
			* (0.8 + 0.2 * nrm);

	// --- 3. Heat: flares, then cools unevenly, hot patches lingering.
	float geo = 1.0 - smoothstep(0.0, 0.95 * (lit ? 0.7 : 1.0), r + (nrm - 0.5) * 0.5);
	geo = geo * geo;
	float local_life = 0.25 + 0.75 * fbm(q * 3.0 + vec2(seed * 5.0, 9.1));
	float cool = clamp(1.0 - t / (life * local_life), 0.0, 1.0);
	float flare = 1.0 + 2.0 * exp(-t * (lit ? 22.0 : 12.0));
	float flick = 0.8 + 0.2 * sin(t * 17.0 + hash(floor(q * 6.0)) * 6.283);
	float heat = geo * flare * cool * cool * flick * glow_amt;
	vec3 gcol = mix(c_glow, c_hot, smoothstep(0.5, 1.6, heat));
	vec3 add = gcol * heat * 1.1;
	// Embers in the char, each dying on its own clock.
	float eh = hash(floor(q * 11.0));
	float ember = smoothstep(0.78, 0.93, vnoise(q * 11.0 + vec2(seed * 4.0, 0.0)))
			* smoothstep(0.1, 0.55, body + geo * 0.5)
			* clamp(1.0 - t / (life * (0.25 + 0.7 * eh)), 0.0, 1.0)
			* (0.55 + 0.45 * sin(t * 6.0 + eh * 30.0));
	add += vec3(1.0, 0.5, 0.12) * ember * 2.2;
	if (lit) {
		// The strike's own flash on the ground: blue-white, in blotches that
		// decay at their own rates, plus arcs running out along the streaks.
		float fl = exp(-pow(r / 0.5, 2.0)) * (0.5 + nrm);
		float fdecay = exp(-t * (7.0 + 14.0 * fbm(q * 3.5 + vec2(seed, 2.0))));
		float arcs = streak * exp(-r * 2.2) * exp(-t * 11.0);
		vec3 fcol = mix(vec3(0.45, 0.62, 1.0), vec3(1.0), exp(-r * r * 9.0));
		add += fcol * (fl * fdecay * 2.2 + arcs * 1.6);
		// A thin broken blue-white front on the dust, from the same shock.
		add += vec3(0.5, 0.68, 1.0) * lead * 1.2;
	} else {
		add += c_hot * lead * 1.6;
	}

	// --- 4. Compose (premultiplied): char, dust over it, light on top.
	vec3 dcol = mix(c_dust, c_dust * vec3(1.25, 1.1, 0.9), nrm) ;
	if (lit) {
		dcol = mix(vec3(0.42, 0.45, 0.52), vec3(0.55, 0.62, 0.75), nrm);
	}
	vec3 c = c_char * (0.7 + 0.6 * nrm) * scorch;
	float a = scorch;
	float da = clamp(dust * 1.5, 0.0, 0.85);
	c = dcol * da + c * (1.0 - da);
	a = da + a * (1.0 - da);
	c += add;
	// Nothing reaches the mesh's own rim.
	float m = 1.0 - smoothstep(1.35, 1.7, rl);
	ALBEDO = c * m;
	ALPHA = clamp(a, 0.0, 1.0) * m;
}
