extends RefCounted
#
# Damaged ground and building placement (docs/engine/decodes/damaged_ground.md).
# The engine's rule, held to D3DPopTB.exe by the oracles `place_damaged`
# (FUN_004b9a20) and `plan_recheck` (FUN_004b8470's head) in
# test_engine_oracle; these are the staged checks over the LIVE game's pieces
# (World's burn byte, PlacementLive, Construction) that the oracles cannot see.
# run_tests.gd's test_damaged_ground hands itself in as `t`.

const PopWorld = preload("res://sim/World.gd")
const Placement = preload("res://sim/Placement.gd")
const PLive = preload("res://sim/PlacementLive.gd")
const Buildings = preload("res://sim/Buildings.gd")
const Construction = preload("res://sim/Construction.gd")

const GX := 41
const GY := 74
const HUT := "obj180"


# The range rule is not under test: every site counts as connected.
class Connected extends "res://sim/Placement.gd":
	func connected(_owner: int, _sub: int, _gx: int, _gy: int, _marker: Array) -> bool:
		return true


func run(t) -> void:
	print("\n[damaged ground]")
	var rig := _rig(null)
	if rig.is_empty():
		t.skipped += 1
		print("  SKIP: no footprints.json")
		return
	_both_players(t, rig)
	_outer_ring(t, rig)
	_cools(t, rig)
	_plan_recheck(t, rig)
	_wiring(t)


func _rig(c) -> Dictionary:
	var w := PopWorld.new()
	for y in range(GY - 8, GY + 9):
		for x in range(GX - 8, GX + 9):
			w.set_alt(x, y, 300)
	var b = Buildings.new(c)
	if b.marker_offsets(HUT, 0).is_empty():
		return {}
	var co = Construction.new(c, b.types)
	b.construction = co
	var pr = PLive.new()
	pr.world = w
	pr.buildings = b
	pr.construction = co
	var pl = Connected.new(pr, c)
	return {"w": w, "b": b, "co": co, "pr": pr, "pl": pl}


func _eval(rig: Dictionary, owner: int, gx := GX, gy := GY) -> Dictionary:
	var shape: Dictionary = rig["b"].placement_shape(HUT, 0)
	return rig["pl"].evaluate(owner, owner != 0, 1, gx, gy, shape, null, false)


func _clear(rig: Dictionary) -> void:
	var w = rig["w"]
	for y in range(GY - 8, GY + 9):
		for x in range(GX - 8, GX + 9):
			w.set_burn(x, y, 0)


# One marker cell scorched: refused for the human AND the computer player,
# with the Damaged Land bit (message 0x248). Rule b runs before the routine
# reads its `computer` argument (0x44eeff vs 0x44ef14).
func _both_players(t, rig: Dictionary) -> void:
	_clear(rig)
	t.check(bool(_eval(rig, 0)["ok"]), "clean flat ground: the human may place a hut")
	t.check(bool(_eval(rig, 2)["ok"]), "...and so may a computer player")
	rig["w"].set_burn(GX + 1, GY + 1, Buildings.SCORCH_BYTE)   # a marker corner
	var hu := _eval(rig, 0)
	var ai := _eval(rig, 2)
	t.check(not bool(hu["ok"]), "a scorched marker cell refuses the human's hut")
	t.check(not bool(ai["ok"]), "...and the computer player's: the rule applies to all")
	t.eq(int(ai["why_bits"]), Placement.WHY_FLAG, "the computer's refusal is Damaged Land (0x8000000)")
	t.eq(Placement.refusal_message(int(hu["why_bits"]), 5), 0x248, "the human's reads 'Can't Build, Damaged Land'")


