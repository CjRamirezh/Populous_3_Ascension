# The person inside a GUARD TOWER (building type 4) — who stands on top of it.
#
# D3DPopTB.exe throughout; written up in docs/engine/guard-tower.md, which
# carries every address. In one paragraph: entering a building (command 8 ->
# FUN_00407150 -> FUN_004d80e0 mode 0) takes everybody OFF the map — EXCEPT
# that 0x4d80e0 first asks `FUN_0040a3f0(person, 4)`, "is the building on my
# cell a guard tower?", and if so puts him ON TOP of it instead: at the
# tower's SHAPES marker 1 (FUN_00404540(tower, 1, &pos) at 0x4d8181), on the
# map, drawn, with his height above the ground stored at +0x1c and added by
# the sprite draw (0x46f180). A hut's lodger gets `+0x35 |= 0x10` (the draw
# list skips him, 0x46ecbb) and is unlinked from the map (0x4ee4f0); the
# tower's gets neither. Both get `+0x0c |= 0x4000 | 0x800000`: 0x4000 makes
# the per-turn mover return at once (0x4e6d00), 0x800000 is "inside a
# building" (set only by 0x4d80e0's entry modes, cleared only by its exit
# mode, 0x4d81da) and the enemy scan never picks such a person (0x51eb9b).
# His state is 21 (0x15): the command finishes, IDLE's entry 0x4d6f90 sees
# 0x800000 and goes to 21, whose entry plays one animation (0x5a6e3a — the
# *_SIT anims, the shaman's STAND) and holds its last frame when +0x70 runs
# out (0x4d3715: `+0x35 |= 2`).
#
# Everything here is a pure function of decoded tables, so the suite holds it
# to the engine: gamedata/oracle/tower_stand.json is FUN_00404540 itself run
# in Unicorn over the real OBJS/SHAPES/smoke.txt (tools/oracle_cases.py).

const Person = preload("res://sim/Person.gd")

const BUILDING_TOWER := 4
const STATE_IN_BUILDING := 0x15          # 21 — 0x4d6f90 -> state 0x15 on +0xc & 0x800000
const FLAG_FROZEN := 0x4000              # +0x0c, 0x4d811f: FUN_004e6d00 returns at once
const FLAG_IN_BUILDING := 0x800000       # +0x0c, 0x4d812f / 0x4d822c, cleared 0x4d81da
const STAND_SLOT := 1                    # `push 1` at 0x4d817e -> FUN_00404540
const SMOKE_SLOTS := 3                   # 0x4045e1: slots 0..2 take smoke.txt's correction
const SHOT_LIFT := 0x10                  # 0x4bbcf0 tail: shot z += shooter +0x1c + 0x10
const TOWER_SCAN_BONUS := 4              # FUN_0051ff60: firewarrior radius +4 on a tower
const PREACH_RADIUS_INSIDE := 5          # 0x43a53c: +0xa9 = 3, += 2 inside a building


# THE FRAME THE TOWER MAN HOLDS — DECODED 2026-10-24 (guard-tower.md §4).
# State 21's entry FUN_004d3250 starts the sit with `+0x39 = 0` (frame) and
# `word +0x37 = 1` (the sub-step at 1, 0x4d3278) and returns
# L = frames·(step + 1). The entry runs at the END of a think (0x4d3b14 ->
# FUN_004ed640 -> FUN_004d2740), so that turn's stepper pass already steps; the
# per-turn body (0x4d3701) counts +0x70 down from the NEXT think and sets the
# freeze `+0x35 |= 2` on the think that reaches 0, before that turn's pass. A
# person's stepper passes once per turn (pray_pose_clock.md), so exactly L
# kind-2 passes run from (cnt 1, frame 0): with step 0 that ends on the LAST
# frame, with step 1 (the firewarrior's selector 18) back on frame 0.
static func held_frame(frames: int, step: int) -> int:
	if frames <= 1:
		return 0
	var cnt := 1
	var f := 0
	for _i in range(frames * (step + 1)):
		if cnt != 0:                       # the kind-2 pass, 0x4ee85e..0x4ee8a9
			cnt -= 1
			continue
		f += 1
		if f >= frames:
			f = 0
		cnt = step
	return f

