#!/usr/bin/env python3
"""Building and person type tables, at their RUNTIME values -> building_types.json.

    tools/convert_building_types.py <path-to-extracted-game> [gamedata-dir]

Two compiled tables in D3DPopTB.exe, plus the load-time patch that rewrites
them:

    buildings  0x5a7228  stride 76  20 records, index 0 all-zero
    persons    0x5a7064  stride 50   9 records, index 0-1 unused
    bindings   0x5aa5f0  stride 31  341 rows

Every field is decoded in docs/engine/construction.md 5.1; the field map below
carries the offset, the width and the address that witnesses it.

WHY THIS CONVERTER EXISTS: the compiled value of a field is NOT necessarily the
value the game plays with. `levels/constant.dat` patches these tables at load,
and for one field the two differ by 6.67x — the small hut's breeding interval
`typerec[+0x3c]` is compiled 600 and patched to HUT1_SPROG_TIME = 4000. Two
sessions read that field, one from the bytes and one from constant.dat, and
wrote opposite numbers into the same repo, each with an address beside it. Both
readings were of something real. Only one is what runs.

So this does not hardcode either: it reads the compiled table, reads the
binding table to learn WHICH constant patches WHICH field (name -> address,
size at +0x19, flags at +0x1a, target at +0x1b), applies constant.dat, and
emits both values with the patch that connects them. A future reader who wants
to know whether a number is live looks at `patches`, not at a comment.

The binding table resolves duplicate names FIRST-wins — the loader's phase-two
scan stops at the first matching parsed record (0x49c407). tools/
convert_constants.py carries that decode; this file inherits it by importing
the same parser, so the two can never disagree about which line won.

`flags & 1` means the constant is a percentage and lands as 8.8 fixed point,
`(value << 8) / 100` (second loader pass at 0x49c45a, gated on the applied bit
0x04 set at 0x49c446). SPROG%_POP_BAND_* is the case that matters.

SECOND OUTPUT, gamedata/bound_constants.json: EVERY binding row, scalar or
table field, at the value the game runs after the whole loader (binding pass,
8.8 rescale, the trainer-capacity post-pass) plus the MANA_F max the loader
derives. Per name: target address(es), size, flags, the compiled value, the
file line's value (null when no line matches: the compiled value runs) and
the runtime value. `sim/GameConstants.gd`'s `runtime()` reads it, so a
constant the exe takes from constant.dat reaches our code as the exe's
number, not as a literal copied beside an address. The oracle fixture
`bound_constants` (the loader RUN in Unicorn) holds every runtime value here
to the exe (docs/engine/constants.md).
"""

import json
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from convert_constants import decrypt, parse, _LINE   # noqa: E402  (first-wins parser)

BLDG_VA = 0x5a7228
BLDG_STRIDE = 76
BLDG_COUNT = 20

PERSON_VA = 0x5a7064
PERSON_STRIDE = 50
PERSON_COUNT = 9          # 0..8; LIFE_AOD binds to person 8, and 9 records at
                          # stride 50 end at 0x5a7226, just under the building
                          # table — so the count is pinned from both ends.

BIND_VA = 0x5aa5f0
BIND_STRIDE = 31

# popTB.exe, the software-renderer twin, holds the same building table at a
# different VA (construction.md 9). Used as a cross-check, not as a source.
BLDG_VA_SOFT = 0x5a0008

