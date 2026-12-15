extends SceneTree
# Reference panels of the ORIGINAL game's units, composed through the real
# element code (UnitAnimation.elements + SpriteAtlas), for building 3D models
# from. Per unit: the stand pose in 8 directions, a walk strip, an action
# strip, and (tribed units) the front stand pose in all four tribe colours.
# Layers follow the engine: class 1 = 2*tribe (the clothing patch, drawn over
# the blue art as stored) plus the selector's profession kit (unit-anim.md
# "Selector record"). Directions: VSTART 0 faces the viewer and successive
# directions turn anticlockwise on screen (2 = faces screen-right, 4 = away).
#   godot --headless --path . --script res://tools/unit_panel_sheet.gd -- <out_dir> [unit [tribe]]
# (tools/unit_panel_sheet.py runs this and lays out the labelled sheet.jpg.)
const SCALE := 8
const PAD := 2
const BG := Color("b4b8be")
# kit = [class, layer_id] per bank, from the anim table's selector
# (animations.json selectors: kit_class, kit_id -> layer id 2*kit_id), [] = none.
const UNITS := {
	"brave": {"tribed": true, "stand": 6, "walk": 5, "action": 13, "kit_stand": [], "kit_action": []},
	"warrior": {"tribed": true, "stand": 6, "walk": 5, "action": 13, "kit_stand": [2, 4], "kit_action": [2, 4]},
	"preacher": {"tribed": true, "stand": 6, "walk": 5, "action": 21, "kit_stand": [3, 2], "kit_action": []},
	"spy": {"tribed": true, "stand": 6, "walk": 5, "action": 17, "kit_stand": [2, 6], "kit_action": [2, 6]},
	"firewarrior": {"tribed": true, "stand": 6, "walk": 5, "action": 7, "kit_stand": [2, 2], "kit_action": []},
	"wildman": {"tribed": false, "stand": 1, "walk": 0, "action": 2, "kit_stand": [], "kit_action": []},
	# the shaman has a bank PER TRIBE (base + tribe, SpriteIds.SHAMAN_*_BANK)
	# instead of a clothing patch: stand 53, run 77, cast (levitate) 65
	"shaman": {"tribed": true, "tribe_banks": true, "stand": 53, "walk": 77, "action": 65, "kit_stand": [], "kit_action": []},
}
# screen compass -> VSTART direction
const DIRS := {"1_front": 0, "2_left": 6, "3_back": 4, "4_right": 2,
	"v_front_left": 7, "v_front_right": 1, "v_back_left": 5, "v_back_right": 3}
const WALK_DIR := 1
const ACTION_DIR := 0

var atlas
var ua
var _tribe_banks := false
var _view_tribe := 0       # the tribe the views and strips are drawn in


func _layers(kit: Array, tribe: int) -> Dictionary:
	var l := {1: 2 * tribe}
	if kit.size() == 2:
		l[kit[0]] = kit[1]
	return l


func _els(bank: int, d: int, f: int, kit: Array, tribe: int) -> Array:
	if _tribe_banks:
		bank += tribe
		tribe = 0
	var widths := func(id): return int(atlas.sprite_size(id).x)
	var out := []
	for e in ua.elements(bank, d, f, widths, _layers(kit, tribe)):
		if e["shadow"]:
			continue
		out.append(e)
	return out


func _bounds(els: Array, r: Rect2i) -> Rect2i:
	for e in els:
		var s: Vector2 = atlas.sprite_size(int(e["sprite"]))
		var er := Rect2i(int(e["x"]), int(e["y"]), int(s.x), int(s.y))
		r = er if r.size == Vector2i.ZERO else r.merge(er)
	return r


func _draw_els(els: Array, canvas: Image, origin: Vector2i) -> void:
	for e in els:
		var img: Image = (atlas.tribe_texture(int(e["sprite"]), 0) as Texture2D).get_image()
		img.convert(Image.FORMAT_RGBA8)
		if e["flip_h"]:
			img.flip_x()
		if e["flip_v"]:
			img.flip_y()
		canvas.blend_rect(img, Rect2i(Vector2i.ZERO, img.get_size()),
			origin + Vector2i(int(e["x"]), int(e["y"])))


