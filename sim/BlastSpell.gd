extends RefCounted
#
# Blast — the SIM half of the shaman's cheapest spell.
#
# Grid-space arithmetic only, so the headless tests can pin it (same split as
# ReincarnationSite.gd). The orchestration — mana, facing, the flash, who is
# standing where — lives in Main.gd.
#
# The numbers come from gamedata/constants.json (levels/constant.dat, the
# engine's own balance file): SPELL_BLAST 10000 mana, SP_W_RANGE_BLAST 3072
# units = 6.0 cells, SW_BLAST_DAMAGE 100, SP_1_OFF_MAX_BLAST 4 charges.
# Main reads those live; the defaults here are the same file's values.
#
# The original does NOT deform terrain — Blast throws people and damages
# things. The old placeholder's crater was an invention and is gone.

const PopWorld = preload("res://sim/World.gd")

# One Populous cell is 512 engine units (same constant as ReincarnationSite).
const UNITS_PER_CELL := 512

# LEGACY ESTIMATE, no runtime consumer (only `test_blast_spell` calls
# `in_knock_radius`): the throw is now decoded and lives in sim/Shockwave.gd
# (effect 78, the ring walk r = 2 -> 4 -> 5 cells). This was the placeholder
# before that decode: how close to the impact a person must stand to be thrown,
# ~1.5 cells, a visual read of the original
# (people adjacent to the impact fly, people two cells out flinch at most).
const KNOCK_RADIUS_CELLS := 1.5
# The throw distance in cells: 2 if the landing cell is walkable, falling back
# to 1, else staying put. A grid step, not the original's ballistic arc —
# S_ANIM_*_PUSHED/FLY exist for the day the arc is done properly.
const KNOCK_CELLS := 2


# A FLAT cell-distance range test, kept for callers that have no caster (the
# tests' fixed geometry). The game's own casts go through Main._in_cast_range
# -> sim/SpellRange.gd, which is the engine's test: the base scaled by the
# caster's altitude band (80%..150%) and measured in world units — held to
# FUN_004c2e30 / FUN_004503f0 by test_engine_oracle.
static func in_range(sx: int, sy: int, tx: int, ty: int,
		range_units: int) -> bool:
	return PopWorld.torus_dist(sx, sy, tx, ty) * float(UNITS_PER_CELL) \
			<= float(range_units)


# Is a person standing at (ux, uy) close enough to the impact to be thrown?
static func in_knock_radius(ux: int, uy: int, cx: int, cy: int) -> bool:
	return PopWorld.torus_dist(ux, uy, cx, cy) <= KNOCK_RADIUS_CELLS


# The grid step AWAY from the impact: the sign of the wrapped delta on each
# axis. A person standing exactly on the impact cell is thrown +x — an
# arbitrary but deterministic choice (--blast screenshots must repeat).
static func knock_dir(ux: int, uy: int, cx: int, cy: int) -> Vector2i:
	var dx := signi(PopWorld.wrap_delta(cx, ux))
	var dy := signi(PopWorld.wrap_delta(cy, uy))
	if dx == 0 and dy == 0:
		dx = 1
	return Vector2i(dx, dy)


# Where a thrown person lands: KNOCK_CELLS away from the impact along the
# knock direction, falling back to 1 cell, staying put if both land in water.
# Land-only, wrapped — the sea never catches a thrown brave (no drowning
# system exists to receive one).
static func knock_dest(w: PopWorld, ux: int, uy: int,
		cx: int, cy: int) -> Vector2i:
	var dir := knock_dir(ux, uy, cx, cy)
	for dist in range(KNOCK_CELLS, 0, -1):
		var nx := PopWorld.wrapc(ux + dir.x * dist)
		var ny := PopWorld.wrapc(uy + dir.y * dist)
		if w.is_land(nx, ny):
			return Vector2i(nx, ny)
	return Vector2i(ux, uy)
