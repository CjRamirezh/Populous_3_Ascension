// THE GROUND LOOK (OURS, Ascension). Included by terrain.gdshader under
// TERRAIN_GROUND_FX, which TerrainMaterial.defines_for sets when any ground
// look key is on (Main._apply_ground_look, Settings.GROUND_LOOK_KEYS): hollows
// and ridges, moist hollows, worn paths, disturbed earth. It needs the coast
// field's texture and noise (sea_field.gdshaderinc, included first) but NOT the
// stylised sea or coast: with both of those at Original the field is still
// built and this pass still compiles, and with every ground key off none of it
// does. The faithful terrain compiles none of it.
//
// Everything here is colour only, on LAND, before the land/sea mix: the sim's
// altitudes, coast and paths are untouched, and nothing in sim/ reads a field.
//
// Shipped readers (each its own look key, each its own uniform):
//   gfx_cavity   hollows darker, ridges lighter (SeaDistance's A channel:
//                128 + (alt - 7x7 mean) / 2).
//   gfx_moist    the same hollows pull the GRASS a little lusher and the
//                ridges a little drier: a hollow holds water, a ridge dries.
//                Grass only (greener than the theme's soil), so a sand or ash
//                theme never turns green.
//   gfx_wear     worn paths (render/GroundWear.gd): ground people keep
//                crossing wears to the theme's own bare soil and grows back.
//   gfx_disturb  disturbed earth (render/GroundDisturb.gd): ground whose
//                altitude just moved shows as loose dark turned soil, in
//                clods up close, and settles back over ~500 turns.
//
//   scars        (TERRAIN_SCARS, key ground_scars, render/GroundScar.gd) the
//                spell aftermath: soot, wet ground and cooling embers read from
//                ONE world-space texture the effects stamp into. Compiled in
//                only while its own define is set, so the Faithful terrain and
//                every ground look without it carry no code and no tap for it.
//
// EXPLORATION knobs (TERRAIN_GROUND_DEV, compiled only when a `--tu gfx_*`
// override names one, Main._apply_ground_look) stay at the end of the file.
// A uniform toggle cannot compile code out (CLAUDE.md), so a shipped build
// never carries them.

uniform float gfx_cavity = 0.0;
uniform float gfx_moist = 0.0;
uniform float gfx_wear = 0.0;
// 0..1: how far the camera is out (Settings.worn_far); Main._push_wear_far.
uniform float gfx_wear_far = 0.0;
uniform float gfx_disturb = 0.0;
uniform sampler2D wear_tex : filter_linear, repeat_enable;
uniform sampler2D disturb_tex : filter_linear, repeat_enable;
// The theme's own bare soil, LINEAR: the least-green land entries of its bigf0
// ramp (GroundWear.soil_from_bigfade). Only its CHROMA is used.
uniform vec3 wear_soil = vec3(0.42, 0.30, 0.18);
// The wear ramp, in field units 0..1: nothing below lo, full above hi.
uniform float wear_lo = 0.06;
uniform float wear_hi = 0.85;


// Greenness q = (g - r) / (r + g + b) of a linear colour.
float ground_q(vec3 c) {
	return (c.g - c.r) / max(c.r + c.g + c.b, 1e-4);
}


// Grass weight 0..1: green in absolute terms (g over r) AND greener than the
// theme's soil, so a tan dirt beside an orange soil is not grass.
float ground_grass(vec3 c) {
	float q = ground_q(c);
	float qs = ground_q(wear_soil);
	return smoothstep(0.0, 0.06, q) * smoothstep(0.03, 0.12, q - qs);
}


// The cavity, -1 (deep hollow) .. +1 (sharp ridge), from the field's A.
float ground_cavity_at(vec2 g) {
	float cav = (texture(sea_dist_tex, (g + 0.5) / 128.0).a * 255.0 - 128.0) / 40.0;
	return clamp(cav, -1.0, 1.0);
}


