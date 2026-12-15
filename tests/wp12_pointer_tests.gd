extends RefCounted
#
# The Ctrl order chain (sim/OrderChain.gd, pointer_actions.md §11) and its
# wiring in Main (_chain_click / _chain_append / _pump_order_chains).

const OrderChain = preload("res://sim/OrderChain.gd")
const OsPointer = preload("res://ui/OsPointer.gd")
const PopWorld = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")


func run(t) -> void:
	print("\n[order chain: Ctrl links, the 8-link cap, the final click]")
	_rules(t)
	_oracle(t)
	_main_chain(t)
	_band_crews(t)
	_refused_tip(t)
	_order_flash(t)
	_pointer_cell(t)
	_shift_eject(t)
	_beam_extremes(t)


# FUN_00424d30's extremes and clamps (0x424d9a..0x424e90).
func _beam_extremes(t) -> void:
	var M = load("res://Main.gd")
	var scr := Vector2(640, 480)
	var ex: Array = M.beam_extremes([Vector2(100, 50), Vector2(300, 60), Vector2(200, 400)], scr)
	t.eq(ex, [Vector2(100, 50), Vector2(300, 60)], "leftmost and rightmost corner on screen")
	ex = M.beam_extremes([Vector2(-40, -10), Vector2(700, 520)], scr)
	t.eq(ex, [Vector2(0, 0), Vector2(640, 480)], "both clamped to the screen (0x424e12, 0x424de7, 0x424e4f)")
	ex = M.beam_extremes([Vector2(100, 50), Vector2(100, 90), Vector2(300, 60), Vector2(300, 70)], scr)
	t.eq(ex, [Vector2(100, 50), Vector2(300, 60)], "strict compares: the first of a tie wins")


# Event 0x74 / order 0x2b: FUN_004ff150's gate (0x4ff150..0x4ff1c5).
func _shift_eject(t) -> void:
	var M = load("res://Main.gd")
	var B = load("res://sim/Buildings.gd")
	var m = M.new()
	m.world = PopWorld.new()
	m.units = []
	m.buildings = B.new()
	m.buildings.register(7, "obj118", 60, 60, 0, 1, 0)
	m.buildings.register(8, "obj118", 70, 70, 0, 1, 2)
	t.check(m._shift_eject_at(Vector2i(60, 60)), "Shift+press on our own building is taken (order 0x2b)")
	t.check(not m._shift_eject_at(Vector2i(70, 70)), "...not on another tribe's (0x4ff1bb)")
	t.check(not m._shift_eject_at(Vector2i(20, 20)), "...nor on bare ground (cell+1 & 2, 0x4ff189)")
	var made: Array = []
	var u := _mk_unit(m, made, Person.M_PERSON_BRAVE, 50, 50)
	t.check(not m._shift_eject_at(Vector2i(60, 60)), "...nor with anyone selected (pointer mode 0 only)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	t.check(src.contains("if event.shift_pressed and _shift_eject(event.position):"),
		"the world press runs it before a drag can start")
	m.units = []
	for nd in made:
		nd.free()
	m.free()
	var _u = u


# [0x87caba]: FUN_0046e250 (0x46e2b2..0x46e422).
func _pointer_cell(t) -> void:
	var M = load("res://Main.gd")
	var none := Vector2(-1, -1)
	var g := Vector2(10, 10)
	t.eq(M.pointer_cell_from(none, none, none, g), g, "nothing picked: the ground face's cell")
	t.eq(M.pointer_cell_from(Vector2(3, 4), Vector2(7, 7), none, g), Vector2(3, 4),
		"PICK A (a sprite): its own cell, before any model (0x46e32e)")
	t.eq(M.pointer_cell_from(none, Vector2(7, 8), none, g), Vector2(7, 8),
		"PICK B a building: its FRONT point (FUN_00404420)")
	t.eq(M.pointer_cell_from(none, none, Vector2(5, 6), g), Vector2(5, 6),
		"PICK B another model (a tree): its position, not the ground behind it")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var body := src.split("func _click_select(")[1].split("\nfunc ")[0]
	t.check(body.contains("_pointer_cell(screen_pos)"), "the world click orders at the pointer cell")


