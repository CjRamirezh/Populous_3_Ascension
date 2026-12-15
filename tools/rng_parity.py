#!/usr/bin/env python3
"""Where does our game-RNG stream part from the original's?

    python3 tools/rng_parity.py exe LEVEL TURNS OUT.tsv      # the exe's draws
    python3 tools/rng_parity.py ours LEVEL TICKS OUT.tsv     # ours (runs Godot)
    python3 tools/rng_parity.py diff EXE.tsv OURS.tsv [N]    # first divergence
    python3 tools/rng_parity.py check LEVEL TURNS            # all three; exit 1
                                                             # if parity < TURNS

docs/engine/decodes/rng_parity.md. Both games draw ONE stream (seeded
0x09d78afe by `FUN_0042bfa0`), so the VALUE of the i-th draw is the same in
both by construction; what can differ is WHO makes it and WHEN. Each trace is
one line per draw: game turn, value, call site (the exe's: the writing
instruction and its routine; ours: the GDScript stack). The diff walks both in
step and stops at the first draw whose game turn differs, printing the context
on both sides, so the report is "parity holds through turn N; at draw i the
exe's FUN_x draws on turn t and ours draws in Y on turn u".

The exe trace comes from `tools/exe_game.py` (the original game run in
Unicorn, every routine live); ours from Godot's `--rng-trace` (People.rand
logs every draw with its stack). Turn numbers: the exe's `[0x89d188]` at the
draw, ours `People.turn_count` — both 0 at level load and both bumped at the
top of the game turn, so the AI script (which runs before it) draws on the
previous number in both.
"""
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
GODOT = os.environ.get('GODOT') or next(
    (p for p in ('/opt/homebrew/bin/godot', '/usr/local/bin/godot') if os.path.exists(p)), 'godot')

# The exe routines that draw, by name (decodes cited in rng_parity.md).
EXE_NAMES = {
    0x42bfa0: 'level-start seed',
    0x40b170: 'dwelling model variant (rng%3)',
    0x403610: 'building create: smoke roll',
    0x4d5920: 'person create: heading/health',
    0x485b00: 'level object: person +0x87',
    0x432260: 'command executor',
    0x4d2740: 'state enter: speed roll',
    0x4d4f40: 'FUN_004d4f40',
    0x4d6660: 'FUN_004d6660',
}


def exe_trace(level, turns, out):
    import exe_game as E
    g = E.Game()
    g.load(level)
    for _ in range(turns):
        g.turn()
    with open(out, 'w') as f:
        for d in g.draws:
            fn = E.fn_of(d[1])
            f.write('%d\t%d\t%x:%x %s [%s]%s\n' % (d[0], d[2], fn, d[1], EXE_NAMES.get(fn, ''),
                                                  d[3], ' SET' if len(d) > 4 else ''))
    return len(g.draws)


def ours_trace(level, ticks, out, extra=()):
    cmd = ['perl', '-e', 'alarm shift; exec @ARGV', '1500', GODOT, '--headless',
           '--path', ROOT, '--', '--level', str(2000 + level), '--deterministic',
           '--time-scale', '8', '--msg-auto-ok', '--quit-tick', str(ticks),
           '--rng-trace', out] + list(extra)
    r = subprocess.run(cmd, capture_output=True, text=True)
    errs = r.stdout.count('SCRIPT ERROR') + r.stderr.count('SCRIPT ERROR')
    if not os.path.exists(out):
        raise SystemExit('no trace written:\n' + r.stdout[-2000:] + r.stderr[-2000:])
    return errs


def read(path):
    rows = []
    for line in open(path):
        p = line.rstrip('\n').split('\t')
        if len(p) >= 3:
            rows.append((int(p[0]), int(p[1]), p[2]))
    return rows


_WHO_EXE = re.compile(r'\[1/(\d+) o(\d+) ')
_WHO_OURS = re.compile(r'^\[1/(\d+) o(-?\d+) ')


def who(row, exe_side):
    """(subtype, owner) of the PERSON whose think made the draw, or None when
    that side does not know (the exe outside a think, ours outside a tagged
    pass). Wild men are owner 255 in the exe and -1 in ours."""
    m = (_WHO_EXE.search(row[2]) if exe_side else _WHO_OURS.match(row[2]))
    if not m:
        return None
    sub, own = int(m.group(1)), int(m.group(2))
    return (sub, -1 if own == 255 else own)


def same_drawer(e, o):
    a, b = who(e, True), who(o, False)
    return a is None or b is None or a == b


