extends RefCounted
# Game speed: the command the Shift + '-' / Shift + '+' keys send.
# DECODED 2026-10-21, docs/formats/menu-system.md 12.2.
#
#   command 0x15 (handler 0x43ec32):  speed += (s8) delta; clamp 0..4,
#                                     or 0..0x20 with the CHEAT bit
#                                     [0x89c661] & 0x8000 (0x43ec42);
#                                     message = lang 232 "Game Speed" as
#                                     "%s : %d" with speed + 1 (0x59cc84).
#   senders (0x4aab80): input event 0x3e = -1 (0x4aafac), 0x3f = +1
#                       (0x4aafe8); refused while [0x89c668] & 4 (the
#                       TUTORIAL bit: level 0x36 / 0x4f = 79) and in a network
#                       game ([0x89c661] & 8) unless cheats are on.
#   keys (table 0x5d5de8): '-' with exactly Shift = slower (row 0x5d6070),
#                          '+' with exactly Shift = faster (row 0x5d607c). The
#                          same keys UNSHIFTED are zoom out / in (events
#                          0x2b / 0x2a -> local command 0xf).
#
# The turn count itself is Main._input_turn: (speed + 1) game turns per input
# turn (GlobeMesh.game_speed).

const MAX := 4
const MAX_CHEAT := 0x20
const CMD := 0x15
const LANG_GAME_SPEED := 232
# lang 67 "Cheat Enabled" is ui/CheatPrompt.gd LANG_ENABLED (the cheat prompt shows it).
# [0x89c668] & 4 is set for these level numbers (0x4279a7: 0x36; 0x4c37a1: 0x4f).
const TUTORIAL_LEVELS := [54, 79]


# Command 0x15's handler: the new speed after a +-1 (or any s8) step.
static func step(speed: int, delta: int, cheats := false) -> int:
	return clampi(speed + delta, 0, MAX_CHEAT if cheats else MAX)


# The sender's refusal test (0x4aafac / 0x4aafe8).
static func locked(level_no: int, network := false, cheats := false) -> bool:
	if TUTORIAL_LEVELS.has(level_no):
		return true
	return network and not cheats


# Which key does what. `keycode` is Godot's layout-translated keycode: Shift +
# '=' reports KEY_EQUAL (US) with shift held, a '+' key reports KEY_PLUS.
# Returns -1 (slower), +1 (faster), 0 (not a speed key). EXACTLY Shift - the
# engine's modifier byte is 1 - so Ctrl/Alt chords are not speed keys.
static func key_delta(keycode: int, shift: bool, ctrl := false, alt := false) -> int:
	if not shift or ctrl or alt:
		return 0
	if keycode == KEY_MINUS:
		return -1
	if keycode == KEY_EQUAL or keycode == KEY_PLUS:
		return 1
	return 0


# True for the zoom meaning of the same keys: unshifted.
static func is_zoom_key(keycode: int, shift: bool) -> bool:
	return not shift and (keycode == KEY_MINUS or keycode == KEY_EQUAL)


# lang 232 "Game Speed" through "%s : %d" with speed + 1.
static func message(label: String, speed: int) -> String:
	return "%s : %d" % [label, speed + 1]
