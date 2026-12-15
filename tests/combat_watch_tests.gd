extends RefCounted
#
# THE COMBAT WATCH and the play-test reports behind it (level 2002,
# 2026-10-23): "a warrior fighting a ghost", warriors "standing next to enemy
# braves" without attacking, and an enemy shaman "not fighting back". Each
# block holds the engine's rule and has a control that shows the check CAN
# fail. Bodies here; run_tests.gd's test_combat_watch hands itself in as `t`.
#
#  1. A LODGER who scans comes OUT before he fights (FUN_0043d510 ->
#     FUN_00407490): a hut's occupant scans like anyone (the think epilogue
#     0x4d3b3f runs it for every owned person), and ours used to start the
#     duel from INSIDE — a fighter with no sprite. A trainee does not scan
#     (`+0x76 & 4`, set by FUN_00407150 at 0x4073d2, refused by the gate).
#  2. THE APPROACH CLOCK: sub-state 2 sets `+0x70 = 0x40` (0x51adaa) and the
#     close-in FUN_00439850 decrements it every turn (0x43996b); at zero the
#     target is dropped. Ours had none, so an attacker who could not reach his
#     man held the attack for ever and never scanned again.
#  3. THE SHAMAN runs no ordinary scan (FUN_004d4690 0x4d470f -> 0x4d479e:
#     FUN_0051e7b0 only under commands 0x1c / 0x13 / 4) but fights back when
#     attacked, as the melee's defender.
#  4. Main's default COMBAT_WATCH: one line per incident, rate-limited.
#  5. A STALE ENGINE POINT (play-test 2026-11-15, level 7, F10 recording 6):
#     a px/py whose cell is not the person's grid cell is left over from an
#     old fight or pose, and Combat must not read it as where he stands. Read,
#     it froze melee joiners at a hut's door: the arm's spot test measured from
#     the stale point and steered them every turn to their own cell (143
#     orders in 10 s). Combat.stale_pos / close_pos / _ensure_pos.
#  6. The battle soak's witnesses (Main --battle-log, docs/battle_soak.md):
#     a fight's end line, order spam to one's own cell (the 5. class seen
#     from the order side), a frozen attacker - each with a control.
#  7. Sub-state 6 (a target on a building footprint) with OUR building ids,
#     which are wider than the engine's 16-bit +0x72: both men on the target's
#     building start the mode-2 duel (battle soak, level 14 at (0,91)).
#  8. A POINT WALK INSIDE HIS OWN CELL (battle soak row 2): FUN_004e9d80 /
#     FUN_004e9dd0 write the point into +0x4f/+0x53/+0x57 with no cell test
#     (0x4e9dae, 0x4e9e23..0x4e9e44), so the mover steers at it and only the
#     arm's own box ends the walk. Ours ended a walk whose point lay in the
#     cell gx,gy named at once (ORDER_DONE) when it was an attack's walk
#     (`atk_goal`: the melee joiner's waiting spot, a8 0x26) or when his drawn
#     point overhung a building's marker cell (the preacher's 0x11 walk) -
#     and, once on the mover, a STALE loose bit (+0x10 & 0x4000000, read only
#     by command 3's arrival test 0x4337ab) gave the preacher's walk 0x238
#     instead of his own 0xc, so he "arrived" 440 units short every turn.
#  9. Duel mode 2's front walk keeps its pass-through bit (FUN_00439030 sets
#     `+0x10 |= 4` with +0x89 = the building) when the defender was mid-walk:
#     Main tears the stale walk down a turn later (EngineWalk.finish ->
#     WalkCast.release), and that used to erase the fight's context, so the
#     footprint became a wall and he circled the front point until the
#     101-turn limit (battle soak row 3: 109 of 879 duels). duel_stuck allows
#     mode 2 its 100 + 100 front turns.
# 10. THE ATTACK ARM'S ARRIVAL BOX survives its own walk: Combat.route_point
#     writes `atk_r` (0x70 for the door walk FUN_00438f20, the plan walk
#     FUN_00438db0, a melee waiting spot) and Main's _order_unit used to clear
#     it, so every such walk ended on the close-in's 0x118 while the arm
#     measured 0x70 and re-routed him every turn (battle soak 2026-11-16).
#  9. SUB-STATE 0's FIRST WALK is FUN_004e9d80 to FUN_0051c110's POINT
#     (0x51a3e0 / 0x51a419): a point walk on the command's queue-keeping walker
#     (`walk_pt`), not a cell walk - as a cell walk, a point in his own cell
#     ended at once and he never moved (battle soak row 5's `sub=0` class).

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Combat = preload("res://sim/Combat.gd")
const Buildings = preload("res://sim/Buildings.gd")
const GameConstants = preload("res://sim/GameConstants.gd")
const FightAudit = preload("res://render/FightAudit.gd")
const Rig = preload("res://tests/guard_staged.gd").Rig

const HUT := 1                     # the small hut (a dwelling)


func run(t) -> void:
	print("\n[combat watch: lodgers come out, the approach clock, the shaman, the watch]")
	_lodger_comes_out(t)
	_approach_clock(t)
	_shaman(t)
	_brave_box(t)
	_watch(t)
	_stale_point(t)
	_battle_log(t)
	_footprint_wide_id(t)
	_own_cell_point_walk(t)
	_point_walk_own_cell(t)
	_first_walk_point(t)
	_front_walk_keeps_pass(t)
	_attack_box_kept(t)
	_door_throw_stops_walk(t)


# A rig with real Buildings, one of `subtype` at (x, y) owned by `owner`.
func _rig_with(subtype: int, owner: int, x: int, y: int) -> Array:
	var r = Rig.new()
	var c := GameConstants.new()
	c.load_file()
	var bl = Buildings.new(c)
	bl.register(7, "obj118", x, y, 0, subtype, owner)
	bl.set_capacity(7, 5)
	r.cb.buildings = bl
	return [r, bl]


func _lodge(r, bl, p: Dictionary) -> bool:
	return bl.enter(7, int(p["owner"]), p)


func _indoor_fighters(cb) -> int:
	var n := 0
	for f in cb.duels:
		for p in [f["a"], f["b"]]:
			if (int(p.get("flags", 0)) & Buildings.FLAG_IN_BUILDING) != 0:
				n += 1
	for f in cb.melees:
		for p in f["slots"]:
			if p != null and (int(p.get("flags", 0)) & Buildings.FLAG_IN_BUILDING) != 0:
				n += 1
	return n


