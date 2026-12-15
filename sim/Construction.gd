extends RefCounted
#
# BUILDING CONSTRUCTION — the plan, its crew, and the wood.
#
# Decoded in docs/engine/construction.md. Pure simulation: nothing here knows
# what a scaffold looks like or how a brave walks. Main creates plans, drains
# the event list every turn and does the movement and visual halves.
#
# THE ONE IDEA WORTH KEEPING IN YOUR HEAD
# ---------------------------------------
# A BUILDING UNDER CONSTRUCTION IS TWO THINGS. The PLAN (thing type 9, think
# `FUN_004b81e0`) owns the site, the crew and the wood; the BUILDING (type 2)
# does not exist until a quarter of the wood is in, and then grows through four
# shapes. They cross-link (`plan[+0x92]`, `building[+0x82]`) and the plan
# outlives its own handover — it keeps fetching wood until the building is
# finished, then vanishes.
#
# That split is why "place a hut and it appears after 8 seconds" was never
# going to converge on the original. There is no timer anywhere in it. The
# progress bar is a WOOD COUNTER, and the same word becomes the finished
# building's hit points:
#
#     plan[+0x96]  wood delivered -> building[+0x96] hit points
#     typerec[+0x18] = 100   the shell appears
#     typerec[+0x1a] = WOOD_<type>   done   (300 for a hut, 800 for a temple)
#
# One brave carries `person_type[+0x10]` = 100, so a hut is three trips.
#
# WHAT IS OURS AND LABELLED. The plan's two-state machine, the seven job
# flags, the allocation counts, the stomp step, the four stages, the wood
# arithmetic and the abandon counter are all decoded to addresses below, and
# so (2026-10-12) is job 7's own machine, `FUN_00496750` — the hauler's ten
# steps, the 20-turn stroke, the tree's wood rule and its claims; see
# `_work_build` and docs/engine/construction.md §3.9. Job 8 (`FUN_00497030`,
# the stomp's 25-step machine) is decoded whole (decodes/mover.md §5.2) and
# is `_work_flatten`; job 9 (`FUN_00497690`, stand clear) and the handover's
# "a job-9 member at `+0xa8 == 6`" test (0x4b8817..0x4b884b) are decoded in
# construction.md §3.12 — see `_work_stand_clear` and `_site_complete`.
# With a People (the game) every job walks on engine positions with the
# generic mover (jobs 1, 2, 3, 4, 7, 8, 9; construction.md 3.14); the
# cell-level versions are the stand-ins for the unit tests with no People. A
# vehicle yard's wood run is job 7 on engine positions too (`yard_haul`; a
# yard record never enters `plans`, so the other jobs never see one). After
# completion the crew stand clear before the plan
# goes (`_finish_handover`, 0x4b8ec2).

