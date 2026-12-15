extends RefCounted
#
# WHICH DEATH THE 3D BODY PLAYS (OURS, Ascension; Settings.death_vfx != "original",
# docs/ascension/units.md "Death clips"). DRAW ONLY and a pure function: it reads
# fields the sim already keeps and never writes one, and it never touches the sim's
# RNG - the "random" pick is a hash of the person's own thing serial, so a given
# death always picks the same clip, in every run, replay and loaded save.
#
# The original has one fall (the *_FALL sprite bank, backwards onto the back).
# The Ascension people have eleven baked clips (tools/blender/bake_death_clips.sh):
#   death                a Mixamo death, falls forward           (the older clip)
#   die_back_thrown      struck in the chest, thrown on his back
#   die_back_stagger     staggers back, falls straight backwards
#   die_knees_side       clutches his stomach, kneels, topples onto his side
#   die_twist_face       hit from the side, twists, face down
#   die_crumple          goes limp and crumples where he stands
#   die_lightning        jolts rigid, falls back stiff
#   die_fire             beats at the flames, kneels, falls forward
#   die_melee            blow to the head, spins, falls on his side
#   die_blast            hurled back, lands on his back
#   die_swarm            swats at insects, kneels, collapses on his back
#
# THE CAUSE is People.death_cause (set by People._die before the death event, a
# log witness the engine itself does not keep) - the state he left for DEATH:
#   zapped -> lightning        burned -> fire         hit -> melee, or a generic fall
#   stunned (swarm / Blast)    -> blast when `stun_flight` (the throw Shockwave sets),
#                                 else swarm
# Anything else (health, lost, state, swamped, taken) takes a generic fall. Drowning
# has its own clip and no body (SpiritVfx.adopt). Cause-specific deaths are a single
# clip - that is the tie to the spell; the generic pool is where the variety is.

const Person = preload("res://sim/Person.gd")

# the order is part of the pick: appending is safe, reordering changes every death
const GENERIC := ["die_back_thrown", "die_back_stagger", "die_knees_side",
	"die_twist_face", "die_crumple", "death"]
# a fight death: the head blow, or one of the falls a hit man might take
const HIT := ["die_melee", "die_back_thrown", "die_twist_face", "die_knees_side", "die_melee"]
const BY_CAUSE := {
	"zapped": ["die_lightning"],
	"burned": ["die_fire"],
	"blast": ["die_blast"],
	"swarm": ["die_swarm"],
	"hit": HIT,
}


# The cause key of a dying person's dictionary: "zapped", "burned", "blast",
# "swarm", "hit" or "" (generic). Reads only.
static func cause_of(p: Dictionary) -> String:
	var c := String(p.get("death_cause", ""))
	if c == "":
		return ""
	var prev := int(p.get("prev_state", -1))
	if prev == Person.STATE_STUNNED and c != "drowned":
		# Blast and the swarm both leave a man STUNNED (state 0x1a) before the
		# damage kills him; Blast's throw marks him `stun_flight`, the sting does not.
		return "blast" if bool(p.get("stun_flight", false)) else "swarm"
	if c in ["zapped", "burned", "hit"]:
		return c
	return ""


static func pool_for(cause: String) -> Array:
	return BY_CAUSE.get(cause, GENERIC)


# A well mixed hash of the person's stable id (a murmur3-style finaliser: a raw
# `id % n` would make consecutive spawns walk the pool in lockstep).
static func mix(id: int) -> int:
	var h := (id ^ 0x9e3779b9) & 0xffffffff
	h = (h ^ (h >> 16)) & 0xffffffff
	h = (h * 0x85ebca6b) & 0xffffffff
	h = (h ^ (h >> 13)) & 0xffffffff
	h = (h * 0xc2b2ae35) & 0xffffffff
	return (h ^ (h >> 16)) & 0xffffffff


# The clip a death plays: the cause's pool, then the generic pool when none of
# the cause's clips is baked for this unit; "" when the unit has none (the table's
# own `death` entry then plays). `clips` is the renderer's baked clip dictionary.
static func pick(cause: String, id: int, clips: Dictionary) -> String:
	for pool in [pool_for(cause), GENERIC]:
		var avail := []
		for c in pool:
			if clips.has(c):
				avail.append(c)
		if not avail.is_empty():
			return String(avail[mix(id) % avail.size()])
	return ""


# The person's stable id: the sim's spawn serial (`thing`), -1 when absent.
static func id_of(p: Dictionary) -> int:
	return int(p.get("thing", -1))
