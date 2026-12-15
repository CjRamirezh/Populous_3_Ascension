#!/usr/bin/env python3
"""Run popTB.exe (the software build) through the D3D oracle's own cases.

`tools/x86_oracle.py` runs D3DPopTB.exe's routines; retail captures made under
Wine run popTB.exe, the software-renderer build. The two are separate links of
one engine, laid out differently, and some routines were compiled differently
(register allocation and scheduling differ in, for instance, the person mover
FUN_004e6d00). A capture of the software build can only judge a decode of the
D3D build where the two compute the same thing, so this tool RUNS both.

`TwinOracle` is a drop-in `Oracle` over popTB.exe that speaks D3D addresses:

  * CODE addresses (call targets, `allow`, `stubs`) are mapped to their twins
    by `tools/twin_match.py` (wildcarded byte pattern, then a control-flow
    diff that collects every call pair).
  * DATA addresses are mapped by region: the control-flow diff of a routine
    tree yields D3D -> soft pairs for every absolute operand, and those fall
    into runs with one constant delta (the game-state block 0x88f000..0x96eb00
    moves by -0x17a68 as a whole, the type tables 0x5a6830..0x5a7ba0 by
    -0x7220, ...). An address outside every run is refused, never guessed.
  * constant.dat is applied by running popTB.exe's OWN loader (the twin of
    FUN_0049c1a0, FUN_0041eb50 — identical instruction for instruction) over
    the same lines, against popTB.exe's own binding table.

Any case generator in `tools/oracle_cases.py` can then run unchanged on both
builds, and the two outputs are compared. Usage:

  python3 tools/twin_oracle.py                 # binding table, speed table,
                                               # speed roll, impulse, mover
  python3 tools/twin_oracle.py mv_walk ...     # named oracle_cases generators
"""
import bisect
import json
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import convert_building_types as cbt          # noqa: E402
import twin_match as tm                       # noqa: E402
from x86_oracle import Oracle, OracleError, STACK, STACK_SIZE, HEAP, \
    UC_X86_REG_ESP, UC_X86_REG_EBP, UC_X86_REG_EIP, FPCW_DEFAULT, \
    UC_X86_REG_FPCW                            # noqa: E402

# Routine trees whose operands define the data map. Every case run here
# touches only data these trees reference (a stray address raises).
MAP_ROOTS = (0x4e6d00, 0x4d4f40, 0x44df40, 0x422a60, 0x49c1a0, 0x4e93f0,
             0x4d4040)

LOADER = 0x49c1a0

# D3D dwords that hold NUMBERS, never pointers: a random value staged there
# that happens to fall in a mapped data run must not be moved (the game RNG
# seed; a case seeding it with 0x5f39c8 would otherwise be "translated").
SCALAR_DWORDS = frozenset((0x89d178,))
LOADER_PHASE2 = 0x49c3bc
LOADER_RET = 0x49c55a


