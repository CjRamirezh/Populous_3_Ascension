extends RefCounted
# Harness flags added for the footage audit (docs/audit/pipeline.md, phase D
# "staged" rows). Everything here is VERIFICATION ONLY: it stages a situation
# the footage shows (a shaman that survives the walk to the Vault, a Discovery
# that fires, a caster standing where the footage's caster stood) and changes
# no rule. Each flag prints one line naming what it did, so a run's log shows
# whether the staging happened.
#
#   --keep-alive owner[,subtype]        every sim turn, top the health of each
#                                       live person of `owner` (and `subtype`,
#                                       default 7 = the shaman; -1 = anyone) up
#                                       to his max. KEEP_ALIVE line on first use
#                                       and on every top-up.
#   --teleport-person owner,subtype,x,y,tick
#                                       at a sim tick put the first live person
#                                       of that owner/subtype on the nearest
#                                       walkable cell to (x,y), orders cleared
#                                       (the Teleport spell's own landing
#                                       code). TELEPORT_PERSON line.
#   --fire-discovery x,y,tick[,tribe]   fire the Discovery/Vault trigger whose
#                                       head or vault stands nearest (x,y) as
#                                       if its count had filled
#                                       (Worship ext_fire), crediting `tribe`
#                                       (default 0 = the player) so a grant is
#                                       issued. FIRE_DISCOVERY line.
#   --free-prisoner owner,tick          at a sim tick release `owner`'s imprisoned
#                                       shaman (state 0x2a) through the prison's
#                                       own release (Prison._release) so she is
#                                       orderable. FREE_PRISONER line.
#   --worship-log                       one WORSHIP_TRIGGER line per live head
#                                       trigger per game turn while anyone
#                                       stands on it or its progress is
#                                       non-zero (counts, progress, windup,
#                                       need) - the firing gate's inputs.
#   --tornado-trace                     TORNADO_CAST / TORNADO_POS (every 10
#                                       turns, with the distance from the cast
#                                       point) / TORNADO_END lines: the funnel's
#                                       drift and lifetime, with its owner.
#   --portrait-box-log                  one PORTRAIT_BOX line whenever the
#                                       shaman portrait's box colour changes
#                                       (colour, fighting, health, frame).
#
# Cells are GAME-frame, like every other harness flag.

const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")

var keep_alive: Array = []        # [[owner, subtype], ...]
var keep_alive_topups := 0
var worship_log := false
var tornado_log := false
var portrait_log := false


# Parse the flags. Timed ones go on `pending` (Main._pending_spells) as
# "__audit_*" entries which Main dispatches back to run().
func parse(a: PackedStringArray, pending: Array) -> void:
	for i in range(a.size()):
		var has_val := i + 1 < a.size()
		if a[i] == "--worship-log":
			worship_log = true
		elif a[i] == "--tornado-trace":
			tornado_log = true
		elif a[i] == "--portrait-box-log":
			portrait_log = true
		elif a[i] == "--keep-alive" and has_val:
			var k := a[i + 1].split(",")
			keep_alive.append([int(k[0]), int(k[1]) if k.size() > 1 else Person.M_PERSON_MEDICINE_MAN])
		elif a[i] == "--teleport-person" and has_val:
			var t := a[i + 1].split(",")
			if t.size() >= 5:
				pending.append({"name": "__audit_teleport", "who": int(t[0]), "sub": int(t[1]),
					"x": int(t[2]), "y": int(t[3]), "tick": int(t[4]), "owner": 0})
		elif a[i] == "--free-prisoner" and has_val:
			var fp := a[i + 1].split(",")
			if fp.size() >= 2:
				pending.append({"name": "__audit_free", "who": int(fp[0]), "x": 0, "y": 0,
					"tick": int(fp[1]), "owner": 0})
		elif a[i] == "--fire-discovery" and has_val:
			var f := a[i + 1].split(",")
			if f.size() >= 3:
				pending.append({"name": "__audit_firedisc", "x": int(f[0]), "y": int(f[1]),
					"tick": int(f[2]), "tribe": int(f[3]) if f.size() > 3 else 0, "owner": 0})


