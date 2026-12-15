shader_type spatial;
// THE SPIRIT (OURS; render/vfx/SpiritVfx.gd, Settings.death_vfx "spirit"): a
// person's own VAT model drawn as a translucent, glowing copy of him rising
// from his body. The vertex stage is render/unit_vat.gdshader's (VAT fetch for
// two clip rows, blended; the engine's per-vertex curvature drop); the
// fragment is ours: additive, a fresnel rim in the tribe's colour over a faint
// core that keeps a trace of the albedo's detail, slow shimmer bands climbing
// the body, and the feet fading to nothing.
//
// Per instance (INSTANCE_CUSTOM): x = clip row A, y = clip row B, z = blend,
// w = tribe (integer part) + envelope 0..1 (fraction).
render_mode unshaded, blend_add, depth_draw_never, cull_back, world_vertex_coords;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform highp sampler2D vat_pos : filter_nearest, repeat_disable;
uniform sampler2D vat_nrm : filter_nearest, repeat_disable;

// The glow per tribe (blue, red, yellow, green), LINEAR. OURS, by eye.
const vec3 GLOW[4] = vec3[4](vec3(0.45, 0.72, 1.0), vec3(1.0, 0.42, 0.32),
	vec3(1.0, 0.86, 0.42), vec3(0.5, 1.0, 0.55));
uniform float core = 0.12;        // the body's own faint fill
uniform float rim = 1.25;         // the fresnel rim's gain
uniform float rim_power = 2.2;
uniform float gain = 1.0;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

varying vec3 v_nw;
varying vec3 v_wp;
varying float v_h;
varying flat int v_tribe;
varying float v_env;

float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

void vertex() {
	int col = int(UV2.x + 0.5);
	int ra = int(INSTANCE_CUSTOM.x + 0.5);
	int rb = int(INSTANCE_CUSTOM.y + 0.5);
	float t = INSTANCE_CUSTOM.z;
	vec3 p = mix(texelFetch(vat_pos, ivec2(col, ra), 0).xyz,
		texelFetch(vat_pos, ivec2(col, rb), 0).xyz, t);
	vec3 n = mix(texelFetch(vat_nrm, ivec2(col, ra), 0).xyz,
		texelFetch(vat_nrm, ivec2(col, rb), 0).xyz, t) * 2.0 - 1.0;
	v_h = p.y;
	VERTEX = (MODEL_MATRIX * vec4(p, 1.0)).xyz;
	NORMAL = normalize(mat3(MODEL_MATRIX) * n);
	v_nw = NORMAL;
	v_tribe = clamp(int(floor(INSTANCE_CUSTOM.w)), 0, 3);
	v_env = fract(INSTANCE_CUSTOM.w);
	if (curve_k > 0.0) {
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
		VERTEX -= (curve_drop(VERTEX) - curve_drop(MODEL_MATRIX[3].xyz)) * up_view;
	}
	v_wp = VERTEX;
}

void fragment() {
	vec3 nn = normalize(v_nw);
	vec3 vv = normalize(CAMERA_POSITION_WORLD - v_wp);
	float fres = pow(1.0 - clamp(abs(dot(nn, vv)), 0.0, 1.0), rim_power);
	vec3 tex = texture(albedo_tex, UV).rgb;
	float luma = dot(tex, vec3(0.2126, 0.7152, 0.0722));
	vec3 g = GLOW[v_tribe];
	// shimmer bands climbing the body
	float band = 0.78 + 0.22 * sin(v_h * 22.0 - TIME * 5.0);
	// the feet dissolve, the head brightest
	float feet = smoothstep(0.02, 0.35, v_h);
	float body = core * (0.55 + 1.6 * luma) + rim * fres;
	vec3 c = mix(g * g, vec3(1.0), 0.12 * fres) * body * band * feet;
	ALBEDO = c * v_env * gain;
}
