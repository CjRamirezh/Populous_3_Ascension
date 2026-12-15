#!/usr/bin/env python3
"""Differential execution of routine pairs: D3DPopTB.exe against
D3DPopTBUW.exe, on identical random inputs.

tools/uw_semantic.py finds ~500 routine pairs whose instruction streams still
differ after normalisation, and most of them differ only in register
allocation, spill slots and scheduling. A text diff cannot tell that apart
from a changed rule at this scale; running the code can.

For each pair and each trial:

  * four argument blocks of 0x400 random bytes are allocated (same addresses,
    same contents, in both builds) and passed as the cdecl arguments; ECX/ESI/
    EDI/EBX/EBP point at blocks too, for routines that take `this` in a
    register;
  * the routine runs on its own control-flow body (x86_oracle's `call`); every
    call that leaves the body is stubbed, returning a value from a fixed
    per-trial sequence (0, 1, 2, ... hashed), the same in both builds;
  * every memory WRITE is recorded (address back in base terms, size, value;
    values that are twin image pointers back in base terms), as are the stubbed
    calls (callee in base terms, first four stack arguments) and the return
    value.

A pair whose trace differs on any trial is a BEHAVIOUR difference; a pair
identical on every trial (with real coverage: instructions executed is
reported) is recompilation only. A trial that faults identically in both
builds counts as identical; reading unmapped game data the address map cannot
place is reported as "unmapped".

Usage:
  python3 tools/uw_fuzz.py 0x43d2f0 [0x... ...] [--trials 200]
  python3 tools/uw_fuzz.py --all [--json OUT]   # every pair uw_semantic lists
"""
import argparse
import hashlib
import json
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import twin_oracle as two      # noqa: E402
import uw_oracle as uwo        # noqa: E402
from x86_oracle import Oracle, OracleError   # noqa: E402
from unicorn import UC_HOOK_MEM_WRITE, UC_HOOK_CODE   # noqa: E402

ARG_BYTES = 0x400


class AnyStub(dict):
    """Stub every out-of-body call with a value from a per-trial sequence."""

    def __init__(self, seed, back):
        super().__init__()
        self.seed, self.n, self.back = seed, 0, back

    def __contains__(self, k):
        return True

    def get(self, k, d=None):
        def f(_o):
            self.n += 1
            h = hashlib.sha1(b'%d:%d' % (self.seed, self.n)).digest()[0]
            return (0, 1, 2, 0, 1, 0xffffffff, 0x10, 0)[h & 7]
        return f


def run_one(o, fn, args_blocks, regs, seed, to_base):
    """Execute and return a trace (list) or ('fault', message)."""
    writes = []
    count = [0]

    def on_write(uc, access, addr, size, value, _):
        writes.append((to_base(addr), size, value & ((1 << (8 * size)) - 1)))

    def on_code(uc, addr, size, _):
        count[0] += 1
    h1 = o.uc.hook_add(UC_HOOK_MEM_WRITE, on_write)
    h2 = o.uc.hook_add(UC_HOOK_CODE, on_code)
    stubs = AnyStub(seed, None)
    o.stub_log = []
    try:
        eax = o.call(fn, *args_blocks, stubs=stubs, stub_all=True, regs=regs,
                     max_insns=200_000)
        res = ('ok', eax)
    except OracleError as e:
        msg = str(e)
        res = ('fault', msg.split(' at ')[0][:60])
    except Exception as e:      # noqa: BLE001
        res = ('fault', type(e).__name__)
    finally:
        o.uc.hook_del(h1)
        o.uc.hook_del(h2)
    stack_lo = 0
    return res, writes, list(o.stub_log), count[0]


