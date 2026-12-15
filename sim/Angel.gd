extends RefCounted
#
# ANGEL OF DEATH — spell 13, effect 19, the person of subtype 8.
# Decoded 2026-10-04 from D3DPopTB.exe: docs/engine/decodes/angel_of_death.md
# (and its person-side notes). Section numbers below are that file's.
#
#   effect 19  create 0x5121c0, think 0x512240      the arrival (+ effect 72)
#   angel      person state 28, think FUN_004db980   17 phases, own physics
#   physics    FUN_004ddb30                          flight, altitude, pose
#   victim     state 40 FUN_004e0760, throw FUN_004e0a30
#
# The angel hunts: the nearest enemy anywhere, approached in three-cell hops
# with a 24-turn hover between them and a 13x13-cell look round at each; it
# circles a victim at a standoff, dives (stunning the 3x3 round it), grabs,
# climbs 800 carrying it for 20 turns and throws it with its health set to
# zero. 2500 turns or 40 kills, then it shrinks away.
#
# Engine units: x, y u16 at 512 a cell, z RAW altitude (sim/EnginePhysics.gd).
#
# NOT MODELLED, each named (the decode has the arithmetic):
#   (The pose TWEEN through frames 76..78 is the engine's since 2026-11-05:
#   _pose_tween is FUN_004de440, Main plays its morphs. The picker is the engine's own since 2026-11-04: FUN_004dac20 ->
#   FUN_0051d0b0 with the angel's flags, drum-tower men and occupied
#   buildings included, the claim counter `+0x31`, oracle angel_pick; a
#   grabbed lodger stays in his slot until he dies, Buildings.death_eject.)
#   (The death explosion is a real Blast shockwave since 2026-11-22: Main's
#   "angel_killed" spawns effect 1, FUN_0050b630 + FUN_0050b6f0(e,3,2,5,0x62,
#   0x8c,1,0), through Main._angel_death_shock; angel_of_death.md §2.8.)
#   (The statue angels, phases 10..17, and level 2005's STATUE_TO_AOD effect
#   91 are the engine's since 2026-11-08: statue_start / _statue_turn,
#   _phase_wake, _phase_split, _phase_release, _clone — decode §2.7 and
#   angel_of_death_person_side.md "The statue".)

