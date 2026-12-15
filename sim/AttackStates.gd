extends RefCounted
#
# THE ATTACK COMMAND'S SUB-STATES — FUN_0051a2a0, docs/engine/combat.md §21.3.
#
#   0  PICK       gate (FUN_00438af0) + FUN_0051c4c0 over the command's square;
#                 no hit -> the command is DONE
#   1  JOIN       a melee: approach (0x22), find a waiting spot (0x26), shuffle
#                 there (0x27/0x28), rejoin when its head count changes
#   2  PERSON     close on him (FUN_00439850, 0xe0): start a duel, wait by a
#                 duel (8), drop if he is in a melee, or go to the door (6)
#   4/5 PLAN      walk to an enemy plan and stand on it 18 turns; then delete it
#                 (FUN_004b9190 mode 3) unless he is a ghost
#   6  FOOTPRINT  a person standing on a building: walk to its door, duel mode 2
#   7  WAIT       16 turns after a refused join, then back to 0
#   8  DUEL WAIT  8 turns beside a duel, then re-pick round HIMSELF
#
# Driven two ways: `turn_person(p)` by the guard order (sim/GuardOrder.gd, its
# sub-state 0) for command 0xb, and `turn()` from Combat for a scan's 0x15 or
# a click's 0x1c that reached a PLAN (4/5), a man on a footprint (6) or a
# MELEE (1) — combat.md §27.
#
# A DROP is `+0x2d = 0`, fresh: the target is forgotten and sub-state 0 runs its
# first turn again next turn (the walk back to the command's square, then the
# pick); the command goes on, the scan's own 0x15 included (combat.md §27.8).
#
# EVERY TURN runs the routine's head first (`sub0_arm`: sub-state 0, sub-state
# 7 and the own-cell re-pick, 0x51a2a0..0x51a8db), then — in the same turn, as
# the engine's one call does — the arm of the sub-state it leaves him in. The
# RANDOM DRAWS are the routine's, taken where it takes them (§27.7): the speed
# rolls through `Combat.attack_roll`, the fidget, FUN_004391a0's heading.
#
# DEPARTURES, all ours:
#   * The close-in (sub-states 1 and 2) is the engine's on engine points
#     (`close_in`, combat.md §26); the door (6), the plan (4) and a waiting
#     spot (0x26) walk to their engine POINTS too (`_go_point`, the walk ending
#     in the 0x70 box) and test the box. A walker the point walker does not
#     carry stops at a cell centre, so for him the goal's cell stands in for
#     the box (`_at_goal`).
#   * Sub-states 2/6/8 and 4/5 are `person_arm` / `plan_arm`, held case for
#     case by the oracles `c1_attack_person` / `c1_attack_plan` (combat.md
#     §27.4, §27.5); 0, 7 and the re-pick are `sub0_arm` (`c1_attack_sub0`), 1
#     is `melee_arm` (`c1_attack_melee`), the door and plan walks `point_walk`
#     (`c1_point_walks`).
#   * A drop of an own machine on a 0x13 (the special slot's, a queued one)
#     still ENDS it, and a clicked 0x1c's machine (`resume`) gives the attack
#     back to Combat; the engine runs sub-state 0's first turn again for both.
#   * The first-turn walk of sub-state 0 walks to its engine POINT
#     (`_first_point`), ending in the attack's point-walk box, not a box of its
#     own (the engine's has none); the charge cry is not tracked for a machine.
#   * A FIREWARRIOR in a guard order picks with FUN_0051d0b0 over the ORDER's
#     square (FireWarriors.guard_pick) and his own think shoots; the attack ends
#     once that volley is over, so he returns to his slot after every target as
#     the engine's does. His own scan is shut by the gate while he guards.
#   * The waving animation of sub-state 5 and the fidget's cheer are not
#     drawn: the animation the routine set is left in `atk_anim` for a renderer.
#   * Sub-states 0x27/0x28's random turn-on-the-spot only sets the facing
#     (the engine turns him towards +0x57).
#   * `abank` is +0x33 (the animation bank) as far as this routine's own calls
#     set it: the stand bank after a halt, the walk bank after a roll.

const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const TargetPick = preload("res://sim/TargetPick.gd")
const AttackCommand = preload("res://sim/AttackCommand.gd")

const T_CLOSE := 0x40                  # +0x70 on entry to 1/2/4/6
const CLOSE_R := 0xe0                  # FUN_00439850's r
const ROUTE_PAD := 0x38
const SPOT_NEAR := 0x70                # arrive within this of a door / spot / plan
const WAIT_TURNS := 0x10               # sub-state 7
const DUEL_WAIT := 8                   # sub-state 8
const PLAN_TURNS := 0x12               # sub-state 5: 18 turns
const SPOT_GIVE_UP := 0x40             # 0x26's +0x70
const SHUFFLE_TURNS := 0x10            # 0x27 / 0x28
const ABOUT_TURN := 0x1f8              # 0x22: inside this of the goal and still no slot

const A_APPROACH := 0x22
const A_SPOT := 0x26
const A_SHUFFLE_AWAY := 0x27
const A_SHUFFLE := 0x28
const A_DOOR := 0x1e

# WEAK back-reference: the owner holds this object, so a strong
# ref here is a cycle RefCounted never frees (2026-11-18 leak hunt). A
# non-Object (a test's stand-in) is held strongly.
var _combat_w: WeakRef = null
var _combat_s = null
var combat:
	get: return _combat_w.get_ref() if _combat_w != null else _combat_s
	set(v):
		if v is Object:
			_combat_w = weakref(v)
			_combat_s = null
		else:
			_combat_w = null
			_combat_s = v
var walk: Callable = Callable()        # (p, cell: Vector2i) -> void
# FUN_004e9d80 for the close-in: (p, point: Vector2i) -> bool (the plan failed).
var walk_pt: Callable = Callable()
var construction = null                # sim/Construction.gd — plans to delete
var active: Array = []                 # persons holding an "atk" machine
var events: Array = []


func _init(combat_ = null) -> void:
	combat = combat_


# --- starting a machine --------------------------------------------------------

# Guard order c at p: the point command {0xb, flags 0, cell, r8, r9}.
func begin_guard(p: Dictionary, c: Dictionary) -> void:
	var cell: Vector2i = c["cell"]
	var cmd := {"type": 0xb, "flags": 0, "hx": (cell.x * 2) & 0xfe, "hy": (cell.y * 2) & 0xfe,
		"rx": int(c["r8"]), "ry": int(c["r9"])}
	_begin(p, cmd, false)


# An attack on a PERSON whose sub-state 2 found him standing on a building
# footprint (0x51adb3..0x51ae0e: on the fresh turn and one turn in four,
# `cell(target) & 0x200` -> 0x51aead, sub-state 6 with `+0x72` = that
# building). Combat._approach_all is our sub-state 2 and hands him over here.
func begin_footprint(p: Dictionary, cmd: Dictionary, t: Dictionary, bid: int) -> void:
	_begin(p, cmd, true)
	var s: Dictionary = p["atk"]
	s["first"] = false
	s["target"] = t
	s["bldg"] = bid
	s["sub"] = 6
	s["fresh"] = true


# A scan-made 0x15 whose pick was a PLAN: sub-state 4 at once.
func begin_plan(p: Dictionary, cmd: Dictionary, plan_view: Dictionary) -> void:
	_begin(p, cmd, true)
	var s: Dictionary = p["atk"]
	s["first"] = false
	s["plan"] = plan_view["ref"]
	s["sub"] = 4
	s["fresh"] = true


# A scan-made 0x15 or a clicked 0x1c whose target is in a MELEE: sub-state 1
# (FUN_0051c3c0's kind 1 -> SUB[1] = 1): close on the melee, join it if it
# has a slot, else stand at a waiting spot and rejoin when its head count
# changes (combat.md §21.3, §27.3). `resume` (a clicked attack's target and
# command) is put back when the machine drops, as FUN_0051fce0 keeps a 0x1c
# while its target lives.
func begin_melee(p: Dictionary, cmd: Dictionary, f: Dictionary, resume = null) -> void:
	_begin(p, cmd, true)
	var s: Dictionary = p["atk"]
	s["first"] = false
	s["melee"] = f
	s["heads"] = int(f["count"])
	s["a8"] = A_APPROACH
	s["close_fresh"] = true
	s["sub"] = 1
	s["fresh"] = true
	if resume != null:
		s["resume"] = resume


# A command put in the SPECIAL slot (+0x9b, FUN_00436d00(p, cmd, -1)) — the
# drum-tower alarm's shared 0x13 (sim/DrumAlarm.gd, combat.md 22.12). It runs as
# a machine the scan owns; a guard's own order yields to it (`atk_scan`), and
# when it finishes `special_done` lets the executor move a guard on to his next
# marker (GuardOrder.special_done, combat.md 21.5).
var special_done: Callable = Callable()     # (p) -> void


func begin_special(p: Dictionary, cmd: Dictionary) -> void:
	_begin(p, cmd, true)
	p["atk"]["special"] = true
	p["atk_scan"] = true
	# FUN_00436d00(p, cmd, -1), 0x436d72..0x436da2: unless `+0x14 & 0x2000000`
	# (`sp_keep`, which the alarm sets after its call), `+0x83` = his half-cell
	# + 1 - here the cell he stands on (`sp_home`), where FUN_0043d0e0 sends him
	# back when the special command ends (_special_over).
	if not bool(p.get("sp_keep", false)):
		var cx := (int(p["px"]) >> 9) & 127 if p.has("px") else int(p.get("gx", 0))
		var cy := (int(p["py"]) >> 9) & 127 if p.has("py") else int(p.get("gy", 0))
		p["sp_home"] = Vector2i(cx, cy)


# A 0x13 at the HEAD OF THE QUEUE (FUN_0051a2a0 run as the person's current
# command): the AI's attack-area orders — the fight's soldiers and
# firewarriors (`0x0043b540`, radius 4) and the assault's ring push (`0x13,
# 0x808`, radius 8; ai-computer-player.md "The assault orders"). PersonCommands
# drives it (`turn_queued`) and retires the record when it ends; `turn()` skips
# it.
func begin_queued(p: Dictionary, cmd: Dictionary) -> void:
	_begin(p, cmd, true)
	p["atk"]["queued"] = true


# One turn of a queued 0x13; true = done (the machine has been ended).
func turn_queued(p: Dictionary) -> bool:
	var s = p.get("atk")
	if s == null or not bool(s.get("queued", false)):
		return true
	if bool(p.get("dead", false)) or turn_person(p) or bool(s.get("dead_end", false)):
		end(p)
		return true
	return false


# FUN_0043d0e0 as the special slot empties (Main): if `sp_home` (+0x83) is a
# cell holding a building of his own tribe, a command 8 (enter; finished and
# on a footprint cell) or 6 (work on it) at the head of his queue, when his
# subtype may take it (table 0x5a7dc4); then the bit and +0x83 are cleared.
var special_return: Callable = Callable()   # (p, cell: Vector2i) -> void


