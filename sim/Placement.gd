extends RefCounted
#
# WHERE A BUILDING MAY BE PLACED — FUN_004b9a20 and the two routines under it.
# Decoded in docs/formats/ground-markers.md §10 (2026-10-15); the per-cell test
# and the near-base ring are held to D3DPopTB.exe's own execution by the oracle
# fixtures gamedata/oracle/site_cell.json and near_base.json
# (tests/run_tests.gd `test_engine_oracle`).
#
#   * `site_cell` is FUN_0044ee50(player, cell, mask & 0xf8, subtype, ignore,
#     computer): blocking scenery, flags 0x4010000, an occupant on cell[+8],
#     corner relief <= BUILD_ALT_DIFF2, no other building or plan in the 3x3,
#     and a 3x3 of SOLID terrain classes.
#   * `near_base` is FUN_0044eca0: the PERIMETER of the square of Chebyshev
#     radius r round a cell holds an own finished building or own site cell.
#   * `evaluate` is FUN_004b9a20 / FUN_004b9190 mode 0: the 80-building cap,
#     the per-cell test on every SHAPES marker cell, the range rule (guard
#     towers, walls and gates exempt), blocking scenery on the outline, and the
#     door point.
#
# Trees and plants never block: only HEAD 9, RS_PILLAR 12, PORTAL 14, ISLAND 15,
# BRIDGE 16 and the types 18, 19 and 22 do (type flag 0x200000), and only on a
# marker or outline cell. The crew clears the rest.
#
# Rule c (fog: a human may not build on an unexplored cell) is modelled since
# 2026-10-20 (visibility.md §5.1); its option `[0x895da8] & 4` is the fog-of-war
# switch (set by 0x443865/0x443910). Rule b's cell flag 0x4000000 is DAMAGED
# LAND (PlacementProbe.FLAG_DAMAGED, ground-markers.md 10.3). NOT MODELLED,
# named: the wall piece's own rule (0x44ef87).

const PopWorld = preload("res://sim/World.gd")
const Probe = preload("res://sim/PlacementProbe.gd")

# Reason bits ORed into player[+0x93d]. FUN_004b9190 mode 0 clears bits
# 22..30 first (`and [ebp+0x93d], 0x803fffff` at 0x4b91ca); the reader is
# FUN_0049a070, the refusal message (`refusal_message` below). 0x1 is OURS: the
# engine refuses without setting any bit in exactly one place, the boat
# house's sea-cell test (0x44f20d), and a refusal still has to read as one.
const WHY_SILENT := 0x1
const WHY_NEAR_BASE := 0x400000     # evaluate(): the range test (0x4b98a3)
const WHY_OCCUPIED := 0x800000      # a building or plan on or beside the cell
const WHY_NOT_LAND := 0x1000000     # a SOLID 3x3 round the cell
const WHY_SITE := 0x4000000         # flag 0x10000, a reincarnation site's disc
const WHY_FLAG := 0x8000000         # cell flag 0x4000000, DAMAGED LAND (message 0x248)
const WHY_RELIEF := 0x10000000      # corner spread above BUILD_ALT_DIFF2
const WHY_SCENERY := 0x20000000     # blocking scenery on the cell
const WHY_FOG := 0x40000000         # PLF_BUILD_ERROR_FOG: an unexplored cell

# FUN_004b9a20's cap: `player[+0x925] + player[+0x929] < 80` (0x41b4c0).
const BUILDING_CAP := 80

# Scenery that blocks: the type flag 0x200000 at `0x5a79c4 + 24*sub`.
const BLOCKING_SCENERY := [9, 12, 14, 15, 16, 18, 19, 22]

const SUB_GUARD_TOWER := 4
const SUB_WALL := 10
const SUB_GATE := 11
const SUB_BOAT_HOUSE := 13       # 13 and 14 carry the sea-cell mask rule

