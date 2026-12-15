extends RefCounted
#
# WORSHIP — stone heads, totem poles, obelisks, gargoyles, and the Discovery
# they hand out. Decoded 2026-10-04 from D3DPopTB.exe:
# docs/engine/decodes/worship.md (section numbers below are that file's).
#
# Worship is NOT a property of the head. A hidden TRIGGER (level record 6/6,
# think FUN_004fb270) stands on the head's cell. Followers given command 0x1b
# (FUN_0043bcc0) walk to one of 50 fixed slots in a ±25° fan in front of the
# head (table FUN_00429ad0), turn to face it and loop *_PRAY. Every 4 turns the
# trigger counts stationary worshippers per tribe in a (2r+1)² square on the
# head's front side, takes the leading tribe's count n (capped at N) and adds
# N²/(N−n+1)² to its progress; at T·N² it FIRES: it clones every DORMANT
# TEMPLATE it references (things it names are taken off the map at load). A
# cloned DISCOVERY (6/2, think FUN_004facf0) floats a glyph and a cloud over the
# head, counts 82 turns for the leading tribe and applies its grant. The trigger
# then has one use fewer (0 = unlimited), goes inactive for ONE turn, resets and
# can be worshipped again. Worshippers are never released (§2.1).
#
# Engine units throughout: x, y u16 at 512 a cell.
#
# NOT MODELLED, each named:
#   * (the Vault's DOOR is FUN_004044b0's point — Main passes Buildings.door_point
#     to order_library, oracle `mv_door` — and states 4, 7 and 9 are WALKS,
#     `_lib_glide`; only a model with no SHAPES record falls back to the
#     nearest walkable cell, Main._vault_door;)
#   * (trigger type 2's condition FUN_00419480 is DECODED 2026-10-21 and wired:
#     `tribe_out`, see TRIG_CONDITION below;)
#   * (clones of EFFECTS (7/x) and VEHICLES (4/x) leave here as
#     `clone_unmodelled` events, which Main builds: _create_level_vehicle,
#     _clone_template_effect, STATUE_TO_AOD 91 included (Main._start_statue);)
#   * the hover popup. (The contested counter +0x6f is write-only — a sweep of
#     every `[reg+0x6f]` access finds only the countdown itself — and is
#     dropped: decodes/worship.md §10.3 item 3.)
#   * (the route probe FUN_004ea970 that tests a slot's reachability is the
#     engine's own, sim/RouteProbe.gd through Main._route_probe: the failure
#     cache, the Auto Use Vehicles gate, the airship arms; `reachable`;)
#   * the 12-unit arrival test at sub-cell resolution — our people walk cell to
#     cell, so arriving means standing on the slot's CELL; the engine then snaps
#     the person onto the slot's exact point (FUN_004ee580), and so do we;
#   * the per-thing turn counter +0x2e is the per-TYPE creation counter
#     (sim/ThingPhase.gd, B-AIW6) plus the thing's own thinks: persons read
#     People's `phase`, triggers and the Vault their `ph0` + turns since birth.

