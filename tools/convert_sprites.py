#!/usr/bin/env python3
"""Convert a Populous HSPR sprite bank into a Godot-ready atlas + manifest.

    tools/convert_sprites.py <extracted-game-dir> [out-dir]

Reads <game>/data/HSPR0-0.DAT and <game>/data/pal0-0.dat, decodes every sprite,
shelf-packs them into a single RGBA atlas PNG, and writes a JSON manifest of
sprite rects. Output goes to gamedata/ (gitignored) by default.

Also writes preview_sprites.png — a contact sheet for eyeballing the result.
Never skip looking at it; a silently wrong palette or transparency index
produces a plausible-looking atlas of garbage.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import SpriteBank, TabSpriteBank, load_palette, write_png  # noqa: E402

ATLAS_W = 2048
PAD = 1  # transparent gutter, stops bilinear filtering bleeding between sprites


def blit(dst, dst_w, x0, y0, src, sw, sh):
    for y in range(sh):
        d = ((y0 + y) * dst_w + x0) * 4
        s = y * sw * 4
        dst[d:d + sw * 4] = src[s:s + sw * 4]


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    out = os.path.abspath(out)
    os.makedirs(out, exist_ok=True)

    bank_path = os.path.join(game, "data", "HSPR0-0.DAT")
    pal_path = os.path.join(game, "data", "pal0-0.dat")
    for p in (bank_path, pal_path):
        if not os.path.exists(p):
            print("ERROR: missing %s" % p, file=sys.stderr)
            return 1

    pal = load_palette(pal_path)
    bank = SpriteBank(bank_path)
    print("bank: %d sprites" % len(bank))

    # Decode everything first so packing knows the real sizes.
    sprites = []   # (index, w, h, rgba)
    failures = 0
    for i in range(len(bank)):
        try:
            w, h, rgba = bank.to_rgba(i, pal)
        except ValueError as e:
            failures += 1
            continue
        if w and h:
            sprites.append((i, w, h, rgba))
    print("decoded %d sprites, %d failures" % (len(sprites), failures))
    if failures:
        print("WARNING: %d sprites failed to decode" % failures, file=sys.stderr)

    # Shelf pack, tallest first, so shelves stay tight.
    order = sorted(sprites, key=lambda s: -s[2])
    rects = {}
    x = y = shelf_h = 0
    for idx, w, h, _ in order:
        if x + w + PAD > ATLAS_W:
            x = 0
            y += shelf_h + PAD
            shelf_h = 0
        rects[idx] = (x, y, w, h)
        x += w + PAD
        shelf_h = max(shelf_h, h)
    atlas_h = y + shelf_h + PAD

    atlas = bytearray(ATLAS_W * atlas_h * 4)
    for idx, w, h, rgba in order:
        px, py, _, _ = rects[idx]
        blit(atlas, ATLAS_W, px, py, rgba, w, h)

    atlas_path = os.path.join(out, "sprites.png")
    write_png(atlas_path, ATLAS_W, atlas_h, atlas)
    print("atlas: %s (%dx%d)" % (atlas_path, ATLAS_W, atlas_h))

    manifest = {
        "atlas": "sprites.png",
        "atlas_size": [ATLAS_W, atlas_h],
        "source": os.path.basename(bank_path),
        "palette": os.path.basename(pal_path),
        # sprite id -> [x, y, w, h] in atlas pixels
        "rects": {str(k): list(v) for k, v in sorted(rects.items())},
    }
    man_path = os.path.join(out, "sprites.json")
    with open(man_path, "w") as f:
        json.dump(manifest, f)
    print("manifest: %s (%d rects)" % (man_path, len(rects)))

    _preview(out, sprites)
    _convert_hspr01(game, out, pal)
    return 0


def _convert_hspr01(game, out, pal):
    """The supplemental HSPR0-1 bank: headerless RLE + 16-byte-record TAB.

    187 sprites — burning/hatted walkers, flags, a demon rock band (two
    guitarists + a singer in two jackets), buffalo, numbered marker rings
    and props. Apparently cut/leftover content: no shipped EXE names this
    file, and TCRF's cut-content page does not document it. The decode is
    exact, so it ships alongside the main atlas as hspr01.png/json."""
    dat = os.path.join(game, "data", "HSPR0-1.DAT")
    if not os.path.exists(dat):
        print("WARNING: no HSPR0-1.DAT, skipping supplemental bank")
        return
    bank = TabSpriteBank(dat, rec=16)
    sprites = []
    for i in range(len(bank)):
        w, h, rgba = bank.to_rgba(i, pal)
        if w and h:
            sprites.append((i, w, h, rgba))

    order = sorted(sprites, key=lambda s: -s[2])
    aw = 512
    rects = {}
    x = y = shelf_h = 0
    for idx, w, h, _ in order:
        if x + w + PAD > aw:
            x, y, shelf_h = 0, y + shelf_h + PAD, 0
        rects[idx] = (x, y, w, h)
        x += w + PAD
        shelf_h = max(shelf_h, h)
    ah = y + shelf_h + PAD
    atlas = bytearray(aw * ah * 4)
    for idx, w, h, rgba in order:
        px, py, _, _ = rects[idx]
        blit(atlas, aw, px, py, rgba, w, h)
    write_png(os.path.join(out, "hspr01.png"), aw, ah, atlas)
    manifest = {
        "atlas": "hspr01.png",
        "atlas_size": [aw, ah],
        "source": "HSPR0-1.DAT",
        "rects": {str(k): list(v) for k, v in sorted(rects.items())},
    }
    with open(os.path.join(out, "hspr01.json"), "w") as f:
        json.dump(manifest, f)
    print("supplemental bank: hspr01.png (%d sprites)" % len(rects))


def _preview(out, sprites, cols=32, cell=52, count=512, stride=7):
    """Contact sheet of a sample spread across the bank, on a mid-grey
    background so both dark and light sprites are visible."""
    picked = sprites[::stride][:count]
    rows = (len(picked) + cols - 1) // cols
    W, H = cols * cell, rows * cell
    buf = bytearray(W * H * 4)
    for i in range(W * H):
        buf[i * 4:i * 4 + 4] = bytes((70, 70, 78, 255))
    for n, (idx, w, h, rgba) in enumerate(picked):
        cx = (n % cols) * cell + (cell - min(w, cell)) // 2
        cy = (n // cols) * cell + (cell - min(h, cell)) // 2
        for y in range(min(h, cell)):
            for xx in range(min(w, cell)):
                s = (y * w + xx) * 4
                if rgba[s + 3] == 0:
                    continue
                d = ((cy + y) * W + cx + xx) * 4
                buf[d:d + 4] = rgba[s:s + 4]
    p = os.path.join(out, "preview_sprites.png")
    write_png(p, W, H, buf)
    print("preview: %s (%d of %d sprites)" % (p, len(picked), len(sprites)))


if __name__ == "__main__":
    sys.exit(main())
