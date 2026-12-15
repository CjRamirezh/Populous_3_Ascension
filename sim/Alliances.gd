extends RefCounted
#
# THE ALLIANCE MATRIX — `0x009608b6`, docs/engine/decodes/alliances.md.
#
# Four bytes, one per tribe: byte `me` bit `them` set = tribe `me` treats tribe
# `them` as an ally. In single player it is the level header's dword +0x5c for
# the whole level (`0x485f71`; the only other writers, the order 0x49 and the
# lobby's teams, are network-gated), so Main loads it once per level and
# nothing else writes it. It is a RULE in rule 5's sense — it changes what the
# sim computes — and it is the original's own behaviour, so it holds in both
# editions.
#
# Class state (not per instance) because the predicate is asked from deep
# inside modules that hold no reference to the level (the target pickers, the
# angel, the fireball landing); sim/SaveGame.gd lists `masks` among its game
# STATICS so a save carries it like the original's snapshot does (+0xa0).

# Nobody allied: what every header without an alliance amounts to (the self
# bit is dead — every reader tests me == them first).
const DEFAULT := [1, 2, 4, 8]

static var masks: Array = DEFAULT.duplicate()


static func reset() -> void:
	masks = DEFAULT.duplicate()


# The header's four bytes (LevelHeader.alliances), or the level's dword.
static func set_masks(m: Array) -> void:
	masks = [0, 0, 0, 0]
	for i in range(mini(4, m.size())):
		masks[i] = int(m[i]) & 0xff


static func set_dword(d: int) -> void:
	set_masks([d & 0xff, (d >> 8) & 0xff, (d >> 16) & 0xff, (d >> 24) & 0xff])


# The inline macro every reader compiles (alliances.md §1): an owner outside
# 0..3 — the engine's 0xff, our -1 — is everybody's ally, a tribe is its own,
# else the bit. `me` is the ROW: the tribe doing the asking.
static func allied(me: int, them: int) -> bool:
	if me < 0 or me > 3 or them < 0 or them > 3 or me == them:
		return true
	return ((int(masks[me]) >> them) & 1) != 0


# Whether any two distinct tribes are allied at all (the HUD / logs).
static func any() -> bool:
	for a in range(4):
		for b in range(4):
			if a != b and ((int(masks[a]) >> b) & 1) != 0:
				return true
	return false
