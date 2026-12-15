extends RefCounted
# THE ROUTE PROBE — `FUN_004ea970` and its airship finder `FUN_00466920`
# (docs/engine/pathfinding.md "The route probe", DECODED 2026-11-09; held case
# for case by the oracles `route_probe` and `vehicle_near`).
#
# Every planned walk and every reachability question goes through the probe:
#
#   1. clear "my last plan failed" (P+0x10 & 0x10000000);
#   2. a cell pair in the 8-entry FAILURE CACHE fails at once, with the bit;
#   3. no free route record (the 400-probe slot search) fails WITHOUT the bit
#      and without touching the cache;
#   4. the Auto Use Vehicles gate `veh` = player+0x93d & 0x20 and neither
#      P+0x10 & 8 nor P+0x14 & 0x2000 (this person may not use vehicles);
#   5. with `veh`, a walker on foot or in an airship whose pair is more than 5
#      cells apart first tries the nearest boardable AIRSHIP within 4 cells of
#      the start (planner with transitions off, to the airship's half-cell);
#   6. otherwise the ordinary plan, transitions = `veh`; with `veh` a failure
#      tries an airship 4..20 cells off;
#   7. a failure overwrites the first lowest-count cache entry with {16, key}
#      and sets the bit.
#
# A vehicle arm's success REWRITES the destination to the airship's half-cell
# and flags the record "ends at a vehicle". The probe never takes the record
# (only a caller that keeps the route raises its refcount), so a yes/no probe
# leaks nothing; it does move the pool cursor and it does write the cache.
#
# Everything here is pure: the planner, the slot search and the airship finder
# are injected, so the oracle can script them and Main can hand in the real
# ones (Main._route_probe).

const PopWorld = preload("res://sim/World.gd")

const F_PLAN_FAILED := 0x10000000
const F_NEAR := 0x8                 # P+0x10 & 8: "this command keeps him off vehicles" (exec_vehicle_bit)
const F14_NO_VEHICLES := 0x2000     # P+0x14 & 0x2000 (byte +0x15 & 0x20): the AI vehicle attack's DONT_USE_BOATS / put off an airship
const F_AIRSHIP := 0x2000000        # P+0x10 & 0x2000000, an airship rider
const CACHE_SLOTS := 8
const CACHE_LIFE := 0x10
const POOL_PROBES := 400            # 0x4eaa70: cmp edx, 0x190
const POOL_WRAP := 399              # 0x960679 is record index 399's address
const LONG_D2 := 100                # 0x4eab18: FUN_00450590 > 0x64
const NEAR_R := 0x800               # 4 cells
const FAR_R := 0x2800               # 20 cells
const WP_CAP := 23                  # 0x4ead09


# The Auto Use Vehicles gate (0x4eaaad / 0x4eabd2).
static func vehicle_gate(auto: bool, f10: int, f14: int) -> bool:
	return auto and (f10 & F_NEAR) == 0 and (f14 & F14_NO_VEHICLES) == 0


# FUN_00450590 on two half-cell points: squared distance, each axis folded at 0x80.
static func dist2(a: Vector2i, b: Vector2i) -> int:
	var dx := absi((b.x & 0xff) - (a.x & 0xff))
	var dy := absi((b.y & 0xff) - (a.y & 0xff))
	if dx > 0x80:
		dx = 0x100 - dx
	if dy > 0x80:
		dy = 0x100 - dy
	return dx * dx + dy * dy


static func cache_key(f: Vector2i, t: Vector2i) -> Array:
	return [f.x & 0xfe, f.y & 0xfe, t.x & 0xfe, t.y & 0xfe]


static func cache_hit(cache: Array, key: Array) -> bool:
	for e in cache:
		if int(e[0]) != 0 and int(e[1]) == key[0] and int(e[2]) == key[1] \
				and int(e[3]) == key[2] and int(e[4]) == key[3]:
			return true
	return false


# 0x4ead40: the FIRST entry holding the lowest count takes {16, key}.
static func cache_store(cache: Array, key: Array) -> void:
	while cache.size() < CACHE_SLOTS:
		cache.append([0, 0, 0, 0, 0])
	var best := -1
	var low := 0x0fffffff
	for i in range(CACHE_SLOTS):
		var c := int(cache[i][0])
		if c < low:
			low = c
			best = i
	cache[best] = [CACHE_LIFE, key[0], key[1], key[2], key[3]]