func active() -> bool:
	return not keep_alive.is_empty()


# Once per sim turn (Main._sim_turn).
func sim_turn(main) -> void:
	if keep_alive.is_empty() or main.people == null:
		return
	for p in main.people.list:
		if bool(p.get("dead", false)):
			continue
		var mh := int(p.get("max_health", 0))
		if mh <= 0 or int(p.get("health", 0)) >= mh:
			continue
		for ka in keep_alive:
			if int(p.get("owner", -2)) == int(ka[0]) \
					and (int(ka[1]) < 0 or int(p.get("subtype", -1)) == int(ka[1])):
				if int(p.get("health", 0)) > 0:
					p["health"] = mh
					keep_alive_topups += 1
					if keep_alive_topups == 1 or keep_alive_topups % 50 == 0:
						print("KEEP_ALIVE owner=%d subtype=%d topups=%d tick=%d" % [
							int(p.owner), int(p.subtype), keep_alive_topups, main.sim_ticks])
				break


# A timed "__audit_*" entry came due.
func run(main, p: Dictionary) -> void:
	match String(p.name):
		"__audit_teleport":
			_teleport(main, p)
		"__audit_firedisc":
			_fire_discovery(main, p)
		"__audit_free":
			_free_prisoner(main, p)


func _teleport(main, p: Dictionary) -> void:
	var who = null
	for q in main.people.list:
		if not bool(q.get("dead", false)) and int(q.get("owner", -2)) == int(p.who) \
				and int(q.get("subtype", -1)) == int(p.sub):
			who = q
			break
	if who == null:
		print("TELEPORT_PERSON owner=%d subtype=%d: nobody alive" % [int(p.who), int(p.sub)])
		return
	var c := Vector2i(int(p.x), int(p.y))
	if not main.world.is_walkable(c.x, c.y):
		var s: Vector2i = main._nearest_walkable_cell(c.x, c.y, 24)
		if s.x >= 0:
			c = s
	var from := Vector2i(int(who.gx), int(who.gy))
	main.people.move_to(who, c.x, c.y)
	main._teleport_unit(who, c.x, c.y, [])
	print("TELEPORT_PERSON owner=%d subtype=%d (%d,%d) -> (%d,%d) tick=%d" % [
		int(p.who), int(p.sub), from.x, from.y, c.x, c.y, main.sim_ticks])


func _fire_discovery(main, p: Dictionary) -> void:
	var w = main.worship
	if w == null:
		print("FIRE_DISCOVERY no worship system")
		return
	var c := Vector2i(int(p.x), int(p.y))
	var best = null
	var bd := 1 << 30
	for t in w.triggers:
		var tc: Vector2i = t["cell"]
		var d := absi(PopWorld.wrap_delta(tc.x, c.x)) + absi(PopWorld.wrap_delta(tc.y, c.y))
		if d < bd:
			bd = d
			best = t
	if best == null or bd > 12:
		print("FIRE_DISCOVERY no trigger within 12 cells of (%d,%d)" % [c.x, c.y])
		return
	best["ext_fire"] = true
	best["ext_leader"] = int(p.get("tribe", 0))
	print("FIRE_DISCOVERY trigger id=%s type=%d at (%d,%d) dist=%d tick=%d" % [
		str(best.get("id", "?")), int(best["type"]), int(best["cell"].x),
		int(best["cell"].y), bd, main.sim_ticks])


func _free_prisoner(main, p: Dictionary) -> void:
	for q in main.people.list:
		if int(q.get("owner", -2)) == int(p.who) and int(q.get("subtype", -1)) == Person.M_PERSON_MEDICINE_MAN \
				and q.has("prison") and main.prison_sim != null:
			main.prison_sim._release(q)
			print("FREE_PRISONER owner=%d at (%d,%d) tick=%d" % [int(p.who), int(q.gx), int(q.gy), main.sim_ticks])
			return
	print("FREE_PRISONER owner=%d: no imprisoned shaman" % int(p.who))