// WORN PATHS, by MATERIAL. The worn tone is the LOCAL ground's own, moved:
//   grass (greener than the theme's soil) -> the theme's soil chroma, darker:
//     bare earth in the theme's own palette, not a fixed dirt colour;
//   sand  (as green as the soil or less)  -> the same hue, darker and a
//     little richer: packed, damp footpath sand;
//   snow  (bright and grey)                -> grey-white slush;
//   rock / cliff and burnt or very dark ground -> little or none.
// Never along a fixed chroma axis: that turned pale sand pink.
float wear_amount(float w) {
	return smoothstep(wear_lo, wear_hi, w);
}

vec3 ground_wear(vec3 c, vec2 g, float rock) {
	const vec3 Y = vec3(0.299, 0.587, 0.114);
	float w = texture(wear_tex, (g + 0.5) / 128.0).r;
	if (w <= 0.0) {
		return c;
	}
	// Coherent noise on the AMOUNT, so a path frays at its edge and its
	// middle is not a flat fill.
	float wn = w * (0.75 + 0.5 * sea_vnoise(g + 43.0, 4.0));
	// FAR VIEWS (worn_far): a route a cell wide is a few pixels there, so it
	// starts to show sooner (the same crossings count more), and its tone goes
	// further. Zero up close: the near view is untouched.
	wn *= 1.0 + 1.5 * gfx_wear_far;
	float l = max(dot(c, Y), 1e-4);
	float mx = max(c.r, max(c.g, c.b));
	float sat = (mx - min(c.r, min(c.g, c.b))) / max(mx, 1e-4);
	float k = wear_amount(wn) * gfx_wear * (1.0 - rock)
		* smoothstep(0.015, 0.05, l);                 // burnt / scorched: none
	float sl = max(dot(wear_soil, Y), 1e-4);
	float grass = ground_grass(c);
	float snow = smoothstep(0.62, 0.8, l) * (1.0 - smoothstep(0.04, 0.1, sat));
	// The soil's hue at half its saturation: a theme's least-green ramp entries
	// are its most vivid (orange on a grass theme), and bare trodden earth is
	// duller than that.
	vec3 earth = mix(vec3(1.0), wear_soil / sl, 0.5) * l * 0.78;
	vec3 packed = max(mix(vec3(l), c, 1.04), vec3(0.0)) * 0.80;
	vec3 slush = vec3(l * 0.80) * vec3(0.97, 0.99, 1.03);
	vec3 t = mix(packed, earth, grass);
	t = mix(t, slush, snow);
	// FAR: a darkening of the mottled ground disappears at a few pixels a cell
	// (and a theme whose grass is already soil-coloured gets none of the earth
	// branch), so far out the trail goes LIGHTER and in the soil's own hue: a
	// dusty track that stands out of a dark ground, whatever it was.
	t = mix(t, wear_soil / sl * l * 1.3, 0.75 * gfx_wear_far * (1.0 - snow));
	return mix(c, t, min(k * (1.0 + 0.5 * gfx_wear_far), 1.0));
}


// DISTURBED EARTH. d is 1 on a grid point whose altitude just moved and
// settles linearly to 0 (GroundDisturb). Fresh-turned ground is the theme's
// soil chroma, darker and duller than the surface it replaced, broken into
// clods by two octaves of coherent noise that fade before a pixel spans them
// (no shimmer at mid and far zoom). The patch's edge frays on a third, slow
// octave, and as d falls the earth fades back to what grows there.
vec3 ground_disturb(vec3 c, vec2 g, float rock, float fw) {
	const vec3 Y = vec3(0.299, 0.587, 0.114);
	float d = texture(disturb_tex, (g + 0.5) / 128.0).r;
	if (d <= 0.0) {
		return c;
	}
	float l = max(dot(c, Y), 1e-4);
	float clod = (sea_vnoise(g + 71.0, 5.0) - 0.5) * (1.0 - smoothstep(0.08, 0.2, fw))
		+ 0.7 * (sea_vnoise(g + 77.0, 13.0) - 0.5) * (1.0 - smoothstep(0.03, 0.08, fw));
	// The patch frays on a slow octave and the earth fades with age.
	float dn = d * (0.7 + 0.6 * sea_vnoise(g + 83.0, 2.0));
	float k = smoothstep(0.0, 0.8, dn) * gfx_disturb * (1.0 - rock)
		* smoothstep(0.015, 0.05, l);                 // burnt / scorched: none
	float sl = max(dot(wear_soil, Y), 1e-4);
	vec3 earth = mix(vec3(1.0), wear_soil / sl, 0.6) * l * (0.70 + 0.5 * clod);
	return mix(c, earth, k);
}


