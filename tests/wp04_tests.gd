extends RefCounted
#
# Work package WP04 (docs/gap-register.md, "Construction: crews, flattening,
# plans and wood"): the rows closed by reading D3DPopTB.exe, each held to the
# addresses its doc names.

const Buildings = preload("res://sim/Buildings.gd")
const GameConstants = preload("res://sim/GameConstants.gd")
const Construction = preload("res://sim/Construction.gd")
const PLive = preload("res://sim/PlacementLive.gd")
const PopWorld = preload("res://sim/World.gd")
const WalkCast = preload("res://sim/WalkCast.gd")
const PersonMoverO = preload("res://sim/PersonMover.gd")


func run(t) -> void:
	_cap_census(t)
	_clear_count(t)
	_refusal_bits(t)
	_damaged_land(t)
	_pile_sprite(t)
	_haul_in_place(t)
	_upgrade_no_gap(t)
	_territory_crossed(t)
	_regrow_post_fire(t)
	_wl_budgets(t)
	_cancel_cells(t)
	_scenery_phase(t)
	_plan_points(t)
	_pile_nudge(t)
	_crew_on_the_frame(t)
	_crew_shell_turn(t)
	_crew_mover_first(t)
	_flatten_hop(t)
	_tornado_plant(t)
	_tower_plan_order(t)
	_hut_slot_release(t)
	_tornado_pile(t)
	_crew_follows_route(t)
	_crew_boards_boat(t)


func _rig() -> Dictionary:
	var c := GameConstants.new()
	c.load_file()
	var b = Buildings.new(c)
	var con = Construction.new(c, b.types)
	return {"c": c, "b": b, "con": con}


# WP04-03: the placement cap's two counts (ground-markers.md 10.2). +0x925 is
# the census's type-2 case, which skips subtypes 0x12 (Vault) and 0x13 (prison)
# at 0x4ecf2d/0x4ecf32; +0x929 counts a plan only while +0x92 == 0 (0x4ed206).
func _cap_census(t) -> void:
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	var pr = PLive.new()
	pr.buildings = b
	pr.construction = con
	b.register(1, "obj145", 20, 20, 0, 1, 2)
	b.register(2, "obj145", 30, 20, 0, Buildings.VAULT, 2)
	b.register(3, "obj145", 40, 20, 0, Buildings.PRISON, 2)
	b.register(4, "obj145", 50, 20, 0, 2, 3)
	t.eq(pr.building_count(2), 1, "census +0x925: a hut counts, the Vault (0x12) and prison (0x13) do not")
	var pid: int = con.place(1, 60, 60, 0, 2, b, "obj145")
	t.eq(pr.building_count(2), 2, "+0x929: a plan with no building counts")
	con.plans[pid]["building"] = 1
	t.eq(pr.building_count(2), 1, "+0x929: a plan that has raised its shell (+0x92 != 0) is not counted again")


# WP04-13: the CLEAR job's worker count (construction.md 3.3, 0x4b88ba..0x4b88e7):
# `typerec[+0x1f] >> 1` with no floor when a footprint scenery has row flag
# 0x10 (every tree does), else 1.
func _clear_count(t) -> void:
	var r := _rig()
	var con = r["con"]
	t.eq(Construction.SCENERY_ROW_FLAGS[1] & Construction.SCN_CLEAR_HALF, 0x10,
		"tree rows carry 0x10 (0x5a79c4 + 24*1 = 0x020c817f)")
	t.eq(Construction.SCENERY_ROW_FLAGS[11] & Construction.SCN_CLEAR_HALF, 0,
		"the wood pile's row (0x01419464) does not")
	for sub in [1, 10]:
		for half in [true, false]:
			var pid: int = con.place(sub, 40 + sub, 40, 0, 0)
			var p: Dictionary = con.plans[pid]
			for i in range(8):
				p["crew"].append({"id": 900 + i, "subtype": 2, "owner": 0,
					"gx": 0, "gy": 0, "job": Construction.JOB_IDLE, "flags": 0})
			p["clear_half"] = half
			con._allocate(null, null, p, {Construction.JOB_CLEAR: 1})
			var n := 0
			for m in p["crew"]:
				if int(m["job"]) == Construction.JOB_CLEAR:
					n += 1
			var fw: int = con.types.flatten_workers(sub)
			var want: int = (fw >> 1) if half else 1
			t.eq(n, want, "type " + str(sub) + ", 0x10 scenery " + str(half) + ": clearers vs typerec[+0x1f] = " + str(fw))


class DoorProbe extends "res://sim/PlacementProbe.gd":
	var code := 0
	func door_code(_x: int, _y: int) -> int:
		return code


