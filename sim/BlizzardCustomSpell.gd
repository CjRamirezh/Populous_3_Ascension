extends RefCounted
#
# The Blizzard's entry on the Ascension edition's second spell page (the
# custom-spell registry, sim/CustomSpells.gd). OURS. Listed in
# CustomSpells.MODULES; CustomSpells.load_modules() calls register() once.
# Charges and recharge are the Hurricane's (sim/HurricaneCustomSpell.gd).

const BlizzardSpell = preload("res://sim/BlizzardSpell.gd")


static func register() -> void:
	var CustomSpells = load("res://sim/CustomSpells.gd")
	CustomSpells.register({
		"id": BlizzardSpell.NAME,
		"name": "Blizzard",
		"icon": "res://ascension/spell_icons/blizzard.png",   # tools/ascension/draw_spell_icons.py
		"cost": BlizzardSpell.COST,
		"charges": 1,
		"cap": 2,
		"recharge_turns": 480,          # 40 s of game turns per new charge, as Hurricane
		"slot": 5,                      # the second grid row's first cell, after Shockwave
		"desc": "A freezing whiteout for 25 seconds: people in it are slowed and chilled to death, buildings work at half pace. It spares no tribe.",
		"range": BlizzardSpell.RANGE_UNITS,
		"target": "any",
		"cursor": "res://ascension/spell_cursors/blizzard.png",
	}, func(ctx: Dictionary) -> bool:
		return bool(ctx.main.cast_custom(BlizzardSpell.NAME, int(ctx.gx), int(ctx.gy))))
