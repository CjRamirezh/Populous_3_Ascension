extends Control
#
# THE ENCYCLOPAEDIA — window 2, the help window the "?" button's query mode
# opens (docs/formats/encyclopaedia.md has the whole decode; D3DPopTB.exe
# addresses below, popTB.exe twins in the doc).
#
#   FUN_0045e730  the window's paint: rect, three panes, menu, buttons, scroll
#                 bar, entry text, picture — once per drawn frame
#   FUN_0045d8c0  pane layout; FUN_00523d40 the 16x16 tiled translucent pane
#   FUN_00425400  the markup layout (word wrap); FUN_00426340 its draw, with
#                 link hover; FUN_00426ae0 the link click
#   FUN_0045dcb0  the entry pane's scroll offset and thumb
#   FUN_0045e1e0  the four navigation buttons; FUN_0045e400 the scroll bar
#   FUN_0045ea00  a left press inside the window: links, then buttons
#   FUN_0045ddf0  the entry's picture (kinds 0 and 4 built here, see below)
#   FUN_0045db60  open / close (pause, pointer mode, history)
#   FUN_0045ed10  which topic a query click opens (Main asks `topic_for_*`)
#
# Everything is laid out in the engine's own SCREEN pixels. The one departure
# is `art` (OURS): an integer art scale, max(1, round(MenuStyle.glyph_px)),
# so 1080p draws the window as a 960x540 engine would, twice the size;
# `--gfx preset=faithful` pins menu_scale 1 and with it the original 1:1.
#
# Pure arithmetic is in static functions so tests/run_tests.gd can hold it to
# the oracle fixtures (gamedata/oracle/enc_*.json).

signal sound(id: int)          # Main plays it (106 CONFIRM, the 0x801 mode)
signal close_requested         # the X button: FUN_0045db60(-1)

const PanelChrome = preload("res://ui/PanelChrome.gd")
const MenuStyle = preload("res://ui/MenuStyle.gd")
const DrawClock = preload("res://sim/DrawClock.gd")
const SpriteIds = preload("res://render/SpriteIds.gd")
const ModelIds = preload("res://render/ModelIds.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")
const ModelPane = preload("res://ui/EncyclopaediaModels.gd")
const ExeRules = preload("res://sim/ExeRules.gd")

const DATA_PATH := "res://gamedata/encyclopaedia/encyclopaedia.json"
const ART_DIR := "res://gamedata/encyclopaedia/"
const LANG_PATH := "res://gamedata/lang00.json"

const SND_CONFIRM := 106
const TILE := 16                 # hfx 1462's size: [0x59df14] + 0x2db4 / 0x2db6
const SCROLL_STEP := 7           # FUN_0045ea00: an arrow press moves 7 px of track
const LINE_GAP := 4              # [0x749e64] / [0x749e9c] = 4 before each layout
const PANE_PASSES := 2           # FUN_0045d8c0 draws every pane twice...
const PANE_ALPHA := MenuStyle.D3D_GHOST_ALPHA   # ...each through draw flag 8: 85/255 in D3D
const BODY_FONT := 4             # [0x59be14] = 4 (normal AND <b>: 0x59be18/0x59be1c)
const LINK_FONT := 10            # [0x87cbf8]: an available link (0x4266ee)
const HOVER_FONT := 11           # [0x87cbfc]: the link under the pointer (0x426934)
const BIG_SCREEN := 0x4b000      # FUN_0042bde0: W*H >= 640*480 picks the big set
const BREAK_CHARS := [0x20, 0x2d, 0x2c, 0x2e, 0x3a, 0x3b]   # FUN_00493230, Western
const NAV_ORDER := [0, 1, 3, 2]  # FUN_0045e1e0: button i draws sprite NAV_ORDER[i]
const NAV_BACK := 0
const NAV_FORWARD := 1
const NAV_HOME := 2
const NAV_CLOSE := 3
const EL_UP := 4                 # scroll elements 4..6 carry ids 2, 3, 4 (flag 0x20)
const EL_DOWN := 5
const EL_THUMB := 6
# FUN_0045ddf0's model views (kinds 1, 2, 5, 6; oracle enc_picture).
const PIC_PITCH := 0x74a         # [view+6] = 0x74a: 32 degrees down
const RING_SHAPE := 0x1e         # kind 6: shape 30, the reincarnation pillar
const RING_SCALE := 0x18
const RING_COUNT := 8            # ebx += 0x800 until 0x4000
const TREE_KINDS := 6            # kind 5 id 1: (vrng % 6) + 1 = scenery 1..6

var data := {}
var lang: Array = []
var is_open := false
var topic := 984
var hist := {"arr": [], "pos": 0, "top": 0}
var scroll_pos := 0              # [0x749e10], pixels of track
var scroll_range := 0            # [0x749e14]
var thumb := 0                   # [0x749e18]
var text_h := 0                  # [0x749e0c], the laid-out entry's height in px
var drag_y := 0                  # [0x749e1c], 0 = not dragging
var hovered := -1                # [0x89ce7a]: element under the pointer, -1 none
var art := 1                     # OURS: integer art scale (see the header)
var settings = null
var link_ok: Callable            # (kind: String, arg: int) -> bool, from Main
var atlas = null                 # Main's sprite atlas + unit animations, for
var unit_anim = null             #   the kind-0 (person) pictures
var local_tribe := 0

var _fonts := {}
var _tex := {}
var _plates := {}
var _menu_layout := {}
var _text_layout := {}
var _text_topic := -1
var _geo := {}
var _hover_link := {"menu": -1, "text": -1}
var _link_rects := {"menu": [], "text": []}
var _pic_frame := 0              # [0x59d868]
var _pic_turn := -1              # [0x749ed4]
var _reroll := true              # [0x59d860]: initialised 1; set by a press in the window
var _tree := 0                   # [0x59d86c]: the rolled tree, 0..5
var _vseed := 0x2d1b             # the visual RNG's seed when no vrand is wired (OURS)
var vrand: Callable              # () -> int: the shared visual RNG [0x89bc72], from Main
var models = null                # render/ModelLoader.gd, for kinds 1/2/5/6
var objs_world := 0              # the level's objects world (header +97)
var _model_pane = null           # ui/EncyclopaediaModels.gd
var _models_shown := false
var _models_px := Vector2i.ZERO
var _input_turn := 0             # the 83 ms input turn [0x89d184], ours
var _turn_acc := 0.0
var _mouse := Vector2.ZERO       # in art units
var pinned_mouse := Vector2(-1, -1)   # screen px; set by Main's --help-mouse
var _held := false


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = false
	load_data()


