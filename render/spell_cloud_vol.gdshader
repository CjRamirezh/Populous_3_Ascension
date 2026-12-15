// THE SPELL CLOUD, RAYMARCHED (OURS, Ascension; DEV-ONLY, THUNDER_CLOUD_RENDER
// 3 and 16; see render/SpellCloudStyles.gd). One box around the cloud; every
// fragment marches a ray through a 3D density texture baked from the same puff
// layout (the puffs splatted into voxels) eroded by animated 2D noise.
//   mode 0  volumetric: front-to-back scattering, three light samples a step
//   mode 1  isosurface: march to the density threshold, bisect, shade the surface
//           with a gradient normal and a cheap translucency term
// The box is back-face-drawn (cull_front) so it also works with the camera in it.
// The curvature drop is applied to the box as a whole (the ray stays straight).
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_front, shadows_disabled;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler3D vol : filter_linear, repeat_disable;
uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform vec3 box_min = vec3(-2.0);
uniform vec3 box_max = vec3(2.0);
uniform int mode = 0;
uniform int steps = 28;
uniform float age = 0.0;
uniform float shown = 1.0;
uniform float fade = 1.0;
uniform float density = 1.0;
uniform float darkness = 0.5;
uniform vec4 col_lit : source_color = vec4(0.82, 0.84, 0.88, 1.0);
uniform vec4 col_dark : source_color = vec4(0.12, 0.12, 0.15, 1.0);
uniform float flash = 0.0;
uniform vec3 flash_pos = vec3(0.0);
uniform float flash_r = 4.0;
uniform vec4 flash_col : source_color = vec4(0.62, 0.74, 1.0, 1.0);

varying vec3 v_local;
varying vec3 v_cam;

void vertex() {
	vec3 ext = box_max - box_min;
	vec3 loc = box_min + (VERTEX + 0.5) * ext;
	vec3 node_w = NODE_POSITION_WORLD;
	vec3 centre_w = node_w + box_min + 0.5 * ext;
	vec3 drop = dropped(centre_w) - centre_w;
	vec3 w = node_w + loc + drop;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(w, 1.0);
	v_local = loc;
	v_cam = CAMERA_POSITION_WORLD - node_w - drop;
}

float dens(vec3 f) {
	float base = textureLod(vol, vec3(f.x, f.z, f.y), 0.0).r;
	float n = textureLod(noise_tex, f.xz * 2.5 + vec2(f.y * 0.9, -age * 0.012), 0.5).r * 0.5
		+ textureLod(noise_tex, f.zy * 3.1 + vec2(age * 0.016, 0.2), 0.5).g * 0.5;
	// Rising, slowly turning erosion: the edges boil.
	return clamp((base - 0.26 - (n - 0.5) * 0.75) * 2.8, 0.0, 1.0);
}

void fragment() {
	vec3 ro = v_cam;
	vec3 rd = normalize(v_local - ro);
	vec3 inv = 1.0 / rd;
	vec3 t0 = (box_min - ro) * inv;
	vec3 t1 = (box_max - ro) * inv;
	vec3 tmn = min(t0, t1);
	vec3 tmx = max(t0, t1);
	float tn = max(max(tmn.x, tmn.y), max(tmn.z, 0.0));
	float tf = min(min(tmx.x, tmx.y), tmx.z);
	if (tf <= tn) discard;
	vec3 ext = box_max - box_min;
	float len = tf - tn;
	float dt = len / float(steps);
	float jit = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	float t = tn + dt * jit;
	vec3 Ld = normalize(vec3(-0.4, 0.8, 0.45));
	float rdb = cloud_readable(SCREEN_UV, VIEWPORT_SIZE, -VERTEX.z);
	if (mode == 0) {
		float T = 1.0;
		vec3 C = vec3(0.0);
		for (int i = 0; i < steps; i++) {
			vec3 pos = ro + rd * t;
			vec3 f = (pos - box_min) / ext;
			float d = dens(f);
			if (d > 0.01) {
				float ld = 0.0;
				for (int j = 1; j <= 3; j++) {
					ld += dens(f + (Ld / ext) * (0.8 * float(j)));
				}
				float lt = exp(-ld * 4.5);
				vec3 amb = mix(col_dark.rgb, col_lit.rgb * 0.3, f.y);
				vec3 col = mix(amb, col_lit.rgb * 0.85, lt);
				float fd = distance(pos, flash_pos);
				col += flash_col.rgb * flash * (0.2 + exp(-fd * fd / (flash_r * flash_r))) * 0.9;
				float al = 1.0 - exp(-d * dt * 4.5 * density);
				C += T * al * col;
				T *= 1.0 - al;
				if (T < 0.02) break;
			}
			t += dt;
		}
		float a = 1.0 - T;
		if (a < 0.003) discard;
		ALBEDO = C / a;
		ALPHA = a * fade * shown * rdb;
	} else {
		float hit = -1.0;
		float tp = t;
		for (int i = 0; i < steps * 2; i++) {
			vec3 f = ((ro + rd * t) - box_min) / ext;
			if (dens(f) > 0.5) {
				hit = t;
				break;
			}
			tp = t;
			t += dt * 0.5;
			if (t > tf) break;
		}
		if (hit < 0.0) discard;
		float lo = tp;
		float hi = hit;
		for (int k = 0; k < 5; k++) {
			float mid = 0.5 * (lo + hi);
			vec3 f = ((ro + rd * mid) - box_min) / ext;
			if (dens(f) > 0.5) hi = mid;
			else lo = mid;
		}
		vec3 pos = ro + rd * hi;
		vec3 f = (pos - box_min) / ext;
		vec3 e = vec3(0.06);
		vec3 g = vec3(dens(f + vec3(e.x, 0, 0)) - dens(f - vec3(e.x, 0, 0)),
			dens(f + vec3(0, e.y, 0)) - dens(f - vec3(0, e.y, 0)),
			dens(f + vec3(0, 0, e.z)) - dens(f - vec3(0, 0, e.z)));
		vec3 N = normalize(-g / ext + vec3(0.0001));
		float lam = dot(N, Ld) * 0.5 + 0.5;
		// Translucency: light that crossed a thin part of the cloud glows through.
		float th = 0.0;
		for (int j = 1; j <= 3; j++) {
			th += dens(f + (Ld / ext) * (0.3 * float(j)));
		}
		float sss = exp(-th * 1.6);
		float lit = clamp(lam * 0.85 + sss * 0.18 - 0.12 + (f.y - 0.5) * 0.3, 0.0, 1.0);
		lit = pow(lit, 0.8 + darkness * 1.2);
		vec3 c = mix(col_dark.rgb, col_lit.rgb * 1.05, lit);
		c += vec3(1.0, 0.92, 0.8) * sss * 0.14 * (1.0 - darkness);
		float fd = distance(pos, flash_pos);
		c += flash_col.rgb * flash * (0.2 + exp(-fd * fd / (flash_r * flash_r))) * 0.9;
		ALBEDO = c;
		ALPHA = fade * shown * rdb;
	}
}
