#!/usr/bin/env python3
"""Run the ORIGINAL GAME — a whole level, turn after turn — in Unicorn.

    python3 tools/exe_game.py [level] [turns]      # births, upgrades, RNG draws

docs/engine/decodes/rng_parity.md. `tools/x86_oracle.py` runs one engine
routine on a hand-staged world; `tools/convert_level_variants.py` ran the level
loader's object loop. This runs the game itself: the single-player level start
`FUN_004858f0(level)` as the front end calls it, then the scheduler's
single-player turn body (`0x4a5996..0x4a59ad`) once per game turn:

    FUN_004b3920 ; FUN_00461510 (the computer players, unless
    [0x89c661] & 0x800000) ; FUN_004a5d40 ; FUN_004ec6f0 (the game turn)

with every routine in the image live. What makes that possible:

  * A Win32 SHIM. Every import slot is pointed at a stub page, and the few
    imports the level start and the turn actually reach are emulated in
    Python: files (CreateFileA / ReadFile / SetFilePointer / GetFileSize /
    FindFirstFileA / GetFileAttributesA, served from oldgamefiles/extracted —
    the game's own LEVELS, OBJECTS, DATA and CPSCR/CPATR files), a bump heap
    (HeapAlloc, VirtualAlloc, GlobalAlloc), the CRT's critical sections and
    interlocked ops as no-ops, and an FS segment with an empty SEH chain. Any
    other import STOPS the run and names itself — nothing is silently skipped.
  * The game's own START-UP INIT (`FUN_004a4f70`) is run in part: the
    routines from its list that set up simulation state (the thing pools
    `FUN_004ed820`/`FUN_004ed880`/`FUN_004ee300`, the animation tables
    `FUN_0042c320`, the rest of the 0x42xxxx resets — `INIT` below). The
    window, DirectDraw, sound and network parts are not run.
  * Two routines are SKIPPED, each refused by `skip()` if the static call graph
    (Ghidra's listing) says it can reach a writer of the game RNG: `FUN_0049cad0`
    (front-end screen/sound teardown) and `FUN_004a2920` (a 64-byte palette copy
    from a start-up pointer).

What is NOT emulated: the drawn frame. Per-frame routines (the message icons
`FUN_004314c0`, the start camera, the animation stepper `FUN_004ee770`, input)
do not run. The stepper cannot reach the game RNG (call graph). The message
pass can in principle; on a level whose script opens a message box the game
would PAUSE under the box, which this runner does not model — it runs every
turn as if the player clicked OK at once.

The RNG `[0x89d178]` is watched by a memory hook: a draw is the
`v = s*0x24a1 + 0x24df` store followed by `ror v, 13` (or the rotated value
stored at once); each is logged as (game turn `[0x89d188]` at the draw, the
writing instruction's address, the new value). Any other store is logged as a
SET (the level-start seed).

Verified against footage of the retail game (level 1, `level1_hut_race.md`):
every birth and both Large upgrades land exactly 5 turns before the capture's
turn numbers (births 105 108 1321 1532 2273 3208 3614 3924 4054 4845 5190
5425 5486 against 110 ... 5491; Large 4696 / 5014 against 4701 / 5019).
"""
import os
import re
import pickle
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import x86_oracle as X  # noqa: E402
from unicorn import UC_HOOK_CODE, UC_HOOK_MEM_WRITE, UC_HOOK_MEM_UNMAPPED, \
    UC_PROT_ALL, UcError  # noqa: E402
from unicorn.x86_const import (UC_X86_REG_EAX, UC_X86_REG_ESP, UC_X86_REG_EIP,  # noqa: E402
                               UC_X86_REG_GDTR, UC_X86_REG_FS, UC_X86_REG_DS,
                               UC_X86_REG_ES, UC_X86_REG_SS)

RNG = 0x89d178
GAME_TURN = 0x89d188
LIVE = 0x890324
IMP_BASE = 0x40000000
HEAP2 = 0x50000000
HEAP2_SIZE = 0x4000000
GAME = X.GAME_DIR
LISTING = os.path.join(os.path.dirname(HERE), 'oldgamefiles', 'd3d_listing.txt')
CG_CACHE = os.path.join(os.path.dirname(HERE), 'oldgamefiles', 'd3d_callgraph.pkl')

