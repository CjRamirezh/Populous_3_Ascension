extends RefCounted
#
# THE SEA'S PSEUDO-DEPTH AND THE COAST'S SIGNED DISTANCE (OURS, Ascension
# "stylised" water and coast). Nothing like this exists in the original: its
# terrain knows only three states per point (open sea, shore, land —
# GlobeMesh.cell_class_at). The stylised water wants a smooth "how far
# offshore" signal for its shallows gradient and foam band, the stylised coast
# a smooth "how far from the waterline, on which side" signal for its beach,
# wet sand and the visible coastline itself, and the grid has neither, so
# chamfer distances stand in for both.
#
# One texel per grid POINT (the same convention as relief_tex: a vertex at grid
# corner (x, y) reads texel (x, y), and the shader's bilinear fetch at
# (UV + 0.5) / 128 interpolates between points like the rest of the terrain).
# Land is alt > 0 — the integer land test, never a world-space height.
#
#   R  the SEA's distance: min(d, CAP) / CAP * 255, d = cells to the nearest
#      land point, 0 on land. The visible coastline, where the shader's land
#      mask crosses 0.5, sits half-way between a land point and its sea
#      neighbour, i.e. at d = 0.5. (The stylised sea reads only this.)
#   G  the COAST's SIGNED distance from that half-way line, positive at sea:
#      s = d_sea - 0.5 on a sea point, -(d_land - 0.5) on a land point, where
#      d_land is the distance to the nearest SEA point. Clamped to +-CAP and
#      stored as 127.5 + s / CAP * 127.5. Unlike R, which is 0 over every land
#      point, G's bilinear interpolant crosses zero exactly mid-way along each
#      land/sea edge with slope 1 cell per cell, so a contour of it is a smooth
#      coastline that cuts the grid's staircase corners. (Read by the stylised
#      coast under the original and modern seas, whose visible shore is the
#      alt > 0 mid-line.)
#   B  the WATERLINE's signed distance (the stylised sea, and the stylised
#      coast drawn with it), the same encoding as G but measured from the
#      OUTER edge of the walkable shore: the seeds are the WALKABLE points —
#      land, plus every sea-level point with a land point among its eight
#      neighbours (the engine's shore class, GlobeMesh.cell_class_at; people
#      walk there, and the original draws those points from bigf0's LAND row,
#      its one-cell sandy ring). b = d_walk - 0.5 on an open-sea point,
#      -(d_open - 0.5) on a walkable one. Its zero contour therefore lies
#      half-way between the last walkable point and the first open-sea point,
#      which is where the original's ring meets its sea, and — because an
#      open-sea point never shares a quad with a land point — only ever inside
#      a quad whose four corners are all AT sea level: the visible water can
#      never climb a slope, however steep, and a person standing on any
#      walkable point is always drawn on the land side of it.
#
# d is a two-pass CHAMFER distance (steps 1 and sqrt 2), within ~8% of the
# Euclidean distance — ample for a colour ramp, and cheap enough to run in
# GDScript. They are computed on a window padded by PAD (CAP + 1) on every
# side, with wrapped reads, so the torus has no seam: a point's nearest land
# (or sea) within CAP is always inside its window, and the chamfer path to it
# stays inside the box spanned by the two.
#
# Updates follow the world's changed-cell list (Main._drain_terrain_changes):
# an altitude edit can change R and G only within CAP of the edited point, and
# B within CAP + 1 (walkability reads the eight neighbours), so the window is
# the edit's wrap-aware bounding box plus PAD (written) plus PAD again (read).
# A small edit touches ~a thousand points; a change wider than half the map
# just recomputes everything.

const PopWorld = preload("res://sim/World.gd")

const CAP := 8                  # cells; the gradients' full reach
const DIAG := 1.41421356
# Window padding. B's seeds depend on a point's eight neighbours, so an edit
# moves B up to CAP + 1 away, and a window needs one ring more than CAP to
# classify its points' walkability correctly.
const PAD := CAP + 1
const CAV_R := 3                # cavity box radius, points (<= PAD)


