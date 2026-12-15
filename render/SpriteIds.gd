extends RefCounted
#
# Logical sprite id -> atlas index, and the TRIBE lookup.
#
# The indirection layer required by the enhancement rules: game code refers to
# BRAVE_IDLE, never to raw atlas index 180. Dropping in a higher-resolution or
# replacement sprite set means editing this table and the manifest, not the
# gameplay code.
#
# The still-image ids below are DECODED (docs/formats/unit-anim.md, "The person
# draw chain"): bank 6 (BRAVE_STAND) frame 0 per direction. Animated units go
# through the VSTART/VFRA/VELE chain instead.

# The blue brave's stand body sprite per direction 0..7. Directions 5..7 reuse
# 3..1 and are drawn MIRRORED (animations.json "flip") — these ids alone are
# the unflipped art.
const BRAVE_IDLE_ROTATIONS := [188, 189, 190, 191, 192, 191, 190, 189]

# Single default frame (the stand facing the viewer).
const BRAVE_IDLE := 188

# The blue shaman standing: bank 53 (SHAMEN_STAND) direction 0 frame 0. A
# shaman ON THE MAP uses SHAMAN_STAND_BANK + tribe. (2412 was the cut early
# shaman, bank 26.)
const SHAMAN_IDLE := 6879

# --- Tribes ------------------------------------------------------------------
# owner 0 = blue, 1 = red, 2 = yellow, 3 = green. The same order the building
# model families use (Main._tribe_model), Bullfrog's own smoke.txt, and — the
# reason it is not a guess — the palette itself: the four tribe colours are
# four 8-entry ramps in the fixed upper half of every pal0-*.dat, and the
# sprites measure into them. docs/formats/tribe-colours.md.
const TRIBES := 4
const TRIBE_BLUE := 0
const TRIBE_RED := 1
const TRIBE_YELLOW := 2
const TRIBE_GREEN := 3
const TRIBE_NAMES := ["blue", "red", "yellow", "green"]

# Units whose whole sprite differs per tribe occupy GROUPS OF FOUR consecutive
# animation banks, base + tribe. The shaman is one such family; the engine adds
# `tribe * 8` to the VSTART record for thing type 7 (D3DPopTB.exe @0x450ea4),
# and 8 records is one bank.
const SHAMAN_STAND_BANK := 53      # S_ANIM_SHAMEN_STAND
const SHAMAN_RUN_BANK := 77        # S_ANIM_SHAMEN_RUN
# S_ANIM_SHAMEN_LEVITATE — the reincarnation-site cast (12 frames, one per
# turn of the 12-turn cast; docs/formats/reincarnation-site.md). Same
# four-bank tribe family layout as stand/run: banks 65-68.
const SHAMAN_LEVITATE_BANK := 65
# The spell-cast pose. NOT a guess: the engine's own anim table
# (gamedata/animations.json, from the VSTART decode) maps anim 109
# S_ANIM_FSHAMEN_CAST to bank 65 — the SAME bank the levitate uses. One art,
# two engine names; pinned in test_blast_spell.
const SHAMAN_CAST_BANK := SHAMAN_LEVITATE_BANK

# Shared-body people (braves, warriors, spies, preachers, fire warriors) are one
# body set plus a clothing patch: VELE layer class 1, id = 2 * tribe. The blue
# tribe has no patch element at all — the bare body already wears blue.
const TRIBE_LAYER_CLASS := 1


static func clamp_tribe(owner: int) -> int:
	# Neutral things carry owner 255 (the Vault, wildlife). Anything outside
	# 0..3 is drawn in the blue tribe's art rather than off the end of a family.
	return owner if owner >= 0 and owner < TRIBES else TRIBE_BLUE


# The animation bank for a per-tribe unit family: base + tribe.
static func tribe_bank(base_bank: int, owner: int) -> int:
	return base_bank + clamp_tribe(owner)


# The {layer_class: layer_id} selection that dresses a shared body in a tribe's
# colours: the element loops draw class 1 iff `layer_id >> 1 == tribe`
# (0x45f4a0 / 0x45f9d0), so blue selects id 0 — three small elements of its
# own (unit-anim.md "The person draw chain" 5) — and red/yellow/green 2/4/6.
static func tribe_layers(owner: int) -> Dictionary:
	return {TRIBE_LAYER_CLASS: 2 * clamp_tribe(owner)}
