#!/usr/bin/env python3
"""Dump the object records of a Populous level as JSON.

    tools/dump_objects.py <levl####.dat> [more.dat ...] [-o out.json]
    tools/dump_objects.py gamedata/levl2001.dat --stats

Reference decoder for the object block documented in docs/formats/level-dat.md.

CONFIRMED across all 42 campaign levels: records are 55 bytes, starting at
0x14000 + 64, running to the last non-zero byte of the file. Position is 16-bit
fixed point with 512 sub-units per cell (65536/512 = 128 = the grid width), so
it wraps toroidally for free; the integer cell is `value >> 9` (truncate, not
round).

Confidence per field: position and owner HIGH, type MEDIUM, subtype LOW.
Type IDs are NOT yet mapped to real entity names.

The record array is VARIABLE LENGTH per level. Do not read a fixed record
count -- that pulls in zero padding which decodes to cell (0,0) and was what
made earlier coordinate analysis fail. See docs/formats/level-dat.md.
"""
import argparse
import json
import os
import struct
import sys

GRID = 128
ALT_OFF = 0x0000
OBJ_OFF = 0x14000
HEADER = 64          # 4 x 16-byte entries with ids 1,2,3,4
STRIDE = 55
FULL_SIZE = 192137

# Record field offsets (see docs/formats/level-dat.md)
F_TYPE = 3
F_SUBTYPE = 4
F_OWNER = 5
F_X = 6
F_Y = 8

SUBCELL_BITS = 9     # 512 sub-units per cell
OWNER_NEUTRAL = 255


def read_altitudes(blob):
    """uint16[128*128] little-endian, row-major (i = y*128 + x). Sea level 0."""
    return struct.unpack_from("<%dH" % (GRID * GRID), blob, ALT_OFF)


def object_records(blob):
    """Yield the raw 55-byte records, skipping all-zero ones.

    The array ends at the last non-zero byte in the file, NOT at a fixed
    offset -- levels range from 2,439 to 46,824 bytes of records.
    """
    end = len(blob)
    while end > OBJ_OFF and blob[end - 1] == 0:
        end -= 1
    body = blob[OBJ_OFF + HEADER:end]
    for i in range(0, len(body), STRIDE):
        rec = body[i:i + STRIDE]
        if len(rec) < STRIDE:
            rec = rec.ljust(STRIDE, b"\0")
        if any(rec):
            yield rec


# --- The engine's own framing -------------------------------------------
#
# D3DPopTB.exe's level loader (0x484a40) freads the file in fixed chunks:
#   0x8000 altitudes, 0x4000 x3 (two discarded, the third sets a per-cell
#   flag), 0x40 (four 16-byte per-player entries), 3 bytes, then TWENTY reads
#   of 0x157c = 5500 bytes, each processed as ONE HUNDRED 55-byte records at
#   0x484edc. So the array is exactly 2000 fixed slots starting at 0x14043,
#   and a slot is live iff its TYPE byte is non-zero (`cmp byte [esi], bl`).
#
# That is three bytes later than this decoder's OBJ_OFF + HEADER, and every
# field offset here is correspondingly three larger. The two framings pick out
# the same bytes and, checked over all 67 shipped levels, the same record set —
# `object_slots()` below is the engine's version, kept so the equivalence can
# be asserted rather than assumed. It also explains the three non-zero bytes
# that appear at +0..+2 of record 0 in every level and nowhere else: they are
# the 3-byte mini-header at 0x14040, not part of any record.
ARRAY_OFF = 0x14043
SLOT_COUNT = 2000
E_TO_D = 3           # engine record offset + 3 = this decoder's offset


def object_slots(blob):
    """Yield (slot, record) using the engine's framing: 2000 fixed slots, live
    iff the type byte is non-zero. `slot` is 1-based, which is the value the
    reference lists in type-6 state records use.

    The record is handed back in THIS decoder's window (starting three bytes
    before the engine's, at OBJ_OFF + HEADER + 55*k) so every offset in this
    file means the same thing everywhere. Only the liveness test and the slot
    numbering come from the engine.
    """
    for k in range(SLOT_COUNT):
        o = OBJ_OFF + HEADER + k * STRIDE
        rec = blob[o:o + STRIDE]
        if len(rec) < STRIDE:
            rec = rec.ljust(STRIDE, b"\0")
        if rec[F_SUBTYPE] != 0:
            yield k + 1, rec


