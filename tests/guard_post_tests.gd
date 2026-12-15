extends RefCounted
#
# combat.md 22.10: the scan gate, the Guard Post, duel mode 2, the knock
# overlap, the selectability bits, and the duel-partner position regression.
# Its own file; run_tests.gd's test_guard_post hands itself in as `t`.

const Combat = preload("res://sim/Combat.gd")
const GuardPost = preload("res://sim/GuardPost.gd")
const GuardOrder = preload("res://sim/GuardOrder.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const Person = preload("res://sim/Person.gd")
const People = preload("res://sim/People.gd")
const PopWorld = preload("res://sim/World.gd")
const Buildings = preload("res://sim/Buildings.gd")
const Constants = preload("res://sim/GameConstants.gd")
const FireWarriors = preload("res://sim/FireWarriors.gd")
const GuardStaged = preload("res://tests/guard_staged.gd")
const ModelIds = preload("res://render/ModelIds.gd")
const SoundEvents = preload("res://audio/SoundEvents.gd")


func _fixture(t, name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s)" % path)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	return doc if doc is Dictionary else {}


func run(t) -> void:
	print("\n[guard post / scan gate / duel mode 2 / selectability]")
	_oracle_scan_gate(t)
	_gate_staged(t)
	_post_orders(t)
	_post_chain(t)
	_post_scatter(t)
	_campfire(t)
	_campfire_population(t)
	_campfire_kept_alight(t)
	_post_preview(t)
	_post_look(t)
	_duel_mode2(t)
	_duel_mode2_timeout(t)
	_scan_attack_on_footprint(t)
	_rethink_knock(t)
	_selectability(t)
	_px_regression(t)
	_px_wild(t)
	_oracle_post_site(t)
	_oracle_post_fire(t)
	_post_site_rules(t)
	_post_sounds(t)
	_post_hover_guard(t)
	_post_first_link_clears(t)
	_guard_walks_on(t)
	_ring_steer(t)
	_order_leaves_post(t)
	_recorded_move_onto_foe(t)
	_post_click_sound_path(t)
	_fire_blend_table(t)


# --- FUN_004d44e0 against the exe's own execution -------------------------------

func _oracle_scan_gate(t) -> void:
	var doc := _fixture(t, "scan_gate")
	if doc.is_empty():
		return
	var fields: Array = doc["fields"]
	var bad: Array = []
	for k in doc["cases"]:
		var v := {}
		for i in range(fields.size() - 1):
			v[fields[i]] = int(k[i])
		var ours := Combat.scan_gate(v)
		if int(ours) != int(k[fields.size() - 1]):
			bad.append([v, k[fields.size() - 1], ours])
	for b in bad.slice(0, 5):
		printerr("    scan_gate %s: engine %s, ours %s" % [str(b[0]), str(b[1]), str(b[2])])
	t.check((doc["cases"] as Array).size() >= 4000, "scan_gate: the fixture has its 4000 cases")
	t.check(bad.is_empty(), "scan_gate (FUN_004d44e0): %d of %d cases disagree with the exe"
		% [bad.size(), (doc["cases"] as Array).size()])


# A guard never scans: his current command is 0xb (the load-bearing line).
func _gate_staged(t) -> void:
	var r := GuardStaged.Rig.new()
	var guard: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, 50, 50)
	var idler: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, 40, 40)
	t.check(r.cb.can_scan(guard), "a warrior with no order scans")
	r.go.order(r.pc, guard, Vector2i(50, 50))
	t.check(not r.cb.can_scan(guard), "...and with the guard order 0xb he never does")
	t.check(r.cb.can_scan(idler), "...his idle mate still does")
	PersonCommands.clear(guard)
	t.check(r.cb.can_scan(guard), "...and a cancelled guard scans again")
	# An enemy walking past just outside the marker's 7x7: ignored by the gate
	# even though a warrior's own scan would otherwise take it.
	var r2 := GuardStaged.Rig.new()
	var g2: Dictionary = r2.spawn(Person.M_PERSON_WARRIOR, 0, 50, 50)
	r2.go.order(r2.pc, g2, Vector2i(50, 50))
	r2.run(30)
	var f2: Dictionary = r2.spawn(Person.M_PERSON_BRAVE, 1, 54, 50)
	r2.run(60)
	t.eq(int(g2.get("fight", 0)), 0, "an enemy four cells off (outside the 7x7) is not engaged by the guard")
	t.check(int(f2["health"]) > 0, "...and untouched")


# --- the Guard Post (FUN_004ba9b0 via command 0x62) --------------------------------

func _gp(r) -> GuardPost:
	var gp := GuardPost.new()
	gp.world = r.w
	gp.people = r.ppl
	gp.cell_free = func(_c: Vector2i) -> bool: return true
	r.go.tick256 = gp.keep_alight
	return gp


func _post_orders(t) -> void:
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, 41, 40)
	var unselected: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 42, 40)
	var cell := Vector2i(50, 50)
	var res := gp.click(r.pc, r.go, [a, b], cell, false)
	t.eq(String(res["result"]), "placed", "the Guard Post is placed on free land")
	t.eq(int(res["ordered"]), 2, "...two selected followers are ordered")
	for p in [a, b]:
		var h := PersonCommands.head(p)
		t.check(int(h.get("type", 0)) == 0xb and h["cell"] == cell and int(h["r8"]) == 6 and int(h["r9"]) == 6,
			"...each holds the guard order {0xb, cell, 6, 6}")
	t.check(not PersonCommands.has_command(unselected), "...the unselected brave is not ordered")
	t.eq(gp.fires.size(), 1, "...and the local campfire is lit")
	t.check(not gp.fire_at(cell).is_empty(), "...on the post's own cell")
	# Placing on the fire deletes it and nothing else.
	var res2 := gp.click(r.pc, r.go, [unselected], cell, false)
	t.eq(String(res2["result"]), "deleted", "a second click on the fire's cell deletes it")
	t.eq(gp.fires.size(), 0, "...the fire is gone")
	t.check(not PersonCommands.has_command(unselected), "...and orders nobody")
	t.check(int(PersonCommands.head(a).get("type", 0)) == 0xb, "...the guards stay on their post")
	# A refused cell issues nothing and lights nothing.
	gp.cell_free = func(_c: Vector2i) -> bool: return false
	var res3 := gp.click(r.pc, r.go, [unselected], Vector2i(60, 60), false)
	t.eq(String(res3["result"]), "refused", "a cell that is not free land is refused")
	t.check(not PersonCommands.has_command(unselected) and gp.fires.is_empty(), "...no order, no fire")
	# Another player's post: no local fire.
	gp.cell_free = func(_c: Vector2i) -> bool: return true
	var res4 := gp.click(r.pc, r.go, [unselected], Vector2i(61, 61), false, false)
	t.check(int(res4["ordered"]) == 1 and not bool(res4["fire"]) and gp.fires.is_empty(),
		"the fire is local-only: another viewer's post orders but lights nothing")
	# The panel and the click arm are reachable (a converted asset is not a used asset).
	var sp := FileAccess.get_file_as_string("res://ui/SidePanel.gd")
	var mn := FileAccess.get_file_as_string("res://Main.gd")
	t.check(sp.contains("\"balloonhut\",\n\t\t\"guardpost\"]"), "the panel unlocks the Guard Post")
	t.check(mn.contains("\"guardpost\":\n\t\t\t\t\t\t\t_place_guard_post("), "Main's click arm sends it to GuardPost")


func _post_chain(t) -> void:
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	for i in range(10):
		gp.click(r.pc, r.go, [a], Vector2i(50 + i, 50), true)
	var q: Array = a["cmds"]
	t.eq(q.size(), 8, "Ctrl-placing chains at most eight guard orders")
	t.eq((q[0]["cell"] as Vector2i), Vector2i(50, 50), "...the first post is the head")
	t.eq((q[7]["cell"] as Vector2i), Vector2i(57, 50), "...the eighth is the last (the ninth and tenth are refused)")
	t.eq(gp.chain_n, 8, "...the chain counter player[+0xc5c] stops at 8 (0x4ba9c8)")
	gp.reset_chain()                     # re-arming the tile sends command 0x7a
	gp.click(r.pc, r.go, [a], Vector2i(70, 70), false)
	t.eq((a["cmds"] as Array).size(), 1, "after re-arming, the next post clears the queue to the one new order")


