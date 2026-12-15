#!/usr/bin/env python3
"""WHICH MODEL IS WHICH THING, read from the engine -> gamedata/models/model_ids.json.

    tools/convert_model_ids.py <path-to-extracted-game> [gamedata-dir]

Until this, "obj145 is the brave hut" was a list of identifications made by
eye (docs/formats/models.md, "Object identification"), stitched to the
engine's own ids with a "+38 dev-block shift". Both halves are replaced here
by what D3DPopTB.exe and the OBJS files actually say.

THE ENGINE'S RULE (docs/formats/models.md, "Which model a thing draws"):

  * Every model-drawn thing carries its model id in `thing+0x33` and its DRAW
    TYPE in `thing+0x3a`, both written by ONE setter, `FUN_004ee700(&t[+0x33],
    draw_type, id)` (0x4ee700). The per-frame dispatcher `FUN_0046ec80` maps
    the draw type to a draw CLASS through the 11-byte table at 0x5a6af8
    (byte +0); class 3 is the model drawer `FUN_004708d0` (through the
    pointer at 0x74a348, set at 0x46e04f), class 4 the construction drawer
    `LAB_00471c40`, class 0xf `FUN_00471490`.
  * `thing+0x33` indexes the OBJS array of the LOADED world (pointer
    0x895ec1, stride 0x36). The world is level header byte +97, with world 0
    redirected to world 2 (`FUN_0040c670`). So the id is world-RELATIVE: the
    same id is a different mesh in world 6 than in world 2 (the trees).
  * The id comes from a per-type table: buildings `0x5a7228` stride 76
    (+0 shape, +0xc draw type, +0x33 dwelling size byte, +0x49 flags; dwellings
    via SetBuildingShape 0x40b170), scenery `0x5a79b0` stride 24 (+0 draw
    type, +0xa id; FUN_004a66c0 overrides 14/18/19), vehicles `0x5a7938`
    stride 23 (+4 id), hut dressing `0x5a7818` stride 12 (+0 id, +4 draw
    type) — or an immediate at the setter's call site (collected below by a
    linear sweep, every one with its address).

THE WORLD REMAP: we render everything from world 0's file (models0-0.obj),
which the game never loads. For every shipped world this finds, per engine
id, the world-0 object that is BYTE-IDENTICAL — PNTS block and every FACS
byte but +0..+1 (the runtime normal slot the drawer overwrites, 0x470bxx).
Every one of worlds 2-7's models has exactly one such twin; the old "+38"
rule is right only from id 62 up.

Nothing here is patched by constant.dat: none of the 341 binding rows at
0x5aa5f0 targets a field read below (checked when this was written; the
converter re-checks and refuses to run if that changes).
"""
import json
import os
import struct
import sys
import hashlib

import capstone
import pefile

HERE = os.path.dirname(os.path.abspath(__file__))

# --- tables in D3DPopTB.exe -------------------------------------------------
DRAWTYPE_VA, DRAWTYPE_STRIDE, DRAWTYPE_COUNT = 0x5a6af8, 11, 53   # 53 = 0xff terminator
BLDG_VA, BLDG_STRIDE, BLDG_COUNT = 0x5a7228, 76, 20
SCEN_VA, SCEN_STRIDE, SCEN_COUNT = 0x5a79b0, 24, 20
VEH_VA, VEH_STRIDE, VEH_COUNT = 0x5a7938, 23, 5
DRESS_VA, DRESS_STRIDE, DRESS_COUNT = 0x5a7818, 12, 4
TRIBE_TILE_VA = 0x5aa218          # 256 bytes; bit 0 = tile shifts by owner
SETTER_VA = 0x4ee700
BIND_VA, BIND_STRIDE, BIND_COUNT = 0x5aa5f0, 31, 341

# The model drawer's class per draw type (FUN_0046ec80's switch).
MODEL_CLASSES = {3: "model (FUN_004708d0 via 0x74a348)",
                 4: "construction (LAB_00471c40 via 0x74a34c)",
                 0xf: "model, no tilt (FUN_00471490)",
                 0xc: "one FACS face (FUN_00470160, building debris)",
                 0xe: "draws the thing linked at +0x68"}

