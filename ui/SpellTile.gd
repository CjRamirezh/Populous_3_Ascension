@tool
extends Button
#
# One tile in the spell panel: charge sockets across the top, the spell glyph
# filling the body, and an optional charge bar along the bottom for the two
# big spells that show one in the original.
#
# The node TREE lives in SpellTile.tscn so the layout can be nudged in the
# editor; this script only styles and populates it. That split is deliberate —
# see docs/history/DECISIONS.md, 2026-07-27.
#
# Icon resolution goes through gamedata/ui_icons/<file>.png, which means a
# redrawn PNG replaces an extracted one with no code change.

const PanelChrome = preload("res://ui/PanelChrome.gd")
const MenuStyle = preload("res://ui/MenuStyle.gd")
const SPELLS_JSON := "res://gamedata/spells.json"
const GOLD_DARK := Color(0.42, 0.28, 0.06)
const SOCKET_EMPTY := Color(0.35, 0.26, 0.10, 0.55)
const SOCKET_SPELL := Color(0.15, 0.35, 0.95)   # blue — mana-rechargeable charges
const SOCKET_SINGLE := Color(0.85, 0.15, 0.10)  # red — single-shot, cannot recharge

var spell_id := ""
# How many screen pixels one art pixel is worth — the panel's icon scale
# (screen_w/640), pushed in by SidePanel so pips and glyphs keep the engine's
# proportions at any resolution.
var art_scale := 1.0
# The plate family: "spell_button" (0x575490 / 0x5754a8 / 0x5754c0 = hfx
# 821 / 839 / 830) on the spell page; the BUILDING page passes its own,
# "build_button" (FUN_004018a0 @0x40190f pushes 0x575448 / 0x575460 /
# 0x575478 = hfx 794 / 812 / 803). Building tiles used to wear the spell
# plate because this file only knew the one family.
var plate_base := "spell_button"

# THE ENGINE'S SPELL TILE (D3DPopTB FUN_0049daf0, decoded 2026-10-05 —
# docs/formats/panel-layout.md "The spell tile, painted"). Once SidePanel has
# pushed a charge state (`set_charge_state`), the tile paints itself the way
# the engine does instead of through the Layout children, which stay for the
# building page:
#
#   sockets  `cap` of them along the top at y = H/16, x from a centring table
#            built once from socket width 4 (gap <= 6, the 5-row +1 quirk):
#            54 held, 65 held single-shot (the FIRST `singles` of them), 55
#            empty — 68 while lit — and 66/67 on the khaki plate
#   glyph    spell table +0x10 at rest, +0x12 (gold, "engraved") when the spell
#            is switched off with nothing held, +0x14 while lit; centred
#            between the sockets and the bar
#   bar      only for an OWNED, chargeable spell that is CHARGING and not lit:
#            the pressed-button frame (1014..1022, hollow) round
#            [W/16+1, W-W/16-2] x [bottom - clamp(H/8,4,8), H - H/16 - 2],
#            gold (0xef) vernier layers of the accumulator's remainder, then the
#            tribe colour's fill acc * barW / cost
#
# "Lit" is the gadget's +0x18 / +0x1c — hovered or pressed (selected).
#   twinkle  inside the bar, after the vernier and before the fill
#            (0x49e370..0x49e493): while sockets are free (cap > held), the
#            drip `player[+0x951]` is non-zero and its hold `+0xa05` is 0, one
#            draw in eight (visual RNG [0x89bc72] & 7 == 1) blits hfx
#            1300 + (next & 3) 1:1, ghosted, at x = the last vernier rect's
#            right - (w >> 1), y = mid - h*0xb0/256. `twinkle_pick`/`twinkle_at`.
# The visual RNG [0x89bc72]: the engine's LCG step (People._vrng's), but OURS
# on its own seed. In the engine every drawn frame's tile paint advances the
# one shared seed, so its sequence is draw-frame history (machine timing);
# drawing People's seed here would make the sim's wild men depend on the frame
# rate and break save/replay determinism. `vrand` can be replaced (tests).
static var _tw_seed := 0x2d1b
static var vrand: Callable = Callable()


