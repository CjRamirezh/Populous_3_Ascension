shader_type spatial;
// OURS (Ascension Blast look). The shockwave ring on the ground. The MESH is a
// fixed disc whose every vertex was seated on the ground (and dropped by the
// world's curvature) when it was built, so the ring follows slopes and the
// horizon; this shader only decides which radius is lit. `prog` 0..1 expands
// it. Additive by default; BlastVfx swaps in blend_mix for the toon variant.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float prog : hint_range(0.0, 1.0) = 0.0;
uniform float radius = 3.0;
uniform float toon = 0.0;
uniform vec3 c_ring : source_color = vec3(1.0, 0.78, 0.40);
uniform vec3 c_line : source_color = vec3(0.30, 0.10, 0.04);

varying vec2 lp;

void vertex() {
	lp = VERTEX.xz;
}

void fragment() {
	float r = length(lp) / radius;
	float rr = 1.0 - pow(1.0 - prog, 2.2);
	float w = mix(0.20, 0.06, prog);
	if (toon > 0.5) {
		w = mix(0.09, 0.035, prog);
	}
	float fade = 1.0 - prog * prog;
	if (toon > 0.5) {
		float dd = abs(r - rr);
		if (dd > w * 1.5) {
			discard;
		}
		vec3 col = dd < w ? vec3(1.0) : c_line;
		ALBEDO = col;
		ALPHA = 1.0;
		if (prog > 0.85) {
			ALPHA = 1.0 - (prog - 0.85) / 0.15;
		}
	} else {
		float band = exp(-pow((r - rr) / w, 2.0));
		float inner = (1.0 - prog) * (1.0 - prog) * smoothstep(rr, rr * 0.3, r) * 0.6;
		float k = (band + inner) * fade * step(r, 1.05);
		ALBEDO = c_ring * k;
		ALPHA = clamp(k, 0.0, 1.0);
	}
}
