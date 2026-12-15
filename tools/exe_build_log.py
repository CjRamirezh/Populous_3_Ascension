#!/usr/bin/env python3
"""The original game's build log: run a level whole in Unicorn (exe_game.py)
and print every building and plan of every tribe as it appears, changes state
or goes, the specialists' counts, and the computer players' task-slot types
(an ATTACK is type 0x14). docs/engine/decodes/ai_build_order.md.

    python3 tools/exe_build_log.py LEVEL TURNS [SEED] [--trace]

--trace adds Godot's --plan-trace breakdown for every plan of player 2: per
turn, the crew size and each crew member's (plan state, job +0x2d, step
+0xa8) tallied into a histogram printed when the plan goes (PLAN_TRACE_END,
the same keys Construction._trace_turn writes), every change of the plan's
wood +0x96 (PLAN_TRACE_WOOD) and the person state +0x2c of each crew member
(keys "ps<state>").

SEED replaces the level-start seed in the game RNG right after FUN_0042bfa0
stores it (0x42bfba), as Godot's --person-seed does. Cells are world >> 9 (the
file frame, not ours). Only player 2's task slots are printed.
"""
import os
import sys
import time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import exe_game as E
from unicorn import UC_HOOK_CODE
argv=[a for a in sys.argv[1:] if not a.startswith('--')]
TRACE='--trace' in sys.argv
level=int(argv[0]); turns=int(argv[1]); seed=int(argv[2],0) if len(argv)>2 else None
g=E.Game(); r=g.o.read
if seed is not None:
    def sh(uc,a,sz,_):
        g.o.write(E.RNG,4,seed); g.last=seed
    g.uc.hook_add(UC_HOOK_CODE,sh,begin=0x42bfba,end=0x42bfba)
if TRACE:
    from unicorn.x86_const import UC_X86_REG_ESI
    def site(uc,a,sz,_):
        pl=uc.reg_read(UC_X86_REG_ESI)
        if r(pl+0x2f,1)!=2: return
        fl=[r(0x5a80c0+2*k,1) for k in range(7)]
        print('PLAN_TRACE_SITE turn=%d plan=%x subtype=%d crew=%d flags=%s p2e=%d'%(g.game_turn(),pl,r(pl+0x9e,1),r(pl+0x9a,1),fl,r(pl+0x2e,1)))
    # 0x4b8815: the site census is done (the seven {needed, job} pairs at
    # 0x5a80c0 filled, the all-clear loop run); esi is the plan.
    g.uc.hook_add(UC_HOOK_CODE,site,begin=0x4b8815,end=0x4b8815)
g.load(level)
seen={}
def cell(t): return (r(t+0x3d,2)>>9, r(t+0x3f,2)>>9)
def scan(T):
    cur=set()
    for t in g.things():
        ty=r(t+0x2a,1)
        if ty not in (2,9): continue
        own=r(t+0x2f,1)
        if own==255: continue
        cur.add(t)
        st=r(t+0x2c,1); sub=r(t+0x2b,1)
        if t not in seen:
            seen[t]=(ty,sub,own,st); print('%5d NEW  %s sub %2d own %d st %d cell %s'%(T,'BLDG' if ty==2 else 'PLAN',sub,own,st,cell(t)))
        elif seen[t][3]!=st or seen[t][1]!=sub:
            print('%5d ST   %s sub %2d own %d st %d->%d cell %s'%(T,'BLDG' if ty==2 else 'PLAN',sub,own,seen[t][3],st,cell(t))); seen[t]=(ty,sub,own,st)
    for t in list(seen):
        if t not in cur:
            ty,sub,own,st=seen.pop(t); print('%5d GONE %s sub %2d own %d'%(T,'BLDG' if ty==2 else 'PLAN',sub,own))
