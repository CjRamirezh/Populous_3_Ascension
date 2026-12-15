#!/usr/bin/env python3
"""Convert the effects / HUD-icon sprite banks.

    tools/convert_effects.py <extracted-game-dir> [out-dir]

data/hfx0-0.dat is a plain 'PSFB' bank, byte-identical in format to
HSPR0-0.DAT. Despite living among the sky files it is the EFFECTS AND HUD ICON
bank: 100x100 explosion / crater / shockwave animation frames, flame loops, and
the spell-icon set with captions rendered into the sprites.

data/HFX20-0.DAT is a parallel effect set stored headerless, with its directory
split out into HFX20-0.TAB (342 records of 6 bytes). Its 132 100x100 records
match hfx0-0's 132 100x100 sprites one for one.

Writes into gamedata/effects/:
  effects.png / effects.json   shelf-packed atlas of hfx0-0 + rect manifest
  glyphs/*.png                 93 x 28x25 spell glyphs (gold lit / purple unlit)
  captions/*.png               54 x 55x25 captioned plates (PORTAL, SABOTAGE,
                               DISGUISE, PREACH, IN, OUT)
  frames_100/*.png             132 x 100x100 blast/crater animation frames
  hfx20.png                    atlas of the second, headerless effect bank
  sheet_glyphs.png / sheet_captions.png / sheet_frames.png / sheet_hfx20.png

On palettes — the bank splits in two, and this matters:
  * The 28x25 spell GLYPHS and the 55x25 captioned plates use only palette
    indices >= 128, the region that is byte-identical in all 36 pal0-* files.
    They therefore look the same in every world, and pal0-0 is definitively
    correct for them.
  * The 100x100 and 81x68 blast/crater frames use only indices < 128, the
    theme-dependent region, so they RECOLOUR per world by design. Rendered
    under any pal0-* they read as a crater/scorch decal in that world's own
    earth colours — never as fire. Emit them per theme if faithful colour
    matters. See docs/formats/sky-effects.md.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import (ALPHA_TARGETS, SpriteBank, TabSpriteBank,  # noqa: E402
                     load_palette, write_png)

ATLAS_W = 1024
PAD = 1
GLYPH_SIZE = (28, 25)       # spell glyphs, gold (lit) and purple (unlit)
CAPTION_SIZE = (55, 25)     # captioned plates: PORTAL, SABOTAGE, PREACH, IN/OUT
FRAME_SIZE = (100, 100)     # blast / crater / shockwave animation frames


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    dest = os.path.join(os.path.abspath(out), "effects")
    os.makedirs(dest, exist_ok=True)
    data = os.path.join(game, "data")

    pal = load_palette(os.path.join(data, "pal0-0.dat"))

    bank_path = os.path.join(data, "hfx0-0.dat")
    if not os.path.exists(bank_path):
        print("ERROR: %s not found" % bank_path, file=sys.stderr)
        return 1
    bank = SpriteBank(bank_path)
    sprites, fail = [], 0
    for i in range(len(bank)):
        try:
            w, h, rgba = bank.to_rgba(i, pal)
        except ValueError:
            fail += 1
            continue
        if w and h:
            sprites.append((i, w, h, rgba))
    print("hfx0-0.dat: %d/%d sprites decoded, %d failed"
          % (len(sprites), len(bank), fail))

    rects = _pack(dest, sprites, "effects")
    manifest = {"atlas": "effects.png", "source": "data/hfx0-0.dat",
                "palette": "data/pal0-0.dat", "rects": rects,
                "glyph_ids": [], "caption_ids": [], "frame_ids": [],
                # The atlas is RGB, but the effect frames' STORED BYTES are not
                # palette colours at all — they are AL0 row indices (see
                # docs/formats/sky-effects.md, "Effect sprites are AL0 rows").
                # Shipping the palette lets the renderer invert the lookup and
                # recover (tint block, step) per texel, which is the only way to
                # draw these frames correctly. 256 entries, from `palette` above.
                "palette_rgb": [list(c) for c in pal],
                "al0_targets": ALPHA_TARGETS,
                "palette_note": ("Glyphs and captions use palette indices >=128, "
                                 "identical in every pal0-*; the blast/crater "
                                 "frames use indices <128 and recolour per world. "
                                 "The 100x100 effect frames are AL0 ROW indices, "
                                 "not colours — see al0_targets and "
                                 "render/EffectSprites.gd.")}

    groups = [("glyphs", GLYPH_SIZE, "glyph", "glyph_ids"),
              ("captions", CAPTION_SIZE, "caption", "caption_ids"),
              ("frames_100", FRAME_SIZE, "frame", "frame_ids")]
    picked = {}
    for dirname, size, stem, key in groups:
        d = os.path.join(dest, dirname)
        os.makedirs(d, exist_ok=True)
        sel = [s for s in sprites if (s[1], s[2]) == size]
        for i, w, h, rgba in sel:
            write_png(os.path.join(d, "%s_%04d.png" % (stem, i)), w, h, rgba)
            manifest[key].append(i)
        picked[dirname] = sel
        print("%-10s %3d sprites of %dx%d -> %s/"
              % (dirname, len(sel), size[0], size[1], dirname))

    _sheet(os.path.join(dest, "sheet_glyphs.png"), picked["glyphs"], cols=12, scale=2)
    _sheet(os.path.join(dest, "sheet_captions.png"), picked["captions"], cols=8, scale=2)
    _sheet(os.path.join(dest, "sheet_frames.png"), picked["frames_100"][:48],
           cols=8, scale=1)

    # The second, headerless effect bank.
    tab_dat = os.path.join(data, "HFX20-0.DAT")
    if os.path.exists(tab_dat):
        tb = TabSpriteBank(tab_dat)
        got, bad = [], 0
        for i in range(len(tb)):
            try:
                w, h, rgba = tb.to_rgba(i, pal)
            except ValueError:
                bad += 1
                continue
            if w and h:
                got.append((i, w, h, rgba))
        print("HFX20-0.DAT: %d/%d records decoded, %d failed"
              % (len(got), len(tb), bad))
        manifest["hfx20"] = {"source": "data/HFX20-0.DAT",
                             "table": "data/HFX20-0.TAB",
                             "records": len(tb), "decoded": len(got),
                             "atlas": "hfx20.png",
                             "rects": _pack(dest, got, "hfx20")}
        _sheet(os.path.join(dest, "sheet_hfx20.png"), got[:48], cols=8, scale=1)

    with open(os.path.join(dest, "effects.json"), "w") as f:
        json.dump(manifest, f)
    print("manifest: %s" % os.path.join(dest, "effects.json"))
    print("LOOK at sheet_glyphs.png and sheet_captions.png before using any of it.")
    return 0


def _pack(dest, sprites, name):
    """Shelf pack tallest-first, same convention as convert_sprites.py."""
    order = sorted(sprites, key=lambda s: -s[2])
    rects, x, y, shelf = {}, 0, 0, 0
    for idx, w, h, _ in order:
        if x + w + PAD > ATLAS_W:
            x = 0
            y += shelf + PAD
            shelf = 0
        rects[idx] = (x, y, w, h)
        x += w + PAD
        shelf = max(shelf, h)
    atlas_h = y + shelf + PAD
    atlas = bytearray(ATLAS_W * atlas_h * 4)
    for idx, w, h, rgba in order:
        px, py, _, _ = rects[idx]
        for yy in range(h):
            d = ((py + yy) * ATLAS_W + px) * 4
            s = yy * w * 4
            atlas[d:d + w * 4] = rgba[s:s + w * 4]
    write_png(os.path.join(dest, "%s.png" % name), ATLAS_W, atlas_h, atlas)
    print("%s.png: %dx%d, %d rects" % (name, ATLAS_W, atlas_h, len(rects)))
    return {str(k): list(v) for k, v in sorted(rects.items())}


def _sheet(path, sprites, cols=8, scale=2):
    if not sprites:
        return
    cw = max(s[1] for s in sprites) * scale + 4
    ch = max(s[2] for s in sprites) * scale + 4
    rows = (len(sprites) + cols - 1) // cols
    W, H = cols * cw, rows * ch
    buf = bytearray(W * H * 4)
    for i in range(W * H):
        buf[i * 4:i * 4 + 4] = bytes((40, 40, 48, 255))
    for n, (_, w, h, rgba) in enumerate(sprites):
        ox = (n % cols) * cw + 2
        oy = (n // cols) * ch + 2
        for y in range(h):
            for x in range(w):
                s = (y * w + x) * 4
                if rgba[s + 3] == 0:
                    continue
                for dy in range(scale):
                    for dx in range(scale):
                        d = ((oy + y * scale + dy) * W + ox + x * scale + dx) * 4
                        buf[d:d + 4] = rgba[s:s + 4]
    write_png(path, W, H, buf)
    print("preview: %s (%d sprites)" % (path, len(sprites)))


if __name__ == "__main__":
    sys.exit(main())