class AddressMap:
    def __init__(self, roots=MAP_ROOTS, target=None, seed=None,
                 code_seed=None):
        # `target`: the twin exe (default popTB.exe; tools/uw_oracle.py passes
        # D3DPopTBUW.exe). `seed`: extra (D3D, twin) data pairs, e.g. the
        # whole-exe data map of tools/uw_match.py, merged before the runs are
        # built so cases may touch data the MAP_ROOTS trees never reference.
        self.target = target or tm.SOFT
        self.d3d, self.soft = tm.Image(tm.D3D), tm.Image(self.target)
        self.code = {}
        amap, data, todo, done = {}, set(), [], set()
        for r in roots:
            if code_seed and r in code_seed:
                todo.append((r, code_seed[r]))
                continue
            hits = tm.find_twin(self.d3d, self.soft, r)
            if len(hits) != 1:
                raise SystemExit('no unique twin for %#x: %s' % (r, hits))
            todo.append((r, hits[0]))
        self.diffs = {}
        while todo:
            a, b = todo.pop(0)
            if a in done:
                continue
            done.add(a)
            self.code[a] = b
            calls, rep = set(), []
            bad, _ = tm.diff_routine(self.d3d, self.soft, a, b, amap, calls,
                                     data, rep)
            self.diffs[a] = bad
            for x, y in calls:
                if self.d3d.text_lo <= x < self.d3d.text_hi:
                    todo.append((x, y))
                else:                     # CSEG (the maths library): paired
                    self.code.setdefault(x, y)   # by the call, not walked
        if seed:
            known = {x for x, _ in data}
            data |= {(x, y) for x, y in seed if x not in known}
        # Runs of one delta over the sorted data pairs.
        pairs = sorted((x, y) for x, y in data
                       if not (self.d3d.text_lo <= x < self.d3d.text_hi))
        runs = []
        for x, y in pairs:
            d = y - x
            if runs and runs[-1][2] == d:
                runs[-1][1] = x
            else:
                runs.append([x, x, d])
        # A run covers from its first operand to its last plus a margin (a
        # record or table indexed past its named field), never into the next.
        self.runs = []
        for i, (lo, hi, d) in enumerate(runs):
            nxt = runs[i + 1][0] if i + 1 < len(runs) else 1 << 32
            self.runs.append((lo, min(hi + 0x4000, nxt), d))
        self._los = [r[0] for r in self.runs]

    def data_addr(self, a):
        i = bisect.bisect_right(self._los, a) - 1
        if i >= 0:
            lo, hi, d = self.runs[i]
            if lo <= a < hi:
                return a + d
        raise OracleError('no data mapping for D3D address %#x' % a)

    def back_data_addr(self, v):
        """A twin DATA address back in D3D terms (the inverse of the runs),
        or None. Used on values a case READS — a pointer the engine wrote or
        passed is a twin address, and the case's arithmetic is in D3D terms."""
        if not hasattr(self, '_rlos'):
            rr = sorted((lo + d, hi + d, d) for lo, hi, d in self.runs)
            self._rruns = rr
            self._rlos = [r[0] for r in rr]
        i = bisect.bisect_right(self._rlos, v) - 1
        if i >= 0:
            lo, hi, d = self._rruns[i]
            if lo <= v < hi:
                return v - d
        return None

    def code_addr(self, a):
        if a in self.code:
            return self.code[a]
        # A MID-routine address (run_range / call_until end points): map it
        # through its enclosing routine, by instruction alignment.
        ts = tm.call_targets(self.d3d)
        k = bisect.bisect_right(ts, a) - 1
        if k >= 0 and ts[k] != a and ts[k] in self.code and a - ts[k] < 0x4000:
            t = self.inner_addr(ts[k], a, span=a - ts[k] + 0x400)
            self.code[a] = t
            return t
        hits = tm.find_twin(self.d3d, self.soft, a)
        if len(hits) == 1:
            self.code[a] = hits[0]
            return hits[0]
        # Compiled differently: the best mnemonic-shape match, if it is clear.
        t, best, second = tm.fuzzy_twin(self.d3d, self.soft, a)
        if best < 0.9 or best - second < 0.2:
            raise OracleError('no unique twin for routine %#x (%d hits, best '
                              'shape %.2f vs %.2f)' % (a, len(hits), best,
                                                       second))
        self.code[a] = t
        return t

    def inner_addr(self, fn, a, span=0x600):
        """An address INSIDE routine `fn` (a loop head, a return point) in the
        twin. Same offset when the routine's layout is unchanged; otherwise
        the instruction streams are aligned (address-normalised mnemonics) and
        the instruction at `a` is mapped to its aligned partner. Refuses an
        instruction that falls in a changed block."""
        import difflib
        import re
        b = self.code_addr(fn)

        def lines(img, s):
            out = []
            for i in img.cs.disasm(bytes(img.bytes_at(s, span)), s):
                out.append((i.address, re.sub(r'0x[0-9a-f]{5,}', 'A',
                                               i.mnemonic + ' ' + i.op_str)))
                if i.mnemonic == 'ret' and i.address > a:
                    break
            return out
        la, lb = lines(self.d3d, fn), lines(self.soft, b)
        sm = difflib.SequenceMatcher(None, [x[1] for x in la],
                                     [x[1] for x in lb], autojunk=False)
        for t, i1, i2, j1, j2 in sm.get_opcodes():
            if t == 'equal':
                for k in range(i2 - i1):
                    if la[i1 + k][0] == a:
                        return lb[j1 + k][0]
        raise OracleError('%#x inside %#x has no aligned twin' % (a, fn))

    def back_code_addr(self, a):
        """A twin CODE address (a routine start, or inside one) in D3D terms,
        or `a` unchanged when it cannot be placed."""
        if not hasattr(self, '_rcode'):
            self._rcode = {}
            for x, y in self.code.items():
                self._rcode.setdefault(y, x)
            self._rstarts = sorted(self._rcode)
        if a in self._rcode:
            return self._rcode[a]
        k = bisect.bisect_right(self._rstarts, a) - 1
        if k < 0 or a - self._rstarts[k] > 0x4000:
            return a
        y = self._rstarts[k]
        x = self._rcode[y]
        import difflib
        import re

        def lines(img, s, stop):
            out = []
            for i in img.cs.disasm(bytes(img.bytes_at(s, stop - s + 0x400)), s):
                out.append((i.address, re.sub(r'0x[0-9a-f]{5,}', 'A',
                                               i.mnemonic + ' ' + i.op_str)))
                if i.address > stop and i.mnemonic == 'ret':
                    break
            return out
        lb = lines(self.soft, y, a)
        la = lines(self.d3d, x, x + (a - y) + 0x200)
        sm = difflib.SequenceMatcher(None, [q[1] for q in la], [q[1] for q in lb],
                                     autojunk=False)
        for t, i1, i2, j1, j2 in sm.get_opcodes():
            if t == 'equal':
                for k2 in range(j2 - j1):
                    if lb[j1 + k2][0] == a:
                        self._rcode[a] = la[i1 + k2][0]
                        return la[i1 + k2][0]
        return a

    def any_addr(self, a):
        """Image addresses translate; heap, stack and small values do not."""
        if not (self.d3d.base <= a < self.d3d.end):
            return a
        if self.d3d.text_lo <= a < self.d3d.text_hi:
            return self.code_addr(a)
        return self.data_addr(a)


