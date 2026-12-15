shader_type spatial;
// OURS (the Ascension spell Sacrifice). The column of mana light, after the
// outro's shaft (frame ~1600): a pale core fading outward into saturated blue
// and violet edges, turbulent streaks scrolling up it, brightest at its foot.
// Only a thin axis of it is near-white; the body is blue-violet.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float amount = 1.0;
uniform float time_s = 0.0;
uniform float height = 9.0;
uniform vec3 col_core : source_color = vec3(0.45, 0.65, 1.0);
uniform vec3 col_edge : source_color = vec3(0.45, 0.22, 1.0);

varying vec3 lp;

void vertex() {
	lp = VERTEX;
}

void fragment() {
	float h = clamp(lp.y / height + 0.5, 0.0, 1.0);
	float ang = atan(lp.z, lp.x);
	float facing = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float streak = 0.6 + 0.4 * sin(ang * 7.0 + h * 11.0 - time_s * 7.0)
		* sin(ang * 3.0 - h * 5.0 + time_s * 3.1);
	float vert = pow(1.0 - h, 0.9) * smoothstep(0.0, 0.03, h);
	float k = vert * streak * (0.15 + 0.85 * pow(facing, 1.6));
	vec3 col = mix(col_edge, col_core, pow(facing, 1.5));
	col += vec3(1.0) * pow(facing, 10.0) * 0.30;               // a thin white axis only
	ALBEDO = col * k * amount;
	ALPHA = 1.0;
}
