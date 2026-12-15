extends RefCounted
#
# THE P KEY — the player's own pause (docs/engine/decodes/pause_key.md).
# DECODED 2026-11-01 from D3DPopTB.exe, held by gamedata/oracle/pause_key.json.
#
# Key row 0x5d5e90: the character 'p', event 0xf, no modifiers, no cheat flag.
# The dispatcher FUN_004aab80 sends event 0xf to 0x4aabfe:
#   pointer mode [0x89c6e7] == 4 (text entry)       -> nothing
#   help window open (FUN_00451370(2))              -> nothing
#   network ([0x89c661] & 8)                        -> queue action 0x1d
#   otherwise                                       -> FUN_00479f00(5, local, 0)
# Command 5 TOGGLES the paused bit [0x89c661] & 2 (0x47a215); command 10 sets
# or clears it from its argument. Neither touches bit 4 (side panel hidden), so
# under P the panel, pointer, hover popups and camera stay live while the
# dispatcher's second stage — orders, placement, casts — is skipped (0x4abbea).

const EVENT := 0xf
const KEYCODE := KEY_P
const TEXT_ENTRY_MODE := 4           # [0x89c6e7] == 4: the cheat prompt / chat line
const ACTION_NET := 0x1d             # the lockstep action; executor 0x43edd2 -> command 5
const PAUSED_BIT := 2                # [0x89c661] & 2
const NET_BIT := 8                   # [0x89c661] & 8
const LINE_BIT := 2                  # [0x8922ee] & 2: the bar's "Paused" line
const STR_PAUSED := 231              # strtab[231], [0x972f44]


# 0x4aabfe: "" (ignored), "queue" (action 0x1d, network) or "cmd5".
static func key_action(pointer_mode: int, help_open: bool, network: bool) -> String:
	if pointer_mode == TEXT_ENTRY_MODE or help_open:
		return ""
	return "queue" if network else "cmd5"


# FUN_00479f00's shared handler for commands 5 and 10 (0x47a1ba..0x47a32e).
# `colour_of` maps a tribe to [0x8956ab + tribe] (the bar's colour byte for a
# pause another player made). Returns the flag word after, whether the bit is
# now set, whether it CHANGED (the level-clock toggle 0x41b5c0 runs only then),
# the side calls in order, and the bar's words.
static func command(cmd: int, flags: int, tribe: int, local: int, arg := 0,
		colour_of := Callable()) -> Dictionary:
	var was := (flags & PAUSED_BIT) != 0
	if cmd == 10:
		flags = (flags | PAUSED_BIT) if arg != 0 else (flags & ~PAUSED_BIT)
	else:
		flags ^= PAUSED_BIT
	var now := (flags & PAUSED_BIT) != 0
	var calls: Array = []
	var colour := -1                 # -1: unchanged
	if now:
		calls.append(["sfx_pause"])          # 0x48b4b0
		calls.append(["line"])               # wcsncpy(0x892397, strtab[231], 0x50)
		if tribe == local:
			colour = 0xff
		else:
			colour = int(colour_of.call(tribe)) if colour_of.is_valid() else 0
		if now != was:
			calls.append(["clock", 1])       # 0x41b5c0(1)
	else:
		calls.append(["sfx_resume"])         # 0x48b4e0
		if now != was:
			calls.append(["clock", 0])       # 0x41b5c0(0)
	return {"flags": flags, "paused": now, "changed": now != was, "calls": calls,
		"line": now, "colour": colour}
