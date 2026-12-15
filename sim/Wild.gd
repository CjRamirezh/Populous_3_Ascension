extends RefCounted
#
# THE WILD MAN — docs/engine/decodes/idle_movement.md §8.7.
#
# The playtester, playing ours: "our wildmen don't do anything". In 1.02 a wild man
# WALKS 32..63 turns on a random heading, STANDS 64..127 turns turning every 32,
# STOPS to stare at a neighbour / a stone head / an airship, and when his two
# body clocks (hunger +0x7b, thirst +0x7c) run out goes and EATS from a tree or
# KNEELS to drink at a berth. Every routine in this file is a transcription of
# one in D3DPopTB.exe and each is held, case for case, to the engine's own
# execution by tests/run_tests.gd (gamedata/oracle/wild_*.json, drink_point):
#
#   Wild.drink_point      0x4508f0     drink_point
#   Wild.step_code_facts  0x5178d0     wild_block   (a person's step test)
#   Wild.meet             0x4d66e0     wild_meet
#   Wild.enter            0x4d2740     wild_enter   (arms 5 6 8 15 16 0x22)
#   Wild.turn             0x4d60d0     wild_turn    (state 8)
#   Wild.hunt_turn        0x4d6970     wild_eat     (state 5)
#   Wild.eat_turn         0x4d6be0     wild_eat     (state 15)
#   Wild.drink_turn       0x4d6e40     wild_drink   (state 16)
#   Wild.find_tree        0x4d48e0 \
#   Wild.find_berth       0x4d4a00 /   wild_search
#   Wild.landward_bearing 0x465580     wild_landward
#
# The walking half - FUN_004e6d00, FUN_004e9950 (the sidestep counters),
# FUN_004e9720 (the 11-heading fan) - moved to sim/PersonMover.gd (2026-10-21),
# shared with the stunned run, formation members and dancers, and is held case
# for case by oracle `mv_walk` (docs/engine/decodes/mover.md); `Wild.physics`
# and friends forward to it.
#
# NOT oracled, read from the listing: Wild.thirst_turn (state 6, inline at
# 0x4d342a) and Wild.stare_turn (state 0x22, 0x4d3930).
#
# HOW IT IS BUILT. The routines call OUT to the rest of the engine exactly where
# the fixtures stubbed them: leave/enter, the walking-row and animation calls,
# sounds, the steer call, the meet roll, the two searches. Each of those is a
# Callable member (`h_*`), so a test installs logging stubs and replays a
# fixture field for field, while People.gd installs the real ones. A person is
# the sim's own record (sim/People.gd) with the engine's fields under these keys:
#
#   +0x2c state        "state"        +0x2d sub-state   "state_sub"
#   +0x2e phase        "phase"        +0x70 timer (s16) "state_timer"
#   +0x57 heading      "panic_dir"    (a point, in point mode: "dest")
#   +0x5d facing       "facing"       +0x26 drawn       "drawn"
#   +0x5f speed        "speed"        +0x7b hunger      "hunger"
#   +0x7c thirst       "thirst"       +0x7d prev state  "prev_state"
#   +0x72 busy         "busy"         +0x0c flags       "flags"
#   +0x10 flags B      "flags2"       +0x14 flags C     "flags3"
#   +0x3d/+0x3f x/y    "px"/"py"      +0x78 carrying    "carrying"
#   +0x61 sidestep     "side_t"       +0x65 unblocked   "unblocked"
#   +0x66 blocked      "blocked"      (the drawn animation: "wild_anim")

const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const MoverO = preload("res://sim/PersonMover.gd")
const Idle = preload("res://sim/Idle.gd")

# --- the states a wild man passes through ------------------------------------
const S_EAT_WALK := 5
const S_DRINK_WALK := 6
const S_IDLE := 8
const S_EAT := 15
const S_DRINK := 16
const S_STARE := 0x22