# FUN_004a4f70's simulation-side start-up calls, in its order (0x4a5107..).
INIT = [0x42c320, 0x45db50, 0x4b26c0, 0x42c130, 0x42bf20, 0x42c170, 0x4ed820,
        0x4ed880, 0x42c150, 0x4ee300, 0x443980, 0x49b640, 0x4bce20, 0x402e20,
        0x49a5f0, 0x422fa0, 0x40c880, 0x429c00, 0x42bea0, 0x42b910, 0x42b7f0,
        0x42c1a0, 0x42c1c0, 0x42c210, 0x429a00, 0x429ad0, 0x4c24e0]
SKIPS = [0x49cad0, 0x4a2920]
TURN_BODY = (0x4b3920, 0x461510, 0x4a5d40, 0x4ec6f0)

NOOPS = {
    'EnterCriticalSection': (0, 1), 'LeaveCriticalSection': (0, 1),
    'InitializeCriticalSection': (0, 1), 'DeleteCriticalSection': (0, 1),
    'GetLastError': (0, 0), 'SetLastError': (0, 1), 'Sleep': (0, 1),
    'OutputDebugStringA': (0, 1), 'GetCurrentThreadId': (1, 0),
    'GetCurrentProcessId': (1, 0),
    'CreateSemaphoreA': (0x5000, 4), 'WaitForSingleObject': (0, 2),
    'ReleaseSemaphore': (1, 3), 'CreateEventA': (0x5004, 4), 'SetEvent': (1, 1),
    'ResetEvent': (1, 1), 'CreateMutexA': (0x5008, 3), 'ReleaseMutex': (1, 1),
    'HeapFree': (1, 3), 'GetProcessHeap': (0x6000, 0), 'HeapCreate': (0x6000, 3),
    'VirtualFree': (1, 3), 'GlobalFree': (0, 1), 'CloseHandle': (1, 1),
    'FindClose': (1, 1), 'timeGetTime': (1000, 0), 'GetTickCount': (1000, 0),
}


def ror13(v):
    return ((v >> 13) | (v << 19)) & 0xffffffff


# --- the static call graph (Ghidra listing): which routines can draw ---------

_CG = None


def callgraph():
    """({fn: callees}, {fn that stores [0x89d178]}, {addr: fn}) from the listing."""
    global _CG
    if _CG is not None:
        return _CG
    if os.path.exists(CG_CACHE):
        _CG = pickle.load(open(CG_CACHE, 'rb'))
        return _CG
    if not os.path.exists(LISTING):
        # No Ghidra listing on this machine (a cloud session): rebuild the
        # same three tables with capstone (tools/exe_callgraph.py).
        import exe_callgraph
        _CG = exe_callgraph.build()
        pickle.dump(_CG, open(CG_CACHE, 'wb'))
        return _CG
    calls, writers, fnof = {}, set(), {}
    for line in open(LISTING):
        fn, rest = line.split('\t', 1)
        f = int(fn, 16)
        a = int(rest[:8], 16)
        fnof[a] = f
        calls.setdefault(f, set())
        m = re.search(r': (CALL|JMP) 0x([0-9a-f]+)', rest)
        if m:
            calls[f].add(int(m.group(2), 16))
        if re.search(r': (MOV|XCHG)\s+(dword ptr )?\[0x0089d178\]', rest):
            writers.add(f)
    _CG = (calls, writers, fnof)
    pickle.dump(_CG, open(CG_CACHE, 'wb'))
    return _CG


def callgraph_capstone():
    """The same three tables from a capstone linear sweep of .text, for a
    checkout without Ghidra's listing (a cloud session). A function is any
    `call rel32` target (plus the image's entry); an address belongs to the
    nearest function start at or below it; a function's callees are the
    `call`/`jmp rel32` targets in its span that are themselves function starts
    (a jmp inside the span is a branch, not a call); a writer holds an
    instruction whose memory destination is [0x89d178]. Like the listing, it
    sees direct calls only — a routine reached through a pointer has no edge."""
    import bisect
    import capstone
    import pefile
    pe = pefile.PE(X.DEFAULT_EXE, fast_load=True)
    base = pe.OPTIONAL_HEADER.ImageBase
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
    md.detail = True
    md.skipdata = True
    ins = []
    for sec in pe.sections:
        if not (sec.Characteristics & 0x20000000):
            continue
        lo = base + sec.VirtualAddress
        for i in md.disasm(sec.get_data(), lo):
            ins.append(i)
    starts = {base + pe.OPTIONAL_HEADER.AddressOfEntryPoint}
    rel = []
    for i in ins:
        if i.mnemonic in ('call', 'jmp') and i.operands and \
                i.operands[0].type == capstone.x86.X86_OP_IMM:
            t = i.operands[0].imm & 0xffffffff
            rel.append((i.address, i.mnemonic, t))
            if i.mnemonic == 'call':
                starts.add(t)
    st = sorted(starts)

    def owner(a):
        k = bisect.bisect_right(st, a) - 1
        return st[k] if k >= 0 else a
    calls, writers, fnof = {f: set() for f in st}, set(), {}
    for i in ins:
        fnof[i.address] = owner(i.address)
        if i.mnemonic in ('mov', 'xchg') and i.operands and \
                i.operands[0].type == capstone.x86.X86_OP_MEM and \
                (i.operands[0].mem.disp & 0xffffffff) == RNG and i.operands[0].mem.base == 0:
            writers.add(owner(i.address))
    for a, mn, t in rel:
        f = owner(a)
        if mn == 'call' or (t in starts and owner(t) != f):
            calls.setdefault(f, set()).add(t)
    return calls, writers, fnof


