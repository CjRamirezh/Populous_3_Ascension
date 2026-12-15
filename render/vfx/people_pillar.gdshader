shader_type spatial;
// OURS (Ascension Convert / Teleport looks). A column of light standing on
// the node's origin: a quad turned to face the camera about the WORLD vertical
// (a cylindrical billboard), `width` x `height` world units times the node's
// scale, bright at its axis and its foot, fading to nothing at the top, with
// faint streaks running up it. Additive, unlit. `age` 0..1 over the item's
// life: it rises in fast (`grow`), holds, then thins and fades.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

float sq(float x) {
	return x * x;
}

uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float time_s = 0.0;
uniform float intensity = 1.0;
uniform float width = 0.6;
uniform float height = 3.0;
uniform float grow = 0.12;
uniform float streak_dir = 1.0;          // +1 streaks run up, -1 down
uniform vec3 c_core : source_color = vec3(1.0, 0.97, 0.85);
uniform vec3 c_edge : source_color = vec3(1.0, 0.72, 0.25);
// Optional colour shift over the item's life (Convert: from the wild man's pale
// ash to his new tribe's colour). shift_on 0 leaves the column one colour.
uniform float shift_on = 0.0;
uniform vec3 c_core2 : source_color = vec3(1.0, 0.97, 0.85);
uniform vec3 c_edge2 : source_color = vec3(1.0, 0.72, 0.25);

varying vec2 v_uv;

void vertex() {
	vec3 o = MODEL_MATRIX[3].xyz;
	float s = length(MODEL_MATRIX[0].xyz);
	vec3 up = vec3(0.0, 1.0, 0.0);
	vec3 to_cam = CAMERA_POSITION_WORLD - o;
	vec3 right = normalize(cross(up, to_cam));
	float hh = height * s * clamp(age / max(grow, 1e-3), 0.0, 1.0);
	vec3 wp = o + right * VERTEX.x * width * s + up * (VERTEX.y + 0.5) * hh;
	POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(wp, 1.0));
	v_uv = vec2(VERTEX.x * 2.0, VERTEX.y + 0.5);
}

void fragment() {
	float x = abs(v_uv.x);
	float y = v_uv.y;
	float thin = mix(1.0, 0.35, smoothstep(0.4, 1.0, age));
	float core = exp(-sq(x / (0.22 * thin)));
	float body = exp(-sq(x / (0.55 * thin))) * 0.45;
	float vfade = pow(max(1.0 - y, 0.0), 1.4) * smoothstep(0.0, 0.04, y);
	float foot = exp(-y * 9.0) * 0.6;
	float streak = 0.75 + 0.25 * sin(v_uv.x * 23.0 + 1.3) * sin(y * 18.0 - time_s * 14.0 * streak_dir);
	float f = 1.0 - smoothstep(0.35, 1.0, age);
	float sh = shift_on * smoothstep(0.1, 0.55, age);
	vec3 ce = mix(c_edge, c_edge2, sh);
	vec3 cc = mix(c_core, c_core2, sh);
	vec3 col = mix(ce, cc, core) * (core * 1.4 + body) * vfade * streak
			+ ce * foot * exp(-x * 2.0);
	ALBEDO = col * f * intensity;
	ALPHA = 1.0;
}