func _special_over(p: Dictionary) -> void:
	p.erase("atk_scan")
	var home = p.get("sp_home", null)
	p.erase("sp_home")
	p.erase("sp_keep")                       # 0x43d2c8: `+0x14 &= ~0x2000000`, +0x83 = 0
	if home is Vector2i and special_return.is_valid() and not bool(p.get("dead", false)):
		special_return.call(p, home)
	if special_done.is_valid():
		special_done.call(p)


func _begin(p: Dictionary, cmd: Dictionary, own: bool) -> void:
	var spd = p.get("atk_spd")                   # the speed his last roll left (+0x5f)
	end(p)
	if spd != null:
		p["atk_spd"] = spd
	p["atk"] = {"cmd": cmd, "sub": 0, "fresh": true, "first": true, "own": own, "a8": 0,
		"t70": 0, "melee": null, "target": null, "plan": null, "bldg": -1, "heads": 0,
		"goal": Vector2i(-1, -1), "walk_cell": Vector2i(-1, -1), "age": 0, "spot": Vector2i(-1, -1),
		"t8": 0, "close_fresh": true, "after_fight": false, "claimed": null}
	active.append(p)


func end(p: Dictionary) -> void:
	p.erase("atk_spd")
	p.erase("atk_anim")
	if p.has("atk"):
		if bool(p["atk"].get("special", false)):
			p.erase("atk_scan")                  # the special slot is free again
		_release_claim(p["atk"])
		p.erase("atk")
	var i := active.size() - 1
	while i >= 0:
		if is_same(active[i], p):
			active.remove_at(i)
		i -= 1


func has_machine(p: Dictionary) -> bool:
	return p.has("atk")


# --- driving -------------------------------------------------------------------

# The machines Combat owns (scan-started): once per game turn.
func turn() -> void:
	# `events` (the halts) is drained by Combat.turn, which hands them to Main
	# with its own; a guard's machine, driven by GuardOrder earlier in the
	# turn, has left its events here too.
	for p in active.duplicate():
		var s = p.get("atk")
		if s == null:
			continue
		# Stepped already in his own think this turn (step_in_think).
		if combat != null and bool(combat.fights_first) and bool(s.get("own", false)) \
				and int(s.get("think_turn", -1)) == int(combat._turn_no):
			continue
		_step_one(p, s)


# THE EXECUTOR IN HIS OWN THINK. State 10's handler runs the attack command
# (FUN_00432590 -> FUN_0051a2a0) inside the person's think, after his mover
# (0x4d32d6), and the main pass runs the people newest first (turn_order.md
# §2). So under Main's order (Combat.fights_first) a scan-started machine
# steps in its owner's slot of People.turn, called from
# Combat.person_think_tail, not in a pass of its own after every think: two
# men re-picking in one turn draw their speed rolls newest first (fight_whole
# `braves_3v3` turn 244: p5's two rolls, then p4's — FUN_0051a2a0 entered for
# p5 first). A guard's machine (`own` false) stays with GuardOrder. combat.md
# §29.1 fix 27.
func step_in_think(p: Dictionary) -> void:
	var s = p.get("atk")
	if s == null or not bool(s.get("own", false)):
		return
	if combat != null:
		s["think_turn"] = int(combat._turn_no)
	_step_one(p, s)


func _step_one(p: Dictionary, s: Dictionary) -> void:
	if not bool(s["own"]):
		# A guard's: GuardOrder drives it; drop it if the order is gone.
		var h: Array = p.get("cmds", [])
		if bool(p.get("dead", false)) or h.is_empty() or int(h[0]["type"]) != 0xb:
			end(p)
		return
	if bool(s.get("queued", false)):
		# PersonCommands drives it; a cleared or replaced queue ends it.
		var hq: Array = p.get("cmds", [])
		if bool(p.get("dead", false)) or hq.is_empty() or not is_same(hq[0], s["cmd"]):
			end(p)
		return
	if bool(s.get("hold", false)):
		s.erase("hold")                      # begun by a drop this turn (Combat.redo_pick)
		return
	# A man in state 3 (dying) runs no command: his executor is state 10's
	# handler. The fight link the death's enter clears (combat.md §29,
	# FUN_004a3940) no longer keeps him out of a join, so the machine ends.
	if bool(p.get("dead", false)) or int(p.get("state", 0)) == Person.STATE_DEATH \
			or turn_person(p) or bool(s.get("dead_end", false)):
		var was_special := bool(s.get("special", false))
		var res = s.get("resume")
		# The scan's 0x15 found nothing more: the command is over, and the
		# walk its first turn asked for goes no further (OURS: the engine's
		# next state takes his movement over).
		if bool(s.get("idle_end", false)) and not bool(p.get("dead", false)) \
				and int(s["cmd"].get("type", 0)) == AttackCommand.CMD_ATTACK_AUTO:
			events.append({"kind": "halt", "person": p})
		var cmd_done: Dictionary = s["cmd"]
		end(p)
		if was_special:
			_special_over(p)
		if res != null and not bool(p.get("dead", false)) and combat != null:
			combat.resume_clicked(p, res)
		elif combat != null and not bool(p.get("dead", false)) and not bool(s.get("handed", false)) \
				and not p.has("batk") and not bool(p.get("fw_auto", false)) \
				and int(p.get("state", 0)) != Person.STATE_DEATH and int(p.get("fight", 0)) == 0:
			# The executor's end of a finished command (0x432a65): the 0x15's
			# type flags carry 0x20, so +0x68 becomes the command's own point
			# (FUN_004389c0, flag 0x800: the cell the scan was made from),
			# moved to a building's door (FUN_00432520). State 17's entry
			# walks him back there (combat.md 29.3).
			combat.rest_from_command(p, cmd_done)


# One turn of p's machine; true = the command is done.
func turn_person(p: Dictionary) -> bool:
	var s = p.get("atk")
	if s == null or bool(p.get("dead", false)):
		return true
	if int(p.get("fight", 0)) != 0:
		s["after_fight"] = true
		return false
	if bool(s["after_fight"]):
		# The fight he started or joined is over: the target is gone (a drop).
		s["after_fight"] = false
		_drop(p, s)
	s["age"] = int(s["age"]) + 1
	if int(p["subtype"]) == Person.M_PERSON_SUPER_WARRIOR and int(s["cmd"]["type"]) in [0xb, 0x13]:
		return _firewarrior(p, s)
	# 0x51a2a0..0x51a8db: sub-state 0, sub-state 7 and the own-cell re-pick,
	# then the dispatch in the same call.
	if _sub0(p, s):
		return true
	if not p.has("atk"):
		return true                              # handed to the building attack
	match int(s["sub"]):
		1: return _join(p, s)
		2: return _person(p, s)
		4, 5: return _plan(p, s)
		6: return _footprint(p, s)
		8: return _duel_wait(p, s)
	return false


# --- helpers ---------------------------------------------------------------------

func _go(sub_state: Dictionary, sub: int) -> void:
	sub_state["sub"] = sub
	sub_state["fresh"] = true


func _walk(p: Dictionary, s: Dictionary, pt: Vector2i) -> void:
	s["goal"] = pt
	var cell := Vector2i((pt.x >> 9) & 127, (pt.y >> 9) & 127)
	if s["walk_cell"] != cell or not bool(p.get("ordered", false)):
		s["walk_cell"] = cell
		if walk.is_valid():
			walk.call(p, cell)


func _upos(p: Dictionary) -> Vector2i:
	return combat.unit_pos(p)


# Drop the target (the engine's `+0x2d = 0`, fresh); the command goes on unless
# it is the scan's own, which ends.
func _drop(p: Dictionary, s: Dictionary) -> void:
	_release_claim(s)
	s["target"] = null
	s["melee"] = null
	s["plan"] = null
	s["bldg"] = -1
	s["close_fresh"] = true
	s["door_entry"] = false
	_go(s, 0)
	# Sub-state 0 entered FRESH runs the first-turn block (0x51a39d): the click
	# walk back towards the command's square, then the pick. The scan's own
	# 0x15 is not retired by a drop (0x51bd08 returns "carry on"): it re-picks.
	s["first"] = true
	if bool(s["own"]) and int(s["cmd"].get("type", 0)) != AttackCommand.CMD_ATTACK_AUTO:
		s["dead_end"] = true


# The engine's release at a command RETIRE is FUN_0051ff40, gated by
# FUN_004da1d0 (state 10/0x21, current command 0x13/0x15 not cancelled,
# sub-state 1): ours also releases for a clicked 0x1c, a guard order and a
# cancel, where the engine leaves the claim to decay (combat.md §28).
func _release_claim(s: Dictionary) -> void:
	var f = s.get("melee")
	if f != null and f is Dictionary:
		# melee[+0x10] &= ~0x100000; melee[+0x31]-- if non-zero
		f["claim"] = int(f.get("claim", 0)) & ~TargetPick.CLAIM_ORD
		if int(f.get("claim_n", 0)) > 0:
			f["claim_n"] = int(f["claim_n"]) - 1


func _live_person(q) -> bool:
	return q != null and not bool(q.get("dead", false)) and int(q["health"]) > 0


# FUN_00439850(p, r) — THE CLOSE-IN, as the engine's own arithmetic over a
# view of the person. DECODED, oracle `c1_close_in` (3000 calls of the routine
# with FUN_004e9d80 and FUN_004d4f40 stubbed; combat.md §26):
#
#   entry (+0x76 & 0x10): clear it; +0x10 = (+0x10 & ~0x10007) | 0x10000; roll a
#     speed (FUN_004d4f40); ROUTE to the target's position (FUN_004e9d80, which
#     sets +0x4f); face him: a = atan(s16 dx, -s16 dy) & 0x7ff -> +0x57 (only
#     under +0x0c & 0x80), +0x5d, +0x26 (+0x400 under +0x0c & 0x8000);
#     +0x0c |= 0x200 (the mover's arrival clamp)
#   target things[+0x72] missing, dead (+0x0c & 1) or type 0     -> 2
#   target aboard (+0x9f) and the chooser lacks person_type 0x20  -> 2
#   --(short)+0x70 == 0                                            -> 2
#   |s16 +0x4f - s16 t.x| >= r/2 + 0x38 on either axis -> re-ROUTE to t
#   |s16 +0x4f - s16 x| < r + 0x38 on both axes -> 1, else 0
#   and last: +0x10 & 0x10000000 (the failed plan) -> cleared, answer 3
#
# The deltas of the last two tests are plain signed 16-bit differences with NO
# torus fold (movsx, sub, abs), as in the pick gate. `v` keys: f76 f10 f0c sub
# t70 r x y gx gy, target (null or {dead, type, x, y, aboard}); written back:
# f76 f10 f0c gx gy t70 f57 f5d f26, `rolls` (count) and `routes` ([Vector2i]).
# Returns the answer. An optional `route` Callable (pt) -> bool is the live
# FUN_004e9d80: it walks him and answers whether the plan FAILED, which (like
# FUN_004e9e80, which clears the bit and a failed plan sets it again) replaces
# the failed bit in f10 before the last test reads it.
const CLOSE_ENTRY := 0x10              # +0x76 & 0x10, the sub-state's fresh mark
const PT_CARRIES := 0x20               # person_type[+0x2d] & 0x20 (the firewarrior)


