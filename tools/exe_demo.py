#!/usr/bin/env python3
"""Play a shipped ROLLING DEMO in the original game, run in Unicorn.

    python3 tools/exe_demo.py N [--split 256] [--json out.json]   # N = 1..6

docs/formats/rolling-demo.md §9. `tools/exe_game.py` runs D3DPopTB.exe's
single-player turn body in Unicorn; this opens a replay the way the playlist
does — `FUN_004b3ed0()` with the entry's number in `[0x98f748]`: the GP/GM/CP files, the snapshot restored whole by
`FUN_00428210` and re-derived by `FUN_00442b50` — and then runs that same turn
body until the replay's own per-turn player `FUN_004b3920` (the first routine
of the body) reaches the GP sentinel and clears mode bit 0x10.

Every order the replay executes passes through `0x4b3aad`: the check word
`FUN_004439d0()` is computed and compared with the recorded one at
`0x4b3ab2`. A code hook there reads both, so the run reports, per order, the
engine's own check word against the recording — 1.02 playing the September
1998 snapshots — and the order id executed next. The same per-order record
(turn, id, recorded word, engine word, the local shaman's cell, people per
tribe) is what `--json` writes for comparing with our replay
(`--rolling-demo N` in Godot logs ours as `ROLLING_DEMO check ...`).

One routine is skipped beyond exe_game's: `FUN_004fca00`, the pointer-sprite
setter reached from the order executors' UI notify `FUN_0047a550` (it reads a
cursor record no front end has built). The static call graph proves it cannot
reach a writer of the game RNG (`exe_game.skip` refuses otherwise). Nor can
`FUN_0056d200`, a method (`ret 4`) of the object at `[0x89ce71]` that the
person think `FUN_0050d9a0` calls before a sound (0xad) — that object belongs to
the front end and is null here; replay 6 reaches it.
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import exe_game as E  # noqa: E402
from unicorn import UC_HOOK_CODE  # noqa: E402
from unicorn.x86_const import UC_X86_REG_EAX, UC_X86_REG_ESP, UC_X86_REG_EIP  # noqa: E402

CHECK_CMP = 0x4b3ab2        # cmp eax, [esp+0x18]: engine check vs recorded
MODE = 0x98f746
GP_HDR = 0x98f658           # next GP header: turn, u16 len, u8 kind
PLAYERS = 0x89d1c8          # player records, stride 0xc65 (0x4b3abf..0x4b3ad7)
PSTRIDE = 0xc65
NAMES = ('rng', 'pop', 'low idx', 'low sum', 'high idx', 'high sum')


def nibbles(w):
    return [(w >> (4 * i)) & 0xf for i in range(6)]


class Demo(E.Game):
    def __init__(self, n, split=None):
        self.split = split
        self.patched = False
        super().__init__()
        self.skip(0x4fca00)
        self.skip_args(0x56d200, 1)
        # The two sprite directories the turn reads sizes from (records
        # {ptr, u16 w, u16 h}: pointer-and-markers.md) — built by the front
        # end's art load, which this runner does not run.
        self.bank(0x59df14, 'hfx0-0.dat')
        self.bank(0x59df10, 'POINT0-0.DAT')
        self.n = n
        self.checks = []
        self.uc.hook_add(UC_HOOK_CODE, self._chk, begin=CHECK_CMP, end=CHECK_CMP)
        self.o.write(0x98f748, 2, n)        # the playlist entry's replay number
        if self.call(0x4b3ed0) != 1:
            raise SystemExit('replay %d did not open' % n)

    def call(self, fn, *args, **kw):
        if not self.patched:
            # Before the first instruction runs (Unicorn keeps translated
            # blocks, so code is patched before it is ever executed).
            self.patched = True
            if self.split is not None:
                # The free-list split, 0x280 in 1.02 at all four sites (the
                # rebuild 0x4ee33f, the free 0x401b66, the allocator's two
                # unlinks 0x4ed96d / 0x4eda0f); `--split 256` plays the
                # recording build's (rolling-demo.md §4.1).
                self.o.write(0x4ee340, 4, self.split)
                self.o.write(0x401b6a, 2, self.split)
                self.o.write(0x4ed971, 2, self.split)
                self.o.write(0x4eda13, 2, self.split)
        return super().call(fn, *args, **kw)

    def skip_args(self, fn, nargs, ret=0):
        """exe_game.skip for a callee that pops its own arguments (`ret 4*n`)."""
        if E.reaches_rng(fn):
            raise SystemExit('refusing to skip 0x%x: it can reach an RNG writer' % fn)

        def h(uc, addr, size, _):
            esp = uc.reg_read(UC_X86_REG_ESP)
            uc.reg_write(UC_X86_REG_EAX, ret)
            uc.reg_write(UC_X86_REG_ESP, esp + 4 + 4 * nargs)
            uc.reg_write(UC_X86_REG_EIP, self.o.read(esp))
        self.uc.hook_add(UC_HOOK_CODE, h, begin=fn, end=fn)

    def bank(self, slot, name):
        import struct
        d = open(self.find(name), 'rb').read()
        assert d[:4] == b'PSFB', name
        n = struct.unpack_from('<I', d, 4)[0]
        buf = self.halloc(len(d))
        self.uc.mem_write(buf, d)
        for k in range(n):
            off = struct.unpack_from('<I', d, 8 + 8 * k)[0]
            self.o.write(buf + 8 + 8 * k, 4, buf + off)
        self.o.write(slot, 4, buf + 8)

    def shaman(self, p=0):
        t = self.o.read(PLAYERS + PSTRIDE * p + 0x89d)
        if not t:
            return None
        x, y = self.o.read(t + 0x3d, 2), self.o.read(t + 0x3f, 2)
        return (x >> 9, y >> 9)

    def people(self):
        return [self.o.read(PLAYERS + PSTRIDE * p + 0x91d, 2) for p in range(4)]

    def _chk(self, uc, addr, size, _):
        ours = uc.reg_read(UC_X86_REG_EAX)
        esp = uc.reg_read(UC_X86_REG_ESP)
        want = self.o.read(esp + 0x18)
        # the order slot follows the check in the stack buffer: +0xc is its id
        oid = self.o.read(esp + 0x1c + 0xc, 1)
        self.checks.append({'turn': self.game_turn(), 'id': oid, 'want': want & 0xffffff,
                            'exe': ours & 0xffffff, 'shaman': self.shaman(),
                            'people': self.people()})

    def run(self, cap=4000):
        """Turns until the replay's orders stop; logs each turn the local
        player's shaman pointer `+0x89d` goes from set to clear (or back)."""
        k = 0
        self.shaman_log = []
        had = self.shaman() is not None
        while self.o.read(MODE, 2) & 0x10 and k < cap:
            where = self.shaman()
            self.turn()
            k += 1
            now = self.shaman()
            if (now is not None) != had:
                self.shaman_log.append((self.game_turn(), 'back' if now else 'lost', where))
                had = now is not None
        return k


