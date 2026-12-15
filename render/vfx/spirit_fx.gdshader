shader_type spatial;
// THE SPIRIT'S LIGHT (OURS; render/vfx/SpiritVfx.gd, Settings.death_vfx): one
// quad MultiMesh, every quad animated here so the CPU writes one transform per
// quad per frame and builds nothing.
//
// Per instance: origin = the body's ground point; basis X length = the unit's
// height (sc), basis Y length = the shaft's top (the spirit's lift + 1.3 sc).
// INSTANCE_CUSTOM: x = kind (0 shaft, 1 ground pool, 2 mote), y = envelope
// 0..1, z = seed 0..1, w = tribe (integer part) + ascent progress * 0.5.
// The quad is x in -0.5..0.5, y in 0..1.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, world_vertex_coords;

const vec3 GLOW[4] = vec3[4](vec3(0.45, 0.72, 1.0), vec3(1.0, 0.42, 0.32),
	vec3(1.0, 0.86, 0.42), vec3(0.5, 1.0, 0.55));
uniform float shaft_gain = 0.32;
uniform float pool_gain = 0.7;
uniform float mote_gain = 0.9;

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

varying vec2 v_uv;
varying flat int v_kind;
varying flat int v_tribe;
varying float v_env;
varying float v_fade;   // per-mote life fade

float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

void vertex() {
	vec3 o = MODEL_MATRIX[3].xyz;
	float sc = length(MODEL_MATRIX[0].xyz);
	float top = length(MODEL_MATRIX[1].xyz);
	v_kind = int(INSTANCE_CUSTOM.x + 0.5);
	v_env = INSTANCE_CUSTOM.y;
	float seed = INSTANCE_CUSTOM.z;
	v_tribe = clamp(int(floor(INSTANCE_CUSTOM.w)), 0, 3);
	float asc = fract(INSTANCE_CUSTOM.w) * 2.0;
	v_uv = UV;
	v_fade = 1.0;
	// the quad's own corner (VERTEX is already world space under
	// world_vertex_coords): x -0.5..0.5, y 0..1, from the UVs
	vec2 q = vec2(UV.x - 0.5, 1.0 - UV.y);
	vec3 up = vec3(0.0, 1.0, 0.0);
	vec3 to_cam = CAMERA_POSITION_WORLD - o;
	vec3 w;
	if (v_kind == 0) {
		// the shaft: a cylindrical billboard standing on the body, a little
		// narrower at the top
		vec3 right = normalize(cross(up, to_cam));
		float wd = sc * mix(1.5, 0.9, q.y);
		w = o + right * q.x * wd + up * q.y * top;
	} else if (v_kind == 1) {
		// the pool: flat on the ground, a touch above it
		float r = sc * 1.6;
		w = o + vec3(q.x * 2.0 * r, 0.02, (q.y - 0.5) * 2.0 * r);
	} else {
		// a mote: spirals up round the shaft's axis to the spirit, looping
		float speed = 0.28 + 0.22 * fract(seed * 7.31);
		float life = fract(seed * 3.17 + TIME * speed);
		float ang = seed * 6.2831 + TIME * (1.2 + seed) + life * 3.0;
		float rad = sc * (0.18 + 0.32 * fract(seed * 5.71)) * (1.0 - 0.45 * life);
		float h = life * top;
		vec3 c = o + vec3(cos(ang) * rad, h, sin(ang) * rad);
		float sz = sc * (0.08 + 0.08 * fract(seed * 11.3));
		vec3 br = INV_VIEW_MATRIX[0].xyz;
		vec3 bu = INV_VIEW_MATRIX[1].xyz;
		w = c + br * q.x * sz + bu * (q.y - 0.5) * sz;
		v_fade = smoothstep(0.0, 0.12, life) * (1.0 - smoothstep(0.75, 1.0, life));
	}
	VERTEX = w;
	if (curve_k > 0.0) {
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
		VERTEX -= (curve_drop(VERTEX) - curve_drop(o)) * up_view;
	}
}

void fragment() {
	vec3 g = GLOW[v_tribe];
	vec3 c;
	if (v_kind == 0) {
		float x = abs(v_uv.x - 0.5) * 2.0;
		float y = 1.0 - v_uv.y;                          // 0 at the foot, 1 at the top
		float across = pow(1.0 - clamp(x, 0.0, 1.0), 2.2);
		float along = smoothstep(0.0, 0.06, y) * (1.0 - smoothstep(0.45, 1.0, y));
		float streak = 0.8 + 0.2 * sin(y * 30.0 - TIME * 3.0 + x * 4.0);
		c = mix(g, vec3(1.0), 0.2 * across) * across * along * streak * shaft_gain;
	} else if (v_kind == 1) {
		float r = length(v_uv - vec2(0.5)) * 2.0;
		float d = pow(max(0.0, 1.0 - r), 2.0);
		c = g * d * pool_gain;
	} else {
		float r = length(v_uv - vec2(0.5)) * 2.0;
		float d = pow(max(0.0, 1.0 - r), 1.6);
		c = mix(g, vec3(1.0), 0.6 * d) * d * v_fade * mote_gain;
	}
	ALBEDO = c * v_env;
}