static func close_in(v: Dictionary) -> int:
	var routes: Array = v.get("routes", [])
	v["routes"] = routes
	var t: Variant = v.get("target")
	if (int(v["f76"]) & CLOSE_ENTRY) != 0:
		v["f76"] = int(v["f76"]) & ~CLOSE_ENTRY
		v["f10"] = (int(v["f10"]) & ~0x10007) | 0x10000
		v["rolls"] = int(v.get("rolls", 0)) + 1
		var ops: Array = v.get("ops", [])
		v["ops"] = ops
		ops.append("roll")                       # 0x439882, before the route (0x43989a)
		var rl: Variant = v.get("roll")
		if rl is Callable and (rl as Callable).is_valid():
			(rl as Callable).call()
		var tx := 0
		var ty := 0
		if t != null:
			tx = int(t["x"]) & 0xffff
			ty = int(t["y"]) & 0xffff
		v["gx"] = tx
		v["gy"] = ty
		_route(v, routes, Vector2i(tx, ty))
		var a := Phys.atan_engine(Phys.s16(tx - int(v["x"])), -Phys.s16(ty - int(v["y"]))) & 0x7ff
		var f0c := int(v["f0c"])
		if (f0c & 0x80) != 0:
			v["f57"] = a
		v["f5d"] = a
		v["f26"] = (a + 0x400) & 0x7ff if (f0c & 0x8000) != 0 else a
		v["f0c"] = f0c | 0x200
	var ret := 2
	var live: bool = t != null and not bool(t.get("dead", false)) and int(t.get("type", 1)) != 0
	if live and bool(t.get("aboard", false)):
		var sub := int(v["sub"])
		var tf: int = int(Person.PERSON_TYPE_FLAGS[sub]) if sub >= 0 \
			and sub < Person.PERSON_TYPE_FLAGS.size() else 0
		live = (tf & PT_CARRIES) != 0
	if live:
		v["t70"] = Phys.s16(int(v["t70"]) - 1)
		if int(v["t70"]) != 0:
			var tx2 := Phys.fx(int(t["x"]))
			var ty2 := Phys.fy(int(t["y"]))
			var r := int(v["r"])
			var lim := (r >> 1) + ROUTE_PAD
			if absi(Phys.fx(int(v["gx"])) - tx2) >= lim or absi(Phys.fy(int(v["gy"])) - ty2) >= lim:
				v["gx"] = int(t["x"]) & 0xffff
				v["gy"] = int(t["y"]) & 0xffff
				_route(v, routes, Vector2i(int(v["gx"]), int(v["gy"])))
			var near := r + ROUTE_PAD
			ret = 1 if absi(Phys.fx(int(v["gx"])) - Phys.fx(int(v["x"]))) < near \
				and absi(Phys.fy(int(v["gy"])) - Phys.fy(int(v["y"]))) < near else 0
	if (int(v["f10"]) & AttackCommand.FLAG_PLAN_FAILED) != 0:
		v["f10"] = int(v["f10"]) & ~AttackCommand.FLAG_PLAN_FAILED
		ret = 3
	return ret


static func _route(v: Dictionary, routes: Array, pt: Vector2i) -> void:
	routes.append(pt)
	var ops: Array = v.get("ops", [])
	v["ops"] = ops
	ops.append("route")
	var rc: Variant = v.get("route")
	if rc is Callable and (rc as Callable).is_valid():
		var failed := bool((rc as Callable).call(pt))
		v["f10"] = (int(v["f10"]) & ~AttackCommand.FLAG_PLAN_FAILED) \
			| (AttackCommand.FLAG_PLAN_FAILED if failed else 0)


# FUN_00439850 on a live person: `close_in` over his fields, each route walked
# through `walk_pt` (Main's FUN_004e9d80 on the engine walker), the answer and
# the entry's face applied. `tgt` is the thing +0x72 names — a person or a
# melee — or null. `s` holds the sub-state's own fields: close_fresh (the entry
# mark, +0x76 & 0x10, set by every fresh sub-state), t70 (+0x70) and goal
# (+0x4f). 0 walking, 1 arrived, 2 give up (gone, or the 64 turns spent),
# 3 his plan failed.
func _close(p: Dictionary, s: Dictionary, tgt: Variant, r: int) -> int:
	return close_live(combat, p, s, tgt, r, walk_pt,
		func(q: Dictionary, pt: Vector2i) -> void: _walk(q, s, pt))


# The same for any holder of those fields (Combat._approach_all keeps them on
# the person as `atk_cl`). `walk_point` (p, pt) -> bool walks him to the POINT
# and answers whether the plan failed; `walk_cell` (p, pt) is the fallback when
# there is none.
static func close_live(cb, p: Dictionary, s: Dictionary, tgt: Variant, r: int,
		walk_point: Callable, walk_cell: Callable) -> int:
	var u: Vector2i = cb.close_pos(p)
	var g: Vector2i = s.get("goal", Vector2i(-1, -1))
	if g.x < 0:
		g = u
	var entering := bool(s.get("close_fresh", false))
	var v := {"f76": CLOSE_ENTRY if entering else 0,
		"f10": int(p.get("flags2", 0)), "f0c": int(p.get("flags", 0)),
		"sub": int(p.get("subtype", 2)), "t70": int(s.get("t70", T_CLOSE)), "r": r,
		"x": u.x, "y": u.y, "gx": g.x, "gy": g.y,
		"f57": 0, "f5d": int(p.get("facing", 0)), "f26": 0}
	if entering:
		s["close_fresh"] = false
		v["t70"] = T_CLOSE                     # the sub-state's fresh `+0x70 = 0x40` (0x51adaa)
	if tgt != null and tgt is Dictionary:
		var td: Dictionary = tgt
		var tp: Vector2i = cb.close_pos(td) if td.has("subtype") \
			else Vector2i(int(td["x"]) & 0xffff, int(td["y"]) & 0xffff)
		v["target"] = {"dead": bool(td.get("dead", false)), "type": 1, "x": tp.x, "y": tp.y,
			"aboard": int(td.get("held", 0)) != 0 or int(td.get("veh", 0)) != 0}
	v["roll"] = func() -> void:
		if cb != null and cb.has_method("attack_roll"):
			cb.attack_roll(p)
	v["route"] = func(pt: Vector2i) -> bool:
		s["goal"] = pt
		if walk_point.is_valid():
			return bool(walk_point.call(p, pt))
		# The cell walk: a walk start clears the bit, a failed plan sets it.
		p["flags2"] = int(p.get("flags2", 0)) & ~AttackCommand.FLAG_PLAN_FAILED
		if walk_cell.is_valid():
			walk_cell.call(p, pt)
		return (int(p.get("flags2", 0)) & AttackCommand.FLAG_PLAN_FAILED) != 0
	var ret := close_in(v)
	s["t70"] = int(v["t70"])
	s["goal"] = Vector2i(int(v["gx"]), int(v["gy"]))
	# Only the failed bit of +0x10 is carried here. The entry's `|= 0x10000`
	# (the step test's second arm and the planner's pass-through, target row)
	# is derived where the walk starts: Main._walker_pass_ctx gives an attack in
	# sub-state 1 / 2 BIT_TARGET, and _ew_begin hands it to the mover's
	# step_code_pass as `pass_ctx`.
	p["flags2"] = (int(p.get("flags2", 0)) & ~AttackCommand.FLAG_PLAN_FAILED) \
		| (int(v["f10"]) & AttackCommand.FLAG_PLAN_FAILED)
	if entering:
		p["facing"] = int(v["f5d"])              # he turns to face him at once
		p["flags"] = int(p.get("flags", 0)) | 0x200   # `+0x0c |= 0x200`, the arrival clamp
	return ret


# --- the live draws and animation bank ----------------------------------------------

const BANK_WALK := 0x28                # action row 1 (run) for subtypes 2..6
var _fid_t: Dictionary = {}


# The engine's animation tables as `fidget` reads them, from the live tables
# (gamedata/animations.json through Combat): the action rows 0x5a6d50 (stride
# 9 words, columns the subtypes) — stand rows 0 / 2 / 4 / 12 and the three
# CHEER rows 21..23 (0x5a6eca) — and each animation's bank as the VSTART record
# (our bank index * 8) and selector.
static func fid_tables(cb) -> Dictionary:
	var rows: Array = cb._rows
	var t := {"stand": {}, "fid": [], "anim": {}, "sel3": []}
	for row in [0, 2, 4, 12]:
		t["stand"][str(row)] = _row_ids(rows, row)
	for row in [21, 22, 23]:
		(t["fid"] as Array).append(_row_ids(rows, row))
	for id in cb._anims:
		var a: Dictionary = cb._anims[id]
		t["anim"][str(id)] = [int(a["bank"]) * 8, int(a["selector"])]
	var sel3: Array = []
	for k in range(64):
		sel3.append(int(cb._sel_all.get(str(k), {}).get("step", 0)))
	t["sel3"] = sel3
	return t


# One action row, indexed by SUBTYPE (the table's column 0 is subtype 1).
static func _row_ids(rows: Array, row: int) -> Array:
	var out: Array = [-1]
	if row < rows.size():
		for x in (rows[row] as Array):
			out.append(-1 if x == null else int(x))
	while out.size() < 9:
		out.append(-1)
	return out


# Sub-state 5's animation tables for `plan_arm`: 0x5a6dce is action row 7,
# 0x5a6d98 row 4 (the stand under a load).
func _wave_tables() -> Dictionary:
	if combat == null or (combat._rows as Array).is_empty():
		return {}
	return {"dce": _row_ids(combat._rows, 7), "d98": _row_ids(combat._rows, 4)}


# FUN_004d4f40 live: one draw of the game RNG for his walking speed; the walk
# animation's bank is not a stand bank.
func _roll(p: Dictionary) -> void:
	if combat != null:
		combat.attack_roll(p)
	p["abank"] = BANK_WALK
	p.erase("atk_anim")


# FUN_00520300 for anyone but a firewarrior, after a pick that hit: the roll,
# then the disembark towards the command's point (combat.md §27.7).
func _picked(p: Dictionary, cmd: Dictionary) -> void:
	_roll(p)
	if combat != null:
		combat.pick_disembark(p, cmd)


# FUN_004d4ee0 live: he stops, on his STAND animation.
func _halt(p: Dictionary) -> void:
	events.append({"kind": "halt", "person": p})
	p["abank"] = _stand_bank(p)
	p.erase("atk_anim")


func _tables() -> Dictionary:
	if _fid_t.is_empty() and combat != null and not (combat._rows as Array).is_empty():
		_fid_t = fid_tables(combat)
	return _fid_t


func _stand_bank(p: Dictionary) -> int:
	var t := _tables()
	var sub := int(p["subtype"])
	if t.is_empty() or sub < 0 or sub > 8:
		return 0
	var row := "4" if int(p.get("carrying", 0)) != 0 else "0"
	var id := int(t["stand"][row][sub])
	return int(t["anim"][str(id)][0]) if t["anim"].has(str(id)) else 0