# WP04-26: mode 0's range refusal ORs 0x400000 into player[+0x93d] unless the
# door test (run first, 0x4b97a0) left 0x800000 up (0x4b980d..0x4b981f); the
# reader is FUN_0049a070, the refusal message.
func _refusal_bits(t) -> void:
	const Pl = preload("res://sim/Placement.gd")
	var pr := DoorProbe.new()
	var pl = Pl.new(pr, null)
	var shape := {"marker": [[0, 0]], "marker_hi": [0], "outline": []}
	var ev: Dictionary = pl.evaluate(0, false, 1, 10, 10, shape, Vector2i(11, 10), true)
	t.eq(String(ev["why"]), "range", "nothing of ours near: the range refusal")
	t.eq(int(ev["why_bits"]), Pl.WHY_NEAR_BASE, "...ORs 0x400000 (NOT NEAR BASE)")
	t.eq(Pl.refusal_message(int(ev["why_bits"]), 5), 0x243, "level 5: 'Too Far ... build a Guard Tower' (0x243)")
	t.eq(Pl.refusal_message(int(ev["why_bits"]), 3), 0x4be, "level 3: the short 'Too Far' (0x4be)")
	t.eq(Pl.refusal_message(int(ev["why_bits"]), 0x4f), 0x4be, "level 79: the short 'Too Far' too")
	pr.code = 1
	ev = pl.evaluate(0, false, 1, 10, 10, shape, Vector2i(11, 10), true)
	t.eq(int(ev["why_bits"]), Pl.WHY_OCCUPIED, "door on a building (0x518200 = 1): 0x800000 and NO range bit")
	t.eq(Pl.refusal_message(int(ev["why_bits"]), 5), 0x244, "-> 'Too Close' (0x244)")
	t.eq(Pl.refusal_message(Pl.WHY_FOG | Pl.WHY_NEAR_BASE, 5), 0x24e, "fog outranks everything (0x24e)")
	t.eq(Pl.refusal_message(Pl.WHY_FLAG, 5), 0x248, "cell flag 0x4000000's refusal reads 'Damaged Land' (0x248)")
	t.eq(Pl.refusal_message(0, 5), 0, "no bits, no message")


# WP04-20: rule b's cell flag 0x4000000 is DAMAGED LAND - set with the burn
# byte (0x40b29e, 0x50e8ea, 0x512b94, 0x51354a), cleared as the scar cools
# (0x450bb7). World keeps it as burn != 0; PlacementLive reports it.
func _damaged_land(t) -> void:
	const Pl = preload("res://sim/Placement.gd")
	var w := PopWorld.new()
	var pr = PLive.new()
	pr.world = w
	var pl = Pl.new(pr, null)
	t.eq(pr.cell_flags(30, 30) & pr.FLAG_DAMAGED, 0, "unburnt cell: no 0x4000000")
	w.set_burn(30, 30, Buildings.SCORCH_BYTE)
	t.eq(pr.cell_flags(30, 30) & pr.FLAG_DAMAGED, pr.FLAG_DAMAGED, "a wood-death scorch (0x7f) raises 0x4000000")
	t.eq(pl.site_cell(0, false, 1, 30, 30), Pl.WHY_FLAG, "...and rule b refuses it with 0x8000000 (Damaged Land)")
	w.set_burn(30, 30, 0)
	t.check(pl.site_cell(0, false, 1, 30, 30) & Pl.WHY_FLAG == 0, "cooled (handed back): no longer refused for damage")


# WP04-04: the pile's look is held where Main draws it from (the duplicate
# WoodPiles.PILE_SPRITE / PILE_SPRITE_TINT had no reader and are gone).
func _pile_sprite(t) -> void:
	const SS = preload("res://render/ScenerySprites.gd")
	const WP = preload("res://sim/WoodPiles.gd")
	t.eq(SS.PILE, WP.PILE_SUBTYPE, "one subtype number for the pile (11)")
	t.eq(int(SS.GRAPHIC[SS.PILE]), 23, "HFX sprite 23 (graphic kind 0 value 0x17)")
	t.eq(SS.TINT, -16, "anim record 0's tint byte 0xf0: a plain palette blit")


# WP04-12: job 7 step 0x11 with wood in hand goes to step 5 wherever he stands
# (0x496b5e), and step 5 puts it in after 8 turns (0x496b17/0x496b51): the
# mover FUN_004a7860 has no range test. WP04-05: the plan takes it in the
# site phase too (the mover's full-cost clamp).
func _haul_in_place(t) -> void:
	var r := _rig()
	var con = r["con"]
	var pid: int = con.place(1, 64, 64, 0, 0)
	var p: Dictionary = con.plans[pid]
	p["wood"] = 100                    # the site phase, its first load in
	var m := {"id": 1, "owner": 0, "gx": 20, "gy": 90, "health": 100, "subtype": 2}
	con.join(pid, m)
	m["job"] = Construction.JOB_BUILD
	m["job_step"] = Construction.HAUL_SEEK
	m["job_entry"] = true
	m["carrying"] = 100
	con._work_build(null, p, m)
	t.eq(int(m["job_step"]), Construction.HAUL_HAMMER, "holding wood at step 0x11: straight to step 5, 44 cells from the site")
	for _i in range(Construction.HAUL_HAMMER_TURNS):
		con._work_build(null, p, m)
	t.eq(int(m.get("carrying", 0)), 0, "after the 8-turn step 5 the load is in")
	t.eq(int(p["wood"]), 200, "...into a plan still in its site phase (full-cost clamp)")
	t.eq(Vector2i(int(m["gx"]), int(m["gy"])), Vector2i(20, 90), "...and he never walked")


