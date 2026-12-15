extends RefCounted
#
# ONE ROLLING-DEMO REPLAY — what a playlist GAME entry plays.
# docs/formats/rolling-demo.md; converted by tools/rolling_demo.py into
# gamedata/misc/rolling_demo/rd<nnn>.json from the shipped rddata/RD<nnn>GM/GP/CP.
#
# The engine restores the GM snapshot WHOLE (FUN_004b28d0 -> FUN_00428210 reads
# 858,468 bytes over 0x89d178, FUN_00442b50 re-derives lists and caches), then
# every game turn FUN_004b3920 feeds the local player's recorded ORDERS (GP)
# straight into the order executor and the recorded CAMERA (CP) into the view.
# The other three players are computer players and replay themselves from the
# snapshot's state, deterministically.
#
# Our simulation keeps its own data structures, so we cannot pour the bytes in.
# What this restores is the part of the snapshot our sim has a home for:
#   * the TERRAIN, exactly (every cell's altitude, as a patch over the level file
#     the snapshot was taken on - identified by land overlap in the converter);
#   * every PERSON (type, subtype, owner, cell), BUILDING (subtype, owner, cell,
#     facing) and the TREES / plants / wood piles (subtype, cell, facing) - in
#     place of the level file's starting objects; the level file still supplies
#     heads, triggers, discoveries and the Vault;
#   * the selection (+0x7a bit 7), each tribe's MANA (+0x94d) and spell CHARGES
#     (running record 0x96070a + 56p, +0x14 low nibbles).
# What it cannot: each person's state machine, route, timers and health; the
# computer players' script state (player +0x372 modules, the AI's memory); the
# game RNG's meaning (ours is a different stream); building construction stage;
# fires, effects, spells in flight. The VEHICLES are restored (sub-type, owner,
# point, height, heading) with their passengers in their seats, slot 0 the
# driver; their routes are not. So the replay starts from the right picture and drifts.
#
# Coordinates in the file are the ENGINE's (file frame, 512 per cell); Main adds
# World.recenter_shift like it does for the level objects.

const DIR := "res://gamedata/misc/rolling_demo/"
# (Only GP records of kind 1 are orders — FUN_004b3920 executes nothing else —
# and tools/rolling_demo.py keeps only those, KIND_ORDER there; nothing here
# has to filter.)
const DEMO_TPS := 14          # 0x4b36e0: [0x89d161] = 0x0e while the demo plays

# Snapshot scenery the replay takes over from the level file: the ones the game
# changes as it is played (trees are felled, piles carried off). M_SCENERY.
const REPLACED_SCENERY := [0, 1, 2, 3, 4, 5, 6, 7, 8, 11, 17]
const VAULT := 18             # M_BUILDING_VAULT_OF_KNOWLEDGE: kept from the level
const STATE_IN_VEHICLE := 30  # person state 0x1e, aboard (flags2 0x200)

var game := 0
var data: Dictionary = {}
var _cam_i := 0
var _ord_i := 0


static func path_for(n: int) -> String:
	return DIR + "rd%03d.json" % n


# The loader seam RollingDemo.loader calls (0x4b3ed0 -> 0x4b28d0 + 0x4b2d20):
# true when replay n can be opened.
static func available(n: int) -> bool:
	return FileAccess.file_exists(path_for(n))


func load_game(n: int) -> bool:
	var f := FileAccess.open(path_for(n), FileAccess.READ)
	if f == null:
		return false
	var d = JSON.parse_string(f.get_as_text())
	if not (d is Dictionary):
		return false
	data = d
	game = n
	_cam_i = 0
	_ord_i = 0
	return true


func level_res() -> String:
	return "res://gamedata/" + String(data.get("level_file", ""))


func start_turn() -> int:
	return int(data.get("start_turn", 0))


func end_turn() -> int:
	return int(data.get("end_turn", 0))


func snapshot() -> Dictionary:
	return data.get("snapshot", {})


# The snapshot's cells over the level file's, in the FILE frame - call before
# World.recenter_on_land so the roll carries them.
func patch_altitudes(world) -> int:
	var n := 0
	for e in data.get("altitude_patch", []):
		var i := int(e[0])
		if i >= 0 and i < world.alt.size():
			world.alt[i] = int(e[1])
			n += 1
	world.land_version += 1
	world.alt_version += 1
	return n