# --- +0x0c bits ---------------------------------------------------------------
const F_DEAD := 0x1                 # the "dead" test on a tree / thing
const F_STUCK := 0x4                # +0x0c & 0x2004: ground moved / locked out
const F_ANGLE := Person.FLAG_STEER_HEADING               # +0x57 is an ANGLE (else a point)
const F_SIDESTEP := 0x800           # a sidestep is running: no steering
const F_STEER := 0x1000             # the facing is still turning to +0x57
const F_DRAWN_FLIP := 0x8000        # drawn facing is +0x400 from the facing
const F_SLIDE := 0x80000            # under physics (thrown / sliding)
const F_LOCKED := 0x100000          # nothing may change +0x2c
const F_SNAP := 0x200000            # the facing snaps to +0x57
const F_FIRST := 0x40000000         # first turn in this (sub-)state
const F_FOOT_ESCAPE := 0x20000000   # standing in a footprint: walk out
const F_RESERVED_MASK := 0xfcdefddd # the enter prologue's clear

# --- type[1] (the wild man's row, 0x5a7096) and movement class 0 (0x5a7b90) --
const HUNGER_BASE := 0x40           # type +0x03
const THIRST_BASE := 0x3a           # type +0x04
const SEARCH_RADIUS := 12           # type +0x05
const MC_TURN := 256                # movclass +0x00: turn per game turn
const MC_SPEED := 40                # movclass +0x04: walking speed base
const MC_CLAMP := 192               # movclass +0x08: per-axis speed clamp
const SIDESTEP_STEP := 0xaa         # 30 degrees, the literal at 0x4e97d1
const SIDESTEP_TRIES := 11          # 0x4e98fc

# `rowtab[row][subtype 1]` at 0x5a6d52 + 18*row: the animation each walking /
# standing row names for a wild man (null -> 0xffff: he has no wood rows).
const ROW_ANIM := {0: 0, 1: 1, 2: 130, 4: 0xffff, 5: 0xffff, 12: 108}
const ANIM_STAND := 0               # S_ANIM_WILD_STAND
const ANIM_RUN := 1
const ANIM_EAT := 2
const ANIM_DRINK := 3
const ANIM_KNEEL := 4

# Byte +2 / +3 / +4 of each 14-byte terrain-class record at 0x5aa328: where on a
# berth a thirsty wild man aims (the drink point's two candidate bytes) and the
# "has a berth point" flag. Read UNSIGNED by 0x4508f0, so the authored-looking
# negatives (0xf6...) land 3.5..3.9 cells off in +y — see the doc §8.7.6.
const CLASS_DRINK := [
	[0x00, 0x00, 0], [0x00, 0x00, 0], [0x0a, 0x0e, 1], [0x0e, 0xf6, 1],
	[0xf2, 0xf6, 1], [0x19, 0xf1, 1], [0x0e, 0x0e, 1], [0xf6, 0xf6, 1],
	[0xf1, 0xf1, 1], [0x09, 0x09, 1], [0x21, 0xf5, 1], [0x0b, 0xe9, 1],
	[0x0a, 0xee, 1], [0xe6, 0xf3, 1], [0x0e, 0xf1, 0], [0x09, 0xf6, 0]]

# --- what the engine calls out to (see the header) ----------------------------
var rand: Callable = func() -> int: return 0          # the GAME rng, People.rand
var vrand: Callable = func() -> int: return 0         # the VISUAL rng [0x89bc72]
var h_leave: Callable = func(_p) -> void: pass
var h_enter: Callable = func(_p) -> void: pass
var h_sound: Callable = func(_p, _id: int) -> void: pass
var h_row: Callable = func(_p, _row: int) -> void: pass
var h_anim: Callable = func(_p, _id: int) -> void: pass
var h_pose: Callable = func(_p) -> void: pass
var h_release: Callable = func(_p) -> void: pass
var h_slot: Callable = func(_p) -> void: pass
var h_wood: Callable = func(_p, _delta: int) -> void: pass
var h_steer: Callable = func(_p, _x: int, _y: int) -> void: pass
var h_meet: Callable = func(_p) -> bool: return false
var h_tree: Callable = func(_p) -> int: return 0
var h_berth: Callable = func(_p) -> Variant: return null
var h_thing_pos: Callable = func(_id: int) -> Variant: return null
var h_standable: Callable = func(_p) -> int: return 0
var h_cell_things: Callable = func(_cx: int, _cy: int) -> Array: return []
var h_cell_class: Callable = func(_x: int, _y: int) -> int: return 0
var h_tree_at: Callable = func(_cx: int, _cy: int) -> int: return 0
var h_berth_at: Callable = func(_cx: int, _cy: int) -> Array: return [0, false]
var game_mode := 0                                    # [0x89d17c], bit 2


