#!/usr/bin/env python3
"""`levl####.hdr` bytes 0..15 — what a level lets you cast and build.

    tools/level_masks.py <file-or-dir> [...]      report each header
    tools/level_masks.py --check <dir> [...]      assert the corpus invariants

Four little-endian `uint32` at the very front of the 616-byte sidecar:

    +0x00  spells,   bit i == M_SPELL id i      (PERMANENT — owned from frame 1)
    +0x04  buildings, bit i == M_BUILDING id i  (AVAILABILITY_PERMANENT)
    +0x08  buildings, same bit order            (AVAILABILITY_LEVEL)
    +0x0c  buildings, same bit order            (AVAILABILITY_ONCE)

This is not inference from the bytes; it is the engine's own layout. See
docs/formats/level-hdr-masks.md for the full trace. The short version:

  * `0x4854c0` zeroes 0x9a dwords (616 B) at `0x89b741` and reads the whole
    `.HDR` into it, so file byte N is at `0x89b741 + N`.
  * `0x42ca12` copies 14 dwords — header bytes 0..55 — to `0x96070a`, which
    `0x485e60` clears as 0x38 dwords = 4 players x 56 bytes. So the header's
    first 56 bytes ARE player 0's availability record.
  * `0x408dd0(id, player)` reads that record at +4 / +8 / +12 and returns
    1 / 2 / 3 — exactly `pop.h`'s AVAILABILITY_PERMANENT / _LEVEL / _ONCE.
    It is the handler for the AI-script opcode `BUILDING_TYPE`.
  * record+0 is the SPELL set: `0x4c2c40` / `0x4c2c60` set and clear bit `id`
    there, and the level-init loop at `0x42cac1` walks a 62-byte-stride table
    at `0x5a80d0` (22 entries, ids 0..21 = M_SPELL) passing the index as `id`.

Ids come from `pop.h` / `tools/symbols.json` (docs/formats/game-constants.md).
"""

import os
import struct
import sys

HDR_SIZE = 616

# M_SPELL, ids 1..21. Burn was cut before release, which is why it has no
# panel slot and no icon; the id stays reserved.
SPELLS = {
    1: 'Burn', 2: 'Blast', 3: 'Lightning', 4: 'Tornado', 5: 'Swarm',
    6: 'Invisibility', 7: 'Hypnotism', 8: 'Firestorm', 9: 'Ghost Army',
    10: 'Erosion', 11: 'Swamp', 12: 'Land Bridge', 13: 'Angel Of Death',
    14: 'Earthquake', 15: 'Flatten', 16: 'Volcano', 17: 'Convert',
    18: 'Armageddon', 19: 'Magical Shield', 20: 'Bloodlust', 21: 'Teleport',
}
SPELL_MAX_ID = 21

# M_BUILDING, ids 1..19. 1-16 are named by tools/symbols.json's cost block;
# 17-19 are not in it because they are not player-built. 17 is the Guard Post
# (see below), 18 the Vault of Knowledge, 19 the Prison.
BUILDINGS = {
    1: 'Small Hut', 2: 'Medium Hut', 3: 'Large Hut', 4: 'Drum Tower',
    5: 'Temple', 6: 'Spy Training Hut', 7: 'Warrior Training Hut',
    8: 'Firewarrior Training Hut', 9: 'Reconversion', 10: 'Wall Piece',
    11: 'Gate', 12: 'Curr OE Slot', 13: 'Boat Hut', 14: 'Boat Hut 2',
    15: 'Airship Hut', 16: 'Airship Hut 2', 17: 'Guard Post',
    18: 'Vault of Knowledge', 19: 'Prison',
}
BUILDING_MAX_ID = 19

AVAILABILITY = {0: 'none', 1: 'permanent', 2: 'level', 3: 'once'}

# `0x42caae` runs `set_permanent(17, player)` for every player at level init,
# unconditionally. So the Guard Post is available whatever the mask says —
# which is exactly what the playtester observed from the game ("all buildings are here,
# the guard post is bottom left", and it shows on every building tab).
ALWAYS_AVAILABLE_BUILDING = 17


