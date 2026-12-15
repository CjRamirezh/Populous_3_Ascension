// OURS (Ascension spell effects). THE SHARED DEPTH FADE ("soft particles", the
// research's 5.5): one tap of the depth texture and one clamp, so a quad that
// meets a hill, a hut or a unit dissolves over `soft_wu` world units instead of
// cutting a hard line. Used by the Angel's glow and smoke (summon_glow,
// summon_smoke) and the Firestorm's depth-faded billows (fire_smoke_soft); the
// includer declares its own `uniform sampler2D depth_tex : hint_depth_texture`
// (a hint cannot live in an include) and passes it, with the built-ins a helper
// function cannot see, from fragment():
//
//   float f = vfx_soft_fade(depth_tex, SCREEN_UV, INV_PROJECTION_MATRIX, VERTEX.z, soft);
//
// `frag_z` is the fragment's view-space z (VERTEX.z, negative in front of the
// camera). Returns 0 where the scene is at the fragment's own depth, 1 once it is
// `soft_wu` or more behind it.
float vfx_soft_fade(sampler2D dtex, vec2 suv, mat4 iproj, float frag_z, float dist_wu) {
	float dz = texture(dtex, suv).x;
	vec4 sv = iproj * vec4(suv * 2.0 - 1.0, dz, 1.0);
	float scene_d = -sv.z / sv.w;
	return clamp((scene_d + frag_z) / max(dist_wu, 0.01), 0.0, 1.0);
}
