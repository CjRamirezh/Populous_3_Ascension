extends RefCounted
#
# The guard order and the attack handler's sub-states (docs/engine/combat.md
# §21). Its own file so the runner does not grow another block; run_tests.gd's
# test_guard_order hands itself in as `t` for check()/eq().

const Phys = preload("res://sim/EnginePhysics.gd")
const GuardOrder = preload("res://sim/GuardOrder.gd")
const AttackCommand = preload("res://sim/AttackCommand.gd")


func _fixture(t, name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s — run tools/oracle_cases.py)" % path)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	return doc if doc is Dictionary else {}


func run(t) -> void:
	print("\n[guard order + attack sub-states]")
	_oracle_guard_turn(t)
	_oracle_wait_spot(t)
	preload("res://tests/guard_staged.gd").new().run(t)


# --- FUN_00519f10 against the exe's own execution ---------------------------

# The selector bytes the fixture staged (0x5a6afb + 11 * sel): step is [+3],
# b1 is [+1]. Steps 18/19/22 are also in animations.json; 0, 1 and 5 are read
# off the fixture's own +0xaa outputs (no animation uses them), and b1 off its
# +0x37 outputs — circular for +0x37 alone.
const SEL_STEP := {0: 0, 1: 4, 5: 0, 18: 1, 19: 1, 22: 1}
const SEL_B1 := {0: 1, 1: 4, 5: 0, 18: 0, 19: 0, 22: 0}


func _oracle_guard_turn(t) -> void:
	var doc := _fixture(t, "guard_turn")
	if doc.is_empty():
		return
	var an = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/animations.json"))
	var rows: Array = an["actions"]["rows"]
	var bad: Array = []
	var by_sub := {}
	for k in doc["cases"]:
		var c: Array = k
		var calls: Array = []
		var v := {"sub": int(c[0]), "enter": int(c[1]) != 0, "f76": int(c[2]) & ~0x100,
			"ptype": int(c[3]), "b2": int(c[4]), "x": int(c[5]), "y": int(c[6]),
			"gx": int(c[7]), "gy": int(c[8]), "f0c": int(c[9]), "turn": int(c[10]),
			"w78": int(c[11]), "sel": int(c[12]), "f57": 0, "f5d": 0, "f26": 0, "f5f": 77,
			"f37": 0, "f39": 0, "f2d": 0, "aa": 99}
		var frames := int(c[19])
		var mk := int(c[13]) != 0
		var order := {"m": 33 if mk else 0, "cell": 0, "r8": 6, "r9": 6}
		var env := {
			"marker": func(id: int) -> Variant:
				if id != 33:
					return null
				return {"x": 40 * 512 + 256, "y": 40 * 512 + 256, "dead": int(c[14]) != 0,
					"flag": int(c[15]), "rad": int(c[16])},
			"create": func() -> Variant: return 33 if int(c[17]) != 0 else null,
			"attack": func() -> bool: return int(c[18]) != 0,
			"call": func(name: String, arg) -> void:
				calls.append([name, arg] if name == "anim" else name),
			"anim_row": func(ptype: int, w78: int) -> int:
				return int(rows[4 if w78 != 0 else 7][ptype - 1]),
			"anim_turns": func(_aid: int, sel: int) -> int: return frames * (int(SEL_STEP[sel]) + 1),
			"sel_b1": func(sel: int) -> int: return int(SEL_B1[sel]),
		}
		var ret := GuardOrder.person_turn(v, order, env)
		var ours := [ret, v["sub"], (int(v["f76"]) & ~0x100) | (0x100 if bool(v["enter"]) else 0),
			v["aa"], v["f57"], v["f5d"], v["f26"], v["f5f"], v["f37"] & 0xffff, v["f39"],
			v["f2d"], v["f0c"], order["m"], calls]
		var want: Array = c[20]
		var same := _norm(ours) == _norm(want)
		if not same:
			bad.append([c.slice(0, 20), want, ours])
		by_sub[int(c[0])] = int(by_sub.get(int(c[0]), 0)) + 1
	for b in bad.slice(0, 4):
		printerr("    guard_turn ", str(b[0]), "\n      engine ", str(b[1]), "\n      ours   ", str(b[2]))
	t.check(bad.is_empty(), "guard_turn (FUN_00519f10): %d of %d engine cases disagree with ours"
		% [bad.size(), (doc["cases"] as Array).size()])
	t.check(by_sub.size() == 5, "guard_turn: all five sub-states are exercised")


# JSON numbers arrive as floats; compare the integer reading.
func _norm(x) -> String:
	if x is Array:
		var parts: PackedStringArray = []
		for e in x:
			parts.append(_norm(e))
		return "[" + ",".join(parts) + "]"
	if x is float or x is int:
		return str(int(x))
	return str(x)


# --- FUN_0051f750 -------------------------------------------------------------

class _Rng extends RefCounted:
	var seed := 0

	func next() -> int:
		var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
		seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
		return seed


func _oracle_wait_spot(t) -> void:
	var doc := _fixture(t, "melee_wait_spot")
	if doc.is_empty():
		return
	var bad: Array = []
	var fallbacks := 0
	var drew := 0
	for k in doc["cases"]:
		var blocked := {}
		for b in k[4]:
			blocked[Vector2i(int(b[0]), int(b[1]))] = true
		var occupied := {}
		for b in k[5]:
			occupied[Vector2i(int(b[0]), int(b[1]))] = true
		var rng := _Rng.new()
		rng.seed = int(k[6])
		var m := Vector2i(int(k[0]), int(k[1]))
		var pt := AttackCommand.wait_spot(m, Vector2i(int(k[2]), int(k[3])),
			func(q: Vector2i) -> bool: return blocked.has(q),
			func(q: Vector2i) -> bool: return occupied.has(q),
			rng.next)
		var want: Array = k[7]
		if pt.x != int(want[0]) or pt.y != int(want[1]) or rng.seed != int(want[2]):
			bad.append([k.slice(0, 4), want, [pt.x, pt.y, rng.seed]])
		if pt == m:
			fallbacks += 1
		if rng.seed != int(k[6]):
			drew += 1
	for b in bad.slice(0, 4):
		printerr("    melee_wait_spot ", str(b[0]), " engine ", str(b[1]), " ours ", str(b[2]))
	t.check(bad.is_empty(), "melee_wait_spot (FUN_0051f750): %d of %d engine cases disagree with ours"
		% [bad.size(), (doc["cases"] as Array).size()])
	t.check(fallbacks > 0 and drew > 0, "melee_wait_spot: pass 1 and the centre fallback are reached")
