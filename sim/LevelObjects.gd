extends RefCounted
#
# The level's object list — what actually stands on the map when a level opens.
#
# Records live at 0x14000 + 64 with a 55-byte stride and run to the LAST
# NON-ZERO BYTE of the file, so the final record can be short and must be read
# zero-padded. See docs/formats/level-dat.md; tools/dump_objects.py is the
# independent Python decode this is checked against.
#
#   +3  model within the category
#   +4  category  (1 people, 2 buildings, 5 scenery, 6 site marker)
#   +5  owner     (0..3 tribes, 255 unowned)
#   +6  u16 world X, cell = value >> 9   (512 sub-units per cell, wraps)
#   +8  u16 world Y, likewise
#
# +10..+41 is a UNION keyed on the CATEGORY byte, which is how the engine
# itself reads it (apply_object_state at 0x485b00 in D3DPopTB.exe switches on
# +4 through a 7-entry jump table). The two arms this file needs:
#
#   buildings  u32 @ +10  ANGLE, 2048 units to a full turn
#   scenery    u16 @ +13  ANGLE, same units, a different arm of the union
#
# Both go through the same `>> 9` in the engine into the same placement
# parameter, which is what identifies the scenery one as an angle rather than
# the tree variant it was previously taken for. See docs/formats/level-dat.md.
#
# Category 6 is a SITE: two records sharing one cell (a 6/6 owned by player 0
# and a 2/6 owned by nobody) that accompany a stone head or the Vault. They are
# markers on a structure that already has its own record, so drawing them would
# double it — callers want `props()`, which drops them. The 2/6 half is a
# GRANT — what praying at that structure gives you.

const BASE := 0x14000 + 64
const STRIDE := 55

const CAT_PERSON := 1
const CAT_BUILDING := 2
const CAT_VEHICLE := 4
const CAT_SCENERY := 5
const CAT_SITE := 6

const OWNER_NONE := 255

# Category 7 is T_EFFECT and 9 is T_SHAPE (Populous.dll's thing-type enum,
# level-dat.md "Object types 6 and 7"). 6 is T_GENERAL, i.e. CAT_SITE above.
const CAT_EFFECT := 7
const CAT_SHAPE := 9
const SITE_BUILDING_ADD_ON := 9

# Record +3 when +4 == 6 (T_GENERAL); mirrors tools/level_layers.GENERAL_MODELS.
const GENERAL_MODELS := {1: "LIGHT", 2: "DISCOVERY", 3: "DEBUG_STATIC",
	4: "DEBUG_FLYING", 5: "DEBUG_FLAG", 6: "TRIGGER",
	7: "VEHICLE_CONSTRUCTION", 8: "MAPWHO_THING", 9: "BUILDING_ADD_ON",
	10: "DISCOVERY_MARKER"}

# Record +3 when +4 == 7 (T_EFFECT): the EFFECT ID (thing +0x2b, the index of
# the create dispatcher 0x509c10), NOT a model. Mirrors
# tools/level_layers.EFFECT_IDS. 31 = FLATTEN is DECODED from the exe: spell
# 15's spell-table record lists effect 31, and 0x509c10's case 31 (0x509ec7)
# calls the Flatten create 0x5126a0 (docs/formats/level-dat.md).
const EFFECT_IDS := {5: "BURN_CELL_OBSTACLES", 15: "VOLCANO",
	17: "LIGHTNING_BOLT", 18: "SWAMP", 19: "ANGEL_OF_DEATH", 22: "FIRESTORM",
	23: "EROSION", 24: "LAND_BRIDGE", 26: "EARTHQUAKE", 30: "LIGHTNING",
	31: "FLATTEN", 34: "LAVA_FLOW", 39: "EXPLOSION_2",
	51: "REIN_ROCK_DEBRIS", 56: "MUCH_SIMPLER_BLAST", 58: "CONVERSION_FLASH",
	60: "SPARKLE", 61: "SMALL_SPARKLE", 65: "SPLASH", 71: "BIG_SPARKLE",
	75: "BLDG_SMOKE_2_PARTIAL", 79: "FIRESTORM_SMOKE", 81: "REVEAL_FOG_AREA",
	82: "SHIELD", 83: "BOAT_HUT_REPAIR", 85: "SWAMP_MIST", 87: "BLOODLUST",
	88: "TELEPORT", 89: "ATLANTIS_SET", 90: "ATLANTIS_INVOKE",
	91: "STATUE_TO_AOD", 92: "FILL_ONE_SHOTS"}
