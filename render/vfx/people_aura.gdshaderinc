// OURS (Ascension people-spell looks). The shared vertex stage of every
// per-person aura drawn by render/vfx/AuraLayer.gd: a camera-facing quad (the
// same full billboard the unit sprites use, so the aura leans with the body),
// centred CUSTOM.z above the feet, pulled `pull` world units toward the camera
// so it is not buried in its own person's sprite or the ground under him.
//
// Varyings for the fragment stage:
//   v_body  the fragment in BODY units: x across, y up from the feet, 1 = the
//           person's standing height (so a shader can draw "round the head"
//           without knowing the quad's size)
//   v_col   the instance colour (tribe)
//   v_seed  per-person phase, v_fade 0..1, v_squash = how much a horizontal
//           circle is flattened on screen (1 looking straight down)

uniform float pull = 0.25;

varying vec2 v_body;
varying vec4 v_col;
varying float v_seed;
varying float v_fade;
varying float v_squash;

void vertex() {
	vec3 o = MODEL_MATRIX[3].xyz;
	float w = length(MODEL_MATRIX[0].xyz);
	float h = length(MODEL_MATRIX[1].xyz);
	float bh = max(INSTANCE_CUSTOM.w, 1e-3);
	vec3 r = INV_VIEW_MATRIX[0].xyz;
	vec3 u = INV_VIEW_MATRIX[1].xyz;
	vec3 b = INV_VIEW_MATRIX[2].xyz;
	vec2 off = vec2(VERTEX.x * w, VERTEX.y * h + INSTANCE_CUSTOM.z);
	vec3 wp = o + r * off.x + u * off.y + b * pull;
	POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(wp, 1.0));
	v_body = off / bh;
	v_col = COLOR;
	v_seed = INSTANCE_CUSTOM.x;
	v_fade = INSTANCE_CUSTOM.y;
	v_squash = clamp(abs(b.y), 0.2, 1.0);
}
