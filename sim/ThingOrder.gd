extends RefCounted
#
# THING ORDER — which thing thinks when inside one game turn.
# Decoded 2026-10-21, docs/engine/decodes/turn_order.md (FUN_004ec6f0).
#
# The engine keeps EVERY thing on one live list and HEAD-inserts a new one
# (FUN_004ed8a0, 0x4ed9b8..0x4ed9cd), then the turn walks it head to tail
# (0x4ec898): NEWER THINGS THINK FIRST. A thing made during the walk went to the
# head behind the walker, so it first thinks the NEXT turn. The side lists
# (melee, duel, second thinks, per-player) are emptied and rebuilt by the census
# every turn by walking the live list head-first and HEAD-inserting, so they are
# in CREATION order, oldest first.
#
# This project does not have one thing list: People, Vehicles, Tornado,
# Shockwave, WoodPiles ... each keep their own, in creation order, and each
# subsystem sweeps its own list once per turn. This module is the thing that
# makes those sweeps agree with the engine's:
#
#   * `stamp()` — a process-wide monotonically increasing creation SERIAL, never
#     reused (the engine's order is the moment of creation; pool index and slot
#     reuse play no part). Every record that can be ordered against another
#     subsystem's carries one in "order".
#   * `newest_first(list)` — the main pass over an array kept in creation
#     order. A COPY, so a thing created or removed by a think is not walked
#     this turn (the walker already holds its successor, and a new thing is
#     behind it).
#   * `oldest_first(list)` — the census-built side lists.
#   * `older(a, b)` — does record a sit LATER on the live list than b (so b's
#     think this turn comes first)? Used where a think in one subsystem acts on
#     a record from another and the engine's answer to "does the target also
#     think this turn" is "iff it is older".
#
# NEWEST_FIRST is the single switch the head-insertion perturbation flips.

const NEWEST_FIRST := true

static var _next_serial := 1
static var _next_link := 1


static func stamp() -> int:
	var s := _next_serial
	_next_serial += 1
	return s


# A cell-LINK serial: every place and relink (FUN_004ee470 / FUN_004ee580) pushes
# the thing on the HEAD of its cell's list, so a cell's list is ordered by when
# each thing last arrived there, newest first, across every thing type
# (mover.md §6.2). `People._index_add` and `Vehicles` stamp this in "link".
static func link_stamp() -> int:
	var s := _next_link
	_next_link += 1
	return s


# The main pass order over a creation-ordered array (oldest at index 0).
static func newest_first(list: Array) -> Array:
	var out := list.duplicate()
	if NEWEST_FIRST:
		out.reverse()
	return out


# A side list: the census head-inserts while walking head-first, so the result
# runs oldest first — creation order, which is how our arrays are kept.
static func oldest_first(list: Array) -> Array:
	return list.duplicate()


# `a` is OLDER than `b`: created earlier, so it sits later on the live list and,
# when b's think acts on it, thinks AFTER b in the same pass.
static func older(a: Dictionary, b: Dictionary) -> bool:
	return int(a.get("order", 0)) < int(b.get("order", 0))


# Vehicles, shockwaves and unloaded leapers, ONE pass, newest first
# (vehicles.md 12.7, 12.9). A vehicle
# older than the strike is hit first and consumes the fresh hit in the same
# turn; one made mid-strike thinks first and sees each shockwave turn a turn
# late. Both arguments are optional (null = none of that kind). Things made
# during the pass - a break-up's shockwave - are not in the snapshot, so they
# first think next turn.
static func vehicle_shockwave_pass(vehicles, shockwave) -> void:
	var q: Array = []
	if vehicles != null:
		vehicles.begin_turn(false)
		for id in vehicles.items.keys():
			var V = vehicles.items[id]
			q.append({"order": int(V.get("order", 0)), "i": q.size(), "v": V})
		# A leaper's flight is his own person think's physics (0x4d32d6), so
		# he moves at his own place on the list (Vehicles.leap_one).
		for P in vehicles.leapers:
			q.append({"order": int(P.get("order", 0)), "i": q.size(), "p": P})
	if shockwave != null:
		for sw in shockwave.list:
			q.append({"order": int(sw.get("order", 0)), "i": q.size(), "s": sw})
	q.sort_custom(func(a, b):
		if int(a["order"]) != int(b["order"]):
			return int(a["order"]) > int(b["order"])
		return int(a["i"]) < int(b["i"]))
	for it in q:
		if it.has("v"):
			vehicles.think_one(it["v"])
		elif it.has("p"):
			vehicles.leap_one(it["p"])
		else:
			shockwave.think_one(it["s"])
