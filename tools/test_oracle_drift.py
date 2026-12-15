#!/usr/bin/env python3
"""Regenerate a sample of the exe-oracle fixtures and require the COMMITTED
bytes back (CLAUDE.md rule 3: everything in gamedata/ comes out of a checked-in
script, so a regeneration that disagrees with the commit is drift).

    python3 tools/test_oracle_drift.py              # pinned cases + a timed sample
    python3 tools/test_oracle_drift.py --all        # every case (~1 h)
    python3 tools/test_oracle_drift.py dock_test …  # just these

`test_engine_oracle` holds our GDScript to gamedata/oracle/*.json, so a fixture
that no longer regenerates is a test of nothing anyone can reproduce. The way
it happened before (2026-11-26): the oracle restored the image and heap per
case but not the STACK or the REGISTERS, so a routine's uninitialised locals
read whatever an earlier case left behind (dock_test), and a register the
routine only partly set carried the constant.dat loader's leftovers, which
differ per game copy (flatten_sparkles). Both now start at zero. Two more were
platform leaks: a file opened in the wrong case, which macOS forgives and Linux
does not (r1_effect_lut), and a Python-side double recorded raw, whose last
bit differs between libms (dec4_d3d_body_depth).

The sample is the PINNED cases (the ones that drifted) plus others in an order
that rotates by the day, until POP_ORACLE_DRIFT_BUDGET seconds (default 25)
are spent; a failure names the case, so it can be rerun alone. It needs the
extracted game (oldgamefiles/extracted/D3DPopTB.exe); without it, it SKIPs,
like every other oracle step on a clone without the game.
"""
import contextlib
import datetime
import io
import os
import random
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
GAME = os.path.join(ROOT, 'oldgamefiles', 'extracted')
COMMITTED = os.path.join(ROOT, 'gamedata', 'oracle')
PINNED = ('dock_test', 'flatten_sparkles', 'route_probe', 'r1_effect_lut',
          'dec4_d3d_body_depth')


def regenerate(oc, names, out):
    """Run oracle_cases.main over `names` into `out`; return {name: error}."""
    errs = {}
    for n in names:
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                oc.main(['oracle_cases.py', GAME, out, n])
        except Exception as e:          # a case that dies is drift too
            errs[n] = repr(e)
    return errs


def compare(names, out):
    bad = []
    for n in names:
        a = os.path.join(out, 'oracle', n + '.json')
        b = os.path.join(COMMITTED, n + '.json')
        if not os.path.exists(b):
            bad.append((n, 'no committed fixture'))
        elif not os.path.exists(a):
            bad.append((n, 'not regenerated'))
        elif open(a, 'rb').read() != open(b, 'rb').read():
            bad.append((n, 'bytes differ'))
    return bad


def main(argv):
    if not os.path.exists(os.path.join(GAME, 'D3DPopTB.exe')):
        print('SKIP test_oracle_drift: no oldgamefiles/extracted/D3DPopTB.exe')
        return 0
    sys.path.insert(0, HERE)
    import oracle_cases as oc
    every = [n for n in oc.CASES
             if os.path.exists(os.path.join(COMMITTED, n + '.json'))]
    args = argv[1:]
    budget = float(os.environ.get('POP_ORACLE_DRIFT_BUDGET', 25))
    if args == ['--all']:
        names, budget = every, float('inf')
    elif args:
        names, budget = args, float('inf')
    else:
        rest = [n for n in every if n not in PINNED]
        random.Random(datetime.date.today().toordinal()).shuffle(rest)
        names = list(PINNED) + rest
    done, bad = [], []
    t0 = time.time()
    with tempfile.TemporaryDirectory() as out:
        for n in names:
            if done and n not in PINNED and time.time() - t0 > budget:
                break
            errs = regenerate(oc, [n], out)
            done.append(n)
            bad += [(k, 'generator raised ' + v) for k, v in errs.items()]
            if not errs:
                bad += compare([n], out)
    for n, why in bad:
        print('FAIL oracle fixture %s: %s (rerun: python3 tools/oracle_cases.py '
              'oldgamefiles/extracted gamedata %s)' % (n, why, n))
    print('test_oracle_drift: %d of %d fixtures regenerated in %.0f s, %d drifted'
          % (len(done), len(every), time.time() - t0, len(bad)))
    print('  checked: ' + ' '.join(done))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
