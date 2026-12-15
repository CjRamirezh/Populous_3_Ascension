extends RefCounted
#
# levl####.hdr — the level's name and what it grants you.
#
# 616 bytes. The first SIXTEEN are four little-endian uint32, indexed by the
# game's own object ids from pop.h (docs/formats/game-constants.md):
#
#     +0x00  spells,    bit i == M_SPELL id i      (permanent, owned at start)
#     +0x04  buildings, bit i == M_BUILDING id i   AVAILABILITY_PERMANENT
#     +0x08  buildings, same bit order             AVAILABILITY_LEVEL
#     +0x0c  buildings, same bit order             AVAILABILITY_ONCE
#     +0x38  16 bytes, ASCII level name, NUL-padded
#
# These are the ENGINE's fields, not a fit to the data (2026-07-31). The header
# is read whole into 0x89b741 (0x4854c0 zeroes 0x9a dwords there first), and
# 0x42ca12 copies its first 56 bytes to 0x96070a — which 0x485e60 clears as
# 0x38 dwords, i.e. 4 players x 56 bytes. So the header's first 56 bytes ARE
# player 0's availability record, and 0x408dd0(id, player) reads that record at
# +4/+8/+12 and returns 1/2/3, exactly pop.h's AVAILABILITY_PERMANENT / _LEVEL
# / _ONCE. Full trace, and the checks it survived: docs/formats/level-hdr-masks.md.
#
# What the masks mean is AVAILABILITY AT LEVEL START — what you own from the
# first frame. Stone Heads, totems and Vaults grant more during play by writing
# the LEVEL and ONCE masks at runtime (0x408e90), which is why those two are
# zero in all 82 shipped headers.

const SIZE := 616
const NAME_OFFSET := 0x38
const NAME_LENGTH := 16

# pop.h's AVAILABILITY_*, and what 0x408dd0 returns.
const AVAIL_NONE := 0
const AVAIL_PERMANENT := 1
const AVAIL_LEVEL := 2
const AVAIL_ONCE := 3

# M_SPELL stops at 21 and M_BUILDING at 19, and each mask sets every bit ABOVE
# its last real id. The two padding boundaries therefore DIFFER — bit 22 for
# spells, bit 20 for buildings — which is a fact the file never states and the
# sharpest cheap check that these two fields are what they are said to be.
const SPELL_MAX_ID := 21
const BUILDING_MAX_ID := 19

# M_SPELL id -> our panel id. Ids absent here are spells with no panel slot:
# 1 Burn (cut from the game), 9 Ghost Army, 18 Armageddon, 20 Bloodlust,
# 21 Teleport (the last three are guest spells, not campaign content).
const SPELL_BY_ID := {
	2: "blast", 3: "lightning", 4: "tornado", 5: "swarm", 6: "invis",
	7: "hypno", 8: "firestorm", 10: "erode", 11: "swamp", 12: "landbridge",
	13: "aod", 14: "quake", 15: "flatten", 16: "volcano", 17: "convert",
	19: "shield",
}
# The guest spells (spells.json class 2), which have no slot of their own: the
# panel's guest cell (slot 0) holds whichever the level's discoveries name.
const GUEST_BY_ID := {18: "armageddon", 20: "bloodlust", 21: "teleport"}

# M_BUILDING id -> our panel id. The three hut SIZES all map to the one Hut
# slot, which is how the panel presents them. Ids 9-12 (Reconversion, Wall
# Piece, Gate, Curr OE Slot) and 18/19 (Vault of Knowledge, Prison) have no
# panel slot because the player does not place them.
const BUILDING_BY_ID := {
	1: "hut", 2: "hut", 3: "hut", 4: "guardtower", 5: "preacherhut",
	6: "spyhut", 7: "warriorhut", 8: "firewarriorhut",
	13: "boathut", 14: "boathut", 15: "balloonhut", 16: "balloonhut",
	17: "guardpost",
}

# The engine runs set_permanent(17, player) for EVERY player at level init
# (0x42caae), unconditionally and before anything reads the header's mask. So
# the Guard Post is available whatever the level says — which is exactly what
# The playtester reported from the game ("all buildings are here, the guard post is
# bottom left"), and why it shows on every building tab we have seen. Its mask
# bit is set in only 19 of the 25 campaign levels, so honouring the mask here
# would hide a building the original always offers. (The one exception is the
# TUTORIAL's panel, which hides the tile while the sim still owns it:
# panel_avail below, FUN_0040ab50.)
const ALWAYS_AVAILABLE_BUILDINGS := [17]

