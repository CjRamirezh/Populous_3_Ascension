#!/usr/bin/env python3
"""The Rolling Demo replays — `rddata/RDnnnGM.DAT` + `GP` + `CP` + `GM.VER`.

    tools/rolling_demo.py <rddata dir> <levels dir> <out dir>     (convert)
    tools/rolling_demo.py --dump <rddata dir> <n>                 (print one)

Reference decoder for docs/formats/rolling-demo.md. Everything here is read in
D3DPopTB.exe (1.02); the addresses are in that document.

  GP  the local player's ORDERS: a record stream, one 18-byte payload per
      order {u32 desync check (FUN_004439d0), the 14-byte order slot}. Played
      by FUN_004b3920 straight through the order executor FUN_0043e8e0.
  CP  the local player's CAMERA: the same record stream, kind 10 = one camera
      key {u16 x, u16 y, s16 zoom*8, u16 bearing}, flags in the header's arg.
  GM  the snapshot: 858,468 bytes of the engine's globals 0x89d178..0x96eadb,
      read whole by FUN_00428210 and re-derived by FUN_00442b50.

A record header is 8 bytes {u32 game turn, u16 payload length, u8 kind, u8
arg}. A stream ends at the first header whose turn is -1 (or at EOF); the GP
file carries one more 8-byte FOOTER after that sentinel, {u32 start turn,
u32 end turn}, which FUN_004b28d0 reads from offset -8.

The six shipped snapshots were written by a September 1998 build whose data
segment sat 0x29b0a0 bytes higher than 1.02's: every POINTER stored in them
(thing links, the player records' shaman pointer) is off by that much, while
indices and the layout itself are 1.02's. `POINTER_DELTA` undoes it.
"""
import json
import os
import struct
import sys

SNAP_BASE = 0x89d178          # first byte of the dump (the game RNG)
SNAP_SIZE = 0xd1964           # 858,468
RNG = 0x89d178
INPUT_TURN = 0x89d184
GAME_TURN = 0x89d188
PLAYERS = 0x89d1c8            # 4 records, stride 0xc65
PLAYER_STRIDE = 0xc65
CELLS = 0x8a03e4              # 128*128 x 16 bytes, altitude s16 at +4
POOL = 0x8e0428               # [0x89037c] in 1.02: 2000 things x 0xb3
POOL_COUNT = 2000
THING = 0xb3
SNAP_VERSION = 0x96aa9e
PLAYER_COUNTS = (0x96eabf, 0x96eac0)
HEADER_COPY = 0x96ead0         # theme, objects world, header flags (0x442b50)
POINTER_DELTA = 0x29b0a0      # September-1998 build's data segment vs 1.02's
LEVEL_RECORD = 0x96070a       # per-player spell/building record (level-hdr-masks.md)
LEVEL_RECORD_STRIDE = 56

KIND_ORDER = 1                # GP: FUN_004b3920 executes kind 1 only
KIND_CAMERA = 10              # CP: FUN_004b4020 case 9 (kind - 1)
DEMO_TPS = 14                 # 0x4b36e0: [0x89d161] = 0x0e for the demo

# Order ids the six shipped GP files hold, and what 1.02's executor does with
# each (FUN_0043e8e0, jump table 0x4422c0 through index bytes 0x4423f0).
ORDER_NAMES = {
    0x0e: "place building plan (0x43eac9)",
    0x1e: "deselect all (0x444f60)",
    0x37: "chained action at target (0x444f60, link)",
    0x47: "select group a (0x43f572)",
    0x51: "cast spell on the spot (0x43fbec)",
    0x57: "action 0 at target (0x444f60)",
    0x58: "action 1 at target (0x444f60)",
    0x60: "vehicle: unload (0x440514)",
    0x67: "vehicle: passengers (0x4405ca)",
    0x6d: "drag select (0x440c65 -> 0x4449d0)",
    0x6e: "shaman: walk and cast (0x440c82)",
    0x6f: "no handler in 1.02 (default 0x442294)",
    0x7a: "reset chained-order counter (0x441600)",
    0x7b: "click a follower (0x441613)",
}


# --- the record streams --------------------------------------------------------

