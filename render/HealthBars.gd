extends Node2D
#
# THE HEALTH BARS — the person draw's sibling at 0x468e1c..0x468e87 and its
# painter FUN_00525450 (docs/formats/unit-state-visuals.md, "The health bars").
# While option bit [0x87ca1c] & 8 is set — actions 0x64 / 0x65, bound to the
# APOSTROPHE key (scancode 0x28): press sets it, release clears it (key rows
# 0x5d6238 / 0x5d6244) — every drawn person that is
#
#   a person (+0x2a == 1), owned by the LOCAL player, not WOUNDED (+0x14 &
#   0x1000: the wounded draw its lights instead), not a GHOST (+0x10 & 0x800),
#   and below his maximum (+0x6c > +0x6e, signed)
#
# gets a 6 x 26 bar whose bottom sits 3/4 of his frame above his feet. With the
# 2-D library's exclusive end points (FUN_005166c0(x, y, x+6, y) is a 6-pixel
# line, the hover bracket's own convention):
#
#   Y     = y - (24 * H) / 32        H = the frame's VFRA +3; `cdq/and 0x1f/sar 5`
#   box   = x-3 .. x+2, Y-26 .. Y-1: left column and top row palette 0x9d,
#           right column and bottom row 0x96 (four FUN_005166c0 lines)
#   back  = x-2 .. x+1, Y-25 .. Y-2 in palette 0x9a (FUN_00516890)
#   fill  = WHITE ([0x89c6f4]) over x-2 .. x+1, the bottom trunc(24 * health
#           / max) rows of the back (`neg / cdq / idiv`; max 0 counts as 1)
#
# The engine works in its own screen pixels at 1:1, with NO resolution term.
# (the D3D line primitive FUN_005166c0 takes raw screen pixels, no resolution
# term: overview_d3d.md 6.5.1, commit 75e77a4d), so the bar is 6 x 26 screen
# pixels (its frame 1 px) whatever the window, and only
# its ANCHOR (the point 3/4 of the frame above the feet) follows the drawn
# sprite. DECODED (see above); the Faithful look (Settings.health_bar_px
# "fixed") draws exactly that. Our persons are billboards whose on-screen size
# follows the camera, so the Ascension look ("scaled", OURS, the default for
# the player's own look) scales every pixel quantity by the person's art-px ->
# screen-px factor (HoverBracket.box_for's k), the same choice HoverBracket's
# "scaled" makes. The key is read every draw, so a Look flip applies live.

const HoverBracket = preload("res://render/HoverBracket.gd")
const MinimapPaint = preload("res://ui/MinimapPaint.gd")

const COL_FILL := 0x9a               # `push 0x9a` 0x52549f
const COL_LIT := 0x9d                # top and left, 0x5254ba / 0x5254db
const COL_DARK := 0x96               # bottom and right, 0x5254fc / 0x525520
const FILL_H := 24                   # `lea eax, [ebp + ebp*2] ; shl eax, 3`

var camera: Camera3D = null
var settings = null                  # Settings: `health_bar_px`, read every draw (live)
var bars: Array = []                 # [{"node": UnitSprite, "health", "max"}]


# The gate at 0x468e1c..0x468e5a.
static func shows(on: bool, is_person: bool, owner: int, local: int, wounded: bool,
		ghost: bool, health: int, max_health: int) -> bool:
	return on and is_person and owner == local and not wounded and not ghost \
		and max_health > health


# The geometry in engine screen pixels, every rect [x0, x0+w) x [y0, y0+h).
static func rects(x: int, y: int, h_art: int, health: int, max_health: int) -> Dictionary:
	var t := 24 * h_art
	var yb := y - (t / 32 if t >= 0 else -((-t) / 32))   # signed sar-5 divide: trunc
	var m := max_health if max_health != 0 else 1
	var q := (-FILL_H * health) / m                      # idiv truncates toward zero
	return {
		"box": Rect2i(x - 3, yb - 26, 6, 26),
		"back": Rect2i(x - 2, yb - 25, 4, 24),
		# {x-2, y-1+q, x+2, y-1}: empty when q >= 0 (no health left)
		"fill": Rect2i(x - 2, yb - 1 + q, 4, maxi(0, -q)),
	}


# Screen pixels per engine pixel for the bar: 1 in the Faithful look (the
# engine's plain 6 x 26 box), the sprite's art-px -> screen-px factor in the
# Ascension "scaled" look (unclamped, as the bar always was).
static func bar_px(k: float, scaled: bool) -> float:
	return k if scaled else 1.0


# The bar's rects on screen: the engine geometry (`rects`, anchored on the feet
# at engine pixel (0, 0)) with the ANCHOR offset (24 * H / 32 above the feet)
# following the sprite by k always and every other pixel quantity by bar_px.
# {"box", "back", "fill"} as Rect2; "px" is the frame line thickness.
static func screen_rects(feet: Vector2, k: float, h_art: int, health: int,
		max_health: int, scaled: bool) -> Dictionary:
	var g := rects(0, 0, h_art, health, max_health)
	var s := bar_px(k, scaled)
	var lift := Vector2(0.0, (g["back"] as Rect2i).position.y + 25)   # -(24 H / 32), art px
	var anchor := feet + lift * k
	var R := func(q: Rect2i) -> Rect2:
		return Rect2(anchor + (Vector2(q.position) - lift) * s, Vector2(q.size) * s)
	return {"box": R.call(g["box"]), "back": R.call(g["back"]),
		"fill": R.call(g["fill"]), "px": maxf(1.0, s) if scaled else 1.0}


# Redrawn every frame while there are bars (they ride moving sprites), and once
# more after the last one goes so it is erased — never every frame for nothing.
var _drew_any := true


func _process(_dt: float) -> void:
	if bars.is_empty() and not _drew_any:
		return
	_drew_any = not bars.is_empty()
	queue_redraw()


func _draw() -> void:
	if camera == null:
		return
	for b in bars:
		var n = b.get("node")
		if n == null or not is_instance_valid(n):
			continue
		var bx := HoverBracket.box_for(camera, n)
		if bx.is_empty():
			continue
		var k: float = bx["k"]
		var r: Rect2 = bx["rect"]
		var feet := Vector2(r.position.x + r.size.x * 0.5, r.position.y + r.size.y)
		var scaled := settings == null or String(settings.health_bar_px) == "scaled"
		var g := screen_rects(feet, k, int(n.frame_h), int(b["health"]), int(b["max"]), scaled)
		var box: Rect2 = g["box"]
		var px: float = g["px"]
		var lit := MinimapPaint.palette_colour(COL_LIT)
		var dark := MinimapPaint.palette_colour(COL_DARK)
		draw_rect(Rect2(box.position, Vector2(box.size.x, px)), lit)
		draw_rect(Rect2(box.position, Vector2(px, box.size.y)), lit)
		draw_rect(Rect2(box.position + Vector2(0, box.size.y - px), Vector2(box.size.x, px)), dark)
		draw_rect(Rect2(box.position + Vector2(box.size.x - px, 0), Vector2(px, box.size.y)), dark)
		draw_rect(g["back"], MinimapPaint.palette_colour(COL_FILL))
		var fi: Rect2 = g["fill"]
		if fi.size.y > 0.0:
			draw_rect(fi, Color.WHITE)
