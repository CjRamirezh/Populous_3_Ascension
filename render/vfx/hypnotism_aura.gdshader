shader_type spatial;
// OURS (Ascension Hypnotism look, render/vfx/HypnotismVfx.gd). One quad per
// hypnotised person (render/vfx/AuraLayer.gd), additive, centred over the
// head, in the yellow of the original's dizzy stars (sprites 1553.., AL0
// block 5).
//
// mode 0 "stars": four glowing four-point stars orbiting the head on a
// horizontal circle, each with a short fading trail; the near ones larger and
// brighter than the far ones, so the orbit reads as 3D.
// mode 1 "swirl": a hypnotic spiral spinning on a disc above the head,
// yellow arms over violet, with a bright eye at its centre.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

float sq(float x) {
	return x * x;
}

#include "res://render/vfx/people_aura.gdshaderinc"

uniform float mode = 0.0;
uniform float intensity = 1.0;
uniform vec3 c_star : source_color = vec3(1.0, 0.86, 0.30);
uniform vec3 c_violet : source_color = vec3(0.70, 0.30, 1.0);
uniform float head_y = 1.04;

float star(vec2 q, float s) {
	float r2 = dot(q, q);
	float core = exp(-r2 / (s * s * 0.35));
	vec2 a = abs(q) / s;
	float rays = exp(-a.x * 9.0) * exp(-a.y * 1.6) + exp(-a.y * 9.0) * exp(-a.x * 1.6);
	return core * 1.6 + rays * 0.8;
}

void fragment() {
	vec2 c = vec2(0.0, head_y);
	vec2 q = v_body - c;
	vec3 col = vec3(0.0);
	if (mode < 0.5) {
		float R = 0.36;
		float spin = TIME * 3.2 + v_seed;
		// The orbit itself, faint: the original's halo ring, made of light.
		vec2 oq = vec2(q.x, q.y / v_squash);
		float orbit = exp(-sq((length(oq) - R) / 0.03));
		col += c_star * orbit * mix(0.25, 0.6, step(q.y, 0.0));
		for (int i = 0; i < 4; i++) {
			for (int j = 0; j < 6; j++) {
				float a = spin + float(i) * 1.5707963 - float(j) * 0.11;
				float depth = sin(a);          // > 0 far (above centre), < 0 near
				vec2 p = vec2(cos(a) * R, depth * R * v_squash);
				float near = 0.5 - 0.5 * depth;
				float s = mix(0.08, 0.14, near);
				float tail = j == 0 ? 1.0 : 0.35 * pow(max(1.0 - float(j) / 6.0, 0.0), 1.5);
				float k = star(q - p, j == 0 ? s : s * 0.55) * tail * mix(0.45, 1.0, near);
				col += mix(c_star, vec3(1.0), 0.35 * float(j == 0)) * k;
			}
		}
	} else {
		float R = 0.42;
		vec2 p = vec2(q.x, q.y / v_squash);
		float r = length(p) / R;
		if (r > 1.2) {
			discard;
		}
		float th = atan(p.y, p.x);
		float arms = 0.5 + 0.5 * sin(th * 3.0 + log(max(r, 0.02)) * 7.0 - TIME * 7.0 + v_seed);
		arms = smoothstep(0.35, 0.95, arms);
		float disc = smoothstep(1.0, 0.7, r) * smoothstep(0.0, 0.2, r);
		vec3 sc = mix(c_violet * 0.8, c_star * 1.3, arms);
		col = sc * disc * (0.45 + 0.9 * arms);
		col += vec3(1.0, 0.95, 0.75) * exp(-r * r * 30.0) * 1.4;
		col += c_star * exp(-sq((r - 1.0) / 0.06)) * 0.6;
	}
	ALBEDO = col * intensity * v_fade;
	ALPHA = 1.0;
}
