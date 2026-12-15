extends RefCounted
#
# A walker drawn on his STAND pose while he slides along (2026-10-25 report:
# enemy braves "moving but without any walking animation, then it kicked in").
# Two causes, both ours (docs/engine/decodes/walk_pose_slide.md):
#   1. a re-issued walk released the engine walker for one tick, the cell
#      glide drew that tick as "not moving" and switched the sprite to its
#      stand bank - re-ordered every turn (an attack chase), it never left it;
#   2. Idle.release cleared a build crew walker's "run" pose when he left his
#      standing slot, so he walked to his site on the stand bank.
# run_tests.gd's test_anim_slide hands itself in as `t`.

const IdleSim = preload("res://sim/Idle.gd")
const MainScript = preload("res://Main.gd")


func run(t) -> void:
	print("\n[walk pose slide]")
	_idle_release_keeps_mover_pose(t)
	_step_decided_after_step_order(t)


# Cause 2: the slot release (FUN_004d47d0) writes no animation, so a pose a
# free walker's mover set survives it; state 19's own poses are still cleared.
func _idle_release_keeps_mover_pose(t) -> void:
	var idle = IdleSim.new()
	for pose in ["run", "stand"]:
		var crew := {"thing": 1, "fanim": pose, "wc_free": true,
			"stand": {"sub": 2, "has": false}}
		idle.release(crew)
		t.check(not crew.has("stand") and String(crew["fanim"]) == pose,
			"slot release keeps a free walker's '%s' pose (got '%s')" % [pose, crew["fanim"]])
	for pose in ["run", "stand", "fidget", "pray"]:
		var p := {"thing": 2, "fanim": pose, "stand": {"sub": 2, "has": false}}
		idle.release(p)
		t.check(String(p["fanim"]) == "",
			"slot release clears state 19's own '%s' pose" % pose)
	var other := {"thing": 3, "fanim": "work", "stand": {"sub": 2, "has": false}}
	idle.release(other)
	t.check(String(other["fanim"]) == "work", "slot release leaves a pose it never set")


# Cause 1: the cell glide defers the walk/stand choice to after _step_order for
# exactly the person it hands to _step_order this tick.
func _step_decided_after_step_order(t) -> void:
	var d := 0.05
	var o := {"ordered": true, "pause": 0.0}
	t.check(MainScript._steps_this_tick(o, false, d), "ordered, pause spent: decided after the step")
	o["pause"] = 0.04
	t.check(MainScript._steps_this_tick(o, false, d), "pause running out this tick: deferred too")
	o["pause"] = 0.5
	t.check(not MainScript._steps_this_tick(o, false, d), "still pausing: stands now")
	o["pause"] = 0.0
	t.check(not MainScript._steps_this_tick(o, true, d), "mid-glide: the glide's own walk bank")
	t.check(not MainScript._steps_this_tick({"ordered": false, "pause": 0.0}, false, d),
		"not ordered: a stander stands")
	t.check(not MainScript._steps_this_tick({"ordered": true, "pause": 0.0,
		"fixed_dir": Vector2i(1, 0)}, false, d), "--walk verifier: its own branch")
