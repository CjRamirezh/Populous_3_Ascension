extends RefCounted
#
# CUSTOM SPELLS — ASCENSION rules only (CLAUDE.md rule 5). OURS, not a decode.
#
# A stop-gap until the Ascension side panel exists: the spell page grows a
# page-turn control (ui/SidePanel.gd) that flips to a SECOND page of spells
# which are not in the original game (Meteor, Hurricane, ...). This file is the
# registry those spells plug into and the small charge model they run on.
# Nothing here is reachable under Faithful rules: Main only asks the panel for
# the second page when `Main.rules() == "ascension"` (the campaign's recorded
# rules — a spell is a rule, so it follows the save, not the launch edition).
#
# HOW A SPELL REGISTERS
#
#   const CustomSpells = preload("res://sim/CustomSpells.gd")
#   CustomSpells.register({
#       "id": "meteor",                 # unique, lowercase; becomes Main.click_mode
#       "name": "Meteor",               # tooltip title
#       "icon": "res://ascension/spell_icons/meteor.png",   # optional, see below
#       "cost": 400000,                 # mana units (MAX_MANA = 1,000,000): shown
#                                       # in the tooltip, and the recharge price
#       "charges": 1,                   # charges held at level start (default 1)
#       "cap": 3,                       # sockets / max charges        (default 3)
#       "recharge_turns": 240,          # game turns per new charge    (default 240)
#       "slot": 0,                      # optional page slot, see slot_order()
#       "desc": "Calls a rock from the sky.",   # optional tooltip line
#       "range": 5120,                  # reach in POSITION UNITS (512 a cell), as
#                                       # constant.dat's SP_W_RANGE_*: drawn as the
#                                       # engine's own range ring while armed, and
#                                       # the cast's range test (0 = no ring)
#       "target": "any",                # what the hover mark lights while armed:
#                                       # "any" (every model and person), "building",
#                                       # "person", or "ground" (nothing)
#       "cursor": "res://ascension/spell_cursors/meteor.png",   # optional armed-
#                                       # spell cursor glyph (ui/ActionCursor.gd);
#                                       # falls back to one made from the icon
#   }, func(ctx: Dictionary) -> bool:
#       # ctx = {"main": Main, "gx": int, "gy": int, "id": String, "entry": Dictionary}
#       # Return true if the spell went off (a charge is then spent and the
#       # cursor disarms); false to refuse (nothing is spent, cursor stays armed).
#       return ctx.main.my_meteor_at(ctx.gx, ctx.gy))
#
# WHERE TO CALL register(): add the spell's script to MODULES below. Each listed
# script must expose `static func register() -> void` that calls
# CustomSpells.register(...). Main calls `CustomSpells.load_modules()` once at
# startup (idempotent), so the spell agents never edit Main or the panel.
#
# ICONS: `icon` is a `res://` or absolute path to a PNG, loaded at runtime with
# Image.load_from_file (the importer never runs in CLI builds). The convention
# for supplied art is `res://ascension/spell_icons/<id>.png`, about 24x24 on a
# transparent ground (it is drawn nearest-neighbour inside a 31x43 tile). With
# no `icon`, or a missing file, a placeholder glyph in our own style is drawn
# (placeholder_icon()), so a spell is usable before its art exists.
#
# THE CHARGE MODEL (OURS). The original's spell_charges (sim/SpellCharges.gd)
# is a table of fixed spell ids with decoded costs, caps and a mana income that
# feeds only the human's accumulators; a new id would need that table extended
# and the engine's tile paint, which is the faithful path we must not disturb.
# Custom spells therefore carry a deliberately small model of their own,
# CustomSpells.State: each spell holds `charges` (0..cap), and a countdown of
# `recharge_turns` GAME TURNS (the sim clock, so it is save/replay safe) brings
# a new one until the cap. A cast needs one charge and spends it. `cost` is
# informational (tooltip) and reserved for when a mana price replaces the
# timer; it does NOT touch the player's mana pool.
#
# PAGE LAYOUT. Page 2 reuses the spell page's 17 cell rectangles. slot_order()
# lists them as: the two top cells (the original puts its two dearest spells
# there, which suits Meteor/Hurricane), then the 15 grid cells row by row.
# An entry without "slot" takes the first free cell in that order.