class Header(object):
    __slots__ = ('path', 'raw', 'spell_mask', 'building_permanent',
                 'building_level', 'building_once', 'name', 'theme', 'objs')

    def __init__(self, path, raw):
        self.path = path
        self.raw = raw
        (self.spell_mask, self.building_permanent,
         self.building_level, self.building_once) = struct.unpack_from('<4I', raw, 0)
        self.name = raw[0x38:0x48].split(b'\0')[0].decode('latin1').strip()
        self.theme = raw[96]
        self.objs = raw[97]

    def spells(self):
        return [(i, SPELLS[i]) for i in range(1, SPELL_MAX_ID + 1)
                if self.spell_mask >> i & 1]

    def buildings(self, mask=None):
        m = self.building_permanent if mask is None else mask
        return [(i, BUILDINGS[i]) for i in range(1, BUILDING_MAX_ID + 1)
                if m >> i & 1]

    def building_availability(self, bid):
        """What `0x408dd0` would return for this building id, player 0."""
        bit = 1 << bid
        if self.building_once & bit:
            return 3
        if self.building_permanent & bit:
            return 1
        if self.building_level & bit:
            return 2
        return 0

    # --- invariants ---------------------------------------------------------
    #
    # Both fields pad every id ABOVE the last real one with a 1 bit, and the
    # two padding boundaries differ: bit 22 for spells (max id 21), bit 20 for
    # buildings (max id 19). Nothing in the file states either id-space size,
    # so this is a prediction rather than a restatement — and a one-off in
    # either table would break it.
    def spell_padding_ok(self):
        return self.spell_mask >> (SPELL_MAX_ID + 1) == (1 << (31 - SPELL_MAX_ID)) - 1

    def building_padding_ok(self):
        return self.building_permanent >> (BUILDING_MAX_ID + 1) == \
            (1 << (31 - BUILDING_MAX_ID)) - 1


def read(path):
    with open(path, 'rb') as f:
        raw = f.read()
    if len(raw) != HDR_SIZE:
        raise ValueError('%s: %d bytes, expected %d' % (path, len(raw), HDR_SIZE))
    return Header(path, raw)


def find_headers(root):
    """Every 616-byte `levl*.hdr` under `root` (case varies in the expansion)."""
    out = []
    if os.path.isfile(root):
        return [root]
    for dirpath, _dirs, files in os.walk(root):
        for fn in sorted(files):
            if not fn.lower().endswith('.hdr'):
                continue
            p = os.path.join(dirpath, fn)
            try:
                if os.path.getsize(p) == HDR_SIZE:
                    out.append(p)
            except OSError:
                pass
    return sorted(out)


def report(h):
    print('%-28s %-17s theme=%-3d objs=%d' %
          (os.path.basename(h.path), h.name, h.theme, h.objs))
    print('    spells    %08x  %s' %
          (h.spell_mask, ', '.join(n for _i, n in h.spells()) or '(none)'))
    print('    buildings %08x  %s' %
          (h.building_permanent, ', '.join(n for _i, n in h.buildings()) or '(none)'))
    if h.building_level or h.building_once:
        print('    LEVEL     %08x  %s' %
              (h.building_level, ', '.join(n for _i, n in h.buildings(h.building_level))))
        print('    ONCE      %08x  %s' %
              (h.building_once, ', '.join(n for _i, n in h.buildings(h.building_once))))


def check(paths):
    """Corpus invariants. Returns (failures, count)."""
    hs = []
    for p in paths:
        for f in find_headers(p):
            hs.append(read(f))
    bad = 0

    def fail(msg):
        nonlocal bad
        bad += 1
        print('  FAIL %s' % msg)

    print('  %d headers' % len(hs))
    for h in hs:
        b = os.path.basename(h.path)
        if not h.spell_padding_ok():
            fail('%s spell mask %08x: bits 22-31 are not all set'
                 % (b, h.spell_mask))
        if not h.building_padding_ok():
            fail('%s building mask %08x: bits 20-31 are not all set'
                 % (b, h.building_permanent))
        # A level cannot START you with a temporary building: LEVEL and ONCE
        # availability is what a Vault or Stone Head grants during play, and
        # the engine writes those masks at runtime (0x408e90).
        if h.building_level or h.building_once:
            fail('%s has non-zero building LEVEL/ONCE availability' % b)
    print('  %d invariant failures' % bad)
    return bad, len(hs)


def main(argv):
    if len(argv) > 1 and argv[1] == '--check':
        bad, n = check(argv[2:])
        return 1 if (bad or not n) else 0
    if len(argv) < 2:
        print(__doc__)
        return 2
    for a in argv[1:]:
        for f in find_headers(a):
            report(read(f))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
