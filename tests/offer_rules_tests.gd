extends RefCounted
#
# The dismantle (0xa) and spy sabotage (0xf) pointer offers, held to
# D3DPopTB.exe (docs/engine/decodes/pointer_actions.md section 13). The oracle
# `offer_rules` ran the classifier's cell arm FUN_00437010 (with FUN_0043d7d0
# for real), the chooser FUN_00437750 and the validator FUN_004380f0 over
# staged plans, buildings and people; ours must give the same flag word, the
# same command and the same verdict, case for case.

const MainScript = preload("res://Main.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const Person = preload("res://sim/Person.gd")
const Spy = preload("res://sim/Spy.gd")

# The bits the cell arm (and the unclaimed walk's 0x100) can raise here.
const CELL_BITS := 0x1 | 0x2 | 0x10 | 0x20 | 0x40 | 0x80 | 0x100 | 0x8000 | 0x10000 \
	| 0x80000 | 0x200000


func run(t) -> void:
	print("\n[pointer offers: dismantle 0xa and sabotage 0xf against the exe]")
	_oracle_offer_rules(t)
	_handler_accepts(t)


func _oracle_offer_rules(t) -> void:
	var doc: Dictionary = t._oracle("offer_rules")
	if doc.is_empty():
		return
	var m = MainScript.new()
	var bad: Array = []
	var seen := {}
	for c in doc["cases"]:
		var me := int(c["me"])
		var allies: Array = c["allies"]
		var allied := func(a: int, b: int) -> bool:
			return a == b or b == 0xff or a == 0xff or ((int(allies[a]) >> b) & 1) != 0
		var ptr := Vector2i(int(c["ptr"][0]), int(c["ptr"][1]))
		var marker := {}
		for mc in c["marker"]:
			marker[Vector2i(int(mc[0]), int(mc[1]))] = true
		var on_marker: Array = []
		var on_ptr: Array = []
		for p in c["people"]:
			var pc := Vector2i(int(p["cell"][0]), int(p["cell"][1]))
			if marker.has(pc):
				on_marker.append(p)
			if pc == ptr:
				on_ptr.append(p)
		var kind := String(c["kind"])
		var rec: Dictionary = c["rec"]
		# FUN_0043d7d0 is called for a plan and for every building but the
		# Vault and the Prison (0x4372ce skips it).
		var en := false
		if kind == "plan" or (kind == "building" and int(rec["subtype"]) != 0x12 \
				and int(rec["subtype"]) != 0x13):
			en = MainScript.enemies_at(on_marker, me, allied)
		var cf: Dictionary = MainScript.building_cell_flags(kind, rec, me, en)
		var f := MainScript.F_WORLD | int(cf["f"])
		# The unclaimed cell's person walk (0x437340..0x43737b): an enemy
		# person on the pointer cell, not passing for `me`, +0x5f == 0.
		if not bool(cf["claimed"]):
			for p in on_ptr:
				var o := int(p["owner"])
				if o != 0xff and o != me and not Spy.appears(p, me) and int(p["f5f"]) == 0:
					f |= MainScript.F_ENEMY_CELL
		var ef := int(c["f"])
		var sel := int(c["sel"])
		# The chooser and validator run on the ENGINE's f, so a classifier
		# miss does not hide a chooser bug (and vice versa).
		var tt := int(m._choose_action(ef, sel))
		var eng := ["f=0x%x" % (ef & CELL_BITS), "t=0x%x" % int(c["t"]), "legal=%d" % int(c["legal"])]
		var ours := ["f=0x%x" % (f & CELL_BITS), "t=0x%x" % tt, "-"]
		var ok: bool = (f & CELL_BITS) == (ef & CELL_BITS) and tt == int(c["t"])
		if tt in [6, 8, 0xa, 0xf, 0x13]:
			var refused := bool(m._action_refused(tt, ef, sel, ptr))
			ours[2] = "legal=%d" % (0 if refused else 1)
			ok = ok and refused == (int(c["legal"]) == 0)
		if not ok:
			bad.append(["%s sel=0x%x" % [kind, sel], eng, ours])
		seen[int(c["t"])] = int(seen.get(int(c["t"]), 0)) + 1
	m.free()
	t._oracle_verdict("offer_rules", doc, bad)
	t.check(int(seen.get(0xa, 0)) > 20 and int(seen.get(0xf, 0)) > 10,
		"offer_rules: the fixture reaches dismantle (%d) and sabotage (%d)" % [
		int(seen.get(0xa, 0)), int(seen.get(0xf, 0))])


# FUN_00436b90(p, 0xa): the dismantler's sub 0 keeps the order only for a
# non-ghost brave (0x497a71, pointer_actions.md 13.5).
func _handler_accepts(t) -> void:
	t.check(PersonCommands.may_dismantle({"subtype": Person.M_PERSON_BRAVE}),
		"command 0xa: a brave may hold it")
	for s in [Person.M_PERSON_WARRIOR, Person.M_PERSON_RELIGIOUS, Person.M_PERSON_SPY,
			Person.M_PERSON_SUPER_WARRIOR, Person.M_PERSON_MEDICINE_MAN]:
		t.check(not PersonCommands.may_dismantle({"subtype": s}),
			"command 0xa: subtype %d drops it (mask 0x04)" % s)
	t.check(not PersonCommands.may_dismantle({"subtype": Person.M_PERSON_BRAVE,
		"flags2": Person.FLAG2_GHOST}), "command 0xa: a ghost brave drops it (flags byte +3 lacks 4)")
