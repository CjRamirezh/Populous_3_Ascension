#!/usr/bin/env python3
"""Python re-code of the construction site's WOOD LIST — the region cache at
0x93a7a0 and every routine that touches it (FUN_00493540..FUN_00495520) —
checked against gamedata/oracle/wl_*.json (docs/engine/decodes/wood_list.md).
The reference a GDScript port is written from.

    python3 tools/wood_list_model.py [gamedata/oracle] [-v] [--perturb N]

Every fixture is a SESSION: a staged world (cells, scenery, buildings, the
step-test and route-planner answers) and a list of operations run one after
another on ONE engine instance — slot lookups, game turns of the scheduler,
direct builder steps, maintenance calls, queries, insertions, invalidations,
releases and world edits. After every operation the fixture holds the cache
state the exe left (globals, every live slot, every block in list order) and
the operation's own result. This model replays the operations on its own
state and must reproduce every one of those dumps exactly.

`--perturb N` flips one detail; each must make cases fail:
  1  ties go AFTER equal scores (insert after the last score <= new)
  2  the score is max + min (no halving)
  3  blocks are the cell itself, not the 2x2 block (& 0xfefe, not & 0xfcfc)
  4  the builder walks rings 0..16 in ONE step (no 5-step schedule)
  5  the scheduler steps each pending slot at most once a turn (no second pass)
  6  maintenance advances the cursor after an evaluation
  7  the pick ignores the door reservation (FUN_00494490) on pass 1
  8  the pick visits a block's cells in fixed order, not nearest first
  9  idle expiry at > 0x100 turns, not > 0x140
 10  the query does not wait while the slot is pending
 11  the invalidation tests only the edit's centre point
 12  insertions (FUN_00494f50) ignore the 16-cell reach
 13  the fog gate is ignored (every cell visible)
 14  the ring walk ignores the slot angle (always from angle 0)
 15  the budgets ignore the unevaluated count (always R2 = 3, B2 = 1)
 16  the scheduler keeps a dead person in the slot
 17  the query does not record its person in the slot
 18  the query does not prune blocks that lost their wood
 19  flag 0x20 is set by any usable block (no own-cell rule)
 20  a person-less slot's charge does not step the cursor past it
 21  the evaluator ignores enemy ground (a route is a route)
 22  the evaluator leaves the score alone for an enemy-ground route
 23  the 2x2 block test (FUN_00493d50) checks only the block's own corner cell
"""
import json
import math
import sys

P = int(sys.argv[sys.argv.index('--perturb') + 1]) if '--perturb' in sys.argv else 0

NSLOT = 120
POOL = 0x1e00
STEPS = [(0, 6), (7, 10), (11, 13), (14, 15), (16, 16)]   # s8 pairs at 0x5ca2e0
REACH = 16                                              # [0x5ca2df + 2*5]
EXPIRE = 0x100 if P == 9 else 0x140
WOOD_FLAG4 = {1, 2, 3, 4, 5, 6, 11, 20}                 # [0x5a79c4 + 24*sub] & 4


def s8(v):
    v &= 0xff
    return v - 0x100 if v >= 0x80 else v


def s16(v):
    v &= 0xffff
    return v - 0x10000 if v >= 0x8000 else v


def bx(c):
    return c & 0xff


def by(c):
    return (c >> 8) & 0xff


def coord(x, y):
    return (x & 0xff) | ((y & 0xff) << 8)


def cell_index(c):
    """A packed half-cell coord's cell: (x & 0xfe) / 2 + 128 * (y & 0xfe) / 2."""
    return ((c & 0xfe) >> 1) + (((c >> 8) & 0xfe) >> 1) * 128


def fold(d):
    d = abs(d)
    return 0x100 - d if d > 0x80 else d


def score(a, key):
    """max + min/2 of the byte (half-cell) deltas, each folded at 0x80."""
    dx = fold(bx(a) - bx(key))
    dy = fold(by(a) - by(key))
    hi, lo = max(dx, dy), min(dx, dy)
    return hi + (lo if P == 2 else lo >> 1)


def block_of(c):
    return c & (0xfefe if P == 3 else 0xfcfc)


def dist_pos(ax, ay, bx_, by_):
    """FUN_004503f0: isqrt of the torus-folded position deltas (0x10000 wrap)."""
    dx = abs(ax - bx_)
    if dx > 0x8000:
        dx = 0x10000 - dx
    dy = abs(ay - by_)
    if dy > 0x8000:
        dy = 0x10000 - dy
    return math.isqrt(dx * dx + dy * dy)


