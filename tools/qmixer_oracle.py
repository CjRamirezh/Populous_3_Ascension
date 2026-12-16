#!/usr/bin/env python3
"""Run the game's own QMixer.dll as an oracle for how loud a sound plays.

D3DPopTB.exe does not mix or attenuate audio itself. Its sound manager hands
every effect to QSound's QMixer (the QMixer.dll that ships beside the exe):
a 0..32767 channel volume (QSWaveMixSetVolume), an integer POLAR position
{azimuth degrees, range 0..32767, elevation} (QSWaveMixSetPosition), and a
distance mapping {min 1, max 200, scale 1} (QSWaveMixSetDistanceMapping).
Everything after that -- the distance roll-off, the stereo placement, the
gain law -- is QMixer's arithmetic, so it is QMixer's code that has to be run.

Two levels, both in Unicorn on the real DLL image:

  * `QMixer.call(fn, ...)` runs one PURE routine (the distance roll-off
    0x18009460, the dB conversion 0x18004d30, the pan conversion 0x18004b10)
    exactly like tools/x86_oracle.py runs an engine routine.

  * `QMixer.session(...)` boots the whole library -- its own CRT start-up
    (DllMain), QSWaveMixInitEx, Activate, OpenChannel, the distance mapping
    the game sets -- with the Win32 imports it needs answered by Python stubs
    (heap, critical sections, timers, a fake waveOut device that RECORDS what
    the mixer writes). A test sound is then played on a channel configured the
    way D3DPopTB configures an effect channel (0x2030000, 0x0056f8ba), and the
    mixed PCM that QMixer hands to waveOut is measured. That is the software
    3D path every machine without DirectSound hardware 3D voices uses (every
    Windows since Vista, and Wine): see docs/formats/sdt-audio.md "How loud".

Usage:

    from qmixer_oracle import QMixer
    q = QMixer()
    q.call(0x18004d30, f32(0.5))            # gain -> DirectSound hundredths dB
    s = q.session(); s.measure(volume=32767, azimuth=0, rng=0)

Self-test: `python3 tools/qmixer_oracle.py`.
"""
import os
import struct
import sys

import pefile
from unicorn import Uc, UcError, UC_ARCH_X86, UC_MODE_32, UC_HOOK_CODE, \
    UC_HOOK_MEM_UNMAPPED, UC_PROT_ALL
from unicorn.x86_const import (
    UC_X86_REG_EAX, UC_X86_REG_ECX, UC_X86_REG_EDX, UC_X86_REG_ESP,
    UC_X86_REG_EIP, UC_X86_REG_FPCW, UC_X86_REG_FP0,
)

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
# POP_GAME_DIR (set by tools/convert_all.py --src) points at the extracted game,
# as in x86_oracle.py; the developer checkout's oldgamefiles/ is the fallback.
GAME_DIR = os.environ.get('POP_GAME_DIR') or os.path.join(ROOT, 'oldgamefiles', 'extracted')


def default_dll():
    """QMixer.dll in the game folder, matched without regard to case (a
    Steam or Linux copy may spell it differently)."""
    game = os.environ.get('POP_GAME_DIR') or GAME_DIR
    try:
        for name in os.listdir(game):
            if name.lower() == 'qmixer.dll':
                return os.path.join(game, name)
    except OSError:
        pass
    return os.path.join(game, 'QMixer.dll')


DLL = default_dll()

HEAP = 0x30000000
HEAP_SIZE = 0x04000000
STACK = 0x50000000
STACK_SIZE = 0x00200000
STUBS = 0x60000000           # one 16-byte slot per import
RET_SENTINEL = 0x61000000
PAGE = 0x1000
FPCW_DEFAULT = 0x027f


def f32(x):
    """A float's bits, for passing a `float` argument on the stack."""
    return struct.unpack('<I', struct.pack('<f', x))[0]


def as_f32(bits):
    return struct.unpack('<f', struct.pack('<I', bits & 0xffffffff))[0]


class QMixerError(RuntimeError):
    pass


