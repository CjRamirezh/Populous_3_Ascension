extends Node2D
#
# THE HOVER OUTLINE — the pale pulsing rim round a hovered 3D MODEL (a tree, a
# building, a head, the Vault). Decoded 2026-10-14 from popTB.exe, the 1.02
# software build; docs/formats/pointer-and-markers.md "The model hover outline".
# The retail own 1.02 capture is the witness:
# populous_menu_screenshots/v102_popTB/level1_tree_tooltip.png.
#
#   gate   (per frame, FUN_0046edb0 @0x46ef2e..0x46efc7) the outline is armed
#          unless the game is in a non-play state, and it applies to the model
#          whose index is PICK B [0x7b9026] (the model whose projected face held
#          the pointer last frame, FUN_0046af00 @0x46c9xx) when any of:
#            cursor mode 12/13 (followers selected / spell armed) [0x686894],
#            owner == local player, owner == 0xff (trees, heads, the Vault),
#            a vehicle (FUN_00471730 only), the Discovery cloud 6/8 not ours,
#            or an ENEMY BUILDING carrying the attacked bit +0x9c & 0x10.
#   mask   FUN_00476430: the bbox of every projected vertex, min - 8, size
#          (max - min + 0x1b) & ~3, clamped to (screen - 0x11) & ~3; an 8-bit
#          buffer cleared to 0 becomes the render target with a clip window
#          at (8, 8). FUN_004765a0 then draws the three EDGES of every face the
#          model draw emits, in colour 0xff, with the ordinary line routine
#          (popTB 0x515870 — Bresenham; the horizontal/vertical special cases
#          0x515e30/0x515fe0 draw [min, max), the far end excluded).
#   rim    FUN_00476890 (display item 0x16, queued by FUN_00476690 at the
#          model's NEAREST vertex depth + 0x6f9c, so after its own faces):
#          per COLUMN, the topmost and bottommost edge pixel; per ROW, the
#          leftmost and rightmost. Each such extreme gets level v, and the four
#          pixels beyond it, outward along that axis, get v, v-3, v-6, v-9 (the
#          row pass runs second and overwrites the column pass). Interior edges
#          are never drawn — only the silhouette's per-scanline extremes.
#   colour each level L (1..15) blends the frame buffer through AL0 row 32 + L
#          (table 0x869598 = AL0 0x867598 + 32*256): block 2, the near-white
#          (245,223,204), at alpha L/15 — the hover bracket's own colour table.
#   pulse  v = 15 - |t%12 - 2*(t%6)|, 15 -> 9 -> 15 over 12 drawn frames
#          (t = [0x87ff19], D3D [0x897981]) — the bracket's pulse exactly.
#          The thing in [0x8841b8] (the target of an order just given,
#          FUN_00469ce0, 5 turns) draws SOLID on even frames: every level 15.
#
# D3DPopTB.exe 1.02 runs the same gate (0x46e1b6..0x46e22d, 0x472451) and
# queues the same item 0x16 (FUN_004756a0), but its display-list executor
# FUN_004673b0 has NO case 0x16, so the D3D build never draws the rim; instead
# it forces the hovered model's face colour to the flat, unlit diffuse
# 0xffc8c8c8 or 0xffffffff ([0x897987] = (input_turn / 2) & 1, the main loop's blink
# byte; 0x472509). Both builds mark the
# hovered model; only the software build draws this rim.
#
# OURS, named: (a) which model is hovered comes from Main's existing pickers
# (the same ones the help tip uses; their winner is the engine's PICK B, the
# model whose drawn faces hold the pointer, via Main._model_ray_dist); (b) all our
# model triangles count, because our model shader draws both sides; (c) at a
# window taller than 959 px the engine-pixel grid is scaled by
# floor(height / 480) so the rim keeps roughly its 640x480 proportion — the
# Ascension look (Settings.hover_rim_px "scaled", OURS). The engine has no
# resolution term: its rim is plain screen pixels (a 4-pixel falloff, levels
# v..v-9, DECODED above), and the Faithful look ("fixed") draws exactly that at
# every window size; the key is read every draw, so a Look flip is live; (d) it
# is drawn over the 3D view on a canvas layer, so a nearer person standing in
# front of the model does not hide it (the engine's depth sort would); (e) the
# line clip discards pixels instead of re-solving the clipped endpoints; (f)
# the mask is built on the worker pool and shows one frame after the view
# that produced it (only visible while the camera or the model moves).