# FUN_004d4da0(p, n) live: `fidget` over his bank, the draws from the game RNG.
# Brave .. shaman only (the tables hold no row for anyone else).
func _fidget(p: Dictionary, n: int) -> void:
	var t := _tables()
	var sub := int(p["subtype"])
	if t.is_empty() or combat.people == null or sub < Person.M_PERSON_BRAVE \
			or sub > Person.M_PERSON_MEDICINE_MAN:
		return
	var st := {"sub": sub, "bank": int(p.get("abank", 0)), "sel": 0,
		"f78": 1 if int(p.get("carrying", 0)) != 0 else 0, "f0c": 0, "f11": 0}
	var d := fidget(st, n, combat.people.rand, t)
	p["abank"] = int(st["bank"])
	if d == 2:
		p["atk_anim"] = int(st["anim"])          # the cheer, for one turn
		# +0x7e = the cheer's length, frames * (step + 1) as a signed byte
		# product (0x4d4ea6..0x4d4ed0): the mover's turn divisor until the
		# top-of-think countdown (People.turn, 0x4d4356) spends it.
		var ln := int(combat.anim_id_len(int(st["anim"]))) & 0xff
		if ln != 0:
			p["cheer7e"] = ln
		else:
			p.erase("cheer7e")
	else:
		p.erase("atk_anim")


func _rand() -> int:
	return int(combat.people.rand()) if combat != null and combat.people != null else 0


# FUN_004e9d80 on sub-state 0's first turn: the walk into the order's square
# (FUN_0051c110's point; 0 = he stands in it already).
func _first_walk(p: Dictionary, s: Dictionary, r: Dictionary) -> void:
	if int(r["ret"]) != 0:
		# The route request rolls nothing (he keeps +0x5f; the roll, when the
		# gate is shut or the pick hits, follows in this same call).
		if not p.has("atk_spd"):
			p["atk_spd"] = maxi(int(p.get("speed", 0)), 1)
		_first_point(p, s, Vector2i(int(r["x"]), int(r["y"])))


# The first-turn walk itself, FUN_004e9d80 to the point (0x51a3e0 / 0x51a419):
# a route request whose goal +0x4f IS the point, walked like the door, plan and
# spot walks (`_go_point`). As a CELL walk, a point in the cell he already
# stood in ended at once (ORDER_DONE the same tick) and he never moved: the
# order-spam class `sub=0` of the battle soak (battle_soak.md row 5).
# OURS: the engine's arm tests no box for this walk (the mover's arrival clamp
# +0x0c & 0x200 lands him on the point and the walk is replaced by the next
# pick's); our walker needs an end, so it takes the attack's point-walk default
# (r = 0 -> Main.ATK_WALK_R, 0x118), not a decoded box. It goes through
# `walk_pt`, the close-in's command walk, because the cell walk it replaces kept
# his queue (a guard's 0xb) and `Combat.route_point` would not; a seated
# passenger's request moves nothing, as in route_point.
func _first_point(p: Dictionary, s: Dictionary, pt: Vector2i) -> void:
	var q := Vector2i(pt.x & 0xffff, pt.y & 0xffff)
	if not walk_pt.is_valid() or combat == null:
		_walk(p, s, q)
		return
	s["goal"] = q
	s["walk_cell"] = Vector2i((q.x >> 9) & 127, (q.y >> 9) & 127)
	if combat.seated_passenger.is_valid() and bool(combat.seated_passenger.call(p)):
		return
	combat.approach_routes += 1
	p.erase("atk_r")
	walk_pt.call(p, q)


# --- the routine's head: sub-state 0, sub-state 7, the own-cell re-pick ------------
#
# `sub0_arm` on the live person. True = the command is done.
func _sub0(p: Dictionary, s: Dictionary) -> bool:
	var cmd: Dictionary = s["cmd"]
	var sub := int(s["sub"])
	var fresh := bool(s["fresh"])
	if sub == 0:
		fresh = bool(s["first"]) or fresh
	var v := {"sub": sub, "fresh": fresh, "ctype": int(cmd.get("type", 0)),
		"turn": int(p.get("phase", 0)), "f76": 0, "f10": 0, "f35": 0,
		"t70": int(s["t70"]), "a8": int(s["a8"]),
		"hx": (int(p["gx"]) * 2) & 0xfe, "hy": (int(p["gy"]) * 2) & 0xfe, "cmd": cmd}
	var res := {}
	var hit := {}
	var io := {
		"c110": func() -> int:
			var r: Dictionary = combat.click_dest_point(p, cmd)
			res["r"] = r
			return int(r["ret"]),
		"route": func() -> void:
			# +0x5f as the route request leaves it, before any roll below;
			# the walk itself is sent after the arm (see under sub0_arm).
			if int(res["r"]["ret"]) != 0 and not p.has("atk_spd"):
				p["atk_spd"] = maxi(int(p.get("speed", 0)), 1)
			res["route"] = true,
		"gate": func() -> bool: return combat.command_gate(p, cmd),
		"roll": func() -> void: _roll(p),
		"chase": func() -> int: return 0,
		"dist": func() -> void: pass,
		"pick": func(c: Dictionary) -> int:
			# The retry over his own square when it IS the command's square
			# would find the same nothing (no draw is skipped by not asking).
			if not is_same(c, cmd) and int(c["rx"]) != 0 \
					and int(c["hx"]) == (int(cmd["hx"]) & 0xfe) \
					and int(c["hy"]) == (int(cmd["hy"]) & 0xfe) \
					and (int(c["rx"]) >> 1) == (int(cmd["rx"]) >> 1):
				return 0
			# The own-cell re-pick (rx 0, every fourth turn of every machine):
			# nothing on his cell the pick could take, nothing to build a
			# scene for.
			if not is_same(c, cmd) and int(c["rx"]) == 0 and not combat.own_cell_any(p):
				return 0
			var pk: Dictionary = combat._pick_square(p, c)
			var k := int(pk["kind"])
			if k == 0:
				return 0
			combat.store_claim(pk["view"])
			hit["pick"] = pk
			hit["cmd"] = c
			return k,
		"radius": func() -> int: return combat.scan_radius(p, 1),
		"off": func() -> void: combat.pick_disembark(p, hit.get("cmd", cmd)),
		"halt": func() -> void: _halt(p),
		"rand": func() -> int: return _rand(),
		"unroute": func() -> void: pass}
	var o := sub0_arm(v, io)
	# The first-turn walk (FUN_004e9d80) goes out only if this call does not
	# also END the command: when the pick finds nothing, the executor's
	# no-command tail enters state 17 in the same call and its walk replaces
	# +0x4f (the whole-fight oracle's survivor is in 17 the turn his attack
	# ends). The route request draws nothing, so sending it after the gate's
	# roll changes no draw; it still goes before the pick's hand-offs below.
	if bool(res.get("route", false)) and not bool(o["finished"]):
		_first_walk(p, s, res["r"])
	s["t70"] = int(o["t70"])
	s["a8"] = int(o["a8"])
	if (int(o["f0c"]) & 0x1080) != 0:
		p["facing"] = int(o["f57"]) & 0x7ff      # FUN_004391a0: he turns on the spot
	var kind := int(o["picked"])
	if kind != 0:
		var got: Dictionary = hit["pick"]
		var to := sub_of_kind(kind, int(p["subtype"]))
		if (to == 10 or to == 11) and combat.firewarriors != null:
			# SUB[2] = 10, SUB[3] = 11 for a firewarrior (0x51a62d..0x51a64d):
			# the volley, his own think's (FireWarriors), never a close-in, a
			# door walk or a duel (combat.md 32).
			s["handed"] = true                       # the 0x15 runs on: not its end
			end(p)
			combat.firewarriors.take_machine_pick(p, got["view"]["ref"], kind == 3)
			return true
		if kind == 3:
			s["handed"] = true
			# A building is sub-state 3, which lives in BuildingAttack: the
			# machine hands him over and ends.
			if combat.has_method("start_building_attack"):
				combat.start_building_attack(p, int(got["view"]["id"]))
			return true
		s["first"] = false
		_take_pick(s, got)
		return false
	if sub == 0:
		s["first"] = false
		s["fresh"] = false
	elif sub == 7:
		s["fresh"] = false
		if int(o["sub"]) == 0:
			s["melee"] = null
			_go(s, 0)
			s["first"] = true                    # sub-state 0 fresh: the first-turn walk
	if bool(o["finished"]):
		s["idle_end"] = true
	return bool(o["finished"])


# --- sub-state 1: join a melee — FUN_0051a2a0 0x51a921..0x51ad5a (combat.md §21.3, §27.3)
#
# `melee_arm` on the live person and melee.
func _join(p: Dictionary, s: Dictionary) -> bool:
	var f = s["melee"]
	if f == null or not combat.melees.has(f):
		_drop(p, s)                              # 0x51a903: +0x89 no longer a live thing
		return false
	var mpos := Vector2i(int(f["x"]) & 0xffff, int(f["y"]) & 0xffff)
	var u: Vector2i = combat.close_pos(p)
	var g: Vector2i = s.get("goal", Vector2i(-1, -1))
	if g.x < 0:
		g = u
	var a8 := int(s["a8"])
	var entry := bool(s["close_fresh"]) if a8 == A_APPROACH else bool(s.get("a8_entry", false))
	var v := {"fresh": bool(s["fresh"]), "a8": a8, "f76": CLOSE_ENTRY if entry else 0,
		"turn": int(p.get("phase", 0)), "t70": int(s["t70"]), "heads": int(s["heads"]),
		"mheads": int(f["count"]), "x": u.x, "y": u.y, "gx": g.x, "gy": g.y,
		"f5d": int(p.get("facing", 0)), "air": _airborne(p)}
	var io := {
		"close": func(r: int, oo: Dictionary) -> int:
			if (int(oo["f76"]) & CLOSE_ENTRY) != 0:
				s["close_fresh"] = true
			s["t70"] = int(oo["t70"])
			var ret := _close(p, s, f, r)
			oo["t70"] = int(s["t70"])
			oo["f76"] = int(oo["f76"]) & ~CLOSE_ENTRY
			var g2: Vector2i = s["goal"]
			oo["gx"] = g2.x
			oo["gy"] = g2.y
			return ret,
		"slot": func() -> bool: return combat.melee_slot(f, p) >= 0,
		"spot": func() -> Vector2i:
			var sp := _spot(p, f, mpos)
			s["spot"] = sp
			# OURS: a walker the point walker does not carry (the headless
			# tests' cell steps) stops at a cell centre, so for him the
			# spot's cell stands in for the 0x70 box.
			if not bool(p.get("ew", false)) and (u.x >> 9) == (sp.x >> 9) \
					and (u.y >> 9) == (sp.y >> 9):
				return u
			return sp,
		"steer": func(_pt: Vector2i) -> void: _go_point(p, s, s["spot"], true, SPOT_NEAR),
		"place": func(_pt: Vector2i) -> void:
			# FUN_0044e940 / FUN_004ee580: onto the spot at ground height.
			var sp: Vector2i = s["spot"]
			combat._ensure_pos(p)
			combat._set_pos(p, sp.x, sp.y),
		"halt": func() -> void: _halt(p),
		"face": func(away: bool) -> void:
			var a := Phys.atan_engine(Phys.s16(mpos.x - u.x), -Phys.s16(mpos.y - u.y)) & 0x7ff
			p["facing"] = (a + 0x400) & 0x7ff if away else a,
		"rand": func() -> int: return _rand(),
		"turn_to": func(a: int) -> void: p["facing"] = a & 0x7ff,
		"fidget": func() -> void: _fidget(p, 0x20)}
	var o := melee_arm(v, io)
	s["fresh"] = bool(o["fresh"])
	s["t70"] = int(o["t70"])
	s["heads"] = int(o["heads"])
	var na8 := int(o["a8"])
	s["a8"] = na8
	var pending := (int(o["f76"]) & CLOSE_ENTRY) != 0
	s["close_fresh"] = pending and na8 == A_APPROACH
	s["a8_entry"] = pending and na8 != A_APPROACH
	if bool(o["drop"]):
		_drop(p, s)                              # releases the claim (0x51ad43)
		return false
	if bool(o["join"]):
		return _do_join(p, s, f)                 # the tail's join
	return false


