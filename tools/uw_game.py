#!/usr/bin/env python3
"""Play the same level on D3DPopTB.exe and D3DPopTBUW.exe and compare them
turn by turn.

`tools/exe_game.py` runs the original game — the single-player level start
and then the scheduler's turn body — in Unicorn. This runs it TWICE: once on
the base executable and once on the Undiscovered Worlds one, both fed the SAME
level files, and compares the two games after every turn:

  * the game RNG draw sequence (value of every draw, and the game turn it was
    made on) — any rule that reads the RNG, or moves anyone who later reads
    it, perturbs this within a few turns;
  * the census of live things (type, subtype, owner);
  * every live thing's position, state and health.

The UW executable's addresses come from `tools/uw_oracle.py`'s address map
(routine pairs from `tools/uw_match.py`). Its level directory is "LEVLUW";
`--files levels` (default) serves the base set to both, `--files levluw` the
UW set to both, so the only variable is the code.

Usage:
  python3 tools/uw_game.py [level] [turns] [--files levels|levluw]
Level is the file number (2001 = campaign level 1, 2060 = Aftermath).
"""
import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import exe_game as E          # noqa: E402
import x86_oracle as X        # noqa: E402
import uw_oracle as uwo       # noqa: E402
from unicorn import UC_HOOK_CODE, UC_HOOK_MEM_WRITE, UC_HOOK_MEM_UNMAPPED, \
    UC_PROT_ALL               # noqa: E402

# D3D addresses exe_game uses, translated per build.
D3D = dict(RNG=E.RNG, GAME_TURN=E.GAME_TURN, LIVE=E.LIVE, FLAGS=0x89c661,
           SCRATCH=0x59df0c, CREC=0x892443, OBJBANK=0x89ce3a,
           THINK=0x4ed700, LOAD=0x4858f0)


_BASE_BYTES = __import__('pefile').PE(X.DEFAULT_EXE).get_memory_mapped_image()


def _trivial(f):
    """A routine of a few register-only instructions ending in `ret` (`ret`,
    `mov al, 1; ret`): no side effect, and its bytes match many twins."""
    import capstone
    cs = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
    for k, i in enumerate(cs.disasm(bytes(_BASE_BYTES[f - 0x400000:f - 0x400000 + 32]), f)):
        if i.mnemonic == 'ret':
            return True
        if '[' in i.op_str or i.mnemonic in ('call', 'push', 'pop') or k > 4:
            return False
    return False


