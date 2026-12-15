// THE ASCENSION TORNADO FUNNEL (OURS; render/TornadoVfx.gd).
//
// One shell of the funnel: a unit tube (UV.x = angle 0..1, UV.y = t along the
// column, 0 at the top segment, 1 at the foot, negative above the top for the
// flared mouth) bent through the SIM's own segment points. The spine arrives
// once a game turn as two arrays (last turn's and this turn's points, local to
// the node, radius in w); `blend` slides between them over the turn so the
// column sways instead of snapping. Nothing here feeds back to the sim.
//
// The look: layered 3D value noise in cylinder space, rotating faster where the
// funnel is narrow and rising up the column, gives rotating dust streaks; the
// silhouette is broken by a noise displacement of the radius; a fixed fake
// light shades one flank so the column reads as a volume. Alpha-blended dust,
// not additive glow: a tornado is dirt, not light.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

const int SEGS = 16;
uniform vec4 spine_prev[16];
uniform vec4 spine_cur[16];
uniform vec4 tint[16];
uniform int count = 16;
uniform float blend = 1.0;
uniform float clock = 0.0;            // seconds, from the node (game clock)
uniform float radius_k = 1.0;         // this shell's radius, x the segment's
uniform float spin = 2.2;             // rad/s at radius 1 wu (faster when narrower)
uniform float rise = 0.6;             // noise climbs this many column-lengths/s
uniform float opacity = 0.75;
uniform float streak = 1.0;           // noise contrast
uniform float shade = 1.0;            // brightness multiplier (inner core darker)
uniform float fade_in = 1.0;          // 0..1, the node's appear/vanish fade
uniform float lumpy = 0.18;           // radius displacement by noise
uniform float flare = 0.12;           // the mouth above the top segment, in t

varying vec3 v_cyl;                   // (cos, sin) * r, height along column
varying float v_t;
varying vec3 v_col;
varying vec3 v_nrm;
varying float v_r;
varying float v_ang;              // the spun angle (continuous across the seam)

float hash3(vec3 p) {
	p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float vnoise(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(hash3(i), hash3(i + vec3(1, 0, 0)), f.x),
			mix(hash3(i + vec3(0, 1, 0)), hash3(i + vec3(1, 1, 0)), f.x), f.y),
		mix(mix(hash3(i + vec3(0, 0, 1)), hash3(i + vec3(1, 0, 1)), f.x),
			mix(hash3(i + vec3(0, 1, 1)), hash3(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

vec4 spine_at(int i) {
	int k = clamp(i, 0, count - 1);
	return mix(spine_prev[k], spine_cur[k], blend);
}

// Catmull-Rom through the spine, f in segment index units.
vec4 spine_f(float f) {
	float fi = floor(f);
	float u = f - fi;
	int i = int(fi);
	vec4 p0 = spine_at(i - 1);
	vec4 p1 = spine_at(i);
	vec4 p2 = spine_at(i + 1);
	vec4 p3 = spine_at(i + 2);
	float u2 = u * u;
	float u3 = u2 * u;
	return 0.5 * ((2.0 * p1) + (-p0 + p2) * u + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * u2
			+ (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * u3);
}

void vertex() {
	float t = UV.y;
	float n1 = float(max(count - 1, 1));
	float f = clamp(t, 0.0, 1.0) * n1;
	vec4 sp = spine_f(f);
	// Radius: the sim's hyperbolic profile (2x at the top, 1/8 at the foot),
	// smoothed in log space so the trumpet does not kink at segment 1.
	float fi = floor(f);
	float ra = max(spine_at(int(fi)).w, 0.01);
	float rb = max(spine_at(int(fi) + 1).w, 0.01);
	float r = exp(mix(log(ra), log(rb), smoothstep(0.0, 1.0, f - fi)));
	vec3 top = spine_at(0).xyz;
	vec3 axis = normalize(spine_at(0).xyz - spine_at(min(2, count - 1)).xyz + vec3(0.0, 1e-3, 0.0));
	if (t < 0.0) {
		// The mouth: continue up the top segment's axis, flaring out.
		float m = -t / max(flare, 1e-3);
		sp.xyz = top + axis * m * 0.9;
		r = max(spine_at(0).w, 0.01) * (1.0 + 0.45 * m * m);
	}
	float ang = UV.x * 6.2831853;
	// Spin faster where narrow (angular momentum), slower at the wide top.
	float w = spin / max(r, 0.25);
	float a_rot = ang + clock * w;
	vec3 cp = vec3(cos(a_rot), sin(a_rot), t * 6.0 - clock * rise * 6.0);
	float lump = vnoise(cp * vec3(1.6, 1.6, 1.0) + vec3(0.0, 0.0, clock * 0.7)) - 0.5;
	r *= radius_k * (1.0 + lumpy * 2.0 * lump);
	vec3 dir = vec3(cos(ang), 0.0, sin(ang));
	VERTEX = sp.xyz + dir * r;
	v_nrm = dir;
	v_r = r;
	v_t = t;
	v_cyl = vec3(cos(a_rot) * 2.2, sin(a_rot) * 2.2, t * 11.0 - clock * rise * 11.0);
	v_ang = a_rot;
	// The tint climbs the column as the sim's does (a segment a turn).
	int ti = clamp(int(round(f)), 0, count - 1);
	v_col = tint[ti].rgb;
}

void fragment() {
	// Rotating, rising dust: two noise octaves in cylinder space, plus twisted
	// bands (three spiral arms winding up the column) that the noise breaks up.
	vec3 q = v_cyl;
	float n = vnoise(q * vec3(1.0, 1.0, 0.6)) * 0.6
			+ vnoise(q * vec3(2.3, 2.3, 1.7) + vec3(5.2, 1.3, 0.0)) * 0.4;
	float band = 0.5 + 0.5 * sin(v_ang * 3.0 + v_t * 26.0 + (n - 0.5) * 4.0);
	float m = mix(n, band, 0.45);
	float dens = 0.14 + 0.86 * smoothstep(0.25 - 0.1 * streak, 0.92, m);
	// Fine grain so the strands read as dust rather than sheets.
	float grain = vnoise(q * vec3(5.5, 5.5, 3.5) + vec3(0.0, 0.0, 3.1));
	dens *= 0.6 + 0.65 * grain;
	// Ends: the mouth thins into the sky, the foot into the dust skirt.
	float ends = smoothstep(-flare, -flare * 0.2, v_t) * (1.0 - smoothstep(0.86, 1.0, v_t) * 0.6);
	// A shell seen edge-on holds more dust than one seen face-on.
	vec3 vn = normalize((VIEW_MATRIX * vec4(v_nrm, 0.0)).xyz);
	float rim = 1.0 - abs(dot(vn, VIEW));
	float view_k = mix(0.55, 1.0, smoothstep(0.0, 0.9, rim));
	// The narrow lower column carries the most dust (the original's is solid there).
	float low = mix(1.0, 1.7, smoothstep(0.3, 0.9, v_t)) * mix(1.3, 1.0, smoothstep(0.0, 0.3, v_t));
	float a = opacity * dens * ends * view_k * low * fade_in;
	// A fixed fake key light from the upper left, shading one flank.
	vec3 key = normalize(vec3(-0.6, 0.3, 0.45));
	float lit = 0.8 + 0.5 * max(dot(v_nrm, key), 0.0) - 0.15 * max(-dot(v_nrm, key), 0.0);
	vec3 c = v_col * lit * shade * (0.62 + 0.6 * m);
	ALBEDO = c;
	ALPHA = clamp(a, 0.0, 1.0);
}
