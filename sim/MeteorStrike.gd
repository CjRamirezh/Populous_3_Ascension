extends RefCounted
#
# METEOR — a custom spell of the ASCENSION edition (OURS, not a decode).
#
# CLAUDE.md rule 5: a new spell changes what the simulation computes, so it is
# an Ascension RULE. Main only casts it when `rules() == "ascension"`
# (Main.cast_meteor_at); nothing on a Faithful path ever reaches this file.
# Rule 7 (decode first) does not apply to an invented feature: every number
# below is OUR design constant, chosen for drama and balance, and named so.
#
# The spell is built out of the game's own machinery so it plays like a native
# one:
#   * the ground: a crater with a raised rim, written through World.set_alt
#     like every land spell (Spells._write), so chunk rebuilds, the buildings'
#     own ground check and the people on the cells all react as they do to a
#     Volcano;
#   * the burn byte: the crater floor is set molten (the fire half of
#     cell+0xA, 0xc8..0xff, which the terrain draws as lava through cliff0) and
#     the rim charred (0x80..0x9a), then cooled 8 a turn exactly as a fire
#     agent's COOLING phase does (Spells._fire_cool) and handed to the
#     damaged-map-element registry (World.scorch), which heals the scar;
#   * killing: the engine's own area notification with the kill bit
#     (`notify`, flags 3, the fire agent's route) on every molten cell, at the
#     impact and every KILL_EVERY turns while it burns — so people, buildings
#     and trees there are judged by People/Buildings/SceneryFire exactly as
#     under lava;
#   * the blast: one Blast shockwave (sim/Shockwave.gd) re-parameterised
#     bigger — the knock, the 50-per-visit damage, the friend rules, the stun
#     and the building accumulator are all the decoded ones;
#   * fires: flame things (the Firestorm flame Main already draws) scattered
#     over the blasted ring, plus burning buildings and trees in IGNITE_R.
#
# Like sim/Spells.gd this is grid-space arithmetic on PopWorld only (rule 1)
# and it advances once per GAME TURN (Main._sim_turn — rule 4). It has its OWN random generator (the engine's
# LCG formula, seeded per cast) so a meteor never draws from the game RNG: its
# outcome is a pure function of (world, cell, owner, cast serial).
#
# What it returns per turn, drained by Main (same vocabulary as Spells.gd):
#   regions   Vector3i(cx, cy, r) whose altitude moved (for _mark_dirty)
#   fx        {"kind": "meteor_cast"|"meteor_impact", "id", "cx", "cy"}
#             {"kind": "meteor_flame", "fx", "fy", "life"}   a flame thing
#             {"kind": "sfx", "event"}                        a sound event
#   notices   {"kind": "notify", "flags": 3, "cx", "cy", "r": 0, "owner"}
#             {"kind": "meteor_shock", "x", "y", "owner", + shockwave params}
#             {"kind": "meteor_shatter", "cx", "cy", "r", "owner"}
#             {"kind": "meteor_ignite", "cells": [Vector2i], "owner"}
#   shake_amp the camera shake request (sim/CamShake.gd units)

const PopWorld = preload("res://sim/World.gd")

const UNITS_PER_CELL := 512

