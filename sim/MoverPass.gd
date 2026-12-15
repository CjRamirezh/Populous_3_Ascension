extends RefCounted
#
# THE PERSON THINK'S PROLOGUE, MOVER HALF — the slide bit and the slide.
# docs/engine/decodes/mover_pass.md; held by tests/run_tests.gd
# `test_oracle_mv_slide` (gamedata/oracle/mv_slide.json, tools/oracle_cases.py
# case_mv_slide: the engine's own FUN_004e9050 + FUN_004e6d00 run turn after
# turn on a person standing on steep staged ground).
#
# The engine's person think FUN_004d32b0 opens, for EVERY person, before its
# state switch (D3DPopTB.exe):
#
#     0x4d32bb  FUN_004d42a0(P)   re-think, re-route consumer, cheer countdown
#     0x4d32c4  FUN_0051fed0(P)   the target claim's decay
#     0x4d32cd  FUN_004e9050(P)   THE SLIDE BIT (below)
#     0x4d32d6  FUN_004e6d00(P)   the mover: walking half, or the 0x80000 slide
#     0x4d32de  if (+0x9f) +0x0c &= ~0x2000, then &= ~0x80000   (held by a vehicle)
#
#   FUN_004e9050:  if (+0x0c & 0x2004)                  ; a pulse bit: the ground
#                                                       ; moved (4) or a knock (0x2000)
#                      bad = movclass[+0x18] & 8 ? FUN_0044f750(pos) > movclass[+0x10]
#                                                : his half-cell bit in [0x96aa74] is CLEAR
#                      if bad: +0x0c |= 0x80000        ; never clears it
#
# The mover's 0x80000 branch (tornado.md 3.4, EnginePhysics.thrown_turn) then
# slides him from whatever velocity he has — the slope push, friction only on
# passable ground, the clamp, a fall if the ground drops away — and its tail
# FUN_004e9160 gives control back on passable ground once he is slow:
# `+0x0c &= ~0x80000`, `+0x14 &= ~0x8000000`; for a person `+0x0c &= ~0x800`,
# `&= ~0x20000000`, `|= 0x1000`, `+0x61 = +0x66 = 0`, and unless LOCKED
# (`+0x0c & 0x100000`) `+0x7d = state` and leave/enter of his type's default
# state.
#
# The same bit is what state 0x21's sub 0 leaves on a person standing on bad
# ground (cant_get_there.md 5.1, sim/CantGetThere.gd `claim`s it here), and
# while it stands the health check skips him (People._health_turn, 0x4d43ba).
#
# OURS, named:
#   * WHO this pass slides. Several modules already fly a person under the bit
#     with their own copy of the same physics, each in its own think slot: the
#     tornado and the Blast (sim/Tornado.gd, `thrown`), a knocked fighter
#     (sim/Combat.gd, `fthrown`), the wild man's strand (sim/PersonMover.gd,
#     `wild_slide`), the angel (sim/Angel.gd). This pass slides only the people
#     whose bit no one else owns: the ones FUN_004e9050 itself catches, and the
#     ones `claim` is handed (state 0x21). It marks them `mv_slide`, and sets
#     `thrown` for the length of the slide so the cell walkers, the standing
#     slots and the renderer treat him as under physics, as every other owner
#     of the bit does.
#   * FUN_004e9050 is asked only of people no other mover owns (not a fighter,
#     not a wild man in his own states, not indoors, not in a vehicle, not
#     already under physics): those modules run their own prologue.
#   * The events ("sound", "land", "settle") are Tornado's shapes, drained by
#     Main through the same handler (`_apply_tornado_events`), which already
#     knows a person getting up from a slide: it resumes his order and hands
#     him back to the cell walker.