const PopWorld = preload("res://sim/World.gd")
const PopBuildings = preload("res://sim/Buildings.gd")
const BuildingTypes = preload("res://sim/BuildingTypes.gd")
const Idle = preload("res://sim/Idle.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Person = preload("res://sim/Person.gd")
const WalkCast = preload("res://sim/WalkCast.gd")
const PersonMoverO = preload("res://sim/PersonMover.gd")
const WoodList = preload("res://sim/WoodList.gd")
const WoodListWorld = preload("res://sim/WoodListWorld.gd")
const EngineWalk = preload("res://sim/EngineWalk.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const Frost = preload("res://sim/Frost.gd")   # OURS: the Blizzard's half-rate gate

# --- plan state (+0x2c), the switch at 0x4b81f0 ------------------------------
const STATE_SITE := 1        # clear, shoo, stomp, fetch the first 100 wood
const STATE_BUILD := 2       # the shell is up; fetch the rest
const RB_GONE := 0x7f        # Buildings.STATE_GONE (not preloaded: Buildings preloads nothing of ours)

# --- crew jobs (person[+0x2d]), the dispatch at 0x4956ab ---------------------
#
# STORED IN A FIELD OF OUR OWN, `person["job"]`, and not in `state_sub` where
# the engine keeps it. The engine's crew hold COMMAND 6 and `+0x2d` is the job
# within that command; our people have no command layer, and
# `People.set_state` zeroes `state_sub` on every state change (People.gd:586) —
# so a job written there is wiped the first time a brave starts or stops
# walking, which is constantly.
#
# That is not hypothetical, it is the bug this note replaced: the whole crew
# read as busy-with-nothing, the allocator found no free workers, and the plan
# sat at wood 0 for 395 turns with every flag correctly raised. The tell was
# `evs=6` on the one turn allocation ran and `evs=0` on every later one — jobs
# handed out, and never handed back. When People grows the command layer this
# moves onto `state_sub`.
# The seven {needed, job} pairs the plan zeroes and refills at 0x4b8647 live in
# a 14-byte table at 0x5a80c0; the job numbers are the odd bytes of it.
const JOB_ARRIVE := 1        # just joined (command 6, 0x495642): he walks to the site
                             # (a carrier puts his wood DOWN at the door, 0x49581d)
const JOB_IDLE := 2          # on the crew, unassigned (0x4b8ab3 writes 2)
const JOB_CLEAR := 3         # fell the scenery standing on the footprint
const JOB_SHOO := 4          # move our own bystanders off it
const JOB_ENEMY := 5         # someone else's people are on it — NO HANDLER
const JOB_THING3 := 6        # a type-3 thing is on it     — NO HANDLER
const JOB_BUILD := 7         # fetch wood and hammer it in
const JOB_FLATTEN := 8       # stomp the pad level
const JOB_STAND_CLEAR := 9   # get off the footprint and wait

# Jobs 5 and 6 have flag counters and their handlers (0x495854, 0x495858) are
# three-instruction stubs that just return to job 2. The flags still BLOCK
# completion (the all-clear test at 0x4b87fc includes them), so a plan sited on
# an enemy's people waits forever and no crew member can do anything about it.
# That is the engine's behaviour, not an omission here.
const JOB_NO_HANDLER := [JOB_ENEMY, JOB_THING3]

# --- clocks (all on the plan's own +0x2e, not the world turn) ----------------
const CREW_FORM_NEAR := 0x70 + 0x600   # FUN_00432da0(pos, 0x70, pt, 0x600) at 0x4957e7
const ALLOC_MASK := 0xf      # job allocation, 1 turn in 16   0x4b8616/0x4b8cec
const ABANDON_MASK := 0x7f   # the abandon counter, 1 in 128  0x4b8b27
const ABANDON_LIMIT := 50    # past 50 the plan cancels       0x4b8b3f

# --- site preparation --------------------------------------------------------
# "more than 1 unit off the pad altitude" — `0x4b86bc`-`0x4b86f3`.
const FLATTEN_TOLERANCE := 1
# Building type 10 never needs flattening: the flag is forced 0 at 0x4b867c.
const NO_FLATTEN_SUBTYPE := 10
# Every job takes ONE worker except FLATTEN, which takes `typerec[+0x1f]`, and
# CLEAR, which takes half that for a scenery item flagged 0x10 (0x4b88b1,
# 0x4b88d9).
const WORKERS_PER_JOB := 1

# --- the build phase --------------------------------------------------------
# `n = max(1, crew/2) - (crew already in job 7)`, then clamped to the wood
# still owed (0x4b8c79-0x4b8c8f, 0x4b8e4a, 0x4b8e4e).
const BUILD_CREW_DIVISOR := 2

# --- trees, as a wood source ------------------------------------------------
# `FUN_004a7860`'s src switch reads `scenery[+0x84]` for a thing of type 5, and
# constant.dat names TREE1..6_WOOD_VALUE (400 each). Both are decoded; what is
# OURS is the bookkeeping — cell -> value dictionaries rather than a thing pool.
const TREE_WOOD_DEFAULT := 400
const TREE_GROW_DEFAULT := 2         # TREEn_WOOD_GROW, typerec +6 (0x5a79b6)
const TREE_DORMANT_DEFAULT := 4000   # TREEn_DORMANT_TIME, typerec +8 (0x5a79b8)

# --- a forest GROWS BACK (decoded 2026-10-12, docs/engine/construction.md §3.9)
# GROWTH, FUN_004a6f40 (every scenery think, 0x4a64b9): one turn in sixteen of
# the tree's own counter (a test of +0x2e against 0xf), a wood type (`typerec[+0x14] &
# 5`) below its max gains `+0x86` — set at creation to TREEn_WOOD_GROW (2) —
# through FUN_004a79f0, which also re-scales the model. At the max `+0x86` is
# re-armed from the type instead. 100 -> 400 is 150 ticks = 2400 turns.
const TREE_GROW_MASK := 0xf
# THE STUMP, FUN_004a8370 (scenery 0x11's think). FUN_004a79f0 pushes {class 5,
# the tree's subtype, the dormant time} and FUN_004a5ef0 case 0x11 copies them
# to `+0x68/+0x6a/+0x6c` (the stump is never drawn: `+0x35 |= 0x10`). Each
# turn `if (--[+0x6c] < 1)`: FUN_004a8440 looks for a spot and, found, a new
# tree of the SAME subtype is made there with `+0x86` = its grow, wood 0 and
# then FUN_004a79f0(tree, 100, -1) — so it comes back at 100 — and the stump
# is deleted; not found (or the create failed), `+0x6c = 0x100` and it tries
# again in 256 turns.
const TREE_REGROW_WOOD := 100
const TREE_REGROW_RETRY := 0x100
# FUN_004a8440's search: the ring walker FUN_0049a2f0(2, angle 0, rings 0..16)
# over data/MWSEARCH.DAT (sim/Idle.gd `rings()`, the file computed), taking the
# FIRST cell that is solid ground (`[0x5aa328 + 14*class] & 1`, 0x4a8508),
# carries none of cell flags 0x10606 (0x4a8516: 0x200 a building, 0x400 a
# planned site, 0x2 OBSTACLE, 0x4 the level's NO_ENTRY layer, 0x10000 a
# reincarnation disc — all modelled), holds no class-5 thing but stumps (0x11,
# 0x4a855e) and no class-10 subtype-0x10 thing — a GUARD POST FIRE — unless
# `[0x89c661] & 8` (multiplayer, never set here; 0x4a8565..0x4a8570) on the
# cell's +6 thing list, and passes
# FUN_00518200(cell centre, 0) == 0 (0x4a85dd). That last test, read
# 2026-10-13: 1 for flag 0x200, 2 for 0x4, 4 for a class without the land bit,
# 3 unless all four of the cell's half-cells are set in the CURRENT slope mask
# `[0x96aa74]` — outside a route search always mask A, corner spread <= 384
# (docs/engine/pathfinding.md) — else 0. So a stump on a cliff regrows on the
# next flat cell out. Ring 0 is the stump's own cell, so a clearing grows back
# where it was unless something now stands there.
const TREE_REGROW_RINGS := 16

# `FUN_004a79f0 @0x4a79f0` — every change to a tree's wood. Below 100
# (a signed compare against 0x64, at-or-above keeps it, at 0x4a7a4a) the tree is DELETED (`FUN_004ef180` at
# 0x4a7b45) and, for a scenery type whose `[0x5a79b8 + 24*t]` is set — every
# tree, TREEn_DORMANT_TIME = 4000 — a DORMANT TREE (scenery 0x11, created through 0x4ed8a0 with arguments 0x11 and 5
# at 0x4a7aef) takes its place with that timer, cut to
# 5/8 (a shift right by 1 plus a shift right by 3, 0x4a7a97) when the chopper's tribe is a computer one.
# Above it the drawn scale is `base/6 + (base - base/6) * wood / max`
# (0x4a7aff..0x4a7b3e, `idiv` truncating both times) — see `tree_scale`.
const TREE_DIES_BELOW := 100
const TREE_SCALE_DIVISOR := 6
# `FUN_004a8e20 @0x4a8e20` — a hauler CLAIMS the tree he walks to: claims
# `+0x31` count up to `max(1, wood / 100)` (a signed 16-bit divide by 0x64 at
# 0x4a8e43), at which the tree is FULL (`+0x10 |= 0x100000`) and the wood search
# skips it (`FUN_004a8e10`: a byte test of +0x12 against 0x10). Every claim re-arms a
# 64-turn lease (a byte store of 0x40 to +0x32 at 0x4a8e32); the scenery think
# (0x4a6628..0x4a6650) counts it down, clears FULL at 1, then hands the claims
# back one a turn. A chop clears FULL and returns one claim (0x4a7a37/0x4a7a45).
const TREE_LEASE_TURNS := 0x40

var plans := {}              # id -> plan Dictionary
var events: Array = []
# Main's vehicle finders for the crew's routed walks (EngineWalk.route_step):
# (kind, cell, person) -> V or null; (V, person) -> bool; (person) -> bool.
var route_find: Callable = Callable()
var route_board: Callable = Callable()
var route_check: Callable = Callable()
var types = null
var trees := {}              # Vector2i -> wood remaining
var tree_claims := {}        # Vector2i -> claims (+0x31)
var tree_lease := {}         # Vector2i -> lease countdown (+0x32)
var tree_full := {}          # Vector2i -> true while FULL (+0x10 & 0x100000)
var tree_type := {}          # Vector2i -> scenery subtype 1..6 (+0x2b)
var tree_grow := {}          # Vector2i -> +0x86, the wood a growth tick adds
# THE TYPE-9 CREATION COUNTER `byte [0x96eac1 + 9]` (sim/ThingPhase.gd,
# FUN_004ed8a0 0x4eda23..0x4eda35): every plan — any player's, a repair or an
# upgrade shell — starts its turn counter `+0x2e` at this counter's value and
# the counter moves on (type 9 has no 0x10 flag). The plan's gates test
# `+0x2e`, so a plan's census phase is set by how many plans were made before
# it (ai_build_order.md 4.12). `p["p2e0"]`, `plan_phase(p)`.
var plan_phase_ctr := preload("res://sim/ThingPhase.gd").new()
var tree_phase := {}         # Vector2i -> +0x2e, the tree's own turn counter
var stumps := {}             # Vector2i -> {"subtype", "time"}: scenery 0x11
# THE TYPE-5 CREATION COUNTER `byte [0x96eac1 + 5]` (DECODED, ai_worship_residue.md
# §9): FUN_004ed8a0 seeds every new thing's `+0x2e` from its type's counter and
# then advances it (0x4eda23..0x4eda35), so every SCENERY thing - trees, plants,
# stumps, wood piles, heads, rocks - draws from this one, level-loaded things
# first in file order. Zeroed at level set-up (0x42bfe7). `scenery_phase()`.
var _tree_seq := 0
# (owner) -> bool: the player is a computer (`[0x89dde7 + owner*0xc65] == 1`),
# which cuts a felled tree's dormant time to 5/8. Unset: nobody is.
var owner_is_computer: Callable = Callable()
# (cell) -> bool: something the sim here cannot see stands on `cell` and vetoes
# a regrowth there (a stone head — scenery). Unset: nothing does.
var scenery_at: Callable = Callable()
# PLANTS (scenery 7/8): cell -> {"sub", "seq"}. They are food (row flag 1) but
# set no OBSTACLE bit, so only a wild man standing the right way on an obstacle
# cell ever bites one, and the bite deletes it for good (max wood 100, dormant
# 0: idle_movement.md 8.7.14 (c)). `seq` is list order on the cell, shared
# with `tree_seq` so "the first food scenery on the list" is well defined.
var plants := {}
var tree_seq := {}
var on_plant_gone: Callable = Callable()   # (cell) -> void
# Called with (cell, wood_left, felled) whenever a tree loses wood, so the
# renderer can shrink or remove its model — one seam for every chopper.
var on_tree_wood: Callable = Callable()
# (from: Vector2i, to: Vector2i) -> bool. Main answers with its route planner;
# unset (the tests), every tree is reachable.
var reachable: Callable = Callable()
# (cell) -> bool: a Guard Post fire (thing 10/0x10) stands on `cell`
# (sim/GuardPost.gd fire_at). A regrowth skips it (0x4a856d). Unset: none.
var post_fire_at: Callable = Callable()
# THE PLAN RE-CHECK (docs/engine/decodes/damaged_ground.md §4, DECODED).
# `(plan) -> int`: Placement.plan_recheck over the live game - FUN_0044ee50 on
# every marker cell, the plan's own id ignored; 0 = the site still holds. Main
# sets it; unset (the tests), a moved plan is never re-checked.
var recheck: Callable = Callable()
# FUN_004e9e80 for a crew member's routed walk: `(member, point) -> void`. Main
# answers (`_crew_route_walk`): the goal swap onto a building's door and the
# planner. Unset (the tests): the walk stays straight.
var route_walk: Callable = Callable()
# ON since the job-8 clear was decoded (0x4974c3, `clear_ground_moved`): a
# crew's own stomps flag its plan through FUN_0044f2f0 and the stomper wipes
# the bit at once, so levelling never re-checks its own plan. Without that
# clear the computer player abandoned ~1 plan in 4 as "too steep" on hillsides
# (damaged_ground.md §4, §7). The switch stays so the mechanism can be A/B'd.
const PLAN_RECHECK_DEFAULT := true
var recheck_enabled := PLAN_RECHECK_DEFAULT


# FUN_0044f2f0(flags & 1, centre, r): "the ground moved" reaches a PLAN through
# the id its marker cells carry (`cell[+8] & 0x3ff`, stamped by mode 2 on mask
# bit 0x01 cells only): for each block cell (x, y) the engine ORs bit 4 into
# the thing named on (x, y), (x, y-1), (x-1, y-1) and (x-1, y)
# (0x44f3f9..0x44f4fb), and into every thing on the block cell's list
# (0x44f3b6) - the plan thing sits on its anchor cell. So a plan is flagged
# when a marker cell lies in [cx-r-1, cx+r] x [cy-r-1, cy+r] or its anchor in
# the block. Only a state-1 plan reads the bit (FUN_004b8470's head); the cells
# lose the id at mode 4, when the shell rises.
func notify_ground_moved(cx: int, cy: int, radius: int, buildings = null) -> void:
	if not recheck_enabled:
		return
	if buildings != null:
		_buildings = buildings
	for id in plans:
		var p: Dictionary = plans[id]
		if int(p["state"]) != STATE_SITE or bool(p.get("repair", false)):
			continue
		if bool(p.get("moved", false)):
			continue
		var gx := int(p["gx"])
		var gy := int(p["gy"])
		var hit := absi(PopWorld.wrap_delta(cx, gx)) <= radius \
			and absi(PopWorld.wrap_delta(cy, gy)) <= radius
		if not hit:
			for m in _marker_cells(p):
				var ddx := PopWorld.wrap_delta(cx, m.x)    # m.x - cx, wrapped
				var ddy := PopWorld.wrap_delta(cy, m.y)
				if ddx >= -radius - 1 and ddx <= radius and ddy >= -radius - 1 and ddy <= radius:
					hit = true
					break
		if hit:
			p["moved"] = true            # plan[+0x0c] |= 4


# FUN_00497030 step 9, 0x4974c3: `and dword [ebx+0xc], 0xfffffffb` with ebx =
# the stomper's plan (`[0x890390 + person[+0x89]*4]`), straight after the
# stomp's FUN_0044fde0(.., notify 1) has flagged the 3x3 round the cell. The
# plan's own crew therefore never sets off its re-check; only a neighbouring
# crew's stomp or another land edit does. Every other `and [reg+0xc], ~4` in
# the exe clears the thinking thing's OWN bit after a reseat (damaged_ground.md
# §4.1).
func clear_ground_moved(plan_id: int) -> void:
	if plans.has(plan_id):
		plans[plan_id]["moved"] = false


# One stomp's notification as the engine orders it: FUN_0044fde0's tail
# FUN_0044f2f0(1, cell, 1, -1) flags everything round the cell (plans through
# notify_ground_moved), then 0x4974c3 clears the stomper's own plan. Held to the
# exe by oracle `stomp_clear`. A stomp on a cell already at the pad moves
# nothing and FUN_0044fde0 returns before notifying (`iVar7 == 0`), but the
# clear still runs: it does not depend on the stomp's result.
func stomp_notify(plan_id: int, gx: int, gy: int, buildings, moved := true) -> void:
	if moved and buildings != null:
		buildings.notify_ground_moved(gx, gy, 1)
	clear_ground_moved(plan_id)


# The plan's MARKER cells (SHAPES mask bit 0x01) - where mode 2 stamped its id.
func _marker_cells(p: Dictionary) -> Array:
	var out: Array = []
	var offs: Array = []
	if _buildings != null and String(p.get("model", "")) != "":
		offs = _buildings.marker_offsets(String(p["model"]), int(p.get("angle", 0)))
	if offs.is_empty():
		out.append(Vector2i(int(p["gx"]), int(p["gy"])))
		return out
	for o in offs:
		out.append(Vector2i(PopWorld.wrapc(int(p["gx"]) + int(o[0])),
			PopWorld.wrapc(int(p["gy"]) + int(o[1]))))
	return out


# sim/SceneryFire.gd — which trees are burning (no growth in state 5), and
# job 3's FUN_004a7b60.
var fire = null
# sim/WoodPiles.gd — the other wood source the hauler's search accepts (scenery
# row flag 4, the bit the trees carry: `[0x5a79c4 + 24*11]` = 0x64).
var piles = null

var _next_id := 1
var _constants = null
var _rng := 0x2545f491       # `_wander_cell`'s LCG: the no-People unit-test stand-in only (play runs `_wander_free`)
var _world = null            # the last turn's world, for `delivery_cell`
# WEAK back-reference # the last turn's People: the mover the free-walking jobs use: the owner holds this object, so a strong
# ref here is a cycle RefCounted never frees (2026-11-18 leak hunt). A
# non-Object (a test's stand-in) is held strongly.
var __people_w: WeakRef = null
var __people_s = null
var _people:
	get: return __people_w.get_ref() if __people_w != null else __people_s
	set(v):
		if v is Object:
			__people_w = weakref(v)
			__people_s = null
		else:
			__people_w = null
			__people_s = v
# WEAK back-reference # ...and Buildings: the footprint's SHAPES mask bits: the owner holds this object, so a strong
# ref here is a cycle RefCounted never frees (2026-11-18 leak hunt). A
# non-Object (a test's stand-in) is held strongly.
var __buildings_w: WeakRef = null
var __buildings_s = null
var _buildings:
	get: return __buildings_w.get_ref() if __buildings_w != null else __buildings_s
	set(v):
		if v is Object:
			__buildings_w = weakref(v)
			__buildings_s = null
		else:
			__buildings_w = null
			__buildings_s = v
# subtype -> *_SPEED word (Main fills it from constants; the walk roll's base)
var speed_base := {}


# THE SITE WOOD LIST (sim/WoodList.gd, the region cache 0x93a7a0; decoded in
# docs/engine/decodes/wood_list.md). One cache for the level: every plan's job-7
# hauler and every upgrading hut asks it where to go. `wood_world` answers its
# questions of this project's modules (sim/WoodListWorld.gd). Main sets
# `wood_list_external` and ticks the scheduler itself, before any think (turn
# step 4, FUN_00493af0 at 0x4ec7bb); a bare Construction (the unit tests) ticks
# it at the head of its own `turn`.
var wood_list = null
var wood_world = null
var wood_list_external := false
static var wl_trace := false         # `--wl-debug`: one WL_FETCH line per hauler query


func _init(constants = null, building_types = null) -> void:
	_constants = constants
	types = building_types
	if types == null:
		types = BuildingTypes.new()
		types.load_file()
	wood_world = WoodListWorld.new(self)
	wood_list = WoodList.new(wood_world)


func has_data() -> bool:
	return types != null and types.has_data()


# --- trees ------------------------------------------------------------------

# A tree is created FULL: FUN_004a67d0 sets `+0x86` to the type's grow and
# calls FUN_004a79f0(tree, typerec[+4], -1) from zero.
func add_tree(gx: int, gy: int, wood := -1, subtype := 1) -> void:
	var c := Vector2i(PopWorld.wrapc(gx), PopWorld.wrapc(gy))
	if wood < 0:
		wood = tree_const("WOOD_VALUE", subtype, TREE_WOOD_DEFAULT)
	trees[c] = wood
	tree_type[c] = subtype
	tree_grow[c] = tree_const("WOOD_GROW", subtype, TREE_GROW_DEFAULT)
	tree_seq[c] = arrive_stamp()
	tree_phase[c] = scenery_phase()


func add_plant(gx: int, gy: int, subtype := 7) -> void:
	var c := Vector2i(PopWorld.wrapc(gx), PopWorld.wrapc(gy))
	plants[c] = {"sub": subtype, "seq": arrive_stamp()}
	scenery_phase()


# A type-5 thing is created: its `+0x2e` (the counter's value) and the counter
# advanced. Called for things this module does not keep too (piles, heads).
func scenery_phase() -> int:
	var v := _tree_seq & 0xff
	_tree_seq += 1
	return v


# FUN_004a79f0(plant, -1, -1): a plant is created at its max wood (100), one
# bite takes it to 99 < 100 and it is deleted; dormant time 0, so nothing regrows.
func eat_plant(c: Vector2i) -> void:
	c = Vector2i(PopWorld.wrapc(c.x), PopWorld.wrapc(c.y))
	if not plants.has(c):
		return
	plants.erase(c)
	if on_plant_gone.is_valid():
		on_plant_gone.call(c)


# THE CELL'S THING LIST, across kinds. FUN_004ee470 (place) and FUN_004ee580
# (relink, only when the cell changes) both push a thing on the HEAD of the
# cell's list (mover.md 6.2), so the list is newest ARRIVAL first. Every tree,
# plant and pile carries the stamp of its arrival on its cell (`tree_seq`,
# `plants[c]["seq"]`, a pile's `arr` - WoodPiles.arrive_fn), and the lists
# below sort on it. A level's things are created in file order, so the last of
# them on a cell heads its list. The dormant tree (scenery 0x11) is never on a
# list: its create, FUN_004a5ef0 case 0x11 (0x4a6134..0x4a618e), does not call
# FUN_004ee470, where the trees' FUN_004a67d0 does (0x4a683b).
# The stamp is ThingOrder's cell-link serial, the one People and Vehicles
# stamp in "link", so scenery orders against them too.
func arrive_stamp() -> int:
	return ThingOrder.link_stamp()


# The type-5 things on a cell in list order, as {"key", "sub", "arr"}: a
# tree's key is its cell (Vector2i), a plant's Vector3i(x, y, 7), a pile's its
# id. (Other scenery - heads, rocks, totems - is not kept here; it sets the
# OBSTACLE bit, so no plan can be placed over it.)
func cell_scenery(c: Vector2i) -> Array:
	c = Vector2i(PopWorld.wrapc(c.x), PopWorld.wrapc(c.y))
	var out: Array = []
	if trees.has(c) and int(trees[c]) > 0:
		out.append({"key": c, "sub": int(tree_type.get(c, 1)), "arr": int(tree_seq.get(c, 0))})
	if plants.has(c):
		out.append({"key": Vector3i(c.x, c.y, 7), "sub": int(plants[c]["sub"]),
			"arr": int(plants[c]["seq"])})
	if piles != null:
		for id in piles.at_cell(c):
			out.append({"key": int(id), "sub": 11, "arr": int(piles.piles[id].get("arr", id))})
	out.sort_custom(func(a, b): return int(a["arr"]) > int(b["arr"]))
	return out


# The scenery this module knows on a cell, in list order (newest arrival
# first): {"t": [5, subtype], "seq", "kind": "tree" | "plant"}.
func scenery_list_at(c: Vector2i) -> Array:
	var out: Array = []
	if trees.has(c) and int(trees[c]) > 0:
		out.append({"t": [5, int(tree_type.get(c, 1))], "seq": int(tree_seq.get(c, 0)), "kind": "tree"})
	if plants.has(c):
		out.append({"t": [5, int(plants[c]["sub"])], "seq": int(plants[c]["seq"]), "kind": "plant"})
	out.sort_custom(func(a, b): return int(a["seq"]) > int(b["seq"]))
	return out


# TREEn_<name> for scenery subtype n (1..6): the scenery type table at
# 0x5a79b0, stride 24, as constant.dat patches it through the binding table.
func tree_const(name: String, subtype: int, fallback: int) -> int:
	if _constants == null:
		return fallback
	return _constants.geti("TREE%d_%s" % [clampi(subtype, 1, 6), name], fallback)


func tree_wood(gx: int, gy: int) -> int:
	return int(trees.get(Vector2i(PopWorld.wrapc(gx), PopWorld.wrapc(gy)), 0))


# The nearest tree with wood left, or (-1, -1). Toroidal, like every other
# distance in the simulation.
func nearest_tree(gx: int, gy: int) -> Vector2i:
	var best := Vector2i(-1, -1)
	var best_d := 1 << 30
	for c in trees:
		if int(trees[c]) <= 0:
			continue
		var dx: int = PopWorld.wrap_delta(gx, c.x)
		var dy: int = PopWorld.wrap_delta(gy, c.y)
		var d: int = dx * dx + dy * dy
		if d < best_d:
			best_d = d
			best = c
	return best


# `FUN_004a7860(tree, chopper, amount)` with its tree arm `FUN_004a79f0`: take
# up to `amount` (the caller passes the chopper's free hands, the mover's dst
# clamp) and return what was taken. Below TREE_DIES_BELOW the tree goes — a
# 400 tree gives four full loads (300, 200, 100, then 0), and one a tornado has
# whittled to 150 dies with 50 still on it, which is the engine's arithmetic
# and not a loss we invented.
# `owner` is FUN_004a79f0's third argument: the chopper's tribe, or -1 (a fire,
# a tornado) — only a computer tribe's chop shortens the stump's wait.
func take_wood(c: Vector2i, amount: int, owner := -1) -> int:
	c = Vector2i(PopWorld.wrapc(c.x), PopWorld.wrapc(c.y))
	var have := tree_wood(c.x, c.y)
	var take := mini(amount, have)
	if take <= 0:
		return 0
	tree_delta(c, -take, owner)
	return take


# `FUN_004a79f0(tree, delta, owner)` itself, on the bookkeeping: the new wood,
# a loss's FULL clear and returned claim, and below 100 the tree deleted with
# its dormant successor queued. The axe (take_wood), the burn's 4 a turn
# (sim/SceneryFire.gd) and its `5 - wood` expiry all come through here.
func tree_delta(c: Vector2i, delta: int, owner := -1) -> void:
	c = Vector2i(PopWorld.wrapc(c.x), PopWorld.wrapc(c.y))
	if not trees.has(c):
		return
	var have := int(trees[c])
	var st := int(tree_type.get(c, 1))
	var maxw := tree_const("WOOD_VALUE", st, TREE_WOOD_DEFAULT)
	var computer := owner >= 0 and owner_is_computer.is_valid() \
		and bool(owner_is_computer.call(owner))
	var r := tree_wood_change(have, delta, maxw, int(tree_claims.get(c, 0)), 1,
		tree_const("DORMANT_TIME", st, TREE_DORMANT_DEFAULT), computer, st)
	var left := int(r["wood"])
	trees[c] = left
	if delta < 0:
		# 0x4a7a37 / 0x4a7a45: a wood LOSS clears FULL and hands back a claim.
		tree_full.erase(c)
	tree_claims[c] = int(r["claims"])
	var felled := bool(r["deleted"])
	if felled:
		_forget_tree(c)
		if bool(r["dormant"]):
			# The stump is a thing too: FUN_004ed8a0(5, 0x11) at 0x4a7aef.
			stumps[c] = {"subtype": st, "time": int(r["dormant_time"]),
				"phase": scenery_phase()}
	if on_tree_wood.is_valid():
		on_tree_wood.call(c, 0 if felled else left, felled)


# FUN_004ef180 on a tree — gone outright, NO dormant successor: what a burn
# that runs out its timer without the spy's flag does (FUN_004a7bd0, 0x4a7cfe).
func remove_tree(c: Vector2i) -> void:
	c = Vector2i(PopWorld.wrapc(c.x), PopWorld.wrapc(c.y))
	if not trees.has(c):
		return
	_forget_tree(c)
	if on_tree_wood.is_valid():
		on_tree_wood.call(c, 0, true)


func _forget_tree(c: Vector2i) -> void:
	trees.erase(c)
	tree_claims.erase(c)
	tree_lease.erase(c)
	tree_full.erase(c)
	tree_type.erase(c)
	tree_grow.erase(c)
	tree_phase.erase(c)
	tree_seq.erase(c)


# The drawn scale `FUN_004a79f0` stores in `scenery[+0x68]` (0x4a7b3e) for a
# model whose base scale is `base`: both divisions are `idiv`, so they truncate
# toward zero — held to the engine by test_engine_oracle.
static func tree_scale(base: int, wood: int, maxwood: int) -> int:
	var low: int = base / TREE_SCALE_DIVISOR
	return (base - low) * wood / maxi(1, maxwood) + low


# The whole of `FUN_004a79f0(tree, delta, owner)` as arithmetic, so the
# oracle can hold it to the engine case for case: the new wood (floored at 0,
# capped at the type's max — 0x4a7a09, 0x4a7a23), the claim a loss hands back,
# whether the tree is deleted (< 100) and replaced by a dormant one (with the
# DORMANT_TIME, 5/8 of it for a computer chopper), and the drawn scale when it
# survives. Subtype 11 (the wood pile) dies without a dormant successor
# (a compare with 0xb at 0x4a7a4f), as does any type whose dormant time is 0.
static func tree_wood_change(wood: int, delta: int, maxwood: int, claims: int,
		base: int, dormant_time: int, computer: bool, subtype := 1) -> Dictionary:
	var w := maxi(0, wood + delta)
	w = mini(w, maxwood)
	var c := claims
	if delta < 0 and c > 0:
		c -= 1
	var out := {"wood": w, "claims": c, "deleted": false, "dormant": false,
		"dormant_time": 0, "scale": -1}
	if w < TREE_DIES_BELOW:
		out["deleted"] = true
		if subtype != 11 and dormant_time != 0:
			var dt: int = dormant_time
			if computer:
				dt = (dt >> 1) + (dt >> 3)
			out["dormant"] = true
			out["dormant_time"] = dt
	else:
		out["scale"] = tree_scale(base, w, maxwood)
	return out


# `FUN_004a8e10` — the search's "may I go to this one": not FULL.
func tree_available(c: Vector2i) -> bool:
	return tree_wood(c.x, c.y) > 0 and not bool(tree_full.get(c, false))


# `FUN_004a8e20` — claim it for the walk there.
func claim_tree(c: Vector2i) -> void:
	if bool(tree_full.get(c, false)) or tree_wood(c.x, c.y) <= 0:
		return
	tree_lease[c] = TREE_LEASE_TURNS
	var n: int = maxi(1, tree_wood(c.x, c.y) / 100)
	tree_claims[c] = int(tree_claims.get(c, 0)) + 1
	if int(tree_claims[c]) >= n:
		tree_full[c] = true


# The lease, from the scenery think's tail (0x4a6628..0x4a6650): down to 1,
# where FULL clears; at 1 the claims are handed back one a turn, and with none
# left the lease ends.
func _tree_turn(world = null, buildings = null) -> void:
	_tree_grow_turn()
	_stump_turn(world, buildings)
	for c in tree_lease.keys():
		var t := int(tree_lease[c])
		if t >= 2:
			t -= 1
			tree_lease[c] = t
			if t == 1:
				tree_full.erase(c)
		elif int(tree_claims.get(c, 0)) == 0:
			tree_lease.erase(c)
		else:
			tree_claims[c] = int(tree_claims[c]) - 1


# FUN_004a6f40's growth tick, every tree every turn. ORDER DECODED: the thing
# loop increments the byte at t+0x2e immediately BEFORE each think (0x4ec8b3,
# 0x4ec931; ai_worship_residue.md §9), so the test of +0x2e against 0xf reads the
# value AFTER this turn's increment: a tree seeded k grows first on the turn
# its counter reaches the next multiple of 16.
func _tree_grow_turn() -> void:
	for c in trees.keys():
		var ph := (int(tree_phase.get(c, 0)) + 1) & 0xff
		tree_phase[c] = ph
		if (ph & TREE_GROW_MASK) != 0:
			continue
		# A BURNING tree is in scenery state 5, whose think (FUN_004a7bd0) is
		# not FUN_004a6f40 — it does not grow while it burns.
		if fire != null and fire.is_burning(c):
			continue
		var st := int(tree_type.get(c, 1))
		var maxw := tree_const("WOOD_VALUE", st, TREE_WOOD_DEFAULT)
		var w := int(trees[c])
		if w >= maxw:
			tree_grow[c] = tree_const("WOOD_GROW", st, TREE_GROW_DEFAULT)
			continue
		var r := tree_wood_change(w, int(tree_grow.get(c, TREE_GROW_DEFAULT)), maxw,
			int(tree_claims.get(c, 0)), 1, 0, false, st)
		trees[c] = int(r["wood"])
		if on_tree_wood.is_valid():
			on_tree_wood.call(c, int(r["wood"]), false)


# FUN_004a8370, every stump every turn.
func _stump_turn(world, buildings) -> void:
	for c in stumps.keys():
		var d: Dictionary = stumps[c]
		d["time"] = int(d["time"]) - 1
		if int(d["time"]) >= 1:
			continue
		var spot := regrow_spot(c, world, buildings)
		if spot.x < 0:
			d["time"] = TREE_REGROW_RETRY
			continue
		stumps.erase(c)
		var st := int(d["subtype"])
		add_tree(spot.x, spot.y, 0, st)
		var maxw := tree_const("WOOD_VALUE", st, TREE_WOOD_DEFAULT)
		trees[spot] = int(tree_wood_change(0, TREE_REGROW_WOOD, maxw, 0, 1, 0,
			false, st)["wood"])
		events.append({"kind": "tree_regrow", "cell": spot, "subtype": st,
			"wood": int(trees[spot]), "stump": c})
		wl_insert(wood_world.tree_id(spot))      # FUN_004a61ac -> FUN_00494f50


# (cell: Vector2i) -> bool: cell bit 0x10000, inside a reincarnation site's disc.
var reinc_disc_at: Callable = Callable()


# FUN_004a8440's spot: the first cell of rings 0..16 round `c` that a tree may
# stand on, or (-1, -1). See TREE_REGROW_RINGS for what is and is not tested.
func regrow_spot(c: Vector2i, world, buildings) -> Vector2i:
	var planned := planned_site_cells()       # cell flag 0x400
	for o in Idle.walk(0, TREE_REGROW_RINGS, 0):
		var n := Vector2i(PopWorld.wrapc(c.x + o.x), PopWorld.wrapc(c.y + o.y))
		if world != null and not world.is_walkable(n.x, n.y):
			continue
		if buildings != null and buildings.blocks_cell(n.x, n.y):
			continue
		# FUN_004a8440's `& 0x10606` includes 0x4, the level's NO_ENTRY fence.
		if world != null and world.no_entry_at(n.x, n.y):
			continue
		if planned.has(n) or trees.has(n):
			continue
		if scenery_at.is_valid() and bool(scenery_at.call(n)):
			continue
		# FUN_004a8440's flag test also carries cell bit 0x2 (OBSTACLE, a tree,
		# stone head, pillar or rock on the cell: FUN_0044fad0) and 0x10000
		# (REINCARN_SITE: any tribe's reincarnation disc, FUN_0044ff80) —
		# construction.md 3.12.
		if world != null and world.has_method("obstacle_flag") and world.obstacle_flag(n.x, n.y):
			continue
		if reinc_disc_at.is_valid() and bool(reinc_disc_at.call(n)):
			continue
		# 0x4a8565..0x4a8572: a type-10 subtype-0x10 thing (the Guard Post
		# fire) on the cell refuses it, outside multiplayer (`[0x89c661] & 8`).
		if post_fire_at.is_valid() and bool(post_fire_at.call(n)):
			continue
		# FUN_00518200's slope arm: all four of the cell's half-cell bits
		# in mask A (EnginePhysics.cell_mask_ok).
		if world != null and not Phys.cell_mask_ok(world, n.x, n.y):
			continue
		return n
	return Vector2i(-1, -1)


# --- creating and cancelling a plan -----------------------------------------

# `FUN_004b9190` mode 2 (0x4b92a4) — the placement command. The plan starts in
# state 1 with no crew, no wood and the site's own footprint.
# `model` is the mesh whose SHAPES footprint the site takes, and it is passed
# in rather than looked up: the model->subtype mapping lives in Main with the
# rest of the art, and docs/formats/building-footprints.md is keyed by model.
# With no model (or no footprints.json) the site is the single origin cell,
# which is exactly the degenerate case CLAUDE.md warns about — the flatten flag
# would then measure one cell against itself and always read clear — so
# `footprint_cells` reports what it got and the tests pin the 3x3.
func place(subtype: int, gx: int, gy: int, angle := 0, owner := 0,
		buildings = null, model := "") -> int:
	var id := _next_id
	_next_id += 1
	var cells: Array = []
	if buildings != null and model != "":
		for off in buildings.footprint_offsets(model, angle):
			cells.append(Vector2i(PopWorld.wrapc(gx + int(off[0])),
				PopWorld.wrapc(gy + int(off[1]))))
	if cells.is_empty():
		cells.append(Vector2i(PopWorld.wrapc(gx), PopWorld.wrapc(gy)))
	var sea_ok := {}
	if buildings != null and model != "":
		for off in buildings.footprint_sea_ok(model, angle):
			sea_ok[Vector2i(PopWorld.wrapc(gx + int(off[0])),
				PopWorld.wrapc(gy + int(off[1])))] = true
	plans[id] = {
		"id": id, "subtype": subtype, "owner": owner,
		"gx": PopWorld.wrapc(gx), "gy": PopWorld.wrapc(gy), "angle": angle,
		"state": STATE_SITE,     # +0x2c
		"age": 0,                # turns lived; +0x2e is plan_phase(p)
		"p2e0": plan_phase_ctr.create(9),   # +0x2e's start (FUN_004ed8a0, 0x4eda29)
		"wood": 0,               # +0x96 — and the building's hit points later
		"crew": [],              # +0x6a, capped at typerec[+0x14]
		"building": -1,          # +0x92
		"abandon": 0,            # +0x9d
		"stage": -1,             # the building's +0x78, once it exists
		"finished": false,       # set by add_wood at stage 4 (0x4ba39a)
		"cells": cells,
		"model": model,
		# The pad the stomp aims at: plan[+0x41], fixed on first use from the
		# footprint's mean altitude (see `_pad`). `sea_ok` are the footprint
		# cells whose SHAPES mask has bit 0x80, which `_pad_at` levels to sea
		# level on a boat house.
		"pad": 0,
		"pad_set": false,
		"sea_ok": sea_ok,
	}
	_emit("placed", plans[id])
	return id


# `FUN_004b9190` mode 3 (0x4b93c2) — the cancel path, which the plan's own
# think calls when the abandon counter runs out (0x4b8b94).
func cancel(id: int) -> void:
	if not plans.has(id):
		return
	var p: Dictionary = plans[id]
	for m in p["crew"]:
		_release(m)
	_drop_held(p)
	_emit("abandoned", p)
	wl_release(p)                      # 0x4ba575: the plan's slot goes with it
	plans.erase(id)


# `FUN_004ba410` — the shape's DELETE, not the abandon (mode 3): its crew
# released, its wood-list slot freed, "deleted" emitted. Reached from a plan
# that dies outright and from a head's mode-0 rumble (Buildings.rumble).
func delete_plan(id: int) -> void:
	if not plans.has(id):
		return
	var p: Dictionary = plans[id]
	for m in p["crew"]:
		_release(m)
	_drop_held(p)
	wl_release(p)
	_emit("deleted", p)
	plans.erase(id)


# `FUN_004ba940 @0x4ba940`, run by network packet 0x11 (the player cancelling a
# plan, handler 0x43eb25) just BEFORE the plan is removed: each of the plan's 20
# crew slots (`+0x6a`) holding a live person without `+0x0e & 0x10` (the state
# lock) saves his state in `+0x7d`, leaves it and enters state 0x23, "stand
# aside" (`Person.STATE_STAND_ASIDE`): 24 turns still, then his default state.
# `people.set_state` is that save/leave/enter idiom. Returns how many were sent.
# The plan's own removal (`cancel`) is a separate call, as in the engine: its
# other callers (the abandon counter, Armageddon's purge) never touch the crew.
func stand_aside(id: int, people) -> int:
	if not plans.has(id) or people == null:
		return 0
	var n := 0
	for m in (plans[id]["crew"] as Array):
		if bool(m.get("dead", false)) or int(m.get("health", 1)) <= 0:
			continue                                 # `[+0xc] & 1`, `[+0x2a] == 0`
		if (int(m.get("flags", 0)) & Person.FLAG_LOCKED) != 0:
			continue                                 # 0x4ba979: a test of +0xe against 0x10
		people.set_state(m, Person.STATE_STAND_ASIDE)
		n += 1
	return n


func get_plan(id: int):
	return plans.get(id, null)


# How many cells the site actually covers. A plan built with no model covers
# ONE, and every footprint-wide rule then degenerates: the flatten test
# compares the pad cell with itself and reads clear forever. Callers that care
# should check this rather than assume a 3x3.
func footprint_cells(id: int) -> int:
	if not plans.has(id):
		return 0
	return plans[id]["cells"].size()


func count() -> int:
	return plans.size()


# --- the crew ---------------------------------------------------------------

# `FUN_004b9cc0 @0x4b9cc0` — capacity is `typerec[+0x14]`, and a person already
# on the crew is not added twice.
func join(id: int, person: Dictionary) -> bool:
	if not plans.has(id):
		return false
	var p: Dictionary = plans[id]
	var crew: Array = p["crew"]
	if crew.has(person):
		return true
	if crew.size() >= types.crew_max(int(p["subtype"])):
		return false
	crew.append(person)
	if plan_trace:
		var st := get_stack()
		var fns := PackedStringArray()
		for k in range(1, mini(4, st.size())):
			fns.append(String(st[k]["function"]))
		# cell = where he stands (engine point when free-positioned), pcell
		# = the plan's; from = Main's note of where a gathered man was
		# (`tr_origin`: "in" a hut or "out"), as exe_build_log's `from`.
		var jc := Vector2i(int(person.get("gx", -1)), int(person.get("gy", -1)))
		if person.has("px") and person.has("py"):
			jc = Vector2i((int(person["px"]) >> 9) & 127, (int(person["py"]) >> 9) & 127)
		print("PLAN_TRACE_JOIN id=%d subtype=%d age=%d crew=%d who=%d state=%d turns=%d cell=(%d,%d) pcell=(%d,%d) from=%s via=%s" % [id, int(p["subtype"]),
			_tr_age(p), crew.size(), int(person.get("thing", -1)), int(person.get("state", -1)),
			_trace_turns, jc.x, jc.y, int(p["gx"]), int(p["gy"]), String(person.get("tr_origin", "-")),
			"<".join(fns)])
		person.erase("tr_origin")
	person["plan"] = id            # +0x89, what the prune below checks
	# THE COMMAND START SETS THE ARRIVAL CLAMP: command 6 starts through the
	# state-2 enter (FUN_004d2740 -> FUN_00432260 -> FUN_00432df0), whose
	# `or dword [esi+0xc], 0x200` (0x432e04) raises the mover's point-mode
	# arrival clamp, and nothing in jobs 1, 2, 3, 4, 7 or 9 clears it (the only
	# person-side clears are job 8's 0x49704f, state 19's 0x4d7656 and the thing
	# reset 0x4ecc1d). So every crew walk slows onto its point instead of
	# striding past it. `c6_arrive` is that bit for our free crew; _mover_turn
	# applies it, job 8 clears and sets it as the engine does
	# (level1_hut_race.md 13).
	person["c6_arrive"] = true
	# Job 1's entry: +0x68, the point he goes to when the command ends.
	person["crew_dest"] = crew_dest(p)
	person.erase("idle_dest")
	# The engine's +0x2d. Command 6's first turn writes job 1 for EVERY joiner
	# (0x495642). Job 1 (0x4956b8) walks a man holding wood to the plan's door
	# and drops it there, and anyone else to the door (shell up) or the mill
	# spot (no shell), and hands him to job 2 only on arrival (FUN_00439480,
	# within 0x70) - so a joiner walking in from afar is counts[1] to
	# FUN_004ba260 and never on the hauling allocation's free list on the way
	# (level1_hut_race.md 8). `_work_arrive_free` is that whole case on engine
	# positions; the cell-level stand-in (`_work_arrive`) only carries the
	# carrier's drop, so without the free walk a non-carrier starts on job 2.
	var walks_in: bool = _can_free_walk()
	person["job"] = JOB_ARRIVE if int(person.get("carrying", 0)) > 0 or walks_in \
		else JOB_IDLE
	person["job_step"] = 0          # +0xa8, ours in all but name
	if int(person["job"]) == JOB_ARRIVE:
		person["rejob"] = true
		person.erase("job_target")
	return true


func leave(id: int, person: Dictionary) -> void:
	if not plans.has(id):
		return
	var crew: Array = plans[id]["crew"]
	var i := crew.find(person)
	if i >= 0:
		crew.remove_at(i)
		_trace_leave(plans[id], person, "leave")
		_release(person)
		person.erase("idle_dest")      # a new command replaced command 6


# --plan-trace: a crew member left (exe_build_log.py --trace prints the same
# PLAN_TRACE_LEAVE from the crew list's turn-to-turn difference).
func _trace_leave(p: Dictionary, person: Dictionary, why: String) -> void:
	if not plan_trace:
		return
	var st := get_stack()
	var fns := PackedStringArray()
	for k in range(2, mini(5, st.size())):
		fns.append(String(st[k]["function"]))
	print("PLAN_TRACE_LEAVE id=%d subtype=%d age=%d crew=%d who=%d state=%d turns=%d why=%s via=%s" % [
		int(p["id"]), int(p["subtype"]), _tr_age(p), (p["crew"] as Array).size(),
		int(person.get("thing", -1)), int(person.get("state", -1)), _trace_turns, why, "<".join(fns)])


func _release(person: Dictionary) -> void:
	_free_release(person)            # a crew walk on engine positions ends where he stands
	person.erase("crew_form")        # the next command's start clears +0x76 & 8 (0x433390)
	person["plan"] = -1
	person["job"] = 0
	person["job_step"] = 0
	# His LOAD stays in his hands (`person[+0x78]`): no crew-release or plan
	# path writes it — its only writers are the drops (FUN_004d58c0 0x4d5917,
	# the state-19 settle 0x4d788f, the shaman's stand 0x4d7b9d, a listener
	# 0x4d8cb6) and the mover's take / delivery (0x4a796f / 0x4a79b4)
	# (`popwrites.py +0x78 --size=2`). A hauler still carrying when the plan
	# completes therefore puts it down where he settles, ten turns after
	# reaching a standing slot (Idle's settle drop) — on level 1 the surplus
	# 100 of the left hut's Small -> Medium crew, the stack its Medium later
	# fetches first (game_clock_audit.md 10.14).
	person.erase("deliver_to")
	person.erase("job_timer")
	person.erase("job_tree")
	person.erase("job_entry")
	person.erase("c6_arrive")
	# The command's end leaves +0x68 at the crew point (flag 0x100): his next
	# idle walks there and stands (Idle.idle_dest_cell, level1_hut_race.md §6).
	if person.get("crew_dest") is Vector2i:
		person["idle_dest"] = person["crew_dest"]
	person.erase("crew_dest")
	# A crew member let go mid-stroke stops chopping (the pose is the only
	# render field the crew machines set, through the "chop" event).
	person.erase("hammering")
	if String(person.get("fanim", "")) == "work":
		person["fanim"] = ""


# `FUN_004ba1b0 @0x4ba1b0` — every turn, clear the crew slot of anyone who is
# not still alive (`+0x0c & 1` clear, `+0x2a` != 0, health `+0x6e` > 0), in
# STATE 10 (a byte compare of +0x2c with 0xa at 0x4ba214), pointed at this plan
# (`+0x89`, 0x4ba21c) and of the plan's owner (`+0x2f`, 0x4ba229). The slot is
# zeroed and `+0x9a` decremented; NOTHING on the person is touched.
#
# What each test catches (DECODED; engine/construction.md 3.7):
#   * state 10 — the command executor's state. A crew member who leaves it
#     (can't-get-there 0x21, a fight, stand-aside 0x23, a stun, drowning)
#     loses his slot that turn. His command 6 is still HELD (the queue is
#     untouched), so when he is back in state 10 the executor re-STARTs it
#     (FUN_00432260 -> FUN_00432df0 zeroes +0x89/+0x2d/+0xa8, 0x4333e0) and
#     its handler FUN_00495520 seats him again from job 1 (0x4955a8). Ours
#     keeps that held command as `crew_cmd` on the person and the plan's
#     `held` list, and `_resume_held` is the re-START. Our fights are a
#     `fight` field beside state 10, so a fighter counts as out of state 10.
#   * +0x89 — every command START writes 0 there (0x4333ed), so ANY new
#     command (the player's, or the computer player's, which may take a man
#     on command 6: GameAISim._pf_idle_state) drops him for good. Ours:
#     Main._order_unit calls `leave` for an order that is not the crew's own.
func _prune_crew(p: Dictionary) -> void:
	var crew: Array = p["crew"]
	for i in range(crew.size() - 1, -1, -1):
		var m: Dictionary = crew[i]
		var alive: bool = not bool(m.get("dead", false)) \
			and int(m.get("health", 1)) > 0
		var mine: bool = int(m.get("plan", -1)) == int(p["id"]) \
			and int(m.get("owner", -1)) == int(p["owner"])
		if alive and mine and in_command_state(m):
			continue
		crew.remove_at(i)
		_trace_leave(p, m, "prune alive=%s mine=%s" % [str(alive), str(mine)])
		if int(m.get("plan", -1)) == int(p["id"]):
			_release(m)
			if alive and mine:
				# Out of state 10 with command 6 still held: he comes back.
				m["crew_cmd"] = int(p["id"])
				if not p.has("held"):
					p["held"] = []
				if not (p["held"] as Array).has(m):
					(p["held"] as Array).append(m)


# The prune's state test: in state 10 (`Person.STATE_IDLE`, the command
# executor's) and not fighting (ours keeps a fight as a field where the engine
# changes +0x2c). A dictionary with no state is a bare test person: state 10.
static func in_command_state(m: Dictionary) -> bool:
	return int(m.get("state", Person.STATE_IDLE)) == Person.STATE_IDLE \
		and int(m.get("fight", 0)) == 0


# The re-START of a held command 6 (see `_prune_crew`): once a pruned man is
# back in state 10 his command's handler FUN_00495520 runs from sub 0 again
# (`+0x2d == 0`, 0x495535), clears +0x89 and re-joins the crew through
# FUN_004b9cc0 (0x4955a8), job 1 (0x495642). A held man whose command was
# replaced (`crew_cmd` gone), or who died, is let go. Ours runs it at the top
# of the plan's turn, before the prune.
# A man the full crew cannot seat gets a plain move command (type 3,
# FUN_00438730) to the plan's door point (0x4955dc): the "held_full" event,
# which Main issues exactly as the build click's own crew-full arm does.
func _resume_held(p: Dictionary) -> void:
	if not p.has("held"):
		return
	var held: Array = p["held"]
	for i in range(held.size() - 1, -1, -1):
		var m: Dictionary = held[i]
		if bool(m.get("dead", false)) or int(m.get("health", 1)) <= 0 \
				or int(m.get("crew_cmd", -1)) != int(p["id"]):
			held.remove_at(i)
			continue
		if not in_command_state(m):
			continue
		held.remove_at(i)
		m.erase("crew_cmd")
		if join(int(p["id"]), m):
			m["ordered"] = false          # the crew machine drives him again
			m["path"] = []
		else:
			var du := plan_door_units(p)
			var dc := door_cell(p)
			_emit("held_full", p, {"member": m, "tx": dc.x, "ty": dc.y, "x": du.x, "y": du.y})
			_emit("rejoin", p, {"member": m})


# A plan that goes takes its held commands with it (FUN_00495520 finds the
# +0x89 plan gone and finishes, 0x49567e).
func _drop_held(p: Dictionary) -> void:
	for m in p.get("held", []):
		if int(m.get("crew_cmd", -1)) == int(p["id"]):
			m.erase("crew_cmd")
	p.erase("held")


# `FUN_004ba260 @0x4ba260` buckets the crew (0x4ba285..0x4ba2b7): state 10,
# job 2 and byte `+0xaa` clear -> the FREE list and counts[2]; job 2 with
# `+0xaa` set -> counts[0]; any other job -> counts[job]. (State != 10 counts
# nowhere; the prune keeps such men out of `crew`.) `+0xaa` is job 2's
# "not yet at the site" byte, `c6_aa` here (see `_work_idle_free`): a joiner
# still walking in from afar is neither free nor counted as job 2, so the
# hauling allocation cannot pick him (level1_hut_race.md 8).
static func crew_buckets(crew: Array) -> Array:
	var counts := {}
	var free: Array = []
	for m in crew:
		if not in_command_state(m):
			continue                          # 0x4ba287: state != 10 counts nowhere
		var j := int(m.get("job", JOB_IDLE))
		if j == JOB_IDLE:
			if (int(m.get("c6_aa", 0)) & 0xff) != 0:
				j = 0                          # 0x4ba2ac: counts[0]
			else:
				free.append(m)                 # 0x4ba29f..0x4ba2a7
		counts[j] = int(counts.get(j, 0)) + 1
	return [counts, free]


func _job_counts(p: Dictionary) -> Dictionary:
	return crew_buckets(p["crew"])[0]


func _free_crew(p: Dictionary) -> Array:
	return crew_buckets(p["crew"])[1]


# --- the seven flags -------------------------------------------------------

# The scenery type table's row flags, `dword [0x5a79c4 + 24*subtype]`, read off
# the shipped D3DPopTB.exe (identical in popTB). Bit 0x10 halves the CLEAR
# job's workers (0x4b87bb); 0x40 is "job 3 may take it" (0x495e2f); 0x80 "set
# it alight" (job 3 step 0x15).
const SCN_CLEAR_HALF := 0x10
const SCENERY_ROW_FLAGS := [
	0x0, 0x20c817f, 0x20c817f, 0x20c817f, 0x20c817f, 0x20c817f, 0x20c817f,
	0x4100e1, 0x4100e1, 0xb88108, 0x4d4620, 0x1419464, 0x680700, 0x413e00,
	0x3a8108, 0x280002, 0x280002, 0x410000, 0x280100, 0x280100, 0x48001c,
	0x1c0020, 0x200180, 0xc00200]

# The `{needed, job}` table the plan rebuilds every allocation tick
# (0x4b8647 zeroes it, 0x4b86bc-0x4b87af fill it). Returned as job -> count so
# the all-clear test and the allocation can both read it.
func site_flags(world, p: Dictionary, people = null) -> Dictionary:
	var subtype := int(p["subtype"])
	var f := {}
	# pair 0 — BUILD, `plan[+0x96] < typerec[+0x18]` (setl at 0x4b8711)
	f[JOB_BUILD] = 1 if int(p["wood"]) < types.wood_to_appear(subtype) else 0
	# pair 1 — FLATTEN, any footprint cell more than one unit off the pad
	var n := 0
	if subtype != NO_FLATTEN_SUBTYPE:
		for c in p["cells"]:
			if absi(world.get_alt(c.x, c.y) - _pad_at(world, p, c)) > FLATTEN_TOLERANCE:
				n += 1
	f[JOB_FLATTEN] = n
	# pair 2 — CLEAR, the count of EVERY type-5 (scenery) thing on the
	# footprint's cell lists (0x4b87ad..0x4b87c5): trees, plants and wood piles,
	# which job 3 chops, burns (row flag 0x80) or lifts. A dormant tree is on no
	# list (cell_scenery), so a felled tree's stump never holds a site up.
	n = 0
	var half := false
	var marks := census_cells(p)
	for c in marks:
		for t in cell_scenery(c):
			n += 1
			if SCENERY_ROW_FLAGS[clampi(int(t["sub"]), 0, 23)] & SCN_CLEAR_HALF:
				half = true
	f[JOB_CLEAR] = n
	p["clear_half"] = half       # [esp+0x18]: not a pair, so not in `f`
	# pairs 3 and 4 — our own bystanders, and other owners' people (0x4b878d,
	# 0x4b879d). Crew standing there are pair 6's business, not pair 3's.
	var own := 0
	var foreign := 0
	if people != null:
		for c in marks:
			for q in people.at_cell(c.x, c.y):
				if int(q.get("owner", -1)) != int(p["owner"]):
					foreign += 1
				elif int(q.get("plan", -1)) != int(p["id"]):
					own += 1
	f[JOB_SHOO] = own
	f[JOB_ENEMY] = foreign
	# pair 5 — thing type 3, which this project does not model at all.
	f[JOB_THING3] = 0
	# pair 6 — crew members standing ON the footprint (0x4b8795)
	n = 0
	for m in p["crew"]:
		var mc := Vector2i(int(m.get("gx", -1)), int(m.get("gy", -1)))
		if marks.has(mc):
			n += 1
	f[JOB_STAND_CLEAR] = n
	return f


# THE CENSUS'S CELLS. Pair 1 (flatten) walks the whole footprint, FUN_004b9e20
# (SHAPES mask bit 0x02, 0x4b86a7); pairs 2-6 walk FUN_004b9d50's list (mask bit
# 0x01, a byte test of the mask against 1 at 0x4b9dab; 0x4b8674) - the MARKER cells, the same
# cells mode 2 stamps with the plan's id. So does job 3's seek (0x495e5e) and
# job 4's scan (0x496361). A dwelling's footprint is 4x4 and its marker 3x3: a
# crew man on the extra column or row is off the site as far as the census and
# job 9's own end test (`cell[+8] & 0x3ff`) both know. A plan with no SHAPES
# marker (the unit tests' stand-ins) uses its footprint.
func census_cells(p: Dictionary) -> Array:
	var offs: Array = []
	if _buildings != null and String(p.get("model", "")) != "":
		offs = _buildings.marker_offsets(String(p["model"]), int(p.get("angle", 0)))
	if offs.is_empty():
		return p["cells"]
	var out: Array = []
	for off in offs:
		out.append(Vector2i(PopWorld.wrapc(int(p["gx"]) + int(off[0])),
			PopWorld.wrapc(int(p["gy"]) + int(off[1]))))
	return out


# Boat houses (types 13 and 14): the pad is the constant 1 (0x4b8455) and a
# cell with SHAPES mask bit 0x80 is levelled to 0 (FUN_004043f0, 0x40440a).
const SEA_PAD_SUBTYPES := [13, 14]


# plan[+0x41], set once when the plan's think first runs (FUN_004b8220,
# 0x4b83d2..0x4b8448):
#   * type 10 skips the whole block (never flattened here, pad unused);
#   * types 13/14 store 1;
#   * otherwise the footprint's MEAN altitude (FUN_0044fd80: the sum of the cell
#     altitudes, one signed idiv by the cell count), rounded to the nearest 64
#     with a tie going DOWN and clamped to 64..1024 (EnginePhysics.round64_pad).
# The branch taken when `[0x89c66a] & 0x40` is set (a byte test of [0x89c66a] against 0x40
# at 0x4b83d2, its ONLY reader), which reads the interpolated ground at the
# plan's point (FUN_0044e940) instead of the mean, is DEAD in the shipped game:
# bit 0x4000 of the game-flags dword 0x89c669 has no writer in the aligned
# listing (every immediate and register store to 0x89c669 sets other bits, no
# byte store reaches 0x89c66a, and no bulk fill or load covers it - save files
# keep the flags out, save-game.md 3), so it is not built.
func _pad(world, p: Dictionary) -> int:
	if not bool(p["pad_set"]):
		var st := int(p["subtype"])
		if st == NO_FLATTEN_SUBTYPE:
			p["pad"] = 0
		elif st in SEA_PAD_SUBTYPES:
			p["pad"] = 1
		else:
			var cells: Array = p["cells"]
			var sum := 0
			for c in cells:
				sum += world.get_alt(c.x, c.y)
			@warning_ignore("integer_division")
			p["pad"] = Phys.round64_pad(sum / cells.size())
		p["pad_set"] = true
	return int(p["pad"])


# FUN_004043f0(plan, cell): the altitude a footprint cell is levelled to.
func _pad_at(world, p: Dictionary, c: Vector2i) -> int:
	if int(p["subtype"]) in SEA_PAD_SUBTYPES and (p["sea_ok"] as Dictionary).has(c):
		return 0
	return _pad(world, p)


# --- the turn --------------------------------------------------------------

var _trace_turns := 0                # --plan-trace: calls of turn(), for the JOIN lines


func turn(world, people = null, buildings = null) -> Array:
	_trace_turns += 1
	# A repair shell is made by whatever HIT the building (a spell, the
	# building turn's burn, a dismantler), i.e. between two of our turns:
	# carry those "repair" events into this turn's list so Main sees them.
	# (Every event a turn returned is marked `seen`, so each is carried once.)
	var carry: Array = events.filter(func(e): return String(e.get("kind", "")) == "repair" \
		and not bool(e.get("seen", false)))
	events.clear()
	events.append_array(carry)
	_world = world
	_people = people
	_buildings = buildings
	wood_world.people = people
	wood_world.buildings = buildings
	wood_world.begin_turn()
	if not wood_list_external:
		wood_turn()
	_tree_turn(world, buildings)
	var done: Array = []
	var gone: Array = []
	for id in plans:
		var p: Dictionary = plans[id]
		p["age"] = int(p["age"]) + 1
		_haul_frozen = Frost.frozen(p)
		_resume_held(p)
		_prune_crew(p)
		if bool(p.get("repair", false)):
			# The shell goes with its building (FUN_00403860 removes the thing
			# linked at +0x82), and its +0x96 is the building's hp.
			var rb = buildings.items.get(int(p["building"]), null) if buildings != null else null
			if rb == null or int(rb.get("state", 0)) == RB_GONE:
				gone.append(id)
				continue
			p["wood"] = int(rb.get("hp", p["wood"]))
		# FUN_004b8470's head (0x4b8489..0x4b8555), every turn and before the
		# one-in-sixteen gate: a plan whose ground moved re-runs the placement
		# cell test on its marker; one refusal (damaged land, a site disc, too
		# steep, ...) abandons it through the same mode-3 call as the counter
		# below (0x4b8b4f). Human and computer plans alike.
		if recheck_enabled and int(p["state"]) == STATE_SITE and bool(p.get("moved", false)):
			p["moved"] = false           # `and [esi+0xc], ~4` at 0x4b84a0
			if recheck.is_valid() and int(recheck.call(p)) != 0:
				done.append(id)
				continue
		# 0x4b8b27 — with NO crew at all, one turn in 128 ages the plan out.
		# That counter lives in the SITE routine FUN_004b8470 only: the build
		# phase FUN_004b8bb0 never reads +0x9d, so neither a shell under
		# construction nor a repair shell is ever abandoned.
		if p["crew"].is_empty() and int(p["state"]) == STATE_SITE:
			if (plan_phase(p) & ABANDON_MASK) == 0:          # a byte test of +0x2e against 0x7f
				p["abandon"] = int(p["abandon"]) + 1
				if int(p["abandon"]) > ABANDON_LIMIT:
					done.append(id)
					continue
		else:
			p["abandon"] = 0
		match int(p["state"]):
			STATE_SITE:
				_site_turn(world, people, p, buildings)
			STATE_BUILD:
				_build_turn(world, people, p, buildings)
		# After the plan's own work, as tools/exe_build_log.py --trace reads
		# the original at the end of each turn: a job the census hands out
		# shows on the census turn itself.
		if plan_trace:
			_trace_turn(p)
		# RETIRED ONLY ONCE `add_wood` HAS ACTUALLY FINISHED IT. Testing
		# "state 2 and wood >= cost" alone erased the plan in the SAME turn it
		# emitted its shell — a hut whose wood was already paid for by the
		# clearing crew — so by the time Main called back with the building's
		# id there was no plan left to attach it to, `attach_building`
		# returned at its first line, and the completion event was never
		# emitted at all. Measured: BUILD_SHELL with no BUILD_COMPLETE ever,
		# over three runs.
		if bool(p.get("finished", false)):
			if not bool(p.get("wl_done", false)):
				p["wl_done"] = true
				wl_release(p)          # 0x404b0c: the building is complete
			if _finish_handover(p):
				done.append(id)
	_haul_frozen = false
	for id in done:
		if plan_trace and plans.has(id):
			var tp: Dictionary = plans[id]
			print("PLAN_TRACE_END id=%d owner=%d subtype=%d age=%d finished=%s hist=%s"
				% [id, int(tp["owner"]), int(tp["subtype"]), _tr_age(tp),
					str(tp.get("finished", false)), str(tp.get("tr_hist", {}))])
		if plans.has(id) and bool(plans[id].get("finished", false)):
			# The plan's work is over — the building is finished and owns the
			# wood now, and its crew all stand clear. Crew go back to being people.
			for m in plans[id]["crew"]:
				_release(m)
			_drop_held(plans[id])
			_emit("deleted", plans[id])    # FUN_004ba410: the shape's delete
			plans.erase(id)
		else:
			cancel(id)
	for id in gone:
		delete_plan(id)
	for e in events:
		e["seen"] = true
	return events


# `FUN_004b8470 @0x4b8470` — site preparation.
func _site_turn(world, people, p: Dictionary, buildings) -> void:
	# The ALLOCATION is gated one turn in sixteen and needs a minimum crew
	# (0x4b8616, 0x4b860e); the WORK below runs every turn, because each job
	# handler is driven from its own person's think, not from the plan's.
	if p["crew"].size() >= types.crew_min(int(p["subtype"])) \
			and site_census_runs(plan_phase(p), bool(p.get("job_ended", false)),
				_job_counts(p), (p["crew"] as Array).size()):
		# 0x4b8640: the gate passed, the "a job ended" bit is cleared.
		p["job_ended"] = false
		# The seven flags are a fresh CENSUS of the footprint every 16th turn
		# (the scan 0x4b8725..0x4b87e5), and the all-clear test (0x4b87fc), the
		# shell's creation (0x4b8817..0x4b884b) and the allocation all read
		# THAT census — in that order, in the one routine. An enemy who steps
		# off between two censuses therefore still blocks the shell until the
		# next (construction.md 3.12).
		var flags := site_flags(world, p, people)
		p["flags"] = flags
		if plan_trace:
			print("PLAN_TRACE_SITE id=%d subtype=%d age=%d crew=%d flags=%s counts=%s" % [
				int(p["id"]), int(p["subtype"]), _tr_age(p), (p["crew"] as Array).size(),
				str(flags), str(_job_counts(p))])
		if _site_complete(world, people, p, buildings, flags):
			_work(world, people, p)
			return
		_allocate(world, people, p, flags)
	_work(world, people, p)


# THE THIRD GATE, 0x4b8620..0x4b863a (construction.md 3.3): on the 16th turn,
# with the crew minimum met, the census runs only if a job handler handed a
# crew member a new job since the last census (`plan[+0x9c] & 1`, set by the
# crew command's common tail at 0x49588e), or somebody is free (counts[2],
# FUN_004ba260's bucket: job 2 with +0xaa clear), or everyone is free or
# standing clear (counts[2] + counts[9] >= +0x9a, the crew after the prune
# FUN_004ba1b0). While every member is busy the census, the all-clear test and
# the shell wait. Oracle `census_gate` (with the 16-turn test before it).
# `plan[+0x2e]`: its start (the type-9 counter at creation) plus one per
# think — the thing loop adds one before each think (0x4ec8b3), and `age` is
# the number of thinks so far.
static func plan_phase(p: Dictionary) -> int:
	return (int(p.get("p2e0", 0)) + int(p["age"])) & 0xff


static func site_census_runs(p2e: int, job_ended: bool, counts: Dictionary, crew: int) -> bool:
	if (p2e & ALLOC_MASK) != 0:                  # 0x4b8616: one turn in sixteen
		return false
	var free := int(counts.get(JOB_IDLE, 0))
	if job_ended or free > 0:
		return true
	return free + int(counts.get(JOB_STAND_CLEAR, 0)) >= crew


# The allocation loop, 0x4b888e-0x4b8966: walk the seven pairs in order and
# hand each one workers off the free list.
func _allocate(world, people, p: Dictionary, flags: Dictionary) -> void:
	var counts := _job_counts(p)
	var subtype := int(p["subtype"])
	var crew: Array = p["crew"]
	# 0x4b8868: the whole crew is standing clear, nobody is on the footprint and
	# the shell was not created this pass: crew[0] goes back to job 2, so the
	# allocation below has a free hand to work again.
	if not crew.is_empty() and int(counts.get(JOB_STAND_CLEAR, 0)) == crew.size() \
			and int(flags.get(JOB_STAND_CLEAR, 0)) == 0:
		var first: Dictionary = crew[0]
		first["job"] = JOB_IDLE
		first["job_step"] = 0
		first["rejob"] = true
		first["job_target"] = null
		counts = _job_counts(p)
	# The per-pair loop SKIPS pair 6 (0x4b8904: a compare with 6 jumping when equal); job 9 is
	# handed out below, to the whole crew at once.
	for job in [JOB_BUILD, JOB_FLATTEN, JOB_CLEAR, JOB_SHOO, JOB_ENEMY,
			JOB_THING3]:
		if int(flags.get(job, 0)) <= 0:
			continue
		var want := WORKERS_PER_JOB
		if job == JOB_FLATTEN:
			want = types.flatten_workers(subtype)          # 0x4b88b1
		elif job == JOB_CLEAR:
			# `typerec[+0x1f] >> 1` (a shift right by 1 at 0x4b88e0, NO floor of 1:
			# a 0 there skips the pair, a signed test against 0, at-or-below, at 0x4b88f6) when
			# the census met a footprint scenery whose row flags
			# `[0x5a79c4 + 24*subtype] & 0x10` (0x4b87bb sets [esp+0x18]);
			# otherwise 1 (0x4b88e7). Every tree, 1..6, carries 0x10
			# (row 0x020c817f), so a wooded site gets the halved count.
			want = (types.flatten_workers(subtype) >> 1) \
				if bool(p.get("clear_half", false)) else 1
		var have := int(counts.get(job, 0))
		var free := _free_crew(p)
		var k := 0
		while k < free.size() and have < want:
			var m: Dictionary = free[k]
			if JOB_NO_HANDLER.has(job):
				# Jobs 5 and 6 are STUBS (0x495854 / 0x495858: each just returns 2): the
				# worker the allocation puts on one is back on job 2 the same
				# turn, re-plan bit set. The flag stays up until the census
				# finds the enemy (or the type-3 thing) gone. The stub's 2 goes
				# through the common tail, so it raises plan[+0x9c] & 1 too.
				p["job_ended"] = true
				m["job"] = JOB_IDLE
				m["job_step"] = 0
				m["rejob"] = true
				k += 1
				have = want                  # one bounce per pair per pass
				continue
			m["job"] = job
			m["job_step"] = 0
			# `person[+0x0c] |= 0x40000000` at the assignment — "your job
			# changed, re-plan" — cleared by each handler (e.g. 0x496802).
			# For us that means forgetting where it was going, so the next
			# `_send` always speaks even if the new job's cell happens to be
			# the old one.
			m["rejob"] = true
			m["job_target"] = null
			m.erase("deliver_to")
			_emit_job(p, m, job)
			have += 1
			k += 1
		counts[job] = have
	# 0x4b896c..0x4b897f: once nothing else is running (`counts[9] + counts[2]
	# == crew`) and somebody of the crew is ON the footprint (pair 6's count,
	# `[0x5a80cc] != 0`), the WHOLE crew is told to step off it. Job 2's mill
	# spot lies within `typerec[+0x22]` of the FRONT point, which is on the
	# building, so an idle crew raises pair 6 by itself.
	# The cell-level stand-ins (the unit tests with no People) hammer from
	# beside the frame and never stand on it, so for
	# them the hand-out also fires when the site is otherwise READY with
	# nobody on it - the stand-in's only way to the shell.
	counts = _job_counts(p)
	var on_site := int(flags.get(JOB_STAND_CLEAR, 0)) > 0
	var ready := not _can_free_walk()
	for j in flags:
		if j != JOB_STAND_CLEAR and int(flags[j]) > 0:
			ready = false
	if not crew.is_empty() \
			and int(counts.get(JOB_STAND_CLEAR, 0)) + int(counts.get(JOB_IDLE, 0)) == crew.size() \
			and (on_site or (ready and int(counts.get(JOB_STAND_CLEAR, 0)) == 0)):
		for m in crew:
			if int(m.get("job", JOB_IDLE)) == JOB_STAND_CLEAR:
				continue
			m["job"] = JOB_STAND_CLEAR
			m["job_step"] = 0
			m["rejob"] = true
			m["job_target"] = null
			m.erase("deliver_to")


# What each assigned crew member does this turn. The engine runs this from the
# person's own command handler (`FUN_00495520`, command type 6) through a
# 9-entry job table. Every job is a decoded machine (below) and walks on engine
# positions with the generic mover; only job 7's tree walk and stroke (0x18, 4)
# and the no-People stand-ins are cell-level, where a member either is
# where its job needs it and acts, or is not and Main is walking it there.
func _work(world, people, p: Dictionary) -> void:
	for m in p["crew"]:
		# `person[+0x2e]`, the per-thing turn counter the job machines gate on.
		m["jt"] = int(m.get("jt", 0)) + 1
		# AN ATTACK SUSPENDS THE JOB (docs/engine/decodes/crew_attack_suspend.md).
		# The scan's hit (FUN_0051e5e0) puts its 0x15 in the SPECIAL slot +0x9b
		# (FUN_00436d00(p, cmd, -1)), which the executor runs ahead of the
		# queue slot holding command 6 — and the job table is reached only
		# from command 6's handler (FUN_00495520). So while he holds the attack
		# no job walks him. Ours kept driving him: each turn the job pulled him
		# back towards the site and the approach re-ordered him at his man —
		# one route plan per crew member per turn, and the attack never
		# closed. When the attack ends the executor advances the queue
		# (FUN_004366b0) and RE-STARTS command 6 (the call to 0x432df0 at
		# 0x43677b): `+0x0c |= 0x40000000` (the job-changed bit) and
		# `+0xa8 = 0` (0x4333d5, 0x4333e7) — our `rejob`.
		if _attack_held(m):
			if not bool(m.get("job_held", false)):
				m["job_held"] = true
				if bool(m.get("hammering", false)):
					_hammer_end(p, m)
				if bool(m.get("wc_free", false)):
					_free_release(m)
			continue
		if bool(m.get("job_held", false)):
			m.erase("job_held")
			m["rejob"] = true
			m["job_entry"] = true
		var job := int(m.get("job", JOB_IDLE))
		# 0x49568e..0x49569b: with the re-plan bit up (a job just handed out),
		# the handler first clears the pass-through bits, `+0x10 &= 0xfffefff8`.
		# Only job 1's entry (0x49578c) and job 2's (FUN_00438db0) set bit 1
		# again, so a hauler, a leveller or a clearer walks with none: his route
		# goes round the shell's marker cells, not through them.
		if bool(m.get("rejob", false)):
			m.erase("pass_ctx")
		if bool(m.get("wc_free", false)) and not _free_job(m, job):
			_free_release(m)
		# Pulled off the hammer by an allocation: the next job's own pose
		# replaces the *_WORK one, so end the stroke here.
		if job != JOB_IDLE and bool(m.get("hammering", false)):
			_hammer_end(p, m)
		var free := _can_free_walk()
		var pid := int(p["id"])
		match job:
			JOB_ARRIVE when free:
				_work_arrive_free(p, m)
			JOB_CLEAR when free:
				_work_clear_free(world, p, m)
			JOB_SHOO when free:
				_work_shoo_free(people, p, m)
			JOB_STAND_CLEAR when free:
				_work_stand_clear_free(world, p, m)
			JOB_ARRIVE:
				_work_arrive(p, m)
			JOB_IDLE:
				_work_idle(world, p, m)
			JOB_BUILD:
				_work_build(world, p, m)
			JOB_FLATTEN:
				_work_flatten(world, p, m)
			JOB_CLEAR:
				_work_clear(world, p, m)
			JOB_SHOO:
				_work_shoo(people, p, m)
			JOB_STAND_CLEAR:
				_work_stand_clear(world, p, m)
		# 0x495884..0x495895: a handler that returns a job (every one but job
		# 2's FUN_004958f0, which always returns 0) has the common tail write
		# it and set plan[+0x9c] |= 1, the census gate's "a job ended" bit.
		if int(m.get("job", JOB_IDLE)) != job and int(m.get("plan", -1)) == pid:
			p["job_ended"] = true
			m.erase("crew_form")           # 0x495888: `and word [+0x76], 0xfff7`


# Job 2, THE CREW WITH NOTHING TO DO — `FUN_004958f0 @0x4958f0`, decoded
# 2026-10-15. THIS IS WHERE THE HAMMERING COMES FROM (construction.md 3.11).
# Every crew member the plan has not handed a job stands by the frame and
# hammers it; the haulers (job 7) carry the wood and make no sound of their own.
#
# A micro-machine on `person[+0xa8]` (dispatch 0x49598b: decrement, then a bounds check against
# 0x35 (above skips), byte index 0x495d30 into the table 0x495d18):
#
#   entry  the "your job changed" bit (`+0x0c & 0x40000000`, 0x4958fd) picks
#          0x36 (shell up and the cell's +8 byte zero) or 0x17
#   0x36/1/3  walk to the DOOR point (FUN_00438ca0 with 0x400, then 0x38) and
#          on to the FRONT point (FUN_00438db0, pass bit 1) -> 0x17; built on
#          the mover in `_work_idle_free` (construction.md 3.14)
#   0x17 0x495ba7  pick a spot `typerec[+0x22]` from the hammer spot
#          (FUN_004ba130) at a random angle (`rand & 0x7ff`), half that with no
#          shell (0x495c32), walk there (FUN_004e9dd0); arrival (FUN_00439480:
#          even turns only, within 0x70 on both axes) -> 4
#   4    0x495a06  SHELL UP (`plan[+0x92] != 0`): face the hammer spot, the
#          *_WORK pose (FUN_004d50d0) and `FUN_0048a050(person, 0x14, 0x10)` —
#          sound event 20, SND_EVENT_BUILD, `build1..5` — then
#          `+0x70 = 16 + (rand & 15)` turns (0x495b13). No shell: the idle pose
#          (FUN_004d4ee0), `8 + (rand & 7)` turns and FUN_004eec80, silent.
#          Countdown (FUN_00439240) -> 0x17.
#
# So the sound CALL is one per stroke, at the stroke's START (16..31 turns
# apart per hammerer plus the walk between spots); SfxPlayer's flag-0x10 re-arm
# then repeats it on every loop of the work animation until the pose ends — and only once the shell is
# up. With a People (the game) `_work_idle_free` runs all of this on engine
# positions with the game RNG (construction.md 3.14): the spot is the FRONT
# point moved `typerec[+0x22]` along `rand & 0x7ff` (FUN_004e6a70), and the
# hammerer faces the front point's angle's LOW BYTE (0x495aad). The cell-level
# version below is the unit tests' stand-in with no People (whole cells, the
# local `_rng`).
const IDLE_WORK := 4
const IDLE_MILL := 0x17
const IDLE_HAMMER_MIN := 16         # 0x495b0f an add of 0x10
const IDLE_HAMMER_MASK := 15        # 0x495b0b `and ax, 0xf`
const IDLE_STAND_MIN := 8           # 0x495b59 an add of 8
const IDLE_STAND_MASK := 7          # 0x495b55 a mask of ax with 7
const SND_BUILD := 20               # 0x495ace the argument 0x14


func _work_idle(world, p: Dictionary, m: Dictionary) -> void:
	if _can_free_walk():
		_work_idle_free(world, p, m)
		return
	var step := int(m.get("job_step", 0))
	if bool(m.get("rejob", false)) or (step != IDLE_WORK and step != IDLE_MILL):
		m["rejob"] = false
		_haul_go(m, IDLE_MILL)
		step = IDLE_MILL
	var entry := bool(m.get("job_entry", true))
	m["job_entry"] = false
	var shell := int(p.get("building", -1)) >= 0
	match step:
		IDLE_MILL:
			if entry:
				_send(p, m, JOB_IDLE, _mill_cell(world, p, m, shell))
			var t = m.get("job_target", null)
			if (int(m.get("jt", 0)) & 1) == 0 and t is Vector2i and _at_cell(m, t):
				_haul_go(m, IDLE_WORK)
		IDLE_WORK:
			if entry:
				if shell:
					m["job_timer"] = IDLE_HAMMER_MIN + (_roll() & IDLE_HAMMER_MASK)
					m["hammering"] = true
					var h := _leg_delivery(p, m)
					_emit("hammer", p, {"member": m, "tx": h.x, "ty": h.y,
						"sound": SND_BUILD})
				else:
					m["job_timer"] = IDLE_STAND_MIN + (_roll() & IDLE_STAND_MASK)
			if _haul_tick(m):
				if bool(m.get("hammering", false)):
					_hammer_end(p, m)
				_haul_go(m, IDLE_MILL)


func _hammer_end(p: Dictionary, m: Dictionary) -> void:
	m["hammering"] = false
	_emit("hammer_done", p, {"member": m})


func _roll() -> int:
	_rng = (_rng * 1103515245 + 12345) & 0x7fffffff
	return _rng >> 16


# 0x17's spot: `typerec[+0x22]` units (halved without a shell) at a random
# angle from the hammer spot, in whole cells. A spot in the sea or on the
# footprint falls back to the hammer cell itself. The cell-level stand-in for
# the unit tests with no People; the game runs
# `_work_idle_free` on the engine's exact point.
func _mill_cell(world, p: Dictionary, m: Dictionary, shell: bool) -> Vector2i:
	var h := _leg_delivery(p, m)
	var r := float(types.mill_radius(int(p["subtype"])))
	if not shell:
		r = float(int(r) >> 1)
	var a := float(_roll() & 0x7ff) * TAU / 2048.0
	var c := Vector2i(PopWorld.wrapc(h.x + int(floor(0.5 + r * cos(a) / 512.0))),
		PopWorld.wrapc(h.y + int(floor(0.5 + r * sin(a) / 512.0))))
	if p["cells"].has(c):
		return h
	if world != null and world.has_method("is_walkable") and not world.is_walkable(c.x, c.y):
		return h
	return c


# Job 7, THE HAULER — `FUN_00496750 @0x496750`, decoded 2026-10-12.
#
# A micro-machine on `person[+0xa8]` (dispatch 0x49680d: decrement, then a bounds check against
# 0x31 (above skips) then the byte index 0x496ff8 into the table 0x496fcc), with
# `person[+0x76] & 0x10` as "first turn in this step" (re-armed after every
# step change, 0x496fbb) and `person[+0x70]` as the step's countdown. Ten of
# its fifty entries are live; the step numbers below ARE the engine's:
#
#   2    0x496868  shell up -> walk to the site, arrive -> 0x16; no shell -> 0x11
#   0x16 0x496c9f  a wood pile on the site cell? (none modelled) else a 3-turn
#                  pause (FUN_00439740) -> 0x11
#   0x11 0x496b5e  holding wood -> 5. Else ONE TURN IN EIGHT (`+0x2e & 7`) ask
#                  the SITE's wood list (FUN_004935c0/FUN_00493910): a tree ->
#                  0x18; none -> the plan's no-wood flag (`plan[+0x14] |=
#                  0x1000`) and an 8-count that only ticks on those turns, so
#                  64 turns standing before -> 0x1b
#   0x1b 0x496db8  wander: within 0x400 of the site a random heading, else
#                  toward it; 16 turns or arrival -> 0x11
#   0x18 0x496d38  claim the tree (FUN_004a8e20) and walk to it; 0x400 turns
#                  to get there or -> 0x32; arrival (within 0x6f of the walk
#                  target, FUN_004392a0) -> 4
#   4    0x4969b5  THE CHOP: the *_WORK pose (FUN_004d50d0), sound 1, and
#                  `+0x70 = person_type[+0x19]` = 20 (0x496a31). Only when that
#                  reaches zero does `FUN_004a7860(tree, person, WOOD_<person>)`
#                  move the wood (0x496a76) — the tree shrinks at the END of
#                  the stroke, not as it starts. No shell yet -> 3; shell -> 1,
#                  or 3 when already within 0xf8 of the site
#   1    0x496826  walk to the site -> 3
#   3    0x496975  walk to the hammer spot (FUN_00438db0) -> 5
#   5    0x496b17  8 turns, then `FUN_004a7860(person, plan, carried)`
#                  (0x496b51); the handler returns 2 (a byte store to a local of
#                  2 at 0x496b34) and the command handler writes that back
#                  as the job (a byte store of al to +0x2d at 0x495895) — so a hauler
#                  carries ONE load, then waits for the plan's next 1-in-16
#                  allocation
#   0x32 0x496ec4  give up: walk back to the site; one turn in four, within
#                  0x437 of it -> 0x11
#
# THE WOOD LIST is the engine's own (B-WL1, 2026-10-22): step 0x11 asks the
# region cache sim/WoodList.gd (0x93a7a0, docs/engine/decodes/wood_list.md) -
# ring 16 round the DOOR cell, 2x2 blocks by max + min/2 then route length,
# unreachable blocks excluded, the door reservation, trees and piles in one
# order. `_wl_alloc` runs on the first turn of every step and before each
# query (FUN_004935c0; 0x496789..0x4967e0 and 0x496b92..0x496bd9). The playtester's
# 2026-10-12 stall (a crew sent at a beach tree or across the water, standing
# there for good) is now the cache's background route evaluation excluding the
# block, as in the engine - not a six-probe stand-in.
#
# In the game every step walks on engine positions (`_work_build_free`: the
# DOOR and FRONT points, construction.md 3.14; the tree walk to the thing's own
# point and the stroke, 0x18 and 4, too). The cell-level machine below is the
# stand-in for the unit tests with no People: "the site" there is `delivery_cell` (a cell beside the frame).
#   * The wander is BUILT (2026-10-21, B-MV5): 16 turns of the generic mover in
#     angle mode at the FUN_004d4f40 speed (mover.md §5.1), headings from the
#     GAME RNG as the engine's are (docs/history/DECISIONS.md). Without a People (unit tests
#     of the arithmetic) the old two-cells-along-a-heading stand-in
#     (`_wander_cell`, local LCG) still runs.
const HAUL_TO_SITE := 1
const HAUL_START := 2
const HAUL_APPROACH := 3
const HAUL_CHOP := 4
const HAUL_HAMMER := 5
const HAUL_SEEK := 0x11
const HAUL_AT_SITE := 0x16
const HAUL_TO_TREE := 0x18
const HAUL_WANDER := 0x1b
const HAUL_GIVE_UP := 0x32

const HAUL_SEEK_MASK := 7          # a byte test of +0x2e against 7 in 0x11
const HAUL_SEEK_COUNT := 8         # `+0x70 = 8` on 0x11's entry
const HAUL_PAUSE := 3              # FUN_00439740's `+0x70 = 3`
const HAUL_WANDER_TURNS := 0x10    # 0x1b's `+0x70 = 0x10`
const HAUL_TREE_TURNS := 0x400     # 0x18's `+0x70 = 0x400`
const HAUL_HAMMER_TURNS := 8       # 5's `+0x70 = 8`
const HAUL_GIVE_UP_MASK := 3       # a byte test of +0x2e against 3 in 0x32


func _work_build(world, p: Dictionary, m: Dictionary) -> void:
	# A vehicle yard's lodger runs the same FUN_00496750(P, 0) (vehicles.md
	# 2.2), its door and front the YARD BUILDING's (plan_points).
	if _can_free_walk():
		_work_build_free(world, p, m)
		return
	_work_build_cells(world, p, m)


# The cell-level job 7 (the tests' stand-in with no People).
func _work_build_cells(world, p: Dictionary, m: Dictionary) -> void:
	var step := int(m.get("job_step", HAUL_START))
	if bool(m.get("rejob", false)) or step == 0:
		# `person[+0x0c] & 0x40000000`, the "your job changed" bit: 0x4967f2
		# restarts the machine at 2 with the entry flag set.
		m["rejob"] = false
		_haul_go(m, HAUL_START)
		step = HAUL_START
	var entry := bool(m.get("job_entry", true))
	m["job_entry"] = false
	var jt := int(m.get("jt", 0))
	if entry:
		_wl_alloc(p, m)      # the first turn of every step (+0x0f & 0x40, 0x496789)
	match step:
		HAUL_START:
			if int(p["building"]) < 0:
				_haul_go(m, HAUL_SEEK)
				return
			if entry:
				_send(p, m, JOB_BUILD, _leg_delivery(p, m))
			if (jt & 1) == 0 and _at_cell(m, _leg_delivery(p, m)):
				_haul_go(m, HAUL_AT_SITE)
		HAUL_AT_SITE:
			if entry:
				# 0x496c9f: FUN_00493f10 asks the site's door cell for its
				# first wood-flagged scenery thing (row flag 4 — a tree or a
				# WOOD PILE) and goes straight for it (0x18).
				# The DOOR cell is where job 3 (step 1) and job 1 put their wood
				# down; the stand-in's own delivery cell (the nearest mid-edge)
				# is checked after it.
				var here = _source_on_cell(door_cell(p), int(p["owner"]))
				if here == null:
					here = _source_on_cell(_leg_delivery(p, m), int(p["owner"]))
				if here != null:
					m["job_tree"] = here
					_haul_go(m, HAUL_TO_TREE)
					return
				m["job_timer"] = HAUL_PAUSE
			if _haul_tick(m):
				_haul_go(m, HAUL_SEEK)
		HAUL_SEEK:
			if entry:
				m["job_timer"] = HAUL_SEEK_COUNT
			if int(m.get("carrying", 0)) > 0:
				# 0x496b5e: holding wood -> step 5, WHEREVER he stands. Step 5
				# (0x496b17) is 8 turns and then FUN_004a7860(person, plan,
				# carried) (0x496b51), and the mover has no range test.
				_haul_go(m, HAUL_HAMMER)
				return
			if (jt & HAUL_SEEK_MASK) != 0:
				return
			var tree = _seek_source(world, p, m)
			if tree != null:
				p["no_wood"] = false
				m["job_tree"] = tree
				_haul_go(m, HAUL_TO_TREE)
				return
			p["no_wood"] = true                       # plan[+0x14] |= 0x1000
			if _haul_tick(m):
				_haul_go(m, HAUL_WANDER)
		HAUL_WANDER:
			if _can_free_walk():
				_wander_free(p, m, entry)
				return
			if entry:
				m["job_timer"] = HAUL_WANDER_TURNS
				_send(p, m, JOB_BUILD, _wander_cell(world, p, m))
			var t = m.get("job_target", null)
			if _haul_tick(m) or (t is Vector2i and _at_cell(m, t)):
				_haul_go(m, HAUL_SEEK)
		HAUL_TO_TREE:
			var tree = m.get("job_tree", Vector2i(-1, -1))
			if _src_wood(tree) <= 0:
				_haul_go(m, HAUL_GIVE_UP)
				return
			var at := _approach(world, _src_cell(tree))
			if entry:
				m["job_timer"] = HAUL_TREE_TURNS
				_src_claim(tree)
				_send(p, m, JOB_BUILD, at, true)
			if _haul_tick(m):
				_haul_go(m, HAUL_GIVE_UP)
			elif _at_cell(m, at):
				_haul_go(m, HAUL_CHOP)
		HAUL_CHOP:
			var tree = m.get("job_tree", Vector2i(-1, -1))
			if _src_wood(tree) <= 0:
				_chop_end(p, m)
				_haul_go(m, HAUL_START)
				return
			if entry:
				m["job_timer"] = types.person_chop_turns(int(m.get("subtype", 2)))
				var tc := _src_cell(tree)
				_emit("chop", p, {"member": m, "tx": tc.x, "ty": tc.y,
					"pile": tree is int})
			if not _haul_tick(m):
				return
			_chop_end(p, m)
			m["carrying"] = int(m.get("carrying", 0)) + _src_take(tree, _carry_room(m), int(m.get("owner", -1)))
			_haul_go(m, _after_chop_step(p, m))
		HAUL_TO_SITE, HAUL_APPROACH:
			var d := _leg_delivery(p, m)
			if entry:
				_send(p, m, JOB_BUILD, d)
			if _at_cell(m, d):
				_haul_go(m, HAUL_APPROACH if step == HAUL_TO_SITE else HAUL_HAMMER)
		HAUL_HAMMER:
			if entry:
				m["job_timer"] = HAUL_HAMMER_TURNS
			if not _haul_tick(m):
				return
			_deliver(p, m)
			# The handler returns 2 (0x496b34) and the command handler writes it as the
			# job (0x495895): back on the free list.
			m["job"] = JOB_IDLE
			m["job_step"] = 0
			m["rejob"] = true        # 0x495898 sets the bit with every job write
		HAUL_GIVE_UP:
			var d2 := _leg_delivery(p, m)
			if entry:
				_send(p, m, JOB_BUILD, d2)
			if (jt & HAUL_GIVE_UP_MASK) == 0 \
					and absi(PopWorld.wrap_delta(int(m.get("gx", 0)), d2.x)) <= 2 \
					and absi(PopWorld.wrap_delta(int(m.get("gy", 0)), d2.y)) <= 2:
				_haul_go(m, HAUL_SEEK)
		_:
			_haul_go(m, HAUL_START)


func _haul_go(m: Dictionary, step: int) -> void:
	m["job_step"] = step
	m["job_entry"] = true
	# Every step's entry issues its own walk (FUN_004e9d80 in each entry
	# block), so forget the last one: `_send` stays quiet for a repeat of the
	# same cell, and a walker the last order stranded would never be re-sent.
	m.erase("job_target")


# `FUN_004391a0`'s countdown: `+0x70 -= 1 ; return +0x70 == 0`.
# OURS (Ascension, sim/Frost.gd): while the plan being worked is FROZEN by a
# Blizzard (`_haul_frozen`, set per plan by `turn`), the countdown moves on
# every second call only - the chop stroke, the hammer and the waits take twice
# as long, so the wood comes in at half rate. The toggle lives on the member.
var _haul_frozen := false


func _haul_tick(m: Dictionary) -> bool:
	if _haul_frozen:
		var ft := int(m.get("frz_haul", 0)) ^ 1
		m["frz_haul"] = ft
		if ft != 0:
			return false
	elif m.has("frz_haul"):
		m.erase("frz_haul")
	var t := int(m.get("job_timer", 0)) - 1
	m["job_timer"] = t
	return t <= 0


func _chop_end(p: Dictionary, m: Dictionary) -> void:
	_emit("chop_done", p, {"member": m})


# Where a walk to a tree ENDS: a beach tree is reached from the land beside it
# (World.walk_target — FUN_004e9e80's coast nudge).
func _approach(world, c: Vector2i) -> Vector2i:
	if world != null and world.has_method("walk_target"):
		return world.walk_target(c.x, c.y)
	return c


# A wood SOURCE is a tree's cell (Vector2i) or a wood pile's id (int): the
# engine's hauler holds a thing index and calls the same generic scenery
# routines on either (FUN_004a8e20 claim, FUN_004a7860 take).
func _src_wood(src) -> int:
	if src is int:
		return piles.wood_of(src) if piles != null else 0
	if src is Vector2i:
		return tree_wood(src.x, src.y)
	return 0


func _src_cell(src) -> Vector2i:
	if src is int:
		return piles.cell_of(src) if piles != null else Vector2i(-1, -1)
	return src if src is Vector2i else Vector2i(-1, -1)


func _src_claim(src) -> void:
	if src is int:
		if piles != null:
			piles.claim(src)
	elif src is Vector2i:
		claim_tree(src)


func _src_take(src, amount: int, owner: int) -> int:
	if src is int:
		return piles.take(src, amount) if piles != null else 0
	if src is Vector2i:
		return take_wood(src, amount, owner)
	return 0


# FUN_00493f10(cell, owner) (0x493f10..0x493f90): behind the fog gate (a
# single-player owner who is the local player, fog on, `cell & 8` unexplored ->
# nothing), the FIRST type-5 thing on the cell's list (newest arrival first,
# cell_scenery) whose row has flag 4 - a tree or a wood pile. DECODED
# (construction.md 11): it tests nothing else - no FULL test (FUN_004a8e10 is
# not called) - and neither does the caller (0x496cfa..0x496d14 stores the
# thing's id in +0x72 and goes straight to step 0x18), whose claim
# FUN_004a8e20 quietly does nothing on a FULL thing (_src_claim), so a hauler
# may walk to a source others have filled and take what is left.
func _source_on_cell(c: Vector2i, owner := -1):
	c = Vector2i(PopWorld.wrapc(c.x), PopWorld.wrapc(c.y))
	if wood_world != null and not wood_world.visible(owner, WoodListWorld.packed_of_cell(c)):
		return null
	for t in cell_scenery(c):
		if (SCENERY_ROW_FLAGS[clampi(int(t["sub"]), 0, 23)] & SCN_WOOD) == 0:
			continue
		return t["key"]
	return null


# THE SITE'S WOOD LIST (docs/engine/decodes/wood_list.md; sim/WoodList.gd).
#
# Step 0x11 asks the cache, never the map: `FUN_004935c0` finds or makes the
# plan's slot (keyed by the door cell, cached in the plan's +0x66), then
# `FUN_00493910(slot, &tree, P, wait = 1, skip_own = 0)` answers 0 with the
# first free tree in LIST order - the nearest 2x2 block (route length once the
# background evaluation has reached it), its cell nearest the door, the cell's
# first non-FULL wood source - or anything else (pending, nothing in reach,
# nothing left) and the plan's no-wood bit goes up. Nothing beyond ring 16 of
# the door is ever fetched. Trees and piles are one kind here.
#
# `plan_door_units` - FUN_004b9fc0 is the plan point plus the SHAPES
# record's door offset (plan_points). A vehicle yard's run is a BUILDING
# target, so its door is FUN_004044b0's point (plan_points' yard arm, the same
# point job 7 walks to); only a yard whose building has no SHAPES door, and a
# plan with no model (the arithmetic unit tests), fall back to a cell centre.
func plan_door_units(p: Dictionary) -> Vector2i:
	if bool(p.get("yard", false)) and _buildings != null:
		var yb = _buildings.get_building(int(p.get("building", -1)))
		if yb != null:
			var yd: Vector2i = _buildings.door_units(yb)
			if yd.x >= 0:
				return yd
	if p.has("deliver_cell"):
		return Idle.cell_centre(p["deliver_cell"])
	# FUN_004b9fc0 itself (plan_points), when the SHAPES record is known.
	if _buildings != null and String(p.get("model", "")) != "" \
			and not _buildings._shape_rec(String(p["model"]), int(p.get("angle", 0))).is_empty():
		return plan_points(p)[0]
	if _buildings != null and String(p.get("model", "")) != "":
		var du: Vector2i = _buildings.door_units({"model": p["model"], "gx": p["gx"],
			"gy": p["gy"], "angle": p.get("angle", 0)})
		if du.x >= 0:
			return du
	return Idle.cell_centre(delivery_cell(p, {}))


# The slot key: the door point >> 8, & 0xfefe (one CELL in half-cell bytes).
func wl_key(p: Dictionary) -> int:
	var d := plan_door_units(p)
	return WoodList.coord((d.x >> 8) & 0xfe, (d.y >> 8) & 0xfe)


# FUN_00493770 on a BUILDING's own slot (`&b+0x66`, the hut's upgrade fetch,
# Main._upgrade_fetch): its state-2 enter FUN_004049d0 releases it (0x404b0c),
# i.e. a repaired building going back to operating. Otherwise it lapses.
func wl_release_building(b: Dictionary) -> void:
	if wood_list == null or not b.has("wl_key"):
		return
	b["wl_slot"] = wood_list.release(int(b.get("wl_slot", 0xff)), int(b["wl_key"]))


# FUN_004935c0(&plan+0x66, key, plan angle, person): the plan's slot, made on
# first use and found again by key after it lapsed. Returns the slot (0xff when
# the table is full).
func _wl_alloc(p: Dictionary, m: Dictionary) -> int:
	if not p.has("wl_key"):
		p["wl_key"] = wl_key(p)
	var r: Array = wood_list.alloc(int(p.get("wl_slot", 0xff)), int(p["wl_key"]),
		int(p.get("angle", 0)), wood_world.person_id(m))
	p["wl_slot"] = int(r[0])
	return int(r[1])


# FUN_00493770: the plan was deleted (0x4ba575) or its building completed
# (0x404b0c).
func wl_release(p: Dictionary) -> void:
	if wood_list == null or not p.has("wl_key"):
		return
	p["wl_slot"] = wood_list.release(int(p.get("wl_slot", 0xff)), int(p["wl_key"]))


# FUN_00493af0, once a game turn (Main, before the thinks; a bare Construction
# calls it from `turn`).
func wood_turn() -> void:
	wood_world.begin_turn()
	wood_list.turn()


# FUN_00494f50 for a wood source that just appeared (a regrown tree, a pile, a
# cell the fog reveal uncovered): into every slot within 16 cells.
func wl_insert(thing: int) -> void:
	if wood_list != null and wood_list.live > 0:
		wood_list.insert(thing)


# The hauler's step 0x11: the source to walk to - a tree's cell (Vector2i) or a
# pile's id (int) - or null (the plan's no-wood bit).
func _seek_source(_world_unused, p: Dictionary, m: Dictionary):
	var slot := _wl_alloc(p, m)
	var r: Array = wood_list.query(slot, wood_world.person_id(m), true, false)
	if wl_trace:
		var dc := WoodListWorld.cell_of_packed(int(p.get("wl_key", 0)))
		var sc: Vector2i = Vector2i(-1, -1)
		if int(r[0]) == 0:
			var src = wood_world.construction_source(int(r[1]))
			sc = src if src is Vector2i else wood_world.piles_cell(int(src))
		print("WL_FETCH plan=%d owner=%d ret=%d door=%s src=%s dist=%d live=%d" % [
			int(p.get("id", -1)), int(m.get("owner", -1)), int(r[0]), str(dc), str(sc),
			maxi(absi(PopWorld.wrap_delta(dc.x, sc.x)), absi(PopWorld.wrap_delta(dc.y, sc.y))) if sc.x >= 0 else -1,
			wood_list.live])
	if int(r[0]) != 0:
		return null
	return wood_world.construction_source(int(r[1]))


# --- THE CREW'S ENGINE POINTS AND WALKS (construction.md 3.14, DECODED) ------
#
# Jobs 2 and 7 walk on ENGINE positions with the generic mover, as job 8 does,
# to the plan's two SHAPES points:
#   FUN_004b9fc0  the DOOR point  = corner + (s8 rec[+6] * 64, s8 rec[+7] * 64)
#   FUN_004ba130  the FRONT point = corner + (s8 rec[+4] * 64, s8 rec[+5] * 64)
# with corner = ((plan[+0x68].x & 0xfe) << 8, (.y & 0xfe) << 8) and
# plan[+0x68] = the anchor's half-cell bytes minus the record's origin
# (rec[+2], rec[+3]) (0x4b9297). The front point is ON the building - the
# centre region of its footprint - and the door point just outside its face.
# Every arrival box is `|s16(a) - s16(b)| < R` on both axes with NO torus fold
# (FUN_00432da0 and its callers), tested on even `+0x2e` turns.
const BOX_NEAR := 0x70          # 0x38 + 0x38 (FUN_00438ca0(p, 0x38), FUN_00439480)
const BOX_DOOR_FAR := 0x438     # FUN_00438ca0(p, 0x400): 0x400 + 0x38
const BOX_HAUL_DOOR := 0xf8     # job 7 step 4: within 0xf8 of the door -> step 3
const BOX_GIVE_UP := 0x438      # job 7 step 0x32
const HAMMER_STRAIGHT := 0x138  # FUN_00438db0: straight within this of the door point (0x438e1d)
const PASS_OWN_SHELL := 0x1     # `+0x10 = (+0x10 & 0xfffefff8) | 1` (FUN_00438db0)
const IDLE_DOOR_FAR := 0x36
const IDLE_DOOR := 1
const IDLE_FRONT := 3
const STEP_OFF_TURNS := 3       # FUN_00439740's `+0x70 = 3`


# THE CREW POINT — command 6's job-1 entry (0x4956b8..0x495702):
# `+0x68 = FUN_00432520(FUN_00409dd0(target))`, written on every joiner's first
# job turn and by nothing else in the crew's jobs, and left in place when the
# command ends (its flags carry 0x100). So when a plan completes, is cancelled
# or loses a man, he walks to this point's cell (state 17) and takes a slot
# from there (state 19) — the whole crew bunch on ONE cell.
#   FUN_00409dd0, a plan (+0x2a == 9): the door point FUN_004b9fc0 slid 0x200
#     along `+0x26 + 0x200` (FUN_004e6a70). A plan's +0x26 is 0 (the thing
#     creator FUN_004ed8a0 zeroes the record and nothing writes it), so the
#     point is the door point plus (512, 0): one cell grid +x of the door.
#   FUN_00409dd0, a building (a vehicle yard's crew): its door FUN_004044b0
#     slid 0x200 along its own angle + 0x200.
#   FUN_00432520: a point whose cell carries the building marker (cell[+1] & 2)
#     becomes that building's door (FUN_004044b0).
# Held to the exe by the `crew_gather` oracle (level1_hut_race.md §6).
const CREW_SLIDE := 0x200


# FUN_004b9fc0 for a plan that is not a wall piece: the corner of +0x68's
# half-cell bytes plus the SHAPES door offsets (s8) times 64.
static func plan_door_raw(org_x: int, org_y: int, s6: int, s7: int) -> Vector2i:
	return Vector2i((((org_x & 0xfe) << 8) + _s8(s6) * 64) & 0xffff,
		(((org_y & 0xfe) << 8) + _s8(s7) * 64) & 0xffff)


# FUN_004044b0: the building's +0x7a/+0x7c minus its SHAPES origin (rec[+2],
# rec[+3]) times 256, plus the door offsets (s8) times 64. No snapping.
static func building_door_raw(bx: int, by: int, s2: int, s3: int, s6: int, s7: int) -> Vector2i:
	return Vector2i((bx - (s2 & 0xff) * 0x100 + _s8(s6) * 64) & 0xffff,
		(by - (s3 & 0xff) * 0x100 + _s8(s7) * 64) & 0xffff)


# FUN_00409dd0's slide: FUN_004e6a70(door, angle + 0x200, 0x200).
static func crew_slide(door: Vector2i, angle: int) -> Vector2i:
	return Phys.move(door.x, door.y, (angle + 0x200) & 0x7ff, CREW_SLIDE)


static func _s8(v: int) -> int:
	v &= 0xff
	return v - 256 if v >= 128 else v


func crew_dest(p: Dictionary) -> Vector2i:
	var pt: Vector2i
	if bool(p.get("yard", false)) and _buildings != null:
		var yb = _buildings.get_building(int(p.get("building", -1)))
		if yb == null:
			return plan_points(p)[0]
		pt = crew_slide(_buildings.door_units(yb), int(yb.get("angle", 0)))
	else:
		pt = crew_slide(plan_points(p)[0], 0)    # a plan's +0x26 is 0
	# FUN_00432520
	if _buildings != null:
		var bid: int = _buildings.marker_building_on_cell((pt.x >> 9) & 127, (pt.y >> 9) & 127)
		var b = _buildings.get_building(bid) if bid >= 0 else null
		if b != null:
			var du: Vector2i = _buildings.door_units(b)
			if du.x >= 0:
				pt = du
	return pt


func plan_points(p: Dictionary) -> Array:
	# A vehicle yard is a BUILDING target: FUN_00496750 takes its door from
	# FUN_004044b0 and its front from FUN_00404420 (the `+0x2a == 9` test picks
	# FUN_004b9fc0 for a plan only, construction.md 3.13).
	if bool(p.get("yard", false)) and _buildings != null:
		var yb = _buildings.get_building(int(p.get("building", -1)))
		if yb != null:
			var yd: Vector2i = _buildings.door_units(yb)
			var yf: Vector2i = _buildings._units_point(yb, "front_grid")
			if yd.x >= 0 and yf.x >= 0:
				return [yd, yf]
	var rec := {}
	if _buildings != null and String(p.get("model", "")) != "":
		rec = _buildings._shape_rec(String(p["model"]), int(p.get("angle", 0)))
	if rec.is_empty() or not rec.has("sides") or not rec.has("org"):
		var c := Idle.cell_centre(delivery_cell(p, {}))
		return [c, c]
	var org: Array = rec["org"]
	var sd: Array = rec["sides"]
	var hx: int = (2 * int(p["gx"]) - int(org[0])) & 0xff
	var hy: int = (2 * int(p["gy"]) - int(org[1])) & 0xff
	var cx: int = (hx & 0xfe) << 8
	var cy: int = (hy & 0xfe) << 8
	var door := Vector2i((cx + int(sd[2]) * 64) & 0xffff, (cy + int(sd[3]) * 64) & 0xffff)
	var front := Vector2i((cx + int(sd[0]) * 64) & 0xffff, (cy + int(sd[1]) * 64) & 0xffff)
	return [door, front]


# `|movsx(a) - movsx(b)| < r` on both axes (no fold). The engine's movsx is of
# the FILE-frame word, so the window breaks at the file's 0x8000, not at our
# recentred line: `Phys.fx`/`fy` read our word in the file frame (Main sets
# `EnginePhysics.file_origin` at every level load; docs/engine/recentre.md).
func _box(m: Dictionary, pt: Vector2i, r: int) -> bool:
	return _box_pt(Vector2i(int(m["px"]), int(m["py"])), pt, r)


func _box_pt(at: Vector2i, pt: Vector2i, r: int) -> bool:
	return absi(Phys.fx(at.x) - Phys.fx(pt.x)) < r and absi(Phys.fy(at.y) - Phys.fy(pt.y)) < r


func _even(m: Dictionary) -> bool:
	return (int(m.get("jt", 0)) & 1) == 0


# Another system ordered him off the mover (Main._order_unit erases px/py when
# the AI's PUT_PERSON_IN_DT / HOUSE takes a crew builder, as the engine's finder
# 0x4f7dc0 does) while his job step is a free walk: re-seat him and run the
# step's entry again, as _wander_free and _work_flatten do.
func _reseat(m: Dictionary) -> void:
	if not m.has("px") or not m.has("py"):
		_ensure_free(m)
		m["job_entry"] = true


func _ensure_free(m: Dictionary) -> void:
	if not bool(m.get("wc_free", false)) or bool(m.get("ew", false)) or not m.has("px"):
		WalkCast.go_free(_people, m)


# A walk's first turn (FUN_00438ca0 / FUN_00438db0 / 0x17): free, the point,
# the speed roll (FUN_004d4f40), the walk pose, and FACE the point.
func _fw(m: Dictionary, pt: Vector2i) -> void:
	_ensure_free(m)
	EngineWalk.release_route(m)
	m["ew_goal"] = Vector2i(pt.x & 0xffff, pt.y & 0xffff)     # +0x4f, the goal
	WalkCast.aim_point(m, pt.x, pt.y)
	m["speed"] = _walk_speed(m)
	m["fanim"] = "run_wood" if int(m.get("carrying", 0)) > 0 else "run"
	m["facing"] = Phys.bearing(Phys.s16(pt.x - int(m["px"])), Phys.s16(pt.y - int(m["py"])))


# FUN_004e9d80 for a crew walk (every job-7 walk but step 3's short one):
# the straight start above, then FUN_004e9e80 - Main's `route_walk`, which
# rewrites the goal `+0x4f` (`ew_goal`) to a building's door when the point
# lies on a marker cell he may not enter, and plans the route the waypoint
# step follows. Unset (unit tests with no Main): the straight walk alone.
func _rw(m: Dictionary, pt: Vector2i) -> void:
	_fw(m, pt)
	_route_walk(m, pt)


func _route_walk(m: Dictionary, pt: Vector2i) -> void:
	if route_walk.is_valid() and m.has("px"):
		route_walk.call(m, pt)


# The goal a walk's arrival test measures from: `+0x4f` as FUN_004e9e80 left
# it (`ew_goal`), the point handed in when nothing has rewritten it.
func _goal(m: Dictionary, pt: Vector2i) -> Vector2i:
	var g = m.get("ew_goal", null)
	return g if g is Vector2i else pt


# Pass bit 1 (FUN_00438db0, job 2's entry on a footprint): he may cross his
# own plan or its shell (PassThrough bit 0x1).
func _set_pass(p: Dictionary, m: Dictionary) -> void:
	m["pass_ctx"] = {"bits": PASS_OWN_SHELL, "owner": int(m.get("owner", -1)),
		"has_job": true, "job_building": -1, "job_shell": int(p.get("building", -1)),
		"target_building": -1}


# FUN_004391a0's per-turn body: every 32nd turn of `+0x2e` one game-RNG word
# turns him on the spot (`+0x57 = rand & 0x7ff`, angle mode); then the count.
func _wait_391a0(m: Dictionary) -> bool:
	if (int(m.get("jt", 0)) & 0x1f) == 0 and bool(m.get("wc_free", false)):
		WalkCast.aim_heading(m, int(_people.rand()) & 0x7ff)
		m["speed"] = 0
	return _haul_tick(m)


# Is the cell's `+8` id set (a building's or a plan's marker cell)?
func _cell_has_id(c: Vector2i) -> bool:
	if _buildings != null and int(_buildings.marker_building_on_cell(c.x, c.y)) >= 0:
		return true
	for id in plans:
		if plan_flags_cell(int(id), c, _buildings):
			return true
	return false


func _cell_of(m: Dictionary) -> Vector2i:
	if m.has("px"):
		return Vector2i((int(m["px"]) >> 9) & 127, (int(m["py"]) >> 9) & 127)
	return Vector2i(int(m.get("gx", 0)), int(m.get("gy", 0)))


# FUN_00439740, "step off a footprint": a heading +-0x100 of his own, walk, and
# 3 turns once his cell holds no id.
func _step_off_start(m: Dictionary) -> void:
	_ensure_free(m)
	var h := (int(m.get("facing", 0)) + (int(_people.rand()) & 0x1ff) - 0x100) & 0x7ff
	WalkCast.aim_heading(m, h)
	m["speed"] = _walk_speed(m)
	m["fanim"] = "run_wood" if int(m.get("carrying", 0)) > 0 else "run"
	m["job_timer"] = STEP_OFF_TURNS


func _step_off_turn(m: Dictionary) -> bool:
	if _cell_has_id(_cell_of(m)):
		m["job_timer"] = STEP_OFF_TURNS
		return false
	return _haul_tick(m)


# The building door a pile dropped on `c`'s neighbour is nudged toward
# (FUN_004a8ce0): the door point of the thing named by `c`'s `+8` when the
# cell carries 0x200 or 0x400 - a building (FUN_004044b0) or a plan
# (FUN_004b9fc0). null when there is none.
func door_of_cell(c: Vector2i, buildings = null):
	var bl = buildings if buildings != null else _buildings
	if bl != null:
		var bid := int(bl.marker_building_on_cell(c.x, c.y))
		if bid >= 0:
			var b = bl.get_building(bid)
			if b != null:
				var sm: Array = bl.side_markers(b)
				if not sm.is_empty():
					return sm[0]
			return null
	for id in plans:
		if plan_flags_cell(int(id), c, bl):
			return plan_points(plans[id])[0]
	return null


# Job 2 on engine positions - FUN_004958f0 step for step (construction.md 3.14).
func _work_idle_free(world, p: Dictionary, m: Dictionary) -> void:
	if _knocked(m):
		return
	var step := int(m.get("job_step", 0))
	# `plan[+0x92]`, the building thing. The engine creates it (0x4b8a59)
	# before it hands the crew to job 2 (0x4b8ab3), so the crew's entry on the
	# shell's own turn already sees it; ours raises the building from the
	# "shell" event after this pass, so a plan in state 2 counts as shell up.
	var shell := int(p.get("building", -1)) >= 0 or int(p["state"]) == STATE_BUILD
	if bool(m.get("rejob", false)) or not (step in [IDLE_DOOR_FAR, IDLE_DOOR, IDLE_FRONT, IDLE_MILL, IDLE_WORK]):
		# 0x495908: CL = the low byte of his own cell's +8 word.
		m["rejob"] = false
		# 0x49593d: `+0xaa = 1` on every (re)entry. Steps 1, 3 and 0x17 clear
		# it at their head (0x4959ac, 0x4959da, 0x495ba7) and step 4 counts
		# it down (0x495b69); step 0x36, the far walk to the door, leaves it
		# set - so a man walking in from beyond 0x400 of the door is not on
		# the free list until he gets there.
		m["c6_aa"] = 1
		var on_fp := _cell_has_id(_cell_of(m))
		step = IDLE_DOOR_FAR if (shell and not on_fp) else IDLE_MILL
		_haul_go(m, step)
		_ensure_free(m)
		if on_fp:
			_set_pass(p, m)
	_reseat(m)
	# THE MOVER RUNS BEFORE THE STEP (the person think FUN_004d32b0 calls
	# FUN_004e6d00 at 0x4d32d6, ahead of the state switch that reaches the
	# command-6 job handler): a step's entry sets the walk, the facing and the
	# speed, and the mover takes them on the NEXT turn; the arrival tests
	# below read the position the mover has just left (level1_hut_race.md 13).
	_mover_turn(m)
	var entry := bool(m.get("job_entry", true))
	m["job_entry"] = false
	var pts := plan_points(p)
	var door: Vector2i = pts[0]
	var front: Vector2i = pts[1]
	if step == IDLE_DOOR or step == IDLE_FRONT or step == IDLE_MILL:
		m["c6_aa"] = 0
	elif step == IDLE_WORK and int(m.get("c6_aa", 0)) != 0:
		m["c6_aa"] = int(m["c6_aa"]) - 1
	match step:
		IDLE_DOOR_FAR, IDLE_DOOR:
			if entry:
				_fw(m, door)
			if _even(m) and _box(m, door, BOX_DOOR_FAR if step == IDLE_DOOR_FAR else BOX_NEAR):
				_haul_go(m, IDLE_DOOR if step == IDLE_DOOR_FAR else IDLE_FRONT)
		IDLE_FRONT:
			if entry:
				_set_pass(p, m)
				_fw(m, front)
			if _even(m) and _box(m, front, BOX_NEAR):
				_haul_go(m, IDLE_MILL)
		IDLE_MILL:
			if entry:
				# 0x495ba7: A = the front point moved `typerec[+0x22]` (halved,
				# `sar 1`, with no shell - a WORD test of +0x92 here) along one
				# game-RNG angle (FUN_004e6a70), then a straight steer at A.
				var ang := int(_people.rand()) & 0x7ff
				var r: int = types.mill_radius(int(p["subtype"]))
				if not shell:
					r >>= 1
				var a: Vector2i = Phys.move(front.x, front.y, ang, r)
				m["mill_pt"] = a
				_set_pass(p, m)
				_fw(m, a)
			var mp: Vector2i = m.get("mill_pt", front)
			if _even(m) and _box(m, mp, BOX_NEAR):
				_haul_go(m, IDLE_WORK)
		IDLE_WORK:
			if entry:
				m["speed"] = 0
				if shell:
					# 0x495a3e..0x495abf: face the front point - and the engine
					# keeps only the LOW BYTE of the angle (a zero-extended byte of al, twice,
					# after FUN_00586074, the same in popTB), so
					# a hammerer always faces 0..0xff (+0x400 under the drawn
					# flip). Faithful, and named in construction.md 3.14.
					var a8: int = Phys.bearing(Phys.s16(front.x - int(m["px"])),
						Phys.s16(front.y - int(m["py"]))) & 0xff
					m["facing"] = a8
					if (int(m["flags"]) & PersonMoverO.F_ANGLE) != 0:
						m["panic_dir"] = a8
					m["drawn"] = ((a8 + 0x400) & 0x7ff) \
						if (int(m["flags"]) & PersonMoverO.F_DRAWN_FLIP) != 0 else a8
					m["fanim"] = "work"
					m["hammering"] = true
					var hc := Vector2i((front.x >> 9) & 127, (front.y >> 9) & 127)
					_emit("hammer", p, {"member": m, "tx": hc.x, "ty": hc.y, "sound": SND_BUILD})
					m["job_timer"] = IDLE_HAMMER_MIN + (int(_people.rand()) & IDLE_HAMMER_MASK)
				else:
					m["fanim"] = "stand_wood" if int(m.get("carrying", 0)) > 0 else "stand"
					m["job_timer"] = IDLE_STAND_MIN + (int(_people.rand()) & IDLE_STAND_MASK)
			if _haul_tick(m):
				if bool(m.get("hammering", false)):
					_hammer_end(p, m)
				_haul_go(m, IDLE_MILL)


# Job 7 on engine positions - FUN_00496750 step for step (construction.md 3.9,
# 3.14), the tree walk and the stroke (0x18, 4) included.
func _work_build_free(world, p: Dictionary, m: Dictionary) -> void:
	if _knocked(m):
		return
	var step := int(m.get("job_step", HAUL_START))
	if bool(m.get("rejob", false)) or step == 0:
		m["rejob"] = false
		_haul_go(m, HAUL_START)
		step = HAUL_START
	if step == HAUL_WANDER:
		_work_build_cells(world, p, m)     # the wander runs _wander_free itself
		return
	_reseat(m)
	# THE MOVER RUNS BEFORE THE STEP (the person think FUN_004d32b0 calls
	# FUN_004e6d00 at 0x4d32d6, ahead of the state switch that reaches the
	# command-6 job handler): a step's entry sets the walk, the facing and the
	# speed, and the mover takes them on the NEXT turn; the arrival tests
	# below read the position the mover has just left (level1_hut_race.md 13).
	_mover_turn(m)
	var entry := bool(m.get("job_entry", true))
	m["job_entry"] = false
	var jt := int(m.get("jt", 0))
	if entry:
		_wl_alloc(p, m)      # the first turn of every step (+0x0f & 0x40, 0x496789)
	var shell := int(p["building"]) >= 0
	var pts := plan_points(p)
	var door: Vector2i = pts[0]
	var front: Vector2i = pts[1]
	match step:
		HAUL_START:
			if not shell:
				_haul_go(m, HAUL_SEEK)
				return
			if entry:
				_rw(m, door)          # 0x4968bd: FUN_004e9d80, a ROUTED walk
			# 0x49694b: FUN_00432da0(pos, 0x38, +0x4f, 0x38) - against the goal
			# FUN_004e9e80 left, not the door point it was handed.
			if _even(m) and _box(m, _goal(m, door), BOX_NEAR):
				_haul_go(m, HAUL_AT_SITE)
		HAUL_AT_SITE:
			if entry:
				# 0x496c9f: the DOOR POINT's cell's first wood source -> 0x18.
				var here = _source_on_cell(Vector2i((door.x >> 9) & 127, (door.y >> 9) & 127), int(p["owner"]))
				if here != null:
					m["job_tree"] = here
					_haul_go(m, HAUL_TO_TREE)
					return
				_step_off_start(m)
			if _step_off_turn(m):
				_haul_go(m, HAUL_SEEK)
		HAUL_SEEK:
			if entry:
				_ensure_free(m)
				_stand(m)
				m["job_timer"] = HAUL_SEEK_COUNT
			if int(m.get("carrying", 0)) > 0:
				_haul_go(m, HAUL_HAMMER)      # 0x496b5e: deliver from where he stands
				return
			if (jt & HAUL_SEEK_MASK) != 0:
				return
			var tree = _seek_source(world, p, m)
			if tree != null:
				p["no_wood"] = false
				m["job_tree"] = tree
				_haul_go(m, HAUL_TO_TREE)
				return
			p["no_wood"] = true                       # plan[+0x14] |= 0x1000
			WalkCast.aim_heading(m, int(_people.rand()) & 0x7ff)
			m["speed"] = 0
			if _wait_391a0(m):
				_haul_go(m, HAUL_WANDER)
		HAUL_TO_SITE:
			if entry:
				_rw(m, door)          # FUN_00438ca0(p, 0x38): FUN_004e9d80 at 0x438ce4
			if _even(m) and _box(m, _goal(m, door), BOX_NEAR):
				_haul_go(m, HAUL_APPROACH)
		HAUL_APPROACH:
			if entry:
				# FUN_00438db0: pass bit 1, then STRAIGHT (FUN_004e9dd0) when
				# within 0x138 of the door point on both axes (0x438e1d), else
				# ROUTED (FUN_004e9d80, 0x438e4e). Arrival against +0x4f.
				_set_pass(p, m)
				if _box(m, door, HAMMER_STRAIGHT):
					_fw(m, front)
				else:
					_rw(m, front)
			if _even(m) and _box(m, _goal(m, front), BOX_NEAR):
				_haul_go(m, HAUL_HAMMER)
		HAUL_HAMMER:
			if entry:
				_ensure_free(m)
				_stand(m)
				m["job_timer"] = HAUL_HAMMER_TURNS
			if not _wait_391a0(m):
				return
			_deliver(p, m)
			m["job"] = JOB_IDLE
			m["job_step"] = 0
			m["rejob"] = true
		HAUL_GIVE_UP:
			if entry:
				_rw(m, door)          # 0x496f01: FUN_004e9d80
			if (jt & HAUL_GIVE_UP_MASK) == 0 and _box(m, _goal(m, door), BOX_GIVE_UP):
				_haul_go(m, HAUL_SEEK)
		HAUL_TO_TREE:
			# 0x496d38: first turn `+0x70 = 0x400`, FUN_004392a0 (the speed
			# roll, a routed walk to the thing's OWN point `+0x3d` and the
			# facing toward it), the claim FUN_004a8e20. Every turn (the first
			# too) the countdown -> 0x32 at 0, then FUN_004392a0 again: gone
			# (2) -> 0x32, even turns within 0x70 of `+0x4f` (1) -> 4.
			# (The `+0x10 & 0x10000000` arm, 0x496d4d -> 0x1b, reads the
			# planner's failure bit straight after FUN_004e9d80; our routed walk
			# plans later, and a failed plan reaches can't-get-there through
			# Main._reroute_request as every crew walk's does.)
			var tree = m.get("job_tree", null)
			var live: bool = tree != null and _src_wood(tree) > 0
			if entry:
				m["job_timer"] = HAUL_TREE_TURNS
				if live:
					var tp := _thing_pos(tree)
					_ensure_free(m)
					m["speed"] = _walk_speed(m)
					m["fanim"] = "run_wood" if int(m.get("carrying", 0)) > 0 else "run"
					EngineWalk.release_route(m)
					m["ew_goal"] = Vector2i(tp.x & 0xffff, tp.y & 0xffff)
					WalkCast.aim_point(m, tp.x, tp.y)
					_route_walk(m, tp)     # FUN_004e9d80 at 0x4392d7
					_face_point(m, tp)
					_src_claim(tree)
			if _haul_tick(m) or not live:
				_haul_go(m, HAUL_GIVE_UP)
				return
			var g: Vector2i = m.get("ew_goal", WalkCast.engine_pos(m))
			if _even(m) and _box(m, g, BOX_NEAR):
				_haul_go(m, HAUL_CHOP)
		HAUL_CHOP:
			# 0x4969b5: the target gone -> 2. First turn: a TREE (scenery row
			# flag 0x10, 0x496a00) takes the *_WORK pose (FUN_004d50d0: speed
			# 0), sound 1 and `+0x70 = person_type[+0x19]`; anything else (a
			# pile) `+0x70 = 3` and the idle pose (FUN_004d4ee0). Then
			# FUN_004391a0 - its 1-in-32 re-aim on the spot included - and at 0
			# FUN_004a7860(thing, person, WOOD_<person>) moves the wood.
			var tree = m.get("job_tree", null)
			if tree == null or _src_wood(tree) <= 0:
				_chop_end(p, m)
				_haul_go(m, HAUL_START)
				return
			if entry:
				m["speed"] = 0
				if tree is Vector2i:
					m["job_timer"] = types.person_chop_turns(int(m.get("subtype", 2)))
					var tc := _src_cell(tree)
					_emit("chop", p, {"member": m, "tx": tc.x, "ty": tc.y, "pile": false})
				else:
					m["job_timer"] = HAUL_PAUSE
					_stand(m)
			if not _wait_391a0(m):
				return
			_chop_end(p, m)
			m["carrying"] = int(m.get("carrying", 0)) + _src_take(tree, _carry_room(m), int(m.get("owner", -1)))
			_haul_go(m, _after_chop_step(p, m))
		_:
			_haul_go(m, HAUL_START)


# After the stroke (0x4969b5): no shell -> 3; else 1, or 3 already within 0xf8
# of the door point (every turn, no fold).
func _after_chop_step(p: Dictionary, m: Dictionary) -> int:
	if int(p["building"]) < 0:
		return HAUL_APPROACH
	if _can_free_walk():
		var door: Vector2i = plan_points(p)[0]
		var at := WalkCast.engine_pos(m)
		if _box_pt(at, door, BOX_HAUL_DOOR):
			return HAUL_APPROACH
		return HAUL_TO_SITE
	return HAUL_APPROACH if _at_cell(m, _leg_delivery(p, m)) else HAUL_TO_SITE


# --- the mover-driven crew walks (B-MV4, B-MV5) ---------------------------------
#
# A crew member on the wander or the flattener walks on ENGINE positions with
# the generic mover (sim/PersonMover.gd, via sim/WalkCast.gd) - the same way a
# formation member or the shaman's waterline walk does - and is handed back to
# the cell glide the moment his job is anything else. Without a People (the
# arithmetic unit tests) the old cell-level stand-ins run.

func _can_free_walk() -> bool:
	return _people != null and _people.get("mover") != null and _world != null


# Thrown by a spell and not yet landed (Tornado owns px/py until he settles), or
# in a fight (Combat does): the job does not walk him meanwhile.
func _knocked(m: Dictionary) -> bool:
	return bool(m.get("thrown", false)) or bool(m.get("airborne", false)) \
		or int(m.get("fight", 0)) != 0 or aboard(m)


# In a vehicle (+0x9f, our `held`) or on the leap out of one: the boat's
# driver moves him (sim/Vehicles.gd), the job waits, and the route is walked
# on from where the landing left it (the disembark moves `path_i` on).
static func aboard(m: Dictionary) -> bool:
	return int(m.get("held", 0)) != 0 and m.has("veh") or m.has("leap")


# Holding an attack command (0x15/0x13/0x1c in the special slot, or the
# attack's own sub-states: AttackStates `atk`, BuildingAttack `batk`): his
# command 6 is not the one executing (see `_work`).
func _attack_held(m: Dictionary) -> bool:
	return m.get("attack") != null or m.has("atk") or m.has("batk")


# Is this job one that keeps him free-positioned? Jobs 8, 2 and 7 (every step).
func _free_job(m: Dictionary, job: int) -> bool:
	if job in [JOB_FLATTEN, JOB_IDLE, JOB_ARRIVE, JOB_CLEAR, JOB_SHOO, JOB_STAND_CLEAR]:
		return true
	return job == JOB_BUILD


# FUN_004d4f40: `base + rand % max(base >> 2, 1)`, doubled under Bloodlust
# (`+0x16 & 8`); the game RNG (People.rand).
func _walk_speed(m: Dictionary) -> int:
	var base: int = int(speed_base.get(int(m.get("subtype", 2)), 48))
	var sp: int = base + int(_people.rand()) % maxi(base >> 2, 1)
	if (int(m.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		sp *= 2
	return sp


# Back to the cell glide, without the crew route (the glide reads `path` too).
func _free_release(m: Dictionary) -> void:
	if bool(m.get("wc_free", false)) and not bool(m.get("ew", false)):
		EngineWalk.release_route(m)
	WalkCast.release(m)


# The mover's turn for a free member (it runs before the state handler, 0x4d32d6),
# then FUN_004e6d00's tail, the waypoint step FUN_004eadc0 (waypoint_step.md
# §1): a route Main's re-route consumer found (`_reroute_request`) is followed
# waypoint by waypoint, steering at `+0x53` while the job's own arrival tests
# measure from its goal `+0x4f` (`ew_goal`).
func _mover_turn(m: Dictionary) -> void:
	if bool(m.get("crew_was_aboard", false)) and not aboard(m):
		# Landed: the disembark moved `path_i` on (Vehicles._disembark); he
		# steers at that waypoint, as the board's own advance would have him.
		m.erase("crew_was_aboard")
		var lp: Array = m.get("path", [])
		var li := int(m.get("path_i", 0))
		if li < lp.size():
			m["dest"] = EngineWalk.centre(lp[li])
			m["flags"] = (int(m.get("flags", 0)) | PersonMoverO.F_STEER) & ~PersonMoverO.F_ANGLE
	if m.has("c6_arrive") and bool(m.get("wc_free", false)):
		if bool(m["c6_arrive"]):
			m["flags"] = int(m["flags"]) | PersonMoverO.F_ARRIVE
		else:
			m["flags"] = int(m["flags"]) & ~PersonMoverO.F_ARRIVE
	# A FORMATION member (sim/FormationWalk.gd) is stepped by the formation
	# turn toward his slot at the leader's pace; the route's waypoint step
	# below still runs for him (FUN_004e6d00 steps the route for every
	# walker, member or not; the leader re-aims +0x57 at the slot next turn).
	if not bool(m.get("g_mem", false)):
		WalkCast.step(_people, m, _world)
	if bool(m.get("wc_free", false)) and not bool(m.get("ew", false)) \
			and not (m.get("path", []) as Array).is_empty() and m.has("px"):
		# FUN_004eadc0 whole: a route with a boat on it (or ending at an
		# airship) runs the boarding arms (waypoint_step.md 6) through Main's
		# finders; boarded, Main takes him aboard (`crew_boarded`).
		if route_find.is_valid():
			var r := EngineWalk.route_step(m, route_find.bind(m), route_board.bind(m),
				route_check.bind(m))
			if r == "boarded":
				m["crew_was_aboard"] = true
				events.append({"kind": "crew_boarded", "person": m})
		else:
			EngineWalk.waypoint_step(m)


func _stand(m: Dictionary) -> void:
	m["speed"] = 0
	m["fanim"] = "stand_wood" if int(m.get("carrying", 0)) > 0 else "stand"


# `|dx| < r and |dy| < r` with FUN_004e7a10's fold (`0xffff - |d|`). The fold
# is one short for a pair straddling the FILE frame's 0x8000 line, so the
# movsx is taken in the file frame (docs/engine/recentre.md, row 6).
func _near_goal(m: Dictionary, pt: Vector2i, r: int) -> bool:
	return PersonMoverO.fold_7a10(int(m["px"]), pt.x, Phys.file_origin.x) < r \
		and PersonMoverO.fold_7a10(int(m["py"]), pt.y, Phys.file_origin.y) < r


# Job 7 step 0x1b, the wander (mover.md §5.1) - there is no distance: 16 turns
# of the mover in ANGLE mode at the walk roll. First turn: `+0x70 = 16`, the door
# point; within 0x400 (FUN_004503f0: the torus Euclidean distance) of it the
# heading is one game-RNG word & 0x7ff, else the bearing to the door; the route
# is released (FUN_004ea460, which is ALL it does) and `+0x57 = heading ;
# +0x0c |= 0x1080`. Each turn the mover runs, then FUN_004394e0: on even `+0x2e`
# done when within 0x6f of `+0x4f` (the stale route goal, `route_goal`), and the
# countdown. Done -> step 0x11.
const WANDER_NEAR := 0x400
const WANDER_GOAL_BOX := 0x6f


func _wander_free(p: Dictionary, m: Dictionary, entry: bool) -> void:
	if _knocked(m):
		# A man the mover cannot walk (thrown, knocked) does nothing - but the
		# ENTRY must survive, or the next turn runs the non-entry branch on a man
		# who never went free and reads his missing `px` (28 script errors in the
		# 2026-10-22 level-2025 soak, before B-WL1; found there, fixed here).
		if entry:
			m["job_entry"] = true
		return
	if not entry and not m.has("px"):
		# He is on the wander but not on the engine mover: Main._order_unit erases
		# px/py when ANOTHER system orders a crew member (the AI's
		# PUT_PERSON_IN_DT / HOUSE walks take crew builders, as the engine's
		# finder 0x4f7dc0 does), and WalkCast.release hands him back the same
		# way. The non-entry branch below would read the missing `px` (37 script
		# errors in the 2026-10-23 level-2017 AI soak, docs/ai-audit.md). Re-seat
		# him by running the entry again - the precedent is _work_flatten's "a
		# lost engine position is re-seated, not a script error".
		entry = true
	if entry:
		m["job_timer"] = HAUL_WANDER_TURNS
		var door: Vector2i = plan_points(p)[0]       # FUN_004b9fc0, the door point
		WalkCast.go_free(_people, m)
		var pos := Vector2i(int(m["px"]), int(m["py"]))
		var heading: int
		if int(sqrt(float(PersonMoverO.dist2(pos, door)))) <= WANDER_NEAR:
			heading = int(_people.rand()) & 0x7ff
		else:
			heading = Phys.bearing(Phys.s16(door.x - pos.x), Phys.s16(door.y - pos.y))
		WalkCast.aim_heading(m, heading)
		m["speed"] = _walk_speed(m)
		m["fanim"] = "run"
		return
	_mover_turn(m)
	var goal = m.get("route_goal", null)
	var done := false
	if (int(m.get("jt", 0)) & 1) == 0 and goal is Vector2i:
		done = _near_goal(m, Vector2i(goal.x * 512 + 256, goal.y * 512 + 256), WANDER_GOAL_BOX)
	if _haul_tick(m):
		done = true
	if done:
		_free_release(m)
		_haul_go(m, HAUL_SEEK)


# 0x1b's heading: random within 0x400 (two cells) of the site, else toward it.
# In play `_can_free_walk()` holds and `_wander_free` runs the engine's wander
# (game-RNG heading, 16 turns of the mover, mover.md 5.1); this cell-level
# stand-in is reached only by unit tests with no People.
func _wander_cell(world, p: Dictionary, m: Dictionary) -> Vector2i:
	var d := _leg_delivery(p, m)
	var here := Vector2i(int(m.get("gx", d.x)), int(m.get("gy", d.y)))
	var far: bool = absi(PopWorld.wrap_delta(here.x, d.x)) > 2 \
		or absi(PopWorld.wrap_delta(here.y, d.y)) > 2
	if far:
		return d
	_rng = (_rng * 1103515245 + 12345) & 0x7fffffff
	var dirs := [Vector2i(0, -1), Vector2i(-1, -1), Vector2i(-1, 0),
		Vector2i(-1, 1), Vector2i(0, 1), Vector2i(1, 1), Vector2i(1, 0),
		Vector2i(1, -1)]
	var k := (_rng >> 16) & 7
	for i in range(8):
		var s: Vector2i = dirs[(k + i) & 7]
		var c := Vector2i(PopWorld.wrapc(here.x + 2 * s.x), PopWorld.wrapc(here.y + 2 * s.y))
		if world == null or (world.has_method("is_walkable") and world.is_walkable(c.x, c.y)):
			if not p["cells"].has(c):
				return c
	return d


func _leg_delivery(p: Dictionary, m: Dictionary) -> Vector2i:
	var d = m.get("deliver_to", null)
	if d is Vector2i:
		return d
	var c := delivery_cell(p, m)
	m["deliver_to"] = c
	return c


# Where a hauler puts its load down: the ring just OUTSIDE the footprint, not
# the origin. Sending them to the middle piles the whole crew onto the pad,
# which raises pair 6 against itself and blocks the very handover they are
# working toward. A brave hammers from beside the frame.
func delivery_cell(p: Dictionary, m: Dictionary) -> Vector2i:
	if p.has("deliver_cell"):
		return p["deliver_cell"]         # a vehicle yard: its door
	var lo := Vector2i(1 << 30, 1 << 30)
	var hi := Vector2i(-(1 << 30), -(1 << 30))
	var ox := int(p["gx"])
	var oy := int(p["gy"])
	for c in p["cells"]:
		var dx: int = PopWorld.wrap_delta(ox, c.x)
		var dy: int = PopWorld.wrap_delta(oy, c.y)
		lo.x = mini(lo.x, dx)
		lo.y = mini(lo.y, dy)
		hi.x = maxi(hi.x, dx)
		hi.y = maxi(hi.y, dy)
	# The nearest of the four mid-edge cells one step outside the box.
	var cands := [
		Vector2i(ox + lo.x - 1, oy + (lo.y + hi.y) / 2),
		Vector2i(ox + hi.x + 1, oy + (lo.y + hi.y) / 2),
		Vector2i(ox + (lo.x + hi.x) / 2, oy + lo.y - 1),
		Vector2i(ox + (lo.x + hi.x) / 2, oy + hi.y + 1),
	]
	var best: Vector2i = cands[0]
	var best_d := 1 << 30
	# A site on the shore has mid-edge cells in the sea; a hauler sent there
	# is an order the walker refuses, and the load never goes in. Ground first
	# (the cell-level stand-in's own rule), the sea only if there is nothing else.
	var dry: Array = []
	if _world != null:
		for c in cands:
			if _world.is_walkable(PopWorld.wrapc(c.x), PopWorld.wrapc(c.y)):
				dry.append(c)
	if not dry.is_empty():
		cands = dry
	for c in cands:
		var dx: int = PopWorld.wrap_delta(int(m.get("gx", ox)), c.x)
		var dy: int = PopWorld.wrap_delta(int(m.get("gy", oy)), c.y)
		var d: int = dx * dx + dy * dy
		if d < best_d:
			best_d = d
			best = c
	return Vector2i(PopWorld.wrapc(best.x), PopWorld.wrapc(best.y))


# Job 8, the flattener - `FUN_00497030` (mover.md §5.2, READ; no fixture). A
# machine on `person[+0xa8]` with the generic mover under it, on engine
# positions. The prologue clears 0x200|0x200000 every turn; the "job changed"
# bit (`rejob`) restarts it at 4.
#
#   4    stand 8 turns -> 7
#   7    0x200000. First turn: list the footprint, `r = rand() % n`, scan n cells
#        from r for the first that needs work (type 10: never) - none ends the
#        job. The stomp point is the cell's corner 0x80 along 0x100 (the cell's
#        own mask has bit 1, the placement marker) or, failing that, the first of
#        the neighbours (y-1), (x-1,y-1), (x-1) in the list that has it: 0x300,
#        0x500, 0x700. NONE has it -> the engine reads an UNINITIALISED stack
#        word (`local_4a4`) as the angle: whatever an earlier call left in that
#        stack slot, not a property of the game state, so no reimplementation
#        can reproduce it: we use 0x100 (an undefined read in the original,
#        construction.md 3.14 "Departures"). Straight steer (FUN_004e9dd0) + the walk
#        roll. Every turn 0x200 (the arrival clamp); within 0x1f of the point on
#        both axes -> 0x15
#   0x15 stand (FUN_00439240: speed 0 + stand pose on its first turn): the
#        shaman or a carrier 6 turns -> 8; anyone else 3 turns -> 0x1c
#   0x1c the JUMP anim: `frames * (reload + 1)` turns (brave 4, firewarrior 8) -> 9
#   8    the hop: z + 0x30 (`hop_z`, drawn by Main) -> 9, which grounds him
#   9    stand; still within 0x20 of the point: FUN_0044fde0 on THAT cell toward
#        the pad by `typerec[+0x42]` and sound 2; reached -> 4 (pick another),
#        else 0x15 (stomp it again). Not within 0x20 -> 7 (walk back)
#
# So he stomps ONE cell until it is level, standing 8 turns between cells - a
# brave lands a stomp every ~6 turns (the old stand-in landed one a turn).
# The boat house's water-side pad of 0 (FUN_004043f0, types 13/14 with mask bit
# 0x80) is `_pad_at`.
const FL_STAND := 4
const FL_PICK := 7
const FL_HOP := 8
const FL_STOMP := 9
const FL_FACE := 0x15
const FL_JUMP := 0x1c
const FL_STAND_TURNS := 8
const FL_CARRIER_TURNS := 6
const FL_BRAVE_TURNS := 3            # 0x497515 a 16-bit store of 3 to +0x70
const FL_ARRIVE_BOX := 0x1f
const FL_STOMP_BOX := 0x20
const FL_HOP_Z := 0x30                # step 8's an add of 0x30 to +0x41
const FL_CORNER := 0x80
const FL_JUMP_FRAMES := 4            # the brave bank's JUMP (selector 14): 4 frames
const FIREWARRIOR_RELOAD := 1        # selector 18 reloads 1: each frame held 2 draws


func _fl_go(m: Dictionary, step: int) -> void:
	m["job_step"] = step
	m["job_entry"] = true


# Does this footprint cell still need work? (`|alt - pad| > 1`, 0x4b86bc.)
func _fl_needs(world, p: Dictionary, c: Vector2i) -> bool:
	return absi(world.get_alt(c.x, c.y) - _pad_at(world, p, c)) > FLATTEN_TOLERANCE


# The footprint cells carrying SHAPES mask bit 0x01 (the placement marker).
func _fl_marks(p: Dictionary) -> Dictionary:
	var out := {}
	if _buildings == null or String(p.get("model", "")) == "":
		return out
	for off in _buildings.marker_offsets(String(p["model"]), int(p["angle"])):
		out[Vector2i(PopWorld.wrapc(int(p["gx"]) + int(off[0])),
			PopWorld.wrapc(int(p["gy"]) + int(off[1])))] = true
	return out


# The stomp point for cell `c`: its corner moved 0x80 along the angle its mask
# (or its neighbour's) picks.
func _fl_point(p: Dictionary, c: Vector2i) -> Vector2i:
	var marks := _fl_marks(p)
	var cells: Array = p["cells"]
	var angle := 0x100                    # the uninitialised-word case (see above)
	if not marks.has(c):
		for nb in [[0, -1, 0x300], [-1, -1, 0x500], [-1, 0, 0x700]]:
			var q := Vector2i(PopWorld.wrapc(c.x + int(nb[0])), PopWorld.wrapc(c.y + int(nb[1])))
			if q in cells and marks.has(q):
				angle = int(nb[2])
				break
	return Phys.move((c.x * 512) & 0xffff, (c.y * 512) & 0xffff, angle, FL_CORNER)


func _work_flatten(world, p: Dictionary, m: Dictionary) -> void:
	if not _can_free_walk():
		_work_flatten_cells(world, p, m)
		return
	if _knocked(m):
		return                           # in the air: the tornado's flight owns his position
	var step := int(m.get("job_step", 0))
	if bool(m.get("rejob", false)) or step == 0:
		m["rejob"] = false
		m.erase("hop_z")
		WalkCast.go_free(_people, m)
		_fl_go(m, FL_STAND)
		step = FL_STAND
	elif not bool(m.get("wc_free", false)) or bool(m.get("ew", false)):
		WalkCast.go_free(_people, m)
	var entry := bool(m.get("job_entry", true))
	m["job_entry"] = false
	_mover_turn(m)                       # the mover runs before the handler
	m["flags"] = int(m["flags"]) & ~(PersonMoverO.F_ARRIVE | PersonMoverO.F_SNAP)
	m["c6_arrive"] = false               # 0x49704f clears the command's clamp
	match step:
		FL_STAND:
			if entry:
				m["job_timer"] = FL_STAND_TURNS
				_stand(m)
			if _haul_tick(m):
				_fl_go(m, FL_PICK)
		FL_PICK:
			m["flags"] = int(m["flags"]) | PersonMoverO.F_SNAP
			if entry:
				var cells: Array = p["cells"]
				var n := cells.size()
				var r: int = int(_people.rand()) % n
				var pick := -1
				for k in range(n):
					var i := (r + k) % n
					if _fl_needs(world, p, cells[i]):
						pick = i
						break
				if pick < 0:
					m["job"] = JOB_IDLE            # return 2: the job is over
					m["job_step"] = 0
					m["rejob"] = true
					_free_release(m)
					return
				m["fl_idx"] = pick
				var pt := _fl_point(p, cells[pick])
				WalkCast.aim_point(m, pt.x, pt.y)
				m["speed"] = _walk_speed(m)
				# FUN_004d4f40 at 0x497358, after the straight steer: the WALK
				# pose, run row 5 (run_wood) for a carrier, else row 1.
				m["fanim"] = "run_wood" if int(m.get("carrying", 0)) > 0 else "run"
			m["flags"] = int(m["flags"]) | PersonMoverO.F_ARRIVE
			m["c6_arrive"] = true            # 0x497360 sets it again
			var dst: Vector2i = m["dest"]
			if _near_goal(m, dst, FL_ARRIVE_BOX):
				_fl_go(m, FL_FACE)
		FL_FACE:
			# BOTH arms stand a countdown through FUN_00439240, which on its
			# first turn calls FUN_004d4ee0 — the stand pose AND speed 0
			# (a 16-bit store of 0 to +0x5f at 0x4d4ee5) — and decrements +0x70
			# the same turn. The brave's arm (0x49750f..0x49752c) is `+0x70 =
			# 3`, that countdown, THEN 0x1c; it does not jump straight to
			# 0x1c. Skipping the stand left his walk speed on, so the turn
			# after arriving the mover (which runs before this handler, with
			# the arrival clamp already cleared) carried him a whole stride
			# past the stomp point, step 9 found him outside 0x20 and sent
			# him to pick ANOTHER cell — on any site that needed flattening
			# the crew walked from point to point forever and almost never
			# stomped (seen on levl2002, 2026-10-22).
			var carrier := int(m.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN \
					or int(m.get("carrying", 0)) > 0
			if entry:
				m["job_timer"] = FL_CARRIER_TURNS if carrier else FL_BRAVE_TURNS
				_stand(m)
			if _haul_tick(m):
				_fl_go(m, FL_HOP if carrier else FL_JUMP)
		FL_JUMP:
			if entry:
				var reload := FIREWARRIOR_RELOAD if int(m.get("subtype", 0)) == Person.M_PERSON_SUPER_WARRIOR else 0
				m["job_timer"] = (FL_JUMP_FRAMES * (reload + 1)) & 0xff
				m["speed"] = 0
				m["fanim"] = "stand_wood" if int(m.get("carrying", 0)) > 0 else "jump"
			if _haul_tick(m):
				_fl_go(m, FL_STOMP)
		FL_HOP:
			# Step 8: `z += 0x30` (the shaman's / a carrier's hop) -> 9, which sets
			# z back to the ground the next turn: one turn 0x30 altitude units up.
			m["hop_z"] = FL_HOP_Z
			_fl_go(m, FL_STOMP)
		FL_STOMP:
			m.erase("hop_z")             # step 9: `z = ground`
			_stand(m)
			var dst2: Vector2i = m["dest"]
			if not _near_goal(m, dst2, FL_STOMP_BOX):
				_fl_go(m, FL_PICK)       # walk back
				return
			var cells2: Array = p["cells"]
			var c: Vector2i = cells2[clampi(int(m.get("fl_idx", 0)), 0, cells2.size() - 1)]
			var pad := _pad_at(world, p, c)
			var was: int = world.get_alt(c.x, c.y)
			PopBuildings._step_alt_toward(world, c.x, c.y, pad, types.stomp_step(int(p["subtype"])))
			_fl_go(m, FL_STAND if world.get_alt(c.x, c.y) == pad else FL_FACE)
			_emit("stomp", p, {"gx": c.x, "gy": c.y, "alt": pad, "member": m,
				"moved": world.get_alt(c.x, c.y) != was})


# The cell-level stand-in (no People): one cell per tick, `typerec[+0x42]`
# altitude units toward the pad, standing on the site; `person[+0xa8] = done ?
# 4 : 0x15` at 0x4974ad is the engine's own "this cell is finished" bookkeeping.
func _work_flatten_cells(world, p: Dictionary, m: Dictionary) -> void:
	var target := Vector2i(-1, -1)
	for c in p["cells"]:
		if absi(world.get_alt(c.x, c.y) - _pad_at(world, p, c)) > FLATTEN_TOLERANCE:
			target = c
			break
	if target.x < 0:
		m["job"] = JOB_IDLE
		m["rejob"] = true
		return
	if not _at_site(p, m):
		var t = m.get("job_target", null)
		if t == null or not (t in p["cells"]):
			t = target
		_send(p, m, JOB_FLATTEN, t)
		return
	var step: int = types.stomp_step(int(p["subtype"]))
	var pad := _pad_at(world, p, target)
	var was: int = world.get_alt(target.x, target.y)
	PopBuildings._step_alt_toward(world, target.x, target.y, pad, step)
	m["job_step"] = 4 if world.get_alt(target.x, target.y) == pad else 0x15
	_emit("stomp", p, {"gx": target.x, "gy": target.y, "alt": pad, "member": m,
		"moved": world.get_alt(target.x, target.y) != was})


# Job 3, CLEAR — `FUN_00495d70 @0x495d70`, decoded 2026-10-23 (construction.md
# §3.13). A machine on `person[+0xa8]` (byte index 0x4961e8 into the table
# 0x4961c0); the step numbers below ARE the engine's. `job_entry` is
# `+0x76 & 0x10`, `job_timer` `+0x70`, `jt` `+0x2e`.
#
#   entry  the re-plan bit (0x495d98) -> 4
#   4    0x495e00  16 turns (`+0x70 = 0x10`, FUN_004391a0) -> 0xa
#   0xa  0x495e2f  one turn in 8: list the footprint's things (FUN_004b9d50 on
#        the SHAPES record `plan[+0x9b]` at `plan[+0x68]`) and take the first
#        scenery (type 5) whose row flags `[0x5a79c4 + 24*sub] & 0x40` — trees
#        1..6 and the wood pile — into `+0x72` -> 0xb; none -> the handler
#        returns 2 (back on the free list)
#   0xb  0x495efd  walk to it (FUN_004392a0): arrived -> 0x15, failed -> 4
#   0x15 0x495fb2  6 turns (FUN_00439240), then by the row flags: 0x80 -> 0x14
#        (set it alight, FUN_004a7b60, then 5 turns at 0xd); 0x10, a tree ->
#        0x33; subtype 11, a pile -> 0x1d. Target gone -> 4
#   0x33 0x4960cc  THE STROKE: the *_WORK pose, sound 1, `+0x70 =
#        person_type[+0x19]` (20); within 0x70 of the tree and holding less
#        than `WOOD_<person>` the countdown runs, and at 0 FUN_004a7860(tree,
#        person, WOOD_<person>) (0x49618f) -> 1. Hands full -> 1; out of reach
#        -> 0xa; gone -> 4
#   0x1d 0x496052  a pile: within 0x38, lift it (0x4960af) -> 1
#   1    0x495dd6  walk to the PLAN'S DOOR POINT (FUN_00438ca0(p, 0x38) ->
#        FUN_004b9fc0) and on arrival `FUN_004d58c0(p, 0)` — EVERYTHING HE
#        CARRIES IS PUT DOWN THERE AS WOOD PILES, one per started 100 — -> 4
#
# So the wood of the trees felled off a site is stacked at its entrance, and
# job 7's step 0x16 (the door cell's pile first, 0x496c9f) is what carries it
# in. Nothing in job 3 hands wood to the plan.
#
# In the game the whole machine runs on engine positions (`_work_clear_free`):
# every type-5 thing whose row has 0x40 - trees chopped, plants burnt (0x14,
# then 0xd backing away), piles lifted (0x1d) - and the walks to the thing's
# own point and the door point, all with the decoded boxes (0x70, FUN_00432da0
# with 0x38 + 0x38). The cell-level version below is the stand-in for the unit
# tests with no People (trees only). The `+0x90 & 4`
# exemption on the search is a person flag no crew brave carries here.
const CL_DROP := 1
const CL_WAIT := 4
const CL_SEEK := 0xa
const CL_TO := 0xb
const CL_FACE := 0x15
const CL_STROKE := 0x33
const CL_BACK := 0xd              # 0x495f29: 5 turns backing away from a fire
const CL_BURN := 0x14             # 0x495f52: set it alight
const CL_LIFT := 0x1d             # 0x496052: lift a pile
const SCN_CLEAR_SEEK := 0x40      # row flag job 3's seek wants (0x495ea0)
const SCN_BURN := 0x80            # row flag: burn it rather than chop (0x49600a)
const SCN_WOOD := 0x4             # row flag: a wood source (FUN_00493f10, 0x493f6f)
const CL_WAIT_TURNS := 0x10       # 0x495e06 a 16-bit store of 0x10 to +0x70
const CL_SEEK_MASK := 7           # 0x495e2f a byte test of +0x2e against 7
const CL_FACE_TURNS := 6          # 0x495fbb a 16-bit store of 6 to +0x70
const SND_DROP_WOOD := 0xb        # FUN_004d58c0's `FUN_0048a050(p, 0xb, 0)`, per pile


func _work_clear(world, p: Dictionary, m: Dictionary) -> void:
	var step := int(m.get("job_step", 0))
	if bool(m.get("rejob", false)) or step == 0:
		m["rejob"] = false
		_haul_go(m, CL_WAIT)
		step = CL_WAIT
	var entry := bool(m.get("job_entry", true))
	m["job_entry"] = false
	var jt := int(m.get("jt", 0))
	var c: Vector2i = m.get("clear_cell", Vector2i(-1, -1))
	match step:
		CL_WAIT:
			if entry:
				m["job_timer"] = CL_WAIT_TURNS
			if _haul_tick(m):
				_haul_go(m, CL_SEEK)
		CL_SEEK:
			if (jt & CL_SEEK_MASK) != 0:
				return
			for fc in p["cells"]:
				if tree_wood(fc.x, fc.y) > 0:
					m["clear_cell"] = fc
					_haul_go(m, CL_TO)
					return
			m.erase("clear_cell")
			m["job"] = JOB_IDLE           # the handler returns 2 (0x495ef3)
			m["job_step"] = 0
			m["rejob"] = true
		CL_TO:
			if c.x < 0 or tree_wood(c.x, c.y) <= 0:
				_haul_go(m, CL_WAIT)
				return
			var at := _approach(world, c)
			if entry:
				_send(p, m, JOB_CLEAR, at, true)
			if _at_cell(m, at):
				_haul_go(m, CL_FACE)
		CL_FACE:
			if c.x < 0 or tree_wood(c.x, c.y) <= 0:
				_haul_go(m, CL_WAIT)
				return
			if entry:
				m["job_timer"] = CL_FACE_TURNS
			if _haul_tick(m):
				_haul_go(m, CL_STROKE)
		CL_STROKE:
			if c.x < 0 or tree_wood(c.x, c.y) <= 0:
				if int(m.get("job_timer", 0)) > 0:
					_chop_end(p, m)
				_haul_go(m, CL_WAIT)
				return
			if not _at_cell(m, _approach(world, c)):
				_chop_end(p, m)
				_haul_go(m, CL_SEEK)
				return
			if _carry_room(m) <= 0:
				if not entry:
					_chop_end(p, m)
				_haul_go(m, CL_DROP)         # 0x496199: hands full -> 1
				return
			if entry:
				m["job_timer"] = types.person_chop_turns(int(m.get("subtype", 2)))
				_emit("chop", p, {"member": m, "tx": c.x, "ty": c.y})
			if not _haul_tick(m):
				return
			_chop_end(p, m)
			m["carrying"] = int(m.get("carrying", 0)) + take_wood(c, _carry_room(m), int(m.get("owner", -1)))
			_haul_go(m, CL_DROP)
		CL_DROP:
			var d := door_cell(p)
			if entry:
				_send(p, m, JOB_CLEAR, d)
			if _at_cell(m, d):
				drop_at_door(p, m)
				_haul_go(m, CL_WAIT)
		_:
			_haul_go(m, CL_WAIT)


# Job 1 — the inline case at 0x4956b8 of FUN_00495520, the first job of every
# joiner (command 6 writes it at 0x495642). A man HOLDING WOOD (`+0x78 != 0`,
# 0x49570a) is sent to the plan's door point (FUN_004b9fc0, 0x4957a7) in step
# 0xf, and on arrival (FUN_00439480: even turns, within 0x70) `FUN_004d58c0(p,
# 0)` puts it all down there as piles (0x49581d); the handler then returns 2.
# One who holds nothing goes to the hammer spot instead, which is job 2's own
# entry here (`join`).
func _work_arrive(p: Dictionary, m: Dictionary) -> void:
	if bool(m.get("rejob", false)):
		m["rejob"] = false
		m.erase("job_target")
	var d := door_cell(p)
	_send(p, m, JOB_ARRIVE, d)
	if (int(m.get("jt", 0)) & 1) == 0 and _at_cell(m, d):
		drop_at_door(p, m)
		m["job"] = JOB_IDLE
		m["job_step"] = 0
		m["rejob"] = true


# The plan's door point FUN_004b9fc0, as a cell.
func door_cell(p: Dictionary) -> Vector2i:
	var u := plan_door_units(p)
	return Vector2i((u.x >> 9) & 127, (u.y >> 9) & 127)


# `FUN_004d58c0(person, 0)` at the door: one wood pile per started 100 of what
# he carries, where he stands (WoodPiles.drop_carried, oracle `drop_carried`),
# and sound 0xb for each. Returns the number of piles made.
func drop_at_door(p: Dictionary, m: Dictionary) -> int:
	var w := int(m.get("carrying", 0))
	if w <= 0:
		return 0
	if piles == null:
		return 0
	var px := int(m.get("px", -1))
	var py := int(m.get("py", -1))
	if px < 0 or py < 0:
		var cc := Idle.cell_centre(Vector2i(int(m.get("gx", 0)), int(m.get("gy", 0))))
		px = cc.x
		py = cc.y
	var r: Dictionary = piles.drop_carried(px, py, w, false)
	m["carrying"] = int(r["left"])
	m.erase("deliver_to")
	var n: int = (r["piles"] as Array).size()
	_emit("drop", p, {"member": m, "piles": n, "sounds": int(r["sounds"])})
	return n


# Job 4, SHOO — `FUN_00496220`, decoded 2026-10-27 (construction.md 3.15). A
# machine on `person[+0xa8]` (the step numbers ARE the engine's, jump table
# 0x49671c / index bytes 0x496734); `+0x76 & 0x10` is "first turn in the step"
# (`job_entry`), `+0x70` the countdown (`job_timer`), `+0x2e` `jt`.
#
#   entry  the re-plan bit `+0x0c & 0x40000000` -> 4 (0x49624a)
#   4      `+0x70 = 12`; FUN_004391a0's countdown -> 0xe
#   0xe    every 8th turn (`+0x2e & 7`): the plan's cells (FUN_004b9d50) in
#          order, each cell's things, the FIRST person of the plan's owner who
#          `shoo_target` accepts -> walk to his cell's centre (FUN_004e9d80,
#          0x496433) -> 0xf. Nobody -> return 2: the job is over (0x496447)
#   0xf    FUN_00439480, arrived (|d| < 0x70 on both axes) -> 5
#   5      `+0x70 = 16`; every 8th turn a fresh game-RNG heading, walked in
#          heading mode (FUN_004ea460, `+0x0c |= 0x80 | 0x1000`, `+0x57`);
#          the countdown -> 0x10
#   0x10   within 0x238 of `+0x4f` on both axes (else -> 0xe): the ring walker
#          FUN_0049a2f0(2, facing `+0x5d`, 0, 16) round HIS OWN cell for the
#          first cell with no plan flag (cell bit 0x400) that FUN_004d55a0
#          passes; ONE shared move command (type 3, flag 0x20, FUN_00438730) to
#          its centre; his own cell gets bit 0x4000; every person on HIS cell
#          that `shoo_target` accepts (and without `+0x0f & 1`) has his queue
#          cleared, the command attached (FUN_00436d00), the walk stopped
#          (FUN_004e9b40) and — unless locked (`+0x0e & 0x10`) — his state
#          reset to his type's default -> 4
#
# So a bystander is moved ONCE per round, a 12-turn wait and two 8-turn
# gates apart — not every turn. Ours used to emit "shoo" every turn and Main
# re-planned the bystander's walk each time, so a one-cell walk never got
# going (the "1 waypoint" re-order loop of docs/ai-audit.md 5.1).
#   In the game `_work_shoo_free` runs these steps on engine positions: 0xe's
#   routed walk to the bystander's cell centre, 0xf's arrival box, and step 5
#   at SPEED 0 (FUN_004391a0's idle pose) - he turns on the spot, re-aimed
#   every 8th turn. The cell-level version below is the unit tests' stand-in.
#   FUN_004d55a0 is `world.is_walkable`; the `+0x0f & 1` bit (set by nothing
#   our people carry) is not read, and the 0x4000 cell bit is idle_sim's.
const S4_WAIT := 4
const S4_MILL := 5
const S4_SCAN := 0xe
const S4_TO := 0xf
const S4_SHOO := 0x10
const S4_WAIT_TURNS := 12             # 0x496286
const S4_MILL_TURNS := 16             # 0x4962a8
const S4_GATE_MASK := 7               # 0x4962ae / 0x49632e
const S4_NEAR := 0x238                # 0x49647d
const S4_RINGS := 16                  # FUN_0049a2f0(2, +0x5d, 0, 0x10)


# Harness logging only (--plan-census-log): -2 off, -1 every plan, else a plan id.
var census_plan := -2
# Harness logging only (--plan-trace): print a phase breakdown of every plan's
# life — per-turn crew size and (job, step) tallies, and every wood credit.
var plan_trace := false


var _tr_next := 0


func _tr_who(m: Dictionary) -> int:
	if not m.has("tr_id"):
		_tr_next += 1
		m["tr_id"] = _tr_next
	return int(m["tr_id"])


# The age the traces print: the original's (tools/exe_build_log.py), which is
# 0 on the plan's first think, where `age` counts thinks (1 on the first;
# plan_phase reads it that way).
static func _tr_age(p: Dictionary) -> int:
	return int(p["age"]) - 1


func _trace_turn(p: Dictionary) -> void:
	if not p.has("tr_pts") or (int(p["state"]) == STATE_BUILD and int(p["tr_pts"]) == STATE_SITE):
		p["tr_pts"] = int(p["state"])
		var pts := plan_points(p)
		print("PLAN_TRACE_POINTS id=%d subtype=%d age=%d state=%d p2e=%d cell=(%d,%d) door=(%d,%d) front=(%d,%d)" % [
			int(p["id"]), int(p["subtype"]), _tr_age(p), int(p["state"]), plan_phase(p), int(p["gx"]), int(p["gy"]),
			(pts[0] as Vector2i).x, (pts[0] as Vector2i).y, (pts[1] as Vector2i).x, (pts[1] as Vector2i).y])
	var h: Dictionary = p.get("tr_hist", {})
	var key := "crew%d" % (p["crew"] as Array).size()
	h[key] = int(h.get(key, 0)) + 1
	for m in p["crew"]:
		var k2 := "s%d:%d/%d" % [int(p["state"]), int(m.get("job", 2)), int(m.get("job_step", -1))]
		h[k2] = int(h.get(k2, 0)) + 1
		# Every step change of a hauler (job 7), with his cell's Chebyshev
		# distance from the plan's cell: tools/exe_build_log.py --trace prints
		# the same PLAN_TRACE_J7 line from the original.
		var js := "%d/%d" % [int(m.get("job", 2)), int(m.get("job_step", -1))]
		if (int(p["age"]) & 31) == 0:
			print("PLAN_TRACE_POS id=%d subtype=%d age=%d who=%d job=%s px=%d py=%d" % [
				int(p["id"]), int(p["subtype"]), _tr_age(p), _tr_who(m), js,
				int(m.get("px", -1)), int(m.get("py", -1))])
		if js != String(m.get("tr_js", "")):
			m["tr_js"] = js
			if int(m.get("job", 2)) in [1, 2, 3, 4, 7, 8, 9]:
				var c := _cell_of(m)
				# tgt = the tree cell or pile the job works (`job_tree`, +0x72),
				# me = his cell, carry = +0x78: exe_build_log.py --trace's fields.
				var jt = m.get("clear_thing", null) if int(m.get("job", 2)) == 3 else m.get("job_tree", null)
				var tg := "-"
				if jt is Vector2i:
					tg = "(%d,%d)" % [jt.x, jt.y]
				elif jt is Vector3i:
					tg = "(%d,%d)" % [jt.x, jt.y]
				elif jt != null:
					var pc = piles.cell_of(int(jt)) if piles != null and piles.has_method("cell_of") else null
					tg = ("(%d,%d)" % [pc.x, pc.y]) if pc is Vector2i else "pile%s" % str(jt)
				print("PLAN_TRACE_J" + str(int(m.get("job", 2))) + " id=%d subtype=%d age=%d who=%d step=%d dist=%d turns=%d me=(%d,%d) tgt=%s carry=%d" % [
					int(p["id"]), int(p["subtype"]), _tr_age(p), _tr_who(m),
					int(m.get("job_step", -1)),
					maxi(absi(PopWorld.wrap_delta(c.x, int(p["gx"]))), absi(PopWorld.wrap_delta(c.y, int(p["gy"])))),
					_trace_turns, c.x, c.y, tg, int(m.get("carrying", 0))])
	p["tr_hist"] = h


func _cl(p: Dictionary) -> bool:
	return census_plan == -1 or census_plan == int(p["id"])


func _work_shoo(people, p: Dictionary, m: Dictionary) -> void:
	var step := int(m.get("job_step", 0))
	if bool(m.get("rejob", false)) or step == 0:
		m["rejob"] = false
		step = S4_WAIT
		_s9_go(m, step)
	var first := bool(m.get("job_entry", false))
	m["job_entry"] = false
	var jt := int(m.get("jt", 0))
	match step:
		S4_WAIT:
			if first:
				m["job_timer"] = S4_WAIT_TURNS
			if _haul_tick(m):
				_s9_go(m, S4_SCAN)
		S4_SCAN:
			if (jt & S4_GATE_MASK) != 0 or people == null:
				return
			if census_plan != -2 and _cl(p):
				_log_shoo_scan(people, p, m)
			for c in p["cells"]:
				for q in people.at_cell(c.x, c.y):
					if shoo_target(q, int(p["owner"])):
						m["shoo_goal"] = c
						_s9_go(m, S4_TO)
						_send(p, m, JOB_SHOO, c)
						return
			m["job"] = JOB_IDLE           # FUN_00496220 returns 2 (0x496447)
			m["job_step"] = 0
			m["rejob"] = true
			m.erase("shoo_goal")
		S4_TO:
			var g: Vector2i = m.get("shoo_goal", Vector2i(-1, -1))
			if g.x < 0 or _at_cell(m, g):
				_s9_go(m, S4_MILL)
		S4_MILL:
			if first:
				m["job_timer"] = S4_MILL_TURNS
			if (jt & S4_GATE_MASK) == 0:
				var a := _roll() & 0x7ff
				m["facing"] = a
				var here := Vector2i(int(m.get("gx", 0)), int(m.get("gy", 0)))
				var pt: Vector2i = Phys.move(here.x * 512 + 256, here.y * 512 + 256, a, 512)
				var to := Vector2i(PopWorld.wrapc(pt.x >> 9), PopWorld.wrapc(pt.y >> 9))
				if to != here and (_world == null or _world.is_walkable(to.x, to.y)):
					_send(p, m, JOB_SHOO, to)
			if _haul_tick(m):
				_s9_go(m, S4_SHOO)
		S4_SHOO:
			var g2: Vector2i = m.get("shoo_goal", Vector2i(-1, -1))
			var here2 := Vector2i(int(m.get("gx", 0)), int(m.get("gy", 0)))
			if g2.x < 0 or absi(PopWorld.wrap_delta(here2.x, g2.x)) * 512 >= S4_NEAR \
					or absi(PopWorld.wrap_delta(here2.y, g2.y)) * 512 >= S4_NEAR:
				_s9_go(m, S4_SCAN)
				return
			var who: Array = []
			if people != null:
				for q in people.at_cell(here2.x, here2.y):
					if q != m and shoo_target(q, int(p["owner"])):
						who.append(q)
			var dest := _shoo_cell(here2, int(m.get("facing", 0)))
			if census_plan != -2 and _cl(p):
				var ids := PackedStringArray()
				for q in who:
					ids.append(str(q.get("thing", -1)))
				print("SHOO_PASS plan=%d crew=%s at=(%d,%d) goal=(%d,%d) dest=(%d,%d) movers=[%s]" % [
					int(p["id"]), str(m.get("thing", -1)), here2.x, here2.y, g2.x, g2.y,
					dest.x, dest.y, ",".join(ids)])
			if dest.x >= 0 and not who.is_empty():
				_emit("shoo", p, {"gx": dest.x, "gy": dest.y, "members": who})
			_s9_go(m, S4_WAIT)
		_:
			_s9_go(m, S4_WAIT)


# EXPERIMENT (E12): the shoo's "is he in state 10?" reads the ENGINE's state,
# in which a person settled in a standing slot is 19 (Idle.engine_state), not our
# raw 10. (`in_command_state` stays raw: the crew prune uses it for men on cmd 6.)
static func shoo_state10(q: Dictionary) -> bool:
	return Idle.engine_state(q) == Person.STATE_IDLE and int(q.get("fight", 0)) == 0


# Why shoo_target said no to `q` (harness logging; mirrors shoo_target's tests).
static func shoo_why(q: Dictionary, owner: int) -> String:
	if int(q.get("owner", -1)) != owner:
		return "foreign"
	if bool(q.get("dead", false)):
		return "dead"
	if not shoo_state10(q):
		return "YES:state%d/fight%d" % [int(q.get("state", -1)), int(q.get("fight", 0))]
	if int(q.get("subtype", 0)) == 4 and int(q.get("speed", 0)) == 0:
		return "YES:standing_preacher"
	var cm: Array = q.get("cmds", [])
	if not cm.is_empty():
		var t := int((cm[0] as Dictionary).get("type", -1))
		if t == 0xb or t == 0x19:
			return "YES:guard_cmd"
		return "NO:state10_cmd%d" % t
	return "NO:state10_nocmd(speed=%d)" % int(q.get("speed", 0))


func _log_shoo_scan(people, p: Dictionary, m: Dictionary) -> void:
	# The MARKER cells, as the census's pair 3 and the scan itself walk them
	# (census_cells); a crew member is tagged "crew".
	var parts := PackedStringArray()
	for c in census_cells(p):
		for q in people.at_cell(c.x, c.y):
			if int(q.get("owner", -1)) == int(p["owner"]):
				parts.append("%s@(%d,%d):%s%s" % [str(q.get("thing", -1)), c.x, c.y,
					shoo_why(q, int(p["owner"])), ":crew" if (p["crew"] as Array).has(q) else ""])
	print("SHOO_SCAN plan=%d crew=%s step=%d own_on_fp=[%s]" % [int(p["id"]),
		str(m.get("thing", -1)), int(m.get("job_step", -1)), " ".join(parts)])


# Who the shoo moves (0x4963a2..0x4963cf and 0x496631..0x49666e, the same test
# twice): a person of the plan's owner who is NOT in state 10, or is in state
# 10 and either a standing preacher (subtype 4 with `+0x5f` speed 0) or on a
# guard order (FUN_004df1c0: current command 0xb or 0x19). A brave in state 10
# on any other order — the crew included, on command 6 — is left alone.
static func shoo_target(q: Dictionary, owner: int) -> bool:
	if int(q.get("owner", -1)) != owner or bool(q.get("dead", false)):
		return false
	if not shoo_state10(q):
		return true
	if int(q.get("subtype", 0)) == 4 and int(q.get("speed", 0)) == 0:
		return true
	var h: Dictionary = (q.get("cmds", []) as Array)[0] if not (q.get("cmds", []) as Array).is_empty() else {}
	return not h.is_empty() and (int(h.get("type", -1)) == 0xb or int(h.get("type", -1)) == 0x19)


# Step 0x10's destination: the ring walker from his cell, the first cell that
# carries no plan's flag 0x400 (a site-phase plan's MARKER cells,
# planned_site_cells) and that a person may stand on. (-1, -1) when the 16 rings hold none.
func _shoo_cell(from: Vector2i, facing: int) -> Vector2i:
	var flagged := planned_site_cells()       # cell flag 0x400
	for o in Idle.walk(0, S4_RINGS, facing):
		var c := Vector2i(PopWorld.wrapc(from.x + int(o.x)), PopWorld.wrapc(from.y + int(o.y)))
		if flagged.has(c):
			continue
		if _world != null and not _world.is_walkable(c.x, c.y):
			continue
		return c
	return Vector2i(-1, -1)


# Job 9, STAND CLEAR — `FUN_00497690`, decoded 2026-10-21 (construction.md
# 3.12). A machine on `person[+0xa8]`; the step numbers below ARE the engine's.
# `person[+0x76] & 0x10` is "first turn in the step" (`job_entry`), `+0x70` the
# countdown (`job_timer`), `+0x2e` the turn counter (`jt`).
#
#   entry  on the re-plan bit (0x4976a2): the person's own cell is a BUILDING's
#          footprint (cell bit 0x200) -> 3, else 0x13
#   0x13   pick a heading — types with `typerec[+0x49] & 2` (the boat yards)
#          from the door toward the hammer spot +- (rand & 0x3ff) - 0x200,
#          anything else rand & 0x7ff — and walk along it; every 4th turn, done
#          when no footprint is under him -> 0x15
#   0x15   face the hammer spot, 1 turn -> 5
#   5      6 turns -> 6
#   6      STAND. Every 32nd turn, on a footprint again -> 2
#   2      walk to the door -> 0x12
#   0x12   5 turns walking along (facing + rand % 0x31c - 0x18e) -> 0x15
#   3      to the hammer spot -> 4
#   4      (rand & 7) + 1 turns -> 2
#
# Nobody LEAVES job 9 by himself (the handler returns 0, 0x4979e2): the crew
# leaves it when the shell is created (job 2 for all) or by the allocation's
# crew[0] release. The shell is created once a member stands at step 6.
#
# In the game `_work_stand_clear_free` runs every step on engine positions
# with FUN_004b9fc0's door and FUN_004ba130's front point. The cell-level
# version below is the unit tests' stand-in ("along a heading" is the first
# cell off the footprint that way, `_off_footprint`).
const S9_TO_DOOR := 2
const S9_TO_SPOT := 3
const S9_PAUSE := 4
const S9_WAIT := 5
const S9_STAND := 6
const S9_WALKOUT := 0x12
const S9_HEAD := 0x13
const S9_FACE := 0x15
const S9_CHECK_MASK := 3             # 0x13: every 4th turn
const S9_RECHECK_MASK := 0x1f        # 6: every 32nd turn


func _s9_go(m: Dictionary, step: int) -> void:
	m["job_step"] = step
	m["job_entry"] = true
	m.erase("job_target")


func _work_stand_clear(world, p: Dictionary, m: Dictionary) -> void:
	var here := Vector2i(int(m.get("gx", -1)), int(m.get("gy", -1)))
	var on_fp: bool = p["cells"].has(here)
	var step := int(m.get("job_step", 0))
	if bool(m.get("rejob", false)) or step == 0:
		m["rejob"] = false
		# A brave pulled off a tree MID-STROKE must put the axe down first, or
		# Main keeps him in the chopping pose and he never leaves the pad.
		if int(m.get("job_timer", 0)) > 0:
			m["job_timer"] = 0
			_chop_end(p, m)
		step = S9_TO_SPOT if (on_fp and int(p.get("building", -1)) >= 0) else S9_HEAD
		_s9_go(m, step)
	var first := bool(m.get("job_entry", false))
	m["job_entry"] = false
	var jt := int(m.get("jt", 0))
	match step:
		S9_HEAD:
			if first:
				var tgt := _off_footprint(world, p, m, here)
				if tgt.x >= 0:
					_send(p, m, JOB_STAND_CLEAR, tgt)
			if (jt & S9_CHECK_MASK) == 0 and not on_fp:
				_s9_go(m, S9_FACE)
		S9_FACE:
			if first:
				m["job_timer"] = 1
				m["facing"] = _face_toward(m, _leg_delivery(p, m))
			if _haul_tick(m):
				_s9_go(m, S9_WAIT)
		S9_WAIT:
			if first:
				m["job_timer"] = 6
			if _haul_tick(m):
				_s9_go(m, S9_STAND)
		S9_STAND:
			if (jt & S9_RECHECK_MASK) == 0 and on_fp:
				_s9_go(m, S9_TO_DOOR)
		S9_TO_DOOR:
			var door := delivery_cell(p, m)
			if first:
				_send(p, m, JOB_STAND_CLEAR, door)
			if _at_cell(m, door) or (jt > 0 and _at_site(p, m) and not on_fp):
				_s9_go(m, S9_WALKOUT)
		S9_WALKOUT:
			if first:
				m["job_timer"] = 5
				var tgt2 := _off_footprint(world, p, m, here)
				if tgt2.x >= 0:
					_send(p, m, JOB_STAND_CLEAR, tgt2)
			if _haul_tick(m):
				_s9_go(m, S9_FACE)
		S9_TO_SPOT:
			var spot := _leg_delivery(p, m)
			if first:
				_send(p, m, JOB_STAND_CLEAR, spot)
			if _at_cell(m, spot):
				_s9_go(m, S9_PAUSE)
		S9_PAUSE:
			if first:
				m["job_timer"] = (_roll() & 7) + 1
			if _haul_tick(m):
				_s9_go(m, S9_TO_DOOR)
		_:
			_s9_go(m, S9_HEAD)


# The engine angle from `m`'s cell to `pt`.
func _face_toward(m: Dictionary, pt: Vector2i) -> int:
	var dx := PopWorld.wrap_delta(int(m.get("gx", pt.x)), pt.x) * 512
	var dy := PopWorld.wrap_delta(int(m.get("gy", pt.y)), pt.y) * 512
	return Phys.bearing(dx, dy)


# Step 0x13's destination: the first cell OFF the footprint along the chosen
# heading (stepping a cell at a time, up to 12), trying neighbouring headings
# when the way is sea; then the first walkable cell off it in the ring walk.
# Returns (-1, -1) when there is none.
func _off_footprint(world, p: Dictionary, m: Dictionary, from: Vector2i) -> Vector2i:
	if from.x < 0:
		return Vector2i(-1, -1)
	var ang := _roll() & 0x7ff
	# Types with `typerec[+0x49] & 2` leave outward from the door toward the
	# hammer spot (+- a quarter turn); the rest pick any direction.
	if ((types.geti(int(p["subtype"]), "flags", 0) >> 8) & 2) != 0:
		var spot := _leg_delivery(p, m)
		var a := _face_toward({"gx": int(p["gx"]), "gy": int(p["gy"])}, spot)
		ang = (a + (_roll() & 0x3ff) - 0x200) & 0x7ff
	var cx := from.x * 512 + 256
	var cy := from.y * 512 + 256
	for jitter: int in [0, 0x100, -0x100, 0x200, -0x200, 0x300, -0x300, 0x400]:
		var h: int = (ang + jitter) & 0x7ff
		for k in range(1, 13):
			var pt := Phys.move(cx, cy, h, 512 * k)
			var c := Vector2i((pt.x >> 9) & 127, (pt.y >> 9) & 127)
			if p["cells"].has(c):
				continue
			if world != null and world.has_method("is_walkable") and not world.is_walkable(c.x, c.y):
				break                # sea that way: try the next heading
			return c
	for o in Idle.walk(1, 8, 0):
		var c2 := Vector2i(PopWorld.wrapc(from.x + o.x), PopWorld.wrapc(from.y + o.y))
		if p["cells"].has(c2):
			continue
		if world != null and world.has_method("is_walkable") and not world.is_walkable(c2.x, c2.y):
			continue
		return c2
	return Vector2i(-1, -1)


# `FUN_004ba2c0 @0x4ba2c0` — THE ONLY routine that moves `plan[+0x96]`, and it
# recomputes the building's shape stage every time:
#
#     plan[+0x96] += delta
#     if (maxwood > progress) { stage = clamp((4*progress - 1)/(maxwood - 1), 0, 3) }
#     else                    { stage = 4; building -> OPERATING }
#
# The stage boundaries land exactly on the quarter fractions of the cost
# (verified over every shipped wood value by tools/test_building_types.py).
func add_wood(p: Dictionary, delta: int) -> void:
	if bool(p.get("repair", false)):
		_repair_wood(p, delta)
		return
	var subtype := int(p["subtype"])
	var maxwood: int = types.wood_cost(subtype)
	p["wood"] = int(p["wood"]) + delta
	if plan_trace:
		print("PLAN_TRACE_WOOD id=%d owner=%d subtype=%d age=%d state=%d wood=%d crew=%d"
			% [int(p["id"]), int(p["owner"]), subtype, _tr_age(p), int(p["state"]),
				int(p["wood"]), (p["crew"] as Array).size()])
	if int(p["building"]) < 0:
		return
	var progress := int(p["wood"])
	var stage := 4
	if maxwood > progress:
		stage = clampi((4 * progress - 1) / maxi(1, maxwood - 1), 0, 3)
	if stage != int(p["stage"]):
		p["stage"] = stage
		_emit("stage", p, {"stage": stage, "building": int(p["building"]),
			"wood": progress, "wood_cost": maxwood})
	if stage >= 4:
		p["state"] = STATE_BUILD
		p["finished"] = true
		_emit("complete", p, {"building": int(p["building"]),
			"wood": progress})


# THE SHELL'S CREATION DRAWS (level1_hut_race.md §20, DECODED; oracle
# `plan_shell_create`, the handover 0x4b89c8..0x4b8aa4 run in tools/exe_game.py).
# The building thing a plan grows is created at its handover, not at the
# placement: 0x4b89c8..0x4b8a29 push the creation record {plan[+0x9f] (the
# facing), plan id (the shell link +0x82), state 1, shape -1, emitter 0} and
# 0x4b8a47 calls FUN_004ed8a0(2, plan[+0x9e], plan[+0x2f], &pos), whose create
# FUN_00403610 draws the dwelling variant (FUN_0040b170, rng % 3; the record's
# shape -1 lets it stand) and, since the record's [4] is 0, a Medium or Large
# hut's smoke roll and hut add-on (Buildings.create_draws_ex). So the
# variant of a hut built in play is decided by the game RNG at the moment its
# first 100 wood is in and the crew is clear, never at placement: the plan
# itself carries the type's fixed shape typerec[+0x00] (FUN_004b9190,
# 0x4b924c), variant 0's. `people` supplies the game RNG (People.rand); null
# (unit tests without one) draws nothing.
static func shell_draws(subtype: int, people) -> Dictionary:
	if people == null or not people.has_method("rand"):
		return {"rng": -1, "emitter": false}
	return PopBuildings.create_draws_ex(subtype, func() -> int: return int(people.rand()))


# The handover, 0x4b8a47-0x4b8ab3: every flag clear AND a crew member standing
# by, then the building thing is created and the whole crew is moved to job 2.
func _site_complete(world, people, p: Dictionary, buildings, flags: Dictionary) -> bool:
	for job in flags:
		if int(flags[job]) > 0:
			return false
	# "At least one crew member in job 9 with `+0xa8 == 6`" (0x4b8817-0x4b884b):
	# somebody STANDING (job 9 step 6, `FUN_00497690`) — the crew has walked off
	# the footprint, faced it and paused (construction.md 3.12).
	var standing := false
	for m in p["crew"]:
		if int(m.get("job", JOB_IDLE)) == JOB_STAND_CLEAR \
				and int(m.get("job_step", 0)) == S9_STAND:
			standing = true
			break
	if not standing:
		return false
	p["state"] = STATE_BUILD
	p["stage"] = -1
	# `FUN_004ed8a0(type=2, subtype=plan[+0x9e], owner=plan[+0x2f], &coord)`,
	# and with it the building create's game-RNG draws, HERE in the plan's own
	# think (level1_hut_race.md §20; oracle `plan_shell_create`).
	var d := shell_draws(int(p["subtype"]), people)
	_emit("shell", p, {"subtype": int(p["subtype"]), "wood": int(p["wood"]),
		"rng": int(d["rng"]), "emitter": bool(d["emitter"])})
	for m in p["crew"]:
		m["job"] = JOB_IDLE      # 0x4b8ab3 writes 2 to every one
		m["job_step"] = 0x15
		m["rejob"] = true        # ... and the re-plan bit (0x4b8ab7)
	return true


# THE HUT UPGRADE'S PLAN (construction.md 5.4). FUN_004050c0 creates the new
# BUILDING thing first (0x4051f8), in the same call that deletes the old hut
# (FUN_004edcf0), and only then gives it a plan with FUN_00498140 (0x405247) -
# the repair path: the plan goes straight to state 2 (a byte store of 2 to +0x2c
# at 0x4982a1), so there is no site preparation, no flatten and no stand-clear
# handover - then `s[+0x96] = 0` (0x40525d) and FUN_004ba2c0(s, +100)
# (0x405269), which sets the new shell's stage at once ((4*100-1)/(300-1) = 1
# for both dwellings). So on the turn the old hut goes, the new one is already
# drawn as a stage-1 frame: nothing on the site ever disappears. Main creates
# the building (`_raise_shell`) between this and `attach_building`.
func upgrade_shell(id: int) -> void:
	if not plans.has(id):
		return
	var p: Dictionary = plans[id]
	p["state"] = STATE_BUILD
	p["pad_set"] = true
	p["wood"] = 0
	p["stage"] = -1
	p["made_by_thing"] = true    # FUN_00498140, not placement mode 2: no 0x400


# Does plan `id` stamp cell `c` with flag 0x400 and its id in `cell+8`? Mode 2
# writes both on the SHAPES marker cells (bit 0x01, a byte test of the mask against 1 at
# 0x4b957b; an OR of 0x410 into the cell at 0x4b96d1); mode 4, run by the plan's state-2
# enter FUN_004b8150 when the shell rises, clears them (0x4b96e5). A plan made
# by FUN_00498140 (a repair or an upgrade) never went through mode 2. The
# cancel gesture's check 0x4ff2d0 and the executor 0x43eb50 both read exactly
# this (`cell+1 & 4`, then `cell+8 & 0x3ff`), so only a site-phase plan's
# marker cells can be cancelled - the cell's thing list (+6) is never asked.
func plan_flags_cell(id: int, c: Vector2i, buildings = null) -> bool:
	if not plans.has(id):
		return false
	var p: Dictionary = plans[id]
	if bool(p.get("repair", false)) or bool(p.get("made_by_thing", false)):
		return false
	if int(p.get("building", -1)) >= 0 or int(p["state"]) != STATE_SITE:
		return false
	c = Vector2i(PopWorld.wrapc(c.x), PopWorld.wrapc(c.y))
	var b = buildings if buildings != null else _buildings
	var offs: Array = []
	if b != null and String(p.get("model", "")) != "":
		offs = b.marker_offsets(String(p["model"]), int(p["angle"]))
	if offs.is_empty():
		return c in p["cells"]
	for off in offs:
		if Vector2i(PopWorld.wrapc(int(p["gx"]) + int(off[0])),
				PopWorld.wrapc(int(p["gy"]) + int(off[1]))) == c:
			return true
	return false


# Every cell carrying flag 0x400 (`SHAPE_IDX`, the planned site) as a set:
# the MARKER cells of each site-phase plan placed by mode 2 (plan_flags_cell,
# above), never the plan's whole footprint. The pile spot FUN_004a8660
# (`& 0x606`), the regrowth spot FUN_004a8440 (`& 0x10606`) and the shoo's
# destination ring (step 0x10 of FUN_00496220) refuse exactly these cells. A
# door point lies just outside the markers (FUN_004b9fc0: the cell in front of
# the face), so wood a FETCH_WOOD brave drops at a plan's door stays on the
# door's own cell, where job 7's step 0x16 looks first (construction.md 3.9).
# Observed in the original run whole (tools/exe_build_log.py): level 7's
# temple plan flags a 3x4 block and its door cell, one row out, carries no
# 0x400 (docs/engine/decodes/ai_build_order.md 4.1).
func planned_site_cells() -> Dictionary:
	var out := {}
	for id in plans:
		var p: Dictionary = plans[id]
		if bool(p.get("repair", false)) or bool(p.get("made_by_thing", false)):
			continue
		if int(p.get("building", -1)) >= 0 or int(p["state"]) != STATE_SITE:
			continue
		var offs: Array = []
		if _buildings != null and String(p.get("model", "")) != "":
			offs = _buildings.marker_offsets(String(p["model"]), int(p["angle"]))
		if offs.is_empty():
			for pc in p["cells"]:
				out[Vector2i(PopWorld.wrapc(pc.x), PopWorld.wrapc(pc.y))] = true
			continue
		for off in offs:
			out[Vector2i(PopWorld.wrapc(int(p["gx"]) + int(off[0])),
				PopWorld.wrapc(int(p["gy"]) + int(off[1])))] = true
	return out


# cell[+8]'s plan id and cell flag 0x400 as placement mode 2 (FUN_004b9190)
# leaves them: on the SHAPES MARKER cells of every plan (a byte test of the mask against 1 at
# 0x4b957b; an OR of 0x410 into the cell at 0x4b96d1), never on the door row the 4x4
# footprint p["cells"] reaches (ai_build_order.md 4.1, oracle plan_marks).
# Vector2i -> plan id; a plan with no marker data falls back to its cells.
# Cached until a plan is added or removed. Readers: Main._guard_walkable
# (FUN_0043d960's 0x400), WoodListWorld.bldg_at and Combat._plan_map.
var _marker_map := {}
var _marker_key := Vector2i(-1, -1)

func plan_marker_cells() -> Dictionary:
	var key := Vector2i(plans.size(), _next_id)
	if key == _marker_key:
		return _marker_map
	_marker_key = key
	_marker_map = {}
	for id in plans:
		var p: Dictionary = plans[id]
		var offs: Array = []
		if _buildings != null and String(p.get("model", "")) != "":
			offs = _buildings.marker_offsets(String(p["model"]), int(p["angle"]))
		if offs.is_empty():
			for pc in p["cells"]:
				_marker_map[Vector2i(PopWorld.wrapc(pc.x), PopWorld.wrapc(pc.y))] = int(id)
			continue
		for off in offs:
			_marker_map[Vector2i(PopWorld.wrapc(int(p["gx"]) + int(off[0])),
				PopWorld.wrapc(int(p["gy"]) + int(off[1])))] = int(id)
	return _marker_map


# The building id, once Main has created the thing the "shell" event asked for.
func attach_building(id: int, building_id: int) -> void:
	if not plans.has(id):
		return
	var p: Dictionary = plans[id]
	p["building"] = building_id
	# FUN_00517f10 reads the shell as `job[+0x92]` at each test, so a crew
	# member holding bit 1 may cross the shell from the turn it exists.
	for m in p["crew"]:
		var pc = (m as Dictionary).get("pass_ctx")
		if pc is Dictionary:
			pc["job_shell"] = building_id
	# Re-run the stage rule so the shell opens at the stage its wood deserves:
	# for a hut at 100 of 300 that is stage 1, and for anything costing more
	# than 400 it is stage 0, the bare frame.
	add_wood(p, 0)


# --- THE REPAIR SHELL (docs/engine/decodes/building_repair.md) ----------------
#
# A hit building's shell: the PLAN thing FUN_00498140 makes (type 9 subtype 1,
# `push 1 ; push 9` at 0x498251) when the building has none, cross-linked with
# it (0x498263..0x498272), `+0x96 = typerec[+0x1a]`, and put straight into
# state 2 (0x4982a1) — the BUILD phase, with no site preparation (no flatten,
# no clearing, no stand-clear handover: the building already stands). Its
# think is the ordinary plan state 2, FUN_004b8bb0, which never asks whether
# the building is new or old: the same crew (command 6 from a click, bored
# volunteers while crew < typerec[+0x16]), the same 1200-turn delay before any
# hauling, the same job-7 allocation `min(max(1, crew/2) - hauling, owed)`.
#
# The hit points are kept on the building record and the plan's `wood`
# mirrors them (the engine keeps them on the shell's `+0x96`; the numbers are
# the same); a delivery goes through Buildings.shell_wood (FUN_004ba2c0).
# The plan is not placed (no "placed" event: no chalk patch, no door
# keep-off), because the engine's comes from the thing creator, not from
# placement mode 2.
func plan_of_building(bid: int) -> int:
	for id in plans:
		if int(plans[id].get("building", -1)) == bid:
			return int(id)
	return -1


func repair_plan(b: Dictionary, buildings = null) -> int:
	if buildings != null:
		_buildings = buildings
	var bid := int(b.get("id", -1))
	if bid < 0:
		return -1
	var have := plan_of_building(bid)
	if have >= 0:
		return have
	var id := _next_id
	_next_id += 1
	var cells: Array = []
	for c in b.get("cells", []):
		cells.append(c)
	if cells.is_empty():
		cells.append(Vector2i(int(b["gx"]), int(b["gy"])))
	var maxwood: int = types.wood_cost(int(b["subtype"]))
	plans[id] = {
		"id": id, "subtype": int(b["subtype"]), "owner": int(b["owner"]),
		"gx": PopWorld.wrapc(int(b["gx"])), "gy": PopWorld.wrapc(int(b["gy"])),
		"angle": int(b.get("angle", 0)),
		"state": STATE_BUILD,    # 0x4982a1: a byte store of 2 to +0x2c
		"age": 0,
		"p2e0": plan_phase_ctr.create(9),   # +0x2e's start (FUN_004ed8a0, 0x4eda29)
		"wood": int(b.get("hp", maxwood)),   # +0x96 = typerec[+0x1a] (see Buildings.attach_shell)
		"crew": [],
		"building": bid,          # +0x92 = the building (0x498272)
		"abandon": 0,
		"stage": int(b.get("stage", 4)),
		"finished": false,
		"cells": cells,
		"model": String(b.get("model", "")),
		"pad": 0,
		"pad_set": true,
		"sea_ok": {},
		"repair": true,
	}
	_emit("repair", plans[id], {"building": bid, "wood": int(plans[id]["wood"])})
	return id


# A delivery into a repair shell: FUN_004ba2c0 on the building's own record.
# At the maximum the building is OPERATING again (0x4ba39a); the plan then sends
# its crew to job 9 and deletes itself once they all stand (`_finish_handover`,
# 0x4b8ec2..0x4b8f2b), as after a construction.
func _repair_wood(p: Dictionary, delta: int) -> void:
	var bid := int(p.get("building", -1))
	if _buildings == null or not _buildings.items.has(bid):
		p["wood"] = int(p["wood"]) + delta
		return
	var r: Dictionary = _buildings.shell_wood(bid, delta)
	if r.is_empty():
		return
	p["wood"] = int(r["hp"])
	var stage := int(r["stage"])
	if stage != int(p["stage"]):
		p["stage"] = stage
		_emit("stage", p, {"stage": stage, "building": bid, "repair": true,
			"wood": int(p["wood"]), "wood_cost": types.wood_cost(int(p["subtype"]))})
	if bool(r["complete"]):
		p["finished"] = true
		_emit("complete", p, {"building": bid, "repair": true, "wood": int(p["wood"])})


# `plan[+0x94]` is the 1200-turn repair delay (SW_BLDG_DAMAGE_DELAY) every hit
# that costs the shell wood sets (FUN_004ba590: the burn teardown, the damage
# accumulator, 0x50f8d6); the state-2 think counts it down and allocates NO
# hauling while it is non-zero (0x4b8e31). It lives on the building record
# (Buildings `dmg_delay`, which also counts it down and, at 1 -> 0 on a
# 16-turn boundary, cuts the footprint smoke — FUN_0040afd0).
func _repair_delay(p: Dictionary, buildings) -> bool:
	if buildings == null or int(p.get("building", -1)) < 0:
		return false
	var b = buildings.items.get(int(p["building"]), null)
	return b != null and int(b.get("dmg_delay", 0)) != 0


# `FUN_004b8bb0 @0x4b8bb0` — the build phase. Only the allocation is gated.
func _build_turn(world, people, p: Dictionary, buildings = null) -> void:
	if (plan_phase(p) & ALLOC_MASK) == 0 and not _repair_delay(p, buildings):   # 0x4b8cec
		var owed: int = types.wood_cost(int(p["subtype"])) - int(p["wood"])
		var counts := _job_counts(p)
		var n: int = maxi(1, p["crew"].size() / BUILD_CREW_DIVISOR) \
			- int(counts.get(JOB_BUILD, 0))
		n = mini(n, owed)
		var free := _free_crew(p)
		if plan_trace:
			print("PLAN_TRACE_ALLOC id=%d subtype=%d age=%d crew=%d j7=%d free=%d n=%d counts=%s" % [
				int(p["id"]), int(p["subtype"]), _tr_age(p), (p["crew"] as Array).size(),
				int(counts.get(JOB_BUILD, 0)), free.size(), n, str(counts)])
		var k := 0
		while k < free.size() and k < n:
			var m: Dictionary = free[k]
			m["job"] = JOB_BUILD
			m["job_step"] = 0
			_emit_job(p, m, JOB_BUILD)
			k += 1
	_work(world, people, p)


# THE HANDOVER AFTER COMPLETION (plan state 2, 0x4b8ec2..0x4b8f2b). Once the
# wood owed `typerec[+0x1a] - plan[+0x96]` is 0 (or the crew is empty), every
# crew member who is neither on job 1 nor standing in job 9's step 6 is put on
# job 9 with the re-plan bit; once they all are, the plan unlinks from its
# building (`+0x82 = 0`) and deletes itself (FUN_004ef180), and the crew's
# command 6 ends with it. So a finished building's crew walk off its
# footprint, turn to face it and stand before they go back to being people -
# after a construction and after a repair alike. Returns true when the plan
# may go.
func _finish_handover(p: Dictionary) -> bool:
	var all_clear := true
	for m in p["crew"]:
		var j := int(m.get("job", JOB_IDLE))
		if j == JOB_ARRIVE:
			continue
		if j == JOB_STAND_CLEAR:
			if int(m.get("job_step", 0)) != S9_STAND:
				all_clear = false
			continue
		if bool(m.get("hammering", false)):
			_hammer_end(p, m)
		m["job"] = JOB_STAND_CLEAR
		m["job_step"] = 0
		m["rejob"] = true
		m["job_target"] = null
		m.erase("deliver_to")
		all_clear = false
	return all_clear


# `person_type[+0x10] - person[+0x78]` — how much more this unit can carry
# (the dst arm of `FUN_004a7860`, 0x4a78af). A brave holds exactly one load.
func _carry_room(m: Dictionary) -> int:
	var cap: int = types.person_wood(int(m.get("subtype", 2)))
	return maxi(0, cap - int(m.get("carrying", 0)))


# Put down whatever fits. `amount = min(amount, available, capacity)` (0x4a7950)
# with the plan's capacity `typerec[+0x1a] - [+0x96]`; the remainder stays on
# the brave rather than evaporating.
func _deliver(p: Dictionary, m: Dictionary) -> int:
	var carrying := int(m.get("carrying", 0))
	if carrying <= 0:
		return 0
	if bool(p.get("yard", false)):
		return _deliver_yard(p, m, carrying)
	# The mover's plan arm (0x4a78af): capacity `typerec[+0x1a] - [+0x96]`, the
	# FULL cost, in both phases. The site phase still sees roughly one load:
	# its BUILD flag clears at `typerec[+0x18]` (0x4b8711), so job 7 gets one
	# worker there, and job 3 puts felled wood down at the door (0x495dd6)
	# rather than into the plan (construction.md 3.13).
	var cap: int = types.wood_cost(int(p["subtype"]))
	var room: int = cap - int(p["wood"])
	var give: int = mini(carrying, maxi(0, room))
	if give <= 0:
		return 0
	m["carrying"] = carrying - give
	if carrying - give <= 0:
		m.erase("deliver_to")
	add_wood(p, give)
	return give


# A VEHICLE YARD AS THE DELIVERY TARGET (vehicles.md 2.2): the lodger's wood run
# is job 7's own machine, `FUN_00496750(P, 0)`, and the mover `FUN_004a7860`
# puts the load into `B[+0xa4]`, capped at `R(t)+0x13 - B[+0xa4]`
# (construction.md 3.5, the "boat/balloon hut" row). `p["wood"]` IS that store
# and `p["cap_wood"]` the vehicle's cost; there are no stages here (the slipway
# display reads the store itself, Yards.display_stage).
func _deliver_yard(p: Dictionary, m: Dictionary, carrying: int) -> int:
	var room: int = int(p.get("cap_wood", 0)) - int(p["wood"])
	var give: int = mini(carrying, maxi(0, room))
	if give <= 0:
		return 0
	m["carrying"] = carrying - give
	if carrying - give <= 0:
		m.erase("deliver_to")
	p["wood"] = int(p["wood"]) + give
	_emit("yard_wood", p, {"member": m, "wood": int(p["wood"]), "gave": give})
	return give


# One turn of a yard lodger's wood run: job 7 with the yard as the target. `y`
# is the yard record Yards keeps (a plan-shaped Dictionary: `yard` true, `wood`
# the store, `building` the yard's id, `deliver_cell` its door). Returns true when
# the run is over: the load is in, the handler returned 2 and the caller sets
# `P[+0xa9] = 0` (FUN_004da5b0).
func yard_haul(world, y: Dictionary, m: Dictionary) -> bool:
	_world = world
	if int(m.get("job", 0)) != JOB_BUILD:
		m["job"] = JOB_BUILD
		m["job_step"] = HAUL_START
		m["job_entry"] = true
		m["jt"] = 0
		m.erase("job_target")
		m.erase("deliver_to")
	m["jt"] = int(m.get("jt", 0)) + 1
	_work_build(world, y, m)
	if int(m.get("job", JOB_BUILD)) != JOB_BUILD:
		m["job"] = JOB_IDLE
		return true
	return false


func yard_release(m: Dictionary) -> void:
	_release(m)


func _at_cell(m: Dictionary, c: Vector2i) -> bool:
	return int(m.get("gx", -1)) == c.x and int(m.get("gy", -1)) == c.y


# "At the site" is the footprint or the ring just outside it — a brave hammers
# from beside the frame, not from inside it, and the footprint's own cells are
# where job 9 is trying to clear everyone off.
func _at_site(p: Dictionary, m: Dictionary) -> bool:
	var mx := int(m.get("gx", -1))
	var my := int(m.get("gy", -1))
	for c in p["cells"]:
		if absi(PopWorld.wrap_delta(mx, c.x)) <= 1 \
				and absi(PopWorld.wrap_delta(my, c.y)) <= 1:
			return true
	return false


func _emit(kind: String, p: Dictionary, extra := {}) -> void:
	var e := {"kind": kind, "plan": int(p["id"]), "gx": int(p["gx"]),
		"gy": int(p["gy"]), "owner": int(p["owner"]),
		"subtype": int(p["subtype"]), "angle": int(p["angle"])}
	e.merge(extra, true)
	events.append(e)


# SEND a crew member somewhere, and say so only when the destination CHANGES.
# Every job handler goes through here: a handler that quietly stored a target
# and trusted somebody else to walk the worker there is how the clear job sat
# on three trees for 500 turns — `m["clear_target"]` was written every turn and
# read by nobody.
#
# The change test is not just chattiness: Main re-plans a route on every order,
# and re-ordering six crew at 12 Hz would run the wall-follower sixty times a
# second for no movement.
func _send(p: Dictionary, m: Dictionary, job: int, cell: Vector2i, tree := false) -> void:
	if cell.x < 0:
		return
	var prev = m.get("job_target", null)
	if prev != null and prev == cell:
		return
	m["job_target"] = cell
	m["route_goal"] = cell           # `+0x4f`, which survives the step changes that forget job_target
	# `tree`: a walk to a tree, whose arrival box is FUN_004392a0's 0x6f rather
	# than the walk-to-point order's — Main stops the walker short of the trunk.
	_emit("job", p, {"job": job, "member": m, "tx": cell.x, "ty": cell.y,
		"tree": tree})


# The first send after an assignment. Goes through `_send` like every other, so
# there is exactly one place that can order a crew member anywhere.
func _emit_job(p: Dictionary, m: Dictionary, job: int) -> void:
	if job == JOB_BUILD:
		return               # the hauler's machine sends itself, from step 2
	if _can_free_walk():
		return               # every job walks itself on engine positions; the allocation
		                     # only sets the job and the re-plan bit (0x4b8ab3)
	_send(p, m, job, Vector2i(int(p["gx"]), int(p["gy"])))


# Job 9 on engine positions - FUN_00497690 step for step (construction.md 3.12).
func _work_stand_clear_free(world, p: Dictionary, m: Dictionary) -> void:
	if _knocked(m):
		return
	var step := int(m.get("job_step", 0))
	if bool(m.get("rejob", false)) or not (step in [S9_TO_DOOR, S9_TO_SPOT, S9_PAUSE,
			S9_WAIT, S9_STAND, S9_WALKOUT, S9_HEAD, S9_FACE]):
		m["rejob"] = false
		if int(m.get("job_timer", 0)) > 0 and String(m.get("fanim", "")) == "work":
			_chop_end(p, m)
		_ensure_free(m)
		# 0x4976de: his own cell's `cell[+1] & 2` (a BUILDING's marker cell,
		# any building's) -> 3, else 0x13.
		var c0 := _cell_of(m)
		var on_b: bool = _buildings != null and bool(_buildings.blocks_cell(c0.x, c0.y))
		step = S9_TO_SPOT if on_b else S9_HEAD
		_s9_go(m, step)
	_reseat(m)
	# THE MOVER RUNS BEFORE THE STEP (the person think FUN_004d32b0 calls
	# FUN_004e6d00 at 0x4d32d6, ahead of the state switch that reaches the
	# command-6 job handler): a step's entry sets the walk, the facing and the
	# speed, and the mover takes them on the NEXT turn; the arrival tests
	# below read the position the mover has just left (level1_hut_race.md 13).
	_mover_turn(m)
	var first := bool(m.get("job_entry", false))
	m["job_entry"] = false
	var jt := int(m.get("jt", 0))
	var pts := plan_points(p)
	var door: Vector2i = pts[0]
	var front: Vector2i = pts[1]
	match step:
		S9_HEAD:
			# FUN_00439580: the first turn picks the heading - for a type with
			# `typerec[+0x49] & 2` the bearing FROM the front point TO the door
			# (0x4395e5..0x439638: door - front) plus `(rand & 0x3ff) - 0x200`,
			# else `rand & 0x7ff` - then the speed roll and ANGLE mode. Every
			# 4th turn: done when his cell's `+8 & 0x3ff` is clear (0x4396ef).
			if first:
				var h: int
				if ((types.geti(int(p["subtype"]), "flags", 0) >> 8) & 2) != 0:
					h = Phys.bearing(Phys.s16(door.x - front.x), Phys.s16(door.y - front.y))
					h += (int(_people.rand()) & 0x3ff) - 0x200
				else:
					h = int(_people.rand())
				m["speed"] = _walk_speed(m)
				EngineWalk.release_route(m)
				WalkCast.aim_heading(m, h & 0x7ff)
				m["fanim"] = "run_wood" if int(m.get("carrying", 0)) > 0 else "run"
			if (jt & S9_CHECK_MASK) == 0 and not _cell_has_id(_cell_of(m)):
				_s9_go(m, S9_FACE)
		S9_FACE:
			# 0x497926: `+0x70 = 1`, face the FRONT point, the idle countdown.
			if first:
				m["job_timer"] = 1
				_face_point(m, front)
				_stand(m)
			if _haul_tick(m):
				_s9_go(m, S9_WAIT)
		S9_WAIT:
			if first:
				m["job_timer"] = 6
				_stand(m)
			if _haul_tick(m):
				_s9_go(m, S9_STAND)
		S9_STAND:
			if first:
				_stand(m)
			if (jt & S9_RECHECK_MASK) == 0 and _cell_has_id(_cell_of(m)):
				_s9_go(m, S9_TO_DOOR)
		S9_TO_DOOR:
			# FUN_00438ca0(p, 0x38): the door point, within 0x70.
			if first:
				_fw(m, door)
			if _even(m) and _box(m, door, BOX_NEAR):
				_s9_go(m, S9_WALKOUT)
		S9_WALKOUT:
			# 0x497862: `+0x70 = 5`, heading `+0x5d + rand % 0x31c - 0x18e`
			# (an unsigned divide of the whole word), ANGLE mode; then
			# FUN_00439270, whose first turn is the speed roll.
			if first:
				m["job_timer"] = 5
				var h2: int = int(m.get("facing", 0)) + (int(_people.rand()) & 0xffffffff) % 0x31c - 0x18e
				EngineWalk.release_route(m)
				WalkCast.aim_heading(m, h2 & 0x7ff)
				m["speed"] = _walk_speed(m)
				m["fanim"] = "run_wood" if int(m.get("carrying", 0)) > 0 else "run"
			if _haul_tick(m):
				_s9_go(m, S9_FACE)
		S9_TO_SPOT:
			# FUN_00438db0: the FRONT point with pass bit 1, within 0x70.
			if first:
				_set_pass(p, m)
				_fw(m, front)
			if _even(m) and _box(m, front, BOX_NEAR):
				_s9_go(m, S9_PAUSE)
		S9_PAUSE:
			if first:
				m["job_timer"] = (int(_people.rand()) & 7) + 1
				_stand(m)
			if _wait_391a0(m):
				_s9_go(m, S9_TO_DOOR)
		_:
			_s9_go(m, S9_HEAD)


# Face an engine point the way FUN_00497926 / FUN_004392a0 do: the s16 deltas'
# bearing into `+0x5d`, `+0x57` under angle mode, `+0x26` (+0x400 under the
# drawn flip).
func _face_point(m: Dictionary, pt: Vector2i) -> void:
	var a: int = Phys.bearing(Phys.s16(pt.x - int(m["px"])), Phys.s16(pt.y - int(m["py"])))
	m["facing"] = a
	if (int(m["flags"]) & PersonMoverO.F_ANGLE) != 0:
		m["panic_dir"] = a
	m["drawn"] = ((a + 0x400) & 0x7ff) \
		if (int(m["flags"]) & PersonMoverO.F_DRAWN_FLIP) != 0 else a


# Job 4 on engine positions - FUN_00496220 step for step (construction.md 3.15).
func _work_shoo_free(people, p: Dictionary, m: Dictionary) -> void:
	if _knocked(m):
		return
	var step := int(m.get("job_step", 0))
	if bool(m.get("rejob", false)) or not (step in [S4_WAIT, S4_MILL, S4_SCAN, S4_TO, S4_SHOO]):
		m["rejob"] = false
		_ensure_free(m)
		step = S4_WAIT
		_s9_go(m, step)
	_reseat(m)
	var first := bool(m.get("job_entry", false))
	m["job_entry"] = false
	var jt := int(m.get("jt", 0))
	_mover_turn(m)
	match step:
		S4_WAIT:
			# 0x496280: `+0x70 = 12`, FUN_004391a0 -> 0xe.
			if first:
				m["job_timer"] = S4_WAIT_TURNS
				_stand(m)
			if _wait_391a0(m):
				_s9_go(m, S4_SCAN)
		S4_SCAN:
			# 0x49632e: every 8th turn, the footprint's cells in order and each
			# cell's people; the first the test accepts -> a routed walk
			# (FUN_004e9d80, no speed roll of its own) to HIS cell's centre,
			# `(+0x3d & 0xfe00) + 0x100` per axis (0x496407) -> 0xf.
			if (jt & S4_GATE_MASK) != 0 or people == null:
				return
			if census_plan != -2 and _cl(p):
				_log_shoo_scan(people, p, m)
			for c in census_cells(p):
				for q in people.at_cell(c.x, c.y):
					if shoo_target(q, int(p["owner"])):
						var qp := WalkCast.engine_pos(q)
						var pt := Vector2i((qp.x & 0xfe00) + 0x100, (qp.y & 0xfe00) + 0x100)
						m["shoo_goal"] = c
						EngineWalk.release_route(m)
						m["ew_goal"] = pt
						WalkCast.aim_point(m, pt.x, pt.y)
						_s9_go(m, S4_TO)
						return
			m["job"] = JOB_IDLE           # FUN_00496220 returns 2 (0x496447)
			m["job_step"] = 0
			m["rejob"] = true
			m.erase("shoo_goal")
		S4_TO:
			# FUN_00439480: the speed roll on the first turn; arrived within
			# 0x70 of `+0x4f` on even turns -> 5.
			if first:
				m["speed"] = _walk_speed(m)
				m["fanim"] = "run_wood" if int(m.get("carrying", 0)) > 0 else "run"
			var g: Vector2i = m.get("ew_goal", WalkCast.engine_pos(m))
			if _even(m) and _box(m, g, BOX_NEAR):
				_s9_go(m, S4_MILL)
		S4_MILL:
			# 0x4962a2: `+0x70 = 16`; every 8th turn one game-RNG heading in
			# ANGLE mode - at speed 0 (FUN_004391a0's idle pose), so he turns
			# on the spot; the countdown -> 0x10.
			if first:
				m["job_timer"] = S4_MILL_TURNS
			if (jt & S4_GATE_MASK) == 0:
				var a := int(_people.rand())
				EngineWalk.release_route(m)
				WalkCast.aim_heading(m, a & 0x7ff)
			if first:
				_stand(m)
			if _wait_391a0(m):
				_s9_go(m, S4_SHOO)
		S4_SHOO:
			# 0x49646e: within 0x238 of `+0x4f` (no fold), else back to 0xe.
			var g2: Vector2i = m.get("ew_goal", WalkCast.engine_pos(m))
			if not _box(m, g2, S4_NEAR):
				_s9_go(m, S4_SCAN)
				return
			var here2 := _cell_of(m)
			var who: Array = []
			if people != null:
				for q in people.at_cell(here2.x, here2.y):
					if q != m and shoo_target(q, int(p["owner"])):
						who.append(q)
			var dest := _shoo_cell(here2, int(m.get("facing", 0)))
			if census_plan != -2 and _cl(p):
				var ids := PackedStringArray()
				for q in who:
					ids.append(str(q.get("thing", -1)))
				print("SHOO_PASS plan=%d crew=%s at=(%d,%d) dest=(%d,%d) movers=[%s]" % [
					int(p["id"]), str(m.get("thing", -1)), here2.x, here2.y,
					dest.x, dest.y, ",".join(ids)])
			if dest.x >= 0 and not who.is_empty():
				_emit("shoo", p, {"gx": dest.x, "gy": dest.y, "members": who})
			_s9_go(m, S4_WAIT)
		_:
			_s9_go(m, S4_WAIT)


# Job 1 on engine positions (the inline case 0x4956b8 of FUN_00495520). On the
# re-plan bit the target is chosen: holding wood, the DOOR point (0x4957a7);
# holding nothing with the shell up, the door - or the FRONT point and a stop
# (FUN_004e9b40) when he already stands on the shell's own cell and the type
# has `typerec[+0x49] & 1` (0x495736..0x49576e) - with pass bit 1; no shell,
# FUN_004982e0's mill spot (the front point moved `typerec[+0x22] >> 1` along
# one game-RNG angle). A routed walk there, face it, step 0xf (0x4957d8).
# Every turn in 0xf, arrived (FUN_00439480: the speed roll on its first turn,
# even turns, within 0x70) -> everything he carries goes down as piles
# (0x49581d) and the handler returns 2.
func _work_arrive_free(p: Dictionary, m: Dictionary) -> void:
	if _knocked(m):
		return
	if bool(m.get("rejob", false)) or int(m.get("job_step", 0)) != 0xf:
		m["rejob"] = false
		_ensure_free(m)
		var pts := plan_points(p)
		var pt: Vector2i = pts[0]
		var pass1 := false
		if int(m.get("carrying", 0)) <= 0:
			if int(p.get("building", -1)) >= 0:
				pass1 = true
				if (types.geti(int(p["subtype"]), "flags", 0) >> 8) & 1:
					var c0 := _cell_of(m)
					if _buildings != null \
							and int(_buildings.building_on_cell(c0.x, c0.y)) == int(p["building"]):
						pt = pts[1]
			else:
				var r: int = types.mill_radius(int(p["subtype"])) >> 1
				pt = Phys.move(int(pts[1].x), int(pts[1].y), int(_people.rand()) & 0x7ff, r)
		EngineWalk.release_route(m)
		m["ew_goal"] = Vector2i(pt.x & 0xffff, pt.y & 0xffff)
		WalkCast.aim_point(m, pt.x, pt.y)
		_face_point(m, pt)
		if pass1:
			_set_pass(p, m)
		# 0x4957af..0x4957b8: the walk is FUN_004e9d80, a ROUTED walk - its
		# FUN_004e9e80 (0x4e9da6) plans the route and may move the goal onto a
		# door. Ours steered straight at the point and only planned when the
		# mover's re-route request came up after a sidestep, so a joiner whose
		# straight line met the coast slid along it: level 7's drum-tower crew
		# lost ~65 turns on the way from the start island, and one of them
		# went to can't-get-there and off the crew (ai_build_order.md 4.5).
		_route_walk(m, pt)
		# 0x4957e7..0x4957fc: not within 0x70 + 0x600 of the point on both
		# axes (FUN_00432da0) -> `+0x76 |= 8`, the FORMATION bit: a long walk
		# to the site is a formation walk (group_walk.md 1;
		# sim/FormationWalk.gd takes a crew member carrying it). Cleared by the
		# job tail when a handler hands him another job (0x495888, _work).
		if not _box(m, pt, CREW_FORM_NEAR):
			m["crew_form"] = true
		_haul_go(m, 0xf)
	_reseat(m)
	var first := bool(m.get("job_entry", false))
	m["job_entry"] = false
	_mover_turn(m)
	if first:
		m["speed"] = _walk_speed(m)
		m["fanim"] = "run_wood" if int(m.get("carrying", 0)) > 0 else "run"
	var g: Vector2i = m.get("ew_goal", WalkCast.engine_pos(m))
	if _even(m) and _box(m, g, BOX_NEAR):
		drop_at_door(p, m)
		m["job"] = JOB_IDLE
		m["job_step"] = 0
		m["rejob"] = true


# The type-5 (scenery) things on a cell as job 3 and the census meet them, in
# the cell's list order: {"key", "sub"} with `key` a tree's cell (Vector2i), a
# pile's id (int) or a plant's Vector3i(x, y, 7). The order is `cell_scenery`'s.
func _clear_things(c: Vector2i) -> Array:
	var out: Array = []
	for t in cell_scenery(c):
		out.append(t)
	return out


func _thing_live(key) -> bool:
	if key is Vector2i:
		return tree_wood(key.x, key.y) > 0
	if key is Vector3i:
		return plants.has(Vector2i(key.x, key.y))
	if key is int:
		return piles != null and piles.has(key)
	return false


func _thing_sub(key) -> int:
	if key is Vector2i:
		return int(tree_type.get(key, 1))
	if key is Vector3i:
		var pc := Vector2i(key.x, key.y)
		return int(plants[pc]["sub"]) if plants.has(pc) else 7
	return 11


# The thing's own position `+0x3d`: a tree or a plant stands at its cell
# centre, a pile at its jittered point.
func _thing_pos(key) -> Vector2i:
	if key is int and piles != null and piles.has(key):
		var pl: Dictionary = piles.piles[key]
		return Vector2i(int(pl["x"]), int(pl["y"]))
	return Vector2i(key.x * 512 + 256, key.y * 512 + 256)


# Job 3 on engine positions - FUN_00495d70 step for step (construction.md 3.13).
func _work_clear_free(world, p: Dictionary, m: Dictionary) -> void:
	if _knocked(m):
		return
	var step := int(m.get("job_step", 0))
	if bool(m.get("rejob", false)) or not (step in [CL_DROP, CL_WAIT, CL_SEEK, CL_TO,
			CL_BACK, CL_BURN, CL_FACE, CL_LIFT, CL_STROKE]):
		m["rejob"] = false
		_ensure_free(m)
		_haul_go(m, CL_WAIT)
		step = CL_WAIT
	_reseat(m)
	var entry := bool(m.get("job_entry", true))
	m["job_entry"] = false
	var jt := int(m.get("jt", 0))
	var key = m.get("clear_thing", null)
	_mover_turn(m)
	# 0x495d8c: the walk-backwards bit `+0x0c & 0x8000` is cleared every turn
	# (the mover has run on it; step 0xd's FUN_004393d0 sets it again).
	m["flags"] = int(m.get("flags", 0)) & ~PersonMoverO.F_DRAWN_FLIP
	match step:
		CL_WAIT:
			# 0x495e00: `+0x70 = 16`, the target `+0x72 = 0`, FUN_004391a0 -> 0xa.
			if entry:
				m["job_timer"] = CL_WAIT_TURNS
				m.erase("clear_thing")
				_stand(m)
			if _wait_391a0(m):
				_haul_go(m, CL_SEEK)
		CL_SEEK:
			# 0x495e2f: one turn in 8, the footprint's cells in list order and
			# each cell's things; the first scenery whose row has 0x40 (trees,
			# plants, the wood pile) -> `+0x72`, 0xb. None -> the handler
			# returns 2. (The `+0x90 & 4` exemption is a person flag no brave
			# on a crew carries here.)
			if (jt & CL_SEEK_MASK) != 0:
				return
			for fc in census_cells(p):
				for t in _clear_things(fc):
					if (SCENERY_ROW_FLAGS[clampi(int(t["sub"]), 0, 23)] & SCN_CLEAR_SEEK) != 0:
						m["clear_thing"] = t["key"]
						_haul_go(m, CL_TO)
						return
			m.erase("clear_thing")
			m["job"] = JOB_IDLE           # the handler returns 2 (0x495ef3)
			m["job_step"] = 0
			m["rejob"] = true
		CL_TO:
			# FUN_004392a0: first turn the speed roll, a routed walk to the
			# thing's position, face it; gone -> 4; even turns within 0x70 of
			# `+0x4f` -> 0x15.
			if key == null or not _thing_live(key):
				_haul_go(m, CL_WAIT)
				return
			if entry:
				var tp := _thing_pos(key)
				m["speed"] = _walk_speed(m)
				m["fanim"] = "run_wood" if int(m.get("carrying", 0)) > 0 else "run"
				EngineWalk.release_route(m)
				m["ew_goal"] = tp
				WalkCast.aim_point(m, tp.x, tp.y)
				_face_point(m, tp)
			var g: Vector2i = m.get("ew_goal", WalkCast.engine_pos(m))
			if _even(m) and _box(m, g, BOX_NEAR):
				_haul_go(m, CL_FACE)
		CL_FACE:
			# 0x495fb2: `+0x70 = 6`; gone -> 4; FUN_00439240 (the idle pose on
			# its first turn), then by the row flags: 0x80 -> 0x14 (burn it),
			# 0x10 -> 0x33 (a tree: chop), subtype 11 -> 0x1d (a pile: lift).
			if entry:
				m["job_timer"] = CL_FACE_TURNS
			if key == null or not _thing_live(key):
				_haul_go(m, CL_WAIT)
				return
			if entry:
				_stand(m)
			if not _haul_tick(m):
				return
			var fl: int = SCENERY_ROW_FLAGS[clampi(_thing_sub(key), 0, 23)]
			if (fl & SCN_BURN) != 0:
				_haul_go(m, CL_BURN)
			elif (fl & SCN_CLEAR_HALF) != 0:
				_haul_go(m, CL_STROKE)
			elif _thing_sub(key) == 11:
				_haul_go(m, CL_LIFT)
		CL_BURN:
			# 0x495f52: within 0x38 + 0x38 of `+0x4f` (FUN_00432da0): the
			# thing set alight (FUN_004a7b60(t, 0, 0)) -> 0xd; gone -> 4;
			# not within -> 0xa.
			var gb: Vector2i = m.get("ew_goal", WalkCast.engine_pos(m))
			if not _box(m, gb, BOX_NEAR):
				_haul_go(m, CL_SEEK)
			elif key == null or not _thing_live(key):
				_haul_go(m, CL_WAIT)
			else:
				if fire != null:
					fire.ignite(key)
				_haul_go(m, CL_BACK)
		CL_BACK:
			# 0x495f29 / FUN_004393d0: `+0x70 = 5`; first turn the speed roll
			# and a heading of `+0x5d + 0x400` in ANGLE mode - he backs away,
			# `+0x0c |= 0x8000` (drawn reversed) on every turn; at 0 the idle
			# pose and the facing restored -> 4.
			if entry:
				m["job_timer"] = 5
				m["speed"] = _walk_speed(m)
				m["fanim"] = "run"
				EngineWalk.release_route(m)
				WalkCast.aim_heading(m, (int(m.get("facing", 0)) + 0x400) & 0x7ff)
			m["flags"] = int(m["flags"]) | PersonMoverO.F_DRAWN_FLIP
			if _haul_tick(m):
				m["flags"] = int(m["flags"]) & ~PersonMoverO.F_DRAWN_FLIP
				_stand(m)
				_face_point_angle(m, int(m.get("facing", 0)))
				_haul_go(m, CL_WAIT)
		CL_LIFT:
			# 0x496052: within 0x70 of `+0x4f`: the pile taken, up to
			# `WOOD_<person>` (FUN_004a7860) -> 1; gone -> 4; not within -> 0xa.
			var gl: Vector2i = m.get("ew_goal", WalkCast.engine_pos(m))
			if not _box(m, gl, BOX_NEAR):
				_haul_go(m, CL_SEEK)
			elif key == null or not _thing_live(key):
				_haul_go(m, CL_WAIT)
			else:
				if _carry_room(m) > 0:
					m["carrying"] = int(m.get("carrying", 0)) + _src_take(key, _carry_room(m), int(m.get("owner", -1)))
				_haul_go(m, CL_DROP)
		CL_STROKE:
			# 0x4960cc: first turn the *_WORK pose, sound 1 (flag 0x10) and
			# `+0x70 = person_type[+0x55]`; then every turn, within 0x70 of
			# `+0x4f`: gone -> 4; hands full -> 1; else the countdown, and at 0
			# FUN_004a7860 -> 1. Not within -> 0xa.
			if entry:
				m["job_timer"] = types.person_chop_turns(int(m.get("subtype", 2)))
				var tc := Vector2i((_thing_pos(key).x >> 9) & 127, (_thing_pos(key).y >> 9) & 127) \
					if key != null else _cell_of(m)
				_emit("chop", p, {"member": m, "tx": tc.x, "ty": tc.y})
			var gs: Vector2i = m.get("ew_goal", WalkCast.engine_pos(m))
			if not _box(m, gs, BOX_NEAR):
				_chop_end(p, m)
				_haul_go(m, CL_SEEK)
			elif key == null or not _thing_live(key):
				_chop_end(p, m)
				_haul_go(m, CL_WAIT)
			elif _carry_room(m) <= 0:
				_chop_end(p, m)
				_haul_go(m, CL_DROP)
			elif _haul_tick(m):
				_chop_end(p, m)
				m["carrying"] = int(m.get("carrying", 0)) + _src_take(key, _carry_room(m), int(m.get("owner", -1)))
				_haul_go(m, CL_DROP)
		CL_DROP:
			# 0x495dd6: FUN_00438ca0(p, 0x38) to the DOOR point; within 0x70
			# FUN_004d58c0(p, 0) puts everything he carries down there -> 4.
			var door: Vector2i = plan_points(p)[0]
			if entry:
				_fw(m, door)
			if _even(m) and _box(m, door, BOX_NEAR):
				drop_at_door(p, m)
				_haul_go(m, CL_WAIT)
		_:
			_haul_go(m, CL_WAIT)


func _face_point_angle(m: Dictionary, a: int) -> void:
	a &= 0x7ff
	m["facing"] = a
	if (int(m["flags"]) & PersonMoverO.F_ANGLE) != 0:
		m["panic_dir"] = a
	m["drawn"] = ((a + 0x400) & 0x7ff) \
		if (int(m["flags"]) & PersonMoverO.F_DRAWN_FLIP) != 0 else a
