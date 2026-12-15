shader_type spatial;
// OURS (the Ascension spell Shockwave). The dust that rolls out along the ground
// ahead of the wave, and the debris it kicks up. ONE MultiMesh of camera-facing
// quads; every position is computed here from `t` (seconds since the slam), so
// the whole cloud is one draw call and the sim's push radius is its own travel:
// the leading puffs reach `reach` wu (the push radius) at `run_s`, matching the
// ground ring (render/blast_ring.gdshader, the same ease).
//
// INSTANCE_CUSTOM: x = heading (radians, grid angle), y = radial jitter 0..1,
// z = size jitter 0..1, w = the ground height at that heading, local to the node.
// `mode` 0 = dust puffs (alpha-blended), 1 = debris chunks (ballistic, dark).
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled;

uniform float t = 0.0;
uniform float reach = 5.5;
uniform float run_s = 0.6;
uniform float mode = 0.0;
uniform float size = 1.0;
uniform float life_s = 1.8;
uniform vec3 col : source_color = vec3(0.50, 0.40, 0.28);
uniform vec3 col_lit : source_color = vec3(0.78, 0.66, 0.50);

varying float v_a;
varying float v_k;
varying vec2 v_uv;

float hash(float n) {
	return fract(sin(n * 127.1 + 311.7) * 43758.5453);
}

void vertex() {
	float head = INSTANCE_CUSTOM.x;
	float rj = INSTANCE_CUSTOM.y;
	float sj = INSTANCE_CUSTOM.z;
	float gh = INSTANCE_CUSTOM.w;
	vec3 dir = vec3(cos(head), 0.0, -sin(head));       // grid y runs along world -z
	vec3 pos;
	float s;
	float alpha;
	if (mode < 0.5) {
		float k = clamp(t / run_s, 0.0, 1.0);
		float e = 1.0 - pow(1.0 - k, 2.2);               // the ring's own ease
		// the leading puffs ride the wave front, the rest trail it and settle
		float r = reach * mix(0.35, 1.0, rj) * e;
		float settle = clamp((t - run_s) / (life_s - run_s), 0.0, 1.0);
		r += settle * 0.6 * rj;
		pos = dir * r + vec3(0.0, gh + 0.15 + 0.5 * sj * clamp(t / life_s, 0.0, 1.0) * 1.2 + 0.2 * sj, 0.0);
		float grow = 0.45 + 1.4 * clamp(t / life_s, 0.0, 1.0);
		s = size * (0.6 + 0.8 * sj) * grow * (0.35 + 0.65 * smoothstep(0.0, 0.12, t));
		alpha = smoothstep(0.0, 0.06, t) * pow(1.0 - clamp(t / life_s, 0.0, 1.0), 1.4) * mix(0.72, 0.4, rj);
		v_k = 0.0;
	} else {
		// debris: flung out and up from the strike, falls back under gravity
		float sp = reach * (0.3 + 0.6 * rj);
		float vy = 3.0 + 6.5 * sj;
		float g = 20.0;
		pos = dir * sp * (1.0 - exp(-2.2 * t));
		pos.y = gh + 0.2 + max(0.0, vy * t - 0.5 * g * t * t);
		s = size * (0.5 + 0.7 * hash(head * 7.0));
		alpha = 1.0 - smoothstep(life_s * 0.7, life_s, t);
		if (pos.y <= gh + 0.21 && t > 0.15) {
			alpha *= 1.0 - smoothstep(0.0, 0.6, t - 0.15 - 2.0 * vy / g);   // landed: fade
		}
		v_k = 1.0;
	}
	v_a = alpha;
	vec3 wp = (MODEL_MATRIX * vec4(pos, 1.0)).xyz;
	vec4 vp = VIEW_MATRIX * vec4(wp, 1.0);
	vp.xy += VERTEX.xy * s;
	POSITION = PROJECTION_MATRIX * vp;
	v_uv = UV;
}

void fragment() {
	vec2 p = v_uv * 2.0 - 1.0;
	float r = length(p);
	float soft = 1.0 - smoothstep(0.35, 1.0, r);
	if (v_k > 0.5) {
		soft = 1.0 - smoothstep(0.7, 0.85, r);          // chunks are hard-edged
		ALBEDO = col * 0.55;
	} else {
		// a lit top, a darker belly, so the cloud reads as a volume
		float lit = clamp(0.5 + 0.5 * p.y, 0.0, 1.0);
		ALBEDO = mix(col, col_lit, lit);
	}
	ALPHA = clamp(soft * v_a, 0.0, 1.0);
}
