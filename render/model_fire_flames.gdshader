shader_type spatial;
// OURS (Ascension fire panels; Settings.panel_fire_vfx = "flames"). Draws a real
// fire on the faces the original draws its 32x32 pixel-art ANIBL block-92 flames
// on: the Vault of Knowledge's bowls and crown, the temples, the firewarrior
// huts, the Guard Post's pit. It replaces render/model_fire.gdshader on the SAME
// materials (ModelLoader.set_panel_fire), so the panels keep everything the
// original's carry: the morph (the crown flame shrinks as the brazier closes),
// the sink, the curvature, the Blast's bend, the per-drawn-frame ANIBL slide.
//
// THE FLAME FOLLOWS THE FRAME. Each frame of the original's animation is a
// map of where the fire is, and how hot. This shader reads that frame (the
// bilinear of per-texel "heat": the bank colour's weight, white 1.0 down to red
// 0.25, times the texel's alpha) and uses it as the fire's body, so the flame
// is lit exactly where and when the original's is, and flickers on the
// original's own clock. What it adds is what 32x32 pixels cannot hold: the
// lookup is carried upward by rising turbulence, the tips are eaten into licks
// by noise, and the colour is the burning-building ramp of
// render/vfx/fire_tongue.gdshader (white-yellow core, orange body, dark red
// smoky tips), HDR so the scene's bloom catches the core. A few embers rise
// through the dark above the flame.
//
// Blend: premultiplied, as fire_tongue. The core adds light, the tips partly
// cover the stone behind them.
render_mode unshaded, blend_premul_alpha, cull_disabled, world_vertex_coords;

uniform sampler2D atlas : source_color, filter_nearest;
uniform vec2 uv_offset = vec2(0.0, 0.0);
// Kept so ModelLoader's fire-blend toggle and the model viewer's copies can
// set them on whichever shader the material carries.
uniform bool use_lut = false;
uniform float alpha_lut[96];

uniform float hdr = 2.4;              // the core's emission (bloom)
uniform float gain = 1.85;            // how hard the frame's heat is pushed
uniform float time_s = -1.0;          // < 0: the engine's TIME

// --- THE CURVATURE, PER VERTEX ----------------------------------------------
// Identical to render/model.gdshader's block (same uniform names — Main
// pushes one camera frame into every model material via
// ModelLoader.set_curve_frame, this one included). Fire faces are surfaces
// of the same prop meshes, so they must drop exactly as their buildings do
// or the flames detach under the curvature.
uniform float curve_k = 0.0;
uniform vec2 curve_focus = vec2(0.0);
uniform vec2 curve_right_w = vec2(1.0, 0.0);
uniform vec2 curve_fwd_w = vec2(0.0, -1.0);
uniform float curve_sinp = 0.0;
uniform float curve_cosp = 1.0;

float curve_drop(vec3 w) {
	vec2 d = w.xz - curve_focus;
	float xv = dot(d, curve_right_w);
	float zv = curve_cosp * dot(d, curve_fwd_w) - curve_sinp * w.y;
	return curve_k * (xv * xv + zv * zv);
}

// The Blast's bend, as render/model.gdshader: the fire panels are faces of
// the same building model and FUN_004762b0 moves every vertex of it.
instance uniform vec4 blast_bend = vec4(0.0);

varying flat float v_seed;
varying vec3 v_w;

void vertex() {
	v_w = VERTEX;
	// A seed per PANEL direction (not per building), so the crossed panels of one
	// bowl do not breathe in step: the face's normal folded to one side names it,
	// and the building's origin separates two buildings. `flat`: it must not vary
	// across a face, or the noise it seeds is torn into hairs.
	vec2 pn = NORMAL.xz;
	if (pn.x < 0.0 || (pn.x == 0.0 && pn.y < 0.0)) {
		pn = -pn;
	}
	float pl = length(pn);
	vec2 pd = pl > 1e-4 ? pn / pl : vec2(1.0, 0.0);
	v_seed = fract(sin(dot(floor(pd * 6.0 + 0.5) + floor(MODEL_MATRIX[3].xz * 0.5), vec2(12.9898, 78.233))) * 43758.5453) * 40.0;
	if (blast_bend.w > 0.0) {
		float h = (VERTEX.y - MODEL_MATRIX[3].y) * blast_bend.z;
		if (h > 0.0) {
			h = min(h, 256.0);
			vec2 d = (VERTEX.xz - blast_bend.xy) * blast_bend.z;
			float d2 = min(dot(d, d), 1048576.0);
			float a = floor(h * 20.0 / 256.0);
			float amp = floor(floor(a * (1048576.0 - d2) / 1048576.0) * blast_bend.w);
			if (amp > 0.0 && d2 > 0.0) {
				VERTEX.xz += normalize(d) * (amp / blast_bend.z);
			}
		}
	}
	if (curve_k > 0.0) {
		vec3 up_view = vec3(curve_sinp * curve_fwd_w.x, curve_cosp,
			curve_sinp * curve_fwd_w.y);
		VERTEX -= (curve_drop(VERTEX) - curve_drop(MODEL_MATRIX[3].xyz))
			* up_view;
	}
}


