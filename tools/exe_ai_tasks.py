#!/usr/bin/env python3
"""The original's computer-player task slots, sampled: type:state per slot.

    python3 tools/exe_ai_tasks.py [level] [turns] [every]

Ten slots per player at `player + 0x36`, stride 0x52 (docs/formats/
ai-computer-player.md "task slots"): in-use bit at +0, type at +0x4f (0x14 =
ATTACK), executor state word at +0x42. Prints `AI_TASKS p=P turn=T [type:state
...]` in the shape the sim's `--ai-mana-log` prints, for the diff.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import exe_game as G  # noqa: E402

PLAYER_BASE, STRIDE = 0x89d1c8, 3173
SLOT0, SLOT = 0x36, 0x52   # T = player + 0x36 + 0x52*slot (the pointer 0x4f5d10 is handed)


def main():
    a = sys.argv[1:]
    level = int(a[0]) if a else 19
    turns = int(a[1]) if len(a) > 1 else 3000
    every = int(a[2]) if len(a) > 2 else 250
    g = G.Game()
    g.load(level)
    o = g.o
    for _ in range(turns):
        g.turn()
        if g.game_turn() % every == 0:
            for p in range(1, 4):
                base = PLAYER_BASE + STRIDE * p + SLOT0
                out = []
                for s in range(10):
                    t = base + SLOT * s
                    if o.read(t, 1) & 1:
                        out.append('%d:%d' % (o.read(t + 0x4f, 1), o.read(t + 0x42, 2)))
                print('AI_TASKS p=%d turn=%d %s' % (p, g.game_turn(), out), flush=True)


if __name__ == '__main__':
    main()
