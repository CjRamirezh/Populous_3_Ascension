// THE VFX LIGHT FIELD, shader side (OURS; docs/ascension/research_cinematic_spells.md
// 5.1, render/VfxLights.gd). Up to 8 coloured fake lights that the otherwise
// unlit terrain, model and unit shaders read in their VERTEX stage, so a
// fireball lights the ground and the walls round it.
//
// Included only under `#ifdef VFX_LIGHTS` / `TERRAIN_VFX_LIGHTS`, which
// VfxLights.with_define() / TerrainMaterial.defines_for() inject while the
// `vfx_lights` look key is on: with the key off (the Faithful look) not one of
// these globals, loops or varyings is compiled.
//
// The lights are GLOBAL uniforms (no array support, so 8 pairs of vec4s):
//   vfx_pK = (grid x, grid y, radius in cells, height above ground in cells)
//   vfx_cK = (linear rgb * intensity, unused)        negative = a shadow
// `vfx_n` is the live count; the loop exits at once when it is zero.
//
// Everything here works in GRID cells (the flat world's own frame: world x =
// grid x, world z = -grid y), so a light is one number whichever of the 9x9
// rebased copies of the map a vertex is drawn in: the offset is wrapped to the
// nearest torus copy.
#ifndef VFX_LIGHTS_INC
#define VFX_LIGHTS_INC

global uniform float vfx_n;
global uniform vec4 vfx_p0;
global uniform vec4 vfx_p1;
global uniform vec4 vfx_p2;
global uniform vec4 vfx_p3;
global uniform vec4 vfx_p4;
global uniform vec4 vfx_p5;
global uniform vec4 vfx_p6;
global uniform vec4 vfx_p7;
global uniform vec4 vfx_c0;
global uniform vec4 vfx_c1;
global uniform vec4 vfx_c2;
global uniform vec4 vfx_c3;
global uniform vec4 vfx_c4;
global uniform vec4 vfx_c5;
global uniform vec4 vfx_c6;
global uniform vec4 vfx_c7;

// One light's contribution at grid point `g`. `n` is a WORLD normal (zero
// length = none, as on the terrain): faces turned to the light catch it with a
// wrapped N.L, so the far side of a hut stays dark.
vec3 vfx_one(vec2 g, vec3 n, bool use_n, vec4 p, vec4 c) {
	vec2 d = g - p.xy;
	d -= 128.0 * floor(d / 128.0 + 0.5);
	float r = max(p.z, 1.0);
	float t = dot(d, d) / (r * r);
	float w = clamp(1.0 - t, 0.0, 1.0);
	w *= w;
	if (use_n) {
		// to-light vector in world axes: x = -dx, z = +dy (z = -grid y)
		vec3 l = normalize(vec3(-d.x, max(p.w, 0.4), d.y));
		w *= clamp((dot(n, l) + 0.35) / 1.35, 0.0, 1.0);
	}
	return c.rgb * w;
}

vec3 vfx_sum(vec2 g, vec3 n, bool use_n) {
	vec3 s = vec3(0.0);
	if (vfx_n > 0.5) {
		s += vfx_one(g, n, use_n, vfx_p0, vfx_c0);
		s += vfx_one(g, n, use_n, vfx_p1, vfx_c1);
		s += vfx_one(g, n, use_n, vfx_p2, vfx_c2);
		s += vfx_one(g, n, use_n, vfx_p3, vfx_c3);
		s += vfx_one(g, n, use_n, vfx_p4, vfx_c4);
		s += vfx_one(g, n, use_n, vfx_p5, vfx_c5);
		s += vfx_one(g, n, use_n, vfx_p6, vfx_c6);
		s += vfx_one(g, n, use_n, vfx_p7, vfx_c7);
	}
	return s;
}

// Terrain: a grid point, no normal.
vec3 vfx_ground(vec2 grid) {
	return vfx_sum(grid, vec3(0.0, 1.0, 0.0), false);
}

// Models and units: a WORLD point (pre-drop x/z) and its world normal.
vec3 vfx_model(vec3 world_pos, vec3 world_normal) {
	return vfx_sum(vec2(world_pos.x, -world_pos.z), normalize(world_normal), true);
}

// How a light is applied to an already-shaded linear colour: it multiplies
// (dark stays dark and takes the surface's own hue), plus a small pure-additive
// term that only very bright lights reach. Negative = shadow, no additive.
vec3 vfx_apply(vec3 col, vec3 lit) {
	return col * max(vec3(1.0) + lit, vec3(0.0)) + max(lit - 0.6, vec3(0.0)) * 0.06;
}

#endif