const EFFECT_LAND_BRIDGE := 24
const EFFECT_LIGHTNING_BOLT := 17
const EFFECT_REVEAL_FOG_AREA := 81
const EFFECT_BOAT_HUT_REPAIR := 83

# A full turn in the file's angle units. The engine divides by 512 to get a
# building's four-way facing (`sar eax, 9` at 0x484f86), so a quarter turn is
# 512 and a whole one 2048.
const ANGLE_TURN := 2048

# The grant record's "what does this give you" byte holds a pop.h thing TYPE.
# Category 6's two record kinds: the DISCOVERY (a grant) and the TRIGGER.
const SITE_DISCOVERY := 2
const SITE_TRIGGER := 6

const GRANT_BUILDING := 2
const GRANT_GENERAL := 6
const GRANT_SPELL := 11
# ...and its availability byte is pop.h's three-value enum, which is exactly
# the gold / grey distinction the spell panel draws.
const AVAIL_PERMANENT := 1
const AVAIL_LEVEL := 2
const AVAIL_ONCE := 3

# Identified on level 1 against the original (docs/formats/level-dat.md).
const PERSON_BRAVE := 2
const PERSON_SHAMAN := 7
const BUILD_HUT_BASIC := 1
const BUILD_HUT_UPGRADED := 3
# The DRUM TOWER: `PUT_PERSON_IN_DT`'s building search is literally
# `cmp byte [thing+0x2b], 4` (0x004f3454), and the engine's building table at
# 0x5a7228 gives subtype 4 shape 79 = obj117, the four-tribe drum tower family.
const BUILD_DRUM_TOWER := 4
# (The warrior hut, subtype 7, is BuildingTypes.WARRIOR_HUT: the building table
# is where the trainers live, so there is one name for it, not two.)
const BUILD_VAULT := 18
const SCENERY_STONE_HEAD := 9
const SCENERY_SMALL_TREE := 1


# FUN_00485b00's PERSON arm (0x485b1f..0x485b9a, ai_worship_residue.md section 3,
# oracle aiw_base_point): a level SHAMAN record (subtype 7) stores her position
# into her owner's `+0x5a2` word as the x and y half-cell bytes
# `(x >> 8 & 0xfe) | (y >> 8 & 0xfe) << 8` (x, y the 16-bit positions); any other
# subtype leaves the word, and the last shaman record for an owner wins. This is
# `GameAISim._base_cell`'s `_home_5a2` (Main's shaman_home holds its cell).
static func base_point_word(subtype: int, x: int, y: int, before: int) -> int:
	if subtype != 7:
		return before
	return ((x >> 8) & 0xfe) | (((y >> 8) & 0xfe) << 8)


# The CELL a +0x5a2 word names (each byte is 2 per cell).
static func base_point_cell(word: int) -> Vector2i:
	return Vector2i((word & 0xff) >> 1, ((word >> 8) & 0xff) >> 1)