# THE HUT UPGRADE HAS NO EMPTY TURN (construction.md 5.4). FUN_004050c0 creates
# the new building (0x4051f8) in the call that deletes the old (FUN_004edcf0),
# gives it a state-2 plan (FUN_00498140, 0x4982a1) and FUN_004ba2c0(+100)
# (0x405269): the new shell is drawn at stage 1 that same turn. Ours used to
# start a SITE-phase plan whose shell rose only after the crew's flatten and
# stand-clear, so the site was empty for a second or two (play-test report).
func _upgrade_no_gap(t) -> void:
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	var m = load("res://Main.gd").new()
	m.world = PopWorld.new()
	m.flat_world = true
	m.buildings = b
	m.construction = con
	var root := Node3D.new()
	t.root.add_child(root)
	m.buildings_root = root
	var old := Node3D.new()
	root.add_child(old)
	old.add_child(MeshInstance3D.new())
	var oid: int = old.get_instance_id()
	b.register(oid, "obj145", 40, 40, 0, 1, 0)
	m._upgrade_hut({"id": oid, "into": 2, "gx": 40, "gy": 40, "owner": 0,
		"angle": 0, "subtype": 1, "start_wood": 100})
	t.check(old.is_queued_for_deletion(), "the old hut is deleted on the upgrade turn")
	t.eq(con.plans.size(), 1, "one plan for the new hut")
	var pid: int = con.plans.keys()[0]
	var p: Dictionary = con.plans[pid]
	t.eq(int(p["state"]), Construction.STATE_BUILD, "FUN_00498140: the plan is in state 2, no site phase")
	t.check(int(p["building"]) >= 0 and b.items.has(int(p["building"])),
		"the new BUILDING exists the same turn (0x4051f8)")
	t.eq(int(p["stage"]), 1, "FUN_004ba2c0(+100) on 300: stage (4*100-1)/299 = 1")
	t.eq(int(p["wood"]), 100, "s[+0x96] = 0, then +100")
	var site = m._site_nodes.get(pid, null)
	var drawn := 0
	if site != null:
		for ch in (site as Node3D).get_children():
			if not ch.is_queued_for_deletion():
				drawn += 1
	t.check(drawn > 0, "...and the new shell has a drawable model THIS turn (no empty site)")
	root.queue_free()
	m.free()


class FakeTerritory extends RefCounted:
	var territory := PackedByteArray()


# WP04-07: the wood list's route report ORs the territory byte cell[+0xf] >> 4
# (FUN_00422df0); its writer is the base-territory stamp FUN_004f6c20/0x4f6cc0
# (GameAISim.territory). A route over a living enemy's ground is class 2.
func _territory_crossed(t) -> void:
	const RP = preload("res://sim/RoutePlanner.gd")
	const WLW = preload("res://sim/WoodListWorld.gd")
	var ai := FakeTerritory.new()
	ai.territory.resize(128 * 128)
	var reader: Callable = WLW.territory_reader(ai)
	ai.territory[20 * 128 + 12] = 0x10 << 2          # tribe 2's base covers cell (12, 20)
	t.eq(int(reader.call(24, 40)), 4, "half-cell (24,40) -> cell (12,20): tribe 2's bit, read LIVE")
	t.eq(int(reader.call(26, 40)), 0, "the next cell: nobody's")
	var rp = RP.new()
	rp.last_result = RP.R_REACHED
	rp.last_from = Vector2i(20, 40)
	rp.route = [Vector2i(30, 40)]
	var everyone := func(_t: int) -> bool: return true
	var rep: Dictionary = rp.report(reader, everyone, 0)
	t.eq(int(rep["crossed"]), 4, "the route through (12,20) crosses tribe 2's territory")
	t.eq(int(rep["class"]), 2, "...class 2: the block is excluded (enemy ground)")
	var gone := func(tt: int) -> bool: return tt != 2
	t.eq(int(rp.report(reader, gone, 0)["class"]), 0, "an eliminated tribe's ground is masked off (FUN_00419480): class 0")
	t.eq(int(rp.report(reader, everyone, 2)["class"]), 0, "a tribe's own ground is not enemy ground")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("WoodListWorld.territory_reader(ai_sim)") and src.contains("planner.report(terr, live,"),
		"Main's wood-list route hands the report the live territory and in-play mask")