# --- OUR DESIGN CONSTANTS -----------------------------------------------------
# Timing (game turns, 12 a second).
const FALL_TURNS := 30          # cast -> impact: 2.5 s of the sky darkening
const BURN_TURNS := 144         # the crater stays molten (and lethal) 12 s
const COOL_TURNS := 16          # then cools 8 a turn, as a fire agent does
const KILL_EVERY := 4           # the molten floor re-notifies every 4 turns (a third of a second)
# Shape (position units: 512 = one cell; distances are measured the engine's
# way, Spells.dist_units).
const CRATER_R := 4 * UNITS_PER_CELL       # the bowl: 4 cells
const RIM_OUTER := 7 * UNITS_PER_CELL      # the rim falls away to nothing by 7
const CRATER_DEPTH := 360                  # altitude units at the centre (1024 = full)
const RIM_HEIGHT := 150                    # at the lip
const RIM_INNER := CRATER_R * 5 / 8        # the rim's inner slope starts here
const ROUGH := 24                          # +-12 of rubble on every written cell
const FLOOR_MIN := 4                       # a land cell stays land (lava, not sea)
# Burn byte (cell+0xA's fire half).
const BURN_CENTRE := 0xff
const BURN_LIP := 0xcc                     # still > 0xc4: the whole bowl glows
const BURN_RING := 0x9a                    # charred, below the 0x9f kill line
const BURN_RING_EDGE := 0x84
const BURN_RING_R := CRATER_R + 3 * UNITS_PER_CELL / 2   # the charred ring ends 1.5 cells past the lip
const KILL_MIN := 0x9f                     # Spells.FIRE_KILL_MIN: lethal above this
const COOL_STEP := 8                       # Spells.FIRE_DEATH_COOL
# Damage.
const KILL_R := 3 * UNITS_PER_CELL         # instant kill bit on these cells
const SHATTER_R := 4                       # cells: buildings here are smashed
const IGNITE_R := 7 * UNITS_PER_CELL       # buildings/trees set alight inside
const IGNITE_CHANCE := 3                   # ...each cell with odds 3 in 4
# The shockwave (sim/Shockwave.gd's fields; Blast's are life 3, r 2, step 2,
# rmax 5, R 0x500, up 0x62, lateral 0x8c).
const SHOCK_LIFE := 4
const SHOCK_R0 := 2
const SHOCK_STEP := 2
const SHOCK_RMAX := 8
const SHOCK_REACH := 8 * UNITS_PER_CELL
const SHOCK_UP := 0x120
const SHOCK_LATERAL := 0x1c0
# Fires left burning.
const FLAMES := 10
const FLAME_EVERY := 2                     # one new flame every 2 turns after impact
const FLAME_LIFE := 110
const FLAME_LIFE_JITTER := 80
# Camera shake (CamShake units; Earthquake peaks at 256).
const RUMBLE_TURNS := 12                   # the last 12 turns of the fall rumble
const RUMBLE_AMP := 72
const IMPACT_SHAKE := 520
const SHAKE_TURNS := 22
# Sound events (the original's own bank).
const SND_CAST := 175           # SND_VOLC_START: the deep rumble as the sky turns
const SND_WHOOSH := 0xb3        # the Firestorm meteor's fall
const SND_IMPACT := 178         # Blast's explosion
const SND_QUAKE := 173          # Earthquake's rumble under it
const SND_FLAME := 0xb6         # a flame catching
# Cast rules (Main.cast_meteor_at).
const COST := 600000            # mana units of 1,000,000 (Firestorm 400k, Volcano 800k)
const RANGE_UNITS := 5120       # 10 cells, Land Bridge's reach
const INCANT_SPELL_ID := 16     # the Volcano's incantation

var active: Array = []
var fx: Array = []
var notices: Array = []
var shake_amp := 0
var _touched := {}
var _serial := 0


func is_busy() -> bool:
	return not active.is_empty()


# THE ENTRY POINT. Start a meteor falling on cell (gx, gy) for tribe `owner`.
# Pure sim: no edition check here (Main.cast_meteor_at owns the rules gate,
# shaman and range). Returns the record.
func cast(w, owner: int, gx: int, gy: int) -> Dictionary:
	_serial += 1
	var e := {"id": _serial, "cx": PopWorld.wrapc(gx), "cy": PopWorld.wrapc(gy),
		"owner": owner, "turn": 0, "phase": "fall", "done": false,
		"seed": (0x6d657465 ^ (PopWorld.wrapc(gx) * 131 + PopWorld.wrapc(gy) * 977
			+ (owner + 1) * 7919 + _serial * 104729)) & 0xffffffff,
		"flames": 0, "cool": 0}
	active.append(e)
	fx.append({"kind": "meteor_cast", "id": _serial, "cx": e.cx, "cy": e.cy})
	fx.append({"kind": "sfx", "event": SND_CAST})
	return e


# The engine's LCG step (Spells.rand), on the meteor's own seed.
static func _rand(e: Dictionary) -> int:
	var v: int = (int(e["seed"]) * 0x24a1 + 0x24df) & 0xffffffff
	var s: int = ((v >> 13) | ((v << 19) & 0xffffffff)) & 0xffffffff
	e["seed"] = s
	return s


