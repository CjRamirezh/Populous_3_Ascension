// OURS (Ascension Firestorm/Volcano looks, render/vfx/). Heat light on the
// ground: an additive, flickering glow over a seated mesh (FireKit.ground_disc,
// UV = offset from the centre in cells), dropped with the terrain's curvature
// uniforms. The scene's terrain is unlit, so this is how a fire lights the land
// round it. HDR, so the bloom catches its hottest middle.
//
// THE SHAPE IS NOT A CIRCLE. A radial falloff from a centre reads as a round
// orange disc laid on the ground, which is what fire never looks like. So:
//   * the heat is a FIELD: with `spot_count` > 0 it is the sum of soft lumps,
//     one per burning spot (Firestorm passes its meteors' landing points), plus
//     an optional square CARPET (`carpet_half`, the sim's own 6x6 area); with
//     neither it is one lump of `radius` at the centre (an impact, a vent);
//   * the field is read through a slowly drifting DOMAIN WARP, so every
//     iso-line wanders;
//   * flame TONGUES: the heat is multiplied by noise that streams across the
//     ground, then pushed through a soft threshold, so the edge breaks into
//     lobes and gaps rather than a ramp;
//   * FLICKER in brightness (a whole-fire breath plus local licks) and in shape
//     (the tongue noise moves);
//   * EMBERS: sparse hot points in the burnt part, each pulsing on its own.
// `mesh_r` (or `radius` when 0) is the mesh's own radius: everything fades to
// zero before it, so the mesh edge never shows. Give the mesh room past the
// warped lump, or the rim fade itself draws a circle.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled,
	world_vertex_coords;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

uniform float time_s = 0.0;
uniform float radius = 3.0;               // the lump's radius
uniform float mesh_r = 0.0;               // the mesh's radius (0: = radius)
uniform float inner = 0.15;               // flat-topped core as a fraction of radius
uniform float intensity = 0.0;
uniform float seed = 0.0;
uniform float warp = 1.0;                 // domain warp, in cells per radius-3 fire
uniform float embers = 1.0;
uniform vec3 c_glow : source_color = vec3(1.0, 0.42, 0.10);
uniform vec3 c_core : source_color = vec3(1.0, 0.72, 0.30);
// The heat field (Firestorm). xy = offset in cells, z = heat 0..1, w = radius.
uniform float carpet_half = 0.0;
uniform float carpet_heat = 0.3;
uniform int spot_count = 0;
uniform vec4 spots[16];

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

void vertex() {
	if (curve_k > 0.0) {
		vec2 d = VERTEX.xz - curve_focus;
		float xv = dot(d, curve_right_w);
		float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * VERTEX.y;
		float drop = curve_k * (xv * xv + zv * zv);
		VERTEX -= drop * vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
	}
}

void fragment() {
	vec2 p = UV;
	float t = time_s;
	bool field = spot_count > 0 || carpet_half > 0.0;
	// Noise runs in cells; a small impact gets a proportionally finer pattern.
	float sc = field ? 1.0 : clamp(3.0 / max(radius, 0.5), 1.0, 2.5);
	vec2 ps = p * sc;
	// 1. Domain warp: the iso-lines wander and drift.
	vec2 wv = vec2(fbm(ps * 0.42 + vec2(seed * 3.1, t * 0.13)),
			fbm(ps * 0.42 + vec2(7.3 - seed, -t * 0.11))) - 0.5;
	vec2 q = p + wv * (warp * 1.9 / sc);
	// 2. The heat.
	float heat = 0.0;
	if (field) {
		if (carpet_half > 0.0) {
			// A rounded square, its corners eaten by the warp.
			vec2 b = abs(q) - vec2(carpet_half - 1.2);
			float d = length(max(b, 0.0)) + min(max(b.x, b.y), 0.0);
			heat += carpet_heat * (1.0 - smoothstep(-0.8, 1.2, d));
		}
		for (int i = 0; i < 16; i++) {
			if (i >= spot_count) {
				break;
			}
			vec4 s = spots[i];
			vec2 dd = (q - s.xy) / max(s.w, 0.1);
			heat += s.z * exp(-dot(dd, dd) * 1.6);
		}
	} else {
		float r = length(q) / radius;
		heat = 1.0 - smoothstep(inner, 0.85, r);
		heat *= heat;
	}
	// 3. Flame tongues streaming across the ground, and a soft threshold.
	float tongue = fbm(ps * 0.95 + vec2(seed * 1.7 + t * 0.21, -t * 0.62));
	float lick = vnoise(ps * 2.3 + vec2(-t * 1.6, t * 1.1));
	float shaped = heat * (0.2 + 1.6 * tongue * tongue) * (0.75 + 0.5 * lick);
	float k = smoothstep(0.12, 0.85, shaped);
	// Nothing reaches the mesh's own rim.
	float mr = mesh_r > 0.0 ? mesh_r : radius;
	k *= 1.0 - smoothstep(mr * 0.8, mr * 0.98, length(p));
	// 4. Flicker: the whole fire breathes, each patch licks on its own.
	float breath = 0.78 + 0.22 * sin(t * 7.1 + seed) * sin(t * 3.3 + seed * 2.0)
			+ 0.18 * (vnoise(vec2(t * 2.7, seed)) - 0.5);
	vec3 col = mix(c_glow, c_core, smoothstep(0.45, 1.2, shaped));
	// 5. Embers: sparse points in the hot part, each with its own pulse.
	float speck = smoothstep(0.86, 0.97, vnoise(p * 5.5 + vec2(seed * 5.0, 0.0)));
	float pulse = 0.5 + 0.5 * sin(t * 5.0 + hash(floor(p * 5.5)) * 40.0);
	float ember = speck * pulse * smoothstep(0.15, 0.5, heat) * embers;
	ALBEDO = col * intensity * breath * (0.75 + 0.5 * lick)
			+ vec3(1.0, 0.55, 0.15) * ember * intensity * 2.5;
	ALPHA = clamp(k + ember * 0.6, 0.0, 1.0);
}
