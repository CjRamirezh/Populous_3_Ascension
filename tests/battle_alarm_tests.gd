extends RefCounted
#
# THE BATTLE ALARM (sim/BattleAlarm.gd, docs/engine/decodes/battle_alarm.md)
# against D3DPopTB.exe's own execution:
#   battle_alarm_spot  FUN_004da2a0, the think epilogue's sighting hook
#   battle_alarm_turn  FUN_004f0e00, turn step 16: the countdown and the drum
# Each with a perturbation that must fail, so the check is shown to bite; then
# the wiring: People.turn reaches the hook, and the drum's play decision.

const BattleAlarm = preload("res://sim/BattleAlarm.gd")
const Alliances = preload("res://sim/Alliances.gd")
const Person = preload("res://sim/Person.gd")
const Rig = preload("res://tests/guard_staged.gd").Rig
const TowerCoverage = preload("res://sim/TowerCoverage.gd")


# The cell bytes of one case as TowerCoverage answers them. `shift` moves the
# tribe bit (a perturbation: a wrong nibble).
class CellCover extends RefCounted:
	var b := 0          # cell +0xb (seen: bits 4..7)
	var f := 0          # cell +0xf (spy: bits 0..3)
	var c := 0          # cell +0xc (warrior: bits 4..7)
	var shift := 4

	func seen_by(t: int, _c: Vector2i) -> bool:
		return t >= 0 and t < 4 and (b >> (t + shift)) & 1 != 0

	func spy_cloaked(t: int, _c: Vector2i) -> bool:
		return t >= 0 and t < 4 and (f >> t) & 1 != 0

	func warrior_covered(t: int, _c: Vector2i) -> bool:
		return t >= 0 and t < 4 and (c >> (t + shift)) & 1 != 0


func run(t) -> void:
	print("\n[battle alarm: the tower sighting, its countdown and drum, held to the exe]")
	_spot(t)
	_turn(t)
	_wiring(t)
	Alliances.reset()


func _spot_bad(doc: Dictionary, perturb := "") -> Array:
	var bad: Array = []
	for k in doc["cases"]:
		# phase state owner subtype x y b2 invisible cell_b cell_f local players
		# ally[4] prior | ret spotter word countdown b2_after
		var p := {"phase": int(k[0]), "state": int(k[1]), "owner": int(k[2]),
			"subtype": int(k[3]), "px": int(k[4]), "py": int(k[5]),
			"gx": int(k[4]) >> 9, "gy": int(k[5]) >> 9, "spy_b2": int(k[6]),
			"flags2": Person.FLAG2_INVISIBLE if int(k[7]) != 0 else 0}
		if int(k[2]) == 255:
			p["owner"] = -1
		var cov := CellCover.new()
		cov.b = int(k[8])
		cov.f = int(k[9])
		if perturb == "nibble":
			cov.shift = 0
		var ally: Array = k[12]
		Alliances.set_masks([int(ally[0]), int(ally[1]), int(ally[2]), int(ally[3])])
		var a := BattleAlarm.new()
		a.coverage = cov
		a.local = int(k[10])
		a.players = int(k[11])
		var other := {"state": 10}
		a.spotter = p if int(k[13]) == 1 else (other if int(k[13]) == 2 else null)
		a.word = -1
		a.countdown = 7
		if perturb == "phase31" and (int(p["phase"]) & 0x1f) != 0:
			p["phase"] = 1                  # the gate read as `& 0x1f`
		var ret := 1 if a.spot(p) else 0
		var who := 1 if is_same(a.spotter, p) else (2 if is_same(a.spotter, other) else 0)
		var ours := [ret, who, a.word, a.countdown, int(p.get("spy_b2", 0)) & 0xff]
		var want := [int(k[14]), int(k[15]), int(k[16]), int(k[17]), int(k[18])]
		if str(ours) != str(want):
			bad.append([(k as Array).slice(0, 14), want, ours])
	return bad


func _spot(t) -> void:
	var doc: Dictionary = t._oracle("battle_alarm_spot")
	if doc.is_empty():
		return
	t._oracle_verdict("battle_alarm_spot", doc, _spot_bad(doc))
	# Perturbations: the tower bits read from the low nibble; the 1-in-16 clock
	# read as 1-in-32. Each must disagree somewhere.
	t.check(_spot_bad(doc, "nibble").size() > 50,
		"battle_alarm_spot perturbed (seen bit read from the low nibble) fails")
	t.check(_spot_bad(doc, "phase31").size() > 20,
		"battle_alarm_spot perturbed (phase & 0x1f) fails")


