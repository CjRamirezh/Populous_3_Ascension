#!/usr/bin/env python3
"""The original's THING POOL, watched over a whole level run in Unicorn.

    python3 tools/exe_pool.py trace LEVEL TURNS OUT.jsonl   # every create/delete
    python3 tools/exe_pool.py diff EXE.jsonl OURS.jsonl      # against --pool-trace
    python3 tools/exe_pool.py check LEVEL TURNS [--any-turn] # both sides + diff

docs/engine/decodes/thing_pool.md (audit E5). `tools/exe_game.py` runs the
level start and the game turn with every routine live; this hooks the pool's
entry points and logs, in the order they happen:

  ["M", turn, type, sub, owner, idx, t2e, caller]   FUN_004ed8a0 (main create)
  ["L", turn, type, sub, owner, idx, t2e, caller]   FUN_004edbd0 (light create)
  ["K", turn, idx, type, sub, caller]               FUN_004edcf0 (delete) or
                                                    FUN_00401ba0 (FUN_004ef180's
                                                    unlink; type already 0)
  ["X", turn, idx, type, sub, caller]               the light deletes (0x4ef4ce,
                                                    0x4ef6d5, 0x4ee26d)

`idx` is the record's +0x24 (-1 when the create handed out nothing) and `t2e`
the stagger byte [0x96eac1 + type] the allocator copied into +0x2e (some type
inits overwrite +0x2e afterwards; the copy is what the counter says). `turn` is [0x89d188] when the event happens
(0 through the level load). Our side (`Main --pool-trace FILE`, written from
sim/ThingPool.gd's trace) logs the same records without the caller.
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

CREATE_RETS = (0x4edad6, 0x4edcb6, 0x4edcc7)   # the creates' `ret`s
LIGHT_DELETES = (0x4ef4ce, 0x4ef6d5, 0x4ee26d)  # each `dec [0x89c655]`


class PoolWatch:
    def __init__(self, g):
        from unicorn import UC_HOOK_CODE
        from unicorn.x86_const import UC_X86_REG_ESP, UC_X86_REG_EAX, \
            UC_X86_REG_ESI, UC_X86_REG_ECX
        self.g = g
        self.events = []
        self._open = []
        r = g.o.read
        T = __import__('exe_game').GAME_TURN

        def create(kind):
            def h(uc, addr, size, _):
                esp = uc.reg_read(UC_X86_REG_ESP)
                ty = r(esp + 4, 1)
                # +0x2e as the allocator copies it: the type's stagger byte
                # now (a type's own init may overwrite +0x2e afterwards, as
                # MOVE_RS_PILLAR's does).
                ev = [kind, r(T), ty, r(esp + 8, 1), r(esp + 12, 1),
                      None, r(0x96eac1 + ty, 1) if ty < 12 else 0, r(esp)]
                self.events.append(ev)
                self._open.append(ev)
            return h

        def ret(uc, addr, size, _):
            if not self._open:
                return
            ev = self._open.pop()
            v = uc.reg_read(UC_X86_REG_EAX)
            ev[5] = r(v + 0x24, 2) if v else -1
            if not v:
                ev[6] = -1

        def kill(uc, addr, size, _):
            esp = uc.reg_read(UC_X86_REG_ESP)
            t = r(esp + 4)
            self.events.append(['K', r(T), r(t + 0x24, 2), r(t + 0x2a, 1),
                                r(t + 0x2b, 1), r(esp)])

        def lkill(uc, addr, size, _):
            t = uc.reg_read(UC_X86_REG_ECX if addr == 0x4ee26d else UC_X86_REG_ESI)
            self.events.append(['X', r(T), r(t + 0x24, 2), r(t + 0x2a, 1),
                                r(t + 0x2b, 1), addr])

        u = g.uc
        u.hook_add(UC_HOOK_CODE, create('M'), begin=0x4ed8a0, end=0x4ed8a0)
        u.hook_add(UC_HOOK_CODE, create('L'), begin=0x4edbd0, end=0x4edbd0)
        for a in CREATE_RETS:
            u.hook_add(UC_HOOK_CODE, ret, begin=a, end=a)
        u.hook_add(UC_HOOK_CODE, kill, begin=0x4edcf0, end=0x4edcf0)
        # FUN_004ef180 (the per-type destroy) unlinks onto the dying list
        # through FUN_00401ba0 and sets +0x2e = 3 itself (0x4ef1ba ...).
        u.hook_add(UC_HOOK_CODE, kill, begin=0x401ba0, end=0x401ba0)
        for a in LIGHT_DELETES:
            u.hook_add(UC_HOOK_CODE, lkill, begin=a, end=a)


def run(level, turns, per_turn=None):
    import exe_game as E
    g = E.Game()
    w = PoolWatch(g)
    g.load(level)
    if per_turn:
        per_turn(g, w)
    for _ in range(turns):
        g.turn()
        if per_turn:
            per_turn(g, w)
    return g, w


def trace(level, turns, path):
    g, w = run(level, turns)
    with open(path, 'w') as f:
        for e in w.events:
            f.write(json.dumps(e) + '\n')
    return w.events


def load(path):
    return [json.loads(l) for l in open(path) if l.strip()]


def norm(e, exe):
    if e[0] in ('M', 'L'):
        return [e[0], e[1], e[2], e[3], e[5], e[6]] if exe else list(e[:6])
    return ['K', e[1], e[2]]


def diff(exe_path, ours_path, out=print, limit=40, turns=True):
    """Compare create/delete sequences turn by turn. Ours carries no caller;
    the light pool's index is compared like the main pool's."""
    # exe rows carry the owner and caller; ours ["M", turn, type, sub, idx,
    # t2e] and ["K", turn, idx] for either pool's delete.
    ex = [norm(e, True) for e in load(exe_path)]
    ou = [norm(e, False) for e in load(ours_path)]
    # turns=False compares the sequence alone (index, +0x2e, type), so a
    # subsystem that runs a turn early or late does not hide every later
    # index; the turn offsets are then summarised.
    def key(e):
        return tuple(e) if turns else (e[0],) + tuple(e[2:])
    n = min(len(ex), len(ou))
    first = None
    for i in range(n):
        if key(ex[i]) != key(ou[i]):
            first = i
            break
    if not turns:
        import collections
        off = collections.Counter(ou[i][1] - ex[i][1] for i in range(first if first is not None else n))
        out('POOL: turn offsets (ours - exe) over the matching prefix: %s' % dict(off))
    if first is None and len(ex) == len(ou):
        out('POOL: identical, %d events (creates %d, deletes %d)' % (
            n, sum(1 for e in ex if e[0] in 'ML'), sum(1 for e in ex if e[0] in 'KX')))
        return 0
    if first is None:
        first = n
    # Coverage past the first difference: per turn, the multiset of creates
    # (type, subtype) on each side; a turn listed here made a different SET of
    # things, not just a different order.
    import collections
    def per_turn(evs):
        d = collections.defaultdict(collections.Counter)
        for e in evs:
            if e[0] in ('M', 'L'):
                d[e[1]][(e[2], e[3])] += 1
        return d
    pe, po = per_turn(ex), per_turn(ou)
    bad = [t for t in sorted(set(pe) | set(po)) if pe.get(t) != po.get(t)]
    out('POOL: %d turns with creates; %d differ in what they create%s' % (
        len(set(pe) | set(po)), len(bad), (': ' + ', '.join(
            '%d (exe-ours %s)' % (t, dict((pe.get(t, collections.Counter())
                                           - po.get(t, collections.Counter())) +
                                          collections.Counter({('ours',) + k: v for k, v in
                                           (po.get(t, collections.Counter()) -
                                            pe.get(t, collections.Counter())).items()})))
            for t in bad[:12])) if bad else ''))
    out('POOL: first difference at event %d (turn %s); %d exe / %d ours events'
        % (first, ex[first][1] if first < len(ex) else '-', len(ex), len(ou)))
    for i in range(max(0, first - 4), min(max(len(ex), len(ou)), first + limit)):
        a = ex[i] if i < len(ex) else None
        b = ou[i] if i < len(ou) else None
        mark = '  ' if (a and b and key(a) == key(b)) else '!!'
        out('%s %5d exe %-46s ours %s' % (mark, i, json.dumps(a), json.dumps(b)))
    return 1


def main(argv):
    if len(argv) < 2:
        raise SystemExit(__doc__)
    cmd = argv[1]
    if cmd == 'trace':
        ev = trace(int(argv[2]), int(argv[3]), argv[4])
        print('%d events' % len(ev))
    elif cmd == 'diff':
        sys.exit(diff(argv[2], argv[3], turns='--any-turn' not in argv))
    elif cmd == 'check':
        import subprocess
        level, turns = int(argv[2]), int(argv[3])
        tmp = os.environ.get('TMPDIR', '/tmp')
        ep = os.path.join(tmp, 'pool_exe_%d.jsonl' % level)
        op = os.path.join(tmp, 'pool_ours_%d.jsonl' % level)
        trace(level, turns, ep)
        import exe_lockstep as L
        L.ours_trace(level, turns, os.path.join(tmp, 'pool_state_%d.jsonl' % level),
                     extra=('--pool-trace', op))
        sys.exit(diff(ep, op, turns='--any-turn' not in argv))
    else:
        raise SystemExit(__doc__)


if __name__ == '__main__':
    main(sys.argv)
