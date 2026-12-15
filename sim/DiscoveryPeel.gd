extends RefCounted
#
# THE DISCOVERY BUILDING FLIGHT'S FACE PEEL (D3DPopTB.exe FUN_004839f0 op 6 +
# FUN_00473210; DECODED 2026-10-21, docs/engine/decodes/discovery_swirl.md 7.3,
# held to gamedata/oracle/d1_disc_detach.json by tests/d2f_tests.gd).
#
# In the last stage every face of the building's model gets flag 2 at t = 0
# (t = tick - 12). A flag-2 face is not moved; its `push` is a running max of its
# summed view depth z0+z1+z2+3000, and it gets flag 4 on the first DRAW whose sum
# fails to rise (the spinning model carries it past its farthest point) - at most
# FOUR faces a draw, in face order among the qualified. The next STEP turns flag 4
# into flag 1 (detached, frozen yaw, spin 10 then decremented the same step): the
# face is drawn at spin 9..1 and gone at 0, flying to the building's tile.
#
# The per-face t lists are the engine's own, run in Unicorn (the real
# FUN_00473210 and its matrix helpers over the real OBJS/FACS/PNTS), so this
# keys each face off that list instead of re-deriving the depth test with the
# 14-bit matrices - the brief's first option. They are read at run time from the
# fixture (committed, produced by tools/oracle_cases.py).
#
# The stage machine around them, step by step (`n` = tick, `t` = tick - 12):
#   * a face whose flag-4 draw was t_f detaches in the step t = t_f + 1;
#   * the step on which the LAST face detaches also runs
#       `tick = max(tick, dur - 10)` (0x483e75..0x483e86) - the run-out jumps;
#   * t == 30 (the countdown cut, `0x483f44`) runs only if the stage reaches it
#     first - i.e. exactly when the last detachment is at t >= 30, which is the
#     table's "yes" rows: types 3, 5, 8, 13..16;
#   * the stage ends on the step whose tick is >= dur (100).

const FIXTURE := "res://gamedata/oracle/d1_disc_detach.json"
const DUR := 100
const DEPART_TICK := 12
const CUT_T := 30
const PRE_FRAMES := 19 + 23 + 31           # stages 1..3 (script 18 / 22 / 30)
const SPIN_START := 10                     # a detaching face's spin, then -1

static var _table := {}


# building type -> Array of int, the stage-6 t of each face's flag-4 draw, in
# face order (world 2; worlds 3..7 are identical). Empty when the fixture is
# missing.
static func table() -> Dictionary:
	if not _table.is_empty():
		return _table
	var f := FileAccess.open(FIXTURE, FileAccess.READ)
	if f == null:
		return _table
	var doc = JSON.parse_string(f.get_as_text())
	if not (doc is Dictionary):
		return _table
	for c in doc["cases"]:
		if int(c[0]) != 2:
			continue
		var ts: Array = []
		for v in c[4]:
			ts.append(int(v))
		_table[int(c[1])] = ts
	return _table


static func faces_for(type: int) -> Array:
	return table().get(type, [])


# The step on which face `i` (flag-4 draw t_f) turns detached.
static func detach_step(t_f: int) -> int:
	return t_f + 1


# The spin a detached face is DRAWN at, `age` steps after the one that detached
# it (age 0): 10 is set and decremented in the same step, so 9, 8 ... 1, then 0
# (invisible).
static func spin_at(age: int) -> int:
	return maxi(SPIN_START - 1 - age, 0)


# Run the stage-6 machine over a face list. Returns
#   {"cut": bool        the t == 30 countdown cut ran,
#    "cut_tick": int,   the tick it ran on (-1 if not),
#    "steps": int,      steps the stage took,
#    "frames": int,     the whole flight (stages 1..3 + this),
#    "jump_tick": int}  the tick of the step that jumped (-1 with no faces)
static func run(t_list: Array) -> Dictionary:
	var out := {"cut": false, "cut_tick": -1, "steps": 0, "frames": 0, "jump_tick": -1}
	# With no faces the "all detached" test is already true at t = 0 (0x483e39):
	# the 97-frame path the doc names (73 + 24).
	var last := -1
	for v in t_list:
		last = maxi(last, int(v))
	var tick := 0
	var steps := 0
	var jumped := false
	while true:
		var t := tick - DEPART_TICK
		steps += 1
		var next_tick := tick + 1
		if t >= 0 and t == detach_step(last) and not jumped:
			jumped = true
			out["jump_tick"] = tick
			next_tick = maxi(next_tick, DUR - 10)
		if t == CUT_T:
			out["cut"] = true
			out["cut_tick"] = tick
		if tick >= DUR:
			break
		tick = next_tick
	out["steps"] = steps
	out["frames"] = PRE_FRAMES + steps
	return out
