shader_type spatial;
// OURS (Ascension Convert / Teleport looks). A camera-facing radial flash:
// hot core, coloured rim, a few soft rays. Additive, unlit. `age` runs 0
// (birth) .. 1 (gone); `implode` 1 plays it backwards in size (a flash that
// gathers in to a point rather than bursting out).
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

float sq(float x) {
	return x * x;
}

uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float time_s = 0.0;
uniform float intensity = 1.0;
uniform float rays = 0.5;
uniform float ray_count = 3.0;
uniform float implode = 0.0;
uniform vec3 c_hot : source_color = vec3(1.0, 1.0, 1.0);
uniform vec3 c_rim : source_color = vec3(1.0, 0.75, 0.30);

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
	float ray = pow(max(abs(cos(ang * ray_count + time_s * 1.5)), 0.0), 18.0) * rays;
	float k = exp(-r * r * 7.0) + exp(-r * 3.2) * 0.25 + ray * exp(-r * 3.0);
	k *= smoothstep(1.0, 0.7, r);
	float f = 1.0 - age;
	k *= mix(f * f, sin(age * 3.14159), implode);
	vec3 col = mix(c_rim, c_hot, clamp(exp(-r * r * 10.0) * 1.3, 0.0, 1.0));
	ALBEDO = col * k * intensity;
	ALPHA = 1.0;
}