const MODULES: Array = ["res://sim/MeteorSpell.gd", "res://sim/HurricaneCustomSpell.gd",
	"res://sim/ThunderstormCustomSpell.gd", "res://sim/SacrificeCustomSpell.gd",
	"res://sim/ShockwaveCustomSpell.gd", "res://sim/BlizzardCustomSpell.gd"]     # preload paths of spell scripts with `static func register()`

const SLOT_COUNT := 17        # 2 top cells + 5 rows x 3 columns
const DEFAULT_CAP := 3
const DEFAULT_CHARGES := 1
const DEFAULT_RECHARGE_TURNS := 240

# The built-in no-op spell the harness registers (`--spell-page`): exercises
# arming, targeting, charge spend and recharge without doing anything to the world.
const TEST_ID := "test_noop"

static var _entries: Array = []          # registration order
static var _handlers: Dictionary = {}    # id -> Callable
static var _modules_loaded := false


static func clear() -> void:
	_cursor_cache = {}
	_entries = []
	_handlers = {}
	_modules_loaded = false


# Register (or replace, by id) a spell. `handler` may be omitted and supplied
# later with set_handler(). Returns false for an unusable entry.
static func register(entry: Dictionary, handler: Callable = Callable()) -> bool:
	var id := String(entry.get("id", ""))
	if id == "" or id != id.to_lower() or id.contains(" "):
		push_warning("CustomSpells.register: bad id '%s'" % id)
		return false
	var e := {
		"id": id,
		"name": String(entry.get("name", id.capitalize())),
		"icon": String(entry.get("icon", "")),
		"cost": int(entry.get("cost", 0)),
		"charges": int(entry.get("charges", DEFAULT_CHARGES)),
		"cap": maxi(1, int(entry.get("cap", DEFAULT_CAP))),
		"recharge_turns": maxi(1, int(entry.get("recharge_turns", DEFAULT_RECHARGE_TURNS))),
		"slot": int(entry.get("slot", -1)),
		"desc": String(entry.get("desc", "")),
		"range": maxi(0, int(entry.get("range", 0))),
		"target": String(entry.get("target", "any")),
		"cursor": String(entry.get("cursor", "")),
	}
	for i in range(_entries.size()):
		if _entries[i]["id"] == id:
			_entries[i] = e
			if handler.is_valid():
				_handlers[id] = handler
			return true
	_entries.append(e)
	if handler.is_valid():
		_handlers[id] = handler
	return true


static func set_handler(id: String, handler: Callable) -> void:
	_handlers[id] = handler


static func load_modules() -> void:
	if _modules_loaded:
		return
	_modules_loaded = true
	for path in MODULES:
		var s = load(String(path))
		if s != null and s.has_method("register"):
			s.register()


# The harness / test spell. Idempotent.
static func register_test_spell() -> void:
	register({"id": TEST_ID, "name": "Test Spell", "cost": 100000, "charges": 2,
		"cap": 3, "recharge_turns": 60, "slot": 0,
		"desc": "Does nothing. Exercises the second spell page."},
		func(ctx: Dictionary) -> bool:
			print("CUSTOM_SPELL_CAST %s cell=(%d,%d)" % [ctx.id, int(ctx.gx), int(ctx.gy)])
			return true)


# HARNESS ONLY (`--spell-icon-stubs`): no-op Meteor and Hurricane entries with the
# real icon paths, for screenshots of the page before those spells are merged.
# Skips any id already registered, so it is inert once the real spells exist.
static func register_icon_stubs() -> void:
	for id in ["meteor", "hurricane"]:
		if has(id):
			continue
		register({"id": id, "name": id.capitalize(), "cost": 400000, "charges": 2,
			"cap": 3, "recharge_turns": 240,
			"icon": "res://ascension/spell_icons/%s.png" % id},
			func(_ctx: Dictionary) -> bool: return false)


