extends RefCounted
#
# THE FIGHT AUDIT — `--fight-audit` (Main), and the regression tests' predicates.
#
# The playtester, level 2002, 2026-10-23: "my braves were fighting invisible braves",
# "people are fighting facing other directions ... it looks like our braves are
# fighting our braves", and a blasted tower warrior left "standing next to the
# tower" until the group was moved. Every one of those is a statement about the
# DRAWN picture disagreeing with the sim, so the audit compares the two
# directly, every drawn frame, instead of reading them off a screenshot:
#
#   drift       a person with an engine position (px/py) whose node was placed
#               more than DRIFT_CELLS from it. A fighter is drawn ON his sim
#               point (nothing interpolates him); a walker is drawn up to two
#               of his own steps behind (TurnClock.DRAW_LAG_S), which is far
#               under a cell at any speed the engine moves a person on foot.
#   same_owner  a duel or a melee whose two sides belong to one tribe. The scan
#               never picks one (Combat.is_target: `mo == po` refuses) and a
#               duel with one tribe aborts on its next think (_duel_valid), so
#               this is a sim bug, never a drawing one.
#   duel_far    a duel past its first turn whose partners stand further apart
#               than the attacker can have closed from the scan's reach: the
#               come-on runs at most DUEL_TIMEOUT turns. DUEL_FAR_UNITS is that
#               bound at the fastest run speed, plus the scan's own reach.
#   melee_far   a melee member further from the centre than the melee's own
#               leash (Combat.MELEE_LEASH_SQ, 2048 units): the membership pass
#               strikes such a man off, so seeing one means he was not.
#   facing      a fighter drawn turned other than his fight heading.
#   ghost       a fighter whose partner is dead or no longer in the fight.
#   dup_unit    one person record on the units list twice (drawn twice).
#   orphan      (Main only) a person sprite under units_root that no unit and no
#               soul holds — a node a throw or an eject left behind.
#
# All of it is OURS: a verification instrument. It reads, never writes.

const Combat = preload("res://sim/Combat.gd")
const PopWorld = preload("res://sim/World.gd")

const DRIFT_CELLS := 1.0           # a WALKER, drawn up to two of his steps behind
# Anyone else is drawn ON his point, but placed by _tick_units BEFORE the
# tick's movers run, so on a frame that follows a turn he shows the point one
# turn old: at most one turn of the fastest combat motion (a melee re-seat, a
# duel throw at rand%100+100, a landing roll) - under half a cell. The stale
# walk point this audit was written to catch measured 2-2.5 cells.
const FIGHTER_DRIFT_CELLS := 0.5
# 40 turns (DUEL_TIMEOUT) at the fastest come-on (a brave's run 110 plus the
# full rolled quarter, 137), plus the widest scan the duel can start from (a
# warrior's 6-cell search box half-width, 3 cells = 1536): 5480 + 1536.
# ESTIMATED as an audit bound: the scan radii are per subtype (Combat._scan),
# and this takes a generous one rather than the exact maximum.
const DUEL_FAR_UNITS := 40 * 137 + 1536
const MELEE_FAR_UNITS := 2048


# The engine position as a fractional cell — the same mapping _place_person uses.
static func sim_cell(u: Dictionary) -> Vector2:
	return Vector2(float(int(u["px"]) - 256) / 512.0, float(int(u["py"]) - 256) / 512.0)


# How far, in cells, the drawn point (`fx`/`fy`, what _place_person last set)
# stands from the sim point. -1 for a person with no engine position.
# The drawn point is `dfx`/`dfy` when Main re-placed him on his post-turn
# point (Main._redraw_on_point; erased at the next turn's placement), else
# `fx`/`fy`.
static func drift(u: Dictionary) -> float:
	if not u.has("px") or not u.has("fx"):
		return -1.0
	var s := sim_cell(u)
	var dx := float(u.get("dfx", u["fx"]))
	var dy := float(u.get("dfy", u["fy"]))
	return maxf(absf(PopWorld.wrap_deltaf(s.x, dx)), absf(PopWorld.wrap_deltaf(s.y, dy)))


static func _units_apart(a: Dictionary, b: Dictionary) -> int:
	if not a.has("px") or not b.has("px"):
		return -1
	return maxi(absi(Combat.wrap_d(int(a["px"]), int(b["px"]))),
		absi(Combat.wrap_d(int(a["py"]), int(b["py"]))))


static func _in_fight(p, f: Dictionary) -> bool:
	return p is Dictionary and not bool(p.get("dead", false)) \
		and int(p.get("fight", 0)) == int(f["id"])


