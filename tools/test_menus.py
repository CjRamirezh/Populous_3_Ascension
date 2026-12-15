#!/usr/bin/env python3
"""Self-contained tests for tools/convert_menus.py (CLAUDE.md rule 6).

Builds a synthetic memory image — a menu table, item lists and records, the
font slot and descriptor tables, the pause menu's level switch — at the real
addresses, runs the converter's parsers over it, and checks every field.
Then PERTURBS the image the ways a wrong decode would read it and confirms
the parse or the self-check notices. Needs nothing from oldgamefiles/.
"""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import convert_menus as cm  # noqa: E402

FAILS = []


def check(cond, msg):
    if not cond:
        FAILS.append(msg)
        print('  FAIL: ' + msg)


class Mem:
    """A sparse little-endian memory you can poke, frozen into an Image32."""

    def __init__(self):
        self.b = {}

    def put(self, va, data):
        for i, x in enumerate(data):
            self.b[va + i] = x

    def u32(self, va, v):
        self.put(va, struct.pack('<I', v & 0xffffffff))

    def cstr(self, va, s):
        self.put(va, s.encode('latin-1') + b'\0')

    def image(self):
        lo, hi = min(self.b), max(self.b) + 1
        buf = bytearray(hi - lo)
        for va, x in self.b.items():
            buf[va - lo] = x
        return cm.Image32({lo: bytes(buf)})


def button(m, va, fy, sid, act, flags=0):
    m.u32(va + 0x00, flags)
    m.u32(va + 0x10, 0)
    m.u32(va + 0x14, fy)
    m.u32(va + 0x18, 1)          # anchor (1, 0)
    m.u32(va + 0x1c, 1)          # align (1, 0)
    m.u32(va + 0x20, 2)          # font slot
    m.u32(va + 0x24, sid)
    m.u32(va + 0x28, act)


