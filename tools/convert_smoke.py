#!/usr/bin/env python3
"""Chimney smoke: data/smoke.txt + the tables that place and gate it.

    tools/convert_smoke.py <path-to-extracted-game> [gamedata-dir]

Writes gamedata/smoke/smoke.json. Nothing here is hand-edited (CLAUDE.md rule
3); rerun this script if it drifts. Full write-up in
docs/formats/building-smoke.md.

WHAT MAKES A HUT SMOKE (D3DPopTB.exe, decoded 2026-08-04)
---------------------------------------------------------
`FUN_0040c4e0 @0x40c4e0` is the whole trigger, and it is OCCUPANCY, not
existence:

    0x40c4ef  compare thing[+0x2f] with [0x89c6f0]   owner == the local tribe, else out
    0x40c50a  [0x5a7228 + 0x4c*sub + 0x49] & 0x10        the chimney bit
    0x40c51b  ebx = [0x5a7228 + 0x4c*sub + 0x20]         capacity
    0x40c521  esi = (signed) [thing+0xA6]                occupants
    0x40c599  if occupants == 0 -> no smoke at all
    0x40c5a1  if capacity > occupants -> subtype 0x4b, else subtype 0x4a

So an EMPTY hut has no plume, a FULL one gets 0x4a and a partly-occupied one
0x4b — and the same comparison run against the LIVE effect each pass
(0x40c556..0x40c577) destroys a plume whose hut no longer matches. The
occupant byte is real: a decrement of the byte at +0xa6 at 0x407511 is someone leaving.

The two subtypes are dressed at `0x50c150`, both on anim 0x28 (16 frames,
`0x5a6af8 + 11*40` = `01 10 00 04 01 00 00 0f 01 04 00`):

    0x4a  sprite base 0x531 = 1329, lifetime 0xffff — a permanent, looping
          smoke COLUMN.  Its per-turn handler (0x50c260) also drops a
          short-lived 0x4b puff at its own position on ~1 turn in 128.
    0x4b  sprite base 0x569 = 1385, lifetime 0x10 = 16 turns — ONE puff that
          grows and drifts away, then goes dormant (flag +0x35 bit 0x10) and
          restarts on a 3-in-16 roll per turn.

WHERE THE PLUME SITS
--------------------
Three tables compose, and only the last one is smoke.txt:

  1. `objects/OBJS0-*.DAT` +44..47 — four bytes per shape, one per
     orientation, indexing...
  2. `objects/SHAPES.DAT` — 48-byte records: +0/+1 the model's footprint in
     CELLS, +2/+3 an origin in 256-unit steps, and thirteen (x, y, z) attach
     points from +8 in 3-byte triples. The building table's +0x33 picks the
     triple: 0/1/2 for the small/medium/large hut, 0 for the drum tower.
  3. `data/smoke.txt` — a per-(model, orientation) CORRECTION added on top,
     "for non-blue buildings".

`FUN_00404540 @0x404540` composes them (the smoke.txt part is added only for
attach slots 0..2, i.e. only for chimneys):

    x = thing.x + a.x*32 - org.x*256 + smoke.x*4        [512 units per cell]
    z = thing.z + a.z*32 - org.z*256 + smoke.z*4        [512 units per cell]
    y = ground(x, z) + a.y*16 + smoke.y*4               [256 units per cell]

Because the model is drawn centred on its own footprint box, this file emits
the attach point relative to that BOX CENTRE (`box_cells * 8` steps) instead
of the engine's origin byte, in cells:

    dx = (a.x - box.x*8) / 16   dz = (a.z - box.z*8) / 16   h = a.y / 16

That reading is what the MESH confirms, which neither table states. Scaled
the way the engine draws models (span * OBJS+0x0C / 65536), each chimney
model's own topmost vertex sits within 0.03 cells of the decoded point:

    obj145 basic hut      decoded (-0.250, +0.750) h 1.562  mesh (-0.234, +0.780) top 1.650
    obj117 drum tower     decoded ( 0.000, +0.312) h 2.937  mesh (-0.011, +0.337) top 3.022
    obj141 warrior hut    decoded (+0.938,  0.000) h 2.062  mesh (+0.985, +0.049) top 2.192

and the three hut SIZES, which share one SHAPES record but take different
triples, come out in height order 0.97 / 0.88 / 0.97 of their own model tops
(obj157/158/159) where the six cross-pairings scatter over 0.32..1.82.

"NON-BLUE BUILDINGS", DECODED
-----------------------------
The file's own header says it covers non-blue buildings and the exe says
exactly which. `FUN_004047b0 @0x4047b0` maps an engine SHAPE id to a row:

    eax = shape - 0x50; if (eax > 0x3e) -> no offsets (0, 0, 0)
    jump through [ [0x404990 + eax] * 4 + 0x404914 ]

Shapes 80..142 are covered and the DEFAULT arm catches precisely 107-109,
119-121 and 131-133 — which the dwelling formula (SetBuildingShape 0x40b170,
`107 + variant*12 + tribe*3 + size`) makes tribe 0's nine huts — plus shape
79, the blue drum tower, which falls below the table's base. Every one of the
30 rows is a red, yellow or green model, exactly as the header claims and in
the order the row comments give. So the wording is not loose: SHAPES.DAT's
attach point is authored on the BLUE model of each family, all four tribes'
models share it, and smoke.txt is the correction for the other three.

The engine's shape ids are the world-2 numbering; this project draws world 0,
which is the same models shifted by +38 (obj145 == shape 107, identical face
and point counts). Both keyings are emitted.
"""

