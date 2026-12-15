#!/usr/bin/env python3
"""Extract the engine's own spell table from D3DPopTB.exe -> gamedata/spells.json.

    tools/convert_spell_table.py <path-to-extracted-game> [gamedata-dir]

`0x5a80d0` holds 22 records of 62 bytes, one per `M_SPELL` id 0..21. The
engine's level-init loop at `0x42cac1` walks it from `0x5a80d0` to `0x5a85e6`
inclusive in steps of 0x3e, passing the record INDEX as the spell id to
`0x4c2c60` — so the table's index IS the id, and there are exactly 22 of them
because `M_SPELL` stops at 21.

Fields decoded here, with the evidence for each in docs/formats/level-hdr-masks.md:

    +0   u16  class: 0 = not in the game, 1 = standard, 2 = guest spell
    +2   u16  1 only for Ghost Army
    +4   u32  THE MANA COST. Strictly increasing over ids 1..16, 999999 for all
              three guest spells. DECODED 2026-08-04: the affordability
              predicate at 0x004c28a0 compares it directly against the player's
              mana pool (`player[+0x94d] < spellrec[+0x04]` refuses the cast).
              It disagrees with the popre wiki's published figures (Blast 18000
              vs 10000, Lightning 27000 vs 80000) and the wiki's numbers appear
              nowhere in D3DPopTB.exe or levels/constant.dat — the engine's
              comparison settles which source is wrong, and it is the wiki.
              The JSON key stays `value` for compatibility with existing
              consumers; the field it holds is the cost. Spend it.
    +8   u16  the id again
    +12  u16  POINT0-0 sprite index — the ARMED-SPELL CURSOR glyph (its only
              reader is the cursor, 0x00525081; the panel takes its glyph
              from element +0x4f — docs/formats/spell-cursors.md)
    +16  s16  } THE PANEL TILE GLYPHS, hfx0-0 ids — `tile_glyph` [rest, dim, lit].
    +18  s16  } D3DPopTB's spell-tile paint FUN_0049daf0 (0x49deb1..0x49df06)
    +20  s16  } picks: +16 (purple, resting); +18 (gold, the "engraved" look)
              when the gadget is disabled, or when the spell's charging is
              switched OFF and no charge is held; +20 (white) while the tile is
              hovered or pressed (gadget +0x18 / +0x1c). The three series are
              354/372/390 + k — and Magical Shield, whose panel glyph
              panel-layout.md had UNRESOLVED, is 408/409/410.
    +60  u8   cursor refusal-slash x offset } unsigned: hfx 589 goes at
    +61  u8   cursor refusal-slash y offset } (mx + x, my + y - 16), 0x5251e3
    +45  u8   MAX CHARGES — the cap the leaky-bucket spell rate limiter gates
              on. Read by `0x004c2d50`, whose result is compared against the
              per-player `used` byte at `player + spell*4 + 0x53e` in all three
              gates (`0x004f2100` `cmp ecx,eax ; jl allow`) and against the
              per-player one-off charge nibble `0x004c2b40` returns in four of
              its seven relative callers. 4 for every spell but Convert and
              Armageddon, which are 1.
    +46  u8   non-zero only for the three land spells — AND it is the SAME
              QUANTITY as +45 for a different phase: `0x004c2d50` opens
              `test byte [0x89d17c], 0x20` and returns +46 instead of +45 when
              that bit is on, so during the multiplayer land-shaping phase the
              max-charges cap is 5 for Erosion / Land Bridge / Flatten and
              **0** — uncastable — for everything else. Two readings of one
              byte that agree, which is why `land_spell` survives beside it.
    +53  u8   THE SPELL-CAST ALERT. Non-zero: an enemy casting this spell
              posts a type-4 message (docs/engine/messages.md "Alerts"). Read
              at 0x004c1851 — the tail of the spell thing's create
              FUN_004c14c0, `cmp byte [eax+0x5a8105], 0` — and at 0x004c324b
              (FUN_004c3230, the direct-cast command 0x84's twin). Set for
              Lightning, Tornado, Swarm, Hypnotism, Firestorm and the seven
              land spells 10..16; clear for Blast, Invisibility, Ghost Army,
              Convert, Armageddon, Shield, Bloodlust, Teleport and cut Burn.
              `cast_alert`. DECODED, and held to the exe's own execution by
              the `spell_alert` oracle fixture.
    +54  s16  that alert's LIFETIME in game turns: FUN_00430f70 copies it to
              msg+0x10 (`movsx eax, word [eax+0x5a8106]` at 0x00430fa7) when
              the message type is timed (type 4 is). 120 / 240 / 360 / 720;
              zero exactly where +53 is. `cast_alert_life`.
              Neither byte is in constant.dat's binding table, so the compiled
              value IS the runtime one — the self-check below proves that
              rather than assuming it.

This is a converter, not an analysis: it writes gamedata/spells.json, which is
committed, so a clean checkout has the spell ids, glyph indices and class flags
with no conversion step. Nothing here is hand-edited (CLAUDE.md rule 3).
"""

