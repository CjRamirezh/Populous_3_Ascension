shader_type spatial;
// OURS (Ascension Convert / Teleport looks). Light on the GROUND. The mesh is
// a disc whose every vertex was seated on the terrain (and dropped by the
// world's curvature) when it was built (render/vfx/VfxMesh.gd), so the light
// follows slopes; this shader only decides which radius is lit.
//
// mode 0, a shock ring: `prog` 0..1 sweeps it out from the centre (or in from
// the rim with `contract`), a soft wash inside it fading as it goes.
// mode 1, the Convert halo: a steady luminous band at `radius` with bright
// beads chasing round it and a faint glow over the whole area, `level` 0..1
// fading it in and out.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

float sq(float x) {
	return x * x;
}

uniform float mode = 0.0;
uniform float prog : hint_range(0.0, 1.0) = 0.0;
uniform float age : hint_range(0.0, 1.0) = 0.0;
uniform float time_s = 0.0;
uniform float radius = 2.0;
uniform float contract = 0.0;
uniform float level = 1.0;
uniform float intensity = 1.0;
uniform vec3 c_ring : source_color = vec3(1.0, 0.85, 0.45);
uniform vec3 c_inner : source_color = vec3(1.0, 0.65, 0.25);

varying vec2 lp;

void vertex() {
	lp = VERTEX.xz;
}

void fragment() {
	float r = length(lp) / radius;
	vec3 col;
	if (mode < 0.5) {
		float pr = mix(prog, 1.0 - prog, contract);
		float rr = mix(1.0 - sq(1.0 - pr), pr, contract);
		float w = mix(0.16, 0.07, prog);
		float fade = 1.0 - prog * prog;
		float band = exp(-sq((r - rr) / w));
		float inner = (1.0 - prog) * smoothstep(rr + 0.05, rr * 0.2, r) * 0.45;
		col = (c_ring * band + c_inner * inner) * fade * step(r, 1.08);
	} else {
		float a = atan(lp.y, lp.x);
		float band = exp(-sq((r - 1.0) / 0.022));
		float soft = exp(-sq((r - 1.0) / 0.12)) * 0.18;
		float beads = pow(max(0.5 + 0.5 * cos(a * 9.0 - time_s * 2.2), 0.0), 12.0);
		float beads2 = pow(max(0.5 + 0.5 * cos(a * 5.0 + time_s * 1.3), 0.0), 16.0);
		float wash = smoothstep(1.0, 0.0, r) * 0.10;
		col = c_ring * (band * (0.35 + 1.6 * beads + 0.8 * beads2) + soft)
				+ c_inner * wash;
		col *= level * step(r, 1.3);
	}
	ALBEDO = col * intensity;
	ALPHA = 1.0;
}
