#!/usr/bin/env python3
"""Run D3DPopTB.exe's OWN code as an oracle for our reimplementation.

Every decode in this project so far has been checked against our own reading
of the bytes: read the arithmetic, write the GDScript, write a test that
restates the reading. That catches typos and nothing else — CLAUDE.md's list
of misreadings (`cdq/and/sar` taken for rounding, a 1-based id read 0-based,
a compiled constant that never runs) are all cases where the test and the code
agreed with each other and both disagreed with the game.

This runs the ORIGINAL x86 in Unicorn instead, on as many inputs as we like,
and records what the engine answers. `tools/oracle_cases.py` turns that into
fixtures under `gamedata/oracle/`, and `tests/run_tests.gd` holds our GDScript
to them case for case — so the check runs in every suite run, with no exe.
(The method comes from REA's DX-Ball showcase, which proved a reconstructed
sound-pan routine against 3,205 executions of the original.)

WHAT IS FAITHFUL ABOUT THE EMULATED MACHINE, and what is not:

  * The image is mapped exactly as the loader maps it (pefile's memory-mapped
    image at ImageBase), so code, tables and initialised data are the real
    bytes and BSS is zero.
  * constant.dat is APPLIED by RUNNING the game's loader FUN_0049c1a0 from
    its phase two to its `ret` (binding table 0x5aa5f0, first-wins on
    duplicate names, 8.8 scaling on flag 1, the flag 2 movement-class copy,
    the trainer-capacity and MANA_F max post-passes); only the file parse
    (phase one) is restated.
    Without this the oracle would run the COMPILED tables — exactly the trap
    CLAUDE.md records for HUT1_SPROG_TIME — and certify the wrong number.
  * Nothing else of the runtime exists: no heap, no level, no player records,
    no other thread. A case has to build every object its function reads, and
    `call()` REFUSES to wander: any instruction outside the function's own
    body (recursive descent from the entry) is either a declared stub or an
    error naming the address. A function that reads state you did not set up
    reads zeros, which is the one silent hazard left — keep cases small.

Usage as a library:

    from x86_oracle import Oracle
    o = Oracle()
    ax = o.call(0x586074, 3, 4) & 0xffff          # the engine's atan
    o.run_range(0x50c27a, 0x50c290, regs={...})   # an inlined snippet

Self-test: `python3 tools/x86_oracle.py` runs known-answer checks on the
harness itself (a wrong harness is a false witness — CLAUDE.md, "verify your
verification tool").
"""
import os
import struct
import sys

import capstone
import pefile
from unicorn import Uc, UcError, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE, \
    UC_HOOK_MEM_UNMAPPED, UC_PROT_ALL
from unicorn.x86_const import (
    UC_X86_REG_EAX, UC_X86_REG_EBX, UC_X86_REG_ECX, UC_X86_REG_EDX,
    UC_X86_REG_ESI, UC_X86_REG_EDI, UC_X86_REG_EBP, UC_X86_REG_ESP,
    UC_X86_REG_EIP, UC_X86_REG_EFLAGS, UC_X86_REG_FPCW,
)

FPCW_DEFAULT = 0x027f     # the Windows/CRT default, see Oracle.__init__

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
# POP_GAME_DIR (set by tools/convert_all.py --src) points at the extracted game.
GAME_DIR = os.environ.get('POP_GAME_DIR') or os.path.join(ROOT, 'oldgamefiles', 'extracted')
DEFAULT_EXE = os.path.join(GAME_DIR, 'D3DPopTB.exe')

sys.path.insert(0, HERE)
import convert_building_types as cbt   # noqa: E402  (binding table + constant.dat)

REGS = {
    'eax': UC_X86_REG_EAX, 'ebx': UC_X86_REG_EBX, 'ecx': UC_X86_REG_ECX,
    'edx': UC_X86_REG_EDX, 'esi': UC_X86_REG_ESI, 'edi': UC_X86_REG_EDI,
    'ebp': UC_X86_REG_EBP, 'esp': UC_X86_REG_ESP,
}