static func dist_units(dx: int, dy: int) -> int:
	var ux := dx * UNITS_PER_CELL
	var uy := dy * UNITS_PER_CELL
	return int(sqrt(float(ux * ux + uy * uy)))


# Altitude change at distance d (units) — the crater profile, no rubble. A
# parabolic bowl inside CRATER_R, a rim that climbs over its inner 3/8 to
# RIM_HEIGHT at the lip and falls away quadratically to 0 at RIM_OUTER.
static func profile(d: int) -> int:
	var dz := 0
	if d < CRATER_R:
		dz -= CRATER_DEPTH * (CRATER_R * CRATER_R - d * d) / (CRATER_R * CRATER_R)
		if d > RIM_INNER:
			dz += RIM_HEIGHT * (d - RIM_INNER) / (CRATER_R - RIM_INNER)
	elif d < RIM_OUTER:
		var k := RIM_OUTER - d
		dz += RIM_HEIGHT * k * k / ((RIM_OUTER - CRATER_R) * (RIM_OUTER - CRATER_R))
	return dz


# The burn byte the impact leaves at distance d (0 = untouched).
static func burn_at(d: int) -> int:
	if d < CRATER_R:
		return BURN_CENTRE - (BURN_CENTRE - BURN_LIP) * d / CRATER_R
	if d < BURN_RING_R:
		return BURN_RING - (BURN_RING - BURN_RING_EDGE) * (d - CRATER_R) / (BURN_RING_R - CRATER_R)
	return 0


static func reach_cells() -> int:
	return (RIM_OUTER + UNITS_PER_CELL - 1) / UNITS_PER_CELL


# One GAME TURN of every live meteor. Returns the dirty regions.
func turn(w) -> Array:
	_touched.clear()
	fx.clear()
	notices.clear()
	shake_amp = 0
	for e in active:
		_step(w, e)
	active = active.filter(func(e): return not bool(e.done))
	# Every written cell is within reach of its meteor's centre (the value
	# _touched holds), so one region per centre covers them and never spans
	# the torus seam.
	var by_c := {}
	for c in _touched.keys():
		by_c[_touched[c]] = true
	var out: Array = []
	for key in by_c.keys():
		out.append(Vector3i(key.x, key.y, reach_cells() + 1))
	return out


func _shake(a: int) -> void:
	if a > shake_amp:
		shake_amp = a


func _step(w, e: Dictionary) -> void:
	e["turn"] = int(e.turn) + 1
	var t: int = e.turn
	var phase := String(e.phase)
	if phase == "fall":
		if t == FALL_TURNS - RUMBLE_TURNS:
			fx.append({"kind": "sfx", "event": SND_WHOOSH})
		if t > FALL_TURNS - RUMBLE_TURNS:
			_shake(RUMBLE_AMP * (t - (FALL_TURNS - RUMBLE_TURNS)) / RUMBLE_TURNS)
		if t >= FALL_TURNS:
			_impact(w, e)
			_shake(IMPACT_SHAKE)
			e["phase"] = "burn"
		return
	var since: int = t - FALL_TURNS
	if since < SHAKE_TURNS:
		_shake(IMPACT_SHAKE * (SHAKE_TURNS - since) / SHAKE_TURNS)
	if phase == "burn":
		if int(e.flames) < FLAMES and since % FLAME_EVERY == 0:
			_flame(w, e)
		if since % KILL_EVERY == 0:
			_kill_molten(w, e)
		if since >= BURN_TURNS:
			e["phase"] = "cool"
		return
	if phase == "cool":
		e["cool"] = int(e.cool) + 1
		if int(e.cool) > COOL_TURNS:
			# Hand the scar to the damaged-map-element registry, as a dying fire
			# agent does (0x513058), and the meteor is over.
			w.scorch(int(e.cx), int(e.cy), reach_cells())
			e["done"] = true
			return
		var r := reach_cells()
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				var b: int = w.get_burn(int(e.cx) + dx, int(e.cy) + dy)
				if b > 0x7f:
					w.set_burn(int(e.cx) + dx, int(e.cy) + dy, maxi(0x7f, b - COOL_STEP))


