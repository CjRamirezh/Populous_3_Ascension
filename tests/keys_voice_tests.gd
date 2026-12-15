extends RefCounted
#
# D4 / D3 / D5 of docs/engine/unmapped/0x401000-0x460000.md (2026-10-22):
#   D4 the group-selection voice (FUN_00489c40, third argument 0)
#   D3 the post-victory cheer gate (FUN_0041c050)
#   D5 follow the shaman, key G (packet 0x82, FUN_00443b40 / FUN_00433490), and
#      the overview's re-pointed key (rows 0x5d5f74 / 0x5d5f80, event 0xc5)

const Person = preload("res://sim/Person.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const AudioBank = preload("res://audio/AudioBank.gd")
const KeyTable = preload("res://sim/KeyTable.gd")


func run(t) -> void:
	print("\n[D4 group voice, D3 cheer gate, D5 follow-shaman + key table]")
	_group_voice(t)
	_cheer_gate(t)
	_follow(t)
	_keys(t)


func _group_voice(t) -> void:
	# events by count: jump tables 0x489dd4 / 0x489de4 / 0x489df4
	var spy := [0x56, 0x46, 0x47, 0x48, 0x48, 0x48]
	var pre := [0x57, 0x49, 0x4a, 0x4b, 0x4b, 0x4b]
	var oth := [0x58, 0x43, 0x44, 0x45, 0x45, 0x45]
	for n in range(1, 7):
		t.eq(Person.group_select_voice_events(n, 0, 0, n), [spy[n - 1]], "%d spies" % n)
		t.eq(Person.group_select_voice_events(0, n, 0, n), [pre[n - 1]], "%d preachers" % n)
		t.eq(Person.group_select_voice_events(0, 0, 0, n), [oth[n - 1]], "%d braves" % n)
	t.eq(Person.group_select_voice_events(0, 0, 0, 0), [], "a count of 0 plays nothing")
	t.eq(Person.group_select_voice_events(0, 0, 1, 1), [0x18], "the shaman alone")
	t.eq(Person.group_select_voice_events(0, 0, 1, 1),
		[Person.select_voice_event(Person.M_PERSON_MEDICINE_MAN)], "...is the single-person voice")
	# The engine plays every non-empty group in turn: spies, preachers, shaman, others.
	t.eq(Person.group_select_voice_events(2, 1, 1, 9), [0x46, 0x57, 0x18, 0x45],
		"mixed: 2 spies, 1 preacher, shaman, 5 others")
	t.eq(Person.group_select_voice_events(0, 0, 1, 3), [0x18, 0x43],
		"shaman + 2 others: 0x18 then the pair voice")
	t.eq(Person.group_select_voice_for([5, 5, 4, 3, 3, 3, 3, 7]), [0x46, 0x57, 0x18, 0x45], "from subtypes")
	for st in [Person.M_PERSON_BRAVE, Person.M_PERSON_WARRIOR, Person.M_PERSON_SPY,
			Person.M_PERSON_RELIGIOUS, Person.M_PERSON_MEDICINE_MAN]:
		t.eq(Person.group_select_voice_for([st]), [Person.select_voice_event(st)],
			"one of subtype %d matches the single-person table" % st)


func _cheer_gate(t) -> void:
	# Independent reference (python: v = r*0x24a1+0x24df; r' = ror13(v);
	# play if (v >> 13) & 0xf > 7), from seed 0.
	var want_r := [653787137, 1275269058, 2936660258, 436979452, 3403172637, 2967987387,
		1406595082, 424648564, 3868781565, 400833249, 2197878406, 959197744]
	var want_p := [false, false, false, true, true, true, true, false, true, false, false, false]
	var r := 0
	for i in want_r.size():
		var st := AudioBank.cheer_step(r)
		r = int(st[0])
		t.eq(r, want_r[i], "cheer RNG step %d" % i)
		t.eq(bool(st[1]), want_p[i], "cheer gate %d" % i)
	# the SAME stream as the variant pick (commit 32f4079)
	for seed in [0, 1, 12345, 0xdeadbeef]:
		t.eq(int(AudioBank.cheer_step(seed)[0]), AudioBank.variant_next(seed),
			"same stream as variant_next, seed %d" % seed)
	var b := AudioBank.new()
	b.sound_seed = 0
	var plays := []
	for i in 4:
		plays.append(b.cheer_roll())
	t.eq(plays, [false, false, false, true], "cheer_roll advances sound_seed")
	t.eq(b.sound_seed, 436979452, "...and leaves the rotated value")
	var hits := 0
	var x := 7
	for i in 4000:
		var s := AudioBank.cheer_step(x)
		x = int(s[0])
		hits += 1 if bool(s[1]) else 0
	t.check(hits > 1800 and hits < 2200, "about half the frames cheer (%d / 4000)" % hits)


func _follow(t) -> void:
	var pc := PersonCommands.new()
	var sh := {"thing": 77, "subtype": 7, "px": 20000, "py": 20000}
	var a := {"thing": 1, "subtype": 2, "px": 21000, "py": 20000, "phase": 0}
	var b := {"thing": 2, "subtype": 3, "px": 22000, "py": 20000, "phase": 0}
	pc.people = {"list": [sh, a, b]}
	pc.pos_of = func(q) -> Vector2i: return Vector2i(int(q["px"]), int(q["py"]))
	var walks := []
	pc.walk = func(q, cell: Vector2i) -> void: walks.append([q["thing"], cell])
	pc.walking = func(_q) -> bool: return true
	pc.dest_of = func(q) -> Vector2i: return Vector2i(int(q["px"]), int(q["py"]))
	pc.roll_speed = func(_q) -> void: pass
	var slot := PersonCommands.new_shared(PersonCommands.CMD_FOLLOW, {"target": 77}, 2)
	pc.push(a, slot)
	pc.push(b, slot)
	t.check(is_same(PersonCommands.head(a), PersonCommands.head(b)),
		"both followers hold the SAME command record")
	t.eq(int(slot["target"]), 77, "...targeting the shaman")
	pc.step(a)
	pc.step(b)
	t.eq(walks.size(), 2, "each follower makes his own first-turn walk although the record is shared")
	# nobody selected: stop everyone following
	walks.clear()
	var other := {"thing": 3, "subtype": 2, "px": 23000, "py": 20000, "phase": 0,
		"cmds": [PersonCommands.new_command(PersonCommands.CMD_GATHER, {})]}
	var n := pc.stop_followers([a, b, other, sh])
	t.eq(n, 2, "stop: the two followers are stopped, a non-follower is not")
	t.check(not PersonCommands.has_command(a) and not PersonCommands.has_command(b),
		"...their commands are cleared")
	t.check(PersonCommands.has_command(other), "...the other man keeps his job")
	t.eq(int(slot["uses"]), 0, "...and the shared slot's use count falls to 0")
	var cells := {}
	for w in walks:
		cells[w[0]] = w[1]
	t.eq(cells.get(1), PersonCommands.cell_of(Vector2i(21000, 20000)), "a re-aims at the cell he stands in")
	t.eq(cells.get(2), PersonCommands.cell_of(Vector2i(22000, 20000)), "b re-aims at the cell he stands in")
	t.eq(pc.stop_followers([a, b]), 0, "stopping again finds nobody")


func _keys(t) -> void:
	t.check(KeyTable.is_follow_shaman_chord(KEY_G, false, false, false), "plain G follows the shaman")
	t.check(not KeyTable.is_follow_shaman_chord(KEY_G, true, false, false), "Shift+G matches no row")
	t.check(not KeyTable.is_follow_shaman_chord(KEY_G, false, true, false), "Ctrl+G matches no row")
	t.check(KeyTable.is_overview_chord(KEY_ENTER, true, false, false), "Shift+Enter: overview")
	t.check(KeyTable.is_overview_chord(KEY_ENTER, false, true, false), "Ctrl+Enter: overview")
	t.check(not KeyTable.is_overview_chord(KEY_ENTER, false, false, false), "plain Enter is another event")
	t.check(not KeyTable.is_overview_chord(KEY_ENTER, true, true, false), "Shift+Ctrl+Enter matches no row")
	t.check(not KeyTable.is_overview_chord(KEY_ENTER, true, false, true), "Alt+Shift+Enter matches no row")
	t.check(not KeyTable.is_overview_chord(KEY_G, false, false, false), "G is no longer the overview")