def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 1
    out = sys.argv[sys.argv.index('--json') + 1] if '--json' in sys.argv else None
    split = int(sys.argv[sys.argv.index('--split') + 1], 0) if '--split' in sys.argv else None
    d = Demo(n, split)
    start = d.game_turn()
    turns = d.run()
    first = [None] * 6
    for i, c in enumerate(d.checks):
        a, b = nibbles(c['want']), nibbles(c['exe'])
        off = [NAMES[j] for j in range(6) if a[j] != b[j]]
        for j in range(6):
            if a[j] != b[j] and first[j] is None:
                first[j] = i + 1
        print('order %2d turn %5d id 0x%02x want %06x exe %06x %s shaman %s people %s'
              % (i + 1, c['turn'], c['id'], c['want'], c['exe'],
                 'ALL OK' if not off else 'DRIFT ' + ','.join(off), c['shaman'], c['people']))
    print('replay %d: turns %d..%d (%d run), %d orders; first drift per nibble: %s'
          % (n, start, d.game_turn(), turns, len(d.checks),
             '; '.join('%s %s' % (NAMES[j], first[j] or 'none') for j in range(6))))
    for t, what, where in d.shaman_log:
        print('shaman %s at turn %d (was at %s)' % (what, t, where))
    if out:
        json.dump({'replay': n, 'start': start, 'end': d.game_turn(), 'orders': d.checks,
                   'shaman': d.shaman_log},
                  open(out, 'w'), indent=1)


if __name__ == '__main__':
    main()