static func _tw_rng() -> int:
	var v: int = (_tw_seed * 0x24a1 + 0x24df) & 0xffffffff
	_tw_seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return _tw_seed
const TWINKLE_BASE := 1300             # [0x59df14] + 0x28a0: sprite record 1300
static var _glyphs := {}               # M_SPELL id -> [rest, dim, lit] hfx ids
static var _tex := {}                  # chrome name -> Texture2D
static var _frames := {}               # Vector2i size -> the bar's frame
var _st := {}                          # the engine-mode charge state
# OURS (Ascension's second spell page): the glyph for a spell that has no row in
# spells.json - [rest, dim, lit] textures, drawn exactly where the engine's
# `spell_tile_<hfx>` plate would be. Everything else on the tile is the engine's.
var _custom_glyphs: Array = []
var _granted := false
var _unlocked := false
var _temporary := false
const SOCKET_H_RAW := 6                # sprite 55's height, read UNSCALED (+0x1be)
const VERNIER := [                     # pal0-0 0xec..0xef (the bar's sub-layers)
	Color(163.0 / 255.0, 119.0 / 255.0, 19.0 / 255.0),
	Color(191.0 / 255.0, 147.0 / 255.0, 39.0 / 255.0),
	Color(219.0 / 255.0, 179.0 / 255.0, 63.0 / 255.0),
	Color(251.0 / 255.0, 215.0 / 255.0, 95.0 / 255.0),
]
# `byte[0x5a89cc + 5*tribe]` = pal0-0 0xde / 0xf4 / 0xec / 0xe2, the same tribe
# record byte the info popup's trainer bar uses.
const TRIBE_FILL := [
	Color(103.0 / 255.0, 111.0 / 255.0, 223.0 / 255.0),
	Color(163.0 / 255.0, 19.0 / 255.0, 0.0),
	Color(163.0 / 255.0, 119.0 / 255.0, 19.0 / 255.0),
	Color(23.0 / 255.0, 103.0 / 255.0, 63.0 / 255.0),
]

signal charge_toggle(id: String, shift: bool, ctrl: bool)
# Any mouse press on an ENABLED tile, left or right, fires the dispatcher's
# generic click sound on BUTTON-DOWN even when the callback then refuses
# (panel-draw.md 1.8). SidePanel maps it to SPELL_CLICK (115) / SELECT_BLDG (96).
signal press_sound

# The gadget's own state bytes (panel-draw.md 1.7): runtime +0x0c is HOVERED
# (is_hovered()), +0x18 / +0x1c are the LEFT / RIGHT button HELD counters. The
# armed (toggled-on) spell is none of these: the paint never reads it.
var _held := 0                         # bit 0 left button, bit 1 right button
var debug_hover := false               # --panel-gadget: a pointer cannot be faked
var _plates := {}                      # {"rest", "held", "hover"} StyleBoxes
var _white_icon: Texture2D             # the building glyph's held (white) twin
var _dark_icon: Texture2D

@onready var _pips: HBoxContainer = $Layout/Pips
@onready var _icon: TextureRect = $Layout/Icon
@onready var _charge: ProgressBar = $Layout/Charge


# The engine paints the tile every drawn frame, so the twinkle's one-in-eight
# is per FRAME: redraw each frame while its gate (bar shown, sockets free, drip
# running, no hold) is open.
func _process(_dt: float) -> void:
	if _st.is_empty() or int(_st.get("drip", 0)) == 0 or int(_st.get("drip_hold", 0)) != 0:
		return
	if int(_st.get("cap", 0)) > int(_st.get("charges", 0)):
		queue_redraw()