var level_name := ""
var spells: Array[String] = []
var buildings: Array[String] = []
var loaded := false

# The LANDSCAPE THEME, decoded 2026-07-29. One letter selects fourteen
# per-theme files (bl320, pal0, bigf0, fade0, cliff0, sky0, ghost0, al0,
# disp0, anibl0, bsclr0, baclr0, morph0, aniob0) — so this byte decides what
# the whole world looks like, ground and sky alike.
#
# Header +96 is `level_hdr_mem + 0x60`; the engine reads it at 0x426f43 and
# hands it to set_theme (0x42a500), which encodes 0..35 as '0'-'9','a'-'z'
# (0x42a39f) and patches the letter into fourteen filename slots
# (init_file_names, 0x42a140). Byte +97 is the OBJECTS world, and that is
# what validates the layout: all 42 campaign headers hold 0..7 there, inside
# the 0..8 range of the shipped OBJS0-* files, which the header never states.
const OFF_THEME := 96
const OFF_OBJS := 97

# --- Byte +89: WHICH COMPUTER-PLAYER SCRIPT THIS LEVEL RUNS -------------------
#
# `cpscr###.dat` / `cpatr###.dat`, and it is NOT the level number. `Main` used
# to derive `###` from the filename, which is right for fewer than half the
# campaign — level 1 runs script 10, level 2 runs 74, level 5 runs 58.
#
# The prediction the file never states, and the reason to believe this byte:
# every one of the 52 campaign headers whose byte +89 names a script names one
# that is actually SHIPPED — 52 of 52, against a 22.7% base rate for a random
# byte (58 scripts out of 256 possible values). The remaining 14 headers are
# expansion levels whose scripts ship in a separate set (`levluw/`), and they
# too name plausible ids in their own numbering (level 2119 -> 119, 2124 ->
# 124), so the rule does not break there — the files are simply elsewhere.
#
# The filename rule scores 32 of 66 on the same test, i.e. barely above chance,
# which is exactly the kind of "beats chance" decode CLAUDE.md warns not to
# accept.
#
# DECODED 2026-10-21 (ai_worship_residue.md §6, oracle aiw_cpatr_load): byte
# +88 is the PLAYER COUNT and computer player k+1 (k = 0 .. count-2) runs
# CPSCR/CPATR number byte[+89 + k] (FUN_00485660 0x4857d2, FUN_00486550
# 0x486590) — so +89 is player 1's only; 13 of the 42 headers give players 2/3
# a different script. The loader also ZEROES each CPATR's 48 attribute bytes
# (0x4858b7). Main still runs +89 for everyone and loads the attributes —
# brief B-AIW5.
const OFF_AI_SCRIPT := 89

# --- Bytes +100..+611: THE MARKER TABLE ---------------------------------------
#
# 256 markers, two bytes each (x, y). The engine keeps them at `0x0089b7a5`,
# which is `0x0089b741 + 100` — the same 616-byte header buffer whose byte +96
# is the theme, `fread` whole at 0x00485540 — and the savegame pair
# 0x004f2760/0x004f2780 copies exactly 0x80 dwords = 512 bytes, which is what
# fixes the COUNT at 256.
#
# UNITS ARE HALF-CELLS. Every consumer masks `& 0xfe` and shifts right by one
# (`0x004f5561`, and the reverse `>> 8 ; & 0xfe` at 0x004f3f27), so a marker
# addresses a whole cell and the low bit is never used. World position is
# `((byte & 0xfe) + 1) << 8` = cell*512 + 256, i.e. the cell's CENTRE.
#
# The data agrees, and that is a prediction the format never states: across the
# 67 shipped headers every one of the 3,065 marker bytes with a non-zero
# partner is EVEN, while the same headers' bytes 0..96 are 55% odd. A field
# that is masked before use has no reason to be authored even unless it really
# is half-cell coordinates.
#
# A MARKER AT (0,0) IS INDISTINGUISHABLE FROM AN UNSET ONE. The engine has no
# valid flag here — the sentinel it uses elsewhere is the id 0xFF, not the
# position — so this stores all 256 and lets a consumer decide. Do not invent a
# `defined` rule and then measure against it; that circularity is exactly what
# a skeptic pass caught in the decode this came from.
const OFF_MARKERS := 100
# The level's START CAMERA (ai-computer-player.md S.6, FUN_0041ba00): bytes 612
# and 613 are a cell in the markers' half-cell byte units, 614/615 a bearing
# 0..0x7ff. A zero word keeps the player's own view.
const OFF_START_CAM := 612
const OFF_START_BEARING := 614
const MARKER_COUNT := 256

