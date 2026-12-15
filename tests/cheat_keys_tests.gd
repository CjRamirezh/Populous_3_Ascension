extends RefCounted
#
# THE CHEAT KEYS (sim/CheatKeys.gd, Main._apply_cheat_event; docs/formats/
# menu-system.md 12.2 "The cheat keys"). Three halves:
#   1. the lookup, case for case against the exe's own FUN_004891d0 +
#      FUN_00489470 run in Unicorn (gamedata/oracle/cheat_key_lookup.json);
#   2. every cheat row refused without the cheat bit;
#   3. each built key's effect, driven through Main's own entry points.

const CK = preload("res://sim/CheatKeys.gd")
const MainScript = preload("res://Main.gd")
const Mana = preload("res://sim/Mana.gd")
const SpellCharges = preload("res://sim/SpellCharges.gd")
const LevelHeader = preload("res://sim/LevelHeader.gd")
const FIXTURE := "res://gamedata/oracle/cheat_key_lookup.json"


func run(t) -> void:
	print("\n[cheat keys]")
	_table(t)
	_oracle(t)
	_refused(t)
	_chords(t)
	_pure(t)
	_effects(t)


func _table(t) -> void:
	var rows: Array = CK.rows()
	t.eq(rows.size(), 188, "the key table has 188 rows (0x5d5de8, ended by a 0 key)")
	var n := 0
	for r in rows:
		if CK.is_cheat_row(r):
			n += 1
	t.eq(n, 59, "59 of them are cheat rows (flags & 2)")
	t.eq(CK.options().size(), 76, "the debug-option table counts 76 (0x42c170)")


# Our lookup against the exe's, over every scancode a row uses, every modifier
# set, press and release, cheats off/on and five latch states. Unnamed
# callbacks answer what the exe's own callback answered in that state.
func _oracle(t) -> void:
	if not FileAccess.file_exists(FIXTURE):
		t.skipped += 1
		print("  SKIP: no oracle fixture")
		return
	var j: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(FIXTURE))
	var latches: Array = j["latches"]
	var cbv: Dictionary = j["callbacks"]
	var bad := 0
	var first := ""
	var cheat_hits := 0
	for c in j["cases"]:
		var cheat := int(c[0]) != 0
		var latch := int(c[1])
		var li := latches.find(latch)
		var cb := func(n: String) -> bool:
			if n.begins_with("0x"):
				return int(cbv.get(n, [0, 0, 0, 0, 0])[li]) != 0
			return CK.callback(n, latch)
		var ev := CK.lookup(int(c[2]), int(c[4]), int(c[3]), cheat, cb)
		if ev != int(c[5]):
			bad += 1
			if first == "":
				first = str(c) + " ours=" + str(ev)
		elif CK.is_cheat_row(CK.lookup_row(int(c[2]), int(c[4]), int(c[3]), cheat, cb)):
			cheat_hits += 1
	t.eq(bad, 0, "lookup agrees with FUN_00489470 on all %d cases %s" % [j["cases"].size(), first])
	t.check(cheat_hits > 200, "...including %d that return a cheat event" % cheat_hits)


func _refused(t) -> void:
	var all := func(_n: String) -> bool: return true
	var leaks := []
	for r in CK.rows():
		if not CK.is_cheat_row(r):
			continue
		for held in range(8):
			for edge in [CK.EDGE_PRESS, CK.EDGE_RELEASE]:
				var hit := CK.lookup_row(int(r["scancode"]), held, edge, false, all)
				if CK.is_cheat_row(hit):
					leaks.append([r["row"], held, edge, hit["row"]])
	t.eq(leaks.size(), 0, "no cheat event fires without the cheat bit %s" % str(leaks.slice(0, 3)))


