#!/usr/bin/env python3
"""Export the person COMMAND table and the action-cursor animations from
D3DPopTB.exe into gamedata/commands.json.

    tools/convert_commands.py <extracted-game-dir> [out-dir]

Decoded 2026-10-04 (docs/engine/decodes/pointer_actions.md §4, §6). Command
records are 22 bytes, 35 of them (types 0..0x22); the fields the cursor and
the chooser read, per type t:

    0x5a7db9 + 22t  u16  ORDER ICON, an hfx0-0 sprite id   (0x436a40, 0x436b0d)
    0x5a7dbd + 22t  u16  cursor animation index          (0x524e5f)
    0x5a7dc1 + 22t  u8   drag-area min, cells            (0x4adaec)
    0x5a7dc2 + 22t  u8   drag-area max, cells            (0x4adade)
    0x5a7dc3 + 22t  u8   combat engage mode              (docs/engine/combat.md)
    0x5a7dc4 + 22t  u32  person-subtype mask             (FUN_00437750)
    0x5a7dc8 + 22t  s8   refusal-slash x offset          (0x525021)
    0x5a7dc9 + 22t  s8   refusal-slash y offset          (0x525028)
    0x5a7dca + 22t  u32  command flags                   (0x438167)

The order icon is what a person's info popup draws for each command he holds
(popTB FUN_0047bf20 builds the list: the current command `+0x9b`, then up to
seven queued `+0x8b[(+0xa6 + i) & 7]`; docs/formats/building-info-popup.md
§7.4). Two overrides live in that routine, not in the table: type 7 with the
record's byte +1 bit 3 set draws hfx 37 instead, and type 0x16 whose target is
a category-4 thing of subtype 1 or 2 draws hfx 32 (board BOAT) instead of 31
(board BALLOON). Both builds hold the same 35 icons.

The animation table at 0x5add60 is 16 records of {s16 first POINT0-0 sprite,
u8 frame count, u8 pingpong}.

Self-check: no constant.dat binding (table 0x5aa5f0) may target these bytes —
a patched field would make the compiled value a lie (CLAUDE.md, the
HUT1_SPROG_TIME entry) — and the anims must agree with pointer-and-markers.md's
independently transcribed table.
"""
import json
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from convert_building_types import _sections, va_to_off, read_bindings  # noqa: E402

CMD_BASE = 0x5a7db0          # record t starts here + 22t (fields at +0x0d..+0x1d)
CMD_STRIDE = 22
CMD_COUNT = 0x23
ANIM_VA = 0x5add60
ANIM_COUNT = 16
# docs/formats/pointer-and-markers.md "Action cursors": the table as first read.
EXPECTED_ANIMS = [(80, 4, 0), (84, 6, 0), (90, 4, 0), (94, 6, 0), (148, 4, 1),
                  (100, 6, 0), (106, 6, 0), (112, 4, 0), (116, 4, 0),
                  (120, 6, 0), (126, 6, 1), (132, 6, 1), (138, 6, 0),
                  (144, 4, 0), (152, 4, 1), (30, 4, 0)]


def extract(exe_path):
    blob = open(exe_path, 'rb').read()
    secs = _sections(blob)

    def rd(va, fmt):
        return struct.unpack_from(fmt, blob, va_to_off(secs, va))[0]

    cmds = []
    for t in range(CMD_COUNT):
        r = CMD_BASE + CMD_STRIDE * t
        cmds.append({
            'type': t,
            # +0x08 = 0x5a7db8 + 22t: FUN_004513e0's status class by command
            # (0 none, 4 busy; docs/formats/panel-layout.md).
            'census': rd(r + 0x08, '<B'),
            'icon': rd(r + 0x09, '<H'),
            'anim': rd(r + 0x0d, '<H'),
            'area_min': rd(r + 0x11, '<B'),
            'area_max': rd(r + 0x12, '<B'),
            'engage': rd(r + 0x13, '<B'),
            'mask': rd(r + 0x14, '<I'),
            'slash': [rd(r + 0x18, '<b'), rd(r + 0x19, '<b')],
            'flags': rd(r + 0x1a, '<I'),
        })
    anims = []
    for a in range(ANIM_COUNT):
        r = ANIM_VA + 4 * a
        anims.append({'first': rd(r, '<h'), 'count': rd(r + 2, '<B'),
                      'pingpong': rd(r + 3, '<B') != 0})

    errs = []
    lo, hi = CMD_BASE, CMD_BASE + CMD_STRIDE * CMD_COUNT + 0x1e
    for b in read_bindings(blob, secs):
        if lo <= b['addr'] < hi or ANIM_VA <= b['addr'] < ANIM_VA + 4 * ANIM_COUNT:
            errs.append('binding %s patches 0x%x at load' % (b['name'], b['addr']))
    got = [(a['first'], a['count'], int(a['pingpong'])) for a in anims]
    if got != EXPECTED_ANIMS:
        errs.append('anim table %s disagrees with pointer-and-markers.md %s'
                    % (got, EXPECTED_ANIMS))
    # The move order's icon is the two-arrow glyph the playtester filmed on 1.02
    # (docs/observed-behaviours.md, "A person's popup shows his current
    # ORDER"), and every icon is one of the fifteen order glyphs hfx 25..39.
    if cmds[3]['icon'] != 25:
        errs.append('command 3 (move) icon %d, expected 25' % cmds[3]['icon'])
    for c in cmds:
        if not 25 <= c['icon'] <= 39:
            errs.append('command 0x%x icon %d outside hfx 25..39'
                        % (c['type'], c['icon']))
    for c in cmds:
        if c['anim'] >= ANIM_COUNT:
            errs.append('command 0x%x anim %d out of range' % (c['type'], c['anim']))
    doc = {
        'source': 'D3DPopTB.exe 0x5a7db0 (35 x 22-byte command records), '
                  '0x5add60 (16 cursor anims)',
        'note': 'docs/engine/decodes/pointer_actions.md; regenerate with '
                'tools/convert_commands.py, never hand-edit (CLAUDE.md rule 3)',
        'commands': cmds,
        'cursor_anims': anims,
        'refused_sprite_hfx': 589,
    }
    return doc, errs


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    root = argv[1]
    out_dir = argv[2] if len(argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), '..', 'gamedata')
    exe = os.path.join(root, 'D3DPopTB.exe')
    if not os.path.exists(exe):
        print('no D3DPopTB.exe under %s — skipping commands' % root)
        return 0
    doc, errs = extract(exe)
    for e in errs:
        print('  SELF-CHECK FAILED: %s' % e)
    if errs:
        return 1
    os.makedirs(out_dir, exist_ok=True)
    path = os.path.join(out_dir, 'commands.json')
    with open(path, 'w') as f:
        json.dump(doc, f, indent=1, sort_keys=True)
        f.write('\n')
    print('commands: %d records, %d cursor anims -> %s'
          % (len(doc['commands']), len(doc['cursor_anims']), path))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
