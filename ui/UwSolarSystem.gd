extends RefCounted
#
# OURS (Ascension edition only): THE UNDISCOVERED WORLDS SOLAR SYSTEM.
#
# D3DPopTBUW.exe had no campaign map: its menu 0 offers Single Level, which
# opens a plain list of the twelve worlds, every one open from the start
# (docs/formats/menu-system.md §13). The Ascension UW menu 0 adds one row,
# "Single Level (Ascension)", that opens the base campaign's planet-select
# screen (ui/PlanetSelect.gd — its decoded D3D/popTB look or the Ascension 3D
# one, as Settings.planet_screen decides) over a solar system of the twelve
# expansion worlds, and the worlds open IN ORDER: a world is selectable when it
# is won, or when the world before it is (the first always is). Picking one
# starts it exactly as the list's Start does (Main._on_front_end
# "uw_single_level": the same level, the same UW progress file
# campaign_uw.cfg, the same rules) and its end comes back here, to the solar
# system, with the next world open.
#
# Everything in this file is ours; nothing here is decoded. The write-up and
# the layout contact sheet are in docs/ascension/README.md ("Undiscovered
# Worlds solar system").
#
#   LAYOUTS    the twelve worlds' orbits, in plsdata.json's body format (sun
#              first, then the worlds in DESCENDING level order, as plsdata
#              lists the base campaign's — the screen's ring and body states
#              compare body indices, "a higher index is an earlier level")
#   MAPS       the expansion shipped no plstx planet maps, so each world's map
#              is painted from its own level through the minimap's decoded
#              colour rule (ui/MinimapPaint.gd: bigf0 at the cell's altitude
#              and light, the terrain's open-sea row) at one texel a cell and
#              magnified to plstx's 512x512. Held against the base game's
#              shipped plstx (same geography, no texture grain) by
#              tests/uw_solar_tests.gd.
#   UNLOCKS    selectable() below, over the UW campaign's own `completed` mask
#              (a win from the plain list counts: it is one progress file).

const Campaign = preload("res://sim/Campaign.gd")
const PopWorld = preload("res://sim/World.gd")
const LevelHeader = preload("res://sim/LevelHeader.gd")
const LevelSets = preload("res://sim/LevelSets.gd")
const MinimapPaint = preload("res://ui/MinimapPaint.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")

const COUNT := 12
const FE_PATH := "res://gamedata/uw_frontend.json"

# The candidate layouts (Settings.uw_solar_layout). The contact sheet
# docs/ascension/uw_solar/ (chapters.jpg, layouts.jpg, layouts_topdown.jpg)
# shows all four; "chapters" is the
# default. All four run INWARD, as the base campaign does (its level 1 is the outer
# moon of its outermost system, its last the sun): the expansion starts on the
# system's dark rim and closes on its sun.
#   chapters  GROUPS OF 4, 3, 2, 3: four worlds with three, two, one and two
#             moons on orbits 300 apart (1400 .. 500), a quarter turn apart.
#             Each group is a chapter — its moons outer to inner, then the
#             world itself — and the chapters' lengths vary: a long opening,
#             a shorter second, a brief two-world interlude, a closing three.
#   triads    FOUR GROUPS OF THREE: four worlds with two moons each on orbits
#             300 apart (1400 .. 500), a quarter turn apart. Each group is a
#             chapter: its outer moon, its inner moon, then the world itself.
#   quartets  THREE GROUPS OF FOUR: three worlds with three moons each (1400,
#             1000, 600), a third of a turn apart — the base campaign's own
#             moon-system shape (its levels 1-5, 6-10, 11-15).
#   spiral    TWELVE RINGS: one world per orbit, 1500 in to 400, each a
#             twelfth of a turn on and a little larger.
const LAYOUTS := ["chapters", "triads", "quartets", "spiral"]
const DEFAULT_LAYOUT := "chapters"
const CHAPTERS := [4, 3, 2, 3]             # worlds per group, outermost first
# A group's moon orbits around its world, outer to inner, by moon count.
const MOON_ORBITS := {1: [90.0], 2: [120.0, 65.0], 3: [140.0, 95.0, 50.0]}
const SUN_RADIUS := 150.0                  # plsdata body 0's