def read_stream(data, footer=False):
    """Records up to (not including) the -1 sentinel. Returns (records, footer).

    `footer` = the GP file's last 8 bytes {start, end}; None for CP."""
    body = data[:-8] if footer else data
    recs = []
    o = 0
    while o + 8 <= len(body):
        turn, ln, kind, arg = struct.unpack_from("<iHBB", body, o)
        if turn == -1:
            break
        recs.append({"turn": turn, "len": ln, "kind": kind, "arg": arg,
                     "payload": bytes(body[o + 8:o + 8 + ln]), "offset": o})
        o += 8 + ln
    foot = struct.unpack_from("<II", data, len(data) - 8) if footer else None
    return recs, foot


def orders(recs):
    """GP kind-1 payloads: {u32 check, u32 stamp, u32 a, u32 b, u8 id, u8 pad}."""
    out = []
    for r in recs:
        if r["kind"] != KIND_ORDER:
            continue
        check, stamp, a, b, oid, pad = struct.unpack_from("<IIIIBB", r["payload"], 0)
        out.append({"turn": r["turn"], "check": check, "stamp": stamp,
                    "a": a, "b": b, "id": oid, "pad": pad})
    return out


def cameras(recs):
    """CP kind-10 payloads (FUN_004b4020 case 9): x, y, zoom*8, bearing."""
    out = []
    for r in recs:
        if r["kind"] != KIND_CAMERA:
            continue
        x, y, z8, bearing = struct.unpack_from("<HHhH", r["payload"], 0)
        out.append({"turn": r["turn"], "flags": r["arg"], "x": x, "y": y,
                    "zoom8": z8, "bearing": bearing})
    return out


def check_nibbles(check):
    """FUN_004439d0's word, nibble by nibble (0x443aef..0x443b31)."""
    return {"rng": check & 0xf, "pop": (check >> 4) & 0xf,
            "free_lo_idx": (check >> 8) & 0xf, "free_lo_sum": (check >> 12) & 0xf,
            "free_hi_idx": (check >> 16) & 0xf, "free_hi_sum": (check >> 20) & 0xf}


def read_ver(data):
    ver, = struct.unpack_from("<I", data, 0)
    name = data[4:0x24].split(b"\0")[0].decode("latin-1")
    build = data[0x24:0x40].split(b"\0")[0].decode("latin-1")
    check, = struct.unpack_from("<I", data, 0x40)
    return {"version": ver, "name": name, "build": build, "check": check}


# --- the snapshot ------------------------------------------------------------

