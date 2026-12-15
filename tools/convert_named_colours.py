#!/usr/bin/env python3
"""Emit gamedata/named_colours.json: the engine's NAMED[] colour table per palette.

The engine resolves fourteen literal RGB triples to palette indices once per
palette load (popTB FUN_00450fc0 -> 0x00884c8c, D3D FUN_0042adc0 -> 0x0089c6f4)
using the nearest-colour search FUN_0050f7f0 (docs/formats/panel-layout.md,
"NAMED[]"). UI code (the population gauge, tooltips) asks for NAMED[n] and gets
whichever entry that level's pal0-<theme>.dat put nearest, which is why the
gauge's green is (47,171,99) in 34 palettes and (0,179,55) in y and z.

    tools/convert_named_colours.py <extracted game dir> [out dir]

Cross-check: the indices the doc recorded by running popTB's own routine in
Unicorn (white 130 except 126/112/122; red 139 except 131 in y,z; green 228
except 129 in y,z) are asserted below, so a drift in nearest() fails loudly.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import load_palette  # noqa: E402
from convert_messages import nearest  # noqa: E402

ASKED = [(255, 255, 255), (12, 12, 12), (255, 0, 0), (0, 255, 0), (0, 0, 255),
         (255, 255, 0), (255, 0, 255), (0, 255, 255), (0, 0, 194),
         (170, 170, 170), (117, 117, 117), (85, 40, 72), (125, 4, 4), (125, 4, 4)]
THEMES = "0123456789abcdefghijklmnopqrstuvwxyz"


def check(tab):
    """The Unicorn-derived results in the doc."""
    for t, e in tab.items():
        white = {"8": 126, "e": 112, "k": 112, "l": 112,
                 "v": 122, "w": 122, "z": 122}.get(t, 130)
        red, green = (131, 129) if t in "yz" else (139, 228)
        got = (e[0][0], e[2][0], e[3][0])
        assert got == (white, red, green), (t, got, (white, red, green))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = os.path.abspath(sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata"))
    tab = {}
    for t in THEMES:
        p = os.path.join(game, "data", "pal0-%s.dat" % t)
        if not os.path.exists(p):
            continue
        pal = load_palette(p)
        tab[t] = [[i, *pal[i]] for i in (nearest(pal, c) for c in ASKED)]
    check(tab)
    doc = {"source": "FUN_00450fc0 / FUN_0050f7f0 over data/pal0-*.dat; "
                     "slot -> [palette index, r, g, b]; see panel-layout.md",
           "asked": [list(c) for c in ASKED], "themes": tab}
    with open(os.path.join(out, "named_colours.json"), "w") as f:
        json.dump(doc, f, indent=1)
        f.write("\n")
    print("named_colours.json: %d palettes" % len(tab))
    return 0


if __name__ == "__main__":
    sys.exit(main())
