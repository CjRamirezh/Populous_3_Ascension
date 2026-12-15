#!/usr/bin/env python3
"""Generate a FLAT test world at a constant altitude.

    tools/make_flat_level.py <altitude> <dest-number> [source-number]
    tools/make_flat_level.py 220 9992           -> gamedata/levl9992.dat/.hdr

A flat world is the only place our ground colour can be checked exactly. It
puts every cell at a known altitude, which removes -- in one move -- all four
of the things that made five sessions of screen-crop measurement contradict
each other:

  * shore blending, since there is no shore;
  * altitude mixing, since there is only one altitude;
  * perspective weighting, since every visible cell is the same;
  * object shadows, since nothing is built. The engine's light byte is
    `((shadow + 8) << 4)`, so empty flat ground is exactly L = 128, which is
    what tools/engine_ground.py predicts against.

The terrain block is 128x128 little-endian uint16 at offset 0. Everything else
in the file -- the object list included -- is copied from the source level, so
the header still names a theme and the level still loads. Objects will sit on
flat ground rather than where they were designed to, which does not matter for
a colour measurement and is why this is a TEST level, not a playable one.

Output is regenerable and gitignored; never hand-edit it.
"""
import os
import shutil
import struct
import sys

SIZE = 128
MAX_ALT = 1024


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    alt = int(sys.argv[1])
    dest_n = sys.argv[2]
    src_n = sys.argv[3] if len(sys.argv) > 3 else "2001"
    if not 0 <= alt <= MAX_ALT:
        print("altitude %d out of range 0..%d" % (alt, MAX_ALT))
        return 2

    here = os.path.dirname(os.path.abspath(__file__))
    gd = os.path.join(here, "..", "gamedata")
    src = os.path.join(gd, "levl%s.dat" % src_n)
    src_hdr = os.path.join(gd, "levl%s.hdr" % src_n)
    dst = os.path.join(gd, "levl%s.dat" % dest_n)
    dst_hdr = os.path.join(gd, "levl%s.hdr" % dest_n)
    if not os.path.exists(src):
        print("no %s" % src)
        return 1

    d = bytearray(open(src, "rb").read())
    for i in range(SIZE * SIZE):
        struct.pack_into("<H", d, i * 2, alt)
    open(dst, "wb").write(bytes(d))
    # The .hdr carries the theme (+96), which decides which bigf0 is sampled.
    if os.path.exists(src_hdr):
        shutil.copyfile(src_hdr, dst_hdr)
    print("levl%s: %d x %d at altitude %d (theme from levl%s.hdr)"
          % (dest_n, SIZE, SIZE, alt, src_n))
    return 0


if __name__ == "__main__":
    sys.exit(main())
