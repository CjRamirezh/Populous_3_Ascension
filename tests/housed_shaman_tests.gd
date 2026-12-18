extends RefCounted
#
# The housed shaman (docs/engine/decodes/housed_shaman.md). Going indoors hides
# her and sets two state bits and nothing else, so she stays the player's
# shaman pointer (player[+0x89d]). Our lodgers are retired from `units`, which
# made every control that reads that pointer — the portrait's select
# (0x441b66), the spell click (0x4c24f0 -> 0x440c82 / 0x4d2c78) and the panel's
# health bar and figure (0x49ff50) — see "no shaman". `Main._shaman_lodged` is
# the one lookup those gates now share; `_player_shaman()` is unchanged.

const MainScript = preload("res://Main.gd")
const PopWorld = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Buildings = preload("res://sim/Buildings.gd")
const GameConstants = preload("res://sim/GameConstants.gd")


# [main, building id, shaman record]: a small hut at (44,41) with the shaman
# indoors (off `units`, flagged inside), the way `_enter_walker` leaves her.
func _scene(owner := 0) -> Array:
	var c = GameConstants.new()
	c.load_file()
	var bl = Buildings.new(c)
	if not bl.has_data():
		return []
	var w := PopWorld.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, 200)
	var ppl = People.new()
	bl.register(5, "obj145", 44, 41, 0, 1, owner)
	var sh: Dictionary = ppl.spawn(Person.M_PERSON_MEDICINE_MAN, owner, 44, 42)
	sh["kind"] = "shaman"
	sh["node"] = null
	var hb: Dictionary = bl.get_building(5)
	hb["lodgers"] = [sh]
	hb["occupants"] = 1
	Buildings._mark_inside(sh, true)
	var m = MainScript.new()
	m.world = w
	m.buildings = bl
	m.people = ppl
	m.constants = c
	m.units = []
	m.focus_cell = Vector2(44.0, 41.0)
	return [m, 5, sh, bl]


