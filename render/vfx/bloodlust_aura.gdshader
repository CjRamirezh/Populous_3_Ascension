shader_type spatial;
// OURS (Ascension Bloodlust look, render/vfx/BloodlustVfx.gd). One quad per
// bloodlusted person (render/vfx/AuraLayer.gd), additive, in the red of the
// original's overlay (sprites 1478.., AL0 block 0).
//
// mode 0 "pulse": a heartbeat — a red glow hugging the body and a pool of red
// light under the feet that throb lub-dub, with a ring that leaves the body on
// every beat.
// mode 1 "rage": the pulse plus flame licking up the body and embers rising
// off it, the original's flame-over-the-head made the whole figure's.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

float sq(float x) {
	return x * x;
}

#include "res://render/vfx/people_aura.gdshaderinc"

uniform float mode = 1.0;
uniform float intensity = 1.0;
uniform float bpm = 96.0;
// Toned down for the Ascension default (about a third less glow and alpha, a
// less saturated red, a smaller aura, sparser smaller embers): fired-up
// warriors, not a red explosion.
uniform vec3 c_core : source_color = vec3(1.0, 0.62, 0.30);
uniform vec3 c_blood : source_color = vec3(0.92, 0.20, 0.13);
uniform float aura_scale = 0.78;      // reach of the flames and glow
uniform float ember_gate = 0.80;      // an ember cell lights above this (0.72 was dense)

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

float fbm(vec2 p) {
	float a = 0.5;
	float s = 0.0;
	for (int i = 0; i < 4; i++) {
		s += a * noise(p);
		p = p * 2.03 + vec2(1.7, 9.2);
		a *= 0.5;
	}
	return s;
}

// Distance from the body's spine (feet 0.08 .. head 0.9), x weighted so the
// capsule is a figure's width rather than a ball.
float body_d(vec2 b) {
	return length(vec2(b.x * 1.5, b.y - clamp(b.y, 0.10, 0.88)));
}

void fragment() {
	float beat_t = TIME * bpm / 60.0 + v_seed;
	float ph = fract(beat_t);
	float hb = exp(-sq(ph * 9.0)) + 0.65 * exp(-sq((ph - 0.24) * 9.0));
	float d = body_d(v_body);
	// The body glow: tight and hot, swelling on the beat.
	float glow = exp(-d * d / ((0.012 + 0.012 * hb) * aura_scale)) * (0.25 + 0.45 * hb);
	// The ring each beat throws off the body.
	float rr = 0.06 + ph * 0.42;
	float ring = exp(-sq((d - rr) / 0.03)) * sq(1.0 - ph) * 1.2;
	// The pool of light at the feet: a flattened disc on the ground.
	vec2 g = vec2(v_body.x / 0.55, v_body.y / (0.55 * v_squash));
	float pool = exp(-dot(g, g) * 2.5 / aura_scale) * (0.45 + 0.6 * hb);
	// The glow over the body is kept low: the figure must stay readable.
	vec3 col = c_blood * (glow * 0.45 + ring + pool) + c_core * glow * glow * 0.25;
	if (mode > 0.5) {
		// Flames: noise scrolled upward, shaped by the distance from the body
		// and tapering with height so the tongues lick off the top.
		vec2 fp = vec2(v_body.x * 7.0 + v_seed * 3.1, v_body.y * 4.5 - TIME * 2.6);
		float n = fbm(fp);
		float reach = (0.16 + 0.22 * clamp(1.2 - v_body.y, 0.0, 1.0) + 0.06 * hb) * aura_scale;
		float flame = smoothstep(reach, reach * 0.25, d - (n - 0.45) * 0.22);
		flame *= smoothstep(-0.05, 0.25, v_body.y) * smoothstep(1.35, 0.9, v_body.y);
		// Keep the figure readable: the fire wreathes the silhouette and leaps
		// off the head, thin over the body itself.
		flame *= mix(0.04, 1.0, smoothstep(0.02, 0.16, d));
		float hot = flame * flame * 0.7;
		col += mix(c_blood, c_core, hot) * flame * 0.55;
		// Embers: a grid of cells scrolling up, one spark in each that lives
		// out its cell, sparse and only near the body.
		for (int l = 0; l < 2; l++) {
			float sc = 9.0 + float(l) * 5.0;
			vec2 ep = vec2(v_body.x * sc, v_body.y * sc * 0.6 - TIME * (2.2 + float(l)));
			vec2 cell = floor(ep);
			float rnd = hash(cell + float(l) * 17.0 + v_seed);
			if (rnd > ember_gate) {
				vec2 ctr = vec2(hash(cell + 3.1), hash(cell + 7.7)) * 0.6 + 0.2;
				float sd = length(fract(ep) - ctr);
				float life = fract(ep.y);
				float spark = exp(-sd * sd * 260.0) * smoothstep(0.55, 0.15, abs(v_body.x))
						* smoothstep(1.4, 0.7, v_body.y);
				col += mix(c_core, vec3(1.0, 0.85, 0.5), 0.5) * spark * 1.6;
			}
		}
	}
	ALBEDO = col * intensity * v_fade;
	ALPHA = 1.0;
}
