// THE SPELL CLOUD (OURS, Ascension; render/SpellCloud.gd). One MultiMesh of soft
// billboard puffs -- ONE draw call per cloud -- each shaded as a lumpy sphere:
// a hemisphere plus a tiling noise heightfield gives it a normal, lit from above
// and the sun side, dark underneath, with a thin silver rim. The noise turns
// slowly (each puff its own way) so the mass billows and churns; the puffs
// themselves orbit with a differential swirl, bob, and swell in and out of
// existence through a per-puff gate so a cloud gathers puff by puff and
// disperses the same way. A lightning flash lights the puffs from INSIDE
// (strongest near the strike). Unshaded, alpha-blended; the original's
// curvature drop per vertex. Cost: 3 texture taps per fragment.
//
// Per-instance: transform origin = puff centre in the node's frame;
// INSTANCE_CUSTOM = (radius wu, seed 0..1, layer 0..1 bottom to top, gate 0..1
// = how late in the gather it appears).
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform float age = 0.0;          // seconds of the cloud's own clock (not TIME: determinism of looks)
uniform float shown = 1.0;        // 0..1 gathered
uniform float fade = 1.0;         // overall opacity multiplier
uniform float swirl = 0.0;        // rad/s at r = 0 scale
uniform float size_mul = 1.0;
uniform float density = 1.0;
uniform float darkness = 0.5;     // 0 bright cumulus .. 1 black thunderhead
uniform vec4 col_lit : source_color = vec4(0.82, 0.84, 0.88, 1.0);
uniform vec4 col_dark : source_color = vec4(0.12, 0.12, 0.15, 1.0);
uniform float flash = 0.0;
uniform vec3 flash_pos = vec3(0.0);   // node-local
uniform float flash_r = 4.0;
uniform vec4 flash_col : source_color = vec4(0.62, 0.74, 1.0, 1.0);

varying vec2 v_p;
varying vec4 v_info;      // seed, layer, gated alpha, spare
varying vec3 v_lc;
varying float v_rot;

void vertex() {
	vec4 cu = INSTANCE_CUSTOM;
	vec3 node_w = NODE_POSITION_WORLD;
	vec3 lc = MODEL_MATRIX[3].xyz - node_w;
	float rr = length(lc.xz);
	float ang = cloud_swirl_angle(swirl, age, rr);
	lc.xz = cloud_rot(lc.xz, ang);
	lc.y += 0.12 * cu.x * sin(age * 0.55 + cu.y * 40.0);
	float g = smoothstep(cu.w * 0.7, cu.w * 0.7 + 0.3, shown);
	float breathe = 0.9 + 0.14 * sin(age * 0.8 + cu.y * 31.0);
	float rad = cu.x * size_mul * g * breathe;
	vec3 right = INV_VIEW_MATRIX[0].xyz;
	vec3 up = INV_VIEW_MATRIX[1].xyz;
	vec3 w = node_w + lc + (right * VERTEX.x + up * VERTEX.y) * rad;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(dropped(w), 1.0);
	v_p = VERTEX.xy;
	v_info = vec4(cu.y, cu.z, g, 0.0);
	v_lc = lc;
	v_rot = ang;
}

void fragment() {
	vec2 p = v_p;
	float r2 = dot(p, p);
	if (r2 >= 1.0 || v_info.z <= 0.001) discard;
	float seed = v_info.x;
	float layer = v_info.y;
	float dir = fract(seed * 7.0) < 0.5 ? -1.0 : 1.0;
	float a = seed * 6.2831853 + age * 0.09 * dir;
	vec2 q = cloud_rot(p, a);
	vec2 uv0 = q * 0.23 + vec2(seed * 3.7, seed * 9.1) + vec2(age * 0.008, -age * 0.011);
	const float EPS = 0.09;
	float n0 = texture(noise_tex, uv0).r;
	float nx = texture(noise_tex, uv0 + vec2(EPS, 0.0)).r;
	float ny = texture(noise_tex, uv0 + vec2(0.0, EPS)).r;
	float d = texture(noise_tex, uv0 * 2.3 + vec2(age * 0.02, 0.0)).g;
	float hz = sqrt(1.0 - r2);
	// Coverage: a dome, eaten raggedly at the rim by the noise.
	float cov = smoothstep(0.0, 0.5, hz * 0.95 + (n0 - 0.5) * 0.95 + (d - 0.5) * 0.18 - 0.1);
	cov *= smoothstep(1.0, 0.82, sqrt(r2));
	// Normal: the sphere's, bent by the noise gradient (turned back out of q).
	vec2 gq = vec2(nx - n0, ny - n0) / (EPS / 0.23);
	vec2 gp = cloud_rot(gq, -a);
	vec3 N = normalize(vec3(p * 0.95 - gp * 0.5 - (d - 0.5) * 0.12, hz * 0.8 + 0.2));
	vec3 L = normalize(vec3(-0.3, 0.75, 0.6));
	float lam = dot(N, L);
	float lit = clamp((lam - 0.3) * 1.5 + (layer - 0.4) * 0.7 + (n0 - 0.5) * 0.25, 0.0, 1.0);
	lit = pow(lit, 0.8 + darkness * 1.6);
	vec3 c = mix(col_dark.rgb, col_lit.rgb, lit);
	c *= 0.93 + 0.14 * fract(seed * 13.0);
	c += col_lit.rgb * pow(1.0 - hz, 3.0) * 0.14 * (1.0 - darkness) * lit;
	// Lightning from inside: strongest near the strike, in the puffs' cores.
	float fd = distance(v_lc, flash_pos);
	float fk = flash * (0.18 + 0.95 * exp(-fd * fd / (flash_r * flash_r)));
	float core = clamp(hz + (n0 - 0.5) * 0.8, 0.0, 1.0);
	c += flash_col.rgb * fk * (0.25 + 2.2 * core * core);
	ALBEDO = c;
	ALPHA = clamp(cov * density * fade * (0.72 + 0.28 * lit) + fk * 0.1 * cov, 0.0, 1.0)
		* cloud_readable(SCREEN_UV, VIEWPORT_SIZE, -VERTEX.z);
}