func _lodger_comes_out(t) -> void:
	var rb: Array = _rig_with(HUT, 3, 40, 40)
	var r = rb[0]
	var bl = rb[1]
	if bl.types == null or not bl.types.is_dwelling(HUT):
		t.skip("lodger: no building types (gamedata absent)")
		return
	var lodger: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 3, 40, 40)
	lodger.erase("stand")
	t.check(_lodge(r, bl, lodger), "lodger: a red brave goes into his hut")
	t.check((int(lodger["flags"]) & Buildings.FLAG_IN_BUILDING) != 0,
		"...and carries the inside bit +0x0c & 0x800000")
	var w: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, 41, 41)
	t.check(not r.cb.is_target(w, lodger), "control: nobody can pick a man indoors (0x51eb9b)")
	var bad := 0
	var left := false
	var fought := false
	for _i in range(200):
		var was_in := (int(lodger["flags"]) & Buildings.FLAG_IN_BUILDING) != 0
		r.step()
		if was_in and (int(lodger["flags"]) & Buildings.FLAG_IN_BUILDING) == 0:
			left = true
		bad += _indoor_fighters(r.cb)
		if int(lodger.get("fight", 0)) != 0:
			fought = true
	t.eq(bad, 0, "lodger: no fight ever holds a man who is still inside (the ghost)")
	t.check(left, "...his scan's hit takes him OUT first (FUN_0043d510 -> FUN_00407490)")
	t.eq(r.cb.lodged_in(lodger), -1, "...off the hut's lodger list")
	t.check(fought, "...and he fights once he is out")
	t.check((int(lodger["flags"]) & Buildings.FLAG_IN_BUILDING) == 0
		and int(bl.items[7]["occupants"]) == 0, "...out of the lodger list and the inside bit")
	# The control, and the ghost itself: a fight forced on a man who is inside
	# is what the audit flags.
	var rb2: Array = _rig_with(HUT, 3, 60, 60)
	var r2 = rb2[0]
	var in2: Dictionary = r2.spawn(Person.M_PERSON_BRAVE, 3, 60, 60)
	_lodge(r2, rb2[1], in2)
	var w2: Dictionary = r2.spawn(Person.M_PERSON_WARRIOR, 0, 61, 60)
	in2["node"] = null              # Main retired his sprite when he went in
	r2.cb.start_duel(in2, w2)
	var kinds := []
	for i in FightAudit.unseen_partners(r2.cb):
		kinds.append(String(i["kind"]))
	t.eq(kinds, ["unseen"], "control: the watch flags a fighter who is indoors with no sprite")
	# A TRAINEE does not scan: the trainer's `+0x76 & 4`.
	var trainer := -1
	for s in range(1, 20):
		if bl.types.trains_units(s):
			trainer = s
			break
	if trainer < 0:
		t.skip("lodger: no training building in the types table")
		return
	var rb3: Array = _rig_with(trainer, 3, 80, 80)
	var r3 = rb3[0]
	var tr: Dictionary = r3.spawn(Person.M_PERSON_BRAVE, 3, 80, 80)
	tr.erase("stand")
	_lodge(r3, rb3[1], tr)
	r3.spawn(Person.M_PERSON_WARRIOR, 0, 81, 81)
	var out3 := false
	for _i in range(80):
		r3.ppl.turn(r3.w)
		for e in r3.cb.turn():
			if String(e["kind"]) == "left_building":
				out3 = true
	t.check(not out3 and int(tr.get("fight", 0)) == 0,
		"a TRAINEE (trainer subtype %d) stays in: the gate refuses +0x76 & 4" % trainer)


func _approach_clock(t) -> void:
	var ppl = People.new()
	var w = PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 100
	var cb = Combat.new(ppl, w, null)
	var a: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, 40, 40)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 3, 44, 40)
	a["attack"] = b                 # an auto attack (0x15) already picked
	a["acmd"] = {"type": 0x15, "auto": true, "first": false}
	# A host whose walks go nowhere: he can never reach.
	var walks := [0]
	cb.walk_pt = func(q: Dictionary, _pt: Vector2i, _straight: bool) -> bool:
		if is_same(q, a):
			walks[0] += 1
		return false
	var dropped_at := -1
	for k in range(1, 100):
		for e in cb.turn():
			if String(e["kind"]) == "attack_done" and is_same(e["person"], a):
				dropped_at = k
		if dropped_at > 0:
			break
	t.eq(dropped_at, Combat.APPROACH_TURNS,
		"approach: an attacker who cannot close drops his man on the 64th turn (+0x70 = 0x40)")
	# FUN_00439850 routes once at its entry and again only when the target
	# drifts 0xa8 from the walk goal (combat.md §26): a man who stands still is
	# routed to ONCE, not walked at every turn.
	t.eq(walks[0], 1, "...routed to him once, at the close-in's entry")
	t.check(a.get("attack") == null and not a.has("atk_cl"), "...and the attack and its clock are gone")
	# With it gone his scan runs again: an enemy beside him is now picked.
	var c2: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 3, 41, 40)
	var picked := false
	for _k in range(8):
		for e in cb.turn():
			if String(e["kind"]) == "attack" and is_same(e["person"], a) and is_same(e["target"], c2):
				picked = true
	t.check(picked, "...so his next scan picks the brave standing beside him")
	# A new target restarts the clock (a fresh sub-state 2).
	var ppl2 = People.new()
	var cb2 = Combat.new(ppl2, w, null)
	cb2.walk_pt = func(_q: Dictionary, _pt: Vector2i, _s: bool) -> bool: return false
	var a2: Dictionary = ppl2.spawn(Person.M_PERSON_WARRIOR, 0, 40, 40)
	var x1: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 3, 44, 40)
	var x2: Dictionary = ppl2.spawn(Person.M_PERSON_BRAVE, 3, 44, 44)
	a2["attack"] = x1
	for _k in range(40):
		cb2.turn()
	a2["attack"] = x2
	var at := -1
	for k in range(1, 100):
		for e in cb2.turn():
			if String(e["kind"]) == "attack_done" and is_same(e["person"], a2):
				at = k
		if at > 0:
			break
	t.eq(at, Combat.APPROACH_TURNS, "...and a NEW target starts it again from 0x40")
	# Control: within reach he engages long before the clock matters.
	var ppl3 = People.new()
	var cb3 = Combat.new(ppl3, w, null)
	var a3: Dictionary = ppl3.spawn(Person.M_PERSON_WARRIOR, 0, 40, 40)
	var b3: Dictionary = ppl3.spawn(Person.M_PERSON_BRAVE, 3, 40, 40)
	a3["attack"] = b3
	cb3.turn()
	t.check(int(a3.get("fight", 0)) != 0, "control: an attacker on his man's cell starts the duel at once")
	_close_in_points(t, w)


