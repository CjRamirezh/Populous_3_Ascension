#!/usr/bin/env python3
"""One plan's life, event by event, from either game's trace.
docs/engine/decodes/ai_build_order.md §4.12.

    python3 tools/plan_timeline.py LOG SUBTYPE:N [--who] [--side OTHERLOG]

LOG is `tools/exe_build_log.py ... --trace` output or Godot's `--plan-trace`
output. SUBTYPE:N picks player 2's Nth plan of that building type in
placement order (1 = small hut). Prints, in turns from placement:

  JOIN / LEAVE   crew changes (crew size after, the joiner's origin and cell)
  Jn s=STEP      each step change of a crew member on job 3 (clear), 4 (shoo)
                 or 7 (haul): who, his cell, the target (tree / pile cell) and
                 what he carries
  WOOD           every change of the plan's wood, with the plan state
  STATE / END    the shell (state 2) and the plan's end

Crew members are renamed m1, m2 ... in order of first appearance, so the two
games' traces read side by side. --side prints a second log's timeline next to
the first (each line tagged L / R and the two merged by age).
"""
import re
import sys

KV = re.compile(r'(\w+)=(\([-\d,]+\)|\S+)')


def parse(path, subtype, nth):
    lines = open(path, errors='replace').read().splitlines()
    exe = any(l.startswith('PLAN_TRACE_STATE turn=') for l in lines[:20000])
    events = []
    key = None
    count = 0
    born = {}
    names = {}

    def who(w):
        if w not in names:
            names[w] = 'm%d' % (len(names) + 1)
        return names[w]
    for l in lines:
        if not exe and l.startswith('AI_PLAN '):
            kv = dict(KV.findall(l))
            if kv.get('p') == '2' and int(kv['subtype']) == subtype:
                count += 1
                if count == nth:
                    key = kv['id']
                    events.append((0, 'PLACED turn=%d cell=%s' % (round(int(kv['tick']) * 0.6),
                                                                  l.split(' at ')[1].split(' ')[0])))
            continue
        if not l.startswith('PLAN_TRACE_'):
            continue
        kv = dict(KV.findall(l.split(' hist=')[0]))
        if int(kv.get('subtype', -1)) != subtype or 'age' not in kv:
            continue
        age = int(kv['age'])
        if exe:
            addr = kv['plan']
            if l.startswith('PLAN_TRACE_STATE') and age == 0:
                born[addr] = int(kv['turn'])          # a new plan at this address
                if key is None:
                    count += 1
                    if count == nth:
                        key = (addr, born[addr])
                        events.append((0, 'PLACED turn=%d' % born[addr]))
                        continue
            if key is None or (addr, born.get(addr)) != key:
                continue
        else:
            if kv.get('id') != key:
                continue
        t = l.split(' ')[0]
        if t == 'PLAN_TRACE_JOIN':
            src = kv.get('was', '') and 'was=%s from=%s' % (kv.get('was'), kv.get('from'))
            if not exe:
                src = 'via=%s from=%s' % (kv.get('via', '').split('<')[0], kv.get('from', '-'))
            events.append((age, 'JOIN  %s crew=%s cell=%s %s' % (who(kv['who']), kv['crew'], kv.get('cell', '?'), src)))
        elif t == 'PLAN_TRACE_LEAVE':
            events.append((age, 'LEAVE %s crew=%s state=%s %s' % (who(kv['who']), kv['crew'], kv.get('state'), kv.get('why', ''))))
        elif re.match(r'PLAN_TRACE_J[1-9]$', t):
            events.append((age, '%s %s s=0x%x me=%s tgt=%s carry=%s' % (t[11:], who(kv['who']), int(kv['step']),
                                                                       kv.get('me', '?'), kv.get('tgt', '?'), kv.get('carry', '?'))))
        elif t == 'PLAN_TRACE_WOOD':
            events.append((age, 'WOOD  %s state=%s crew=%s' % (kv['wood'], kv['state'], kv['crew'])))
        elif t == 'PLAN_TRACE_STATE' and kv.get('state') == '2':
            events.append((age, 'STATE 2 (shell)'))
        elif t == 'PLAN_TRACE_END':
            events.append((age, 'END'))
            break
    return events


def main():
    args = sys.argv[1:]
    side = args[args.index('--side') + 1] if '--side' in args else None
    pos = [a for i, a in enumerate(args) if not a.startswith('--') and (i == 0 or args[i - 1] != '--side')]
    st, n = (pos[1].split(':') + ['1'])[:2]
    a = parse(pos[0], int(st), int(n))
    if not side:
        for age, e in a:
            print('%5d  %s' % (age, e))
        return
    b = parse(side, int(st), int(n))
    m = sorted([(x, 0, e) for x, e in a] + [(x, 1, e) for x, e in b], key=lambda r: (r[0], r[1]))
    for age, s, e in m:
        print('%5d  %s %s' % (age, 'L' if s == 0 else 'R', e))


if __name__ == '__main__':
    main()
