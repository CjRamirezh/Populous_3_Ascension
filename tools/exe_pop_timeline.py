#!/usr/bin/env python3
"""The ORIGINAL's population limit and gauge count on retail level 1, turn by turn.

    python3 tools/exe_pop_timeline.py [turns] [out.json]

Runs the whole game in Unicorn (`tools/exe_game.py`) and, after every game
turn, asks the exe itself for the two numbers the population gauge draws:

    max = FUN_0041b330(P)   ; 6 + 3/5/7 per finished dwelling, capped at 200
    cur = FUN_0041b380(P)   ; 1 + CONV-weighted heads, the shaman left out

with P = the blue player's record 0x89d1c8, plus the census words it reads
(P+0xb7f/b81/b83 small/medium/large, written by FUN_004ecac0) and the head row
P+0xa27 (word per person subtype). A row is written whenever (max, cur, huts)
changes. The gauge paints solid red when `max <= cur` (D3D 0x4a0aeb:
`cmp [max], cur ; jle 0x4a0b92`), so the fixture also pins WHEN the original's
gauge is red. docs/engine/decodes/population_limit.md §4.4.

Default 6000 turns (~20 s), written to gamedata/oracle/pop_timeline_l1.json.
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import exe_game as E  # noqa: E402

P0 = 0x89d1c8


def row(g):
    o = g.o
    lim = g.call(0x41b330, P0)
    cur = g.call(0x41b380, P0)
    huts = [o.read(P0 + 0xb7f + 2 * k, 2) for k in range(3)]
    heads = [o.read(P0 + 0xa27 + 2 * k, 2) for k in range(8)]
    return [g.game_turn(), lim, cur, huts, heads]


def main():
    turns = int(sys.argv[1]) if len(sys.argv) > 1 else 6000
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(HERE), 'gamedata', 'oracle', 'pop_timeline_l1.json')
    g = E.Game()
    g.load(1)
    rows = [row(g)]
    for _ in range(turns):
        g.turn()
        r = row(g)
        if r[1:4] != rows[-1][1:4]:
            rows.append(r)
            print('turn %5d  max %3d  cur %3d  huts %s  %s' % (
                r[0], r[1], r[2], r[3], 'RED' if r[1] <= r[2] else ''))
    json.dump({
        'function': 'FUN_0041b330 / FUN_0041b380 over the whole game (exe_game.py)',
        'what': 'retail level 1 (levl2001) run whole in Unicorn: the blue '
                'player\'s population limit FUN_0041b330 and gauge count '
                'FUN_0041b380 after every game turn, one row per change',
        'columns': ['game turn', 'max', 'cur (heads + 1)',
                    'census small/medium/large (P+0xb7f..)',
                    'heads by subtype (P+0xa27..)'],
        'red_rule': 'max <= cur (0x4a0aeb)',
        'turns': turns,
        'cases': rows,
    }, open(out, 'w'), indent=None, separators=(',', ':'))
    print('%d rows -> %s' % (len(rows), out))


if __name__ == '__main__':
    main()