static func parse(path: String) -> Array:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return []
	var d := f.get_buffer(f.get_length())
	f.close()
	if d.size() <= BASE:
		return []
	var last := d.size() - 1
	while last >= 0 and d[last] == 0:
		last -= 1
	var out := []
	var p := BASE
	while p <= last:
		var used := false
		for k in range(STRIDE):
			if p + k <= last and d[p + k] != 0:
				used = true
				break
		if used:
			var b := func(i: int) -> int: return d[i] if i <= last else 0
			var cat: int = b.call(p + 4)
			var rx: int = b.call(p + 6) | (b.call(p + 7) << 8)
			var ry: int = b.call(p + 8) | (b.call(p + 9) << 8)
			var o := {
				"type": b.call(p + 3),
				"cat": cat,
				"owner": b.call(p + 5),
				"x": rx >> 9,
				"y": ry >> 9,
				# The raw u16 position — a Discovery is created exactly here.
				"px": rx,
				"py": ry,
				"angle": 0,
				# The engine's 1-based LOAD SLOT: record k of the fixed 2000-slot
				# array (tools/dump_objects.py `object_slots`). Trigger records
				# name the things they clone by this number (+16..+35).
				"slot": (p - BASE) / STRIDE + 1,
			}
			if cat == CAT_BUILDING:
				o["angle"] = (b.call(p + 10) | (b.call(p + 11) << 8) \
					| (b.call(p + 12) << 16) | (b.call(p + 13) << 24)) % ANGLE_TURN
			elif cat == CAT_SCENERY:
				o["angle"] = (b.call(p + 13) | (b.call(p + 14) << 8)) % ANGLE_TURN
				# Byte +18 is the model id of Top/Sub Level Scenery (subtypes
				# 18/19): apply_object_state 0x485c4f -> thing+0x8f. Every
				# shipped record says 44 / 39 (the table defaults).
				o["model_id"] = b.call(p + 18)
				# A stone head (5/9): record byte +15 is the loader's `thing+0x8b`
				# (0x485c0d, the subtype-9 arm of the 0x485dd4 switch). The tip
				# routine reads it (0x4f10c2): 1/2/3 name levl2079's Spells /
				# Building / Fighting tutorial obelisk (lang 891/892/893).
				if int(o["type"]) == 9:
					o["head_tag"] = b.call(p + 15)
			elif cat == CAT_EFFECT:
				# +3 is the effect id. The two u16s at +10 / +14 are the loader's
				# thing +0x57 / +0x59 (0x485da0): a SECOND POINT in raw world
				# units (512 per cell, file frame) for the effects whose think
				# reads one - LAND_BRIDGE's far end (8 cells off, Chebyshev),
				# LIGHTNING_BOLT's foot (the record's own position). Zero for
				# every other effect that occurs.
				o["p2x"] = b.call(p + 10) | (b.call(p + 11) << 8)
				o["p2y"] = b.call(p + 14) | (b.call(p + 15) << 8)
			elif cat == CAT_SITE and o["type"] == SITE_DISCOVERY:
				# The grant half of a site pair. +10 names a pop.h thing type,
				# +11 the id inside it, +12 how long you keep it.
				o["grant_type"] = b.call(p + 10)
				o["grant_model"] = b.call(p + 11)
				o["availability"] = b.call(p + 12)
				# +13: 1 = granted the moment a trigger clones it (160 of 162
				# shipped); +14..17 the amount of a mana grant.
				o["auto_grant"] = b.call(p + 13)
				o["amount"] = b.call(p + 14) | (b.call(p + 15) << 8) \
					| (b.call(p + 16) << 16) | (b.call(p + 17) << 24)
			elif cat == CAT_SITE and o["type"] == SITE_TRIGGER:
				# THE TRIGGER (6/6) that runs worship — loader 0x485d00,
				# docs/engine/decodes/worship.md §3.1.
				o["trig_type"] = b.call(p + 10)
				o["radius"] = b.call(p + 11)
				o["rand_gate"] = b.call(p + 12)
				var u: int = b.call(p + 13)
				o["uses"] = u - 256 if u >= 128 else u          # s8
				o["need"] = b.call(p + 14) | (b.call(p + 15) << 8)   # N
				var refs: Array = []
				for i in range(10):
					refs.append(b.call(p + 16 + 2 * i) | (b.call(p + 17 + 2 * i) << 8))
				o["refs"] = refs
				var t: int = b.call(p + 36) | (b.call(p + 37) << 8)
				o["threshold"] = t - 65536 if t >= 32768 else t   # s16
				o["start_inactive"] = b.call(p + 38)
				o["to_leader"] = b.call(p + 39)
				o["growth"] = b.call(p + 40) | (b.call(p + 41) << 8)
			out.append(o)
		p += STRIDE
	return out


# "GENERAL/TRIGGER", "EFFECT/LAND_BRIDGE"... - the engine's name for a record.
static func describe(o: Dictionary) -> String:
	var cat := int(o["cat"])
	if cat == CAT_SITE:
		return "GENERAL/" + String(GENERAL_MODELS.get(int(o["type"]), "?"))
	if cat == CAT_EFFECT:
		return "EFFECT/" + String(EFFECT_IDS.get(int(o["type"]), "?"))
	return ""