# name -> (offset, width). Widths come from the binding table where a constant
# names the field (BLDG_MAX_BUILD_* size 2, BLDG_V_* size 1, ...) and from the
# instruction that reads it otherwise; the witness address is in the comment.
BLDG_FIELDS = [
    ('min_crew',        0x12, 2),   # 0x4b8588  crew needed before work starts
    ('crew_max',        0x14, 2),   # 0x4b9ce6  BLDG_MAX_BUILD_<t>
    ('crew_max_2',      0x16, 2),   # 0x4b858f  second bound, branch not traced
    ('wood_appear',     0x18, 2),   # 0x4b85aa  wood at which the shell appears
    ('wood',            0x1a, 2),   # 0x4ba332  WOOD_<t> — total, and the hp
    ('damage_amount',   0x1c, 2),   # 0x47924a
    ('flatten_workers', 0x1f, 1),   # 0x4b88b1
    ('capacity',        0x20, 1),   # 0x40c51b  how many fit inside
    ('claim_cap',       0x21, 1),   # 0x51fe97  hunters FUN_0051fe40 lets claim it
    ('mill_radius',     0x22, 2),   # 0x495c28  idle crew mill this far from the hammer spot
    ('conv_time',       0x2c, 2),   # CONV_TIME_<t>
    ('damage_threshold', 0x2e, 2),  # 0x4092e6  accumulated +0x9e that costs
                                    #           100 wood (FUN_004092a0)
    ('value',           0x30, 1),   # BLDG_V_<t>
    ('trains',          0x31, 1),   # 0x405d6e  output person subtype
    ('upgrades_to',     0x34, 1),   # 0x4051f8
    ('upgrade_work',    0x36, 2),   # 0x40512a
    ('mana_per_turn',   0x38, 2),   # MANA_F_HUT_LEVEL_n, 8.8
    ('pop_value',       0x3a, 2),   # 0x41b2de  MAX_POP_VALUE__HUT_n
    ('sprog_time',      0x3c, 2),   # 0x41b417  HUTn_SPROG_TIME
    ('stomp_step',      0x42, 2),   # 0x497490  altitude units per flatten tick
    ('relevel_step',    0x44, 2),   # 0x40839d
    ('relevel_tol',     0x46, 2),   # 0x40839d
    ('flags',           0x48, 4),   # 0x403555
]

PERSON_FIELDS = [
    ('wood_capacity',   0x10, 2),   # 0x496a6b  WOOD_<person>, one carried load
    ('conv',            0x1b, 2),   # 0x41b271  CONV_<person>, population weight
    ('train_mana',      0x20, 4),   # 0x41b13a  HUMAN_TRAIN_MANA_<person>
    ('train_mana_cp',   0x24, 4),   # 0x41b143  CP_TRAIN_MANA_<person>
]

# Building flag bits, read as a DWORD at typerec[+0x48] (`mov eax, [ecx*4 +
# 0x5a7270]` at 0x403555, where 0x5a7270 = table + 0x48). The building think
# then tests the low byte three times in a row and calls a different routine
# for each — that chain at 0x40355c-0x403579 is where these four come from:
#
#     test al, 0x20  -> FUN_004055f0   the DWELLING think (housing, recruiting)
#     test al, 0x01  -> FUN_00405b80   the TRAINER think
#     test al, 0x40  -> FUN_00406600   the vehicle yard
#     (and unconditionally FUN_004050c0 upgrade, FUN_00404c80 breeding)
#
# `FLAG_TRAINS` was 0x20 here and that was wrong: 0x20 is set on the three
# dwellings, the guard tower and unused type 12, and on none of the five
# training buildings. docs/engine/construction.md 4.3 had the same error and is
# corrected there. The self-check below pins the right bit against a property
# the flags never state — bit 0x01 holds exactly for the types with a unit to
# train that are not vehicle yards.
FLAG_BREEDS = 0x400        # 0x404c98 `test typerec[+0x49], 4`
FLAG_CHIMNEY = 0x1000      # 0x40c50a `test typerec[+0x49], 0x10`
FLAG_TRAINS = 0x01         # 0x403568 `test al, 1`  -> FUN_00405b80
FLAG_DWELLING = 0x20       # 0x40355c `test al, 0x20` -> FUN_004055f0
FLAG_VEHICLE = 0x40        # 0x403574 `test al, 0x40` -> FUN_00406600

PERSON_NAMES = {2: 'brave', 3: 'warrior', 4: 'preacher', 5: 'spy',
                6: 'super_warrior', 7: 'shaman', 8: 'angel_of_death'}

