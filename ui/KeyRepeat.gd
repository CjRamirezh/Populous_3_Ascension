extends RefCounted
# THE ENGINE'S OWN KEY REPEAT: the "last key" byte [0x984898].
# D3DPopTB.exe, DECODED 2026-11-05; docs/formats/credits.md 3 ("Key repeat").
#
# The keyboard reaches the game through DirectInput's buffered data
# (0x52ca96..0x52cb26: one record per real transition, dwData & 0x80 =
# pressed), which carries no typematic repeats. The repeat is the engine's,
# in the input poll FUN_0047ad90 (once per main-loop iteration, 0x4a4701) and
# its key handler FUN_004f1930 (table 0x59deb0):
#
#   poll:     [0x59def8] = 0 ; pump the queued events through the handler
#   handler:  [0x984898] = 0                                   (every event)
#             down[key] = pressed ; up[key] = !pressed
#             if pressed and [0x59def8] == 0:                  (first press)
#                 [0x984898] = key ; [0x59df00] = key
#                 [0x59def8] = 1 ; [0x59defc] = 5
#   poll end: if [0x59def8] == 0 and [0x59defc] != 0:
#                 if --[0x59defc] == 0 and down[[0x59df00]] and !up[..]:
#                     [0x59defc] = 1 ; [0x984898] = [0x59df00]
#
# So a held key is the last key on the poll that saw it go down, then on the
# fifth poll after, and on every poll from there on, until it is released. The
# readers clear [0x984898] once they have acted on it (the credits at
# 0x4a9468..). Game time does not enter: it counts POLLS, i.e. drawn frames.

const FIRST_DELAY := 5        # `mov byte [0x59defc], 5` at 0x4f1a00

var last_key := 0             # [0x984898]
var _rep_key := 0             # [0x59df00]
var _countdown := 0           # [0x59defc]
var _pressed_this_poll := false   # [0x59def8]
var _down := {}               # 0x984591 / 0x984691 for the keys seen


# FUN_004f1930 for one key event (the key's identity, pressed or released).
func on_key(key: int, pressed: bool) -> void:
	last_key = 0
	_down[key] = pressed
	if pressed and not _pressed_this_poll:
		last_key = key
		_rep_key = key
		_pressed_this_poll = true
		_countdown = FIRST_DELAY


# The tail of FUN_0047ad90, after the events of this poll; then the next poll
# starts with [0x59def8] clear.
func end_poll() -> void:
	if not _pressed_this_poll and _countdown != 0:
		_countdown -= 1
		if _countdown == 0 and bool(_down.get(_rep_key, false)):
			_countdown = 1
			last_key = _rep_key
	_pressed_this_poll = false


# A reader acted on the last key and clears it.
func take() -> int:
	var k := last_key
	last_key = 0
	return k