# 0x5a6e3a, one byte per subtype at stride 2: the anim the state-21 entry plays
# (FUN_004d3250). 0xff = none. Names from the S_ANIM_* table at 0x5a6858.
const ENTRY_ANIM := {
	Person.M_PERSON_BRAVE: 0x49,           # S_ANIM_BRAVE_SIT
	Person.M_PERSON_WARRIOR: 0x4a,         # S_ANIM_WARRIOR_SIT
	Person.M_PERSON_RELIGIOUS: 0x4b,       # S_ANIM_RELIGIOUS_SIT
	Person.M_PERSON_SPY: 0x4c,             # S_ANIM_SPY_SIT
	Person.M_PERSON_SUPER_WARRIOR: 0x4d,   # S_ANIM_SUPER_SIT
	Person.M_PERSON_MEDICINE_MAN: 0x14,    # S_ANIM_SHAMEN_STAND
}


static func is_tower(building_subtype: int) -> bool:
	return building_subtype == BUILDING_TOWER


# The state-21 entry's anim id for a subtype, or -1.
static func entry_anim(subtype: int) -> int:
	return int(ENTRY_ANIM.get(subtype, -1))


# FUN_00404540(tower, slot, &pos) — slot 1 as FUN_004d80e0 calls it (any slot
# for the chimney, typerec[+0x33], Main._ai_delete_smoke). `sm` is
# gamedata/smoke/smoke.json, `model` the tower's model (obj117..obj120 — the
# tribe is in the model, BLDG flag 0x40 "add tribe to shape"), `angle` the
# building's 2048-per-turn facing, (bx, by) its +0x7a/+0x7c (the anchor cell's
# corner, `x & 0xfe00`). Returns engine (x, y) — 512 units to a cell,
# wrapping at 65536 — and the height above the ground h, which the engine
# returns in eax and stores at person +0x1c.
#
#   x = bx - SHAPES[+2]*0x100 + marker.x*0x20 (+ smoke.txt x * 4)
#   y = by - SHAPES[+3]*0x100 + marker.z*0x20 (+ smoke.txt z * 4)
#   h =                         marker.y*0x10 (+ smoke.txt y * 4)
#
# smoke.json stores the marker in the model's box-centre frame and the FRONT
# point in both frames; their difference is the SHAPES origin, so the anchor
# frame comes back exactly (every value is a multiple of 1/16).
static func stand_units(sm: Dictionary, model: String, angle: int, bx: int, by: int,
		slot := STAND_SLOT) -> Vector3i:
	var o := (angle >> 9) & 3             # `cdq; and 0x1ff; add; sar 9`: angle >= 0
	var models: Dictionary = sm.get("models", {})
	var doors: Dictionary = sm.get("doors", {})
	if not models.has(model) or not doors.has(model):
		return Vector3i(bx & 0xffff, by & 0xffff, 0)
	var rec: Dictionary = models[model]
	var per: Array = rec.get("attach_cells", [])
	var dr = (doors[model] as Array)[o] if o < (doors[model] as Array).size() else null
	if dr == null or o >= per.size() or per[o] == null:
		return Vector3i(bx & 0xffff, by & 0xffff, 0)
	var box: Array = rec.get("footprint_cells", [0, 0])
	var att = (per[o] as Array)[slot] if slot < (per[o] as Array).size() else null
	var ax := -float(box[0]) / 2.0          # an all-zero marker: the box corner
	var ah := 0.0
	var az := -float(box[1]) / 2.0
	if att != null:
		ax = float(att[0])
		ah = float(att[1])
		az = float(att[2])
	var front: Array = dr["front"]
	var front_grid: Array = dr["front_grid"]
	var x := bx + int(round((ax + float(front_grid[0]) - float(front[0])) * 512.0))
	var y := by + int(round((az + float(front_grid[1]) - float(front[1])) * 512.0))
	var h := int(round(ah * 256.0))
	var row := int(sm.get("model_to_row", {}).get(model, -1))
	if row >= 0 and slot < SMOKE_SLOTS:
		var off: Array = sm["offsets"][row][o]
		x += int(off[0]) * 4
		y += int(off[2]) * 4
		h += int(off[1]) * 4
	return Vector3i(x & 0xffff, y & 0xffff, h)