# WP04-11: FUN_004a8440 refuses a cell holding a thing 10/0x10 - a Guard Post
# fire - outside multiplayer (0x4a8565..0x4a8572).
func _regrow_post_fire(t) -> void:
	var r := _rig()
	var con = r["con"]
	var w = t._spell_flat_world(400)
	var c := Vector2i(50, 50)
	t.eq(con.regrow_spot(c, w, null), c, "ring 0: the stump's own cell")
	con.post_fire_at = func(q: Vector2i) -> bool: return q == c
	var got: Vector2i = con.regrow_spot(c, w, null)
	t.check(got != c and got.x >= 0, "a Guard Post fire on it: the next ring cell instead")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("construction.post_fire_at = func"), "Main wires the Guard Post fires in")


# WP04-17: the wood list's budgets, read at all three sites that derive them
# (alloc 0x493694, release 0x493820, reset 0x493a50 - identical code): R1 = 1,
# B1 = 2 always; U < 300: R2 3, B2 1; >= 300 (0x12c): R2 1, B2 1; >= 500
# (0x1f4): R2 1, B2 2; >= 1000 (0x3e8): R2 1, B2 3 (`mov [0x93a788], ecx` with
# ecx = 3). Signed `jl` compares. No fixture session reaches U = 1000, so this
# table is the only thing holding that row.
func _wl_budgets(t) -> void:
	const WL = preload("res://sim/WoodList.gd")
	var wl = WL.new(null)
	var rows := [[0, 3, 1], [299, 3, 1], [300, 1, 1], [499, 1, 1], [500, 1, 2],
		[999, 1, 2], [1000, 1, 3], [1500, 1, 3]]
	for row in rows:
		wl.U = int(row[0])
		wl._budgets()
		t.eq([wl.R1, wl.R2, wl.B1, wl.B2], [1, int(row[1]), 2, int(row[2])],
			"U = " + str(row[0]) + ": [R1, R2, B1, B2]")


# WP04-19: the cancel gesture (check 0x4ff2d0) and its executor (0x43eb50)
# both resolve `cell+8 & 0x3ff` on a cell with flag 0x400 - the id placement
# mode 2 stamps on the MARKER cells, cleared by mode 4 at the state-2 enter -
# so the subject is always the plan, and only while it is in site preparation.
func _cancel_cells(t) -> void:
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	var pid: int = con.place(1, 60, 60, 0, 0, b, "obj145")
	var p: Dictionary = con.plans[pid]
	var marks: Array = b.marker_offsets("obj145", 0)
	t.check(marks.size() > 0 and marks.size() < (p["cells"] as Array).size(),
		"the dwelling's marker (bit 0x01) is smaller than its footprint")
	var on := Vector2i(60 + int(marks[0][0]), 60 + int(marks[0][1]))
	t.check(con.plan_flags_cell(pid, on, b), "a marker cell carries the plan's 0x400")
	var outer := Vector2i(-1, -1)
	for c in p["cells"]:
		var hit := false
		for m in marks:
			if Vector2i(60 + int(m[0]), 60 + int(m[1])) == c:
				hit = true
		if not hit:
			outer = c
			break
	t.check(outer.x >= 0 and not con.plan_flags_cell(pid, outer, b),
		"a footprint cell outside the marker does not (mode 2 stamps bit-0x01 cells only, 0x4b957b)")
	p["state"] = Construction.STATE_BUILD
	p["building"] = 7
	t.check(not con.plan_flags_cell(pid, on, b), "after the shell (mode 4 at the state-2 enter) it is gone")
	var up: int = con.place(2, 80, 80, 0, 0, b, "obj145")
	con.upgrade_shell(up)
	t.check(not con.plan_flags_cell(up, Vector2i(80, 80), b), "an upgrade's plan (FUN_00498140) never had it")


# WP04-21: +0x2e is seeded from the TYPE's counter byte [0x96eac1 + 5], read
# then advanced (0x4eda23..0x4eda35), shared by every scenery thing; the thing
# loop increments +0x2e BEFORE the think (0x4ec8b3), so the growth test reads
# the incremented value.
func _scenery_phase(t) -> void:
	const WP = preload("res://sim/WoodPiles.gd")
	var r := _rig()
	var con = r["con"]
	con.add_tree(10, 10)
	con.add_plant(11, 10)
	var piles = WP.new()
	piles.phase_tick = con.scenery_phase
	piles.create(12 * 512 + 256, 10 * 512 + 256)
	con.add_tree(13, 10)
	t.eq(int(con.tree_phase[Vector2i(10, 10)]), 0, "the first scenery thing of the level: +0x2e = 0")
	t.eq(int(con.tree_phase[Vector2i(13, 10)]), 3, "a tree after a plant and a PILE: 3 (one counter for type 5)")
	con.trees[Vector2i(10, 10)] = 200
	con.tree_phase[Vector2i(10, 10)] = 15
	con._tree_grow_turn()
	t.eq(int(con.trees[Vector2i(10, 10)]), 202, "counter 15: incremented to 16 BEFORE the think, so it grows this turn")


