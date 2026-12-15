extends RefCounted
#
# The Rolling Demo's replay player (docs/formats/rolling-demo.md): the committed
# replays (gamedata/misc/rolling_demo/rd00N.json, tools/rolling_demo.py), the
# snapshot-to-level merge, the stream cursors, the packed order words, the
# input that ends a demo and the 14-turns-a-second clock. run_tests.gd's
# test_rolling_demo hands itself in as `t`.

const RollingDemo = preload("res://ui/RollingDemo.gd")
const Replay = preload("res://sim/RollingDemoReplay.gd")
const TurnClock = preload("res://sim/TurnClock.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")
const Check = preload("res://sim/DemoCheck.gd")
const ShadowPool = preload("res://sim/DemoShadowPool.gd")

const LEVELS := {1: 2004, 2: 2004, 3: 2004, 4: 2010, 5: 2013, 6: 2023}


func run(t) -> void:
	print("\n[rolling demo replays]")
	_committed(t)
	_merge(t)
	_cursors(t)
	_words(t)
	_cancel(t)
	_clock(t)
	_check_word(t)


# --- 1. the six converted replays ----------------------------------------------
func _committed(t) -> void:
	for n in range(1, 7):
		if not Replay.available(n):
			t.skipped += 1
			print("  (skip: no %s)" % Replay.path_for(n))
			continue
		var r = Replay.new()
		t.check(r.load_game(n), "replay %d loads" % n)
		t.eq(int(r.data["level"]), int(LEVELS[n]), "replay %d is played on levl%d" % [n, LEVELS[n]])
		t.check(FileAccess.file_exists(r.level_res()), "replay %d: its level file ships" % n)
		var snap: Dictionary = r.snapshot()
		t.eq(r.start_turn(), int(snap["game_turn"]), "replay %d starts at the snapshot's turn" % n)
		t.eq(int(r.data["terminator_turn"]), r.end_turn(), "replay %d: the GP terminator is the end turn" % n)
		t.check(r.end_turn() > r.start_turn(), "replay %d runs forward" % n)
		var ords: Array = r.data["orders"]
		var cams: Array = r.data["camera"]
		t.check(not ords.is_empty() and not cams.is_empty(), "replay %d has orders and camera keys" % n)
		# The prediction the stream never states: order 1's pop nibble is the
		# snapshot's own followers + buildings over the in-play players.
		var pop := 0
		for pl in snap["players"]:
			if int(pl["in_play"]) != 0:
				pop += int(pl["population"]) + int(pl["buildings"])
		t.eq(Replay.check_pop(int(ords[0]["check"])), pop & 0xf,
			"replay %d: order 1's check nibble = the snapshot's population" % n)
		var p0: Dictionary = snap["players"][0]
		t.eq([int(cams[0]["x"]), int(cams[0]["y"])], [int(p0["cam_x"]), int(p0["cam_y"])],
			"replay %d: the first camera key is the snapshot's camera" % n)
		var sorted_ok := true
		for i in range(1, ords.size()):
			if int(ords[i]["turn"]) < int(ords[i - 1]["turn"]):
				sorted_ok = false
		t.check(sorted_ok, "replay %d: orders in turn order" % n)