# The whole field, as an RGBA8 image (A: the ground's cavity, see _compute).
static func full_image(w: PopWorld) -> Image:
	var n: int = PopWorld.SIZE
	var buf := PackedByteArray()
	buf.resize(n * n * 4)
	var img := Image.create_from_data(n, n, false, Image.FORMAT_RGBA8, buf)
	_compute(w, img, 0, 0, n, n)
	return img


# Refresh the points an altitude change at `cells` can have moved. Returns the
# number of texels rewritten (0 when nothing needed it).
static func update_cells(w: PopWorld, img: Image, cells: PackedInt32Array) -> int:
	if img == null or cells.is_empty():
		return 0
	var n: int = PopWorld.SIZE
	# Wrap-aware bounding box, relative to the first cell.
	@warning_ignore("integer_division")
	var y0: int = cells[0] / n
	var x0: int = cells[0] - y0 * n
	var lo := Vector2i(0, 0)
	var hi := Vector2i(0, 0)
	for i in cells:
		@warning_ignore("integer_division")
		var y: int = i / n
		var x: int = i - y * n
		var dx := PopWorld.wrap_delta(x0, x)
		var dy := PopWorld.wrap_delta(y0, y)
		lo = Vector2i(mini(lo.x, dx), mini(lo.y, dy))
		hi = Vector2i(maxi(hi.x, dx), maxi(hi.y, dy))
	var ox := x0 + lo.x - PAD
	var oy := y0 + lo.y - PAD
	var ow := hi.x - lo.x + 1 + 2 * PAD
	var oh := hi.y - lo.y + 1 + 2 * PAD
	@warning_ignore("integer_division")
	if ow >= n / 2 or oh >= n / 2:
		ox = 0
		oy = 0
		ow = n
		oh = n
	_compute(w, img, ox, oy, mini(ow, n), mini(oh, n))
	return mini(ow, n) * mini(oh, n)


# One chamfer distance transform, in place: every non-zero entry becomes its
# distance to the nearest zero entry (or stays at its seed if none is closer).
static func _chamfer(d: PackedFloat32Array, ww: int, wh: int) -> void:
	# Forward pass: W, NW, N, NE.
	for j in range(wh):
		var row := j * ww
		for i in range(ww):
			var k := row + i
			var v := d[k]
			if v == 0.0:
				continue
			if i > 0:
				v = minf(v, d[k - 1] + 1.0)
			if j > 0:
				var u := k - ww
				v = minf(v, d[u] + 1.0)
				if i > 0:
					v = minf(v, d[u - 1] + DIAG)
				if i < ww - 1:
					v = minf(v, d[u + 1] + DIAG)
			d[k] = v
	# Backward pass: E, SE, S, SW.
	for j in range(wh - 1, -1, -1):
		var row := j * ww
		for i in range(ww - 1, -1, -1):
			var k := row + i
			var v := d[k]
			if v == 0.0:
				continue
			if i < ww - 1:
				v = minf(v, d[k + 1] + 1.0)
			if j < wh - 1:
				var u := k + ww
				v = minf(v, d[u] + 1.0)
				if i < ww - 1:
					v = minf(v, d[u + 1] + DIAG)
				if i > 0:
					v = minf(v, d[u - 1] + DIAG)
			d[k] = v