const GlobeMesh = preload("res://render/GlobeMesh.gd")
const DrawClock = preload("res://sim/DrawClock.gd")
const AL0_BLOCK2 := Color8(245, 223, 204)   # EffectSprites.AL0_TARGETS[2]
const BORDER := 8                           # min - 8, the (8, 8) clip window
const GROW := 0x1b                          # (max - min + 0x1b) & ~3
const SCREEN_MARGIN := 0x11                 # (screen - 0x11) & ~3
const REACH := 4                            # pixels written beyond an extreme
const STEP := 3                             # level drop per pixel beyond the first
const EDGE := 0xff                          # FUN_004765a0's line colour
# FUN_00476890 also flags each finished extreme in its buffer with 0xfe so the
# second pass skips it. This port writes the extremes last, over the outer
# levels, which gives the same pixels with no flag, so the byte has no
# consumer here.

# The levels beyond an extreme, outermost last: v, v-3, v-6, v-9.
const OUT_SUB := [0, STEP, 2 * STEP, 3 * STEP]

var camera: Camera3D = null
var settings = null                # Settings: `hover_rim_px`, read every draw (live)
var target: Node3D = null          # the hovered model's holder node
var solid := false                 # [0x8841b8] on an even frame (not wired yet)
var curve := {}                    # Main's curvature frame (render/model.gdshader)
var ground_world = null            # PopWorld: the drawn ground that can hide the model
var last := {}                     # verification: what the last draw used

var _tex: ImageTexture = null
var _origin := Vector2.ZERO        # where buffer (0, 0) lands, in screen px
var _size := Vector2.ZERO
var _sig := PackedInt32Array()
var _build_us := 0                 # wall time of the last mask rebuild
var _task := -1                    # WorkerThreadPool task building the mask
var _result := {}                  # what it built (written on the worker)
var _built_k := 0                  # screen px per engine px the mask was built at
var _tex_target := 0               # instance id the current texture is of
var _mat: ShaderMaterial = null
static var _tri_cache := {}        # mesh instance id -> PackedVector3Array


static func pulse(frame: int) -> int:
	return 15 - absi(frame % 12 - 2 * (frame % 6))


# The face-emission outcode the model draw tests (FUN_00472a80 @0x473440):
# 2 left of the view, 4 at or right of its width, 0x10 at or below its height.
# There is no "above" bit. A face whose three codes share a bit is not drawn.
static func outcode(x: int, y: int, vw: int, vh: int) -> int:
	var c := 0
	if x < 0:
		c = 2
	elif x >= vw:
		c = 4
	if y >= vh:
		c |= 0x10
	return c