# --- 2. the snapshot over the level ---------------------------------------------
func _merge(t) -> void:
	var r = Replay.new()
	r.data = {"things": [
		{"idx": 10, "type": 1, "subtype": 7, "state": 19, "owner": 0, "x": 0x3a00, "y": 0x1500,
			"angle": 5, "groups": 0x81},
		{"idx": 11, "type": 1, "subtype": 1, "state": 6, "owner": -1, "x": 512, "y": 1024,
			"angle": 0, "groups": 0},
		{"idx": 12, "type": 1, "subtype": 2, "state": 30, "owner": 0, "x": 0, "y": 0,
			"angle": 0, "groups": 0},
		{"idx": 13, "type": 2, "subtype": 1, "state": 2, "owner": 3, "x": 2048, "y": 2560,
			"angle": 1024, "groups": 0},
		{"idx": 14, "type": 2, "subtype": 18, "state": 2, "owner": -1, "x": 0, "y": 0,
			"angle": 0, "groups": 0},
		{"idx": 15, "type": 5, "subtype": 1, "state": 1, "owner": -1, "x": 4096, "y": 4096,
			"angle": 512, "groups": 0},
		{"idx": 16, "type": 5, "subtype": 9, "state": 1, "owner": -1, "x": 0, "y": 0,
			"angle": 0, "groups": 0},
		{"idx": 17, "type": 7, "subtype": 74, "state": 1, "owner": -1, "x": 0, "y": 0,
			"angle": 0, "groups": 0},
		{"idx": 18, "type": 1, "subtype": 7, "state": 30, "owner": 0, "x": 0x500, "y": 0xd100,
			"z": 282, "angle": 0, "groups": 0},
		{"idx": 19, "type": 4, "subtype": 3, "state": 2, "owner": 0, "x": 0x500, "y": 0xd100,
			"z": 222, "angle": 995, "groups": 0, "slots": [18]}]}
	var level := [
		{"cat": 1, "type": 2, "owner": 0, "x": 1, "y": 1},
		{"cat": 2, "type": 1, "owner": 0, "x": 2, "y": 2},
		{"cat": 2, "type": 18, "owner": 255, "x": 3, "y": 3},
		{"cat": 5, "type": 1, "owner": 255, "x": 4, "y": 4},
		{"cat": 5, "type": 9, "owner": 255, "x": 5, "y": 5},
		{"cat": 6, "type": 6, "owner": 0, "x": 5, "y": 5},
		{"cat": 4, "type": 1, "owner": 0, "x": 6, "y": 6}]
	var m: Array = r.merge_objects(level)
	var from_level := m.filter(func(o): return not o.has("demo_idx"))
	var from_snap := m.filter(func(o): return o.has("demo_idx"))
	t.eq(from_level.map(func(o): return [o["cat"], o["type"]]), [[2, 18], [5, 9], [6, 6]],
		"merge: the level keeps its Vault, heads and sites; its people, buildings, trees and vehicles go")
	t.eq(from_snap.map(func(o): return o["demo_idx"]), [10, 11, 13, 15, 18, 19],
		"merge: the snapshot's people, buildings, trees and vehicles come in, and a person seated in a vehicle (Vault, head, effect, the seatless aboard man do not)")
	var veh: Dictionary = from_snap[5]
	t.eq([veh["cat"], veh["type"], veh["demo_slots"], veh["demo_z"], veh["angle"]], [4, 3, [18], 222, 995],
		"merge: a vehicle keeps sub-type, its seats in slot order, height and heading")
	t.check(bool(from_snap[4]["demo_aboard"]) and int(from_snap[4]["x"]) == 2,
		"merge: a seated passenger is placed where he sits, marked aboard")
	var sh: Dictionary = from_snap[0]
	t.eq([sh["cat"], sh["type"], sh["owner"], sh["x"], sh["y"], sh["px"]], [1, 7, 0, 29, 10, 0x3a00],
		"merge: a person keeps type, owner, cell = pos >> 9, raw pos")
	t.check(bool(sh["demo_selected"]) and int(sh["demo_groups"]) == 1, "merge: +0x7a's selected bit and groups")
	t.eq(int(from_snap[1]["owner"]), LevelObjects.OWNER_NONE, "merge: owner -1 is the level file's 255")
	t.eq(int(from_snap[2]["angle"]), 1024, "merge: a building's facing is +0x26")
	t.check(int(sh["slot"]) < 0, "merge: no snapshot thing can be a trigger's slot")


# --- 3. the stream cursors (FUN_004b3920) -----------------------------------------
func _cursors(t) -> void:
	var r = Replay.new()
	r.data = {"end_turn": 120,
		"camera": [{"turn": 100}, {"turn": 101}, {"turn": 101}, {"turn": 105}],
		"orders": [{"turn": 100, "id": 1}, {"turn": 104, "id": 2}, {"turn": 104, "id": 3}]}
	t.eq(r.cameras_due(99).size(), 0, "cursor: nothing before its turn")
	t.eq(r.cameras_due(101).size(), 3, "cursor: every key with turn <= the counter, at once")
	t.eq(r.cameras_due(101).size(), 0, "cursor: a key is taken once")
	t.eq(r.orders_due(104).map(func(o): return o["id"]), [1, 2, 3], "cursor: orders in file order")
	t.check(not r.finished(119) and r.finished(120), "the sentinel follows the terminator: done AT the end turn")