func _ready() -> void:
	# A click leaves a Button focused, and Space (ui_accept) then presses it
	# again - on a toggle tile that un-arms the building Main just rotated with
	# the same key (the playtester's recording 2026-10-21). Tiles are mouse-only.
	focus_mode = Control.FOCUS_NONE
	# The charge bar under a castable spell is BLUE in the original (mission 8:
	# Blast and Convert both carry one). Godot's default grey ProgressBar theme
	# reads as chrome damage against the gold, so style it here.
	var bgs := StyleBoxFlat.new()
	bgs.bg_color = Color(0.16, 0.12, 0.05)
	var fgs := StyleBoxFlat.new()
	fgs.bg_color = SOCKET_SPELL
	_charge.add_theme_stylebox_override("background", bgs)
	_charge.add_theme_stylebox_override("fill", fgs)
	$Layout.visible = _st.is_empty()


# `charges` is how many the shaman currently holds, `max_charges` how many
# sockets to draw. The wiki gives max charges per spell (2-4, it varies), so
# the socket count is real data rather than a fixed row — see
# docs/reference-gamedata.md.
#
# Three states, read off the mission 8 capture:
#   granted=false                  bare tile — no glyph, no sockets. An
#                                  ungranted slot is just panel.
#   granted=true                   the glyph, sockets and charge bar. (Our
#                                  `unlocked=false` — held but not castable by
#                                  our sim — no longer draws differently: the
#                                  engine has no such state, and no shipped
#                                  spell or building reaches it.)
# The original's FOURTH state — the `?` on a slot a Vault or stone head will
# unlock later — is drawn by SidePanel, not here, and deliberately so: state 4
# leaves the gadget's enable flag clear, so the engine paints it as the same
# ghosted plate an empty slot gets plus a centred glyph, with no tile chrome of
# its own. That is exactly SidePanel._slot_frame's job, and routing it through
# here would have meant inventing a plate the engine does not draw. See
# SidePanel.SLOT_LATER_GLYPH for the decode; this tile still receives the
# engine's tooltip for the state (lang00 834/900).
func setup(id: String, tooltip: String, max_charges: int, charges: int,
		single_shot: bool, granted: bool, unlocked: bool, icon_file: String,
		show_charge_bar: bool, charge_frac: float, temporary := false) -> void:
	spell_id = id
	_granted = granted
	_unlocked = unlocked
	_temporary = temporary
	# WHICH SLOTS RAISE A TOOLTIP (DECODED 2026-10-21). The per-frame updates
	# zero the gadget's tooltip word `+0x57` first — spells `FUN_00402ac0
	# @0x402aed`, buildings `FUN_00401c60 @0x401c65` — and set it ONLY when the
	# player holds the thing (spell table `+0x16`, `@0x402b42` / `0x401cb6`) or
	# the level reveals it later (834 / 900, set by SidePanel after this). The
	# tooltip drawer `0x45c79f` is `cmp word [gadget+0x57], 0 ; je skip`, so an
	# empty slot shows NOTHING. This used to give every slot its spell's text
	# plus " (not yet)" — feedback, 2026-10-21: "I can see the tooltip for all
	# spells". " (not yet)" survives only on a held spell our sim cannot cast
	# yet, which is OURS (the engine has no such state).
	if not granted:
		tooltip_text = ""
	else:
		tooltip_text = tooltip if unlocked else tooltip + " (not yet)"
	disabled = not unlocked
	# `temporary` is the engine's khaki-plate state: charges held for a spell
	# you do not permanently own — a stone head's grant (sim/Worship.gd).
	_style(granted, unlocked, temporary)
	_build_sockets(max_charges if granted else 0, charges, single_shot, unlocked)
	if granted:
		_load_icon(icon_file, unlocked)
	_charge.visible = show_charge_bar and granted
	if _charge.visible:
		_charge.value = clampf(charge_frac, 0.0, 1.0) * 100.0