func _init() -> void:
	h_meet = Callable(self, "meet")
	h_tree = Callable(self, "find_tree")
	h_berth = Callable(self, "find_berth")
	h_enter = Callable(self, "enter")
	# A slid wild man got control back (FUN_004e9160): unless locked, his idle.
	# A bound method, not a lambda: a lambda here captures self and is stored on
	# the mover this object owns — a cycle RefCounted never frees.
	mover.h_settled = Callable(self, "_on_mover_settled")


func _on_mover_settled(p) -> void:
	if int(p["subtype"]) == Person.M_PERSON_WILD and not _locked(p):
		change(p, S_IDLE)


# =============================================================================
# SMALL PURE PIECES
# =============================================================================

# FUN_004508f0: the point a wild man aims at on a berth, from the cell's class
# and the half-cell coordinate bytes the caller passes, with ONE game draw taken
# from `rng`. null when the class has no berth point (and no draw is taken).
static func drink_point(cls: int, cx_byte: int, cy_byte: int, rng: Callable) -> Variant:
	var rec: Array = CLASS_DRINK[cls & 15]
	if int(rec[2]) != 1:
		return null
	var b: int = int(rec[int(rng.call()) & 1])
	return Vector2i((((cx_byte & 0xfe) << 8) + (b & 7) * 64) & 0xffff,
		(((cy_byte & 0xfe) << 8) + (b >> 3) * 64) & 0xffff)


# FUN_00465580's bearing: the heading ONTO the land from a coast cell, the
# caller's fallback (masked) for the two classes with no land side.
static func landward_bearing(cls: int, fallback: int) -> int:
	var d: int = int(PopWorld.CLASS_DIR[cls & 15])
	if d < 0:
		return fallback & 0x7ff
	return ((d + 4) & 7) << 8


# The step test, the stranded test, the folded distance and the near-side
# point now live in sim/PersonMover.gd (the generic mover, mover.md §1); these
# are the names the wild tests and callers know them by.
static func step_code_facts(subtype: int, f10: int, f0c: int, footprint: bool,
		flag4: bool, cls: int, berth: bool, half_ok: bool, land: bool) -> int:
	return MoverO.step_code_facts(subtype, f10, f0c, footprint, flag4, cls, berth,
		half_ok, land)


static func stranded(cls: int, bit_set: bool, alt: int) -> bool:
	return MoverO.stranded(cls, bit_set, alt)


static func dist2(a: Vector2i, b: Vector2i) -> int:
	return MoverO.dist2(a, b)


static func near_side_point(a: Vector2i, b: Vector2i, pos: Vector2i) -> Vector2i:
	return MoverO.near_side_point(a, b, pos)


# The fixtures' output order: [0x2c, 0x2d, 0x70, 0x57, 0x5d, 0x26, 0x5f, 0x7b,
# 0x7c, 0x7d, 0x72, 0x0c].
static func fields(p: Dictionary) -> Array:
	return [int(p["state"]), int(p["state_sub"]), int(p["state_timer"]) & 0xffff,
		int(p["panic_dir"]) & 0xffff, int(p["facing"]) & 0xffff,
		int(p["drawn"]) & 0xffff, int(p["speed"]) & 0xffff, int(p["hunger"]),
		int(p["thirst"]), int(p["prev_state"]), int(p["busy"]) & 0xffff,
		int(p["flags"]) & 0xffffffff]


# FUN_004d3ea0's animation for a state: 15 eats, 16 drinks, the rest run (or
# stand at speed 0).
static func pose_anim(p: Dictionary) -> int:
	match int(p["state"]):
		S_EAT:
			return ANIM_EAT
		S_DRINK:
			return ANIM_DRINK
	return ANIM_RUN if int(p["speed"]) > 0 else ANIM_STAND


static func _s16(v: int) -> int:
	return Phys.s16(v)


func _locked(p: Dictionary) -> bool:
	return (int(p["flags"]) & F_LOCKED) != 0


func _carrying(p: Dictionary) -> bool:
	return int(p.get("carrying", 0)) != 0


func _first(p: Dictionary) -> bool:
	return (int(p["flags"]) & F_FIRST) != 0


func _set_first(p: Dictionary) -> void:
	p["flags"] = int(p["flags"]) | F_FIRST


func _clear_first(p: Dictionary) -> void:
	p["flags"] = int(p["flags"]) & ~F_FIRST