# The 8-bit mask FUN_00476430 sets up and FUN_004765a0 draws into, plus the
# per-row / per-column extremes FUN_00476890 scans for. Buffer coordinates:
# the window (0, 0) of the engine's clip is buffer (8, 8), and the window is
# clipped to [0, w - 8) x [0, h - 8), so plots land in [8, w) x [8, h).
class Mask:
	var w := 0
	var h := 0
	var buf := PackedByteArray()
	var col_lo := PackedInt32Array()
	var col_hi := PackedInt32Array()
	var row_lo := PackedInt32Array()
	var row_hi := PackedInt32Array()
	var plots := 0
	var keep_buf := true               # the 0xff pixels themselves (tests)
	# subs() writes the rim as an R8 image: 0 none, else (sub + 1) * 16.
	var r8 := PackedByteArray()

	func _init(width: int, height: int, with_buf := true) -> void:
		w = maxi(width, 0)
		h = maxi(height, 0)
		keep_buf = with_buf
		if keep_buf:
			buf.resize(w * h)
		col_lo.resize(w)
		col_hi.resize(w)
		row_lo.resize(h)
		row_hi.resize(h)
		col_lo.fill(0x7fffffff)          # "no edge pixel" = lo > hi
		col_hi.fill(-1)
		row_lo.fill(0x7fffffff)
		row_hi.fill(-1)

	# popTB 0x515870 (vtable 0x56eac8 +0x1c), in window coordinates already
	# shifted to the buffer. A vertical edge goes to 0x515fe0 and a horizontal
	# one to 0x515e30, which draw [min, max) — the far end LEFT OUT, a
	# negative length moving the start. Anything else is Bresenham: x-major
	# when 2|dy| < 2|dx| (strict), the error starting at -|major| and stepping
	# the minor axis once it is >= 0; both endpoints plotted.
	func line(x0: int, y0: int, x1: int, y1: int) -> void:
		segs(PackedInt32Array([x0, y0, x1, y1]))

	# Many lines, `s` = x0, y0, x1, y1 per line. This runs per pixel of every
	# edge every frame the camera moves, so the plot is inlined and the arrays
	# are lifted into locals (a packed array held twice copies on write; the
	# member is emptied first so the local is the only holder).
	func segs(s: PackedInt32Array) -> void:
		var cl := col_lo
		var ch := col_hi
		var rl := row_lo
		var rh := row_hi
		var bb := buf
		col_lo = PackedInt32Array()
		col_hi = PackedInt32Array()
		row_lo = PackedInt32Array()
		row_hi = PackedInt32Array()
		buf = PackedByteArray()
		var ww := w
		var hh := h
		var kb := keep_buf
		var np := 0
		for q in range(0, s.size() - 3, 4):
			var x0 := s[q]
			var y0 := s[q + 1]
			var x1 := s[q + 2]
			var y1 := s[q + 3]
			var adx := absi(x1 - x0)
			var ady := absi(y1 - y0)
			var x := x0
			var y := y0
			var sx := 1 if x1 > x0 else -1
			var sy := 1 if y1 > y0 else -1
			var mode := 0                # 0 straight run, 1 x-major, 2 y-major
			var n := 0
			if x1 == x0:
				n = ady
				sx = 0
				sy = 1
				y = mini(y0, y1)
			elif y1 == y0:
				n = adx
				sx = 1
				sy = 0
				x = mini(x0, x1)
			elif 2 * ady < 2 * adx:
				mode = 1
				n = adx + 1
			else:
				mode = 2
				n = ady + 1
			var e := -adx if mode == 1 else -ady
			var a2 := 2 * adx
			var d2 := 2 * ady
			for i in range(n):
				if i > 0:
					if mode == 1:
						e += d2
						if e >= 0:
							y += sy
							e -= a2
						x += sx
					elif mode == 2:
						e += a2
						if e >= 0:
							x += sx
							e -= d2
						y += sy
					else:
						x += sx
						y += sy
				if x < BORDER or y < BORDER or x >= ww or y >= hh:
					continue
				np += 1
				if kb:
					bb[y * ww + x] = EDGE
				if y < cl[x]:
					cl[x] = y
				if y > ch[x]:
					ch[x] = y
				if x < rl[y]:
					rl[y] = x
				if x > rh[y]:
					rh[y] = x
		col_lo = cl
		col_hi = ch
		row_lo = rl
		row_hi = rh
		buf = bb
		plots += np

	# FUN_00476890's two passes, as per-pixel SUBTRACTIONS from v: -1 for
	# nothing, else 0/3/6/9 (the extreme itself and the first pixel beyond it
	# are 0). The column pass first, the row pass over it, then the extremes
	# (the 0xfe marks) at v itself. Writes off the buffer are dropped: rows
	# past h land beyond it in the engine (never composited), and the
	# engine's own margins keep every other write inside — see the header's
	# note on the clamped-width edge case.
	#
	# The result is an R8 image `r8`: 0 = not drawn, else (sub + 1) * 16. The
	# per-pixel array is only built when `want_subs` (the tests read it).
	func subs(want_subs := true) -> PackedInt32Array:
		var ww := w
		var hh := h
		var px := PackedByteArray()
		px.resize(ww * hh)
		px.fill(0)
		var code := PackedByteArray()
		for k in range(REACH):
			code.append((OUT_SUB[k] + 1) * 16)   # 16, 64, 112, 160
		var edge_code: int = code[0]             # the extreme itself: sub 0
		for x in range(ww):
			var b := col_hi[x]
			if b < 0:
				continue
			var t := col_lo[x]
			for k in range(REACH):
				var y := t - 1 - k
				if y >= 0:
					px[y * ww + x] = code[k]
				y = b + 1 + k
				if y < hh:
					px[y * ww + x] = code[k]
		for y in range(hh):
			var r := row_hi[y]
			if r < 0:
				continue
			var l := row_lo[y]
			var base := y * ww
			for k in range(REACH):
				var xl := l - 1 - k
				if xl >= 0:
					px[base + xl] = code[k]
				var xr := r + 1 + k
				if xr < ww:
					px[base + xr] = code[k]
		for x in range(ww):
			if col_hi[x] >= 0:
				px[col_lo[x] * ww + x] = edge_code
				px[col_hi[x] * ww + x] = edge_code
		for y in range(hh):
			if row_hi[y] >= 0:
				px[y * ww + row_lo[y]] = edge_code
				px[y * ww + row_hi[y]] = edge_code
		r8 = px
		var out := PackedInt32Array()
		if want_subs:
			out.resize(ww * hh)
			for i in range(ww * hh):
				out[i] = (px[i] >> 4) - 1 if px[i] > 0 else -1
		return out


