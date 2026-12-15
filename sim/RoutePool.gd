extends RefCounted
# THE ROUTE POOL — `FUN_004ea970` / `FUN_004ea550` (docs/engine/pathfinding.md,
# "The JNav cap and the route pool"; docs/engine/decodes/vehicles.md 12.11).
#
# A route is a RECORD, and a walker holds a HANDLE to one (`P[+0x63]`, our
# `route_id`). The pool is 400 records of 0x6d bytes at 0x955c96, handles
# 1-based; the allocation search starts just after the last handle issued
# ([0x9557ac]) and wraps when its pointer reaches 0x960679, which is the
# 400th record's own address — so **record 400 is never handed out: 399 are
# usable**. When none is free `FUN_004ea970` returns 0 BEFORE the failure cache
# is written and before the vehicle fallback: the walker neither enters
# can't-get-there nor looks for a boat, he walks STRAIGHT at his goal.
#
# REUSE (`FUN_004ea550`, tried first): probe `[0x9557b0]` (the live count)
# records backwards from the last one used ([0x9557ae]) for a live, non-private
# record with the same (from, to) half-cell pair — or, only when the record uses
# no vehicle (`flags & 3 == 0`) and the walker is not aboard, the same `to` with
# `from` within 2 half-cells on each axis (torus 256). Vehicle routes are
# therefore NEVER shared by destination alone: only from the very same
# half-cell.
#
# The engine keeps a refcount per record and releases at every route end. We
# derive the refcount instead (OURS): `sync()` takes the set of handles any
# live walker still holds and frees the rest, once per turn. A record freed a
# few moments late is the only difference, and it can only make the pool
# look slightly fuller than the engine's.
#
# The per-tribe JNav CAP is not modelled because it is OFF in retail: both cap
# bytes ([0x89ce5d]/[0x89ce5f]) are reset to 0 at every planner reset and a cap
# of 0 means "no cap" (debug option "JNav Max Count" only).

const USABLE := 399               # records 1..399; the 400th is never issued
const SLOTS := 400                # the allocation search's probe count
const NEAR := 2                   # foot reuse: `from` within 2 half-cells per axis
const TORUS := 256                # half-cells

const FLAG_BOAT := 1              # the route uses a boat
const FLAG_VEHICLE := 2           # it ends at a vehicle

var recs: Dictionary = {}         # handle -> {from, to, flags, cells, cflags, ready}
var rover := 0                    # [0x9557ac]: the last handle issued
var reuse_rover := 0              # [0x9557ae]: the last handle reused or assigned
var synced_turn := -1


# Free every record no live walker holds (our derived refcount).
func sync(held: Dictionary) -> void:
	for h in recs.keys():
		if not held.has(h):
			recs.erase(h)


func live_count() -> int:
	return recs.size()


# The allocation search: SLOTS probes starting just after the rover, the pointer
# wrapping to handle 1 on reaching the 400th record. 0 when the pool is full.
func alloc(from: Vector2i, to: Vector2i, flags := 0) -> int:
	var h := rover
	for i in range(SLOTS):
		h += 1
		if h >= SLOTS:
			h = 1
		if not recs.has(h):
			recs[h] = {"from": from, "to": to, "flags": flags, "cells": [],
				"cflags": [], "ready": false}
			rover = h
			reuse_rover = h
			return h
	return 0


# Fill an allocated record with the route the planner found (it becomes
# shareable). `flags` are the record's: 1 when any waypoint is afloat.
func commit(h: int, cells: Array, cflags: Array, flags: int) -> void:
	if not recs.has(h):
		return
	var r: Dictionary = recs[h]
	r["cells"] = cells.duplicate()
	r["cflags"] = cflags.duplicate()
	r["flags"] = flags
	r["ready"] = true


static func _near(a: int, b: int) -> bool:
	var d := absi(a - b) % TORUS
	return mini(d, TORUS - d) <= NEAR


# FUN_004ea550: a live, committed record this walker may share, else 0. `aboard`
# is `word P[+0x9f] != 0`. Probes the live count backwards from the reuse rover.
func find_reuse(from: Vector2i, to: Vector2i, aboard: bool) -> int:
	var h := reuse_rover
	for i in range(recs.size()):
		if h < 1:
			h = USABLE
		var r = recs.get(h, null)
		if r != null and bool(r["ready"]):
			var rf: Vector2i = r["from"]
			var rt: Vector2i = r["to"]
			if rf == from and rt == to:
				reuse_rover = h
				return h
			if (int(r["flags"]) & 3) == 0 and not aboard and rt == to \
					and _near(rf.x, from.x) and _near(rf.y, from.y):
				reuse_rover = h
				return h
		h -= 1
	return 0
