// OURS (Ascension, water_style = "modern"): a contemporary Godot-4-style water
// surface, built for side-by-side comparison with the decoded sea. Nothing here
// is the original's; render/ModernWater.gd explains the design and the choices.
//
// One plane at y = 0 (sea level), recentred on the camera focus every frame,
// half-cell vertex spacing so its vertices sit on the terrain's own lattice
// (GlobeMesh.SUBDIV = 2). It takes EXACTLY the terrain's curvature drop
// (terrain.gdshader / model.gdshader curve_drop: the same uniforms, the same
// formula) so the coast never separates from it, and the same drawn-region
// discard so it ends where the ground ends.
//
// The terrain's sea-level vertices are sunk under it in this look (terrain
// uniform sea_sink), so DEPTH_TEXTURE sees a real shore slope: thickness drives
// the shallows, the absorption (how much floor shows through) and the foam.
//
// Unshaded on purpose: the rest of the scene is unlit (bigf0 texels straight
// out), so the water does its own small lighting model — fresnel between the
// floor seen through the water and the level's sky colour, plus one sun glint — instead of
// running Godot's lights on one surface the ground does not get.
shader_type spatial;
render_mode blend_premul_alpha, unshaded, cull_back, depth_draw_never, depth_test_default;

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D foam_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D sea_dist_tex : filter_linear, repeat_enable;

// Colours: from the level's bigf0 water band (ModernWater.sea_colours), so each
// theme keeps its sea's hue — Inferno's sea stays orange.
uniform vec3 deep_col : source_color = vec3(0.10, 0.23, 0.29);
uniform vec3 shallow_col : source_color = vec3(0.15, 0.33, 0.40);
uniform vec3 sky_col : source_color = vec3(0.56, 0.59, 0.67);
uniform vec3 sun_col : source_color = vec3(1.0, 0.95, 0.85);
uniform vec3 sun_dir_w = vec3(-0.46, 0.82, 0.34);   // world, TOWARD the sun

uniform float water_time = 0.0;
uniform float wave_amp = 1.0;          // scales every Gerstner amplitude
uniform float normal_strength = 0.55;
uniform float absorb = 1.0;            // per wu of water along the ray
uniform float shallow_k = 6.0;         // how fast shallow tint gives way to deep
uniform float reflect_amount = 0.5;
uniform float spec_power = 500.0;
uniform float spec_amount = 0.3;
uniform float foam_width = 0.16;       // wu of water thickness
uniform float foam_amount = 0.7;

// The terrain's curvature frame (Main._refresh_flat_anchor pushes both).
uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

uniform bool region_on = false;
uniform float region_t = 1.0;
uniform bool region_a_quad = false;
uniform vec4 region_a_p = vec4(25.0, 0.0, 0.0, 0.0);
uniform bool region_b_quad = false;
uniform vec4 region_b_p = vec4(25.0, 0.0, 0.0, 0.0);

varying vec2 v_wxz;      // pre-drop world xz (region test)
varying vec2 v_grid;     // grid coordinates (x, y) = (world x, -world z)
varying vec3 v_nrm_w;    // Gerstner normal, world
varying float v_calm;    // 0 at the coast .. 1 in open sea
varying float v_sd;      // distance to land, cells


// The engine's drop at a world point — model.gdshader's curve_drop, verbatim.
float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}


// One Gerstner wave in GRID space. The wave vector is an integer number of
// cycles per 128 cells on each axis, so every wave tiles the torus exactly and
// nothing jumps when the focus wraps.
void gerstner(vec2 g, vec2 cycles, float amp, float steep, inout vec3 disp,
		inout vec3 nrm) {
	vec2 k = cycles * (6.2831853 / 128.0);
	float kl = length(k);
	vec2 dir = k / kl;
	float w = sqrt(9.8 * kl) * 0.9;
	float ph = dot(k, g) - w * water_time;
	float c = cos(ph);
	float s = sin(ph);
	// grid (x, y) -> world (x, -z). `steep` is Gerstner's Q in 0..1.
	disp += vec3(steep * amp * dir.x * c, amp * s, -steep * amp * dir.y * c);
	nrm += vec3(-dir.x * kl * amp * c, -steep * kl * amp * s,
		dir.y * kl * amp * c);
}


void vertex() {
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_grid = vec2(w.x, -w.z);
	float sd = texture(sea_dist_tex, (v_grid + 0.5) / 128.0).r * 255.0 / 16.0;
	// Waves die toward the coast, so the surface never climbs the beach.
	v_sd = sd;
	v_calm = smoothstep(1.0, 5.0, sd);
	vec3 disp = vec3(0.0);
	vec3 n = vec3(0.0, 1.0, 0.0);
	float a = 0.018 * wave_amp * v_calm;
	gerstner(v_grid, vec2(9.0, 4.0), a, 0.35, disp, n);
	gerstner(v_grid, vec2(-5.0, 11.0), a * 0.8, 0.35, disp, n);
	gerstner(v_grid, vec2(14.0, -3.0), a * 0.55, 0.30, disp, n);
	gerstner(v_grid, vec2(19.0, 13.0), a * 0.35, 0.25, disp, n);
	v_nrm_w = normalize(n);
	VERTEX += disp;
	w += disp;
	v_wxz = w.xz;
	// The terrain's drop, along the same view-up.
	VERTEX -= curve_drop(w) * vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
		curve_sinp * curve_fwd_w.y);
}