# The bar's fill alone, for the per-turn accumulator update — the panel calls
# this instead of rebuilding the tile, so a click in progress is not lost.
func set_charge_frac(charge_frac: float) -> void:
	if _charge != null and _charge.visible:
		_charge.value = clampf(charge_frac, 0.0, 1.0) * 100.0


# Switch the tile to the engine's own paint and give it what that reads:
# {sid, charges, singles, cap, acc, cost, charging, owned, chargeable, tribe}.
# Pushed every turn in place (no rebuild), like set_charge_frac.
func set_custom_glyphs(rest: Texture2D, dim: Texture2D, lit: Texture2D) -> void:
	_custom_glyphs = [rest, dim, lit]
	queue_redraw()


func set_charge_state(st: Dictionary) -> void:
	_st = st
	if is_node_ready():
		$Layout.visible = _st.is_empty()
	queue_redraw()


# FUN_0049e650 is the tile's RIGHT-click callback (+0x11; +0x0d, the left one,
# arms the spell). The modifiers are read there, at the press.
func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb != null and (mb.button_index == MOUSE_BUTTON_LEFT
			or mb.button_index == MOUSE_BUTTON_RIGHT):
		var bit := 1 if mb.button_index == MOUSE_BUTTON_LEFT else 2
		if mb.pressed:
			if not disabled:
				_held |= bit
				press_sound.emit()
		else:
			_held &= ~bit
		_restyle()
		queue_redraw()
	if mb != null and mb.pressed and mb.button_index == MOUSE_BUTTON_RIGHT:
		charge_toggle.emit(spell_id, mb.shift_pressed, mb.ctrl_pressed)
		accept_event()


func _notification(what: int) -> void:
	if what == NOTIFICATION_MOUSE_ENTER or what == NOTIFICATION_MOUSE_EXIT:
		if what == NOTIFICATION_MOUSE_EXIT:
			_held = 0                  # dragging off cancels a hold (0x44b3a0)
		_restyle()
		queue_redraw()


# Is a mouse button held on this tile? (gadget +0x18 / +0x1c)
func is_held() -> bool:
	return _held != 0


# The plate set the generic painter draws (FUN_00405fc0 @0x405fc0): held ?
# B : hovered ? C : A. The toggled-on (armed) state is deliberately absent.
func plate_state() -> String:
	if _held != 0:
		return "held"
	return "hover" if (is_hovered() or debug_hover) else "rest"


func _restyle() -> void:
	if _plates.is_empty():
		return
	var sb: StyleBox = _plates.get(plate_state())
	if sb == null:
		sb = _plates.get("rest")
	for st in ["normal", "hover", "pressed", "hover_pressed", "disabled"]:
		add_theme_stylebox_override(st, sb)
	# A building's glyph is the white twin (hfx +18) while held.
	if _white_icon != null and _icon != null:
		_icon.texture = _white_icon if _held != 0 else _dark_icon


static func _load_glyphs() -> void:
	if not _glyphs.is_empty() or not FileAccess.file_exists(SPELLS_JSON):
		return
	var d = JSON.parse_string(FileAccess.get_file_as_string(SPELLS_JSON))
	if d is Dictionary:
		for r in d.get("spells", []):
			var g: Array = r.get("tile_glyph", [])
			if g.size() == 3:
				_glyphs[int(r.get("id", -1))] = g


static func _chrome(name: String) -> Texture2D:
	if _tex.has(name):
		return _tex[name]
	var t: Texture2D = PanelChrome.texture(name)
	_tex[name] = t
	return t


# The twinkle's gate and pick (0x49e370..0x49e411): -1, or which of hfx
# 1300..1303. Draws the visual RNG once when the gates hold, twice on a hit.
static func twinkle_pick(cap: int, held: int, drip: int, hold: int, rng: Callable) -> int:
	if cap <= held or drip == 0 or hold != 0 or not rng.is_valid():
		return -1
	if (int(rng.call()) & 7) != 1:
		return -1
	return int(rng.call()) & 3


