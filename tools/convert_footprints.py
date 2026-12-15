#!/usr/bin/env python3
"""Building footprints: which CELLS a model stands on, per four-way facing.

    tools/convert_footprints.py <path-to-extracted-game> [gamedata-dir]

Writes gamedata/footprints.json. Nothing here is hand-edited (CLAUDE.md rule
3); rerun this script if it drifts. Write-up in
docs/formats/building-footprints.md.

WHY THIS EXISTS
---------------
The engine destroys a building by re-measuring the ground under its own
footprint (docs/formats/spell-damage.md 3.3): shattered if any footprint cell
differs from the footprint's MEAN altitude by more than 200 raw units, drowned
if more than 62.5% of the footprint is at or below sea level. Both rules are
statistics OVER THE FOOTPRINT, so neither means anything until the footprint is
real. A one-cell stand-in makes the mean equal to the cell and nothing is ever
shattered.

THE LOOKUP, DECODED (D3DPopTB.exe, `FUN_00408080` @0x408118)
-------------------------------------------------------------
    ecx = (s16) thing[+0x33]                  ; the model / shape id
    eax = (s16) thing[+0x26]                  ; the thing's angle, 0..2047
    eax = (eax + 0x1ff) >> 9                  ; -> four-way facing 0..3
    ecx = ecx*54 + eax                        ; OBJS record stride 54
    eax = (s8) [ [0x895ec1] + ecx + 0x2c ]    ; -> a SHAPES id
    eax = [0x59df3c] + 48*eax                 ; -> the SHAPES record

`[0x895ec1]` is `objects/OBJS0-*.DAT` and `[0x59df3c]` is `objects/SHAPES.DAT`;
both pointers are filled in bulk at load and have no `mov [addr], reg` writing
them, which is why a plain xref sweep finds only reads (CLAUDE.md's rule about
bulk-filled globals). `tools/convert_smoke.py` already walks the same two
tables for chimney attach points and independently pins the same strides.

THE SHAPES RECORD
-----------------
48 bytes, and the file is 63 records plus a zero terminator followed by the
packed mask bytes:

    +0x00  u8   width  in cells (INCLUDING a one-cell gutter, see below)
    +0x01  u8   height in cells
    +0x02  u8   origin x, in HALF-CELL units — the anchor's offset into the box
    +0x03  u8   origin y
    +0x08  13 x (x, y, z) int8 attach points        [convert_smoke.py's tenant]
    +0x2c  u32  byte offset of this record's mask, into the array that follows
                the records

    grid cell of mask column c, row r  =  (anchor_x - ox/2 + c,
                                           anchor_y - oy/2 + r)

from 0x408162..0x408196, where the anchor is `(thing[+0x7a] >> 8) & 0xfe` —
i.e. the cell in the same 2-units-per-cell byte coordinates as +2/+3.

A mask byte with **bit 1 (0x2)** set means "this cell is mine" — that is the
`test byte ptr [edx], 2` at 0x4081e0 in the destroy check and again at 0x4082f3
in its second pass. The other bits are drawing hints (bit 2 marks the box
outline, which is why every record's row 0 and column 0 are 0x04 — the gutter
is not part of the footprint) and **bit 7 is the sea-level exemption** the
destroy check honours for the boat and balloon huts (subtypes 13/14, 0x408328).

WHAT VALIDATES IT
-----------------
Two predictions the files never state, both of which hold:

  * 63 records x 48 bytes + the accumulated mask lengths = 4604 bytes = the
    file size, EXACTLY, with each record's mask offset equal to the previous
    one's offset plus its own w*h. Nothing in the file gives a record count.
  * OBJS groups models by footprint in exactly the families this project
    decoded from elsewhere: obj190..obj193 share one footprint (Main.gd's
    Vault plus its three morph frames, identified from SetBuildingShape), and
    every tribe-coloured building family is four consecutive records with one
    footprint (Main.gd's `_tribe_model`).
"""

import json
import os
import struct
import sys