import json
import os
import struct
import sys

TABLE_VA = 0x5a80d0
STRIDE = 62
COUNT = 22

# M_SPELL ids. Source: pop.h via tools/symbols.json's cost block
# (docs/formats/game-constants.md) — an external reference, not our decode.
NAMES = {
    1: 'Burn', 2: 'Blast', 3: 'Lightning', 4: 'Tornado', 5: 'Swarm',
    6: 'Invisibility', 7: 'Hypnotism', 8: 'Firestorm', 9: 'Ghost Army',
    10: 'Erosion', 11: 'Swamp', 12: 'Land Bridge', 13: 'Angel Of Death',
    14: 'Earthquake', 15: 'Flatten', 16: 'Volcano', 17: 'Convert',
    18: 'Armageddon', 19: 'Magical Shield', 20: 'Bloodlust', 21: 'Teleport',
}

# tools/convert_ui.py's POINT0-0 icon names. The playtester named indices 42-57 from the
# rendered sprites on 2026-07-27, and 38/39/40/41 separately; nothing in this
# repo had ever read the engine table, so the agreement below is a real
# cross-check rather than a restatement.
ICON_NAMES = {
    38: 'spell_bloodlust', 39: 'spell_shield', 40: 'spell_armageddon',
    41: 'spell_blast', 42: 'spell_convert', 43: 'spell_ghostarmy',
    44: 'spell_tornado', 45: 'spell_invis', 46: 'spell_swarm',
    47: 'spell_hypno', 48: 'spell_landbridge', 49: 'spell_lightning',
    50: 'spell_erode', 51: 'spell_flatten', 52: 'spell_quake',
    53: 'spell_swamp', 54: 'spell_firestorm', 55: 'spell_aod',
    56: 'spell_volcano', 57: 'spell_teleport',
    # Records 23..30 (the Forge World / LSME landscape spells), 2026-10-21.
    156: 'spell_hill', 157: 'spell_valley', 158: 'spell_raise',
    159: 'spell_lower', 160: 'spell_wildmen', 161: 'spell_trees',
}

CLASS_NAME = {0: 'absent', 1: 'standard', 2: 'guest'}


def _sections(exe_bytes):
    """Minimal PE section table walk — no pefile on this machine."""
    pe_off = struct.unpack_from('<I', exe_bytes, 0x3c)[0]
    assert exe_bytes[pe_off:pe_off + 4] == b'PE\0\0', 'not a PE file'
    n_sec = struct.unpack_from('<H', exe_bytes, pe_off + 6)[0]
    opt_size = struct.unpack_from('<H', exe_bytes, pe_off + 20)[0]
    image_base = struct.unpack_from('<I', exe_bytes, pe_off + 24 + 28)[0]
    tab = pe_off + 24 + opt_size
    out = []
    for i in range(n_sec):
        e = tab + i * 40
        vsize, vaddr, rsize, raddr = struct.unpack_from('<4I', exe_bytes, e + 8)
        out.append((image_base + vaddr, max(vsize, rsize), raddr, rsize))
    return out


def va_to_off(secs, va):
    for base, size, raddr, rsize in secs:
        if base <= va < base + size:
            off = raddr + (va - base)
            return off
    raise ValueError('VA %08x is not in any section' % va)


def extract(exe_path):
    with open(exe_path, 'rb') as f:
        blob = f.read()
    secs = _sections(blob)
    off = va_to_off(secs, TABLE_VA)
    rows = []
    for i in range(COUNT):
        e = blob[off + i * STRIDE:off + (i + 1) * STRIDE]
        cls, ghost = struct.unpack_from('<2H', e, 0)
        value = struct.unpack_from('<I', e, 4)[0]
        echo_id = struct.unpack_from('<H', e, 8)[0]
        icon = struct.unpack_from('<H', e, 12)[0]
        charges = e[45]
        land = e[46]
        glyphs = list(struct.unpack_from('<3h', e, 0x10))
        refuse_x = e[0x3c]
        refuse_y = e[0x3d]
        alert = e[0x35]
        alert_life = struct.unpack_from('<h', e, 0x36)[0]
        rows.append({
            'id': i,
            'name': NAMES.get(i, ''),
            'class': cls,
            'class_name': CLASS_NAME.get(cls, '?'),
            'multiplayer_flag': ghost,
            'value': value,
            'id_echo': echo_id,
            'icon': icon,
            'icon_name': ICON_NAMES.get(icon, ''),
            'max_charges': charges,
            'max_charges_land_phase': land,
            'land_spell': land != 0,
            'cursor_refuse_x': refuse_x,
            'cursor_refuse_y': refuse_y,
            'tile_glyph': glyphs,
            'cast_alert': alert,
            'cast_alert_life': alert_life,
        })
    return rows


