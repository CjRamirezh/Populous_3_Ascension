extends RefCounted
#
# FROST — the Blizzard's half-rate gate (OURS, an ASCENSION rule; sim/BlizzardSpell.gd).
#
# A building (or a construction plan, or a member of its crew) inside a
# Blizzard carries a `frost` countdown in its own record. While it is above
# zero, every countdown that record owns runs at HALF RATE: each counter asks
# `Frost.step(record, key)` at the moment it would advance, and a frozen record
# answers yes only on every SECOND ask. The alternation lives in the record
# itself (a toggle per counter, `frz_<key>`), so it is deterministic, saved
# with the record, and independent of which turns the counter happens to run
# on (a hut's breeding runs one turn in four, an upgrade one in eight: a gate
# on the turn number's parity would hit those always or never).
#
# Nothing in the original sets `frost`, so on a Faithful game every call is one
# Dictionary lookup that answers yes. The toggles are erased when the frost
# runs out (BlizzardSpell._thaw), so a thawed record is exactly as it was.
#
# Callers (each the moment its counter advances):
#   sim/Buildings.gd  _produce_turn  "sprog"    the hut's breeding accumulator
#                     _upgrade_turn  "upgrade"  the hut upgrade accumulator
#                     _repairs_turn  "repair"   a boat/balloon hut's repair think
#   sim/Mana.gd       pay_trainers / top_up_trainers  "train"  a trainer's paid
#                     share (the mana diverted into a batch IS its countdown;
#                     the share it skips stays with the tribe)
#   sim/Construction.gd _haul_tick   "haul"     a crew member's job countdown
#                     (the chop stroke, the hammer, the waits) while his plan is
#                     frozen: wood comes in half as fast — construction and
#                     repair-shell progress alike

const KEYS := ["frz_sprog", "frz_upgrade", "frz_repair", "frz_train", "frz_haul"]


static func frozen(r: Dictionary) -> bool:
	return int(r.get("frost", 0)) > 0


# True when the counter keyed `key` may advance this time. Unfrozen: always.
# Frozen: false, true, false, true, ... per ask.
static func step(r: Dictionary, key: String) -> bool:
	if int(r.get("frost", 0)) <= 0:
		return true
	var k := "frz_" + key
	var t := int(r.get(k, 0)) ^ 1
	r[k] = t
	return t == 0


# The frost gone: drop the countdown and every toggle.
static func thaw(r: Dictionary) -> void:
	r.erase("frost")
	for k in KEYS:
		r.erase(k)