def compare_pair(d, s, m, base_fn, trials=120, seed0=1):
    rng = random.Random(base_fn ^ seed0)
    uw_fn = m.code[base_fn]
    from x86_oracle import STACK, STACK_SIZE
    stk = (STACK, STACK + STACK_SIZE)

    def base_id(a):
        return a

    def uw_to_base(a):
        if m.soft.base <= a < m.soft.end:
            if m.soft.text_lo <= a < m.soft.text_hi:
                return ('code', a)
            b = m.back_data_addr(a)
            return b if b is not None else ('uw', a)
        return a

    def norm_trace(t, is_uw):
        res, writes, log, n = t
        ws = []
        for a, size, v in writes:
            if stk[0] <= (a if isinstance(a, int) else 0) < stk[1]:
                continue                     # the stack is the compiler's
            if is_uw and size == 4:
                b = m.back_data_addr(v) if (m.soft.base <= v < m.soft.end) else None
                if b is not None:
                    v = b
            ws.append((a, size, v))
        lg = []
        for callee, args in log:
            callee = back_code.get(callee, callee) if is_uw else callee
            if is_uw:
                args = [m.back_data_addr(x) or x if m.soft.base <= x < m.soft.end
                        else x for x in args]
            lg.append((callee, tuple(args)))
        # Writes compared as a final-state map: order within a trial is the
        # scheduler's, the last value at each address is the routine's.
        final = {}
        for a, size, v in ws:
            for k in range(size):
                final[(a + k) if isinstance(a, int) else (a, k)] = (v >> (8 * k)) & 0xff
        return res, final, lg, n
    back_code = {}
    for a, b in m.code.items():
        back_code.setdefault(b, a)
    same = 0
    first = None
    cover = [0, 0]
    unmapped = 0
    for t in range(trials):
        blocks_d, blocks_s = [], []
        d.reset()
        s.reset()
        datas = [bytes(rng.randrange(256) for _ in range(ARG_BYTES))
                 for _ in range(6)]
        for k in range(6):
            pa = d.alloc(ARG_BYTES)
            pb = s.alloc(ARG_BYTES)
            assert pa == pb
            d.uc.mem_write(pa, datas[k])
            s.o.uc.mem_write(pb, datas[k])
            blocks_d.append(pa)
        regs = {'ecx': blocks_d[4], 'esi': blocks_d[5], 'edi': blocks_d[4],
                'ebx': blocks_d[5], 'edx': 0}
        ta = run_one(d, base_fn, blocks_d[:4], regs, t, base_id)
        tb = run_one(s.o, uw_fn, blocks_d[:4], regs, t, uw_to_base)
        na, nb = norm_trace(ta, False), norm_trace(tb, True)
        cover[0] += na[3]
        cover[1] += nb[3]
        if any(isinstance(k, tuple) and k and k[0] == 'uw' for k in nb[1]):
            unmapped += 1
        if na[:3] == nb[:3]:
            same += 1
        elif first is None:
            first = describe(na, nb)
    return dict(base='%x' % base_fn, uw='%x' % uw_fn, trials=trials, same=same,
                insns_base=cover[0] // trials, insns_uw=cover[1] // trials,
                unmapped=unmapped, first=first)


def describe(na, nb):
    out = []
    if na[0] != nb[0]:
        out.append('result %s vs %s' % (na[0], nb[0]))
    da = {k: v for k, v in na[1].items() if nb[1].get(k) != v}
    db = {k: v for k, v in nb[1].items() if na[1].get(k) != v}
    if da or db:
        out.append('writes base-only %s / uw-only %s'
                   % (sorted(da.items(), key=str)[:6], sorted(db.items(), key=str)[:6]))
    if na[2] != nb[2]:
        k = next((i for i, (x, y) in enumerate(zip(na[2], nb[2])) if x != y),
                 min(len(na[2]), len(nb[2])))
        out.append('calls diverge at #%d: %s vs %s' % (
            k, na[2][k:k + 2] if k < len(na[2]) else 'end',
            nb[2][k:k + 2] if k < len(nb[2]) else 'end'))
    return '; '.join(str(x) for x in out)[:600]


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument('fns', nargs='*')
    ap.add_argument('--trials', type=int, default=120)
    ap.add_argument('--all', action='store_true')
    ap.add_argument('--from-json', help='uw_semantic.py --json output')
    ap.add_argument('--json')
    args = ap.parse_args(argv)
    m = uwo.uw_address_map()
    d = Oracle()
    s = two.TwinOracle(m)
    fns = [int(x, 16) for x in args.fns]
    if args.from_json:
        fns += [int(r['base'], 16) for r in json.load(open(args.from_json))]
    out = []
    for fn in fns:
        if fn not in m.code:
            out.append(dict(base='%x' % fn, error='no twin'))
            continue
        try:
            r = compare_pair(d, s, m, fn, args.trials)
        except Exception as e:      # noqa: BLE001
            r = dict(base='%x' % fn, error='%s: %s' % (type(e).__name__, str(e)[:120]))
        out.append(r)
        if 'error' in r:
            print('%s ERROR %s' % (r['base'], r['error']), flush=True)
        else:
            print('%s <-> %s  %3d/%d same  insns %d/%d%s%s' % (
                r['base'], r['uw'], r['same'], r['trials'], r['insns_base'],
                r['insns_uw'], '  unmapped %d' % r['unmapped'] if r['unmapped'] else '',
                '\n    ' + r['first'] if r['first'] else ''), flush=True)
    if args.json:
        with open(args.json, 'w') as f:
            json.dump(out, f, indent=1)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