# The bodies of `layout`, in plsdata.json's format (+ "level" = the UW world's
# NUMBER 1..12; the sun is level 0, which no campaign ever makes selectable).
static func bodies(layout: String) -> Array:
	var worlds: Array = []                 # [level, radius, parent level (0 = sun), orbit, angle, velocity]
	match layout:
		"quartets":
			for g in range(3):
				var hub := 4 * g + 4
				var ha := 270.0 + 120.0 * g
				worlds.append([hub, 18.0, 0, 1400.0 - 400.0 * g, ha, 0.8])
				for m in range(3):
					# Outer moon first (starting on the far side of its world,
					# so it opens in front of its group): the group closes in.
					worlds.append([4 * g + 1 + m, 10.0 + 2.0 * m, hub, 140.0 - 45.0 * m,
						ha + 120.0 * m, 1.4 + 0.6 * m])
		"spiral":
			for n in range(1, COUNT + 1):
				worlds.append([n, 9.0 + float(n), 0, 1500.0 - 100.0 * (n - 1),
					270.0 - 30.0 * (n - 1), 0.7 + 0.06 * n])
		"triads":
			for g in range(4):
				var hub := 3 * g + 3
				var ha := 270.0 + 90.0 * g
				worlds.append([hub, 18.0, 0, 1400.0 - 300.0 * g, ha, 0.8])
				# The outer moon starts on the far side of its world (so it
				# opens in front of its group), the inner on the sun side.
				worlds.append([3 * g + 1, 11.0, hub, 120.0, ha, 1.5])
				worlds.append([3 * g + 2, 13.0, hub, 65.0, ha + 180.0, 2.3])
		_:                                 # "chapters"
			var first := 1
			for g in range(CHAPTERS.size()):
				var k: int = CHAPTERS[g] - 1   # moons; the group's last world is its hub
				var hub: int = first + k
				var ha := 270.0 + 90.0 * g
				worlds.append([hub, 18.0, 0, 1400.0 - 300.0 * g, ha, 0.8])
				var orbits: Array = MOON_ORBITS[k]
				for m in range(k):
					# Outer moon first, starting on the far side of its world
					# (so it opens in front of its group); the rest spread round.
					worlds.append([first + m, 10.0 + 1.5 * m, hub, orbits[m],
						ha + 360.0 * m / k, 1.4 + 0.5 * m])
				first = hub + 1
	worlds.sort_custom(func(a, b): return int(a[0]) > int(b[0]))
	var index_of := {0: 0}
	for i in range(worlds.size()):
		index_of[int(worlds[i][0])] = i + 1
	var out: Array = [{"index": 0, "radius": SUN_RADIUS, "parent": -1, "orbit": 0.0,
		"angle": 0.0, "velocity": 0.0, "level": 0}]
	for i in range(worlds.size()):
		var w: Array = worlds[i]
		out.append({"index": i + 1, "radius": float(w[1]), "parent": int(index_of[int(w[2])]),
			"orbit": float(w[3]), "angle": fposmod(float(w[4]), 360.0),
			"velocity": float(w[5]), "level": int(w[0])})
	return out


static func layout_or_default(layout: String) -> String:
	return layout if layout in LAYOUTS else DEFAULT_LAYOUT


# --- the worlds -----------------------------------------------------------

# World `n` (1..12) -> its level file, through the UW campaign's own order
# (Campaign.UW_ORDER, from D3DPopTBUW.exe's level-name formatter).
static func map_number(n: int) -> int:
	return 2000 + int(Campaign.UW_ORDER[clampi(n, 1, COUNT) - 1])


static func level_path(n: int) -> String:
	return Campaign.UW_DIR + "levl%d.dat" % map_number(n)


static var _captions := {}