func load_data() -> void:
	if data.is_empty() and FileAccess.file_exists(DATA_PATH):
		var d = JSON.parse_string(FileAccess.get_file_as_string(DATA_PATH))
		if d is Dictionary:
			data = d
	if lang.is_empty() and FileAccess.file_exists(LANG_PATH):
		var l = JSON.parse_string(FileAccess.get_file_as_string(LANG_PATH))
		if l is Dictionary:
			lang = l.get("strings", [])
	if not data.is_empty():
		topic = int(data["topics"]["start"])


func lang_text(id: int) -> String:
	if id < 0 or id >= lang.size():
		return ""
	return String(lang[id])


# ---------------------------------------------------------------------------
# Pure arithmetic (held to the oracle fixtures)
# ---------------------------------------------------------------------------

# FUN_0045e730: the window over the 3D view. W, H the screen, pw the panel's
# width in pixels (FUN_0044bb70, [0x59cd7c]: window 1's width, 0 when hidden).
static func window_rect(w: int, h: int, pw: int) -> Dictionary:
	var avail := w - pw
	var div := 14
	var picture_gap := 20
	if avail < 0x191:
		div = 28
		picture_gap = 10
	var m := int(avail / div)            # C idiv (avail is never negative here)
	return {"x0": pw + m, "y0": m, "w": avail - 2 * m, "h": h - 2 * m,
			"x1": pw + m + avail - 2 * m, "y1": m + h - 2 * m,
			"picture_gap": picture_gap}


# FUN_0045d8c0(x0, y0, x1, y1): the three panes, in whole 16x16 tiles.
# Returns each pane's OUTER rect and tile counts, the inner (text) rects the
# engine keeps at 0x749e30 (menu), 0x749e38 (picture), 0x749e40 (entry text),
# and the scroll bar's x / width / top / track [0x749e20/28/24/2c].
static func panes(x0: int, y0: int, x1: int, y1: int, tw: int, th: int,
		bar_w: int) -> Dictionary:
	var wr := (x1 - x0) - posmod_c(x1 - x0, tw)
	var hr := (y1 - y0) - posmod_c(y1 - y0, th)
	var cols := int(wr / tw)
	var rows := int(hr / th)
	var hc := int(cols / 2)
	var hrw := int(rows / 2)
	var pw := hc * tw
	var ph := hrw * th
	var menu := Rect2i(x0, y0, pw, ph)
	var pic := Rect2i(x0, y0 + hr - ph, pw, ph)
	var text := Rect2i(x0 + wr - pw, y0, pw, hr)
	var inner := func(r: Rect2i) -> Rect2i:
		return Rect2i(r.position.x + tw, r.position.y + th, r.size.x - 2 * tw, r.size.y - 2 * th)
	var ti: Rect2i = inner.call(text)
	return {
		"menu": menu, "menu_tiles": Vector2i(hc, hrw),
		"picture": pic, "picture_tiles": Vector2i(hc, hrw),
		"text": text, "text_tiles": Vector2i(hc, rows),
		"menu_in": inner.call(menu), "picture_in": inner.call(pic), "text_in": ti,
		"bar_x": ti.position.x + ti.size.x + tw, "bar_w": bar_w,
		"bar_y": ti.position.y, "track": ti.size.y,
	}


# C's `%` for a positive divisor: the sign follows the dividend.
static func posmod_c(a: int, b: int) -> int:
	return a - b * int(a / b)


# FUN_0045dcb0: the entry's pixel offset from the scroll position. Uses the
# range LEFT FROM THE LAST FRAME (the thumb is recomputed after the draw).
static func scroll_offset(lines: int, visible_h: int, pos: int, rng: int) -> int:
	if rng == 0:
		return 0
	return int(((lines - visible_h) * pos) / rng)        # signed idiv


# FUN_0045dcb0's tail: [thumb, range]. The thumb exists only when the text is
# taller than the pane; its length is an UNSIGNED 64-bit divide of the low
# dword of visible*track, floored at the two arrow heights.
static func thumb_and_range(lines: int, visible_h: int, track: int,
		arrows_h: int) -> Array:
	var d := lines - visible_h
	if lines == visible_h or d < 0 or lines == 0:
		return [0, 0]
	var prod := (visible_h * track) & 0xffffffff
	var t := int(prod / (lines & 0xffffffff))
	if t < arrows_h:
		t = arrows_h
	return [t, track - t]


# FUN_0045e1e0: the four button rects, a column at the menu pane's right.
# bw0/bh0 = hfx 441's size; each button is 1.5x it with a quarter gap.
static func nav_rects(mx: int, my: int, mw: int, bw0: int, bh0: int) -> Array:
	var bw := bw0 + (bw0 >> 1)
	var bh := bh0 + (bh0 >> 1)
	var x := (mx - (bw >> 2)) - bw + mw
	var y := my + (bh >> 2)
	var out: Array = []
	for i in range(4):
		out.append(Rect2i(x, y, bw, bh))
		y += (bh >> 2) + bh
	return out


# FUN_0045e400: the scroll bar's three elements. The arrows RIDE THE THUMB: the
# up arrow sits at the thumb's top, the down arrow at its bottom, and the body
# between them is the drag handle.
static func scroll_rects(bx: int, by: int, bw: int, pos: int, t: int,
		up_h: int, down_h: int) -> Array:
	var up := Rect2i(bx, pos + by, bw, up_h)
	var dn_y := (pos - down_h) + by + t
	var down := Rect2i(bx, dn_y, bw, down_h)
	var body_y := by + up_h + pos
	var body := Rect2i(bx, body_y, bw, dn_y - body_y)
	return [up, down, body]


