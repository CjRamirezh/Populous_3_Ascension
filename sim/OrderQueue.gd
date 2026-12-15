extends RefCounted
#
# THE ORDER SLOT AND INPUT RING (docs/engine/decodes/clocks.md §4, brief B7).
#
# One ordinary order per player per INPUT turn, first one wins; it executes one
# to two input turns after the click, always before that deadline's game turns.
# This is the single-player body of FUN_004a5590, held case for case to the
# fixtures `clk_order_queue` (FUN_00479cf0) and `clk_order_pipe` (the queue, the
# computer push 0x43e3c0, the gather 0x43e480, the executor 0x43e890, 0x47aac0,
# the local push 0x43e320 and the clear 0x47ac30, run frame by frame).
#
# Nothing in single-player play routes through here yet: our UI commands act at
# the click. It is the foundation a faithful latency path (brief B1) or a
# network mode would sit on, and the gate semantics are pinned so that day does
# not re-derive them.

const LOCK_IDS := [0x0c, 0x1c]                          # set 0x800 | 0x800000, taken
const FORCE_IDS := [0x23, 0x25, 0x2d, 0x2e, 0x2f, 0x30, 0x52]   # taken over a pending order
const FLAG_LOCKED := 0x800

# Per player: the single PENDING slot [stamp, a, b, id] (id 0 = empty).
var pend: Array = []
var flags := 0
# Per in-play player: the input ring (oldest first), of [stamp, a, b, id].
var ring: Array = []
var pushed: Array = []
var kinds: Array = []         # 2 = the local human, 1 = a computer player
var input_turn := 1           # [0x89d184]
var n := 0


func _init(player_kinds: Array = [2]) -> void:
	kinds = player_kinds.duplicate()
	n = kinds.size()
	pend = []
	for _p in range(4):
		pend.append([0, 0, 0, 0])
	ring = []
	pushed = []
	for _p in range(n):
		ring.append([])
		pushed.append(0)
	_push(0)                       # level start seeds the local ring (FUN_0043e320)


# FUN_00479cf0(player, order, a, b).
func queue(player: int, order: int, a: int, b: int) -> void:
	if (flags & FLAG_LOCKED) != 0:
		return
	var ok := false
	if order in LOCK_IDS:
		flags |= FLAG_LOCKED | 0x800000
		ok = true
	elif order in FORCE_IDS:
		ok = true
	else:
		ok = int((pend[player] as Array)[3]) == 0
	if ok:
		var s: Array = pend[player]
		s[1] = a & 0xffffffff
		s[2] = b & 0xffffffff
		s[3] = order & 0xff


# FUN_0043e320 / the push body of FUN_0043e3c0: the slot, stamped with the
# input turn, into the player's ring; once per input turn.
func _push(p: int) -> void:
	var s: Array = pend[p]
	s[0] = input_turn
	(ring[p] as Array).append(s.duplicate())
	pushed[p] = 1


# FUN_0043e3c0, once per DRAWN frame: every COMPUTER player's slot, once per
# input turn.
func frame_push() -> void:
	for p in range(n):
		if int(kinds[p]) == 1 and int(pushed[p]) == 0:
			_push(p)


# One overdue deadline (FUN_0043e480 .. FUN_0047ac30). Returns {ok, exec}: ok is
# false when the gather failed (the deadline is spent and NO turn runs), exec is
# the executed orders [[player, id, a, b, stamp], ...] in player order.
func deadline() -> Dictionary:
	for p in range(n):
		var r: Array = ring[p]
		if r.is_empty() or int((r[0] as Array)[0]) != input_turn:
			return {"ok": false, "exec": []}
	var cur: Array = []
	for p in range(n):
		cur.append((ring[p] as Array).pop_front())
		pushed[p] = 0
	input_turn += 1
	var ex: Array = []
	for p in range(n):
		var c: Array = cur[p]
		if int(c[3]) != 0:
			ex.append([p, int(c[3]), int(c[1]), int(c[2]), int(c[0])])
	_push(0)                       # FUN_0043e320, the local player only
	pend = []
	for _p in range(4):
		pend.append([0, 0, 0, 0])  # FUN_0047ac30
	return {"ok": true, "exec": ex}
