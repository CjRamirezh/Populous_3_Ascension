#!/usr/bin/env python3
"""Which MODEL VARIANT each level-placed dwelling gets — by running the engine.

    python3 tools/convert_level_variants.py [--src <game>] [gamedata]   # -> gamedata/level_variants.json

The game (D3DPopTB.exe, objects/) is read from `--src`, else POP_GAME_DIR
(tools/convert_all.py sets it from its own --src), else the repo's
oldgamefiles/extracted. The levels come from the CONVERTED gamedata/levl2*.dat.

Not in the tester (--player) converter: it needs Unicorn (GPL-2.0, ~40 MB
frozen) to run the loader, and the draw counts it stands in for are spread
over every create routine the loader reaches, so a plain port is not cheap.
Without the table Main.gd falls back to a per-cell hash for level-placed
dwellings, which picks the wrong variant (and so the wrong front point) for
some huts.

UNDISCOVERED WORLDS: the table is keyed by level number alone, and the UW set
(gamedata/levluw/) reuses numbers 2056-2139. That is safe, checked 2026-11-30:
all 40 UW level files are byte-identical to the base files of the same number;
D3DPopTBUW.exe seeds the game RNG with the same 0x09d78afe at level start
(0x446f71 / 0x446f90, against 0x42bfa1 / 0x42bfb5); and `twin_match.py --deep
--twin D3DPopTBUW.exe` over the loader and create tree (0x484a10 0x403610
0x40b170 0x4ed8a0 0x485b00 0x4ed820 0x4ee300) pairs 258 routines with the RNG
referenced 6 times on each side, routine by routine. The differences are
register allocation and, in the building create, a UW-only back-link path
(0x484a28) with no call and no RNG access; the one routine with extra calls
(0x4befe0, 7 against 4) reaches the RNG through none of them. So a UW level
draws the same variants and the base entries serve both sets.

docs/engine/decodes/level1_hut_race.md §17. A dwelling's model is picked when
its thing is CREATED: `FUN_00403610` (the building create) calls
`FUN_0040b170`, which, for a type whose `typerec[+0x49] & 0x20` is set (the
Small, Medium and Large huts), draws the GAME RNG `[0x89d178]` once and takes
`rng % 3`: 0 -> shape base 0x6b, 1 -> 0x77, 2 -> 0x83, plus the type's size
byte `typerec[+0x33]` and `tribe * 3` (written to `+0x63`). The variant is not
cosmetic: each variant's SHAPES records carry their own FRONT point (the
doorway a walker enters at, where a newborn appears and where the crew
hammers), so the door-point <-> doorway walk differs by ~45% between them.

The level loader `FUN_00484a10` creates the level's things in FILE ORDER, from
the level-start seed `0x09d78afe` (`FUN_0042bfa0`, 0x42bfb5), and every
person, wild man and medium/large hut created before a dwelling draws from the
same RNG (a person 2 at its create + 1 in `FUN_00485b00`; a wild man 4 + 2; a
Medium/Large hut its variant, a smoke roll, and sometimes a smoke thing's own
draws). Rather than restate those counts, this script RUNS the loader's loop
body in Unicorn (`tools/x86_oracle.py`): the thing pool is built by the
engine's own `FUN_004ed820` / `FUN_004ee300`, then for each record the same
calls the loader makes — the building creation record pushed on
`[0x892443]` (shape -1, so the drawn variant stands), `FUN_004ed8a0(type,
subtype, owner, &pos)`, `FUN_00485b00(thing, record)` — with every routine in
`.text` allowed to run. The answer is read back from the created thing's
`+0x63`.

Staged by hand (the runtime pointers the loader's callees read): the level's
altitudes in the cell map, OBJS0-0 at `[0x895ec1]`, SHAPES at `[0x59df3c]`
with its mask pointers rebased, a zeroed table at `[0x59df44]`, and the player
count `[0x96eabf]` = header byte +0x58 (the loader skips records owned by a
slot >= it). A record whose creation faults in the harness is reported; any
dwelling after such a record is left OUT of the table (the game then falls
back to its own stand-in), because the draw count before it is unknown.

Output: {"<level>": {"<slot>": variant, ...}, ...}, `slot` being the record's
1-based index in the object block (the loader's `+0x08`, LevelObjects' "slot").
"""
import json
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import x86_oracle as X  # noqa: E402

