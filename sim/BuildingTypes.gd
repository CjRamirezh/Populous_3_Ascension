extends RefCounted
#
# THE BUILDING TYPE TABLE — gamedata/building_types.json, converted by
# tools/convert_building_types.py (decode in docs/engine/construction.md 5.1).
#
# The engine's compiled table at 0x5a7228, stride 76, 20 records, AFTER
# levels/constant.dat has patched it at load. That distinction is the whole
# reason this file exists rather than a `const` array:
#
#     typerec[+0x3c], the small hut's breeding interval, is 600 in the
#     executable and 4000 in the game.
#
# Both numbers have been written into this repo with an address beside them,
# by two sessions reading two real things — the compiled bytes and
# constant.dat — and neither was checked against the other. The binding table
# settles it (HUT1_SPROG_TIME binds to exactly BLDG[1]+0x3c, so the patch
# lands on that field and the compiled value never runs), and the converter
# emits both halves with the patch that connects them, so nobody has to take a
# comment's word for which is live.
#
# Anything read through here is therefore the RUNTIME value. Where a field has
# been overridden the JSON also carries `<field>_compiled`, for provenance.

const PATH := "res://gamedata/building_types.json"

# Runtime subtypes. M_BUILDING = these + 1 (construction.md 6) — level object
# records store the runtime index, so a `7` in level data is a warrior hut.
const SMALL_HUT := 1
const MEDIUM_HUT := 2
const LARGE_HUT := 3
const GUARD_TOWER := 4
const TEMPLE := 5
const SPY_HUT := 6
const WARRIOR_HUT := 7
const FIREWARRIOR_HUT := 8
const RECONVERSION := 9

# The flat allowance every player starts with, before any hut is built:
# `player[+0x921] = 6` for all four players at level start (0x42b418).
const POP_BASE := 6
# `if (cap > 200) cap = 200` at 0x41b314.
const POP_CAP := 200

# One brave-load. `person_type[+0x10]` is 100 for every unit that can carry
# (checked for all nine records by the converter's self-check).
const WOOD_PER_LOAD := 100

var loaded := false
var buildings := {}
var persons := {}


func load_file() -> bool:
	if not FileAccess.file_exists(PATH):
		push_warning("No %s — run tools/convert_assets.sh" % PATH)
		return false
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(PATH))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("Malformed " + PATH)
		return false
	buildings = parsed.get("buildings", {})
	persons = parsed.get("persons", {})
	loaded = buildings.size() > 0
	return loaded


func has_data() -> bool:
	return loaded


# The record for a runtime building subtype, or an empty Dictionary. Callers
# read fields with `geti` so an unconverted install degrades to a stated
# fallback rather than to zero.
func rec(subtype: int) -> Dictionary:
	var r = buildings.get(str(subtype), null)
	return r if typeof(r) == TYPE_DICTIONARY else {}


func geti(subtype: int, field: String, fallback: int) -> int:
	var r := rec(subtype)
	if r.is_empty() or not r.has(field):
		return fallback
	return int(r[field])


func getb(subtype: int, field: String, fallback: bool) -> bool:
	var r := rec(subtype)
	if r.is_empty() or not r.has(field):
		return fallback
	return bool(r[field])


# --- the fields the simulation reads ----------------------------------------

# `typerec[+0x49] & 4` (0x404c98) — only the three dwellings carry it.
func breeds(subtype: int) -> bool:
	return getb(subtype, "breeds", subtype >= SMALL_HUT and subtype <= LARGE_HUT)


# HUTn_SPROG_TIME, `typerec[+0x3c]` (0x41b417). Zero for anything that does
# not breed, which the converter checks holds both ways.
func sprog_time(subtype: int) -> int:
	return geti(subtype, "sprog_time", 0)


# MAX_POP_VALUE__HUT_n, `typerec[+0x3a]` (0x41b2de) — this hut's contribution
# to the tribe's population LIMIT. 3/5/7. NOT the occupancy.
func pop_value(subtype: int) -> int:
	return geti(subtype, "pop_value", 0)


# `typerec[+0x20]` (0x40c51b) — how many people fit INSIDE. 3/4/5. A different
# field from pop_value, four bytes away, and reading one for the other gave
# every hut two beds too many once already.
func capacity(subtype: int) -> int:
	return geti(subtype, "capacity", 0)