# --- 4. the packed words (FUN_0043e8e0's arms) ------------------------------------
func _words(t) -> void:
	t.eq(Replay.order_cell(0x0003144c), Vector2i(38, 10), "0x57 b: half-cell bytes (0x4c, 0x14) -> cell (38, 10)")
	t.eq(Replay.order_pos(0xa17bc93f), Vector2i(0xc93f, 0xa17b), "a packed position: low word x, high word y")
	t.eq(Replay.cast_spell_id(0x1e32c0c8), 3, "0x51 a: the spell is the top five bits (>> 0x1b)")
	t.eq(Replay.check_pop(0x005c5860), 6, "FUN_004439d0: population in bits 4..7")
	t.eq(Replay.DEMO_TPS, 14, "the demo runs at 14 turns a second ([0x89d161] = 0x0e)")


# --- 5. what ends a playing demo (0x4aa088 / 0x4aa338) ------------------------------
func _cancel(t) -> void:
	var k := InputEventKey.new()
	k.keycode = KEY_A
	k.pressed = true
	t.check(RollingDemo.cancels(k), "cancel: a key press")
	k.keycode = KEY_SHIFT
	t.check(RollingDemo.cancels(k), "cancel: a modifier press too (its case falls through)")
	k.echo = true
	t.check(not RollingDemo.cancels(k), "cancel: not an autorepeat")
	k.echo = false
	k.pressed = false
	t.check(not RollingDemo.cancels(k), "cancel: not a release")
	var b := InputEventMouseButton.new()
	b.pressed = true
	for bi in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		b.button_index = bi
		t.check(RollingDemo.cancels(b), "cancel: button %d pressed" % bi)
	b.button_index = MOUSE_BUTTON_WHEEL_UP
	t.check(not RollingDemo.cancels(b), "cancel: not the wheel")
	b.button_index = MOUSE_BUTTON_LEFT
	b.pressed = false
	t.check(not RollingDemo.cancels(b), "cancel: not a button release")
	t.check(not RollingDemo.cancels(InputEventMouseMotion.new()), "cancel: not pointer motion")


# --- 6. the demo's turn rate -------------------------------------------------------
func _clock(t) -> void:
	var c = TurnClock.new()
	c.period_ms = 1000 / Replay.DEMO_TPS
	t.eq(c.period_ms, 71, "the demo's period: 1000 idiv 14 = 71 ms")
	c.start_level()
	var nc := 0
	for _i in range(20 * 10):
		nc += c.frame(0.05)
	t.check(absi(nc - 141) <= 1, "14 turns a second: 10 s of 20 fps frames run ~141 input turns (%d)" % nc)
	var d = TurnClock.new()
	d.start_level()
	var nd := 0
	for _i in range(20 * 10):
		nd += d.frame(0.05)
	t.check(absi(nd - 120) <= 1, "the game's 83 ms is unchanged: ~120 turns in 10 s (%d)" % nd)
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("turn_clock.period_ms = 1000 / RollingDemoReplay.DEMO_TPS"), "Main sets the demo's period")