# +0x11 & 4 (= +0x10 & 0x400): airborne — thrown, in a whirlwind, in a boarding hop.
func _airborne(p: Dictionary) -> bool:
	return bool(p.get("thrown", false)) or int(p.get("state", 0)) == 0x18 \
		or int(p.get("hop", 0)) > 0


func _do_join(p: Dictionary, s: Dictionary, f: Dictionary) -> bool:
	if combat.join_melee(f, p):
		_release_claim(s)
		s["melee"] = null
		s["after_fight"] = true
		p["cmd_fight"] = int(p.get("fight", 0))  # he joined as the aggressor (Person.command_type)
		return false
	# FUN_0051ddc0 refused: sub-state 7, fresh (0x51bcc5).
	_go(s, 7)
	return false


func _spot(p: Dictionary, f: Dictionary, mpos: Vector2i) -> Vector2i:
	var ppl = combat.people
	return AttackCommand.wait_spot(mpos, _upos(p),
		func(q: Vector2i) -> bool: return combat.point_block(q.x, q.y) != 0,
		func(q: Vector2i) -> bool:
			var occ = ppl.cell_people((q.x >> 9) & 127, (q.y >> 9) & 127)
			if occ != null:
				for o in occ:
					if not is_same(o, p) and combat.unit_pos(o) == q:
						return true
			return false,
		ppl.rand)


# --- sub-state 12: the wait under an airborne target (combat.md 16.2) ----------
#
# FUN_0051a2a0 block 0x51bd28..0x51be34, oracle c1_attack_sub12 (2000 runs).
# Entered where the chase returns 2 (his target was thrown / is airborne). On
# entry (`f0c & 0x40000000`): t70 = 8, f76 |= 0x10, a8 = 4, the bit cleared,
# then FUN_00439240. FUN_00439240(p): if f76 & 0x10 { clear it; halt }; return
# --(short)t70 == 0. EVERY turn including the entry one the target (id set,
# not dead, type != 0) must have hp > 0 and be AIRBORNE (+0x11 & 4), else
# sub-state 0 with the enter bit; one turn in four (`turn & 3 == 0`) he faces
# the target; then FUN_00439240 again - true -> sub-state 0 + enter bit. So the
# entry turn counts the timer twice (8 -> 6) and the wait is at most 7 turns.
#
# `st` is the person's view: sub, f0c, turn, t70, f76, a8, f57, f5d, f26, f35,
# x, y, halts (a counter; `halt` Callable, if valid, is also called). `target`
# is null (no such thing) or {dead, type, hp, air, x, y}. Mutates `st`.
const ENTER_BIT := 0x40000000


static func sub12_wait(st: Dictionary, target: Variant, halt: Callable = Callable()) -> void:
	if (int(st["f0c"]) & ENTER_BIT) != 0:
		var keep35 := int(st["f35"]) & 0x10
		st["t70"] = 8
		st["f76"] = int(st["f76"]) | 0x10
		st["a8"] = 4
		st["f0c"] = int(st["f0c"]) & ~ENTER_BIT
		_sub12_tick(st, halt)
		st["f35"] = int(st["f35"]) | keep35
	var ok := false
	if target != null:
		var t: Dictionary = target
		ok = not bool(t.get("dead", false)) and int(t.get("type", 1)) != 0 \
			and int(t["hp"]) > 0 and bool(t["air"])
	if not ok:
		st["sub"] = 0
		st["f0c"] = int(st["f0c"]) | ENTER_BIT
		return
	if (int(st["turn"]) & 3) == 0:
		var t2: Dictionary = target
		var dx := Phys.s16(int(t2["x"]) - int(st["x"]))
		var dy := Phys.s16(int(t2["y"]) - int(st["y"]))
		var a := Phys.atan_engine(dx, -dy) & 0x7ff
		if (int(st["f0c"]) & 0x80) != 0:
			st["f57"] = a
		st["f5d"] = a
		st["f26"] = (a + (0x400 if (int(st["f0c"]) & 0x8000) != 0 else 0)) & 0x7ff
	if _sub12_tick(st, halt):
		st["sub"] = 0
		st["f0c"] = int(st["f0c"]) | ENTER_BIT


# FUN_00439240: the first call after entry halts him; true when the timer hits 0.
static func _sub12_tick(st: Dictionary, halt: Callable) -> bool:
	if (int(st["f76"]) & 0x10) != 0:
		st["f76"] = int(st["f76"]) & ~0x10
		st["halts"] = int(st.get("halts", 0)) + 1
		if halt.is_valid():
			halt.call()
	st["t70"] = Phys.s16(int(st["t70"]) - 1)
	return int(st["t70"]) == 0


# --- sub-states 2, 6, 8: a person — FUN_0051a2a0 0x51ad5f..0x51b0e2 ----------------
#
# DECODED, oracle `c1_attack_person` (3000 runs of the block with the close-in,
# the door walk, the fidget and FUN_004391a0 stubbed; combat.md §27.4). The arm
# as a pure function over a view `v` of the person and his target; the four
# routines it calls are Callables, each handed the out dict `o` so the live
# ones can move the timers and the walk goal (the fixture's change nothing):
#   close.call(o) -> int     FUN_00439850(p, 0xe0): 0 walking, 1 arrived, 2/3 give up
#   door.call(o) -> bool     FUN_00438f20(p, 0x38): arrived at the building's door
#   fidget.call(o)           FUN_004d4da0(p, 8)
#   tick.call(o) -> bool     FUN_004391a0(p): --+0x70 == 0
# `v`: sub fresh phase t70 f76 a8 owner t_owner t_hp t_fight (0, 9 duel, 8 melee)
#   f72 x y gx gy t_fp (target cell & 0x200) my_bid t_bid (cell+8 & 0x3ff).
# Out: sub fresh t70 f72 f76 a8 f5f (0 = stopped) and the tail's flags drop,
#   duel, mode2, repick, plus `calls` (the routines called, in order).
const D_NONE := 0
const D_MELEE := 8
const D_DUEL := 9
const APPROACH_NEAR := 0x118           # 0x51ae6c: the goal inside 0x118


static func person_arm(v: Dictionary, close: Callable, door: Callable, fidget: Callable,
		tick: Callable) -> Dictionary:
	var o := {"sub": int(v["sub"]), "fresh": bool(v["fresh"]), "t70": Phys.s16(int(v["t70"])),
		"f72": int(v["f72"]), "f76": int(v["f76"]), "a8": int(v["a8"]), "f5f": -1,
		"gx": int(v["gx"]), "gy": int(v["gy"]),
		"drop": false, "duel": false, "mode2": false, "repick": false, "calls": []}
	if int(v["t_owner"]) == int(v["owner"]):
		o["drop"] = true                         # 0x51ad65: his own tribe
		return o
	var fight := int(v["t_fight"])
	match int(v["sub"]):
		2:
			if int(v["t_hp"]) < 1:
				o["drop"] = true
				return o
			var check := false
			if bool(o["fresh"]):
				o["fresh"] = false
				o["f72"] = -1                    # +0x72 = the target (the caller's)
				o["t70"] = T_CLOSE
				check = true
			if (int(v["phase"]) & 3) == 0:
				check = true
			if check and bool(v["t_fp"]):
				o["sub"] = 6                     # 0x51aead: the person on a footprint
				o["fresh"] = true
				o["f72"] = int(v["t_bid"])
				return o
			(o["calls"] as Array).append("close")
			var r := int(close.call(o))
			var to8 := false
			if r == 0:
				if absi(Phys.fx(int(o["gx"])) - Phys.fx(int(v["x"]))) < APPROACH_NEAR \
						and absi(Phys.fy(int(o["gy"])) - Phys.fy(int(v["y"]))) < APPROACH_NEAR \
						and fight != D_NONE:
					to8 = true
			elif r == 1:
				if fight == D_NONE:
					o["duel"] = true             # mode 0
				elif fight == D_DUEL:
					to8 = true
				else:
					o["drop"] = true             # in a melee: the re-pick finds it
			else:
				o["drop"] = true
			if to8:
				o["sub"] = 8
				o["fresh"] = true
		6:
			if int(v["t_hp"]) < 1 or fight != D_NONE:
				o["drop"] = true
				return o
			# +0x72 is a WORD in the engine (`movsx`), compared with the cells'
			# building index; ours carries the building's own id, which is far
			# wider than 16 bits. Truncating it never matched my_bid / t_bid, so
			# a man on the target's footprint re-entered 2 -> 6 every turn,
			# routing to the door for ever (battle soak 2026-11-16, level 14
			# (0,91): 27,733 orders). Only a word-sized value is sign-extended.
			var b := int(o["f72"])
			if b >= 0 and b <= 0xffff:
				b = Phys.s16(b)
			var both := false
			if bool(o["fresh"]):
				o["fresh"] = false
				if int(v["my_bid"]) == b and int(v["t_bid"]) == b:
					both = true
				else:
					o["f76"] = int(o["f76"]) | CLOSE_ENTRY
					o["t70"] = T_CLOSE
					o["a8"] = A_DOOR
			if not both:
				o["t70"] = Phys.s16(int(o["t70"]) - 1)
				if int(o["t70"]) < 0:
					o["drop"] = true
				else:
					(o["calls"] as Array).append("door")
					if bool(door.call(o)):
						if int(v["t_bid"]) == b:
							both = true
						else:
							o["sub"] = 2
							o["fresh"] = true
			if both:
				o["duel"] = true
				o["mode2"] = true
		8:
			if int(v["t_hp"]) < 1:
				o["drop"] = true
				return o
			if bool(o["fresh"]):
				o["fresh"] = false
				o["t70"] = DUEL_WAIT
				o["f76"] = int(o["f76"]) & ~CLOSE_ENTRY
				o["f5f"] = 0
			(o["calls"] as Array).append("fidget")
			fidget.call(o)
			if fight != D_DUEL:
				o["repick"] = true
			(o["calls"] as Array).append("tick")
			if bool(tick.call(o)):
				o["repick"] = true
	return o