# The whole pipeline on already-projected integer screen points (engine
# pixels). `pts` is every vertex; `tris` are index triples of the faces the
# model draw would emit. Returns the mask's screen origin and the per-pixel
# subtractions; {} when there is nothing to draw.
static func build(pts: PackedVector2Array, tris: PackedInt32Array,
		view: Vector2i, screen: Vector2i, want_subs := true) -> Dictionary:
	if pts.is_empty() or tris.is_empty():
		return {}
	var lo := Vector2i(0x0fffffff, 0x0fffffff)
	var hi := Vector2i(-1, -1)
	var ip := PackedInt32Array()
	ip.resize(pts.size() * 2)
	for i in range(pts.size()):
		var x := int(floor(pts[i].x))
		var y := int(floor(pts[i].y))
		ip[2 * i] = x
		ip[2 * i + 1] = y
		lo.x = mini(lo.x, x)
		lo.y = mini(lo.y, y)
		hi.x = maxi(hi.x, x)
		hi.y = maxi(hi.y, y)
	# FUN_00476430: origin min - 8 (never above -8), size (max - min + 0x1b)
	# & ~3, never wider than (screen - 0x11) & ~3.
	var ox := maxi(lo.x - BORDER, -BORDER)
	var oy := maxi(lo.y - BORDER, -BORDER)
	var w := mini((hi.x - lo.x + GROW) & ~3, (screen.x - SCREEN_MARGIN) & ~3)
	var h := mini((hi.y - lo.y + GROW) & ~3, (screen.y - SCREEN_MARGIN) & ~3)
	if w <= BORDER or h <= BORDER:
		return {}
	var m := Mask.new(w, h, false)
	# FUN_004765a0: (a, b), (b, c), (c, a), window = vertex - origin, buffer =
	# window + 8.
	var dx := BORDER - ox
	var dy := BORDER - oy
	var sg := PackedInt32Array()
	for t in range(0, tris.size() - 2, 3):
		var a := tris[t]
		var b := tris[t + 1]
		var c := tris[t + 2]
		var ax := ip[2 * a]
		var ay := ip[2 * a + 1]
		var bx := ip[2 * b]
		var by := ip[2 * b + 1]
		var cx := ip[2 * c]
		var cy := ip[2 * c + 1]
		if outcode(ax, ay, view.x, view.y) & outcode(bx, by, view.x, view.y) \
				& outcode(cx, cy, view.x, view.y) != 0:
			continue
		sg.append_array([ax + dx, ay + dy, bx + dx, by + dy,
			bx + dx, by + dy, cx + dx, cy + dy,
			cx + dx, cy + dy, ax + dx, ay + dy])
	m.segs(sg)
	if m.plots == 0:
		return {}
	# The composite (FUN_00476890's last loop) puts buffer (0, 0) at
	# view (ox - 8, oy - 8): window coordinates were vertex - origin, and the
	# window sat 8 px into the buffer.
	var subs := m.subs(want_subs)
	return {"origin": Vector2i(ox - BORDER, oy - BORDER), "w": w, "h": h,
		"subs": subs, "r8": m.r8, "plots": m.plots}


