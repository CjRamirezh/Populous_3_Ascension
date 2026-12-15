shader_type sky;
//
// Starfield sky. Two star layers at different densities plus a faint nebula
// wash, so the globe sits in space rather than on a flat dark rectangle.
//
// Deterministic: stars come from hashing a quantised view direction, so there
// is no texture to ship and the result is stable across frames and machines
// (which matters — verification screenshots must be comparable).

uniform vec3 space_color : source_color = vec3(0.012, 0.014, 0.032);
uniform vec3 nebula_color : source_color = vec3(0.10, 0.07, 0.20);
uniform float nebula_strength : hint_range(0.0, 1.0) = 0.35;
uniform float star_brightness : hint_range(0.0, 4.0) = 1.0;

float hash13(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.yzx + 33.33);
	return fract((p.x + p.y) * p.z);
}

// Stars on a quantised direction grid. `density` is the cell count; only cells
// whose hash clears `threshold` light up.
float star_layer(vec3 dir, float density, float threshold, float size) {
	vec3 scaled = dir * density;
	vec3 cell = floor(scaled);
	float h = hash13(cell);
	if (h < threshold) {
		return 0.0;
	}
	// Jitter the star within its cell so the grid is not visible.
	vec3 offset = vec3(hash13(cell + 1.0), hash13(cell + 2.0), hash13(cell + 3.0));
	float d = length(fract(scaled) - offset);
	float intensity = (h - threshold) / max(1.0 - threshold, 0.0001);
	return smoothstep(size, 0.0, d) * intensity;
}

void sky() {
	vec3 dir = normalize(EYEDIR);

	// Faint large-scale wash so empty space is not perfectly flat.
	float n = hash13(floor(dir * 3.0));
	vec3 col = space_color + nebula_color * n * nebula_strength * 0.25;

	// Dense faint stars, plus sparse bright ones with a touch of colour.
	float faint = star_layer(dir, 150.0, 0.978, 0.22);
	float bright = star_layer(dir, 48.0, 0.972, 0.17);

	vec3 tint = mix(vec3(0.75, 0.82, 1.0), vec3(1.0, 0.92, 0.78),
			hash13(floor(dir * 40.0) + 7.0));

	col += vec3(faint) * 0.75 * star_brightness;
	col += tint * bright * 1.45 * star_brightness;

	COLOR = col;
}
