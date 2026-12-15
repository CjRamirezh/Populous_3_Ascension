extends SceneTree
# Writes the OS pointer images OsPointer would install, original vs 4x art, at
# ui scales 1.0 / 1.5 / 2.0, side by side (each enlarged to the same display
# size) into one PNG.
#   godot --headless --path . --script tools/cursor_hd_check.gd -- /tmp/out.png [frame]
const Os = preload("res://ui/OsPointer.gd")


func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var out := String(a[0]) if a.size() > 0 else "/tmp/cursor_hd_check.png"
	var frame := int(a[1]) if a.size() > 1 else 14
	var cell := 280
	var sheet := Image.create(cell * 3, cell * 2, false, Image.FORMAT_RGBA8)
	sheet.fill(Color(0.18, 0.3, 0.12))
	var col := 0
	for sc in [1.0, 1.5, 2.0]:
		for row in 2:
			var img: Image = Os.cursor_image(frame, sc, row == 1)
			print("scale %s %s size %s" % [str(sc), "hd" if row == 1 else "original", str(img.get_size())])
			var k := 8.0 if sc == 1.0 else (6.0 if sc == 1.5 else 4.0)
			var big: Image = img.duplicate()
			big.resize(int(img.get_width() * k), int(img.get_height() * k), Image.INTERPOLATE_NEAREST)
			sheet.blend_rect(big, Rect2i(Vector2i.ZERO, big.get_size()), Vector2i(col * cell + 8, row * cell + 8))
		col += 1
	sheet.save_png(out)
	quit()