var probe = null                 # a PlacementProbe
# constant.dat's P3CONST_BUILD_ALT_DIFF2, and the compiled BOAT_HUT_ALT_DIFF2
# (also 160; its binding has no constant.dat line - gamedata/building_types.json
# `bindings_without_a_constant`).
var build_alt_diff := 160
var boat_alt_diff := 160
# P3CONST_NEAR_BLDG_CELLS (constant.dat 3, compiled 1). The range test uses +1.
var near_bldg_cells := 3


func _init(p = null, constants = null) -> void:
	probe = p
	if constants != null:
		build_alt_diff = constants.geti("BUILD_ALT_DIFF2", build_alt_diff)
		near_bldg_cells = constants.geti("NEAR_BLDG_CELLS", near_bldg_cells)


static func blocks(scenery_sub: int) -> bool:
	return scenery_sub in BLOCKING_SCENERY


# --- ROTATING THE BUILDING WHILE PLACING — decoded 2026-10-16 -----------------
# (docs/formats/ground-markers.md §10.6.) SPACE, with no Shift, Ctrl or Alt
# held, while a building tile is armed (pointer mode 7): key-table row
# `0x5d64cc` = {char ' ', event 0x7b, edge 0x11, mask 0, check 0x4ff3c0
# "mode == 7"}. Edge bit 0x10 marks the key byte as a CHARACTER that the list
# builder converts to a scancode through the keyboard layout (0x489213 ->
# 0x401a90), which is why the byte reads 0x20 and not DIK_SPACE 0x39. Rows are
# appended in table order (0x489295), so this row is consulted before the
# other three SPACE rows (0x5a/0x5b/0x59) and wins in placement mode.
# The handler (0x4ace3a; popTB 0x466b13) bumps ONE byte, the armed building's
# action-table facing `0x5a885a + 18*[0x895de0]` - `inc; cmp 4; jl; mov 0` -
# and plays sound event 38, SND_EVENT_BLDG_ROTATE. The byte is per building
# TYPE, local to this machine, starts 0 in the compiled table, and nothing
# else writes it: it is not reset on re-arming, so each type remembers the
# last facing you gave it for the rest of the session.
const ROTATE_EVENT := 0x7b


static func next_facing(facing: int) -> int:
	var n := facing + 1
	return 0 if n >= 4 else n


# The facing reaches every consumer RAW (0..3): the preview and the command
# pass it as FUN_004b9190's orientation, which indexes the model's OBJS shape
# column directly (`movsx esi, [ecx + edx + 0x2c]` at 0x4b926f) - the column
# the building's own ground check reaches as `angle >> 9`. The plan keeps the
# facing at +0x9f (record +0xc at 0x4b9332 -> 0x4b80d6) and the building is
# born with angle `+0x9f << 9` (0x403687..0x40368e). Our angles are the
# thing's 0..0x7ff, hence the shift. A wall piece is forced to 0 (0x4b9202).
static func facing_angle(sub: int, facing: int) -> int:
	return 0 if sub == SUB_WALL else (facing & 3) << 9


# Does this key press rotate? The row's mask is 0 and FUN_00489470 compares
# the held modifiers EXACTLY (0x4894ab..0x4894b7), so Shift-, Ctrl- or
# Alt-Space (Option-Space on a Mac) does not. Cmd is no modifier to the
# engine; it plays no part.
static func is_rotate_key(keycode: int, shift: bool, ctrl: bool, alt: bool,
		placing: bool) -> bool:
	return placing and keycode == KEY_SPACE and not shift and not ctrl and not alt


static func _w(v: int) -> int:
	return v & (PopWorld.SIZE - 1)


# FUN_0044f600: max - min of the cell's four corner altitudes. (The definition
# lives in PlacementProbe.relief_def; the running game answers it from a memo.)
func relief(x: int, y: int) -> int:
	return probe.relief(_w(x), _w(y))


# FUN_0044ebe0(cell, r): is any cell of the (2r+1) square NOT solid land?
func _water_within(x: int, y: int, r: int) -> bool:
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			if not probe.solid(_w(x + dx), _w(y + dy)):
				return true
	return false


