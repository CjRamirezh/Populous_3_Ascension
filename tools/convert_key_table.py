#!/usr/bin/env python3
"""Extract the engine's key-binding table from D3DPopTB.exe -> gamedata/key_table.json.

    tools/convert_key_table.py <path-to-extracted-game> [gamedata-dir]

The table (docs/formats/menu-system.md 12.2, "The cheat keys") is 12-byte rows
at 0x5d5de8, ended by the first row whose key byte is 0 (0x4891d0 stops on
`cmp byte [ebx], 0` at 0x4892e1) — 188 rows in the 1.02 build:

    +0  u8   key: a DirectInput scancode, or a CHARACTER when (+5 & 0x18) == 0x10
    +1  u32  event id (the dispatcher 0x4aab80's input event)
    +5  u8   edge: bit 0 = press, bit 2 = release; 0x08 scancode / 0x10 character
    +6  u8   modifiers: bits 0..2 required (1 Shift, 2 Ctrl, 4 Alt), bits 3..5
             don't-care, 0x40 any
    +7  u8   flags: 0x02 = cheat row (needs [0x89c661] & 0x8000); 0x01 =
             allowed for a flagged network player
    +8  u32  condition callback, or 0

A CHARACTER row's key is turned into a scancode at load by the keyboard layout
(`0x401a90`: the LOWEST scancode whose layout record holds the character,
shift state ignored). The layout tables sit behind the pointer array 0x5a1a80
(5-byte records {scancode, shift, char, u16}); this converter resolves them
through table 20 (0x5a0ca8, the UK layout) and records which, so the game sees
the same scancodes the engine builds on an English (UK) Windows. Letters and
digits are the same on every QWERTY table.

The callbacks the cheat rows use are named in `CALLBACKS` (decoded in the
doc); the rest are kept as addresses.

It also writes the DEBUG-OPTION table the cheat key O browses (0x5a8ab8,
stride 0x34, ended by the record whose +0x2c has bit 1 - 0x42c170 counts 76;
layout in docs/formats/unit-selection.md, handler FUN_00443520):

    +0x00 u8  kind: 1 yes/no, 2 number      +0x01/+0x05 s32 min / max
    +0x09 s32 fine step (Left/Right)        +0x0d s32 coarse step (Shift)
    +0x11 s32 multiplier                    +0x15/+0x17/+0x19 u16 lang label/yes/no
    +0x1b u32 bit mask                      +0x1f u8  storage 0 byte, 1 word,
    +0x20/+0x24/+0x28 the byte/word/dword target pointers   2 dword, 3 bit
    +0x2c u32 flags (bit 0 local to the issuer)   +0x30 on-change callback
"""

import json
import os
import struct
import sys

TABLE_VA = 0x5d5de8
STRIDE = 12
LAYOUT_PTRS = 0x5a1a80
LAYOUT_INDEX = 20          # 0x5a0ca8, UK
OPTIONS_VA = 0x5a8ab8
OPTION_STRIDE = 0x34

CALLBACKS = {
    0x4ff420: 'tab_held',        # [0x98e908] & 2
    0x4ff400: 'no_pause_menu',   # !([0x89c669] & 0x80000000)
    0x4ff3d0: 'o_held',          # [0x98e908] & 1
    0x4ff3e0: 'a_held',          # [0x98e908] & 0x28
}


def _sections(exe_bytes):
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


def _reader(blob):
    secs = _sections(blob)

    def rd(va, n):
        for lo, size, raddr, rsize in secs:
            if lo <= va < lo + size:
                off = va - lo
                b = blob[raddr + off: raddr + min(off + n, rsize)]
                return b + b'\0' * (n - len(b))
        raise ValueError('VA 0x%x outside the image' % va)
    return rd


