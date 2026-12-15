extends RefCounted
#
# GHOST FIGHTS (the playtester, level 2002, 2026-10-23): "fighting invisible braves",
# "fighting facing other directions ... our braves fighting our braves", and a
# blasted tower warrior "standing next to the tower". Three invariants, each
# held through the code path that broke it, and each with a control that
# shows the test CAN see the failure (render/FightAudit.gd is the predicate):
#
#  1. a fighter is DRAWN on his sim point: every way a walker becomes a fighter
#     (a duel, a melee, the stun, the scatter, the sink, the celebration, a
#     throw, the walker hand-backs) drops the walker draw's `draw_px`, so
#     Main._place_person reads px/py. Before, the sprite stayed where his last
#     walk left it, for the whole fight.
#  2. a fighter is drawn TURNED by his fight heading: Combat.sync_drawn couples
#     `drawn` (+0x26) to `facing` after the fights, as the engine's coupled
#     facing write does. Before, he wore his last walk heading.
#  3. fights are between ENEMIES, within reach, and no sprite is left behind:
#     FightAudit.fight_issues over real scans, and the orphan sweep.
# Bodies here; run_tests.gd's test_ghost_fights hands itself in as `t`.

const People = preload("res://sim/People.gd")
const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Combat = preload("res://sim/Combat.gd")
const Tornado = preload("res://sim/Tornado.gd")
const WalkCast = preload("res://sim/WalkCast.gd")
const FormationWalk = preload("res://sim/FormationWalk.gd")
const PersonMoverO = preload("res://sim/PersonMover.gd")
const FightAudit = preload("res://render/FightAudit.gd")
const GlobeMesh = preload("res://render/GlobeMesh.gd")
const UnitSpriteScene = preload("res://render/UnitSprite.gd")
const GameConstants = preload("res://sim/GameConstants.gd")


func run(t) -> void:
	print("\n[ghost fights: drawn point, drawn facing, enemies in reach, no orphans]")
	_drawn_point(t)
	_post_turn_point(t)
	_drawn_facing(t)
	_fights_sound(t)
	_leaving_this_turn(t)
	_orphans(t)


func _flat(h: int):
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = h
	return w


# A walker as Main._draw_wild leaves him: px/py, last step opx/opy, the
# interpolated draw point, the lag's oopx/oopy - via Main's own _wild_interp.
func _walker(ppl, m, owner: int, gx: int, gy: int) -> Dictionary:
	var u: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, owner, gx, gy)
	u["px"] = gx * 512 + 256
	u["py"] = gy * 512 + 256
	u["opx"] = int(u["px"]) - 100
	u["opy"] = int(u["py"])
	u["oopx"] = int(u["px"]) - 200
	u["oopy"] = int(u["py"])
	m._wild_interp(u, 0.5)
	u["node"] = Node3D.new()
	u["height"] = 1.0
	return u


# Where Main places him once the sim has moved him two cells on.
func _drift_after(m, u: Dictionary) -> float:
	u["px"] = (int(u["px"]) + 1024) & 0xffff
	u["py"] = (int(u["py"]) + 512) & 0xffff
	GlobeMesh.sweep_begin()
	m._place_person(u)
	return FightAudit.drift(u)