# The chords a player presses, through Godot's own keys.
func _chords(t) -> void:
	var tab := func(n: String) -> bool: return CK.callback(n, CK.LATCH_TAB)
	var none := func(n: String) -> bool: return CK.callback(n, 0)
	var o := func(n: String) -> bool: return CK.callback(n, CK.LATCH_O)
	var sc := func(k: int) -> int: return CK.scancode_of(k)
	var P := CK.EDGE_PRESS
	var cases := [
		[KEY_F1, 0, tab, CK.EV_MORE_MANA, "Tab+F1 = More Mana"],
		[KEY_F2, 0, tab, CK.EV_FREE_SPELLS, "Tab+F2 = Free Spells"],
		[KEY_F3, 0, tab, CK.EV_ALL_SPELLS, "Tab+F3 = All Spells"],
		[KEY_F4, 0, tab, CK.EV_ALL_BUILDINGS, "Tab+F4 = All Buildings"],
		[KEY_F5, 0, tab, CK.EV_MAX_MANA, "Tab+F5 = Max Mana"],
		[KEY_T, 0, none, CK.EV_STEP, "T = the single step"],
		[KEY_F10, 0, none, CK.EV_PANEL, "F10 = the panel toggle"],
		[KEY_F12, 0, none, CK.EV_AUTOSAVE, "F12 = Auto Quick Save"],
		[KEY_F11, 0, none, CK.EV_DEMO, "F11 without Tab = the rolling demo"],
		[KEY_APOSTROPHE, 0, none, CK.EV_BARS_ON, "' = the health bars"],
		[KEY_O, 0, none, CK.EV_OPT_ON, "O = the option browser"],
		[KEY_UP, 0, o, CK.EV_OPT_UP, "O+Up = previous option"],
		[KEY_LEFT, 1, o, CK.EV_OPT_SLEFT, "O+Shift+Left = coarse step"],
		[KEY_V, 4, none, CK.EV_INFO, "Alt+V = the build-information overlay"],
	]
	for c in cases:
		t.eq(CK.lookup(sc.call(c[0]), int(c[1]), P, true, c[2]), int(c[3]), String(c[4]))
	t.eq(CK.lookup(sc.call(KEY_F1), 0, P, true, none), 0x16,
		"F1 without Tab falls through to the help (event 0x16)")
	t.eq(CK.lookup(sc.call(KEY_F11), 0, P, true, tab), 0x51,
		"Tab+F11 stays the cheat prompt's row (0x51)")
	t.eq(CK.lookup(sc.call(KEY_APOSTROPHE), 5, CK.EDGE_RELEASE, true, none), CK.EV_BARS_OFF,
		"the apostrophe's release takes any modifiers (0x40)")
	t.eq(CK.lookup(sc.call(KEY_F6), 2, P, true, none), 0x36,
		"Ctrl+F6 is event 0x36 - rows 48/49 (0x3a) are unreachable")


func _pure(t) -> void:
	var recs := []
	for sid in range(0, 22):
		recs.append({"id": sid, "class": 0})
	if FileAccess.file_exists("res://gamedata/spells.json"):
		var d = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/spells.json"))
		recs = d.get("spells", recs)
	var s: Array = CK.all_spells(recs)
	t.check(s.has(13), "All Spells grants the Angel of Death (13)")
	t.check(s.has(17) and s.has(19) and s.has(2), "...and Convert, Magical Shield, Blast")
	t.check(not s.has(1) and not s.has(18) and not s.has(20) and not s.has(21),
		"...but not Burn nor the guest spells Armageddon, Bloodlust, Teleport")
	t.eq(s.size(), 17, "17 spells: 2..17 and 19")
	t.eq(CK.autosave_slot(64), 10, "Auto Quick Save: turn 64 -> slot 10 (turn & 0x40)")
	t.eq(CK.autosave_slot(128), 9, "turn 128 -> slot 9")
	t.eq(CK.autosave_slot(65), 0, "turn 65 -> no save")
	var lang := func(n: int) -> String: return String(CK.LANG_FALLBACK.get(n, str(n)))
	var vals := {}
	var r := CK.option_step(1, 0, vals, lang)
	t.eq(String(r["line"]), "2. Auto Quick Save : No", "display only: '%d. %s : %s', index + 1")
	r = CK.option_step(1, -1, vals, lang)
	t.eq(String(r["line"]), "2. Auto Quick Save : Yes", "any non-zero b flips a yes/no option")
	vals[52] = 12
	r = CK.option_step(52, 100, vals, lang)
	t.eq(int(r["value"]), 60, "a number option clamps to its max (TPS 1..60)")
	t.eq(CK.cursor_step(0, false), 75, "the cursor wraps up from 0 to 75")
	t.eq(CK.cursor_step(75, true), 0, "...and down from 75 to 0")
	t.eq(CK.option_b(CK.EV_OPT_LEFT, 52), 1, "Left sends +fine")
	t.eq(CK.option_b(CK.EV_OPT_RIGHT, 52), -1, "Right sends -fine")