# --- the campfire, thing 10/16 ------------------------------------------------------

func _campfire(t) -> void:
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	var cell := Vector2i(50, 50)
	gp.create_fire(cell)
	var thinks := 0
	while not gp.fire_at(cell).is_empty() and thinks < 4000:
		gp.turn()
		thinks += 1
	t.eq(thinks, 3002, "an unattended fire is gone on the think whose age was already >= 3001")
	# Terrain: water under it puts it out on the first think.
	var w2 := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w2.alt[i] = 0
	var gp2 := GuardPost.new()
	gp2.world = w2
	gp2.create_fire(Vector2i(30, 30))
	gp2.turn()
	t.eq(gp2.fires.size(), 0, "a fire on water is destroyed at once (terrain class 0x3e)")
	# The smoke cadence by population.
	t.eq(GuardPost.period_for(12), 2, "under 13 fires: smoke every 2 turns")
	t.eq(GuardPost.period_for(13), 4, "13..21: every 4")
	t.eq(GuardPost.period_for(21), 4, "...")
	t.eq(GuardPost.period_for(22), 8, "22..32: every 8")
	t.eq(GuardPost.period_for(32), 8, "...")
	t.eq(GuardPost.period_for(33), 0, "33 and over: none")
	var gp3 := _gp(r)
	gp3.create_fire(Vector2i(20, 20))
	gp3.take_events()
	var puffs := 0
	for _i in range(20):
		gp3.turn()
		for e in gp3.take_events():
			if String(e["kind"]) == "smoke":
				puffs += 1
	t.eq(puffs, 10, "one fire smokes every second turn")


func _campfire_population(t) -> void:
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	for i in range(70):
		gp.create_fire(Vector2i(10 + (i % 30), 10 + i / 30))
		gp.turn()
	t.eq(gp.fires.size(), 63, "past 63 fires the oldest goes (the count stays 63)")
	var oldest_gone := true
	for f in gp.fires:
		if int(f["age"]) >= 69:
			oldest_gone = false
	t.check(oldest_gone, "...the OLDEST ones, by age")
	# Every age 0: the one farthest from the new fire goes.
	var gp2 := _gp(r)
	for i in range(63):
		gp2.create_fire(Vector2i(10 + i, 10))
	gp2.create_fire(Vector2i(10, 11))
	t.eq(gp2.fires.size(), 63, "63 fires and one more: one is removed")
	t.check(gp2.fire_at(Vector2i(72, 10)).is_empty(), "...the farthest from the new one (all ages 0)")
	t.check(not gp2.fire_at(Vector2i(10, 11)).is_empty(), "...never the new one")


func _campfire_kept_alight(t) -> void:
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	var guard: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	gp.click(r.pc, r.go, [guard], Vector2i(50, 50), false)
	var f := gp.fire_at(Vector2i(50, 50))
	f["age"] = 2500
	var lowest := 2500
	for _i in range(300):
		r.step()
		gp.turn()
		lowest = mini(lowest, int(f["age"]))
	t.check(lowest < 300, "a guard's 256-turn handler zeroes the fire's age (age fell to %d)" % lowest)
	t.check(int(f["age"]) < 300, "...so a post burns while anyone guards it")
	# And without a guard the same fire runs out.
	var gp2 := _gp(r)
	gp2.create_fire(Vector2i(80, 80))
	var f2 := gp2.fire_at(Vector2i(80, 80))
	f2["age"] = 2500
	for _i in range(300):
		gp2.turn()
	t.check(int(f2["age"]) >= 2800, "...an unguarded one keeps ageing")


# --- the placement preview, FUN_004b8f50 (combat.md 22.4a) -------------------------

func _post_preview(t) -> void:
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	var a := Vector2i(50, 50)
	if not gp.has_method("update_preview"):
		t.check(false, "GuardPost has a placement preview (FUN_004b8f50)")
		return
	t.check(gp.update_preview(a, true), "armed over free land, a preview fire stands")
	t.eq(gp.fires.size(), 1, "...it is a real 10/16 in the population")
	t.check(bool(gp.preview.get("preview", false)) and int(gp.preview["gx"]) == 50,
		"...on the pointer's cell")
	var evs := gp.take_events()
	t.check(evs.size() == 1 and String(evs[0]["kind"]) == "fire_new" and bool(evs[0]["preview"]),
		"...raised as a fire_new the renderer draws")
	t.check(gp.fire_at(a).is_empty(), "FUN_004ba640 never finds the preview")
	t.check(gp.cell_ok(a, false), "...and FUN_004b98f0 skips it: its own cell stays free")
	var id := int(gp.preview["id"])
	gp.update_preview(Vector2i(51, 50), true)
	evs = gp.take_events()
	t.check(int(gp.preview["id"]) == id and int(gp.preview["gx"]) == 51 and evs.size() == 1
		and String(evs[0]["kind"]) == "fire_move", "a new cell MOVES the same preview")
	gp.update_preview(Vector2i(90, 90), false)
	t.eq(int(gp.preview["gx"]), 51, "off the land the preview stays where it was")
	# Smoke and age, but no death.
	gp.preview["age"] = 5000
	gp.turn()
	t.check(not gp.preview.is_empty(), "the preview never dies of age (0x50306a)")
	# The placing click: the preview goes, the real fire comes.
	var guard: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	gp.take_events()
	var res := gp.click(r.pc, r.go, [guard], Vector2i(51, 50), true)
	t.check(String(res["result"]) == "placed" and bool(res["fire"]), "the click places the post")
	t.check(gp.preview.is_empty() and gp.fires.size() == 1 and not gp.fire_at(Vector2i(51, 50)).is_empty(),
		"...FUN_004ba5d0 deletes the preview, one real fire stays")
	t.check(not gp.update_preview(Vector2i(51, 50), true), "a cell holding a fire refuses the preview")
	t.check(gp.preview_blocked, "...and flags the refusal (0x89c661 |= 0x200000)")
	t.check(gp.update_preview(Vector2i(52, 50), true), "...the next free cell gets a new one")
	gp.clear_preview()
	t.check(gp.preview.is_empty() and gp.fires.size() == 1, "leaving the mode deletes it")
	# Not free land: no preview.
	gp.cell_free = func(_c: Vector2i) -> bool: return false
	t.check(not gp.update_preview(Vector2i(60, 60), true), "land that refuses a post refuses the preview")
	# Main drives it every frame and draws it.
	var mn := FileAccess.get_file_as_string("res://Main.gd")
	t.check(mn.contains("\t_guard_post_preview_frame()\n"), "Main runs the preview every frame")


# The fire's LOOK: engine model 7 (0x500ca8) at its OBJS scale, not the
# building flame (engine 5).
func _post_look(t) -> void:
	t.eq(int((load("res://sim/GuardPost.gd") as Script).get_script_constant_map().get("MODEL_ID", -1)), 7,
		"every 10/16 draws engine model 7 (FUN_004ee700(+0x33, 2, 7) at 0x500ca8)")
	t.eq(ModelIds.world0_index(7, 2), 0, "engine model 7 in world 2 is world-0 obj000")
	t.eq(ModelIds.world0_index(5, 2), 12, "...where engine 5 (the building flame) is obj012")
	var mn := FileAccess.get_file_as_string("res://Main.gd")
	var at := mn.find("func _guard_post_events(")
	var body := mn.substr(at, mn.find("\nfunc ", at + 10) - at)
	t.check(body.contains("_guard_post_fire_node(") and not body.contains("BuildingFire"),
		"Main draws the post's model, not a building flame")
	var ModelLoader = load("res://render/ModelLoader.gd")
	if not FileAccess.file_exists(ModelLoader.OBJ_PATH):
		t.skipped += 1
		return
	var m = ModelLoader.new()
	t.check(m.load_models(), "models load")
	t.eq(m.draw_scale("obj000"), 300, "obj000 draws at OBJS scale 300")
	t.check(not m._faces("obj000", "tex").is_empty(), "...it has its logs (textured faces)")
	t.check(m._anim_faces("obj000").has(92), "...and its fire panels (ANIBL block 92)")


