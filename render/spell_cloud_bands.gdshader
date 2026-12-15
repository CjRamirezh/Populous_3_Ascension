// THE SPELL CLOUD's BAND LAYERS (OURS, Ascension; render/SpellCloud.gd).
// A few flat discs (ONE MultiMesh, ONE draw call), each a layer of cloud at its
// own height, radius and speed. The fragment builds the cloud as STRETCHED NOISE
// IN SPIRAL COORDINATES: u = turns round the centre + twist * ln r, so a line of
// constant u is one logarithmic spiral. The noise is sampled at (u * many,
// ln r * few) -- long along the spiral, thin across it -- so it reads as wispy
// streaming bands, not blobs; a second, finer tap adds fine streaks, a third
// tap toward the sun gives self-shadowing (dense cloud shades what lies
// beyond it from the light), and the layer index sets the top light / dark
// underside. Differential rotation (fast near the centre, slow at the rim) is a
// two-phase flow map of the noise coordinates, so the clouds shear without
// ever winding up. `arms` = 0 turns the spiral mask off (the Tornado's disc).
//
// Per-instance: transform origin = layer centre (height), basis scale = the
// layer's radius scale; INSTANCE_CUSTOM = (layer 0..1 bottom to top, speed
// multiplier, seed, opacity multiplier).
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform float age = 0.0;
uniform float shown = 1.0;
uniform float fade = 1.0;
uniform float extent = 10.0;      // half size of the unit grid at scale 1, wu
uniform float r_eye = 0.0;        // clear eye, wu (0 = none)
uniform float r_wall = 3.0;       // dense ring (the eyewall), wu (0 = none)
uniform float twist = 2.1;        // spiral pitch (radians per ln r)
uniform float arms = 3.0;         // 0 = no arm mask
uniform float spin = 1.0;         // drawn angular speed scale
uniform float rise = 0.0;         // lift of the whole (unused by default)
uniform float darkness = 0.5;
uniform float core_dark = 0.0;    // 0..1 darker toward the middle (the Tornado's deck)
uniform float edge_lit = 0.0;     // 0..1 lit toward the rim
uniform float centre_fill = 0.0;  // 0..1 dense, solid middle (a disc rather than a ring)
uniform vec4 col_lit : source_color = vec4(0.82, 0.84, 0.88, 1.0);
uniform vec4 col_dark : source_color = vec4(0.12, 0.12, 0.15, 1.0);
uniform float flash = 0.0;
uniform float lit_hi = 0.9;       // top layer's base light (the bottom one is 0.3)
uniform float crisp = 1.0;        // 1 = full streak contrast .. 0 = soft even cloud
uniform vec3 sun_dir = vec3(-0.3, 0.75, 0.6);   // world xz drives the self-shadow offset

varying vec2 v_l;
varying vec4 v_info;
varying float v_R;

const float FLOW_P = 7.0;         // seconds a noise sample is advected before it fades
const float TAU_ = 6.2831853;

void vertex() {
	vec4 cu = INSTANCE_CUSTOM;
	float sx = length(MODEL_MATRIX[0].xyz);
	vec3 c = MODEL_MATRIX[3].xyz;
	vec2 l = VERTEX.xz * extent * sx;
	vec3 w = c + vec3(l.x, rise, l.y);
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(dropped(w), 1.0);
	v_l = l;
	v_R = extent * sx;
	v_info = cu;
}