def extract_forge(exe_path):
    """Records 22..30 of the same table (the table runs on past the 22 M_SPELL
    ids; 23..30 are the Forge World landscape spells, spell-damage.md). Class 0,
    so they are not spells the panel offers, but each carries its cursor glyph
    (+0x0c), panel tile glyphs (+0x10), tooltip id (+0x18, lang00) and the same
    charge bytes. Record 22 is empty; 28 and 29 carry an id and nothing else.
    DECODED 2026-10-21 (spell-cursors.md, D1 sweep 3): every icon is read from
    here, not chosen."""
    with open(exe_path, 'rb') as f:
        blob = f.read()
    secs = _sections(blob)
    off = va_to_off(secs, TABLE_VA)
    rows = []
    for i in range(COUNT, 31):
        e = blob[off + i * STRIDE:off + (i + 1) * STRIDE]
        icon = struct.unpack_from('<H', e, 12)[0]
        rows.append({
            'id': i,
            'class': struct.unpack_from('<H', e, 0)[0],
            'id_echo': struct.unpack_from('<H', e, 8)[0],
            'icon': icon,
            'icon_name': ICON_NAMES.get(icon, ''),
            'tile_glyph': list(struct.unpack_from('<3h', e, 0x10)),
            'tooltip_a': struct.unpack_from('<H', e, 0x16)[0],
            'tooltip': struct.unpack_from('<H', e, 0x18)[0],
            'max_charges': e[45],
            'max_charges_land_phase': e[46],
        })
    return rows


def bound_fields(exe_path):
    """(record, offset) pairs of this table that constant.dat's binding table
    patches at load — the loader overwrites those, so a field read here is the
    RUNTIME value only if it is absent from this set (CLAUDE.md, "A compiled
    table is not the runtime table")."""
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import convert_building_types as cbt
    blob = open(exe_path, 'rb').read()
    out = set()
    for b in cbt.read_bindings(blob, cbt._sections(blob)):
        # The table runs on past the 22 spells (records 23..30 are the LSME
        # brushes, spell-damage.md), so the whole 31-record span is checked.
        if TABLE_VA <= b['addr'] < TABLE_VA + STRIDE * 31:
            idx, off = divmod(b['addr'] - TABLE_VA, STRIDE)
            for k in range(b['size']):
                out.add((idx, off + k))
    return out


