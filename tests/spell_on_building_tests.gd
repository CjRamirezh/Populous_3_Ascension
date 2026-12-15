extends RefCounted
#
# THE ARMED-SPELL CURSOR OVER A BUILDING, from a SCREEN point through a live
# VCONFIG camera (never a hand-built ray). The engine's cursor (mode 13,
# 0x525049) passes the pointer's point [0x87cae2] to FUN_004c24f0, and
# FUN_0046e250 replaces that point, when a building's model is under the
# pointer, with FUN_00404420's FRONT point: the anchor corner less the SHAPES
# origin (+2/+3) times 0x100 PLUS the record's front offset (+4/+5, signed)
# times 0x40. Ours left the last term out (the oracle fixture's SHAPES record
# had zeros there), so the point sat a cell or two off the real one: spells
# with a short reach refused a hut that the original's cursor accepts.
#
# What the cursor must do over a building, per the bytes: refuse only for the
# off-world pointer, FUN_004c24f0 < 0 (range to THAT point; Land Bridge's water
# class at THAT point) and FUN_004c28a0 != 3. A building under the pointer is
# not a refusal by itself. run_tests.gd's test_spell_cursor_over_building hands
# itself in as `t`.

const Buildings := preload("res://sim/Buildings.gd")
const SpellRange := preload("res://sim/SpellRange.gd")
const GlobeMesh := preload("res://render/GlobeMesh.gd")
const PopWorld := preload("res://sim/World.gd")


func run(t) -> void:
	print("\n[armed-spell cursor over a building: screen point -> live camera]")
	_front_term(t)
	_screen(t)


# The model's point is the engine's FUN_00404420 including the front offset.
func _front_term(t) -> void:
	var b := Buildings.new()
	t.check(b._loaded, "footprints loaded")
	var checked := 0
	var nonzero := 0
	for model in b._models.keys():
		for ang in [0, 0x200, 0x400, 0x600]:
			var bd := {"model": model, "angle": ang, "gx": 40, "gy": 41}
			var rec: Dictionary = b._shape_rec(model, ang)
			if rec.is_empty():
				continue
			var s: Array = rec["sides"]
			var o: Array = rec["org"]
			var want := Vector2i((40 * 512 - int(o[0]) * 256 + int(s[0]) * 64) & 0xffff,
				(41 * 512 - int(o[1]) * 256 + int(s[1]) * 64) & 0xffff)
			t.eq(b.shape_corner_units(bd), want, "%s facing %d: anchor - org*0x100 + front*0x40" % [model, ang >> 9])
			checked += 1
			if int(s[0]) != 0 or int(s[1]) != 0:
				nonzero += 1
	t.check(checked > 100 and nonzero > 50,
		"the front offset is non-zero on most records (%d of %d), so it is not a no-op" % [nonzero, checked])


