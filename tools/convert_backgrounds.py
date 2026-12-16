#!/usr/bin/env python3
"""Convert Populous full-screen backdrops and sky textures.

    tools/convert_backgrounds.py <extracted-game-dir> [out-dir]

All the backdrops are raw headerless 8-bit palette-indexed rasters. The whole
puzzle is WHICH palette — the wrong one gives structurally-correct but
wrong-coloured or noisy output, which is easy to mistake for a decode. Pairings
here are the verified ones from docs/formats/backgrounds.md.

Writes into gamedata/backgrounds/:
  menu_main.png       fenew/Febackg1.dat   640x480, THE main-menu art
  menu_multi.png      fenew/feMDbackg1.dat 640x480, multiplayer menu art
  menu_wall.png       fenew/febackg0.dat   640x480, plain cave-wall layer
  level_select.png    plsbackg.dat         640x480, firelit petroglyph wall
  glow.png            ISL_BACK.DAT         640x480, golden gradient plate
  globe_base.png      GLOBEBAK.DAT         640x480, flat ocean disc on black
  clouds_tile.png     MOONBAK.DAT          640x200 greyscale, tiles both axes
  sky_<x>.png         sky0-<x>.dat         512x512, seamlessly tiling clouds
  dsky_<x>_1.png      d3d/DSky0-<x>1.PNG   512x512 RGBA cloud layer (drawn 1st)
  dsky_<x>_2.png      d3d/Dsky0-<x>2.PNG   512x512 RGBA cloud layer (drawn 2nd)
  dsky_<x>_b.png      d3d/Dsky0-<x>b.PNG   128x128 base gradient (stretched)
  sky_fade_<x>.png    fade0-<x>.dat + pal0-<x>.dat   256x64, the FADE table
                      resolved to colours: texel (c, L) = pal[fade[L][c]]
  backgrounds.json    manifest

sky_fade_<x>.png is what the software build's LIGHTNING SKY remaps the sky
through (popTB.exe 0x4c4e70 sets a fade row in 0x599ed0 and the cloud
rasteriser reads `[0x957078 + row + texel]` at 0x4dd83a while 0x599ecc is set;
docs/formats/lightning.md "The storm sky"). Row 32 is the identity in every
theme, so the image's row 32 IS the palette — the shader finds a pixel's
palette entry on that row and reads its stormy colour from row L.

sky0-*.dat is the trap: its bytes are 0..15 offsets into a 16-entry ramp at
palette entries 112..127, NOT direct palette indices. And sky0-0.dat is not a
sky at all — it is a byte-identical copy of ISL_BACK.DAT, 640x480. Iterating
sky0-0..z with one loop produces garbage on the first file.

The dsky_* set is the DIRECT3D build's sky, which is what the GOG install
actually runs: a base gradient stretched over the sky band with one or two
alpha cloud layers mapped over it (D3DPopTB.exe 0x524a30 / 0x517420 —
render/SkyBackdrop.gd has the decode). Those files ship as lossless PNGs in
exactly the form the renderer wants, so the conversion is a CHECKED copy: parse
IHDR, assert the geometry and colour type, copy the bytes. The install's own
naming is inconsistent in case (DSkY0-v1.PNG, DSky0-x1.png), hence _find.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import (level_themes, load_indexed_image, load_palette,  # noqa: E402
                     write_png)

W, H = 640, 480
SKY_W = SKY_H = 512
SKY_BASE = 112          # sky bytes are offsets into the ramp at palette[112..127]
MOON_W, MOON_H = 640, 200
FADE_ROWS = 64          # fade0-<x>.dat: 64 brightness rows x 256 palette entries

# (out name, source path relative to <game>, palette path, w, h, palette base)
BACKDROPS = [
    ("menu_main",    "data/fenew/Febackg1.dat",   "data/fenew/fepal1.dat", W, H, 0),
    ("menu_multi",   "data/fenew/feMDbackg1.dat", "data/fenew/fepal1.dat", W, H, 0),
    ("menu_wall",    "data/fenew/febackg0.dat",   "data/fenew/fepal0.dat", W, H, 0),
    ("level_select", "data/plsbackg.dat",         "data/plspl0-0.dat",     W, H, 0),
    ("glow",         "data/ISL_BACK.DAT",         "data/pal0-0.dat",       W, H, 0),
    ("globe_base",   "data/GLOBEBAK.DAT",         "data/pal0-0.dat",       W, H, 0),
    ("title",        "data/BACKPIC.DAT",          "data/BACKPAL.DAT",      W, H, 0),
]

# Skies worth shipping: day, overcast, pink dusk, cirrus, and the starry night.
# Which sky sheets to emit: one per theme a shipped level asks for, read from
# the level headers (popdata.level_themes — byte +96 of levl####.hdr). sky0 is
# one of the fourteen files the theme letter selects, so it follows the levels
# for the same reason the ground art does. "5" is kept as the crisp-cumulus
# sheet used for comparison shots; sky0-0 is skipped below (it is a 640x480 copy
# of ISL_BACK.DAT, not a tiling sky).
EXTRA_SKIES = ["5"]

# The D3D build's three sky files per theme, and the number of channels each is
# expected to have. Suffix order here is also DRAW order (0x524a30).
D3D_SKY = (("1", "cloud layer 1"), ("2", "cloud layer 2"), ("b", "base gradient"))
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


def png_header(path):
    """(width, height, bit_depth, colour_type) from a PNG's IHDR, or None.

    Deliberately strict: anything that is not a PNG whose first chunk is IHDR
    is refused rather than copied blind. A silently-copied non-image would look
    exactly like a working conversion until the renderer sampled it.
    """
    with open(path, "rb") as f:
        head = f.read(33)
    if len(head) < 33 or head[:8] != PNG_MAGIC or head[12:16] != b"IHDR":
        return None
    import struct
    ln = struct.unpack(">I", head[8:12])[0]
    if ln != 13:
        return None
    w, h, bd, ct = struct.unpack(">IIBB", head[16:26])
    if w == 0 or h == 0 or bd != 8 or ct not in (0, 2, 3, 4, 6):
        return None
    return w, h, bd, ct


def _find(game, rel):
    """Case-insensitive lookup — the GOG install mixes DATA/dat and Fe/fe."""
    p = os.path.join(game, rel)
    if os.path.exists(p):
        return p
    d, base = os.path.split(p)
    if not os.path.isdir(d):
        parent, want = os.path.split(d)
        if os.path.isdir(parent):
            for e in os.listdir(parent):
                if e.lower() == want.lower():
                    d = os.path.join(parent, e)
                    break
    if os.path.isdir(d):
        for e in os.listdir(d):
            if e.lower() == base.lower():
                return os.path.join(d, e)
    return None


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    dest = os.path.join(os.path.abspath(out), "backgrounds")
    os.makedirs(dest, exist_ok=True)

    manifest = {"backdrops": {}, "skies": {}, "note": (
        "sky_*.png tile seamlessly at 512x512; clouds_tile.png tiles in both "
        "axes at 640x200 and is an intensity map, not a palettised picture.")}

    for name, rel, pal_rel, w, h, base in BACKDROPS:
        src, pal_path = _find(game, rel), _find(game, pal_rel)
        if not src or not pal_path:
            print("skip %-13s missing %s" % (name, rel))
            continue
        pal = load_palette(pal_path)
        iw, ih, rgba = load_indexed_image(src, w, h, pal, base=base)
        write_png(os.path.join(dest, name + ".png"), iw, ih, rgba)
        manifest["backdrops"][name] = {
            "source": rel, "palette": pal_rel, "size": [iw, ih]}
        print("%-13s %dx%d  <- %s + %s"
              % (name + ".png", iw, ih, os.path.basename(rel), os.path.basename(pal_rel)))

    # MOONBAK: 256,000-byte buffer but only the first 128,000 (rows 0-199) hold
    # data, and the values are 32 intensity levels (64..95), not palette
    # indices. Emit it as greyscale so it can be used as an alpha/overlay.
    moon = _find(game, "data/MOONBAK.DAT")
    if moon:
        d = open(moon, "rb").read()
        lo, hi = min(d[:MOON_W * MOON_H]), max(d[:MOON_W * MOON_H])
        span = max(1, hi - lo)
        buf = bytearray(MOON_W * MOON_H * 4)
        for i in range(MOON_W * MOON_H):
            v = (d[i] - lo) * 255 // span
            buf[i * 4:i * 4 + 4] = bytes((v, v, v, 255))
        write_png(os.path.join(dest, "clouds_tile.png"), MOON_W, MOON_H, buf)
        manifest["backdrops"]["clouds_tile"] = {
            "source": "data/MOONBAK.DAT", "palette": None,
            "size": [MOON_W, MOON_H], "greyscale": True,
            "value_range": [lo, hi], "tiles": "both axes"}
        print("clouds_tile.png %dx%d  <- MOONBAK.DAT (intensity %d..%d, greyscale)"
              % (MOON_W, MOON_H, lo, hi))

    # `also=(out,)` matters: the shipped level set is what gamedata/ HOLDS, not
    # what the source install shipped — importing the expansion's maps brought
    # in themes 2 and k, which no level under the original install uses. Without
    # it those two silently lost their sky and fell back to the procedural one.
    # convert_landscape.py already does this; this converter did not.
    skies = sys.argv[3:] or level_themes(game, EXTRA_SKIES,
                                         also=(os.path.abspath(out),))
    for s in skies:
        if s == "0":
            print("skip sky 0: sky0-0.dat is a 640x480 copy of ISL_BACK.DAT, "
                  "not a tiling sky (emitted as glow.png)")
            continue
        src = _find(game, "data/sky0-%s.dat" % s)
        pal_path = _find(game, "data/pal0-%s.dat" % s)
        if not src or not pal_path:
            print("skip sky %s: missing file" % s)
            continue
        if os.path.getsize(src) != SKY_W * SKY_H:
            print("skip sky %s: %d bytes, expected %d"
                  % (s, os.path.getsize(src), SKY_W * SKY_H))
            continue
        pal = load_palette(pal_path)
        iw, ih, rgba = load_indexed_image(src, SKY_W, SKY_H, pal, base=SKY_BASE)
        write_png(os.path.join(dest, "sky_%s.png" % s), iw, ih, rgba)
        manifest["skies"][s] = {"source": "data/sky0-%s.dat" % s,
                                "palette": "data/pal0-%s.dat" % s,
                                "size": [iw, ih], "palette_base": SKY_BASE}
        print("sky_%s.png     %dx%d  <- sky0-%s.dat + pal0-%s.dat[%d + v]"
              % (s, iw, ih, s, s, SKY_BASE))

    # The FADE table per sky theme, resolved through its own palette, for the
    # software build's lightning sky (see the docstring). 64 rows x 256 entries.
    manifest["sky_fades"] = {}
    for s in skies:
        if s == "0":
            continue
        fsrc = _find(game, "data/fade0-%s.dat" % s)
        pal_path = _find(game, "data/pal0-%s.dat" % s)
        if not fsrc or not pal_path:
            print("skip sky_fade %s: missing file" % s)
            continue
        fade = open(fsrc, "rb").read()
        if len(fade) != FADE_ROWS * 256:
            print("skip sky_fade %s: %d bytes, expected %d"
                  % (s, len(fade), FADE_ROWS * 256))
            continue
        pal = load_palette(pal_path)
        buf = bytearray(256 * FADE_ROWS * 4)
        for i, e in enumerate(fade):
            r, g, b = pal[e]
            buf[i * 4:i * 4 + 4] = bytes((r, g, b, 255))
        write_png(os.path.join(dest, "sky_fade_%s.png" % s), 256, FADE_ROWS, buf)
        manifest["sky_fades"][s] = {"source": "data/fade0-%s.dat" % s,
                                    "palette": "data/pal0-%s.dat" % s,
                                    "size": [256, FADE_ROWS], "identity_row": 32}
        print("sky_fade_%s.png 256x%d <- fade0-%s.dat via pal0-%s.dat"
              % (s, FADE_ROWS, s, s))

    # The D3D build's sky art, per theme. Same theme list as above: what has to
    # be shipped is what a shipped level can ask for.
    manifest["d3d_skies"] = {}
    for s in skies:
        if s == "0":
            continue
        got = {}
        for suffix, what in D3D_SKY:
            src = _find(game, "data/d3d/DSky0-%s%s.PNG" % (s, suffix))
            if not src:
                continue
            info = png_header(src)
            if info is None:
                print("skip dsky %s%s: %s is not an 8-bit PNG"
                      % (s, suffix, os.path.basename(src)))
                continue
            w, h, bd, ct = info
            name = "dsky_%s_%s.png" % (s, suffix)
            with open(src, "rb") as fi, open(os.path.join(dest, name), "wb") as fo:
                fo.write(fi.read())
            # The name as asked for, not as found: theme b's files are really DSky0-B*,
            # which only a case-sensitive disk (Linux) reports.
            got[suffix] = {"source": "data/d3d/DSky0-%s%s.PNG" % (s, suffix),
                           "size": [w, h], "colour_type": ct, "role": what}
        if got:
            manifest["d3d_skies"][s] = got
            print("dsky_%s_*.png  %s  <- data/d3d/DSky0-%s{1,2,b}.PNG"
                  % (s, ", ".join("%s=%dx%d/ct%d"
                                  % (k, v["size"][0], v["size"][1], v["colour_type"])
                                  for k, v in sorted(got.items())), s))

    # The D3D sky's LENS: data/skylens.dat, 26 rows x 81 columns x (int32 L,
    # int32 F) 16.16 pairs, the pinhole view of a flat ceiling that
    # D3DPopTB.exe rotates (0x523720) and bilerps at 31 mesh points (0x517310).
    # A raw copy: the runtime (render/SkyBackdrop.gd) does the engine's
    # integer maths itself. docs/rendering.md "The D3D sky".
    lens = _find(game, "data/skylens.dat")
    if lens:
        raw = open(lens, "rb").read()
        if len(raw) == 26 * 81 * 8:
            with open(os.path.join(dest, "skylens.bin"), "wb") as f:
                f.write(raw)
            manifest["skylens"] = {"source": "data/skylens.dat",
                                   "rows": 26, "cols": 81,
                                   "entry": "int32 L, int32 F (16.16), row-major"}
            print("skylens.bin   26x81 (L,F)  <- skylens.dat")
        else:
            print("skip skylens: %d bytes, expected %d" % (len(raw), 26 * 81 * 8))

    with open(os.path.join(dest, "backgrounds.json"), "w") as f:
        json.dump(manifest, f, indent=1)
    print("manifest: %d backdrops, %d skies -> %s"
          % (len(manifest["backdrops"]), len(manifest["skies"]), dest))
    return 0


if __name__ == "__main__":
    sys.exit(main())