# The firewarrior's reload when he fires (0x51fc64): SW_FIRE_RATE_TOWER on a
# tower, SW_FIRE_RATE otherwise. constant.dat names no SW_FIRE_RATE_TOWER (it
# has SW_BLAST_RATE_TOWER, which binds nothing), so the binding at 0x5aa474
# is DEAD and the compiled 36 runs — slower than the ground's patched 25.
const FIRE_RATE_TOWER_COMPILED := 36


static func fire_rate(on_tower: bool, ground_rate: int, constants = null) -> int:
	if not on_tower:
		return ground_rate
	if constants != null and constants.has_method("geti"):
		return int(constants.geti("SW_FIRE_RATE_TOWER", FIRE_RATE_TOWER_COMPILED))
	return FIRE_RATE_TOWER_COMPILED


# The record half of FUN_004d80e0 mode 0's tower arm plus state 21's entry:
# what changes on the PERSON when he goes up. `b` is the tower's Buildings
# record (`id`, `model`, `angle`, `gx`, `gy`). The renderer's half — the
# sprite at the marker, the sit — is Main's.
static func occupy(p: Dictionary, people, b: Dictionary, sm: Dictionary) -> Vector3i:
	var st := stand_units(sm, String(b.get("model", "")), int(b.get("angle", 0)),
		int(b["gx"]) * 512, int(b["gy"]) * 512)
	p["tower"] = int(b["id"])
	p["tower_h"] = st.z                    # +0x1c (0x4d8186)
	p["px"] = st.x                         # FUN_004ee580 (0x4d81aa)
	p["py"] = st.y
	p["attack"] = null
	p["ordered"] = false
	p["cp_turns"] = 0                      # +0x83 = 0, FUN_00407150's tail
	if people != null:
		people.move_to(p, (st.x >> 9) & 127, (st.y >> 9) & 127)
		people.set_state(p, STATE_IN_BUILDING)
	else:
		p["gx"] = (st.x >> 9) & 127
		p["gy"] = (st.y >> 9) & 127
		p["state"] = STATE_IN_BUILDING
	p["flags"] = int(p.get("flags", 0)) | FLAG_FROZEN | FLAG_IN_BUILDING
	return st


# How high above the ground at his OWN point a tower occupant is drawn, in
# altitude units (256 to a world unit), whatever state he is in. The person
# sprite command draws at `+0x41 + +0x1c` (0x46f08a..0x46f18a: z = +0x41 less
# the interpolation term, then `movsx edx, [esi+0x1c] ; add edx, eax`), with no
# state or flag test. +0x1c is written only by the entry (0x4d8186), and
# nothing a duel runs writes it: the duel create, state 0x1d's entry
# FUN_00518480 (+0x41 only) and every sub-state in 0x518000..0x520000 are clear
# of it (combat.md 31.1). So a held defender in a mode-2 duel is drawn ON the
# tower, h over the ground under her — at the marker, then h over the front
# point once sub-state 2 snaps her there — never at ground level.
static func drawn_lift(p: Dictionary) -> int:
	return int(p.get("tower_h", 0)) if p.has("tower") else 0


# WHO MAY STAY INSIDE WHILE RUNNING A COMMAND — FUN_0043d510, called from the
# state-10 entry FUN_00432260 for anyone whose `+0x0c & 0x800000` is set. It
# switches on the command's type (`+0xa7`, written by FUN_00432df0 at
# 0x43335f) and keeps him in only for:
#
#   8     enter a building — the one he is already in (0x43d599)
#   0x15  attack — a FIREWARRIOR on a GUARD TOWER (FUN_0040a3f0(p, 4))
#   0x1c  attack that thing — the same, and FUN_00520170(p, target) in range
#   0x1f  preach (the tower sermon, FUN_004deff0)
#
# Everything else — a scan's attack for a brave or warrior, a computer
# player's build order, the human's move — goes through FUN_00409ed0 ->
# FUN_00407490(building, him): he is put out of the building and runs it from
# the ground. This is how a tower's man comes down (docs/engine/guard-tower.md
# §5.2, §6.3), and why only a firewarrior shoots from the top.
const CMD_ENTER := 8
const CMD_ATTACK := 0x15
const CMD_ATTACK_THING := 0x1c
const CMD_PREACH := 0x1f


