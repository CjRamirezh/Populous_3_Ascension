extends Node2D
# Screenshot ui/SidePanel.gd's UNITS ROW with every cell occupied — which no
# shipped campaign level can show, because they all start you with braves and
# a shaman and the other four types have to be TRAINED.
#
#   tools/panel_preview.sh /tmp/row.png 20 [-- --counts 6,4,3,2,1]
#
# It exists for one question: is the row in the engine's order? The row is
# brave, warrior, FIREWARRIOR, preacher, spy (element type bytes 02 03 06 04
# 05, tooltips 762-766, hfx glyphs 666/668/670/672/674) and it used to be
# drawn brave, warrior, preacher, spy, firewarrior, so two cells wore each
# other's art. A test pins the order; this is how a human checks the GLYPHS,
# which no assertion about a name can do.

const SidePanel = preload("res://ui/SidePanel.gd")


func _ready() -> void:
	RenderingServer.set_default_clear_color(Color(0.10, 0.12, 0.16))

	var counts := [6, 4, 3, 2, 1]
	var a := OS.get_cmdline_user_args()
	for i in range(a.size()):
		if a[i] == "--counts" and i + 1 < a.size():
			var parts := a[i + 1].split(",")
			for k in range(mini(parts.size(), counts.size())):
				counts[k] = int(parts[k])

	var scene: PackedScene = load("res://ui/SidePanel.tscn")
	var panel: Control = scene.instantiate()
	add_child(panel)
	# DO NOT call `_rebuild()` here. `_ready` already defers one, so a second
	# immediate rebuild leaves the FIRST minimap wedge connected to
	# `_draw_wedge` while `_wedge` points at the second — and the old node's
	# draw pass then calls `draw_arc` on a Control that is not drawing, which
	# Godot reports as two `ERROR:` lines and an otherwise perfect screenshot.
	# Wait a frame and let the deferred rebuild be the only one.
	await get_tree().process_frame

	var by_id := {}
	for i in range(SidePanel.ROW_UNITS.size()):
		by_id[SidePanel.ROW_UNITS[i]] = counts[i]
	panel.set_follower_counts(by_id)
	var pop := [1 + counts[0], 12]
	var mana_frac := 1.0
	for i in range(a.size()):
		# Instrument self-test for tools/footage_panel.py: pin the two values
		# the reader must recover (--pop cur,limit  --mana 0..1).
		if a[i] == "--pop" and i + 1 < a.size():
			var pp := a[i + 1].split(",")
			pop = [int(pp[0]), int(pp[1])]
		if a[i] == "--mana" and i + 1 < a.size():
			mana_frac = float(a[i + 1])
	panel.set_population_gauge(pop[0], pop[1])
	panel.set_mana(mana_frac)

	# Name every cell under the row, in the engine's order, so the shot is
	# self-describing: a glyph in the wrong cell is only obvious next to the
	# label that says which cell it is.
	var lbl := Label.new()
	lbl.position = Vector2(20.0, 40.0)
	lbl.add_theme_color_override("font_color", Color(1, 1, 1))
	var lines := PackedStringArray()
	for i in range(SidePanel.ROW_UNITS.size()):
		lines.append("cell %d (idx %d, design x %d): %s  subtype %d  count %d"
			% [i, 14 + i, 16 + 16 * i, SidePanel.ROW_UNITS[i],
				SidePanel.ROW_SUBTYPES[i], counts[i]])
	lbl.text = "\n".join(lines)
	add_child(lbl)

	print("PANEL_PREVIEW row=%s subtypes=%s counts=%s"
		% [str(SidePanel.ROW_UNITS), str(SidePanel.ROW_SUBTYPES), str(counts)])