class _UcProxy:
    def __init__(self, uc, amap):
        self._uc, self._m = uc, amap

    def mem_write(self, a, b):
        return self._uc.mem_write(self._m.any_addr(a), b)

    def mem_read(self, a, n):
        return self._uc.mem_read(self._m.any_addr(a), n)

    def __getattr__(self, k):
        return getattr(self._uc, k)

    # Raw hooks a case installs (an RNG write watch, a code trace): the range
    # moves to the twin, and the callback sees the twin's addresses — and EIP
    # — back in D3D terms, through this proxy.
    def _back(self, a):
        m = self._m
        if m.soft.text_lo <= a < m.soft.text_hi:
            return m.back_code_addr(a)
        if m.soft.base <= a < m.soft.end:
            b = m.back_data_addr(a)
            return a if b is None else b
        return a

    def reg_read(self, reg, *a):
        from unicorn.x86_const import UC_X86_REG_EIP as _EIP
        v = self._uc.reg_read(reg, *a)
        return self._back(v) if reg == _EIP else v

    def hook_add(self, htype, cb, user_data=None, begin=1, end=0, *rest):
        from unicorn import UC_HOOK_CODE as _CODE
        if begin <= end and self._m.d3d.base <= begin < self._m.d3d.end:
            nb = self._m.any_addr(begin)
            end = nb + (end - begin)
            begin = nb
        proxy = self

        if htype == _CODE:
            def wrapped(uc, addr, size, ud):
                return cb(proxy, proxy._back(addr), size, ud)
        else:
            def wrapped(uc, access, addr, size, value, ud):
                return cb(proxy, access, proxy._back(addr), size, value, ud)
        return self._uc.hook_add(htype, wrapped, user_data, begin, end, *rest)


