#!/usr/bin/env python3
"""Match every routine of D3DPopTB.exe against D3DPopTBUW.exe and report what
differs.

The Undiscovered Worlds executable is a later link (PE timestamp 1999-02-19,
against 1998-11-25 for the base D3D build) of the same engine. Every address
moved, so a byte compare says nothing. This tool pairs the two images
routine by routine and then says, for each pair, whether the code computes
the same thing.

  1. CHUNKS. .text is cut at every rel32 call target and every relocated
     pointer into .text (function pointers, jump-table entries). Each chunk
     is disassembled linearly; its SIGNATURE is the instruction stream with
     every relocated dword and every call/jmp rel32 displacement masked, so
     layout disappears and only operations and immediates remain.
  2. EXACT. A signature found exactly once in each image pairs the chunks.
  3. PROPAGATE. A paired chunk's call targets and relocated code pointers,
     taken in order, pair the chunks they name — this reaches routines whose
     bytes changed, which the exact pass cannot.
  4. DATA MAP. Every paired chunk contributes (base, UW) pairs for each
     relocated data operand. Those fall into runs of constant delta; the runs
     are the address map of every table the converters read.
  5. REPORT. Chunks still unpaired (base-only: removed; UW-only: added) and
     paired chunks whose signatures differ (changed), each with the routine
     (enclosing call target) it belongs to.

Usage:
  python3 tools/uw_match.py [--json OUT] [--soft]   # --soft: popTB/popTBUW
"""
import argparse
import bisect
import collections
import hashlib
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import twin_match as tm   # noqa: E402

GAME = tm.GAME
BASE = os.path.join(GAME, 'D3DPopTB.exe')
UW = os.path.join(GAME, 'D3DPopTBUW.exe')
SOFT_BASE = os.path.join(GAME, 'popTB.exe')
SOFT_UW = os.path.join(GAME, 'popTBUW.exe')


class Code:
    """One image's .text cut into chunks with masked signatures."""

    def __init__(self, path):
        self.img = img = tm.Image(path)
        lo, hi = img.text_lo, img.text_hi
        starts = set(tm.call_targets(img))
        self.ptrs = {}                       # reloc site -> value
        for r in img.relocs:
            v = int.from_bytes(img.bytes_at(r, 4), 'little')
            self.ptrs[r] = v
            if lo <= v < hi:
                starts.add(v)
        self.routines = sorted(tm.call_targets(img))
        starts.add(lo)
        self.starts = sorted(s for s in starts if lo <= s < hi)
        self.chunks = {}                     # start -> dict
        cs = img.cs
        cs.detail = False
        for k, s in enumerate(self.starts):
            e = self.starts[k + 1] if k + 1 < len(self.starts) else hi
            raw = bytes(img.bytes_at(s, e - s))
            sig = bytearray(raw)
            calls, ptrs, n = [], [], 0
            pos = 0
            for (a, size, mn, ops) in cs.disasm_lite(raw, s):
                pos = a - s + size
                n += 1
                b0 = raw[a - s]
                if mn in ('call', 'jmp') and b0 in (0xe8, 0xe9) and size == 5:
                    t = a + 5 + int.from_bytes(raw[a - s + 1:a - s + 5],
                                               'little', signed=True)
                    sig[a - s + 1:a - s + 5] = b'\0\0\0\0'
                    if mn == 'call':
                        calls.append(t)
            for r in range(s, e):
                if r in self.ptrs:
                    ptrs.append((r - s, self.ptrs[r]))
                    sig[r - s:r - s + 4] = b'\xaa\xaa\xaa\xaa'
            sig = bytes(sig[:max(pos, 0)] if pos else sig)
            # Trailing int3/nop padding is alignment, not code.
            sig = sig.rstrip(b'\xcc\x90')
            self.chunks[s] = dict(
                start=s, end=e, sig=hashlib.sha1(sig).hexdigest(),
                raw=sig, calls=calls, ptrs=ptrs, n=n)

    def routine_of(self, va):
        k = bisect.bisect_right(self.routines, va) - 1
        return self.routines[k] if k >= 0 else None


