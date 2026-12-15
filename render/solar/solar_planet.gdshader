shader_type spatial;
// OURS (Ascension planet select, ui/PlanetSelectAscension.gd): one level's
// world as a lit sphere. Nothing here is decoded; the faithful screen is
// ui/PlanetSelect.gd.
//
// The level map is a 128x128 TORUS; it is wrapped onto the sphere as
// longitude = grid x, latitude = grid y (both tile seamlessly), and the poles,
// where a torus cannot meet a sphere, are hidden under ice caps and haze.
//   alt_tex   the level's own altitudes (R = alt / 1024, float, bilinear):
//             the land/sea test (alt > 0, as the sim's), the relief normal
//   shelf_tex the land mask blurred over ~6 cells: shallow water near coasts
//   ground    plstx<level>: the level's theme ground art at 4 texels a cell
// Lighting is done here (unshaded mode) from the sun's position, so every
// planet shows a terminator facing the sun whatever the camera does.
render_mode unshaded, cull_back, depth_draw_opaque;

uniform sampler2D alt_tex : filter_linear, repeat_enable;
uniform sampler2D shelf_tex : filter_linear, repeat_enable;
uniform sampler2D ground : source_color, filter_linear_mipmap, repeat_enable;
uniform vec3 sun_pos = vec3(0.0);
uniform vec3 ocean_deep : source_color = vec3(0.02, 0.07, 0.16);
uniform vec3 ocean_shallow : source_color = vec3(0.07, 0.30, 0.42);
uniform vec3 atmo : source_color = vec3(0.35, 0.6, 1.0);
uniform float spin = 0.0;           // radians
uniform float cloud_amount = 0.3;
uniform float seed = 0.0;
uniform vec3 sun_colour : source_color = vec3(1.0, 0.93, 0.8);
uniform float exposure = 1.9;
// Settings.solar_planets: 1 = "map" (the plstx image IS the surface, sea and
// land alike, with only the lighting, the relief bump and the atmosphere rim
// on top), 0 = "terrain" (shared oceans, ice caps and clouds over the art).
uniform float map_albedo = 1.0;

varying vec3 obj_n;
varying vec3 world_n;
varying vec3 world_p;

