extends RefCounted
#
# WHERE A BUILDING'S ATTACKER STANDS, AND HOW HE IS DRAWN — docs/engine/
# guard-tower.md §6.2 (positions) and §6.8 (drawing). Play-test, 2026-10-23:
# "I can see the shaman through the wall, she's in the hut destroying it".
#
#  1. POSITION (FUN_0051a2a0, a8 0x17 at 0x51b149..0x51b1ef): the hammer spot
#     is the building's FRONT point (FUN_00404420, SHAPES +4/+5) for the
#     shaman (`cmp byte [esi+0x2b], 7 ; je` skips the offset), and
#     front + FUN_004e6a70(rand & 0x7ff, typerec[+0x22]) for everyone else (the
#     drawn facing +0x5d/+0x26 is set to that same roll). The front point
#     lies INSIDE the footprint for every building with a door: she stands in
#     the model. Nothing in the attack sets `+0x0c & 0x800000` (inside), so she
#     is on the map and drawn.
#  2. DRAWING: the engine's painter covers her there. Run over every building
#     model, its face buckets (mean depth - OBJS[+6] - FACS[+0x3a]) against
#     her sprite's (view depth - 300) agree with a plain z-buffer on 93-100%
#     of her pixels; the 1.17-cell sprite pull Main used to give people at a
#     building agreed on 1-90% and drew her over the walls. So
#     Main._place_person draws her at her TRUE depth, scale 1.
# run_tests.gd's test_building_attack_draw hands itself in as `t`.

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Combat = preload("res://sim/Combat.gd")
const Buildings = preload("res://sim/Buildings.gd")
const BAtk = preload("res://sim/BuildingAttack.gd")
const GameConstants = preload("res://sim/GameConstants.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")

const WARRIOR_TRAINER := 7       # subtype; model obj141..144 (blue..green)


func run(t) -> void:
	print("\n[building attack: the strike spot is inside the model, drawn at true depth]")
	var c = GameConstants.new()
	if not c.load_file():
		t.skipped += 1
		print("  (skip: no gamedata/constants.json)")
		return
	_front_inside_footprint(t, c)
	var spot := _strike_spots(t, c)
	_drawn_true_depth(t, spot)


func _flat(h: int):
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = h
	return w


static func _front_units(bl, b: Dictionary) -> Vector2i:
	var v: Vector2 = bl.door_point(b, "front_grid")
	return Vector2i(int(round(v.x * 512.0)) & 0xffff, int(round(v.y * 512.0)) & 0xffff)


# Every building type with a door, at every facing: the front point's cell is a
# footprint cell — the attackers' spot is inside the building.
func _front_inside_footprint(t, c) -> void:
	var bl = Buildings.new(c)
	var n := 0
	var bad: Array = []
	# subtype -> its model (gamedata/smoke/smoke.json "buildings"; the per-tribe
	# ones as tribe 3's, green)
	var models := {1: "obj145", 2: "obj146", 3: "obj147", 4: "obj120", 5: "obj136",
		6: "obj132", 7: "obj144", 8: "obj140", 13: "obj124", 15: "obj128"}
	for st in models:
		var model: String = models[st]
		for f in range(4):
			var id: int = 100 + int(st) * 4 + f
			bl.register(id, model, 60, 60, f * 512, st, 3)
			var b: Dictionary = bl.items[id]
			var fp: Vector2i = _front_units(bl, b)
			var cell := Vector2i((fp.x >> 9) & 127, (fp.y >> 9) & 127)
			n += 1
			if not (b["cells"] as Array).has(cell):
				bad.append("%s f%d %s" % [model, f, str(cell)])
			bl.items.erase(id)
	t.check(n == 40 and bad.is_empty(),
		"the FRONT point (FUN_00404420) is on a footprint cell for all %d building/facing pairs %s"
		% [n, str(bad)])


