shader_type spatial;
// OURS (Ascension spell-shot look, Settings.spell_shot_vfx = ribbon/motes/weave).
// The travelling bolt's trail as ONE camera-facing ribbon (plus, for "weave",
// three helical strands round it). Every vertex carries the trail point it was
// laid at and that point's BIRTH time, so the rope grows at the head, cools,
// thins and fades with age entirely on the GPU: the CPU rebuilds the mesh once
// a game turn and otherwise only moves `now`.
//
// Vertex layout (render/vfx/SpellShotVfx.gd _rebuild):
//   VERTEX  the trail point (world space; the node sits at the origin)
//   NORMAL  the rope's tangent there
//   UV      x = side (-1 / +1 across the ribbon), y = arc length in wu
//   UV2     x = birth (s, rope clock), y = strand (-1 the core, 0..2 a strand)
// A point not yet born (birth > now) is discarded per FRAGMENT, so the head
// sweeps smoothly along the segment between two points instead of popping.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float now = 0.0;
uniform float life = 0.58;            // seconds a point lasts (the decoded spark life)
uniform float width = 0.12;           // core half width, wu
uniform float strand_w = 0.05;
uniform float strand_r = 0.11;        // helix radius, wu
uniform float twist = 6.0;            // radians per wu along the rope
uniform float spin = 14.0;            // radians per second
uniform float writhe = 0.08;          // sideways wave on the ageing core, wu
uniform float intensity = 0.85;
// The rite's cord (SpellShotVfx.RITE): 1 keeps the rope lit for its whole
// (longer) life, cooling slowly, with its beads running at a walking pace
// toward the stone, and lets the strands open out as it ages.
uniform float hold = 0.0;
uniform vec3 c_core : source_color = vec3(1.0, 0.97, 0.88);
uniform vec3 c_glow : source_color = vec3(1.0, 0.78, 0.35);
uniform vec3 c_old : source_color = vec3(0.85, 0.35, 0.08);

varying float v_age;
varying float v_side;
varying float v_strand;
varying float v_arc;

void vertex() {
	vec3 c = VERTEX;
	vec3 t = normalize(NORMAL);
	float age = (now - UV2.x) / life;
	float a = clamp(age, 0.0, 1.0);
	float strand = UV2.y;
	vec3 up = abs(t.y) > 0.95 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0);
	vec3 p1 = normalize(cross(t, up));
	vec3 p2 = cross(t, p1);
	float w = width;
	if (strand >= 0.0) {
		float ph = UV.y * twist - now * spin + strand * 2.0944;
		float r = strand_r * (0.35 + 0.65 * smoothstep(0.0, 0.2, a)) * (1.0 + (0.4 + 0.2 * hold) * a);
		c += (p1 * cos(ph) + p2 * sin(ph)) * r;
		w = strand_w;
	} else {
		// The ageing rope loosens: a slow sideways wave that grows with age.
		c += (p1 * sin(UV.y * 3.1 - now * 5.0) + p2 * cos(UV.y * 2.3 + now * 4.0))
				* writhe * a;
	}
	w *= mix(1.0, 0.4, a);
	vec3 view = normalize(CAMERA_POSITION_WORLD - c);
	vec3 side = cross(t, view);
	float sl = length(side);
	side = sl > 1e-4 ? side / sl : p1;
	VERTEX = c + side * UV.x * w;
	v_age = age;
	v_side = UV.x;
	v_strand = strand;
	v_arc = UV.y;
}

void fragment() {
	if (v_age < 0.0 || v_age > 1.0) {
		discard;
	}
	float x = abs(v_side);
	float core = exp(-pow(x / 0.18, 2.0));
	float body = exp(-pow(x / 0.45, 2.0));
	float halo = exp(-x * 3.0) * smoothstep(1.0, 0.5, x);
	float a = v_age;
	float fade = 1.0 - smoothstep(mix(0.25, 0.55, hold), 1.0, a);
	float hot = exp(-a * mix(8.0, 3.0, hold));
	// Beads of energy running along the rope toward the head, spaced about
	// as the original's spark chain is: the colour language of the decoded
	// sparks, carried by a continuous line.
	float bead = pow(0.5 + 0.5 * sin(v_arc * mix(18.0, 9.0, hold) - now * mix(40.0, 16.0, hold) + v_strand * 2.1), 4.0);
	float pulse = 0.55 + 0.9 * bead;
	float flick = 0.88 + 0.12 * sin(v_arc * 7.0 + now * 23.0);
	vec3 glow = mix(c_glow, c_old, smoothstep(0.08, 0.75, a));
	vec3 col = c_core * core * (0.5 + 1.4 * hot) * pulse
			+ glow * (body * 0.7 * pulse + halo * 0.25);
	if (v_strand >= 0.0) {
		col = c_core * core * (0.6 + hot) * pulse + glow * body * 1.0;
	}
	ALBEDO = col * fade * flick * intensity;
	ALPHA = 1.0;
}
