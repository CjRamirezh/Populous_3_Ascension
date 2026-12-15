extends RefCounted
#
# The engine's balance constants — gamedata/constants.json, converted from
# levels/constant.dat by tools/convert_constants.py (decode notes in that
# file's header). ~254 named P3CONST_* integers: mana costs, spell ranges
# and charge caps, unit life/speed/damage, tree wood.
#
# These are the values the ORIGINAL patches over its compiled tables at
# startup, so they outrank any number copied off a wiki or a panel tooltip.
# Loaded off disk at runtime like every converted asset (SpriteAtlas.gd has
# the reasoning: the import pipeline only runs in the editor).
#
# TWO ACCESSORS, AND THEY ANSWER DIFFERENT QUESTIONS (docs/engine/constants.md):
#   geti(name)     the FILE LINE's value, as written in constant.dat.
#   runtime(name)  the value the exe RUNS at the binding's target, after the
#                  whole loader FUN_0049c1a0 — from gamedata/bound_constants.json
#                  (tools/convert_building_types.py; held to the loader run in
#                  Unicorn by the oracle fixture `bound_constants`).
# They differ three ways: a flag-1 row is stored as 8.8, `(v << 8) / 100`
# (HUMAN_MANA_ADJUST 125 runs as 320); a file line whose name matches no
# binding row is DEAD and the compiled value runs (SP_1_OFF_MAX_ARMAGEDDON:
# the row is SP_1_OFF_MAX_ARMA); and a binding row with no file line runs
# its compiled value (MANA_BUSY_BRAVES = 15), which geti cannot see at all.
# Anything that models what the engine computes wants runtime(), named by
# the BINDING ROW (no P3CONST_ prefix).

const PATH := "res://gamedata/constants.json"
const BOUND_PATH := "res://gamedata/bound_constants.json"

var loaded := false
var values := {}
# name -> the bound_constants.json row: addr, size, flags, compiled, file,
# runtime (a list only where a name binds several targets that disagree).
var bound := {}
var bound_loaded := false


func load_file() -> bool:
	_load_bound()
	if not FileAccess.file_exists(PATH):
		push_warning("No %s — run tools/convert_assets.sh" % PATH)
		return false
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(PATH))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("Malformed " + PATH)
		return false
	values = parsed
	loaded = true
	return true


func _load_bound() -> void:
	if not FileAccess.file_exists(BOUND_PATH):
		push_warning("No %s — run tools/convert_assets.sh" % BOUND_PATH)
		return
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(BOUND_PATH))
	if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("constants"):
		push_warning("Malformed " + BOUND_PATH)
		return
	bound = parsed["constants"]
	bound_loaded = true


# Lookup with the game's own default as the fallback, so a missing or
# unconverted file degrades to the shipped balance rather than to zero.
# Names are given WITHOUT the P3CONST_ prefix.
func geti(name: String, fallback: int) -> int:
	return int(values.get("P3CONST_" + name, fallback))


# The value FUN_0049c1a0 leaves at the binding row's target — what the engine
# reads. `name` is the binding row's (no P3CONST_ prefix). The fallback is
# for a missing gamedata file only; an unknown NAME is a typo and warns.
func runtime(name: String, fallback: int) -> int:
	if not bound.has(name):
		if bound_loaded:
			push_warning("GameConstants.runtime: no binding row named " + name)
		return fallback
	var v = bound[name].get("runtime", fallback)
	if v is Array:
		v = v[0]
	return int(v)


# For a field that a binding row MAY patch, named the way our code names it
# (People.apply_constants builds WOOD_SPY, WOOD_SHAMEN, ...): the row's
# runtime value if a row has that name; the caller's COMPILED value if the
# bound data is loaded and no row does (no row means the loader never touches
# the field, so a same-named file line is dead text — constant.dat's WOOD_SPY
# = 0 never reaches the spy, whose compiled 100 runs); the file line only
# when no bound data exists at all.
func field(name: String, compiled: int) -> int:
	if bound_loaded:
		return runtime(name, compiled) if bound.has(name) else compiled
	return geti(name, compiled)


# True when the value runtime() returns came out of the loaded data rather
# than the caller's fallback (tests assert it for every wired constant).
func has_runtime(name: String) -> bool:
	return bound.has(name)