# WP04-08: the plan's DOOR (FUN_004b9fc0) and FRONT (FUN_004ba130) points:
# corner ((plan[+0x68] & 0xfe) << 8) + s8 rec[+6|+4] * 64. For the small hut
# at facing 0 anchored on (40,40): door (40,39) + (256,384), front (40,40) +
# (256,320) - the front point is ON the building.
func _plan_points(t) -> void:
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	con._buildings = b
	var pid: int = con.place(1, 40, 40, 0, 0, b, "obj145")
	var pts: Array = con.plan_points(con.plans[pid])
	# obj145 at facing 0 is SHAPES 39: origin (4, 4), sides (17, 28, 20, 6).
	t.eq(pts[0], Vector2i(38 * 512 + 20 * 64, 38 * 512 + 6 * 64), "door point (FUN_004b9fc0): (40,38), the gutter row outside the marker")
	t.eq(pts[1], Vector2i(38 * 512 + 17 * 64, 38 * 512 + 28 * 64), "front point (FUN_004ba130): (40,41), on the marker")
	# With an even origin the plan's corner is the building's anchor - origin,
	# so the building twins FUN_004044b0 / FUN_00404420 (Buildings.side_markers,
	# decoded separately for the eject) must give the same two points.
	var sm: Array = b.side_markers({"model": "obj145", "gx": 40, "gy": 40, "angle": 0})
	t.eq([pts[0], pts[1]], [sm[0], sm[1]], "...the same points as the building's own (side_markers)")


# WP04-14: FUN_004a8ce0 - a pile on a cell whose +y neighbour carries the plan
# whose door point lies in the pile's cell is pushed 0xc8 toward it.
func _pile_nudge(t) -> void:
	const WP = preload("res://sim/WoodPiles.gd")
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	con._buildings = b
	con.place(1, 40, 40, 0, 0, b, "obj145")
	var piles = WP.new()
	piles.rand = func() -> int: return 0x20            # jitter 0x20 - 0x20 = 0
	piles.door_at = func(c: Vector2i): return con.door_of_cell(c, b)
	var pl: Dictionary = piles.create(40 * 512 + 256, 38 * 512 + 256)
	t.eq(Vector2i(int(pl["x"]), int(pl["y"])), Vector2i(40 * 512 + 256, 38 * 512 + 256 + 0xc8),
		"the door-cell pile sits 200 units toward the hut, between the door point and the wall")
	var far: Dictionary = piles.create(20 * 512 + 256, 20 * 512 + 256)
	t.eq(Vector2i(int(far["x"]), int(far["y"])), Vector2i(20 * 512 + 256, 20 * 512 + 256),
		"no building's door in its cell: no nudge")


# level1_hut_race.md 13.3: the mover runs at the top of the person think
# (0x4d32d6), so a job step's entry is moved on the NEXT think; and command 6's
# start raises the arrival clamp (0x432e04), which jobs 2/7/9 never clear.
func _crew_mover_first(t) -> void:
	const People = preload("res://sim/People.gd")
	const Person = preload("res://sim/Person.gd")
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	con.speed_base = {2: 70}
	var w = t._spell_flat_world(400)
	var ppl = People.new()
	ppl._world = w
	ppl.mover.buildings = b
	var pid: int = con.place(1, 64, 64, 0, 0, b, "obj145")
	var p: Dictionary = con.get_plan(pid)
	p["pad"] = 400
	p["pad_set"] = true
	p["state"] = Construction.STATE_BUILD
	p["wood"] = 100
	var holder := Node3D.new()
	var bid: int = holder.get_instance_id()
	b.register(bid, "obj145", 64, 64, 0, 1, 0)
	b.items[bid]["state"] = Buildings.STATE_UNDER_CONSTRUCTION
	con.attach_building(pid, bid)
	con._buildings = b
	con._world = w
	con._people = ppl
	var m: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 64, 58)
	con.join(pid, m)
	t.check(bool(m.get("c6_arrive", false)), "the command start raises the arrival clamp (0x432e04)")
	# A hauler standing still, put on job 7: the entry turn does not move him.
	m["job"] = Construction.JOB_BUILD
	m["rejob"] = true
	m["speed"] = 0
	WalkCast.go_free(ppl, m)
	var at := Vector2i(int(m["px"]), int(m["py"]))
	m["phase"] = 2
	con._work_build(w, p, m)
	t.eq(Vector2i(int(m["px"]), int(m["py"])), at,
		"job 7's entry sets the walk but the mover already ran this think: he has not moved")
	t.check(int(m.get("speed", 0)) > 0, "...the entry rolled his speed")
	m["phase"] = 3
	m["jt"] = int(m.get("jt", 0)) + 1
	con._work_build(w, p, m)
	t.check(Vector2i(int(m["px"]), int(m["py"])) != at, "...and moves on the next think")
	t.check((int(m["flags"]) & PersonMoverO.F_ARRIVE) != 0, "...with the arrival clamp on (point mode)")
	con._release(m)
	t.check(not m.has("c6_arrive"), "leaving the crew drops it")
	holder.free()