# All three fields over the output rect (ox, oy, ow, oh) — wrapped — read from
# that rect padded by PAD, written into `img`.
static func _compute(w: PopWorld, img: Image, ox: int, oy: int, ow: int, oh: int) -> void:
	var n: int = PopWorld.SIZE
	var ww := ow + 2 * PAD
	var wh := oh + 2 * PAD
	var big := float(CAP) * 4.0
	var ds := PackedFloat32Array()    # sea points: distance to land
	var dl := PackedFloat32Array()    # land points: distance to sea
	ds.resize(ww * wh)
	dl.resize(ww * wh)
	var alt: PackedInt32Array = w.alt
	for j in range(wh):
		var gy := posmod(oy - PAD + j, n) * n
		var row := j * ww
		for i in range(ww):
			var land: bool = alt[gy + posmod(ox - PAD + i, n)] > 0
			ds[row + i] = 0.0 if land else big
			dl[row + i] = big if land else 0.0
	_chamfer(ds, ww, wh)
	_chamfer(dl, ww, wh)
	# B: walkable points (land, or a sea point with a land 8-neighbour: its
	# chamfer distance to land is exactly 1 or sqrt 2) against open sea. The
	# window's outermost ring cannot see its outside neighbours, so it may be
	# misread; that only moves distances >= PAD - 1 = CAP from the output.
	var dw := PackedFloat32Array()    # open-sea points: distance to walkable
	var do_ := PackedFloat32Array()   # walkable points: distance to open sea
	dw.resize(ww * wh)
	do_.resize(ww * wh)
	for k in range(ww * wh):
		var walk := ds[k] < 1.5
		dw[k] = 0.0 if walk else big
		do_[k] = big if walk else 0.0
	_chamfer(dw, ww, wh)
	_chamfer(do_, ww, wh)
	# A: CAVITY (OURS, Ascension ground shading). The point's altitude against
	# the mean of the 7x7 points around it, 128 + (alt - mean) / 2, so a hollow
	# reads below 128 and a ridge above. Box sums over the padded window
	# (PAD >= CAV_R), separable.
	var rsum := PackedInt32Array()
	rsum.resize(ww * wh)
	for j in range(wh):
		var gy := posmod(oy - PAD + j, n) * n
		for i in range(CAV_R, ww - CAV_R):
			var t := 0
			for d in range(-CAV_R, CAV_R + 1):
				t += alt[gy + posmod(ox - PAD + i + d, n)]
			rsum[j * ww + i] = t
	var cav_area := float((2 * CAV_R + 1) * (2 * CAV_R + 1))
	var cap := float(CAP)
	var scale := 255.0 / cap
	var half := 127.5 / cap
	for j in range(oh):
		var gy := posmod(oy + j, n)
		var row := (j + PAD) * ww + PAD
		for i in range(ow):
			var k := row + i
			var sea_d := ds[k]
			var r := int(roundf(minf(sea_d, cap) * scale))
			# Signed distance from the half-way coastline, + at sea.
			var s := (sea_d - 0.5) if sea_d > 0.0 else -(dl[k] - 0.5)
			var g := int(roundf(127.5 + clampf(s, -cap, cap) * half))
			# The waterline's, from the walkable edge, + at sea.
			var bs := (dw[k] - 0.5) if dw[k] > 0.0 else -(do_[k] - 0.5)
			var b := int(roundf(127.5 + clampf(bs, -cap, cap) * half))
			var box := 0
			for d in range(-CAV_R, CAV_R + 1):
				box += rsum[k + d * ww]
			var here: int = alt[gy * n + posmod(ox + i, n)]
			var a := int(roundf(128.0 + (float(here) - float(box) / cav_area) * 0.5))
			img.set_pixel(posmod(ox + i, n), gy,
				Color8(r, clampi(g, 0, 255), clampi(b, 0, 255), clampi(a, 0, 255)))


# d in cells at grid point (x, y), read back from the image (tests, debug).
static func distance_at(img: Image, x: int, y: int) -> float:
	var n: int = PopWorld.SIZE
	return img.get_pixel(posmod(x, n), posmod(y, n)).r * float(CAP)


# The coast's signed distance (cells, + at sea) at grid point (x, y).
static func coast_at(img: Image, x: int, y: int) -> float:
	var n: int = PopWorld.SIZE
	var g: float = img.get_pixel(posmod(x, n), posmod(y, n)).g * 255.0
	return (g - 127.5) / 127.5 * float(CAP)


# The waterline's signed distance (cells, + at sea) at grid point (x, y): from
# the outer edge of the walkable shore (B).
static func waterline_at(img: Image, x: int, y: int) -> float:
	var n: int = PopWorld.SIZE
	var b: float = img.get_pixel(posmod(x, n), posmod(y, n)).b * 255.0
	return (b - 127.5) / 127.5 * float(CAP)
