# Combat — the enemy scan, the duel and the melee.
#
# The decode is in docs/engine/combat.md; this header only says what the code
# below does and where it departs. Every engine address is D3DPopTB.exe.
#
# THE SHAPE OF IT, which is not the obvious one:
#
#   * A fight is a THING with its own think, not a person state. A DUEL
#     (thing type 10 subtype 9, think FUN_00518630) is two people squaring up
#     and shoving; it deals NO damage. A MELEE (type 10 subtype 8, think
#     FUN_00518fb0) is up to six people round a centre; every point of melee
#     damage in the game is dealt by its exchange FUN_004a39c0. The engine
#     ticks all duels, then all melees, once per game turn (0x4ec7fe,
#     0x4ec877) — `turn()` does the same.
#   * Nobody decides to fight in a state handler. The person think epilogue
#     FUN_004d4690 runs an enemy SCAN on a per-type clock; a hit becomes an
#     attack command the person executes like any order. The attack
#     command's handler FUN_0051a2a0 walks him over and starts a duel with a
#     free enemy, or joins the enemy's melee if he is already in one.
#   * A duel turns into a melee the moment the attacker, having shoved his
#     man over once, closes on him again (FUN_0051de60).
#
# DEPARTURES, all of them ours and all of them named:
#
#   1. TARGET CHOICE is the engine's (2026-10-15): the scan's hit only says
#      "something is here", and the attack command RE-PICKS over the same
#      square through FUN_0051c4c0 — `pick_unit` below, firewarrior.md 5, held
#      to the exe by the `unit_pick` oracle. Added 2026-10-20 (combat.md
#      §15..§17): the plan arm FUN_004baab0 (a plan pick is sub-states 4/5,
#      sim/AttackStates.gd, combat.md §27.5), the
#      attack command's pick GATE FUN_00438af0 and click walk FUN_0051c110
#      (sim/AttackCommand.gd, both oracle-held), the every-4th-turn re-pick
#      over his own cell (0x51a801), the clicked attack's CHASE FUN_0051bf10
#      and the charge battle cry; the chase bit 0x10 the scan hit sets for a
#      scanner in a flag-8 state (`scan_cmd_flags`).
#   2. THE APPROACH is the engine's (2026-10-27, combat.md §26): the close-in
#      FUN_00439850 (AttackStates.close_in, oracle `c1_close_in`) on engine
#      points — routed to the target's POINT through FUN_004e9d80 (Main's
#      planned walk on the engine walker, `route_point` / `walk_pt`), re-routed
#      when he drifts 0xa8, arrived within 0x118 of the goal, and the duel
#      starts from where the two stand. Positions outside a fight are px/py
#      where a person has them, else the point he is drawn at (`close_pos`).
#      What stays ours is listed in §26.1: the walk ends itself at 0x118, a
#      same-cell re-route only re-points, and our combat pass runs before the
#      movers, so "arrived" comes a turn after the engine's.
#   3. KNOCKBACK (duel and melee sub-state 7) is the engine's: the impulse goes
#      to the thrown-person physics (EnginePhysics.thrown_turn), and the state
#      waits past its two-turn timer until he has control again (`_knock`).
#   4. RELOCATION is decoded (FUN_00519d10 / FUN_0051e4b0, `relocate` below,
#      held by the `melee_relocate` oracle); what remains ours is the
#      passability MASK it reads, which the engine keeps per half-cell and we
#      answer per cell (Phys.passable_at), and two cell bits we do not carry.
#   5. FUN_004d44e0, the scan's gate, is `scan_gate` (combat.md §22.3, oracle
#      `scan_gate`).
#
# The ATTACK ON A BUILDING (FUN_0051a2a0 sub-state 3) is sim/BuildingAttack.gd,
# started from the scan's building arm below (`search(.., flag_a)`); its pull
# ends in duel MODE 1, the door throw, which is here (`_door_throw`). A person
# inside a building whose scan hits comes out first (`leave_building`,
# FUN_0043d510). docs/engine/guard-tower.md §5.2, §6.
#
# What is NOT here: the firewarrior's own scan and his shooting (FUN_0051e9a0,
# FUN_0051d0b0 — sim/FireWarriors.gd) and the preacher's picker (FUN_0051ce50 —
# sim/Preaching.gd). Duel mode 2 (sub-states 1 and 2, combat.md 22.1) is here:
# `_duel_turn` and the "Duel mode 2" block below it.
# The "under attack" notification FUN_00431ea0 is raised as a `battle_alert`
# event from its two call sites here (the duel's create and the melee's), and
# Main hands it to sim/Messages.gd. The PREACHER's scan lives in
# sim/Preaching.gd and runs from this file's scan loop, in list order.

const Person = preload("res://sim/Person.gd")
const ThingOrder = preload("res://sim/ThingOrder.gd")
const SpellRange = preload("res://sim/SpellRange.gd")
const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const Idle = preload("res://sim/Idle.gd")
const TowerOccupant = preload("res://sim/TowerOccupant.gd")
const BuildingSmoke = preload("res://render/BuildingSmoke.gd")   # the tower markers (smoke.json)
const BuildingAttack = preload("res://sim/BuildingAttack.gd")
const TargetPick = preload("res://sim/TargetPick.gd")
const Spy = preload("res://sim/Spy.gd")
const AttackCommand = preload("res://sim/AttackCommand.gd")
const AttackStates = preload("res://sim/AttackStates.gd")
const PersonCommands = preload("res://sim/PersonCommands.gd")
const WalkCast = preload("res://sim/WalkCast.gd")
const PassThroughS = preload("res://sim/PassThrough.gd")
const BUILDING_UNDER_CONSTRUCTION := 1   # Buildings.STATE_UNDER_CONSTRUCTION

const STATE_MELEE := 0x19          # 25 — 0x51de22, 0x51dee2, 0x51df04
const STATE_DUEL := 0x1d           # 29 — 0x51e1dc, 0x51e1fe

const UNITS_PER_CELL := 512
const WORLD_UNITS := 128 * UNITS_PER_CELL

const MAX_SLOTS := 6               # the count 6 loaded at 0x519a85
const RING_RADIUS := 0xb4          # 180, FUN_0051e3d0
const SLOT_TOLERANCE := 12         # a compare with 0xc at 0x5191bc
const STRIKE_REACH_SQ := 0x1fa40   # 360², 0x519438
const DUEL_REACH := 0x13b          # 315, 0x518831 / 0x51884b
const DUEL_TIMEOUT := 0x28         # 40, 0x518732 / 0x5187f4
const DAMAGE_FLOOR := 0x20         # 32, 0x4a39eb
const RING_TURN_MASK := 0x1f       # 0x5190ad
const RING_TURN_MOD := 0x155       # 0x519110
const RING_TURN_MIN := 0x71        # 0x519116
const RING_START_MOD := 0x168      # 0x51df54 — 360, of a 2048 circle
const THROW_TURNS := 2             # 0x5189f1, 0x519826

# The angles a slot sits at, by participant count (FUN_0051e3d0). Five and six
# fall through to the default arm and stand AT the centre — the binary's, not
# a gap in the reading.
const SLOT_ANGLES := {
	2: [0],
	3: [0, 0x200],
	4: [0, 0x2aa, 0x555],
}

# The three blows and the two reactions, as rows of the (action, subtype)
# animation table at 0x5a6d52 (gamedata/animations.json "actions").
const ACTION_STAND := 0
# Row 3, *_PRAY (anim ids 32..37, `word[0x5a6d86 + 2*subtype]`) — the length a
# worshipper plays before pausing (docs/engine/decodes/worship.md §2.1).
const ACTION_PRAY := 3
const ACTION_RUN := 1
const ACTION_FIGHT := 8            # move 3 — `push 8` at 0x5194d5
const ACTION_FLINCH := 9           # the stagger, table 0x5a6df2 = row 9
const ACTION_PUSH := 10            # move 2 and the duel's shove — the value 0xa pushed
const ACTION_PUSHED := 11          # the duel's thrown man, 0x5a6e16 = row 11
const ACTION_KICK := 16            # move 4 — the value 0x10 pushed at 0x5194e2

# Base walking speed per subtype, world units per turn: the movement-class
# table 0x5a7b90 field +0x04 (docs/formats/person-states.md 5.4) AS PATCHED AT
# LOAD by constant.dat's P3CONST_*_SPEED through the binding table (17.6): the
# compiled bytes (brave 64, warrior 48, preacher 48, spy 64, super warrior 32,
# shaman 56) never run - the brave walks at 70 + rng % 17, not 64 + rng % 16.
# The wild man has no binding row and keeps 40. Main overrides these from
# constants.json where it has them; this table is the fallback.
const SPEED := {
	Person.M_PERSON_WILD: 40, Person.M_PERSON_BRAVE: 70,
	Person.M_PERSON_WARRIOR: 59, Person.M_PERSON_RELIGIOUS: 58,
	Person.M_PERSON_SPY: 66, Person.M_PERSON_SUPER_WARRIOR: 55,
	Person.M_PERSON_MEDICINE_MAN: 58,
}
# Field +0x06, the RUN speed (FUN_004d5010 at 0x4d5027, called by the duel's
# close-in 0x5187fa): `v + rng % max(v >> 2, 1)`, NOT doubled by Bloodlust.
# Unpatched (no binding row).
const RUN_SPEED := {
	Person.M_PERSON_WILD: 56, Person.M_PERSON_BRAVE: 110,
	Person.M_PERSON_WARRIOR: 110, Person.M_PERSON_RELIGIOUS: 110,
	Person.M_PERSON_SPY: 110, Person.M_PERSON_SUPER_WARRIOR: 64,
	Person.M_PERSON_MEDICINE_MAN: 100,
}

var people = null
var world = null
var constants = null
var buildings = null               # sim/Buildings.gd — the relocation's footprints and doors
var tornado = null                 # sim/Tornado.gd — the thrown-person flight (Tornado.launch)
var building_attack = null         # sim/BuildingAttack.gd — FUN_0051a2a0 sub-state 3
# sim/Armageddon.gd, or null. While its mode bit is set `[0x895da4] & 0x2000000`
# switches the enemy scan off (FUN_004d4690 @0x4d46d8: nobody starts a fight by
# himself — armageddon.md §5.1) and the fight rules change (§5.3).
var arma = null


func arma_on() -> bool:
	return arma != null and arma.active
var construction = null            # sim/Construction.gd — the PLANS a unit can see (cell & 0x400)
var owner_is_computer: Callable = Callable()   # (owner) -> bool, player[+0xc1f] == 1
var charge := AttackCommand.ChargeTable.new()  # the charge-cry table, 0xafc288
var plan_picks := 0                # plan picks handed to sub-state 4 (sim/AttackStates.gd)
var plans_deleted := 0             # plans stamped out after 18 turns (FUN_004b9190 mode 3)
var states = null                  # sim/AttackStates.gd — FUN_0051a2a0's sub-states 1..8
var _plan_cells: Dictionary = {}   # cell key -> plan, rebuilt once per turn
var _plan_cells_turn := -1
var _turn_no := 0
var _melee_cells: Dictionary = {}   # cell key -> [melee], the melees standing there (this turn)
var _melee_cells_turn := -1

# The ground FUN_00519d10 reads, each overridable so the `melee_relocate`
# oracle can hand it exactly the cell map it staged. Unset, they read the
# world and the buildings (see `_cls`, `_half_ok`, `_bld_at`, `_door`).
var ground_class: Callable = Callable()     # (cx, cy) -> terrain class nibble
var half_passable: Callable = Callable()    # (hx, hy) -> mask A bit
var building_at: Callable = Callable()      # (cx, cy) -> building id, or -1
var door_of: Callable = Callable()          # (id) -> door, engine units
var drawn_point: Callable = Callable()      # (p) -> Vector2i engine units where he is drawn, or null
var no_go: Callable = Callable()            # (cx, cy) -> cell flag 4 (NO_ENTRY); unset: world.no_entry_at
var vehicles = null                         # sim/Vehicles.gd — FUN_00465650 (available)
const WALK_ALT_DIFF2 := 384                 # [0x5aa450], constant.dat leaves it 384 (fallback;
                                            # the live value is World.walk_alt_diff2)

var duels: Array = []
var melees: Array = []
var events: Array = []
var _next_id := 1

# Per subtype: scan radii (+0x14, +0x15) and scan mask (+0x2b), out of the
# person type table, COMPILED values — no constant.dat binding touches them.
var _scan := {}
# Per subtype per action: animation length in game turns,
# `(selector.step + 1) * frames(bank, direction 0)`, FUN_00518fb0 0x519504.
var _anim_len := {}
var _bank := {}
var _rows: Array = []
var _banks_all: Array = []
var _sel_all: Dictionary = {}
var _anims: Dictionary = {}
var _bloodlust_x := 3
var _super_incr: Array = []            # ALT_BAND_n_SUPER_INCR, 8.8 as the loader stores it


func _init(people_ = null, world_ = null, constants_ = null) -> void:
	people = people_
	world = world_
	constants = constants_
	building_attack = BuildingAttack.new(self)
	states = AttackStates.new(self)
	_load_tables()
	if people != null and people.get("fight_motion") != null:
		people.fight_motion = Callable(self, "person_motion")


func _load_tables() -> void:
	var bt := _read_json("res://gamedata/building_types.json")
	for k in bt.get("persons", {}):
		var raw = bt["persons"][k].get("raw", null)
		var bytes := PackedByteArray()
		if typeof(raw) == TYPE_STRING:
			bytes = String(raw).hex_decode()
		elif typeof(raw) == TYPE_ARRAY:
			for v in raw:
				bytes.append(int(v))
		if bytes.size() >= 0x2c:
			_scan[int(k)] = {"r1": bytes[0x14], "r2": bytes[0x15],
				"mask": bytes[0x2b], "rank": bytes[0x13],
				"flags2c": bytes[0x2c] if bytes.size() > 0x2c else 0}
	var an := _read_json("res://gamedata/animations.json")
	var rows: Array = an.get("actions", {}).get("rows", [])
	var anims: Dictionary = an.get("anims", {})
	_rows = rows
	_anims = anims
	var banks: Array = an.get("banks", [])
	var sel: Dictionary = an.get("selectors", {})
	_banks_all = banks
	_sel_all = sel
	for action in [ACTION_STAND, ACTION_RUN, ACTION_FIGHT, ACTION_FLINCH,
			ACTION_PUSH, ACTION_PUSHED, ACTION_KICK, ACTION_PRAY]:
		if action >= rows.size():
			continue
		var row: Array = rows[action]
		# Columns are subtypes 1..8 (wild .. angel).
		for col in range(row.size()):
			var aid = row[col]
			if aid == null:
				continue
			var a = anims.get(str(int(aid)), null)
			if a == null:
				continue
			var bank := int(a["bank"])
			if bank < 0 or bank >= banks.size():
				continue
			var frames: int = (banks[bank][0]["frames"] as Array).size()
			var step := int(sel.get(str(int(a["selector"])), {}).get("step", 0))
			_anim_len[_akey(col + 1, action)] = (step + 1) * frames
			_bank[_akey(col + 1, action)] = bank
	if constants != null:
		_bloodlust_x = constants.geti("BLOODLUST_DAMAGE_X", 3)
		for b in range(8):
			# A flag-1 row: read the loader's stored (pct << 8) / 100.
			var aname := "ALT_BAND_%d_SUPER_INCR" % b
			_super_incr.append(constants.runtime(aname, (constants.geti(aname, 100) << 8) / 100))


