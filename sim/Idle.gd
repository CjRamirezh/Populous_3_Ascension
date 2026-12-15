extends RefCounted
#
# IDLE FOLLOWERS — the standing slots. Decoded 2026-10-04:
# docs/engine/decodes/idle_movement.md (section numbers below are that file's).
#
# A follower with nothing to do never picks a random destination; he takes a
# STANDING SLOT. Each cell holds up to six, on a ring round its centre (radius
# 0 for one person, 80 for two ... 140 for six, FUN_0042c210). He finds the
# first free one of the nearest cell that takes slots — rings 0..16 out from
# his cell, starting from the way he faces (FUN_004d5120) — walks to it, snaps
# onto it and faces the middle; ten turns later the cell RE-FORMS
# (FUN_004d56f0): if its headcount no longer matches the layout everyone
# stands in, everyone walks to his place in the new one. Standing, every 32 of
# his turns he rolls to look away (13/32, ±135° for 4..31 turns) and to fidget
# (3/64). Leaving for anything else releases the slot and re-forms the cell.
#
# Engine units: x, y u16 at 512 a cell. People are drawn from `px`/`py` while
# they hold a slot (Main._draw_fighter).
#
# Also (2026-10-12): the shaman's WATCHERS (§5, FUN_004e0270 — standing
# followers on her 3x3 kneel and pray at her), BOREDOM (§6, FUN_004d9bd0 —
# 256 turns standing, then a brave joins a plan within 16 cells, a convert
# walks home, a computer's follower goes indoors; else retry in 128), and the
# HUT'S DOOR CALL (§15, FUN_004055f0 — a dwelling with room orders inside the
# first brave settled 16+ turns on the 3x3 by its door). Nothing makes an
# owned follower wander: states 4 and 13 are random walks nothing enters
# (§16). The engine's arithmetic for all three is held to D3DPopTB.exe case
# by case (test_engine_oracle: cell_dist2, boredom, door_call).
#
# The idle PREACHER's preach order (§1.1, preacher_stack.md §4) is modelled:
# `_preach_idle` hands him command 0x11 instead of a slot.
# The wild man's wander (§8.7) is sim/Wild.gd. The shaman's-stand drop (sub 8,
# 0x4d7b77, on the stand's first turn) and the settle's drop of carried wood
# (0x4d7869) are modelled, both through the injected `drop_wood`. (The re-check of a destination gone bad is modelled: the `+0x0c &
# 0x2004` pulses, 17.2 - sub 11 here is state 17, the standing sub-states are
# state 19.)
# The walk to a slot in ANOTHER cell goes through Main's order walker (the
# engine routes state 17's leg and steers 19's in a straight line).

const Person = preload("res://sim/Person.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const PopBuildings = preload("res://sim/Buildings.gd")
const MoverF = preload("res://sim/PersonMover.gd")

# The patched movement-class +0x04 (constant.dat *_SPEED; 17.6) - the fallback
# when Main has not filled `speed_base`. A brave rolls 70 + rng % 17.
const WALK_BASE := {2: 70, 3: 59, 4: 58, 5: 66, 6: 55, 7: 58}
const SLOTS := 6
const RING_FIND := 16                # slot search rings, 0x4d513b
const RING_STAND := 31               # state 17's standable-cell search
const NEAR_BOX := 0x238              # FUN_00432da0(pos, 0x38, +0x4f, 0x200): |d| < 0x38 + 0x200
const SIDESTEP := 0x800              # +0x0c: a blocked walker's sidestep (Wild.F_SIDESTEP)
const AT_SLOT := 0x2f                # "at the slot" box
const SETTLE_TURNS := 10
const LOOK_MIN := 4                  # 4 + rng % 28
const LOOK_RANGE := 28
const LOOK_TURN := 0x300             # ±135°
const NO_SLOT_MIN := 50              # state 1: 50 + rng % 50
const REROUTE_MASK := 0x1f           # FUN_004e9950: a blocked walk re-routes when +0x2e & 0x1f == 0
const NO_SLOT_RANGE := 50
const MAX_RELIEF := Phys.MC_STAND_RELIEF   # movclass[+0x10] = 384 (17.6)
const RADII := [0, 0, 80, 100, 120, 130, 140, 150, 160]   # index = people in the layout
# The fidget anims (S_ANIM ids into 0x5a6858): brave scratch; warrior and
# firewarrior press-ups only when standing ALONE.
const BRAVE_SCRATCH_FRAMES := 12     # `[0x5a6adc]` = VSTART record 712, hard-coded for every subtype
const FIDGET_SEL3 := {0xa1: 0, 0xa2: 0, 0xa3: 1}   # selector rows (0x5a6af8) byte +3
const FIDGET_ANIM := {Person.M_PERSON_BRAVE: 0xa1, Person.M_PERSON_WARRIOR: 0xa2,
	Person.M_PERSON_SUPER_WARRIOR: 0xa3}

var people = null
var world = null
var buildings = null
var rand: Callable = Callable()          # the shared sim LCG
var anim_len: Callable = Callable()      # (anim id) -> turns of one play
var drop_wood: Callable = Callable()     # (p) -> void: FUN_004d58c0(p, 0), PersonCommands.drop_carried_here
var speed_base := {}                     # subtype -> *_SPEED (constant.dat)
var events: Array = []
var celebration = null                   # sim/Celebration.gd — the decided game

static var _rings: Array = []
static var _layouts: Array = []


# --- the two tables (§3.4, §4) ---------------------------------------------------

# data/MWSEARCH.DAT, computed: ring r is every cell with isqrt(dx²+dy²) == r,
# ordered clockwise from (0, +r) by atan2(dx, dy).
static func rings() -> Array:
	if not _rings.is_empty():
		return _rings
	for r in range(RING_STAND + 1):
		var ring: Array = []
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if int(sqrt(float(dx * dx + dy * dy))) == r:
					ring.append(Vector2i(dx, dy))
		ring.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
			return fposmod(atan2(float(a.x), float(a.y)), TAU) \
				< fposmod(atan2(float(b.x), float(b.y)), TAU))
		_rings.append(ring)
	return _rings


# THE RING WALKER ITSELF — FUN_0049a2f0 mode 2 + FUN_0049a3f0, held to the
# exe by the `ring_walk` oracle. Rings rmin..rmax (each clamped to 31, rmax
# raised to rmin); ring r starts at element `(angle * count) >> 11` and is
# stepped once round, wrapping, then hands back its start element AGAIN as the
# ring changes (count + 1 results) — except the last ring, whose extra read is
# the one that reports "done" and is never handed out.
static func walk(rmin: int, rmax: int, angle := 0) -> Array:
	var rs := rings()
	rmin = mini(rmin, 31)
	rmax = mini(maxi(rmax, rmin), 31)
	var out: Array = []
	for r in range(rmin, rmax + 1):
		var ring: Array = rs[r]
		var n := ring.size()
		if n == 0:
			continue
		var s0 := ((angle & 0x7ff) * n) >> 11
		for k in range(n + 1 if r < rmax else n):
			out.append(ring[(s0 + k) % n])
	return out


# FUN_0042c210: layout n = n points on a circle of RADII[n], from angle 0 in
# steps of 0x800 / n, `x += sin*R >> 16, y += cos*R >> 16`. Entry 0 = (0, 0).
static func layouts() -> Array:
	if not _layouts.is_empty():
		return _layouts
	for n in range(9):
		var lay: Array = [Vector2i.ZERO]
		for k in range(n):
			var v := Phys.move(0, 0, (k * (0x800 / maxi(n, 1))) & 0x7ff, int(RADII[n]))
			lay.append(Vector2i(Phys.s16(v.x), Phys.s16(v.y)))
		_layouts.append(lay)
	return _layouts


static func slot_offset(lay: int, slot: int) -> Vector2i:
	var n := lay if lay != 0 else SLOTS          # hi nibble 0 = the 6-layout
	var l: Array = layouts()[clampi(n, 1, 8)]
	if slot <= 0 or slot >= l.size():
		return Vector2i.ZERO                     # past the end: the next layout's (0,0)
	return l[slot]


static func cell_centre(c: Vector2i) -> Vector2i:
	return Vector2i(((c.x & 127) << 9) + 256, ((c.y & 127) << 9) + 256)


func _rng() -> int:
	return int(rand.call()) if rand.is_valid() else 0


# --- who stands in slots ------------------------------------------------------------

# Owned followers in their idle state with nothing else claiming them. The
# shaman stands where she stops (type flag 4); wild men and angels have their
# own idles.
func eligible(p: Dictionary) -> bool:
	if bool(p.get("dead", false)) or int(p.get("health", 1)) <= 0:
		return false
	# Armageddon's re-created tribes wait at their site hidden and FROZEN
	# (`+0xc & 0x4000`, armageddon.md §2.4); the movement pass skips them.
	if (int(p.get("flags", 0)) & 0x4000) != 0:
		return false
	var st := int(p.get("subtype", 0))
	if st < Person.M_PERSON_BRAVE or st > Person.M_PERSON_SUPER_WARRIOR:
		return false
	return _jobless(p)


# The rest of eligible(), for any owned type: in his default state (10, the
# command executor) with nothing claiming him — i.e. the executor would reach
# its NO-COMMAND tail (0x432a58) this turn.
func _jobless(p: Dictionary) -> bool:
	var st := int(p.get("subtype", 0))
	var o := int(p.get("owner", Person.OWNER_NONE))
	if o == Person.OWNER_NONE:
		return false
	if int(p.get("state", -1)) != Person.idle_state(st):
		return false
	# Parked by a computer player's task (GameAISim.AI_PARK): the engine has
	# him in state 0xe, a wait state, until the task's dispatch un-parks him.
	if bool(p.get("ai_park", false)):
		return false
	if int(p.get("fight", 0)) != 0 or int(p.get("held", 0)) != 0:
		return false
	# ...nor in the attack command's sub-state machine (AttackStates `atk`:
	# the melee join, the footprint and plan arms), which is state 10 with a
	# command in the engine, not 17/19 (fight_whole `warrior_2braves` t15).
	if p.get("attack") != null or p.has("worship") or p.has("library") \
			or p.has("batk") or p.has("atk"):
		return false
	if int(p.get("plan", -1)) >= 0 or int(p.get("to_hut", 0)) != 0:
		return false
	# A firewarrior running his command (FireWarriors: the pick, the volley,
	# the shot's wait, the reload wait) is in state 10 with it, not 17/19.
	if st == Person.M_PERSON_SUPER_WARRIOR and (p.get("fw_target") != null \
			or int(p.get("fw_bldg", -1)) >= 0 or int(p.get("fw_act", 0)) != 0):
		return false
	# Waiting in a trainer's DOOR QUEUE is command 8 at sub 3 (0x434ab6), not
	# idle: the executor holds him every turn and FUN_00409580 keeps him linked
	# only while he stays in it. Ours dropped `ordered` at the join, so the
	# queued man read as jobless here and Idle walked him off to a standing
	# slot ("queued outside and ran off", 2026-10-23).
	if p.has("queued_at"):
		return false
	if p.has("yard"):
		return false             # working in a boat house / balloon hut
	# Running a person command (7 gather, 9 drop, 0xf sabotage...): he is in the
	# command-executor state, not 17/19. Without this a spy that has reached
	# a building's door but not yet begun (or any sub-state that stands still
	# while `ordered` is false) is picked up by the idle wander, whose walk
	# order REPLACES his queue - the AI's saboteurs never struck.
	if p.has("cmds") and not (p["cmds"] as Array).is_empty():
		return false
	if bool(p.get("thrown", false)) or bool(p.get("praying", false)):
		return false
	# Mid-air off a vehicle (Vehicles.unload's leap): the mover's airborne
	# branch owns his position until he lands (vehicles.md 12.9).
	if p.has("leap"):
		return false
	if p.get("node") == null:
		return false
	return true