def _reaches_rng_descent(fn, o):
    """reaches_rng without the Ghidra listing (a cloud clone has none): follow
    every direct `call` from `fn` through the oracle's own recursive-descent
    bodies (`X.Oracle.body`, jump tables included) and look for a store to
    [0x89d178]. Indirect calls (COM vtables, import slots, CRT callbacks) are
    not followed — exactly as the listing-built graph, which records only
    direct CALL targets."""
    seen, work = set(), [fn]
    while work:
        g = work.pop()
        if g in seen:
            continue
        seen.add(g)
        for a in sorted(o.body(g)):
            ins = next(o._cs.disasm(bytes(o.uc.mem_read(a, 16)), a, 1))
            op = ins.op_str
            if ins.mnemonic in ('mov', 'xchg') and op.startswith(('dword ptr [0x89d178]',)):
                return True
            if ins.mnemonic == 'call':
                if op.startswith('0x'):
                    t = int(op, 16)
                    if o.base <= t < o.image_end:
                        work.append(t)
    return False


def have_callgraph():
    return os.path.exists(CG_CACHE) or os.path.exists(LISTING)


def reaches_rng(fn, o=None):
    if not os.path.exists(CG_CACHE) and not os.path.exists(LISTING) and o is not None:
        return _reaches_rng_descent(fn, o)
    calls, writers, _ = callgraph()
    seen, work = set(), [fn]
    while work:
        g = work.pop()
        if g in seen:
            continue
        seen.add(g)
        if g in writers:
            return True
        work.extend(calls.get(g, ()))
    return False


def fn_of(addr):
    if not have_callgraph():
        return addr
    return callgraph()[2].get(addr, addr)


