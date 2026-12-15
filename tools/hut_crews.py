#!/usr/bin/env python3
"""Player 2's small huts, stage by stage, with where every crew member came
from — the original's trace against ours. docs/engine/decodes/ai_build_order.md.

    python3 tools/hut_crews.py [--detail] [--type T] [--count N] LOG [LOG ...]

Each LOG is `tools/exe_build_log.py LEVEL TURNS [SEED] --trace` output or
Godot's `--plan-trace` output (told apart by the `turn=` field the exe writes
on PLAN_TRACE_STATE). Plans of building type T (default 1, the small hut) are
numbered in the order player 2 placed them; the first N (default 7) are
reported. The exe reuses plan addresses, so its plans are keyed by
(address, birth turn); ours by id.

Per hut: the placement turn and, in turns from placement, the first 100 wood
(w100), the shell (plan state 2), the last wood change (wfull), the plan's end;
the build phase (wfull - shell), the mean crew in it (crew2), the person-turns
of its job 7 (hauling, j7) and job 2 (free / hammering, j2); then each JOIN as `age:origin@distance`, distance the Chebyshev torus distance
from the joiner's cell to the plan's cell. Origins:

  exe   G-stand / G-hut / G-cmd   gathered by the construct module (state 14 the
                                  turn before), from state 19 / 21 (indoors) / 10
        bored                     state 19 the turn before (the boredom rule B)
        cmd / hut / s<N>          state 10 / 21 / N the turn before
  ours  G-stand / G-hut           Main._ai_join_plan, `tr_origin` out / in
        bored                     the idle turn (Idle.boredom, rule B)
        upg                       an upgrade's lodgers (_begin_plan)
        <fn>                      any other caller

The summary row is the per-column median over the logs; `--detail` prints
every log's huts.
"""
import re
import statistics
import sys

KV = re.compile(r'(\w+)=(\(\d+,\d+\)|\S+)')


def cheb(a, b):
    def d(p, q):
        x = (p - q) % 128
        return min(x, 128 - x)
    return max(d(a[0], b[0]), d(a[1], b[1]))


def cellof(v):
    m = re.match(r'\((\d+),(\d+)\)', v)
    return (int(m.group(1)), int(m.group(2))) if m else None


def origin_exe(kv):
    was, frm = kv.get('was', '-'), kv.get('from', '-')
    if was == '14':
        return {'19': 'G-stand', '21': 'G-hut', '10': 'G-cmd'}.get(frm, 'G-s' + frm)
    return {'19': 'bored', '10': 'cmd', '21': 'hut'}.get(was, 's' + was)


def origin_ours(kv):
    via = kv.get('via', '')
    if '_ai_join_plan' in via:
        return {'in': 'G-hut', 'out': 'G-stand'}.get(kv.get('from', '-'), 'G')
    if via.startswith('turn<_tick_people') or via.startswith('think<_person_think'):
        return 'bored'                  # Idle's turn, or the one-think order's
    if '_begin_plan' in via:
        return 'upg'
    return via.split('<')[0]


def parse(path, btype):
    lines = open(path, errors='replace').read().splitlines()
    exe = any(l.startswith('PLAN_TRACE_STATE turn=') for l in lines[:20000])
    plans = {}              # key -> record
    order = []
    if exe:
        live = {}           # address -> key of the plan now at that address
        for l in lines:
            if not l.startswith('PLAN_TRACE_'):
                continue
            kv = dict(KV.findall(l.split(' hist=')[0]))
            addr = kv.get('plan')
            if addr is None or 'age' not in kv or int(kv.get('subtype', -1)) != btype:
                continue
            age = int(kv['age'])
            if 'turn' in kv:
                born = int(kv['turn']) - age
                if live.get(addr, (None, None))[1] != born and (l.startswith('PLAN_TRACE_STATE') or l.startswith('PLAN_TRACE_JOIN') or l.startswith('PLAN_TRACE_WOOD')):
                    if addr not in live or live[addr][1] != born:
                        key = (addr, born)
                        live[addr] = (key, born)
                        if key not in plans:
                            plans[key] = {'placed': born, 'joins': []}
                            order.append(key)
            if addr not in live:
                continue
            rec = plans[live[addr][0]]
            _fill(rec, l, kv, age, origin_exe)
    else:
        for l in lines:
            if l.startswith('AI_PLAN '):
                kv = dict(KV.findall(l))
                if kv.get('p') == '2' and int(kv['subtype']) == btype:
                    key = kv['id']
                    plans[key] = {'placed': round(int(kv['tick']) * 0.6), 'joins': []}
                    order.append(key)
                continue
            if not l.startswith('PLAN_TRACE_'):
                continue
            kv = dict(KV.findall(l.split(' hist=')[0]))
            key = kv.get('id')
            if key not in plans:
                continue
            _fill(plans[key], l, kv, int(kv['age']), origin_ours)
    for k in order:
        _derive(plans[k])
    return [plans[k] for k in order]


