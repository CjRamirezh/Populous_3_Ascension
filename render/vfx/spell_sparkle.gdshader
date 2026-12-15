shader_type spatial;
// OURS (Ascension spell-shot look "sparkle"; the reincarnation rite's stone
// shots under rite_vfx=ascension). The original draws the travelling bolt as a
// chain of gold spark sprites, one per trail point (docs/engine/spell-shot.md).
// This is that chain, finer: one camera-facing glint per decoded trail point,
// a small hot core with a four-point star and a soft additive halo, twinkling,
// each a little different, shrinking and dimming over the decoded spark life.
//
// One MultiMesh per shot (render/vfx/SpellShotVfx.gd _rebuild_glints):
//   instance origin   the trail point (world space)
//   INSTANCE_CUSTOM   x = birth (s, rope clock), y = seed 0..1, z = size factor,
//                     w = 1 for the HEAD (the last instance): held newborn
// A glint not yet born, or past its life, collapses to nothing in the vertex
// stage, so the chain grows at the head point by point with no CPU per frame.
//
// SPARKLE_PLUS (a define SpellShotVfx prepends for Settings.sparkle_plus; the
// plain shader, and so the rite's chain, compiles none of it):
//   hdr      the hot core is written above 1.0, so the environment's glow
//            (threshold 1.25, glow_bloom 0) picks up the cores and nothing else
//   shade    a soft dark underlay beneath each glint (premultiplied alpha), so a
//            pale glint still reads over pale sand, where adding light cannot
//   soft     a glint fades where the scene comes within its own radius of its
//            front, so one that meets the ground or a wall melts into it
//   shed     INSTANCE_CUSTOM.w = 2: a SHED glint. It is born at its trail point
//            like the chain's, lives shed_life times as long, and moves in the
//            vertex stage: thrown shed_spread from the point, carried by
//            shed_drift (wu/s, world), circling by shed_buzz (wu). That motion
//            is the spell's character: embers rise, insects buzz, drips fall.
//   crackle  the twinkle becomes a hard irregular flicker (Lightning)
#ifdef SPARKLE_PLUS
// Premultiplied alpha: ALBEDO is still added, and ALPHA (the `shade` underlay)
// darkens what is behind first. With shade 0 this is exactly blend_add.
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled;
#else
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;
#endif

uniform float now = 0.0;
uniform float life = 0.33;            // seconds a spark lasts (the decoded life)
uniform float size = 0.13;            // glint half extent, wu (halo edge)
uniform float min_px = 2.5;           // never smaller than this half extent on screen
uniform float intensity = 1.0;
uniform vec3 c_core : source_color = vec3(1.0, 0.96, 0.80);
uniform vec3 c_glow : source_color = vec3(1.0, 0.72, 0.22);
uniform vec3 c_old : source_color = vec3(0.90, 0.42, 0.08);

varying float v_age;
varying float v_seed;
#ifdef SPARKLE_PLUS
uniform float hdr = 1.0;
uniform float soft = 0.0;
uniform float shade = 0.0;
uniform float crackle = 0.0;
uniform float shed_life = 2.0;
uniform float shed_spread = 0.25;
uniform float shed_buzz = 0.0;
uniform vec3 shed_drift = vec3(0.0, 0.5, 0.0);
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;
varying float v_front;
varying float v_half;
#endif

void vertex() {
	float age = INSTANCE_CUSTOM.w > 0.5 ? 0.03 : (now - INSTANCE_CUSTOM.x) / life;
	float a = clamp(age, 0.0, 1.0);
	float alive = step(0.0, age) * step(age, 1.0);
	// Born a little large and bright, settling at once; shrinking as it ages.
	float pop = 1.0 + 0.6 * exp(-a * 16.0);
	float shrink = mix(1.0, 0.6, a * a);
	vec4 wc = MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0);