# 2b. THE CLOSE-IN MEASURES POINTS, NOT CELLS (FUN_00439850, combat.md §26,
# oracle `c1_close_in`): the entry routes him to the target's POINT, and he has
# arrived when he is within 0x118 of that goal on both axes. Ours used to start
# the duel when the two shared a cell (or were adjacent and attacking each
# other) and to walk him at the target's cell every turn. Each case below
# gives the old rule the opposite answer.
func _close_in_points(t, w) -> void:
	var stage := func(ax: int, ay: int, bx: int, by: int, mutual := false) -> Array:
		var ppl = People.new()
		var cb = Combat.new(ppl, w, null)
		var a: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, ax >> 9, ay >> 9)
		var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 3, bx >> 9, by >> 9)
		a["px"] = ax
		a["py"] = ay
		b["px"] = bx
		b["py"] = by
		a["attack"] = b
		a["acmd"] = {"type": 0x15, "auto": true, "first": false}
		if mutual:
			b["attack"] = a
			b["acmd"] = {"type": 0x15, "auto": true, "first": false}
		var evs: Array = cb.turn()
		return [a, b, evs]
	# Across a cell line, 0x100 apart: arrived (old rule: next cell, walk on).
	var r1: Array = stage.call(40 * 512 + 400, 40 * 512 + 256, 41 * 512 + 144, 40 * 512 + 256)
	t.check(int(r1[0].get("fight", 0)) != 0,
		"close-in: 0x100 apart across a cell line, the duel starts (within 0x118 of the goal)")
	# The same cell, 0x150 apart: not yet (old rule: same cell, duel at once).
	var r2: Array = stage.call(40 * 512 + 20, 40 * 512 + 256, 40 * 512 + 20 + 0x150, 40 * 512 + 256)
	t.check(int(r2[0].get("fight", 0)) == 0,
		"close-in: in ONE cell but 0x150 apart, he walks on (0x118 is the box)")
	var routed := Vector2i(-1, -1)
	for e in r2[2]:
		if String(e["kind"]) == "walk" and is_same(e["person"], r2[0]):
			routed = Vector2i(int(e["x"]), int(e["y"]))
	t.eq(routed, Vector2i(40 * 512 + 20 + 0x150, 40 * 512 + 256),
		"...routed to the target's POINT (FUN_004e9d80), not his cell's centre")
	t.eq(int(r2[0]["facing"]), Combat.bearing(0x150, 0),
		"...and faced at him on the entry turn (0x4398ec)")
	# Two attacking each other from adjacent cells, 0x300 apart: neither has
	# arrived (old rule: mutual and adjacent, the duel at once).
	var r3: Array = stage.call(40 * 512 + 256, 40 * 512 + 256, 41 * 512 + 256 + 0x100,
		40 * 512 + 256, true)
	t.check(int(r3[0].get("fight", 0)) == 0 and int(r3[1].get("fight", 0)) == 0,
		"close-in: two men attacking each other 0x300 apart both walk on (no 'mutual' rule)")
	# The re-route: a target who moves 0xa8 off the goal is routed to afresh;
	# 0xa7 is not enough.
	var ppl4 = People.new()
	var cb4 = Combat.new(ppl4, w, null)
	var a4: Dictionary = ppl4.spawn(Person.M_PERSON_WARRIOR, 0, 40, 40)
	var b4: Dictionary = ppl4.spawn(Person.M_PERSON_BRAVE, 3, 46, 40)
	a4["px"] = 40 * 512 + 256
	a4["py"] = 40 * 512 + 256
	b4["px"] = 46 * 512 + 256
	b4["py"] = 40 * 512 + 256
	a4["attack"] = b4
	a4["acmd"] = {"type": 0x15, "auto": true, "first": false}
	var count_walks := func(evs: Array) -> int:
		var n := 0
		for e in evs:
			if String(e["kind"]) == "walk" and is_same(e["person"], a4):
				n += 1
		return n
	t.eq(count_walks.call(cb4.turn()), 1, "re-route: the entry routes once")
	b4["py"] = int(b4["py"]) + 0xa7
	t.eq(count_walks.call(cb4.turn()), 0, "...0xa7 off the goal: no new route")
	b4["py"] = int(b4["py"]) + 1
	t.eq(count_walks.call(cb4.turn()), 1, "...0xa8 off it: routed to afresh (r/2 + 0x38)")


# 5. "My shaman stood next to enemy braves for ages" (level 2002, 2026-10-25):
# the braves were 3 and 6 cells from her. An idle brave's scan is the 5x5-cell
# square round himself - FUN_0051e5e0 rounds person_type[+0x14] = 5 down to 4
# half-cells (0x51e60a..0x51e610) and FUN_0051eab0 visits r+1 = 5 columns and
# rows two half-cells apart from centre - r (0x51eace, 0x51eae1, 0x51edcd) -
# and the shaman runs no scan of her own (block 3). So 3 cells off nobody
# fights, in the original as here; 2 cells off the brave goes at once.
# docs/engine/decodes/idle_enemy_engagement.md.
func _brave_box(t) -> void:
	for d in [3, 2]:
		var r = Rig.new()
		var sh: Dictionary = r.spawn(Person.M_PERSON_MEDICINE_MAN, 0, 40, 40)
		var br: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 3, 40 + d, 40 - d)
		var why: String = r.cb.scan_blocker(br)
		var engaged := 0
		for _i in range(40):
			r.step()
			if br.get("attack") != null or int(br.get("fight", 0)) != 0:
				engaged += 1
		if d == 3:
			t.eq(why, "no_hit(r=5 mode=1)",
				"brave box: an idle brave 3 cells (diagonally) from the enemy shaman finds nobody")
			t.eq(engaged, 0, "...and in 40 turns he never goes for her")
			t.eq(r.cb.scan_blocker(sh), "shaman_no_scan", "...nor she for him")
		else:
			t.eq(why, "", "brave box: control - 2 cells off, his scan hits her")
			t.check(engaged > 0, "...and he goes for her")


func _shaman(t) -> void:
	var r = Rig.new()
	var sh: Dictionary = r.spawn(Person.M_PERSON_MEDICINE_MAN, 3, 40, 40)
	var br: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 41, 40)
	br["stand"] = {"sub": 0}
	# Our brave is put out of the scan's reach so only she could start it.
	br["state"] = 0x16
	t.check(not r.cb.can_scan(sh), "shaman: an idle shaman runs no ordinary scan (0x4d479e)")
	t.eq(r.cb.scan_blocker(sh), "shaman_no_scan", "...and the watch says so")
	var attacks := 0
	for _i in range(40):
		for e in r.cb.turn():
			if String(e["kind"]) == "attack" and is_same(e["person"], sh):
				attacks += 1
	t.eq(attacks, 0, "...so she never walks off to a fight by herself")
	# Control: a brave in her place does.
	var br2: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 3, 40, 41)
	t.check(r.cb.can_scan(br2), "control: a brave in her place scans")
	# Attacked, she fights back from the melee.
	var r2 = Rig.new()
	var sh2: Dictionary = r2.spawn(Person.M_PERSON_MEDICINE_MAN, 3, 40, 40)
	var wr: Dictionary = r2.spawn(Person.M_PERSON_WARRIOR, 0, 41, 40)
	var her_blows := 0
	var in_fight := 0
	for _i in range(300):
		r2.step()
		if int(sh2.get("fight", 0)) != 0:
			in_fight += 1
		if bool(sh2.get("dead", false)) or bool(wr.get("dead", false)):
			break
	for f in r2.cb.melees:
		pass
	her_blows = int(sh2.get("_blows", 0))
	t.check(in_fight > 0, "shaman: attacked, she is in the fight (%d turns)" % in_fight)
	t.check(int(wr["health"]) < int(wr["max_health"]),
		"...and fights back: the warrior is hurt (%d/%d)" % [int(wr["health"]), int(wr["max_health"])])


