shader_type spatial;
// OURS (Ascension Magical Shield look, render/vfx/ShieldVfx.gd). One quad per
// shielded person (render/vfx/AuraLayer.gd), additive, in the tribe colour the
// original's rings take from AL0 (blue, red, yellow, green).
//
// mode 0 "rings": three glowing hoops orbiting the body at different tilts
// (a precessing gyroscope), a shimmer and bead of light running round each,
// a fresnel rim, a gentle pulse; near half brighter than far half. (The
// original's own rings ride up and down the body on a 16-step orbit,
// 0x59d9d8; this look orbits instead.)
// mode 1 "bubble": a fresnel sphere round the body with a hexagonal lattice
// lit by a band that sweeps up and down on that same orbit.
// mode 2 "flame rings": the same three tilted rings, each a soft additive band
// of flame (scrolling noise licking up off the ring, a hot core, a tribe-colour
// body) with embers shed along the orbit.
// mode 3 "wards": the three rings as thin luminous runic bands (a ring of
// broken dashes and tick marks that drift round it), a faint glow shell hugging
// the body, and a slow ripple that swells out across the shell and fades.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

float sq(float x) {
	return x * x;
}

#include "res://render/vfx/people_aura.gdshaderinc"

uniform float mode = 1.0;
uniform float intensity = 1.0;
// The orbit: 16 steps at the 40 Hz draw clock = 0.4 s up and down.
uniform float orbit_hz = 2.5;

float tri(float x) {
	return 1.0 - abs(2.0 * fract(x) - 1.0);
}

// Distance to the nearest hex edge, 0 on an edge; cell size 1.
float hex_edge(vec2 p) {
	const vec2 s = vec2(1.0, 1.7320508);
	vec4 hc = floor(vec4(p, p - vec2(0.5, 1.0)) / s.xyxy) + 0.5;
	vec4 h = vec4(p - hc.xy * s, p - (hc.zw + 0.5) * s);
	vec2 q = (dot(h.xy, h.xy) < dot(h.zw, h.zw)) ? h.xy : h.zw;
	q = abs(q);
	return 0.5 - max(dot(q, s * 0.5), q.x);
}

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash21(i), hash21(i + vec2(1.0, 0.0)), f.x),
			mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), f.x), f.y);
}

vec3 tribe_hot(vec3 c) {
	// The tribe colour, lifted toward white so it reads as light (and so the
	// red and green tribes do not go muddy under the additive blend).
	return c * c * 1.7 + c * 0.15;
}

