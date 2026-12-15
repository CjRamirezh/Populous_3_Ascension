extends RefCounted
#
# THE SWARM'S INSECT MARKS — their geometry, in SCREEN pixels, the way the
# engine's display command 0x11 draws them (docs/formats/leftover-files.md
# "The Swarm insect", decoded 2026-10-22 from D3DPopTB.exe 0x46ae12 /
# popTB.exe 0x46ce29). render/SwarmMarks3D.gd draws them (one MultiMesh,
# depth-tested against the terrain); this file is the definition it and the
# tests share.
#
# Each insect is SIX marks (its own point and the five offset points
# `+0x76..+0x88` added to its x and y), each projected and drawn with its
# top-left at the projected point - (5, 10) pixels of the engine's 640x480
# frame:
#   * popTB (default, faithful): a 2x2 pixel block of the insect's colour;
#   * D3D (`--gfx insects=moth`): one right TRIANGLE (x-5,y-10) (x+2,y-10)
#     (x-5,y-3) carrying `insect.png`'s 14-texel moth (UV (0,0) (0.4375,0)
#     (0,0.4375)), alpha-tested at 127, in the same colour.
# The offsets and sizes are in 640x480 design pixels and scale with the window
# height (`k = height / 480`), as every other screen-pixel mark here does.

const MOTH_PATH := "res://gamedata/misc/d3d/insect.png"
const DESIGN_H := 480.0
const ANCHOR := Vector2(5.0, 10.0)        # the display command's (x - 5, y - 10)
const BLOCK := 2.0                        # popTB's block, pixels
const MOTH := 7.0                         # D3D's triangle legs, pixels

# The six world-space offsets (engine units) of one insect's marks: its own
# point, then each of the five offset pairs +0x76..+0x88 added to the ORIGINAL x
# and y (never cumulative), z unchanged.
static func offsets(bug: Dictionary) -> Array:
	var out: Array = [Vector2i.ZERO]
	var offs: Array = bug["offs"]
	for j in range(5):
		out.append(Vector2i(int(offs[2 * j]), int(offs[2 * j + 1])))
	return out


# The exact rectangle of one popTB mark (tests pin it): top-left at the point
# minus (5, 10) design px, `BLOCK` design px square.
static func block_rect(p: Vector2, k: float) -> Rect2:
	return Rect2(p - ANCHOR * k, Vector2(BLOCK, BLOCK) * k)


# The D3D triangle: (x-5, y-10), (x+2, y-10), (x-5, y-3).
static func moth_tri(p: Vector2, k: float) -> PackedVector2Array:
	var o := p - ANCHOR * k
	return PackedVector2Array([o, o + Vector2(MOTH * k, 0.0), o + Vector2(0.0, MOTH * k)])