# --- Per-object state, +10..+41 ------------------------------------------
#
# The state region is a UNION keyed on the TYPE byte (+4). apply_object_state
# at 0x485b00 switches on it through a 7-entry jump table at 0x485db8:
# types 1/5/6/7 have handlers, types 2/3/4 fall through (2's one field is read
# in the loader itself), and nothing else exists.
#
# Confidence per field is in docs/formats/level-dat.md.
S_ANGLE = 10          # types 2 and 5: see below
S_GRANT_TYPE = 10     # type 6 model 2
S_GRANT_MODEL = 11
S_GRANT_AVAIL = 12
S_REFS = 16           # type 6 model 6: ten u16 object references

TYPE_PERSON, TYPE_BUILDING, TYPE_VEHICLE = 1, 2, 4
TYPE_SCENERY, TYPE_GENERAL, TYPE_EFFECT = 5, 6, 7

# pop.h thing types, used by the grant record's "what does this give you" byte.
GRANT_TYPES = {2: "building", 6: "general", 11: "spell"}
AVAILABILITY = {1: "permanent", 2: "level", 3: "once"}

# A full turn. Building direction is `angle >> 9` in the engine (`sar eax, 9`
# at 0x484f86), giving 0..3, so a quarter turn is 512 and a turn is 2048.
ANGLE_TURN = 2048
ANGLE_QUARTER = 512


def u16(rec, o):
    return rec[o] | (rec[o + 1] << 8)


def u32(rec, o):
    return u16(rec, o) | (u16(rec, o + 2) << 16)


def i16(rec, o):
    v = u16(rec, o)
    return v - 65536 if v >= 32768 else v


def decode_state(rec):
    """Decode +10..+41 for one record. Returns {} where the engine reads nothing.

    Every field here is one the engine demonstrably loads; bytes that are
    non-zero in the files but never read are listed in the docs, not here.
    """
    # Local names follow pop.h: t = thing TYPE (+4), model = the byte at +3.
    # (decode()'s "type"/"subtype" keys now agree; they used to be swapped.)
    t, model = rec[F_SUBTYPE], rec[F_TYPE]
    if t == TYPE_BUILDING:
        # 0x484f74: `mov eax,[esi+6]` (a DWORD at +10) then `sar eax,9`.
        a = u32(rec, 10)
        return {"angle": a, "facing": a >> 9}
    if t == TYPE_SCENERY:
        # 0x485be2: `mov ax,[ecx+0xa]` (a WORD at +13) -> Thing+0x26, which
        # 0x486799 puts through the identical `sar 9` into the identical
        # placement parameter slot as the building angle above.
        a = u16(rec, 13)
        return {"angle": a, "facing": a >> 9}
    if t == TYPE_GENERAL and model == 2:
        # 0x485c9b. A GRANT: what a stone head / Vault gives when used.
        return {
            "grant_type": rec[10],
            "grant_type_name": GRANT_TYPES.get(rec[10], "?"),
            "grant_model": rec[11],
            "availability": rec[12],
            "availability_name": AVAILABILITY.get(rec[12], "?"),
            "b13": rec[13],
            "extra": u32(rec, 14),
        }
    if t == TYPE_GENERAL and model == 6:
        # 0x485d00. Ten u16 references to other slots of THIS level, copied to
        # Thing+0x72 and dereferenced as `[v*4 + 0x890390]` at 0x4866f2.
        return {
            "state": rec[10],
            "b11": rec[11],
            "b12": rec[12],
            "b13": rec[13],
            "w14": u16(rec, 14),
            "refs": [u16(rec, S_REFS + 2 * i) for i in range(10)],
            "i36": i16(rec, 36),
            "b38": rec[38],
            "b39": rec[39],
            "w40": u16(rec, 40),
        }
    if t == TYPE_EFFECT:
        # 0x485da0: the low words of the dwords at +10 and +14.
        return {"a": u16(rec, 10), "b": u16(rec, 14)}
    return {}


