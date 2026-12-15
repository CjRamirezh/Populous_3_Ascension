extends RefCounted
#
# ARMAGEDDON — spell 18, effect 86, model 71. Decoded 2026-10-04 and again
# 2026-10-20 from D3DPopTB.exe; EVERY address and every number below is in
# docs/engine/decodes/armageddon.md (sections cited as §n). Four of its
# routines are held to the exe's own execution by oracle fixtures
# (arma_slot, arma_raise, arma_duel, arma_bounds -> test_arma_oracle).
#
# It is NOT a damage spell. It is a scripted endgame: the create (§2.1) wipes
# every wild man, angel, vehicle, effect, shot and soul, turns every building
# into one person, re-creates each tribe hidden at its reincarnation site with
# the biggest capped at 120, and starts an INVISIBLE controller thing (model
# 71) whose think (§3.1) runs three states:
#
#   0 RAISE   128 turns: shake every turn, the second 64 converge a 24x24
#             window on the arena template (§3.2)
#   1 GATHER  shamans placed on the terraces, then every 4th global turn each
#             tribe sends ONE person into person-state 0x27 at a formation slot
#             on its side of the arena (§3.4, §4)
#   2 BATTLE  38 turns, then the CHARGE; stragglers beyond 9 cells die; the
#             shamans duel every 32..63 turns until one tribe is left (§3.6)
#
# and tears itself down within 8 turns of the level being WON (§6).
#
# THIS FILE IS THE SIM HALF. Everything Main owns — nodes, camera, panel,
# input lock, sound, the sprite effects, the angels/vehicles/effects/shots/
# souls that live in Main's modules — comes through the Callables below, each
# of which has a headless default so the tests can run a whole Armageddon on
# People + World + Buildings alone. Events (`events`, drained by Main each
# turn) carry the presentation: {"kind": "mode", "on"}, "sound", "shake",
# "puff", "vanish", "camera", "end".
#
# APPROXIMATIONS, each marked at its site and in docs/decode-debt.md:
#   * (not an approximation) The first-turn building shatter in the raise (§3.2)
#     has nothing to shatter: the create destroys every building, the
#     controller first thinks a turn later, and nothing can build in between
#     (a shell's plan dies with it, input locked, AI off) - so it is omitted.
#   * (no longer one) Effect 77, DELETE_RS_PILLARS (§3.3): `player+0xa0d` is the
#     site's eight TALON STONE slots (written by MOVE_RS_PILLAR's create
#     FUN_0050c690, 0x50c759), and `+0x2d = 2` is the stone's SINK sub-state
#     (scenery state 6, 0x4a7fe7). `sink_pillar` hands slot i to Main. The
#     cadence (every 8th turn of the effect's own clock, slots 7 down to 0, then
#     it destroys itself) is the think's `0x515110`.

const PopWorld = preload("res://sim/World.gd")
const Person = preload("res://sim/Person.gd")
const Phys = preload("res://sim/EnginePhysics.gd")

# --- constants (§9) ---------------------------------------------------------
const STATE := 0x27                 # the new person state
const RAISE_TURNS := 0x80           # +0x72 starts here, 0x477336
const RAISE_START := 0x40           # the window moves from here, 0x477f41
const ARENA_R := 0x1600             # 11 cells, 0x477e3f
const WIN := 24                     # window side, 0x477daf
const WIN_LO := 11                  # window starts at centre - 11, 0x477dc7
const SHAKE_AMP := 0x10
const GATHER_DELAY := 0x18          # 0x4773ad
const POST_RELEASE := 0x64          # 0x4773b3
const CHARGE_WAIT := 0x26           # 0x47747f
const CHARGE_CHANT := 0x80          # 0x477485
const POP_CAP := 0x78               # 120, 0x477902
const BATCH_DIV := 0xb4             # 0x477ac6
const DEATH_R2 := 0x1440000         # 9 cells squared, 0x478846
const DUEL_MIN_POP := 2000          # 0x47874a
const SHIELD_TURNS := 100           # 0x4786ef
const FLAG3_BLAST_IMMUNE := 0x20000
const FLAG_FROZEN := 0x4000         # +0xc & 0x4000: movement skipped
const FLAG_DEFAULT_STATE := 0x10    # +0xc & 0x10: drop to the default state
# +0x10 & 0x80, Person.FLAG2_NOT_SELECTABLE: the re-create sets it and
# deselects (`or dword [ebp+0x10], 0x80 ; FUN_00445750(p, 0, 0)` at 0x477a4f),
# so the arena's people take no pick, no order and no cast until a state entry
# clears it (FUN_004d2740).
const FLAG2_NO_CAST := Person.FLAG2_NOT_SELECTABLE
const STROLL_DEFAULT_BASE := 58     # MEDICINE_MAN_SPEED after constant.dat (compiled 56)

# Sound events (§8.3, audio/SoundEvents.gd).
const SND_VOLC_START := 0xaf
const SND_VOLC_RISE := 0xb0
const SND_GHOST_DIE := 0x22
const SND_CHARGE1 := 0x2d
const SND_CHARGE2 := 0x2e
const SND_CHARGE3 := 0x2f
const SND_CHARGE99 := 0x30

const SPELL_ID := 18
const SPELL_BLAST := 2
const SPELL_LIGHTNING := 3

