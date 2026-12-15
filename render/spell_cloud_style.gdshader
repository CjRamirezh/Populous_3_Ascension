// THE SPELL CLOUD, ALTERNATIVE RENDERING STYLES (OURS, Ascension; DEV-ONLY,
// reached through THUNDER_CLOUD_RENDER; see render/SpellCloudStyles.gd and
// docs/ascension/spell_clouds.md). The same puff layout as spell_cloud.gdshader,
// drawn six different ways by `style`, and placed three ways by `vmode`:
//   vmode 0  one soft billboard per MultiMesh instance (the baseline's placement)
//   vmode 1  a CARD: three perpendicular quads per instance, not billboarded
//   vmode 2  a GPU particle (its radius is the length of the transform's X axis)
// style 0 = the baseline's shading (so cards and particles read alike),
//   1 sun-lit fake normals, 2 dithered 8-bit palette, 3 storm with veins of
//   inner lightning, 4 backlit silver lining, 5 painterly strokes, 6 flow-map
//   billowing. Unshaded, alpha-blended (style 2: hard dithered coverage).
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform int vmode = 0;
uniform int style = 0;
uniform float age = 0.0;
uniform float shown = 1.0;
uniform float fade = 1.0;
uniform float swirl = 0.0;
uniform float swirl_flat = 0.0;     // 0 differential (fast core, slow rim) .. 1 turns like a plate (keeps a spiral's shape)
uniform float size_mul = 1.0;
uniform float density = 1.0;
uniform float darkness = 0.5;
uniform float cloud_top = 10.0;     // node-local height of the cloud's top (particles' layer)
uniform vec4 col_lit : source_color = vec4(0.82, 0.84, 0.88, 1.0);
uniform vec4 col_dark : source_color = vec4(0.12, 0.12, 0.15, 1.0);
uniform float flash = 0.0;
uniform vec3 flash_pos = vec3(0.0);
uniform float flash_r = 4.0;
uniform vec4 flash_col : source_color = vec4(0.62, 0.74, 1.0, 1.0);
uniform float smoke = 0.0;          // style 7: 0 clean .. 1 dark smoky grey, blurred edges
uniform float axis_r = 1.0;         // style 7: tower radius for the outer-fade
uniform float axis_fade = 0.0;      // style 7: 0..1 how much outer puffs thin out
uniform float glow = 0.0;           // style 3: inner lightning level 0..1

varying vec2 v_p;
varying vec4 v_info;      // seed, layer, gated alpha, particle alpha
varying vec3 v_lc;
varying vec3 v_cn;
varying float v_ax;

void vertex() {
	vec4 cu = INSTANCE_CUSTOM;
	vec3 node_w = NODE_POSITION_WORLD;
	vec3 lc = MODEL_MATRIX[3].xyz - node_w;
	float rad = cu.x;
	float pa = 1.0;
	if (vmode == 2) {
		rad = length(MODEL_MATRIX[0].xyz);
		cu = vec4(rad, fract(sin(dot(lc, vec3(12.9898, 78.233, 37.719))) * 43758.5453),
			clamp(lc.y / cloud_top, 0.0, 1.0), 0.0);
		pa = COLOR.a;
	} else {
		float rr = length(lc.xz);
		float ang = cloud_swirl_angle(swirl, age, mix(rr, 4.0, swirl_flat));
		lc.xz = cloud_rot(lc.xz, ang);
	}
	lc.y += 0.12 * rad * sin(age * 0.55 + cu.y * 40.0);
	float g = smoothstep(cu.w * 0.7, cu.w * 0.7 + 0.3, shown);
	float breathe = 0.9 + 0.14 * sin(age * 0.8 + cu.y * 31.0);
	vec3 w;
	vec2 uvq = vec2(UV.x * 2.0 - 1.0, 1.0 - UV.y * 2.0);
	if (vmode == 1) {
		// Card: the instance basis (yaw * radius) is kept; only the breathing is ours.
		vec3 off = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz - MODEL_MATRIX[3].xyz;
		w = node_w + lc + off * (g * breathe * size_mul);
	} else {
		float rd2 = rad * size_mul * g * breathe;
		vec3 right = INV_VIEW_MATRIX[0].xyz;
		vec3 up = INV_VIEW_MATRIX[1].xyz;
		w = node_w + lc + (right * uvq.x + up * uvq.y) * rd2;
	}
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(dropped(w), 1.0);
	v_p = uvq;
	v_info = vec4(cu.y, cu.z, vmode == 2 ? 1.0 : g, pa);
	v_lc = lc;
	v_ax = length(lc.xz);
	v_cn = vmode == 1 ? normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz) : vec3(0.0, 1.0, 0.0);
}