# Its top-left (0x49e403..0x49e46c), from the inner rect's right x1 (the last
# vernier layer's, else the bar's right), the inner rect's y0 / y1 and the
# sprite's RAW w / h (blitted 1:1 by 0x5162e0): x = x1 - (w >> 1),
# y = (y0 + y1) / 2 + trunc(-(h * 0xb0) / 256), both divisions toward zero.
static func twinkle_at(x1: int, y0: int, y1: int, w: int, h: int) -> Vector2i:
	var mid := y0 + y1
	mid = -((-mid) >> 1) if mid < 0 else mid >> 1
	var dy := -(h * 0xb0)
	dy = -((-dy) >> 8) if dy < 0 else dy >> 8
	return Vector2i(x1 - (w >> 1), mid + dy)


# The engine's sprite scale: `(dim * ((screen_w << 16) / 640)) >> 16`.
func _sc(px: int) -> int:
	return (px * int(art_scale * 65536.0)) >> 16


# The socket x offsets for `n` sockets in a tile `w` wide — the table the paint
# builds once (0x49dbb6..0x49dcda), including the spacing it carries from one
# row to the next and the +1 it adds to every offset of the 5-socket row.
static func socket_row(n: int, w: int, pw: int) -> Array:
	var avail := w - 2
	var sp := 1
	var rows: Array = []
	for k in range(1, 6):
		var gaps := k - 1
		var tot := gaps * sp + k * pw
		while tot > avail and tot > pw:
			sp -= 1
			tot -= gaps
		var room := (avail - avail / 2) - tot
		var g := sp
		if gaps > 0 and gaps * sp < room:
			g = room / gaps
		g = mini(g, 6)
		var x := (avail - gaps * g - k * pw) / 2      # truncates, as C does
		var row: Array = []
		for i in range(k):
			row.append(x + (1 if k == 5 else 0))
			x += pw + g
		rows.append(row)
	if n <= 0:
		return []
	return rows[mini(n, 5) - 1]