# --- duel mode 2 ----------------------------------------------------------------------

func _duel_rig() -> Dictionary:
	var c := Constants.new()
	c.load_file()
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 100
	var ppl := People.new(c)
	var bl := Buildings.new(c)
	bl.register(7, "obj118", 60, 60, 0, 4, 1)
	bl.set_capacity(7, 1)
	var cb := Combat.new(ppl, w, c)
	cb.buildings = bl
	return {"w": w, "ppl": ppl, "bl": bl, "cb": cb}


func _tick(cb, ppl, bl, w, list: Array) -> void:
	for p in list:
		p["phase"] = (int(p.get("phase", 0)) + 1) & 0xff
	bl.turn(w)
	cb.turn()


func _duel_mode2(t) -> void:
	var g := _duel_rig()
	var cb = g["cb"]
	var ppl = g["ppl"]
	var bl = g["bl"]
	var w = g["w"]
	var defender: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 60, 60)
	var door: Vector2i = bl.door_cell(bl.items[7])
	var att: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, door.x, PopWorld.wrapc(door.y - 1))
	var d = cb.start_duel(att, defender, 2, 7)
	t.check(d != null and int(d["mode"]) == 2, "start_duel mode 2 creates the duel")
	t.check(int(att["state_sub"]) == 1 and int(defender["state_sub"]) in [1, 2],
		"both fighters start in sub-state 1 (walk to the front point); the defender, already on it, may have arrived")
	var subs_seen := {}
	var both2 := -1
	var thrown := false
	var landed := -1
	var no_melee := true
	var front: Vector2i = cb._front_units(bl.items[7])
	for turn in range(400):
		_tick(cb, ppl, bl, w, [att, defender])
		if turn == 0:
			# The walk only aims him (the mover walks, combat.md 24.1a); he is
			# within the 0x6f window already, so sub-state 2's entry on this
			# turn's think puts him on the point (FUN_004ee580).
			t.eq(Vector2i(int(defender["px"]), int(defender["py"])), front,
				"sub-state 2 snaps the defender, already standing at the point, onto it")
		subs_seen["%d/%d" % [int(att.get("state_sub", -1)), int(defender.get("state_sub", -1))]] = turn
		# The pair goes 2/2 -> 3/3 inside one turn (the attacker's half sees the
		# defender in 2 on a later turn, or the defender's half sees the attacker),
		# so 2/2 is never at a turn's end; the first 3/3 is the witness, and the
		# attacker is still where sub-state 2 snapped him.
		if both2 < 0 and int(att["state_sub"]) == 3 and int(defender["state_sub"]) == 3:
			both2 = turn
			# D was already waiting in 2 when A arrived, so A's own sub-state-2
			# entry (the snap) never ran: both halves see the other in 2 within
			# the turn. Within 0x6f of the point is where he stopped.
			t.check(absi(PopWorld.wrap_delta(int(att["px"]) >> 9, front.x >> 9)) <= 1, "the attacker stands at the point (within the arrival window)")
		for e in cb.events:
			if String(e.get("kind", "")) == "door_push":
				thrown = true
			if String(e.get("kind", "")) == "melee":
				no_melee = false
		if thrown and landed < 0 and int(defender.get("state_sub", -1)) == 4:
			landed = turn
			break
	t.check(both2 >= 0, "both fighters meet on the front point and go to sub-state 3 (turn %d)" % both2)
	t.check(subs_seen.has("3/3"), "the pair goes to sub-state 3 together once both stand on the point")
	t.check(thrown, "the defender is then thrown out of the door (door_push)")
	t.check(landed > 0, "...and lands, the ordinary duel (sub-state 4) taking over (turn %d)" % landed)
	t.check(no_melee, "...with no melee before the throw")


func _duel_timeout_case(t, att_at: Vector2i, def_at: Vector2i) -> Dictionary:
	var g := _duel_rig()
	var cb = g["cb"]
	var ppl = g["ppl"]
	var bl = g["bl"]
	var w = g["w"]
	var defender: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, def_at.x, def_at.y)
	var att: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, att_at.x, att_at.y)
	var d = cb.start_duel(att, defender, 2, 7)
	var ended := -1
	var melee := false
	for turn in range(140):
		_tick(cb, ppl, bl, w, [att, defender])
		for e in cb.events:
			if String(e.get("kind", "")) == "melee":
				melee = true
		if ended < 0 and not cb.duels.has(d):
			ended = turn
	t.check(not melee, "...with no melee")
	t.eq([int(att.get("fight", 0)), int(defender.get("fight", 0))], [0, 0], "...and both are out of the fight")
	return {"ended": ended}


# Sub-state 2's footprint test (0x51adb3..0x51ae0e, combat.md 21.3) on the
# SCAN's attack (Combat._approach_all): a target standing on a building's
# footprint is fought through sub-state 6 and duel MODE 2 — never a mode-0 duel
# on the footprint, whose first knock would run the thrown step-back across the
# whole marker region in one turn ("teleporting through the wall", level 2002).
func _scan_attack_on_footprint(t) -> void:
	for case in ["same cell", "at the door"]:
		var g := _duel_rig()
		var cb = g["cb"]
		var ppl = g["ppl"]
		var bl = g["bl"]
		var w = g["w"]
		var defender: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 60, 60)
		var at: Vector2i = Vector2i(60, 60) if case == "same cell" else bl.door_cell(bl.items[7])
		var att: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, at.x, at.y)
		att["attack"] = defender                 # what the scan's pick leaves
		var modes := []
		var machine_sub := -1
		for turn in range(12):
			_tick(cb, ppl, bl, w, [att, defender])
			if att.has("atk") and machine_sub < 0:
				machine_sub = int(att["atk"]["sub"])
			for e in cb.events:
				if String(e.get("kind", "")) == "duel":
					modes.append(int(e["fight"]["mode"]))
		t.check(not modes.has(0), "%s: no mode-0 duel with a man on a footprint (%s)" % [case, str(modes)])
		t.check(modes.has(2), "%s: the attack becomes duel mode 2 (%s)" % [case, str(modes)])
		t.check(machine_sub == 6 or modes.has(2),
			"%s: the attack went through sub-state 6 (sub %d)" % [case, machine_sub])


func _duel_mode2_timeout(t) -> void:
	# Both far from the point (nobody walks 40 cells in 101 turns): the WALK's
	# limit. start_duel's own immediate think is the 1st, so turn 99 is the 101st
	# (`--+0x70 < 0` counting down from 100).
	var r1 := _duel_timeout_case(t, Vector2i(100, 60), Vector2i(20, 60))
	t.eq(int(r1["ended"]), 99, "a walk that cannot arrive ends the duel on the 101st think of sub-state 1")
	# The defender already on the point waits in sub-state 2 for an attacker who
	# never comes: the WAIT's limit, `--+0x70 == 0` from 100 -> the 100th think.
	var r2 := _duel_timeout_case(t, Vector2i(100, 60), Vector2i(60, 60))
	# His walk's one think (the immediate one) put him in 2; 100 more are the wait.
	t.eq(int(r2["ended"]), 99, "...a wait nobody joins ends it on the 100th think of sub-state 2")


# --- the knock overlap (22.8) -----------------------------------------------------------

func _rethink_knock(t) -> void:
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 200
	var ppl := People.new()
	var cb := Combat.new(ppl, w, null)
	var fw := FireWarriors.new(ppl, w, cb, null)
	var shooter: Dictionary = ppl.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, 43, 40)
	var enemy: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 40, 40)
	var carrier: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)      # own tribe, un-hurt
	var plain: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	carrier["rethink"] = true
	var sh := {"id": 7, "x": 40 * 512 + 256, "y": 40 * 512 + 256, "z": 200,
		"owner": 0, "shooter": shooter, "target": enemy, "bloodlust": false}
	var h0 := int(carrier["health"])
	fw._land(sh)
	t.check(int(enemy["health"]) < int(ppl.spawn(Person.M_PERSON_BRAVE, 1, 5, 5)["health"]) or bool(enemy.get("dead", false)),
		"the enemy in the cell is hurt")
	t.eq(int(carrier["health"]), h0, "the own-tribe carrier is NOT hurt")
	t.check(bool(carrier.get("thrown", false)) or int(carrier.get("vz", 0)) != 0 or carrier.has("vx"),
		"...but the carrier of the re-think bit IS thrown (combat.md 22.8)")
	t.check(not carrier.has("rethink"), "...and loses the bit")
	t.check(not bool(plain.get("thrown", false)) and not plain.has("vx"), "an un-hurt person without the bit is left alone")


