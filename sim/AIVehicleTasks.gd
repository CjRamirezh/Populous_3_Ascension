extends RefCounted
#
# THE COMPUTER PLAYER'S VEHICLE MODULES AND TASKS, over GameAISim's live state.
# docs/formats/ai-computer-player.md ("Decoded: the VEHICLE modules", P.4):
#
#   module 3  BUILD_VEHICLE        0x4e5ca0   task 16  0x4c9920
#   module 5  FETCH_LOST_PEOPLE    0x4e5ee0   task 17  0x4c9bf0   (the ferry)
#   module 6  FETCH_LOST_VEHICLE   0x4e5f30   task 18  0x4ca320
#   module 7  FETCH_FAR_VEHICLE    0x4e5f80   task 19  0x4caac0
#   plus the 16-turn inline passes of FUN_004615f0 (0x4617de lost people,
#   0x4619ac far vehicle).
#
# Everything here is a STATIC function taking the GameAISim as its first
# argument (`ai`), so there is no back-reference cycle and the file reads as an
# extension of the seam. The pure arithmetic lives in sim/AIVehicles.gd and is
# held to the exe's own execution; THIS file is the wiring, and it is held to
# tests with mock hooks.
#
# WHAT THIS SIM DOES NOT HAVE, named (each stands in as described):
#   * Person state 0xe ("parked") is `GameAISim.AI_PARK`, the `+0x7a & 0x80`
#     bit the ring dispatch selects by (park_person / parked_selection /
#     unpark_all / lock_unpark; ai_vehicles.md 3.5, DECODED with the per-site
#     audit). The claim byte `+0xaf` is membership of `t["party"]`, which
#     `_claim` / `take_claim_party` keep unique per player (0x4f2440 overwrites).
#   * The command ring (`0x00435730`): orders go through three hooks Main
#     installs -- `order_party_to` (command 3), `order_board` (command 0x16)
#     and `order_disembark` (command 0x17). The engine QUEUES a sequence on one
#     person; here a task issues the legs itself, one per step.
#   * The route record (`0x955c29`) is Main's planner through `vehicle_route`
#     / `vehicle_route_from` (cells + the per-waypoint vehicle byte): task 19's
#     route home, the boarding pass's driver sent home, task 17's landing. The
#     docking ring `0x4cec10` is `docking_ring` (oracle vehicle_ring).
#   * The line probe `0x421da0` (DECODED, oracle b_line_probe) is `AIV.line_probe`.
#   * `V+0x92`'s "given up" (tribe+10) and tribe+3 bits, the ferry claim
#     `+0xa2` and the 255-turn cooldown `+0xa3` live on the vehicle record as
#     `ai_given`, `ai_t3`, `ai_claim`, `ai_cool` (GameAISim decrements the
#     cooldown once per game turn).

