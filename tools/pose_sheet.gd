extends SceneTree
# Contact sheet of stand poses composed through the REAL element code
# (UnitAnimation.elements + SpriteAtlas): 8 directions across; rows are
# brave stand per tribe by recolour (what the game draws), brave stand per
# tribe by clothing PATCH layers (class 1 id 2*tribe; blue base underneath),
# and the shaman stand per tribe. Usage:
#   godot --headless --path . --script res://tools/pose_sheet.gd -- out.png
const SCALE := 4
const CELL := 64

func _init() -> void:
	var out := "/tmp/pose_sheet.png"
	var a := OS.get_cmdline_user_args()
	if a.size() > 0:
		out = a[0]
	var SpriteAtlas = load("res://render/SpriteAtlas.gd")
	var UnitAnim = load("res://render/UnitAnimation.gd")
	var atlas = SpriteAtlas.new()
	atlas.load_atlas()
	var ua = UnitAnim.new()
	ua.load_animations()
	var widths := func(id): return int(atlas.sprite_size(id).x)
	var rows := []
	for t in range(4):
		rows.append([6, t, false])
	for t in range(4):
		rows.append([6, t, true])
	for t in range(4):
		rows.append([53 + t, 0, false])
	var sheet := Image.create(8 * CELL, rows.size() * CELL, false, Image.FORMAT_RGBA8)
	sheet.fill(Color(0.12, 0.12, 0.12, 1))
	for r in range(rows.size()):
		var bank: int = rows[r][0]
		var tribe: int = rows[r][1]
		var patch: bool = rows[r][2]
		var layers := {}
		if patch and tribe > 0:
			layers = {1: 2 * tribe}
		for d in range(8):
			var ox := d * CELL + CELL / 2
			var oy := r * CELL + CELL - 8
			for e in ua.elements(bank, d, 0, widths, layers):
				if e["half_alpha"]:
					continue
				var img: Image = (atlas.tribe_texture(int(e["sprite"]), 0 if patch else tribe) as Texture2D).get_image()
				if e["flip_h"]:
					img.flip_x()
				if e["flip_v"]:
					img.flip_y()
				sheet.blend_rect(img, Rect2i(Vector2i.ZERO, img.get_size()),
					Vector2i(ox + int(e["x"]), oy + int(e["y"])))
	sheet.resize(sheet.get_width() * SCALE, sheet.get_height() * SCALE, Image.INTERPOLATE_NEAREST)
	sheet.save_png(out)
	print("POSE_SHEET ", out)
	quit()
