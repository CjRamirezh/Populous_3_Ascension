extends Node2D
#
# THE PLACEMENT BEAM - FUN_00474870 (D3DPopTB.exe; popTB.exe 0x475530),
# DECODED 2026-10-15 in docs/formats/ground-markers.md section 9.
#
# It is part of the placement PREVIEW, not an effect: a thin wedge of near-white
# light that comes down from half a screen ABOVE the top edge and fades out in
# mid-air over the ghost. The terrain pass draws it every frame the marker
# drawer recorded a preview vertex, so it stands for exactly as long as a site
# is being chosen, follows the pointer and the camera, has no timer, fade or
# animation of its own, and is gone the frame the plan is placed. A PLACED plan
# carries none (its marker quads are skipped, mask 0x400).
#
# A SCREEN-SPACE overlay: L and R are the preview's projected marker corners
# with the smallest and largest screen x, and everything below is pixels:
#
#   T  = (W/2, -H/2)               half a screen above the top edge, centred
#   A  = L + (T - L)/3             integer division, truncating
#   B  = R + (T - R)/3
#   M  = (A + B)/2
#   C  = T + 3*(M - T)/4           the bright apex
#   M' = M + (C - T)/4             the lower tip
#   edges T->A, T->B, M'->A, M'->B, each cut into 4 equal steps; one triangle
#   (edge point k, edge point k+1, C) per step = 16 triangles
#
# Each triangle is the marker's own textured translucent primitive on BL320
# tile 9 (an alpha-coded tile, table 0x5d2910): AL0 block 2 - the marker
# wash's own near-white - with a 4-bit opacity ramping 0 -> 9.6/15 along u.
# The edge points carry u=0, C carries u=1. So with w the barycentric weight
# toward C,
#   opacity = 0.64 * w,   colour = the wash, CONSTANT:
# transparent along the whole outline, 64% opaque at C.
#
# THE COLOUR IS NOT SHADED (corrected 2026-10-16). The vertices do carry shades
# (0x0c on the edge points, 0x20 at C), and an earlier version of this file
# modulated the wash by lerp(96/255, 1, w). popTB's type-8 handler (0x46cac3)
# hands the poly to rasteriser kind [poly+0x43] = 0x1f, whose span (0x981478)
# computes `ALPHA[texel][dst]` and reads no shade at all: the colour is the AL0
# target everywhere and only the opacity ramps. The shaded version DARKENED the
# sky (a half-opaque dark grey over a bright sky: -15/-21/-28 per channel
# measured over a flat (203,218,235) background) with a thin bright ridge on
# the axis - "a thin bright streak" - where the retail 1.02 frame shows a wide soft
# BRIGHTENING shaft (measured +11..+21 per channel along the axis).
#
# The game draws it through render/PlacementBeam3D.gd, which puts these
# triangles into the 3D pass at the ghost's depth (the engine's item is
# depth-sorted with the ghost's ground, so nearer models and ground cover it)
# and blends them in display space from the frame under them
# (render/placement_beam.gdshader). This node's _draw is the old 2D overlay,
# kept only as the arithmetic's home and for the unit tests.

const PEAK_ALPHA := 0.64            # 9.6/15 - tile 9's opacity at u = 1
# (The vertices' shades 0x0c / 0x20 are NOT applied: see the header.)
const STEPS := 4

# The near-white wash (AL0 block 2); Main swaps in the level theme's colour.
var wash := Color(229.0 / 255.0, 220.0 / 255.0, 214.0 / 255.0)
# L and R in viewport pixels, or empty when there is no preview to draw.
var left := Vector2.ZERO
var right := Vector2.ZERO
var active := false


# The kite's anchor points for a viewport of size (w, h) and extreme corners
# l and r (all in pixels), exactly as the engine computes them: the two thirds
# are integer divisions that truncate toward zero (popTB `idiv 3`; D3D's
# float * 0.33333334 then __ftol agrees to the sub-pixel).
static func anchors(l: Vector2i, r: Vector2i, w: int, h: int) -> Dictionary:
	var t := Vector2i(w / 2, -(h / 2))
	var a := l + _third(t - l)
	var b := r + _third(t - r)
	var m := Vector2i((a.x + b.x) / 2, (a.y + b.y) / 2)
	var c := t + _quarters3(m - t)
	var mp := m + Vector2i((c.x - t.x) / 4, (c.y - t.y) / 4)
	return {"T": t, "A": a, "B": b, "M": m, "C": c, "Mp": mp}


static func _third(v: Vector2i) -> Vector2i:
	return Vector2i(_tdiv(v.x, 3), _tdiv(v.y, 3))


static func _quarters3(v: Vector2i) -> Vector2i:
	return Vector2i(_tdiv(3 * v.x, 4), _tdiv(3 * v.y, 4))


# Division truncating toward zero, as C and the CPU's idiv do (GDScript's `/`
# on ints already truncates; named so the intent survives a port).
static func _tdiv(a: int, b: int) -> int:
	return int(a / b)


# The two vertex colours of every triangle: the wash at alpha 0 on the edge
# points and at PEAK_ALPHA on the apex, the SAME rgb on both (no shade term).
static func vertex_colours(w: Color) -> Array:
	return [Color(w.r, w.g, w.b, 0.0), Color(w.r, w.g, w.b, PEAK_ALPHA)]


# The sixteen triangles, each [P0, P1, C] in pixels: edge point k and k+1 of
# each of the four edges, the fourth step landing exactly on the end point.
static func triangles(anc: Dictionary) -> Array:
	var out: Array = []
	var c: Vector2i = anc["C"]
	var edges := [
		[anc["T"], anc["A"]], [anc["T"], anc["B"]],
		[anc["Mp"], anc["A"]], [anc["Mp"], anc["B"]]]
	for e in edges:
		var s: Vector2i = e[0]
		var d: Vector2i = e[1]
		for k in range(STEPS):
			var p0 := _edge_point(s, d, k)
			var p1 := _edge_point(s, d, k + 1)
			out.append([p0, p1, c])
	return out


static func _edge_point(s: Vector2i, d: Vector2i, k: int) -> Vector2i:
	if k >= STEPS:
		return d
	return s + Vector2i(_tdiv((d.x - s.x) * k, STEPS), _tdiv((d.y - s.y) * k, STEPS))


func set_extremes(l: Vector2, r: Vector2) -> void:
	left = l
	right = r
	active = true
	queue_redraw()


func clear() -> void:
	if active:
		active = false
		queue_redraw()


func _draw() -> void:
	if not active:
		return
	var vp := get_viewport_rect().size
	var anc := anchors(Vector2i(roundi(left.x), roundi(left.y)),
		Vector2i(roundi(right.x), roundi(right.y)), int(vp.x), int(vp.y))
	var vc := vertex_colours(wash)
	var edge_col: Color = vc[0]
	var apex_col: Color = vc[1]
	for tri in triangles(anc):
		draw_polygon(PackedVector2Array([Vector2(tri[0]), Vector2(tri[1]), Vector2(tri[2])]),
			PackedColorArray([edge_col, edge_col, apex_col]))
