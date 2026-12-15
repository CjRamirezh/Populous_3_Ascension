// THE SWARM'S INSECT MARKS as one MultiMesh (render/SwarmMarks3D.gd).
//
// Each instance is one display command 0x11 (docs/formats/leftover-files.md
// "The Swarm insect"): a mark whose SIZE and OFFSET are in screen pixels of
// the engine's 640x480 frame (scaled by window height / 480), but whose
// POSITION and DEPTH are the insect's world point. So the vertex stage
// projects the instance origin and then moves each corner by a fixed pixel
// amount in clip space: the mark stays the decoded size at every zoom, and the
// depth test against the terrain hides insects behind a hill the way the
// engine's depth-sorted display list does.
//
// The mesh's VERTEX.xy is a unit corner (0..1, y DOWN the screen); the corner
// lands at   p - anchor*k + unit * max(leg*k, min_px)   screen px.
shader_type spatial;
render_mode unshaded, cull_disabled, fog_disabled, shadows_disabled, depth_draw_opaque;

uniform vec2 anchor = vec2(5.0, 10.0);   // the command's (x - 5, y - 10), design px
uniform float leg = 2.0;                 // block side (popTB 2) or moth legs (D3D 7), design px
uniform float min_px = 1.0;              // a block is at least one device pixel
uniform bool moth = false;
uniform sampler2D moth_tex : filter_nearest, repeat_disable;
// DEPTH: THE PAINTER'S KEY AS A Z-BUFFER DEPTH (render/PainterDepth.gd). The
// engine does not z-test a mark; it files opcode 0x11 under bucket
// (depth + 0x6f80) / 16 (0x474145, bias -128) and paints buckets far to near,
// while a ground triangle files under 255/256 * (mean depth + 0x7000). The mark
// therefore covers ground of mean depth g exactly when
// g > 256/255 * (d + 112 + bias), d its own view depth about the sea-level
// pivot in units of 1/256 cell — so that is the depth written here: at the
// pivot 16 units (1/16 cell) nearer than the mark stands, less 1/255 of its
// depth further out. Screen x/y are untouched. RESIDUAL (a z-buffer's limit):
// the ground is tested at its depth under each pixel, not at its triangle's
// mean, and the /16 bucket and its tie order are continuous here. The eye's
// distance to the pivot comes from the camera itself (it looks at the focus at
// sea level, Main._update_camera_flat); a camera that cannot see sea level
// falls back to treating the mark as at the pivot.
uniform float bias_units = -128.0;

varying vec3 mark_col;

void vertex() {
	// The colour rides in INSTANCE_CUSTOM (authored sRGB, like the 2D marks'
	// draw colour); ALBEDO is linear, so decode it here.
	vec3 c = INSTANCE_CUSTOM.rgb;
	mark_col = mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
	vec4 v = MODELVIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0);
	vec4 o = PROJECTION_MATRIX * v;
	float eye_d = -v.z;
	float fy = -INV_VIEW_MATRIX[2].y;          // the camera's forward, world y
	float pivot_d = fy < -0.05 ? CAMERA_POSITION_WORLD.y / -fy : eye_d;
	float dd = (eye_d - pivot_d) * 256.0;
	float eff = max(pivot_d + (dd + 112.0 + bias_units) * (256.0 / 255.0) / 256.0, 0.05);
	vec4 d = PROJECTION_MATRIX * vec4(v.xy, -eff, 1.0);
	if (o.w <= 0.0) {
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);    // behind the camera: off every edge
	} else {
		float k = VIEWPORT_SIZE.y / 480.0;
		float side = max(leg * k, min_px);
		vec2 off = -anchor * k + VERTEX.xy * side;           // screen px, y down
		// Screen-down is -y in NDC — unless the renderer's projection carries a
		// Y flip (Godot's RD renderers do when drawing to a texture: the mark
		// landed 2 * 10 * k px LOW before this), which PROJECTION_MATRIX's own
		// y scale reveals by its sign.
		float ysgn = PROJECTION_MATRIX[1][1] < 0.0 ? -1.0 : 1.0;
		vec2 ndc = vec2(off.x, -off.y * ysgn) * 2.0 / VIEWPORT_SIZE;
		POSITION = vec4(o.xy + ndc * o.w, d.z / d.w * o.w, o.w);
	}
}

void fragment() {
	// D3D: insect.png's 14-texel moth, alpha-tested (> 127 kept).
	if (moth && texture(moth_tex, UV).a < 0.5) {
		discard;
	}
	ALBEDO = mark_col;
}
