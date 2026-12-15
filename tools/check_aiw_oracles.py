#!/usr/bin/env python3
"""Re-check the four AIW fixtures (gamedata/oracle/aiw_*.json; docs/engine/decodes/ai_worship_residue.md §11) against independent Python transcriptions, and
perturb each transcription to prove the fixture bites."""
import json, collections
import os
D = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'gamedata', 'oracle') + os.sep
L = lambda n: json.load(open(D + n + '.json'))['cases']


def census(things, state_gate=True, skip_vault=True):
    cnt = [[0] * 20 for _ in range(4)]
    alln = [[0] * 20 for _ in range(4)]
    tot = [0] * 4
    for sub, st, ow in things:
        if skip_vault and sub in (18, 19):
            continue
        if st == 2 or not state_gate:
            cnt[ow][sub] += 1
        alln[ow][sub] += 1
        tot[ow] += 1
    return [cnt, alln, tot]


def run(name, fn, pred):
    bad = sum(1 for c in L(name) if not pred(c, fn))
    return bad


c = L('aiw_building_census')
for label, kw in (('faithful', {}), ('no state gate', {'state_gate': False}), ('vault counted', {'skip_vault': False})):
    print('census', label, sum(1 for t in c if census(t[0], **kw) != t[1:]), '/', len(c))
# "count = everything but shells" (our current _buildings_of non-partial reading)
def ours(things):
    r = census(things)
    cnt = [[0] * 20 for _ in range(4)]
    for sub, st, ow in things:
        if sub in (18, 19):
            continue
        if st != 1:
            cnt[ow][sub] += 1
    return [cnt, r[1], r[2]]
print('census our-old-reading (not state 1)', sum(1 for t in c if ours(t[0]) != t[1:]), '/', len(c))

b = L('aiw_base_point')
def base(sub, x, y, before, gate=True, mask=0xfe):
    if gate and sub != 7:
        return before
    return ((x >> 8) & mask) | (((y >> 8) & mask) << 8)
for label, kw in (('faithful', {}), ('every subtype', {'gate': False}), ('no &0xfe', {'mask': 0xff})):
    print('base', label, sum(1 for s, o, x, y, bf, got in b if base(s, x, y, bf, **kw) != got), '/', len(b))

ph = L('aiw_thing_phase')
def phase(ctr, types, noadv=(10,), post=True):
    ctr = list(ctr); out = []
    for t in types:
        if not post and t not in noadv:
            ctr[t] = (ctr[t] + 1) & 0xff
        out.append(ctr[t])
        if post and t not in noadv:
            ctr[t] = (ctr[t] + 1) & 0xff
    return [out, ctr]
for label, kw in (('faithful', {}), ('type 10 advances', {'noadv': ()}), ('pre-increment', {'post': False})):
    print('phase', label, sum(1 for ctr, ty, got, after in ph if phase(ctr, ty, **kw) != [got, after]), '/', len(ph))

v = L('aiw_victory')
def vic(turn, local, n, rec, people, bit2='lose'):
    marks = [r[0] for r in rec]
    if (turn & 0xf) or turn <= 0x10:
        return 0, marks, 0, [], 0
    for p in range(4):
        if marks[p] and rec[p][1] and marks[p] < 0x60:
            marks[p] += 0x10
    me = local
    if marks[me]:
        return 0, marks, 0, [], 0
    if bit2 == 'suppress' and rec[me][3] & 2:
        return 0, marks, 0, [], 0
    if rec[me][2] == 0 or (bit2 == 'lose' and rec[me][3] & 2):
        kills = len(people) if rec[me][3] & 2 else 0
        marks[me] += 1
        return 2, marks, kills, [me], 0
    elim = []; stat = 0; alive = False
    for p in range(1, n):
        if marks[p] == 0:
            if rec[p][2] == 0:
                marks[p] = 1; elim.append(p); stat += 1
            else:
                alive = True
    if alive and not (rec[me][3] & 4):
        return 0, marks, 0, elim, stat
    return 1, marks, 0, elim, stat
for label in ('lose', 'suppress'):
    nb = 0
    for turn, local, n, rec, people, out, marks, kills, elim, stat in v:
        if list(vic(turn, local, n, rec, people, label)) != [out, marks, kills, elim, stat]:
            nb += 1
    print('victory bit2 =', label, nb, '/', len(v))
print('victory outcomes', collections.Counter(c[5] for c in v), 'cases with kills', sum(1 for c in v if c[7]))
print('forced lose with population', sum(1 for c in v if c[5] == 2 and c[3][c[1]][2] > 0))
