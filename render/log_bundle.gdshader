shader_type spatial;
// THE BRAVE'S CARRIED TIMBER (OURS; render/UnitModels.gd load_bundle, Settings.
// carry_bundle "meshy", tools/blender/make_log_bundle.py, docs/ascension/units.md
// "The wood carry"). A baked albedo and tangent normal map on 500 triangles,
// lit by the SAME law as the 3D people (unit_vat.gdshader's non-ASC path, and
// under ASC_SHADE the shared asc_shade() with a person's numbers), so the load
// sits under the sun its carrier does.
render_mode unshaded, cull_back, depth_draw_opaque;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform sampler2D normal_tex : filter_linear_mipmap_anisotropic, repeat_disable;
uniform float normal_strength = 1.0;
// Meshy's bark is painted bright; under a person's light (x1.0-1.8) it read as neon
// orange beside the brave. Both users set their own (UnitModels.BUNDLE_ALBEDO_GAIN, Main.PILE_ALBEDO_GAIN).
uniform float albedo_gain = 0.72;
// 1 = the baked colour; the bundle and the ground wood pile both pull it toward grey
// (UnitModels.WOOD_SATURATION) so the red bark sits with the ground and the huts.
uniform float saturation = 1.0;
// A per-channel multiplier on the albedo (linear); 1,1,1 = none. Fitted (UnitModels.WOOD_TINT) to the original pile sprite's colours (Main.PILE_TINT).
uniform vec3 tint = vec3(1.0);

// A person's numbers (unit_vat.gdshader): his sunlit side a little over the
// sprite's brightness, his shadow side a little under, no distance haze.
uniform vec3 sun_dir = vec3(0.5774, 0.5774, 0.5774);
uniform float ambient = 30.0;
uniform float sun_scale = 7.0;
uniform float fade_knee = 12.4;

#ifdef ASC_SHADE
#include "res://render/asc_shade.gdshaderinc"
const float ASC_UNIT_HAZE = 0.15;
const float ASC_UNIT_LIFT = 1.5;
#endif

varying vec3 v_nw;
varying vec3 v_wp;
varying float v_fade;

void vertex() {
	v_nw = normalize(mat3(MODEL_MATRIX) * NORMAL);
	v_wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_fade = max(0.0, -(VIEW_MATRIX * MODEL_MATRIX * vec4(VERTEX, 1.0)).z - fade_knee);
}

void fragment() {
	vec3 nn = normalize(v_nw);
	// Tangent frame from the screen-space derivatives (the mesh carries no
	// tangents). glTF's V runs down the image where Blender's runs up, so B flips.
	vec3 dp1 = dFdx(v_wp);
	vec3 dp2 = dFdy(v_wp);
	vec2 du1 = dFdx(UV);
	vec2 du2 = dFdy(UV);
	vec3 p2 = cross(dp2, nn);
	vec3 p1 = cross(nn, dp1);
	vec3 T = p2 * du1.x + p1 * du2.x;
	vec3 B = -(p2 * du1.y + p1 * du2.y);
	float im = inversesqrt(max(max(dot(T, T), dot(B, B)), 1e-12));
	vec3 tn = texture(normal_tex, UV).xyz * 2.0 - 1.0;
	tn.xy *= normal_strength;
	nn = normalize(mat3(T * im, B * im, nn) * tn);
	vec3 tex = texture(albedo_tex, UV).rgb * albedo_gain;
	float lum = dot(tex, vec3(0.2126, 0.7152, 0.0722));
	tex = mix(vec3(lum), tex, saturation) * tint;
#ifdef ASC_SHADE
	ALBEDO = asc_shade(tex, nn, normalize(CAMERA_POSITION_WORLD - v_wp), normalize(sun_dir),
		ambient + ASC_UNIT_LIFT, sun_scale, v_fade, 0.0, ASC_UNIT_HAZE, 1.0);
#else
	float shade = ambient + sun_scale * max(0.0, dot(nn, normalize(sun_dir)));
	shade = max(1.0, shade - 0.0);
	ALBEDO = tex * exp2(2.2 * (shade - 32.0) / 16.0);
#endif
}
