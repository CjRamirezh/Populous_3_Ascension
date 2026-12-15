#!/usr/bin/env python3
"""Tests for tools/convert_messages.py — the message tables and lang00.json.

Self-contained parts run anywhere (the nearest-colour rule, the PE section
walk on a synthetic header). Against the real D3DPopTB.exe, when
oldgamefiles/ is present, the extracted tables are checked for the facts the
decode rests on (docs/engine/messages.md); without it those are skipped
cleanly. The committed gamedata/messages.json is checked to agree with a fresh
extraction, which is what keeps it reproducible (CLAUDE.md rule 3).

Run via tools/run_tests.sh, or directly: python3 tools/test_messages.py
"""
import json
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import convert_messages as cm  # noqa: E402

PASS = [0]
SKIP = [0]


def check(cond, msg):
    if cond:
        PASS[0] += 1
    else:
        raise AssertionError(msg)


def eq(a, b, msg):
    check(a == b, "%s (got %r, expected %r)" % (msg, a, b))


def test_nearest():
    pal = [(0, 0, 0)] * 256
    pal = list(pal)
    pal[10] = (250, 10, 0)
    pal[11] = (255, 37, 0)
    pal[254] = (255, 0, 0)          # forced black for the search
    eq(cm.nearest(pal, (255, 0, 0)), 10, "254/255 never win; least distance does")
    pal[12] = (250, 10, 0)
    eq(cm.nearest(pal, (255, 0, 0)), 10, "a tie keeps the first entry")


def test_sections():
    # A minimal PE: header at 0x80, one section mapping VA 0x401000 -> file 0x200.
    blob = bytearray(0x400)
    struct.pack_into('<I', blob, 0x3c, 0x80)
    blob[0x80:0x84] = b'PE\0\0'
    struct.pack_into('<H', blob, 0x80 + 6, 1)
    struct.pack_into('<H', blob, 0x80 + 20, 0xe0)
    struct.pack_into('<I', blob, 0x80 + 24 + 28, 0x400000)
    sec = 0x80 + 24 + 0xe0
    struct.pack_into('<4I', blob, sec + 8, 0x100, 0x1000, 0x100, 0x200)
    blob[0x210:0x214] = b'\x63\x02\x0b\x02'
    secs = cm._sections(bytes(blob))
    eq(cm._read(bytes(blob), secs, 0x401010, 4), b'\x63\x02\x0b\x02', "VA -> file offset")


def test_real_exe():
    game = os.path.join(HERE, '..', 'oldgamefiles', 'extracted')
    exe = os.path.join(game, 'D3DPopTB.exe')
    if not os.path.exists(exe):
        SKIP[0] += 1
        print("  SKIP: no oldgamefiles/extracted/D3DPopTB.exe")
        return
    blob = open(exe, 'rb').read()
    secs = cm._sections(blob)
    types = cm.read_types(blob, secs)
    eq(len(types), 10, "type 0 + nine types")
    eq(types[0]['flags'], 0, "type 0 is empty")
    # Each type's tooltip is the lang00 id of its own name (954..960), and
    # the four battle kinds share 958 "Battle Alert" — an internal consistency
    # the table could have failed.
    eq([t['tooltip'] for t in types[1:]], [954, 955, 956, 957, 958, 959, 960, 958, 958],
       "the icon tooltips")
    eq([t['subkind'] for t in types[1:]], [0, 0, 0, 0, 1, 0, 0, 2, 3],
       "the battle sub-kinds sit on exactly the battle-alert tooltips")
    strings = cm.read_lang(os.path.join(game, 'language', 'lang00.dat'))
    for t in types[1:]:
        check(strings[t['tooltip']].split(':')[0] in (
            'Narrative', 'Objective', 'Information', 'Spell Cast Alert',
            'Battle Alert', 'Worship Alert', 'Return Zoom'),
            "type %d's tooltip names a message kind" % t['type'])
    eq(types[3]['sprite'], 174, "Information: the green i")
    eq(types[3]['flags'] & 1, 1, "Information is deletable")
    eq(types[1]['flags'] & 1, 0, "a Narrative is not")
    # The +0x0c byte is a letter per type: N O I S F H R P M.
    eq(''.join(chr(t['byte_0c']) for t in types[1:]), 'NOISFHRPM', "the type letters")
    text = cm.read_script_text(blob, secs)
    eq(len(text), 156, "156 script texts")
    eq(text[78], 611, "level 1's message")
    check(all(500 <= v <= 1310 for v in text), "every script text is a level/tutorial string")
    eq(strings[227], 'OK', "lang00 227")
    eq(strings[271], 'Flyby mode', "lang00 271")
    # The committed file agrees with a fresh extraction.
    path = os.path.join(HERE, '..', 'gamedata', 'messages.json')
    if os.path.exists(path):
        doc = json.load(open(path))
        eq(doc['types'], types, "gamedata/messages.json types are reproducible")
        eq(doc['script_text'], text, "...and its script texts")