# The recorded case (levl2002, 2026-11-09): hut (44,74) burnt down, its 4x4
# footprint (43..46, 73..76) scorched; a computer plan at (41,74) has its 3x3
# marker on 40..42 and only its footprint's outer column (x = 43) on the
# scorch. FUN_004b9a20 tests the marker alone, so the site is LEGAL - for the
# human too.
func _outer_ring(t, rig: Dictionary) -> void:
	_clear(rig)
	var w = rig["w"]
	for y in range(73, 77):
		for x in range(43, 47):
			w.set_burn(x, y, Buildings.SCORCH_BYTE)
	t.check(bool(_eval(rig, 2)["ok"]), "outer column on the scorch, marker clean: legal for the computer")
	t.check(bool(_eval(rig, 0)["ok"]), "...and for the human, at the same anchor")
	t.check(not bool(_eval(rig, 2, 42, 74)["ok"]), "one cell east (marker reaches x = 43): refused")
	t.eq(int(rig["pr"].cell_flags(43, 74)) & rig["pr"].FLAG_DAMAGED, rig["pr"].FLAG_DAMAGED,
		"the hovered outer cell still reads damaged (the tooltip is right about that cell)")


# Damaged until the scar cools: DME_RESTORE_TIME turns, then 2 per 16 turns
# down to 0x5c, where FUN_00450b30 clears the flag (0x450bb7) - and the site
# opens again.
func _cools(t, rig: Dictionary) -> void:
	_clear(rig)
	var w = rig["w"]
	w.scars.clear()
	w.dme_restore_time = 32
	var cells := [Vector2i(GX, GY)]
	w.set_burn(GX, GY, Buildings.SCORCH_BYTE)
	w.scorch_cells(cells)
	var opened := -1
	for turn in range(1, 1000):
		w.decay_turn()
		if opened < 0 and bool(_eval(rig, 2)["ok"]):
			opened = turn
			break
	# phase 1 ends on the 16-turn tick where age >= 32 (turn 32); then 18
	# cooling steps 0x7f -> 0x5c, one each 16 turns: the last at turn 32 + 18*16.
	t.eq(opened, 32 + 18 * 16, "the hut site reopens on the tick the scorch cools to 0x5c")
	w.dme_restore_time = PopWorld.DME_RESTORE_TIME


# FUN_004b8470's head: a placed plan re-checks its marker when the ground near
# it moves, and is abandoned if a cell now refuses. A scorch alone moves no
# ground, so a plan scorched after placement stands until the next land edit.
func _plan_recheck(t, rig: Dictionary) -> void:
	_clear(rig)
	var w = rig["w"]
	var co = rig["co"]
	var b = rig["b"]
	var pr = rig["pr"]
	var pl = rig["pl"]
	t.check(Construction.PLAN_RECHECK_DEFAULT,
		"the plan re-check is live in play (damaged_ground.md §7)")
	co.recheck_enabled = true
	co.recheck = func(p: Dictionary) -> int:
		var shape: Dictionary = b.placement_shape(String(p["model"]), int(p["angle"]))
		return pl.plan_recheck(int(p["owner"]), int(p["owner"]) != 0, int(p["subtype"]),
			int(p["gx"]), int(p["gy"]), shape, 0x40000000 + int(p["id"]))
	var pid: int = co.place(1, GX, GY, 0, 2, b, HUT)
	t.eq(pl.plan_recheck(2, true, 1, GX, GY, b.placement_shape(HUT, 0), 0x40000000 + pid), 0,
		"a fresh plan passes its own re-check (its own id on its marker is ignored)")
	w.set_burn(GX - 1, GY, Buildings.SCORCH_BYTE)          # a marker cell, after placement
	co.turn(w)
	t.check(co.plans.has(pid), "scorched after placement, no ground moved: the plan stands")
	b.notify(1, GX + 12, GY, 1)                            # far away
	t.check(not bool(co.plans.get(pid, {}).get("moved", false)), "a land edit 12 cells off does not flag it")
	# FUN_0044f2f0 flags the id on (x, y), (x, y-1), (x-1, y-1), (x-1, y) of
	# each block cell: a one-cell block just WEST of the marker (x = 39) names
	# 38..39 and misses it; one just south-east (43, 76) names (42, 75), a
	# marker corner.
	b.notify(1, GX - 2, GY, 0)
	t.check(not bool(co.plans.get(pid, {}).get("moved", false)), "a one-cell edit just west of the marker: not flagged")
	b.notify(1, GX + 2, GY + 2, 0)
	t.check(bool(co.plans.get(pid, {}).get("moved", false)),
		"one just south-east, whose corner set holds a marker cell: flagged (bit 4)")
	co.turn(w)
	t.check(not co.plans.has(pid), "...and its next think abandons it: the marker cell is damaged")
	# The computer's and the human's plans alike; a clean marker survives.
	_clear(rig)
	var hid: int = co.place(1, GX, GY, 0, 0, b, HUT)
	b.notify(1, GX, GY, 2)
	co.turn(w)
	t.check(co.plans.has(hid), "a re-check over clean ground keeps the plan")
	t.check(co.plans.has(hid) and not bool(co.plans[hid].get("moved", false)), "...and clears the bit")
	w.set_burn(GX, GY, Buildings.SCORCH_BYTE)
	b.notify(1, GX, GY, 0)
	co.turn(w)
	t.check(not co.plans.has(hid), "the human's plan is abandoned the same way")
	_own_stomp(t, rig)