#ifdef TERRAIN_SCARS
// SPELL SCARS (render/GroundScar.gd). R char, G wet, B ember heat, one texel a
// cell. The texel field is smooth (a bilinear tap); the NOISE gives it a ragged
// edge and the embers their veins, so a disc stamp never reads as a disc.
//   char : the ground's own luminance pulled to a warm black, patchy at the rim;
//   wet  : darker and a touch richer (rain / meltwater);
//   ember: HDR orange in the char, concentrated in noise veins, so a fresh
//          scorch glows in cracks and cools to plain soot (the bloom threshold
//          is 1.25: only the veins' cores bloom);
//   frost: (A) the Blizzard's rime, pale blue-white, ragged as it melts.
uniform sampler2D scar_tex : filter_linear, repeat_enable;

vec3 ground_scar(vec3 c, vec2 g, float fw) {
	const vec3 Y = vec3(0.299, 0.587, 0.114);
	vec4 s = texture(scar_tex, (g + 0.5) / 128.0);
	if (s.r + s.g + s.b + s.a < 0.004) {
		return c;
	}
	float close = 1.0 - smoothstep(0.08, 0.25, fw);
	float n1 = sea_vnoise(g + 101.0, 2.5);
	float n2 = mix(0.5, sea_vnoise(g + 131.0, 9.0), close);
	float n3 = mix(0.5, sea_vnoise(g + 167.0, 23.0), close);
	float nz = 0.55 * n1 + 0.3 * n2 + 0.15 * n3;
	float l = max(dot(c, Y), 1e-4);
	// WET first (rain falls on soot too).
	float wt = smoothstep(0.04, 0.5, s.g * (0.7 + 0.6 * nz));
	c = mix(c, max(mix(vec3(l), c, 1.12), vec3(0.0)) * 0.6, wt);
	// CHAR: soot, ragged where the field thins.
	float ch = smoothstep(0.05, 0.85, s.r * (0.5 + 1.0 * nz));
	vec3 soot = (vec3(l) * vec3(0.23, 0.195, 0.17) + vec3(0.005, 0.0045, 0.004))
		* (0.55 + 0.9 * n2) * (0.8 + 0.4 * n3);
	c = mix(c, soot, ch * 0.9);
	// EMBERS: veins where a second noise ridges, strongest in the middle of the
	// heat, flickering slowly so a fresh scar looks alive.
	float ridge = 1.0 - abs(2.0 * (0.6 * n1 + 0.4 * sea_vnoise(g + 211.0, 6.0)) - 1.0);
	float vein = smoothstep(0.55, 0.92, ridge);
	float flick = 0.8 + 0.2 * sin(TIME * 9.0 + n1 * 40.0);
	float e = smoothstep(0.03, 0.9, s.b);
	c += vec3(1.0, 0.30, 0.05) * e * (0.12 + 1.9 * vein) * flick * (0.4 + 0.6 * ch);
	// FROST (A, the Blizzard - OURS): a pale blue-white rime, patchy where the
	// field thins (the noise lets the ground show through as it melts), keeping
	// a little of the ground's own light and dark so relief still reads.
	float fr = smoothstep(0.10, 0.95, s.a * (0.35 + 1.1 * nz));
	vec3 rime = vec3(0.66, 0.72, 0.82) * (0.72 + 0.28 * n2) + vec3(l) * 0.30;
	c = mix(c, rime, fr * 0.85);
	return c;
}
#endif


