extends Node2D
#
# THE HOVER BRACKET — FUN_00475860, queued as display-list opcode 0x17 for the
# thing under the pointer (docs/formats/pointer-and-markers.md, "The hover
# bracket"). Four L-shaped corner marks round the hovered person's FRAME BOX:
#
#   box     the person draw (FUN_004673b0 @0x4693xx) stores its own frame box
#           in [0x87cac4..0x87caca] when the pointer lies inside it:
#             x0 = anchor_x - w/2, y0 = anchor_y - h, size (w, h)
#           w, h = the frame's VFRA +2/+3, anchor = the feet
#   marks   eight 6-pixel lines, FUN_005166c0(x, y, x+6, y) and so on, from
#           each corner along both edges
#   passes  two; FOUR at full shade 15 (no pulse) when the hovered thing is
#           [0x89bc20] and the drawn-frame counter is even (0x4758a1..0x4758f3).
#           [0x89bc20] is the target of the order just given: the click
#           FUN_004aa8b0 stores PICK A [0x87cac2] (else PICK B [0x87cace]) there
#           with [0x89bc1e] = 5 (0x4aa9c0..0x4aa9d9), and FUN_004b0080, once per
#           DRAWN frame (main loop 0x4a4b0b), counts it down and clears the
#           target at 0 — a five-frame flash (`flash`). Each pass moves
#           the origin -1 and grows the size +2, so a 2 px concentric bracket
#   colour  FUN_00415f70(shade) through AL0 table 0x881000 with the blend flag
#           (`[0x5da074] |= 8`): AL0 tint 2 = block 2, target (245,223,204),
#           alpha shade/15 — translucent near-white
#   pulse   shade = 15 - |t%12 - 2*(t%6)|, 15 -> 9 -> 15 over 12 frames of the
#           drawn-frame counter [0x897981]
#
# THE BOX FOLLOWS THE DRAWN SPRITE, THE MARKS DO NOT (DECODED). The person draw
# stores the frame box it actually blits: the sprite record's +4/+6 (0x4689f4),
# put through FUN_00476090's perspective scale (f = [0x74a350]+0x2a over the
# depth [0x87ca6c], 0x4760b8..0x4760d4) when [0x89c669] & 0x380 asks for it
# (0x468a15). The drawer then lays fixed-size marks round that box: 6-pixel
# lines (FUN_005166c0, no scale term) and passes 1 pixel apart, in the screen
# pixels of whatever resolution the D3D build runs at. So Faithful
# (Settings.hover_bracket "fixed") draws the arms, thickness and pass step in
# plain viewport pixels round the billboard's drawn box. "scaled" is OURS (an
# Ascension row): those pixel quantities scaled by the person's art-px ->
# screen-px factor, keeping the marks' proportion to the sprite at any zoom.
# The frame clock is [0x897981] itself, DrawClock.iterations (as SpellRangeRing
# and HoverOutline read it).

const ARM := 6                       # FUN_005166c0(x, y, x + 6, y)
const PASSES := 2                    # `mov [esp+0x14], 2`
const COLOUR := Color8(245, 223, 204)  # AL0 block 2 (EffectSprites.AL0_TARGETS[2])
const DrawClock = preload("res://sim/DrawClock.gd")

var camera: Camera3D = null
var settings = null                  # Settings: `hover_bracket`, read every draw (live)
var target: Node3D = null            # a UnitSprite (frame_px / frame_h / frame_w)
var flash_target: Node3D = null      # [0x89bc20]
var flash_frames := 0                # [0x89bc1e]
const FLASH_FRAMES := 5              # `mov word [0x89bc1e], 5`


# The click's half (0x4aa9c0): the thing the order was given on.
func flash(node: Node3D) -> void:
	flash_target = node
	flash_frames = FLASH_FRAMES


# FUN_004b0080, once per drawn frame.
func flash_tick() -> void:
	if flash_frames == 0:
		return
	flash_frames -= 1
	if flash_frames <= 0:
		flash_target = null


