extends RefCounted
# WHERE A SPELL MAY BE AIMED — the two target rules on the human cast path,
# decoded 2026-10-12 from D3DPopTB.exe (docs/engine/spells.md, "Where a spell
# may be aimed"). Range is sim/SpellRange.gd's; these are the rules beyond it.
#
# THE ANSWER TO "WHICH SPELLS CAN BE CAST ON WATER" IS: ALL OF THEM BUT ONE.
# Nothing between the pointer and the effect looks at the target's terrain
# except FUN_004c24f0's -3 arm, and that arm is Land Bridge's alone
# (`cmp ebp, 0xc` at 0x4c270a). Searched, by address, so this is a DECODED
# negative and not an absence of evidence:
#   * the cursor (mode 13, 0x525049): refused only by "pointer off the world"
#     ([0x87cabc] & 1), FUN_004c24f0 < 0 and FUN_004c28a0 != 3;
#   * the pick that sets [0x87cabc] & 1 (0x46e250, from the terrain triangle
#     test at 0x468804): any terrain triangle, sea cells included;
#   * the in-range click (0x4ac172): FUN_004c28a0 == 3, then FUN_00499ac0
#     (below) — no terrain read;
#   * command 0x51 (0x43fbec) and the spell thing's create (0x4c14c0) and
#     cast (0x4c1b80): no terrain read;
#   * the impact (0x4c1ea0): spawns the record's effects at the target with
#     no terrain read.
# What water DOES change is the effect, after the fact: Swamp's think
# (0x511400) deletes it when more of its 3x3 is water or burning than land,
# so a Swamp thrown into the sea is gone on its first check; Firestorm's
# meteors splash (effect 0x2b) instead of lighting a flame (0x511800); the
# Tornado's column puffs take tint 5 over water (0x50f270). Blast, Lightning,
# the land spells and the rest act on water like anywhere else.

const Person := preload("res://sim/Person.gd")
const PersonSpells := preload("res://sim/PersonSpells.gd")
const Messages := preload("res://sim/Messages.gd")

const SPELL_INVIS := 6
const SPELL_HYPNO := 7
const SPELL_LAND_BRIDGE := 12
const SPELL_SHIELD := 19
const SPELL_BLOODLUST := 20

const LEGAL := 1
const ILLEGAL_TARGET := -3              # `mov ebx, 0xfffffffd` at 0x4c2713
const CLASS_WATER := 0x02               # `test byte [cls*14 + 0x5aa328], 2`


# FUN_004c24f0's -3 arm (0x4c270a..0x4c2816), evaluated only once the range
# test has passed — out of range wins (-2) even for a Land Bridge onto water,
# which is why she still walks toward one. `class_flags` is byte 0 of the
# target cell's terrain-class record (PopWorld.terrain_class_flags); `aboard`
# is `shaman[+0x9f] != 0`, a vehicle she is riding (Vehicles' `held`). The
# god-mode player flag (+0x93f & 8) skips only the vehicle half — callers pass
# `aboard` already masked by it.
static func check(spell_id: int, class_flags: int, aboard: bool) -> int:
	if spell_id != SPELL_LAND_BRIDGE:
		return LEGAL
	if (class_flags & CLASS_WATER) != 0 or aboard:
		return ILLEGAL_TARGET
	return LEGAL


# The same arm's refusal HINTS, raised only when the caller asks for messages
# (`[esp+0x38]`, the click; the cursor passes 0) and only off the god path
# (0x4c274c `test [player+0x93f], 8 ; jne` jumps past both). In order:
#   0x4c2781  flat-water class  -> FUN_00499d90(0x8000, 0x255)    lang00 597
#   0x4c27b1  shaman[+0x9f] != 0 AND shaman[+0x13] & 2 (she rides an
#             AIRSHIP: the board sets +0x10 |= 0x2000000 for one,
#             vehicles.md) -> FUN_00499d90(0x8000000, 0x261)       lang00 609
# Both fire on one call when a balloon-borne shaman aims at the sea. A BOAT
# rider (aboard, no airship bit) is refused (-3) with no hint at all.
# Held to the exe by gamedata/oracle/check_cast_hints.json.
static func refusal_hints(spell_id: int, class_flags: int, aboard: bool,
		airship: bool, god: bool) -> Array:
	var out: Array = []
	if spell_id != SPELL_LAND_BRIDGE or god:
		return out
	if (class_flags & CLASS_WATER) != 0:
		out.append([Messages.HINT_WATER, 597])
	if aboard and airship:
		out.append([Messages.HINT_LB_BALLOON, 609])
	return out


