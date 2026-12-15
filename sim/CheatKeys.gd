extends RefCounted
#
# THE CHEAT KEYS, DECODED 2026-11-08 (docs/formats/menu-system.md 12.2, "The
# cheat keys"). Pure: the key table, the engine's lookup, the event ids and the
# debug-option browser. Main applies the effects (Main._apply_cheat_event).
#
# The key table is 0x5d5de8 (188 12-byte rows, gamedata/key_table.json written
# by tools/convert_key_table.py). FUN_004891d0 hangs each row on the list of
# its scancode in table order; FUN_00489470(key, held_mods, edge) returns the
# event of the FIRST row that passes:
#     (row.edge & 5) == edge                       1 press, 4 release
#     modifiers: ((m | m>>3) & 7) == ((held | m>>3) & 7), unless m & 0x40
#                                                  (0x4894ab..0x4894b7)
#     [network only: flag 0x01 for a flagged player — never here]
#     row.flags & 2 needs the cheat bit [0x89c661] & 0x8000 (0x4894db..e8)
#     the row's condition callback returns non-zero
# Held modifiers (0x4a9e77..0x4a9ea6): Shift 1, Ctrl 2, Alt 4 (Option on a Mac).
# Held by the oracle fixture gamedata/oracle/cheat_key_lookup.json (11520
# cases, the exe's own builder and lookup run in Unicorn).

const TABLE_PATH := "res://gamedata/key_table.json"

const EDGE_PRESS := 1
const EDGE_RELEASE := 4

# The cheat events (dispatcher 0x4aab80) and what their handlers do.
const EV_STEP := 0x10            # 't'  cmd 0x1f: unpause, re-pause next input turn
const EV_DEMO := 0x12            # F11  FUN_004b36e0(1, 1): the rolling demo
const EV_PANEL := 0x13           # F10  local cmd 8: [0x89c661] ^= 4
const EV_AUTOSAVE := 0x14        # F12  cmd 0x17 (1, 1): option 1 Auto Quick Save
const EV_OPT_ON := 0x47          # 'o' press   [0x98e908] |= 1
const EV_OPT_OFF := 0x48         # 'o' release [0x98e908] &= ~1
const EV_OPT_DOWN := 0x49        # cursor + 1
const EV_OPT_UP := 0x4a          # cursor - 1
const EV_OPT_RIGHT := 0x4b       # b = -fine
const EV_OPT_LEFT := 0x4c        # b = +fine
const EV_OPT_SRIGHT := 0x4d      # b = -coarse
const EV_OPT_SLEFT := 0x4e       # b = +coarse
const EV_MORE_MANA := 0x52       # Tab+F1  cmd 0x31: player[+0x955] += 10000
const EV_MAX_MANA := 0x53        # Tab+F5  cmd 0x76: FUN_0041aeb0
const EV_FREE_SPELLS := 0x54     # Tab+F2  cmd 0x41: player[+0x93d] |= 8
const EV_ALL_SPELLS := 0x55      # Tab+F3  cmd 0x44: every class-1 spell
const EV_ALL_BUILDINGS := 0x56   # Tab+F4  cmd 0x45: building bits 1..19
const EV_RELIGHT := 0x57         # '7'     FUN_00401790 + FUN_004bdd40(0, 0x40)
const EV_VIEW_COPY := 0x58       # '0'     local cmd 0xd
const EV_BARS_ON := 0x64         # '''     [0x87ca1c] |= 8
const EV_BARS_OFF := 0x65
const EV_INFO := 0x9e            # Alt+V   local cmd 0xb: [0x89c661] ^= 0x10000
const EV_LABELS_ON := 0xb7       # ','     [0x89d168..d] = 0xff
const EV_LABELS_OFF := 0xb8