SHAPES_STRIDE = 48          # `shl eax,4 ; lea eax,[eax+eax*2]` at 0x40814a
OFF_W = 0x00
OFF_H = 0x01
OFF_ORG_X = 0x02
OFF_ORG_Y = 0x03
OFF_MASK = 0x2C             # `[ecx+0x2c]` at 0x4081aa
MASK_MINE = 0x02            # `test byte ptr [edx], 2` at 0x4081e0
MASK_SEA_OK = 0x80          # `test al, 0x80` at 0x408328 (boat/balloon huts)
# The PLACEMENT MARKER's cells — FUN_004b9190 marks the mask bytes with bit
# 0x01, NOT the footprint's own bit 0x02: a dwelling's 4x4 footprint has a 3x3
# marker (docs/formats/ground-markers.md §8).
MASK_MARKER = 0x01
# The vehicle yards' LAUNCH cell (docs/engine/decodes/vehicles.md 2.1): each of
# the boat-house and balloon-hut records carries exactly one mask cell with bit
# 0x10 — `FUN_004b9ef0` lists those cells and `FUN_00406600` (0x4069c7) refuses
# to launch from a building whose list is empty; the boat is put on that cell's
# centre. Every other record's mask has the bit clear.
MASK_LAUNCH = 0x10
# The OUTLINE (bit 0x04, the box outline) cells: FUN_004b9a20 refuses a site
# whose outline holds a blocking scenery thing (FUN_0044fa50), and each MARKER
# cell is tested with its mask byte `& 0xf8` (FUN_0044ee50's `mask` argument:
# a nonzero value is a boat house's sea cell, ground-markers.md 10.3 row h).
MASK_OUTLINE = 0x04
# The entrance arrow: mask column `(s8)rec[+6] >> 3`, row `(s8)rec[+7] >> 3`
# (FUN_004b9190's `<< 5 >> 8`) — in the gutter row, in front of the door.
OFF_ARROW_X = 0x06
OFF_ARROW_Y = 0x07

# The two SIDE MARKERS (+4/+5 and +6/+7, signed bytes in 1/4-cell... shifted
# `<< 6`, i.e. 0x40-unit steps): FUN_0040a460 walks a person standing inside the
# footprint toward the nearer one (idle_movement.md 8.7.14 (e)). +6/+7 is also
# the door/arrow pair above; +4/+5 is its twin on the other side. Raw signed.
OFF_SIDES = 0x04

# The hut ADD-ON's slots 3..5 (FUN_004fc330, building-footprints.md "The hut
# add-on"): attach slot 3+k is the byte triple at rec[8 + 3*(3+k)], read as
# x = byte 0 (`movzx`, rec[3k + 0x11]) and y = byte 2 (rec[3k + 0x13]), both in
# 32-unit steps; byte 1 is unused (the add-on stands on the ground).
OFF_ADDON = 0x11            # slot 3's first byte; + 3k for slot 3+k
ADDON_SLOTS = 3

OBJS_STRIDE = 54            # `ecx*3*2*9` at 0x408127..0x408140
OBJS_SHAPE_OFF = 0x2C       # `[ecx+edx+0x2c]`, then + facing
FACINGS = 4
# FUN_00403d50 (the SEAT, run once at create, 0x4036d6): the model's draw
# origin is the anchor plus a rotate4 of (pivot - bbox min), both i16 in the
# OBJS record, in the same 512-per-cell units as a position.
OBJS_BBOX_MIN_OFF = 0x20     # `movsx edx, word [ebx+0x20]` / `[ebx+0x24]`
OBJS_PIVOT_OFF = 0x30        # `movsx ecx, word [ebx+0x30]` / `[ebx+0x34]`

UNITS_PER_CELL = 2          # the +2/+3 origin is in half-cell byte coordinates