float bayer4(vec2 p) {
	int x = int(mod(p.x, 4.0));
	int y = int(mod(p.y, 4.0));
	const float m[16] = float[16](0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0,
		3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0);
	return (m[y * 4 + x] + 0.5) / 16.0;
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
	float n0;
	float nx;
	float ny;
	float d = texture(noise_tex, uv0 * 2.3 + vec2(age * 0.02, 0.0)).g;
	if (style == 6) {
		// Flow map: the noise is advected outward and up from the puff's centre in
		// two overlapping phases, cross-faded, so the surface boils continuously.
		float ph = fract(age * 0.16 + seed);
		vec2 fl = (p / (length(p) + 0.2)) * 0.30 + vec2(0.0, 0.22);
		vec2 uvA = uv0 + fl * ph;
		vec2 uvB = uv0 + fl * fract(ph + 0.5) + vec2(0.37, 0.11);
		float wg = abs(2.0 * ph - 1.0);
		n0 = mix(texture(noise_tex, uvA).r, texture(noise_tex, uvB).r, wg);
		nx = mix(texture(noise_tex, uvA + vec2(EPS, 0.0)).r, texture(noise_tex, uvB + vec2(EPS, 0.0)).r, wg);
		ny = mix(texture(noise_tex, uvA + vec2(0.0, EPS)).r, texture(noise_tex, uvB + vec2(0.0, EPS)).r, wg);
	} else {
		n0 = texture(noise_tex, uv0).r;
		nx = texture(noise_tex, uv0 + vec2(EPS, 0.0)).r;
		ny = texture(noise_tex, uv0 + vec2(0.0, EPS)).r;
	}
	float hz = sqrt(1.0 - r2);
	float cov = smoothstep(0.0, 0.5, hz * 0.95 + (n0 - 0.5) * 0.95 + (d - 0.5) * 0.18 - 0.1);
	cov *= smoothstep(1.0, 0.82, sqrt(r2));
	vec2 gq = vec2(nx - n0, ny - n0) / (EPS / 0.23);
	vec2 gp = cloud_rot(gq, -a);
	vec3 N = normalize(vec3(p * 0.95 - gp * 0.5 - (d - 0.5) * 0.12, hz * 0.8 + 0.2));
	vec3 L = normalize(vec3(-0.3, 0.75, 0.6));
	float lam = dot(N, L);
	float lit = clamp((lam - 0.3) * 1.5 + (layer - 0.4) * 0.7 + (n0 - 0.5) * 0.25, 0.0, 1.0);
	lit = pow(lit, 0.8 + darkness * 1.6);
	float rdb = cloud_readable(SCREEN_UV, VIEWPORT_SIZE, -VERTEX.z);
	vec3 c = mix(col_dark.rgb, col_lit.rgb, lit);
	float alpha = cov * density * fade * (0.72 + 0.28 * lit);
	float fd = distance(v_lc, flash_pos);
	float fk = flash * (0.18 + 0.95 * exp(-fd * fd / (flash_r * flash_r)));
	float core = clamp(hz + (n0 - 0.5) * 0.8, 0.0, 1.0);

	if (vmode == 1) {
		// A card: flat-lit by its own plane (no sphere normal), hard-edged, so the
		// slabs read as cut-outs.
		float fl2 = abs(dot(v_cn, normalize(vec3(-0.4, 0.8, 0.45))));
		float cl = clamp(0.18 + 0.6 * fl2 + (layer - 0.4) * 0.5 + (n0 - 0.5) * 0.3, 0.0, 1.0);
		c = mix(col_dark.rgb, col_lit.rgb, pow(cl, 0.8 + darkness * 1.2));
		alpha = smoothstep(0.42, 0.5, cov) * density * fade;
	} else if (style == 0) {
		c *= 0.93 + 0.14 * fract(seed * 13.0);
		c += col_lit.rgb * pow(1.0 - hz, 3.0) * 0.14 * (1.0 - darkness) * lit;
	} else if (style == 1) {
		// Sun-lit fake normals: a sharper normal, a warm key from above-left, a cold
		// ambient, and ambient occlusion from height in the cloud and from the
		// puff's own edge, so tops glow and bellies sink to black.
		vec3 Nn = normalize(vec3(p * 0.85 - gp * 1.15, hz * 0.65 + 0.15));
		vec3 Ls = normalize(vec3(-0.45, 0.82, 0.36));
		float wrap = dot(Nn, Ls) * 0.5 + 0.5;
		float key = smoothstep(0.42, 0.86, wrap);
		float ao = mix(0.18, 1.0, smoothstep(0.0, 0.85, layer))
			* mix(0.5, 1.0, smoothstep(0.0, 0.75, hz + (n0 - 0.5) * 0.6));
		vec3 amb = vec3(0.05, 0.07, 0.12) + vec3(0.10, 0.14, 0.22) * layer;
		c = amb * (0.5 + 0.5 * ao) + vec3(1.0, 0.95, 0.84) * 0.8 * key * ao;
		c *= 0.94 + 0.12 * fract(seed * 13.0);
		alpha = cov * density * fade * (0.8 + 0.2 * key);
	} else if (style == 7) {
		// COMBO: sun-lit fake normals (style 1) with veins of inner lightning (style 3)
		// that only show while `glow` (occasional flashes) is up; `smoke` greys and
		// blurs it toward the FogVolume's dark soft mass.
		vec3 Nn = normalize(vec3(p * 0.85 - gp * 1.15, hz * 0.65 + 0.15));
		vec3 Ls = normalize(vec3(-0.45, 0.82, 0.36));
		float key = smoothstep(0.42, 0.86, dot(Nn, Ls) * 0.5 + 0.5);
		float ao = mix(0.18, 1.0, smoothstep(0.0, 0.85, layer))
			* mix(0.5, 1.0, smoothstep(0.0, 0.75, hz + (n0 - 0.5) * 0.6));
		vec3 amb = vec3(0.05, 0.07, 0.12) + vec3(0.10, 0.14, 0.22) * layer;
		c = amb * (0.5 + 0.5 * ao) + vec3(1.0, 0.95, 0.84) * 0.8 * key * ao;
		c *= 0.94 + 0.12 * fract(seed * 13.0);
		float lum = dot(c, vec3(0.3, 0.5, 0.2));
		c = mix(c, vec3(lum) * vec3(0.62, 0.64, 0.72) * 0.34, smoke);
		alpha = cov * density * fade * (0.8 + 0.2 * key);
		alpha *= mix(1.0, smoothstep(1.0, 0.4, sqrt(r2)), smoke);
		alpha *= mix(1.0, 1.0 - 0.85 * smoothstep(0.3, 1.0, v_ax / max(axis_r, 0.01)), axis_fade);
		float rg = texture(noise_tex, uv0 * 0.7 + vec2(0.3, age * 0.02)).g;
		float vein = pow(1.0 - abs(rg * 2.0 - 1.0), 4.0);
		c += flash_col.rgb * (vein * 1.1 + core * core * 0.18) * glow * (1.0 - 0.6 * smoke) * (0.35 + 0.65 * hz);
		alpha = clamp(alpha + glow * vein * 0.2 * cov, 0.0, 1.0);
	} else if (style == 2) {
		// 8-bit: 3x3 pixel blocks, a five-colour palette, ordered dither, and
		// dithered (not blended) coverage.
		vec2 px = floor(FRAGCOORD.xy / 3.0);
		float bt = bayer4(px);
		float lv = floor(clamp(lit, 0.0, 0.999) * 4.0 + (bt - 0.5) * 0.95 + 0.5);
		lv = clamp(lv, 0.0, 4.0);
		vec3 pal[5] = vec3[5](vec3(0.06, 0.07, 0.12), vec3(0.20, 0.22, 0.33), vec3(0.40, 0.43, 0.56),
			vec3(0.66, 0.69, 0.79), vec3(0.91, 0.93, 0.98));
		c = pal[int(lv)];
		float cv = clamp(cov * density * fade * 1.5, 0.0, 1.0) * rdb;
		if (cv < bayer4(px + vec2(1.0, 2.0)) * 0.9 + 0.05) discard;
		c += flash_col.rgb * fk * 0.5;
		ALBEDO = c;
		ALPHA = 1.0;
	} else if (style == 3) {
		// A dark storm with veins of lightning lit inside it.
		c = mix(vec3(0.01, 0.01, 0.02), vec3(0.20, 0.21, 0.28), lit * 0.8);
		float rg = texture(noise_tex, uv0 * 0.7 + vec2(0.3, age * 0.02)).g;
		float vein = pow(1.0 - abs(rg * 2.0 - 1.0), 4.0);
		float pulse = glow;
		c += flash_col.rgb * (vein * 1.5 + core * core * 0.10) * pulse * (0.35 + 0.65 * hz);
		alpha = clamp(cov * density * fade * (0.8 + 0.2 * lit) + pulse * vein * 0.25 * cov, 0.0, 1.0);
	} else if (style == 4) {
		// Backlit: the sun is behind the cloud, so the body is a dark silhouette and
		// only a thin bright silver lining along the upper edges survives.
		float rim = pow(1.0 - hz, 1.5);
		float up = clamp(dot(normalize(p + vec2(0.0001)), vec2(0.25, 0.95)) * 0.5 + 0.5, 0.0, 1.0);
		vec3 body = mix(vec3(0.02, 0.025, 0.045), vec3(0.12, 0.13, 0.19), clamp(n0 * 0.8 + layer * 0.3, 0.0, 1.0));
		c = body + vec3(1.0, 0.97, 0.92) * rim * (0.15 + 2.4 * up) * (0.4 + 0.9 * n0);
		c += vec3(1.0, 0.9, 0.72) * pow(rim, 4.0) * up * 1.6;
		alpha = cov * density * fade * (0.92 + 0.08 * rim);
	} else if (style == 5) {
		// Painterly: strokes laid along the puff's own surface slope, posterised
		// tones with a warm/cool shift, ragged stroke-eaten edges.
		float sa = atan(gp.y, gp.x + 0.0001) + 1.5708;
		vec2 sp = cloud_rot(p, sa) * vec2(1.4, 6.5) + vec2(seed * 9.0, seed * 4.0);
		float stroke = texture(noise_tex, sp * 0.11).g;
		float l2 = clamp(lit + (stroke - 0.5) * 0.5, 0.0, 1.0);
		float bnd = floor(l2 * 4.0 + 0.5) / 4.0;
		bnd = mix(bnd, l2, 0.25);
		c = mix(vec3(0.13, 0.13, 0.26), vec3(0.97, 0.9, 0.78), bnd);
		c += vec3(0.07, 0.02, -0.04) * bnd + vec3(-0.03, 0.0, 0.05) * (1.0 - bnd);
		float cv2 = smoothstep(0.36, 0.56, cov * 1.25 + (stroke - 0.5) * 0.65);
		alpha = cv2 * density * fade * 0.96;
	} else if (style == 6) {
		// Flow-map billow: crisp advected noise with contour highlights that crawl
		// outward as the surface boils.
		float ct = abs(fract(n0 * 5.0) - 0.5);
		float line = smoothstep(0.12, 0.0, ct);
		float l2 = clamp(lit * 1.15 - 0.05 + line * 0.18 * lit, 0.0, 1.0);
		c = mix(vec3(0.05, 0.07, 0.14), vec3(0.62, 0.72, 0.9), l2 * l2);
		c += vec3(0.9, 0.95, 1.0) * line * 0.35 * (0.3 + lit);
		alpha = cov * density * fade * (0.8 + 0.2 * lit);
	}

	if (style != 2) {
		c += flash_col.rgb * fk * (0.25 + 2.2 * core * core);
		ALBEDO = c;
		ALPHA = clamp(alpha + fk * 0.1 * cov, 0.0, 1.0) * rdb * v_info.w;
	}
}
