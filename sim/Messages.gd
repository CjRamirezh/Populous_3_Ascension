extends RefCounted
#
# The original's IN-GAME MESSAGES: the icon column, the modal message box, the
# one-time hints, and the tooltip bar's text. Decoded 2026-10-12 from
# D3DPopTB.exe; the write-up, address by address, is docs/engine/messages.md.
# This file is the LOGIC — pool, flags, clocks, physics, the box's layout
# arithmetic and its button state. Drawing is ui/MessageLayer.gd.
#
# Three things that look like one:
#
#   * a MESSAGE is a record in a 32-slot pool at 0x00683b92 (stride 0x2d). It
#     is drawn as an ICON that drops down a column just right of the side panel
#     and stacks from the bottom of the screen (FUN_00431c40 is a little
#     gravity-and-bounce sim). Clicking the icon opens its TEXT in the box.
#   * the BOX (state at 0x0089bb81) is modal: while it is open — or opening —
#     the main loop runs FUN_004af640 INSTEAD of the game turn (0x004a5590), so
#     the whole simulation stops until OK. `freezes_sim()`.
#   * a HINT is FUN_00499d90(flag, lang_id): a one-per-game message the engine
#     raises itself (your shaman died, no mana, ...). Half of the flags post a
#     message + box; the other half never do — they put a red line in the
#     TOOLTIP BAR instead and ignore their string argument (FUN_0044d7f0).
#
# Units are the engine's: positions are 16.16 FRACTIONS OF THE SCREEN
# (0x10000 = the full height), converted to pixels only when drawn
# (FUN_0044a1f0 / FUN_0044a210). Lifetimes are in game turns (one sim tick
# here, as for the AI scripts). The icon physics runs once per DRAWN FRAME in
# the engine (it is called from the frame loop FUN_004a4960, not the turn), so
# `frame()` is meant to be stepped at FRAME_HZ, the engine's default
# DrawFrameRateLimit — the same clock the ANIBL textures use here.

const Phys = preload("res://sim/EnginePhysics.gd")

const FRAME_HZ := 40.0                # DrawFrameRateLimit default, 0x4ba39e

const POOL := 32                      # 0x00430bd0's bound of 0x20

# --- msg+0x21 flags --------------------------------------------------------
const F_DELETABLE := 0x1              # type flag; OK/Delete/shift-RMB may remove it
const F_PRESSED := 0x2                # drawn pressed this frame (cleared by the draw)
const F_HOVER := 0x4                  # the pointer is on the icon
const F_DELETE := 0x8                 # removed at the end of this frame
const F_HAS_TEXT := 0x10              # FUN_00430e40 set a string
const F_HAS_ZOOM := 0x20              # FUN_00430e60 set a target
const F_RMB_ZOOM := 0x40              # type flag: a target may be set / RMB zooms
const F_TIMED := 0x80                 # type flag: SET_MSG_TIMEOUT applies
const F_RETURN_MSG_ON_ZOOM := 0x100   # SET_MSG_CREATE_RETURN_MSG_ON_RMB_ZOOM
const F_DELETE_ON_OK := 0x200         # SET_MSG_DELETE_ON_OK
const F_RETURN_ON_OK := 0x400         # SET_MSG_RETURN_ON_OK
const F_DELETE_ON_RMB_ZOOM := 0x800   # SET_MSG_DELETE_ON_RMB_ZOOM
const F_OPEN_ON_RMB_ZOOM := 0x1000    # SET_MSG_OPEN_DLG_ON_RMB_ZOOM
const F_ZOOM_ON_LMB := 0x2000         # SET_MSG_ZOOM_ON_LMB_OPEN_DLG
const F_OPEN_ON_DELETE := 0x4000      # SET_MSG_OPEN_DLG_ON_RMB_DELETE
const F_SHIFT_DELETED := 0x8000
const F_EXPIRED := 0x10000            # aged out (set with F_DELETE by the timer)
const F_AUTO_OPEN := 0x20000          # SET_MSG_AUTO_OPEN_DLG
const F_LANDED := 0x40000             # came to rest this frame
const F_TOUCHING := 0x80000           # resting on/against a neighbour
const F_SAVE_EXIT := 0x100000         # SET_MSG_OK_SAVE_EXIT_DLG
const F_RETURN_ZOOM := 0x200000       # RMB goes BACK to where you were

# --- message types (the table at 0x0059caf8; values from gamedata) ---------
const T_NARRATIVE := 1
const T_OBJECTIVE := 2
const T_INFORMATION := 3
const T_SPELL_ALERT := 4
const T_BATTLE_ALERT := 5
const T_WORSHIP_ALERT := 6
const T_RETURN_ZOOM := 7
const T_PREACH_ALERT := 8
const T_FIREWARRIOR_ALERT := 9

# --- the ALERTS (docs/engine/messages.md "Alerts") --------------------------
# FUN_00431ea0(fight, tribe_a, tribe_b, sub)'s last argument, which is also
# the type record's +0x17 byte that the "already alerted here" walk compares.
const SUB_BATTLE := 1                 # a duel (0x51e2dd) or a new melee (0x51df7c)
const SUB_PREACH := 2                 # a preacher takes a listener (0x43adb7)
const SUB_FIREWARRIOR := 3            # a firewarrior's fireball lands (0x5145ee)
const ALERT_TYPE := {1: T_BATTLE_ALERT, 2: T_PREACH_ALERT, 3: T_FIREWARRIOR_ALERT}  # 0x432130..0x43213e
const ALERT_LOOKAHEAD := 0x800        # 0x431eed passes 0x800: 4 cells along the bearing
const ALERT_FAR_SQ := 0x1000000       # 0x431f4a: alert only from 4096 units (8 cells) out
const ALERT_NEAR_SQ := 0x90           # 0x431fbb / 0x432004 `jle`: 12 half-cells, 6 cells
const DEDUP_TURNS := 200              # FUN_00432160 `mov ..., 200` (x4 under flag 0x800000)
const DEDUP_MASK := 0x3fff            # the turn count's 14 bits; the top two ride along

# 16.16 constants of the physics, FUN_00431c40 / FUN_004314c0.
const GRAVITY := 0x555                # added to the speed every frame
const STOP_SPEED := 0x556             # slower than this, a landing just stops
const COLUMN_X := 0x2800              # 0.15625 of the width: the panel's right edge
const COLUMN_W := 0xccc               # 0.05 of the width
const SCREEN_BOTTOM := 0x10000

# The box's buttons (0x0089bbef.., labels via FUN_004afeb0).
const BTN_OK := 0
const BTN_SAVE := 1
const BTN_EXIT := 2
const BTN_DELETE := 3
const BUTTON_LABEL := {0: 227, 1: 278, 2: 279, 3: 323}   # lang00: OK Save Exit Delete

# Box states (0x0089bb81).
const BOX_CLOSED := 0
const BOX_OPEN := 2
const BOX_OPENING := 3
const BOX_CLOSING := 4

# Sounds (sound event ids, raised through the engine's 0x0048a050).
const SND_MESSAGE := 227              # a message is posted (0x00430df1)
const SND_BOUNCE := 228               # an icon bounces off the stack (0x00431db0)
const SND_CLICK := 106                # an icon or a box button is clicked
const SND_CANT_REACH := 225           # 0x004d9622; the shaman's own is 226