func _watch(t) -> void:
	var m = load("res://Main.gd").new()
	var ppl = People.new()
	var w = PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 100
	var cb = Combat.new(ppl, w, null)
	m.people = ppl
	m.combat = cb
	m.sim_ticks = 1000
	# A stuck attacker beside an enemy: reported after the streak, once.
	var a: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, 40, 40)
	var far: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 3, 50, 50)
	ppl.spawn(Person.M_PERSON_BRAVE, 3, 41, 40)
	a["attack"] = far
	for k in range(m.COMBAT_WATCH_STREAK + 3):
		m.sim_ticks += m.COMBAT_WATCH_EVERY
		m._combat_watch()
	var idle := 0
	for l in m.combat_watch_lines:
		if String(l).contains("idle_near_enemy why=attacking"):
			idle += 1
	t.eq(idle, 1, "watch: a man holding an attack beside an enemy is reported once (rate-limited)")
	# An unseen fighter.
	var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 3, 70, 70)
	var q: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, 71, 70)
	cb.start_duel(q, p)
	p["node"] = null
	m.sim_ticks += m.COMBAT_WATCH_EVERY
	m._combat_watch()
	m.sim_ticks += m.COMBAT_WATCH_EVERY
	m._combat_watch()
	var unseen := 0
	for l in m.combat_watch_lines:
		if String(l).begins_with("COMBAT_WATCH unseen"):
			unseen += 1
	t.eq(unseen, 1, "watch: a fighter with no sprite is reported, once per quiet window")
	# Between checks it costs nothing: no work until COMBAT_WATCH_EVERY ticks pass.
	var before: int = m._cw_tick
	m.sim_ticks += 1
	m._combat_watch()
	t.eq(m._cw_tick, before, "watch: throttled to one pass per %d sim ticks" % m.COMBAT_WATCH_EVERY)
	# Faithful reasons are not incidents: a walking man, the shaman.
	t.check(not FightAudit.watch_reason_suspect("no_hit(r=1 mode=2)")
		and not FightAudit.watch_reason_suspect("shaman_no_scan")
		and FightAudit.watch_reason_suspect("no_hit(r=5 mode=1)")
		and FightAudit.watch_reason_suspect("attacking"),
		"watch: faithful non-scans are not reported, a missed or stuck one is")
	m.free()


func _stale_point(t) -> void:
	var r = Rig.new()
	var p: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 81, 95)
	# A point inside his own cell is his: kept, read back exactly.
	p["px"] = 81 * 512 + 100
	p["py"] = 95 * 512 + 400
	t.check(not Combat.stale_pos(p), "stale point: a point inside his own cell is not stale")
	t.eq(r.cb.close_pos(p), Vector2i(81 * 512 + 100, 95 * 512 + 400),
		"...and close_pos reads it as his position")
	# The recording's case: px in cell 82 (41989 >> 9), gx 81.
	p["px"] = 41989
	t.check(Combat.stale_pos(p), "stale point: px in cell 82 while he stands in 81 is stale")
	var c: Vector2i = r.cb.close_pos(p)
	t.eq([(c.x >> 9) & 127, (c.y >> 9) & 127], [81, 95],
		"...close_pos answers his own cell, not the stale one")
	r.cb._ensure_pos(p)
	t.eq([(int(p["px"]) >> 9) & 127, (int(p["py"]) >> 9) & 127], [81, 95],
		"...and a fight starting from it re-derives the point in his cell")
	t.eq([int(p["gx"]), int(p["gy"])], [81, 95], "...without moving him to the stale cell")
	# Control: an engine walker owns his point and moves the cell after it.
	p["px"] = 41989
	p["ew"] = true
	t.check(not Combat.stale_pos(p), "control: an engine walker's point is never called stale")
	p.erase("ew")
	# Control: the torus wrap - cell 127's point against gx 127 is not stale.
	var q: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 127, 0)
	q["px"] = 127 * 512 + 500
	q["py"] = 10
	t.check(not Combat.stale_pos(q), "control: a point in cell (127, 0) matches gx 127, gy 0")


func _battle_log(t) -> void:
	var m = load("res://Main.gd").new()
	var ppl = People.new()
	var w = PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 100
	var cb = Combat.new(ppl, w, null)
	m.people = ppl
	m.combat = cb
	m._battle_log = true
	m.sim_ticks = 1000
	var lines := func(prefix: String) -> int:
		var n := 0
		for l in m.combat_watch_lines:
			if String(l).begins_with(prefix):
				n += 1
		return n
	# A fight's lifetime: seen at its start, one end line when it is gone.
	var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 3, 70, 70)
	var q: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, 71, 70)
	cb.start_duel(q, p)
	m.sim_ticks += m.COMBAT_WATCH_EVERY
	m._combat_watch()
	t.eq(lines.call("BATTLE_FIGHT_END"), 0, "battle log: no end line while the duel lives")
	cb.duels.clear()
	m.sim_ticks += 3 * m.COMBAT_WATCH_EVERY
	m._combat_watch()
	t.eq(lines.call("BATTLE_FIGHT_END kind=duel"), 1, "battle log: one end line when the duel is gone")
	t.check(String(m.combat_watch_lines.back()).contains("dur=30"),
		"...carrying its duration in ticks")
	# Orders to the cell he stands on, every turn: reported once.
	var s: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 20, 20)
	for k in range(m.BL_SELF_ORDERS):
		m.sim_ticks += 1
		m._bl_order(s, 20, 20)
	t.eq(lines.call("COMBAT_WATCH order_spam"), 1, "battle log: repeat orders to his own cell are reported")
	# Control: the same number of orders to other cells is not spam.
	var c: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 30, 30)
	for k in range(m.BL_SELF_ORDERS):
		m.sim_ticks += 1
		m._bl_order(c, 31 + k, 30)
	t.eq(lines.call("COMBAT_WATCH order_spam"), 1, "...and as many orders to other cells are not")
	# A frozen attacker (target far away, never moves) vs one who walks.
	var a: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, 90, 90)
	var mover: Dictionary = ppl.spawn(Person.M_PERSON_WARRIOR, 0, 100, 100)
	var far: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 3, 120, 120)
	a["attack"] = far
	mover["attack"] = far
	for k in range(m.BL_FROZEN_CHECKS + 2):
		mover["gx"] = 100 + (k % 2)
		m.sim_ticks += m.COMBAT_WATCH_EVERY
		m._combat_watch()
	var frozen := 0
	for l in m.combat_watch_lines:
		if String(l).begins_with("COMBAT_WATCH attack_frozen"):
			frozen += 1
	t.eq(frozen, 1, "battle log: an attacker standing on one cell for the whole window is reported once")
	t.check(int(m._bl_frozen[int(mover["thing"])][1]) < 3,
		"...and one who keeps moving restarts his count every cell")
	m.free()