def layout_lookup(rd, index):
    """char -> scancode as 0x401a90 resolves it: buckets by scancode 0..0xdc in
    order, records in file order inside a bucket, first char match wins."""
    base = struct.unpack('<I', rd(LAYOUT_PTRS + 4 * index, 4))[0]
    recs = []
    i = 0
    while True:
        b = rd(base + 5 * i, 5)
        if b[0] == 0:
            break
        recs.append(b)
        i += 1
    table = {}
    for sc in range(0xdd):
        for b in recs:
            if b[0] == sc and b[2] not in table:
                table[b[2]] = sc
    return base, table


def convert(game_dir):
    blob = open(os.path.join(game_dir, 'D3DPopTB.exe'), 'rb').read()
    rd = _reader(blob)
    lay_base, lay = layout_lookup(rd, LAYOUT_INDEX)
    rows = []
    r = 0
    while True:
        b = rd(TABLE_VA + STRIDE * r, STRIDE)
        if b[0] == 0:
            break
        key = b[0]
        event = struct.unpack('<I', b[1:5])[0]
        edge, mods, flags = b[5], b[6], b[7]
        cb = struct.unpack('<I', b[8:12])[0]
        kind = edge & 0x18
        scancode = key
        if kind == 0x10:
            scancode = lay.get(key, 0)      # 0x401a90 returns 0 when absent
        rows.append({
            'row': r, 'va': '0x%06x' % (TABLE_VA + STRIDE * r),
            'key': key, 'char': chr(key) if kind == 0x10 else '',
            'scancode': scancode, 'event': event, 'edge': edge,
            'mods': mods, 'flags': flags,
            'callback': CALLBACKS.get(cb, '0x%06x' % cb if cb else ''),
        })
        r += 1
    options = []
    i = 0
    while True:
        b = rd(OPTIONS_VA + OPTION_STRIDE * i, OPTION_STRIDE)
        flags = struct.unpack('<I', b[0x2c:0x30])[0]
        if flags & 2:
            break
        mn, mx, fine, coarse, mul = struct.unpack('<5i', b[1:0x15])
        label, yes, no = struct.unpack('<3H', b[0x15:0x1b])
        mask = struct.unpack('<I', b[0x1b:0x1f])[0]
        stor = b[0x1f]
        p20, p24, p28 = struct.unpack('<3I', b[0x20:0x2c])
        target = {0: p20, 1: p24, 2: p28, 3: p28}.get(stor, 0)
        options.append({
            'index': i, 'kind': b[0], 'min': mn, 'max': mx, 'fine': fine,
            'coarse': coarse, 'mul': mul, 'label': label, 'yes': yes, 'no': no,
            'mask': mask, 'storage': stor, 'target': '0x%06x' % target,
            'local': flags & 1,
        })
        i += 1
    return {
        'options': options,
        'source': 'tools/convert_key_table.py: D3DPopTB.exe 0x5d5de8 (12-byte rows), '
                  'character rows resolved through layout table %d (0x%06x)'
                  % (LAYOUT_INDEX, lay_base),
        'doc': 'docs/formats/menu-system.md 12.2, "The cheat keys"',
        'layout_table': LAYOUT_INDEX,
        'rows': rows,
    }


def main(argv):
    if len(argv) < 2:
        raise SystemExit(__doc__)
    game = argv[1]
    out = argv[2] if len(argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), '..', 'gamedata')
    doc = convert(game)
    n_cheat = sum(1 for x in doc['rows'] if x['flags'] & 2)
    assert len(doc['rows']) == 188, len(doc['rows'])
    assert n_cheat == 59, n_cheat
    assert len(doc['options']) == 76, len(doc['options'])
    path = os.path.join(out, 'key_table.json')
    with open(path, 'w') as f:
        json.dump(doc, f, indent=0, separators=(',', ':'))
        f.write('\n')
    print('key_table: %d rows (%d cheat) -> %s' % (len(doc['rows']), n_cheat, path))


if __name__ == '__main__':
    main(sys.argv)
