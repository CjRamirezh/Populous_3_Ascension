shader_type spatial;
// OURS (the Ascension spell Sacrifice, render/SacrificeVfx.gd). The mana
// streams: one MultiMesh, every instance a soft RIBBON that runs the whole way
// from one gathered person into the shaman, its shape and its motion computed
// here from a handful of uniforms, so a cast costs ONE draw call and no
// per-frame node work.
//
// FLUID, like the outro: a stream is not a bullet but a continuous river of
// light. Each ribbon grows out of its person (reveal), undulates in smooth
// sinuous curves that keep spiralling in, and carries bright pulses that TRAVEL
// along it toward her (a crest scrolling along the ribbon's own length), so the
// eye sees flow, not a fixed shape. Near her the spirals tighten and the
// ribbons of every person blend into one bright knot; only that knot goes
// white, everywhere else the mana is saturated, translucent blue and violet.
//
// MESH: vertices at x = 0..1 along the ribbon (0 = at the person, 1 = at her),
// y = -0.5 / +0.5 across it.
// INSTANCE_CUSTOM: r = which person (index into src[]), g = the ribbon's phase
// (0..1), or -1 for that person's SOURCE GLOW, b = a size/curl jitter, a = a
// swirl phase. src[i].xyz is his point and src[i].w the time (s) his stream
// starts.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform vec4 src[24];
uniform vec3 tgt = vec3(0.0);
uniform float age = 0.0;
uniform float flow_s = 2.0;
uniform float grow_s = 0.7;         // a ribbon takes this long to reach her
uniform float intensity = 1.0;
uniform float pulse_speed = 2.2;    // crest travel, ribbon-lengths per second
uniform float pulse_freq = 2.6;     // crests along one ribbon
uniform float turns = 1.8;          // spiral turns from him to her
uniform float swirl_r = 0.6;        // spiral radius at his end, wu
uniform float width = 0.22;         // ribbon width at its fattest, wu
uniform vec3 col_far : source_color = vec3(0.12, 0.25, 1.0);
uniform vec3 col_near : source_color = vec3(0.35, 0.45, 1.0);
uniform vec3 col_violet : source_color = vec3(0.55, 0.25, 1.0);

varying float v_a;
varying float v_s;
varying float v_side;
varying float v_e;
varying float v_glow;
varying float v_ph;

vec3 path(vec4 s, float u, float ph, float jit) {
	float e = u * u * (1.45 - 0.45 * u);            // gathers speed toward her
	vec3 p = mix(s.xyz + vec3(0.0, 0.45, 0.0), tgt, e);
	vec3 d = tgt - s.xyz;
	vec3 side = normalize(vec3(-d.z, 0.0, d.x) + vec3(1e-4));
	// a helix about the straight line that keeps turning, wobbled by slow
	// travelling waves so the curve breathes, tightening as it nears her
	float a = ph * 6.2832 + e * turns * 6.2832 * (0.8 + 0.4 * jit) - age * 1.5
		+ 0.9 * sin(e * 5.0 - age * 1.9 + ph * 3.0);
	float r = swirl_r * (0.6 + 0.8 * jit) * pow(1.0 - e, 0.85)
		* (1.0 + 0.25 * sin(e * 9.0 + age * 2.3 + ph * 5.0));
	p += (side * cos(a) + vec3(0.0, 1.0, 0.0) * sin(a) * 0.8) * r;
	p.y += sin(e * 3.14159) * (0.5 + 0.5 * jit);   // and an arc up
	return p;
}

void vertex() {
	int i = int(INSTANCE_CUSTOM.r + 0.5);
	vec4 s = src[i];
	float ft = age - s.w;
	float env = smoothstep(0.0, 0.2, ft) * (1.0 - smoothstep(flow_s - 0.05, flow_s + 0.35, ft));
	float jit = INSTANCE_CUSTOM.b;
	float ph = INSTANCE_CUSTOM.a;
	v_ph = ph;
	v_glow = 0.0;
	if (INSTANCE_CUSTOM.g < 0.0) {
		// the source glow: a soft violet pulse where he stands
		v_glow = 1.0;
		v_a = env * (0.7 + 0.3 * sin(age * 6.0 + ph * 6.2832));
		v_s = VERTEX.x;
		v_side = VERTEX.y;
		v_e = 0.0;
		vec4 vp = VIEW_MATRIX * vec4(s.xyz + vec3(0.0, 0.5, 0.0), 1.0);
		vp.xy += vec2(VERTEX.x - 0.5, VERTEX.y) * 0.9;
		POSITION = PROJECTION_MATRIX * vp;
	} else {
		// the ribbon grows from him to her over grow_s, then stays: a river
		float reach = clamp(ft / grow_s, 0.0, 1.0);
		float u = VERTEX.x * reach;
		float un = clamp(VERTEX.x + 0.03, 0.0, 1.0) * reach;
		vec3 a = path(s, u, ph, jit);
		vec3 b = path(s, un, ph, jit);
		vec4 va = VIEW_MATRIX * vec4(a, 1.0);
		vec4 vb = VIEW_MATRIX * vec4(b, 1.0);
		vec2 dir = vb.xy - va.xy;
		float len = length(dir);
		dir = len > 1e-5 ? dir / len : vec2(1.0, 0.0);
		vec2 perp = vec2(-dir.y, dir.x);
		// pointed at its birth, fullest mid-way, narrowing as it closes on her
		float w = width * (0.6 + 0.8 * jit) * smoothstep(0.0, 0.15, VERTEX.x)
			* (1.0 - 0.55 * VERTEX.x);
		vec4 vp = va;
		vp.xy += perp * VERTEX.y * 2.0 * w;
		POSITION = PROJECTION_MATRIX * vp;
		v_s = VERTEX.x;
		v_side = VERTEX.y;
		v_e = u;
		v_a = env * smoothstep(0.0, 0.05, reach);
	}
}

void fragment() {
	vec3 base = mix(col_far, col_near, smoothstep(0.0, 1.0, v_e));
	base = mix(base, col_violet, 0.55 * (0.5 + 0.5 * sin(v_ph * 6.2832 + v_s * 5.0 - age * 1.2)) * (1.0 - 0.7 * v_e));
	float k;
	if (v_glow > 0.5) {
		vec2 p = vec2(v_s - 0.5, v_side) * 2.0;
		k = exp(-dot(p, p) * 4.0) * 0.28;
		base = mix(col_far, col_violet, 0.5);
	} else {
		float across = exp(-pow(v_side * 2.0, 2.0) * 2.4);              // soft cross-section
		// pulses travelling along the ribbon toward her: crests scroll with age
		float crest = 0.5 + 0.5 * sin((v_s * pulse_freq - age * pulse_speed) * 6.2832 + v_ph * 6.2832);
		float pulse = 0.35 + 0.65 * pow(crest, 2.0);
		k = across * pulse;
		// the knot where every ribbon meets her: white only there
		float core = smoothstep(0.9, 1.0, v_e) * exp(-pow(v_side * 2.0, 2.0) * 6.0);
		base = mix(base, vec3(1.0), core * 0.3);
		k *= 0.5 + 0.7 * smoothstep(0.3, 1.0, v_e);
	}
	ALBEDO = base * k * v_a * intensity;
	ALPHA = 1.0;
}
