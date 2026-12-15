extends RefCounted
#
# Work package WP03 (docs/gap-register.md, "Combat core"): the small decodes
# closed together, each with a control that shows the check CAN fail. Bodies
# here; run_tests.gd's test_wp03 hands itself in as `t`.
#
#  1. The scan hit's flag byte (FUN_0051e5e0 0x51e5e3..0x51e698): 0x20, 0x30
#     for a scanner in a flag-8 state (the CHASE bit FUN_0051c4c0 reads), | 2
#     for a building hit.
#  2. The pickers' subtype-10 rule reads the CHOOSER's player[+0xc1f]
#     (0x51c829 / 0x51d543), not the building owner's.
#  3. The click walk's blocked test reads the walker's real foot-escape bit
#     (+0x0f & 0x20 = +0x0c & 0x20000000), not "he stands on a footprint".
#  4. The aim override +0x12 & 8 is "heading for a door" (+0x10 & 0x80000,
#     0x51a3c6): the pick gate measures from his walk goal, the door.
#  5. The chase's lost-target tests run only after a FAILED plan (0x51c00e).

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Combat = preload("res://sim/Combat.gd")
const TargetPick = preload("res://sim/TargetPick.gd")
const AttackCommand = preload("res://sim/AttackCommand.gd")
const PersonMover = preload("res://sim/PersonMover.gd")
const Rig = preload("res://tests/guard_staged.gd").Rig


func run(t) -> void:
	print("\n[WP03: the chase bit, the computer chooser, the foot-escape bit, the door aim]")
	_flag_byte(t)
	_chooser_computer(t)
	_foot_escape(t)
	_door_aim(t)
	_fw_turns(t)
	_fw_aboard(t)
	_close_in_failed(t)
	_cast_interrupted(t)
	_duel_knock(t)
	_duel_knock_then_fireball(t)
	_grant_message(t)


func _flag_byte(t) -> void:
	t.eq(Combat.scan_cmd_flags(false, false), 0x20, "scan hit flags: 0x20 for a scanner not in a flag-8 state")
	t.eq(Combat.scan_cmd_flags(true, false), 0x30, "...0x30 (the chase bit 0x10) in a flag-8 state")
	t.eq(Combat.scan_cmd_flags(true, true), 0x32, "...| 2 for a building hit")
	t.eq(Combat.scan_cmd_flags(false, true), 0x22, "...0x22 for a building hit without flagA")
	# Live: an idle (standing, state 19) brave's scan makes a 0x15 carrying 0x10.
	var r := Rig.new()
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var _b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	var got := -1
	for _i in range(8):
		r.cb.turn()
		var c = a.get("acmd")
		if c == null and a.has("atk"):
			c = a["atk"].get("cmd")
		if c != null:
			got = int(c["flags"])
			break
	t.check(got >= 0, "live: a standing brave beside an enemy gets a scan-made 0x15")
	t.eq(got & 0x10, 0x10, "...whose flag byte carries the chase bit (state 19 has flag 8)")
	# The chase bit decides a FULL melee that is already claimed (FUN_0051c4c0).
	var full := {"view": {}, "kind": TargetPick.K_FULL, "dist": 100, "claimed100000": true}
	t.eq(Combat.pick_unit([full], true), 0, "a chaser takes the first full melee even when claimed")
	t.eq(Combat.pick_unit([full], false), -1, "control: without the chase bit, nothing")


func _chooser_computer(t) -> void:
	var sc := TargetPick.Scene.new()
	var me := {"owner": 1}
	var b := {"owner": 0, "sub": 10}
	sc.chooser_computer = true
	t.check(not TargetPick._gather_building_ok(me, b, sc, false),
		"a computer player's chooser never lists a subtype-10 building (0x51c83b)")
	sc.chooser_computer = false
	t.check(TargetPick._gather_building_ok(me, b, sc, false),
		"control: a human's chooser does")
	b["sub"] = 1
	sc.chooser_computer = true
	t.check(TargetPick._gather_building_ok(me, b, sc, false),
		"...and the rule is subtype 10 only")
	# The live scene sets it from the CHOOSER's owner.
	var r := Rig.new()
	r.cb.owner_is_computer = func(o: int) -> bool: return o == 1
	var red: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 20, 20)
	var blue: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 22, 20)
	t.check(bool(r.cb.live_scene(red, Callable()).chooser_computer), "live: a red (computer) chooser")
	t.check(not bool(r.cb.live_scene(blue, Callable()).chooser_computer), "...a blue (human) chooser is not")


func _foot_escape(t) -> void:
	var r := Rig.new()
	r.cb.building_at = func(cx: int, cy: int) -> int: return 5 if cx == 30 and cy == 30 else -1
	var p: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 30, 30)
	p["flags"] = int(p.get("flags", 0)) & ~PersonMover.F_FOOT_ESCAPE
	t.check(r.cb.walk_blocked(p, 30, 30),
		"standing in a footprint WITHOUT the foot-escape bit: his own building's cell blocks (FUN_00518070)")
	p["flags"] = int(p["flags"]) | PersonMover.F_FOOT_ESCAPE
	t.check(not r.cb.walk_blocked(p, 30, 30), "...with +0x0f & 0x20 (foot escape) it is his way out")
	t.check(not r.cb.walk_blocked(p, 31, 30), "control: open ground is not blocked")