# WOOD_<t>, `typerec[+0x1a]` (0x4ba332) — the total wood a building costs, and
# the same word is its hit points once finished. Three brave-loads for a hut.
func wood_cost(subtype: int) -> int:
	return geti(subtype, "wood", 0)


# `typerec[+0x2e]`: how much accumulated damage (`building[+0x9e]`) costs the
# building one load of wood (FUN_004092a0). 2000 for every real building.
func damage_threshold(subtype: int) -> int:
	return geti(subtype, "damage_threshold", 0)


# `typerec[+0x18]` (0x4b85aa) — the wood at which the SHELL appears and the
# plan hands over to a real building. 100, i.e. one load, for every type.
func wood_to_appear(subtype: int) -> int:
	return geti(subtype, "wood_appear", WOOD_PER_LOAD)


# BLDG_MAX_BUILD_<t>, `typerec[+0x14]` (0x4b9ce6) — how many crew a plan holds.
func crew_max(subtype: int) -> int:
	return geti(subtype, "crew_max", 0)


# `typerec[+0x12]` (0x4b8588) — crew needed before site prep runs at all. 1.
func crew_min(subtype: int) -> int:
	return geti(subtype, "min_crew", 1)


# `typerec[+0x1f]` (0x4b88b1) — how many crew the FLATTEN job may take.
func flatten_workers(subtype: int) -> int:
	return geti(subtype, "flatten_workers", 1)


# `typerec[+0x22]` (0x495c28) — how far from the hammer spot an idle crew
# member (job 2, FUN_004958f0 step 0x17) picks his next place to stand, in
# engine units (512 a cell); halved while the plan has no shell. 256 for the
# huts, 512 for the towers, temples and training huts.
func mill_radius(subtype: int) -> int:
	return geti(subtype, "mill_radius", 0)


# `typerec[+0x42]` (0x497490) — altitude units moved per stomp tick. 40 for the
# small hut, 24 for everything else.
func stomp_step(subtype: int) -> int:
	return geti(subtype, "stomp_step", 24)


# `typerec[+0x34]`/`+0x36` (0x4051f8, 0x40512a) — the type this upgrades into
# and the work needed. 1 -> 2 -> 3 at 2400.
func upgrades_to(subtype: int) -> int:
	return geti(subtype, "upgrades_to", 0)


func upgrade_work(subtype: int) -> int:
	return geti(subtype, "upgrade_work", 0)


# FUN_0040b4f0 (0x40b4f0..0x40b6c8), THE WOOD-NEED TEST, less its ground term:
# returns [need, have, prio]; the routine's own return is
# `max(need - have - ground, 0)` with ground = 0x4a77d0 on the door cell (the
# caller's). Held to the exe by the `wood_need` oracle fixture.
#   ttype     the thing's +0x2a: 2 a building, anything else reads as a plan
#   sub       a building's +0x2b, or a plan's +0x9e (what it will become)
#   state     a building's +0x2c (1 = under construction)
#   plan_live a building's +0x82 names a live thing (its plan)
#   wood96    the thing's OWN +0x96 (a state-1 building reads its own word,
#             not the plan's: 0x40b5e5 indexes the building, ecx is unchanged)
#   yard_a4 / yard_busy  a yard's +0xa4 and (+0x84 != 0 or +0x9c & 0x20)
#   veh_wood  word[0x5a794b + 23*t]: the vehicle type t's wood (Vehicles)
# A BUILT building with an upgrade target asks for the TARGET's +0x1a
# (0x40b58f: `typerec[typerec[sub].+0x34].+0x1a`), holds nothing, prio 3.
func wood_need(ttype: int, sub: int, state: int, plan_live: bool, wood96: int,
		yard_a4 := 0, yard_busy := false, veh_wood := Callable()) -> Array:
	if ttype != 2:
		return [wood_cost(sub), wood96, 1]
	if state == 1:
		return [wood_cost(sub), wood96 if plan_live else 0, 1]
	var into := upgrades_to(sub)
	if into != 0:
		return [wood_cost(into), 0, 3]
	if (geti(sub, "flags", 0) & 0x40) != 0 and yard_busy:
		var vw := int(veh_wood.call(trains(sub))) if veh_wood.is_valid() else 0
		return [vw, yard_a4, 1]
	return [0, 0, 1]