# Is the occupant a planned guard tower of ANOTHER owner (FUN_004baaf0)? Those
# do not block - the plan can be built over, or beside, by its rival.
static func _foreign_tower_plan(o: Dictionary, owner: int) -> bool:
	return int(o["kind"]) == Probe.KIND_PLAN and int(o["sub"]) == SUB_GUARD_TOWER \
		and int(o["owner"]) != owner


# FUN_0044ee50. Returns 0 for "this cell may hold a marker", else the reason
# bits (WHY_SILENT alone for the one refusal the engine leaves unexplained).
# `mask_hi` is the SHAPES mask byte & 0xf8 (nonzero only on a boat house's
# sea cell), `ignore_id` a thing that does not count (-1 for none), `computer`
# switches the relief test to the 3x3 of cells round this one.
func site_cell(owner: int, computer: bool, sub: int, cx: int, cy: int,
		mask_hi := 0, ignore_id := -1) -> int:
	cx = _w(cx)
	cy = _w(cy)
	var cf: int = probe.cell_flags(cx, cy)
	# a. blocking scenery on the cell. It does not return: b still ORs its bits.
	var why := 0
	if (cf & Probe.FLAG_THING) != 0 and blocks(int(probe.scenery(cx, cy))):
		why |= WHY_SCENERY
	# b. a site's disc, and DAMAGED LAND (a scar that has not cooled yet).
	if (cf & Probe.FLAG_SITE) != 0:
		why |= WHY_SITE
	if (cf & Probe.FLAG_DAMAGED) != 0:
		why |= WHY_FLAG
	if why != 0:
		return why
	# c. fog of war: a HUMAN may not build on a cell it has not explored
	# (single player; `[0x89c661] & 8` multiplayer is not a thing here). The
	# computer player is never fogged. docs/engine/decodes/visibility.md §5.1.
	if not computer and probe.fog_on() and (cf & Probe.FLAG_SEEN) == 0:
		return WHY_FOG
	# d. a building or plan on the cell.
	var o: Dictionary = probe.occupant(cx, cy)
	if not o.is_empty() and int(o["id"]) != ignore_id:
		if not ((cf & Probe.FLAG_PLAN) != 0 and _foreign_tower_plan(o, owner)):
			return WHY_OCCUPIED
	# e. the wall piece's own rule: walls are unused.
	# f. relief.
	var lim := boat_alt_diff if sub == SUB_BOAT_HOUSE or sub == SUB_BOAT_HOUSE + 1 \
		else build_alt_diff
	if computer:
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				if relief(cx + dx, cy + dy) > lim:
					return WHY_RELIEF
	elif relief(cx, cy) > lim:
		return WHY_RELIEF
	# g. no OTHER building or plan in the 3x3 (FUN_0044f220): a one-cell gap.
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if dx == 0 and dy == 0:
				continue
			var nx := _w(cx + dx)
			var ny := _w(cy + dy)
			if not probe.has_occupant(nx, ny):
				continue
			var n: Dictionary = probe.occupant(nx, ny)
			if n.is_empty() or int(n["id"]) == ignore_id:
				continue
			if (int(probe.cell_flags(nx, ny)) & Probe.FLAG_BUILDING) == 0 \
					and _foreign_tower_plan(n, owner):
				continue
			return WHY_OCCUPIED
	# h. land.
	if mask_hi != 0:
		# A boat house's marker cells carry mask bits above 0x07; for every
		# other subtype, or a cell without bit 0x08, nothing is asked.
		if sub < SUB_BOAT_HOUSE or sub > SUB_BOAT_HOUSE + 1 or (mask_hi & 8) == 0:
			return 0
		if probe.solid(cx, cy) and _water_within(cx, cy, 2):
			return 0
		return WHY_SILENT
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if not probe.solid(_w(cx + dx), _w(cy + dy)):
				return WHY_NOT_LAND
	return 0


