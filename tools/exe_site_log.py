#!/usr/bin/env python3
"""The computer player's site search, cell by cell, in the original game run
whole (tools/exe_game.py). docs/engine/decodes/ai_build_order.md §4.9.

    python3 tools/exe_site_log.py LEVEL TURNS [SEED] [--type T] [--player P]

Hooks FUN_004f7aa0 (the incremental site search) for tasks of building type T
(default 7, the warrior hut) of player P (default 2) and prints one line per
cell tried, the same SITE_TRY line Godot's `--site-trace T` prints:

  SITE_TRY turn=N idx=I cell=(x,y) facing=F origin=(x,y) rot=R side=S
           place=0|1 why=0x.. reach=0|1|-

  idx     the task's spiral index (+4) for this cell (0-based)
  cell    the cell the spiral gave (FUN_0049c890), FILE frame (world >> 9)
  facing  the orientation argument of the placement test (0..3)
  origin  the task's search origin [task] (the base when the search began)
  rot     the spiral rotation (+0x10)
  side    FUN_004f3dc0's answer (the side-of-base rule; 1 = allowed)
  place   FUN_004b9a20's answer; why = player[+0x93d] after it (the refusal
          bits, ground-markers.md §10.3.1)
  reach   FUN_004ea920's answer for a placeable cell, '-' when not asked
  dock    boat houses only (types 13/14, the loop at 0x4f7c78 that tries all
          four facings per cell): FUN_004f6b50's dock test for a placeable
          facing, 1 = passed (it returned 0), '-' when not asked; one line per
          facing tried

and SITE_PLACED when the plan goes down (0x4f7c5b). SEED replaces the
level-start seed as in exe_build_log.py.
"""
import os
import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import exe_game as E  # noqa: E402
from unicorn import UC_HOOK_CODE  # noqa: E402
from unicorn.x86_const import UC_X86_REG_ESP, UC_X86_REG_EDI, UC_X86_REG_EAX  # noqa: E402

opt = sys.argv[1:]
btype = int(opt[opt.index('--type') + 1]) if '--type' in opt else 7
pl = int(opt[opt.index('--player') + 1]) if '--player' in opt else 2
args = [a for i, a in enumerate(opt) if not a.startswith('--')
        and (i == 0 or opt[i - 1] not in ('--type', '--player'))]
level, turns = int(args[0]), int(args[1])
seed = int(args[2], 0) if len(args) > 2 else None
PLAYER_BASE, PLAYER_STRIDE = 0x89d1c8, 3173

g = E.Game()
r = g.o.read
if seed is not None:
    def sh(uc, a, sz, _):
        g.o.write(E.RNG, 4, seed)
        g.last = seed
    g.uc.hook_add(UC_HOOK_CODE, sh, begin=0x42bfba, end=0x42bfba)

cur = {}


def cw(w):
    return ((w & 0xff) >> 1, ((w >> 8) & 0xff) >> 1)


def side(uc, a, sz, _):           # 0x4f7bad: eax = FUN_004f3dc0's answer
    t = uc.reg_read(UC_X86_REG_EDI)
    if r(t + 9, 1) != btype:
        return
    cur['side'] = uc.reg_read(UC_X86_REG_EAX)
    cur['t'] = t
    cur['idx'] = r(t + 4, 2) - 1
    if cur['side'] == 0:
        out(None, None)


def call_place(uc, a, sz, _):     # 0x4f7bc7: the four pushed arguments
    t = uc.reg_read(UC_X86_REG_EDI)
    if r(t + 9, 1) != btype:
        return
    esp = uc.reg_read(UC_X86_REG_ESP)
    cur['cell'] = cw(r(esp, 4))
    # FUN_004b9a20(cell word, subtype, facing, owner) - cdecl, pushed last-first
    cur['facing'] = r(esp + 8, 4) & 0xff
    cur['owner'] = r(esp + 12, 4) & 0xff


def ret_place(uc, a, sz, _):      # 0x4f7bcc: al = FUN_004b9a20's answer
    if cur.get('t') != uc.reg_read(UC_X86_REG_EDI) or 'cell' not in cur:
        return
    ok = uc.reg_read(UC_X86_REG_EAX) & 0xff
    cur['place'] = 1 if ok else 0
    cur['why'] = r(PLAYER_BASE + cur['owner'] * PLAYER_STRIDE + 0x93d, 4)
    if not ok:
        out(cur['place'], '-')


def ret_reach(uc, a, sz, _):      # 0x4f7c12: ax = FUN_004ea920's answer
    if cur.get('t') != uc.reg_read(UC_X86_REG_EDI) or 'place' not in cur:
        return
    out(1, 1 if uc.reg_read(UC_X86_REG_EAX) & 0xffff else 0)


def placed(uc, a, sz, _):         # 0x4f7c5b: mode 2 places the plan
    t = uc.reg_read(UC_X86_REG_EDI)
    if r(t + 9, 1) != btype:
        return
    esp = uc.reg_read(UC_X86_REG_ESP)
    if r(esp + 12, 4) & 0xff != pl:     # (cell, subtype, facing, owner, mode)
        return
    c = cw(r(esp, 4))
    print('SITE_PLACED turn=%d idx=%d cell=(%d,%d) facing=%d' % (
        g.game_turn(), r(t + 4, 2) - 1, *c, r(esp + 8, 4) & 0xff), flush=True)
    trees(c)