class TwinGame(E.Game):
    """exe_game.Game over any build, addressed through `tr` (code, data)."""

    def __init__(self, exe, code, data, files, oracle=None):
        self.code_tr, self.data_tr, self.files_dir = code, data, files
        self.A = {k: (code(v) if 0x401000 <= v < 0x590000 else data(v))
                  for k, v in D3D.items()}
        self.verbose = False
        # constant.dat applied by the build's own loader (TwinOracle runs the
        # UW loader against the UW binding table).
        self.o = oracle or X.Oracle(exe=exe)
        self.uc = self.o.uc
        uc, o = self.uc, self.o
        uc.mem_map(E.IMP_BASE, 0x10000, UC_PROT_ALL)
        uc.mem_map(E.HEAP2, E.HEAP2_SIZE, UC_PROT_ALL)
        self.htop = E.HEAP2
        self.imps = {}
        i = 0
        for e in o.pe.DIRECTORY_ENTRY_IMPORT:
            for imp in e.imports:
                a = E.IMP_BASE + 16 * i
                name = (imp.name or b'ord%d' % imp.ordinal).decode()
                self.imps[a] = (e.dll.decode(), name)
                o.write(imp.address, 4, a)
                uc.mem_write(a, b'\xc3')
                i += 1
        self._segments()
        self.files = {}
        self.next_h = 0x100
        self.draws = []
        self.lin = None
        rng = self.A['RNG']
        self.last = o.read(rng)
        self.err = None
        self._index = None
        uc.hook_add(UC_HOOK_CODE, self._imp, begin=E.IMP_BASE, end=E.IMP_BASE + 0x10000)
        uc.hook_add(UC_HOOK_MEM_WRITE, self._rngw2, begin=rng, end=rng + 3)
        uc.hook_add(UC_HOOK_MEM_UNMAPPED, self._unm)
        self.cur = 0
        self.bt_unowned = False
        th = self.A['THINK']
        uc.hook_add(UC_HOOK_CODE, self._think, begin=th, end=th)
        for f in E.SKIPS:                 # vetted on the base build
            self._skip(code(f))
        o.write(self.A['SCRATCH'], 4, self.halloc(0x40000))
        o.write(self.A['CREC'], 4, self.halloc(0x400))
        o.write(self.A['OBJBANK'], 1, 0xff)
        for f in E.INIT:
            # An empty routine (a bare `ret`, e.g. 0x4bce20) has thousands of
            # byte-identical twins and does nothing: not called.
            if _trivial(f):
                continue
            self.call(code(f))

    def _skip(self, fn, ret=0):
        def h(uc, addr, size, _):
            esp = uc.reg_read(X.UC_X86_REG_ESP)
            uc.reg_write(E.UC_X86_REG_EAX, ret)
            uc.reg_write(X.UC_X86_REG_ESP, esp + 4)
            uc.reg_write(X.UC_X86_REG_EIP, self.o.read(esp))
        self.uc.hook_add(UC_HOOK_CODE, h, begin=fn, end=fn)

    def _rngw2(self, uc, access, addr, size, value, _):
        v = value & 0xffffffff
        lin = (self.last * 0x24a1 + 0x24df) & 0xffffffff
        gt = self.o.read(self.A['GAME_TURN'])
        if v == lin:
            self.lin = v
            return
        if (self.lin is not None and v == E.ror13(self.lin)) or v == E.ror13(lin):
            self.draws.append((gt, v))
        else:
            self.draws.append((gt, v, 'SET'))
        self.last = v
        self.lin = None

    def find(self, path):
        """Every per-level file comes from `files_dir`, whatever directory
        name the build asks for (LEVELS or LEVLUW)."""
        parts = [p for p in path.replace('/', '\\').split('\\') if p and p != '.']
        if not parts:
            return None
        name = parts[-1].lower()
        if any(p.lower() in ('levels', 'levluw') for p in parts[:-1]):
            p = os.path.join(E.GAME, self.files_dir, name)
            if os.path.exists(p):
                return p
            for n in os.listdir(os.path.join(E.GAME, self.files_dir)):
                if n.lower() == name:
                    return os.path.join(E.GAME, self.files_dir, n)
            return None
        return super().find(path)

    def is_dir(self, path):
        parts = [p for p in path.replace('/', '\\').split('\\') if p]
        if parts and parts[-1].lower() in ('levels', 'levluw'):
            return True
        return super().is_dir(path)

    def load(self, level):
        self.call(self.A['LOAD'], level)

    def turn(self):
        for f in E.TURN_BODY:
            if f == 0x461510 and self.o.read(self.A['FLAGS']) & 0x800000:
                continue
            self.cur = 0
            self.call(self.code_tr(f))
        self.cur = 0

    def game_turn(self):
        return self.o.read(self.A['GAME_TURN'])

    def things(self):
        out = []
        t = self.o.read(self.A['LIVE'])
        while t and len(out) < 5000:
            out.append(t)
            t = self.o.read(t + 4)
        return out

    def state(self):
        """Per live thing: type, subtype, owner, state, x, y, z, health."""
        r = self.o.read
        return sorted((r(t + 0x2a, 1), r(t + 0x2b, 1), r(t + 0x2f, 1),
                       r(t + 0x2c, 1), r(t + 0x3d, 2), r(t + 0x3f, 2),
                       r(t + 0x41, 2), r(t + 0x6e, 2)) for t in self.things())


def make_pair(files):
    m = uwo.uw_address_map()
    ident = (lambda a: a)
    base = TwinGame(X.DEFAULT_EXE, ident, ident, files)
    import twin_oracle as two
    uw = TwinGame(uwo.UW, m.code_addr, m.data_addr, files,
                  oracle=two.TwinOracle(m).o)
    return base, uw, m


def compare(level, turns, files, log=print):
    base, uw, _ = make_pair(files)
    n = level - 2000 if level >= 2000 else level
    base.load(n)
    uw.load(n)
    log('level %d (%s files) loaded: %d / %d things, %d / %d draws' % (
        level, files, len(base.things()), len(uw.things()), len(base.draws),
        len(uw.draws)))
    first = None
    if base.state() != uw.state():
        first = 0
    for k in range(turns):
        if first is not None:
            break
        base.turn()
        uw.turn()
        if base.draws != uw.draws or base.state() != uw.state():
            first = base.game_turn()
            break
    if first is None:
        log('IDENTICAL for %d turns: %d RNG draws, %d things at the end' % (
            turns, len(base.draws), len(base.things())))
        return None
    log('DIVERGE at game turn %d' % first)
    k = next((i for i, (x, y) in enumerate(zip(base.draws, uw.draws)) if x != y),
             min(len(base.draws), len(uw.draws)))
    log('  draws: first difference at #%d: %s vs %s' % (
        k, base.draws[k:k + 3], uw.draws[k:k + 3]))
    sa, sb = base.state(), uw.state()
    only_a = [x for x in sa if x not in sb][:6]
    only_b = [x for x in sb if x not in sa][:6]
    log('  things base-only %s' % only_a)
    log('  things UW-only   %s' % only_b)
    return first


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument('level', type=int, nargs='?', default=2001)
    ap.add_argument('turns', type=int, nargs='?', default=600)
    ap.add_argument('--files', default='levels', choices=('levels', 'levluw'))
    a = ap.parse_args(argv)
    return 0 if compare(a.level, a.turns, a.files) is None else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
