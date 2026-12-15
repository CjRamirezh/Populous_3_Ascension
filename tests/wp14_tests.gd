extends RefCounted
#
# Work package WP14 of docs/gap-register.md (Boats and balloons). Bodies here;
# run_tests.gd's test_wp14 hands itself in as `t`. Each section names its row
# and the doc that holds the decode.

const PopWorld = preload("res://sim/World.gd")
const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const Vehicles = preload("res://sim/Vehicles.gd")
const Angel = preload("res://sim/Angel.gd")
const YPhys = preload("res://sim/EnginePhysics.gd")


func run(t) -> void:
	print("\n[WP14: boats and balloons]")
	_airship_collision_cell_list(t)
	_angel_vehicle_tests(t)
	_knock_reseat_chain(t)
	_passenger_paddle(t)
	_dip_splash(t)
	_vehicle_fog(t)
	_oracle_airship_step(t)
	_seek_late_pass(t)


func _flat(alt: int) -> PopWorld:
	var w := PopWorld.new()
	for y in range(128):
		for x in range(128):
			w.set_alt(x, y, alt)
	return w


# --- WP14-15 / WP14-04: FUN_00517e50 is a CELL-LIST test (vehicles.md 11.3) ---
# The first type-4 thing on the next point's cell that is not V, is not itself
# avoiding and has the airship bit R(sub)+0x15 & 1 answers 6. A BOAT on that
# cell is no obstacle; there is no distance constant.
func _airship_collision_cell_list(t) -> void:
	var w := _flat(100)
	var pe = People.new(null)
	var vs := Vehicles.new(null)
	vs.world = w
	vs.people = pe
	var A := vs.create(3, 0, Vehicles.cell_centre(30) + 200, Vehicles.cell_centre(30), false)
	var D: Dictionary = pe.spawn(2, 0, 30, 30)
	D["ordered"] = true
	D["ox"] = 40
	D["oy"] = 30
	vs.board(D, A)
	var B := vs.create(1, 0, Vehicles.cell_centre(31), Vehicles.cell_centre(30), false)
	A["flags92"] = int(A["flags92"]) & ~Vehicles.F_CLIMB
	A["heading"] = 0x200
	A["facing"] = 0x200
	A["speed"] = 110
	var x0 := int(A["x"])
	vs.air_step(A)
	t.eq(int(A["t9f"]), 0, "a BOAT on the airship's next cell does not start avoidance (R+0x15 & 1)")
	t.eq(int(A["x"]), YPhys.move(x0, int(A["y"]), 0x200, 110).x, "...the airship steps straight on")
	t.check(vs._airship_on(A, Vector2i(int(B["x"]), int(B["y"]))) == null,
		"FUN_00517e50 over the boat's own point answers nothing")
	# An airship ONE UNIT inside the next cell is hit; the same airship one unit
	# short of it (still on V's cell, and V is skipped) is not: the test is the cell.
	var A2 := vs.create(4, 1, Vehicles.cell_centre(32), Vehicles.cell_centre(30), false)
	A2["x"] = 32 * 512
	t.check(vs._airship_on(A, Vector2i(32 * 512 + 5, Vehicles.cell_centre(30))) == A2,
		"another airship anywhere on the cell is the obstacle")
	t.check(vs._airship_on(A, Vector2i(32 * 512 - 1, Vehicles.cell_centre(30))) == null,
		"...one unit over the cell line it is not, whatever the distance")
	var src := FileAccess.get_file_as_string("res://sim/Vehicles.gd")
	t.check(not src.contains("const AIR_GAP") and not src.contains("const SHOCK_LATERAL")
		and not src.contains("const SHOCK_UP") and not src.contains("const SHOCK_R "),
		"the unread AIR_GAP / SHOCK_* copies are gone (the shockwave record carries its own)")


