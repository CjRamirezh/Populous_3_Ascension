extends RefCounted
#
# Work package WP09 (docs/gap-register.md, "Guard towers, guard posts, prison,
# spies and preachers"): the rows closed by reading D3DPopTB.exe, each held to
# the arithmetic its doc names.

const GS = preload("res://tests/guard_staged.gd")
const Person = preload("res://sim/Person.gd")
const FireWarriors = preload("res://sim/FireWarriors.gd")
const Constants = preload("res://sim/GameConstants.gd")


func run(t) -> void:
	_fw_guard_square(t)
	_wave_rearm(t)
	_post_model_worlds(t)
	_place_cursor(t)
	_scatter_bloodlust(t)
	_preach_reveal(t)
	_post_rocks(t)
	_spy_popup_exposure(t)
	_reload_types(t)
	_tower_held_frame(t)
	_prison_attack(t)
	_set_fire_len(t)
	_listener_seated(t)
	_wiring(t)


# WP09-01: a firewarrior in a guard order picks with FUN_0051d0b0 over the
# ORDER's square (combat.md 21.2), and his own scan is shut by the gate
# FUN_004d44e0 while his current command is 0xb (combat.md 22.3).
func _fw_rig() -> Array:
	var r = GS.Rig.new()
	var c := Constants.new()
	c.load_file()
	var fw = FireWarriors.new(r.ppl, r.w, r.cb, c)
	return [r, fw]


func _fw_run(r, fw, foe: Dictionary, n: int) -> int:
	var shots := 0
	var home := Vector2i(int(foe["gx"]), int(foe["gy"]))
	for _i in range(n):
		# The foe is pinned where it was put (its own scan would walk it in).
		foe["attack"] = null
		foe.erase("atk")
		if Vector2i(int(foe["gx"]), int(foe["gy"])) != home:
			r.ppl.move_to(foe, home.x, home.y)
		foe.erase("_goal")
		foe["ordered"] = false
		r.step()
		fw.shots_turn()
		for e in fw.events:
			if String(e["kind"]) == "shot":
				shots += 1
	return shots


func _fw_guard_square(t) -> void:
	# A foe 4 cells north of the guard cell: outside the order's 7x7 square and
	# the marker's 7x7 search, but well inside the firewarrior's own reach.
	var rr := _fw_rig()
	var r = rr[0]
	var fw = rr[1]
	var g: Dictionary = r.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, 50, 50)
	var foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 50, 54)
	foe["health"] = 30000
	foe["max_health"] = 30000
	r.go.order(r.pc, g, Vector2i(50, 50))
	var shots := _fw_run(r, fw, foe, 240)
	t.eq(shots, 0, "a guarding firewarrior does not shoot a foe outside the ORDER's 7x7 square (his own scan is gated off)")
	# The same foe, but the firewarrior NOT guarding: his own scan fires.
	var rr2 := _fw_rig()
	var r2 = rr2[0]
	var fw2 = rr2[1]
	r2.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, 50, 50)
	var foe2: Dictionary = r2.spawn(Person.M_PERSON_BRAVE, 1, 50, 54)
	foe2["health"] = 30000
	foe2["max_health"] = 30000
	t.check(_fw_run(r2, fw2, foe2, 240) > 0, "control: an idle firewarrior's own scan shoots that foe")
	# A foe inside the order's square is picked by the ORDER, shot, and the
	# guard goes back to his slot afterwards (the attack ends per target).
	var rr3 := _fw_rig()
	var r3 = rr3[0]
	var fw3 = rr3[1]
	var g3: Dictionary = r3.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, 50, 50)
	var foe3: Dictionary = r3.spawn(Person.M_PERSON_BRAVE, 1, 52, 50)
	foe3["health"] = 30000
	foe3["max_health"] = 30000
	r3.go.order(r3.pc, g3, Vector2i(50, 50))
	r3.step()
	t.check(g3.has("atk") and bool(g3["atk"].get("fw_picked", false)),
		"the first turn of the order picks the foe in its square (FUN_0051d0b0)")
	t.check(g3.get("fw_target") == foe3, "...and that foe is his target")
	var shots3 := _fw_run(r3, fw3, foe3, 120)
	t.check(shots3 > 0, "...and he shoots it (%d shots)" % shots3)