# --- Bytes +20..+41: THE ONE-OFF SPELL CHARGES --------------------------------
#
# The header's first 56 bytes are player 0's availability record (see the mask
# section above: `0x42ca12` copies them to `0x96070a`, an array of four 56-byte
# per-player records). Bytes +0..+15 are the four masks this file already
# parses. Byte +20 + `M_SPELL` id is a per-spell BYTE whose LOW NIBBLE is how
# many one-off charges of that spell the player holds:
#
#   0x004c2b40(player, spell)   cl = byte[0x96071e + 56*player + spell]
#                               return cl & 0xf                    <- the getter
#   0x004c2b60(player, spell, n)  n clamped to 15, written into the low nibble
#   0x004c2c60(id, player)      clearing a spell also zeroes record +20 + id
#
# `0x96071e` is `0x96070a + 20`, so the getter's base IS this record at +20.
# That getter is the whole of `GET_NUM_ONE_OFF_SPELLS` (handler 0x00492860):
# the command evaluates a player and an `M_SPELL` id, calls it, and stores the
# nibble in the script's `$n`.
#
# THIS IS A DIFFERENT FIELD FROM `AVAIL_ONCE`. The +0x0c mask is a BUILDING
# availability class; these are per-SPELL charge counts. Both say "once", and
# conflating them would answer a spell question out of a building field.
#
# ZERO IN EVERY CAMPAIGN HEADER, which is what the byte count says the field
# is for: charges arrive during play (Vaults, Stone Heads — `0x4fb040`), not at
# level start. Eleven of the 67 shipped headers are non-zero here and all
# eleven are Undiscovered Worlds / multiplayer maps whose level NAME sits at
# byte +28 instead of +56; what that second layout is has not been decoded, so
# nothing here reads those bytes as charges with any confidence.
const OFF_SPELL_CHARGES := 20
const SPELL_CHARGE_COUNT := 22        # M_SPELL 0..21, the engine's `cmp al,0x15`

var theme := 0        # 0..35
var theme_letter := "0"
var objs_world := 0
var player_count := 0 # byte +0x58 (objectives.md): the object loader skips owners >= it
# bytes +0x5c..+0x5f: the alliance matrix, byte p bit q = tribe p treats q as
# an ally (docs/engine/decodes/alliances.md; copied whole into 0x9608b6 by
# 0x485f71). Self bits are dead; only levels 14, 19 and 2057 ally anyone.
var alliances: Array = [1, 2, 4, 8]
var flags := 0        # byte +0x62 (98): bit 0 USE_FOG, bit 1 SHAMAN_OMNI (visibility.md §1)
var use_fog := false  # flags bit 0 — fog of war is ON for this level
var shaman_omni := false  # flags bit 1 — SHAMAN_OMNI (spell-cast-orders.md)
var ai_scripts: Array = []   # bytes +0x59..: computer player k+1's CPSCR/CPATR number, k < player_count-1
var ai_script := 0   # byte +89: cpscr###/cpatr### for this level, 0 = none
var markers: Array = []   # Vector2i CELL positions, index = marker id
var start_cam_cell := Vector2i(-1, -1)   # FILE cell, (-1, -1) = keep the player's view
var start_bearing := -1                  # 0..0x7ff, -1 = keep
# Player 0's one-off spell charges, index = M_SPELL id, already masked to the
# low nibble the engine returns.
var spell_charges: PackedByteArray = PackedByteArray()


# Out of range has NO letter. Without this a bad byte yields '{' or '/', which
# would be patched into fourteen filenames and fail as a silent missing-asset
# fallback rather than as an error. Guarded after the merge of 2026-07-30, where
# a test from the other branch caught it.
static func theme_to_letter(n: int) -> String:
	if n < 0 or n > 35:
		return ""
	# Exactly the engine's encoding at 0x42a39f.
	if n < 10:
		return String.chr(48 + n)
	return String.chr(87 + n)


# Raw masks, for anything that wants ids rather than panel names.
var spell_mask := 0
var building_permanent := 0
var building_level := 0
var building_once := 0
# +0x10: the spells whose CHARGING starts switched off, bit `id - 1` — the
# player record is the header's first 56 bytes, so this lands on the dword
# FUN_004c2ba0 reads (0x96071a; docs/engine/mana.md §8). 0 in every shipped
# header: every owned spell starts charging.
var charge_off_mask := 0