# FUN_0044edb0: does this cell anchor `owner`'s base - an own building of type 2
# (not a wall, and finished unless it is a hut that may be upgraded), or an own
# site cell with nothing standing on it?
func is_anchor(owner: int, x: int, y: int) -> bool:
	var o: Dictionary = probe.occupant(x, y)
	if not o.is_empty():
		if int(o["kind"]) != Probe.KIND_BUILDING or int(o["owner"]) != owner \
				or int(o["sub"]) == SUB_WALL:
			return false
		return int(o["state"]) != 1 or bool(probe.keeps_anchor(int(o["sub"])))
	return (int(probe.cell_flags(x, y)) & Probe.FLAG_SITE) != 0 \
		and int(probe.site_owner(x, y)) == owner


# FUN_0044eca0(cell, owner, r): some cell of the square ring at Chebyshev
# distance exactly r from (cx, cy) is an anchor. The perimeter only.
func near_base(owner: int, cx: int, cy: int, r: int) -> bool:
	if probe.fast_anchor:
		for i in range(-r, r + 1):
			if probe.anchor_at(owner, _w(cx + i), _w(cy - r)) \
					or probe.anchor_at(owner, _w(cx + i), _w(cy + r)) \
					or probe.anchor_at(owner, _w(cx - r), _w(cy + i)) \
					or probe.anchor_at(owner, _w(cx + r), _w(cy + i)):
				return true
		return false
	return near_base_def(owner, cx, cy, r)


func near_base_def(owner: int, cx: int, cy: int, r: int) -> bool:
	for i in range(-r, r + 1):
		for p in [[i, -r], [i, r], [-r, i], [r, i]]:
			if is_anchor(owner, _w(cx + p[0]), _w(cy + p[1])):
				return true
	return false


# FUN_004b9a20 for the cell (gx, gy), and FUN_004b9190 mode 0 (the preview) in
# the detail it gives.
#   shape  - {"marker": [[dx,dy]...], "marker_hi": [mask & 0xf8...] (parallel),
#             "outline": [[dx,dy]...]} (Buildings.placement_shape)
#   door   - the door's cell, or null when the model has no door record
# Returns {"ok", "bad": per-marker-cell bool, "whole": the refusal is the
# footprint's (range, outline, door, cap) so every cell reddens, "why"}.
# With `detail` false it stops at the first refusal (the command handler's
# test, and the computer player's search).
func evaluate(owner: int, computer: bool, sub: int, gx: int, gy: int, shape: Dictionary,
		door = null, detail := false) -> Dictionary:
	var marker: Array = shape.get("marker", [])
	var mhi: Array = shape.get("marker_hi", [])
	# `why_bits` is mode 0's player[+0x93d] accumulation (bits 22..30).
	var res := {"ok": true, "bad": [], "whole": false, "why": "", "reasons": [], "why_bits": 0}
	var bad: Array = res["bad"]
	bad.resize(marker.size())
	bad.fill(false)
	# The cap.
	if int(probe.building_count(owner)) >= BUILDING_CAP:
		return _refuse(res, true, "cap", detail)
	# The per-cell test on every marker cell.
	for i in range(marker.size()):
		var m = marker[i]
		var hi: int = int(mhi[i]) if i < mhi.size() else 0
		var rs := site_cell(owner, computer, sub, gx + int(m[0]), gy + int(m[1]), hi)
		if rs != 0:
			res["reasons"].append(rs)
			res["why_bits"] = int(res["why_bits"]) | rs
			bad[i] = true
			res["ok"] = false
			res["why"] = "cell"
			if not detail:
				return res
	if detail:
		return _preview_tail(res, owner, sub, gx, gy, shape, door)
	if not bool(res["ok"]):
		return res
	# Range: a guard tower, wall piece or gate is "connected" from the start.
	var exempt := sub == SUB_GUARD_TOWER or sub == SUB_WALL or sub == SUB_GATE
	if not exempt:
		var found := connected(owner, sub, gx, gy, marker)
		if not found:
			# Mode 0 tests the door (0x4b97a0) BEFORE it writes the range bit,
			# and writes it only when no 0x800000 is up (0x4b980d..0x4b981f):
			# a door on another building's marker says "too close", not "too far".
			if sub != SUB_WALL and door is Vector2i:
				var dd: Vector2i = door
				res["why_bits"] = int(res["why_bits"]) \
					| int(DOOR_WHY.get(int(probe.door_code(_w(dd.x), _w(dd.y))), 0))
			if (int(res["why_bits"]) & WHY_OCCUPIED) == 0:
				res["why_bits"] = int(res["why_bits"]) | WHY_NEAR_BASE
			return _refuse(res, true, "range", detail)
	# Blocking scenery on the box outline (FUN_0044fa50).
	for oc in shape.get("outline", []):
		if blocks(int(probe.scenery(_w(gx + int(oc[0])), _w(gy + int(oc[1]))))):
			return _refuse(res, true, "outline", detail)
	# The door point must be somewhere a person can stand (a wall has none).
	if sub != SUB_WALL and door is Vector2i:
		var d: Vector2i = door
		var dcode: int = int(probe.door_code(_w(d.x), _w(d.y)))
		if dcode != 0:
			res["why_bits"] = int(res["why_bits"]) | int(DOOR_WHY.get(dcode, 0))
			return _refuse(res, true, "door", detail)
	return res


