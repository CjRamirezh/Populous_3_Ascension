// The D3D planet-select orbit ring (ring.png ribbon) with the engine's
// z-test against the bodies. DECODED 2026-10-25 (docs/formats/leftover-files.md,
// "The D3D frame: ... a body's depth"): every body is drawn before any ring
// into a z-buffer, so a ring fragment survives only where its depth is <= the
// depth the body wrote there (ui/PlanetD3D.gd occluder_depth / ring_visible —
// this shader is the per-pixel copy of those two functions; keep them in step).
//
// The ring vertices carry their view depth in UV.x (the ribbon samples
// ring.png at the constant u = 0.3, so u is free); like D3D's screen-space sz
// it is interpolated linearly across the triangle.
shader_type canvas_item;

const int MAX_OCC = 32;
uniform int occ_count = 0;
// per body: (cx, cy, R, cover) in the 640x480 design frame ...
uniform vec4 occ_geo[MAX_OCC];
// ... and (z2, dz, corona 0/1, unused) in world depth units
uniform vec4 occ_z[MAX_OCC];
uniform float ring_u = 0.3;

varying float ring_z;
varying vec2 design_pos;

void vertex() {
	ring_z = UV.x;
	UV.x = ring_u;
	design_pos = VERTEX;
}

void fragment() {
	for (int i = 0; i < occ_count; i++) {
		vec4 g = occ_geo[i];
		vec4 z = occ_z[i];
		float rho = distance(design_pos, g.xy);
		float d = 1e30;
		if (rho <= g.w) {
			d = z.x + z.y * rho / g.z;
		}
		if (z.z > 0.5 && rho >= 0.8 * g.z && rho <= 1.2 * g.z) {
			d = min(d, z.x);
		}
		if (ring_z > d) {
			discard;
		}
	}
	// COLOR already arrives as vertex colour * texture(TEXTURE, UV) (the
	// default lookup, at the u restored in vertex()); nothing more to do.
}