func _draw() -> void:
	if _st.is_empty() or not _granted:
		return
	_load_glyphs()
	var W := int(size.x)
	var H := int(size.y)
	var lit := _held != 0              # white glyph / lit sockets: HELD, not hovered
	var held := int(_st.get("charges", 0))
	var singles := int(_st.get("singles", 0))
	var cap := int(_st.get("cap", 0))
	var charging := bool(_st.get("charging", true))
	# A held slot draws untinted whatever our sim can do with it: the engine has
	# no "held but not castable" state (its per-frame update FUN_00402ac0 knows
	# only nothing / owned / charges / revealed later), and every shipped spell
	# and building is implemented, so `_unlocked` never differs from granted.
	var ghost := Color.WHITE
	# Sockets.
	var sock := _chrome("spell_shot_empty")
	var pw := _sc(sock.get_width() if sock != null else 4)
	var ph := _sc(sock.get_height() if sock != null else 6)
	var py := H / 16
	var xs := socket_row(cap, W, pw)
	for i in range(mini(cap, xs.size())):
		var nm := ""
		if i < held:
			nm = "spell_shot_red" if i < singles else "spell_shot_blue"
		elif _temporary:
			nm = "spell_shot_empty_temp_lit" if lit else "spell_shot_empty_temp"
		else:
			nm = "spell_shot_empty_lit" if lit else "spell_shot_empty"
		var t := _chrome(nm)
		if t != null:
			draw_texture_rect(t, Rect2(int(xs[i]), py, pw, ph), false, ghost)
	# The bar's rect (needed for the glyph's centre even when not drawn).
	var m := W / 16 + 1
	var bh := clampi(H / 8, 4, 8)
	var bottom := H - (H / 16 + 1) - 1
	var top := bottom - bh
	var left := m
	var right := W - m - 1
	# Glyph.
	var g: Array = _glyphs.get(int(_st.get("sid", 0)), [])
	if _custom_glyphs.size() == 3:
		var ci := 0
		if not _unlocked:
			ci = 1
		elif lit:
			ci = 2
		elif not charging and held == 0:
			ci = 1
		var ct: Texture2D = _custom_glyphs[ci]
		var cw := float(_sc(ct.get_width()))
		var ch := float(_sc(ct.get_height()))
		# OURS: custom art is larger than the engine's glyphs, so fit it on the
		# engine glyphs' centre line between the socket row and the bar rather
		# than letting it run up over the sockets (shrink only, never enlarge).
		var cy := (top + SOCKET_H_RAW + py) / 2
		var half_h := mini(cy - (py + ph + 1), top - 1 - cy)
		var k := minf(1.0, minf(2.0 * half_h / ch, float(right - left) / cw))
		cw *= k
		ch *= k
		draw_texture_rect(ct, Rect2(W / 2 - cw / 2.0, cy - ch / 2.0, cw, ch),
			false, ghost)
	elif g.size() == 3:
		var gid := int(g[0])
		if not _unlocked:
			gid = int(g[1])
		elif lit:
			gid = int(g[2])
		elif not charging and held == 0:
			gid = int(g[1])
		var gt := _chrome("spell_tile_%d" % gid)
		if gt != null:
			var gw := _sc(gt.get_width())
			var gh := _sc(gt.get_height())
			var gx := W / 2 - gw / 2
			var gy := (top + SOCKET_H_RAW + py) / 2 - gh / 2
			draw_texture_rect(gt, Rect2(gx, gy, gw, gh), false, ghost)
	# Bar.
	if lit or not charging or not bool(_st.get("owned", false)) \
			or not bool(_st.get("chargeable", true)):
		return
	# Cached: a texture made inside _draw() and dropped when it returns is
	# freed before the canvas uses it, and draws as a white box.
	var fsz := Vector2i(right - left, bottom - top)
	if not _frames.has(fsz):
		_frames[fsz] = PanelChrome.nine_slice_image("panel_button_down", fsz)
	var frame: Texture2D = _frames[fsz]
	if frame != null:
		draw_texture(frame, Vector2(left, top))
	var bw := right - left - 2
	var cost := int(_st.get("cost", 0))
	var acc := int(_st.get("acc", 0))
	if bw <= 0:
		return
	var fy := top + 1
	var fh := (bottom - 1) - fy
	var k := 0
	var q := cost / bw
	var step := q
	while bw < q:
		k += 1
		step = q
		q = q / bw
	var ci := 0xf0 - k
	var x1 := right                    # the inner rect's right until a layer moves it
	while step > 0 and step < cost:
		var w2 := mini(((acc % step) * bw) / step, bw)
		draw_rect(Rect2(left + 1, fy, w2, fh), VERNIER[clampi(mini(ci, 0xef) - 0xec, 0, 3)])
		x1 = left + 1 + w2
		ci += 1
		step *= bw
	var tw := twinkle_pick(int(_st.get("cap", 0)), held, int(_st.get("drip", 0)),
		int(_st.get("drip_hold", 0)), vrand if vrand.is_valid() else Callable(_tw_rng))
	if tw >= 0:
		var tt := _chrome("spell_bar_twinkle_%d" % tw)
		if tt != null:
			var at := twinkle_at(x1, fy, bottom - 1, tt.get_width(), tt.get_height())
			draw_texture(tt, Vector2(at), Color(1, 1, 1, MenuStyle.D3D_GHOST_ALPHA))
	var wf := bw
	if cost > 0:
		wf = mini((bw * acc) / cost, bw)
	var tribe := clampi(int(_st.get("tribe", 0)), 0, 3)
	draw_rect(Rect2(left + 1, fy, wf, fh), TRIBE_FILL[tribe])


