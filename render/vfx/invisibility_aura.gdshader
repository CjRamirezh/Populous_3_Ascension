shader_type spatial;
// OURS (Ascension Invisibility look, render/vfx/InvisibilityVfx.gd). One quad
// per invisible person the local player can see (his own; render/vfx/
// AuraLayer.gd). It REFRACTS what lies behind the figure: the scene's opaque
// pass is re-sampled through a rippling offset inside a body-shaped mask, so
// the person reads as a pane of bent air. The sprite itself is drawn after
// this (lower render_priority) at a reduced alpha, so a faint figure sits in
// the shimmer.
//
// mode 0 "shimmer": a gentle heat-haze ripple with a cool edge.
// mode 1 "cloak": stronger, faster bending with a split of the colour
// channels at the edge and a few glints crawling over the figure.
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

#include "res://render/vfx/people_aura.gdshaderinc"

uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform float mode = 0.0;
uniform float strength_px = 5.0;
uniform vec3 c_edge : source_color = vec3(0.70, 0.86, 1.0);

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

void fragment() {
	vec2 b = v_body;
	// A FIGURE, not a capsule: head, torso and legs, the edge broken up by a
	// slow wobble so it never reads as a glass tube.
	float dh = length(b - vec2(0.0, 0.86)) - 0.10;
	float dt = length(vec2(b.x, b.y - clamp(b.y, 0.36, 0.70))) - 0.15;
	float dl = length(vec2(b.x, b.y - clamp(b.y, 0.04, 0.36))) - 0.10;
	float d = min(min(dh, dt), dl);
	d += 0.03 * sin(b.y * 23.0 + TIME * 3.0 + v_seed) * sin(b.x * 19.0 - TIME * 2.0);
	float mask = smoothstep(0.07, -0.03, d) * v_fade;
	if (mask <= 0.002) {
		discard;
	}
	float cloak = step(0.5, mode);
	float sp = mix(1.0, 1.8, cloak);
	vec2 wob = vec2(sin(b.y * 38.0 + TIME * 5.0 * sp + b.x * 9.0 + v_seed),
			cos(b.y * 27.0 - TIME * 4.0 * sp + b.x * 15.0 + v_seed * 1.7));
	wob += 0.5 * vec2(sin(b.y * 71.0 - TIME * 9.0), cos(b.x * 63.0 + TIME * 7.0));
	float amp = strength_px * mix(1.0, 1.9, cloak);
	vec2 px = 1.0 / VIEWPORT_SIZE;
	vec2 uv = SCREEN_UV + wob * amp * px * mask;
	vec3 bg;
	if (cloak > 0.5) {
		vec2 sh = vec2(2.0, 0.0) * px * mask;
		bg = vec3(texture(screen_tex, uv + sh).r, texture(screen_tex, uv).g,
				texture(screen_tex, uv - sh).b);
	} else {
		bg = texture(screen_tex, uv).rgb;
	}
	// The edge of the bent air catches a little cold light.
	float edge = smoothstep(0.0, 0.5, mask) * smoothstep(1.0, 0.5, mask);
	vec3 col = bg + c_edge * edge * mix(0.24, 0.30, cloak);
	if (cloak > 0.5) {
		vec2 gp = vec2(b.x * 14.0, b.y * 9.0 - TIME * 1.5);
		vec2 cell = floor(gp);
		if (hash(cell + v_seed) > 0.8) {
			vec2 ctr = vec2(hash(cell + 2.3), hash(cell + 5.9)) * 0.6 + 0.2;
			float g = exp(-dot(fract(gp) - ctr, fract(gp) - ctr) * 90.0);
			float tw = 0.5 + 0.5 * sin(TIME * 9.0 + hash(cell) * 30.0);
			col += c_edge * g * tw * 0.9 * mask;
		}
	}
	ALBEDO = col;
	ALPHA = mask;
}