def _fill(rec, l, kv, age, origin):
    if l.startswith('PLAN_TRACE_WOOD'):
        w = int(kv['wood'])
        if 'w100' not in rec and w >= 100:
            rec['w100'] = age
        if 'shell' not in rec and kv['state'] == '2':
            rec['shell'] = age
        rec['wfull'] = age
    elif l.startswith('PLAN_TRACE_STATE') and kv['state'] == '2':
        rec.setdefault('shell', age)
    elif l.startswith('PLAN_TRACE_JOIN'):
        c, pc = cellof(kv.get('cell', '')), cellof(kv.get('pcell', ''))
        d = cheb(c, pc) if c and pc else -1
        rec['joins'].append((age, origin(kv), d))
    elif l.startswith('PLAN_TRACE_END'):
        rec['end'] = age
        h = eval(l.split(' hist=')[1].replace('false', 'False').replace('true', 'True'))
        s2 = sum(v for k, v in h.items() if k.startswith('s2:'))
        rec['j7'] = sum(v for k, v in h.items() if k.startswith('s2:7/'))
        rec['j2'] = sum(v for k, v in h.items() if k.startswith('s2:2/'))
        if 'shell' in rec and age > rec['shell']:
            rec['crew2'] = s2 / (age - rec['shell'])


COLS = ['placed', 'w100', 'shell', 'wfull', 'end', 'build', 'crew2', 'j7', 'j2']


def _derive(rec):
    if 'shell' in rec and 'wfull' in rec:
        rec['build'] = rec['wfull'] - rec['shell']


def summary(rec):
    j = rec['joins']
    g = [d for a, o, d in j if o.startswith('G') and a < 64]
    return {
        'gdist': statistics.median(g) if g else None,
        'gin': sum(1 for a, o, d in j if o == 'G-hut' and a < 64),
        'bored': sum(1 for a, o, d in j if o == 'bored'),
        'joins': len(j),
    }


def main():
    args = sys.argv[1:]
    detail = '--detail' in args
    btype, count = 1, 7
    if '--type' in args:
        btype = int(args[args.index('--type') + 1])
    if '--count' in args:
        count = int(args[args.index('--count') + 1])
    logs = [a for i, a in enumerate(args) if not a.startswith('--')
            and (i == 0 or args[i - 1] not in ('--type', '--count'))]
    runs = [(p, parse(p, btype)[:count]) for p in logs]
    hdr = '%-4s' % 'hut' + ''.join('%8s' % c for c in COLS) + '%8s%6s%7s%7s' % ('gdist', 'G-in', 'bored', 'joins')
    if detail:
        for p, huts in runs:
            print('== %s' % p)
            for i, h in enumerate(huts):
                s = summary(h)
                print('%-4d' % (i + 1) + ''.join('%8s' % (('%.1f' % h[c]) if c == 'crew2' and c in h else h.get(c, '-')) for c in COLS)
                      + '  ' + ' '.join('%d:%s@%d' % j for j in h['joins']))
    print(hdr)
    for i in range(count):
        hs = [h[i] for _, h in runs if len(h) > i]
        if not hs:
            break
        row = '%-4d' % (i + 1)
        for c in COLS:
            v = [h[c] for h in hs if c in h]
            row += '%8s' % (('%.1f' % statistics.median(v)) if v and c == 'crew2'
                            else int(statistics.median(v)) if v else '-')
        ss = [summary(h) for h in hs]
        gd = [s['gdist'] for s in ss if s['gdist'] is not None]
        row += '%8s' % ('%.1f' % statistics.median(gd) if gd else '-')
        row += '%6.1f' % statistics.mean(s['gin'] for s in ss)
        row += '%7.1f' % statistics.mean(s['bored'] for s in ss)
        row += '%7.1f' % statistics.mean(s['joins'] for s in ss)
        print(row + '   (n=%d)' % len(hs))


if __name__ == '__main__':
    main()
