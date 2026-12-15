#!/usr/bin/env python3
"""Tests for tools/convert_cliff.py and the cliff0 half of engine_ground.py.

    tools/test_cliff.py

The checks that read only gamedata/ run everywhere; the ones that need
oldgamefiles/ skip cleanly, so a clean checkout still passes (CLAUDE.md rule 6,
and the same contract tools/test_unpack_expansion.py keeps).

WHAT IS BEING TESTED, AND WHAT IS NOT.

`cliff0[(cell+0xA) >> 2][bigf0 index]` splits into two claims:

  (a) the ROW OPERAND — that cell+0xA holds local relief 0..127 for terrain and
      burn intensity 128..255 for fire, and that the tile builder shifts it
      right by 2. That is a claim about the EXECUTABLE. It is tested here by
      the cross-binary scan at the bottom, and in GDScript by test_cell_relief.
  (b) the TABLE — that the file really is 64 rows of 128 index->index entries
      with the two halves meaning different things. Tested here from the
      committed asset alone.

The honest limit is stated in docs/formats/landscape.md and worth repeating:
nothing in cliff0's own bytes marks the boundary at exactly row 32. The data
shows a boundary; the executable is what puts it at 32.
"""

import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import read_png                                    # noqa: E402
import convert_cliff as C                                       # noqa: E402
import engine_ground as EG                                      # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
LAND = os.path.join(HERE, '..', 'gamedata', 'landscape')
# POP_GAME_DIR / POP_EXPANSION_DIR let the oldgamefiles-dependent checks run
# from a git WORKTREE, where oldgamefiles/ does not exist because it is not in
# git. Without them the checks skip, which is what a clean checkout wants.
GAME = os.environ.get('POP_GAME_DIR',
                      os.path.join(HERE, '..', 'oldgamefiles', 'extracted'))
EXPANSION = os.environ.get('POP_EXPANSION_DIR',
                           os.path.join(HERE, '..', 'oldgamefiles', 'expansion'))
THEMES = C.THEMES

# The shared fire ramp, named by earlier work in docs/formats/landscape.md.
# Not fitted here — palette entries 128..255 are byte-identical in every pal0-*
# and these are the glowing ones.
FIRE = set(range(134, 140)) | set(range(153, 157)) | set(range(242, 246))
BIGF_MAX_INDEX = 111        # bigf0 only emits the reserved BigFade region

_ran = [0]
_fails = []


def check(cond, msg):
    _ran[0] += 1
    if not cond:
        _fails.append(msg)
        print('  FAIL: %s' % msg)


def converted_themes():
    out = []
    for t in THEMES:
        p = os.path.join(LAND, 'cliff_%s.png' % t)
        if os.path.exists(p):
            out.append(t)
    return out


def load_table(theme):
    """The committed cliff_<x>.png as (rgb rows, index rows)."""
    w, h, px = read_png(os.path.join(LAND, 'cliff_%s.png' % theme))
    idx = [[px[(r * w + x) * 4 + 3] for x in range(w)] for r in range(h)]
    rgb = [[tuple(px[(r * w + x) * 4:(r * w + x) * 4 + 3]) for x in range(w)]
           for r in range(h)]
    return (w, h), rgb, idx


def test_geometry():
    ts = converted_themes()
    if not ts:
        print('  skip: no converted cliff0 tables')
        return
    check(len(ts) >= 20, 'cliff0 converted for the shipped themes (%d)' % len(ts))
    for t in ts:
        (w, h), _, _ = load_table(t)
        check((w, h) == (C.CLIFF_COLS, C.CLIFF_ROWS),
              'cliff_%s.png is %dx%d' % (t, C.CLIFF_COLS, C.CLIFF_ROWS))


def test_row0_is_the_identity():
    """Flat land is relief 1, 1 >> 2 is row 0, and row 0 must therefore leave
    the ground alone. If this ever fails, tools/verify_ground_colour.sh fails
    with it — the two assert the same thing from opposite ends."""
    ts = converted_themes()
    if not ts:
        print('  skip: no converted cliff0 tables')
        return
    for t in ts:
        _, _, idx = load_table(t)
        check(idx[0] == list(range(C.CLIFF_COLS)),
              'cliff_%s row 0 is the identity ramp' % t)


def test_relief_plateau():
    """Rows 1..15 are byte-identical to each other in every theme.

    Base rate: fourteen independent 128-byte rows matching is nil. Under the
    decode it is the obvious thing for an artist to author — relief 4..63 is
    gentle-to-moderate ground and gets one appearance, and only real cliffs
    (relief 64+) start the ramp. Under a plain 0..63 burn progression a
    fifteen-row dead zone at the start would be arbitrary.
    """
    ts = converted_themes()
    if not ts:
        print('  skip: no converted cliff0 tables')
        return
    n = 0
    for t in ts:
        _, _, idx = load_table(t)
        if all(idx[r] == idx[1] for r in range(2, 16)):
            n += 1
        # ...and the plateau ENDS at 16: row 16 differs in all but a few themes,
        # which is why the assertion above stops there.
    check(n == len(ts), 'rows 1-15 identical in every theme (%d/%d)' % (n, len(ts)))