static func entries() -> Array:
	return _entries.duplicate()


static func has(id: String) -> bool:
	return get_entry(id) != null


static func get_entry(id: String):
	for e in _entries:
		if e["id"] == id:
			return e
	return null


# Run an entry's handler. A missing handler is a refusal, not a crash.
static func cast(id: String, main, gx: int, gy: int) -> bool:
	var h = _handlers.get(id)
	var e = get_entry(id)
	if e == null or h == null or not (h as Callable).is_valid():
		return false
	return bool((h as Callable).call({"main": main, "gx": gx, "gy": gy, "id": id, "entry": e}))


# Page-slot assignment: id -> slot index (0..SLOT_COUNT-1). Honours explicit
# "slot" values (first come keeps it), fills the rest in order; spells beyond
# the 17 cells are dropped (no scrolling yet).
static func slot_order(list: Array = []) -> Dictionary:
	var src: Array = list if not list.is_empty() else _entries
	var taken := {}
	var out := {}
	for e in src:
		var s := int(e["slot"])
		if s >= 0 and s < SLOT_COUNT and not taken.has(s):
			taken[s] = true
			out[String(e["id"])] = s
	var next := 0
	for e in src:
		if out.has(String(e["id"])):
			continue
		while taken.has(next):
			next += 1
		if next >= SLOT_COUNT:
			break
		taken[next] = true
		out[String(e["id"])] = next
	return out


# A placeholder tile glyph in our own style: a gold-ringed disc whose hue comes
# from the id, with a four-point spark. 24x24, drawn nearest-neighbour.
static func placeholder_icon(id: String) -> Image:
	var n := 24
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	var hue := float(hash(id) & 0xffff) / 65535.0
	var body := Color.from_hsv(hue, 0.55, 0.62)
	var rim := Color(0.90, 0.74, 0.38)
	var spark := Color(1, 0.96, 0.8)
	var c := (n - 1) * 0.5
	for y in range(n):
		for x in range(n):
			var d := Vector2(x - c, y - c).length()
			if d <= 10.5 and d > 9.0:
				img.set_pixel(x, y, rim)
			elif d <= 9.0:
				img.set_pixel(x, y, body)
	for k in range(-6, 7):
		var a := 1.0 - absf(float(k)) / 7.0
		var col := Color(spark.r, spark.g, spark.b, a)
		img.set_pixel(int(c) + k, int(c), col)
		img.set_pixel(int(c), int(c) + k, col)
	return img


# The engine keeps a spell's glyph as three colour series (resting plum, gold
# "engraved", white lit). Ours is drawn once, in the resting plum
# (tools/ascension/draw_spell_icons.py); the other two are recoloured from it with
# the originals' palettes: gold plates use (191,147,39) with (223,151,115) lights,
# white plates (255,247,187) / (239,199,91) / (255,255,255). state: 1 gold, 2 white.
static func glyph_variant(src: Image, state: int) -> Image:
	var img := src.duplicate() as Image
	if state == 0:
		return img
	var dark := Color8(191, 147, 39) if state == 1 else Color8(255, 247, 187)
	var mid := Color8(223, 151, 115) if state == 1 else Color8(239, 199, 91)
	var hi := Color8(219, 179, 63) if state == 1 else Color8(255, 255, 255)
	for y in range(img.get_height()):
		for x in range(img.get_width()):
			var c := img.get_pixel(x, y)
			if c.a <= 0.0:
				continue
			var lum := c.r + c.g + c.b
			img.set_pixel(x, y, dark if lum < 0.85 else (mid if lum < 1.2 else hi))
	return img


# THE ARMED-SPELL CURSOR GLYPH (ui/ActionCursor.gd draws it where it draws an
# engine spell's, docs/formats/spell-cursors.md). The entry's `cursor` image
# (tools/ascension/draw_spell_cursors.py draws ours, in the engine glyphs' gold),
# else the tile icon recoloured into the gold series, else the placeholder.
static var _cursor_cache := {}