func _read_json(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var d = JSON.parse_string(f.get_as_text())
	return d if typeof(d) == TYPE_DICTIONARY else {}


func _akey(subtype: int, action: int) -> int:
	return subtype * 64 + action


# The VSTART bank an action draws for a subtype — the same chain as anim_len.
func bank_for(subtype: int, action: int) -> int:
	return int(_bank.get(_akey(subtype, action), -1))


# Any action row, not just the fight ones — the soul's FALL/LAY/RISE.
func bank_for_row(subtype: int, row: int) -> int:
	if subtype < 1 or row < 0 or row >= _rows.size():
		return -1
	var r: Array = _rows[row]
	if subtype - 1 >= r.size() or r[subtype - 1] == null:
		return -1
	var a = _anims.get(str(int(r[subtype - 1])), null)
	return int(a["bank"]) if a != null else -1


# The bank a raw animation id plays (animations.json `anims`), or -1.
func bank_for_anim(aid: int) -> int:
	var a = _anims.get(str(aid), null)
	return int(a["bank"]) if a != null else -1


func anim_len(subtype: int, action: int) -> int:
	var k := _akey(subtype, action)
	if _anim_len.has(k):
		return int(_anim_len[k])
	# Any other row of the (action x subtype) table 0x5a6d50 is the same
	# frames * (step + 1) of its anim id - the shoot (row 15), the set-fire
	# (row 14), ... were all answering 1 before this. 1 when the cell is empty.
	if action >= 0 and action < _rows.size():
		var row: Array = _rows[action]
		var col := subtype - 1
		if col >= 0 and col < row.size() and row[col] != null:
			var n := anim_id_len(int(row[col]))
			if n > 0:
				_anim_len[k] = n
				return n
	return 1


# One play of a raw anim id in game turns — the same (step + 1) * frames the
# row table above is built with. 0 when the id is unknown.
func anim_id_len(aid: int) -> int:
	var a = _anims.get(str(aid), null)
	if a == null:
		return 0
	var bank := int(a["bank"])
	if bank < 0 or bank >= _banks_all.size():
		return 0
	var frames: int = (_banks_all[bank][0]["frames"] as Array).size()
	var step := int(_sel_all.get(str(int(a["selector"])), {}).get("step", 0))
	return (step + 1) * frames


func has_data() -> bool:
	return not _scan.is_empty() and not _anim_len.is_empty()


# =============================================================================
# POSITIONS — engine units, 512 to a cell, wrapping at 65536
# =============================================================================

static func cell_centre(c: int) -> int:
	return PopWorld.wrapc(c) * UNITS_PER_CELL + UNITS_PER_CELL / 2


# The engine's signed 16-bit delta: a compare with 0x8000 and, when not below, a subtract of 0x10000.
static func wrap_d(a: int, b: int) -> int:
	var d := (b - a) & 0xffff
	return d - 0x10000 if d >= 0x8000 else d


# The engine's UNFOLDED window on one axis, `movsx ; movsx ; sub ; cdq ; xor ;
# sub`: |s16 b - s16 a| of the FILE-frame words (EnginePhysics.fx / fy,
# docs/engine/recentre.md). A pair straddling the file's 0x8000 line is
# ~0x10000 apart here and never meets, exactly as in the engine; with the
# origin unset (every oracle fixture) this is the raw signed-word compare.
# The fight windows: the duel's reach 0x518822, the melee slot 0x5191a9,
# FUN_00438f20's door box 0x438ff4, FUN_00439030's straight test 0x43908a and
# arrival 0x43915e, FUN_00439480's arrival 0x4394a7.
static func ux(a: int, b: int) -> int:
	return absi(Phys.fx(b) - Phys.fx(a))


static func uy(a: int, b: int) -> int:
	return absi(Phys.fy(b) - Phys.fy(a))


static func bearing(dx: int, dy: int) -> int:
	# FUN_00586074 with every caller's (dx, -dy) — the convention is DECODED
	# (docs/engine/spell-shot.md; EnginePhysics.bearing, held to the oracle):
	# the angle `a` such that x += sin a, y += cos a, in 2048ths.
	return Phys.bearing(dx, dy)


# FUN_004e6a70(&pt, angle, dist)'s step, the engine's own: `(SIN16[a] * d) sar
# 16` on x and `(COS16[a] * d) sar 16` on y (tables 0x5ddde8 / 0x5de5e8,
# 0x4e6a87..0x4e6ab1) — truncated table, FLOORED product. It was float
# sin/cos ROUNDED, which put a melee's ring slots (FUN_0051e3d0 calls exactly
# this) a unit off the engine's often enough for the whole-fight oracle to
# see a walker's heading differ by one (combat.md §29).
static func offset(angle: int, dist: int) -> Vector2i:
	var a := angle & 0x7ff
	return Vector2i((Phys.sin16(a) * dist) >> 16, (Phys.cos16(a) * dist) >> 16)


func _ensure_pos(p: Dictionary) -> void:
	if p.has("px") and stale_pos(p):
		p.erase("px")
		p.erase("py")
	if not p.has("px"):
		# A cell walker has no engine point (departure 2): give him the one
		# he is DRAWN at, so a fight or a positional walk starts where the eye
		# last saw him. The cell centre made him jump up to a cell the frame
		# his walk was cut — beside a hut, across its wall (2026-10-25).
		if drawn_point.is_valid():
			var d = drawn_point.call(p)
			if d is Vector2i:
				_set_pos(p, (d as Vector2i).x, (d as Vector2i).y)
				return
		p["px"] = cell_centre(int(p["gx"]))
		p["py"] = cell_centre(int(p["gy"]))


# OURS (departure 2's seam): an engine point whose cell is not the person's
# grid cell is LEFT OVER - `_set_pos` always writes the two together, so a
# mismatch means a cell walker moved him (or a walk ended on his own cell, which
# takes no step and so never erased it) after a fight or a pose set the point.
# Read as his position, it froze a melee joiner for good (play-test 2026-11-15,
# level 7): the arm's spot test measured from the stale point, said "not there",
# and steered him every turn to the cell he already stood on - an order the cell
# walker finishes at once without moving - until the 0x40-turn give-up dropped
# him, the scan re-joined him and it began again. An engine walker (`ew`) owns
# its point and moves its cell after it, so it is left alone.
static func stale_pos(p: Dictionary) -> bool:
	if not p.has("px") or not p.has("py") or bool(p.get("ew", false)):
		return false
	return ((int(p["px"]) >> 9) & 127) != (int(p.get("gx", -1)) & 127) \
		or ((int(p["py"]) >> 9) & 127) != (int(p.get("gy", -1)) & 127)


func _set_pos(p: Dictionary, x: int, y: int) -> void:
	p["px"] = x & 0xffff
	p["py"] = y & 0xffff
	var gx := (int(p["px"]) / UNITS_PER_CELL) & 127
	var gy := (int(p["py"]) / UNITS_PER_CELL) & 127
	if people != null:
		people.move_to(p, gx, gy)
	else:
		p["gx"] = gx
		p["gy"] = gy


func _step_toward(p: Dictionary, x: int, y: int, speed := -1) -> void:
	var dx := wrap_d(int(p["px"]), x)
	var dy := wrap_d(int(p["py"]), y)
	var sp: int = int(SPEED.get(int(p["subtype"]), 48))
	if speed >= 0:
		sp = speed                                 # an already-rolled +0x5f (the duel's run)
	elif (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		sp *= 2                                    # 0x4d4f40 tail
	var dist := sqrt(float(dx * dx + dy * dy))
	if dist <= float(sp):
		_set_pos(p, x, y)
	else:
		_set_pos(p, int(p["px"]) + int(round(dx * sp / dist)),
			int(p["py"]) + int(round(dy * sp / dist)))
	if dx != 0 or dy != 0:
		p["facing"] = bearing(dx, dy)


# --- A fighter's walk: the GENERIC MOVER, not a straight step -----------------
#
# The engine moves a fighter as it moves everyone: the person turn runs the
# mover FUN_004e6d00 (sim/PersonMover.gd, oracle mv_walk) BEFORE the state
# switch (0x4d32d6), and the fight's think only writes the steer point and the
# speed. So a walking fighter turns at 256 a turn, takes the slope impulse,
# is refused by the step test (water, a footprint, a cliff) and sidesteps, and
# the think tests its window on the position the mover has just made.
#   * the steer: FUN_004e9dd0 (route released, +0x4f = +0x53 = +0x57 = pt) or
#     FUN_004e9e50 (+0x57 = pt), both `+0x0c |= 0x1000 ; &= ~0x80` - point
#     mode, steer now. Neither touches the speed or the sidestep bits.
#   * the speed: FUN_004d4f40 (walk roll, People.roll_entry_speed), FUN_004d5010
#     (the duel's run, duel_run_speed); a stand (FUN_004d4ee0), the shove and
#     the work pose zero +0x5f. Until one of them runs, the speed stands - so
#     the turn after an arrival the mover still takes one step before the next
#     sub-state's entry stops him, exactly as in the engine.
# Ours runs the mover only for a fighter whose walk WE started (`fwalk`): our
# other systems keep `speed` in their own terms, and a stale one must not walk
# a man who never rolled a fighter's speed.
func steer_point(p: Dictionary, x: int, y: int) -> void:
	p["dest"] = Vector2i(x & 0xffff, y & 0xffff)
	if not p.has("flags"):
		p["flags"] = 0
	p["flags"] = (int(p["flags"]) | 0x1000) & ~0x80     # F_STEER, ~F_ANGLE
	p["fwalk"] = true
	p["fdest"] = p["dest"]
	p["fsteer"] = true
	p["fangle"] = false                                 # `and eax, ~0x80` (0x4e9e3f)


# The direct face the walk entries make (FUN_00438f20 / FUN_00439030 tails:
# the bearing of the s16-folded delta into +0x5d, +0x57 under angle mode, +0x26
# with the flip).
func face_point(p: Dictionary, x: int, y: int) -> void:
	p["facing"] = bearing(wrap_d(int(p["px"]), x), wrap_d(int(p["py"]), y)) & 0x7ff


# The pass-through bit 0x4 (`+0x10 & 0x10007`, sim/PassThrough.gd) with the
# building as `+0x89`: what FUN_00439030 sets at its head, and what Main's
# planner derives for a building attacker (_walker_pass_ctx). `fight` marks it
# as ours, so the hand-back drops only a context the fight wrote.
func fight_pass_ctx(p: Dictionary, bid: int) -> Dictionary:
	return {"bits": 0x4, "owner": int(p.get("owner", -1)), "has_job": true,
		"job_building": bid, "job_shell": -1, "target_building": -1, "fight": true}


func drop_fight_pass_ctx(p: Dictionary) -> void:
	if PassThroughS.is_fight_ctx(p.get("pass_ctx")):
		p.erase("pass_ctx")


# FUN_004d4ee0's half that matters here: `+0x5f = 0`.
func stand_still(p: Dictionary) -> void:
	p["speed"] = 0
	p["fspeed"] = 0
	p.erase("fwalk")


func walk_roll(p: Dictionary) -> void:
	if people != null and people.has_method("roll_entry_speed"):
		p["speed"] = int(people.roll_entry_speed(p))
		p["fspeed"] = int(p["speed"])


# The mover's turn for a walking fighter, at the top of his think. False when
# no mover is available (the bare tests): the caller steps straight instead.
# THE FIGHTER'S MOTION IN HIS OWN THINK. The engine has no fight-side mover:
# the person think FUN_004d32b0 runs the person physics FUN_004e6d00 at its top
# (0x4d32d6) — the walk toward whatever a fight entry steered him at, or the
# thrown flight a knock started — and the person thinks run in the MAIN PASS
# (turn step 8), after the duel and melee lists (steps 6-7,
# docs/engine/decodes/turn_order.md). So a fight think's steer or knock moves
# him the SAME turn, after every fight has thought: a shove's sub-6 entry sets
# +0x5f = 0 before his mover can carry him on the run speed of sub 5.
# People.turn calls this in each person's slot (`fight_motion`); it acts only
# under `fights_first`, the order Main runs (combat.md §29).
func person_motion(p: Dictionary) -> void:
	if not fights_first or int(p.get("fight", 0)) == 0 or bool(p.get("dead", false)):
		return
	if bool(p.get("fthrown", false)):
		_knock_turn(p)
		return
	mover_turn(p)


# THE ATTACK COMMAND IN HIS OWN THINK. The executor (state 10's handler,
# FUN_00432590 -> FUN_0051a2a0) runs in the person think AFTER the mover, so a
# 0x15 the scan queued last turn is picked, rolled and closed on in his own
# slot of the main pass, and every later turn's close-in measures where his
# mover has just put him. Main._person_think calls this after the walker's
# move and the person commands' step (fights_first only; the staged order
# keeps the passes in combat.turn()). combat.md §29.
func person_think_tail(p: Dictionary) -> void:
	if not fights_first or bool(p.get("dead", false)):
		return
	if p.has("handback_step"):
		p.erase("handback_step")
		_handback_step(p)
	if p.has("enter10_roll"):
		p.erase("enter10_roll")
		p["speed"] = int(people.roll_entry_speed(p))
		p["handback_step"] = true
		# His machine (a joiner's 0x15) is the executor's too: it runs on in
		# his NEXT think, not in this turn's pass (fix 28).
		if p.has("atk"):
			p["atk"]["think_turn"] = _turn_no
		# The fight state's handler entered 10 at the END of his think: the
		# 0x15's executor first runs in his NEXT think, so the re-pick
		# (`atk_re`, _approach_one) waits for it (fight_whole `braves_3v3`
		# turn 240: the exe's five draws end with this roll).
		p["atk_turn"] = _turn_no
		return
	if firewarriors != null and int(p["subtype"]) == Person.M_PERSON_SUPER_WARRIOR:
		if firewarriors.own_think(p):
			p["fw_turn"] = _turn_no
		return
	if p.has("scan_cmd"):
		var sc: Dictionary = p["scan_cmd"]
		p.erase("scan_cmd")
		# The queued 0x15 runs only if nothing has taken him since the scan.
		if int(p.get("fight", 0)) == 0 and p.get("attack") == null \
				and not p.has("atk") and not p.has("batk"):
			# Out of his idle state into 10 to run it: 10's enter FUN_00432260
			# rolls his walking speed for a person holding a command
			# (0x4322bc..0x432302, one draw, doubled under Bloodlust) before
			# the command starts - the first of the exe's three draws.
			p["speed"] = int(people.roll_entry_speed(p))
			# ...then his mover (0x4d32d6), on that roll: a standing man is
			# carried toward his state-19 target first (Idle.rethink_step).
			if people.get("idle") != null:
				people.idle.rethink_step(p, int(p["speed"]))
			_scan_take(p, sc["cmd"], int(sc["lodge"]))
	if p.has("atk") and p.get("attack") == null:
		# The scan-started attack machine's sub-states, in his own slot
		# (AttackStates.step_in_think; fix 27).
		states.step_in_think(p)
		return
	if p.get("attack") != null and int(p.get("fight", 0)) == 0:
		p["atk_turn"] = _turn_no
		_approach_one(p)
	elif p.has("atk_re") and int(p.get("fight", 0)) == 0 and not p.has("atk"):
		# The 0x15 he holds from the fight runs again in this think, from
		# sub-state 0 fresh (the executor, before IDLE): the re-pick
		# (fight_whole `braves_3v3` turn 241 joins the next melee).
		p["atk_turn"] = _turn_no
		_approach_one(p)
		# redo_pick built his machine (sub-state 0 fresh, no hold): the
		# executor runs it on in this same think (fix 27).
		if p.has("atk") and not bool(p["atk"].get("hold", false)):
			states.step_in_think(p)


# THE THINK AFTER THE HAND-BACK (combat.md §29.3 step 2): the person physics at
# the top of his think (0x4d32d6) carries him at the speed 10's enter rolled
# along the steer the fight left — the melee's heading mode (`+0x0c & 0x80`,
# +0x57 = his facing) — before the executor runs the 0x15 again (fight_whole
# `braves_3v3` turn 241, `brave_1v1` turn 321).
func _handback_step(p: Dictionary) -> void:
	if people == null or people.get("mover") == null or not p.has("px") \
			or int(p.get("fight", 0)) != 0 or bool(p.get("dead", false)) \
			or int(p.get("speed", 0)) <= 0:
		return
	var mv = people.mover
	mv.world = world
	mv.people = people
	if mv.buildings == null:
		mv.buildings = buildings
	if not p.has("phase"):
		p["phase"] = 0
	var f0 := int(p.get("flags", 0))
	p["flags"] = (f0 | 0x80) & ~(0x200 | 0x200000)          # F_ANGLE on; F_ARRIVE, F_SNAP off
	p["panic_dir"] = int(p.get("facing", 0)) & 0x7ff
	mv.physics(p)
	p["flags"] = int(p["flags"]) & ~0x80


# The staged order's mover call inside a fight think; under `fights_first` it
# only answers whether a mover exists (person_motion moves him later).
func _motion_here(p: Dictionary) -> bool:
	if fights_first:
		return people != null and people.get("mover") != null
	return mover_turn(p)


func mover_turn(p: Dictionary) -> bool:
	if people == null or people.get("mover") == null:
		return false
	var standing := not bool(p.get("fwalk", false))
	if standing and (not fights_first or int(p.get("fight", 0)) == 0):
		return true
	if not p.has("px") or (int(p.get("flags", 0)) & (0x80000 | 0x4000)) != 0:
		return true                                  # thrown / held: not ours to move
	var mv = people.mover
	mv.world = world
	mv.people = people
	if mv.buildings == null:
		mv.buildings = buildings
	if not p.has("phase"):
		p["phase"] = 0
	# The fight's own copies of +0x5f, the steer point and the steer bit: our
	# per-turn person handlers keep `speed`, `dest` and `flags` for their own
	# walks and rewrite them between two fight turns (a building attacker in
	# state 10 had both zeroed every turn), so the fight re-states what ITS
	# entries wrote before the mover reads them.
	# A STANDING fighter (no walk of ours: +0x5f is 0 since a stand, a shove
	# or a landing) still has his person physics run at the top of every
	# think (FUN_004e6d00 at 0x4d32d6): it moves nobody at speed 0, but its
	# steer step runs, and under the fight enters' SNAP (`+0x0c & 0x200000`)
	# his facing jumps to the steer heading +0x57 - a thrown duellist lands
	# facing the bearing his duel set (fight_whole `warrior_brave` turn 10).
	var keep_speed = p.get("speed", 0)
	p["speed"] = 0 if standing else int(p.get("fspeed", p.get("speed", 0)))
	if p.has("fdest"):
		p["dest"] = p["fdest"]
	var f := int(p.get("flags", 0)) & ~0x80
	if bool(p.get("fangle", false)):
		f |= 0x80                                    # steering by heading (+0x57)
	if bool(p.get("fsteer", false)):
		f |= 0x1000
	p["flags"] = f
	mv.physics(p)
	p["fsteer"] = (int(p["flags"]) & 0x1000) != 0
	if standing:
		p["speed"] = keep_speed
	return true


# The fight windows compare SIGNED words with no torus fold (`movsx ; sub ;
# cdq ; xor ; sub` at 0x518822, 0x5191a9, 0x43915e, 0x4394a7), so in the
# engine a pair straddling the file's 0x8000 line never "arrives". Ours do the
# same through ux / uy, which read the FILE-frame word (EnginePhysics.fx/fy),
# so the quirk sits on the engine's own line and not on our recentred one.
# Facings (the s16-folded delta into FUN_00586074) and the squared distances
# (FUN_00450450, which folds) stay folded: wrap_d.


func _face(p: Dictionary, q: Dictionary) -> void:
	p["facing"] = bearing(wrap_d(int(p["px"]), int(q["px"])),
		wrap_d(int(p["py"]), int(q["py"])))


# =============================================================================
# THE SCAN — FUN_004d4690 / FUN_0051ff60 / FUN_0051eab0
# =============================================================================

# FUN_0051ff60. `mode` is the current command's engage byte (0x5a7dc3 +
# 22*type): 1 with no command, and 2 for the plain move orders (types 3..9,
# whose handlers all walk) — a WALKING unit therefore only looks at its own
# cell, an idle one two cells round.
func scan_radius(p: Dictionary, mode := 1) -> int:
	var st := int(p["subtype"])
	var s = _scan.get(st, null)
	if s == null:
		return 0
	var r := 0
	match mode:
		1: r = int(s["r1"])
		2: r = int(s["r2"])
		3: r = int(s["r2"]) + 2
		_: return 0
	if st == Person.M_PERSON_SUPER_WARRIOR and r > 0:
		# 0x520090. z is the person's `+0x41`: the ground at his engine point
		# (the mover's tail writes it, FUN_0044e940; PersonMover sets `pz`),
		# plus the tower's height for a tower man — FireWarriors.person_z, the
		# same height the range test FUN_005200f0 reads. Without FireWarriors
		# (a bare test rig) the cell's corner altitude stands in.
		var z := 0
		if firewarriors != null:
			z = int(firewarriors.person_z(p))
		elif world != null:
			z = int(world.get_alt(int(p["gx"]), int(p["gy"])))
		var band := clampi(z >> 7, 0, 7)
		var pct_8_8: int = int(_super_incr[band]) if band < _super_incr.size() else 256
		# `imul ; cdq ; and edx,0xff ; add ; sar 8` — a signed divide.
		r = (pct_8_8 * r) >> 8
		# 0x5200cb: +4 if `FUN_0040a3f0(person, 4)` — he stands on a guard
		# tower, which only its occupant does (sim/TowerOccupant.gd).
		if int(p.get("tower", 0)) != 0:
			r += TowerOccupant.TOWER_SCAN_BONUS
		r |= 1
	return r


func scan_due(p: Dictionary) -> bool:
	var s = _scan.get(int(p["subtype"]), null)
	if s == null:
		return false
	return (int(p["phase"]) & int(s["mask"])) == 0


# Can `p` be fought by `me`? The person arm of FUN_0051eab0, 0x51eb84..
# 0x51ecc1, in its own order.
func is_target(me: Dictionary, p: Dictionary, occupant_ok := false) -> bool:
	if bool(p.get("dead", false)) or is_same(p, me):
		return false
	if not occupant_ok and (int(p.get("flags", 0)) & 0x800000) != 0:
		return false
	var f = fight_of(p)
	if f != null and String(f["kind"]) != "duel":
		return false              # in a melee: joined through it, not picked
	if int(p.get("held", 0)) != 0:
		return false
	var s := int(p["state"])
	if s == 0x17 or s == Person.STATE_DEATH or s == Person.STATE_AREA_DEATH \
			or s == Person.STATE_SINK or s == Person.STATE_SWAMPED:
		return false
	# State 0x27 (Armageddon's formation) carries the "cannot be picked" bit,
	# STATE_FLAGS1 & 4 (0x51ebf1): nobody standing in the arena can be attacked.
	if s == Person.STATE_ARMAGEDDON:
		return false
	if int(p["health"]) <= 0:
		return false
	var mo := int(me["owner"])
	var po := int(p["owner"])
	if mo == Person.OWNER_NONE or po == Person.OWNER_NONE or mo == po:
		return false
	if people != null and people.has_method("allied") and people.allied(mo, po):
		return false
	# The disguised spy and the tribe he passes for ignore each other both ways
	# (the is_enemy pair, spy.md 2; 0x51ec5c/0x51ec6e).
	if Spy.hidden_between(me, p):
		return false
	if (int(p.get("flags2", 0)) & Person.FLAG2_INVISIBLE) != 0:
		return false              # FUN_004de7b0's invisibility half
	# 0x51ec80..0x51ecba, read the right way round (an earlier pass had the
	# preacher arm inverted): a PREACHER may only fight preachers and shamans
	# — everyone else he converts (sim/Preaching.gd); a FIREWARRIOR fights
	# anyone (0x51ec9d: outside game mode `[0x89d17c] & 2` he jumps straight to
	# accept, and that arm comes BEFORE the angel's, so he may shoot angels —
	# the fireball's landing has an angel branch, 0x5146ea); the ANGEL may
	# fight anyone, and nobody else may fight the angel.
	var ms := int(me["subtype"])
	var ps := int(p["subtype"])
	if ms == Person.M_PERSON_RELIGIOUS:
		# Armageddon (`[0x89d17c] & 2`, 0x51ec80..0x51ecba and ten copies): a
		# preacher fights ANYONE — and converts no one (sim/Preaching.gd).
		if arma_on():
			return ps != Person.M_PERSON_ANGEL
		return ps == Person.M_PERSON_RELIGIOUS or ps == Person.M_PERSON_MEDICINE_MAN
	if ms == Person.M_PERSON_SUPER_WARRIOR:
		# ...and a firewarrior may not target a shaman (the paired test at
		# 0x4090cb and its copies, armageddon.md §5.3).
		if arma_on() and ps == Person.M_PERSON_MEDICINE_MAN:
			return false
		return true
	if ms == Person.M_PERSON_ANGEL:
		return true
	if ps == Person.M_PERSON_ANGEL:
		return false
	return true


# FUN_0051eab0. Row-major over the (2k+1)² block, k = (r/2), and the FIRST hit
# wins — no nearest. A hit is a person (result 2) or, with `flag_a`, the id of
# an enemy BUILDING (result 3, an int): after a cell's thing list has given no
# person, `flagA` (FUN_0051e5e0: the scanner's state has flag 8 and he is in no
# vehicle) asks whether the cell's OWNER is an enemy and the cell is a
# building footprint (`cell & 0x200`, 0x51ed29..0x51edc8). The cell's owner
# nibble on a footprint is its building's; ours reads the building. Its other
# two arms are not here: cell flag 0x400 (an enemy's PLAN, FUN_004baab0) and
# the own/allied building that is under attack (`+0x9c & 0x10`), whose result
# 3 only re-runs the target pick over the same square — which finds the same
# enemies our person arm already looks for. docs/engine/guard-tower.md §6.
#
# THE MELEE ARM (0x51eccf..0x51ed0f, result 1): a MELEE thing (type 10
# subtype 8) on the cell's list is a hit — with no owner test at all —
# whenever `flag_b` (the 6th argument) is set, and otherwise only while the
# melee lacks its "enough hunters" claim bit (`+0x10 & 0x100000`, or
# `0x200000` for a chooser whose person type has `+0x2c & 0x40`, the
# firewarrior). FUN_0051e5e0 passes flagB equal to flagA (both bytes set
# together at 0x51e64a..0x51e653: a flag-8 state, not aboard); the guard
# marker's search FUN_005028b0 passes flagA 0, flagB 1 (0x5028e6). Unlike the
# person arm it ignores the cell's water bit. The returned value is the melee
# itself; only "a building or not" matters downstream (the 0x15 re-picks).
# Without this arm a man standing idle beside his own tribe's melee never
# joined it: every member is in a fight, so the person arm refuses them all.
func search(me: Dictionary, r: int, flag_a := false, flag_b := false) -> Variant:
	if people == null:
		return null
	var k := (r / 2)              # `cdq ; sub ; sar 1` then x2 in half-cells
	var cx := int(me["gx"])
	var cy := int(me["gy"])
	# People's cell index read directly, keyed exactly as People.cell_key
	# builds it (wrapc(y) * SIZE + wrapc(x); `& 127` IS wrapc on the 128-cell
	# torus): this loop visits up to (2k+1)^2 cells per scan and a firewarrior's
	# k is 5, so the five script calls a cell_people() lookup costs were most of
	# a crowded turn's scan.
	var cells: Dictionary = people._cells
	for dy in range(-k, k + 1):
		var gy := (cy + dy) & 127
		for dx in range(-k, k + 1):
			var gx := (cx + dx) & 127
			# Occupancy FIRST, then water: an empty cell yields nobody whichever
			# test runs first, and most of the block is empty, so this skips
			# the terrain lookup there without changing who is found first. The
			# cell's own list is safe to walk: is_target() moves nobody.
			var occ = cells.get((gy << 7) | gx)
			if occ != null:
				# `0x5aa328[(cell[+0xc] & 0xf) * 14] & 2` — the terrain class
				# table's WATER bit, which World already answers.
				if world == null or (world.terrain_class_flags(gx, gy) & 2) == 0:
					for p in occ:
						if is_target(me, p):
							return p
			if not melees.is_empty():
				var mh = _melee_hit(me, gx, gy, flag_b)
				if mh != null:
					return mh
			if flag_a:
				var bid := enemy_building_at(me, gx, gy)
				if bid >= 0:
					return bid
				var pid := enemy_plan_at(me, gx, gy)
				if pid >= 0:
					return pid
	return null


# The melee arm's test for one melee (0x51ecd9..0x51ed0d).
func melee_scan_hit(me: Dictionary, f: Dictionary, flag_b: bool) -> bool:
	if flag_b:
		return true
	var bit := TargetPick.CLAIM_FW if int(me["subtype"]) == Person.M_PERSON_SUPER_WARRIOR \
		else TargetPick.CLAIM_ORD
	return (int(f.get("claim", 0)) & bit) == 0


func _melee_hit(me: Dictionary, gx: int, gy: int, flag_b: bool) -> Variant:
	for f in melees_at(gx, gy):
		if melee_scan_hit(me, f, flag_b):
			return f
	return null


# The plan arm (0x51ed99, FUN_004baab0): the id (+ PLAN_ID_BASE, so it never
# collides with a building's) of an ENEMY plan on the cell the chooser may
# attack, or -1.
const PLAN_ID_BASE := 0x10000


func _plan_map() -> Dictionary:
	if _plan_cells_turn != _turn_no:
		_plan_cells_turn = _turn_no
		_plan_cells.clear()
		if construction != null:
			# cell[+8]'s plan id: MARKER cells only (Construction.plan_marker_cells).
			# (A test's stand-in construction without the map keeps the cells.)
			if construction is Object and construction.has_method("plan_marker_cells"):
				var marks: Dictionary = construction.plan_marker_cells()
				for c in marks:
					var pl = construction.plans.get(marks[c])
					if pl != null:
						_plan_cells[(c.y << 7) | c.x] = pl
			else:
				for id in construction.plans:
					var pl: Dictionary = construction.plans[id]
					for c in pl["cells"]:
						_plan_cells[(PopWorld.wrapc(c.y) << 7) | PopWorld.wrapc(c.x)] = pl
	return _plan_cells


func _plans_exist() -> bool:
	return construction != null and not construction.plans.is_empty()


func plan_view(pl: Dictionary) -> Dictionary:
	return {"ref": pl, "type": 9, "id": PLAN_ID_BASE + int(pl["id"]), "sub": int(pl["subtype"]),
		"owner": owner_byte(int(pl.get("owner", -1))),
		"x": (int(pl["gx"]) * UNITS_PER_CELL + 256) & 0xffff,
		"y": (int(pl["gy"]) * UNITS_PER_CELL + 256) & 0xffff,
		"f10": int(pl.get("claim", 0)), "a31": int(pl.get("claim_n", 0)),
		"a32": int(pl.get("claim_t", 0))}


func enemy_plan_at(me: Dictionary, gx: int, gy: int) -> int:
	if not _plans_exist():
		return -1
	var pl = _plan_map().get((gy << 7) | gx)
	if pl == null:
		return -1
	var mo := int(me["owner"])
	var po := int(pl.get("owner", -1))
	if mo < 0 or mo > 3 or po < 0 or po > 3 or po == mo:
		return -1
	if people != null and people.has_method("allied") and people.allied(mo, po):
		return -1
	var computer: bool = owner_is_computer.is_valid() and bool(owner_is_computer.call(mo))
	var indoors := (int(me.get("flags", 0)) & 0x800000) != 0
	if not TargetPick.plan_ok(int(pl["subtype"]), computer, indoors):
		return -1
	return PLAN_ID_BASE + int(pl["id"])


# The building arm of FUN_0051eab0 (0x51ed29..0x51edc8): the id of the
# building whose footprint covers the cell when its tribe is an enemy of `me`
# — a real owner on both sides, different, and not allied — or -1.
func enemy_building_at(me: Dictionary, gx: int, gy: int) -> int:
	if buildings == null:
		return -1
	var bid: int = buildings.building_on_cell(gx, gy)
	if bid < 0:
		return -1
	var b = buildings.get_building(bid)
	if b == null:
		return -1
	# A building nobody owns (the level file's 255 — the Vault) has an owner
	# nibble of 0 on its cells, i.e. 0xff after the `- 1`: never a hit.
	var mo := int(me["owner"])
	var bo := int(b.get("owner", -1))
	if mo < 0 or mo > 3 or bo < 0 or bo > 3 or bo == mo:
		return -1
	if people != null and people.has_method("allied") and people.allied(mo, bo):
		return -1
	return bid


# search() as it was written first, kept as the DEFINITION the fast path is
# held to (tests/run_tests.gd test_scan_fast_path): water test first, then a
# copy of the cell's list. Not called by the game.
func search_slow(me: Dictionary, r: int, flag_a := false, flag_b := false) -> Variant:
	if people == null:
		return null
	var k := (r / 2)
	var cx := int(me["gx"])
	var cy := int(me["gy"])
	for dy in range(-k, k + 1):
		for dx in range(-k, k + 1):
			var gx := PopWorld.wrapc(cx + dx)
			var gy := PopWorld.wrapc(cy + dy)
			if world == null or (world.terrain_class_flags(gx, gy) & 2) == 0:
				for p in people.at_cell(gx, gy):
					if is_target(me, p):
						return p
			for f in melees:
				if ((int(f["x"]) >> 9) & 127) == gx and ((int(f["y"]) >> 9) & 127) == gy \
						and melee_scan_hit(me, f, flag_b):
					return f
			if flag_a:
				var bid := enemy_building_at(me, gx, gy)
				if bid >= 0:
					return bid
				var pid := enemy_plan_at(me, gx, gy)
				if pid >= 0:
					return pid
	return null


# =============================================================================
# THE PICK — FUN_0051c3c0 -> FUN_0051c4c0 (docs/engine/decodes/firewarrior.md 5)
# =============================================================================
#
# The scan above only answers "something is here"; the attack command it makes
# RE-PICKS over the same square, and the pick is not the first hit: candidates
# sort by distance into 512-unit bands from the nearest, and a band takes a
# melee he can join, then a person, then a building, then a plan, preferring
# targets fewer than three others are already after (the CLAIM, FUN_0051fe40).
# The pure routine is `pick_unit`; the gather and the claim are
# TargetPick.unit_gather / claim_*; this section builds the views they read
# from the live dictionaries and writes the claim back.
#
# `chase` (command flags & 0x10) is set by the scan hit when the scanner
# stands in a flag-8 state (`scan_cmd_flags`, combat.md §4.3); a 0x13 always
# has it.

static func owner_byte(o: int) -> int:
	return o if o >= 0 else TargetPick.NONE


func unit_pos(q: Dictionary) -> Vector2i:
	return Vector2i(int(q.get("px", int(q["gx"]) * UNITS_PER_CELL + 256)) & 0xffff,
		int(q.get("py", int(q["gy"]) * UNITS_PER_CELL + 256)) & 0xffff)


# A person's ENGINE POINT for the approach (FUN_00439850 reads `+0x3d/+0x3f` of
# both sides): px/py while he has one (the engine walker, a fight, the mover's
# other users), else the point he is DRAWN at — the cell glide keeps his true
# stopping point as the sub-cell offset — else his cell's centre. The same
# point a fight starts him from (`_ensure_pos`), so the close-in measures what
# the duel then uses. Read-only.
func close_pos(q: Dictionary) -> Vector2i:
	if q.has("px") and q.has("py") and not stale_pos(q):
		return Vector2i(int(q["px"]) & 0xffff, int(q["py"]) & 0xffff)
	if drawn_point.is_valid():
		var d = drawn_point.call(q)
		if d is Vector2i:
			return Vector2i((d as Vector2i).x & 0xffff, (d as Vector2i).y & 0xffff)
	return Vector2i(cell_centre(int(q["gx"])), cell_centre(int(q["gy"])))


# A person as the engine's fields (TargetPick's header).
func view_person(q: Dictionary) -> Dictionary:
	var f = fight_of(q)
	var u := unit_pos(q)
	# +0x10 & 0x2000000: a passenger of an AIRSHIP (the firewarrior picker's
	# class 4, firewarrior.md 4); ours keeps it on the vehicle, not the person.
	var air := 0
	if int(q.get("held", 0)) != 0 and vehicles != null:
		var V = vehicles.get_vehicle(int(q["held"]))
		if V != null and bool(vehicles.is_air(V)):
			air = TargetPick.F10_AIRSHIP
	return {"ref": q, "type": 1, "id": 0, "sub": int(q["subtype"]),
		"owner": owner_byte(int(q["owner"])), "hp": int(q["health"]),
		"state": int(q["state"]), "f0c": int(q.get("flags", 0)),
		"f10": air | int(q.get("flags2", 0)) | int(q.get("claim", 0)) | (TargetPick.F10_AIRBORNE
			if bool(q.get("thrown", false)) or int(q["state"]) == 0x18
				or int(q.get("hop", 0)) > 0 else 0),
		"a31": int(q.get("claim_n", 0)), "a32": int(q.get("claim_t", 0)),
		"vehicle": int(q.get("held", 0)) if int(q.get("held", 0)) != 0 else int(q.get("veh", 0)),
		"fight_sub": -1 if f == null else (9 if String(f["kind"]) == "duel" else 8),
		"fight": int(q.get("fight", 0)),
		"x": u.x, "y": u.y}


func view_building(b: Dictionary) -> Dictionary:
	return {"ref": b, "type": 2, "id": int(b["id"]), "sub": int(b["subtype"]),
		"owner": owner_byte(int(b.get("owner", -1))),
		"x": (int(b["gx"]) * UNITS_PER_CELL + 256) & 0xffff,
		"y": (int(b["gy"]) * UNITS_PER_CELL + 256) & 0xffff,
		"a9c": 0x10 if bool(b.get("attacked", false)) else 0,
		"occ": int(b.get("occupants", 0)),
		"f10": int(b.get("claim", 0)), "a31": int(b.get("claim_n", 0)),
		"a32": int(b.get("claim_t", 0))}


func view_melee(f: Dictionary) -> Dictionary:
	var c = f.get("centre")
	return {"ref": f, "type": 10, "id": int(f["id"]), "sub": 8,
		"x": int(f["x"]) & 0xffff, "y": int(f["y"]) & 0xffff,
		"centre_sub": int(c["subtype"]) if c != null else Person.M_PERSON_BRAVE,
		"f10": int(f.get("claim", 0)), "a31": int(f.get("claim_n", 0)),
		"a32": int(f.get("claim_t", 0))}


# The claim fields a pick changed go back to the live thing.
func store_claim(v: Dictionary) -> void:
	var ref: Dictionary = v["ref"]
	ref["claim"] = int(v["f10"]) & (TargetPick.CLAIM_ORD | TargetPick.CLAIM_FW)
	ref["claim_n"] = int(v["a31"])
	ref["claim_t"] = int(v["a32"])


# `cap = FIGHT_DAMAGE[centre] / FIGHT_DAMAGE[brave] + 4` (0x51cd.., an unsigned
# 16-bit divide): 5 round a brave, spy, preacher, shaman or firewarrior, 10
# round a warrior.
func melee_cap(centre_sub: int) -> int:
	var brave: int = int(people.type_rec(Person.M_PERSON_BRAVE).get("damage", 60))
	var centre: int = int(people.type_rec(centre_sub).get("damage", brave))
	return (centre / maxi(brave, 1)) + 4


func building_claim_cap(sub: int) -> int:
	if buildings == null or buildings.types == null:
		return 3
	return buildings.types.geti(sub, "claim_cap", 3)


# The scene the gathers walk, over the live lists. `me` is the chooser (the
# join test is HIS slot), `los` the firewarrior's range test (FUN_0051f990) or
# unset, `with_melees` puts the melee things among each cell's people.
func live_scene(me: Dictionary, los := Callable(), with_melees := false) -> TargetPick.Scene:
	var sc := TargetPick.Scene.new()
	var by_cell := {}
	if with_melees:
		for f in melees:
			var k := (((int(f["y"]) >> 9) & 127) << 7) | ((int(f["x"]) >> 9) & 127)
			if not by_cell.has(k):
				by_cell[k] = []
			(by_cell[k] as Array).append(view_melee(f))
	sc.people_at = func(gx: int, gy: int) -> Array:
		var out: Array = []
		var occ = people.cell_people(gx, gy) if people != null else null
		if occ != null:
			for q in occ:
				if not bool(q.get("dead", false)):
					out.append(view_person(q))
		if with_melees:
			out.append_array(by_cell.get((gy << 7) | gx, []))
		return out
	sc.building_at = func(gx: int, gy: int) -> Variant:
		if buildings == null:
			return null
		var bid: int = buildings.building_on_cell(gx, gy)
		if bid < 0:
			return null
		var b = buildings.get_building(bid)
		return view_building(b) if b != null else null
	sc.los = los
	# FUN_004de7b0's disguise pair: the gathers/pickers call it on the views.
	sc.hidden = func(m: Dictionary, v: Dictionary) -> bool:
		var a = m.get("ref")
		var b = v.get("ref")
		return a is Dictionary and b is Dictionary and Spy.hidden_between(a, b)
	sc.allied = func(a: int, b: int) -> bool:
		return people != null and people.has_method("allied") and people.allied(a, b)
	sc.join = func(m: Dictionary) -> bool:
		return melee_slot(m["ref"], me) >= 0
	sc.in_tower = func(v: Dictionary) -> bool:
		return int(v["ref"].get("tower", 0)) != 0
	# player[chooser.owner][+0xc1f] == 1: the plan arm and the subtype-10 rule.
	sc.chooser_computer = owner_is_computer.is_valid() \
		and bool(owner_is_computer.call(int(me["owner"])))
	if _plans_exist():
		sc.plan_at = func(gx: int, gy: int) -> Dictionary:
			var pl = _plan_map().get((gy << 7) | gx)
			return plan_view(pl) if pl != null else {}
	return sc


# FUN_0051c4c0's choice over gathered candidates {view, kind, dist,
# claimed100000}: an index, or -1. Sorted stably by distance; each distance
# becomes a BAND, (d - d_nearest) >> 9; then the minimum of (band, J < P < B < Q,
# distance order) over the candidates WITHOUT the claim bit, else over all. A
# FULL melee (K_FULL) is chosen only when nothing else was gathered: the first
# unclaimed one, or with `chase` the first.
static func pick_unit(cands: Array, chase := false) -> int:
	var order := TargetPick.sorted_by_dist(cands)
	if order.is_empty():
		return -1
	var d0: int = int(cands[order[0]]["dist"])
	var any := false
	for c in cands:
		if int(c["kind"]) != TargetPick.K_FULL:
			any = true
	if any:
		for pass_no in range(2):
			var best := -1
			var best_key := 0
			for i in order:
				var c: Dictionary = cands[i]
				var kind := int(c["kind"])
				if kind == TargetPick.K_FULL:
					continue
				if pass_no == 0 and bool(c["claimed100000"]):
					continue
				var band := (int(c["dist"]) - d0) >> TargetPick.BAND_SHIFT
				var key := band * 8 + kind - TargetPick.K_JOIN     # J < P < B < Q
				if best < 0 or key < best_key:
					best = i
					best_key = key
			if best >= 0:
				return best
		return -1
	for i in order:
		if not bool(cands[i]["claimed100000"]):
			return i
	if chase:
		return order[0]
	return -1


# The whole pick: gather, choose, and mark the pick (the claim). Returns {kind
# 1 melee / 2 person / 3 building / 4 plan, view}, or {kind 0}.
static func unit_pick(me: Dictionary, cmd_type: int, cmd_flags: int, r: int,
		sc: TargetPick.Scene, melee_cap_of: Callable, building_cap_of: Callable,
		centre := Vector2i(-1, -1)) -> Dictionary:
	var bpass := cmd_type == 0x13 or (cmd_flags & 2) != 0
	var chase := cmd_type == 0x13 or (cmd_flags & 0x10) != 0
	var cands := TargetPick.unit_gather(me, r, bpass, sc, centre)
	var i := pick_unit(cands, chase)
	if i < 0:
		return {"kind": 0, "view": null}
	var c: Dictionary = cands[i]
	var v: Dictionary = c["view"]
	match int(c["kind"]):
		TargetPick.K_JOIN, TargetPick.K_FULL:
			TargetPick.claim_melee(v, int(melee_cap_of.call(int(v["centre_sub"]))))
			return {"kind": 1, "view": v}
		TargetPick.K_BUILDING:
			TargetPick.claim_ord(v, int(building_cap_of.call(int(v["sub"]))))
			return {"kind": 3, "view": v}
		TargetPick.K_PLAN:
			TargetPick.claim_ord(v)
			return {"kind": 4, "view": v}
	TargetPick.claim_ord(v)
	return {"kind": 2, "view": v}


# GODOT 4 COMPARES DICTIONARIES BY CONTENT. `==`, `find`, `has` and `erase`
# on an Array of dicts all match a DIFFERENT record that happens to hold the
# same values — and two braves of one tribe on one cell can. Every identity
# test in this file goes through is_same() instead.
static func _index_of(a: Array, x) -> int:
	for i in range(a.size()):
		if is_same(a[i], x):
			return i
	return -1


static func _erase_same(a: Array, x) -> void:
	var i := _index_of(a, x)
	if i >= 0:
		a.remove_at(i)


static func _has_same(a: Array, x) -> bool:
	return _index_of(a, x) >= 0


func fight_of(p: Dictionary) -> Variant:
	var id := int(p.get("fight", 0))
	if id == 0:
		return null
	for f in duels:
		if int(f["id"]) == id:
			return f
	for f in melees:
		if int(f["id"]) == id:
			return f
	return null


# `0x5a7091 + 50*sub`, byte 0: the person-type flags. Bit 8 is read by the
# scan gate; every real follower subtype (2..7) has it (read from the exe).
const PERSON_TYPE_FLAGS := [0x00, 0x00, 0x08, 0x0a, 0x4a, 0x08, 0x38, 0x1d, 0x11]


# FUN_004d44e0 - may this person run his enemy scan at all? (combat.md 22.3,
# held to gamedata/oracle/scan_gate.json case for case.) PURE over the fixture's
# columns: sub, state, veh (+0x9f aboard), special (+0x9b), qslot (the
# +0x8b[+0xa6] queue slot), ctype / cflags (that command record's bytes 0/1),
# f10, f0c, f76, s2d, a8, a6f, trig (FUN_00508f70 of the record's target).
# THE LOAD-BEARING LINE IS command 0xb: a person whose current command is a
# guard order, or an already-running scan attack (0x15), never scans.
static func scan_gate(v: Dictionary) -> bool:
	var sub := int(v["sub"])
	var state := int(v["state"])
	if int(v.get("veh", 0)) != 0 and sub != 6:
		return false
	var exec := state == 10 or state == 0x21
	var cmd := 0
	var c40 := 0
	if exec:
		var has_rec := int(v.get("special", 0)) != 0 or int(v.get("qslot", 0)) != 0
		if has_rec and (int(v.get("cflags", 0)) & 1) == 0:
			cmd = int(v.get("ctype", 0))
			c40 = int(v.get("cflags", 0)) & 0x40
	var f10 := int(v.get("f10", 0))
	if (f10 & 0x1000) != 0 and not (exec and cmd == 0x1c):
		return false
	if (int(v.get("f76", 0)) & 4) != 0:
		return false
	if Person.state_blocks_scan(state):
		return false
	var s2d := int(v.get("s2d", 0))
	var a8 := int(v.get("a8", 0))
	if exec and (cmd == 0x13 or cmd == 0x15) \
			and (s2d == 1 or (s2d == 3 and (a8 == 0x2e or a8 == 0x35))):
		return false
	if exec and cmd == 0x1b and s2d != 0 \
			and not (int(v.get("trig", 0)) != 0 and (int(v.get("a6f", 0)) & 0xff) > 1):
		return false
	if exec and (cmd == 0x15 or cmd == 0x0b):
		return false
	if (f10 & 0x400) != 0:
		return false
	if (int(v.get("f0c", 0)) & 0x80000) != 0:
		return false
	if exec and cmd == 0x1e:
		return true
	if exec and c40 != 0 and sub >= 0 and sub < PERSON_TYPE_FLAGS.size() \
			and (int(PERSON_TYPE_FLAGS[sub]) & 8) != 0:
		return false
	return true


# Our person as the gate's columns. A person carrying a head command is
# "executing" (state 10) whatever Idle calls his posture; his command's type is
# the record's byte 0.
func _gate_view(p: Dictionary) -> Dictionary:
	var head: Dictionary = PersonCommands.head(p)
	var state := int(p["state"])
	var ctype := 0
	if not head.is_empty():
		ctype = int(head["type"])
		if state != 0x21:
			state = 10
	elif p.has("atk_re") or p.has("scan_cmd"):
		# The scan's 0x15 still in his special slot +0x9b: through the fight he
		# fought under it and its hand-back into 10 (`atk_re`), or queued by
		# a hit and not yet taken. The gate refuses an executing 0x15
		# (0x4d462c, "already auto-attacking"): fight_whole `braves_3v3` turn
		# 240, the hand-back's latch scan refused at 0x4d46ee.
		ctype = 0x15
		state = 10
	var f10 := 0
	if bool(p.get("airborne", false)):
		f10 |= 0x400
	return {"sub": int(p["subtype"]), "state": state,
		"veh": 1 if int(p.get("held", 0)) != 0 else 0,
		"special": 0, "qslot": 1 if ctype != 0 else 0, "ctype": ctype, "cflags": 0,
		"f10": f10, "f0c": 0x80000 if (bool(p.get("thrown", false))
			or bool(p.get("knock_latched", false))) else 0,
		"f76": 0, "s2d": int(head.get("sub", 0)), "a8": 0, "a6f": 0, "trig": 0}


func can_scan(p: Dictionary) -> bool:
	if bool(p.get("dead", false)):
		return false
	if arma_on() and arma.scan_off:
		return false
	if int(p["owner"]) == Person.OWNER_NONE:
		return false
	if int(p.get("fight", 0)) != 0:
		return false
	# The gate itself: state flag 0x40, aboard, airborne, thrown, and any person
	# whose current command is 0xb or a running 0x15 (combat.md 22.3).
	if not scan_gate(_gate_view(p)):
		return false
	var st := int(p["subtype"])
	# ON A GUARD TOWER he scans like anyone (state 21's flags pass the gate);
	# the SHAMAN never runs this scan (guard-tower.md 5.2).
	if int(p.get("tower", 0)) != 0 and st == Person.M_PERSON_MEDICINE_MAN:
		return false
	# THE SHAMAN DOES NOT LOOK FOR FIGHTS. FUN_004d4690's subtype switch
	# (0x4d470f -> 0x4d479e) gives subtype 7 no ordinary scan at all: she runs
	# FUN_0051e7b0 only while her current command `+0xa7` is 0x1c, 0x13 or 4,
	# and falls out (0x4d47c4) otherwise. Ours ran FUN_0051e5e0 for her like a
	# brave, so an idle shaman walked off to brawl. She still fights when
	# attacked — the duel and the melee take her as the defender.
	if st == Person.M_PERSON_MEDICINE_MAN:
		var ct := Person.command_type(p)
		if ct != 0x1c and ct != 0x13 and ct != 4:
			return false
	# A building attacker re-picks inside sim/BuildingAttack.gd instead.
	if p.has("batk"):
		return false
	# The preacher and the firewarrior run their OWN scans (FUN_0051e7b0,
	# FUN_0051e9a0), not this one.
	if st == Person.M_PERSON_RELIGIOUS or st == Person.M_PERSON_SUPER_WARRIOR:
		return false
	return true


# Entering a fight LEAVES his state: FUN_0051e150 (the duel's create,
# a byte test of +0xe against 0x10, then FUN_004ed6f0 / FUN_004ed640 at
# 0x51e1c7..0x51e203), the melee's create and its join do the same leave /
# enter into 25 / 29. A shaman walking to cast (command 0x6e, state 0x26
# GOTO_SPELL_CAST_POINT, docs/formats/spell-cast-orders.md) therefore loses the
# cast: nothing re-enters 0x26 when the fight ends. Observed in the retail 1.02
# game: an enemy shaman hit while casting Blast does not cast it. A LOCKED
# person (`+0xe & 0x10`) is not moved and keeps it.
func leave_for_fight(p: Dictionary) -> void:
	if not p.has("walk_cast") or bool(p.get("locked", false)):
		return
	p.erase("walk_cast")
	WalkCast.release(p)
	events.append({"kind": "cast_abandoned", "person": p})


# The flag byte of the 0x15 a scan hit makes (FUN_0051e5e0, combat.md §4.3):
# `[esp+5] = 0x20` at 0x51e5e3, replaced by 0x30 when flagA is set
# (0x51e687..0x51e68e), then `| 2` when the search answered 3, a building or
# a plan (0x51e693..0x51e698). 0x10 is FUN_0051c4c0's CHASE bit: a scanner in
# a flag-8 state may go for a full melee even when it is already claimed. The
# firewarrior's scan FUN_0051e9a0 never sets it (0x20 / 0x22).
static func scan_cmd_flags(flag_a: bool, building: bool) -> int:
	return (0x30 if flag_a else 0x20) | (2 if building else 0)


# FUN_0051e5e0's flagA: `0x5a6f79[state*5] & 8` and `+0x9f == 0`. The flag-8
# states are 1, 13, 17, 18, 19, 21 and 30; ours are Idle's standing records
# (Idle.engine_state: 19, or 1 while it waits) and the tower's 21.
func scan_flag_a(p: Dictionary) -> bool:
	if int(p.get("held", 0)) != 0:
		return false
	var s := Idle.engine_state(p)
	if s < 0 or s >= Person.STATE_FLAGS.size():
		return false
	return (int(Person.STATE_FLAGS[s]) & Person.STATEFLAG_AVAILABLE) != 0


# FUN_0043d510's default arm through FUN_00409ed0 -> FUN_00407490(b, person):
# out of the building he is in, back on the map where he stood (FUN_004d80e0
# mode 1) and off towards its door. The sim half; Main re-dresses him.
func leave_building(p: Dictionary, bid: int) -> void:
	if buildings != null:
		buildings.eject_person(bid, p)
	var on_tower := p.has("tower")
	if on_tower:
		TowerOccupant.vacate(p, people)
	var door := Vector2i(-1, -1)
	if buildings != null:
		var b = buildings.get_building(bid)
		if b != null:
			door = buildings.door_cell(b)
	if door.x >= 0 and people != null:
		people.move_to(p, door.x, door.y)
	p.erase("px")
	p.erase("py")
	events.append({"kind": "left_building", "person": p, "building": bid,
		"tower": on_tower, "door": door})


# =============================================================================
# THE TURN
# =============================================================================

# THE FIGHT LISTS COME FIRST (turn_order.md §2 steps 6-7): the engine ticks every
# duel, then every melee (0x4ec7f1, 0x4ec80c) BEFORE the main pass walks the
# things (step 8), and the fight lists are rebuilt only by the census at the END
# of the turn - so a fight a scan starts in the pass first ticks NEXT turn.
# With `fights_first` on, Main calls `fights_turn()` ahead of People.turn and
# `turn()` skips the two loops. Off (the default, and what the staged tests
# drive), `turn()` runs them in place after the scan as before.
var fights_first := false


func fights_turn() -> Array:
	events.clear()
	if people == null:
		return events
	_turn_no += 1
	_melee_cells_turn = -1
	# The firewarriors' events start the turn empty HERE under fights_first:
	# their commands run in each one's own think (person_think_tail ->
	# FireWarriors.own_think, inside People.turn), before combat.turn, and Main
	# applies the list once after combat.turn. Clearing it in _scan_all lost
	# every event of those thinks (the volley's halt and target, the sounds).
	if firewarriors != null:
		firewarriors.begin_turn()
	var t := Time.get_ticks_usec()
	# The melee list the turn walks is the CENSUS's (turn step 12 rebuilds every
	# side list from the live list): a melee born in this turn's duel loop —
	# FUN_0051de60 from the duel think's tail, 0x518f8c — is not on it, and
	# first thinks next turn (combat.md §29).
	var melee_list := melees.duplicate()
	for f in duels.duplicate():
		_duel_turn(f)
	t = _prof_add("duels", t)
	for f in melee_list:
		_melee_turn(f)
	_prof_add("melees", t)
	sync_drawn()
	var out := events
	events = []
	return out


func turn() -> Array:
	# Under fights_first, fights_turn handed its events over and left a fresh
	# list, which the people's thinks (person_motion: a queued 0x15 taken)
	# may have added to since; those are this turn's too.
	if not fights_first:
		events.clear()
	if people == null:
		return events
	if not fights_first:
		_turn_no += 1
		_melee_cells_turn = -1
	var t := Time.get_ticks_usec()
	_scan_all()
	t = _prof_add("scan", t)
	_approach_all()
	t = _prof_add("approach", t)
	states.turn()
	# The machines' own events (their halts): Main reads them with ours.
	if not (states.events as Array).is_empty():
		events.append_array(states.events)
		states.events.clear()
	t = _prof_add("states", t)
	if building_attack != null:
		building_attack.turn()
	t = _prof_add("batk", t)
	if not fights_first:
		for f in duels.duplicate():
			_duel_turn(f)
		t = _prof_add("duels", t)
		for f in melees.duplicate():
			_melee_turn(f)
		t = _prof_add("melees", t)
	# ...and after the scan, whose start_duel / join_melee ran a first think
	# of their own (when fights_first moved the fights before it).
	sync_drawn()
	# The turn loop's second list (0x4ec8cb) comes after the fights: that is
	# where a firewarrior's shot flies (0x4ec904 -> FUN_004bbf30).
	if firewarriors != null:
		firewarriors.shots_turn()
	_prof_add("shots", t)
	# FUN_00520250 (called at 0x4a4bb5), once a game turn: the charge cry.
	for cry in charge.turn():
		events.append({"kind": "voice", "event": int(cry["event"]), "person": cry["person"]})
	return events


# THE DRAWN FACING OF A FIGHTER. The engine has one facing write, and it is
# coupled: `+0x57`, `+0x5d` and `+0x26` (the DRAWN angle, `+0x400` under the
# `+0x0c & 0x8000` flip) together — return fire's face step (combat.md §13.4,
# 0x4df27b), the re-seat (§23.2, 0x466112..0x466136), the generic mover's tail
# (PersonMover, 0x4e6d00). Ours keeps a fighter's heading in `facing` alone,
# written straight by the duel and melee thinks (_face, _step_toward, the
# throws), and Main draws `drawn` when a person has one — which every walker
# does, from the mover. So a man who walked into a fight was drawn facing his
# LAST WALK HEADING for the whole fight (the playtester, 2002, 2026-10-23: "people are
# fighting facing other directions"). Re-coupling once a turn, after the
# fights, keeps `drawn` the function of `facing` the engine's writes make it.
func sync_drawn() -> void:
	for f in duels:
		for p in [f.get("a"), f.get("b")]:
			_sync_drawn_of(p, f)
	for f in melees:
		for q in f.get("slots", []):
			if q != null:
				_sync_drawn_of(q, f)


static func drawn_of(p: Dictionary) -> int:
	var a := int(p.get("facing", 0)) & 0x7ff
	if (int(p.get("flags", 0)) & 0x8000) != 0:     # PersonMover.F_DRAWN_FLIP
		a = (a + 0x400) & 0x7ff
	return a


func _sync_drawn_of(p, f: Dictionary) -> void:
	if p is Dictionary and int(p.get("fight", 0)) == int(f.get("id", -1)) and p.has("facing"):
		p["drawn"] = drawn_of(p)


# Wall time per phase (usec), for Main's --tick-prof. Read and cleared there.
var prof := {}


func _prof_add(name: String, t0: int) -> int:
	var now := Time.get_ticks_usec()
	prof[name] = int(prof.get(name, 0)) + (now - t0)
	return now


# The preacher's own think (sim/Preaching.gd), run IN LIST ORDER with
# everyone else's scan — the engine does both from each person's think
# epilogue, so who acts first on a turn is who comes first in the list.
var preaching = null
# ...and the firewarrior's (sim/FireWarriors.gd), the same way.
var firewarriors = null


func _scan_all() -> void:
	if preaching != null:
		preaching.begin_turn()
	if firewarriors != null and not fights_first:
		firewarriors.begin_turn()
	for p in ThingOrder.newest_first(people.list):      # the live list's order
		if bool(p.get("dead", false)):
			continue
		# FUN_004d4690's head: the latch `+0x14 & 0x800` (set by a state
		# change out of 10 or 25, People.set_state) makes the scan due and is
		# cleared before any gate is asked.
		var latch: bool = p.has("scan_latch")
		p.erase("scan_latch")
		if preaching != null and int(p["subtype"]) == Person.M_PERSON_RELIGIOUS:
			preaching.person_turn(p)
			continue
		if firewarriors != null and int(p["subtype"]) == Person.M_PERSON_SUPER_WARRIOR:
			# Under fights_first his turn ran in his own think
			# (person_think_tail -> FireWarriors.own_think). A latch set after
			# it (IDLE's 10 -> 17 at the command's end) waits for the next.
			if fights_first and int(p.get("fw_turn", -1)) == _turn_no:
				firewarriors.epilogue_scan(p, latch)
				continue
			firewarriors.person_turn(p, latch)
			continue
		if not can_scan(p):
			continue
		if p.get("attack") != null or p.has("atk"):
			continue
		if not scan_due(p) and not latch:
			continue
		var mode := 2 if bool(p.get("ordered", false)) else 1
		# A worshipper executes command 0x1b, whose engage byte
		# (`0x5a7dc3 + 22*0x1b`) is 3: radius +0x15 + 2 (§4.1).
		if p.has("worship"):
			mode = 3
		var r := scan_radius(p, mode)
		if r <= 0:
			continue
		# flagA (FUN_0051e5e0): the scanner's state has flag 8 — an idle
		# follower (states 1/17/19, sim/Idle.gd), or the tower's man (21) —
		# and he is in no vehicle. Then an enemy building is a hit too.
		var fa := scan_flag_a(p)
		var t = search(p, r, fa, fa)
		if t == null:
			continue
		# A LODGER (inside a building, off the map) scans like anyone: the
		# think epilogue runs the scan for every owned person (0x4d3b3f), and
		# a dwelling's occupant sits in state 21, whose flags pass the gate.
		# A trainee does not: the trainer sets `+0x76 |= 4` on its occupants
		# while it trains (FUN_00407150 0x4073d2), and the gate refuses that
		# bit (FUN_004d44e0). A vehicle yard's worker (mode 3) stays as before.
		# (Looked up only on a hit: the lodger lists are walked for few.)
		var lodge := -1
		if int(p.get("tower", 0)) == 0 \
				and (int(p.get("flags", 0)) & FLAG_IN_BUILDING) != 0:
			lodge = lodged_in(p)
			if lodge < 0:
				continue          # flagged indoors with no building to leave
			if _is_yard(lodge):
				lodge = -1        # at work on the map, scanning as before
			elif not lodger_scans(lodge):
				continue
		# The hit only says "something is here": the attack command (0x15,
		# flags `scan_cmd_flags`) RE-PICKS over its square
		# (FUN_0051c3c0 -> FUN_0051c4c0, firewarrior.md 5) — centred on HIM, at
		# the scan radius — and the pick (a melee to join, a person, a
		# building) is what he goes for.
		var cmd := {"type": 0x15, "flags": scan_cmd_flags(fa, t is int),
			"hx": (int(p["gx"]) * 2) & 0xfe, "hy": (int(p["gy"]) * 2) & 0xfe,
			"rx": r, "ry": r, "first": true, "auto": true}
		# The hit PUSHES the 0x15 to the front of his queue (FUN_00436d00) and
		# nothing more: the command executor runs it - the pick, its speed
		# roll, the close-in - in his NEXT think (the whole-fight oracle: the
		# exe's scanners stand in state 19 the turn they scan and are in
		# state 10, sub-state 2, the turn after). Under `fights_first` (Main)
		# ours waits the same turn (`person_motion` takes it in his slot);
		# the staged order still takes it at once.
		if fights_first:
			p["scan_cmd"] = {"cmd": cmd, "lodge": lodge, "turn": _turn_no}
			p["rethink"] = true        # FUN_0051e5e0 sets +0x0c & 0x10 on him
			continue
		_scan_take(p, cmd, lodge)


# The 0x15's first executor turn: the pick over its square, the claim, the
# speed roll, out of a building, and the start of whatever was picked.
func _scan_take(p: Dictionary, cmd: Dictionary, lodge: int) -> void:
	var t = null
	var pick := command_pick(p, cmd)
	if int(pick["kind"]) == 0:
		return
	store_claim(pick["view"])
	# FUN_00520300 after the pick (0x51a668): one draw, his walking speed
	# (combat.md §27.7). A rider never gets here (the scan gate), so its
	# disembark has nobody to put ashore.
	attack_roll(p)
	# The scan hit sets the person's RE-THINK bit (+0x0c & 0x10) on himself
	# (FUN_0051e5e0); his own think consumes it next turn, but a fireball
	# landing before that throws him (combat.md 22.8, FireWarriors._land).
	p["rethink"] = true
	var tower := int(p.get("tower", 0))
	if tower != 0:
		leave_building(p, tower)
	elif lodge >= 0:
		# ...and he COMES OUT to fight it: the hit's 0x15 is not a command
		# FUN_0043d510 lets a lodger run indoors, so FUN_00409ed0 ->
		# FUN_00407490 (mode 1) puts him back on the map and off through
		# the door (guard-tower.md §5.2). Ours used to fight him from
		# INSIDE: a duel with a man who had no sprite — the attacker drawn
		# striking at nothing (play test, level 2002, 2026-10-23).
		leave_building(p, lodge)
	match int(pick["kind"]):
		3:
			if building_attack != null:
				building_attack.start(p, int(pick["view"]["id"]), BuildingAttack.CMD_ATTACK)
			return
		4:
			# A PLAN: sub-state 4/5 of FUN_0051a2a0 — walk onto it and stand
			# there 18 turns, which deletes it (sim/AttackStates.gd).
			plan_picks += 1
			states.begin_plan(p, cmd, pick["view"])
			return
		1:
			# A melee pick is SUB-STATE 1 (SUB[1] = 1): close on it, join it
			# if it has a slot for him, else wait at a spot round it
			# (AttackStates, combat.md §27.3).
			t = _melee_person(pick["view"]["ref"])
			if t == null:
				return
			states.begin_melee(p, cmd, pick["view"]["ref"])
			events.append({"kind": "melee_attack", "person": p, "target": t})
			return
		_:
			t = pick["view"]["ref"]
	p["attack"] = t
	cmd["first"] = false
	p["acmd"] = cmd
	events.append({"kind": "attack", "person": p, "target": t})


# THE IDLE AUDIT'S QUESTION (ours, a verification instrument — Main's default
# combat audit): why would `_scan_all` NOT start a fight for `p` this turn?
# Walks _scan_all's own chain, in its order, and names the first link that
# stops him; "" when the scan would go ahead (or he is not a scanner of this
# loop). Side-effect free: it runs the search but not the pick's claim.
func scan_blocker(p: Dictionary) -> String:
	if bool(p.get("dead", false)):
		return "dead"
	var st := int(p["subtype"])
	if st == Person.M_PERSON_RELIGIOUS or st == Person.M_PERSON_SUPER_WARRIOR:
		return ""
	if arma_on() and arma.scan_off:
		return "arma"
	if int(p["owner"]) == Person.OWNER_NONE:
		return "unowned"
	if int(p.get("fight", 0)) != 0:
		return "fighting"
	var gv := _gate_view(p)
	if not scan_gate(gv):
		return "gate(state=%d cmd=0x%x held=%d air=%s thrown=%s)" % [int(gv["state"]),
			int(gv["ctype"]), int(p.get("held", 0)), str(p.get("airborne", false)),
			str(p.get("thrown", false))]
	if st == Person.M_PERSON_MEDICINE_MAN and not can_scan(p):
		return "shaman_no_scan"
	if p.has("batk"):
		return "batk"
	if not can_scan(p):
		return "can_scan"
	if p.get("attack") != null:
		return "attacking"
	if p.has("atk"):
		# Which sub-state holds him, how far his target is (cells, Chebyshev)
		# and whether it is in a fight: the battle soak's split between a man
		# closing on or waiting for a fight and one stuck in the machine.
		var s: Dictionary = p["atk"]
		var tgt = s.get("target")
		var td := "-"
		if tgt is Dictionary and tgt.has("gx"):
			td = "%d%s" % [maxi(absi(PopWorld.wrap_delta(int(p["gx"]), int(tgt["gx"]))),
				absi(PopWorld.wrap_delta(int(p["gy"]), int(tgt["gy"])))),
				"f" if int(tgt.get("fight", 0)) != 0 else ""]
		elif s.get("melee") != null:
			td = "melee"
		return "atk(sub=%d a8=0x%x tgt=%s ew=%s)" % [int(s.get("sub", 0)), int(s.get("a8", 0)), td,
			str(bool(p.get("ew", false)))]
	var mode := 2 if bool(p.get("ordered", false)) else 1
	if p.has("worship"):
		mode = 3
	var r := scan_radius(p, mode)
	if r <= 0:
		return "radius0(mode=%d)" % mode
	var fa := scan_flag_a(p)
	var t = search(p, r, fa, fa)
	if t == null:
		return "no_hit(r=%d mode=%d)" % [r, mode]
	return ""


# Any person `me` could fight within `k` cells (Chebyshev), standing on the
# map: the audit's "an enemy is RIGHT THERE". Not the engine's search — a
# plain box, so the audit can tell "nobody near" from "the scan missed him".
func enemy_near(me: Dictionary, k: int) -> Variant:
	if people == null:
		return null
	var cx := int(me["gx"])
	var cy := int(me["gy"])
	var cells: Dictionary = people._cells
	for dy in range(-k, k + 1):
		for dx in range(-k, k + 1):
			var occ = cells.get((((cy + dy) & 127) << 7) | ((cx + dx) & 127))
			if occ == null:
				continue
			for q in occ:
				if is_target(me, q):
					return q
	return null


const FLAG_IN_BUILDING := 0x800000    # +0x0c, FUN_004d80e0 0x4d812f / 0x4d822c


# The building whose lodger list holds `p`, or -1.
func lodged_in(p: Dictionary) -> int:
	if buildings == null:
		return -1
	for id in buildings.items:
		for q in buildings.items[id].get("lodgers", []):
			if is_same(q, p):
				return int(id)
	return -1


func _is_yard(bid: int) -> bool:
	var b = buildings.get_building(bid) if buildings != null else null
	return b != null and buildings.types != null \
		and buildings.types.is_vehicle_yard(int(b.get("subtype", 0)))


func _in_yard(p: Dictionary) -> bool:
	var bid := lodged_in(p)
	return bid >= 0 and _is_yard(bid)


# May a lodger of building `bid` run his scan? A dwelling's (and any building
# that is not a trainer or a vehicle yard): yes. A trainer's occupants carry
# the training bit `+0x76 & 4`, which closes the gate; a yard's worker is left
# to the yard (vehicles.md 2.2).
func lodger_scans(bid: int) -> bool:
	var b = buildings.get_building(bid) if buildings != null else null
	if b == null or buildings.types == null:
		return false
	return not buildings.types.trains_units(int(b.get("subtype", 0)))


# FUN_0051a2a0 sub-state 0's PICK (combat.md §15): the gate FUN_00438af0, then
# FUN_0051c3c0 over the command's square; a 0x15 whose square is empty gets a
# second chance centred on HIM at his scan radius (rounded down to even,
# 0x51a685) — the enemy may have moved out of the square the scan stood him
# in. Returns unit_pick's answer ({kind 0} when the gate is closed or nothing
# is there). The square's radius is the command's own (`rx`).
func command_pick(p: Dictionary, cmd: Dictionary) -> Dictionary:
	var none := {"kind": 0, "view": null}
	if not command_gate(p, cmd):
		return none
	var r := int(cmd["rx"])
	var me := view_person(p)
	var sc := live_scene(p, Callable(), true)
	var centre := Vector2i(((int(cmd["hx"]) & 0xfe) >> 1), ((int(cmd["hy"]) & 0xfe) >> 1))
	var ctype := int(cmd["type"])
	var pick := _c3c0(p, me, cmd, sc, centre)
	if int(pick["kind"]) != 0 or ctype != AttackCommand.CMD_ATTACK_AUTO:
		return pick
	var own := Vector2i(int(p["gx"]), int(p["gy"]))
	var r2 := scan_radius(p, 1) & ~1         # 0x15's engage byte is 1
	if own == centre and (r2 >> 1) == (r >> 1):
		return pick                  # the same square: it would find the same nothing
	return _c3c0(p, me, {"type": AttackCommand.CMD_ATTACK_AUTO, "flags": 0,
		"hx": (own.x * 2) & 0xfe, "hy": (own.y * 2) & 0xfe, "rx": r2, "ry": r2}, sc, own)


# FUN_0051c3c0 for any command but 0x1c (0x51c3d5..0x51c41c, preacher_stack.md
# §1): subtype 6 goes to FUN_0051d0b0 (FireWarriors' own pick, not reached
# here), subtype 4 — the PREACHER — to FUN_0051ce50 (TargetPick.preacher_pick:
# enemy preachers and shamans only, no claim, no buildings, no plans), and
# everyone else to FUN_0051c4c0.
# FUN_0051c3c0's dispatch (0x51c3ca..0x51c412): 0x1c has its own arm (the
# named thing); otherwise a firewarrior picks with FUN_0051d0b0, a preacher
# with FUN_0051ce50, everyone else with FUN_0051c4c0 (oracle `fw_machine_pick`).
static func picker_of(subtype: int, ctype: int) -> String:
	if ctype == AttackCommand.CMD_ATTACK_THING:
		return "thing"
	if subtype == Person.M_PERSON_SUPER_WARRIOR:
		return "fw"
	if subtype == Person.M_PERSON_RELIGIOUS:
		return "preacher"
	return "unit"


func _c3c0(p: Dictionary, me: Dictionary, cmd: Dictionary, sc: TargetPick.Scene,
		centre: Vector2i) -> Dictionary:
	var ctype := int(cmd["type"])
	var who := picker_of(int(p["subtype"]), ctype)
	if who == "preacher":
		var rx := int(cmd["rx"])
		return TargetPick.preacher_pick(me, int(cmd["hx"]) & 0xff, int(cmd["hy"]) & 0xff,
			rx, int(cmd.get("ry", rx)), sc)
	# FUN_0051c3c0 0x51c3dc: a FIREWARRIOR picks with FUN_0051d0b0, his own
	# (range-tested, his claim bit; combat.md 32). p4 narrows an auto
	# attack's square pick for a passenger (0x51a35e); the own-cell re-pick
	# passes 0.
	if who == "fw" and firewarriors != null:
		var p4 := ctype == AttackCommand.CMD_ATTACK_AUTO and int(cmd["rx"]) != 0 \
			and int(p.get("held", 0)) != 0
		return firewarriors.machine_pick(p, cmd, centre, p4)
	return unit_pick(me, ctype, int(cmd["flags"]), int(cmd["rx"]), sc, melee_cap,
		building_claim_cap, centre)


# FUN_00438af0 for this person and command (combat.md §15.2). The box reads his
# scan radius under THIS command's engage byte (commands.json: 0x15 -> 1,
# 0x1c -> 2); a firewarrior's is FireWarriors' own.
func command_gate(p: Dictionary, cmd: Dictionary, thing = null) -> bool:
	var r := scan_radius(p, 2 if int(cmd["type"]) == AttackCommand.CMD_ATTACK_THING else 1)
	var u := unit_pos(p)
	var ctype := int(cmd["type"])
	var point := AttackCommand.is_point(ctype)
	var word := (int(cmd.get("hx", 0)) & 0xff) | ((int(cmd.get("hy", 0)) & 0xff) << 8)
	var target: Variant = null
	# The command's thing `cmd[6..7]`: the caller's, else the person's `attack`
	# (a firewarrior's clicked attack keeps its target in his own fields).
	var tt = thing if thing != null else p.get("attack")
	if not point and tt != null and not bool(tt.get("dead", false)):
		target = unit_pos(tt)
	var goal: Vector2i = cmd.get("goal", u)
	var fw_r := 0
	if int(p["subtype"]) == Person.M_PERSON_SUPER_WARRIOR and firewarriors != null:
		fw_r = firewarriors.range_radius(firewarriors.person_z(p), firewarriors.on_tower(p),
			arma_on(), firewarriors._band_8_8, firewarriors._range_base)
	# FUN_00465650 (combat.md 16.5): a passenger may pick only while his boat is
	# parked and available (Vehicles.available). The aim override `+0x12 & 8` IS
	# `+0x10 & 0x80000`, "heading for a door": FUN_0051a2a0's first turn sets it
	# when the click walk FUN_0051c110 answers 2 (0x51a3c6) and clears it
	# otherwise (0x51a3cf); it is the only writer by immediate, and its readers
	# are this gate (0x438b39) and the firewarrior range test (0x51fa1e). Then
	# the box is measured from his walk goal `+0x4f` — the door — not from the
	# man inside. Ours: cmd["door"], set by _clicked_turn.
	var aboard_ok := true
	var on_vehicle := int(p.get("veh", 0)) != 0
	if on_vehicle and vehicles != null:
		var V = vehicles.get_vehicle(int(p["veh"]))
		aboard_ok = V != null and bool(vehicles.available(V))
	return AttackCommand.pick_gate(int(p["subtype"]), u.x, u.y,
		int(p.get("held", 0)) != 0 or on_vehicle,
		aboard_ok, bool(cmd.get("door", false)), goal, point, int(cmd["flags"]),
		int(cmd["rx"]), int(cmd["ry"]),
		word, target, r, fw_r)


# The person a melee pick heads for: its centre, else whoever fills a slot.
func _melee_person(f: Dictionary) -> Variant:
	var c = f.get("centre")
	if c != null and not bool(c.get("dead", false)):
		return c
	for q in f["slots"]:
		if q != null and not bool(q.get("dead", false)):
			return q
	return null


const APPROACH_TURNS := 0x40        # a 16-bit store of 0x40 to +0x70 at 0x51adaa
const CANT_GET_THERE_STATE := 0x21  # sim/CantGetThere.gd STATE: our failed-walk mark
var approach_drops := 0             # targets dropped by the clock, for the tests and logs
var attack_rolls := 0               # FUN_004d4f40 draws the attack command took (attack_roll)


# The attack command after its pick: sub-state 2 (a person) and the approach of
# sub-state 1 (a melee), closed on through FUN_00439850 (below).
func _approach_all() -> void:
	for p in people.list.duplicate():
		# Under fights_first a man's attack step ran in his own think this turn
		# (person_think_tail), as the engine's executor runs in the person think.
		if fights_first and int(p.get("atk_turn", -1)) == _turn_no:
			continue
		# A 0x15 queued on an earlier turn that no think of his has taken (a
		# host that runs no person_think, Main's --split-passes): take it here.
		if fights_first and p.has("scan_cmd") \
				and int((p["scan_cmd"] as Dictionary).get("turn", 0)) < _turn_no:
			person_think_tail(p)
			continue
		_approach_one(p)


# One person's turn of the attack command's walk (the close-in, the clicked
# walk, the waits) — FUN_0051a2a0's sub-states 1/2 as `_approach_all` runs them.
func _approach_one(p: Dictionary) -> void:
	var t = p.get("attack")
	if t == null:
		if p.has("acmd"):
			p.erase("acmd")
		if p.has("atk_who"):
			p.erase("atk_who")
			p.erase("atk_cl")
		p.erase("duel_wait")
		# The 0x15 he started a fight under is still in his slot when the
		# fight ends: the state-enter prologue leaves sub-state 0 FRESH
		# (FUN_004d2740 0x4d28eb), so his next call is the first-turn walk
		# and pick again (combat.md §27.8).
		if p.has("atk_re") and int(p.get("fight", 0)) == 0 \
				and not bool(p.get("thrown", false)):
			var rc = p["atk_re"]
			p.erase("atk_re")
			if not bool(p.get("dead", false)) and not p.has("atk"):
				redo_pick(p, rc, false)
		elif not p.has("atk") and not p.has("atk_re") and p.has("atk_spd"):
			p.erase("atk_spd")           # no attack of his is running
		return
	if bool(p.get("dead", false)) or int(p.get("fight", 0)) != 0:
		# Taken into someone else's fight while his own scan's 0x15 runs (the
		# DEFENDER of a duel he was walking to start himself): the command
		# stays in his slot `+0x9b` through the fight, as the attacker's does
		# (only state 10's executor retires a command), and comes back when
		# the fight hands him to 10 (fight_whole `brave_1v1` turn 320: the
		# exe's p0 enters 10 holding {0x15, flags 0x30} and rolls 0x4322bc).
		var held = p.get("acmd")
		if fights_first and held is Dictionary and bool(held.get("auto", false)) \
				and not p.has("atk_re") and not bool(p.get("dead", false)):
			p["atk_re"] = held
		p["attack"] = null
		return
	# Indoors (not on a tower) he fights nobody until he is out: the scan
	# takes a lodger out before it arms him (_scan_all), so an attack still
	# held by someone who has since gone in is stale — dropped, or the duel
	# below would start with a man who has no sprite on the map.
	if int(p.get("tower", 0)) == 0 and (int(p.get("flags", 0)) & FLAG_IN_BUILDING) != 0 \
			and not _in_yard(p):
		p["attack"] = null
		p.erase("acmd")
		return
	# A target in a FIGHT is kept whatever it is (sub-state 2 reads only his
	# tribe and health until the close-in answers, combat.md §27.4); a
	# firewarrior's keeps the old test (his join is `_engage`'s).
	var t_fight = fight_of(t)
	var keep: bool = t_fight != null and states != null \
		and int(p["subtype"]) != Person.M_PERSON_SUPER_WARRIOR
	# A held target who is INDOORS stays the target (`occupant_ok`): the
	# engine's live test (0x51a8db..0x51a903) reads only "deleted" and the
	# thing type, and no sub-state reads his +0x0c, so an occupant goes on to
	# the footprint test below - sub-state 6, his building's door, a mode-2
	# duel (combat.md §31). The indoors skip belongs to the PICKERS
	# (0x51eb9b, 0x51c5f8). Dropping him here instead ended every attack on a
	# guard-tower occupant on its first turn; a preacher's scan picks one
	# (FUN_0051ce50 takes a tower man, 0x51d349) and re-minted the attack
	# every scan, ending his own sermon each time (docs/battle_soak.md 4d).
	if bool(t.get("dead", false)) or (not keep and not _still_target(p, t, true)):
		# 0x51a903 / the shared head: a DROP. The scan's 0x15 runs its
		# first turn again; anything else ends here.
		if not redo_pick(p, p.get("acmd")):
			p["attack"] = null
		events.append({"kind": "attack_done", "person": p})
		return
	# 0x51a7f7..0x51a8d7 runs BEFORE the sub-state switch, for every sub-state
	# but 0, 7 and 12 - the duel wait (8) included: a hit over his own cell
	# ends the wait and starts sub-state 2 fresh (+0x72, the 0x40000000 bit,
	# the attack roll), whose close-in finds the duel again and re-enters 8
	# (fight_whole `warrior_2braves` turn 10, combat.md §29.2).
	var repicked := false
	if p.has("duel_wait"):
		var c0 = p.get("acmd")
		if c0 != null and bool(c0.get("auto", false)) and (int(p.get("phase", 0)) & 3) == 0:
			var n_rolls := attack_rolls
			var t1 := _repick_own_cell(p, t)
			if t1.is_empty():
				p.erase("duel_wait")
				return                # handed to sub-state 1
			if attack_rolls != n_rolls:
				# A hit: the wait is over; the close-in below runs this turn.
				p.erase("duel_wait")
				t = t1
				repicked = true
				# The roll (FUN_004d4f40 under FUN_00520300) gives the
				# standing man a speed again, and the next turn's person
				# physics carries him on toward the steer point +0x4f he was
				# halted on - the wait's own walk goal - until the re-entered
				# wait's fresh turn zeroes +0x5f. Ours: the walker, resumed
				# toward that goal at the rolled speed.
				_resume_steer(p, (p.get("atk_cl", {}) as Dictionary).get("goal", null))
		if not repicked:
			if _duel_wait_turn(p, t):
				return
			t = p.get("attack")
			if t == null:
				return
	var cmd = p.get("acmd")
	if cmd != null:
		if int(cmd["type"]) == AttackCommand.CMD_ATTACK_THING \
				and not bool(cmd.get("picked", false)):
			# A CLICKED attack, not yet picked: walk (FUN_0051c110), chase
			# (FUN_0051bf10) and wait for the gate (FUN_00438af0) — on the
			# first turn and one turn in four (combat.md §15..§16).
			if cmd.has("s12"):
				_sub12_turn(p, t, cmd)
				return
			if not _clicked_turn(p, t, cmd):
				return
		elif bool(cmd.get("auto", false)) and not repicked:
			# 0x51a801: after the pick, a 0x15 re-picks over HIS OWN cell
			# every fourth turn; an enemy there beats the square's choice.
			t = _repick_own_cell(p, t)
			if t.is_empty():
				return                # handed to sub-state 1
	# SUB-STATES 1 AND 2 — THE CLOSE-IN, FUN_00439850(p, 0xe0), on engine
	# points (combat.md §26, oracle `c1_close_in`). A fresh target sets
	# `+0x70 = 0x40` (0x51adaa) and the entry ROUTES him to the target's
	# point (FUN_004e9d80: Main's planned walk on the engine walker, aimed
	# at the point itself) and faces him; every turn after, a target that
	# has drifted 0xa8 or more from the walk goal on either axis is routed
	# to afresh, and he has ARRIVED when he is within 0x118 of the goal on
	# both axes — then the duel starts (FUN_0051e150 mode 0) from where the
	# two of them stand, and its own come-on (§6) closes the last 0x13b.
	# The clock: on its 64th turn the close-in answers 2 and the target is
	# DROPPED; a failed plan (the cant-get-there bit, answer 3) drops it at
	# once (§25.2, combat.md 23.4). A target in a melee is closed on at the
	# MELEE's point, as sub-state 1 does (`+0x72` is the melee thing).
	var fresh_target := false
	if not is_same(p.get("atk_who"), t):
		fresh_target = true
		p["atk_who"] = t
		p["atk_cl"] = {"close_fresh": true, "t70": APPROACH_TURNS,
			"goal": Vector2i(-1, -1)}
	# SUB-STATE 2's FOOTPRINT TEST (0x51adb3..0x51ae0e), before the close-in:
	# on the fresh turn and one turn in four (a byte test of +0x2e against 3), a
	# target standing on a building footprint (`cell & 0x200`, a SHAPES
	# marker cell) sends the attack to SUB-STATE 6 (0x51aead) — walk to
	# that building's door, then duel MODE 2: both onto the front point and
	# the defender thrown out of the door (combat.md §21.3, §22.1). Without
	# it a mode-0 duel started ON the footprint, and the first blow's knock
	# ran the thrown physics' footprint step-back (FUN_004e9be0, 8 units
	# per axis until the cell clears) in ONE turn: a man hammering inside a
	# hut crossed its 3x3 marker region in a single frame — "teleporting
	# through the wall" (play test, level 2002, 2026-10-25). The
	# firewarrior never duels (`_engage`), so his attack keeps its path.
	if (fresh_target or (int(p.get("phase", 0)) & 3) == 0) and states != null \
			and int(p["subtype"]) != Person.M_PERSON_SUPER_WARRIOR:
		var tb := _bld_at(int(t["gx"]), int(t["gy"]))
		if tb >= 0:
			var c = p.get("acmd")
			if c == null:
				# An attack with no command record (set by a host): a 0x15
				# round himself, complete, since sub-state 0's gate and pick
				# read its square after a drop (the bare record crashed
				# command_gate on `rx`).
				var sr := scan_radius(p, 1)
				c = {"type": 0x15, "flags": 0, "auto": true,
					"hx": (int(p["gx"]) * 2) & 0xfe, "hy": (int(p["gy"]) * 2) & 0xfe,
					"rx": sr, "ry": sr}
			p["attack"] = null
			p.erase("acmd")
			p.erase("atk_who")
			p.erase("atk_cl")
			states.begin_footprint(p, c, t, tb)
			events.append({"kind": "footprint_attack", "person": p, "target": t,
				"building": tb})
			return
	# A target who has joined a MELEE is still closed on as a PERSON: the
	# engine looks at his fight only when the close-in answers (below).
	var aim: Variant = t
	var cl: Dictionary = p["atk_cl"]
	var r := AttackStates.close_live(self, p, cl, aim, AttackStates.CLOSE_R,
		func(q: Dictionary, pt: Vector2i) -> bool: return route_point(q, pt), Callable())
	# Ours: the failed-walk state 0x21 ends it too (our planner can fail
	# into it from a re-route the close-in did not ask for).
	if r == 0 and int(p["state"]) == CANT_GET_THERE_STATE:
		r = 3
	if r == 2 or r == 3:
		var why := "cant_get_there" if r == 3 else (
			"approach_timeout" if int(cl["t70"]) == 0 else "target_gone")
		approach_drops += 1
		if not redo_pick(p, p.get("acmd")):
			p["attack"] = null
			p.erase("atk_who")
			p.erase("atk_cl")
		events.append({"kind": "attack_done", "person": p, "why": why})
		return
	if r == 0:
		# 0x51ae2e..0x51ae9e: still walking, his goal inside 0x118 on both
		# axes and the target in ANY fight -> sub-state 8 (wait by it; its
		# first turn re-picks at once when that fight is not a duel).
		if fight_of(t) != null and states != null \
				and int(p["subtype"]) != Person.M_PERSON_SUPER_WARRIOR:
			var cg: Vector2i = cl["goal"]
			var cu := close_pos(p)
			if absi(Phys.fx(cg.x) - Phys.fx(cu.x)) < AttackStates.APPROACH_NEAR \
					and absi(Phys.fy(cg.y) - Phys.fy(cu.y)) < AttackStates.APPROACH_NEAR:
				p["duel_wait"] = {"who": t, "t70": DUEL_WAIT_TURNS, "fresh": true}
				return
		# With no host to walk him (the headless tests), he steps straight at
		# the goal at his walking speed — a stand-in for the engine walker.
		if not walk_pt.is_valid():
			var hg: Vector2i = cl["goal"]
			_ensure_pos(p)
			_step_toward(p, hg.x, hg.y)
		return
	_engage(p, t)


# FUN_004e9d80 (route and go) or, with `straight`, FUN_004e9dd0 (steer straight,
# no route) to an engine POINT, for the attack command's walks: the close-in's
# routes and the clicked attack's walk and chase. Main walks him on the engine
# walker aimed at the point itself (`walk_pt`) and answers whether the plan
# failed (`+0x10 & 0x10000000`). With no host (the headless tests) it is the old
# `walk` event to the point's cell, which carries the point too.
var walk_pt: Callable = Callable()          # (p, pt: Vector2i, straight: bool) -> bool
var approach_routes := 0                    # routes asked for, for the logs and --tick-prof


# (p) -> bool: p sits in a vehicle and is not its driver (seat 0).
var seated_passenger: Callable = Callable()


func route_point(p: Dictionary, pt: Vector2i, straight := false, r := 0) -> bool:
	approach_routes += 1
	# The walk's own end: the close-in's 0x118 box unless the arm's arrival box
	# is tighter (the door, a plan, a waiting spot: 0x70) — Main reads `atk_r`.
	if r > 0:
		p["atk_r"] = r
		p["atk_r_fresh"] = true      # this walk's own box: Main keeps it through the order
	else:
		p.erase("atk_r")
		p.erase("atk_r_fresh")
	# FUN_004e9d80 is a route REQUEST: it writes the walker's goal and waypoint
	# and moves nobody. A seated PASSENGER (+0x0c & 0x4000 from the boarding)
	# is frozen by the physics (0x4e6d17) and his request is read by nothing,
	# so he keeps his seat; only the DRIVER's goal is read by the vehicle,
	# which carries him toward it (firewarrior.md 6.5a).
	if seated_passenger.is_valid() and bool(seated_passenger.call(p)):
		return (int(p.get("flags2", 0)) & AttackCommand.FLAG_PLAN_FAILED) != 0
	var q := Vector2i(pt.x & 0xffff, pt.y & 0xffff)
	if walk_pt.is_valid():
		return bool(walk_pt.call(p, q, straight))
	# Every walk start clears the failed-plan bit (FUN_004e9e80); with no
	# planner nothing sets it again.
	p["flags2"] = int(p.get("flags2", 0)) & ~AttackCommand.FLAG_PLAN_FAILED
	events.append({"kind": "walk", "person": p, "gx": (q.x >> 9) & 127,
		"gy": (q.y >> 9) & 127, "x": q.x, "y": q.y, "straight": straight})
	return false


const DUEL_WAIT_TURNS := 8          # a 16-bit store of 8 to +0x70 at 0x51b086


# One turn of SUB-STATE 8, wait by a duel (FUN_0051a2a0 0x51b071..0x51b0e2,
# the re-pick 0x51bba6..0x51bc8f). DECODED:
#   target health `+0x6e` < 1                      -> drop (0x51b076)
#   fresh: +0x70 = 8, +0x76 &= ~0x10, speed +0x5f = 0
#   the idle fidget FUN_004d4da0(p, 8)
#   repick = target's `+0x9d` is not a subtype-9 fight (0x51b0a8..0x51b0c7)
#   FUN_004391a0: `--+0x70 == 0` -> repick too  (0x439224)
#   repick: {0x15, own half-cell & 0xfefe, rx = ry = FUN_0051ff60(p) & ~1,
#            flags 0} through FUN_0051c3c0 with p4 = 0; a hit takes over
#            (sub-state from the kind, +0x89, fresh), none -> drop.
# The flags byte 0 means no buildings or plans (`bpass`) and no chase. A duel
# that has turned into a melee is a J candidate, ahead of any person in the
# same band, so the wait normally ends in a JOIN; one still in its duel is a
# P candidate again (the duel does not hide him, 0x51ebc1), and the walk back
# to him re-enters this wait. Returns true when the attack is over or this
# turn is spent waiting; false to carry on with `p["attack"]` (a new pick).
func _duel_wait_turn(p: Dictionary, t: Dictionary) -> bool:
	var w: Dictionary = p["duel_wait"]
	if not is_same(w["who"], t):
		p.erase("duel_wait")        # an own-cell re-pick moved him on
		return false
	if int(t["health"]) < 1 or bool(t.get("dead", false)):
		p.erase("duel_wait")
		p["attack"] = null
		events.append({"kind": "attack_done", "person": p, "why": "duel_target_dead"})
		return true
	if bool(w.get("fresh", false)):
		w["fresh"] = false
		events.append({"kind": "halt", "person": p})     # +0x5f = 0 (no halt: his bank stays)
	# The fidget FUN_004d4da0(p, 8), then FUN_004391a0: a random heading every
	# 32 turns — the routine's draws, in its order (combat.md §27.7).
	if states != null:
		states._fidget(p, DUEL_WAIT_TURNS)
	var tf = fight_of(t)
	var repick := tf == null or String(tf["kind"]) != "duel"
	if (int(p.get("phase", 0)) & 0x1f) == 0 and people != null:
		p["facing"] = int(people.rand()) & 0x7ff
	w["t70"] = int(w["t70"]) - 1
	if int(w["t70"]) == 0:
		repick = true
	if not repick:
		return true
	p.erase("duel_wait")
	var g0: Variant = (p.get("atk_cl", {}) as Dictionary).get("goal", null)
	var gx := int(p["gx"])
	var gy := int(p["gy"])
	var r := scan_radius(p, 1) & ~1
	var c := {"type": 0x15, "flags": 0, "hx": (gx * 2) & 0xfe, "hy": (gy * 2) & 0xfe,
		"rx": r, "ry": r}
	var pick := _pick_square(p, c)
	var k := int(pick["kind"])
	var t2: Variant = null
	if k == 1 or k == 2:
		store_claim(pick["view"])
		attack_roll(p)                  # FUN_00520300 (0x51bc70)
		t2 = _melee_person(pick["view"]["ref"]) if k == 1 else pick["view"]["ref"]
	if t2 == null:
		# 0x51bc8e: none -> DROP; the scan's 0x15 runs its first turn again.
		if not redo_pick(p, p.get("acmd")):
			p["attack"] = null
		events.append({"kind": "attack_done", "person": p, "why": "duel_wait_none"})
		return true
	if k == 1 and states != null:
		_to_melee(p, t2, pick["view"]["ref"])
		# The hit only writes the sub-state (1) and the fresh bit; the
		# executor returns (0x51bb9a) and sub-state 1 first runs in his NEXT
		# think - its +0x70 is still the wait's on the turn of the hit
		# (fight_whole `warrior_2braves` turn 15).
		if p.get("atk") is Dictionary:
			p["atk"]["hold"] = true
		_resume_steer(p, g0)
		return true
	p["attack"] = t2
	p.erase("atk_who")             # a fresh sub-state: the approach clock restarts
	events.append({"kind": "attack", "person": p, "target": t2})
	# ...and for a person (kind 2) likewise: sub-state 2 starts fresh in his
	# next think (the executor's epilogue, 0x51bc93..), not this one.
	_resume_steer(p, g0)
	return true


# The re-pick's roll (FUN_00520300 -> FUN_004d4f40) gives a standing waiter a
# speed again; the exe's person physics then carries him on toward his steer
# point +0x4f (the wait's walk goal) at the top of his next think, before the
# new sub-state's first turn routes him anew. Ours: the walker, resumed toward
# that goal at the rolled speed (fight_whole `warrior_2braves` turns 11, 16).
func _resume_steer(p: Dictionary, goal: Variant) -> void:
	if goal is Vector2i and (goal as Vector2i).x >= 0 and not bool(p.get("ordered", false)) \
			and int(p.get("atk_spd", 0)) > 0:
		route_point(p, goal)


# FUN_0051fce0 keeps a clicked 0x1c while its target lives: when the attack's
# sub-state machine drops, sub-state 0 starts again fresh — the click walk to
# the target and a pick (combat.md §16.3).
func resume_clicked(p: Dictionary, res: Dictionary) -> void:
	var t = res.get("target")
	if t == null or bool(t.get("dead", false)) or int(t.get("health", 0)) < 1:
		return
	if int(p.get("fight", 0)) != 0 or p.get("attack") != null or p.has("atk"):
		return
	var cmd: Dictionary = res["cmd"]
	cmd["first"] = true
	cmd["picked"] = false
	cmd.erase("s12")
	p["attack"] = t
	p["acmd"] = cmd
	events.append({"kind": "attack", "person": p, "target": t})


# FUN_0051c3c0 over one square, with no gate and no fallback: the pick the
# sub-states call directly.
func _pick_square(p: Dictionary, cmd: Dictionary) -> Dictionary:
	var me := view_person(p)
	var sc := live_scene(p, Callable(), true)
	var centre := Vector2i(((int(cmd["hx"]) & 0xfe) >> 1), ((int(cmd["hy"]) & 0xfe) >> 1))
	return _c3c0(p, me, cmd, sc, centre)


# Cheap precheck for the own-cell re-pick (it runs for every attacker every
# fourth turn): is there anything on his cell the pick could take?
func own_cell_any(p: Dictionary) -> bool:
	var gx := int(p["gx"])
	var gy := int(p["gy"])
	if _melee_here(gx, gy):
		return true
	var occ = people.cell_people(gx, gy)
	if occ != null:
		for q in occ:
			if not is_same(q, p) and is_target(p, q):
				return true
	return false


# 0x51a7f7..0x51a8d7. `{0x15, own half-cell, rx = ry = 0}` through
# FUN_0051c3c0 on turns where `+0x2e & 3 == 0`; a hit OVERWRITES the target
# (kind 1 a melee he can join, 2 a person; a building or plan answer is left
# to the scan). Returns the target to carry on with.
func _repick_own_cell(p: Dictionary, t: Dictionary) -> Dictionary:
	if (int(p["phase"]) & 3) != 0:
		return t
	var gx := int(p["gx"])
	var gy := int(p["gy"])
	if not own_cell_any(p):
		return t
	var cmd := {"type": 0x15, "flags": 0, "hx": (gx * 2) & 0xfe, "hy": (gy * 2) & 0xfe,
		"rx": 0, "ry": 0}
	var pick := command_pick(p, cmd)
	var k := int(pick["kind"])
	if k != 1 and k != 2:
		return t
	store_claim(pick["view"])
	# ANY hit rewrites the target and the sub-state, FRESH, and rolls
	# (0x51a8ae..0x51a8c9: no "same target" test; combat.md §27.7).
	attack_roll(p)
	var t2 = _melee_person(pick["view"]["ref"]) if k == 1 else pick["view"]["ref"]
	if t2 == null:
		return t
	if k == 1 and states != null and int(p["subtype"]) != Person.M_PERSON_SUPER_WARRIOR:
		_to_melee(p, t2, pick["view"]["ref"])     # SUB[1] = 1
		return {}
	# Sub-state 2's fresh arm (0x51ad92..0x51adb0) reads the 0x40000000 the
	# hit set: `+0x72 = t`, `+0x70 = 0x40`, the bit cleared. It does NOT set
	# the close-in's entry mark `+0x76 & 0x10` - only the command start
	# FUN_00432df0 does (0x4333f6), and the first close-in spent it - so the
	# close-in after a re-pick neither rolls nor re-routes on entry: it walks
	# on toward the old goal until the target drifts out of its box (combat.md
	# §29.3, fight_whole `brave_1v1` turn 3).
	var cl0 = p.get("atk_cl")
	var was_fresh := false
	var goal0 := Vector2i(-1, -1)
	if cl0 is Dictionary:
		was_fresh = bool(cl0.get("close_fresh", false))
		goal0 = cl0.get("goal", goal0)
	p["atk_who"] = t2
	p["atk_cl"] = {"close_fresh": was_fresh, "t70": APPROACH_TURNS, "goal": goal0}
	if is_same(t2, t):
		return t
	p["attack"] = t2
	events.append({"kind": "attack", "person": p, "target": t2})
	return t2


func _melee_here(gx: int, gy: int) -> bool:
	return not melees_at(gx, gy).is_empty()


# The melee things standing on a cell — its thing list's type-10 subtype-8
# entries, in creation order. Cached per turn; every write of a melee's
# position or of the list drops the cache (`_melees_moved`).
func melees_at(gx: int, gy: int) -> Array:
	if melees.is_empty():
		return []
	if _melee_cells_turn != _turn_no:
		_melee_cells_turn = _turn_no
		_melee_cells.clear()
		for f in melees:
			var k := (((int(f["y"]) >> 9) & 127) << 7) | ((int(f["x"]) >> 9) & 127)
			if not _melee_cells.has(k):
				_melee_cells[k] = []
			(_melee_cells[k] as Array).append(f)
	return _melee_cells.get(((gy & 127) << 7) | (gx & 127), [])


func _melees_moved() -> void:
	_melee_cells_turn = -1


# =============================================================================
# THE CLICKED ATTACK (0x1c) BEFORE ITS PICK — combat.md §15..§16
# =============================================================================

# The click command for a person told to attack `t`: stored on the person, read
# by _approach_all. Call it wherever `p["attack"] = foe` is set for a CLICK
# (Main._order_selection); a scan's hit builds its own (0x15).
static func clicked_command() -> Dictionary:
	return {"type": AttackCommand.CMD_ATTACK_THING, "flags": 0, "hx": 0, "hy": 0,
		"rx": 0, "ry": 0, "first": true}


func _upos_of(q: Dictionary) -> Vector2i:
	return unit_pos(q)


# The target as FUN_0051bf10 reads him.
func chase_target(t: Dictionary) -> Dictionary:
	var u := close_pos(t)
	var door: Variant = null
	var bid := _bld_at(int(t["gx"]), int(t["gy"]))
	if bid >= 0:
		door = _door(bid)
	var afloat := false
	if world != null:
		afloat = (int(world.terrain_class_flags(int(t["gx"]), int(t["gy"]))) & 2) != 0
	return {"x": u.x, "y": u.y, "hp": int(t["health"]),
		# +0x10 & 0x400 is AIRBORNE (combat.md 16.5): thrown, in a whirlwind (state
		# 0x18), or in a boarding hop (Vehicles sets `hop` for its length).
		"airborne": bool(t.get("thrown", false)) or int(t["state"]) == 0x18
			or int(t.get("hop", 0)) > 0,
		"aboard": int(t.get("held", 0)) != 0 or int(t.get("veh", 0)) != 0,
		# FUN_0044f980 at his engine position (the class record's sub-cell mask).
		"on_land": world == null or PopWorld.class_land_at(_cls(int(t["gx"]), int(t["gy"])), u.x, u.y),
		"afloat": afloat, "door": door}


# One turn of sub-state 12 for a clicked attack (combat.md 16.2). Falls back to
# the pick (sub-state 0) when the target lands, dies or 7 turns pass.
func _sub12_turn(p: Dictionary, t: Dictionary, cmd: Dictionary) -> void:
	var st: Dictionary = cmd["s12"]
	var u := unit_pos(p)
	var tv := unit_pos(t)
	st["turn"] = int(p["phase"])
	st["x"] = u.x
	st["y"] = u.y
	var view := chase_target(t)
	var target := {"dead": bool(t.get("dead", false)), "type": 1, "hp": int(view["hp"]),
		"air": bool(view["airborne"]), "x": tv.x, "y": tv.y}
	var halt := func() -> void:
		events.append({"kind": "halt", "person": p})
	AttackStates.sub12_wait(st, target, halt)
	if int(st["f5d"]) != 0 or int(st["f57"]) != 0:
		p["facing"] = int(st["f5d"])
	if int(st["sub"]) == 0:
		cmd.erase("s12")


# One pick turn of a clicked attack that has not been picked yet. Returns true
# once the gate has opened (the command carries on as an ordinary approach),
# false while he is still closing, waiting, or has been told to stop.
func _clicked_turn(p: Dictionary, t: Dictionary, cmd: Dictionary, key := "acmd") -> bool:
	var first := bool(cmd.get("first", true))
	var first_roll := false
	var u := close_pos(p)
	if first:
		cmd["first"] = false
		var tv := close_pos(t)
		var res := click_dest_for(p, t)
		cmd["door"] = int(res["ret"]) == 2
		cmd["goal"] = Vector2i(int(res["x"]), int(res["y"]))
		# FUN_004e9d80(p, &dest) at 0x51a3e0: routed to the POINT (the target,
		# or the door of the building he stands on).
		route_point(p, cmd["goal"])
		first_roll = true
		# The thing command's key: cmd[6..9] is the thing id, so a group sent at
		# one enemy shares an entry.
		cmd["key"] = int(t.get("thing", 0))
		cmd["hx"] = tv.x >> 8
		cmd["hy"] = tv.y >> 8
	elif (int(p["phase"]) & 3) != 0:
		return false
	if first_roll and int(p["subtype"]) != Person.M_PERSON_SUPER_WARRIOR \
			and not command_gate(p, cmd, t):
		attack_roll(p)                  # 0x51a3fb: the first turn, the gate shut
	var goal: Vector2i = cmd.get("goal", u)
	var me := {"x": u.x, "y": u.y, "goal": goal, "turn": int(p["phase"]),
		"plan_failed": (int(p.get("flags2", 0)) & AttackCommand.FLAG_PLAN_FAILED) != 0,
		"sub": int(p["subtype"]), "indoors": (int(p.get("flags", 0)) & 0x800) != 0}
	var ch := AttackCommand.chase(chase_target(t), me)
	if bool(ch["drop"]):
		# FUN_004ea460, then `and [edi+0x10], 0xefffffff` (0x51c0f1).
		p["flags2"] = int(p.get("flags2", 0)) & ~AttackCommand.FLAG_PLAN_FAILED
	for a in ch["acts"]:
		cmd["goal"] = Vector2i(int(a["x"]), int(a["y"]))
		# "route" is FUN_004e9d80, "steer" FUN_004e9dd0 (straight at him, the
		# route dropped) — both at the POINT.
		route_point(p, cmd["goal"], String(a["do"]) == "steer")
	match int(ch["ret"]):
		1:
			p["attack"] = null
			p.erase(key)
			events.append({"kind": "attack_done", "person": p})
			return false
		2:
			# Sub-state 12 (AttackStates.sub12_wait): stand and face him while he
			# is airborne; the wait runs from the next turn (_approach_all, or
			# FireWarriors' clicked turn).
			cmd["s12"] = {"sub": 12, "f0c": AttackStates.ENTER_BIT | 0x80, "turn": 0,
				"t70": 0, "f76": 0, "f35": 0, "a8": 0, "f57": 0, "f5d": 0, "f26": 0,
				"x": 0, "y": 0, "halts": 0}
			return false
	# The charge cry (a non-firewarrior's pick turns): how far his walk goal is
	# from where he stands.
	if int(p["subtype"]) != Person.M_PERSON_SUPER_WARRIOR:
		charge.track(p, int(cmd.get("key", 0)),
			SpellRange.distance(goal.x, goal.y, u.x, u.y))
	if command_gate(p, cmd, t):
		cmd["picked"] = true
		# The pick hit (0x51a668): FUN_00520300 — the roll, then the disembark
		# towards the target for a man aboard (combat.md §27.7).
		if int(p["subtype"]) != Person.M_PERSON_SUPER_WARRIOR:
			attack_roll(p)
			pick_disembark(p, cmd, t)
		return true
	return false


# FUN_0051c110 for a clicked person, over the live footprints and ground.
func click_dest_for(p: Dictionary, t: Variant) -> Dictionary:
	var thing: Variant = null
	if t != null and not bool(t.get("dead", false)) and int(t.get("health", 1)) > 0:
		thing = unit_pos(t)
	var footprint := func(cx: int, cy: int) -> Variant:
		var bid := _bld_at(cx, cy)
		return bid if bid >= 0 else null
	var door := func(bid) -> Vector2i: return _door(int(bid))
	var blocked := func(cx: int, cy: int) -> bool:
		return walk_blocked(p, cx, cy)
	return AttackCommand.click_dest(false, 0, 0, 0, 0, unit_pos(p), thing, footprint, door,
		blocked)


func _still_target(p: Dictionary, t: Dictionary, occupant_ok := false) -> bool:
	var f = fight_of(t)
	if f != null and String(f["kind"]) == "melee":
		return melee_slot(f, p) >= 0
	return is_target(p, t, occupant_ok)


# The tail of FUN_0051a2a0: join the target's melee (target kind 1, from
# FUN_0051c3c0) or start a duel with him (FUN_0051e150, mode 0).
func _engage(p: Dictionary, t: Dictionary) -> void:
	var f = fight_of(t)
	p["attack"] = null
	# A FIREWARRIOR reaches here only from his clicked attack's kind-1 pick (the
	# target was in a melee, FUN_0051c3c0 0x51c491 -> sub-state 1, the join).
	# Sub-state 1 never duels: a melee that is gone drops the target and the
	# command restarts at sub-state 0 (FireWarriors' clicked turn).
	if int(p["subtype"]) == Person.M_PERSON_SUPER_WARRIOR \
			and (f == null or String(f["kind"]) != "melee"):
		p.erase("acmd")
		if firewarriors != null:
			firewarriors.restart_clicked(p, t)
		return
	# He keeps the attack command (0x15) through the fight he starts or joins:
	# no melee or duel path retires a command (Person.command_type). Record
	# WHICH fight, so a later fight he is merely dragged into does not count.
	if f != null and String(f["kind"]) == "melee":
		if states != null and int(p["subtype"]) != Person.M_PERSON_SUPER_WARRIOR:
			# 0x51ae5e: arrived, and he is in a melee -> DROP; the next call's
			# first-turn pick takes the melee as kind 1 (sub-state 1).
			p["attack"] = t
			if not redo_pick(p, p.get("acmd")):
				_to_melee(p, t, f)
			return
		join_melee(f, p)
		p["cmd_fight"] = int(p.get("fight", 0))
		return
	if f != null:
		# SUB-STATE 8 — WAIT BY A DUEL (0x51b071, entered from sub-state 2's
		# arrival when the target's `+0x9d` names a subtype-9 fight). He keeps
		# the target and stands; `_duel_wait_turn` re-picks round himself when
		# the duel is over (it usually became a melee, which the pick then
		# joins) or after 8 turns. Ours used to drop the attack here, so a
		# friend arriving at a duel walked off and never joined the fight.
		p["attack"] = t
		p["duel_wait"] = {"who": t, "t70": DUEL_WAIT_TURNS, "fresh": true}
		return
	var ac = p.get("acmd")
	var d = start_duel(p, t)
	if d != null:
		p["cmd_fight"] = int(d["id"])
		if ac != null and bool(ac.get("auto", false)):
			p["atk_re"] = ac            # the 0x15 outlives the duel (`_approach_all`)


# Hand an attack whose target is in a melee to SUB-STATE 1 (AttackStates): a
# clicked 0x1c comes back when the machine drops (FUN_0051fce0 keeps it).
func _to_melee(p: Dictionary, t: Dictionary, f: Dictionary) -> void:
	var mc = p.get("acmd")
	if mc == null:
		var msr := scan_radius(p, 1)
		mc = {"type": 0x15, "flags": 0, "auto": true,
			"hx": (int(p["gx"]) * 2) & 0xfe, "hy": (int(p["gy"]) * 2) & 0xfe,
			"rx": msr, "ry": msr}
	var resume = null
	if int(mc["type"]) == AttackCommand.CMD_ATTACK_THING:
		resume = {"target": t, "cmd": mc}
	p["attack"] = null
	p.erase("acmd")
	p.erase("atk_who")
	p.erase("atk_cl")
	p.erase("duel_wait")
	states.begin_melee(p, mc, f, resume)
	events.append({"kind": "melee_attack", "person": p, "target": t})


# FUN_004d4f40 for the attack command (combat.md §27.7): one draw of the game
# RNG, his walking speed. `atk_spd` is what the engine walker's start reads in
# place of a roll of its own (Main._ew_begin), so an attack draws where the
# routine draws and nowhere else.
func attack_roll(p: Dictionary) -> void:
	if people == null or not people.has_method("roll_entry_speed") \
			or not people.SCATTER_WALK.has(int(p["subtype"])):
		return
	var v := int(people.roll_entry_speed(p))
	attack_rolls += 1
	p["atk_spd"] = v
	# ...and FUN_004d4f40 puts him on his walk animation (0x4d4fb6..: action
	# row 5, 1 under a load), which is not a stand bank, so the duel wait's
	# fidget on its next turn sets the stand animation and draws nothing
	# (FUN_004d4da0 0x4d4daa; fight_whole `warrior_2braves` turn 11).
	p["abank"] = AttackStates.BANK_WALK
	p.erase("atk_anim")
	if bool(p.get("ew", false)):
		p["speed"] = v


# FUN_00520300's tail for anyone but a firewarrior: the DISEMBARK towards the
# command's point (FUN_004389c0, FUN_00435550(p, &pt, 1); combat.md §27.7).
func pick_disembark(p: Dictionary, cmd: Dictionary, thing = null) -> void:
	if vehicles == null or int(p["subtype"]) == Person.M_PERSON_SUPER_WARRIOR \
			or not vehicles.has_method("disembark_toward"):
		return
	if int(p.get("veh", 0)) == 0 and int(p.get("held", 0)) == 0:
		return
	var pt := Vector2i(((int(cmd.get("hx", 0)) & 0xfe) + 1) << 8,
		((int(cmd.get("hy", 0)) & 0xfe) + 1) << 8)
	if thing != null:
		pt = unit_pos(thing)
	vehicles.disembark_toward(p, pt, true)


# A pick's building (kind 3) is sub-state 3, which lives in BuildingAttack.
func start_building_attack(p: Dictionary, id: int) -> void:
	if building_attack != null:
		building_attack.start(p, id, BuildingAttack.CMD_ATTACK)


# A DROP of the scan's 0x15 (combat.md §27.8): the command is not retired.
# Sub-state 0 runs its first turn again — the walk back to the command's
# square, the pick over it, the retry round himself — as an AttackStates
# machine. False when this is not such a command (the caller ends the attack).
func redo_pick(p: Dictionary, cmd, hold := true) -> bool:
	if states == null or cmd == null or not (cmd is Dictionary) \
			or not bool(cmd.get("auto", false)) or bool(p.get("dead", false)) \
			or int(p["subtype"]) == Person.M_PERSON_SUPER_WARRIOR:
		return false
	# A host's bare record (no square): there is nothing to pick over.
	if not (cmd.has("hx") and cmd.has("hy") and cmd.has("rx") and cmd.has("ry")):
		return false
	if not cmd.has("flags"):
		cmd["flags"] = 0
	p["attack"] = null
	p.erase("acmd")
	p.erase("atk_who")
	p.erase("atk_cl")
	p.erase("duel_wait")
	p.erase("atk_re")
	states._begin(p, cmd, true)
	if hold:
		p["atk"]["hold"] = true         # a drop: the first turn is the NEXT call's
	return true


# THE 0x15's END WRITES +0x68 (combat.md 29.3, DECODED). The executor
# FUN_00432590, on a handler that answers "done" (0x432a5d -> 0x432a65), reads
# the finished command's type flags (`0x5a7dca + 0x16 * type`, 0x00f03820 for
# 0x15): no 0x100 ("keep +0x68"), but 0x20, so FUN_004389c0 gives the command's
# own point — flag 0x800: the half-cell pair at `cmd+6`, rebuilt as
# `((b & 0xfe) + 1) << 8`, a cell centre — and FUN_00432520 moves it to the
# DOOR of a building whose marker stamp (`cell[+1] & 2`) is on that cell
# (FUN_004044b0), then FUN_00402e70 stores it in +0x68 as that cell's centre
# (0x432b4f; oracle `cmd_end_dest`, 1,500 cases). The scan
# filled `cmd+6` with the scanner's own cell (`(x >> 8) & 0xfe`, 0x51e616..
# 0x51e62e), which ours carries as the command's `hx`/`hy`. State 17's entry
# then walks him to the first standable cell round it (Idle.idle_dest_cell).
# `idle_dest` is ours for +0x68 (Construction sets it for command 6).
func rest_from_command(p: Dictionary, cmd) -> void:
	var pt = cmd_end_dest(cmd, buildings)
	if pt is Vector2i:
		p["idle_dest"] = pt


# The point itself, or null for a command that leaves +0x68 alone here (only
# the 0x15 is carried; command 6 has 0x100, "keep", and is Construction's).
static func cmd_end_dest(cmd, bldgs) -> Variant:
	if not (cmd is Dictionary) or int(cmd.get("type", 0)) != 0x15 \
			or not cmd.has("hx") or not cmd.has("hy"):
		return null
	var pt := Vector2i((((int(cmd["hx"]) & 0xfe) + 1) << 8) & 0xffff,
		(((int(cmd["hy"]) & 0xfe) + 1) << 8) & 0xffff)
	if bldgs != null:
		var bid: int = bldgs.marker_building_on_cell((pt.x >> 9) & 127, (pt.y >> 9) & 127)
		var b = bldgs.get_building(bid) if bid >= 0 else null
		if b != null:
			var dp: Vector2i = bldgs.door_units(b)
			if dp.x >= 0:
				pt = dp
	# FUN_00402e70 stores it as its cell's centre (`& 0xfe00 | 0x100`).
	return Vector2i((pt.x & 0xfe00) | 0x100, (pt.y & 0xfe00) | 0x100)


# =============================================================================
# THE DUEL — FUN_0051e150 (create), FUN_00518630 (think)
# =============================================================================

# `mode` is FUN_0051e150's third argument. 0 is the open-field duel. 1 is the
# fight at a building's door that the building attack starts when it pulls an
# occupant out (0x51b351 sets the mode byte to 1; FUN_0051e150 at 0x51bcfb): both sides go to sub-state 3
# and the duel records the building on the DEFENDER's cell (`+0x68`,
# 0x51e28c) — the one he was pulled out of. Mode 2 (an attack on a person who
# stands on a footprint, attack sub-state 6) sends both onto the building's
# front point first (sub-states 1 and 2), then runs mode 1's door throw.
func start_duel(a: Dictionary, b: Dictionary, mode := 0, bldg := -1) -> Variant:
	if int(b.get("fight", 0)) != 0 or int(a.get("fight", 0)) != 0:
		return null
	_ensure_pos(a)
	_ensure_pos(b)
	# The duel thing is created AT THE DEFENDER (`push param_2 + 0x3d` into
	# FUN_004ed8a0) and nothing in its think moves it.
	var f := {"kind": "duel", "id": _next_id, "a": a, "b": b, "age": 0,
		"x": int(b["px"]), "y": int(b["py"]), "mode": mode}
	if mode == 1 or mode == 2:
		var on := -1
		if buildings != null:
			on = int(buildings.building_on_cell(int(b["gx"]), int(b["gy"])))
		f["bldg"] = on if on >= 0 else bldg
	_next_id += 1
	duels.append(f)
	for p in [a, b]:
		leave_for_fight(p)
		people.set_state(p, STATE_DUEL)
		p["fight"] = int(f["id"])
	if mode == 1:
		# 0x51e262..0x51e27f: both to sub-state 3.
		_sub(a, 3)
		_sub(b, 3)
	elif mode == 2:
		# Both to sub-state 1: walk to the building's front point (22.1).
		_sub(a, 1)
		_sub(b, 1)
	else:
		# Mode 0, 0x51e241: the attacker comes on, the defender waits.
		_sub(a, 5)
		_sub(b, 4)
	events.append({"kind": "duel", "fight": f})
	_duel_turn(f)                 # 0x51e2ca — once, immediately
	# 0x51e2dd: FUN_00431ea0(duel, +0x6e attacker's tribe, +0x6f defender's,
	# 1) — the BATTLE ALERT. Main hands it to Messages.battle_alert with the
	# local player's camera.
	events.append(battle_alert(int(f["x"]), int(f["y"]), int(a["owner"]),
		int(b["owner"]), SUB_BATTLE))
	return f


# The engine's FUN_00431ea0 call, as an event: the fight thing's position, its
# two tribes in the engine's argument order, and the sub-kind (1 a duel or new
# melee, 2 a preacher's catch, 3 a fireball landing). Who gets told, and
# whether at all, is the message pool's business (sim/Messages.gd).
const SUB_BATTLE := 1
const SUB_PREACH := 2
const SUB_FIREWARRIOR := 3

static func battle_alert(x: int, y: int, tribe_a: int, tribe_b: int, sub: int) -> Dictionary:
	return {"kind": "battle_alert", "x": x & 0xffff, "y": y & 0xffff,
		"a": tribe_a, "b": tribe_b, "sub": sub}


func _sub(p: Dictionary, s: int) -> void:
	p["state_sub"] = s
	p["fenter"] = true            # +0x0c |= 0x40000000


func _entering(p: Dictionary) -> bool:
	if bool(p.get("fenter", false)):
		p["fenter"] = false
		return true
	return false


func _duel_valid(f: Dictionary) -> bool:
	var a: Dictionary = f["a"]
	var b: Dictionary = f["b"]
	for p in [a, b]:
		if bool(p.get("dead", false)) or int(p.get("fight", 0)) != int(f["id"]):
			return false
	return int(a["owner"]) != int(b["owner"])


# FUN_004d5010 (0x4d5027): the duel's close-in speed, `mc[+6] + rng %
# max(mc[+6] >> 2, 1)` - the RUN speed (110 brave, 64 super warrior), not the
# walk base, and not doubled by Bloodlust (17.6). One draw from the shared RNG.
func duel_run_speed(p: Dictionary) -> int:
	var v: int = int(RUN_SPEED.get(int(p["subtype"]), 110))
	var r := int(people.rand()) if people != null else 0
	return v + r % maxi(v >> 2, 1)


func _duel_turn(f: Dictionary) -> void:
	if not _has_same(duels, f):
		return
	f["age"] = int(f["age"]) + 1
	var a: Dictionary = f["a"]
	var b: Dictionary = f["b"]
	# A fighter can lose his engine position mid-duel (a building exit, a landing
	# and an unload all erase px/py - see Combat.leave_building); every reader
	# below trusts it, so re-derive it from the cell like start_duel does.
	_ensure_pos(a)
	_ensure_pos(b)
	# The mover runs in each fighter's OWN think (0x4d32d6), and where that
	# think comes depends on the mode: with `fights_first` (Main) the duel list
	# ticks before the main pass, so his mover runs AFTER this think, in his
	# slot of People.turn (`person_motion`); in the staged order the fights
	# tick after the people, so it runs here, before the state switch.
	var has_mover := _motion_here(a)
	_motion_here(b)
	var abort := not _duel_valid(f)
	var to_melee := false
	if not abort:
		for side in range(2):
			var me: Dictionary = a if side == 0 else b
			var him: Dictionary = b if side == 0 else a
			if int(me["state"]) != STATE_DUEL:
				abort = true
				break
			match int(me["state_sub"]):
				4:
					# 0x51871b — wait, facing him. +0x70 is set and never
					# counted down on this arm, so the defender waits as long
					# as the duel lasts.
					if _entering(me):
						me["state_timer"] = DUEL_TIMEOUT
						me["fanim"] = "stand"
						stand_still(me)                     # FUN_004d4ee0 (0x518738)
						if states != null:
							me["abank"] = states._stand_bank(me)   # ...on his STAND animation
							me.erase("atk_anim")
						# 0x5187a6..0x5187c2: the route dropped (FUN_004ea460),
						# `+0x0c |= 0x80 | 0x1000` and `+0x57` = the bearing to him
						# — he steers BY HEADING at the man he waits for. Nothing
						# moves him while +0x5f is 0, but the melee's enter rolls
						# a speed and his first mover turn there runs along it.
						# The entry does NOT write +0x5d: the facing follows in
						# his own think, by the person physics' steer step (a
						# snap, or 1/n of the gap under a cheer's +0x7e;
						# fight_whole `warrior_brave` turn 11).
						me["panic_dir"] = bearing(wrap_d(int(me["px"]), int(him["px"])),
							wrap_d(int(me["py"]), int(him["py"]))) & 0x7ff
						me["flags"] = int(me.get("flags", 0)) | 0x1080
						me["fangle"] = true
					# 0x5187c6: EVERY turn on this arm, not just the first, the
					# idle fidget FUN_004d4da0(p, 8) — one draw (rng % 8) while he
					# stands on a stand bank, a second (rng % 3, a cheer) on a
					# zero, none the turn after a cheer (combat.md §29: the whole-
					# fight oracle's defender drew where ours drew nothing).
					if states != null:
						states._fidget(me, 8)
				5, 8:
					# 0x5187e1 — come on: FUN_004d5010's run on entry, then
					# FUN_004e9dd0 at his point every turn (0x518807); the
					# mover walks him there next turn.
					if _entering(me):
						me["state_timer"] = DUEL_TIMEOUT
						me["fanim"] = "run"
						me["duel_run"] = duel_run_speed(me)
						me["speed"] = int(me["duel_run"])
					me["fspeed"] = int(me["duel_run"])
					if has_mover:
						steer_point(me, int(him["px"]), int(him["py"]))
					else:
						_step_toward(me, int(him["px"]), int(him["py"]),
							int(me.get("duel_run", -1)))
					me["state_timer"] = int(me["state_timer"]) - 1
					if int(me["state_timer"]) <= 0:
						abort = true
						break
					if ux(int(me["px"]), int(him["px"])) < DUEL_REACH \
							and uy(int(me["py"]), int(him["py"])) < DUEL_REACH:  # 0x518822
						if int(me["state_sub"]) == 8:
							if int(b["state_sub"]) == 4:
								to_melee = true
						elif int(him["state_sub"]) == 4:
							_sub(a, 6)
				6:
					# 0x51889d — the shove.
					if _entering(me):
						me["fanim"] = "push"
						stand_still(me)                     # `+0x5f = 0` at 0x5188b6
						me["state_timer"] = anim_len(int(me["subtype"]), ACTION_PUSH)
						_face(me, him)
					me["state_timer"] = int(me["state_timer"]) - 1
					if int(me["state_timer"]) == 2:
						_sub(b, 7)
					if int(me["state_timer"]) <= 0:
						events.append({"kind": "sound", "person": me, "event": 0xd})
						_sub(me, 8)
				1, 2, 3:
					# 0x518b30: the building fights. Sub-states 1..3 share a prologue
					# (0x518ba0..0x518be8): the duel's building must still be one,
					# or the duel is over. 1 and 2 are mode 2's walk to the front
					# point and the wait there (combat.md 22.1); 3 is the door
					# throw, which only the DEFENDER's half runs (`local_20 != 0`) -
					# the attacker waits.
					var bd = buildings.get_building(int(f.get("bldg", -1))) \
						if buildings != null else null
					if bd == null:
						abort = true
						break
					match int(me["state_sub"]):
						1:
							if _front_walk_turn(me, bd):
								f["why"] = "front_walk_timeout_" + ("a" if side == 0 else "b")
								abort = true
								break
						2:
							if _front_wait_turn(me, him, a, b, bd):
								f["why"] = "front_wait_timeout"
								abort = true
								break
						3:
							if side == 1:
								_door_throw(a, me, bd)
				7:
					# 0x5189db — thrown (combat.md §6.1).
					if _entering(me):
						me["state_timer"] = THROW_TURNS
						me["fanim"] = "pushed"
						stand_still(me)                     # the knock's physics flies him
						_face(me, him)
						# 0x518a8c..0x518ad0: FUN_004ea460 drops the route, then
						# `+0x0c |= 0x80 | 0x1000` and `+0x57` = that bearing: he
						# steers BY HEADING at his man, and the steer bit survives
						# the flight (the thrown pass skips the steer step), so on
						# his first turn on the ground the person physics SNAPs
						# +0x5d back to +0x57 (fight_whole `warrior_brave` t10).
						me["panic_dir"] = int(me["facing"])
						me["flags"] = int(me.get("flags", 0)) | 0x1080
						me["fangle"] = true
						me["fsteer"] = true
						me.erase("fdest")
						# Two draws, in this order: the angle, then the speed.
						var ang: int = (people.rand() % 0x2aa + int(me["facing"]) + 0x2ab) & 0x7ff
						var spd: int = people.rand() % 100 + 100
						_knock(me, spd, ang)
					elif not fights_first:
						_knock_turn(me)
					if int(me["state_timer"]) > 0:
						me["state_timer"] = int(me["state_timer"]) - 1
						if int(me["state_timer"]) == 0:
							me["fanim"] = "stand"           # FUN_004d4ee0
					elif not bool(me.get("fthrown", false)):
						_sub(me, 4)                         # `+0x0e & 8` clear: on his feet
				_:
					abort = true
					break
	if abort or to_melee:
		_end_duel(f, to_melee)
		if to_melee:
			create_melee(a, b)


# THE KNOCK of duel sub-state 7 and melee sub-state 7 (0x5189f1..0x518b5b,
# 0x519826..0x5198a3): `+0x0c |= 0x2000 | 0x80000` (knocked, thrown physics),
# `+0x10 |= 0x2000`, `+0x14 |= 0x8000000`, and FUN_004e93f0 ADDS the impulse
# to his velocity. The person physics (FUN_004e6d00, at the top of his think)
# then flies / slides him like any thrown person — EnginePhysics.thrown_turn,
# the same law the Blast and the fireball use — and the state waits, after
# its own two-turn `+0x70`, for the thrown bit to clear (a byte test of
# +0xe against 8, 0x518b86 / 0x5198db). `+0x10 & 0x2000` is the landing's
# "stunned in flight" exit (FUN_004e9160 0x4e9293), so getting control back
# does NOT reset him to his default state: he is still a fighter.
func _knock(me: Dictionary, spd: int, ang: int) -> void:
	_ensure_pos(me)
	var v := Phys.impulse(world, int(me["px"]), int(me["py"]), spd, ang) \
		if world != null else offset(ang, spd)
	me["vx"] = int(me.get("vx", 0)) + v.x
	me["vy"] = int(me.get("vy", 0)) + v.y
	if not me.has("vz"):
		me["vz"] = 0
	if not me.has("pz") and world != null:
		me["pz"] = Phys.ground_at(world, int(me["px"]), int(me["py"]))
	me["prestep"] = true                     # +0x0c & 0x2000: the pre-step
	me["fthrown"] = true


# One physics turn of a knocked fighter; clears `fthrown` when he has control.
func _knock_turn(me: Dictionary) -> void:
	if not bool(me.get("fthrown", false)):
		return
	if world == null:
		me["fthrown"] = false
		return
	# ONE thrown bit, ONE physics in the engine (DECODED, combat.md 13.1 /
	# 13.6): the knock (0x5189f1) and a fireball's landing (0x514860..
	# 0x514935) both OR `+0x0c |= 0x2000 | 0x80000` and ADD their impulse to
	# the same velocity (FUN_004e93f0 adds; the fireball's vz += 0x6e is an
	# add), the person physics FUN_004e6d00 flies him once per turn at the
	# top of his think (0x4d32d6), and the duel state only waits for the bit
	# to clear (a byte test of +0xe against 8, 0x518b86 / 0x5198db). So there is no
	# ordering to choose: the two impulses sum and one flight follows. Ours
	# has two drivers, this one and Tornado's victim list; FireWarriors._knock
	# adds onto the knock's velocity and hands the flight to Tornado
	# (`thrown`), which then steps it alone, and when it settles Main erases
	# `pz` and the knock is over here too.
	if bool(me.get("thrown", false)):
		return
	if not me.has("pz") or not me.has("px"):
		me["fthrown"] = false
		me.erase("prestep")
		me["vx"] = 0
		me["vy"] = 0
		me["vz"] = 0
		return
	var blocks := func(cx: int, cy: int) -> bool: return _thrown_blocked(me, cx, cy)
	var ev: Dictionary = Phys.thrown_turn(world, me,
		int(SPEED.get(int(me["subtype"]), 48)), blocks)
	_set_pos(me, int(me["px"]), int(me["py"]))
	if bool(ev["settled"]):
		# The landing leaves the velocity record as the flight's friction left
		# it (the exe's +0x49/+0x4d read (63, 0) after a duel throw settled);
		# the next walk step or impulse starts from it, not from zero.
		me["fthrown"] = false
		me["airborne"] = false


# --- Duel mode 2: sub-states 1 and 2 (combat.md 22.1, FUN_00439030 / FUN_004391a0) ---

const FRONT_WALK_TURNS := 100      # `+0x70 = 100` at 0x518c0c: ends on the 101st
const FRONT_WAIT_TURNS := 100      # `+0x70 = 100` at 0x518c67: ends on the 100th
const FRONT_ARRIVE := 0x6f         # FUN_00439030's window on both axes
const FRONT_WANDER := 0x1f         # every 32 turns a random heading (FUN_004391a0)


# FUN_00404420(B): the front point, engine units; the cell centre without data.
func _front_units(bd: Dictionary) -> Vector2i:
	var fp = buildings.door_point(bd, "front_grid") if buildings != null else null
	if fp == null:
		return Vector2i(cell_centre(int(bd["gx"])), cell_centre(int(bd["gy"])))
	return Vector2i(int(floor((fp as Vector2).x * 512.0)) & 0xffff,
		int(floor((fp as Vector2).y * 512.0)) & 0xffff)


# FUN_00439030 on the engine's own fields, DECODED and held CASE FOR CASE to
# the exe by the oracle `duel_front_walk` (test_oracle_duel_front_walk, 3000
# cases; combat.md 22.1). `v`: f76 (+0x76), f10, f0c, phase (+0x2e), x, y
# (+0x3d/+0x3f), g4f (+0x4f/+0x51, the move target), front (FUN_00404420(B)),
# door (FUN_004044b0(B)). Returns the fields after it, plus `straight` (the
# door is within 0x138 on both axes: FUN_004e9dd0, else FUN_004e9d80), `roll`
# (FUN_004d4f40 ran) and `arrived`.
#   * Only on ENTRY (`+0x76 & 0x10`, which it clears) does it do anything but
#     the arrival test: `+0x10 = (+0x10 & 0xfffefff8) | 4` - the pass-through
#     bit with +0x89 = the building, so the step test lets him onto its
#     footprint (sim/PassThrough.gd, PersonMover.step_code_pass) - then the
#     steer at P, the direct face, the speed roll.
#   * Both steer arms aim straight at P. The duel clears the plan bit
#     `+0x0c & 0x2000000` just before the call (0x518c2f) and FUN_004e9e80
#     plans only with it (a byte test of +0xf against 2 at 0x4e9eaf), so the route
#     arm writes +0x4f = +0x53 = +0x57 = P exactly as FUN_004e9dd0 does; the
#     arms differ only in FUN_004e9e80's `+0x10 &= ~0x10000000`.
#   * The face (0x4390d3..0x43914b) is the bearing of the s16-folded delta to
#     P into +0x5d, and +0x26 (+0x400 under the backwards flag 0x8000). It
#     re-reads +0x0c after the steer, which cleared 0x80, so +0x57 keeps P.
#   * Arrived: an EVEN turn (`+0x2e & 1 == 0`) with the move target +0x4f/
#     +0x51 within 0x6f of his position on both axes (a signed compare against 0x70, at-or-above fails).
# The windows (0x43908a, 0x43915e) are signed FILE-frame words with no torus
# fold, as the engine's: ux / uy. The face is folded (0x4390db..0x43911e).
static func front_walk_engine(v: Dictionary) -> Dictionary:
	var o := v.duplicate()
	o["roll"] = false
	o["straight"] = false
	var x := int(v["x"])
	var y := int(v["y"])
	if (int(v["f76"]) & 0x10) != 0:
		o["f76"] = int(v["f76"]) & ~0x10
		var f10 := (int(v["f10"]) & 0xfffefff8) | 4
		var fr: Vector2i = v["front"]
		var dr: Vector2i = v["door"]
		var straight := ux(x, dr.x) < 0x138 and uy(y, dr.y) < 0x138   # 0x43908a
		if not straight:
			f10 &= ~0x10000000                    # FUN_004e9e80's head (0x4e9edc)
		o["f10"] = f10
		o["straight"] = straight
		o["g4f"] = fr                             # +0x4f = +0x53 = +0x57 = P
		var f0c := (int(v["f0c"]) | 0x1000) & ~0x80
		o["f0c"] = f0c
		var fac := bearing(wrap_d(x, fr.x), wrap_d(y, fr.y)) & 0x7ff
		o["f5d"] = fac
		o["f26"] = ((fac + 0x400) & 0x7ff) if (f0c & 0x8000) != 0 else fac
		o["roll"] = true
	var g: Vector2i = o["g4f"]
	o["arrived"] = (int(v["phase"]) & 1) == 0 and ux(x, g.x) <= FRONT_ARRIVE \
		and uy(y, g.y) <= FRONT_ARRIVE                # 0x43915e
	return o


# Sub-state 1: walk to the front point. True = the duel ends (the 101st turn).
# The duel case (0x518c0c) around FUN_00439030 (front_walk_engine): entry
# `+0x70 = 100`; every turn `--+0x70 < 0` ends the duel, then the walk's
# arrival moves him to sub-state 2. The steer is made on entry only: the
# mover walks him at the point from then on, the pass-through bit letting him
# across the building's footprint; a person the terrain hides the point from
# is refused by the step test, sidesteps, and the 101-turn limit ends the duel.
func _front_walk_turn(me: Dictionary, bd: Dictionary) -> bool:
	var entry := _entering(me)
	if entry:
		me["state_timer"] = FRONT_WALK_TURNS
		me["fanim"] = "run"
	me["state_timer"] = int(me["state_timer"]) - 1
	if int(me["state_timer"]) < 0:
		return true
	var pt := _front_units(bd)
	var dr: Vector2i = buildings.door_units(bd) if buildings != null else Vector2i(-1, -1)
	if dr.x < 0:
		dr = pt
	var g: Vector2i = me.get("fdest", pt) if not entry else pt
	var o := front_walk_engine({"f76": 0x10 if entry else 0, "f10": 0,
		"f0c": int(me.get("flags", 0)), "phase": int(me.get("phase", 0)),
		"x": int(me["px"]), "y": int(me["py"]), "g4f": g, "front": pt, "door": dr})
	if entry:
		me["facing"] = int(o["f5d"])
		walk_roll(me)
		steer_point(me, pt.x, pt.y)
		# `+0x10 |= 4`, +0x89 = the building. Owned by the FIGHT: only its own
		# hand-back drops it (drop_fight_pass_ctx; WalkCast.release keeps it).
		me["pass_ctx"] = fight_pass_ctx(me, int(bd["id"]))
	if people == null or people.get("mover") == null:
		_step_toward(me, pt.x, pt.y)
		o["arrived"] = (int(me.get("phase", 0)) & 1) == 0 \
			and ux(int(me["px"]), pt.x) <= FRONT_ARRIVE \
			and uy(int(me["py"]), pt.y) <= FRONT_ARRIVE
	if bool(o["arrived"]):
		_sub(me, 2)
	return false


# Sub-state 2: stand on the point; the pair goes to 3 when the OTHER is in 2
# too. True = the duel ends (the 100th turn).
func _front_wait_turn(me: Dictionary, him: Dictionary, a: Dictionary, b: Dictionary,
		bd: Dictionary) -> bool:
	if _entering(me):
		me["state_timer"] = FRONT_WAIT_TURNS
		me["fanim"] = "stand"
		stand_still(me)
		var pt := _front_units(bd)
		_set_pos(me, pt.x, pt.y)               # FUN_004ee580: snapped onto it
	if (int(me.get("phase", 0)) & FRONT_WANDER) == 0:
		me["facing"] = (people.rand() >> 13) & 0x7ff
	me["state_timer"] = int(me["state_timer"]) - 1
	if int(me["state_timer"]) == 0:
		return true
	if int(him["state_sub"]) == 2:
		_sub(a, 3)
		_sub(b, 3)
	return false


# Duel mode 1, the defender's sub-state 3 (0x518d0d..0x518f31) — HE IS THROWN
# OUT OF THE DOOR. On entry (0x518d1d..0x518e1d): both men get the pass-through
# bit 4 for the building (+0x89), the attacker is steered at the DOOR and stood
# (FUN_004e9dd0, FUN_004d4ee0); the defender gets the backwards flag
# (`+0x0c |= 0x8000`), his facing +0x5d along front point -> door point (the
# drawn angle +0x26 that plus 0x400), `+0x70 = 6`, `+0xaa = 100`, `+0x5f = 0`.
# Every turn (0x518e23..0x518ed6) while his cell has the OBSTRUCTION bit
# (`cell[+1] & 2`: a SHAPES marker cell, Buildings.blocks_cell — not the whole
# footprint) he is pushed: `+0x0c |= 0x80000` (thrown), the PUSHED animation,
# and FUN_004e93f0 ADDS an impulse of `+0xaa` along +0x5d to his velocity; then
# `+0xaa` decays `x*12/16` while 40 or more, never below 30: 100, 75, 56, 42,
# 31, 31... The person physics flies him (0x4d32d6, top of his think) like any
# thrown man, out through his own door (FUN_004e9be0's pass-through,
# _thrown_blocked). When `+0x70` runs out the attacker comes on (sub-state 5).
# He has LANDED when the physics has cleared the thrown bit (a byte test of
# +0xe against 8, 0x518ef9): then the attacker comes on if he had not, both lose
# the pass bits, and the defender drops the backwards flag and goes to 4.
# DECODED; the flight is EnginePhysics.thrown_turn (`_knock` / `_knock_turn`),
# the same law as the melee knock.
const DOOR_THROW_SPEED := 100      # `+0xaa = 100` at 0x518e16
const DOOR_THROW_TURNS := 6        # `+0x70 = 6` at 0x518e10
const DOOR_THROW_DECAY_ABOVE := 39 # a signed compare of al with 0x28, less skips, at 0x518eaf
const DOOR_THROW_FLOOR := 30       # a signed compare of al with 0x1e, at-or-above skips, at 0x518ecb
const FLAG_HELD := 0x4000          # +0x0c: FUN_004e6d00 returns at 0x4e6d14 (an occupant)


static func door_throw_decay(v: int) -> int:
	if v <= DOOR_THROW_DECAY_ABOVE:
		return v
	var n := v * 12
	n = (n + ((n >> 31) & 0xf)) >> 4           # `cdq ; and edx, 0xf ; add ; sar 4`
	return maxi(n, DOOR_THROW_FLOOR)


func _door_throw(a: Dictionary, b: Dictionary, bd: Dictionary) -> void:
	if _entering(b):
		var door = buildings.door_point(bd, "door_grid")
		var front = buildings.door_point(bd, "front_grid")
		var hd := 0
		if door != null and front != null:
			var dv: Vector2 = door
			var fv: Vector2 = front
			hd = bearing(int(round((dv.x - fv.x) * 512.0)), int(round((dv.y - fv.y) * 512.0)))
		# 0x518d5b..0x518d88: both `+0x10 = (+0x10 & 0xfffefff8) | 4` (+0x89
		# the building, from the shared prologue), the attacker steered at the
		# DOOR (FUN_004e9dd0) and stood (FUN_004d4ee0: +0x5f = 0).
		a["pass_ctx"] = fight_pass_ctx(a, int(bd["id"]))
		b["pass_ctx"] = fight_pass_ctx(b, int(bd["id"]))
		var dr: Vector2i = buildings.door_units(bd)
		if dr.x >= 0:
			steer_point(a, dr.x, dr.y)
		stand_still(a)
		a["fanim"] = "stand"
		b["throw_heading"] = hd
		b["throw_speed"] = DOOR_THROW_SPEED
		b["facing"] = (hd + 0x400) & 0x7ff        # the backwards flag
		b["state_timer"] = DOOR_THROW_TURNS
		# 0x518e1d: `+0x5f = 0` on the DEFENDER. Without it the walk his
		# sub-state 1 aimed at the front point (which lies on the footprint)
		# carried on under the throw and walked him back onto the footprint
		# every turn, so he was never thrown clear (battle soak row 3). The
		# push then sets the thrown flag 0x80000, which keeps the walking
		# mover off him until he lands.
		stand_still(b)
	# His flight from the pushes so far (the person physics, top of his think;
	# the staged order runs it here).
	var held := (int(b.get("flags", 0)) & FLAG_HELD) != 0
	var held_airborne := false
	if not fights_first and not _entering(b) and not held:   # 0x4e6d14
		_knock_turn(b)
	var on_marker: bool = buildings.blocks_cell(int(b["gx"]), int(b["gy"])) \
		if buildings.has_method("blocks_cell") \
		else buildings.building_on_cell(int(b["gx"]), int(b["gy"])) >= 0
	if on_marker:
		b["fanim"] = "pushed"
		var spd := int(b.get("throw_speed", DOOR_THROW_SPEED))
		# A HELD defender (+0x0c & 0x4000: a building's occupant, whom a mode-2
		# duel took while his attacker held him, combat.md §31) is not moved:
		# FUN_004e93f0 only adds the impulse to his velocity, and the physics
		# that would fly it, FUN_004e6d00, returns at its first test for him
		# (0x4e6d14). So he stays on the footprint, pushed and "airborne"
		# (0x80000 never clears) every turn, and never lands.
		if held:
			held_airborne = true
		else:
			_knock(b, spd, int(b.get("throw_heading", 0)))
			b.erase("prestep")                  # the push sets no 0x2000 pre-step
		b["throw_speed"] = door_throw_decay(spd)
		events.append({"kind": "door_push", "person": b, "speed": spd})
	var airborne := bool(b.get("fthrown", false)) or held_airborne
	if int(b["state_timer"]) != 0:
		b["state_timer"] = int(b["state_timer"]) - 1
		if int(b["state_timer"]) == 0:
			drop_fight_pass_ctx(a)              # 0x518ee7: `+0x10 &= 0xfffefff8`
			_sub(a, 5)
	if not airborne:
		# Landed (0x518ef9..0x518f2a): the attacker comes on if the clock had
		# not already sent him, both lose the pass-through bits, and the
		# defender drops the backwards flag and faces his man (4).
		if int(b["state_timer"]) != 0:
			drop_fight_pass_ctx(a)
			_sub(a, 5)
		drop_fight_pass_ctx(b)
		b.erase("throw_heading")
		b.erase("throw_speed")
		_sub(b, 4)


func _end_duel(f: Dictionary, to_melee := false) -> void:
	_erase_same(duels, f)
	for p in [f["a"], f["b"]]:
		if int(p.get("fight", 0)) == int(f["id"]):
			p["fight"] = 0
			# A duel that BECOMES a melee hands both straight from state 29 to
			# 25 (FUN_0051de60 from the duel think's tail): no default state in
			# between, so no idle hand-back, scan latch or speed roll of 10.
			if not to_melee:
				_release(p)


# A guard tower's OCCUPANT whose fight has gone (combat.md §31: a held target
# who went up after the pick, taken into a mode-2 duel at the door). He still
# has `+0x0c & 0x800000`, so the jobless state's way to IDLE ends in state 21:
# state 17's entry tests the bit (a test of the flags against 0x800000 at 0x4d7102; not with
# the lock 0x100000, 0x4d7278) and enters 21 (0x4d728f), whose entry runs
# FUN_004d80e0(p, 0) again (0x4d2c3c) and puts him back on the tower's
# marker. Ours makes that whole chain at once, like the idle hand-back below.
# The +0x83 build counter is not FUN_004d80e0's (FUN_00407150's tail), so it
# is kept. True = handled.
func _back_on_tower(p: Dictionary) -> bool:
	if not p.has("tower") or (int(p.get("flags", 0)) & FLAG_IN_BUILDING) == 0 \
			or (int(p.get("flags", 0)) & Person.FLAG_LOCKED) != 0 or buildings == null:
		return false
	var b = buildings.get_building(int(p["tower"]))
	if b == null:
		return false
	var keep := int(p.get("cp_turns", 0))
	TowerOccupant.occupy(p, people, b, BuildingSmoke.data())
	p["cp_turns"] = keep
	events.append({"kind": "back_on_tower", "person": p, "building": int(p["tower"])})
	return true


# A person whose fight has gone: FUN_00518560, the state-25/29 handler, sends
# him back to his type's jobless state the next time it runs.
func _release(p: Dictionary) -> void:
	for k in ["fwalk", "fspeed", "fdest", "fsteer"]:
		p.erase(k)
	drop_fight_pass_ctx(p)
	if bool(p.get("dead", false)):
		return
	# A fight that ends under a knocked man: the flight is the person
	# physics', not the fight's (FUN_004e6d00 runs for every person whatever
	# his state, while `+0x0c & 0x80000` stands), so the slide finishes on its
	# own and he gets up through FUN_004e9160 like anyone thrown. Ours hands
	# the flight, velocity and all, to the one thrown-person driver.
	var flying := bool(p.get("fthrown", false))
	if flying:
		p["fthrown"] = false
		if not (p.has("px") and p.has("py") and p.has("pz")):
			flying = false                # no flight state to hand over (_knock_turn's own reset)
			p["vx"] = 0
			p["vy"] = 0
			p["vz"] = 0
			p.erase("prestep")
	p["fanim"] = ""
	if int(p["health"]) <= 0:
		if flying and tornado != null and not bool(p.get("thrown", false)):
			tornado.launch(p, Person.OWNER_NONE)
		return                    # People's health check takes him from here
	if int(p["state"]) == STATE_DUEL or int(p["state"]) == STATE_MELEE:
		if _back_on_tower(p):
			return
		people.set_state(p, Person.idle_state(int(p["subtype"])))
		# Under fights_first the fight thinks run before his own: the engine
		# makes this state change at the end of THAT think (state 25/29's
		# handler, FUN_00518560), so Idle waits for the next one.
		if fights_first:
			p["fight_left"] = true
			# ...and when he still holds a command, 10's enter FUN_00432260
			# rolls his walking speed (0x4322bc), in that think: the 0x15 he
			# fought under (the attacker), or his OWN scan's 0x15 still in
			# `+0x9b` when another man's duel took him first (the defender:
			# fight_whole `brave_1v1` turn 320, pool record {0x15, 0x30}).
			# The test is ANY command held (0x432272..0x432285: the queued
			# slot `+0x8b[+0xa6]` or the current `+0x9b`), so a JOINER, who
			# fought under his own scan's 0x15 still running as his machine
			# (`atk`), rolls too (fight_whole `braves_3v3` turn 280: three
			# survivors, three rolls, newest first; fix 28).
			if p.has("atk_re") or p.has("atk") or PersonCommands.has_command(p):
				p["enter10_roll"] = true
	if flying:
		if tornado != null and not bool(p.get("thrown", false)):
			tornado.launch(p, Person.OWNER_NONE)
		elif tornado == null:
			p["vx"] = 0                   # (a rig with no flight driver)
			p["vy"] = 0
			p["vz"] = 0
			p.erase("prestep")
	p["fanim"] = ""
	events.append({"kind": "released", "person": p})


# =============================================================================
# THE MELEE — FUN_0051de60 (create), FUN_0051ddc0 (join), FUN_00518fb0 (think)
# =============================================================================

# FUN_0051de60(a, b): the melee is born at the DEFENDER's position with him in
# slot 0 and the attacker in slot 1.
func create_melee(a: Dictionary, b: Dictionary) -> Variant:
	if int(b.get("fight", 0)) != 0:
		return null
	_ensure_pos(a)
	_ensure_pos(b)
	var f := {"kind": "melee", "id": _next_id,
		"x": int(b["px"]), "y": int(b["py"]),
		"slots": [b, a, null, null, null, null],
		"count": 2,
		"tribes": [int(b["owner"]), int(a["owner"])],
		"centre": b, "age": 0, "ring": 0}
	_next_id += 1
	melees.append(f)
	_melees_moved()
	# The ATTACKER enters state 25 first, then the defender (0x51ded3 ebx =
	# the first argument, 0x51def5 edi = the second): their enter prologues'
	# speed rolls come off the RNG in that order (combat.md §29).
	for p in [a, b]:
		leave_for_fight(p)
		people.set_state(p, STATE_MELEE)
		p["fight"] = int(f["id"])
		_sub(p, 0)
		_melee_enter_motion(p)
	f["ring"] = people.rand() % RING_START_MOD    # 0x51df54
	relocate(f, true)                             # 0x51df69, forced
	events.append({"kind": "melee", "fight": f})
	# 0x51df7c: the battle alert, from where relocation left the melee, with
	# +0x69 (the defender's tribe) and +0x6a (the attacker's). The SPLIT
	# (FUN_0051df90, `_balance`) makes melees too and never calls it.
	events.append(battle_alert(int(f["x"]), int(f["y"]), int(b["owner"]),
		int(a["owner"]), SUB_BATTLE))
	return f


# The melee state's enter (the prologue FUN_004d2740 under state flags 0x2174,
# no 0x200) ROLLS +0x5f, and nothing clears the steer he had: the person physics
# in his think carries him on that speed along his last steer point or heading
# until the melee's first think (next turn, the census list) aims him at his
# slot. Ours keeps the fight's own copies of +0x5f and the steer (mover_turn).
func _melee_enter_motion(p: Dictionary) -> void:
	p["fspeed"] = int(p.get("speed", 0))
	p["fwalk"] = true
	if p.has("fdest") or bool(p.get("fangle", false)):
		return
	if p.has("dest") and (int(p.get("flags", 0)) & 0x80) == 0:
		p["fdest"] = p["dest"]                  # the walk's own steer point +0x4f
		p["fsteer"] = (int(p.get("flags", 0)) & 0x1000) != 0
	else:
		p["fangle"] = true
		p["panic_dir"] = int(p.get("facing", 0))


# FUN_0051dcc0(melee, person) — which slot, if any. DECODED:
#   * only the melee's own two tribes may join (0x51dcd7);
#   * person_type +0x2c bit 0x40 refuses outright — set only on the
#     FIREWARRIOR, who never brawls (0x51dcf7);
#   * a tribe with fewer than THREE in the melee takes the first free slot;
#   * a tribe with three may displace one of its own of LOWER rank,
#     person_type +0x13 (brave/preacher/spy 1, warrior/shaman 2,
#     firewarrior 3) — the first such slot (0x51dd63..0x51dd9c).
func melee_slot(f: Dictionary, p: Dictionary) -> int:
	var o := int(p["owner"])
	if o != int(f["tribes"][0]) and o != int(f["tribes"][1]):
		return -1
	var st := int(p["subtype"])
	if (int(_scan.get(st, {}).get("flags2c", 0)) & 0x40) != 0:
		return -1
	var mine := 0
	for q in f["slots"]:
		if q != null and int(q["owner"]) == o:
			mine += 1
	if mine < 3:
		for i in range(MAX_SLOTS):
			if f["slots"][i] == null:
				return i
		return -1
	var rank := int(_scan.get(st, {}).get("rank", 0))
	for i in range(MAX_SLOTS):
		var q = f["slots"][i]
		if q != null and int(q["owner"]) == o \
				and int(_scan.get(int(q["subtype"]), {}).get("rank", 0)) < rank:
			return i
	return -1


# FUN_0051ddc0. An occupant displaced from his slot goes through FUN_004a3920:
# `+0x9d = 0` and he is out (his state handler sends him back to work).
func join_melee(f: Dictionary, p: Dictionary) -> bool:
	if int(p.get("fight", 0)) != 0:
		return false
	var slot := melee_slot(f, p)
	if slot < 0:
		return false
	_ensure_pos(p)
	var old = f["slots"][slot]
	if old != null:
		old["fight"] = 0
		_release(old)
	else:
		f["count"] = int(f["count"]) + 1
	f["slots"][slot] = p
	leave_for_fight(p)
	people.set_state(p, STATE_MELEE)
	p["fight"] = int(f["id"])
	_sub(p, 0)
	_melee_enter_motion(p)
	events.append({"kind": "joined", "fight": f, "person": p})
	_balance(f)
	return true


# FUN_0051df90 — A MELEE IS ALWAYS ONE AGAINST THE REST. Whenever both tribes
# have more than one fighter in it, the last of each is taken out into a NEW
# melee of two at the same spot (fresh ring angle `rand % 0x168`), and the old
# one loses its centre (`+0x6c = 0`). Without this, ring members of the
# centre's own tribe would strike him — the exchange has no owner test,
# because by construction it never needs one.
func _balance(f: Dictionary) -> void:
	while true:
		var t0 := int(f["tribes"][0])
		var t1 := int(f["tribes"][1])
		var n0 := 0
		var n1 := 0
		var last0 := -1
		var last1 := -1
		for i in range(MAX_SLOTS):
			var q = f["slots"][i]
			if q == null:
				continue
			if int(q["owner"]) == t0:
				n0 += 1
				last0 = i
			elif int(q["owner"]) == t1:
				n1 += 1
				last1 = i
		if n0 <= 1 or n1 <= 1:
			return
		var a: Dictionary = f["slots"][last0]
		var b: Dictionary = f["slots"][last1]
		f["slots"][last0] = null
		f["slots"][last1] = null
		f["count"] = int(f["count"]) - 2
		f["centre"] = null
		var g := {"kind": "melee", "id": _next_id,
			"x": int(f["x"]), "y": int(f["y"]),
			"slots": [a, b, null, null, null, null], "count": 2,
			"tribes": [t0, t1], "centre": a, "age": 0, "ring": 0}
		_next_id += 1
		melees.append(g)
		_melees_moved()
		for q in [a, b]:
			q["fight"] = int(g["id"])
			_sub(q, 0)
		g["ring"] = people.rand() % RING_START_MOD
		events.append({"kind": "melee", "fight": g})


# FUN_00519a70 — who still belongs. DECODED, in three passes:
#   1. strike off anyone dead, re-assigned, out of state 25 or at no health;
#   2. strike off anyone more than 2048 units (four cells) from the centre —
#      `FUN_00450450` is a squared distance, against 0x400000 (0x519b87);
#   3. RE-DERIVE the two tribes from who is left (0x519bcf..0x519bf8). If only
#      one tribe remains the melee is OVER, and `+0x6b` records the survivor
#      — the winner — for the teardown's FUN_0041b550 statistic.
# Fewer than two ends it too. Returns [] for "end it".
const MELEE_LEASH_SQ := 0x400000

func _melee_collect(f: Dictionary) -> Array:
	var out: Array = []
	for i in range(MAX_SLOTS):
		var p = f["slots"][i]
		if p == null:
			continue
		var gone := bool(p.get("dead", false)) \
			or int(p.get("fight", 0)) != int(f["id"]) \
			or int(p["state"]) != STATE_MELEE or int(p["health"]) <= 0
		if not gone:
			var dx := wrap_d(int(f["x"]), int(p["px"]))
			var dy := wrap_d(int(f["y"]), int(p["py"]))
			gone = dx * dx + dy * dy > MELEE_LEASH_SQ
		if gone:
			f["slots"][i] = null
			if not bool(p.get("dead", false)) and int(p.get("fight", 0)) == int(f["id"]):
				p["fight"] = 0
				_release(p)
			continue
		out.append(p)
	f["count"] = out.size()
	var tribes: Array = []
	for p in out:
		if not tribes.has(int(p["owner"])):
			tribes.append(int(p["owner"]))
	if tribes.size() >= 2:
		f["tribes"] = [tribes[0], tribes[1]]
	else:
		f["winner"] = tribes[0] if tribes.size() == 1 else Person.OWNER_NONE
		return []
	return out


# FUN_005199f0 — the outnumbered side's fighter goes to the centre.
func _pick_centre(f: Dictionary, ps: Array) -> Dictionary:
	if ps.size() <= 2:
		return ps[0]
	var per := {}
	var last := {}
	for p in ps:
		var o := int(p["owner"])
		per[o] = int(per.get(o, 0)) + 1
		last[o] = p
	var t0 := int(f["tribes"][0])
	var t1 := int(f["tribes"][1])
	if int(per.get(t0, 0)) <= 1 and last.has(t0):
		return last[t0]
	if last.has(t1):
		return last[t1]
	return ps[0]


# FUN_0051e3d0
func slot_pos(f: Dictionary, index: int) -> Vector2i:
	var c := Vector2i(int(f["x"]), int(f["y"]))
	var angs: Array = SLOT_ANGLES.get(int(f["count"]), [])
	if index < 1 or index > angs.size():
		return c
	var o := offset(int(f["ring"]) + int(angs[index - 1]), RING_RADIUS)
	return Vector2i((c.x + o.x) & 0xffff, (c.y + o.y) & 0xffff)


func _at(p: Dictionary, pos: Vector2i) -> bool:
	return ux(int(p["px"]), pos.x) < SLOT_TOLERANCE \
		and uy(int(p["py"]), pos.y) < SLOT_TOLERANCE      # 0x5191a9, unfolded


func _melee_turn(f: Dictionary) -> void:
	if not _has_same(melees, f):
		return
	f["age"] = int(f["age"]) + 1
	# The claim's decay, inlined at the top of the melee think (0x518fc5).
	if int(f.get("claim", 0)) != 0:
		TargetPick.decay(f, (int(f["age"]) & 1) == 1)
	var ps := _melee_collect(f)
	if ps.size() < 2:
		_end_melee(f)
		return
	# The mover, for every member: here before the state switch in the staged
	# order, in each member's own think after this one under `fights_first`
	# (`person_motion`, see _duel_turn).
	var has_mover := true
	for q in ps:
		if not bool(q.get("dead", false)):
			has_mover = _motion_here(q) and has_mover
	# Slot 0 is the centre: SWAP him with whoever was there — a swap, not a
	# rotation, so everybody else keeps their index and their place on the
	# ring (0x51908b..0x5190ab). A NEW centre moves the whole melee onto him
	# and turns the ring half round (0x51905c..0x519087).
	var c := _pick_centre(f, ps)
	var ci := _index_of(ps, c)
	if ci > 0:
		ps[ci] = ps[0]
		ps[0] = c
	if not is_same(f["centre"], c):
		f["centre"] = c
		f["x"] = int(c["px"])
		f["y"] = int(c["py"])
		_melees_moved()
		f["ring"] = (int(f["ring"]) + 0x400) & 0x7ff
	# 0x5190ad — one turn in 32, an even-odds turn of the ring by 10..70°.
	if (int(f["age"]) & RING_TURN_MASK) == 0:
		var r: int = people.rand()
		if (r & 1) == 0:
			var dd: int = people.rand() % RING_TURN_MOD + RING_TURN_MIN
			if (dd & 1) != 0:
				dd = -dd
			f["ring"] = (int(f["ring"]) + dd) & 0x7ff
	# 0x51913a — EVERY turn: the off-a-building step runs each turn, the
	# search behind its own 1-in-32 gate.
	relocate(f, false)
	var recentre := false
	for i in range(ps.size()):
		var me: Dictionary = ps[i]
		if bool(me.get("dead", false)) or int(me["state"]) != STATE_MELEE:
			continue
		var home := slot_pos(f, i)
		var sub := int(me["state_sub"])
		if sub == 0:
			# 0x519183 — walk to my slot: FUN_004d4f40 rolls his walking
			# speed EVERY turn of this sub-state (one game-RNG draw each),
			# then within 0xc of the slot on both axes he is put on it
			# (FUN_004ee580) and stands, else FUN_004e9dd0 aims him at it.
			if _entering(me):
				me["fanim"] = "run"
			walk_roll(me)
			if _at(me, home):
				_set_pos(me, home.x, home.y)
				_sub(me, 1)
				sub = 1
			elif has_mover:
				steer_point(me, home.x, home.y)
			else:
				_step_toward(me, home.x, home.y)
		if sub == 1:
			if _entering(me):
				me["fanim"] = "stand"
				stand_still(me)                      # FUN_004d4ee0 (0x51925e)
				if i > 0:
					_face(me, c)
			if not _at(me, home):
				_sub(me, 0)
				continue
			_ready_turn(f, ps, i, me)
			sub = int(me["state_sub"])
			if sub == 1:
				continue
		match sub:
			2, 3, 4:
				_blow_turn(f, me, sub)
			5:
				if _entering(me):
					me["state_timer"] = 4
					me["fanim"] = "flinch"
				me["state_timer"] = int(me["state_timer"]) - 1
				if int(me["state_timer"]) <= 0:
					_sub(me, 7)
			6:
				if _entering(me):
					me["fanim"] = "flinch"
					if int(me["subtype"]) == Person.M_PERSON_MEDICINE_MAN:
						me["state_timer"] = 7
					else:
						me["state_timer"] = anim_len(int(me["subtype"]), ACTION_FLINCH)
				me["state_timer"] = int(me["state_timer"]) - 1
				if int(me["state_timer"]) <= 0:
					_sub(me, 0)
			7:
				# 0x519810 — knocked out of the ring (combat.md §6.1).
				if _entering(me):
					me["state_timer"] = THROW_TURNS
					me["fanim"] = "pushed"
					var spd: int = people.rand() % 0x46 + 0x23
					_knock(me, spd, (int(me.get("facing", 0)) + 0x400) & 0x7ff)
				elif not fights_first:
					_knock_turn(me)
				if int(me["state_timer"]) > 0:
					me["state_timer"] = int(me["state_timer"]) - 1
					if int(me["state_timer"]) == 0:
						me["fanim"] = "run"                 # speed 0, anim row +0x78 ? 5 : 1
				elif not bool(me.get("fthrown", false)):
					recentre = true
					_sub(me, 0)
	if recentre:
		# 0x51990f — back onto the centre of the cell the melee stands on.
		f["x"] = cell_centre(int(f["x"]) / UNITS_PER_CELL)
		f["y"] = cell_centre(int(f["y"]) / UNITS_PER_CELL)
		_melees_moved()


# THE BLIZZARD'S CHILL (OURS, an Ascension rule; sim/BlizzardSpell.gd): a
# chilled melee fighter acts only on EVEN melee turns (the melee's own age, so
# it is deterministic and the same for every member). Only the Blizzard sets
# `chill`; on a Faithful game this is one lookup and never true.
static func _chill_skip(f: Dictionary, me: Dictionary) -> bool:
	return me.has("chill") and int(me["chill"]) > 0 and (int(f["age"]) & 1) != 0


# Sub-state 1: choose a blow (0x51935f..0x519477).
func _ready_turn(f: Dictionary, ps: Array, i: int, me: Dictionary) -> void:
	if _chill_skip(f, me):
		return                      # chilled (OURS, Ascension): he readies on alternate turns
	var r: int = people.rand() & 0xf
	var ti := 0
	if i == 0:
		ti = people.rand() % (ps.size() - 1) + 1
	var t: Dictionary = ps[ti]
	if int(t["state"]) == STATE_MELEE and int(t["state_sub"]) == 1:
		me["melee_target"] = t
		var move := 2
		if int(me["subtype"]) == Person.M_PERSON_MEDICINE_MAN:
			move = 2 if r <= 6 else 4
		elif r <= 4:
			move = 2
		elif r <= 13:
			move = 4
		else:
			move = 3
		_sub(me, move)
		return
	if r > 3:
		return
	var tp := slot_pos(f, ti)
	var dx := wrap_d(int(me["px"]), tp.x)
	var dy := wrap_d(int(me["py"]), tp.y)
	if dx * dx + dy * dy >= STRIKE_REACH_SQ:
		return
	if int(t["state"]) == STATE_MELEE:
		if ps.size() <= 2:
			return
		me["melee_target"] = t
		_sub(me, 4 if (r & 1) == 0 else 3)
	else:
		me["melee_target"] = t
		_sub(me, 4)


# Sub-states 2, 3, 4 (0x519496..0x519725).
func _blow_turn(f: Dictionary, me: Dictionary, move: int) -> void:
	var t = me.get("melee_target")
	if _entering(me):
		var action := ACTION_PUSH if move == 2 else (ACTION_FIGHT if move == 3 else ACTION_KICK)
		me["fanim"] = ["", "", "push", "punch", "kick"][move]
		me["state_timer"] = anim_len(int(me["subtype"]), action)
		if t != null and not bool(t.get("dead", false)):
			exchange(t, me, move == 4)
			if not bool(t.get("dead", false)) and int(t["state"]) == STATE_MELEE \
					and int(t["state_sub"]) == 1:
				var react := 6
				if int(t["subtype"]) != Person.M_PERSON_MEDICINE_MAN and move == 2:
					react = 5
				_sub(t, react)
				_face(t, me)
			_face(me, t)
	# THE BLIZZARD'S CHILL (OURS, Ascension; sim/BlizzardSpell.gd): a chilled
	# fighter's blow runs on alternate melee turns, so it takes twice as long.
	if _chill_skip(f, me):
		return
	me["state_timer"] = int(me["state_timer"]) - 1
	if int(me["state_timer"]) > 0:
		return
	# 0x5196aa — the sound, then back to the slot walk.
	var ev := 0xd
	if move == 3:
		ev = 0xe
		if int(me["subtype"]) == Person.M_PERSON_WARRIOR and t != null \
				and not bool(t.get("dead", false)):
			if int(t["subtype"]) == Person.M_PERSON_WARRIOR:
				ev = 0x27
			else:
				ev = 0x2b
				events.append({"kind": "sound", "person": t, "event": 0x32})
	events.append({"kind": "sound", "person": me, "event": ev})
	_sub(me, 0)


# FUN_004a39c0(target, self, one_sided). The ONE place melee damage is dealt.
#
#   dmg = FIGHT_DAMAGE[subtype] * health / max_health, floored at 32,
#         x BLOODLUST_DAMAGE_X under Bloodlust
#
# and the damage call's fourth argument is 1 — IGNORE THE SHIELD: Magical
# Shield turns spells, not fists (0x4da089).
func exchange(target: Dictionary, me: Dictionary, one_sided: bool) -> void:
	var dm := _blow(me)
	var dt := _blow(target)
	people.damage(target, dm, int(me["owner"]), true)
	if not one_sided:
		people.damage(me, dt, int(target["owner"]), true)
	events.append({"kind": "blow", "attacker": me, "target": target,
		"damage": dm, "returned": 0 if one_sided else dt})
	# 0x4a3a71 / 0x4a3a92: a blow that empties a health bar credits the other
	# side's killer AT ONCE (`0x004f3190(killer, victim)` — the computer
	# player's attack tally), before the death itself is processed.
	if int(me["health"]) <= 0:
		events.append({"kind": "kill_credit", "killer": target, "victim": me})
	if int(target["health"]) <= 0:
		events.append({"kind": "kill_credit", "killer": me, "victim": target})


func _blow(p: Dictionary) -> int:
	var st := int(p["subtype"])
	var base: int = int(people.type_rec(st).get("damage", 0))
	var maxh := int(p.get("max_health", 0))
	var dmg := 0
	if maxh != 0:
		# `imul ; cdq ; idiv` — signed, truncating toward zero.
		var prod := base * int(p["health"])
		dmg = int(prod / maxh) if prod >= 0 else -int((-prod) / maxh)
	if dmg <= DAMAGE_FLOOR:
		dmg = DAMAGE_FLOOR
	if (int(p.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		dmg *= _bloodlust_x
	return dmg


# =============================================================================
# RELOCATION — FUN_00519d10(melee, force), acceptance FUN_0051e4b0. DECODED
# 2026-10-12 and held to the exe by the `melee_relocate` and `land_point`
# oracles. Called EVERY melee turn with force 0 (0x51913a) and once, forced,
# by the create right after the ring angle is rolled (0x51df69):
#
#   1. a melee standing on a building's footprint (`cell[+1] & 2`) is moved
#      to that building's DOOR (FUN_004044b0) — every turn, ungated;
#   2. unforced, only one turn in 32 goes on (`+0x2e & 0x1f`, 0x519dc2);
#   3. if the spot passes FUN_0051e4b0 it stays;
#   4. else the ring walker FUN_0049a2f0(2, +0x26, 0, 8) — rings 0..8 of
#      MWSEARCH.DAT starting at the melee's own ring angle — and the first
#      CELL CENTRE that passes wins. None passing leaves it where it is.
#
# FUN_0051e4b0(melee, pos, 1) — the spot is good when:
#   * its cell carries none of `0x206`: 0x200 a building footprint, 0x4 the
#     level's NO_ENTRY fence (0x484da9; World.no_entry_at — carried since
#     2026-10-20); 0x2 is the vehicle module's bit and is not carried here;
#   * its terrain class is not a SHORE shape (`& 0x3c`; open water passes this
#     test and fails the next);
#   * no OTHER melee stands on that cell;
#   * the four points 0xb4 out at the ring angle and every quarter turn from
#     it (FUN_004e6a70) all pass FUN_005178d0 for the melee thing — on its
#     ordinary branch (`+0x10 & 0x10007` clear): no building on the point's
#     cell (1), the point's half-cell set in the passability mask A (3), and
#     land AT the point, FUN_0044f980 at 1/8 cell (4).
# The mask itself: the engine precomputes it per HALF-cell (0x422bd0, slope
# <= 384 over corners the half-cell's parity picks); Phys.passable_at reads
# that same half-cell bit (EnginePhysics.mask_a_bit), so nothing is approximated.
# =============================================================================
const RELOCATE_RINGS := 8           # the value 8 pushed at 0x519de4
const RELOCATE_MASK := 0x1f         # a byte test of +0x2e against 0x1f at 0x519dc2
const SPOT_REACH := 0xb4            # the value 0xb4 pushed at 0x51e581


func relocate(f: Dictionary, force: bool) -> void:
	var b := _bld_at((int(f["x"]) >> 9) & 127, (int(f["y"]) >> 9) & 127)
	if b >= 0:
		var d := _door(b)
		if d.x >= 0:
			f["x"] = d.x & 0xffff
			f["y"] = d.y & 0xffff
			_melees_moved()
	if not force and (int(f["age"]) & RELOCATE_MASK) != 0:
		return
	if spot_ok(f, int(f["x"]), int(f["y"])):
		return
	var cx := (int(f["x"]) >> 9) & 127
	var cy := (int(f["y"]) >> 9) & 127
	for o in Idle.walk(0, RELOCATE_RINGS, int(f["ring"])):
		var x := cell_centre(cx + int(o.x))
		var y := cell_centre(cy + int(o.y))
		if spot_ok(f, x, y):
			f["x"] = x
			f["y"] = y
			_melees_moved()
			return


# FUN_0051e4b0(melee, pos, 1).
func spot_ok(f: Dictionary, x: int, y: int) -> bool:
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	if _bld_at(cx, cy) >= 0:
		return false
	# 0x206 includes 0x4, the level's NO_ENTRY fence (0x51e4b0).
	if world != null and world.no_entry_at(cx, cy):
		return false
	if (int(PopWorld.CLASS_FLAGS[_cls(cx, cy)]) & PopWorld.CLASS_COAST) != 0:
		return false
	for g in melees:
		if not is_same(g, f) and ((int(g["x"]) >> 9) & 127) == cx \
				and ((int(g["y"]) >> 9) & 127) == cy:
			return false
	var a := int(f["ring"]) & 0x7ff
	for _k in range(4):
		var p := Phys.move(x, y, a, SPOT_REACH)
		if point_block(p.x, p.y) != 0:
			return false
		a = (a + 0x200) & 0x7ff
	return true


# FUN_00518070(pt), the half-cell standability test of the click walk (combat.md
# 16.5, oracle c1_point_block, 3000 cases): 1 blocked, 0 standable. `w10` /
# `w0f` are the walker's +0x10 / +0x0f; `cell_flags` the cell's flag dword
# (0x200 footprint, 4 NO_ENTRY), `cls_flags` byte 0 of its terrain class
# record (bit 0 = solid), `relief` FUN_0044f600 at the point, `alt_diff`
# WALK_ALT_DIFF2 (384), `cell_bid` the cell's building id (cell+8 & 0x3ff),
# `his_bid` the building the walker stands in (FUN_0040a3f0; -1 none) and
# `veh_fp_block` FUN_00517f10's answer for the vehicle-class arm.
static func point_block_518070(w10: int, w0f: int, cell_flags: int, cls_flags: int,
		relief: int, alt_diff: int, cell_bid: int, his_bid: int, veh_fp_block: bool) -> int:
	var ground_bad := (cell_flags & 4) != 0 or relief > alt_diff or (cls_flags & 1) == 0
	if (w10 & 0x10007) == 0:                    # an ordinary walker
		if (cell_flags & 0x200) != 0:           # a footprint skips the ground tests
			if (w0f & 0x20) == 0:
				return 1
			return 0 if (his_bid >= 0 and (cell_bid & 0x3ff) == his_bid) else 1
		return 1 if ground_bad else 0
	if ground_bad:
		return 1
	if (cell_flags & 0x200) == 0:
		return 0
	return 1 if veh_fp_block else 0


# FUN_0044f600: the spread of the four corner altitudes of a cell.
func _relief_at(cx: int, cy: int) -> int:
	if world == null:
		return 0
	var a0: int = world.get_alt(cx, cy)
	var lo := a0
	var hi := a0
	for d in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
		var a: int = world.get_alt(cx + d.x, cy + d.y)
		lo = mini(lo, a)
		hi = maxi(hi, a)
	return hi - lo


# The live FUN_00518070 for `p` on cell (cx, cy): the click walk's `blocked`.
# The function reads only the CELL of its half-cell point (flags, the relief
# FUN_0044f600 at `pt & 0xfefe`, the terrain class), so asking it per cell is
# exact. `+0x0f & 0x20` is `+0x0c & 0x20000000`, the FOOT-ESCAPE bit
# (docs/engine/decodes/mover.md §6.3, PersonMover.F_FOOT_ESCAPE): set only once
# a step is refused while he stands in a footprint. An attacker is never one of
# the 0x10007 walkers (FUN_0051a2a0 clears those bits on a fresh entry).
# `pass_ctx` (Main._walker_pass_ctx, sim/PassThrough.gd) is the walker's
# PASS-THROUGH context: with any of its bits set he is asked the routine's
# second arm (`+0x10 & 0x10007`), whose footprint test is FUN_00517f10, the
# pass-through table (combat.md 16.5) - the walk start's destination swap.
func walk_blocked(p: Dictionary, cx: int, cy: int, pass_ctx: Dictionary = {}) -> bool:
	var bid := _bld_at(cx, cy)
	var cf := 0
	if bid >= 0:
		cf |= 0x200
	if no_go.is_valid() and bool(no_go.call(cx, cy)):
		cf |= 4
	elif no_go.is_valid() == false and world != null and world.has_method("no_entry_at") \
			and bool(world.no_entry_at(cx, cy)):
		cf |= 4
	var his := _bld_at(int(p["gx"]), int(p["gy"]))
	var w0f := (int(p.get("flags", 0)) >> 24) & 0xff
	var w10 := int(pass_ctx.get("bits", 0)) & PassThroughS.BITS
	var refuse := false
	if w10 != 0 and bid >= 0:
		var b = buildings.get_building(bid) if buildings != null else null
		refuse = b == null or not PassThroughS.passes(pass_ctx, bid,
			int(b.get("state", 0)) == BUILDING_UNDER_CONSTRUCTION, int(b.get("owner", -1)))
	return point_block_518070(w10, w0f, cf,
		int(PopWorld.CLASS_FLAGS[_cls(cx, cy) & 15]), _relief_at(cx, cy),
		int(world.walk_alt_diff2) if world != null else WALK_ALT_DIFF2,
		bid, his, refuse) != 0


# FUN_005178d0(melee, point) on a melee's branch: 0 free, else the engine's
# reason — 1 a building, 3 off the passability mask, 4 not land.
func point_block(x: int, y: int) -> int:
	var cx := (x >> 9) & 127
	var cy := (y >> 9) & 127
	if _bld_at(cx, cy) >= 0:
		return 1
	if not _half_ok((x >> 8) & 0xff, (y >> 8) & 0xff):
		return 3
	if not PopWorld.class_land_at(_cls(cx, cy), x, y):
		return 4
	return 0


func _cls(cx: int, cy: int) -> int:
	if ground_class.is_valid():
		return int(ground_class.call(cx, cy))
	return world.terrain_class(cx, cy) if world != null else 1


func _half_ok(hx: int, hy: int) -> bool:
	if half_passable.is_valid():
		return bool(half_passable.call(hx, hy))
	return world != null and Phys.passable_at(world, hx << 8, hy << 8)


# FUN_004e9be0's test, the bounce a thrown man takes off a building
# (0x4e9c20..0x4e9c55): the cell blocks on `cell & 0x80200` — the 0x200
# OBSTRUCTION bit, which the stamp puts on a building's SHAPES marker cells
# only (Buildings.blocks_cell) — unless he carries a pass-through bit
# (`+0x10 & 0x10007`) that FUN_00517f10 accepts for that building: the duel at a
# door sets bit 4 for its building on both men (0x518d5b..0x518d7c), so the
# man it throws flies out through his own door. A rig that injects
# `building_at` keeps its own footprint test.
func _thrown_blocked(me: Dictionary, cx: int, cy: int) -> bool:
	if building_at.is_valid() or buildings == null or not buildings.has_method("blocks_cell"):
		return _bld_at(cx, cy) >= 0
	if not buildings.blocks_cell(cx, cy):
		return false
	var ctx = me.get("pass_ctx")
	if ctx is Dictionary:
		var bid: int = buildings.marker_building_on_cell(cx, cy)
		var bb = buildings.get_building(bid) if bid >= 0 else null
		if bb != null and PassThroughS.passes(ctx, bid, int(bb.get("state", 0)) == 1,
				int(bb.get("owner", -1))):
			return false
	return true


func _bld_at(cx: int, cy: int) -> int:
	if building_at.is_valid():
		return int(building_at.call(cx, cy))
	if buildings != null and buildings.has_method("building_on_cell"):
		return int(buildings.building_on_cell(cx, cy))
	return -1


func _door(id: int) -> Vector2i:
	if door_of.is_valid():
		return door_of.call(id)
	if buildings == null:
		return Vector2i(-1, -1)
	var b = buildings.get_building(id)
	return buildings.door_units(b) if b != null else Vector2i(-1, -1)


func _end_melee(f: Dictionary) -> void:
	_erase_same(melees, f)
	_melees_moved()
	for p in f["slots"]:
		if p != null and int(p.get("fight", 0)) == int(f["id"]):
			p["fight"] = 0
			_release(p)
	events.append({"kind": "melee_over", "fight": f})


# A person leaving the world mid-fight (killed by a spell, say) is struck off
# by the next collect; this is for a caller who must drop him NOW.
func forget(p: Dictionary) -> void:
	states.end(p)
	for f in melees:
		for i in range(MAX_SLOTS):
			if is_same(f["slots"][i], p):
				f["slots"][i] = null
	for f in duels.duplicate():
		if is_same(f["a"], p) or is_same(f["b"], p):
			_end_duel(f)
	p["fight"] = 0
	p["attack"] = null


# FUN_0051c110 for a POINT command (0xb / 0x13 / 0x15): where the order's
# square sends him. combat.md §16.1, oracle `click_dest`.
func click_dest_point(p: Dictionary, cmd: Dictionary) -> Dictionary:
	var footprint := func(cx: int, cy: int) -> Variant:
		var bid := _bld_at(cx, cy)
		return bid if bid >= 0 else null
	var door := func(bid) -> Vector2i: return _door(int(bid))
	var blocked := func(cx: int, cy: int) -> bool:
		return walk_blocked(p, cx, cy)
	return AttackCommand.click_dest(true, int(cmd["hx"]), int(cmd["hy"]), int(cmd["rx"]),
		int(cmd["ry"]), unit_pos(p), null, footprint, door, blocked)


# The id of the ENEMY plan standing on p's own cell, or -1 (sub-state 5's
# "his cell's thing must still be the plan").
func enemy_plan_cell_thing(p: Dictionary) -> int:
	var id := enemy_plan_at(p, int(p["gx"]), int(p["gy"]))
	return id - PLAN_ID_BASE if id >= 0 else -1