def build():
    m = Mem()
    table = cm.MENU_TABLE_VA
    data = 0x00600000                         # lists and records live here
    strings = [''] * 1300
    for i, t in ((303, 'Continue Game'), (310, 'Load Game'), (311, 'Save Game'),
                 (326, 'Options'), (434, 'Restart Level'), (1191, 'Quit Level'),
                 (251, 'Quit Game'), (328, 'Back'), (1210, 'Restart Level?'),
                 (235, 'Yes'), (231, 'Paused')):
        strings[i] = t
    # Menus 0..15 are empty shells; 16 is the pause menu; 17 a confirmation.
    for k in range(18):
        m.u32(table + k * 0x20, 0)
        m.u32(table + k * 0x20 + 0x08, 0)
        m.u32(table + k * 0x20 + 0x0c, 0x004c3800)
    m.u32(table + 18 * 0x20, cm.TERMINATOR)
    lst = data
    m.u32(table + 16 * 0x20 + 0x08, lst)
    m.u32(table + 16 * 0x20 + 0x0c, 0x00458710)
    hdr = data + 0x1000
    m.u32(hdr + 0x04, 0x004581f0)
    m.u32(hdr + 0x08, 0)
    rows = [(5, 0x5555, 303, 0x004584f0), (4, 0x6555, 310, 3), (4, 0x7555, 311, 14),
            (4, 0x8555, 326, 13), (4, 0x9555, 434, 17), (4, 0xa555, 1191, 18),
            (4, 0xb555, 251, 19), (5, 0xf2aa, 328, 0x004c3970)]
    m.u32(lst, 1)
    m.u32(lst + 4, hdr)
    for k, (t, fy, sid, act) in enumerate(rows):
        rec = data + 0x2000 + k * 0x2c
        button(m, rec, fy, sid, act)
        m.u32(lst + 8 + k * 8, t)
        m.u32(lst + 8 + k * 8 + 4, rec)
    m.u32(lst + 8 + len(rows) * 8, cm.TERMINATOR)
    # Menu 17: a label and a Yes.
    l17 = data + 0x3000
    m.u32(table + 17 * 0x20 + 0x08, l17)
    lab = data + 0x3100
    m.u32(lab + 0x08, 0x5555)
    m.u32(lab + 0x14, 2)
    m.u32(lab + 0x18, 0)
    m.u32(lab + 0x1c, 1210)
    m.u32(lab + 0x20, 640)
    m.u32(lab + 0x24, 30)
    yes = data + 0x3200
    button(m, yes, 0x6555, 235, 0x004583e0)
    m.u32(l17, 2)
    m.u32(l17 + 4, lab)
    m.u32(l17 + 8, 5)
    m.u32(l17 + 12, yes)
    m.u32(l17 + 16, cm.TERMINATOR)
    # Font slots.
    for k, ids in enumerate(([0, 0, 0, 0, 0], [1, 2, 3, 4, 5], [6, 7, 8, 9, 10])):
        for j, v in enumerate(ids):
            m.u32(cm.FONT_SLOT_VA + k * cm.FONT_SLOT_STRIDE + 4 * j, v)
        m.u32(cm.FONT_SLOT_VA + k * cm.FONT_SLOT_STRIDE + 20, 0)
    m.u32(cm.FONT_SLOT_VA + 3 * cm.FONT_SLOT_STRIDE, cm.TERMINATOR)
    # Font descriptors 0..10 then '#'.
    names = ['feft15', 'feft20', 'fehi20', 'felo20', 'feti20', 'fesd20',
             'feft33', 'fehi33', 'felo33', 'feti33', 'fesd33']
    sbase = data + 0x4000
    for k, n in enumerate(names + ['#']):
        e = cm.FONT_DESC_VA + k * cm.FONT_DESC_STRIDE
        for j, suf in enumerate(('we', 'ee', 'ru')):
            sva = sbase + (k * 3 + j) * 0x20
            m.cstr(sva, 'data\\fenew\\%s%s.spr' % (n, suf) if n != '#' else '#')
            m.u32(e + 4 * j, sva)
        m.u32(e + 0x18, 1 if n.startswith('fesd') else 0)
        m.u32(e + 0x1c, 10 if k >= 6 else (5 if k >= 1 else 0xffffffff))
    # The level switch: cases 0..24 and 27..29 reach `mov eax, 1`.
    m.put(cm.FULL_MENU_TARGET_VA, b'\xb8\x01\x00\x00\x00')
    for j, tgt in enumerate((cm.FULL_MENU_TARGET_VA, cm.FULL_MENU_TARGET_VA,
                             cm.FULL_MENU_TARGET_VA, 0x0045826b)):
        m.u32(cm.LEVEL_SWITCH_JUMPS_VA + 4 * j, tgt)
    cases = bytearray([3] * cm.LEVEL_SWITCH_CASES)
    for lv in list(range(1, 26)) + [28, 29, 30]:
        cases[lv - 1] = 0
    cases[78] = 2
    m.put(cm.LEVEL_SWITCH_BYTES_VA, bytes(cases))
    return m, strings


# --- the front end (menu-system.md §11-12) -----------------------------------
#
# Three short code vectors, copied from D3DPopTB.exe at their own addresses:
# the parsers read INSTRUCTIONS (row tables written as `mov dword [reg+0x14],
# imm`, a tab switch, call targets), and only the real encoding can say the
# byte patterns are right. Synthetic tables cover the data-shaped parsers.

MENU0_ON_OPEN_HEX = (
    '8b0da09c5d0033d239159c9c5d007e128b41044283c1088320fc39159c9c5d007feea1a09c5d008b480cc74114aa4a00'
    '00a1a09c5d008b5014c74214aa5a0000a1a09c5d008b481cc74114aa6a0000a1a09c5d008b5024c74214aa7a0000a1a0'
    '9c5d008b482cc74114aa8a0000a1a09c5d008b5034c74214aa9a0000a1a09c5d008b483cc74114aaaa0000a1a09c5d00'
    '8b5044c74214aaba0000a1a09c5d008b484cc74114aaca0000c3')
