extends RefCounted
#
# Levl2079's script-cloned obelisks (docs/engine/decodes/worship.md section 3.4,
# 5.1): a trigger's fire clones head and trigger templates, the cloned pair is
# linked in either creation order and is worshippable; a head's help tip is
# chosen by its tag byte and its trigger (FUN_004f0f90, 0x4f10c2); a teleport
# moves the engine point with the person. run_tests.gd's test_tutorial_heads
# hands itself in as `t`.

const LevelObjects = preload("res://sim/LevelObjects.gd")
const Worship = preload("res://sim/Worship.gd")
const SpellCharges = preload("res://sim/SpellCharges.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PersonSpells = preload("res://sim/PersonSpells.gd")


func run(t) -> void:
	print("\n[tutorial heads: a fire clones a head and its trigger]")
	_clone(t, [2, 3])
	_clone(t, [3, 2])
	print("\n[tutorial heads: the head tip table]")
	_tips(t)
	print("\n[tutorial heads: levl2079 tags and strings]")
	_level(t)
	print("\n[tutorial heads: Main reaches the clone and the tip]")
	_reach(t)
	print("\n[tutorial heads: a teleport moves the engine point]")
	_teleport(t)


func _pos(c: int) -> Dictionary:
	return {"x": c, "y": c, "px": c * 512 + 256, "py": c * 512 + 256}


# The bootstrap trigger (slot 1, cell 10) refs a trigger template and a head
# template (slots 2, 3 at cell 40), in the order `refs` gives. Fire it from outside.
func _clone(t, refs: Array) -> void:
	var w = t._spell_flat_world(300)
	var ppl = People.new()
	var boot := {"slot": 1, "cat": LevelObjects.CAT_SITE, "type": 6, "owner": 0, "angle": 0,
		"trig_type": 0, "radius": 1, "rand_gate": 0, "uses": 1, "need": 1,
		"refs": [refs[0], refs[1], 0, 0, 0, 0, 0, 0, 0, 0], "threshold": 8,
		"start_inactive": 0, "to_leader": 0, "growth": 4}
	boot.merge(_pos(10))
	var tmpl_t := {"slot": 2, "cat": LevelObjects.CAT_SITE, "type": 6, "owner": 0, "angle": 0,
		"trig_type": 3, "radius": 1, "rand_gate": 0, "uses": 1, "need": 1,
		"refs": [0, 0, 0, 0, 0, 0, 0, 0, 0, 0], "threshold": 8,
		"start_inactive": 0, "to_leader": 0, "growth": 4}
	tmpl_t.merge(_pos(40))
	var tmpl_h := {"slot": 3, "cat": LevelObjects.CAT_SCENERY, "type": 9, "owner": 255,
		"angle": 0, "head_tag": 2}
	tmpl_h.merge(_pos(40))
	var wr = Worship.new()
	wr.world = w
	wr.people = ppl
	wr.charges = SpellCharges.new(null)
	wr.setup([boot, tmpl_t, tmpl_h])
	t.check(wr.is_template(3) and wr.is_template(2), "clone %s: both are dormant templates" % str(refs))
	t.check(wr.heads.is_empty(), "clone %s: no head stands before the fire" % str(refs))
	wr.turn()
	var trig: Dictionary = wr.triggers[0]
	trig["ext_fire"] = true
	var kinds: Array = []
	for e in wr.turn():
		kinds.append(String(e["kind"]))
	t.check(kinds.has("clone_trigger") and kinds.has("clone_head"),
		"clone %s: the fire emits clone_trigger and clone_head (%s)" % [str(refs), str(kinds)])
	t.check(wr.heads.has(3), "clone %s: the head exists, under its template's slot" % str(refs))
	if not wr.heads.has(3):
		return
	var h: Dictionary = wr.heads[3]
	t.eq(Vector2i(h["cell"]), Vector2i(40, 40), "clone %s: ...on the template's cell" % str(refs))
	var ct = wr.trigger_of_head(3)
	t.check(ct != null, "clone %s: the cloned head has its cloned trigger (either order)" % str(refs))
	t.eq(int(h["kind"]), Worship.KIND_OBELISK, "clone %s: an obelisk trigger makes an obelisk" % str(refs))
	t.eq(wr.head_near(Vector2i(40, 40)), 3, "clone %s: the click path finds it (worshippable)" % str(refs))
	t.eq(wr.head_tip_id(3), 0x37c, "clone %s: its tag 2 reads Building Tutorial Obelisk" % str(refs))
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 30)
	t.check(wr.order_pray(b, 3), "clone %s: command 0x1b is accepted on the cloned head" % str(refs))


