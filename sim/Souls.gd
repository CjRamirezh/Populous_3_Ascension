# Souls — what happens after a person dies: the fall, the corpse, the ascent,
# and the shaman's reincarnation. Thing type 10 subtype 0x0c.
#
# Decoded in docs/formats/unit-state-visuals.md section A (and E.1 for the
# shaman's mana); this header only names the addresses the constants came from.
#
#   create   FUN_00502910 @0x502910   from the death handler FUN_004d5cf0
#                                     at 0x4d5e74, for EVERY person death
#   think    FUN_005029d0 @0x5029d0   a 7-way switch on the phase +0x2d
#
#   phase  timer +0x6e    what
#     0         4         the body falls      (*_FALL, action row 19)
#     1       128         it lies there       (*_LAY,  action row 18)
#     2         3         it rises            (*_RISE, action row 20)
#     3        32         the ASCENT — 40 units a turn, last RISE frame
#                         frozen, 50% blend; carried wood is shed once the
#                         soul is a cell (0x200) above the ground
#     4       300         invisible; at 5 turns left a SHAMAN's soul lights
#                         her tribe's reincarnation site, if the tribe has no
#                         live shaman (0x502d03..0x502d51)
#     5         -         reincarnate, then the soul is destroyed
#
# A person who died IN WATER, and any wild man, skips straight to phase 3.
#
# WHAT COMES BACK. `soul[+0x75]` is what is re-placed: 7 for a shaman, and 1 —
# A WILD MAN — for everybody else (0x502946 sets 1 and 0x50296c, the only other
# writer, overwrites it for subtype 7). DECODED, all three parts: every brave,
# warrior, preacher, spy and firewarrior that dies becomes a wild man 467 turns
# later, at a random spot (FUN_005022d0, wild_drop_point — not near where he
# fell) and only while the wild-population gate FUN_004da9e0 passes
# (wild_gate_core). Mid-game the gate is normally shut, so the soul vanishes.
#
# DEPARTURES, named:
#   * (Was: "near where he fell", the cell itself. FUN_005022d0 is now
#     decoded and it is not near anything — see wild_drop_point.)
#   * The wild man's owner: FUN_004da0f0 is passed `soul[+0x68]`, which is only
#     written for a shaman; for anyone else it is whatever the allocator left
#     there. Here: unowned, which is what a wild man always is elsewhere.
#   * The splash over water in phase 2 and the site's light-up effect (thing
#     type 7 subtype 8, FUN_0050c830) are visual and are reported as events for
#     the renderer, not simulated.
#   * There is NO descent: the return makes her standing in her idle state at
#     the site's own coordinates (FUN_004da0f0 -> FUN_004d23d0, z = ground,
#     docs/engine/decodes/shaman_reincarnation_time.md 3.5). Phase 5 with the
#     tribe's shaman live keeps the soul and retries every turn (3.3).

const Person = preload("res://sim/Person.gd")

const PHASE_FALL := 0
const PHASE_LAY := 1
const PHASE_RISE := 2
const PHASE_ASCENT := 3
const PHASE_WAIT := 4
const PHASE_RETURN := 5

const PHASE_TURNS := [4, 128, 3, 32, 300]   # 0x5029f9 0x502a87 0x502af4 0x502bad 0x502ce9
const ASCENT_STEP := 0x28                   # 40 units a turn, 0x502c2b
const WOOD_DROP_HEIGHT := 0x200             # one cell above ground, 0x502c53
const WOOD_PER_LOG := 0x64                  # 100, 0x502c80
const SITE_LIGHT_AT := 5                    # `cmp +0x6e, 5` at 0x502d03

# The action-table rows the three body phases draw (0x5a6ea6, 0x5a6e94 and
# 0x5a6eb8 are rows 19, 18 and 20 of the table at 0x5a6d50).
const ACTION_FALL := 19
const ACTION_LAY := 18
const ACTION_RISE := 20

var list: Array = []
var events: Array = []
# The returning wild man's spot: FUN_005022d0 (wild_drop_point). Main wires
# it with the world, the engine RNG and the building test; unwired (tests),
# he comes back on his own cell as before.
var place_wild: Callable = Callable()

