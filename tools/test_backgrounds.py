#!/usr/bin/env python3
"""Tests for convert_backgrounds.py's PNG header parser and the sky-plane
arithmetic the renderer runs.

    tools/test_backgrounds.py

Runs with no arguments and needs nothing from oldgamefiles/: the PNG vectors are
built here, and the plane checks are arithmetic.

WHY A PARSER TEST FOR A FILE COPY. The D3D sky art (data/d3d/DSky0-*.PNG) ships
as PNG, so the converter's "conversion" is a copy — and a copy is exactly the
operation that can go wrong invisibly. Whatever bytes are in that file end up in
gamedata/ and get sampled by the sky shader, so the only thing standing between
a truncated or renamed file and a silently wrong render is png_header refusing
it. That check is a binary parser like any other (CLAUDE.md rule 6).

WHY THE PLANE ARITHMETIC IS HERE TOO. render/sky_backdrop.gdshader cannot be
unit-tested, and tests/run_tests.gd pins its GDScript twin. This pins the same
formula a third time, in the ENGINE'S INTEGER FORM — the shifts and integer
divides popTB.exe 0x4dcc30 actually executes — so the float version cannot drift
away from the fixed-point one without one of the three disagreeing.
"""

import math
import os
import struct
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from convert_backgrounds import png_header  # noqa: E402

fails = []
checks = 0


def check(cond, msg):
    global checks
    checks += 1
    if not cond:
        fails.append(msg)
        print("  FAIL: %s" % msg)


def make_png(w, h, bd=8, ct=6, chunks=()):
    def chunk(t, d):
        c = t + d
        return struct.pack(">I", len(d)) + c + struct.pack(">I", zlib.crc32(c))
    out = b"\x89PNG\r\n\x1a\n" + chunk(
        b"IHDR", struct.pack(">IIBBBBB", w, h, bd, ct, 0, 0, 0))
    for t, d in chunks:
        out += chunk(t, d)
    return out + chunk(b"IEND", b"")


def tmp(name, data):
    import tempfile
    p = os.path.join(tempfile.gettempdir(), name)
    with open(p, "wb") as f:
        f.write(data)
    return p


def test_png_header():
    print("[png_header]")
    p = tmp("pop_ok.png", make_png(512, 512, 8, 6))
    check(png_header(p) == (512, 512, 8, 6), "a 512x512 RGBA PNG reads back")
    p = tmp("pop_rgb.png", make_png(128, 128, 8, 2))
    check(png_header(p) == (128, 128, 8, 2), "a 128x128 RGB PNG reads back")

    # Every way the copy could be handed something that is not the art.
    check(png_header(tmp("pop_notpng.bin", b"GIF89a" + b"\0" * 64)) is None,
          "a non-PNG is refused")
    check(png_header(tmp("pop_short.png", make_png(64, 64)[:20])) is None,
          "a truncated header is refused")
    check(png_header(tmp("pop_empty.png", b"")) is None, "an empty file is refused")
    # IHDR must be FIRST; a PNG whose first chunk is anything else is malformed,
    # and reading width/height from wherever byte 16 lands would invent a size.
    bad = bytearray(make_png(64, 64))
    bad[12:16] = b"iTXt"
    check(png_header(tmp("pop_noihdr.png", bytes(bad))) is None,
          "a first chunk that is not IHDR is refused")
    # A zero dimension would divide by zero in every consumer downstream.
    check(png_header(tmp("pop_zero.png", make_png(0, 64))) is None,
          "a zero-width image is refused")
    # 16-bit PNGs exist and Godot loads them, but nothing in the game ships one;
    # accepting one silently would mean the manifest's numbers stopped
    # describing what the renderer samples.
    check(png_header(tmp("pop_16.png", make_png(64, 64, 16, 6))) is None,
          "a 16-bit PNG is refused")
    # ...and the length field is part of the parse, not decoration.
    bad = bytearray(make_png(64, 64))
    bad[8:12] = struct.pack(">I", 14)
    check(png_header(tmp("pop_len.png", bytes(bad))) is None,
          "an IHDR that is not 13 bytes is refused")


# --- the sky plane, in the engine's own integer form -------------------------
#
# popTB.exe 0x4dc0e0 sets up, 0x4dcc30 rasterises:
#   sx = (640 << 16) / drawn_width      0x4dc1f6
#   sy = (200 << 16) / horizon_rows     0x4dc211
#   cx = left + (width - left) / 2      0x4dc1ea    (cy is 0)
#   a  = ((px - cx) * sx) >> 16
#   b  = (py * sy) >> 16
#   d  = b - ((a * a) >> 12)                        the dome
#   p  = d == 269 ? 0x10000 : (269 << 16) / (269 - d)
#   u  = ox + (((a * p) >> 1) * cos >> 16) + ((p << 8) * sin >> 16)
#   v  = oy - (((a * p) >> 1) * sin >> 16) + ((p << 8) * cos >> 16)
Z = 269