func _holders(c: Vector2i, me = null, any_slot := false) -> Array:
	var out: Array = []
	if people == null:
		return out
	for q in people.at_cell(c.x, c.y):
		if me != null and is_same(q, me):
			continue
		var s = q.get("stand", null)
		if s != null and bool(s.get("has", false)) and s["cell"] == c \
				and (any_slot or int(s["slot"]) > 0):
			out.append(q)
	return out


# FUN_004d55a0: the refusal is `flags & 0x4206` - no building (0x200), no
# fence (0x4), no keep-off mark (0x4000), no obstacle scenery (0x2, a tree or
# head on the cell: World.obstacle_flag, sim/CellObstacle.gd) - and
# `standable` (FUN_00518200) reads 0x200 and 0x4 but NOT 0x4000.
# The loop over the cell's things also refuses a cell holding a person executing
# command 0x18: DEAD in retail, nothing mints that command (17.1), so it is a
# documented no-op here - do not build it.
func takes_slots(c: Vector2i) -> bool:
	if not _base_ok(c):
		return false
	if world != null and (world.no_entry_at(c.x, c.y) or world.keep_off_at(c.x, c.y)
			or world.obstacle_flag(c.x, c.y)):
		return false
	return true


func _base_ok(c: Vector2i) -> bool:
	if world != null and not world.is_walkable(c.x, c.y):
		return false
	if buildings != null and buildings.blocks_cell(c.x, c.y):
		return false
	return true


# Construction's plan events -> cell flag 0x4000 (17.3). `placed` marks the
# plan's DOOR cell (FUN_004b8070's shape create); `repair` marks it too: that
# plan is made by FUN_00498140 through the thing creator FUN_004ed8a0, whose
# per-type init (0x4edaa5 -> FUN_004ed580 -> FUN_004b8070) is the same create.
# Only the shape's DELETE clears it (FUN_004ba410, 0x4ba459): `abandoned` (the
# cancel) and `deleted` (a finished plan going once its crew stand clear, or a
# plan whose building is gone). `complete` (the wood filled the building) does
# NOT: the plan lives on through the stand-clear (job 9), and its doorway stays
# off limits to idlers until then. `shoo` marks the cell the crew member has
# just cleared of idlers (job 4, FUN_00496220) and is never undone.
# `construction` supplies the plan record; the door comes from the building
# tables (`buildings.door_cell`, a plan carries model / angle / gx / gy).
# FUN_004b9fc0 takes the plan's own SHAPES record for every type but 10, the
# WALL PIECE (no panel slot places one: level-hdr-masks.md), whose door is the
# first of four rotations with a free, standable door cell
# (idle_movement.md 17.3). The boat and balloon huts use their own facing, as
# here.
var _plan_door := {}                   # plan id -> the cell we marked


func plan_event(e: Dictionary, construction) -> void:
	if world == null:
		return
	var id := int(e.get("plan", -1))
	match String(e.get("kind", "")):
		"placed", "repair":
			if buildings == null or construction == null:
				return
			var pl = construction.get_plan(id)
			if pl == null:
				return
			var dc: Vector2i = buildings.door_cell(pl)
			if dc.x < 0:
				return
			_plan_door[id] = dc
			world.set_keep_off(dc.x, dc.y, true)
			if PopBuildings.hut_log:
				print("KEEP_OFF plan=%d %s at (%d,%d) tick=%d" % [id, String(e.get("kind", "")),
					dc.x, dc.y, PopBuildings.hut_log_tick])
		"abandoned", "deleted":
			if _plan_door.has(id):
				var dc2: Vector2i = _plan_door[id]
				_plan_door.erase(id)
				world.set_keep_off(dc2.x, dc2.y, false)
		"shoo":
			world.set_keep_off(int(e.get("gx", 0)), int(e.get("gy", 0)), true)


# FUN_00518200(pos, 0) at cell resolution — no building on the cell, terrain a
# person can walk (§1.3; the half-cell passability bitmap is the planner's and
# is not consulted here).
func standable(c: Vector2i) -> bool:
	# FUN_00518200 answers 2 for cell flag 0x4 (the level's NO_ENTRY fence).
	if world != null and world.no_entry_at(c.x, c.y):
		return false
	return _base_ok(c)


# State 17's search (FUN_004d6f90, 0x4d705d): rings 0..31 out from `c`, from
# angle 0, for the first cell a person can stand on. Where a newborn goes: he
# is made inside the hut, IDLE sends him to its DOOR (0x432c92), and this
# finds the first standable cell from there. (-1,-1) if there is none.
func stand_cell_near(c: Vector2i) -> Vector2i:
	var rs := rings()
	for r in range(RING_STAND + 1):
		for d in rs[r]:
			var q := Vector2i(PopWorld.wrapc(c.x + d.x), PopWorld.wrapc(c.y + d.y))
			if standable(q):
				return q
	return Vector2i(-1, -1)


func _relief(c: Vector2i) -> int:                          # FUN_0044f600
	if world == null:
		return 0
	var a0: int = world.get_alt(c.x, c.y)
	var lo := a0
	var hi := a0
	for d in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
		var a: int = world.get_alt(c.x + d.x, c.y + d.y)
		lo = mini(lo, a)
		hi = maxi(hi, a)
	return hi - lo


# FUN_004d5120: [cell, slot, layout] or [] when there is none within 16 rings.
func find_slot(p: Dictionary) -> Array:
	var me := Vector2i(int(p["gx"]), int(p["gy"]))
	var face := int(p.get("facing", 0)) & 0x7ff
	var rs := rings()
	for r in range(RING_FIND + 1):
		var ring: Array = rs[r]
		var start := (ring.size() * face) / 2048
		for i in range(ring.size()):
			var d: Vector2i = ring[(start + i) % ring.size()]
			var c := Vector2i(PopWorld.wrapc(me.x + d.x), PopWorld.wrapc(me.y + d.y))
			if not takes_slots(c) or _relief(c) > MAX_RELIEF:
				continue
			# Every OTHER holder of this cell counts toward "alone" (+0x76 & 1
			# and +0x80 == the cell, whatever his slot nibble), and the one
			# whose nibble is k takes slot k (0x4d5260..0x4d52ae).
			var others := _holders(c, p, true)
			for k in range(1, SLOTS + 1):
				var taken := false
				for q in others:
					if int(q["stand"]["slot"]) == k:
						taken = true
						break
				if not taken:
					return [c, k, 1 if others.is_empty() else 0]
	return []


func slot_point(s: Dictionary) -> Vector2i:
	var c := cell_centre(s["cell"])
	var o := slot_offset(int(s["lay"]), int(s["slot"]))
	return Vector2i((c.x + o.x) & 0xffff, (c.y + o.y) & 0xffff)


func _slot_still_ok(p: Dictionary) -> bool:                   # FUN_004d5420
	var s: Dictionary = p["stand"]
	if not takes_slots(s["cell"]):
		return false
	for q in _holders(s["cell"], p):
		if int(q["stand"]["slot"]) == int(s["slot"]):
			return false
	return true


# FUN_004d56f0: re-form a cell whose headcount no longer matches its layout.
func renumber(c: Vector2i) -> void:
	var hs := _holders(c)
	var n := hs.size()
	if n == 0:
		return
	var changed := false
	for q in hs:
		if int(q["stand"]["lay"]) != n:
			changed = true
	n = mini(n, SLOTS)
	if not changed:
		return
	_count("reform")
	var used := [0, 0, 0, 0, 0, 0, 0]
	for q in hs:
		var k := int(q["stand"]["slot"])
		if k >= 1 and k <= SLOTS:
			used[k] = k
	for i in range(1, SLOTS + 1):
		if int(used[i]) == 0:
			for j in range(i + 1, SLOTS + 1):
				used[j] = (int(used[j]) - 1) & 0xff     # bytes, in place
	var k2 := 0
	for q in hs:
		var s: Dictionary = q["stand"]
		s["reslot"] = true
		if k2 < n:
			var old := int(s["slot"])
			s["slot"] = int(used[old]) if old >= 1 and old <= SLOTS else 0
			s["lay"] = n
		else:
			s["slot"] = 0
		k2 += 1


func release(p: Dictionary, renumber_cell := true) -> void:   # FUN_004d47d0
	var s = p.get("stand", null)
	if s == null:
		return
	p.erase("stand")
	if PopBuildings.hut_log and int(p.get("owner", -1)) == 0 and int(s.get("bored", 0)) > 0x10:
		var ch: Array = []
		for fr in get_stack().slice(1, 4):
			ch.append(String(fr["function"]))
		print("STAND_RELEASE at (%d,%d) sub=%d bored=%d via=%s tick=%d" % [int(p["gx"]),
			int(p["gy"]), int(s.get("sub", 0)), int(s.get("bored", 0)), "<".join(ch),
			PopBuildings.hut_log_tick])
	# Only a pose state 19 drew is ours to clear. A person already on a free
	# walker (`wc_free`: an engine-walker order, a build crew's walk) wears the
	# pose THAT mover set - EngineWalk.start / Construction._fw's "run" - and
	# leaving the slot does not stop his stride: the engine's slot release
	# (FUN_004d47d0) writes no animation at all. Clearing it here drew a crew
	# brave walking to his site on his STAND bank until his next walk began.
	if String(p.get("fanim", "")) in ["stand", "run", "fidget", "pray"] \
			and not bool(p.get("wc_free", false)):
		p["fanim"] = ""
	if int(s.get("sub", 0)) == 9:
		p["anim_hold"] = false                    # a watcher's frozen pose
	if renumber_cell and bool(s.get("has", false)):
		renumber(s["cell"])