# stdcall argument counts (bytes popped = 4 * n). wsprintfA is cdecl.
ARGS = {
    'GetCPInfo': 2, 'GetACP': 0, 'GetModuleHandleA': 1, 'ReadFile': 5,
    'SetEndOfFile': 1, 'IsBadWritePtr': 2, 'IsBadReadPtr': 2,
    'GetLogicalDrives': 0, 'OpenFile': 3, 'lstrcatA': 2, 'lstrcpyA': 2,
    'GetModuleFileNameA': 3, 'GetPrivateProfileIntA': 4,
    'GetPrivateProfileStringA': 6, 'PulseEvent': 1, 'SetEvent': 1,
    'SetThreadPriority': 2, 'CreateEventA': 4, 'CloseHandle': 1,
    'WaitForSingleObject': 2, 'LockResource': 1, 'SizeofResource': 2,
    'LoadResource': 2, 'FindResourceA': 3, 'GetFullPathNameA': 4,
    'MapViewOfFile': 5, 'CreateFileMappingA': 6, 'CreateFileA': 7,
    'UnmapViewOfFile': 1, 'GetProcAddress': 2, 'LoadLibraryA': 1, 'Sleep': 1,
    'GetCurrentProcessId': 0, 'QueryPerformanceCounter': 1,
    'InitializeCriticalSection': 1, 'DeleteCriticalSection': 1,
    'LeaveCriticalSection': 1, 'EnterCriticalSection': 1, 'CreateMutexA': 3,
    'ReleaseMutex': 1, 'OutputDebugStringA': 1, 'GetCommandLineA': 0,
    'GetVersion': 0, 'GetLastError': 0, 'ResumeThread': 1, 'CreateThread': 6,
    'TlsSetValue': 2, 'ExitThread': 1, 'InterlockedDecrement': 1,
    'InterlockedIncrement': 1, 'HeapDestroy': 1, 'HeapFree': 3,
    'HeapAlloc': 3, 'ExitProcess': 1, 'TerminateProcess': 2,
    'GetCurrentProcess': 0, 'GetCurrentThreadId': 0, 'TlsAlloc': 0,
    'TlsFree': 1, 'SetLastError': 1, 'TlsGetValue': 1, 'SetHandleCount': 1,
    'GetStdHandle': 1, 'GetFileType': 1, 'GetStartupInfoA': 1,
    'LCMapStringW': 6, 'VirtualAlloc': 4, 'GetOEMCP': 0,
    'FreeEnvironmentStringsA': 1, 'MultiByteToWideChar': 6,
    'FreeEnvironmentStringsW': 1, 'GetEnvironmentStrings': 0,
    'GetEnvironmentStringsW': 0, 'WideCharToMultiByte': 8, 'HeapCreate': 3,
    'VirtualFree': 3, 'WriteFile': 5, 'UnhandledExceptionFilter': 1,
    'RtlUnwind': 4, 'LCMapStringA': 6, 'SetFilePointer': 4,
    'GetStringTypeA': 5, 'GetStringTypeW': 4, 'GetLocaleInfoA': 4,
    'SetStdHandle': 2, 'FlushFileBuffers': 1, 'GetLocaleInfoW': 4,
    'PostMessageA': 4, 'LoadStringA': 4, 'DefWindowProcA': 4,
    'UnregisterClassA': 2, 'CreateWindowExA': 12, 'RegisterClassA': 1,
    'wsprintfA': 0, 'DestroyWindow': 1, 'EnumWindows': 2,
    'GetWindowThreadProcessId': 2, 'GetActiveWindow': 0,
    'waveOutGetNumDevs': 0, 'mmioWrite': 3, 'waveOutClose': 1,
    'waveOutOpen': 6, 'timeGetTime': 0, 'waveOutGetDevCapsA': 3,
    'mmioSeek': 3, 'mmioClose': 2, 'mmioAscend': 3, 'mmioCreateChunk': 3,
    'mmioOpenA': 3, 'waveOutPrepareHeader': 3, 'mmioGetInfo': 3,
    'waveOutUnprepareHeader': 3, 'waveOutReset': 1, 'waveOutRestart': 1,
    'waveOutWrite': 3, 'waveOutPause': 1, 'mmioDescend': 4, 'mmioRead': 3,
    'CoUninitialize': 0, 'CoFreeUnusedLibraries': 0, 'CoInitialize': 1,
    'CoCreateInstance': 5,
}