# THE PLAN RE-CHECK — the head of FUN_004b8470 (plan state 1), DECODED
# (docs/engine/decodes/damaged_ground.md §4; oracle `plan_recheck`). When the
# ground near a placed plan moves, the area notification FUN_0044f2f0 sets
# `plan[+0x0c] & 4`; the plan's next think clears it and re-runs FUN_0044ee50
# on every MARKER cell (FUN_004b9d50 lists mask bit 0x01) with its own id as
# `ignore`, stopping at the first refusal, which abandons the plan (0x4b8b4f ->
# FUN_004b9190 mode 3). `computer` is `player[+0xc1f] == 1` as in the
# placement test, so the rule binds both players. Returns 0 (the site still
# holds) or the first refusing cell's reason bits.
func plan_recheck(owner: int, computer: bool, sub: int, gx: int, gy: int,
		shape: Dictionary, plan_id: int) -> int:
	var marker: Array = shape.get("marker", [])
	var mhi: Array = shape.get("marker_hi", [])
	for i in range(marker.size()):
		var m = marker[i]
		var hi: int = int(mhi[i]) if i < mhi.size() else 0
		var rs := site_cell(owner, computer, sub, gx + int(m[0]), gy + int(m[1]), hi, plan_id)
		if rs != 0:
			return rs
	return 0


# The range rule over a marker: some marker cell has an anchor on its ring of
# NEAR_BLDG_CELLS + 1 (FUN_0044eca0, called per marker cell at 0x4b95ba and
# 0x4b9b91); a boat house (13 only, `cmp byte [esp+0x54], 0xd` at 0x4b95c6)
# retries the same cell at NEAR_BLDG_CELLS + 3 (0x4b95e3, 0x4b9bb0).
func connected(owner: int, sub: int, gx: int, gy: int, marker: Array) -> bool:
	if sub == SUB_GUARD_TOWER or sub == SUB_WALL or sub == SUB_GATE:
		return true                       # 0x4b9202..0x4b9219
	for m in marker:
		var cx := _w(gx + int(m[0]))
		var cy := _w(gy + int(m[1]))
		if near_base(owner, cx, cy, near_bldg_cells + 1):
			return true
		if sub == SUB_BOAT_HOUSE and near_base(owner, cx, cy, near_bldg_cells + 3):
			return true
	return false


