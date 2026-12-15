#!/usr/bin/env python3
"""Extract the in-game MESSAGE system's tables -> gamedata/messages.json, and the
shipped string table -> gamedata/lang00.json.

    tools/convert_messages.py <path-to-extracted-game> [gamedata-dir]

Everything here is read out of the shipped files; nothing is typed in. The
decode, address by address, is docs/engine/messages.md.

  * `language/lang00.dat` — UTF-16LE, NUL-separated. Written out WHOLE, split on
    every NUL with the empties kept, because that split is the engine's own
    index: the string-pointer table at D3DPopTB `0x00972ba8` is indexed with
    exactly these positions (`(&DAT_00972ba8)[id]`, the dialog draw at
    `0x005259e4`). 587 is "You don't have enough Mana...", 611 the level-1
    "I have created my Reincarnation Site...". docs/formats/text-data.md.

  * the MESSAGE TYPE table, D3DPopTB `0x0059caf8`, 28-byte records indexed by
    message type 1..9 (record 0 is empty). Read by the creator `0x00430bd0`,
    the icon physics `0x00431c40`, the icon draw `0x0049f9c0` and the hover
    tooltip `0x00432210`:

        +0x00 u16  lifetime in game turns, copied to msg+0x10 (0 = never ages out)
        +0x02 s16  bounce: the 8.8 factor a landing icon's speed is scaled by
        +0x04 s32  fall speed in 1/480ths of the screen: (v << 16) / 480 is the
                   base speed, plus rand % (base / 2)
        +0x08 s16  icon height in 1/480ths of the screen
        +0x0a u8   list group (1 for every type; 0x00431a80 sorts by it)
        +0x0b u8   how many of this type may be live at once (0 = unlimited);
                   one more evicts the oldest of the type
        +0x0c u8   the character an icon of kind 1 prints: `sprintf("%c")`
                   at 0x0049fce9 (only type 7, the return zoom: 'R')
        +0x0d s32  icon kind: 3 = a sprite (+0x11/+0x13), 2 = the spell's own
                   glyph (spell table +0x10/+0x14), 1 = the +0x0c character
        +0x11 s16  hfx0-0 icon sprite, resting
        +0x13 s16  hfx0-0 icon sprite, opened/pressed
        +0x15 s16  lang00 tooltip for the icon (954 Narrative .. 960 Return Zoom)
        +0x17 u8   battle sub-kind (1/2/3 for types 5/8/9) — the alert dedup key
        +0x18 u32  initial flags, copied to msg+0x21

  * the SCRIPT TEXT table, D3DPopTB `0x005ae310`: one u16 lang00 id per index,
    used by CREATE_MSG_NARRATIVE/OBJECTIVE/INFORMATION(_ZOOM) and OPEN_DIALOG
    (`mov ax, [eax*2 + 0x5ae310]` at `0x0048de98`/`0x0048deed`/`0x0048df42`/
    `0x00491152`/`0x0048d41e`). 156 entries: index 156 is the START of a
    different table (0x005ae448, its own reader at 0x0049187c), and the
    campaign scripts never pass more than 150.

  * the HELP-TOOLTIP id tables FUN_004f0f90 reads by thing subtype: persons
    `0x005a7060` stride 50 (+0 own, +2 enemy), buildings `0x005a722c` stride
    0x4c (the building type record's +4/+6), scenery `0x005a79b2` stride 24,
    vehicles `0x005a793e` stride 23. Truncated where the tables end (person
    0..8, building 0..19, scenery 0..19, vehicle 0..4).

  * the two tooltip-bar fill colours: palette index 0x98 (help tips,
    `mov al, 0x98` at 0x0044a9e8) and the engine's NAMED red (error tips,
    `[0x0089c6f6]`, resolved per palette by FUN_00450fc0 — the nearest entry to
    (255,0,0); docs/formats/building-info-popup.md §7).

  * the UNDISCOVERED WORLDS strings, when the game directory has the expansion
    (`D3DPopTBUW.exe` + `language/lang00UW.dat`) -> gamedata/lang00UW.json and
    messages.json `script_text_uw`. docs/formats/text-data.md "lang00UW.dat".
    The UW exe loads BOTH language files at start-up (0x004908b5: `lang%02d.dat`
    into 1318 pointers at 0x00aa0ad0, then `lang%02dUW.dat` into 45 pointers
    at 0x00aa0958, same loader 0x004905e0). Its script text table
    (0x005b1228) is the base game's 156 entries followed by 156..173 =
    5026..5043 and two zero slots (the next table, read at 0x00481dcc, starts
    at 0x005b1388 = entry 176). A text id is resolved by FUN_004b6480 (and
    inline at 0x004b6249 in the box draw): `id < 5000 ? lang[id] :
    langUW[id - 5000]`, so script index 156 shows lang00UW string 26.

Nothing in gamedata/ is hand-edited (CLAUDE.md rule 3).
"""

