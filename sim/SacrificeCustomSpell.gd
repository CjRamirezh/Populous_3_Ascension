extends RefCounted
#
# Sacrifice's entry on the Ascension edition's second spell page (the custom-
# spell registry, sim/CustomSpells.gd). OURS. Listed in CustomSpells.MODULES;
# CustomSpells.load_modules() calls register() once. The design, the numbers and
# the rules are sim/SacrificeSpell.gd; the look is render/SacrificeVfx.gd.
#
# Cost, charges and recharge sit among the others: dearer than the Meteor
# (600k, one charge held, 2.5 minutes a charge) because it costs the caster her
# shaman and her people, so it is held singly and returns slowly: 3 minutes a
# charge, one charge, none at level start.

const SacrificeSpell = preload("res://sim/SacrificeSpell.gd")


static func register() -> void:
	var CustomSpells = load("res://sim/CustomSpells.gd")
	CustomSpells.register({
		"id": SacrificeSpell.NAME,
		"name": "Sacrifice",
		"icon": "res://ascension/spell_icons/sacrifice.png",   # tools/ascension/draw_spell_icons.py
		"cost": SacrificeSpell.COST,
		"charges": 0,                   # none at level start: it must be earned
		"cap": 1,                       # one held at a time
		"recharge_turns": 2160,         # 3 minutes of game turns per charge
		"slot": 3,                      # the first grid row's second cell, after Thunderstorm
		"desc": "Your people give their lives to feed your shaman. They die, she rises and bursts: a blast that grows with every follower sacrificed. She dies with them and must be reborn.",
		"range": 0,                     # cast on herself: no reach ring, any click snaps to her
		"target": "ground",
		"cursor": "res://ascension/spell_cursors/sacrifice.png",
	}, func(ctx: Dictionary) -> bool:
		return bool(ctx.main.cast_custom(SacrificeSpell.NAME, int(ctx.gx), int(ctx.gy))))