func _door_aim(t) -> void:
	var r := Rig.new()
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 60, 40)
	a["attack"] = b
	var cmd := Combat.clicked_command()
	cmd["first"] = false
	cmd["goal"] = Vector2i(40 * 512 + 256, 40 * 512 + 256)     # his walk goal: right here
	t.check(not r.cb.command_gate(a, cmd), "a 0x1c gate aims at the target, 20 cells off: shut")
	cmd["door"] = true
	t.check(r.cb.command_gate(a, cmd),
		"...heading for a door (+0x12 & 8): the gate aims at his walk goal +0x4f and opens")
	cmd["goal"] = Vector2i(60 * 512 + 256, 40 * 512 + 256)
	t.check(not r.cb.command_gate(a, cmd), "control: a goal far away keeps it shut")


# The firewarrior's auto attack, turn by turn (firewarrior.md 6.4a): the scan
# turn only queues the 0x15; the next turn picks, faces and fires; the shoot
# lasts L - 1 turns after the firing one (the fire call counts +0x70 down too).
func _fw_turns(t) -> void:
	var FW = load("res://sim/FireWarriors.gd")
	var r := Rig.new()
	var fw = FW.new(r.ppl, r.w, r.cb, null)
	var me: Dictionary = r.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, 30, 30)
	var _foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 33, 30)
	me["phase"] = 0
	fw.person_turn(me)
	t.check(me.has("fw_cmd") and int(me.get("fw_act", 0)) == 0 and fw.shots.is_empty(),
		"scan turn: the 0x15 is queued, nothing fired")
	me["phase"] = 1
	fw.person_turn(me)
	t.eq(fw.shots.size(), 2, "next turn: the pick and the volley in one call")
	fw._shoot_len = 5
	var p2: Dictionary = r.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, 60, 60)
	fw._volley(p2, _foe)
	t.eq(int(p2["fw_t"]), 4, "shoot animation 5 long: 4 more turns after the firing one")
	fw._shoot_len = 1
	var p3: Dictionary = r.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, 62, 60)
	fw._volley(p3, _foe)
	t.eq(int(p3["fw_act"]), FW.ACT_WAIT, "...an animation of 1: straight to the wait (0x28)")


class FakeVehicles extends RefCounted:
	var air := false

	func get_vehicle(id: int) -> Variant:
		return {"id": id, "sub": 2 if air else 1} if id == 5 else null

	func is_air(_v) -> bool:
		return air

	func rock(_id: int) -> void:
		pass

	func available(_v) -> bool:
		return true


# A firewarrior ABOARD (+0x9f) still scans (FUN_004d44e0 exempts subtype 6) and
# his auto attack picks with p4: angels, shamans and firewarriors only.
func _fw_aboard(t) -> void:
	var FW = load("res://sim/FireWarriors.gd")
	for with_fw in [false, true]:
		var r := Rig.new()
		var fw = FW.new(r.ppl, r.w, r.cb, null)
		var fv := FakeVehicles.new()
		fw.vehicles = fv
		r.cb.vehicles = fv
		var me: Dictionary = r.spawn(Person.M_PERSON_SUPER_WARRIOR, 0, 30, 30)
		me["held"] = 5
		var brave: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 33, 30)
		var foe_fw: Dictionary = r.spawn(Person.M_PERSON_SUPER_WARRIOR, 1, 33, 31) if with_fw else {}
		me["phase"] = 0
		fw.person_turn(me)
		me["phase"] = 1
		fw.person_turn(me)
		var tgt = me.get("fw_target")
		if with_fw:
			t.check(tgt != null and is_same(tgt, foe_fw),
				"aboard: an enemy firewarrior in reach is shot (class 3 survives p4)")
		else:
			t.check(tgt == null and fw.shots.is_empty(),
				"aboard: a brave 3 cells off is NOT shot (p4 empties class 6)")
	# The airship flag on the TARGET view (class 4).
	var r2 := Rig.new()
	var fv2 := FakeVehicles.new()
	fv2.air = true
	r2.cb.vehicles = fv2
	var rider: Dictionary = r2.spawn(Person.M_PERSON_BRAVE, 1, 10, 10)
	rider["held"] = 5
	t.check((int(r2.cb.view_person(rider)["f10"]) & TargetPick.F10_AIRSHIP) != 0,
		"an airship passenger's view carries +0x10 & 0x2000000")
	fv2.air = false
	t.check((int(r2.cb.view_person(rider)["f10"]) & TargetPick.F10_AIRSHIP) == 0,
		"...a boat passenger's does not")