func _init() -> void:
	var a := OS.get_cmdline_user_args()
	var out_root: String = a[0] if a.size() > 0 else "/tmp/unit_panels"
	var SpriteAtlas = load("res://render/SpriteAtlas.gd")
	var UnitAnim = load("res://render/UnitAnimation.gd")
	atlas = SpriteAtlas.new()
	atlas.load_atlas()
	ua = UnitAnim.new()
	ua.load_animations()
	var only: String = a[1] if a.size() > 1 else ""
	# optional third argument: draw the views and strips in that tribe (0..3)
	_view_tribe = int(a[2]) if a.size() > 2 else 0
	for unit in UNITS:
		if only != "" and unit != only:
			continue
		_unit(unit, UNITS[unit], out_root + "/" + unit)
	print("UNIT_PANELS ", out_root)
	quit()


func _unit(unit: String, u: Dictionary, dir: String) -> void:
	DirAccess.make_dir_recursive_absolute(dir)
	_tribe_banks = u.get("tribe_banks", false)
	var tribed: bool = u["tribed"]
	var tribes := [0, 1, 2, 3] if tribed else [0]
	# One canvas for every image of the unit: the union of all poses, so the
	# feet anchor and the scale are identical across views and strips.
	var r := Rect2i()
	for t in tribes:
		for d in range(8):
			r = _bounds(_els(u["stand"], d, 0, u["kit_stand"], t), r)
		for f in range(ua.frame_count(u["walk"], WALK_DIR)):
			r = _bounds(_els(u["walk"], WALK_DIR, f, u["kit_stand"], t), r)
		for f in range(ua.frame_count(u["action"], ACTION_DIR)):
			r = _bounds(_els(u["action"], ACTION_DIR, f, u["kit_action"], t), r)
	var w: int = r.size.x + 2 * PAD
	var h: int = r.size.y + 2 * PAD
	var side: int = maxi(w, h)
	var origin := Vector2i(-r.position.x + PAD + (side - w) / 2, -r.position.y + PAD + (side - h) / 2)
	print("UNIT ", unit, " stand bank ", u["stand"], " walk ", u["walk"], " action ", u["action"],
		" bbox ", r, " canvas ", side, " frames walk/action ",
		ua.frame_count(u["walk"], WALK_DIR), "/", ua.frame_count(u["action"], ACTION_DIR))
	for name in DIRS:
		_save(_tile(_els(u["stand"], DIRS[name], 0, u["kit_stand"], _view_tribe), side, origin), dir + "/" + name + ".png")
	var wf := []
	for f in range(ua.frame_count(u["walk"], WALK_DIR)):
		wf.append(_tile(_els(u["walk"], WALK_DIR, f, u["kit_stand"], _view_tribe), side, origin))
	_save(_strip(wf), dir + "/walk_strip.png")
	var af := []
	for f in range(ua.frame_count(u["action"], ACTION_DIR)):
		af.append(_tile(_els(u["action"], ACTION_DIR, f, u["kit_action"], _view_tribe), side, origin))
	_save(_strip(af), dir + "/action_strip.png")
	if tribed:
		var tf := []
		for t in tribes:
			tf.append(_tile(_els(u["stand"], 0, 0, u["kit_stand"], t), side, origin))
		_save(_strip(tf), dir + "/tribes.png")


func _tile(els: Array, side: int, origin: Vector2i) -> Image:
	var img := Image.create(side, side, false, Image.FORMAT_RGBA8)
	img.fill(BG)
	_draw_els(els, img, origin)
	return img


func _strip(tiles: Array) -> Image:
	var s: int = (tiles[0] as Image).get_width()
	var img := Image.create(s * tiles.size(), s, false, Image.FORMAT_RGBA8)
	for i in range(tiles.size()):
		img.blend_rect(tiles[i], Rect2i(0, 0, s, s), Vector2i(i * s, 0))
	return img


func _save(img: Image, path: String) -> void:
	img.resize(img.get_width() * SCALE, img.get_height() * SCALE, Image.INTERPOLATE_NEAREST)
	img.save_png(path)