# Each built key through Main: refused without cheats, the effect with them.
func _effects(t) -> void:
	var m = MainScript.new()
	m.msg_label = Label.new()
	m.mana_econ = Mana.new()
	m.mana_econ.kind[0] = Mana.KIND_HUMAN
	m.spell_charges = SpellCharges.new()
	m.level_header = LevelHeader.new()
	m.level_header.apply_masks(1 << 2, 1 << 1)
	m.cheats_on = false
	var key := func(kc: int, pressed := true, shift := false, alt := false) -> bool:
		var e := InputEventKey.new()
		e.keycode = kc
		e.physical_keycode = kc
		e.pressed = pressed
		e.shift_pressed = shift
		e.alt_pressed = alt
		return m._cheat_table_key(e)
	# Tab is the prompt's latch.
	m.cheat_prompt.tab_held = true
	t.check(not key.call(KEY_F1), "Tab+F1 without cheats is not taken")
	m._cheat_input_turn()
	t.eq(int(m.mana_econ.pending.get(0, 0)), 0, "...and gives no mana")
	m.cheats_on = true
	t.check(key.call(KEY_F1), "Tab+F1 with cheats is taken")
	t.eq(int(m.mana_econ.pending.get(0, 0)), 0, "...queued: nothing until the input turn")
	m._cheat_input_turn()
	t.eq(int(m.mana_econ.pending.get(0, 0)), 10000, "the next input turn: +10000 to the delta")
	t.eq(m.msg_label.text, "Cheat More Mana", "...and lang 65 on the message line")
	key.call(KEY_F3)
	m._cheat_input_turn()
	t.check((int(m.level_header.spell_mask) & (1 << 13)) != 0, "Tab+F3: the Angel of Death is owned")
	t.check((int(m.level_header.spell_mask) & (1 << 18)) == 0, "...Armageddon is not")
	t.check(m.spell_charges.owns_spell(0, 13), "...in the charge model too")
	key.call(KEY_F4)
	m._cheat_input_turn()
	t.eq(int(m.level_header.building_permanent) & 0xffffe, 0xffffe, "Tab+F4: building bits 1..19")
	key.call(KEY_F5)
	m._cheat_input_turn()
	t.eq(m.spell_charges.charges(0, 13), m.spell_charges.cap(13), "Tab+F5: owned spells fill to their cap")
	t.eq(m.msg_label.text, "Cheat Max Mana", "...lang 66")
	key.call(KEY_F2)
	m._cheat_input_turn()
	t.check(m.free_spells_cheat and m.see_invisible, "Tab+F2: free spells and the viewer bit")
	m.cheat_prompt.tab_held = false
	# T: unpause this input turn, pause again the next.
	m._key_paused = true
	key.call(KEY_T)
	m._cheat_input_turn()
	t.check(not m._key_paused, "T: the input turn after the key runs unpaused")
	m._cheat_input_turn()
	t.check(m._key_paused, "...and the one after is paused again (cmd 0x20)")
	# F12: the option and its message.
	key.call(KEY_F12)
	m._cheat_input_turn()
	t.check(m.auto_quick_save, "F12: Auto Quick Save on")
	t.eq(m.msg_label.text, "2. Auto Quick Save : Yes", "...'2. Auto Quick Save : Yes'")
	key.call(KEY_F12)
	m._cheat_input_turn()
	t.check(not m.auto_quick_save, "F12 again: off")
	# O held: the browser shows the cursor's option every input turn.
	key.call(KEY_O)
	key.call(KEY_DOWN)
	m._cheat_input_turn()
	t.eq(m.msg_label.text, "2. Auto Quick Save : No", "O + Down: cursor 1, displayed")
	key.call(KEY_LEFT)
	m._cheat_input_turn()
	t.check(m.auto_quick_save, "O + Left on option 2 flips it")
	key.call(KEY_O, false)
	m.msg_label.text = ""
	m._cheat_input_turn()
	t.eq(m.msg_label.text, "", "O released: no display")
	# The apostrophe: refused without cheats.
	m.cheats_on = false
	t.check(not key.call(KEY_APOSTROPHE), "' without cheats: no bars")
	t.check(not m.health_bars_on, "...health bars stay off")
	m.cheats_on = true
	m.cheat_prompt.cheats = true
	t.check(key.call(KEY_V, true, false, true), "Alt+V with cheats is taken")
	t.check(m.info_overlay, "...the info overlay is on")
	m.msg_label.free()
	m.free()