TITLE_OPEN_HEX = 'c70504d15900010000006a00e85f3cf9ff83c4046a00e8d546f9ff83c404c3'
OPTIONS_CODE_HEX = (
    '538b0d409e5d005633d25739153c9e5d00557e128b41044283c10883080339153c9e5d007feea1409e5d008b48048321'
    'fca1409e5d008b900c0100008322fca1409e5d008b48048b410c83f801747583f8020f84cf00000083f803a1409e5d00'
    '0f846c0100008b88d40000008321fca1409e5d008b90dc0000008322fca1409e5d008b88ec0000008321fca1409e5d00'
    '8b50148322fca1409e5d008b481c8321fca1409e5d008b50248322fca1409e5d008b482c8321fca1409e5d008b5034e9'
    '5a010000a1409e5d008b88cc0000008321fca1409e5d008b90e40000008322fca1409e5d008b88ec0000008321fca140'
    '9e5d008b503c8322fca1409e5d008b48448321fca1409e5d008b504c8322fca1409e5d008b48548321fca1409e5d008b'
    '505ce9f7000000a1409e5d008b88cc0000008321fca1409e5d008b90dc0000008322fca1409e5d008b88f40000008321'
    'fca1409e5d008b50648322fca1409e5d008b486c8321fca1409e5d008b50748322fca1409e5d008b88840000008321fc'
    'a1409e5d008b909c0000008322fc8b0df4c2af0083b9f406000000742583b9100d000000751ca1409e5d008b88940000'
    '008321fca1409e5d008b908c0000008322fca1409e5d008b88fc0000008321fceb4f8b88cc0000008321fca1409e5d00'
    '8b90dc0000008322fca1409e5d008b88ec0000008321fca1409e5d008b90040100008322fca1409e5d008b88a4000000'
    '8321fca1409e5d008b90bc0000008322fcb98c0000008b3d409e5d0033f633db39353c9e5d000f8ed7000000a1409e5d'
    '0003c68b5004f602030f85b10000008b1083ea0283fa0b0f87a300000033c08a82044c4c00ff2485e44b4c008bc1bde0'
    '010000c1e01099f7fd8b5704894208eb7c8bc1bde0010000c1e01099f7fd8b5704894214eb678bc1bde0010000c1e010'
    '99f7fd8b5704894214eb528bc1bde0010000c1e01099f7fd8b5704894214eb3d8bc1bde0010000c1e01099f7fd8b5704'
    '894214eb288bc1bde0010000c1e01099f7fd8b5704894214eb138bc1bde0010000c1e01099f7fd8b570489422083c11e'
    '83c6084383c708391d3c9e5d000f8f29ffffffa1409e5d00b900e000008b90cc000000894a14a1409e5d008b90dc0000'
    '00894a14a1409e5d008b98ec000000894b14a1409e5d008b90d4000000894a08a1409e5d008b98e4000000894b08a140'
    '9e5d008b90f4000000894a08b900d00000a1409e5d008b98fc000000894b145da1409e5d005f8b90040100005e5b894a'
    '08a1409e5d008b880c010000c74114aaf20000c3ac4a4c00c14a4c00d64a4c00eb4a4c00004b4c00154b4c002a4b4c00'
    '404b4c00000707010707020703040506')


