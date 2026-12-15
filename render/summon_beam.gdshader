shader_type spatial;
// OURS (Ascension look of the SUMMONS spells; render/SummonFx.gd). A column of
// light on a quad that turns about the WORLD vertical to face the camera (a
// cylindrical billboard), so it stays upright from every zoom view. The quad's
// foot is the node origin; it rises `height` units (the node's y scale).
// `prog` 0..1 drives it: the light pours down, holds, then thins away.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float prog : hint_range(0.0, 1.0) = 0.0;
uniform float energy = 1.5;
uniform float seed = 0.0;
uniform float time_s = 0.0;
uniform vec3 c_core : source_color = vec3(0.95, 0.97, 1.0);
uniform vec3 c_edge : source_color = vec3(0.40, 0.60, 1.0);

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7)) + seed * 5.7) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

void vertex() {
	// Local quad x in -0.5..0.5, y in 0..1 (QuadMesh centre_offset lifts it).
	vec3 origin = MODEL_MATRIX[3].xyz;
	vec3 to_cam = CAMERA_POSITION_WORLD - origin;
	vec3 side = normalize(cross(vec3(0.0, 1.0, 0.0), to_cam));
	float w = length(MODEL_MATRIX[0].xyz);
	float h = length(MODEL_MATRIX[1].xyz);
	vec3 wp = origin + side * VERTEX.x * w + vec3(0.0, VERTEX.y * h, 0.0);
	VERTEX = (VIEW_MATRIX * vec4(wp, 1.0)).xyz;
	MODELVIEW_MATRIX = mat4(1.0);
	MODELVIEW_NORMAL_MATRIX = mat3(1.0);
}

void fragment() {
	float x = UV.x * 2.0 - 1.0;          // across
	float y = 1.0 - UV.y;                // 0 at the foot, 1 at the top
	// The front of the light falls from the top over the first fifth.
	float front = 1.0 - smoothstep(0.0, 0.2, prog) * 1.05;
	float lit = smoothstep(front, front + 0.08, y);
	float thin = 1.0 - smoothstep(0.55, 1.0, prog);
	float wcore = mix(0.15, 0.04, smoothstep(0.4, 1.0, prog));
	float n = vnoise(vec2(x * 3.0, y * 6.0 - time_s * 2.5));
	float core = exp(-x * x / (wcore * wcore));
	float halo = exp(-x * x / 0.18) * 0.35 * (0.6 + 0.4 * n);
	float vert = smoothstep(0.0, 0.06, y) * (1.0 - smoothstep(0.75, 1.0, y));
	vec3 col = c_core * core + c_edge * halo;
	ALBEDO = col * energy * lit * thin * vert;
	ALPHA = 1.0;
}