# The cheat events whose handler DOES something (in the engine, or in ours).
# The rest - bare-ret tools (Ctrl+F1, the 'a' arrows), events with no arm (F2..F5
# without Tab, Shift+F1, Alt+F11, ']' '['), the dead F6/F7 variables, the
# network-only Ctrl+Shift+F8 and the unbuilt '0' / ',' - change nothing, so
# Main lets those keys fall through to whatever else is bound to them.
const ACTING := [EV_STEP, EV_DEMO, EV_PANEL, EV_AUTOSAVE, EV_OPT_ON, EV_OPT_OFF,
	EV_OPT_DOWN, EV_OPT_UP, EV_OPT_RIGHT, EV_OPT_LEFT, EV_OPT_SRIGHT, EV_OPT_SLEFT,
	EV_MORE_MANA, EV_MAX_MANA, EV_FREE_SPELLS, EV_ALL_SPELLS, EV_ALL_BUILDINGS,
	EV_BARS_ON, EV_BARS_OFF, EV_INFO, 0xa0, 0xa1, 0xa2]

# Lang lines (language/lang00.dat).
const LANG_MORE_MANA := 65
const LANG_MAX_MANA := 66
const LANG_FREE_SPELLS := 69
const LANG_ALL_SPELLS := 70
const LANG_ALL_BUILDINGS := 71
const LANG_FALLBACK := {65: "Cheat More Mana", 66: "Cheat Max Mana",
	69: "Cheat Free Spells", 70: "Cheat All Spells", 71: "Cheat All Buildings",
	264: "Auto Quick Save", 227: "OK", 228: "Failed", 235: "Yes", 236: "No"}

const MORE_MANA := 10000         # 0x4ab35a push 0x2710
const ALL_BUILDINGS_MAX := 19    # 0x43f4d1..: b = 1 .. 0x13
const AUTOSAVE_OPTION := 1       # the debug-option record F12 toggles
const AUTOSAVE_MASK_TURNS := 0x3f   # FUN_004f0bd0: turn & 0x3f == 0
const AUTOSAVE_SLOT_BIT := 0x40     # slot 9, or 10 when turn & 0x40

# Latch word [0x98e908] bits the callbacks read.
const LATCH_O := 1
const LATCH_TAB := 2
const LATCH_A := 8
const LATCH_CTRL_A := 0x20

static var _rows: Array = []
static var _options: Array = []
static var _buckets := {}


static func _load() -> void:
	if not _rows.is_empty():
		return
	var f := FileAccess.open(TABLE_PATH, FileAccess.READ)
	if f == null:
		return
	var j = JSON.parse_string(f.get_as_text())
	if typeof(j) != TYPE_DICTIONARY:
		return
	_rows = j.get("rows", [])
	_options = j.get("options", [])
	for r in _rows:
		if int(r["edge"]) & 2:
			continue                     # the HELD list (0x489520), not a bucket
		var k := int(r["scancode"])
		if not _buckets.has(k):
			_buckets[k] = []
		_buckets[k].append(r)


static func rows() -> Array:
	_load()
	return _rows


static func options() -> Array:
	_load()
	return _options


static func is_cheat_row(r: Dictionary) -> bool:
	return (int(r.get("flags", 0)) & 2) != 0


# The held-modifier byte of 0x4a9e77..0x4a9ea6.
static func mods_of(shift: bool, ctrl: bool, alt: bool) -> int:
	return (1 if shift else 0) | (2 if ctrl else 0) | (4 if alt else 0)


# 0x4894ab..0x4894b7.
static func mods_match(m: int, held: int) -> bool:
	if m & 0x40:
		return true
	var dc := (m & 0x38) >> 3
	return ((m | dc) & 7) == ((held | dc) & 7)


# The named callbacks (tools/convert_key_table.py CALLBACKS) against the latch
# word [0x98e908] and the pause-menu bit; anything else answers `other`.
static func callback(name: String, latch: int, pause_menu := false, other := false) -> bool:
	match name:
		"":
			return true
		"tab_held":
			return (latch & LATCH_TAB) != 0        # 0x4ff420
		"o_held":
			return (latch & LATCH_O) != 0          # 0x4ff3d0
		"a_held":
			return (latch & (LATCH_A | LATCH_CTRL_A)) != 0   # 0x4ff3e0
		"no_pause_menu":
			return not pause_menu                  # 0x4ff400
	return other


