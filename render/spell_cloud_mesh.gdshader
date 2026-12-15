// THE SPELL CLOUD AS SOLID MESHES (OURS, Ascension; DEV-ONLY, THUNDER_CLOUD_RENDER
// 5 clay, 6 toon, 15 hybrid core; see render/SpellCloudStyles.gd). One MultiMesh of
// icospheres, one per puff, each pushed in and out along its normal by animated
// noise (read in the vertex stage), then lit by a fixed world sun with a
// noise-perturbed normal. `toon` bands the light; the outline is a second pass
// of the same shader (the inverted hull: back faces, pushed outward).
// Opaque and depth-writing (ALPHA is never written, or Godot would draw it as
// transparent and skip the depth), so the readability cap does not apply.
// Per-instance: transform = scale(radius); INSTANCE_CUSTOM = (radius, seed,
// layer 0..1, gate) as the billboard shader's.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_opaque, cull_disabled, shadows_disabled;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform int toon = 0;
uniform bool outline_pass = false;
uniform float outline_w = 0.08;
uniform float disp = 0.26;
uniform float core_scale = 1.0;
uniform float age = 0.0;
uniform float shown = 1.0;
uniform float fade = 1.0;
uniform float swirl = 0.0;
uniform float darkness = 0.5;
uniform vec4 col_lit : source_color = vec4(0.82, 0.84, 0.88, 1.0);
uniform vec4 col_dark : source_color = vec4(0.12, 0.12, 0.15, 1.0);
uniform float flash = 0.0;
uniform vec3 flash_pos = vec3(0.0);
uniform float flash_r = 4.0;
uniform vec4 flash_col : source_color = vec4(0.62, 0.74, 1.0, 1.0);

varying vec3 v_dir;
varying vec3 v_info;
varying vec3 v_lc;

void vertex() {
	vec4 cu = INSTANCE_CUSTOM;
	vec3 node_w = NODE_POSITION_WORLD;
	vec3 lc = MODEL_MATRIX[3].xyz - node_w;
	float rr = length(lc.xz);
	lc.xz = cloud_rot(lc.xz, cloud_swirl_angle(swirl, age, rr));
	lc.y += 0.12 * cu.x * sin(age * 0.55 + cu.y * 40.0);
	vec3 dir = normalize(VERTEX);
	vec3 sp = dir * 1.6 + vec3(cu.y * 13.0, cu.y * 7.0, cu.y * 3.0);
	float nd = textureLod(noise_tex, sp.xz * 0.45 + sp.y * 0.21 + vec2(age * 0.012, -age * 0.02), 0.0).r * 0.6
		+ textureLod(noise_tex, sp.zy * 0.6 + vec2(0.3, age * 0.015), 0.0).g * 0.4;
	float rad_k = 1.0 + (nd - 0.5) * 2.0 * disp;
	if (outline_pass) rad_k += outline_w;
	float g = smoothstep(cu.w * 0.7, cu.w * 0.7 + 0.3, shown);
	float breathe = 0.94 + 0.08 * sin(age * 0.8 + cu.y * 31.0);
	float rad = cu.x * core_scale * g * breathe;
	vec3 w = node_w + lc + dir * rad_k * rad;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(dropped(w), 1.0);
	v_dir = dir;
	v_info = vec3(cu.y, cu.z, g);
	v_lc = lc;
}

void fragment() {
	if (v_info.z <= 0.001) discard;
	if (outline_pass) {
		if (FRONT_FACING) discard;
		ALBEDO = vec3(0.015, 0.015, 0.03);
	} else {
		if (!FRONT_FACING) discard;
		float seed = v_info.x;
		float layer = v_info.y;
		vec3 N0 = normalize(v_dir);
		vec3 T1 = normalize(cross(N0, vec3(0.0, 1.0, 0.001)));
		vec3 T2 = cross(N0, T1);
		vec2 sp = N0.xz * 1.3 + vec2(N0.y * 0.8 + seed * 5.0, seed * 3.0) + vec2(age * 0.01, 0.0);
		const float EP = 0.05;
		float n1 = texture(noise_tex, sp).r;
		float gx = texture(noise_tex, sp + vec2(EP, 0.0)).r - n1;
		float gy = texture(noise_tex, sp + vec2(0.0, EP)).r - n1;
		vec3 N = normalize(N0 - (T1 * gx + T2 * gy) * 1.3);
		vec3 L = normalize(vec3(-0.4, 0.8, 0.45));
		float lam = dot(N, L);
		float lit = clamp(lam * 1.0 - 0.32 + (layer - 0.5) * 1.0 + (n1 - 0.5) * 0.35, 0.0, 1.0);
		if (toon == 1) {
			lit = lit < 0.25 ? 0.1 : (lit < 0.45 ? 0.38 : (lit < 0.65 ? 0.7 : 1.0));
		} else {
			lit = pow(lit, 0.8 + darkness * 1.4);
		}
		vec3 c = mix(col_dark.rgb, col_lit.rgb, lit);
		float fd = distance(v_lc, flash_pos);
		c += flash_col.rgb * flash * (0.18 + 0.95 * exp(-fd * fd / (flash_r * flash_r))) * 0.8;
		ALBEDO = c;
	}
}
