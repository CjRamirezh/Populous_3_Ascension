extends RefCounted
#
# The CHEAT PROMPT, DECODED 2026-10-21 (docs/formats/menu-system.md section 12,
# "The two key events"). Key-table rows, D3DPopTB.exe:
#
#   event 0x4f  Tab press (no mods)    0x4ab289   [0x98e908] |= 2   "Tab held"
#   event 0x50  Tab release (any mods) 0x4ab295   [0x98e908] &= ~2
#   event 0x51  F11 press (no mods), callback 0x4ff420 = [0x98e908] & 2:
#       cheat bit [0x89c661] & 0x8000 SET   -> clear it, lang 68 "Cheat Disabled"
#                                              (the key_def.dat reload is skipped:
#                                              we have no rebinding file)
#       otherwise (0x4ab333)                -> clear the Tab latch and open the
#                                              80-char text entry, sub-mode 5
#                                              (FUN_004aee40(4, 5))
#   Enter in sub-mode 5: "byrne" (0x4aea3f, compared by 0x49a6f0) or "swirl"
#   (0x4542a7) sets the cheat bit and shows lang 67 "Cheat Enabled".
#
# M opens the NETWORK chat (sub-mode 0, only when [0x89c661] & 8); we have no
# multiplayer, so it is deliberately unbound.
#
# Pure state, no nodes: Main feeds it keys (`key`) and reads `cheats`, `open`
# and `text`; tests drive the same entry point.
#
# The word compare 0x49a6f0 is CASE-INSENSITIVE and whole-word (towlower /
# tolower, C locale; DECODED, docs/engine/decodes/render_ui_r1.md 6, oracle
# r1_cheat_word) — `to_lower() in WORDS` matches it. OURS: Escape closing the
# entry without submitting.

const WORDS := ["byrne", "swirl"]
const MAX_LEN := 80
const LANG_ENABLED := 67
const LANG_DISABLED := 68

var cheats := false      # [0x89c661] & 0x8000
var open := false        # text entry, sub-mode 5
var tab_held := false    # [0x98e908] & 2
var text := ""


# One key event. `unicode` is the typed character (0 for none); `mods` is true
# when ctrl/alt/shift/meta is held. Returns {"handled": bool, "lang": int}
# (lang 0 = no message line change).
func key(keycode: int, pressed: bool, unicode: int, mods: bool, echo := false) -> Dictionary:
	var out := {"handled": false, "lang": 0}
	if open:
		out["handled"] = true               # the entry owns the keyboard
		if not pressed:
			return out
		if keycode == KEY_ENTER or keycode == KEY_KP_ENTER:
			open = false
			if text.to_lower() in WORDS:
				cheats = true
				out["lang"] = LANG_ENABLED
			text = ""
		elif keycode == KEY_ESCAPE:
			open = false
			text = ""
		elif keycode == KEY_BACKSPACE:
			text = text.substr(0, maxi(text.length() - 1, 0))
		elif unicode >= 32 and unicode < 127 and text.length() < MAX_LEN:
			text += char(unicode)
		return out
	if keycode == KEY_TAB:
		if pressed and not mods and not echo:
			tab_held = true
		elif not pressed:
			tab_held = false                # release: any modifiers
		return out
	# The cheat KEYS themselves (Tab+F1..F5 and the rest) are table lookups:
	# sim/CheatKeys.gd, applied by Main._apply_cheat_event.
	if keycode == KEY_F11 and pressed and not mods and tab_held and not echo:
		out["handled"] = true
		if cheats:
			cheats = false
			out["lang"] = LANG_DISABLED
		else:
			tab_held = false
			open = true
			text = ""
		return out
	return out