func _dec_timer(p: Dictionary) -> int:
	var t := _s16(int(p["state_timer"]) - 1)
	p["state_timer"] = t
	return t


# FUN_004d6660: the walking speed, 40 + rng % 10 (movclass speed, its quarter as
# the spread), doubled under bloodlust (+0x14 & 0x80000).
func roll_speed(p: Dictionary) -> int:
	var v: int = MC_SPEED + int(rand.call()) % (MC_SPEED >> 2)
	if (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		v *= 2
	p["speed"] = v
	return v


# FUN_00402e30: the state a handler hands back when it is finished.
func idle_ret(p: Dictionary) -> int:
	if (game_mode & 2) != 0 and int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN:
		return 0x27
	return Person.idle_state(int(p["subtype"]))


# `prev = state; leave; state = s; enter` — every state change in the engine.
func change(p: Dictionary, s: int) -> void:
	p["prev_state"] = int(p["state"])
	h_leave.call(p)
	p["state"] = s
	h_enter.call(p)


# The epilogue of the person think (0x4d3ae1): a handler's non-zero return is
# the state to enter, unless the person is locked.
func apply_ret(p: Dictionary, ret: int) -> void:
	if ret != 0 and not _locked(p):
		change(p, ret)


# FUN_004ea460 + "steer at this ANGLE": the heading, as the sub-states write it.
func _steer_angle(p: Dictionary, a: int) -> void:
	h_release.call(p)
	p["flags"] = int(p["flags"]) | F_ANGLE | F_STEER
	p["panic_dir"] = a & 0x7ff


# =============================================================================
# BIRTH — FUN_004d23d0 case 1, the part after the common init (§8.7.1)
# =============================================================================
#
# Game-RNG draws, in order: the heading (FUN_004d5920's `+0x57 = rng & 0x7ff`),
# the walking speed (the enter prologue of state 8), hunger, thirst.
func birth(p: Dictionary) -> void:
	p["panic_dir"] = int(rand.call()) & 0x7ff
	# A level-file person is made with no parameter record, so +0x5d = +0x26 = 0
	# (8.7.14 (f)); he turns toward his random heading at 256 a turn.
	p["facing"] = 0
	p["drawn"] = 0
	p["state"] = S_IDLE
	h_enter.call(p)
	p["hunger"] = (HUNGER_BASE >> 1) + int(rand.call()) % (HUNGER_BASE >> 1)
	p["thirst"] = (THIRST_BASE >> 1) + int(rand.call()) % (THIRST_BASE >> 1)
	p["flags2"] = int(p.get("flags2", 0)) & ~Person.FLAG2_SPAWNED


# =============================================================================
# ENTER — FUN_004d2740, the arms a wild man uses (oracle wild_enter)
# =============================================================================
func enter(p: Dictionary) -> void:
	var st := int(p["state"])
	p["flags"] = int(p["flags"]) & F_RESERVED_MASK
	p["flags"] = int(p["flags"]) & ~F_DRAWN_FLIP & ~0x40000
	h_slot.call(p)
	# `stflags[new] & 0x200` is clear for all six states: a walking-speed roll.
	roll_speed(p)
	p["flags"] = int(p["flags"]) | F_FIRST
	p["state_sub"] = 0
	p["state_timer"] = 0
	match st:
		S_EAT_WALK:
			p["busy"] = 0
			p["state_timer"] = 0x80
			p["flags"] = int(p["flags"]) | F_STEER
		S_DRINK_WALK:
			p["state_timer"] = 0x80
			p["flags"] = int(p["flags"]) | F_STEER
		S_IDLE:
			p["busy"] = 0
		S_EAT:
			p["state_timer"] = 50 + int(rand.call()) % 50
			p["speed"] = 0
			h_wood.call(p, -1)                  # the tree loses one wood
		S_DRINK:
			p["speed"] = 0
			p["state_sub"] = 25
			p["state_timer"] = 50 + int(rand.call()) % 50
			# Facing the class's direction byte << 8 — TOWARD the water.
			var cls: int = int(h_cell_class.call(int(p["px"]), int(p["py"])))
			var ax: int = (int(PopWorld.CLASS_DIR[cls & 15]) << 8) & 0xffff
			if (int(p["flags"]) & F_ANGLE) != 0:
				p["panic_dir"] = ax
			p["facing"] = ax
			p["drawn"] = ((ax + 0x400) & 0x7ff) if (int(p["flags"]) & F_DRAWN_FLIP) != 0 else ax
		S_STARE:
			p["speed"] = 0
			h_row.call(p, 4 if _carrying(p) else 0)
			p["state_timer"] = 100 + int(rand.call()) % 100
	h_pose.call(p)


# =============================================================================
# MEETING — FUN_004d66e0 (oracle wild_meet)
# =============================================================================

# A person is a person record (kind 1, `subtype`); anything else a wild man can
# meet is a stub {"thing", "tkind", "tsub"} — NOT "kind"/"sub", which the
# renderer's unit records already use for other things.
static func _kind(t: Dictionary) -> int:
	return int(t["tkind"]) if t.has("tkind") else 1


static func _sub(t: Dictionary) -> int:
	return int(t["tsub"]) if t.has("tkind") else int(t.get("subtype", 0))


static func _id(t: Dictionary) -> int:
	return int(t.get("thing", 0))


# One turn in four, a random cell of the 3x3 round him; a stone head or an
# airship on it is stared at every time, the FIRST person only on a 24/128 roll
# (a failed roll ends the search). A wild man met by a wild man turns to him too.
func meet(p: Dictionary) -> bool:
	if (int(p["phase"]) & 3) != 0:
		return false
	var r1 := int(rand.call())
	var r2 := int(rand.call())
	var cx: int = ((int(p["px"]) >> 9) + (r1 % 3) - 1) & 127
	var cy: int = ((int(p["py"]) >> 9) + (r2 % 3) - 1) & 127
	for t in h_cell_things.call(cx, cy):
		if _id(t) == _id(p):
			continue
		var k := _kind(t)
		var s := _sub(t)
		if (k == 5 and s == 9) or (k == 4 and s == 3):
			return _take(p, t)
		if k == 1:
			if (int(rand.call()) & 0x7f) < 0x18:
				return _take(p, t)
			return false
	return false


func _take(p: Dictionary, t: Dictionary) -> bool:
	if not _locked(p):
		change(p, S_STARE)
	p["busy"] = _id(t)
	if _kind(t) == 1 and _sub(t) == Person.M_PERSON_WILD:
		if (int(t.get("flags", 0)) & F_LOCKED) == 0:
			change(t, S_STARE)
		t["busy"] = _id(p)
	return true


# =============================================================================
# STATE 8 — FUN_004d60d0 (oracle wild_turn)
# =============================================================================
func turn(p: Dictionary) -> void:
	var vseed := int(vrand.call())
	if (vseed & 0xff) == 0:
		h_sound.call(p, 0x16)                   # SND_EVENT_OH, 1 in 256
	var ph := int(p["phase"])
	if (ph & 3) == 0:
		if int(p["hunger"]) != 0:
			p["hunger"] = int(p["hunger"]) - 1
		if int(p["thirst"]) != 0:
			p["thirst"] = int(p["thirst"]) - 1
	if (int(p["hunger"]) == 0 or int(p["thirst"]) == 0) and (ph & 0xf) == 0:
		if int(p["hunger"]) == 0:
			var t := int(h_tree.call(p))
			if t != 0 and not _locked(p):
				change(p, S_EAT_WALK)
				p["busy"] = t
				return
		if int(p["thirst"]) == 0:
			var pt = h_berth.call(p)
			if pt != null and not _locked(p):
				change(p, S_DRINK_WALK)
				h_steer.call(p, (pt as Vector2i).x, (pt as Vector2i).y)
				return
	match int(p["state_sub"]):
		0:
			_walk(p)
		1:
			_stand(p)
		2:
			_walk_on(p)
		3:
			_walk_out(p)


func _walk(p: Dictionary) -> void:
	if bool(h_meet.call(p)):
		return
	if _first(p):
		_clear_first(p)
		p["state_timer"] = 32 + (int(rand.call()) & 0x1f)
		roll_speed(p)
		h_row.call(p, 5 if _carrying(p) else 1)
		var r := int(rand.call())
		_steer_angle(p, r)
	if _dec_timer(p) < 0:
		p["state_sub"] = 1
		_set_first(p)


func _stand(p: Dictionary) -> void:
	if bool(h_meet.call(p)):
		return
	if _first(p):
		_clear_first(p)
		var r := int(rand.call())
		p["speed"] = 0
		p["state_timer"] = 64 + (r & 0x3f)
		h_row.call(p, 4 if _carrying(p) else 0)
	if (int(p["phase"]) & 0x1f) == 0:
		var r2 := int(rand.call())
		_steer_angle(p, r2)
	if _dec_timer(p) < 0:
		p["state_sub"] = 0
		_set_first(p)


# Sub 2: DEAD CODE, kept for the jump table (idle_movement.md 8.7.14 (a): all 89
# register stores of byte +0x2d were resolved; nothing puts a wild man in sub 2).
func _walk_on(p: Dictionary) -> void:
	if _first(p):
		_clear_first(p)
		p["state_timer"] = 0x20
		roll_speed(p)
		h_row.call(p, 5 if _carrying(p) else 1)
		p["hunger"] = (HUNGER_BASE >> 1) + int(rand.call()) % (HUNGER_BASE >> 1)
		p["thirst"] = (THIRST_BASE >> 1) + int(rand.call()) % (THIRST_BASE >> 1)
	if _dec_timer(p) < 0:
		p["state_sub"] = 1
		_set_first(p)


# Sub 3: Convert Wild's search (0x512350) pushes a wild man standing on
# unwalkable ground in here; he walks out along the landward bearing.
func _walk_out(p: Dictionary) -> void:
	var check := false
	if _first(p):
		_clear_first(p)
		check = true
		p["state_timer"] = 0x40
	p["hunger"] = 0x10
	p["thirst"] = 0x10
	if (int(p["phase"]) & 3) == 0:
		check = true
	if check:
		if int(h_standable.call(p)) == 4:
			p["state_timer"] = 0x40
			var cls: int = int(h_cell_class.call(int(p["px"]), int(p["py"])))
			var b := landward_bearing(cls, 0)
			h_release.call(p)
			p["panic_dir"] = b
			p["facing"] = b
			p["flags"] = int(p["flags"]) | F_ANGLE | F_STEER
			if (int(p["flags"]) & F_DRAWN_FLIP) != 0:
				b = (b + 0x400) & 0x7ff
			p["drawn"] = b
			roll_speed(p)
			h_row.call(p, 5 if _carrying(p) else 1)
		else:
			p["speed"] = 0
			var row := 4 if _carrying(p) else 0
			if (int(p["flags"]) & F_SLIDE) != 0:
				if (int(p.get("flags2", 0)) & 0x400) != 0:
					row = 0xc
				else:
					row = 2
					p["flags"] = int(p["flags"]) & ~F_DRAWN_FLIP
			h_anim.call(p, int(ROW_ANIM[row]))
	if _dec_timer(p) < 0:
		p["state_sub"] = 0
		_set_first(p)


# =============================================================================
# STATE 5 (walk to the tree), 15 (eat), 6 (walk to the berth), 16 (drink),
# 0x22 (face a neighbour).  Each returns the state to enter (0 = stay), like the
# handlers do; People applies it through apply_ret.
# =============================================================================

# FUN_004d6970 (oracle wild_eat).
func hunt_turn(p: Dictionary) -> int:
	if bool(h_meet.call(p)):
		return 0
	var pos = h_thing_pos.call(int(p["busy"]))
	if pos == null:
		return idle_ret(p)
	if _dec_timer(p) <= 0:
		return idle_ret(p)
	if (int(p["phase"]) & 7) == 0:
		h_steer.call(p, (pos as Vector2i).x, (pos as Vector2i).y)
	# s16 differences, NOT wrapped: a tree across the x or y = 0x8000 line is
	# never reached and the walk times out (§8.7.5).
	if absi(Phys.fx(int((pos as Vector2i).x)) - Phys.fx(int(p["px"]))) >= 0x78:
		return 0
	if absi(Phys.fy(int((pos as Vector2i).y)) - Phys.fy(int(p["py"]))) >= 0x78:
		return 0
	p["hunger"] = (HUNGER_BASE >> 1) + int(rand.call()) % (HUNGER_BASE >> 1)
	return S_EAT


# `person[+0x10] & 0x10`: "a sound is attached to this person" (set by
# FUN_0048a050, cleared when his last sound is freed). The sound system lives in
# Main (audio/SfxPlayer.has_sound), which installs `h_snd_busy`; without it the
# raw flags2 bit is read, as the oracle fixtures stage it.
var h_snd_busy: Callable = Callable()


func _snd_busy(p: Dictionary) -> bool:
	if h_snd_busy.is_valid():
		return bool(h_snd_busy.call(p))
	return (int(p.get("flags2", 0)) & 0x10) != 0


# FUN_004d6be0 (oracle wild_eat).
func eat_turn(p: Dictionary) -> int:
	if not _snd_busy(p):
		h_sound.call(p, 3 if (int(vrand.call()) & 1) != 0 else 0xbe)
	var pos = h_thing_pos.call(int(p["busy"]))
	if pos == null:
		# The tree is gone: the first person on HIS cell who is not a wild man
		# and carries wood (the brave who felled it) is stared at.
		var cx: int = (int(p["px"]) >> 9) & 127
		var cy: int = (int(p["py"]) >> 9) & 127
		for t in h_cell_things.call(cx, cy):
			if _kind(t) == 1 and _sub(t) != Person.M_PERSON_WILD \
					and int(t.get("carrying", 0)) != 0:
				if not _locked(p):
					change(p, S_STARE)
				p["busy"] = _id(t)
				return 0
		p["state_timer"] = 0
	if _dec_timer(p) <= 0 or (int(p["flags"]) & 0x2004) != 0:
		return idle_ret(p)
	return 0


# State 6, inline at 0x4d342a (no fixture): walk to the berth point.
func thirst_turn(p: Dictionary) -> int:
	if bool(h_meet.call(p)):
		return 0
	if _dec_timer(p) <= 0:
		return idle_ret(p)
	var dest: Vector2i = p.get("dest", Vector2i.ZERO)
	var cls: int = int(h_cell_class.call(dest.x, dest.y))
	if (int(PopWorld.CLASS_FLAGS[cls & 15]) & 0x3c) == 0:
		return idle_ret(p)                         # the target is no longer shore
	# FUN_00432da0(&pos, 0x38, &dest, 2): |dx| < 58 and |dy| < 58, s16, unwrapped.
	if absi(Phys.fx(dest.x) - Phys.fx(int(p["px"]))) >= 0x38 + 2 \
			or absi(Phys.fy(dest.y) - Phys.fy(int(p["py"]))) >= 0x38 + 2:
		return 0
	p["thirst"] = (THIRST_BASE >> 1) + int(rand.call()) % (THIRST_BASE >> 1)
	return S_DRINK


# FUN_004d6e40 (oracle wild_drink).
func drink_turn(p: Dictionary) -> int:
	if _dec_timer(p) <= 0 or (int(p["flags"]) & 0x2004) != 0:
		return idle_ret(p)
	p["state_sub"] = (int(p["state_sub"]) - 1) & 0xff
	if int(p["state_sub"]) == 0:
		p["state_sub"] = 8 + int(rand.call()) % 12
		h_anim.call(p, ANIM_KNEEL if int(p.get("wild_anim", 0)) == ANIM_DRINK else ANIM_DRINK)
	if not _snd_busy(p):
		h_sound.call(p, 4 if (int(vrand.call()) & 1) != 0 else 0xbf)
	return 0


# State 0x22 (0x4d3930; no fixture): face the thing, 100..199 turns.
func stare_turn(p: Dictionary) -> int:
	var pos = h_thing_pos.call(int(p["busy"]))
	if pos == null:
		return idle_ret(p)
	var dx := _s16(int((pos as Vector2i).x) - int(p["px"]))
	var dy := _s16(int((pos as Vector2i).y) - int(p["py"]))
	_steer_angle(p, Phys.bearing(dx, dy))
	if _dec_timer(p) <= 0 or (int(p["flags"]) & 0x2004) != 0:
		return idle_ret(p)
	return 0


# One turn of whichever wild state he is in.
func run(p: Dictionary) -> void:
	match int(p["state"]):
		S_IDLE:
			turn(p)
		S_EAT_WALK:
			apply_ret(p, hunt_turn(p))
		S_DRINK_WALK:
			apply_ret(p, thirst_turn(p))
		S_EAT:
			apply_ret(p, eat_turn(p))
		S_DRINK:
			apply_ret(p, drink_turn(p))
		S_STARE:
			apply_ret(p, stare_turn(p))


# =============================================================================
# THE SEARCHES — FUN_004d48e0 / FUN_004d4a00 (oracle wild_search)
# =============================================================================

# Rings 0..12 from his FACING; the first cell holding a tree (`h_tree_at`).
# The engine's gate is cell flag 0x2 (OBSTACLE, FUN_0044fad0, sim/CellObstacle.gd)
# and then the first FOOD scenery on the cell's list — both live in People's
# `wild_food_at`, the `h_tree_at` it installs.
func find_tree(p: Dictionary) -> int:
	var cx: int = (int(p["px"]) >> 9) & 127
	var cy: int = (int(p["py"]) >> 9) & 127
	for o in Idle.walk(0, SEARCH_RADIUS, int(p["facing"])):
		var id := int(h_tree_at.call((cx + o.x) & 127, (cy + o.y) & 127))
		if id != 0:
			return id
	return 0


# The first cell whose class has a coast bit (& 0x3c) but not 0x20, a berth
# point, and the berth flag; then the one game draw that picks the point.
func find_berth(p: Dictionary) -> Variant:
	var cx: int = (int(p["px"]) >> 9) & 127
	var cy: int = (int(p["py"]) >> 9) & 127
	for o in Idle.walk(0, SEARCH_RADIUS, int(p["facing"])):
		var q := Vector2i((cx + o.x) & 127, (cy + o.y) & 127)
		var info: Array = h_berth_at.call(q.x, q.y)
		var cls := int(info[0])
		var f: int = int(PopWorld.CLASS_FLAGS[cls & 15])
		if (f & 0x3c) == 0 or not bool(info[1]) or (f & 0x20) != 0 \
				or int(CLASS_DRINK[cls & 15][2]) == 0:
			continue
		# FUN_004508f0(out, cell, cellword): the cell's half-cell coordinate bytes.
		return drink_point(cls, q.x * 2, q.y * 2, rand)
	return null


# =============================================================================
# THE WALKER — FUN_004e6d00's walking arm (NOT oracled; docs §8.7.3)
# =============================================================================
#
# The walking half is sim/PersonMover.gd; its configuration is reachable here
# under the names the wild tests and Main already use.
var mover = MoverO.new()
var world:
	get: return mover.world
	set(v): mover.world = v
var buildings:
	get: return mover.buildings
	set(v): mover.buildings = v
var people:
	get: return mover.people
	set(v): mover.people = v
var half_passable: Callable:
	get: return mover.half_passable
	set(v): mover.half_passable = v
var no_go: Callable:
	get: return mover.no_go
	set(v): mover.no_go = v


func _half_ok(hx: int, hy: int) -> bool:
	return mover._half_ok(hx, hy)


# FUN_005178d0 on this world.
func step_code(p: Dictionary, x: int, y: int) -> int:
	return mover.step_code(p, x, y)


# FUN_00518200(pos, 0): can a person stand here (0 yes; 1 building, 2 flag 4,
# 4 the terrain class is not walkable, 3 the mask says no)?
func standable(p: Dictionary) -> int:
	var x := int(p["px"])
	var y := int(p["py"])
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	if buildings != null and buildings.blocks_cell(cx, cy):
		return 1
	if no_go.is_valid() and bool(no_go.call(cx, cy)):
		return 2
	if (int(PopWorld.CLASS_FLAGS[world.terrain_class(cx, cy)]) & 1) == 0:
		return 4
	var hx := ((x >> 8) & 0xff) & 0xfe
	var hy := ((y >> 8) & 0xff) & 0xfe
	for d in [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
		if not _half_ok((hx + d.x) & 0xff, (hy + d.y) & 0xff):
			return 3
	return 0


# Convert Wild's search (0x5124aa..0x5124ec) shoves a wild man standing on
# unwalkable ground into state 8 sub 3: through leave/enter when he was in
# another state (not when locked — but the sub-state and first-turn flag are
# written regardless), then `+0x2d = 3`, `+0x0c |= 0x40000000`.
func push_out(p: Dictionary) -> void:
	if int(p["state"]) != S_IDLE:
		if not _locked(p):
			change(p, S_IDLE)
		p["state_sub"] = 3
		_set_first(p)
	elif int(p["state_sub"]) != 3:
		p["state_sub"] = 3
		_set_first(p)


# One game turn of movement for a person on foot: sim/PersonMover.gd.
func physics(p: Dictionary) -> void:
	mover.physics(p)


func _sidestep(p: Dictionary, x: int, y: int, speed: int) -> bool:
	return mover.sidestep(p, x, y, speed)