# --- 7. the whole check word (sim/DemoCheck.gd, FUN_004439d0) -------------------
func _check_word(t) -> void:
	# (a) The routine itself: 400 staged states run through the exe in Unicorn.
	var doc: Dictionary = t._oracle("check_word")
	if not doc.is_empty():
		var bad: Array = []
		for k in doc["cases"]:
			var lo: Array = []
			for r in k[2]:
				lo.append(Check.row_of(r))
			var hi: Array = []
			for r in k[3]:
				hi.append(Check.row_of(r))
			var pop := 0
			for pl in k[1]:
				if int(pl[0]) != 0:
					pop += int(pl[1]) + int(pl[2])
			var ours: int = Check.word(int(k[0]), pop, lo, hi)
			if ours != int(k[4]):
				bad.append([[int(k[0]), lo.size(), hi.size()], "%08x" % int(k[4]), "%08x" % ours])
		t._oracle_verdict("check_word", doc, bad)
	# (b) A hand-staged state: ordinals count from 0, the high list adds +5f/+61,
	# signed halves sign-extend, every sum keeps one nibble.
	var low := [[5, 0, 1, 2, 3, 4, 0xffff, 10, 20, 30, 0, 0]]     # one record: index*0 = 0
	var lw := Check.list_sums([Check.row_of(low[0])], false)
	t.eq(lw[0], 0, "check: a one-record list has index sum 0 (ordinal starts at 0)")
	# 5 + (+2b 1, +2c 2, +2e 3) + s8(4) + s16(0xffff)=-1 + 10 + 20 + 30 = 1+2+3+4-1+10+20+30 + idx 5
	t.eq(lw[1], 1 + 2 + 3 + 4 - 1 + 10 + 20 + 30 + 5, "check: the field sum (signed +5d, index +24 added)")
	var r2 := [[7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xfffe, 3], [9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1]]
	var rows2: Array = []
	for r in r2:
		rows2.append(Check.row_of(r))
	var a := Check.list_sums(rows2, false)
	var b := Check.list_sums(rows2, true)
	t.eq(a[0], 7 * 0 + 9 * 1, "check: sum(index * ordinal) over two records")
	t.eq(b[1] - a[1], (-2 + 3) + (1 + 1), "check: only the high list adds +5f and +61")
	t.eq(Check.word(0x1234abc5, 0x1c, [], []), 0x0000c5, "check: rng and pop nibbles, empty lists")
	t.eq(Check.unpack(Check.pack([1, 2, 3, 4, 5, 6])), [1, 2, 3, 4, 5, 6], "check: pack/unpack round trip")
	t.eq(Check.differing(0x5c5860, 0x505860), ["free_hi_idx"], "check: differing names the nibble")
	# (c) The stand-in pool's own rules (sim/DemoShadowPool.gd): main pool =
	# records 1..1839 (FUN_004ed820), the recording build's split at 256, the
	# dying list counted down by step 13 (0x4ec94c).
	var pool = ShadowPool.new()
	var rows: Array = []
	for i in range(Check.POOL_COUNT):
		var free: bool = i in [0, 3, 10, 300, 700, 701, 1850, 1999]
		rows.append([0 if free or i == 900 else 1, 0, 2 if i == 900 else 0, 0, 1 if i == 900 else 0])
	pool.load_snapshot(rows, 100)
	t.eq(pool.low, [10, 3], "pool: a rebuild leaves the highest free index at the list head; record 0 is in no list")
	t.eq(pool.high, [701, 700, 300], "pool: the high half starts at 256 and ends before the light pool (1840)")
	t.eq(pool.dying, [900], "pool: a snapshot record with +0x0c bit 0 goes back on the dying list")
	pool.advance(101)
	t.eq(pool.high, [701, 700, 300], "pool: a dying record with wheel 2 is still dying after one turn")
	pool.advance(102)
	t.eq(pool.high, [900, 701, 700, 300], "pool: ...and joins the head of its half when the wheel reaches 0")
	t.eq(int(pool.rows[900][2]), 0, "pool: a record joins its free list with wheel 0")
	pool.free_thing(50)
	pool.advance(103)
	pool.advance(104)
	t.eq(pool.low, [10, 3], "pool: a record deleted in turn T is still dying after T+1")
	pool.advance(105)
	t.eq(pool.low, [50, 10, 3], "pool: ...and frees at the end of turn T+2 (wheel 3, step 13 three times)")
	t.eq(pool.alloc(true), 50, "pool: an allocation takes the head")
	t.eq(pool.alloc(false), 900, "pool: people come off the high list")
	pool.free_thing(1900)
	t.eq(pool.dying, [], "pool: a light-pool record never enters the main lists")
	# (d) The snapshots' own free lists. The LOW list (buildings and plans)
	# does not move in the 3..25 turns before the first recorded order, and
	# rebuilt at the recording build's split of 256 its two nibbles equal that
	# order's in all six replays (a 1-in-256 coincidence each; at 1.02's 640,
	# replays 5 and 6 fail).
	for n in range(1, 7):
		if not Replay.available(n):
			continue
		var r = Replay.new()
		r.load_game(n)
		var p2 = ShadowPool.new()
		p2.load_snapshot(r.data["pool"], r.start_turn())
		t.eq(p2.rows.size(), Check.POOL_COUNT, "replay %d: the pool dump has 2000 records" % n)
		var want: Array = Check.unpack(int(r.data["orders"][0]["check"]))
		var got: Array = Check.unpack(p2.word(0, 0))
		t.eq([got[2], got[3]], [want[2], want[3]],
			"replay %d: the snapshot's low free list gives order 1's low-list nibbles" % n)
	# Replay 1's HIGH list does not move either before its first two orders
	# (17 and 25 turns in): only with the light pool left out does it match.
	if Replay.available(1):
		var r1 = Replay.new()
		r1.load_game(1)
		var p1 = ShadowPool.new()
		p1.load_snapshot(r1.data["pool"], r1.start_turn())
		var w1: Array = Check.unpack(int(r1.data["orders"][0]["check"]))
		var g1: Array = Check.unpack(p1.word(0, 0))
		t.eq([g1[4], g1[5]], [w1[4], w1[5]], "replay 1: the snapshot's high list (records 256..1839) gives order 1's high nibbles")
