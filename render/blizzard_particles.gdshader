// THE BLIZZARD's SNOW (OURS; render/BlizzardFx.gd). A process shader: every
// flake's path is computed on the GPU from its seed, in the storm's own frame
// (local to the BlizzardFx node, which sits on the storm's centre at sea level).
// Grid plane g = (x, y) maps to local (x, h, -y), the renderer's own axes.
//
//   mode 0 SNOW  - driving streaks: born upwind and high, swept across the disc
//                  by a steady wind with gusting turbulence, falling as they go;
//                  denser toward the centre, fading at the rim;
//   mode 1 DRIFT - low ground drift: soft puffs of blown snow skimming the
//                  ground along the wind.
//
// The draw shader (hurricane_draw.gdshader, kinds 0 and 1) reads each
// particle's TRANSFORM: basis Y = the streak vector, |basis X| = its width,
// origin = its centre.
shader_type particles;
render_mode disable_force, disable_velocity;

uniform int mode = 0;
uniform float r_area = 8.0;          // wu (cells) — sim/BlizzardSpell.gd R_AREA / 512
uniform vec2 wind = vec2(1.0, 0.0);  // unit, in g
uniform float wind_v = 4.2;          // wu/s
uniform float fall = 1.7;            // wu/s
uniform float top_h = 3.4;           // wu above the ground where a flake is born
uniform float strength = 1.0;        // the storm's intensity x the node's fade
uniform vec4 col : source_color = vec4(0.94, 0.96, 1.0, 0.55);
uniform sampler2D hmap : filter_linear, repeat_disable;
uniform vec2 hmap_origin = vec2(-10.0);
uniform float hmap_n = 21.0;

float ground(vec2 g) {
	return texture(hmap, (g - hmap_origin + 0.5) / hmap_n).r;
}

float rnd(uint s) {
	s = (s ^ 61u) ^ (s >> 16u);
	s *= 9u;
	s = s ^ (s >> 4u);
	s *= 0x27d4eb2du;
	s = s ^ (s >> 15u);
	return float(s) / 4294967295.0;
}

void start() {
	// x, y: the flake's mid-life point in g (centre-biased: radius u^0.85,
	// denser toward the middle than a uniform disc); z: a per-flake seed.
	float a = rnd(NUMBER * 7u + RANDOM_SEED) * 6.2831853;
	float u = pow(rnd(NUMBER * 13u + RANDOM_SEED + 1u), 0.85) * r_area * 1.05;
	CUSTOM = vec4(cos(a) * u, sin(a) * u, rnd(NUMBER * 31u + RANDOM_SEED + 2u), 0.0);
}

void process() {
	CUSTOM.w = clamp(CUSTOM.w + DELTA / max(LIFETIME, 1e-3), 0.0, 1.0);
	float life = CUSTOM.w;
	float age = life * LIFETIME;
	float t = age - 0.5 * LIFETIME;             // -L/2 .. L/2 about the mid point
	vec2 mid = CUSTOM.xy;
	float s2 = CUSTOM.z;
	vec2 side = vec2(-wind.y, wind.x);
	float gust = 1.0 + 0.35 * sin(TIME * 0.9 + mid.x * 0.4) * sin(TIME * 1.7 + mid.y * 0.3);
	float v = wind_v * (0.75 + 0.5 * s2) * gust * (0.4 + 0.6 * strength);
	float wob = sin(age * (3.0 + 4.0 * s2) + s2 * 40.0) * 0.18;
	vec2 g = mid + wind * v * t + side * wob;
	vec3 p;
	vec3 vel;
	float width;
	float len;
	vec4 c = col;
	float r = length(mid);
	float edge = 1.0 - smoothstep(r_area * 0.7, r_area * 1.05, r);
	if (mode == 0) {
		float h = top_h * (0.55 + 0.45 * s2) - fall * (0.8 + 0.4 * s2) * age;
		p = vec3(g.x, ground(g) + max(h, 0.02), -g.y);
		vel = vec3(wind.x * v, -fall, -wind.y * v);
		len = 0.16 + 0.16 * s2;
		width = 0.022 + 0.014 * s2;
		c.a *= edge * strength * smoothstep(0.0, 0.1, life) * (1.0 - smoothstep(0.85, 1.0, life))
			* step(0.0, h);
	} else {
		p = vec3(g.x, ground(g) + 0.06 + 0.35 * s2 * sin(3.14159 * life), -g.y);
		vel = vec3(wind.x * v, 0.1, -wind.y * v);
		len = 0.5 + 0.5 * s2;
		width = 0.35 + 0.3 * s2;
		c.a *= edge * strength * smoothstep(0.0, 0.25, life) * (1.0 - smoothstep(0.6, 1.0, life));
	}
	vec3 ax = normalize(vel) * len;
	TRANSFORM = mat4(vec4(width, 0.0, 0.0, 0.0), vec4(ax, 0.0),
		vec4(0.0, 0.0, 1.0, 0.0), vec4(p, 1.0));
	COLOR = c;
}