# --- sub-states 4, 5: an enemy plan — FUN_0051a2a0 0x51b6ac..0x51b834 ---------------
#
# DECODED, oracle `c1_attack_plan` (2500 runs, FUN_00438db0, FUN_004d4040 and
# FUN_004b9190 stubbed; combat.md §27.5). `v`: sub fresh t70 f76 a8 owner
# p_owner p_type (9) p92 (+0x92, the building it became) subtype f78 ghost x y
# my_bid plan_id. `walk.call(o) -> bool` is FUN_00438db0. `anim` tables: the
# fixture's / Person's (`dce`, `d98`). Out: sub fresh t70 f76 a8 f5f drop
# walked anim (-1 none) delete (-1, else the packed half-cell point).
static func plan_arm(v: Dictionary, walk: Callable, tables: Dictionary = {}) -> Dictionary:
	var o := {"sub": int(v["sub"]), "fresh": bool(v["fresh"]), "t70": Phys.s16(int(v["t70"])),
		"f76": int(v["f76"]), "a8": int(v["a8"]), "f5f": -1, "drop": false, "walked": false,
		"anim": -1, "delete": -1}
	if int(v["p_type"]) != 9 or int(v["p92"]) != 0 or int(v["p_owner"]) == int(v["owner"]):
		o["drop"] = true
		return o
	if int(v["sub"]) == 4:
		if bool(o["fresh"]):
			o["fresh"] = false
			o["f76"] = int(o["f76"]) | CLOSE_ENTRY
			o["t70"] = T_CLOSE
			o["a8"] = 3
		o["t70"] = Phys.s16(int(o["t70"]) - 1)
		if int(o["t70"]) < 0:
			o["drop"] = true
			return o
		o["walked"] = true
		if bool(walk.call(o)):
			o["sub"] = 5
			o["fresh"] = true
		return o
	if bool(o["fresh"]):
		o["fresh"] = false
		o["f5f"] = 0
		var tab: Array = tables.get("d98" if int(v["f78"]) != 0 else "dce", [])
		var st := int(v["subtype"])
		o["anim"] = int(tab[st]) if st >= 0 and st < tab.size() else 0
		o["f76"] = int(o["f76"]) | 0x80
		o["t70"] = PLAN_TURNS
	if int(v["my_bid"]) != int(v["plan_id"]):
		o["drop"] = true                         # 0x51b7e0: his cell is not the plan
		return o
	o["t70"] = Phys.s16(int(o["t70"]) - 1)
	if int(o["t70"]) > 0:
		return o
	o["drop"] = true
	if int(v["ghost"]) == 0:
		o["delete"] = ((int(v["x"]) >> 8) & 0xfe) | (((int(v["y"]) >> 8) & 0xfe) << 8)
	return o


# --- the live arms ------------------------------------------------------------------

# The target of sub-states 2/6/8 as the person view the arm reads.
func _person_view(p: Dictionary, s: Dictionary, t: Dictionary) -> Dictionary:
	var tf = combat.fight_of(t)
	var kind := D_NONE
	if tf != null:
		kind = D_DUEL if String(tf["kind"]) == "duel" else D_MELEE
	var u: Vector2i = combat.close_pos(p)
	var g: Vector2i = s.get("goal", Vector2i(-1, -1))
	if g.x < 0:
		g = u
	var tb: int = combat._bld_at(int(t["gx"]), int(t["gy"]))
	return {"sub": int(s["sub"]), "fresh": bool(s["fresh"]), "phase": int(p.get("phase", 0)),
		"t70": int(s["t70"]), "f76": CLOSE_ENTRY if bool(s.get("door_entry", false)) else 0,
		"a8": int(s["a8"]), "owner": int(p["owner"]), "t_owner": int(t["owner"]),
		"t_hp": int(t["health"]) if not bool(t.get("dead", false)) else 0, "t_fight": kind,
		"f72": int(s["bldg"]), "x": u.x, "y": u.y, "gx": g.x, "gy": g.y,
		"t_fp": tb >= 0, "my_bid": combat._bld_at(int(p["gx"]), int(p["gy"])), "t_bid": tb}


# FUN_00438f20(p, 0x38) live (`point_walk`): on entry route to the building's
# DOOR (FUN_004044b0), face it and roll a speed; arrived on an even turn with
# the walk goal inside 0x70 on both axes.
func door_walk(p: Dictionary, s: Dictionary, o: Dictionary, bid: int) -> bool:
	return _point_walk(p, s, o, false, func() -> Vector2i: return combat._door(bid),
		Callable())


# `point_walk` on the live person; `o` carries the entry bit (f76).
func _point_walk(p: Dictionary, s: Dictionary, o: Dictionary, plan: bool, point: Callable,
		pdoor: Callable) -> bool:
	var u: Vector2i = combat.close_pos(p)
	var g: Vector2i = s.get("goal", Vector2i(-1, -1))
	var v := {"plan": plan, "f76": int(o["f76"]), "f10": 0, "turn": int(p.get("phase", 0)),
		"x": u.x, "y": u.y, "gx": g.x if g.x >= 0 else (u.x + 0x4000) & 0xffff,
		"gy": g.y if g.x >= 0 else u.y}
	var io := {"point": point, "pdoor": pdoor,
		"route": func(pt: Vector2i) -> void: _go_point(p, s, pt, false, SPOT_NEAR),
		"steer": func(pt: Vector2i) -> void: _go_point(p, s, pt, true, SPOT_NEAR),
		"face": func(pt: Vector2i) -> void: _face(p, pt),
		"roll": func() -> void: _roll(p)}
	var ret := point_walk(v, io)
	o["f76"] = int(v["f76"])
	# OURS: a walker the point walker does not carry stops at a cell centre, so
	# for him the goal's cell stands in for the box (`_at_goal`).
	if not ret and (int(p.get("phase", 0)) & 1) == 0:
		ret = _at_goal(p, s, SPOT_NEAR)
	return ret


# Walk to an engine POINT for the arms whose arrival is a box round it (the
# door, the plan, a waiting spot): FUN_004e9d80 (route) or, `straight`,
# FUN_004e9dd0, ending within `r` — Combat.route_point with its radius. With no
# point walker (a cell glide), the cell walk.
func _go_point(p: Dictionary, s: Dictionary, pt: Vector2i, straight: bool, r: int) -> void:
	s["goal"] = Vector2i(pt.x & 0xffff, pt.y & 0xffff)
	if combat != null and combat.walk_pt.is_valid():
		combat.route_point(p, s["goal"], straight, r)
		s["walk_cell"] = Vector2i((pt.x >> 9) & 127, (pt.y >> 9) & 127)
		return
	_walk(p, s, pt)


# `|movsx +0x4f - movsx x| < r` on both axes. A walker the point walker does not
# carry (OURS: boats, riders, the headless tests' cell steps) stops at a cell's
# centre, so for him the goal's cell stands in for the box.
func _at_goal(p: Dictionary, s: Dictionary, r: int) -> bool:
	var g: Vector2i = s.get("goal", Vector2i(-1, -1))
	if g.x < 0:
		return false
	var u: Vector2i = combat.close_pos(p)
	if absi(Phys.fx(g.x) - Phys.fx(u.x)) < r and absi(Phys.fy(g.y) - Phys.fy(u.y)) < r:
		return true
	if not bool(p.get("ew", false)):
		return (u.x >> 9) == (g.x >> 9) and (u.y >> 9) == (g.y >> 9)
	return false


func _face(p: Dictionary, pt: Vector2i) -> void:
	var u: Vector2i = combat.close_pos(p)
	p["facing"] = Phys.atan_engine(Phys.s16(pt.x - u.x), -Phys.s16(pt.y - u.y)) & 0x7ff


# FUN_004391a0 live (`wait_tick`): on entry halt; every 32 turns a random
# heading (one draw of the game RNG, he turns on the spot); --+0x70 == 0.
func _tick_391a0(p: Dictionary, o: Dictionary) -> bool:
	var st := {"f76": int(o["f76"]), "turn": int(p.get("phase", 0)), "t70": int(o["t70"]),
		"f0c": 0, "f57": 0}
	var done := wait_tick(st, {"halt": func() -> void: _halt(p),
		"rand": func() -> int: return _rand(), "unroute": func() -> void: pass})
	o["f76"] = int(st["f76"])
	o["t70"] = int(st["t70"])
	if (int(st["f0c"]) & 0x1080) != 0:
		p["facing"] = int(st["f57"]) & 0x7ff
	return done


func _person(p: Dictionary, s: Dictionary) -> bool:
	return _person_like(p, s)


func _footprint(p: Dictionary, s: Dictionary) -> bool:
	return _person_like(p, s)


func _duel_wait(p: Dictionary, s: Dictionary) -> bool:
	return _person_like(p, s)


# Sub-states 2, 6 and 8 through `person_arm`, then the tail's flags.
func _person_like(p: Dictionary, s: Dictionary) -> bool:
	var t = s["target"]
	if t == null or bool(t.get("dead", false)):
		_drop(p, s)                              # 0x51a903: +0x89 no longer a live thing
		return false
	if int(s["sub"]) == 2 and bool(s["fresh"]):
		s["close_fresh"] = true                  # the close-in's entry on the fresh turn
	var v := _person_view(p, s, t)
	var bid := int(s["bldg"])
	var o := person_arm(v,
		func(oo: Dictionary) -> int:
			s["t70"] = int(oo["t70"])
			var r := _close(p, s, t, CLOSE_R)
			oo["t70"] = int(s["t70"])
			var g: Vector2i = s["goal"]
			oo["gx"] = g.x
			oo["gy"] = g.y
			return r,
		func(oo: Dictionary) -> bool: return door_walk(p, s, oo, bid),
		func(_oo: Dictionary) -> void: _fidget(p, DUEL_WAIT),
		func(oo: Dictionary) -> bool: return _tick_391a0(p, oo))
	s["sub"] = int(o["sub"])
	s["fresh"] = bool(o["fresh"])
	s["t70"] = int(o["t70"])
	s["a8"] = int(o["a8"])
	s["door_entry"] = (int(o["f76"]) & CLOSE_ENTRY) != 0
	if int(o["sub"]) == 6:
		s["bldg"] = int(o["f72"])
	if int(o["f5f"]) == 0:
		events.append({"kind": "halt", "person": p})
	if int(o["sub"]) == 2 and int(v["sub"]) != 2:
		s["close_fresh"] = true                  # back to 2 fresh: the close-in's entry
	if bool(o["repick"]):
		# 0x51bba6: {0x15, own half-cell, rx = ry = FUN_0051ff60 & ~1}, p4 0.
		var r: int = combat.scan_radius(p, 1) & ~1
		var cmd := {"type": 0x15, "flags": 0, "hx": (int(p["gx"]) * 2) & 0xfe,
			"hy": (int(p["gy"]) * 2) & 0xfe, "rx": r, "ry": r}
		var pick: Dictionary = combat._pick_square(p, cmd)
		var kind := int(pick["kind"])
		if kind == 1 or kind == 2 or kind == 4:
			combat.store_claim(pick["view"])
			_picked(p, cmd)                      # FUN_00520300 (0x51bc70): the roll
			_take_pick(s, pick)
			return false
		o["drop"] = true                         # 0x51bc8e: none -> drop
	if bool(o["drop"]):
		_drop(p, s)
		return false
	if bool(o["duel"]):
		# FUN_0051e150(p, t, mode); the answer is not read (0x51bcfb..0x51bd03):
		# refused, he stays in this sub-state and tries again next turn.
		var d = combat.start_duel(p, t, 2 if bool(o["mode2"]) else 0,
			bid if bool(o["mode2"]) else -1)
		if d != null:
			_release_claim(s)
			s["after_fight"] = true
	return false


