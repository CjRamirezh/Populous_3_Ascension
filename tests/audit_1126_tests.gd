extends RefCounted
#
# Rows of docs/inferred-audit.md closed by the 2026-11-26 audit pass
# (branch audit-rows-1126). Each check is held to an oracle fixture or fails
# when the new code is perturbed.

const PersonCommands = preload("res://sim/PersonCommands.gd")


func _fixture(t, name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s — run tools/oracle_cases.py)" % path)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	return doc if doc is Dictionary else {}


# P12: FUN_00436c20, the 800-record command pool. Its answer is "a slot" iff
# one of records 1..799 is free (record 0 is reached only from cursor 0, and
# index 0 reads as "none" to every caller anyway). PersonCommands.slot_free
# gates on POOL_RECORDS = 799 live records.
func run_p12(t) -> void:
	print("\n[P12: the command pool's 799 usable records]")
	var doc := _fixture(t, "cmd_slot_alloc")
	if not doc.is_empty():
		var bad := 0
		for c in doc["cases"]:
			var free_usable := 0
			for i in c[1]:
				if int(i) >= 1 and int(i) <= 799:
					free_usable += 1
			var engine_hit := int(c[2]) != 0
			if engine_hit != (free_usable > 0):
				bad += 1
		t.eq(bad, 0, "cmd_slot_alloc: the exe hands out a record iff one of 1..799 is free (%d cases)" % doc["cases"].size())
		t.eq(PersonCommands.POOL_RECORDS, 799, "...so 799 records can be live at once")
	# The census: a record per queue entry, a shared record once.
	var persons: Array = []
	var shared := PersonCommands.new_shared(PersonCommands.CMD_FOLLOW, {}, 0)
	for i in range(PersonCommands.POOL_RECORDS - 1):
		persons.append({"cmds": [PersonCommands.new_command(PersonCommands.CMD_MOVE)]})
	t.check(PersonCommands.slot_free(persons), "798 live records: one more fits")
	persons.append({"cmds": [shared]})
	persons.append({"cmds": [shared]})
	persons.append({"cmds": [shared]})
	t.eq(PersonCommands.live_records(persons), 799, "a shared record held three times counts once")
	t.check(not PersonCommands.slot_free(persons), "799 live records: the pool is full")
	# Main's dismantle toggle asks before ejecting the occupants.
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var f := src.find("func _dismantle_toggle(")
	var g := src.find("dismantle_eject(bid)", f)
	t.check(f >= 0 and g > f and src.substr(f, g - f).find("PersonCommands.slot_free(units)") >= 0,
		"_dismantle_toggle gates the occupants' eject on a free record")


# S21: the Volcano rock is the one knockable scenery (+0x10 & 0x100 from its
# create, 0x4a6050). The shockwave knocks it (0x50b92c: +0x0c |= 0x2000 |
# 0x80000, the push added) and its next rest think's FUN_004a80b0 0x2000 arm
# clears the knock bit and re-enters state 7.
class _RockSrc:
	var rocks: Array = []


func run_s21(t) -> void:
	print("\n[S21: the Blast knocks a Volcano rock]")
	const PopWorld = preload("res://sim/World.gd")
	const Shockwave = preload("res://sim/Shockwave.gd")
	const VolcanoRock = preload("res://sim/VolcanoRock.gd")
	const People = preload("res://sim/People.gd")
	var w = PopWorld.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, 200)
	var s := {"seed": 12345}
	var d: Dictionary = VolcanoRock.create(w, s, 40 * 512 + 256, 40 * 512 + 256, 200 * 4)
	for i in range(80):
		VolcanoRock.think(w, d, s)
		if int(d["state"]) == VolcanoRock.STATE_REST:
			break
	t.eq(int(d["state"]), VolcanoRock.STATE_REST, "the rock comes to rest on flat ground")
	var src := _RockSrc.new()
	src.rocks = [d]
	var sw = Shockwave.new()
	sw.world = w
	sw.people = People.new()
	sw.rock_src = src
	var cx := int(d["x"])
	var cy := int(d["y"])
	sw.spawn(cx - 300, cy, 1)
	sw.turn()
	t.check(bool(d.get("pre", false)) and bool(d.get("phys", false)),
		"the shockwave sets the knock and physics bits (0x2000 | 0x80000)")
	t.check(int(d["vx"]) > 0, "...and pushes it AWAY from the centre (+x here): vx=%d" % int(d["vx"]))
	t.check(int(d["vz"]) > 0, "...and up: vz=%d" % int(d["vz"]))
	var seed0 := int(s["seed"])
	VolcanoRock.think(w, d, s)
	t.eq(int(d["state"]), VolcanoRock.STATE_FLY, "the rest think's 0x2000 arm re-enters state 7")
	t.check(not bool(d.get("pre", true)), "...clearing the knock bit")
	t.check(int(s["seed"]) != seed0, "...with state 7's speed roll (one game draw)")
	VolcanoRock.think(w, d, s)
	t.check(Shockwave.new().has_method("knock_rock") and int(d["x"]) != cx,
		"and the flight moves it: x %d -> %d" % [cx, int(d["x"])])


