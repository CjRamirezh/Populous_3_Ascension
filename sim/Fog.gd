extends RefCounted
#
# Fog of war, the parts that need the engine's trig tables (World holds the
# state and `reveal`). docs/engine/decodes/visibility.md §3.

const PopWorld = preload("res://sim/World.gd")
const Phys = preload("res://sim/EnginePhysics.gd")
const LevelObjects = preload("res://sim/LevelObjects.gd")

# FUN_004e69c0(thing): from the thing's position (+0x3d/+0x3f, 512 units a
# cell, 16-bit torus) step
#   dx = (sin[f] << 9) >> 16,  dy = (cos[f] << 9) >> 16        f = facing & 0x7ff
# and test the cell under each of FIVE points, 0..4 steps out; true at the first
# UNEXPLORED one. Held case for case to gamedata/oracle/fog_lookahead.json.
static func lookahead(w, px: int, py: int, facing: int) -> bool:
	var f := facing & 0x7ff
	var dx := Phys.s16((Phys.sin16(f) << 9) >> 16)
	var dy := Phys.s16((Phys.cos16(f) << 9) >> 16)
	var x := px
	var y := py
	for i in range(5):
		var cell := ((((y & 0xffff) >> 9) & 127) << 7) | (((x & 0xffff) >> 9) & 127)
		if w.explored[cell] == 0:
			return true
		x += dx
		y += dy
	return false


# A local person (or vehicle driver, angel, convert) has just entered a new
# cell: the engine reveals r = 5 round him when the look-ahead finds an
# unexplored cell ahead. `facing` is the engine's 0..2047 bearing. No-op with
# fog off. Returns the number of newly explored cells.
static func on_step(w, gx: int, gy: int, px: int, py: int, facing: int) -> int:
	if not w.fog_on:
		return 0
	if not lookahead(w, px, py, facing):
		return 0
	return w.reveal(2, gx, gy)


# Armageddon's first raise reveals (mode 3 per cell) EVERY cell of its 24x24
# window, whoever cast it — `Armageddon.raise_step` (0x477ef8; armageddon.md 14,
# oracle c2_arma_reveal). The 11-cell disc gates only the burn.
# The `[0x89c666] & 2` override that forces fog off is the PLANET SELECT's bit
# (engine/decodes/visibility.md section 1, formats/save-game.md section 5): set
# only when the "level" being entered is LEVLSPC2's byte 0x308 = 54 - which has
# no level file and builds no world - or save slot 99 (that screen's state) is
# restored. Every playable level has it clear, and our planet select runs no
# sim world, so nothing here sets it. Writers enumerated register-aware
# (tools/popwrites.py, 2026-10-22): SET only at 0x426f0b, 0x484a40, 0x48597e.


# Does this level object reveal its 3x3 x r5 at load? REVEAL_FOG_AREA (effect
# 81, state 0x42: its first think) and the portal (scenery 14, at creation) do —
# unless a TRIGGER holds the record as a dormant template, in which case it
# reveals only on the turn the trigger clones it. `worship` (or null) answers
# is_template(slot).
static func reveals_at_load(o: Dictionary, worship) -> bool:
	var cat := int(o["cat"])
	var ty := int(o["type"])
	if not ((cat == LevelObjects.CAT_EFFECT and ty == LevelObjects.EFFECT_REVEAL_FOG_AREA)
			or (cat == LevelObjects.CAT_SCENERY and ty == 14)):
		return false
	return worship == null or not worship.is_template(int(o.get("slot", -1)))