# The arena template (§3.2): the first 12 of 24 rows of the 24x24 altitude
# window at 0x59da28..0x59dea7 (576 u16, read backwards). Symmetric under both
# mirrors and the transpose, so rows 12..23 are rows 11..0 and the reading
# order cannot matter. Held to the exe by arma_raise (the last call lands the
# disc on it).
const TEMPLATE_ROWS := [
	[50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50],
	[50, 50, 50, 50, 50, 50, 50, 50, 50, 60, 50, 50, 50, 50, 60, 50, 50, 50, 50, 50, 50, 50, 50, 50],
	[50, 50, 50, 50, 50, 50, 50, 141, 247, 323, 212, 236, 236, 212, 323, 247, 141, 50, 50, 50, 50, 50, 50, 50],
	[50, 50, 50, 50, 50, 87, 247, 372, 463, 520, 393, 408, 408, 393, 520, 463, 372, 247, 87, 50, 50, 50, 50, 50],
	[50, 50, 50, 50, 113, 298, 442, 537, 592, 614, 459, 459, 459, 459, 614, 592, 537, 442, 298, 113, 50, 50, 50, 50],
	[50, 50, 50, 87, 298, 463, 568, 614, 615, 590, 399, 379, 379, 399, 590, 615, 614, 568, 463, 298, 87, 50, 50, 50],
	[50, 50, 50, 247, 442, 568, 618, 601, 539, 458, 225, 184, 184, 225, 458, 539, 601, 618, 568, 442, 247, 50, 50, 50],
	[50, 50, 141, 372, 537, 614, 601, 515, 385, 251, 50, 50, 50, 50, 251, 385, 515, 601, 614, 537, 372, 141, 50, 50],
	[50, 50, 247, 463, 592, 615, 539, 385, 198, 50, 50, 50, 50, 50, 50, 198, 385, 539, 615, 592, 463, 247, 50, 50],
	[50, 60, 323, 520, 614, 590, 458, 251, 50, 50, 50, 50, 50, 50, 50, 50, 251, 458, 590, 614, 520, 323, 60, 50],
	[50, 50, 212, 393, 459, 399, 225, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 225, 399, 459, 393, 212, 50, 50],
	[50, 50, 236, 408, 459, 379, 184, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 184, 379, 459, 408, 236, 50, 50],
]

static var _template := PackedInt32Array()


# T[24*j + i], window order (row j from centre-11, column i likewise).
static func template() -> PackedInt32Array:
	if _template.is_empty():
		_template.resize(WIN * WIN)
		for j in range(WIN):
			var row: Array = TEMPLATE_ROWS[j] if j < 12 else TEMPLATE_ROWS[WIN - 1 - j]
			for i in range(WIN):
				_template[WIN * j + i] = int(row[i])
	return _template


# --- the effect record (§3.1 field map) -------------------------------------
var active := false
var x := 0                    # +0x3d, snapped to a cell centre
var y := 0                    # +0x3f
var sub := 0                  # +0x2d  0 raise, 1 gather, 2 battle
var first := false            # +0xc & 0x40000000
var turn2e := 0               # +0x2e, its own turn counter
var cnt72 := RAISE_TURNS      # raise counter
var cnt6c := 0                # gather delay
var cnt74 := 0                # post-release delay
var cnt7a := 0                # charge countdown
var cnt78 := 0                # charge-chant window
var duel76 := 0               # turns to the next duel
var rot89 := 0                # duel rotation (never written: always 0)
var stage88 := 0              # camera spin stage 0..4
var j84 := false              # raise running
var j86 := false              # the one-shot job
var j87 := false              # releasing
var end8a := false            # tear down
var batch := {}               # owner -> release batch (+0x7c+p)
var side := {}                # owner -> arena side ordinal (+0x80+p)
var released := {}            # owner -> true once all out (player+0x93d & 0x100)
var seed := 0x0a53d717        # the module RNG; same arithmetic as the engine's
var events: Array = []
var fx77: Array = []          # live effect-77 instances {owner, age, runs}

# --- the three "switch" bits and the mode bit (§2.1, §12.3) -----------------
var scan_off := false         # [0x895da4] & 0x2000000: no person starts a fight
var ai_off := false           # & 0x100000: computer players suspended
var route_bypass := false     # & 0x400000: no route planner
var locked := false           # input lock, reason 0x20

# --- wiring ------------------------------------------------------------------
var world = null
var people = null
var buildings = null
var victory = null            # sim/Victory.gd
var player_count := 2
var local_player := 0
var single_player := true     # [0x89c661] & 8 clear
var cgt = null                # sim/CantGetThere.gd: state 0x21 dies under the mode

var spawn_person: Callable = Callable()    # (subtype, owner, gx, gy) -> Dictionary
var retire_person: Callable = Callable()   # (p) -> void
var remove_building: Callable = Callable() # (id) -> void
var purge_world: Callable = Callable()     # () -> void: what Main's modules own
var site_of: Callable = Callable()         # (owner) -> Vector2i, player+0x911
var make_shaman: Callable = Callable()     # (owner, gx, gy) -> Dictionary | null
var order_walk: Callable = Callable()      # (p, gx, gy) -> void (the shaman's stroll)
var order_guard: Callable = Callable()     # (p, cell, r8, r9, armageddon) -> void: GuardOrder.order
var cast_free: Callable = Callable()       # (spell_id, caster_owner, victim) -> void
var burn_cell: Callable = Callable()       # (cx, cy) -> void: BURN_CELL_OBSTACLES on a tree
var plans_abandon: Callable = Callable()   # () -> void
var plans_orphaned: Callable = Callable()  # () -> void: plans whose building was just converted
var sink_pillar: Callable = Callable()     # (owner, slot) -> bool: effect 77 sinks that talon stone