func _screen(t) -> void:
	var cfg = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/camera.json"))
	var v0: Dictionary = cfg["modes"][1][3]
	var tilt: float = deg_to_rad(float(v0["tilt_deg"]))
	var save := [GlobeMesh.flat, GlobeMesh.origin, GlobeMesh.curve_k, GlobeMesh.region_on]
	GlobeMesh.flat = true
	GlobeMesh.region_on = false
	GlobeMesh.origin = Vector2(64.0, 64.0)
	GlobeMesh.curve_k = 0.0
	var vp := SubViewport.new()
	vp.size = Vector2i(800, 600)
	t.root.add_child(vp)
	var cam := Camera3D.new()
	vp.add_child(cam)
	cam.current = true
	cam.near = t.PICK_NEAR
	cam.far = t.PICK_FAR
	cam.projection = Camera3D.PROJECTION_FRUSTUM
	cam.size = 2.0 * t.PICK_NEAR * 300.0 / float(v0["f_px"])
	cam.frustum_offset = t.PICK_OFFSET
	var fp := Vector3(64.0, 0.0, -64.0)
	var eye := fp + Vector3(0.0, sin(tilt), cos(tilt)) * float(v0["slant_dist"]) / 256.0
	cam.global_transform = Transform3D(Basis.IDENTITY, eye).looking_at(fp, Vector3.UP)

	# A tall own hut (a real model, so its SHAPES record answers) at (64,70).
	var hut := Node3D.new()
	vp.add_child(hut)
	hut.position = Vector3(64.5, 0.0, -70.5)
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(1.0, 3.0, 1.0)
	mi.mesh = bm
	mi.position = Vector3(0.0, 1.5, 0.0)
	hut.add_child(mi)

	var m = load("res://Main.gd").new()
	m.world = PopWorld.new()
	m.camera = cam
	m.constants = load("res://sim/GameConstants.gd").new()
	m.constants.load_file()
	m.buildings = Buildings.new()
	var hid := hut.get_instance_id()
	m.buildings.items[hid] = {"gx": 64, "gy": 70, "owner": 0, "subtype": 1, "model": "obj145",
		"angle": 0, "cells": [Vector2i(64, 70)]}
	var s_roof := cam.unproject_position(hut.global_position + Vector3(0.0, 2.8, 0.5))
	t.check(Rect2(Vector2.ZERO, Vector2(800, 600)).has_point(s_roof), "the roof is on screen (%s)" % s_roof)
	var b = m._building_at_screen(s_roof)
	t.check(b != null and int(b["id"]) == hid, "the roof's faces are the hut (PICK B)")
	var front: Vector2i = m._pointer_target_pos(s_roof)
	t.eq(front, m.buildings.shape_corner_units(m.buildings.items[hid]),
		"the pointer's point over the hut IS FUN_00404420's front point")
	var ground: Vector2 = m._pick_cell(s_roof)
	var gcell := Vector2i(int(ground.x), int(ground.y))
	var fcell := Vector2i((front.x >> 9) & 127, (front.y >> 9) & 127)
	t.check(gcell != fcell, "the ground behind the roof %s is another cell than the front %s"
		% [str(gcell), str(fcell)])

	# --- range: the engine measures to the FRONT point. A shaman placed so the
	# bare ground point is inside her blast reach and the front point outside it
	# is refused over the hut (-2) and allowed over the same ground, exactly as
	# FUN_004c24f0 answers for the two points.
	var gpt: Vector2i = m._ground_point_units(s_roof)
	var base: int = m._spell_range_units("blast")
	var sh := {"kind": "shaman", "owner": 0, "subtype": 7, "flags2": 0, "gx": 10, "gy": 10,
		"fx": 10.0, "fy": 10.0, "px": 0, "py": 0}
	m.units = [sh]
	var dir := Vector2(gpt - front)
	t.check(dir.length() > 400.0, "front and ground points are apart (%d units)" % int(dir.length()))
	dir = dir.normalized()
	# Fix the reach first (it depends on her ground altitude, constant here).
	var reach: int = m._cast_range(sh, base)
	var p := Vector2(gpt) + dir * float(reach) * 0.9
	var pxu := int(round(p.x)) & 0xffff
	var pyu := int(round(p.y)) & 0xffff
	sh["px"] = pxu
	sh["py"] = pyu
	sh["gx"] = pxu >> 9
	sh["gy"] = pyu >> 9
	sh["fx"] = float(sh["gx"]) + 0.0
	sh["fy"] = float(sh["gy"]) + 0.0
	reach = m._cast_range(sh, base)
	var d_ground := SpellRange.distance(pxu, pyu, gpt.x, gpt.y)
	var d_front := SpellRange.distance(pxu, pyu, front.x, front.y)
	t.check(d_ground <= reach and d_front > reach,
		"staging: ground %d <= reach %d < front %d" % [d_ground, reach, d_front])
	m._range_target = front
	t.eq(m._human_cast_check("blast", fcell.x, fcell.y), -2, "over the hut: out of range of the front point (-2)")
	m._range_target = gpt
	t.eq(m._human_cast_check("blast", gcell.x, gcell.y), 1, "over bare ground at the same pixel: allowed")
	m._range_target = Vector2i(-1, -1)

	# --- every engine spell with the shaman close: a building under the pointer
	# is never a refusal. Same cell, same verdict as bare ground.
	var near := front + Vector2i(512, 0)
	sh["px"] = near.x & 0xffff
	sh["py"] = near.y & 0xffff
	sh["gx"] = (near.x >> 9) & 127
	sh["gy"] = (near.y >> 9) & 127
	sh["fx"] = float(sh["gx"])
	sh["fy"] = float(sh["gy"])
	var names: Array = ["blast", "lightning", "tornado", "aod", "armageddon"]
	names.append_array(m.Spells.BOOK.keys())
	names.append_array(m.PersonSpells.BOOK.keys())
	var bad: Array = []
	for nm in names:
		if String(nm) == "landbridge":
			continue                   # the world is all sea here; judged below
		m._range_target = front
		var over: int = m._human_cast_check(String(nm), fcell.x, fcell.y)
		m._range_target = Vector2i(-1, -1)
		# The same cell, no model: the ground point at its centre.
		m._range_target = Vector2i(SpellRange.cell_centre(fcell.x), SpellRange.cell_centre(fcell.y))
		var bare: int = m._human_cast_check(String(nm), fcell.x, fcell.y)
		m._range_target = Vector2i(-1, -1)
		if over != bare or over != 1:
			bad.append([nm, over, bare])
	t.eq(bad, [], "in range, every spell's verdict over the hut equals bare ground's (allowed)")

	# --- Land Bridge: the class test reads the pointer's point too. Raise the
	# hut's cell to land (the rest of the world is sea): the front cell is land,
	# the ground behind the roof is water. The cursor must take the front cell.
	for dy in range(-2, 3):
		for dx in range(-2, 3):
			m.world.set_alt(fcell.x + dx, fcell.y + dy, 300)
	t.check(not m._spell_target_legal("landbridge", gcell.x, gcell.y),
		"staging: Land Bridge on the ground behind the roof (water) is illegal")
	t.check(m._spell_target_legal("landbridge", fcell.x, fcell.y),
		"staging: Land Bridge on the hut's front cell (land) is legal")
	t.eq(m._spell_cell_of_point(gcell, front), fcell,
		"the cursor's legality cell is the pointer point's cell when a model is picked")
	t.eq(m._spell_cell_of_point(gcell, Vector2i(-1, -1)), gcell, "...and the picked ground cell when none is")

	m.units = []
	m.free()
	hut.queue_free()
	vp.queue_free()
	GlobeMesh.flat = save[0]
	GlobeMesh.origin = save[1]
	GlobeMesh.curve_k = save[2]
	GlobeMesh.region_on = save[3]