func _footprint_wide_id(t) -> void:
	const AttackStates = preload("res://sim/AttackStates.gd")
	const BID := 1220475357907           # a live id from the soak's level 14
	var v := {"sub": 6, "fresh": true, "phase": 0, "t70": 0x40, "f76": 0, "a8": 0,
		"owner": 1, "t_owner": 0, "t_hp": 500, "t_fight": AttackStates.D_NONE,
		"f72": BID, "x": 256, "y": 46848, "gx": 256, "gy": 46784, "t_fp": true,
		"my_bid": BID, "t_bid": BID}
	var walked := []
	var o := AttackStates.person_arm(v, func(_o) -> int: return 0,
		func(_o) -> bool:
			walked.append(true)
			return true,
		func(_o) -> void: pass, func(_o) -> bool: return false)
	t.check(bool(o["duel"]) and bool(o["mode2"]) and int(o["sub"]) == 6,
		"footprint: both on the target's building (a wide id) -> the mode-2 duel")
	t.eq(walked.size(), 0, "...with no walk to the door")
	# Control: a different building is still a walk to the door, not a duel.
	v["my_bid"] = BID + 1
	var o2 := AttackStates.person_arm(v, func(_o) -> int: return 0,
		func(_o) -> bool: return false, func(_o) -> void: pass,
		func(_o) -> bool: return false)
	t.check(not bool(o2["duel"]) and int(o2["a8"]) == AttackStates.A_DOOR,
		"...and standing off the building he walks to its door instead")


# A Main with a flat world, real People and (optionally) Buildings, and one
# brave standing at gx,gy with his drawn point `off` engine units off the
# cell's centre, ordered to his own cell. Returns [m, u].
func _own_cell_rig(bl, gx: int, gy: int, off: Vector2i) -> Array:
	var m = load("res://Main.gd").new()
	m.world = PopWorld.new()
	for i in range(PopWorld.CELLS):
		m.world.alt[i] = 200
	m.people = People.new()
	m.people._world = m.world
	m.buildings = bl
	var u: Dictionary = m.people.spawn(Person.M_PERSON_BRAVE, 0, gx, gy)
	u["node"] = Node3D.new()
	u["kind"] = "brave"
	u["fx"] = float(gx) + off.x / 512.0
	u["fy"] = float(gy) + off.y / 512.0
	u["t"] = 1.0
	u["ordered"] = true
	u["ox"] = gx
	u["oy"] = gy
	u["hx"] = gx
	u["hy"] = gy
	u["path"] = []
	u["path_i"] = 0
	m.units = [u]
	return [m, u]


func _own_cell_free(m, u: Dictionary) -> void:
	(u["node"] as Node3D).free()
	m.free()


func _own_cell_point_walk(t) -> void:
	const AttackStates = preload("res://sim/AttackStates.gd")
	# The soak's level-12 joiner: spot (34296, 57739) in cell (66, 112), he
	# stands 0.8 of a cell south of it in the same cell.
	var spot := Vector2i(34296, 57739)
	var r := _own_cell_rig(null, 66, 112, Vector2i(-130, 200))
	var m = r[0]
	var u: Dictionary = r[1]
	u["atk_goal"] = spot
	u["atk_r"] = AttackStates.SPOT_NEAR
	m._step_order(u)
	t.check(bool(u.get("ew", false)) and bool(u.get("ordered", false)),
		"own-cell walk: an attack's point in his own cell goes on the mover, not ORDER_DONE")
	t.eq(u.get("ew_goal", Vector2i(-1, -1)), spot, "...aimed at the point itself (+0x4f)")
	t.eq(int(u.get("ew_r", -1)), AttackStates.SPOT_NEAR, "...ended by the arm's 0x70 box")
	var n := 0
	while n < 60 and bool(u.get("ew", false)):
		m._ew_turn_one(u)
		m.people.turn_count += 1
		n += 1
	var at := Vector2i(int(u.get("px", 0)), int(u.get("py", 0)))
	t.check(absi(at.x - spot.x) < AttackStates.SPOT_NEAR and absi(at.y - spot.y) < AttackStates.SPOT_NEAR,
		"...and walks into the box round the spot (%s after %d turns)" % [str(at), n])
	_own_cell_free(m, u)
	# Control: a plain cell order to his own cell is done where he stands.
	r = _own_cell_rig(null, 66, 112, Vector2i(-130, 200))
	m = r[0]
	u = r[1]
	m._step_order(u)
	t.check(not bool(u.get("ordered", true)) and not u.has("ew"),
		"control: an order to his own cell with no point is done at once")
	_own_cell_free(m, u)
	# The level-6 preacher: drawn 0.86 of a cell east, over a hut's marker
	# cell, walking to his own cell's centre (command 0x11's point).
	var c := GameConstants.new()
	if not c.load_file():
		t.skipped += 1
		print("  SKIP: no gamedata/constants.json")
		return
	var bl = Buildings.new(c)
	if not bl.has_data():
		t.skipped += 1
		print("  SKIP: no footprints.json")
		return
	bl.register(7, "obj145", 50, 40, 0, HUT, 0)
	var mc := Vector2i(-1, -1)
	for y in range(36, 45):
		for x in range(46, 55):
			if mc.x < 0 and bl.blocks_cell(x, y) and not bl.blocks_cell(x - 1, y):
				mc = Vector2i(x, y)
	if mc.x < 0:
		t.check(false, "own-cell walk: the hut has a marker cell with a free cell west of it")
		return
	var pt := Vector2i((mc.x - 1) * 512 + 256, mc.y * 512 + 256)
	r = _own_cell_rig(bl, mc.x - 1, mc.y, Vector2i(440, 0))
	m = r[0]
	u = r[1]
	t.check(m._ew_on_foreign_footprint(u), "own-cell walk: his drawn point is on the hut's marker cell")
	u["pt_goal"] = pt
	u["pt_r"] = 0xc
	m._step_order(u)
	t.check(bool(u.get("ew", false)) and bool(u.get("ordered", false)),
		"...and his point walk to his own cell still goes on the mover (no glide step to take)")
	t.eq(u.get("ew_goal", Vector2i(-1, -1)), pt, "...aimed at the command's point")
	_own_cell_free(m, u)
	# The loose bit is command 3's (0x4337ab, its only reader): a stale one on
	# the preacher's 0x11 walk must not widen his 0xc window to 0x238.
	const PC = preload("res://sim/PersonCommands.gd")
	r = _own_cell_rig(null, 44, 39, Vector2i(0, -440))
	m = r[0]
	u = r[1]
	PC.new().push(u, PC.new_command(PC.CMD_PREACH, {"x": 22784, "y": 20224}))
	u["loose"] = true
	u["pt_goal"] = Vector2i(22784, 20224)
	u["pt_r"] = 0xc
	m._step_order(u)
	t.eq(int(u.get("ew_r", -1)), 0xc, "own-cell walk: a stale loose bit leaves the preacher his own 0xc window")
	m._ew_turn_one(u)
	t.check(bool(u.get("ew", false)), "...so 440 units short he is still walking after a turn")
	_own_cell_free(m, u)
	# Control: a MOVE with the loose bit still arrives within 0x238.
	r = _own_cell_rig(null, 44, 39, Vector2i(0, -440))
	m = r[0]
	u = r[1]
	PC.new().push(u, PC.new_command(PC.CMD_MOVE, {"x": 22784, "y": 20224}))
	u["loose"] = true
	u["pt_goal"] = Vector2i(22784, 20224)
	u["pt_r"] = 0xc
	m._step_order(u)
	t.eq(int(u.get("ew_r", -1)), 0x238, "control: command 3's walk keeps the loose 0x238 box")
	_own_cell_free(m, u)
	# Control: the same start walking to ANOTHER cell keeps the departure: its
	# first steps are on the glide.
	r = _own_cell_rig(bl, mc.x - 1, mc.y, Vector2i(440, 0))
	m = r[0]
	u = r[1]
	u["ox"] = mc.x - 3
	u["pt_goal"] = Vector2i((mc.x - 3) * 512 + 256, mc.y * 512 + 256)
	u["pt_r"] = 0xc
	m._step_order(u)
	t.check(not u.has("ew"), "control: off the footprint to another cell, the first step is on the glide")
	_own_cell_free(m, u)