# Sub-state 2's close-in FUN_00439850: a failed route plan (+0x10 & 0x10000000)
# answers 3 and is CLEARED there — the target is dropped at once.
func _close_in_failed(t) -> void:
	for failed in [false, true]:
		var r := Rig.new()
		var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 20, 20)
		var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 30, 20)
		a["attack"] = b
		a["flags2"] = AttackCommand.FLAG_PLAN_FAILED     # stale, from an older walk
		r.cb._approach_all()
		t.check(a.get("attack") != null, "a stale failed-plan bit is cleared when the close-in starts (%s)" % failed)
		if failed:
			a["flags2"] = int(a["flags2"]) | AttackCommand.FLAG_PLAN_FAILED
		r.cb._approach_all()
		if failed:
			t.check(a.get("attack") == null, "his route plan failed: the target is dropped at once")
			t.eq(int(a["flags2"]) & AttackCommand.FLAG_PLAN_FAILED, 0, "...and the bit is consumed")
		else:
			t.check(a.get("attack") != null, "control: walking a good route he keeps after him")


# A shaman walking to cast (state 0x26) who is drawn into a fight LOSES the cast
# (FUN_0051e150's leave / enter); a LOCKED one is not moved and keeps it.
func _cast_interrupted(t) -> void:
	for locked in [false, true]:
		var r := Rig.new()
		var sh: Dictionary = r.spawn(Person.M_PERSON_MEDICINE_MAN, 1, 40, 40)
		sh["walk_cast"] = {"spell": "blast", "gx": 44, "gy": 40, "cast": true}
		sh["locked"] = locked
		var foe: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 41, 40)
		r.cb.start_duel(foe, sh, 0)
		if locked:
			t.check(sh.has("walk_cast"), "control: a LOCKED shaman keeps her walk-to-cast")
		else:
			t.check(not sh.has("walk_cast"), "a shaman punched while walking to cast loses the cast")


# Duel sub-state 7: the knock is the thrown PHYSICS (EnginePhysics.thrown_turn),
# and the state waits past its two-turn timer until the thrown bit clears.
# Main's objective-grant loop built its caption with String(g["name"]); the
# header-word rewards of levels 8 and 12 have a null name, which is an invalid
# call (level 9 --wipe-tribe 2 hit it). Every real slot's grant must caption.
func _grant_message(t) -> void:
	const Camp = preload("res://sim/Campaign.gd")
	t.eq(Camp.grant_message({"kind": "building", "bit": 13, "name": "boat_hut"}),
		"New building: Boat Hut", "a named building grant captions")
	t.eq(Camp.grant_message({"kind": "header_word_0x34", "bit": 1, "name": null}),
		"", "a header-word grant (null name) captions nothing and does not error")
	var c := Camp.new()
	var seen := 0
	for n in range(1, 26):
		for s in c.slots_for(n):
			var g := {"kind": String(s.get("reward_kind", "")), "bit": int(s.get("reward_bit", 0)),
				"name": s.get("reward_name", null)}
			var m: String = Camp.grant_message(g)
			seen += 1
			t.check((m != "") == (g["kind"] == "spell" or g["kind"] == "building"),
				"level %d slot caption matches its kind (%s)" % [n, g["kind"]])
	t.check(seen > 20, "(slots were scanned: %d)" % seen)


# A fireball landing on a fighter already KNOCKED by the duel hands his flight to
# Tornado (`thrown`); when that flight settles Main erases `pz`. The duel's
# _knock_turn used to run thrown_turn on that pz-less dict (Invalid access).
func _duel_knock_then_fireball(t) -> void:
	var r := Rig.new()
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	t.check(r.cb.start_duel(a, b, 0) != null, "(a duel)")
	b["state_sub"] = 7
	b["fenter"] = true
	r.cb.turn()
	t.check(bool(b.get("fthrown", false)) and b.has("pz"), "knocked: fthrown and pz set")
	b["thrown"] = true                        # Tornado.launch took the flight
	r.cb.turn()
	t.check(bool(b.get("fthrown", false)), "while Tornado flies him the duel waits, no double step")
	b["thrown"] = false                       # Tornado settled him; Main erased pz
	b.erase("pz")
	r.cb.turn()
	r.cb.turn()
	t.check(not bool(b.get("fthrown", false)), "once the other flight is over fthrown clears")
	t.check(b.has("pz") == false, "...and no pz was invented")


func _duel_knock(t) -> void:
	var r := Rig.new()
	var a: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, 41, 40)
	var d = r.cb.start_duel(a, b, 0)
	t.check(d != null, "(a duel)")
	b["state_sub"] = 7
	b["fenter"] = true
	r.cb.turn()
	t.check(bool(b.get("fthrown", false)), "the knock hands him to the thrown physics")
	b["vx"] = 900                             # a long slide
	var x0 := int(b["px"])
	var in7 := 0
	for _i in range(40):
		r.cb.turn()
		if int(b.get("state_sub", -1)) != 7:
			break
		in7 += 1
	t.check(in7 > 2, "...he stays knocked past the two-turn timer while he slides (%d turns)" % in7)
	t.check(int(b.get("state_sub", -1)) == 4 or int(b.get("fight", 0)) == 0,
		"...then, on his feet, back to sub-state 4")
	t.check(absi(PopWorld.wrap_delta(x0 >> 9, int(b["px"]) >> 9)) >= 1,
		"...having slid off (%d -> %d units)" % [x0, int(b["px"])])