class QMixer:
    def __init__(self, dll=None):
        dll = dll or default_dll()
        if not os.path.exists(dll):
            raise SystemExit('%s not found -- the QMixer oracle needs the '
                             'extracted game (convert_all.py --src, or '
                             'oldgamefiles/extracted in a developer checkout)'
                             % dll)
        self.pe = pefile.PE(dll)
        self.base = self.pe.OPTIONAL_HEADER.ImageBase
        size = (self.pe.OPTIONAL_HEADER.SizeOfImage + PAGE - 1) & ~(PAGE - 1)
        self.image_end = self.base + size
        uc = self.uc = Uc(UC_ARCH_X86, UC_MODE_32)
        uc.mem_map(self.base, size, UC_PROT_ALL)
        uc.mem_write(self.base, self.pe.get_memory_mapped_image())
        uc.mem_map(HEAP, HEAP_SIZE, UC_PROT_ALL)
        uc.mem_map(STACK, STACK_SIZE, UC_PROT_ALL)
        uc.mem_map(STUBS, 0x10000, UC_PROT_ALL)
        uc.mem_map(RET_SENTINEL, PAGE, UC_PROT_ALL)
        self._heap_top = HEAP
        self.imports = {}          # stub address -> (dll, name)
        self.iat = {}              # name -> IAT slot
        slot = STUBS
        for e in self.pe.DIRECTORY_ENTRY_IMPORT:
            for imp in e.imports:
                name = imp.name.decode() if imp.name else 'ord%d' % imp.ordinal
                self.imports[slot] = (e.dll.decode(), name)
                self.iat[name] = imp.address
                self.write(imp.address, 4, slot)
                uc.mem_write(slot, b'\xc3')        # a `ret` nobody executes
                slot += 16
        self._next_stub = slot
        self.callback_args = {}
        self.exports = {}
        for s in self.pe.DIRECTORY_ENTRY_EXPORT.symbols:
            if s.name:
                self.exports[s.name.decode()] = self.base + s.address
        uc.reg_write(UC_X86_REG_FPCW, FPCW_DEFAULT)
        self.log = []              # (name, args) of every import called
        self.handlers = {}
        self._tls = {}
        self.clock_ms = 1000.0   # timeGetTime; pump() advances it
        self._play_end = 0.0
        self._queue = []
        self.wave_blocks = []      # PCM the mixer wrote to waveOut, in order
        self.wave_open = None
        self.trace_imports = False
        self._install_default_handlers()

    def register_callback(self, name, nargs, fn):
        """An address QMixer may call back into (stdcall, `nargs` dwords),
        answered by `fn(qmixer, args)` -- the engine's stream reader, here."""
        addr = self._next_stub
        self._next_stub += 16
        self.uc.mem_write(addr, b'\xc3')
        self.imports[addr] = ('callback', name)
        self.callback_args[name] = nargs
        self.handlers[name] = fn
        return addr

    # --- memory ---------------------------------------------------------------

    def alloc(self, size, align=16):
        addr = (self._heap_top + align - 1) & ~(align - 1)
        if addr + size > HEAP + HEAP_SIZE:
            raise QMixerError('heap exhausted')
        self._heap_top = addr + size
        self.uc.mem_write(addr, b'\0' * size)
        return addr

    def read(self, addr, width=4, signed=False):
        return int.from_bytes(bytes(self.uc.mem_read(addr, width)), 'little',
                              signed=signed)

    def write(self, addr, width, value):
        self.uc.mem_write(addr, (value & ((1 << (8 * width)) - 1))
                          .to_bytes(width, 'little'))

    def readf(self, addr):
        return as_f32(self.read(addr))

    def cstr(self, s):
        b = s.encode() + b'\0'
        a = self.alloc(len(b))
        self.uc.mem_write(a, b)
        return a

    # --- the Win32 stubs ------------------------------------------------------

    def _install_default_handlers(self):
        h = self.handlers
        ret = lambda v: (lambda q, a: v)
        for n in ('GetLastError', 'SetLastError', 'Sleep', 'CloseHandle',
                  'InitializeCriticalSection', 'DeleteCriticalSection',
                  'EnterCriticalSection', 'LeaveCriticalSection',
                  'OutputDebugStringA', 'SetHandleCount', 'HeapFree',
                  'VirtualFree', 'FreeEnvironmentStringsA',
                  'FreeEnvironmentStringsW', 'SetThreadPriority', 'PulseEvent',
                  'SetEvent', 'ReleaseMutex', 'DestroyWindow',
                  'UnregisterClassA', 'CoUninitialize', 'CoFreeUnusedLibraries',
                  'CoInitialize', 'waveOutUnprepareHeader', 'waveOutReset',
                  'waveOutRestart', 'waveOutPause', 'waveOutClose',
                  'PostMessageA', 'DefWindowProcA', 'ResumeThread',
                  'InterlockedIncrement', 'InterlockedDecrement',
                  'SetStdHandle', 'FlushFileBuffers', 'UnmapViewOfFile',
                  'TlsFree', 'HeapDestroy', 'GetLogicalDrives'):
            h[n] = ret(0)
        h['InterlockedIncrement'] = self._interlocked(+1)
        h['InterlockedDecrement'] = self._interlocked(-1)
        h['GetVersion'] = ret(0x0a280105)        # Windows 2000-ish, 0x80000000 clear
        h['GetCurrentProcess'] = ret(0xffffffff)
        h['GetCurrentProcessId'] = ret(0x1234)
        h['GetCurrentThreadId'] = ret(0x5678)
        h['GetACP'] = ret(1252)
        h['GetOEMCP'] = ret(437)
        h['GetCPInfo'] = self._getcpinfo
        h['GetModuleHandleA'] = ret(self.base)
        h['GetModuleFileNameA'] = self._modname
        h['GetCommandLineA'] = lambda q, a: q.cstr('pop3.exe')
        h['GetEnvironmentStrings'] = lambda q, a: q.cstr('A=B\0')
        h['GetEnvironmentStringsW'] = ret(0)
        h['GetStartupInfoA'] = self._startupinfo
        h['GetStdHandle'] = ret(0xffffffff)
        h['GetFileType'] = ret(0)
        h['HeapCreate'] = ret(0x00ab0000)
        h['HeapAlloc'] = lambda q, a: q.alloc(max(a[2], 1))
        h['HeapReAlloc'] = self._realloc
        h['VirtualAlloc'] = lambda q, a: q.alloc(max(a[1], 1), PAGE)
        h['TlsAlloc'] = ret(1)
        h['TlsSetValue'] = self._tlsset
        h['TlsGetValue'] = lambda q, a: q._tls.get(a[0], 0)
        h['CreateEventA'] = ret(0x100)
        h['CreateMutexA'] = ret(0x101)
        h['WaitForSingleObject'] = ret(0)
        h['CreateThread'] = ret(0x102)       # never run: NOTHREAD is set
        h['timeGetTime'] = self._time
        h['QueryPerformanceCounter'] = self._qpc
        h['GetPrivateProfileIntA'] = lambda q, a: a[2]       # the default
        h['GetPrivateProfileStringA'] = self._profile_string
        h['GetProcAddress'] = ret(0)
        h['LoadLibraryA'] = ret(0)
        h['RegisterClassA'] = ret(0xc001)
        h['CreateWindowExA'] = ret(0x200)
        h['EnumWindows'] = ret(1)
        h['GetActiveWindow'] = ret(0x200)
        h['GetWindowThreadProcessId'] = ret(0x5678)
        h['LoadStringA'] = ret(0)
        h['wsprintfA'] = self._wsprintf
        h['CoCreateInstance'] = ret(0x80004005)   # no DirectSound: waveOut
        h['waveOutGetNumDevs'] = ret(1)
        h['waveOutGetDevCapsA'] = self._wavecaps
        h['waveOutOpen'] = self._waveopen
        h['waveOutPrepareHeader'] = self._prepare
        h['waveOutWrite'] = self._wavewrite
        h['MultiByteToWideChar'] = ret(0)
        h['WideCharToMultiByte'] = ret(0)
        h['LCMapStringA'] = ret(0)
        h['LCMapStringW'] = ret(0)
        h['GetStringTypeA'] = ret(0)
        h['GetStringTypeW'] = ret(0)
        h['IsBadReadPtr'] = ret(0)
        h['IsBadWritePtr'] = ret(0)
        h['lstrcpyA'] = self._strcpy
        h['lstrcatA'] = self._strcat
        h['GetFullPathNameA'] = self._fullpath
        h['OpenFile'] = ret(0xffffffff)          # HFILE_ERROR: no .ini, no files
        h['CreateFileA'] = ret(0xffffffff)
        h['FindResourceA'] = ret(0)
        h['GetLocaleInfoA'] = ret(0)
        h['GetLocaleInfoW'] = ret(0)

    def getstr(self, addr, limit=1024):
        out = bytearray()
        while addr and len(out) < limit:
            c = self.read(addr + len(out), 1)
            if c == 0:
                break
            out.append(c)
        return bytes(out)

    def _strcpy(self, q, a):
        q.uc.mem_write(a[0], q.getstr(a[1]) + b'\0')
        return a[0]

    def _strcat(self, q, a):
        s = q.getstr(a[0]) + q.getstr(a[1]) + b'\0'
        q.uc.mem_write(a[0], s)
        return a[0]

    def _fullpath(self, q, a):
        s = b'C:\\POP3\\' + q.getstr(a[0])
        q.uc.mem_write(a[2], s[:a[1] - 1] + b'\0')
        if a[3]:
            q.write(a[3], 4, 0)
        return len(s)

    def _interlocked(self, d):
        def f(q, a):
            v = (q.read(a[0]) + d) & 0xffffffff
            q.write(a[0], 4, v)
            return v
        return f

    def _getcpinfo(self, q, a):
        q.write(a[1], 4, 1)            # MaxCharSize
        return 1

    def _modname(self, q, a):
        b = b'C:\\POP3\\QMIXER.DLL\0'
        q.uc.mem_write(a[1], b[:a[2]])
        return len(b) - 1

    def _startupinfo(self, q, a):
        q.uc.mem_write(a[0], b'\0' * 0x44)
        q.write(a[0], 4, 0x44)
        return 0

    def _realloc(self, q, a):
        new = q.alloc(max(a[3], 1))
        if a[2]:
            q.uc.mem_write(new, bytes(q.uc.mem_read(a[2], a[3])))
        return new

    def _tlsset(self, q, a):
        q._tls[a[0]] = a[1]
        return 1

    def _time(self, q, a):
        return int(self.clock_ms) & 0xffffffff

    def _qpc(self, q, a):
        q.write(a[0], 8, int(self.clock_ms * 1000))
        return 1

    def _profile_string(self, q, a):
        default, buf, size = a[2], a[3], a[4]
        s = b''
        if default:
            while len(s) < 256:
                c = q.read(default + len(s), 1)
                if c == 0:
                    break
                s += bytes([c])
        s = s[:max(size - 1, 0)] + b'\0'
        q.uc.mem_write(buf, s)
        return len(s) - 1

    def _wsprintf(self, q, a):
        if a and a[0]:
            q.uc.mem_write(a[0], b'\0')
        return 0

    def _wavecaps(self, q, a):
        caps = bytearray(0x34)
        struct.pack_into('<HHI', caps, 0, 1, 1, 0x400)
        struct.pack_into('<I', caps, 0x28, 0xfff)     # every WAVE_FORMAT_*
        struct.pack_into('<H', caps, 0x2c, 2)        # stereo
        struct.pack_into('<I', caps, 0x30, 0x0c)     # volume, L/R volume
        q.uc.mem_write(a[1], bytes(caps[:a[2]]))
        return 0

    def _waveopen(self, q, a):
        fmt = bytes(q.uc.mem_read(a[2], 16))
        tag, ch, rate, avg, align, bits = struct.unpack('<HHIIHH', fmt)
        q.wave_open = dict(channels=ch, rate=rate, bits=bits,
                           callback=a[3], flags=a[5])
        if a[0]:
            q.write(a[0], 4, 0x300)
        return 0

    def _prepare(self, q, a):
        flags = q.read(a[1] + 0x10)
        q.write(a[1] + 0x10, 4, flags | 2)            # WHDR_PREPARED
        return 0

    def _wavewrite(self, q, a):
        # The block is captured now and PLAYED in real time: it is only
        # marked WHDR_DONE once the clock passes its end, so the mixer cannot
        # render the whole sound ahead in one pump (a fake device that
        # finishes every block at once would freeze a parameter change made
        # mid-sound out of the output entirely).
        hdr = a[1]
        data, length = q.read(hdr), q.read(hdr + 4)
        q.wave_blocks.append(bytes(q.uc.mem_read(data, length)))
        flags = q.read(hdr + 0x10)
        q.write(hdr + 0x10, 4, (flags | 0x10) & ~1)   # INQUEUE, not DONE
        fmt = q.wave_open or {'rate': 22050, 'channels': 2, 'bits': 16}
        ms = 1000.0 * length / (fmt['rate'] * fmt['channels'] * fmt['bits'] // 8)
        start = max(q.clock_ms, q._play_end)
        q._play_end = start + ms
        q._queue.append((hdr, q._play_end))
        return 0

    def _retire(self):
        keep = []
        for hdr, end in self._queue:
            if end <= self.clock_ms:
                flags = self.read(hdr + 0x10)
                self.write(hdr + 0x10, 4, (flags | 1) & ~0x10)
            else:
                keep.append((hdr, end))
        self._queue = keep

    # --- running ----------------------------------------------------------------

    def call(self, fn, *args, ecx=None, max_insns=50_000_000):
        """Call `fn` (stdcall or cdecl: the callee's own `ret n` is honoured)
        with 32-bit args; returns (eax, st0 as float)."""
        esp = STACK + STACK_SIZE - 0x1000
        for v in reversed(args):
            esp -= 4
            self.write(esp, 4, v)
        esp -= 4
        self.write(esp, 4, RET_SENTINEL)
        self.uc.reg_write(UC_X86_REG_ESP, esp)
        if ecx is not None:
            self.uc.reg_write(UC_X86_REG_ECX, ecx)
        self._run(fn, max_insns)
        eax = self.uc.reg_read(UC_X86_REG_EAX)
        return eax

    def st0(self):
        """The x87 top of stack after a float-returning call."""
        v = self.uc.reg_read(UC_X86_REG_FP0)
        # unicorn returns (mantissa, exponent) for an 80-bit register
        mant, exp = v
        if mant == 0 and (exp & 0x7fff) == 0:
            return 0.0
        sign = -1.0 if exp & 0x8000 else 1.0
        return sign * mant * 2.0 ** ((exp & 0x7fff) - 16383 - 63)

    def _run(self, start, max_insns):
        err = []

        def on_code(uc, addr, size, _):
            if addr not in self.imports:
                return
            dll, name = self.imports[addr]
            esp = uc.reg_read(UC_X86_REG_ESP)
            ret = self.read(esp)
            n = self.callback_args.get(name, ARGS.get(name))
            if n is None or name not in self.handlers:
                err.append('unstubbed import %s!%s' % (dll, name))
                uc.emu_stop()
                return
            argv = [self.read(esp + 4 * (i + 1)) for i in range(max(n, 4))]
            if self.trace_imports:
                print('  import %s%s' % (name, tuple(hex(x) for x in argv[:n])))
            self.log.append((name, argv[:n]))
            v = self.handlers[name](self, argv)
            uc.reg_write(UC_X86_REG_EAX, (v or 0) & 0xffffffff)
            uc.reg_write(UC_X86_REG_ESP, esp + 4 + 4 * n)
            uc.reg_write(UC_X86_REG_EIP, ret)

        def on_unmapped(uc, access, addr, size, value, _):
            err.append('touched unmapped memory at 0x%08x (eip 0x%08x)'
                       % (addr, uc.reg_read(UC_X86_REG_EIP)))
            return False

        h1 = self.uc.hook_add(UC_HOOK_CODE, on_code, begin=STUBS,
                              end=STUBS + 0x10000)
        h2 = self.uc.hook_add(UC_HOOK_MEM_UNMAPPED, on_unmapped)
        try:
            self.uc.emu_start(start, RET_SENTINEL, count=max_insns)
        except UcError as e:
            if not err:
                err.append('%s at eip 0x%08x' % (e, self.uc.reg_read(UC_X86_REG_EIP)))
        finally:
            self.uc.hook_del(h1)
            self.uc.hook_del(h2)
        if err:
            raise QMixerError(err[0])
        if self.uc.reg_read(UC_X86_REG_EIP) != RET_SENTINEL:
            raise QMixerError('stopped at 0x%08x (instruction cap?)'
                              % self.uc.reg_read(UC_X86_REG_EIP))

    # --- boot -------------------------------------------------------------------

    def dllmain(self):
        entry = self.base + self.pe.OPTIONAL_HEADER.AddressOfEntryPoint
        r = self.call(entry, self.base, 1, 0)       # DLL_PROCESS_ATTACH
        if r == 0:
            raise QMixerError('DllMain refused to attach')
        return r


    def api(self, name, *args):
        r = self.call(self.exports[name], *args)
        return r

    def session(self, output=1, flags=0x10 | 0x2, channels=15, math=0, latency=100):
        """Boot QMixer the way D3DPopTB's driver does (0x0056f440): the same
        QMIXCONFIG except NOTHREAD (0x2), so the mixer runs when pumped
        instead of on a thread; then Activate, OpenChannel(15, OPENCOUNT),
        and the all-channel distance mapping {1, 200, 1} (0x0056f52f)."""
        self.dllmain()
        cfg = self.alloc(0x40)
        self.write(cfg + 0x00, 4, 0x40)
        self.write(cfg + 0x04, 4, flags)
        self.write(cfg + 0x08, 4, 22050)
        self.write(cfg + 0x14, 4, channels)
        self.write(cfg + 0x18, 4, output)
        self.write(cfg + 0x1c, 4, latency)
        self.write(cfg + 0x20, 4, math)
        h = self.api('QSWaveMixInitEx', cfg)
        if h == 0:
            raise QMixerError('QSWaveMixInitEx failed')
        self.h = h
        if self.api('QSWaveMixActivate', h, 1):
            raise QMixerError('QSWaveMixActivate failed')
        if self.api('QSWaveMixOpenChannel', h, channels, 2):
            raise QMixerError('QSWaveMixOpenChannel failed')
        dist = self.alloc(0x10)
        self.write(dist, 4, 0x10)
        self.write(dist + 4, 4, f32(1.0))
        self.write(dist + 8, 4, f32(200.0))
        self.write(dist + 12, 4, f32(1.0))
        if self.api('QSWaveMixSetDistanceMapping', h, 0, 1, dist):
            raise QMixerError('QSWaveMixSetDistanceMapping failed')
        self.api('QSWaveMixSetOptions', h, 0, 0)
        return self

    def open_wave(self, pcm, rate=22050, channels=1, bits=16):
        """QSWaveMixOpenWaveEx from memory, exactly as 0x0056f720 builds it:
        params {format*, data*, size, 0, 0}, flags 8."""
        fmt = self.alloc(0x14)
        block = channels * bits // 8
        self.uc.mem_write(fmt, struct.pack('<HHIIHHH', 1, channels, rate,
                                           rate * block, block, bits, 0))
        data = self.alloc(len(pcm))
        self.uc.mem_write(data, pcm)
        params = self.alloc(0x14)
        self.write(params, 4, fmt)
        self.write(params + 4, 4, data)
        self.write(params + 8, 4, len(pcm))
        w = self.api('QSWaveMixOpenWaveEx', self.h, params, 8)
        if w == 0:
            raise QMixerError('QSWaveMixOpenWaveEx failed')
        return w

    def play(self, ch, wave, chan_flags=0x2030000, loops=0):
        """ConfigureChannel the way 0x0056f8ba does for an effect, then
        PlayEx with a QMIXPLAYPARAMS like 0x0056f7f7's (no callback)."""
        self.api('QSWaveMixConfigureChannel', self.h, ch, chan_flags, 0, 0)
        pp = self.alloc(0x28)
        self.write(pp, 4, 0x28)
        self.write(pp + 4, 4, wave)
        r = self.api('QSWaveMixPlayEx', self.h, ch, 0x20, wave, loops, pp)
        if r:
            raise QMixerError('QSWaveMixPlayEx -> %d' % r)

    def set_volume(self, ch, vol):
        return self.api('QSWaveMixSetVolume', self.h, ch, 0, vol)

    def set_position(self, ch, az, rng, el=0):
        """The INTEGER polar position the game sends (0x0056fbd4):
        {azimuth degrees, range 0..32767 of the room, elevation}."""
        p = self.alloc(12)
        self.uc.mem_write(p, struct.pack('<iii', az, rng, el))
        return self.api('QSWaveMixSetPosition', self.h, ch, 0, p)

    def set_source_position(self, ch, x, y, z, flags=0):
        """The CARTESIAN position an orbiting voice sends (0x0056fb9a,
        QSWaveMixSetSourcePosition(h, ch, 0, &QSVECTOR)): three floats,
        relative to the listener (FUN_0048a810, docs/formats/sdt-audio.md
        "The orbiting voice")."""
        p = self.alloc(12)
        self.uc.mem_write(p, struct.pack('<fff', x, y, z))
        return self.api('QSWaveMixSetSourcePosition', self.h, ch, flags, p)

    def pump(self, n=1, ms=10.0):
        """QSWaveMixPump n times, the clock advancing `ms` before each."""
        for _ in range(n):
            self.clock_ms += ms
            self._retire()
            self.api('QSWaveMixPump')

    def samples(self):
        """How many output frames have been mixed so far."""
        fmt = self.wave_open or {}
        frame = fmt.get('channels', 2) * fmt.get('bits', 16) // 8
        return sum(len(b) for b in self.wave_blocks) // frame

    def output_from(self, start):
        """(left, right) int16 lists of the frames mixed after `start`."""
        fmt = self.wave_open or {}
        frame = fmt.get('channels', 2) * fmt.get('bits', 16) // 8
        out, pos = [], 0
        for b in self.wave_blocks:
            n = len(b) // frame
            if pos + n > start:
                out.append(b[max(start - pos, 0) * frame:])
            pos += n
        raw = b''.join(out)
        n = len(raw) // 2
        s = struct.unpack('<%dh' % n, raw[:2 * n])
        if fmt.get('channels') == 2:
            return list(s[0::2]), list(s[1::2])
        return list(s), list(s)

    def output(self):
        """Everything mixed so far, as (left, right) lists of int16."""
        raw = b''.join(self.wave_blocks)
        fmt = self.wave_open or {}
        if fmt.get('bits') != 16:
            raise QMixerError('unexpected output format %s' % fmt)
        n = len(raw) // 2
        s = struct.unpack('<%dh' % n, raw[:2 * n])
        if fmt.get('channels') == 2:
            return list(s[0::2]), list(s[1::2])
        return list(s), list(s)


DC = 8000          # the probes' constant input sample: gain = output / DC


def _steady(xs):
    # Two mixing paths summed in fixed point can alternate by one LSB.
    return bool(xs) and max(xs) - min(xs) <= 1


def _mean(xs):
    return round(sum(xs) / len(xs), 2)


class EffectProbe:
    """One effect channel playing a constant (DC) mono sample, configured as
    D3DPopTB configures every effect channel (0x2030000: 3D, software or
    DirectSound voice -- software here, as on any machine without hardware
    3D voices). `gains(vol, az, rng)` sets the channel the way the driver
    does (QSWaveMixSetVolume, QSWaveMixSetPosition) and returns the steady
    per-ear gain QMixer mixes it at, (left, right), as output / input."""

    def __init__(self, seconds=45):
        self.q = q = QMixer()
        q.session()
        n = 22050 * seconds
        w = q.open_wave(struct.pack('<%dh' % n, *([DC] * n)))
        q.set_volume(0, 32767)
        q.set_position(0, 0, 0, 0)
        q.play(0, w)
        q.pump(20)
        self.used_ms = 200.0
        self.budget_ms = seconds * 1000.0 - 1000.0

    def gains(self, vol, az, rng, settle=15, meas=4):
        q = self.q
        self.used_ms += 10.0 * (settle + meas)
        if self.used_ms > self.budget_ms:
            raise QMixerError('probe sample exhausted: make a new probe')
        q.set_volume(0, vol)
        q.set_position(0, az, rng, 0)
        q.pump(settle)
        a = q.samples()
        q.pump(meas)
        L, R = q.output_from(a)
        if not _steady(L) or not _steady(R):
            raise QMixerError('not steady after %d pumps (vol %d az %d rng %d)'
                              % (settle, vol, az, rng))
        return _mean(L) / DC, _mean(R) / DC


    def gains_xyz(self, vol, x, y, z, settle=15, meas=4):
        """As `gains`, for a cartesian source position (the orbit's path)."""
        q = self.q
        self.used_ms += 10.0 * (settle + meas)
        if self.used_ms > self.budget_ms:
            raise QMixerError('probe sample exhausted: make a new probe')
        q.set_volume(0, vol)
        if q.set_source_position(0, x, y, z):
            raise QMixerError('QSWaveMixSetSourcePosition refused (%g, %g, %g)' % (x, y, z))
        q.pump(settle)
        a = q.samples()
        q.pump(meas)
        L, R = q.output_from(a)
        if not _steady(L) or not _steady(R):
            raise QMixerError('not steady after %d pumps (xyz %g %g %g)' % (settle, x, y, z))
        return _mean(L) / DC, _mean(R) / DC


class MusicProbe:
    """The score's path: a STREAM (QSWaveMixOpenWaveEx flags 0x11, fed by a
    callback the way 0x0056f906 feeds it from the engine's stream graph) on a
    2D software channel (0x1010000), stereo, here a constant (DC, DC/2)."""

    def __init__(self):
        self.q = q = QMixer()
        q.session()
        frame = struct.pack('<hh', DC, DC // 2)

        def feed(q, a):
            q.uc.mem_write(a[0], (frame * (a[1] // 4 + 1))[:a[1]])
            return 1
        cb = q.register_callback('stream_cb', 3, feed)
        fmt = q.alloc(0x14)
        q.uc.mem_write(fmt, struct.pack('<HHIIHHH', 1, 2, 22050, 22050 * 4, 4, 16, 0))
        q.api('QSWaveMixConfigureChannel', q.h, 0, 0x1010000, 0, 0)
        params = q.alloc(0x14)
        for off, v in ((0, fmt), (4, 0x3c00), (8, cb), (12, 0x1234), (16, 0)):
            q.write(params + off, 4, v)
        w = q.api('QSWaveMixOpenWaveEx', q.h, params, 0x11)
        if not w:
            raise QMixerError('stream open failed')
        q.api('QSWaveMixEnableChannel', q.h, 0, 8)
        q.set_volume(0, 32767)
        if q.api('QSWaveMixPlayEx', q.h, 0, 0x20, w, 0, 0):
            raise QMixerError('stream play failed')
        q.pump(20)

    def gains(self, vol, settle=15, meas=4):
        q = self.q
        q.set_volume(0, vol)
        q.pump(settle)
        a = q.samples()
        q.pump(meas)
        L, R = q.output_from(a)
        if not _steady(L) or not _steady(R):
            raise QMixerError('stream not steady at vol %d' % vol)
        return _mean(L) / DC, _mean(R) / (DC // 2)


def self_test():
    fails = 0

    def check(cond, what):
        nonlocal fails
        print(('ok    ' if cond else 'FAIL  ') + what)
        if not cond:
            fails += 1

    p = EffectProbe(seconds=8)
    check(p.q.wave_open == {'channels': 2, 'rate': 22050, 'bits': 16,
                            'callback': 0, 'flags': 0},
          'QMixer opened a 22050 Hz 16-bit stereo waveOut device: %s' % p.q.wave_open)
    check(p.q.read(p.q.h + 0x11c) == 0x1802e400,
          'the MMX math module was chosen (CPUID bit 23), as on any real CPU')
    full = p.gains(32767, 0, 0)
    half = p.gains(16384, 0, 0)
    check(full[0] > 0.5 and abs(half[0] / full[0] - 0.5) < 0.002,
          'volume is a linear amplitude: 16384 mixes at half of 32767 (%.4f / %.4f)'
          % (half[0], full[0]))
    check(p.gains(0, 0, 0) == (0.0, 0.0), 'volume 0 mixes silence')
    far = p.gains(32767, 0, 3277)
    check(abs(far[0] / full[0] - 0.1) < 0.002,
          'range 3277 of 32767 x room 100 = 10 units, past min 1: 1/10 (%.4f)'
          % (far[0] / full[0]))
    side = p.gains(32767, 60, 0)
    check(side[0] < side[1], 'positive azimuth is to the RIGHT (az 60: L %.3f < R %.3f)' % side)
    m = MusicProbe()
    mg = m.gains(32767)
    check(abs(mg[0] - 1.0) < 0.001 and abs(mg[1] - 1.0) < 0.001,
          'a stereo stream on a 2D channel passes straight through (%.4f, %.4f)' % mg)
    print('%s: %d failure(s)' % ('QMIXER SELF-TEST', fails))
    return fails == 0


if __name__ == '__main__':
    sys.exit(0 if self_test() else 1)