# WP09-02: the guard's "waved already" bit (+0x76 & 0x80) is cleared by EVERY
# person-state entry (FUN_004d2740, `and word [+0x76], 0xf51f` at 0x4d282a), so
# a fight and back re-arms his wave; staying in his order keeps it set.
func _wave_rearm(t) -> void:
	var r = GS.Rig.new()
	var g: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
	r.go.order(r.pc, g, Vector2i(50, 50))
	r.step()
	var c: Dictionary = (g["cmds"] as Array)[0]
	c["f76"] = int(c["f76"]) | 0x80 | 0x20
	r.step()
	t.check((int(c["f76"]) & 0x80) != 0, "waved bit survives turns in the same state")
	g["fight"] = 1
	r.go.step(g, c)
	g["fight"] = 0
	t.eq(int(c["f76"]) & 0xa0, 0, "a fight (a state entry) clears 0x80 and 0x20 (mask 0xf51f)")
	c["f76"] = int(c["f76"]) | 0x80
	r.go.step(g, c)
	g["state"] = Person.STATE_STUNNED
	r.go.step(g, c)
	t.eq(int(c["f76"]) & 0x80, 0, "...and so does any other state change")


# WP09-03: the Guard Post fire is engine model 7 (0x500ca8). In every objects
# world a shipped level selects (header byte +97), the world remap resolves it
# to a real world-0 model, so Main's obj000 fallback is never taken.
func _post_model_worlds(t) -> void:
	const ModelIds = preload("res://render/ModelIds.gd")
	const GuardPost = preload("res://sim/GuardPost.gd")
	var worlds := {}
	var d := DirAccess.open("res://gamedata")
	for f in d.get_files():
		if f.begins_with("levl") and f.ends_with(".hdr") and f != "levl9990.hdr":
			var b := FileAccess.get_file_as_bytes("res://gamedata/" + f)
			if b.size() > 97:
				worlds[int(b[97])] = true
	t.check(worlds.size() >= 5, "level headers read (%d objects worlds)" % worlds.size())
	for w in worlds.keys():
		var idx := ModelIds.world0_index(GuardPost.MODEL_ID, int(w))
		t.check(idx >= 0, "objects world %d resolves the Guard Post's engine model 7 (got %d)" % [w, idx])
	t.check(not worlds.has(1) and not worlds.has(8), "no shipped level selects objects world 1 or 8")


# WP09-04: the reader of `[0x89c661] & 0x200000` is the mode-7 (building
# placement) cursor, FUN_00524cf0 at 0x524dd7 (`test byte [0x89c663], 0x20`),
# plus the ordinary building's click arm 0x4acc23. The bit is cleared every
# frame first (0x4b8f6d) and set by a refusing preview.
func _place_cursor(t) -> void:
	const ActionCursor = preload("res://ui/ActionCursor.gd")
	const GuardPost = preload("res://sim/GuardPost.gd")
	const BuildingTypes = preload("res://sim/BuildingTypes.gd")
	var bt = BuildingTypes.new()
	bt.load_file()
	var want := {1: 58, 4: 59, 5: 62, 6: 63, 7: 60, 8: 61, 13: 64, 15: 65, 17: 66}
	for sub in want:
		t.eq(bt.raw_u16(sub, 0x10, 0), want[sub], "typerec[+0x10] of building %d is POINT0-0 %d" % [sub, want[sub]])
		t.check(ActionCursor.BUILD_GLYPH_NAMES.has(int(want[sub])), "...and that glyph has a file name")
	var a := ActionCursor.placement_cursor(66, true, false)
	t.check(not bool(a["refused"]), "a free preview over the world: no slash")
	t.eq(a["refuse"], Vector2i(13, 11), "the slash sits at (+0xd, +0xb) (0x524dff / 0x524e07)")
	t.check(bool(ActionCursor.placement_cursor(66, true, true)["refused"]), "a refusing preview: the slash")
	t.check(bool(ActionCursor.placement_cursor(66, false, false)["refused"]), "off the map: the slash (0x524dee)")
	# The Guard Post preview's bit is this frame's verdict.
	var gp := GuardPost.new()
	var r = GS.Rig.new()
	gp.world = r.w
	gp.people = r.ppl
	gp.cell_view = func(c: Vector2i) -> Dictionary:
		return {"class": 1 if c == Vector2i(9, 9) else 0, "flags": 0, "things": [], "alt": 100}
	gp.update_preview(Vector2i(9, 9), true)
	var refused_here: bool = gp.preview_blocked
	t.check(refused_here, "a water cell under the Guard Post preview sets the bit (0x4b90e4)")
	gp.update_preview(Vector2i(9, 9), false)
	t.check(not gp.preview_blocked, "off the map the bit is clear (cleared first, 0x4b8f6d; refused %s on water)" % str(refused_here))