class TwinOracle:
    """An Oracle over popTB.exe addressed in D3D terms."""

    def __init__(self, amap=None):
        self.m = amap or AddressMap()
        self.exe = self.m.target
        self.o = Oracle(exe=self.exe, constants=False)
        self._apply_constants()
        self.uc = _UcProxy(self.o.uc, self.m)

    def _apply_constants(self):
        o = self.o
        lines = cbt.load_constant_lines(cbt.os.path.dirname(self.exe))
        arr = o.alloc(29 * len(lines) + 32)
        for i, (name, value) in enumerate(lines):
            o.uc.mem_write(arr + 29 * i,
                           name.encode('latin1')[:24].ljust(25, b'\0'))
            o.write(arr + 29 * i + 0x19, 4, value)
        esp = STACK + STACK_SIZE - 0x400
        o.write(esp + 0x14, 4, arr)
        o.write(esp + 0x18, 4, 0)
        o.uc.reg_write(UC_X86_REG_ESP, esp)
        o.uc.reg_write(UC_X86_REG_EBP, len(lines))
        start = self.m.inner_addr(LOADER, LOADER_PHASE2)
        end = self.m.inner_addr(LOADER, LOADER_RET)
        o.uc.emu_start(start, end, count=20_000_000)
        if o.uc.reg_read(UC_X86_REG_EIP) != end:
            raise OracleError('soft loader stopped early')
        self.loader_applied = o.read(esp + 0x18, 4)
        o.uc.mem_write(HEAP, b'\0' * (o._heap_top - HEAP))
        o._heap_top = HEAP
        o.uc.reg_write(UC_X86_REG_FPCW, FPCW_DEFAULT)
        o._pristine = o.uc.context_save()
        o._image_snapshot = bytes(o.uc.mem_read(o.base, o.image_end - o.base))

    # --- the Oracle surface, translated --------------------------------------
    def reset(self):
        self.o.reset()

    def alloc(self, *a, **k):
        return self.o.alloc(*a, **k)

    def snapshot(self):
        return self.o.snapshot()

    def restore(self, snap):
        return self.o.restore(snap)

    def read(self, addr, width=4, signed=False):
        v = self.o.read(self.m.any_addr(addr), width, signed)
        # A dword holding a twin DATA address is a pointer: hand it back in
        # D3D terms, as write() moved it the other way.
        if width == 4 and not signed and addr not in SCALAR_DWORDS and \
                self.m.soft.base <= v < self.m.soft.end and \
                not (self.m.soft.text_lo <= v < self.m.soft.text_hi):
            b = self.m.back_data_addr(v)
            if b is not None:
                v = b
        return v

    def write(self, addr, width, value):
        # A dword whose value is a D3D DATA address is a pointer (the cases
        # stage e.g. [0x96aa74] = the passability bitmap): it moves too.
        # Only a value inside a mapped data run moves; anything else (a seed
        # that happens to look like an address) is written as it is. A case
        # whose dword is a number inside a run must use write_raw.
        if width == 4 and addr not in SCALAR_DWORDS and \
                self.m.d3d.base <= value < self.m.d3d.end and \
                not (self.m.d3d.text_lo <= value < self.m.d3d.text_hi):
            try:
                value = self.m.data_addr(value)
            except OracleError:
                pass
        return self.o.write(self.m.any_addr(addr), width, value)

    def write_raw(self, addr, width, value):
        return self.o.write(self.m.any_addr(addr), width, value)

    def reg(self, name):
        return self.o.reg(name)

    @property
    def stub_log(self):
        # Explicit stubs map back by their own table; a stub_all entry is a
        # twin routine address, mapped back through the routine map.
        back = getattr(self, '_back', {})
        if getattr(self, '_rev_n', -1) != len(self.m.code):
            self._rev = {}
            for a, b in self.m.code.items():
                self._rev.setdefault(b, a)
            self._rev_n = len(self.m.code)
        return [(back.get(a, self._rev.get(a, a)), args)
                for a, args in self.o.stub_log]

    @stub_log.setter
    def stub_log(self, v):
        self.o.stub_log = list(v)

    def _regs(self, regs):
        """Register values that are D3D DATA addresses are pointers: move
        them, as write() does for staged dwords."""
        out = {}
        for k, v in (regs or {}).items():
            if self.m.d3d.base <= v < self.m.d3d.end and \
                    not (self.m.d3d.text_lo <= v < self.m.d3d.text_hi):
                try:
                    v = self.m.data_addr(v)
                except OracleError:
                    pass
            out[k] = v
        return out

    def body(self, entry):
        # Callers combine bodies into an `allowed` set for _run: twin terms.
        return self.o.body(self.m.code_addr(entry))

    @property
    def _cs(self):
        return self.o._cs

    def _run(self, start, until, allowed, stubs, stub_all, max_insns,
             ends=frozenset()):
        return self.o._run(self.m.code_addr(start), self.m.code_addr(until),
                           allowed, self._stubs(stubs), stub_all, max_insns,
                           ends=frozenset(self.m.code_addr(e) for e in ends))

    def run_range(self, start, end, regs=None, max_insns=100_000, allow=(),
                  stubs=None):
        return self.o.run_range(self.m.code_addr(start),
                                self.m.code_addr(end),
                                regs=self._regs(regs), max_insns=max_insns,
                                allow=[self.m.code_addr(a) for a in allow],
                                stubs=self._stubs(stubs))

    def call_until(self, fn, args, ends, stubs=None, allow=(), regs=None,
                   max_insns=2_000_000):
        args = [self.m.any_addr(a) if isinstance(a, int) and
                self.m.d3d.base <= a < self.m.d3d.end else a for a in args]
        hit = self.o.call_until(self.m.code_addr(fn), args,
                                [self.m.code_addr(e) for e in ends],
                                stubs=self._stubs(stubs),
                                allow=[self.m.code_addr(a) for a in allow],
                                regs=self._regs(regs), max_insns=max_insns)
        back = {self.m.code_addr(e): e for e in ends}
        return back.get(hit, hit)

    def _stubs(self, stubs):
        out, self._back = {}, {}
        for a, v in (stubs or {}).items():
            s = self.m.code_addr(a)
            self._back[s] = a
            if callable(v):
                v = (lambda f: (lambda _o: f(self)))(v)
            elif isinstance(v, tuple) and callable(v[0]):
                v = ((lambda f: (lambda _o: f(self)))(v[0]), v[1])
            out[s] = v
        return out

    def call(self, fn, *args, stubs=None, stub_all=False, allow=(), regs=None,
             max_insns=2_000_000):
        args = [self.m.any_addr(a) if isinstance(a, int) and
                self.m.d3d.base <= a < self.m.d3d.end else a for a in args]
        v = self.o.call(self.m.code_addr(fn), *args,
                        stubs=self._stubs(stubs), stub_all=stub_all,
                        allow=[self.m.code_addr(a) for a in allow],
                        regs=self._regs(regs), max_insns=max_insns)
        # A returned twin DATA address (a player or thing pointer) goes back
        # in D3D terms, like a read.
        if self.m.soft.base <= v < self.m.soft.end and \
                not (self.m.soft.text_lo <= v < self.m.soft.text_hi):
            b = self.m.back_data_addr(v)
            if b is not None:
                v = b
        return v