const Person = preload("res://sim/Person.gd")
const PopWorld = preload("res://sim/World.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const ThingPhase = preload("res://sim/ThingPhase.gd")

# The two command ids this module carries out. They are NAMES, not values any
# code compares: a person's command here is the `p.worship` / `p.library`
# record itself, so the engine's tests of the id are the walks over
# `worshippers` / `librarians` - FUN_004f62c0(p, 0x1b), the trigger's
# worshipper count at 0x4fb4ee, is `_count`'s loop; the Vault's count of
# command-0x21 holders is `_count_vault`.
const CMD_PRAY := 0x1b
const CMD_LIBRARY := 0x21

# Command 0x21's timings (FUN_0043c7a0, §2.4; VaultAnimator decodes the twin):
# the door morph 0x28 turns, then two 0x18-turn holds inside; the trigger is
# fired at the end of the first (sub-state 5, FUN_004fbf40 at 0x43cca2).
const LIB_DOOR_TURNS := 0x28
const LIB_INSIDE_TURNS := 0x18
const VAULT_GLYPH_HEIGHT := 1072     # the Vault's marker 1 (models.md)

# Trigger types, +0x68 (record +10).
const TRIG_HEAD := 0
const TRIG_TIMER := 1
const TRIG_CONDITION := 2
const TRIG_OBELISK := 3
const TRIG_VAULT := 4
const TRIG_GARGOYLE := 5

# Head kinds, +0x97 — chosen by the trigger (§5.1).
const KIND_OBELISK := 1
const KIND_STONE_HEAD := 2
const KIND_VAULT := 3
const KIND_TOTEM := 4
const KIND_GARGOYLE := 5

const DISCOVERY_TURNS := 0x52        # 82, 0x4fbba6
const CLOUD_TURNS := 6               # trigger path, 0x4fbbb1
const GLYPH_HEIGHT := 0x320          # 800 above the ground, 0x4fad88
const OBELISK_WINDUP := 0x33         # 51 turns, 0x4fba15
const GROWTH_DEFAULT := 768          # TRIGGER_REACTIVATE_TIME, a dead binding (§7)
const SLOT_COUNT := 50
const SLOT_REWIND := 16              # turns without an arrival, 0x4a8bc5
const SLOT_NEAR := 0x438             # sub 1: within this of +0x57 before the taken test (0x43bed0)
const SLOT_ARRIVE := 12              # sub 1: within this of +0x4f is ARRIVED (0x43bf91)
const SLOT_SHORT_TRIES := 2          # OURS: re-walks on the slot's cell before taking him as there
const APPROACH_NEAR := 0x638         # 0x43bd6c
const SND_HEADPRAY := 0x52
const SND_DISCOVERY := 0x70
const PRAY_PAUSE_MIN := 8            # 8 + (rng2 & 15), 0x43c2e7
const SHAMAN := 7                    # Person.M_PERSON_MEDICINE_MAN

# Glyph sprites: VaultAnimator holds the decoded tables (spell word
# [0x5a80de + 62*id], building word [0x5a7232 + 76*id]); mana is 0x420.
const VaultAnimator = preload("res://render/VaultAnimator.gd")
const MANA_GLYPH := 0x420

var people = null
var world = null
var charges = null                   # sim/SpellCharges.gd
var local_player := 0
var turn_no := 0
var phase_ctr := ThingPhase.new()
var _slot_ph0 := {}                     # level slot -> +0x2e at creation
# THE THING POOL (sim/ThingPool.gd, audit E5), Main's, set by adopt_pool. With
# it, a clone's +0x2e comes from the pool's type-6 stagger byte and the clone
# takes a record; without it, phase_ctr counts this module's own creates.
var pool = null
var rng_seed := 0x5eed1234           # rng2, the second LCG at 0x89bc72

# Main's answers to questions the sim cannot ask itself.
# Trigger type 2's condition, FUN_00419480(T[+0x8e]) != 0: that tribe is out of
# the game (slot not in play, or eliminated more than 6 evaluator passes ago).
# (player: int) -> bool; Main installs `not Armageddon.present(p)`. Unset: never.
var tribe_out: Callable = Callable()
# (P, from_half: Vector2i, to_half: Vector2i) -> bool: FUN_004ea6b0 + FUN_004ea970
# on half-cell points. It sets or clears P's "last plan failed" bit itself.
var reachable: Callable = Callable()
var pray_len: Callable = Callable()      # (subtype) -> turns of *_PRAY
# (p) -> Vector3i(+0x39, +0x37, frames) of his live sprite, x < 0 for none.
# Sub 2 ends when `+0x37 == 0 && frames - 1 <= +0x39` (0x43c22b..): sampled at
# the turn, on a turn-gated stepper (decodes/pray_pose_clock.md), that is the
# turn the LAST frame comes up - `pray_len - 1` turns after the entry. The
# countdown `pray` is that number, for a person with no sprite.
var anim_state: Callable = Callable()
# (p, hold) -> the think's own write to his sprite, NOW: hold = `+0x35 |= 2`,
# else a play from frame 0; both zero `+0x37`/`+0x39` (UnitSprite.restart_pose).
# It has to land inside the turn - Main's anim_hold sync runs a tick later,
# after the stepper pass, and the next turn's sample would read a stale frame 0.
var anim_pose: Callable = Callable()
var rand_main: Callable = Callable()     # the shared sim LCG [0x89d178]

var triggers: Array = []             # live trigger records
var trace := false                   # --worship-log: WORSHIP_TRIGGER line per turn
var heads := {}                      # slot -> head record (live 5/9)
var templates := {}                  # slot -> level object, dormant until cloned
var discoveries: Array = []          # live Discoveries
var collectors: Array = []           # people on command 0x1d (§2.3)
var worshippers: Array = []          # people executing command 0x1b
var librarians: Array = []           # shamans executing command 0x21
var vaults := {}                     # cell -> the Vault building's record (§2.5)
var markers: Array = []              # live 6/10 Discovery markers, the Vault's "gem" (§5.6)
var events: Array = []
var _next_disc := 1
var _next_marker := 1
var _next_trig := 100000             # cloned triggers get ids past every slot

static var _slots: Array = []


# --- the slot fan, FUN_00429ad0 ------------------------------------------------
static func slot_table() -> Array:
	if not _slots.is_empty():
		return _slots
	var n := 3
	var r := 0x1c0
	while _slots.size() < SLOT_COUNT:
		var step := 0x11c / (n - 1)
		var a := 0
		var sign := 1
		for i in range(n):
			if _slots.size() >= SLOT_COUNT:
				break
			if sign < 0:
				a += step
			var ang := (sign * a) & 0x7ff
			sign = -sign
			var v := Phys.move(0, 0, ang, -r)
			_slots.append(Vector2i(Phys.s16(v.x), Phys.s16(v.y)))
		n += 2
		r += 0x100
	return _slots


# The head's quarter, `H[+0x26] >> 9` (a signed divide of a positive angle).
static func quarter(angle: int) -> int:
	return (angle & 0x7ff) >> 9


static func rotate(d: Vector2i, q: int) -> Vector2i:   # table 0x43c5e4
	match q & 3:
		1: return Vector2i(d.y, -d.x)
		2: return Vector2i(-d.x, -d.y)
		3: return Vector2i(-d.y, d.x)
	return d


static func cell_centre(c: Vector2i) -> Vector2i:
	return Vector2i(((c.x & 127) << 9) + 256, ((c.y & 127) << 9) + 256)


# FUN_004a8e70: the centre of the cell IN FRONT of the head.
static func anchor(h: Dictionary) -> Vector2i:
	var c := cell_centre(h["cell"])
	return Phys.move(c.x, c.y, ((quarter(int(h["angle"])) + 2) & 3) << 9, 512)


static func slot_pos(h: Dictionary, i: int) -> Vector2i:
	var c := cell_centre(h["cell"])
	var d := rotate(slot_table()[i], quarter(int(h["angle"])))
	return Vector2i((c.x + d.x) & 0xffff, (c.y + d.y) & 0xffff)


func _rng2() -> int:
	var v: int = (rng_seed * 0x24a1 + 0x24df) & 0xffffffff
	rng_seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return rng_seed


func _rng() -> int:
	return int(rand_main.call()) if rand_main.is_valid() else _rng2()


# --- load ----------------------------------------------------------------------

# A type-6 create at run time (a clone): its +0x2e.
func _create_t2e(sub: int) -> int:
	if pool == null:
		return phase_ctr.create(LevelObjects.CAT_SITE)
	var idx: int = pool.alloc(LevelObjects.CAT_SITE, sub)
	return pool.last_t2e if idx >= 0 else pool.peek_ctr(LevelObjects.CAT_SITE)


# After the level loader has claimed every record (Main._pool_claim): the
# file-order +0x2e of each level thing is the pool's, which also counts the
# hut add-ons and Discovery markers the loader makes between records.
func adopt_pool(objects: Array, p) -> void:
	pool = p
	for o in objects:
		if o.has("t2e"):
			_slot_ph0[int(o["slot"])] = int(o["t2e"])
	for t in triggers:
		if int(t.get("born", 0)) == 0 and _slot_ph0.has(int(t["id"])):
			t["ph0"] = int(_slot_ph0[int(t["id"])])
	for d in discoveries:
		if d.has("slot") and _slot_ph0.has(int(d["slot"])):
			d["ph0"] = int(_slot_ph0[int(d["slot"])])
	for vc in vaults:
		var v: Dictionary = vaults[vc]
		if v.has("slot") and _slot_ph0.has(int(v["slot"])):
			v["ph0"] = int(_slot_ph0[int(v["slot"])])
	var mi := 0
	for o in objects:
		if o.has("pool_marker") and mi < markers.size():
			(markers[mi] as Dictionary)["pool"] = int(o["pool_marker"])
			mi += 1


# `objects` are LevelObjects.parse records, already shifted into the game frame.
func setup(objects: Array) -> void:
	phase_ctr.reset()
	_slot_ph0.clear()
	# Every level object is a created thing (FUN_004ed8a0), in FILE order, and
	# each takes its TYPE's counter (the level category is the engine's type id).
	for o in objects:
		_slot_ph0[int(o["slot"])] = phase_ctr.create(int(o["cat"]))
	triggers.clear()
	heads.clear()
	templates.clear()
	discoveries.clear()
	collectors.clear()
	worshippers.clear()
	vaults.clear()
	markers.clear()
	var by_slot := {}
	for o in objects:
		by_slot[int(o["slot"])] = o
	# The 6/2 loader (0x485cbe) makes a 6/10 MARKER for every PERMANENT
	# Discovery before anything becomes a template — so the template under a
	# Vault still has one (§5.6). `[0x88f000] == 3` suppresses it; that is a
	# screen mode play never runs in (2 is the in-game loop).
	for o in objects:
		if int(o["cat"]) == LevelObjects.CAT_SITE \
				and int(o["type"]) == LevelObjects.SITE_DISCOVERY \
				and int(o.get("availability", 0)) == LevelObjects.AVAIL_PERMANENT:
			markers.append({"id": _next_marker, "kind": int(o.get("grant_type", 0)),
				"gid": int(o.get("grant_model", 0)), "glyph": glyph_of(o),
				"cell": Vector2i(int(o["x"]), int(o["y"])),
				"px": int(o.get("px", int(o["x"]) * 512 + 256)),
				"py": int(o.get("py", int(o["y"]) * 512 + 256))})
			_next_marker += 1
		# The Vault building (2/0x12): state 2 until its Library order shuts it.
		if int(o["cat"]) == LevelObjects.CAT_BUILDING \
				and int(o["type"]) == LevelObjects.BUILD_VAULT:
			var vc := Vector2i(int(o["x"]), int(o["y"]))
			vaults[vc] = {"cell": vc, "px": int(o.get("px", vc.x * 512 + 256)),
				"py": int(o.get("py", vc.y * 512 + 256)), "angle": int(o.get("angle", 0)),
				"state": 2, "a7": 0, "door_open": false, "shut": false, "z": 0, "dirt": false, "gone": false,
				"ph0": int(_slot_ph0.get(int(o["slot"]), 0)), "born": 0,
				"slot": int(o["slot"]),
				# +0x41 at the CREATE (0x403052: the ground under it) - the building
				# is seated once (FUN_00403d50, callers 0x4036d6 / 0x4032b1) and
				# nothing re-seats it after a dig, so the sink starts from HERE.
				"z0": Phys.ground_at(world, int(o.get("px", vc.x * 512 + 256)),
					int(o.get("py", vc.y * 512 + 256))) if world != null else 0}
	# 0x4850a4 + FUN_004edf50: every thing a trigger references becomes a
	# dormant template — off the map, state 0.
	for o in objects:
		if _is_trigger(o):
			for r in o["refs"]:
				if int(r) != 0 and by_slot.has(int(r)):
					templates[int(r)] = by_slot[int(r)]
	for o in objects:
		if templates.has(int(o["slot"])):
			continue
		if int(o["cat"]) == LevelObjects.CAT_SCENERY \
				and int(o["type"]) == LevelObjects.SCENERY_STONE_HEAD:
			heads[int(o["slot"])] = _new_head(o)
	for o in objects:
		if _is_trigger(o) and not templates.has(int(o["slot"])):
			triggers.append(_new_trigger(o, int(o["slot"])))
	# A 6/2 no trigger references is a LIVE Discovery from the start (§6:
	# levl2101 slot 18): FUN_004faaf0 with the level's fields, owner 0xff,
	# state 4. It is claimed only by the 0x1d test (§4.2), never auto-granted.
	for o in objects:
		if int(o["cat"]) == LevelObjects.CAT_SITE \
				and int(o["type"]) == LevelObjects.SITE_DISCOVERY \
				and not templates.has(int(o["slot"])):
			var d := _new_discovery(o, Person.OWNER_NONE)
			d["ph0"] = int(_slot_ph0.get(int(o["slot"]), 0))
			d["slot"] = int(o["slot"])
			d["born"] = 0
			d["fresh"] = false                   # a level thing: its first think is turn 1
			discoveries.append(d)
			events.append({"kind": "discovery_new", "discovery": d})
	if trace:
		for t in triggers:
			print("WORSHIP_SETUP trigger=%d type=%d cell=(%d,%d) head=%d need=%d threshold=%d radius=%d active=%s refs=%s" % [
				int(t["id"]), int(t["type"]), int(t["cell"].x), int(t["cell"].y),
				int(t["head"]), int(t["need"]), int(t["threshold"]), int(t["radius"]),
				str(t["active"]), str(t["refs"])])


static func _is_trigger(o: Dictionary) -> bool:
	return int(o["cat"]) == LevelObjects.CAT_SITE \
		and int(o["type"]) == LevelObjects.SITE_TRIGGER


func is_template(slot: int) -> bool:
	return templates.has(slot)


# `ground`: the head's +0x0c & 4. Its create sets it (0x4a5fe7), so the first
# state-10 think levels its cell (head_ground_turn).
func _new_head(o: Dictionary) -> Dictionary:
	return {"slot": int(o["slot"]), "cell": Vector2i(int(o["x"]), int(o["y"])),
		"px": int(o.get("px", int(o["x"]) * 512 + 256)),
		"py": int(o.get("py", int(o["y"]) * 512 + 256)),
		"angle": int(o.get("angle", 0)), "cursor": 0, "rewind": 0,
		"kind": KIND_STONE_HEAD, "morph": "", "ground": true,
		"tag": int(o.get("head_tag", 0))}


# --- a monument on moving ground (docs/engine/decodes/monument_spells.md §2) ------
#
# Every land edit ends in the area notification FUN_0044f2f0(1, coord, r), which
# ORs `+0x0c |= 4` into every thing on the (2r+1)^2 cells round it - a head (5/9)
# included. Its state-10 think FUN_004a8b00 consumes the bit (0x4a8b0d):
#   FUN_004a8ed0(H): the FOUR corners of the head's own cell - (x,y), (x+1,y),
#     (x,y+1), (x+1,y+1), wrapping - are set to their mean, `(a+b+c+d) / 4`
#     truncated (`cdq ; and edx, 3 ; add ; sar 2`), and at least 1;
#   FUN_0044ddf0(cell, 3, 1): the terrain redraw queue, radius 3 (ours: the
#     world's own changed-cell list);
#   +0x41 = the ground under its point, +0x10 &= ~0x400 (not airborne).
# The corner writes go straight to the cells - no FUN_0044f2f0 - so they raise
# no notification of their own. Nothing else in that think reads a damage bit:
# fire's `+0x0c & 8` and the knock bit 0x2000 are left set and never acted on,
# and the scenery water test (state 2) is skipped for row flag 0x800000, which
# subtype 9 carries.
func ground_moved(cx: int, cy: int, radius: int) -> void:
	for hs in heads:
		var c: Vector2i = heads[hs]["cell"]
		if absi(PopWorld.wrap_delta(cx, c.x)) <= radius \
				and absi(PopWorld.wrap_delta(cy, c.y)) <= radius:
			heads[hs]["ground"] = true


# FUN_004a8ed0 on one cell. Returns the level written, or -1 with no world.
# Static so a test can hold it to the arithmetic without a Worship.
static func level_head_cell(w, cell: Vector2i) -> int:
	if w == null:
		return -1
	var x0 := PopWorld.wrapc(cell.x)
	var y0 := PopWorld.wrapc(cell.y)
	var x1 := PopWorld.wrapc(cell.x + 1)
	var y1 := PopWorld.wrapc(cell.y + 1)
	var sum: int = int(w.get_alt(x0, y0)) + int(w.get_alt(x1, y0)) \
		+ int(w.get_alt(x0, y1)) + int(w.get_alt(x1, y1))
	var lvl: int = sum / 4                    # C division: truncates toward zero
	if lvl < 1:
		lvl = 1
	for c in [Vector2i(x0, y0), Vector2i(x1, y0), Vector2i(x0, y1), Vector2i(x1, y1)]:
		if int(w.get_alt(c.x, c.y)) != lvl:
			w.set_alt(c.x, c.y, lvl)
	return lvl


# The flagged heads' part of their think, once a turn. Returns the cells levelled.
func head_ground_turn() -> Array:
	var out: Array = []
	for hs in heads:
		var h: Dictionary = heads[hs]
		if not bool(h.get("ground", false)):
			continue
		h["ground"] = false
		if level_head_cell(world, h["cell"]) >= 0:
			out.append(h["cell"])
			events.append({"kind": "head_levelled", "head": h, "cell": h["cell"]})
	return out


func _new_trigger(o: Dictionary, id: int) -> Dictionary:
	var t := {"id": id, "cell": Vector2i(int(o["x"]), int(o["y"])),
		"type": int(o.get("trig_type", 0)), "radius": int(o.get("radius", 1)),
		"rand_gate": int(o.get("rand_gate", 0)), "uses": int(o.get("uses", 0)),
		"need": maxi(1, int(o.get("need", 1))),
		"tribe": int(o.get("need", 0)),         # type 2: T[+0x8e], a PLAYER index (0 is valid)
		"refs": (o.get("refs", []) as Array).duplicate(),
		"threshold": int(o.get("threshold", 0)), "to_leader": int(o.get("to_leader", 0)),
		"growth": int(o.get("growth", 0)),
		"active": int(o.get("start_inactive", 0)) == 0,
		"rearm": true, "fired_once": false, "ext_fire": false, "worshipped": false,
		"alerted": false, "once_grant": false, "presents_vault": false,
		"inactive_left": 0, "windup": 0, "progress": 0, "counts": [0, 0, 0, 0],
		"leader": Person.OWNER_NONE, "timer": 0, "dead": false, "head": -1,
		# +0x2e at creation and the turn it was made (B-AIW6): a level trigger's
		# is its file-order value, a clone's is set by the clone site.
		"ph0": int(_slot_ph0.get(id, 0)), "born": 0}
	if int(t["growth"]) == 0:
		t["growth"] = GROWTH_DEFAULT                    # 0x485d57
	# 0x4851e0: a Discovery ref with availability ONCE / PERMANENT marks the
	# trigger, which is what picks the head's model (§5.1).
	for r in t["refs"]:
		var tp = templates.get(int(r), null)
		if tp != null and int(tp["cat"]) == LevelObjects.CAT_SITE \
				and int(tp["type"]) == LevelObjects.SITE_DISCOVERY:
			match int(tp.get("availability", 0)):
				LevelObjects.AVAIL_ONCE: t["once_grant"] = true
				LevelObjects.AVAIL_PERMANENT: t["presents_vault"] = true
	for hs in heads:
		var h: Dictionary = heads[hs]
		if h["cell"] == t["cell"]:
			t["head"] = int(hs)
			h["kind"] = head_kind(t)
			h["trigger"] = id
			break
	return t


# FUN_004fbd20's model choice.
static func head_kind(t: Dictionary) -> int:
	match int(t["type"]):
		TRIG_OBELISK: return KIND_OBELISK
		TRIG_GARGOYLE: return KIND_GARGOYLE
	if bool(t["once_grant"]):
		return KIND_STONE_HEAD
	if bool(t["presents_vault"]):
		return KIND_VAULT
	return KIND_TOTEM


# The help-tip string of a worship head (FUN_004f0f90's scenery arm, the
# subtype-9 branch at 0x4f10b1..0x4f1127; DECODED 2026-11-02). No trigger on its
# cell: no tip. Else the head's tag (`+0x8b`, level record byte +15) 1 / 2 / 3 =
# lang00 0x37b / 0x37c / 0x37d (891 Spells, 892 Building, 893 Fighting Tutorial
# Obelisk); otherwise by its trigger: type 3 = 0x379 (889 Obelisk), type 5 =
# 0x383 (899 Gargoyle), a ONCE grant (+0x6d & 0x20) = 0x382 (898 Stone Head), a
# PERMANENT one (& 0x10) = 0x381 (897 Vault), anything else 0x378 (888 Totem).
# 890 and 894-896 (the Begin and the three End variants) are not produced by
# this routine (no immediate or arithmetic here yields them). The same
# numbers in record 22 of the table at 0x5cab60 are SPRITE ids of a 9-slice
# frame (FUN_004a1f50: id * 8 + [0x59df14]), and FUN_004a1e90 draws only
# records 0-2 and 6-8 of it (worship.md, the head tags) — not strings.
func head_tip_id(slot: int) -> int:
	var h = heads.get(slot, null)
	var t = trigger_of_head(slot)
	if h == null or t == null:
		return 0
	match int(h.get("tag", 0)):
		1: return 0x37b
		2: return 0x37c
		3: return 0x37d
	match int(t["type"]):
		TRIG_OBELISK: return 0x379
		TRIG_GARGOYLE: return 0x383
	if bool(t["once_grant"]):
		return 0x382
	if bool(t["presents_vault"]):
		return 0x381
	return 0x378


func trigger_by_id(id: int) -> Variant:
	for t in triggers:
		if int(t["id"]) == id:
			return t
	return null


func trigger_of_head(slot: int) -> Variant:
	if not heads.has(slot):
		return null
	return trigger_by_id(int(heads[slot].get("trigger", -1)))


# The head under a cell the player clicked: the head's own cell or one of its
# eight neighbours (the engine classifies the pointer against the MODEL,
# 0x437010; picking a cell is ours). Only a head whose trigger is ACTIVE can be
# targeted (0x43743d) — the AI's gate too (0x4f3590).
func head_near(c: Vector2i) -> int:
	var best := -1
	var best_d := 99
	for hs in heads:
		var h: Dictionary = heads[hs]
		var dx := absi(PopWorld.wrap_delta(c.x, h["cell"].x))
		var dy := absi(PopWorld.wrap_delta(c.y, h["cell"].y))
		if dx > 1 or dy > 1:
			continue
		var t = trigger_of_head(int(hs))
		if t == null or not bool(t["active"]):
			continue
		if dx + dy < best_d:
			best_d = dx + dy
			best = int(hs)
	return best


# --- issuing command 0x1b --------------------------------------------------------

# The command start (FUN_00432df0): target = the head, sub-state 0, entered.
# Subtypes 2..7 only (person mask 0xfc at 0x5a7dc4 + 22*0x1b).
func order_pray(p: Dictionary, head_slot: int) -> bool:
	var st := int(p.get("subtype", 0))
	if st < 2 or st > 7 or not heads.has(head_slot):
		return false
	cancel(p)
	p["worship"] = {"head": head_slot, "sub": 0, "enter": true, "result": 0,
		"slot": -1, "pos": Vector2i(-1, -1), "pray": 0, "pause": 0}
	worshippers.append(p)
	return true


# Any other order replaces the command.
func cancel(p: Dictionary) -> void:
	if p.has("library") and int(p["library"]["sub"]) <= 2:
		p.erase("library")
		p["praying"] = false
		_drop_librarian(p)
	if p.has("collect"):
		p.erase("collect")
		var ci := collectors.find(p)
		if ci >= 0:
			collectors.remove_at(ci)
	if p.has("worship"):
		p.erase("worship")
		p["praying"] = false
		p["anim_hold"] = false
		if String(p.get("fanim", "")) == "pray":
			p["fanim"] = ""
	var i := worshippers.find(p)
	if i >= 0:
		worshippers.remove_at(i)


func is_worshipping(p: Dictionary) -> bool:
	return p.has("worship")


# --- the turn ---------------------------------------------------------------------

func turn() -> Array:
	turn_no += 1
	# A 6/10 marker's first think (FUN_004fc570) makes its cloud, a 6/8
	# MAPWHO_THING (0x4fc6ff), when it has none (+0x78 == 0). Pool only: the
	# cloud itself is drawn by Main's Vault dressing.
	if pool != null:
		for i in range(markers.size() - 1, -1, -1):         # newest first
			var mk: Dictionary = markers[i]
			if int(mk.get("cloud", -1)) < 0:
				mk["cloud"] = pool.alloc(6, 8)
	for p in worshippers.duplicate():
		_person_turn(p)
	for p in librarians.duplicate():
		_library_turn(p)
	for p in collectors.duplicate():
		_collect_turn(p)
	# The heads' state-10 thinks (FUN_004a8b00): a flagged head levels its cell.
	head_ground_turn()
	# The Vault's building think runs after the people pass, so the turn the
	# order enters state 8 is the state's first turn. The engine's order is
	# DECODED (turn_order.md §1): ONE live list, newest thing first - so the
	# shaman thinks before the Vault whenever she is newer than it (always once
	# she has been reincarnated; at level start, when her record follows the
	# building's in the level file). A level whose shaman record precedes its
	# Vault's would run the Vault first, one turn earlier on every count below;
	# that per-level order is not kept here (ours: people, then buildings).
	for vc in vaults.keys():
		var v: Dictionary = vaults[vc]
		if int(v["state"]) == 5:
			_vault_turn(v)
	for hs in heads:
		var h: Dictionary = heads[hs]
		if int(h["rewind"]) > 0:
			h["rewind"] = int(h["rewind"]) - 1
			if int(h["rewind"]) == 0:
				h["cursor"] = 0                  # 0x4a8bc5
	for t in triggers.duplicate():
		if not bool(t["dead"]):
			_trigger_turn(t)
	for d in discoveries.duplicate():
		_discovery_turn(d)
	var out := events
	events = []
	return out


func _phase(p: Dictionary) -> int:
	# A person's +0x2e is People's `phase` (counted up before his think).
	if p.has("phase"):
		return int(p["phase"])
	return turn_no + int(p.get("id", 0))


# A trigger's / Vault's +0x2e: the type counter value it was created with plus
# its own thinks (the thing loop increments before each one).
func _thing_phase(t: Dictionary) -> int:
	return (int(t.get("ph0", int(t.get("id", 0)))) + turn_no - int(t.get("born", 0))) & 0xff


# --- the person: command 0x1b, FUN_0043bcc0 (§2.1) --------------------------------
func _person_turn(p: Dictionary) -> void:
	var w: Dictionary = p["worship"]
	if bool(p.get("dead", false)) or int(p.get("health", 1)) <= 0:
		cancel(p)
		return
	# Executed only in state 10; a fight or a spell suspends it.
	if int(p.get("state", Person.STATE_IDLE)) != Person.idle_state(int(p.get("subtype", 2))) \
			or int(p.get("fight", 0)) != 0 or int(p.get("held", 0)) != 0:
		return
	var h = heads.get(int(w["head"]), null)
	if h == null:
		cancel(p)
		return
	var hd: Dictionary = h
	var me := Vector2i(int(p["gx"]), int(p["gy"]))
	match int(w["sub"]):
		0:                                          # APPROACH
			var go := false
			if bool(w["enter"]):
				w["enter"] = false
				go = true
				var a := anchor(hd)
				_walk(p, Vector2i(a.x >> 9, a.y >> 9))
			if (_phase(p) & 3) == 0:
				go = true
			if go and _near_step(p, APPROACH_NEAR):
				_set_sub(w, 1)
		1:                                          # PICK A SLOT, WALK TO IT
			if bool(w["enter"]):
				w["enter"] = false
				p["praying"] = false
				var pick := _pick_slot(hd, p)
				w["result"] = int(pick[0])
				if int(pick[0]) == 0:
					_done(p)                        # unreachable: the command ends
					return
				if int(pick[0]) == 1:
					hd["rewind"] = SLOT_REWIND
					hd["cursor"] = int(pick[1]) + 1
					if int(hd["cursor"]) >= SLOT_COUNT:
						hd["cursor"] = 0
				w["slot"] = int(pick[1])
				w["pos"] = pick[2]
				w["short"] = 0
				# FUN_004e9d80(P, slot): +0x4f IS the slot point (0x43be4b).
				_walk(p, Vector2i(int(pick[2].x) >> 9, int(pick[2].y) >> 9), pick[2])
			if (_phase(p) & 1) != 0:
				return                              # every other turn
			var pos: Vector2i = w["pos"]
			var cell := Vector2i(pos.x >> 9, pos.y >> 9)
			var at := _pos_of(p)
			var dx := absi(Phys.s16(pos.x - at.x))
			var dy := absi(Phys.s16(pos.y - at.y))
			var walking := bool(p.get("ordered", false))
			if dx >= SLOT_NEAR or dy >= SLOT_NEAR:
				if not walking:
					_walk(p, cell, pos)             # OURS: Main's walk stopped short; again
				return                              # not yet within 0x438 of the slot
			if int(w["result"]) == 1 and _slot_taken(hd, int(w["slot"]), p):
				_set_sub(w, 1)
				return
			# Within 12 of +0x4f is ARRIVED. Main's walk to the point ends inside
			# that same box (`pt_r`), so he arrives on the next even turn after
			# it does (OURS: the walk is Main's, not stopped from in here).
			if walking:
				return
			if dx >= SLOT_ARRIVE or dy >= SLOT_ARRIVE:
				# OURS: Main's walk ended short of the point - ask again. Twice
				# on the slot's own cell and he is taken as there (a walker the
				# engine mover cannot take ends on the cell glide).
				var n := int(w.get("short", 0)) + 1
				w["short"] = n
				if n <= SLOT_SHORT_TRIES or me != cell:
					_walk(p, cell, pos)
					return
			# ARRIVED. An obelisk, or a head presenting as a Vault, refuses all
			# but the shaman (0x43c01a).
			var t = trigger_of_head(int(w["head"]))
			if t != null and (bool(t["presents_vault"]) or int(t["type"]) == TRIG_OBELISK) \
					and int(p.get("subtype", 0)) != SHAMAN:
				_done(p)
				return
			_set_sub(w, 2)
			# SNAP onto the slot and FACE THE HEAD (0x43bf9d..).
			p["px"] = pos.x
			p["py"] = pos.y
			var hc := cell_centre(hd["cell"])
			_face(p, Phys.bearing(Phys.s16(hc.x - pos.x), Phys.s16(hc.y - pos.y)))
			p["praying"] = true
			events.append({"kind": "snap", "person": p})
		2:                                          # PRAY
			# HEADPRAY (0x43c21a) is asked EVERY turn of the pray pose, not once
			# on entry, behind the has-a-sound guard (`+0x10 & 0x10`) — so it
			# plays back to back for as long as he prays. The event carries the
			# person: Main applies the guard against his sprite (SfxPlayer
			# .has_sound), since the sim holds no voices. Sub-state 3 (the
			# pause) does not ask, and a sample already playing finishes.
			# The engine reads his +0x3c point, which every person has. Ours is
			# absent for a man handed back to the cell glide - exactly what
			# Main's "settle" does to one a Blast threw out of his slot - so
			# he sounds from where he is DRAWN (_pos_of); the think then sends
			# him back to pick a slot, _tail below.
			var at := _pos_of(p)
			if int(p.get("subtype", 0)) != SHAMAN:
				events.append({"kind": "sound", "id": SND_HEADPRAY, "person": p,
					"x": at.x, "y": at.y})
			if bool(w["enter"]):
				w["enter"] = false
				p["fanim"] = "pray"
				p["anim_hold"] = false
				if anim_pose.is_valid():
					anim_pose.call(p, false)
				w["pray"] = maxi(1, int(pray_len.call(int(p["subtype"])))) \
					if pray_len.is_valid() else 8
			else:
				w["pray"] = int(w["pray"]) - 1
				var st: Vector3i = anim_state.call(p) if anim_state.is_valid() \
					else Vector3i(-1, -1, -1)
				var last := (st.y == 0 and st.z - 1 <= st.x) if st.x >= 0 \
					else int(w["pray"]) <= 1
				if last:
					_set_sub(w, 3)
			_tail(p, w)
		3:                                          # PAUSE between prayers
			if bool(w["enter"]):
				w["enter"] = false
				p["anim_hold"] = true
				if anim_pose.is_valid():
					anim_pose.call(p, true)
				w["pause"] = PRAY_PAUSE_MIN + (_rng2() & 15)
			w["pause"] = int(w["pause"]) - 1
			if int(w["pause"]) <= 0:
				_set_sub(w, 2)
			_tail(p, w)


# Where a person is: his engine point, else where the cell glide draws him.
func _pos_of(p: Dictionary) -> Vector2i:
	if p.has("px") and p.has("py"):
		return Vector2i(int(p["px"]) & 0xffff, int(p["py"]) & 0xffff)
	var fx := float(p.get("fx", p["gx"]))
	var fy := float(p.get("fy", p["gy"]))
	return Vector2i((int(round(fx * 512.0)) + 256) & 0xffff,
		(int(round(fy * 512.0)) + 256) & 0xffff)


# Knocked out of position -> pick a slot again (0x43c30d).
func _tail(p: Dictionary, w: Dictionary) -> void:
	var pos: Vector2i = w["pos"]
	if Vector2i(int(p["gx"]), int(p["gy"])) != Vector2i(pos.x >> 9, pos.y >> 9) \
			or bool(p.get("ordered", false)):
		p["praying"] = false
		p["anim_hold"] = false
		_set_sub(w, 1)


func _set_sub(w: Dictionary, s: int) -> void:
	w["sub"] = s
	w["enter"] = true


func _walk(p: Dictionary, cell: Vector2i, pt := Vector2i(-1, -1)) -> void:
	# The engine writes the new target at once; only the WALK waits for Main.
	# Leaving ox/oy on the old destination let this turn's _near_step decide
	# he had already arrived and pick a slot from his starting cell.
	p["ox"] = PopWorld.wrapc(cell.x)
	p["oy"] = PopWorld.wrapc(cell.y)
	p["path"] = []
	p["path_i"] = 0
	var e := {"kind": "walk", "person": p,
		"gx": PopWorld.wrapc(cell.x), "gy": PopWorld.wrapc(cell.y)}
	if pt.x >= 0:
		e["x"] = pt.x                     # the walk's goal +0x4f, an engine point
		e["y"] = pt.y
	events.append(e)


func _done(p: Dictionary) -> void:
	cancel(p)
	events.append({"kind": "done", "person": p})


# |step target − position| < near on both axes. The step target is the next
# waypoint of the walk Main is running (its `path`), else the destination.
func _near_step(p: Dictionary, near: int) -> bool:
	var aim := Vector2i(int(p.get("ox", p["gx"])), int(p.get("oy", p["gy"])))
	var path: Array = p.get("path", [])
	var pi := int(p.get("path_i", 0))
	if pi < path.size():
		aim = path[pi]
	var me := cell_centre(Vector2i(int(p["gx"]), int(p["gy"])))
	var at := cell_centre(aim)
	return absi(Phys.s16(at.x - me.x)) < near and absi(Phys.s16(at.y - me.y)) < near


# FUN_0043c340 (§2.2): [result, index, position]. 1 = a free slot, 2 = all from
# the cursor on are taken so share one, 0 = unreachable.
# The probes are FUN_004ea970 on half-cell points (0x43c3ae, 0x43c563): P's
# own half-cell to the anchor's, then to each slot's. A failed anchor probe
# returns with P's "last plan failed" bit still SET; a failed slot probe clears
# it (0x43c582) before the next slot.
func _pick_slot(h: Dictionary, p: Dictionary) -> Array:
	var at := _pos_of(p)
	var from := Vector2i((at.x >> 8) & 0xff, (at.y >> 8) & 0xff)
	var a := anchor(h)
	if not _reachable(p, from, a):
		return [0, -1, Vector2i(-1, -1)]
	for pass_ in range(2):
		for i in range(int(h["cursor"]), SLOT_COUNT):
			var s := slot_pos(h, i)
			if pass_ == 0 and _slot_taken(h, i, p):
				continue
			if _reachable(p, from, s):
				return [1 if pass_ == 0 else 2, i, s]
			p["flags2"] = int(p.get("flags2", 0)) & ~0x10000000
	return [0, -1, Vector2i(-1, -1)]


# `to` is a position word. With no probe wired (module tests) a slot on
# unwalkable ground stands for "no route" (OURS: the engine has no such test).
func _reachable(p: Dictionary, from: Vector2i, to: Vector2i) -> bool:
	if reachable.is_valid():
		return bool(reachable.call(p, from, Vector2i((to.x >> 8) & 0xff, (to.y >> 8) & 0xff)))
	return world == null or world.is_walkable((to.x >> 9) & 127, (to.y >> 9) & 127)


# "A speed-0 person other than P stands exactly at the slot."
func _slot_taken(h: Dictionary, i: int, me: Dictionary) -> bool:
	for q in worshippers:
		if is_same(q, me):
			continue
		var w: Dictionary = q["worship"]
		if int(w["head"]) == int(h["slot"]) and int(w["slot"]) == i and int(w["sub"]) >= 2:
			return true
	return false


# --- who stands on the fan: FUN_0043c600 and packet 0x71 (D7) --------------------
#
# The slot fan is a table of POINTS, and the engine's own record of who is
# worshipping is where people physically stand — it keeps no per-person slot.
# FUN_0043c600(head, &idx, tribe) walks the fan from `*idx`: for each slot it
# builds the point (the head's cell centre + the slot offset turned by the head's
# facing quarter), looks along that cell's list for a PERSON (type 1) of `tribe`
# with speed 0 (`+0x5f`) standing EXACTLY on it (`+0x3d`/`+0x3f` equal the point),
# and returns the first one found per slot — a second man sharing the point is
# never seen. On a hit `*idx` is the slot it was found on; with none, or with
# `*idx >= 50`, it returns 0 and leaves `*idx` alone.
#
# Packet 0x71 (0x440dcd; payload +4 = select flag, +8 = the head's thing id)
# runs that from index 0, taking each worshipper and then idx + 1. Select: if
# FUN_004e3430(p, 1) (selectable, ghosts allowed) mark him (`+0x7a |= 0x80`, and
# `+0x14 &= ~0x10000000`), then mark everyone else aboard his vehicle
# (`+0x9f` -> the vehicle, its passenger list at `+0x7a`) through FUN_004458d0
# with no selectable test. Deselect: clear the mark on him and his vehicle's
# passengers, no test. It ends in `FUN_0047a550(0xc, player)` (the order cursor),
# which our pointer derives from the selection.
#
# Who raises it: Shift + a click on an occupant slot of a HEAD's info popup
# (0x47b1d0 builds `0x61 + 0x10 * (subject type == 5)` = 0x71, flag = "the
# clicked man is not selected", subject = the head); a plain click is command
# 0x2a on the man FUN_0043c600 finds starting at the clicked slot.
#
# (p: Dictionary) -> Array of the people aboard p's vehicle, himself included or
# not (he is skipped). Main installs it; unset: nobody has mates.
var mates_of: Callable = Callable()


# [person or null, slot]: the first standing person at slot >= idx, and the slot.
func standing_on_slot(h: Dictionary, idx: int, tribe: int) -> Array:
	if people == null or idx >= SLOT_COUNT:
		return [null, idx]
	for i in range(maxi(idx, 0), SLOT_COUNT):
		var s := slot_pos(h, i)
		var cell = people.cell_people(s.x >> 9, s.y >> 9)
		if cell == null:
			continue
		for p in cell:
			if bool(p.get("dead", false)) or int(p.get("owner", -1)) != tribe:
				continue
			if int(p.get("speed", 0)) != 0:
				continue
			var px := int(p.get("px", (int(p["gx"]) << 9) + 256)) & 0xffff
			var py := int(p.get("py", (int(p["gy"]) << 9) + 256)) & 0xffff
			if px == s.x and py == s.y:
				return [p, i]
	return [null, idx]


# Packet 0x71: [[person, on], ...] in the order the engine marks them.
func packet_select_worshippers(h: Dictionary, select: bool, tribe: int) -> Array:
	var out: Array = []
	var idx := 0
	while true:
		var r := standing_on_slot(h, idx, tribe)
		var p = r[0]
		if p == null:
			break
		idx = int(r[1])
		if not select or Person.selectable(p, true):
			out.append([p, select])
			if mates_of.is_valid():
				for m in mates_of.call(p):
					if m != null and not is_same(m, p):
						out.append([m, select])
		idx += 1
	return out


# --- the trigger, FUN_004fb270 (§3.2) ---------------------------------------------
func _trigger_turn(t: Dictionary) -> void:
	if bool(t["rearm"]):                              # +0x6e housekeeping
		t["rearm"] = false
		t["ext_fire"] = false
		t["counts"] = [0, 0, 0, 0]
		t["progress"] = 0
		# T[+0x86] is the type-1 timer's counter AND per-tribe count 0: the
		# housekeeping zeroes it (docs/engine/decodes/worship.md §3.2), or a
		# re-armed timer would fire again the moment it woke (levl2072's trap
		# pulsed every 2 turns instead of every 6).
		t["timer"] = 0
		_morph_for(t)
	if not bool(t["active"]):
		if int(t["inactive_left"]) > 0:
			t["inactive_left"] = int(t["inactive_left"]) - 1
			if int(t["inactive_left"]) == 0:
				t["active"] = true
				t["rearm"] = true
				_morph_for(t)
		return
	var fire := false
	match int(t["type"]):
		TRIG_HEAD, TRIG_OBELISK, TRIG_GARGOYLE:
			fire = _count(t)
		TRIG_TIMER:
			t["timer"] = int(t["timer"]) + 1
			fire = int(t["timer"]) >= int(t["need"])
		TRIG_VAULT:
			_count_vault(t)                             # fires only from the order
		TRIG_CONDITION:
			# 0x4fb7f1: `if (FUN_00419480(T[+0x8e])) fire = 1` — tribe out of the game.
			fire = tribe_out.is_valid() and bool(tribe_out.call(int(t["tribe"])))
		_:
			fire = false                              # 4: the Vault (fires from the order)
	if bool(t["ext_fire"]):
		fire = true
		if int(t.get("ext_leader", -1)) >= 0:
			t["leader"] = int(t["ext_leader"])      # --fire-discovery: who gets the grant
	elif fire and int(t["rand_gate"]) != 0:
		fire = (_rng() % int(t["rand_gate"])) == 0
	if fire and int(t["windup"]) == 0:
		if int(t["type"]) == TRIG_OBELISK:
			t["windup"] = OBELISK_WINDUP
			_emit_morph(t, "windup", 49)
	if int(t["windup"]) > 0:
		t["windup"] = int(t["windup"]) - 1
		fire = int(t["windup"]) <= 0
	if fire:
		_fire(t)


# The worship arm's per-person test, 0x4fb4eb..0x4fb50c (after the type,
# shaman-only, ghost and owner tests): FUN_004f62c0(P, 0x1b) - he is in state
# 10 or 0x21 and his current command is 0x1b (praying at ANY head, not
# necessarily this one) - and he is stationary (+0x5f == 0) unless the trigger
# has no head, and past the approach (+0x2d != 0). Sub-state 1 counts: a man
# who has picked a slot and stands still is a worshipper; one still walking to
# it is not. Ours: +0x5f != 0 is "Main is walking him" (`ordered`).
static func counts_as_worshipper(p: Dictionary, has_head: bool) -> bool:
	if not p.has("worship") or int(p["worship"]["sub"]) == 0:
		return false
	var st := int(p.get("state", -1))
	if st != Person.STATE_IDLE and st != 0x21:
		return false
	if has_head and bool(p.get("ordered", false)):
		return false
	return true


# §3.3. Returns whether progress filled.
func _count(t: Dictionary) -> bool:
	if (_thing_phase(t) & 3) != 0:
		return false
	var counts := [0, 0, 0, 0]
	var r := int(t["radius"])
	var side := 2 * r + 1
	var start := Vector2i(int(t["cell"].x) - r, int(t["cell"].y) - r)
	var shaman_only: bool = int(t["type"]) == TRIG_OBELISK or int(t["type"]) == TRIG_GARGOYLE
	var h = heads.get(int(t["head"]), null)
	var presence: bool = int(t["threshold"]) == 0
	if not presence and h != null:
		match ((int(h["angle"]) + 0x400) & 0x600) >> 9:   # table 0x4fbd10
			0: start.y += r
			1: start.x += r
			2: start.y -= r
			3: start.x -= r
	var last = null
	if people != null:
		for dy in range(side):
			for dx in range(side):
				for p in people.at_cell(PopWorld.wrapc(start.x + dx), PopWorld.wrapc(start.y + dy)):
					var o := int(p.get("owner", Person.OWNER_NONE))
					if o == Person.OWNER_NONE or o < 0 or o > 3:
						continue
					if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
						continue
					if shaman_only and int(p.get("subtype", 0)) != SHAMAN:
						continue
					if not presence and not counts_as_worshipper(p, h != null):
						continue
					counts[o] = int(counts[o]) + 1
					last = p
	t["counts"] = counts
	# 0x4fb55a / 0x4fb6ce: +0xa0 is written 0 BEFORE the strict argmax, so a
	# scan that counts nobody leaves the leader at tribe 0, not 0xff (the 0xff
	# written at 0x4fb338 never survives a scan). An obelisk whose wind-up ends
	# after its worshippers were knocked away therefore grants to tribe 0.
	var n := 0
	var lead := 0
	for i in range(4):
		if int(counts[i]) > n:                      # strict: the lowest tribe wins a tie
			n = int(counts[i])
			lead = i
	t["leader"] = lead
	# 0x4fb57a: the head block (popup bookkeeping, worship alert) is the worship
	# arm's alone - the presence arm jumps from its argmax to 0x4fb6ee.
	if h != null and not presence:
		if n > 0 and last != null and int(last.get("owner", -1)) != local_player:
			if not bool(t["alerted"]):
				t["alerted"] = true
				# 0x4fb5e9: FUN_00430e60's angle is the HEAD's own +0x26, so
				# zooming to the alert also turns the camera to the head.
				events.append({"kind": "alert", "trigger": t, "cell": t["cell"],
					"owner": int(last.get("owner", -1)),
					"angle": int(h.get("angle", -1))})
		else:
			t["alerted"] = false
	var need := int(t["need"])
	var nn := need * need
	var full := false
	if n > 0:
		n = mini(n, need)
		var k := need - n + 1
		t["progress"] = int(t["progress"]) + nn / (k * k)
		if int(t["progress"]) >= int(t["threshold"]) * nn:
			full = true
			t["progress"] = int(t["threshold"]) * nn
		if not bool(t["worshipped"]):
			t["worshipped"] = true
			_morph_for(t)
	else:
		if int(t["progress"]) > 0:
			t["progress"] = maxi(0, int(t["progress"]) - nn)
		if bool(t["worshipped"]):
			t["worshipped"] = false
			_morph_for(t)
	if trace:
		# H16: the firing gate's inputs, every counting scan (--worship-log):
		# type, need N, threshold T*N^2, progress, the per-tribe counts, and
		# every person ordered to THIS head with why the scan did or did not
		# count him (sub-state, subtype, cell, in/out of the square).
		var sent := []
		for p in worshippers:
			if int(p["worship"]["head"]) != int(t["head"]):
				continue
			var pc := Vector2i(int(p["gx"]), int(p["gy"]))
			var ix := PopWorld.wrapc(pc.x - start.x)
			var iy := PopWorld.wrapc(pc.y - start.y)
			sent.append("s%d/sub%d/state%d%s@(%d,%d)%s" % [int(p["worship"]["sub"]),
				int(p.get("subtype", 0)), int(p.get("state", -1)),
				"/walk" if bool(p.get("ordered", false)) else "", pc.x, pc.y,
				"in" if ix < side and iy < side else "out"])
		if sent.size() > 0 or n > 0 or int(t["progress"]) > 0 or full:
			print("WORSHIP_TRIGGER id=%d type=%d head=%d cell=(%d,%d) square=(%d,%d)+%d counts=%s need=%d progress=%d/%d windup=%d full=%s leader=%d sent=%d %s" % [
				int(t["id"]), int(t["type"]), int(t["head"]), int(t["cell"].x), int(t["cell"].y),
				PopWorld.wrapc(start.x), PopWorld.wrapc(start.y), side, str(counts),
				need, int(t["progress"]), int(t["threshold"]) * nn, int(t["windup"]), str(full), lead,
				sent.size(), " ".join(sent)])
	return full


# §3.4.
func _fire(t: Dictionary) -> void:
	var lead := int(t["leader"])
	events.append({"kind": "fired", "trigger": t, "leader": lead})
	var risen: Array = []
	for r in t["refs"]:
		var slot := int(r)
		if slot == 0 or not templates.has(slot):
			continue
		var tp: Dictionary = templates[slot]
		var cat := int(tp["cat"])
		var sub := int(tp["type"])
		var make := true
		# FUN_004f0d20 reads only the SUBTYPE: 2 and 6 look for a live one first.
		if sub == 2 or sub == 6:
			if cat == LevelObjects.CAT_SITE and sub == LevelObjects.SITE_DISCOVERY:
				for d in discoveries:
					if d["cell"] == Vector2i(int(tp["x"]), int(tp["y"])):
						make = false              # a previous one still counting
			elif cat == LevelObjects.CAT_SITE and sub == LevelObjects.SITE_TRIGGER:
				for lt in triggers:
					if lt["cell"] == Vector2i(int(tp["x"]), int(tp["y"])) and not bool(lt["dead"]):
						# 0x4fbb07 re-arms THIS trigger, not the one it found.
						t["active"] = true
						t["rearm"] = true
		if not make:
			continue
		var own := lead if (int(t["to_leader"]) != 0 and lead != Person.OWNER_NONE) \
			else int(tp["owner"])
		if cat == LevelObjects.CAT_SITE and sub == LevelObjects.SITE_DISCOVERY:
			_clone_discovery(tp, own, lead)
			if int(t["type"]) == TRIG_VAULT:
				(discoveries.back() as Dictionary)["height"] = VAULT_GLYPH_HEIGHT
		elif cat == LevelObjects.CAT_SITE and sub == LevelObjects.SITE_TRIGGER:
			var nt := _new_trigger(tp, _next_trig)
			_next_trig += 1
			nt["ph0"] = _create_t2e(LevelObjects.SITE_TRIGGER)
			nt["born"] = turn_no
			triggers.append(nt)
			events.append({"kind": "clone_trigger", "trigger": nt})
		elif cat == LevelObjects.CAT_SCENERY and sub == LevelObjects.SCENERY_STONE_HEAD:
			var nh := _new_head(tp)
			nh["slot"] = slot
			heads[slot] = nh
			risen.append(nh)
			events.append({"kind": "clone_head", "template": tp, "head": nh})
		elif cat == LevelObjects.CAT_PERSON:
			events.append({"kind": "clone_person", "template": tp, "owner": own})
		else:
			events.append({"kind": "clone_unmodelled", "template": tp, "owner": own})
	_link_clones()
	# The clone's kind is only known once it is paired (the depth is by kind).
	for nh in risen:
		nh["rise"] = rise_spec(int(nh["kind"]), turn_no)
	t["progress"] = 0
	# 0x4fbbda: uses, the 1-turn re-arm, the one-time threshold growth.
	var u := int(t["uses"])
	var delay := 0
	var last := false
	if u == 0:
		delay = 2                                    # +0x94 (forced 1) + 1
	elif u < 0:
		delay = 1
	else:
		t["uses"] = u - 1
		if int(t["uses"]) != 0:
			delay = 2
		else:
			last = true
	if delay > 0:
		if not bool(t["fired_once"]):
			t["fired_once"] = true
			t["threshold"] = int(t["threshold"]) + int(t["growth"]) / 4
		t["active"] = false
		t["inactive_left"] = delay - 1
		_morph_for(t)
	if last:
		_spend(t)


# A trigger and a head that a fire cloned in either order (levl2079's bootstrap
# trigger refs the obelisk's trigger THEN its head) meet on their shared cell:
# the engine's trigger looks its head up by cell (worship.md §3.3, `T[+0x92]`
# cached from "the first scenery on T's cell"), so the pairing never depended
# on creation order. Ours pairs at load (_new_trigger) and here, and the head's
# model kind follows its trigger (§5.1).
func _link_clones() -> void:
	for tr in triggers:
		if heads.has(int(tr["head"])):
			continue
		for hs in heads:
			var h: Dictionary = heads[hs]
			if h["cell"] == tr["cell"] and not h.has("trigger"):
				tr["head"] = int(hs)
				h["kind"] = head_kind(tr)
				h["trigger"] = int(tr["id"])
				break


# The trigger's last use: it and its templates are deleted, and the head on
# its cell starts to sink.
# CORRECTION to worship.md §5.1 ("a spent stone head nods on"): the trigger's
# own DELETE (FUN_004ef180, type 6 subtype 6) walks the scenery on its cell
# (FUN_004fbfa0) and deletes each through FUN_004a6e20, which puts a LONE
# head (fewer than two 5/9 on the cell) into scenery state 12 — it SINKS.
# FUN_004a8860 (the state's first turn) and FUN_004a8950 (every turn after),
# DECODED 2026-10-12 (docs/engine/decodes/worship.md §5.5):
#   rate  word[0x5a79bc + 24*9] = -3 altitude units a turn — no constant.dat
#         binding touches it (checked against the binding table)
#   limit by kind (+0x97, table 0x4a8af0): obelisk -700, stone head -600,
#         vault-presenting head and totem -550, anything else -550; at or
#         below it the head is deleted (FUN_004a6e20 with state 12 = plain
#         delete). A stone head is 200 turns going down, 16.7 s at 12 turns/s.
#   delay +0x7c = 0x80 turns before it starts, for a GARGOYLE (+0x97 == 5)
#         only; every other kind starts at once (0x4a8894..0x4a88a8).
#   every 32 of its turns: sound 0x9f and the rumble (Buildings.rumble).
# The dirt that sprays off it is the RENDERER's, not this think's — see
# Main._sink_dust_draw.
func _spend(t: Dictionary) -> void:
	t["dead"] = true
	triggers.erase(t)
	for r2 in t["refs"]:
		if not _referenced_elsewhere(int(r2), t):
			# FUN_004ef180 on a 6/2 TEMPLATE takes its 6/10 marker with it
			# (0x4ef2bb) — this is the moment a used Vault's gem goes.
			var tp = templates.get(int(r2), null)
			if tp != null and int(tp["cat"]) == LevelObjects.CAT_SITE \
					and int(tp["type"]) == LevelObjects.SITE_DISCOVERY:
				_delete_marker(int(tp.get("grant_type", 0)), int(tp.get("grant_model", 0)))
			templates.erase(int(r2))
	events.append({"kind": "trigger_spent", "trigger": t})
	var h = heads.get(int(t["head"]), null)
	if h != null:
		heads.erase(int(t["head"]))
		events.append(sink_event(h))


static func sink_event(h: Dictionary) -> Dictionary:
	var lim := SINK_LIMIT_OTHER
	var kind := int(h.get("kind", KIND_STONE_HEAD))
	match kind:
		KIND_OBELISK: lim = SINK_LIMIT_OBELISK
		KIND_STONE_HEAD: lim = SINK_LIMIT_STONE_HEAD
	return {"kind": "head_sink", "head": h, "rate": SINK_RATE, "limit": lim,
		"delay": SINK_DELAY_GARGOYLE if kind == KIND_GARGOYLE else 0}


# REMOVE_HEAD_AT_POS (FUN_004f2160, B-AIW8): the FIRST thing of type 6 subtype 6
# (the worship TRIGGER) in the cell is deleted (FUN_004ef180). No spend event -
# but the delete's type-6 arm (0x4ef276 -> 0x4ef382) walks the scenery on the
# trigger's cell (FUN_004fbfa0) and hands each to FUN_004a6e20 (0x4ef39b), which
# puts a lone head into scenery state 12: the head SINKS, exactly as a spent
# one does (monument_spells.md §5). Returns whether one was found.
func remove_trigger_at(cell: Vector2i) -> bool:
	for t in triggers:
		if Vector2i(t["cell"]) == cell:
			t["dead"] = true
			triggers.erase(t)
			_sink_heads_on(cell)
			return true
	return false


# FUN_004fbfa0 + FUN_004a6e20 over one cell: every live head there sinks.
func _sink_heads_on(cell: Vector2i) -> void:
	for hs in heads.keys():
		var h: Dictionary = heads[hs]
		if Vector2i(h["cell"]) == cell:
			heads.erase(hs)
			events.append(sink_event(h))


const SINK_RATE := -3                   # word[0x5a7a94]
const SINK_LIMIT_OBELISK := -700        # 0x4a8a4e
const SINK_LIMIT_STONE_HEAD := -600     # 0x4a8a55
const SINK_LIMIT_OTHER := -550          # 0x4a8a5c / 0x4a8a63 / 0x4a8a47
const SINK_DELAY_GARGOYLE := 0x80       # 0x4a88a8


# A HEAD MADE DURING PLAY RISES (docs/engine/decodes/head_rise.md — audit R3,
# the "brown disc at every tutorial obelisk site"). The scenery create's
# subtype-9 arm (0x4a5fd0, jump table 0x4a61bc) runs the rumble's mode 0 if
# the game turn [0x89d188] is <= 2 (a head loaded with the level), else, unless
# `+0x0c & 0x100000`, puts the head in state 0xb (0x4a601a). A trigger's clone
# is such a create (§3.4, FUN_004ed8a0). State 0xb's first think FUN_004a8860
# NEGATES the sink rate (+3, 0x4a88b6) and starts the offset at the kind's
# depth (the same table 0x4a8940 as the sink's end: obelisk -700, stone head
# -600, else -550) and sets the DIRT flag +0x14 |= 0x400000 (a gargoyle waits
# 128 turns first, with the flag off). FUN_004a8950 then adds 3 a turn and, the
# turn the offset reaches >= 0 (0x4a89cf), clears the flag (0x4a89d8), pins the
# offset at 0, runs the rumble's mode 0 and moves the head to its type's next
# state (typerec+0x11 = 10, the ordinary head). So a cloned obelisk climbs out
# of the ground for 234 turns throwing the same brown puffs a sinking head
# does — that ring of 7/0x33 dirt IS the disc in the footage.
# Returns {} for a head that does not rise.
const RISE_RATE := 3                    # -word[0x5a7a94], `neg ax` at 0x4a88b6
const RISE_LOAD_TURNS := 2              # `cmp dword [0x89d188], 2 ; ja` (0x4a5fed)


static func rise_spec(kind: int, game_turn: int) -> Dictionary:
	if game_turn <= RISE_LOAD_TURNS:
		return {}
	var depth := SINK_LIMIT_OTHER
	match kind:
		KIND_OBELISK: depth = SINK_LIMIT_OBELISK
		KIND_STONE_HEAD: depth = SINK_LIMIT_STONE_HEAD
	var delay := SINK_DELAY_GARGOYLE if kind == KIND_GARGOYLE else 0
	# The clone's own think runs at once (FUN_004ed700 -> the scenery think,
	# 0x4fbb82), and its first state-0xb pass both inits and steps: a head
	# with no wait is already one step up on the turn it is made.
	return {"rate": RISE_RATE, "offset": depth + (RISE_RATE if delay == 0 else 0),
		"depth": depth, "delay": delay}


# A HEAD CREATED AT LEVEL LOAD RUMBLES IN MODE 0 (0x4a5fed: game turn <= 2 ->
# FUN_004a9030(S, 0), 0x4a5ff9), and the loader creates things in FILE order,
# so it reaches only what an EARLIER record made: buildings in its 3x3 take
# the full damage threshold (by FOOTPRINT, so Main does that half:
# `_head_rumble_at_load`) and burnable scenery there is set alight
# (SceneryFire.rumble_fields) — the scenery targets are what this returns.
# Template heads count — the post-load pass takes templates off the map only
# after every create has run (FUN_004edf50, 0x48506f), and nothing after the
# creates resets scenery (the post-load calls: 0x4851e0, 0x4866a0 and 0x4edf50
# walk type 6; 0x478c60 is Atlantis; 0x4bdd40 the light). Returns
# {"head": slot, "slot": s, "cat", "type", "cell"} per scenery target in engine order
# (heads by file order, cells by Buildings.RUMBLE_ORDER, a cell's things in
# list order — ours: file order). A thing lit twice is lit once.
static func load_rumble_targets(objects: Array) -> Array:
	const Buildings := preload("res://sim/Buildings.gd")
	const SceneryFire := preload("res://sim/SceneryFire.gd")
	var out: Array = []
	var by_cell := {}
	var lit := {}
	var ordered := objects.duplicate()
	ordered.sort_custom(func(a, b): return int(a["slot"]) < int(b["slot"]))
	for o in ordered:
		var cell := Vector2i(PopWorld.wrapc(int(o["x"])), PopWorld.wrapc(int(o["y"])))
		if int(o["cat"]) == LevelObjects.CAT_SCENERY \
				and int(o["type"]) == LevelObjects.SCENERY_STONE_HEAD:
			for off in Buildings.RUMBLE_ORDER:
				var c := Vector2i(PopWorld.wrapc(cell.x + off.x), PopWorld.wrapc(cell.y + off.y))
				for t in by_cell.get(c, []):
					var cat := int(t["cat"])
					var hit := false
					if cat == LevelObjects.CAT_SCENERY and not lit.has(int(t["slot"])):
						hit = int(SceneryFire.rumble_fields(5, int(t["type"]), 1, 0, 0,
							false)[3]) == 1
						if hit:
							lit[int(t["slot"])] = true
					if hit:
						out.append({"head": int(o["slot"]), "slot": int(t["slot"]),
							"cat": cat, "type": int(t["type"]), "cell": c})
		if not by_cell.has(cell):
			by_cell[cell] = []
		(by_cell[cell] as Array).append(o)
	return out


# Turns a rise takes from its first step to the turn the offset reaches 0.
static func rise_turns(depth: int) -> int:
	return (-depth + RISE_RATE - 1) / RISE_RATE


# Verification hook (Main's --sink-head): spend the trigger whose head stands
# within a cell of `cell` now, exactly as its last use would.
func spend_head_near(cell: Vector2i) -> bool:
	for t in triggers.duplicate():
		var h = heads.get(int(t["head"]), null)
		if h == null:
			continue
		var c: Vector2i = h["cell"]
		if absi(PopWorld.wrap_delta(c.x, cell.x)) <= 1 and absi(PopWorld.wrap_delta(c.y, cell.y)) <= 1:
			_spend(t)
			return true
	return false


func _referenced_elsewhere(slot: int, me: Dictionary) -> bool:
	for t in triggers:
		if is_same(t, me):
			continue
		if (t["refs"] as Array).has(slot):
			return true
	return false


# --- the head's model, FUN_004fbd20 (§5.1) -----------------------------------------
func _morph_for(t: Dictionary) -> void:
	var h = heads.get(int(t["head"]), null)
	if h == null:
		return
	var mode := "hold1"
	match int(h["kind"]):
		KIND_STONE_HEAD:
			mode = "run" if bool(t["active"]) else "hold1"
		KIND_TOTEM:
			if bool(t["active"]):
				mode = "run" if bool(t["worshipped"]) else "hold7"
		KIND_OBELISK:
			mode = "hold1"
		_:
			mode = "static"
	_emit_morph(t, mode, 0)


func _emit_morph(t: Dictionary, mode: String, step: int) -> void:
	var h = heads.get(int(t["head"]), null)
	if h == null or String(h.get("morph", "")) == mode:
		return
	h["morph"] = mode
	events.append({"kind": "head_morph", "head": h, "mode": mode, "step": step})


# --- the Discovery, FUN_004facf0 (§4) -----------------------------------------------
func _new_discovery(tp: Dictionary, own: int) -> Dictionary:
	var d := {"id": _next_disc, "kind": int(tp.get("grant_type", 0)),
		"gid": int(tp.get("grant_model", 0)), "avail": int(tp.get("availability", 0)),
		"auto": int(tp.get("auto_grant", 0)), "amount": int(tp.get("amount", 0)),
		"owner": own, "px": int(tp.get("px", int(tp["x"]) * 512 + 256)),
		"py": int(tp.get("py", int(tp["y"]) * 512 + 256)),
		"cell": Vector2i(int(tp["x"]), int(tp["y"])), "countdown": 0,
		"tribe": Person.OWNER_NONE, "cloud": 0, "glyph": glyph_of(tp),
		"height": GLYPH_HEIGHT, "hidden": false, "fresh": true}
	_next_disc += 1
	return d


func _clone_discovery(tp: Dictionary, own: int, lead: int) -> void:
	var d := _new_discovery(tp, own)
	d["ph0"] = _create_t2e(LevelObjects.SITE_DISCOVERY)
	d["born"] = turn_no
	if lead != Person.OWNER_NONE and int(d["auto"]) == 1:
		d["countdown"] = DISCOVERY_TURNS
		d["tribe"] = lead
		d["cloud"] = CLOUD_TURNS
		events.append({"kind": "sound", "id": SND_DISCOVERY, "global": true})
	discoveries.append(d)
	events.append({"kind": "discovery_new", "discovery": d})


static func glyph_of(tp: Dictionary) -> int:
	var gid := int(tp.get("grant_model", 0))
	match int(tp.get("grant_type", 0)):
		LevelObjects.GRANT_SPELL:
			if gid >= 0 and gid < VaultAnimator.SPELL_ICON.size():
				return int(VaultAnimator.SPELL_ICON[gid])
		LevelObjects.GRANT_BUILDING:
			if gid >= 0 and gid < VaultAnimator.BUILDING_ICON.size():
				return int(VaultAnimator.BUILDING_ICON[gid])
	return MANA_GLYPH


# The glyph flight's arrival (discovery_swirl.md §3.2, non-network game):
# `D[+0x7a] = 1`, so the grant lands on the Discovery's very next think.
func flight_arrived(disc_id: int) -> void:
	for d in discoveries:
		if int(d["id"]) == disc_id and int(d["countdown"]) > 1:
			d["countdown"] = 1


func _discovery_turn(d: Dictionary) -> void:
	# A thing made during this turn's trigger pass first thinks NEXT turn
	# (DECODED, turn_order.md §1 rule 3: a thing created during the pass goes to
	# the list head, behind the walker), so 82 runs in full.
	if bool(d.get("fresh", false)):
		d["fresh"] = false
		return
	if int(d["countdown"]) == 0:
		_claim_test(d)
		return
	if int(d["cloud"]) > 0:
		d["cloud"] = int(d["cloud"]) - 1
		if int(d["cloud"]) == 0:
			d["hidden"] = true
			events.append({"kind": "cloud_end", "discovery": d,
				"local": int(d["tribe"]) == local_player})
	d["countdown"] = int(d["countdown"]) - 1
	if int(d["countdown"]) > 0:
		return
	_grant(d)
	discoveries.erase(d)
	_delete_marker(int(d["kind"]), int(d["gid"]))     # FUN_004ef180(D), 0x4fb07a
	events.append({"kind": "discovery_gone", "discovery": d})


# The unclaimed Discovery's claim test (§4.2, the `0x4faf71` block): every
# fourth think (`D[+0x2e] & 3`), the first person on its cell who is owned
# (`owner != 0xff`), not a ghost (`+0x10 & 0x800`) and executing command 0x1d
# (`FUN_004f62c0(P, 0x1d)`: state 10 or 0x21, current command record 0x1d and
# not done) claims it for his tribe: 82-turn countdown, sound 0x70 for
# everyone (FUN_0048a050(0, 0x70, 1) at 0x4fafb4), a 1-turn cloud (the `= 6`
# at 0x4fafa8 is overwritten at 0x4fafbc). The test never reads the command's
# TARGET: a man sent to another Discovery who stands on this one's cell claims
# THIS one. Held by oracle wp08_disc_claim.
const CLAIM_CLOUD_TURNS := 1


func _claim_test(d: Dictionary) -> void:
	if (_thing_phase(d) & 3) != 0:
		return
	for p in collectors:
		if not _collect_live(p):
			continue
		if Vector2i(int(p["gx"]), int(p["gy"])) != (d["cell"] as Vector2i):
			continue
		if int(p.get("owner", Person.OWNER_NONE)) == Person.OWNER_NONE:
			continue
		if (int(p.get("flags2", 0)) & Person.FLAG2_GHOST) != 0:
			continue
		var st := int(p.get("state", Person.STATE_IDLE))
		if st != Person.STATE_IDLE and st != 0x21:       # FUN_004f62c0's state gate
			continue
		d["tribe"] = int(p["owner"])
		d["countdown"] = DISCOVERY_TURNS
		d["cloud"] = CLAIM_CLOUD_TURNS
		events.append({"kind": "sound", "id": SND_DISCOVERY, "global": true})
		events.append({"kind": "discovery_claimed", "discovery": d, "person": p})
		return


# --- command 0x1d, collect a free-standing Discovery (§2.3) -----------------------

# FUN_004fb180: the UI offers 0x1d only on a live Discovery whose cell has no
# building. Returns its id, or -1.
func discovery_at(cell: Vector2i, has_building: Callable = Callable()) -> int:
	for d in discoveries:
		if (d["cell"] as Vector2i) == cell and int(d["countdown"]) == 0:
			if has_building.is_valid() and bool(has_building.call(cell)):
				continue
			return int(d["id"])
	return -1


func _disc_by_id(id: int):
	for d in discoveries:
		if int(d["id"]) == id:
			return d
	return null


# The command start (FUN_00432df0): target = the Discovery, sub-state 0.
# Subtypes 2..7 (person mask 0xfc at 0x5a7dc4 + 22*0x1d).
func order_collect(p: Dictionary, disc_id: int) -> bool:
	var st := int(p.get("subtype", 0))
	if st < 2 or st > 7 or _disc_by_id(disc_id) == null:
		return false
	cancel(p)
	p["collect"] = {"disc": disc_id, "sub": 0}
	collectors.append(p)
	return true


func is_collecting(p: Dictionary) -> bool:
	return p.has("collect")


func _collect_live(p: Dictionary) -> bool:
	return p.has("collect") and not bool(p.get("dead", false)) \
		and int(p.get("fight", 0)) == 0 and int(p.get("held", 0)) == 0


# The inline handler at 0x432961: sub-state 0 walks to the Discovery's point
# (the door of a building on its cell, FUN_004044b0 — none for a free-standing
# one); he then stands there (FUN_004d4ee0 once within 0x70 of the walk's
# target); the command is DONE as soon as the Discovery is claimed
# (`D[+0x7a] != 0`), whoever claimed it, which releases everyone sent.
func _collect_turn(p: Dictionary) -> void:
	if bool(p.get("dead", false)) or int(p.get("health", 1)) <= 0:
		cancel(p)
		return
	var c: Dictionary = p["collect"]
	var d = _disc_by_id(int(c["disc"]))
	if d == null:
		_done(p)
		return
	if int(p.get("state", Person.STATE_IDLE)) != Person.idle_state(int(p.get("subtype", 2))) \
			or int(p.get("fight", 0)) != 0 or int(p.get("held", 0)) != 0:
		return                                      # suspended (not in state 10)
	var dd: Dictionary = d
	if int(c["sub"]) == 0:
		c["sub"] = 1
		_walk(p, dd["cell"])
	if int(dd["countdown"]) != 0:
		_done(p)


# 0x4fb037 (§4.3).
func _grant(d: Dictionary) -> void:
	var tribe := int(d["tribe"])
	var id := int(d["gid"])
	var avail := int(d["avail"])
	var added := true
	match int(d["kind"]):
		LevelObjects.GRANT_SPELL:
			if charges != null:
				if avail == LevelObjects.AVAIL_ONCE:
					# At the cap nothing is added (the single-shot mark still
					# is, uncapped — FUN_004c2aa0).
					added = charges.add_charge(tribe, id)
					charges.add_single(tribe, id)
				else:
					charges.grant_owned_spell(tribe, id)
					charges.add_charge(tribe, id)
		LevelObjects.GRANT_BUILDING:
			if charges != null:
				if avail == LevelObjects.AVAIL_ONCE:
					charges.once_buildings[tribe] = int(charges.once_buildings.get(tribe, 0)) | (1 << id)
				else:
					charges.owned_buildings[tribe] = int(charges.owned_buildings.get(tribe, 0)) | (1 << id)
	events.append({"kind": "granted", "discovery": d, "tribe": tribe,
		"grant_kind": int(d["kind"]), "gid": id, "avail": avail,
		"amount": int(d["amount"]), "added": added})


# --- the Vault: trigger type 4 (§3.5) and command 0x21 (§2.4) --------------------

func vault_trigger_at(cell: Vector2i) -> Variant:
	for t in triggers:
		if int(t["type"]) != TRIG_VAULT:
			continue
		var c: Vector2i = t["cell"]
		if absi(PopWorld.wrap_delta(c.x, cell.x)) <= 1 and absi(PopWorld.wrap_delta(c.y, cell.y)) <= 1:
			return t
	return null


# --- the used Vault: building state 5 (§2.5) --------------------------------------
#
# DECODED 2026-10-12. The Vault is a BUILDING (2/0x12), never scenery, and the
# trigger's delete does nothing to it: what sinks it is the shaman's own
# Library order. At its state 8 (0x43cd77, her back at the door) the order
# puts the Vault into building STATE 5 (`+0x2c = 5` between FUN_004ed6f0 and
# FUN_004ed640; the state's enter 0x4031ad sets `+0x0c |= 0x2000000|0x100000`,
# the no-damage bits), starts the 153 -> 155 morph (FUN_004f14b0, which leaves
# base shape 152 in `+0x33`) and sets `+0xa7 = 0x28`. State 5's think is
# FUN_00407060 (dispatch 0x403527, table 0x4035f8), one call a turn:
#
#   if (+0x33 != 155) {                 ; still the morph's base shape
#       if (--(s8)+0xa7 > 0) return
#       +0xa7 = 0x40 ; static shape 155 (class: building table +0x0c) ; return
#   }
#   if (+0xa7) {                        ; standing shut
#       if (--(s8)+0xa7 > 0) return
#       +0xa7 = 0 ; +0x14 |= 0x400000   ; the DIRT flag the model draw reads
#       [0x89ce61] = 2 ; FUN_0040baf0(B, 1) ; return     ; footprint cells |= 0x100000
#   }
#   if ((+0x2e & 0x1f) == 0) sound 0x9f
#   +0x41 -= 6 (s16)                    ; the thing's ALTITUDE
#   if (+0x41 <= -800) { FUN_00503230() ; FUN_00403860(B) ; FUN_004edcf0(B) }   ; gone
#
# So from her state 8: 40 turns (the morph itself is done in 40 DRAWN FRAMES,
# a second — the snap to 155 is a no-op), 64 turns standing shut, then
# ceil((z0 + 800) / 6) turns going down, z0 being the altitude the Vault was
# created at (`+0x41 = FUN_0044e940(x, y)`, 0x403052). Level 1's Vault stands at
# 75: 146 turns, deleted with ~150 units of its 1029 still showing, 250 turns
# (20.8 s) after state 8 — the playtester's footage of it measures 20.75 s. There is no
# rumble (FUN_00407060 calls no damage routine; the scenery sink's
# FUN_004a9030 is not reached) and nobody near it is touched. Held to the exe
# case for case by `test_engine_oracle` (gamedata/oracle/vault_sink.json).
#
# The rest is decoded (decodes/worship.md, the Vault list): [0x89ce61] is the
# Guard Post campfire smoke period (Main: guard_post.vault_dirt_reset at the
# dirt step, recount at the delete); the footprint cells' 0x100000 withdraws a
# painter depth bias (nothing to port to a z-buffer); FUN_00403860 on the
# ownerless Vault clears tribe 3's spy-cloak bits (Buildings.unregister).
const VAULT_SHUT_TURNS := 0x28       # +0xa7 at the order's state 8 (0x43cdf1)
const VAULT_PAUSE_TURNS := 0x40      # +0xa7 at the snap to shape 155 (0x407120)
const VAULT_SINK_STEP := 6           # `sub ax, 6` (0x407097)
const VAULT_FLOOR := -800            # `cmp ax, 0xfce0 ; jg` (0x40709f): gone at or below
const SND_ROCK := 0x9f               # SND_EVENT_REIN_ROCK, when (+0x2e & 0x1f) == 0


func vault_at(cell: Vector2i) -> Variant:
	for vc in vaults:
		if absi(PopWorld.wrap_delta(vc.x, cell.x)) <= 1 and absi(PopWorld.wrap_delta(vc.y, cell.y)) <= 1:
			return vaults[vc]
	return null


# The order's state 8 (0x43cd77): state 5, the closing morph, +0xa7 = 0x28.
# Public so the shaman-less harness (--vault-open) can close a Vault too.
func vault_close(cell: Vector2i) -> void:
	var v = vault_at(cell)
	if v == null:
		return
	_vault_enter5(v)
	v["door_open"] = false                # the closing morph's target: +0x76 = 155
	v["shut"] = false                     # FUN_004f14b0: +0x33 = 152, the morph's base
	v["a7"] = VAULT_SHUT_TURNS


# FUN_004ed6f0 / `+0x2c = 5` / FUN_004ed640. The altitude is the Vault's own
# +0x41: set at its create from the ground under it (0x403052) and RE-SET by
# its building ground check (FUN_00408080 at 0x40825a: the footprint's mean,
# at least 1) whenever a land edit has flagged it - the "one-time seat" of
# worship.md §10 #11 is the create's, and that check is the other writer
# (monument_spells.md §3). `vault_alt` reads the building record's; until a
# check has run it is the create-time `z0`. The state-5 enter also sets the
# building's exempt + locked bits (0x4031ad), which Main applies on
# "vault_state5" so the sinking record takes no further ground checks.
var vault_alt: Callable = Callable()     # (cell: Vector2i) -> int, < 0 = never re-seated

func _vault_enter5(v: Dictionary) -> void:
	v["state"] = 5
	var seated := -1
	if vault_alt.is_valid():
		seated = int(vault_alt.call(v["cell"]))
	if seated >= 0:
		v["z"] = seated
	elif v.has("z0"):
		v["z"] = int(v["z0"])
	elif world != null:
		v["z"] = Phys.ground_at(world, int(v["px"]), int(v["py"]))
	events.append({"kind": "vault_state5", "vault": v})


func _vault_turn(v: Dictionary) -> void:
	# +0x2e: the per-thing counter the thing loop advances once a turn, from
	# the building type's creation counter (ThingPhase, B-AIW6).
	v["t2e"] = _thing_phase(v)
	for r in vault_think(v):
		match String(r):
			"shut":
				events.append({"kind": "vault_shut", "vault": v})
			"dirt":
				events.append({"kind": "vault_sink_start", "vault": v})
			"sound":
				events.append({"kind": "sound", "id": SND_ROCK, "x": int(v["px"]), "y": int(v["py"])})
			"gone":
				vaults.erase(v["cell"])
				events.append({"kind": "vault_sunk", "vault": v})


# ONE call of FUN_00407060 on `v` ({a7, shut, z, dirt, t2e}), integer for
# integer; returns what it did, in order. Static and pure so the oracle can
# hold it to the exe without a world.
static func vault_think(v: Dictionary) -> Array:
	var a7: int = int(v["a7"]) & 0xff
	if not bool(v["shut"]):
		a7 = (a7 - 1) & 0xff
		v["a7"] = a7
		if ((a7 ^ 0x80) - 0x80) > 0:          # `dec al ; test al, al ; jg` — signed
			return []
		v["a7"] = VAULT_PAUSE_TURNS
		v["shut"] = true
		return ["shut"]
	if a7 != 0:
		a7 = (a7 - 1) & 0xff
		v["a7"] = a7
		if ((a7 ^ 0x80) - 0x80) > 0:
			return []
		v["a7"] = 0
		v["dirt"] = true
		return ["dirt"]
	var out: Array = []
	if (int(v.get("t2e", 0)) & 0x1f) == 0:
		out.append("sound")
	v["z"] = Phys.s16(int(v["z"]) - VAULT_SINK_STEP)
	if int(v["z"]) <= VAULT_FLOOR:
		v["gone"] = true
		out.append("gone")
	return out


# --- the 6/10 Discovery marker: the Vault's "gem" (§5.6) ---------------------------
#
# The colour-cycling puff with a glyph in it that stands on an unused Vault is
# NOT the Discovery (a dormant template until the trigger fires) and not part
# of the building: it is a third thing, type 6 subtype 10, which the 6/2
# loader creates for every PERMANENT grant (0x485cbe: `+0x7a` = kind,
# `+0x74` = id). Its think FUN_004fc570 (state 8) dresses it exactly as a
# Discovery dresses — the grant's glyph, the Vault's marker 1 (1072) above a
# Library, the 14-frame cloud 0x589 80 below it — and then just stands. It has
# no countdown. What removes it is the DELETE of any 6/2 (FUN_004ef180,
# 0x4ef2bb): the first 6/10 in the type-6 list whose (kind, id) match goes
# with it, cloud and all. At the Vault that is the trigger's last use deleting
# its template (§3.4) — the gem goes the turn the grant fires. Every one of the
# 25 shipped PERMANENT grants stands on a Vault, and no level has two of the
# same (kind, id), so the list order "first" depends on never matters in
# shipped data - and it is now decoded: the NEWEST (turn_order.md §5).
func marker_at(cell: Vector2i) -> Variant:
	for m in markers:
		var c: Vector2i = m["cell"]
		if absi(PopWorld.wrap_delta(c.x, cell.x)) <= 1 and absi(PopWorld.wrap_delta(c.y, cell.y)) <= 1:
			return m
	return null


# FUN_004ef180 deletes the FIRST match walking the live list from its HEAD
# (0x4ef2bb..0x4ef2f3), and the head is the NEWEST thing (turn_order.md §5): of
# two 6/10 markers with one (kind, id), the most recently created goes. `markers`
# is in creation order, so the walk runs from the back.
func _delete_marker(kind: int, gid: int) -> void:
	for i in range(markers.size() - 1, -1, -1):
		var m: Dictionary = markers[i]
		if int(m["kind"]) == kind and int(m["gid"]) == gid:
			markers.remove_at(i)
			if pool != null:
				pool.kill(int(m.get("cloud", -1)))          # its cloud first (0x4ef3d8)
				pool.kill(int(m.get("pool", -1)))
			events.append({"kind": "marker_gone", "marker": m})
			return


# The Library order: the SHAMAN only (person mask 0x80). `door` is where she
# stands to pray; `vault` the building's anchor cell, which she faces.
#
# The three POINTS are engine units, from the building (Main has it): the door
# FUN_004044b0, the front point FUN_00404420 (SHAPES +4/+5 — the Vault's own
# anchor centre, 2 cells in), and the walk-away point state 9 heads for (the
# door moved 0x400 along the Vault's angle + 0x400, snapped to a cell centre).
# Absent points fall back to the cells' centres.
func order_library(p: Dictionary, trig_id: int, door: Vector2i, vault: Vector2i,
		door_pt := Vector2i(-1, -1), front_pt := Vector2i(-1, -1),
		away_pt := Vector2i(-1, -1)) -> bool:
	if int(p.get("subtype", 0)) != SHAMAN or trigger_by_id(trig_id) == null:
		return false
	cancel(p)
	p["library"] = {"trig": trig_id, "sub": 1, "enter": true, "timer": 0,
		"door": door, "vault": vault,
		"door_pt": door_pt if door_pt.x >= 0 else cell_centre(door),
		"front_pt": front_pt if front_pt.x >= 0 else cell_centre(vault),
		"away_pt": away_pt if away_pt.x >= 0 else cell_centre(door)}
	_enrol_librarian(p)
	return true


# One entry per person. A second click on the Vault while the door is still
# opening (state 3, which `cancel` leaves alone) used to APPEND her again: the
# order then ran twice a turn (double speed, doubled events), and when it ended
# `librarians.erase(p)` removed only one copy — the other had no `library` left,
# so `_library_turn` and, worse, `_count_vault` (which reads every librarian,
# for every Vault's trigger) died on it every turn from then on.
func _enrol_librarian(p: Dictionary) -> void:
	for q in librarians:
		if is_same(q, p):
			return
	librarians.append(p)


func _drop_librarian(p: Dictionary) -> void:
	for i in range(librarians.size() - 1, -1, -1):
		if is_same(librarians[i], p):
			librarians.remove_at(i)


# The order's legs inside the Vault (states 4, 7, 9) are STRAIGHT STEERS on the
# person mover (state 4, 0x43cbca..0x43cc51; 7 and 9 alike): on the leg's first
# turn `+0x10 = (+0x10 & 0xfffefff8) | 2` (pass bit 2: she may cross the
# Vault's own footprint), FUN_004e9dd0(P, point) (no route planning) and
# FUN_004d4f40 (the walk speed `base + rng % max(base >> 2, 1)` and the run
# pose); then EVERY turn, that first one too, `|+0x4f - pos| < 0xc` on both
# axes (movsx, no fold) ends the leg. The mover runs before the handler
# (0x4d32d6) with the command executor's arrival clamp (`+0x0c |= 0x200`,
# 0x432e04), so she slows onto the point. With no People mover (a module test)
# the old straight-line stand-in moves her instead.
const LIB_ARRIVE := 11
const WalkCast = preload("res://sim/WalkCast.gd")
const PassThrough = preload("res://sim/PassThrough.gd")
var shaman_speed := 58                    # MEDICINE_MAN_SPEED, set from constant.dat


# Set the heading AND the drawn facing (+0x26), which is what the sprite shows.
# The engine's mover rewrites +0x26 from the heading every turn (0x4e75bf,
# +0x400 under +0x0c & 0x8000; PersonMover's F_DRAWN_FLIP), but these handlers
# place her without the mover, so a bare `facing` left her drawn the way she
# last walked: praying with her back to the Vault and walking in backwards.
static func _face(p: Dictionary, a: int) -> void:
	p["facing"] = a
	p["drawn"] = ((a + 0x400) & 0x7ff) if (int(p.get("flags", 0)) & 0x8000) != 0 else a


func _lib_glide(p: Dictionary, to: Vector2i) -> bool:
	var l: Dictionary = p["library"]
	var mover: bool = people != null and people.get("mover") != null and world != null
	if mover:
		if not l.has("speed"):
			# The leg's first turn: free on the mover, pass bit 2, the steer,
			# the speed roll.
			l["speed"] = shaman_speed + (_rng() % maxi(1, shaman_speed >> 2))
			if not bool(p.get("wc_free", false)) or not p.has("px"):
				WalkCast.go_free(people, p)
			p["pass_ctx"] = {"bits": PassThrough.BIT_JOB_IDLE, "owner": int(p.get("owner", -1)),
				"has_job": true, "job_building": int(l.get("bid", -1)), "job_shell": -1,
				"target_building": -1}
			WalkCast.aim_point(p, to.x, to.y)
			p["flags"] = int(p.get("flags", 0)) | WalkCast.MoverO.F_ARRIVE
			p["speed"] = int(l["speed"])
			p["fanim"] = "run"
			l["mover"] = true
		else:
			WalkCast.step(people, p, world)        # the mover, before the handler
		var mdx := Phys.s16(to.x - int(p["px"]))
		var mdy := Phys.s16(to.y - int(p["py"]))
		if absi(mdx) <= LIB_ARRIVE and absi(mdy) <= LIB_ARRIVE:
			l.erase("speed")
			return true
		return false
	if not l.has("speed"):
		l["speed"] = shaman_speed + (_rng() % maxi(1, shaman_speed >> 2))
	var x := int(p.get("px", cell_centre(Vector2i(int(p["gx"]), int(p["gy"]))).x))
	var y := int(p.get("py", cell_centre(Vector2i(int(p["gx"]), int(p["gy"]))).y))
	var dx := Phys.s16(to.x - x)
	var dy := Phys.s16(to.y - y)
	if absi(dx) <= LIB_ARRIVE and absi(dy) <= LIB_ARRIVE:
		l.erase("speed")
		return true
	_face(p, Phys.bearing(dx, dy))
	var sp := int(l["speed"])
	var d := sqrt(float(dx * dx + dy * dy))
	if d <= float(sp):
		x = to.x
		y = to.y
	else:
		x += int(round(float(dx) * float(sp) / d))
		y += int(round(float(dy) * float(sp) / d))
	p["px"] = x & 0xffff
	p["py"] = y & 0xffff
	if people != null:
		people.move_to(p, (x & 0xffff) >> 9, (y & 0xffff) >> 9)
	return false


# Every 4 turns: +1 while the LOCAL player's shaman prays at the door under
# 0x21, −1 otherwise; N is not used and nothing else can advance it.
func _count_vault(t: Dictionary) -> void:
	t["leader"] = local_player                      # every turn, 0x4fb813
	if (_thing_phase(t) & 3) != 0:
		return
	var ok := false
	for p in librarians:
		if not p.has("library"):
			continue
		var l: Dictionary = p["library"]
		if int(l["trig"]) == int(t["id"]) and int(l["sub"]) == 2 \
				and int(p.get("owner", -1)) == local_player:
			ok = true
	var c := [0, 0, 0, 0]
	if ok and local_player >= 0 and local_player < 4:
		c[local_player] = 1
	t["counts"] = c
	if ok:
		if int(t["progress"]) < int(t["threshold"]):
			t["progress"] = int(t["progress"]) + 1
	elif int(t["progress"]) > 0:
		t["progress"] = int(t["progress"]) - 1


func _library_turn(p: Dictionary) -> void:
	if not p.has("library"):                 # a stale entry: nothing to run
		_drop_librarian(p)
		return
	var l: Dictionary = p["library"]
	if bool(p.get("dead", false)) or int(p.get("health", 1)) <= 0:
		p.erase("library")
		_drop_librarian(p)
		return
	# Like command 0x1b (_person_turn), command 0x21 runs from the command
	# handler in state 10 only, so a fight, the walk to one (Combat's attack
	# override) or a spell SUSPENDS it and it resumes where it was. Its engage
	# byte is 3 (`0x5a7dc3 + 22*0x21`), so she does scan and fight on the way.
	# Without this gate both systems moved her each turn — Combat 56 units
	# toward the foe, the order toward the door — and she never arrived.
	if int(p.get("state", Person.STATE_IDLE)) != Person.idle_state(int(p.get("subtype", 7))) \
			or int(p.get("fight", 0)) != 0 or int(p.get("held", 0)) != 0 \
			or p.get("attack") != null:
		return
	var t = trigger_by_id(int(l["trig"]))
	var door: Vector2i = l["door"]
	var me := Vector2i(int(p["gx"]), int(p["gy"]))
	match int(l["sub"]):
		1:                                          # walk to the door
			if t == null:
				_lib_done(p)
				return
			if bool(l["enter"]):
				l["enter"] = false
				_walk(p, door)
			elif me != door and not bool(p.get("ordered", false)) and (_phase(p) & 15) == 0:
				_walk(p, door)                      # blocked: try again (ours)
			if me == door and not bool(p.get("ordered", false)):
				# 0x43c977: on arrival, a Vault whose `+0x76` already reads 153 —
				# the door-open morph FUN_004f14b0(.., 154, 153, 40) records its
				# TARGET there when it STARTS (0x40cc4a), and only the closing
				# morph (state 8) rewrites it to 155 — sends her straight to
				# state 4: no prayer, no second door. That is a second click
				# during the door morph, or a new order after the first was lost.
				var dv = vault_at(l["vault"])
				if dv != null and bool(dv.get("door_open", false)):
					l["sub"] = 4
					p["no_orders"] = true
					events.append({"kind": "vault_enter", "person": p})
				else:
					l["sub"] = 2
					l["enter"] = true
		2:                                          # PRAY at the door
			if t == null:
				_lib_done(p)
				return
			if bool(l["enter"]):
				l["enter"] = false
				var c: Vector2i = l["door_pt"]
				p["px"] = c.x
				p["py"] = c.y
				var v := cell_centre(l["vault"])
				_face(p, Phys.bearing(Phys.s16(v.x - c.x), Phys.s16(v.y - c.y)))
				p["fanim"] = "pray"
				p["anim_hold"] = false
				p["praying"] = true
			if me != door:                          # she left the door -> back to 1
				p["praying"] = false
				l["sub"] = 1
				l["enter"] = true
				return
			if int(t["progress"]) >= int(t["threshold"]):
				l["sub"] = 3
				l["timer"] = LIB_DOOR_TURNS
				var ov = vault_at(l["vault"])
				if ov != null:
					ov["door_open"] = true          # +0x76 = 153 from the morph's start
				events.append({"kind": "vault_open", "trigger": t, "person": p,
					"vault_cell": l["vault"]})
		3:                                          # the door morph
			# Nothing changes her animation: she keeps praying (DECODED: state 3,
			# 0x43cb40..0x43cbc5, sounds 0x9f, morphs the DOOR and counts 0x28
			# down; no animation call on her).
			l["timer"] = int(l["timer"]) - 1
			if int(l["timer"]) <= 0:
				l["sub"] = 4
				# 0x43c9c2: deselected and refusing orders until state 9 —
				# NOT hidden; she walks into the model and its walls hide her.
				p["no_orders"] = true
				events.append({"kind": "vault_enter", "person": p})
		4:                                          # WALK IN, door -> front point
			p["praying"] = false
			p["lib_draw"] = true
			p["fanim"] = "run"
			if _lib_glide(p, l["front_pt"]):
				p["fanim"] = "stand"
				l["sub"] = 5
				l["timer"] = LIB_INSIDE_TURNS
		5:                                          # inside: fire at the end
			l["timer"] = int(l["timer"]) - 1
			if int(l["timer"]) <= 0:
				if t != null:
					t["ext_fire"] = true            # FUN_004fbf40: +0x6d |= 2
				l["sub"] = 6
				l["timer"] = LIB_INSIDE_TURNS
		6:
			l["timer"] = int(l["timer"]) - 1
			if int(l["timer"]) <= 0:
				l["sub"] = 7
		7:                                          # WALK OUT, back to the door
			p["fanim"] = "run"
			if _lib_glide(p, l["door_pt"]):
				# State 8: the idle pose, facing the Vault (FUN_0040a980); the
				# door sound and the close (building state 5, morph 153 -> 155
				# over 40 turns) start NOW, with her standing outside.
				p["fanim"] = "stand"
				var v := cell_centre(l["vault"])
				_face(p, Phys.bearing(Phys.s16(v.x - int(p["px"])),
					Phys.s16(v.y - int(p["py"]))))
				l["sub"] = 8
				l["timer"] = LIB_DOOR_TURNS
				events.append({"kind": "vault_close", "trigger": t, "person": p,
					"vault_cell": l["vault"]})
				vault_close(l["vault"])             # building state 5, 0x43cdbd..0x43cdf1
		8:
			l["timer"] = int(l["timer"]) - 1
			if int(l["timer"]) <= 0:
				l["sub"] = 9
		9:                                          # WALK AWAY, 0x400 out
			p["fanim"] = "run"
			if _lib_glide(p, l["away_pt"]):
				p.erase("no_orders")
				p.erase("lib_draw")
				events.append({"kind": "vault_exit", "person": p})
				_lib_done(p)


func _lib_done(p: Dictionary) -> void:
	# The order's tail (0x43cf79), on every exit that reports DONE: a Vault
	# whose trigger is gone and that is not already sinking (state 5) or
	# collapsing (3) enters state 5 — +0xa7 as it stands — and a Vault not yet
	# showing shape 155 is sent through the 153 -> 155 morph again. In the
	# order's own run both are no-ops: state 8 entered state 5, and the
	# 40-turn count has snapped the shape by the time state 9 is walked.
	var l: Dictionary = p.get("library", {})
	if bool(l.get("mover", false)) and bool(p.get("wc_free", false)):
		WalkCast.release(p)                  # off the mover where she stands
		p.erase("pass_ctx")
		p["speed"] = 0
	var v = vault_at(l["vault"]) if l.has("vault") else null
	if v != null:
		if vault_trigger_at(v["cell"]) == null and int(v["state"]) != 5:
			_vault_enter5(v)
		if not bool(v["shut"]):
			events.append({"kind": "vault_remorph", "vault": v})
	p.erase("library")
	p.erase("no_orders")
	p.erase("lib_draw")
	p["praying"] = false
	p["fanim"] = ""
	_drop_librarian(p)
	events.append({"kind": "done", "person": p})
