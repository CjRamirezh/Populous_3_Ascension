// THE ASCENSION SWARM (OURS; render/SwarmVfx3D.gd). One MultiMesh instance per
// decoded mark, exactly the points render/swarm_marks.gdshader draws, but each
// instance's mesh is SIX quads told apart by UV2.x:
//   0..3  insects: the first sits on the mark, three more buzz round it, each a
//         tiny winged body whose wings flicker every frame;
//   (4 and 5 live in a second MultiMesh drawn first: SwarmVfx3D._under)
//   4     haze: a big faint dark puff, so 360 of them sum to a haze that follows
//         the cloud's own density;
//   5     shadow: a soft dark spot on the ground under the mark.
// Positions glide between turns: the CPU writes each mark's per-turn motion
// into the instance basis' x column (the basis is otherwise unused here) and
// `blend` slides across the turn. Render only: nothing feeds back to the sim.
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, fog_disabled, shadows_disabled, depth_draw_never;

uniform float blend = 1.0;           // 0..1 across the current turn
uniform float turn_s = 0.0833;
uniform float size_wu = 0.05;        // wing span, world units
uniform float min_px = 2.2;          // never smaller than this on screen (720p px)
uniform float buzz_wu = 0.16;        // how far the extra insects orbit
uniform float streak = 0.0;          // motion streaks on/off (0..1)
uniform float haze = 0.0;            // haze on/off (0..1)
uniform float shadow = 0.0;          // ground shadow on/off (0..1)
uniform float fly_wu = 0.78;         // the swarm flies 0xc8 altitude (0.78 wu) over the ground
uniform float depth_pull_wu = 1.5;   // OURS (the Ascension cloud); the faithful marks use the painter key

varying vec3 v_col;
varying float v_kind;
varying float v_flap;
varying float v_thin;                // body share of the stretched quad

float h1(float n) {
	return fract(sin(n * 12.9898) * 43758.5453);
}

void vertex() {
	vec3 c = INSTANCE_CUSTOM.rgb;
	v_col = mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
	int sub = int(UV2.x + 0.5);
	vec2 cr = VERTEX.xy - 0.5;                       // -0.5..0.5
	vec3 vel = MODEL_MATRIX[0].xyz;                  // world units per turn
	vec3 base = MODEL_MATRIX[3].xyz - vel * (1.0 - blend);
	float seed = float(INSTANCE_ID) * 7.0 + float(sub);
	float ph = h1(seed) * 6.2831853;
	v_kind = sub < 4 ? 0.0 : (sub == 4 ? 1.0 : 2.0);
	v_flap = 0.0;
	v_thin = 1.0;
	vec4 off_screen = vec4(2.0, 2.0, 2.0, 1.0);
	// Haze from one mark in 12 and shadow from one in 6: a puff on every mark
	// sums to near-opaque wherever the cloud overlaps itself on screen.
	bool thin_out = sub == 4 && (INSTANCE_ID % 12) != 0 || sub == 5 && (INSTANCE_ID % 6) != 0;
	if (sub == 4 && haze <= 0.0 || sub == 5 && shadow <= 0.0 || thin_out) {
		POSITION = off_screen;
	} else {
		vec3 p = base;
		vec3 wvel = vel / turn_s;                    // world units per second
		if (sub > 0 && sub < 4) {
			float f1 = 2.5 + 3.5 * h1(seed + 1.0);
			float f2 = 3.0 + 4.0 * h1(seed + 2.0);
			float f3 = 2.0 + 3.0 * h1(seed + 3.0);
			float rr = buzz_wu * (0.45 + 0.55 * h1(seed + 4.0));
			vec3 o = vec3(sin(TIME * f1 + ph), 0.6 * sin(TIME * f2 + ph * 1.7), cos(TIME * f3 + ph * 0.6));
			p += o * rr;
			wvel += vec3(cos(TIME * f1 + ph) * f1, 0.6 * cos(TIME * f2 + ph * 1.7) * f2,
					-sin(TIME * f3 + ph * 0.6) * f3) * rr;
		}
		float pull = depth_pull_wu;
		vec4 vp;
		if (sub == 5) {
			// Flat on the ground under the mark.
			p.y -= fly_wu;
			p += vec3(cr.x, 0.0, cr.y) * 0.7;
			vp = VIEW_MATRIX * vec4(p, 1.0);
			pull = 0.4;
		} else {
			vp = VIEW_MATRIX * vec4(p, 1.0);
			float depth = max(-vp.z, 0.05);
			float px_per_wu = abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y * 0.5 / depth;
			float k = VIEWPORT_SIZE.y / 720.0;
			// The decoded marks sit up-left of their point (anchor (5, 10) of the
			// 640x480 frame, a 2 px block): keep the cloud where the original's is.
			float k480 = VIEWPORT_SIZE.y / 480.0;
			vp.xy += vec2(-4.0, 9.0) * k480 / px_per_wu;
			if (sub == 4) {
				vp.xy += cr * 1.5;
			} else {
				float s = max(size_wu, min_px * k / px_per_wu);
				// Motion streak: stretch along the screen-space velocity over a
				// short shutter, keeping the body's area (alpha scales down).
				vec2 vv = (mat3(VIEW_MATRIX) * wvel).xy;
				float L = streak * min(length(vv) * 0.006, 0.06);
				vec2 ax = length(vv) > 1e-4 ? normalize(vv) : vec2(1.0, 0.0);
				vec2 ay = vec2(-ax.y, ax.x);
				vp.xy += ax * cr.x * (s + L) + ay * cr.y * s;
				v_thin = s / (s + L);
				v_flap = 0.5 + 0.5 * sin(TIME * 70.0 + ph * 9.0);
			}
		}
		vec4 o = PROJECTION_MATRIX * vp;
		float vlen = length(vp.xyz);
		vec4 near_v = vec4(vp.xyz * max(vlen - pull, 0.05) / max(vlen, 1e-4), 1.0);
		vec4 d = PROJECTION_MATRIX * near_v;
		POSITION = o.w <= 0.0 ? off_screen : vec4(o.xy, d.z / d.w * o.w, o.w);
	}
}

void fragment() {
	vec2 q = UV * 2.0 - 1.0;
	float r = length(q);
	if (v_kind > 1.5) {
		ALBEDO = vec3(0.02, 0.02, 0.015);
		ALPHA = shadow * 0.12 * pow(max(1.0 - r, 0.0), 2.0);
	} else if (v_kind > 0.5) {
		ALBEDO = vec3(0.035, 0.03, 0.025);
		ALPHA = haze * 0.045 * pow(max(1.0 - r, 0.0), 2.5);
	} else {
		// x along the flight, y across: a body down the middle, a wing each side.
		float body = 1.0 - smoothstep(0.75, 1.0, length(q / vec2(0.95, 0.38)));
		float span = mix(0.25, 1.0, v_flap);             // the wing's spread this frame
		vec2 wq = vec2(q.x + 0.15, abs(q.y) - 0.5 * span);
		float wing = 1.0 - smoothstep(0.7, 1.0, length(wq / vec2(0.55, 0.5 * span + 0.05)));
		vec3 wing_c = mix(v_col, vec3(0.30, 0.32, 0.35), 0.35);
		float a_w = wing * 0.32 * (1.0 - body);
		ALBEDO = mix(wing_c, v_col, body);
		ALPHA = clamp(body + a_w, 0.0, 1.0) * mix(1.0, v_thin, 0.5);
	}
}