RNG = 0x89d178
STACK_PTR = 0x892443           # the creation-record stack (FUN_00403610 pops it)
STACK_FLAG = 0x89243a          # "a record is pushed" (FUN_004ed8a0 -> +0x0c |= 0x400)
PLAYERS = 0x96eabf
MASK_PTR = 0x96aa74            # -> the planner's passability bitmap (FUN_0042c8f0, 0x42c94d)
MASK_A = 0x96aaba              # mask A, 0x2000 bytes
OBJ_OFF = 0x8000 + 3 * 0x4000 + 0x40 + 3   # the loader's reads up to the object block
REC = 0x37
SHAPE_BASES = {0x6b: 0, 0x77: 1, 0x83: 2}  # FUN_0040b170: rng % 3 -> 0x6b / 0x77 / 0x83


class _AllText:
    """`allowed` for Oracle._run: every address in the code section."""
    def __init__(self, lo, hi):
        self.lo, self.hi = lo, hi

    def __contains__(self, a):
        return self.lo <= a < self.hi


def _call(o, fn, *args):
    esp = X.STACK + X.STACK_SIZE - 0x100
    for v in reversed(args):
        esp -= 4
        o.write(esp, 4, v)
    esp -= 4
    o.write(esp, 4, X.RET_SENTINEL)
    o.uc.reg_write(X.UC_X86_REG_ESP, esp)
    o._run(fn, X.RET_SENTINEL, _AllText(o.base + 0x1000, 0x590000), {}, False, 50_000_000)
    return o.reg('eax')


def _stage(o, game, raw, players, objs_name='objs0-0.dat'):
    objects = os.path.join(game, 'objects')
    names = {n.lower(): n for n in os.listdir(objects)}
    # `objs_name`: the variant draw reads no OBJS field, so world 0 serves the
    # converter; a case that walks on the level's buildings passes the level's
    # own world (its door and marker cells come from its models).
    objs = open(os.path.join(objects, names[objs_name]), 'rb').read()
    shp = open(os.path.join(objects, names['shapes.dat']), 'rb').read()
    a = o.alloc(len(objs) + 0x40)
    o.uc.mem_write(a, objs)
    o.write(0x895ec1, 4, a)
    s = o.alloc(len(shp) + 0x400)
    o.uc.mem_write(s, shp)
    o.write(0x59df3c, 4, s)
    for r in range(64):
        off = struct.unpack_from('<I', shp, r * 0x30 + 0x2c)[0]
        o.write(s + r * 0x30 + 0x2c, 4, s + 64 * 0x30 + off)
    o.write(0x59df44, 4, o.alloc(0x20000))
    for i, alt in enumerate(struct.unpack('<16384h', raw[:0x8000])):
        o.write(0x8a03e4 + 16 * i + 4, 2, alt)
    o.write(PLAYERS, 1, players)
    # The planner's passability bitmap pointer [0x96aa74]: FUN_0042c8f0 (the
    # level reset, 0x42c94d) points it at mask A, 0x96aaba (8 KB, one bit per
    # half cell), before the loader runs. Scenery subtype 11's create reads it
    # (0x4a8769..0x4a8788). The whole level start run in tools/exe_game.py has
    # the pointer at 0x96aaba and every bit of mask A CLEAR when FUN_00484a10
    # starts (levels 1 and 3), so the mask is staged zero. Left unstaged the
    # pointer was 0 and levl2061's scenery 11 faulted on its first records.
    o.write(MASK_PTR, 4, MASK_A)
    o.uc.mem_write(MASK_A, bytes(0x2000))
    # The thing pool: the index table, each thing's +0x24 index, the free lists.
    _call(o, 0x4ed820)
    for i in range(1, 2000):
        t = o.read(0x890390 + 4 * i)
        if t:
            o.write(t + 0x24, 2, i)
    _call(o, 0x4ee300)
    o.write(STACK_PTR, 4, o.alloc(0x400))
    o.write(RNG, 4, 0x09d78afe)                    # FUN_0042bfa0, 0x42bfb5