# Tooltip strings, docs/formats/building-info-popup.md. M_BUILDING = index + 1
# (construction.md 6), so these are RUNTIME indices.
BLDG_NAMES = {
    1: 'Small Hut', 2: 'Medium Hut', 3: 'Large Hut', 4: 'Guard Tower',
    5: 'Temple', 6: 'Spy Training Hut', 7: 'Warrior Training Hut',
    8: 'Firewarrior Training Hut', 9: 'Reconversion Shrine',
    13: 'Boat House', 14: 'Boat House', 15: 'Balloon Hut', 16: 'Balloon Hut',
    17: 'Guard Post',
}


def _sections(blob):
    """Minimal PE section table walk — matches tools/convert_spell_table.py."""
    pe_off = struct.unpack_from('<I', blob, 0x3c)[0]
    assert blob[pe_off:pe_off + 4] == b'PE\0\0', 'not a PE file'
    n_sec = struct.unpack_from('<H', blob, pe_off + 6)[0]
    opt_size = struct.unpack_from('<H', blob, pe_off + 20)[0]
    image_base = struct.unpack_from('<I', blob, pe_off + 24 + 28)[0]
    tab = pe_off + 24 + opt_size
    out = []
    for i in range(n_sec):
        e = tab + i * 40
        vsize, vaddr, rsize, raddr = struct.unpack_from('<4I', blob, e + 8)
        out.append((image_base + vaddr, max(vsize, rsize), raddr, rsize))
    return out


def va_to_off(secs, va):
    for base, size, raddr, rsize in secs:
        if base <= va < base + size:
            return raddr + (va - base)
    raise ValueError('VA %08x is not in any section' % va)


def read_u(rec, off, width):
    if width == 1:
        return rec[off]
    if width == 2:
        return struct.unpack_from('<H', rec, off)[0]
    return struct.unpack_from('<I', rec, off)[0]


def write_u(rec, off, width, value):
    if width == 1:
        rec[off] = value & 0xff
    elif width == 2:
        struct.pack_into('<H', rec, off, value & 0xffff)
    else:
        struct.pack_into('<I', rec, off, value & 0xffffffff)


def read_bindings(blob, secs):
    """Binding table -> [{name, size, flags, addr}], in table order."""
    off = va_to_off(secs, BIND_VA)
    rows = []
    i = 0
    while True:
        rec = blob[off + i * BIND_STRIDE: off + (i + 1) * BIND_STRIDE]
        if len(rec) < BIND_STRIDE or rec[0] == 0:
            break
        rows.append({
            'name': rec[:25].split(b'\0')[0].decode('latin1'),
            'size': rec[0x19],
            'flags': rec[0x1a],
            'addr': struct.unpack_from('<I', rec, 0x1b)[0],
        })
        i += 1
    return rows


def _constant_dat(game_dir):
    for cand in ('levels/constant.dat', 'LEVELS/CONSTANT.DAT'):
        p = os.path.join(game_dir, cand)
        if os.path.exists(p):
            return p
    raise SystemExit('constant.dat not found under %s' % game_dir)


def load_constant_lines(game_dir):
    """[(name, value)] for EVERY line, in file order, duplicates kept and the
    P3CONST_ prefix stripped: the array the loader's phase one builds
    (0x49c324..0x49c3b7) and phase two scans first-match (0x49c407)."""
    out = []
    for line in decrypt(open(_constant_dat(game_dir), 'rb').read()).split('\n'):
        st = line.strip()
        if not st or st.startswith('#'):
            continue
        m = _LINE.match(line)
        if not m:
            raise ValueError('constant.dat line unparsed: %r' % st)
        name = m.group(1)
        if name.startswith('P3CONST_'):
            name = name[len('P3CONST_'):]
        out.append((name, int(m.group(2))))
    return out


def load_constants(game_dir):
    for cand in ('levels/constant.dat', 'LEVELS/CONSTANT.DAT'):
        p = os.path.join(game_dir, cand)
        if os.path.exists(p):
            values, _comments, _dupes = parse(decrypt(open(p, 'rb').read()))
            # The binding table's names have no P3CONST_ prefix.
            return {k[len('P3CONST_'):] if k.startswith('P3CONST_') else k: v
                    for k, v in values.items()}
    raise SystemExit('constant.dat not found under %s' % game_dir)