def sin16(i):
    """The engine's 2048-entry 16.16 sine table (0x5ac6a0; cos is &sin[512])."""
    return int(round(65536.0 * math.sin(i * 2.0 * math.pi / 2048.0)))


def plane_fixed(px, py, left, width, rows, ang, ou=0, ov=0):
    drawn = width - left
    cx = left + (drawn >> 1)
    sx = (640 << 16) // drawn
    sy = (200 << 16) // max(rows, 1)
    a = ((px - cx) * sx) >> 16
    b = (py * sy) >> 16
    d = b - ((a * a) >> 12)
    p = 0x10000 if d == Z else (Z << 16) // (Z - d)
    lat = (a * p) >> 1
    fwd = p << 8
    cs, sn = sin16((ang + 512) & 0x7ff), sin16(ang & 0x7ff)
    return (ou + ((lat * cs) >> 16) + ((fwd * sn) >> 16),
            ov - ((lat * sn) >> 16) + ((fwd * cs) >> 16))


def plane_float(a, b, ang_rad, ou=0.0, ov=0.0):
    """render/SkyBackdrop.gd's plane_uv, in texels."""
    d = b - a * a / 4096.0
    p = Z / max(Z - d, 1.0)
    lat = a * p * 0.5
    fwd = p * 256.0
    return (ou + lat * math.cos(ang_rad) + fwd * math.sin(ang_rad),
            ov - lat * math.sin(ang_rad) + fwd * math.cos(ang_rad))


