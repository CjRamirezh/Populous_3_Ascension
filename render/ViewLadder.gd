extends RefCounted
#
# The view and panel decisions of the engine's LOCAL command executor,
# FUN_00479f00 (docs/engine/decodes/ui_command.md), held to D3DPopTB.exe by the
# `ui_command` oracle (tests/ui_command_tests.gd). Pure: Main maps the answers
# onto its camera ladder and its side panel.
#
# Views are VCONFIG RECORD numbers, the engine's [0x89c6ec]: 0 default,
# 1 the alternate default (not a rung), 2 out, 3 in, 4 overhead (not a rung).

const NONE := -1          # nothing happens
const OV_ENTER := -2      # FUN_00418890 from 3D: the eased overview entry
const OV_LEAVE := -3      # in the overview: [0x89c6eb] = 2, then FUN_00418890 (eased, to view 2)


# Command 15 (0x479f37): one step of the zoom ladder 3 <-> 0 <-> 2 -> overview.
# `b > 0` is zoom IN ('+', event 0x2a), `b <= 0` zoom OUT ('-', event 0x2b).
# Returns the record the eased command 12 is re-sent with, or NONE / OV_ENTER /
# OV_LEAVE. Records 1 and 4 (and anything else) are not rungs: nothing moves.
static func zoom_step(view: int, in_overview: bool, b: int) -> int:
	if b > 0:
		if in_overview:
			return OV_LEAVE
		match view:
			0: return 3
			2: return 0
		return NONE
	if in_overview:
		return NONE
	match view:
		0: return 2
		2: return OV_ENTER
		3: return 0
	return NONE


# Command 12's EASED arm (0x47a42f..0x47a441): the view byte wraps, it does not
# clamp — a negative byte becomes 4, anything above 4 becomes 0. (The immediate
# arm, b != 0, stores the byte as given.)
static func view_wrap(a: int) -> int:
	var v := a & 0xff
	if v >= 0x80:
		return 4
	return 0 if v > 4 else v


# Command 8 (0x47a371): is the side panel HIDDEN afterwards? `forced` is
# [0x98f746] & 8 (a replay's camera is playing) or [0x89d17c] & 2 (Armageddon
# mode): then every call hides it, a "show" included. Otherwise b == 0 toggles,
# b > 0 hides, b < 0 shows.
static func panel_hidden(hidden: bool, forced: bool, b: int) -> bool:
	if forced:
		return true
	if b == 0:
		return not hidden
	return b > 0