# (1b) DRAWN ON THE POST-TURN POINT (battle_soak.md row 8). Main places a
# fighter in _tick_units, BEFORE the turn's movers; Main._redraw_on_point puts
# his node where the turn left him, as the engine's turn-then-draw does. The
# node only: fx/fy (which the sim reads in three places) keep _place_person's
# value. Also a man who became thrown mid-turn, and a lagged walker left alone.
func _post_turn_point(t) -> void:
	var w = _flat(300)
	var m = load("res://Main.gd").new()
	m.world = w
	m.flat_world = true
	var ppl = People.new()
	var f := _walker(ppl, m, 0, 40, 40)
	ppl.set_state(f, Combat.STATE_DUEL)
	f["fight"] = 7
	var th := _walker(ppl, m, 1, 44, 40)      # becomes thrown during the turn
	var wk := _walker(ppl, m, 2, 48, 40)      # a lagged walker
	m.units = [f, th, wk]
	GlobeMesh.sweep_begin()
	m._walkers_drawn.clear()
	m._points_drawn.clear()
	m._draw_fighter(f, 0.0)                    # what _tick_units does for him
	m._place_person(th)
	m._walkers_drawn.append(wk)
	m._place_person(wk)
	var fx0: float = f["fx"]
	var wk_pos: Vector3 = (wk["node"] as Node3D).position
	# The turn's movers: a throw's ~380 units on each axis.
	for u in [f, th, wk]:
		u["px"] = (int(u["px"]) + 380) & 0xffff
		u["py"] = (int(u["py"]) + 380) & 0xffff
	th["thrown"] = true
	th.erase("draw_px")                        # as Tornado.launch / the door throw do
	th.erase("draw_py")
	var lag := FightAudit.drift(f)
	t.check(lag > 0.7, "control: placed before the movers, the fighter is drawn %.2f cells behind" % lag)
	m._redraw_on_point()
	t.check(FightAudit.drift(f) < 1.0 / 512.0,
		"after the turn the fighter is drawn on his point (%.4f cells off)" % FightAudit.drift(f))
	t.check(FightAudit.drift(th) < 1.0 / 512.0,
		"...and so is a man thrown during the turn (%.4f cells off)" % FightAudit.drift(th))
	# His node where a fresh placement at the new point puts a twin.
	var twin: Dictionary = f.duplicate()
	twin["node"] = Node3D.new()
	GlobeMesh.sweep_begin()
	m._place_person(twin)
	t.check(((f["node"] as Node3D).position - (twin["node"] as Node3D).position).length() < 1e-4,
		"...his NODE stands where a placement on the new point puts it (%s vs %s)"
		% [str((f["node"] as Node3D).position), str((twin["node"] as Node3D).position)])
	(twin["node"] as Node).free()
	t.check(float(f["fx"]) == fx0, "fx is left as the placement wrote it (the sim reads it)")
	t.check((wk["node"] as Node3D).position == wk_pos,
		"a lagged walker is _replace_walkers' and is not moved")
	for u in [f, th, wk]:
		(u["node"] as Node).free()
	m.free()


func _drawn_point(t) -> void:
	var w = _flat(300)
	var m = load("res://Main.gd").new()
	m.world = w
	m.flat_world = true
	var ppl = People.new()
	var nodes: Array = []
	# The control: a walker still drawn as one keeps his draw point - so a test
	# that leaves draw_px alone measures the full two cells.
	var c := _walker(ppl, m, 0, 40, 40)
	nodes.append(c["node"])
	var d0 := _drift_after(m, c)
	t.check(d0 > 1.9, "control: a stale draw_px puts the sprite %.2f cells off his point" % d0)
	# Every state Main draws on the point.
	for s in [Combat.STATE_DUEL, Combat.STATE_MELEE, Person.STATE_STUNNED,
			Person.STATE_SCATTER, Person.STATE_SINK, 0x29]:
		var u := _walker(ppl, m, 0, 40, 40)
		nodes.append(u["node"])
		ppl.set_state(u, s)
		var d := _drift_after(m, u)
		t.check(d < 2.0 / 512.0 and not u.has("draw_px") and not u.has("oopx"),
			"state 0x%x: drawn ON his point (%.3f cells off), walker draw keys gone" % [s, d])
	# A real duel start: start_duel's set_state.
	var cb = Combat.new(ppl, w, null)
	var a := _walker(ppl, m, 0, 50, 50)
	var b := _walker(ppl, m, 1, 52, 50)
	nodes.append_array([a["node"], b["node"]])
	t.check(cb.start_duel(a, b) != null, "a duel starts between two walkers")
	t.check(not a.has("draw_px") and not b.has("draw_px"),
		"...and neither keeps a walker draw point")
	t.check(_drift_after(m, a) < 2.0 / 512.0, "...the attacker is drawn on his point")
	# A throw (Blast's shockwave, the tornado): Tornado.launch.
	var tor = Tornado.new()
	tor.world = w
	tor.people = ppl
	var k := _walker(ppl, m, 3, 60, 60)
	nodes.append(k["node"])
	tor.launch(k, 0)
	t.check(bool(k.get("thrown", false)) and not k.has("draw_px"),
		"a thrown man drops the walker draw point (Tornado.launch)")
	# E25: a LOCKED person (the prison's inmate, state 0x2a, +0x0c & 0x100000)
	# stays in his state when knocked: FUN_004e9160's default-state reset is
	# "unless LOCKED" (knockback_recovery.md section 1). A control without the
	# lock does reset to idle.
	var pj := _walker(ppl, m, 3, 62, 60)
	nodes.append(pj["node"])
	ppl.set_state(pj, 0x2a)
	pj["flags"] = int(pj["flags"]) | Person.FLAG_LOCKED
	tor.launch(pj, 0)
	t.check(int(pj["state"]) == 0x2a, "a knock on a jailed (locked) person leaves her in 0x2a")
	var pf := _walker(ppl, m, 3, 64, 60)
	nodes.append(pf["node"])
	ppl.set_state(pf, 0x2a)
	pf["flags"] = int(pf["flags"]) & ~Person.FLAG_LOCKED
	tor.launch(pf, 0)
	t.check(int(pf["state"]) == Person.idle_state(int(pf["subtype"])),
		"control: the same knock on an unlocked person resets to the default state")
	# The walker hand-backs when a fight already owns px/py (they keep it).
	var e := _walker(ppl, m, 0, 70, 70)
	nodes.append(e["node"])
	e["wc_free"] = true
	e["flags"] = 0
	e["fight"] = 99
	WalkCast.release(e)
	t.check(e.has("px") and not e.has("draw_px"),
		"WalkCast.release on a fighter: px/py kept for the fight, draw_px dropped")
	var g := _walker(ppl, m, 0, 72, 70)
	nodes.append(g["node"])
	g["fight"] = 99
	g["flags"] = 0
	FormationWalk.new()._leave(g)
	t.check(g.has("px") and not g.has("draw_px"),
		"FormationWalk._leave on a fighter: px/py kept, draw_px dropped")
	# E28: a walker who leaves a formation walk with a re-route request pending
	# and his px/py given back must not carry the request into the next turn
	# (Main._ew_reroute reads px: 'Invalid access to px' in levels 11 and 12).
	var r := _walker(ppl, m, 0, 74, 70)
	nodes.append(r["node"])
	r["ew"] = true
	r["flags"] = PersonMoverO.F_REROUTE | PersonMoverO.F_STEER
	r["px"] = (74 << 9) + 256
	r["py"] = (70 << 9) + 256
	r["state"] = Person.idle_state(int(r["subtype"]))
	FormationWalk.new()._leave(r)
	t.check(not r.has("px") and (int(r["flags"]) & PersonMoverO.F_REROUTE) == 0,
		"FormationWalk._leave: px given back, the pending re-route request dropped with it")
	for n in nodes:
		(n as Node).free()
	m.free()