# The shell's own turn (decodes/ai_build_order.md 4.13): the engine creates the
# building (0x4b8a59) before it hands the crew to job 2 (0x4b8ab3), so a man off
# the footprint re-enters on 0x36, the walk to the door. Ours raises the
# building from the "shell" event after the pass, so the plan's state decides.
func _crew_shell_turn(t) -> void:
	const People = preload("res://sim/People.gd")
	const Person = preload("res://sim/Person.gd")
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	con.speed_base = {2: 70}
	var w = t._spell_flat_world(400)
	var ppl = People.new()
	ppl._world = w
	ppl.mover.buildings = b
	var pid: int = con.place(1, 64, 64, 0, 0, b, "obj145")
	var p: Dictionary = con.get_plan(pid)
	p["pad"] = 400
	p["pad_set"] = true
	con._buildings = b
	con._world = w
	con._people = ppl
	for state in [Construction.STATE_BUILD, Construction.STATE_SITE]:
		p["state"] = state
		var m: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 64, 59)
		con.join(pid, m)
		m["job"] = Construction.JOB_IDLE
		m["job_step"] = 0x15
		m["rejob"] = true
		con._work_idle(w, p, m)
		var want: int = Construction.IDLE_DOOR_FAR if state == Construction.STATE_BUILD else Construction.IDLE_MILL
		t.check(int(p.get("building", -1)) < 0 and int(m.get("job_step", 0)) == want,
			"job 2 entry with the building not yet raised, plan state %d: step 0x%x (got 0x%x)" % [state, want, int(m.get("job_step", 0))])


# WP04-08 / WP04-27: job 2 walks door -> front -> a point typerec[+0x22] from
# the front point and hammers there, ON his own shell (pass bit 1), facing the
# engine's low-byte angle; job 7 delivers from the front point.
func _crew_on_the_frame(t) -> void:
	const People = preload("res://sim/People.gd")
	const Person = preload("res://sim/Person.gd")
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	con.speed_base = {2: 70}
	var w = t._spell_flat_world(400)
	var ppl = People.new()
	ppl._world = w
	ppl.mover.buildings = b
	var pid: int = con.place(1, 64, 64, 0, 0, b, "obj145")
	var p: Dictionary = con.get_plan(pid)
	p["pad"] = 400
	p["pad_set"] = true
	p["state"] = Construction.STATE_BUILD
	p["wood"] = 100
	var holder := Node3D.new()
	var bid: int = holder.get_instance_id()
	b.register(bid, "obj145", 64, 64, 0, 1, 0)
	b.items[bid]["state"] = Buildings.STATE_UNDER_CONSTRUCTION
	con.attach_building(pid, bid)
	con._buildings = b
	var pts: Array = con.plan_points(p)
	var front: Vector2i = pts[1]
	var m: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 64, 59)
	con.join(pid, m)
	m["job"] = Construction.JOB_IDLE
	m["rejob"] = true
	var steps := {}
	var hammer_at = null
	var hammer_face := -1
	for _t in range(600):
		m["phase"] = (int(m["phase"]) + 1) & 0xff
		con.events.clear()
		con._world = w
		con._people = ppl
		con._work_idle(w, p, m)
		m["jt"] = int(m.get("jt", 0)) + 1
		steps[int(m.get("job_step", 0))] = true
		if int(m.get("job_step", 0)) == Construction.IDLE_WORK and hammer_at == null:
			hammer_at = Vector2i(int(m["px"]), int(m["py"]))
		elif hammer_at != null and hammer_face < 0 and not bool(m.get("job_entry", true)) \
				and int(m.get("job_step", 0)) == Construction.IDLE_WORK:
			hammer_face = int(m.get("facing", 0))   # the stroke's entry has run
	t.check(steps.has(Construction.IDLE_DOOR_FAR) and steps.has(Construction.IDLE_DOOR)
		and steps.has(Construction.IDLE_FRONT), "off the footprint with the shell up: 0x36 -> 1 -> 3 (door, door, front)")
	t.check(hammer_at != null, "...and he reaches step 4, the stroke")
	if hammer_at != null:
		var rr: int = b.types.mill_radius(1) + Construction.BOX_NEAR
		t.check(absi(int(hammer_at.x) - front.x) <= rr and absi(int(hammer_at.y) - front.y) <= rr,
			"he strokes within typerec[+0x22] + 0x70 of the FRONT point (on the frame), at " + str(hammer_at))
		# Read on the stroke's first turn: the mover runs ahead of the job every
		# think (0x4d32d6) and re-steers at the walk's point one turn in four, so
		# later turns may have turned him again.
		t.check(hammer_face >= 0 and hammer_face < 0x100, "the engine keeps the low byte of the facing (0x495aad)")
	t.check(bool(m.get("wc_free", false)), "job 2 walks on engine positions")
	holder.free()