# The topic history, a 64-entry stack of (topic - 983) at 0x749ec0:
# {arr, pos [1], top [2]}, cap [3] = 64.
# FUN_00425140: push (a link, Home, a query) — shift the bottom off when full.
static func hist_push(h: Dictionary, v: int, cap: int) -> void:
	var arr: Array = _hist_arr(h, cap)
	if int(h["pos"]) == cap:
		_hist_shift(arr, cap)
		h["pos"] = int(h["pos"]) - 1
	arr[int(h["pos"])] = v
	h["pos"] = int(h["pos"]) + 1
	h["top"] = h["pos"]


# The array is cap entries plus ONE hidden slot: with pos == cap (a full
# stack), Back's store writes arr[cap] — past the engine's 64-entry block —
# and a later Forward reads it back. Ours keeps that slot so the walk matches.
static func _hist_arr(h: Dictionary, cap: int) -> Array:
	var arr: Array = h["arr"]
	while arr.size() < cap + 1:
		arr.append(0)
	return arr


# memcpy(arr, arr + 1, (cap - 1) * 4): entries 1..cap-1 move down one; the
# last real slot keeps its value and the overrun slot is untouched.
static func _hist_shift(arr: Array, cap: int) -> void:
	for i in range(cap - 1):
		arr[i] = arr[i + 1]


# FUN_00425180: Back first stores the current topic at pos WITHOUT advancing
# (shifting the stack down if pos is the last slot, and not moving pos).
static func hist_store(h: Dictionary, v: int, cap: int) -> void:
	var arr: Array = _hist_arr(h, cap)
	if cap - int(h["pos"]) == 1:
		_hist_shift(arr, cap)
	arr[int(h["pos"])] = v


# FUN_004251e0: Back. -1 at the bottom.
static func hist_back(h: Dictionary) -> int:
	if int(h["pos"]) != 0:
		h["pos"] = int(h["pos"]) - 1
		return int((h["arr"] as Array)[int(h["pos"])])
	return -1


# FUN_004251c0: Forward (unsigned compare). -1 at the top.
static func hist_forward(h: Dictionary) -> int:
	if int(h["pos"]) < int(h["top"]):
		h["pos"] = int(h["pos"]) + 1
		return int((h["arr"] as Array)[int(h["pos"])])
	return -1


# FUN_00425d60: the markup. Tags are <t> </t> <b> </b> <r> <a n> </a> <i n>;
# anything else is skipped. Returns tokens: {"c": code} for a character, or
# {"tag": name, "n": number}.
static func parse(text: String) -> Array:
	var out: Array = []
	var i := 0
	var n := text.length()
	while i < n:
		var c := text.unicode_at(i)
		if c == 0x3c:              # '<'
			var j := text.find(">", i)
			if j < 0:
				break
			var body := text.substr(i + 1, j - i - 1).strip_edges()
			var parts := body.split(" ", false)
			var name := parts[0] if parts.size() > 0 else ""
			var num := int(parts[1]) if parts.size() > 1 else 0
			if name in ["t", "/t", "b", "/b", "r", "a", "/a", "i"]:
				out.append({"tag": name, "n": num})
			i = j + 1
			continue
		out.append({"c": c})
		i += 1
	return out


# FUN_00425400: lay the markup out in `width` px. `fm` measures: an object
# with glyph_w(font, code), glyph_h(font, code), image_w(n), image_h(n), and
# the title/body font ids. Lines: {h, segs: [{x, font, link, text|img}]}.
# Height = sum of line heights + gap between lines (the engine's [+8]).
static func layout(text: String, width: int, gap: int, fm) -> Dictionary:
	var toks := parse(text)
	var body: int = fm.body_font
	var font := body
	var link := -1
	var lines: Array = []
	var chars: Array = []          # this line: {c|img, font, link, w}
	var start_font := font         # the font when the line began ('A' sets its height)
	var x := 0
	var last_break := -1           # chars index just after a breakable space
	var k := 0
	while k < toks.size():
		var t: Dictionary = toks[k]
		k += 1
		if t.has("tag"):
			match String(t["tag"]):
				"t":
					font = fm.title_font
				"b", "/t", "/b":
					font = body
				"a":
					link = int(t["n"])
				"/a":
					link = -1
				"r":
					lines.append(_line(chars, start_font, fm))
					chars = []
					x = 0
					last_break = -1
					start_font = font
				"i":
					var iw: int = fm.image_w(int(t["n"]))
					if x + iw > width and not chars.is_empty():
						lines.append(_line(chars, start_font, fm))
						chars = []
						x = 0
						last_break = -1
						start_font = font
					chars.append({"img": int(t["n"]), "font": font, "link": link, "w": iw})
					x += iw
			continue
		var c := int(t["c"])
		var cw: int = fm.glyph_w(font, c)
		chars.append({"c": c, "font": font, "link": link, "w": cw})
		x += cw
		# A break point AFTER any of " -,.:;" (FUN_00493230; FUN_004932e0 is
		# always true for the Western languages).
		if c in BREAK_CHARS:
			last_break = chars.size()
		# Overflow: cut at the last break — unless the overflowing char IS the
		# break, which hangs past the edge (`local_1c == local_18` skips the cut).
		if x > width and chars.size() > 1 and last_break != chars.size():
			var cut := last_break if last_break > 0 and last_break < chars.size() \
				else chars.size() - 1
			lines.append(_line(chars.slice(0, cut), start_font, fm))
			chars = chars.slice(cut)
			start_font = font
			last_break = -1
			x = 0
			for ch in chars:
				x += int(ch["w"])
	lines.append(_line(chars, start_font, fm))
	var total := 0
	for i in range(lines.size()):
		total += int(lines[i]["h"])
		if i > 0:
			total += gap
	return {"lines": lines, "height": total}


# One laid-out line: runs of one font + link become segments; its height is the
# start font's 'A' raised by every glyph and image on it.
static func _line(cs: Array, start_font: int, fm) -> Dictionary:
	var h: int = fm.glyph_h(start_font, 0x41)
	var segs: Array = []
	var x := 0
	var s = null
	for ch in cs:
		if ch.has("img"):
			h = maxi(h, int(fm.image_h(int(ch["img"]))))
			segs.append({"x": x, "img": int(ch["img"]), "link": int(ch["link"]),
				"font": int(ch["font"]), "w": int(ch["w"])})
			s = null
		else:
			h = maxi(h, int(fm.glyph_h(int(ch["font"]), int(ch["c"]))))
			if s == null or int(s["font"]) != int(ch["font"]) or int(s["link"]) != int(ch["link"]):
				s = {"x": x, "font": int(ch["font"]), "link": int(ch["link"]),
					"text": "", "w": 0}
				segs.append(s)
			s["text"] = String(s["text"]) + String.chr(int(ch["c"]))
			s["w"] = int(s["w"]) + int(ch["w"])
		x += int(ch["w"])
	return {"h": h, "segs": segs, "w": x}


