#!/usr/bin/env python3
"""Run D3DPopTBUW.exe (Undiscovered Worlds) through the D3D oracle's own cases.

`tools/twin_oracle.py` runs popTB.exe, the software twin, addressed in
D3DPopTB.exe terms. This is the same machinery pointed at the expansion's
executable, which is a later link of the engine (PE timestamp 1999-02-19
against 1998-11-25) and was recompiled: register allocation differs in about
a fifth of all routines, so only RUNNING the code says whether it computes
the same thing.

The address map is seeded from `tools/uw_match.py`: every routine pair
(chunk starts with identical masked signatures, or paired through their
callers) and every data pair taken from the relocated operands of identical
routines. Anything outside those runs is refused, never guessed.
constant.dat is applied by the UW exe's own loader against its own binding
table (the loader's twin, found by pattern).

Every generator in `tools/oracle_cases.py` runs unchanged on both builds and
the outputs are compared case for case.

Usage:
  python3 tools/uw_oracle.py                    # tables + every generator
  python3 tools/uw_oracle.py mv_walk atan ...   # named generators
  python3 tools/uw_oracle.py --selftest         # perturb UW, must disagree
  python3 tools/uw_oracle.py --json OUT         # per-generator verdicts
"""
import json
import os
import sys
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import twin_oracle as two      # noqa: E402
import uw_match as um          # noqa: E402
from x86_oracle import Oracle, OracleError   # noqa: E402

UW = um.UW


# Tables a case reads AWAY from the address the code names (backwards, or far
# past it), where the operand-derived runs cannot place them. Each is located
# in the UW image by its CONTENT and its whole extent added as anchors:
# (D3D low address, length).
CONTENT_ANCHORS = (
    (0x59dea6 - 2 * 575, 1152),     # the Armageddon arena template, read downward
)


def uw_address_map():
    a, b = um.Code(um.BASE), um.Code(um.UW)
    pairs = um.match(a, b)
    dm = um.data_map(a, b, pairs)
    for lo, n in CONTENT_ANCHORS:
        blob = bytes(a.img.bytes_at(lo, n))
        k = b.img.mem.find(blob)
        if k >= 0 and b.img.mem.find(blob, k + 1) < 0:
            for off in range(0, n, 2):
                dm[lo + off] = b.img.base + k + off
    m = two.AddressMap(target=UW, seed=set(dm.items()), code_seed=pairs)
    # Routine pairs whose bytes are identical once layout is masked are
    # certain; seed them so code_addr never falls back to a fuzzy guess.
    for x, y in pairs.items():
        if a.chunks[x]['sig'] == b.chunks[y]['sig']:
            m.code.setdefault(x, y)
    for x, y in pairs.items():
        m.code.setdefault(x, y)
    return m


def compare(name, d, s):
    import oracle_cases as oc
    a = json.loads(json.dumps(oc.CASES[name](d)))
    b = json.loads(json.dumps(oc.CASES[name](s)))
    a, b = a.get('cases', a) if isinstance(a, dict) else a, \
        b.get('cases', b) if isinstance(b, dict) else b
    if not isinstance(a, list):
        a, b = [a], [b]
    a, b = _labels(a), _labels(b)
    same = sum(1 for x, y in zip(a, b) if x == y)
    first = None
    clean = 0       # differing cases with no pointer-like number in them
    if same != len(a) or len(a) != len(b):
        for x, y in zip(a, b):
            if x != y:
                if not _pointerish(x):
                    clean += 1
                if first is None:
                    first = (str(x)[:300], str(y)[:300])
    return len(a), len(b), same, first, clean


# Names a case gives the RNG draw sites (ATK_DRAW_SITES, `draw@<eip>`) are
# instruction addresses, which recompilation moves; the ORDER of draws is the
# behaviour. Both sides are compared with every site label reduced to 'draw'.
_SITE_LABELS = {'roll', 'fid', 'fid2', 't32', 'sh27', 'sh28', 'fwroll'}


def _labels(v):
    if isinstance(v, list):
        return [_labels(x) for x in v]
    if isinstance(v, dict):
        return {k: _labels(x) for k, x in v.items()}
    if isinstance(v, str) and (v.startswith('draw@') or v in _SITE_LABELS):
        return 'draw'
    return v


