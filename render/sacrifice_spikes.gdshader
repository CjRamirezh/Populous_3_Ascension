shader_type spatial;
// OURS (the Ascension spell Sacrifice). The blast's radial light streaks, in 3D:
// one MultiMesh of thin streaks, each shot from the centre along its own
// direction (upward and sideways, like the outro's burst, f1535) with a bright
// head and a tail that lags it, drawn as quads stretched between the two
// projected points. `t` runs 0..1 over the burst; every position is computed
// here, so the whole burst is one draw call.
//
// INSTANCE_CUSTOM: rgb = the streak's unit direction, a = its length jitter.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform vec3 centre = vec3(0.0);
uniform float t = 0.0;
uniform float reach = 6.0;          // wu the longest streak reaches
uniform float width = 0.16;
uniform float intensity = 1.0;
uniform vec3 col_a : source_color = vec3(0.35, 0.45, 1.0);
uniform vec3 col_b : source_color = vec3(0.60, 0.30, 1.0);

varying float v_a;
varying float v_k;

void vertex() {
	vec3 dir = INSTANCE_CUSTOM.rgb;
	float jit = INSTANCE_CUSTOM.a;
	float h = 1.0 - pow(1.0 - clamp(t, 0.0, 1.0), 2.4);          // out fast, easing
	float tail = clamp(h - 0.35, 0.0, 1.0);
	vec3 head_p = centre + dir * reach * jit * h;
	vec3 tail_p = centre + dir * reach * jit * tail * 0.9;
	vec4 va = VIEW_MATRIX * vec4(head_p, 1.0);
	vec4 vb = VIEW_MATRIX * vec4(tail_p, 1.0);
	vec2 d = va.xy - vb.xy;
	float len = length(d);
	d = len > 1e-5 ? d / len : vec2(1.0, 0.0);
	vec2 perp = vec2(-d.y, d.x);
	float w = width * (0.5 + 0.8 * jit) * (1.0 - 0.6 * t);
	vec4 vp = mix(vb, va, VERTEX.x + 0.5);
	vp.xy += perp * VERTEX.y * 2.0 * w;
	POSITION = PROJECTION_MATRIX * vp;
	v_a = pow(1.0 - clamp(t, 0.0, 1.0), 1.4);
	v_k = jit;
}

void fragment() {
	float across = exp(-pow((UV.y - 0.5) * 2.0, 2.0) * 3.0);
	float along = pow(clamp(UV.x, 0.0, 1.0), 1.6);
	vec3 c = mix(col_b, col_a, v_k);
	c = mix(c, vec3(1.0), pow(UV.x, 8.0) * 0.5);            // a pale tip
	ALBEDO = c * across * along * v_a * intensity;
	ALPHA = 1.0;
}
