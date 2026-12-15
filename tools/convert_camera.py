#!/usr/bin/env python3
"""Convert data/VCONFIG0.DAT — the engine's camera presets — to camera.json.

Decoded 2026-08-01 from D3DPopTB.exe (loader 0x417000, presets consumed at
0x88f0c0; applied by 0x417310, eased by 0x417510). The file is 50 x 0x5E
records: 10 resolution modes x 5 view states. The engine's camera never
stores an eye position: per frame the world is rotated by yaw and -pitch
about the FOCUS ground point, depth gets a constant slant distance D added,
and screen = centre + p * zoom / (32 * depth) — so f_pixels = zoom/32, and
zooming changes pitch and focal length while the eye stays on a sphere of
radius D around the focus.

Field map, verified against raw bytes (record 0 = mode 0 view 0, the
default 640x480 in-game camera: K=46000, zoom=40786, D=6500, pitch=1932):

    +0x00 u32  curvature K   (world drop = dist^2 * K >> 32; 0 = flat)
    +0x04 u32  draw radius, cells
    +0x08 u32  zoom          (f_px = zoom / 32)
    +0x0c u32  zoom twin     (inverse-projection scale; INFERRED)
    +0x10 u32  slant distance D, projector units (256 = one cell)
    +0x14 u32  projection shift (11 everywhere)
    +0x20 u16  pitch, 2048 = full turn; tilt below horizontal =
               (2048 - pitch) * 360 / 2048.  1536 = straight down.
    +0x2c u16  screen-centre y offset, px (16 = pushed down)
    +0x2e u16  horizon row (rows of sky from the top; 195 default, 343
               zoomed in, 0 zoomed out, 222 overhead — matches the exe's
               compiled fallbacks)
    +0x30 u16  reference width
    +0x32 u16  reference height

Angles (pitch) and D are identical for a given view across all 10 modes —
resolution changes focal length and horizon only.
"""
import json
import os
import struct
import sys

RECORD = 0x5E
MODES = 10
VIEWS = 5


def convert(game_dir, out_dir):
    src = None
    for cand in ("data/VCONFIG0.DAT", "DATA/VCONFIG0.DAT", "data/vconfig0.dat"):
        p = os.path.join(game_dir, cand)
        if os.path.exists(p):
            src = p
            break
    if src is None:
        raise SystemExit("VCONFIG0.DAT not found under %s" % game_dir)
    blob = open(src, "rb").read()
    if len(blob) != RECORD * MODES * VIEWS:
        raise SystemExit("VCONFIG0.DAT is %d bytes, expected %d"
                         % (len(blob), RECORD * MODES * VIEWS))

    modes = []
    for m in range(MODES):
        views = []
        for v in range(VIEWS):
            r = blob[(m * VIEWS + v) * RECORD:][:RECORD]
            def u32(o):
                return struct.unpack_from("<I", r, o)[0]
            def u16(o):
                return struct.unpack_from("<H", r, o)[0]
            pitch = u16(0x20)
            views.append({
                "curvature_k": u32(0x00),
                "draw_radius_cells": u32(0x04),
                "zoom": u32(0x08),
                "slant_dist": u32(0x10),
                "shift": u32(0x14),
                "pitch_raw": pitch,
                "tilt_deg": round((2048 - pitch) * 360.0 / 2048.0, 2),
                "centre_y_px": struct.unpack_from("<h", r, 0x2c)[0],
                "horizon_row": u16(0x2e),
                "ref_w": u16(0x30),
                "ref_h": u16(0x32),
                "f_px": round(u32(0x08) / 32.0, 1),
                "raw": r.hex(),
            })
        modes.append(views)

    doc = {
        "source": "data/VCONFIG0.DAT",
        "record_size": RECORD,
        "layout": "modes[10][5]; storage order within a mode is the file's, "
                  "NOT the zoom-ladder order — select views by pitch_raw. "
                  "The zoom ladder (exe 0x479f37) runs in: 2->0->3, "
                  "out: 3->0->2->overhead(4). Slant units: 256 = one cell.",
        "modes": modes,
    }
    out = os.path.join(out_dir, "camera.json")
    with open(out, "w") as f:
        json.dump(doc, f, indent=1)
    print("wrote %s (%d modes x %d views)" % (out, MODES, VIEWS))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: convert_camera.py <extracted-game-dir> <out-dir>")
    convert(sys.argv[1], sys.argv[2])
