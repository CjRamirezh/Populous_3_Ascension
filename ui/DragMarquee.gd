extends Control

# The drag-select box — NOW ONLY FOR A DRAG THAT STARTS OFF THE WORLD.
#
# A drag pressed on the ground draws the engine's own band ON the ground
# (Main._draw_drag_chalk, sim/DragBand.gd, ground-markers.md section 12) with
# the light beam fed from the band's corners; this screen box is the fallback
# for a press on the sky, where there is no ground to draw on.
#
# OURS — A DELIBERATE DEPARTURE FROM THE ORIGINAL (CLAUDE.md rule 5), for that
# fallback only, behind Settings.sky_marquee (an Ascension row, "Sky drag box";
# Faithful "off" draws no box and selects nothing for a sky press). [2026-10-22: the retail exe's drag is decoded and is NOT a
# screen marquee - mode 9, a camera-aligned ground rectangle selected inside
# command handler 0x4449d0, one of the handlers the search below lists - so the
# negative below is about a SCREEN marquee only.]
# Populous: The Beginning has no SCREEN marquee. That negative was re-verified from
# the INPUT end on 2026-08-18 and is written up in docs/formats/unit-selection.md
# ("How strong is the negative"); the short version is that every one of the 16
# instructions in D3DPopTB.exe that can set `person[+0x7a] bit 0x80` sits inside
# a networked command handler, and no handler takes a screen rectangle.
#
# The playtester asked for drag-select from real play, so we ship it as an improvement and
# say so. The SEMANTICS are the decoded ones (plain replaces, Ctrl accumulates,
# own followers only, shaman excluded) — only the gesture is new. See
# docs/history/DECISIONS.md 2026-08-18.
#
# Drawn on an UNSCALED CanvasLayer: `event.position` arrives in raw viewport
# pixels, and the game UI layer is scaled by `viewport_height / 720`
# (Main._apply_ui_scale). Putting the box on the scaled layer would place it
# correctly at 720p and nowhere else — exactly the class of bug CLAUDE.md
# records for the side panel, which was the identity in every screenshot this
# project had ever taken.

# Tribe blue, matching the feet rings the selection itself draws
# (Main.SELECT_COLOUR, palette entries 216-223).
const FILL := Color(0.16, 0.35, 0.80, 0.18)
const LINE := Color(0.62, 0.78, 1.00, 0.90)
const LINE_WIDTH := 1.0

var box := Rect2()
var active := false


func _ready() -> void:
	# Never eat a click: this is decoration over the world, and the world's
	# own handler is what runs the drag.
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)


func show_box(r: Rect2) -> void:
	box = r
	active = true
	queue_redraw()


func hide_box() -> void:
	if not active:
		return
	active = false
	queue_redraw()


func _draw() -> void:
	if not active or box.size.x <= 0.0 or box.size.y <= 0.0:
		return
	draw_rect(box, FILL, true)
	draw_rect(box, LINE, false, LINE_WIDTH)
