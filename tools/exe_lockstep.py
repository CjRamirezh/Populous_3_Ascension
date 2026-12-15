#!/usr/bin/env python3
"""Run the ORIGINAL game and ours side by side and diff their WORLD STATE
turn by turn — every person and building field both sides model.

    python3 tools/exe_lockstep.py exe LEVEL TURNS OUT.jsonl     # the exe's states
    python3 tools/exe_lockstep.py ours LEVEL TURNS OUT.jsonl    # ours (runs Godot)
    python3 tools/exe_lockstep.py diff EXE.jsonl OURS.jsonl [--turns N]
            [--per-thing] [--ignore field,field]    # one row per thing; skip fields
    python3 tools/exe_lockstep.py check LEVEL TURNS             # all three

docs/audit/exe-lockstep.md. `tools/rng_parity.py` compares the two games' RNG
DRAW streams, which catches any divergence that moves a draw. This compares the
STATE the draws act on, so it also catches a divergence that draws nothing: a
walker one step off, a timer one turn early, a health value, a hut's breeding
accumulator, a state entered on the wrong turn.

The exe side is `tools/exe_game.py` (D3DPopTB.exe's level start and turn body
run whole in Unicorn); after each game turn every live type-1 (person) and
type-2 (building) thing on the live list `[0x890324]` is read at its engine
offsets (docs/engine/person.md's table; buildings: hut-occupancy.md and
sim/Buildings.gd's address notes). Ours is Godot's `--state-trace FILE`
(Main._state_trace_turn), which writes the same fields from the People and
Buildings records at the top of each turn, positions put back into the level
file's frame.

PAIRING. Neither side's id means anything to the other (the exe's is a pool
slot, ours a serial), so things are paired by CREATION ORDER within (type,
subtype, owner): the exe's live list is head-inserted (newest first,
turn_order.md §1) and ours keeps creation order, so the k-th brave of tribe 0
the exe made is paired with the k-th ours made. A pair, once made, is kept for
life (the rite's conversion deletes the wild man and creates a brave on both
sides, so it shows as a death and a birth). A thing that
appears on one side only is held back until its partner appears; the turn gap
is itself reported (field `born`).

A field is compared only where ours models it (a key ours never writes is
skipped, not failed). Positions: the cell always; the sub-cell point only while
ours carries one (`px`/`py` exist on our walkers only). Flag words are compared
under the mask of bits ours ever sets in the run.
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
GODOT = os.environ.get('GODOT') or next(
    (p for p in ('/opt/homebrew/bin/godot', '/usr/local/bin/godot',
                 os.path.expanduser('~/godot/godot')) if os.path.exists(p)), 'godot')

# (our key, exe offset, width, signed). Person: docs/engine/person.md.
PERSON_FIELDS = [
    ('subtype', 0x2b, 1, False), ('owner', 0x2f, 1, False),
    ('state', 0x2c, 1, False), ('state_sub', 0x2d, 1, False),
    ('phase', 0x2e, 1, False), ('px', 0x3d, 2, False), ('py', 0x3f, 2, False),
    ('pz', 0x41, 2, True), ('facing', 0x5d, 2, False), ('speed', 0x5f, 2, True),
    ('max_health', 0x6c, 2, True), ('health', 0x6e, 2, True),
    ('state_timer', 0x70, 2, True), ('prev_state', 0x7d, 1, False),
    ('held', 0x9f, 2, True), ('flags', 0x0c, 4, False), ('flags2', 0x10, 4, False),
    ('flags3', 0x14, 4, False), ('bored', 0x87, 2, False),
]
# Our trace's engine-number columns (Main._state_trace_turn): compared in place
# of the raw key where ours writes them — ours keeps a standing follower in
# state 10 with a `stand` record, which IS engine state 1/17/19.
ENGINE_COLS = {'state': 'estate', 'state_sub': 'esub', 'speed': 'espeed',
               'state_timer': 'etimer'}
# Building: +0x2e the per-thing turn counter (ours "age"), +0xa0 the upgrade
# accumulator (0x40511c), +0xa4 the breeding accumulator (0x404cf3), +0xa6
# occupants (0x404cdc), +0xab door-busy (0x4032e0), +0xad walk-in count.
BUILDING_FIELDS = [
    ('subtype', 0x2b, 1, False), ('owner', 0x2f, 1, False),
    ('state', 0x2c, 1, False), ('age', 0x2e, 1, False),
    ('upgrade', 0xa0, 2, False), ('sprog', 0xa4, 2, False),
    ('occupants', 0xa6, 1, False), ('door_busy', 0xab, 1, False),
    ('entries', 0xad, 1, False),
]
FLAG_KEYS = ('flags', 'flags2', 'flags3')


# --- the exe side ------------------------------------------------------------

def exe_snapshot(g, serials):
    """Every live person and building, oldest first, as our trace writes them.
    `serials` maps a thing pointer to its creation serial (assigned the first
    time the pointer is seen alive; a pointer that left the live list and came
    back is a new thing)."""
    r = g.o.read
    ts = g.things()                   # head first = newest first
    live = set(ts)
    for t in [k for k in serials if k != '_next']:
        if t not in live:
            del serials[t]
    for t in reversed(ts):           # oldest first: serials in creation order
        if t not in serials:
            serials[t] = serials['_next']
            serials['_next'] += 1
    out = {'people': [], 'buildings': []}
    for t in reversed(ts):
        ty = r(t + 0x2a, 1)
        if ty not in (1, 2):
            continue
        fields = PERSON_FIELDS if ty == 1 else BUILDING_FIELDS
        rec = {'serial': serials[t], 'idx': r(t + 0x24, 2)}
        for k, off, w, sg in fields:
            rec[k] = r(t + off, w, sg)
        if rec['owner'] == 255:
            rec['owner'] = -1 if ty == 1 else 255
        rec['gx'] = r(t + 0x3d, 2) >> 9
        rec['gy'] = r(t + 0x3f, 2) >> 9
        out['people' if ty == 1 else 'buildings'].append(rec)
    return out


def exe_trace(level, turns, path):
    import exe_game as E
    g = E.Game()
    g.load(level)
    serials = {'_next': 1}
    with open(path, 'w') as f:
        s = exe_snapshot(g, serials)
        s['turn'] = g.game_turn()
        f.write(json.dumps(s) + '\n')
        for _ in range(turns):
            g.turn()
            s = exe_snapshot(g, serials)
            s['turn'] = g.game_turn()
            f.write(json.dumps(s) + '\n')
    return turns


# --- our side ----------------------------------------------------------------

def ours_trace(level, turns, path, extra=()):
    # ~1.67 harness ticks per game turn (TurnClock.ticks_at), plus margin.
    ticks = int(turns * 1.7) + 10
    # --fixed-fps 60: a headless run without it cannot be replayed (message
    # boxes and the voice clock ride drawn frames; CLAUDE.md, 2026-11-22).
    cmd = ['perl', '-e', 'alarm shift; exec @ARGV', '3000', GODOT, '--headless',
           '--fixed-fps', '60', '--path', ROOT, '--', '--level', str(2000 + level), '--deterministic',
           '--time-scale', '8', '--msg-auto-ok', '--quit-tick', str(ticks),
           '--state-trace', path] + list(extra)
    r = subprocess.run(cmd, capture_output=True, text=True)
    errs = r.stdout.count('SCRIPT ERROR') + r.stderr.count('SCRIPT ERROR')
    if not os.path.exists(path):
        raise SystemExit('no state trace written:\n' + r.stdout[-2000:] + r.stderr[-2000:])
    return errs


# --- the diff ----------------------------------------------------------------

def load(path):
    by_turn = {}
    for line in open(path):
        line = line.strip()
        if line:
            s = json.loads(line)
            by_turn.setdefault(int(s['turn']), s)    # the first line of a turn
    return by_turn


class Pairs:
    """exe serial <-> our order, made by creation order within a class."""
    def __init__(self, kind):
        self.kind = kind
        self.e2o, self.o2e = {}, {}
        self.pending_e, self.pending_o = {}, {}   # class -> [(key, turn)]
        self.born_gaps = []

    def cls(self, rec):
        return (int(rec['subtype']), int(rec['owner']))

    def update(self, turn, exe_recs, our_recs):
        for rec in exe_recs:
            k = rec['serial']
            if k not in self.e2o and all(k != p[0] for v in self.pending_e.values() for p in v):
                self.pending_e.setdefault(self.cls(rec), []).append((k, turn))
        for rec in our_recs:
            k = int(rec['order'])
            if k not in self.o2e and all(k != p[0] for v in self.pending_o.values() for p in v):
                self.pending_o.setdefault(self.cls(rec), []).append((k, turn))
        for c in list(self.pending_e):
            pe, po = self.pending_e.get(c, []), self.pending_o.get(c, [])
            while pe and po:
                (ke, te), (ko, to) = pe.pop(0), po.pop(0)
                self.e2o[ke], self.o2e[ko] = ko, ke
                if te != to:
                    self.born_gaps.append((min(te, to), self.kind, c, te, to))


def diff(exe_path, ours_path, turns=None, out=print, per_pair=False, ignore=()):
    E, O = load(exe_path), load(ours_path)
    common = sorted(set(E) & set(O))
    if turns is not None:
        common = [t for t in common if t <= turns]
    if not common:
        out('no common turns (exe %s..%s, ours %s..%s)' % (
            min(E, default=None), max(E, default=None), min(O, default=None),
            max(O, default=None)))
        return {}
    masks = {k: 0 for k in FLAG_KEYS}
    for t in O:
        for p in O[t]['people']:
            for k in FLAG_KEYS:
                masks[k] |= int(p.get(k, 0))
    first = {}      # (kind, field) -> (turn, exe rec, our rec, exe val, our val)
    counts = {}     # (kind, field) -> number of (turn, thing) mismatches
    pp, pb = Pairs('person'), Pairs('building')
    gone = {}

    pair_first = {}  # (kind, field, exe serial) -> [turn, exe, ours, count, last turn]

    def note(kind, field, turn, e, o, ev, ov):
        if field in ignore:
            return
        if per_pair and e is not None:
            pk = (kind, field, e.get('serial'))
            if pk not in pair_first:
                pair_first[pk] = [turn, ev, ov, 0, turn, e, o]
            pair_first[pk][3] += 1
            pair_first[pk][4] = turn
        key = (kind, field)
        counts[key] = counts.get(key, 0) + 1
        if key not in first:
            first[key] = (turn, e, o, ev, ov)

    for t in common:
        es, os_ = E[t], O[t]
        o_people = [p for p in os_['people'] if not int(p.get('dead', 0))]
        pp.update(t, es['people'], o_people)
        pb.update(t, es['buildings'], os_['buildings'] and
                  [dict(b, order=int(b.get('tno', b.get('id', 0)))) for b in os_['buildings']])
        # population census, by class
        ce, co = {}, {}
        for p in es['people']:
            ce[pp.cls(p)] = ce.get(pp.cls(p), 0) + 1
        for p in o_people:
            co[pp.cls(p)] = co.get(pp.cls(p), 0) + 1
        for c in set(ce) | set(co):
            if ce.get(c, 0) != co.get(c, 0):
                note('census', 'people sub%d o%d' % c, t, None, None, ce.get(c, 0), co.get(c, 0))
        eb = {b['serial']: b for b in es['buildings']}
        ob = {int(b.get('tno', b.get('id', 0))): b for b in os_['buildings']}
        if len(eb) != len(ob):
            note('census', 'buildings', t, None, None, len(eb), len(ob))
        ep = {p['serial']: p for p in es['people']}
        op = {int(p['order']): p for p in o_people}
        for ks, ko in pp.e2o.items():
            e, o = ep.get(ks), op.get(ko)
            if (e is None) != (o is None):
                if (ks, ko) not in gone:
                    gone[(ks, ko)] = t
                    note('person', 'alive', t, e, o, e is not None, o is not None)
                continue
            if e is None:
                continue
            _cmp_person(note, t, e, o, masks)
        for ks, ko in pb.e2o.items():
            e, o = eb.get(ks), ob.get(ko)
            if e is None or o is None:
                if (e is None) != (o is None):
                    note('building', 'alive', t, e, o, e is not None, o is not None)
                continue
            _cmp_building(note, t, e, o)
    for gap in pp.born_gaps + pb.born_gaps:
        note(gap[1], 'born', gap[0], None, None, gap[3], gap[4])

    out('compared turns %d..%d (%d), exe %d people / ours %d at the last'
        % (common[0], common[-1], len(common), len(E[common[-1]]['people']),
           len([p for p in O[common[-1]]['people'] if not int(p.get('dead', 0))])))
    rows = sorted(first.items(), key=lambda kv: (kv[1][0], kv[0]))
    out('FIRST DIVERGENCE PER FIELD (turn = the state after that game turn):')
    for (kind, field), (turn, e, o, ev, ov) in rows:
        who = ''
        if e is not None or o is not None:
            r = e or o
            who = ' sub%s o%s exe#%s ours#%s cell(%s,%s)' % (
                r.get('subtype'), r.get('owner'), e and e.get('serial'),
                o and (o.get('thing') or o.get('order') or o.get('tno')), r.get('gx'), r.get('gy'))
            if e is not None and o is not None:
                who += ' st %s/%s' % (e.get('state'), o.get('estate', o.get('state')))
        out('  t%-5d %-9s %-18s exe %-12s ours %-12s (%d mismatches)%s'
            % (turn, kind, field, _fmt(ev), _fmt(ov), counts[(kind, field)], who))
    if not rows:
        out('  none')
    if per_pair:
        out('FIRST DIVERGENCE PER FIELD AND THING (exe serial; count; last turn):')
        for (kind, field, ser), (turn, ev, ov, n, last, e, o) in sorted(
                pair_first.items(), key=lambda kv: (kv[1][0], kv[0][1], kv[0][2])):
            out('  t%-5d %-9s %-12s exe#%-5s sub%s o%s  exe %-12s ours %-12s n=%d last t%d st %s/%s'
                % (turn, kind, field, ser, e.get('subtype'), e.get('owner'), _fmt(ev), _fmt(ov),
                   n, last, e.get('state'), o.get('estate', o.get('state')) if o else None))
    return first


def _fmt(v):
    if isinstance(v, int) and v > 0xffff:
        return '0x%x' % v
    return str(v)


def _cmp_person(note, t, e, o, masks):
    if (e['gx'], e['gy']) != (int(o['gx']), int(o['gy'])):
        note('person', 'cell', t, e, o, (e['gx'], e['gy']), (int(o['gx']), int(o['gy'])))
    for k, _off, _w, _s in PERSON_FIELDS:
        ok = ENGINE_COLS.get(k, k)
        if ok not in o:
            ok = k
        if ok not in o:
            continue
        ev, ov = e[k], int(o[ok])
        if k in FLAG_KEYS:
            m = masks[k]
            ev, ov = ev & m, ov & m
        if k in ('facing',):
            ev, ov = ev & 0x7ff, ov & 0x7ff
        if k in ('px', 'py'):
            ov &= 0xffff
        if ev != ov:
            note('person', k, t, e, o, ev, ov)
    # The pool record +0x24 (ours `pool`, sim/ThingPool.gd, audit E5).
    if 'pool' in o and int(o['pool']) >= 0 and e['idx'] != int(o['pool']):
        note('person', 'pool', t, e, o, e['idx'], int(o['pool']))


def _cmp_building(note, t, e, o):
    if (e['gx'], e['gy']) != (int(o['gx']), int(o['gy'])):
        note('building', 'cell', t, e, o, (e['gx'], e['gy']), (int(o['gx']), int(o['gy'])))
    for k, _off, _w, _s in BUILDING_FIELDS:
        if k not in o:
            continue
        ev, ov = e[k], int(o[k])
        if k == 'age':
            ev, ov = ev & 0xff, ov & 0xff
        if ev != ov:
            note('building', k, t, e, o, ev, ov)
    if 'pool' in o and int(o['pool']) >= 0 and e['idx'] != int(o['pool']):
        note('building', 'pool', t, e, o, e['idx'], int(o['pool']))


def main():
    a = sys.argv[1:]
    if not a:
        print(__doc__)
        return 2
    if a[0] == 'exe':
        exe_trace(int(a[1]), int(a[2]), a[3])
    elif a[0] == 'ours':
        print('script errors:', ours_trace(int(a[1]), int(a[2]), a[3]))
    elif a[0] == 'diff':
        turns = int(a[a.index('--turns') + 1]) if '--turns' in a else None
        ign = tuple(a[a.index('--ignore') + 1].split(',')) if '--ignore' in a else ()
        diff(a[1], a[2], turns, per_pair='--per-thing' in a, ignore=ign)
    elif a[0] == 'check':
        level, turns = int(a[1]), int(a[2])
        tmp = os.environ.get('TMPDIR', '/tmp')
        e = os.path.join(tmp, 'lockstep_exe_%d.jsonl' % level)
        o = os.path.join(tmp, 'lockstep_ours_%d.jsonl' % level)
        exe_trace(level, turns, e)
        print('ours script errors:', ours_trace(level, turns, o))
        diff(e, o, turns)
    return 0


if __name__ == '__main__':
    sys.exit(main())
