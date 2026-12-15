shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;
// Purple cast lightning (OURS, render/CastLightning.gd). Camera-facing ribbons and
// glow quads built on the CPU as world-space centre lines: VERTEX is the polyline
// point, NORMAL its tangent, UV the side (-1..1; glow quads use both axes),
// UV2.x = 1 for a glow quad, UV2.y = the half width in world units.
uniform float bias = 0.04;   // toward the camera, so an arc on a hand is not buried in it
varying float v_glow;
void vertex() {
	vec4 c = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	if (UV2.x > 0.5) {
		c.xy += UV * UV2.y;
	} else {
		vec2 d = (MODELVIEW_MATRIX * vec4(NORMAL, 0.0)).xy;
		d = length(d) < 1e-5 ? vec2(0.0, 1.0) : normalize(d);
		c.xy += vec2(-d.y, d.x) * UV.y * UV2.y;
	}
	c.z += bias;
	v_glow = UV2.x;
	POSITION = PROJECTION_MATRIX * c;
}
void fragment() {
	float a;
	vec3 col;
	if (v_glow > 0.5) {
		a = clamp(1.0 - length(UV), 0.0, 1.0);
		a *= a;
		col = COLOR.rgb;
		a *= COLOR.a;
	} else {
		// one ribbon per arc, graded across its width: violet halo, the body
		// colour (#c050e0), a white-pink core (COLOR.a is the arc's intensity)
		float t = 1.0 - abs(UV.y);
		col = mix(vec3(0.50, 0.12, 0.80), vec3(0.75, 0.31, 0.88), smoothstep(0.05, 0.5, t));
		col = mix(col, vec3(1.0, 0.82, 1.0), smoothstep(0.72, 0.9, t));
		a = mix(0.42 * smoothstep(0.0, 0.15, t), 0.97, smoothstep(0.3, 0.55, t)) * COLOR.a;
	}
	ALBEDO = pow(col, vec3(2.2));   // authored as screen (sRGB) colour
	ALPHA = a;
}
