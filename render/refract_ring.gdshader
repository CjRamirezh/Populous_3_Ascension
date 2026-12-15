shader_type spatial;
// OURS (Ascension look, Settings.refract_ring). A shock ring that BENDS the
// screen behind it: the heat-haze ripple on the front of a blast, drawn on the
// same ground-seated disc as blast_ring.gdshader (the MESH is a fixed disc seated
// on the ground; this shader only decides which radius is rippling, with the
// ring's own ease, so the two ride together). The profile is a compression wave:
// the screen is pushed outwards behind the crest and pulled in ahead of it, the
// derivative of a gaussian, so there is no outline of its own - only a shimmer
// that travels. The offset follows the radial direction in VIEW space, so it is
// right from any camera bearing, and shrinks with depth.
//
// It reads the screen copy Godot takes after the OPAQUE pass (hint_screen_texture,
// one full-resolution copy paid whenever any such material is visible), so it
// bends the ground, huts and units and none of the transparent effects: its
// material has a low render_priority and draws FIRST among the transparents (the
// fire_haze convention), so the fire and dust of the same blast land on top of
// the bent ground rather than being painted over by an opaque-only copy.
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled;

uniform sampler2D screen_tex : hint_screen_texture, filter_linear;
uniform float prog : hint_range(0.0, 1.0) = 0.0;
uniform float radius = 3.0;
uniform float strength = 0.014;     // peak screen offset (uv) at the reference depth
uniform float ref_depth = 25.0;     // wu from the camera at which `strength` holds

varying vec2 lp;

void vertex() {
	lp = VERTEX.xz;
}

void fragment() {
	float len = length(lp);
	float r = len / radius;
	float rr = 1.0 - pow(1.0 - prog, 2.2);
	float w = mix(0.24, 0.12, prog);
	float x = (r - rr) / w;
	// compression wave: + behind the crest, - ahead of it
	float prof = -x * exp(-x * x) * 1.65;
	float fade = pow(1.0 - prog, 1.5) * step(r, 1.08);
	if (len < 1e-4 || fade * abs(prof) < 0.01) {
		discard;
	}
	vec3 vd = (VIEW_MATRIX * MODEL_MATRIX * vec4(lp.x, 0.0, lp.y, 0.0)).xyz;
	vec2 dir = normalize(vd.xy + vec2(1e-5));
	float depth = max(-VERTEX.z, 4.0);
	float k = clamp(ref_depth / depth, 0.35, 2.2);
	vec2 off = vec2(dir.x, -dir.y) * prof * fade * strength * k;
	vec3 c = textureLod(screen_tex, SCREEN_UV + off, 0.0).rgb;
	// a crest catches a little light
	c *= 1.0 + 0.10 * exp(-x * x) * fade;
	ALBEDO = c;
	ALPHA = clamp(abs(prof) * fade * 4.0, 0.0, 1.0);
}