# S22: FUN_00403860 on an OWNERLESS building (the Vault) runs the territory
# clear FUN_004f6cc0 with owner -1, i.e. mask 1 << 3: tribe 3's spy-cloak bit
# over the radius-11 disc round its position cell.
func run_s22(t) -> void:
	print("\n[S22: the Vault's teardown clears tribe 3's spy bits]")
	const Buildings = preload("res://sim/Buildings.gd")
	var B = Buildings.new()
	for tribe in [2, 3]:
		for y in range(128):
			for x in range(128):
				B.coverage.cover[1][tribe][y * 128 + x] = 1
	B.items[7] = {"id": 7, "owner": -1, "gx": 40, "gy": 40, "subtype": 0x12, "model": ""}
	B.items[8] = {"id": 8, "owner": 1, "gx": 90, "gy": 90, "subtype": 1, "model": ""}
	B.unregister(8)
	t.check(B.coverage.spy_cloaked(3, Vector2i(90, 90)), "an OWNED building's teardown leaves the spy bits alone")
	B.unregister(7)
	t.check(not B.coverage.spy_cloaked(3, Vector2i(40, 40)), "the ownerless one clears tribe 3's bit at its cell")
	t.check(not B.coverage.spy_cloaked(3, Vector2i(50, 40)), "...10 cells out (inside the r-11 disc)")
	t.check(B.coverage.spy_cloaked(3, Vector2i(52, 40)), "...but not 12 cells out")
	t.check(B.coverage.spy_cloaked(2, Vector2i(40, 40)), "...and no other tribe's bit")


# S17: a vehicle is a PICK B thing (oracle cast_click_target's domain has type
# 4): a tracking spell cast on one carries it, and the shot reads its LIVE
# position each turn.
class _VehStub:
	var v := {"id": 3, "x": 30 * 512 + 100, "y": 20 * 512 + 300, "dead": false}
	func get_vehicle(id: int):
		return v if id == 3 else null


func run_s17(t) -> void:
	print("\n[S17: a vehicle as a cast target]")
	const MainScript = preload("res://Main.gd")
	var m = MainScript.new()
	var stub := _VehStub.new()
	m.vehicles = stub
	var tgt: Dictionary = MainScript.cast_thing_target("vehicle", 3, int(stub.v["x"]), int(stub.v["y"]))
	var s := {"target": tgt}
	t.eq(m._shot_target(s), tgt, "a live vehicle target is kept")
	stub.v["x"] = 33 * 512 + 10
	m._shot_target(s)
	t.eq([int(tgt["px"]), int(tgt["gx"])], [33 * 512 + 10, 33], "...and follows the vehicle as it moves")
	stub.v["dead"] = true
	t.eq(m._shot_target(s), null, "a dead vehicle drops the target")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var f := src.find("func _cast_pick_target(")
	var g := src.find("_building_at_screen(pos)", f)
	t.check(f >= 0 and g > f and src.substr(f, g - f).find("_vehicle_at_screen(pos)") >= 0,
		"_cast_pick_target asks the model pick for a vehicle")
	m.free()


# P14: a reused route record (FUN_004ea550) is walked as it stands, by an exact
# (from, to) match and a near start alike — FUN_004eadc0 steps the record's own
# waypoints. Both arms of the reuse take the record's cells; neither replans.
func run_p14(t) -> void:
	print("\n[P14: a near start walks the shared record's waypoints]")
	const RoutePool = preload("res://sim/RoutePool.gd")
	var rp = RoutePool.new()
	var h: int = rp.alloc(Vector2i(20, 20), Vector2i(60, 60), 0) if rp.has_method("alloc") else 0
	if h != 0:
		rp.commit(h, [Vector2i(11, 11), Vector2i(20, 20), Vector2i(30, 30)], [0, 0, 0], 0)
		t.eq(rp.find_reuse(Vector2i(22, 21), Vector2i(60, 60), false), h,
			"a start 2 half-cells off on foot shares the record (FUN_004ea550)")
		t.eq(rp.find_reuse(Vector2i(23, 20), Vector2i(60, 60), false), 0, "...3 off does not")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var a := src.find("var reuse: int = route_pool.find_reuse(")
	var b := src.find("handle = _pool_alloc(u", a)
	t.check(a >= 0 and b > a and src.substr(a, b - a).find("_plan_route_ex(") < 0
		and src.substr(a, b - a).find("rr[\"cells\"]") >= 0,
		"the reuse arm copies the record's cells and plans no legs of its own")


# P18 (the queued-command flag): FUN_00436db0's done bit, per record, against
# PersonCommands.record_done.
class _BldStub:
	var live := {}
	func get_building(id: int):
		return {"id": id} if live.has(id) else null


class _PplStub:
	var list: Array = []


func run_p18(t) -> void:
	print("\n[P18: a record's done bit (FUN_00436db0)]")
	var doc := _fixture(t, "cmd_done_sweep")
	if doc.is_empty():
		return
	var pc = PersonCommands.new()
	var bad := 0
	var n := 0
	for cs in doc["cases"]:
		var bs := _BldStub.new()
		var ps := _PplStub.new()
		pc.buildings = bs
		pc.people = ps
		var recs: Array = []
		for i in range((cs as Array).size()):
			var r: Array = cs[i]
			var typ := int(r[0])
			var id := 300 + i
			if int(r[1]) == 0:
				bs.live[id] = true
				ps.list.append({"thing": id})
			var c := PersonCommands.new_command(typ)
			if typ == 8 or typ == 0xa:
				c["building"] = id
			else:
				c["target"] = id
			if int(r[2]) == 1:
				c["done"] = true
			recs.append([c, int(r[3]) == 1])
		for rc in recs:
			n += 1
			if pc.record_done(rc[0]) != rc[1]:
				bad += 1
	t.eq(bad, 0, "cmd_done_sweep: %d records, PersonCommands.record_done agrees with the exe" % n)
	# The gather's chop end reads it: a later record whose target is gone does
	# not take over.
	var src := FileAccess.get_file_as_string("res://sim/PersonCommands.gd")
	t.check(src.find("if not record_done(q[k]):") >= 0, "the gather's sub-state 3 asks record_done of each later command")