# FUN_00489470. `cb` answers a row's callback name -> bool. Returns the ROW
# that passes first ({} when none) - whether it is a cheat row is the row's
# own flag, not its event's (event 0xaa has a cheat row and a plain one).
static func lookup_row(scancode: int, held: int, edge: int, cheats: bool, cb: Callable) -> Dictionary:
	_load()
	for r in _buckets.get(scancode, []):
		if (int(r["edge"]) & 5) != edge:
			continue
		if not mods_match(int(r["mods"]), held):
			continue
		if is_cheat_row(r) and not cheats:
			continue
		if not bool(cb.call(String(r["callback"]))):
			continue
		return r
	return {}


# The event FUN_00489470 returns, 0 when no row passes.
static func lookup(scancode: int, held: int, edge: int, cheats: bool, cb: Callable) -> int:
	var r := lookup_row(scancode, held, edge, cheats, cb)
	return int(r.get("event", 0))


# Godot physical key -> the DirectInput scancode the table holds. Character
# rows were resolved through the UK layout, whose letters and digits sit where
# every QWERTY layout's do, so the PHYSICAL key is the right one to map.
const SCANCODE := {
	KEY_ESCAPE: 0x01, KEY_1: 0x02, KEY_2: 0x03, KEY_3: 0x04, KEY_4: 0x05,
	KEY_5: 0x06, KEY_6: 0x07, KEY_7: 0x08, KEY_8: 0x09, KEY_9: 0x0a, KEY_0: 0x0b,
	KEY_MINUS: 0x0c, KEY_EQUAL: 0x0d, KEY_BACKSPACE: 0x0e, KEY_TAB: 0x0f,
	KEY_Q: 0x10, KEY_W: 0x11, KEY_E: 0x12, KEY_R: 0x13, KEY_T: 0x14, KEY_Y: 0x15,
	KEY_U: 0x16, KEY_I: 0x17, KEY_O: 0x18, KEY_P: 0x19, KEY_BRACKETLEFT: 0x1a,
	KEY_BRACKETRIGHT: 0x1b, KEY_ENTER: 0x1c, KEY_A: 0x1e, KEY_S: 0x1f, KEY_D: 0x20,
	KEY_F: 0x21, KEY_G: 0x22, KEY_H: 0x23, KEY_J: 0x24, KEY_K: 0x25, KEY_L: 0x26,
	KEY_SEMICOLON: 0x27, KEY_APOSTROPHE: 0x28, KEY_QUOTELEFT: 0x29,
	KEY_BACKSLASH: 0x2b, KEY_Z: 0x2c, KEY_X: 0x2d, KEY_C: 0x2e, KEY_V: 0x2f,
	KEY_B: 0x30, KEY_N: 0x31, KEY_M: 0x32, KEY_COMMA: 0x33, KEY_PERIOD: 0x34,
	KEY_SLASH: 0x35, KEY_KP_MULTIPLY: 0x37, KEY_SPACE: 0x39,
	KEY_F1: 0x3b, KEY_F2: 0x3c, KEY_F3: 0x3d, KEY_F4: 0x3e, KEY_F5: 0x3f,
	KEY_F6: 0x40, KEY_F7: 0x41, KEY_F8: 0x42, KEY_F9: 0x43, KEY_F10: 0x44,
	KEY_SCROLLLOCK: 0x46, KEY_KP_7: 0x47, KEY_KP_8: 0x48, KEY_KP_9: 0x49,
	KEY_KP_SUBTRACT: 0x4a, KEY_KP_4: 0x4b, KEY_KP_5: 0x4c, KEY_KP_6: 0x4d,
	KEY_KP_ADD: 0x4e, KEY_KP_1: 0x4f, KEY_KP_2: 0x50, KEY_KP_3: 0x51,
	KEY_KP_0: 0x52, KEY_KP_PERIOD: 0x53, KEY_F11: 0x57, KEY_F12: 0x58,
	KEY_KP_ENTER: 0x9c, KEY_KP_DIVIDE: 0xb5, KEY_PRINT: 0xb7, KEY_HOME: 0xc7,
	KEY_UP: 0xc8, KEY_PAGEUP: 0xc9, KEY_LEFT: 0xcb, KEY_RIGHT: 0xcd, KEY_END: 0xcf,
	KEY_DOWN: 0xd0, KEY_PAGEDOWN: 0xd1, KEY_INSERT: 0xd2, KEY_DELETE: 0xd3,
}