const AIV = preload("res://sim/AIVehicles.gd")
const Person = preload("res://sim/Person.gd")
const Alliances = preload("res://sim/Alliances.gd")
const Spy = preload("res://sim/Spy.gd")
const World = preload("res://sim/World.gd")
const Veh = preload("res://sim/Vehicles.gd")
const CantGetThere = preload("res://sim/CantGetThere.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const RouteProbe = preload("res://sim/RouteProbe.gd")

const STATE_BUILD_VEHICLE := 16
const STATE_FETCH_LOST_PEOPLE := 17
const STATE_FETCH_LOST_VEHICLE := 18
const STATE_FETCH_FAR_VEHICLE := 19
const ATTR_PEOPLE_PER_BOAT := 20
const ATTR_PEOPLE_PER_BALLOON := 21
const ATTR_PREF_BOAT_DRIVERS := 37
const ATTR_PREF_BALLOON_DRIVERS := 38
const BUILD_GATHER_CAP := 100          # `min(.., 100)` at 0x4c9920 state 3
const WATCHDOG := 600                  # unsigned word, 0x4ca7d7
const FAR_SQ := 0x1900000              # 10 cells squared, 0x4619.. / state 3
const LOST_PHASE := 5                  # (2*tribe + turn - 5) & 0xf == 0
const FAR_PHASE := 3                   # (2*tribe + turn + 3) & 0xf == 0
const T_LOST_END := 0xb                # task 17's end state (0x4f24d0, the ferry unclaim)


# =============================================================================
# SMALL SHARED THINGS
# =============================================================================

# The live thing list `[0x890324]` as every AI walk here reads it: a new thing
# goes to the HEAD (FUN_004ed8a0, 0x4ed9b8), so the walk meets the NEWEST
# vehicle first (docs/engine/decodes/turn_order.md section 1). The vehicle
# table is kept in creation order, so this is its reverse.
static func vehicle_list(ai) -> Array:
	var out: Array = []
	if ai.vehicles == null:
		return out
	for id in ai.vehicles.items:
		var V: Dictionary = ai.vehicles.items[id]
		if not bool(V.get("dead", false)):
			out.append(V)
	return ThingOrder.newest_first(out)


static func is_air(V: Dictionary) -> bool:
	return int(V["sub"]) >= 3


static func vcell(V: Dictionary) -> Vector2i:
	return Vector2i(Veh.cell_of(int(V["x"])), Veh.cell_of(int(V["y"])))


static func driver_of(V: Dictionary):
	var slots: Array = V["slots"]
	return slots[0] if slots.size() > 0 else null


# `0x4f77e0(p, k1, k2)`: DRIVEN vehicles of the subtype family -- occupied, the
# driver alive, of the tribe, idle.
static func driven_count(ai, player: int, k1: int, k2: int) -> int:
	var n := 0
	for V in vehicle_list(ai):
		var s := int(V["sub"])
		if s != k1 and s != k2:
			continue
		var d = driver_of(V)
		if d == null or int(V["count"]) <= 0 or bool(d.get("dead", false)):
			continue
		if int(d.get("owner", -1)) != player or not driver_idle(ai, player, d):
			continue
		n += 1
	return n


# A person aboard is idle (state flag 8) when he holds no order and no task
# has claimed him.
static func driver_idle(ai, player: int, d: Dictionary) -> bool:
	return not bool(d.get("ordered", false)) and not ai._in_any_party(player, d)


# `0x4f6a90` / `0x4f6af0`: yards (buildings 13+14 / 15+16) and vehicles (1+2 /
# 3+4) of the FAMILY of kind k (1,2 boats; 3,4 airships); 999 for any other k.
static func family_yards(ai, player: int) -> Array:
	var y := [0, 0, 0, 0]
	if ai.buildings == null:
		return y
	for id in ai.buildings.items:
		var b: Dictionary = ai.buildings.items[id]
		if int(b.get("owner", -1)) != player:
			continue
		var sub := int(b.get("subtype", 0))
		if sub >= 13 and sub <= 16 and int(b.get("state", 0)) != ai.PopBuildings.STATE_UNDER_CONSTRUCTION \
				and (int(b.get("flags", 0)) & ai.PopBuildings.FLAG_DESTROYED) == 0:
			y[sub - 13] += 1
	return y


static func family_vehicles(ai, player: int) -> Array:
	var v := [0, 0, 0, 0]
	if ai.has_method("vehicle_census_word"):         # the census words +0xba7..+0xbad
		for s in range(1, 5):
			v[s - 1] = ai.vehicle_census_word(player, s)
		return v
	for V in vehicle_list(ai):
		if int(V.get("census_owner", V.get("owner", -1))) == player:
			var s := int(V["sub"])
			if s >= 1 and s <= 4:
				v[s - 1] += 1
	return v


# `0x4f3b20(p, V)` over the live world (oracle vehicle_home).
static func home(ai, player: int, V: Dictionary) -> bool:
	var c := vcell(V)
	var terr: Array = []
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var cc := Vector2i(World.wrapc(c.x + dx), World.wrapc(c.y + dy))
			terr.append((0x10 << player) if ai.in_territory(player, cc) else 0)
	var cf := 0
	if ai.world != null:
		if ai.world.no_entry_at(c.x, c.y):
			cf |= 0x4
		if ai.world.building_at.is_valid() and bool(ai.world.building_at.call(c.x, c.y)):
			cf |= 0x200
	var cls := int(ai.world.terrain_class_flags(c.x, c.y)) if ai.world != null else 0
	return AIV.vehicle_home(player, is_air(V), parked(ai, V), cls, cf, terr)


# `0x465650`: parked and available.
static func parked(ai, V: Dictionary) -> bool:
	return ai.vehicles != null and bool(ai.vehicles.available(V))


static func claim_vehicle(V: Dictionary, slot: int) -> void:
	V["ai_claim"] = slot + 1                      # `0x4f24c0`


static func clear_vehicle_claims(ai, slot: int) -> void:
	for V in vehicle_list(ai):                    # `0x4f24d0`
		if int(V.get("ai_claim", 0)) == slot + 1:
			V["ai_claim"] = 0


# `0x4f76a0`: wipe this tribe's "given up" bit from every vehicle (task 18's end).
static func clear_given_up(ai, player: int) -> void:
	for V in vehicle_list(ai):
		V["ai_given"] = int(V.get("ai_given", 0)) & ~(1 << (player + 10))


# `0x4f7660`: wipe the tribe+3 bit (task 19's end).
static func clear_t3(ai, player: int) -> void:
	for V in vehicle_list(ai):
		V["ai_t3"] = int(V.get("ai_t3", 0)) & ~(1 << (player + 3))


# `0x4f65e0`: un-park every own person in state 0xe (`unpark_clear`: each queue
# cleared first, GameAISim.unpark_clear, the A9 decode). It does not
# touch `+0xaf`; the party list is also emptied here because each caller goes
# on to its end state, whose unclaim (`0x4f2520`) would empty it a step later.
static func restore_all(ai, player: int, t: Dictionary) -> void:
	var party: Array = t.get("party", [])
	# `0x4f65e0` re-enters every parked person's own state; the entry's
	# prologue clears `+0x76 & 0x800` (0x4d282a), which task 16 set (0x4c9a71).
	for p in party:
		if p is Dictionary:
			(p as Dictionary).erase(Person.RESERVED_TRAIN)
	if ai.release_party.is_valid() and not party.is_empty():
		ai.release_party.call(player, party)
	party.clear()
	ai.unpark_clear(player)


static func release_party(ai, player: int, t: Dictionary) -> void:
	restore_all(ai, player, t)


# The pure shape of a sim person for the "lost" finder.
static func is_lost(p: Dictionary) -> bool:
	return CantGetThere.is_lost(p)


# `0x421da0(person, from, to)`, the line probe: DECODED 2026-10-21 (oracle
# b_line_probe, `AIV.line_probe`) - the string puller's cardinal DDA over HALF-CELL
# bytes (raw, no wrapping: the engine walks the long way across the seam),
# returning the first non-zero code of the passability oracle 0x422020: 1 = a
# building, 4 = water or shore. The sim's walkability stands in for the known-land
# bitmap (code 3), which has no counterpart here.
static func line_probe(ai, from: Vector2i, to: Vector2i) -> int:
	var code_fn := func(x: int, y: int, d: int) -> int:
		var tx: int = x + int([0, 1, 0, -1][d])
		var ty: int = y + int([1, 0, -1, 0][d])
		var c := Vector2i((tx >> 1) & 127, (ty >> 1) & 127)
		if ai.buildings != null and ai._building_cells().has(c):
			return 1
		if ai.world != null and not ai.world.is_walkable(c.x, c.y):
			return 4
		return 0
	var fw: int = ((from.x * 2) & 0xff) | (((from.y * 2) & 0xff) << 8)
	var tw: int = ((to.x * 2) & 0xff) | (((to.y * 2) & 0xff) << 8)
	var rr: Dictionary = AIV.line_probe(fw, tw, 0, false, code_fn)
	return int(rr["ret"])


# `0x4f2d40(cell, &out, 2)` over the live world: a CELL out, or (-1,-1).
static func open_water(ai, cell: Vector2i) -> Vector2i:
	var w: int = AIV.open_water_near(cell.x * 2, cell.y * 2, 2,
		func(cx: int, cy: int) -> bool:
			return ai.world != null and (int(ai.world.terrain_class_flags(cx & 127, cy & 127)) & 2) != 0)
	if w < 0:
		return Vector2i(-1, -1)
	return Vector2i((w & 0xff) >> 1, ((w >> 8) & 0xff) >> 1)


# The boat house dock (task 19 state 3, oracle boathouse_dock) for one of OUR
# boat houses, as a CELL.
static func dock_cell(ai, Y: Dictionary) -> Vector2i:
	var w: int = AIV.boathouse_dock(int(Y["gx"]) * 512, int(Y["gy"]) * 512,
		int(Y.get("angle", 0)),
		func(bx: int, by: int) -> bool:
			return ai.world != null and (int(ai.world.terrain_class_flags((bx >> 1) & 127, (by >> 1) & 127)) & 2) != 0)
	return Vector2i((w & 0xff) >> 1, ((w >> 8) & 0xff) >> 1)


static func trace(ai, msg: String) -> void:
	if ai.log_commands:
		print(msg)


static func person_dead(p) -> bool:
	return p == null or not (p is Dictionary) or bool((p as Dictionary).get("dead", false))


static func order_move(ai, player: int, p: Dictionary, cell: Vector2i, why: String) -> void:
	if ai.order_party_to.is_valid():
		ai.order_party_to.call(player, [p], cell.x, cell.y, why)


# FETCH_LOST_PEOPLE state 9's LANDING (0x4c9fd0..0x4ca03a; oracle
# ferry_landing): the last waypoint [x, y, flag] (half-cell bytes) whose flag
# is non-zero; that one if it ends the route, else the next; its word. None
# flagged: `cur` (task +0x10) is kept.
static func landing_pick(wps: Array, cur: int) -> int:
	var k := -1
	for i in range(wps.size()):
		if int(wps[i][2]) != 0:
			k = i
	if k < 0:
		return cur
	var w: Array = wps[k] if k == wps.size() - 1 else wps[k + 1]
	return (int(w[0]) & 0xff) | ((int(w[1]) & 0xff) << 8)


# A ring's command 3 record to a cell: the point `(byte << 8) + 0x80` per axis
# (0x435780 on a cell word).
static func move_cmd(cell: Vector2i) -> Dictionary:
	var pt := PersonCommands.command_point(cell)
	return PersonCommands.new_command(PersonCommands.CMD_MOVE, {"x": pt.x, "y": pt.y})


static func order_board(ai, player: int, p: Dictionary, V: Dictionary) -> void:
	if ai.order_board.is_valid():
		ai.order_board.call(player, p, int(V["id"]))


static func order_disembark(ai, player: int, p: Dictionary, cell: Vector2i) -> void:
	if ai.order_disembark.is_valid():
		ai.order_disembark.call(player, p, cell)


# =============================================================================
# MODULE 3, BUILD_VEHICLE, and TASK 16
# =============================================================================

# The inputs of AIV.build_vehicle from the live sim. Called by the brain.
static func module_build(ai, player: int, slot: int) -> bool:
	if ai.buildings == null or ai.people == null:
		return false
	var live16: int = ai.tasks_of_type(player, STATE_BUILD_VEHICLE)
	var rows: Array = []
	for id in ai.buildings.items:
		var b: Dictionary = ai.buildings.items[id]
		if int(b.get("owner", -1)) != player:
			continue
		var is_subject := false
		for t in ai.tasks.get(player, []):
			if t != null and int(t.get("type", -1)) == AIV.TASK_BUILD_VEHICLE \
					and int(t.get("building", -1)) == int(id):
				is_subject = true
		# 0x43d690's inputs: `+0xa2` the door queue's head (non-zero while
		# anyone queues), `+0xad` the walk-in count. Both were passed as 0, so a
		# yard whose crew was still walking in (occupants 0, entries > 0)
		# looked empty and a second task gathered a second crew for it.
		var queued := 0
		if ai.buildings.has_method("queue_of") and not (ai.buildings.queue_of(b) as Array).is_empty():
			queued = 1
		rows.append([int(b.get("subtype", 0)), int(b.get("state", 0)),
			int(b.get("occupants", 0)), queued, 1 if is_subject else 0, int(id),
			int(b.get("entries", 0))])
	var avail: Array = []
	for sub in [13, 14, 15, 16]:
		avail.append(1 if ai._building_available(player, sub) else 0)
	var bt = ai.building_types()
	var r: Dictionary = AIV.build_vehicle(
		1 if ai.get_state(player, STATE_BUILD_VEHICLE) else 0, live16,
		ai._busy_slots(player), avail,
		ai.attrib_of(player, ATTR_PEOPLE_PER_BOAT),
		ai.attrib_of(player, ATTR_PEOPLE_PER_BALLOON),
		ai._population(player), family_yards(ai, player), family_vehicles(ai, player),
		ai._free_people_count(player), rows,
		func(sub: int) -> int: return bt.capacity(sub), ai.rng_seed)
	ai.rng_seed = int(r["seed_after"])
	# Every call (the brain reaches module 3 at most once per 64 turns per
	# player). The old `_trace_turn % 16 == 0` gate never fired: the brain runs
	# on turns with (player + turn + 1) % 64 == 0, i.e. turn % 16 == 15 - player.
	if ai.log_commands:
		# --ai-log: name the term of build_vehicle that refuses (E31 witness).
		var why := "ok"
		var busy_n: int = ai._busy_slots(player)
		if int(r["ret"]) == 0:
			if not ai.get_state(player, STATE_BUILD_VEHICLE): why = "gate_bit"
			elif live16 != 0: why = "type16_live"
			elif 10 - busy_n <= 4: why = "busy"
			else:
				# Which later term refused (a print only; the pick is random
				# when both families qualify, so name the first that applies
				# to every qualifying family).
				var fy: Array = family_yards(ai, player)
				var fv: Array = family_vehicles(ai, player)
				var pop_n: int = ai._population(player)
				var any_fam := false
				var any_cap := false
				for fam in range(2):
					var attr_f: int = ai.attrib_of(player, ATTR_PEOPLE_PER_BOAT if fam == 0 else ATTR_PEOPLE_PER_BALLOON)
					var yards_f: int = int(fy[2 * fam]) + int(fy[2 * fam + 1])
					var veh_f: int = int(fv[2 * fam]) + int(fv[2 * fam + 1])
					if attr_f != 0 and yards_f != 0:
						any_fam = true
						if pop_n / attr_f >= veh_f:
							any_cap = true
				if not any_fam: why = "no-yard-or-attr"
				elif not any_cap: why = "pop-cap"
				elif ai._free_people_count(player) < 4: why = "jobless"
				else: why = "yard-busy"
		var slot_s := ""
		for t in ai.tasks.get(player, []):
			if t != null:
				slot_s += "%d:%d," % [int(t.get("type", -1)), int(t.get("state", -1))]
		print("AI_BUILD_VEHICLE p=%d turn=%d ret=%d why=%s gate=%d live16=%d busy=%d slots=%s avail=%s attr=%d/%d pop=%d yards=%s veh=%s jobless=%d" % [
			player, ai._trace_turn, int(r["ret"]), why, 1 if ai.get_state(player, STATE_BUILD_VEHICLE) else 0, live16, busy_n,
			slot_s, avail, ai.attrib_of(player, ATTR_PEOPLE_PER_BOAT), ai.attrib_of(player, ATTR_PEOPLE_PER_BALLOON),
			ai._population(player), family_yards(ai, player), family_vehicles(ai, player), ai._free_people_count(player)])
		var whys := {}
		for q in ai.people.list:
			if int(q.get("owner", -1)) != player:
				continue
			var w: String = ai.jobless_why(q)
			if w == "FREE" and ai._in_any_party(player, q):
				w = "party"
			if (int(q.get("flags", 0)) & ai.PopBuildings.FLAG_IN_BUILDING) != 0:
				w = "in-bldg/" + w
			whys[w] = int(whys.get(w, 0)) + 1
		print("AI_BUILD_VEHICLE_PEOPLE p=%d turn=%d %s" % [player, ai._trace_turn, str(whys)])
	if int(r["ret"]) == 0:
		return false
	ai.allocate_task_at(player, slot, AIV.TASK_BUILD_VEHICLE,
		{"building": int(r["subject"]), "party": [], "gathered": 0})
	return true


# --ai-log witness for task 16's empty gather: the player's braves by why the
# sweep would pass them by (a print only).
static func _brave_census(ai, player: int) -> String:
	var c := {"all": 0, "reserved": 0, "plan": 0, "claimed": 0, "veh": 0, "inside": 0}
	for p in ai.people.list:
		if int(p.get("owner", -1)) != player or int(p.get("subtype", 0)) != Person.M_PERSON_BRAVE \
				or bool(p.get("dead", false)):
			continue
		c["all"] += 1
		if bool(p.get(Person.RESERVED_TRAIN, false)):
			c["reserved"] += 1
		if ai._on_live_plan(p):
			c["plan"] += 1
		if int(p.get("ai_claim", 0)) != 0:
			c["claimed"] += 1
		if p.has("veh"):
			c["veh"] += 1
		if (int(p.get("flags", 0)) & ai.PopBuildings.FLAG_IN_BUILDING) != 0:
			c["inside"] += 1
	return str(c)


# Task 16, `0x4c9920`.
static func tick_build(ai, player: int, slot: int, t: Dictionary) -> void:
	var Y = ai.buildings.get_building(int(t["building"])) if ai.buildings != null else null
	if Y == null:
		trace(ai, "AI_TASK16 p=%d slot=%d hut gone" % [player, slot])
		release_party(ai, player, t)
		ai.attention_release(player, slot)
		ai.free_task(player, slot)
		return
	match int(t.get("state", 0)):
		0:
			trace(ai, "AI_TASK16 p=%d slot=%d start turn=%d hut=%d" % [player, slot, ai._trace_turn, int(t["building"])])
			t["gathered"] = 0
			t["state"] = 2
			tick_build(ai, player, slot, t)
		2:
			if ai.attention_take(player, slot, t):
				t["state"] = 3
			elif ai.log_commands and int(t.get("wait2", 0)) % 64 == 0:
				trace(ai, "AI_TASK16 p=%d slot=%d state2 attention held by slot %s" % [player, slot, str(ai.attention.get(player, -1))])
			t["wait2"] = int(t.get("wait2", 0)) + 1
		3:
			var cap: int = ai.building_types().capacity(int(Y.get("subtype", 13)))
			var need: int = mini(cap - int(Y.get("occupants", 0)) - int(t["gathered"]),
				BUILD_GATHER_CAP)
			var got: Array = []
			if need > 0:
				# `0x4f8490(p, 2, 2, Y.idx, 1, cell(Y), 0, need, buf)`: flags 0, the
				# engine's candidate test (held to oracle ai_gather), which refuses
				# a man aboard a vehicle. The unwired path took moored boat drivers
				# for yard crew, so every new boat emptied an old one.
				got = ai._collect_people(player, Person.M_PERSON_BRAVE, need, t["party"],
					Vector2i(int(Y["gx"]), int(Y["gy"])), false, 0)
			if got.is_empty():
				trace(ai, "AI_TASK16 p=%d slot=%d state3 turn=%d need=%d cap=%d occ=%d gathered=%d -> %s braves=%s" % [player, slot,
					ai._trace_turn, need, cap, int(Y.get("occupants", 0)), int(t["gathered"]),
					"state4" if int(t["gathered"]) > 0 else "END (nobody to gather)",
					_brave_census(ai, player) if ai.log_commands else ""])
				if int(t["gathered"]) > 0:
					t["state"] = 4
				else:
					ai.attention_release(player, slot)
					restore_all(ai, player, t)
					t["state"] = 7
			else:
				for g in got:
					g[Person.RESERVED_TRAIN] = true       # 0x4c9a71
				t["gathered"] = int(t["gathered"]) + got.size()
				if cap - int(Y.get("occupants", 0)) - int(t["gathered"]) <= 0:
					t["state"] = 4
		4:
			t["state"] = 5
		5:
			trace(ai, "AI_TASK16 p=%d slot=%d state5 turn=%d hut state=%d owner=%d party=%d -> %s" % [player, slot,
				ai._trace_turn, int(Y.get("state", 0)), int(Y.get("owner", -1)), (t["party"] as Array).size(),
				"enter" if int(Y.get("owner", -1)) == player and int(Y.get("state", 0)) != 1 else "RESTORE"])
			if int(Y.get("owner", -1)) == player and int(Y.get("state", 0)) != 1:
				for p in t["party"]:
					if not person_dead(p) and ai.order_person_into.is_valid():
						ai.order_person_into.call(player, p, int(t["building"]))
				ai.attention_release(player, slot)
				(t["party"] as Array).clear()          # `0x418ce0(p, 0xe)`: released
				t["state"] = 7
			else:
				ai.attention_release(player, slot)
				restore_all(ai, player, t)
				t["state"] = 7
		6:
			t["state"] = 7
		_:
			ai.attention_release(player, slot)
			release_party(ai, player, t)
			ai.free_task(player, slot)


# =============================================================================
# MODULE 5, FETCH_LOST_PEOPLE, and TASK 17 (the ferry)
# =============================================================================

static func lost_people_rows(ai, player: int) -> Array:
	var people: Array = []
	var refs: Array = []
	if ai.people == null:
		return [people, refs]
	for p in ai.people.list:
		if int(p.get("owner", -1)) != player or bool(p.get("dead", false)):
			continue
		people.append([int(p.get("state", 0)), int(p.get("state_sub", 0)),
			int(p.get("cgt_a8", 0)), int(p.get("thing", p.get("id", 0)))])
		refs.append(p)
	return [people, refs]


static func slot_rows(ai, player: int) -> Array:
	var rows: Array = []
	for t in ai.tasks.get(player, []):
		if t == null:
			rows.append([0, 0, 0])
		else:
			rows.append([1, int(t.get("type", -1)),
				int(t.get("lost_id", 0)) if int(t.get("type", -1)) == AIV.TASK_FETCH_LOST_PEOPLE else 0])
	return rows


# `0x4f7960`: the lost person nobody is fetching, or {}.
static func lost_find(ai, player: int) -> Dictionary:
	var pr: Array = lost_people_rows(ai, player)
	var k: int = AIV.lost_find(pr[0], slot_rows(ai, player))
	return {} if k < 0 else (pr[1] as Array)[k]


static func person_key(p: Dictionary) -> int:
	return int(p.get("thing", p.get("id", 0)))


# Module 5, `0x4e5ee0`.
static func module_lost_people(ai, player: int, slot: int) -> bool:
	if not ai.can_allocate(player, STATE_FETCH_LOST_PEOPLE):
		return false
	var p: Dictionary = lost_find(ai, player)
	if p.is_empty():
		return false
	alloc_lost_people(ai, player, slot, p)
	return true


static func alloc_lost_people(ai, player: int, slot: int, p: Dictionary) -> void:
	trace(ai, "AI_FERRY p=%d lost=%d at (%d,%d) job start" % [player, person_key(p), int(p.get("gx", 0)), int(p.get("gy", 0))])
	ai.allocate_task_at(player, slot, AIV.TASK_FETCH_LOST_PEOPLE,
		{"lost": p, "lost_id": person_key(p), "party": [], "ferry": 0, "driver": null,
		"cls": 0, "wanted": [3, 4]})


# The ferry candidates as AIV.ferry_find wants them.
static func ferry_things(ai, player: int) -> Array:
	var out: Array = []
	for V in vehicle_list(ai):
		var d = driver_of(V)
		var drow: Array = ["none"]
		if d != null:
			if bool(d.get("dead", false)):
				drow = ["freed", 0]
			elif int(d.get("owner", -1)) != player:
				drow = ["enemy", 17]
			elif ai._in_any_party(player, d):
				drow = ["drafted", 17]
			else:
				drow = ["busy", 10] if bool(d.get("ordered", false)) else ["ok", 17]
		out.append({"type": 4, "sub": int(V["sub"]), "pas": int(V["count"]),
			"claim": int(V.get("ai_claim", 0)), "a3": int(V.get("ai_cool", 0)),
			"x": int(V["x"]), "y": int(V["y"]), "driver": drow, "id": int(V["id"])})
	return out


static func find_ferry(ai, player: int, sub_a: int, sub_b: int) -> Dictionary:
	return AIV.ferry_find(player, sub_a, sub_b, ferry_things(ai, player))


static func vehicle_by_id(ai, id: int):
	return ai.vehicles.get_vehicle(id) if ai.vehicles != null else null


static func owns_family(ai, player: int, air: bool) -> bool:
	var fv := family_vehicles(ai, player)
	return (int(fv[2]) + int(fv[3]) > 0) if air else (int(fv[0]) + int(fv[1]) > 0)


# Task 17, `0x4c9bf0`.
static func tick_fetch_lost(ai, player: int, slot: int, t: Dictionary) -> void:
	var p = t.get("lost", null)
	if person_dead(p):
		# Top of every step: the lost person gone -> release and free WITHOUT
		# clearing the ferry claim (state 0xb's `0x4f24d0` is skipped).
		ai.attention_release(player, slot)
		release_party(ai, player, t)
		ai.free_task(player, slot)
		return
	var base: Vector2i = ai._base_cell(player)
	match int(t.get("state", 0)):
		0:
			t["state"] = 2
			tick_fetch_lost(ai, player, slot, t)
		2:
			var from := Vector2i(int(p["gx"]), int(p["gy"]))
			var to := Vector2i(int(p.get("cgt_goal", Vector2i(p.get("ox", from.x), p.get("oy", from.y))).x),
				int(p.get("cgt_goal", Vector2i(p.get("ox", from.x), p.get("oy", from.y))).y))
			t["from"] = from
			t["to"] = to
			var c := line_probe(ai, from, to)
			t["cls"] = 0 if c == 0 else (1 if c == 4 else 2)
			trace(ai, "AI_FERRY p=%d lost=%d (%d,%d)->(%d,%d) probe=%d class=%d air=%s boat=%s" % [player,
				person_key(p), from.x, from.y, to.x, to.y, c, int(t["cls"]),
				str(owns_family(ai, player, true)), str(owns_family(ai, player, false))])
			if int(t["cls"]) == 0:
				p["cgt_bit"] = false                        # clear +0x10 & 0x10000000
				t["state"] = T_LOST_END
			elif owns_family(ai, player, true):
				t["state"] = 3
			elif owns_family(ai, player, false):
				t["state"] = 4
			else:
				p["cgt_bit"] = false
				t["state"] = T_LOST_END
		3:
			t["wanted"] = [3, 4]
			t["state"] = 5
		4:
			t["wanted"] = [1, 2]
			t["state"] = 5
		5:
			var w: Array = t["wanted"]
			var r: Dictionary = find_ferry(ai, player, int(w[0]), int(w[1]))
			if int(r["ret"]) == 2:
				trace(ai, "AI_FERRY p=%d lost=%d no ferry (wanted %s, class %d)" % [player, person_key(p), str(w), int(t["cls"])])
				if int(w[0]) == 3 and int(t["cls"]) == 1 and owns_family(ai, player, false):
					t["state"] = 4
				else:
					p["cgt_bit"] = false
					t["state"] = T_LOST_END
			else:
				var V = vehicle_by_id(ai, int(r["vehicle"]))
				if V == null:
					p["cgt_bit"] = false
					t["state"] = T_LOST_END
				else:
					claim_vehicle(V, slot)
					trace(ai, "AI_FERRY p=%d lost=%d claims ferry #%d" % [player, person_key(p), int(V["id"])])
					t["ferry"] = int(V["id"])
					t["ferry_cell"] = vcell(V)
					t["state"] = 6
		6:
			if ai.attention_take(player, slot, t):
				t["state"] = 7
		7:
			var V7 = vehicle_by_id(ai, int(t["ferry"]))
			var d = null
			if V7 != null:
				d = driver_of(V7)
			else:
				# The ferry is gone: any free person nearest the base
				# (`0x4f7dc0(p, -1,-1,-1, 1, site cell, 0)`).
				var q: Dictionary = ai.person_find(player, -1, -1, -1, 1, base, 0)
				d = q if not q.is_empty() else null
			if d == null or person_dead(d):
				p["cgt_bit"] = false
				ai.attention_release(player, slot)
				t["state"] = T_LOST_END
			else:
				t["driver"] = d
				if not (d in t["party"]):
					(t["party"] as Array).append(d)
				t["state"] = 8
		8:
			t["state"] = 9
		9:
			var d9 = t["driver"]
			var V9 = vehicle_by_id(ai, int(t["ferry"]))
			if person_dead(d9):
				p["cgt_bit"] = false
				t["state"] = T_LOST_END
				return
			# ONE RING for the driver (0x4c9f47 / 0x4ca05c / 0x4ca0b2 pushes, then
			# 0x4359b0 dispatches it): board the ferry unless riding it, open water
			# near the landing (a boat, when there is some), then the landing.
			# Three separate orders would each REPLACE the last, and the driver
			# walked overland to the landing without ever boarding (QUEUE 2s2).
			var ring: Array = []
			if V9 != null and int(d9.get("veh", 0)) != int(V9["id"]):
				ring.append(PersonCommands.new_command(PersonCommands.CMD_BOARD,
					{"target": int(V9["id"])}))
			var here := Vector2i(int(p["gx"]), int(p["gy"]))
			if V9 != null and not is_air(V9):
				# 0x4c9f4f..0x4ca064 (ai-computer-player.md task 17 state 9): the
				# driver's route from the FERRY's cell to the lost person's
				# (`0x4ea920`, the route record `0x955c29`). No route, or one with
				# no vehicle waypoint (`+2 & 1` clear) -> abandon (`0x4f65e0`),
				# release, end. Else the landing: the last vehicle waypoint if it
				# ends the route, else the one after; open water near it, then it.
				var ok := false
				if ai.vehicle_route_from.is_valid():
					var fc := Vector2i(Veh.cell_of(int(V9["x"])), Veh.cell_of(int(V9["y"])))
					var rr: Dictionary = ai.vehicle_route_from.call(d9, fc, here)
					var cells: Array = rr.get("cells", [])
					var flags: Array = rr.get("flags", [])
					if not bool(rr.get("failed", true)):
						# The record's `+2 & 1` (the route uses a vehicle): some
						# waypoint carries the vehicle flag.
						var wps: Array = []
						for i in range(mini(cells.size(), flags.size())):
							var cw: Vector2i = cells[i]
							wps.append([(cw.x * 2 + 1) & 0xff, (cw.y * 2 + 1) & 0xff, int(flags[i])])
							if int(flags[i]) != 0:
								ok = true
						if ok:
							var lw := landing_pick(wps, ((here.x * 2) & 0xfe) | (((here.y * 2) & 0xfe) << 8))
							here = Vector2i((lw & 0xff) >> 1, ((lw >> 8) & 0xff) >> 1)
				else:
					ok = true                # a rig with no planner wired: the person's own cell
				if not ok:
					restore_all(ai, player, t)
					ai.attention_release(player, slot)
					t["state"] = T_LOST_END
					return
				var sea: Vector2i = open_water(ai, here)
				if sea.x >= 0:
					ring.append(move_cmd(sea))
			ring.append(move_cmd(here))
			trace(ai, "AI_FERRY p=%d lost=%d ring %s" % [player, person_key(p), str(ring.map(
				func(c): return [int(c["type"]), int(c.get("target", 0)), int(c.get("x", 0)) >> 9, int(c.get("y", 0)) >> 9]))])
			ai.attention_release(player, slot)
			if ai.order_ring.is_valid():
				ai.order_ring.call(player, [d9], Vector2i(-1, -1), ring)
			else:
				for c in ring:                # a rig with no ring: the legs as orders
					if int(c["type"]) == PersonCommands.CMD_BOARD:
						if V9 != null:
							order_board(ai, player, d9, V9)
					else:
						order_move(ai, player, d9, Vector2i(int(c["x"]) >> 9, int(c["y"]) >> 9), "ferry")
			t["state"] = 10
		10:
			var d10 = t["driver"]
			var V10 = vehicle_by_id(ai, int(t["ferry"]))
			if person_dead(d10) or V10 == null:
				t["state"] = T_LOST_END
				return
			V10["ai_cool"] = 0xff                           # `ferry[+0xa3] = 0xff`, every step
			t["wait_n"] = int(t.get("wait_n", 0)) + 1
			if ai.log_commands and (int(t["wait_n"]) & 15) == 1:
				var fc10 := vcell(V10)
				trace(ai, "AI_FERRY_WAIT p=%d lost=%d driver ordered=%s cmds=%s board=%s veh=%d at (%d,%d) ferry (%d,%d) cls=%d speed=%d parked=%s lost_state=%x" % [
					player, person_key(p), str(d10.get("ordered", false)),
					str((d10.get("cmds", []) as Array).map(func(c): return int(c["type"]))),
					str(d10.get("board", "-")), int(d10.get("veh", 0)), int(d10["gx"]), int(d10["gy"]),
					fc10.x, fc10.y, int(ai.world.terrain_class(fc10.x, fc10.y)) if ai.world != null else -1,
					int(V10.get("speed", 0)), str(parked(ai, V10)), int(p.get("state", 0))])
			# The driver's state has flag 8 (idle): his whole ring is done - a
			# queued leg still to run keeps him in state 10, the executor.
			if not bool(d10.get("ordered", false)) and not PersonCommands.has_command(d10) \
					and not d10.has("board") and parked(ai, V10):
				trace(ai, "AI_FERRY p=%d lost=%d delivered, reset" % [player, person_key(p)])
				V10["ai_claim"] = 0                           # unclaim BEFORE the reset
				reset_lost_person(ai, p)
				t["state"] = T_LOST_END
		_:
			clear_vehicle_claims(ai, slot)
			ai.attention_release(player, slot)
			release_party(ai, player, t)
			ai.free_task(player, slot)


# `0x4e9b40`: knock the person out of state 0x21 into his default state, where
# his kept order re-plans with vehicle transitions (every computer player has
# Auto Use Vehicles, cant_get_there.md 7).
static func reset_lost_person(ai, p: Dictionary) -> void:
	if int(p.get("state", 0)) == CantGetThere.STATE:
		if ai.people != null:
			ai.people.set_state(p, Person.idle_state(int(p.get("subtype", 2))))
		else:
			p["state"] = Person.idle_state(int(p.get("subtype", 2)))
		p["state_sub"] = 0


# The 16-turn inline pass for lost people (`0x4617de..0x4619a6`), phase
# `(2*tribe + turn - 5) & 0xf == 0`. Returns true if it allocated.
static func inline_lost_people(ai, player: int) -> bool:
	if ai.people == null:
		return false
	var slot: int = ai._free_task_slot(player)
	for p in ai.people.list:
		if int(p.get("owner", -1)) != player or bool(p.get("dead", false)):
			continue
		if not is_lost(p):
			continue
		# A lost GUARD or preacher is not fetched: he is made to give up and stand.
		var cmd := int(p.get("cmd_type", -1))
		if cmd == 0xb or cmd == 0x19 or cmd == 0x11 or cmd == 0x1f or cmd == 0x20:
			p["ordered"] = false
			p.erase("ai_goal")
			reset_lost_person(ai, p)
			continue
		if slot >= 0 and not fetched_already(ai, player, p) \
				and ai.can_allocate(player, STATE_FETCH_LOST_PEOPLE):
			alloc_lost_people(ai, player, slot, p)
			slot = -1
	return slot < 0


static func fetched_already(ai, player: int, p: Dictionary) -> bool:
	for t in ai.tasks.get(player, []):
		if t != null and int(t.get("type", -1)) == AIV.TASK_FETCH_LOST_PEOPLE \
				and int(t.get("lost_id", 0)) == person_key(p):
			return true
	return false


# =============================================================================
# MODULE 6, FETCH_LOST_VEHICLE (0x4e5f30), and TASK 18 (0x4ca320)
# =============================================================================

# `0x4f9180`: the first vehicle worth recovering, or {}.
static func find_lost_vehicle(ai, player: int) -> Dictionary:
	var air := driven_count(ai, player, 3, 4)
	var boat := driven_count(ai, player, 1, 2)
	for V in vehicle_list(ai):
		var s := int(V["sub"])
		var wanted: bool = (air < ai.attrib_of(player, ATTR_PREF_BALLOON_DRIVERS) and (s == 3 or s == 4)) \
			or (boat < ai.attrib_of(player, ATTR_PREF_BOAT_DRIVERS) and (s == 1 or s == 2)) \
			or (int(V["flags92"]) & Veh.F_STOWED) == 0
		if not wanted:
			continue
		if int(V.get("ai_claim", 0)) != 0 or int(V["count"]) != 0:
			continue
		# 0x4f923c: `V[+0xa1] == tribe or !allied(tribe, V[+0xa1])` — the own
		# tribe's or an ENEMY's; an ally's and an unowned one (0xff is
		# everyone's ally, 0x4f6800) are not fetched (decodes/alliances.md).
		var owner := int(V.get("census_owner", V.get("owner", -1)))
		if owner != player and Alliances.allied(player, owner):
			continue
		if (int(V.get("ai_given", 0)) & (1 << (player + 10))) != 0:
			continue
		if not parked(ai, V) or home(ai, player, V):
			continue
		var subject := false
		for t in ai.tasks.get(player, []):
			if t != null and int(t.get("type", -1)) == AIV.TASK_FETCH_LOST_VEHICLE \
					and int(t.get("subject", 0)) == int(V["id"]):
				subject = true
		if subject:
			continue
		return V
	return {}


static func module_lost_vehicle(ai, player: int, slot: int) -> bool:
	if not ai.can_allocate(player, STATE_FETCH_LOST_VEHICLE):
		return false
	if find_lost_vehicle(ai, player).is_empty():
		return false
	ai.allocate_task_at(player, slot, AIV.TASK_FETCH_LOST_VEHICLE,
		{"subject": 0, "party": [], "ferry": 0, "person": null, "clock": 0})
	return true


static func give_up(V, player: int) -> void:
	if V != null:
		V["ai_given"] = int(V.get("ai_given", 0)) | (1 << (player + 10))


static func end_lost_vehicle(ai, player: int, slot: int, t: Dictionary) -> void:
	clear_vehicle_claims(ai, slot)
	clear_given_up(ai, player)
	ai.attention_release(player, slot)
	release_party(ai, player, t)
	ai.free_task(player, slot)


static func tick_lost_vehicle(ai, player: int, slot: int, t: Dictionary) -> void:
	var base: Vector2i = ai._base_cell(player)
	var Vs = vehicle_by_id(ai, int(t.get("subject", 0))) if int(t.get("subject", 0)) != 0 else null
	if int(t.get("subject", 0)) != 0 and (Vs == null or bool(Vs.get("dead", false))):
		end_lost_vehicle(ai, player, slot, t)
		return
	match int(t.get("state", 0)):
		0:
			t["state"] = 3
			tick_lost_vehicle(ai, player, slot, t)
		3:
			t["person"] = null
			t["ferry"] = 0
			var V: Dictionary = find_lost_vehicle(ai, player)
			if V.is_empty():
				t["state"] = 10
				return
			V["flags92"] = int(V["flags92"]) & ~Veh.F_STOWED
			t["subject"] = int(V["id"])
			t["state"] = 4
		4:
			var Vq = vehicle_by_id(ai, int(t["subject"]))
			var r: Dictionary = find_ferry(ai, player, 0xff, 0)
			if int(r["ret"]) == 2 or Vq == null:
				t["ferry"] = 0
				t["state"] = 10
			else:
				var F = vehicle_by_id(ai, int(r["vehicle"]))
				if F == null:
					t["state"] = 10
					return
				var fd = driver_of(F)
				if fd != null and not (fd in t["party"]):
					(t["party"] as Array).append(fd)           # `0x4f2440`: claim the driver
				claim_vehicle(F, slot)
				t["ferry"] = int(F["id"])
				t["state"] = 5
		5:
			if ai.attention_take(player, slot, t):
				t["state"] = 6
		6:
			var P: Dictionary = ai.person_find(player, -1, -1, -1, 1, base, 0)
			if P.is_empty():
				t["state"] = 10
				return
			t["person"] = P
			if not (P in t["party"]):
				(t["party"] as Array).append(P)
			t["state"] = 2
		2:
			var P2 = t.get("person", null)
			if person_dead(P2):
				release_party(ai, player, t)
				t["state"] = 3
				return
			var Vl = vehicle_by_id(ai, int(t["subject"]))
			var vc := vcell(Vl)
			var land: Vector2i = vc
			if ai.world != null and not ai.world.is_walkable(vc.x, vc.y):
				land = Vector2i(-1, -1)
				for i in range(8, 24):                   # spiral ring 2
					var o: Vector2i = ai.spiral_off(i)
					var c := Vector2i(World.wrapc(vc.x + o.x), World.wrapc(vc.y + o.y))
					if ai.world.is_walkable(c.x, c.y):
						land = c
						break
			t["land"] = land
			var here := Vector2i(int(P2["gx"]), int(P2["gy"]))
			var clear: bool = land.x >= 0 and line_probe(ai, here, land) == 0
			if clear:
				t["ferry"] = 0
				t["state"] = 7
			elif int(t["ferry"]) != 0:
				t["state"] = 7
			else:
				release_party(ai, player, t)
				give_up(Vl, player)
				t["state"] = 3
		7:
			t["state"] = 8
		8:
			var P8: Dictionary = t["person"]
			var Vv = vehicle_by_id(ai, int(t["subject"]))
			if int(t["ferry"]) != 0:
				var F8 = vehicle_by_id(ai, int(t["ferry"]))
				if F8 != null:
					order_board(ai, player, P8, F8)
				var w: Vector2i = open_water(ai, vcell(Vv))
				if w.x >= 0:
					order_move(ai, player, P8, w, "lostveh-sea")
			order_board(ai, player, P8, Vv)
			ai.attention_release(player, slot)
			t["clock"] = 0
			t["state"] = 9
		9:
			var P9 = t.get("person", null)
			var V9 = vehicle_by_id(ai, int(t["subject"]))
			if person_dead(P9):
				clear_vehicle_claims(ai, slot)
				give_up(V9, player)
				t["state"] = 3
				return
			t["clock"] = int(t["clock"]) + ai._busy_slots(player)      # `0x462750`
			var drives: bool = V9 != null and driver_of(V9) == P9
			if int(t["clock"]) > WATCHDOG:
				if not drives:
					restore_all(ai, player, t)
				give_up(V9, player)
				t["state"] = 3
				return
			if not bool(P9.get("ordered", false)):
				clear_vehicle_claims(ai, slot)
				give_up(V9, player)
				t["state"] = 3
		_:
			end_lost_vehicle(ai, player, slot, t)


# =============================================================================
# MODULE 7, FETCH_FAR_VEHICLE (0x4e5f80), the fast path, and TASK 19 (0x4caac0)
# =============================================================================

# `0x4f92b0`: an own idle driver aboard an occupied, unclaimed, unstowed,
# cool-down-0, not-home vehicle. Returns {vehicle, person} or {}.
static func find_far_vehicle(ai, player: int) -> Dictionary:
	if ai.people == null:
		return {}
	for P in ai.people.list:
		if int(P.get("owner", -1)) != player or bool(P.get("dead", false)):
			continue
		var vid := int(P.get("veh", 0))
		if vid == 0:
			continue
		var V = vehicle_by_id(ai, vid)
		if V == null or driver_of(V) != P or not driver_idle(ai, player, P):
			continue
		if int(V["count"]) <= 0 or int(V.get("ai_cool", 0)) != 0 or int(V.get("ai_claim", 0)) != 0:
			continue
		if (int(V["flags92"]) & Veh.F_STOWED) != 0 or home(ai, player, V):
			continue
		return {"vehicle": V, "person": P}
	return {}


static func module_far_vehicle(ai, player: int, slot: int) -> bool:
	if not ai.can_allocate(player, STATE_FETCH_FAR_VEHICLE):
		return false
	if find_far_vehicle(ai, player).is_empty():
		return false
	ai.allocate_task_at(player, slot, AIV.TASK_FETCH_FAR_VEHICLE,
		{"party": [], "veh": 0, "driver": null, "to_water": false, "disembark": false,
		"stow_after": false, "target": Vector2i(-1, -1), "water": Vector2i(-1, -1)})
	return true


# The fast path, `0x4619ac`: every 16 turns at `(2*tribe + turn + 3) & 0xf == 0`
# and gate(19): the first free slot; allocate type 19 directly in state 3 with
# the vehicle already chosen.
static func inline_far_vehicle(ai, player: int) -> bool:
	if not ai.can_allocate(player, STATE_FETCH_FAR_VEHICLE):
		return false
	var slot: int = ai._free_task_slot(player)
	if slot < 0:
		return false
	var f: Dictionary = find_far_vehicle(ai, player)
	if f.is_empty():
		return false
	ai.allocate_task_at(player, slot, AIV.TASK_FETCH_FAR_VEHICLE,
		{"state": 3, "party": [], "veh": int((f["vehicle"] as Dictionary)["id"]),
		"driver": null, "to_water": false, "disembark": false, "stow_after": false,
		"target": Vector2i(-1, -1), "water": Vector2i(-1, -1)})
	return true


static func stow(V: Dictionary, player: int) -> void:
	V["flags92"] = int(V["flags92"]) | Veh.F_STOWED
	V["ai_t3"] = int(V.get("ai_t3", 0)) | (1 << (player + 3))


static func sq_dist(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := absi(ax - bx)
	if dx > 0x8000:
		dx = 0x10000 - dx
	var dy := absi(ay - by)
	if dy > 0x8000:
		dy = 0x10000 - dy
	return dx * dx + dy * dy


static func end_far_vehicle(ai, player: int, slot: int, t: Dictionary) -> void:
	clear_t3(ai, player)
	ai.attention_release(player, slot)
	release_party(ai, player, t)
	ai.free_task(player, slot)


static func tick_far_vehicle(ai, player: int, slot: int, t: Dictionary) -> void:
	var base: Vector2i = ai._base_cell(player)
	match int(t.get("state", 0)):
		0:
			t["state"] = 2
			tick_far_vehicle(ai, player, slot, t)
		2:
			t["veh"] = 0
			t["driver"] = null
			var f: Dictionary = find_far_vehicle(ai, player)
			if f.is_empty():
				t["state"] = 0xc
			else:
				t["veh"] = int((f["vehicle"] as Dictionary)["id"])
				t["state"] = 3
		3:
			t["to_water"] = false
			t["stow_after"] = false
			var V = vehicle_by_id(ai, int(t["veh"]))
			if V == null or bool(V.get("dead", false)):
				t["state"] = 2
				return
			if is_air(V):
				t["disembark"] = driven_count(ai, player, 3, 4) > ai.attrib_of(player, ATTR_PREF_BALLOON_DRIVERS)
				# `+0x12` = base, then the first valid cell of the docking ring
				# `0x4cec10(out9, base, 3)` (ai-computer-player.md task 19 state 3).
				var tgt3: Vector2i = base
				var ring3: Array = docking_ring(ai, base, 3)
				if int(ring3[0]) != 0:
					for c in ring3[1]:
						if (c as Vector2i).x >= 0:
							tgt3 = c
							break
				t["target"] = tgt3
				var vx := int(V["x"])
				var vy := int(V["y"])
				if sq_dist(base.x * 512 + 256, base.y * 512 + 256, vx, vy) <= FAR_SQ and home(ai, player, V):
					stow(V, player)
					t["state"] = 8 if int(V["count"]) > 0 else 2
				else:
					t["state"] = 4
			else:
				t["disembark"] = false
				var d = driver_of(V)
				if d == null or person_dead(d):
					t["state"] = 2
					return
				# NOT parked with a route home (`0x4f3a70(D, base)`): the LAST
				# vehicle waypoint if it ends the route, else the landing waypoint
				# after it; queued behind open water near it unless the boat
				# drivers are over PREF_BOAT_DRIVERS (then the base); stowed after
				# either way (`+0x23`). A route with no vehicle waypoint: stow now.
				# (ai-computer-player.md "Task 19", docs/engine/decodes/
				# ai_vehicles.md 5.) Without this arm every recalled boat was sent
				# to the boat-house dock, out on open sea where a boat is never
				# "parked" (FUN_00465650 asks a shore class, & 0x3c), so it was
				# never home and the fast path re-sent it every 16 turns for ever.
				if not parked(ai, V) and ai.vehicle_route.is_valid():
					var rr: Dictionary = ai.vehicle_route.call(d, base)
					var cells: Array = rr.get("cells", [])
					var flags: Array = rr.get("flags", [])
					trace(ai, "AI_VFAR p=%d vehicle#%d route home failed=%s cells=%s flags=%s" % [player,
						int(V["id"]), str(rr.get("failed", true)), str(cells), str(flags)])
					if not bool(rr.get("failed", true)) and not cells.is_empty():
						var k := -1
						for i in range(flags.size()):
							if int(flags[i]) != 0:
								k = i
						if k < 0:
							stow(V, player)
							t["state"] = 8 if int(V["count"]) > 0 else 2
							return
						var tgt: Vector2i = cells[k] if k == cells.size() - 1 else cells[k + 1]
						t["target"] = tgt
						t["stow_after"] = true
						if driven_count(ai, player, 1, 2) > ai.attrib_of(player, ATTR_PREF_BOAT_DRIVERS):
							t["target"] = base
						else:
							var w := open_water(ai, tgt)
							if w.x >= 0:
								t["water"] = w
								t["to_water"] = true
						t["state"] = 4
						return
				# Parked, or no route: the base, or the boat-house dock when we
				# own boat house 13.
				t["target"] = base
				var Y := first_building(ai, player, 13)
				if not Y.is_empty():
					t["target"] = dock_cell(ai, Y)
				t["state"] = 4
		4:
			if ai.attention_take(player, slot, t):
				t["state"] = 5
		5:
			var V5 = vehicle_by_id(ai, int(t["veh"]))
			if V5 == null or bool(V5.get("dead", false)):
				t["state"] = 2
				return
			var d5 = driver_of(V5)
			if d5 != null and not person_dead(d5) and driver_idle(ai, player, d5):
				t["driver"] = d5
				if not (d5 in t["party"]):
					(t["party"] as Array).append(d5)
				t["state"] = 6
			else:
				V5["ai_t3"] = int(V5.get("ai_t3", 0)) | (1 << (player + 3))
				t["state"] = 2
		6:
			t["state"] = 7
		7:
			var d7 = t["driver"]
			if not person_dead(d7):
				# The engine queues [3 to the open water] then 3 to the target; the
				# order hooks here carry one command, so the boat is sent to the
				# target and the planner chooses its own water.
				order_move(ai, player, d7, t["target"], "far-vehicle")
				if bool(t["disembark"]):
					order_disembark(ai, player, d7, base)
			ai.attention_release(player, slot)
			(t["party"] as Array).clear()
			if bool(t.get("stow_after", false)):
				var V7 = vehicle_by_id(ai, int(t["veh"]))
				if V7 != null:
					V7["flags92"] = int(V7["flags92"]) | Veh.F_STOWED     # `+0x23`: V[+0x92] |= 0x200
			t["state"] = 0xc
		8:
			var V8 = vehicle_by_id(ai, int(t["veh"]))
			var air8: bool = V8 != null and is_air(V8)
			var cnt := driven_count(ai, player, 3, 4) if air8 else driven_count(ai, player, 1, 2)
			var lim: int = ai.attrib_of(player, ATTR_PREF_BALLOON_DRIVERS if air8 else ATTR_PREF_BOAT_DRIVERS)
			if cnt <= lim:
				t["state"] = 2
			elif ai.attention_take(player, slot, t):
				t["state"] = 9
		9:
			var V9 = vehicle_by_id(ai, int(t["veh"]))
			if V9 == null or bool(V9.get("dead", false)):
				t["state"] = 2
				return
			for q in (V9["slots"] as Array):
				if q != null and not (q in t["party"]):
					(t["party"] as Array).append(q)
			t["state"] = 10
		10:
			t["state"] = 0xb
		0xb:
			for q in t["party"]:
				if not person_dead(q):
					order_disembark(ai, player, q, base)
			ai.attention_release(player, slot)
			(t["party"] as Array).clear()
			t["state"] = 2
		_:
			end_far_vehicle(ai, player, slot, t)


static func first_building(ai, player: int, sub: int) -> Dictionary:
	if ai.buildings == null:
		return {}
	for id in ai.buildings.items:
		var b: Dictionary = ai.buildings.items[id]
		if int(b.get("owner", -1)) == player and int(b.get("subtype", 0)) == sub:
			return b
	return {}


# =============================================================================
# VEHICLE_PATROL (token 1101) and TASK 27 (`0x4cf970`)
# =============================================================================
#
# DECODED 2026-10-23 (docs/engine/decodes/vehicles.md §8.5). The handler
# `0x4923b0` evaluates five operands and reads the sixth word raw: BOAT_TYPE
# (1104) -> kind 1, BALLOON_TYPE (1105) -> 3, anything else passes OPERAND 1
# (the first marker) through as the kind. The worker `0x4e6880(player, people,
# m1, m2, m3, m4, kind)` takes the first free slot (no gate) and allocates
# type 27 with `+0x36 = people`, the four marker bytes at `+0x23..+0x26`
# (0xff = none) and the kind at `+0x1d`. The executor, state by state (jump
# table `0x4d0494`, 11 entries; `+0x42` is the state):
#
#   0   cap = vtype[kind].capacity; +0x10 = people; need = ceil(people / cap)
#       (+0x19). Fewer vehicles of that EXACT kind than `need` (player
#       `+0xba5 + 2*kind`) -> state 0x12, past the table's `ja` bound: the
#       task never runs again and never frees (quirk, kept). Else -> 2.
#   2   claim `need` vehicles of the kind, own, unclaimed, cooldown `+0xa3` 0:
#       pass 1 takes a LOADED one whose every occupant is an idle firewarrior
#       not already this slot's (claiming them too); pass 2 takes one that is
#       stowed-and-parked or home — empty, or with an available driver, in
#       which case its idle firewarriors are kept (claimed) and everyone else
#       is put off at the landing point, the FIRST occupied seat at a time
#       (`0x4659d0(V, 0)`, which can be a kept firewarrior — quirk, kept) —
#       or, away from home, one carrying at least `people / 2` idle
#       firewarriors and no busy person, which ends the claiming at once with
#       `+0x10` = its passengers. Fewer than `need` -> 0xa; else `+0x10 =
#       min(+0x10, cap * claimed)` -> 3.
#   3   the attention lock (`0x4f5c80(.., 4)`) -> 4.
#   4   every person already claimed counts as gathered; then up to
#       `+0x10 - gathered` more FIREWARRIORS near the base (`0x4f8490(p, 6, 6,
#       -1, 1, base, 0x47, n)`); `0x4f6840` (the party stands, the lock goes).
#       None at all -> unclaim everything -> 0xa; else timer `+0` = 0 -> 5.
#   5   the boarding pass `0x4d1d90`: for every claimed vehicle — parked:
#       strangers put off, then each free seat orders the next claimed person
#       who is not already boarding (command 0x16) aboard (`0x43ba10`); the
#       person cursor runs on ACROSS vehicles; not parked: its driver is sent
#       back (boat: the last afloat waypoint of his route home; airship: the
#       base cell) or, with no driver, the vehicle is unclaimed. All full ->
#       unclaim everyone still ashore -> 7; else -> 6.
#   6   the watcher `0x4d21e0` over the FIRST claimed member still ashore: lost
#       (`0x4f39f0`) -> he is released; not boarding -> back to 5. Nobody
#       ashore, or the timer (`+0` += live slots each turn) past 0x708 ->
#       unclaim everyone ashore -> 7.
#   7   the lock (`0x4f5c80(.., 8)`) -> 8.
#   8   every claimed vehicle's driver (seat 0, not locked) is parked -> 9.
#   9   command 3 to each marker in order (`0x435730`), dispatched to the
#       selection (`0x4359b0`): each DRIVER gets the four moves as his queue ->
#       0xa. Fire-and-forget: nothing watches the patrol.
#   0xa unclaim people and vehicles, `0x4f6840`, free the slot.
#
# OURS, named: the claim byte `+0xaf` is the task's `party` list (as for every
# vehicle task here); claiming a person removes him from any other task's
# party, which is what overwriting `+0xaf` does. "Idle" (state flag 8) is
# `flag8` below; "on command 0x16" is Main's `board` key. A put-off goes
# through `order_disembark` (the landing point). State 8 parks the drivers
# (`AI_PARK`) and state 9 dispatches to everyone parked, whoever parked him
# (ai_vehicles.md 3.5).
const TASK_VEHICLE_PATROL := 27
const PATROL_LEAK_STATE := 0x12
const PATROL_WATCH_LIMIT := 0x708
const T_BOAT_TYPE := 1104
const T_BALLOON_TYPE := 1105


# `ceil(people / cap)` exactly as 0x4cf9e6..0x4cf9fd computes it (a BYTE).
static func patrol_need(people: int, cap: int) -> int:
	if cap <= 0:
		return 0
	var n := (people / cap) & 0xff
	if n * cap < people:
		n = (n + 1) & 0xff
	return n


static func patrol_kind(word: int, m1: int) -> int:
	if word == T_BOAT_TYPE:
		return 1
	if word == T_BALLOON_TYPE:
		return 3
	return m1 & 0xff


# Handler 0x4923b0 + worker 0x4e6880.
static func patrol_cmd(ai, player: int, args: Array) -> String:
	if args.size() < 6:
		return "args"
	var people: int = ai._arg_value(args, 0)
	var ms: Array = []
	for i in range(1, 5):
		ms.append(ai._arg_value(args, i) & 0xff)
	var kind := patrol_kind(int(args[5].get("raw", 0)), int(ms[0]))
	var slot: int = ai._free_task_slot(player)
	if slot < 0:
		return "no-slot"
	ai.allocate_task_at(player, slot, TASK_VEHICLE_PATROL,
		{"people0": people & 0xffff, "people": 0, "need": 0, "kind": kind,
		"markers": ms, "party": [], "timer": 0, "age": 0, "gathered": 0})
	return "task%d" % slot


static func _cap(ai, kind: int) -> int:
	if ai.vehicles == null:
		return 0
	return int(ai.vehicles.type_rec(kind).get("cap", 0))


static func _seats(V: Dictionary, cap: int) -> Array:
	var out: Array = []
	var slots: Array = V.get("slots", [])
	for i in range(cap):
		var s = slots[i] if i < slots.size() else null
		out.append(null if person_dead(s) else s)
	return out


static func _claimed(t: Dictionary, P) -> bool:          # 0x4f2460(P, slot+1)
	return P != null and P in t["party"]


static func _claim(ai, player: int, t: Dictionary, P: Dictionary) -> void:   # 0x4f2440
	P.erase(RESERVED_DRIVER)                    # `and byte [P+0x7f], 0xfe` (0x4f2448)
	for o in ai.tasks.get(player, []):
		if o != null and not is_same(o, t):
			var party: Array = o.get("party", [])
			var i := party.find(P)
			if i >= 0:
				party.remove_at(i)
	if not (P in t["party"]):
		(t["party"] as Array).append(P)


# State flag 8 (`0x5a6f79[5*state] & 8`): idle. Aboard, a person is idle when
# he holds no order.
static func flag8(ai, P: Dictionary) -> bool:
	if bool(P.get("ordered", false)) or int(P.get("fight", 0)) != 0:
		return false
	if int(P.get("veh", 0)) != 0:
		return true
	var st := int(P.get("state", 0))
	return ai._pf_idle_state(st) or st == Person.idle_state(int(P.get("subtype", 0)))


# `0x4f25b0`: idle and in no task.
static func available(ai, player: int, P: Dictionary) -> bool:
	return flag8(ai, P) and not ai._in_any_party(player, P)


# `word player[+0xba5 + 2*kind]`, the last census's count (GameAISim).
static func _kind_count(ai, player: int, kind: int) -> int:
	if ai.has_method("vehicle_census_word"):
		return ai.vehicle_census_word(player, kind)
	var n := 0
	for V in vehicle_list(ai):
		if int(V.get("census_owner", V.get("owner", -1))) == player and int(V["sub"]) == kind:
			n += 1
	return n


static func _boarding(P: Dictionary) -> bool:            # 0x4f62c0(P, 0x16)
	return P.has("board")


static func _patrol_end(ai, player: int, slot: int, t: Dictionary) -> void:
	for P in (t["party"] as Array):
		RouteProbe.clear_no_vehicles(P)                # 0x4f2549
	(t["party"] as Array).clear()                       # 0x4f2520
	clear_vehicle_claims(ai, slot)                     # 0x4f24c0(V, 0) per claimed
	ai.lock_unpark(player, slot, t)                    # 0x4f6840
	ai.attention_release(player, slot)
	ai.free_task(player, slot)                         # 0x462770


static func tick_vehicle_patrol(ai, player: int, slot: int, t: Dictionary) -> void:
	t["age"] = int(t.get("age", 0)) + 1                # `inc [task+4]`
	var kind := int(t["kind"])
	var cap := _cap(ai, kind)
	match int(t.get("state", 0)):
		0:
			t["people"] = int(t["people0"])
			t["need"] = patrol_need(int(t["people"]), cap)
			var have := _kind_count(ai, player, kind)
			if have < int(t["need"]):
				t["state"] = PATROL_LEAK_STATE
				ai.vehicle_patrol_log.append("leak")
				trace(ai, "AI_VPATROL p=%d slot=%d need=%d have=%d -> state 0x12 (never frees)"
					% [player, slot, int(t["need"]), have])
				return
			t["state"] = 2
			t["age"] = 0
		2:
			_patrol_claim(ai, player, slot, t, kind, cap)
		3:
			if ai.attention_take(player, slot, t):
				t["state"] = 4
		4:
			var gathered := 0
			for P in t["party"]:
				if not person_dead(P):
					gathered += 1
			var want := int(t["people"]) - gathered
			if want > 0:
				# `0x4f8490(player, 6, 6, -1, 1, base, 0x47, n)`: flags 0x47 —
				# 0x40 leaves a drum tower's crew on its tower. Without it the
				# gather took the level-20 towers' firewarriors, who never walk
				# to the boat, and every patrol left with no one aboard.
				var got: Array = ai._collect_people(player, Person.M_PERSON_SUPER_WARRIOR,
					want, t["party"], Vector2i(-1, -1), true, 0x47)
				for P in got:
					_claim(ai, player, t, P)
				gathered += got.size()
			ai.lock_unpark(player, slot, t)             # 0x4f6840 (parked at 0x4d00c4/0x4d0161, all un-parked here)
			t["gathered"] = gathered
			trace(ai, "AI_VPATROL p=%d slot=%d gathered=%d of %d" % [player, slot,
				gathered, int(t["people"])])
			if gathered != 0:
				t["state"] = 5
				t["timer"] = 0
			else:
				clear_vehicle_claims(ai, slot)
				(t["party"] as Array).clear()
				t["state"] = 0xa
		5:
			t["timer"] = int(t["timer"]) + int(ai._busy_slots(player))
			t["state"] = 7 if _patrol_board(ai, player, slot, t, cap) else 6
		6:
			t["timer"] = int(t["timer"]) + int(ai._busy_slots(player))
			if _patrol_watch(ai, t):
				t["state"] = 7
		7:
			if ai.attention_take(player, slot, t):
				t["state"] = 8
		8:
			var drivers: Array = []
			for V in vehicle_list(ai):
				if int(V.get("owner", -1)) != player or int(V.get("ai_claim", 0)) != slot + 1:
					continue
				var d = driver_of(V)
				if not person_dead(d):
					ai.park_person(d)                      # 0x4d0308 (skips +0xe & 0x10)
			t["state"] = 9
		9:
			var cells: Array = []
			for m in t["markers"]:
				if int(m) != 0xff:
					var c: Vector2i = ai._marker_cell(int(m))
					if c.x >= 0:
						cells.append(c)
			# 0x4d032e: the four rings pushed, release (0x4f6440), dispatch to
			# everyone PARKED (0x4359b0(p, -1, -1, -1)), un-park (0x418ce0).
			ai.attention_release(player, slot)          # 0x4f6440
			var sent := 0
			for d in ai.parked_selection(player):
				if ai.order_patrol.is_valid():
					ai.order_patrol.call(player, d, cells)
					sent += 1
			ai.unpark_all(player)                       # 0x418ce0
			ai.vehicle_patrol_log.append("sent:%d" % sent)
			trace(ai, "AI_VPATROL p=%d slot=%d drivers=%d legs=%s" % [player, slot,
				sent, str(cells)])
			t["state"] = 0xa
		PATROL_LEAK_STATE:
			pass                                         # never freed (0x4cfa1e)
		_:
			_patrol_end(ai, player, slot, t)


# State 2, 0x4cfa49..0x4d005d.
static func _patrol_claim(ai, player: int, slot: int, t: Dictionary, kind: int, cap: int) -> void:
	var need := int(t["need"])
	var count := 0
	# Pass 1: a loaded vehicle crewed only by idle firewarriors.
	for V in vehicle_list(ai):
		if count >= need:
			break
		if int(V.get("owner", -1)) != player or int(V["sub"]) != kind:
			continue
		if int(V.get("ai_claim", 0)) != 0 or int(V.get("ai_cool", 0)) != 0 or int(V["count"]) == 0:
			continue
		var ok := true
		var seats := _seats(V, cap)
		for S in seats:
			if S == null:
				continue
			if _claimed(t, S) or int(S.get("subtype", 0)) != Person.M_PERSON_SUPER_WARRIOR \
					or not flag8(ai, S):
				ok = false
		if not ok:
			continue
		claim_vehicle(V, slot)
		count += 1
		for S in seats:
			if S != null:
				_claim(ai, player, t, S)
	# Pass 2.
	for V in vehicle_list(ai):
		if count >= need:
			break
		if int(V.get("owner", -1)) != player or int(V["sub"]) != kind or int(V.get("ai_cool", 0)) != 0:
			continue
		var stowed_parked: bool = (int(V.get("flags92", 0)) & Veh.F_STOWED) != 0 and parked(ai, V)
		if stowed_parked or home(ai, player, V):
			if int(V.get("ai_claim", 0)) != 0:
				continue
			if int(V["count"]) == 0:
				claim_vehicle(V, slot)
				count += 1
				continue
			var d = driver_of(V)
			if person_dead(d) or not available(ai, player, d):
				continue
			claim_vehicle(V, slot)
			count += 1
			var kept := 0
			var guard := 0
			while int(V["count"]) != kept and guard < 16:
				guard += 1
				var eject := false
				for S in _seats(V, cap):
					if S == null or _claimed(t, S):
						continue
					if int(S.get("subtype", 0)) == Person.M_PERSON_SUPER_WARRIOR and flag8(ai, S):
						_claim(ai, player, t, S)
						kept += 1
					else:
						eject = true
				if not eject:
					break                                # (the engine would spin here)
				for S in _seats(V, cap):                # 0x4659d0(V, 0): the first occupied seat
					if S != null:
						order_disembark(ai, player, S, vcell(V))
						break
		else:
			if int(V.get("ai_claim", 0)) != 0 or int(V["count"]) == 0:
				continue
			var n := 0
			for S in _seats(V, cap):
				if S == null:
					continue
				if int(S.get("subtype", 0)) == Person.M_PERSON_SUPER_WARRIOR and flag8(ai, S):
					n += 1
				if not flag8(ai, S):
					n = -1000
			if (int(t["people"]) >> 1) > n:
				continue
			claim_vehicle(V, slot)
			var aboard := 0
			for S in _seats(V, cap):
				if S != null:
					aboard += 1
					_claim(ai, player, t, S)
			t["people"] = aboard
			count = need
	trace(ai, "AI_VPATROL p=%d slot=%d claimed=%d need=%d" % [player, slot, count, need])
	if need > count:
		ai.vehicle_patrol_log.append("no-vehicles")
		t["state"] = 0xa
		return
	t["people"] = mini(int(t["people"]), cap * count)
	t["state"] = 3
	t["gathered"] = 0


# `0x4d1d90(player, slot, kind)`: the boarding pass. True when every claimed
# vehicle is full.
static func _patrol_board(ai, player: int, slot: int, t: Dictionary, cap: int) -> bool:
	var claimed := 0
	var full := 0
	var cursor := 0                                     # edi runs ACROSS vehicles
	var members: Array = ai.people.list if ai.people != null else []
	for V in vehicle_list(ai):
		if int(V.get("owner", -1)) != player or int(V.get("ai_claim", 0)) != slot + 1:
			continue
		claimed += 1
		if parked(ai, V):
			for S in _seats(V, cap):
				if S != null and not _claimed(t, S):
					order_disembark(ai, player, S, vcell(V))
			var free := cap - int(V["count"])
			while free > 0:
				var ordered := false
				while cursor < members.size() and not ordered:
					var P: Dictionary = members[cursor]
					cursor += 1
					if person_dead(P) or not _claimed(t, P) or _boarding(P):
						continue
					var w := int(P.get("veh", 0))
					if w != 0:
						var W = vehicle_by_id(ai, w)
						if W != null and int(W.get("ai_claim", 0)) == slot + 1:
							continue
					order_board(ai, player, P, V)
					ordered = true
				free -= 1
		else:
			var d = driver_of(V)
			if person_dead(d):
				V["ai_claim"] = 0
			elif int(V["sub"]) < 3:
				# Boat: the driver's route to the base (`0x4f3a70`, the route
				# record) — its LAST waypoint whose vehicle byte is set; none
				# (or no route) -> the vehicle is unclaimed (vehicles.md 8.5).
				var home: Vector2i = ai._base_cell(player)
				var tgt := Vector2i(-1, -1)
				if ai.vehicle_route.is_valid():
					var rr: Dictionary = ai.vehicle_route.call(d, home)
					if not bool(rr.get("failed", true)):
						var cells: Array = rr.get("cells", [])
						var flags: Array = rr.get("flags", [])
						for i in range(mini(cells.size(), flags.size())):
							if int(flags[i]) != 0:
								tgt = cells[i]
				if tgt.x < 0:
					V["ai_claim"] = 0
				else:
					order_move(ai, player, d, tgt, "vpatrol-home")
			else:
				order_move(ai, player, d, ai._base_cell(player), "vpatrol-home")   # airship: the base cell
		if int(V["count"]) == cap:
			full += 1
	if full == claimed:
		for P in (t["party"] as Array).duplicate():
			if int(P.get("veh", 0)) == 0:
				(t["party"] as Array).erase(P)
		return true
	return false


# `0x4d21e0(player, task, slot, timer, 5)`: the first member still ashore.
static func _patrol_watch(ai, t: Dictionary, back := 5) -> bool:
	var all_aboard := true
	for P in (t["party"] as Array).duplicate():
		if person_dead(P) or int(P.get("veh", 0)) != 0:
			continue
		all_aboard = false
		if is_lost(P):
			(t["party"] as Array).erase(P)
		elif not _boarding(P):
			t["state"] = back
		break
	if all_aboard or int(t["timer"]) > PATROL_WATCH_LIMIT:
		for P in (t["party"] as Array).duplicate():
			if int(P.get("veh", 0)) == 0:
				(t["party"] as Array).erase(P)
		return true
	return false


# =============================================================================
# THE SCRIPT'S VEHICLE COUNTS (INTERNAL 1226..1235)
# =============================================================================
#
# docs/engine/decodes/ai_vehicles.md section 2. `INT_M_VEHICLE_BOAT` is
# `0x4f2340(player, 1)`: the boats a task could claim this turn (held to the
# `ai_boat_count` oracle through AIV.ready_boat_core). Every other symbol is a
# census word `player[+0xba5 + 2*subtype]` keyed by the census owner `+0xa1`:
# boats = subtype 1 only, airships = subtype 3 only. They read the snapshot the
# last census left (GameAISim.vehicle_census_word): the census is the world
# turn's step 12 and the AI pass runs before the next world turn, so a vehicle
# made or re-owned since is counted from the next turn (DECODED, clear at
# 0x4ecc83, ai_vehicles.md section 2).
const SYM_M_VEHICLE_BOAT := 1226
const SYM_G_VEHICLE_AIRSHIP := 1235
const RESERVED_DRIVER := "ai_rsv"           # P[+0x7f] & 1 (0x4f3b10 / 0x4f3b00)


static func vehicle_symbol(ai, player: int, symbol: int) -> int:
	if symbol == SYM_M_VEHICLE_BOAT:
		return ready_boats(ai, player)
	if symbol == SYM_M_VEHICLE_BOAT + 1:
		return _kind_count(ai, player, 3)
	var k := symbol - (SYM_M_VEHICLE_BOAT + 2)          # 1228..1235
	if k < 0 or symbol > SYM_G_VEHICLE_AIRSHIP:
		return 0
	return _kind_count(ai, k >> 1, 3 if (k & 1) != 0 else 1)


# The live rows of 0x4f2340's boat list (both boat subtypes).
static func ready_boat_rows(ai, player: int) -> Array:
	var rows: Array = []
	for V in vehicle_list(ai):
		var sub := int(V["sub"])
		if sub != 1 and sub != 2:
			continue
		var d = driver_of(V)
		var live := int(V["count"]) > 0 and not person_dead(d)
		rows.append([int(V.get("owner", -1)),
			1 if (int(V.get("flags92", 0)) & Veh.F_STOWED) != 0 else 0,
			1 if parked(ai, V) else 0,
			1 if home(ai, player, V) else 0,
			int(V.get("ai_claim", 0)), int(V.get("ai_cool", 0)), int(V["count"]),
			1 if live else 0, 0, 1,
			# The waiting-state test and the claim, in this sim's terms (state 1
			# stands for "a state with flag 8", 0 for one without).
			1 if live and flag8(ai, d) else 0,
			1 if live and ai._in_any_party(player, d) else 0])
	return rows


static func ready_boats(ai, player: int) -> int:
	return AIV.ready_boat_core(player, ready_boat_rows(ai, player))


# =============================================================================
# ATTACK_BY_BOAT / ATTACK_BY_BALLOON — the executor 0x4cceb0
# =============================================================================
#
# docs/engine/decodes/ai_vehicles.md section 3, state by state. GameAISim's
# ATTACK worker stores op8 as `by_vehicle` (task +0x26), `vkind` (+0x29) and op9
# as `keep_driver` (+0x27); `_tick_attack` hands the whole step here when
# `by_vehicle` is set (the foot executor's first instruction, 0x4cb426). The
# shared pieces are the foot attack's own: the class gather, the muster walk,
# the party wait (0x4d14f0 with the shaman's casting OFF), the huddle, the
# assault 0x4ce0a0 and the fight monitor 0x4ce2c0; the boarding pass and its
# watcher are VEHICLE_PATROL's (`_patrol_board`, `_patrol_watch`).
#
# The thing-list walk of state 2 is `vehicle_list`, newest first like the
# engine's live list. A reserved driver is `P["ai_rsv"]`. `player+0x5b1 = 0x14`
# (written at states 4 and 0xa) is INFERRED write-only in the exe (no reader in
# a linear sweep of .text; GameAISim's SPELL_ATTACK note), so it is not kept.
const VATTACK_END := 0x12
const VATTACK_VAR_FEW_VEHICLES := 6            # `push 6` at 0x4ccf87 / 0x4cd4a0
const VATTACK_WAIT := 0x708
const VATTACK_STATE_NAMES := {
	0: "v-size", 2: "v-claim", 3: "v-lock", 4: "v-gather", 5: "v-lock-muster",
	6: "v-muster", 7: "v-wait", 8: "v-huddle", 9: "v-own-spells", 0xa: "v-lock-board",
	0xb: "v-board", 0xc: "v-board-watch", 0xd: "v-sail", 0xe: "v-at-sea",
	0xf: "v-lock-assault", 0x10: "v-assault", 0x11: "v-fight", 0x12: "v-end",
}


static func vattack_need(size: int, seats: int) -> int:
	if seats <= 0:
		return 0
	var n := (size / seats) & 0xff
	if n * seats < size:
		n = (n + 1) & 0xff
	return n


static func _vattack_seats(ai, t: Dictionary) -> int:
	return _cap(ai, int(t.get("vkind", 1))) - (1 if int(t.get("keep_driver", 0)) != 0 else 0)


static func _vattack_vtrace(ai, player: int, slot: int, t: Dictionary, what: String) -> void:
	trace(ai, "AI_VATTACK p=%d slot=%d state=%d %s" % [player, slot, int(t.get("state", 0)), what])


static func _vattack_unclaim_people(ai, player: int, t: Dictionary) -> void:
	var party: Array = t.get("party", [])
	for P in party:
		if P is Dictionary:
			P.erase(RESERVED_DRIVER)
			RouteProbe.clear_no_vehicles(P)               # 0x4f2549
	if ai.release_party.is_valid() and not party.is_empty():
		ai.release_party.call(player, party.duplicate())
	party.clear()


static func tick_vehicle_attack(ai, player: int, slot: int, t: Dictionary) -> void:
	t["steps"] = int(t.get("steps", 0)) + 1                     # `inc [ebx+8]`
	var kind := int(t.get("vkind", 1))
	var cap := _cap(ai, kind)
	var seats := _vattack_seats(ai, t)
	match int(t.get("state", 0)):
		0:
			t["vsize"] = int(t.get("count", 0)) & 0xffff
			var have := _kind_count(ai, player, kind)
			var sz: Array = AIV.vattack_size(int(t["vsize"]), int(t.get("keep_driver", 0)), cap, have)
			t["need"] = int(sz[0])
			if not bool(sz[1]):
				ai._write_attack_var(player, int(t.get("var", -1)), VATTACK_VAR_FEW_VEHICLES)
				_vattack_vtrace(ai, player, slot, t, "need=%d have=%d -> end (6)" % [int(t["need"]), have])
				t["state"] = VATTACK_END
				return
			t["state"] = 2
			t["damage"] = 0
			t["steps"] = 0
			t["ring_i"] = 0
			var embark: Vector2i = ai._base_cell(player)
			if kind == 1:
				var Y := first_building(ai, player, 13)
				if not Y.is_empty():
					embark = dock_cell(ai, Y)
			t["embark"] = embark
		2:
			_vattack_claim(ai, player, slot, t, kind, cap, seats)
		3:
			if ai.attention_take(player, slot, t):              # 0x4f5c80(.., 4)
				t["state"] = 4
		4:
			# DONT_USE_BOATS (task +0x31 & 1): each one gathered gets
			# `P[+0x14] |= 0x2000` (0x4cd668 / 0x4cd713 / 0x4cd7c6).
			if not ai.attack_gather_classes(player, t, int(t.get("vsize", 0)),
					(int(t.get("flags", 0)) & 1) != 0):
				return                                          # one class per step
			ai.lock_unpark(player, slot, t)                     # 0x4f6840: the party stands
			if int(t.get("gathered", 0)) <= 0:
				clear_vehicle_claims(ai, slot)                  # 0x4f24d0
				_vattack_unclaim_people(ai, player, t)          # 0x4f2520
				ai._write_attack_var(player, int(t.get("var", -1)), ai.ATTACK_VAR_NO_MEMBERS)
				t["state"] = VATTACK_END
			elif ai._own_party_spell(t) != 0:                   # 0x4f5020
				t["state"] = 5
			else:
				t["state"] = 0xb
				t["timer"] = 0
			_vattack_vtrace(ai, player, slot, t, "gathered=%d of %d" % [int(t.get("gathered", 0)),
				int(t.get("vsize", 0))])
		5:
			t["state"] = 6                                      # 0x4f5d10(.., 6)
		6:
			# 0x4cd89f: command 3 to the base (0x435730), release (0x4f6440),
			# dispatch to everyone PARKED (0x4359b0), un-park (0x418ce0). State 4
			# already un-parked this party through 0x4f6840 and dropped the
			# lock, so the muster reaches only people another task holds
			# parked at this moment, and un-parks them (quirk, DECODED 3.5).
			var base: Vector2i = ai._base_cell(player)
			ai.attention_release(player, slot)                  # 0x4f6440
			var sel: Array = ai.parked_selection(player)
			if base.x >= 0 and not sel.is_empty() and ai.order_party_to.is_valid():
				ai.order_party_to.call(player, sel, base.x, base.y, "muster")
			ai.unpark_all(player)                               # 0x418ce0
			t["state"] = 7
			t["resume"] = 8
			t["timer"] = 0
		7:
			ai._attack_wait(player, t, VATTACK_END, false)      # 0x4d14f0(.., 0x12, 0)
		8:
			ai._attack_huddle(player, t)                        # 0x4d1910(.., 7, 9)
			t["state"] = 7
			t["resume"] = 9
		9:
			_vattack_own_spells(ai, player, t)                  # 0x4d1bb0(.., 0xa)
		0xa:
			if ai.attention_take(player, slot, t):              # 0x4f5c80(.., 0xb)
				t["state"] = 0xb
			t["timer"] = 0
		0xb:
			t["timer"] = int(t.get("timer", 0)) + int(ai._busy_slots(player))
			if _patrol_board(ai, player, slot, t, cap):
				t["state"] = 0xd if Vector2i(t.get("waypoint", Vector2i(-1, -1))).x >= 0 else 0xf
				_vattack_vtrace(ai, player, slot, t, "all aboard")
			else:
				t["state"] = 0xc
		0xc:
			t["timer"] = int(t.get("timer", 0)) + int(ai._busy_slots(player))
			# 0x4d21e0(.., +4, 0xb): back to 0xb while the first member ashore
			# is not boarding; everyone aboard or the timer past 0x708 drops the
			# ones still ashore and answers true.
			if _patrol_watch(ai, t, 0xb):
				t["state"] = 0xd if Vector2i(t.get("waypoint", Vector2i(-1, -1))).x >= 0 else 0xf
		0xd:
			_vattack_sail(ai, player, slot, t, kind)
		0xe:
			t["timer"] = int(t.get("timer", 0)) + int(ai._busy_slots(player))
			var all_idle := true
			for V in vehicle_list(ai):
				if int(V.get("owner", -1)) != player or int(V.get("ai_claim", 0)) != slot + 1:
					continue
				var d = driver_of(V)
				if not person_dead(d) and not flag8(ai, d):
					all_idle = false
					# --ai-log witness: why the wait at sea goes on (a driver who
					# holds an order is never idle, flag8).
					if ai.log_commands and int(t.get("wait_e", 0)) % 64 == 0:
						_vattack_vtrace(ai, player, slot, t, "at-sea wait driver=%d veh=%s ordered=%s fight=%d state=%s cmds=%d vstate=%d timer=%d" % [
							int(d.get("thing", -1)), str(d.get("veh", null)), str(d.get("ordered", false)),
							int(d.get("fight", 0)), str(d.get("state", null)),
							(d.get("cmds", []) as Array).size() if d.get("cmds", []) is Array else -1,
							int(V.get("state", -1)), int(t["timer"])])
			if ai.log_commands:
				t["wait_e"] = int(t.get("wait_e", 0)) + 1
			if not all_idle and int(t["timer"]) <= VATTACK_WAIT:
				return
			if int(t.get("empty_at_waypoint", 0)) != 0 and kind == 3:
				_vattack_empty_airships(ai, player, slot, t, cap)
			t["state"] = 0xf
			_vattack_vtrace(ai, player, slot, t, "at the waypoint")
		0xf:
			if ai.attention_take(player, slot, t):              # 0x4f5c80(.., 0x10)
				t["state"] = 0x10
		0x10:
			ai._attack_assault(player, t)                       # 0x4ce0a0, reserved drivers skipped
			ai.attention_release(player, slot)
			t["state"] = 0x11
		0x11:
			_vattack_reserved_drivers(ai, player, slot, t, kind)
			ai._attack_fight(player, t, true)
		VATTACK_END:
			_vattack_unclaim_people(ai, player, t)              # 0x4f2520
			clear_vehicle_claims(ai, slot)                      # 0x4f24c0(V, 0) each
			if ai._read_attack_var(player, int(t.get("var", -1))) == 0:
				ai._write_attack_var(player, int(t.get("var", -1)), ai.ATTACK_VAR_DONE)
			ai.lock_unpark(player, slot, t)                     # 0x4f6840
			_vattack_vtrace(ai, player, slot, t, "end damage=%d" % int(t.get("damage", 0)))
			ai.free_task(player, slot)
		_:
			pass                                                # past the `ja` bound


# State 2, 0x4cd106: claim `need` vehicles of the exact subtype.
static func _vattack_claim(ai, player: int, slot: int, t: Dictionary, kind: int, cap: int,
		seats: int) -> void:
	var need := int(t.get("need", 0))
	var keep := int(t.get("keep_driver", 0)) != 0
	var count := 0
	for V in vehicle_list(ai):
		if count >= need:
			break
		if int(V.get("owner", -1)) != player or int(V["sub"]) != kind:
			continue
		var stowed_parked: bool = (int(V.get("flags92", 0)) & Veh.F_STOWED) != 0 and parked(ai, V)
		if not (stowed_parked or home(ai, player, V)):
			continue
		if int(V.get("ai_claim", 0)) != 0 or int(V.get("ai_cool", 0)) != 0:
			continue
		if int(V["count"]) != 0:
			var d = driver_of(V)
			if person_dead(d) or not available(ai, player, d):
				continue
			claim_vehicle(V, slot)
			count += 1
			# 0x4659d0(V, 0, &landing): the FIRST occupied seat — the driver
			# first — until one is left (keep) or none.
			var left := 1 if keep else 0
			var guard := cap + 1
			while int(V["count"]) > left and guard > 0:
				guard -= 1
				for S in _seats(V, cap):
					if S != null:
						order_disembark(ai, player, S, vcell(V))
						break
			if keep:
				var last = driver_of(V)
				if not person_dead(last):
					_claim(ai, player, t, last)
					last[RESERVED_DRIVER] = true               # 0x4f3b10
		else:
			claim_vehicle(V, slot)
			count += 1
			if keep:
				# 0x4f7dc0(player, 2, 2, -1, 1, V's cell, 4): the nearest free brave.
				var b: Dictionary = ai.person_find(player, Person.M_PERSON_BRAVE,
					Person.M_PERSON_BRAVE, -1, 1, vcell(V), 4)
				if not b.is_empty():
					order_board(ai, player, b, V)               # 0x43ba10
					_claim(ai, player, t, b)
					b[RESERVED_DRIVER] = true
	_vattack_vtrace(ai, player, slot, t, "claimed=%d need=%d keep=%s" % [count, need, str(keep)])
	if need > count:
		ai._write_attack_var(player, int(t.get("var", -1)), VATTACK_VAR_FEW_VEHICLES)
		t["state"] = VATTACK_END
		return
	t["vsize"] = mini(int(t.get("vsize", 0)), seats * count)
	t["class"] = 0
	t["gathered"] = 0
	t["state"] = 3


# State 9, 0x4d1bb0(player, task, 0xa): the party's own spells.
static func _vattack_own_spells(ai, player: int, t: Dictionary) -> void:
	var sh: Dictionary = ai._shaman_of(player)
	if sh.is_empty():
		t["state"] = int(t.get("resume", 9))                 # 0x4d1bd6: word[+0x44]
		return
	while true:
		var id: int = ai._own_party_spell(t)
		if id == 0:
			break
		if not ai._shaman_can_cast(player, sh) or (int(t["steps"]) & 7) != 0:
			return
		if not ai._spell_affordable(player, id):
			ai._drop_spell(t, id)
			continue
		var at: Vector2i = t.get("huddle", Vector2i(int(sh["gx"]), int(sh["gy"])))
		ai._attack_cast(player, t, id, at)
		ai._drop_spell(t, id)
		return
	# 0x4d1ca0..0x4d1d7b: a march spell still affordable keeps her; otherwise
	# she walks home and leaves the party.
	var keep_her := false
	for sp in t.get("spells", []):
		if int(sp) != 0 and int(sp) != ai.AI_SPELL_INVIS and int(sp) != ai.AI_SPELL_SHIELD \
				and ai._spell_affordable(player, int(sp)):
			keep_her = true
	if not keep_her and (t["party"] as Array).has(sh):
		order_move(ai, player, sh, ai._base_cell(player), "vattack-shaman-home")
		(t["party"] as Array).erase(sh)
	t["state"] = 0xa


# The docking ring 0x4cec10 over the live world, as cells (or (-1,-1)).
static func docking_ring(ai, cell: Vector2i, kind: int) -> Array:
	var word := ((cell.x * 2) & 0xff) | (((cell.y * 2) & 0xff) << 8)
	var cf := int(ai.world.terrain_class_flags(cell.x, cell.y)) if ai.world != null else 0
	var probe := {"id": -1, "sub": kind, "count": 0, "x": 0, "y": 0}
	var r: Array = AIV.docking_ring_core(word, 1 if kind < 3 else 3, (cf & 2) != 0,
		func(cx: int, cy: int) -> bool:
			return ai.vehicles != null and bool(ai.vehicles.can_rest(probe, cx, cy)))
	var out: Array = []
	for w in r[1]:
		out.append(Vector2i(-1, -1) if int(w) < 0 else Vector2i((int(w) & 0xff) >> 1, (int(w) >> 8) >> 1))
	return [int(r[0]), out, r[1]]


# A ring word's cell; -1 (an invalid entry used unchecked) reads 0xffff, cell
# (127, 127) — `AIV.ring_centre`.
static func word_cell(word: int) -> Vector2i:
	var c := AIV.ring_centre(word)
	return Vector2i((c & 0xffff) >> 9, ((c >> 16) & 0xffff) >> 9)


# State 0xd, 0x4cda6a: every claimed vehicle's driver sails to the ring.
static func _vattack_sail(ai, player: int, slot: int, t: Dictionary, kind: int) -> void:
	var wp: Vector2i = t.get("waypoint", Vector2i(-1, -1))
	var ring := docking_ring(ai, wp, kind)
	if int(ring[0]) == 0:
		t["waypoint"] = Vector2i(-1, -1)
		t["state"] = 0xf
		_vattack_vtrace(ai, player, slot, t, "waypoint %s not open sea -> assault" % str(wp))
		return
	var words: Array = ring[2]
	var cand: Array = []
	var eligible: Array = []
	for V in vehicle_list(ai):
		var d = driver_of(V)
		cand.append(d)
		eligible.append(int(V.get("owner", -1)) == player and int(V.get("ai_claim", 0)) == slot + 1
			and not person_dead(d))
	var sent := 0
	for e in AIV.vattack_sail_core(words, eligible):
		order_move(ai, player, cand[int(e[0])], word_cell(int(e[1])), "vattack-sail")
		sent += 1
	_vattack_vtrace(ai, player, slot, t, "sail to %s drivers=%d" % [str(wp), sent])
	t["waypoint"] = Vector2i(-1, -1)
	t["state"] = 0xe
	t["timer"] = 0


# State 0xe's airship arm: EMPTY_AT_WAYPOINT unloads the claimed airships.
static func _vattack_empty_airships(ai, player: int, slot: int, t: Dictionary, cap: int) -> void:
	var keep := int(t.get("keep_driver", 0)) != 0
	for V in vehicle_list(ai):
		if int(V.get("owner", -1)) != player or int(V.get("ai_claim", 0)) != slot + 1:
			continue
		for S in _seats(V, cap):
			if S == null or (keep and bool(S.get(RESERVED_DRIVER, false))):
				continue
			order_disembark(ai, player, S, vcell(V))
			RouteProbe.set_no_vehicles(S)                # 0x4cdcf7: `P[+0x14] |= 0x2000`


# 0x4ce2c0's reserved-driver arm (0x4ceac2..0x4cebd6).
static func _vattack_reserved_drivers(ai, player: int, slot: int, t: Dictionary, kind: int) -> void:
	for P in (t["party"] as Array).duplicate():
		if person_dead(P) or not bool(P.get(RESERVED_DRIVER, false)):
			continue
		var f8 := flag8(ai, P)
		var V = vehicle_by_id(ai, int(P["veh"])) if int(P.get("veh", 0)) != 0 else null
		var cnt := int(V["count"]) if V != null else 0
		var ring: Array = [0, [], []]
		if f8 and V != null and cnt == 1:              # the ring is asked only past the gates
			ring = docking_ring(ai, Vector2i(t.get("embark", ai._base_cell(player))), kind)
		var r: Array = AIV.vattack_driver_home_core(f8, V != null, cnt, int(ring[0]) != 0,
			ring[2], int(t.get("ring_i", 0)))
		if not bool(r[0]):
			continue
		var c: Vector2i = word_cell(int(r[1]))
		order_move(ai, player, P, c, "vattack-driver-home")
		t["ring_i"] = int(r[2])
		(t["party"] as Array).erase(P)                           # 0x4f2440(P, 0)
		P.erase(RESERVED_DRIVER)
		RouteProbe.clear_no_vehicles(P)                          # (claim 0, 0x4f2456)
		V["ai_claim"] = 0                                        # 0x4f24c0(V, 0)
		_vattack_vtrace(ai, player, slot, t, "reserved driver home to %s" % str(c))
