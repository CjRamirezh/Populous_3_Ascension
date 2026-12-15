shader_type spatial;
// OURS (Ascension planet select): every planet's outer atmosphere and the
// selection glow, one MultiMesh. Per instance: transform (origin = the planet,
// basis scale = its radius), INSTANCE_CUSTOM = (atmosphere rgb, selection 0..1).
// A camera-facing quad of 6 radii; brighter toward the sun.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;

uniform vec3 sun_pos = vec3(0.0);
uniform float pulse = 0.0;

varying vec4 custom;
varying vec3 sun_dir_v;    // the sun's direction in view space

void vertex() {
	custom = INSTANCE_CUSTOM;
	mat4 mv = VIEW_MATRIX * MODEL_MATRIX;
	float s = length(MODEL_MATRIX[0].xyz);
	vec4 c = mv * vec4(0.0, 0.0, 0.0, 1.0);
	c.xy += VERTEX.xy * s * 3.0;
	POSITION = PROJECTION_MATRIX * c;
	vec3 sv = (VIEW_MATRIX * vec4(sun_pos, 1.0)).xyz;
	sun_dir_v = normalize(sv - (mv * vec4(0.0, 0.0, 0.0, 1.0)).xyz);
}

void fragment() {
	vec2 p = (UV - 0.5) * 6.0;            // in planet radii
	p.y = -p.y;
	float r = length(p);
	float sunward = dot(normalize(p), normalize(sun_dir_v.xy + vec2(1e-5)));
	float day = 0.25 + 0.75 * smoothstep(-0.6, 0.8, sunward);
	float atm = exp(-(r - 1.0) * 14.0) * 0.55 * day;
	float sel = custom.a;
	float rq = (r - 1.55 - 0.08 * pulse) * 7.0;
	float ring = exp(-rq * rq) * 0.55;
	float halo = exp(-(r - 1.0) * 2.2) * 0.35;
	vec3 gold = vec3(1.0, 0.82, 0.45);
	vec3 col = custom.rgb * atm + gold * sel * (ring + halo * (0.6 + 0.4 * pulse));
	ALBEDO = col * (1.0 - smoothstep(2.4, 3.0, r)) * smoothstep(0.96, 1.0, r);
	ALPHA = 1.0;
}