# [0x89bc20] / [0x89bc1e]: FUN_004aa8b0 0x4aa9c0, FUN_004b0080, FUN_00475860.
func _order_flash(t) -> void:
	print("\n[hover bracket: the ordered target's flash]")
	var HB = load("res://render/HoverBracket.gd")
	t.eq(HB.passes_shade(10, true), [4, 15], "the ordered target on an even frame: four passes at 15")
	t.eq(HB.passes_shade(11, true), [2, HB.shade(11)], "...on an odd frame the ordinary two, pulsing")
	t.eq(HB.passes_shade(10, false), [2, HB.shade(10)], "any other hovered thing: two passes, pulsing")
	# 0x4672ce: +0x10 & 0x20 (every spy) takes the own-unit rule.
	t.check(HB.allows(2, 0, true, false, false, false, false, true),
		"an enemy spy is bracketed with no followers selected (spy bit, 0x4672ce)")
	t.check(not HB.allows(2, 0, true, false, false, false, false, false),
		"...an enemy brave is not")
	t.check(not HB.allows(2, 0, true, false, true, true, false, true),
		"...and the spy is held to the own rule: not while aboard")
	# [0x74a2fc] (0x46e1cd..0x46e21a)
	t.check(HB.gate_open(false, false, false, false), "the bracket gate is open in ordinary play")
	t.check(not HB.gate_open(true, false, false, false), "...shut while the message box is up")
	t.check(not HB.gate_open(false, true, false, false), "...while input is locked")
	t.check(not HB.gate_open(false, false, true, false), "...while the info popup is up")
	t.check(not HB.gate_open(false, false, false, true), "...while window 2 is open")
	var msrc := FileAccess.get_file_as_string("res://Main.gd")
	t.check(msrc.contains("HoverBracket.gate_open(messages != null and messages.is_box_up(),"),
		"Main feeds the gate before choosing the bracket's target")
	var hb = HB.new()
	var nd := Node3D.new()
	hb.flash(nd)
	for i in range(4):
		hb.flash_tick()
	t.check(hb.flash_target == nd, "the target holds for the first four drawn frames")
	hb.flash_tick()
	t.check(hb.flash_target == null, "...and FUN_004b0080 clears it on the fifth")
	hb.free()
	nd.free()


# [0x68c6c0] & 1, FUN_0049a060 -> FUN_0044d2a0 (0x44d41a..0x44d45a).
func _refused_tip(t) -> void:
	print("\n[refused placement click: the next cell tip]")
	var ML = load("res://ui/MessageLayer.gd")
	var ml = ML.new()
	ml.tips_enabled = true
	var a := ["fog", Vector2i(10, 10)]
	var b := ["fog", Vector2i(11, 10)]
	var c := ["cell", Vector2i(12, 10)]
	ml.hover_tip(a, "Unexplored", true)
	ml.refused_next = true
	ml.hover_tip(a, "Unexplored", true)
	t.check(ml.tip_text == "" and ml.refused_next,
		"on the cell already being timed nothing happens yet (0x44d2d3: same cell)")
	ml.hover_tip(b, "Unexplored", true)
	t.eq(ml.tip_text, "Unexplored", "a new cell with text shows its tip AT ONCE ([0x68c6af])")
	t.check(ml.hover_red, "...with the error fill ([0x68c6bf] = 1)")
	t.check(not ml.refused_next, "...and the flag is spent (0x44d45a)")
	ml.hover_tip(a, "Unexplored", true)
	t.check(not ml.hover_red and ml.tip_text == "", "the next new cell is an ordinary tip again")
	ml.refused_next = true
	ml.hover_tip(c, "", true)
	t.check(not ml.refused_next, "a new cell with NO text drops the flag (0x44d365)")
	ml.hover_tip(b, "Unexplored", true)
	t.check(not ml.hover_red and ml.tip_text == "", "...so the cell after it is not red")
	# Refused while resting on a cell with no text: the engine remembers that
	# cell too ([0x68c6a5] is written before the text is looked up, 0x44d330),
	# so the flag waits for the NEXT cell.
	ml.hover_tip(c, "", true)
	ml.refused_next = true
	ml.hover_tip(c, "", true)
	t.check(ml.refused_next, "refused on a textless cell: the flag waits while the pointer stays")
	ml.hover_tip(b, "Unexplored", true)
	t.check(ml.hover_red and ml.tip_text == "Unexplored", "...and fires on the next cell with text")
	ml.hover_tip(a, "Unexplored", true)
	ml.refused_next = true
	ml.hover_tip(["u", 7], "Brave", false)
	t.check(ml.refused_next, "a thing tip does not spend it (only FUN_0044d2a0 tests the bit)")
	ml.hover_tip(a, "Unexplored", true)
	t.check(ml.hover_red, "...the next cell tip does")
	ml.free()