def test_halves_differ_in_kind():
    """The burn half reaches the fire ramp; the relief half does not.

    This is the sharpest thing cliff0's own bytes say about having two halves,
    and it is palette-free and weighting-free. Measured worst case across the
    36 themes: 15 fire entries below row 32 against 467 above, of 3584 each.
    """
    ts = converted_themes()
    if not ts:
        print('  skip: no converted cliff0 tables')
        return
    worst_lo, worst_hi = 0, 1 << 30
    for t in ts:
        _, _, idx = load_table(t)
        lo = sum(1 for r in range(32) for x in range(BIGF_MAX_INDEX + 1)
                 if idx[r][x] in FIRE)
        hi = sum(1 for r in range(32, C.CLIFF_ROWS) for x in range(BIGF_MAX_INDEX + 1)
                 if idx[r][x] in FIRE)
        worst_lo = max(worst_lo, lo)
        worst_hi = min(worst_hi, hi)
        check(hi > lo * 20 and hi > 100,
              'cliff_%s: burn half reaches the fire ramp (%d) and the relief '
              'half does not (%d)' % (t, hi, lo))
    print('  worst case: %d fire entries below row 32, %d above (of 3584 each)'
          % (worst_lo, worst_hi))


def test_colour_is_a_function_of_the_index():
    """The RGB of cliff_<x>.png must be pal0-<x>[alpha]: same index, same
    colour. Catches a converter pairing a table with the wrong palette."""
    ts = converted_themes()
    if not ts:
        print('  skip: no converted cliff0 tables')
        return
    for t in ts:
        (w, h), rgb, idx = load_table(t)
        seen = {}
        bad = 0
        for r in range(h):
            for x in range(w):
                k = idx[r][x]
                if k in seen:
                    if seen[k] != rgb[r][x]:
                        bad += 1
                else:
                    seen[k] = rgb[r][x]
        check(bad == 0, 'cliff_%s: index -> colour is single-valued' % t)


def test_bigfade_index_channel():
    """bigf0's alpha is the index cliff0 remaps. It must stay in the BigFade
    region and be a consistent key for the colour beside it."""
    p = os.path.join(LAND, 'bigfade_0.png')
    if not os.path.exists(p):
        print('  skip: no converted bigf0 texture')
        return
    w, h, px = read_png(p)
    seen = {}
    out_of_region = 0
    bad = 0
    for i in range(0, w * h, 13):
        o = i * 4
        a = px[o + 3]
        if a > BIGF_MAX_INDEX:
            out_of_region += 1
        c = tuple(px[o:o + 3])
        if a in seen:
            if seen[a] != c:
                bad += 1
        else:
            seen[a] = c
    check(out_of_region == 0, 'bigf0 index channel stays within 0..111')
    check(bad == 0, 'bigf0 index -> colour is single-valued')
    check(len(seen) > 20, 'bigf0 index channel is not constant (%d)' % len(seen))


def test_engine_model_identity_at_row_zero():
    """engine_ground with the cliff table and relief 1 must equal engine_ground
    without it, to the last digit, at every altitude. This is the model half of
    the guarantee tools/verify_ground_colour.sh checks in the renderer."""
    theme = 'c'
    if not os.path.exists(os.path.join(LAND, 'cliff_%s.png' % theme)):
        print('  skip: no converted cliff0 table for theme %s' % theme)
        return
    big, disp, cliff = EG.load(theme)
    check(cliff is not None, 'engine_ground loads the cliff table')
    for alt in (0, 40, 220, 500, 1023):
        plain = EG.ground_rgb(big, disp, alt)
        for relief in (0, 1, 2, 3):
            got = EG.ground_rgb(big, disp, alt, cliff=cliff, relief=relief)
            check(got == plain,
                  'alt %d relief %d is identical to no remap' % (alt, relief))
    # ...and above the plateau it must MOVE, or the remap is not wired up.
    moved = max(abs(a - b) for a, b in
                zip(EG.ground_rgb(big, disp, 220, cliff=cliff, relief=127),
                    EG.ground_rgb(big, disp, 220)))
    check(moved > 5.0, 'relief 127 moves the colour (%.1f RGB units)' % moved)