func _turn_bad(doc: Dictionary, perturb := "") -> Array:
	var bad: Array = []
	for k in doc["cases"]:
		# has dead state countdown word turn local cell_c live23 |
		# spotter_kept countdown_after word_after plays
		var sp := {"state": int(k[2]), "dead": int(k[1]) != 0}
		var cov := CellCover.new()
		cov.c = int(k[7])
		var a := BattleAlarm.new()
		a.coverage = cov
		a.local = int(k[6])
		a.spotter = sp if int(k[0]) != 0 else null
		a.countdown = int(k[3])
		a.word = int(k[4])
		var out := a.turn(int(k[5]))
		var live := int(k[8])
		if perturb == "no_idle":
			live = 0
		var plays: Array = []
		if BattleAlarm.drum_plays(out, live):
			plays.append([0, BattleAlarm.SOUND_EVENT, BattleAlarm.SOUND_FLAGS])
		var ours := [1 if is_same(a.spotter, sp) else 0, a.countdown, a.word, plays]
		var want := [int(k[9]), int(k[10]), int(k[11]), k[12]]
		if str(ours) != str(want).replace(".0", ""):
			bad.append([(k as Array).slice(0, 9), want, ours])
	return bad


func _turn(t) -> void:
	var doc: Dictionary = t._oracle("battle_alarm_turn")
	if doc.is_empty():
		return
	t._oracle_verdict("battle_alarm_turn", doc, _turn_bad(doc))
	t.check(_turn_bad(doc, "no_idle").size() > 0,
		"battle_alarm_turn perturbed (the live-count gate dropped) fails")


# People.turn reaches the hook: a red warrior on a cell blue's tower sees
# raises the alarm within 16 turns; without the cover, nothing.
func _wiring(t) -> void:
	for covered in [true, false]:
		var r = Rig.new()
		var a := BattleAlarm.new()
		var cov := TowerCoverage.new()
		if covered:
			cov.cover[0][0][40 * 128 + 41] = 1         # seen by tribe 0 at (41,40)
		a.coverage = cov
		a.local = 0
		r.ppl.battle_alarm = a
		var red: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 1, 41, 40)
		var turns := 0
		while turns < 16 and not a.active():
			r.ppl.turn(r.w)
			turns += 1
		if covered:
			t.check(a.active() and is_same(a.spotter, red) and a.cell() == Vector2i(41, 40),
				"People.turn: an enemy under the local tower raises the alarm (%d turns)" % turns)
			t.check(a.countdown == BattleAlarm.COUNTDOWN, "the countdown starts at 0x60")
			# SPACE's point is the cell CORNER (0x4abd16..), not its centre.
			t.check(BattleAlarm.space_point(a.word) == Vector2i(41 * 512, 40 * 512),
				"SPACE flies to the alert cell's corner")
		else:
			t.check(not a.active(), "People.turn: no tower cover, no alarm")
	# The drum: on the warrior cover four beats per 32 turns, else one, and the
	# uncovered beat waits for event 0x23's last instance to end.
	var a2 := BattleAlarm.new()
	var cov2 := CellCover.new()
	a2.coverage = cov2
	a2.word = BattleAlarm.word_of(10 * 512, 12 * 512)
	a2.countdown = 0x60
	var beats := 0
	for turn in range(64, 96):
		if BattleAlarm.drum_plays(a2.turn(turn), 0):
			beats += 1
	t.check(beats == 1, "drum: one beat per 32 turns off the warrior cover (got %d)" % beats)
	t.check(not BattleAlarm.drum_plays({"beat": true, "needs_idle": true}, 1),
		"drum: the uncovered beat waits while 0x23 is live")
	cov2.c = 1 << 4
	a2.countdown = 0x60
	beats = 0
	for turn in range(96, 128):
		if BattleAlarm.drum_plays(a2.turn(turn), 1):
			beats += 1
	t.check(beats == 4, "drum: four beats per 32 turns on the warrior cover (got %d)" % beats)