# WP09-05: state 0x2b's first turn doubles the rolled speed under Bloodlust
# (`if (+0x16 & 8) speed *= 2`, FUN_004e2fe0, combat.md 22.11).
func _scatter_bloodlust(t) -> void:
	var speeds := []
	for bl in [false, true]:
		var r = GS.Rig.new()
		var p: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 50, 50)
		if bl:
			p["flags3"] = int(p["flags3"]) | Person.FLAG3_BLOODLUST
		r.ppl.seed = 1234
		r.ppl.set_state(p, Person.STATE_SCATTER)
		speeds.append(int(p["speed"]))
	t.check(speeds[0] > 0, "a scattering brave rolls a walk speed (%d)" % speeds[0])
	t.eq(speeds[1], speeds[0] * 2, "...and the same roll is doubled under Bloodlust")


# WP09-06: a sermon sweep that catches anyone calls FUN_004da170(self) at
# 0x43ab62 — an INVISIBLE preacher is revealed (bit cleared, sound 0x35).
func _preach_reveal(t) -> void:
	const People = preload("res://sim/People.gd")
	const Combat = preload("res://sim/Combat.gd")
	const Preaching = preload("res://sim/Preaching.gd")
	var c = Constants.new()
	c.load_file()
	var w = t._spell_flat_world(400)
	var ppl = People.new(c)
	ppl.wild.world = w
	var cb = Combat.new(ppl, w, c)
	var pr = Preaching.new(ppl, cb, c)
	var me: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 0, 40, 40)
	for inv in [false, true]:
		var foe: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
		me["flags2"] = int(me.get("flags2", 0)) | (Person.FLAG2_INVISIBLE if inv else 0)
		me["invisible_turns"] = 200 if inv else 0
		pr.events.clear()
		var n: int = pr._sweep_tail(me)
		var rev := 0
		for e in pr.events:
			if String(e["kind"]) == "reveal":
				rev += 1
				t.eq(int(e["event"]), 0x35, "...the reveal plays event 0x35 (Invisoff)")
		t.check(n > 0, "the sweep catches the brave beside him (%d)" % n)
		if inv:
			t.eq(rev, 1, "an invisible preacher whose sweep catches someone is revealed")
			t.eq(int(me["flags2"]) & Person.FLAG2_INVISIBLE, 0, "...his invisibility bit cleared")
			t.eq(int(me["invisible_turns"]), 0, "...and its countdown stopped")
		else:
			t.eq(rev, 0, "a visible preacher: no reveal")
		ppl.remove(foe) if ppl.has_method("remove") else ppl.list.erase(foe)


# WP09-09: a Volcano rock (scenery 5/13) on a cell refuses a Guard Post there.
func _post_rocks(t) -> void:
	const GuardPost = preload("res://sim/GuardPost.gd")
	var rocks := [{"x": 20 * 512 + 100, "y": 30 * 512 + 400}]
	var on := GuardPost.rock_things(rocks, Vector2i(20, 30))
	t.eq(on.size(), 1, "a rock is listed on the cell under its point")
	t.eq(GuardPost.rock_things(rocks, Vector2i(21, 30)).size(), 0, "...and on no other cell")
	var land := {"flags": 0, "class": 0, "bld": 0, "half": 15, "things": on}
	t.check(not GuardPost.site_free(land, false), "a Volcano rock's cell refuses the post")
	land["things"] = []
	t.check(GuardPost.site_free(land, false), "...the same cell without it is free")