func run(t) -> void:
	print("\n[housed shaman: the lookup]")
	var sc := _scene()
	if sc.is_empty():
		t.skipped += 1
		return
	var m = sc[0]
	var sh: Dictionary = sc[2]
	t.check(m._player_shaman() == null,
		"fixture: _player_shaman() (the map's) does not see her")
	var e: Array = m._shaman_lodged(0)
	t.check(not e.is_empty() and int(e[0]) == 5 and is_same(e[1], sh),
		"_shaman_lodged(0) finds the housed shaman and her hut")
	t.check(m._shaman_lodged(1).is_empty(), "...not for another tribe")
	t.check(is_same(m._player_shaman_any(), sh), "_player_shaman_any() falls back to her")
	t.check(m._is_housed(sh), "she reads as housed (no sprite, indoors)")
	sh["flags2"] = int(sh.get("flags2", 0)) | Person.FLAG2_GHOST
	t.check(m._shaman_lodged(0).is_empty(), "a Ghost Army copy is never the shaman pointer")
	sh["flags2"] = int(sh.get("flags2", 0)) & ~Person.FLAG2_GHOST
	sh["dead"] = true
	t.check(m._shaman_lodged(0).is_empty(), "a dead one is not housed")
	sh["dead"] = false
	sh["yard"] = true
	t.check(m._shaman_lodged(0).is_empty(),
		"a yard's lodger is on the map in `units` — not this lookup's")
	sh.erase("yard")
	sh["tower"] = 5
	t.check(m._shaman_lodged(0).is_empty(), "...nor a tower's occupant")
	sh.erase("tower")
	m.free()

	print("\n[housed shaman: the portrait select, path B]")
	sc = _scene()
	m = sc[0]
	sh = sc[2]
	t.eq(m.select_followers(Person.M_PERSON_MEDICINE_MAN, "one"), 1,
		"select_followers(7, one) selects her indoors (0x441b66 has no indoors test)")
	t.check(bool(sh.get("selected", false)), "...her selected bit is set")
	var sel: Array = m._selected_lodgers()
	t.check(sel.size() == 1 and is_same(sel[0][1], sh),
		"...so _selected_lodgers() holds her and the next order ejects her")
	t.eq(m.select_followers(Person.M_PERSON_MEDICINE_MAN, "one"), 0,
		"a second click on the portrait finds her already selected (the arm only SETS the bit)")
	m.free()
	# A shaman on the map wins; the pointer is one record.
	sc = _scene()
	m = sc[0]
	var on_map := {"kind": "shaman", "owner": 0, "subtype": Person.M_PERSON_MEDICINE_MAN,
		"node": Node3D.new(), "gx": 60, "gy": 60, "fx": 60.0, "fy": 60.0, "selected": false}
	m.units = [on_map]
	t.eq(m.select_followers(Person.M_PERSON_MEDICINE_MAN, "one"), 1, "on the map: selected there")
	t.check(bool(on_map["selected"]) and not bool(sc[2].get("selected", false)),
		"...and the housed record is left alone")
	(on_map["node"] as Node).free()
	m.free()

	print("\n[housed shaman: the cast test]")
	sc = _scene()
	m = sc[0]
	sh = sc[2]
	# She went in on (44,42). An in-range cell passes the range test; a far one
	# is -2 (walk-then-cast), never -1 ("no shaman").
	var near: int = m._human_cast_check("blast", 45, 42)
	t.check(near != -1, "a housed shaman is not refused as 'no shaman' (got %d)" % near)
	t.eq(near, 1, "an in-range click from indoors is legal")
	t.eq(m._human_cast_check("blast", 44, 100), -2,
		"an out-of-range click is -2: state 0x26's walk, whose entry ejects her")
	t.check(is_same(m._caster_for(45, 42), sh),
		"the cast paths' caster is her record")

	print("\n[housed shaman: casting from inside leaves her in]")
	m._face_shaman_at(sh, 45, 42)
	t.check(is_same(m._shaman_lodged(0)[1], sh) and bool(m._is_housed(sh)),
		"after the cast turn she is still housed (0x4d2c78 ejects nobody)")
	t.eq(int(sc[3].get_building(5)["occupants"]), 1, "...the hut still holds her")
	t.check(m._cast_pose != null and is_same(m._cast_pose.shaman, sh)
		and sh.get("node") == null,
		"the 10-turn timer runs with no sprite and no pose animation")
	t.eq(m._human_cast_check("blast", 45, 42), -1,
		"...and during it she cannot cast again (state 0x16)")
	t.eq(int(sh.get("pface", -1)), MainScript.cast_facing(m._caster_pos(sh),
		Vector2i(512 * 45 + 256, 512 * 42 + 256)), "she still turns to the cast point")
	m.free()

	print("\n[housed shaman: the panel and the wiring]")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	for fn in ["func _push_shaman_health(", "func _refresh_portrait(",
			"func _human_cast_check(", "func _cast_hint_refuses("]:
		var i := src.find(fn)
		var body := src.substr(i, src.find("\nfunc ", i + 10) - i)
		t.check(body.find("_player_shaman_any()") >= 0,
			"%s reads the shaman pointer wherever she is" % fn.trim_prefix("func ").trim_suffix("("))
	var ia := src.find("func _human_cast_at(")
	var ab := src.substr(ia, src.find("\nfunc ", ia + 10) - ia)
	t.check(ab.find("_shaman_lodged(0)") >= 0 and ab.find("eject_person(bid, q)") >= 0
		and ab.find("_ai_eject_from_building(bid, q)") >= 0,
		"the out-of-range arm ejects her (0x4d2ff9) before the walk-cast")
	t.check(ab.find("refuses_walk_cast") < ab.find("eject_person(bid, q)"),
		"...after the lock test (0x440cca) that refuses command 0x6e")