# --- WP14-07: FUN_00466630 / FUN_004666a0 in the angel's flight ---------------
# 0x5a794d = 0x5a7938 + 0x15: the vehicle record's AIRSHIP bit. The wander modes
# (1, 5) set tgtSpd 0x30 over an airship, else 8; the carry's line ahead
# (FUN_004db420) fails on a cell holding any vehicle (angel_of_death.md 3.1, 3.7).
func _angel_vehicle_tests(t) -> void:
	var w := _flat(200)
	var ppl = People.new()
	var vs := Vehicles.new(null)
	vs.world = w
	vs.people = ppl
	var an = Angel.new()
	an.world = w
	an.people = ppl
	an.vehicles = vs
	an._spawn_angel(0, 40 * 512 + 256, 40 * 512 + 256)
	var a: Dictionary = an.angels[0]
	a["mode"] = 1
	a["wander_t"] = 5
	an._physics(a)
	t.eq(int(a["tgt_spd"]), 8, "wander mode with no vehicle below: target speed 8")
	var p: Dictionary = a["p"]
	var boat := vs.create(1, 1, int(p["px"]), int(p["py"]), false)
	an._physics(a)
	t.eq(int(a["tgt_spd"]), 8, "...a BOAT below does not hurry it (FUN_00466630 wants the airship bit)")
	vs.destroy(boat)
	var air := vs.create(3, 1, int(p["px"]), int(p["py"]), false)
	an._physics(a)
	t.eq(int(a["tgt_spd"]), 0x30, "...an AIRSHIP on its cell: 0x30 (0x4ddc0b)")
	vs.destroy(air)
	a["mode"] = 5
	vs.create(4, 1, int(p["px"]), int(p["py"]), false)
	an._physics(a)
	t.eq(int(a["tgt_spd"]), 0x30, "mode 5 shares the branch (jump table 0x4de418)")
	# The carry's line test ahead: clear over open ground, blocked by a boat.
	var w2 := _flat(200)
	var vs2 := Vehicles.new(null)
	vs2.world = w2
	vs2.people = ppl
	an.world = w2
	an.vehicles = vs2
	p["px"] = 60 * 512 + 256
	p["py"] = 60 * 512 + 256
	t.check(an._line_clear(a, 0x200, 0xa00, null), "the line 0xa00 ahead is clear")
	var b2 := vs2.create(1, 1, 62 * 512 + 256, 60 * 512 + 256, false)
	t.check(not an._line_clear(a, 0x200, 0xa00, null),
		"...a vehicle of any kind on it blocks it (FUN_004666a0, 0x4db588)")
	t.check(an._line_clear(a, 0x000, 0xa00, null), "...a line that misses the boat stays clear")
	vs2.destroy(b2)


# --- WP14-12: riders follow a knocked vehicle through the 0x8000 chain --------
# FUN_004ebec0 ends `+0x0c |= 4; +0x92 |= 0x8000 | 0x4000` and reads no seat;
# the state think's step-again sets `+0x92 |= 2` and the re-seat consumes it.
func _knock_reseat_chain(t) -> void:
	var w := _flat(0)
	var pe = People.new(null)
	var vs := Vehicles.new(null)
	vs.world = w
	vs.people = pe
	var V := vs.create(1, 0, Vehicles.cell_centre(50), Vehicles.cell_centre(50), false)
	var P: Dictionary = pe.spawn(2, 0, 50, 50)
	t.check(vs.board(P, V), "a passenger boards the idle boat")
	P["hop"] = 0
	vs.turn()
	V["vx"] = 150
	V["vy"] = 0
	vs.knock_turn(V)
	t.check((int(V["flags92"]) & Vehicles.F_DIP) != 0 and (int(V["flags92"]) & Vehicles.F_RESEAT) == 0,
		"the knock asks for a step (0x8000) and does not itself re-seat (no +0x92 |= 2)")
	V["vx"] = 150
	vs.turn()
	var rec := vs.type_rec(1)
	var s := Vehicles.seat_pos(int(V["x"]), int(V["y"]), int(V["z"]) + int(V.get("bob", 0)),
		int(V["facing"]), int(rec["seat_row"]), 0)
	t.eq(Vector2i(vs._pos_x(P), vs._pos_y(P)), Vector2i(s.x, s.y),
		"...and after the think the rider sits on the moved boat's seat (the chain re-seats)")


# --- WP14-11: who paddles (FUN_004d4040, vehicles.md 3.5) --------------------
# `+0x10 & 0x800000` is set for every person at create (0x4d5a23) and cleared
# only for the wild man and the angel, so an AIRSHIP's passengers paddle too.
func _passenger_paddle(t) -> void:
	for st in [2, 3, 4, 5, 6, 7]:
		t.check(Vehicles.passenger_paddles(st, false), "subtype %d aboard paddles (boat or airship alike)" % st)
	t.check(not Vehicles.passenger_paddles(1, false), "the wild man's bit is cleared (0x4d24d3): no paddle")
	t.check(not Vehicles.passenger_paddles(8, false), "...nor the angel's (0x4d2633)")
	t.check(not Vehicles.passenger_paddles(2, true), "+0x76 & 0x200 (keep_facing) refuses the override (0x4d4098)")
	for st in [0xb, 0xe, 0x29]:
		t.check(not Vehicles.passenger_paddles(2, false, st), "state 0x%x refuses the override" % st)
	var w := _flat(100)
	var pe = People.new(null)
	var vs := Vehicles.new(null)
	vs.world = w
	vs.people = pe
	var A := vs.create(3, 0, Vehicles.cell_centre(40), Vehicles.cell_centre(40), false)
	var D: Dictionary = pe.spawn(2, 0, 40, 40)
	vs.board(D, A)
	D["ordered"] = false
	t.check(not vs.passenger_animates(A), "a driver with no speed: the passengers hold their frame")
	D["ordered"] = true
	D["ox"] = 60
	D["oy"] = 40
	t.check(vs.passenger_animates(A), "...a driver with somewhere to go: they paddle")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var body := src.substr(src.find("func _draw_aboard("), 2600)
	t.check(body.contains("Vehicles.passenger_paddles(") and body.contains("vehicles.passenger_animates(vv)")
		and not body.contains("ACTION_JUMP if air"),
		"Main draws passengers by the decoded rule (no airship jump-pose special case)")