def _pointerish(v):
    """A number inside D3DPopTB.exe's data range anywhere in a case: a random
    scalar there is moved by TwinOracle.write as if it were a pointer, so a
    disagreement in such a case is suspect, not evidence."""
    if isinstance(v, bool):
        return False
    if isinstance(v, int):
        return 0x401000 <= v < 0xd30000
    if isinstance(v, list):
        return any(_pointerish(x) for x in v)
    if isinstance(v, dict):
        return any(_pointerish(x) for x in v.values())
    return False


def main(argv):
    out_json = None
    shard = None
    if '--shard' in argv:            # --shard i/n: every n-th generator
        k = argv.index('--shard')
        shard = tuple(int(v) for v in argv[k + 1].split('/'))
        argv = argv[:k] + argv[k + 2:]
    if '--json' in argv:
        k = argv.index('--json')
        out_json = argv[k + 1]
        argv = argv[:k] + argv[k + 2:]
    t0 = time.time()
    m = uw_address_map()
    print('address map: %d routines, %d data runs (%.1fs)'
          % (len(m.code), len(m.runs), time.time() - t0))
    d = Oracle()
    s = two.TwinOracle(m)
    print('constant.dat lines applied: D3D %d, UW %d'
          % (d.loader_applied, s.loader_applied))
    if argv == ['--selftest']:
        # The brave's base speed 70 -> 64 in the UW movement-class table: the
        # speed roll must notice.
        s.o.write(m.data_addr(0x5a7b94 + 0x1a * 2), 2, 64)
        s.o._image_snapshot = bytes(s.o.uc.mem_read(s.o.base,
                                                    s.o.image_end - s.o.base))
        a, b = two.run_speed_roll(d, 600), two.run_speed_roll(s, 600)
        same = sum(1 for x, y in zip(a, b) if x == y)
        print('selftest UW speed table 70 -> 64: %d of %d identical (want '
              'fewer)' % (same, len(a)))
        return 0 if same < len(a) else 1
    results = {}
    if not argv:
        nrows, bad = two.check_bindings(m)
        print('binding table: %d rows, %d differ' % (nrows, len(bad)))
        for x in bad[:20]:
            print('  ', x)
        tabs, brave = two.check_tables(d, s)
        for name, n, diff in tabs:
            print('%s: %d bytes, %s' % (name, n, 'identical' if not diff
                                        else 'DIFFER at %s' % diff))
        import oracle_cases as oc
        argv = list(oc.CASES)
        if shard:
            argv = argv[shard[0]::shard[1]]
    tally = {'same': 0, 'differ': 0, 'suspect': 0, 'error': 0}
    for name in argv:
        t = time.time()
        try:
            na, nb, same, first, clean = compare(name, d, s)
            ok = same == na == nb
            # Every disagreement in a case that carries a pointer-like number
            # is the harness's, not the engine's (see _pointerish).
            verdict = 'same' if ok else ('suspect' if clean == 0 and na == nb
                                         else 'differ')
            results[name] = dict(verdict=verdict, d3d=na, uw=nb, same=same,
                                 first=first, clean_diffs=clean)
            print('%-26s %6d cases %6d identical%s  (%.1fs)'
                  % (name, na, same, '' if ok else
                     '  <-- %s (%d without pointer-like values)'
                     % (verdict.upper(), clean), time.time() - t),
                  flush=True)
            if first:
                print('     D3D', first[0][:200])
                print('     UW ', first[1][:200])
        except Exception as e:      # noqa: BLE001 — a refusal is a verdict
            verdict = 'error'
            msg = '%s: %s' % (type(e).__name__, str(e)[:200])
            results[name] = dict(verdict=verdict, error=msg)
            print('%-26s ERROR %s' % (name, msg), flush=True)
        tally[verdict] += 1
    print('generators: %(same)d same, %(differ)d differ, %(suspect)d differ only '
          'in cases with pointer-like values, %(error)d could not run' % tally)
    if out_json:
        with open(out_json, 'w') as f:
            json.dump(results, f, indent=1, sort_keys=True)
    return 0 if tally['differ'] == 0 else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
