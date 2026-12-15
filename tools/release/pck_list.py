#!/usr/bin/env python3
import struct, sys
# List a Godot 4 .pck directory: "<size> <path>" per file. Used by build_mac.sh
# to fail a tester build that carries anything derived from the original game.
f = open(sys.argv[1], "rb")
assert f.read(4) == b"GDPC"
ver, ma, mi, pa, flags, base = struct.unpack("<IIIIIQ", f.read(28))
if ver >= 3:
    diroff, = struct.unpack("<Q", f.read(8))
f.read(64)
if ver >= 3: f.seek(diroff)
n, = struct.unpack("<I", f.read(4))
for _ in range(n):
    l, = struct.unpack("<I", f.read(4)); p = f.read(l).rstrip(b"\0").decode()
    off, size = struct.unpack("<QQ", f.read(16)); f.read(16); fl, = struct.unpack("<I", f.read(4))
    print(size, p)