// HOLLOWS AND RIDGES: a brightness term from the cavity, and with gfx_moist a
// colour term on the grass: hollows lusher (greener, a touch more saturated),
// ridges drier (paler, toward the soil's hue).
vec3 ground_relief_tone(vec3 c, vec2 g, float rock) {
	float cav = ground_cavity_at(g);
	if (gfx_cavity > 0.0) {
		c *= clamp(1.0 + cav * 0.32 * gfx_cavity, 0.4, 1.6);
	}
	if (gfx_moist > 0.0) {
		const vec3 Y = vec3(0.299, 0.587, 0.114);
		float grass = ground_grass(c) * (1.0 - rock);
		float l = max(dot(c, Y), 1e-4);
		float sl = max(dot(wear_soil, Y), 1e-4);
		vec3 lush = c * vec3(0.90, 1.05, 0.88);
		vec3 dry = mix(c, mix(vec3(l), wear_soil / sl * l, 0.35), 0.5) * 1.04;
		float t = cav * gfx_moist * grass;
		c = t < 0.0 ? mix(c, lush, -t) : mix(c, dry, t);
	}
	return c;
}


#ifdef TERRAIN_GROUND_DEV
// GROUND EXPERIMENTS (exploration, 2026-10-27/28; `--tu gfx_<name>=<v>`).
//   gfx_micro   fine luminance detail, 6 and 17 per cell, faded out before a
//               pixel spans its period (no shimmer at mid/far zoom).
//   gfx_macro   slow patches (a few cells to ~12) pushed toward lush or dry.
//   gfx_relief  smooth-normal lambert from a fixed sun.
//   gfx_sat     saturation lift of the ground (not rock).
//   gfx_edges   CRISP GRASS EDGES: the ground's greenness (grass vs dirt, from
//               the engine's own colour) is sharpened around a noisy threshold,
//               so patches end in a ragged fringe instead of a blur.
//   gfx_grass / gfx_sand  procedural detail per MATERIAL: blades and clumps
//               where the ground is green, grain and wind ripples where it is
//               sandy. Close zoom only.
//   gfx_cloud   drifting cloud shadows (applied to the whole surface, below).
// gfx_q_grass / gfx_q_dirt: greenness of grass and of dirt, ESTIMATED from
// level 2008 (theme-specific; should come from bigf0).
uniform float gfx_micro = 0.0;
uniform float gfx_macro = 0.0;
uniform float gfx_relief = 0.0;
uniform float gfx_sat = 0.0;
uniform float gfx_edges = 0.0;
uniform float gfx_grass = 0.0;
uniform float gfx_sand = 0.0;
uniform float gfx_cloud = 0.0;
uniform float gfx_q_grass = 0.31;
uniform float gfx_q_dirt = -0.19;
uniform vec3 gfx_sun = vec3(-0.45, 0.8, 0.35);

// Grass fraction 0..1 of a linear ground colour (1 = the level's grass).
float ground_greenness(vec3 c) {
	float q = ground_q(c);
	return clamp((q - gfx_q_dirt) / (gfx_q_grass - gfx_q_dirt), 0.0, 1.0);
}

// Cloud shadow factor (1 = sunlit) at grid point g; drifts with time.
float ground_cloud(vec2 g, float t) {
	vec2 p = g + vec2(0.9, 0.35) * t;
	float n = 0.65 * sea_vnoise(p, 0.07) + 0.35 * sea_vnoise(p + 23.0, 0.19);
	return 1.0 - gfx_cloud * smoothstep(0.52, 0.7, n);
}