// terrain.gdshader's region test, verbatim (per whole cell).
float region_sd(bool is_quad, vec4 p, float rx, float along) {
	if (!is_quad) {
		return length(vec2(rx, along)) - p.x;
	}
	float hw = mix(p.z, p.w, clamp((along - p.x) / (p.y - p.x), 0.0, 1.0));
	return max(max(p.x - along, along - p.y), abs(rx) - hw);
}

bool region_test(vec2 wxz) {
	vec2 cell = floor(wxz) + vec2(0.5);
	vec2 d = cell - curve_focus;
	float rx = dot(d, curve_right_w);
	float along = dot(d, curve_fwd_w);
	float sd = region_sd(region_b_quad, region_b_p, rx, along);
	if (region_t < 1.0) {
		sd = mix(region_sd(region_a_quad, region_a_p, rx, along), sd, region_t);
	}
	return sd <= 0.0;
}


// View-space distance of the opaque scene behind a screen uv.
float scene_view_z(vec2 uv, mat4 inv_proj) {
	float d = texture(depth_tex, uv).r;
	vec4 v = inv_proj * vec4(uv * 2.0 - 1.0, d, 1.0);
	return -v.z / v.w;
}


void fragment() {
	if (region_on && !region_test(v_wxz)) {
		discard;
	}
	// Detail normals: two scrolling samples of one seamless map, periods 8 and
	// 16 cells (both divide 128, so they tile the torus too).
	vec2 uv1 = v_grid / 8.0 + vec2(0.021, 0.013) * water_time;
	vec2 uv2 = v_grid.yx / 16.0 * vec2(1.0, -1.0) + vec2(-0.011, 0.017) * water_time;
	vec3 t1 = texture(normal_tex, uv1).rgb * 2.0 - 1.0;
	vec3 t2 = texture(normal_tex, uv2).rgb * 2.0 - 1.0;
	vec2 tilt = (t1.xy + t2.xy) * normal_strength * mix(0.45, 1.0, v_calm);
	// Tangent x -> grid x -> world +x; tangent y -> grid y -> world -z.
	vec3 nw = normalize(v_nrm_w + vec3(tilt.x, 0.0, -tilt.y));
	vec3 nv = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	vec3 v = normalize(-VERTEX);

	// Thickness of water along the ray, from the depth buffer (the sunk floor).
	float thick = max(scene_view_z(SCREEN_UV, INV_PROJECTION_MATRIX) + VERTEX.z, 0.0);

	// Body colour: shallow tint near the floor, the theme's deep sea beyond;
	// `trans` of the floor shows through (Beer-Lambert along the ray).
	vec3 body = mix(deep_col, shallow_col, exp(-thick * shallow_k));
	float trans = exp(-thick * absorb);

	// Fresnel sky reflection (Schlick, water F0 0.02).
	float ndv = clamp(dot(nv, v), 0.0, 1.0);
	float fres = clamp((0.02 + 0.98 * pow(1.0 - ndv, 5.0)) * reflect_amount, 0.0, 1.0);

	// PREMULTIPLIED output, so the floor is blended by the GPU instead of read
	// back through SCREEN_TEXTURE (a full-frame copy: measured ~4 ms at 2x
	// resolution scale). What is lost is only the refraction offset.
	//   out = floor * trans * (1 - fres) + [body * (1 - trans) * (1 - fres)
	//         + sky * fres + glint]
	float a = 1.0 - trans * (1.0 - fres);
	vec3 col = body * (1.0 - trans) * (1.0 - fres) + sky_col * fres;

	// Sun glint (Blinn-Phong on the detail normal).
	vec3 l = normalize((VIEW_MATRIX * vec4(sun_dir_w, 0.0)).xyz);
	vec3 h = normalize(l + v);
	col += sun_col * pow(max(dot(nv, h), 0.0), spec_power) * spec_amount;

	// Shoreline foam: a broken band where the water is thin, plus a faint
	// second line pulsing off the beach.
	float f_n = texture(foam_tex, v_grid / 4.0 + vec2(0.03, -0.02) * water_time).r;
	// Thin water (the depth buffer, exact at the waterline) OR near land in
	// the distance field (a softer band the width of a cell or so).
	float edge = max(1.0 - smoothstep(0.0, foam_width, thick),
		0.7 * (1.0 - smoothstep(0.4, 2.0, v_sd)));
	float pulse = 1.0 - smoothstep(0.0, foam_width * 0.35,
		abs(thick - foam_width * (1.6 + 0.6 * sin(water_time * 1.1 + f_n * 2.0))));
	// The classic threshold trick: the noise has to clear a bar that rises
	// with depth, so foam is solid at the waterline and breaks up outward.
	float foam = clamp((f_n - (1.0 - edge) * 0.9) * 2.5, 0.0, 1.0) * smoothstep(0.0, 0.3, edge)
		+ pulse * 0.35 * smoothstep(0.55, 0.85, f_n)
		// ...the pulse only off a beach, not wherever a gentle shelf happens
		// to pass through its depth.
		* (1.0 - smoothstep(1.0, 2.5, v_sd));
	foam = clamp(foam, 0.0, 1.0);
	// Foam keeps a hint of the theme's water, so a lava sea froths warm.
	vec3 foam_c = mix(vec3(0.92, 0.95, 0.95),
		shallow_col / max(max(shallow_col.r, max(shallow_col.g, shallow_col.b)), 1e-3),
		0.3);
	float q = foam * foam_amount;
	col = col * (1.0 - q) + foam_c * q;
	a = 1.0 - (1.0 - a) * (1.0 - q);

	ALBEDO = col;
	ALPHA = a;
}