# Scratch memory, well clear of the image (which ends below 0x00a00000).
HEAP = 0x10000000
HEAP_SIZE = 0x00400000
STACK = 0x20000000
STACK_SIZE = 0x00100000
RET_SENTINEL = 0x30000000          # a mapped page nothing ever executes
PAGE = 0x1000


class OracleError(RuntimeError):
    pass


class Oracle:
    def __init__(self, exe=DEFAULT_EXE, game_dir=GAME_DIR, constants=True):
        if not os.path.exists(exe):
            raise SystemExit('%s not found — the oracle needs the extracted '
                             'game (oldgamefiles/, never committed)' % exe)
        self.exe = exe
        blob = open(exe, 'rb').read()
        self.pe = pefile.PE(data=blob)
        self.base = self.pe.OPTIONAL_HEADER.ImageBase
        size = (self.pe.OPTIONAL_HEADER.SizeOfImage + PAGE - 1) & ~(PAGE - 1)
        self.image_end = self.base + size
        self.uc = Uc(UC_ARCH_X86, UC_MODE_32)
        self.uc.mem_map(self.base, size, UC_PROT_ALL)
        self.uc.mem_write(self.base, self.pe.get_memory_mapped_image())
        self.uc.mem_map(HEAP, HEAP_SIZE, UC_PROT_ALL)
        self.uc.mem_map(STACK, STACK_SIZE, UC_PROT_ALL)
        self.uc.mem_map(RET_SENTINEL, PAGE, UC_PROT_ALL)
        self._heap_top = HEAP
        self._cs = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
        self._bodies = {}
        self.patches = []
        if constants:
            self._apply_constants(blob, game_dir)
        # Snapshot the pristine machine so every case starts from it. The FPU
        # control word first: Unicorn boots it at 0 (24-bit precision, every
        # exception unmasked), which no Windows process ever runs at. 0x27f is
        # the CRT's default (53-bit precision, all masked) and what the exe's
        # float code was written against; flyby.md section 10 found it.
        self.uc.reg_write(UC_X86_REG_FPCW, FPCW_DEFAULT)
        self.uc.mem_write(STACK, b'\0' * STACK_SIZE)  # the loader ran on it
        # And the registers: the loader leaves its last values in them, which
        # depend on constant.dat (so on the game copy). A routine that pushes
        # a register it only partly set (`mov cl, [esi+0x2f] ; push ecx`, the
        # Flatten sparkle tail) carries those upper bytes into a fixture.
        for r in ('eax', 'ebx', 'ecx', 'edx', 'esi', 'edi', 'ebp'):
            self.uc.reg_write(REGS[r], 0)
        self.uc.reg_write(UC_X86_REG_EFLAGS, 0x2)
        self._pristine = self.uc.context_save()
        self._image_snapshot = bytes(self.uc.mem_read(self.base, size))
        self.stub_log = []

    # --- the loader's constant.dat pass -----------------------------------

    def _apply_constants(self, blob, game_dir):
        """Run the constant.dat loader FUN_0049c1a0 from its phase two to its
        `ret`, over the file's lines laid out as phase one leaves them.

        Phase one (0x49c324..0x49c3b7, file parsing) is the only part
        restated: every NAME = VALUE line, P3CONST_ stripped, in FILE ORDER,
        duplicates kept, as 29-byte records {name[25], s32 value at +0x19}.
        Everything after it is the exe's own code, run for real:
          0x49c3bc  phase two: per binding row, the FIRST matching record's
                    value stored at the row's width, flag 4 marks it applied
          0x49c45a  phase three: flag 1 rows rescaled (v << 8) / 100 at their
                    width (idiv for 1/2 bytes, div for 4); flag 2 rows
                    (WALK_ALT_DIFF2) copied into every movement class whose
                    +0x18 has bit 0 (0x5a7b90 stride 0x1a, word +0x10)
          0x49c50b  trainer capacity = CONV of the trained type
          0x49c534  [0x5aa448] = max(MANA_F_HOUSED, _TRAINING, _WORKING)
        `self.patches` lists every bound field the run changed (name, address,
        compiled, runtime), plus each changed trainer capacity."""
        secs = cbt._sections(blob)
        lines = cbt.load_constant_lines(game_dir)
        rows = cbt.read_bindings(blob, secs)
        tables = [(cbt.BLDG_VA, cbt.BLDG_STRIDE * cbt.BLDG_COUNT),
                  (cbt.PERSON_VA, cbt.PERSON_STRIDE * cbt.PERSON_COUNT)]
        before = {b['addr']: self.read(b['addr'], b['size']) for b in rows}
        caps = [self.read(0x5a7248 + 76 * t, 1) for t in range(20)]
        mclass = [self.read(0x5a7b90 + 0x1a * k + 0x10, 2) for k in range(32)]
        mana_max = self.read(0x5aa448, 4)
        arr = self.alloc(29 * len(lines) + 32)
        for i, (name, value) in enumerate(lines):
            rec = name.encode('latin1')[:24].ljust(25, b'\0')
            self.uc.mem_write(arr + 29 * i, rec)
            self.write(arr + 29 * i + 0x19, 4, value)
        esp = STACK + STACK_SIZE - 0x400
        self.write(esp + 0x14, 4, arr)
        self.write(esp + 0x18, 4, 0)
        self.uc.reg_write(UC_X86_REG_ESP, esp)
        self.uc.reg_write(UC_X86_REG_EBP, len(lines))
        self.uc.emu_start(0x49c3bc, 0x49c55a, count=20_000_000)
        if self.uc.reg_read(UC_X86_REG_EIP) != 0x49c55a:
            raise OracleError('constant.dat loader stopped at 0x%x'
                              % self.uc.reg_read(UC_X86_REG_EIP))
        self.loader_applied = self.read(esp + 0x18, 4)
        for b in rows:
            after = self.read(b['addr'], b['size'])
            if after != before[b['addr']]:
                self.patches.append((b['name'], b['addr'], before[b['addr']],
                                     after))
        for t in range(20):
            after = self.read(0x5a7248 + 76 * t, 1)
            if after != caps[t]:
                self.patches.append(('trainer capacity (0x49c50b) type %d' % t,
                                     0x5a7248 + 76 * t, caps[t], after))
        for k in range(32):
            after = self.read(0x5a7b90 + 0x1a * k + 0x10, 2)
            if after != mclass[k]:
                self.patches.append(('WALK_ALT_DIFF2 -> movement class %d +0x10'
                                     % k, 0x5a7b90 + 0x1a * k + 0x10,
                                     mclass[k], after))
        after = self.read(0x5aa448, 4)
        if after != mana_max:
            self.patches.append(('max(MANA_F_HOUSED/TRAINING/WORKING) '
                                 '(0x49c534)', 0x5aa448, mana_max, after))
        # The scratch array is heap: drop it so the snapshot starts clean.
        self.uc.mem_write(HEAP, b'\0' * (self._heap_top - HEAP))
        self._heap_top = HEAP

    # --- memory -------------------------------------------------------------

    def reset(self):
        """Back to the freshly loaded machine (image bytes, heap and STACK).

        The stack is zeroed too: a routine's uninitialised locals (a byte
        never written in a buffer it fills, the upper bytes of a value it
        pushes from a partly-set register spilled there) otherwise read
        whatever an EARLIER case left behind, so a fixture changed whenever a
        case was added, removed or reordered before it (dock_test,
        flatten_sparkles, 2026-11-26). Zero is what the STATE rule in
        oracle_cases.py promises for everything a case did not set."""
        self.uc.mem_write(STACK, b'\0' * STACK_SIZE)
        self.uc.mem_write(self.base, self._image_snapshot)
        self.uc.mem_write(HEAP, b'\0' * (self._heap_top - HEAP))
        self._heap_top = HEAP
        self.uc.context_restore(self._pristine)
        self.uc.reg_write(UC_X86_REG_FPCW, FPCW_DEFAULT)   # context_save may not carry it
        self.stub_log = []

    def snapshot(self):
        """The image and heap as they stand, for restore(): a case that
        stages a world once and runs many calls on it."""
        return (bytes(self.uc.mem_read(self.base, self.image_end - self.base)),
                bytes(self.uc.mem_read(HEAP, self._heap_top - HEAP)),
                self._heap_top)

    def restore(self, snap):
        image, heap, top = snap
        self.uc.mem_write(self.base, image)
        self.uc.mem_write(HEAP, b'\0' * (self._heap_top - HEAP))
        self.uc.mem_write(HEAP, heap)
        self._heap_top = top

    def alloc(self, size, align=16):
        addr = (self._heap_top + align - 1) & ~(align - 1)
        if addr + size > HEAP + HEAP_SIZE:
            raise OracleError('oracle heap exhausted')
        self._heap_top = addr + size
        self.uc.mem_write(addr, b'\0' * size)
        return addr

    def read(self, addr, width=4, signed=False):
        raw = bytes(self.uc.mem_read(addr, width))
        return int.from_bytes(raw, 'little', signed=signed)

    def write(self, addr, width, value):
        self.uc.mem_write(addr, (value & ((1 << (8 * width)) - 1))
                          .to_bytes(width, 'little'))

    def reg(self, name):
        return self.uc.reg_read(REGS[name])

    # --- what "the function" is ---------------------------------------------

    def body(self, entry):
        """Instruction addresses reachable from `entry` without following a
        call: conditional and direct jumps both ways, a `jmp [reg*4 + table]`
        through its table. A call's target is NOT in the body — it is
        something the caller must stub or allow."""
        if entry in self._bodies:
            return self._bodies[entry]
        seen = set()
        work = [entry]
        while work:
            a = work.pop()
            while a not in seen:
                if not (self.base <= a < self.image_end):
                    break
                code = bytes(self.uc.mem_read(a, 16))
                ins = next(self._cs.disasm(code, a, 1), None)
                if ins is None:
                    raise OracleError('undecodable byte at 0x%08x' % a)
                seen.add(a)
                m = ins.mnemonic
                nxt = a + ins.size
                if m in ('ret', 'retn', 'retf', 'iret', 'hlt', 'int3'):
                    break
                if m == 'jmp':
                    t = _imm_target(ins)
                    if t is not None:
                        work.append(t)
                    else:
                        work.extend(self._jump_table(ins, entry))
                    break
                if m.startswith('j') or m in ('loop', 'loope', 'loopne', 'jecxz'):
                    t = _imm_target(ins)
                    if t is not None:
                        work.append(t)
                a = nxt
        self._bodies[entry] = frozenset(seen)
        return self._bodies[entry]

    def _jump_table(self, ins, entry):
        # `jmp dword ptr [reg*4 + TABLE]` — read entries while they point back
        # into plausible code near this function.
        op = ins.op_str
        if '*4 +' not in op or not op.startswith('dword ptr ['):
            raise OracleError('indirect jump at 0x%08x (%s %s) — give the '
                              'body explicitly' % (ins.address, ins.mnemonic, op))
        table = int(op.split('+')[-1].strip(' ]'), 16)
        out = []
        for i in range(512):
            t = self.read(table + 4 * i)
            if not (entry - 0x10000 <= t < entry + 0x10000):
                break
            out.append(t)
        return out

    # --- running ------------------------------------------------------------

    def call(self, fn, *args, stubs=None, stub_all=False, allow=(),
             regs=None, max_insns=2_000_000):
        """cdecl call of `fn` with 32-bit `args`; returns eax.

        `stubs` maps a callee address to a value (or a callable taking the
        oracle and returning a value) that it returns in eax without running.
        `stub_all` stubs EVERY call that leaves the body, returning 0 — and
        logs each one in `stub_log`, so a case can assert what was called.
        `allow` lists other entries whose bodies may run for real."""
        stubs = dict(stubs or {})
        allowed = set(self.body(fn))
        for a in allow:
            allowed |= self.body(a)
        esp = STACK + STACK_SIZE - 0x100
        for v in reversed(args):
            esp -= 4
            self.write(esp, 4, v)
        esp -= 4
        self.write(esp, 4, RET_SENTINEL)
        for name, v in (regs or {}).items():
            self.uc.reg_write(REGS[name], v & 0xffffffff)
        self.uc.reg_write(UC_X86_REG_ESP, esp)
        self._run(fn, RET_SENTINEL, allowed, stubs, stub_all, max_insns)
        return self.reg('eax')

    def call_until(self, fn, args, ends, stubs=None, allow=(), regs=None,
                   max_insns=2_000_000):
        """cdecl entry into `fn` with `args`, run until execution first reaches
        any address in `ends` (each inside fn's body); returns that address.
        For a routine whose tail does work a case does not want to stage —
        FUN_00404c80's birth, say — stop at the branch that decides it."""
        ends = frozenset(ends)
        allowed = set(self.body(fn))
        for a in allow:
            allowed |= self.body(a)
        esp = STACK + STACK_SIZE - 0x100
        for v in reversed(args):
            esp -= 4
            self.write(esp, 4, v)
        esp -= 4
        self.write(esp, 4, RET_SENTINEL)
        for name, v in (regs or {}).items():     # `fn` may be a mid-routine
            self.uc.reg_write(REGS[name], v & 0xffffffff)   # address, too
        self.uc.reg_write(UC_X86_REG_ESP, esp)
        self._run(fn, RET_SENTINEL, allowed, dict(stubs or {}), False,
                  max_insns, ends=ends)
        return self.uc.reg_read(UC_X86_REG_EIP)

    def run_range(self, start, end, regs=None, max_insns=100_000, allow=(),
                  stubs=None):
        """Execute straight-line engine code from `start` up to (not
        including) `end` — for logic the compiler inlined, like the RNG.
        `allow` lists function entries the range may call for real; `stubs`
        works as for `call()`.
        Returns the register file afterwards."""
        esp = STACK + STACK_SIZE - 0x100
        self.uc.reg_write(UC_X86_REG_ESP, esp)
        for name, v in (regs or {}).items():
            self.uc.reg_write(REGS[name], v & 0xffffffff)
        allowed = set()
        for fn in allow:
            allowed |= self.body(fn)
        a = start
        while a < end:
            ins = next(self._cs.disasm(bytes(self.uc.mem_read(a, 16)), a, 1))
            allowed.add(a)
            a += ins.size
        self._run(start, end, allowed, dict(stubs or {}), False, max_insns)
        return {k: self.reg(k) for k in REGS}

    def _run(self, start, until, allowed, stubs, stub_all, max_insns,
             ends=frozenset()):
        err = []

        def on_code(uc, addr, size, _):
            if addr in ends:
                uc.emu_stop()
                return
            if addr in allowed or addr == until:
                return
            if addr in stubs or stub_all:
                v = stubs.get(addr, 0)
                pop = 0
                if isinstance(v, tuple):     # (value, bytes): a callee-pops
                    v, pop = v               # (stdcall / thiscall `ret n`) stub
                if callable(v):
                    v = v(self)
                esp = uc.reg_read(UC_X86_REG_ESP)
                ret = self.read(esp)
                self.stub_log.append((addr, [self.read(esp + 4 * (i + 1))
                                             for i in range(4)]))
                uc.reg_write(UC_X86_REG_EAX, (v or 0) & 0xffffffff)
                uc.reg_write(UC_X86_REG_ESP, esp + 4 + pop)
                uc.reg_write(UC_X86_REG_EIP, ret)
                return
            err.append('left the function body: execution reached 0x%08x '
                       '(stub it, allow it, or extend the case)' % addr)
            uc.emu_stop()

        def on_unmapped(uc, access, addr, size, value, _):
            err.append('touched unmapped memory at 0x%08x (eip 0x%08x)'
                       % (addr, uc.reg_read(UC_X86_REG_EIP)))
            return False

        h1 = self.uc.hook_add(UC_HOOK_CODE, on_code, begin=self.base,
                              end=self.image_end)
        h2 = self.uc.hook_add(UC_HOOK_MEM_UNMAPPED, on_unmapped)
        try:
            self.uc.emu_start(start, until, count=max_insns)
        except UcError as e:
            if not err:
                err.append('%s at eip 0x%08x' % (e, self.uc.reg_read(UC_X86_REG_EIP)))
        finally:
            self.uc.hook_del(h1)
            self.uc.hook_del(h2)
        if err:
            raise OracleError(err[0])
        if ends and self.uc.reg_read(UC_X86_REG_EIP) in ends:
            return
        if self.uc.reg_read(UC_X86_REG_EIP) != until:
            raise OracleError('stopped at 0x%08x before reaching 0x%08x '
                              '(instruction cap?)'
                              % (self.uc.reg_read(UC_X86_REG_EIP), until))


