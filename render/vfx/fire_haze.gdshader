// OURS (Ascension Firestorm/Volcano looks). Heat shimmer: a camera-facing quad
// that re-draws the screen behind it through a rising, wobbling offset. Its
// strength fades to nothing at the quad's edge, so it has no outline. Opaque
// geometry only (the screen copy is taken before transparents), which is what
// heat haze should bend anyway — so FireKit.haze() gives the material a low
// render_priority: it draws FIRST among the transparents, and the glow, smoke
// and sparks then land on top of the bent ground instead of being painted over
// by an opaque-only copy.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled;

uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform float strength = 0.0;
uniform float time_s = 0.0;
uniform float lift = 0.3;     // the haze is strongest this far up the quad (0..1)

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

void vertex() {
	mat4 mv = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1],
			INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
	mv = mv * mat4(vec4(length(MODEL_MATRIX[0].xyz), 0.0, 0.0, 0.0),
			vec4(0.0, length(MODEL_MATRIX[1].xyz), 0.0, 0.0),
			vec4(0.0, 0.0, length(MODEL_MATRIX[2].xyz), 0.0),
			vec4(0.0, 0.0, 0.0, 1.0));
	MODELVIEW_MATRIX = mv;
	MODELVIEW_NORMAL_MATRIX = mat3(mv);
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float m = 1.0 - smoothstep(0.2, 0.95, length(vec2(p.x, (p.y + lift) * 0.8)));
	// ...and to exactly nothing at every edge of the quad.
	m *= (1.0 - smoothstep(0.75, 1.0, abs(p.x))) * (1.0 - smoothstep(0.75, 1.0, abs(p.y)));
	m *= strength;
	if (m < 0.002) {
		discard;
	}
	vec2 q = UV * vec2(7.0, 5.0) + vec2(0.0, time_s * 2.2);
	vec2 off = vec2(vnoise(q) - 0.5, vnoise(q + vec2(5.2, 1.3)) - 0.5);
	vec3 c = textureLod(screen_tex, SCREEN_UV + off * m * 0.018, 0.0).rgb;
	ALBEDO = c;
	ALPHA = clamp(m * 3.0, 0.0, 1.0);
}