# --- the hints, FUN_00499d90 + FUN_00499f40 --------------------------------
# kind 0 posts an INFORMATION message with the given text and opens the box at
# once; kind 1 puts a red line in the tooltip bar (FUN_0044d7f0) — at the
# shaman (`at` "shaman"), at the pointer's cell ("pointer"), or at the cell the
# player last ordered people to ("order") — and IGNORES the caller's string:
# the text is the one in `tip`. Kind-1 hints are never marked as shown, so
# they repeat every time.
const HINT_TABLE := {
	0x8000: {"kind": 1, "tip": 597, "at": "pointer"},
	0x10000: {"kind": 1, "tip": 598, "at": "shaman"},
	0x20000: {"kind": 1, "tip": 600, "at": "shaman"},
	0x40000: {"kind": 1, "tip": 600, "at": "shaman"},
	0x80000: {"kind": 1, "tip": 601, "at": "shaman"},
	0x100000: {"kind": 1, "tip": 600, "at": "shaman"},
	0x200000: {"kind": 1, "tip": 603, "at": "order"},
	0x8000000: {"kind": 1, "tip": 609, "at": "pointer"},
}
# Every other flag is kind 0: a timed (48-turn), OK-deletes message — except
# 0x4000000, which is neither deletable nor timed and carries user id -255.
const HINT_TIMEOUT := 0x30            # 0x00499e68 passes 0x30
# The engine's own call sites, flag -> lang00 id (docs/engine/messages.md):
const HINT_NO_MANA := 0x200           # 587, 0x004ac1c3
const HINT_KILLED_SHAMAN := 0x400     # 588, 0x004d5eb7
const HINT_SHAMAN_DIED := 0x1000      # 593, 0x004d5ed5
const HINT_DISMANTLE := 0x2000        # 594, 0x0043f3ca
const HINT_BUILDING_LOST := 0x4000    # 595, 0x0040b254
const HINT_LOW_CHARGE := 0x800000     # 605, 0x0041a900
const HINT_POP_MAX := 0x1000000       # 591, 0x004ecdc7
const HINT_WASTING_MANA := 0x4000000  # 1187, 0x0041ab97
const HINT_WATER := 0x8000            # 597, 0x004c2786
const HINT_LB_ON_SHAMAN := 0x10000    # 598, 0x00499d26
const HINT_CANT_REACH := 0x200000     # 603, 0x004d9636
const HINT_LB_BALLOON := 0x8000000    # 609, 0x004c27b6
# The wasting-mana message carries user id 0xff01 (`word +0x1c`), -255 signed.
# The spell tile's right-click retires it (0x49e6b5), see Main._toggle_spell_charging.
const ID_WASTING_MANA := -0xff

var types: Array = []                 # gamedata/messages.json "types"
var script_text: Array = []           # index -> lang00 id (0x005ae310)
var strings: Array = []               # lang00, by id
# Undiscovered Worlds (docs/formats/text-data.md "lang00UW.dat"). D3DPopTBUW
# resolves a text id with FUN_004b6480: id < 5000 -> lang00, else lang00UW
# string id - 5000; its script table (0x005b1228) is the base 156 plus
# 156..173 = 5026..5043. use_uw() selects it for a UW level.
var script_text_base: Array = []
var script_text_uw: Array = []
var strings_uw: Array = []
var uw_string_base := 5000
var uw := false
var thing_tips: Dictionary = {}
var tip_colours: Dictionary = {}

var slots: Array = []                 # POOL entries, null or a record
var current := -1                     # 0x006841e7, the slot the last create filled
var _serial := 0                      # 0x006841e8
var _last_turn := -1                  # 0x00683b84
var game_turn := 0
var rng := 0x1234                     # the engine's 0x0089bc72 ROR-13 LCG
var hints_shown := 0                  # 0x0089b739
# Called with the whole word each time a message hint is marked shown, so the
# owner of the long-lived word (the campaign, or Main's standalone copy) keeps
# it: this object is recreated at every level.
var hints_sink := Callable()
var messages_off := false             # AUTO_MESSAGES OFF: 0x89c669 bit 24
var screen_h := 480                   # pixel rounding of icon heights (0x00430dfd)
var sounds: Array = []                # sound event ids for Main to play
var dedup: Array = []                 # 0x00684132: [target cell, turns word] x16
var spell_alerts := {}                # spell id -> [record +0x35, +0x36] (spells.json)

# Box state.
var box_state := BOX_CLOSED
var box_mode := 0
var box_text := 0                     # lang00 id
var box_msg := -1                     # 0x0089bb86: the slot it shows, -1 none
var box_from_icon := false            # 0x0089bb87: grow out of / back into it
var box_step := 0                     # 0x0089bb88
var box_steps := 8                    # 0x0089d171 = clamp(fps / 5, 4, 16)
var draw_step := 0                    # the step THIS frame's grow/shrink draws
var box_buttons: Array = []
var hovered := -1                     # 0x0098db40 - 1

# Pause reasons (0x0089c6b1): the box sets 0x10; DISABLE_USER_INPUTS 0x80;
# FLYBY_START 0x40; the elimination camera 0x04 (FUN_0041b6d0 state 0,
# the call 0x4af0a0(4) at 0x41b705 - FUN_004af0a0 ORs its argument into
# this word at 0x4af0ca - cleared by FUN_004af1c0(4) at 0x41b859 when the
# flight lands). "Flyby mode" is captioned while any of 0xce is set
# (FUN_00523200, a byte test of [0x89c6b1] against 0xce at 0x523238), so the caption
# shows for the whole elimination flight.
const PAUSE_ELIM := 0x04
const PAUSE_START_CAM := 0x08   # the level-start camera, FUN_0041bae0 (0x41bd1f)
const PAUSE_BOX := 0x10
const PAUSE_FLYBY := 0x40
const PAUSE_SCRIPT := 0x80
const CAPTION_MASK := 0xce
var pause_reasons := 0


func _init() -> void:
	for i in range(POOL):
		slots.append(null)
	for i in range(16):
		dedup.append([Vector2i(-1, -1), 0])
	_load()


func _load() -> void:
	var p := "res://gamedata/messages.json"
	if FileAccess.file_exists(p):
		var d = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Dictionary:
			types = d.get("types", [])
			script_text = d.get("script_text", [])
			script_text_base = script_text
			script_text_uw = d.get("script_text_uw", [])
			uw_string_base = int(d.get("uw_string_base", 5000))
			thing_tips = d.get("thing_tips", {})
			tip_colours = d.get("tooltip", {})
	var l := "res://gamedata/lang00.json"
	if FileAccess.file_exists(l):
		var d2 = JSON.parse_string(FileAccess.get_file_as_string(l))
		if d2 is Dictionary:
			strings = d2.get("strings", [])
	var lu := "res://gamedata/lang00UW.json"
	if FileAccess.file_exists(lu):
		var d4 = JSON.parse_string(FileAccess.get_file_as_string(lu))
		if d4 is Dictionary:
			strings_uw = d4.get("strings", [])
	# The spell table's cast-alert byte and its lifetime (+0x35 / +0x36,
	# tools/convert_spell_table.py). Compiled = runtime: no constant.dat
	# binding reaches either byte (the converter's self-check proves it).
	var sp := "res://gamedata/spells.json"
	if FileAccess.file_exists(sp):
		var d3 = JSON.parse_string(FileAccess.get_file_as_string(sp))
		if d3 is Dictionary:
			for r in d3.get("spells", []):
				# ...and the record's +0x10 / +0x14 hfx glyphs, which the icon
				# draw (0x0049fd94) shows resting / pressed for type 4.
				var g: Array = r.get("tile_glyph", [0, 0, 0])
				spell_alerts[int(r.get("id", -1))] = [int(r.get("cast_alert", 0)),
					int(r.get("cast_alert_life", 0)), int(g[0]), int(g[2])]


func loaded() -> bool:
	return types.size() >= 10 and not strings.is_empty()