# The caption "%02d : %s" — the Single Level list's own label for world n
# (uw_frontend.json single_level.list, the formatter FUN_004fe7e0's text).
static func caption(n: int) -> String:
	if _captions.is_empty() and FileAccess.file_exists(FE_PATH):
		var d = JSON.parse_string(FileAccess.get_file_as_string(FE_PATH))
		if d is Dictionary:
			for r in (d.get("single_level", {}) as Dictionary).get("list", []):
				_captions[int(r.get("number", 0))] = String(r.get("text", ""))
	return String(_captions.get(n, "%02d" % n))


# --- unlocks --------------------------------------------------------------

# In order, as the base campaign's first fifteen planets open: world n is
# selectable when it is won, or the world before it is won; world 1 always.
static func selectable(campaign, n: int) -> bool:
	if n < 1 or n > COUNT:
		return false
	if n == 1 or campaign == null:
		return n == 1
	return campaign.is_completed(n) or campaign.is_completed(n - 1)


static func completed(campaign, n: int) -> bool:
	return campaign != null and n >= 1 and n <= COUNT and campaign.is_completed(n)


# The world the screen opens on: the first selectable world not yet won, or
# the twelfth once every one is won.
static func frontier(campaign) -> int:
	for n in range(1, COUNT + 1):
		if selectable(campaign, n) and not completed(campaign, n):
			return n
	return COUNT


# The screen's view of the campaign (PlanetSelect calls is_selectable /
# is_completed on it): the in-order rule above over the UW progress file.
class Progress:
	extends RefCounted
	var campaign = null

	func _init(c = null) -> void:
		campaign = c

	# The same rule as selectable() / completed() above (an inner class cannot
	# reach its outer script's static functions); the suite holds them equal.
	func is_completed(n: int) -> bool:
		return campaign != null and n >= 1 and n <= COUNT and campaign.is_completed(n)

	func is_selectable(n: int) -> bool:
		if n < 1 or n > COUNT:
			return false
		return n == 1 or is_completed(n) or is_completed(n - 1)


# --- the planet maps ------------------------------------------------------

static var _maps := {}                     # n -> Image (512x512 RGB8)
static var _themes := {}                   # n -> theme letter


static func theme_of(n: int) -> String:
	if not _themes.has(n):
		var h := LevelHeader.new()
		_themes[n] = h.theme_letter if h.load_header(LevelSets.header_path(level_path(n))) else "0"
	return String(_themes[n])


# World n's map at one texel a cell, rows in grid-y order (plstx's own: the
# shipped plstx is the minimap buffer flipped, row = grid y, no shift), or
# null without the level or the converted bigf0.
static func map_cells(path: String, theme: String) -> Image:
	var w := PopWorld.new()
	if not w.load_level(path) or not MinimapPaint.load_theme(theme):
		return null
	var n: int = PopWorld.SIZE
	var buf := PackedByteArray()
	buf.resize(n * n * 3)
	for y in range(n):
		for x in range(n):
			var idx := MinimapPaint.cell_index(w, x, y, -1, GlobeMesh.OPEN_SEA_ROW)
			var c := MinimapPaint.palette_colour(idx)
			var o := (y * n + x) * 3
			buf[o] = c.r8
			buf[o + 1] = c.g8
			buf[o + 2] = c.b8
	return Image.create_from_data(n, n, false, Image.FORMAT_RGB8, buf)


# Every world's map already built (the screen then opens with no stall).
static func maps_ready() -> bool:
	for n in range(1, COUNT + 1):
		if not _maps.has(n):
			return false
	return true


static func build_all_maps() -> void:
	for n in range(1, COUNT + 1):
		planet_map(n)


# World n's planet map, the size of a shipped plstx (512x512, four texels a
# cell), built once per process.
static func planet_map(n: int) -> Image:
	if _maps.has(n):
		return _maps[n]
	var img := map_cells(level_path(n), theme_of(n))
	if img != null:
		img.resize(512, 512, Image.INTERPOLATE_BILINEAR)
	_maps[n] = img
	return img