# FUN_0045ed10's thing arms, as data. Person by subtype, building by subtype,
# vehicle by its air bit, scenery by kind; -1 = "keep the current topic".
func topic_for_person(subtype: int) -> int:
	var t: Array = data.get("query", {}).get("person", [])
	return int(t[subtype]) if subtype >= 0 and subtype < t.size() else -1


func topic_for_building(subtype: int) -> int:
	var t: Array = data.get("query", {}).get("building", [])
	return int(t[subtype]) if subtype >= 0 and subtype < t.size() else -1


func topic_for_vehicle(model: int) -> int:
	var air: Array = data.get("vehicles_air", [])
	var q: Dictionary = data.get("query", {})
	if model < 0 or model >= air.size():
		return -1
	return int(q["balloon"]) if bool(air[model]) else int(q["boat"])


func topic_for(name: String) -> int:
	return int(data.get("query", {}).get(name, -1))


# The panel half of FUN_0045ed10: the HOVERED gadget's +0x6f, or 1046 when it
# carries 0, or -1 (keep the current topic) when the pointer is over the panel
# but over no gadget. `design` is the point in window 1's 640x480 design units.
# The hovered gadget is the window manager's LAST hit: window 1 first, walked
# head-first (reverse array order, so the lowest index wins inside it), then
# the open tab page (`page_window`: 2 spells, 7 the second spell page, 3
# buildings, 4 people), whose gadgets therefore win where they overlap window
# 1's. Every page tile carries the page's entry (1055 / 1060 / 1054 / 1056);
# the gaps between tiles have no gadget of the page, so there the window-1
# element under the pointer answers (element 21's band down to y 213 and the
# right-hand strip, both entry 0 -> 1046) or nothing does. DECODED from the
# page templates (tools/convert_encyclopaedia.py `pages`, the window array
# 0x5cd080). `network` picks gems 6-8 over 9-11 (flags bit 1 / bit 0) and the
# spell page's network layout.
func topic_for_panel(design: Vector2, network: bool, page_window: int) -> int:
	var cp := int(data.get("topics", {}).get("control_panel", 1046))
	var best := -1
	for e in data.get("panel", []):
		var flags := int(e["flags"])
		if (flags & 2) != 0 and not network:
			continue
		if (flags & 1) != 0 and network:
			continue
		if _in_hit(e["hit"], design, Vector2.ZERO):
			best = int(e["entry"])
			break                       # lowest index = the last one hit
	var pg: Dictionary = (data.get("pages", {}) as Dictionary).get(str(page_window), {})
	if not pg.is_empty():
		var at := Vector2(float(pg["at"][0]), float(pg["at"][1]))
		for e in pg["network" if network else "elements"]:
			if _in_hit(e["hit"], design, at):
				best = int(e["entry"])
				break
	if best < 0:
		return -1                       # over the panel, over no gadget: keep
	if best == 0:
		return cp
	return best


static func _in_hit(r: Array, p: Vector2, at: Vector2) -> bool:
	var x := at.x + float(r[0])
	var y := at.y + float(r[1])
	return p.x >= x and p.x < x + float(r[2]) and p.y >= y and p.y < y + float(r[3])


# ---------------------------------------------------------------------------
# State changes (FUN_0045db60, FUN_0045ed10's tail, FUN_0045ea00)
# ---------------------------------------------------------------------------

func open_at(new_topic: int) -> void:
	is_open = true
	visible = true
	set_topic(new_topic)


func close() -> void:
	is_open = false
	visible = false
	drag_y = 0
	hovered = -1
	_drop_models()


# FUN_0045ed10's tail and the link arm: push the CURRENT topic, reset the
# scroll, take the new one, play 106. A negative topic changes nothing (and is
# silent) — a query on plain land reopens the window where it was.
func set_topic(new_topic: int) -> void:
	if new_topic < 0:
		return
	var base := int(data.get("topics", {}).get("first", 983))
	var cap := int(data.get("topics", {}).get("history_cap", 64))
	hist_push(hist, topic - base, cap)
	scroll_pos = 0
	topic = new_topic
	# [0x59d868] (the person picture's frame) is NOT reset here: its only
	# writers are FUN_0045ddf0's own step and wrap (popwrites), so a new
	# topic's animation starts wherever the last one was.
	sound.emit(SND_CONFIRM)
	queue_redraw()


func _link_target(link: int) -> int:
	var ok := true
	for l in data.get("links", []):
		if int(l["link"]) == link:
			ok = link_ok.is_valid() and bool(link_ok.call(String(l["kind"]), int(l["arg"])))
			break
	if not ok:
		link = int(data.get("topics", {}).get("unavailable_link", 74))
	return link


func link_available(link: int) -> bool:
	for l in data.get("links", []):
		if int(l["link"]) == link:
			return link_ok.is_valid() and bool(link_ok.call(String(l["kind"]), int(l["arg"])))
	return true