# FUN_004449d0's two vetoes and its vehicle arms (0x444ba7, 0x444cdf, 0x444da5).
func _band_crews(t) -> void:
	print("\n[drag band: tower men, vehicle crews]")
	var MainScript = load("res://Main.gd")
	var DB = load("res://sim/DragBand.gd")
	var m = MainScript.new()
	m.world = PopWorld.new()
	m.units = []
	var made: Array = []
	var aboard := _mk_unit(m, made, Person.M_PERSON_BRAVE, 64, 64)
	aboard["veh"] = 5
	var mate := _mk_unit(m, made, Person.M_PERSON_BRAVE, 90, 90)
	mate["veh"] = 5
	var tower := _mk_unit(m, made, Person.M_PERSON_BRAVE, 64, 64)
	tower["tower"] = 3
	var rider := _mk_unit(m, made, Person.M_PERSON_BRAVE, 20, 20)
	rider["veh"] = 6
	var lone := _mk_unit(m, made, Person.M_PERSON_BRAVE, 30, 30)
	lone["veh"] = 7
	for u in m.units:
		u["selected"] = false
	m.vehicles = load("res://sim/Vehicles.gd").new()
	var c64: int = DB.grid_to_engine(64.0)
	m.vehicles.items = {
		5: {"owner": 0, "count": 2, "x": 90 * 512 + 256, "y": 90 * 512 + 256},
		6: {"owner": 0, "count": 1, "x": c64, "y": c64},
		7: {"owner": 1, "count": 1, "x": c64, "y": c64},
	}
	var ax: int = DB.grid_to_engine(63.5)
	var cx: int = DB.grid_to_engine(64.5)
	var bd: Dictionary = DB.band(ax, ax, cx, cx, 0)
	var recs: Array = DB.selection_records(ax, ax, DB.pack(0, int(bd["heading"]), int(bd["dist"])))
	var hits: Array = m._units_in_band(recs)
	t.check(hits.has(aboard), "the passenger standing in the band is taken")
	t.check(hits.has(mate), "...and so is his fellow passenger outside it (0x444cdf)")
	t.check(not hits.has(tower), "a man up a guard tower is not (FUN_004de610, 0x444ba7)")
	t.check(hits.has(rider), "our vehicle in the band brings its crew (0x444da5)")
	t.check(not hits.has(lone), "...another tribe's vehicle does not")
	m.units = []
	for nd in made:
		nd.free()
	m.free()


func _fixture(t, name: String) -> Dictionary:
	var path := "res://gamedata/oracle/%s.json" % name
	if not FileAccess.file_exists(path):
		t.skipped += 1
		print("  (skip: no %s)" % path)
		return {}
	var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
	return doc if doc is Dictionary else {}


# Held to D3DPopTB.exe: FUN_004358f0 (the bump) and FUN_00444f60 (the handler).
func _oracle(t) -> void:
	var bump := _fixture(t, "wp12_chain_bump")
	var bad := 0
	for c in bump.get("cases", []):
		var oc := OrderChain.new()
		oc.count = int(c[1])
		oc.step = int(c[2])
		oc.bump()
		if oc.count != int(c[3]) or oc.step != int(c[4]):
			bad += 1
			if bad <= 3:
				t.check(false, "bump %s: ours count %d step %d" % [str(c), oc.count, oc.step])
	if not bump.is_empty():
		t.eq(bad, 0, "FUN_004358f0: every one of %d (count, step) cases" % bump["cases"].size())
	var hd := _fixture(t, "wp12_chain_handle")
	var Cursor = load("res://ui/ActionCursor.gd")
	bad = 0
	for c in hd.get("cases", []):
		var flags := int(Cursor.command(int(c[1])).get("flags", 0))
		var r := OrderChain.handle(int(c[0]), flags, int(c[2]) != 0)
		var got := [int(r["n"]), 1 if r["clear"] else 0, 1 if r["final"] else 0,
			1 if r["deselect"] else 0]
		if got != [int(c[3]), int(c[4]), int(c[5]), int(c[6])]:
			bad += 1
			if bad <= 3:
				t.check(false, "handle %s: ours %s" % [str(c), str(got)])
	if not hd.is_empty():
		t.eq(bad, 0, "FUN_00444f60: every one of %d packet/kind/stay cases" % hd["cases"].size())