void vertex() {
	obj_n = normalize(VERTEX);
	world_n = normalize((MODEL_MATRIX * vec4(VERTEX, 0.0)).xyz);
	world_p = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

float hash3(vec3 p) {
	p = fract(p * 0.3183099 + vec3(0.71, 0.113, 0.419));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float vnoise(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(hash3(i), hash3(i + vec3(1, 0, 0)), f.x),
			mix(hash3(i + vec3(0, 1, 0)), hash3(i + vec3(1, 1, 0)), f.x), f.y),
		mix(mix(hash3(i + vec3(0, 0, 1)), hash3(i + vec3(1, 0, 1)), f.x),
			mix(hash3(i + vec3(0, 1, 1)), hash3(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

float fbm(vec3 p) {
	float a = 0.5;
	float s = 0.0;
	for (int i = 0; i < 4; i++) {
		s += a * vnoise(p);
		p = p * 2.03 + vec3(1.7, 9.2, 3.1);
		a *= 0.5;
	}
	return s;
}

// A sphere direction -> the torus map (u = grid x / 128, v = grid y / 128).
vec2 map_uv(vec3 n) {
	float lon = atan(n.z, n.x) * 0.15915494 + 0.5;
	float lat = asin(clamp(n.y, -1.0, 1.0)) * 0.31830989 + 0.5;
	return vec2(lon, 1.0 - lat);
}

void fragment() {
	float cs = cos(spin);
	float sn = sin(spin);
	vec3 n = normalize(obj_n);
	vec3 rn = vec3(cs * n.x - sn * n.z, n.y, sn * n.x + cs * n.z);
	vec2 uv = map_uv(rn);
	// Seam-free derivatives: the longitude wraps at u = 0/1, so take the
	// smaller of the two derivative estimates (u and u shifted half a turn).
	vec2 uvb = vec2(fract(uv.x + 0.5), uv.y);
	vec2 dx = dFdx(uv);
	vec2 dy = dFdy(uv);
	vec2 dxb = dFdx(uvb);
	vec2 dyb = dFdy(uvb);
	if (dot(dxb, dxb) + dot(dyb, dyb) < dot(dx, dx) + dot(dy, dy)) {
		dx = dxb;
		dy = dyb;
	}
	// Bicubic-ish smoothing comes from bilinear on the 128 grid plus a
	// half-texel blur of four taps: the altitude field reads smooth, not cellular.
	const float T = 1.0 / 128.0;
	float a0 = textureGrad(alt_tex, uv, dx, dy).r;
	float ax1 = textureGrad(alt_tex, uv + vec2(T * 0.75, 0.0), dx, dy).r;
	float ax0 = textureGrad(alt_tex, uv - vec2(T * 0.75, 0.0), dx, dy).r;
	float ay1 = textureGrad(alt_tex, uv + vec2(0.0, T * 0.75), dx, dy).r;
	float ay0 = textureGrad(alt_tex, uv - vec2(0.0, T * 0.75), dx, dy).r;
	float alt = (a0 * 2.0 + ax1 + ax0 + ay1 + ay0) / 6.0;
	float shelf = textureGrad(shelf_tex, uv, dx, dy).r;
	// Coast detail: a little noise moves the shoreline off the cell lattice.
	float dn = fbm(rn * 18.0 + seed) - 0.5;
	float land = smoothstep(0.0005, 0.012, alt + dn * 0.012);

	vec3 gcol = textureGrad(ground, uv, dx, dy).rgb;
	// The art is dark and low-contrast at this scale; lift it a little and add
	// altitude tone (highlands lighter) and fine grain.
	gcol = pow(gcol, vec3(0.9)) * (0.95 + 0.35 * smoothstep(0.05, 0.7, alt));
	gcol *= 0.9 + 0.2 * fbm(rn * 60.0 + seed * 3.0);

	float depth = clamp(1.0 - shelf * 1.6, 0.0, 1.0);
	vec3 water = mix(ocean_shallow, ocean_deep, smoothstep(0.0, 0.9, depth));
	water *= 0.9 + 0.15 * fbm(rn * 25.0 + vec3(seed));

	// The relief normal from the altitude gradient (in the sphere's tangent
	// frame), so mountains catch the light; the sea stays smooth.
	vec3 east = normalize(cross(vec3(0.0, 1.0, 0.0), n) + vec3(1e-5));
	vec3 north = normalize(cross(n, east));
	float relief = 4.5 * land;
	vec3 wn = normalize(world_n);
	vec3 we = normalize((MODEL_MATRIX * vec4(east, 0.0)).xyz);
	vec3 wno = normalize((MODEL_MATRIX * vec4(north, 0.0)).xyz);
	vec3 bump = normalize(wn - relief * ((ax1 - ax0) * we - (ay1 - ay0) * wno) * 6.0);

	vec3 L = normalize(sun_pos - world_p);
	vec3 V = normalize(CAMERA_POSITION_WORLD - world_p);
	float ndl = dot(bump, L);
	float lit = smoothstep(-0.12, 0.35, ndl) * (0.25 + 0.75 * clamp(ndl, 0.0, 1.0));
	lit = max(lit, 0.0);

	vec3 col = mix(water, gcol, land);

	// Ice caps and polar haze: where the torus pinches.
	float pol = abs(rn.y);
	float ice = smoothstep(0.80, 0.90, pol + (fbm(rn * 9.0 + seed) - 0.5) * 0.12);
	col = mix(col, vec3(0.86, 0.9, 0.95), ice);

	// Clouds: soft drifting banks, lit, casting nothing.
	float cl = fbm(vec3(rn.x * 3.0 + spin * 0.15, rn.y * 6.0, rn.z * 3.0) * 2.2 + seed * 7.0);
	cl = smoothstep(0.52, 0.78, cl) * cloud_amount;
	col = mix(col, vec3(0.95), cl);

	if (map_albedo > 0.5) {
		// The level's own image, as the original wraps it: its sea colour, its
		// land, its coastlines. Only a gentle lift (the art is dark at this
		// size); no shared ocean, no ice, no clouds.
		vec3 art = textureGrad(ground, uv, dx, dy).rgb;
		col = pow(art, vec3(0.8)) * 1.5;
		ice = 0.0;
		cl = 0.0;
		land = smoothstep(0.0005, 0.012, alt);
	}

	vec3 lighting = col * lit * sun_colour * exposure;
	// Sun glint on open water.
	vec3 H = normalize(L + V);
	float spec = pow(max(dot(wn, H), 0.0), 60.0) * (1.0 - land) * (1.0 - cl) * (1.0 - ice);
	lighting += vec3(1.0, 0.92, 0.75) * spec * mix(0.8, 0.3, map_albedo) * step(0.0, dot(wn, L));
	// Night side: a faint cold ambient so the dark limb still reads.
	// A cool fill from the eye: the chase camera sits on the far side of the
	// selected world from the sun (PlanetSelect._targets), so by the sun alone
	// every chosen planet would be a dark disc with a bright crescent.
	float fill = clamp(dot(bump, V), 0.0, 1.0);
	lighting += col * (0.10 + 0.55 * fill * fill) * vec3(0.85, 0.9, 1.0);

	// The atmosphere: a rim brighter on the day side, fading at the terminator.
	float fres = pow(1.0 - clamp(dot(wn, V), 0.0, 1.0), 3.0);
	float day = smoothstep(-0.3, 0.4, dot(wn, L));
	lighting += atmo * fres * (0.15 + 0.85 * day) * mix(0.9, 0.7, map_albedo);

	ALBEDO = lighting;
}