# [0x74a2fc], the bracket's master gate (FUN_0046e030 0x46e1cd..0x46e21a,
# DECODED 2026-10-24): 1 unless the message box is open or growing
# ([0x89bb81] 2 / 3), input is locked ([0x89c66c] & 0x10), the landscape
# editor is on ([0x89d17c] & 0x20), the info popup is up ([0x895fb1]), window
# 2 (the help / Encyclopaedia window, FUN_00451370(2)) is open, or the UI
# toggle [0x89c669] & 0x20 is set (XORed by a key arm at 0x4ab4cd / 0x4ab4de;
# it also hides the script timer and the tooltip ticker). FUN_00467130 tests it
# at 0x46729f before any bracket is queued.
static func gate_open(box_up: bool, input_locked: bool, popup_up: bool,
		window2: bool, editor := false, ui_toggle := false) -> bool:
	return not (box_up or input_locked or editor or popup_up or window2 or ui_toggle)


# 0x475899..0x4758fb: [passes, shade] for this frame.
static func passes_shade(t: int, is_flash_target: bool) -> Array:
	if is_flash_target and (t & 1) == 0:
		return [4, 15]
	return [PASSES, shade(t)]


# WHO GETS A BRACKET — FUN_00467130 @0x4672c5..0x46731c, DECODED 2026-10-21
# (docs/engine/decodes/knockback_recovery.md §4). The frame-box test picks ONE
# thing under the pointer (`[0x87cac2]`, any owner, the nearest box); the queue
# call FUN_00475730 then runs only if
#   * it is the LOCAL player's (or `+0x10 & 0x20`): a PERSON not standing in a
#     guard tower (FUN_004de610: `+0x0e & 0x80` on a tower cell in state 2)
#     and not aboard (`+0x9f == 0`) — your own people, in EVERY pointer mode;
#   * it is UNOWNED (0xff): a wood pile (type 5 subtype 11) only — a wild man
#     is never bracketed;
#   * it is ANOTHER tribe's: only while `[0x74a33c]` is set, which FUN_0046e030
#     (0x46e19b..0x46e1c6) sets exactly when the pointer mode `[0x89c6e7]` is 12
#     (followers selected) or 13 (a SPELL ARMED), and clears over the popup.
# The whole bracket is also off while `[0x74a2fc]` is clear (`gate_open`). So with Blast armed an enemy brave
# under the pointer IS bracketed; ours only bracketed in the no-tool mode, so
# arming a spell took every bracket away (2026-10-21: "I've selected an
# enemy brave but I don't see the icon around them").
#
# THE WOOD PILE (DECODED 2026-10-23): the frame-box test that fills [0x87cac2]
# runs for every thing with `+0x35 & 0x80` drawn by the sprite arms — the
# person arm and the class-1 SCENERY sprite arm, which ends `jmp 0x4697bb`
# into the same test (0x468c32). Of the sprite scenery only the Wood Pile sets
# that bit (its scenery row +0x15 = 0x94 has 0x80 -> `+0x35 |= 0x80`,
# FUN_004a66c0); plants and rocks are never picked. So a pile under the
# pointer is PICK A, in every pointer mode, and owner 0xff + type 5 sub 0xb
# passes the queue test above.
# `spy_bit` is `+0x10 & 0x20` (0x4672ce): set on every spy at create
# (0x4d25b5, the only constant SET of the bit on a person) — so a spy of ANY
# tribe takes the own-unit rule.
static func allows(owner: int, local: int, is_person: bool, on_tower: bool,
		aboard: bool, enemy_mode: bool, is_pile := false, spy_bit := false) -> bool:
	if is_pile:
		return owner < 0 or owner == 0xff
	if owner == local or spy_bit:
		return is_person and not on_tower and not aboard
	if owner < 0 or owner == 0xff:
		return false                 # a wild man is never bracketed
	return enemy_mode