# Which nine-slice a granted tile rests on (its lit twin is `+ "_down"`). The
# khaki temporary set exists only for spells (0x401fd0); a building has none.
static func plate_for(base: String, temporary: bool) -> String:
	if base == "spell_button" and temporary:
		return "spell_button_temporary_2"
	return base


func _style(granted: bool, unlocked: bool, temporary := false) -> void:
	# An UNGRANTED slot draws no plate HERE. SidePanel lays the engine's own
	# gold SPELL_BUTTON plate under every slot position at 34% — the ghost blend
	# `FUN_00405fc0 @0x40600f` raises for a gadget whose enable flag is clear —
	# so an empty cell reads as panel wallpaper with faint seams, which is what
	# the reference capture shows. (It is NOT a border-only frame: the engine
	# always paints the centre; the wallpaper survives because the whole plate is
	# translucent, not because the middle is missing.)
	if not granted:
		var none := StyleBoxEmpty.new()
		for st in ["normal", "disabled", "pressed", "hover"]:
			add_theme_stylebox_override(st, none)
		return
	# The game's own slot frame — a nine-slice of 8x8 pieces, nearly flat: 1px
	# light top-left, 2px shadow bottom-right. TWO sets are used:
	#   SPELL_BUTTON             821-829, centre rgb(231,179,63)  — gold
	#   SPELL_BUTTON_TEMPORARY_2 510-518, centre rgb(191,179,131) — pale khaki
	#
	# WHICH ONE IS DECODED (2026-08-03) and it is not what this comment used to
	# say. `FUN_00401d10 @0x401fd0` picks the khaki set when the gadget has a
	# glyph, is not the "?" state, and the player's PERMANENT spell mask bit
	# (`(&DAT_00948ca2)[player * 0xe] & (1 << id)`) is CLEAR — while its update
	# `FUN_00402ac0 @0x402ac0` only gives it a glyph at all when
	# `FUN_00497090 @0x497090` finds either that bit or a non-zero charge nibble
	# at `0x00948cb6 + player*0x38 + id`. So khaki means exactly: YOU HOLD
	# CHARGES OF A SPELL YOU DO NOT OWN — a stone head's or a Vault's grant.
	#
	# The old rule here was "single-shot gets the khaki plate", read off a
	# mission-8 capture. It was right about the ART and wrong about the CAUSE:
	# those tiles were khaki because they were temporary grants, and being
	# single-shot merely correlated. Every spell this project grants comes from
	# the level's permanent `.hdr` mask, so nothing is temporary yet and the
	# khaki set is currently unreachable — `temporary` is wired through rather
	# than dropped so the state has somewhere to land when grants exist.
	var plate := plate_for(plate_base, temporary)
	var chrome: StyleBox = PanelChrome.nine_slice(plate)
	if chrome != null:
		add_theme_stylebox_override("normal", chrome)
		add_theme_stylebox_override("disabled", chrome)
		# THE LIT PLATE (DECODED 2026-10-21, popTB `FUN_00405fc0 @0x40603b`):
		# the frame painter takes three descriptors and draws the SECOND
		# whenever the gadget is hovered (`+0x18`) OR pressed (`+0x1c`), the
		# third when `+0x0c`, else the first. The spell page passes
		# 0x575490 / 0x5754a8 / 0x5754c0 (gold 821 / 839 / 830) or, held but
		# not owned, 0x5754d8 / 0x5754f0 / 0x575508 (khaki 510 / 528 / 519)
		# (`0x402035..0x402050`). So a lit tile is the engine's own PALE set —
		# centre (247,215,123) gold, (229,220,214) khaki — the "bright/pale
		# background" the footage shows on a selected tile. It used to be the
		# resting set modulated 1.25x, a guess that happened to look similar.
		var lit: StyleBox = PanelChrome.nine_slice(plate + "_down")
		if lit == null:
			lit = chrome
		# The THIRD set is the hover frame (+0x0c): spell 830 / khaki 519 /
		# building 803 - a lighter plate than the held 839 / 528 / 812.
		var alt_name := "spell_button_temporary" if plate == "spell_button_temporary_2" \
				else plate + "_alt"
		var hov: StyleBox = PanelChrome.nine_slice(alt_name)
		if hov == null:
			hov = chrome
		_plates = {"rest": chrome, "held": lit, "hover": hov}
		_restyle()
		return
	var box := StyleBoxFlat.new()
	box.bg_color = Color(0.79, 0.60, 0.20)
	box.border_color = GOLD_DARK
	box.set_border_width_all(2)
	box.set_corner_radius_all(3)
	if not unlocked:
		box.bg_color = box.bg_color.darkened(0.28)
	add_theme_stylebox_override("normal", box)
	add_theme_stylebox_override("disabled", box)
	var hot := box.duplicate()
	hot.bg_color = box.bg_color.lightened(0.18)
	hot.border_color = Color(0.25, 0.14, 0.02)
	hot.set_border_width_all(3)
	add_theme_stylebox_override("pressed", hot)
	add_theme_stylebox_override("hover", hot)