def _imm_target(ins):
    op = ins.op_str.strip()
    if op.startswith('0x'):
        try:
            return int(op, 16)
        except ValueError:
            return None
    return None


# =============================================================================
# SELF-TEST — the harness proves itself before it is allowed to judge us.
# =============================================================================

def self_test():
    o = Oracle()
    fails = 0

    def check(cond, what):
        nonlocal fails
        print(('ok    ' if cond else 'FAIL  ') + what)
        if not cond:
            fails += 1

    # 1. constant.dat really landed: HUT1_SPROG_TIME binds BLDG[1]+0x3c, whose
    #    compiled value is 600 and whose runtime value is not (CLAUDE.md).
    sprog = o.read(cbt.BLDG_VA + 1 * cbt.BLDG_STRIDE + 0x3c, 2)
    check(sprog != 600, 'constant.dat applied: small hut SPROG_TIME = %d, not '
          'the compiled 600' % sprog)
    check(len(o.patches) > 30, '%d load-time patches applied' % len(o.patches))

    # 2. A function runs and returns: atan(1, 0) is due east of the origin's
    #    frame. Known answers from the table itself: atan(x, 0) for x > 0 is
    #    0x200 + T[0] = 0x200, and (0, y > 0) is 0x400 - T[0] = 0x400.
    o.reset()
    check(o.call(0x586074, 5, 0) & 0x7ff == 0x200, 'atan(5, 0) = 0x200')
    o.reset()
    check(o.call(0x586074, 0, 5) & 0x7ff == 0x400, 'atan(0, 5) = 0x400')

    # 3. The fence holds: a function that calls out must be refused unless the
    #    callee is stubbed. FUN_004ba2c0 calls 0x403a00 on a stage change.
    o.reset()
    refused = False
    try:
        shell, bldg = _stage_objects(o, subtype=1, hp=300, old_stage=4)
        o.call(0x4ba2c0, shell, -150)
    except OracleError as e:
        refused = 'left the function body' in str(e)
    check(refused, 'an un-stubbed call out of the body is refused')

    # 4. ...and the same call with stub_all runs and logs the callee.
    o.reset()
    shell, bldg = _stage_objects(o, subtype=1, hp=300, old_stage=4)
    o.call(0x4ba2c0, shell, -150, stub_all=True)
    check(any(a == 0x403a00 for a, _ in o.stub_log),
          'stub_all logs the stage-change call to 0x403a00')
    check(o.read(bldg + 0x78, 1) == 2,
          '300 -> 150 hp in a 300-hp hut is stage (4*150-1)//299 = 2')

    # 5. reset() really resets: a write to the image does not leak.
    o.write(0x5861b4, 2, 0x1234)
    o.reset()
    check(o.read(0x5861b4, 2) == 0, 'reset() restores the image (atan T[0] = 0)')

    print('%s: %d failure(s)' % ('SELF-TEST', fails))
    return fails == 0


# Shared with oracle_cases.py: FUN_004ba2c0's two objects. The SHELL carries
# hit points at +0x96 and its building's thing index at +0x92; the thing table
# at 0x890390 maps that index to the BUILDING, whose +0x2a is its type
# (non-zero), +0x2b its subtype, +0x0c bit 0 a "dead" flag and +0x78 its stage.
THING_TABLE = 0x890390


def _stage_objects(o, subtype, hp, old_stage, idx=7):
    shell = o.alloc(0xc0)
    bldg = o.alloc(0xc0)
    o.write(shell + 0x96, 2, hp)
    o.write(shell + 0x92, 2, idx)
    o.write(THING_TABLE + 4 * idx, 4, bldg)
    o.write(bldg + 0x2a, 1, 2)
    o.write(bldg + 0x2b, 1, subtype)
    o.write(bldg + 0x78, 1, old_stage)
    o.write(bldg + 0x0e, 1, 0x10)          # skip the stage-4 re-link calls
    return shell, bldg


if __name__ == '__main__':
    sys.exit(0 if self_test() else 1)