# =============================================================================
# The checks
# =============================================================================

def check_bindings(m):
    """Row for row: same name, width, flags; the target the same field of the
    same table (D3D target mapped by region == soft target)."""
    rows_d = cbt.read_bindings(m.d3d.blob, cbt._sections(m.d3d.blob))
    save = cbt.BIND_VA
    cbt.BIND_VA = m.data_addr(save)
    try:
        rows_s = cbt.read_bindings(m.soft.blob, cbt._sections(m.soft.blob))
    finally:
        cbt.BIND_VA = save
    bad = []
    if len(rows_d) != len(rows_s):
        bad.append('row count %d vs %d' % (len(rows_d), len(rows_s)))
    for a, b in zip(rows_d, rows_s):
        try:
            ta = m.data_addr(a['addr'])
        except OracleError:
            ta = None
        if (a['name'], a['size'], a['flags']) != (b['name'], b['size'],
                                                  b['flags']) or ta != b['addr']:
            bad.append('%s: %r vs %r' % (a['name'], a, b))
    return len(rows_d), bad


def check_tables(d, s):
    """Every movement class's 26-byte record and every person/building type
    record, after each build's own constant.dat pass."""
    bad = []
    for name, va, n in (('movement classes', 0x5a7b90, 0x1a * 32),
                        ('person types', cbt.PERSON_VA,
                         cbt.PERSON_STRIDE * cbt.PERSON_COUNT),
                        ('building types', cbt.BLDG_VA,
                         cbt.BLDG_STRIDE * cbt.BLDG_COUNT)):
        a = bytes(d.uc.mem_read(va, n))
        b = bytes(s.uc.mem_read(va, n))
        diff = [k for k in range(n) if a[k] != b[k]]
        bad.append((name, n, diff[:8]))
    brave = (d.read(0x5a7b94 + 0x1a * 2, 2), s.read(0x5a7b94 + 0x1a * 2, 2))
    return bad, brave