# WP09-12: a disguised enemy spy is exposed by the POPUP opener FUN_0047ae00
# (0x47b1d0's person arm: owner != local and apparent == local), reached from
# the hover rest (0x508ff2) and the right-click query (0x4aca36) - not by the
# left-click select. A click with followers selected becomes the 0x1c attack.
func _spy_popup_exposure(t) -> void:
	const MainScript = preload("res://Main.gd")
	const Spy = preload("res://sim/Spy.gd")
	var spy := {"subtype": Spy.SPY, "owner": 1}
	Spy.disguise(spy, 0, 0)
	t.check(MainScript.spy_exposed_by_popup(spy, 0), "a red spy passing for blue is exposed by blue's popup opener")
	Spy.disguise(spy, 0, 5)
	t.check(not MainScript.spy_exposed_by_popup(spy, 0), "...not while his countdown runs (apparent = true owner)")
	Spy.disguise(spy, 2, 0)
	t.check(not MainScript.spy_exposed_by_popup(spy, 0), "...nor one passing for a third tribe")
	var own := {"subtype": Spy.SPY, "owner": 0}
	t.check(not MainScript.spy_exposed_by_popup(own, 0), "...nor our own spy")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var f0 := src.find("func _click_select")
	var body := src.substr(f0, src.find("\nfunc ", f0 + 10) - f0)
	t.check(f0 >= 0 and not body.contains("Spy.unmask"), "the left-click select does not unmask (0x47b1d0's only caller is the popup opener)")
	for fn in ["func _tick_popup_rest", "func _query_popup"]:
		var a := src.find(fn)
		var b := src.substr(a, src.find("\nfunc ", a + 10) - a)
		t.check(a >= 0 and b.contains("_popup_spy_exposed("), "%s runs 0x47b1d0's spy arm" % fn)


# WP09-13: FUN_004d42a0 counts +0xb2 down as a RELOAD only for a type whose
# record byte +0x2c (0x5a7090 + 50*subtype) has 0x40 - the firewarrior alone -
# so the spy's disguise in the same byte is never touched by it.
func _reload_types(t) -> void:
	var d = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/building_types.json"))
	var withbit := []
	for k in d["persons"]:
		var raw := String(d["persons"][k].get("raw", ""))
		if raw.length() >= 0x2d * 2 and (raw.substr(0x2c * 2, 2).hex_to_int() & 0x40) != 0:
			withbit.append(int(k))
	t.eq(withbit, [Person.M_PERSON_SUPER_WARRIOR], "only the firewarrior's type has the reload bit 0x40 at +0x2c")


# WP09-14: the tower man's held frame. L = frames*(step+1) kind-2 passes from
# FUN_004d3250's (cnt 1, frame 0) - checked against UnitSprite.kind2_pass, the
# stepper the sprites run.
func _tower_held_frame(t) -> void:
	const TowerOccupant = preload("res://sim/TowerOccupant.gd")
	const UnitSprite = preload("res://render/UnitSprite.gd")
	for frames in [2, 3, 6, 8]:
		for step in [0, 1, 2]:
			var c := Vector2i(1, 0)
			for _i in range(frames * (step + 1)):
				var r := UnitSprite.kind2_pass(c.x, c.y, step, frames)
				c = r
			t.eq(TowerOccupant.held_frame(frames, step), c.y,
				"held frame, %d frames step %d, matches the sprite stepper" % [frames, step])
	t.eq(TowerOccupant.held_frame(6, 0), 5, "step 0 (the sits, the shaman's stand): the LAST frame")
	t.eq(TowerOccupant.held_frame(6, 1), 0, "step 1 (the firewarrior's selector 18): frame 0")


