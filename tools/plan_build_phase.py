#!/usr/bin/env python3
"""One plan's build phase across many runs, the original's against ours.
docs/engine/decodes/ai_build_order.md §4.13.

    python3 tools/plan_build_phase.py [--plan SUBTYPE:N] LOG [LOG ...]

Each LOG is `tools/exe_build_log.py ... --trace` or Godot `--plan-trace` output
(read through tools/plan_timeline.py). For player 2's Nth plan of the type
(default 1:2, the second small hut), in turns from placement:

  census  the first job 7 (the first haul)       w100   the first 100 wood
  shell   plan state 2                           end    the plan's end
  build   end - shell
  loads   each load landing after the shell, in turns from the shell
  trips   each job-7 trip after the shell: `door` = the wood was on the door
          cell (step 0x16 found it, step 0x18 targets his own cell), `seekD` =
          step 0x11's search sent him D cells (Chebyshev) to a tree
  walks   each step-2 walk to the door: `dD/Tt` = he started D cells from the
          door cell and took T turns to reach it

then the medians, and every trip pooled.
"""
import os
import re
import statistics
import sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import plan_timeline as P  # noqa: E402


def cell(v):
    m = re.match(r'\((-?\d+),(-?\d+)\)', v)
    return (int(m.group(1)), int(m.group(2))) if m else None


def cheb(a, b):
    def d(p, q):
        return min((p - q) % 128, (q - p) % 128)
    return max(d(a[0], b[0]), d(a[1], b[1]))


def one(path, st, n):
    ev = P.parse(path, st, n)
    r = dict(census=None, w100=None, shell=None, end=None, loads=[], trips=[], walks=[])
    lastw = 0
    start = {}
    for age, e in ev:
        if e.startswith('STATE 2') and r['shell'] is None:
            r['shell'] = age
        if e.startswith('END'):
            r['end'] = age
        if e.startswith('WOOD'):
            w = int(e.split()[1])
            if r['w100'] is None and w >= 100:
                r['w100'] = age
            if r['shell'] is None and 'state=2' in e:
                r['shell'] = age            # ours prints the shell as a state-2 WOOD line
            elif r['shell'] is not None and 'state=2' in e and w > lastw:
                r['loads'].append(age - r['shell'])
            lastw = w
        m = re.match(r'J7 (\S+) s=0x(\w+) me=(\S+) tgt=(\S+)', e)
        if not m:
            continue
        if r['census'] is None:
            r['census'] = age
        if r['shell'] is None:
            continue
        who, s, me, tg = m.group(1), int(m.group(2), 16), cell(m.group(3)), cell(m.group(4))
        a = age - r['shell']
        if s == 2:
            start[who] = (age, me)
        if s in (0x16, 0x11) and who in start:
            a0, c0 = start.pop(who)
            r['walks'].append('d%d/%dt' % (cheb(c0, me), age - a0))
        if s == 0x16:
            r['trips'].append(['door', a])
        elif s == 0x18:
            if r['trips'] and r['trips'][-1][0] == 'door' and me == tg:
                continue                    # the door cell's wood, taken in place
            if tg and tg != (-1, -1):
                t = ['seek%d' % cheb(me, tg), a]
                if r['trips'] and r['trips'][-1][0] == 'door' and a - r['trips'][-1][1] <= 8:
                    r['trips'][-1] = t      # the door cell was bare: 0x16 -> 0x11 -> 0x18
                else:
                    r['trips'].append(t)
    if r['end'] is not None and r['shell'] is not None:
        r['build'] = r['end'] - r['shell']
    return r


def main():
    args = sys.argv[1:]
    st, n = 1, 2
    if '--plan' in args:
        st, n = (int(x) for x in args[args.index('--plan') + 1].split(':'))
    logs = [a for i, a in enumerate(args) if not a.startswith('--') and (i == 0 or args[i - 1] != '--plan')]
    rows = []
    for p in logs:
        r = one(p, st, n)
        rows.append(r)
        print('%-10s census %4s w100 %4s shell %4s end %4s build %4s loads %-12s trips %-28s walks %s' % (
            os.path.basename(p), r['census'], r['w100'], r['shell'], r['end'], r.get('build'),
            ','.join(map(str, r['loads'])), ' '.join('%s@%d' % tuple(t) for t in r['trips']), ' '.join(r['walks'])))
    print('median', '  '.join('%s %s' % (k, statistics.median([r[k] for r in rows if r.get(k) is not None]) if any(r.get(k) is not None for r in rows) else '-')
                              for k in ('census', 'w100', 'shell', 'end', 'build')))
    dt = [t for r in rows for t in r['trips']]
    print('trips: door cell %d of %d; seek distances %s' % (
        sum(1 for t in dt if t[0] == 'door'), len(dt), sorted(int(t[0][4:]) for t in dt if t[0].startswith('seek'))))


if __name__ == '__main__':
    main()