import json
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import load_palette  # noqa: E402

TYPES_VA = 0x59caf8
TYPE_STRIDE = 28
TYPE_COUNT = 10           # 0 (empty) + types 1..9

SCRIPT_TEXT_VA = 0x5ae310
SCRIPT_TEXT_COUNT = 156   # 0x5ae448 starts the next table

HELP_FILL_INDEX = 0x98    # 0x0044a9e8

# D3DPopTBUW.exe (the Undiscovered Worlds build).
UW_SCRIPT_TEXT_VA = 0x5b1228
UW_SCRIPT_TEXT_COUNT = 176    # 0x5b1388 (read at 0x481dcc) starts the next table
UW_STRING_BASE = 5000         # FUN_004b6480: `cmp eax, 0x1388 ; jge` -> UW table
UW_LANG_COUNT = 45            # `push 0x2d` at 0x0049090e: pointers the loader fills

# The help-tooltip id tables FUN_004f0f90 indexes by the thing's subtype — a
# lang00 id for your own thing and one ("%s Brave.") for an enemy's.
PERSON_TIP_VA, PERSON_TIP_STRIDE, PERSON_TIP_COUNT = 0x5a7060, 50, 9
BUILDING_TIP_VA, BUILDING_TIP_STRIDE, BUILDING_TIP_COUNT = 0x5a722c, 0x4c, 20
SCENERY_TIP_VA, SCENERY_TIP_STRIDE, SCENERY_TIP_COUNT = 0x5a79b2, 24, 20
VEHICLE_TIP_VA, VEHICLE_TIP_STRIDE, VEHICLE_TIP_COUNT = 0x5a793e, 23, 5


def _sections(blob):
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


def _read(blob, secs, va, n):
    for base, size, raddr, _rsize in secs:
        if base <= va < base + size:
            off = raddr + (va - base)
            return blob[off:off + n]
    raise ValueError('VA %08x is not in any section' % va)


def read_types(blob, secs):
    raw = _read(blob, secs, TYPES_VA, TYPE_STRIDE * TYPE_COUNT)
    rows = []
    for t in range(TYPE_COUNT):
        r = raw[t * TYPE_STRIDE:(t + 1) * TYPE_STRIDE]
        rows.append({
            'type': t,
            'life': struct.unpack_from('<H', r, 0x00)[0],
            'bounce': struct.unpack_from('<h', r, 0x02)[0],
            'fall_speed': struct.unpack_from('<i', r, 0x04)[0],
            'height': struct.unpack_from('<h', r, 0x08)[0],
            'group': r[0x0a],
            'max_live': r[0x0b],
            'byte_0c': r[0x0c],
            'icon_kind': struct.unpack_from('<i', r, 0x0d)[0],
            'sprite': struct.unpack_from('<h', r, 0x11)[0],
            'sprite_open': struct.unpack_from('<h', r, 0x13)[0],
            'tooltip': struct.unpack_from('<h', r, 0x15)[0],
            'subkind': r[0x17],
            'flags': struct.unpack_from('<I', r, 0x18)[0],
        })
    return rows


def read_script_text(blob, secs, va=SCRIPT_TEXT_VA, count=SCRIPT_TEXT_COUNT):
    raw = _read(blob, secs, va, 2 * count)
    return list(struct.unpack('<%dH' % count, raw))


def read_uw_script_text(blob, secs, base_text):
    """The UW exe's table. Its first 156 entries must equal the base game's —
    a check the bytes could fail, and the reason one table serves both sets of
    levels below 156."""
    text = read_script_text(blob, secs, UW_SCRIPT_TEXT_VA, UW_SCRIPT_TEXT_COUNT)
    assert text[:SCRIPT_TEXT_COUNT] == base_text, \
        'UW script text 0..155 differs from the base table'
    return text


def read_tips(blob, secs, va, stride, count, pair):
    out = []
    for i in range(count):
        r = _read(blob, secs, va + i * stride, 4 if pair else 2)
        out.append(list(struct.unpack('<2h', r)) if pair
                   else struct.unpack('<h', r)[0])
    return out


def read_lang(path):
    with open(path, 'rb') as f:
        text = f.read().decode('utf-16-le', errors='replace')
    return text.split('\x00')