def match(a, b):
    pairs = {}
    by_a = collections.defaultdict(list)
    by_b = collections.defaultdict(list)
    for s, c in a.chunks.items():
        by_a[c['sig']].append(s)
    for s, c in b.chunks.items():
        by_b[c['sig']].append(s)
    for sig, xs in by_a.items():
        ys = by_b.get(sig, [])
        if len(xs) == 1 and len(ys) == 1:
            pairs[xs[0]] = ys[0]
    # Sequential neighbours: a run of unique pairs brackets the chunks between
    # them; when both gaps hold the same number of chunks, pair them in order.
    def fill_gaps():
        added = 0
        sa = a.starts
        ia = {s: k for k, s in enumerate(sa)}
        sb = b.starts
        ib = {s: k for k, s in enumerate(sb)}
        keys = sorted(pairs)
        for x0, x1 in zip(keys, keys[1:]):
            y0, y1 = pairs[x0], pairs[x1]
            if y1 <= y0:
                continue
            ga = sa[ia[x0] + 1:ia[x1]]
            gb = sb[ib[y0] + 1:ib[y1]]
            if ga and len(ga) == len(gb):
                for x, y in zip(ga, gb):
                    if x not in pairs:
                        pairs[x] = y
                        added += 1
        return added

    def propagate():
        added = 0
        rev = {v: k for k, v in pairs.items()}
        for x, y in list(pairs.items()):
            ca, cb = a.chunks[x], b.chunks[y]
            la = ca['calls'] + [v for _, v in ca['ptrs']
                                if a.img.text_lo <= v < a.img.text_hi]
            lb = cb['calls'] + [v for _, v in cb['ptrs']
                                if b.img.text_lo <= v < b.img.text_hi]
            if len(la) != len(lb):
                continue
            for p, q in zip(la, lb):
                if p in a.chunks and q in b.chunks and p not in pairs \
                        and q not in rev:
                    pairs[p] = q
                    rev[q] = p
                    added += 1
        return added

    while propagate() + fill_gaps():
        pass
    return pairs


def data_map(a, b, pairs):
    """(base, UW) data pairs from relocated operands of paired chunks with
    identical signatures (so operand k means the same thing in both)."""
    votes = collections.Counter()
    for x, y in pairs.items():
        ca, cb = a.chunks[x], b.chunks[y]
        if ca['sig'] != cb['sig'] or len(ca['ptrs']) != len(cb['ptrs']):
            continue
        for (_, p), (_, q) in zip(ca['ptrs'], cb['ptrs']):
            if not (a.img.text_lo <= p < a.img.text_hi):
                votes[(p, q)] += 1
    m = {}
    for (p, q), n in votes.most_common():
        m.setdefault(p, q)
    return m


def runs(m):
    """Collapse a data map into runs of constant delta."""
    out = []
    for p in sorted(m):
        d = m[p] - p
        if out and out[-1][2] == d:
            out[-1][1] = p
            out[-1][3] += 1
        else:
            out.append([p, p, d, 1])
    return out


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument('--json')
    ap.add_argument('--soft', action='store_true')
    ap.add_argument('--show', type=int, default=60)
    args = ap.parse_args(argv)
    pa, pb = (SOFT_BASE, SOFT_UW) if args.soft else (BASE, UW)
    a, b = Code(pa), Code(pb)
    pairs = match(a, b)
    rev = {v: k for k, v in pairs.items()}
    same = [x for x, y in pairs.items()
            if a.chunks[x]['sig'] == b.chunks[y]['sig']]
    changed = sorted(x for x, y in pairs.items()
                     if a.chunks[x]['sig'] != b.chunks[y]['sig'])
    only_a = sorted(s for s in a.chunks if s not in pairs)
    only_b = sorted(s for s in b.chunks if s not in rev)
    size = lambda c: c['end'] - c['start']
    print('%s: %d chunks   %s: %d chunks' % (os.path.basename(pa),
          len(a.chunks), os.path.basename(pb), len(b.chunks)))
    print('paired %d (identical %d, changed %d); base-only %d (%d bytes); '
          'UW-only %d (%d bytes)' % (
              len(pairs), len(same), len(changed), len(only_a),
              sum(size(a.chunks[s]) for s in only_a), len(only_b),
              sum(size(b.chunks[s]) for s in only_b)))
    dm = data_map(a, b, pairs)
    rr = runs(dm)
    big = [r for r in rr if r[3] >= 3]
    print('data map: %d addresses in %d runs (%d runs of 3+)'
          % (len(dm), len(rr), len(big)))
    doc = dict(
        base=os.path.basename(pa), uw=os.path.basename(pb),
        pairs={'%x' % k: '%x' % v for k, v in sorted(pairs.items())},
        changed=[dict(base='%x' % x, uw='%x' % pairs[x],
                      base_routine='%x' % (a.routine_of(x) or 0),
                      base_bytes=size(a.chunks[x]),
                      uw_bytes=size(b.chunks[pairs[x]])) for x in changed],
        base_only=[dict(base='%x' % s, routine='%x' % (a.routine_of(s) or 0),
                        bytes=size(a.chunks[s])) for s in only_a],
        uw_only=[dict(uw='%x' % s, routine='%x' % (b.routine_of(s) or 0),
                      bytes=size(b.chunks[s])) for s in only_b],
        data_runs=[dict(lo='%x' % r[0], hi='%x' % r[1], delta=r[2], n=r[3])
                   for r in rr],
        data_map={'%x' % k: '%x' % v for k, v in sorted(dm.items())})
    if args.json:
        with open(args.json, 'w') as f:
            json.dump(doc, f, indent=1)
    for title, rows in (('CHANGED', doc['changed']),
                        ('BASE-ONLY', doc['base_only']),
                        ('UW-ONLY', doc['uw_only'])):
        print('--- %s (%d)' % (title, len(rows)))
        for r in rows[:args.show]:
            print('  ', r)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