# A left press at a screen point. True when the window took it (the point is
# inside the window rect), so Main does not re-query.
func press(screen: Vector2) -> bool:
	if not is_open:
		return false
	_mouse = screen / float(art)
	_held = true
	_refresh_geometry()
	var g := _geo
	var win := Rect2(g["x0"], g["y0"], g["w"], g["h"])
	if not win.has_point(_mouse):
		return false
	_update_hover()
	var base := int(data.get("topics", {}).get("first", 983))
	for pane in ["menu", "text"]:
		var l := int(_hover_link[pane])
		if l >= 0:
			_hover_link[pane] = -1
			var target := _link_target(l)
			set_topic(target + base)
			_reroll = true               # 0x45ea4e / 0x45eaa7
			return true
	if hovered >= 0:
		sound.emit(SND_CONFIRM)
		var cap := int(data.get("topics", {}).get("history_cap", 64))
		match hovered:
			NAV_BACK:
				hist_store(hist, topic - base, cap)
				var v := hist_back(hist)
				if v != -1:
					topic = v + base
			NAV_FORWARD:
				var v := hist_forward(hist)
				if v != -1:
					topic = v + base
			NAV_HOME:
				hist_push(hist, topic - base, cap)
				topic = int(data.get("topics", {}).get("start", 984))
				scroll_pos = 0
			NAV_CLOSE:
				close_requested.emit()
		if hovered <= NAV_CLOSE:
			_reroll = true               # 0x45ebec: every nav button, not the scroll bar
		match hovered:
			EL_UP:
				scroll_pos = maxi(scroll_pos - SCROLL_STEP, 0)
			EL_DOWN:
				scroll_pos = mini(scroll_pos + SCROLL_STEP, scroll_range)
			EL_THUMB:
				drag_y = int(_mouse.y)
		queue_redraw()
	return true


func release() -> void:
	_held = false
	drag_y = 0


func contains(screen: Vector2) -> bool:
	if not is_open:
		return false
	_refresh_geometry()
	var p := screen / float(art)
	return Rect2(_geo["x0"], _geo["y0"], _geo["w"], _geo["h"]).has_point(p)


# ---------------------------------------------------------------------------
# Per frame
# ---------------------------------------------------------------------------

func _process(delta: float) -> void:
	if not is_open:
		return
	# The input turn [0x89d184]: 83 ms, delivered paused too (clocks.md).
	_turn_acc += delta
	while _turn_acc >= 0.083:
		_turn_acc -= 0.083
		_input_turn += 1
	var vp := get_viewport()
	if pinned_mouse.x >= 0.0:
		_mouse = pinned_mouse / float(art)       # --help-mouse: a harness-owned pointer
	elif vp != null:
		_mouse = vp.get_mouse_position() / float(art)
		_held = Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) \
			and not Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	_refresh_geometry()
	_update_models()
	queue_redraw()


func _art_scale() -> int:
	var vp := get_viewport()
	if vp == null:
		return 1
	return maxi(1, roundi(MenuStyle.glyph_px(vp.get_visible_rect().size, settings)))


var panel_px := 0.0              # set by Main: the panel's width in screen px


func _refresh_geometry() -> void:
	var vp := get_viewport()
	if vp == null:
		return
	art = _art_scale()
	var sz := vp.get_visible_rect().size
	var w := int(sz.x / art)
	var h := int(sz.y / art)
	var pw := int(panel_px / art)
	var win := window_rect(w, h, pw)
	var up_h := _sprite_size(453).y          # [0x59df14]+0xe2e
	var dn_h := _sprite_size(454).y          # [0x59df14]+0xe36
	var p := panes(win["x0"], win["y0"], win["x1"], win["y1"], TILE, TILE,
		_sprite_size(451).x)
	_geo = win.duplicate()
	_geo.merge(p)
	_geo["big"] = w * h >= BIG_SCREEN
	_geo["arrows_h"] = up_h + dn_h
	_geo["up_h"] = up_h
	_geo["down_h"] = dn_h
	var nb := _sprite_size(441)              # [0x59df14] + 0xdcc / 0xdce
	var mi: Rect2i = p["menu_in"]
	_geo["nav"] = nav_rects(mi.position.x, mi.position.y, mi.size.x, nb.x, nb.y)


# The fonts: <t> is [0x8928d9] — 3 at 640x480 and up, 4 below (FUN_0042bde0).
var title_font: int:
	get:
		return 3 if bool(_geo.get("big", true)) else 4
var body_font: int:
	get:
		return BODY_FONT


func _font(n: int) -> Dictionary:
	if not _fonts.has(n):
		_fonts[n] = PanelChrome.bitmap_font(n)
	return _fonts[n]


func glyph_w(f: int, c: int) -> int:
	var r = _glyph_rect(f, c)
	return int(r[2]) if r != null else 0


func glyph_h(f: int, c: int) -> int:
	var r = _glyph_rect(f, c)
	return int(r[3]) if r != null else 0


func _glyph_rect(f: int, c: int):
	var fd := _font(f)
	if fd.is_empty():
		return null
	var rects: Dictionary = fd["rects"]
	var g := clampi(c - 32, 0, maxi(rects.size() - 1, 0))
	return rects.get(g, null)


func image_w(n: int) -> int:
	return _sprite_size(_inline_sprite(n)).x


func image_h(n: int) -> int:
	return _sprite_size(_inline_sprite(n)).y


func _inline_sprite(n: int) -> int:
	var t: Array = data.get("inline", [])
	return int(t[n]) if n >= 0 and n < t.size() else 0


func _sprite_size(id: int) -> Vector2i:
	var s = data.get("sizes", {}).get(str(id), null)
	return Vector2i(int(s[0]), int(s[1])) if s != null else Vector2i.ZERO


func _sprite(id: int) -> Texture2D:
	if not _tex.has(id):
		var t: Texture2D = null
		var path := ART_DIR + "hfx_%d.png" % id
		if FileAccess.file_exists(path):
			var img := Image.load_from_file(path)
			if img != null and not img.is_empty():
				t = ImageTexture.create_from_image(img)
		_tex[id] = t
	return _tex[id]


func _update_hover() -> void:
	hovered = -1
	if _geo.is_empty():
		return
	for i in range(4):
		var r: Rect2i = _geo["nav"][i]
		if Rect2(r).has_point(_mouse):
			hovered = i
	if thumb != 0:
		var sr := scroll_rects(_geo["bar_x"], _geo["bar_y"], _geo["bar_w"],
			scroll_pos, thumb, _geo["up_h"], _geo["down_h"])
		for j in range(3):
			if Rect2(sr[j]).has_point(_mouse):
				hovered = EL_UP + j
	for pane in ["menu", "text"]:
		_hover_link[pane] = -1
		for lr in _link_rects[pane]:
			if (lr[0] as Rect2).has_point(_mouse):
				_hover_link[pane] = int(lr[1])


# ---------------------------------------------------------------------------
# Drawing (FUN_0045e730's order: panes, menu, buttons, scroll bar, text, picture)
# ---------------------------------------------------------------------------

