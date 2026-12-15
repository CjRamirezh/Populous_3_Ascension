#!/usr/bin/env python3
"""Render a labelled contact sheet of the decoded 3D models.

    tools/model_sheet.py <out.png> [first] [last] [cols] [--size N]
    tools/model_sheet.py <out.png> --ids 117,121,129,137 [cols] [--size N]

Software rasteriser, deliberately: it depends on nothing but the converted
gamedata, so it works headless and in CI, and it renders exactly the geometry
and UVs our decoder produces rather than whatever Godot's importer would make
of them. If this sheet is wrong, the decode is wrong.

The z-test is FLIPPED relative to the obvious reading. That is not a mistake —
the first version of this renderer drew far faces over near ones and showed
model interiors, which made every model look like it had been turned inside
out. Verified by A/B, see CLAUDE.md ("verify your verification tool").

Faces the game marks untextured (`usemtl pop_untextured`, no `vt` reference)
are NOT sampled from the atlas — they get a flat grey, shaded by face normal
so the silhouette still reads. Texturing them samples the atlas corner and
draws a featureless brown blob; that is what obj101-obj116 used to look like.
"""
import collections
import math
import os
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import write_png  # noqa: E402

R = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..",
                 "gamedata", "models")

MAT_FLAT = "pop_untextured"
# Mirrors `Kd` of pop_untextured in models.mtl and ModelLoader.FLAT_ALBEDO.
FLAT_RGB = (153, 148, 140)
# Fixed light, roughly over the viewer's shoulder. |n.L| rather than a clamped
# dot because face winding in the source data is not consistently outward.
LIGHT = (0.30, 0.75, 0.59)
AMBIENT = 0.45

# 3x5 digit font, one bit per pixel, MSB..LSB across 3 columns per row.
FONT = {
    "0": ("111", "101", "101", "101", "111"),
    "1": ("010", "110", "010", "010", "111"),
    "2": ("111", "001", "111", "100", "111"),
    "3": ("111", "001", "111", "001", "111"),
    "4": ("101", "101", "111", "001", "001"),
    "5": ("111", "100", "111", "001", "111"),
    "6": ("111", "100", "111", "101", "111"),
    "7": ("111", "001", "010", "010", "010"),
    "8": ("111", "101", "111", "101", "111"),
    "9": ("111", "101", "111", "001", "111"),
    "-": ("000", "000", "111", "000", "000"),
    " ": ("000", "000", "000", "000", "000"),
}