scan(0)
TR={}
JS={}
PS={}
PSH={}
def trace(T):
    idx={}
    for t in g.things(): idx[r(t+0x24,2)]=t
    live=set()
    for t in idx.values():
        if r(t+0x2a,1)!=9 or r(t+0x2f,1)!=2: continue
        live.add(t)
        st=r(t+0x2c,1); typ=r(t+0x9e,1); wood=r(t+0x96,2)
        if wood>=0x8000: wood-=0x10000
        tp=TR.setdefault(t,{'born':T,'typ':typ,'wood':0,'h':{},'cell':cell(t)})
        h=tp['h']
        slots=r(0x5a723c+76*typ,2)
        crew=[r(t+0x6a+2*k,2) for k in range(min(slots,20))]
        crew=[c for c in crew if c and c in idx]
        k='crew%d'%r(t+0x9a,1); h[k]=h.get(k,0)+1
        cs=set(crew); was=tp.setdefault('cs',set())
        for c in sorted(cs-was):
            m=idx[c]
            # was = his state the turn before; from = the state before that
            # one (a gathered man, was=14, came from 19 standing, 21 indoors,
            # 10 another command); cell = where he stands, pcell = the plan's.
            print('PLAN_TRACE_JOIN plan=%x subtype=%d age=%d crew=%d who=%x state=%d was=%s from=%s turn=%d cell=(%d,%d) pcell=(%d,%d)'%(t,typ,T-tp['born'],len(cs),m,r(m+0x2c,1),PS.get(m,'-'),PSH.get(m,(0,'-'))[1],T,cell(m)[0],cell(m)[1],cell(t)[0],cell(t)[1]))
        for c in sorted(was-cs):
            m=idx.get(c)
            print('PLAN_TRACE_LEAVE plan=%x subtype=%d age=%d crew=%d who=%s state=%s turn=%d'%(t,typ,T-tp['born'],len(cs),'%x'%m if m else 'dead',r(m+0x2c,1) if m else -1,T))
        tp['cs']=cs
        for c in crew:
            m=idx[c]
            k2='s%d:%d/%d'%(st,r(m+0x2d,1),r(m+0xa8,1)); h[k2]=h.get(k2,0)+1
            k3='ps%d'%r(m+0x2c,1); h[k3]=h.get(k3,0)+1
            js=(r(m+0x2d,1),r(m+0xa8,1))
            if (T-tp['born'])%32==0:
                print('PLAN_TRACE_POS plan=%x subtype=%d age=%d who=%x job=%d/%d px=%d py=%d spd=%d f=%x'%(t,typ,T-tp['born'],m,js[0],js[1],r(m+0x3d,2),r(m+0x3f,2),r(m+0x5f,2,True),r(m+0xc,4)))
            if JS.get(m)!=js:
                JS[m]=js
                if js[0] in (1,2,3,4,7,8,9):
                    pc=cell(t); mc=cell(m)
                    d=max(min((mc[0]-pc[0])%128,(pc[0]-mc[0])%128),min((mc[1]-pc[1])%128,(pc[1]-mc[1])%128))
                    # tgt = the cell of the thing +0x72 names (the tree or pile
                    # job 3 / job 7 works), me = his cell, carry = +0x78.
                    ti=r(m+0x72,2); tt=r(0x890390+4*ti) if ti else 0
                    tg='(%d,%d)'%cell(tt) if tt else '-'
                    print('PLAN_TRACE_J%d plan'%js[0]+'=%x subtype=%d age=%d who=%x step=%d dist=%d turn=%d me=(%d,%d) tgt=%s carry=%d'%(t,typ,T-tp['born'],m,js[1],d,T,mc[0],mc[1],tg,r(m+0x78,2)))
        if st==2 and (T-tp['born'])%16==0:
            cs=[idx[c] for c in crew]
            fr=sum(1 for m in cs if r(m+0x2c,1)==10 and r(m+0x2d,1)==2 and r(m+0xaa,1)==0)
            cnt={}
            for m in cs:
                j=r(m+0x2d,1) if r(m+0x2c,1)==10 else -r(m+0x2c,1)
                if j==2 and r(m+0xaa,1): j=0
                cnt[j]=cnt.get(j,0)+1
            print('PLAN_TRACE_ALLOC plan=%x subtype=%d age=%d crew=%d j7=%d free=%d counts=%s'%(t,typ,T-tp['born'],r(t+0x9a,1),cnt.get(7,0),fr,dict(sorted(cnt.items()))))
        if wood!=tp['wood']:
            print('PLAN_TRACE_WOOD turn=%d plan=%x subtype=%d age=%d state=%d wood=%d crew=%d'%(T,t,typ,T-tp['born'],st,wood,r(t+0x9a,1)))
            tp['wood']=wood
        if tp.get('st')!=st:
            print('PLAN_TRACE_STATE turn=%d plan=%x subtype=%d age=%d state=%d p2e=%d'%(T,t,typ,T-tp['born'],st,r(t+0x2e,1))); tp['st']=st
    PS.clear()
    hist={}
    for t in idx.values():
        if r(t+0x2a,1)==1 and r(t+0x2f,1)==2:
            PS[t]=r(t+0x2c,1)
            h0=PSH.get(t)
            if h0 is None: PSH[t]=(PS[t],'-')
            elif h0[0]!=PS[t]: PSH[t]=(PS[t],h0[0])
            if r(t+0x2b,1)==2:
                k='%d%s'%(PS[t],'b' if r(t+0x87,2)>=256 else '')
                hist[k]=hist.get(k,0)+1
    if T%50==0: print('PEOP_HIST turn=%d %s'%(T,dict(sorted(hist.items()))))
    for t in list(TR):
        if t not in live:
            tp=TR.pop(t)
            print('PLAN_TRACE_END turn=%d plan=%x subtype=%d age=%d cell=%s hist=%s'%(T,t,tp['typ'],T-tp['born'],tp['cell'],dict(sorted(tp['h'].items()))))
prevp={}
P2=0x89d1c8+2*3173
prevslots=None
t0=time.time()
for i in range(turns):
    g.turn(); T=g.game_turn()
    scan(T)
    pp={}
    for t in g.things():
        if r(t+0x2a,1)==1:
            k=(r(t+0x2b,1),r(t+0x2f,1)); pp[k]=pp.get(k,0)+1
    for k in sorted(set(pp)|set(prevp)):
        if k[0] in (3,4,5,6) and pp.get(k,0)!=prevp.get(k,0):
            print('%5d PEOP sub %d own %d %d->%d'%(T,k[0],k[1],prevp.get(k,0),pp.get(k,0)))
    prevp=pp
    slots=tuple((r(P2+0x74+0x52*k,1)&1, r(P2+0x85+0x52*k,1)) for k in range(10))
    sl=sorted(ty for u,ty in slots if u)
    if sl!=prevslots:
        if 0x14 in sl and (prevslots is None or 0x14 not in prevslots): print('%5d ATTACK task allocated'%T)
        print("%5d SLOTS %s"%(T,sl)); prevslots=sl
    if TRACE: trace(T)
    if T%1000==0:
        print('%5d TOTAL %s  (%ds)'%(T,sorted((k,v) for k,v in pp.items()),time.time()-t0), flush=True)