# --- +0x10 & 0x80 / & 0x800 ---------------------------------------------------------------

func _selectability(t) -> void:
	var p := {"flags2": 0, "subtype": Person.M_PERSON_BRAVE}
	t.check(Person.selectable(p, false), "an ordinary person is selectable")
	p["flags2"] = Person.FLAG2_NOT_SELECTABLE
	t.check(not Person.selectable(p, true), "+0x10 & 0x80: not selectable, Shift or not")
	p["flags2"] = Person.FLAG2_GHOST
	t.check(not Person.selectable(p, false), "+0x10 & 0x800 (a ghost): a plain pick skips him")
	t.check(Person.selectable(p, true), "...and Shift takes him")
	t.check(not Person.selectable({"flags2": 0, "no_orders": true}), "the Library walk-in (+0x10 |= 0x80 at 0x43c9c2) is not selectable")
	# State entries set and clear the bit, and deselect.
	var ppl := People.new()
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	b["selected"] = true
	ppl.set_state(b, Person.STATE_STUNNED)
	t.check((int(b["flags2"]) & Person.FLAG2_NOT_SELECTABLE) != 0, "entering stunned (0x1a) sets +0x10 & 0x80")
	t.check(not bool(b["selected"]), "...and deselects him (FUN_00445750)")
	ppl.set_state(b, Person.STATE_IDLE)
	t.check((int(b["flags2"]) & Person.FLAG2_NOT_SELECTABLE) == 0, "every state entry clears it again")
	for st in [0x17, 0x18, 0x1f, 0x25, 0x29]:
		b["selected"] = true
		ppl.set_state(b, Person.STATE_IDLE)
		ppl.set_state(b, st)
		t.check((int(b["flags2"]) & Person.FLAG2_NOT_SELECTABLE) != 0 and not bool(b["selected"]),
			"state 0x%x sets the bit and deselects" % st)
	var sham: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 41, 41)
	ppl.set_state(sham, 0x29)
	t.check((int(sham["flags2"]) & Person.FLAG2_NOT_SELECTABLE) == 0, "...the celebrating shaman is the exception (0x29)")
	var ang: Dictionary = ppl.spawn(Person.M_PERSON_ANGEL, 0, 42, 42)
	ang["flags2"] = int(ang["flags2"]) | Person.FLAG2_NOT_SELECTABLE
	ppl.set_state(ang, Person.STATE_IDLE)
	t.check((int(ang["flags2"]) & Person.FLAG2_NOT_SELECTABLE) != 0, "...and the angel keeps his bit through a state entry")
	var ps := FileAccess.get_file_as_string("res://sim/PeopleSelect.gd")
	var mn := FileAccess.get_file_as_string("res://Main.gd")
	t.check(ps.contains("Person.selectable(q, shift)"), "the People tab's picker reads it (FUN_004e3430)")
	t.check(mn.contains("Person.selectable(u, true)"), "the world pick and the box select read it")


# --- the 'px' script error (level 2025, hundreds of times in a long run) ----------------

# A duel participant that lost his engine position - a building exit
# (Combat.leave_building erases px/py), a landing, an unload - made `_face` and
# `_step_toward` read a missing key on EVERY turn of the duel. Every reader
# now re-derives it from the cell first (`_ensure_pos`), like start_duel does.
func _px_regression(t) -> void:
	var g := _duel_rig()
	var cb = g["cb"]
	var ppl = g["ppl"]
	var bl = g["bl"]
	var w = g["w"]
	var a: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, 30, 30)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 33, 30)
	var d = cb.start_duel(a, b)
	t.check(d != null, "an open-field duel starts")
	b.erase("px")
	b.erase("py")
	a.erase("px")
	a.erase("py")
	for _i in range(60):
		_tick(cb, ppl, bl, w, [a, b])
	t.check(a.has("px") and b.has("px"), "a duel partner that lost px/py gets it back from his cell (no script error)")
	# The thrown sub-state reads it too.
	var c2: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, 70, 70)
	var d2: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 71, 70)
	var f2 = cb.start_duel(c2, d2)
	cb._sub(d2, 7)
	d2.erase("px")
	d2.erase("py")
	for _i in range(10):
		_tick(cb, ppl, bl, w, [c2, d2])
	t.check(f2 != null and d2.has("px"), "...in the thrown sub-state as well")

	# The CAUSE, in Main (not instantiable here): the pose clear that erased a
	# fighter's position. A person in state 0x21 who is attacked is in state 29
	# on the next frame, and `_cgt_clear_pose` ran then.
	var mn := FileAccess.get_file_as_string("res://Main.gd")
	var i := mn.find("func _cgt_clear_pose(")
	var body := mn.substr(i, 900)
	t.check(i > 0 and body.contains("int(p.get(\"fight\", 0)) == 0"),
		"_cgt_clear_pose leaves a fighter's px/py alone (the level-2025 'px' cause)")


# The SECOND 'px' error in the same long run: a wild man landing from a knock
# had his engine position erased by Main's "settle", and People._wild_physics
# then read it every turn.
func _px_wild(t) -> void:
	var c := Constants.new()
	c.load_file()
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 360
	var ppl := People.new(c)
	var p: Dictionary = ppl.spawn(Person.M_PERSON_WILD, Person.OWNER_NONE, 50, 50)
	t.check(p.has("hunger"), "a spawned wild man has the wild machine's fields")
	p.erase("px")
	p.erase("py")
	ppl.turn(w)
	ppl.turn(w)
	t.check(p.has("px") and p.has("py"), "a wild man that lost px/py gets it back from his cell (no script error)")
	var mn := FileAccess.get_file_as_string("res://Main.gd")
	t.check(mn.contains("not (sp.has(\"hunger\") and int(sp.get(\"subtype\", 0)) == Person.M_PERSON_WILD)"),
		"Main's landing keeps a wild man's px/py")


# State 0x2b: whoever stands unselected on the post's cell runs off for 12 turns.
func _post_scatter(t) -> void:
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	var cell := Vector2i(50, 50)
	var sel: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	var by: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	var foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 50, 50)
	var away: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 51, 50)
	sel["selected"] = true
	gp.click(r.pc, r.go, [sel], cell, false)
	t.eq(int(by["state"]), Person.STATE_SCATTER, "an unselected follower on the post's cell enters state 0x2b")
	t.check(String(by.get("fanim", "")) != "flee", "...the run is set up by his first THINK, not the placement")
	t.check(int(sel["state"]) != Person.STATE_SCATTER and PersonCommands.has_command(sel), "the selected one got the order instead")
	t.check(int(foe["state"]) != Person.STATE_SCATTER and int(away["state"]) != Person.STATE_SCATTER,
		"an enemy and a follower on another cell are left alone")
	var start := Vector2i(int(by["px"]), int(by["py"]))
	r.ppl.turn(r.w)
	var turns := 1
	t.eq(String(by.get("fanim", "")), "flee", "...with the FLEE animation (FUN_004e2fe0's first turn)")
	t.check((int(by["flags"]) & 0x200000) != 0, "...and the SNAP bit: he faces his heading at once")
	while int(by["state"]) == Person.STATE_SCATTER and turns < 40:
		r.ppl.turn(r.w)
		turns += 1
	t.eq(turns, 12, "he runs for 12 turns")
	t.eq(int(by["state"]), Person.idle_state(Person.M_PERSON_BRAVE), "...then returns to his type's default state")
	t.check(Vector2i(int(by["px"]), int(by["py"])) != start, "...having moved off along his heading")


# --- 2026-10-22: the site rule, the sounds, the smoke, the blend ----------------
# docs/engine/decodes/guard_post.md.