# The alpha (0..1) a pixel with subtraction `s` gets at pulse level v — the
# AL0 row 32 + level, `level/15` of the way to block 2's near-white.
static func alpha_for(s: int, v: int, solid_frame: bool) -> float:
	if s < 0:
		return 0.0
	var lvl := 15 if solid_frame else v - s
	if lvl <= 0:
		return 0.0
	return float(mini(lvl, 15)) / 15.0


# Every model triangle of `node`, in WORLD space with the per-vertex curvature
# drop applied the way render/model.gdshader applies it: {"verts": unique
# world points, "tris": index triples into them}. Our meshes are unindexed
# (three vertices per triangle), so the cache welds equal positions first —
# each point is projected once, not once per triangle that uses it.
static func world_mesh(node: Node3D, cf: Dictionary) -> Dictionary:
	var verts := PackedVector3Array()
	var tris := PackedInt32Array()
	if node == null or not is_instance_valid(node):
		return {"verts": verts, "tris": tris}
	var k := float(cf.get("k", 0.0))
	var up_view := Vector3.UP
	if k > 0.0:
		var fw: Vector2 = cf.get("fwd_w", Vector2(0, -1))
		up_view = Vector3(float(cf.get("sinp", 0.0)) * fw.x, float(cf.get("cosp", 1.0)),
			float(cf.get("sinp", 0.0)) * fw.y)
	for ch in node.find_children("*", "MeshInstance3D", true, false):
		var mi := ch as MeshInstance3D
		if mi == null or mi.mesh == null or not mi.is_visible_in_tree():
			continue
		var ix: Array = _mesh_indexed(mi.mesh)
		var local: PackedVector3Array = ix[0]
		var base := verts.size()
		var xf := mi.global_transform
		var d0 := _drop(xf.origin, cf) if k > 0.0 else 0.0
		for v in local:
			var p := xf * v
			if k > 0.0:
				p -= (_drop(p, cf) - d0) * up_view
			verts.append(p)
		for i in (ix[1] as PackedInt32Array):
			tris.append(base + i)
	return {"verts": verts, "tris": tris}


static func _drop(w: Vector3, cf: Dictionary) -> float:
	var focus: Vector2 = cf.get("focus", Vector2.ZERO)
	var d := Vector2(w.x, w.z) - focus
	var xv := d.dot(cf.get("right_w", Vector2(1, 0)))
	var zv := float(cf.get("cosp", 1.0)) * d.dot(cf.get("fwd_w", Vector2(0, -1))) \
		- float(cf.get("sinp", 0.0)) * w.y
	return float(cf.get("k", 0.0)) * (xv * xv + zv * zv)


# [unique local points, index triples] for a mesh, welded and cached.
static func _mesh_indexed(mesh: Mesh) -> Array:
	var key := mesh.get_instance_id()
	if _tri_cache.has(key):
		return _tri_cache[key]
	var uniq := PackedVector3Array()
	var tris := PackedInt32Array()
	var seen := {}
	for s in range(mesh.get_surface_count()):
		var arr: Array = mesh.surface_get_arrays(s)
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var order := PackedInt32Array()
		var idx = arr[Mesh.ARRAY_INDEX]
		if idx is PackedInt32Array and (idx as PackedInt32Array).size() > 0:
			order = idx
		else:
			order.resize(verts.size())
			for i in range(verts.size()):
				order[i] = i
		for i in order:
			var p := verts[i]
			if not seen.has(p):
				seen[p] = uniq.size()
				uniq.append(p)
			tris.append(int(seen[p]))
	var out := [uniq, tris]
	_tri_cache[key] = out
	return out