# A member a state change took off this fight IN THE CURRENT TURN (the death's
# enter, a hand-back: People.set_state clears +0x9d at once, FUN_004a3940),
# while the duel or melee drops him only at its next think, which runs before
# everyone else's in the next turn (combat.md §29 fixes 3, 11). Between the two
# the fight still names him: the engine's order, not an unsound fight.
static func _left_this_turn(p, combat) -> bool:
	return p is Dictionary and combat != null and combat.people != null \
		and p.has("fight_off_turn") \
		and int(p["fight_off_turn"]) == int(combat.people.turn_count)


# The sim half: every duel and melee in `combat`. Returns issue dictionaries
# {kind, fight, a, b, d}; empty when the fights are sound.
static func fight_issues(combat) -> Array:
	var out: Array = []
	if combat == null:
		return out
	for f in combat.duels:
		var a: Dictionary = f["a"]
		var b: Dictionary = f["b"]
		if not _in_fight(a, f) or not _in_fight(b, f):
			if (_in_fight(a, f) or _left_this_turn(a, combat)) \
					and (_in_fight(b, f) or _left_this_turn(b, combat)):
				continue                      # the duel aborts at its next think
			out.append({"kind": "ghost", "fight": int(f["id"]), "a": a, "b": b, "d": -1})
			continue
		if int(a["owner"]) == int(b["owner"]):
			out.append({"kind": "same_owner", "fight": int(f["id"]), "a": a, "b": b, "d": 0})
		for p in [a, b]:
			_check_facing(p, f, out)
		var d := _units_apart(a, b)
		if int(f.get("age", 0)) > 1 and d > DUEL_FAR_UNITS:
			out.append({"kind": "duel_far", "fight": int(f["id"]), "a": a, "b": b, "d": d})
	for f in combat.melees:
		var owners := {}
		var live: Array = []
		var leaving := false
		for q in f["slots"]:
			if q == null:
				continue
			if not _in_fight(q, f):
				if _left_this_turn(q, combat):
					leaving = true            # dropped at the melee's next think
					continue
				out.append({"kind": "ghost", "fight": int(f["id"]), "a": q, "b": null, "d": -1})
				continue
			live.append(q)
			owners[int(q["owner"])] = true
			_check_facing(q, f, out)
		# One side just left (died, handed back): the melee's next think ends
		# or re-forms it, so one tribe left in it until then is that order too.
		if live.size() >= 2 and owners.size() < 2 and not leaving:
			out.append({"kind": "same_owner", "fight": int(f["id"]), "a": live[0],
				"b": live[1], "d": 0})
		var c = f.get("centre")
		if c is Dictionary and c.has("px"):
			for q in live:
				var d := _units_apart(q, c)
				if d > MELEE_FAR_UNITS:
					out.append({"kind": "melee_far", "fight": int(f["id"]), "a": q,
						"b": c, "d": d})
	return out


# `unseen`   a fighter in a live fight with no sprite on the map: his node was
#            retired (he went indoors, or was dropped as dead) or he is inside
#            a building — so his partner is drawn striking at nothing. Only a
#            record that HAS a node key is judged for the node (the staged sim
#            tests carry none); Main's people all do.
# `indoor`   the one inside fighter the ENGINE makes: the DEFENDER of a mode-2
#            duel, an attacker's held target who went into a building after
#            the pick and was duelled at its door (combat.md §31: nothing in
#            the attack command or the entry drops the target, and
#            FUN_0051e150 does not eject him). Reported for its rate, not as
#            a defect. Anyone else inside a fight (an attacker, a melee
#            member: a lodger whose own scan fought from indoors) is still
#            `unseen`.
static func unseen_partners(combat) -> Array:
	var out: Array = []
	if combat == null:
		return out
	var groups: Array = []
	for f in combat.duels:
		groups.append([f, [f.get("a"), f.get("b")]])
	for f in combat.melees:
		groups.append([f, f.get("slots", [])])
	for g in groups:
		var f: Dictionary = g[0]
		for p in g[1]:
			if not _in_fight(p, f):
				continue
			var inside := (int(p.get("flags", 0)) & 0x800000) != 0
			if inside and String(f.get("kind", "")) == "duel" and int(f.get("mode", 0)) == 2 \
					and is_same(f.get("b"), p):
				out.append({"kind": "indoor", "fight": int(f["id"]), "a": p, "b": null, "d": -1})
				continue
			var gone := inside or bool(p.get("hidden", false))
			if p.has("node"):
				var n = p["node"]
				gone = gone or n == null or not is_instance_valid(n)
			if gone:
				out.append({"kind": "unseen", "fight": int(f["id"]), "a": p, "b": null, "d": -1})
	return out


