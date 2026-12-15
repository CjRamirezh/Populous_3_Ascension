#!/usr/bin/env python3
"""Survey stage 3: every constant.dat line and every binding-table row — does anything consume it?

constant.dat (levels/constant.dat, converted by tools/convert_constants.py) is patched over the
engine's compiled tables by the loader FUN_0049c1a0 through the BINDING TABLE (0x5aa5f0,
stride 31: name +0, size +0x19, flags +0x1a, target address +0x1b).  Four independent questions:

  1. Does the FILE line have a binding row?  (No -> the exe never reads the line: dead, like
     P3CONST_WOOD_SHAMAN vs the binding's WOOD_SHAMEN.)
  2. Does the BINDING row have a file line?  (No -> the compiled value is what runs.)
  3. Does the EXE read the bound address anywhere besides the loader?  Scalars: any listing
     instruction with a displacement in [target, target+size).  Table fields (person types
     0x5a7064/50, buildings): a displacement d with (d - base) % stride == field offset, which is
     how compiled `[reg + base + field]` reads fold.  A target nothing reads is DEAD in the exe
     (AOD_STATUE_WAIT_SECS).  Reads through a pointer loaded from the base are invisible.
  4. Does a .gd file in this repo name the constant (literal, with or without P3CONST_) or, for
     table fields, does gamedata/building_types.json (which carries the patched value) get read?
     A table-patched constant is reported as "table field" and NOT judged unconsumed: our code
     reads the whole converted table, so consumption is per field, not per constant.
"""
import os
import re
import sys
import json
import glob
import collections

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import convert_building_types as CB  # noqa: E402

LOADER_FNS = {"0049c1a0"}


def game_dir():
    for c in (os.environ.get("POP_GAME_DIR"), os.path.join(REPO, "oldgamefiles"),
              os.path.join(REPO, "..", "..", "..", "oldgamefiles")):  # from a worktree
        if c and os.path.exists(os.path.join(c, "d3d_listing.txt")):
            return c
    sys.exit("oldgamefiles/d3d_listing.txt not found")


def run(outdir):
    game = game_dir()
    exe = os.path.join(game, "extracted", "D3DPopTB.exe")
    blob = open(exe, "rb").read()
    secs = CB._sections(blob)
    binds = CB.read_bindings(blob, secs)
    consts = CB.load_constants(os.path.join(game, "extracted"))        # name without P3CONST_
    file_names = list(consts)
    # exe reads of an address: dict disp -> (read count, write count, fns)
    pat = re.compile(r"0x0*([0-9a-f]{5,6})\b")
    disp_reads = collections.defaultdict(lambda: [0, set()])
    with open(os.path.join(game, "d3d_listing.txt"), encoding="utf-8", errors="replace") as fh:
        for line in fh:
            try:
                fn, rest = line.rstrip("\n").split("\t", 1)
                addr, ins = rest.split(": ", 1)
            except ValueError:
                continue
            if fn in LOADER_FNS or "[" not in ins:
                continue
            if ins.startswith(("LEA ",)):
                continue
            for br in re.findall(r"\[([^\]]*)\]", ins):
                for m in pat.finditer(br):
                    d = int(m.group(1), 16)
                    if 0x590000 > d >= 0x586000 or d >= 0x5a0000:
                        disp_reads[d][0] += 1
                        disp_reads[d][1].add(addr)
    keys = sorted(disp_reads)
    import bisect

    def hits(lo, hi):
        j = bisect.bisect_left(keys, lo)
        n = 0
        ex = []
        while j < len(keys) and keys[j] < hi:
            n += disp_reads[keys[j]][0]
            ex += sorted(disp_reads[keys[j]][1])[:1]
            j += 1
        return n, ex[:2]

    # our code: literal mentions
    code = ""
    for g in ("sim/*.gd", "ui/*.gd", "render/*.gd", "audio/*.gd", "*.gd", "tests/*.gd"):
        for p in glob.glob(os.path.join(REPO, g)):
            if "/tests/" in p:
                continue
            code += open(p, encoding="utf-8", errors="replace").read() + "\n"
    tables = {"building": (CB.BLDG_VA, CB.BLDG_STRIDE, CB.BLDG_COUNT), "person": (CB.PERSON_VA, CB.PERSON_STRIDE, CB.PERSON_COUNT)}
    rows = []
    bound_names = set()
    for b in binds:
        bound_names.add(b["name"])
        in_file = b["name"] in consts
        tbl = None
        fld = None
        for key, (va, stride, count) in tables.items():
            if va <= b["addr"] < va + stride * count:
                tbl, fld = key, (b["addr"] - va) % stride
                break
        if tbl:
            va, stride, count = tables[tbl]
            n = 0
            ex = []
            for i in range(count):
                h, e = hits(va + i * stride + fld, va + i * stride + fld + max(b["size"], 1))
                n += h
                ex += e
            ex = ex[:2]
        else:
            n, ex = hits(b["addr"], b["addr"] + max(b["size"], 1))
        short = b["name"]
        lit = bool(re.search(r"\b(P3CONST_)?" + re.escape(short) + r"\b", code))
        if not lit and re.search(r"\d", short):
            # formatted names: "ALT_BAND_%d_SUPER_INCR" % band, "TRAIN_MANA_BAND_%02d_%02d"
            fam = re.sub(r"\d+", "%d", short)
            lit = fam in code or re.sub(r"%d(_%d)+", "%d", fam) in code or (fam.split("%d")[0] + "%") in code
        rows.append({"name": short, "addr": f"0x{b['addr']:06x}", "size": b["size"], "flags": b["flags"],
                     "in_file": in_file, "value": consts.get(short), "table": tbl, "field": fld,
                     "exe_reads": n, "ex": ex, "gd_literal": lit})
    dead_file = [n for n in file_names if n not in bound_names]
    out = {"bindings": rows, "file_lines": len(file_names), "dead_file_lines": dead_file}
    json.dump(out, open(os.path.join(outdir, "consts.json"), "w"), indent=0)
    nb = len(rows)
    print(f"binding rows {nb}; file lines {len(file_names)}; file lines with no binding {len(dead_file)}: {dead_file}")
    print("rows with no file line:", sum(1 for r in rows if not r["in_file"]))
    print("rows nothing in the exe reads (outside the loader):", sum(1 for r in rows if r["exe_reads"] == 0))
    print("rows scalar, in file, exe reads, no .gd literal:",
          sum(1 for r in rows if r["in_file"] and not r["table"] and r["exe_reads"] and not r["gd_literal"]))
    print("rows table-field:", sum(1 for r in rows if r["table"]))


if __name__ == "__main__":
    run(os.environ.get("SURVEY_OUT", os.path.join(REPO, ".survey-cache")))