# 0x4eaa3f..0x4eaa96: from record index `cursor` (= the last handle issued),
# up to 400 probes, wrapping to index 0 at index 399. Returns [handle, cursor]
# (handle 0 = none free, cursor unchanged). `used.call(i)` is "record index i
# has a non-zero refcount".
static func pool_scan(cursor: int, used: Callable) -> Array:
	var i := cursor
	for _n in range(POOL_PROBES):
		if i >= POOL_WRAP:
			i = 0
		if not bool(used.call(i)):
			return [i + 1, i + 1]
		i += 1
	return [0, cursor]


# The start cell's centre as a position word (0x4eab21..0x4eab6f).
static func centre_word(h: Vector2i) -> Vector2i:
	return Vector2i(((h.x & 0xfe) + 1) << 8, ((h.y & 0xfe) + 1) << 8)


# FUN_004ea970. `st`: {f10, f14, auto, aboard (P+0x9f != 0), from, to
# (half-cell Vector2i), mode4}. `cache` is the failure cache (mutated). `pool_slot.call()`
# is the slot search, answering a handle or 0 (and moving the cursor).
# `plan.call(mode, from, to, mode4, transitions) -> int` is the planner (1 =
# no route). `find_vehicle.call(pos_word, rmin, rmax)` answers an airship's
# half-cell (Vector2i) or null.
# Returns {handle, f10, to, to_vehicle, cached}; handle 0 = no route.
static func probe(st: Dictionary, cache: Array, pool_slot: Callable, plan: Callable,
		find_vehicle: Callable) -> Dictionary:
	var f10: int = int(st.get("f10", 0)) & ~F_PLAN_FAILED
	var from: Vector2i = st["from"]
	var to: Vector2i = st["to"]
	var mode4 := int(st.get("mode4", 0))
	var out := {"handle": 0, "f10": f10, "to": to, "to_vehicle": false, "cached": false}
	var key := cache_key(from, to)
	if cache_hit(cache, key):
		out["f10"] = f10 | F_PLAN_FAILED
		out["cached"] = true
		return out
	var h := int(pool_slot.call())
	if h == 0:
		return out
	var veh := vehicle_gate(bool(st.get("auto", false)), f10, int(st.get("f14", 0)))
	var found := false
	var boat_rider: bool = bool(st.get("aboard", false)) and (f10 & F_AIRSHIP) == 0
	if veh and not boat_rider and dist2(from, to) > LONG_D2:
		var v = find_vehicle.call(centre_word(from), 0, NEAR_R)
		if v != null and int(plan.call(1, from, v, mode4, false)) != 1:
			to = v
			out["to_vehicle"] = true
			found = true
	if not found:
		if int(plan.call(0, from, to, mode4, veh)) != 1:
			found = true
		elif veh:
			var v2 = find_vehicle.call(centre_word(from), NEAR_R, FAR_R)
			if v2 != null and int(plan.call(1, from, v2, mode4, false)) != 1:
				to = v2
				out["to_vehicle"] = true
				found = true
	out["to"] = to
	if not found:
		cache_store(cache, key)
		out["f10"] = f10 | F_PLAN_FAILED
		return out
	out["handle"] = h
	return out


# The record fill (0x4eacdb..0x4ead3c): [flags, count]. Bit 1 = ends at a
# vehicle, bit 0 = some copied waypoint has a non-zero flag byte; the other
# bits of the old flags byte (4, private) are kept. `wp_flags[i]` is waypoint
# i's flag byte; the planner's count is capped at 23.
static func record_fill(old_flags: int, to_vehicle: bool, count: int, wp_flags: Array) -> Array:
	var f := old_flags & 0xfc
	if to_vehicle:
		f |= 2
	var n := mini(count & 0xff, WP_CAP)
	for i in range(n):
		if int(wp_flags[i]) != 0:
			f |= 1
	return [f, n]


