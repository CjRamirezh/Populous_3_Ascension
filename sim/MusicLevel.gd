extends RefCounted
#
# THE MUSIC'S LEVEL — the byte the drum chooser reads. DECODED 2026-10-22 in
# D3DPopTB.exe (docs/formats/sdt-audio.md "What raises the level").
#
# The per-turn update FUN_004ec6f0 zeroes it first (`mov [0x89d167], dl` at
# 0x4ec709, DL = 0) and copies it into the music object LAST
# (`music[+8] = byte [0x89d167]`, 0x4eca2d..0x4eca35), so it is recomputed from
# scratch every game turn out of what the things did in between. popwrites
# lists exactly four writers of the byte, and a raw E8 scan for the routines
# that hold them agrees:
#
#   0x4ec709  = 0, the top of the turn.
#   0x51a30b  = 1, at the HEAD of FUN_0051a2a0 — the attack-command handler —
#             `if (person[+0x2f] == local && level == 0) level = 1`, before the
#             switch on the sub-state. Its callers (rel32, 0x43286d / 0x432883
#             in the state dispatcher FUN_00432590 for states 0x13 attack-place
#             and 0x15 attack, 0x51a270 in the guard order FUN_00519f10, and
#             0x51fd28 in the 0x1c wrapper FUN_0051fce0) mean: one of OUR people
#             running an attack command, on a person OR on a building, in ANY
#             sub-state — walking to it, pulling, hammering.
#   0x5186ba  = 2, in the duel think FUN_00518630, unconditionally once both
#             fighters are live things of DIFFERENT tribes and either is ours.
#   0x51917c  = 2, in the melee think FUN_00518fb0: any slot holding one of
#             ours whose state is 0x19 (fighting in the melee).
#
# Level 2 is written without testing the byte and level 1 only over 0, so the
# turn's result is the MAX of the three cases, whatever order the things think
# in. That is all this function is.
#
# Ours: "running an attack command" is whichever of our three records holds the
# command — `batk` (sim/BuildingAttack.gd, the building sub-state 3), `attack`
# (Combat's 0x15 chase on a person) and `atk` (sim/AttackStates.gd, sub-states
# 1..8 and the guard order's attack). A person in a fight has left the command
# state (the duel and the melee own +0x2c), which is why the handler's write
# does not see him — and the fight's own write takes over.

const Person = preload("res://sim/Person.gd")

const CALM := 0
const BUSY := 1
const FIGHT := 2

const STATE_MELEE := 0x19         # `cmp byte [edi+0x2c], 0x19` at 0x519168


static func _live(p) -> bool:
	return p is Dictionary and not bool(p.get("dead", false)) \
		and int(p.get("health", 1)) > 0


# FUN_0051a2a0's head: is `p` inside the attack-command handler this turn?
static func in_attack_command(p: Dictionary) -> bool:
	if int(p.get("fight", 0)) != 0:
		return false
	if p.has("batk") or p.get("attack") != null or p.get("atk") != null:
		return true
	return false


static func compute(people_list: Array, duels: Array, melees: Array, local: int) -> int:
	# 0x5186ba — a duel between two tribes, either of them ours.
	for f in duels:
		var a = f.get("a")
		var b = f.get("b")
		if not _live(a) or not _live(b):
			continue
		var oa := int(a.get("owner", -1))
		var ob := int(b.get("owner", -1))
		if oa != ob and (oa == local or ob == local):
			return FIGHT
	# 0x51917c — one of ours fighting in a melee's slots.
	for f in melees:
		for q in f.get("slots", []):
			if _live(q) and int(q.get("owner", -1)) == local \
					and int(q.get("state", 0)) == STATE_MELEE:
				return FIGHT
	# 0x51a30b — one of ours in the attack handler.
	for p in people_list:
		if int(p.get("owner", -1)) == local and _live(p) and in_attack_command(p):
			return BUSY
	return CALM