static func stays_inside(subtype: int, cmd: int, on_tower: bool,
		target_is_own_building := false, in_range := false) -> bool:
	match cmd:
		CMD_ENTER:
			return target_is_own_building
		CMD_ATTACK:
			return subtype == Person.M_PERSON_SUPER_WARRIOR and on_tower
		CMD_ATTACK_THING:
			return subtype == Person.M_PERSON_SUPER_WARRIOR and on_tower and in_range
		CMD_PREACH:
			return true
	return false


# THE COMPUTER PLAYER'S OCCUPANT GOES TO BUILD — state 21's per-turn arm
# (case 0x14 of FUN_004d32b0, 0x4d3739..0x4d3770). Only for a person whose
# player is a computer (`player[+0xc1f] == 1`, 0x4d372b): `+0x83` counts the
# turns, and at `(thing index & 0xff) + 0x400` it is zeroed and FUN_004d9b50
# runs. `+0x83` is zeroed on the way in (FUN_00407150's tail) and by any new
# command (FUN_00436d00). Returns true on the turn FUN_004d9b50 is due.
const CP_BUILD_WAIT := 0x400


static func cp_build_due(p: Dictionary) -> bool:
	var n := int(p.get("cp_turns", 0)) + 1
	if n >= (int(p.get("thing", 0)) & 0xff) + CP_BUILD_WAIT:
		p["cp_turns"] = 0
		return true
	p["cp_turns"] = n
	return false


# FUN_004d9b50(person): never the shaman (`cmp [+0x2b], 7 ; je return 0`).
# Walk the plans (type-9 things, the list at [0x890324] through `+4`) for the
# FIRST of his own tribe whose crew `+0x9a` is under a quarter of its type's
# crew limit — `typerec[plan+0x9e][+0x14] >> 2` (BLDG_MAX_BUILD_<t>) — and give
# him command 6, build it (FUN_0043b3c0). That command is not one FUN_0043d510
# lets him run indoors, so he comes down and goes. `plans` is
# [{id, owner, subtype, crew}] in the engine's order - the LIVE list
# `[0x890324]` through +4 (0x4d9b61), newest thing first (things are linked at
# its head, 0x4ed9b8), so Main hands them newest first. DECODED. Returns the
# plan id, or -1.
static func pick_plan(p: Dictionary, plans: Array, types) -> int:
	if int(p.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN:
		return -1
	for q in plans:
		if int(q.get("owner", -1)) != int(p.get("owner", -2)):
			continue
		var lim: int = (types.crew_max(int(q.get("subtype", 0))) >> 2) if types != null else 0
		if int(q.get("crew", 0)) < lim:
			return int(q.get("id", -1))
	return -1


# FUN_004d80e0 mode 1 (0x4d81b8): the flags come off and he is an ordinary
# person on the ground again, in his type's default state. (+0x1c stays set
# until his first step off the tower's cell, 0x4e777a; ours drops it at once
# because the eject walks him to the door anyway.)
static func vacate(p: Dictionary, people) -> void:
	for k in ["tower", "tower_h", "px", "py", "cp_turns"]:
		p.erase(k)
	p["flags"] = int(p.get("flags", 0)) & ~(FLAG_FROZEN | FLAG_IN_BUILDING)
	# Mode 1 itself writes no state (0x4d81b8..0x4d821f: flags, relink, z and
	# velocity only); the default state here is ours, for a man coming down from
	# state 21. A LOCKED man (+0x0e & 0x10, e.g. Lightning's zap 0x2c) keeps
	# his: every state change in the engine's eject paths is behind that test
	# (0x408b24), so a struck tower occupant thrown out by the burn still dies.
	if (int(p.get("flags", 0)) & Person.FLAG_LOCKED) != 0:
		return
	var s := Person.idle_state(int(p.get("subtype", 0)))
	if people != null:
		people.set_state(p, s)
	else:
		p["state"] = s