def extract(exe_path, game_dir):
    blob = open(exe_path, 'rb').read()
    secs = _sections(blob)
    consts = load_constants(game_dir)
    bindings = read_bindings(blob, secs)

    tables = {
        'building': (BLDG_VA, BLDG_STRIDE, BLDG_COUNT),
        'person': (PERSON_VA, PERSON_STRIDE, PERSON_COUNT),
    }
    compiled, runtime = {}, {}
    for key, (va, stride, count) in tables.items():
        off = va_to_off(secs, va)
        compiled[key] = [bytearray(blob[off + i * stride: off + (i + 1) * stride])
                         for i in range(count)]
        runtime[key] = [bytearray(r) for r in compiled[key]]

    # Apply constant.dat exactly as the loader does: per binding row, take the
    # first parsed line with that name, scale if flags & 1, store at width.
    patches, unbound = [], []
    for b in bindings:
        if b['name'] not in consts:
            unbound.append(b['name'])
            continue
        value = consts[b['name']]
        if b['flags'] & 1:
            value = (value << 8) // 100
        for key, (va, stride, count) in tables.items():
            lo, hi = va, va + stride * count
            if not (lo <= b['addr'] < hi):
                continue
            idx = (b['addr'] - va) // stride
            fld = (b['addr'] - va) % stride
            before = read_u(runtime[key][idx], fld, b['size'])
            write_u(runtime[key][idx], fld, b['size'], value)
            if before != value:
                patches.append({
                    'constant': b['name'], 'table': key, 'index': idx,
                    'offset': fld, 'width': b['size'],
                    'scaled_8_8': bool(b['flags'] & 1),
                    'compiled': before, 'runtime': value,
                })
            break

    # The loader's LAST step (0x49c50b..0x49c532; popTB 0x41eebb): for every
    # building type 1..19 whose flags carry the trainer bit 0x01, overwrite
    # the capacity byte +0x20 with the LOW BYTE of CONV_<trained person>:
    #
    #     for (r = &BLDG[1]; r <= &BLDG[19]; ++r)
    #         if (r->flags & 1) r->capacity = (u8) PERSON[r->trains].conv;
    #
    # So a trainer's capacity is not its compiled 5 but CONV of what it makes,
    # which constant.dat sets to 1 — every trainer holds ONE trainee, the rest
    # queue at the door, and each batch is one person (trainer_placeholder.md
    # section 8.1). It runs after the binding pass, so it sees the patched CONV.
    for i in range(1, BLDG_COUNT):
        rec = runtime['building'][i]
        if not (read_u(rec, 0x48, 4) & FLAG_TRAINS):
            continue
        out = read_u(rec, 0x31, 1)
        value = runtime['person'][out][0x1b] if out < PERSON_COUNT else 0
        before = read_u(rec, 0x20, 1)
        write_u(rec, 0x20, 1, value)
        if before != value:
            patches.append({
                'constant': 'loader 0x49c50b: capacity = CONV of trained type',
                'table': 'building', 'index': i, 'offset': 0x20, 'width': 1,
                'scaled_8_8': False, 'compiled': before, 'runtime': value,
            })

    # Every binding row at its runtime value (bound_constants.json). Table
    # fields read back out of the patched tables (post-pass included); scalars
    # are patched here exactly as the loader stores them: the raw value at the
    # row's width (0x49c429..0x49c444), then, flag 1, `(stored << 8) / 100`
    # at that width (idiv for 1/2 bytes, unsigned div for 4: 0x49c47d..).
    bound = {}
    for b in bindings:
        width_mask = (1 << (8 * b['size'])) - 1
        comp = read_u(blob, va_to_off(secs, b['addr']), b['size'])
        filev = consts.get(b['name'])
        where = None
        for key, (va, stride, count) in tables.items():
            if va <= b['addr'] < va + stride * count:
                where = (key, (b['addr'] - va) // stride,
                         (b['addr'] - va) % stride)
        if where is not None:
            run = read_u(runtime[where[0]][where[1]], where[2], b['size'])
        elif filev is None:
            run = comp
        else:
            run = filev & width_mask
            if b['flags'] & 1:
                run = (((run << 8) & 0xffffffff) // 100) & width_mask
        row = bound.setdefault(b['name'], {
            'addr': [], 'size': b['size'], 'flags': b['flags'],
            'compiled': [], 'file': filev, 'runtime': [],
            'table': None if where is None else '%s[%d]+0x%02x' % where})
        row['addr'].append('0x%06x' % b['addr'])
        row['compiled'].append(comp)
        row['runtime'].append(run)
    for row in bound.values():
        # A name bound to several targets (12 are) keeps a list only where
        # the targets disagree.
        for k in ('compiled', 'runtime'):
            if len(set(row[k])) == 1:
                row[k] = row[k][0]
        if len(row['addr']) == 1:
            row['addr'] = row['addr'][0]
    # 0x49c534..0x49c554: [0x5aa448] = max(HOUSED, TRAINING, WORKING), signed
    # compares. Written, never read (docs/engine/mana.md 7).
    mf = [bound[n]['runtime'] for n in
          ('MANA_F_HOUSED', 'MANA_F_TRAINING', 'MANA_F_WORKING') if n in bound]
    derived = {'MANA_F_MAX': {
        'addr': '0x5aa448', 'size': 4, 'writer': '0x49c554',
        'runtime': max(mf) if mf else None,
        'compiled': read_u(blob, va_to_off(secs, 0x5aa448), 4)}}

    def rows(key, fields, names):
        out = {}
        for i in range(len(runtime[key])):
            rec_c, rec_r = compiled[key][i], runtime[key][i]
            if not any(rec_r):
                continue
            row = {}
            for name, off, width in fields:
                row[name] = read_u(rec_r, off, width)
                c = read_u(rec_c, off, width)
                if c != row[name]:
                    row[name + '_compiled'] = c
            if names.get(i):
                row['name'] = names[i]
            if key == 'building':
                row['breeds'] = bool(row['flags'] & FLAG_BREEDS)
                row['chimney'] = bool(row['flags'] & FLAG_CHIMNEY)
                row['trains_units'] = bool(row['flags'] & FLAG_TRAINS)
                row['dwelling'] = bool(row['flags'] & FLAG_DWELLING)
                row['vehicle_yard'] = bool(row['flags'] & FLAG_VEHICLE)
            row['raw'] = bytes(rec_r).hex()
            if rec_c != rec_r:
                row['raw_compiled'] = bytes(rec_c).hex()
            out[str(i)] = row
        return out

    return {
        'source': ('D3DPopTB.exe buildings @0x%08x stride %d x%d, persons '
                   '@0x%08x stride %d x%d, bindings @0x%08x stride %d; '
                   'patched from levels/constant.dat'
                   % (BLDG_VA, BLDG_STRIDE, BLDG_COUNT, PERSON_VA,
                      PERSON_STRIDE, PERSON_COUNT, BIND_VA, BIND_STRIDE)),
        'buildings': rows('building', BLDG_FIELDS, BLDG_NAMES),
        'persons': rows('person', PERSON_FIELDS, PERSON_NAMES),
        'patches': patches,
        'bindings_without_a_constant': sorted(set(unbound)),
        '_bound': bound,
        '_derived': derived,
    }


def self_check(doc, blob_soft=None):
    """Predictions the tables never state. A mis-read fails here, not in play."""
    errs = []
    b = doc['buildings']

    # 1. STRUCTURAL, and it is what settles the 600-vs-4000 question: the three
    #    HUTn_SPROG_TIME constants must land exactly on BLDG[n]+0x3c. Nothing
    #    about constant.dat predicts that; if the field map were off by a
    #    record or a field, no patch would appear here at all.
    want = {1: 'HUT1_SPROG_TIME', 2: 'HUT2_SPROG_TIME', 3: 'HUT3_SPROG_TIME'}
    got = {p['index']: p['constant'] for p in doc['patches']
           if p['table'] == 'building' and p['offset'] == 0x3c}
    if got != want:
        errs.append('sprog_time patches land on %r, expected %r' % (got, want))

    # 2. Only the three dwellings breed, and they are exactly the three that
    #    carry a sprog time and a population value.
    breeders = sorted(int(k) for k, v in b.items() if v['breeds'])
    if breeders != [1, 2, 3]:
        errs.append('breeders %r, expected [1, 2, 3]' % breeders)
    for k, v in b.items():
        if v['breeds'] != (v['sprog_time'] > 0):
            errs.append('type %s breeds=%s but sprog_time=%d'
                        % (k, v['breeds'], v['sprog_time']))
        if v['breeds'] != (v['pop_value'] > 0):
            errs.append('type %s breeds=%s but pop_value=%d'
                        % (k, v['breeds'], v['pop_value']))

    # 3. A building must cost at least as much wood as it takes to make its
    #    shell appear, or it could never be created (0x4b85aa vs 0x4ba332).
    for k, v in b.items():
        if v['wood'] and v['wood'] < v['wood_appear']:
            errs.append('type %s wood %d < wood_appear %d'
                        % (k, v['wood'], v['wood_appear']))

    # 4. The stage rule (4*p-1)/(w-1) must reach each stage exactly at the
    #    quarter fractions of the cost — construction.md 3.6, verified there in
    #    python and re-verified here against the shipped wood values.
    for k, v in b.items():
        w = v['wood']
        if not w:
            continue
        first = {}
        for p in range(1, w + 1):
            s = max(0, min(3, (4 * p - 1) // (w - 1))) if w > 1 else 4
            if p >= w:
                s = 4
            first.setdefault(s, p)
        for stage in (1, 2, 3, 4):
            expect = (w * stage) // 4
            if first.get(stage) != expect:
                errs.append('type %s stage %d first reached at %r, expected %d'
                            % (k, stage, first.get(stage), expect))

    # 5. Every unit that can carry wood carries exactly one 100-unit load, so
    #    "one brave-load = 100" holds for the whole cast (0x496a6b).
    for k, v in doc['persons'].items():
        if v['wood_capacity'] not in (0, 100):
            errs.append('person %s wood_capacity %d, expected 0 or 100'
                        % (k, v['wood_capacity']))

    # 6. constant.dat flattens every CONV_* weight to 1, so at RUNTIME a
    #    warrior counts the same as a brave in the population total. The
    #    compiled table says 1/3/3/3/6 and reading it live is the trap this
    #    converter exists to close.
    for k, v in doc['persons'].items():
        if int(k) == 7:
            continue                      # the shaman is uncounted, CONV 0
        if v['conv'] not in (0, 1):
            errs.append('person %s conv %d — expected the flat 1' % (k, v['conv']))

    # 6b. THE TRAINING BIT, pinned against something the flags never state.
    #     `trains_units` (bit 0x01) must hold for exactly the types that have a
    #     unit subtype to train AND are not vehicle yards — the yards have a
    #     `trains` value too and are dispatched by their own bit. Five types
    #     qualify and five carry the bit; reading 0x20 for this instead
    #     selects the three dwellings and the guard tower, none of which
    #     trains anything.
    want_train = {k for k, v in b.items()
                  if v['trains'] and not v['vehicle_yard']}
    got_train = {k for k, v in b.items() if v['trains_units']}
    if want_train != got_train:
        errs.append('trains_units is %r, expected %r'
                    % (sorted(got_train, key=int), sorted(want_train, key=int)))
    # ...and the dwelling bit must hold for every breeder (a hut houses people
    # AND breeds), while no type carries both the dwelling and the trainer bit.
    for k, v in b.items():
        if v['breeds'] and not v['dwelling']:
            errs.append('type %s breeds but is not a dwelling' % k)
        if v['dwelling'] and v['trains_units']:
            errs.append('type %s is both a dwelling and a trainer' % k)

    # 6c. The loader's trainer-capacity step (0x49c50b) must have landed on
    #     exactly the five trainers, each now holding CONV of what it trains
    #     (1 after constant.dat); the compiled 5 must survive nowhere.
    cap_fix = sorted(p['index'] for p in doc['patches']
                     if p['table'] == 'building' and p['offset'] == 0x20)
    #     (The shrine, 9, trains braves and was compiled 1 already, so it is
    #     the one trainer with no patch row.)
    if cap_fix != [5, 6, 7, 8]:
        errs.append('trainer capacity fix-up hit %r, expected [5, 6, 7, 8]'
                    % cap_fix)
    for k in got_train:
        want = doc['persons'][str(b[k]['trains'])]['conv']
        if b[k]['capacity'] != want:
            errs.append('trainer %s capacity %d, expected CONV %d'
                        % (k, b[k]['capacity'], want))

    # 7. The twin build's COMPILED table must be byte-identical to ours. Note
    #    it has to be compared against `raw_compiled` where a patch moved a
    #    record — comparing the patched bytes would fail on every patched row
    #    and comparing lengths would pass on any garbage of the right size.
    if blob_soft is not None:
        secs = _sections(blob_soft)
        off = va_to_off(secs, BLDG_VA_SOFT)
        same = 0
        for i in range(BLDG_COUNT):
            row = doc['buildings'].get(str(i))
            if row is None:
                continue
            soft = blob_soft[off + i * BLDG_STRIDE: off + (i + 1) * BLDG_STRIDE]
            hard = bytes.fromhex(row.get('raw_compiled', row['raw']))
            if soft != hard:
                errs.append('twin record %d differs: %s vs %s'
                            % (i, soft.hex(), hard.hex()))
            else:
                same += 1
        if same == 0:
            errs.append('twin build compared 0 records — the check is vacuous')
    return errs


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    root = argv[1]
    out_dir = argv[2] if len(argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), '..', 'gamedata')
    exe = os.path.join(root, 'D3DPopTB.exe')
    if not os.path.exists(exe):
        print('no D3DPopTB.exe under %s — skipping building types' % root)
        return 0
    doc = extract(exe, root)
    soft = os.path.join(root, 'popTB.exe')
    blob_soft = open(soft, 'rb').read() if os.path.exists(soft) else None
    errs = self_check(doc, blob_soft)
    for e in errs:
        print('  SELF-CHECK FAILED: %s' % e)
    if errs:
        return 1

    os.makedirs(out_dir, exist_ok=True)
    bound = {
        'source': ('D3DPopTB.exe binding table @0x%08x stride %d, patched '
                   'from levels/constant.dat as the loader 0x49c1a0 does; '
                   'tools/convert_building_types.py' % (BIND_VA, BIND_STRIDE)),
        'constants': doc.pop('_bound'),
        'derived': doc.pop('_derived'),
    }
    bpath = os.path.join(out_dir, 'bound_constants.json')
    with open(bpath, 'w') as f:
        json.dump(bound, f, indent=1, sort_keys=True)
        f.write('\n')
    print('bound constants: %d names -> %s' % (len(bound['constants']), bpath))
    path = os.path.join(out_dir, 'building_types.json')
    with open(path, 'w') as f:
        json.dump(doc, f, indent=1, sort_keys=True)
        f.write('\n')
    print('building types: %d buildings, %d persons, %d load-time patches -> %s'
          % (len(doc['buildings']), len(doc['persons']), len(doc['patches']),
             path))
    for k in sorted(doc['buildings'], key=int):
        v = doc['buildings'][k]
        extra = ''
        if v['breeds']:
            extra = '  breeds every %d, pop +%d' % (v['sprog_time'],
                                                    v['pop_value'])
        print('  %2s %-26s wood %4d  crew %2d  cap %d  stomp %2d%s'
              % (k, v.get('name', ''), v['wood'], v['crew_max'], v['capacity'],
                 v['stomp_step'], extra))
    for p in doc['patches']:
        if p['table'] == 'building' and p['offset'] in (0x3c, 0x1a):
            print('  patch %-22s %s[%d]+0x%02x  %d -> %d'
                  % (p['constant'], p['table'], p['index'], p['offset'],
                     p['compiled'], p['runtime']))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
