#!/usr/bin/env python3
"""Lightning on a balloon, run in the ORIGINAL GAME (`tools/exe_game.py`).

    python3 tools/exe_balloon_lightning.py [out.json]

Settles gap-register WP14-03 ("a balloon was destroyed by Lightning" against
the decode's "an airship at full health is never destroyed") by asking the
exe rather than reading it. Retail level 1 is loaded and run whole in Unicorn;
then, over open sea at cell (32, 24) — every corner within 10 cells is
altitude 0 and no thing stands within 12, so the ground is flat and nothing
else can reach the balloon — each case:

  1. creates an airship, `FUN_004ed8a0(4, 3, owner 0, pos)` (the real create:
     type record, model, health 5000);
  2. optionally boards `riders` braves with the real get-in `FUN_004657d0(P, V)`
     (an airship seats two; a third is refused);
  3. runs 10 game turns, so it settles at its hover height;
  4. optionally overwrites its health `+0x98` with `hp0` — standing in for an
     airship that has sat EMPTY and STOPPED long enough for its 5000-turn idle
     clock (vehicles.md §5.1) to run down to that value;
  5. creates Lightning's effect 17 (`FUN_004ed8a0(7, 17, caster, pos)`) above
     the foot and writes the foot into `+0x57` as the spell does at
     `0x4c1fc2`, so the real generator (`0x511ae0`) raises the real Blast
     shockwave, and the real kill walk (`0x51205d`) runs on the foot cell;
  6. runs `TURNS` game turns and records, per turn, the airship's
     (alive, state +0x2c, health +0x98, x, y, z, aboard +0x9e) and each
     rider's state.

Every routine on the path is the shipped code; nothing is stubbed beyond
exe_game's shim. docs/engine/decodes/vehicles.md §5.7.6.
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import exe_game as E  # noqa: E402

CELL = (32, 24)
TURNS = 90
SETTLE = 10

# (label, hp0 or None = untouched, riders, caster owner, foot offset dx in units)
CASES = [
    ('full', None, 0, 1, 0),
    ('full_2_riders', None, 2, 1, 0),
    ('full_own_caster', None, 0, 0, 0),
    ('full_one_cell_off', None, 0, 1, 512),
    ('hp_1000', 1000, 0, 1, 0),
    ('hp_350', 350, 0, 1, 0),
    ('hp_305', 305, 0, 1, 0),
    ('hp_304', 304, 0, 1, 0),
    ('hp_303', 303, 0, 1, 0),
    ('hp_302', 302, 0, 1, 0),
    ('hp_250', 250, 0, 1, 0),
    ('hp_100', 100, 0, 1, 0),
    ('hp_300_2_riders', 300, 2, 1, 0),
    # riders made BEFORE the airship, so they are older and think after it
    # (the usual order: a balloon is built for braves who already exist)
    ('full_2_older_riders', None, -2, 1, 0),
]


def s16(v):
    return v - 0x10000 if v & 0x8000 else v


def run(g, label, hp0, riders, caster, dx):
    o = g.o
    pt = g.halloc(16)

    def create(ty, st, ow, x, y, z=0):
        o.write(pt, 2, x & 0xffff)
        o.write(pt + 2, 2, y & 0xffff)
        o.write(pt + 4, 2, z & 0xffff)
        return g.call(0x4ed8a0, ty, st, ow, pt)

    x0, y0 = CELL[0] * 512 + 256, CELL[1] * 512 + 256
    older = riders < 0
    riders = abs(riders)
    pre = [create(1, 2, 0, x0, y0) for _ in range(riders)] if older else []
    V = create(4, 3, 0, x0, y0)
    assert V, 'airship create refused'
    phase0 = o.read(V + 0x2e, 1)               # the think counter the bob reads
    rs = []
    for k in range(riders):
        P = pre[k] if older else create(1, 2, 0, x0, y0)
        assert g.call(0x4657d0, P, V), 'boarding refused'
        rs.append(P)
    settle = []
    for _ in range(SETTLE):
        g.turn()
        settle.append(s16(o.read(V + 0x41, 2)))
    if hp0 is not None:
        o.write(V + 0x98, 2, hp0 & 0xffff)
    hp_start = s16(o.read(V + 0x98, 2))
    fx = (x0 + dx) & 0xffff
    gz = 0                                      # open sea
    L = create(7, 17, caster, fx, y0, gz + 0x400)
    o.write(L + 0x57, 2, fx)
    o.write(L + 0x59, 2, y0)
    o.write(L + 0x5b, 2, gz)
    rows = []
    gone = None
    for k in range(TURNS):
        g.turn()
        alive = (o.read(V + 0x0c, 4) & 1) == 0 and o.read(V + 0x2a, 1) == 4 \
            and o.read(V + 0x24, 2) != 0
        if not alive:
            gone = k + 1
            rows.append([0])
            break
        rows.append([1, o.read(V + 0x2c, 1), s16(o.read(V + 0x98, 2)),
                     o.read(V + 0x3d, 2), o.read(V + 0x3f, 2), s16(o.read(V + 0x41, 2)),
                     o.read(V + 0x9e, 1), [o.read(P + 0x2c, 1) for P in rs]])
    return [label, hp0, -riders if older else riders, caster, dx, hp_start, phase0, settle], rows, gone


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(HERE), 'gamedata', 'oracle', 'balloon_lightning.json')
    cases = []
    for c in CASES:
        g = E.Game()                            # a fresh game per case
        g.load(1)
        key, rows, gone = run(g, *c)
        live = [r for r in rows if r[0]]
        print('%-18s hp %5d -> after strike %5d  %s' % (
            c[0], key[5], live[-1][2] if live else 0,
            'DESTROYED turn %d (state %d)' % (gone, live[-1][1]) if gone
            else 'survives, state %d z %d' % (live[-1][1], live[-1][5])))
        cases.append([key, rows, gone])
    json.dump({
        'function': 'the whole game (exe_game.py): FUN_004ed8a0 airship + effect 17, '
                    'FUN_004657d0 boarding, the turn body',
        'what': 'Lightning (effect 17, foot in +0x57) on an airship over open sea '
                'at cell (32, 24) of retail level 1, after 10 settling turns; per '
                'turn after the strike: [alive, state, health, x, y, z, aboard, '
                '[rider states]] or [0] the turn it is gone',
        'cell': list(CELL), 'settle': SETTLE, 'turns': TURNS,
        'case_key': ['label', 'hp0 (null = untouched)',
                     'riders (negative = made before the airship, so older)', 'caster owner',
                     'foot dx', 'health at the strike', '+0x2e at create',
                     'z after each settling turn (boarding hop and dip, bob)'],
        'cases': cases,
    }, open(out, 'w'), separators=(',', ':'))
    print('%d cases -> %s' % (len(cases), out))


if __name__ == '__main__':
    main()