def test_plane():
    print("[sky plane]")
    # Straight down the middle of a 640x480 default view: 195 rows of sky.
    u, v = plane_fixed(320, 0, 0, 640, 195, 0)
    check(u == 0, "top centre sits on the sheet origin (u = %d)" % u)
    check(v == 256 << 16,
          "top centre is 256 texels out — p << 8 with p = 1 (v = %d)" % (v >> 16))
    # The band's last drawn row, 194 of 195, which scales to reference row 198:
    # p = 269/71 = 3.7887, forward = 969.9 texels. (Row 195 itself would be
    # b = 200 and 998 texels — the band is rows 0..horizon_row-1.)
    u, v = plane_fixed(320, 194, 0, 640, 195, 0)
    check(abs((v >> 16) - 969) <= 2,
          "the band's last row lands ~969 texels out, got %d" % (v >> 16))
    # The dome. At the screen edge a = 320 and (320*320) >> 12 = 25 rows are
    # subtracted, so the edge is NEARER than the centre on the same row — which
    # is what bows the cloud horizon down at the sides.
    _, v_centre = plane_fixed(320, 194, 0, 640, 195, 0)
    _, v_edge = plane_fixed(639, 194, 0, 640, 195, 0)
    check(v_edge < v_centre,
          "the dome pulls the screen edge nearer (%d < %d texels)"
          % (v_edge >> 16, v_centre >> 16))
    check(abs((v_centre - v_edge) >> 16) > 100,
          "...and by a visible amount, not a rounding wobble (%d texels)"
          % ((v_centre - v_edge) >> 16))

    # RESOLUTION INDEPENDENCE, which is the whole point of the 640x200
    # reference frame: the same fractional position on the screen maps to the
    # same texel whatever the window is. This is what makes horizon_row a row
    # COUNT rather than a shape.
    for (w, rows) in ((640, 195), (800, 244), (1024, 312), (1920, 585)):
        u1, v1 = plane_fixed(w * 3 // 4, rows // 2, 0, w, rows, 0)
        u0, v0 = plane_fixed(480, 97, 0, 640, 195, 0)
        check(abs((u1 - u0) >> 16) <= 3 and abs((v1 - v0) >> 16) <= 3,
              "%dx%d samples the same texel as 640x480 at the same screen "
              "fraction (%d,%d vs %d,%d)"
              % (w, rows, u1 >> 16, v1 >> 16, u0 >> 16, v0 >> 16))

    # The float form the shader runs must not drift from the integer form the
    # engine runs. It cannot match it EXACTLY, and should not try to: the engine
    # floors the dome term with `(a*a) >> 12`, and that floor is a fixed-point
    # artefact of a 640x480 framebuffer, not intent — reproducing it at 1080p
    # would quantise the sky back into 640x200 blocks. The residual it leaves is
    # up to half a reference row of `d`, which the perspective divide magnifies
    # toward the bottom of the band.
    worst = 0.0
    worst_top = 0.0
    for ang in (0, 137, 512, 1900):
        for py in range(0, 195, 7):
            for px in range(0, 640, 23):
                fu, fv = plane_fixed(px, py, 0, 640, 195, ang)
                a = px - 320
                b = (py * ((200 << 16) // 195)) >> 16
                gu, gv = plane_float(a, b, ang * 2.0 * math.pi / 2048.0)
                e = max(abs(gu - fu / 65536.0), abs(gv - fv / 65536.0))
                worst = max(worst, e)
                if py < 60:
                    worst_top = max(worst_top, e)
    # 12 texels at the bottom of the band is ~1 screen pixel there: the plane
    # compresses to ~9 texels per pixel by row 194.
    check(worst < 12.0,
          "the float plane tracks the engine's fixed-point one to about a pixel "
          "everywhere in the band (worst %.2f texels)" % worst)
    # Across the magnified top third the same floor costs at most ~1.5 texels,
    # which the engine itself smooths away: it evaluates this at 16x16 BLOCK
    # CORNERS and interpolates between them, so its own field is only floored
    # every sixteenth pixel. Any real transcription error in the formula moves
    # these by tens or hundreds of texels, not by one.
    check(worst_top < 2.0,
          "...and to under two texels across the magnified top of the band "
          "(worst %.3f)" % worst_top)

    # The vanishing line is BELOW the band: p stays positive and bounded, so
    # nothing in the band needs a special case. b = 200 against Z = 269 means
    # the horizon the clouds converge on sits 1.345x horizon_row down the frame.
    check(200 < Z, "the band stops short of the plane's vanishing line")
    check(abs(Z / 200.0 - 1.345) < 0.001,
          "...by 1.345x, which is (200 * 0x15999) >> 16 over 200")


def _exe_bytes(path, va, n):
    """n bytes at virtual address va of a PE file (no pefile dependency)."""
    exe = open(path, "rb").read()
    e = struct.unpack_from("<I", exe, 0x3C)[0]
    nsec = struct.unpack_from("<H", exe, e + 6)[0]
    opt = struct.unpack_from("<H", exe, e + 20)[0]
    base = struct.unpack_from("<I", exe, e + 24 + 28)[0]
    off = e + 24 + opt
    for _ in range(nsec):
        sva, rsize, roff = (struct.unpack_from("<I", exe, off + k)[0]
                            for k in (12, 16, 20))
        if sva <= va - base < sva + rsize:
            o = roff + va - base - sva
            return exe[o:o + n]
        off += 40
    raise ValueError("VA 0x%x not mapped" % va)


def test_lens_affine():
    """The D3D sky mesh's UV is AFFINE — DECODED, not inferred (WP16-16).

    0x517420 writes x, y, diffuse, specular, u, v of each D3DTLVERTEX and
    never z or rhw; the submit 0x47d8a0 copies the three vertices verbatim
    (adding only the pixel-centre offsets to x and y). The command's vtable
    0x58f510 slot 1, the vertex-buffer flush FUN_004f9380, then writes
    z = record +0x14 and rhw = 1.0f into ALL THREE vertices
    (0x4f93f2..0x4f9434). Equal rhw makes Direct3D's perspective-correct
    interpolation exactly affine, which is what sky_backdrop.gdshader does.
    """
    print("\n[D3D sky mesh: rhw = 1.0 at every vertex, so UV is affine]")
    exe = os.path.join(HERE, "..", "gamefiles", "extracted", "D3DPopTB.exe")
    if not os.path.exists(exe):
        print("  SKIP: gamefiles/extracted/D3DPopTB.exe not present")
        return
    check(_exe_bytes(exe, 0x58f510, 8) == struct.pack("<II", 0x4f9360, 0x4f9380),
          "vtable 0x58f510 slot 1 is the flush FUN_004f9380")
    check(_exe_bytes(exe, 0x4f9416, 7) == bytes.fromhex("c7414c0000803f"),
          "0x4f9416: mov [ecx+0x4c], 1.0f (third vertex rhw)")
    # +0x2c <- +0x4c, +0x0c <- +0x2c: the same 1.0 copied to vertices 2 and 1
    check(_exe_bytes(exe, 0x4f9423, 6) == bytes.fromhex("8b424c89422c"),
          "0x4f9423: second vertex rhw = third's")
    check(_exe_bytes(exe, 0x4f9431, 6) == bytes.fromhex("8b422c89420c"),
          "0x4f9431: first vertex rhw = second's")
    # and 0x517420's vertex writes skip +8/+0xc (z, rhw): x at -4, y at 0,
    # diffuse +0xc via [ebx-0x14] after `add ebx, 0x20`, u +0x14, v +0x18.
    check(_exe_bytes(exe, 0x517519, 3) == bytes.fromhex("d95bfc"),
          "0x517519: fstp [ebx-4] (vertex x)")
    check(_exe_bytes(exe, 0x51753e, 3) == bytes.fromhex("d95b14"),
          "0x51753e: fstp [ebx+0x14] (vertex u)")


def main():
    test_png_header()
    test_plane()
    test_lens_affine()
    print("\n%d checks passed" % checks if not fails
          else "\n%d FAILED of %d" % (len(fails), checks))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