func _build_sockets(max_charges: int, charges: int, single_shot: bool,
		unlocked: bool) -> void:
	for c in _pips.get_children():
		c.queue_free()
	_pips.visible = max_charges > 0
	for i in range(max_charges):
		var pip := ColorRect.new()
		if i < charges:
			pip.color = SOCKET_SINGLE if single_shot else SOCKET_SPELL
			if not unlocked:
				pip.color = pip.color.darkened(0.45)
		else:
			pip.color = SOCKET_EMPTY
		# DISCRETE pips with tile showing between them. The reference capture's
		# Blast tile carries four separate blue dots ~4 art px across on a ~6 px
		# pitch; drawn edge to edge they merge into one blue bar, which is what
		# ours looked like. Sized in ART pixels times the panel's icon scale so
		# the gap survives at every resolution.
		var px := maxf(art_scale, 1.0)
		pip.custom_minimum_size = Vector2(4.0, 5.0) * px
		pip.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_pips.add_child(pip)
	_pips.add_theme_constant_override("separation", int(maxf(art_scale, 1.0) * 2.0))


# OURS (Ascension's second spell page, sim/CustomSpells.gd): put a texture on
# the tile directly, for art that is not in the converted icon bank.
func set_icon_texture(tex: Texture2D, native := false) -> void:
	if _icon == null:
		return
	_icon.texture = tex
	_icon.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	# `native`: draw the texture at its own pixel size, centred, instead of
	# stretching it over the tile (the page-turn arrow).
	if native:
		_icon.stretch_mode = TextureRect.STRETCH_KEEP_CENTERED
	_dark_icon = tex
	_white_icon = null


func _load_icon(icon_file: String, unlocked: bool) -> void:
	if icon_file == "":
		return
	# Runtime load, not load(): converted PNGs never go through Godot's
	# importer, so an imported resource is invisible to CLI runs (CLAUDE.md).
	var path := "res://gamedata/ui_icons/%s.png" % icon_file
	if not FileAccess.file_exists(path):
		# Building glyphs live with the panel chrome, not the icon bank.
		path = "res://gamedata/ui_chrome/%s.png" % icon_file
		if not FileAccess.file_exists(path):
			return
	var img := Image.load_from_file(path)
	if img == null:
		return
	_icon.texture = ImageTexture.create_from_image(img)
	_icon.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_dark_icon = _icon.texture
	_white_icon = null
	if icon_file.begins_with("button_building_"):
		# hfx 1046-1054: the same glyph in white, drawn while a button is held.
		var wp := "res://gamedata/ui_chrome/%s.png" % icon_file.replace(
				"button_building_", "button_3_building_")
		if FileAccess.file_exists(wp):
			var wi := Image.load_from_file(wp)
			if wi != null:
				_white_icon = ImageTexture.create_from_image(wi)
