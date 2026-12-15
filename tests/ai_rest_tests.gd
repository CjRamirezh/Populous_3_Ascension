extends RefCounted
#
# The computer player's "rest of the update" (docs/formats/ai-computer-player.md
# R.1..R.10a): the pure cores in sim/AICores.gd held case for case to the
# oracle fixtures, then the behaviours wired into sim/GameAISim.gd. Bodies here;
# run_tests.gd's test_ai_rest hands itself in as `t`.

const Cores = preload("res://sim/AICores.gd")


func run(t) -> void:
	print("\n[ai rest of the update]")
	_validate_oracle(t)
	_validate_sim(t)
	_player_turn_order(t)
	preload("res://tests/ai_rest_spells.gd").new().run(t)
	preload("res://tests/ai_rest_commands.gd").new().run(t)


# --- R.1 the task validator ---------------------------------------------------
func _validate_oracle(t) -> void:
	var doc: Dictionary = t._oracle("ai_task_validate")
	if doc.is_empty():
		return
	var bad: Array = []
	for k in doc["cases"]:
		var kinds := {}
		for pr in k[1]:
			kinds[int(pr[0])] = String(pr[1])
		var got: Array = Cores.validate_core(int(k[0]) != 0, kinds, k[2])
		var want: Array = k[3]
		for i in range(10):
			var g: Array = got[i]
			var w: Array = want[i]
			if int(g[0]) != int(w[0]) or int(g[1]) != int(w[1]) or int(g[2]) != int(w[2]):
				bad.append([str(k[2][i]), w, g])
				break
	t._oracle_verdict("ai_task_validate", doc, bad)


# --- R.1 the whole per-player update, FUN_004615f0 -----------------------------
# `GameAISim.player_turn` calls its steps in the engine's order and on the
# engine's phases: each step logs the engine callee it stands for, and the
# sequence must equal the oracle's stubbed call log case for case. A bare sim
# (no world, no people) makes every step a no-op past its own gate.
func _player_turn_order(t) -> void:
	var doc: Dictionary = t._oracle("ai_player_turn_order")
	if doc.is_empty():
		return
	const GameAISim := preload("res://sim/GameAISim.gd")
	var sim = GameAISim.new()
	var bad: Array = []
	for k in doc["cases"]:
		var tribe := int(k[0])
		var turn := int(k[1])
		sim.tasks.clear()
		sim.base_latch.clear()
		sim.fire_latch.clear()
		if int(k[2]) != 0:
			sim.base_latch[tribe] = Vector2i(10, 10)
		if int(k[4]) != 0:
			sim.fire_latch[tribe] = {"victim": Vector2i(20, 20), "shot": Vector2i(22, 20)}
		sim.pt_force_sea = int(k[3])
		sim.pt_trace = []
		var ran := [false]
		sim.player_turn(tribe, turn, func() -> void: ran[0] = true)
		var got: Array = []
		for va in sim.pt_trace:
			got.append("0x%x" % int(va))
		var want: Array = k[5]
		if got != want or not ran[0]:
			bad.append([tribe, turn, k[2], k[3], k[4], want, got])
	t._oracle_verdict("ai_player_turn_order", doc, bad)
	t.eq(GameAISim.task_step_due(1, 50), false, "R.1: no task step on tribe 1's ratchet turn 50")
	t.eq(GameAISim.task_step_due(1, 51), true, "...but one on turn 51")


# The validator wired into the sim: a POPULATE_DT task whose tower is gone ends
# via the ABANDON path (validator_ended), not by the executor's own check; a
# live one is left alone; DEFEND_BASE's found intruder and ATTACK's target are
# zeroed rather than abandoning.
func _validate_sim(t) -> void:
	const LevelObjects := preload("res://sim/LevelObjects.gd")
	var g: Dictionary = t._dt_world(LevelObjects.BUILD_DRUM_TOWER, 1)
	var sim = g["sim"]
	sim.allocate_task_at(1, 0, 7, {"building": 1, "subtype": 0, "want_a": 0, "want_b": 0})
	sim.tick_tasks(1)
	t.eq(sim.validator_ended, 0, "a live tower: the validator leaves the task alone")
	t.eq(sim.outstanding_tasks(1), 1, "...and it is still running")
	g["buildings"].unregister(1)
	sim.tick_tasks(1)
	t.eq(sim.validator_abandons, 1, "tower destroyed: the validator marks the task abandoned")
	t.eq(sim.validator_ended, 1, "...and the executor's prologue frees it (bit 1 path)")
	t.eq(sim.outstanding_tasks(1), 0, "...the slot is free")
	# DEFEND_BASE: the dead intruder is cleared, the task is NOT abandoned.
	var g2: Dictionary = t._dt_world(LevelObjects.BUILD_DRUM_TOWER, 1)
	var s2 = g2["sim"]
	var intruder: Dictionary = g2["people"].list[0]
	s2.allocate_task_at(1, 0, 9, {"tribe_i": 0, "kind": 0, "radius": 7, "pos": 0,
		"found_ref": intruder, "state": 3})
	intruder["dead"] = true
	s2.validate_tasks(1)
	t.check(s2.tasks[1][0].get("found_ref", 1) == null, "DEFEND_BASE: the dead found intruder is zeroed")
	t.check(not bool(s2.tasks[1][0].get("abort", false)), "...and the task is not abandoned")
	# ATTACK: the target is zeroed instead of abandoning.
	var s3 = t._dt_world(LevelObjects.BUILD_DRUM_TOWER, 1)["sim"]
	var tgt: Dictionary = {"dead": true, "gx": 1, "gy": 1}
	s3.allocate_task_at(1, 0, 20, {"target_ref": tgt, "state": 0x11, "party": []})
	s3.validate_tasks(1)
	t.check(s3.tasks[1][0].get("target_ref", 1) == null, "ATTACK: the dead target is zeroed")
	t.check(not bool(s3.tasks[1][0].get("abort", false)), "...not abandoned")
	# SPELL_ATTACK with no shaman is abandoned.
	var s4 = t._dt_world(LevelObjects.BUILD_DRUM_TOWER, 2)["sim"]
	s4.allocate_task_at(2, 0, 0xe, {"spell": 2, "marker": 0, "party": []})
	s4.validate_tasks(2)
	t.check(bool(s4.tasks[2][0].get("abort", false)), "SPELL_ATTACK with no shaman: abandoned")