import json
import os
import re
import struct
import sys

# --- data/smoke.txt ---------------------------------------------------------
SMOKE_TABLE_VA = 0x5F0558   # 0xb4 dwords zeroed at 0x404651, filled at 0x404775
SMOKE_ROWS = 30             # "Building (0-29)"
SMOKE_ORIENTS = 4
# The lookup shifts every stored value left by 2 (0x4048df/0x4048ea/0x4048f6).
SMOKE_UNIT_SHIFT = 2

# --- the shape -> row switch at 0x4047b0 ------------------------------------
SWITCH_BASE_SHAPE = 0x50    # a subtract of 0x50
SWITCH_SPAN = 0x3E + 1      # an unsigned compare with 0x3e, above takes the default
SWITCH_INDEX_VA = 0x404990  # byte per shape -> case
SWITCH_JUMP_VA = 0x404914   # 31 targets; the last is the default arm
SWITCH_CASES = 31

# --- the building table -----------------------------------------------------
BUILDING_TABLE_VA = 0x5A7228
BUILDING_STRIDE = 0x4C
BUILDING_COUNT = 20         # past this the records are not buildings
OFF_CAPACITY = 0x20         # read at 0x40c51b, compared with occupants
OFF_ATTACH_SLOT = 0x33      # read at 0x50c232, passed to 0x404540
OFF_FLAGS = 0x49            # bit 0x10 tested at 0x40c50a
CHIMNEY_BIT = 0x10
# ...and WHICH MODEL a building of this subtype is drawn with, which is the
# same record read one field earlier. `SetBuildingShape @0x40b170`:
#
#   esi = 0x5a7228 + 0x4c*subtype              (address arithmetic edx*4 + 0x5a7228)
#   if (byte[esi+0x49] & 0x20)                 a DWELLING: the variant formula
#       shape = byte[esi+0x33] + {0x77,0x6b,0x83}[rand%3] + 3*owner
#   else
#       shape = word[esi+0]                    <- OFF_SHAPE
#       if (byte[esi+0x49] & 0x40) shape += owner     a family of four
#
# The +38 dev-block shift this repo applies to every building anchor turns a
# shape id into an `objNNN`, and the table then predicts three ids Main had
# already identified by eye and one by disassembly, which is the check that
# makes it worth writing down: 107 -> obj145 (basic hut), 103 -> obj141
# (warrior hut), 99 -> obj137 (firewarrior hut) and 152 -> obj190 (the Vault,
# pinned independently by the Discovery's own compare of +0x2b with 0x12).
OFF_SHAPE = 0x00
DWELLING_BIT = 0x20         # tested at 0x40b18b — takes the variant formula
PER_TRIBE_BIT = 0x40        # tested at 0x40b212 — shape += owner
SHAPE_TO_OBJ = 38           # the dev-block shift, docs/formats/models.md