def read_shapes(path):
    """Every SHAPES.DAT record, as cell offsets relative to the anchor cell.

    Returns (records, meta). Stops at the first record whose mask offset does
    not continue the running total — that is the terminator, and where the
    packed mask array begins.
    """
    d = open(path, "rb").read()
    # Find how many records there are by requiring the mask offsets to chain.
    n = 1
    prev_w = d[OFF_W]
    prev_h = d[OFF_H]
    prev_off = struct.unpack_from("<I", d, OFF_MASK)[0]
    while True:
        i = n * SHAPES_STRIDE
        if i + SHAPES_STRIDE > len(d):
            break
        off = struct.unpack_from("<I", d, i + OFF_MASK)[0]
        if off != prev_off + prev_w * prev_h:
            break
        prev_w, prev_h, prev_off = d[i + OFF_W], d[i + OFF_H], off
        n += 1
    mask_base = n * SHAPES_STRIDE
    mask_len = prev_off + prev_w * prev_h
    if mask_base + mask_len != len(d):
        raise SystemExit(
            "SHAPES.DAT does not close: %d records + %d mask bytes != %d"
            % (n, mask_len, len(d)))

    recs = []
    for k in range(n):
        i = k * SHAPES_STRIDE
        w, h = d[i + OFF_W], d[i + OFF_H]
        ox, oy = d[i + OFF_ORG_X], d[i + OFF_ORG_Y]
        off = struct.unpack_from("<I", d, i + OFF_MASK)[0]
        cells = []
        sea_ok = []
        marker = []
        marker_hi = []          # mask & 0xf8 of each marker cell, parallel to `marker`
        outline = []
        launch = []
        for r in range(h):
            for c in range(w):
                b = d[mask_base + off + r * w + c]
                if b & MASK_MARKER:
                    marker.append([c - ox // UNITS_PER_CELL, r - oy // UNITS_PER_CELL])
                    marker_hi.append(b & 0xf8)
                if b & MASK_OUTLINE:
                    outline.append([c - ox // UNITS_PER_CELL, r - oy // UNITS_PER_CELL])
                if b & MASK_LAUNCH:
                    launch.append([c - ox // UNITS_PER_CELL, r - oy // UNITS_PER_CELL])
                if not (b & MASK_MINE):
                    continue
                # Half-cell origin: the anchor sits ox/2 cells into the box.
                cell = [c - ox // UNITS_PER_CELL, r - oy // UNITS_PER_CELL]
                cells.append(cell)
                if b & MASK_SEA_OK:
                    sea_ok.append(cell)
        ax = struct.unpack_from("<b", d, i + OFF_ARROW_X)[0] >> 3
        ay = struct.unpack_from("<b", d, i + OFF_ARROW_Y)[0] >> 3
        recs.append({
            "w": w, "h": h, "org": [ox, oy],
            "cells": cells, "sea_ok": sea_ok, "marker": marker,
            "launch": launch,
            "marker_hi": marker_hi, "outline": outline,
            "arrow": [ax - ox // UNITS_PER_CELL, ay - oy // UNITS_PER_CELL],
            "sides": list(struct.unpack_from("<4b", d, i + OFF_SIDES)),
            # The RAW mask bytes, row-major w*h: FUN_0040a6b0 (the sabotage
            # approach point, ai-computer-player.md S.1) lists every non-zero
            # cell and takes the first with bit 0x20 ("the back of the
            # building"), so it needs bits no other consumer reads.
            "mask": list(d[mask_base + off:mask_base + off + w * h]),
            # Slots 3..5, [x, y, z] raw bytes each (the add-on reads x and z).
            "addon": [list(d[i + OFF_ADDON + 3 * j:i + OFF_ADDON + 3 * j + 3])
                      for j in range(ADDON_SLOTS)],
        })
    return recs, {"records": n, "mask_bytes": mask_len}


def read_models(path):
    """objNNN -> the four SHAPES ids, one per facing. Skips shapeless models."""
    d = open(path, "rb").read()
    if len(d) % OBJS_STRIDE:
        raise SystemExit("OBJS is not a whole number of %d-byte records"
                         % OBJS_STRIDE)
    out = {}
    for k in range(len(d) // OBJS_STRIDE):
        i = k * OBJS_STRIDE + OBJS_SHAPE_OFF
        ids = list(d[i:i + FACINGS])
        if any(ids):
            out["obj%03d" % k] = ids
    return out


def read_seats(path):
    """Per model with a SHAPES record: [pivot.x - min.x, pivot.z - min.z],
    the two terms FUN_00403d50 rotates by the facing (building-footprints.md,
    "Where the model is drawn")."""
    with open(path, "rb") as f:
        d = f.read()
    out = {}
    for k in range(len(d) // OBJS_STRIDE):
        base = k * OBJS_STRIDE
        if not any(d[base + OBJS_SHAPE_OFF:base + OBJS_SHAPE_OFF + FACINGS]):
            continue
        mn = struct.unpack_from("<3h", d, base + OBJS_BBOX_MIN_OFF)
        pv = struct.unpack_from("<3h", d, base + OBJS_PIVOT_OFF)
        out["obj%03d" % k] = [pv[0] - mn[0], pv[2] - mn[2]]
    return out


def main():
    if len(sys.argv) < 2:
        print(__doc__.strip().splitlines()[2].strip())
        return 2
    game = sys.argv[1]
    out_dir = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "gamedata")
    objects = os.path.join(game, "objects")
    shapes_path = os.path.join(objects, "SHAPES.DAT")
    objs_path = os.path.join(objects, "OBJS0-0.DAT")
    for p in (shapes_path, objs_path):
        if not os.path.exists(p):
            raise SystemExit("missing %s" % p)

    shapes, meta = read_shapes(shapes_path)
    models = read_models(objs_path)
    seats = read_seats(objs_path)

    doc = {
        "source": "objects/SHAPES.DAT + objects/OBJS0-0.DAT",
        "note": ("see docs/formats/building-footprints.md; regenerate with "
                 "tools/convert_footprints.py, never hand-edit "
                 "(CLAUDE.md rule 3)"),
        "shapes_stride": SHAPES_STRIDE,
        "objs_stride": OBJS_STRIDE,
        "mask_mine_bit": MASK_MINE,
        "mask_sea_ok_bit": MASK_SEA_OK,
        "mask_marker_bit": MASK_MARKER,
        "mask_launch_bit": MASK_LAUNCH,
        "shapes": shapes,
        "models": models,
        "seats": seats,
    }
    doc.update(meta)

    os.makedirs(out_dir, exist_ok=True)
    dest = os.path.join(out_dir, "footprints.json")
    with open(dest, "w") as f:
        json.dump(doc, f, separators=(",", ":"), sort_keys=True)
    sized = sum(1 for s in shapes if s["cells"])
    print("footprints: %d SHAPES records (%d with cells), %d models -> %s"
          % (meta["records"], sized, len(models), dest))
    return 0


if __name__ == "__main__":
    sys.exit(main())