# FUN_004da9e0, the gate on phase 5 (0x502db8): a non-shaman soul is re-placed
# as a wild man only while it says yes; otherwise the soul is destroyed with no
# replacement (0x502df2 -> 0x502e6a). Main wires it from the live counts;
# unwired (tests) every soul comes back, as before the gate was read.
var wild_gate: Callable = Callable()
var wild_vanished := 0

# player[+0x91d], the tribe's POPULATION (owner -> int): the census
# FUN_004ecac0 zeroes it every turn (0x4ecbac) and counts every person of the
# tribe that is not a ghost into it (`+0x11 & 8` skips, 0x4ecda4; inc at
# 0x4ecdb5). The site light tests it (`cmp [player+0x91d], 0 ; je` at
# 0x502d30): a tribe with NOBODY left gets no respawn rite. Main wires it from
# People.pop; unwired (tests), every tribe is taken to have people.
var population: Callable = Callable()


# FUN_004da9e0 as a pure function (held to oracle `d1_wild_gate`): 0 in the
# tutorial ([0x89c668] & 4); else (live wild + the people of every tribe in the
# game) < (wild at level start + the flat 6 per such tribe), signed.
# `players` = [[in_game, people, bonus], ...].
static func wild_gate_core(tutorial: bool, wild_now: int, wild_start: int,
		players: Array) -> bool:
	if tutorial:
		return false
	var have := wild_now
	var room := wild_start
	for pl in players:
		if int(pl[0]) != 0:
			have += int(pl[1])
			room += int(pl[2])
	return have < room


const _WILD_STEPS := [Vector2i(0, 2), Vector2i(2, 2), Vector2i(2, 0), Vector2i(2, -2)]

# FUN_005022d0 (decoded 2026-10-11, Ghidra + 0x5022d0): where a soul's wild
# man is put back. It does NOT look near the death — nobody had read it, and
# re-placing him on his own cell sent sea deaths round a loop of drowning and
# returning forever (feedback: "wildmen keep spawning in the water and dying
# instantly"). Two draws of the engine RNG: the FIRST is the start, low byte
# x and high byte y in HALF-cell units (anywhere on the map); the second's
# low two bits pick one of four directions — (0,+1) (+1,+1) (+1,0) (+1,-1)
# cells. From the start it steps one cell at a time, testing first, up to 128
# steps; failing that it returns to the same start and tries the next
# direction, four in all. The test is FUN_00518200(pos, 0) == 0: no building
# (cell & 0x200), not flag 4 (the level's NO_ENTRY fence, World.no_entry_at;
# answer 2, 0x518200, the same test Wild.standable makes), flat land (class
# flags & 1) and all four half-cells passable — which flat land always is.
# Returns (-1,-1) when all four rays miss, and the caller keeps its spot.
static func wild_drop_point(w, r1: int, r2: int, blocked: Callable = Callable()) -> Vector2i:
	var sx := r1 & 0xff
	var sy := (r1 >> 8) & 0xff
	var dir := r2 & 3
	for _ray in range(4):
		var st: Vector2i = _WILD_STEPS[dir]
		var x := sx
		var y := sy
		for _i in range(128):
			var c := Vector2i((x & 0xfe) >> 1, (y & 0xfe) >> 1)
			if w.is_walkable(c.x, c.y) and not w.no_entry_at(c.x, c.y) \
					and not (blocked.is_valid() and bool(blocked.call(c.x, c.y))):
				return c
			x = (x + st.x) & 0xff
			y = (y + st.y) & 0xff
		dir = (dir + 1) & 3
	return Vector2i(-1, -1)


