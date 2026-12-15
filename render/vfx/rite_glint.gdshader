shader_type spatial;
// OURS (Ascension look of the REINCARNATION RITE; render/vfx/RiteVfx.gd). The
// 32 chained heads of the PREPARE_RS_LAND ring as ONE MultiMesh of billboards.
// Each instance is placed HERE, from the same decoded polar the ground ring
// draws (sim/ReincarnationSite.gd sparkle_pos), so the CPU sets two heights per
// head once a think and one uniform a frame:
//   INSTANCE_CUSTOM = (ground height at the last think, at this think, index, -)
// The head is a point of light with a tall vertical streak (the original
// starburst's own signature) that twinkles on the rite clock.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled,
	world_vertex_coords;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

uniform float turn_f = 0.0;
uniform float frac = 1.0;         // 0..1 between the two heights
uniform float level = 0.0;
uniform float now = 0.0;
uniform float lift = 0.22;
uniform float size = 1.7;         // the quad's side, wu
uniform vec3 c_core : source_color = vec3(1.0, 0.98, 0.90);
uniform vec3 c_gold : source_color = vec3(1.0, 0.80, 0.42);

const float ADV = 0.27918;
const float SP = 0.19635;
const float GROW = 0.3125;
const float CAP = 4.0;

varying vec2 v_p;
varying float v_k;

float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

void vertex() {
	vec3 anchor = MODEL_MATRIX[3].xyz;
	vec3 off = VERTEX - anchor;
	float idx = INSTANCE_CUSTOM.z;
	float t = turn_f;
	float R = min((t + 1.0) * GROW, CAP) * smoothstep(0.0, 1.0, t);
	float a = t * ADV + idx * SP;
	vec3 c = anchor + vec3(sin(a) * R, mix(INSTANCE_CUSTOM.x, INSTANCE_CUSTOM.y, frac) + lift,
		-cos(a) * R);
	if (curve_k > 0.0) {
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
		c -= (curve_drop(c) - curve_drop(anchor)) * up_view;
	}
	float tw = 0.5 + 0.5 * sin(now * 11.0 + idx * 2.399);
	float tw2 = 0.5 + 0.5 * sin(now * 4.3 + idx * 0.917);
	v_k = 0.55 + 0.45 * tw * tw2 + 0.35 * clamp(1.0 - t / 3.0, 0.0, 1.0);
	vec3 right = INV_VIEW_MATRIX[0].xyz;
	vec3 up = INV_VIEW_MATRIX[1].xyz;
	// The quad's lower third sits at the head: the streak stands on the ground.
	VERTEX = c + right * off.x + up * (off.y + 0.30 * size);
	v_p = UV * 2.0 - 1.0;
}

void fragment() {
	vec2 p = vec2(v_p.x, v_p.y - 0.60);     // the head: 0.3 of the side below centre
	float r = length(p);
	float core = exp(-r * r * 90.0);
	float glow = exp(-r * r * 9.0);
	float sv = exp(-pow(p.x / 0.035, 2.0)) * exp(-pow((v_p.y - 0.05) / 0.55, 2.0));
	float sh = exp(-pow(p.y / 0.03, 2.0)) * exp(-pow(p.x / 0.32, 2.0));
	vec3 col = c_core * (core * 2.2 + sv * 0.85 + sh * 0.55) + c_gold * glow * 0.32;
	float edge = smoothstep(1.0, 0.8, max(abs(v_p.x), abs(v_p.y)));
	ALBEDO = col * level * v_k * edge;
	ALPHA = 1.0;
}
