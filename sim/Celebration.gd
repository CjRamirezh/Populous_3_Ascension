# The celebration — person state 0x29, FUN_004e0af0 (D3DPopTB.exe).
#
# Decoded in docs/formats/victory-and-endgame.md section B (re-read whole,
# instruction by instruction, 2026-10-13); this header says what runs here.
#
#   * FUN_00418e30 stamps state 0x29 on every one of the WINNER's people bar
#     the angel and the LOCKED (0x418fed), once. A DEFEAT stamps nobody.
#   * It never ends, and it grows: FUN_004e32a0 hands 0x29 back, instead of the
#     jobless 17, to anyone reaching the state-10 executor's no-command tail
#     while the game is decided (`claims`) — the local player's people on a
#     win; anyone's once at most one player survives a defeat. Ours meets that
#     tail in sim/Idle.gd's turn and in Main's finished-order return
#     (docs/formats/victory-and-endgame.md B.2a).
#   * THE CLOCK IS THE GAME TURN. FUN_004e0af0 is the person think's state 0x29
#     (jump table 0x4d3d18, entry 40), run once per turn by the main loop
#     FUN_004ec6f0, which also steps `+0x2e` (our `phase`). Every "frames" in
#     the older doc text is a turn.
#
# Nine sub-states (`+0x2d`, table 0x4e25ec), all implemented:
#   0  enter (0x4e0b16): drop the wood, stand, route — the SHAMAN (`cmp
#      [edi+0x2b], 7`, 0x4e0c33) to 8, someone aboard a vehicle (`+0x9f`, our
#      `held`) to 7, everyone else to 1.
#   1  the main loop (0x4e0c6a): three actions, each on its own countdown
#        0 RUN   row 25 (*_FLEE)  8 + (rand & 7) turns, run speed
#        1 JUMP  row 7  (*_JUMP)  16 + (rand & 0xf), run speed / 3 (`idiv` by
#                3, 0x4e0ee8 — decoded, not inferred)
#        2 PRAY  row 3  (*_PRAY)  16 + (rand & 0xf), speed 0, turning to the
#                tribe's shaman every 4th turn
#      RUN and JUMP re-aim every 6 + (rand & 0xf) turns: the bearing home plus
#      (rand % 0x58e) - 0x2c7. The next action is the LEAST USED among
#      sub-state-1 neighbours in the 3x3 cells within FUN_00450450 <= 0x27100,
#      histogram seeded from 0x5d4858 = three {s16 count 0, u8 action, s8
#      weight} records {0,0,1} {0,1,1} {0,2,4} — a PRAYING neighbour counts
#      four — bubble-sorted, ties to the earlier record. No neighbour, or the
#      5th choice in a row (`+0xa9` >= 4), falls back: RUN, unless the last
#      action was a run, then `(rand & 7) < 4 ? JUMP : PRAY`; either fallback
#      zeroes `+0xa9`. A firewarrior then goes to 2 on `(rand & 3) == 0`.
#      While JUMPING (and not just expired) a person counts its OWN cell:
#      more than 6 ring followers -> nothing; a ring leader there -> follower
#      (4); else 3+ others running or jumping -> leader (3).
#   2  the firewarrior's flourish (0x4e16a1): SUPER_FIST_ATTACK (row 15) for
#      one whole play of the anim, firing FUN_0051fbf0(self, 0, &pt) at
#      pt = 0x500 ahead along his facing and 0xc00 up — the same two shots as
#      a volley, but with NO target: FUN_004bbcf0 stores the point as the
#      destination (`+0x7c = 2`) and on arrival FUN_004bbf30 plays sound 0xb2
#      and deletes the shot WITHOUT calling the landing FUN_00514410 — no
#      damage (0x4bc4c9). Then row 15 held on frame 0 (`+0x35 |= 2`) 16 turns.
#   3  ring leader (0x4e1866): 40..71 turns, a random start phase (`+0x70 =
#      rand & 0x7ff`). Every turn, every same-owner sub-3/4 celebrator in the
#      leader's CELL (the leader too) gets a slot on a circle of radius 0x80
#      about the cell centre ((x & ~0x1ff) + 0x100), slot k at phase +
#      k * (0x800 / count) — FUN_004e6a70(centre, angle, 0x80). Within 12 on
#      both axes he stops and faces the CENTRE; else FUN_004e9dd0 sends him at
#      the slot (run speed rolled if he had none). The phase turns 0x5b on
#      every 8th turn. Six or more in the ring and the leader starts a CONGA.
#   4  ring follower (0x4e1d08): no leader in his cell, or more than six
#      followers, and he is back to 1. On entry he copies the leader's frame
#      (`+0x39`) and frame delay (`+0x37`) so they jump in step — ONCE.
#   5  conga leader (0x4e1eaa): 256..511 turns. A four-step cycle from the
#      6-byte table at 0x5d4868 {u16 turns, u8 next, u8 mode, u8 re-aim, u8 0}:
#        step 0: 11 turns, mode 1, re-aim  -> RUN (row 1), followers 0x50 a
#                turn, the leader 0x28; he re-aims (facing + rand % 0x471 -
#                0x238) and each follower runs at the point 0x60 behind the
#                one in front of him
#        step 1:  2 turns -> STAND (row 0), speed 0
#        step 2:  2 turns -> JUMP frame 0, HELD (`+0x35 |= 2`, `+0x39 = 0`)
#        step 3:  4 turns -> JUMP frame 1, HELD (`+0x39 = 1`)
#      (FUN_004e2610). In the mode-0 steps each follower turns to face the one
#      in front. Every 8th turn (and on entry) he recruits every same-owner
#      celebrator in sub-state 1..4 in the cells of the line into 6. A broken
#      chain (someone left 0x29/6) ends the dance next turn.
#   6  joining the line (0x4e231c): on entry, link onto the END of the
#      leader's `+0x74` chain; back to 1 the moment the leader is gone or no
#      longer a conga leader. Everything else is done to him by the leader.
#   7  aboard a vehicle (0x4e23d0): PRAY, turning to the shaman every 4th
#      turn, until `+0x9f` (our `held`) clears.
#   8  the shaman: stand; every 32..63 turns a new random facing.
#
# OURS, named:
#   * The movement law is the engine's generic mover (sim/PersonMover.gd,
#     FUN_004e6d00; oracle `mv_walk`, docs/engine/decodes/mover.md §1/§3): a
#     heading (`_steer`: +0x57 with 0x80|0x1000) or a point (`_send`:
#     FUN_004e9dd0), `+0x0c & 0x200` the arrival clamp (set with 0x200000 on
#     every dancer the ring leader places and by a conga mode-1 send) - which
#     lands him 1/16 PAST the point, the impulse scaling the clamped speed - the
#     slope-scaled impulse, the step test and the sidestep at an obstacle.
#     The heading +0x57 is `panic_dir` and the facing +0x5d `facing`: a
#     steer writes the heading and the mover turns the facing toward it at
#     256 a turn (every placed dancer snaps, 0x200000).
#   * (DECODED, not ours: the run speed's base `speed_base` is the subtype's
#     *_SPEED constant, and the binding table targets exactly
#     int16[0x5a7b94 + 26 * movement class] for each - BRAVE_SPEED class 2,
#     WARRIOR 14, RELIGIOUS 15, SPY 16, SUPER_WARRIOR 17, MEDICINE_MAN 18,
#     the classes the type table's +0x02 gives subtypes 2..7; the wild man's
#     class 0 has no binding and keeps the compiled 40. The roll on top of it
#     (+ rand % max(base >> 2, 1), x2 under Bloodlust) is the engine's too.)
#   * Cell lists: the engine walks a cell's thing list (cell `+6`, next at
#     `+0x20`) from the HEAD, and every place or relink pushes on the head
#     (mover.md §6.2) — newest arrival first. `_mates` walks ours the same way,
#     by each person's cell-link serial (`link`, ThingOrder.link_stamp), so the
#     ring's slots and the conga's recruits are handed out in the engine's order.
#   * The flying / rolling enter rows (12 / 2) are modelled (stand_row_name).
#   * Sub-state 0's `+0x0e & 0x80` branch (0x4e0bd8..0x4e0c2c, DECODED and
#     built): a celebrant who is INSIDE a building (our FLAG_IN_BUILDING) is
#     ejected from the building on his cell — FUN_00407490(building, person),
#     whose FUN_004d80e0 mode 1 puts him back on the map at the door without
#     changing his state — and `+0x0c &= ~0x10`. The win's stamp does reach
#     the lodgers (it skips only `+0x0c & 0x100000`, which no building entry
#     sets on a person), so every hut empties on its lodgers' first turn of
#     the celebration. Main supplies the eject (`eject_indoors`).