func _impact(w, e: Dictionary) -> void:
	var cx: int = e.cx
	var cy: int = e.cy
	var owner: int = e.owner
	fx.append({"kind": "meteor_impact", "id": int(e.id), "cx": cx, "cy": cy})
	fx.append({"kind": "sfx", "event": SND_IMPACT})
	fx.append({"kind": "sfx", "event": SND_QUAKE})
	var r := reach_cells()
	var ignite: Array = []
	# The ground, in one turn: the impact is instantaneous. Cells in a fixed
	# order (rows then columns) so the rubble draws are reproducible.
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			var d := dist_units(dx, dy)
			var gx := PopWorld.wrapc(cx + dx)
			var gy := PopWorld.wrapc(cy + dy)
			if d < IGNITE_R and (_rand(e) & 3) < IGNITE_CHANCE:
				ignite.append(Vector2i(gx, gy))
			if d >= RIM_OUTER:
				continue
			var a0: int = w.get_alt(gx, gy)
			var rough: int = int(_rand(e) % ROUGH) - ROUGH / 2
			if a0 <= 0:
				continue            # the sea takes no crater and grows no rim
			var a1: int = a0 + profile(d) + rough
			a1 = clampi(a1, FLOOR_MIN, PopWorld.MAX_ALT)
			w.set_alt(gx, gy, a1)
			_touched[Vector2i(gx, gy)] = Vector2i(cx, cy)
			var b := burn_at(d)
			if b > w.get_burn(gx, gy):
				w.set_burn(gx, gy, b)
	# The blast: buildings in SHATTER_R smashed, the kill bit on the core, the
	# big shockwave, and fire through IGNITE_R.
	notices.append({"kind": "meteor_shatter", "cx": cx, "cy": cy, "r": SHATTER_R,
		"owner": owner})
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			if dist_units(dx, dy) <= KILL_R:
				notices.append({"kind": "notify", "flags": 3,
					"cx": PopWorld.wrapc(cx + dx), "cy": PopWorld.wrapc(cy + dy),
					"r": 0, "owner": owner})
	notices.append({"kind": "meteor_shock",
		"x": cx * UNITS_PER_CELL + UNITS_PER_CELL / 2,
		"y": cy * UNITS_PER_CELL + UNITS_PER_CELL / 2, "owner": owner,
		"life": SHOCK_LIFE, "r": SHOCK_R0, "step": SHOCK_STEP, "rmax": SHOCK_RMAX,
		"R": SHOCK_REACH, "up": SHOCK_UP, "lateral": SHOCK_LATERAL})
	notices.append({"kind": "meteor_ignite", "cells": ignite, "owner": owner})
	_flame(w, e)


# While molten: the kill bit on every cell of the bowl still above KILL_MIN —
# the fire agent's own rule (Spells._fire_turn, `burn > 0x9f`).
func _kill_molten(w, e: Dictionary) -> void:
	var r := CRATER_R / UNITS_PER_CELL
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			var gx := PopWorld.wrapc(int(e.cx) + dx)
			var gy := PopWorld.wrapc(int(e.cy) + dy)
			if w.get_burn(gx, gy) > KILL_MIN:
				notices.append({"kind": "notify", "flags": 3, "cx": gx, "cy": gy,
					"r": 0, "owner": int(e.owner)})


# One flame thing on land somewhere over the blasted ring.
func _flame(w, e: Dictionary) -> void:
	e["flames"] = int(e.flames) + 1
	for _try in range(4):
		var ang := float(_rand(e) & 0x7ff) / 2048.0 * TAU
		var rad := float(CRATER_R / 2 + int(_rand(e) % (RIM_OUTER - CRATER_R / 2))) \
			/ float(UNITS_PER_CELL)
		var fxp := float(int(e.cx)) + cos(ang) * rad
		var fyp := float(int(e.cy)) + sin(ang) * rad
		if w.is_land(PopWorld.wrapc(int(round(fxp))), PopWorld.wrapc(int(round(fyp)))):
			fx.append({"kind": "meteor_flame", "fx": fxp, "fy": fyp,
				"life": FLAME_LIFE + int(_rand(e) % FLAME_LIFE_JITTER)})
			fx.append({"kind": "sfx", "event": SND_FLAME})
			return