# WP04-28: job 8 step 8 (a carrier or the shaman): `z += 0x30` for one turn,
# grounded again by step 9.
func _flatten_hop(t) -> void:
	const People = preload("res://sim/People.gd")
	const Person = preload("res://sim/Person.gd")
	var r := _rig()
	var b = r["b"]
	var con = r["con"]
	con.speed_base = {2: 70}
	var w = t._spell_flat_world(400)
	w.set_alt(65, 65, 600)
	var ppl = People.new()
	ppl._world = w
	var pid: int = con.place(1, 64, 64, 0, 0, b, "obj145")
	var p: Dictionary = con.get_plan(pid)
	p["pad"] = 400
	p["pad_set"] = true
	var m: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 64, 63)
	con.join(pid, m)
	m["carrying"] = 100
	m["job"] = Construction.JOB_FLATTEN
	m["job_step"] = 0
	m["rejob"] = true
	var hops := 0
	var run := 0
	var longest := 0
	for _t in range(800):
		m["phase"] = (int(m["phase"]) + 1) & 0xff
		con.turn(w, ppl, b)
		if int(m.get("hop_z", 0)) == Construction.FL_HOP_Z:
			run += 1
			if run == 1:
				hops += 1
			longest = maxi(longest, run)
		else:
			run = 0
		if int(m["job"]) != Construction.JOB_FLATTEN:
			break
	t.check(hops >= 1, "a carrier flattener hops (step 8) between stomps: " + str(hops))
	t.eq(longest, 1, "...each hop lasts one turn (step 9 grounds him)")


# WP04-22: a plant's deletion reaches its node through on_plant_gone - from the
# bite (eat_plant) and now from the tornado's scenery case (s <= 8: deleted).
func _tornado_plant(t) -> void:
	const Tornado = preload("res://sim/Tornado.gd")
	var r := _rig()
	var con = r["con"]
	con.add_plant(30, 30, 7)
	var gone: Array = []
	con.on_plant_gone = func(c: Vector2i) -> void: gone.append(c)
	var tw = Tornado.new()
	tw.construction = con
	tw._scan({"id": 1, "owner": 0, "x": 30 * 512, "y": 30 * 512, "z": 0}, Vector2i(30, 30))
	t.check(not con.plants.has(Vector2i(30, 30)), "a tornado on a plant's cell deletes it (0x50f923 case s <= 8)")
	t.eq(gone, [Vector2i(30, 30)], "...and Main is told, so the sprite goes too")


# WP04-24: FUN_004d9b50 walks the LIVE list from its head (0x4d9b61), newest
# first; with two plans short of crew the newer one gets the tower occupant.
func _tower_plan_order(t) -> void:
	const TO = preload("res://sim/TowerOccupant.gd")
	var r := _rig()
	var plans := [{"id": 7, "owner": 1, "subtype": 1, "crew": 0},
		{"id": 3, "owner": 1, "subtype": 1, "crew": 0}]       # newest first
	t.eq(TO.pick_plan({"subtype": 2, "owner": 1}, plans, r["b"].types), 7,
		"the first in the live list's order - the newest plan")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var i := src.find("FUN_004d9b50 walks the LIVE list")
	t.check(i > 0 and src.find("ids.reverse()", i) > i and src.find("ids.reverse()", i) < i + 400,
		"Main hands pick_plan the plans newest first")


# WP04-18: a building's own wood-list slot (the hut's upgrade fetch, &b+0x66) is
# released by its state-2 enter (0x404b0c) - a repaired building going back to
# operating - not only by expiry.
func _hut_slot_release(t) -> void:
	var r := _rig()
	var con = r["con"]
	var b := {"wl_key": 0x2040}
	var ar: Array = con.wood_list.alloc(0xff, 0x2040, 0, 0)
	b["wl_slot"] = int(ar[0])
	var live0: int = con.wood_list.live
	t.check(live0 >= 1 and int(b["wl_slot"]) != 0xff, "the hut holds a live slot")
	con.wl_release_building(b)
	t.eq(int(b["wl_slot"]), 0xff, "released (FUN_00493770 on &b+0x66)")
	t.eq(con.wood_list.live, live0 - 1, "...and the cache has one slot fewer")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("construction.wl_release_building(cb)"), "Main releases it on the repair's state-2 enter")


# WP04-15: a pile on land stays in state 4, so the tornado's scenery case links
# it (+0x91) and its think carries it up the spiral and throws it.
func _tornado_pile(t) -> void:
	const WP = preload("res://sim/WoodPiles.gd")
	const Tornado = preload("res://sim/Tornado.gd")
	var w = t._spell_flat_world(400)
	var piles = WP.new()
	piles.world = w
	piles.rand = func() -> int: return 0x20
	var pl: Dictionary = piles.create(40 * 512 + 256, 40 * 512 + 256)
	var tw = Tornado.new()
	tw.world = w
	tw.piles = piles
	var tor := {"id": 9, "owner": 0, "x": 40 * 512 + 256, "y": 40 * 512 + 256, "z": 400}
	piles.tornado_find = func(tid: int) -> Dictionary: return tor if tid == 9 else {}
	tw._scan(tor, Vector2i(40, 40))
	t.check(pl.get("fl", null) is Dictionary and int(pl.get("link", -1)) == 9,
		"the scenery case links the pile to the tornado (+0x91)")
	var max_z := 0
	var landed := false
	for _i in range(80):
		piles.turn()
		piles.take_events()
		if pl.get("fl", null) is Dictionary:
			max_z = maxi(max_z, int(pl["fl"]["z"]))
		elif _i > 0:
			landed = true
			break
	t.check(max_z > 600, "it rides the spiral up (max z " + str(max_z) + ")")
	t.check(landed, "...is thrown and lands")
	var moved := maxi(absi(int(pl["x"]) - (40 * 512 + 256)), absi(int(pl["y"]) - (40 * 512 + 256)))
	t.check(moved > 512, "...somewhere else (" + str(moved) + " units away)")
	t.check(piles.piles.has(int(pl["id"])), "on land it is still a pile (state 4)")


