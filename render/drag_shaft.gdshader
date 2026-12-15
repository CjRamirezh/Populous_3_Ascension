// OURS (Ascension, Settings.drag_beam "shaft"): the drag band's god ray.
// render/DragShaft.gd builds ONE static mesh - four side faces of a prism, a
// short skirt under each - whose vertices carry indices, not positions:
//   VERTEX.x  the corner (0..3) this vertex stands on
//   VERTEX.y  the height fraction h (0 at the ground, 1 at the top; -1 for the
//             skirt, sunk below the ground so dips between corners show no gap)
//   UV.x      the perimeter coordinate (face + 0..1 along it)
// and this shader places them from four corner uniforms, so a moving band costs
// four vec3 writes a frame and no mesh rebuild. The faithful light is the
// screen-space kite (render/PlacementBeam.gd); nothing here is decoded.
//
// The look: a tapered shaft from high above down onto the band, additive, so
// the front and back faces sum (more light where the eye looks through more of
// it), with silhouettes softened by the view angle, slow vertical streaks, and
// dust motes drifting up through it.
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, fog_disabled,
	shadows_disabled, world_vertex_coords;

uniform vec3 corners[4];
uniform float height = 18.0;        // wu: the top sits this far above the band
uniform float taper = 0.30;         // the top's size as a fraction of the foot's
uniform float skirt = 1.5;          // wu sunk below the foot
uniform float strength = 0.34;      // per-face peak at the foot
uniform vec3 light_col = vec3(1.0, 0.93, 0.80);   // linear, warm sunlight
uniform vec3 tribe_col = vec3(0.35, 0.55, 1.0);   // linear
uniform float tribe_mix = 0.12;
uniform float mote_strength = 0.9;

varying vec3 v_world;
varying vec3 v_normal;
varying float v_h;
varying float v_len;

vec3 centre() {
	return 0.25 * (corners[0] + corners[1] + corners[2] + corners[3]);
}

vec3 top_of(vec3 c, vec3 cen) {
	return cen + (c - cen) * taper + vec3(0.0, height, 0.0);
}

void vertex() {
	int i = int(VERTEX.x + 0.5) & 3;
	float h = VERTEX.y;
	vec3 cen = centre();
	vec3 base = corners[i];
	vec3 p = h < 0.0 ? base - vec3(0.0, skirt, 0.0) : mix(base, top_of(base, cen), h);
	VERTEX = p;
	// The face's normal from its own two foot corners (UV.x's integer part).
	int f = int(floor(UV.x)) & 3;
	vec3 a = corners[f];
	vec3 b = corners[(f + 1) & 3];
	vec3 e = b - a;
	v_len = max(length(e), 1e-3);
	vec3 up = top_of(a, cen) - a;
	v_normal = normalize(cross(e, up));
	v_world = p;
	v_h = max(h, 0.0);
}

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

void fragment() {
	vec3 V = normalize(CAMERA_POSITION_WORLD - v_world);
	float facing = abs(dot(normalize(v_normal), V));
	// Soft silhouettes: a face seen edge-on fades out, so the outline reads as
	// the edge of a volume rather than of a sheet.
	float soft = smoothstep(0.0, 0.55, facing);
	// Distance from the shaft's axis at this height over the corner radius
	// there: dims toward the corners, continuous across faces.
	vec3 cen = centre();
	float hh = clamp(v_h, 0.0, 1.0);
	vec3 axis = cen + vec3(0.0, height * hh, 0.0);
	float scale = mix(1.0, taper, hh);
	float rc = 0.0;
	for (int k = 0; k < 4; k++) {
		vec3 dk = (corners[k] - cen) * scale;
		rc = max(rc, length(dk.xz));
	}
	float rr = length((v_world - axis).xz) / max(rc, 1e-3);
	soft *= 1.0 - 0.6 * smoothstep(0.6, 1.0, rr);
	float h = v_h;
	// Bright where it lands, gone by the top.
	float fall = pow(1.0 - h, 2.2);
	float t = TIME;
	float u = UV.x;
	// Slow vertical streaks, drifting round the shaft.
	float streak = 0.72 + 0.16 * sin(u * 21.0 + t * 0.35) + 0.12 * sin(u * 47.0 - t * 0.55);
	float a = strength * fall * soft * streak;
	// Dust motes: one candidate per cell of (perimeter wu, height wu), rising.
	float along = fract(u) * v_len + floor(u) * 97.0;
	float hw = h * height;
	vec2 mg = vec2(along, hw - t * 0.35) / 0.55;
	vec2 cell = floor(mg);
	float rnd = hash12(cell);
	float mote = 0.0;
	if (rnd > 0.72) {
		vec2 off = vec2(hash12(cell + 7.1), hash12(cell + 3.7)) * 0.6 + 0.2;
		off.x += 0.12 * sin(t * 1.3 + rnd * 40.0);
		float d = length(fract(mg) - off);
		float tw = 0.55 + 0.45 * sin(t * (2.0 + 3.0 * rnd) + rnd * 60.0);
		mote = smoothstep(0.11, 0.0, d) * tw * pow(1.0 - h, 1.2) * soft;
	}
	vec3 col = mix(light_col, tribe_col, tribe_mix);
	ALBEDO = col;
	ALPHA = clamp(a + mote * mote_strength, 0.0, 1.0);
}
