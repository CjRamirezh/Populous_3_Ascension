// THE SHARED COAST FIELD (OURS, Ascension). Included by terrain.gdshader when
// the stylised sea (TERRAIN_WATER_STYLISED), the stylised coast
// (TERRAIN_COAST_STYLISED) or the ground look (TERRAIN_GROUND_FX,
// ground_fx.gdshaderinc) is compiled, so the faithful terrain compiles none of
// it. One RGBA8 texel per grid point, render/SeaDistance.gd:
//   R  distance (cells) from a sea point to the nearest land point, 0 on land.
//   G  signed distance (cells) from the half-way coastline, + at sea.
//   B  signed distance (cells) from the WATERLINE, the outer edge of the
//      walkable shore ring (land + sea-level points touching land), + at sea.
//   A  the ground's cavity, 128 + (alt - 7x7 mean) / 2 (ground_fx.gdshaderinc).

uniform sampler2D sea_dist_tex : filter_linear, repeat_enable;
uniform float sea_dist_cap = 8.0;          // SeaDistance.CAP
uniform float water_turn_frac = 0.0;       // 0..1 between game turns (Main)


// Distance (cells) to the nearest land point, bilinear between grid points.
float sea_dist(vec2 g) {
	return texture(sea_dist_tex, (g + 0.5) / 128.0).r * sea_dist_cap;
}


// All three: x = sea distance, y = signed coast distance, z = signed
// waterline distance.
vec3 sea_field(vec2 g) {
	vec3 t = texture(sea_dist_tex, (g + 0.5) / 128.0).rgb;
	vec2 yz = (t.yz * 255.0 - 127.5) / 127.5 * sea_dist_cap;
	return vec3(t.x * sea_dist_cap, yz);
}


float sea_hash(vec2 p) {
	vec3 q = fract(vec3(p.xyx) * 0.1031);
	q += dot(q, q.yzx + 33.33);
	return fract((q.x + q.y) * q.z);
}


// Value noise with `per_cell` lattice points per cell, periodic over the
// 128-cell torus (so the world seam is invisible). Smooth (quintic) weights:
// spatially coherent at every scale.
float sea_vnoise(vec2 g, float per_cell) {
	vec2 p = g * per_cell;
	float period = 128.0 * per_cell;
	vec2 i = floor(p);
	vec2 f = p - i;
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	vec2 i0 = mod(i, period);
	vec2 i1 = mod(i + 1.0, period);
	float a = sea_hash(vec2(i0.x, i0.y));
	float b = sea_hash(vec2(i1.x, i0.y));
	float c = sea_hash(vec2(i0.x, i1.y));
	float d = sea_hash(vec2(i1.x, i1.y));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}