func _drawn_facing(t) -> void:
	var w = _flat(300)
	var ppl = People.new()
	var cb = Combat.new(ppl, w, null)
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 43, 40)
	for p in [a, b]:
		p["px"] = int(p["gx"]) * 512 + 256
		p["py"] = int(p["gy"]) * 512 + 256
		p["flags"] = 0
		# The walk's heading +0x5d too: the duel's sub-state 4 entry writes
		# only the steer heading +0x57 (0x5187a6..0x5187c2), and the facing
		# follows it through the mover's SNAP, which this bare rig has not.
		p["facing"] = 0x200
	# Both walked in heading SOUTH (the mover's last write to +0x26).
	a["drawn"] = 0x200
	b["drawn"] = 0x200
	var f = cb.start_duel(a, b)
	t.check(f != null, "facing: the duel starts")
	if f == null:
		return
	var seen_melee := false
	var bad := 0
	var stale := 0
	for _i in range(60):
		cb.fights_turn()
		for i in FightAudit.fight_issues(cb):
			if String(i["kind"]) == "facing":
				bad += 1
		for p in [a, b]:
			if int(p.get("fight", 0)) != 0 and int(p["drawn"]) == 0x200 \
					and int(p["facing"]) != 0x200:
				stale += 1
		if not cb.melees.is_empty():
			seen_melee = true
	t.eq(bad, 0, "facing: every fighter is drawn turned by his fight heading, every turn")
	t.eq(stale, 0, "...never by the walk heading he came in with")
	t.check(seen_melee, "...through the duel and into the melee it becomes")
	# The control: a fighter whose drawn angle is NOT his heading is caught.
	if not cb.melees.is_empty():
		var q = null
		for s in cb.melees[0]["slots"]:
			if s != null:
				q = s
				break
		if q != null:
			q["drawn"] = (int(q["facing"]) + 0x400) & 0x7ff
			var hit := 0
			for i in FightAudit.fight_issues(cb):
				if String(i["kind"]) == "facing":
					hit += 1
			t.eq(hit, 1, "control: the audit sees a fighter drawn facing away")
	t.eq(Combat.drawn_of({"facing": 0x100, "flags": 0x8000}), 0x500,
		"drawn_of: +0x400 under the +0x0c & 0x8000 flip (PersonMover F_DRAWN_FLIP)")