def read_png(path):
    d = open(path, "rb").read()
    pos, idat, W, H, ct = 8, b"", 0, 0, 0
    while pos < len(d):
        ln = struct.unpack(">I", d[pos:pos + 4])[0]
        typ = d[pos + 4:pos + 8]
        body = d[pos + 8:pos + 8 + ln]
        if typ == b"IHDR":
            W, H, _, ct = struct.unpack(">IIBB", body[:10])
        elif typ == b"IDAT":
            idat += body
        elif typ == b"IEND":
            break
        pos += 12 + ln
    raw = zlib.decompress(idat)
    bpp = 4 if ct == 6 else 3
    stride = W * bpp
    out = bytearray(W * H * 4)
    prev = bytearray(stride)
    p = 0
    for y in range(H):
        f = raw[p]; p += 1
        line = bytearray(raw[p:p + stride]); p += stride
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b = prev[i]
            c = prev[i - bpp] if i >= bpp else 0
            if f == 1: line[i] = (line[i] + a) & 255
            elif f == 2: line[i] = (line[i] + b) & 255
            elif f == 3: line[i] = (line[i] + ((a + b) >> 1)) & 255
            elif f == 4:
                pp = a + b - c
                pa, pb, pc = abs(pp - a), abs(pp - b), abs(pp - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 255
        for x in range(W):
            o = (y * W + x) * 4
            s = x * bpp
            out[o] = line[s]; out[o + 1] = line[s + 1]
            out[o + 2] = line[s + 2]; out[o + 3] = 255
        prev = line
    return W, H, out


def load():
    """-> verts, uvs, {group: [(face, flat), ...]} where face is [(vi, ti)]."""
    verts, uvs = [], []
    groups = collections.OrderedDict()
    cur = None
    flat = False    # OBJ `usemtl` state persists until the next usemtl line
    for line in open(os.path.join(R, "models0-0.obj")):
        if line.startswith(("o ", "g ")):
            cur = line.split()[1]
            if cur.endswith("_attach"):
                cur = None
                continue
            groups.setdefault(cur, [])
        elif line.startswith("usemtl "):
            flat = line.split()[1] == MAT_FLAT
        elif line.startswith("v "):
            verts.append(tuple(float(x) for x in line.split()[1:4]))
        elif line.startswith("vt "):
            uvs.append(tuple(float(x) for x in line.split()[1:3]))
        elif line.startswith("f ") and cur:
            face = []
            for b in line.split()[1:]:
                p = b.split("/")
                face.append((int(p[0]), int(p[1]) if len(p) > 1 and p[1] else 0))
            # Either signal is enough: the material name, or no UV index at all.
            no_uv = all(t == 0 for (_, t) in face)
            groups[cur].append((face, flat or no_uv))
    return verts, uvs, groups


def flat_shade(P):
    """Grey for an untextured face, shaded by |face normal . light|."""
    ux, uy, uz = (P[1][k] - P[0][k] for k in range(3))
    vx, vy, vz = (P[2][k] - P[0][k] for k in range(3))
    nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
    ln = math.sqrt(nx * nx + ny * ny + nz * nz)
    if ln < 1e-9:
        return bytes(FLAT_RGB)
    d = abs((nx * LIGHT[0] + ny * LIGHT[1] + nz * LIGHT[2]) / ln)
    k = AMBIENT + (1.0 - AMBIENT) * d
    return bytes(min(255, int(c * k)) for c in FLAT_RGB)


def render(name, S, verts, uvs, groups, tex, bg=(24, 24, 32)):
    fs = groups.get(name) or []
    pts = [verts[i - 1] for (f, _) in fs for (i, _) in f]
    if not pts:
        return None
    TW, TH, TEX = tex
    xs = [p[0] for p in pts]; ys = [p[1] for p in pts]; zs = [p[2] for p in pts]
    cx = (min(xs) + max(xs)) / 2
    cz = (min(zs) + max(zs)) / 2
    ybase = min(ys)
    span = max(max(xs) - min(xs), max(zs) - min(zs), max(ys) - min(ys), 1)
    buf = bytearray(S * S * 4)
    for i in range(S * S):
        buf[i * 4:i * 4 + 4] = bytes(bg + (255,))
    zb = [-1e9] * (S * S)
    ang, el = math.radians(35), math.radians(20)

    def proj(p):
        x = (p[0] - cx) / span
        y = (p[1] - ybase) / span
        z = (p[2] - cz) / span
        X = x * math.cos(ang) - z * math.sin(ang)
        Z = x * math.sin(ang) + z * math.cos(ang)
        Y = y * math.cos(el) - Z * math.sin(el)
        D = Z * math.cos(el) + y * math.sin(el)
        return (int(S * 0.5 + X * S * 0.78), int(S * 0.86 - Y * S * 0.78), D)

    for f, flat in fs:
        tri = [(verts[i - 1], uvs[t - 1] if 0 < t <= len(uvs) else (0, 0))
               for (i, t) in f]
        for k in range(1, len(tri) - 1):
            P = [tri[0], tri[k], tri[k + 1]]
            sc = [proj(p[0]) for p in P]
            uv = [p[1] for p in P]
            # Untextured faces never touch the atlas — one shaded grey each.
            grey = flat_shade([p[0] for p in P]) if flat else None
            x0, y0 = sc[0][0], sc[0][1]
            x1, y1 = sc[1][0], sc[1][1]
            x2, y2 = sc[2][0], sc[2][1]
            den = (y1 - y2) * (x0 - x2) + (x2 - x1) * (y0 - y2)
            if den == 0:
                continue
            for py in range(max(0, min(y0, y1, y2)), min(S - 1, max(y0, y1, y2)) + 1):
                for px in range(max(0, min(x0, x1, x2)), min(S - 1, max(x0, x1, x2)) + 1):
                    l0 = ((y1 - y2) * (px - x2) + (x2 - x1) * (py - y2)) / den
                    l1 = ((y2 - y0) * (px - x2) + (x0 - x2) * (py - y2)) / den
                    l2 = 1 - l0 - l1
                    if l0 < -.002 or l1 < -.002 or l2 < -.002:
                        continue
                    d = l0 * sc[0][2] + l1 * sc[1][2] + l2 * sc[2][2]
                    idx = py * S + px
                    if d <= zb[idx]:
                        continue
                    zb[idx] = d
                    q = idx * 4
                    if grey is not None:
                        buf[q:q + 3] = grey
                        continue
                    u = l0 * uv[0][0] + l1 * uv[1][0] + l2 * uv[2][0]
                    v = l0 * uv[0][1] + l1 * uv[1][1] + l2 * uv[2][1]
                    o = ((int((1 - v) * TH) % TH) * TW + (int(u * TW) % TW)) * 4
                    buf[q:q + 3] = TEX[o:o + 3]
    return buf


def label(buf, W, x, y, text, scale=2, col=(235, 225, 180)):
    for ch in text:
        g = FONT.get(ch, FONT[" "])
        for ry in range(5):
            for rx in range(3):
                if g[ry][rx] != "1":
                    continue
                for sy in range(scale):
                    for sx in range(scale):
                        px, py = x + rx * scale + sx, y + ry * scale + sy
                        o = (py * W + px) * 4
                        if 0 <= o < len(buf) - 4:
                            buf[o:o + 3] = bytes(col)
        x += 4 * scale


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    argv = sys.argv[1:]
    size = 132
    if "--size" in argv:
        i = argv.index("--size")
        size = int(argv[i + 1])
        del argv[i:i + 2]
    sys.argv = [sys.argv[0]] + argv
    out = sys.argv[1]
    verts, uvs, groups = load()
    tex = read_png(os.path.join(R, "texpage-0.png"))

    if len(sys.argv) > 2 and sys.argv[2] == "--ids":
        ids = [int(x) for x in sys.argv[3].split(",")]
        cols = int(sys.argv[4]) if len(sys.argv) > 4 else 6
    else:
        first = int(sys.argv[2]) if len(sys.argv) > 2 else 100
        last = int(sys.argv[3]) if len(sys.argv) > 3 else 199
        cols = int(sys.argv[4]) if len(sys.argv) > 4 else 12
        ids = [n for n in range(first, last + 1)
               if ("obj%03d" % n) in groups]

    S, PAD, LBL = size, 3, 14
    rows = (len(ids) + cols - 1) // cols
    W = cols * (S + PAD) + PAD
    H = rows * (S + LBL + PAD) + PAD
    sheet = bytearray(W * H * 4)
    for i in range(W * H):
        sheet[i * 4:i * 4 + 4] = bytes((14, 14, 18, 255))

    done = 0
    for i, n in enumerate(ids):
        nm = "obj%03d" % n
        b = render(nm, S, verts, uvs, groups, tex)
        if b is None:
            continue
        done += 1
        bx = PAD + (i % cols) * (S + PAD)
        by = PAD + (i // cols) * (S + LBL + PAD)
        for y in range(S):
            o = ((by + y) * W + bx) * 4
            sheet[o:o + S * 4] = b[y * S * 4:(y + 1) * S * 4]
        label(sheet, W, bx + 3, by + S + 2, str(n), 2)
    write_png(out, W, H, bytes(sheet))
    print("%s: %d models, %dx%d" % (out, done, W, H))
    return 0


if __name__ == "__main__":
    sys.exit(main())
