shader_type spatial;
// OURS (the Ascension spell Sacrifice). A camera-facing quad: a SMALL white-hot
// core ringed by blue-violet radial spikes, after the outro's burst (frame
// ~1535: a hard white centre, long thin violet-blue spikes, a soft blue glow).
// `amount` scales the light; `rays` is the number of spikes (0 = a plain glow);
// `hole` (0..1) clears the middle of the soft halo so a body inside it stays
// visible through the glow.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float amount = 1.0;
uniform float rays = 8.0;
uniform float spin = 0.0;
uniform float core = 1.0;           // the white core's strength
uniform float hole = 0.0;
uniform vec3 col : source_color = vec3(0.35, 0.45, 1.0);
uniform vec3 col_ray : source_color = vec3(0.50, 0.35, 1.0);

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
	float r = length(p);
	float ang = atan(p.y, p.x);
	float c = exp(-r * r * 60.0) * core;                       // small and hot
	float halo = exp(-r * 4.0) * 0.35 * mix(1.0, smoothstep(0.04, 0.5, r), hole);
	float ray = 0.0;
	if (rays > 0.5) {
		ray = pow(abs(cos(ang * rays * 0.5 + spin)), 30.0) * exp(-r * 2.2)
			+ 0.5 * pow(abs(cos(ang * rays * 0.5 + spin * 0.6 + 0.4)), 70.0) * exp(-r * 1.4);
		ray *= smoothstep(0.02, 0.18, r);                      // spikes start outside the core
	}
	float edge = 1.0 - smoothstep(0.75, 1.0, r);
	vec3 light = col * halo + col_ray * ray * 1.4 + mix(col, vec3(1.0), 0.85) * c;
	ALBEDO = light * amount * edge;
	ALPHA = 1.0;
}