# FUN_004b98f0 against the exe's own execution, 4000 staged cells.
func _oracle_post_site(t) -> void:
	var doc := _fixture(t, "post_site")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var things: Array = []
		for th in k[5]:
			things.append([int(th[0]), int(th[1]), int(th[2]) != 0])
		var v := {"flags": int(k[0]), "class": int(k[1]), "bld": int(k[2]),
			"half": int(k[3]), "things": things}
		var ours := 1 if GuardPost.site_free(v, int(k[4]) != 0) else 0
		if ours != int(k[6]):
			bad.append([k.slice(0, 6), k[6], ours])
	for b in bad.slice(0, 5):
		printerr("    post_site %s: engine %s, ours %s" % [str(b[0]), str(b[1]), str(b[2])])
	t.check((doc["cases"] as Array).size() >= 4000, "post_site: the fixture has its 4000 cases")
	t.check(bad.is_empty(), "post_site (FUN_004b98f0): %d of %d cases disagree with the exe"
		% [bad.size(), (doc["cases"] as Array).size()])


# FUN_00502eb0's smoke block and the puff's whole life, against the exe.
func _oracle_post_fire(t) -> void:
	var doc := _fixture(t, "post_fire")
	if doc.is_empty():
		return
	var F := PopWorld.CLASS_FLAGS
	var bad: Array = []
	var flights := 0
	for k in doc["cases"]:
		var h: Array = k[0]
		var after: Array = k[1]
		var puff: Array = k[2]
		var seed := [int(h[1])]
		var calls := [0]
		var rnd := func() -> int:
			seed[0] = GuardPost.lcg(int(seed[0]))
			calls[0] += 1
			return int(seed[0])
		var fx := 41 * 512 + 256
		var sm := GuardPost.smoke_think(rnd, fx, fx, int(after[1]), int(h[2]), int(h[3]),
			int(h[6]) != 0)
		if sm.is_empty() != puff.is_empty():
			bad.append([h, "made", not puff.is_empty(), not sm.is_empty()])
			continue
		# The loop request: every think unless the thing already has a sound.
		var snd_want := 1 if int(h[5]) == 0 else 0
		if (after[3] as Array).size() != snd_want or (snd_want == 1
				and (int(after[3][0][1]) != GuardPost.SOUND or int(after[3][0][2]) != GuardPost.SOUND_FLAGS)):
			bad.append([h, "sound", after[3]])
		# The end: old age > 3000 or a 0x3e class, never the preview.
		var gone := int(h[7]) == 0 and (int(h[4]) >= GuardPost.MAX_AGE
			or (int(F[int(h[8]) & 15]) & GuardPost.TERRAIN_KILL) != 0)
		if int(after[4]) != (1 if gone else 0) or int(after[2]) != int(h[4]) + 1:
			bad.append([h, "end", after])
		if puff.is_empty():
			continue
		flights += 1
		var pos: Array = puff[1]
		if [int(sm["x"]), int(sm["y"]), int(sm["z"])] != [int(pos[0]), int(pos[1]), int(pos[2])]:
			bad.append([h, "pos", pos, sm])
			continue
		if int(sm["speed"]) != int(puff[4]) or int(seed[0]) != int(puff[3]):
			bad.append([h, "speed", puff[4], sm["speed"]])
			continue
		var zs: Array = GuardPost.puff_path(int(sm["z"]), int(puff[5]), int(sm["speed"]))
		var want: Array = []
		for tt in puff[6]:
			want.append(int(tt[2]))
		if zs != want or int(puff[7]) != GuardPost.PUFF_TURNS - 1:
			bad.append([h, "flight", want, zs])
		for tt in puff[6]:
			if int(tt[0]) != int(sm["x"]) or int(tt[1]) != int(sm["y"]):
				bad.append([h, "drift", tt])
				break
	for b in bad.slice(0, 5):
		printerr("    post_fire %s" % str(b))
	t.check(flights >= 100, "post_fire: the fixture flies %d puffs" % flights)
	t.check(bad.is_empty(), "post_fire (FUN_00502eb0 + the 7/3 puff): %d of %d cases disagree with the exe"
		% [bad.size(), (doc["cases"] as Array).size()])


# The rule in words, on hand-built cells (each line one reason).
func _post_site_rules(t) -> void:
	var land := {"flags": 0, "class": 0, "bld": 0, "half": 15, "things": []}
	t.check(GuardPost.site_free(land, false), "plain land takes a post")
	var w := land.duplicate(); w["class"] = 1
	t.check(not GuardPost.site_free(w, false), "...not water (class 1: no solid bit)")
	var co := land.duplicate(); co["class"] = 6
	t.check(not GuardPost.site_free(co, false), "...not a coast shape (class 6)")
	var b := land.duplicate(); b["flags"] = GuardPost.CELL_BUILDING
	t.check(not GuardPost.site_free(b, false), "...not a building's footprint (flag 0x200)")
	var pl := land.duplicate(); pl["bld"] = 7
	t.check(not GuardPost.site_free(pl, false), "...not a cell naming a building or plan (+8 & 0x3ff)")
	var hi := land.duplicate(); hi["bld"] = 0x400
	t.check(GuardPost.site_free(hi, false), "...bits of +8 above 0x3ff are not an id")
	var fe := land.duplicate(); fe["flags"] = GuardPost.CELL_NO_ENTRY
	t.check(not GuardPost.site_free(fe, false), "...not the level's NO_ENTRY fence (flag 0x4)")
	var st := land.duplicate(); st["half"] = 7
	t.check(not GuardPost.site_free(st, false), "...not a cell too steep to walk (a half-cell bit clear)")
	for sub in [1, 6, 9, 11, 13]:
		var sc := land.duplicate(); sc["things"] = [[5, sub, false]]
		t.check(not GuardPost.site_free(sc, false), "...not on scenery %d (trees, heads, piles, rocks)" % sub)
	var stump := land.duplicate(); stump["things"] = [[5, GuardPost.SUB_STUMP, false]]
	t.check(GuardPost.site_free(stump, false), "...but a felled tree's stump (5/0x11) is fine")
	var fire := land.duplicate(); fire["things"] = [[10, 0x10, false]]
	t.check(not GuardPost.site_free(fire, false), "an existing post's fire refuses the CLICK test")
	t.check(GuardPost.site_free(fire, true), "...and not the handler's (ignore_type10)")
	var pv := land.duplicate(); pv["things"] = [[10, 0x10, true], [5, 1, true]]
	t.check(GuardPost.site_free(pv, false), "the preview never refuses its own cell")
	var mk := land.duplicate(); mk["things"] = [[10, 10, false], [1, 2, false]]
	t.check(GuardPost.site_free(mk, false), "guard markers (10/10) and people never refuse")
	# Through cell_ok, with the module's own fires added to the view.
	var r := GuardStaged.Rig.new()
	var gp := GuardPost.new()
	gp.world = r.w
	gp.people = r.ppl
	gp.cell_view = func(c: Vector2i) -> Dictionary:
		var v := land.duplicate(true)
		if c == Vector2i(9, 9):
			v["class"] = 1
		return v
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	t.eq(String(gp.click(r.pc, r.go, [a], Vector2i(9, 9), false)["result"]), "refused",
		"cell_ok reads cell_view: a water cell is refused")
	t.eq(String(gp.click(r.pc, r.go, [a], Vector2i(20, 20), false)["result"]), "placed",
		"...a land cell takes the post")
	t.check(not gp.cell_ok(Vector2i(20, 20), false), "...whose fire then refuses the click test there")
	t.check(gp.cell_ok(Vector2i(20, 20), true), "...but not the handler's")