_ID_EXE = re.compile(r'\[1/\d+ o\d+ #(\d+) ')
_ID_OURS = re.compile(r'^\[1/\d+ o-?\d+ #(\d+) ')


class Pairing:
    """The exe's thing index and ours' person serial name the same person
    throughout: the first draw where both sides name one pairs them, and any
    later draw that pairs either with someone else is a divergence. This is
    what tells identical people apart (every wild man is (1, unowned), so the
    (subtype, owner) check cannot see two of them swap)."""
    def __init__(self):
        self.e2o, self.o2e = {}, {}

    def ok(self, e, o):
        m, n = _ID_EXE.search(e[2]), _ID_OURS.match(o[2])
        if not m or not n:
            return True
        a, b = int(m.group(1)), int(n.group(1))
        # The exe's index is a POOL SLOT, reused once its thing is gone (level
        # 3: a wild man's slot becomes a converted brave's), so its side is
        # keyed by the slot AND the class: a reused slot holding a new kind of
        # thing pairs afresh. Ours' serials are never reused; their side keeps
        # the slot alone, so one thing that changes owner in place still pairs.
        ka = (a, who(e, True))
        if self.e2o.get(ka, b) != b or self.o2e.get(b, a) != a:
            return False
        self.e2o[ka], self.o2e[b] = b, a
        return True


def diff(exe, ours, context=6, out=print, by_who=True):
    """Index of the first draw whose turn differs, or whose drawer differs
    (or len of the shorter); the exe's SET rows (the seed) are dropped first.

    The VALUE of the i-th draw is the same in both streams by construction,
    so turn and value alone only test the COUNT of draws per turn: two people
    who swap places in the turn's walk swap values and still compare equal.
    `by_who` also compares the drawer's (subtype, owner) wherever both traces
    name one, which is what catches a draw made in the wrong pass."""
    exe = [r for r in exe if not r[2].endswith(' SET')]
    n = min(len(exe), len(ours))
    first = n
    pair = Pairing()
    why = None
    for i in range(n):
        if exe[i][0] != ours[i][0] or exe[i][1] != ours[i][1] or \
                (by_who and not same_drawer(exe[i], ours[i])):
            first = i
            break
        if by_who and not pair.ok(exe[i], ours[i]):
            first = i
            why = 'person: the pairing of exe and ours ids breaks'
            break
    if first == n:
        last = exe[n - 1][0] if n else -1
        out('parity over all %d compared draws (exe %d, ours %d); last turn %d'
            % (n, len(exe), len(ours), last))
        return first, last
    held = min(exe[first][0], ours[first][0]) - 1
    why = why or ('turn' if exe[first][0] != ours[first][0] else
                  ('value' if exe[first][1] != ours[first][1] else 'drawer %s vs %s'
                   % (who(exe[first], True), who(ours[first], False))))
    out('FIRST DIVERGENT DRAW #%d (%s): exe turn %d, ours turn %d (parity through turn %d)'
        % (first, why, exe[first][0], ours[first][0], held))
    lo = max(0, first - context)
    for i in range(lo, min(n, first + context)):
        mark = '>>' if i == first else '  '
        out('%s %5d  exe t%-5d %-48s | ours t%-5d %s'
            % (mark, i, exe[i][0], exe[i][2][:48], ours[i][0], ours[i][2][:110]))
    return first, held


def main():
    a = sys.argv[1:]
    if not a:
        print(__doc__)
        return 2
    if a[0] == 'exe':
        print(exe_trace(int(a[1]), int(a[2]), a[3]), 'draws')
    elif a[0] == 'ours':
        print('script errors:', ours_trace(int(a[1]), int(a[2]), a[3]))
    elif a[0] == 'diff':
        diff(read(a[1]), read(a[2]), int(a[3]) if len(a) > 3 else 6)
    elif a[0] == 'check':
        level, turns = int(a[1]), int(a[2])
        tmp = os.environ.get('TMPDIR', '/tmp')
        e, o = os.path.join(tmp, 'rngp_exe.tsv'), os.path.join(tmp, 'rngp_ours.tsv')
        exe_trace(level, turns + 20, e)
        # ~1.67 sim ticks per game turn at 20 Hz / 12 Hz, plus the load
        ours_trace(level, int(turns * 1.7) + 200, o)
        _, held = diff(read(e), read(o))
        print('PARITY_TURN %d' % held)
        return 0 if held >= turns else 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