var last_box := Rect2()              # verification: what the last draw used


# Screen pixels per engine pixel for the marks: 1 in the Faithful look (the
# engine's fixed 6-px lines and 1-px pass step), the sprite's own art-px ->
# screen-px factor (at least 1) in the Ascension "scaled" look.
static func mark_px(k: float, scaled: bool) -> float:
	return maxf(1.0, k) if scaled else 1.0


static func shade(frame: int) -> int:
	return 15 - absi(frame % 12 - 2 * (frame % 6))


# The person's frame box on screen, and the art-px -> screen-px factor, from
# its billboard: anchor at the node origin (the feet), up = the camera's up.
# {} if it cannot be seen.
static func box_for(cam: Camera3D, node: Node3D) -> Dictionary:
	if cam == null or node == null or not is_instance_valid(node):
		return {}
	if not node.is_visible_in_tree():
		return {}
	var h := _num(node, "frame_h")
	var w := _num(node, "frame_w")
	var px := _num(node, "frame_px")
	if h <= 0.0 or w <= 0.0 or px <= 0.0:
		return {}
	var feet := node.global_position
	if cam.is_position_behind(feet):
		return {}
	var up := cam.global_transform.basis.y
	var b := box_from(cam.unproject_position(feet),
		cam.unproject_position(feet + up * (h * px)), w, h)
	if not b.is_empty():
		b["depth"] = cam.global_position.distance_to(feet)
	return b


# A UnitSprite carries its frame as properties; a wood pile's pick anchor
# (Main._spawn_scenery_sprite) carries the hfx sprite's size as metas.
static func _num(node: Node, key: String) -> float:
	var v = node.get(key)
	if v == null and node.has_meta(key):
		v = node.get_meta(key)
	return float(v) if v != null else 0.0


# The box from the feet's screen point s0 and the frame top's s1: the engine's
# `x0 = x - w/2, y0 = y - h` in art pixels, scaled by k = screen px per art px.
static func box_from(s0: Vector2, s1: Vector2, w: float, h: float) -> Dictionary:
	if h <= 0.0:
		return {}
	var k := s0.distance_to(s1) / h
	if k <= 0.0:
		return {}
	return {"rect": Rect2(s0.x - w * k * 0.5, s0.y - h * k, w * k, h * k), "k": k}


func _process(_delta: float) -> void:
	flash_tick()
	queue_redraw()


func _draw() -> void:
	last_box = Rect2()
	var b := box_for(camera, target)
	if b.is_empty():
		return
	var r: Rect2 = b["rect"]
	var k := mark_px(float(b["k"]), settings == null
		or String(settings.hover_bracket) == "scaled")
	last_box = r
	var t := DrawClock.iterations                  # [0x87ff19]: the main-loop iteration counter
	var ps := passes_shade(t, flash_target != null and flash_target == target)
	var col := COLOUR
	col.a = float(int(ps[1])) / 15.0
	var arm := float(ARM) * k
	for i in range(int(ps[0])):
		var x0 := r.position.x - k * i
		var y0 := r.position.y - k * i
		var x1 := x0 + r.size.x + 2.0 * k * i
		var y1 := y0 + r.size.y + 2.0 * k * i
		# Each line is inclusive of both ends in the engine, so 7 px long.
		draw_rect(Rect2(x0, y0, arm + k, k), col)          # top-left
		draw_rect(Rect2(x0, y0 + k, k, arm), col)
		draw_rect(Rect2(x1 - arm, y0, arm + k, k), col)    # top-right
		draw_rect(Rect2(x1, y0 + k, k, arm), col)
		draw_rect(Rect2(x0, y1, arm + k, k), col)          # bottom-left
		draw_rect(Rect2(x0, y1 - arm, k, arm), col)
		draw_rect(Rect2(x1 - arm, y1, arm + k, k), col)    # bottom-right
		draw_rect(Rect2(x1, y1 - arm, k, arm), col)