func load_header(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var raw := f.get_buffer(SIZE)
	f.close()
	if raw.size() < SIZE:
		return false

	spell_mask = raw.decode_u32(0x00)
	building_permanent = raw.decode_u32(0x04)
	building_level = raw.decode_u32(0x08)
	building_once = raw.decode_u32(0x0c)
	charge_off_mask = raw.decode_u32(0x10)

	spells = _collect(SPELL_BY_ID, spell_mask)
	# What the panel offers is what 0x408dd0 would call available at all —
	# permanent, level or once — plus the ids the engine hard-codes.
	var placeable := building_permanent | building_level | building_once
	for id in ALWAYS_AVAILABLE_BUILDINGS:
		placeable |= 1 << int(id)
	buildings = _collect(BUILDING_BY_ID, placeable)
	level_name = _read_name(raw)
	theme = raw[OFF_THEME]
	ai_script = raw[OFF_AI_SCRIPT]
	player_count = raw[0x58]
	ai_scripts = []
	for k in range(clampi(player_count - 1, 0, 3)):
		ai_scripts.append(raw[0x59 + k])
	alliances = [raw[0x5c], raw[0x5d], raw[0x5e], raw[0x5f]]
	flags = raw[0x62]
	use_fog = (flags & 1) != 0
	shaman_omni = (flags & 2) != 0
	markers = []
	for i in range(MARKER_COUNT):
		var bx := raw[OFF_MARKERS + 2 * i]
		var by := raw[OFF_MARKERS + 2 * i + 1]
		markers.append(Vector2i((bx & 0xfe) >> 1, (by & 0xfe) >> 1))
	var sc := start_camera(raw)
	start_cam_cell = sc["cell"]
	start_bearing = int(sc["bearing"])
	spell_charges = PackedByteArray()
	spell_charges.resize(SPELL_CHARGE_COUNT)
	for i in range(SPELL_CHARGE_COUNT):
		spell_charges[i] = int(raw[OFF_SPELL_CHARGES + i]) & 0x0f
	theme_letter = theme_to_letter(theme)
	objs_world = raw[OFF_OBJS]
	loaded = true
	return true


# FUN_0041ba00's target (S.6): `word hdr[612] != 0` -> the focus is
# `((hdr[612] & 0xfe) << 8, (hdr[613] & 0xfe) << 8)` in position units, i.e.
# the cell `(byte & 0xfe) >> 1` per axis; `word hdr[614] != 0` -> that bearing.
# Returns {cell: Vector2i (file frame, (-1, -1) = none), bearing: int (-1 = none)}.
static func start_camera(raw: PackedByteArray) -> Dictionary:
	var cell := Vector2i(-1, -1)
	if raw.size() >= OFF_START_BEARING + 2:
		if raw.decode_u16(OFF_START_CAM) != 0:
			cell = Vector2i((raw[OFF_START_CAM] & 0xfe) >> 1, (raw[OFF_START_CAM + 1] & 0xfe) >> 1)
		var b := raw.decode_u16(OFF_START_BEARING)
		return {"cell": cell, "bearing": (b & 0x7ff) if b != 0 else -1}
	return {"cell": cell, "bearing": -1}


# Replace the four availability masks and recompute the panel lists — the
# campaign's start-of-level copy into 0x96070A (docs/formats/objectives.md),
# and an objective's reward ORing a bit in mid-level.
func apply_masks(spell_m: int, bperm: int, blevel := 0, bonce := 0) -> void:
	spell_mask = spell_m
	building_permanent = bperm
	building_level = blevel
	building_once = bonce
	spells = _collect(SPELL_BY_ID, spell_mask)
	var placeable := building_permanent | building_level | building_once
	for id in ALWAYS_AVAILABLE_BUILDINGS:
		placeable |= 1 << int(id)
	buildings = _collect(BUILDING_BY_ID, placeable)


# --- CAMPAIGN LEVEL START (docs/formats/level-hdr-masks.md, DECODED 2026-10-20)
#
# A campaign level starts from its OWN .hdr, not from anything carried: the
# engine copies the header's 56 bytes over the player record (0x42ca12), then
#   * strips the class-0 / guest spells, ids 0, 1, 18, 20, 21 (0x42cac1);
#   * on levels 16..21 ORs ONE spell carried between the two late branches into
#     the HEADER BUFFER first (0x485a06): Volcano on 16/17/20 if level 21 was
#     won, Angel of Death on 18/19/21 if level 20 was won;
#   * on levels > 5 switches CHARGING off for every owned spell and back on for
#     Blast and Convert (0x42b518).
# Charges all start at 0 (the header's nibbles). Objective rewards and
# Discoveries are mid-level only and never carry.
const STRIPPED_SPELL_BITS := (1 << 0) | (1 << 1) | (1 << 18) | (1 << 20) | (1 << 21)
const SP_BLAST := 2
const SP_CONVERT := 17
const SP_VOLCANO := 16
const SP_AOD := 13
const CHARGE_OFF_FIRST_LEVEL := 6       # `word [0x89c6dd] > 5`


# The owned-spell mask a campaign level starts with. `won(n)` -> level n won.
static func campaign_spell_mask(header_mask: int, level: int, won20: bool,
		won21: bool) -> int:
	var m := header_mask
	if level in [16, 17, 20] and won21:
		m |= 1 << SP_VOLCANO
	if level in [18, 19, 21] and won20:
		m |= 1 << SP_AOD
	return m & ~STRIPPED_SPELL_BITS


# The charging-off dword at level start (bit id-1 set = NOT charging).
static func campaign_charge_off(header_charge_off: int, owned: int,
		level: int) -> int:
	var off := header_charge_off
	if level >= CHARGE_OFF_FIRST_LEVEL:
		for b in range(32):
			if (owned >> b) & 1 == 1:
				off |= 1 << ((b - 1) & 31)
		off &= ~(1 << (SP_BLAST - 1))
		off &= ~(1 << (SP_CONVERT - 1))
	return off & 0xffffffff


# Apply the whole campaign start to a header loaded from the level's .hdr:
# spells and the charging switches. The building masks stay the header's own
# (the campaign's 0x12 seed must not reach the panel — it carries a Drum Tower
# level 1 does not offer).
func apply_campaign_start(level: int, won20: bool, won21: bool) -> void:
	var owned := campaign_spell_mask(spell_mask, level, won20, won21)
	charge_off_mask = campaign_charge_off(charge_off_mask, owned, level)
	# FUN_004c2c60 zeroes the stripped spells' whole charge bytes too (oracle
	# guest_clear): no guest charge survives the start, whatever a header holds.
	for s in range(mini(spell_charges.size(), 32)):
		if (STRIPPED_SPELL_BITS >> s) & 1 == 1:
			spell_charges[s] = 0
	apply_masks(owned, building_permanent, building_level, building_once)


# 0x408dd0(id, 0), from the header alone: which of pop.h's three availability
# kinds this level starts player 0 with for a building id. ONCE wins over
# PERMANENT wins over LEVEL, which is the engine's own precedence.
func building_availability(id: int) -> int:
	var bit := 1 << id
	if building_once & bit:
		return AVAIL_ONCE
	if building_permanent & bit:
		return AVAIL_PERMANENT
	if building_level & bit:
		return AVAIL_LEVEL
	return AVAIL_NONE


# The buildings tab's own availability, FUN_0040ab50 (D3D; popTB 0x435ec0),
# the only routine the tile update 0x49da40 asks: id 0x11 (the Guard Post)
# returns 0 while the TUTORIAL bit [0x89c668] & 4 is up (0x40ab56..0x40ab62),
# before the record is even read; every other id is the 0x408dd0 rule. Panel
# only — 0x40ab50 has no other caller, so the sim's 0x408dd0 still says the
# Guard Post is permanent (set_permanent at 0x42caae ran). DECODED 2026-11-17.
const PANEL_HIDDEN_IN_TUTORIAL := 17


static func panel_avail(id: int, code: int, tutorial: bool) -> int:
	if id == PANEL_HIDDEN_IN_TUTORIAL and tutorial:
		return AVAIL_NONE
	return code


# The panel's slot names after that filter.
static func panel_buildings(names: Array, tutorial: bool) -> Array:
	var out: Array = names.duplicate()
	if tutorial:
		out.erase(BUILDING_BY_ID[PANEL_HIDDEN_IN_TUTORIAL])
	return out


static func _collect(table: Dictionary, mask: int) -> Array[String]:
	var out: Array[String] = []
	for id in table:
		# Several ids map to one panel slot (the three hut sizes, the two boat
		# huts, the two airship huts), so any of them lights that slot once.
		if (mask >> int(id)) & 1 == 1 and not out.has(table[id]):
			out.append(table[id])
	return out


static func _read_name(raw: PackedByteArray) -> String:
	var end := NAME_OFFSET
	while end < NAME_OFFSET + NAME_LENGTH and raw[end] != 0:
		end += 1
	return raw.slice(NAME_OFFSET, end).get_string_from_ascii().strip_edges()
