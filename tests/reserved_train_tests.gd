extends RefCounted
#
# `+0x76 & 0x800`, "reserved for training" (ai_worship_residue.md 7): set by
# the TRAIN (0x4c85ce) and BUILD_VEHICLE (0x4c9a71) executors on the people they
# park, and by command 8's first step into a trainer (0x4347b8); cleared by
# EVERY state entry (0x4d282a). Ours never parks, so the clears happen where
# the engine's state entries do: a command start (Main._order_unit), the
# restore of a parked party (AIVehicleTasks.restore_all, TRAIN's end). Without
# them level 12's red ended with 56 of 56 braves reserved, every AI gather
# (`+0x76 & 0x804`) passed them all by and the boat house went unstaffed.

const Main_SRC := "res://Main.gd"
const Person := preload("res://sim/Person.gd")
const AIVehicleTasks := preload("res://sim/AIVehicleTasks.gd")
const GameAISim := preload("res://sim/GameAISim.gd")


func _body(src: String, head: String) -> String:
	var i := src.find(head)
	if i < 0:
		return ""
	var j := src.find("\nfunc ", i + 10)
	return src.substr(i, j - i)


func run(t) -> void:
	var src := FileAccess.get_file_as_string(Main_SRC)
	var ou := _body(src, "func _order_unit(")
	t.check(ou.find("u.erase(Person.RESERVED_TRAIN)") >= 0,
		"a command start clears the reservation (the state entry's prologue)")
	for head in ["func _order_into_building(", "func _ai_order_persons_into(",
			"func _ai_order_person_into("]:
		var b := _body(src, head)
		var o := b.find("_order_unit(u")
		var r := b.find("u[Person.RESERVED_TRAIN] = true")
		t.check(o >= 0 and r > o, "%s: command 8 into a trainer sets it AFTER the start's clear" % head)
	# A vehicle task's party restored: the parked men's states re-entered.
	var p := {"subtype": 2, Person.RESERVED_TRAIN: true}
	var task := {"party": [p]}
	var ai := GameAISim.new()
	AIVehicleTasks.restore_all(ai, 1, task)
	t.check(not p.has(Person.RESERVED_TRAIN), "task 16's restore clears the mark")
	# TRAIN's end: the unsent are restored; a man walking into the trainer keeps it.
	var a := {"subtype": 2, Person.RESERVED_TRAIN: true}
	var b2 := {"subtype": 2, Person.RESERVED_TRAIN: true, "to_hut": 7}
	ai._train_party_restored({"party": [a, b2]})
	t.check(not a.has(Person.RESERVED_TRAIN), "TRAIN's end: an unsent brave is free again")
	t.check(bool(b2.get(Person.RESERVED_TRAIN, false)), "...one sent into the trainer stays reserved")
