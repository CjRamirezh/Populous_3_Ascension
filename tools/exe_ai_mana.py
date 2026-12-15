#!/usr/bin/env python3
"""The ORIGINAL game's computer players: mana and casts, level by level.

    python3 tools/exe_ai_mana.py [level] [turns] [sample_every]

Runs a campaign level in Unicorn (tools/exe_game.py: the real level start and
the real turn body, computer players included) and prints, every `sample_every`
game turns, each player's mana pool (`player[+0x94d]`, record base 0x89d1c8,
stride 0xc65), and logs every AI cast. Two address hooks:

  0x004f4de0  the computer player's cast (pays, creates the spell thing)
  0x004c1b80  the spell create every cast reaches (shaman cast pose)

docs/engine/decodes/ai_mana_use.md.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import exe_game as G  # noqa: E402
import x86_oracle as X  # noqa: E402
from unicorn import UC_HOOK_CODE  # noqa: E402
from unicorn.x86_const import UC_X86_REG_EAX, UC_X86_REG_EIP, UC_X86_REG_ESP  # noqa: E402

PLAYER_BASE = 0x89d1c8
STRIDE = 3173
POOL = 0x94d
SPELL_NAMES = {1: 'burn', 2: 'blast', 3: 'bolt', 4: 'whirlwind', 5: 'plague', 6: 'invis',
               7: 'garmy', 8: 'swamp', 9: 'lbridge', 10: 'flatten', 11: 'hypno', 12: 'firestorm',
               13: 'aod', 14: 'quake', 15: 'erosion', 16: 'volcano', 17: 'convert',
               18: 'shield', 19: 'bloodlust', 20: 'teleport', 21: 'armageddon'}


def merge(out, ins):
    """Fixture `gamedata/oracle/ai_mana_hoard.json` from per-level --json runs."""
    import json
    cases = [json.load(open(p)) for p in ins]
    cases.sort(key=lambda c: c['level'])
    json.dump({
        'function': 'the whole original game (tools/exe_game.py), computer players only',
        'what': 'per game turn samples of every player pool (player[+0x94d]), people per tribe and '
                'the cumulative AI casts by spell id (hook on 0x004f4de0), the human slot idle; '
                'casts = [turn, tribe, spell id, return address]',
        'domain': 'campaign levels, 10,000-12,500 game turns, no human input',
        'assumes': 'sound-buffer creator 0x56d200 skipped (no sound object headless); the message '
                   'box pause is not modelled; the evaluator 0x418e30 is not run (a dead human '
                   'tribe does not end the run)',
        'cases': cases,
        'source': 'tools/exe_ai_mana.py: D3DPopTB.exe run in Unicorn, constant.dat applied through '
                  'the binding table',
    }, open(out, 'w'), separators=(',', ':'))


def main():
    if len(sys.argv) > 2 and sys.argv[1] == '--merge':
        return merge(sys.argv[2], sys.argv[3:])
    argv = [a for a in sys.argv[1:] if not a.startswith('--json=')]
    jpath = next((a[7:] for a in sys.argv[1:] if a.startswith('--json=')), None)
    level = int(argv[0]) if len(argv) > 0 else 13
    turns = int(argv[1]) if len(argv) > 1 else 3000
    every = int(argv[2]) if len(argv) > 2 else 500
    samples = []
    g = G.Game()
    g.load(level)
    o = g.o
    casts = []

    def arg(esp, k):
        return o.read(esp + 4 + 4 * k)

    def h_ai(uc, addr, size, _):
        esp = uc.reg_read(UC_X86_REG_ESP)
        casts.append(('ai', g.game_turn(), arg(esp, 0), arg(esp, 1), arg(esp, 2), o.read(esp)))

    def h_create(uc, addr, size, _):
        esp = uc.reg_read(UC_X86_REG_ESP)
        casts.append(('create', g.game_turn(), arg(esp, 0), arg(esp, 1), arg(esp, 2)))

    # 0x56d200 is a sound-buffer creator (thiscall, one argument, `ret 4`) the
    # headless run has no sound object for: a skipped sound cannot touch the
    # game RNG (the sound bank has its own).
    def h_snd(uc, addr, size, _):
        esp = uc.reg_read(UC_X86_REG_ESP)
        uc.reg_write(UC_X86_REG_EAX, 0)
        uc.reg_write(UC_X86_REG_ESP, esp + 8)
        uc.reg_write(UC_X86_REG_EIP, o.read(esp))
    g.uc.hook_add(UC_HOOK_CODE, h_snd, begin=0x56d200, end=0x56d200)
    g.uc.hook_add(UC_HOOK_CODE, h_ai, begin=0x4f4de0, end=0x4f4de0)
    g.uc.hook_add(UC_HOOK_CODE, h_create, begin=0x4c1b80, end=0x4c1b80)

    def pools():
        return [o.read(PLAYER_BASE + STRIDE * p + POOL) for p in range(4)]

    print('level %d: pools at turn 0: %s' % (level, pools()), flush=True)
    for t in range(1, turns + 1):
        g.turn()
        if t % every == 0:
            n_ai = sum(1 for c in casts if c[0] == 'ai')
            cen = g.census()
            ppl = [sum(v for k, v in cen.items() if k[0] == 1 and k[2] == q) for q in range(4)]
            print('turn %6d pools=%s ppl=%s ai_casts=%d creates=%d' % (g.game_turn(), pools(), ppl,
                  n_ai, sum(1 for c in casts if c[0] == 'create')), flush=True)
            by = {}
            for c in casts:
                if c[0] == 'ai':
                    by[str(c[3])] = by.get(str(c[3]), 0) + 1
            samples.append([g.game_turn(), pools(), ppl, by])
    if jpath:
        import json
        ai = [[c[1], (c[2] - PLAYER_BASE) // STRIDE, c[3], c[5]] for c in casts if c[0] == 'ai']
        json.dump({'level': level, 'turns': turns, 'every': every, 'samples': samples,
                   'casts': ai}, open(jpath, 'w'))
    print('CASTS (kind, turn, player ptr, spell, position word, return address):')
    for c in casts:
        print(' ', c)


if __name__ == '__main__':
    main()
