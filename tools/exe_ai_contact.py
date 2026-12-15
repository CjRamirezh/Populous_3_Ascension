#!/usr/bin/env python3
"""The original's computer players meeting a human army: do they spend mana?

    python3 tools/exe_ai_contact.py [level] [stage_turn] [run_turns] [n] [tribe] [sub]

Runs `level` to game turn `stage_turn`, then drops `n` people of subtype `sub`
(default 3, warriors) owned by tribe 0 — the human — round the computer
tribe `tribe`'s shaman through the engine's own thing creator (`FUN_004ed8a0`),
and runs `run_turns` more turns logging every AI cast (hook on `0x4f4de0`).
The same experiment on our sim is `--spawn` + `--ai-log` (docs/engine/decodes/
ai_mana_use.md section 5).
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import exe_game as G  # noqa: E402
import x86_oracle as X  # noqa: E402
from unicorn import UC_HOOK_CODE  # noqa: E402
from unicorn.x86_const import UC_X86_REG_ESP  # noqa: E402

PLAYER_BASE, STRIDE, POOL = 0x89d1c8, 3173, 0x94d


def main():
    a = sys.argv[1:]
    level = int(a[0]) if len(a) > 0 else 13
    stage = int(a[1]) if len(a) > 1 else 3000
    run = int(a[2]) if len(a) > 2 else 600
    n = int(a[3]) if len(a) > 3 else 6
    tribe = int(a[4]) if len(a) > 4 else 2
    sub = int(a[5]) if len(a) > 5 else 3
    g = G.Game()
    g.load(level)
    o = g.o
    casts = []

    def h_ai(uc, addr, size, _):
        esp = uc.reg_read(UC_X86_REG_ESP)
        casts.append((g.game_turn(), (o.read(esp + 4) - PLAYER_BASE) // STRIDE, o.read(esp + 8), o.read(esp)))
    g.uc.hook_add(UC_HOOK_CODE, h_ai, begin=0x4f4de0, end=0x4f4de0)
    for _ in range(stage):
        g.turn()
    sh = None
    for t in g.things():
        if o.read(t + 0x2a, 1) == 1 and o.read(t + 0x2b, 1) == 7 and o.read(t + 0x2f, 1) == tribe:
            sh = t
    sx, sy = o.read(sh + 0x3d, 2), o.read(sh + 0x3f, 2)
    print('turn %d: tribe %d shaman at cell (%d,%d), pool %d, casts so far %d'
          % (g.game_turn(), tribe, sx >> 9, sy >> 9, o.read(PLAYER_BASE + STRIDE * tribe + POOL), len(casts)))
    pt = g.halloc(16)
    made = 0
    for k in range(n):
        o.write(pt, 2, (sx + 0x400 + 0x100 * k) & 0xffff)
        o.write(pt + 2, 2, (sy + 0x100 * (k % 3)) & 0xffff)
        o.write(pt + 4, 2, 0)
        made += 1 if g.call(0x4ed8a0, 1, sub, 0, pt) else 0
    print('created %d of %d human people of subtype %d' % (made, n, sub))
    before = len(casts)
    for _ in range(run):
        g.turn()
    print('turn %d: pool %d, casts since contact %d' % (g.game_turn(),
          o.read(PLAYER_BASE + STRIDE * tribe + POOL), len(casts) - before))
    for c in casts[before:]:
        print('  turn %d tribe %d spell %d ret 0x%x' % c)


if __name__ == '__main__':
    main()
