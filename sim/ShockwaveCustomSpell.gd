extends RefCounted
#
# Shockwave's entry on the Ascension edition's second spell page (the custom-
# spell registry, sim/CustomSpells.gd). OURS. Listed in CustomSpells.MODULES;
# CustomSpells.load_modules() calls register() once. The design, the numbers and
# the rules are sim/ShockwaveSpell.gd; the look is render/ShockwaveVfx.gd.
#
# Balance. It is an ESCAPE tool, so it is the cheapest of the custom spells and
# the most frequent: half a Hurricane's price (250k against 500k), two charges
# held at the start and three sockets, and a charge every 20 seconds (240 game
# turns), against the Hurricane's and Thunderstorm's 40 and Sacrifice's 180.

const ShockwaveSpell = preload("res://sim/ShockwaveSpell.gd")


static func register() -> void:
	var CustomSpells = load("res://sim/CustomSpells.gd")
	CustomSpells.register({
		"id": ShockwaveSpell.NAME,
		"name": "Shockwave",
		"icon": "res://ascension/spell_icons/shockwave.png",   # tools/ascension/draw_spell_icons.py
		"cost": ShockwaveSpell.COST,
		"charges": 2,                   # a charge in hand at level start
		"cap": 3,
		"recharge_turns": 240,          # 20 s of game turns per new charge
		"slot": 4,                      # the first grid row's third cell, after Sacrifice
		"desc": "Your shaman rises and slams her staff into the ground: a wave throws everyone around her, friend and foe, away from her and hurts her enemies a little. She cannot be hurt while she casts. Use it to break out.",
		"range": 0,                     # cast on herself: no reach ring, any click snaps to her
		"target": "ground",
		"cursor": "res://ascension/spell_cursors/shockwave.png",
	}, func(ctx: Dictionary) -> bool:
		return bool(ctx.main.cast_custom(ShockwaveSpell.NAME, int(ctx.gx), int(ctx.gy))))