# A pick's answer as the new sub-state (SUB[kind], +0x89, fresh).
func _take_pick(s: Dictionary, pick: Dictionary) -> void:
	_release_claim(s)
	s["target"] = null
	s["melee"] = null
	s["plan"] = null
	s["close_fresh"] = true
	s["door_entry"] = false
	match int(pick["kind"]):
		1:
			var f: Dictionary = pick["view"]["ref"]
			s["melee"] = f
			s["heads"] = int(f["count"])
			s["a8"] = A_APPROACH
			_go(s, 1)
		2:
			s["target"] = pick["view"]["ref"]
			_go(s, 2)
		4:
			s["plan"] = pick["view"]["ref"]
			_go(s, 4)


# --- sub-states 4 / 5: an enemy plan --------------------------------------------------

# FUN_00438db0(p) live (`point_walk`): on entry the plan's FRONT point
# (FUN_004ba130) and DOOR (FUN_004b9fc0) — Construction.plan_points — a
# straight steer at the front point within 0x138 of the door, else a route;
# face it; roll a speed. Arrived on an even turn with the walk goal inside 0x70.
func plan_walk(p: Dictionary, s: Dictionary, o: Dictionary, pl: Dictionary) -> bool:
	var pts: Array = construction.plan_points(pl) if construction != null \
		and construction.has_method("plan_points") else []
	var front := Vector2i(int(pl["gx"]) * 512 + 256, int(pl["gy"]) * 512 + 256)
	var door := front
	if pts.size() == 2:
		door = pts[0]
		front = pts[1]
	return _point_walk(p, s, o, true, func() -> Vector2i: return front,
		func() -> Vector2i: return door)


func _plan(p: Dictionary, s: Dictionary) -> bool:
	var pl = s["plan"]
	var live: bool = pl != null and construction != null \
		and construction.plans.get(int(pl["id"])) != null
	if not live:
		_drop(p, s)                              # 0x51a903: no longer a live thing
		return false
	var plan_here = combat._plan_map().get((int(p["gy"]) << 7) | int(p["gx"])) \
		if combat._plans_exist() else null
	var v := {"sub": int(s["sub"]), "fresh": bool(s["fresh"]), "t70": int(s["t70"]),
		"f76": CLOSE_ENTRY if bool(s.get("door_entry", false)) else 0, "a8": int(s["a8"]),
		"owner": int(p["owner"]), "p_owner": int(pl.get("owner", -1)), "p_type": 9,
		"p92": 1 if int(pl.get("building", -1)) >= 0 else 0,
		"subtype": int(p["subtype"]), "f78": 0,
		"ghost": int(p.get("flags2", 0)) & Person.FLAG2_GHOST,
		"x": combat.close_pos(p).x, "y": combat.close_pos(p).y,
		"my_bid": int(plan_here["id"]) if plan_here != null else -1, "plan_id": int(pl["id"])}
	var o := plan_arm(v, func(oo: Dictionary) -> bool: return plan_walk(p, s, oo, pl),
		_wave_tables())
	s["sub"] = int(o["sub"])
	s["fresh"] = bool(o["fresh"])
	s["t70"] = int(o["t70"])
	s["a8"] = int(o["a8"])
	s["door_entry"] = (int(o["f76"]) & CLOSE_ENTRY) != 0
	if int(o["f5f"]) == 0:
		events.append({"kind": "halt", "person": p})   # sub-state 5: speed 0, he stops
		p["waving"] = true
		p["atk_anim"] = int(o["anim"])           # the wave (action row 7; not yet drawn)
	if int(o["delete"]) >= 0:
		construction.cancel(int(pl["id"]))
		combat.plans_deleted += 1
		events.append({"kind": "plan_deleted", "person": p, "plan": int(pl["id"])})
	if bool(o["drop"]):
		p.erase("waving")
		_drop(p, s)
	return false


# --- a firewarrior's guard order -----------------------------------------------------

func _firewarrior(p: Dictionary, s: Dictionary) -> bool:
	# Sub-state 0 as for anyone (the first-turn walk into the square, the gate
	# with his own reach, the pick on the first turn / after a drop / every 4th
	# turn), but the picker is FUN_0051d0b0 over the ORDER's square
	# (FireWarriors.guard_pick); then the shooting arm — his own think — and the
	# order's attack ENDS once that target's volley is over (§21.2 "lost
	# target"), so he goes back to his slot.
	if bool(s.get("fw_picked", false)):
		var busy: bool = p.get("fw_target") != null or int(p.get("fw_act", 0)) != 0 \
			or p.get("attack") != null or p.has("fw_cmd")
		if busy:
			return false
		if int(s["cmd"]["type"]) == 0x13:
			# An AREA attack keeps its command (`[esp+0x1d]` is set at 0x51a327
			# for a firewarrior on anything BUT 0x13): the finish at 0x51bd08
			# puts him back in sub-state 0 with the fresh bit, so the next turn
			# is a first turn again and re-picks over the square
			# (firewarrior.md 6.2).
			s["fw_picked"] = false
			s["first"] = true
			s["fresh"] = true
			return false
		return true
	var cmd: Dictionary = s["cmd"]
	if bool(s["first"]):
		s["first"] = false
		var res: Dictionary = combat.click_dest_point(p, cmd)
		if int(res["ret"]) != 0:
			_first_point(p, s, Vector2i(int(res["x"]), int(res["y"])))
	elif not bool(s["fresh"]) and (int(p.get("phase", 0)) & 3) != 0:
		return false
	s["fresh"] = false
	if not combat.command_gate(p, cmd):
		return false
	var fw = combat.firewarriors
	if fw == null or not fw.guard_pick(p, cmd):
		return true                              # no hit: the attack is done
	s["fw_picked"] = true
	return false


# =============================================================================
# THE ROUTINE'S RANDOM DRAWS — combat.md §27.7. Pure functions, each held to an
# oracle that logs every draw of the game RNG in order with the calls round it.
# =============================================================================

# FUN_004391a0(p) — the standing wait's turn (sub-states 7 and 8). DECODED,
# oracle `c1_wait_tick`. `st`: f76 turn t70 f0c f57. `io`: halt(), rand() -> int,
# unroute(). True when the count-down reaches 0.
static func wait_tick(st: Dictionary, io: Dictionary) -> bool:
	if (int(st["f76"]) & CLOSE_ENTRY) != 0:
		st["f76"] = int(st["f76"]) & ~CLOSE_ENTRY
		(io["halt"] as Callable).call()
	if (int(st["turn"]) & 0x1f) == 0:
		var r := int((io["rand"] as Callable).call())
		(io["unroute"] as Callable).call()
		st["f0c"] = int(st.get("f0c", 0)) | 0x1080
		st["f57"] = r & 0x7ff
	st["t70"] = Phys.s16(int(st["t70"]) - 1)
	return int(st["t70"]) == 0


# FUN_004d4da0(p, n) — the fidget of the waits (the CHEER animations, action
# rows 21..23). DECODED, oracle `c1_fidget`. `st`: bank (+0x33, the VSTART
# record) sel (+0x3a) sub f78 f0c f11, and f7e / anim written. `t`: stand
# {"0","2","4","12": [id per subtype]}, fid [[id per subtype] x 3], anim
# {id: [bank, selector]}, sel3 [byte +3 per selector], frames (Callable
# (bank) -> int, optional). Returns the draws taken (0, 1 or 2).
const STAND_BANKS := [0x30, 0x50, 0xd0]


static func fidget(st: Dictionary, n: int, rand: Callable, t: Dictionary) -> int:
	var sub := int(st["sub"])
	if int(st["bank"]) in STAND_BANKS:
		var r := int(rand.call())
		if r % n != 0:
			return 1
		var r2 := int(rand.call())
		var aid := int(t["fid"][r2 % 3][sub])
		var a: Array = t["anim"][str(aid)]
		st["bank"] = int(a[0])
		st["sel"] = int(a[1])
		st["anim"] = aid
		var fr: Variant = t.get("frames")
		if fr is Callable:
			var fv := int((fr as Callable).call(int(a[0]))) & 0xff
			var sv := (int(t["sel3"][int(a[1])]) + 1) & 0xff
			if fv >= 0x80:
				fv -= 0x100
			if sv >= 0x80:
				sv -= 0x100
			st["f7e"] = (fv * sv) & 0xff
		return 2
	var row := 4 if int(st.get("f78", 0)) != 0 else 0
	if (int(st.get("f0c", 0)) & 0x80000) != 0:
		if (int(st.get("f11", 0)) & 4) != 0:
			row = 12
		else:
			row = 2
			st["f0c"] = int(st["f0c"]) & ~0x8000
	var sid := int(t["stand"][str(row)][sub])
	var sa: Array = t["anim"][str(sid)]
	st["bank"] = int(sa[0])
	st["sel"] = int(sa[1])
	st["anim"] = sid
	return 0


# FUN_00438f20(p, 0x38) (`door`) and FUN_00438db0(p) (the plan walk) as one
# pure function. DECODED, oracle `c1_point_walks`. `v`: plan (bool) f76 f10
# turn x y gx gy. `io`: point() -> Vector2i (the door, or the plan's front
# point), pdoor() -> Vector2i (the plan's door), route(pt), steer(pt), face(pt),
# roll(). Writes f76 f10 gx gy; true = arrived.
const PLAN_STRAIGHT := 0x138


static func point_walk(v: Dictionary, io: Dictionary) -> bool:
	if (int(v["f76"]) & CLOSE_ENTRY) != 0:
		v["f76"] = int(v["f76"]) & ~CLOSE_ENTRY
		var pt: Vector2i
		if bool(v.get("plan", false)):
			v["f10"] = (int(v.get("f10", 0)) & ~0x10007) | 1
			pt = (io["point"] as Callable).call()
			var d: Vector2i = (io["pdoor"] as Callable).call()
			if absi(Phys.fx(d.x) - Phys.fx(int(v["x"]))) < PLAN_STRAIGHT \
					and absi(Phys.fy(d.y) - Phys.fy(int(v["y"]))) < PLAN_STRAIGHT:
				(io["steer"] as Callable).call(pt)
			else:
				(io["route"] as Callable).call(pt)
		else:
			pt = (io["point"] as Callable).call()
			(io["route"] as Callable).call(pt)
		v["gx"] = pt.x & 0xffff
		v["gy"] = pt.y & 0xffff
		(io["face"] as Callable).call(pt)
		(io["roll"] as Callable).call()
	if (int(v["turn"]) & 1) != 0:
		return false
	return absi(Phys.fx(int(v["gx"])) - Phys.fx(int(v["x"]))) < SPOT_NEAR \
		and absi(Phys.fy(int(v["gy"])) - Phys.fy(int(v["y"]))) < SPOT_NEAR