def level_variants(o, game, raw, players, log=None, objs_name='objs0-0.dat'):
    """{slot: variant} for every dwelling the loader creates, in file order."""
    o.reset()
    _stage(o, game, raw, players, objs_name)
    buf = o.alloc(0x40)
    pos = o.alloc(8)
    out = {}
    faulted = False
    for i in range(2000):
        r = raw[OBJ_OFF + i * REC: OBJ_OFF + (i + 1) * REC]
        if len(r) < REC or r[1] == 0:
            continue
        sub, typ, own = r[0], r[1], r[2]
        own_s = own - 256 if own > 127 else own
        if own_s >= players:                     # 0x484d6c: owner >= player count
            continue
        # 0x484dc1..: the loader's own skips (type 3, 9, 6/9 and 7/0x53).
        if typ == 3 or typ == 9 or (typ == 6 and sub == 9) or (typ == 7 and sub == 0x53):
            continue
        x, y = struct.unpack_from('<HH', r, 3)
        ang, = struct.unpack_from('<i', r, 7)
        o.uc.mem_write(buf, r)
        snap = o.snapshot()
        if typ == 2:                             # 0x484e01..: the creation record
            p = o.read(STACK_PTR)
            for k, v in enumerate(((ang + ((ang >> 31) & 0x1ff)) >> 9, 0, 2, -1, 0)):
                o.write(p + 4 * k, 4, v)
            o.write(STACK_PTR, 4, p + 20)
            o.write(STACK_FLAG, 1, 1)
        o.write(pos, 2, x)
        o.write(pos + 2, 2, y)
        o.write(pos + 4, 2, 0)
        try:
            t = _call(o, 0x4ed8a0, typ, sub, own, pos)
            if t:
                _call(o, 0x485b00, t, buf)
        except X.OracleError as e:
            o.restore(snap)
            faulted = True
            if log:
                log('  slot %d type %d sub %d: harness fault (%s)' % (i + 1, typ, sub, str(e)[:80]))
            continue
        if t and typ == 2 and 1 <= sub <= 3 and not faulted:
            shape = o.read(t + 0x63, 2, True) - (sub - 1) - 3 * own_s
            out[i + 1] = SHAPE_BASES[shape]
    return out


def main():
    args = sys.argv[1:]
    game = os.environ.get('POP_GAME_DIR') or X.GAME_DIR
    if args[:1] == ['--src']:
        game, args = os.path.abspath(args[1]), args[2:]
    gd = args[0] if args else os.path.join(os.path.dirname(HERE), 'gamedata')
    o = X.Oracle(exe=os.path.join(game, 'D3DPopTB.exe'), game_dir=game)
    res = {}
    for name in sorted(os.listdir(gd)):
        if not (name.startswith('levl2') and name.endswith('.dat')):
            continue
        lvl = name[4:8]
        hdr = os.path.join(gd, 'levl%s.hdr' % lvl)
        if not os.path.exists(hdr):
            continue
        raw = open(os.path.join(gd, name), 'rb').read()
        players = open(hdr, 'rb').read()[0x58]
        v = level_variants(o, game, raw, players, log=print)
        if v:
            res[lvl] = {str(k): v[k] for k in sorted(v)}
        print(lvl, res.get(lvl, {}))
    out = os.path.join(gd, 'level_variants.json')
    with open(out, 'w') as f:
        json.dump({'source': 'tools/convert_level_variants.py: FUN_00484a10 object loop run in '
                             'Unicorn from seed 0x09d78afe; variant = FUN_0040b170 rng % 3',
                   'levels': res}, f, indent=1, sort_keys=True)
    print('wrote', out)


if __name__ == '__main__':
    main()
