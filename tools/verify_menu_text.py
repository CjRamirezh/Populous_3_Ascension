#!/usr/bin/env python3
"""Hold the decoded in-game menu text path to the retail 1.02 capture.

    tools/verify_menu_text.py [game_dir] [--theme c] [--selftest-only]

docs/formats/menu-system.md §5. The decode says that with the menu open in a
level, popTB.exe's text pass FUN_0040ab40 draws slot 2's normal font (FE font
6) from IN-GAME font 9 (data/f00t9-0.dat, [0x865168 + 4*9]) with render flag
0x10, and the 8-bit blitter FUN_00566760 writes `*dst = T[(*dst << 8) | src]`
through the level's ghost0-<theme> table (34% background, 66% text). This
tool PREDICTS the capture from that and nothing else:

  1. The capture (`populous_menu_screenshots/v102_popTB/`, 640x480 upscaled
     4.5 x 3.754 bilinear by cnc-ddraw) is sampled back to 640x480 at source
     pixel centres.
  2. The background under the pause menu's text is taken from the OTHER
     capture (Options -> Graphics) of the same frozen frame, snapped to the
     level palette, wherever that capture has no text of its own.
  3. The prediction is rendered by RUNNING THE ENGINE'S OWN BLITTER: popTB.exe's
     FUN_00566760 in Unicorn (tools/x86_oracle.py), on an 8-bit frame holding
     those background indices, with ghost0-<theme> as its table, flag 0x10,
     and f00t9's glyphs at the decoded layout (x = 320 - w/2, y = fy*480>>16).
     No reading of the blend is assumed; a numpy restatement of it is checked
     against the engine's output pixel for pixel, as a test of the reading.
  4. Every model is pushed through the capture's own pipeline (bilinear up to
     2880x1802, centre sampling back) before it is compared — CLAUDE.md: make
     both sides suffer the artefact — and the same pipeline run on the
     background alone is the CONTROL that says what zero looks like.

Rival models scored the same way: the opaque glyph, 34% text (flag 8), a
linear 2/3 alpha (what D3D draws and what we render), and the three palettes
the front-end cut (FEFT33WE) was once read through (fe / 0 / level), at 2/3.

SELFTEST (runs first, every time): synthesise a "capture" from the OPAQUE
model through the same pipeline and confirm the scorer ranks opaque first and
the ghost model behind it — a scorer that always crowns the ghost model would
be a false witness.
"""
import json
import os
import struct
import sys

import numpy as np
from PIL import Image
from scipy.ndimage import binary_dilation

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
from popdata import SpriteBank, load_palette        # noqa: E402

CAPS = os.path.join(ROOT, 'populous_menu_screenshots', 'v102_popTB')
PAUSE_CAP = os.path.join(CAPS, 'level1_pause_menu.png')
OPTS_CAP = os.path.join(CAPS, 'level1_options_graphics.png')
W, H = 640, 480
BLIT_VA = 0x00566760            # popTB.exe 8-bit sprite blit
# Its globals (copied from the draw context by FUN_00514b20):
G_PITCH, G_CLIP_W, G_CLIP_H = 0x973618, 0x97361c, 0x973620
G_FLAGS, G_BUF, G_TABLE = 0x973624, 0x973628, 0x97362c
G_ORG_X, G_ORG_Y = 0x973638, 0x97363c
FLAG_GHOST_TEXT = 0x10          # FUN_0040ab40: fonts 1 and 6 in a level


def reconstruct(path):
    im = np.asarray(Image.open(path).convert('RGB')).astype(int)
    h, w = im.shape[:2]
    xs = ((np.arange(W) + 0.5) * (w / W)).astype(int)
    ys = ((np.arange(H) + 0.5) * (h / H)).astype(int)
    return im[ys][:, xs], (w, h), xs, ys


def through_pipeline(frame, size, xs, ys):
    up = Image.fromarray(np.clip(frame, 0, 255).astype(np.uint8)).resize(size, Image.BILINEAR)
    return np.asarray(up).astype(int)[ys][:, xs]


def snap(img, pal):
    flat = img.reshape(-1, 3)
    d2 = ((flat[:, None, :] - pal[None, :, :]) ** 2).sum(2)
    return d2.argmin(1).reshape(img.shape[:2])


def layout(menus, bank):
    """[(text, x, y)] for menu 16's buttons at 640x480 (FUN_004fe730)."""
    m16 = [m for m in menus['menus'] if m['index'] == 16][0]
    out = []
    for it in m16['items']:
        if it.get('type') in (4, 5):
            w = sum(bank.entries[min(max(ord(c) - 32, 0), len(bank) - 1)][0] for c in it['text'])
            out.append((it['text'], (W >> 1) - (w >> 1), it['fy'] * H >> 16))
    return out