# FUN_00466920 over `list` (the airship list in its own order): the nearest
# with squared torus distance (FUN_00450450 on position words) in
# [rmin^2, best), ties keeping the earlier. `pos_of.call(V) -> Vector2i` and
# `eligible.call(V) -> bool` (not dying, a free seat, parked, empty or driven
# by P's tribe, a computer player's AI has not claimed it) — asked only of a
# vehicle whose distance qualifies, as the engine does. Returns the index.
static func nearest_vehicle(pos: Vector2i, rmin: int, rmax: int, list: Array,
		pos_of: Callable, eligible: Callable) -> int:
	var best := -1
	var bound := rmax * rmax
	var lo := rmin * rmin
	for i in range(list.size()):
		var vp: Vector2i = pos_of.call(list[i])
		var d := sq_dist(pos, vp)
		if d < lo or d >= bound:
			continue
		if not bool(eligible.call(list[i])):
			continue
		best = i
		bound = d
	return best


# FUN_00450450: squared distance of two position words, each axis folded at 0x8000.
static func sq_dist(a: Vector2i, b: Vector2i) -> int:
	var dx := absi((b.x & 0xffff) - (a.x & 0xffff))
	var dy := absi((b.y & 0xffff) - (a.y & 0xffff))
	if dx > 0x8000:
		dx = 0x10000 - dx
	if dy > 0x8000:
		dy = 0x10000 - dy
	return dx * dx + dy * dy


# =============================================================================
# THE TWO PER-PERSON VEHICLE BITS (pathfinding.md "The two per-person vehicle
# bits", DECODED 2026-11-11; oracles exec_vehicle_bit, claim_vehicle_bit)
# =============================================================================

# The command types whose table byte `0x5a7dca + 22*type + 2` has bit 4
# (dword bit 0x40000): 0xb GUARD, 0x19 PATROL, 0x2b. Read from the exe; the
# oracle's `flagged_types` pins the list.
const NO_VEHICLE_CMDS := [0xb, 0x19, 0x2b]


# State 10's once-in-8 block (FUN_00432590, 0x4326b0..0x432721), run on a
# turn with `+0x2e & 7 == 0` while he holds a command. `type` = his current
# command type (+0xa7); `veh` = +0x9f; `live.call()` = FUN_004077e0 found the
# vehicle thing; `can_unload.call()` = FUN_00466f30(V, 1, 0); `get_off.call()`
# = FUN_00466c80(P, 0), which PUTS HIM OFF when a landing point exists and
# answers whether it did. Returns the new +0x10 word.
static func exec_vehicle_bit(f10: int, type: int, veh: int, live: Callable,
		can_unload: Callable, get_off: Callable) -> int:
	if not NO_VEHICLE_CMDS.has(type):
		return f10 & ~F_NEAR                         # 0x43271d
	if (f10 & F_NEAR) != 0:
		return f10                                   # 0x4326ce: kept
	if veh == 0:
		return f10 | F_NEAR                          # 0x432715: on foot
	if not bool(live.call()):
		return f10 | F_NEAR                          # 0x43270f: the vehicle is gone
	if bool(can_unload.call()) and bool(get_off.call()):
		return f10 | F_NEAR                          # 0x432709: put off, now on foot
	return f10


# FUN_004f2440(P, claim): writing a claim clears the reserved-driver bit
# (+0x7f & 1) always and the no-vehicles bit only when the claim is 0 (a new
# task taking him over keeps it). Returns [f14, f7f, claim].
static func claim_bits(f14: int, f7f: int, claim: int) -> Array:
	return [f14 & ~F14_NO_VEHICLES if claim == 0 else f14, f7f & 0xfe, claim & 0xff]


# FUN_004f2520(player, claim): every person of the player whose claim byte
# equals `claim` gets claim 0, +0x7f & 1 and +0x14 & 0x2000 cleared.
static func unclaim_bits(f14: int, f7f: int, af: int, claim: int) -> Array:
	if af != (claim & 0xff):
		return [f14, f7f, af]
	return [f14 & ~F14_NO_VEHICLES, f7f & 0xfe, 0]


# The sim's person-side halves: `f14` holds +0x14's 0x2000.
static func set_no_vehicles(p) -> void:
	if p is Dictionary:
		p["f14"] = int(p.get("f14", 0)) | F14_NO_VEHICLES


static func clear_no_vehicles(p) -> void:
	if p is Dictionary and p.has("f14"):
		var f := int(p["f14"]) & ~F14_NO_VEHICLES
		if f == 0:
			p.erase("f14")
		else:
			p["f14"] = f