# Every sound placing a post makes, and that each one reaches a sample.
func _post_sounds(t) -> void:
	t.eq(GuardPost.SND_PLACE, SoundEvents.BLDG_STAMP, "the placing click plays BLDG_STAMP (36, 0x4acc95)")
	t.eq(GuardPost.SND_REFUSED, SoundEvents.NOBLDG_STAMP, "a refused click plays NOBLDG_STAMP (37, 0x4acd66)")
	t.eq(GuardPost.SOUND, SoundEvents.GUARD_POST, "the fire loops GUARD_POST (192, 0x503006)")
	var doc = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/audio.json"))
	if doc is Dictionary and doc.has("event_table"):
		for id in [GuardPost.SND_PLACE, GuardPost.SND_REFUSED, GuardPost.SOUND]:
			var row: Dictionary = doc["event_table"][id]
			t.check((row.get("samples", []) as Array).size() > 0,
				"...event %d has samples in retail (%s)" % [id, str(row.get("samples", []))])
	# The loop request: every turn, every fire, the preview included.
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	gp.create_fire(Vector2i(30, 30))
	gp.update_preview(Vector2i(40, 40), true)
	gp.take_events()
	var loops := {}
	for _i in range(5):
		gp.turn()
		for e in gp.take_events():
			if String(e["kind"]) == "loop":
				loops[int(e["id"])] = int(loops.get(int(e["id"]), 0)) + 1
	t.eq(loops.size(), 2, "both fires ask for their loop sound (the preview too)")
	t.check(loops.values().all(func(n): return int(n) == 5), "...on every turn (the has-a-sound guard is the player's)")
	# Reachability (a decoded sound with no consumer is the drone-stem bug).
	var mn := FileAccess.get_file_as_string("res://Main.gd")
	t.check(mn.contains("_loop_sound(ln, SND_GUARD_POST,") \
			and mn.contains("const SND_GUARD_POST := GuardPost.SOUND"),
		"Main routes the loop to _loop_sound on the fire's node (SND_GUARD_POST = GuardPost.SOUND)")
	t.check(mn.contains("_event_sfx(GuardPost.SND_PLACE)") and mn.contains("_event_sfx(GuardPost.SND_REFUSED)"),
		"Main plays the stamp and the refusal")
	t.check(mn.contains("_guard_post_click(Vector2i(int(p.x), int(p.y))"),
		"the --guard-post hook goes through the same click (it hears what the player hears)")
	# The smoke draws the VISUAL stream, never the game's.
	var gs := _gp(r)
	var drew := [0]
	gs.vrand = func() -> int:
		drew[0] += 1
		return 0x1234567
	var seed0: int = int(r.ppl.seed)
	gs.create_fire(Vector2i(50, 50))
	gs.turn()
	t.check(int(drew[0]) >= 2, "a fire's think draws the visual RNG (%d draws)" % int(drew[0]))
	t.eq(int(r.ppl.seed), seed0, "...and leaves the game RNG alone")


# render/FireBlend.gd: every entry is the RMS optimum its generator claims, and
# beats the raw alpha it replaces. Recomputed here, not restated.
func _fire_blend_table(t) -> void:
	const FB := preload("res://render/FireBlend.gd")
	var cols := [Vector3(255, 0, 0), Vector3(255, 127, 0), Vector3(255, 255, 0),
		Vector3(0, 255, 0), Vector3(0, 0, 255), Vector3(255, 255, 255)]
	var lin := func(c: float) -> float:
		c /= 255.0
		return c / 12.92 if c <= 0.04045 else pow((c + 0.055) / 1.055, 2.4)
	var enc := func(v: float) -> float:
		v = clampf(v, 0.0, 1.0)
		return 255.0 * (v * 12.92 if v <= 0.0031308 else 1.055 * pow(v, 1.0 / 2.4) - 0.055)
	var err := func(col: Vector3, k: int, ap: float) -> float:
		var a := float(k) / 15.0
		var s := 0.0
		for ch in range(3):
			var c: float = col[ch]
			var lc: float = lin.call(c)
			for d in range(0, 256, 5):
				var ld: float = lin.call(float(d))
				var g := d + a * (c - d)
				var e: float = enc.call(ld + ap * (lc - ld)) - g
				s += e * e
		return s
	var worse := 0
	var not_opt := 0
	for b in range(6):
		for k in [1, 2, 4, 8, 12, 14]:
			var ap := float(FB.LUT[b * 16 + k])
			var e0: float = err.call(cols[b], k, ap)
			if e0 > float(err.call(cols[b], k, float(k) / 15.0)):
				worse += 1
			if e0 > float(err.call(cols[b], k, ap + 0.01)) or e0 > float(err.call(cols[b], k, ap - 0.01)):
				not_opt += 1
	t.eq(worse, 0, "every fire-blend entry beats the raw alpha it replaces")
	t.eq(not_opt, 0, "...and is the error's minimum (within 0.01)")
	t.check(is_equal_approx(float(FB.LUT[0 * 16 + 15]), 1.0) and is_equal_approx(float(FB.LUT[5 * 16]), 0.0),
		"...0 and 15 stay 0 and 1")
	var raw: PackedFloat32Array = FB.packed(true)
	t.check(is_equal_approx(raw[16 + 3], 0.2), "FireBlend.packed(true) is the raw k / 15")
	var sh := FileAccess.get_file_as_string("res://render/model_fire.gdshader")
	var ml := FileAccess.get_file_as_string("res://render/ModelLoader.gd")
	t.check(sh.contains("alpha_lut[bank * 16 + k]") and ml.contains("\"alpha_lut\", FireBlend.packed()"),
		"the shader reads the table and ModelLoader hands it over")


# "I can't send units to use the guard post and walk in the circle around it"
# (2026-10-23). A post placed with nobody selected orders nobody (correct:
# command 0x62 orders the SELECTION); sending people to it afterwards is the
# pointer classifier's row at 0x437473 - a fire 10/0x10 on the cell raises
# 0x1000 | 0x800000, the chooser's row 11 offers 0xb, and the click is the
# ordinary order. Ours had no such row, so the click walked them there.
# This goes classifier -> chooser -> validator -> order -> ring, and checks
# they reach the post and CIRCLE it (the ring's angle turns and the guards
# change cells with it).
func _post_hover_guard(t) -> void:
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	var post := Vector2i(50, 50)
	var res := gp.click(r.pc, r.go, [], post, false)
	t.check(String(res["result"]) == "placed" and int(res["ordered"]) == 0,
		"a post placed with nobody selected lights a fire and orders nobody")
	t.eq(gp.hover_flags(post), 0x1000 | 0x800000,
		"hovering the post's fire raises 0x1000 | 0x800000 (0x4374b8 / 0x4374be)")
	t.eq(gp.hover_flags(Vector2i(51, 50)), 0, "...a cell beside it raises neither")
	var M = load("res://Main.gd")
	var m = M.new()
	var braves := 1 << Person.M_PERSON_BRAVE
	var f: int = M.F_WORLD | gp.hover_flags(post)
	t.eq(int(m._choose_action(f, braves)), 0xb, "...so braves selected over it are offered GUARD (row 11)")
	t.check(not bool(m._action_refused(0xb, f, braves, post)), "...and the validator lets it through (0x438519)")
	t.eq(int(m._choose_action(M.F_WORLD, braves)), 3, "...the bare ground beside it is still MOVE")
	m.free()
	var mn := FileAccess.get_file_as_string("res://Main.gd")
	t.check(mn.contains("f |= guard_post.hover_flags(cell)"), "Main's classifier asks GuardPost for the row")
	t.check(mn.contains("guard_post.order_chain(person_cmds, guard_order, _selected_units(), gcell, ctrl)"),
		"...and the click order sends 0xb to the selection (a plain click replaces, Ctrl chains)")
	var sel: Array = []
	for i in range(6):
		sel.append(r.spawn(Person.M_PERSON_BRAVE, 0, 40 + i, 44))
	t.eq(gp.order_chain(r.pc, r.go, sel, post, false), 6, "the click orders all six")
	for p in sel:
		t.check(int(PersonCommands.head(p).get("type", 0)) == 0xb and PersonCommands.head(p)["cell"] == post,
			"...each holds 0xb at the post")
	r.run(60)
	var near := 0
	for p in sel:
		var dx := absi(PopWorld.wrap_delta(int(p["gx"]), post.x))
		var dy := absi(PopWorld.wrap_delta(int(p["gy"]), post.y))
		if dx <= 2 and dy <= 2:
			near += 1
	t.eq(near, 6, "after 60 turns all six stand round the post (within two cells)")
	t.eq(r.go.markers.size(), 1, "...on ONE marker")
	if r.go.markers.size() != 1:
		return
	var mk: Dictionary = r.go.markers.values()[0]
	t.eq(mk["cell"], post, "...the marker is the post's cell")
	t.eq((mk["slots"] as Array).size(), 6, "...with six ring slots")
	var cells := {}
	var angles := {}
	for _i in range(300):
		r.step()
		angles[int(mk["a26"])] = true
		for i in range(sel.size()):
			cells[Vector3i(i, int(sel[i]["gx"]), int(sel[i]["gy"]))] = true
	var per := {}
	for k in cells.keys():
		per[k.x] = int(per.get(k.x, 0)) + 1
	var moved := 0
	for i in range(sel.size()):
		if int(per.get(i, 0)) >= 3:
			moved += 1
	t.check(angles.size() >= 8, "the ring turns (%d distinct angles over 300 turns)" % angles.size())
	t.check(moved >= 4, "...and the guards walk round with it (%d of 6 stood on 3+ cells)" % moved)