#ifdef SPARKLE_PLUS
	if (INSTANCE_CUSTOM.w > 1.5) {
		age = (now - INSTANCE_CUSTOM.x) / (life * shed_life);
		a = clamp(age, 0.0, 1.0);
		alive = step(0.0, age) * step(age, 1.0);
		pop = 1.0;
		shrink = mix(1.0, 0.45, a);
		float s = INSTANCE_CUSTOM.y;
		vec3 rnd = normalize(vec3(sin(s * 291.7), sin(s * 157.3 + 1.3), sin(s * 433.1 + 2.1)) + 1e-3);
		wc.xyz += rnd * shed_spread * sqrt(a) + shed_drift * (a * life * shed_life)
				+ shed_buzz * smoothstep(0.0, 0.15, a) * vec3(sin(now * (17.0 + 11.0 * s) + s * 40.0),
					0.6 * sin(now * (23.0 + 7.0 * s) + s * 71.0),
					cos(now * (19.0 + 13.0 * s) + s * 13.0));
	}
#endif
	vec4 vc = VIEW_MATRIX * wc;
	// World units per screen pixel at this depth (scale only, so the
	// projection's Y sign and the camera's frustum offset do not matter).
	float wupp = -vc.z * 2.0 / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
	float half_ext = max(size * INSTANCE_CUSTOM.z * pop * shrink, min_px * wupp) * alive;
	// Tested at the depth of the glint's FRONT, as if it were a small ball, so
	// a glint lying on a slope is not cut in half by the ground behind it.
	vec4 front = PROJECTION_MATRIX * vec4(vc.xy, vc.z + min(half_ext, -vc.z * 0.5), 1.0);
	vc.xy += VERTEX.xy * 2.0 * half_ext;
	POSITION = PROJECTION_MATRIX * vc;
	POSITION.z = front.z / front.w * POSITION.w;
#ifdef SPARKLE_PLUS
	v_half = max(half_ext, 1e-4);
	v_front = -vc.z - min(half_ext, -vc.z * 0.5);
#endif
	v_age = age;
	v_seed = INSTANCE_CUSTOM.y;
}

void fragment() {
	if (v_age < 0.0 || v_age > 1.0) {
		discard;
	}
	vec2 p = UV * 2.0 - 1.0;
	float a = v_age;
	// Each glint's star sits at its own small angle and turns slowly.
	float ang = (v_seed - 0.5) * 0.9 + now * (v_seed - 0.5) * 2.0;
	float cs = cos(ang);
	float sn = sin(ang);
	vec2 q = vec2(p.x * cs - p.y * sn, p.x * sn + p.y * cs);
	float d = length(p);
	float edge = smoothstep(1.0, 0.65, d);
	float core = exp(-pow(d / 0.19, 2.0));
	float star = exp(-abs(q.x) / 0.26) * exp(-pow(q.y / 0.045, 2.0))
			+ exp(-abs(q.y) / 0.26) * exp(-pow(q.x / 0.045, 2.0));
	float halo = exp(-d * 3.2) * 0.42;
	float twinkle = 0.72 + 0.28 * sin(now * (11.0 + 9.0 * v_seed) + v_seed * 41.0);
	// Full for the first third of its life, then a gentle fade down the tail.
	float fade = 1.0 - smoothstep(0.3, 1.0, a);
	float hot = exp(-a * 5.0);
	vec3 glow = mix(c_glow, c_old, smoothstep(0.15, 0.9, a));
#ifdef SPARKLE_PLUS
	// Lightning: a hard, irregular flicker, re-rolled 24 times a second.
	float roll = fract(sin(floor(now * 24.0) * 12.9898 + v_seed * 78.233) * 43758.5453);
	twinkle = mix(twinkle, 0.25 + 1.35 * step(0.45, roll), crackle);
	core *= hdr;
	if (soft > 0.5) {
		float zd = texture(depth_tex, SCREEN_UV).r;
		vec4 up = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, zd, 1.0);
		edge *= clamp((-up.z / up.w - v_front) / v_half, 0.0, 1.0);
	}
#endif
	vec3 col = mix(glow, c_core, 0.55 + 0.45 * hot) * core * (0.85 + 0.5 * hot)
			+ mix(glow, c_core, 0.35) * star * 0.5 * twinkle
			+ glow * halo;
	ALBEDO = col * edge * fade * twinkle * intensity;
#ifdef SPARKLE_PLUS
	ALPHA = shade * exp(-d * d * 3.0) * edge * fade;
#else
	ALPHA = 1.0;
#endif
}