func _tips(t) -> void:
	var w = t._spell_flat_world(300)
	var ppl = People.new()
	var objs: Array = []
	var slot := 1
	var want := {}
	var specs := [
		# [cell, trigger type, head tag, refs a ONCE disc, refs a PERMANENT disc, expected id]
		[20, 3, 0, false, false, 0x379],     # obelisk
		[21, 3, 1, false, false, 0x37b],     # the tag beats the trigger
		[22, 3, 3, false, false, 0x37d],
		[23, 0, 0, true, false, 0x382],      # stone head
		[24, 0, 0, false, true, 0x381],      # presents as a Vault
		[25, 0, 0, false, false, 0x378],     # totem
		[26, 5, 0, false, false, 0x383],     # gargoyle
	]
	for sp in specs:
		var c: int = sp[0]
		var refs := [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
		var disc_slot := -1
		if sp[3] or sp[4]:
			disc_slot = slot + 2
			refs[0] = disc_slot
		var hd := {"slot": slot, "cat": LevelObjects.CAT_SCENERY, "type": 9, "owner": 255,
			"angle": 0, "head_tag": sp[2]}
		hd.merge(_pos(c))
		var tr := {"slot": slot + 1, "cat": LevelObjects.CAT_SITE, "type": 6, "owner": 0,
			"angle": 0, "trig_type": sp[1], "radius": 1, "rand_gate": 0, "uses": 0, "need": 1,
			"refs": refs, "threshold": 8, "start_inactive": 0, "to_leader": 0, "growth": 4}
		tr.merge(_pos(c))
		objs.append(hd)
		objs.append(tr)
		want[slot] = sp[5]
		if disc_slot > 0:
			var d := {"slot": disc_slot, "cat": LevelObjects.CAT_SITE, "type": 2, "owner": 255,
				"angle": 0, "grant_type": 11, "grant_model": 3,
				"availability": LevelObjects.AVAIL_ONCE if sp[3] else LevelObjects.AVAIL_PERMANENT,
				"auto_grant": 1, "amount": 0}
			d.merge(_pos(c))
			objs.append(d)
			slot += 3
		else:
			slot += 2
	var bare := {"slot": slot, "cat": LevelObjects.CAT_SCENERY, "type": 9, "owner": 255,
		"angle": 0, "head_tag": 1}
	bare.merge(_pos(60))
	objs.append(bare)
	var wr = Worship.new()
	wr.world = w
	wr.people = ppl
	wr.charges = SpellCharges.new(null)
	wr.setup(objs)
	for hs in want:
		t.eq(wr.head_tip_id(int(hs)), int(want[hs]),
			"tip table: head slot %d -> 0x%x" % [int(hs), int(want[hs])])
	t.eq(wr.head_tip_id(slot), 0, "tip table: a head with no trigger shows no tip")


func _level(t) -> void:
	var f := FileAccess.open("res://gamedata/lang00.json", FileAccess.READ)
	if f == null:
		t.skipped += 1
		print("  SKIP: no lang00.json")
		return
	var lang: Array = (JSON.parse_string(f.get_as_text()) as Dictionary)["strings"]
	f.close()
	t.check(String(lang[0x379]).begins_with("Obelisk:"), "lang 0x379 is the generic Obelisk tip")
	t.check(String(lang[0x37b]).begins_with("Spells Tutorial Obelisk"),
		"lang 0x37b is the Spells Tutorial Obelisk")
	t.check(String(lang[0x37c]).begins_with("Building Tutorial Obelisk"),
		"lang 0x37c is the Building Tutorial Obelisk")
	t.check(String(lang[0x37d]).begins_with("Fighting Tutorial Obelisk"),
		"lang 0x37d is the Fighting Tutorial Obelisk")
	t.check(String(lang[0x382]).begins_with("Stone Head:") and String(lang[0x378]).begins_with("Totem Pole:"),
		"lang 0x382 / 0x378 are the stone head and the totem")
	# The tag bytes of levl2079's section heads (record +15 = thing +0x8b), which
	# play cross-checks: slot 48 (tag 2) begins the building section, 49 (3) the
	# fighting one, 50 (1) the spells one.
	if not FileAccess.file_exists("res://gamedata/levl2079.dat"):
		t.skipped += 1
		print("  SKIP: no levl2079.dat")
		return
	var objs := LevelObjects.parse("res://gamedata/levl2079.dat")
	var tags := {}
	for o in objs:
		if int(o["cat"]) == LevelObjects.CAT_SCENERY and int(o["type"]) == 9:
			tags[int(o["slot"])] = int(o.get("head_tag", -1))
	t.eq(int(tags.get(48, -1)), 2, "levl2079: slot 48 is tagged 2 (Building)")
	t.eq(int(tags.get(49, -1)), 3, "levl2079: slot 49 is tagged 3 (Fighting)")
	t.eq(int(tags.get(50, -1)), 1, "levl2079: slot 50 is tagged 1 (Spells)")
	t.eq(int(tags.get(47, -1)), 0, "levl2079: the Begin obelisk (slot 47) is untagged: the generic tip")
	t.eq(int(tags.get(63, -1)), 0, "levl2079: the building section's End obelisk (slot 63) is untagged too")
	var wr = Worship.new()
	wr.setup(objs)
	t.check(wr.is_template(47) and wr.is_template(48) and wr.is_template(49) and wr.is_template(50),
		"levl2079: the four section obelisks are dormant templates at load")
	t.check(not wr.heads.has(47), "levl2079: ...so no head stands until the bootstrap trigger fires")


func _reach(t) -> void:
	var f := FileAccess.open("res://Main.gd", FileAccess.READ)
	var src := f.get_as_text()
	f.close()
	t.check(src.contains('"clone_head":\n\t\t\t\t_clone_level_head(e["template"], e["head"])'),
		"Main's worship switch handles clone_head")
	t.check(src.contains('"clone_trigger":'), "...and clone_trigger")
	t.check(src.contains("_dress_props([tp], null, true)"),
		"...the cloned head is built by the level-prop path (a template flag, not a copy)")
	t.check(src.contains("worship.head_tip_id(slot)"), "the tip text comes from Worship.head_tip_id")
	t.eq(src.count("_head_tip_text("), 3, "...used by the hover chain and the flyby tooltip (and defined once)")
	t.check(src.contains("_head_at_screen(mp, false)"), "the hover chain has a head branch")
	t.check(not src.contains('thing_tip("scenery", 9'), "the flyby no longer names every head 'Stone Head'")
	t.check(src.contains("WORSHIP_CLONE_BUILDING"), "a cloned building stands up (the tutorial's huts)")


func _teleport(t) -> void:
	var c = load("res://sim/GameConstants.gd").new()
	c.load_file()
	var w = t._spell_flat_world(400)
	var ppl = People.new(c)
	var ps = PersonSpells.new()
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 10, 10)
	sh["px"] = 10 * 512 + 100          # a walker's engine point, stale after the jump
	sh["py"] = 10 * 512 + 400
	ps.cast("teleport", 90, 70, 0, false, 0x200)
	for i in range(1, 14):
		ps.turn(w, ppl)
	t.eq(Vector2i(int(sh["gx"]), int(sh["gy"])), Vector2i(90, 70), "teleport: she is on the target cell")
	t.eq(Vector2i(int(sh["px"]), int(sh["py"])), Vector2i(90 * 512 + 256, 70 * 512 + 256),
		"teleport: her engine point is the landing cell's centre, not the departure's")