# subtype -> *_SPEED (constant.dat), shared with Celebration by Main.
var speed_base := {}


# FUN_004d6660, the run-speed roll (DECODED 2026-10-21, armageddon.md §4.1):
# base + rand % max(base >> 2, 1), doubled under Bloodlust (`+0x16 & 8`). The
# draw is the shared game RNG's when People is wired (the engine has one).
func run_speed(q: Dictionary) -> int:
	var base: int = int(speed_base.get(int(q["subtype"]), STROLL_DEFAULT_BASE))
	var r: int = int(people.rand()) if people != null else rand()
	var sp := base + r % maxi(base >> 2, 1)
	if (int(q.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		sp *= 2
	return sp


func rand() -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return seed


# =============================================================================
# WHO IS IN THE GAME  (FUN_00419480 / FUN_0041b5e0)
# =============================================================================

func _in_play(p: int) -> bool:
	if victory != null:
		if victory.slot_active.is_valid():
			return bool(victory.slot_active.call(p))
		return p < int(victory.player_count)
	return p < player_count


func _mark(p: int) -> int:
	return int(victory.mark.get(p, 0)) if victory != null else 0


# "Present" = FUN_00419480 returns 0: in play, and not eliminated more than six
# evaluator passes ago (§2.1).
func present(p: int) -> bool:
	return _in_play(p) and _mark(p) <= 0x60


# FUN_0041b5e0: in play and never eliminated.
func live_players() -> int:
	var n := 0
	for p in range(4):
		if _in_play(p) and _mark(p) == 0:
			n += 1
	return n


func _nplayers() -> int:
	return int(victory.player_count) if victory != null else player_count


# =============================================================================
# THE CREATE  —  FUN_00477060 (§1.4, §2.1)
# =============================================================================
# `ux`, `uy`: the impact point in engine units. Returns false when the gate
# refused (nothing is set).
func create(ux: int, uy: int) -> bool:
	# §1.4: after the level is WON or LOST the create refuses unless networked;
	# and it needs two live tribes. NOT guarded: a second cast while running —
	# the engine has no test either (the input lock keeps a human out).
	if victory != null and int(victory.outcome) != 0 and single_player:
		return false
	if live_players() < 2:
		return false
	active = true
	x = ((ux & 0xfe00) + 0x100) & 0xffff
	y = ((uy & 0xfe00) + 0x100) & 0xffff
	sub = 0
	first = true
	turn2e = 0
	cnt72 = RAISE_TURNS
	stage88 = 0
	end8a = false
	j84 = false
	j86 = false
	j87 = false
	rot89 = 0
	batch.clear()
	side.clear()
	released.clear()
	# --- global mode switches (0x4770d7..0x47715a)
	scan_off = true
	ai_off = true
	route_bypass = true
	locked = true
	Person.arma_mode = true
	if cgt != null:
		cgt.armageddon = true
	events.append({"kind": "mode", "on": true})
	events.append({"kind": "camera", "x": x, "y": y})
	# --- the per-player sides (0x477175..0x477198)
	var k := 0
	for p in range(_nplayers()):
		released[p] = false
		if present(p):
			side[p] = k
			k += 1
	# --- the purge (§2.2)
	_purge()
	# --- every building becomes people (§2.1)
	_buildings_to_people()
	# A plan that HAD a building was spared by the purge (only `+0x92 == 0` plans
	# are abandoned); destroying its shell destroys it too (the building delete
	# FUN_00403860 deletes building[+0x82], 0x403959).
	if plans_orphaned.is_valid():
		plans_orphaned.call()
	# --- re-create + scale the tribes (§2.4)
	_recreate_tribes()
	# --- formation indices (§2.5)
	_formation_indices()
	# FUN_0048a050(t, 0xaf, 2): call flag 2 = LOOP FOREVER (sdt-audio.md "Other call
	# flags"); the loop belongs to the effect thing and ends with it (teardown).
	events.append({"kind": "sound", "id": SND_VOLC_START, "x": x, "y": y, "flags": 2})
	return true


# §2.2. The people half lives here; everything Main owns comes through
# `purge_world`.
func _purge() -> void:
	if people != null:
		for p in people.list.duplicate():
			var st := int(p["subtype"])
			if st == Person.M_PERSON_WILD or st == Person.M_PERSON_ANGEL:
				events.append({"kind": "vanish", "gx": int(p["gx"]), "gy": int(p["gy"]),
					"owner": int(p["owner"]), "sound": SND_GHOST_DIE})
				_retire(p)
	if buildings != null:
		for id in buildings.items.keys().duplicate():
			if buildings.items.has(id) and int(buildings.items[id].get("occupants", 0)) > 0:
				buildings.eject_all(int(id))
	if plans_abandon.is_valid():
		plans_abandon.call()
	if purge_world.is_valid():
		purge_world.call()


func _retire(p: Dictionary) -> void:
	if retire_person.is_valid():
		retire_person.call(p)
	elif people != null:
		people.remove(p)


func _spawn(subtype: int, owner: int, gx: int, gy: int) -> Variant:
	if spawn_person.is_valid():
		return spawn_person.call(subtype, owner, gx, gy)
	return people.spawn(subtype, owner, gx, gy)


# Building +0x40/+0x41 (§2.1): how many people a building becomes and which.
# Read from gamedata/building_types.json's raw record (no binding patches
# either byte); test_arma_building_table holds this to the file.
static func building_people(types, subtype: int) -> Vector2i:
	if types != null:
		var rec: Dictionary = types.rec(subtype)
		var raw := String(rec.get("raw", ""))
		if raw.length() >= 132:
			return Vector2i(raw.substr(128, 2).hex_to_int(), raw.substr(130, 2).hex_to_int())
	var f: Array = BUILDING_PEOPLE.get(subtype, [0, 0])
	return Vector2i(int(f[0]), int(f[1]))


# The same two bytes as they stand in the exe (§2.1), for an install without
# building_types.json; the test holds the file to this table.
const BUILDING_PEOPLE := {
	1: [1, 2], 2: [1, 2], 3: [1, 2], 4: [1, 2], 5: [1, 4], 6: [1, 5], 7: [1, 3],
	8: [1, 6], 13: [1, 2], 14: [1, 2], 15: [1, 2], 16: [1, 2],
}


func _buildings_to_people() -> void:
	if buildings == null:
		return
	# The engine's restarting scan finds each building once and creates in
	# thing-list order; ours is registration order.
	for id in buildings.items.keys().duplicate():
		if not buildings.items.has(id):
			continue
		var b: Dictionary = buildings.items[id]
		var rec: Vector2i = building_people(buildings.types, int(b.get("subtype", 0)))
		for _j in range(rec.x):
			_spawn(rec.y, int(b.get("owner", -1)), int(b["gx"]), int(b["gy"]))
		if remove_building.is_valid():
			remove_building.call(int(id))
		else:
			buildings.unregister(int(id))


# §2.4 FUN_00477890. Returns the per-owner subtype counts it created (tests).
func _recreate_tribes() -> Dictionary:
	var cnt := {}
	var maxpop := 1
	for p in range(_nplayers()):
		var row := []
		for s in range(9):
			row.append(people.count(p, s) if people != null else 0)
		cnt[p] = row
	for p in range(_nplayers()):
		if present(p):
			maxpop = maxi(maxpop, people.count(p))
	var scale: int = (0x78000 / maxpop) if maxpop > POP_CAP else 0x1000
	for p in range(_nplayers()):
		if not present(p):
			continue
		for s in range(1, 9):
			if s == 1 or s == 7 or s == 8:
				cnt[p][s] = 0
			elif int(cnt[p][s]) > 0:
				cnt[p][s] = maxi(1, (int(cnt[p][s]) * scale) >> 12)
	# EVERY owned non-shaman person, present tribe or not.
	for q in people.list.duplicate():
		if int(q["owner"]) != Person.OWNER_NONE and int(q["subtype"]) != Person.M_PERSON_MEDICINE_MAN:
			_retire(q)
	var made := {}
	for p in range(_nplayers()):
		if not present(p):
			continue
		var site := _site(p)
		for s in range(1, 9):
			for _k in range(int(cnt[p][s])):
				var q = _spawn(s, p, site.x, site.y)
				if q == null:
					continue
				q["flags2"] = int(q["flags2"]) | FLAG2_NO_CAST
				q["hidden"] = true
				q["flags"] = int(q.get("flags", 0)) | FLAG_FROZEN
				q["px"] = site.x * 512 + 256
				q["py"] = site.y * 512 + 256
				made[p] = int(made.get(p, 0)) + 1
	for p in range(_nplayers()):
		if not present(p):
			continue
		batch[p] = maxi(1, people.count(p) / BATCH_DIV)
		var site := _site(p)
		var sh = shaman_of(p)
		if sh == null:
			if make_shaman.is_valid():
				sh = make_shaman.call(p, site.x, site.y)
			else:
				sh = _spawn(Person.M_PERSON_MEDICINE_MAN, p, site.x, site.y)
			if sh != null:
				sh["arma_new"] = true
		if sh != null:
			_place(sh, site.x * 512 + 256, site.y * 512 + 256)
			sh["hidden"] = true
			events.append({"kind": "puff", "gx": site.x, "gy": site.y, "owner": p})
	return made


func _site(p: int) -> Vector2i:
	if site_of.is_valid():
		return site_of.call(p)
	return Vector2i(64, 64)


# The player's shaman thing (+0x89d): a real one, never a Ghost Army copy.
func shaman_of(owner: int) -> Variant:
	if people == null:
		return null
	for p in people.list:
		if int(p["owner"]) == owner and int(p["subtype"]) == Person.M_PERSON_MEDICINE_MAN \
				and (int(p["flags2"]) & Person.FLAG2_GHOST) == 0 and not bool(p.get("dead", false)):
			return p
	return null


# A person's engine position: px/py when he has them, else where Main's walker
# has him (fx/fy in cells), else his cell's centre. Main's walker DROPS px/py
# the moment it moves someone, so a reader cannot assume them.
static func unit_pos(q: Dictionary) -> Vector2i:
	if q.has("px") and q.has("py"):
		return Vector2i(int(q["px"]) & 0xffff, int(q["py"]) & 0xffff)
	if q.has("fx") and q.has("fy"):
		return Vector2i((int(round(float(q["fx"]) * 512.0)) + 256) & 0xffff,
			(int(round(float(q["fy"]) * 512.0)) + 256) & 0xffff)
	return Vector2i(int(q.get("gx", 0)) * 512 + 256, int(q.get("gy", 0)) * 512 + 256)


# FUN_004ee580: put a person at an engine point, relinked on the cell index and
# with every walk Main had given him dropped (his px/py are the truth now).
func _place(p: Dictionary, px: int, py: int) -> void:
	px &= 0xffff
	py &= 0xffff
	p["px"] = px
	p["py"] = py
	var gx := px >> 9
	var gy := py >> 9
	if people != null:
		people.move_to(p, gx, gy)
	else:
		p["gx"] = gx
		p["gy"] = gy
	p["tx"] = gx
	p["ty"] = gy
	p["hx"] = gx
	p["hy"] = gy
	p["fx"] = float(gx)
	p["fy"] = float(gy)
	p["t"] = 1.0
	p["ordered"] = false
	p["to_hut"] = 0
	p["fight"] = 0
	p["held"] = 0
	p.erase("path")
	p.erase("sub")
	p.erase("stand")
	p.erase("attack")
	if world != null:
		p["pz"] = Phys.ground_at(world, px, py)


# §2.5: the formation index +0x74 — warriors, braves, preachers, spies,
# firewarriors, in that order, counted from 1 over each present tribe's people
# (the shaman's is 0).
func _formation_indices() -> void:
	for p in range(_nplayers()):
		if not present(p):
			continue
		var sh = shaman_of(p)
		if sh != null:
			sh["form"] = 0
		var counter := 1
		for s in [3, 2, 4, 5, 6]:
			for q in _people_of(p):
				if int(q["subtype"]) == s:
					q["form"] = counter
					counter += 1


# The player's people in the census list's order: oldest created first (§3.4).
func _people_of(owner: int) -> Array:
	var out: Array = []
	if people == null:
		return out
	for q in people.list:
		if int(q["owner"]) == owner and not bool(q.get("dead", false)):
			out.append(q)
	return out


# =============================================================================
# POSITIONS ROUND THE ARENA  —  FUN_004783a0 (§4.2), oracle arma_slot
# =============================================================================
const _BASE := [0, 0x400, 0x200, 0x600]


static func polar(px: int, py: int, a: int, r: int) -> Vector2i:
	r = ((r + 0x8000) & 0xffff) - 0x8000
	if r == 0:
		return Vector2i(px, py)
	a &= 0x7ff
	return Vector2i((px + ((Phys.sin16(a) * r) >> 16)) & 0xffff,
		(py + ((Phys.cos16(a) * r) >> 16)) & 0xffff)


# index > 0 a formation slot, 0 the shaman's spot, < 0 a wander point (one RNG
# step). Returns {"x","y","seed"}.
static func slot(side_ord: int, index: int, pop: int, cx: int, cy: int, rseed: int) -> Dictionary:
	var base: int = _BASE[side_ord & 3]
	var pos := Vector2i(cx, cy)
	if index > 0:
		var i := index - 1
		var ring := maxi(6, pop / 8)
		var row := i / ring
		var col := i % ring
		var a := (base + col * (0xaa / ring) - 0x55) & 0x7ff
		pos = polar(pos.x, pos.y, a, 0xa00)
		pos = polar(pos.x, pos.y, base, (row * 0xa0) & 0xffff)
	elif index == 0:
		pos = polar(pos.x, pos.y, (base - 0x8e) & 0x7ff, 0xd40)
	else:
		var v: int = (rseed * 0x24a1 + 0x24df) & 0xffffffff
		rseed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
		pos = polar(pos.x, pos.y, base - (rseed % 0x11c) - 0x8e, 0xec0)
	return {"x": pos.x, "y": pos.y, "seed": rseed}


func slot_for(owner: int, index: int) -> Vector2i:
	var pop: int = people.count(owner) if people != null else 0
	var r := slot(int(side.get(owner, 0)), index, pop, x, y, seed)
	seed = int(r["seed"])
	return Vector2i(int(r["x"]), int(r["y"]))


# =============================================================================
# THE RAISE  —  FUN_00477d50 (§3.2), oracle arma_raise
# =============================================================================
# The torus distance FUN_004503f0: signed-word deltas wrapped at 0x8000, then
# an integer square root.
static func dist_units(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := absi(Phys.s16(bx) - Phys.s16(ax))
	var dy := absi(Phys.s16(by) - Phys.s16(ay))
	if dx > 0x8000:
		dx = 0x10000 - dx
	if dy > 0x8000:
		dy = 0x10000 - dy
	return PopWorld.isqrt(dx * dx + dy * dy)


# FUN_00450450: the SQUARED torus distance (§4.4).
static func dist2(ax: int, ay: int, bx: int, by: int) -> int:
	var dx := absi(Phys.s16(bx) - Phys.s16(ax))
	var dy := absi(Phys.s16(by) - Phys.s16(ay))
	if dx > 0x8000:
		dx = 0x10000 - dx
	if dy > 0x8000:
		dy = 0x10000 - dy
	return dx * dx + dy * dy


# One call of the raise on `w` for the effect at (cx, cy) with counter `cnt`.
# Static so the oracle can hand it a bare World. Returns the cells it set.
static func raise_step(w, cx: int, cy: int, cnt: int, burn := Callable()) -> int:
	var ccx := (cx >> 9) & 127
	var ccy := (cy >> 9) & 127
	var t := template()
	var moved := 0
	if cnt == RAISE_TURNS:
		# 0x477ef8: with fog on ([0x895da8] & 4) EVERY cell of the 24x24 window is
		# revealed (FUN_00450610 mode 3) - the 11-cell disc gates only the burn
		# below (armageddon.md 14, oracle c2_arma_reveal).
		if w.fog_on:
			for j in range(WIN):
				for i in range(WIN):
					w.reveal(3, (ccx - WIN_LO + i) & 127, (ccy - WIN_LO + j) & 127)
		if burn.is_valid():
			for j in range(WIN):
				for i in range(WIN):
					var cell := Vector2i((ccx - WIN_LO + i) & 127, (ccy - WIN_LO + j) & 127)
					if dist_units(cell.x * 512, cell.y * 512, cx, cy) <= ARENA_R:
						burn.call(cell.x, cell.y)
	if cnt <= RAISE_START:
		for j in range(WIN):
			for i in range(WIN):
				var gx := (ccx - WIN_LO + i) & 127
				var gy := (ccy - WIN_LO + j) & 127
				if dist_units(gx * 512, gy * 512, cx, cy) <= ARENA_R:
					var a: int = w.get_alt(gx, gy)
					var na: int = a + (int(t[WIN * j + i]) - a) / cnt
					if na != a:
						w.set_alt(gx, gy, na)
						moved += 1
	return moved


# =============================================================================
# THE THINK  —  FUN_004772e0 (§3.1)
# =============================================================================
func turn() -> Array:
	events.clear()
	_tick_fx77()
	if not active:
		return events
	turn2e += 1
	var charge99 := false
	match sub:
		0:
			if first:
				stage88 = 0
				j84 = true
				j86 = true
				cnt72 = RAISE_TURNS
				first = false
			if j84:
				j84 = not _raise_turn()
			if j86:
				j86 = not _one_shot()
			if not j84:
				sub = 1
				first = true
		1:
			if first:
				first = false
				cnt6c = GATHER_DELAY
				cnt74 = POST_RELEASE
				_gather_place()
			if cnt6c != 0:
				cnt6c -= 1
				if cnt6c == 0:
					j87 = true
			if j87:
				j87 = not _release_pass()
			if cnt6c == 0 and not j87 and cnt74 != 0:
				cnt74 -= 1
				if cnt74 == 0:
					sub = 2
					first = true
		2:
			if first:
				first = false
				var r := rand()
				cnt7a = CHARGE_WAIT
				cnt78 = CHARGE_CHANT
				duel76 = (r & 0x1f) + 0x20
			if cnt7a != 0:
				cnt7a -= 1
				if cnt7a == 0:
					_charge()
					charge99 = true
			if cnt7a == 0:
				_duel_turn()
				if cnt78 != 0:
					cnt78 -= 1
	# camera-spin stage, every 32nd own turn, 1 -> 4
	if stage88 != 0 and (turn2e & 0x1f) == 0 and stage88 < 4:
		stage88 += 1
	# chants
	for p in range(_nplayers()):
		if not present(p):
			continue
		if sub == 1:
			var n := _count_state(p, STATE)
			if n > 0:
				var ev := SND_CHARGE1 if n < 6 else (SND_CHARGE2 if n < 0x12 else SND_CHARGE3)
				var d := maxi(2, (people.count(p) - n) / 4)
				if rand() % d == 1:
					events.append({"kind": "sound", "id": ev, "owner": p, "x": x, "y": y})
		elif sub == 2 and cnt7a == 0 and cnt78 != 0:
			if (rand() & 1) == 0:
				charge99 = true
		if charge99:
			events.append({"kind": "sound", "id": SND_CHARGE99, "owner": p, "x": x, "y": y})
	# bounds (§4.4) — the person-think epilogue in the engine, every owned person
	_bounds_all()
	# the end test, every 8th own turn (§3.1)
	if (turn2e & 7) == 0:
		if single_player and victory != null and int(victory.outcome) == 1:
			end8a = true
	if end8a:
		teardown(false)
	return events


# Effect 77's think (FUN_00515110): once every 8 of its own turns it takes slot
# 7, 6 ... 0 of the owner's site stones (`player+0xa0d`) and, if alive, sets its
# sub-state to 2, the sink (`+0x2d = 2`, `+0x0c |= 0x40000000`); after the
# eighth it destroys itself. The effect outlives the controller's tear-down.
func _tick_fx77() -> void:
	for e in fx77.duplicate():
		e["age"] = int(e["age"]) + 1
		if (int(e["age"]) & 7) != 0:
			continue
		if sink_pillar.is_valid():
			sink_pillar.call(int(e["owner"]), 7 - int(e["runs"]))
		e["runs"] = int(e["runs"]) + 1
		if int(e["runs"]) >= 8:
			fx77.erase(e)


func _count_state(owner: int, st: int) -> int:
	var n := 0
	for q in people.list:
		if int(q["owner"]) == owner and int(q["state"]) == st:
			n += 1
	return n


func _raise_turn() -> bool:
	events.append({"kind": "shake", "amp": SHAKE_AMP})
	if cnt72 == RAISE_TURNS:
		events.append({"kind": "sound", "id": SND_VOLC_RISE, "x": x, "y": y})
	if cnt72 == RAISE_START:
		stage88 = 1
	if world != null:
		raise_step(world, x, y, cnt72, burn_cell)
	cnt72 -= 1
	return cnt72 <= 0


# §3.3 FUN_004781d0: the reincarnation site dismantled — effect 77 sinks its
# talon stones, the site's no-build disc is cleared (Main's halves); the sim
# half is the ghost army's removal.
func _one_shot() -> bool:
	for p in range(_nplayers()):
		if not present(p):
			continue
		events.append({"kind": "dismantle_site", "owner": p})
		fx77.append({"owner": p, "age": 0, "runs": 0})
		for q in _people_of(p):
			if (int(q["flags2"]) & Person.FLAG2_GHOST) != 0:
				_retire(q)
	return true


# §3.4 FUN_00478860: the shamans onto their terraces.
func _gather_place() -> void:
	for p in range(_nplayers()):
		if not present(p):
			continue
		var sh = shaman_of(p)
		if sh == null:
			var site := _site(p)
			sh = make_shaman.call(p, site.x, site.y) if make_shaman.is_valid() \
				else _spawn(Person.M_PERSON_MEDICINE_MAN, p, site.x, site.y)
			if sh == null:
				continue
		var pos := slot_for(p, 0)
		_place(sh, pos.x, pos.y)
		sh["flags"] = int(sh.get("flags", 0)) & ~FLAG_FROZEN
		sh["hidden"] = false
		sh["facing"] = Phys.bearing(Phys.s16(x - pos.x), Phys.s16(y - pos.y))
		sh["drawn"] = sh["facing"]
		events.append({"kind": "puff", "gx": pos.x >> 9, "gy": pos.y >> 9, "owner": p})


# §3.4 FUN_004780e0: one GLOBAL turn in four, each tribe sends `batch` people
# into the formation. Returns true when every tribe had already been flagged.
func _release_pass() -> bool:
	if people != null and (people.turn_count & 3) != 0:
		return false
	var done := true
	for p in range(_nplayers()):
		if not present(p) or bool(released.get(p, false)):
			continue
		done = false
		var any := false
		var k := 0
		var n: int = int(batch.get(p, 1))
		for q in _people_of(p):
			if k >= n:
				break
			if int(q["state"]) != STATE:
				any = true
				k += 1
				if (int(q.get("flags", 0)) & Person.FLAG_LOCKED) == 0:
					enter(q)
		if not any:
			released[p] = true
	return done


# =============================================================================
# THE PERSON STATE 0x27  (§4.1)
# =============================================================================
# FUN_004dfac0, the enter.
func enter(q: Dictionary) -> void:
	q["prev_state"] = int(q["state"])
	q["state"] = STATE
	if int(q["subtype"]) == Person.M_PERSON_MEDICINE_MAN:
		q["state_sub"] = 3
		_sub_enter(q, 3)
	else:
		var pos := slot_for(int(q["owner"]), int(q.get("form", 1)))
		_place(q, pos.x, pos.y)
		events.append({"kind": "puff", "gx": pos.x >> 9, "gy": pos.y >> 9, "owner": int(q["owner"])})
		q["state_sub"] = 1
		_sub_enter(q, 1)
		q["hidden"] = false
	q["flags"] = int(q.get("flags", 0)) & ~FLAG_FROZEN
	var up := unit_pos(q)
	var ang := Phys.bearing(Phys.s16(x - up.x), Phys.s16(y - up.y))
	q["facing"] = ang
	q["drawn"] = ang
	q["speed"] = 0
	q["fanim"] = "stand"


# The sub-state entries (table 0x4e0250).
func _sub_enter(q: Dictionary, s: int) -> void:
	q["state_sub"] = s
	match s:
		0:
			q["state_timer"] = (rand() & 0xf) + 8
		1:
			q["speed"] = 0
			q["state_timer"] = (rand() & 0x1f) + 0x20
			q["fanim"] = "stand"
		3:
			q["speed"] = 0
			q["state_timer"] = (rand() & 0x1f) + 0x18
			q["fanim"] = "stand"
			var up3 := unit_pos(q)
			var ang := Phys.bearing(Phys.s16(x - up3.x), Phys.s16(y - up3.y))
			q["facing"] = ang
			q["drawn"] = ang
		5:
			var d := slot_for(int(q["owner"]), -1)
			q["arma_dest"] = d
			q["speed"] = run_speed(q)
			q["fanim"] = "run"
			var up5 := unit_pos(q)
			var ang := Phys.bearing(Phys.s16(d.x - up5.x), Phys.s16(d.y - up5.y))
			q["facing"] = ang
			q["drawn"] = ang


# FUN_004dfcc0, the think (per turn, from People._state_turn).
func think(q: Dictionary) -> void:
	var s := int(q["state_sub"])
	match s:
		0:
			q["state_timer"] = int(q["state_timer"]) - 1
			if int(q["state_timer"]) <= 0:
				_sub_enter(q, 1 if cnt7a != 0 else 0)
		1:
			q["state_timer"] = int(q["state_timer"]) - 1
			if int(q["state_timer"]) <= 0:
				_sub_enter(q, 0)
		3:
			q["state_timer"] = int(q["state_timer"]) - 1
			if int(q["state_timer"]) <= 0:
				_sub_enter(q, 5)
		5:
			# walk toward the wander point; arrive inside 0x238 on both axes
			var d: Vector2i = q.get("arma_dest", Vector2i(x, y))
			var here := unit_pos(q)
			var dx := Phys.s16(d.x - here.x)
			var dy := Phys.s16(d.y - here.y)
			if absi(dx) < 0x238 and absi(dy) < 0x238:
				_sub_enter(q, 3)
			else:
				var ang := Phys.bearing(dx, dy)
				var nxt := Phys.move(here.x, here.y, ang, mini(int(q["speed"]),
					int(sqrt(float(dx * dx + dy * dy)))))
				q["facing"] = ang
				q["drawn"] = ang
				_place(q, nxt.x, nxt.y)
		_:
			pass


# =============================================================================
# THE CHARGE  —  FUN_00478500 (§3.5, §13 Phase C; combat.md §21.8 step 5)
# =============================================================================
# Every non-shaman follower gets the shared guard-area order {0xb, flags 0,
# centre cell, 14, 14} at queue slot 0 and drops to his default state so the
# executor runs it. Under Armageddon the order keeps its 14s (GuardOrder
# .new_command's armageddon arm): a 15x15 pick square, the 16-cell gate. The
# fight is then the guard order's own; the ordinary scan stays off.
const CHARGE_AREA := 14
func _charge() -> void:
	var cg := Vector2i(x >> 9, y >> 9)
	for p in range(_nplayers()):
		if not present(p):
			continue
		for q in _people_of(p):
			if int(q["subtype"]) == Person.M_PERSON_MEDICINE_MAN:
				continue
			if int(q["state"]) == STATE:
				q["prev_state"] = STATE
				q["state"] = Person.idle_state(int(q["subtype"]))
				q["state_sub"] = 0
				q["fanim"] = ""
			q["flags"] = int(q.get("flags", 0)) & ~FLAG_DEFAULT_STATE
			if order_guard.is_valid():
				order_guard.call(q, cg, CHARGE_AREA, CHARGE_AREA, true)


# =============================================================================
# THE SHAMAN DUEL  —  FUN_00478610 (§3.6), oracle arma_duel
# =============================================================================
func _duel_turn() -> void:
	duel76 -= 1
	if duel76 > 0:
		return
	duel76 = (rand() & 0x1f) + 0x20
	var shs: Array = []
	var pops: Array = []
	for p in range(_nplayers()):
		if not present(p):
			continue
		var sh = shaman_of(p)
		if sh != null:
			shs.append(sh)
			pops.append(people.count(p))
	var n := shs.size()
	if n <= 1:
		return
	duel_apply(shs, pops, rot89, cast_free)


# The body of the duel after the timer, on explicit shamans and populations so
# the oracle can drive it. `cast` is Callable(spell_id, caster_owner, victim).
static func duel_apply(shs: Array, pops: Array, rot: int, cast: Callable) -> Dictionary:
	var n := shs.size()
	for k in range(n):
		var sh: Dictionary = shs[k]
		if int(pops[k]) > 1:
			sh["shield_turns"] = SHIELD_TURNS
			sh["flags3"] = int(sh["flags3"]) | (FLAG3_BLAST_IMMUNE | Person.FLAG3_SHIELDED)
		else:
			sh["shield_turns"] = 0
			if (int(sh["flags3"]) & Person.FLAG3_SHIELDED) != 0:
				sh["health"] = 1
			sh["flags3"] = int(sh["flags3"]) & ~(FLAG3_BLAST_IMMUNE | Person.FLAG3_SHIELDED)
	var victim := -1
	var best := DUEL_MIN_POP
	for k in range(n):
		if int(pops[k]) < best:
			best = int(pops[k])
			victim = k
	var c := (((rot + 0x80) & 0xff) - 0x80) + 1
	var caster := -1
	for _i in range(n):
		if c >= n:
			c = 0
		if c != victim:
			caster = c
			break
		c += 1
	var spell := SPELL_BLAST if (int((shs[victim] as Dictionary)["flags3"]) & FLAG3_BLAST_IMMUNE) != 0 \
		else SPELL_LIGHTNING
	if victim >= 0 and caster >= 0 and cast.is_valid():
		cast.call(spell, int((shs[caster] as Dictionary)["owner"]), shs[victim])
	return {"victim": victim, "caster": caster, "spell": spell}


# =============================================================================
# THE DEATH RING  —  FUN_00478820 (§4.4), oracle arma_bounds
# =============================================================================
static func out_of_bounds(st: int, cd: int, cx: int, cy: int, px: int, py: int) -> bool:
	return st >= 2 and cd == 0 and dist2(cx, cy, px, py) > DEATH_R2


func _bounds_all() -> void:
	if sub < 2 or cnt7a != 0 or people == null:
		return
	for q in people.list:
		if int(q["owner"]) == Person.OWNER_NONE or bool(q.get("dead", false)):
			continue
		var at := unit_pos(q)
		if out_of_bounds(sub, cnt7a, x, y, at.x, at.y):
			q["health"] = 0


# =============================================================================
# THE END  —  FUN_00477780 (§6.2)
# =============================================================================
# Shift+Esc (§6.1): the same flag the think sets.
func abort() -> void:
	if active:
		end8a = true


func teardown(skip_orders: bool) -> void:
	if not active:
		return
	active = false
	scan_off = false
	ai_off = false
	route_bypass = false
	Person.arma_mode = false
	if cgt != null:
		cgt.armageddon = false
	events.append({"kind": "mode", "on": false})
	# The controller is destroyed (FUN_004ef180(ARMA)): its looping 0xaf stops.
	events.append({"kind": "sound_stop", "id": SND_VOLC_START})
	if not skip_orders and people != null:
		var cg := Vector2i(x >> 9, y >> 9)
		for p in range(_nplayers()):
			if not present(p):
				continue
			var sh = shaman_of(p)
			if sh != null and order_walk.is_valid():
				order_walk.call(sh, cg.x, cg.y)
	# FUN_00418ce0(player, 0x27): everyone still in 0x27 -> his default state.
	if people != null:
		for q in people.list:
			if int(q["state"]) == STATE:
				q["prev_state"] = STATE
				q["state"] = Person.idle_state(int(q["subtype"]))
				q["state_sub"] = 0
				q["fanim"] = ""
	events.append({"kind": "end"})
	stage88 = 0
	end8a = false
