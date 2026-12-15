extends RefCounted
#
# Where a computer player's mana goes (docs/engine/decodes/ai_mana_use.md):
# the ORIGINAL game's per-turn pools and casts on the levels where ours hoards
# (gamedata/oracle/ai_mana_hoard.json, tools/exe_ai_mana.py), held against what
# our sim decodes — every cast of the original comes from one of the 19 call
# sites of `0x004f4de0`, the only casts before the human is met are
# SHAMAN_GET_WILDS' Convert, a pool clamps at MAX_MANA, and the scripts of the
# hoarding levels carry exactly the spend statements the doc lists.

const Cores = preload("res://sim/AICores.gd")
const Mana = preload("res://sim/Mana.gd")

# `0x004f4de0`'s 19 call sites (tools/popcalls.py 0x4f4de0), +5 = the return
# address the hook records, and the routine each sits in.
const CAST_SITES := {
	0x4c608f: "DEFEND 0x4c5f70", 0x4c6d61: "sea Blast 0x4c6a20",
	0x4c783f: "GET_WILDS 0x4c7370", 0x4c7a18: "GET_WILDS 0x4c7370",
	0x4c9647: "SPELL_ATTACK task 0x4c9580", 0x4c9852: "SPELL_ATTACK task 0x4c9580",
	0x4cc62e: "ATTACK party 0x4cb400", 0x4cc8cf: "ATTACK party 0x4cb400",
	0x4cea4c: "ATTACK fight 0x4ce2c0", 0x4d09b0: "shaman spells 0x4d0860",
	0x4d0a1d: "shaman spells 0x4d0860", 0x4d0b9a: "shaman spells 0x4d0860",
	0x4d0eeb: "shaman spells 0x4d0860", 0x4d0fe7: "shaman spells 0x4d0860",
	0x4d108e: "shaman spells 0x4d0860", 0x4d1130: "shaman spells 0x4d0860",
	0x4d12ec: "entry cast 0x4d11b0", 0x4d16db: "party wait 0x4d14f0",
	0x4f5215: "0x4f5070",
}
const SP_CONVERT := 17
# Scripts that name NO shaman-spell statement at all (cpscr029/030).
const QUIET_SCRIPTS := [29, 30]


func run(t) -> void:
	_hoard(t)
	_scripts(t)
	_funnel(t)


func _hoard(t) -> void:
	var doc: Dictionary = t._oracle("ai_mana_hoard")
	if doc.is_empty():
		return
	var sites := {}
	for a in CAST_SITES:
		sites[int(a) + 5] = true
	var bad: Array = []
	var capped := false
	var first_other := {}
	for c in doc["cases"]:
		var lvl := int(c["level"])
		for s in c["samples"]:
			for p in s[1]:
				if int(p) > Mana.MAX_MANA or int(p) < 0:
					bad.append(["pool out of range", lvl, s[0], p])
				if int(p) == Mana.MAX_MANA:
					capped = true
		for k in c["casts"]:
			if not sites.has(int(k[3])):
				bad.append(["cast from a site outside the 19", lvl, k])
			# Before any human contact the only spell a computer tribe casts is
			# SHAMAN_GET_WILDS' Convert (the human slot is idle in these runs).
			if int(k[0]) < 2500 and int(k[2]) != SP_CONVERT:
				bad.append(["a non-Convert cast before turn 2500", lvl, k])
			if int(k[2]) != SP_CONVERT and not first_other.has(lvl):
				first_other[lvl] = int(k[0])
	t.check(bad.is_empty(), "ai_mana_hoard: %s" % str(bad.slice(0, 4)))
	t.check(capped, "ai_mana_hoard: a computer pool reaches exactly MAX_MANA and stays (level 20)")
	# The quiet levels: no spell but Convert in 10,000+ turns of the original.
	for c in doc["cases"]:
		if int(c["level"]) in [4, 9, 13, 20]:
			t.check(not first_other.has(int(c["level"])),
				"level %d: the original casts only Convert in %d turns" % [int(c["level"]), int(c["turns"])])


func _scripts(t) -> void:
	for n in QUIET_SCRIPTS:
		var path := "res://gamedata/ai/cpscr%03d.dat.txt" % n
		if not FileAccess.file_exists(path):
			t.skipped += 1
			continue
		var txt := FileAccess.get_file_as_string(path)
		for needle in ["SET_SPELL_ENTRY", "DO SPELL_ATTACK", "STATE_SPELL_DEFENCE", "TARGET_BLUE"]:
			t.check(txt.find(needle) < 0, "cpscr%03d names no %s (so only ATTACK parties and GET_WILDS can spend)" % [n, needle])
		t.check(txt.find("STATE_SHAMAN_GET_WILDS ON") >= 0, "cpscr%03d turns SHAMAN_GET_WILDS on" % n)


# A shaman with no SET_SPELL_ENTRY rows and nobody in sight casts nothing, and
# the instrumentation says which stage ended the turn.
func _funnel(t) -> void:
	var casts: Array = []
	var costs: Array = []
	for i in range(24):
		costs.append(100000)
	var dbg := {}
	var c := {
		"tribe": 2, "target": 0, "turn": 100, "A": 0, "flags": 0, "mana": 900000,
		"has_shaman": true, "sx": 40, "sy": 40, "sstate": 10, "costs": costs,
		"st": {"cursor": 0, "limit": 0, "b53a": 0, "slots": [0, 0, 0, 0]},
		"entries": [], "reserved": 0, "dbg": dbg,
		"can": func() -> bool: return true, "bucket": func(_sp: int) -> bool: return true,
		"in_range": func(_sp: int, _w: int) -> bool: return true,
		"aim": func(_sp: int, w: int) -> int: return w,
		"avail": func(_sp: int) -> int: return 3,
		"allied": func(_tr: int) -> bool: return false,
		"range_cells": func(_sp: int) -> int: return 8,
		"cast": func(sp: int, w: int) -> void: casts.append([sp, w]),
		"entry_cast": func() -> void: casts.append(["entry"]),
		"spiral": func(i: int) -> Vector2i: return Vector2i(i % 9 - 4, i / 9 % 9 - 4),
		"disguised": func(_p: Dictionary) -> bool: return false,
		"people_at": func(_cx: int, _cy: int) -> Array: return [],
		"enemy_shaman": func(_tr: int) -> Dictionary: return {},
		"target_buildings": func(_tr: int) -> Array: return [],
	}
	Cores.shaman_spells_core(c)
	t.check(casts.is_empty(), "no entries and no enemy: nothing is cast with 900,000 mana")
	t.eq(int(dbg.get("nothing_castable", 0)), 1, "the funnel counts the turn that ended at 'nothing castable'")
	t.eq(int(dbg.get("turns", 0)), 1, "the funnel counts the turn")