void fragment() {
	vec3 col = tribe_hot(v_col.rgb);
	float t = TIME * orbit_hz + v_seed;
	float k = 0.0;
	if (mode < 0.5 || mode > 1.5) {
		// Three glowing hoops orbiting the body at different tilts, each tilt
		// axis precessing slowly about the vertical, so the figure is held in
		// a gentle gyroscope. Each hoop is a real 3D circle (radius R round the
		// body centre) projected through the camera's elevation: the distance
		// to its screen ellipse is taken to first order (|e - 1| / |grad e|),
		// and the near half is brighter than the far half. A bead of light
		// runs round each hoop and a soft shimmer rides it; the whole set
		// breathes. As the shield runs out (v_fade < 1) the hoops shrink and
		// dim. A faint fresnel rim on a sphere about the body adds the shimmer
		// of the field itself; nothing fills the inside, so the unit stays clear.
		float sinE = v_squash;
		float cosE = sqrt(max(1.0 - sinE * sinE, 0.0));
		float R = 0.44 * mix(0.8, 1.0, v_fade) * (1.0 + 0.04 * sin(TIME * 2.6 + v_seed * 6.283));
		vec2 q = v_body - vec2(0.0, 0.52);
		float px = length(fwidth(v_body));
		float w_core = max(0.014, px * 0.8);
		float w_glow = max(0.05, px * 2.5);
		float breathe = 0.9 + 0.1 * sin(TIME * 2.6 + v_seed * 6.283);
		for (int i = 0; i < 3; i++) {
			float fi = float(i);
			float dir = (i == 1) ? -1.0 : 1.0;
			float phi = TIME * 0.75 * dir + fi * 2.094 + v_seed * 6.283;
			float tl = 1.08 - 0.26 * fi;
			vec3 n = vec3(sin(tl) * cos(phi), cos(tl), sin(tl) * sin(phi));
			vec3 a = normalize(cross(vec3(0.0, 1.0, 0.0), n));
			vec3 b = cross(n, a);
			vec2 A = vec2(a.x, a.y * cosE - a.z * sinE);
			vec2 B = vec2(b.x, b.y * cosE - b.z * sinE);
			float det = A.x * B.y - A.y * B.x;
			det = (det < 0.0 ? -1.0 : 1.0) * max(abs(det), 0.06);
			vec2 M0 = vec2(B.y, -B.x) / (R * det);
			vec2 M1 = vec2(-A.y, A.x) / (R * det);
			vec2 w = vec2(dot(M0, q), dot(M1, q));
			float e = max(length(w), 1e-4);
			vec2 wd = w / e;
			float d = abs(e - 1.0) / max(length(wd.x * M0 + wd.y * M1), 1e-3);
			float depth_a = a.y * sinE + a.z * cosE;
			float depth_b = b.y * sinE + b.z * cosE;
			float pz = (w.x * depth_a + w.y * depth_b) / e;
			float front = mix(0.3, 1.0, smoothstep(-0.35, 0.35, pz));
			float th = atan(w.y, w.x);
			float shimmer = 0.7 + 0.5 * pow(0.5 + 0.5 * cos(th * 3.0 - TIME * 3.2 * dir + fi * 2.0), 3.0);
			float bead = exp(-sq(sin(0.5 * (th - TIME * 2.3 * dir - fi * 2.1))) / 0.05);
			if (mode < 0.5) {
				float line = exp(-sq(d / w_core)) * (1.2 + 1.4 * bead) + exp(-d / w_glow) * 0.34;
				k += line * front * shimmer * (1.0 - 0.12 * fi);
				col += vec3(1.0) * exp(-sq(d / w_core)) * bead * front * 0.25;
			} else if (mode < 2.5) {
				// Flame: the band's width is eaten by two octaves of noise that
				// scroll up the body (and drift round the ring), so its edge
				// licks and tears; the core stays a thin hot line.
				// Noise runs along the ring and licks off it: two octaves
				// scrolling round with the orbit and up with the heat.
				vec2 np = vec2(th * 2.4 - TIME * 1.6 * dir + fi * 7.0, TIME * 2.2 + fi * 3.0);
				float nz = 0.6 * vnoise(np) + 0.4 * vnoise(np * 2.7 + vec2(0.0, -TIME * 1.3));
				float wf = 0.05 + 0.15 * nz * nz * 2.0;
				float body = smoothstep(wf, 0.0, d) * (0.5 + 0.9 * nz);
				float core = exp(-sq(d / (w_core * 1.1))) * (0.4 + 0.5 * nz);
				// An edge-on ring stretches to a long streak: keep it inside the shell.
				float lim = exp(-sq(max(length(q) - R * 1.12, 0.0) / 0.04));
				k += (body * 0.95 + core * 0.45 + exp(-d / w_glow) * 0.12) * front * lim * (1.0 - 0.1 * fi);
				col += vec3(0.4, 0.55, 1.0) * body * front * 0.18;
				// Embers: a few sparks drifting up off the ring, cell-hashed.
				vec2 ep = vec2(th * 3.0 / 6.283 * 9.0 + fi * 11.0, 0.0);
				float ec = floor(ep.x);
				float ph = fract(TIME * (0.55 + 0.3 * hash21(vec2(ec, fi))) + hash21(vec2(fi, ec)));
				float ember = (hash21(vec2(ec, fi + 3.0)) > 0.55 ? 1.0 : 0.0)
						* exp(-sq(d - ph * 0.07) / 0.0008) * (1.0 - ph) * smoothstep(0.0, 0.15, ph)
						* (0.5 + 0.5 * step(0.5, fract(ep.x * 3.7)));
				k += ember * front * 0.9;
			} else {
				// Wards: a fine bright rim line, a dim inner line, a run of
				// dashes and ticks that turn round the ring.
				float rim = exp(-sq(d / (w_core * 0.55)));
				float dash_t = th / 6.2832 * 28.0 + TIME * 0.9 * dir + fi * 5.0;
				float id = floor(dash_t);
				float fr = fract(dash_t);
				float on = step(0.3, hash21(vec2(id, fi + 1.0)));
				float seg = smoothstep(0.08, 0.16, fr) * smoothstep(0.92, 0.84, fr) * on;
				float tick = step(0.78, hash21(vec2(id, fi + 9.0)))
						* exp(-sq((fr - 0.5) / 0.1)) * exp(-sq((d - 0.026) / (w_core * 1.2)));
				float inner = exp(-sq((d - 0.02) / (w_core * 0.7))) * seg;
				k += (rim * 0.8 + inner * 0.9 + tick * 1.3 + exp(-d / w_glow) * 0.10)
						* front * (0.9 + 0.1 * sin(TIME * 1.4 + fi));
				col += vec3(1.0) * rim * bead * front * 0.12;
			}
		}
		k *= breathe;
		vec2 p = vec2(v_body.x / 0.5, (v_body.y - 0.52) / 0.62);
		float r = length(p);
		float rim = smoothstep(0.72, 1.0, r) * smoothstep(1.12, 0.98, r);
		float tw = 0.6 + 0.4 * sin(atan(p.x, p.y) * 6.0 + TIME * 2.2 + v_seed * 6.283)
				* sin(p.y * 9.0 - TIME * 1.7);
		k += rim * tw * 0.10;
		if (mode > 2.5) {
			// The glow shell hugging the body, and the ripple that swells
			// across it (no hit signal reaches render code, so it is a slow
			// periodic pulse), fading as it goes.
			float zz = sqrt(max(1.0 - r * r, 0.0));
			float fres2 = pow(max(1.0 - zz, 0.0), 1.8) * step(r, 1.0);
			float ph = fract(TIME * 0.35 + v_seed);
			float wave = exp(-sq((r - ph * 1.05) / 0.09)) * (1.0 - ph) * step(r, 1.12);
			k += fres2 * 0.30 + wave * 0.55 + smoothstep(0.9, 1.0, r) * smoothstep(1.08, 1.0, r) * 0.08;
		}
	} else {
		// The sphere: body x in -0.5..0.5, y in -0.1..1.1, squashed a little
		// wide so it reads as a ball round a narrow figure.
		vec2 p = vec2(v_body.x / 0.52, (v_body.y - 0.5) / 0.66);
		float r = length(p);
		if (r > 1.0) {
			discard;
		}
		float z = sqrt(max(1.0 - r * r, 0.0));
		float fres = pow(max(1.0 - z, 0.0), 2.2);
		vec3 n = vec3(p, z);
		float lon = atan(n.x, n.z) + TIME * 0.6 + v_seed;
		float lat = asin(clamp(n.y, -1.0, 1.0));
		float he = hex_edge(vec2(lon * 2.4, lat * 2.6));
		float hexl = exp(-sq(he / 0.045));
		float sweep = 1.6 * tri(t * 0.5) - 0.8;
		float band = exp(-sq((n.y - sweep) / 0.28));
		float spec = exp(-dot(p - vec2(-0.38, 0.45), p - vec2(-0.38, 0.45)) * 22.0);
		k = fres * 0.9 + hexl * (0.10 + 1.1 * band) * (0.35 + 0.65 * fres)
				+ band * 0.07 + smoothstep(0.93, 1.0, r) * 0.6;
		col = mix(col, vec3(1.0), spec * 0.8);
		k += spec * 0.35;
	}
	ALBEDO = col * k * intensity * v_fade;
	ALPHA = 1.0;
}