# P2: a crew route with a boat on it runs FUN_004eadc0's boarding arms
# (waypoint_step.md 6): at the land waypoint before the boat waypoint he looks
# ahead, boards on arrival (Main's finders), is aboard while the boat carries
# him (the job waits), and on landing steers at the waypoint the disembark
# left (path_i).
func _crew_boards_boat(t) -> void:
	const People = preload("res://sim/People.gd")
	const Person = preload("res://sim/Person.gd")
	var r := _rig()
	var con = r["con"]
	con.speed_base = {2: 70}
	var w = t._spell_flat_world(400)
	var ppl = People.new()
	ppl._world = w
	con._world = w
	con._people = ppl
	var m: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	con._fw(m, Vector2i(40 * 512 + 256, 50 * 512 + 256))
	var boat := {"id": 7}
	var asked: Array = []
	con.route_find = func(kind: int, cell: Vector2i, _u) -> Variant:
		asked.append([kind, cell])
		return boat
	con.route_board = func(V, u) -> bool:
		u["veh"] = int(V["id"])
		u["held"] = int(V["id"])
		return true
	con.route_check = func(_u) -> bool: return true
	m["path"] = [Vector2i(40, 41), Vector2i(40, 42), Vector2i(40, 48)]
	m["path_flags"] = [0, 1, 0]
	m["path_i"] = 0
	m["route_flags"] = 0
	m["dest"] = Vector2i(40 * 512 + 256, 41 * 512 + 256)
	var boarded := false
	for _i in range(200):
		m["phase"] = (int(m["phase"]) + 1) & 0xff
		con._mover_turn(m)
		if con.events.any(func(e): return String(e.get("kind", "")) == "crew_boarded"):
			boarded = true
			break
	t.check(boarded, "P2: a crew route with a boat waypoint boards (crew_boarded)")
	t.check(not asked.is_empty() and int(asked[0][0]) == 2 and asked[0][1] == Vector2i(40, 42),
		"P2: ...asking the kind-2 finder at the boat waypoint (look-ahead from the land one)")
	t.check(con._knocked(m), "P2: aboard, the job waits (Construction.aboard)")
	# The landing: the vehicle lets him go with path_i on the next waypoint.
	m.erase("veh")
	m["held"] = 0
	m["path_i"] = 2
	m["phase"] = (int(m["phase"]) + 1) & 0xff
	con._mover_turn(m)
	t.eq(m.get("dest"), Vector2i(40 * 512 + 256, 48 * 512 + 256),
		"P2: landed, he steers at the waypoint the disembark left")


# WP01-09: a crew walk handed a route (Main._reroute_request) steps its
# waypoints (FUN_004eadc0) while the job's goal stays `ew_goal`.
func _crew_follows_route(t) -> void:
	const People = preload("res://sim/People.gd")
	const Person = preload("res://sim/Person.gd")
	var r := _rig()
	var con = r["con"]
	con.speed_base = {2: 70}
	var w = t._spell_flat_world(400)
	var ppl = People.new()
	ppl._world = w
	con._world = w
	con._people = ppl
	var m: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var goal := Vector2i(46 * 512 + 256, 40 * 512 + 256)
	con._fw(m, goal)
	# A dog-leg route: up to (40,43), across to (46,43), down to the goal.
	m["path"] = [Vector2i(40, 43), Vector2i(46, 43), Vector2i(46, 40)]
	m["path_i"] = 0
	m["dest"] = Vector2i(40 * 512 + 256, 43 * 512 + 256)
	var max_y := 0
	for _i in range(400):
		m["phase"] = (int(m["phase"]) + 1) & 0xff
		con._mover_turn(m)
		max_y = maxi(max_y, int(m["py"]))
		if con._box(m, goal, Construction.BOX_NEAR):
			break
	t.check(max_y > 42 * 512, "he went round by the route's waypoints (max y " + str(max_y >> 9) + ")")
	t.check(con._box(m, goal, Construction.BOX_NEAR), "...and reached the job's goal")
	t.eq((m.get("path", []) as Array).size(), 0, "...the route released at its end (0x4eb277)")