class Snapshot:
    def __init__(self, data):
        if len(data) != SNAP_SIZE:
            raise ValueError("snapshot is %d bytes, want %d" % (len(data), SNAP_SIZE))
        self.d = data

    def _o(self, addr):
        return addr - SNAP_BASE

    def u8(self, a):
        return self.d[self._o(a)]

    def s8(self, a):
        return struct.unpack_from("<b", self.d, self._o(a))[0]

    def u16(self, a):
        return struct.unpack_from("<H", self.d, self._o(a))[0]

    def s16(self, a):
        return struct.unpack_from("<h", self.d, self._o(a))[0]

    def u32(self, a):
        return struct.unpack_from("<I", self.d, self._o(a))[0]

    def s32(self, a):
        return struct.unpack_from("<i", self.d, self._o(a))[0]

    def altitudes(self):
        return [self.s16(CELLS + 16 * i + 4) for i in range(128 * 128)]

    def discs(self):
        """Every cell carrying the reincarnation-site bit 0x10000 (cell +0
        dword, set by FUN_0044ff80 mode 1 at 0x45024e) as [cell index, owner],
        owner = the nibble `cell[+0xb] & 0xf` minus 1 (0x45023c)."""
        out = []
        for i in range(128 * 128):
            if self.u32(CELLS + 16 * i) & 0x10000:
                out.append([i, (self.u8(CELLS + 16 * i + 0xb) & 0xf) - 1])
        return out

    def thing_addr(self, idx):
        return POOL + THING * idx

    def thing_of_pointer(self, ptr):
        """A stored pointer -> pool index (None for 0 / outside the pool)."""
        if ptr == 0:
            return None
        a = ptr - POINTER_DELTA
        if a < POOL or a >= POOL + THING * POOL_COUNT or (a - POOL) % THING:
            return None
        return (a - POOL) // THING

    def thing(self, idx):
        a = self.thing_addr(idx)
        return {
            "idx": self.u16(a + 0x24), "type": self.u8(a + 0x2a),
            "subtype": self.u8(a + 0x2b), "state": self.u8(a + 0x2c),
            "owner": self.s8(a + 0x2f), "x": self.u16(a + 0x3d),
            "y": self.u16(a + 0x3f), "z": self.s16(a + 0x41),
            "angle": self.u16(a + 0x26) & 0x7ff, "facing": self.u16(a + 0x5d) & 0x7ff,
            "flags": self.u32(a + 0xc),
            "flags2": self.u32(a + 0x10), "health": self.s16(a + 0x6e),
            "max_health": self.s16(a + 0x6c), "groups": self.u8(a + 0x7a),
        }

    def things(self):
        """Every LIVE thing: type byte non-zero (FUN_004ee300's test). A
        VEHICLE (type 4) also carries its passengers, `slots`: the thing
        indices in `+0x7a` u16[cap], slot 0 the driver, as many as its count
        `+0x9e` (docs/engine/decodes/vehicles.md, the record table)."""
        out = []
        for k in range(POOL_COUNT):
            a = self.thing_addr(k)
            if self.u8(a + 0x2a) != 0:
                t = self.thing(k)
                if t["type"] == 4:
                    n = max(0, self.s8(a + 0x9e))
                    t["slots"] = [self.u16(a + 0x7a + 2 * i) for i in range(6)
                                  if self.u16(a + 0x7a + 2 * i) != 0][:n]
                out.append(t)
        return out

    def pool(self):
        """Every pool record's check-word ingredients (FUN_004439d0's field
        sums, docs/formats/rolling-demo.md section 4), one row per record,
        in index order: [type +0x2a, rest, state-wheel +0x2e, hi_extra,
        dying].

        rest = +0x2b +0x2c +0x2f(s8) +0x5d +0x3d +0x3f +0x41 (s16); hi_extra =
        +0x5f +0x61 (s16, counted only for the index >= 640 list). The record's
        own index +0x24 is added by the sum (it is also the `index * ordinal`
        factor), so it is not stored. `dying` is +0x0c bit 0: a deleted
        record still on the DYING list (FUN_004edcf0 sets it with +0x2e = 3;
        the turn's step 13 at 0x4ec94c counts +0x2e down and frees the record
        at 0), which the rebuild FUN_004ee300 puts back on the dying list
        rather than a free one (0x4ee349)."""
        out = []
        for k in range(POOL_COUNT):
            a = self.thing_addr(k)
            rest = (self.u8(a + 0x2b) + self.u8(a + 0x2c) + self.s8(a + 0x2f)
                    + self.s16(a + 0x5d) + self.s16(a + 0x3d)
                    + self.s16(a + 0x3f) + self.s16(a + 0x41))
            out.append([self.u8(a + 0x2a), rest, self.u8(a + 0x2e),
                        self.s16(a + 0x5f) + self.s16(a + 0x61),
                        self.u32(a + 0xc) & 1])
            assert self.u16(a + 0x24) == k, "pool record %d holds index %d" % (k, self.u16(a + 0x24))
        return out

    def player(self, p):
        a = PLAYERS + PLAYER_STRIDE * p
        r = LEVEL_RECORD + LEVEL_RECORD_STRIDE * p
        return {
            "mana": self.s32(a + 0x94d),
            "spells": self.u32(r + 0x00), "buildings_mask": self.u32(r + 0x04),
            "charge_off": self.u32(r + 0x10),
            "charges": [self.u8(r + 0x14 + i) & 0xf for i in range(32)],
            "in_play": self.u8(a + 0xc20), "kind": self.u8(a + 0xc1f),
            "cam_x": self.u16(a + 0x24), "cam_y": self.u16(a + 0x26),
            "cam_bearing": self.u16(a + 0x32) & 0x7ff, "cam_zoom": self.s16(a + 0x34),
            "population": self.s32(a + 0x91d), "buildings": self.s32(a + 0x925),
            "shaman": self.thing_of_pointer(self.u32(a + 0x89d)),
        }

    def summary(self):
        return {
            "rng": self.u32(RNG), "input_turn": self.u32(INPUT_TURN),
            "game_turn": self.u32(GAME_TURN), "version": self.u8(SNAP_VERSION),
            "player_counts": [self.u8(a) for a in PLAYER_COUNTS],
            "theme": self.u8(HEADER_COPY), "objects_world": self.u8(HEADER_COPY + 1),
            "header_flags": self.u8(HEADER_COPY + 2),
            "players": [self.player(p) for p in range(4)],
        }


