#!/usr/bin/env python3
"""Break a plan's construction into stages, for the original and for ours.

    python3 tools/plan_stages.py SUBTYPE[:N] LOG [LOG ...]

Each LOG is either `tools/exe_build_log.py ... --trace` output or Godot's
`--plan-trace` output (told apart by the PLAN_TRACE_WOOD line's `turn=`
field, which only the exe writes). For the first plan of player 2 that builds
SUBTYPE (7 warrior hut, 5 temple, 4 drum tower, 1 small hut; `:N` takes the
Nth such plan, 1-based, default 1) it prints, in turns from
placement:

  placed     the game turn the plan appeared
  w100       its first 100 wood (the site phase's one load)
  shell      plan state 2 (the building raised)
  w800       the build phase's last wood (the cost)
  build      w800 - shell
  crew1/2    mean crew size in the site phase / the build phase (person-turns
             of the PLAN_TRACE_END histogram per turn of each phase)
  jobs       person-turns per job in the site phase (s1) and build phase (s2)

then the per-column median over the logs given. docs/engine/decodes/
ai_build_order.md §4.
"""
import re
import statistics
import sys

KV = re.compile(r'(\w+)=(\S+)')


def parse(path, subtype, nth=1):
    exe = None
    plan = None
    seen = 0
    out = {}
    for line in open(path, errors='replace'):
        if not line.startswith('PLAN_TRACE_') and not line.startswith('AI_PLAN ') \
                and 'BUILD_COMPLETE' not in line:
            continue
        kv = dict(KV.findall(line.split(' hist=')[0]))
        key = kv.get('id') or kv.get('plan')
        if line.startswith('AI_PLAN ') and kv.get('p') == '2' and int(kv['subtype']) == subtype \
                and plan is None:
            seen += 1
            if seen == nth:
                plan = kv['id']
                out['placed'] = round(int(kv['tick']) * 0.6)
            continue
        if line.startswith('PLAN_TRACE_WOOD'):
            if exe is None:
                exe = 'turn' in kv
            if kv.get('owner', '2') != '2' or int(kv['subtype']) != subtype:
                continue
            if plan is None:
                if key in out.setdefault('_skip', set()):
                    continue
                if 'turn' in kv and int(kv['age']) <= 300 and len(out['_skip']) < nth - 1:
                    out['_skip'].add(key)
                    continue
                plan = key
            if key != plan:
                continue
            age = int(kv['age'])
            if exe and 'placed' not in out:
                out['placed'] = int(kv['turn']) - age
            w = int(kv['wood'])
            if 'w100' not in out and w >= 100:
                out['w100'] = age
            if 'shell' not in out and kv['state'] == '2':
                out['shell'] = age
            out.setdefault('wood', []).append((age, w, int(kv['crew'])))
            out['wmax'] = (age, w)
        elif line.startswith('PLAN_TRACE_STATE') and key == plan and kv['state'] == '2':
            out.setdefault('shell', int(kv['age']))
        elif line.startswith('PLAN_TRACE_END') and key == plan:
            out['end'] = int(kv['age'])
            h = eval(line.split(' hist=')[1].replace('false', 'False').replace('true', 'True'))
            out['hist'] = h
            break
    if 'wmax' in out:
        out['w800'] = out['wmax'][0]
    if 'shell' in out and 'w800' in out:
        out['build'] = out['w800'] - out['shell']
    h = out.get('hist', {})
    jobs = {}
    for k, v in h.items():
        m = re.match(r's(\d):(\d+)/(\d+)', k)
        if m:
            ph, j = int(m.group(1)), int(m.group(2))
            jobs[(ph, j)] = jobs.get((ph, j), 0) + v
    out['jobs'] = jobs
    if 'shell' in out:
        s1 = sum(v for (ph, _), v in jobs.items() if ph == 1)
        s2 = sum(v for (ph, _), v in jobs.items() if ph == 2)
        out['crew1'] = s1 / max(1, out['shell'])
        if 'end' in out:
            out['crew2'] = s2 / max(1, out['end'] - out['shell'])
    return out


def main():
    a = sys.argv[1].split(':')
    subtype = int(a[0])
    nth = int(a[1]) if len(a) > 1 else 1
    cols = ['placed', 'w100', 'shell', 'w800', 'build', 'end', 'crew1', 'crew2']
    rows = []
    print('%-28s' % 'log' + ''.join('%8s' % c for c in cols) + '  jobs (phase:job=person-turns)')
    for p in sys.argv[2:]:
        o = parse(p, subtype, nth)
        rows.append(o)
        cells = []
        for c in cols:
            v = o.get(c)
            cells.append('%8s' % ('-' if v is None else ('%.1f' % v if isinstance(v, float) else v)))
        js = ' '.join('%d:%d=%d' % (ph, j, v) for (ph, j), v in sorted(o['jobs'].items()))
        print('%-28s' % p[-28:] + ''.join(cells) + '  ' + js)
    med = []
    for c in cols:
        vs = [o[c] for o in rows if c in o]
        med.append('%8s' % ('%.1f' % statistics.median(vs) if vs else '-'))
    print('%-28s' % 'MEDIAN' + ''.join(med))
    agg = {}
    for o in rows:
        for k, v in o['jobs'].items():
            agg.setdefault(k, []).append(v)
    print('median person-turns per job: ' + ' '.join(
        '%d:%d=%d' % (ph, j, statistics.median(v + [0] * (len(rows) - len(v))))
        for (ph, j), v in sorted(agg.items())))


if __name__ == '__main__':
    main()
