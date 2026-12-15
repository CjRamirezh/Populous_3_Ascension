#!/usr/bin/env python3
"""Generate a test level that grants every panel spell and building.

    tools/make_test_level.py [source-number] [dest-number]

Defaults: clone levl2128 ("Dead Sea", ~90% land — room to build anywhere)
into levl9990. The terrain .dat is copied unchanged; only the .hdr masks
are patched, using the layout decoded in docs/formats/level-dat.md and
settled in docs/formats/text-data.md:

    +0x00  uint16  spells,    bit i == M_SPELL id i          (ids 1-15)
    +0x02  uint16  spells,    bit i == M_SPELL id (i + 16)   (ids 16-21)
    +0x04  uint16  buildings, bit i == M_BUILDING id i       (ids 1-15)
    +0x06  uint16  buildings, bit i == M_BUILDING id (i+16)  (id 16)
    +0x38  16 bytes ASCII level name

Spell ids 18/20/21 (the guest-spell bits with no unlock curve) are set
too — harmless today because the panel maps no slot to them, and useful
the day guest spells exist.

Like everything in gamedata/, the output is regenerable: re-run this
script after re-running the converters. Never hand-edit the output.
"""
import struct
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GAMEDATA = ROOT / "gamedata"

NAME = b"ALL SPELLS TEST"


def main() -> None:
    src = sys.argv[1] if len(sys.argv) > 1 else "2128"
    dst = sys.argv[2] if len(sys.argv) > 2 else "9990"
    # Optional third argument: the gamedata dir (tools/convert_all.py --out).
    gd = Path(sys.argv[3]) if len(sys.argv) > 3 else GAMEDATA

    src_dat = gd / f"levl{src}.dat"
    src_hdr = gd / f"levl{src}.hdr"
    if not src_dat.exists() or not src_hdr.exists():
        sys.exit(f"missing {src_dat} / {src_hdr} — run tools/convert_assets.sh first")

    hdr = bytearray(src_hdr.read_bytes())
    sp_lo, sp_hi, bl_lo, bl_hi = struct.unpack_from("<HHHH", hdr, 0)

    sp_lo |= 0xFFFC          # spell ids 2..15 (1 = BURN, cut — leave as-is)
    sp_hi |= 0x003F          # spell ids 16..21
    bl_lo |= 0xE1FE          # building ids 1..8 (hut..firewarrior), 13..15
    bl_hi |= 0x0001          # building id 16 (second balloon-hut id)

    struct.pack_into("<HHHH", hdr, 0, sp_lo, sp_hi, bl_lo, bl_hi)
    hdr[0x38:0x48] = NAME.ljust(16, b"\x00")

    shutil.copyfile(src_dat, gd / f"levl{dst}.dat")
    (gd / f"levl{dst}.hdr").write_bytes(hdr)

    print(f"levl{dst}: cloned levl{src} terrain, masks "
          f"{sp_lo:04x} {sp_hi:04x} {bl_lo:04x} {bl_hi:04x}, name {NAME.decode()!r}")


if __name__ == "__main__":
    main()