func _draw() -> void:
	if not is_open or data.is_empty():
		return
	_refresh_geometry()
	draw_set_transform(Vector2.ZERO, 0.0, Vector2(art, art))
	var g := _geo
	# Panes: each drawn twice at the 34% ghost.
	for pass_i in range(PANE_PASSES):
		_draw_pane(g["menu"], g["menu_tiles"])
		_draw_pane(g["picture"], g["picture_tiles"])
		_draw_pane(g["text"], g["text_tiles"])
	# The menu: lang 983, laid out once (the engine re-lays it on a redraw flag).
	var mi: Rect2i = g["menu_in"]
	if _menu_layout.is_empty() or int(_menu_layout.get("width", -1)) != mi.size.x \
			or int(_menu_layout.get("title", -1)) != title_font:
		_menu_layout = layout(lang_text(int(data["topics"]["menu"])), mi.size.x, LINE_GAP, self)
		_menu_layout["width"] = mi.size.x
		_menu_layout["title"] = title_font
	_update_hover()
	_link_rects["menu"] = []
	_draw_layout(_menu_layout, mi, 0, "menu")
	_draw_nav()
	_draw_scroll()
	_draw_text_pane()
	_draw_picture()
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


func _draw_pane(r: Rect2i, tiles: Vector2i) -> void:
	var cols := tiles.x
	var rows := tiles.y
	if cols < 2 or rows < 2:
		return
	var a := Color(1, 1, 1, PANE_ALPHA)
	var x0 := r.position.x
	var y0 := r.position.y
	var x1 := x0 + TILE * (cols - 1)
	var y1 := y0 + TILE * (rows - 1)
	# The fill first: hfx 1462 tiled over the inside (FUN_0047dfd0).
	var fill := _sprite(1462)
	if fill != null:
		for cy in range(1, rows - 1):
			for cx in range(1, cols - 1):
				draw_texture(fill, Vector2(x0 + TILE * cx, y0 + TILE * cy), a)
	_blit(1450, x0, y0, a)
	_blit(1451, x1, y0, a)
	_blit(1452, x0, y1, a)
	_blit(1453, x1, y1, a)
	var n := 1
	while n < cols - 1:
		var even := (n & 1) == 0
		_blit(1455 if even else 1454, x0 + TILE * n, y0, a)
		_blit(1457 if even else 1456, x0 + TILE * n, y1, a)
		n += 1
	# The side edges reuse the counter as it LEFT the top loop: one sprite each
	# all the way down (0x523e9f).
	var side_even := (n & 1) == 0
	for cy in range(1, rows - 1):
		_blit(1459 if side_even else 1458, x0, y0 + TILE * cy, a)
		_blit(1461 if side_even else 1460, x1, y0 + TILE * cy, a)


func _blit(id: int, x: int, y: int, mod := Color.WHITE) -> void:
	var t := _sprite(id)
	if t != null:
		draw_texture(t, Vector2(x, y), mod)


# FUN_00426340: lines from `top - offset`, drawn while their bottom is below
# the pane top, stopping once a line starts below the pane; everything is
# clipped to the pane (its right edge +16).
func _draw_layout(lay: Dictionary, box: Rect2i, offset: int, pane: String) -> void:
	var clip := Rect2(box.position.x, box.position.y, box.size.x + 16, box.size.y)
	var y := box.position.y - offset
	for line in lay.get("lines", []):
		var lh := int(line["h"])
		if y > box.position.y + box.size.y:
			break
		if box.position.y < y + lh:
			for s in line["segs"]:
				var sx: int = box.position.x + int(s["x"])
				var link := int(s["link"])
				if s.has("img"):
					var t := _sprite(_inline_sprite(int(s["img"])))
					if t != null:
						_draw_clipped(t, Rect2(0, 0, t.get_width(), t.get_height()),
							Vector2(sx, y), clip)
					continue
				var f := int(s["font"])
				if link >= 0:
					var hit := Rect2(sx, y, int(s["w"]), lh)
					_link_rects[pane].append([hit, link])
					if hit.has_point(_mouse):
						f = HOVER_FONT
					elif link_available(link):
						f = LINK_FONT
				_draw_string(f, String(s["text"]), Vector2(sx, y), clip)
		y += lh + LINE_GAP


func _draw_string(f: int, text: String, pos: Vector2, clip: Rect2) -> void:
	var fd := _font(f)
	if fd.is_empty():
		return
	var tex: Texture2D = fd["texture"]
	var x := pos.x
	for i in range(text.length()):
		var r = _glyph_rect(f, text.unicode_at(i))
		if r == null:
			continue
		var src := Rect2(r[0], r[1], r[2], r[3])
		if text.unicode_at(i) != 0x20:
			_draw_clipped(tex, src, Vector2(x, pos.y), clip)
		x += src.size.x


func _draw_clipped(tex: Texture2D, src: Rect2, at: Vector2, clip: Rect2) -> void:
	var dst := Rect2(at, src.size)
	var c := dst.intersection(clip)
	if c.size.x <= 0.0 or c.size.y <= 0.0:
		return
	var s := Rect2(src.position + (c.position - dst.position), c.size)
	draw_texture_rect_region(tex, c, s)


func _plate(state: String, size: Vector2i) -> Texture2D:
	var key := "%s:%d:%d" % [state, size.x, size.y]
	if not _plates.has(key):
		var prefix: String = {"rest": "spell_button", "hover": "spell_button_alt",
			"held": "spell_button_down"}[state]
		_plates[key] = PanelChrome.nine_slice_image(prefix, size, prefix + "_c")
	return _plates[key]


# FUN_0045e1e0: plate held (839..) when pressed on it, hovered (830..) on the
# frames where [0x897981] & 4, else rest (821..); glyph 439+ / 447+ held.
func _draw_nav() -> void:
	for i in range(4):
		var r: Rect2i = _geo["nav"][i]
		var on := hovered == i
		var held := on and _held
		var state := "held" if held else ("hover" if on and (DrawClock.iterations & 4) != 0 else "rest")
		var p := _plate(state, r.size)
		if p != null:
			draw_texture(p, Vector2(r.position))
		var sid := (447 if held else 439) + int(NAV_ORDER[i])
		var gs := _sprite_size(sid)
		_blit(sid, r.position.x + int((r.size.x - gs.x) / 2),
			r.position.y + int((r.size.y - gs.y) / 2))


