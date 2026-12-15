extends RefCounted
# WHAT THE INPUT LOCK LETS THROUGH — `[0x89c669] & 0x10000000` (byte
# `[0x89c66c] & 0x10`), set by FUN_004af0a0(reason) for every pause reason
# (the message box's 0x10, the flyby's 0x40, DISABLE_USER_INPUTS' 0x80, the
# elimination camera's 4, Armageddon's 0x100, ...) and cleared by
# FUN_004af1c0 when the last reason goes (docs/engine/messages.md §5).
# DECODED 2026-10-24 from D3DPopTB.exe; the three tests are the raw key
# handler FUN_004a9d90 (0x4a9f32), the raw mouse-button handler FUN_004aa1c0
# (0x4aa338) and the per-frame input poll FUN_004aa4e0 (0x4aa532).
#
# THE MESSAGE BOX COMES FIRST. Both raw handlers test the box state
# `[0x89bb81]` (2 open, 3 growing) BEFORE the lock (0x4a9f09, 0x4aa31e):
#   key:    only Enter (DIK 0x1c) or keypad Enter (0x9c), on PRESS, posting
#           action 0xb0 — the box's OK: state 0 (4 if it grew from an icon),
#           FUN_00431bb0 on its slot, unpause, FUN_004af1c0(0x10); no click
#           sound (0x4ab959). Every other key is dropped.
#   mouse:  only a LEFT RELEASE (button 0xf0, not pressed) while the box is
#           not growing (state != 3), posting action 0x66 = FUN_004af780 at
#           the pointer (the button hit test). Everything else is dropped.
#
# THE LOCK (no box):
#   key:    key-up does nothing. Esc (DIK 1): with Shift (0x98e91c & 3) the
#           running Armageddon's end flag (ARMA+0x8a = 1), else the unlock
#           FUN_004af1c0(1); without Shift, action 0x9b (the pause menu's).
#           Space (DIK 0x39): the flyby interrupt FUN_00449080 when
#           `[0x969bd7] & 1` and not `[0x89c668] & 4`; then, ONLY if the level
#           is over (`[0x89c664] & 6`, won or lost): in a network game
#           (`[0x89c661] & 8`) under Armageddon the first press sets
#           `[0x89c669] |= 0x20` and later ones post action 0x63, otherwise
#           action 0x5b (the results). Every other key is dropped.
#   mouse:  nothing is dispatched (out of the game only, `[0x98f746] & 4`
#           closes a front-end screen). The button latches and positions
#           (0x984560..0x98458c) are still recorded, BEFORE the test.
#   frame:  the pointer's world pick (0x684208/0x68420c, FUN_0044b130), the
#           gadget hover and its help tip (FUN_0044b060 -> FUN_004af340,
#           0x44b070, 0x44b090), the held-key path FUN_00489520 (camera keys),
#           FUN_004adbb0, FUN_00480100 and the overview's FUN_0041ce30 are all
#           skipped; only the ticker FUN_0044db60 still runs.
# The modifier latches (Shift/Ctrl/Alt bits of 0x98e91c) and the key-state
# arrays (0x98e928, 0x984591/0x984691) are written before every test, so a
# key held through the lock is seen as held when it lifts.

const KEY_OTHER := 0
const KEY_ESC := 1
const KEY_SPACE := 2
const KEY_ENTER := 3

# What a key press/release does under the box or the lock. "" = not handled
# by this table (no box, no lock: the ordinary key table runs).
static func key_action(key: int, pressed: bool, box_state: int, locked: bool,
		shift: bool, game_over: bool, network: bool, arma_running: bool,
		overlay_20: bool) -> String:
	if box_state == 2 or box_state == 3:
		return "box_ok" if pressed and key == KEY_ENTER else "drop"
	if not locked:
		return ""
	if not pressed:
		return "drop"
	if key == KEY_ESC:
		if shift:
			return "arma_end" if arma_running else "unlock"
		return "esc"                          # action 0x9b
	if key == KEY_SPACE:
		if not game_over:
			return "flyby_space"
		if network and arma_running:
			return "act_63" if overlay_20 else "set_20"
		return "results"                      # action 0x5b
	return "drop"


# A mouse button event under the box or the lock: "box_click" (action 0x66),
# "drop", or "" when neither applies.
static func mouse_action(left: bool, pressed: bool, box_state: int, locked: bool) -> String:
	if box_state == 2 or box_state == 3:
		return "box_click" if left and not pressed and box_state != 3 else "drop"
	return "drop" if locked else ""
