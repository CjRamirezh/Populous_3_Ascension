// THE SPELL CLOUD AS STACKED SLICES (OURS, Ascension; DEV-ONLY, THUNDER_CLOUD_RENDER
// 8). A volume-slice impostor: one MultiMesh of horizontal quads, each showing the
// 3D density texture (baked from the puff layout) at its own height, eroded by
// animated noise. Bottom first; ONE draw call. The same texture feeds the
// raymarcher (spell_cloud_vol.gdshader).
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;

#include "res://render/spell_cloud.gdshaderinc"

uniform sampler3D vol : filter_linear, repeat_disable;
uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform vec3 box_min = vec3(-2.0);
uniform vec3 box_max = vec3(2.0);
uniform float age = 0.0;
uniform float shown = 1.0;
uniform float fade = 1.0;
uniform float density = 1.0;
uniform float darkness = 0.5;
uniform vec4 col_lit : source_color = vec4(0.82, 0.84, 0.88, 1.0);
uniform vec4 col_dark : source_color = vec4(0.12, 0.12, 0.15, 1.0);
uniform float flash = 0.0;
uniform vec3 flash_pos = vec3(0.0);
uniform float flash_r = 4.0;
uniform vec4 flash_col : source_color = vec4(0.62, 0.74, 1.0, 1.0);

varying vec3 v_f;
varying vec3 v_loc;

void vertex() {
	float h = INSTANCE_CUSTOM.x;
	vec3 ext = box_max - box_min;
	vec3 f = vec3(VERTEX.x + 0.5, h, VERTEX.z + 0.5);
	vec3 loc = box_min + f * ext;
	vec3 w = NODE_POSITION_WORLD + loc;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(dropped(w), 1.0);
	v_f = f;
	v_loc = loc;
}

void fragment() {
	vec3 f = v_f;
	float base = texture(vol, vec3(f.x, f.z, f.y)).r;
	float n = texture(noise_tex, f.xz * 2.5 + vec2(f.y * 0.9, -age * 0.012)).r * 0.5
		+ texture(noise_tex, f.zy * 3.1 + vec2(age * 0.016, 0.2)).g * 0.5;
	float d = clamp((base - 0.26 - (n - 0.5) * 0.75) * 2.8, 0.0, 1.0);
	if (d < 0.01) discard;
	float lit = clamp(0.25 + f.y * 0.8 + (n - 0.5) * 0.4 - (1.0 - base) * 0.2, 0.0, 1.0);
	lit = pow(lit, 0.8 + darkness * 1.4);
	vec3 c = mix(col_dark.rgb, col_lit.rgb, lit);
	float fd = distance(v_loc, flash_pos);
	c += flash_col.rgb * flash * (0.2 + exp(-fd * fd / (flash_r * flash_r))) * 0.8;
	ALBEDO = c;
	ALPHA = clamp(d * 0.34 * density, 0.0, 1.0) * fade * shown
		* cloud_readable(SCREEN_UV, VIEWPORT_SIZE, -VERTEX.z);
}