# FUN_00502910. `in_water` is FUN_004eeff0(corpse) — the caller knows the
# terrain; the person record does not.
func on_death(p: Dictionary, in_water: bool) -> Dictionary:
	var st := int(p["subtype"])
	var s := {
		"art": st,                                   # +0x74
		"becomes": Person.M_PERSON_WILD,             # +0x75
		"owner": int(p["owner"]),                    # the thing's own owner
		"reinc_owner": Person.OWNER_NONE,            # +0x68
		"gx": int(p["gx"]), "gy": int(p["gy"]),
		"wood": int(p.get("carrying", 0)),           # +0x77 <- corpse +0x78
		"phase": PHASE_ASCENT, "timer": 0, "enter": true,
		"z": 0,                                      # height above ground
		"gone": false,
	}
	# The allocator copies the corpse's whole position, z included
	# (FUN_004ed8a0 0x4eda57..0x4eda61, `&person[+0x3d]` from 0x4d5e74), and
	# nothing writes +0x41 again before the ascent's `add 0x28` (0x502c27) on
	# the path a wet death takes. So a drowned soul rises from where the body
	# SANK TO (People._sink_turn: down to SINK_FLOOR), not from the surface.
	# A land death's phase 1 re-seats it on the ground every turn (0x502a76),
	# which is our 0.
	if in_water:
		s["z"] = mini(0, int(p.get("z", 0)))
	if st != Person.M_PERSON_WILD:
		if st == Person.M_PERSON_MEDICINE_MAN:
			s["becomes"] = Person.M_PERSON_MEDICINE_MAN
			s["reinc_owner"] = int(p["owner"])
		s["phase"] = PHASE_ASCENT if in_water else PHASE_FALL
	list.append(s)
	events.append({"kind": "soul", "soul": s})
	return s


# A soul's z (engine altitude units, height above the ground) in world units,
# given what altitude 1024 measures in the active projection
# (GlobeMesh.height_wu(): 4.0 on the flat world, so 256 units to a world unit).
# The whole 32-turn ascent is 1280 units = 5 wu there.
static func lift_wu(z: int, height_wu_1024: float) -> float:
	return float(z) * height_wu_1024 / 1024.0


# One game turn. `has_shaman.call(owner)` and `site_of.call(owner)` (a
# Vector2i, or (-1,-1) for no site) are the two player-record reads the think
# makes: `player[+0x89d]` and `player[+0x911]`.
func turn(has_shaman: Callable, site_of: Callable) -> Array:
	events.clear()
	for s in list.duplicate():
		_think(s, has_shaman, site_of)
	for i in range(list.size() - 1, -1, -1):
		if bool(list[i]["gone"]):
			list.remove_at(i)
	return events


func _think(s: Dictionary, has_shaman: Callable, site_of: Callable) -> void:
	var ph := int(s["phase"])
	if ph < PHASE_RETURN and bool(s["enter"]):
		s["enter"] = false
		s["timer"] = int(PHASE_TURNS[ph])
		events.append({"kind": "soul_phase", "soul": s, "phase": ph})
	match ph:
		PHASE_ASCENT:
			s["z"] = int(s["z"]) + ASCENT_STEP
			if int(s["wood"]) > 0 and int(s["z"]) > WOOD_DROP_HEIGHT:
				# The do/while at 0x502c66: one log per 100, ownerless.
				var w := int(s["wood"])
				var logs := 0
				while w > 0:
					w -= WOOD_PER_LOG
					logs += 1
				s["wood"] = 0
				events.append({"kind": "drop_wood", "soul": s, "logs": logs,
					"gx": int(s["gx"]), "gy": int(s["gy"])})
		PHASE_WAIT:
			if int(s["timer"]) == SITE_LIGHT_AT \
					and int(s["becomes"]) == Person.M_PERSON_MEDICINE_MAN:
				var o := int(s["reinc_owner"])
				var site: Vector2i = _site(s, o, site_of)
				var alive: bool = has_shaman.call(o) if not has_shaman.is_null() \
						else false
				var anyone: bool = population.call(o) != 0 if population.is_valid() \
						else true
				# The engine has no test for a recorded site: it lights at
				# whatever player[+0x911] holds (0x502d44), file cell (0,0)
				# for a slot with no shaman. site_of supplies that.
				if not alive and anyone:
					events.append({"kind": "site_light", "soul": s,
						"owner": o, "gx": site.x, "gy": site.y})
		PHASE_RETURN:
			_return(s, has_shaman, site_of)
			return
	if ph < PHASE_RETURN:
		s["timer"] = int(s["timer"]) - 1
		if int(s["timer"]) <= 0:
			s["phase"] = ph + 1
			s["enter"] = true


