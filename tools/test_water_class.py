#!/usr/bin/env python3
"""Tests for tools/water_class.py and the water half of tools/engine_ground.py.

    tools/test_water_class.py

Runs with no arguments. The synthetic-grid checks need nothing at all; the
colour checks read gamedata/landscape/, which IS committed, and skip if it is
absent. Nothing here touches oldgamefiles/.

WHAT IS ACTUALLY BEING TESTED. The claim is that Populous has no water
material: a sea cell is terrain sampled from bigf0 at row base 75 instead of
150, chosen by one byte that is zero exactly when the cell's 3x3 altitude
neighbourhood is entirely at sea level (see water_class.py for the
disassembly). Two halves, tested separately:

  * the CLASSIFIER -- which cells are open sea. Checked against grids whose
    answer is known by construction, with the toroidal wrap deliberately in the
    way, and against the 4-connected variant as a negative control.
  * the COLOUR -- that row 75 lands in bigf0's authored water band. The
    falsifiable part is that the sea becomes per-THEME: theme 'u' is Inferno,
    which an outside source (the popre wiki) describes as having orange water,
    and only 2 of 36 themes are orange there. That base rate is asserted, so
    "u is orange" cannot pass by being true of everything.
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import water_class as W
from popdata import read_png

LANDSCAPE = os.path.join(HERE, '..', 'gamedata', 'landscape')

fails = []
checks = 0


def check(cond, msg):
    global checks
    checks += 1
    if not cond:
        fails.append(msg)
        print('  FAIL: %s' % msg)


def eq(a, b, msg):
    check(a == b, '%s (got %r, expected %r)' % (msg, a, b))


def grid(size, cells):
    """A flat sea grid with `cells` = {(x, y): altitude}."""
    a = [0] * (size * size)
    for (x, y), v in cells.items():
        a[y * size + x] = v
    return a


def test_all_sea():
    print('[test_all_sea]')
    size = 8
    cls = W.classify(grid(size, {}), size)
    eq(set(cls), {W.OPEN_SEA}, 'a world at sea level is open sea everywhere')
    eq(W.row_base(W.OPEN_SEA), 75, 'open sea takes row base 75')
    eq(W.bigf_row(0, W.OPEN_SEA), 75, 'an open-sea cell lands on row 75 exactly')


def test_one_island_wraps():
    print('[test_one_island_wraps]')
    size = 8
    # ON the seam. A non-wrapping neighbourhood scan loses three quarters of the
    # ring here and still "works" on any island drawn away from the edge.
    cls = W.classify(grid(size, {(0, 0): 300}), size)
    n = {c: cls.count(c) for c in (W.OPEN_SEA, W.SHORE, W.LAND)}
    eq(n[W.LAND], 1, 'one land cell')
    eq(n[W.SHORE], 8, 'exactly its eight neighbours are shore, seam included')
    eq(n[W.OPEN_SEA], size * size - 9, 'everything else is open sea')
    eq(cls[(size - 1) * size + (size - 1)], W.SHORE,
       'the diagonal neighbour across BOTH seams is shore')
    # NEGATIVE CONTROL: 4-connected would give 4, and would also break the
    # renderer's assumption that no quad holds open sea beside land.
    check(n[W.SHORE] != 4, 'the neighbourhood is 8-connected, not 4-connected')


def test_shore_takes_the_land_row():
    print('[test_shore_takes_the_land_row]')
    size = 8
    cls = W.classify(grid(size, {(4, 4): 1}), size)
    eq(W.bigf_row(0, cls[4 * size + 3]), 150,
       'a sea-level cell touching land is drawn at the LAND row base')
    eq(W.bigf_row(1, W.LAND), 151, 'altitude 1 land sits one row above it')
    # ...which is the whole point: shore water and altitude-0 land are the SAME
    # colour, so the waterline has no colour step in it. The step is one cell
    # further out, where open sea begins.
    eq(W.bigf_row(0, W.SHORE), W.bigf_row(0, W.LAND),
       'shore water and altitude-0 land share a row')


def test_land_clamp_is_land_only():
    print('[test_land_clamp_is_land_only]')
    eq(W.bigf_row(1000, W.LAND), 1022, 'the land row clamps at 1022')
    eq(W.bigf_row(872, W.LAND), 1022, 'altitude 872 is the last distinct land row')
    # The open-sea branch has no clamp at all (0x4be901 is inside the taken-if-
    # non-zero branch). That is only safe because a sea cell is always altitude
    # 0; the check below is what would catch a level file that broke it.
    eq(W.bigf_row(0, W.OPEN_SEA) + W.DISP_MAX_PUSH, 203,
       'the highest row open sea can reach, disp0 included, is far inside bigf0')
    check(203 < W.BIGF_ROWS, 'the unclamped open-sea row cannot leave bigf0')


def test_shipped_levels():
    print('[test_shipped_levels]')
    gd = os.path.join(HERE, '..', 'gamedata')
    paths = sorted(p for p in os.listdir(gd)
                   if p.lower().startswith('levl') and p.lower().endswith('.dat'))
    if not paths:
        print('  skip: no levels in gamedata/')
        return
    from popdata import load_heightmap
    tot = {W.OPEN_SEA: 0, W.SHORE: 0, W.LAND: 0}
    bad_alt = 0
    bad_row = 0
    for p in paths:
        alt = load_heightmap(os.path.join(gd, p))
        cls = W.classify(alt)
        for i, c in enumerate(cls):
            tot[c] += 1
            if c != W.LAND and alt[i] != 0:
                bad_alt += 1
            if c == W.OPEN_SEA and alt[i] + W.OPEN_SEA_ROW + W.DISP_MAX_PUSH >= W.BIGF_ROWS:
                bad_row += 1
        # No altitude may be negative when read as the engine's int16 (it does
        # `movsx word ptr [cell+4]`), or every row base below would be wrong.
        check(max(alt) < 0x8000, '%s: no altitude reads negative as int16' % p)
    eq(bad_alt, 0, 'every non-land cell is at altitude 0, over %d levels' % len(paths))
    eq(bad_row, 0, 'no open-sea cell can push bigf0 past its last row')
    total = sum(tot.values())
    frac = 100.0 * tot[W.SHORE] / total
    # Measured 5.1% over the 67 shipped levels, 5.5% over the 42 campaign
    # originals and 4.7% over the 40 held-out expansion maps. The shore ring is
    # a real, sizeable feature, not a rounding error -- it is about a sixth of
    # all the water in the game.
    check(2.0 < frac < 9.0,
          'the shore ring is a few percent of the world (%.1f%%)' % frac)
    print('  %d levels: open sea %.1f%%  shore %.1f%%  land %.1f%%'
          % (len(paths), 100.0 * tot[W.OPEN_SEA] / total, frac,
             100.0 * tot[W.LAND] / total))


def _theme_row(theme, row, col=128):
    p = os.path.join(LANDSCAPE, 'bigfade_%s.png' % theme)
    if not os.path.exists(p):
        return None
    w, h, buf = read_png(p)
    o = (row * w + col) * 4
    return (buf[o], buf[o + 1], buf[o + 2])


def test_water_band_is_per_theme():
    print('[test_water_band_is_per_theme]')
    if not os.path.isdir(LANDSCAPE):
        print('  skip: gamedata/landscape not converted')
        return
    themes = '0123456789abcdefghijklmnopqrstuvwxyz'
    orange = blue = n = 0
    for t in themes:
        c = _theme_row(t, W.OPEN_SEA_ROW)
        if c is None:
            continue
        n += 1
        if c[0] > c[1] + 40 and c[0] > c[2] + 40:
            orange += 1
        elif c[2] > c[0] + 20:
            blue += 1
    if n < 25:
        print('  skip: only %d themes converted' % n)
        return

    u = _theme_row('u', W.OPEN_SEA_ROW)
    c = _theme_row('c', W.OPEN_SEA_ROW)
    check(u[0] > u[1] + 40 and u[0] > u[2] + 40,
          'theme u (Inferno) has ORANGE water at row 75: %s' % (u,))
    check(c[2] > c[0] + 20,
          'theme c (level 1) has BLUE water at row 75: %s' % (c,))
    # THE BASE RATE. 2 of 36 (t and u). If most themes were orange there, the
    # Inferno match would be no evidence at all.
    check(orange <= n // 8,
          'orange water is rare: %d of %d themes' % (orange, n))
    check(blue > n // 2,
          'most themes are blue there: %d of %d -- which is exactly how one '
          'hardcoded blue passed for the sea in all of them' % (blue, n))
    print('  %d themes: %d orange, %d blue, %d neither' % (n, orange, blue, n - orange - blue))

    # NEGATIVE CONTROL on the ROW. If the sea were drawn at the land base (150)
    # it would come out sand, not water: that row is above bigf0's painted beach
    # line in every theme. Luminance separates them cleanly.
    def luma(x):
        return 0.299 * x[0] + 0.587 * x[1] + 0.114 * x[2]
    darker = 0
    for t in themes:
        sea = _theme_row(t, W.OPEN_SEA_ROW)
        shore = _theme_row(t, W.LAND_ROW)
        if sea is None:
            continue
        if luma(sea) < luma(shore):
            darker += 1
    check(darker >= n - 2,
          'the water row is darker than the shore row in %d of %d themes' % (darker, n))


def test_engine_ground_water():
    print('[test_engine_ground_water]')
    try:
        from engine_ground import load, sea_rgb, shore_rgb, ground_rgb, OPEN_SEA_ROW
    except Exception as e:                                   # pragma: no cover
        print('  skip: %s' % e)
        return
    if not os.path.exists(os.path.join(LANDSCAPE, 'disp0_c.png')):
        print('  skip: gamedata/landscape not converted')
        return
    eq(OPEN_SEA_ROW, W.OPEN_SEA_ROW, 'both decoders agree on the open-sea row')
    for theme, want_blue in (('c', True), ('u', False)):
        big, disp, _cliff = load(theme)
        sea = sea_rgb(big, disp)
        shore = shore_rgb(big, disp)
        # shore_rgb must be the SAME call as altitude-0 land: that identity is
        # the mechanism behind the sandy ring, not a coincidence of two paths.
        same = ground_rgb(big, disp, 0)
        check(max(abs(shore[i] - same[i]) for i in range(3)) < 1e-9,
              'theme %s: shore water is altitude-0 land' % theme)
        if want_blue:
            check(sea[2] > sea[0] + 20, 'theme %s sea is blue: %s' % (theme, sea))
        else:
            check(sea[0] > sea[1] + 40, 'theme %s sea is orange: %s' % (theme, sea))


def main():
    for fn in sorted(
            (v for k, v in globals().items() if k.startswith('test_')),
            key=lambda f: f.__code__.co_firstlineno):
        fn()
    print()
    if fails:
        print('%d of %d checks FAILED' % (len(fails), checks))
        return 1
    print('%d checks passed' % checks)
    return 0


if __name__ == '__main__':
    sys.exit(main())