# --- the ring walker (FUN_0049a2f0 mode 2 / FUN_0049a3f0; sim/Idle.gd walk) ---

_RINGS = []


def rings():
    if _RINGS:
        return _RINGS
    for r in range(32):
        ring = []
        for dy in range(-r, r + 1):
            for dx in range(-r, r + 1):
                if int(math.sqrt(float(dx * dx + dy * dy))) == r:
                    ring.append((dx, dy))
        ring.sort(key=lambda v: math.atan2(float(v[0]), float(v[1])) % (2 * math.pi))
        _RINGS.append(ring)
    return _RINGS


def walk(rmin, rmax, angle):
    rs = rings()
    rmin = min(rmin, 31)
    rmax = min(max(rmax, rmin), 31)
    out = []
    for r in range(rmin, rmax + 1):
        ring = rs[r]
        n = len(ring)
        if n == 0:
            continue
        s0 = ((angle & 0x7ff) * n) >> 11
        for k in range(n + 1 if r < rmax else n):
            out.append(ring[(s0 + k) % n])
    return out


# --- the world the routines read ---------------------------------------------

class World:
    """Cells (thing lists, explored bit, building index), things, and the
    answers of the routines the oracle stubs (doors, need test, step test,
    route planner). Built from a fixture's `world` and edited by its ops."""

    def __init__(self, w):
        self.mp = w['mp']
        self.local = w['local']
        self.fog = w['fog']
        self.explored = set(w['explored']) if w['explored'] is not None else None
        self.things = {}
        self.lists = {}                      # cell index -> [thing idx], head first
        for t in w['things']:
            idx, typ, sub, px, py, wood, full, owner, dead = t
            self.things[idx] = dict(type=typ, sub=sub, px=px, py=py, wood=wood,
                                    full=full, owner=owner, dead=dead)
        held = set(w.get('unlinked', ()))    # scenery that appears later ('link')
        for t in w['things']:                # array order IS list order
            if t[1] == 5 and t[0] not in held:
                self.lists.setdefault(self.pos_cell(t[0]), []).append(t[0])
        self.bcell = {c: i for c, i in w['bcell']}
        self.doors = {i: (dx, dy, need, have) for i, dx, dy, need, have in w['doors']}
        self.step = {c: k for c, k in w['step']}
        self.routes = {(f, t): (code, ln, cr) for f, t, code, ln, cr in w['routes']}

    def pos_cell(self, idx):
        t = self.things[idx]
        return (t['px'] >> 9) + (t['py'] >> 9) * 128

    def visible(self, owner, c):
        """The fog gate every routine repeats: hidden only for the LOCAL
        player's record, single player, fog on, cell bit 8 clear."""
        if self.mp or owner != self.local or not self.fog or P == 13:
            return True
        return self.explored is None or cell_index(c) in self.explored

    def on_cell(self, c):
        return self.lists.get(cell_index(c), [])

    def wood_source(self, idx):
        t = self.things[idx]
        return t['type'] == 5 and t['sub'] in WOOD_FLAG4

    def first_source(self, c, owner, need_free=False):
        if not self.visible(owner, c):
            return 0
        for i in self.on_cell(c):
            if self.wood_source(i) and (not need_free or not self.things[i]['full']):
                return i
        return 0

    def live(self, idx):
        t = self.things.get(idx)
        return t is not None and not t['dead'] and t['type'] != 0


# --- the cache ---------------------------------------------------------------

class Block:
    __slots__ = ('coord', 'score', 'flags')

    def __init__(self, c, s):
        self.coord, self.score, self.flags = c, s, 1

    def code(self):
        return self.coord | ((self.score & 0xffff) << 16) | (self.flags << 32)


class Slot:
    def __init__(self):
        self.clear()
        self.b1 = 5

    def clear(self):
        self.b0 = 0
        self.b1 = 0
        self.owner = 0
        self.flags = 0
        self.key = 0
        self.angle = 0
        self.n8 = 0
        self.na = 0
        self.nc = 0
        self.ne = 0
        self.person = 0
        self.blocks = []