# The sound path from the CLICK to a playing voice (CLAUDE.md "a converted
# asset is not a used asset"): Main._guard_post_click (the mouse arm and the
# --guard-post hook both call it) starts BLDG_STAMP on a voice; a refused cell
# starts NOBLDG_STAMP; the fire's loop request starts GUARD_POST on its node,
# loud at the camera focus (the listener sits eight cells behind it).
func _post_click_sound_path(t) -> void:
	if not FileAccess.file_exists("res://gamedata/audio.json"):
		t.skipped += 1
		return
	var ab = load("res://audio/AudioBank.gd").new()
	ab.load_manifest()
	var sp = load("res://audio/SfxPlayer.gd").new()
	t.root.add_child(sp)
	sp.setup(ab)
	var cam := Camera3D.new()
	t.root.add_child(cam)
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	var m = load("res://Main.gd").new()
	m.camera = cam
	m.audio = ab
	m.sfx_voices = sp
	m.guard_post = gp
	m.guard_order = r.go
	m.person_cmds = r.pc
	m.focus_cell = Vector2(50, 50)
	m.click_mode = "guardpost"
	sp.listener = Callable(m, "_sfx_attenuate")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("\"guardpost\":\n\t\t\t\t\t\t\t_place_guard_post(event.position"),
		"the left press in guardpost mode reaches _place_guard_post")
	t.check(src.contains("\t_guard_post_click(Vector2i(int(cell.x), int(cell.y)), keep)"),
		"...which hands the picked cell to _guard_post_click")
	var n0: int = sp.start_count
	m._guard_post_click(Vector2i(50, 50), true)
	t.eq(int(sp.start_count) - n0, 1, "placing a post starts one voice")
	t.check(sp._voice_event.has(36), "...BLDG_STAMP (36)")
	gp.cell_free = func(_c: Vector2i) -> bool: return false
	n0 = sp.start_count
	m._guard_post_click(Vector2i(60, 60), true)
	t.check(int(sp.start_count) - n0 == 1 and sp._voice_event.has(37), "a refused cell starts NOBLDG_STAMP (37)")
	var node := Node3D.new()
	t.root.add_child(node)
	var fid: int = int(gp.fire_at(Vector2i(50, 50))["id"])
	m._gp_flames[fid] = node
	n0 = sp.start_count
	m._guard_post_events([{"kind": "loop", "id": fid, "gx": 50, "gy": 50}])
	t.eq(int(sp.start_count) - n0, 1, "the fire's loop request starts a voice")
	t.check(sp._voice_event.has(192) and sp.has_sound(node), "...GUARD_POST (192), owned by the fire's node")
	var g: Array = m._sfx_attenuate(50.0, 50.0)
	t.check(g.size() == 3 and float(g[0]) > 0.85, "...at gain %s with the fire at the focus" % str(g))
	sp.stop_all()
	for n in [sp, cam, node]:
		t.root.remove_child(n)
		n.free()
	m.free()


# FUN_004ba9b0 keys "clear the queue" on the chain counter, not on Ctrl: the
# FIRST post after arming replaces what every selected follower was doing, even
# on a Ctrl (keep) click. Five selected, four of them busy: all five guard.
func _post_first_link_clears(t) -> void:
	var r := GuardStaged.Rig.new()
	var gp := _gp(r)
	var sel: Array = []
	for i in range(5):
		var p: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 30 + i, 40)
		if i > 0:                         # four busy: a walk, a gather...
			r.pc.push(p, PersonCommands.new_command(3 if (i & 1) == 0 else 7,
				{"x": 9000, "y": 9000}))
		sel.append(p)
	gp.reset_chain()
	var res := gp.click(r.pc, r.go, sel, Vector2i(50, 50), true)
	t.eq(int(res["ordered"]), 5, "a Ctrl-placed first post orders all five")
	var heads := 0
	for p in sel:
		var q: Array = p["cmds"]
		if q.size() == 1 and int(q[0]["type"]) == 0xb:
			heads += 1
	t.eq(heads, 5, "...each holds ONLY the guard order: the busy four's jobs were cleared (chain_n == 0)")
	t.eq(gp.chain_n, 1, "...and the chain counter is 1")
	var res2 := gp.click(r.pc, r.go, sel, Vector2i(60, 50), true)
	t.eq(int(res2["ordered"]), 5, "the next Ctrl-placed post is a chain link")
	t.eq((sel[0]["cmds"] as Array).size(), 2, "...appended behind the first")
	var mn := FileAccess.get_file_as_string("res://Main.gd")
	t.check(mn.contains("m == \"guardpost\") and guard_post != null:\n\t\t\tguard_post.reset_chain()"),
		"Main sends command 0x7a (reset_chain) when a building tile is armed (0x49d9eb)")


# Sub-state 1's arrival test reads +0x4f, the ROUTE destination. When the
# order's attack (sub-state 0) found nothing, the guard was still on the walk
# its first turn gave him; reading his own position as +0x4f stopped him dead
# up to eight cells short. He must walk on to the guard area without a halt.
func _guard_walks_on(t) -> void:
	var r := GuardStaged.Rig.new()
	var post := Vector2i(50, 50)
	var halts := [0]
	var far_halts := [0]
	r.go.halt = func(p) -> void:
		halts[0] += 1
		var d: int = maxi(absi(PopWorld.wrap_delta(int(p["gx"]), post.x)),
			absi(PopWorld.wrap_delta(int(p["gy"]), post.y)))
		if d > 3:
			far_halts[0] += 1
		p.erase("_goal")
		p["ordered"] = false
	var sel: Array = []
	for i in range(5):
		sel.append(r.spawn(Person.M_PERSON_BRAVE, 0, 36, 46 + 2 * i))
	for p in sel:
		r.go.order(r.pc, p, post)
	var sub1_far := 0
	for _i in range(40):
		r.step()
		for p in sel:
			var c: Dictionary = (p["cmds"] as Array)[0]
			var d: int = maxi(absi(PopWorld.wrap_delta(int(p["gx"]), post.x)),
				absi(PopWorld.wrap_delta(int(p["gy"]), post.y)))
			if int(c["gsub"]) != GuardOrder.S_FIGHT and d > 4:
				sub1_far += 1
	t.eq(far_halts[0], 0, "no guard is stopped more than three cells from the post on his way in")
	t.check(sub1_far > 0, "...(the attack did finish while they were still far: %d guard-turns)" % sub1_far)
	var near := 0
	for p in sel:
		if maxi(absi(PopWorld.wrap_delta(int(p["gx"]), post.x)),
				absi(PopWorld.wrap_delta(int(p["gy"]), post.y))) <= 2:
			near += 1
	t.eq(near, 5, "...and after 40 turns all five stand round it")
	var probe := GuardOrder.new()
	t.eq(probe.route_dest({"ordered": true, "ox": 3, "oy": 4}), Vector2i(3 * 512 + 256, 4 * 512 + 256),
		"route_dest: an ordered walker's +0x4f is his destination cell's centre")
	t.eq(probe.route_dest({"ordered": false, "ox": 3, "oy": 4}), null, "...and none when he stands")