# --- WP14-13: the dip's water splash (FUN_00466be0, vehicles.md 6.3) ---------
# At +0xa0 == 4 a BOAT with z <= 0 raises effect 7/0x41 at its position, owner
# 0xff; Main draws it as the debris splash run (sprites 1304..1319).
func _dip_splash(t) -> void:
	var w := _flat(0)
	var vs := Vehicles.new(null)
	vs.world = w
	vs.people = People.new(null)
	var V := vs.create(1, 2, Vehicles.cell_centre(20) + 77, Vehicles.cell_centre(21) - 30, false)
	V["ta0"] = 2                     # an unload's seed
	var got: Array = []
	for i in range(4):
		vs.events.clear()
		vs._dip(V)
		for e in vs.events:
			if String(e["kind"]) == "splash":
				got.append(e)
	t.eq(got.size(), 1, "an unload's dip raises ONE splash (at +0xa0 == 4)")
	if got.size() == 1:
		var e: Dictionary = got[0]
		t.eq([int(e["type"]), int(e["sub"]), int(e["owner"]), int(e["x"]), int(e["y"])],
			[7, 0x41, 0xff, int(V["x"]), int(V["y"])], "...effect 7/0x41, unowned, at the boat")
	var A := vs.create(3, 2, Vehicles.cell_centre(30), Vehicles.cell_centre(30), false)
	A["ta0"] = 2
	A["z"] = 0
	var air_splash := false
	for i in range(4):
		vs.events.clear()
		vs._dip(A)
		for e in vs.events:
			air_splash = air_splash or String(e["kind"]) == "splash"
	t.check(not air_splash, "an airship's dip makes no splash (R+0x15 & 1)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var i0 := src.find("\t\t\t\"splash\":\n\t\t\t\t# The dip's effect 7/65")
	t.check(i0 >= 0 and src.substr(i0, 300).contains("_debris_landed(int(e[\"x\"]), int(e[\"y\"]), DebrisFlight.FX_SPLASH)"),
		"Main draws the vehicle splash (no longer a TODO pass)")


# --- WP14-10: the vehicle map reveal (0x4e86b7 boat, 0x4e8d9b airship) -------
# Fog on and the DRIVER the local player's: the look-ahead from the driver along
# his facing; any unexplored cell -> FUN_00450610(2, V's cell). Every step.
func _vehicle_fog(t) -> void:
	var w := _flat(100)
	w.fog_on = true
	var pe = People.new(null)
	pe.fog_world = w
	pe.local_player = 0
	var vs := Vehicles.new(null)
	vs.world = w
	vs.people = pe
	var A := vs.create(3, 0, Vehicles.cell_centre(40), Vehicles.cell_centre(40), false)
	var D: Dictionary = pe.spawn(2, 0, 40, 40)
	D["ordered"] = true
	D["ox"] = 60
	D["oy"] = 40
	vs.board(D, A)
	vs.reseat(A)
	pe.move_to(D, 41, 40)           # a relink aboard into a new cell
	t.eq(int(w.explored[PopWorld.idx(41, 40)]), 0,
		"a passenger's relink reveals nothing (he runs no person physics)")
	pe.move_to(D, 40, 40)
	A["flags92"] = int(A["flags92"]) & ~Vehicles.F_CLIMB
	A["heading"] = 0x200
	A["facing"] = 0x200
	A["speed"] = 50
	vs.air_step(A)
	var cx := Vehicles.cell_of(int(A["x"]))
	var cy := Vehicles.cell_of(int(A["y"]))
	t.eq(int(w.explored[PopWorld.idx(cx, cy)]), 1, "the local driver's airship step reveals its cell")
	t.eq(int(w.explored[PopWorld.idx(cx + 5, cy)]), 1, "...the r = 5 disc round the airship")
	t.eq(int(w.explored[PopWorld.idx(cx + 6, cy)]), 0, "...and no further")
	# Someone else's airship reveals nothing for us.
	var w2 := _flat(100)
	w2.fog_on = true
	var pe2 = People.new(null)
	pe2.fog_world = w2
	pe2.local_player = 0
	var vs2 := Vehicles.new(null)
	vs2.world = w2
	vs2.people = pe2
	var B := vs2.create(3, 1, Vehicles.cell_centre(40), Vehicles.cell_centre(40), false)
	var E: Dictionary = pe2.spawn(2, 1, 40, 40)
	E["ordered"] = true
	E["ox"] = 60
	E["oy"] = 40
	vs2.board(E, B)
	B["flags92"] = int(B["flags92"]) & ~Vehicles.F_CLIMB
	B["speed"] = 50
	vs2.air_step(B)
	var any := 0
	for i in range(PopWorld.CELLS):
		any += int(w2.explored[i])
	t.eq(any, 0, "an enemy driver's airship reveals nothing for the local player")
	# A boat (FUN_004e7fb0's step) does the same.
	var w3 := _flat(0)
	w3.fog_on = true
	var pe3 = People.new(null)
	pe3.fog_world = w3
	pe3.local_player = 0
	var vs3 := Vehicles.new(null)
	vs3.world = w3
	vs3.people = pe3
	var S := vs3.create(1, 0, Vehicles.cell_centre(70), Vehicles.cell_centre(70), false)
	var F: Dictionary = pe3.spawn(2, 0, 70, 70)
	F["ordered"] = true
	F["ox"] = 90
	F["oy"] = 70
	vs3.board(F, S)
	S["speed"] = 50
	vs3.boat_step(S)
	t.eq(int(w3.explored[PopWorld.idx(Vehicles.cell_of(int(S["x"])), Vehicles.cell_of(int(S["y"])))]), 1,
		"the local driver's boat step reveals its cell")


