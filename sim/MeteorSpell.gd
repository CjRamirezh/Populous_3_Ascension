extends RefCounted
#
# The Meteor's entry in the Ascension custom-spell registry (sim/CustomSpells.gd,
# the second spell page). OURS. List this script in CustomSpells.MODULES and
# CustomSpells.load_modules() calls register() once at startup.
#
# The registry spends one CHARGE per cast (its own charge model); the handler
# is Main.cast_custom, which refuses outside Ascension rules, without a shaman
# or out of range — a refusal spends nothing. The design and every number are
# in sim/MeteorStrike.gd; the look is render/MeteorVfx.gd.

const MeteorStrike = preload("res://sim/MeteorStrike.gd")

const ID := "meteor"
const ICON := "res://ascension/spell_icons/meteor.png"   # tools/ascension/draw_spell_icons.py
const CHARGES := 0                 # none at level start: it must be earned
const CAP := 1                     # one held at a time
const RECHARGE_TURNS := 1800       # 2.5 minutes of game turns per charge


static func entry() -> Dictionary:
	return {
		"id": ID,
		"name": "Meteor",
		"icon": ICON,
		"cost": MeteorStrike.COST,
		"charges": CHARGES,
		"cap": CAP,
		"recharge_turns": RECHARGE_TURNS,
		"slot": 0,
		"desc": "Darkens the sky and calls down a meteor: a burning crater, a blast that flattens huts, fires all around.",
		"range": MeteorStrike.RANGE_UNITS,
		"target": "building",
		"cursor": "res://ascension/spell_cursors/meteor.png",
	}


static func register() -> void:
	# Loaded, not preloaded: this file must parse on a branch without the
	# registry (nothing calls register() there).
	var cs = load("res://sim/CustomSpells.gd")
	if cs == null:
		return
	cs.register(entry(), func(ctx: Dictionary) -> bool:
		return bool(ctx.main.cast_custom(ID, int(ctx.gx), int(ctx.gy))))