# FUN_0051a2a0 FROM ITS ENTRY TO THE DISPATCH (0x51a2a0..0x51a8db) for anyone
# but a firewarrior: the head, sub-state 0 (the first turn's walk, the pick,
# the 0x15 retry), sub-state 7, and the own-cell re-pick that runs in every
# other sub-state. DECODED, oracle `c1_attack_sub0` (combat.md §15, §27.7).
#
# `v`: sub fresh ctype (0x13 / 0x15 / 0x1c / 0xb) turn f76 f10 f35 t70 a8,
#   cmd {type, hx, hy, rx, ry} and the person's own half-cell hx / hy (& 0xfe).
# `io` (each called in the engine's order):
#   c110() -> int            FUN_0051c110 (2 = heading for a door)
#   route()                  FUN_004e9d80 at its point
#   gate() -> bool           FUN_00438af0
#   roll()                   FUN_004d4f40 (one draw)
#   chase() -> int           FUN_0051bf10 (a 0x1c only)
#   dist()                   the charge cry's distance
#   pick(cmd) -> int         FUN_0051c3c0: the kind (0 none, 1..4)
#   radius() -> int          FUN_0051ff60
#   off()                    FUN_00520300's disembark, after its roll
#   halt() rand() unroute()  FUN_004391a0's (sub-state 7)
# Out: sub fresh f76 f10 f35 t70 a8, finished, picked (the kind of the last
#   hit, 0 none), end (0 the dispatch runs, 1 return, 2 sub-state 12).
const SUB_OF_KIND := {1: 1, 2: 2, 3: 3, 4: 4}


# 0x51a611..0x51a654: kind 2 -> 10 and kind 3 -> 11 for a firewarrior
# (`sub al, 6 ; cmp al, 1 ; sbb ; and 8 ; add 2/3`), 1 and 4 for everyone
# (oracle `fw_machine_pick`). 10/11 are FireWarriors' volley, not this machine.
static func sub_of_kind(kind: int, subtype: int) -> int:
	if subtype == Person.M_PERSON_SUPER_WARRIOR and (kind == 2 or kind == 3):
		return kind + 8
	return int(SUB_OF_KIND.get(kind, 0))


static func sub0_arm(v: Dictionary, io: Dictionary) -> Dictionary:
	var o := {"sub": int(v["sub"]), "fresh": bool(v["fresh"]), "f76": int(v["f76"]),
		"f10": int(v["f10"]), "f35": int(v.get("f35", 0)), "t70": Phys.s16(int(v["t70"])),
		"a8": int(v.get("a8", 0)), "finished": false, "picked": 0, "end": 0,
		"turn": int(v["turn"]), "f0c": 0, "f57": 0}
	var ctype := int(v["ctype"])
	var clicked := ctype == AttackCommand.CMD_ATTACK_THING
	var auto := ctype == AttackCommand.CMD_ATTACK_AUTO
	var turn := int(v["turn"])
	var own_hx := int(v["hx"]) & 0xfe
	var own_hy := int(v["hy"]) & 0xfe
	if bool(o["fresh"]):
		o["f10"] = int(o["f10"]) & ~0x10007
		o["f76"] = int(o["f76"]) & ~0x200
	if int(o["sub"]) == 0:
		var now := false
		if bool(o["fresh"]):
			o["fresh"] = false
			now = true
			var r110 := int((io["c110"] as Callable).call())
			o["f10"] = (int(o["f10"]) | 0x80000) if r110 == 2 else (int(o["f10"]) & ~0x80000)
			(io["route"] as Callable).call()
			if not bool((io["gate"] as Callable).call()):
				(io["roll"] as Callable).call()
		o["f76"] = int(o["f76"]) | 8
		if (turn & 3) == 0:
			now = true
		if now:
			var may := true
			if clicked:
				var ch := int((io["chase"] as Callable).call())
				if ch == 1:
					may = false
					o["finished"] = true
				elif ch == 2:
					may = false
					o["sub"] = 12
					o["fresh"] = true
			(io["dist"] as Callable).call()
			if may and bool((io["gate"] as Callable).call()):
				var k := int((io["pick"] as Callable).call(v["cmd"]))
				if k != 0:
					_sub0_hit(o, k, io)
				elif not auto:
					o["finished"] = true
				else:
					var r := int((io["radius"] as Callable).call()) & ~1
					k = int((io["pick"] as Callable).call({"type": 0x15, "flags": 0,
						"hx": own_hx, "hy": own_hy, "rx": r, "ry": r}))
					if k != 0:
						_sub0_hit(o, k, io)
					else:
						o["finished"] = true
	elif int(o["sub"]) == 7:
		if bool(o["fresh"]):
			o["fresh"] = false
			o["t70"] = WAIT_TURNS
			o["f76"] = int(o["f76"]) | CLOSE_ENTRY
			o["a8"] = 4
			var keep := int(o["f35"]) & 0x10
			wait_tick(o, io)
			o["f35"] = int(o["f35"]) | keep
		if wait_tick(o, io):
			o["sub"] = 0
			o["fresh"] = true
	var sub := int(o["sub"])
	if sub == 0 or sub == 7:
		o["end"] = 1
	elif sub == 12:
		o["end"] = 2
	elif auto and (turn & 3) == 0:
		# 0x51a801: his own cell only; ANY hit takes over (no "same target" test).
		var k2 := int((io["pick"] as Callable).call({"type": 0x15, "flags": 0,
			"hx": own_hx, "hy": own_hy, "rx": 0, "ry": 0}))
		if k2 != 0:
			_sub0_hit(o, k2, io)
	return o


static func _sub0_hit(o: Dictionary, kind: int, io: Dictionary) -> void:
	o["sub"] = int(SUB_OF_KIND.get(kind, 0))
	o["fresh"] = true
	o["picked"] = kind
	o["f76"] = int(o["f76"]) & ~8                # FUN_00520300
	(io["roll"] as Callable).call()
	(io["off"] as Callable).call()


# FUN_0051a2a0 SUB-STATE 1 (0x51a921..0x51ad5a) — approach a melee, find a
# waiting spot, shuffle there. DECODED, oracle `c1_attack_melee` (combat.md
# §21.3, §27.3, §27.7).
#
# `v`: fresh a8 f76 turn t70 heads (+0xaa) mheads (melee +0x68) x y gx gy f5d
#   air (+0x11 & 4).
# `io`: close(r) -> int      FUN_00439850(p, r)
#   slot() -> bool           FUN_0051dcc0: the melee has a slot for him
#   spot() -> Vector2i       FUN_0051f750
#   steer(pt)                FUN_004e9dd0
#   place(pt)                onto the spot at ground height (FUN_0044e940, FUN_004ee580)
#   halt()                   FUN_004d4ee0
#   face(away: bool)         face the melee (0x27: away)
#   rand() -> int, turn_to(a: int) (+0x57 = a; the route dropped, +0x0c |= 0x1080)
#   fidget()                 FUN_004d4da0(p, 0x20)
# Out: a8 f76 t70 heads fresh gx gy, drop, join.
static func melee_arm(v: Dictionary, io: Dictionary) -> Dictionary:
	var o := {"a8": int(v["a8"]), "f76": int(v["f76"]), "t70": Phys.s16(int(v["t70"])),
		"heads": int(v["heads"]), "fresh": bool(v["fresh"]), "gx": int(v["gx"]),
		"gy": int(v["gy"]), "drop": false, "join": false}
	var mheads := int(v["mheads"])
	var px := Phys.fx(int(v["x"]))
	var py := Phys.fy(int(v["y"]))
	var turn := int(v["turn"])
	if bool(o["fresh"]):
		o["fresh"] = false
		o["a8"] = A_APPROACH
		o["f76"] = int(o["f76"]) | CLOSE_ENTRY
		o["heads"] = mheads
	var rejoin := true
	match int(o["a8"]):
		A_APPROACH:
			if (int(o["f76"]) & CLOSE_ENTRY) != 0:
				o["t70"] = T_CLOSE
				o["heads"] = mheads
			rejoin = false
			var r := int((io["close"] as Callable).call(CLOSE_R, o))
			if r == 1:
				if bool((io["slot"] as Callable).call()):
					o["join"] = true
				else:
					o["a8"] = A_SPOT
					o["f76"] = int(o["f76"]) | CLOSE_ENTRY
			elif r == 0:
				if absi(Phys.fx(int(o["gx"])) - px) < ABOUT_TURN \
						and absi(Phys.fy(int(o["gy"])) - py) < ABOUT_TURN \
						and not bool((io["slot"] as Callable).call()):
					o["a8"] = A_SPOT
					o["f76"] = int(o["f76"]) | CLOSE_ENTRY
				if mheads != int(o["heads"]) and not bool((io["slot"] as Callable).call()):
					o["drop"] = true
			else:
				o["drop"] = true
		A_SPOT:
			if (int(o["f76"]) & CLOSE_ENTRY) != 0:
				o["t70"] = SPOT_GIVE_UP
				(io["close"] as Callable).call(0, o)
			o["t70"] = Phys.s16(int(o["t70"]) - 1)
			if int(o["t70"]) == 0:
				o["drop"] = true
			else:
				var sp: Vector2i = (io["spot"] as Callable).call()
				(io["steer"] as Callable).call(sp)
				o["gx"] = sp.x & 0xffff
				o["gy"] = sp.y & 0xffff
				if absi(Phys.fx(sp.x) - px) < SPOT_NEAR and absi(Phys.fy(sp.y) - py) < SPOT_NEAR \
						and not bool(v.get("air", false)):
					(io["place"] as Callable).call(sp)
					(io["halt"] as Callable).call()
					o["a8"] = A_SHUFFLE
					o["f76"] = int(o["f76"]) | CLOSE_ENTRY
		A_SHUFFLE, A_SHUFFLE_AWAY:
			var a8 := int(o["a8"])
			if (int(o["f76"]) & CLOSE_ENTRY) != 0:
				o["f76"] = int(o["f76"]) & ~CLOSE_ENTRY
				(io["face"] as Callable).call(a8 == A_SHUFFLE_AWAY)
				o["t70"] = SHUFFLE_TURNS
				(io["halt"] as Callable).call()
			var nxt := A_SHUFFLE if a8 == A_SHUFFLE_AWAY else A_SHUFFLE_AWAY
			var f5d := Phys.s16(int(v["f5d"]))
			if a8 == A_SHUFFLE_AWAY and (turn & 3) == 0:
				(io["turn_to"] as Callable).call(
					(f5d + int((io["rand"] as Callable).call()) % 0x11c - 0x8e) & 0xffff)
			elif a8 == A_SHUFFLE and (turn & 1) == 0:
				(io["turn_to"] as Callable).call(
					(f5d + int((io["rand"] as Callable).call()) % 0x71 - 0x38) & 0xffff)
			(io["fidget"] as Callable).call()
			o["t70"] = Phys.s16(int(o["t70"]) - 1)
			if int(o["t70"]) == 0:
				o["f76"] = int(o["f76"]) | CLOSE_ENTRY
				o["a8"] = nxt
			if (turn & 7) == 0:
				var sp2: Vector2i = (io["spot"] as Callable).call()
				if not (absi(Phys.fx(sp2.x) - px) < SPOT_NEAR
						and absi(Phys.fy(sp2.y) - py) < SPOT_NEAR):
					o["a8"] = A_SPOT
					o["f76"] = int(o["f76"]) | CLOSE_ENTRY
	if rejoin and mheads != int(o["heads"]):
		o["a8"] = A_APPROACH
		o["f76"] = int(o["f76"]) | CLOSE_ENTRY
	return o