# FUN_0045e400, drawn under draw flag 8 (the ghost) and every blit TWICE.
func _draw_scroll() -> void:
	if thumb == 0:
		return
	# The drag: while the left button is held, move by the mouse's y delta.
	if not _held:
		drag_y = 0
	if drag_y != 0:
		scroll_pos += int(_mouse.y) - drag_y
		if scroll_pos < 0:
			scroll_pos = 0
		drag_y = int(_mouse.y)
		if scroll_pos > scroll_range:
			scroll_pos = scroll_range
	var sr := scroll_rects(_geo["bar_x"], _geo["bar_y"], _geo["bar_w"], scroll_pos,
		thumb, _geo["up_h"], _geo["down_h"])
	var a := Color(1, 1, 1, PANE_ALPHA)
	var up_id := 453 if hovered == EL_UP else 451
	var dn_id := 454 if hovered == EL_DOWN else 452
	for k in range(2):
		_blit(up_id, sr[0].position.x, sr[0].position.y, a)
		_blit(dn_id, sr[1].position.x, sr[1].position.y, a)
	var body: Rect2i = sr[2]
	for yy in range(body.position.y, body.position.y + body.size.y):
		_blit(455, body.position.x, yy, a)
		_blit(455, body.position.x, yy, a)


# FUN_0045dcb0: re-lay the entry when its string changes (scroll back to 0),
# draw it at the offset from the PREVIOUS frame's range, then recompute the
# thumb and range.
func _draw_text_pane() -> void:
	var ti: Rect2i = _geo["text_in"]
	if _text_topic != topic or int(_text_layout.get("width", -1)) != ti.size.x \
			or int(_text_layout.get("title", -1)) != title_font:
		if _text_topic != topic:
			scroll_pos = 0
			scroll_range = 0
		_text_topic = topic
		_text_layout = layout(lang_text(topic), ti.size.x, LINE_GAP, self)
		_text_layout["width"] = ti.size.x
		_text_layout["title"] = title_font
		text_h = int(_text_layout["height"])
	var off := scroll_offset(text_h, ti.size.y, scroll_pos, scroll_range)
	_link_rects["text"] = []
	_draw_layout(_text_layout, ti, off, "text")
	var tr := thumb_and_range(text_h, ti.size.y, int(_geo["track"]), int(_geo["arrows_h"]))
	thumb = int(tr[0])
	scroll_range = int(tr[1])


# FUN_0045ddf0: the entry's picture in the bottom-left pane: kind 0 an animated
# person (stepped once per input turn), kind 4 a spell tile, kinds 1/2/5/6 a 3D
# MODEL through FUN_00472da0 (picture_views below; ui/EncyclopaediaModels.gd
# renders it). Kind 3 and 0xff draw nothing.
func _draw_picture() -> void:
	var p = data.get("pictures", {}).get(str(topic), null)
	var kind := int(p["kind"]) if p != null else 0xff
	if p == null:
		return
	var pr: Rect2i = _geo["picture_in"]
	var cx := pr.position.x + int(pr.size.x / 2)
	var cy := pr.position.y + int(pr.size.y / 2)
	match kind:
		0:
			_draw_person(p, Vector2(cx, cy))
		4:
			_draw_spell_tile(int(p["id"]), pr)
		1, 2, 5, 6:
			_draw_models()


# C's truncating divide (idiv, and cdq/sub/sar 1 for the halves).
static func _cdiv(a: int, b: int) -> int:
	var q := absi(a) / absi(b)
	return q if (a >= 0) == (b > 0) else -q


# The shape id a model record draws (an ENGINE id, in the level's own world):
#   1  word [0x5a7228 + 0x4c*id]   the building table's shape (+0; huts 107)
#   2  word [0x5a793c + 0x17*id]   the vehicle table's model (0x5a7938 + 4)
#   5  word [0x5a79ba + 0x18*id]   the scenery table's model (0x5a79b0 + 0xa);
#      id 1 reads row tree + 1 instead (tree = the roll, 0..5), id 9 the
#      record's +10 (the low word of the dword)
#   6  0x1e
static func picture_shape(kind: int, id: int, extra: int, tree: int) -> int:
	match kind:
		1:
			return int(ModelIds.building_row(id).get("shape", -1))
		2:
			return ModelIds.vehicle_engine_id(id)
		5:
			if id == 9:
				var w := extra & 0xffff
				return w - 0x10000 if w >= 0x8000 else w
			var row := ModelIds.scenery_row(tree + 1 if id == 1 else id)
			var m = row.get("model", null)
			return int(m) if m != null else -1
		6:
			return RING_SHAPE
	return -1


# FUN_0045ddf0's view records for FUN_00472da0, given the picture pane's inner
# rect [0x749e38] (x, y, w, h), the input turn [0x89d184] and the rolled tree.
#   kinds 1, 2, 5: one view — scale = record +6, yaw = (turn & 0x3f) << 5,
#                  pitch 0x74a, anchor (x + w/2, y + 2h/3).
#   kind 6:        eight views, shape 30, scale 24, a = 0x100*i, yaw a + 0x200,
#                  anchor (x + w/2 + (w/3 * cos a >> 16), y + h/2 + (h/3 * sin a >> 16))
#                  — a screen-space ELLIPSE, and no spin.
#   UW (D3DPopTBUW.exe 0x5016a9, docs/formats/uw-exe.md): kinds 1, 2, 5 with
#   record id 0x12 anchor 20 lower (`cmp ecx, 0x12 / add [cy], 0x14`) — topic
#   990's building. `rules` is an ExeRules set; the default is the base game.
static func picture_views(kind: int, id: int, extra: int, scale: int, pane: Rect2i,
		turn: int, tree: int, rules: Dictionary = ExeRules.BASE) -> Array:
	var x := pane.position.x
	var y := pane.position.y
	var w := pane.size.x
	var h := pane.size.y
	var out: Array = []
	if kind in [1, 2, 5]:
		var cy := y + _cdiv(2 * h, 3)
		if id == int(rules.get("enc_picture_lower_id", -1)):
			cy += int(rules.get("enc_picture_lower_dy", 0))
		out.append({"scale": scale, "yaw": (turn & 0x3f) << 5, "pitch": PIC_PITCH,
			"cx": x + _cdiv(w, 2), "cy": cy,
			"shape": picture_shape(kind, id, extra, tree)})
	elif kind == 6:
		var w3 := _cdiv(w, 3)
		var h3 := _cdiv(h, 3)
		for i in range(RING_COUNT):
			var a := i * 0x100
			out.append({"scale": RING_SCALE, "yaw": (a + 0x200) & 0x7ff,
				"pitch": PIC_PITCH,
				"cx": x + _cdiv(w, 2) + ((w3 * EnginePhysics.cos16(a)) >> 16),
				"cy": y + _cdiv(h, 2) + ((h3 * EnginePhysics.sin16(a)) >> 16),
				"shape": RING_SHAPE})
	return out


