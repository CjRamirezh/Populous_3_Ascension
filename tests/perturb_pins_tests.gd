extends RefCounted
#
# CONSTANTS THE PERTURBATION SWEEP FOUND UNPINNED, held to D3DPopTB.exe.
#
# tools/perturb_sweep.py nudged every numeric literal in sim/ and found these
# decoded constants free to change with the whole suite still passing
# (docs/audit/perturbation-sweep.md, class (a)). Restating each number here
# would pin it to our reading; instead tools/exe_immediates.py disassembles the
# instruction (or reads the compiled table) each was decoded from and writes
# gamedata/oracle/exe_immediates.json, and this test holds the sim's value to
# that. Values are read from the scripts' constant maps, so nothing below
# repeats a number.


func _const(key: String):
	var dot := key.find(".")
	var script: Script = load("res://sim/%s.gd" % key.substr(0, dot))
	var m := script.get_script_constant_map()
	var name := key.substr(dot + 1)
	return m[name] if m.has(name) else null


func run(t) -> void:
	print("\n[perturbation-sweep pins: sim constants against D3DPopTB.exe's bytes]")
	var doc: Dictionary = t._oracle("exe_immediates")
	if doc.is_empty():
		return
	var entries: Dictionary = doc["entries"]
	t.check(entries.size() > 0, "exe_immediates: the fixture has entries")
	for key in entries:
		var e: Dictionary = entries[key]
		var v = _const(key)
		t.check(v != null, "%s exists" % key)
		if v != null:
			t.eq(int(v), int(e["value"]), "%s matches %s at %s" % [key, e["insn"], e["addr"]])
	var tables: Dictionary = doc.get("tables", {})
	for key in tables:
		var tb: Dictionary = tables[key]
		var ours = _const(key)
		t.check(ours is Array, "%s exists" % key)
		if not (ours is Array):
			continue
		var rows: Array = tb["rows"]
		t.eq((ours as Array).size(), rows.size(), "%s: one row per compiled record" % key)
		var bad: Array = []
		var n := 0
		for k in mini(rows.size(), (ours as Array).size()):
			for f in rows[k]:
				n += 1
				if int(ours[k].get(f, -1)) != int(rows[k][f]):
					bad.append("row %d %s: ours %s, exe %s" % [k, f, str(ours[k].get(f)), str(rows[k][f])])
		for b in bad.slice(0, 5):
			printerr("    %s %s" % [key, b])
		t.check(n > 0 and bad.is_empty(), "%s: %d of %d fields match the compiled table at %s"
			% [key, n - bad.size(), n, tb["base"]])
