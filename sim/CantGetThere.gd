extends RefCounted
#
# PERSON STATE 0x21, "CAN'T GET THERE" — enter hook FUN_004d9580, think
# FUN_004d9650 (D3DPopTB.exe). Decoded 2026-10-20, docs/engine/decodes/
# cant_get_there.md; both routines are held case for case to the exe's own
# execution (gamedata/oracle/cgt_enter.json, cgt_think.json — see
# test_cant_get_there).
#
# WHAT IT IS. A person whose ORDER's walk failed to plan stands still, keeps
# his order, and re-plans on a schedule (three ordinary re-plans 9 turns apart,
# the boat-mode escalation only for a tribe with Auto Use Vehicles, then one
# every 128 of his own turns). A timer climbs 7 per 8 turns and past a
# threshold he loses 0x38 health per 8 turns. A found route sends him back to
# his default state, where the command executor re-STARTs the order.
#
# SHAPE HERE. `think` and `enter` are PURE functions of a small record in the
# oracle fixtures' own field names, with the planner injected as a callable —
# so the fixtures drive exactly the code the game runs. The instance part is
# the wiring: it builds that record from one of our people dictionaries
# (People._state_turn calls `think_person`), owns the planner callable, and
# applies the result. Per-person fields kept on the person dictionary:
#   state_sub (+0x2d), cgt_a8 (+0xa8), cgt_aa (+0xaa), state_timer (+0x70),
#   flags (+0x0c), phase (+0x2e), health (+0x6e).
#
# OURS, named:
#   * The route-found exit hands the person back to the order machinery with
#     the route the re-plan produced (`on_found`), where the engine adopts the
#     route record and lets FUN_00432260 re-START the command. Our order walk
#     is Main._step_order, which reads `path`.
#   * `armageddon` is the flag
#     ([0x89d17c] & 2) a future Armageddon sets.
#   * Auto Use Vehicles (player+0x93d & 0x20): ON for every computer player,
#     OFF for the human at level start (FUN_0042b660, decode §7); the human's
#     is `auto_use_vehicles`, a debug setting, default OFF.
#   * "Lost" (FUN_004f39f0) is exposed as `is_lost` for GameAISim's module 5
#     (FETCH_LOST_PEOPLE), which is wired (GameAISim, AIVehicleTasks).

