extends RefCounted
#
# A build crew member who takes an attack is not walked by his job meanwhile
# (docs/engine/decodes/crew_attack_suspend.md). The scan's 0x15 goes into the
# special slot +0x9b and runs ahead of command 6, whose handler is the only way
# into the job table; when it ends, the queue advance re-starts command 6 with
# the job-changed bit. Ours kept running the job, so the job pulled him back to
# the site every turn while Combat re-ordered him at his man: a route plan per
# crew member per turn, and an approach that never closed.
# run_tests.gd's test_crew_attack hands itself in as `t`.

const Buildings = preload("res://sim/Buildings.gd")
const Construction = preload("res://sim/Construction.gd")
const Constants = preload("res://sim/GameConstants.gd")


func run(t) -> void:
	print("\n[crew attack suspends the job]")
	var c = Constants.new()
	c.load_file()
	var b = Buildings.new(c)
	var con = Construction.new(c, b.types)
	if not con.has_data() or not b.has_data():
		t.check(false, "building data needed")
		return
	var w = t._spell_flat_world(400)
	var id: int = con.place(1, 64, 64, 0, 0, b, "obj145")
	var p: Dictionary = con.get_plan(id)
	p["building"] = 1                        # shell up: job 2 hammers
	var d: Vector2i = con.delivery_cell(p, {})
	var m := {"id": 9, "owner": 0, "gx": d.x, "gy": d.y, "health": 100,
		"subtype": 2, "jt": 0}
	con.join(id, m)
	m["rejob"] = true
	# Drive the real dispatcher until he is mid-stroke, walking him wherever
	# the job sends him (Main's half).
	var guard := 0
	while not (int(m.get("job", -1)) == Construction.JOB_IDLE
			and bool(m.get("hammering", false))) and guard < 400:
		con.events.clear()
		con._work(w, null, p)
		var tg = m.get("job_target", null)
		if tg is Vector2i:
			m["gx"] = tg.x
			m["gy"] = tg.y
		guard += 1
	t.check(bool(m.get("hammering", false)), "setup: the crew member is hammering (%d turns)" % guard)

	for key in ["attack", "atk", "batk"]:
		con.events.clear()
		if key == "attack":
			m["attack"] = {"thing": 77, "gx": d.x + 4, "gy": d.y}
		else:
			m[key] = {"sub": 0}
		var step0 := int(m.get("job_step", 0))
		var tgt0 = m.get("job_target", null)
		var jt0 := int(m.get("jt", 0))
		var ended := 0
		var other := 0
		for k in range(40):
			con._work(w, null, p)
		for e in con.events:
			if String(e.kind) == "hammer_done":
				ended += 1
			elif String(e.kind) != "":
				other += 1
		t.check(ended <= 1 and not bool(m.get("hammering", false)),
			"%s held: the stroke ends once (%d) and he stops hammering" % [key, ended])
		t.check(other == 0, "%s held: 40 turns of the job raise no walk, job or sound (%d events)"
			% [key, other])
		t.check(int(m.get("job_step", 0)) == step0 and m.get("job_target", null) == tgt0,
			"%s held: the job machine does not advance" % key)
		t.check(int(m.get("jt", 0)) == jt0 + 40, "%s held: his own turn counter +0x2e still ticks" % key)
		t.check(bool(m.get("job_held", false)), "%s held: marked held" % key)
		# The attack ends: the queue advance re-starts command 6 (0x43677b ->
		# FUN_00432df0: +0x0c |= 0x40000000, +0xa8 = 0), i.e. the job re-enters.
		if key == "attack":
			m["attack"] = null
		else:
			m.erase(key)
		con.events.clear()
		con._work(w, null, p)
		t.check(not m.has("job_held"), "%s over: the hold is lifted" % key)
		var sent := 0
		for e in con.events:
			if String(e.kind) == "job":
				sent += 1
		# Re-entry picks a fresh place to stand (step 0x17's entry walk, one
		# "job" event) — the job-changed bit, not a resume mid-stroke.
		t.check(not bool(m.get("rejob", false)) and sent == 1,
			"%s over: the job re-enters from its entry (%d entry walk)" % [key, sent])
		# back to hammering for the next variant
		guard = 0
		while not bool(m.get("hammering", false)) and guard < 400:
			con.events.clear()
			con._work(w, null, p)
			var tg2 = m.get("job_target", null)
			if tg2 is Vector2i:
				m["gx"] = tg2.x
				m["gy"] = tg2.y
			guard += 1