# --- which level ---------------------------------------------------------------

def level_altitudes(path):
    with open(path, "rb") as f:
        d = f.read(32768)
    if len(d) < 32768:
        return None
    return list(struct.unpack("<16384H", d))


def identify_level(alt, levels_dir):
    """The level whose LAND best overlaps the snapshot's (intersection over
    union of `alt > 0`). Returns (name, iou) ranked best first."""
    ranked = []
    for name in sorted(os.listdir(levels_dir)):
        if not (name.lower().startswith("levl2") and name.lower().endswith(".dat")):
            continue
        la = level_altitudes(os.path.join(levels_dir, name))
        if la is None:
            continue
        inter = sum(1 for a, b in zip(alt, la) if a > 0 and b > 0)
        uni = sum(1 for a, b in zip(alt, la) if a > 0 or b > 0)
        ranked.append((inter / max(uni, 1), name.lower()))
    ranked.sort(reverse=True)
    return ranked


def header_theme(levels_dir, name):
    p = os.path.join(levels_dir, name.replace(".dat", ".hdr"))
    if not os.path.exists(p):
        return None
    with open(p, "rb") as f:
        h = f.read()
    return h[96] if len(h) > 96 else None


# --- one replay ------------------------------------------------------------------

def load_replay(rddata, n):
    def rd(kind, ext="DAT"):
        with open(os.path.join(rddata, "RD%03d%s.%s" % (n, kind, ext)), "rb") as f:
            return f.read()
    gp_recs, footer = read_stream(rd("GP"), footer=True)
    cp_recs, _ = read_stream(rd("CP"))
    return {"gp": gp_recs, "footer": footer, "cp": cp_recs,
            "ver": read_ver(rd("GM", "VER")), "snap": Snapshot(rd("GM"))}


def convert(rddata, levels_dir, n):
    r = load_replay(rddata, n)
    snap = r["snap"]
    alt = snap.altitudes()
    ranked = identify_level(alt, levels_dir)
    level = ranked[0][1]
    base = level_altitudes(os.path.join(levels_dir, level))
    patch = [[i, a] for i, (a, b) in enumerate(zip(alt, base)) if a != b]
    summ = snap.summary()
    start, end = r["footer"]
    # the GP stream's last record is the terminator {end turn, 0, kind 0}
    term = r["gp"][-1]["turn"] if r["gp"] and r["gp"][-1]["kind"] == 0 else None
    return {
        "game": n,
        "source": "rddata/RD%03d{GM,GP,CP}.DAT" % n,
        "ver": r["ver"],
        "level": int(level[4:8]),
        "level_file": level,
        "level_iou": round(ranked[0][0], 4),
        "level_theme": header_theme(levels_dir, level),
        "start_turn": start,
        "end_turn": end,
        "terminator_turn": term,
        "tps": DEMO_TPS,
        "snapshot": summ,
        "altitude_patch": patch,
        "disc": snap.discs(),
        "things": snap.things(),
        "pool": snap.pool(),
        "orders": orders(r["gp"]),
        "camera": cameras(r["cp"]),
        "cp_end_turn": r["cp"][-1]["turn"] if r["cp"] else None,
    }


def main(argv):
    if len(argv) >= 3 and argv[0] == "--dump":
        r = load_replay(argv[1], int(argv[2]))
        print(json.dumps({"ver": r["ver"], "footer": r["footer"],
                          "snapshot": r["snap"].summary(),
                          "orders": orders(r["gp"])}, indent=1))
        return 0
    if len(argv) != 3:
        print(__doc__)
        return 2
    rddata, levels_dir, out = argv
    os.makedirs(out, exist_ok=True)
    n = 1
    wrote = 0
    while os.path.exists(os.path.join(rddata, "RD%03dGM.DAT" % n)):
        d = convert(rddata, levels_dir, n)
        path = os.path.join(out, "rd%03d.json" % n)
        with open(path, "w") as f:
            json.dump(d, f, separators=(",", ":"))
            f.write("\n")
        print("rolling demo %d: %s iou %.3f turns %d..%d, %d things, %d orders, %d camera keys"
              % (n, d["level_file"], d["level_iou"], d["start_turn"], d["end_turn"],
                 len(d["things"]), len(d["orders"]), len(d["camera"])))
        wrote += 1
        n += 1
    return 0 if wrote else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