const Person = preload("res://sim/Person.gd")
const Messages = preload("res://sim/Messages.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

const STATE := 0x21
const ARMAGEDDON_STATE := 0x27         # the shaman's default under Armageddon

# +0x0c bits the think and the enter hook touch.
const F_ROLL := 0x8000                 # cleared by the roll entry
# +0x0c & 0x80 is "steer by HEADING" (+0x57 is an ANGLE, not a point; the
# physics 0x4e6df9, idle_movement.md 17.8), set by ~90 routines and cleared by
# every walk start. It is NOT a "boat skip": a heading-walker simply has no
# destination point to plan a vehicle re-plan to, so sub 2 is skipped. (Same
# bit as Wild.F_ANGLE.)
const F_HEADING := Person.FLAG_STEER_HEADING
const F_BUILDING_EXIT := 0x800         # set by sub 0's building exit
const F_LOCK := 0x100000               # the state lock
const F_DYING := 0x80000               # FUN_004e9050's bad-ground bit
const F_EXIT_MARK := 0x20000000
const F_FRESH := 0x40000000            # first turn of a (sub-)state
const F_TOP := 0x80000000              # cleared after every re-plan

# Constants (docs/engine/decodes/cant_get_there.md §8).
const TIMER_STEP := 7                  # 0x4d96ae, every 8 own turns
const THRESHOLD_HUMAN := 0x160         # 0x4d9686
const THRESHOLD_OTHER := 0x360
const THRESHOLD_NO_POP := 0x20         # player+0x941 & 0x40
const DRAIN := 0x38                    # 0x4d96c1
const SUB1_ATTEMPTS := 4               # a8 counts 4 -> 1: planner arg 3, 2, 1
const WAIT := 8                        # +0xaa reload
const SUB2_LAST := 8                   # planner arg 1..8
const LONG_RETRY_MASK := 0x7f          # 128 own turns
const LOST_SUB2_A8 := 4                # "lost" in sub 2 when a8 > 4
const ORDER_AGE_WINDOW := 2            # 0x4d960e
const SND_CANT_REACH := 0xe1           # 225 (226 for the shaman)
const HINT_FLAG: int = Messages.HINT_CANT_REACH    # 0x200000, raised at 0x4d9636
const HINT_ID := 0x25b                 # lang00 603

# Action-table rows (0x5a6d50 grid) the enter hook asks for.
const ROW_STAND := 0
const ROW_STAND_WOOD := 4
const ROW_ROLL := 2
const ROW_FLY := 12
const ROW_JUMP := 7                    # the pose anim setter forces (§6.2)

# ---- the wiring (set by Main) --------------------------------------------
var people = null
var world = null
# (p, from: Vector2i, to: Vector2i, a8: int) -> Dictionary {"route": int>0 on
# success, "cells": Array, "flags": Array}. Main supplies it; null = never finds.
var plan: Callable = Callable()
# (p) -> void: a route was found; the person's order resumes (Main re-plans /
# adopts), after the state has gone back to default.
var on_found: Callable = Callable()
# () -> void: age the planner's failure cache (FUN_004ec390).
var age_cache: Callable = Callable()
# (p) -> bool: the person's tribe is a computer player's.
var is_computer: Callable = Callable()
# (p) -> bool: a building stands on / owns his cell (the thing FUN_0040a3f0 finds).
var on_building: Callable = Callable()
# (p, row) -> void: apply the entry pose.
var on_enter: Callable = Callable()
var auto_use_vehicles := false         # the HUMAN's debug option; default OFF (computers: always on)
var armageddon := false                # [0x89d17c] & 2
var sulking: Callable = Callable()      # (owner) -> bool: player+0x941 & 0x40, set by Main
var no_drain := false                  # [0x89c668] & 4: the TUTORIAL bit, set only for level 79
		# (idle_movement.md §13) — clear in every campaign level, so false is DECODED, not presumed
var sound_events: Array = []           # [{"id","gx","gy"}] drained by Main
var hint_events: Array = []            # [{"flag","id","gx","gy"}] drained by Main
var enter_log: Array = []              # last entries, for tests
var local_player := 0
# [0x89bc22], the turn of the last click order, is NOT kept here: Main stamps
# it (`_last_click_turn`, at the click) and hands `enter` the difference as
# `order_age` — the only place the enter hook reads it (0x4d960e).
var now_turn := 0                      # [0x89d184], the INPUT-turn counter (clocks.md 1); fed the people turn count, equal at game speed 0


# =============================================================================
# THE ENTER HOOK — FUN_004d9580. Oracle: cgt_enter.
#   in  r: {subtype, flags0c, flags10, w78 (wood carried), hp, local (the
#           person is the local player's), armageddon, order_age}
#   out r gains: row, w5f, w70, sub, flags0c, hp, sound ([0, id, 1] | null),
#           hint ([flag, id] | null)
# =============================================================================
static func enter_record(r: Dictionary) -> Dictionary:
	var fc := int(r["flags0c"])
	var row := ROW_STAND_WOOD if int(r.get("w78", 0)) != 0 else ROW_STAND
	if (fc & F_DYING) != 0:
		if (int(r.get("flags10", 0)) & 0x400) != 0:
			row = ROW_FLY
		else:
			row = ROW_ROLL
			fc &= ~F_ROLL
	fc |= F_FRESH
	var out := {"row": row, "w5f": 0, "w70": 0, "sub": 0, "flags0c": fc & 0xffffffff,
		"hp": int(r["hp"]), "sound": null, "hint": null}
	if bool(r.get("armageddon", false)):
		out["hp"] = 0
	elif bool(r.get("local", false)) \
			and (int(r["order_age"]) & 0xffffffff) <= ORDER_AGE_WINDOW:
		out["sound"] = [0, SND_CANT_REACH + (1 if int(r["subtype"]) == 7 else 0), 1]
		out["hint"] = [HINT_FLAG, HINT_ID]
	return out


# =============================================================================
# THE THINK — FUN_004d9650. Oracle: cgt_think.
#   in  r: {subtype, kind (2 human, 1 computer), f941, f93d, f17c, f668, sub,
#           a8, aa, flags0c, t2e, t70, hp, bad_ground, on_building, x, y, tx,
#           ty}   (x,y = +0x3d/+0x3f, tx,ty = +0x4f/+0x51, 16-bit)
#   plan: Callable (a8, fx, fy, tx, ty) -> route id (0 = none); the cells are
#         the high bytes of the engine positions (half-cells).
#   Mutates r in place (sub, a8, aa, t70, hp, flags0c, state) and returns
#   {"ret": 0, "state", "plan": [a8,fx,fy,tx,ty] | null, "enter": [state,
#    flags0c] | null, "adopted", "uncached", "released"}.
# =============================================================================
static func default_state(subtype: int, f17c: int) -> int:
	if subtype == Person.M_PERSON_MEDICINE_MAN and (f17c & 2) != 0:
		return ARMAGEDDON_STATE
	return Person.idle_state(subtype)


static func _s8(v: int) -> int:
	v &= 0xff
	return v - 256 if v >= 128 else v


static func _s16(v: int) -> int:
	v &= 0xffff
	return v - 65536 if v >= 32768 else v


static func think_record(r: Dictionary, plan_fn: Callable) -> Dictionary:
	var res := {"ret": 0, "state": STATE, "plan": null, "enter": null,
		"adopted": 0, "uncached": 0, "released": 0, "w61": 0}
	var fc := int(r["flags0c"]) & 0xffffffff
	var sub := int(r["sub"]) & 0xff
	var a8 := int(r["a8"]) & 0xff
	var aa := _s8(int(r["aa"]))
	var t70 := _s16(int(r["t70"]))
	var hp := _s16(int(r["hp"]))
	var subtype := int(r["subtype"])
	var f17c := int(r.get("f17c", 0))
	var dflt := default_state(subtype, f17c)

	# 4.1 — the timer and the drain, every 8th own turn.
	if (int(r["t2e"]) & 7) == 0:
		var thr := THRESHOLD_NO_POP if (int(r.get("f941", 0)) & 0x40) != 0 \
			else (THRESHOLD_HUMAN if int(r["kind"]) == 2 else THRESHOLD_OTHER)
		if t70 < thr:
			t70 = _s16(t70 + TIMER_STEP)
		elif (int(r.get("f668", 0)) & 4) == 0:
			hp = _s16(hp - DRAIN)

	var go_default := false
	match sub:
		0:
			if bool(r.get("bad_ground", false)):
				# 0x4d97d8: the lock held across the enter keeps W1 out.
				fc |= F_LOCK
				go_default = true
				res["enter"] = [dflt, fc]
				fc = (fc & ~F_LOCK) | F_DYING
			elif bool(r.get("on_building", false)):
				fc |= F_LOCK
				go_default = true
				res["enter"] = [dflt, fc]
				res["w61"] = 0
				fc = (fc & ~F_LOCK) | F_BUILDING_EXIT | F_EXIT_MARK
			else:
				sub = 1
				fc |= F_FRESH
		1:
			if (fc & F_FRESH) != 0:
				fc &= ~F_FRESH
				aa = 0
				a8 = SUB1_ATTEMPTS
			if aa > 0:
				aa -= 1
			else:
				a8 = (a8 - 1) & 0xff
				if a8 == 0:
					sub = 2
					fc |= F_FRESH
				else:
					aa = WAIT
					fc = _replan(r, plan_fn, res, a8, fc)
		2:
			var skip := false
			if (fc & F_FRESH) != 0:
				fc &= ~F_FRESH
				aa = 0
				a8 = 1
				if (fc & F_HEADING) != 0 or (int(r.get("f93d", 0)) & 0x20) == 0:
					sub = 3
					fc |= F_FRESH
					skip = true
			if not skip:
				aa = _s8(aa - 1)
				if aa <= 0:
					fc = _replan(r, plan_fn, res, a8, fc)
					if int(res["adopted"]) == 0:
						aa = WAIT
						a8 = (a8 + 1) & 0xff
						if a8 > SUB2_LAST:
							sub = 3
							fc |= F_FRESH
		3:
			if (int(r["t2e"]) & LONG_RETRY_MASK) == 0:
				fc = _replan(r, plan_fn, res, 0, fc)
		_:
			pass

	if int(res["adopted"]) != 0:
		res["released"] = 1
		res["uncached"] = int(res["adopted"])
		go_default = true
		res["enter"] = [dflt, fc]
	if go_default:
		res["state"] = dflt
	r["flags0c"] = fc
	r["sub"] = sub
	r["a8"] = a8
	r["aa"] = aa
	r["t70"] = t70
	r["hp"] = hp
	r["state"] = int(res["state"])
	return res


# The re-plan wrapper FUN_004ea920 as the think calls it: the cells are the
# high bytes of the engine positions; afterwards `+0x0c &= 0x7fffffff`.
static func _replan(r: Dictionary, plan_fn: Callable, res: Dictionary, arg: int,
		fc: int) -> int:
	var fx := (int(r["x"]) >> 8) & 0xff
	var fy := (int(r["y"]) >> 8) & 0xff
	var tx := (int(r["tx"]) >> 8) & 0xff
	var ty := (int(r["ty"]) >> 8) & 0xff
	res["plan"] = [arg & 0xff, fx, fy, tx, ty]
	var route := 0
	if plan_fn.is_valid():
		route = int(plan_fn.call(arg & 0xff, fx, fy, tx, ty))
	fc &= ~F_TOP
	if route != 0:
		res["adopted"] = route
	return fc


# FUN_004f39f0 — "lost": the predicate the computer player's module 5 and the
# four executor drops read (§5.3). Module 5 (§10 step 6) is built on it:
# FETCH_LOST_PEOPLE (module 0x4e5ee0, task 17 0x4c9bf0) and the 16-turn inline
# pass 0x4617de are sim/AIVehicleTasks.gd, the DEFEND/ATTACK drops are
# GameAISim._drop_lost_members.
static func is_lost(p: Dictionary) -> bool:
	if int(p.get("state", 0)) != STATE:
		return false
	var sub := int(p.get("state_sub", 0))
	return sub == 3 or (sub == 2 and (int(p.get("cgt_a8", 0)) & 0xff) > LOST_SUB2_A8)


# =============================================================================
# WIRING
# =============================================================================

func _kind(p: Dictionary) -> int:
	return 1 if (is_computer.is_valid() and bool(is_computer.call(p))) else 2


# Put `p` into state 0x21: the common prologue + the enter hook. `order_age`
# is turns since the local player's last click order.
func enter(p: Dictionary, order_age: int, goal: Vector2i = Vector2i(-1, -1)) -> void:
	if int(p.get("state", 0)) == STATE:
		return
	# Both writers of 0x21 sit in the state-10 think (cant_get_there.md §1), so
	# a drowning (2) or dying (3) person can never reach it: a walk some other
	# caller plans for him while he sinks must not lift him out of the sink.
	if int(p.get("state", 0)) == Person.STATE_SINK or int(p.get("state", 0)) == Person.STATE_DEATH:
		return
	var fc := int(p.get("flags", 0)) & 0xffffffff
	var rec := {
		"subtype": int(p.get("subtype", 2)), "flags0c": fc,
		"flags10": int(p.get("flags2", 0)), "w78": int(p.get("wood", 0)),
		"hp": int(p.get("health", 0)),
		"local": int(p.get("owner", -1)) == local_player,
		"armageddon": armageddon, "order_age": order_age}
	var e := enter_record(rec)
	if people != null:
		people.set_state(p, STATE)
	else:
		p["prev_state"] = int(p.get("state", 0))
		p["state"] = STATE
	p["state_sub"] = 0
	p["speed"] = int(e["w5f"])
	p["state_timer"] = int(e["w70"])
	p["flags"] = int(e["flags0c"])
	p["health"] = int(e["hp"])
	p["cgt_a8"] = 0
	p["cgt_aa"] = 0
	if goal.x >= 0:
		p["cgt_goal"] = goal
	p["cgt_row"] = int(e["row"])
	if on_enter.is_valid():
		on_enter.call(p, int(e["row"]))
	if e["sound"] != null:
		sound_events.append({"id": int((e["sound"] as Array)[1]),
			"gx": int(p.get("gx", 0)), "gy": int(p.get("gy", 0))})
		hint_events.append({"flag": int((e["hint"] as Array)[0]),
			"id": int((e["hint"] as Array)[1]),
			"gx": int(p.get("ox", p.get("gx", 0))), "gy": int(p.get("oy", p.get("gy", 0)))})
	enter_log.append([int(p.get("thing", 0)), now_turn])
	if enter_log.size() > 64:
		enter_log.pop_front()


# The end of a game turn, after the thing loop (People.turn).
func end_of_turn() -> void:
	if age_cache.is_valid():
		age_cache.call()


# player+0x93d & 0x20 for this person's tribe (decode §7).
func auto_vehicles(p: Dictionary) -> bool:
	return _kind(p) == 1 or auto_use_vehicles


# The point sub 0 tests (+0x3d): his engine point when he has one (a walker
# on the mover, a rider in his seat), else his cell centre plus its offset.
static func ground_point(p: Dictionary) -> Vector2i:
	if p.has("px") and p.has("py"):
		return Vector2i(int(p["px"]) & 0xffff, int(p["py"]) & 0xffff)
	var x := int(p.get("gx", 0)) * 512 + 256
	var y := int(p.get("gy", 0)) * 512 + 256
	if p.get("sub") is Vector2:
		x += int(round((p["sub"] as Vector2).x * 512.0))
		y += int(round((p["sub"] as Vector2).y * 512.0))
	return Vector2i(x & 0xffff, y & 0xffff)


# FUN_0040a3f0(p, 0), sub 0's building test: the building whose 0x200-stamped
# MARKER cell holds his point (`test byte [cell+1], 2`, 0x40a42e; the id from
# `cell[+8] & 0x3ff`). The footprint's outer ring is open ground to it.
static func on_building_at(buildings, p: Dictionary) -> bool:
	if buildings == null:
		return false
	var gp := ground_point(p)
	return int(buildings.marker_building_on_cell((gp.x >> 9) & 127, (gp.y >> 9) & 127)) >= 0


# One think of one person in state 0x21 (People._state_turn).
func think_person(p: Dictionary) -> void:
	var gx := int(p.get("gx", 0))
	var gy := int(p.get("gy", 0))
	var goal := Vector2i(int(p.get("ox", gx)), int(p.get("oy", gy)))
	if p.has("cgt_goal"):
		goal = p["cgt_goal"]
	# Sub 0's ground test (0x4d96f5..0x4d9727): the bit of his POINT's half-cell
	# in mask A [0x96aa74] - the slope bitmap alone (a cell with 0x80004 is
	# cleared; relief over 384 is clear). It asks nothing about water: flat sea
	# passes, so a boat's rider, seated over open water, goes on to sub 1.
	var gp := ground_point(p)
	var bad: bool = world != null and not Phys.passable_at(world, gp.x, gp.y)
	var bld: bool = on_building.is_valid() and bool(on_building.call(p))
	var rec := {
		"subtype": int(p.get("subtype", 2)), "kind": _kind(p),
		"f941": 0x40 if (sulking.is_valid() and bool(sulking.call(int(p.get("owner", -1))))) else 0,
		"f93d": 0x20 if auto_vehicles(p) else 0,
		"f17c": 2 if armageddon else 0, "f668": 4 if no_drain else 0,
		"sub": int(p.get("state_sub", 0)), "a8": int(p.get("cgt_a8", 0)),
		"aa": int(p.get("cgt_aa", 0)), "flags0c": int(p.get("flags", 0)),
		"t2e": int(p.get("phase", 0)), "t70": int(p.get("state_timer", 0)),
		"hp": int(p.get("health", 0)), "bad_ground": bad, "on_building": bld,
		# Cell centres in engine units: the high byte is the half-cell.
		"x": gx * 512 + 256, "y": gy * 512 + 256,
		"tx": goal.x * 512 + 256, "ty": goal.y * 512 + 256}
	var found: Array = [null]
	var pf := func(a8: int, _fx: int, _fy: int, _tx: int, _ty: int) -> int:
		if not plan.is_valid():
			return 0
		var got: Dictionary = plan.call(p, Vector2i(gx, gy), goal, a8)
		if int(got.get("route", 0)) > 0:
			found[0] = got
			return int(got["route"])
		return 0
	var pre_flags := int(p.get("flags", 0))
	var res := think_record(rec, pf)
	p["state_sub"] = int(rec["sub"])
	p["cgt_a8"] = int(rec["a8"])
	p["cgt_aa"] = int(rec["aa"])
	p["state_timer"] = int(rec["t70"])
	p["health"] = int(rec["hp"])
	var fc := int(rec["flags0c"])
	# The bit sub 0 sets on bad ground is the mover's SLIDE bit (0x80000,
	# cant_get_there.md 5.1): from his next think's prologue the mover slides
	# him off the bad ground and FUN_004e9160 clears it when he settles
	# (sim/MoverPass.gd, mover_pass.md).
	var slide: bool = (pre_flags & F_DYING) == 0 and (fc & F_DYING) != 0
	p["flags"] = fc
	if slide and people != null and people.get("mover_pass") != null:
		people.mover_pass.claim(p)
	if int(res["state"]) != STATE:
		var to_state := int(res["state"])
		if people != null:
			people.set_state(p, to_state)
		else:
			p["state"] = to_state
		p["state_sub"] = 0
		p.erase("cgt_goal")
		if found[0] != null and on_found.is_valid():
			on_found.call(p, found[0])