static func cursor_texture(id: String) -> Texture2D:
	if _cursor_cache.has(id):
		return _cursor_cache[id]
	var e = get_entry(id)
	var img: Image = null
	if e != null:
		img = _load_png(String(e.get("cursor", "")))
		if img == null:
			var icon := _load_png(String(e.get("icon", "")))
			img = glyph_variant(icon if icon != null else placeholder_icon(id), 1)
	var tex: Texture2D = ImageTexture.create_from_image(img) if img != null else null
	_cursor_cache[id] = tex
	return tex


static func _load_png(path: String) -> Image:
	if path == "":
		return null
	var p := path  # res:// works from a mounted pack (no globalize)
	if not FileAccess.file_exists(path) and not FileAccess.file_exists(p):
		return null
	var img := Image.load_from_file(p)
	return img if img != null and not img.is_empty() else null


# Does a hovered thing of `kind` ("building", "tree", "head", "person") light up
# while spell `id` is armed? The entry's `target` class decides: "any" lights
# everything (an engine spell's mode 13), "building" buildings only, "person"
# people only, "ground" nothing.
static func target_lights(id: String, kind: String) -> bool:
	var e = get_entry(id)
	var cls := String(e.get("target", "any")) if e != null else "any"
	match cls:
		"any": return true
		"building": return kind == "building"
		"person": return kind == "person"
	return false


# The page-turn arrow: a solid triangle, 9x13, pointing right or left.
static func arrow_icon(right: bool) -> Image:
	var w := 5
	var h := 9
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var col := Color(0.24, 0.15, 0.04)
	for y in range(h):
		var half := (h - 1) * 0.5
		var span := int(round((1.0 - absf(float(y) - half) / half) * float(w - 1)))
		for x in range(span + 1):
			img.set_pixel(x if right else (w - 1 - x), y, col)
	return img


# Per-game charge state. One instance, owned by Main (`custom_spells`).
class State extends RefCounted:
	var charges := {}      # id -> int
	var timers := {}       # id -> turns until the next charge

	func reset() -> void:
		charges.clear()
		timers.clear()

	func ensure(entries: Array) -> void:
		for e in entries:
			var id := String(e["id"])
			if not charges.has(id):
				charges[id] = clampi(int(e["charges"]), 0, int(e["cap"]))
				timers[id] = int(e["recharge_turns"])

	func held(id: String) -> int:
		return int(charges.get(id, 0))

	func can_cast(id: String) -> bool:
		return held(id) > 0

	# Debug menu's Unlimited mana (Main._debug_refill): every entry to its cap.
	func fill_all(entries: Array) -> void:
		ensure(entries)
		for e in entries:
			charges[String(e["id"])] = int(e["cap"])

	func spend(id: String) -> bool:
		if held(id) <= 0:
			return false
		charges[id] = held(id) - 1
		return true

	# One game turn. True when any CHARGE COUNT changed (the panel must then
	# rebuild structurally); the fractional progress is read with frac().
	func turn(entries: Array) -> bool:
		ensure(entries)
		var changed := false
		for e in entries:
			var id := String(e["id"])
			if held(id) >= int(e["cap"]):
				timers[id] = int(e["recharge_turns"])
				continue
			timers[id] = int(timers[id]) - 1
			if int(timers[id]) <= 0:
				charges[id] = held(id) + 1
				timers[id] = int(e["recharge_turns"])
				changed = true
		return changed

	# Progress toward the next charge, 0..1 (1 at the cap).
	func frac(e: Dictionary) -> float:
		var id := String(e["id"])
		if held(id) >= int(e["cap"]):
			return 1.0
		var total := float(e["recharge_turns"])
		return clampf(1.0 - float(timers.get(id, total)) / total, 0.0, 1.0)

	# The row the panel takes: id -> [charges, cap, frac].
	func rows(entries: Array) -> Dictionary:
		ensure(entries)
		var out := {}
		for e in entries:
			out[String(e["id"])] = [held(String(e["id"])), int(e["cap"]), frac(e)]
		return out