vec3 ground_dev(vec3 c, vec2 g, vec3 n, float fw, float rock) {
	const vec3 Y = vec3(0.299, 0.587, 0.114);
	float soil = 1.0 - rock;
	float f = ground_greenness(c);
	float fs = f;
	if (gfx_edges > 0.0) {
		float nn = (sea_vnoise(g + 5.0, 2.6) - 0.5) * 0.6
			+ (sea_vnoise(g + 11.0, 8.0) - 0.5) * 0.3 * (1.0 - smoothstep(0.04, 0.12, fw));
		float h = mix(0.05, 0.45, clamp(fw * 3.0, 0.0, 1.0));
		fs = mix(f, smoothstep(0.5 - h, 0.5 + h, f + nn), gfx_edges);
		// Move the colour along the dirt -> grass axis (chroma and value,
		// ESTIMATED from level 2008's two materials) by the changed amount.
		float dq = (fs - f) * (gfx_q_grass - gfx_q_dirt) * soil;
		float l = max(dot(c, Y), 1e-4);
		vec3 chroma = c / l + vec3(-1.46, 0.88, -0.6) * dq;
		c = max(chroma, vec3(0.0)) * l * exp(-1.12 * dq);
	}
	if (gfx_macro > 0.0) {
		float m = 0.6 * sea_vnoise(g, 0.09) + 0.4 * sea_vnoise(g + 13.0, 0.27);
		float t = clamp((m - 0.5) * 2.6, -1.0, 1.0) * gfx_macro;
		vec3 lush = vec3(0.86, 1.06, 0.80);
		vec3 dry = vec3(1.10, 1.02, 0.86);
		c *= t > 0.0 ? mix(vec3(1.0), lush, t) : mix(vec3(1.0), dry, -t);
	}
	if (gfx_sat > 0.0) {
		float l = dot(c, Y);
		c = max(mix(vec3(l), c, 1.0 + gfx_sat * soil), vec3(0.0));
	}
	float close = 1.0 - smoothstep(0.08, 0.25, fw);
	if (gfx_grass > 0.0 && close > 0.0) {
		// Blades: noise stretched 5:1 along a direction that turns slowly
		// over the field, so tufts lean different ways; clumps darker.
		float a = 6.2831853 * sea_vnoise(g + 3.0, 0.6);
		mat2 r = mat2(vec2(cos(a), sin(a)), vec2(-sin(a), cos(a)));
		vec2 q = r * g;
		float blade = sea_vnoise(vec2(q.x * 11.0, q.y * 2.2), 1.0);
		float clump = sea_vnoise(g + 31.0, 1.6);
		float k = 1.0 + ((blade - 0.5) * 0.9 - (clump - 0.5) * 0.5) * gfx_grass * close;
		vec3 tip = vec3(1.06, 1.04, 0.82);   // sun-yellowed blade tips
		c *= mix(vec3(1.0), mix(vec3(k), tip * k, smoothstep(0.62, 0.8, blade) * 0.6),
			fs * soil);
	}
	if (gfx_sand > 0.0 && close > 0.0) {
		// Grain: two fine octaves; ripples: bands across a wind direction,
		// bent by low noise, only on fairly flat ground.
		float grain = (sea_vnoise(g + 7.0, 8.0) - 0.5) + 0.6 * (sea_vnoise(g + 9.0, 19.0) - 0.5);
		float bend = sea_vnoise(g + 19.0, 0.5) * 2.5;
		float rip = sin(6.2831853 * (dot(g, vec2(0.8, 0.6)) * 1.6 + bend));
		rip = rip * rip * sign(rip);   // sharper crests, wider troughs
		float flat_ = smoothstep(0.82, 0.95, n.y);
		float k = 1.0 + (grain * 0.3 + rip * 0.16 * flat_) * gfx_sand * close;
		c *= mix(1.0, k, (1.0 - fs) * soil);
	}
	if (gfx_micro > 0.0) {
		float f1 = 1.0 - smoothstep(0.05, 0.16, fw);
		float f2 = 1.0 - smoothstep(0.02, 0.06, fw);
		float d = (sea_vnoise(g + 3.0, 6.0) - 0.5) * f1
			+ 0.7 * (sea_vnoise(g + 9.0, 17.0) - 0.5) * f2;
		c *= 1.0 + d * 0.35 * gfx_micro;
	}
	if (gfx_relief > 0.0) {
		float k = max(dot(n, normalize(gfx_sun)), 0.0);
		c *= mix(1.0, 0.62 + 0.55 * k, gfx_relief);
	}
	return c;
}
#endif


// The whole ground pass, on the land colour before the land/sea mix.
vec3 ground_fx(vec3 c, vec2 g, vec3 n, float fw, float rock) {
#ifdef TERRAIN_GROUND_DEV
	c = ground_dev(c, g, n, fw, rock);
#endif
	if (gfx_wear > 0.0) {
		c = ground_wear(c, g, rock);
	}
	if (gfx_disturb > 0.0) {
		c = ground_disturb(c, g, rock, fw);
	}
	if (gfx_cavity > 0.0 || gfx_moist > 0.0) {
		c = ground_relief_tone(c, g, rock);
	}
#ifdef TERRAIN_SCARS
	// Last: a scar is on TOP of paths, earth and hollows (it burnt them).
	c = ground_scar(c, g, fw);
#endif
	return c;
}