# The ring pass's send-to-slot is FUN_004e9dd0 (0x4f0375): straight at the
# slot POINT, every turn the slot is 12 or more units away on either axis, and
# never while it is within 12. With a point mover the guards walk round the
# rotating ring instead of hopping between the cells it crosses.
func _ring_steer(t) -> void:
	var r := GuardStaged.Rig.new()
	var post := Vector2i(50, 50)
	var steers: Array = []
	r.go.pos_of = func(p) -> Vector2i:
		return Vector2i(int(p.get("px", int(p["gx"]) * 512 + 256)) & 0xffff,
			int(p.get("py", int(p["gy"]) * 512 + 256)) & 0xffff)
	r.go.steer = func(p, pt: Vector2i) -> bool:
		p["_steer"] = pt
		steers.append([p, pt])
		return true
	r.go.halt = func(p) -> void:
		p.erase("_goal")
		p.erase("_steer")
		p["ordered"] = false
	var sel: Array = []
	for i in range(5):
		var p: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 49 + (i % 3), 49 + (i / 3))
		p["px"] = int(p["gx"]) * 512 + 256
		p["py"] = int(p["gy"]) * 512 + 256
		sel.append(p)
	for p in sel:
		r.go.order(r.pc, p, post)
	var bad := 0
	var missing := 0
	var seen := 0
	var xs := {}
	var lag_sum := 0
	var lag_n := 0
	var gated := 0
	for turn in range(400):
		steers.clear()
		# The ring pass's GATE (0x4efcba..0x4efccc, rng_parity.md §3.4): with the
		# guard count unchanged and the ring IDLE when the pass began, the pass
		# ends before the per-guard block - nobody is re-pointed that turn.
		var was_idle := true
		var n_before := -1
		if not r.go.markers.is_empty():
			var mk0: Dictionary = r.go.markers.values()[0]
			was_idle = int(mk0["state"]) == GuardOrder.R_IDLE
			n_before = int(mk0["lastn"])
		r.step()
		if r.go.markers.is_empty():
			continue
		var mk: Dictionary = r.go.markers.values()[0]
		var slots: Array = mk["slots"]
		var skip: bool = was_idle and int(mk["lastn"]) == n_before
		if skip:
			gated += 1
			if not steers.is_empty():
				bad += 1                 # the gate let a re-point through
		for p in sel:
			var c: Dictionary = (p["cmds"] as Array)[0]
			if int(c["gsub"]) == GuardOrder.S_FIGHT or int(c["slot"]) < 0 or slots.is_empty():
				continue
			var sp: Vector2i = slots[int(c["slot"])]
			var at: Vector2i = r.go.pos_of.call(p)
			var mine: Array = steers.filter(func(e): return e[0] == p)
			var far := absi(((sp.x - at.x + 32768) & 0xffff) - 32768) >= 12 \
				or absi(((sp.y - at.y + 32768) & 0xffff) - 32768) >= 12
			if far and mine.is_empty() and not skip:
				missing += 1
			if not far and not mine.is_empty():
				bad += 1
			for e in mine:
				seen += 1
				if e[1] != sp:
					bad += 1
			if turn > 100:
				xs[at.x] = true
				lag_sum += maxi(absi(((sp.x - at.x + 32768) & 0xffff) - 32768),
					absi(((sp.y - at.y + 32768) & 0xffff) - 32768))
				lag_n += 1
		# a point mover: 60 units a turn straight at the steer point
		for p in sel:
			var g = p.get("_steer")
			if g == null:
				continue
			var at2: Vector2i = r.go.pos_of.call(p)
			var dx := (((g as Vector2i).x - at2.x + 32768) & 0xffff) - 32768
			var dy := (((g as Vector2i).y - at2.y + 32768) & 0xffff) - 32768
			var m := maxi(absi(dx), absi(dy))
			if m <= 60:
				p["px"] = (g as Vector2i).x
				p["py"] = (g as Vector2i).y
				p.erase("_steer")
			else:
				p["px"] = (at2.x + dx * 60 / m) & 0xffff
				p["py"] = (at2.y + dy * 60 / m) & 0xffff
			r.ppl.move_to(p, (int(p["px"]) >> 9) & 127, (int(p["py"]) >> 9) & 127)
	t.check(seen > 50, "the ring pass steers guards at their slots (%d steers)" % seen)
	t.eq(bad, 0, "...every steer is at the guard's own slot POINT, and none while he is within 12 of it")
	t.eq(missing, 0, "...and every guard 12+ units off his slot is re-pointed that turn, unless the gate skipped the pass")
	t.check(gated > 0, "the gate skipped some IDLE turns with the count unchanged (%d)" % gated)
	t.check(xs.size() > 40, "the guards stand on many points, not cell centres (%d distinct x)" % xs.size())
	var lag: int = lag_sum / maxi(lag_n, 1)
	t.check(lag < 0x100, "...and follow the turning ring within half a cell (mean lag %d units)" % lag)


# A player's order to people on guard duty REPLACES the guard order
# (FUN_00444f60: 0x435c40 clears each selected queue, 0x435cb0 attaches the new
# record), and everyone not in a duel/melee (states 0x19 / 0x1d) is reset to
# his default state at once and runs it. A fighter keeps fighting and runs it
# when his fight releases him.
func _order_leaves_post(t) -> void:
	var M = load("res://Main.gd")
	var m = M.new()
	var r := GuardStaged.Rig.new()
	m.world = r.w
	m.people = r.ppl
	m.combat = r.cb
	m.person_cmds = r.pc
	m.guard_order = r.go
	m._engine_walker = false
	var post := Vector2i(50, 50)
	var sel: Array = []
	for i in range(3):
		var p: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 49 + i, 50)
		p["kind"] = "brave"
		p["selected"] = true
		p["node"] = Node3D.new()             # _selected_units wants a live node
		r.go.order(r.pc, p, post)
		sel.append(p)
	r.run(30)
	var foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 60, 50)
	foe["kind"] = "brave"
	m.units = sel.duplicate()
	m.units.append(foe)
	sel[2]["fight"] = 99                   # as if in a melee (state 0x1d)
	var n: int = m._order_selection(60, 50)
	t.eq(n, 3, "the attack order reaches all three guards")
	var free := 0
	for p in [sel[0], sel[1]]:
		if not PersonCommands.has_command(p) and p.get("attack") == foe and bool(p.get("ordered", false)):
			free += 1
	t.eq(free, 2, "...the two not fighting drop the guard order and go for the enemy at once")
	t.check(not PersonCommands.has_command(sel[2]), "...the fighter's guard order is replaced too")
	t.check(sel[2].has("post_fight"), "...and he holds the new order through his fight")
	if not sel[2].has("post_fight"):
		return
	sel[2]["fight"] = 0
	m._post_fight_order(sel[2], sel[2]["post_fight"])
	t.check(sel[2].get("attack") == foe and bool(sel[2].get("ordered", false)),
		"...which he runs when the fight releases him")
	var mn := FileAccess.get_file_as_string("res://Main.gd")
	t.check(mn.contains("var pf = p.get(\"post_fight\")"), "Main's \"released\" handler runs the held order")
	for p in sel:
		(p["node"] as Node3D).free()
	m.free()


# A replayed order packet carries its command (`a & 0xffff`, handed by
# FUN_00444f60 to FUN_00435780 as the ring record's kind): a recorded MOVE (3)
# onto a cell an enemy stands on stays a MOVE, where a live click there picks
# the directed attack (0x1c). Rolling demo 5's shaman was ordered on in her
# balloon this way at turn 9443 and must not start a fight from the basket.
func _recorded_move_onto_foe(t) -> void:
	var M = load("res://Main.gd")
	for kind in [-1, PersonCommands.CMD_MOVE]:
		var m = M.new()
		var r := GuardStaged.Rig.new()
		m.world = r.w
		m.people = r.ppl
		m.combat = r.cb
		m.person_cmds = r.pc
		m._engine_walker = false
		var p: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
		p["kind"] = "brave"
		p["selected"] = true
		p["node"] = Node3D.new()
		var foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 60, 50)
		foe["kind"] = "brave"
		m.units = [p, foe]
		var n: int = m._order_selection(60, 50, kind)
		t.eq(n, 1, "kind %d: the order reaches the selected brave" % kind)
		if kind == PersonCommands.CMD_MOVE:
			t.check(p.get("attack") == null, "a recorded MOVE onto an enemy's cell is no attack")
			t.check(bool(p.get("ordered", false)) and int(p.get("ox", -1)) == 60,
				"...he is moved to the cell")
		else:
			t.check(p.get("attack") == foe, "a live order onto an enemy's cell is the attack (0x1c)")
		(p["node"] as Node3D).free()
		m.free()