# The level file's objects with the snapshot's people, buildings and trees in
# place of the level's own. Each snapshot object carries `demo_idx`, its engine
# thing index, which is what the recorded orders name. `land_cell`, when given,
# is Callable(file_x, file_y) -> Vector2i: the nearest land cell (file frame),
# or (-1, -1). A person ABOARD a vehicle (state 30) is placed where he sits when
# a restored vehicle holds him (Main boards him into his seat); only one in no
# vehicle's seats is put down on that land cell - OURS.
func merge_objects(level_objs: Array, land_cell: Callable = Callable()) -> Array:
	var out: Array = []
	for o in level_objs:
		var cat := int(o.get("cat", 0))
		var ty := int(o.get("type", 0))
		if cat == 1:
			continue
		if cat == 2 and ty != VAULT:
			continue
		if cat == 4:
			continue                    # the snapshot's vehicles replace the level's
		if cat == 5 and ty in REPLACED_SCENERY:
			continue
		out.append(o)
	var seated := {}
	for t in data.get("things", []):
		if int(t["type"]) == 4:
			for q in t.get("slots", []):
				seated[int(q)] = true
	for t in data.get("things", []):
		var o = thing_object(t, seated.has(int(t["idx"])))
		if o == null and int(t["type"]) == 1 and land_cell.is_valid():
			var c: Vector2i = land_cell.call(int(t["x"]) >> 9, int(t["y"]) >> 9)
			if c.x >= 0:
				o = thing_object(t, true)
				o["x"] = c.x
				o["y"] = c.y
				o["px"] = c.x * 512 + 256
				o["py"] = c.y * 512 + 256
				o["demo_aboard"] = true
		if o != null:
			out.append(o)
	return out


# One snapshot thing as a level-object record (sim/LevelObjects.gd's shape), or
# null when the replay does not place it.
static func thing_object(t: Dictionary, aboard_ok := false):
	var ty := int(t["type"])
	var sub := int(t["subtype"])
	var cat := 0
	if ty == 1:
		if int(t["state"]) == STATE_IN_VEHICLE and not aboard_ok:
			return null
		cat = 1
	elif ty == 2:
		if sub == VAULT:
			return null
		cat = 2
	elif ty == 5 and sub in REPLACED_SCENERY:
		cat = 5
	elif ty == 4 and sub >= 1 and sub <= 4:
		cat = 4
	else:
		return null
	var own := int(t["owner"])
	var px := int(t["x"]) & 0xffff
	var py := int(t["y"]) & 0xffff
	var idx := int(t["idx"])
	return {"cat": cat, "type": sub, "owner": 255 if own < 0 else own,
		"x": px >> 9, "y": py >> 9, "px": px, "py": py,
		"angle": int(t.get("angle", 0)) & 0x7ff, "model_id": 0,
		# Not a level-file slot: negative so no trigger can name it.
		"slot": -1 - idx, "demo_idx": idx,
		"demo_selected": (int(t.get("groups", 0)) & 0x80) != 0,
		"demo_groups": int(t.get("groups", 0)) & 0x7f,
		"demo_slots": t.get("slots", []), "demo_z": int(t.get("z", 0)),
		"demo_state": int(t.get("state", 0)), "demo_aboard": aboard_ok and ty == 1}


# The camera keys due by engine turn `turn` (FUN_004b3920's CP loop: every
# record whose turn <= the counter), oldest first; consumed.
func cameras_due(turn: int) -> Array:
	var out: Array = []
	var cams: Array = data.get("camera", [])
	while _cam_i < cams.size() and int(cams[_cam_i]["turn"]) <= turn:
		out.append(cams[_cam_i])
		_cam_i += 1
	return out


# The recorded orders due by engine turn `turn`; consumed.
func orders_due(turn: int) -> Array:
	var out: Array = []
	var ords: Array = data.get("orders", [])
	while _ord_i < ords.size() and int(ords[_ord_i]["turn"]) <= turn:
		out.append(ords[_ord_i])
		_ord_i += 1
	return out


# The stream has run out: the GP sentinel follows the terminator {end, 0, 0},
# read at the counter value `end` (0x4b3b36 -> the stop path).
func finished(turn: int) -> bool:
	return turn >= end_turn()


# ---- the recorded words, unpacked (docs/formats/rolling-demo.md §4) ----------

# FUN_004439d0's word: bits 4..7 = (sum over in-play players of followers
# +0x91d and buildings +0x925) & 0xf. The one nibble our sim can recompute.
static func check_pop(check: int) -> int:
	return (check >> 4) & 0xf


# Orders 0x37+n / 0x57+n: b's low word is the pointer cell as two half-cell
# bytes (`& 0xfe` coordinates), so cell = byte >> 1.
static func order_cell(b: int) -> Vector2i:
	return Vector2i((b & 0xff) >> 1, ((b >> 8) & 0xff) >> 1)


# A packed world position {u16 x, u16 y} (orders 0x51, 0x6e, the 0x6d anchor).
static func order_pos(w: int) -> Vector2i:
	return Vector2i(w & 0xffff, (w >> 16) & 0xffff)


# Order 0x51: the spell id is the top five bits of a (0x43fbec: `>> 0x1b`).
static func cast_spell_id(a: int) -> int:
	return (a >> 27) & 0x1f