static func scancode_of(physical_keycode: int) -> int:
	return int(SCANCODE.get(physical_keycode, 0))


# FUN_0043e8e0 command 0x44 (0x43f492..0x43f4ca): every spell id 1..21 whose
# spell-table class (`0x5a80d0 + 0x3e*s`, +0) is exactly 1 - from
# gamedata/spells.json (tools/convert_spell_table.py reads the same table).
static func all_spells(spell_table: Array) -> Array:
	var out := []
	for s in spell_table:
		var sid := int(s.get("id", 0))
		if sid >= 1 and sid <= 21 and int(s.get("class", 0)) == 1:
			out.append(sid)
	return out


# FUN_004f0bd0 (single player): the turns an Auto Quick Save fires and its slot.
static func autosave_slot(game_turn: int) -> int:
	if (game_turn & AUTOSAVE_MASK_TURNS) != 0:
		return 0
	return 10 if (game_turn & AUTOSAVE_SLOT_BIT) else 9


# --- the debug-option browser (FUN_00443520 over 0x5a8ab8) --------------------
#
# `values` maps option index -> current value (yes/no options: 0/1). Returns
# {"line": the message text, "value": the new value}; `b` 0 only displays.
# Yes/no: any non-zero b flips it. Number: v + mul*b clamped min..max — the
# clamp only applies when b != 0, so an untouched number prints its raw value.
static func option_step(idx: int, b: int, values: Dictionary, lang: Callable) -> Dictionary:
	_load()
	if idx < 0 or idx >= _options.size():
		return {"line": "", "value": 0}
	var o: Dictionary = _options[idx]
	var v := int(values.get(idx, 0))
	var shown := ""
	if int(o["kind"]) == 1:
		if b != 0:
			v = 0 if v != 0 else 1
		shown = String(lang.call(int(o["yes"]) if v != 0 else int(o["no"])))
	elif int(o["kind"]) == 2:
		if b != 0:
			v += int(o["mul"]) * b
			v = maxi(v, int(o["min"]))
			v = mini(v, int(o["max"]))
		shown = str(v)
	# "%d. %s : %s" (0x59cce8)
	return {"line": "%d. %s : %s" % [idx + 1, String(lang.call(int(o["label"]))), shown],
		"value": v}


# Cursor moves (0x4ab15b / 0x4ab19e): wrap over the count [0x895d9e].
static func cursor_step(cursor: int, down: bool) -> int:
	var n := options().size()
	if n <= 0:
		return 0
	if down:
		cursor += 1
		if n - 1 < cursor:
			cursor = 0
	else:
		cursor -= 1
		if cursor < 0:
			cursor = n - 1
	return cursor


# The b each arrow event sends (0x4ab1d5..0x4ab25d).
static func option_b(ev: int, idx: int) -> int:
	var o: Dictionary = options()[idx] if idx >= 0 and idx < options().size() else {}
	match ev:
		EV_OPT_LEFT:
			return int(o.get("fine", 0))
		EV_OPT_RIGHT:
			return -int(o.get("fine", 0))
		EV_OPT_SLEFT:
			return int(o.get("coarse", 0))
		EV_OPT_SRIGHT:
			return -int(o.get("coarse", 0))
	return 0