def nearest(pal, rgb):
    """FUN_0050f7f0 as docs/formats/building-info-popup.md §7 records it: the
    first entry of least squared distance, ties by least L1 then least
    2R^2+2G^2+B^2; entries 254/255 are forced black for the search."""
    best, key = 0, None
    for i, c in enumerate(pal):
        if i in (254, 255):
            c = (0, 0, 0)
        d = [c[k] - rgb[k] for k in range(3)]
        k = (sum(x * x for x in d), sum(abs(x) for x in d),
             2 * d[0] * d[0] + 2 * d[1] * d[1] + d[2] * d[2])
        if key is None or k < key:
            best, key = i, k
    return best


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), '..', 'gamedata')
    out = os.path.abspath(out)
    os.makedirs(out, exist_ok=True)

    exe = os.path.join(game, 'D3DPopTB.exe')
    with open(exe, 'rb') as f:
        blob = f.read()
    secs = _sections(blob)

    strings = read_lang(os.path.join(game, 'language', 'lang00.dat'))
    with open(os.path.join(out, 'lang00.json'), 'w', encoding='utf-8') as f:
        json.dump({
            'source': 'language/lang00.dat (UTF-16LE, NUL-separated; index = '
                      'position in the split with empties kept, the engine\'s '
                      'own id — pointer table D3DPopTB 0x00972ba8)',
            'count': len(strings),
            'strings': strings,
        }, f, ensure_ascii=False, indent=0)
        f.write('\n')

    uw_exe = os.path.join(game, 'D3DPopTBUW.exe')
    uw_lang = os.path.join(game, 'language', 'lang00UW.dat')
    uw_text = None
    if os.path.exists(uw_exe) and os.path.exists(uw_lang):
        with open(uw_exe, 'rb') as f:
            uw_blob = f.read()
        uw_text = read_uw_script_text(uw_blob, _sections(uw_blob),
                                      read_script_text(blob, secs))
        uw_strings = read_lang(uw_lang)
        with open(os.path.join(out, 'lang00UW.json'), 'w', encoding='utf-8') as f:
            json.dump({
                'source': 'language/lang00UW.dat (UTF-16LE, NUL-separated, no '
                          'BOM; index = position in the split with empties '
                          'kept). D3DPopTBUW.exe loads the first %d into the '
                          'pointer table 0x00aa0958 (0x0049090e); text id '
                          '%d + n is string n (FUN_004b6480)'
                          % (UW_LANG_COUNT, UW_STRING_BASE),
                'id_base': UW_STRING_BASE,
                'loaded_count': UW_LANG_COUNT,
                'count': len(uw_strings),
                'strings': uw_strings,
            }, f, ensure_ascii=False, indent=0)
            f.write('\n')
    else:
        print('no D3DPopTBUW.exe + language/lang00UW.dat: UW texts skipped')

    pal = load_palette(os.path.join(game, 'data', 'pal0-0.dat'))
    red = nearest(pal, (255, 0, 0))
    doc = {
        'source': 'D3DPopTB.exe — docs/engine/messages.md',
        'types_va': '0x%08x' % TYPES_VA,
        'types': read_types(blob, secs),
        'script_text_va': '0x%08x' % SCRIPT_TEXT_VA,
        'script_text': read_script_text(blob, secs),
        'uw_string_base': UW_STRING_BASE,
        'thing_tips': {
            'person': read_tips(blob, secs, PERSON_TIP_VA, PERSON_TIP_STRIDE,
                                PERSON_TIP_COUNT, True),
            'building': read_tips(blob, secs, BUILDING_TIP_VA,
                                  BUILDING_TIP_STRIDE, BUILDING_TIP_COUNT, True),
            'scenery': read_tips(blob, secs, SCENERY_TIP_VA, SCENERY_TIP_STRIDE,
                                 SCENERY_TIP_COUNT, False),
            'vehicle': read_tips(blob, secs, VEHICLE_TIP_VA, VEHICLE_TIP_STRIDE,
                                 VEHICLE_TIP_COUNT, False),
        },
        'tooltip': {
            'help_fill_index': HELP_FILL_INDEX,
            'help_fill_rgb': list(pal[HELP_FILL_INDEX]),
            'error_fill_index': red,
            'error_fill_rgb': list(pal[red]),
            'palette': 'data/pal0-0.dat',
        },
    }
    if uw_text is not None:
        doc['script_text_uw_va'] = '0x%08x' % UW_SCRIPT_TEXT_VA
        doc['script_text_uw'] = uw_text
    with open(os.path.join(out, 'messages.json'), 'w') as f:
        json.dump(doc, f, indent=1)
        f.write('\n')
    print('messages.json: %d types, %d script texts; lang00.json: %d strings; '
          'error red = index %d %s'
          % (len(doc['types']), len(doc['script_text']), len(strings), red,
             tuple(pal[red])))
    return 0


if __name__ == '__main__':
    sys.exit(main())