func roll_speed(p: Dictionary) -> int:                        # FUN_004d6660
	var base := int(speed_base.get(int(p["subtype"]), int(WALK_BASE.get(int(p["subtype"]), 64))))
	var v := base + (_rng() % maxi(1, base >> 2))
	if (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		v *= 2
	return v


# --- the turn ------------------------------------------------------------------------

func turn() -> Array:
	if people == null:
		return []
	# In the walk (Main._person_think, rng_parity.md §5) every person's part
	# below already ran inside his own think in People.turn; only the turn's
	# events are left to hand back.
	if not in_walk:
		for p in ThingOrder.newest_first(people.list):      # the live list's order
			think(p)
	people.trace_who = null
	if track:
		_track_motion()
	var out := events
	events = []
	return out


# True while Main runs think() from People.turn's per-person hook (the one
# think per thing, newest first) instead of from turn()'s own pass.
var in_walk := false
# Main: does a live rite (order 18) hold this shaman? Then the executor is
# running her command and she is not idle.
var rite_holds: Callable = Callable()


# One person's part of the turn: the watcher recruiter (the think prologue),
# states 17 / 19 (the state switch) and boredom (the epilogue).
func think(p: Dictionary) -> void:
	people.trace_who = p                            # --rng-trace's drawer
	# Out of a fight this turn: the fight state's own think (FUN_00518560 via
	# 0x4d3822 / 0x4d38d4) found his fight gone and entered the default state
	# at its END, so his first idle think is the next turn's (combat.md §29).
	if p.has("fight_left"):
		p.erase("fight_left")
		return
	# Boredom's queued command 6 starts on his next think (FUN_00495520
	# sub 0): the join, against typerec[+0x14]. A later minter (a door
	# call, any order) replaced the queue, so it is dropped then. A
	# refused join leaves +0x89 at 0 and the command ends; he chooses
	# again from IDLE (a fresh 17 -> 19, the counter zeroed).
	if p.has("cmd6_plan"):
		var cp := int(p["cmd6_plan"])
		p.erase("cmd6_plan")
		if not bool(p.get("dead", false)) and not bool(p.get("ordered", false)) \
				and int(p.get("to_hut", 0)) == 0 and int(p.get("plan", -1)) < 0 \
				and construction != null:
			release(p)
			if construction.join(cp, p):
				return
	# The executor's no-command tail asks FUN_004e32a0 for the next state
	# (Person.default_state_for): 0x29 rather than 17 for anyone the
	# celebration claims (0x432cdc). A jobless person reaches that tail
	# here, where our idle machinery takes him, so the answer is acted on
	# here: 0x29 hands him to the celebration instead of a slot or a walk.
	if celebration != null and _celebrates(p) and Person.default_state_for(
			int(p.get("subtype", 0)), celebration.claims(p)) == Person.STATE_CELEBRATE:
		release(p)
		celebration.enter(p)
		return
	# The think PROLOGUE (0x4d333e) calls the watcher recruiter for every
	# person, in any state; it acts only for a shaman.
	if int(p.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN:
		_watchers(p, 1)
		_shaman_idle(p)
	# THE PREACHER never stands in a slot: state 17's entry hands him
	# command 0x11 and sends him back to IDLE (0x4d7116 -> 0x4d71b9,
	# preacher_stack.md §4), so an idle preacher preaches where he stops.
	if int(p.get("subtype", 0)) == Person.M_PERSON_RELIGIOUS:
		if p.has("stand"):
			release(p)
		if int(p.get("preach", 0)) == 0 and eligible(p) and not p.has("atk") \
				and not bool(p.get("ordered", false)) \
				and not bool(p.get("route_pending", false)) \
				and int(p.get("tower", 0)) == 0 \
				and (int(p.get("flags", 0)) & 0x800000) == 0:
			_preach_idle(p)
		return
	if p.has("stand"):
		if not eligible(p) or bool(p.get("ordered", false)) and int(p["stand"]["sub"]) != 11:
			release(p)
			return
		_stand_turn(p)
		# The think epilogue runs whatever the state handler did
		# (0x4d3b48), so boredom is checked on every return path.
		if p.has("stand"):
			_bored_turn(p)
	elif eligible(p) and not bool(p.get("ordered", false)) \
			and not bool(p.get("route_pending", false)):
		var door_to := idle_dest_cell(p)
		if door_to.x < 0 and not p.has("idle_dest"):
			door_to = idle_door_cell(p)
		var here_c := Vector2i(int(p["gx"]), int(p["gy"]))
		# A walk to the door that did not get him off the footprint: the
		# engine's state 17 is still walking there (FUN_004d6f90 has no
		# give-up), and a blocked walker asks for a re-route one turn in
		# 32 (FUN_004e9950, `+0x2e & 0x1f == 0`). So the walk is asked
		# for again on that clock, and he waits for it in between.
		if door_to.x >= 0 and p.get("idle_door_from") == here_c \
				and (int(p.get("phase", 0)) & REROUTE_MASK) != 0:
			return
		if door_to.x >= 0:
			p["idle_door_from"] = here_c
			_count("idle_door")
			events.append({"kind": "walk", "person": p, "gx": door_to.x, "gy": door_to.y})
			return
		p.erase("idle_door_from")
		p.erase("idle_dest")
		_begin(p)
	elif p.has("idle_dest") and (int(p.get("plan", -1)) >= 0 or int(p.get("to_hut", 0)) != 0
			or (p.has("cmds") and not (p["cmds"] as Array).is_empty())):
		p.erase("idle_dest")                  # a newer command has replaced it


# A FINISHED COMMAND 6'S DESTINATION (DECODED, level1_hut_race.md §6). Command
# 6's job-1 entry left `+0x68` at the plan's crew point (FUN_00432520 of
# FUN_00409dd0: the door point one cell along +x, or a building's door;
# Construction.crew_dest), and the command ends with flag 0x100
# (0x5a7dca + 6*0x16 = 0x480184), so the executor's end (0x432a65..0x432b4f)
# leaves it there. State 17's entry then takes the first standable cell in rings
# 0..31 round it (FUN_004d6f90, 0x4d705d) and walks him there; state 19's slot
# search starts from that cell. `idle_dest` is that `+0x68` (engine units),
# set by Construction._release. Returns the cell to walk to, or (-1,-1) once he
# is on it (and then forgets it: the next pass through IDLE with no command
# resets +0x68 to where he stands).
func idle_dest_cell(p: Dictionary) -> Vector2i:
	var d = p.get("idle_dest", null)
	if not (d is Vector2i):
		p.erase("idle_dest")
		return Vector2i(-1, -1)
	var dc := Vector2i((d.x >> 9) & 127, (d.y >> 9) & 127)
	var to := stand_cell_near(dc)
	var here := Vector2i(int(p["gx"]), int(p["gy"]))
	if to.x < 0 or to == here:
		return Vector2i(-1, -1)
	return to


# THE NO-COMMAND TAIL'S DESTINATION — FUN_00432590 0x432c5e..0x432ca0
# (DECODED, docs/engine/decodes/ai_huts_refill.md §2): the destination is his
# own position, unless his cell carries the building bit (`cell[+1] & 2`, the
# 0x200 MARKER stamp) — then it is the DOOR of the building named by the cell's
# `+8` (FUN_004044b0). State 17's enter (FUN_004d6f90, 0x4d705d) then takes the
# first standable cell in rings 0..31 round that destination and walks him
# there. For a person on ordinary ground that first cell is his own (ring 0),
# so only the building case moves anyone: a crew member left standing inside
# the footprint when his building completes, or an ex-lodger put back where he
# went in, walks out to the door — onto the 3x3 the hut's door call reads.
# Returns the cell to walk to, or (-1,-1) when he should stand where he is.
func idle_door_cell(p: Dictionary) -> Vector2i:
	if buildings == null:
		return Vector2i(-1, -1)
	var here := Vector2i(int(p["gx"]), int(p["gy"]))
	var bid: int = buildings.marker_building_on_cell(here.x, here.y)
	if bid < 0:
		return Vector2i(-1, -1)
	var b = buildings.get_building(bid)
	if b == null:
		return Vector2i(-1, -1)
	var dc: Vector2i = buildings.door_cell(b)
	if dc.x < 0:
		return Vector2i(-1, -1)
	var to := stand_cell_near(dc)
	if to.x < 0 or to == here:
		return Vector2i(-1, -1)
	return to


# The idle PREACHER — state 17's entry FUN_004d6f90 for subtype 4 (DECODED,
# preacher_stack.md §4). The no-command tail set the destination `+0x68` to his
# own cell centre, or the DOOR of a building on his cell (0x432c92); the entry's
# stand branch replaces it with the first standable cell of rings 0..31 round
# it (0x4d705d) and walks him there; then, not indoors, the preacher arm
# (0x4d71b9) allocates command 0x11 at exactly `+0x68` (FUN_00438730 stores the
# point raw), queues it and sends him to his default state, 10. The command's
# own sub-state 1 walks him to the point and finds his place (one sermon per
# cell, Preaching.find_spot); the sermon (0x11) has no lonely end, so he preaches
# until something replaces the command. One event: {"kind": "preach_idle",
# "person", "x", "y"} with the point in engine units; Main queues the 0x11.
# (The tower arm, type 0x1f at the tower's door, is DEAD here: it sits behind
# `+0x0c & 0x800000 == 0` and tests the same bit.)
func _preach_idle(p: Dictionary) -> void:
	var base := Vector2i(int(p["gx"]), int(p["gy"]))
	if buildings != null:
		var bid: int = buildings.marker_building_on_cell(base.x, base.y)
		var b = buildings.get_building(bid) if bid >= 0 else null
		if b != null:
			var dc: Vector2i = buildings.door_cell(b)
			if dc.x >= 0:
				base = dc
	var c := stand_cell_near(base)
	if c.x < 0:
		c = base                                  # nothing standable: +0x68 stays
	var pt := cell_centre(c)
	_count("preach_idle")
	events.append({"kind": "preach_idle", "person": p, "x": pt.x, "y": pt.y})


# Who the no-command tail reaches: a jobless follower (eligible) or the
# shaman, not walking an order of his own. The tail is the state-10 think's,
# so a person in any other state (fighting, stunned, sinking, in a vehicle)
# is untouched until his own state hands him back to 10.
func _celebrates(p: Dictionary) -> bool:
	var st := int(p.get("subtype", 0))
	if st < Person.M_PERSON_BRAVE or st > Person.M_PERSON_MEDICINE_MAN:
		return false
	if not _jobless(p):
		return false
	if p.has("stand"):
		# Holding a slot is the engine's jobless state 17, which the tail has
		# already left behind: he goes on standing until something hands him
		# back to 10. (On a win nobody is left standing — the stamp took
		# them all; on a defeat the survivors' standing men stay put.)
		return false
	return not bool(p.get("ordered", false)) and not bool(p.get("route_pending", false))


# THE SHAMAN'S PASS THROUGH IDLE — state 17's enter FUN_004d6f90 for the one
# type with `type[+0x2d] & 4` (DECODED, idle_movement.md §1.1). Every pass
# through IDLE with no command sets the destination to her own cell centre
# (the door of a building on that cell, 0x432c92) and enters 17; for her the
# enter keeps her where she stands ONLY when she is within 0x238 of that
# destination on both axes and FUN_00518200 passes where she stands
# (0x4d6fd0..0x4d6ff0). Otherwise she does what everyone else does: rings
# 0..31 out from the destination for the first standable cell, and walks there
# (0x4d705d, FUN_004e9d80).
#
# Ours let her stand wherever she stopped. A shaman Blasted onto a shore cell
# slides to rest on its land part (the class coverage bitmap) — no drowning —
# in a cell no walker may stand on, and stayed there for good: the computer
# player's searches for a tower or a spot round her (AINav, land cells) found
# nothing from her cell and its spell-defence machine went round 2 -> 4 -> 5 ->
# 0 for the rest of the level (level 2002, `--shaman-watch 3`). Getting up from
# a throw is such a pass (FUN_004e9160 re-enters her default state, IDLE, with
# her queue empty; knockback_recovery.md §1).
#
# `sh_idle` marks a pass already taken; anything that takes her out of the
# jobless idle (an order, a throw, a fight, a building) clears it, so the next
# pass checks again. The check is at CELL resolution (`standable`, as for
# everyone's slots here), not FUN_00518200's half-cell point.
func _shaman_idle(p: Dictionary) -> void:
	var idle := _jobless(p) and not bool(p.get("ordered", false)) \
		and not bool(p.get("route_pending", false)) and int(p.get("tower", 0)) == 0 \
		and (int(p.get("flags", 0)) & 0x800000) == 0 and not p.has("walk_cast") \
		and not bool(p.get("wc_free", false))
	if idle and rite_holds.is_valid() and bool(rite_holds.call(p)):
		idle = false                             # order 18 is her command
	if not idle:
		p.erase("sh_idle")
		p.erase("sh_stand_entry")
		return
	if bool(p.get("sh_idle", false)):
		# THE STAND'S FIRST TURN (state 19 sub 8, 0x4d7b01..0x4d7ba1): the entry
		# flag `+0x0c & 0x40000000` (set by 19's entry, 0x4d73ca) is spent, the
		# stand pose taken, and a carried load put down where she stands — one
		# Wood Pile (scenery 5/0xb) per started 100, sound 0xb each (0x4d7b77),
		# the same loop as the settle's (FUN_004d58c0 inlined).
		if bool(p.get("sh_stand_entry", false)):
			p.erase("sh_stand_entry")
			if int(p.get("carrying", 0)) > 0 and drop_wood.is_valid():
				drop_wood.call(p)
		return
	p["sh_idle"] = true
	var here := Vector2i(int(p["gx"]), int(p["gy"]))
	var dest := here
	if buildings != null and buildings.blocks_cell(here.x, here.y):
		var bid: int = buildings.building_on_cell(here.x, here.y)
		var b = buildings.get_building(bid) if bid >= 0 else null
		if b != null:
			var dc: Vector2i = buildings.door_cell(b)
			if dc.x >= 0:
				dest = dc
	if dest == here and standable(here):
		# She stands where she is — but through the same two state changes
		# as anyone: the executor's no-command tail enters 17 (FUN_004d2740's
		# speed roll), 17's entry finds her own spot fine (type flag 4,
		# FUN_004d6f90 0x4d6fd0..) and enters 19 at once (0x4d71af, the second
		# roll); 19's entry zeroes +0x5f (sub 8, 0x4d7330). Measured in the
		# whole game run in Unicorn (rng_parity.md §3.2: level 1's red shaman,
		# turn 1). A restand walk drew its 17 roll where the walk started
		# (Main._ew_begin -> EngineWalk.start); its arrival is 17 -> 19 on the
		# spot, so only the 19 entry's roll is left (`s17_arrived`, as _begin).
		var n_rolls := 1 if bool(p.get("s17_arrived", false)) else 2
		p.erase("s17_arrived")
		for _r in range(n_rolls):
			roll_speed(p)
		p["speed"] = 0
		# 19's entry (0x4d7353..0x4d73c7) picks sub 8 for a type whose record
		# byte +1 has bit 4 (0x5a7091 + 50*subtype) — the shaman alone among
		# the people types — and raises the entry flag its first turn spends.
		p["sh_stand_entry"] = true
		return                                   # she stands where she is
	var c := stand_cell_near(dest)
	if c.x < 0 or c == here:
		return
	_count("shaman_restand")
	events.append({"kind": "walk", "person": p, "gx": c.x, "gy": c.y})


func _begin(p: Dictionary) -> void:
	# THE STATE-ENTER SPEED DRAWS (FUN_004d2740, 0x4d286b..0x4d28e2): every
	# state change into a state whose stflags dword lacks 0x200 rolls
	# `+0x5f = base + rng % max(1, base >> 2)` — states 1, 17 and 19 among
	# them (stflags 0x5a6f79 + 5*s: byte 1 = 0x10, 0x18, 0x18; IDLE's 0x1b
	# has the bit). Reaching a slot from IDLE is 10 -> 17 -> 19 on the spot,
	# two draws; at the end of state 17's walk only the 19 entry is left, the
	# 17 one was drawn when the walk began (Main._ew_begin). The values are
	# overwritten before anything reads them (sub 1 rolls its own, sub 3
	# zeroes it); the draws are what keep the stream in step.
	var s17_end := bool(p.get("s17_arrived", false))
	var _n_draws := 1 if s17_end else 2
	p.erase("s17_arrived")
	# THIS think's mover ran first (FUN_004e6d00 at 0x4d32d6, before the state
	# switch), with +0x5f still 0 on a fresh entry: no step, but the STEER. A
	# person still in the create's angle mode (`+0x0c & 0x80 | 0x1000`, set by
	# FUN_004d5920) turns +0x5d toward his random +0x57 heading by at most the
	# clamp (level 3's braves: 0 -> 0x100 / 0x700 / 0x7ac). That facing is the
	# one tomorrow's entry step (_entry_step) walks along, and it decides who is
	# still inside sub 0's 0x2f box (no roll) and who is sent through sub 1
	# (rng_parity.md §3.3; level 3 turn 2, brave #1798). Ours never ran the
	# mover for an idle person, so every one of them kept facing 0.
	if _n_draws == 2:
		_create_steer(p)
		# ...then the 17 enter's point steer at his cell's centre, FUN_004e9dd0
		# (0x4d70f7): `+0x0c |= 0x1000`, `&= ~0x80` - out of the create's angle
		# mode, with the steer bit that turns him on the next mover pass
		# whatever his turn's beat (+0x0c = 0x40021000 after the entry on
		# levels 1 and 3).
		p["flags"] = (int(p.get("flags", 0)) | MoverF.F_STEER) & ~MoverF.F_ANGLE
		# The 10 -> 17 change leaves the command executor, whose second flag
		# byte has bit 0: the scan latch (People.set_state, 0x4d27d5). Ours
		# keeps state 10 under the stand record, so it is set here.
		p["scan_latch"] = true
	var entry_speed := 0
	for _d in range(_n_draws):
		entry_speed = roll_speed(p)
	_seed_pos(p)
	# ...and the last of them is NOT dead (rng_parity.md §3.3, measured in the
	# whole game run in Unicorn): +0x5f keeps the 19-enter roll, and on his NEXT
	# think the mover (FUN_004e6d00, 0x4d32d6, before the state switch) pushes
	# him that far along his facing — +0x57 is his own position, so the steer
	# keeps the facing, and the enter left neither the arrival clamp (0x200)
	# nor angle mode (0x80) set (+0x0c = 0x40021000 on level 1's braves). Only
	# then does sub 0 look for a slot, finds him ~75 units off it, and sends him
	# back through sub 1 (FUN_004d6660's roll). Held for the fresh entry from
	# IDLE; the end of a state-17 walk is not measured here.
	if _n_draws == 2:
		p["entry_speed"] = entry_speed
		# ...along the steer at +0x57, which the 17 enter set to his CELL'S
		# CENTRE (FUN_004d6f90, 0x4d70f7: +0x4f = +0x57 = +0x68) and the 19
		# enter on the spot left there. Level 1's braves start on their cell
		# centres, so that is "his own position" and the facing holds; a
		# convert stands where the wild man stood, and his mover turns him
		# toward the centre (256 a turn) before the step (exe_lockstep.md:
		# level 3's converts, turn 19).
		p["entry_dest"] = cell_centre(Vector2i(int(p["gx"]), int(p["gy"])))
	elif s17_end:
		# ...and at the END of a state-17 walk the same: the 19 enter's roll
		# is the next think's step (fight_whole `brave_1v1` turn 328, all four
		# post-fight walks), but the move target is still the walk's
		# (+0x4f = +0x57 = +0x68, the cell's centre, FUN_004d6f90 0x4d70f7),
		# so the step goes toward that centre rather than along his facing.
		p["entry_speed"] = entry_speed
		p["entry_dest"] = cell_centre(Vector2i(int(p["gx"]), int(p["gy"])))
	var here := Vector2i(int(p["gx"]), int(p["gy"]))
	# `bored` is +0x87 (zeroed by the state change into 17/19, 0x4d274c);
	# `speed` is +0x5f, rolled on the way in and zeroed on the slot (sub 3) —
	# -1 here only means "not yet standing still", which is all the readers
	# below ask of it.
	p["stand"] = {"sub": 0, "cell": here, "slot": 0, "lay": 0, "has": false,
		"reslot": false, "timer": 0, "speed": -1, "pause": 0, "bored": 0}


# The engine position (`+0x3d/+0x3f`) from the cell and Main's sub-cell
# standing offset.
func _seed_pos(p: Dictionary) -> void:
	# A person who already HAS an engine point on his own cell keeps it: the
	# state 17/19 enters move nobody (a fighter left standing where his melee
	# ended stood there in the exe, not on his cell's centre — combat.md §29).
	if p.has("px") and p.has("py") and (int(p["px"]) >> 9) & 127 == int(p["gx"]) \
			and (int(p["py"]) >> 9) & 127 == int(p["gy"]):
		return
	var c := cell_centre(Vector2i(int(p["gx"]), int(p["gy"])))
	var sub = p.get("sub", null)                 # Main's sub-cell standing offset
	var px := c.x
	var py := c.y
	if sub is Vector2:
		px = (c.x + int(round((sub as Vector2).x * 512.0))) & 0xffff
		py = (c.y + int(round((sub as Vector2).y * 512.0))) & 0xffff
	p["px"] = px
	p["py"] = py


func _stand_turn(p: Dictionary) -> void:
	var s: Dictionary = p["stand"]
	# A cross-cell walk is Main's (sub 11), and Main's walker DROPS px/py when
	# it moves a person (they would otherwise go stale and drag him back — the
	# fix of 2026-10-12). He keeps his `stand` record through the walk, so on
	# the far side the position has to be re-seeded from where he now is, or
	# the slot search reads a key that is gone (a SCRIPT ERROR on level 2025).
	if not p.has("px") or not p.has("py"):
		_seed_pos(p)
	var phase := int(p.get("phase", 0))
	var sub := int(s["sub"])
	if sub >= 3 and sub <= 10:
		_steer(p, s)
	# 0x4d7404 — THE ONLY INCREMENT of the boredom counter: every turn in state
	# 19 (every sub here but -1, which is state 1), unless an AI task has
	# drafted him (+0xaf) or he is a Ghost Army copy (+0x10 & 0x800). u16.
	if sub != -1 and not bool(p.get("drafted", false)) \
			and (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) == 0:
		s["bored"] = mini(0xffff, int(s.get("bored", 0)) + 1)
	# THE PULSE GATES (idle_movement.md 17.2; `pulse` = `+0x0c & 0x2004` as this
	# turn's think saw it, People.turn).
	var pulse := int(p.get("pulse", 0))
	# The mover runs before the state switch (0x4d32d6), so it is not gated
	# by state 19's head below: a man the land edit has pulsed still takes
	# the 19 enter's step (sub 0) or his step toward the slot (sub 2) on this
	# turn, and only the state's own work is skipped (level 3's converts beside
	# the flatten, turns 21-22).
	if sub == 0 and p.has("entry_speed"):
		_entry_step(p, int(p["entry_speed"]), p.get("entry_dest", null))
	if pulse != 0 and sub == 2:
		_slot_mover(p, s)
	if pulse != 0 and sub != -1 and sub != 11:
		# State 19's head (2.2): knocked, or the land under him moved. Within
		# 0x238 of his move target (+0x4f = the slot point, or where he is) the
		# turn is merely skipped; farther, he goes back to his previous state
		# (17) and chooses again.
		var tgt := slot_point(s) if bool(s.get("has", false)) \
			else Vector2i(int(p["px"]), int(p["py"]))
		if absi(Phys.s16(tgt.x - int(p["px"]))) < NEAR_BOX \
				and absi(Phys.s16(tgt.y - int(p["py"]))) < NEAR_BOX:
			# Skipped: nothing overwrote +0x5f, so the 19 enter's speed
			# steps him again next turn (level 3's #513, turn 23).
			return
		_count("pulse_leave")
		p.erase("entry_speed")
		p.erase("entry_dest")
		release(p)
		return
	# +0x5f is the 19 enter's roll until sub 0 runs: it leaves by sub 1's
	# roll, sub 3's zero or state 1's enter.
	p.erase("entry_speed")
	p.erase("entry_dest")
	match sub:
		-1:                                                   # state 1: no slot
			if pulse != 0:
				s["pause"] = 0                                # state 1 ends on 0x2004
			s["pause"] = int(s["pause"]) - 1
			if int(s["pause"]) <= 0:
				s["sub"] = 0
				s["bored"] = 0                                # 1 -> 10 -> 17 -> 19
				roll_speed(p)                                 # 17's enter draw
				roll_speed(p)                                 # 19's
		0:                                                    # FIND A SLOT
			if bool(s["has"]) and int(s["slot"]) > 0 and _slot_still_ok(p):
				s["sub"] = 1
			else:
				var f := find_slot(p)
				if f.is_empty():
					s["has"] = false
					s["sub"] = -1
					s["bored"] = 0                                # state 1's entry
					s["speed"] = -1
					roll_speed(p)                                 # 19 -> 1: the enter's draw (0x4d2899)
					s["pause"] = NO_SLOT_MIN + (_rng() % NO_SLOT_RANGE)
					return
				s["cell"] = f[0]
				s["slot"] = int(f[1])
				s["lay"] = int(f[2])
				s["has"] = true
				if PopBuildings.hut_log and int(p.get("owner", -1)) == 0:
					print("SLOT_TAKE tick=%d uid=%d at=(%d,%d) facing=%d -> (%d,%d)#%d" % [
						PopBuildings.hut_log_tick, int(p.get("thing", -1)), int(p["gx"]), int(p["gy"]),
						int(p.get("facing", 0)) & 0x7ff, f[0].x, f[0].y, int(f[1])])
				var pt := slot_point(s)
				if absi(Phys.s16(pt.x - int(p["px"]))) <= AT_SLOT \
						and absi(Phys.s16(pt.y - int(p["py"]))) <= AT_SLOT:
					s["sub"] = 3
				else:
					s["sub"] = 1
			if int(s["sub"]) == 3:
				_arrive(p, s)
			elif int(s["sub"]) == 1:
				# 0x4d74ac re-reads the sub-state after sub 0: a 1 set here runs
				# sub 1 in the SAME think (its roll and the first step), as the
				# whole-game run shows (rng_parity.md §3.3).
				_set_off(p, s)
		1:                                                    # SET OFF
			_set_off(p, s)
		2:                                                    # WALKING to the slot
			if not _slot_still_ok(p):
				s["sub"] = 0
				return
			_step(p, s)
		11:                                                   # crossing cells
			# STATE 17's per-turn check (1.2): knocked / land moved this turn,
			# or - while sidestepping (0x800), no steering - once in 16 of his
			# turns: if the destination can no longer be stood on, re-think
			# (FUN_00518200 on +0x68 -> the 0x10 bit -> IDLE). The walk is
			# Main's order walker, so giving up is dropping that order.
			if (pulse != 0 or ((phase & 0xf) == 0 and (int(p.get("flags", 0)) & SIDESTEP) != 0)) \
					and not standable(s["cell"]):
				_count("recheck_abort")
				p["ordered"] = false
				p["route_pending"] = false
				p["hx"] = p["gx"]
				p["hy"] = p["gy"]
				release(p)
				return
			if bool(p.get("ordered", false)) or bool(p.get("route_pending", false)):
				return
			var here2 := Vector2i(int(p["gx"]), int(p["gy"]))
			if here2 != s["cell"]:
				# DID NOT GET THERE: Main's walker stopped short. The engine's
				# state 17 has no such exit (1.2: arrival, the re-think on an
				# unstandable destination, or an outside event) — its mover
				# keeps steering at +0x4f and, blocked, asks for a re-route one
				# turn in 32 (FUN_004e9950). So he stays in sub 11, heading for
				# the same cell, and the walk is asked for again on that clock.
				if (phase & REROUTE_MASK) == 0:
					_count("rewalk")
					var rpt := slot_point(s)
					events.append({"kind": "walk", "person": p,
						"gx": int(s["cell"].x), "gy": int(s["cell"].y), "x": rpt.x, "y": rpt.y})
				return
			var c := cell_centre(here2)
			var so = p.get("sub", null)
			p["px"] = c.x
			p["py"] = c.y
			if so is Vector2:
				p["px"] = (c.x + int(round((so as Vector2).x * 512.0))) & 0xffff
				p["py"] = (c.y + int(round((so as Vector2).y * 512.0))) & 0xffff
			s["sub"] = 2
			p["fanim"] = "run"
		4:                                                    # SETTLE
			_settle(p, s)
		5:                                                    # STAND
			if (phase & 0x1f) == 0:
				var r1 := _rng() & 0x1f
				var r2 := _rng() & 0x3f
				if r1 > 0x12:
					s["sub"] = 6
				if r2 > 0x3c:
					s["sub"] = 10
				# Sub 6 (look away) is only SET here, with the entry flag
				# (0x4d797e..0x4d7982); its own roll is made by the NEXT think
				# (case 6 below). Ours made it in this one, a turn early
				# (rng_parity.md §3.4, level 1 turn 24).
				if int(s["sub"]) == 10:
					_count("fidget")
					_fidget(p, s)
		6:                                                    # LOOK AWAY (entry)
			# 0x4d79d5..0x4d7a61: sub 7; timer 4 + rng % 28; turn ±135° by
			# the timer's low bit; then straight on into sub 7's countdown
			# (0x4d7a64), so this think already takes one off.
			_count("look")
			s["timer"] = LOOK_MIN + (_rng() % LOOK_RANGE)
			var turn_by := LOOK_TURN if (int(s["timer"]) & 1) != 0 else -LOOK_TURN
			# +0x57 = facing ± 0x300, `+0x0c |= 0x80 | 0x1000 | 0x200000`
			# (0x4d7a45..0x4d7a61): the facing itself is not written here; the
			# mover SNAPS it to +0x57 at the top of his next turn (_steer).
			_aim_heading(p, int(p.get("facing", 0)) + turn_by, true)
			s["sub"] = 7
			s["timer"] = int(s["timer"]) - 1
			if int(s["timer"]) <= 0:
				s["sub"] = 5
				_face_middle(p, s)
				p["flags"] = int(p["flags"]) & ~MoverF.F_SNAP     # 0x4d7e7d
		7:                                                    # LOOKING AWAY
			s["timer"] = int(s["timer"]) - 1
			if int(s["timer"]) <= 0:
				s["sub"] = 5
				_face_middle(p, s)
				p["flags"] = int(p["flags"]) & ~MoverF.F_SNAP     # 0x4d7e7d
		9:                                                    # WATCH THE SHAMAN
			_watch_turn(p, s, phase)
		10:                                                   # FIDGET
			s["timer"] = int(s["timer"]) - 1
			s["fid_turn"] = int(s.get("fid_turn", 0)) + 1
			if int(s["timer"]) <= 0:
				s["sub"] = 5
				p["fanim"] = "stand"
			elif int(s["fid_turn"]) >= int(s.get("fid_frames", BRAVE_SCRATCH_FRAMES)) - 1:
				p["fanim"] = "stand"            # the play ran out: the stand row, keep waiting
	# The tail: a renumbered slot means walk to the new place (subs 1..7).
	if int(s["sub"]) >= 1 and int(s["sub"]) <= 7 and (phase & 3) == 0 \
			and bool(s.get("reslot", false)):
		s["reslot"] = false
		_count("reslot")
		if int(s["slot"]) <= 0:
			s["has"] = false
			s["sub"] = 0
		else:
			s["sub"] = 1


# Sub 1, SET OFF (FUN_004d73e0 0x4d74c4): the walking-speed roll
# (FUN_004d6660), then the steer at the slot point and sub 2's first step.
func _set_off(p: Dictionary, s: Dictionary) -> void:
	s["speed"] = roll_speed(p)
	var here := Vector2i(int(p["gx"]), int(p["gy"]))
	if here != s["cell"]:
		# Sub 1 steers at the SLOT POINT itself (FUN_004e9dd0: +0x4f =
		# +0x53 = +0x57 = pt) whatever cell it is on; the walk across
		# cells is Main's, aimed at that point (`x`, `y`) and done
		# within sub 2's own 0x2f box.
		s["sub"] = 11                                 # cross-cell: Main walks him
		_count("walk")
		var wpt := slot_point(s)
		events.append({"kind": "walk", "person": p,
			"gx": int(s["cell"].x), "gy": int(s["cell"].y), "x": wpt.x, "y": wpt.y})
		return
	# Sub 1 (0x4d74c4..0x4d74dc) sets sub 2, the clamp and snap bits and the
	# speed, and steers at the slot point; it moves nobody. The first step is
	# the person physics at the top of his NEXT think (0x4d32d6): fight_whole
	# `fw_brave` turn 2 (the brave ends the set-off turn where the entry step
	# left him, facing unchanged, and reaches the slot on turn 3) and the
	# duel_* survivors' first idle step.
	s["sub"] = 2
	p["fanim"] = "run"
	s.erase("aim")
	# FUN_004e9dd0's steer at the slot point sets `+0x0c |= 0x1000`: the
	# next mover turns (snaps, under 0x200000) the facing at it once, then
	# re-steers only one turn in four (PersonMover.physics).
	p["flags"] = int(p.get("flags", 0)) | MoverF.F_STEER


# The mover's turn on the 19-enter speed (see _begin): one PersonMover.physics
# step in point mode with +0x57 = his own position, so he walks along his
# facing at that speed. The speed is spent afterwards (ours keeps the walking
# speed in `stand`; the engine's +0x5f is next overwritten by sub 1 or zeroed
# by sub 3, the only two ways out of sub 0 that keep him in state 19).
func _create_steer(p: Dictionary) -> void:
	if people == null or people.mover == null or world == null:
		return
	if (int(p.get("flags", 0)) & MoverF.F_ANGLE) == 0:
		return
	_seed_pos(p)
	var mv = people.mover
	mv.world = world
	mv.people = people
	var keep_speed = p.get("speed", 0)
	p["speed"] = 0
	mv.physics(p)                   # speed 0: the steer and the drawn angle only
	p["speed"] = keep_speed


func _entry_step(p: Dictionary, sp: int, to = null) -> void:
	if sp <= 0 or people == null or people.mover == null or world == null:
		return
	var mv = people.mover
	mv.world = world
	mv.people = people
	var keep_dest = p.get("dest", null)
	var f0 := int(p.get("flags", 0))
	p["flags"] = f0 & ~(MoverF.F_ARRIVE | MoverF.F_ANGLE)
	p["dest"] = to if to is Vector2i else Vector2i(int(p["px"]), int(p["py"]))
	p["speed"] = sp
	p["opx"] = int(p["px"])
	p["opy"] = int(p["py"])
	mv.physics(p)
	p["speed"] = 0
	if keep_dest == null:
		p.erase("dest")
	else:
		p["dest"] = keep_dest
	_count("entry_step")


# THE MOVE TARGET +0x4f OF A PERSON IN STATE 19 (DECODED, combat.md §29.3).
# State 17's enter (FUN_004d6f90) takes the first standable cell round +0x68
# (rings 0..31 from the destination the no-command tail left, 0x4d705d), writes
# that cell's CENTRE back to +0x68 (0x4d70e4..0x4d70f1) and steers at it
# (FUN_004e9d80, 0x4d70f7: +0x4f = +0x57 = +0x68, `+0x0c |= 0x1000`). Sub 1 then
# re-steers at the slot point. So until he has a slot his mover walks him toward
# his stand cell's centre: the entry step (on the 19-enter roll) and a re-think's
# state-10 enter (the 0x15 a scan queued, on 10's roll) both move a man left off
# that centre toward it. On a centre the target is his own point and the step
# runs along his facing (point mode, distance 0).
func stand_dest(p: Dictionary) -> Vector2i:
	var s = p.get("stand", null)
	if s is Dictionary:
		if bool(s.get("has", false)):
			return slot_point(s)
		return cell_centre(s["cell"])
	return Vector2i(int(p["px"]), int(p["py"]))


# A RE-THINK'S STATE-10 ENTER, THEN THE MOVER (FUN_004d32b0: FUN_004d42a0 at
# 0x4d32bb re-enters the default state when `+0x0c & 0x10` is set — 10's enter
# FUN_00432260 rolls +0x5f for the queued command and sets the arrival clamp
# 0x200 — and only then the person physics at 0x4d32d6). A standing man the
# scan hit is therefore carried toward his state-19 target on 10's roll, clamped
# on arrival, before the executor picks and closes in. `sp` is that roll.
# DECODED, oracle fight_whole `brave_1v1` turn 2 (combat.md §29.3).
func rethink_step(p: Dictionary, sp: int) -> void:
	if not p.has("stand") or sp <= 0 or people == null or people.mover == null \
			or world == null or not p.has("px"):
		return
	p.erase("entry_speed")
	var mv = people.mover
	mv.world = world
	mv.people = people
	var keep_dest = p.get("dest", null)
	var f0 := int(p.get("flags", 0))
	p["flags"] = (f0 & ~MoverF.F_ANGLE) | MoverF.F_ARRIVE | MoverF.F_STEER
	p["dest"] = stand_dest(p)
	p["speed"] = sp
	p["opx"] = int(p["px"])
	p["opy"] = int(p["py"])
	mv.physics(p)
	p["speed"] = sp
	p["flags"] = (int(p["flags"]) & ~MoverF.F_ARRIVE) | (f0 & MoverF.F_ARRIVE)
	if keep_dest == null:
		p.erase("dest")
	else:
		p["dest"] = keep_dest
	_count("rethink_step")


# One turn of sub 2: the person physics at the top of his think steps him
# toward the slot point (0x4d32d6; the arrival clamp 0x200 stops him on it),
# THEN the sub-2 handler tests the 0x2f box and arrives (sub 3). So a man who
# ends the step within the box arrives this turn (fight_whole
# `duel_warrior_brave` turn 39: 112 units off, a 67-unit step, 45 left).
func _step(p: Dictionary, s: Dictionary) -> void:
	var pt := slot_point(s)
	var dx := Phys.s16(pt.x - int(p["px"]))
	var dy := Phys.s16(pt.y - int(p["py"]))
	if absi(dx) <= AT_SLOT and absi(dy) <= AT_SLOT:
		_arrive(p, s)
		return
	if not _slot_mover(p, s):
		_face(p, Phys.bearing(dx, dy))
		var d := sqrt(float(dx * dx + dy * dy))
		var sp := float(int(s["speed"]))
		if d <= sp:
			_arrive(p, s)
			return
		p["px"] = (int(p["px"]) + int(round(dx * sp / d))) & 0xffff
		p["py"] = (int(p["py"]) + int(round(dy * sp / d))) & 0xffff
	dx = Phys.s16(pt.x - int(p["px"]))
	dy = Phys.s16(pt.y - int(p["py"]))
	if absi(dx) <= AT_SLOT and absi(dy) <= AT_SLOT:
		_arrive(p, s)


# Sub 2's mover pass alone (FUN_004e6d00 at 0x4d32d6, before the state
# switch): false when there is no mover to run (test rigs).
func _slot_mover(p: Dictionary, s: Dictionary) -> bool:
	var pt := slot_point(s)
	if people != null and people.mover != null and world != null:
		# THE PERSON PHYSICS (FUN_004e6d00), steering at the slot point with
		# the bits sub 1 set (`+0x0c |= 0x200200`: the arrival clamp and the
		# snap, idle_movement.md 2.3) at the speed sub 1 rolled. Its step is
		# the mover's, not a straight line of that length (fight_whole
		# `brave_1v1` turns 328-330: 84.5 units on a speed of 80, then
		# clamped onto the point).
		var mv = people.mover
		mv.world = world
		mv.people = people
		var keep_dest = p.get("dest", null)
		var f0 := int(p.get("flags", 0))
		p["flags"] = (f0 & ~MoverF.F_ANGLE) | MoverF.F_ARRIVE | MoverF.F_SNAP
		p["dest"] = pt
		p["speed"] = int(s["speed"])
		p["opx"] = int(p["px"])
		p["opy"] = int(p["py"])
		mv.physics(p)
		p["speed"] = 0
		p["flags"] = (int(p["flags"]) & ~(MoverF.F_ARRIVE | MoverF.F_SNAP)) \
			| (f0 & (MoverF.F_ARRIVE | MoverF.F_SNAP))
		if keep_dest == null:
			p.erase("dest")
		else:
			p["dest"] = keep_dest
		return true
	return false


func _arrive(p: Dictionary, s: Dictionary) -> void:          # sub 3
	var pt := slot_point(s)
	p["px"] = pt.x
	p["py"] = pt.y
	p["fanim"] = "stand"
	s["speed"] = 0                                            # +0x5f = 0
	# `and cl, 0xf0 ; cmp cl, 0x10 ; jbe 0x4d7839` (0x4d7773): the face-middle
	# runs only for a layout nibble above 1 — nibble 0 (the 6-layout) skips it.
	if int(s["lay"]) >= 2:
		_face_middle(p, s)
	s["timer"] = SETTLE_TURNS
	s["sub"] = 4
	_settle(p, s)                                             # 0x4d7839, same think


# Sub 4, SETTLE (0x4d7839): count the timer down; at 0, sub 5 with the entry
# flag. Sub 3 (the arrival, 0x4d7677) falls into this countdown in the same
# think by every path (the `jbe 0x4d7839` at 0x4d7779, or through the
# face-middle at 0x4d7820..0x4d7835), so the timer it sets to 10 reads 9 when
# the think ends and the settle lasts ten thinks counting the arrival's.
func _settle(p: Dictionary, s: Dictionary) -> void:
	s["timer"] = int(s["timer"]) - 1
	if int(s["timer"]) <= 0:
		s["sub"] = 5
		# 0x4d784e..0x4d788f: still carrying wood, he puts it all down
		# where he stands, one Wood Pile (scenery 5/0xb) per started
		# 100, sound 0xb each — FUN_004d58c0's loop, inlined. This is
		# where a load carried off by a move order ends up.
		if int(p.get("carrying", 0)) > 0 and drop_wood.is_valid():
			if PopBuildings.hut_log and int(p.get("owner", -1)) == 0:
				print("SETTLE_DROP at (%d,%d) wood=%d gt=%d" % [int(p["gx"]), int(p["gy"]),
					int(p.get("carrying", 0)), int(people.turn_count)])
			drop_wood.call(p)
		p["fanim"] = "stand"
		renumber(s["cell"])


func _face_middle(p: Dictionary, s: Dictionary) -> void:
	# FUN_004e9dd0(p, slot 0 of his layout): +0x4f = +0x53 = +0x57 = that point,
	# `+0x0c |= 0x1000`, `&= ~0x80` - POINT mode at the cell's middle. The mover
	# turns him toward it from his next turn (_steer); a man on the middle (the
	# 1-layout) keeps his facing.
	s["aim"] = cell_centre(s["cell"])
	p["flags"] = (int(p.get("flags", 0)) | MoverF.F_STEER) & ~MoverF.F_ANGLE


# Angle-mode aim (+0x57 = a, `+0x0c |= 0x80 | 0x1000`, and 0x200000 to snap).
func _aim_heading(p: Dictionary, a: int, snap := false) -> void:
	p["panic_dir"] = a & 0x7ff
	var f := int(p.get("flags", 0)) | MoverF.F_ANGLE | MoverF.F_STEER
	if snap:
		f |= MoverF.F_SNAP
	p["flags"] = f


# THE MOVER'S TURN FOR A STANDER (FUN_004e6d00 at 0x4d32d6, before the state
# switch, every turn for every person). At his slot his speed is 0, so all it
# does is turn the facing toward the wanted heading (PersonMover.steer): +0x57
# in angle mode, else the point (`aim`, the face-middle's; by default the slot
# point he stands on, i.e. no turn).
func _steer(p: Dictionary, s: Dictionary) -> void:
	var f := int(p.get("flags", 0))
	if (f & (MoverF.F_HELD | MoverF.F_SLIDE)) != 0 or not p.has("px"):
		return
	if not p.has("facing"):
		p["facing"] = 0
	if not p.has("panic_dir"):
		p["panic_dir"] = int(p["facing"])
	MoverF.steer(p, s.get("aim", slot_point(s)))


# =============================================================================
# THE SHAMAN DRAWS WATCHERS — FUN_004e0270 @0x4e0270 (idle_movement.md §5)
# =============================================================================
#
# From every person's think prologue (0x4d333e, max 1); only a shaman acts,
# once per 8 of her turns. She takes the first follower of her tribe STANDING
# in a slot (state 19, sub 5 or 7 — 8 is her own) on her cell or the eight
# round it, in the door call's order (centre last), turns him to face her and
# puts him in sub 9: PRAY (row 3) at her, re-facing her every 4 turns, for 32
# turns at a time while she stays within ±0x938 units on both axes (a plain
# signed difference: across the seam she "leaves" early). The pose is
# FUN_004d6b10's: play the animation once, then hold its first frame for
# 4 + (vrng & 7) turns on the VISUAL rng, then play it again.
const WATCH_TURNS := 0x20
const WATCH_BOX := 0x938
const WATCH_MASK := 7              # (+0x2e & 7) == 0
const PRAY_HOLD_MIN := 4           # 4 + (vrng() & 7)

var pray_len: Callable = Callable()      # (subtype) -> turns of one *_PRAY
# (p) -> Vector3i(+0x39 frame, +0x37 countdown, frames) of his live sprite, or
# x < 0 when he has none. FUN_004d6b10 ends the play when the animation is back
# on frame 0 with the countdown spent - a SAMPLE of the stepper, which is turn-
# gated for persons (decodes/pray_pose_clock.md), so it lands after exactly
# `pray_len` turns whenever every turn gets its pass; `ptime` is that count,
# kept for a person with no sprite (the headless sim).
var anim_state: Callable = Callable()
# (p, hold) -> the think's own write to his sprite, NOW: hold = `+0x35 |= 2`,
# else a play from frame 0; both zero `+0x37`/`+0x39` (UnitSprite.restart_pose).
# It has to land inside the turn - Main's anim_hold sync runs a tick later,
# after the stepper pass, and the next turn's sample would read a stale frame 0.
var anim_pose: Callable = Callable()
var shaman_of: Callable = Callable()     # owner -> her record, or {} (+0x89da65)
# (p) -> bool: a computer player's task holds him (his claim word +0xaf != 0).
# FUN_004f25b0 - the hut's and tower's recruit test - refuses a claimed man, so
# a party member waiting at the muster is not called indoors.
var ai_claimed: Callable = Callable()
var vseed := 0x2d1b                      # the visual RNG [0x89bc72] — OURS, its seed


# The VISUAL rng: the shared LCG on its own seed, never the sim's.
func _vrng() -> int:
	var v: int = (vseed * 0x24a1 + 0x24df) & 0xffffffff
	vseed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return vseed



# Turn a standing person: the heading AND the drawn facing (+0x26, flipped by
# +0x0c & 0x8000 as PersonMover writes it). Idle people are not moved, so
# nothing else refreshes "drawn", and the 3D models draw from it: a watcher
# turned to the shaman knelt facing the way he walked in.
static func _face(p: Dictionary, a: int) -> void:
	a &= 0x7ff
	p["facing"] = a
	p["drawn"] = ((a + 0x400) & 0x7ff) if (int(p.get("flags", 0)) & 0x8000) != 0 else a

func _watchers(sh: Dictionary, most: int) -> void:
	if (int(sh.get("phase", 0)) & WATCH_MASK) != 0 or people == null:
		return
	if bool(sh.get("dead", false)) or sh.get("node") == null \
			or bool(sh.get("inside_vault", false)):
		return
	var here := Vector2i(int(sh["gx"]), int(sh["gy"]))
	var at := _where(sh)
	var n := 0
	for d in RECRUIT_ORDER:
		var c := Vector2i(PopWorld.wrapc(here.x + d.x), PopWorld.wrapc(here.y + d.y))
		for t in people.at_cell(c.x, c.y):
			if is_same(t, sh) or int(t.get("owner", -2)) != int(sh.get("owner", -1)):
				continue
			var s = t.get("stand", null)
			if s == null or not (int(s["sub"]) in [5, 7, 8]):
				continue
			s["sub"] = 9
			s["watch_enter"] = true
			var me := _where(t)
			# +0x57 = the bearing to her, `|= 0x80 | 0x1000` (0x4e0571..0x4e05a1):
			# his mover turns him, at most 256 a turn.
			_aim_heading(t, Phys.bearing(Phys.s16(at.x - me.x), Phys.s16(at.y - me.y)))
			_count("watch")
			n += 1
			if n >= most:
				return


func _watch_turn(p: Dictionary, s: Dictionary, phase: int) -> void:
	if bool(s.get("watch_enter", false)):
		s["watch_enter"] = false
		s["timer"] = WATCH_TURNS
		s["pmode"] = 1                     # +0xa8 = 1: play
		s["pmode_enter"] = true            # +0x76 |= 0x10
		p["fanim"] = "pray"                # row 3, 0x5a6d86
	_pray_hold(p, s)
	var sh: Dictionary = shaman_of.call(int(p.get("owner", -1))) if shaman_of.is_valid() else {}
	if (phase & 3) == 0 and not sh.is_empty():
		var at := _where(sh)
		var me := _where(p)
		# 0x4d7c5a..0x4d7c87: +0x57 = the bearing, `|= 0x80 | 0x1000`.
		_aim_heading(p, Phys.bearing(Phys.s16(at.x - me.x), Phys.s16(at.y - me.y)))
	s["timer"] = int(s["timer"]) - 1
	if int(s["timer"]) != 0:
		return
	if not sh.is_empty():
		var at2 := _where(sh)
		var me2 := _where(p)
		if absi(Phys.fx(at2.x) - Phys.fx(me2.x)) < WATCH_BOX \
				and absi(Phys.fy(at2.y) - Phys.fy(me2.y)) < WATCH_BOX:
			s["timer"] = WATCH_TURNS
			return
	s["sub"] = 5                           # back to standing (FUN_004d3ea0)
	p["fanim"] = "stand"
	p["anim_hold"] = false
	s["pmode"] = 0


# FUN_004d6b10 — play the pose once, then hold its first frame 4..11 turns.
func _pray_hold(p: Dictionary, s: Dictionary) -> void:
	if int(s.get("pmode", 0)) == 1:
		if bool(s.get("pmode_enter", false)):
			s["pmode_enter"] = false
			p["anim_hold"] = false         # +0x35 &= ~2, frame 0: play
			if anim_pose.is_valid():
				anim_pose.call(p, false)
			s["ptime"] = maxi(1, int(pray_len.call(int(p["subtype"])))) \
				if pray_len.is_valid() else 8
		else:
			s["ptime"] = int(s["ptime"]) - 1
			var st: Vector3i = anim_state.call(p) if anim_state.is_valid() \
				else Vector3i(-1, -1, -1)
			var back := (st.x == 0 and st.y == 0) if st.x >= 0 \
				else int(s["ptime"]) <= 0
			if back:                       # back on frame 0: played through
				s["pmode"] = 2
				s["pmode_enter"] = true
	if int(s.get("pmode", 0)) == 2:
		if bool(s.get("pmode_enter", false)):
			s["pmode_enter"] = false
			p["anim_hold"] = true          # +0x35 |= 2, frame 0
			if anim_pose.is_valid():
				anim_pose.call(p, true)
			s["phold"] = PRAY_HOLD_MIN + (_vrng() & 7)
		s["phold"] = int(s["phold"]) - 1
		if int(s["phold"]) == 0:
			s["pmode"] = 1
			s["pmode_enter"] = true


# =============================================================================
# BOREDOM — FUN_004d9bd0 @0x4d9bd0, from the think epilogue (0x4d3b48)
# =============================================================================
#
# The counter is `bored` (+0x87): +1 every turn in state 19 (the only
# increment, 0x4d7404), zeroed by every state change. At 256 the engine looks
# for something to do — (A) a CONVERT walks home, (B) a BRAVE joins a plan of
# his tribe's within 16 cells (48 for a computer player), (C) a COMPUTER
# player's follower goes into one of its dwellings with room within 16 cells
# — and if nothing is found the counter drops to 128, i.e. try again in 128
# turns. Docs: idle_movement.md §6. Held to the exe case by case by
# test_engine_oracle (boredom).
const BORED_AT := 0x100            # `cmp word [+0x87], 0xff ; jbe` (0x4d9c12)
const BORED_RETRY := 0x80          # nothing found (0x4d9eee)
const BUILD_RANGE := 16            # cells, a human player's brave
const BUILD_RANGE_CP := 48         # ...a computer player's: (kind==1) & 0x20 + 0x10
const HOUSE_RANGE2 := 0x100        # (C): cell_dist2 <= 0x100 (`< 0x101`)
const HOME_FAR2 := 0xff            # FUN_004d9f00: home only past cell_dist2 0xff
# stflags byte0 (Person.STATE_FLAGS): 0x02 may get bored — states 1, 4, 13,
# 17, 18, 19; 0x08 available — FUN_004f25b0: 1, 13, 17, 18, 19, 21, 30.
const STATEFLAG_BORED := Person.STATEFLAG_MAY_BORED
const STATEFLAG_AVAILABLE := Person.STATEFLAG_AVAILABLE

var construction = null                  # sim/Construction.gd — the plans (B)
var is_computer: Callable = Callable()   # owner -> player[+0xc1f] == 1
var home_of: Callable = Callable()       # owner -> reincarnation site (player+0x911)


# FUN_0049c720 — squared torus distance in CELLS between two MAP-BYTE pairs
# (x byte = pos >> 8, so one cell is 2): each |delta| folded at 0x80, halved,
# squared. Callers mask the bytes even (& 0xfe) first.
static func cell_dist2_bytes(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := absi((bx & 0xff) - (ax & 0xff))
	if dx > 0x80:
		dx = 0x100 - dx
	var dy := absi((by & 0xff) - (ay & 0xff))
	if dy > 0x80:
		dy = 0x100 - dy
	return (dy >> 1) * (dy >> 1) + (dx >> 1) * (dx >> 1)


static func cell_dist2(a: Vector2i, b: Vector2i) -> int:
	return cell_dist2_bytes((a.x & 127) << 1, (a.y & 127) << 1,
		(b.x & 127) << 1, (b.y & 127) << 1)


static func _stflag(state: int, bit: int) -> bool:
	if state < 0 or state >= Person.STATE_FLAGS.size():
		return false
	return (int(Person.STATE_FLAGS[state]) & bit) != 0


# The decision itself, over plain views so the oracle fixture can drive it
# with the very world it staged for the exe:
#   me        {subtype, state, held, bored, convert, cell, owner}
#   ctx       {computer, f17c ([0x89d17c]: 2 Armageddon running, 4 SET_AUTO_BUILD
#              OFF, 0x10 DONT_HOUSE_SPECIALISTS), f668 ([0x89c668]: bit 4 is the
#              TUTORIAL bit, set only for level 79 — clear in campaign play,
#              decoded: idle_movement.md §13), home (cell of
#              FUN_004d9f00's target, or null when there is none)}
#   plans     [{owner, cell, crew (+0x9a), bound (typerec[+0x16]),
#              bstate (-1 = no building yet, else the building's state)}]
#   dwellings the person's OWN player's buildings, list order:
#             [{subtype, dwelling (typerec[+0x48] & 0x20), occupants,
#              capacity, state, cell}]
# Returns {act: ""|"home"|"build"|"house", index, bored, convert}. `act` ""
# with `bored` 0x80 is a fruitless look; `act` "" with `bored` unchanged is a
# person the gate turned away.
static func boredom(me: Dictionary, ctx: Dictionary, plans: Array,
		dwellings: Array) -> Dictionary:
	var out := {"act": "", "index": -1, "bored": int(me["bored"]),
		"convert": bool(me.get("convert", false))}
	var st := int(me["subtype"])
	var f17c := int(ctx.get("f17c", 0))
	if (f17c & 0x20) != 0:
		return out
	if st == Person.M_PERSON_MEDICINE_MAN or not _stflag(int(me["state"]), STATEFLAG_BORED) \
			or int(me.get("held", 0)) != 0:
		return out
	if int(me["bored"]) < BORED_AT:
		return out
	var computer := bool(ctx.get("computer", false))
	if st == Person.M_PERSON_SPY and not computer:
		return out
	var here: Vector2i = me["cell"]
	# (A) a convert goes home. The flag is cleared whether or not a home is
	# found (0x4d9c55 runs before FUN_004d9f00 is asked).
	if (int(ctx.get("f668", 0)) & 4) == 0 and bool(me.get("convert", false)):
		out["convert"] = false
		var home = ctx.get("home", null)
		if home is Vector2i and cell_dist2(here, home) > HOME_FAR2:
			out["act"] = "home"
			return out
	# (B) a brave helps build: the first plan in list order that is his
	# tribe's, short of its crew bound, not yet a finished building, in range.
	if (f17c & 4) == 0 and st == Person.M_PERSON_BRAVE:
		var r := BUILD_RANGE_CP if computer else BUILD_RANGE
		for i in range(plans.size()):
			var pl: Dictionary = plans[i]
			if int(pl["owner"]) != int(me["owner"]):
				continue
			if int(pl["crew"]) >= int(pl["bound"]):
				continue
			if int(pl.get("bstate", -1)) >= 0 and int(pl["bstate"]) != 1:
				continue
			if cell_dist2(here, pl["cell"]) <= r * r:
				out["act"] = "build"
				out["index"] = i
				return out
	# (C) a computer player's people go indoors (not into a guard tower).
	if computer and ((f17c & 0x10) == 0 or st == Person.M_PERSON_BRAVE):
		for i in range(dwellings.size()):
			var b: Dictionary = dwellings[i]
			if not bool(b["dwelling"]) or int(b["subtype"]) == 4:
				continue
			if int(b["occupants"]) >= int(b["capacity"]) or int(b["state"]) != 2:
				continue
			if cell_dist2(here, b["cell"]) <= HOUSE_RANGE2:
				out["act"] = "house"
				out["index"] = i
				return out
	out["bored"] = BORED_RETRY
	return out


func _bored_turn(p: Dictionary) -> void:
	var s: Dictionary = p["stand"]
	if int(s.get("bored", 0)) < BORED_AT:
		return                                      # the gate, cheaply
	var owner := int(p.get("owner", -1))
	var here := Vector2i(int(p["gx"]), int(p["gy"]))
	var computer := is_computer.is_valid() and bool(is_computer.call(owner))
	var convert := (int(p.get("flags2", 0)) & Person.FLAG2_CONVERT) != 0
	var me := {"subtype": int(p["subtype"]), "state": engine_state(p),
		"held": int(p.get("held", 0)), "bored": int(s["bored"]),
		"convert": convert, "cell": here, "owner": owner}
	var ctx := {"computer": computer}
	if convert:
		ctx["home"] = _home_cell_from(owner, here)
	var plans: Array = []
	var plan_ids: Array = []
	if construction != null and int(p["subtype"]) == Person.M_PERSON_BRAVE:
		for id in construction.plans:
			var pl: Dictionary = construction.plans[id]
			var bstate := -1
			var bid := int(pl.get("building", -1))
			if bid >= 0 and buildings != null and buildings.items.has(bid):
				var bb: Dictionary = buildings.items[bid]
				# The engine's building state 1 is the shell under construction.
				bstate = 1 if (int(bb["flags"]) & PopBuildings.FLAG_UNDER_CONSTRUCTION) != 0 \
					else int(bb["state"])
			plans.append({"owner": int(pl["owner"]),
				"cell": Vector2i(int(pl["gx"]), int(pl["gy"])),
				"crew": (pl["crew"] as Array).size(),
				"bound": construction.types.geti(int(pl["subtype"]), "crew_max_2", 0),
				"bstate": bstate})
			plan_ids.append(id)
	var dws: Array = []
	var dw_ids: Array = []
	if computer and buildings != null:
		for id in buildings.items:
			var b: Dictionary = buildings.items[id]
			if int(b["owner"]) != owner:
				continue
			var bst := int(b["state"])
			if (int(b["flags"]) & PopBuildings.FLAG_UNDER_CONSTRUCTION) != 0:
				bst = 1
			dws.append({"subtype": int(b["subtype"]),
				"dwelling": buildings.types.is_dwelling(int(b["subtype"])),
				"occupants": int(b["occupants"]), "capacity": buildings.capacity_of(b),
				"state": bst, "cell": Vector2i(int(b["gx"]), int(b["gy"]))})
			dw_ids.append(id)
	var r := boredom(me, ctx, plans, dws)
	if PopBuildings.hut_log and people != null:
		print("BORED owner=%d at (%d,%d) sub=%d act=%s plans=%s turn=%d tick=%d" % [
			owner, here.x, here.y, int(s["sub"]), String(r["act"]),
			str(plans.map(func(q): return "%d/%d" % [int(q["crew"]), int(q["bound"])])),
			people.turn_count, PopBuildings.hut_log_tick])
	if not bool(r["convert"]) and convert:
		p["flags2"] = int(p.get("flags2", 0)) & ~Person.FLAG2_CONVERT
	s["bored"] = int(r["bored"])
	match String(r["act"]):
		"build":
			# Command 6 (FUN_0043b3c0) is only QUEUED here: the minter clears
			# the queue, enqueues the command and sets the re-think bit, and
			# nothing else. The crew slot and `plan[+0x9a]` are taken when the
			# command STARTS — FUN_00495520 sub 0 calls FUN_004b9cc0 (its only
			# caller, 0x4955a8), whose `inc byte [plan+0x9a]` (0x4b9d3f) is the
			# count boredom's own test reads — on his NEXT think. So every
			# bored brave whose check falls on the same turn sees the same
			# crew count: on level 1 all six watchers round the shaman turn
			# 256 on one turn and all six get the order (crew 2 < 6), and the
			# Medium Hut's capacity (`typerec[+0x14]` = 8) takes them all.
			# Joining here at once let only four go (2+4 = 6 failed the next
			# two). idle_movement.md §6.
			p["cmd6_plan"] = plan_ids[int(r["index"])]
			_count("bored_build")
			events.append({"kind": "bored_build", "person": p,
				"plan": plan_ids[int(r["index"])]})
		"house":
			_count("bored_house")
			events.append({"kind": "house", "person": p, "id": dw_ids[int(r["index"])]})
		"home":
			var h: Vector2i = ctx["home"]
			_count("bored_home")
			events.append({"kind": "home", "person": p, "gx": h.x, "gy": h.y})
		_:
			if int(r["bored"]) == BORED_RETRY:
				_count("bored_nothing")


# FUN_004d9f00's target: the nearest of the tribe's guard towers by
# cell_dist2 FROM HIM, its DOOR; else the reincarnation site (player+0x911).
# Null for neither. (The engine walks its tower list only while player+0xb85,
# the tower count, is non-zero — the same thing.)
func _home_cell_from(owner: int, here: Vector2i):
	var best = null
	var best_d := 0x0fffffff
	if buildings != null:
		for id in buildings.items:
			var b: Dictionary = buildings.items[id]
			if int(b["owner"]) != owner or int(b.get("subtype", 0)) != 4:
				continue
			var at := Vector2i(int(b["gx"]), int(b["gy"]))
			var d := cell_dist2(here, at)
			if d < best_d:
				var door: Vector2i = buildings.door_cell(b)
				best = door if door.x >= 0 else at
				best_d = d
	if best != null:
		return best
	if home_of.is_valid():
		var h: Vector2i = home_of.call(owner)
		if h.x >= 0:
			return h
	return null


# The engine's state number for one of ours: a stand record is state 19
# (state 1 while it waits for want of a slot, sub -1).
static func engine_state(p: Dictionary) -> int:
	var s = p.get("stand", null)
	if s != null:
		return 1 if int(s["sub"]) == -1 else 19
	return int(p.get("state", 0))


# =============================================================================
# THE HUT CALLS IN WHOEVER STANDS AT ITS DOOR — FUN_004055f0 @0x4055f0
# =============================================================================
#
# The dwelling's own think (building state 2, typerec flag 0x20, dispatched at
# 0x403561). Once in 16 of its turns, while `occupants + entries` (+0xa6 + +0xad) is short of
# its capacity, it looks at the 3x3 cells round the point ONE CELL OUT FROM
# ITS DOOR (FUN_004044b0, then FUN_004e6a70 by 0x200 along angle+0x200) and
# orders the first brave of its tribe standing there — settled in a standing
# slot (FUN_004f25b0: a state with stflags&8, not AI-drafted; speed 0;
# boredom counter past 16) — inside (FUN_0043b180, command 8). One per hut
# per 16 turns. A guard tower does the same for a COMPUTER player's
# non-braves, from its door cell alone. This is what fills a village's huts
# without a click: a newborn walks out to the door, stands, and is called
# back in. Docs: idle_movement.md §15.
const RECRUIT_BORED := 0x10        # `cmp word [+0x87], 0x10 ; jbe` (0x4059b1)
const RECRUIT_STEP := 0x200        # one cell, `push 0x200` (0x4056f1)
const RECRUIT_ORDER := [Vector2i(-1, 1), Vector2i(0, 1), Vector2i(1, 1),
	Vector2i(1, 0), Vector2i(1, -1), Vector2i(0, -1), Vector2i(-1, -1),
	Vector2i(-1, 0), Vector2i(0, 0)]


# The cells, in the order the loop at 0x40595c walks them. `door` is in
# engine units (512 a cell).
static func recruit_cells(door: Vector2i, angle: int, tower: bool) -> Array:
	if tower:
		return [Vector2i(((door.x & 0xffff) >> 9) & 127, ((door.y & 0xffff) >> 9) & 127)]
	var pt := Phys.move(door.x & 0xffff, door.y & 0xffff, (angle + 0x200) & 0x7ff,
		RECRUIT_STEP)
	var c := Vector2i(pt.x >> 9, pt.y >> 9)
	var out: Array = []
	for d in RECRUIT_ORDER:
		out.append(Vector2i(PopWorld.wrapc(c.x + d.x), PopWorld.wrapc(c.y + d.y)))
	return out


# One person, as the loop tests him. `v` is a plain view
# {owner, subtype, held, state, drafted, speed, bored, flag_e80}.
static func recruitable(v: Dictionary, owner: int, tower: bool) -> bool:
	if int(v["owner"]) != owner:
		return false
	var brave := int(v["subtype"]) == Person.M_PERSON_BRAVE
	if brave == tower:
		return false
	if bool(v.get("flag_e80", false)) or int(v.get("held", 0)) != 0:
		return false
	if not _stflag(int(v["state"]), STATEFLAG_AVAILABLE) or bool(v.get("drafted", false)):
		return false
	return int(v["speed"]) == 0 and int(v["bored"]) > RECRUIT_BORED


func recruit_view(p: Dictionary) -> Dictionary:
	var s = p.get("stand", null)
	return {"owner": int(p.get("owner", -1)), "subtype": int(p.get("subtype", 0)),
		"held": int(p.get("held", 0)), "state": engine_state(p),
		"drafted": bool(p.get("drafted", false)) \
			or (ai_claimed.is_valid() and bool(ai_claimed.call(p))),
		"speed": int(s.get("speed", -1)) if s != null else -1,
		"bored": int(s.get("bored", 0)) if s != null else 0}


# The live scan: the person this building calls in, or {} for nobody. The
# caller has already applied the building-side gates (Buildings.recruit_due).
func door_recruit(b: Dictionary, door: Vector2i) -> Dictionary:
	if people == null:
		return {}
	var tower := int(b.get("subtype", 0)) == 4
	for c in recruit_cells(door, int(b.get("angle", 0)), tower):
		for q in people.at_cell(c.x, c.y):
			if bool(q.get("dead", false)) or q.get("node") == null:
				continue
			if bool(q.get("ordered", false)) or int(q.get("to_hut", 0)) != 0:
				continue
			if recruitable(recruit_view(q), int(b.get("owner", -1)), tower):
				_count("hut_call")
				return q
	return {}


# --- verification: --idle-report N ---------------------------------------------
# "Do idle braves move?" as a number rather than an impression. Off unless Main
# turns it on; costs nothing otherwise. Counts what the machinery DID over the
# window and how far owner 0's followers travelled (Manhattan, engine units;
# a person with no engine position counts at his cell centre, so a walker's
# cell step reads as 512).
var track := false
var stats := {}


func _count(k: String, n := 1) -> void:
	if track:
		stats[k] = int(stats.get(k, 0)) + n


static func _where(p: Dictionary) -> Vector2i:
	var c := cell_centre(Vector2i(int(p["gx"]), int(p["gy"])))
	return Vector2i(int(p.get("px", c.x)), int(p.get("py", c.y)))


func _track_motion() -> void:
	for p in people.list:
		if int(p.get("owner", -1)) == Person.OWNER_NONE or bool(p.get("dead", false)):
			continue
		var st := int(p.get("subtype", 0))
		if st < Person.M_PERSON_BRAVE or st > Person.M_PERSON_SUPER_WARRIOR:
			continue
		var cur := _where(p)
		var last = p.get("rep_last", null)
		if last is Vector2i:
			var d := absi(Phys.s16(cur.x - (last as Vector2i).x)) \
				+ absi(Phys.s16(cur.y - (last as Vector2i).y))
			if d > 0:
				p["rep_dist"] = int(p.get("rep_dist", 0)) + d
		p["rep_last"] = cur


# One line per tribe that has followers: head count, how many are idle, how
# many hold a stand record and in which sub-states, how many moved at all
# (>= 0x30 units) and how many moved a cell or more, total distance in cells.
func report(tick: int) -> String:
	var lines: Array = []
	for o in range(4):
		var n := 0
		var idle := 0
		var standing := 0
		var moved := 0
		var far := 0
		var dist := 0
		var subs := {}
		for p in people.list:
			if int(p.get("owner", -1)) != o or bool(p.get("dead", false)):
				continue
			var st := int(p.get("subtype", 0))
			if st < Person.M_PERSON_BRAVE or st > Person.M_PERSON_SUPER_WARRIOR:
				continue
			n += 1
			if eligible(p) and not bool(p.get("ordered", false)):
				idle += 1
			if p.has("stand"):
				standing += 1
				var k := int(p["stand"]["sub"])
				subs[k] = int(subs.get(k, 0)) + 1
			var d := int(p.get("rep_dist", 0))
			dist += d
			if d >= 0x30:
				moved += 1
			if d >= 512:
				far += 1
			p["rep_dist"] = 0
		if n == 0:
			continue
		var keys := subs.keys()
		keys.sort()
		var sub_s: Array = []
		for k in keys:
			sub_s.append("%d:%d" % [k, int(subs[k])])
		lines.append("t%d n=%d idle=%d stand=%d subs={%s} moved=%d far=%d dist=%.1f" % [
			o, n, idle, standing, ",".join(sub_s), moved, far, float(dist) / 512.0])
	var ev: Array = []
	var ek := stats.keys()
	ek.sort()
	for k in ek:
		ev.append("%s=%d" % [k, int(stats[k])])
	stats = {}
	return "IDLE_REPORT tick=%d | %s | %s" % [tick, " | ".join(lines), " ".join(ev)]


func _fidget(p: Dictionary, s: Dictionary) -> void:            # sub 10
	var st := int(p["subtype"])
	var anim := int(FIDGET_ANIM.get(st, 0))
	if st != Person.M_PERSON_BRAVE and int(s["lay"]) > 1:
		anim = 0                                              # press-ups only alone
	if anim == 0:
		s["sub"] = 5
		return
	p["fanim"] = "fidget"
	p["fidget_anim"] = anim
	# 17.4: the timer is NOT the anim's own length. The compiler folded the
	# brave scratch record `[0x5a6adc]` (anim 0xa1 = VSTART record 712, 12
	# frames) into every subtype's code path, so timer = (sel3 + 1) * 12 + 1
	# with sel3 the NEW anim's selector byte +3 (0, 0, 1): 13 / 13 / 25 turns.
	# The warrior's (14 frames) and super warrior's (29 turns) press-ups are cut
	# short - faithful. A play that ends before the timer holds the stand row.
	s["timer"] = (int(FIDGET_SEL3.get(anim, 0)) + 1) * BRAVE_SCRATCH_FRAMES + 1
	s["fid_turn"] = 0
	s["fid_frames"] = maxi(1, int(anim_len.call(anim))) if anim_len.is_valid() \
		else BRAVE_SCRATCH_FRAMES
