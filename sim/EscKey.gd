extends RefCounted
#
# Key action 0x9b, ESC in a level (dispatcher FUN_004aab80, handler 0x4ab61a;
# docs/formats/menu-system.md "Opening"):
#
#     if [0x59ce08]:  [0x59ce08] = 0 ; return          a modal flag eats the key
#     if network:     open_pause()                     0x4ab6d8
#     FUN_00418810() ; FUN_00499930() ; action 0x9a    cancel the pointer's mode
#     if window 2 is open (FUN_00451370(2)):  FUN_0045db60(0)    close IT instead
#     else open_pause()                                0x4ab6ce
#
# Window 2 is the help / Encyclopaedia window (the "?" button's mode 17). The
# pointer's-mode cancel is the caller's (Main clears its click mode before
# asking); this is only the choice that follows it.

const EAT := "eat"
const OPEN_PAUSE := "pause"
const CLOSE_HELP := "close_help"


static func action(modal_flag: bool, network: bool, help_open: bool) -> String:
	if modal_flag:
		return EAT
	if network:
		return OPEN_PAUSE
	return CLOSE_HELP if help_open else OPEN_PAUSE