def run_speed_roll(o, n=3000):
    """FUN_004d4f40 with the pose call stubbed: speed written, RNG advanced,
    flags and the pose argument, over every movement class 0..31."""
    rng = random.Random(0x4d4f40)
    out = []
    for _ in range(n):
        o.reset()
        P = o.alloc(0x100)
        seed = rng.randrange(1 << 32)
        mc = rng.randrange(32)
        f16 = rng.choice((0, 8, 0x18, 0xff))
        f0c = rng.choice((0, 0x80000, 0x88000, 0x8000))
        getattr(o, 'write_raw', o.write)(0x89d178, 4, seed)
        o.write(P + 0x30, 1, mc)
        o.write(P + 0x16, 1, f16)
        o.write(P + 0x0c, 4, f0c)
        o.write(P + 0x11, 1, rng.choice((0, 4)))
        o.write(P + 0x78, 2, rng.choice((0, 1, 2)))
        o.write(P + 0x2b, 1, rng.randrange(9))
        o.call(0x4d4f40, P, stubs={0x4d4040: 0})
        pose = o.stub_log[-1][1][1] & 0xffff
        out.append((seed, mc, o.read(P + 0x5f, 2), o.read(0x89d178, 4),
                    o.read(P + 0x0c, 4), pose))
    return out


def run_generator(name, o):
    import oracle_cases as oc
    return oc.CASES[name](o)


def main(argv):
    m = AddressMap()
    print('address map: %d routines paired (%d with compile differences), '
          '%d data runs' % (len(m.code), sum(1 for v in m.diffs.values() if v),
                            len(m.runs)))
    d = Oracle()
    s = TwinOracle(m)
    print('constant.dat lines applied: D3D %d, soft %d'
          % (d.loader_applied, s.loader_applied))
    fails = 0
    if argv == ['--selftest']:
        # A false witness check: perturb the SOFT build and every comparison
        # must notice. (1) the brave's base speed 70 -> 64 in popTB.exe's
        # movement-class table; (2) the passability pointer left untranslated,
        # so the soft mover reads a bitmap that is not the staged one.
        s.o.write(m.data_addr(0x5a7b94 + 0x1a * 2), 2, 64)
        s.o._image_snapshot = bytes(s.o.uc.mem_read(s.o.base,
                                                    s.o.image_end - s.o.base))
        a, b = run_speed_roll(d, 600), run_speed_roll(s, 600)
        same = sum(1 for x, y in zip(a, b) if x == y)
        print('selftest speed table 70 -> 64: %d of %d rolls identical (want '
              'fewer)' % (same, len(a)))
        ok1 = same < len(a)
        s2 = TwinOracle(m)
        real = s2.write
        s2.write = lambda addr, w, v: s2.o.write(m.any_addr(addr), w, v)
        import oracle_cases as oc
        a = json.loads(json.dumps(oc.CASES['mv_walk'](d)))['cases'][:400]
        b = json.loads(json.dumps(oc.CASES['mv_walk'](s2)))['cases'][:400]
        same2 = sum(1 for x, y in zip(a, b) if x == y)
        print('selftest pointer untranslated: %d of %d mv_walk cases identical '
              '(want fewer)' % (same2, len(a)))
        s2.write = real
        return 0 if ok1 and same2 < len(a) else 1
    if not argv:
        nrows, bad = check_bindings(m)
        print('binding table: %d rows, %d differ' % (nrows, len(bad)))
        for b in bad[:10]:
            print('  ', b)
        fails += len(bad)
        tabs, brave = check_tables(d, s)
        for name, n, diff in tabs:
            print('%s: %d bytes, %s' % (name, n,
                                        'identical' if not diff else
                                        'DIFFER at %s' % diff))
            fails += bool(diff)
        print('brave (movement class 2) base speed after constant.dat: '
              'D3D %d, soft %d' % brave)
        argv = ['speed_roll', 'walker_impulse', 'mv_walk', 'mv_terrain_walk']
    for name in argv:
        if name == 'speed_roll':
            a, b = run_speed_roll(d), run_speed_roll(s)
        else:
            import oracle_cases as oc
            a = json.loads(json.dumps(oc.CASES[name](d)))
            b = json.loads(json.dumps(oc.CASES[name](s)))
            a, b = a.get('cases', a), b.get('cases', b)
        same = sum(1 for x, y in zip(a, b) if x == y)
        print('%-16s %5d cases, %5d identical%s'
              % (name, len(a), same, '' if same == len(a) == len(b) else
                 '  <-- DIFFER'))
        if same != len(a):
            for x, y in zip(a, b):
                if x != y:
                    print('   D3D ', str(x)[:200])
                    print('   soft', str(y)[:200])
                    break
            fails += 1
    return 0 if fails == 0 else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
