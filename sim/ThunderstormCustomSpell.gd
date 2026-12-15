extends RefCounted
#
# The Thunderstorm's entry on the Ascension edition's second spell page (the
# custom-spell registry, sim/CustomSpells.gd). OURS. Listed in
# CustomSpells.MODULES; CustomSpells.load_modules() calls register() once.
# Cost, charges and recharge are the Hurricane's (sim/HurricaneCustomSpell.gd).

const ThunderstormSpell = preload("res://sim/ThunderstormSpell.gd")


static func register() -> void:
	var CustomSpells = load("res://sim/CustomSpells.gd")
	CustomSpells.register({
		"id": ThunderstormSpell.NAME,
		"name": "Thunderstorm",
		"icon": "res://ascension/spell_icons/thunderstorm.png",   # tools/ascension/draw_spell_icons.py
		"cost": ThunderstormSpell.COST,
		"charges": 1,
		"cap": 2,
		"recharge_turns": 480,          # 40 s of game turns per new charge, as Hurricane
		"slot": 2,                      # the first grid cell, under Meteor and Hurricane
		"desc": "Dark clouds settle over the land and hurl lightning for a minute. It strikes friend and foe alike.",
		"range": ThunderstormSpell.RANGE_UNITS,
		"target": "any",
		"cursor": "res://ascension/spell_cursors/thunderstorm.png",
	}, func(ctx: Dictionary) -> bool:
		return bool(ctx.main.cast_custom(ThunderstormSpell.NAME, int(ctx.gx), int(ctx.gy))))