func _rules(t) -> void:
	var c := OrderChain.new()
	t.eq(c.packet(false), 0x57, "a plain click at step 0 is packet 0x57 (0x4aa92d: 0x20 + 0x37)")
	t.eq(c.packet(true), 0x37, "a Ctrl click at step 0 is packet 0x37, a link")
	var r: Dictionary = c.click(true, 0, true)
	t.eq(int(r["n"]), 0, "the first link fills slot 0")
	t.check(bool(r["clear"]), "...which clears each selected queue first (FUN_00435c40)")
	t.check(not bool(r["final"]) and not bool(r["deselect"]), "...and is not final")
	t.eq(c.step, 1, "FUN_004358f0 moves the step to 1 (the pointer's '2')")
	t.eq(OsPointer.frame_for(OsPointer.MODE_FOLLOWERS, c.step, true, 0), 15,
		"so the OS pointer is POINT0-0 15, the arrow with a 2 (FUN_0047beb0)")
	for i in range(6):
		r = c.click(true, 0, true)
		t.eq(int(r["n"]), i + 1, "Ctrl link %d fills slot %d" % [i + 2, i + 1])
	t.eq(c.step, 7, "seven links in, the step is 7")
	t.check(not c.link_honoured(true), "at step 7 Ctrl is no longer honoured (0x4aa8df)")
	r = c.click(true, 0, true)
	t.eq(int(r["packet"]), 0x5e, "the eighth click is packet 0x5e even with Ctrl down")
	t.check(bool(r["final"]), "...final")
	t.check(bool(r["deselect"]), "...and deselects even with Stay Selected (0x4450cb)")
	t.eq(c.step, 0, "...and the chain resets (FUN_00436ff0)")
	t.eq(c.count, 0, "...count too")
	# A plain click after links is the LAST link, appended, not a replacement.
	c.click(true, 0, true)
	c.click(true, 0, true)
	r = c.click(false, 0, true)
	t.eq(int(r["packet"]), 0x59, "a plain click at step 2 is packet 0x57 + 2")
	t.eq(int(r["n"]), 2, "...filling slot 2")
	t.check(not bool(r["clear"]), "...without clearing the queues")
	t.check(bool(r["final"]) and not bool(r["deselect"]),
		"...final, kept selected when the stay bit rides with it")
	t.eq(c.step, 0, "...and the chain is closed")
	# A command flagged final (flags & 0x2000) closes the chain from a link.
	r = c.click(true, 0x2000, false)
	t.check(bool(r["final"]) and bool(r["deselect"]), "a 0x2000 command is final")
	t.eq(c.step, 0, "...and the bump is undone by the reset")
	# FUN_004358f0's wrap: step > min(count, 7) -> 0.
	var w := OrderChain.new()
	w.count = 0
	w.step = 3
	w.bump()
	t.eq(w.step, 0, "the step wraps to 0 once it passes the link count")


func _mk_unit(m, made: Array, sub: int, x: int, y: int) -> Dictionary:
	var nd := Node3D.new()
	made.append(nd)
	var u := {"node": nd, "gx": x, "gy": y, "fx": float(x), "fy": float(y),
		"subtype": sub, "owner": 0, "selected": true,
		"kind": "brave" if sub == Person.M_PERSON_BRAVE else "warrior"}
	m.units.append(u)
	return u