# --- the effect ------------------------------------------------------------
# 0x50c196..0x50c1bb. `word[+0x6c] = 0xffff` is the engine's never-expires.
EFFECTS = {
    0x4a: {"name": "full", "sprite_base": 0x531, "turns": -1},
    0x4b: {"name": "partial", "sprite_base": 0x569, "turns": 0x10},
}
ANIM_TABLE_VA = 0x5A6AF8
ANIM_STRIDE = 11
SMOKE_ANIM = 0x28           # pushed at 0x50c1b5

# --- objects/SHAPES.DAT + OBJS -------------------------------------------
SHAPES_STRIDE = 48          # a shift left by 4 then a multiply by 3 (address arithmetic) at 0x404579
SHAPES_ATTACH_OFF = 8       # `[eax+8]/[eax+9]/[eax+0xa]`, eax = rec + 3*slot
FIRE_SLOTS = range(6, 12)   # a compare with 6 at 0x408a94 — the burn's attach slots
FIRE_MODEL_OBJ = 12         # engine model 5 == obj012 in OBJS0-0 (see fire_model)
SHAPES_ATTACH_COUNT = 12    # slots 0..11 (8 + 3*12 = 44); the 13th at 44..46 is the mask offset, not a point
DOOR_STEP_XZ = 0x40         # a shift left by 6 on the s8 pair in 0x404420/0x4044b0
OBJS_STRIDE = 54            # `x*3*2*9` at 0x404566
OBJS_ATTACH_OFF = 44        # `[obj + orient + 0x2c]`
OBJS_SCALE_OFF = 12         # +0x0C, the draw scale (span * scale / 65536)
# The engine's own units, both spelled out in the arithmetic above.
UNITS_PER_CELL_XZ = 512
UNITS_PER_CELL_Y = 256
ATTACH_STEP_XZ = 32
ATTACH_STEP_Y = 16
# World 0 is world 2's models shifted; Main.gd applies the same +38.
WORLD0_SHAPE_SHIFT = 38

EXE_NAMES = ("D3DPopTB.exe", "popTB.exe")