const vec2 ATLAS_CELLS = vec2(8.0, 32.0);   // ModelLoader TEX_COLS x TEX_ROWS
const float TILE = 32.0;                    // popdata.TEX_TILE

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
			mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) {
	float s = vnoise(p) * 0.5;
	s += vnoise(p * 2.03 + vec2(17.1, 9.3)) * 0.3;
	s += vnoise(p * 4.07 + vec2(3.7, 41.9)) * 0.2;
	return s;
}

// The frame's heat at integer texel (tx, ty) of the 32x32 tile whose atlas
// origin (gutter included) is `o`. The converter bakes the bank colour and the
// alpha nibble into RGBA (convert_models.py FIRE_BANKS): white, yellow, orange,
// red.
float texel_heat(vec2 o, float g, vec2 tsz, float tx, float ty) {
	vec2 q = vec2(clamp(tx, 0.0, TILE - 1.0), clamp(ty, 0.0, TILE - 1.0));
	vec4 t = texture(atlas, (o + g + q + 0.5) / tsz + uv_offset);
	float w = t.b > 0.5 ? 1.0 : (t.g > 0.5 ? 0.8 : (t.g > 0.05 ? 0.5 : 0.25));
	return t.a * w;
}

// The frame's heat at the continuous tile position p (texels), bilinear.
float frame_heat(vec2 o, float g, vec2 tsz, vec2 p) {
	vec2 b = p - 0.5;
	vec2 i = floor(b);
	vec2 f = b - i;
	float h00 = texel_heat(o, g, tsz, i.x, i.y);
	float h10 = texel_heat(o, g, tsz, i.x + 1.0, i.y);
	float h01 = texel_heat(o, g, tsz, i.x, i.y + 1.0);
	float h11 = texel_heat(o, g, tsz, i.x + 1.0, i.y + 1.0);
	return mix(mix(h00, h10, f.x), mix(h01, h11, f.x), f.y);
}