# `typerec[+0x31]` (0x405d6e) — the person subtype a trainer turns lodgers into.
func trains(subtype: int) -> int:
	return geti(subtype, "trains", 0)


# THE THREE THINK BITS in `typerec[+0x48]`, tested in a row at
# 0x40355c/0x403568/0x403574 and each calling a different routine. `trains` is
# bit 0x01 and NOT 0x20 — 0x20 is the dwelling bit, set on the three huts, the
# guard tower and unused type 12, and on none of the five training buildings.
func trains_units(subtype: int) -> bool:
	return getb(subtype, "trains_units", false)


func is_dwelling(subtype: int) -> bool:
	return getb(subtype, "is_dwelling", getb(subtype, "dwelling", false))


# `person_type[+0x20]` HUMAN_TRAIN_MANA_<t> / `+0x24` CP_TRAIN_MANA_<t>, chosen
# by `player[+0xc1f] == 2` at 0x41b12e — 2 is the human. Note the COMPILED
# values here are the real ones but the BAND that scales them is compiled ZERO
# (0x5aa578), so an executable read on its own prices every unit at nothing;
# constant.dat installs 100..250%.
func person_train_mana(subtype: int, human := true) -> int:
	var r = persons.get(str(subtype), null)
	if typeof(r) != TYPE_DICTIONARY:
		return 0
	return int(r.get("train_mana" if human else "train_mana_cp", 0))


# `person_type[+0x1b]` CONV_<t>, the training currency as well as the
# population weight. All 1 at runtime, which is what makes training 1:1.
func person_conv(subtype: int) -> int:
	var r = persons.get(str(subtype), null)
	if typeof(r) != TYPE_DICTIONARY:
		return 1
	return int(r.get("conv", 1))


# `person_type[+0x10]` = WOOD_<person>, ONE CARRIED LOAD. At runtime this is
# 100 for the brave, the spy and the shaman and 0 for everyone else — the
# compiled table gives all six 100, and constant.dat zeroes the warrior, the
# preacher and the super-warrior. The spy keeps 100 because there is no
# WOOD_SPY binding row at all, and the shaman keeps hers because the binding
# is spelled WOOD_SHAMEN while constant.dat writes WOOD_SHAMAN — a name that
# matches nothing, so the line is dead text. Both quirks are visible in
# building_types.json's `bindings_without_a_constant`.
func person_wood(subtype: int) -> int:
	var r = persons.get(str(subtype), null)
	if typeof(r) != TYPE_DICTIONARY or not r.has("wood_capacity"):
		return WOOD_PER_LOAD
	return int(r["wood_capacity"])


# `person_type[+0x19]` — how many turns one chop takes. DECODED: the axe stroke
# loads it into the person's countdown `+0x70` in every chop the engine has —
# `movzx ax, [edx*2 + 0x5a707d]` then `mov [reg+0x70], ax` at 0x4342d2
# (command 7), 0x4960fd (crew job 3, the footprint clear) and 0x496a31 (crew
# job 7, the hauler); popxref finds those three and no others — and the wood
# moves only when it reaches zero. 20 for every unit that can hold an axe.
const CHOP_TURNS_DEFAULT := 20


func person_chop_turns(subtype: int) -> int:
	var r = persons.get(str(subtype), null)
	if typeof(r) != TYPE_DICTIONARY or String(r.get("raw", "")).length() < 0x1a * 2:
		return CHOP_TURNS_DEFAULT
	return String(r["raw"]).substr(0x19 * 2, 2).hex_to_int()


func name_of(subtype: int) -> String:
	var r := rec(subtype)
	return String(r.get("name", "")) if not r.is_empty() else ""


# `person_type[+0x12]` — what one turn of hammering at an enemy building puts
# into its damage accumulator, `>> 2`: FUN_00409140 reads the
# byte at 0x5a7076 + 50*subtype and shifts it (0x40915e). No constant.dat binding targets
# it, so the compiled byte is the live one: brave 30, warrior 50, preacher 30,
# spy 30, firewarrior 65, shaman 40 (docs/engine/guard-tower.md §6).
func person_building_damage(subtype: int) -> int:
	var r = persons.get(str(subtype), null)
	if typeof(r) != TYPE_DICTIONARY or String(r.get("raw", "")).length() < 0x13 * 2:
		return 0
	return String(r["raw"]).substr(0x12 * 2, 2).hex_to_int()


