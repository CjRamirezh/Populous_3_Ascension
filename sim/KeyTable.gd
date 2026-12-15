extends RefCounted
#
# The original's default key bindings that we have re-pointed, from the key table
# at 0x5d5de8 (D3DPopTB.exe; 12-byte rows {u8 key; u32 event; u8 edge; u8 mod
# mask; ...}; a row matches only when the HELD modifiers equal the mask exactly,
# 0x4894ab..0x4894b7; Shift = 1, Ctrl = 2, Alt = 4):
#
#   row 0x5d6220  key 'g' (edge 0x11, a character)  mask 0   event 0xc1  FOLLOW SHAMAN
#                 -> packet 0x82 -> FUN_00443b40 (docs/engine/unmapped/0x401000-0x460000.md D5)
#   row 0x5d5f74  key 0x1c (ENTER)                  mask 1   event 0xc5  PLANET OVERVIEW
#   row 0x5d5f80  key 0x1c (ENTER)                  mask 2   event 0xc5  PLANET OVERVIEW
#                 event 0xc5 -> dispatcher 0x4abb83 -> FUN_0041d4b0(view != 2)
#
# So Shift+Enter or Ctrl+Enter (macOS Control) toggles the overview; Alt+Enter and
# Shift+Ctrl+Enter match no row. Before 2026-10-22 the overview was on plain G.


static func is_overview_chord(keycode: int, shift: bool, ctrl: bool, alt: bool) -> bool:
	return keycode == KEY_ENTER and not alt and shift != ctrl


# row 0x5d5f68: key 0x1c (ENTER), mask 0, event 0x15 -> dispatcher slot 8
# (0x4aacde) -> FUN_00418890, the EASED overview toggle. Plain Enter only.
static func is_overview_ease_key(keycode: int, shift: bool, ctrl: bool, alt: bool) -> bool:
	return keycode == KEY_ENTER and not shift and not ctrl and not alt


static func is_follow_shaman_chord(keycode: int, shift: bool, ctrl: bool, alt: bool) -> bool:
	return keycode == KEY_G and not shift and not ctrl and not alt


# row 0x5d6670: scancode 0x52 (keypad 0), edge 9 (a press), modifier mask 0, event
# 0xae -> dispatcher slot 76 -> 0x4ab90e: `push 0 / call 0x417aa0`, the eased turn
# to north (render/NorthTurn.gd, docs/engine/unmapped/0x401000-0x460000.md D11).
static func is_north_key(keycode: int, shift: bool, ctrl: bool, alt: bool) -> bool:
	return keycode == KEY_KP_0 and not shift and not ctrl and not alt
