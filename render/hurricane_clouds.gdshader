// THE HURRICANE's CLOUDS (OURS; render/HurricaneFx.gd).
//   part 0 DECK - an annulus over the storm: spiral rain bands (an
//                 equiangular spiral whose pitch is the sim's inflow angle,
//                 the shape a satellite sees), a dense ring of cloud over the
//                 eyewall, a clear eye, all turning counter-clockwise with
//                 DIFFERENTIAL rotation (fast near the eye, slow at the edge,
//                 the sim's wind profile), so the bands wind up as it lives;
//   part 1 WALL - the eyewall's "stadium": an open cone from the ground up to
//                 the deck round the eye, streaked and turning.
// Unshaded, alpha-blended; the original's curvature drop applied per vertex.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

uniform int part = 0;
uniform float r_eye = 1.25;
uniform float r_wall = 3.0;
uniform float r_out = 9.0;
uniform float twist = 2.1;
uniform float arms = 3.0;
uniform float spin = 2.4;          // drawn angular speed scale (wu/s at the eyewall)
uniform float age = 0.0;           // the storm's age in seconds (not TIME: the shear
                                   // would otherwise depend on how long the game ran)
uniform float strength = 1.0;
uniform float opacity = 0.8;
uniform float seed = 0.0;
uniform float flash = 0.0;
uniform vec4 col_dark : source_color = vec4(0.16, 0.17, 0.20, 1.0);
uniform vec4 col_light : source_color = vec4(0.80, 0.82, 0.86, 1.0);
// The wall cone: bottom radius, top radius, height (wu).
uniform vec3 cone = vec3(2.0, 3.0, 4.0);
const float FLOW_P = 3.0;          // seconds a cloud sample is advected before it fades

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

varying vec3 v_loc;
varying vec3 v_wn;     // the cone's outward normal, world space
varying vec3 v_wp;

vec3 dropped(vec3 w) {
	if (curve_k <= 0.0) return w;
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	float dr = curve_k * (xv * xv + zv * zv);
	return w - dr * vec3(curve_sinp * curve_fwd_w.x, curve_cosp, curve_sinp * curve_fwd_w.y);
}

float hash(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x),
		mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), f.x), f.y);
}

float fbm(vec2 p) {
	float s = 0.0;
	float a = 0.5;
	for (int i = 0; i < 4; i++) {
		s += a * vnoise(p);
		p = p * 2.03 + vec2(17.1, 9.7);
		a *= 0.5;
	}
	return s;
}

float profile(float r) {
	if (r >= r_out) return 0.0;
	if (r <= r_wall) return (r * r) / (r_wall * r_wall);
	float u = (r - r_wall) / (r_out - r_wall);
	return (r_wall / r) * (1.0 - u * u);
}

void vertex() {
	vec3 v = VERTEX;
	if (part == 1) {
		float rr = mix(cone.x, cone.y, v.y);
		v = vec3(v.x * rr, v.y * cone.z, v.z * rr);
	}
	v_loc = v;
	vec3 w = (MODEL_MATRIX * vec4(v, 1.0)).xyz;
	v_wn = normalize((MODEL_MATRIX * vec4(VERTEX.x, 0.0, VERTEX.z, 0.0)).xyz);
	v_wp = w;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(dropped(w), 1.0);
}

void fragment() {
	vec2 g = vec2(v_loc.x, -v_loc.z);
	float r = max(length(g), 0.05);
	float th = atan(g.y, g.x);
	float w = profile(r);
	float om = spin * (0.12 + w) / max(r, 0.9);
	float dens;
	float shade;
	if (part == 0) {
		// Two half-period-offset samples of the noise, each advected by the
		// differential rotation for at most FLOW_P seconds and cross-faded (a
		// flow map), so the clouds visibly shear without ever winding up into
		// rings; the band SPIRAL itself turns rigidly at the eyewall's pace.
		float n = 0.0;
		float n2 = 0.0;
		for (int k = 0; k < 2; k++) {
			float ph01 = fract(age / FLOW_P + 0.5 * float(k));
			float tk = ph01 * FLOW_P;
			float a = th - om * tk;
			vec2 qk = vec2(cos(a), sin(a)) * r + vec2(float(k) * 31.7, float(k) * 17.3);
			float wk = 1.0 - abs(2.0 * ph01 - 1.0);
			n += wk * fbm(qk * 0.85 + vec2(seed * 7.3, seed * 3.1));
			n2 += wk * fbm(qk * 2.6 + vec2(3.0, seed));
		}
		float pat = spin * 1.1 / r_wall;
		float ph = arms * (th - pat * age + twist * log(r)) + (n - 0.5) * 4.0;
		float band = smoothstep(0.2, 0.95, 0.5 + 0.5 * sin(ph));
		float wall = exp(-pow((r - r_wall * 0.95) / 1.05, 2.0));
		float eye = smoothstep(r_eye * 0.7, r_eye * 1.45, r);
		float edge = 1.0 - smoothstep(r_out * 0.62, r_out * 1.05, r);
		dens = clamp(wall * 1.2 + band * 0.9 * edge + (n2 - 0.5) * 0.8, 0.0, 1.0) * eye * edge;
		dens *= 0.45 + 0.55 * smoothstep(0.25, 0.7, n);
		shade = clamp(0.2 + 0.9 * n2 * dens + 0.2 * wall, 0.0, 1.0);
	} else {
		// The cone: v_loc.y runs 0 (ground) to cone.z (deck).
		float hy = v_loc.y / max(cone.z, 0.01);
		float a = atan(g.y, g.x) - (spin * 0.9 / max(cone.x, 0.9)) * age;
		// Noise on the circle (no seam at +-pi), rising slowly.
		vec2 cs = vec2(cos(a), sin(a));
		float n = fbm(cs * 2.2 + vec2(hy * 1.3 - age * 0.15, seed));
		float streak = fbm(cs * 6.0 + vec2(seed * 2.0, hy * 0.5));
		dens = (0.45 + 0.55 * n) * (0.7 + 0.3 * streak);
		dens *= smoothstep(0.0, 0.3, hy) * (1.0 - 0.5 * smoothstep(0.7, 1.0, hy));
		// Fade where the cone is seen edge-on, so it reads as a wall of cloud
		// and never as a lampshade's outline.
		vec3 vd = normalize(CAMERA_POSITION_WORLD - v_wp);
		dens *= smoothstep(0.15, 0.7, abs(dot(v_wn, vd)));
		shade = 0.2 + 0.45 * hy * n;
	}
	vec3 c = mix(col_dark.rgb, col_light.rgb, shade);
	ALBEDO = c * (1.0 + flash * 1.0);
	ALPHA = clamp(dens * strength * opacity, 0.0, 1.0);
}
