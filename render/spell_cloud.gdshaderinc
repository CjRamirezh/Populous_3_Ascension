// SHARED BY THE SPELL CLOUD SHADERS (OURS, Ascension; render/SpellCloud.gd).
// The original's curvature drop, applied per vertex in the view frame exactly as
// hurricane_clouds.gdshader does it (GlobeMesh.flat_drop is the CPU twin), and
// the small helpers both shaders use.

uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

vec3 dropped(vec3 w) {
	if (curve_k <= 0.0) return w;
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	float dr = curve_k * (xv * xv + zv * zv);
	return w - dr * vec3(curve_sinp * curve_fwd_w.x, curve_cosp, curve_sinp * curve_fwd_w.y);
}

vec2 cloud_rot(vec2 p, float a) {
	float c = cos(a);
	float s = sin(a);
	return vec2(c * p.x - s * p.y, s * p.x + c * p.y);
}

// The differential rotation of a swirling cloud: fast near the centre, slow at
// the rim, so a hurricane's puffs shear instead of turning like a plate.
float cloud_swirl_angle(float swirl, float age, float r) {
	return swirl * age / (0.7 + 0.22 * r);
}

// READABILITY (the player's view comes first). Cloud near the middle of the
// screen is capped at `read_cap` opacity, rising to full toward the edges, and
// anything close to the camera fades out, so a cloud between the lens and the
// ground the player is looking at never hides the units under it.
uniform float read_cap = 0.5;
uniform vec2 near_fade = vec2(3.0, 9.0);   // view distance (wu) where it is gone .. whole

float cloud_readable(vec2 screen_uv, vec2 vp, float view_dist) {
	vec2 s = (screen_uv - 0.5) * vec2(vp.x / vp.y, 1.0);
	float c = mix(read_cap, 1.0, smoothstep(0.1, 0.5, length(s)));
	return c * smoothstep(near_fade.x, near_fade.y, view_dist);
}