def test_lang_split():
    # Synthetic UTF-16LE, no BOM: the engine's index is the NUL split with
    # empties kept (the loader 0x004905e0 steps past each NUL word in turn).
    import tempfile
    raw = 'A\x00\x00B c\x00\u00a9\x00'.encode('utf-16-le')
    with tempfile.NamedTemporaryFile(delete=False) as f:
        f.write(raw)
    try:
        eq(cm.read_lang(f.name), ['A', '', 'B c', '\u00a9', ''], "NUL split, empties kept")
    finally:
        os.unlink(f.name)


def test_real_uw():
    game = os.path.join(HERE, '..', 'oldgamefiles', 'extracted')
    exe = os.path.join(game, 'D3DPopTBUW.exe')
    lang = os.path.join(game, 'language', 'lang00UW.dat')
    base = os.path.join(game, 'D3DPopTB.exe')
    if not (os.path.exists(exe) and os.path.exists(lang) and os.path.exists(base)):
        SKIP[0] += 1
        print("  SKIP: no oldgamefiles/extracted/D3DPopTBUW.exe + lang00UW.dat")
        return
    bblob = open(base, 'rb').read()
    btext = cm.read_script_text(bblob, cm._sections(bblob))
    ublob = open(exe, 'rb').read()
    usecs = cm._sections(ublob)
    text = cm.read_uw_script_text(ublob, usecs, btext)
    eq(len(text), 176, "176 UW script text slots")
    eq(text[:156], btext, "the UW table starts with the base game's 156")
    eq(text[156:174], list(range(5026, 5044)), "156..173 are UW ids 5026..5043")
    eq(text[174:176], [0, 0], "two empty slots before the next table")
    # The next table (0x5b1388, read at 0x481dcc) is the base's 0x5ae448 table.
    nxt = cm.read_script_text(ublob, usecs, 0x5b1388, 12)
    eq(nxt, cm.read_script_text(bblob, cm._sections(bblob), 0x5ae448, 12),
       "the UW table ends where the base's next table begins")
    # The loader's arguments, read from the code (0x0049090e / 0x00490910):
    # `push 0x2d ; push 0xaa0958` — 45 pointers.
    eq(cm._read(ublob, usecs, 0x49090e, 7), b'\x6a\x2d\x68\x58\x09\xaa\x00',
       "lang%02dUW.dat -> 45 pointers at 0x00aa0958")
    # FUN_004b6480: cmp eax, 0x1388 ; jge -> [eax*4 + 0xaa0958 - 4*5000].
    eq(cm._read(ublob, usecs, 0x4b6484, 7), b'\x3d\x88\x13\x00\x00\x7d\x08',
       "the id >= 5000 test")
    eq(struct.unpack('<I', cm._read(ublob, usecs, 0x4b6496, 4))[0],
       0xaa0958 - 4 * cm.UW_STRING_BASE, "...indexing the UW table from 5000")
    strings = cm.read_lang(lang)
    check(len(strings) >= cm.UW_LANG_COUNT, "lang00UW holds the 45 loaded strings")
    eq(strings[2], 'Aftermath', "UW level 1's name")
    # Footage of the retail expansion (transcriptions in
    # docs/audit/batch-uw-bonus/checklist_fixes.md): script index -> text.
    seen = {
        160: 'On this world you will be sorely tested, Acolyte.',
        164: 'The Matak have harnessed the power of ancient magical stones',
        166: 'Be careful Shaman. In this world you will not be able to rely',
        168: 'You are not alone on this world, Shaman.',
        169: 'The Dakini have long kept a mighty stronghold on this world.',
        171: 'Force of numbers is not the only way to victory, Shaman.',
        173: 'For this, your most challenging test, you will have to act quickly',
    }
    for idx, start in seen.items():
        s = strings[text[idx] - cm.UW_STRING_BASE]
        check(s.startswith(start), "script index %d shows the footage text (%r)" % (idx, s[:40]))
    path = os.path.join(HERE, '..', 'gamedata', 'lang00UW.json')
    mpath = os.path.join(HERE, '..', 'gamedata', 'messages.json')
    if os.path.exists(path) and os.path.exists(mpath):
        eq(json.load(open(path, encoding='utf-8'))['strings'], strings,
           "gamedata/lang00UW.json is reproducible")
        eq(json.load(open(mpath))['script_text_uw'], text,
           "...and messages.json script_text_uw")


def main():
    test_nearest()
    test_sections()
    test_lang_split()
    test_real_exe()
    test_real_uw()
    print("%d passed, 0 failed, %d skipped" % (PASS[0], SKIP[0]))


if __name__ == '__main__':
    main()