class Game:
    def __init__(self, verbose=False):
        self.verbose = verbose
        self.o = X.Oracle()
        self.uc = self.o.uc
        uc, o = self.uc, self.o
        uc.mem_map(IMP_BASE, 0x10000, UC_PROT_ALL)
        uc.mem_map(HEAP2, HEAP2_SIZE, UC_PROT_ALL)
        self.htop = HEAP2
        self.imps = {}
        i = 0
        for e in o.pe.DIRECTORY_ENTRY_IMPORT:
            for imp in e.imports:
                a = IMP_BASE + 16 * i
                name = (imp.name or b'ord%d' % imp.ordinal).decode()
                self.imps[a] = (e.dll.decode(), name)
                o.write(imp.address, 4, a)
                uc.mem_write(a, b'\xc3')
                i += 1
        self._segments()
        self.files = {}
        self.next_h = 0x100
        self.draws = []          # (game turn, eip, value)
        self.lin = None
        self.last = o.read(RNG)
        self.err = None
        self._index = None
        uc.hook_add(UC_HOOK_CODE, self._imp, begin=IMP_BASE, end=IMP_BASE + 0x10000)
        uc.hook_add(UC_HOOK_MEM_WRITE, self._rngw, begin=RNG, end=RNG + 3)
        uc.hook_add(UC_HOOK_MEM_UNMAPPED, self._unm)
        self.cur = 0             # the thing FUN_004ed700 is thinking for
        self.bt_unowned = False  # log a call chain for draws outside a think
        uc.hook_add(UC_HOOK_CODE, self._think, begin=0x4ed700, end=0x4ed700)
        for f in SKIPS:
            self.skip(f)
        o.write(0x59df0c, 4, self.halloc(0x40000))   # the level-file scratch buffer
        o.write(0x892443, 4, self.halloc(0x400))     # the creation-record stack
        o.write(0x89ce3a, 1, 0xff)                   # no object bank loaded yet
        for f in INIT:
            self.call(f)

    def _segments(self):
        # An FS segment over a TEB with an empty SEH chain (the CRT's
        # `mov eax, fs:[0]` frames), and flat CS/DS/ES/SS.
        self.teb = self.halloc(0x1000)
        self.o.write(self.teb, 4, 0xffffffff)
        self.o.write(self.teb + 0x18, 4, self.teb)
        gdt = self.halloc(0x100)

        def desc(base, limit, access, flags):
            return ((limit & 0xffff) | ((base & 0xffffff) << 16) | (access << 40)
                    | (((limit >> 16) & 0xf) << 48) | (flags << 52)
                    | (((base >> 24) & 0xff) << 56))
        self.uc.mem_write(gdt + 8, struct.pack('<Q', desc(0, 0xfffff, 0x9a, 0xc)))
        self.uc.mem_write(gdt + 16, struct.pack('<Q', desc(0, 0xfffff, 0x92, 0xc)))
        self.uc.mem_write(gdt + 24, struct.pack('<Q', desc(self.teb, 0xfff, 0x92, 0x4)))
        self.uc.reg_write(UC_X86_REG_GDTR, (0, gdt, 0x100, 0))
        self.uc.reg_write(UC_X86_REG_FS, 3 << 3)
        for r in (UC_X86_REG_DS, UC_X86_REG_ES, UC_X86_REG_SS):
            self.uc.reg_write(r, 2 << 3)

    def halloc(self, n):
        a = (self.htop + 15) & ~15
        self.htop = a + n
        if self.htop > HEAP2 + HEAP2_SIZE:
            raise X.OracleError('emulated heap exhausted')
        return a

    def log(self, s):
        if self.verbose:
            print('   ', s)

    # --- hooks ---------------------------------------------------------------

    def _unm(self, uc, access, addr, size, value, _):
        self.err = 'unmapped 0x%08x at eip 0x%08x' % (addr, uc.reg_read(UC_X86_REG_EIP))
        return False

    def _think(self, uc, addr, size, _):
        self.cur = self.o.read(uc.reg_read(UC_X86_REG_ESP) + 4)

    def thing_desc(self, t):
        if not t:
            return '-'
        r = self.o.read
        return '%d/%d o%d #%d s%d' % (r(t + 0x2a, 1), r(t + 0x2b, 1), r(t + 0x2f, 1),
                                     r(t + 0x24, 2), r(t + 0x2c, 1))

    def _rngw(self, uc, access, addr, size, value, _):
        eip = uc.reg_read(UC_X86_REG_EIP)
        if addr != RNG or size != 4:
            self.err = 'partial RNG store (size %d) at 0x%x' % (size, eip)
            uc.emu_stop()
            return
        v = value & 0xffffffff
        lin = (self.last * 0x24a1 + 0x24df) & 0xffffffff
        gt = self.o.read(GAME_TURN)
        if v == lin:
            self.lin = v
            self.lin_eip = eip
            return
        who = self.thing_desc(self.cur)
        if self.cur == 0 and self.bt_unowned:
            who += ' via ' + self.backtrace(6)
        if (self.lin is not None and v == ror13(self.lin)) or v == ror13(lin):
            self.draws.append((gt, eip, v, who))
        elif self.lin is not None and \
                v == ror13((ror13(self.lin) * 0x24a1 + 0x24df) & 0xffffffff):
            # TWO draws, the first stored un-rotated: FUN_004d66e0 (the wild
            # man's meet) stores the linear step raw (0x4d6736), rotates only
            # its stack copy, and steps the SECOND draw from that rotated copy
            # before storing it rotated (0x4d678a). The stream is exactly two
            # ordinary draws; until 2026-11-14 this logged them as one SET,
            # which the diff dropped, so level 3 looked two draws short.
            self.draws.append((gt, self.lin_eip, ror13(self.lin), who))
            self.draws.append((gt, eip, v, who))
        else:
            self.draws.append((gt, eip, v, who, 'SET'))
        self.last = v
        self.lin = None

    def _imp(self, uc, addr, size, _):
        dll, name = self.imps.get(addr, ('?', '?'))
        esp = uc.reg_read(UC_X86_REG_ESP)
        ret = self.o.read(esp)
        args = [self.o.read(esp + 4 * (k + 1)) for k in range(8)]
        h = getattr(self, 'w_' + name, None)
        if h is None and name in NOOPS:
            rv, na = NOOPS[name]
            h = lambda a, rv=rv, na=na: (rv, na)  # noqa: E731
        if h is None:
            self.err = 'import %s!%s called from 0x%08x' % (dll, name, ret)
            uc.emu_stop()
            return
        eax, npop = h(args)
        uc.reg_write(UC_X86_REG_EAX, eax & 0xffffffff)
        uc.reg_write(UC_X86_REG_ESP, esp + 4 + 4 * npop)
        uc.reg_write(UC_X86_REG_EIP, ret)

    def skip(self, fn, ret=0):
        if reaches_rng(fn, self.o):
            raise SystemExit('refusing to skip 0x%x: it can reach an RNG writer' % fn)

        def h(uc, addr, size, _):
            esp = uc.reg_read(UC_X86_REG_ESP)
            uc.reg_write(UC_X86_REG_EAX, ret)
            uc.reg_write(UC_X86_REG_ESP, esp + 4)
            uc.reg_write(UC_X86_REG_EIP, self.o.read(esp))
        self.uc.hook_add(UC_HOOK_CODE, h, begin=fn, end=fn)

    # --- the Win32 shim (stdcall: (eax, argument count)) -------------------

    def cstr(self, a):
        return bytes(self.uc.mem_read(a, 300)).split(b'\0')[0].decode('latin1')

    def find(self, path):
        parts = [p for p in path.replace('/', '\\').split('\\') if p and p != '.']
        if self._index is None:
            self._index = {}
            for sub in ('levels', 'data', 'objects', 'language', 'sound', ''):
                for root, _dirs, fs in os.walk(os.path.join(GAME, sub)):
                    if 'levluw' in root.lower() or 'fmv' in root.lower():
                        continue
                    for n in fs:
                        self._index.setdefault(n.lower(), os.path.join(root, n))
        return self._index.get(parts[-1].lower()) if parts else None

    def is_dir(self, path):
        parts = [p for p in path.replace('/', '\\').split('\\') if p]
        return bool(parts) and os.path.isdir(os.path.join(GAME, parts[-1].lower()))

    def w_CreateFileA(self, a):
        p = self.cstr(a[0])
        f = self.find(p)
        self.log('CreateFileA %r -> %s' % (p, f))
        if f is None:
            return (-1, 7)
        h = self.next_h
        self.next_h += 4
        self.files[h] = [open(f, 'rb').read(), 0]
        return (h, 7)

    def w_ReadFile(self, a):
        h, buf, n, got = a[0], a[1], a[2], a[3]
        d, pos = self.files[h]
        chunk = d[pos:pos + n]
        self.uc.mem_write(buf, chunk)
        self.files[h][1] = pos + len(chunk)
        if got:
            self.o.write(got, 4, len(chunk))
        return (1, 5)

    def w_GetFileSize(self, a):
        return (len(self.files[a[0]][0]), 2)

    def w_SetFilePointer(self, a):
        h, dist, meth = a[0], a[1], a[3]
        if dist & 0x80000000:
            dist -= 1 << 32
        d, pos = self.files[h]
        self.files[h][1] = [dist, pos + dist, len(d) + dist][meth]
        return (self.files[h][1], 4)

    def w_GetFileAttributesA(self, a):
        p = self.cstr(a[0])
        if self.find(p):
            return (0x80, 1)
        return ((0x10 if self.is_dir(p) else 0xffffffff), 1)

    def w_FindFirstFileA(self, a):
        f = self.find(self.cstr(a[0]))
        if not f:
            return (-1, 2)
        d = a[1]
        self.uc.mem_write(d, b'\0' * 0x140)
        self.o.write(d, 4, 0x80)
        self.o.write(d + 0x20, 4, os.path.getsize(f))
        self.uc.mem_write(d + 0x2c, os.path.basename(f).upper().encode() + b'\0')
        return (0x7000, 2)

    def w_GetCommandLineA(self, a):
        if not hasattr(self, '_cmd'):
            self._cmd = self.halloc(32)
            self.uc.mem_write(self._cmd, b'D3DPopTB.exe\0')
        return (self._cmd, 0)

    def w_HeapAlloc(self, a):
        return (self.halloc(max(a[2], 1) + 16), 3)

    def w_HeapReAlloc(self, a):
        p = self.halloc(a[3] + 16)
        self.uc.mem_write(p, bytes(self.uc.mem_read(a[2], a[3])))
        return (p, 4)

    def w_VirtualAlloc(self, a):
        p = (self.halloc(a[1] + 0x1000) + 0xfff) & ~0xfff
        return (p, 4)

    def w_GlobalAlloc(self, a):
        return (self.halloc(a[1] + 16), 2)

    def w_InterlockedIncrement(self, a):
        v = (self.o.read(a[0]) + 1) & 0xffffffff
        self.o.write(a[0], 4, v)
        return (v, 1)

    def w_InterlockedDecrement(self, a):
        v = (self.o.read(a[0]) - 1) & 0xffffffff
        self.o.write(a[0], 4, v)
        return (v, 1)

    def w_InterlockedExchange(self, a):
        v = self.o.read(a[0])
        self.o.write(a[0], 4, a[1])
        return (v, 2)

    # --- running -------------------------------------------------------------

    def backtrace(self, n=12):
        esp = self.uc.reg_read(UC_X86_REG_ESP)
        top = X.STACK + X.STACK_SIZE
        out = []
        for k in range(0, min(0x4000, top - esp - 4), 4):
            v = self.o.read(esp + k)
            if 0x401000 <= v < 0x590000:
                b = bytes(self.uc.mem_read(v - 5, 5))
                if b[0] == 0xe8:
                    out.append('%x(->%x)' % (v, (v + struct.unpack('<i', b[1:])[0]) & 0xffffffff))
            if len(out) >= n:
                break
        return ' '.join(out)

    def call(self, fn, *args, cap=500_000_000):
        uc = self.uc
        esp = X.STACK + X.STACK_SIZE - 0x1000
        for v in reversed(args):
            esp -= 4
            self.o.write(esp, 4, v)
        esp -= 4
        self.o.write(esp, 4, X.RET_SENTINEL)
        uc.reg_write(UC_X86_REG_ESP, esp)
        self.err = None
        try:
            uc.emu_start(fn, X.RET_SENTINEL, count=cap)
        except UcError as e:
            if not self.err:
                self.err = '%s at eip 0x%08x' % (e, uc.reg_read(UC_X86_REG_EIP))
        if self.err:
            raise X.OracleError('0x%x: %s; stack %s' % (fn, self.err, self.backtrace()))
        if uc.reg_read(UC_X86_REG_EIP) != X.RET_SENTINEL:
            raise X.OracleError('0x%x stopped at 0x%x' % (fn, uc.reg_read(UC_X86_REG_EIP)))
        return uc.reg_read(UC_X86_REG_EAX)

    def load(self, level):
        """`level` is the campaign number (1 = levl2001)."""
        self.call(0x4858f0, level)

    def turn(self):
        for f in TURN_BODY:
            if f == 0x461510 and self.o.read(0x89c661) & 0x800000:
                continue
            self.cur = 0
            self.call(f)
        self.cur = 0

    def game_turn(self):
        return self.o.read(GAME_TURN)

    def things(self):
        out = []
        t = self.o.read(LIVE)
        while t and len(out) < 5000:
            out.append(t)
            t = self.o.read(t + 4)
        return out

    def census(self):
        c = {}
        for t in self.things():
            k = (self.o.read(t + 0x2a, 1), self.o.read(t + 0x2b, 1), self.o.read(t + 0x2f, 1))
            c[k] = c.get(k, 0) + 1
        return c


def events(g, turns, log=print):
    """Run `turns` game turns; report each change in a person or building
    count as (turn after the change, (type, subtype, owner), before, after)."""
    out = []
    prev = g.census()
    for _ in range(turns):
        g.turn()
        c = g.census()
        for k in sorted(set(c) | set(prev)):
            if k[0] in (1, 2) and c.get(k, 0) != prev.get(k, 0):
                e = (g.game_turn(), k, prev.get(k, 0), c.get(k, 0))
                out.append(e)
                if log:
                    log('turn %5d  type %d sub %2d owner %3d  %d -> %d' % (e[0], *k, e[2], e[3]))
        prev = c
    return out


def main():
    level = int(sys.argv[1]) if len(sys.argv) > 1 else 1
    turns = int(sys.argv[2]) if len(sys.argv) > 2 else 1500
    g = Game()
    g.load(level)
    print('level %d loaded: %d things, %d draws' % (level, len(g.things()), len(g.draws)))
    events(g, turns)
    print('%d draws in %d turns' % (len(g.draws), turns))


if __name__ == '__main__':
    main()
