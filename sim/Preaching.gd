# The preacher — sitting down, preaching, and converting the enemy.
#
# D3DPopTB.exe throughout; written up in docs/engine/combat.md section 11.
#
#   THE SCAN   FUN_0051e7b0, one turn in TWO (person_type +0x2b = 1 for him),
#              from the think EPILOGUE, so during a sermon too
#              (docs/engine/decodes/preacher_stack.md §2-§3, oracles
#              preacher_scan / preacher_search). FUN_0051f030 looks over his
#              scan square: an enemy PREACHER or SHAMAN there is fought
#              (command 0x15, picked by FUN_0051ce50). Not preaching, an enemy
#              within ONE cell makes him sit down and preach where he stands
#              (command 0x20 in the special slot, handler FUN_0043a4d0).
#              Preaching to nobody, one of his OWN people listening to an
#              enemy preacher in the square sends him at that preacher. A
#              sermon whose last sweep caught anyone does not scan.
#   PREACHING  sub-state 2 plays BOOK_OUT (anim 0x5f) once; sub-state 3 loops
#              PREACH (anim 0x61) with a counter that ends the sermon at 0x348
#              = 840 turns. Every other turn FUN_0043abf0 sweeps an r x r block
#              round him (r = +0xa9 = 3, or 5 when he preaches from inside a
#              building) and puts every convertible enemy into state 23,
#              LISTENING. Only the SCAN'S sermon (current command `+0xa7` ==
#              0x20) ends when a sweep catches nobody past turn 32
#              (0x43ab9f); a PREACH order's (0x11) or a guard tower's (0x1f)
#              never does. At 840 turns sub-state 4 (0x43aa7c) ends the
#              sermon only when a later live command is queued behind it;
#              otherwise he takes the book out again (sub-state 2) and goes on.
#   WHO CAN BE person_type +0x2c bit 0x20 (0x43acd1): BRAVE, WARRIOR, SPY and
#   CONVERTED  FIREWARRIOR. Never a preacher, a shaman or a wild man. Plus the
#              usual: an enemy, not allied, not Bloodlusted (+0x16 & 8),
#              not indoors, visible.
#   LISTENING  state 23, FUN_004d83b0. The listener sits (action row 13,
#              *_SIT) and counts down; on entry the timer is PREACHEE_CONV_FREQ
#              HALVED (0x4d8313), then each time it runs out
#              `rand % PREACHEE_CONV_CHANCE == 1` converts him, and a miss
#              resets it to the full frequency. Both get a jitter of
#              `rand % (t >> 3) - (t >> 3) / 2`. constant.dat: FREQ 200 (compiled
#              500), CHANCE 3 (compiled 5) — so roughly one in three every ~200
#              turns, after a first look at ~100.
#   CONVERTED  A NEW person of the listener's subtype is created for the
#              preacher's tribe where the listener sat (0x4d8598), and the
#              listener is destroyed (0x4d87f8) — replaced, not repainted, the
#              same as Convert Wild. Refused while the preacher's tribe is at
#              the 200 population cap (0x4d8528). A sparkle (effect 0x3a) and
#              sound 5 mark it.
#
#   THE SERMON'S BODY (FUN_0043a4d0 sub-state 3, 0x43a7d0..0x43aa63):
#              GESTURES  one turn in 16 (`+0x2e & 0xf == 0`) while no gesture is
#                        running: `rand & 3` from the VISUAL stream 0x89bc72;
#                        0 or 1 starts anim 0x63 / 0x62 (`rand & 1`), and if the
#                        last sweep caught somebody the preacher SPEAKS (event
#                        0x33 for the local player's tribe, 0xbd for any other).
#                        It ends when the anim's frame counter reaches its last
#                        frame and the countdown `+0x37` is 0; then 0x61 resumes.
#              FACING    the sweep's tail (0x43ab6a): with FOUR OR FEWER
#                        listeners (`+0xb2 & 2`, set by FUN_0043abf0 at
#                        0x43ae9c) he turns to the FIRST listener's bearing. With
#                        MORE, that bit is clear and the +0xa8 layer sways him:
#                        one turn in 16 `game rand & 3` -> mode 1 (a 0x28-turn
#                        timer; every 8th turn facing += 0x18) or mode 2 (one
#                        random facing); the physics (FUN_004e6d00) snaps +0x5d to
#                        the +0x57 angle because the command start set
#                        `+0x0c & 0x200000` (0x43a50c) and nothing here clears it.
#
#   WHERE HE MAY STAND  FUN_0043a310(person, &point, flag), called from the
#              handler's sub-states 1 and 5 (docs/engine/unmapped/
#              0x401000-0x460000.md D6): the step test FUN_005178d0 must say 0
#              (or 1 on a guard tower's cell that FUN_00518070 lets him stand
#              in), and unless `flag` is set no OTHER preacher who is
#              "preaching" (FUN_004df0e0: a command 0x11 / 0x1f / 0x20 in
#              hand, walking OR preaching) has his own point (+0x4f) on that
#              cell. Sub-state 5, the scan's command 0x20, tests his own spot
#              with the flag SET and goes straight to the sermon; only when
#              that fails does sub-state 1 look for a place. Command 0x11
#              (the AI's PREACH at a cell) starts in sub-state 1: walk to the
#              point, and from every 4th turn re-test it; a failing spot is
#              replaced by the first passing cell of MWSEARCH rings 0..16
#              round the COMMAND point. This is what makes one sermon per cell.
#   THE LISTENER'S SEAT  state 23 sub-states 0..2 (FUN_004d83b0 at 0x4d887e /
#              0x4d89a0, docs/engine/unmapped/0x460000-0x4c0000.md 3.2): 48
#              seats round the preacher (table 0x972ae8, filled by 0x429a00:
#              8 at radius 0x100, 16 at 0x200, 24 at 0x300, x = cos, y = sin);
#              0x49bb60 picks the free, standable seat nearest the listener's
#              own offset, he walks to it, and on arrival (within 0x70) is
#              placed exactly on it - or, if somebody took it first, goes back
#              to sub-state 0 (0x4d8aba) and chooses again.
#
# DEPARTURES, named:
#   * The special slot (+0x9b) is a FRONT record in the queue (`special`): a
#     command 0x11 the scan's 0x20 interrupts waits behind it and restarts.
#   * (The guard-tower preacher's epilogue scan is built: see below.)
#   * The listener's walk to his seat is Main's order walker (it ends at the
#     cell centre; arrival is `within 0x70` OR "the walk ended short but within
#     1.5 cells", the PersonCommands fallback), then he is snapped onto the
#     exact seat point.
#   * The convert's walk to his spot on the 0x500 ring round the preacher
#     (FUN_0049bb20's offset, DECODED, `_convert`) is handed to Main's order
#     walker as a `walk` event carrying the point; the walk's END is ours
#     (command 3's window round the point), not traced through the state the
#     create leaves him in.
#   * Preaching from inside a building (r = 5) is reachable from a GUARD TOWER
#     only (sim/TowerOccupant.gd): state 21's entry (0x4d2c6b -> FUN_004deff0)
#     mints command 0x1f for a preacher on a tower, so he preaches from the
#     top with +0xa9 = 3 + 2 (0x43a53c) without scanning first. The command
#     start (0x433246) puts him ON the tower's front point and sub-state 1
#     then waits for an even turn whose spot test passes (`_tower_start`,
#     `_tower_sub1`); he is frozen (+0x0c & 0x4000), so its walk never moves.
#     His epilogue scan is the ground preacher's (FUN_0051e7b0 from his point,
#     radius 3); a hit's 0x15 brings him down (FUN_0043d510).