# A shaman and a brave attack an empty enemy warrior trainer; where they hammer.
func _strike_spots(t, c) -> Dictionary:
	var w = _flat(400)
	var res := {}
	for who in [Person.M_PERSON_MEDICINE_MAN, Person.M_PERSON_BRAVE]:
		var ppl = People.new(c)
		var bl = Buildings.new(c)
		bl.register(7, "obj144", 60, 60, 0, WARRIOR_TRAINER, 3)
		var cb = Combat.new(ppl, w, c)
		cb.buildings = bl
		var b: Dictionary = bl.items[7]
		var d: Vector2i = bl.door_cell(b)
		var p: Dictionary = ppl.spawn(who, 0, d.x, PopWorld.wrapc(d.y - 1))
		cb.building_attack.start(p, 7, BAtk.CMD_ATTACK_PLACE)
		var reached := false
		for turn in range(600):
			p["phase"] = (int(p["phase"]) + 1) & 0xff
			if bool(p.get("ordered", false)) and p.has("batk") \
					and p["batk"].get("walk_to", null) != null:
				# Main's cell walker stands in for the route (BuildingAttack
				# departure 1): put him on the cell he was sent to.
				var wt: Vector2i = p["batk"]["walk_to"]
				ppl.move_to(p, wt.x, wt.y)
				p["ordered"] = false
			bl.turn(w)
			for e in cb.turn():
				if String(e.get("kind", "")) == "walk" and is_same(e["person"], p):
					p["ordered"] = true
					p["ox"] = int(e["gx"])
					p["oy"] = int(e["gy"])
			if p.has("batk") and int(p["batk"]["a8"]) == BAtk.A8_STRIKE:
				reached = true
				break
		var front := _front_units(bl, b)
		var dest: Vector2i = p.get("batk_dest", Vector2i(-1, -1))
		var dist := Vector2(Combat.wrap_d(dest.x, front.x), Combat.wrap_d(dest.y, front.y)).length() \
			if dest.x >= 0 else -1.0
		var name := "shaman" if who == Person.M_PERSON_MEDICINE_MAN else "brave"
		t.check(reached, "%s reaches the hammer sub-state 0x2e at the empty trainer" % name)
		if who == Person.M_PERSON_MEDICINE_MAN:
			t.check(dest == front, "...her spot IS the front point (0x51b19b: subtype 7 skips the offset) %s vs %s"
				% [str(dest), str(front)])
			var at := Vector2i((int(p["px"]) >> 9) & 127, (int(p["py"]) >> 9) & 127)
			t.check((b["cells"] as Array).has(at),
				"...and she hammers standing ON the footprint, cell %s: inside the model" % str(at))
			t.check(int(p.get("flags", 0)) & 0x800000 == 0,
				"...not 'inside a building' (+0x0c & 0x800000): she is on the map and drawn")
			res = {"p": p, "w": w}
		else:
			t.check(absf(dist - float(bl.types.strike_offset(WARRIOR_TRAINER))) <= 1.5,
				"...a brave's is front + 512 (typerec[+0x22]) at a random angle: %.1f units" % dist)
	return res


# Main._place_person: an attacker at the building is drawn at his true depth.
func _drawn_true_depth(t, spot: Dictionary) -> void:
	if spot.is_empty():
		t.check(false, "no shaman spot to draw")
		return
	var m = load("res://Main.gd").new()
	m.world = spot["w"]
	m.flat_world = true
	var cam := Camera3D.new()
	m.camera = cam
	t.root.add_child(cam)
	var u: Dictionary = spot["p"]
	var node := Node3D.new()
	t.root.add_child(node)
	u["node"] = node
	u["height"] = 1.0
	t.check(bool(u.get("batk_pos", false)), "the hammering shaman is free-positioned (batk_pos)")
	var fx := float(int(u["px"]) - 256) / 512.0
	var fy := float(int(u["py"]) - 256) / 512.0
	GlobeMesh.sweep_begin()
	var truth: Vector3 = GlobeMesh.sweep_pos_f(m.world.alt, fx, fy)
	truth += GlobeMesh.surf_up(truth) * m._unit_lift(u)
	cam.global_position = truth + Vector3(0, 12, 12)
	cam.look_at(truth)
	node.scale = Vector3.ONE * 0.8           # as a former pull left it
	m._place_person(u)
	t.check(node.global_position.distance_to(truth) < 1e-4,
		"Main._place_person draws her at her TRUE point (%.4f off): the walls may hide her"
		% node.global_position.distance_to(truth))
	t.check(node.scale == Vector3.ONE, "...at scale 1 (a former pull's scale is reset)")
	# Control: the pull this replaced moves her ~1.17 cells toward the lens, so
	# the check above can see it.
	m._bucket_bias(node, truth)
	t.check(node.global_position.distance_to(truth) > 1.0,
		"control: the 1.17-cell bucket pull would have moved her %.2f cells"
		% node.global_position.distance_to(truth))
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var calls := src.split("_bucket_bias(").size() - 1
	# two callers: --gfx tower_pull, and a tower model's own "occupant_pull"
	# (the blue lookout, whose lattice hides him; ModelAnchors.value)
	t.check(calls == 3, "Main calls _bucket_bias only from tower_pull and an anchor pull (2 calls + 1 def, got %d)" % (calls - 1))
	node.queue_free()
	cam.queue_free()
	m.free()
