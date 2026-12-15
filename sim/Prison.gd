extends RefCounted
#
# THE MAGICAL PRISON'S PRISONER — person state 0x2a, FUN_004e2870
# (docs/engine/decodes/prison.md section 2). Stand, wander, stand, run to a
# wall; released when the prison stops being a live thing.
#
# The building half lives in Buildings (type 19, stone, 0 HP, capacity 1, a
# foreign occupant allowed); this file is the shaman. The game RNG is drawn in
# the engine's order: sub 0/2 one draw, sub 1 speed + timer + target on the
# first turn (none on the re-target), sub 3 speed + one draw.

const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

const STATE := 0x2a
const BUILDING := 19                    # building subtype 0x13
const WANDER_R := 200                   # [0x5a77f0]
const WALL_R := 360                     # [0x5a77ee]
const F_FIRST := 0x40000000
const ENTER_FLAGS := 0x310200           # +0x0c |= 0x310200 (0x100000 = LOCKED)
const F_UNLOCK := 0x110000
const NEAR_WANDER := 6                  # FUN_00432da0(pos, 6, dest, 6)
const NEAR_WALL := 0xb
const NEAR_DOOR := 0x38
const STAND_OUT_TURNS := 32

var people = null
var buildings = null
var rand: Callable = Callable()
var base_speed: Callable = Callable()   # (subtype) -> movclass speed base
var door_hook: Callable = Callable()    # (cell: Vector2i) -> Vector2i units | (-1,-1)
## Players whose reincarnation SITE an imprisonment dismantled
## (FUN_0044ff80(site, -1, 0); Main clears the disc). The player[+0x93d] &
## 0x10000 bit the enter sets beside it is cleared again by the level-start
## pass (0x42b46b), so this is NOT "reincarnation off" — that bit is
## GameAISim.reinc_off, set only by SET_REINCARNATION OFF / SET_NO_BLUE_REINC.
var site_dismantled := {}


func _rand() -> int:
	return int(rand.call())


static func centre_of(cell: Vector2i) -> Vector2i:
	return Vector2i(((cell.x & 127) << 9) + 256, ((cell.y & 127) << 9) + 256)


