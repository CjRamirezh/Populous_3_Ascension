extends RefCounted
#
# L21 (2026-11): the computer player's PUT_PERSON_IN_DT orders (command 8) were
# sent to braves sitting INDOORS in their huts. FUN_0043d510 keeps a lodger for
# command 8 only when the target is the building he is in, and ejects him for
# every other case (docs/engine/decodes/attack_states.md section 2), so the
# order must bring him out first. Without it four braves stood on their hut
# cell for 265+ ticks and the balloon yard never filled.
# Held to the decode: the rule's two halves in Main._ai_order_person_into
# (source scan - Main cannot be built headless) and the Buildings eject the
# rule relies on.

const Main_SRC := "res://Main.gd"


func run(t) -> void:
	var src := FileAccess.get_file_as_string(Main_SRC)
	var i := src.find("func _ai_order_person_into(")
	t.check(i >= 0, "_ai_order_person_into exists")
	var j := src.find("\nfunc ", i + 10)
	var body := src.substr(i, j - i)
	t.check(body.find("lodger_building(u)") >= 0, "the order looks up the building the man is in")
	t.check(body.find("lb != bid") >= 0, "...and keeps him in only when it IS the target (command 8, own building)")
	t.check(body.find("eject_person(lb, u)") >= 0 and body.find("_ai_eject_from_building(lb, u)") >= 0,
		"...otherwise ejects him through the engine's eject (FUN_00407490) before the walk")
	# The eject must come BEFORE the walk is ordered.
	t.check(body.find("eject_person(lb, u)") < body.find("_order_unit(u"),
		"the eject precedes the order")