# `typerec[+0x22]` (a signed word at 0x5a724a + 76*subtype) — how far from the
# building's FRONT point an attacker goes to strike it (FUN_0051a2a0 a8 0x17,
# `FUN_004e6a70(&front, rand & 0x7ff, typerec[+0x22])`). 256 for the three
# dwellings, 32 for the guard tower, 512 for the temple and the trainers.
func strike_offset(subtype: int) -> int:
	var r := rec(subtype)
	if r.is_empty() or String(r.get("raw", "")).length() < 0x24 * 2:
		return 0
	var raw := String(r["raw"])
	var v := raw.substr(0x22 * 2, 2).hex_to_int() | (raw.substr(0x23 * 2, 2).hex_to_int() << 8)
	return v - 0x10000 if v >= 0x8000 else v


# FUN_0040b170, a building thing's shape `+0x63` at its creation (oracle
# `bldg_variant`; level1_hut_race.md §17). A type with `typerec[+0x49] & 0x20`
# (the three huts) draws the game RNG once (the People.rand step) and takes
# `rng % 3`: 1 -> 0x77, 2 -> 0x83, else 0x6b, plus `(char) typerec[+0x33]` and
# `(char) owner * 3`. Any other type takes `typerec[+0x00]`, plus the owner when
# `typerec[+0x49] & 0x40`, and draws nothing. Returns [shape, seed after].
func shape_at_create(seed: int, subtype: int, owner: int) -> Array:
	var f49 := raw_u16(subtype, 0x48, 0) >> 8
	var own := owner - 256 if owner >= 128 else owner
	if (f49 & 0x20) != 0:
		var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
		seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
		var base := 0x6b
		match seed % 3:
			1: base = 0x77
			2: base = 0x83
		var sz := raw_u16(subtype, 0x33, 0) & 0xff
		if sz >= 128:
			sz -= 256
		return [base + sz + own * 3, seed]
	var shape := raw_u16(subtype, 0, 0)
	if shape >= 0x8000:
		shape -= 0x10000
	if (f49 & 0x40) != 0:
		shape += own
	return [shape, seed]


# The dwelling VARIANT a shape from shape_at_create carries (0, 1, 2 for bases
# 0x6b, 0x77, 0x83 — ModelIds' dwelling_variant_bases order), or -1.
func dwelling_variant_of(shape: int, subtype: int, owner: int) -> int:
	var own := owner - 256 if owner >= 128 else owner
	var sz := raw_u16(subtype, 0x33, 0) & 0xff
	match shape - sz - own * 3:
		0x6b: return 0
		0x77: return 1
		0x83: return 2
	return -1


# --- the vehicle yards (docs/engine/decodes/vehicles.md 2.1) -----------------

# A little-endian word out of the type record's raw bytes (the converter keeps
# them as a hex string, `raw`). `fallback` for an unconverted install.
func raw_u16(subtype: int, off: int, fallback: int) -> int:
	var h := String(rec(subtype).get("raw", ""))
	if h.length() < (off + 2) * 2:
		return fallback
	return h.substr(off * 2, 2).hex_to_int() | (h.substr((off + 1) * 2, 2).hex_to_int() << 8)


# `typerec[+0x48] & 0x40` — the building think's third bit, FUN_00406600.
func is_vehicle_yard(subtype: int) -> bool:
	return getb(subtype, "vehicle_yard", subtype >= 13 and subtype <= 16)


# `typerec[+0x48] & 0x200`: a BOAT yard (13/14). FUN_00406600's `ebp` is the
# complement — 1 for a balloon yard.
func is_boat_yard(subtype: int) -> bool:
	return (geti(subtype, "flags", 0x204ade if subtype <= 14 else 0x2048de) & 0x200) != 0


# `typerec[+0x24]`: how far from the slip a lodger stands to work (FUN_004da5b0,
# state 0x30) — 128 units for every yard.
func yard_walk(subtype: int) -> int:
	return raw_u16(subtype, 0x24, 128)


# `typerec[+0x26]`: the launch height (FUN_004fc200, FUN_00406600) — 70 for a
# boat house, 116 for a balloon hut.
func yard_launch_height(subtype: int) -> int:
	return raw_u16(subtype, 0x26, 70 if subtype <= 14 else 116)