class Cache:
    def __init__(self, world):
        self.w = world
        self.slots = [Slot() for _ in range(NSLOT)]
        self.live = self.pending = self.U = 0
        self.T1 = self.T2 = self.C1 = self.C2 = 0
        self.pool = 0
        self.budgets()                       # FUN_00493a40, the level start

    # 0x93a77c..0x93a788, reset at every alloc / build end / release
    def budgets(self):
        self.R1, self.R2, self.B1, self.B2 = 1, 3, 2, 1
        if P == 15:
            return
        if self.U >= 1000:
            self.R2, self.B2 = 1, 3
        elif self.U >= 500:
            self.R2, self.B2 = 1, 2
        elif self.U >= 300:
            self.R2, self.B2 = 1, 1

    def _find(self, cached, key):
        if 0 <= cached < NSLOT and self.slots[cached].flags & 1 and self.slots[cached].key == key:
            return cached
        for i, s in enumerate(self.slots):
            if s.flags & 1 and s.key == key:
                return i
        return -1

    # FUN_004935c0(&plan+0x66, key, angle, person)
    def alloc(self, cached, key, angle, person):
        key &= 0xfefe
        idx = self._find(s8(cached), key)
        if idx == -1:
            free = next((i for i, s in enumerate(self.slots) if not s.flags & 1), -1)
            if free == -1:
                return cached, -1
            s = self.slots[free]
            s.clear()
            s.b1 = 5
            s.flags |= 1
            s.key = key
            s.angle = angle & 0xffff
            self.live += 1
            s.flags |= 2
            self.pending += 1
            self.budgets()
            idx = free
        s = self.slots[idx]
        if person:
            s.owner = self.w.things[person]['owner'] & 0xff
            s.person = person
        else:
            s.owner = 0xff
            s.person = 0
        return idx, idx

    def _end_pending(self, s):
        if s.flags & 2:
            s.flags &= ~2
            if self.pending > 0:
                self.pending -= 1
            self.budgets()

    def _unlink(self, s, b):
        if not b.flags & 2:
            s.na -= 1
            self.U -= 1
        b.flags &= ~1
        s.blocks.remove(b)
        s.n8 -= 1
        self.pool -= 1

    def _drop(self, s):
        self._end_pending(s)
        for b in list(s.blocks):
            self._unlink(s, b)
        s.flags &= 0xf6
        self.live -= 1

    # FUN_00493770(&plan+0x66, key)
    def release(self, cached, key):
        idx = self._find(s8(cached), key & 0xfefe)
        if idx == -1:
            return cached
        self._drop(self.slots[idx])
        return 0xff

    # the sorted insert shared by the builder, FUN_00494f50 and the re-sort
    def _insert(self, s, c, sc, skip_dupe=True):
        after = -1
        for i, b in enumerate(s.blocks):
            if skip_dupe and b.coord == c:
                return None
            if (b.score <= sc) if P == 1 else (b.score < sc):
                after = i
        if self.pool >= POOL:
            return None
        self.pool += 1
        nb = Block(c, sc)
        s.blocks.insert(after + 1, nb)
        s.n8 += 1
        s.na += 1
        self.U += 1
        return nb

    # FUN_00493fa0, one builder step
    def build(self, s):
        k = s8(s.b0)
        r0, r1 = STEPS[k] if 0 <= k < len(STEPS) else (0, 0)
        if P == 4:
            r0, r1 = (0, 16) if k == 0 else (1, 0)
        cells = walk(r0, r1, 0 if P == 14 else s.angle) if not (P == 4 and k != 0) else []
        found = []
        for dx, dy in cells:
            c = coord(bx(s.key) + 2 * dx, by(s.key) + 2 * dy)
            if not self.w.visible(s.owner, c):
                continue
            hit = False
            for i in self.w.on_cell(c):
                if not self.w.wood_source(i):
                    continue
                b = block_of(c)
                if any(f[0] == b for f in found):
                    continue
                found.append((b, score(b, s.key)))
                hit = True
                break
            if hit and len(found) >= 128:
                break
        for b, sc in found:
            self._insert(s, b, sc)
        s.b0 = (s.b0 + 1) & 0xff
        if not s8(s.b1) > s8(s.b0):
            self._end_pending(s)

    # FUN_00493af0, once per game turn (turn step 4, before every think)
    def turn(self):
        if self.live <= 0:
            return
        self.T1 -= 1
        if self.T1 <= 0:
            budget, c = self.B1, 0
            if budget != 0 and self.pending > 0:
                while True:
                    if self.pending <= 0:
                        break
                    c = self.C1
                    seen = 0
                    while budget and self.pending > 0 and seen < self.live:
                        if c >= NSLOT:
                            c = 0
                        s = self.slots[c]
                        if s.flags & 1:
                            seen += 1
                            if s.flags & 2:
                                budget -= 1
                                self.build(s)
                        c += 1
                    if budget == 0 or P == 5:
                        break
            self.C1 = c
            self.T1 = self.R1
        self.T2 -= 1
        if self.T2 <= 0:
            self.C2 = self.maintain(self.C2, self.B2)
            self.T2 = self.R2
        counted, expire = 0, False
        for s in self.slots:
            if counted >= self.live:
                break
            if not s.flags & 1:
                continue
            s.nc = (s.nc + 1) & 0xffff
            counted += 1
            if s.person and not self.w.live(s.person) and P != 16:
                s.person = 0
            s.ne = (s.ne + 1) & 0xffff
            if s16(s.ne) > EXPIRE:
                s.flags |= 8
                expire = True
        if expire:
            for s in self.slots:
                if s.flags & 8:
                    self._drop(s)

    # FUN_00494d10(key, block, person, &score, owner): 1 nothing reachable,
    # 0 a route through own/neutral ground, 2 through a live enemy's
    def evaluate(self, key, blk, person, owner):
        for sc, c in self.cell_order(key, blk):
            pt = cell_index(c)
            if self.w.step.get(pt, 0) != 0:          # FUN_005178d0 at the centre
                continue
            if not self.w.first_source(c, owner):
                continue
            code, ln, crossed = self.w.routes.get((key, c), (1, 0, 0))
            if code == 1:
                continue
            enemy = crossed & ~(1 << (self.w.things[person]['owner'] & 31)) & 0xff
            if P == 21:
                enemy = 0
            return (2 if enemy else 0), ln & 0xffff
        return 1, None

    # FUN_00494a20(cursor, budget), the background route evaluation
    def maintain(self, cursor, budget):
        c = 0
        if budget == 0 or self.U <= 0:
            return 0
        while True:
            seen = 0
            c = cursor
            if budget == 0:
                return c
            while True:
                if self.U <= 0 or self.live <= seen:
                    break
                if c >= NSLOT:
                    c = 0
                s = self.slots[c]
                if s.flags & 1:
                    seen += 1
                    if not s.person:
                        budget -= 1
                        if budget == 0 and P != 20:
                            c += 1
                    else:
                        resort = False
                        if budget != 0:
                            e = None
                            if s.na > 0:
                                e = next((b for b in s.blocks if not b.flags & 2), None)
                            if e is not None:
                                old = e.score
                                r, ln = self.evaluate(s.key, e.coord, s.person, s.owner)
                                if ln is not None and (r == 0 or P != 22):
                                    # FUN_00494d10 writes the length for an
                                    # enemy-ground route (2) as well as a good one
                                    e.score = s16(ln)
                                if r == 0:
                                    if e.score != old:
                                        resort = True
                                        e.flags |= 8
                                else:
                                    e.flags |= 4
                                e.flags |= 2
                                s.na -= 1
                                self.U -= 1
                                self.refresh(s)
                                budget -= 1
                                if P == 6 and budget == 0:
                                    c += 1
                        if resort:
                            e = next(b for b in s.blocks if b.flags & 8)
                            fl, cd, sc = e.flags, e.coord, e.score
                            self._unlink(s, e)
                            nb = self._insert(s, cd, sc)
                            if nb is not None:
                                s.na -= 1
                                self.U -= 1
                                nb.flags = fl & 0xf7
                if budget == 0:
                    return c
                c += 1
                if budget == 0:
                    break
            if budget == 0 or self.U <= 0:
                return c

    # FUN_00495390: slot flags 0x10 (a usable block) / 0x20 (wood beyond the
    # slot's own cell)
    def refresh(self, s):
        s.flags &= 0xcf
        own = s.key & 0xfcfc
        for b in s.blocks:
            if b.flags & 4:
                continue
            s.flags |= 0x10
            if b.coord != own or P == 19:
                s.flags |= 0x20
                return
            x, y = bx(b.coord), by(b.coord)
            for c in (b.coord, coord(x, y + 2), coord(x + 2, y + 2), coord(x + 2, y)):
                if c == s.key:
                    continue
                if self.w.first_source(c, s.owner):
                    s.flags |= 0x20
                    return

    # FUN_00494720: the block's four cells, nearest the key first (stable)
    def cell_order(self, key, blk):
        x, y = bx(blk), by(blk)
        cs = [blk, coord(x, y + 2), coord(x + 2, y + 2), coord(x + 2, y)]
        es = [(score(c, key), c) for c in cs]
        if P == 8:
            return es
        return sorted(es, key=lambda e: e[0])           # stable, as the bubble

    # FUN_00494490(cell, owner): the cell is the door of a neighbouring
    # building/plan whose outstanding wood its free trees cannot exceed
    def reserved(self, c, owner):
        x, y = bx(c), by(c)
        nb = [coord(x + 2, y), coord(x - 2, y), coord(x, y + 2), coord(x, y - 2)]
        ids = [self.w.bcell.get(cell_index(n), 0) & 0x3ff for n in nb]
        if not any(ids):
            return False
        need = 0
        for i in ids:
            if i and self.w.live(i):
                dx, dy, nd, hv = self.w.doors[i]
                if coord((dx >> 8) & 0xfe, (dy >> 8) & 0xfe) == c:
                    need += nd - hv
        wood = 0
        if self.w.visible(owner, c):
            for i in self.w.on_cell(c):
                t = self.w.things[i]
                if self.w.wood_source(i) and not t['full']:
                    wood += s16(t['wood'])
        return wood <= need

    # FUN_00494360(slot, block, skip_own, first_pass)
    def pick(self, s, blk, skip_own, first):
        for sc, c in self.cell_order(s.key, blk):
            if skip_own and c == s.key:
                continue
            if first and P != 7 and self.reserved(c, s.owner):
                continue
            t = self.w.first_source(c, s.owner, need_free=True)
            if t:
                return t
        return 0

    # FUN_00493d50(block, owner): any of the four cells holds a wood source
    def has_wood(self, blk, owner):
        x, y = bx(blk), by(blk)
        cs = (blk, coord(x, y + 2), coord(x + 2, y + 2), coord(x + 2, y))
        for c in (cs[:1] if P == 23 else cs):
            if self.w.first_source(c, owner):
                return True
        return False

    # FUN_00493910(slot, &out, person, wait, skip_own) -> 0 found / 1 pending
    # / 2 no slot / 3 nothing; out = the last FUN_00494360 answer
    def query(self, idx, person, wait, skip_own, out):
        if idx == -1 or idx == 0xff or not (0 <= s8(idx) < NSLOT):
            return 2, out
        s = self.slots[s8(idx)]
        if not s.flags & 1:
            return 2, out
        s.ne = 0
        if P != 17:
            s.person = person
        if (wait and P != 10) and s.flags & 2:
            return 1, out
        ret = 3
        for b in list(s.blocks):
            if P != 18 and not self.has_wood(b.coord, s.owner):
                self._unlink(s, b)
        self.refresh(s)
        s.nc = 0
        if s.n8 == 0:
            return ret, out
        for first in (True, False):
            for b in s.blocks:
                if b.flags & 4:
                    continue
                out = self.pick(s, b.coord, skip_own, first)
                if out:
                    return 0, out
        return ret, out

    # FUN_00494f50(thing): a wood source appeared (created / revealed) —
    # into every live slot whose key cell centre is within 16 cells
    def insert(self, idx):
        t = self.w.things[idx]
        tc = coord((t['px'] >> 8) & 0xff, (t['py'] >> 8) & 0xff)
        counted = 0
        for s in self.slots:
            if counted >= self.live:
                break
            if not s.flags & 1:
                continue
            counted += 1
            if not self.w.visible(s.owner, tc):
                continue
            cx = ((bx(s.key) & 0xfe) + 1) * 0x100
            cy = ((by(s.key) & 0xfe) + 1) * 0x100
            if P != 12 and not dist_pos(cx, cy, t['px'], t['py']) < REACH * 0x200:
                continue
            b = tc & 0xfcfc
            self._insert(s, b, score(b, s.key))

    # FUN_004951b0(coord, r): ground moved — forget every evaluation of a
    # slot within 16 cells of the edit (r < 2: nothing; r >= 7: four points)
    def invalidate(self, c, r):
        r = s16(r)
        if self.live <= 0 or r <= 1:
            return
        c &= 0xfefe
        x, y = bx(c), by(c)
        if r <= 6 or P == 11:
            pts = [c]
        else:
            d = (2 * r) & 0xff
            pts = [coord(x - d, y + d), coord(x + d, y + d), c, coord(x - 2 * d, y)]
        counted = 0
        for s in self.slots:
            if counted >= self.live:
                break
            if not s.flags & 1:
                continue
            counted += 1
            cx = ((bx(s.key) & 0xfe) + 1) * 0x100
            cy = ((by(s.key) & 0xfe) + 1) * 0x100
            for p in pts:
                if dist_pos(cx, cy, (bx(p) & 0xfe) << 8, (by(p) & 0xfe) << 8) < REACH * 0x200:
                    for b in s.blocks:
                        if b.flags & 2:
                            b.flags &= ~2
                            s.na += 1
                            self.U += 1
                        b.flags &= ~4
                    break

    def dump(self, plans):
        g = [self.live, self.pending, self.U, self.R1, self.R2, self.B1, self.B2,
             self.T1, self.T2, self.C1, self.C2]
        sl = []
        for i, s in enumerate(self.slots):
            if s.flags & 1:
                sl.append([i, s.b0, s.b1, s.owner, s.flags, s.key, s.angle, s.n8,
                           s.na & 0xffff, s.nc, s.ne, s.person,
                           [b.code() for b in s.blocks]])
        return [g, list(plans), sl]


