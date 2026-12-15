extends RefCounted
#
# The Hurricane's entry on the Ascension edition's second spell page — the
# custom-spell registry sim/CustomSpells.gd (branch spell-page). OURS.
#
# NOT LOADED until that registry lands: list this script in
# CustomSpells.MODULES (`preload("res://sim/HurricaneCustomSpell.gd")`) and
# CustomSpells.load_modules() calls register() below. Nothing else references
# this file, so on a branch without the registry it is never parsed.

const HurricaneSpell = preload("res://sim/HurricaneSpell.gd")


static func register() -> void:
	var CustomSpells = load("res://sim/CustomSpells.gd")
	CustomSpells.register({
		"id": HurricaneSpell.NAME,
		"name": "Hurricane",
		"icon": "res://ascension/spell_icons/hurricane.png",
		"cost": HurricaneSpell.COST,
		"charges": 1,
		"cap": 2,
		"recharge_turns": 480,          # 40 s of game turns per new charge
		"slot": 1,                      # the second top cell (Meteor takes the first)
		"desc": "A great storm: winds hurl people and tear down huts.",
		"range": HurricaneSpell.RANGE_UNITS,
		"target": "any",
		"cursor": "res://ascension/spell_cursors/hurricane.png",
	}, func(ctx: Dictionary) -> bool:
		# The shaman, reach and Ascension-rules gate all live in the cast.
		return bool(ctx.main.cast_custom(HurricaneSpell.NAME, int(ctx.gx), int(ctx.gy))))