const Person = preload("res://sim/Person.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const WalkCast = preload("res://sim/WalkCast.gd")
const Vehicles = preload("res://sim/Vehicles.gd")      # leap_turn: the walking half's airborne branch

const F_PULSES := 0x2004              # +0x0c: ground moved (4) | knocked (0x2000)
const F_KNOCK := 0x2000
const F_SLIDE := 0x80000              # +0x0c: under physics (Person.FLAG_DYING)
const F_SIDESTEP := 0x800
const F_STEER := 0x1000
const F_LOCK := 0x100000              # Person.FLAG_LOCKED
const F_FOOT_ESCAPE := 0x20000000
const F_INDOORS := 0x800000

const STATE_WHIRLWIND := 24

# The landing's sounds and damage — the same as a tornado victim's
# (tornado.md 3.4: the 0x80000 branch is one code path).
const SND_GRUNT := 0x1b               # the shaman, landing
const SND_LAND_OOF := 9               # anyone else but the wild man
const SND_SCREAM := 0x1a              # the shaman's take-off, own tribe
const SND_ESCREAM := 0x89             # ...another tribe's
const SND_INTO_AIR := 0xc4            # anyone else, vz > 0x5a
const FALL_DAMAGE_DEFAULT := 700      # FALL_OUT_OF_WW_DAMAGE, [0x5aa534]

var world = null
var buildings = null
# WEAK, as PersonMover.people: People owns this pass.
var _people_w: WeakRef = null
var people:
	get: return _people_w.get_ref() if _people_w != null else null
	set(v): _people_w = weakref(v) if v != null else null
# (subtype) -> movclass +0x04, the walking speed FUN_004e9160 compares against
# (Tornado.walk_speed). Unset: BRAVE_SPEED's compiled 64.
var walk_speed: Callable = Callable()
# (subtype) -> the type's default state (CantGetThere.default_state with the
# Armageddon flag). Unset: Person.idle_state.
var default_state: Callable = Callable()
# () -> FALL_OUT_OF_WW_DAMAGE (constant.dat). Unset: 700.
var fall_damage: Callable = Callable()
var events: Array = []


func take_events() -> Array:
	var out := events
	events = []
	return out


# =============================================================================
# THE PURE PIECES (held by test_oracle_mv_slide)
# =============================================================================

# FUN_004e9050's verdict: does this think's prologue set the slide bit? `bad`
# is the half-cell test (every person class takes the bitmap arm: class flag
# +0x18 & 8 is clear for movement classes 2 and 14..18).
static func sets_slide(f0c: int, bad: bool) -> bool:
	return (f0c & F_PULSES) != 0 and bad


static func bad_ground(w, x: int, y: int) -> bool:
	return not Phys.passable_at(w, x, y)


# One turn of the mover's 0x80000 branch on record `p` (px, py, pz, vx, vy, vz,
# airborne, flags, facing, side_t, blocked) and FUN_004e9160's person half on
# a regain. Returns thrown_turn's event Dictionary plus "enter": the default
# state is to be re-entered (regained and not locked).
static func slide_step(w, p: Dictionary, speed: int, blocks: Callable = Callable()) -> Dictionary:
	# A knock this turn (0x2000, set from outside his think) gives the branch
	# its ballistic pre-step first (tornado.md 3.1).
	if (int(p["flags"]) & F_KNOCK) != 0:
		p["prestep"] = true
	var ev: Dictionary = Phys.thrown_turn(w, p, speed, blocks)
	ev["enter"] = false
	if bool(ev["settled"]):
		var f := int(p["flags"])
		f &= ~(F_SLIDE | F_SIDESTEP | F_FOOT_ESCAPE)
		p["flags"] = f | F_STEER
		p["side_t"] = 0                   # +0x61
		p["blocked"] = 0                  # +0x66
		# The velocity is LEFT as it is (oracle mv_slide): a man who gets up
		# still moving keeps it in +0x49/+0x4b/+0x4d, where the walking half
		# overwrites it on his first step and a knock adds to it.
		ev["enter"] = (f & F_LOCK) == 0
		# FUN_004e9160 has no height test: a man who comes off a ledge slow
		# enough gets control back in mid-air, and from his next turn the
		# walking half's airborne branch (0x4e71cd) brings him down.
		ev["falls"] = int(p["pz"]) > Phys.ground_at(w, int(p["px"]), int(p["py"]))
	return ev


# One turn of the walking half's airborne branch (0x4e6fc6 -> 0x4e71cd..
# 0x4e7302, vehicles.md 12.9, oracle l2_leap): `+0x10 |= 0x400`, gravity unless
# `+0x0e & 4`, air drag, clamp, the footprint bounce; landed when the ground
# reaches him: `+0x0c |= 0x1000`, `+0x10 &= ~0x400`. No damage, no cry.
# Returns true on the landing turn.
static func fall_step(w, p: Dictionary, blocks: Callable = Callable()) -> bool:
	var landed: bool = Vehicles.leap_turn(w, p, blocks, (int(p["flags"]) & 0x40000) == 0)
	p["airborne"] = not landed
	if landed:
		p["flags"] = int(p["flags"]) | F_STEER
	return landed


# =============================================================================
# THE PASS — People.turn calls `turn(p)` for every person, in the prologue's
# slot (before the fight / wild movers and the state switch).
# =============================================================================

func turn(p: Dictionary) -> void:
	if world == null:
		return
	if not bool(p.get("mv_slide", false)):
		var f := int(p.get("flags", 0))
		if (f & F_PULSES) == 0 or not _askable(p):
			return
		var gp := _point(p)
		if not sets_slide(f, bad_ground(world, gp.x, gp.y)):
			return
		claim(p)
	# 0x4d32de: held by a vehicle — the bit goes, no regain, no state change.
	if int(p.get("held", 0)) != 0:
		_end(p)
		p["flags"] = int(p["flags"]) & ~(F_SLIDE | F_KNOCK)
		return
	_slide(p)


# FUN_004e9050's subjects here (see the header): nobody another mover owns.
func _askable(p: Dictionary) -> bool:
	if bool(p.get("dead", false)) or int(p.get("state", 0)) == Person.STATE_NONE:
		return false
	if bool(p.get("thrown", false)) or bool(p.get("fthrown", false)) \
			or bool(p.get("wild_slide", false)) or int(p.get("fight", 0)) != 0 \
			or int(p.get("held", 0)) != 0:
		return false
	var st := int(p.get("state", 0))
	if st == STATE_WHIRLWIND or st == Person.STATE_SINK or st == Person.STATE_DEATH:
		return false
	if (int(p.get("flags", 0)) & (F_SLIDE | F_INDOORS | 0x4000)) != 0:
		return false
	var sub := int(p.get("subtype", 0))
	return sub != Person.M_PERSON_WILD and sub != Person.M_PERSON_ANGEL


static func _point(p: Dictionary) -> Vector2i:
	if p.has("px") and p.has("py"):
		return Vector2i(int(p["px"]) & 0xffff, int(p["py"]) & 0xffff)
	var x := int(p.get("gx", 0)) * 512 + 256
	var y := int(p.get("gy", 0)) * 512 + 256
	if p.get("sub") is Vector2:
		x += int(round((p["sub"] as Vector2).x * 512.0))
		y += int(round((p["sub"] as Vector2).y * 512.0))
	return Vector2i(x & 0xffff, y & 0xffff)


# The bit is set on him (by FUN_004e9050 above, or by state 0x21's sub 0): this
# pass slides him from his next prologue. He keeps the velocity he has — zero
# for anyone standing (ours keeps none off the engine positions).
func claim(p: Dictionary) -> void:
	p["flags"] = int(p.get("flags", 0)) | F_SLIDE
	if bool(p.get("mv_slide", false)):
		return
	var gp := _point(p)
	if not p.has("px") or not p.has("py"):
		p["px"] = gp.x
		p["py"] = gp.y
	p["pz"] = Phys.ground_at(world, int(p["px"]), int(p["py"])) if world != null else 0
	for k in ["vx", "vy", "vz"]:
		if not p.has(k):
			p[k] = 0
	p["airborne"] = false
	p["mv_slide"] = true
	p["thrown"] = true
	WalkCast.drop_drawn(p)
	events.append({"kind": "slide_start", "person": p})      # a log line only (Main)


func _end(p: Dictionary) -> void:
	p.erase("mv_slide")
	p["thrown"] = false
	p["airborne"] = false


func _slide(p: Dictionary) -> void:
	var blocks := Callable()
	if buildings != null and buildings.has_method("blocks_cell"):
		blocks = func(cx: int, cy: int) -> bool: return bool(buildings.blocks_cell(cx, cy))
	var sub := int(p.get("subtype", 2))
	var pp = people
	if bool(p.get("mv_fall", false)):
		var down := fall_step(world, p, blocks)
		if pp != null:
			pp.move_to(p, (int(p["px"]) >> 9) & 127, (int(p["py"]) >> 9) & 127)
		if down:
			p.erase("mv_fall")
			_end(p)
			events.append({"kind": "settle", "person": p})
		return
	var speed: int = int(walk_speed.call(sub)) if walk_speed.is_valid() else 64
	var ev := slide_step(world, p, speed, blocks)
	if pp != null:
		pp.move_to(p, (int(p["px"]) >> 9) & 127, (int(p["py"]) >> 9) & 127)
	if bool(ev.get("takeoff", false)):
		if sub == Person.M_PERSON_MEDICINE_MAN:
			events.append({"kind": "sound", "person": p,
				"id": SND_SCREAM if int(p.get("owner", 0)) == 0 else SND_ESCREAM})
		elif int(p["vz"]) > 0x5a:
			events.append({"kind": "sound", "person": p, "id": SND_INTO_AIR})
	if bool(ev["landed"]):
		if bool(ev["fall_damage"]) and pp != null:
			var dmg: int = int(fall_damage.call()) if fall_damage.is_valid() else FALL_DAMAGE_DEFAULT
			pp.damage(p, dmg, Person.OWNER_NONE, true)
		var snd := -1
		if bool(ev.get("oof", false)) and int(p.get("health", 0)) > 0:
			if sub == Person.M_PERSON_MEDICINE_MAN:
				snd = SND_GRUNT
			elif sub != Person.M_PERSON_WILD:
				snd = SND_LAND_OOF
		events.append({"kind": "land", "person": p, "sound": snd,
			"water": bool(ev["water"]), "damage": bool(ev["fall_damage"])})
	if bool(ev["settled"]):
		if bool(ev["falls"]):
			p["mv_fall"] = true          # still ours (and `thrown`) until he lands
		else:
			_end(p)
		if bool(ev["enter"]) and pp != null:
			# The type's default state (0x5a7064 + 50*subtype; the shaman's 0x27
			# under Armageddon, 0x4e92f9). People.set_state is a no-op when he is
			# in it already (as state 0x21's bad-ground exit leaves him), so the
			# enter's speed draw is made here.
			var to := int(default_state.call(sub)) if default_state.is_valid() \
				else Person.idle_state(sub)
			if int(p.get("state", 0)) != to:
				pp.set_state(p, to)
			elif pp.has_method("entry_speed_applies") and pp.entry_speed_applies(sub, to):
				# ...but the engine leaves and enters it all the same: the enter
				# prologue's walking-speed draw on the game RNG (0x4d2899).
				p["speed"] = pp.roll_entry_speed(p)
		if not bool(ev["falls"]):
			events.append({"kind": "settle", "person": p})
