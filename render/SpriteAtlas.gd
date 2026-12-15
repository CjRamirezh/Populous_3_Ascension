extends RefCounted
#
# Loads the converted sprite atlas produced by tools/convert_sprites.py.
#
# The PNG is read straight off disk into an ImageTexture rather than via
# load("res://..."), because Godot's import pipeline only runs in the editor —
# a CLI/headless run would fail to resolve an unimported resource.
#
# INDIRECTION LAYER: callers ask for a *logical* sprite id (see SpriteIds).
# Swapping in a higher-resolution sprite set later means changing the manifest
# and this loader, not the game code.

const ATLAS_PNG := "res://gamedata/sprites.png"
const MANIFEST := "res://gamedata/sprites.json"
# The tribe recolour table, measured from the game's own art by
# tools/tribe_sprites.py. See docs/formats/tribe-colours.md.
const TRIBES_JSON := "res://gamedata/tribe_units.json"

var atlas_path := ATLAS_PNG
var manifest_path := MANIFEST
var atlas: ImageTexture
var rects := {}          # int sprite id -> Rect2
var loaded := false

# Tribe recolouring. The blue tribe is the art as stored, so tribe 0 never
# needs a copy; the other three remap the palette's 8-entry blue ramp onto
# their own ramp. Colours rather than indices, because the atlas is a PNG.
var _img: Image                     # the atlas pixels, kept for recolouring
var _recolour := {}                 # tribe -> {int rgb -> int rgb}
var _tribe_tex := {}                # id * 8 + tribe -> ImageTexture
# Tribe 0's AtlasTextures, one per sprite id. A UnitSprite asks for a texture
# for every element on every frame change, and texture_for() mints a fresh
# AtlasTexture each time — for the blue tribe that was a new Resource per
# element per frame for every walker on the map (ObjectDB churn, plus a texture
# swap Sprite3D cannot skip). Nothing mutates the returned texture, so one per
# id draws exactly the same pixels.
var _blue_tex := {}


func load_atlas(p_atlas := "", p_manifest := "") -> bool:
	if p_atlas != "":
		atlas_path = p_atlas
	if p_manifest != "":
		manifest_path = p_manifest
	if not FileAccess.file_exists(atlas_path) or not FileAccess.file_exists(manifest_path):
		push_warning("Atlas missing (%s) — run tools/convert_assets.sh" % atlas_path)
		return false

	var img := Image.load_from_file(atlas_path)
	if img == null:
		push_warning("Could not read " + atlas_path)
		return false
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	_img = img
	atlas = ImageTexture.create_from_image(img)
	_blue_tex.clear()          # they point at the atlas texture just replaced
	_load_tribe_table()

	var f := FileAccess.open(manifest_path, FileAccess.READ)
	if f == null:
		return false
	var parsed = JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("rects"):
		push_warning("Malformed sprite manifest")
		return false

	for k in parsed["rects"]:
		var r = parsed["rects"][k]
		rects[int(k)] = Rect2(r[0], r[1], r[2], r[3])
	loaded = true
	return true


func has_sprite(id: int) -> bool:
	return rects.has(id)


func texture_for(id: int) -> AtlasTexture:
	if not loaded or not rects.has(id):
		return null
	var t := AtlasTexture.new()
	t.atlas = atlas
	t.region = rects[id]
	t.filter_clip = true
	return t


func sprite_size(id: int) -> Vector2:
	return rects[id].size if rects.has(id) else Vector2.ZERO


# --- Tribe colours -----------------------------------------------------------

func has_tribe_colours() -> bool:
	return not _recolour.is_empty()


# One sprite in a tribe's colours. Tribe 0 (blue) is the art as stored, so it
# gets the ordinary AtlasTexture; 1-3 get a small recoloured copy, built once.
#
# LEGACY: the person draw no longer calls this with tribe > 0. The engine
# draws Bullfrog's own clothing patch (class-1 element, layer_id = 2 * tribe)
# in its stored indices — the "63% of the blue still shows" placement problem
# that once justified this ramp remap was a 0-based sprite-id misreading, long
# since fixed (docs/formats/tribe-colours.md). Units select the patch through
# UnitSprite.selection(); the remap stays for the tests that measure it.
func tribe_texture(id: int, tribe: int) -> Texture2D:
	if tribe <= 0 or not _recolour.has(tribe) or not rects.has(id):
		var bt = _blue_tex.get(id)
		if bt == null:
			bt = texture_for(id)
			if bt != null:
				_blue_tex[id] = bt
		return bt
	# An int key: building a "%d:%d" string per element per frame change was
	# measurable at a few hundred units. Tribes are 1..3, so `* 8` is unique.
	var key := id * 8 + tribe
	var cached = _tribe_tex.get(key)
	if cached != null:
		return cached
	var r: Rect2 = rects[id]
	var sub := _img.get_region(Rect2i(int(r.position.x), int(r.position.y),
			int(r.size.x), int(r.size.y)))
	var data := sub.get_data()
	var map: Dictionary = _recolour[tribe]
	var n := data.size()
	var i := 0
	while i < n:
		if data[i + 3] != 0:
			var rgb := (data[i] << 16) | (data[i + 1] << 8) | data[i + 2]
			if map.has(rgb):
				var to: int = map[rgb]
				data[i] = (to >> 16) & 0xFF
				data[i + 1] = (to >> 8) & 0xFF
				data[i + 2] = to & 0xFF
		i += 4
	var out := Image.create_from_data(sub.get_width(), sub.get_height(), false,
			Image.FORMAT_RGBA8, data)
	var tex := ImageTexture.create_from_image(out)
	_tribe_tex[key] = tex
	return tex


func _load_tribe_table() -> void:
	_recolour.clear()
	if not FileAccess.file_exists(TRIBES_JSON):
		return
	var doc = JSON.parse_string(FileAccess.get_file_as_string(TRIBES_JSON))
	if typeof(doc) != TYPE_DICTIONARY or not doc.has("recolour_from_rgb"):
		return
	var from: Array = doc["recolour_from_rgb"]
	var names: Array = doc.get("tribe_order", [])
	var to_all: Dictionary = doc["recolour_to_rgb"]
	for tribe in range(1, names.size()):
		var name: String = names[tribe]
		if not to_all.has(name):
			continue
		var to: Array = to_all[name]
		var m := {}
		for i in range(mini(from.size(), to.size())):
			m[_rgb(from[i])] = _rgb(to[i])
		_recolour[tribe] = m


static func _rgb(c: Array) -> int:
	return (int(c[0]) << 16) | (int(c[1]) << 8) | int(c[2])
