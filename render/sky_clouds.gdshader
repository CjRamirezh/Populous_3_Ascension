shader_type sky;
//
// The ORIGINAL's sky: data/sky0-<x>.dat, a 512x512 seamlessly tiling cloud
// texture (docs/formats/backgrounds.md), converted to
// gamedata/backgrounds/sky_<x>.png by tools/convert_backgrounds.py.
//
// Those textures were decoded long ago and then never rendered — the sky was
// procedural noise matched to the video by eye. This shader puts the real art
// on screen.
//
// Projection: the classic sky PLANE, not a sphere. The cloud sheet lives at a
// fixed height above the camera and is sampled by where the view ray pierces
// it (xz / y), which is what gives clouds their perspective stretch toward the
// horizon. A spherical mapping instead pinches them at the zenith and reads as
// a painted dome.
//
// Near the horizon that projection diverges (y -> 0 sends UV -> infinity and
// the mip level with it), so the last stretch fades into a haze colour, which
// is also what the original does — its horizon is a soft band, not a hard edge.

uniform sampler2D clouds : source_color, filter_linear_mipmap, repeat_enable;
uniform vec3 haze_color : source_color = vec3(0.78, 0.80, 0.78);
uniform vec3 zenith_tint : source_color = vec3(0.62, 0.72, 0.86);
// Cloud sheet repeats across the visible sky. Higher = smaller, busier clouds.
uniform float tiling : hint_range(0.25, 8.0) = 1.6;
// How far up the sky the horizon haze reaches.
uniform float haze_height : hint_range(0.01, 0.9) = 0.10;
// Blend toward the zenith tint at the top of the dome.
uniform float zenith_mix : hint_range(0.0, 1.0) = 0.20;
// THE SHEET IS DRAWN SHADED, not at its palette's own brightness. Measured
// 2026-07-29: `sky0-c` (the theme level 1 actually uses) has mean luma 213,
// while the reference video's clear sky sits at 108-164 depending on how close
// to the sun you sample — mean 137. Against the sheet alone that is ~0.65x,
// which pushed through the theme's own `fade0` table is level ~22 against 32
// for unshaded; unshaded ranks 33rd of 64 levels for fitting the video.
//
// The 0.37 here is that shading fitted through the WHOLE pipeline instead of
// against the sheet, and it had to be fitted empirically because screen
// brightness is NOT linear in this uniform: Godot tonemaps, so 1.08x gives
// screen luma 220 and 0.52x gives 159, not 106. Two renders fix the exponent
// (~0.44) and 0.37x lands on the video's clean-sky mean of 137 exactly.
// Re-fit by rendering, never by scaling the number.
//
// This is a per-ENGINE constant, not a per-theme one: applying one shading
// level to every sheet keeps the real differences between worlds, where
// normalising each sheet to a fixed screen brightness would flatten a night
// world into a day one.
//
// It also retracts an earlier finding. `sky_1` was picked as "closest to the
// video" by comparing raw sheet means against the screen — which is biased
// toward darker sheets, because the screen image is shaded and the sheet mean
// is not. Allow the brightness and the ranking changes: on gain-invariant
// CHROMA, sky0-c places 8th of 35 rather than 20th. Same free-gain mistake the
// palette work already had to learn (docs/formats/landscape.md).
uniform float brightness : hint_range(0.1, 3.0) = 0.37;
// DIFFUSENESS. The original ran at ~320x240 with bilinear filtering, and that
// blur did aesthetic work — the same lesson the ground tiles taught us. Sharp
// 512px cumulus at 720p reads as crisp wallpaper; the reference video's sky is
// soft, low-contrast and washed. `softness` is a mip bias (sample a blurrier
// level), `cloud_contrast` pulls each texel toward the sheet's own mean colour.
uniform float softness : hint_range(0.0, 6.0) = 1.9;
uniform float cloud_contrast : hint_range(0.0, 1.0) = 0.72;
uniform vec3 sheet_mean : source_color = vec3(0.56, 0.59, 0.67);
// The camera's own up vector, fed from Main each frame.
//
// This is a GLOBE game: the camera orbits, so there is no global "up" and
// using world Y put the whole visible sky band below the horizon test — the
// first attempt rendered flat haze and no clouds at all. Sky orientation has
// to follow the camera's basis, not the world's.
uniform vec3 cam_up = vec3(0.0, 1.0, 0.0);
// ...and its right vector. Fed rather than reconstructed: deriving right from
// up alone needs an arbitrary reference vector, and switching that reference
// (world-Y below |up.y| = 0.9, world-X above) rotated this whole UV frame in a
// single frame. The sky visibly JUMPED as the camera orbited past the
// threshold. The playtester caught it: "the sky changes suddenly when moving".
uniform vec3 cam_right = vec3(1.0, 0.0, 0.0);

void sky() {
	vec3 dir = normalize(EYEDIR);
	// Height above the horizon measured against the CAMERA's up, and the
	// remaining two axes of its basis for the ground-plane UV.
	vec3 up_v = normalize(cam_up);
	float up = dot(dir, up_v);
	// Orthonormalise the fed basis rather than rebuilding it: continuous
	// everywhere, with no reference-vector branch to snap across.
	vec3 right_v = normalize(cam_right - up_v * dot(cam_right, up_v));
	vec3 fwd_v = cross(right_v, up_v);
	vec2 plane = vec2(dot(dir, right_v), dot(dir, fwd_v));

	// SOFTENED plane projection. The true sky plane (xz / y) diverges at the
	// horizon, and on a globe the camera spends most of its time looking at
	// exactly that band — the first attempt fed it pure haze and the clouds
	// never appeared on screen at all. Adding a constant to the denominator
	// keeps UV finite everywhere while preserving the perspective stretch
	// that makes a cloud sheet read as sky rather than wallpaper.
	// The denominator is CLAMPED, not just offset. `up + 0.55` still passes
	// through zero for rays more than ~56 degrees below the camera's own up —
	// and zoomed out, looking down at the globe, a large part of the screen is
	// exactly that. Past the zero the UV flips sign and explodes, which is why
	// the old code had to cut it off with an abrupt haze band. The result was a
	// hard horizontal line across the sky with flat grey below it, sweeping
	// across the screen as the camera moved: the playtester, "the sky changes suddenly
	// when moving", seen while zoomed out. Clamping keeps the near-horizon
	// stretch and stays finite everywhere, so the clouds simply continue.
	vec2 uv = (plane / max(up + 0.55, 0.12)) * 0.5 * tiling;
	vec3 cloud = textureLod(clouds, uv, softness).rgb;
	cloud = mix(sheet_mean, cloud, cloud_contrast);

	// Haze near the horizon. WIDE on the low side: with the projection no longer
	// diverging there is nothing to hide, and a narrow band re-introduces the
	// same visible edge lower down the screen.
	float band = smoothstep(-0.45, haze_height, up);
	vec3 col = mix(haze_color, cloud, band);
	col = mix(col, col * zenith_tint * 1.4, zenith_mix * smoothstep(0.15, 1.0, up));
	COLOR = col * brightness;
}