# FUN_004b6480 (D3DPopTBUW): a signed compare against 0x1388 (>= takes the other table) -> the lang00UW table.
# The base exe has no such test (its draw, 0x005259e3, indexes lang00 alone),
# so the UW branch applies only on a UW level.
func text(id: int) -> String:
	if uw and id >= uw_string_base:
		var k := id - uw_string_base
		return String(strings_uw[k]) if k < strings_uw.size() else ""
	return String(strings[id]) if id >= 0 and id < strings.size() else ""


# A UW level runs the UW exe's tables: its script text table and the
# id >= 5000 strings. Base levels keep the base game's.
func use_uw(on: bool) -> void:
	uw = on and not script_text_uw.is_empty() and not strings_uw.is_empty()
	script_text = script_text_uw if uw else script_text_base


func type_rec(t: int) -> Dictionary:
	return types[t] if t >= 0 and t < types.size() else {}


# The engine's RNG step as 0x00430d87 inlines it: x = x*0x24a1 + 0x24df, then
# rotate right 13. 32-bit unsigned throughout.
func _rand() -> int:
	var x := (rng * 0x24a1 + 0x24df) & 0xffffffff
	rng = ((x >> 13) | (x << 19)) & 0xffffffff
	return rng


func count() -> int:
	var n := 0
	for m in slots:
		if m != null:
			n += 1
	return n


# --- the B list: oldest first (FUN_00431a80) --------------------------------
# Rebuilt on every create and delete by repeatedly taking the highest +0x00
# (age) among the unlinked; equal ages keep slot order. The A list is its
# reverse. Physically: index 0 rests at the BOTTOM of the column, and each
# later entry sits on the one before it.
func order() -> Array:
	var out: Array = []
	for i in range(POOL):
		if slots[i] != null:
			out.append(i)
	out.sort_custom(func(a, b):
		var ma: Dictionary = slots[a]
		var mb: Dictionary = slots[b]
		if int(ma.age) != int(mb.age):
			return int(ma.age) > int(mb.age)
		return a < b)
	return out


# --- creation: FUN_00430bd0 --------------------------------------------------
func create(t: int) -> int:
	current = -1
	var tr := type_rec(t)
	if tr.is_empty() or t == 0:
		return -1
	var slot := -1
	for i in range(POOL):
		if slots[i] == null:
			slot = i
			break
	if slot < 0:
		# Full: evict the OLDEST deletable one (+0x00 max, flag 1).
		var best := -1
		var best_age := 0
		for i in range(POOL):
			var m = slots[i]
			if m != null and (int(m.flags) & F_DELETABLE) != 0 and int(m.age) > best_age:
				best_age = int(m.age)
				best = i
		if best < 0:
			best = 0
		_evict(best)
		slot = best
	var cap := int(tr.get("max_live", 0))
	if cap != 0 and _live_of(t) >= cap:
		# One more of a capped type evicts that type's oldest.
		var best := -1
		var best_age := -1
		for i in range(POOL):
			var m = slots[i]
			if m != null and int(m.type) == t and int(m.age) > best_age:
				best_age = int(m.age)
				best = i
		if best >= 0:
			_evict(best)
	var base: int = (int(tr.fall_speed) << 16) / 480
	var h: int = (int(tr.height) << 16) / 480
	if (_pix_y(h) & 1) != 0:
		h += 0x88                          # 0x00430e09: an even pixel height
	slots[slot] = {
		"age": 0, "y": 0, "h": h,
		"vel": base + int(_rand() % maxi(1, base / 2)),
		"life": int(tr.life), "text": -1,
		"target": Vector2i(-1, -1), "target_angle": -1,
		"ret": Vector2i(-1, -1), "ret_angle": 0,
		"id": _serial, "spell": 0, "tribe": 0,
		"type": t, "flags": int(tr.flags),
	}
	_serial = (_serial + 1) & 0xffff
	sounds.append(SND_MESSAGE)
	current = slot
	return slot


func _live_of(t: int) -> int:
	var n := 0
	for m in slots:
		if m != null and int(m.type) == t:
			n += 1
	return n


func _pix_y(frac: int) -> int:
	return (screen_h / 2 + screen_h * frac) >> 16


# Remove a record. A non-expired ALERT with a sub-kind leaves its target in the
# dedup memory (FUN_00432160) so the same fight does not re-alert at once.
# Every delete path tests the same two things (0x430c64/0x430d10/0x43100f/
# 0x4318e1): the TYPE's +0x17 sub-kind is set — types 5, 8 and 9 only, so a
# spell or worship alert is never remembered — and `+0x23 & 1`, i.e. flag
# 0x10000 (aged out), is clear. An icon you clicked away or that a newer one
# evicted is remembered; one that simply timed out is not.
func _evict(i: int) -> void:
	var m = slots[i]
	if m == null:
		return
	var tr := type_rec(int(m.type))
	if int(tr.get("subkind", 0)) != 0 and (int(m.flags) & F_EXPIRED) == 0:
		_remember(m)
	slots[i] = null
	if box_msg == i:
		box_msg = -1


# FUN_00432160. With fewer than 16 live entries (the count at 0x6841e4) the
# FIRST free one is taken; with 16, the one with the FEWEST turns left (first
# wins a tie). The new count is 200 turns — x4 under message flag 0x800000,
# which nothing in 1.02 sets (no writer of it anywhere in the exe) — and the
# word's top two bits are carried over from the entry's previous tenant.
func _remember(m: Dictionary) -> void:
	var k := -1
	for j in range(dedup.size()):
		if (int(dedup[j][1]) & DEDUP_MASK) == 0:
			k = j
			break
	if k < 0:
		var low := 0xfffffff
		for j in range(dedup.size()):
			if (int(dedup[j][1]) & DEDUP_MASK) < low:
				low = int(dedup[j][1]) & DEDUP_MASK
				k = j
	var n := (int(dedup[k][1]) & 0xc000) | DEDUP_TURNS
	if (int(m.flags) & 0x800000) != 0:
		n = ((n << 2) & 0xffff) | (n & 0xc000)
	dedup[k] = [m.target, n]


func dedup_live() -> int:
	var n := 0
	for d in dedup:
		if (int(d[1]) & DEDUP_MASK) != 0:
			n += 1
	return n


# --- the ALERTS ---------------------------------------------------------------
#
# Map words: a message's target, its return point and a dedup entry are each
# a word whose low byte is the X byte and whose high byte the Y byte of a
# position's `(v >> 8) & 0xfe` — two per cell, always even. We keep CELLS in
# the records; these convert, exactly, for the engine's distance tests.
static func cell_word(c: Vector2i) -> int:
	if c.x < 0 or c.y < 0:
		return 0                          # a record that never had one is zero
	return ((c.x * 2) & 0xfe) | (((c.y * 2) & 0xfe) << 8)


static func word_cell(w: int) -> Vector2i:
	return Vector2i((w & 0xfe) >> 1, ((w >> 8) & 0xfe) >> 1)


# A position (16-bit units, 512 to a cell) to the map word's cell.
static func pos_cell(x: int, y: int) -> Vector2i:
	return Vector2i((x >> 9) & 127, (y >> 9) & 127)


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 0x10000 if v >= 0x8000 else v