def test_front_end():
    m = Mem()
    m.put(cm.MENU0_ON_OPEN_VA, bytes.fromhex(MENU0_ON_OPEN_HEX))
    m.put(cm.TITLE_OPEN_VA, bytes.fromhex(TITLE_OPEN_HEX))
    m.put(cm.OPTIONS_PER_FRAME_VA, bytes.fromhex(OPTIONS_CODE_HEX))
    img = m.image()
    rows = cm.parse_menu0_rows(img)
    check(rows == [(k, 0x4aaa + 0x1000 * (k - 1)) for k in range(1, 10)],
          'menu 0 rows: list entries 1..9 from 0x4aaa in 0x1000 steps (%s)' % rows)
    check(cm.parse_title_open(img) == (0, 0), 'the title opens on background 0, menu 0')
    opt = cm.parse_options_layout(img, cm.MENU_TABLE_VA + 13 * 0x20 + 8)
    check(opt['tabs'] == [[26, 27, 29, 2, 3, 4, 5, 6], [25, 28, 29, 7, 8, 9, 10, 11],
                          [25, 27, 30, 12, 13, 14, 16, 19, 18, 17, 31],
                          [25, 27, 29, 32, 20, 23]], 'options tabs %s' % opt['tabs'])
    check(opt['always'] == [0, 33] and sorted(opt['gamma_gated']) == [17, 18],
          'options: header + Back always, the Gamma pair gated')
    check((opt['row_start'], opt['row_step']) == (140, 30), 'options rows from 140 by 30')
    check(opt['advancing_types'] == [2, 5, 8, 10, 11, 12, 13], 'types that take a row')
    check(opt['overrides'] == [[25, 0xe000], [27, 0xe000], [29, 0xe000], [26, 0xe000],
                               [28, 0xe000], [30, 0xe000], [31, 0xd000], [32, 0xd000],
                               [33, 0xf2aa]], 'tab row / Direct3D / Back overrides')
    # Perturbations: a row table read one record early, a wrong call target,
    # a wrong executable for the options function.
    bad = bytearray.fromhex(MENU0_ON_OPEN_HEX)
    bad[0x29] = 0x10                       # +0x0c -> +0x10: not a record pointer
    m2 = Mem()
    m2.put(cm.MENU0_ON_OPEN_VA, bytes(bad))
    try:
        cm.parse_menu0_rows(m2.image())
        check(False, 'a misaligned row load is refused')
    except ValueError:
        pass
    bad = bytearray.fromhex(TITLE_OPEN_HEX)
    bad[13] ^= 0x10                        # the call no longer reaches 0x459940
    m3 = Mem()
    m3.put(cm.TITLE_OPEN_VA, bytes(bad))
    try:
        cm.parse_title_open(m3.image())
        check(False, 'a title opener that calls elsewhere is refused')
    except ValueError:
        pass
    bad = bytearray.fromhex(OPTIONS_CODE_HEX)
    bad[0x4c] = 0x0d                       # cmp eax, 1 -> cmp eax, 0xd
    m4 = Mem()
    m4.put(cm.OPTIONS_PER_FRAME_VA, bytes(bad))
    try:
        cm.parse_options_layout(m4.image(), cm.MENU_TABLE_VA + 13 * 0x20 + 8)
        check(False, 'a changed tab switch is refused')
    except ValueError:
        pass
    # The boot-screen table and the compiled defaults: data-shaped.
    m5 = Mem()
    tbl, lab = cm.FE_SCREEN_TABLE_VA, 0x00600000
    m5.u32(tbl + 0x00, 0)
    m5.u32(tbl + 0x04, 1)
    m5.u32(tbl + 0x0c, lab)
    m5.u32(tbl + 0x10, 5000)
    m5.u32(tbl + 0x14, cm.TITLE_OPEN_VA)
    m5.u32(tbl + 24, cm.TERMINATOR)
    for i, sid in enumerate((289, 290, 291)):
        r = lab + i * 0x2c
        m5.u32(r + 0x08, 0x4555)
        m5.u32(r + 0x0c, 1)
        m5.u32(r + 0x10, 1)
        m5.u32(r + 0x14, 1)
        m5.u32(r + 0x18, 2)
        m5.u32(r + 0x1c, sid)
        m5.u32(r + 0x20, 640)
        m5.u32(r + 0x24, 15)
        m5.u32(r + 0x28, 0x004c5c30)
    m5.u32(lab + 3 * 0x2c, cm.TERMINATOR)
    strings = [''] * 300
    strings[289] = 'Software'
    bs = cm.parse_boot_screens(m5.image(), strings)
    check(len(bs) == 1 and bs[0]['background'] == 1 and bs[0]['ms'] == 5000
          and bs[0]['next'] == '0x004c5cd0', 'the boot screen row')
    labs = bs[0]['labels'] if bs else []
    check([x['string_id'] for x in labs] == [289, 290, 291]
          and labs[0]['text'] == 'Software' and labs[0]['line_step'] == 15
          and labs[0]['callback'] == '0x004c5c30' and labs[0]['font_slot'] == 1,
          'the boot screen labels (count found by the terminator, like 0x4588b9)')
    m6 = Mem()
    d = cm.DEFAULTS_TABLE_VA
    m6.u32(d, 0x00895da8)
    m6.u32(d + 4, 0x20000)
    m6.u32(d + 8, 0x20000)
    m6.put(d + 0x10, bytes([4, 0, 4, 0x1c]))
    m6.u32(d + 20, 0x00895db5)
    m6.u32(d + 28, 55)
    m6.put(d + 20 + 0x10, bytes([1, 0, 1, 0x1a]))
    m6.put(d + 40 + 0x12, b'\xff')
    df = cm.parse_defaults(m6.image())
    check(df == [{'address': '0x00895da8', 'mask': 0x20000, 'value': 0x20000, 'kind': 4,
                  'applied': True},
                 {'address': '0x00895db5', 'mask': 0, 'value': 55, 'kind': 1,
                  'applied': True}], 'the compiled defaults table: %s' % df)