# --- the session replay --------------------------------------------------------

def replay(case):
    w = World(case['world'])
    c = Cache(w)
    plans = [0xff] * case['plans']
    out_all = []
    for op, want in zip(case['ops'], case['expect']):
        kind = op[0]
        res = None
        if kind == 'alloc':
            _, pv, key, angle, person = op
            plans[pv], res = c.alloc(plans[pv], key, angle, person)
            res = res & 0xff if res == -1 else res
        elif kind == 'release':
            _, pv, key = op
            plans[pv] = c.release(plans[pv], key)
        elif kind == 'turn':
            for _ in range(op[1]):
                c.turn()
        elif kind == 'build':
            c.build(c.slots[op[1]])
        elif kind == 'maintain':
            res = c.maintain(op[1], op[2])
        elif kind == 'query':
            _, pv, person, wait, skip = op
            r, t = c.query(plans[pv], person, wait, skip, 0)
            res = [r, t]
        elif kind == 'insert':
            c.insert(op[1])
        elif kind == 'invalidate':
            c.invalidate(op[1], op[2])
        elif kind == 'full':
            w.things[op[1]]['full'] = op[2]
        elif kind == 'wood':
            w.things[op[1]]['wood'] = op[2]
        elif kind == 'kill':
            w.things[op[1]]['dead'] = 1
        elif kind == 'unlink':
            lst = w.lists.get(w.pos_cell(op[1]), [])
            if op[1] in lst:
                lst.remove(op[1])
        elif kind == 'link':
            w.lists.setdefault(w.pos_cell(op[1]), []).insert(0, op[1])
        elif kind == 'reveal':
            if w.explored is not None:
                w.explored.add(op[1])
        elif kind == 'route':
            _, f, t, code, ln, cr = op
            w.routes[(f, t)] = (code, ln, cr)
        elif kind == 'poke':                 # stage a block's flags directly
            _, si, bi, fl = op
            c.slots[si].blocks[bi].flags = fl
        else:
            raise SystemExit('unknown op %r' % (op,))
        out_all.append([res, c.dump(plans)])
    return out_all


