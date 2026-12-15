extends RefCounted
#
# GUARD-TOWER COVERAGE — what a manned tower SEES. docs/engine/guard-tower.md
# section 12 (DECODED 2026-10-21b, D3DPopTB.exe).
#
# Three per-cell, per-tribe bits, rebuilt at the TAIL of a turn and only for the
# tribes whose towers changed (`byte [0x96eace]`, bit 1 << owner, set when a
# person enters a type-4 building, leaves one, or one is torn down):
#
#   seen     cell[+0xb] bits 4..7 — "p's manned tower sees this cell". The
#            minimap RADAR: FUN_004f1370 lets an enemy thing show on the local
#            player's minimap on such a cell.
#   spy      cell[+0xf] bits 0..3 — "p's tower holds a SPY". FUN_004f1280 hides
#            tribe p's things on those cells from OTHER players' minimaps.
#   warrior  cell[+0xc] bits 4..7 — "p's tower holds a WARRIOR". The battle-
#            alarm drum (FUN_004f0e00) beats four times per 32 turns when the
#            alert cell is covered, once otherwise.
#
# The engine packs the four tribes into one byte per field; here each kind is
# four PackedByteArrays (one per tribe, 0/1 per cell) so a rebuild clears a
# tribe with one fill(). The semantics are the engine's.
#
# THE RADIUS, FUN_0040b450, held case for case by oracle `tower_radius`:
#
#   for each occupant slot with a live person O:
#       b = byte[0x5a7082 + 50 * O.subtype]       ; person-type +0x0e, patched
#                                                 ; by constant.dat *_DT_RADIUS
#       t = ((z << 16) sar 10) * 50 idiv 100      ; = 32 * z exactly
#       r = b + ((t * b) sar 16)                  ; OVERWRITES — the last wins
#
# `sar`, not a divide: a negative z floors toward minus infinity.

const PopWorld = preload("res://sim/World.gd")
const Person = preload("res://sim/Person.gd")

const SPY := 5
const WARRIOR := 3
const BUILDING_TOWER := 4

# FUN_0049a2f0(2, 0, 0, r) is rings 0..r of MWSEARCH.DAT; the table holds 32.
const MAX_RING := 31

# 0 seen, 1 spy, 2 warrior; each [tribe] -> PackedByteArray(CELLS).
var cover: Array = []


func _init() -> void:
	for kind in range(3):
		var per: Array = []
		for _t in range(4):
			var a := PackedByteArray()
			a.resize(PopWorld.CELLS)
			per.append(a)
		cover.append(per)


# The base radius for a person subtype: constant.dat's *_DT_RADIUS when it names
# one (the binding table patches person-type +0x0e), else the compiled byte.
# Subtypes 0, 1, 8, 9 have none (0).
static func base_radius(subtype: int, constants = null) -> int:
	if not Person.DT_RADIUS_NAME.has(subtype):
		return 0
	var compiled := int(Person.TYPE_TABLE[subtype]["dt_radius"])
	if constants != null and constants.has_method("geti"):
		return int(constants.geti(Person.DT_RADIUS_NAME[subtype], compiled))
	return compiled


# FUN_0040b450. `subtypes` = the subtype of each LIVE occupant, slot order
# (the caller drops dead / absent slots); `z` the tower's altitude.
static func radius(subtypes: Array, z: int, constants = null) -> int:
	var r := 0
	for s in subtypes:
		var b := base_radius(int(s), constants)
		var t := z * 32
		r = b + ((t * b) >> 16)
	return r


# The same radius in the shape the overview needs (FUN_004367c0's loop is this
# formula): one occupant's base radius and the tower's altitude.
static func radius_one(b: int, z: int) -> int:
	return b + (((z * 32) * b) >> 16)


# Battle-alarm drum cadence (FUN_004f0e00, 0x4f0edf..0x4f0f54): sound 0x23 on
# turns whose `turn & 0x1f` is 0 — and, when the alert cell is covered by the
# local player's WARRIOR tower, also on 28, 24 and 20. The uncovered beat also
# waits for event 0x23's last instance to end; the alarm that drives it is
# sim/BattleAlarm.gd (docs/engine/decodes/battle_alarm.md).
static func drum_beats(turn: int, warrior_covered: bool) -> bool:
	var m := turn & 0x1f
	if m == 0:
		return true
	return warrior_covered and (m == 28 or m == 24 or m == 20)