# D3DPopTB.exe 0x4fdc9e..0x4fddab: the text pass's menu-open test, the font
# switch and its three cases (with the shared vtable pushes at 0x4fdcfc /
# 0x4fdd9e), and the switch's jump + byte tables at 0x4fe014.
TEXT_SWITCH_HEX = (
    'f6056cc68900800f84690100008d4bff83f908770f33c08a8120e04f00ff248514e04f00f605f5c95f00017418e84055'
    'f9ff85c0750f6828599800e8e2baf2ff83c404eb26e82855f9ff85c0a1e0cb870050740ae8493ef5ff83c404eb0d6898'
    '165900e82a90010083c408807c2413ff750cc6059c489800ece98f0000008a442413a29c489800e981000000f605f5c9'
    '5f00017418e8d854f9ff85c0750f6820599800e87abaf2ff83c404eb60e8c054f9ff85c0a1dccb8700507444e8e13df5'
    'ff83c404eb47f605f5c95f00017418e89e54f9ff85c0750f6850599800e840baf2ff83c404eb26e88654f9ff85c0a1f4'
    'cb870050740ae8a73df5ff83c404eb0d6888165900e8888f010083c408')
TEXT_TABLES_HEX = '2add4f0064dd4f00c2dc4f00000000000201010101'


def _ingame_image(code=TEXT_SWITCH_HEX, tables=TEXT_TABLES_HEX, names=True):
    m = Mem()
    m.put(cm.TEXT_GUARD_VA, bytes.fromhex(code))
    m.put(0x004fe014, bytes.fromhex(tables))
    if names:
        # The file-load table: name, then (raw data, bank) at +0x10e / +0x112.
        base = 0x005a3a00
        for n in range(12):
            e = base + n * 0x120
            m.cstr(e, 'data\\f00t%d-0.dat' % n)
            m.u32(e + 0x10e, 0x009848a0 + 4 * n)
            m.u32(e + 0x112, cm.INGAME_FONT_BANKS_VA + 4 * n)
    return m.image()


def test_ingame_fonts():
    by, files = cm.parse_ingame_fonts(_ingame_image())
    want = {0: 4, 1: 3, 2: 3, 3: 3, 4: 3, 5: 4, 6: 9, 7: 9, 8: 9, 9: 9, 10: 4, 11: 4}
    check({k: v['font'] for k, v in by.items()} == want,
          'in-game font per front-end font %s' % {k: v['font'] for k, v in by.items()})
    check(all(by[k]['kind'] == 'sprite' for k in (1, 2, 3, 4, 6, 7, 8, 9))
          and all(by[k]['kind'] == 'coloured' for k in (0, 5, 10, 11)),
          'sprite vtable for the two slots, single-colour for the default')
    check(files == {3: 'f00t3-0.dat', 4: 'f00t4-0.dat', 9: 'f00t9-0.dat'},
          'the files, by bank pointer: %s' % files)
    # Perturbations a wrong reading would produce.
    # (a) the byte table sends font 6 to case 0: the slot-2 normal cut would
    #     come out as f00t3 — the parse must SAY so, not stay at 9.
    t = bytearray.fromhex(TEXT_TABLES_HEX)
    t[12 + 5] = 0
    by2, _ = cm.parse_ingame_fonts(_ingame_image(tables=t.hex()))
    check(by2[6]['font'] == 3, 'a changed byte table changes the answer (%s)' % by2[6])
    # (b) the hardware and software paths disagree: refused.
    c = bytearray.fromhex(TEXT_SWITCH_HEX)
    i = c.find(bytes.fromhex('6850599800'))       # push 0x985950 (font 9's cache)
    c[i + 1] = 0x48                               # -> 0x985948, font 8
    try:
        cm.parse_ingame_fonts(_ingame_image(code=c.hex()))
        check(False, 'hardware/software disagreement is refused')
    except ValueError:
        pass
    # (c) not the menu-open test (a wrong executable or a drifted address).
    c = bytearray.fromhex(TEXT_SWITCH_HEX)
    c[6] = 0x40
    try:
        cm.parse_ingame_fonts(_ingame_image(code=c.hex()))
        check(False, 'a different guard is refused')
    except ValueError:
        pass
    # (d) the vtable push replaced: the kind cannot be read, so refused.
    c = bytearray.fromhex(TEXT_SWITCH_HEX)
    i = c.find(bytes.fromhex('6888165900'))
    c[i + 1] = 0x00
    try:
        cm.parse_ingame_fonts(_ingame_image(code=c.hex()))
        check(False, 'an unknown font vtable is refused')
    except ValueError:
        pass
    # (e) no load-table entry for a bank: refused, not guessed.
    try:
        cm.parse_ingame_fonts(_ingame_image(names=False))
        check(False, 'a font with no file entry is refused')
    except ValueError:
        pass