const Person = preload("res://sim/Person.gd")
const Combat = preload("res://sim/Combat.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const MoverO = preload("res://sim/PersonMover.gd")
const WalkCast = preload("res://sim/WalkCast.gd")

const STATE := 0x29
const ACT_RUN := 0
const ACT_JUMP := 1
const ACT_PRAY := 2
const NEIGHBOUR_MAX := 0x27100      # FUN_00450450 > 0x27100 skips (0x4e1550)
const RUN_SPREAD := 0x58e           # (rand % 0x58e) - 0x2c7, 0x4e1120
const RUN_HALF := 0x2c7

# The animation-table rows (0x5a6d50, docs B.4) the three actions draw — run
# 25 (FLEE), jump 7, pray 3 — reach the renderer through the fanim names
# "flee" / "jump" / "pray" (Main.FANIM_ROW), so no row constant is kept here.
const ROW_SHOOT := 15               # SUPER_FIST_ATTACK

# 0x5d4858: three {s16 count, u8 action, s8 weight} — the chooser's seed.
const HISTOGRAM_SEED := [[0, ACT_RUN, 1], [0, ACT_JUMP, 1], [0, ACT_PRAY, 4]]

# The ring (sub-state 3, 0x4e19ba..0x4e1cf8).
const RING_RADIUS := 0x80           # `push 0x80` at 0x4e1ace
const RING_CENTRE := 0x100          # (x & 0xfe00) + 0x100, 0x4e1a7e
const RING_SPIN := 0x5b             # +0x70 += 0x5b when (+0x2e & 7) == 0
const RING_NEAR := 12               # `cmp eax, 0xc` at 0x4e1b35 / 0x4e1b51
const RING_TO_CONGA := 6            # `cmp [esp+0x2c], 6 ; jl` at 0x4e1cb1
const RING_MAX_FOLLOWERS := 6       # `cmp ebx, 6 ; jg` (0x4e1216, 0x4e1d92)
const RING_START := 3               # `cmp esi, 3 ; jl` at 0x4e121f

# The conga step table at 0x5d4868: [turns, next, mode, re-aim].
const CONGA_STEPS := [[11, 1, 1, 1], [2, 2, 0, 0], [2, 3, 0, 0], [4, 0, 0, 0]]
const CONGA_GAP := 0x60             # FUN_004e6a70(&pt, angle, 0x60)
const CONGA_SPEED := 0x50           # FUN_004e2610 step 0; the leader 0x50 - 0x28
const CONGA_LEAD_SPEED := 0x28
const CONGA_SPREAD := 0x471         # rand % 0x471 - 0x238
const CONGA_HALF := 0x238

# The flourish (sub-state 2).
const FLOURISH_REACH := 0x500       # FUN_004e6a70(&pt, +0x5d, 0x500), 0x4e177c
const FLOURISH_RISE := 0xc00        # pt.z += 0xc00, 0x4e17a9
const FLOURISH_HOLD := 0x10         # +0x70 = 0x10, 0x4e1843

var people = null
# Main's FUN_00407490 for a celebrant inside a building: (p) -> void, out at the
# building's door, his state left alone.
var eject_indoors: Callable = Callable()
const FLAG_IN_BUILDING := 0x800000      # +0x0e & 0x80 (Buildings.FLAG_IN_BUILDING)
const FLAG_0X10 := 0x10                 # +0x0c & 0x10, cleared after the eject (0x4e0c2c)
var combat = null                   # for anim_len (one play of row 15)
var firewarriors = null             # FireWarriors, for the flourish's shots
# subtype -> int16[0x5a7b94 + 26 * movement class], which constant.dat's
# *_SPEED rows patch (BRAVE_SPEED 70 lands on class 2 — the oracle fixtures
# read it back). Main fills it; Combat.SPEED's compiled values are the fallback.
var speed_base := {}
var active := false


func _init(people_ = null) -> void:
	people = people_


# Which outcome is in force — FUN_004e32a0 reads it from [0x89c664] & 6.
var winner := -1                    # [0x89c6f0], the local player, on a WIN
var lost := false                   # [0x89c664] & 4
# FUN_0041b5e0, the surviving-player count (Victory.surviving_players); a lost
# game's survivors celebrate only while it is <= 1. Main installs it.
var survivors: Callable = Callable()


# FUN_00418e30's stamp (0x418fd4..0x418fff), on a WIN only: every one of the
# local player's people bar the angel (`cmp [esi+0x2b], 8`) and bar one whose
# state is LOCKED (`test [esi+0xc], 0x100000` — sinking, dying, a collapsing
# building's crew) is put straight into 0x29.
#
# A DEFEAT stamps nobody: its branch (0x41905e..0x4190f4) walks your people
# only to damage each by its own health. The survivors celebrate one at a
# time, as each runs out of jobs (claims, below). `everyone` is that mode.
func start(winner_: int, everyone := false) -> int:
	active = true
	winner = winner_
	lost = everyone
	if lost:
		return 0
	var n := 0
	for p in people.list:
		if bool(p.get("dead", false)):
			continue
		if int(p["subtype"]) == Person.M_PERSON_ANGEL:
			continue
		if int(p["owner"]) != winner:
			continue
		if (int(p.get("flags", 0)) & Person.FLAG_LOCKED) != 0:
			continue
		enter(p)
		n += 1
	return n


# FUN_004e32a0, the job selector's "no command left" answer (called from the
# state-10 command executor at 0x432cdc, its only caller): 0x29 instead of the
# type's jobless state while the game is decided — for the local player's
# people on a win, for anyone once at most one player survives a defeat. Every
# person that drops back to his default state (10) after the win and finds no
# command therefore joins in: a newborn, a man out of a hut, one back on his
# feet after a knock-down, one whose fight or job ended.
func claims(p: Dictionary) -> bool:
	if not active:
		return false
	if lost:
		return survivors.is_null() or int(survivors.call()) <= 1
	return int(p.get("owner", -1)) == winner


func enter(p: Dictionary) -> void:
	people.set_state(p, STATE)
	p["fight"] = 0
	p["attack"] = null
	p["state_sub"] = 0
	p["c_enter"] = true
	p["arrive"] = false                 # +0x0c & 0x200 is absent on entry
	p.erase("anim_frame")
	# The stamp replaces whatever state he was in, a walk included: state
	# 0x29's own think steers him from here (sub-state 0 routes him), so an
	# engine walk (`ew`) or a free walk-cast in progress ends ON his point.
	# WalkCast.release keeps px/py for a celebrant; without this the walk ran
	# on for a turn and Main's walk finisher dropped the point.
	WalkCast.release(p)
	if not p.has("px"):
		p["px"] = Combat.cell_centre(int(p["gx"]))
		p["py"] = Combat.cell_centre(int(p["gy"]))
	p["home_x"] = Combat.cell_centre(int(p["gx"]))
	p["home_y"] = Combat.cell_centre(int(p["gy"]))


# State 0x29's think runs for whoever is in it (the state table, not the
# win): the attackers of a fallen prison cheer in a game still undecided
# (FUN_0040c3a0, dismantle.md).
func turn() -> void:
	for p in people.list.duplicate():
		if bool(p.get("dead", false)) or int(p["state"]) != STATE:
			continue
		think(p)
		if int(p["state"]) == STATE:
			_mover(p)


# FUN_004e0af0 itself: one person, one turn.
func think(p: Dictionary) -> void:
	match int(p["state_sub"]):
		0:
			_sub0(p)
		1:
			_sub1(p)
		2:
			_sub2(p)
		3:
			_sub3(p)
		4:
			_sub4(p)
		5:
			_sub5(p)
		6:
			_sub6(p)
		7:
			_sub7(p)
		8:
			_sub8(p)


# --- helpers ------------------------------------------------------------------

func _go(p: Dictionary, sub: int) -> void:
	p["state_sub"] = sub
	p["c_enter"] = true


func _entering(p: Dictionary) -> bool:
	if bool(p.get("c_enter", false)):
		p["c_enter"] = false
		return true
	return false


func _rand() -> int:
	return people.rand()


# The run speed roll every sub-state uses (0x4e0d33..0x4e0d9c):
# base + rand % max(base >> 2, 1), doubled under Bloodlust (`+0x16 & 8`).
func run_speed(p: Dictionary) -> int:
	var base: int = int(speed_base.get(int(p["subtype"]),
		Combat.SPEED.get(int(p["subtype"]), 48)))
	var m := maxi(base >> 2, 1)
	var sp := base + _rand() % m
	if (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		sp *= 2
	return sp


# Set an animation by fanim name and restart it on frame 0 (FUN_004d4040;
# FUN_004ee700 clears the hold bit +0x35 & 2).
func _anim(p: Dictionary, name: String) -> void:
	p["fanim"] = name
	p.erase("anim_frame")


# FUN_004ea460 + `+0x57 = h ; +0xc |= 0x80|0x1000`: steer by heading. Only
# the heading +0x57 (`panic_dir`) is written; the facing +0x5d turns toward it
# in the mover at 256 a turn (snapped with 0x200000), as the conga's re-aim
# shows by reading +0x5d and writing +0x57 (0x4e1feb..0x4e2006).
func _steer(p: Dictionary, h: int) -> void:
	p.erase("c_dest")
	p["panic_dir"] = h & 0x7ff
	p["flags"] = int(p["flags"]) | MoverO.F_ANGLE | MoverO.F_STEER


# FUN_004e9dd0(p, &pt): head for a point.
func _send(p: Dictionary, x: int, y: int) -> void:
	p["c_dest"] = Vector2i(x & 0xffff, y & 0xffff)
	p["dest"] = p["c_dest"]
	p["flags"] = (int(p["flags"]) & ~MoverO.F_ANGLE) | MoverO.F_STEER


func _cell_of(p: Dictionary) -> Vector2i:
	return Vector2i((int(p["px"]) >> 9) & 127, (int(p["py"]) >> 9) & 127)


func _mates(p: Dictionary, cell: Vector2i) -> Array:
	var out: Array = []
	for q in people.at_cell(cell.x, cell.y):
		if bool(q.get("dead", false)) or int(q["owner"]) != int(p["owner"]) \
				or int(q["state"]) != STATE or not q.has("px"):
			continue
		out.append(q)
	# The cell's thing list from its head: the newest link first.
	out.sort_custom(func(a, b): return int(a.get("link", 0)) > int(b.get("link", 0)))
	return out


func _shaman(owner: int) -> Variant:
	for q in people.list:
		if int(q["owner"]) == owner and int(q["subtype"]) == Person.M_PERSON_MEDICINE_MAN \
				and not bool(q.get("dead", false)) and q.has("px"):
			return q
	return null


func _face_shaman(p: Dictionary) -> void:
	var s: Variant = _shaman(int(p["owner"]))
	if s != null:
		_steer(p, Phys.bearing(Phys.s16(int(s["px"]) - int(p["px"])),
			Phys.s16(int(s["py"]) - int(p["py"]))))


# The mover's point-mode arrival clamp, `0x4e7006..0x4e704c`: ONLY under
# `+0x0c & 0x200` (our p["arrive"]) - both axis distances to the point < 0x438
# and speed^2 > d^2 - this turn's speed becomes isqrt(d^2), so he lands ON the
# point. Without the flag nothing slows him and he steps the whole speed past it.
# The flag is set by the ring leader on every dancer it places and by a conga
# mode-1 send, and never cleared inside state 0x29 (victory-and-endgame.md
# B.5 "WHO HOLDS IT"); `enter` resets it with the rest of the dancer.
static func arrive_clamp(p: Dictionary, dx: int, dy: int, speed: int) -> bool:
	if not bool(p.get("arrive", false)):
		return false
	if absi(dx) >= 0x438 or absi(dy) >= 0x438:
		return false
	return speed * speed > dx * dx + dy * dy


# The generic mover (PersonMover.physics), every turn - a standing dancer still
# turns. `+0x5f` is c_speed; the arrival flag rides with 0x200000.
func _mover(p: Dictionary) -> void:
	if not p.has("px") or people == null or people.mover == null:
		return
	var mv = people.mover
	mv.world = people._world
	mv.people = people
	if mv.world == null:
		return
	p["speed"] = int(p.get("c_speed", 0))
	var f := int(p["flags"]) & ~(MoverO.F_ARRIVE | MoverO.F_SNAP)
	if bool(p.get("arrive", false)):
		f |= MoverO.F_ARRIVE | MoverO.F_SNAP
	p["flags"] = f
	mv.physics(p)


# --- sub-state 0: enter --------------------------------------------------------

# The enter's pose (0x4e0b82..0x4e0bd0): row 0 STAND (4 STAND_WOOD while wood is
# still carried - only when a pile could not be made), but a person UNDER
# PHYSICS (`+0x0c & 0x80000`, thrown) takes row 12 FLY while airborne
# (`+0x10 & 0x400`) and row 2 ROLL on the ground (clearing `+0x0c & 0x8000`).
static func stand_row_name(p: Dictionary) -> String:
	if bool(p.get("thrown", false)):
		return "fly" if bool(p.get("airborne", false)) else "roll"
	return "stand_wood" if int(p.get("carrying", 0)) >= 1 else "stand"


func _sub0(p: Dictionary) -> void:
	if not _entering(p):
		return
	p["c_next"] = null           # +0x74
	p["c_lead"] = null           # +0x72
	p["carrying"] = 0            # the wood is dropped (one log per 100)
	p["c_speed"] = 0
	p.erase("c_dest")
	_anim(p, stand_row_name(p))
	# 0x4e0bd8: inside a building -> FUN_00407490 on the building of his
	# cell, then `+0x0c &= ~0x10`.
	if (int(p.get("flags", 0)) & FLAG_IN_BUILDING) != 0:
		if eject_indoors.is_valid():
			eject_indoors.call(p)
		# FUN_004d80e0 mode 1 leaves +0x2c alone (0x4d81b8..0x4d821f); our
		# tower vacate puts a man back in his idle state, so undo that here.
		if int(p["state"]) != STATE:
			people.set_state(p, STATE)
			p["state_sub"] = 0
		p["flags"] = int(p.get("flags", 0)) & ~FLAG_0X10
		var c := _cell_of(p) if p.has("px") else Vector2i(-1, -1)
		if c != Vector2i(int(p["gx"]), int(p["gy"])):
			p["px"] = Combat.cell_centre(int(p["gx"]))
			p["py"] = Combat.cell_centre(int(p["gy"]))
	var nxt := 1
	if int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN:
		nxt = 8                                  # 0x4e0c33
	elif int(p.get("held", 0)) != 0:
		nxt = 7                                  # 0x4e0c40
	_go(p, nxt)
	p["cheer"] = ACT_RUN                          # +0xa8 = 0, 0x4e0c57
	p["c_init"] = true                            # +0x76 |= 0x10


# --- sub-state 1: run, jump, pray ---------------------------------------------

func _enter_main(p: Dictionary) -> void:
	p["c_init"] = true
	p["c_t70"] = 0
	p["cheer"] = ACT_RUN
	p["choices"] = 0


func _sub1(p: Dictionary) -> void:
	if _entering(p):
		_enter_main(p)
	var moving := false
	var reaim := false
	var expired := false
	var act := int(p.get("cheer", 0))
	match act:
		ACT_RUN:
			if bool(p.get("c_init", false)):
				p["c_init"] = false
				p["cheer_t"] = 8 + (_rand() & 7)
				p["c_t70"] = int(p["cheer_t"])
				_anim(p, "flee")
				p["c_speed"] = run_speed(p)
				reaim = true
			moving = true
			p["cheer_t"] = int(p["cheer_t"]) - 1
			expired = int(p["cheer_t"]) <= 0
		ACT_JUMP:
			if bool(p.get("c_init", false)):
				p["c_init"] = false
				p["cheer_t"] = 0x10 + (_rand() & 0xf)
				_anim(p, "jump")
				p["c_speed"] = run_speed(p) / 3
			moving = true
			p["cheer_t"] = int(p["cheer_t"]) - 1
			expired = int(p["cheer_t"]) <= 0
		ACT_PRAY:
			if bool(p.get("c_init", false)):
				p["c_speed"] = 0
				p["c_init"] = false
				p["cheer_t"] = 0x10 + (_rand() & 0xf)
				_anim(p, "pray")
			if (int(p.get("phase", 0)) & 3) == 0:
				_face_shaman(p)
			p["cheer_t"] = int(p["cheer_t"]) - 1
			expired = int(p["cheer_t"]) <= 0
	if moving or reaim:
		p["c_t70"] = int(p.get("c_t70", 0)) - 1
		if int(p["c_t70"]) <= 0 or reaim:
			p["c_t70"] = 6 + (_rand() & 0xf)
			var home := Phys.bearing(Phys.s16(int(p["home_x"]) - int(p["px"])),
				Phys.s16(int(p["home_y"]) - int(p["py"])))
			_steer(p, home + _rand() % RUN_SPREAD - RUN_HALF)
	if not expired:
		if act == ACT_JUMP:
			_ring_check(p)
		return
	_choose(p, act)


# 0x4e115b..0x4e123f: a jumper looks at his own cell for a ring to join or
# enough company to start one.
func _ring_check(p: Dictionary) -> void:
	var lively := 0
	var followers := 0
	var leader = null
	for q in _mates(p, _cell_of(p)):
		if is_same(q, p):
			continue
		match int(q["state_sub"]):
			1:
				if int(q.get("cheer", -1)) == ACT_RUN or int(q.get("cheer", -1)) == ACT_JUMP:
					lively += 1
			3:
				leader = q
			4:
				followers += 1
	if followers > RING_MAX_FOLLOWERS:
		return
	if leader == null and lively < RING_START:
		return
	p["c_speed"] = 0
	_go(p, 4 if leader != null else 3)


# The choice (0x4e124b..0x4e169c). `last` is the action that just expired.
func _choose(p: Dictionary, last: int) -> void:
	var tries := int(p.get("choices", 0))
	p["choices"] = tries + 1
	var fallback := true
	var act := ACT_RUN
	if tries < 4:
		var hist: Array = []
		for r in HISTOGRAM_SEED:
			hist.append((r as Array).duplicate())
		var seen := 0
		var c := _cell_of(p)
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				for q in _mates(p, Vector2i(c.x + dx, c.y + dy)):
					if is_same(q, p) or int(q["state_sub"]) != 1:
						continue
					var ddx := Phys.s16(int(q["px"]) - int(p["px"]))
					var ddy := Phys.s16(int(q["py"]) - int(p["py"]))
					if ddx * ddx + ddy * ddy > NEIGHBOUR_MAX:
						continue
					seen += 1
					var a := int(q.get("cheer", 0))
					hist[a][0] = int(hist[a][0]) + int(hist[a][2])
		if seen > 0:
			fallback = false
			act = least_used(hist)
	if fallback:
		p["choices"] = 0
		if last == ACT_RUN:
			act = ACT_JUMP if (_rand() & 7) < 4 else ACT_PRAY
	p["c_init"] = true
	p["cheer"] = act
	if int(p["subtype"]) == Person.M_PERSON_SUPER_WARRIOR and (_rand() & 3) == 0:
		_go(p, 2)


# The bubble sort at 0x4e159b: ascending on the count, stable, so a tie goes to
# the earlier record — RUN, then JUMP, then PRAY. Returns the winner's action.
static func least_used(hist: Array) -> int:
	var h: Array = []
	for r in hist:
		h.append((r as Array).duplicate())
	var swapped := true
	while swapped:
		swapped = false
		for i in range(h.size() - 1):
			if int(h[i][0]) > int(h[i + 1][0]):
				var t = h[i]
				h[i] = h[i + 1]
				h[i + 1] = t
				swapped = true
	return int(h[0][1])


# --- sub-state 2: the firewarrior's flourish -----------------------------------

func _sub2(p: Dictionary) -> void:
	if _entering(p):
		p["cheer"] = 1
		p["c_init"] = true
	match int(p.get("cheer", 1)):
		1:
			if bool(p.get("c_init", false)):
				p["c_init"] = false
				p["c_speed"] = 0
				_anim(p, "shoot")
				p["c_t70"] = combat.anim_len(int(p["subtype"]), ROW_SHOOT) \
					if combat != null else 1
				_flourish_shots(p)
			p["c_t70"] = int(p["c_t70"]) - 1
			if int(p["c_t70"]) == 0:
				p["cheer"] = 2
				p["c_init"] = true
		2:
			if bool(p.get("c_init", false)):
				p["c_init"] = false
				_anim(p, "shoot")
				p["anim_frame"] = 0          # +0x39 = 0, +0x35 |= 2
				p["c_t70"] = FLOURISH_HOLD
			p["c_t70"] = int(p["c_t70"]) - 1
			if int(p["c_t70"]) == 0:
				p.erase("anim_frame")
				_go(p, 1)


# The point FUN_0051fbf0 is handed: 0x500 along his facing, 0xc00 above him.
static func flourish_point(px: int, py: int, pz: int, facing: int) -> Vector3i:
	var v := Phys.move(px, py, facing, FLOURISH_REACH)
	return Vector3i(v.x, v.y, pz + FLOURISH_RISE)


func _flourish_shots(p: Dictionary) -> void:
	if firewarriors == null:
		return
	var z: int = firewarriors._ground(int(p["gx"]), int(p["gy"]))
	firewarriors.point_shot(p, flourish_point(int(p["px"]), int(p["py"]), z,
		int(p.get("facing", 0))))


# --- sub-states 3 and 4: the ring dance ---------------------------------------

func _sub3(p: Dictionary) -> void:
	if _entering(p):
		p["cheer_t"] = 0x28 + (_rand() & 0x1f)
		p["c_t70"] = _rand() & 0x7ff
		_anim(p, "jump")
		p["c_speed"] = run_speed(p)
	var n := ring_turn(p)
	if n == 0:
		p["cheer_t"] = 0
	elif n >= RING_TO_CONGA:
		_go(p, 5)
	if (int(p.get("phase", 0)) & 7) == 0:
		p["c_t70"] = (int(p["c_t70"]) + RING_SPIN) & 0x7ff
	p["cheer_t"] = int(p["cheer_t"]) - 1
	if int(p["cheer_t"]) <= 0:
		_go(p, 1)


# One turn of the ring's placement (0x4e19ba..0x4e1cb1). Returns how many
# stand in it. The slots: k-th member at phase + k * (0x800 / n).
func ring_turn(leader: Dictionary) -> int:
	var cell := _cell_of(leader)
	var ring: Array = []
	for q in _mates(leader, cell):
		var s := int(q["state_sub"])
		if s == 3 or s == 4:
			ring.append(q)
	var n := ring.size()
	if n == 0:
		return 0
	var step := 0x800 / n
	var cx := (int(leader["px"]) & 0xfe00) + RING_CENTRE
	var cy := (int(leader["py"]) & 0xfe00) + RING_CENTRE
	var ang := int(leader.get("c_t70", 0))
	for q in ring:
		q["arrive"] = true              # `+0x0c |= 0x200 | 0x200000`, 0x4e1ada
		var slot := ring_slot(cx, cy, ang)
		if absi(slot.x - int(q["px"])) < RING_NEAR and absi(slot.y - int(q["py"])) < RING_NEAR:
			q["c_speed"] = 0
			_steer(q, Phys.bearing(Phys.s16(cx - int(q["px"])), Phys.s16(cy - int(q["py"]))))
		else:
			_send(q, slot.x, slot.y)
			if int(q.get("c_speed", 0)) == 0:
				q["c_speed"] = run_speed(q)
		ang = (ang + step) & 0x7ff
	return n


static func ring_slot(cx: int, cy: int, angle: int) -> Vector2i:
	return Phys.move(cx, cy, angle, RING_RADIUS)


func _sub4(p: Dictionary) -> void:
	var leader = null
	var followers := 0
	for q in _mates(p, _cell_of(p)):
		match int(q["state_sub"]):
			3:
				leader = q
			4:
				followers += 1          # himself included
	if leader == null or followers > RING_MAX_FOLLOWERS:
		_go(p, 1)
		return
	if not _entering(p):
		return
	_anim(p, "jump")
	p["c_speed"] = run_speed(p)
	p["anim_sync"] = leader            # +0x39 / +0x37 copied once, 0x4e1e87


# --- sub-states 5 and 6: the conga ---------------------------------------------

# FUN_004e2610(person, step).
func conga_step(q: Dictionary, step: int) -> void:
	match step:
		0:
			q["c_speed"] = CONGA_LEAD_SPEED if int(q["state_sub"]) == 5 else CONGA_SPEED
			_anim(q, "run")
		1:
			q["c_speed"] = 0
			_anim(q, "stand")
		2, 3:
			q["c_speed"] = 0
			q["fanim"] = "jump"
			q["anim_frame"] = 0 if step == 2 else 1


func _sub5(p: Dictionary) -> void:
	var entered := _entering(p)
	if entered:
		p["cheer"] = 0
		p["c_init"] = true
		p["c_t70"] = 0x100 + (_rand() & 0xff)
		p["c_next"] = null
	var step := int(p.get("cheer", 0))
	var row: Array = CONGA_STEPS[step]
	var mode := int(row[2])
	var init := bool(p.get("c_init", false))
	var reaim := 0
	if init:
		reaim = int(row[3])
		p["c_init"] = false
		p["cheer_t"] = int(row[0])
	p["cheer_t"] = int(p["cheer_t"]) - 1
	if int(p["cheer_t"]) < 1:
		p["cheer"] = int(row[1])
		p["c_init"] = true
	if init:
		conga_step(p, int(p["cheer"]))
	if reaim != 0:
		_steer(p, int(p.get("facing", 0)) + _rand() % CONGA_SPREAD - CONGA_HALF)
	var whole := true
	var prev: Dictionary = p
	var f = p.get("c_next", null)
	while f != null:
		if bool(f.get("dead", false)) or int(f["state"]) != STATE or int(f["state_sub"]) != 6:
			whole = false
			break
		if init:
			conga_step(f, step)
		if mode == 0:
			_steer(f, Phys.bearing(Phys.s16(int(prev["px"]) - int(f["px"])),
				Phys.s16(int(prev["py"]) - int(f["py"]))))
		else:
			var pt := conga_point(int(prev["px"]), int(prev["py"]),
				int(f["px"]), int(f["py"]))
			f["arrive"] = true          # `+0x0c |= 0x200 | 0x200000`, 0x4e2077
			_send(f, pt.x, pt.y)
		prev = f
		f = f.get("c_next", null)
	if not whole:
		p["c_t70"] = 0
	elif entered or (int(p.get("phase", 0)) & 7) == 0:
		_recruit(p)
	p["c_t70"] = int(p["c_t70"]) - 1
	if int(p["c_t70"]) < 1:
		p["c_next"] = null
		_go(p, 1)


# Where a follower runs to: 0x60 from the one in front, on his own side.
static func conga_point(fx: int, fy: int, x: int, y: int) -> Vector2i:
	return Phys.move(fx, fy, Phys.bearing(Phys.s16(x - fx), Phys.s16(y - fy)), CONGA_GAP)


# 0x4e2214..: every celebrator of his in sub-state 1..4 in the line's cells.
func _recruit(p: Dictionary) -> void:
	var last := Vector2i(-1, -1)
	var m = p
	while m != null:
		var c := _cell_of(m)
		if c != last:
			last = c
			for q in _mates(p, c):
				var s := int(q["state_sub"])
				if s >= 1 and s <= 4:
					q["state_sub"] = 6
					q["c_enter"] = true
					q["c_lead"] = p
					q["c_next"] = null
		m = m.get("c_next", null)


func _sub6(p: Dictionary) -> void:
	var lead = p.get("c_lead", null)
	if lead != null and (bool(lead.get("dead", false)) or int(lead["state_sub"]) != 5):
		lead = null
	if _entering(p):
		p["c_next"] = null
		if lead != null:
			var t: Dictionary = lead
			while t.get("c_next", null) != null and not is_same(t, p):
				t = t["c_next"]
			if not is_same(t, p):
				t["c_next"] = p
	if lead != null:
		return
	p["c_next"] = null
	p["c_lead"] = null
	_go(p, 1)


# --- sub-states 7 and 8 ------------------------------------------------------

func _sub7(p: Dictionary) -> void:
	if _entering(p):
		_anim(p, "pray")
	if (int(p.get("phase", 0)) & 3) == 0:
		_face_shaman(p)
	if int(p.get("held", 0)) == 0:
		_go(p, 1)
		p["cheer"] = ACT_RUN
		p["c_init"] = true


func _sub8(p: Dictionary) -> void:
	if _entering(p):
		p["c_speed"] = 0
		_anim(p, "stand")
		p["c_t70"] = 0
	p["c_t70"] = int(p.get("c_t70", 0)) - 1
	if int(p["c_t70"]) < 1:
		p["c_t70"] = 0x20 + (_rand() & 0x1f)
		_steer(p, _rand() & 0x7ff)