def self_check(rows, bound=None):
    """Assertions that make a mis-read table fail loudly rather than quietly."""
    errs = []
    for r in rows[1:]:
        if r['id_echo'] != r['id']:
            errs.append('record %d carries id %d at +8' % (r['id'], r['id_echo']))
    # The five spells with no panel slot, from lang00.dat's 20-name editor
    # list minus M_SPELL's 21: Burn, Ghost Army, Armageddon, Bloodlust,
    # Teleport. The table flags exactly those, via two different fields.
    flagged = set(r['id'] for r in rows[1:]
                  if r['class'] != 1 or r['multiplayer_flag'])
    if flagged != {1, 9, 18, 20, 21}:
        errs.append('non-standard spells are %s, expected {1,9,18,20,21}'
                    % sorted(flagged))
    land = set(r['id'] for r in rows if r['land_spell'])
    if land != {10, 12, 15}:
        errs.append('land spells are %s, expected {10,12,15} '
                    '(Erosion, Land Bridge, Flatten)' % sorted(land))
    # +45, the bucket gate's cap. Two states and nothing else: 4 everywhere,
    # 1 for the two spells that are meant to be once-in-a-while (Convert,
    # Armageddon). Record 0 is the not-a-spell slot and is 0.
    charges = {}
    for r in rows:
        charges.setdefault(r['max_charges'], []).append(r['id'])
    if sorted(charges) != [0, 1, 4] or charges[0] != [0] or charges[1] != [17, 18]:
        errs.append('max_charges (+45) buckets are %s, expected '
                    '{0:[0], 1:[17,18], 4:the rest}'
                    % {k: v for k, v in sorted(charges.items())})
    # +46 is the same field for the land-shaping phase, so the three spells it
    # allows must be exactly the three `land_spell` names.
    phase = set(r['id'] for r in rows if r['max_charges_land_phase'])
    if phase != land:
        errs.append('+46 is non-zero for %s but land_spell says %s — the two '
                    'readings of one byte disagree' % (sorted(phase), sorted(land)))
    vals = [r['value'] for r in rows[1:17]]
    if vals != sorted(vals) or len(set(vals)) != len(vals):
        errs.append('+4 is not strictly increasing over ids 1..16: %s' % vals)
    # 20 named glyphs, 20 spells that own one. Burn is cut and has none, so it
    # shares Blast's index.
    agree = sum(1 for r in rows[1:]
                if r['icon_name'] and r['icon_name'][6:] and
                r['icon_name'] == ICON_NAMES.get(r['icon'], ''))
    if agree != 21:
        errs.append('only %d/21 records resolve to a named POINT0-0 glyph' % agree)
    # The refusal offsets exist to CENTRE the shared 23x22 slash on each glyph
    # (spell-cursors.md): every live spell's offset is non-zero, small, and
    # Burn (cut, record 1) is the one with none.
    live = [r for r in rows[2:]]
    odd = [r['id'] for r in live
           if not (8 <= r['cursor_refuse_x'] <= 20 and 6 <= r['cursor_refuse_y'] <= 12)]
    if odd or rows[1]['cursor_refuse_x'] or rows[1]['cursor_refuse_y']:
        errs.append('cursor refuse offsets out of the centring band for %s' % odd)
    # The tile glyphs come in three colour states of one picture, so each
    # spell's triple must step by exactly 18 (354/372/390 + k) or 1 (the
    # Shield/Bloodlust trio at 408..413 that HFX_Defs.h never listed).
    bad = [r['id'] for r in rows[1:]
           if not (r['tile_glyph'][1] - r['tile_glyph'][0] == r['tile_glyph'][2] - r['tile_glyph'][1]
                   in (1, 18))]
    if bad:
        errs.append('tile_glyph triples do not step 18 (or 1) for %s' % bad)
    # +53 / +54, the cast alert and its life. The life only means something
    # when the alert fires, and the table agrees: it is zero exactly where
    # +53 is, and a positive whole number of 120-turn units where it is not.
    odd = [r['id'] for r in rows
           if (r['cast_alert'] != 0) != (r['cast_alert_life'] != 0)
           or r['cast_alert_life'] < 0 or r['cast_alert_life'] % 120]
    if odd:
        errs.append('cast_alert (+53) and its life (+54) disagree for %s' % odd)
    if bound is not None:
        hit = sorted(set((i, k) for i, k in bound if k in (0x35, 0x36, 0x37)))
        if hit:
            errs.append('constant.dat patches the cast-alert bytes %s — read '
                        'the runtime value, not the compiled one' % hit)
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
        print('no D3DPopTB.exe under %s — skipping spell table' % root)
        return 0
    rows = extract(exe)
    errs = self_check(rows, bound_fields(exe))
    for e in errs:
        print('  SELF-CHECK FAILED: %s' % e)
    if errs:
        return 1
    forge = extract_forge(exe)
    named = {r['id']: r['icon_name'] for r in forge if r['icon']}
    if named != {23: 'spell_hill', 24: 'spell_raise', 25: 'spell_valley',
                 26: 'spell_lower', 27: 'spell_trees', 30: 'spell_wildmen'}:
        print('  SELF-CHECK FAILED: forge record glyphs are %s' % named)
        return 1
    os.makedirs(out_dir, exist_ok=True)
    path = os.path.join(out_dir, 'spells.json')
    with open(path, 'w') as f:
        json.dump({
            'source': 'D3DPopTB.exe @ 0x%08x, %d records of %d bytes'
                      % (TABLE_VA, COUNT, STRIDE),
            'spells': rows,
            'forge_records': forge,
        }, f, indent=1, sort_keys=True)
    print('spell table: %d records -> %s' % (len(rows), path))
    for r in rows[1:]:
        print('  %2d %-16s %-9s value %7d  glyph %2d %-18s%s%s'
              % (r['id'], r['name'], r['class_name'], r['value'], r['icon'],
                 r['icon_name'], '  LAND' if r['land_spell'] else '',
                 '  ALERT %d' % r['cast_alert_life'] if r['cast_alert'] else ''))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