def trees(c):
    """PLAN_TREES: every tree (scenery, type 5, subtypes 1..6) within 8 cells of
    the site, as dx,dy:wood, the wood being the tree's +0x84 (the word
    FUN_004a7860 takes wood from, tornado.md)."""
    out = []
    for th in g.things():
        if r(th + 0x2a, 1) != 5 or not 1 <= r(th + 0x2b, 1) <= 6:
            continue
        x, y = r(th + 0x3d, 2) >> 9, r(th + 0x3f, 2) >> 9
        dx = ((x - c[0] + 64) % 128) - 64
        dy = ((y - c[1] + 64) % 128) - 64
        if max(abs(dx), abs(dy)) <= 8:
            out.append('%d,%d:%d' % (dx, dy, r(th + 0x84, 2)))
    print('PLAN_TREES p=%d subtype=%d site=(%d,%d) n=%d %s' % (pl, btype, c[0], c[1], len(out),
          ' '.join(out)), flush=True)


def out(place, reach, keep=False):
    t = cur['t']
    if cur.get('owner', pl) != pl and place is not None:
        if not keep:
            cur.clear()
        return
    o = cw(r(t, 2))
    if place is None:
        print('SITE_TRY turn=%d idx=%d origin=(%d,%d) rot=%d side=0' % (
            g.game_turn(), cur['idx'], *o, r(t + 0x10, 1)))
    else:
        print('SITE_TRY turn=%d idx=%d cell=(%d,%d) facing=%d origin=(%d,%d) rot=%d side=1 '
              'place=%d why=0x%x reach=%s%s' % (
                  g.game_turn(), cur['idx'], *cur['cell'], cur['facing'], *o,
                  r(t + 0x10, 1), place, cur['why'] if not place else 0, reach,
                  (' dock=%s' % cur['dock']) if 'dock' in cur else ''))
    if keep:
        for k in ('place', 'dock', 'why'):
            cur.pop(k, None)
    else:
        cur.clear()


# --- the boat-house loop (0x4f7c78..0x4f7da5): every facing of every cell ---
def b_side(uc, a, sz, _):         # 0x4f7cc5
    t = uc.reg_read(UC_X86_REG_EDI)
    if r(t + 9, 1) != btype:
        return
    cur.clear()
    cur['t'] = t
    cur['idx'] = r(t + 4, 2) - 1
    if uc.reg_read(UC_X86_REG_EAX) == 0:
        out(None, None)


def b_call(uc, a, sz, _):         # 0x4f7ce1: (cell word, subtype, facing esi, owner)
    t = uc.reg_read(UC_X86_REG_EDI)
    if r(t + 9, 1) != btype:
        return
    esp = uc.reg_read(UC_X86_REG_ESP)
    cur['t'] = t
    cur['idx'] = r(t + 4, 2) - 1
    cur['cell'] = cw(r(esp, 4))
    cur['facing'] = r(esp + 8, 4) & 0xff
    cur['owner'] = r(esp + 12, 4) & 0xff
    cur.pop('place', None)
    cur.pop('dock', None)


def b_ret(uc, a, sz, _):          # 0x4f7ce6
    if cur.get('t') != uc.reg_read(UC_X86_REG_EDI) or 'cell' not in cur:
        return
    ok = uc.reg_read(UC_X86_REG_EAX) & 0xff
    cur['place'] = 1 if ok else 0
    cur['why'] = r(PLAYER_BASE + cur['owner'] * PLAYER_STRIDE + 0x93d, 4)
    if not ok:
        out(0, '-', keep=True)
    elif r(cur['t'] + 0xf, 1) == 0:   # 0x4f7cf1: no dock test for this task
        cur['dock'] = '-'


def b_dock(uc, a, sz, _):         # 0x4f7d07: eax = FUN_004f6b50, 0 = passed
    if cur.get('t') != uc.reg_read(UC_X86_REG_EDI) or 'place' not in cur:
        return
    cur['dock'] = 0 if uc.reg_read(UC_X86_REG_EAX) else 1
    if cur['dock'] == 0:
        out(1, '-', keep=True)


def b_reach(uc, a, sz, _):        # 0x4f7d4d
    if cur.get('t') != uc.reg_read(UC_X86_REG_EDI) or 'place' not in cur:
        return
    out(1, 1 if uc.reg_read(UC_X86_REG_EAX) & 0xffff else 0, keep=True)


def b_placed(uc, a, sz, _):       # 0x4f7d68: (cell, subtype, facing, owner, 2)
    t = uc.reg_read(UC_X86_REG_EDI)
    if r(t + 9, 1) != btype:
        return
    esp = uc.reg_read(UC_X86_REG_ESP)
    if r(esp + 12, 4) & 0xff != pl:     # (cell, subtype, facing, owner, mode)
        return
    print('SITE_PLACED turn=%d idx=%d cell=(%d,%d) facing=%d' % (
        g.game_turn(), r(t + 4, 2) - 1, *cw(r(esp, 4)), r(esp + 8, 4) & 0xff), flush=True)


for addr, fn in ((0x4f7cc5, b_side), (0x4f7ce1, b_call), (0x4f7ce6, b_ret),
                 (0x4f7d07, b_dock), (0x4f7d4d, b_reach), (0x4f7d68, b_placed)):
    g.uc.hook_add(UC_HOOK_CODE, fn, begin=addr, end=addr)
g.uc.hook_add(UC_HOOK_CODE, side, begin=0x4f7bad, end=0x4f7bad)
g.uc.hook_add(UC_HOOK_CODE, call_place, begin=0x4f7bc7, end=0x4f7bc7)
g.uc.hook_add(UC_HOOK_CODE, ret_place, begin=0x4f7bcc, end=0x4f7bcc)
g.uc.hook_add(UC_HOOK_CODE, ret_reach, begin=0x4f7c12, end=0x4f7c12)
g.uc.hook_add(UC_HOOK_CODE, placed, begin=0x4f7c5b, end=0x4f7c5b)
g.load(level)
for _ in range(turns):
    g.turn()