# 9. The mode-2 front walk with a real mover and a real footprint. The defender
# was walking an order when the duel took him (an engine walker), standing on
# the building's footprint away from its front point, so he has to cross the
# footprint to reach it; each turn Main's teardown of the stale walk runs, as
# Main._ew_turn_one does for a fighter (`fight != 0` -> EngineWalk.finish).
# `strip` is the control: the old release, which erased the fight's pass
# context, must leave him circling until the 101-turn limit ends the duel.
func _front_case(strip: bool, model := "obj118", subtype := 4, angle := 0) -> Dictionary:
	const EngineWalk = preload("res://sim/EngineWalk.gd")
	var r = Rig.new()
	var bl = Buildings.new()
	bl.register(7, model, 60, 60, angle, subtype, 1)
	r.cb.buildings = bl
	r.ppl.turn(r.w)                          # binds the mover to the world
	r.ppl.mover.buildings = bl
	var bd: Dictionary = bl.items[7]
	var front: Vector2i = r.cb._front_units(bd)
	# The footprint cell farthest from the front point: the walk must cross it.
	var start := Vector2i(-1, -1)
	var best := -1
	for cy in range(52, 69):
		for cx in range(52, 69):
			if bl.building_on_cell(cx, cy) != 7:
				continue
			var d := absi(PopWorld.wrap_delta(cx, front.x >> 9)) + absi(PopWorld.wrap_delta(cy, front.y >> 9))
			if d > best:
				best = d
				start = Vector2i(cx, cy)
	var b: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 1, start.x, start.y)
	b["px"] = start.x * 512 + 256
	b["py"] = start.y * 512 + 256
	b["wc_free"] = true                      # mid-way through an ordered engine walk
	b["ew"] = true
	b["ordered"] = true
	var door: Vector2i = bl.door_cell(bd)
	var a: Dictionary = r.spawn(Person.M_PERSON_WARRIOR, 0, door.x, PopWorld.wrapc(door.y + 1))
	var f = r.cb.start_duel(a, b, 2, 7)
	var out := {"start_d": best, "reached": -1, "ended": -1, "ctx_kept": true, "subs": []}
	if f == null:
		return out
	out["ctx_entry"] = PassThrough_is_fight(b)
	for turn in range(130):
		if bool(b.get("ew", false)) or bool(b.get("wc_free", false)):
			EngineWalk.finish(r.ppl, b, Vector2i(-1, -1))
		if strip:
			b.erase("pass_ctx")
		if int(b.get("fight", 0)) != 0 and int(b.get("state_sub", 0)) == 1 \
				and not PassThrough_is_fight(b):
			out["ctx_kept"] = false
		b["phase"] = (int(b.get("phase", 0)) + 1) & 0xff
		a["phase"] = (int(a.get("phase", 0)) + 1) & 0xff
		r.cb.turn()
		if out["reached"] < 0 and int(b.get("state_sub", 0)) >= 2 and int(b.get("fight", 0)) != 0:
			out["reached"] = turn
		for e in r.cb.events:
			if String(e.get("kind", "")) == "door_push" and e.get("person") == b:
				out["pushes"] = int(out.get("pushes", 0)) + 1
				# The push happens only on an OBSTRUCTION cell (0x518e52), and
				# each one leaves him thrown (0x80000) with a velocity.
				if not bl.blocks_cell(int(b["gx"]), int(b["gy"])):
					out["push_off_marker"] = int(out.get("push_off_marker", 0)) + 1
				if not bool(b.get("fthrown", false)) or (int(b.get("vx", 0)) == 0 and int(b.get("vy", 0)) == 0):
					out["push_unthrown"] = int(out.get("push_unthrown", 0)) + 1
		if out.get("landed", -1) < 0 and int(out.get("pushes", 0)) > 0 \
				and int(b.get("state_sub", 0)) == 4 and int(b.get("fight", 0)) != 0:
			out["landed"] = turn
			out["off_footprint"] = bl.building_on_cell(int(b["gx"]), int(b["gy"])) < 0
			out["off_marker"] = not bl.blocks_cell(int(b["gx"]), int(b["gy"]))
			out["landed_thrown"] = bool(b.get("fthrown", false))
			out["ctx_after_land"] = b.has("pass_ctx")
			break
		if out["ended"] < 0 and not r.cb.duels.has(f):
			out["ended"] = turn
			out["why"] = String(f.get("why", "-"))
			break
	return out


static func PassThrough_is_fight(p: Dictionary) -> bool:
	return preload("res://sim/PassThrough.gd").is_fight_ctx(p.get("pass_ctx"))


