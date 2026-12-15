#!/usr/bin/env python3
"""Extract the in-game Encyclopaedia's tables and art -> gamedata/encyclopaedia/.

    tools/convert_encyclopaedia.py <path-to-extracted-game> [gamedata-dir]

Everything here is read out of D3DPopTB.exe (and hfx0-0.dat for the art); the
decode is docs/formats/encyclopaedia.md. Written:

    gamedata/encyclopaedia/encyclopaedia.json
        topics        the topic range (lang ids 983..1071) and the fixed ids
        pictures      13-byte entry-picture records at 0x59a194 + 13*topic
        links         link predicates, 88 x {fn, arg} at 0x59be28 (stride 8)
        inline        <i n> inline-image table, 21 hfx ids at 0x59bdc0
        query         the query-mode thing -> topic tables (0x59d7f4, 0x59d814)
        vehicles_air  per vehicle model, bit 0 of +0x15 of 0x5a7938 (stride 0x17)
        panel         window 1's element templates: hit rect + entry (+0x3f)
        spell_glyph   M_SPELL id -> rest glyph (spell table 0x5a80d0 +0x10)
    gamedata/encyclopaedia/hfx_<n>.png   the window's sprites (hfx0-0.dat)
"""
import json
import os
import struct
import sys

import pefile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from popdata import SpriteBank, load_palette, write_png  # noqa: E402

TOPIC_FIRST = 983           # lang 983 "Main Menu" = topic index 0 of the history
TOPIC_LAST = 1071
START_TOPIC = 0x3d8         # FUN_0045db50: [0x749e08] = 984 at app init
MENU_TOPIC = 983            # 0x45e94b: the left pane always shows strtab[983]
UNAVAILABLE_LINK = 0x4a     # FUN_00426ae0: a refused link opens link 74 = 1057
CONTROL_PANEL = 0x416       # FUN_0045ed10: a panel gadget whose entry is 0
HISTORY_CAP = 0x40          # FUN_0045d870: [0x749ecc] = 64

PICTURES_VA = 0x59a194      # 13 bytes per topic (Ghidra labels it as a string)
LINKS_VA = 0x59be28         # {fn, arg} per link id
LINK_COUNT = 88             # 0x59be28 + 8*88 = 0x59c0e8, the tag strings
FN_BUILDING = 0x425110      # [0x96070e + 56*player] & (1 << arg)   (record +4)
FN_SPELL = 0x4250f0         # FUN_004c29a0(arg, player) >= 1
INLINE_VA = 0x59bdc0        # <i n> -> hfx id, 21 dwords
INLINE_COUNT = 21
PERSON_TOPIC_VA = 0x59d7f4  # by person subtype, 8 dwords
BUILDING_TOPIC_VA = 0x59d814  # by building subtype, 19 dwords
BUILDING_TOPIC_COUNT = 19
VEHICLE_VA = 0x5a7938       # vehicle type table, stride 0x17 (sim/Vehicles.gd)
VEHICLE_COUNT = 5
PANEL_VA = 0x5caea0         # window 1 element templates, stride 0x42
PANEL_COUNT = 25
# The window array (popTB 0x577848, D3D 0x5cd080; stride 0x3e, record 0 empty):
# +0x00 int16 window id, +0x06 / +0x0a element arrays (normal / network
# layout), +0x0e/+0x12 int32 the window's design origin. Tab-page windows 2, 3, 4, 7:
# their tiles' query entries (template +0x3f) and hit rects (+0x1d..+0x23,
# relative to the window's origin) answer a query on the page (FUN_0045ed10).
WINDOW_VA = 0x5cd080
WINDOW_STRIDE = 0x3e
PAGE_WINDOWS = (2, 3, 4, 7)
SPELL_TABLE_VA = 0x5a80d0   # 22 x 62 bytes, +0x10 = panel tile glyph (rest)
SPELL_COUNT = 22

