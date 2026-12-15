// OURS (Ascension chimney smoke, Settings.chimney_smoke = "ascension";
// render/BuildingSmoke.gd draws it, render/vfx/AscSmoke.gd builds the mesh).
//
// A whole plume in ONE static mesh and ONE draw, animated entirely here: no
// particle process, no per-frame CPU work. The mesh holds PUFFS quads, each
// vertex carrying its quad's corner (VERTEX.xy, +-0.5) and, in COLOR, the puff's
// phase (r, 0..1 in index order), two seeds (g, b) and its index rank (a). Each
// puff loops on its own clock, t = fract(TIME / life + phase): born small and
// faint at the chimney mouth, rising, swelling, leaning down the wind and
// fading out. Rank < density decides which puffs are drawn at all, so a lightly
// occupied hut puts out a thin intermittent wisp and a full one a steady trail;
// density 0 draws nothing (BuildingSmoke hides the node then anyway).
//
// Positions are built in WORLD space from the node's own origin (the chimney
// point, a child of the building node, so the building's placement and the flat
// world's curvature drop come with it), then billboarded: the plume rises along
// world up and drifts with a world-space wind whatever the hut's rotation.
// The vertices move on the GPU, so the instance carries a custom AABB.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled, skip_vertex_transform;

instance uniform float density = 1.0;     // 0..1, from the occupant count
instance uniform float seed = 0.0;        // per hut, so neighbours do not puff in step

uniform float life_s = 6.0;               // seconds from chimney mouth to gone
uniform float rise = 0.40;                // world units per second, slowing as it cools
uniform vec3 wind = vec3(0.22, 0.0, -0.13);
uniform float size0 = 0.16;               // puff size at birth (world units)
uniform float size1 = 0.85;               // ...and at the end of its life
uniform float opacity = 0.85;
uniform vec3 c_lit : source_color = vec3(1.0, 0.95, 0.86);
uniform vec3 c_shade : source_color = vec3(0.86, 0.82, 0.76);
uniform float soft = 0.45;                // depth fade against the roof, world units
uniform sampler2D depth_tex : hint_depth_texture, repeat_disable, filter_nearest;
#include "res://render/vfx_soft.gdshaderinc"

varying float v_t;
varying float v_alpha;
varying float v_seed;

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
	s += vnoise(p * 2.07 + vec2(11.3, 4.1)) * 0.3;
	s += vnoise(p * 4.13 + vec2(2.9, 27.7)) * 0.2;
	return s;
}

void vertex() {
	float phase = COLOR.r;
	float s1 = COLOR.g;
	float s2 = COLOR.b;
	float rank = COLOR.a;
	float t = fract(TIME / life_s + phase + seed);
	float age_s = t * life_s;
	// Rise decelerates (sqrt-ish) as the smoke cools; the wind takes over.
	float up = rise * life_s * (1.0 - pow(1.0 - t, 1.7)) / 1.0;
	vec3 drift = wind * age_s * (0.35 + 0.65 * t);
	// A slow lateral wander, different per puff, growing with height.
	float wob = 0.28 * t;
	vec3 wander = vec3(sin(age_s * 0.9 + s1 * 6.28), 0.0, cos(age_s * 0.7 + s2 * 6.28)) * wob;
	vec3 origin = MODEL_MATRIX[3].xyz;
	vec3 centre = origin + vec3(0.0, up, 0.0) + drift + wander;
	float size = mix(size0, size1, pow(t, 0.8)) * (0.8 + 0.4 * s2);
	// Spin the corner a little per puff, then billboard it.
	float a = s1 * 6.28 + age_s * (s2 - 0.5) * 0.4;
	vec2 c = VERTEX.xy;
	c = vec2(c.x * cos(a) - c.y * sin(a), c.x * sin(a) + c.y * cos(a));
	vec3 right = normalize(INV_VIEW_MATRIX[0].xyz);
	vec3 cup = normalize(INV_VIEW_MATRIX[1].xyz);
	vec3 wpos = centre + (right * c.x + cup * c.y) * size;
	// Drawn or not: puffs ranked above the density are collapsed to a point.
	float on = step(rank, density - 0.0001);
	wpos = mix(origin, wpos, on);
	VERTEX = (VIEW_MATRIX * vec4(wpos, 1.0)).xyz;
	NORMAL = vec3(0.0, 0.0, 1.0);
	// Fade in at the mouth, out with age; a thin hut's wisp is also fainter.
	v_alpha = on * smoothstep(0.0, 0.10, t) * pow(1.0 - t, 1.6)
		* (0.55 + 0.45 * density);
	v_t = t;
	v_seed = s1 * 37.0 + seed * 11.0;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float t = v_t;
	vec2 roll = vec2(v_seed, v_seed * 0.7 - t * 1.4);
	vec2 wv = vec2(fbm(p * 1.2 + roll), fbm(p * 1.2 + roll + vec2(5.1, 2.3))) - 0.5;
	vec2 q = p + wv * (0.6 + 0.5 * t);
	float r = length(q);
	float lump = fbm(q * 2.3 + roll * 1.3);
	// A soft, open puff that frays into wisps as it ages.
	float dens = smoothstep(0.85, 0.25, r + (lump - 0.5) * 0.9);
	dens *= mix(1.0, smoothstep(0.25, 0.7, lump), 0.4 + 0.5 * t);
	float a = dens * v_alpha * opacity;
	if (a < 0.003) {
		discard;
	}
	a *= vfx_soft_fade(depth_tex, SCREEN_UV, INV_PROJECTION_MATRIX, VERTEX.z, soft);
	// Lit from above: the top of each puff paler, the underside a cool grey.
	float top = clamp(0.5 - p.y * 0.5, 0.0, 1.0);
	vec3 col = mix(c_shade, c_lit, clamp(0.35 + 0.55 * top + 0.4 * (lump - 0.5), 0.0, 1.0));
	ALBEDO = col;
	ALPHA = clamp(a, 0.0, 1.0);
}