# 0x4974c3: the crew's own stomp flags its plan through FUN_0044f2f0 and the
# stomper clears the bit straight away, so levelling a footprint never re-checks
# it - even when the levelling has made the ring round it too steep for the
# computer player's 3x3 relief test. A NEIGHBOUR's stomp does flag it.
func _own_stomp(t, rig: Dictionary) -> void:
	_clear(rig)
	var w = rig["w"]
	var co = rig["co"]
	var b = rig["b"]
	var pl = rig["pl"]
	var pid: int = co.place(1, GX, GY, 0, 2, b, HUT)
	# a cell just off the marker's low side, far below the pad: the ring is
	# now too steep for the computer player's relief rule
	w.set_alt(GX - 2, GY, 0)
	w.set_alt(GX - 2, GY + 1, 0)
	t.check(pl.plan_recheck(2, true, 1, GX, GY, b.placement_shape(HUT, 0), 0x40000000 + pid) != 0,
		"staged: the ring is too steep, so a re-check WOULD abandon the plan")
	co.stomp_notify(pid, GX, GY, b)                     # its own crew stomps
	t.check(not bool(co.plans[pid].get("moved", false)), "its own crew's stomp leaves the bit clear (0x4974c3)")
	co.turn(w)
	t.check(co.plans.has(pid), "...so the plan stands: levelling never re-checks its own plan")
	var other: int = co.place(1, GX + 5, GY, 0, 1, b, HUT)
	co.stomp_notify(other, GX + 3, GY, b)               # a neighbour's crew, next door
	t.check(bool(co.plans[pid].get("moved", false)), "a neighbouring crew's stomp beside the marker flags it")
	t.check(not bool(co.plans[other].get("moved", false)), "...and clears only its own plan's bit")
	co.turn(w)
	t.check(not co.plans.has(pid), "...and the re-check then abandons it: too steep")


func _wiring(t) -> void:
	var main_src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(main_src.contains("return bool(_placement_eval(player, subtype, gx, gy, angle)[\"ok\"])"),
		"the computer player's site search tests sites with the human's evaluate")
	t.check(main_src.contains("_placement.evaluate(player, player != 0, subtype"),
		"...passing computer = (player != 0), which rule b never reads")
	t.check(main_src.contains("construction.recheck = _plan_recheck"),
		"Main wires the plan re-check")
	t.check(main_src.contains("construction.stomp_notify(plan, int(e.gx), int(e.gy), buildings,"),
		"Main's stomp goes through stomp_notify (notify, then clear its own plan's bit)")
	var dredge := FileAccess.get_file_as_string("res://sim/BoatHutRepair.gd")
	t.check(dredge.contains("world.set_burn(c.x, c.y, 0)"),
		"the boat-hut dredge clears damaged land on the cells it reaches (0x515ad9)")