# The window's own sprites (hfx0-0 ids), with the routine that blits each.
SPRITES = {
    'pane': list(range(1450, 1463)),      # FUN_00523d40: 4 corners, 2+2+2+2 edges, fill
    'nav_rest': [439, 440, 441, 442],     # FUN_0045e1e0: [0x59df14] + 0xdb8 + 8*i
    'nav_held': [447, 448, 449, 450],     # ... + 0xdf8 + 8*i
    'scroll': [451, 452, 453, 454, 455],  # FUN_0045e400: up, down, up hot, down hot, body row
    'inline': [],                         # filled from INLINE_VA
}
PLATES = {'rest': 821, 'hover': 830, 'held': 839}   # FUN_004a2560's three nine-slices


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, '..', 'gamedata')
    out_dir = os.path.join(os.path.abspath(out), 'encyclopaedia')
    os.makedirs(out_dir, exist_ok=True)
    pe = pefile.PE(os.path.join(game, 'D3DPopTB.exe'), fast_load=True)
    base = pe.OPTIONAL_HEADER.ImageBase
    img = pe.get_memory_mapped_image()

    def rd(va, n):
        return img[va - base: va - base + n]

    def i32(va):
        return struct.unpack('<i', rd(va, 4))[0]

    pictures = {}
    for t in range(TOPIC_FIRST, TOPIC_LAST + 1):
        b = rd(PICTURES_VA + 13 * t, 13)
        kind = b[1]
        if kind == 0xff:
            continue
        pid, scale, extra = struct.unpack_from('<iii', b + b'\0', 2)
        pictures[str(t)] = {'kind': kind, 'id': pid, 'scale': scale,
                            'extra': extra & 0xffffff}
    # Kind 0 = an animated person: the id is an anim id into 0x5a6858
    # ({u16 vstart_record = bank*8, u16 selector}).
    for t, p in pictures.items():
        if p['kind'] == 0:
            rec, sel = struct.unpack('<HH', rd(0x5a6858 + 4 * p['id'], 4))
            p['bank'] = rec // 8
            p['direction'] = rec % 8
            p['selector'] = sel

    links = []
    for i in range(LINK_COUNT):
        fn, arg = struct.unpack('<Ii', rd(LINKS_VA + 8 * i, 8))
        if fn == 0:
            continue
        kind = {FN_BUILDING: 'building', FN_SPELL: 'spell'}.get(fn)
        if kind is None:
            raise SystemExit('link %d: unknown predicate 0x%x' % (i, fn))
        links.append({'link': i, 'kind': kind, 'arg': arg})

    inline = [i32(INLINE_VA + 4 * i) for i in range(INLINE_COUNT)]
    person = [i32(PERSON_TOPIC_VA + 4 * i) for i in range(8)]
    building = [i32(BUILDING_TOPIC_VA + 4 * i) for i in range(BUILDING_TOPIC_COUNT)]
    air = [bool(rd(VEHICLE_VA + 0x17 * m + 0x15, 1)[0] & 1) for m in range(VEHICLE_COUNT)]

    panel = []
    for i in range(PANEL_COUNT):
        r = rd(PANEL_VA + 0x42 * i, 0x42)
        hx, hy = struct.unpack_from('<hh', r, 0x1d)
        w, h = struct.unpack_from('<hh', r, 0x21)
        entry = struct.unpack_from('<h', r, 0x3f)[0]
        flags = r[0x41]
        panel.append({'index': i, 'hit': [hx, hy, w, h], 'entry': entry, 'flags': flags})

    def elements(base):
        out, i = [], 0
        while True:
            r = rd(base + 0x42 * i, 0x42)
            if struct.unpack_from('<i', r, 4)[0] == 9:
                return out
            hx, hy, w, h = struct.unpack_from('<4h', r, 0x1d)
            out.append({'hit': [hx, hy, w, h],
                        'entry': struct.unpack_from('<h', r, 0x3f)[0]})
            i += 1

    pages = {}
    for k in range(1, 12):
        r = rd(WINDOW_VA + WINDOW_STRIDE * k, WINDOW_STRIDE)
        wid = struct.unpack_from('<h', r, 0)[0]
        if wid not in PAGE_WINDOWS:
            continue
        a, b = struct.unpack_from('<II', r, 6)
        ox, oy = struct.unpack_from('<ii', r, 0x0e)
        pages[str(wid)] = {'at': [ox, oy], 'elements': elements(a),
                           'network': elements(b)}
    assert sorted(pages) == ['2', '3', '4', '7'], sorted(pages)
    assert all(pg['at'] == [0, 204] for pg in pages.values()), pages

    spell_glyph = {}
    for s in range(SPELL_COUNT):
        g = struct.unpack_from('<h', rd(SPELL_TABLE_VA + 62 * s + 0x10, 2))[0]
        if g > 0:
            spell_glyph[str(s)] = g

    # Sanity: values other decodes already pin (panel-draw.md 1.12).
    assert panel[19]['entry'] == 1051 and panel[24]['entry'] == 1047, panel[19]
    assert person[7] == 1023 and person[2] == 1024, person
    assert building[1] == 996 and building[18] == 990, building
    assert air[1] is False and air[3] is True, air

    SPRITES['inline'] = sorted(set(inline))
    hfx = SpriteBank(os.path.join(game, 'data', 'hfx0-0.dat'))
    pal = load_palette(os.path.join(game, 'data', 'pal0-0.dat'))
    want = set()
    for ids in SPRITES.values():
        want |= set(ids)
    want |= set(spell_glyph.values())
    for b0 in PLATES.values():
        want |= set(range(b0, b0 + 9))
    sizes = {}
    for sid in sorted(want):
        w, h, rgba = hfx.to_rgba(sid, pal)
        if not (w and h):
            continue
        write_png(os.path.join(out_dir, 'hfx_%d.png' % sid), w, h, rgba)
        sizes[str(sid)] = [w, h]

    doc = {
        'source': 'tools/convert_encyclopaedia.py from D3DPopTB.exe + data/hfx0-0.dat '
                  '(docs/formats/encyclopaedia.md)',
        'topics': {'first': TOPIC_FIRST, 'last': TOPIC_LAST, 'start': START_TOPIC,
                   'menu': MENU_TOPIC, 'unavailable_link': UNAVAILABLE_LINK,
                   'control_panel': CONTROL_PANEL, 'history_cap': HISTORY_CAP},
        'pictures': pictures,
        'links': links,
        'inline': inline,
        'query': {'person': person, 'building': building, 'trees': 0x3da,
                  'water': 0x3db, 'reincarnation_site': 0x3dc, 'boat': 0x3e1,
                  'balloon': 0x3e2, 'obelisk': 0x42e, 'stone_head': 0x3dd,
                  'totem': 0x3df},
        'vehicles_air': air,
        'panel': panel,
        'pages': pages,
        'spell_glyph': spell_glyph,
        'sprites': SPRITES,
        'plates': PLATES,
        'sizes': sizes,
    }
    with open(os.path.join(out_dir, 'encyclopaedia.json'), 'w') as f:
        json.dump(doc, f, indent=1, sort_keys=True)
        f.write('\n')
    print('encyclopaedia: %d pictures, %d links, %d sprites -> %s'
          % (len(pictures), len(links), len(sizes), out_dir))
    return 0


if __name__ == '__main__':
    sys.exit(main())
