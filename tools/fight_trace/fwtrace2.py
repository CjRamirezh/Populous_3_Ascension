import os
"""Trace a fight_whole scenario in the exe: hook addresses, print regs/fields.
usage: python3 fwtrace.py NAME T0 T1 ADDR[,ADDR...] [expr]
Prints at each hooked address during turns T0..T1 (1-based): turn, addr,
eax..edi and which person (index) ESI is.
"""
import sys, os
W = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))) + '/'
sys.path.insert(0, W + '/tools')
os.chdir(W)
import oracle_cases as OC
import exe_game as E
from unicorn.x86_const import *

name, t0, t1 = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
addrs = [int(a, 16) for a in sys.argv[4].split(',')]
extra = sys.argv[5] if len(sys.argv) > 5 else ''

g = E.Game()
OC._fw_stage(g)
scen = [s for s in OC.FW_SCENARIOS if s[0] == name][0]
_, kind, seed, specs, duel, turns = scen
o = g.o
o.write(E.RNG, 4, seed)
g.last, g.lin = seed, None
pos = g.halloc(16)
ppl = []
for (sub, owner, x, y) in specs:
    o.write(pos, 2, x); o.write(pos + 2, 2, y); o.write(pos + 4, 2, 0)
    ppl.append(g.call(0x4ed8a0, 1, sub, owner, pos))
if duel is not None:
    g.call(0x51e150, ppl[duel[0]], ppl[duel[1]], 0)
    g.call(0x4ecac0)
uc = g.uc
state = {'t': 0}
R = dict(eax=UC_X86_REG_EAX, ebx=UC_X86_REG_EBX, ecx=UC_X86_REG_ECX, edx=UC_X86_REG_EDX,
         esi=UC_X86_REG_ESI, edi=UC_X86_REG_EDI, ebp=UC_X86_REG_EBP, esp=UC_X86_REG_ESP)


def who(v):
    return ppl.index(v) if v in ppl else None


def rd(a, n=2, s=False):
    return o.read(a, n, s)


def hook(uc_, addr, size, ud):
    if not (t0 <= state['t'] <= t1):
        return
    r = {k: uc_.reg_read(v) for k, v in R.items()}
    line = 't%d %x ' % (state['t'], addr) + ' '.join('%s=%x' % (k, r[k]) for k in ('eax', 'ebx', 'ecx', 'edx', 'esi', 'edi'))
    line += ' esi=p%s edi=p%s' % (who(r['esi']), who(r['edi']))
    if extra:
        env = dict(r); env.update(rd=rd, ppl=ppl, who=who)
        try:
            line += ' | ' + str(eval(extra, env))
        except Exception as e:
            line += ' | err %s' % e
    print(line)


WATCH = os.environ.get("WATCH")
if WATCH:
    wi, woff, wn = [int(v, 0) for v in WATCH.split(",")]
    def wh(uc_, access, address, size, value, ud):
        if t0 <= state["t"] <= t1:
            print("t%d W pc=%x addr+%x size %d val %x old %x" % (state["t"], uc_.reg_read(UC_X86_REG_EIP), address - ppl[wi], size, value, rd(address, size)))
    uc.hook_add(16 << 0 if False else E.UC_HOOK_MEM_WRITE, wh, begin=ppl[wi] + woff, end=ppl[wi] + woff + wn - 1)
for a in addrs:
    uc.hook_add(E.UC_HOOK_CODE if hasattr(E, 'UC_HOOK_CODE') else 4, hook, begin=a, end=a)
for t in range(1, t1 + 1):
    state['t'] = t
    for f in OC.FW_TURN_BODY:
        g.cur = 0
        g.call(f)
    if t >= t0:
        print('t%d end: ' % t + ' '.join('p%d(%d,%d st%d sub%d 70=%d)' % (
            k, rd(P + 0x3d), rd(P + 0x3f), rd(P + 0x2c, 1), rd(P + 0x2d, 1), rd(P + 0x70)) for k, P in enumerate(ppl)))
