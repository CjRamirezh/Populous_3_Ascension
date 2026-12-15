shader_type spatial;
// OURS (Ascension Blast look, stylised variant). The crisp impact star: a white
// eight-point burst with a yellow rim and a dark outline, on a camera-facing quad.
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled;

uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform vec3 c_rim : source_color = vec3(1.0, 0.80, 0.15);
uniform vec3 c_line : source_color = vec3(0.35, 0.10, 0.02);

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
	float spike = pow(abs(cos(ang * 4.0)), 2.5);
	float edge = 0.30 + 0.70 * spike;
	if (r > edge) {
		discard;
	}
	vec3 col = vec3(1.0);
	if (r > edge - 0.10) {
		col = c_line;
	} else if (r > edge - 0.22) {
		col = c_rim;
	}
	ALBEDO = col;
	ALPHA = 1.0 - age * age * age;
}