def glyph_mask(bank, items):
    m = np.zeros((H, W), int)
    for text, x, y in items:
        for c in text:
            g = min(max(ord(c) - 32, 0), len(bank) - 1)
            gw, gh, px = bank.decode(g)
            if px is not None:
                a = np.frombuffer(bytes(px), np.uint8).reshape(gh, gw)
                sub = m[y:y + gh, x:x + gw]
                aa = a[:sub.shape[0], :sub.shape[1]]
                sub[aa > 0] = aa[aa > 0]
            x += bank.entries[g][0]
    return m


def engine_blit(game, bank_path, items, bg_idx, table, flags):
    """Run popTB.exe's FUN_00566760 over an 8-bit frame. Returns the frame."""
    from x86_oracle import Oracle, RET_SENTINEL, STACK, STACK_SIZE
    from unicorn.x86_const import UC_X86_REG_ESP
    o = Oracle(exe=os.path.join(game, 'popTB.exe'), game_dir=game, constants=False)
    raw = open(bank_path, 'rb').read()
    data = o.alloc(len(raw))
    o.uc.mem_write(data, raw)
    bank = SpriteBank(bank_path)
    buf = o.alloc(W * H)
    o.uc.mem_write(buf, bytes(bg_idx.astype(np.uint8).ravel()))
    tab = o.alloc(65536)
    o.uc.mem_write(tab, table)
    ent = o.alloc(8)
    for addr, v in ((G_PITCH, W), (G_CLIP_W, W), (G_CLIP_H, H), (G_FLAGS, flags),
                    (G_BUF, buf), (G_TABLE, tab), (G_ORG_X, 0), (G_ORG_Y, 0)):
        o.write(addr, 4, v)
    # The routine ends in a computed jump table the oracle's body walker does
    # not follow, so fence it by address range instead: all of it is one
    # hand-written blitter (0x566760 .. its tables at 0x56b368).
    fence = range(BLIT_VA, 0x0056b368)
    for text, x, y in items:
        for c in text:
            g = min(max(ord(c) - 32, 0), len(bank) - 1)
            w, h, off = bank.entries[g]
            if w and h:
                o.uc.mem_write(ent, struct.pack('<IHH', data + off, w, h))
                esp = STACK + STACK_SIZE - 0x100
                o.write(esp - 4, 4, ent)
                o.write(esp - 8, 4, y)
                o.write(esp - 12, 4, x)
                o.write(esp - 16, 4, RET_SENTINEL)
                o.uc.reg_write(UC_X86_REG_ESP, esp - 16)
                o._run(BLIT_VA, RET_SENTINEL, fence, {}, False, 2_000_000)
            x += w
    return np.frombuffer(bytes(o.uc.mem_read(buf, W * H)), np.uint8).reshape(H, W).astype(int)


def score(models, cap, valid, size, xs, ys):
    """MAE / RMS / mean colour of each model frame, through the capture
    pipeline, over the `valid` pixels."""
    out = []
    for name, fr in models:
        pr = through_pipeline(fr, size, xs, ys)
        e = np.abs(pr - cap)[valid]
        out.append((e.mean(), np.sqrt((e ** 2).mean()), name, pr[valid].mean(0)))
    return sorted(out)


