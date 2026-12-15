extends RefCounted
#
# THE PER-TYPE THING PHASE COUNTER (thing +0x2e's start) - B-AIW6.
# D3DPopTB.exe FUN_004ed8a0 (the generic thing create); DECODED 2026-10-21,
# docs/engine/decodes/ai_worship_residue.md section 9; held to
# gamedata/oracle/aiw_thing_phase.json (300 cases) by tests/aiw_tests.gd.
#
# A new thing's `+0x2e` is `byte[0x96eac1 + type]`, and that byte then advances
# by one - unless `[0x5a6831 + 3*type] & 0x10`, which is set for type 10
# (internal) only (0x4eda23..0x4eda35). So the k-th thing of a type made this
# level starts at (k-1) & 0xff, every OWNER shares the one counter per type, and
# level-loaded things take the first values in file order. The twelve counters
# are zeroed at level set-up (FUN_0042bfa0, 0x42bfe7). The thing loop adds one
# to `+0x2e` immediately BEFORE each think (0x4ec8b3, 0x4ec931), so on its
# n-th think a thing reads (start + n) & 0xff.
#
# The engine's type ids are the level-file categories: 1 person, 2 building,
# 5 scenery, 6 general (sites, triggers), 7 effect, 9 shape.

const TYPES := 12
const NO_ADVANCE := [10]

var ctr: Array = []


func _init() -> void:
	reset()


func reset() -> void:
	ctr = []
	ctr.resize(TYPES)
	ctr.fill(0)


# The create: this thing's `+0x2e`, and the counter moves on.
func create(type: int) -> int:
	if type < 0 or type >= TYPES:
		return 0
	var v := int(ctr[type])
	if not NO_ADVANCE.has(type):
		ctr[type] = (v + 1) & 0xff
	return v
