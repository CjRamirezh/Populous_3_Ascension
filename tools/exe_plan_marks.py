#!/usr/bin/env python3
"""Which cells a placed plan flags 0x400 (the planned site), read from the
original game run whole (tools/exe_game.py).

    python3 tools/exe_plan_marks.py [OUT] [LEVELS...]

For every plan (thing type 9) that appears while each level runs, on its first
turn this records the plan's type (+0x9e), SHAPES record (+0x9b), facing
(+0x9f), its door point (FUN_004b9fc0) and its front point (FUN_004ba130),
and every cell within 8 of the door whose flags dword carries 0x400 with the
plan's own index in `cell+8 & 0x3ff` (the stamp FUN_004b9190 mode 2 writes,
`or [esi], 0x410` at 0x4b96d1). Cells are relative to the door point's cell.
Writes gamedata/oracle/plan_marks.json by default; levels default to 7, 8 and 11
(each runs ~6000 turns). docs/engine/decodes/ai_build_order.md 4.1.
"""
import json
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import exe_game as E

HERE = os.path.dirname(os.path.abspath(__file__))
args = [a for a in sys.argv[1:]]
out = args.pop(0) if args and not args[0].isdigit() else \
    os.path.join(os.path.dirname(HERE), 'gamedata', 'oracle', 'plan_marks.json')
levels = [int(a) for a in args] or [7, 8, 11]
TURNS = 6000
CELLS = 0x8a03e4          # the cell map, stride 16, index y * 128 + x


def run(level, cases):
    g = E.Game()
    r = g.o.read
    g.load(level)
    buf = g.halloc(16)
    seen = set()

    def cellw(x, y, off, n):
        return r(CELLS + 16 * ((y % 128) * 128 + (x % 128)) + off, n)

    while g.game_turn() < TURNS:
        g.turn()
        live = set()
        for t in g.things():
            if r(t + 0x2a, 1) != 9:
                continue
            live.add(t)
            if t in seen:
                continue
            seen.add(t)
            if r(t + 0x2c, 1) != 1:
                continue          # a repair or upgrade shell (FUN_00498140): no mode 2
            idx = r(t + 0x24, 2)
            g.call(0x4b9fc0, t, buf)
            dx, dy = r(buf, 2), r(buf + 2, 2)
            g.call(0x4ba130, t, buf)
            fx, fy = r(buf, 2), r(buf + 2, 2)
            cx, cy = dx >> 9, dy >> 9
            marks = []
            for oy in range(-8, 9):
                for ox in range(-8, 9):
                    x, y = cx + ox, cy + oy
                    if cellw(x, y, 0, 4) & 0x400 and (cellw(x, y, 8, 2) & 0x3ff) == idx:
                        marks.append([ox, oy])
            cases.append([level, g.game_turn(), r(t + 0x9e, 1), r(t + 0x9b, 1), r(t + 0x9f, 1),
                          dx, dy, fx, fy, sorted(marks)])
            print(cases[-1], flush=True)
        seen &= live              # a freed record's address is reused by later things


cases = []
for lv in levels:
    run(lv, cases)
doc = {
    "function": "FUN_004b9190 mode 2 (D3DPopTB.exe): the 0x400 / plan-id stamp, read off the cell map of a whole run",
    "what": "for each plan placed in play, the cells flagged 0x400 with the plan's index in cell+8, relative to its door point's cell",
    "domain": "levels %s, the level-start seed, the first %d turns; every plan a tribe placed" % (levels, TURNS),
    "assumes": "read on the plan's first turn, after placement; plans made by FUN_00498140 (state 2 at birth) skipped",
    "fields": ["level", "turn", "type", "shape", "facing", "door_x", "door_y", "front_x", "front_y", "marks"],
    "cases": cases,
}
with open(out, 'w') as f:
    json.dump(doc, f, separators=(',', ':'))
print('wrote %d plans to %s' % (len(cases), out))