func _speed(p: Dictionary) -> int:
	var base: int = int(base_speed.call(int(p["subtype"]))) if base_speed.is_valid() else 58
	var v: int = base + _rand() % maxi(1, base >> 2)
	if (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		v *= 2
	return v


# FUN_00419880 for one player: a shaman whose cell holds a prison goes into
# state 0x2a as its occupant. Returns the prison id, or -1.
func imprison_start(p: Dictionary) -> int:
	if buildings == null or p == null:
		return -1
	var id: int = buildings.building_on_cell(int(p["gx"]), int(p["gy"]))
	if id < 0 or int(buildings.items[id]["subtype"]) != BUILDING:
		return -1
	imprison(p, id)
	return id


# FUN_00445750(p, 0, 0), the DESELECT (unit-selection.md): clears the person's
# selected bits (+0x14 & 0x80, +0x7a & 0x80) - ours is the one `selected` key.
# The enter calls it, so a prisoner is never left selected.
static func deselect(p: Dictionary) -> void:
	p["selected"] = false


func imprison(p: Dictionary, id: int) -> void:
	var b: Dictionary = buildings.items[id]
	deselect(p)
	p["prev_state"] = int(p["state"])
	p["state"] = STATE
	p["state_sub"] = 0
	p["flags"] = int(p.get("flags", 0)) | ENTER_FLAGS | F_FIRST
	# 0x4e27b0: `+0x10 |= 0x80` after the deselect — not selectable while held
	# (the state-enter prologue clears it again when he leaves 0x2a).
	p["flags2"] = int(p.get("flags2", 0)) | Person.FLAG2_NOT_SELECTABLE
	p["prison"] = id                                 # +0x89
	p["prison_cell"] = Vector2i(int(b["gx"]), int(b["gy"]))    # +0x72
	p["ordered"] = false
	p["held"] = 0
	var c: Vector2i = centre_of(p["prison_cell"])
	p["px"] = c.x
	p["py"] = c.y
	p["opx"] = c.x
	p["opy"] = c.y
	p["speed"] = 0
	p["fanim"] = "stand"
	buildings.imprison(id, p)
	site_dismantled[int(p.get("owner", -1))] = true


func _live(id: int) -> bool:
	if buildings == null or not buildings.items.has(id):
		return false
	var b: Dictionary = buildings.items[id]
	return int(b["state"]) == buildings.STATE_NORMAL


func _shaken(id: int) -> bool:
	return buildings != null and buildings.items.has(id) \
		and bool(buildings.items[id].get("shaking", false))


func _first(p: Dictionary) -> bool:
	return (int(p["flags"]) & F_FIRST) != 0


func _set_sub(p: Dictionary, s: int) -> void:
	p["state_sub"] = s
	p["flags"] = int(p["flags"]) | F_FIRST


func _clear_first(p: Dictionary) -> void:
	p["flags"] = int(p["flags"]) & ~F_FIRST


func _near(p: Dictionary, pt: Vector2i, r: int) -> bool:
	return absi(Phys.s16(int(p["px"]) - pt.x)) < r + r \
		and absi(Phys.s16(int(p["py"]) - pt.y)) < r + r


func _walk_to(p: Dictionary, pt: Vector2i) -> void:
	p["dest"] = pt


# One step of the point mover: bearing to `dest`, `speed` units.
func _step(p: Dictionary) -> void:
	var sp: int = int(p.get("speed", 0))
	var d: Vector2i = p.get("dest", Vector2i(int(p["px"]), int(p["py"])))
	if sp <= 0:
		return
	var x := int(p["px"])
	var y := int(p["py"])
	var dx := Phys.s16(d.x - x)
	var dy := Phys.s16(d.y - y)
	if dx == 0 and dy == 0:
		return
	var ang: int = Phys.bearing(dx, dy)
	var dist2 := dx * dx + dy * dy
	var nxt: Vector2i
	if dist2 <= sp * sp:
		nxt = d
	else:
		nxt = Phys.move(x, y, ang, sp)
	p["opx"] = x
	p["opy"] = y
	p["px"] = nxt.x
	p["py"] = nxt.y
	p["facing"] = ang
	p["drawn"] = ang
	if people != null:
		people.move_to(p, nxt.x >> 9, nxt.y >> 9)


func _stand(p: Dictionary) -> void:
	p["speed"] = 0
	p["fanim"] = "stand"
	p["state_timer"] = 16 + (_rand() & 0x1f)


func _run(p: Dictionary) -> void:
	p["fanim"] = "run"


# One turn of state 0x2a.
func think(p: Dictionary) -> void:
	var id := int(p.get("prison", 0))
	var sub := int(p["state_sub"])
	if sub < 4 and not _live(id):
		_set_sub(p, 4)
		sub = 4
	var centre: Vector2i = centre_of(p.get("prison_cell", Vector2i(int(p["gx"]), int(p["gy"]))))
	p["opx"] = int(p["px"])
	p["opy"] = int(p["py"])
	match sub:
		0, 2:
			if _first(p):
				_clear_first(p)
				_stand(p)
			p["state_timer"] = int(p["state_timer"]) - 1
			if int(p["state_timer"]) < 0:
				_set_sub(p, 3 if (sub == 2 or _shaken(id)) else 1)
		1:
			if _first(p):
				_clear_first(p)
				p["speed"] = _speed(p) >> 2
				_run(p)
				p["state_timer"] = 64 + (_rand() & 0x7f)
				_walk_to(p, Phys.move(centre.x, centre.y, _rand() & 0x7ff, WANDER_R))
			elif _near(p, p.get("dest", centre), NEAR_WANDER):
				var ang: int = Phys.bearing(Phys.s16(centre.x - int(p["px"])),
					Phys.s16(centre.y - int(p["py"])))
				_walk_to(p, Phys.move(centre.x, centre.y, ang, WANDER_R))
			_step(p)
			p["state_timer"] = int(p["state_timer"]) - 1
			if int(p["state_timer"]) < 0 or _shaken(id):
				_set_sub(p, 3 if _shaken(id) else 2)
		3:
			if _first(p):
				_clear_first(p)
				p["speed"] = (_speed(p) * 13) >> 3
				_run(p)
				_walk_to(p, Phys.move(centre.x, centre.y, (_rand() & 3) << 9, WALL_R))
			_step(p)
			if _near(p, p.get("dest", centre), NEAR_WALL):
				# Face AWAY from the centre, and stand.
				var away: int = Phys.bearing(Phys.s16(int(p["px"]) - centre.x),
					Phys.s16(int(p["py"]) - centre.y))
				p["facing"] = away
				p["drawn"] = away
				p["speed"] = 0
				p["fanim"] = "stand"
				_set_sub(p, 2 if _shaken(id) else 0)
		4:
			# Released: walk to the door of the cell +0x72.
			var pc: Vector2i = p.get("prison_cell", Vector2i(int(p["gx"]), int(p["gy"])))
			if _first(p):
				_clear_first(p)
				p["speed"] = _speed(p) >> 1
				_run(p)
				var dr := Vector2i(-1, -1)
				if door_hook.is_valid():
					dr = door_hook.call(pc)
				_walk_to(p, centre_of(pc) if dr.x < 0 else dr)
			_step(p)
			if _near(p, p.get("dest", centre), NEAR_DOOR / 2):
				_set_sub(p, 5)
		5:
			if _first(p):
				_clear_first(p)
				p["speed"] = 0
				p["fanim"] = "stand"
				p["state_timer"] = STAND_OUT_TURNS
			p["state_timer"] = int(p["state_timer"]) - 1
			if int(p["state_timer"]) < 0:
				_release(p)


# Sub 5's expiry, 0x4e2f73 -> 0x4e2f8d..0x4e2fc3: `+0x0c &= ~0x110000`,
# `+0x10 &= ~0x10187` (the order bits), `+0x89 = 0`. The handler returns 0
# on every path (0x4e2fc6), so she STAYS in state 0x2a, standing in sub 5 —
# its timer runs on below zero and the unlock repeats each turn — until an
# order or another state takes her out. An order is free to: she is no longer
# locked (Main._order_unit hands her to the command executor, as FUN_00444f60
# and the re-think of FUN_004d42a0 do for any state).
func _release(p: Dictionary) -> void:
	p["flags"] = int(p["flags"]) & ~F_UNLOCK
	p.erase("prison")
	p.erase("prison_cell")
	if not bool(p.get("released", false)):
		p["fanim"] = "stand"
	p["released"] = true


# FUN_00511f70's tail (prison.md section 5): a prison exists, the caster is not
# the local player, and the LOCAL player's shaman is in state 0x2a -> she dies,
# the kill credited to the caster. Returns the victim or null.
func lightning_kills(caster: int, local: int):
	if buildings == null or not buildings.prison_exists() or caster == local:
		return null
	for q in people.list:
		if int(q.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN \
				and int(q.get("owner", -1)) == local and int(q["state"]) == STATE \
				and not bool(q.get("dead", false)):
			q["flags"] = int(q["flags"]) & ~0x100000
			people.credit(q, caster)
			people.set_state(q, Person.STATE_DEATH)
			return q
	return null


# prison.md 10.1: the prisoner casts (the cast test, availability and command
# 0x51 ignore state 0x2a), but the lock test at 0x4c1c04 skips the cast POSE —
# she stays in 0x2a — and walk-then-cast (command 0x6e, 0x440cca) is refused,
# so an out-of-range click does nothing.
static func casts_without_pose(p) -> bool:
	return p != null and int(p.get("state", 0)) == STATE \
		and (int(p.get("flags", 0)) & 0x100000) != 0


static func refuses_walk_cast(p) -> bool:
	return casts_without_pose(p)
