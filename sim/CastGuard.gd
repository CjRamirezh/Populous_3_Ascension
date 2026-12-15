extends RefCounted
#
# THE CASTER'S INVULNERABILITY (OURS, Ascension custom spells) — shared by
# Sacrifice (sim/SacrificeSpell.gd) and Shockwave (sim/ShockwaveSpell.gd).
#
# `guard` marks a shaman with `sac_guard`, which People.damage (every damage
# path, melee and falls that ignore a shield included), People._die_bit (the
# fire / area kill bit) and People.drowns all honour, and with the ordinary
# Magical Shield bit (FLAG3_SHIELDED) so the paths that already respect a shield
# (the Blast's shockwave and knock, the tornado and hurricane, lightning,
# hypnotism) leave her alone too. `release` lifts both. The key keeps its
# original name: People reads it by that name.
#
# One guard at a time per shaman: the spells refuse a cast while another
# guarding spell is running (Main), because the saved "had a shield" bit is a
# single slot.

const Person = preload("res://sim/Person.gd")


static func guard(sh: Dictionary) -> void:
	sh["sac_guard"] = true
	sh["sac_had_shield"] = (int(sh.get("flags3", 0)) & Person.FLAG3_SHIELDED) != 0
	sh["flags3"] = int(sh.get("flags3", 0)) | Person.FLAG3_SHIELDED


static func release(sh: Dictionary) -> void:
	if not bool(sh.get("sac_guard", false)):
		return
	sh.erase("sac_guard")
	if not bool(sh.get("sac_had_shield", false)):
		sh["flags3"] = int(sh.get("flags3", 0)) & ~Person.FLAG3_SHIELDED
	sh.erase("sac_had_shield")
