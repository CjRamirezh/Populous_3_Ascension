#!/usr/bin/env python3
"""A computer player's lodgers going to build, in the original run whole.
docs/engine/decodes/ai_build_order.md §4.14.

    python3 tools/exe_lodger_log.py LEVEL TURNS [SEED] [--player P]

Runs the level in Unicorn (tools/exe_game.py) and prints, for player P
(default 2):

  LODGER_ASK  turn=T who=X sub=S idx=I            every call of FUN_004d9b50
              from state 21's arm (0x4d376f): the person, his subtype, his
              thing index +0x24 (whose low byte sets his cadence)
  LODGER_BUILD turn=T who=X plan=Y subtype=S crew=C  the plan he was given
              (0x4d9bb5) and its crew before he joins
  LODGER_IN   turn=T who=X had=N                 every reset of +0x83 by the
              building entry FUN_00407150 (0x407478), with what the counter held
  LODGERS     turn=T n=N mean=M                  every 100 turns: player P's
              people in state 21 and the mean of their +0x83

SEED replaces the level-start seed as tools/exe_build_log.py does. Godot's
`LODGER_CP_STAY` / `LODGER_CP_BUILD` lines (Main._tower_cp_turn) are the
same asks in ours.
"""
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import exe_game as E  # noqa: E402
from unicorn import UC_HOOK_CODE  # noqa: E402
from unicorn.x86_const import UC_X86_REG_ECX, UC_X86_REG_ESI, UC_X86_REG_EDI  # noqa: E402

argv = [a for a in sys.argv[1:] if not a.startswith('--')]
player = 2
if '--player' in sys.argv:
    player = int(sys.argv[sys.argv.index('--player') + 1])
    argv = [a for a in argv if a != str(player)] if len(argv) > 3 else argv
level = int(argv[0]); turns = int(argv[1]); seed = int(argv[2], 0) if len(argv) > 2 else None
g = E.Game(); r = g.o.read
if seed is not None:
    def sh(uc, a, sz, _):
        g.o.write(E.RNG, 4, seed); g.last = seed
    g.uc.hook_add(UC_HOOK_CODE, sh, begin=0x42bfba, end=0x42bfba)


def ask(uc, a, sz, _):
    # 0x4d376f: push esi ; call 0x4d9b50 - esi is the lodger.
    p = uc.reg_read(UC_X86_REG_ESI)
    if r(p + 0x2f, 1) != player:
        return
    print('LODGER_ASK turn=%d who=%x sub=%d idx=%d' % (g.game_turn(), p, r(p + 0x2b, 1), r(p + 0x24, 2)))


def give(uc, a, sz, _):
    # 0x4d9bb5: edi = the plan, esi = the person (FUN_0043b3c0's arguments).
    p = uc.reg_read(UC_X86_REG_ESI); pl = uc.reg_read(UC_X86_REG_EDI)
    if r(p + 0x2f, 1) != player:
        return
    print('LODGER_BUILD turn=%d who=%x plan=%x subtype=%d crew=%d' % (
        g.game_turn(), p, pl, r(pl + 0x9e, 1), r(pl + 0x9a, 1)))


def enter(uc, a, sz, _):
    # 0x407478: FUN_00407150's tail, `mov word [ecx+0x83], 0` (ecx = the
    # person, reloaded from the stack at 0x407468).
    p = uc.reg_read(UC_X86_REG_ECX)
    if p < 0x400000 or r(p + 0x2a, 1) != 1 or r(p + 0x2f, 1) != player:
        return
    print('LODGER_IN turn=%d who=%x had=%d' % (g.game_turn(), p, r(p + 0x83, 2, True)))


g.uc.hook_add(UC_HOOK_CODE, ask, begin=0x4d376f, end=0x4d376f)
g.uc.hook_add(UC_HOOK_CODE, give, begin=0x4d9bb5, end=0x4d9bb5)
g.uc.hook_add(UC_HOOK_CODE, enter, begin=0x407478, end=0x407478)
g.load(level)
for i in range(turns):
    g.turn(); T = g.game_turn()
    if T % 100 == 0:
        c = [r(t + 0x83, 2, True) for t in g.things()
             if r(t + 0x2a, 1) == 1 and r(t + 0x2f, 1) == player and r(t + 0x2c, 1) == 21]
        print('LODGERS turn=%d n=%d mean=%d' % (T, len(c), sum(c) // max(1, len(c))))