# --- WP14-05: the airship step held to the exe (gamedata/oracle/airship_step) -
func _oracle_airship_step(t) -> void:
	var f := FileAccess.open("res://gamedata/oracle/airship_step.json", FileAccess.READ)
	if f == null:
		t.check(false, "airship_step oracle fixture present")
		return
	var doc: Dictionary = JSON.parse_string(f.get_as_text())
	var fl: Array = doc["fields"]
	var w := _flat(0)
	var bad := 0
	var first := ""
	for row in doc["cases"]:
		var R := {}
		for i in range(fl.size()):
			R[fl[i]] = row[i]
		var vs := Vehicles.new(null)
		vs.world = w
		var V := vs.create(int(R["sub"]), 0, int(R["x"]), int(R["y"]), false)
		V["x"] = int(R["x"])
		V["y"] = int(R["y"])
		V["speed"] = int(R["speed"])
		V["heading"] = int(R["heading"])
		V["facing"] = int(R["facing"])
		V["flags92"] = int(R["flags92"])
		V["t9f"] = int(R["t9f"])
		V["t9c"] = int(R["t9c"])
		V["slots"][0] = null if int(R["tx"]) < 0 else \
			{"ox": int(R["tx"]) >> 9, "oy": int(R["ty"]) >> 9, "owner": 0}
		if String(R["wkind"]) != "none":
			var W := vs.create(int(R["wsub"]), 1, int(R["wx"]), int(R["wy"]), false)
			W["x"] = int(R["wx"])
			W["y"] = int(R["wy"])
			W["t9f"] = int(R["w9f"])
		vs._lcg = int(R["seed"])
		var calls: Array = []
		vs.air_step(V, func(): calls.append("height"))
		var got := [int(V["x"]), int(V["y"]), int(V["facing"]), int(V["heading"]), int(V["speed"]),
			int(V["t9f"]), int(V["t9c"]), int(V["flags92"]) & ~0x80000, vs._lcg]
		var want := [int(R["x_after"]), int(R["y_after"]), int(R["facing_after"]),
			int(R["heading_after"]), int(R["speed_after"]), int(R["t9f_after"]),
			int(R["t9c_after"]), int(R["flags92_after"]), int(R["seed_after"])]
		if got != want:
			bad += 1
			if first == "":
				first = "%s: got %s want %s" % [str(row.slice(0, 17)), str(got), str(want)]
	t.eq(bad, 0, "FUN_004e89a0 airship step matches the exe on all %d cases %s" % [
		(doc["cases"] as Array).size(), first])


# --- WP14-14 (the part that is not construction): command 0x22's pass split --
# Pass 0 takes the selected people without `+0x0e & 0x80`, pass 1 those with
# it - the byte-view of `+0x0c & 0x800000`, inside a building.
func _seek_late_pass(t) -> void:
	t.eq(0x800000 >> 16, 0x80, "+0x0e & 0x80 is +0x0c & 0x800000 (same bit, byte view)")
	var src := FileAccess.get_file_as_string("res://Main.gd")
	var body := src.substr(src.find("func _order_seek_buildings("), 2000)
	t.check(body.contains("\"late\": (int(u.get(\"flags\", 0)) & Buildings.FLAG_IN_BUILDING) != 0"),
		"Main feeds SeekBuildings the inside-a-building bit as the late pass")
