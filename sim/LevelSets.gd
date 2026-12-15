extends RefCounted
# WHICH LEVEL SET a level is played from, and so where its per-level files live.
#
# DECODED (docs/formats/level-sets.md): the base game and Undiscovered Worlds
# are two executables, and each compiles in ONE directory name for every
# per-level file — D3DPopTB.exe "LEVELS" (0x0059cd2c), D3DPopTBUW.exe "LEVLUW"
# (0x005cd668). The map and header (LEVL2nnn.DAT/.HDR, FUN_00485660), the
# computer players' scripts (CPSCRnnn.DAT, FUN_00486550; CPATRnnn.DAT) and
# CONSTANT/OBJECTIV/LEVLSPC2 all come from that one directory; there is no
# per-level flag, header field or number range, and neither exe holds the other's
# name. The two sets reuse numbers for different files (levluw/cpscr031.dat is
# Aftermath's computer player, levels/cpscr031.dat a base-campaign script), so
# the converter mirrors the UW set into gamedata/levluw/ (tools/
# convert_uw_levels.py) and this file picks the directory.
#
# OURS: we are one program serving both sets, so the set has to be read off the
# level instead of off the exe:
#   * a level_res under gamedata/levluw/ is played from the UW set (this is how a
#     multiplayer map that BOTH sets ship is played as the expansion has it);
#   * otherwise a level number only the UW set ships is a UW level — the base
#     exe could not load it at all — wherever its .dat copy sits;
#   * anything else (the campaign, levl9990, the shared maps by default) is the
#     base set.
# The numbers come from gamedata/levluw/level_sets.json, which the converter
# writes from the two shipped directories; nothing here is a hand-kept list.

const SETS_JSON := "res://gamedata/levluw/level_sets.json"
const UW_DIR := "res://gamedata/levluw/"
const BASE_DIR := "res://gamedata/"
const BASE_AI_DIR := "res://gamedata/ai/"

static var _sets: Dictionary = {}
static var _loaded := false


static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	if not FileAccess.file_exists(SETS_JSON):
		return
	var d = JSON.parse_string(FileAccess.get_file_as_string(SETS_JSON))
	if not d is Dictionary:
		return
	# JSON numbers arrive as floats, and Array.has(2060) misses 2060.0.
	for key in ["levels", "levluw"]:
		var ids: Array = []
		for v in d.get(key, []):
			ids.append(int(v))
		_sets[key] = ids


static func _ids(set_name: String) -> Array:
	_load()
	return _sets.get(set_name, [])


# The level number in a level_res ("res://gamedata/levluw/levl2060.dat" -> 2060),
# or -1 when the name carries none.
static func level_number(level_res: String) -> int:
	var lv := level_res.get_file().to_lower().trim_prefix("levl").trim_suffix(".dat")
	return int(lv) if lv.is_valid_int() else -1


# "levluw" or "levels" (the converter's set names; the exe strings are in the
# manifest's "dirs").
static func set_of(level_res: String) -> String:
	if level_res.get_base_dir().trim_suffix("/").get_file() == "levluw":
		return "levluw"
	var n := level_number(level_res)
	if n >= 0 and _ids("levluw").has(n) and not _ids("levels").has(n):
		return "levluw"
	return "levels"


static func is_uw(level_res: String) -> bool:
	return set_of(level_res) == "levluw"


# The header that goes with a level, from the level's own set.
static func header_path(level_res: String) -> String:
	var n := level_number(level_res)
	if is_uw(level_res) and n >= 0:
		return UW_DIR + "levl%d.hdr" % n
	return level_res.get_basename() + ".hdr"


# CPSCRnnn.DAT / CPATRnnn.DAT for script number `no`, from the level's set.
static func script_path(level_res: String, no: int) -> String:
	return (UW_DIR if is_uw(level_res) else BASE_AI_DIR) + "cpscr%03d.dat" % no


static func attribs_path(level_res: String, no: int) -> String:
	return (UW_DIR if is_uw(level_res) else BASE_AI_DIR) + "cpatr%03d.dat" % no


# `--level N`: the base game's copy when it ships N, else the UW set's (which
# is where a UW-only level's map always is, whether or not gamedata/ also holds
# a copy). Unknown numbers fall through to gamedata/ so a missing file fails
# the way it always did.
static func resolve(num: String) -> String:
	var n := int(num) if num.is_valid_int() else -1
	if n >= 0 and not _ids("levels").has(n) and _ids("levluw").has(n):
		return UW_DIR + "levl%d.dat" % n
	return BASE_DIR + "levl%s.dat" % num