# WP09-16 / WP09-27: attacking a Magical Prison (FUN_0051a2a0 case 3, a8
# 0x34 / 0x35, prison.md 3): a ring walk to typerec[+0x22] = 360 from the
# prison's cell centre (pushed out of any building cell), then the shake for
# nothing - the stone prison takes no damage.
func _prison_attack(t) -> void:
	const People = preload("res://sim/People.gd")
	const Combat = preload("res://sim/Combat.gd")
	const Buildings = preload("res://sim/Buildings.gd")
	const BAtk = preload("res://sim/BuildingAttack.gd")
	const ModelIds = preload("res://render/ModelIds.gd")
	var c = Constants.new()
	c.load_file()
	var w = t._spell_flat_world(400)
	var ppl = People.new(c)
	ppl.wild.world = w
	var bl = Buildings.new(c)
	var model := ModelIds.building_model(0x13, 2, 0)
	t.check(model != "", "the prison has a model (%s)" % model)
	bl.register(5, model, 40, 40, 0, 0x13, 2)
	var cb = Combat.new(ppl, w, c)
	cb.buildings = bl
	t.eq(bl.types.strike_offset(0x13), 360, "the prison's typerec[+0x22] is 360 (word 0x5a77ee)")
	# The ring point: cell centre + polar(ang, 360), out of the footprint.
	var occ := func(cx: int, cy: int) -> bool: return bl.building_on_cell(cx, cy) >= 0
	for ang in [0, 0x200, 0x400, 0x600, 0x123]:
		var pt := BAtk.ring_point(40 * 512 + 100, 40 * 512 + 300, ang, 360, occ)
		t.check(bl.building_on_cell((pt.x >> 9) & 127, (pt.y >> 9) & 127) < 0,
			"angle 0x%x: the ring point is off the prison's footprint (%s)" % [ang, str(pt)])
	var none := func(_cx: int, _cy: int) -> bool: return false
	var o: Vector2i = Combat.offset(0x123, 360)
	t.eq(BAtk.ring_point(40 * 512 + 100, 40 * 512 + 300, 0x123, 360, none),
		Vector2i(40 * 512 + 256 + o.x, 40 * 512 + 256 + o.y),
		"...from the prison's CELL CENTRE, not its point (0x51b44c / 0x51b461)")
	# A brave told to attack it (0x13): no door walk, the ring, then the shake.
	var br: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 44)
	br["px"] = 40 * 512 + 256
	br["py"] = 44 * 512 + 256
	cb.building_attack.start(br, 5, BAtk.CMD_ATTACK_PLACE)
	var seq: Array = []
	var shook := false
	for _i in range(200):
		br["phase"] = (int(br["phase"]) + 1) & 0xff
		cb.turn()
		# Main's cell walker stand-in: a walk event puts him on that cell.
		for e in cb.events:
			if String(e.get("kind", "")) == "walk" and is_same(e["person"], br):
				ppl.move_to(br, int(e["gx"]), int(e["gy"]))
				br["px"] = int(e["gx"]) * 512 + 256
				br["py"] = int(e["gy"]) * 512 + 256
		cb.events.clear()
		var a8 := int(br["batk"]["a8"]) if br.has("batk") else -1
		if seq.is_empty() or int(seq[-1]) != a8:
			seq.append(a8)
		if bool(bl.items[5].get("shaking", false)):
			shook = true
	t.eq(seq.slice(0, 2), [BAtk.A8_RING, BAtk.A8_CAGE],
		"a prison's attacker goes straight to the ring (0x34), never the door, then 0x35 (%s)" % str(seq))
	t.eq(String(br.get("fanim", "")), "work", "...and works at it (FUN_004d50d0)")
	t.check(shook, "...the prison shakes (FUN_00407810(b, 6))")
	t.check(bool(bl.items[5].get("attacked", false)), "...and is marked attacked")
	t.eq(int(bl.items[5].get("dmg", 0)), 0, "...but takes no damage: stone (FUN_00409140)")
	# WP02-21: the prison falls -> FUN_0040c3a0: its 0x13 attackers standing on
	# its SHAPES cells cheer (state 0x29 via Main) and stay selectable.
	var cells: Array = br["batk"].get("prison_cells", [])
	t.check(cells.size() > 1, "a clicked prison attack remembers the prison's SHAPES cells (%d)" % cells.size())
	var on_shape := Vector2i(int(br["gx"]), int(br["gy"])) in cells
	t.check(on_shape, "the ring attacker stands on one of them (%d,%d)" % [int(br["gx"]), int(br["gy"])])
	var prison_cells: Array = bl.shape_cells_abs(bl.items[5])
	bl.unregister(5)
	# S8: inside the teardown (FUN_00403860 -> FUN_0040c3a0), not on his next
	# turn: Main calls prison_teardown on the "destroyed" event.
	var cheer: Array = cb.building_attack.prison_teardown(5, prison_cells)
	t.eq(cheer.size(), 1, "the fallen prison's attacker is sent to celebrate at the teardown (prison_cheer)")
	cb.events.clear()
	br["phase"] = (int(br["phase"]) + 1) & 0xff
	cb.turn()
	t.eq(cb.events.filter(func(e): return String(e.get("kind", "")) == "prison_cheer").size(), 0,
		"...and his next turn sends him nowhere again")
	if cheer.size() == 1:
		t.check(bool(cheer[0]["celebrate"]), "...a free man celebrates (not +0x0e & 0x10)")
	t.check(not br.has("batk"), "...his command is ended (FUN_00436ca0)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("building_attack.prison_teardown("),
		"Main runs FUN_0040c3a0 on the prison's destroyed event")
	var a := src.find("\"prison_cheer\":")
	var body := src.substr(a, 600)
	t.check(a >= 0 and body.contains("celebration.enter(") and body.contains("~Person.FLAG2_NOT_SELECTABLE"),
		"Main turns prison_cheer into the 0x29 entry and clears the selectability bit (0x40c4ab)")


# WP09-20: the sabotage strike's countdown is one play of anim 0x65
# (0x439fd1..0x43a010: frames * (selector[+3] + 1)), which is what the spy's
# set_fire row hands PersonCommands.
func _set_fire_len(t) -> void:
	const People = preload("res://sim/People.gd")
	const Combat = preload("res://sim/Combat.gd")
	const PersonCommands = preload("res://sim/PersonCommands.gd")
	var c = Constants.new()
	c.load_file()
	var w = t._spell_flat_world(400)
	var cb = Combat.new(People.new(c), w, c)
	var n: int = cb.anim_id_len(0x65)
	t.check(n > 0, "anim 0x65 has a length (%d turns)" % n)
	t.eq(cb.anim_len(Person.M_PERSON_SPY, PersonCommands.SET_FIRE_ACTION), n,
		"the spy's set_fire row is anim 0x65's one play (0x439fd1 pushes 0x65)")


# WP09-23 / WP09-26: the seated listener, FUN_004d83b0 sub-states 2..5
# (0x4d8ac8..0x4d8cba): face the preacher; on a 16th turn an even game-RNG
# draw starts the *_SIT anim (+0xaa = one play); when it runs out the sit is
# held on its last frame and his wood dropped as piles; then nothing.
func _listener_seated(t) -> void:
	const People = preload("res://sim/People.gd")
	const Combat = preload("res://sim/Combat.gd")
	const Preaching = preload("res://sim/Preaching.gd")
	const TowerOccupant = preload("res://sim/TowerOccupant.gd")
	var c = Constants.new()
	c.load_file()
	var w = t._spell_flat_world(400)
	var ppl = People.new(c)
	ppl.wild.world = w
	var cb = Combat.new(ppl, w, c)
	var pr = Preaching.new(ppl, cb, c)
	var poses: Array = []
	var drops := [0]
	pr.anim_pose = func(lp: Dictionary, hold: bool) -> void: poses.append(hold)
	pr.drop_wood = func(lp: Dictionary) -> void: drops[0] += int(lp.get("carrying", 0))
	var me: Dictionary = ppl.spawn(Person.M_PERSON_RELIGIOUS, 0, 40, 40)
	var v: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 42, 40)
	v["carrying"] = 250
	pr._enter_listen(v)
	t.eq(String(v["fanim"]), "", "the listening state's entry plays no anim (FUN_004d8300): he is not sitting yet")
	v["lsub"] = 2
	v["phase"] = 1
	pr._seat_rest(v, me)
	t.eq(int(v["lsub"]), 3, "sub 2 -> 3 at once")
	t.eq(int(v["facing"]), Combat.bearing(-1024, 0), "...facing the preacher (FUN_00586074(dx, -dy))")
	# Sub 3: only on a turn with phase & 0xf == 0, and then only on an even draw.
	var turns := 0
	var ph := 1
	while int(v["lsub"]) == 3 and turns < 2000:
		v["phase"] = ph & 0xff
		var before: int = ppl.seed
		pr._seat_rest(v, me)
		if (ph & 0xf) != 0:
			t.check(ppl.seed == before, "...no RNG draw off the 16-turn tick") if turns < 20 else null
		ph += 1
		turns += 1
	t.eq(int(v["lsub"]), 4, "a 16th-turn even draw takes him to 4")
	t.eq(String(v["fanim"]), "sit", "...the SIT anim (row 13)")
	var L: int = cb.anim_id_len(TowerOccupant.entry_anim(Person.M_PERSON_BRAVE))
	t.eq(int(v["l_aa"]), L & 0xff, "...+0xaa = one play (%d)" % L)
	var n4 := 0
	while int(v["lsub"]) == 4 and n4 < 600:
		pr._seat_rest(v, me)
		n4 += 1
	t.eq(n4, L, "sub 4 lasts one play of the sit (%d turns)" % L)
	t.eq(int(v["lsub"]), 5, "...then 5")
	t.eq(poses, [false, true], "...the sit restarted, then held (its last frame)")
	t.eq(drops[0], 250, "...and the wood he carried is dropped (FUN_004d58c0's loop)")
	for _i in range(40):
		pr._seat_rest(v, me)
	t.eq(int(v["lsub"]), 5, "sub 5 does nothing: he sits")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("int(u.get(\"lsub\", -1)) == 5") and src.contains("frame_total() - 1"),
		"Main holds a sub-5 listener's sit on its last frame (0x4d8c6e)")