def test_relief_field_stays_in_the_lower_half():
    """Over every committed level, the terrain's relief byte can never reach the
    burn half. The clamp guarantees it arithmetically; this checks the real
    heightmaps agree, and that the range is actually USED — a decode whose
    effect never fires is not a decode."""
    import glob
    gd = os.path.join(HERE, '..', 'gamedata')
    files = sorted(glob.glob(os.path.join(gd, 'levl*.dat')))
    if not files:
        print('  skip: no committed levels')
        return
    N = 128
    hist = [0] * 64
    for f in files:
        d = open(f, 'rb').read()
        alt = struct.unpack_from('<%dH' % (N * N), d, 0)
        for y in range(0, N, 3):          # stride 3: this is a census, not a proof
            for x in range(0, N, 3):
                mx, mn = -1, 1 << 30
                for dy in (-1, 0, 1):
                    row = ((y + dy) % N) * N
                    for dx in (-1, 0, 1):
                        a = alt[row + ((x + dx) % N)]
                        if a > mx:
                            mx = a
                        if a < mn:
                            mn = a
                v = 0 if mx == 0 else max(C.RELIEF_MIN,
                                          min(C.RELIEF_MAX, (mx - mn) >> C.RELIEF_SHIFT))
                hist[v >> C.CLIFF_SHIFT] += 1
    tot = sum(hist)
    top = sum(hist[32:])
    used = sum(hist[17:32])
    check(top == 0, 'no shipped level reaches the burn half (%d cells)' % top)
    check(used > 0, 'shipped levels DO reach the rows where cliff0 departs from '
                    'near-identity (%d cells, %.2f%%)' % (used, 100.0 * used / tot))
    print('  %d sampled cells over %d levels: %.1f%% row 0, %.2f%% rows 17-31'
          % (tot, len(files), 100.0 * hist[0] / tot, 100.0 * used / tot))


def test_converter_reproduces_the_committed_asset():
    """CLAUDE.md rule 3: everything in gamedata/ must come out of a checked-in
    script, byte for byte. Needs the extracted game; skips without it."""
    if not os.path.isdir(os.path.join(GAME, 'data')):
        print('  skip: %s not present' % GAME)
        return
    import tempfile
    ts = converted_themes()
    with tempfile.TemporaryDirectory() as tmp:
        n = 0
        for t in ts:
            entry = C.convert_theme(GAME, tmp, t)
            if entry is None:
                continue
            a = open(os.path.join(tmp, 'cliff_%s.png' % t), 'rb').read()
            b = open(os.path.join(LAND, 'cliff_%s.png' % t), 'rb').read()
            check(a == b, 'cliff_%s.png regenerates byte-identically' % t)
            n += 1
        check(n == len(ts), 'every committed table regenerates (%d/%d)' % (n, len(ts)))


def test_the_engine_sequence_is_in_every_shipped_binary():
    """The read came from D3DPopTB.exe. If it is the engine's real ground
    pipeline it must also be in the SOFTWARE renderer and in both expansion
    builds -- different rasteriser, different build, same operation.

    The tell, as bytes:
        c1 f? 12   sar reg, 0x12   16.16 accumulator -> (byte >> 2)
        c1 e? 07   shl reg, 7      * 128, the LUT's row stride
    within 40 bytes of each other. And the relief writer's:
        c1 f? 03   sar reg, 3      (max - min) >> 3
        83 f? 7f   cmp reg, 0x7f   ...clamped to 127
    """
    bins = [
        (os.path.join(GAME, 'D3DPopTB.exe'), 8),
        (os.path.join(GAME, 'popTB.exe'), 8),
        (os.path.join(EXPANSION, 'D3DPopTBUW.exe'), 8),
        (os.path.join(EXPANSION, 'popTBUW.exe'), 8),
    ]
    found = 0
    for path, want in bins:
        if not os.path.exists(path):
            continue
        found += 1
        raw = open(path, 'rb').read()
        pairs = 0
        for i in range(len(raw) - 3):
            if raw[i] == 0xC1 and 0xF8 <= raw[i + 1] <= 0xFF and raw[i + 2] == 0x12:
                win = raw[i:i + 40]
                if any(win[j] == 0xC1 and 0xE0 <= win[j + 1] <= 0xE7
                       and win[j + 2] == 0x07 for j in range(len(win) - 2)):
                    pairs += 1
        relief = 0
        for i in range(len(raw) - 6):
            if raw[i] == 0xC1 and 0xF8 <= raw[i + 1] <= 0xFF and raw[i + 2] == 0x03:
                win = raw[i:i + 16]
                if any(win[j] == 0x83 and 0xF8 <= win[j + 1] <= 0xFF
                       and win[j + 2] == 0x7F for j in range(len(win) - 2)):
                    relief += 1
        check(pairs == want,
              '%s has %d cliff0 apply sites (expected %d)'
              % (os.path.basename(path), pairs, want))
        check(relief == 1,
              '%s has exactly one relief writer (got %d)'
              % (os.path.basename(path), relief))
    if found == 0:
        print('  skip: no shipped binaries present')
    else:
        print('  checked %d binaries' % found)


def main():
    tests = [v for k, v in sorted(globals().items()) if k.startswith('test_')]
    for t in tests:
        print('[%s]' % t.__name__)
        t()
    print()
    if _fails:
        print('%d checks, %d FAILED' % (_ran[0], len(_fails)))
        for f in _fails:
            print('  - %s' % f)
        return 1
    print('%d checks passed' % _ran[0])
    return 0


if __name__ == '__main__':
    sys.exit(main())