# ---------------------------------------------------------------------------
# smoke.txt
# ---------------------------------------------------------------------------
def parse_smoke_txt(text):
    """The engine's own parser, at 0x404640.

    It skips leading whitespace, drops anything not starting with `#` or
    `SMOKE`, then sscanf's "%d %d %d %d %d" straight off the line -> building,
    orientation, x, y, z. Rows land at `0x5f0558 + 6*(building*4 + orient)` as
    three int16. Returns {(building, orient): (x, y, z)} plus the comments.
    """
    rows, notes = {}, {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith('#'):
            continue
        if not line.startswith('SMOKE'):
            continue
        body, _, comment = line.partition('#')
        nums = re.findall(r'-?\d+', body[len('SMOKE'):])
        if len(nums) < 5:
            raise ValueError('short SMOKE row: %r' % raw)
        b, o, x, y, z = (int(v) for v in nums[:5])
        if not (0 <= b < SMOKE_ROWS and 0 <= o < SMOKE_ORIENTS):
            raise ValueError('SMOKE row out of range: %r' % raw)
        for v in (x, y, z):
            if not -0x8000 <= v < 0x8000:
                raise ValueError('SMOKE offset does not fit int16: %r' % raw)
        rows[(b, o)] = (x, y, z)
        notes[b] = comment.strip().rsplit(' Orient', 1)[0].strip() or notes.get(b, '')
    return rows, notes


# ---------------------------------------------------------------------------
# the exe
# ---------------------------------------------------------------------------
def _sections(blob):
    """Minimal PE section walk — same as tools/convert_spell_table.py."""
    pe = struct.unpack_from('<I', blob, 0x3c)[0]
    assert blob[pe:pe + 4] == b'PE\0\0', 'not a PE file'
    n_sec = struct.unpack_from('<H', blob, pe + 6)[0]
    opt = struct.unpack_from('<H', blob, pe + 20)[0]
    base = struct.unpack_from('<I', blob, pe + 24 + 28)[0]
    tab = pe + 24 + opt
    out = []
    for i in range(n_sec):
        e = tab + i * 40
        vsize, vaddr, rsize, raddr = struct.unpack_from('<4I', blob, e + 8)
        out.append((base + vaddr, max(vsize, rsize), raddr, rsize))
    return out


class Exe(object):
    def __init__(self, path):
        with open(path, 'rb') as f:
            self.blob = f.read()
        self.secs = _sections(self.blob)

    def read(self, va, n):
        for base, size, raddr, rsize in self.secs:
            if base <= va < base + size:
                off = raddr + (va - base)
                return self.blob[off:off + n]
        raise ValueError('VA %08x is not in any section' % va)

    def u32(self, va):
        return struct.unpack('<I', self.read(va, 4))[0]


def shape_switch(exe):
    """0x4047b0: engine shape id -> smoke.txt row, or -1."""
    jump = [exe.u32(SWITCH_JUMP_VA + 4 * i) for i in range(SWITCH_CASES)]
    # Each arm is a load of the row into ecx except the last, which is the shared tail
    # reached with ecx already -1. Index in the jump table IS the row for
    # 0..29 (verified below against the file's own row comments).
    default_case = SWITCH_CASES - 1
    idx = exe.read(SWITCH_INDEX_VA, SWITCH_SPAN)
    out = {}
    for i, case in enumerate(idx):
        if case >= default_case:
            continue
        out[SWITCH_BASE_SHAPE + i] = case
    if len(set(jump)) != SWITCH_CASES - 1 + 1:
        raise ValueError('unexpected jump table shape')
    return out


def world2_twin(remap, shape):
    """Engine (world-2 numbering) model id -> the byte-identical world-0 OBJS
    index, from convert_model_ids.world_remap. The old `shape + 38` was right
    only from id 62 up (docs/formats/models.md "Per world"): it sent the Guard
    Post (7) to obj045 instead of obj000 and the Prison (156) to obj194 instead
    of obj094. Falls back to the +38 shift only where the remap has no single
    twin, which no building shape does."""
    twin = remap.get("2", {}).get(str(shape))
    if isinstance(twin, list) and twin:
        twin = twin[0]
    return twin if isinstance(twin, int) else shape + SHAPE_TO_OBJ


def building_table(exe, remap=None):
    remap = remap or {}
    rows = []
    for st in range(BUILDING_COUNT):
        r = exe.read(BUILDING_TABLE_VA + BUILDING_STRIDE * st, BUILDING_STRIDE)
        shape = struct.unpack('<H', r[OFF_SHAPE:OFF_SHAPE + 2])[0]
        rows.append({"subtype": st, "capacity": r[OFF_CAPACITY],
                     "attach_slot": r[OFF_ATTACH_SLOT], "flags": r[OFF_FLAGS],
                     "chimney": bool(r[OFF_FLAGS] & CHIMNEY_BIT),
                     "shape": shape,
                     "model": "obj%03d" % world2_twin(remap, shape),
                     "dwelling": bool(r[OFF_FLAGS] & DWELLING_BIT),
                     "per_tribe": bool(r[OFF_FLAGS] & PER_TRIBE_BIT)})
    return rows


def anim_record(exe):
    r = exe.read(ANIM_TABLE_VA + ANIM_STRIDE * SMOKE_ANIM, ANIM_STRIDE)
    return {"anim": SMOKE_ANIM, "raw": list(r), "mode": r[4], "frames": r[1],
            "rate": r[3], "tint": struct.unpack('<b', r[7:8])[0]}


# ---------------------------------------------------------------------------
# objects/
# ---------------------------------------------------------------------------
def shapes_records(raw):
    """SHAPES.DAT as the engine indexes it: 48-byte records."""
    out = []
    for i in range(len(raw) // SHAPES_STRIDE):
        r = raw[i * SHAPES_STRIDE:(i + 1) * SHAPES_STRIDE]
        pts = [[r[SHAPES_ATTACH_OFF + 3 * k], r[SHAPES_ATTACH_OFF + 3 * k + 1],
                r[SHAPES_ATTACH_OFF + 3 * k + 2]]
               for k in range(SHAPES_ATTACH_COUNT)]
        s8 = lambda b: b - 256 if b > 127 else b
        out.append({"box": [r[0], r[1]], "origin": [r[2], r[3]],
                    # +4/+5 and +6/+7: two SIGNED pairs in 0x40-unit steps,
                    # read by 0x404420 and 0x4044b0 respectively (below).
                    "front": [s8(r[4]), s8(r[5])],
                    "door": [s8(r[6]), s8(r[7])],
                    "attach": pts})
    return out


def door_point(shapes, shape_rec_index, which):
    """A building's DOOR (`which` = "door") or FRONT point, in CELLS from the
    model's own footprint centre — the same frame as attach_point.

    `FUN_004044b0 @0x4044b0` is the door every walk-in uses (housing, training,
    the Vault's Library, worship at a building; ~99 call sites):
        x = thing[+0x7a] - rec[+2]*0x100 + s8(rec[+6])*0x40     [512 per cell]
    `FUN_00404420 @0x404420` is its twin on +4/+5. It is where the info popup
    anchors a building whose marker point has no height (`0x5090f0`), and the
    point a vehicle yard sends its crew to.
    Relative to the box centre (`box*0x100` from the same base) that is
    `s8/8 - box/2` cells.
    """
    rec = shapes[shape_rec_index]
    d = rec[which]
    return [d[0] * DOOR_STEP_XZ / UNITS_PER_CELL_XZ - rec["box"][0] / 2.0,
            d[1] * DOOR_STEP_XZ / UNITS_PER_CELL_XZ - rec["box"][1] / 2.0]


def door_from_anchor(shapes, shape_rec_index, which):
    """The same point in GRID cells from the building's anchor cell CORNER —
    what the sim needs. `thing[+0x7a]` is `x & 0xfe00` (set at 0x40363e), the
    anchor cell's corner, and the record's origin bytes are half cells, so
    `x = anchor - origin/2 + s8/8`. Add the anchor cell to get a grid point;
    `floor()` of it is the door's cell."""
    rec = shapes[shape_rec_index]
    d = rec[which]
    return [d[0] * DOOR_STEP_XZ / UNITS_PER_CELL_XZ - rec["origin"][0] / 2.0,
            d[1] * DOOR_STEP_XZ / UNITS_PER_CELL_XZ - rec["origin"][1] / 2.0]


def objs_records(raw):
    out = []
    for i in range(len(raw) // OBJS_STRIDE):
        r = raw[i * OBJS_STRIDE:(i + 1) * OBJS_STRIDE]
        scale, = struct.unpack_from('<i', r, OBJS_SCALE_OFF)
        out.append({"scale": scale,
                    "shapes": list(r[OBJS_ATTACH_OFF:OBJS_ATTACH_OFF + 4])})
    return out


def fire_point(shapes, shape_rec_index, slot):
    """A FIRE point in cells from the model's footprint centre, plus its size.

    Attach slots 6..11 are what `FUN_00408840` (the state-4 enter) walks to
    plant a burning building's flames — the same 12-entry array, the same
    32-unit x/z step and the same `(0,0,0)` = unused convention as the
    chimneys in slots 0..2.

    The Y BYTE IS NOT A HEIGHT HERE. The engine passes `ay + 1` in the create's
    parameter record and the flame turns it into a scale
    (`+0x7e = OBJS[5].scale * (ay + 1) / 16` at 0x4a6c42); the flame's altitude
    is the GROUND under (x, z). So this returns `[x_cells, z_cells, ay + 1]`
    and never a y offset — mixing the two up would bury or float every flame.
    """
    rec = shapes[shape_rec_index]
    ax, ay, az = rec["attach"][slot]
    if (ax, ay, az) == (0, 0, 0):
        return None
    cx = rec["box"][0] * UNITS_PER_CELL_XZ // ATTACH_STEP_XZ / 2.0
    cz = rec["box"][1] * UNITS_PER_CELL_XZ // ATTACH_STEP_XZ / 2.0
    return [(ax - cx) * ATTACH_STEP_XZ / UNITS_PER_CELL_XZ,
            (az - cz) * ATTACH_STEP_XZ / UNITS_PER_CELL_XZ,
            ay + 1]


def attach_point(shapes, shape_rec_index, slot):
    """The chimney point in CELLS, relative to the model's footprint centre.

    The engine works from the building thing's map position and subtracts the
    record's origin byte; we work from the model's own centre, which is the
    box centre (`box_cells * 512 / 32 / 2` = `box*8` steps). The two differ by
    a fixed half-cell for most footprints — see the module docstring, where
    the mesh settles which one the drawn model is actually built around.
    """
    rec = shapes[shape_rec_index]
    ax, ay, az = rec["attach"][slot]
    if (ax, ay, az) == (0, 0, 0):
        return None       # an unused slot, not a point at the box corner
    cx = rec["box"][0] * UNITS_PER_CELL_XZ // ATTACH_STEP_XZ / 2.0
    cz = rec["box"][1] * UNITS_PER_CELL_XZ // ATTACH_STEP_XZ / 2.0
    return [(ax - cx) * ATTACH_STEP_XZ / UNITS_PER_CELL_XZ,
            ay * ATTACH_STEP_Y / UNITS_PER_CELL_Y,
            (az - cz) * ATTACH_STEP_XZ / UNITS_PER_CELL_XZ]


# ---------------------------------------------------------------------------
def build(game_dir):
    data = os.path.join(game_dir, 'data')
    objects = os.path.join(game_dir, 'objects')
    path = _find(data, 'smoke.txt')
    with open(path, 'r', errors='replace') as f:
        rows, notes = parse_smoke_txt(f.read())

    exe = None
    for name in EXE_NAMES:
        p = _find(game_dir, name)
        if p:
            exe = Exe(p)
            break
    if exe is None:
        raise SystemExit('ERROR: neither %s found under %s'
                         % (' nor '.join(EXE_NAMES), game_dir))

    switch = shape_switch(exe)
    # World 2 -> world 0 by byte-identical mesh (the same function that emits
    # gamedata/models/model_ids.json).
    from convert_model_ids import world_remap
    remap, _unreach = world_remap(objects)
    doc = {
        "source": "data/smoke.txt + D3DPopTB.exe + objects/{SHAPES,OBJS0-0}.DAT",
        "note": "see docs/formats/building-smoke.md; regenerate with "
                "tools/convert_smoke.py, never hand-edit (CLAUDE.md rule 3)",
        "table_va": "0x%x" % SMOKE_TABLE_VA,
        "unit_shift": SMOKE_UNIT_SHIFT,
        "units_per_cell_xz": UNITS_PER_CELL_XZ,
        "units_per_cell_y": UNITS_PER_CELL_Y,
        "world0_shape_shift": WORLD0_SHAPE_SHIFT,
        # Row -> the four orientations, in file units. Multiply by 4 for
        # engine position units (the lookup's own a shift left by 2).
        "offsets": [[list(rows[(b, o)]) for o in range(SMOKE_ORIENTS)]
                    for b in range(SMOKE_ROWS)],
        "row_names": [notes.get(b, '') for b in range(SMOKE_ROWS)],
        # Engine (world-2) shape id -> smoke.txt row. Blue's shapes are absent
        # BY CONSTRUCTION: they take the switch's default arm.
        "shape_to_row": {str(k): v for k, v in sorted(switch.items())},
        # The same, keyed the way this project names models.
        "model_to_row": {"obj%03d" % world2_twin(remap, k): v
                         for k, v in sorted(switch.items())},
        "buildings": building_table(exe, remap),
        "chimney_bit": CHIMNEY_BIT,
        "anim": anim_record(exe),
        "effects": {("0x%02x" % k): dict(v, sprite_ids=[
            v["sprite_base"] + i for i in range(anim_record(exe)["frames"])])
            for k, v in EFFECTS.items()},
    }

    shapes_path = _find(objects, 'shapes.dat')
    objs_path = _find(objects, 'objs0-0.dat')
    if shapes_path and objs_path:
        with open(shapes_path, 'rb') as f:
            shapes = shapes_records(f.read())
        with open(objs_path, 'rb') as f:
            objs = objs_records(f.read())
        doc["shapes_records"] = len(shapes)
        # One entry per world-0 model that has attach data, holding the
        # chimney point per (orientation, slot) in CELLS from the model's
        # own footprint centre. This is what render/BuildingSmoke.gd reads.
        models = {}
        for oid, rec in enumerate(objs):
            if not any(rec["shapes"]):
                continue
            per_orient = []
            for o in range(SMOKE_ORIENTS):
                si = rec["shapes"][o]
                if si <= 0 or si >= len(shapes):
                    per_orient.append(None)
                    continue
                per_orient.append([attach_point(shapes, si, slot)
                                   for slot in range(3)])
            if all(p is None for p in per_orient):
                continue
            fire_per_orient = []
            for o in range(SMOKE_ORIENTS):
                si = rec["shapes"][o]
                if si <= 0 or si >= len(shapes):
                    fire_per_orient.append(None)
                    continue
                fire_per_orient.append([fire_point(shapes, si, slot)
                                        for slot in range(6, 12)])
            models["obj%03d" % oid] = {
                "shapes_index": rec["shapes"], "scale": rec["scale"],
                "footprint_cells": shapes[rec["shapes"][0]]["box"],
                "attach_cells": per_orient,
                "fire_cells": fire_per_orient,
            }
        doc["models"] = models
        # Every model with a SHAPES record, per orientation: "door" and
        # "front" as [x, z] cells from the model's footprint-box centre (the
        # renderer's frame, like attach_cells), and "door_grid"/"front_grid"
        # as [x, y] grid cells from the anchor cell's corner (the sim's
        # frame). The sim walks people to "door"; the info popup falls back
        # to "front" (door_point's docstring).
        doors = {}
        for oid, rec in enumerate(objs):
            if not any(rec["shapes"]):
                continue
            per_orient = []
            for o in range(SMOKE_ORIENTS):
                si = rec["shapes"][o]
                if si <= 0 or si >= len(shapes):
                    per_orient.append(None)
                    continue
                per_orient.append({
                    "door": door_point(shapes, si, "door"),
                    "front": door_point(shapes, si, "front"),
                    "door_grid": door_from_anchor(shapes, si, "door"),
                    "front_grid": door_from_anchor(shapes, si, "front")})
            if all(p is None for p in per_orient):
                continue
            doors["obj%03d" % oid] = per_orient
        doc["doors"] = doors
        # The flame is a MODEL, not a sprite: `thing[+0x33] = 5` indexed into
        # the loaded OBJS at 0x4a6c3a. The engine's hard-coded model numbers
        # are the objs0-1..7 numbering rather than OBJS0-0's — the same +38
        # shift building-footprints.md records for shape ids — and in
        # OBJS0-0.DAT, the file this project renders, engine model 5 is
        # `obj012`. Its OBJS scale is the other half of the flame's size
        # (`OBJS[5].scale * (ay + 1) / 16`), so it is exported beside the
        # points rather than left for a consumer to look up.
        doc["fire_model"] = {
            "engine_index": 5,
            "obj": "obj%03d" % FIRE_MODEL_OBJ,
            "scale": objs[FIRE_MODEL_OBJ]["scale"]
                     if FIRE_MODEL_OBJ < len(objs) else None,
            "scale_divisor": 16,
        }
    return doc


def _find(root, name):
    """Case-insensitive lookup — the GOG tree mixes SHAPES.DAT and shapes.dat."""
    if not os.path.isdir(root):
        return None
    want = name.lower()
    for f in os.listdir(root):
        if f.lower() == want:
            return os.path.join(root, f)
    return None


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    game = argv[1]
    out = argv[2] if len(argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), '..', 'gamedata')
    dest = os.path.join(os.path.abspath(out), 'smoke')
    os.makedirs(dest, exist_ok=True)
    doc = build(game)
    path = os.path.join(dest, 'smoke.json')
    with open(path, 'w') as f:
        json.dump(doc, f, indent=1, sort_keys=True)
    smoking = [b for b in doc["buildings"] if b["chimney"]]
    print("smoke.json: %d rows x %d orientations, %d shapes mapped, "
          "%d building subtypes with a chimney (%s), %d models with attach data"
          % (SMOKE_ROWS, SMOKE_ORIENTS, len(doc["shape_to_row"]), len(smoking),
             ', '.join(str(b["subtype"]) for b in smoking),
             len(doc.get("models", {}))))
    print("wrote %s" % path)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