def main(argv):
    args = [a for a in argv[1:] if not a.startswith('--')]
    game = args[0] if args else os.path.join(ROOT, 'oldgamefiles', 'extracted')
    theme = 'c'
    if '--theme' in argv:
        theme = argv[argv.index('--theme') + 1]
    data = os.path.join(game, 'data')
    pal = np.array(load_palette(os.path.join(data, 'pal0-%s.dat' % theme)))
    table = open(os.path.join(data, 'ghost0-%s.dat' % theme), 'rb').read()
    ghost = np.frombuffer(table, np.uint8)
    menus = json.load(open(os.path.join(ROOT, 'gamedata', 'menus.json')))
    ig = menus['ingame_fonts']['by_fe_font']['6']
    bank_path = os.path.join(data, menus['ingame_fonts']['files'][str(ig['font'])])
    bank = SpriteBank(bank_path)
    items = layout(menus, bank)
    glyph = glyph_mask(bank, items)

    cap, size, xs, ys = reconstruct(PAUSE_CAP)
    other, _, _, _ = reconstruct(OPTS_CAP)
    bg = snap(other, pal)
    bgrgb = pal[bg]
    # Valid: a glyph pixel whose background the Options capture really shows.
    # Its own text is found where the two captures differ away from the pause
    # glyphs; each such row band is fenced out across its whole x extent, and
    # the Back row (identical text in both captures) is dropped.
    differ = np.abs(cap - other).sum(2) > 24
    opt_only = differ & ~binary_dilation(glyph > 0, iterations=2)
    bad = np.zeros_like(opt_only)
    rows = np.where(opt_only.sum(1) > 2)[0]
    for band in np.split(rows, np.where(np.diff(rows) > 1)[0] + 1):
        if len(band):
            xx = np.where(opt_only[band[0]:band[-1] + 1].any(0))[0]
            bad[max(0, band[0] - 3):band[-1] + 4, max(0, xx.min() - 4):xx.max() + 5] = True
    valid = (glyph > 0) & ~bad
    valid[440:] = False
    print('theme %s; %d glyph pixels, %d with a visible background'
          % (theme, (glyph > 0).sum(), valid.sum()))

    # The engine's own blit, and the numpy restatement of the reading.
    eng = engine_blit(game, bank_path, items, bg, table, FLAG_GHOST_TEXT)
    mine = bg.copy()
    sel = glyph > 0
    mine[sel] = ghost[(bg[sel] << 8) | glyph[sel]]
    agree = (eng == mine).mean()
    print('engine FUN_00566760 (flag 0x10) vs T[(dst<<8)|src]: %.4f of pixels agree' % agree)
    eng8 = engine_blit(game, bank_path, items, bg, table, 0x08)
    mine8 = bg.copy()
    mine8[sel] = ghost[(glyph[sel] << 8) | bg[sel]]
    print('engine FUN_00566760 (flag 0x08) vs T[(src<<8)|dst]: %.4f of pixels agree'
          % (eng8 == mine8).mean())

    fe_bank = SpriteBank(os.path.join(data, 'fenew', 'FEFT33WE.spr'))
    fe_glyph = glyph_mask(fe_bank, layout(menus, fe_bank))
    fepal = np.array(load_palette(os.path.join(data, 'fenew', 'fepal0.dat')))
    pal0 = np.array(load_palette(os.path.join(data, 'pal0-0.dat')))
    on = (glyph > 0)[..., None]
    fe_on = (fe_glyph > 0)[..., None]
    bgf = bgrgb.astype(float)
    models = [
        ('ENGINE: f00t9, flag 0x10 ghost (popTB blit)', pal[eng].astype(float)),
        ('f00t9 at linear 2/3 alpha (D3D, ours)', np.where(on, (2 * pal[glyph] + bgf) / 3.0, bgf)),
        ('f00t9, flag 8 ghost (34% text)', pal[eng8].astype(float)),
        ('f00t9 opaque', np.where(on, pal[glyph], bgf)),
    ]
    for key, p in (('fe', fepal), ('0', pal0), (theme, pal)):
        models.append(('FEFT33 through %s at 2/3 (the retired reading)' % key,
                       np.where(fe_on, (2 * p[fe_glyph] + bgf) / 3.0, bgf)))

    # --- SELFTEST first: a synthetic capture made from the OPAQUE model ---
    fake = through_pipeline(models[3][1], size, xs, ys)
    st = score(models[:4], fake, valid, size, xs, ys)
    ok = st[0][2] == 'f00t9 opaque'
    print('SELFTEST (capture synthesised from the opaque model): ranks %r first -> %s'
          % (st[0][2], 'ok' if ok else 'FAILED'))
    if not ok or '--selftest-only' in argv:
        return 0 if ok else 1

    res = score(models, cap, valid, size, xs, ys)
    print('%-52s %7s %7s  %s' % ('model (through the capture pipeline)', 'MAE', 'RMS', 'mean RGB'))
    for mae, rms, name, mean in res:
        print('%-52s %7.2f %7.2f  %s' % (name, mae, rms, np.round(mean, 1)))
    print('%-52s %7s %7s  %s' % ('capture', '', '', np.round(cap[valid].mean(0), 1)))
    # The control: the background alone through the pipeline, vs the Options
    # capture away from any text. Split by local contrast, because glyph pixels
    # are high-contrast and the pipeline's error grows with contrast.
    pr = through_pipeline(bgrgb.astype(float), size, xs, ys)
    clean = ~binary_dilation(differ, iterations=3)
    g = np.zeros((H, W))
    for dy, dx in ((0, 1), (1, 0), (0, -1), (-1, 0)):
        g = np.maximum(g, np.abs(np.roll(np.roll(bgrgb, dy, 0), dx, 1) - bgrgb).sum(2))
    for lo in (0, 200):
        s = clean & (g > lo)
        e = np.abs(pr - other)[s]
        print('CONTROL background only, local contrast > %3d (n=%6d): MAE %.2f RMS %.2f'
              % (lo, s.sum(), e.mean(), np.sqrt((e ** 2).mean())))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