# Which vertices the DRAWN GROUND hides from `eye` (1 = hidden). The rim is a
# screen overlay with no depth test, so a model whose foot is behind a hill
# but whose crown shows (the Vault, feedback, 2026-10-21: "I can briefly see it
# selected from behind the land") would be outlined straight through the
# hill. Picking already lets such a model answer (a hidden model needs base
# AND crown covered), so the rim has to drop the covered FACES itself.
# Cost control: a ray march per vertex is far too slow in script, so points
# are bucketed to OCC_BUCKET_WU and each bucket is marched once, coarsely;
# and when the model's lowest and highest points are both in the clear
# (the common case: a plainly visible hover) nothing else is tested.
const OCC_BUCKET_WU := 0.5
static func hidden_vertices(w, eye: Vector3, verts: PackedVector3Array) -> PackedByteArray:
	var hid := PackedByteArray()
	hid.resize(verts.size())
	if w == null or verts.is_empty() or not GlobeMesh.flat:
		return hid
	var lo := 0
	var hi := 0
	for i in range(1, verts.size()):
		if verts[i].y < verts[lo].y:
			lo = i
		if verts[i].y > verts[hi].y:
			hi = i
	if not GlobeMesh.flat_occluded(w, eye, verts[lo]) \
			and not GlobeMesh.flat_occluded(w, eye, verts[hi]):
		return hid
	var memo := {}
	for i in range(verts.size()):
		var p := verts[i]
		var key := Vector3i(floori(p.x / OCC_BUCKET_WU), floori(p.y / OCC_BUCKET_WU),
			floori(p.z / OCC_BUCKET_WU))
		if not memo.has(key):
			memo[key] = 1 if GlobeMesh.flat_occluded(w, eye, p) else 0
		hid[i] = memo[key]
	return hid


# Screen pixels per engine pixel: Faithful ("fixed") is 1 at any window height
# (the engine's plain screen pixels); Ascension ("scaled", OURS) is 1 up to 959
# rows, then floor(rows / 480).
static func px_scale(rows: int, scaled := true) -> int:
	return maxi(1, rows / 480) if scaled else 1


# The rim's reach on screen: the 4 engine pixels beyond an extreme, times the
# scale above — what the mask build draws at window height `rows`.
static func rim_reach_px(rows: int, scaled: bool) -> int:
	return REACH * px_scale(rows, scaled)


func _ready() -> void:
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	var sh := Shader.new()
	# R = (subtraction + 1) * 16 / 255; 0 where nothing is drawn.
	sh.code = """
shader_type canvas_item;
uniform float level = 15.0;
uniform bool solid_frame = false;
uniform vec3 tint = vec3(1.0);
void fragment() {
	float code = floor(texture(TEXTURE, UV).r * 255.0 / 16.0 + 0.5);
	float lvl = solid_frame ? 15.0 : level - (code - 1.0);
	float a = code > 0.5 ? clamp(lvl, 0.0, 15.0) / 15.0 : 0.0;
	COLOR = vec4(tint, a);
}
"""
	_mat = ShaderMaterial.new()
	_mat.shader = sh
	_mat.set_shader_parameter("tint", Vector3(AL0_BLOCK2.r, AL0_BLOCK2.g, AL0_BLOCK2.b))
	material = _mat


func _process(_delta: float) -> void:
	queue_redraw()


