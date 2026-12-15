// OURS (Ascension burning buildings and people; render/vfx/BuildingFireVfx.gd,
// render/vfx/PersonFireVfx.gd). One FLAME TONGUE per MultiMesh instance: an
// upright quad that turns about the vertical to face the camera (leaning back
// a little so a camera looking down does not see it edge-on), whose flame is
// drawn here from noise, so no two tongues and no two frames are alike.
//   * SHAPE: a body with a rounded base tapering to a point, swayed by rising
//     turbulence and eaten from above, so the top splits into licks that break
//     off and the outline never holds still;
//   * COLOUR: white-yellow core, orange body, dark red smoky tips, so the
//     fire keeps the original's palette but reads as a volume;
//   * BLEND: premultiplied. The hot core adds light (HDR, so the scene's bloom
//     catches it), the dark tips partly cover what is behind them.
// Per instance (INSTANCE_CUSTOM): x = seed, y = the tongue's height on the
// building as a fraction of its height (it lights when `climb` passes it), z =
// spare, w = the tongue's own strength 0..1. The instance basis carries the
// tongue's width (length of x) and height (length of y) in world units, and y's
// DIRECTION is the tongue's axis; its origin is the base.
shader_type spatial;
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled,
	shadows_disabled;

uniform float time_s = 0.0;
uniform float intensity = 1.0;            // the whole fire's size, 0..1
uniform float climb = 2.0;                // tongues whose height fraction is below this burn
uniform float hdr = 2.4;                  // the core's emission (bloom)
uniform float lean = 0.55;                // how far a tongue leans back toward facing a high camera
uniform float calm = 0.0;                 // 1 = the calmer "blaze" palette: warm orange, a tiny hot core
uniform vec2 wind = vec2(0.18, -0.10);    // world-xz drift of the tips

varying vec4 v_c;
varying float v_s;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) {
	float s = vnoise(p) * 0.5;
	s += vnoise(p * 2.03 + vec2(17.1, 9.3)) * 0.3;
	s += vnoise(p * 4.07 + vec2(3.7, 41.9)) * 0.2;
	return s;
}

void vertex() {
	vec4 c = INSTANCE_CUSTOM;
	vec3 o = MODEL_MATRIX[3].xyz;
	float sx = length(MODEL_MATRIX[0].xyz);
	float sy = length(MODEL_MATRIX[1].xyz);
	// The climb gate and the tongue's own breathing.
	float g = smoothstep(c.y - 0.02, c.y + 0.14, climb) * intensity * c.w;
	float fl = 0.82 + 0.20 * sin(time_s * (5.0 + fract(c.x * 0.37) * 3.0) + c.x * 7.0)
			+ 0.12 * sin(time_s * 11.3 + c.x * 3.1);
	float s = g * fl;
	// The tongue's axis is the instance's y: straight up on a building, swept
	// back against the motion on a person flying through the air.
	vec3 axis = normalize(MODEL_MATRIX[1].xyz);
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 to = cam - o;
	vec3 tf = to - axis * dot(to, axis);
	tf = length(tf) > 1e-4 ? normalize(tf) : vec3(1.0, 0.0, 0.0);
	vec3 right = normalize(cross(axis, tf));
	float sinp = clamp(dot(to, axis) / max(length(to), 1e-4), 0.0, 1.0);
	vec3 up = normalize(axis - tf * sinp * lean);
	float hy = VERTEX.y + 0.5;                // 0 at the base, 1 at the tip
	vec3 w = o + right * (VERTEX.x * sx * s) + up * (hy * sy * s);
	// The tips trail with the draught.
	float gust = 0.7 + 0.3 * sin(time_s * 1.7 + c.x);
	w.xz += wind * hy * hy * sy * s * gust;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(w, 1.0);
	v_c = c;
	v_s = s;
}

void fragment() {
	if (v_s < 0.004) {
		discard;
	}
	float seed = v_c.x;
	vec2 uv = vec2(UV.x * 2.0 - 1.0, 1.0 - UV.y);    // x -1..1, y 0 (base) .. 1 (tip)
	float t = time_s;
	vec2 np = vec2(uv.x * 1.25 + seed * 1.7, uv.y * 1.7 - t * 2.3 + seed);
	float n1 = fbm(np);
	float n2 = fbm(np * 2.2 + vec2(3.1 - seed, -t * 1.4));
	// Sway: the column bends more the higher up it is.
	float sway = (n1 - 0.5) * 0.95 * uv.y + sin(t * 3.1 + seed * 2.0) * 0.07 * uv.y * uv.y;
	float x = uv.x - sway;
	// The body: a rounded foot, tapering to a point.
	float w = 0.78 * pow(max(1.0 - uv.y, 0.0), 0.8) * smoothstep(-0.08, 0.14, uv.y);
	float d = 1.0 - abs(x) / max(w, 1e-3);
	// Eaten from above: licks split off and break away near the tip.
	float heat = d - (1.0 - n2) * (0.22 + 0.85 * uv.y) + 0.2;
	heat *= 1.0 - uv.y * 0.3;
	heat = clamp(heat * 1.55, 0.0, 1.0);
	if (heat <= 0.0) {
		discard;
	}
	vec3 c_tip = vec3(0.42, 0.05, 0.015);
	vec3 c_body = vec3(1.0, 0.30, 0.04);
	vec3 c_hot = mix(vec3(1.0, 0.62, 0.16), vec3(1.0, 0.50, 0.10), calm);
	vec3 c_core = mix(vec3(1.0, 0.93, 0.72), vec3(1.0, 0.68, 0.26), calm);
	vec3 col = mix(c_tip, c_body, smoothstep(0.0, 0.32, heat));
	col = mix(col, c_hot, smoothstep(0.32, 0.68, heat));
	col = mix(col, c_core, smoothstep(mix(0.84, 0.96, calm), 1.0, heat));
	float em = mix(0.7, hdr * mix(1.0, 0.5, calm), smoothstep(0.6, 1.0, heat));
	float a = smoothstep(0.0, 0.28, heat) * clamp(v_s * 4.0, 0.0, 1.0);
	ALBEDO = col * em * a;
	// The dark tips cover more than they add; the core is mostly light.
	ALPHA = a * (0.35 + 0.45 * (1.0 - heat));
}