# FUN_00450450(a, b): dx^2 + dy^2 of two positions read as SIGNED words, each
# |d| over 0x8000 folded to 0x10000 - |d| (the torus). The sum is a 32-bit
# `lea`, so the one input that reaches 2^31 — |d| = 0x8000 on both axes, the
# far side of the world — comes back NEGATIVE, and the caller's signed
# signed compare against 0x1000000 (>= is far) reads it as near. Faithful; the oracle pins it.
static func world_dist2(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := _s16(bx) - _s16(ax)
	var dy := _s16(by) - _s16(ay)
	if absi(dx) > 0x8000:
		dx = 0x10000 - absi(dx)
	if absi(dy) > 0x8000:
		dy = 0x10000 - absi(dy)
	var r := (dx * dx + dy * dy) & 0xffffffff
	return r - 0x100000000 if r >= 0x80000000 else r


# FUN_00450590(a, b) on two map words: the same with bytes, folded at 0x80.
static func map_dist2(a: int, b: int) -> int:
	var dx := (b & 0xff) - (a & 0xff)
	var dy := ((b >> 8) & 0xff) - ((a >> 8) & 0xff)
	if absi(dx) > 0x80:
		dx = 0x100 - absi(dx)
	if absi(dy) > 0x80:
		dy = 0x100 - absi(dy)
	return dx * dx + dy * dy


# FUN_00431ea0(fight, tribe_a, tribe_b, sub) — THE BATTLE ALERT. `pos` is the
# fight thing's own position (+0x3d/+0x3f): the duel's or melee's, the
# preacher's, the firewarrior's. `camera` and `bearing` are the LOCAL player's
# camera record +0x24/+0x26 and +0x32. Returns the slot made, or -1.
#
#   1. one of the two tribes must be the local player's (0x431ebc);
#   2. the fight must be at least 4096 units from the point 0x800 AHEAD of
#      the camera along its bearing (FUN_004e6a70 then FUN_00450450) — you are
#      not told about a fight you are already looking at;
#   3. no live message of the same sub-kind may have its target within 0x90
#      of the fight's map word — six cells (the list walk at 0x431f95);
#   4. nor any live entry of the 16-entry memory of alerts recently removed,
#      whatever their sub-kind (0x431fed);
#   5. then the type for the sub-kind, the target (zoom angle -1: keep the
#      bearing), the return point (where the camera is now) and the tribe —
#      the OTHER one, + 1 (0x43211d..0x43214c).
# The engine also skips the lot while `[0x89c66d] & 8`; nothing in 1.02 ever
# sets that bit (one `and` clears it at 0x42c978), so it is not modelled.
func battle_alert(pos: Vector2i, tribe_a: int, tribe_b: int, sub: int,
		local: int, camera: Vector2i, bearing: int) -> int:
	if tribe_a != local and tribe_b != local:
		return -1
	var ahead := Phys.move(camera.x & 0xffff, camera.y & 0xffff, bearing,
		ALERT_LOOKAHEAD)
	if world_dist2(pos.x, pos.y, ahead.x, ahead.y) < ALERT_FAR_SQ:
		return -1
	var w := cell_word(pos_cell(pos.x, pos.y))
	for m in slots:
		if m != null and int(type_rec(int(m.type)).get("subkind", 0)) == sub \
				and map_dist2(w, cell_word(m.target)) <= ALERT_NEAR_SQ:
			return -1
	for d in dedup:
		if (int(d[1]) & DEDUP_MASK) != 0 and map_dist2(w, cell_word(d[0])) <= ALERT_NEAR_SQ:
			return -1
	var t := int(ALERT_TYPE.get(sub, 0))
	var s := create(t)
	if s < 0:
		return -1
	var m: Dictionary = slots[s]
	if (int(type_rec(t).get("flags", 0)) & F_RMB_ZOOM) != 0:
		m.flags = int(m.flags) | F_HAS_ZOOM
		m.ret = pos_cell(camera.x, camera.y)
		m.ret_angle = bearing & 0xffff
		m.target = pos_cell(pos.x, pos.y)
		m.target_angle = -1
	m.tribe = (tribe_b if tribe_a == local else tribe_a) + 1
	return s


# THE SPELL-CAST ALERT: the tail of the spell thing's create FUN_004c14c0
# (0x004c1834..0x004c1898) and its twin FUN_004c3230 (the direct cast,
# command 0x84). A caster who is not the local player, a spell whose record
# +0x35 is set, then FUN_00430f70 — the spell, the tribe + 1 and, the type
# being timed, the record's +0x36 as the life — and FUN_00430e60 with the
# spell thing's position (the cast point) and angle -1.
func spell_alert(owner: int, spell: int, pos: Vector2i, local: int,
		camera: Vector2i, bearing: int) -> int:
	if owner == local:
		return -1
	var a: Array = spell_alerts.get(spell, [0, 0, 0, 0])
	if int(a[0]) == 0:
		return -1
	var s := create(T_SPELL_ALERT)
	if s < 0:
		return -1
	var m: Dictionary = slots[s]
	m.spell = spell & 0xff
	m.tribe = (owner + 1) & 0xff
	if (int(type_rec(T_SPELL_ALERT).get("flags", 0)) & F_TIMED) != 0:
		m.life = int(a[1]) & 0xffff
	set_zoom(s, pos_cell(pos.x, pos.y), -1, pos_cell(camera.x, camera.y),
		bearing & 0xffff)
	return s


# --- the setters the scripts and the hints use -------------------------------
func set_text(slot: int, lang_id: int) -> void:          # FUN_00430e40
	if slot < 0 or slots[slot] == null:
		return
	slots[slot].text = lang_id
	slots[slot].flags = int(slots[slot].flags) | F_HAS_TEXT


func set_timeout(slot: int, turns: int) -> void:         # FUN_00430f30
	if slot < 0 or slots[slot] == null:
		return
	if (int(slots[slot].flags) & F_TIMED) != 0:
		slots[slot].life = turns & 0xffff


# FUN_00430e60: only on a type with the RMB-zoom flag. The return point is
# where the player's camera is NOW.
func set_zoom(slot: int, cell: Vector2i, angle: int, camera_cell: Vector2i,
		camera_angle: int) -> void:
	if slot < 0 or slots[slot] == null:
		return
	var m: Dictionary = slots[slot]
	if (int(m.flags) & F_RMB_ZOOM) == 0:
		return
	m.flags = int(m.flags) | F_HAS_ZOOM
	m.ret = camera_cell
	m.ret_angle = camera_angle
	m.target = cell
	m.target_angle = angle


func set_flag(slot: int, flag: int, on := true) -> void:
	if slot < 0 or slots[slot] == null:
		return
	if on:
		slots[slot].flags = int(slots[slot].flags) | flag
	else:
		slots[slot].flags = int(slots[slot].flags) & ~flag


# KILL_ALL_MSG_ID (FUN_0048ed50): every message carrying that user id goes.
func kill_id(id: int) -> void:
	for i in range(POOL):
		var m = slots[i]
		if m != null and int(m.id) == id:
			_evict(i)


# CLEAR_ALL_MSG (FUN_00431040): not an instant wipe. Every live message gets a
# lifetime of 3x a random PERMUTATION of 1..n, so they go one at a time, in a
# shuffled order, over 3n turns. (The list order is age-sorted, so the
# permutation is assigned oldest-first.)
func clear_all() -> void:
	var n := count()
	if n == 0:
		return
	var perm: Array = []
	perm.resize(n)
	perm.fill(0)
	perm[n - 1] = n
	var left := n - 1
	var v := 1
	while left != 0:
		var r := _rand() % left
		var tries := 0
		while tries < n:
			if r >= n:
				r = 0
			if int(perm[r]) == 0:
				left -= 1
				perm[r] = v
				break
			tries += 1
			r += 1
		v += 1
	var k := 0
	for i in order():
		slots[i].life = int(perm[k]) * 3
		k += 1


# --- the script commands ------------------------------------------------------
# CREATE_MSG_NARRATIVE / OBJECTIVE / INFORMATION take an index into the script
# text table (0x005ae310), not a lang00 id. Returns the slot or -1.
func script_create(t: int, index: int) -> int:
	if messages_off:                    # a byte test of [0x89c66c] bit 1 at 0x48de8b
		return -1
	if index < 0 or index >= script_text.size():
		return -1
	var s := create(t)
	if s >= 0:
		set_text(s, int(script_text[index]))
	return s


# CREATE_MSG_INFORMATION_ZOOM idx x y angle (FUN_00491040): an information
# message that zooms on LMB, opens on RMB, returns on OK and deletes on OK,
# with a 3000-turn life.
func script_create_zoom(index: int, cell: Vector2i, angle: int,
		camera_cell: Vector2i, camera_angle: int) -> int:
	var s := script_create(T_INFORMATION, index)
	if s < 0:
		return -1
	set_zoom(s, cell, angle, camera_cell, camera_angle)
	set_timeout(s, 3000)
	set_flag(s, F_OPEN_ON_RMB_ZOOM | F_ZOOM_ON_LMB | F_DELETE_ON_OK | F_RETURN_ON_OK)
	return s


# --- the hints: FUN_00499d90 ----------------------------------------------------
# Returns {} when nothing is shown; {"tooltip": lang_id, "at": ...} for a
# kind-1 hint (the caller draws the red tooltip); {"slot": n} for a message.
func hint(flag: int, lang_id: int) -> Dictionary:
	if (hints_shown & flag) != 0:
		return {}
	var h: Dictionary = HINT_TABLE.get(flag, {})
	if not h.is_empty():
		# Kind 1: never marked shown (FUN_00499f40's out-param is 0 for these).
		return {"tooltip": int(h.tip), "at": String(h.at)}
	hints_shown |= flag
	if hints_sink.is_valid():
		hints_sink.call(hints_shown)
	var s := create(T_INFORMATION)
	if s < 0:
		return {}
	set_text(s, lang_id)
	if flag == HINT_WASTING_MANA:
		slots[s].flags = int(slots[s].flags) & ~(F_DELETABLE | F_DELETE_ON_OK)
		slots[s].id = ID_WASTING_MANA
	else:
		set_timeout(s, HINT_TIMEOUT)
		slots[s].flags = int(slots[s].flags) | F_DELETE_ON_OK
	slots[s].flags = int(slots[s].flags) | F_AUTO_OPEN
	return {"slot": s}


# FUN_00499970, the once-only gate of the "wasting Mana" advice: the level
# number [0x89c6dd] strictly between 5 and 11 (signed compares against 5 and 0xb)
# and the option-word bit `[0x895da8] & 0x1000000` clear.
static func wasting_gate(level: int, shown: bool) -> bool:
	return level > 5 and level < 11 and not shown


# The option bit itself. It lives in the engine's option word (0x895da8), not in
# the hints-shown word (0x89b739) that FUN_00499d90 keeps; whether the word
# survives a restart is NOT decoded, so ours lasts the process.
var wasting_shown := false


# 0x41ab7f..0x41aba1, called when the commit finds mana being wasted: when the
# gate passes the bit is set and hint 1187 is asked for. Returns FUN_00499d90's
# answer ({} when nothing is shown), so Main can draw it like any other hint.
func wasting_mana(level: int) -> Dictionary:
	if not wasting_gate(level, wasting_shown):
		return {}
	wasting_shown = true
	return hint(HINT_WASTING_MANA, 1187)


# --- per game turn and per frame: FUN_004314c0 ----------------------------------
# `turn()` is the part that only happens when the turn counter has moved; the
# engine folds both into its per-frame routine, testing `turn != last`.
func set_turn(t: int) -> void:
	game_turn = t


# One drawn frame. `pointer` is in PIXELS of a `screen` that the caller sizes;
# returns a dictionary of things the caller has to act on:
#   "open": slot     a message's box should open now (auto-open)
#   "hover": slot    the pointer is on an icon (its tooltip shows)
func frame(screen: Vector2i, pointer: Vector2) -> Dictionary:
	var out := {}
	screen_h = screen.y
	var turned := game_turn != _last_turn
	if turned:
		_last_turn = game_turn
	hovered = -1
	if count() > 0:
		_physics()
		var any_delete := false
		var opened := -1
		var cx0 := _px_x(screen.x, COLUMN_X)
		var cw := _px_x(screen.x, _column_w(screen.x))
		var in_column := pointer.x >= cx0 and pointer.x < cx0 + cw
		var hover_found := false
		for i in order():
			var m: Dictionary = slots[i]
			if turned:
				m.age = int(m.age) + 1
			if (int(m.flags) & F_DELETE) == 0:
				if turned and int(m.life) != 0:
					m.life = int(m.life) - 1
					if int(m.life) == 0:
						m.flags = int(m.flags) | F_DELETE | F_EXPIRED
						any_delete = true
			else:
				any_delete = true
			var f := int(m.flags)
			if opened < 0 and (f & F_AUTO_OPEN) != 0 and (f & (F_LANDED | F_TOUCHING)) != 0:
				m.flags = f & ~F_AUTO_OPEN
				if (f & F_HAS_TEXT) != 0:
					opened = i
					open_box(_box_mode(f), int(m.text), i, true)
					m.flags = int(m.flags) | F_PRESSED
			m.flags = int(m.flags) & ~F_HOVER
			# The hover test skips everything while a DIFFERENT message's box
			# is up (0x004317f2).
			if in_column and not hover_found and (not is_box_up() or box_msg == i):
				var y0 := _pix_y(int(m.y))
				var hh := _pix_y(int(m.h))
				if pointer.y >= y0 and pointer.y < y0 + hh:
					hover_found = true
					hovered = i
					m.flags = int(m.flags) | F_HOVER
		if opened >= 0:
			out["open"] = opened
		if any_delete:
			for i in range(POOL):
				if slots[i] != null and (int(slots[i].flags) & F_DELETE) != 0:
					_evict(i)
	# 0x431913: per turn, every live memory entry counts its 14 bits down
	# (the top two ride along), after this frame's deletes have filed theirs.
	if turned:
		for d in dedup:
			var n := int(d[1])
			if (n & DEDUP_MASK) != 0:
				d[1] = (n & ~DEDUP_MASK) | ((n & DEDUP_MASK) - 1)
	if hovered >= 0:
		out["hover"] = hovered
	_box_frame()
	return out


static func _px_x(w: int, frac: int) -> int:
	return (w * frac) >> 16


# 0x004314e7: the column is 0.05 of the width, nudged by 0x66 when that comes
# out an odd number of pixels.
static func _column_w(w: int) -> int:
	return COLUMN_W + (0x66 if (_px_x(w, COLUMN_W) & 1) != 0 else 0)


# The icon's rect in PIXELS of a w x h screen.
func icon_rect(i: int, screen: Vector2i) -> Rect2i:
	var m = slots[i]
	if m == null:
		return Rect2i()
	var x := _px_x(screen.x, COLUMN_X)
	var w := _px_x(screen.x, _column_w(screen.x))
	var y := (screen.y / 2 + screen.y * int(m.y)) >> 16
	var h := (screen.y / 2 + screen.y * int(m.h)) >> 16
	return Rect2i(x, y, w, h)


# The TRIBE STRIP on an alert icon (FUN_0049f9c0, 0x0049fb4d..0x0049fc75), in
# the icon rect's pixels: an inset `m = max(w/16, 3)` from the sides and the
# bottom, `max(h/8, 5)` tall. Drawn when msg+0x1f (tribe + 1) is set, in
# byte +0 of the tribe's record in the colour table 0x5a89c8 (stride 5 —
# 219/244/237/227, the minimap ring's indices) — twice: once FILLED under
# render flag 0x10 (FUN_00516a00: alpha 0x100 - [0x5da07c], and that global
# is 85 everywhere but inside one save/restore bracket, so 171/255), once as
# a 1-px OUTLINE under flag 4 (FUN_005168e0: four 1-px fills, opaque). The
# divides are signed (`cdq ; and edx, 0xf ; add ; sar 4`), toward zero.
const STRIP_FILL_ALPHA := 0x100 - 85  # 171: FUN_00516a00 with [0x5da07c] = 85

static func strip_rect(icon: Rect2i) -> Rect2i:
	var w := icon.size.x
	var h := icon.size.y
	var m := maxi(w / 16, 3)
	var sh := maxi(h / 8, 5)
	var sw := w - 2 * m
	return Rect2i(icon.position.x + (w - sw) / 2, icon.position.y + h - m - sh, sw, sh)


# The zoom CORNER (0x0049fb14): a message with a target (flag 0x20) gets hfx
# 177 — the little folded corner — with its right edge one pixel in from the
# icon's and its top on the icon's top. (The `idiv` by 5 just before it is
# dead: its quotient is overwritten by the next load.)
static func corner_pos(icon: Rect2i, sprite_w: int) -> Vector2i:
	return Vector2i(icon.position.x + icon.size.x - 1 - sprite_w, icon.position.y)


# FUN_00431c40: every icon falls under gravity, lands on the one below (or the
# bottom of the screen), and a hard landing either bounces it back up or — if
# something further down the stack is still moving — hands that one the
# momentum instead (a Newton's cradle down the column).
func _physics() -> void:
	var b := order()
	for k in range(b.size()):
		var m: Dictionary = slots[b[k]]
		m.y = int(m.y) + int(m.vel)
		var f := int(m.flags) & ~F_LANDED
		m.flags = f
		var vel := int(m.vel)
		var bounce := int(type_rec(int(m.type)).get("bounce", 0))
		if vel != 0:
			if vel < 1:
				# Rising: stopped by the icon above.
				if k + 1 < b.size():
					var up: Dictionary = slots[b[k + 1]]
					var ceil := int(up.y) + int(up.h)
					if int(m.y) <= ceil:
						m.flags = int(m.flags) | F_TOUCHING
						m.y = ceil
						if vel > -STOP_SPEED:
							m.vel = 0
							m.flags = int(m.flags) | F_LANDED
						else:
							var j := k + 1
							while j + 1 < b.size():
								var a: Dictionary = slots[b[j]]
								var nx: Dictionary = slots[b[j + 1]]
								if int(a.y) <= int(nx.y) + int(nx.h):
									j += 1
								else:
									break
							slots[b[j]].vel = _scale8(bounce, vel)
							m.vel = 0
			else:
				# Falling: the floor is the icon below, or the screen bottom.
				var floor_y := SCREEN_BOTTOM
				if k > 0:
					floor_y = int(slots[b[k - 1]].y)
				floor_y -= int(m.h)
				if floor_y <= int(m.y):
					m.flags = int(m.flags) | F_TOUCHING
					m.y = floor_y
					if vel < STOP_SPEED:
						m.vel = 0
						m.flags = int(m.flags) | F_LANDED
					else:
						var j := k - 1
						var mover := -1
						while j >= 0:
							var a: Dictionary = slots[b[j]]
							var below_y := SCREEN_BOTTOM if j == 0 else int(slots[b[j - 1]].y)
							if below_y - int(a.h) <= int(a.y):
								j -= 1
							else:
								mover = j
								break
						if mover >= 0:
							slots[b[mover]].vel = _scale8(bounce, vel)
							m.vel = 0
						else:
							m.vel = -_scale8(bounce, vel)
							sounds.append(SND_BOUNCE)
		# LAB_00431dc8: every path ends here, a stopped icon included — so a
		# resting icon is pushed into its floor and snapped back each frame,
		# which is what keeps F_LANDED set while it sits there.
		m.vel = int(m.vel) + GRAVITY


# `(v + (v >> 31 & 0xff)) >> 8`: a signed divide by 256, toward zero.
static func _scale8(k: int, v: int) -> int:
	var p := k * v
	return -((-p) >> 8) if p < 0 else p >> 8


# --- the box ------------------------------------------------------------------
# FUN_004af440's mode from the message's flags (0x004316f0 / 0x0043132c):
# 1 OK/Save/Exit, 2 OK/Delete (a deletable message that OK keeps), 0 OK only.
static func _box_mode(f: int) -> int:
	if (f & F_SAVE_EXIT) != 0:
		return 1
	if (f & F_DELETABLE) != 0 and (f & F_DELETE_ON_OK) == 0:
		return 2
	return 0


static func buttons_for(mode: int) -> Array:
	match mode:
		1:
			return [BTN_OK, BTN_SAVE, BTN_EXIT]
		2:
			return [BTN_OK, BTN_DELETE]
	return [BTN_OK]


func open_box(mode: int, lang_id: int, slot := -1, from_icon := false) -> void:
	box_mode = mode
	box_text = lang_id
	box_buttons = buttons_for(mode)
	box_msg = slot
	box_from_icon = from_icon and slot >= 0
	box_step = 0
	box_state = BOX_OPENING if box_from_icon else BOX_OPEN
	pause_reasons |= PAUSE_BOX


# The sim stops while the box is OPEN or OPENING, not while it shrinks away.
func is_box_up() -> bool:
	return box_state == BOX_OPEN or box_state == BOX_OPENING


func freezes_sim() -> bool:
	return is_box_up()


# THE BOX PAUSES THE GAME (DECODED 2026-10-21, docs/engine/decodes/
# message_box_pause.md). FUN_004af640 — what the main loop runs INSTEAD of
# the game turn while the box is up — opens with `if !([0x89c661] & 2):
# FUN_00479f00(10, local_tribe, 1)`: the PAUSE command, the same one the pause
# menu sends. Bit 1 of 0x89c661 is the only gate of the animation stepper
# FUN_004ee770, so every person's sprite frame (and the portrait that shows
# the shaman's) FREEZES under the box. OK, Delete and Exit
# (FUN_004af780, 0x4af888 / 0x4af978 / 0x4afa11) send command 10 with 0.
# Footage: the 1080p let's play 208.9-212.7 s, 0 changed pixels on the
# praying braves and the portrait while the box is up.
var game_paused := false


# FUN_004af640, once per turn the box holds the game.
func box_turn() -> void:
	if is_box_up():
		game_paused = true


func caption_on() -> bool:
	return (pause_reasons & CAPTION_MASK) != 0


# FUN_004afa70, then the draw's own step (0x0052593e): the grow animation runs
# box_steps+1 drawn frames, the shrink the same back down.
func _box_frame() -> void:
	if box_state == BOX_OPENING and box_step > box_steps:
		box_state = BOX_OPEN
		box_step = box_steps
	elif box_state == BOX_CLOSING and box_step < 0:
		box_state = BOX_CLOSED
		box_step = 0
	draw_step = box_step
	if box_state == BOX_OPENING:
		box_step += 1
	elif box_state == BOX_CLOSING:
		box_step -= 1


# A button (FUN_004af780). Returns what the caller must do besides closing:
# {"camera": cell, "angle": a} for RETURN_ON_OK, {"exit": true} for Exit.
func press_button(b: int) -> Dictionary:
	sounds.append(SND_CLICK)
	var out := {}
	match b:
		BTN_SAVE:
			out["save"] = true                # 0x004af852: the save prompt
			return out
		BTN_EXIT:
			out["exit"] = true
		BTN_DELETE:
			if box_msg >= 0 and slots[box_msg] != null:
				slots[box_msg].flags = int(slots[box_msg].flags) | F_DELETE_ON_OK
	out.merge(_close_box_ok())
	if b == BTN_EXIT:
		# Case 2 (0x4af946): `[0x89bb83] = 2` makes the tail close the box AT
		# ONCE (state 0 over the icon's 4, 0x4af9a7) and post action 0x9b — the
		# ESC action, which opens the pause menu (Main._action_9b).
		box_state = BOX_CLOSED
	return out


# Action 0xb0 (0x4ab959), the box's ENTER key (sim/InputLock.gd): the OK
# path with no click sound, while the box is open or growing.
func enter_ok() -> Dictionary:
	if not is_box_up():
		return {}
	return _close_box_ok()


func _close_box_ok() -> Dictionary:
	var out := {}
	if box_msg >= 0 and slots[box_msg] != null:
		out.merge(_on_ok(box_msg))
	box_state = BOX_CLOSING if box_from_icon else BOX_CLOSED
	if box_state == BOX_CLOSING:
		box_step = box_steps
	pause_reasons &= ~PAUSE_BOX
	game_paused = false                    # FUN_00479f00(10, tribe, 0)
	return out


# FUN_00431bb0.
func _on_ok(i: int) -> Dictionary:
	var m: Dictionary = slots[i]
	var out := {}
	var f := int(m.flags)
	if (f & F_RETURN_ON_OK) != 0 and (f & F_HAS_ZOOM) != 0:
		out = {"camera": m.ret, "angle": int(m.ret_angle)}
	if (f & F_DELETABLE) != 0 and (f & F_DELETE_ON_OK) != 0:
		m.flags = f | F_DELETE | F_PRESSED
	return out


# An icon click (FUN_00431140). `right` is button 0xf1, `shift` its modifier.
# Returns {} when no icon was hit; else what the caller must do:
# {"camera": cell, "angle": a} to move the view.
func click_icon(i: int, right: bool, shift: bool) -> Dictionary:
	if i < 0 or slots[i] == null:
		return {}
	sounds.append(SND_CLICK)
	var m: Dictionary = slots[i]
	var f := int(m.flags)
	var show := false
	var zoom := false
	var back := false
	var delete := false
	var out := {"hit": true}
	if not right:
		show = true
		zoom = (f & F_ZOOM_ON_LMB) != 0
	elif not shift:
		back = (f & F_RETURN_ZOOM) != 0
		zoom = (f & F_RMB_ZOOM) != 0
		show = (f & F_OPEN_ON_RMB_ZOOM) != 0
	else:
		delete = true
		show = (f & F_OPEN_ON_DELETE) != 0
	if back:
		show = false
		zoom = false
		out["camera"] = m.ret
		out["angle"] = int(m.ret_angle)
		m.flags = int(m.flags) | F_PRESSED
		if (f & F_DELETE_ON_RMB_ZOOM) != 0:
			delete = true
	if zoom and (int(m.flags) & F_HAS_ZOOM) != 0:
		out["camera"] = m.target
		out["angle"] = int(m.target_angle)
		m.flags = int(m.flags) | F_PRESSED
		if (int(m.flags) & F_RETURN_MSG_ON_ZOOM) != 0:
			delete = false
			m.flags = int(m.flags) | F_RETURN_ZOOM
		elif (int(m.flags) & F_DELETE_ON_RMB_ZOOM) != 0:
			delete = true
	if show and (int(m.flags) & F_HAS_TEXT) != 0:
		open_box(_box_mode(int(m.flags)), int(m.text), i, true)
		m.flags = int(m.flags) | F_PRESSED
	if delete and (int(m.flags) & F_DELETABLE) != 0:
		m.flags = int(m.flags) | F_DELETE | (F_SHIFT_DELETED if right and shift else 0)
	return out


# --- the box's LAYOUT: FUN_004afb00 + FUN_004afee0 ----------------------------
# Pure arithmetic on PIXELS. `view` is the 3D view's rect (the screen minus
# the side panel, FUN_00417270); `font` is {width: Callable(String) -> int,
# a_w: int, a_h: int} — the engine measures everything with the letter A
# (FUN_00527b10/0x41, FUN_00527b40/0x41); `tile` the 16x16 box tile.
static func box_layout(view: Rect2i, lang_text: String, buttons: Array,
		font: Dictionary, tile := Vector2i(16, 16),
		labels := {}) -> Dictionary:
	var vw := view.size.x
	var vh := view.size.y
	var a_w: int = int(font.a_w)
	var a_h: int = int(font.a_h)
	var width_of: Callable = font.width
	# FUN_004afee0: the wrap width is the view minus 12/32 of it, rounded so
	# the arithmetic matches `w - ((w*12) >> 5)` exactly — 338 at a 540 view,
	# which is what makes "...must destroy the" fit on one line.
	var wrap := vw - ((vw * 12) >> 5)
	var lines := wrap_text(lang_text, wrap, width_of)
	var text_h := a_h * lines.size()
	var btn_h := (a_h * 22) >> 4
	var pad := (a_w * 32) >> 4
	var gap := (a_w * 48) >> 4
	var margin := (a_w * 24) >> 4
	var widths: Array = []
	var total := 0
	for b in buttons:
		var w: int = int(width_of.call(String(labels.get(b, "")))) + pad * 2
		widths.append(w)
		total += w
	total += gap * (buttons.size() - 1)
	var inner := maxi(wrap, total)
	var cols := (margin * 4 + tile.x - 1 + inner) / tile.x
	var rows := (margin * 5 + tile.y + btn_h - 1 + text_h) / tile.y
	var bx := view.position.x + (vw - cols * tile.x) / 2
	var by := view.position.y + (vh >> 5)
	var box := Rect2i(bx, by, cols * tile.x, rows * tile.y)
	var tx := bx + (box.size.x - wrap) / 2
	var ty := by + ((a_h * 22) >> 4)
	var btn_y := box.end.y - ((a_h * 12) >> 4) - btn_h
	var rects: Array = []
	if buttons.size() == 1:
		rects.append(Rect2i(tx, btn_y, int(widths[0]), btn_h))
	elif buttons.size() > 1:
		var sum := 0
		for w in widths:
			sum += int(w)
		var spacing := (wrap - sum) / (buttons.size() - 1)
		var x := tx
		for k in range(buttons.size() - 1):
			rects.append(Rect2i(x, btn_y, int(widths[k]), btn_h))
			x += int(widths[k]) + spacing
		var lw: int = int(widths[buttons.size() - 1])
		rects.append(Rect2i(tx + wrap - lw, btn_y, lw, btn_h))
	return {
		"box": box, "cols": cols, "rows": rows, "wrap": wrap,
		"text_pos": Vector2i(tx, ty), "lines": lines, "line_h": a_h,
		"buttons": rects,
	}


# FUN_0045ec10, the engine's word wrap, for English (language 0). Characters
# are appended while the line is narrower than `limit`, so the character that
# reaches it IS on the line; if text remains, the line is cut back after the
# last break character (space - , . : ;), dropping a trailing space, and the
# next line starts past any spaces.
static func wrap_text(s: String, limit: int, width_of: Callable) -> Array:
	var lines: Array = []
	var p := 0
	var n := s.length()
	while p < n:
		var line := ""
		var brk := -1
		var nxt := -1
		var q := p
		var w := 0
		var i := 0
		while w < limit and q < n and i < 0x1ff:
			var c := s[q]
			if " -,.:;".contains(c):
				brk = i + 1
				nxt = q + 1
			line += c
			q += 1
			i += 1
			w = int(width_of.call(line))
		if q < n:
			if brk >= 0:
				if brk != 0 and line[brk - 1] == " ":
					brk -= 1
				line = line.substr(0, brk)
				q = nxt
			while q < n and s[q] == " ":
				q += 1
		lines.append(line)
		p = q
	return lines


# The grow/shrink frame of the box (FUN_00525650 states 3 and 4): the icon's
# rect walks to the box's in box_steps integer steps, the delta divided BEFORE
# it is multiplied, and the last step is 10 px smaller in both directions.
static func anim_rect(icon: Rect2i, box: Rect2i, step: int, steps: int) -> Rect2i:
	var scx := icon.position.x + icon.size.x / 2
	var scy := icon.position.y + icon.size.y / 2
	var sw := icon.size.x
	var sh := icon.size.y
	var dcx := box.position.x + box.size.x / 2
	var dcy := box.position.y + box.size.y / 2
	var cx := scx + ((dcx - scx) / steps) * step
	var cy := scy + ((dcy - scy) / steps) * step
	var w := sw + ((box.size.x - sw) / steps) * step
	var h := sh + ((box.size.y - sh) / steps) * step
	if step == steps:
		w -= 10
		h -= 10
	return Rect2i(cx - w / 2, cy - h / 2, w, h)


# --- the tooltip bar's width: FUN_0044a2f0 ------------------------------------
# Thirteen candidate widths 10 px apart are tried, starting at
# min(2/5 of the screen - 10, half the text) - 60 (but never under 1/8 of the
# screen); each line's slack is summed (a line that overflows costs 100) and
# the cheapest width wins.
static func tooltip_width(s: String, screen_w: int, width_of: Callable) -> int:
	var full: int = int(width_of.call(s))
	var w0 := mini(screen_w * 2 / 5 - 10, full / 2) - 0x3c
	w0 = maxi(w0, screen_w >> 3)
	var best := -1
	var best_cost := 999999999
	for k in range(13):
		var w := w0 + 10 * k
		var cost := 0
		for line in wrap_text(s, w, width_of):
			var slack: int = w - int(width_of.call(line))
			cost += 100 if slack < 0 else slack
		if cost < best_cost:
			best_cost = cost
			best = k
	var out := w0 + 120 - 60 if best < 0 else w0 + 10 * best
	return maxi(out, screen_w >> 3)


# --- the SCROLLING tooltip: FUN_0044a2f0 with Tooltips = Scrolling -------------
# The Options menu's "Tooltips : <Scrolling>" (bit 0x40000 of 0x895da8, read
# through 0x499a40 at 0x44a3ba / 0x44a5b7 / 0x44aa5d) turns the bar into a
# one-line TICKER, decoded 2026-10-13:
#   * the text up to its first ':' is the LABEL. Shorter than 7 characters, it
#     is centred in a 7-character field: the text is shifted right and padded
#     (0x44a433..), then the label moved right by (7 - n) / 2 and the front
#     filled with spaces — so "Hut: ..." becomes "  Hut  : ...";
#   * the box is as wide as that field (wcsncpy of the text up to ':', 0x55c590,
#     measured) and one line high; with no ':' the whole text is the label
#     (padded the same way when shorter than 7), so nothing scrolls;
#   * the whole text is drawn at the scroll offset, clipped to the box: held
#     still for 2*fps frames when a tip appears (0x44dbcc / 0x44b079), then
#     5 px left whenever more than fps/12 frames have passed (0x44a5f6:
#     `(frames - last) << 8 > (fps << 8) / 12`, unsigned), and once it has
#     gone wholly past the left edge it re-enters from the box's right edge
#     (0x44a633: scroll = box width).
static func scrolling_text(s: String) -> Array:
	var n := s.find(":")
	if n < 0:
		n = s.length()
	var t := s
	var pad := 7 - n
	if pad > 0:
		var half := pad / 2
		t = " ".repeat(half) + s.substr(0, n) + " ".repeat(pad - half) + s.substr(n)
	var lab := t.find(":")
	return [t, lab if lab >= 0 else t.length()]


# One frame of the ticker (0x44a5c0..0x44a639). `st` = {scroll, hold, last};
# returns it updated.
static func scroll_step(st: Dictionary, box_w: int, text_w: int, frames: int,
		fps: int) -> Dictionary:
	if box_w >= text_w:
		return st
	if int(st["hold"]) > 0:
		st["hold"] = int(st["hold"]) - 1
		if int(st["hold"]) == 0:
			st["last"] = frames
			st["scroll"] = 0
		return st
	if -text_w < int(st["scroll"]):
		if ((frames - int(st["last"])) << 8) > ((fps << 8) / 12):
			st["scroll"] = int(st["scroll"]) - 5
			st["last"] = frames
	else:
		st["scroll"] = box_w
	return st


# --- help-tooltip text for a thing: FUN_004f0f90 -------------------------------
# kind "person" / "building" / "scenery" / "vehicle"; `enemy` picks the +2
# entry, formatted with the owner's tribe name ("%s Brave.").
const TRIBE_NAME := {1: 296, 2: 298, 3: 297}   # Dakini red, Chumara yellow, Matak green — DECODED 2026-10-21: 0x42bf20 (D3D) / 0x452130 (popTB) swprintf lang 296/298/297 into the name array 0x8a035c + 0x22*tribe

func thing_tip(kind: String, subtype: int, enemy: bool, owner := -1) -> String:
	var tab: Array = thing_tips.get(kind, [])
	if subtype < 0 or subtype >= tab.size():
		return ""
	var e = tab[subtype]
	var id := 0
	if e is Array:
		var te := tip_entry(e, enemy)
		id = te.x
		if te.y != 0:
			var s := text(id)
			if s.contains("%s"):
				return s.replace("%s", text(int(TRIBE_NAME.get(owner, 0))))
			return s
	else:
		id = int(e)
	return text(id) if id > 0 else ""


# FUN_004f0f90's two-entry arm (person 0x4f0fbf, building 0x4f1016) outside a
# network game (`[0x89c661] & 8`, which adds 1 and names the owner even for
# the local tribe): word +2 == 0 -> word +0, unnamed; the local tribe -> word
# +0; another -> word +2, named. Returns (text id, named). Oracle enemy_tip.
static func tip_entry(e: Array, enemy: bool) -> Vector2i:
	if int(e[1]) == 0 or not enemy:
		return Vector2i(int(e[0]), 0)
	return Vector2i(int(e[1]), 1)


# --- The cell tooltip selector, FUN_004f1160 mode 2 (decodes/cell_tooltip.md) ---
# The plan help text per building type: word +8 of the 76-byte type record
# (0x5a7230 + 76*type). Types the engine leaves 0 (9..12) are absent.
const PLAN_TIP := {1: 842, 2: 842, 3: 842, 4: 843, 5: 846, 6: 847, 7: 844,
	8: 845, 13: 849, 14: 849, 15: 850, 16: 850}
const CELL_EXPLORED := 0x8
const CELL_PLAN := 0x400
const CELL_SITE := 0x10000
const CELL_DAMAGED := 0x4000000


# Returns [lang00 id (0 = no tip), name-the-owner flag, owner byte (0xff = none)]
# for a cell holding `flags`. An else-if chain: fog, then a plan, then a site disc,
# then damaged land; the first that applies wins. `nib` is the cell's owner nibble
# (tribe + 1), `plan_owner`/`plan_type` the plan thing's owner and building type.
static func cell_tip_rule(flags: int, fog: bool, net: bool, nib: int, local: int,
		plan_owner: int, plan_type: int) -> Array:
	if fog:
		return [0 if (flags & CELL_EXPLORED) != 0 else 0x349, 0, 0xff]
	if (flags & CELL_PLAN) != 0:
		return [int(PLAN_TIP.get(plan_type, 0)) if plan_owner == local else 0, 0, 0xff]
	if (flags & CELL_SITE) != 0:
		var owner := ((nib & 0xf) - 1) & 0xff
		if net:
			return [0x397, 1, owner]
		if owner == local:
			return [0x385, 0, owner]
		return [0x396, 1, owner]
	if (flags & CELL_DAMAGED) != 0:
		return [0x348, 0, 0xff]
	return [0, 0, 0xff]