func _main_chain(t) -> void:
	var MainScript = load("res://Main.gd")
	var m = MainScript.new()
	m.world = PopWorld.new()
	for y in range(128):
		for x in range(128):
			m.world.set_alt(x, y, 200)
	m.people = People.new()
	m.units = []
	var made: Array = []
	var a := _mk_unit(m, made, Person.M_PERSON_BRAVE, 60, 60)
	var b := _mk_unit(m, made, Person.M_PERSON_BRAVE, 61, 60)
	m._route_budget_left = 0          # orders queue their route: no planner needed
	var mv := {"cmd": 3, "refused": false, "cell": Vector2i(-1, -1), "f": 1, "sel": 4,
		"head": -1, "tree": Vector2i(-1, -1), "vehicle": 0}
	var flags := 0
	# Ctrl click 1: slot 0, the order starts now.
	m._chain_click(Vector2(-1e6, -1e6), Vector2(70, 60), mv, true, flags, true)
	t.eq(Vector2i(int(a.get("ox", -1)), int(a.get("oy", -1))), Vector2i(70, 60),
		"the first Ctrl link is carried out at once")
	t.eq(m.order_chain_step, 1, "Main's pointer step follows the chain (frame 15)")
	# Ctrl click 2: appended behind the walk.
	m._chain_click(Vector2(-1e6, -1e6), Vector2(80, 60), mv, true, flags, true)
	t.eq(int(a.get("ox", -1)), 70, "a second link does not replace the walk in progress")
	t.eq(OrderChain.pending(a).size(), 1, "...it is queued behind it")
	t.eq(m.order_chain_step, 2, "...and the pointer shows 3")
	# A plain click closes the chain as its last link.
	m._chain_click(Vector2(-1e6, -1e6), Vector2(90, 60), mv, false, flags, true)
	t.eq(OrderChain.pending(a).size(), 2, "a plain click after links is APPENDED (n = step)")
	t.eq(m.order_chain_step, 0, "...and closes the chain")
	t.check(bool(a.get("selected", false)), "...Stay Selected keeps the selection")
	# Nothing starts while the walk holds a command.
	m._pump_order_chains()
	t.eq(int(a.get("ox", -1)), 70, "the queue waits while the current command runs")
	# Arrival retires it: the next link starts.
	a["ordered"] = false
	b["ordered"] = false
	m._pump_order_chains()
	t.eq(int(a.get("ox", -1)), 80, "the walk retired, the second link starts")
	t.eq(int(b.get("ox", -1)), 80, "...for every person the links were given to")
	a["ordered"] = false
	m._pump_order_chains()
	t.eq(int(a.get("ox", -1)), 90, "...then the last")
	t.check(not OrderChain.has_pending(a), "...and the queue is empty")
	# A fresh plain click at step 0 replaces everything.
	OrderChain.append(b, {"cell": Vector2(99, 99), "act": mv})
	m._chain_click(Vector2(-1e6, -1e6), Vector2(50, 50), mv, false, flags, true)
	t.eq(int(b.get("ox", -1)), 50, "a plain click at step 0 orders at once")
	t.check(not OrderChain.has_pending(b), "...and clears the queued links (FUN_00435c40)")
	# The mask: a build link is not given to a warrior.
	var w := _mk_unit(m, made, Person.M_PERSON_WARRIOR, 62, 60)
	var rec6: Dictionary = m.ActionCursor.command(6)
	t.check(not MainScript._link_accepts(w, rec6), "command 6's mask refuses a warrior")
	t.check(MainScript._link_accepts(a, rec6), "...and admits a brave")
	var ghost := {"subtype": Person.M_PERSON_BRAVE, "flags2": Person.FLAG2_GHOST}
	t.check(not MainScript._link_accepts(ghost, rec6),
		"a ghost brave is gated on flags & 0x4000000, which command 6 lacks")
	t.check(MainScript._link_accepts(ghost, m.ActionCursor.command(3)),
		"...and command 3 (move) has (0x435e29: record byte +0x15 & 4)")
	# The eighth link deselects whatever Stay Selected says.
	m.order_chain.step = 7
	m.order_chain.count = 7
	a["ordered"] = true
	m._chain_click(Vector2(-1e6, -1e6), Vector2(40, 40), mv, true, flags, true)
	t.check(not bool(a.get("selected", false)), "the eighth link deselects (0x4450cb)")
	t.eq(m.order_chain_step, 0, "...and closes the chain")
	# A plain drag that selects anyone resets the chain (0x444c12).
	m.order_chain.step = 3
	m.order_chain.count = 3
	m._select_hits([a], false)
	t.eq(m.order_chain.step, 0, "a plain drag-select resets the chain")
	m.order_chain.step = 3
	m._select_hits([a], true)
	t.eq(m.order_chain.step, 3, "...a Ctrl drag does not")
	m.units = []
	for nd in made:
		nd.free()
	m.free()