# The tree roll (0x45df57): one step of the visual RNG, % 6, unsigned.
static func tree_roll(v: int) -> int:
	return (v & 0xffffffff) % TREE_KINDS


func _vrng() -> int:
	if vrand.is_valid():
		return int(vrand.call())
	var v: int = (_vseed * 0x24a1 + 0x24df) & 0xffffffff
	_vseed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return _vseed


# The model views are laid out in _process, not in _draw: a draw callback
# only records canvas commands, so scene changes belong before it.
func _update_models() -> void:
	_models_shown = false
	var p = data.get("pictures", {}).get(str(topic), null)
	var kind := int(p["kind"]) if p != null else 0xff
	if kind not in [1, 2, 5, 6] or _geo.is_empty():
		_drop_models()
		return
	if kind == 5 and _reroll:
		# Any kind-5 draw consumes the flag, heads and totems included; only
		# the trees (id 1) read the result.
		_tree = tree_roll(_vrng())
		_reroll = false
	var views := picture_views(kind, int(p["id"]), int(p.get("extra", 0)),
		int(p.get("scale", 0)), _geo["picture_in"], _input_turn, _tree,
		ExeRules.current)
	var vp := get_viewport()
	if vp == null:
		return
	_models_px = Vector2i(vp.get_visible_rect().size)
	if _model_pane == null:
		# Built only while a model topic is up, rendering every frame from
		# birth, and freed when it is not (the BuildingFlight lifecycle).
		_model_pane = ModelPane.new()
		_model_pane.start_size = _models_px
		add_child(_model_pane)
	_model_pane.models = models
	_model_pane.objs_world = objs_world
	_model_pane.local_tribe = local_tribe
	_models_shown = _model_pane.present(views, _models_px, art)


func _drop_models() -> void:
	_models_shown = false
	if _model_pane != null:
		_model_pane.queue_free()
		_model_pane = null


func _draw_models() -> void:
	if not _models_shown:
		return
	var tex: Texture2D = _model_pane.texture()
	if tex != null:
		# Not clipped to the pane: FUN_00472da0 submits straight to the display
		# list. The texture is the whole screen, drawn in art units.
		draw_texture_rect(tex, Rect2(Vector2.ZERO, Vector2(_models_px) / float(art)), false)


func _draw_person(p: Dictionary, at: Vector2) -> void:
	if atlas == null or unit_anim == null:
		return
	var bank := int(p["bank"])
	var dirn := int(p["direction"])
	var n: int = unit_anim.frame_count(bank, dirn)
	if n <= 0:
		return
	if _pic_turn != _input_turn:
		_pic_frame += 1
		if _pic_frame >= n:
			_pic_frame = 0
	_pic_turn = _input_turn
	# The selector's kit layer (+5 class, +6 id >> 1), the local tribe's patch.
	var layers := SpriteIds.tribe_layers(local_tribe)
	var kit := {15: [2, 4], 16: [3, 2], 17: [2, 6], 18: [2, 2], 22: [2, 6]}
	var sel := int(p.get("selector", 14))
	if kit.has(sel):
		layers[int(kit[sel][0])] = int(kit[sel][1])
	var els: Array = unit_anim.elements(bank, dirn, _pic_frame,
		func(id): return atlas.sprite_size(id).x, layers)
	for e in els:
		if bool(e["half_alpha"]):
			continue                  # flag 2 to 0x45f9d0: no shadow
		var tex: Texture2D = atlas.tribe_texture(int(e["sprite"]), 0)   # the patch IS the colour
		if tex == null:
			continue
		var size: Vector2 = atlas.sprite_size(int(e["sprite"]))
		var r := Rect2(at + Vector2(float(e["x"]), float(e["y"])), size)
		if bool(e["flip_h"]) or bool(e["flip_v"]):
			var c := r.position + r.size * 0.5
			draw_set_transform(Vector2(2.0 * c.x * art if e["flip_h"] else 0.0,
				2.0 * c.y * art if e["flip_v"] else 0.0), 0.0,
				Vector2(-art if e["flip_h"] else art, -art if e["flip_v"] else art))
			draw_texture_rect(tex, r, false)
			draw_set_transform(Vector2.ZERO, 0.0, Vector2(art, art))
		else:
			draw_texture_rect(tex, r, false)


# Kind 4: FUN_0049daf0 paints a copy of a spell-page tile with [0x98db08] = the
# spell, centred in the pane. Tile = the page grid's 31x43 design units.
func _draw_spell_tile(spell: int, pr: Rect2i) -> void:
	var vp := get_viewport()
	if vp == null:
		return
	var sz := vp.get_visible_rect().size / float(art)
	var tw := int(31 * sz.x / 640.0)
	var th := int(43 * sz.y / 480.0)
	var x := pr.position.x + int((pr.size.x - tw) / 2)
	var y := pr.position.y + int((pr.size.y - th) / 2)
	var plate := _plate("rest", Vector2i(tw, th))
	if plate != null:
		draw_texture(plate, Vector2(x, y))
	var gid := int(data.get("spell_glyph", {}).get(str(spell), 0))
	if gid > 0:
		var gs := _sprite_size(gid)
		_blit(gid, x + int((tw - gs.x) / 2), y + int((th - gs.y) / 2))