func _front_walk_keeps_pass(t) -> void:
	const WalkCast = preload("res://sim/WalkCast.gd")
	# The release itself: a fight's context survives, an order's does not.
	var u := {"wc_free": true, "ew": true, "flags": 0, "fight": 9, "px": 256, "py": 256,
		"gx": 0, "gy": 0, "pass_ctx": {"bits": 4, "job_building": 7, "fight": true}}
	WalkCast.release(u)
	t.check(u.has("pass_ctx"), "front walk: the stale walk's release keeps the fight's pass context")
	var v := {"wc_free": true, "ew": true, "flags": 0, "px": 256, "py": 256, "gx": 0, "gy": 0,
		"pass_ctx": {"bits": 2, "job_building": 7}}
	WalkCast.release(v)
	t.check(not v.has("pass_ctx"), "...and still drops an order's own (control)")
	# The duel, end to end.
	var ok := _front_case(false)
	t.check(int(ok["start_d"]) >= 2, "fixture: the defender starts %d cells across the footprint from the front point" % int(ok["start_d"]))
	t.check(bool(ok.get("ctx_entry", false)), "fixture: the front walk's entry set the pass context")
	t.check(bool(ok["ctx_kept"]), "front walk: the defender keeps bit 0x4 for the whole walk")
	t.check(int(ok["reached"]) >= 0 and int(ok["reached"]) < Combat.FRONT_WALK_TURNS,
		"front walk: the defender crosses the footprint onto the front point (turn %d)" % int(ok["reached"]))
	t.check(String(ok.get("why", "-")) != "front_walk_timeout_b",
		"...and the duel is not ended by his walk timing out (%s)" % String(ok.get("why", "-")))
	# Sub-state 3 (0x518e1d): the defender's speed is zeroed on entry, so the
	# front walk stops and the push alone carries him out of the door: a few
	# decaying pushes (100, 75, 56 ...), then he lands off the footprint.
	t.check(int(ok.get("landed", -1)) >= 0 and int(ok.get("pushes", 0)) <= 8,
		"door throw: he is thrown clear and lands in sub-state 4 (turn %d, %d pushes)"
		% [int(ok.get("landed", -1)), int(ok.get("pushes", 0))])
	t.check(bool(ok.get("off_marker", false)), "...off the building's obstruction (marker) cells")
	t.eq(int(ok.get("push_off_marker", 0)), 0,
		"door throw: every push is on an obstruction cell (cell[+1] & 2, 0x518e52), not the whole footprint")
	t.eq(int(ok.get("push_unthrown", 0)), 0,
		"...and leaves him thrown with a velocity: FUN_004e93f0's impulse, flown by the person physics")
	t.check(not bool(ok.get("landed_thrown", true)),
		"...and sub-state 4 waits for the physics to clear the thrown bit (0x518ef9)")
	t.check(not bool(ok.get("ctx_after_land", true)), "...with the pass-through bits cleared on landing (0x518f18)")
	# A hut (obj145: a 4x4 footprint, 3x3 obstruction cells), turned so the
	# throw crosses the footprint's outer ring: the push is the marker cells'
	# only, so he is never pushed on the ring and may come to rest on it.
	# (With the whole footprint as the test he takes 4 more pushes there.)
	var hut := _front_case(false, "obj145", 1, 1024)
	t.check(int(hut.get("landed", -1)) >= 0, "door throw (hut): he lands (turn %d, %d pushes)"
		% [int(hut.get("landed", -1)), int(hut.get("pushes", 0))])
	t.eq(int(hut.get("push_off_marker", 0)), 0,
		"door throw (hut): no push off the 3x3 obstruction cells")
	t.eq(int(hut.get("push_unthrown", 0)), 0, "...each push an impulse he flies on")
	t.check(bool(hut.get("off_marker", false)) and not bool(hut.get("landed_thrown", true)),
		"...and he lands off them, the thrown bit clear")
	# FUN_004e9be0's bounce test for the flight (_thrown_blocked): the
	# obstruction cells only, and his own building passed under the duel's
	# pass-through bit 4.
	var rr = Rig.new()
	var bb = Buildings.new()
	bb.register(7, "obj145", 60, 60, 1024, 1, 1)
	bb.register(8, "obj145", 70, 60, 1024, 1, 1)
	rr.cb.buildings = bb
	var mk7: Vector2i = bb.items[7]["marker_cells"][0]
	var mk8: Vector2i = bb.items[8]["marker_cells"][0]
	var ring7 := Vector2i(-1, -1)
	for c in bb.items[7]["cells"]:
		if not bb.blocks_cell(c.x, c.y):
			ring7 = c
	var me := {"owner": 1}
	t.check(rr.cb._thrown_blocked(me, mk7.x, mk7.y), "thrown flight: an obstruction cell bounces a man with no pass bit")
	t.check(ring7.x >= 0 and not rr.cb._thrown_blocked(me, ring7.x, ring7.y),
		"...the footprint's outer ring does not (cell & 0x80200, 0x4e9c29)")
	me["pass_ctx"] = rr.cb.fight_pass_ctx(me, 7)
	t.check(not rr.cb._thrown_blocked(me, mk7.x, mk7.y),
		"...the duel's pass bit 4 lets him through his own building (FUN_00517f10)")
	t.check(rr.cb._thrown_blocked(me, mk8.x, mk8.y), "...but not through another")
	# Control: strip the context every turn (the old release) and the same
	# defender never gets there - the scenario does exercise the footprint.
	var bad := _front_case(true)
	t.check(int(bad["reached"]) < 0 and String(bad.get("why", "")) == "front_walk_timeout_b",
		"control: without the bit he circles the footprint and the walk times out (reached %d, %s)"
		% [int(bad["reached"]), String(bad.get("why", "-"))])
	# duel_stuck: mode 2 gets its 100 + 100 front turns on top of the duel's own.
	var M = load("res://Main.gd")
	t.eq(M.duel_stuck_age(0), 2 * Combat.DUEL_TIMEOUT + 10, "duel_stuck: mode 0 keeps 2 x DUEL_TIMEOUT + 10")
	t.eq(M.duel_stuck_age(2) - M.duel_stuck_age(0), Combat.FRONT_WALK_TURNS + Combat.FRONT_WAIT_TURNS,
		"duel_stuck: mode 2 allows the front walk and wait (100 + 100) on top")


func _point_walk_own_cell(t) -> void:
	var m = load("res://Main.gd").new()
	# The soak's preacher: cell (46,44), drawn 0.86 east (in cell 47), sent to
	# the centre of (46,44) with command 0x11's 12-unit window.
	var u := {"kind": "brave", "subtype": 4, "gx": 46, "gy": 44, "fx": 46.86, "fy": 44.0,
		"t": 1.0, "tx": 46, "ty": 44, "ordered": true, "ox": 46, "oy": 44,
		"pt_goal": Vector2i(23808, 22784), "pt_r": 12, "flags": 0}
	t.check(not m._point_reached(u), "point walk: 0.86 cell off the point is not arrived")
	m._step_order(u)
	t.check(bool(u["ordered"]) and float(u["t"]) == 0.0,
		"point walk: an order whose point lies in his own cell is kept, and a glide starts")
	var aoff: Vector2 = u.get("arrive_off", Vector2(9, 9))
	var foff: Vector2 = u.get("from_off", Vector2(9, 9))
	t.check(aoff.distance_to(Vector2.ZERO) < 0.001 and absf(foff.x - 0.86) < 0.001,
		"...from where he is drawn onto the point")
	# The glide lands: drawn on the point, the window is met.
	u["fx"] = 46.0 + aoff.x
	u["fy"] = 44.0 + aoff.y
	u["t"] = 1.0
	t.check(m._point_reached(u), "...and once landed his point is inside the window")
	t.check(not m._point_glide(u), "...so no second glide is started")
	# Control: already on the point, nothing to glide.
	var v := {"gx": 10, "gy": 10, "fx": 10.0, "fy": 10.0, "t": 1.0,
		"atk_goal": Vector2i(10 * 512 + 256, 10 * 512 + 256), "atk_r": 0x70}
	t.check(not m._point_glide(v), "point walk: a walker already on his point does not glide")
	# Control: a point two cells away is a real walk, not a glide in place.
	v["atk_goal"] = Vector2i(12 * 512 + 256, 10 * 512 + 256)
	t.check(not m._point_glide(v), "point walk: a point outside his cell is left to the walk")
	# The melee joiner's spot (atk_goal, box 0x70) glides the same way.
	var w := {"gx": 66, "gy": 112, "fx": 66.33, "fy": 112.53, "t": 1.0,
		"atk_goal": Vector2i(34296, 57739), "atk_r": 0x70}
	t.check(m._point_glide(w), "point walk: a melee joiner's waiting spot in his cell glides too")
	m.free()