# The dwelling variant bases are immediates in SetBuildingShape (0x40b170):
# `add ax, imm16` at these addresses, chosen by rand % 3 (0x40b1ca div).
DWELL_IMM = {0: 0x40b1de, 1: 0x40b1e9, 2: 0x40b1f2}

# Debug thing-name switch (0x401c25..): per thing type `cmp eax, N-1 ; ja ;
# jmp [eax*4 + T]`, every case `push <utf-16 name>`. (type, table, count)
NAME_TABLES = {"type": (0x402aac, 11), "person": (0x402ad8, 8),
               "building": (0x402af8, 19), "creature": (0x402b44, 7),
               "vehicle": (0x402b60, 4), "scenery": (0x402b70, 19),
               "general": (0x402bbc, 10), "effect": (0x402be4, 93),
               "shot": (0x402d58, 8), "internal": (0x402d78, 19),
               "spell": (0x402dc4, 21)}

# Thing-type create dispatcher FUN_004ed580: which init owns each type, so the
# literal sites below can be labelled with the thing they belong to.
TYPE_INITS = {1: 0x4d23d0, 2: 0x402ec0, 3: 0x445940, 4: 0x4631b0,
              5: 0x4a5ef0, 6: 0x4fa530, 7: 0x509c10, 8: 0x4bab10,
              9: 0x4b8070, 10: 0x500a30, 11: 0x4c14c0}


class Exe:
    def __init__(self, path):
        self.pe = pefile.PE(path, fast_load=True)
        self.base = self.pe.OPTIONAL_HEADER.ImageBase
        self.secs = []
        for s in self.pe.sections:
            lo = self.base + s.VirtualAddress
            self.secs.append((lo, lo + max(s.Misc_VirtualSize, s.SizeOfRawData),
                              s.get_data(), s))

    def rd(self, va, n):
        for lo, hi, d, _ in self.secs:
            if lo <= va < hi:
                b = d[va - lo:va - lo + n]
                return b + bytes(n - len(b))
        raise KeyError(hex(va))

    def u8(self, va): return self.rd(va, 1)[0]
    def s8(self, va): return struct.unpack("<b", self.rd(va, 1))[0]
    def u16(self, va): return struct.unpack("<H", self.rd(va, 2))[0]
    def s16(self, va): return struct.unpack("<h", self.rd(va, 2))[0]
    def u32(self, va): return struct.unpack("<I", self.rd(va, 4))[0]

    def ustr(self, va):
        out = b""
        while True:
            c = self.rd(va, 2)
            if c == b"\0\0":
                return out.decode("utf-16le", "replace")
            out += c
            va += 2

    def text(self):
        for lo, hi, d, s in self.secs:
            if s.Characteristics & 0x20000000:
                yield lo, d


def names(exe):
    out = {}
    for kind, (table, n) in NAME_TABLES.items():
        row = {}
        for k in range(n):
            tgt = exe.u32(table + 4 * k)
            b = exe.rd(tgt, 5)
            if b[0] == 0x68:
                row[k + 1] = exe.ustr(struct.unpack_from("<I", b, 1)[0])
        out[kind] = row
    return out


def binding_targets(exe):
    t = []
    for i in range(BIND_COUNT):
        b = BIND_VA + BIND_STRIDE * i
        t.append((exe.rd(b, 25).split(b"\0")[0].decode("latin1"), exe.u32(b + 27)))
    return t


def setter_sites(exe):
    """Linear-sweep .text; for every `call 0x4ee700` report the immediates
    pushed for (draw_type, id). Pushes run right-to-left: id, draw type, ptr."""
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
    md.skipdata = True
    sites = []
    for lo, data in exe.text():
        window = []
        for ins in md.disasm(data, lo):
            if ins.mnemonic == "call" and ins.op_str.startswith("0x"):
                if int(ins.op_str, 16) == SETTER_VA:
                    pushes = [w for w in window if w.mnemonic == "push"][-3:]
                    imm = []
                    for p in pushes:
                        try:
                            imm.append(int(p.op_str, 0))
                        except ValueError:
                            imm.append(None)
                    # imm = [id, draw_type, ptr] in push order
                    if len(imm) == 3 and imm[0] is not None and imm[1] is not None:
                        sites.append({"va": "0x%x" % ins.address,
                                      "draw_type": imm[1], "model": imm[0]})
                window = []
                continue
            window.append(ins)
            if len(window) > 12:
                window.pop(0)
    return sites