# FUN_004b9190 MODE 0 (the preview) after its per-cell loop. Unlike the command
# test it does not stop at a red cell: in one pass over the SHAPES box it runs
# the range test on every marker cell until one connects (0x4b95a2, before and
# regardless of that cell's FUN_0044ee50 verdict), the outline scenery test
# (0x4b9553..0x4b9571, `[esp+0x40] = 1` and bit 0x20000000), then the door
# (0x4b9739..0x4b97e6) for every non-wall. The WHOLE marker reddens
# (0x4b9825..0x4b98a3) when the outline failed, when no marker cell connected
# (0x4b97f0..0x4b97fe), or when it connected and the door failed (`[esp+0x13]`);
# the range bit 0x400000 is ORed last, only while 0x800000 is down
# (0x4b980d..0x4b981f). So a plan far from your base previews ALL red even when
# some of its cells are also bad on their own - never a part-white ghost.
func _preview_tail(res: Dictionary, owner: int, sub: int, gx: int, gy: int,
		shape: Dictionary, door) -> Dictionary:
	var marker: Array = shape.get("marker", [])
	var conn := connected(owner, sub, gx, gy, marker)
	var outline_bad := false
	for oc in shape.get("outline", []):
		if blocks(int(probe.scenery(_w(gx + int(oc[0])), _w(gy + int(oc[1]))))):
			outline_bad = true
			res["why_bits"] = int(res["why_bits"]) | WHY_SCENERY
			break
	var door_bad := false
	if sub != SUB_WALL and door is Vector2i:
		var d: Vector2i = door
		var dcode: int = int(probe.door_code(_w(d.x), _w(d.y)))
		if dcode != 0:
			door_bad = true
			res["why_bits"] = int(res["why_bits"]) | int(DOOR_WHY.get(dcode, 0))
	if not conn and (int(res["why_bits"]) & WHY_OCCUPIED) == 0:
		res["why_bits"] = int(res["why_bits"]) | WHY_NEAR_BASE
	if not conn:
		return _refuse(res, true, "range", true)
	if outline_bad:
		return _refuse(res, true, "outline", true)
	if door_bad:
		return _refuse(res, true, "door", true)
	return res


# FUN_00518200's answer at the door point -> the bit mode 0 ORs for it
# (jump table 0x4b98d8): 1 a building (flag 0x200), 2 cell flag 4, 3 a
# half-cell off the walk mask, 4 not a SOLID class.
const DOOR_WHY := {1: WHY_OCCUPIED, 2: WHY_SCENERY, 3: WHY_RELIEF, 4: WHY_NOT_LAND}

# FUN_0049a070 - the refusal MESSAGE for the local player's `+0x93d`, the
# first bit in this order (the lang00 string ids; 0 = none):
#   0x40000000 fog 0x24e | 0x1000000 water 0x245 | 0x400000 too far 0x243,
#   0x4be on levels <= 3 and level 79 (`word [0x89c6dd]`, no "build a Guard
#   Tower" hint) | 0x800000 too close 0x244 | 0x2000000 coast 0x246 |
#   0x4000000 reincarnation site 0x247 | 0x8000000 damaged land 0x248 |
#   0x10000000 too steep 0x249 | 0x20000000 obstacle 0x24a
const MSG_ORDER := [[WHY_FOG, 0x24e], [WHY_NOT_LAND, 0x245], [WHY_NEAR_BASE, 0x243],
	[WHY_OCCUPIED, 0x244], [0x2000000, 0x246], [WHY_SITE, 0x247], [WHY_FLAG, 0x248],
	[WHY_RELIEF, 0x249], [WHY_SCENERY, 0x24a]]
const MSG_TOO_FAR_SHORT := 0x4be


static func refusal_message(bits: int, level: int) -> int:
	for row in MSG_ORDER:
		if bits & int(row[0]):
			if int(row[0]) == WHY_NEAR_BASE and (level <= 3 or level == 0x4f):
				return MSG_TOO_FAR_SHORT
			return int(row[1])
	return 0


func _refuse(res: Dictionary, whole: bool, why: String, _detail: bool) -> Dictionary:
	res["ok"] = false
	res["whole"] = whole
	res["why"] = why
	return res