def check(path, verbose=False):
    doc = json.load(open(path))
    bad = ops = 0
    first = None
    for ci, case in enumerate(doc['cases']):
        try:
            got = replay(case)
        except (IndexError, KeyError, ValueError) as e:   # a perturbed model can derail
            got = [['derailed: %r' % e]] * len(case['expect'])
        for oi, (g, want) in enumerate(zip(got, case['expect'])):
            ops += 1
            if g != want:
                bad += 1
                if first is None:
                    first = (ci, oi, case['ops'][oi], g, want)
                if verbose:
                    print('case %d op %d %r' % (ci, oi, case['ops'][oi]))
                break
    name = path.rsplit('/', 1)[-1]
    print('%-16s %4d sessions %6d ops  %d session(s) disagree' % (name, len(doc['cases']), ops, bad))
    if first and verbose:
        ci, oi, op, g, want = first
        print('  first: case %d op %d %r\n  model %s\n  exe   %s' % (ci, oi, op, json.dumps(g)[:1500], json.dumps(want)[:1500]))
    return bad


if __name__ == '__main__':
    args = [a for a in sys.argv[1:] if not a.startswith('-') and not a.isdigit()]
    d = args[0] if args else 'gamedata/oracle'
    v = '-v' in sys.argv
    total = 0
    for n in ('wl_build', 'wl_query', 'wl_eval', 'wl_session'):
        total += check('%s/%s.json' % (d, n), v)
    print('TOTAL disagreeing sessions: %d%s' % (total, ' (perturbation %d)' % P if P else ''))
    sys.exit(1 if total and not P else 0)
