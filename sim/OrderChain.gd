extends RefCounted
#
# THE CTRL ORDER CHAIN — a human player's "up to eight commands" (Quick
# Reference Card: "CTRL Left Mouse Button (with selected Followers) — Multiple
# commands (up to eight)"). DECODED 2026-10-24 from D3DPopTB.exe; the write-up
# is docs/engine/decodes/pointer_actions.md §11.
#
# Two player bytes carry it: the link COUNT `player[+0x8bf]` and the chain
# STEP `player[+0x8c0]` (the slot the NEXT click fills; it is also what the OS
# pointer's digit shows, FUN_0047beb0 = 14 + step). Both live in the block
# `+0x8bf..+0x912` that FUN_00436ff0 zeroes with `rep stosd` (0x14 dwords +
# a word) — the reset.
#
# The click, FUN_004aa8b0(link, stay, shift) (0x4aa8b0):
#   link is honoured only while step < 7          (0x4aa8df cmp cl, 7 ; jge)
#   packet = 0x37 + step       for a link          (0x4aa920..0x4aa930:
#          = 0x57 + step       for a plain click    sbb/and 0x20/add 0x37/add)
#   after a link it bumps the step LOCALLY: FUN_004358f0 (0x4aa99a)
# The order packet's handler, FUN_00444f60 (packets 0x37..0x3e, 0x57..0x5e):
#   final = packet >= 0x57, or n == 7 (0x445003), or the command's flags
#           byte +0x13 has 0x20 (flags & 0x2000, 0x44500e)
#   n = packet - 0x37 (after - 0x20 for a final)   (0x445057)
#   FUN_00435780(player, n, ...) writes ring record n (+0x8c1 + 10n)
#   n == 0 -> FUN_00435c40: clear every SELECTED person's queue first
#   FUN_00435cb0(player, n): attach record n to every selected person whose
#           subtype passes the command's mask, in his FIRST EMPTY queue slot
#           from his current one (+0xa6) round the 8-slot ring - an APPEND
#   n == 7 -> deselect everyone, Stay Selected or not   (0x4450cb..0x4450d0)
#   final -> FUN_00436ff0 (reset), and deselect unless flag 0x20000 (stay)
# So a PLAIN click after Ctrl links does not replace the chain: it is the
# chain's last link (n = step, no clear) and closes it.
#
# Other resets: a plain (command 0x6d, no Ctrl) drag-select that finds anyone
# (0x444c12 / 0x444e14 in FUN_004449d0), and level start for every player
# (0x42b8ed). Clicking a follower (command 0x7b) does NOT reset it.

const MAX_LINKS := 8
const LAST_STEP := 7
const PKT_LINK := 0x37
const PKT_FINAL := 0x57
const FLAG_FINAL := 0x2000          # command flags byte +0x13 & 0x20 (0x44500e)

var count := 0                      # player[+0x8bf]
var step := 0                       # player[+0x8c0]


# 0x4aa8d8..0x4aa8e4: the Ctrl state is honoured only below step 7.
func link_honoured(ctrl: bool) -> bool:
	return ctrl and step < LAST_STEP


# 0x4aa917..0x4aa930: the packet id the click issues.
func packet(ctrl: bool) -> int:
	return (PKT_LINK if link_honoured(ctrl) else PKT_FINAL) + step


# FUN_00444f60's decode of the packet (0x444fb7..0x445063). `cmd_flags` is the
# command record's flags dword (gamedata/commands.json `flags`), `stay` is the
# click's 0x20000 bit (Stay Selected XOR Alt, FUN_004aa8b0 arg 2).
# Returns {n, clear, final, deselect}.
static func handle(pkt: int, cmd_flags: int, stay: bool) -> Dictionary:
	var final := pkt >= PKT_FINAL
	var n := pkt - (PKT_FINAL if final else PKT_LINK)
	if n == LAST_STEP or (cmd_flags & FLAG_FINAL) != 0:
		final = true
	var deselect := n == LAST_STEP or (final and not stay)
	return {"n": n, "clear": n == 0, "final": final, "deselect": deselect}


# FUN_004358f0, run by the click after a link: count += 1 (cap 8), step += 1,
# and the step wraps to 0 once it exceeds min(count, 7). (Its other effects —
# `[0x895e03 + 16*step] |= 2` and FUN_004199b0 on the next step's record when
# that record's bit 1 is set — touch a per-step UI table; see §11.)
func bump() -> void:
	count = mini(count + 1, MAX_LINKS)
	var lim := clampi(count, 0, LAST_STEP)
	step += 1
	if step > lim:
		step = 0


# FUN_00436ff0.
func reset() -> void:
	count = 0
	step = 0


# The whole click, in the engine's order: the packet, the local bump after a
# link, then the handler (which resets on a final). In single player the
# handler runs at the next turn and the bump at once; the end state is the
# same either way. Returns handle()'s dictionary plus "packet" and "link".
func click(ctrl: bool, cmd_flags: int, stay: bool) -> Dictionary:
	var link := link_honoured(ctrl)
	var pkt := packet(ctrl)
	if link:
		bump()
	var r := handle(pkt, cmd_flags, stay)
	if bool(r["final"]):
		reset()
	r["packet"] = pkt
	r["link"] = link
	return r


# --- the per-person queue tail -----------------------------------------------
#
# The engine attaches a link to each person's own 8-slot queue (+0x8b) and his
# state-10 executor starts the next slot when the current one retires. Main's
# player orders run on its own walker rather than PersonCommands records, so a
# link that cannot start at once waits here, on the person, and Main starts it
# (`Main._pump_order_chains`) the turn he holds no command
# (Person.command_type == CMD_NONE). OURS as a representation; the order of
# execution is the engine's.

static func pending(p: Dictionary) -> Array:
	return p.get("chain", [])


static func has_pending(p: Dictionary) -> bool:
	return not pending(p).is_empty()


static func append(p: Dictionary, link: Dictionary) -> void:
	if not p.has("chain"):
		p["chain"] = []
	(p["chain"] as Array).append(link)


static func pop(p: Dictionary) -> Dictionary:
	var q: Array = pending(p)
	if q.is_empty():
		return {}
	var l: Dictionary = q.pop_front()
	if q.is_empty():
		p.erase("chain")
	return l


# FUN_00435c40's per-person half: the queue cleared before a chain's first link.
static func clear_person(p: Dictionary) -> void:
	p.erase("chain")
