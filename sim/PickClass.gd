extends RefCounted
#
# THE PICK CLASS — `(person[+0x76] >> 12) & 7`, written per person by
# FUN_004f42c0 and read by the panel's "select one" (FUN_00451720, status 0).
# docs/formats/unit-selection.md "[2026-10-21b]" section 1 (DECODED), held case
# for case to oracle `pick_class` (D3DPopTB.exe run in Unicorn, 2,399 cases).
#
#   cls = 6                                   everyone else
#   cls = 0   if the state's flag byte has 8 ("available": 1, 0x0d, 0x11, 0x12,
#             0x13, 0x15, 0x1e) and the person is in no AI task (+0xaf == 0),
#             or the AI-order bit (+0x14 & 1) is set
#   cls = 1   state 0x0a / 0x21 holding an UNDONE command of type 6 — a building
#             CREW; the pass ENDS here
#   if the person is in a building (+0x0e & 0x80) and the building on his cell
#   is live and a building thing (+0x2a == 2):
#       trainer   (type flags +0x48 & 1)        cls = 5
#       dwelling  (type flags +0x48 & 0x20):    large hut (subtype 3)  2
#                                               FULL (capacity == occupants) 4
#                                               otherwise              3
#       any other building leaves cls as it was
#   p[+0x76] = (p[+0x76] & 0x8fff) | cls << 12
#
# ONE TRIBE A TURN: the engine runs the pass for tribe `turn % tribes` only
# (`refresh_turn`), so a tribe's classes are at most `tribes` turns stale. Main
# calls the per-turn hook (`refresh_turn`, Main.gd turn loop), and the panel's
# click also refreshes the LOCAL tribe first (`refresh_tribe`), the same pass
# with no staleness — a departure recorded in docs/formats/unit-selection.md.

const Census = preload("res://sim/Census.gd")
const Person = preload("res://sim/Person.gd")

const AVAILABLE_STATES := [1, 0x0d, 0x11, 0x12, 0x13, 0x15, 0x1e]
const CMD_BUILD := 6
const STATE_CMD_A := 0x0a
const STATE_CMD_B := 0x21

const F_TRAINER := 0x1
const F_DWELLING := 0x20
const LARGE_HUT := 3
const THING_BUILDING := 2

# The order the panel's "select one" sweeps the classes: byte table 0x0059cd94.
const SWEEP := [0, 2, 4, 3, 1, 5, 6]


# `b` = {} for no building on the cell, else {"live": bool, "class": int (thing
# +0x2a), "subtype": int, "occupants": int (+0xa6), "flags": int (BLDG[+0x48]),
# "cap": int (BLDG[+0x20])}. `cmd_type` is the current command's type (-1 / 0
# for none) and `cmd_done` its cancelled/finished bit (rec[1] & 1).
static func classify(state: int, claimed: int, ai_order: bool, in_building: bool,
		cmd_type: int, cmd_done: bool, b: Dictionary) -> int:
	var cls := 6
	if (AVAILABLE_STATES.has(state) and claimed == 0) or ai_order:
		cls = 0
	if state == STATE_CMD_A or state == STATE_CMD_B:
		if cmd_type > 0 and not cmd_done and cmd_type == CMD_BUILD:
			return 1
	if in_building and not b.is_empty() and bool(b.get("live", false)) \
			and int(b.get("class", 0)) == THING_BUILDING:
		var f := int(b.get("flags", 0))
		if (f & F_TRAINER) != 0:
			cls = 5
		elif (f & F_DWELLING) != 0:
			if int(b.get("subtype", 0)) == LARGE_HUT:
				cls = 2
			elif int(b.get("cap", 0)) == int(b.get("occupants", 0)):
				cls = 4
			else:
				cls = 3
	return cls


# `(p[+0x76] & 0x8fff) | cls << 12`.
static func write76(old76: int, cls: int) -> int:
	return ((old76 & 0x8fff) | (cls << 12)) & 0xffff


static func class_of_76(w76: int) -> int:
	return (w76 >> 12) & 7


# One of OUR people. `buildings` supplies the building on his cell and its type
# record. The engine's state number is Census.engine_state (inside = 0x15, a
# standing follower's idle states); a building CREW is a person on a live plan
# (`plan >= 0`, sim/Construction.gd) — this sim's form of "state 10 holding a
# command-6 record".
static func of_person(q: Dictionary, buildings) -> int:
	var inside := (int(q.get("flags", 0)) & 0x800000) != 0
	var state := Census.engine_state(q)
	var cmd_type := Person.command_type(q)
	if int(q.get("plan", -1)) >= 0:
		state = STATE_CMD_A
		cmd_type = CMD_BUILD
	var b := {}
	if inside and buildings != null:
		var id: int = buildings.building_on_cell(int(q.get("gx", 0)), int(q.get("gy", 0)))
		if id >= 0:
			var rec: Dictionary = buildings.items[id]
			var sub := int(rec["subtype"])
			b = {"live": (int(rec["flags"]) & 0x40000000) == 0,
				"class": THING_BUILDING, "subtype": sub,
				"occupants": int(rec["occupants"]),
				"flags": buildings.types.geti(sub, "flags", 0),
				"cap": buildings.types.capacity(sub)}
	return classify(state, int(q.get("ai_claim", 0)), bool(q.get("ai_ordered", false)),
		inside, cmd_type, false, b)


# FUN_004f42c0's per-person write for one tribe.
static func refresh_tribe(list: Array, tribe: int, buildings) -> void:
	for q in list:
		if bool(q.get("dead", false)) or int(q.get("owner", -1)) != tribe:
			continue
		q["pick_class"] = of_person(q, buildings)


# The turn hook: tribe `turn % tribes` only (0x4f42c0 at 0x4eca18).
static func refresh_turn(list: Array, turn: int, tribes: int, buildings) -> void:
	if tribes <= 0:
		return
	refresh_tribe(list, turn % tribes, buildings)