func _attack_box_kept(t) -> void:
	var m = load("res://Main.gd").new()
	var ppl = People.new()
	var w = PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 100
	m.people = ppl
	m.world = w
	var cb = Combat.new(ppl, w, null)
	m.combat = cb
	cb.walk_pt = func(p: Dictionary, pt: Vector2i, straight: bool) -> bool:
		return m._attack_walk(p, pt, false, straight)
	var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var node := Node3D.new()
	p["node"] = node
	p["t"] = 1.0
	p["kind"] = "brave"
	# A melee waiting spot two cells off: the arm's 0x70 box.
	cb.route_point(p, Vector2i(42 * 512 + 256, 40 * 512 + 256), true, 0x70)
	t.eq(int(p.get("atk_r", -1)), 0x70, "attack walk: the arm's 0x70 box survives the order")
	t.check(not p.has("atk_r_fresh"), "...and its fresh mark is spent")
	t.check(bool(p.get("ordered", false)) and int(p.get("ox", -1)) == 42,
		"...and the walk to the spot's cell is ordered")
	# The close-in's own route (no box) after it: back to the default.
	cb.route_point(p, Vector2i(44 * 512 + 256, 40 * 512 + 256), false, 0)
	t.check(not p.has("atk_r"), "attack walk: a walk with no box of its own does not inherit one")
	# A direct close-in route (AttackStates via states.walk_pt) with a box left
	# over from an earlier walk must not keep it.
	p["atk_r"] = 0x70
	m._attack_walk(p, Vector2i(46 * 512 + 256, 40 * 512 + 256), true, false)
	t.check(not p.has("atk_r"), "attack walk: a stale box is not restored")
	# ...nor kept by the re-point arm (a walk already on the engine walker to
	# a point in the same cell only re-aims, without an order): its box is the
	# close-in's 0x118.
	var cell := Vector2i(50, 40)
	p["ordered"] = true
	p["ew"] = true
	p["ox"] = cell.x
	p["oy"] = cell.y
	p["atk_goal"] = Vector2i(cell.x * 512 + 100, cell.y * 512 + 100)
	p["atk_r"] = 0x70
	m._attack_walk(p, Vector2i(cell.x * 512 + 300, cell.y * 512 + 300), true, false)
	t.eq(int(p.get("ew_r", -1)), 0x118, "attack walk: a re-aimed close-in drops a stale 0x70 box")
	# Control: the same re-aim from route_point with its own 0x70 keeps it.
	cb.route_point(p, Vector2i(cell.x * 512 + 200, cell.y * 512 + 200), false, 0x70)
	t.eq(int(p.get("ew_r", -1)), 0x70, "...while route_point's own 0x70 re-aims with it")
	node.free()
	m.free()


func _first_walk_point(t) -> void:
	var r = Rig.new()
	var p: Dictionary = r.spawn(Person.M_PERSON_BRAVE, 0, 66, 111)
	var st = r.cb.states
	var cells := []
	var pts := []
	st.walk = func(_q, cell: Vector2i) -> void: cells.append(cell)
	st.walk_pt = func(q, pt: Vector2i) -> bool:
		pts.append([pt, q.has("atk_r")])
		return false
	var s := {"walk_cell": Vector2i(-1, -1), "goal": Vector2i(-1, -1)}
	p["atk_r"] = 0x70                       # left over from an earlier spot walk
	# The soak's level-12 brave: FUN_0051c110 answers his own cell's centre.
	st._first_walk(p, s, {"ret": 1, "x": 34048, "y": 57088})
	t.eq(pts.size(), 1, "first walk: sub-state 0's walk is a point walk (walk_pt)")
	t.check(pts.size() == 1 and pts[0][0] == Vector2i(34048, 57088) and not bool(pts[0][1]),
		"...to FUN_0051c110's point, in the attack's default box (no stale atk_r)")
	t.eq(cells.size(), 0, "...and not a cell walk")
	t.eq(s["goal"], Vector2i(34048, 57088), "...with the point as the machine's goal")
	# ret 0: he stands in the square already - no walk at all (0x51a39d).
	st._first_walk(p, s, {"ret": 0, "x": 34048, "y": 57088})
	t.eq(pts.size(), 1, "first walk: FUN_0051c110 answering 0 walks nowhere")
	# Control: with no point walker (a headless host) it is the cell walk.
	st.walk_pt = Callable()
	s["walk_cell"] = Vector2i(-1, -1)
	st._first_walk(p, s, {"ret": 1, "x": 34048, "y": 57088})
	t.eq(cells, [Vector2i(66, 111)], "control: no point walker -> the cell walk to the point's cell")


# Run duel mode 1's throw on a man standing on the hut's FRONT point (inside
# the footprint; the door point is outside it, and the throw heads front ->
# door). The pull stands in for the mover: while his walk is on, it carries him
# 80 units back toward his walk's point (the front point) each turn (the soak's level 12 measured 50-80), and
# `rewalk` turns the walk back on every turn (the old behaviour) as a control.
func _throw_run(t, rewalk: bool) -> Array:
	var rb: Array = _rig_with(HUT, 2, 40, 40)
	var r = rb[0]
	var bl = rb[1]
	var bd: Dictionary = bl.items[7]
	var dv: Vector2 = bl.door_point(bd, "door_grid")
	var fv: Vector2 = bl.door_point(bd, "front_grid")
	var a: Dictionary = r.ppl.spawn(Person.M_PERSON_WARRIOR, 0, int(dv.x), int(dv.y))
	var b: Dictionary = r.ppl.spawn(Person.M_PERSON_SPY, 2, int(fv.x), int(fv.y))
	var home := Vector2i(int(round(fv.x * 512.0)), int(round(fv.y * 512.0)))
	r.cb._set_pos(b, home.x, home.y)
	b["fwalk"] = true
	b["speed"] = 48
	b["fspeed"] = 48
	b["state_sub"] = 3
	b["fenter"] = true
	var on_fp_at_start: bool = bl.building_on_cell(int(b["gx"]), int(b["gy"])) >= 0
	var landed := -1
	for turn in range(60):
		if rewalk:
			b["fwalk"] = true
		if bool(b.get("fwalk", false)):
			var dx := Combat.wrap_d(int(b["px"]), home.x)
			var dy := Combat.wrap_d(int(b["py"]), home.y)
			var d := maxi(absi(dx), absi(dy))
			if d > 0:
				var k := mini(80, d)
				r.cb._set_pos(b, int(b["px"]) + dx * k / d, int(b["py"]) + dy * k / d)
		r.cb._door_throw(a, b, bd)
		if int(b["state_sub"]) == 4:
			landed = turn
			break
	return [on_fp_at_start, landed, b]


func _door_throw_stops_walk(t) -> void:
	var res := _throw_run(t, false)
	var b: Dictionary = res[2]
	t.check(bool(res[0]), "door throw: the thrown man starts on the hut's footprint")
	t.check(not b.has("fwalk") and int(b.get("speed", -1)) == 0,
		"door throw: entry stops his own walk (+0x5f = 0 at 0x518e1d)")
	t.check(int(res[1]) >= 0 and int(res[1]) < 20,
		"door throw: ...so the pushes carry him off the footprint and he lands (turn %d)"
		% int(res[1]))
	# (The old control, a walk left on every turn, no longer holds him: the
	# thrown flag the push sets keeps the walking mover off him until he lands.)