# --- OBJS / PNTS / FACS -----------------------------------------------------
def find(objdir, stem):
    for n in os.listdir(objdir):
        if n.lower() == stem.lower():
            return os.path.join(objdir, n)
    return None


def load_world(objdir, w):
    s = "0-%d" % w
    P = open(find(objdir, "pnts%s.dat" % s), "rb").read()
    F = open(find(objdir, "facs%s.dat" % s), "rb").read()
    O = open(find(objdir, "objs%s.dat" % s), "rb").read()
    keys = []
    for i in range(len(O) // 54):
        nf, np_ = struct.unpack_from("<hh", O, i * 54 + 2)
        sf, _ef, sp, _ep = struct.unpack_from("<4I", O, i * 54 + 16)
        if nf <= 0 or np_ <= 0:
            keys.append(None)
            continue
        pts = P[(sp - 1) * 6:(sp - 1 + np_) * 6]
        fac = b"".join(F[(sf - 1 + k) * 60 + 2:(sf - 1 + k) * 60 + 60] for k in range(nf))
        keys.append(hashlib.sha1(pts + b"|" + fac).hexdigest())
    return keys


def world_remap(objdir):
    w0 = load_world(objdir, 0)
    index = {}
    for i, k in enumerate(w0):
        if k:
            index.setdefault(k, []).append(i)
    remap, reach = {}, set()
    for w in range(1, 9):
        if not find(objdir, "objs0-%d.dat" % w):
            continue
        row = {}
        for i, k in enumerate(load_world(objdir, w)):
            if k is None:
                continue
            twins = index.get(k, [])
            row[str(i)] = twins[0] if len(twins) == 1 else (twins or None)
            if 2 <= w <= 7:
                reach.update(twins)
        remap[str(w)] = row
    unreachable = sorted(i for i, k in enumerate(w0) if k and i not in reach)
    return remap, unreachable


def convert(game, out_dir):
    exe = Exe(os.path.join(game, "D3DPopTB.exe"))
    objdir = os.path.join(game, "objects")

    # Refuse to run on a table constant.dat could patch: the fields read here
    # must be compiled-and-final (see the header).
    ranges = [(BLDG_VA, BLDG_VA + BLDG_STRIDE * BLDG_COUNT, BLDG_STRIDE, {0, 1, 0xc, 0xd, 0x33, 0x35, 0x3e, 0x3f, 0x49}),
              (SCEN_VA, SCEN_VA + SCEN_STRIDE * SCEN_COUNT, SCEN_STRIDE, {0, 1, 0xa, 0xb, 0x13, 0x15}),
              (VEH_VA, VEH_VA + VEH_STRIDE * VEH_COUNT, VEH_STRIDE, {4, 5}),
              (DRESS_VA, DRESS_VA + DRESS_STRIDE * DRESS_COUNT, DRESS_STRIDE, set(range(8))),
              (DRAWTYPE_VA, DRAWTYPE_VA + DRAWTYPE_STRIDE * DRAWTYPE_COUNT, DRAWTYPE_STRIDE, {0})]
    for name, tgt in binding_targets(exe):
        for lo, hi, st, fields in ranges:
            if lo <= tgt < hi and (tgt - lo) % st in fields:
                sys.exit("constant.dat binding %s patches 0x%x — a model field is "
                         "not compiled-final any more; this converter must apply it" % (name, tgt))

    nm = names(exe)
    draw_class = {t: exe.u8(DRAWTYPE_VA + DRAWTYPE_STRIDE * t) for t in range(DRAWTYPE_COUNT)}
    model_dts = sorted(t for t, c in draw_class.items() if c in MODEL_CLASSES)

    dwell = {}
    for k, va in DWELL_IMM.items():
        b = exe.rd(va, 4)
        if b[:2] != b"\x66\x05":
            sys.exit("SetBuildingShape immediate moved: 0x%x is %s" % (va, b.hex()))
        dwell[k] = struct.unpack_from("<H", b, 2)[0]

    buildings = []
    for i in range(1, BLDG_COUNT):
        b = BLDG_VA + BLDG_STRIDE * i
        flags = exe.u8(b + 0x49)
        rec = {"subtype": i, "name": nm["building"].get(i, ""),
               "shape": exe.s16(b), "draw_type": exe.u16(b + 0xc),
               "draw_class": draw_class.get(exe.u16(b + 0xc)),
               "flags": flags, "per_tribe": bool(flags & 0x40),
               "dwelling": bool(flags & 0x20),
               "dressing_chance": exe.s16(b + 0x3e) != 0,
               # typerec +0x35: the footprint light bias a STANDING building casts
               # (FUN_00450d50, docs/engine/unmapped/0x401000-0x460000.md D9)
               "shade": exe.s8(b + 0x35)}
        if flags & 0x20:
            rec["dwelling_size"] = exe.s8(b + 0x33)
            rec["dwelling_variant_bases"] = [dwell[0], dwell[1], dwell[2]]
        buildings.append(rec)

    scenery = []
    for i in range(1, SCEN_COUNT):
        b = SCEN_VA + SCEN_STRIDE * i
        dt = exe.u8(b)
        rec = {"subtype": i, "name": nm["scenery"].get(i, ""),
               "draw_type": dt, "draw_class": draw_class.get(dt),
               "model": exe.s16(b + 0xa) if draw_class.get(dt) in MODEL_CLASSES else None,
               "sprite": exe.s16(b + 0xa) if draw_class.get(dt) not in MODEL_CLASSES else None,
               "table_flags": exe.u8(b + 0x15),
               # +0x13: the shade a scenery thing adds to its cell (FUN_00450d50);
               # +0x15 & 1 (table_flags) makes its death restamp the cell (D9)
               "shade": exe.s8(b + 0x13)}
        # FUN_004a66c0's own overrides (0x4a66e3 switch on subtype):
        if i == 14:
            rec["model"] = 0x1a                       # literal at the case
        if i in (18, 19):
            rec["model_from"] = "level record +18 (apply_object_state 0x485c4f -> thing+0x8f)"
        if i == 9:
            rec["morph"] = "thing+0x3b = OBJS[model]+7 (SeqNum)"
        scenery.append(rec)

    vehicles = [{"subtype": i, "name": nm["vehicle"].get(i, ""),
                 "model": exe.s16(VEH_VA + VEH_STRIDE * i + 4)} for i in range(1, VEH_COUNT)]
    dressing = [{"variant": i, "model": exe.u32(DRESS_VA + DRESS_STRIDE * i),
                 "draw_type": exe.u32(DRESS_VA + DRESS_STRIDE * i + 4)} for i in range(1, DRESS_COUNT)]
    tribe_tiles = [t for t in range(256) if exe.u8(TRIBE_TILE_VA + t) & 1]

    sites = [s for s in setter_sites(exe) if s["draw_type"] in model_dts]

    remap, unreachable = world_remap(objdir)

    doc = {
        "source": "D3DPopTB.exe tables + OBJS/PNTS/FACS0-*; see tools/convert_model_ids.py and "
                  "docs/formats/models.md 'Which model a thing draws'",
        "world_alias": {"0": 2},
        "world_remap_note": "engine id (in the level's objects world, header +97, 0->2) -> "
                            "byte-identical world-0 OBJS index, i.e. models0-0.obj's objNNN",
        "world_remap": remap,
        "world0_unreachable": unreachable,
        "draw_class": {str(k): v for k, v in draw_class.items()},
        "model_draw_types": model_dts,
        "buildings": buildings,
        "scenery": scenery,
        "vehicles": vehicles,
        "hut_dressing": dressing,
        "tribe_tiles": tribe_tiles,
        "literal_sites": sites,
        "names": {k: {str(i): v for i, v in row.items()} for k, row in nm.items()},
    }
    os.makedirs(os.path.join(out_dir, "models"), exist_ok=True)
    path = os.path.join(out_dir, "models", "model_ids.json")
    with open(path, "w") as f:
        json.dump(doc, f, indent=1, sort_keys=True)
        f.write("\n")
    print("wrote %s: %d buildings, %d scenery, %d literal sites, worlds %s, "
          "w0 unreachable %s" % (path, len(buildings), len(scenery), len(sites),
                                 sorted(remap), unreachable))


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(HERE), "gamedata")
    convert(game, out)


if __name__ == "__main__":
    main()