# Is a Combat.scan_blocker answer worth reporting, for a person standing beside
# an enemy? Not the faithful ones: a WALKING unit looks only at his own cell
# (mode 2, r 1), the shaman runs no ordinary scan, a building attacker re-picks
# in BuildingAttack. Everything else held for the watch's streak is suspect.
static func watch_reason_suspect(why: String) -> bool:
	if why == "" or why == "shaman_no_scan" or why == "batk" or why == "dead":
		return false
	return not why.begins_with("no_hit(r=1 ")


# `facing`   a fighter whose DRAWN angle (what Main turns his sprite by) is not
#            the one his fight heading gives (Combat.drawn_of) - the stale walk
#            heading that had people "fighting facing other directions".
static func _check_facing(p: Dictionary, f: Dictionary, out: Array) -> void:
	if p.has("drawn") and int(p["drawn"]) & 0x7ff != Combat.drawn_of(p):
		out.append({"kind": "facing", "fight": int(f["id"]), "a": p, "b": null,
			"d": int(p["drawn"]) & 0x7ff})


# The render half: every unit with an engine position whose drawn point has
# drifted off it, and any record listed twice. `units` is Main.units;
# `walkers` holds the hash_key of every person drawn on the lagged walker path
# this frame (Main._walkers_drawn) - everyone else must stand on his point.
static func draw_issues(units: Array, walkers := {}) -> Array:
	var out: Array = []
	var seen := {}
	for u in units:
		var k := hash_key(u)
		if k != -1 and seen.has(k):
			out.append({"kind": "dup_unit", "fight": int(u.get("fight", 0)), "a": u,
				"b": null, "d": 0})
		seen[k] = true
		# Visibility is NOT a filter: an off-screen fighter is culled, and the
		# stale point comes back with him the moment the camera does.
		if u.get("node") == null or not is_instance_valid(u["node"]) \
				or u.has("tower") or u.has("veh"):
			continue
		if not walkers.has(k) and not drawn_on_point(u):
			continue
		var dr := drift(u)
		if dr > (DRIFT_CELLS if walkers.has(k) else FIGHTER_DRIFT_CELLS):
			out.append({"kind": "drift", "fight": int(u.get("fight", 0)), "a": u,
				"b": null, "d": int(round(dr * 512.0))})
	return out


# Main draws these on their engine point through _draw_fighter/_place_person
# (the fight, throw, stun, sink, scatter and celebration arms of
# _tick_units_people). A cell glider keeps a px of its own and is not audited.
static func drawn_on_point(u: Dictionary) -> bool:
	const Person = preload("res://sim/Person.gd")
	const Celebration = preload("res://sim/Celebration.gd")
	var s := int(u.get("state", 0))
	return int(u.get("fight", 0)) != 0 or bool(u.get("thrown", false)) \
		or s == Person.STATE_STUNNED or s == Person.STATE_SINK \
		or s == Person.STATE_SCATTER or s == Celebration.STATE


# A Dictionary key is hashed by CONTENT and a person mutates every turn
# (CLAUDE.md), so identity goes through the sprite node's instance id, which
# every drawn person has and nothing ever reassigns while he lives.
static func hash_key(u: Dictionary) -> int:
	var n = u.get("node")
	if n != null and is_instance_valid(n):
		return (n as Object).get_instance_id()
	return int(u.get("id", -1)) if u.has("id") else -1


static func describe(i: Dictionary) -> String:
	var a = i.get("a")
	var b = i.get("b")
	return "%s fight=%d d=%d a=%s b=%s" % [String(i["kind"]), int(i["fight"]),
		int(i["d"]), _who(a), _who(b)]


static func _who(p) -> String:
	if not (p is Dictionary):
		return "-"
	var s := "%s/t%d/o%d st=%d" % [String(p.get("kind", "?")), int(p.get("subtype", -1)), int(p.get("owner", -1)),
		int(p.get("state", -1))]
	if p.has("px"):
		s += " sim=(%.2f,%.2f)" % [sim_cell(p).x, sim_cell(p).y]
	if p.has("fx"):
		s += " drawn=(%.2f,%.2f)" % [float(p.get("dfx", p["fx"])), float(p.get("dfy", p["fy"]))]
	return s