def decode(rec):
    wx = rec[F_X] | (rec[F_X + 1] << 8)
    wy = rec[F_Y] | (rec[F_Y + 1] << 8)
    out = {
        # pop.h naming (corrected 2026-10-20 - these two were swapped): "type"
        # is the THING TYPE at +4 (2 building, 5 scenery ...) and "subtype" is
        # the byte at +3 (the building/scenery/person kind), as sim/LevelObjects.gd
        # reads them. The levl2061 wood piles are type 5 subtype 11.
        "type": rec[F_SUBTYPE],
        "subtype": rec[F_TYPE],
        "owner": rec[F_OWNER],
        "x": wx >> SUBCELL_BITS,
        "y": wy >> SUBCELL_BITS,
        "wx": wx,
        "wy": wy,
    }
    st = decode_state(rec)
    if st:
        out["state"] = st
    return out


def load_level(path):
    blob = open(path, "rb").read()
    if len(blob) != FULL_SIZE:
        raise ValueError(
            "%s is %d bytes, not a full-size campaign level (%d). Small levl* "
            "files are stubs/metadata, not maps." % (path, len(blob), FULL_SIZE))
    alt = read_altitudes(blob)
    objs = [decode(r) for r in object_records(blob)]
    return alt, objs


def on_land(alt, x, y):
    return alt[(y % GRID) * GRID + (x % GRID)] > 0


def near_land(alt, x, y):
    return any(on_land(alt, x + dx, y + dy)
               for dx in (-1, 0, 1) for dy in (-1, 0, 1))


def stats(name, alt, objs):
    """Sanity figures. A correct decode puts ~99% of objects on or beside land."""
    land = sum(1 for v in alt if v > 0) / float(len(alt))
    onl = sum(1 for o in objs if on_land(alt, o["x"], o["y"]))
    nearl = sum(1 for o in objs if near_land(alt, o["x"], o["y"]))
    owners = {}
    types = {}
    for o in objs:
        owners[o["owner"]] = owners.get(o["owner"], 0) + 1
        types[o["type"]] = types.get(o["type"], 0) + 1
    n = len(objs) or 1
    tribes = sorted(k for k in owners if k != OWNER_NEUTRAL)
    print("%s: %d objects" % (name, len(objs)))
    print("   land fraction (chance baseline) : %.3f" % land)
    print("   on land                         : %d (%.3f)" % (onl, onl / float(n)))
    print("   on or adjacent to land          : %d (%.3f)" % (nearl, nearl / float(n)))
    print("   tribes present                  : %s (+%d neutral)"
          % (tribes or "none", owners.get(OWNER_NEUTRAL, 0)))
    print("   owner counts                    : %s" % dict(sorted(owners.items())))
    print("   top types                       : %s"
          % dict(sorted(types.items(), key=lambda kv: -kv[1])[:8]))


def state_report(name, blob):
    """Human-readable dump of the decoded +10..+41 state region."""
    print("%s" % name)
    for slot, rec in object_slots(blob):
        st = decode_state(rec)
        if not st:
            continue
        d = decode(rec)
        print("  slot %-4d type %-2d model %-3d owner %-3d (%3d,%3d)  %s"
              % (slot, d["type"], d["subtype"], d["owner"], d["x"], d["y"],
                 {k: v for k, v in st.items() if v not in (0, [], "?")}))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("levels", nargs="+", help="levl####.dat files")
    ap.add_argument("-o", "--out", help="write JSON here (default: stdout)")
    ap.add_argument("--stats", action="store_true",
                    help="print decode sanity figures to stderr instead of JSON")
    ap.add_argument("--state", action="store_true",
                    help="print the decoded per-object state region (+10..+41)")
    args = ap.parse_args(argv)

    result = {}
    for path in args.levels:
        name = os.path.splitext(os.path.basename(path))[0]
        alt, objs = load_level(path)
        result[name] = objs
        if args.stats:
            stats(name, alt, objs)
        if args.state:
            state_report(name, open(path, "rb").read())

    if args.stats or args.state:
        return 0
    text = json.dumps(result if len(result) > 1 else next(iter(result.values())),
                      indent=1)
    if args.out:
        with open(args.out, "w") as f:
            f.write(text)
        print("wrote %s" % args.out, file=sys.stderr)
    else:
        print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