func _build_task(pts: PackedVector2Array, idx: PackedInt32Array, view: Vector2i,
		k: int, tid: int) -> void:
	var t0 := Time.get_ticks_usec()
	var r := build(pts, idx, view, view, false)
	r["k"] = k
	r["target"] = tid
	r["us"] = Time.get_ticks_usec() - t0
	_result = r


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _draw() -> void:
	last = {}
	if camera == null or target == null or not is_instance_valid(target) \
			or not target.is_visible_in_tree():
		# Forget the mask: it was built from a camera pose that is gone, and
		# when the target comes back (it flickers while a hill covers it) the
		# first frame would otherwise draw that stale silhouette.
		_tex = null
		_sig = PackedInt32Array()
		return
	var t_draw := Time.get_ticks_usec()
	var vp := get_viewport().get_visible_rect().size
	var k := px_scale(int(vp.y), settings == null or String(settings.hover_rim_px) == "scaled")
	var view := Vector2i(int(vp.x) / k, int(vp.y) / k)
	var wm := world_mesh(target, curve)
	var wv: PackedVector3Array = wm["verts"]
	var wt: PackedInt32Array = wm["tris"]
	if wv.is_empty():
		return
	var pts := PackedVector2Array()
	pts.resize(wv.size())
	var behind := PackedByteArray()
	behind.resize(wv.size())
	var sig := PackedInt32Array()
	sig.resize(wv.size() * 2)
	for i in range(wv.size()):
		behind[i] = 1 if camera.is_position_behind(wv[i]) else 0
		var sp := camera.unproject_position(wv[i]) / float(k)
		pts[i] = sp
		sig[2 * i] = int(floor(sp.x))
		sig[2 * i + 1] = int(floor(sp.y))
	var covered := hidden_vertices(ground_world, camera.global_position, wv)
	var idx := PackedInt32Array()
	for t in range(0, wt.size() - 2, 3):
		if covered[wt[t]] == 1 and covered[wt[t + 1]] == 1 and covered[wt[t + 2]] == 1:
			continue
		if behind[wt[t]] == 0 and behind[wt[t + 1]] == 0 and behind[wt[t + 2]] == 0:
			idx.append(wt[t])
			idx.append(wt[t + 1])
			idx.append(wt[t + 2])
	# The mask is built in THIS frame, like the engine. It used to be handed to
	# the worker pool and land one or more frames later, and a mask that is
	# drawn from the camera pose of a frame already gone is a silhouette
	# SLIDING OFF its model while the camera pans: over sea, sand and hills
	# beside the building (2026-10-21, the Vault "selected from behind
	# the land" - the footage shows the rim ~100 px left of the tower, on open
	# ground, on the frames where the pan was fastest). Rebuild only when the
	# projected vertices moved; a still view reuses the texture.
	var tid := target.get_instance_id()
	var built_us := -1
	if sig != _sig or tid != _tex_target or k != _built_k:
		_built_k = k           # a live look flip changes the grid: rebuild
		_sig = sig
		_build_task(pts, idx, view, k, tid)
		var r: Dictionary = _result
		built_us = int(r.get("us", 0))
		_build_us = built_us
		if r.has("r8"):
			var w := int(r["w"])
			var h := int(r["h"])
			var img := Image.create_from_data(w, h, false, Image.FORMAT_R8, r["r8"])
			_tex = ImageTexture.create_from_image(img)
			_origin = Vector2(r["origin"]) * float(r["k"])
			_size = Vector2(w, h) * float(r["k"])
		else:
			_tex = null
		_tex_target = tid
	if _tex == null or _tex_target != tid:
		return
	var t := DrawClock.iterations                  # the iteration counter (clocks.md §3)
	var v := pulse(t)
	var solid_frame := solid and (t & 1) == 0
	_mat.set_shader_parameter("level", float(v))
	_mat.set_shader_parameter("solid_frame", solid_frame)
	draw_texture_rect(_tex, Rect2(_origin, _size), false)
	last = {"rect": Rect2(_origin, _size), "level": v, "scale": k,
		"tris": idx.size() / 3, "build_us": _build_us, "rebuilt": built_us >= 0,
		"draw_us": Time.get_ticks_usec() - t_draw}
