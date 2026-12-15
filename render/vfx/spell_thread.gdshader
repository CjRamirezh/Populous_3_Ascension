shader_type spatial;
// OURS (Ascension spell-shot look "sparkle"). The faint thread that links the
// glints of render/vfx/spell_sparkle.gdshader: one camera-facing ribbon through
// the same trail points, about a pixel wide, dim, fading with the glints.
// Vertex layout as spell_rope.gdshader (SpellShotVfx._rebuild):
//   VERTEX the trail point, NORMAL the tangent, UV.x the side (-1 / +1),
//   UV2.x the point's birth (s, rope clock).
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float now = 0.0;
uniform float life = 0.33;
uniform float width = 0.012;          // half width, wu
uniform float min_px = 0.75;          // never thinner than this half width on screen
uniform float intensity = 0.22;
uniform vec3 c_glow : source_color = vec3(1.0, 0.72, 0.22);

varying float v_age;
varying float v_side;
#ifdef SPARKLE_PLUS
// Settings.sparkle_plus "character", Lightning: the thread jumps sideways in a
// zigzag re-rolled 24 times a second (UV.y is the arc length along the shot).
uniform float crackle = 0.0;          // zigzag half amplitude, wu (0 = none)
#endif

void vertex() {
	vec3 c = VERTEX;
	vec3 t = normalize(NORMAL);
	vec3 view = normalize(CAMERA_POSITION_WORLD - c);
	vec3 side = cross(t, view);
	float sl = length(side);
	side = sl > 1e-4 ? side / sl : vec3(0.0, 1.0, 0.0);
	float depth = -(VIEW_MATRIX * vec4(c, 1.0)).z;
	float wupp = depth * 2.0 / (abs(PROJECTION_MATRIX[1][1]) * VIEWPORT_SIZE.y);
	VERTEX = c + side * UV.x * max(width, min_px * wupp);
#ifdef SPARKLE_PLUS
	float roll = fract(sin(floor(UV.y * 5.0) * 12.9898 + floor(now * 24.0) * 78.233) * 43758.5453);
	VERTEX += side * (roll - 0.5) * 2.0 * crackle;
#endif
	v_age = (now - UV2.x) / life;
	v_side = UV.x;
}

void fragment() {
	if (v_age < 0.0 || v_age > 1.0) {
		discard;
	}
	float k = exp(-pow(v_side / 0.55, 2.0)) * (1.0 - smoothstep(0.2, 1.0, v_age));
	ALBEDO = c_glow * k * intensity;
	ALPHA = 1.0;
}