void fragment() {
	float t = time_s >= 0.0 ? time_s : TIME;
	vec2 tsz = vec2(textureSize(atlas, 0));
	vec2 cell = tsz / ATLAS_CELLS;          // the tile plus its gutter
	float g = (cell.x - TILE) * 0.5;
	vec2 pa = UV * tsz;
	vec2 o = floor(pa / cell) * cell;
	// continuous position in the tile, in texels (y down), kept inside it
	vec2 p = clamp(pa - o - g, vec2(0.0), vec2(TILE));
	float seed = v_seed;
	// flame space: x -1..1, y 0 (base, the tile's bottom row) .. 1 (top)
	vec2 uv = vec2(p.x / TILE * 2.0 - 1.0, 1.0 - p.y / TILE);

	// Rising turbulence carries the lookup, so the frame's blobs stream upward
	// and sway instead of hopping between 32x32 poses.
	// The panel's height per width in the WORLD (a crown panel is far taller than
	// a bowl's), read off the screen-space derivatives of the tile position and of
	// the world position: world-per-texel along each axis. The noise runs in
	// units of the flame's own width, so licks are as fine on a tall panel as
	// on a short one instead of stretching into hairs.
	float aspect = 1.0;
	vec2 dpx = dFdx(p);
	vec2 dpy = dFdy(p);
	float det = dpx.x * dpy.y - dpx.y * dpy.x;
	if (abs(det) > 1e-9) {
		vec3 dwx = dFdx(v_w);
		vec3 dwy = dFdy(v_w);
		// d(world)/d(p.x) and d(world)/d(p.y): invert the 2x2 d(p)/d(screen)
		vec3 wpx = (dwx * dpy.y - dwy * dpx.y) / det;
		vec3 wpy = (dwy * dpx.x - dwx * dpy.x) / det;
		aspect = clamp(length(wpy) / max(length(wpx), 1e-6), 0.4, 6.0);
	}
	vec2 np = vec2(uv.x * 1.6 + seed, uv.y * aspect * 1.9 - t * 2.1 + seed * 0.7);
	float n1 = fbm(np);
	float n2 = fbm(np * 2.3 + vec2(3.1 - seed, -t * 1.5));
	vec2 look = p;
	look.x += (n1 - 0.5) * 6.0 * (0.25 + uv.y);
	look.y += (n2 - 0.35) * 5.0 * uv.y;                  // sampled lower = carried up
	// The art holds one-texel streaks and speckle (its sparks); magnified they
	// are hairs, so the lookup is a small weighted blur, wider across than up.
	float h = 0.0;
	for (int k = -3; k <= 3; k++) {
		h += frame_heat(o, g, tsz, look + vec2(float(k), 0.0)) * float(4 - abs(k));
	}
	h = (h / 16.0 * 0.82 + (frame_heat(o, g, tsz, look + vec2(0.0, -2.0))
		+ frame_heat(o, g, tsz, look + vec2(0.0, 2.0))) * 0.09) * gain;
	h = max(h - 0.07, 0.0);
	// the rest of what the frame cannot say: licks eaten from above
	h += (n2 - 0.5) * (0.35 + 0.5 * uv.y) + (n1 - 0.5) * 0.25;
	h *= 1.0 - smoothstep(0.78, 1.0, uv.y);              // the top of the quad
	h *= 1.0 - smoothstep(0.7, 1.0, abs(uv.x));          // and its sides
	h = clamp(h, 0.0, 1.0);

	// embers: sparse hot points rising through the dark above the body
	vec2 ep = vec2(uv.x * 7.0 + seed * 3.0, uv.y * 9.0 - t * 1.6 - seed);
	vec2 ec = floor(ep);
	float ev = hash(ec + seed);
	vec2 ef = fract(ep) - 0.5 - (vec2(hash(ec + 3.3), hash(ec + 7.7)) - 0.5) * 0.5;
	float ember = step(0.965, ev) * smoothstep(0.26, 0.05, length(ef))
		* (0.5 + 0.5 * sin(t * 14.0 + ev * 60.0)) * smoothstep(0.1, 0.35, uv.y)
		* (1.0 - smoothstep(0.7, 0.96, uv.y)) * (1.0 - smoothstep(0.7, 1.0, abs(uv.x)));

	// Warm glow round the flame's foot, breathing with the frame's own heat:
	// the nearest this unlit scene comes to a fire lighting its bowl. Zero at the
	// quad's edge, so the quad never shows.
	float lit = frame_heat(o, g, tsz, vec2(16.0, 27.0)) * 0.6
		+ frame_heat(o, g, tsz, vec2(16.0, 20.0)) * 0.4;
	vec2 gd = vec2(uv.x, (uv.y - 0.12) * 1.1);
	float halo = pow(max(1.0 - length(gd), 0.0), 2.2) * clamp(lit * 1.4, 0.0, 1.0);
	if (h <= 0.003 && ember <= 0.01 && halo <= 0.004) {
		discard;
	}
	vec3 c_tip = vec3(0.42, 0.05, 0.015);
	vec3 c_body = vec3(1.0, 0.30, 0.04);
	vec3 c_hot = vec3(1.0, 0.62, 0.16);
	vec3 c_core = vec3(1.0, 0.93, 0.72);
	vec3 col = mix(c_tip, c_body, smoothstep(0.0, 0.32, h));
	col = mix(col, c_hot, smoothstep(0.32, 0.78, h));
	col = mix(col, c_core, smoothstep(0.9, 1.12, h));
	float em = mix(0.7, hdr, smoothstep(0.6, 1.0, h));
	float a = smoothstep(0.0, 0.28, h);
	vec3 rgb = col * em * a;
	float al = a * (0.35 + 0.45 * (1.0 - h));
	// embers add light only
	rgb += vec3(1.0, 0.55, 0.15) * 3.0 * ember;
	rgb += vec3(1.0, 0.36, 0.08) * halo * 0.55;
	al = max(al, ember * 0.6);
	ALBEDO = rgb;
	ALPHA = al;
}