# --- FUN_00499ac0: "this spell would only hit the shaman" --------------------
#
# The in-range click's second gate (called at 0x4ac313, after the charge test
# and before command 0x51 is issued). It is NOT on the cursor (0x525049) and
# NOT on the walk-cast (state 0x26 re-runs FUN_004c24f0 only), so a refused
# target shows no slash and the walk still casts there on arrival. A jump
# table on spell - 6 (0x499d64, index bytes 0x499d78) gives three cases:
#
#   Invisibility, Magical Shield, Bloodlust (6, 19, 20):
#       FUN_00515e30(local, &target, 999, 3, test) counts the 3x3 cells round
#       the target with the spell's OWN applicator test — 0x50d890, 0x5156b0,
#       0x515650, the same ones the effect uses (sim/PersonSpells.gd). Anyone
#       found: allowed. Nobody, AND the target is the shaman's own cell:
#       refused, lang00 600 "Casting on Shaman has no effect."
#   Hypnotism (7):
#       the same count with 0x50eab0; nobody found AND a wild man (type 1
#       subtype 1, anyone's) on one of those nine cells: refused, lang00 601
#       "Casting on Wildmen has no effect."
#   Land Bridge (12):
#       the target is the shaman's own cell: refused, lang00 598 "Casting on
#       Shaman has no effect: See Encyclopaedia".
#   every other spell: allowed.
#
# Each refusal is a one-time HINT in name only: it fires unless the hint's bit
# is set in [0x89b739] (0x40000 / 0x20000 / 0x100000 / 0x80000 / 0x10000),
# and FUN_00499d90 never sets these bits itself (FUN_00499f40 returns its
# "mark shown" out-parameter 0 for every one of them). The only writer that
# does is the network game's start (0x40f234, `or [0x89b739], 0x9fffe00`), so
# in a single-player game the refusal applies every time, and in multiplayer
# never. [0x89c661] & 8, which forces "allowed" (0x499d33), is the NETWORK GAME
# bit (DECODED 2026-10-22, docs/status.md; setter 0x40f16d); it is never set here.
#
# Returns 0 when the click may proceed, else the lang00 id of the refusal.
const HINT_ON_SHAMAN := 600
const HINT_ON_WILDMEN := 601
const HINT_LB_ON_SHAMAN := 598
const HINT_TEXT := {
	598: "Casting on Shaman has no effect: See Encyclopaedia",
	600: "Casting on Shaman has no effect.",
	601: "Casting on Wildmen has no effect.",
}
const HINT_SIDE := 3                    # `push 3` at 0x499b4d / 0x499bef


# `at_cell(x, y) -> Array` of person dictionaries (People.at_cell).
static func cast_hint(spell_id: int, owner: int, target: Vector2i,
		shaman_cell: Vector2i, at_cell: Callable) -> int:
	var on_shaman := _same_cell(target, shaman_cell)
	match spell_id:
		SPELL_INVIS, SPELL_SHIELD, SPELL_BLOODLUST:
			var test: Callable = PersonSpells.invis_ok
			if spell_id == SPELL_SHIELD:
				test = PersonSpells.shield_ok
			elif spell_id == SPELL_BLOODLUST:
				test = PersonSpells.bloodlust_ok
			if _count(owner, target, at_cell, test) > 0 or not on_shaman:
				return 0
			return HINT_ON_SHAMAN
		SPELL_HYPNO:
			if _count(owner, target, at_cell, PersonSpells.hypno_ok) > 0:
				return 0
			if _wild_near(target, at_cell):
				return HINT_ON_WILDMEN
			return 0
		SPELL_LAND_BRIDGE:
			return HINT_LB_ON_SHAMAN if on_shaman else 0
	return 0


# `(a.x ^ b.x) & 0xfe00` on both axes (0x499b6a / 0x499b7d): the same cell.
static func _same_cell(a: Vector2i, b: Vector2i) -> bool:
	return ((a.x - b.x) & 127) == 0 and ((a.y - b.y) & 127) == 0


# FUN_00515e30 with no applicator: how many on the 3x3 pass `test`. The
# engine reads the low byte of the count (`test al, al`); 256 matches in nine
# cells is not reachable.
static func _count(owner: int, c: Vector2i, at_cell: Callable, test: Callable) -> int:
	var n := 0
	var half := HINT_SIDE / 2
	for dy in range(HINT_SIDE):
		for dx in range(HINT_SIDE):
			for p in at_cell.call(c.x - half + dx, c.y - half + dy):
				if test.call(owner, p):
					n += 1
	return n


# 0x499c50..0x499ccb: any type 1 subtype 1 thing in the 3x3 cell lists — a
# wild man, whoever's, in whatever state the list holds him.
static func _wild_near(c: Vector2i, at_cell: Callable) -> bool:
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			for p in at_cell.call(c.x + dx, c.y + dy):
				if int(p.get("subtype", 0)) == Person.M_PERSON_WILD:
					return true
	return false
