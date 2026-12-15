// THE SPELL CLOUD AS A FOGVOLUME (OURS, Ascension; DEV-ONLY, THUNDER_CLOUD_RENDER
// 4). Godot's own froxel volumetric fog: a box FogVolume whose density is the 3D
// density texture baked from the puff layout (spell_cloud_vol.gdshader's), eroded
// by animated noise. Needs the Forward+/Mobile renderer and volumetric fog
// switched on in the Environment (SpellCloudStyles does that, with a zero global
// density so only this volume has any).
shader_type fog;

uniform sampler3D vol : filter_linear, repeat_disable;
uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform vec3 box_size = vec3(4.0);
uniform vec3 box_off = vec3(0.0);   // this volume's centre minus the density texture's centre
uniform float age = 0.0;
uniform float density = 1.0;
uniform vec4 col_lit : source_color = vec4(0.82, 0.84, 0.88, 1.0);
uniform vec4 col_dark : source_color = vec4(0.12, 0.12, 0.15, 1.0);

void fog() {
	vec3 f = clamp((WORLD_POSITION - OBJECT_POSITION + box_off) / box_size + 0.5, 0.0, 1.0);
	float base = texture(vol, vec3(f.x, f.z, f.y)).r;
	float n = texture(noise_tex, f.xz * 2.5 + vec2(f.y * 0.9, -age * 0.012)).r * 0.5
		+ texture(noise_tex, f.zy * 3.1 + vec2(age * 0.016, 0.2)).g * 0.5;
	float d = clamp((base - 0.26 - (n - 0.5) * 0.75) * 2.8, 0.0, 1.0);
	DENSITY = d * density * 3.0;
	ALBEDO = mix(col_dark.rgb, col_lit.rgb, f.y);
	EMISSION = mix(col_dark.rgb, col_lit.rgb, clamp(f.y * 1.1, 0.0, 1.0)) * 0.55;
}