const Person = preload("res://sim/Person.gd")
const Alliances = preload("res://sim/Alliances.gd")
const PopWorld = preload("res://sim/World.gd")
const TowerOccupant = preload("res://sim/TowerOccupant.gd")
const Combat = preload("res://sim/Combat.gd")
const EnginePhysics = preload("res://sim/EnginePhysics.gd")
const TargetPick = preload("res://sim/TargetPick.gd")
const Spy = preload("res://sim/Spy.gd")
const Idle = preload("res://sim/Idle.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const BuildingTypes = preload("res://sim/BuildingTypes.gd")

const STATE_LISTEN := 0x17
const SERMON_TURNS := 0x348              # 840, 0x43a7f7
const LONELY_TURNS := 0x20               # 0x43aba8 — nobody listening
# The sermon's command, the engine's `+0xa7` (person-states.md 2.7): the lonely
# end tests whether byte +0xa7 equals 0x20 (0x43ab9f) — the scan's sit-down only.
const SERMON_SCAN := 0x20                # FUN_0051e7b0's command
const SERMON_ORDER := 0x11               # PREACH at a point (PersonCommands.CMD_PREACH)
const SERMON_TOWER := 0x1f               # a guard tower's, minted by FUN_004deff0
const SUB_WALK := 1                      # sub-state 1, the walk to the point (0x43a4ea)
const SUB_RESTART := 4                   # sub-state 4, 0x43aa7c (`+0x2d = 4` at 0x43aa63)
const PREACH_RADIUS := 3                 # +0xa9, 0x43a502
const POP_CAP := 200                     # 0x4d8528
const ANIM_BOOK_OUT := 0x5f              # 95, 0x43a734
const ANIM_PREACH := 0x61                # 97, 0x43a7bf
const ANIM_GESTURE_ONE := 0x62           # 98, S_ANIM_RELIGIOUS_PREACH_ONE
const ANIM_GESTURE_TWO := 0x63           # 99, S_ANIM_RELIGIOUS_PREACH_TWO
const GESTURE_PERIOD_MASK := 0xf         # a test of +0x2e against 0xf, 0x43a810
const VOICE_OWN := 0x33                  # 51, v_pre_pre*, 0x43a893
const VOICE_OTHER := 0xbd                # 189, En_v_pre_pre*, 0x43a8a0
const SOUND_INVIS_OFF := 0x35            # 53 Invisoff, FUN_004da170 (0x43ab62)
const FACE_LISTENER_MAX := 4             # a signed compare of a local against 4 (greater skips), 0x43ae95
const SWAY_STEP := 0x18                  # a 16-bit add of 0x18 at 0x43a9bc
const SWAY_TURNS := 0x28                 # `+0xaa = 0x28` 0x43a98c
# FUN_0043a4d0 sub-state 1 (0x43a564..0x43a70b).
const SPOT_NEAR := 0x538                 # compare against 0x538 at 0x43a584: close enough to test the spot
const SPOT_ARRIVE := 0xc                 # compare against 0xc at 0x43a5c8: arrived
const SPOT_RINGS := 0x10                 # FUN_0049a2f0(2, 0, 0, 0x10), 0x43a62c
# The listener's seats: FUN_00429a00 fills 0x972ae8 with rings of 8, 16 and 24
# at radius 0x100, 0x200, 0x300 round the preacher.
const SEAT_RINGS := [[0x100, 8], [0x200, 16], [0x300, 24]]
const SEAT_COUNT := 48
const SEAT_NONE_YET := 0x10000           # 0x49bb68: the first "best" distance
const SEAT_ARRIVE := 0x70                # compare against 0x70 at 0x4d89b5: within this of the seat

var people = null
var combat = null
var constants = null
var events: Array = []
# Main wires these: the command queue (a failing spot raises command 0x11), a
# person's engine position, and the walk that stands in for FUN_004e9d80.
var person_cmds = null                   # sim/PersonCommands.gd
var pos_of: Callable = Callable()        # (p) -> Vector2i engine units
# TEST SEAMS (the oracle fixtures stub FUN_005178d0 / the guard-tower stand test):
var step_code_hook: Callable = Callable()    # (p, x, y) -> int
var tower_stand_hook: Callable = Callable()  # (p, cx, cy) -> bool
var point_blocked_hook: Callable = Callable()    # (pt) -> bool, FUN_00518200 != 0

# CHECK_IF_PERSON_PREACHED_TO's one writer, `0x43ada5` in FUN_0043abf0
# (ai-scripts.md, D1 sweep): the moment a person of tribe 0 (BLUE, the
# campaign's human) is put into state 0x17, BLUE's `player+0x93d |= 1 << 31`
# (sticky - nothing clears it) and the word `[0x98cecc]` = that person's cell,
# x byte then y byte (half-cells, `& 0xfe`). `on_blue_preached.call(bx, by)`
# is how Main hands both to the AI script's reads; the latest cell is kept here.
var on_blue_preached: Callable = Callable()
var blue_preached := false
var blue_preached_bytes := [0, 0]


static func half_cell_bytes(px: int, py: int) -> Array:
	return [(px >> 8) & 0xfe, (py >> 8) & 0xfe]
var _freq := 200
var _chance := 3
var _convertible := {}                   # subtype -> bool, +0x2c & 0x20
var _book_out_len := 1
# The tribe the engine calls "local" for the sermon voice (`[0x89c6f0]`,
# compared with `+0x2f` at 0x43a88e). Main's player is owner 0.
var local_owner := 0
# The VISUAL random stream (`0x89bc72`) the gesture roll reads. The engine
# re-rolls it every drawn frame as well, so no seed exists to reproduce;
# only the arithmetic is the engine's. Its level-start value is DECODED:
# 0x09d78afe, seeded with the game RNG at 0x42bfc5 (ai_worship_residue.md §9,
# B-AIW7) - that is what a fresh Preaching starts from.
const VSEED_LEVEL_START := 0x09d78afe
var _vseed := VSEED_LEVEL_START
var _shape := {}                         # gesture anim -> Vector2i(frames, step)
var _first = null                        # the first listener the last sweep met


func _init(people_ = null, combat_ = null, constants_ = null) -> void:
	people = people_
	combat = combat_
	constants = constants_
	if constants != null:
		_freq = constants.geti("PREACHEE_CONV_FREQ", _freq)
		_chance = constants.geti("PREACHEE_CONV_CHANCE", _chance)
	if combat != null:
		combat.preaching = self
		for st in combat._scan:
			_convertible[int(st)] = (int(combat._scan[st].get("flags2c", 0)) & 0x20) != 0
		_book_out_len = maxi(1, _anim_len(ANIM_BOOK_OUT))
		for aid in [ANIM_GESTURE_ONE, ANIM_GESTURE_TWO]:
			_shape[aid] = _anim_shape(aid)


func _anim_len(aid: int) -> int:
	if combat == null:
		return 1
	var a = combat._anims.get(str(aid), null)
	if a == null:
		return 1
	var f := FileAccess.open("res://gamedata/animations.json", FileAccess.READ)
	if f == null:
		return 1
	var d = JSON.parse_string(f.get_as_text())
	var bank := int(a["bank"])
	var frames: int = (d["banks"][bank][0]["frames"] as Array).size()
	var step := int(d.get("selectors", {}).get(str(int(a["selector"])), {}).get("step", 0))
	return (step + 1) * frames


# (frames, step) of an anim: the per-VSTART frame count the loader builds into
# `[0x59df44]` and the selector's `+3` (the extra turns each frame is held).
# Gesture banks 22 and 23 have the same count in all eight directions, so
# direction 0 stands for them (pinned by test_preaching_sermon).
func _anim_shape(aid: int) -> Vector2i:
	var fallback := Vector2i(10 if aid == ANIM_GESTURE_ONE else 18, 0)
	if combat == null:
		return fallback
	var a = combat._anims.get(str(aid), null)
	if a == null:
		return fallback
	var bank := int(a["bank"])
	if bank < 0 or bank >= combat._banks_all.size():
		return fallback
	var frames: int = (combat._banks_all[bank][0]["frames"] as Array).size()
	var step := int(combat._sel_all.get(str(int(a["selector"])), {}).get("step", 0))
	return Vector2i(frames, step)


# --- The sermon body's arithmetic, pure so the tests can call it -------------

# The engine's LCG step, `x = ror32(x * 0x24a1 + 0x24df, 13)`; the result is
# both the new state and the value every site reads.
static func lcg_next(seed_: int) -> int:
	var v: int = (seed_ * 0x24a1 + 0x24df) & 0xffffffff
	return ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff


# 0x43a84c..0x43a86a: `r & 3` of 0 or 1 starts a gesture (`jg` skips 2 and 3);
# `(r & 1) == 0` -> 0x63 (a compare-with-1 carry trick: 0x62 plus the carry flag, i.e. 0x63 when r&1 is 0, else 0x62).
# 0 means no gesture.
static func gesture_anim(r: int) -> int:
	if (r & 3) > 1:
		return 0
	return ANIM_GESTURE_TWO if (r & 1) == 0 else ANIM_GESTURE_ONE


# 0x43a887..0x43a8a6: his own tribe's voice, or the other-tribe one.
static func voice_event(owner: int, local: int) -> int:
	return VOICE_OWN if owner == local else VOICE_OTHER


# 0x43a8b0..0x43a8d1: wait for `+0x37 == 0`, then end once the frame counter
# `+0x39` has reached `frames - 1`.
static func gesture_done(cnt: int, frame: int, frames: int) -> bool:
	return cnt == 0 and frames - 1 <= frame


# The per-turn animation pass, kind-2 selector arm (0x4ee85e..0x4ee8a9, the
# arm selectors with `+4 == 2` take, which selector 14 does): count down
# `+0x37`; at 0, reload it with the selector's step and advance `+0x39`,
# wrapping at the VSTART record's frame count. Returns (cnt, frame).
static func anim_pass(cnt: int, frame: int, step: int, frames: int) -> Vector2i:
	if cnt != 0:
		return Vector2i(cnt - 1, frame)
	frame += 1
	if frames <= frame:
		frame = 0
	return Vector2i(step, frame)


# FUN_0043abf0's tail (0x43ae95): few enough listeners -> `+0xb2 |= 2`.
static func faces_listener(count: int) -> bool:
	return count <= FACE_LISTENER_MAX


# Mode roll, 0x43a952..0x43a95f: `rand & 3` of 1 or 2 picks that mode.
static func sway_mode(r: int) -> int:
	var m := r & 3
	return m if m == 1 or m == 2 else 0


# Mode 1's steer, 0x43a9b7..0x43a9cd: `+0x5d + 0x18`, 11-bit.
static func sway_face(face: int) -> int:
	return (face + SWAY_STEP) & 0x7ff


# Mode 2's, 0x43aa4e..0x43aa5a: the drawn word & 0x7ff.
static func random_face(r: int) -> int:
	return r & 0x7ff


func convertible(p: Dictionary) -> bool:
	return bool(_convertible.get(int(p["subtype"]), false))


# FUN_0043abf0's per-person test.
func can_convert(preacher: Dictionary, v: Dictionary) -> bool:
	if bool(v.get("dead", false)) or not convertible(v):
		return false
	var po := int(preacher["owner"])
	var vo := int(v["owner"])
	if vo == po or vo == Person.OWNER_NONE or po == Person.OWNER_NONE:
		return false
	# 0x43ad13: not the preacher's ally (the row is his tribe; alliances.md).
	if Alliances.allied(po, vo):
		return false
	var s := int(v["state"])
	if s >= 0 and s < Person.STATE_FLAGS.size() \
			and (int(Person.STATE_FLAGS[s]) & Person.STATEFLAG_NOT_CONVERTIBLE) != 0:
		return false                     # `0x5a6f79[state*5] & 0x20`
	if s == STATE_LISTEN or int(v.get("fight", 0)) != 0:
		return false
	if (int(v.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		return false
	if int(v.get("held", 0)) != 0:
		return false
	if (int(v.get("flags2", 0)) & Person.FLAG2_INVISIBLE) != 0:
		return false
	# One-way (0x43ad46): a spy passing for the preacher's tribe is never made
	# a listener - he cannot be converted by the tribe he is disguised as.
	if Spy.appears(v, po):
		return false
	return true


func is_preaching(p: Dictionary) -> bool:
	return int(p.get("preach", 0)) != 0


# Combat calls begin_turn() and then person_turn() for each preacher in list
# order, inside its own scan loop; turn() then runs the listeners. With no
# Combat attached, turn() does all of it itself.
var _driven := false


func begin_turn() -> void:
	events.clear()
	_driven = true


func person_turn(p: Dictionary) -> void:
	if is_preaching(p):
		_preach_turn(p)
		# The think epilogue's scan runs after the state's handler, whatever
		# it did (0x4d4690 from the epilogue); its gate skips a sermon whose
		# last sweep caught anyone. The guard-tower preacher too: the
		# epilogue's preacher arm (0x4d4723..0x4d477c) and FUN_0051e7b0 have
		# no in-building case, the radius is command 0x1f's engage byte (1,
		# so the type's 3), and the search runs from his own point on the
		# tower (guard-tower.md 5.3, "The scan from the top").
		_scan(p)
	elif on_tower(p):
		# Every pass through IDLE lands him back in state 21, whose entry
		# preaches again (FUN_004deff0) — no scan, no foe test. The command
		# start runs at the END of that think, so sub-state 1 first runs on
		# the next one.
		if int(p.get("held", 0)) == 0 and int(p.get("fight", 0)) == 0:
			_tower_start(p)
	else:
		_scan(p)


static func on_tower(p: Dictionary) -> bool:
	return int(p.get("tower", 0)) != 0


# `+0xa9` (0x43a502): 3, plus 2 when he preaches from inside a building
# (`+0x0c & 0x800000` and a building on his cell, 0x43a514..0x43a53c).
static func radius_for(p: Dictionary) -> int:
	return TowerOccupant.PREACH_RADIUS_INSIDE if on_tower(p) else PREACH_RADIUS


# --- WHERE A PREACHER MAY STAND — FUN_0043a310 (D6) --------------------------

# A person's position in engine units.
func _at(q: Dictionary) -> Vector2i:
	if q.has("seat_pt"):
		return q["seat_pt"]              # seated: exactly on his seat's point
	if pos_of.is_valid():
		return pos_of.call(q)
	return _pos(q)


# FUN_004df0e0: "preaching" is a COMMAND test - state 10 / 0x21 and the current
# command 0x11, 0x1f or 0x20, not done - so a preacher still WALKING to his
# place under command 0x11 counts, as does one in the sermon.
func engine_preaching(q: Dictionary) -> bool:
	if int(q.get("preach", 0)) != 0:
		return true
	# ...from the turn AFTER the command was handed over: the test wants state 10
	# (executing), which the person reaches on his next think.
	var h := PersonCommands.head(q)
	return int(h.get("type", -1)) == PersonCommands.CMD_PREACH and int(h.get("age", 0)) >= 1


# The decision, pure (0x43a310..0x43a4c5): `step` is FUN_005178d0's answer; 1 (a
# footprint) passes only when `tower_ok` (the cell holds a guard tower, building
# +0x2b == 4, and FUN_00518070 lets him stand there); `taken` is "another
# preaching preacher has his point on this cell", ignored when `ignore_others`.
static func spot_core(step: int, tower_ok: bool, taken: bool, ignore_others: bool) -> bool:
	if step != 0:
		if step != 1 or not tower_ok:
			return false
	if ignore_others:
		return true
	return not taken


func spot_ok(p: Dictionary, x: int, y: int, ignore_others: bool) -> bool:
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	var step := _step_code(p, x, y)
	var tower_ok := false
	if step == 1:
		tower_ok = _tower_stand(p, cx, cy)
	var taken := false
	if not ignore_others and (step == 0 or tower_ok):
		taken = _other_preacher_here(p, cx, cy)
	return spot_core(step, tower_ok, taken, ignore_others)


# FUN_005178d0 for this person at a point (engine units). Without a mover (a
# bare test rig) the ground is taken as fit.
func _step_code(p: Dictionary, x: int, y: int) -> int:
	if step_code_hook.is_valid():
		return int(step_code_hook.call(p, x, y))
	if people == null or people.mover == null or people.mover.world == null:
		return 0
	return int(people.mover.step_code(p, x, y))


func _tower_stand(p: Dictionary, cx: int, cy: int) -> bool:
	if tower_stand_hook.is_valid():
		return bool(tower_stand_hook.call(p, cx, cy))
	if combat == null or combat.buildings == null:
		return false
	var bid: int = combat._bld_at(cx, cy)
	if bid < 0:
		return false
	var b = combat.buildings.get_building(bid)
	return b != null and int(b.get("subtype", 0)) == BuildingTypes.GUARD_TOWER \
		and not combat.walk_blocked(p, cx, cy)


# 0x43a42f..0x43a4c3: the thing list of the cell holds another type-1 subtype-4
# person for whom FUN_004df0e0 is true and whose `+0x4f` is on the same cell.
func _other_preacher_here(p: Dictionary, cx: int, cy: int) -> bool:
	if people == null:
		return false
	for q in people.at_cell(cx, cy):
		if is_same(q, p) or bool(q.get("dead", false)) \
				or int(q.get("subtype", 0)) != Person.M_PERSON_RELIGIOUS:
			continue
		if not engine_preaching(q):
			continue
		var d: Vector2i = q.get("pdest", _at(q))
		if ((d.x >> 9) & 127) == cx and ((d.y >> 9) & 127) == cy:
			return true
	return false


static var _search: Array = []


# 0x43a610..0x43a6f6: the point of the first MWSEARCH cell (rings 0..16 from angle
# 0) round the command point `cmd` that passes spot_ok. Offsets are added in
# half-cell BYTES, so the cell wraps at 128; the point is that cell's centre.
# (-1, -1) when none passes.
func find_spot(p: Dictionary, cmd: Vector2i) -> Vector2i:
	if _search.is_empty():
		_search = Idle.walk(0, SPOT_RINGS, 0)
	var c0 := Vector2i((cmd.x >> 9) & 127, (cmd.y >> 9) & 127)
	for d in _search:
		var c := Vector2i((c0.x + d.x) & 127, (c0.y + d.y) & 127)
		var pt := Vector2i((c.x << 9) + 256, (c.y << 9) + 256)
		if spot_ok(p, pt.x, pt.y, false):
			return pt
	return Vector2i(-1, -1)


# --- THE LISTENER'S SEAT — FUN_00429a00 / FUN_0049bb60 / FUN_0049bc20 ----------

static var _seats: Array = []
const CONVERT_WALK_R := 0x500      # the convert's walk-off ring (the value 0x500 passed to 0x4d8600)


# FUN_0049bb20(r, n, i, &x, &y): a = (i << 11) / n, x = cos[a] * r >> 16 (table
# 0x5de5e8), y = sin[a] * r >> 16 (0x5ddde8).
static func seat_offset(r: int, n: int, i: int) -> Vector2i:
	var a := (i << 11) / n
	return Vector2i((EnginePhysics.cos16(a) * r) >> 16, (EnginePhysics.sin16(a) * r) >> 16)


# The 48-entry table FUN_00429a00 builds at 0x972ae8.
static func seat_table() -> Array:
	if _seats.is_empty():
		for ring in SEAT_RINGS:
			for i in range(int(ring[1])):
				_seats.append(seat_offset(int(ring[0]), int(ring[1]), i))
	return _seats


static func _wrap16(v: int) -> int:
	return v & 0xffff


# FUN_0049bb60's choice, pure: of every seat with a smaller Manhattan distance
# to the listener's offset (dx, dy) than the best so far (start 0x10000), the
# last one - in table order, strict `<` - that `free` and `standable` both pass.
# `free(i)` is FUN_0049bc20, `standable(i)` FUN_00518200(preacher + seat[i], 0)
# == 0. Returns the index, or -1.
static func choose_seat(dx: int, dy: int, free: Callable, standable: Callable) -> int:
	var best := SEAT_NONE_YET
	var pick := -1
	var tab := seat_table()
	for i in range(SEAT_COUNT):
		var s: Vector2i = tab[i]
		var d := absi(dx - s.x) + absi(dy - s.y)
		if d >= best:
			continue
		if not bool(free.call(i)):
			continue
		if not bool(standable.call(i)):
			continue
		best = d
		pick = i
	return pick


# The seat's point in engine units: the preacher's position plus the offset,
# each axis added as a 16-bit word.
func seat_point(pr: Dictionary, i: int) -> Vector2i:
	var at := _at(pr)
	var s: Vector2i = seat_table()[i]
	return Vector2i(_wrap16(at.x + s.x), _wrap16(at.y + s.y))


# FUN_0049bc20: a seat is free unless a person in state 0x17 stands EXACTLY on
# its point (both coordinates equal) - the preacher himself missing counts as free.
func seat_free(pr, i: int) -> bool:
	if pr == null or people == null:
		return true
	var pt := seat_point(pr, i)
	for q in people.at_cell((pt.x >> 9) & 127, (pt.y >> 9) & 127):
		if bool(q.get("dead", false)) or int(q["state"]) != STATE_LISTEN:
			continue
		if _at(q) == pt:
			return false
	return true


func _seat_standable(pr: Dictionary, i: int) -> bool:
	var pt := seat_point(pr, i)
	return not _point_blocked(pt)


# FUN_00518200(pt, 0) != 0 at a point.
func _point_blocked(pt: Vector2i) -> bool:
	if point_blocked_hook.is_valid():
		return bool(point_blocked_hook.call(pt))
	if people == null or people.wild == null or people.wild.world == null:
		return false
	return int(people.wild.standable({"px": pt.x, "py": pt.y})) != 0


# 0x4d887e..0x4d88a8: a - b of two 16-bit coordinates, folded to the short way
# round. `|d|` with bit 15 set is wrapped by 0x10000, keeping the sign of d (a
# result of exactly +-0x8000 flips: the engine's `jg` is on the raw difference).
static func fold_offset(a: int, b: int) -> int:
	var d := (a & 0xffff) - (b & 0xffff)
	var m := absi(d)
	if (m & 0x8000) != 0:
		return m - 0x10000 if d > 0 else 0x10000 - m
	return d


static func _s16(v: int) -> int:
	return ((v & 0xffff) ^ 0x8000) - 0x8000


func turn() -> Array:
	if not _driven:
		events.clear()
		if people != null:
			for p in people.list.duplicate():
				if not bool(p.get("dead", false)) \
						and int(p["subtype"]) == Person.M_PERSON_RELIGIOUS:
					person_turn(p)
	_driven = false
	if not _carry.is_empty():
		events.append_array(_carry)
		_carry.clear()
	if people == null:
		return events
	for v in people.list.duplicate():
		if not bool(v.get("dead", false)) and int(v["state"]) == STATE_LISTEN:
			_listen_turn(v)
	return events


func _available(p: Dictionary) -> bool:
	if int(p["owner"]) == Person.OWNER_NONE or int(p.get("held", 0)) != 0:
		return false
	if int(p.get("fight", 0)) != 0 or p.get("attack") != null:
		return false
	# Executing an attack command (0x15 / 0x13 / 0xb): the scan gate
	# FUN_004d44e0 refuses 0x15 and 0xb outright and 0x13 in its walking and
	# hammering sub-states; ours holds those as an AttackStates machine.
	if p.has("atk"):
		return false
	var s := int(p["state"])
	return s == Person.idle_state(int(p["subtype"])) or s == Person.STATE_IDLE


# FUN_0051e7b0 — the preacher's scan (docs/engine/decodes/preacher_stack.md §2,
# oracle preacher_scan). It runs from the think EPILOGUE, after the state's own
# handler, so a preacher in a sermon scans too — unless his current command is a
# sermon (0x11 / 0x1f / 0x20) and his last sweep caught somebody (`+0x76 & 0x40`,
# the gate at 0x4d4723..0x4d4779).
func _scan(p: Dictionary) -> void:
	if not _available(p) or combat == null or not combat.scan_due(p):
		return
	if sermon_command(p) and bool(p.get("preach_hit", false)):
		return
	# Armageddon: the enemy scan is off for everyone (armageddon.md §5.1); the
	# charged fight through their guard order, whose pick is the preacher's own
	# (FUN_0051ce50, anyone in the square — combat.md §21.8).
	if combat.arma_on() and combat.arma.scan_off:
		return
	# FUN_0051ff60: m = 1, or under an executing command without rec[1] & 0x20
	# that command type's engage byte — 1 for 0x11 (commands.json), 2 for a
	# move (ours: `ordered`).
	var mode := 2 if bool(p.get("ordered", false)) \
		and PersonCommands.head(p).get("type", -1) != PersonCommands.CMD_PREACH else 1
	var r: int = combat.scan_radius(p, mode)
	if r <= 0:
		return
	var me: Dictionary = combat.view_person(p)
	var sc = combat.live_scene(p)
	var d := scan_core(me, r, engine_sermon_running(p), bool(p.get("preach_hit", false)), sc,
		func(lv: Dictionary) -> Variant:
			var pr = lv["ref"].get("preacher")
			if pr == null or bool(pr.get("dead", false)):
				return null
			return combat.view_person(pr))
	match int(d["mint"]):
		0x15:
			# Command 0x15 {point, r, r}, flags 0x20, in the SPECIAL slot. Its
			# first pick (FUN_0051a2a0 sub-state 0) is FUN_0051c3c0 -> the
			# preacher's picker FUN_0051ce50 over that square (combat.md §14):
			# the NEAREST enemy preacher or shaman, the first of a tie, anyone
			# not already in a fight. An empty square falls back to his own
			# (0x51a685: own half-cell, his scan radius under the 0x15, i.e.
			# mode 1, rounded down to even) and then the command ends with
			# nothing done.
			var pick := TargetPick.preacher_pick(me, int(d["hx"]), int(d["hy"]),
				int(d["r"]), int(d["r"]), sc)
			if int(pick["kind"]) == 0:
				var own_r: int = combat.scan_radius(p, 1) & ~1
				pick = TargetPick.preacher_pick(me, (int(me["x"]) >> 8) & 0xfe,
					(int(me["y"]) >> 8) & 0xfe, own_r, own_r, sc)
			if int(pick["kind"]) == 0:
				return
			var foe: Dictionary = pick["view"]["ref"]
			# The special slot's command replaces the sermon in hand.
			end_sermon(p)
			# The hit sets the re-think bit (0x51e93f); state 10's entry
			# then runs FUN_0043d510, which keeps an indoor man in for an
			# 0x15 only when he is a firewarrior on a tower: the preacher
			# COMES DOWN (FUN_00409ed0 -> FUN_00407490) to fight.
			if on_tower(p) and not TowerOccupant.stays_inside(int(p["subtype"]),
					TowerOccupant.CMD_ATTACK, true):
				combat.leave_building(p, int(p["tower"]))
			p["attack"] = foe
			events.append({"kind": "attack", "person": p, "target": foe,
				"res": int(d["res"])})
		0x20:
			_start(p)


# FUN_0051e7b0's decision, pure. `r` is FUN_0051ff60's radius, `preaching`
# FUN_004df140 (a sermon command current AND its sub-state past 1 AND standing
# still), `hit` the last sweep's `+0x76 & 0x40`; `preacher_of(listener view)`
# is `things[listener +0x89]` when it is live, else null. Returns {res (the
# routine's own answer: 0, 2 or 5), mint (0, 0x15 or 0x20), hx, hy (the 0x15's
# point, half-cell bytes), r (the 0x15's radii, r rounded down to even)}.
static func scan_core(me: Dictionary, r: int, preaching: bool, hit: bool,
		sc: TargetPick.Scene, preacher_of: Callable) -> Dictionary:
	var out := {"res": 0, "mint": 0, "hx": 0, "hy": 0, "r": 0}
	if r <= 0:
		return out
	var r2 := (r / 2) * 2                     # `cdq ; sub ; sar 1 ; add` (r > 0)
	var hx := (int(me["x"]) >> 8) & 0xfe
	var hy := (int(me["y"]) >> 8) & 0xfe
	var is_pr := int(me["sub"]) == Person.M_PERSON_RELIGIOUS
	var convert := is_pr and not preaching              # [esp+0xe]
	var look := is_pr and preaching and not hit         # [esp+0xf]
	var s := TargetPick.preacher_search(me, hx, hy, r2, r2, look, false, sc)
	var res := int(s["res"])
	var found = null
	if res == 0:
		if convert:
			found = TargetPick.preacher_search(me, hx, hy, 2, 2, false, true, sc)["found"]
		if found == null and s["listener"] != null:
			var pr = preacher_of.call(s["listener"])
			if pr != null:
				res = 5
				hx = (int(pr["x"]) >> 8) & 0xfe
				hy = (int(pr["y"]) >> 8) & 0xfe
	out["res"] = res
	if found != null:
		out["mint"] = 0x20
	elif res != 0:
		out["mint"] = 0x15
		out["hx"] = hx
		out["hy"] = hy
		out["r"] = r2
	return out


# The gate's and FUN_004df0e0's half: the CURRENT command is a sermon (0x11,
# 0x1f or 0x20), walking or preaching.
func sermon_command(p: Dictionary) -> bool:
	return int(p.get("preach", 0)) != 0 \
		or PersonCommands.head(p).get("type", -1) == PersonCommands.CMD_PREACH


# FUN_004df140: a sermon command current, its sub-state past 1 (the book-out
# or the sermon itself) and the speed `+0x5f` zero. Ours: a sermon running
# (the tower preacher's sub-state 1, SUB_WALK, is not one).
func engine_sermon_running(p: Dictionary) -> bool:
	return int(p.get("preach", 0)) > SUB_WALK


# COMMAND 0x1f's START for the guard-tower preacher (FUN_00432df0, type 0x1f
# -> 0x433246; DECODED 2026-11-27, guard-tower.md 5.3): when FUN_0040a3f0(p, 0)
# finds a building on his cell, its FRONT point FUN_00404420 becomes his
# position - x, y the point, z his own `+0x41` (FUN_004ee580's relink while he
# is on the map, `+0x0e & 2`) - and `+0x43..+0x47` are zeroed. The generic tail
# aims his walk (FUN_004e9d80) at the command point, the same front point, and
# the start clears `+0x76 & 0x40` (0x432e15). The handler enters at sub-state 1
# (a compare of +0xa7 with 0x20 at 0x43a4ea: only 0x20 starts at 5).
func _tower_start(p: Dictionary) -> void:
	var fp := _at(p)
	if combat != null and combat.buildings != null:
		var b = combat.buildings.get_building(int(p["tower"]))
		if b != null and int(b.get("gx", -1)) >= 0:
			fp = combat.buildings.shape_corner_units(b)
	p["px"] = fp.x
	p["py"] = fp.y
	if people != null:
		people.move_to(p, (fp.x >> 9) & 127, (fp.y >> 9) & 127)
	else:
		p["gx"] = (fp.x >> 9) & 127
		p["gy"] = (fp.y >> 9) & 127
	p["preach"] = SUB_WALK
	p["preach_cmd"] = SERMON_TOWER
	p["preach_hit"] = false
	p["pdest"] = fp                       # +0x4f, the command point
	p["tower_dest"] = fp                  # the command's own point (c[+6])


# FUN_0043a4d0 sub-state 1 for the frozen tower preacher (0x43a5b7..0x43a5f7):
# on an even turn, within 0xc of `+0x4f` on both axes and FUN_0043a310
# accepting it, the book-out (sub-state 2). The every-4th-turn near test and a
# failed arrival both re-aim `+0x4f` at FUN_0043a3a0's first fit spot round
# the command point; he is frozen, so a spot elsewhere is never reached.
func _tower_sub1(p: Dictionary) -> void:
	var ph := int(p.get("phase", 0))
	if (ph & 1) != 0:
		return
	var cmd_pt: Vector2i = p.get("tower_dest", _at(p))
	var g4f: Vector2i = p.get("pdest", cmd_pt)
	var me := _at(p)
	var ax := absi(PersonCommands._s16(g4f.x - me.x))
	var ay := absi(PersonCommands._s16(g4f.y - me.y))
	var bad := false
	if (ph & 3) == 0 and ax < SPOT_NEAR and ay < SPOT_NEAR \
			and not spot_ok(p, g4f.x, g4f.y, false):
		bad = true
	if not bad and ax < SPOT_ARRIVE and ay < SPOT_ARRIVE:
		if spot_ok(p, g4f.x, g4f.y, false):
			_begin(p, g4f, null, SERMON_TOWER)
			return
		bad = true
	if bad:
		p["pdest"] = cmd_pt
		var pt: Vector2i = find_spot(p, cmd_pt)
		if pt.x >= 0:
			p["pdest"] = pt


# The scan's command 0x20 (FUN_0043a4d0 sub-state 5, 0x43aaf9): is his own spot
# fit - FUN_0043a310 with the one-per-cell test OFF? Yes: straight to the sermon.
# No: sub-state 1, a command 0x11 at the spot he stands on, which walks him to
# the first fit cell. A guard tower's preacher never gets here (state 21 mints
# command 0x1f, whose point is the tower).
#
# The 0x20 goes into the SPECIAL slot (FUN_00436d00(p, cmd, -1)), which runs
# INSTEAD of the queue's head. The scan only mints it for a preacher who is not
# preaching, so the head can be a command 0x11 still walking to its place: that
# command waits underneath and, when the special one ends, becomes current again
# from its start (DECODED: the special's end runs FUN_004366b0, whose command
# START 0x432df0 at 0x43677b re-runs its entry; PersonCommands.turn). Ours puts the
# 0x20 at the FRONT of the queue (`special`), which runs first and lets the 0x11
# resume after it. A head that is itself the scan's 0x20 still walking is
# REPLACED (the new record overwrites the special slot).
func _start(p: Dictionary) -> void:
	if not on_tower(p) and people != null:
		var here := _at(p)
		var q: Array = p.get("cmds", [])
		var under := false
		if not q.is_empty() and int(q[0].get("type", -1)) == PersonCommands.CMD_PREACH:
			if int(q[0].get("sermon", PersonCommands.CMD_PREACH)) == SERMON_SCAN:
				q.pop_front()
			else:
				q[0]["entry"] = true
				q[0]["age"] = 0
				q[0]["sub"] = 0
				under = true
		if not spot_ok(p, here.x, here.y, true):
			# Still command 0x20, in its sub-state 1: the walk is ours, the
			# command type (and so the lonely end) stays the scan's.
			if person_cmds != null:
				var c := PersonCommands.new_command(PersonCommands.CMD_PREACH,
					{"x": here.x, "y": here.y, "sermon": SERMON_SCAN, "special": true})
				if not q.is_empty():
					q.insert(0, c)               # the special slot runs first
				else:
					person_cmds.push(p, c)
			return
		if under:
			# Straight to the sermon, held by a front record in sub-state 2 so
			# the 0x11 underneath waits for it (PersonCommands._preach).
			var held := PersonCommands.new_command(PersonCommands.CMD_PREACH,
				{"x": here.x, "y": here.y, "sermon": SERMON_SCAN, "special": true})
			held["entry"] = false
			held["sub"] = 2
			held["dest"] = here
			held["age"] = 1
			q.insert(0, held)
	_begin(p, Vector2i(-1, -1), null, SERMON_TOWER if on_tower(p) else SERMON_SCAN)


# Sub-state 2's entry: the book-out, and the sermon begins. `dest` is his
# `+0x4f` - the point the one-per-cell test of every OTHER preacher reads.
func _begin(p: Dictionary, dest := Vector2i(-1, -1), out = null, kind := SERMON_SCAN) -> void:
	var sink: Array = events if out == null else out
	p["pdest"] = dest if dest.x >= 0 else _at(p)
	p["preach"] = 2
	p["preach_cmd"] = kind               # `+0xa7`
	p["preach_hit"] = false              # +0x76 & 0x40, cleared at 0x432e15
	p["preach_t"] = _book_out_len
	p["sermon"] = 0
	p["fanim"] = "book_out"
	_reset_body(p)
	sink.append({"kind": "preach", "person": p})


# Command 0x11 reaching sub-state 2 (PersonCommands._preach). It runs outside the
# Combat-driven turn that clears `events`, so its event waits in `_carry` and
# `turn()` hands it over with the rest.
var _carry: Array = []


func begin_sermon(p: Dictionary, dest: Vector2i, kind := SERMON_ORDER) -> void:
	_begin(p, dest, _carry, kind)


# A new command replaces the sermon in hand (its `preach_end` waits in `_carry`).
func end_sermon(p: Dictionary) -> void:
	if int(p.get("preach", 0)) == 0:
		return
	var keep := events
	events = _carry
	_stop(p)
	events = keep


# The sermon-body state a command start clears: no gesture (`+0xb2 & 1`), the
# congregation bit clear (`+0xb2 &= 0xfd`, 0x43a4fb), the sway layer at mode 0
# with its init flag (`+0xa8 = 0`, `+0x76 |= 0x10`, 0x43a7e2/0x43a7e9).
func _reset_body(p: Dictionary) -> void:
	p["g_anim"] = 0
	p["g_cnt"] = 0
	p["g_frame"] = 0
	p["face_listener"] = false
	p["lmode"] = 0
	p["lnew"] = true
	p["ltimer"] = 0
	p["want_face"] = -1


func _stop(p: Dictionary) -> void:
	p["preach"] = 0
	p["preach_hit"] = false
	p["fanim"] = ""
	_reset_body(p)
	events.append({"kind": "preach_end", "person": p})


# FUN_0043a4d0 sub-states 2 and 3, and FUN_0043abf0 every other turn.
func _preach_turn(p: Dictionary) -> void:
	if int(p.get("fight", 0)) != 0 or int(p["state"]) == Person.STATE_DEATH \
			or int(p["state"]) == Person.STATE_SINK:
		_stop(p)
		return
	# The physics (FUN_004e6d00) runs before the state handler: it takes last
	# turn's steer (`+0x57`, flags 0x80|0x1000) into the facing. SNAPS — the
	# command start set `+0x0c & 0x200000`, which routes to 0x4e6f8e. A
	# guard-tower preacher is frozen (`+0x0c & 0x4000`, 0x4e6d14) and never
	# turns. With 0x200000 clear the turn would be rate-limited to the class
	# record's word (0x100 for the preacher, 0x5a7b90 + 26*15), but nothing
	# clears it while the sermon runs (DECODED 2026-10-24): the handler's own
	# +0x0c stores (0x43a4d0..0x43abf0) only OR 0x80 / 0x1000 / 0x40000000 or
	# AND 0xbfffffff, FUN_004ea460 does not touch +0x0c, and the only other
	# clears are a state entry (FUN_004d2740 `and 0xfcdefddd`, 0x4d27eb, which
	# ends the command) and three non-preacher sites (0x43c0f8, 0x4d7e7d,
	# 0x4d8acd). So the snap is the only case.
	if int(p.get("want_face", -1)) >= 0:
		if not on_tower(p):
			p["facing"] = int(p["want_face"])
		p["want_face"] = -1
	if int(p["preach"]) == SUB_WALK:
		_tower_sub1(p)
		return
	if int(p["preach"]) == SUB_RESTART:
		# 0x43aa7c: a later live command behind this one ends the sermon (the
		# handler returns "finished"); with none he takes the book out again.
		if later_command(p):
			_stop(p)
		else:
			_rebook(p)
		return
	if int(p["preach"]) == 2:
		p["preach_t"] = int(p["preach_t"]) - 1
		if int(p["preach_t"]) <= 0:
			p["preach"] = 3
			p["fanim"] = "preach"
		# The sweep runs from sub-state 2 as well (`[esp+0x11]` is set at
		# 0x43a718 for both), so listeners are caught during the book-out; the
		# lonely test reads `+0x70`, which here is the book-out countdown.
		if (int(p["phase"]) & 1) == 0:
			_lonely_check(p, _sweep_tail(p), int(p["preach_t"]))
		return
	p["sermon"] = int(p["sermon"]) + 1
	if int(p["sermon"]) >= SERMON_TURNS:
		# 0x43a7fb -> 0x43aa63: sub-state 4 next turn; this turn skips the
		# body but still sweeps (`[esp+0x11]` was set at 0x43a799).
		p["preach"] = SUB_RESTART
		if (int(p["phase"]) & 1) == 0:
			_lonely_check(p, _sweep_tail(p), int(p["sermon"]))
		return
	_gesture(p)
	_sway(p)
	if (int(p["phase"]) & 1) != 0:
		return
	_lonely_check(p, _sweep_tail(p), int(p["sermon"]))


# 0x43ab9f..0x43abc3: `+0xa7 == 0x20` (the scan's command), `+0x70 > 0x20` and
# this sweep caught nobody (`+0x76 & 0x40` clear) -> the sermon is over.
static func lonely_end(kind: int, counter: int, caught: int) -> bool:
	return kind == SERMON_SCAN and counter > LONELY_TURNS and caught == 0


func _lonely_check(p: Dictionary, caught: int, counter: int) -> void:
	if lonely_end(int(p.get("preach_cmd", SERMON_SCAN)), counter, caught):
		_stop(p)


# 0x43aa87..0x43aac0: any non-empty slot AFTER the current one (`+0xa6 + 1`
# .. 7) whose done bit is clear. Ours: a sermon under command 0x11 is the
# queue's head, so a later command is a second entry; the scan's and the
# tower's sermons hold no queue entry here, so any entry is a later one.
func later_command(p: Dictionary) -> bool:
	var q: Array = p.get("cmds", [])
	var own := 1 if not q.is_empty() \
		and int(q[0].get("type", -1)) == PersonCommands.CMD_PREACH else 0
	# A front record standing for the SPECIAL slot (`special`, _start): the
	# entry behind it is the queue's current slot `+0xa6`, not a later one.
	if own == 1 and bool(q[0].get("special", false)) and q.size() > 1:
		own = 2
	return q.size() > own


# Sub-state 4 -> 2 (0x43aae3): the book-out again, the sermon counter afresh.
# `+0x76 & 0x40` is NOT cleared - only a command start clears it (0x432e15).
func _rebook(p: Dictionary) -> void:
	p["preach"] = 2
	p["preach_t"] = _book_out_len
	p["sermon"] = 0
	p["fanim"] = "book_out"
	_reset_body(p)


# 0x43ab2b..0x43ab9f: the sweep, the "caught someone" flag, and the turn to
# face the first listener when there are few enough of them.
func _sweep_tail(p: Dictionary) -> int:
	var n := _sweep(p)
	# +0x76 & 0x40 — set when FUN_0043abf0 catches anyone, cleared when it
	# catches nobody (0x43ab5f / 0x43ab9a). The mana loop pays a preaching
	# preacher the busy rate only while it is set (Mana.engine_busy).
	p["preach_hit"] = n != 0
	# 0x43ab62: whenever the sweep caught anyone, FUN_004da170(self) — an
	# INVISIBLE preacher is seen (sound 0x35, the bit cleared, Person.reveal).
	if n != 0 and Person.reveal(p):
		events.append({"kind": "reveal", "person": p, "event": SOUND_INVIS_OFF})
	p["face_listener"] = faces_listener(n)
	if n != 0 and bool(p["face_listener"]) and _first != null:
		# 0x43ab6a: steer to the bearing FUN_0043abf0 wrote to its out
		# parameter — FUN_00586074(dx, -dy) to the first listener it met.
		var a := _pos(p)
		var b := _pos(_first)
		p["want_face"] = EnginePhysics.bearing(
			EnginePhysics.s16(b.x - a.x), EnginePhysics.s16(b.y - a.y))
	return n


static func _pos(q: Dictionary) -> Vector2i:
	return Vector2i(int(q.get("px", int(q["gx"]) * 512 + 256)),
		int(q.get("py", int(q["gy"]) * 512 + 256)))


# 0x43a801..0x43a8e4 — the gesture. Its roll comes from the visual stream.
func _gesture(p: Dictionary) -> void:
	if int(p["g_anim"]) == 0:
		if (int(p["phase"]) & GESTURE_PERIOD_MASK) != 0:
			return
		_vseed = lcg_next(_vseed)
		var aid := gesture_anim(_vseed)
		if aid == 0:
			return
		p["g_anim"] = aid
		p["g_frame"] = 0                  # `+0x39 = 0`
		p["g_cnt"] = 1                    # `+0x37 = 1`
		p["fanim"] = "preach_one" if aid == ANIM_GESTURE_ONE else "preach_two"
		if bool(p.get("preach_hit", false)):
			# 0x43a881: a test of +0x76 against 0x40, then FUN_0048a050(self, ev, 0).
			events.append({"kind": "voice", "person": p,
				"event": voice_event(int(p["owner"]), local_owner)})
		return
	var sh: Vector2i = _shape.get(int(p["g_anim"]), Vector2i(10, 0))
	if gesture_done(int(p["g_cnt"]), int(p["g_frame"]), sh.x):
		p["g_anim"] = 0
		p["fanim"] = "preach"             # FUN_004d4040(self, 0x61)


# THE ANIMATION PASS runs once per DRAWN frame, after that frame's turns
# (0x4a4c9a), so a think always sees what the previous pass left - but a
# PERSON is stepped only on a pass whose iteration ran a game turn (the
# stepper's `+0x18 == [0x897981]` gate; decodes/pray_pose_clock.md, which
# corrects frame_clock.md §4's "0.25 s = ~3 turns"). So a 10-frame step-0
# gesture lasts 10 TURNS. Main calls `draw_step(DrawClock.person_steps)` (0 or
# 1 per Godot frame); `_anim_tick` only runs a gesture in flight (0x61 loops
# and nothing reads its frame).
func draw_step(n := 1) -> void:
	if people == null:
		return
	for _i in range(n):
		for p in people.list:
			if int(p.get("g_anim", 0)) != 0:
				_anim_tick(p)


func _anim_tick(p: Dictionary) -> void:
	if int(p["g_anim"]) == 0:
		return
	var sh: Vector2i = _shape.get(int(p["g_anim"]), Vector2i(10, 0))
	var r := anim_pass(int(p["g_cnt"]), int(p["g_frame"]), sh.y, sh.x)
	p["g_cnt"] = r.x
	p["g_frame"] = r.y


# 0x43a8e7..0x43aa63 — the +0xa8 layer, skipped while `+0xb2 & 2`.
# (Think-before-animation is SETTLED: frame_clock.md §3.)
func _sway(p: Dictionary) -> void:
	if bool(p["face_listener"]):
		return
	var phase := int(p["phase"])
	match int(p["lmode"]):
		0:
			if (phase & 0xf) != 0:
				return
			var m := sway_mode(people.rand())
			if m != 0:
				p["lmode"] = m
				p["lnew"] = true
		1:
			if bool(p["lnew"]):
				p["ltimer"] = SWAY_TURNS
				p["lnew"] = false
			p["ltimer"] = int(p["ltimer"]) - 1
			if int(p["ltimer"]) <= 0:
				p["lmode"] = 0
				p["lnew"] = true
			elif (phase & 7) == 0:
				p["want_face"] = sway_face(int(p.get("facing", 0)))
		2:
			p["want_face"] = random_face(people.rand())
			p["lmode"] = 0
			p["lnew"] = true


# FUN_0043abf0 — returns how many are listening to him now.
func _sweep(p: Dictionary) -> int:
	_first = null
	var r := radius_for(p)
	var half := r / 2
	var cx := int(p["gx"])
	var cy := int(p["gy"])
	var n := 0
	for dy in range(-half, r - half):
		for dx in range(-half, r - half):
			for v in people.at_cell(cx + dx, cy + dy):
				if int(v["state"]) == STATE_LISTEN:
					if is_same(v.get("preacher"), p):
						if _first == null:
							_first = v
						n += 1
					continue
				if not can_convert(p, v):
					continue
				people.set_state(v, STATE_LISTEN)
				v["preacher"] = p
				v["attack"] = null
				_enter_listen(v)
				if int(v["owner"]) == 0:
					blue_preached = true
					blue_preached_bytes = half_cell_bytes(
						int(v.get("px", int(v["gx"]) * 512 + 256)),
						int(v.get("py", int(v["gy"]) * 512 + 256)))
					if on_blue_preached.is_valid():
						on_blue_preached.call(int(blue_preached_bytes[0]),
							int(blue_preached_bytes[1]))
				events.append({"kind": "listen", "person": v, "preacher": p})
				# 0x43adb7: FUN_00431ea0(preacher, his tribe, the listener's,
				# 2) for every one he takes — a preacher BATTLE ALERT, at the
				# preacher's own position (sim/Messages.gd battle_alert).
				events.append(Combat.battle_alert(
					int(p.get("px", int(p["gx"]) * 512 + 256)),
					int(p.get("py", int(p["gy"]) * 512 + 256)),
					int(p["owner"]), int(v["owner"]), Combat.SUB_PREACH))
				if _first == null:
					_first = v
				n += 1
	return n


# FUN_004d8300, state 23's enter: the frequency HALVED, plus jitter.
func _enter_listen(v: Dictionary) -> void:
	v["state_timer"] = _jitter(listen_first_timer(_freq, people != null and bool(people.tutorial)))
	# FUN_004d8300 plays no anim: he sits only at sub-state 3's roll.
	v["fanim"] = ""
	# The state's own sub-state starts at 0: choose a seat (state_sub is the
	# engine's `+0x2d`; `lseat` its `+0xa8`).
	v["lsub"] = 0
	v["lseat"] = -1
	v["lage"] = 0
	v.erase("seat_pt")


# FUN_004d83b0's sub-states 0 and 1 (the seat). Called from the places the
# engine reaches its sub-state switch (0x4d8867): every turn the timer has not
# run out, and a turn whose conversion roll missed.
func _seat_turn(v: Dictionary, p: Dictionary) -> void:
	if int(v.get("lsub", 2)) >= 2:
		_seat_rest(v, p)
		return
	match int(v.get("lsub", 2)):
		0:
			var at := _at(v)
			var pa := _at(p)
			var dx := fold_offset(at.x, pa.x)
			var dy := fold_offset(at.y, pa.y)
			var i := choose_seat(dx, dy,
				func(k: int) -> bool: return seat_free(p, k),
				func(k: int) -> bool: return _seat_standable(p, k))
			if i < 0:
				_sit_here(v)             # 0x4d893c: no seat, sub-state 2
				return
			var pt := seat_point(p, i)
			v["lseat"] = i
			v["ldest"] = pt
			v["lsub"] = 1
			v["lage"] = 0
			v["fanim"] = ""              # on his feet: walking to the seat
			_seat_walk(v, pt)
		1:
			v["lage"] = int(v.get("lage", 0)) + 1
			if (int(v["phase"]) & 1) != 0:
				return                   # 0x4d89a0: odd turns pass
			var dest: Vector2i = v["ldest"]
			var at := _at(v)
			var near := absi(_s16(dest.x - at.x)) < SEAT_ARRIVE \
				and absi(_s16(dest.y - at.y)) < SEAT_ARRIVE
			if not near:
				# The engine stays in sub-state 1 until the window is met (or
				# the sermon releases him): there is no give-up. The walk aims
				# at the seat's exact point, so it ends inside the window; one
				# that stopped short is started again.
				if int(v["lage"]) > 1 and not _is_walking(v):
					_seat_walk(v, dest)
				return
			var i := int(v["lseat"])
			if not seat_free(p, i):
				v["lsub"] = 0            # 0x4d8aba: taken meanwhile, choose again
				return
			# 0x4d89fd..0x4d8a4c: onto the seat's exact point, at ground height.
			v["seat_pt"] = dest
			var cx := (dest.x >> 9) & 127
			var cy := (dest.y >> 9) & 127
			if people != null:
				people.move_to(v, cx, cy)
			events.append({"kind": "seat_snap", "person": v, "x": dest.x, "y": dest.y})
			_sit_here(v)


# 0x4d8926: FUN_004e9d80 to the seat's point, so +0x4f IS that point and the
# sub-state's `|+0x4f - pos| < 0x70` (0x4d89b5) is measured against it. Main
# walks him there with that window as the walk's arrival box.
func _seat_walk(v: Dictionary, pt: Vector2i) -> void:
	events.append({"kind": "seat_walk", "person": v,
		"gx": (pt.x >> 9) & 127, "gy": (pt.y >> 9) & 127,
		"x": pt.x & 0xffff, "y": pt.y & 0xffff, "r": SEAT_ARRIVE})


# Sub-state 2: on his place (a seat, or where he stands with none). He does
# not sit yet - that is sub-state 3's roll.
func _sit_here(v: Dictionary) -> void:
	v["lsub"] = 2


# THE SEATED LISTENER — FUN_004d83b0 sub-states 2..5 (0x4d8ac8..0x4d8cba),
# DECODED 2026-10-24 (engine/unmapped/0x460000-0x4c0000.md 3.2):
#   2  +0x2d = 3, `+0x0c &= ~0x200000`, and the steer to face the preacher:
#      +0x57 = FUN_00586074(s16 dx, -s16 dy) with flags 0x80 | 0x1000.
#   3  on a turn with `+0x2e & 0xf == 0`, one game-RNG draw; EVEN -> 4: the
#      *_SIT anim (row 13, byte 0x5a6e3a + 2*subtype) from frame 0 with
#      `+0x37 = 1`, `+0xaa = (frames * (step + 1)) & 0xff`, one play.
#   4  `--+0xaa`; at <= 0 -> 5: the sit started again and FROZEN on its last
#      frame (`+0x35 |= 2`, `+0x39 = frames - 1`, 0x4d8c60..0x4d8c6e), and the
#      wood he carries (+0x78) dropped as piles of 100 at his feet, sound 0xb
#      each - FUN_004d58c0's loop inline (0x4d8c79..0x4d8cb6).
#   5  nothing: he sits until the sermon lets him go (the switch's default).
# (6, 0x4d8cc4, walks him to `+0x4f` and back to his default state, is
# UNREACHABLE: nothing stores 6 into a listener's +0x2d - DECODED, every
# writer of +0x2d listed in engine/unmapped/0x460000-0x4c0000.md 3.2 - so it
# is not built.) The turn to the
# preacher is rate-limited in the engine (0x200000 cleared); ours snaps.
var anim_pose: Callable = Callable()    # (p, hold_last: bool): Main restarts the bank
var drop_wood: Callable = Callable()    # (p): PersonCommands.drop_carried_here
const LISTEN_SIT_MASK := 0xf


func _seat_rest(v: Dictionary, p: Dictionary) -> void:
	match int(v.get("lsub", 2)):
		2:
			v["lsub"] = 3
			var a := _at(v)
			var b := _at(p)
			v["facing"] = EnginePhysics.bearing(_s16(b.x - a.x), _s16(b.y - a.y))
		3:
			if (int(v.get("phase", 0)) & LISTEN_SIT_MASK) != 0:
				return
			if (people.rand() & 1) != 0:
				return
			v["lsub"] = 4
			v["fanim"] = "sit"
			var aid := TowerOccupant.entry_anim(int(v.get("subtype", 0)))
			var n: int = combat.anim_id_len(aid) if combat != null and aid >= 0 else 1
			v["l_aa"] = n & 0xff
			if anim_pose.is_valid():
				anim_pose.call(v, false)
		4:
			var aa := (int(v.get("l_aa", 0)) - 1) & 0xff
			v["l_aa"] = aa
			if aa > 0 and aa < 0x80:             # a signed byte, `jg`
				return
			v["lsub"] = 5
			v["fanim"] = "sit"
			if anim_pose.is_valid():
				anim_pose.call(v, true)
			if int(v.get("carrying", 0)) > 0 and drop_wood.is_valid():
				drop_wood.call(v)
		_:
			pass


func _is_walking(v: Dictionary) -> bool:
	if walking.is_valid():
		return bool(walking.call(v))
	return bool(v.get("ordered", false))


func _jitter(t: int) -> int:
	if (t >> 3) == 0:
		return t                         # no draw at all (0x4d8325 `jz`)
	return jitter_core(t, int(people.rand()))


# `t += rand % (t >> 3) - (t >> 3) / 2`, stored as a 16-bit word (oracle
# listen_enter; the same arithmetic resets the timer at 0x4d880a).
static func jitter_core(t: int, r: int) -> int:
	var j := t >> 3
	if j == 0:
		return t
	var half: int = j / 2               # `cdq ; sub ; sar 1`
	var v := t + (r % j) - half
	return ((v & 0xffff) ^ 0x8000) - 0x8000


# FUN_004d8300: PREACHEE_CONV_FREQ halved (`sar 1`) unless the TUTORIAL bit
# `[0x89c668] & 4` is set (level 79), when the first look waits the full time.
static func listen_first_timer(freq: int, tutorial: bool) -> int:
	return freq if tutorial else freq >> 1


# FUN_004d83b0, the listening state.
func _listen_turn(v: Dictionary) -> void:
	var p = v.get("preacher")
	if p == null or bool(p.get("dead", false)) or not is_preaching(p):
		_release(v)
		return
	# GIVE_UP_AND_SULK (`+0x941 & 0x40`, 0x4d84a4/0x4d84f9/0x4d8535): a listener of
	# the sulking tribe is converted AT ONCE — the timer, the roll and the cap are
	# all bypassed.
	if sulking.is_valid() and bool(sulking.call(int(v.get("owner", -1)))):
		_convert(v, p)
		return
	var t := int(v["state_timer"])
	v["state_timer"] = t - 1
	if t >= 0:
		_seat_turn(v, p)                 # 0x4d84a2 -> 0x4d8867, the sub-state switch
		return
	# 0x4d84e5 — `rand % PREACHEE_CONV_CHANCE == 1`.
	if people.rand() % maxi(1, _chance) == 1:
		if people.count(int(p["owner"])) >= POP_CAP:
			return                       # 0x4d8528: the tribe is full
		_convert(v, p)
		return
	v["state_timer"] = _jitter(_freq)
	_seat_turn(v, p)                     # 0x4d880a, then the same switch


var sulking: Callable = Callable()      # (owner) -> bool, set by Main
var walking: Callable = Callable()      # (p) -> bool, Main: is his walk still going


func _release(v: Dictionary) -> void:
	v["preacher"] = null
	v["fanim"] = ""
	v.erase("seat_pt")
	people.set_state(v, Person.idle_state(int(v["subtype"])))
	events.append({"kind": "unlisten", "person": v})


func _convert(v: Dictionary, p: Dictionary) -> void:
	var n: Dictionary = people.spawn(int(v["subtype"]), int(p["owner"]),
		int(v["gx"]), int(v["gy"]))
	# 0x4d8755 — the new person is a CONVERT (+0x10 |= 0x40000): bored, he
	# walks home to a guard tower or the reincarnation site (sim/Idle.gd).
	n["flags2"] = int(n.get("flags2", 0)) | Person.FLAG2_CONVERT
	n["preached"] = true                # `+0x14 |= 0x1000000` (0x4d875f): MARVELLOUS_HOUSE_DEATH's mark
	if people.has_method("audit_add"):
		people.audit_add(int(p["owner"]), "preach")
	# 0x4d85bc..0x4d8626: the convert walks off to one of 64 points on a ring
	# of 0x500 round the PREACHER (FUN_0049bb20(0x500, 0x40, rand & 0x3f)),
	# the game RNG's first draw after the create; FUN_004e9d80 aims +0x4f at
	# it (0x4d8693). A point on a building footprint becomes that building's
	# door (0x4d8667..0x4d8685), which Main resolves (it knows the doors).
	var k := int(people.rand()) & 0x3f
	var off := seat_offset(CONVERT_WALK_R, 0x40, k)
	var pp := _pos(p)
	var wpt := Vector2i((pp.x + off.x) & 0xffff, (pp.y + off.y) & 0xffff)
	people.remove(v)
	events.append({"kind": "converted", "was": v, "person": n, "preacher": p})
	events.append({"kind": "walk", "person": n,
		"gx": (wpt.x >> 9) & 127, "gy": (wpt.y >> 9) & 127, "x": wpt.x, "y": wpt.y})
