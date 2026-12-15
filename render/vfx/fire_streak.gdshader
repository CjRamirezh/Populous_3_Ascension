// OURS (Ascension Firestorm/Volcano looks). A falling fireball's streak: a quad
// locked to `axis` (the direction the tail trails, world space) and turned about
// it to face the camera. The node's origin is the HEAD; the tail runs `len` wu
// along `axis`. White-hot at the head, orange, then dull red smoke at the tail.
// Additive, HDR.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled,
	skip_vertex_transform;

uniform vec3 axis = vec3(0.0, 1.0, 0.0);
uniform float len = 2.0;
uniform float width = 0.35;
uniform float intensity = 1.0;
uniform float time_s = 0.0;
uniform float seed = 0.0;
uniform vec3 c_hot : source_color = vec3(1.0, 0.95, 0.75);
uniform vec3 c_mid : source_color = vec3(1.0, 0.50, 0.10);
uniform vec3 c_tail : source_color = vec3(0.55, 0.10, 0.02);

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7)) + seed) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

void vertex() {
	vec3 c = MODEL_MATRIX[3].xyz;
	vec3 ax = normalize(axis);
	vec3 to_cam = normalize(CAMERA_POSITION_WORLD - c);
	vec3 side = cross(ax, to_cam);
	if (dot(side, side) < 1e-6) {
		side = INV_VIEW_MATRIX[0].xyz;
	}
	side = normalize(side);
	// Quad y -0.5 (head) .. +0.5 (tail); the head end gets a little round cap.
	float along = (VERTEX.y + 0.5) * len - width * 0.5;
	vec3 w = c + side * VERTEX.x * width + ax * along;
	VERTEX = (VIEW_MATRIX * vec4(w, 1.0)).xyz;
	NORMAL = (VIEW_MATRIX * vec4(to_cam, 0.0)).xyz;
}

void fragment() {
	// UV.y: 1 at the head end, 0 at the tail.
	float t = 1.0 - UV.y;
	float x = abs(UV.x * 2.0 - 1.0);
	float taper = mix(1.0, 0.25, t);
	float across = 1.0 - smoothstep(taper * 0.35, taper, x);
	float n = vnoise(vec2(UV.x * 4.0, t * 6.0 + time_s * 9.0));
	float k = across * exp(-t * 3.2) * (0.75 + 0.5 * n);
	vec3 col = mix(c_hot, c_mid, smoothstep(0.03, 0.3, t));
	col = mix(col, c_tail, smoothstep(0.3, 0.9, t));
	ALBEDO = col * intensity * (1.0 + 2.0 * exp(-t * 14.0));
	ALPHA = clamp(k, 0.0, 1.0);
}
