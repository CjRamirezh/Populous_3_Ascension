shader_type spatial;
// OURS (the Ascension spell Shockwave). The ground where her staff lands: a hot
// flash that dies fast, and a star of jagged cracks that glow orange-white at
// the strike, cool to ember and fade. A horizontal quad (QuadMesh FACE_Y)
// seated just above the ground at her feet; everything is computed here from
// `prog` (0..1 over the effect), so the whole mark is one draw call.
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform float prog : hint_range(0.0, 1.0) = 0.0;
uniform float reach = 1.0;          // fraction of the quad the longest crack reaches
uniform vec3 col_hot : source_color = vec3(1.0, 0.82, 0.45);
uniform vec3 col_ember : source_color = vec3(0.85, 0.28, 0.06);

float hash(float n) {
	return fract(sin(n * 127.1 + 311.7) * 43758.5453);
}

float vnoise(float x) {
	float i = floor(x);
	float f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(hash(i), hash(i + 1.0), f);
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	float a = atan(p.y, p.x);
	float grow = 1.0 - pow(1.0 - clamp(prog * 5.0, 0.0, 1.0), 3.0);   // cracks run out fast
	float line = 0.0;
	for (int k = 0; k < 13; k++) {
		float fk = float(k);
		float ak = fk * 6.2831853 / 13.0 + (hash(fk) - 0.5) * 0.35;
		float len = (0.38 + 0.62 * hash(fk + 9.0)) * reach * grow;
		// the crack wanders: its angle drifts with the radius
		float wob = (vnoise(r * 9.0 + fk * 3.7) - 0.5) * 0.55;
		float da = a - ak - wob;
		da = atan(sin(da), cos(da));
		float d = abs(da) * r;                         // perpendicular distance, roughly
		float w = mix(0.034, 0.008, clamp(r / max(len, 0.01), 0.0, 1.0));
		float l = smoothstep(w, 0.0, d) * smoothstep(len, len * 0.7, r);
		line = max(line, l);
	}
	float heat = exp(-r * 3.2) * (1.0 - prog);
	float cool = clamp(prog * 1.6, 0.0, 1.0);
	vec3 c = mix(col_hot, col_ember, cool);
	float fade = (1.0 - prog) * (1.0 - prog);
	float flash = exp(-r * r * 14.0) * pow(1.0 - clamp(prog * 3.0, 0.0, 1.0), 2.0) * 2.2;
	vec3 light = c * line * (0.5 + 2.0 * heat) * fade * 1.6 + vec3(1.0, 0.9, 0.7) * flash;
	float edge = 1.0 - smoothstep(0.8, 1.0, r);
	ALBEDO = light * edge;
	ALPHA = 1.0;
}