# The loader's per-record special cases (D3DPopTB 0x484f0e..0x484ffa), applied
# to a PARSED list before anything is created. Returns a new list:
#   * TRIGGER (6/6) and REVEAL_FOG_AREA (7/0x51) have their owner forced to 0
#     (after the player-count test below, which reads the file's owner);
#   * skipped outright: type 9 (SHAPE), BUILDING_ADD_ON (6/9), BOAT_HUT_REPAIR
#     (7/0x53), and any record whose owner read as a SIGNED byte is >= the
#     level's player count (255 reads as -1 and passes).
# NOT modelled, named: type 3 (CREATURE) skipped when [0x89c661] & 8, and the
# shaman owner remap / wild-man conversion under the same flag.
# `player_count` is the .hdr byte +0x58; pass a negative one to skip that test.
static func loader_rules(objs: Array, player_count: int) -> Array:
	var out := []
	for o in objs:
		var cat := int(o["cat"])
		var ty := int(o["type"])
		if cat == CAT_SHAPE:
			continue
		if cat == CAT_SITE and ty == SITE_BUILDING_ADD_ON:
			continue
		if cat == CAT_EFFECT and ty == EFFECT_BOAT_HUT_REPAIR:
			continue
		# The player-count test reads the FILE's owner, and only then are the
		# forced owners written: `cmp edx, eax ; jge` at 0x484f06 comes before
		# `mov [esi+1], bl` at 0x484f19 / 0x484f27 (oracle `level_owner_counts`).
		# No shipped record tells the two orders apart (a test pins that).
		if player_count >= 0 and _signed_owner(int(o["owner"])) >= player_count:
			continue
		if (cat == CAT_SITE and ty == SITE_TRIGGER) \
				or (cat == CAT_EFFECT and ty == EFFECT_REVEAL_FOG_AREA):
			o["owner"] = 0
		out.append(o)
	return out


static func _signed_owner(ow: int) -> int:
	return ow - 256 if ow >= 128 else ow


# The loader's per-owner tally, D3DPopTB 0x484f2a..0x484f35, and what it is
# for: after the object blocks are read, every slot whose tally is ZERO gets
# its elimination marker set to 0x61 (`cmp [eax], 0 ; jne ; mov [ecx], 0x61`
# at 0x485137, ecx = 0x89db11 = player 0's +0x949, stride 0xc65). That is
# Victory.MARK_ABSENT.
#
# Every non-empty record (category byte != 0) whose file owner, read SIGNED,
# is below the player count is counted, after the two forced owners
# (TRIGGER 6/6, REVEAL_FOG_AREA 7/0x51 -> 0) and BEFORE the skips that drop
# SHAPE, BUILDING_ADD_ON and BOAT_HUT_REPAIR — so those still count. Owner 255
# is never counted. Pass the RAW parse() list (loader_rules rewrites owners).
# `player_count` is the .hdr byte +0x58 (the engine's [0x96eabf], equal to
# [0x96eac0] in single player); a negative one skips the test, as above.
static func owner_counts(objs: Array, player_count: int) -> Array:
	var counts := [0, 0, 0, 0]
	for o in objs:
		var cat := int(o["cat"])
		if cat == 0:
			continue                 # 0x484edc: an empty record is skipped
		var ty := int(o["type"])
		var ow := _signed_owner(int(o["owner"]))
		if player_count >= 0 and ow >= player_count:
			continue
		if (cat == CAT_SITE and ty == SITE_TRIGGER) \
				or (cat == CAT_EFFECT and ty == EFFECT_REVEAL_FOG_AREA):
			ow = 0
		# 0x484f2d: owner 0xff is not counted. Any other negative owner would
		# index below the array in the engine; no shipped record has one.
		if ow >= 0 and ow < 4:
			counts[ow] += 1
	return counts


# The grants a level hands out — a stone head or a Vault of Knowledge gives its
# co-located grant when used. Availability is why the panel draws some tiles
# gold and some grey: PERMANENT keeps regenerating, ONCE does not.
static func grants(objs: Array) -> Array:
	var out := []
	for o in objs:
		if o["cat"] == CAT_SITE and o["type"] == 2:
			out.append(o)
	return out


# Everything that should be DRAWN as a standing prop — buildings and scenery,
# without the site markers that would double-draw a stone head or the Vault.
static func props(objs: Array) -> Array:
	var out := []
	for o in objs:
		if o["cat"] == CAT_BUILDING or o["cat"] == CAT_SCENERY:
			out.append(o)
	return out


# The level's VEHICLE records (thing type 4): +3 is the vehicle subtype (1/2
# boat, 3/4 airship), +5 the owner, +6/+8 the position; +10..+41 is all zero
# (type 4 has no state arm in apply_object_state). The loader hands them to the
# generic creator 0x4ed8a0 like every record (docs/formats/level-dat.md,
# "Vehicle records"). Call after loader_rules.
static func vehicles(objs: Array) -> Array:
	var out := []
	for o in objs:
		if o["cat"] == CAT_VEHICLE:
			out.append(o)
	return out


static func people(objs: Array, owner := -1) -> Array:
	var out := []
	for o in objs:
		if o["cat"] == CAT_PERSON and (owner < 0 or o["owner"] == owner):
			out.append(o)
	return out