const Person = preload("res://sim/Person.gd")
const Alliances = preload("res://sim/Alliances.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const TargetPick = preload("res://sim/TargetPick.gd")
const CombatSim = preload("res://sim/Combat.gd")
const TowerOccupant = preload("res://sim/TowerOccupant.gd")

const FLAG_IN_BUILDING := 0x800000   # person +0x0c, "inside a building"
const BUILDING_DRUM_TOWER := 4
const BUILDING_STATE_NORMAL := 2
const STATE_ANGEL := 28
const STATE_CARRIED := 40
const STATUE_HEALTH := 16000         # 0x3e80, the +0x7c / +0x63 pin (0x4dba86, 0x4dbaa3)
const STATUE_LIFT := 0x258           # 600 above the statue (0x479994, 0x4dccf1)
const CLONE_PUSH := 0x74             # 116 units a turn off a clone's facing (0x4dd004)
const SND_STATUE_RUMBLE := 0xc5      # 197, every 4th statue turn (0x479a3f)
const AOD_DURATION_DEFAULT := 2500
const AOD_KILL_COUNT_DEFAULT := 40
const OBJ_SCALE := 160               # every angel model's OBJS +0x0c
const POSE_CRUISE := 0x45            # obj107, wing cycle obj108..113
const POSE_DIVE := 0x3e              # obj100, frames obj101..106
const TWEEN_MODEL_BASE := 0x4c       # the pose tween's models 76..78 (obj114..116)
const GRAB_REACH := 0x1f8            # 504 on both axes
const DUEL_REACH := 0x138
const HOP_DONE := 0x138
const HUNT_ARRIVED := 0x438
const SEARCH_HALF_CELLS := 12        # the picker's command rx = ry = 12: 13x13 cells
const CARRY_TURNS := 0x1c            # 28: carried 27 -> 8, thrown at 8
const THROW_SPEED := 0x190           # 400 along the angel's facing
const THROW_UP := 0x8a               # 138
# Movement class 19 (0x5a7b90 + 26*19, read from the exe): the knocked clamps
# +0x0c / +0x0e and the gravity +0x12 that FUN_004e9530 uses.
const KNOCK_VXY := 80
const KNOCK_VZ := 16
const KNOCK_GRAVITY := 32
# 0x4dbb49: the phases a knock does NOT interrupt (else phase 2, wander).
const KNOCK_KEEPS_PHASE := [1, 6, 7, 8, 11, 12, 14, 16]

# Sound events (gamedata/audio.json).
const SND_SP_ANGEL := 172
const SND_ANGEL_FALL := 217
const SND_ANGEL_LAND := 218
const SND_ANGEL_APPEAR := 216
const SND_EXPLOSION := 178
const SND_WINGFLAP := 219
const SND_ANGEL_BLAST := 220
const SND_SP_BLAST := 161

# Effect art (hfx0-0).
const SPARKLE_BASE := 1210           # anim 0x2b, 14 frames, looping
const SPARKLE_FRAMES := 14
const BREATH_BASE := 1108            # anim 0x1f, the fire breath
const BREATH_FRAMES := 12            # anim 0x1f's frame count (record +1), = its life
const BREATH_LIFE := 0xc             # e.+0x6c (0x4dd56f)
const BREATH_SPEED_ADD := 0x28       # e.+0x5f = angel +0x5f + 0x28 (0x4dd531)
const BREATH_CLIMB_ADD := 0x293      # e.+0x59 = (comp +0x6c + 0x293) & 0x7ff (0x4dd53d)

var world = null
var people = null
var buildings = null
var combat = null             # sim/Combat.gd: the picker's views and live scene
var vehicles = null           # sim/Vehicles.gd: the airship hurry and the carry's line test
var constants = null
var single_player := true
# Ascension rules (Main: rules() == "ascension"). One departure lives here:
# a lodger the angel grabs is taken OUT of his building (see _grab).
var ascension_rules := false
# Main's camera, for phase 9: -> [focus_x, focus_y, eye_bearing], engine units
# and the 2048-turn bearing from the focus toward the camera's eye.
var camera_of: Callable = Callable()
# Height bonus of whatever stands on a cell (FUN_0044e860: half the model's
# height for a building or a tree), in altitude units. Main knows the models.
var top_bonus: Callable = Callable()
# The world point of the body's model vertex 6 (FUN_00470780), the claw/mouth,
# for an angel record. Main knows the vertices; null -> a fixed offset.
var claw_of: Callable = Callable()

var arrivals: Array = []      # effect 19 + its effect 72 carrier
var statues: Array = []       # STATUE_TO_AOD effects (subtype 91), FUN_00479890
const STATUE_EFFECT := 91     # its effect subtype (thing 7/91)
# The statue's model: stage -> how many faces the mode-1 burst of that stage
# accepts (FUN_00407860 mode 1, 0x407bf4). Main counts them from the model;
# a bare test gets obj019's own counts (60 / 25 / 11).
var statue_faces: Callable = Callable()
# `[0x89c664] & 6`, the level won or lost (the leader's footer, 0x4dd36a).
var game_over: Callable = Callable()
var angels: Array = []        # the angel records (each holds its person "p")
var events: Array = []
var seed: int = 0x0a0d1357
var _next_id := 1             # records are keyed by this, never by content
var turn_no := 0


func rand() -> int:
	var v: int = (seed * 0x24a1 + 0x24df) & 0xffffffff
	seed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return seed


# The VISUAL rng [0x89bc72]: the game's shared stream (People._vrng), or a
# private copy of the same LCG when no People is wired (headless tests).
var vseed := 0x2d1b
func _vrng() -> int:
	if people != null:
		return int(people._vrng())
	var v: int = (vseed * 0x24a1 + 0x24df) & 0xffffffff
	vseed = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	return vseed


# An effect-70 sparkle's start frame (effect 72's first think, 0x514fcb..
# 0x515036): one step of the visual rng per sparkle, in creation order
# (latitude outer, azimuth inner), `k = v % frames` UNSIGNED (`div ebx`, ebx =
# anim record +1 = 14 for anim 0x2b at 0x5a6af8 + 11*0x2b), then the frame
# offset +0x37 (zeroed by FUN_004ee700, record +8 != 0) is stepped k times by
# record +3 = 4 modulo 4*14: frame index k. Teleport's beam shares effect 72.
static func spark_start_frame(v: int) -> int:
	return (v & 0xffffffff) % SPARKLE_FRAMES


func _geti(name: String, dflt: int) -> int:
	return constants.geti(name, dflt) if constants != null else dflt


func is_busy() -> bool:
	return not arrivals.is_empty() or not angels.is_empty() or not statues.is_empty()


# raw |a - b| on signed words; `o` = the file origin on that axis (Phys.fx/fy)
static func _ad(a: int, b: int, o := 0) -> int:
	return absi(Phys.s16(a - o) - Phys.s16(b - o))


static func _td(a: int, b: int) -> int:      # a torus delta, for bearings
	return Phys.s16(a - b)


static func step_angle(cur: int, tgt: int, rate: int) -> int:   # FUN_004e6c80
	var d := ((tgt - cur) & 0x7ff)
	if d > 0x400:
		d -= 0x800
	if absi(d) <= rate:
		return tgt & 0x7ff
	return (cur + (rate if d > 0 else -rate)) & 0x7ff


func _ground(x: int, y: int) -> int:
	return Phys.ground_at(world, x, y)


func _top(x: int, y: int) -> int:                  # FUN_0044e860
	var g := _ground(x, y)
	if top_bonus.is_valid():
		g += int(top_bonus.call((x >> 9) & 127, (y >> 9) & 127))
	return g


# --- THE CAST: effect 19 and its effect-72 carrier -------------------------
func cast(owner: int, x: int, y: int) -> void:
	var e := {"id": _next_id, "owner": owner, "x": x & 0xffff, "y": y & 0xffff, "turn": 0,
		"carrier": true, "z": 0x800, "sparks": []}
	_next_id += 1
	events.append({"kind": "sound", "id": SND_SP_ANGEL, "x": x, "y": y})
	arrivals.append(e)


func _arrival_turn(e: Dictionary) -> void:
	var t := int(e["turn"])
	e["turn"] = t + 1
	if bool(e["carrier"]):
		# Effect 72 (effects.md §1.2): 42 sparkles on a spinning ellipsoid that
		# ride the carrier down from absolute z 0x800 at 0x100 a turn.
		if t == 0:
			events.append({"kind": "sound", "id": SND_ANGEL_FALL, "x": e["x"], "y": e["y"]})
			make_sparks(e)
		var h := _ground(int(e["x"]), int(e["y"]))
		e["z"] = int(e["z"]) - 0x100
		if 2 + h > int(e["z"]):
			if h - 0x200 + 2 > int(e["z"]):
				e["carrier"] = false          # removed: the sparkles burst
				_burst_sparks(e)
			else:
				events.append({"kind": "sound", "id": SND_ANGEL_LAND,
					"x": e["x"], "y": e["y"]})        # effect 69, the ripple
	elif not bool(e.get("spawned", false)):
		# 0x5122af: the carrier is gone -> the angel, and effect 19 goes.
		e["spawned"] = true
		_spawn_angel(int(e["owner"]), int(e["x"]), int(e["y"]))
	_sparks_turn(e)
	if bool(e.get("spawned", false)) and (e["sparks"] as Array).is_empty():
		arrivals.erase(e)


# Effect 72's first think (0x514f7f..0x515080): one effect-70 sparkle per
# latitude 0xaa..0x3fc (step 0xaa, six) and azimuth 0..0x7fe (step 0x155,
# seven) — 42 — each with its start frame off the visual rng. Held to the exe
# by the `effect72_sparks` oracle.
func make_sparks(e: Dictionary) -> void:
	var lat := 0xaa
	while lat < 0x400:
		var az := 0
		while az < 0x800:
			(e["sparks"] as Array).append({"lat": lat, "az": az, "vx": 0,
				"vy": 0, "vz": 0, "free": false, "x": e["x"], "y": e["y"],
				"z": e["z"], "frame": spark_start_frame(_vrng())})
			az += 0x155
		lat += 0xaa


func _sparks_turn(e: Dictionary) -> void:
	for s in (e["sparks"] as Array).duplicate():
		if not bool(s["free"]):
			var el := (int(s["lat"]) - 0x200) & 0x7ff
			var r := (Phys.cos16(el) * 0x200) >> 16
			s["x"] = (int(e["x"]) + ((Phys.cos16(int(s["az"])) * r) >> 16)) & 0xffff
			s["y"] = (int(e["y"]) + ((Phys.sin16(int(s["az"])) * r) >> 16)) & 0xffff
			s["z"] = int(e["z"]) + ((Phys.sin16(el) * 0x200) >> 17)
			s["az"] = (int(s["az"]) + 0x40) & 0x7ff
		else:
			s["vz"] = int(s["vz"]) - 0x20
			var nx := (int(s["x"]) + int(s["vx"])) & 0xffff
			var ny := (int(s["y"]) + int(s["vy"])) & 0xffff
			var nz := int(s["z"]) + int(s["vz"])
			if nz < _ground(nx, ny):
				(e["sparks"] as Array).erase(s)
				continue
			s["x"] = nx
			s["y"] = ny
			s["z"] = nz
		s["frame"] = (int(s["frame"]) + 1) % SPARKLE_FRAMES


func _burst_sparks(e: Dictionary) -> void:
	for s in e["sparks"]:
		var spd := (rand() & 0x7f) + 0x60
		var hd := rand() & 0x7ff
		s["vx"] = (Phys.sin16(hd) * spd) >> 16
		s["vy"] = (Phys.cos16(hd) * spd) >> 16
		s["vz"] = (rand() & 0x7f) + 0x100
		s["free"] = true


# HARNESS: parse `--angel x,y[,tick[,owner]]` (Main's direct-spawn hook) into
# {x, y, tick, owner}; {} when it has fewer than two fields.
static func parse_spawn_arg(arg: String) -> Dictionary:
	var f := arg.split(",")
	if f.size() < 2:
		return {}
	return {"x": int(f[0]), "y": int(f[1]),
		"tick": int(f[2]) if f.size() > 2 else 0,
		"owner": int(f[3]) if f.size() > 3 else 0}


# --- THE ANGEL PERSON ---------------------------------------------------------
func _spawn_angel(owner: int, x: int, y: int, z := -1, facing := -1):
	if people == null:
		return null
	var p: Dictionary = people.spawn(Person.M_PERSON_ANGEL, owner, (x >> 9) & 127, (y >> 9) & 127)
	p["px"] = x
	p["py"] = y
	p["pz"] = _ground(x, y) if z < 0 else z
	p["flags"] = int(p["flags"]) | Person.FLAG_DYING    # +0xc & 0x4000: no generic physics
	var hd := (rand() & 0x7ff) if facing < 0 else facing & 0x7ff
	var a := {"id": _next_id, "p": p, "phase": 0, "enter": true, "sub": 0, "sub_enter": false,
		"heading": hd, "facing": hd, "speed": 0, "mode": 0, "tgt_spd": 0,
		"tgt_alt": int(p["pz"]), "rate": 0, "cruise": 0x258, "timer": 0,
		"wander_t": 0, "aux": 0, "blast": 0,
		"life": _geti("AOD_DURATION", AOD_DURATION_DEFAULT), "kills": 0,
		"dying": false, "victim": null, "hx": x, "hy": y, "wx": x, "wy": y,
		"sx": x, "sy": y, "steer_heading": false, "no_face": false,
		"backwards": false, "impulse": false, "knocked": false, "vx": 0, "vy": 0, "vz": 0,
		"hits": 0, "pose": POSE_CRUISE, "pose_want": POSE_CRUISE, "tween_c": 0,
		"tween_to": -1, "tween_turn": -1, "anim_turn": -1, "pitch": 0, "roll": 0, "scaling": false,
		"scale": OBJ_SCALE, "mode4_turn": 0, "counter": 0, "cam": [],
		"gone": false, "role": 0, "hunt": false, "held": false}
	_next_id += 1
	angels.append(a)
	events.append({"kind": "angel_new", "angel": a})
	events.append({"kind": "sound", "id": SND_ANGEL_APPEAR, "x": x, "y": y})   # 0x4d2607
	return a


func turn() -> Array:
	turn_no += 1
	for e in arrivals.duplicate():
		_arrival_turn(e)
	_carried_turn()
	for a in angels.duplicate():
		_think(a)
	# The statue effect is older than the angel it makes, and the main pass
	# walks the newest things first (turn_order.md), so the angel thinks
	# before the effect every turn — and is not thought in the turn it is made.
	for st in statues.duplicate():
		_statue_turn(st)
	var out := events
	events = []
	return out


func _set_phase(a: Dictionary, ph: int) -> void:
	a["phase"] = ph
	a["enter"] = true


func _set_sub(a: Dictionary, s: int) -> void:
	a["sub"] = s
	a["sub_enter"] = true


func _pos(a: Dictionary) -> Vector3i:
	var p: Dictionary = a["p"]
	return Vector3i(int(p["px"]), int(p["py"]), int(p["pz"]))


func _steer_point(a: Dictionary, x: int, y: int) -> void:   # FUN_004e9e50
	a["sx"] = x & 0xffff
	a["sy"] = y & 0xffff
	a["steer_heading"] = false


func _steer_heading(a: Dictionary, h: int) -> void:          # +0x57 = h, +0xc |= 0x80
	a["sh"] = h & 0x7ff
	a["steer_heading"] = true


func _think(a: Dictionary) -> void:                          # FUN_004db980
	var p: Dictionary = a["p"]
	if bool(p.get("dead", false)):
		_retire(a)
		return
	a["counter"] = int(a["counter"]) + 1
	var b := {"b12": true, "b13": false, "b14": false, "b18": false, "b19": false}
	events.append({"kind": "wingflap", "angel": a})          # 0x4dba32, every turn
	if int(a["phase"]) in [0, 10, 13]:                       # 0x4dba54
		a["speed"] = 0
		a["wander_t"] = 0
		a["phase"] = int(a["phase"]) + 1                      # the enter flag stays
	if int(a["role"]) == 0:                                   # 0x4dba86
		if int(p["health"]) <= 2:
			a["dying"] = true                                 # +0x93 |= 1
	else:
		p["health"] = STATUE_HEALTH
	if bool(a["hunt"]):                                       # 0x4dbaa3
		p["health"] = STATUE_HEALTH
	elif int(a["life"]) != 0:
		a["life"] = int(a["life"]) - 1
	if int(a["blast"]) != 0:
		events.append({"kind": "sound", "id": SND_ANGEL_BLAST, "x": p["px"], "y": p["py"]})
		b["b19"] = true
		a["blast"] = int(a["blast"]) - 1
	# 0x4dbb49: KNOCKED (+0xc & 0x2000, set by a fireball landing on its cell
	# its own throw recoil or a duel): back to wandering unless arriving, attacking,
	# leaving, vanishing or a statue. The hit count only bleeds when not.
	if bool(a["impulse"]):
		if not (int(a["phase"]) in KNOCK_KEEPS_PHASE):
			_set_phase(a, 2)
	elif int(a["hits"]) != 0 and (int(a["counter"]) & 7) == 0:
		a["hits"] = int(a["hits"]) - 1
	if bool(a["enter"]) or bool(a["sub_enter"]):
		a["backwards"] = false
	match int(a["phase"]):
		1: _phase_arrive(a)
		2: _phase_wander(a, b)
		4: _phase_choose(a, b)
		5: _phase_hop(a, b)
		6: _phase_attack(a, b)
		7: _phase_leave(a, b)
		8:
			_phase_vanish(a, b)
			return
		9: _phase_show(a)
		11: _phase_wake(a)
		12: _phase_split(a)
		17: _phase_release(a)
		_: pass
	# --- the statue leader's footer ------------------------------------- 0x4dd35d
	if bool(b["b14"]) and int(a["role"]) == 1:
		if game_over.is_valid() and bool(game_over.call()):
			a["role"] = 6                                     # 0x4dd3d4
			a["hunt"] = false
		elif not bool(a["hunt"]):
			a["hunt"] = true                                  # 0x4dd37a
			events.append({"kind": "statue_lock", "angel": a})   # input lock 2 + the info box
	# --- the footer ---------------------------------------------------- 0x4dd3de
	if bool(b["b12"]) and int(a["role"]) == 0:
		if int(a["life"]) != 0 and int(a["kills"]) < _geti("AOD_KILL_COUNT", AOD_KILL_COUNT_DEFAULT):
			if bool(a["dying"]):
				events.append({"kind": "angel_killed", "angel": a})
				_set_phase(a, 8)
		else:
			_set_phase(a, 7)
	if bool(a.get("gone", false)):
		return
	_physics(a)
	if bool(b["b13"]) or bool(b["b19"]) or bool(b["b18"]):
		var cp := _claw(a)
		cp.z -= 0x2e
		if bool(b["b19"]):
			# 0x4dd4cd..0x4dd5a9: effect 3 made 0x80 ahead of the mouth along
			# the body's facing, then re-dressed to FLY: speed = the angel's
			# + 0x28, heading = its facing (+0xc |= 0x80, steer by heading),
			# climb = body pitch + 0x293, life 12, anim 0x1f at 0x454.
			# Harmless and drawn only, so Main flies it (EffectPiece).
			var q := Phys.move(cp.x, cp.y, int(a["facing"]), 0x80)
			events.append({"kind": "breath", "angel": a,
				"at": Vector3i(q.x, q.y, cp.z),
				"speed": int(a["speed"]) + BREATH_SPEED_ADD,
				"heading": int(a["facing"]) & 0x7ff,
				"climb": (int(a["pitch"]) + BREATH_CLIMB_ADD) & 0x7ff})
		if bool(b["b13"]) and a["victim"] != null:
			var v: Dictionary = a["victim"]
			cp.z = maxi(cp.z, _ground(cp.x, cp.y))
			v["px"] = cp.x
			v["py"] = cp.y
			v["pz"] = cp.z
			var c := Vector2i((cp.x >> 9) & 127, (cp.y >> 9) & 127)
			if c != Vector2i(int(v["gx"]), int(v["gy"])):
				people.move_to(v, c.x, c.y)
		if bool(b["b18"]) and single_player:
			events.append({"kind": "throw_flash", "angel": a, "at": cp})


func _claw(a: Dictionary) -> Vector3i:
	if claw_of.is_valid():
		return claw_of.call(a)
	var pos := _pos(a)
	return Vector3i(pos.x, pos.y, pos.z - 60)


func _retire(a: Dictionary) -> void:
	a["gone"] = true
	angels.erase(a)
	events.append({"kind": "angel_gone", "angel": a})


# Phase 1, ARRIVAL — one turn (the fade-in block is dead in the shipped code).
func _phase_arrive(a: Dictionary) -> void:
	var p: Dictionary = a["p"]
	a["enter"] = false
	var g := _ground(int(p["px"]), int(p["py"]))
	p["pz"] = maxi(int(p["pz"]), g) + 100
	events.append({"kind": "sound", "id": SND_EXPLOSION, "x": p["px"], "y": p["py"]})
	for _i in range(2):
		var ang := rand() & 0x7ff
		var r := rand() % 0x280
		var m := Phys.move(int(p["px"]), int(p["py"]), ang, r)
		events.append({"kind": "smoke", "x": m.x, "y": m.y, "z": _ground(m.x, m.y) - 0x28})
	_set_phase(a, 9 if single_player and camera_of.is_valid() else 4)


# Phase 9 — fly up in front of the LOCAL player's camera and roar.
func _phase_show(a: Dictionary) -> void:
	var p: Dictionary = a["p"]
	if bool(a["enter"]):
		a["enter"] = false
		_set_sub(a, 0)
	var cam: Array = camera_of.call() if camera_of.is_valid() else [0, 0, 0]
	match int(a["sub"]):
		0:
			if bool(a["sub_enter"]):
				a["sub_enter"] = false
				a["aux"] = 120
				a["speed"] = 0x38
				a["cam"] = cam.duplicate()
				var w := Phys.move(int(cam[0]), int(cam[1]), int(cam[2]), 0x1a00)
				a["wx"] = w.x
				a["wy"] = w.y
				_steer_point(a, w.x, w.y)
				a["mode"] = 6
				a["tgt_spd"] = 0xa0
				a["tgt_alt"] = 0xb00
				a["rate"] = 0x1c
			a["aux"] = int(a["aux"]) - 1
			var dx := _td(int(a["wx"]), int(p["px"]))
			var dy := _td(int(a["wy"]), int(p["py"]))
			var d := int(sqrt(float(dx * dx + dy * dy)))
			if int(a["aux"]) <= 0 or d > 0x3000 or cam != (a["cam"] as Array):
				_set_sub(a, 2)
			elif _ad(int(a["wx"]), int(p["px"]), Phys.file_origin.x) < 0x238 and _ad(int(a["wy"]), int(p["py"]), Phys.file_origin.y) < 0x238:
				_set_sub(a, 1)
		1:
			if bool(a["sub_enter"]):
				a["sub_enter"] = false
				a["mode"] = 1
				a["timer"] = 0x20
				a["cruise"] = 0xb00 - _ground(int(p["px"]), int(p["py"]))
				a["tgt_spd"] = 0
				a["wander_t"] = 0
				a["rate"] = 0x18
			var t := int(a["timer"])
			if t >= 10 and t <= 18:
				a["blast"] = 4
			if t != 0:
				a["timer"] = t - 1
			if int(a["timer"]) == 0 and absi(int(p["pz"]) - int(a["tgt_alt"])) <= 0x20:
				_set_sub(a, 2)
			a["mode"] = 5
			var eye := Phys.move(int(cam[0]), int(cam[1]), int(cam[2]), 0x4000)
			_steer_heading(a, Phys.bearing(_td(eye.x, int(p["px"])), _td(eye.y, int(p["py"]))))
		2:
			if bool(a["sub_enter"]):
				a["sub_enter"] = false
				a["aux"] = 0x20
				a["mode"] = 6
				a["blast"] = 0
				a["speed"] = 0x20
				a["tgt_spd"] = 0xa0
				a["tgt_alt"] = 0x300
				a["rate"] = 0x24
				var off := 0x155 if (int(a["counter"]) & 1) != 0 else -0x155
				_steer_heading(a, (int(a["facing"]) + 0x400 + off) & 0x7ff)
			a["aux"] = int(a["aux"]) - 1
			if int(a["aux"]) == 0:
				_set_sub(a, 3)
		3:
			_set_phase(a, 4)


# Phase 4 — the hunt point: the nearest enemy ANGEL, else the nearest enemy
# person anywhere on the map.
func _phase_choose(a: Dictionary, b: Dictionary) -> void:
	var p: Dictionary = a["p"]
	a["enter"] = false
	if bool(a["hunt"]):
		# 0x4dc181: the statue leader hunts the shaman of player
		# (owner == 1 ? 0 : 1), with no b14 and no mode change.
		var sh = _hunted_shaman(a)
		if sh != null:
			a["hx"] = _qx(sh)
			a["hy"] = _qy(sh)
			_set_phase(a, 5)
		else:
			_set_phase(a, 2)
		return
	b["b14"] = true
	a["mode"] = 1
	var me := int(p["owner"])
	var best = null
	var best_d := 1 << 30
	for q in people.list:
		if q == p or bool(q.get("dead", false)):
			continue
		if int(q["subtype"]) != Person.M_PERSON_ANGEL or int(q["owner"]) == me:
			continue
		var d := _dist(p, q)
		if d < best_d:
			best_d = d
			best = q
	if best == null:
		for q in people.list:
			if not _enemy_ok(me, q):
				continue
			var d2 := _dist(p, q)
			if d2 < best_d:
				best_d = d2
				best = q
	if best != null:
		a["hx"] = _qx(best)
		a["hy"] = _qy(best)
		_set_phase(a, 5)
	else:
		_set_phase(a, 2)


static func _qx(q: Dictionary) -> int:
	return int(q.get("px", int(q["gx"]) * 512 + 256))


static func _qy(q: Dictionary) -> int:
	return int(q.get("py", int(q["gy"]) * 512 + 256))


static func _qz(q: Dictionary, g: int) -> int:
	return int(q.get("pz", g))


# person[+0x1c], his height above the ground on a building's floor (a guard
# tower's top, sim/TowerOccupant.gd), 0 elsewhere.
static func _v_height(q: Dictionary) -> int:
	return int(q.get("tower_h", 0))


func _dist(p: Dictionary, q: Dictionary) -> int:             # FUN_004503f0
	var dx := _td(_qx(q), int(p["px"]))
	var dy := _td(_qy(q), int(p["py"]))
	return int(sqrt(float(dx * dx + dy * dy)))


# The inlined combat predicate (0x4dc032..0x4dc17c): a real, un-allied enemy
# person, alive, not invisible, not a disguised spy of mine.
func _enemy_ok(me: int, q: Dictionary) -> bool:
	if bool(q.get("dead", false)) or int(q["health"]) <= 0:
		return false
	var o := int(q["owner"])
	if o < 0 or o > 3 or me < 0 or me > 3 or o == me:
		return false
	if Alliances.allied(me, o):          # 0x4dc04a: never the caster's ally
		return false
	if int(q["state"]) == 0x17 or int(q["state"]) == STATE_CARRIED:
		return false
	if (int(q.get("flags2", 0)) & Person.FLAG2_INVISIBLE) != 0:
		return false
	return true


# Phase 5 — hop toward the hunt point, hover, look round.
func _phase_hop(a: Dictionary, b: Dictionary) -> void:
	var p: Dictionary = a["p"]
	b["b14"] = true
	if bool(a["enter"]):
		a["enter"] = false
		a["cruise"] = 0x258
		_set_sub(a, 0)
	if int(a["sub"]) == 0:
		if _hop(a):
			_set_sub(a, 1)
	else:
		if _hover(a):
			if (rand() & 0x3f) == 1:
				a["blast"] = 3
			var v = _pick(a)
			a["victim"] = v
			if v != null:
				_set_phase(a, 6)
			elif _ad(int(a["hx"]), int(p["px"]), Phys.file_origin.x) < HUNT_ARRIVED \
					and _ad(int(a["hy"]), int(p["py"]), Phys.file_origin.y) < HUNT_ARRIVED:
				_set_phase(a, 2)
			else:
				_set_phase(a, 5)


func _hop(a: Dictionary) -> bool:                            # FUN_004dd7a0
	var p: Dictionary = a["p"]
	if bool(a["sub_enter"]):
		a["sub_enter"] = false
		var bb := Phys.bearing(_td(int(a["hx"]), int(p["px"])), _td(int(a["hy"]), int(p["py"])))
		var low := 1 << 30
		var high := -(1 << 30)
		var pt := Vector2i(int(p["px"]), int(p["py"]))
		for k in range(8):
			var h := (bb - 0xe3 + 0x38 * k) & 0x7ff
			var r: Array = _hop_score(a, h)
			var sc: int = r[0]
			if sc < low or (sc == low and (rand() & 0xf) == 0):
				low = sc
				pt = r[1]
			high = maxi(high, sc)
		if high == low:
			pt = Phys.move(int(p["px"]), int(p["py"]), bb + (rand() % 0x1c7) - 0xe3, 0x600)
		a["mode"] = 2
		a["tgt_spd"] = 0x68
		a["speed"] = 0x11
		a["tgt_alt"] = _top(pt.x, pt.y) + (rand() & 0xff) + 0x12c
		a["wx"] = pt.x
		a["wy"] = pt.y
		_steer_point(a, pt.x, pt.y)
	return _ad(int(a["wx"]), int(p["px"]), Phys.file_origin.x) < HOP_DONE and _ad(int(a["wy"]), int(p["py"]), Phys.file_origin.y) < HOP_DONE


func _hop_score(a: Dictionary, h: int) -> Array:              # FUN_004dda20
	var p: Dictionary = a["p"]
	var sum := 0
	var best_e := -1
	var pt := Vector2i(int(p["px"]), int(p["py"]))
	for k in range(1, 9):
		var s := Phys.move(int(p["px"]), int(p["py"]), h, 0xc0 * k)
		var dh := _top(s.x, s.y) - int(p["pz"])
		sum += dh
		var dist := 0xc0 * k
		var e := 0x200
		if dh > 0:
			e = (0x400 - Phys.atan_engine(dist, -dh)) & 0x7ff
		elif dh < 0:
			e = Phys.atan_engine(dist, dh) & 0x7ff
		if e >= best_e:
			best_e = e
			pt = s
	return [sum + 0x2000, pt]


func _hover(a: Dictionary) -> bool:                           # FUN_004dab60
	var p: Dictionary = a["p"]
	if bool(a["sub_enter"]):
		a["sub_enter"] = false
		a["mode"] = 0
		a["tgt_spd"] = 4
		a["rate"] = 0x10
		a["timer"] = 0x18
		a["tgt_alt"] = _top(int(p["px"]), int(p["py"])) + int(a["cruise"])
		_steer_heading(a, int(a["heading"]))
	var look := 0x71 if (int(a["counter"]) & 0x10) != 0 else -0x71
	a["facing"] = step_angle(int(a["facing"]), int(a["heading"]) + look, 0x38)
	a["timer"] = int(a["timer"]) - 1
	return int(a["timer"]) <= 0


# The local victim search, FUN_004dac20 -> FUN_0051d0b0 (decode 3.4): the
# shared picker run with the angel's flags over the 13x13 cells round it
# (command 0x13, rx = ry = 12 half-cells, centred on its own half-cell) —
# TargetPick.angel_gather, then TargetPick.pick_cat with the angel's claim bit
# (0x100000; FireWarriors.pick_fw explains). The pick is CLAIMED (FUN_0051fe40 -> TargetPick.claim_ord,
# 0x51dc7b), the building itself when one is chosen. A building pick (kind 3)
# becomes its FIRST live occupant (0x4dacca..0x4dad46: the six slots in
# order, a slot whose thing is dead or freed skipped); none -> no victim.
# The `+0x63` arm (a statue angel aimed at a shaman, 0x4dad60) belongs to the
# statue angels, which this sim does not run (header).
func _pick(a: Dictionary):
	var p: Dictionary = a["p"]
	if bool(a.get("hunt", false)):
		return _hunted_shaman(a)                         # 0x4dad60: no look round
	var cb = _combat()
	var sc = cb.live_scene(p)
	var me: Dictionary = cb.view_person(p)
	var cands := TargetPick.angel_gather(me, SEARCH_HALF_CELLS, sc)
	var i := TargetPick.pick_cat(cands, false, true)
	if i < 0:
		return null
	var c: Dictionary = cands[i]
	var v: Dictionary = c["view"]
	var is_b := bool(c["is_building"])
	TargetPick.claim_ord(v, cb.building_claim_cap(int(v["sub"])) if is_b else 3)
	cb.store_claim(v)
	if not is_b:
		return v["ref"]
	var b: Dictionary = v["ref"]
	if int(b.get("occupants", 0)) == 0:
		return null
	return first_live(b.get("lodgers", []))


# 0x4dacff..0x4dad46: the first of the six slots (in slot order) naming a live
# thing — an empty slot (0, our null) and a dead or freed thing (`+0x0c & 1`,
# type 0; our `dead`) are stepped over. null when none is.
static func first_live(slots: Array):
	for k in range(mini(slots.size(), 6)):
		var q = slots[k]
		if q is Dictionary and not bool((q as Dictionary).get("dead", false)):
			return q
	return null


# Combat owns the views and the live scene the picker walks; Main hands its
# own in, a bare test gets one built over the same people and buildings.
func _combat():
	if combat == null:
		combat = CombatSim.new(people, world, constants)
		combat.buildings = buildings
	return combat


# FUN_0040a3f0(thing, 0): the building on the cell under an engine point
# (cell flag 0x200 and the cell's thing), or null.
func _building_under(x: int, y: int):
	if buildings == null:
		return null
	var bid: int = buildings.building_on_cell((x >> 9) & 127, (y >> 9) & 127)
	return buildings.get_building(bid) if bid >= 0 else null


# Phase 6 — approach, dive, grab, carry, throw.
func _phase_attack(a: Dictionary, b: Dictionary) -> void:
	var p: Dictionary = a["p"]
	b["b12"] = false
	var v = a["victim"]
	if v == null or bool((v as Dictionary).get("dead", false)):
		_give_up(a, b)
		return
	var vd: Dictionary = v
	var v_angel := int(vd["subtype"]) == Person.M_PERSON_ANGEL
	var vx := _qx(vd)
	var vy := _qy(vd)
	# 0x4dc30e..0x4dc32d: `bld = FUN_0040a3f0(v, 0)`, the building whose
	# footprint holds v's cell (any subtype); a victim INDOORS with none there
	# is out of reach -> give up (and re-pick at once).
	var bld = _building_under(vx, vy)
	if (int(vd.get("flags", 0)) & FLAG_IN_BUILDING) != 0 and bld == null:
		_give_up(a, b)
		return
	# 0x4dc352..0x4dc35f: perched = on a building and standing (+0x5f == 0).
	var perched: bool = bld != null and int(vd.get("speed", 0)) == 0
	if bool(a["enter"]):
		a["enter"] = false
		_set_sub(a, 0)
	var vz := _qz(vd, _ground(vx, vy))
	match int(a["sub"]):
		0:
			b["b14"] = true
			b["b12"] = true
			if (rand() & 0x3f) == 1:
				a["blast"] = 3
			if _approach(a, vd):
				_set_sub(a, 1)
			elif int(a["hits"]) > 6:
				a["blast"] = 8
				a["hits"] = 0
				_set_sub(a, 1)
		1:
			if bool(a["sub_enter"]):
				a["sub_enter"] = false
				a["mode"] = 2
				a["timer"] = 2
				a["rate"] = 0x400
				# 0x4dc43a..0x4dc4be: 0xc8 for an angel, for a man up an
				# OPERATING drum tower (indoors, the cell's building subtype 4
				# in state 2) and for a perched one; 0xa0 otherwise.
				var fast := v_angel or perched
				if not fast and (int(vd.get("flags", 0)) & FLAG_IN_BUILDING) != 0 and bld != null:
					fast = int(bld["subtype"]) == BUILDING_DRUM_TOWER \
						and int(bld.get("state", 0)) == BUILDING_STATE_NORMAL
				a["tgt_spd"] = 0xc8 if fast else 0xa0
				a["speed"] = int(a["tgt_spd"]) / 2
			if int(a["timer"]) != 0:
				a["timer"] = int(a["timer"]) - 1
				if int(a["timer"]) == 0:
					if not v_angel and int(vd.get("held", 0)) == 0:
						_stun(a, vd)
					a["mode"] = 3
			a["hits"] = 0
			a["tgt_alt"] = _v_height(vd) + vz          # 0x4dc525: v[+0x1c] + v.z
			a["wx"] = vx
			a["wy"] = vy
			_steer_point(a, vx, vy)
			if not v_angel:
				if _ad(vx, int(p["px"]), Phys.file_origin.x) < GRAB_REACH and _ad(vy, int(p["py"]), Phys.file_origin.y) < GRAB_REACH:
					a["speed"] = int(a["speed"]) << 1
					_grab(a, vd)
					_set_sub(a, 2)
			elif _ad(vx, int(p["px"]), Phys.file_origin.x) < DUEL_REACH and _ad(vy, int(p["py"]), Phys.file_origin.y) < DUEL_REACH:
				b["b12"] = true
				a["speed"] = int(a["speed"]) << 1
				_duel(a, vd)
				_set_sub(a, 2)
		2:
			if bool(a["sub_enter"]):
				a["sub_enter"] = false
				a["timer"] = CARRY_TURNS
				a["rate"] = 0x30
				a["tgt_alt"] = int(p["pz"]) + 0x320
				a["speed"] = (int(a["speed"]) / 2) * 30 / 32
				var h := int(a["heading"])
				if not _line_clear(a, h, 0xa00, null):
					a["backwards"] = true
					a["mode"] = 0
					a["tgt_spd"] = 0
					h = (h + 0x400) & 0x7ff
				else:
					a["mode"] = 4
					a["tgt_spd"] = int(a["speed"]) / 2
				_steer_heading(a, h)
			if not bool(a["backwards"]):
				var h2 := (int(a["heading"]) + (0x16 if (int(vd["phase"]) & 1) != 0 else -0x16)) & 0x7ff
				if _line_clear(a, h2, 0xa00, null):
					_steer_heading(a, h2)
			a["timer"] = int(a["timer"]) - 1
			var t := int(a["timer"])
			a["hits"] = 0
			if not v_angel:
				b["b13"] = true
				if t == 8:
					_throw(a, vd)
					b["b18"] = true
				elif t == 7:
					a["blast"] = 4
					a["tgt_spd"] = 0
					b["b13"] = false
					# 0x4dc75f: the RECOIL — +0xc |= 0x2000|0x80000 and
					# FUN_004e94f0(&vel, 0x100, facing + 0x400): 256 backwards,
					# added to the stored flight velocity.
					_shove(a, 0x100, int(a["facing"]) + 0x400)
					a["backwards"] = false
				elif t < 8:
					b["b13"] = false
			if t <= 0:
				a["backwards"] = false
				_give_up(a, b)


# FUN_004de570(angel, shooter), from the firewarrior shot's landing only
# (0x5146ea) — decode §3.8. Every hit counts (+0x7b, capped at 200; phase 6's
# approach dives at once past 6). Then, unless the angel is spent, arriving,
# leaving or vanishing, already diving or carrying, or already after a
# firewarrior, it drops what it was doing and goes for the shooter.
func retaliate(p: Dictionary, shooter: Dictionary) -> void:
	var a = null
	for r in angels:
		if is_same(r["p"], p):
			a = r
	if a == null:
		return
	if int(a["hits"]) < 200:
		a["hits"] = int(a["hits"]) + 1
	# 0x4de586: a shooter inside a building other than a drum tower is out of
	# reach. Nobody in this sim shoots from inside a building, so it never
	# fires here.
	if int(p["health"]) <= 2 or bool(a["dying"]):
		return
	var ph := int(a["phase"])
	if ph == 1 or ph == 7 or ph == 8:
		return
	if ph == 6 and (int(a["sub"]) == 1 or int(a["sub"]) == 2):
		return
	var v = a["victim"]
	if v != null and not bool((v as Dictionary).get("dead", false)) \
			and int((v as Dictionary)["subtype"]) == Person.M_PERSON_SUPER_WARRIOR:
		return
	a["victim"] = shooter
	_set_phase(a, 6)


func _give_up(a: Dictionary, b: Dictionary) -> void:          # 0x4dc7bc
	b["b12"] = true
	var v = _pick(a)
	a["victim"] = v
	a["backwards"] = false
	_set_phase(a, 6 if v != null else 2)


func _approach(a: Dictionary, v: Dictionary) -> bool:        # FUN_004dada0
	var p: Dictionary = a["p"]
	var v_angel := int(v["subtype"]) == Person.M_PERSON_ANGEL
	var ok := true
	var s12 := false
	var s14 := false
	var s15 := false
	var s17 := false
	if bool(a["sub_enter"]):
		a["sub_enter"] = false
		a["mode"] = 0
		a["rate"] = 0xc
		if v_angel:
			a["timer"] = 0x80
			a["aux"] = int(v.get("aux", 0)) - 1
		else:
			a["timer"] = 0x20
			a["aux"] = rand() & 1
	var vx := _qx(v)
	var vy := _qy(v)
	var vz := _qz(v, _ground(vx, vy))
	var r := 0
	if not v_angel:
		# 0x4dae4d: v[+0x1c] + v.z + 0x10, then by FUN_0040a3f0(v, 4): a man
		# on a DRUM TOWER is circled at 0xa00 and 0x249 above, anyone else
		# at 0x500 and 0x30c above.
		var b4 = _building_under(vx, vy)
		var on_tower: bool = b4 != null and int(b4["subtype"]) == BUILDING_DRUM_TOWER
		a["tgt_alt"] = _v_height(v) + vz + 0x10 + (0x249 if on_tower else 0x30c)
		r = 0xa00 if on_tower else 0x500
	else:
		r = 0xc00
		a["tgt_alt"] = vz
	if int(a["tgt_alt"]) - 0x10 > int(p["pz"]):
		ok = false
		s12 = true
	if v_angel and ok:
		s17 = true
	var bb := Phys.bearing(_td(vx, int(p["px"])), _td(vy, int(p["py"])))
	if not s17:
		var w := Phys.move(vx, vy, bb, -r)
		if int(a["timer"]) != 0:
			s12 = true
		if int(a["tgt_alt"]) - 0x20 > int(p["pz"]):
			ok = false
			s12 = true
		if not s12 and not _line_clear(a, -1, 0, v):
			s12 = true
			a["timer"] = maxi(int(a["timer"]), 4)
		if s12:
			var h := (bb + 0x400 + (0x38 if int(a["aux"]) != 0 else -0x38)) & 0x7ff
			w = Phys.move(vx, vy, h, r)
		else:
			s14 = true
		a["hx"] = w.x
		a["hy"] = w.y
		a["wx"] = w.x
		a["wy"] = w.y
		_steer_point(a, w.x, w.y)
		if _ad(w.x, int(p["px"]), Phys.file_origin.x) < 0x70 and _ad(w.y, int(p["py"]), Phys.file_origin.y) < 0x70:
			s15 = true
			a["tgt_spd"] = 0
			a["speed"] = int(a["speed"]) >> 2
		else:
			a["tgt_spd"] = 0x6e if int(v.get("speed", 0)) != 0 else 0x3c
	else:
		a["tgt_spd"] = 0x3c
		s14 = true
		ok = true
		var h2 := (Phys.bearing(_td(int(p["px"]), vx), _td(int(p["py"]), vy))
			+ (0x38 if int(a["aux"]) != 0 else -0x38)) & 0x7ff
		var w2 := Phys.move(vx, vy, h2, r)
		a["hx"] = w2.x
		a["hy"] = w2.y
		a["wx"] = w2.x
		a["wy"] = w2.y
		_steer_point(a, w2.x, w2.y)
		if _ad(w2.x, int(p["px"]), Phys.file_origin.x) < 0x438 and _ad(w2.y, int(p["py"]), Phys.file_origin.y) < 0x438:
			s15 = true
			if (rand() & 0xf) == 1:
				a["blast"] = 3
	a["heading"] = bb
	a["facing"] = step_angle(int(a["facing"]), bb, 0x70)
	if int(a["timer"]) != 0:
		a["timer"] = int(a["timer"]) - 1
	return s15 and s14 and ok and int(a["timer"]) == 0


# FUN_004db280 (to a victim) / FUN_004db420 (0xa00 ahead): the half-cells on
# the line must be free of buildings (other than the victim's) and pass the
# slope mask.
func _line_clear(a: Dictionary, heading: int, dist: int, v) -> bool:
	var p: Dictionary = a["p"]
	var x0 := int(p["px"])
	var y0 := int(p["py"])
	var x1: int
	var y1: int
	var skip := Vector2i(-1, -1)
	var skip_b := -1                 # FUN_004db280: the building under v is no obstacle
	if v != null:
		x1 = _qx(v)
		y1 = _qy(v)
		skip = Vector2i((x1 >> 9) & 127, (y1 >> 9) & 127)
		if buildings != null:
			skip_b = buildings.building_on_cell(skip.x, skip.y)
	else:
		var e := Phys.move(x0, y0, heading, dist)
		x1 = e.x
		y1 = e.y
	var dx := _td(x1, x0)
	var dy := _td(y1, y0)
	var n := maxi(1, maxi(absi(dx), absi(dy)) / 256)
	for i in range(1, n + 1):
		var x := (x0 + dx * i / n) & 0xffff
		var y := (y0 + dy * i / n) & 0xffff
		var c := Vector2i((x >> 9) & 127, (y >> 9) & 127)
		if c != skip and buildings != null and buildings.blocks_cell(c.x, c.y) \
				and (skip_b < 0 or buildings.building_on_cell(c.x, c.y) != skip_b):
			return false
		# FUN_004db420's `& 0x206`: cell flag 0x4, the level's NO_ENTRY fence.
		if c != skip and world.no_entry_at(c.x, c.y):
			return false
		# FUN_004db420 only (0x4db588): any vehicle on the cell (FUN_004666a0)
		# blocks the line ahead. FUN_004db280, the line to a victim, has no such test.
		if v == null and vehicles != null and vehicles.first_vehicle_at(c.x, c.y) != null:
			return false
		if not Phys.passable_at(world, x, y):
			return false
	return true


func _stun(a: Dictionary, v: Dictionary) -> void:            # FUN_004db5e0
	var p: Dictionary = a["p"]
	var bb := Phys.bearing(_td(_qx(v), int(p["px"])), _td(_qy(v), int(p["py"])))
	for q in people.in_box(int(v["gx"]), int(v["gy"]), 1):
		if int(q["owner"]) == int(p["owner"]):
			continue
		var st := int(q["subtype"])
		if st == Person.M_PERSON_MEDICINE_MAN or st == Person.M_PERSON_ANGEL:
			continue                                   # type flags2 bit 0
		var h := (bb + (rand() % 0x38e) - 0x1c7) & 0x7ff
		if (int(q.get("flags", 0)) & Person.FLAG_LOCKED) == 0:
			people.set_state(q, Person.STATE_STUNNED)
		q["panic_dir"] = h


func _grab(a: Dictionary, v: Dictionary) -> void:
	a["victim"] = v
	v["grabbed_by"] = a
	if not carried.has(v):
		carried.append(v)
	# ASCENSION DEPARTURE (rules, not look). The engine grabs a lodger (a hut's
	# occupant or a drum-tower man, picked through his building, 3.4) without
	# taking him out: his `+0x0c & 0x800000` stays set, so the moment the claw
	# carries him off the footprint phase 6's head (0x4dc325) gives up, and the
	# re-pick (FUN_004dac20) names the SAME building's first live slot — him —
	# every turn after: the angel hangs in the air with him undrawn in its claw
	# until it dies, leaves or a closer enemy walks into its 13x13 (decode 3.4,
	# "A grabbed lodger"). Ascension takes him out of the building here, so he
	# is carried, drawn and thrown like anyone grabbed in the open.
	var left := -1
	var was_tower := false
	if ascension_rules and buildings != null \
			and (int(v.get("flags", 0)) & FLAG_IN_BUILDING) != 0:
		left = buildings.lodger_building(v)
		if left >= 0:
			buildings.eject_person(left, v)
		v["flags"] = int(v["flags"]) & ~FLAG_IN_BUILDING
		was_tower = v.has("tower")
		if was_tower:
			TowerOccupant.vacate(v, people)
	v["px"] = _qx(v)
	v["py"] = _qy(v)
	v["pz"] = _qz(v, _ground(int(v["px"]), int(v["py"])))
	if (int(v.get("flags", 0)) & Person.FLAG_LOCKED) == 0:
		people.set_state(v, STATE_CARRIED)
		# State 40's ENTER, FUN_004e05e0, locks him first thing
		# (`+0x0c |= 0x100000`, 0x4e05ec): every park site and the un-park
		# FUN_00418ce0 skip a locked person, so a computer player's sweep
		# (SEND_ALL_PEOPLE_TO_MARKER state 1) never holds him and the ring
		# dispatch FUN_004359b0 (parked people only, `+0x7a & 0x80`) never
		# hands him its commands. His state-40 think clears it at the throw.
		v["flags"] = int(v.get("flags", 0)) | Person.FLAG_LOCKED
	v["fanim"] = "fly"
	events.append({"kind": "grab", "angel": a, "person": v, "left_building": left,
		"tower": was_tower})


# FUN_004e0a30 — the throw: 400 along the angel's facing and 138 up, a kill,
# and the victim's health set to nothing (Bloodlust keeps 7/8; Magical Shield
# does not help — the routine never goes through the damage function).
func _throw(a: Dictionary, v: Dictionary) -> void:
	var p: Dictionary = a["p"]
	v.erase("grabbed_by")
	carried.erase(v)
	v["airborne"] = true
	v["thrown"] = true
	v["flags"] = int(v["flags"]) | Person.FLAG_KNOCKED     # 0x4e09b2 / 0x4e09ee
	v["vx"] = (Phys.sin16(int(a["facing"])) * THROW_SPEED) >> 16
	v["vy"] = (Phys.cos16(int(a["facing"])) * THROW_SPEED) >> 16
	v["vz"] = THROW_UP
	if (int(v.get("flags2", 0)) & Person.FLAG2_GHOST) == 0:
		a["kills"] = int(a["kills"]) + 1
	var dmg := int(v["health"])
	if (int(v.get("flags3", 0)) & Person.FLAG3_BLOODLUST) != 0:
		dmg = dmg >> int(people.bloodlust_shift)
	v["health"] = int(v["health"]) - dmg
	if int(v["owner"]) >= 0 and int(v["owner"]) <= 3:
		v["last_hit_by"] = int(p["owner"])
	# The carried state's own think, next turn: `+0x0c &= ~0x100000`
	# (0x4e079b), then state 31 (area death), or a ghost is simply removed
	# (FUN_004e0760).
	v["flags"] = int(v["flags"]) & ~Person.FLAG_LOCKED
	if people.enter_area_death(v):
		v["flags"] = int(v["flags"]) | Person.FLAG_DYING     # under physics
		thrown.append(v)
	events.append({"kind": "throw", "angel": a, "person": v})


var thrown: Array = []        # the angel's victims in flight
var carried: Array = []       # grabbed (state 40) and not yet thrown


# STATE 40's own think, FUN_004e0760 (decode 3.6), for every victim still in
# the claw: `grabber = thing(+0x72)` if it is live (`+0x0c & 1` clear, type
# non-zero, 0x4e0767..0x4e0785); while the throw flag `+0x2d` is 0 and the
# grabber lives, nothing (the angel's footer moves him). Otherwise
# `+0x0c &= ~0x100000`, a ghost is removed, `+0x0c &= ~0x4000`,
# `+0x10 |= 0x2000` and state 31, area death (0x4e0795..0x4e07db). Our throw
# runs that tail itself (_throw), so what is left here is a victim whose angel
# is GONE without throwing him — it vanished, was killed or left while he was
# still held (the grabbed-lodger case above leaves him held for good). He
# drops from where the claw left him under the same flight as a thrown man,
# with no impulse and no damage: the area death is what kills him.
func _carried_turn() -> void:
	for v in carried.duplicate():
		if bool(v.get("dead", false)) or not v.has("grabbed_by"):
			carried.erase(v)
			continue
		var g: Dictionary = v["grabbed_by"]
		if not bool(g.get("gone", false)) and not bool((g["p"] as Dictionary).get("dead", false)):
			continue
		carried.erase(v)
		v.erase("grabbed_by")
		v["airborne"] = true
		v["thrown"] = true
		v["vx"] = 0
		v["vy"] = 0
		v["vz"] = 0
		v["flags"] = int(v["flags"]) & ~Person.FLAG_LOCKED
		if people.enter_area_death(v):
			v["flags"] = int(v["flags"]) | Person.FLAG_DYING
			thrown.append(v)
			events.append({"kind": "throw", "angel": g, "person": v})


func flight_turn() -> Array:
	var out: Array = []
	for v in thrown.duplicate():
		if bool(v.get("dead", false)) or not bool(v.get("thrown", false)):
			thrown.erase(v)
			continue
		var ev: Dictionary = Phys.thrown_turn(world, v, 64)
		var c := Vector2i((int(v["px"]) >> 9) & 127, (int(v["py"]) >> 9) & 127)
		if c != Vector2i(int(v["gx"]), int(v["gy"])):
			people.move_to(v, c.x, c.y)
		if bool(ev["landed"]):
			if bool(ev["fall_damage"]):
				people.damage(v, _geti("FALL_OUT_OF_WW_DAMAGE", 700), Person.OWNER_NONE, true)
			out.append({"kind": "land", "person": v, "water": bool(ev["water"])})
		if bool(ev["settled"]):
			v["thrown"] = false
			v["airborne"] = false
			v["flags"] = int(v["flags"]) & ~Person.FLAG_DYING
			thrown.erase(v)
			out.append({"kind": "settle", "person": v})
	return out


func _duel(me: Dictionary, vd: Dictionary) -> void:          # FUN_004e0830
	var p: Dictionary = me["p"]
	var va = null
	for x in angels:
		if x["p"] == vd:
			va = x
	var ha := int(p["health"])
	var hv := int(vd["health"])
	if hv < ha:
		vd["health"] = hv - ha
		p["health"] = ha - hv
		if va != null:
			va["dying"] = true
	elif hv > ha:
		p["health"] = ha - hv
		vd["health"] = hv - ha
		me["dying"] = true
	else:
		p["health"] = ha - ha
		vd["health"] = hv - hv
		me["dying"] = true
		if va != null:
			va["dying"] = true
			va["kills"] = int(va["kills"]) + 1
	# 0x4e09a8..0x4e0a1a: the KNOCK. The other angel always (whoever won), 800
	# along MY facing with vz = 0x8a (a store); me too, along ITS facing, only
	# on a draw. Both through +0xc |= 0x2000|0x80000 and FUN_004e94f0 (`+=`).
	if hv == ha:
		_shove(me, 0x320, int(va["facing"]) if va != null else int(vd.get("facing", 0)))
		me["vz"] = THROW_UP
	if va != null:
		_shove(va, 0x320, int(me["facing"]))
		va["vz"] = THROW_UP
	me["kills"] = int(me["kills"]) + 1


# FUN_004e94f0(&a.vel, speed, h) with +0xc |= 0x2000 | 0x80000: an impulse ADDED
# to the stored velocity, flown by _physics (one ballistic step, then a coast).
func _shove(a: Dictionary, speed: int, h: int) -> void:
	var hh := h & 0x7ff
	a["vx"] = int(a["vx"]) + ((Phys.sin16(hh) * speed) >> 16)
	a["vy"] = int(a["vy"]) + ((Phys.cos16(hh) * speed) >> 16)
	a["impulse"] = true
	a["knocked"] = true


# Phase 2 — wander 40 turns, then choose again.
func _phase_wander(a: Dictionary, b: Dictionary) -> void:
	if bool(a["enter"]):
		a["aux"] = 0
	a["aux"] = int(a["aux"]) - 1
	if int(a["aux"]) <= 0:
		a["aux"] = (rand() & 7) + 8
		a["heading"] = rand() & 0x7ff
	b["b14"] = true
	if (rand() & 0x3f) == 1:
		a["blast"] = 3
	if bool(a["enter"]):
		a["enter"] = false
		a["wander_t"] = 0
		a["mode"] = 1
		a["timer"] = 0x28
		a["rate"] = 0x10
		a["cruise"] = 0x258
	a["timer"] = int(a["timer"]) - 1
	if int(a["timer"]) <= 0:
		_set_phase(a, 4)


# Phase 7 — leave: the body shrinks over 16 turns.
func _phase_leave(a: Dictionary, b: Dictionary) -> void:
	b["b12"] = false
	if bool(a["enter"]):
		a["enter"] = false
		a["speed"] = 0
		a["tgt_spd"] = 0
		a["mode"] = 1
		a["cruise"] = 0x1f4
		a["rate"] = 0xc
		a["timer"] = 0x10
		a["scaling"] = true
	a["scale"] = OBJ_SCALE * int(a["timer"]) / 16
	a["timer"] = int(a["timer"]) - 1
	if int(a["timer"]) == 0:
		_set_phase(a, 8)


# Phase 8 — vanish (a puff of 64 dust motes when it simply leaves).
func _phase_vanish(a: Dictionary, b: Dictionary) -> void:
	var p: Dictionary = a["p"]
	b["b12"] = false
	events.append({"kind": "sound", "id": SND_EXPLOSION, "x": -1, "y": -1})
	events.append({"kind": "vanish", "angel": a, "killed": bool(a["dying"]),
		"at": _pos(a)})
	a["gone"] = true
	angels.erase(a)
	people.remove(p)
	events.append({"kind": "angel_gone", "angel": a})


# --- FLIGHT, FUN_004ddb30 --------------------------------------------------------
func _physics(a: Dictionary) -> void:
	var p: Dictionary = a["p"]
	var tgt_alt := int(a["tgt_alt"])
	var tgt_spd := int(a["tgt_spd"])
	var rate := int(a["rate"])
	a["no_face"] = false
	var mode := int(a["mode"])
	var dive := mode == 3
	var grab := int(a["phase"]) == 6 and int(a["sub"]) == 2
	var x := int(p["px"])
	var y := int(p["py"])
	var z := int(p["pz"])
	a["mode4_turn"] = 0
	match mode:
		0:
			a["no_face"] = true
		1, 5:
			a["no_face"] = true
			# 0x4ddbc9..0x4ddc18: 0x30 while an AIRSHIP is on the angel's own
			# cell (FUN_00466630 over the copy of +0x3d), else 8. Written to
			# +0x68 after this turn's tgtSpd was captured, so it bites next turn.
			a["tgt_spd"] = 0x30 if (vehicles != null and vehicles.first_airship_at(
				(x >> 9) & 127, (y >> 9) & 127) != null) else 8
			if int(a["wander_t"]) == 0:
				if mode == 1:
					_steer_heading(a, rand() & 0x7ff)
				a["tgt_alt"] = _top(x, y) + int(a["cruise"]) + (rand() & 0x1f)
				a["wander_t"] = (rand() & 0xf) + 8
			else:
				a["wander_t"] = int(a["wander_t"]) - 1
		2, 3:
			rate = 2
			if int(a["speed"]) != 0:
				var dx := _td(int(a["wx"]), x)
				var dy := _td(int(a["wy"]), y)
				var dd := int(sqrt(float(dx * dx + dy * dy)))
				var n := maxi(1, dd / int(a["speed"]))
				rate = absi(tgt_alt - z) / n
		4:
			if bool(a["steer_heading"]) and int(a.get("sh", 0)) != int(a["heading"]):
				var d := ((int(a["heading"]) - int(a.get("sh", 0))) & 0x7ff)
				a["mode4_turn"] = 1 if d < 0x400 else -1
		7:
			a["no_face"] = true
		8:
			a["heading"] = (int(a["facing"]) + 28 * int(a["aux"])) & 0x7ff
			a["facing"] = a["heading"]
	# speed toward the target
	var sp := int(a["speed"])
	if sp < tgt_spd:
		sp = mini(tgt_spd, maxi(4, sp * 38 / 32))
	elif sp > tgt_spd:
		sp = maxi(tgt_spd, sp * 30 / 32)
	a["speed"] = sp
	if mode != 7:
		if bool(a["impulse"]):
			# 0x4dde53: FUN_004e9530 — one ballistic step, then +0xc &= ~0x2000.
			var bs := ballistic_step(a, x, y, z)
			x = bs.x
			y = bs.y
			z = bs.z
			# FUN_004e9530 tests the ground at the NEW point (0x4e9620).
			z = maxi(z, _ground(x, y))
			a["impulse"] = false
		if bool(a["knocked"]):
			var cap := 192 if mode == 8 else 80
			a["vx"] = clampi(_toward0(int(a["vx"]), 8), -cap, cap)
			a["vy"] = clampi(_toward0(int(a["vy"]), 8), -cap, cap)
			a["vz"] = 0
			if int(a["vx"]) == 0 and int(a["vy"]) == 0:
				a["knocked"] = false
			else:
				x = (x + int(a["vx"])) & 0xffff
				y = (y + int(a["vy"])) & 0xffff
		elif sp != 0:
			var h: int
			if bool(a["steer_heading"]):
				h = int(a.get("sh", 0))
			else:
				h = Phys.bearing(_td(int(a["sx"]), x), _td(int(a["sy"]), y))
			a["heading"] = h
			if not bool(a["no_face"]):
				var ft := (h + 0x400) & 0x7ff if bool(a["backwards"]) else h
				a["facing"] = step_angle(int(a["facing"]), ft, 0x70 if dive else 0x38)
			# The flight velocity is STORED (+0x49 / +0x4d / +0x4b): a knock
			# adds to it (FUN_004e93f0 is `+=`), so it must be what the engine
			# left there. vx = vy = 0, vz = max(vz, 0), then += heading * speed.
			var vx := clampi((Phys.sin16(h) * sp) >> 16, -192, 192)
			var vy := clampi((Phys.cos16(h) * sp) >> 16, -192, 192)
			var vz := clampi(maxi(int(a["vz"]), 0), -256, 256)
			a["vx"] = vx
			a["vy"] = vy
			a["vz"] = vz
			x = (x + vx) & 0xffff
			y = (y + vy) & 0xffff
			z += vz
		# altitude
		var d2 := tgt_alt - z
		var ab := absi(d2)
		if 2 * rate >= ab:
			rate = rate / 2
		if ab <= rate:
			rate = rate / 2
		z += signi(d2) * mini(ab, rate)
		var g := _ground(x, y)
		var base := g if (dive or grab) else _top(x, y)
		if z <= base + 100:
			z = z + 64 if (base + 100 - z) >= 64 else base + 100
		if z <= g:
			z = g
	p["px"] = x
	p["py"] = y
	p["pz"] = z
	var c := Vector2i((x >> 9) & 127, (y >> 9) & 127)
	if c != Vector2i(int(p["gx"]), int(p["gy"])):
		people.move_to(p, c.x, c.y)
	# --- the body: pose, pitch, bank (0x4de26a) ---
	_pose_tween(a, POSE_CRUISE if (int(a["phase"]) == 7 or int(a["phase"]) == 8 \
		or not (dive or grab)) else POSE_DIVE)
	var pt := 0
	var pr := 1
	if not bool(a["no_face"]) and not bool(a["backwards"]) and not dive and not grab \
			and sp < tgt_spd:
		var q := (tgt_spd - sp) if (tgt_spd / 3 < sp) else 100
		pt = clampi(q, 0, 100) * 455 / 100
		pr = 0x2d
	if int(a["phase"]) == 9 and int(a["sub"]) == 1:
		pt = 0x700
		pr = 0x22
	a["pitch"] = step_angle(int(a["pitch"]), pt, pr)
	var bank := 0
	if int(a["mode4_turn"]) != 0:
		bank = 0xaa * int(a["mode4_turn"])
	elif not bool(a["no_face"]) and not bool(a["backwards"]) and not dive:
		var e := ((int(a["heading"]) - int(a["facing"])) & 0x7ff)
		var sgn := 1
		if e > 0x400:
			e = 0x800 - e
			sgn = -1
		if e > 0x200:
			bank = sgn * mini(e / 3, 0x155)
	a["roll"] = step_angle(int(a["roll"]), bank & 0x7ff, 0x38)


# FUN_004de440(comp, pose, 0), once a turn from the flight physics (0x4de2ab;
# decode 4.1). a["pose"] is the anim IN PLAY (`+0x33`, the body Main draws),
# "pose_want" `+0x7a`, "tween_c" the counter `+0x7c`. The wanted pose is
# taken only when it differs from the anim in play (0x4de45e), so a dive
# called off mid-tween still runs on to the dive and only then tweens back.
# Each turn short of the end restarts a 2-step explicit morph (FUN_0040cc30)
# from the frame in play `+0x74` toward model 0x4c + c/2 (76..78): Main reads
# "tween_to" when "tween_turn" is this turn. At the end the anim is set
# (FUN_004ee700: flags rewritten, counter 0, `+0x7c` kept): "anim_turn".
func _pose_tween(a: Dictionary, pose: int) -> void:
	var anim := int(a["pose"])
	if anim != pose:
		a["pose_want"] = pose
	var want := int(a.get("pose_want", anim))
	if want == anim:
		return
	var c := int(a.get("tween_c", 0))
	var done := false
	if want == POSE_DIVE:
		if c < 5:
			c += 1
		else:
			done = true
	elif want == POSE_CRUISE:
		if c > 0:
			c -= 1
		else:
			done = true
	a["tween_c"] = c
	if done:
		a["pose"] = want
		a["anim_turn"] = turn_no
	else:
		a["tween_to"] = TWEEN_MODEL_BASE + c / 2
		a["tween_turn"] = turn_no


# FUN_004e9530(angel, &pos) with +0xc & 0x2000 — movement class 19's record
# (0x5a7b90 + 26*19): clamp vx, vy to +-80 (+0x0c) and vz to +-16 (+0x0e), add
# (x += vx, y += vy, z += vz), then vz -= 32 (+0x12, gravity). The class's
# +0x18 has bit 4, so FUN_004e9be0 is skipped. The caller clamps z to the
# ground at the new point (0x4e9611: unless +0xc & 2) and clears 0x2000.
static func ballistic_step(a: Dictionary, x: int, y: int, z: int) -> Vector3i:
	a["vx"] = clampi(int(a["vx"]), -KNOCK_VXY, KNOCK_VXY)
	a["vy"] = clampi(int(a["vy"]), -KNOCK_VXY, KNOCK_VXY)
	a["vz"] = clampi(int(a["vz"]), -KNOCK_VZ, KNOCK_VZ)
	var nx := (x + int(a["vx"])) & 0xffff
	var ny := (y + int(a["vy"])) & 0xffff
	var nz := z + int(a["vz"])
	a["vz"] = int(a["vz"]) - KNOCK_GRAVITY
	return Vector3i(nx, ny, nz)


# A fireball's landing threw this angel (FUN_00514410's second pass,
# 0x51485a..0x514935): the pass has NO subtype test, the angel carries the
# knockable +0x10 & 0x100 from the shared person init (0x4d23de), and its type
# lacks person_type[+0x2d] & 2 (0x11) — so it is knocked like anyone: +0xc |=
# 0x2000 | 0x80000, the impulse ADDED to its stored velocity, vz += 0x6e. What
# flies it is its OWN physics (FUN_004ddb30 above): the generic person physics
# FUN_004e6d00 early-outs on +0xc & 0x4000, so there is no landing, no roll and
# no get-up — it coasts, braking 8 a turn, and flies on. Never Tornado's
# thrown-person flight (docs/engine/decodes/knockback_recovery.md section 7).
func knock(p: Dictionary, vx: int, vy: int, vz: int) -> bool:
	for a in angels:
		if is_same(a["p"], p):
			a["vx"] = int(a["vx"]) + vx
			a["vy"] = int(a["vy"]) + vy
			a["vz"] = int(a["vz"]) + vz
			a["impulse"] = true
			a["knocked"] = true
			return true
	return false


# Whose position does this person's own module own? The angel flies itself, and
# its carried victim (state 40, until the throw) rides its claw: neither may be
# handed to the thrown-person flight, whose landing and settle re-seat px / py /
# pz the way a walker's are (the 3,602 'px' errors of the 2026-10-22 soak).
static func moves_itself(p: Dictionary) -> bool:
	return int(p.get("subtype", 0)) == Person.M_PERSON_ANGEL or p.has("grabbed_by")


static func _toward0(v: int, d: int) -> int:
	if absi(v) <= d:
		return 0
	return v - d if v > 0 else v + d



# =============================================================================
# THE STATUE ANGELS — level 2005's STATUE_TO_AOD (effect 91) and phases 10..17.
# docs/engine/decodes/angel_of_death.md §2.7 and angel_of_death_person_side.md
# "The statue", both DECODED 2026-11-08 instruction by instruction.
# =============================================================================

# The shaman the statue leader hunts: player (owner == 1 ? 0 : 1)'s, the dword
# at player +0x89d (0x4dc181, 0x4dad60). null when that tribe has none.
func _hunted_shaman(a: Dictionary) -> Variant:
	var tribe := 0 if int(a["p"]["owner"]) == 1 else 1
	if people == null:
		return null
	for q in people.list:
		if int(q.get("subtype", 0)) == Person.M_PERSON_MEDICINE_MAN \
				and int(q.get("owner", -1)) == tribe and not bool(q.get("dead", false)) \
				and int(q.get("health", 1)) > 0:
			return q
	return null


# The trigger cloned a STATUE_TO_AOD template (create FUN_00479840: state 0x4c,
# phase 0). `head` = {slot, px, py, angle} of the gargoyle on the effect's
# cell, or {} when there is none (the effect then lets its angel go at once).
func statue_start(owner: int, ex: int, ey: int, head: Dictionary) -> Dictionary:
	# +0x2e starts at the effect type's stagger byte [0x96eac1 + 7], which the
	# generic create copies (0x4eda23) - Main's ThingPool (audit E5, S18).
	var c0 := 0
	var pidx := -1
	var pool = people.get("pool") if people != null else null
	if pool != null:
		pidx = pool.alloc(7, STATUE_EFFECT)
		c0 = pool.last_t2e if pidx >= 0 else pool.peek_ctr(7)
	var st := {"id": _next_id, "owner": owner, "x": ex & 0xffff, "y": ey & 0xffff,
		"head": head, "phase": 0, "enter": false, "counter": c0, "e6c": 0, "e70": 0,
		"e76": 0, "e78": 0, "angel": null, "stage": 4, "pool": pidx}
	_next_id += 1
	statues.append(st)
	return st


# Faces a stage's mode-1 burst accepts (obj019's when Main gives none).
func _statue_stage_faces(stage: int) -> int:
	if statue_faces.is_valid():
		return int(statue_faces.call(stage))
	return [0, 11, 25, 60, 0][clampi(stage, 0, 4)]


# FUN_00479890, one turn of the statue effect.
func _statue_turn(st: Dictionary) -> void:
	# +0x2e: the thing loop adds one before every think. It starts at the effect
	# type's creation stagger byte (statue_start, from sim/ThingPool.gd) and
	# decides the rumble's turn, the facing wobble's parity and 2 or 3 pieces
	# a burst turn. Exact while the pool is (ThingPool.exact); 0 with no pool.
	st["counter"] = (int(st["counter"]) + 1) & 0xff
	var c := int(st["counter"])
	var head: Dictionary = st["head"]
	var a = st["angel"]
	if a != null and bool(a.get("gone", false)):
		a = null
		st["angel"] = null
	if a == null:
		var px := int(head["px"]) if not head.is_empty() else int(st["x"])
		var py := int(head["py"]) if not head.is_empty() else int(st["y"])
		var f := int(head["angle"]) if not head.is_empty() else 0
		var z := _ground(px, py) + (STATUE_LIFT if not head.is_empty() else 0)
		a = _spawn_angel(int(st["owner"]), px, py, z, (f + 0x400) & 0x7ff)   # 0x4799bf
		if a != null:
			a["phase"] = 10                                    # 0x4799fb
			a["enter"] = true
			st["angel"] = a
			events.append({"kind": "statue_angel", "angel": a, "statue": st})
		if head.is_empty():
			st["phase"] = 4
			st["enter"] = true
	if (c & 3) == 0:                                           # 0x479a37
		events.append({"kind": "sound", "id": SND_STATUE_RUMBLE, "x": st["x"], "y": st["y"]})
	var ph := int(st["phase"])
	if a != null and ph >= 1 and ph <= 3:
		if ph != 1:
			a["facing"] = 0x16 if (c & 1) != 0 else 0x7ea      # 0x479b04: absolute
		else:
			if (c & 1) == 0:
				st["e6c"] = int(st["e6c"]) + 3
			st["e6c"] = clampi(int(st["e6c"]), 0, 0xaa)
			if not head.is_empty():
				var e6c := int(st["e6c"])
				var r := rand() % e6c if e6c > 0 else 0         # `div` (unsigned)
				a["facing"] = (r - int(e6c / 2) + int(head["angle"]) + 0x400) & 0x7ff
	match ph:
		0:                                                     # 0x479b31
			st["e6c"] = 5
			st["phase"] = 1
			st["enter"] = true
		1:                                                     # 0x479b4a: the crack
			if bool(st["enter"]):
				st["enter"] = false
				st["e78"] = 0
				st["e76"] = 3                                  # 4, then --
				st["stage"] = 3                                # head +0x78: 4, then --
				events.append({"kind": "statue_stage", "statue": st, "stage": 3})
			var cap := 3 if (c & 3) == 0 else 2
			var stage := int(st["stage"])
			var n := clampi(_statue_stage_faces(stage) - int(st["e78"]), 0, cap)
			if n > 0:
				events.append({"kind": "statue_burst", "statue": st, "stage": stage,
					"skip": int(st["e78"]), "count": n})
				st["e78"] = int(st["e78"]) + 1
				return
			st["e78"] = 0
			st["e76"] = int(st["e76"]) - 1
			st["stage"] = stage - 1
			events.append({"kind": "statue_stage", "statue": st, "stage": stage - 1})
			if int(st["e76"]) <= 0:
				st["phase"] = 2
				st["enter"] = true
		2:                                                     # 0x479bea
			if bool(st["enter"]):
				st["enter"] = false
				st["e70"] = 1
			st["e70"] = int(st["e70"]) - 1
			if int(st["e70"]) <= 0:
				st["phase"] = 3
				st["enter"] = true
		3:                                                     # 0x479c28
			if bool(st["enter"]):
				st["enter"] = false
				st["e70"] = 24
				if a != null:
					a["sub"] = 4                               # +0xa8 = 4, no sub-enter flag
				events.append({"kind": "sound", "id": SND_EXPLOSION, "x": st["x"], "y": st["y"]})
			st["e70"] = int(st["e70"]) - 1
			if int(st["e70"]) <= 0:
				st["phase"] = 4
				st["enter"] = true
		4:                                                     # 0x479c7d
			if a != null:
				a["sub"] = 2
			events.append({"kind": "statue_release", "statue": st})   # head +0x7c = 1
			statues.erase(st)
			var pool = people.get("pool") if people != null else null
			if pool != null:
				pool.kill(int(st.get("pool", -1)))


# Phase 11, the held angel wakes (0x4dccbe).
func _phase_wake(a: Dictionary) -> void:
	var p: Dictionary = a["p"]
	if bool(a["enter"]):
		a["enter"] = false
		var z := _ground(int(p["px"]), int(p["py"])) + STATUE_LIFT
		p["pz"] = z
		a["tgt_alt"] = z
		a["sub"] = 5
		a["mode"] = 7
		a["tgt_spd"] = 0
		# FUN_004de440(comp, 0x45, 1): the cruise pose at once; then
		# FUN_0040cc30(comp, 0x4a, 0x4a, 1) with +0x36 |= 4 holds the body on
		# model 74 (obj112).
		a["pose"] = POSE_CRUISE
		a["pose_want"] = POSE_CRUISE
		a["tween_c"] = 0
		a["held"] = true
		events.append({"kind": "statue_hold", "angel": a})
	match int(a["sub"]):
		4:                                                     # 0x4dcdec
			a["sub"] = 3
			a["held"] = false
			events.append({"kind": "statue_wake", "angel": a})   # FUN_004ee700(comp, 4, 0x45)
			p["pz"] = int(p["pz"]) + 0x40
			a["rate"] = 0x20
		3:                                                     # 0x4dcdbb
			a["rate"] = maxi(int(a["rate"]) >> 2, 4)
			p["pz"] = int(p["pz"]) + int(a["rate"])
		2:                                                     # 0x4dcdaa
			_set_sub(a, 1)
		1:                                                     # 0x4dcd4d
			if bool(a["sub_enter"]):
				a["sub_enter"] = false
				a["wander_t"] = 0
				a["mode"] = 1
				a["timer"] = 0x12
				a["rate"] = 4
				a["cruise"] = 0x258
			a["timer"] = int(a["timer"]) - 1
			if int(a["timer"]) <= 0:
				_set_phase(a, 12)


# The first own angel with role r on the live list (newest first, as the
# angels array is kept for clones: _clone inserts at the front).
func _own_role(a: Dictionary, r: int) -> Variant:
	for q in angels:
		if int(q["p"]["owner"]) == int(a["p"]["owner"]) and int(q["role"]) == r \
				and not bool(q.get("gone", false)):
			return q
	return null


# Phase 12, the split (0x4dce7d): sub-phases table 0x4dd6dc.
func _phase_split(a: Dictionary) -> void:
	if bool(a["enter"]):
		a["enter"] = false
		a["wander_t"] = 0
		a["mode"] = 1
		a["role"] = 1                                          # 0x4dce92: the LEADER
		a["sub"] = 0
		a["sub_enter"] = true
		a["timer"] = 10
		a["rate"] = 4
		a["cruise"] = 0x258
	var s := int(a["sub"])
	match s:
		0, 3:                                                  # 0x4dcee5
			if bool(a["sub_enter"]):
				a["timer"] = 0x10
				a["sub_enter"] = false
			a["timer"] = int(a["timer"]) - 1
			if int(a["timer"]) <= 0:
				_set_sub(a, 1 if s == 0 else 4)
		1:                                                     # 0x4dcf26
			if bool(a["sub_enter"]):
				a["sub_enter"] = false
				a["timer"] = 8
				_clone(a, 2)
				_clone(a, 3)
			a["timer"] = int(a["timer"]) - 1
			if int(a["timer"]) <= 0:
				_set_sub(a, 2)
		2, 5:                                                  # 0x4dcf75
			if bool(a["sub_enter"]):
				a["timer"] = 8
				a["sub_enter"] = false
			for i in range(2):
				var c = _own_role(a, (2 if s == 2 else 4) + i)
				if c != null:
					var cp: Dictionary = c["p"]
					var h := (int(c["facing"]) + (0x200 if i == 1 else -0x200)) & 0x7ff
					var m := Phys.move(int(cp["px"]), int(cp["py"]), h, CLONE_PUSH)
					cp["px"] = m.x
					cp["py"] = m.y
					var cc := Vector2i((m.x >> 9) & 127, (m.y >> 9) & 127)
					if cc != Vector2i(int(cp["gx"]), int(cp["gy"])):
						people.move_to(cp, cc.x, cc.y)
			a["timer"] = int(a["timer"]) - 1
			if int(a["timer"]) <= 0:
				_set_sub(a, 3 if s == 2 else 6)
		4:                                                     # 0x4dd065
			if bool(a["sub_enter"]):
				a["sub_enter"] = false
				a["timer"] = 8
				var c2 = _own_role(a, 2)
				if c2 != null:
					_clone(c2, 4)
				var c3 = _own_role(a, 3)
				if c3 != null:
					_clone(c3, 5)
			a["timer"] = int(a["timer"]) - 1
			if int(a["timer"]) <= 0:
				_set_sub(a, 5)
		6:                                                     # 0x4dd130
			if bool(a["sub_enter"]):
				a["timer"] = 0x10
				a["sub_enter"] = false
			a["timer"] = int(a["timer"]) - 1
			if int(a["timer"]) == 8:
				for k in range(4):
					var q = _own_role(a, 2 + k)
					if q != null:
						_set_phase(q, 17)
			elif int(a["timer"]) <= 0:
				_steer_heading(a, (int(a["facing"]) + 0x200) & 0x7ff)
				_set_phase(a, 4)


# Phase 17, a clone's release (0x4dd2c5): wait role * 16, a random heading,
# then hunt.
func _phase_release(a: Dictionary) -> void:
	if bool(a["enter"]):
		a["enter"] = false
		a["timer"] = int(a["role"]) << 4
	a["timer"] = int(a["timer"]) - 1
	if int(a["timer"]) <= 0:
		_steer_heading(a, rand() & 0x7ff)
		_set_phase(a, 4)


# FUN_004dd700(src, role): a new angel at src's point, every field copied from
# src (FUN_004ede10: the thing's own links, id, state, turn phase and position
# kept), phase 13 with ENTER, no body (+0x89 = 0: its first think makes one),
# +0x7c = role, and one think at once. The new thing goes to the HEAD of the
# live list, so it thinks before older angels from the next turn on.
# The second FUN_004ede10 copy (0x4dd784), the clone's fresh body record over
# the SOURCE's body, is a render record here: Main.copy_body_record on the
# `angel_new` event's `clone_of`.
func _clone(src: Dictionary, role: int) -> void:
	var sp: Dictionary = src["p"]
	var p: Dictionary = people.spawn(Person.M_PERSON_ANGEL, int(sp["owner"]),
		int(sp["gx"]), int(sp["gy"]))
	p["px"] = int(sp["px"])
	p["py"] = int(sp["py"])
	p["pz"] = int(sp["pz"])
	p["flags"] = int(p["flags"]) | Person.FLAG_DYING
	p["health"] = int(sp.get("health", STATUE_HEALTH))
	var c: Dictionary = src.duplicate()
	if c.get("cam", null) is Array:
		c["cam"] = (c["cam"] as Array).duplicate()
	c["id"] = _next_id
	_next_id += 1
	c["p"] = p
	c["counter"] = 0
	c["phase"] = 13
	c["enter"] = true
	c["role"] = role
	c["gone"] = false
	angels.insert(0, c)
	events.append({"kind": "sound", "id": SND_ANGEL_APPEAR, "x": p["px"], "y": p["py"]})
	events.append({"kind": "angel_new", "angel": c, "clone_of": src})
	_think(c)