# Live occupant subtypes of a building record (its `lodgers`; a slot the sim
# never recorded a person for is not a live thing and is skipped).
static func occupant_subtypes(b: Dictionary) -> Array:
	var out: Array = []
	for p in b.get("lodgers", []):
		if p != null and p is Dictionary:
			out.append(int(p.get("subtype", 0)))
	return out


# FUN_00502090(mask): clear the masked tribes' bits everywhere, then walk each
# masked tribe's MANNED guard towers and light rings 0..r round each.
func rebuild(items: Dictionary, mask: int, constants = null) -> void:
	for p in range(4):
		if (mask & (1 << p)) == 0:
			continue
		for kind in range(3):
			# Packed arrays are values: clear, then store back.
			var a: PackedByteArray = cover[kind][p]
			a.fill(0)
			cover[kind][p] = a
	# Idle preloads Buildings, which owns this: resolve it at run time (a
	# preload here would be a cycle).
	var rings: Array = load("res://sim/Idle.gd").rings()
	for id in items:
		var b: Dictionary = items[id]
		if int(b["subtype"]) != BUILDING_TOWER:
			continue
		var p := int(b["owner"])
		if p < 0 or p > 3 or (mask & (1 << p)) == 0:
			continue
		if int(b.get("occupants", 0)) == 0:
			continue
		var subs := occupant_subtypes(b)
		var r := radius(subs, int(b.get("z", 0)), constants)
		if r <= 0:
			continue
		var spy := subs.has(SPY)
		var warrior := subs.has(WARRIOR)
		var seen: PackedByteArray = cover[0][p]
		var spyc: PackedByteArray = cover[1][p]
		var war: PackedByteArray = cover[2][p]
		# (these are copies; stored back below)
		var gx := int(b["gx"])
		var gy := int(b["gy"])
		for ring_r in range(mini(r, MAX_RING) + 1):
			for off in rings[ring_r]:
				var i := PopWorld.wrapc(gy + off.y) * PopWorld.SIZE + PopWorld.wrapc(gx + off.x)
				seen[i] = 1
				if spy:
					spyc[i] = 1
				if warrior:
					war[i] = 1
		cover[0][p] = seen
		cover[1][p] = spyc
		cover[2][p] = war


func _idx(c: Vector2i) -> int:
	return PopWorld.wrapc(c.y) * PopWorld.SIZE + PopWorld.wrapc(c.x)


# cell[+0xb] & (1 << (p + 4))
func seen_by(tribe: int, c: Vector2i) -> bool:
	return tribe >= 0 and tribe < 4 and cover[0][tribe][_idx(c)] != 0


# cell[+0xf] & (1 << p)
func spy_cloaked(tribe: int, c: Vector2i) -> bool:
	return tribe >= 0 and tribe < 4 and cover[1][tribe][_idx(c)] != 0


# FUN_00403860's territory clear for a building with NO owner (byte +0x2f =
# 0xff, `movsx` -> -1): FUN_004f6cc0 clears `1 << (owner + 4)` = 1 << 3 over
# the disc, which is tribe 3's SPY bit, not a territory bit (guard-tower.md
# 12.3, decodes/worship.md "The Vault's teardown"). It stays clear until tribe
# 3's coverage is next rebuilt (its towers change).
func clear_spy_cells(tribe: int, cells: Array) -> void:
	if tribe < 0 or tribe >= 4:
		return
	for c in cells:
		cover[1][tribe][_idx(c)] = 0


# cell[+0xc] & (1 << (p + 4))
func warrior_covered(tribe: int, c: Vector2i) -> bool:
	return tribe >= 0 and tribe < 4 and cover[2][tribe][_idx(c)] != 0


# FUN_004f1370's verdict for a thing of `owner` at `c` on `local`'s minimap:
# own things always show; an enemy shows on cells `local`'s manned tower sees,
# and elsewhere only on `local`'s own territory (`in_territory`, a Callable
# (tribe, cell) -> bool; the territory mark is the AI base map).
func radar_shows(local: int, owner: int, c: Vector2i, in_territory: Callable) -> bool:
	if owner == local:
		return true
	if seen_by(local, c):
		return true
	return in_territory.is_valid() and bool(in_territory.call(local, c))