# player[+0x911]: site_of(owner), or - unwired (tests), or a caller with no
# answer - the soul's own cell, so an event never carries a negative cell.
func _site(s: Dictionary, owner: int, site_of: Callable) -> Vector2i:
	var site := Vector2i(-1, -1)
	if not site_of.is_null():
		site = site_of.call(owner)
	if site.x < 0:
		return Vector2i(int(s["gx"]), int(s["gy"]))
	return site


# Phase 5, 0x502d7e..0x502e5b.
func _return(s: Dictionary, has_shaman: Callable, site_of: Callable) -> void:
	var becomes := int(s["becomes"])
	var gx := int(s["gx"])
	var gy := int(s["gy"])
	var owner := Person.OWNER_NONE
	if becomes == Person.M_PERSON_MEDICINE_MAN:
		owner = int(s["reinc_owner"])
		# A tribe that already has a shaman: the engine does NOT destroy the
		# soul (0x502e13..0x502e1a); it stays in phase 5 and tries again every
		# turn, re-creating her on the first turn the tribe has none, with no
		# rite (decodes/shaman_reincarnation_time.md 3.3; oracle soul_clock).
		if not has_shaman.is_null() and bool(has_shaman.call(owner)):
			return
		# Always `player[+0x911]` (0x502da4); no recorded-site test.
		var site: Vector2i = _site(s, owner, site_of)
		gx = site.x
		gy = site.y
	elif becomes == Person.M_PERSON_WILD and wild_gate.is_valid() \
			and not bool(wild_gate.call()):
		# 0x502db8: FUN_004da9e0 said no - no wild man, the soul just goes.
		wild_vanished += 1
		s["gone"] = true
		events.append({"kind": "soul_gone", "soul": s})
		return
	elif becomes == Person.M_PERSON_WILD and place_wild.is_valid():
		var at: Vector2i = place_wild.call()
		if at.x >= 0:
			gx = at.x
			gy = at.y
	s["gone"] = true
	events.append({"kind": "reincarnate", "soul": s, "subtype": becomes,
		"owner": owner, "gx": gx, "gy": gy})
	events.append({"kind": "soul_gone", "soul": s})


# FUN_004d5fe0 @0x4d5fe0 — the shaman's death moves mana. Returns
# [loss, gain]: the owner loses `(pct256 * v) >> 8` and a DIFFERENT, named
# killer gains the same — where pct256 is SHAMEN_DEAD_MANA_%_LOST/_GAIN stored
# 8.8 by the binding (25% -> 64). `v` is the dead player's mana (see
# Main for the human-player departure).
static func shaman_death_mana(v: int, lost_pct: int, gain_pct: int,
		owner: int, killer: int) -> Array:
	var lost256 := (lost_pct << 8) / 100
	var gain256 := (gain_pct << 8) / 100
	var loss := (lost256 * v) >> 8
	var gain := 0
	if shaman_death_credits(gain_pct, owner, killer):
		gain = (gain256 * v) >> 8
	return [loss, gain]


# FUN_004d5cf0 0x4d5d17..0x4d5d3b: the death makes a soul (0x4d5e74) unless the
# dying person is a SHAMAN whose tribe has `player+0x93d & 0x10000` set
# (SET_REINCARNATION OFF / SET_NO_BLUE_REINC). Everyone else always gets one.
static func death_leaves_soul(subtype: int, reinc_off: bool) -> bool:
	return not (subtype == Person.M_PERSON_MEDICINE_MAN and reinc_off)


# The guard around FUN_0041a500 AND the swirl in FUN_004d5fe0 (0x4d6047..
# 0x4d60bf): the gain constant is non-zero, the dead shaman's `+0xb0` is not
# 0xff, and it is not her own owner. The swirl (FUN_00481da0 / FUN_00482070)
# is called from INSIDE this guard and never tests the AMOUNT — a pool of 0
# credits 0 and still plays the whole ribbon. Gating the swirl on `gain > 0`
# (as Main did) dropped it whenever the dead tribe's pool was empty.
static func shaman_death_credits(gain_pct: int, owner: int, killer: int) -> bool:
	var gain256 := (gain_pct << 8) / 100
	return gain256 != 0 and killer != Person.OWNER_NONE and killer != owner \
			and killer >= 0 and killer != 0xff        # `cmp cl, 0xff` at 0x4d6056