void fragment() {
	vec2 g = vec2(v_l.x, -v_l.y);
	float r = max(length(g), 0.05);
	float R = v_R;
	float rn = r / R;
	if (rn >= 1.0 || shown <= 0.001) discard;
	float th = atan(g.y, g.x);
	float layer = v_info.x;
	float spd = v_info.y * spin;
	float seed = v_info.z;
	float lr = log(r);
	// Radial envelope: a soft rim, a clear eye, a dense eyewall ring.
	float edge = 1.0 - smoothstep(0.5, 1.0, rn);
	float eye = r_eye > 0.0 ? smoothstep(r_eye * 0.75, r_eye * 1.5, r) : 1.0;
	float wall = r_wall > 0.0 ? exp(-pow((r - r_wall) / (0.14 * R + 0.4), 2.0)) : 0.0;
	// Sun direction in the (u, ln r) frame: tangent and radial components.
	vec2 S = normalize(vec2(sun_dir.x, -sun_dir.z)) ;
	vec2 et = vec2(-sin(th), cos(th));
	vec2 er = vec2(cos(th), sin(th));
	const float NA = 5.0;     // streaks round the centre (coarse)
	const float NB = 15.0;     // (fine)
	const float LA = 0.5;     // ln r scale of the coarse tap
	const float LB = 1.2;
	float eps = 0.9 / max(r, 1.0);
	vec2 doff = vec2(dot(S, et) * NA / TAU_, dot(S, er) * LA) * eps * 0.45;
	float dens = 0.0;
	float lit = 0.0;
	for (int k = 0; k < 2; k++) {
		float ph01 = fract(age * 0.15 * v_info.y + 0.5 * float(k) + seed * 0.37);
		float tk = ph01 * FLOW_P;
		float wk = 1.0 - abs(2.0 * ph01 - 1.0);
		float om = spin * 2.0 * v_info.y / (0.9 + 0.55 * r);
		float u = (th - om * tk) / TAU_ + twist * lr / TAU_;
		vec2 off = vec2(float(k) * 0.31 + seed * 1.7, float(k) * 0.47 + seed * 0.9);
		vec2 uvA = vec2(u * NA, lr * LA) + off;
		float s1 = texture(noise_tex, uvA).r;
		float s2 = texture(noise_tex, vec2(u * NB, lr * LB) + off * 2.3).g;
		float s1s = texture(noise_tex, uvA + doff).r;
		float st = smoothstep(0.30, 0.80, s1 * 0.78 + s2 * 0.42 - 0.12);
		dens += wk * st;
		lit += wk * clamp(0.5 + (s1 - s1s) * 3.2 + (s2 - 0.5) * 0.35, 0.0, 1.0);
	}
	dens = mix(0.62, dens, crisp);
	lit = mix(0.5, lit, crisp);
	// The big spiral arms: a smooth mask, broken up by the same streak field.
	float band = 1.0;
	if (arms > 0.0) {
		float ph = arms * (th - spin * 1.1 * 0.3 * age * v_info.y + twist * lr) + (dens - 0.5) * 2.2;
		band = 0.04 + 0.96 * smoothstep(0.3, 0.95, 0.5 + 0.5 * sin(ph));
	}
	float body = band * (0.5 + 0.5 * dens);
	float d = clamp(body * 1.25 + wall * (0.35 + 0.5 * dens) + centre_fill * (1.0 - rn) * 0.9, 0.0, 1.0);
	d *= eye * edge;
	d *= v_info.w;
	// Light: layer height sets the top light; a dense core shades itself; the
	// lowest layers are the dark undersides.
	float base_lit = mix(0.3, lit_hi, layer) + edge_lit * smoothstep(0.35, 1.0, rn) * 0.45
		- core_dark * (1.0 - smoothstep(0.0, 0.8, rn)) * 0.7;
	float lv = clamp(base_lit + (lit - 0.5) * 1.5 + (dens - 0.5) * 0.3, 0.0, 1.0);
	lv = pow(lv, 0.7 + darkness * 1.1);
	vec3 c = mix(col_dark.rgb, col_lit.rgb, lv);
	// Thin edges scatter light: a faint silver where the cloud is feathered.
	c += col_lit.rgb * 0.18 * (1.0 - d) * d * (1.0 - darkness) * 2.0;
	c += vec3(0.5, 0.62, 1.0) * flash * (0.08 + 0.25 * wall + 0.12 * (1.0 - rn));
	ALBEDO = c;
	ALPHA = clamp(d * fade * shown, 0.0, 1.0) * cloud_readable(SCREEN_UV, VIEWPORT_SIZE, -VERTEX.z);
}
