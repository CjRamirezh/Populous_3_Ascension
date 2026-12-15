extends RefCounted
#
# CELL FLAG 0x2 (OBSTACLE) and 0x80000 (OBSTACLE_NO_WALK) — FUN_0044fad0.
# docs/engine/decodes/idle_movement.md §8.7.14 (b). Held case for case to the
# engine's own execution by test_oracle_cell_obstacle (gamedata/oracle/
# cell_obstacle.json, 4,500 cases).
#
# The engine re-derives both bits from a cell's thing list whenever scenery is
# created or removed:
#
#     for each thing on the list (head +6, next +0x20):
#         if obst: break                    ; stops after the first obstacle
#         obst = scenery and row[sub] & 0x80000
#         if scenery and row[sub] byte+2 & 0x10 and not (sub == 14 and +0x88 == 1):
#             nowalk = 1
#     cell = obst ? cell | 2 : cell & ~2
#     cell = nowalk ? cell | 0x80000 : cell & ~0x80000
#     if nowalk changed: FUN_00422a60(pos, 1)       ; rebuild the passability masks
#
# The per-subtype row flags (0x5a79c4 + 24*sub) are compiled, no binding row:
# these tables are read from the oracle's staging, not chosen.

const T_SCENERY := 5

# Row flag 0x80000: trees 1..6, stone head 9, fire 10, RS pillar 12, portal 14,
# island 15, bridge 16, 18, 19, 20. NOT plants 0/7/8, wood pile 11, rock 13,
# dormant tree 17.
const OBSTACLE_SUBS := [1, 2, 3, 4, 5, 6, 9, 10, 12, 14, 15, 16, 18, 19, 20]
# Row byte +2 & 0x10: head 9 and portal 14 (the portal only while +0x88 != 1).
const NOWALK_SUBS := [9, 14]
# Row flag 0x1 (food): trees 1..6 and plants 7, 8.
const FOOD_SUBS := [1, 2, 3, 4, 5, 6, 7, 8]

const FLAG_OBSTACLE := 0x2
const FLAG_NO_WALK := 0x80000


static func is_obstacle(t: Array) -> bool:
	return int(t[0]) == T_SCENERY and OBSTACLE_SUBS.has(int(t[1]))


static func is_nowalk(t: Array, p88: int) -> bool:
	if int(t[0]) != T_SCENERY or not NOWALK_SUBS.has(int(t[1])):
		return false
	return not (int(t[1]) == 14 and p88 == 1)


# FUN_0044fad0 on a cell: `things` = [[type, subtype], ...] in list order,
# `p88` the parallel +0x88 bytes. Returns [flags_after, mask_rebuild].
static func update(flags: int, things: Array, p88: Array) -> Array:
	var obst := false
	var nowalk := false
	for i in range(things.size()):
		if obst:
			break
		var t: Array = things[i]
		obst = is_obstacle(t)
		if is_nowalk(t, int(p88[i]) if i < p88.size() else 0):
			nowalk = true
	var after: int = (flags | FLAG_OBSTACLE) if obst else (flags & ~FLAG_OBSTACLE)
	after = (after | FLAG_NO_WALK) if nowalk else (after & ~FLAG_NO_WALK)
	var rebuild: bool = ((flags & FLAG_NO_WALK) != 0) != nowalk
	return [after & 0xffffffff, rebuild]


# The tree search's gate (FUN_004d48e0 tests flag 0x2) ...
static func holds_obstacle(things: Array) -> bool:
	for t in things:
		if is_obstacle(t):
			return true
	return false


# ... and what it then looks for: the FIRST food scenery on the list, or -1.
# A plant therefore counts only on a cell that also holds an obstacle.
static func first_food(things: Array) -> int:
	if not holds_obstacle(things):
		return -1
	for i in range(things.size()):
		var t: Array = things[i]
		if int(t[0]) == T_SCENERY and FOOD_SUBS.has(int(t[1])):
			return i
	return -1