# WP09-18 / 24 / 25: the decoded constants reach their consumers, and the
# tower pick veto is on every sprite pick.
func _wiring(t) -> void:
	const GuardPost = preload("res://sim/GuardPost.gd")
	const TowerOccupant = preload("res://sim/TowerOccupant.gd")
	const People = preload("res://sim/People.gd")
	const Combat = preload("res://sim/Combat.gd")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	# Every person pick is PICK A, the frame-box pick, which applies the veto.
	var a0 := src.find("func _person_box_pick")
	var b0 := src.substr(a0, src.find("\nfunc ", a0 + 10) - a0)
	t.check(a0 >= 0 and b0.contains("pick_vetoed("), "_person_box_pick applies FUN_004de610's veto (any tribe)")
	for fn in ["func _person_at_screen", "func _unit_at_screen"]:
		var a := src.find(fn)
		var body := src.substr(a, src.find("\nfunc ", a + 10) - a)
		t.check(a >= 0 and body.contains("_frame_box_pick("), "%s is PICK A (_frame_box_pick), so the veto holds" % fn)
	# The fire's loop request carries the call's flags 0x40 (0x502ffe), and Main
	# keys the loop on them.
	var r = GS.Rig.new()
	var gp := GuardPost.new()
	gp.world = r.w
	gp.people = r.ppl
	gp.cell_view = func(_c: Vector2i) -> Dictionary:
		return {"class": 0, "flags": 0, "things": [], "half": 15}
	gp.create_fire(Vector2i(30, 30), false)
	gp.events.clear()
	gp.turn()
	var loops: Array = gp.events.filter(func(e): return String(e["kind"]) == "loop")
	t.check(not loops.is_empty() and int(loops[0].get("flags", 0)) == GuardPost.SOUND_FLAGS,
		"the fire's loop request carries flags 0x40 (%s)" % str(loops))
	t.check(src.contains("& GuardPost.SOUND_FLAGS) != 0") and src.contains("GuardPost.PUFF_TAIL + (k - GuardPost.PUFF_FLY_TURNS)"),
		"Main reads SOUND_FLAGS for the loop and PUFF_TAIL for the puff's last three sprites")
	t.eq(GuardPost.PUFF_TAIL, GuardPost.PUFF_FIRST + GuardPost.PUFF_FLY_TURNS,
		"the tail anim starts where the four flying turns end (0x13a + 4)")
	# The tower firewarrior's scan bonus and the shot lift.
	var c = Constants.new()
	c.load_file()
	var ppl = People.new(c)
	var cb = Combat.new(ppl, t._spell_flat_world(0), c)
	var fwp: Dictionary = ppl.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, 20, 20)
	var r0: int = cb.scan_radius(fwp, 1)
	fwp["tower"] = 1
	var r1: int = cb.scan_radius(fwp, 1)
	t.eq(r1, (r0 & ~1) + TowerOccupant.TOWER_SCAN_BONUS | 1,
		"a firewarrior on a tower scans TOWER_SCAN_BONUS (+4) further (0x5200cb): %d -> %d" % [r0, r1])
	var fsrc := FileAccess.get_file_as_string("res://sim/FireWarriors.gd")
	t.check(fsrc.count("gz + TowerOccupant.SHOT_LIFT") == 2, "both shot creates lift by SHOT_LIFT (0x4bbcf0's + 0x10)")