func _fights_sound(t) -> void:
	# The staged rig of the guard tests (real People / PersonCommands / Combat,
	# a one-cell walker for Main's): three of ours and three of theirs, idle,
	# close enough for the scan, and one more of ours among our own.
	var r = preload("res://tests/guard_staged.gd").Rig.new()
	var ppl = r.ppl
	var cb = r.cb
	for i in range(3):
		r.spawn(Person.M_PERSON_WARRIOR, 0, 40 + i, 40)
		r.spawn(Person.M_PERSON_BRAVE, 1, 40 + i, 42)
	r.spawn(Person.M_PERSON_BRAVE, 0, 41, 39)
	var issues := 0
	var fights := 0
	var first := ""
	for _i in range(300):
		r.step()
		fights += cb.duels.size() + cb.melees.size()
		for i in FightAudit.fight_issues(cb):
			issues += 1
			if first == "":
				first = FightAudit.describe(i)
	t.check(fights > 0, "the scan starts fights between the two tribes (%d fight-turns)" % fights)
	t.eq(issues, 0, "...every one between ENEMIES, within reach, drawn by its heading, every turn %s" % first)
	# The instrument: a same-tribe duel forced past the scan is flagged, and
	# the duel's own validity test ends it on its next think.
	var p: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 2, 80, 80)
	var q: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 2, 81, 80)
	t.check(not cb.is_target(p, q), "is_target refuses one's own tribe")
	var f = cb.start_duel(p, q)
	var kinds := []
	for i in FightAudit.fight_issues(cb):
		kinds.append(String(i["kind"]))
	t.check(f == null or kinds.has("same_owner") or not cb.duels.has(f),
		"control: a forced same-tribe duel is caught by the audit (%s)" % str(kinds))
	cb.fights_turn()
	t.check(f == null or not cb.duels.has(f), "...and _duel_valid ends it")


func _orphans(t) -> void:
	var m = load("res://Main.gd").new()
	m.units_root = Node3D.new()
	var held := UnitSpriteScene.new()
	var loose := UnitSpriteScene.new()
	m.units_root.add_child(held)
	m.units_root.add_child(loose)
	var u := {"node": held, "px": 256, "py": 256, "state": 0, "owner": 0}
	m.units = [u]
	var o: Array = m._fight_audit_orphans()
	t.check(o.size() == 1 and int(o[0]["d"]) == loose.get_instance_id(),
		"the orphan sweep finds the one sprite no person holds")
	# A tower occupant brought down (the eject and the scan's pull-out both end
	# here): the same node is reset, no second one is made.
	u["tower"] = 5
	u["gx"] = 10
	u["gy"] = 10
	u["subtype"] = Person.M_PERSON_WARRIOR
	m._left_building(u, 5, true)
	t.eq(m.units_root.get_child_count(), 2, "a tower man coming down keeps his one sprite")
	t.eq(m._fight_audit_orphans().size(), 1, "...and adds no orphan")
	loose.free()
	m.units_root.free()
	m.free()


# A member a state change took off his melee THIS turn (death, hand-back) is
# still named by the melee until its next think: the engine's order (combat.md
# §29), not a ghost. The same slot a turn later is one.
func _leaving_this_turn(t) -> void:
	var w = _flat(300)
	var ppl = People.new()
	var cb = Combat.new(ppl, w, null)
	var a: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 0, 40, 40)
	var b: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 40, 40)
	var c: Dictionary = ppl.spawn(Person.M_PERSON_BRAVE, 1, 40, 40)
	for p in [a, b, c]:
		p["px"] = 40 * 512 + 256
		p["py"] = 40 * 512 + 256
		p["flags"] = 0
		p["facing"] = 0
		p["drawn"] = 0
	var f := {"kind": "melee", "id": 77, "slots": [a, b, c], "x": a["px"], "y": a["py"]}
	cb.melees.append(f)
	for p in [a, b, c]:
		p["fight"] = 77
	ppl.turn_count = 50
	ppl.set_state(a, Person.STATE_DEATH)          # a dies: his +0x9d goes at once
	var kinds := func() -> Array:
		var out: Array = []
		for i in FightAudit.fight_issues(cb):
			if String(i["kind"]) in ["ghost", "same_owner"]:
				out.append(String(i["kind"]))
		return out
	t.check(int(a["fight"]) == 0, "leaving: the death's enter clears the fight link (FUN_004a3940)")
	t.eq(kinds.call(), [], "leaving: the same turn, his slot and the one-tribe melee are not flagged")
	ppl.turn_count = 51
	var k2: Array = kinds.call()
	t.check(k2.has("ghost") and k2.has("same_owner"),
		"control: a turn later (the melee's think should have dropped him) both are flagged")

