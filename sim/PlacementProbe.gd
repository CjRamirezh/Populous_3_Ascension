extends RefCounted
#
# THE WORLD AS THE PLACEMENT RULES SEE IT.
#
# sim/Placement.gd is FUN_004b9a20's rules (docs/formats/ground-markers.md §10)
# and asks the world only these questions, in the engine's own terms (cell
# flags, the thing on `cell[+8]`, the terrain class's SOLID bit). Two things
# answer them: sim/PlacementLive.gd, over the running game, and the oracle
# test's stub, which stages exactly what tools/oracle_cases.py staged in the
# exe (tests/run_tests.gd `_oracle_place_bad`). Cell arguments are already
# wrapped by the caller.

const FLAG_SEEN := 0x8           # E2_ME_FLAGS_PLAYER_SEEN: explored (fog of war)
const FLAG_THING := 0x2          # a scenery thing on the cell's list
const FLAG_BUILDING := 0x200     # a building's footprint
const FLAG_PLAN := 0x400         # a planned site's marker
const FLAG_SITE := 0x10000       # a reincarnation site's disc (FUN_0044ff80)
# DAMAGED LAND: set with the burn byte by the building's wood-death scorch
# (FUN_0040b230, `or [eax], 0x4000000` at 0x40b29e), the Volcano (0x50e8ea),
# the fire agent (FUN_00512a60, 0x512b94..0x512ebb) and the rift fire
# (FUN_005134c0, 0x51354a); cleared when the scar cools (FUN_00450b30,
# 0x450bb7 / 0x450c9c). World keeps it as `burn != 0`.
const FLAG_DAMAGED := 0x4000000

const KIND_BUILDING := 2         # the thing at cell[+8]: type 2 ...
const KIND_PLAN := 9             # ... or type 9


# The fog option (`[0x895da8] & 4`): when on, rule c refuses a human's
# building on a cell whose FLAG_SEEN is clear.
func fog_on() -> bool:
	return false


# Corner altitude at the cell's low corner, raw units.
func alt(_x: int, _y: int) -> int:
	return 0


# `[0x5aa328 + 14*class] & 1` — the cell's terrain class is solid land.
func solid(_x: int, _y: int) -> bool:
	return true


# cell[+0]: FLAG_* bits above.
func cell_flags(_x: int, _y: int) -> int:
	return 0


# The building or plan named by cell[+8] & 0x3ff: {} when none, else
# {"id", "kind" (KIND_*), "owner", "sub" (a building's subtype, a plan's
# +0x9e), "state" (+0x2c)}.
func occupant(_x: int, _y: int) -> Dictionary:
	return {}


# The scenery subtype standing on the cell, or -1.
func scenery(_x: int, _y: int) -> int:
	return -1


# `cell[+0xb] & 0xf` - 1 on a site-disc cell: whose disc it is, or -1.
func site_owner(_x: int, _y: int) -> int:
	return -1


# `typerec[sub][+0x49] & 1` — the medium and large huts: a hut being upgraded
# still anchors the base (0x5a7271 & 1).
func keeps_anchor(_sub: int) -> bool:
	return false


# FUN_00518200(cell centre, 0) == 0: a person can stand there.
func standable(_x: int, _y: int) -> bool:
	return true


# FUN_00518200(door point, 0): 0 = a person may stand there, else 1 a
# building, 2 cell flag 4, 3 the walk mask, 4 not SOLID.
func door_code(x: int, y: int) -> int:
	return 0 if standable(x, y) else 4


# `player[+0x925] + player[+0x929]`: the owner's buildings plus plans.
func building_count(_owner: int) -> int:
	return 0


# --- QUESTIONS WITH A DEFINITION HERE AND, MAYBE, A FASTER EXACT ANSWER -------
# (2026-10-21, level 2025's crowded-base cost.) The computer player's site
# search asks the rules thousands of times a turn; PlacementLive memoises or
# short-cuts these, and `test_placement_fast_paths` holds every override equal
# to the definition below cell for cell.

# FUN_0044f600: max - min of the cell's four corner altitudes.
func relief(x: int, y: int) -> int:
	return relief_def(x, y)


func relief_def(x: int, y: int) -> int:
	var m := 127
	var a: int = alt(x & m, y & m)
	var lo := a
	var hi := a
	for d in [[1, 0], [0, 1], [1, 1]]:
		var v: int = alt((x + d[0]) & m, (y + d[1]) & m)
		lo = mini(lo, v)
		hi = maxi(hi, v)
	return hi - lo


# Is there a building or plan on the cell: `not occupant(x, y).is_empty()`.
func has_occupant(x: int, y: int) -> bool:
	return not occupant(x, y).is_empty()


# True when `anchor_at` answers Placement.is_anchor's question directly.
var fast_anchor := false


func anchor_at(_owner: int, _x: int, _y: int) -> bool:
	return false
