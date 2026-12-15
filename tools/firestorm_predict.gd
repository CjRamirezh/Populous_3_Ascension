extends SceneTree
# Firestorm kill prediction (WP07-01, docs/engine/spells.md "How many a
# Firestorm kills"). N enemy braves stand in a k x k block centred on the
# target cell of a Firestorm cast by tribe 0, on flat ground with no
# buildings. Two numbers per layout, each averaged over many RNG seeds:
#
#   STATIC  the decoded rules with every victim pinned to his cell: 54 meteors
#           (Spells.firestorm_step), each a 3-turn shockwave over rings
#           0..2, 0..4, 0..5 of MWSEARCH (Idle.walk, the oracle-held walker,
#           repeated cells counted twice), 50 a visit (BLAST_DAMAGE_PERSON),
#           against the spawn health roll (People.spawn, 75..100% of 1000).
#   SIM     the same cast through the real modules — Spells, Shockwave (the
#           stun + knock), Tornado (the flight and landing), People (the
#           64-turn stunned run) — so victims are thrown and run.
#
#   godot --headless --path . --script res://tools/firestorm_predict.gd [trials]

const Spells := preload("res://sim/Spells.gd")
const People := preload("res://sim/People.gd")
const Person := preload("res://sim/Person.gd")
const Shockwave := preload("res://sim/Shockwave.gd")
const Tornado := preload("res://sim/Tornado.gd")
const Idle := preload("res://sim/Idle.gd")
const PopWorld := preload("res://sim/World.gd")

const T := 60          # target cell


func _flat():
	var w := PopWorld.new()
	for i in range(PopWorld.CELLS):
		w.alt[i] = 400
	return w


func _block(k: int, n: int) -> Array:
	var cells: Array = []
	var h := (k - 1) / 2
	for i in range(n):
		var c := i % (k * k)
		cells.append(Vector2i(T - h + c % k, T - h + c / k))
	return cells


func _static(k: int, n: int, seed: int) -> Array:
	var w = _flat()
	var ppl = People.new()
	ppl._world = w
	ppl.seed = seed ^ 0x5a5a
	var cells := _block(k, n)
	var hp: Array = []
	for c in cells:
		hp.append(int(ppl.spawn(Person.M_PERSON_BRAVE, 1, c.x, c.y)["health"]))
	var sp = Spells.new()
	sp.seed = seed
	var e := {"life": 220, "sub": 0, "ux": T * 512 + 256, "uy": T * 512 + 256, "done": false}
	var rings := [Idle.walk(0, 2, 0), Idle.walk(0, 4, 0), Idle.walk(0, 5, 0)]
	var meteors := 0
	var died_at := 0
	while not bool(e["done"]):
		var m: Dictionary = Spells.firestorm_step(e, Callable(sp, "rand"),
			func(_x: int, _y: int) -> int: return 800)
		if m.is_empty():
			continue
		meteors += 1
		var mc := Vector2i((int(m["x"]) >> 9) & 127, (int(m["y"]) >> 9) & 127)
		for ring in rings:
			for d in ring:
				var c := Vector2i(PopWorld.wrapc(mc.x + d.x), PopWorld.wrapc(mc.y + d.y))
				for i in range(cells.size()):
					if cells[i] == c and int(hp[i]) > 0:
						hp[i] = int(hp[i]) - 50
						if int(hp[i]) <= 0:
							died_at += meteors
	var dead := 0
	for i in range(hp.size()):
		if int(hp[i]) <= 0:
			dead += 1
	return [dead, meteors, float(died_at) / maxf(1.0, float(dead))]


func _sim(k: int, n: int, seed: int) -> Array:
	var w = _flat()
	var ppl = People.new()
	ppl._world = w
	ppl.seed = seed ^ 0x5a5a
	var tor = Tornado.new()
	tor.world = w
	tor.people = ppl
	var sw = Shockwave.new()
	sw.world = w
	sw.people = ppl
	sw.tornado = tor
	sw.rand = func() -> int: return ppl.rand()
	var sp = Spells.new()
	sp.seed = seed
	var victims: Array = []
	for c in _block(k, n):
		victims.append(ppl.spawn(Person.M_PERSON_BRAVE, 1, c.x, c.y))
	sp.cast(w, "firestorm", T, T, -1, -1, 0)
	var stunned := {}     # by index: a dict key hashes by CONTENT (CLAUDE.md)
	for t in range(300):
		sp.turn(w)
		for nn in sp.notices:
			if String(nn["kind"]) == "meteor_shock":
				sw.spawn(int(nn["x"]), int(nn["y"]), int(nn["owner"]), true, true)
		sp.notices.clear()
		sp.fx.clear()
		sw.turn()
		tor.turn()
		ppl.turn(w)
		for i in range(victims.size()):
			if int(victims[i]["state"]) == Person.STATE_STUNNED:
				stunned[i] = true
	var dead := 0
	var hurt := 0
	var dist := 0.0
	for v in victims:
		if bool(v.get("dead", false)) or int(v.get("health", 1)) <= 0:
			dead += 1
		else:
			if int(v["health"]) < int(v.get("max_health", 1000)):
				hurt += 1
			dist += Vector2(float(int(v["gx"]) - T), float(int(v["gy"]) - T)).length()
	return [dead, hurt, stunned.size(), dist / maxf(1.0, float(victims.size() - dead))]


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var trials := int(args[0]) if args.size() > 0 else 20
	print("FIRESTORM_PREDICT trials=%d (flat ground, no buildings, braves of tribe 1, cast by 0)" % trials)
	for lay in [[1, 10], [3, 9], [3, 27], [5, 25], [5, 50], [7, 49], [9, 81]]:
		var k: int = lay[0]
		var n: int = lay[1]
		var s_dead := 0.0
		var d_dead := 0.0
		var d_hurt := 0.0
		var d_stun := 0.0
		var s_when := 0.0
		var d_dist := 0.0
		for i in range(trials):
			var seed := 0x1000193 * (i + 1) + k * 7919 + n
			var st := _static(k, n, seed)
			s_dead += float(st[0])
			s_when += float(st[2])
			var r := _sim(k, n, seed)
			d_dead += float(r[0])
			d_hurt += float(r[1])
			d_stun += float(r[2])
			d_dist += float(r[3])
		print("FIRESTORM_PREDICT k=%d N=%d  static_dead=%.2f (%.0f%%)  sim_dead=%.2f (%.0f%%)  sim_hurt_alive=%.2f  sim_stunned=%.2f  static_dies_at_meteor=%.1f  sim_survivor_dist=%.1f cells"
			% [k, n, s_dead / trials, 100.0 * s_dead / trials / n, d_dead / trials,
			100.0 * d_dead / trials / n, d_hurt / trials, d_stun / trials,
			s_when / trials, d_dist / trials])
	quit()