def main():
    test_front_end()
    test_ingame_fonts()
    m, strings = build()
    img = m.image()
    menus = cm.parse_menus(img, strings)
    slots = cm.parse_font_slots(img)
    fonts = cm.parse_font_descs(img)
    full = cm.parse_full_menu_levels(img)

    check(len(menus) == 18, 'the table stops at its terminator (got %d)' % len(menus))
    pm = menus[16]
    check(pm['back'] == '0x00458710', 'menu 16 back callback')
    check(pm['items'][0] == {'type': 1, 'va': pm['items'][0]['va'],
                             'on_open': '0x004581f0', 'per_frame': '0x00000000'},
          'header record fields')
    btn = pm['items'][1:]
    check([b['string_id'] for b in btn] == cm.PAUSE_STRINGS, 'button strings')
    check([b['fy'] for b in btn] == [r for r in (0x5555, 0x6555, 0x7555, 0x8555,
                                                 0x9555, 0xa555, 0xb555, 0xf2aa)],
          'button rows')
    check(btn[0]['text'] == 'Continue Game' and btn[0]['callback'] == '0x004584f0',
          'type 5 carries a callback')
    check(btn[1]['submenu'] == 3 and 'callback' not in btn[1], 'type 4 carries a menu index')
    check(btn[0]['anchor'] == [1, 0] and btn[0]['align'] == [1, 0], 'anchor/align halves')
    lab = menus[17]['items'][0]
    check(lab['type'] == 2 and lab['text'] == 'Restart Level?' and lab['fy'] == 0x5555
          and lab['wrap_width'] == 640 and lab['line_step'] == 30, 'label record')
    check(slots == [[0] * 5, [1, 2, 3, 4, 5], [6, 7, 8, 9, 10]], 'font slots')
    check(len(fonts) == 11 and fonts[6]['file'] == 'feft33we.spr'
          and fonts[7]['file_ee'] == 'fehi33ee.spr' and fonts[10]['shadow']
          and not fonts[6]['shadow'] and fonts[6]['pair'] == 10 and fonts[0]['pair'] == -1,
          'font descriptors (files, shadow flag, pair)')
    check(full == list(range(1, 26)) + [28, 29, 30, 79], 'full-menu levels %s' % full)
    check(cm.self_check(menus, slots, fonts) == [], 'self-check passes the good table')

    # index images: R=G=B=index, index 0 transparent.
    check(cm.index_rgba([0, 5, 255], 3) == bytes([0, 0, 0, 0, 5, 5, 5, 255,
                                                  255, 255, 255, 255]), 'index_rgba')

    # --- perturbations a wrong decode would produce ---------------------------
    # (a) the string field read one dword early (+0x20 is the font slot).
    bad = [dict(b, string_id=b['font_slot']) for b in btn]
    menus_a = [dict(x) for x in menus]
    menus_a[16] = dict(pm, items=[pm['items'][0]] + bad)
    check(cm.self_check(menus_a, slots, fonts) != [], 'self-check catches a shifted string field')
    # (b) a table with no terminator must not run off silently.
    m.u32(cm.MENU_TABLE_VA + 18 * 0x20, 0)
    try:
        cm.parse_menus(m.image(), strings, max_menus=19)
        check(False, 'an unterminated table raises')
    except ValueError:
        pass
    m.u32(cm.MENU_TABLE_VA + 18 * 0x20, cm.TERMINATOR)
    # (c) the wrong executable: the switch target is not `mov eax, 1`.
    m.put(cm.FULL_MENU_TARGET_VA, b'\x90' * 5)
    try:
        cm.parse_full_menu_levels(m.image())
        check(False, 'a wrong executable is refused')
    except ValueError:
        pass
    # (d) font slot 2 pointing at the 20-pixel fonts.
    check(cm.self_check(menus, [[0] * 5, [1, 2, 3, 4, 5], [1, 2, 3, 4, 5]], fonts) != [],
          'self-check catches the wrong font slot')

    if FAILS:
        print('test_menus: %d FAILED' % len(FAILS))
        return 1
    print('test_menus: all passed')
    return 0


if __name__ == '__main__':
    sys.exit(main())
