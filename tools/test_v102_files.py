#!/usr/bin/env python3
"""The modified-copy check (tools/make_v102_files.py, convert_all.modified_copy):
a synthetic game folder against a list made from itself, then changed, added
to and trimmed. Self-contained: no game files needed.

    python3 tools/test_v102_files.py
"""
import json, os, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_v102_files as M

fails = []


def check(cond, msg):
    if not cond:
        fails.append(msg)
        print("FAIL:", msg)


with tempfile.TemporaryDirectory() as d:
    def put(rel, data):
        p = os.path.join(d, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(data)
    put("Data/AL0-0.DAT", b"colour")
    put("levels/LEVL2001.DAT", b"level")
    put("objects/OBJS0-0.DAT", b"objs")
    put("data/x.png.import", b"godot stub")      # never counted
    put("Fmv/intro.tgq", b"movie")                # outside the listed folders
    ref = M.scan(d)
    check(sorted(ref) == ["data/al0-0.dat", "levels/levl2001.dat", "objects/objs0-0.dat"],
          "scan: lower-case paths of the listed folders only, no .import stubs (%s)" % sorted(ref))
    check(all(len(v) == 16 for v in ref.values()), "scan: 16-hex SHA-256 prefixes")
    check(M.compare(d, ref) == ([], [], []), "an untouched copy: nothing changed, added or missing")
    put("Data/AL0-0.DAT", b"patched colour")
    put("data/plstx108.dat", b"new")
    os.remove(os.path.join(d, "objects/OBJS0-0.DAT"))
    ch, add, miss = M.compare(d, ref)
    check(ch == ["data/al0-0.dat"], "a changed file is named (%s)" % ch)
    check(add == ["data/plstx108.dat"], "an added file is named (%s)" % add)
    check(miss == ["objects/objs0-0.dat"], "a missing file is named (%s)" % miss)

# The committed list is the retail 1.02's, and complete enough to mean something.
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "v102_files.json")) as f:
    ref = json.load(f)["files"]
check(len(ref) > 1000 and "levels/constant.dat" in ref, "v102_files.json lists the 1.02 data (%d)" % len(ref))
check(ref.get("levels/constant.dat") == "e905e513c798171d",
      "...and its constant.dat is the file Setup accepts")

print("test_v102_files: %d checks failed" % len(fails) if fails else "test_v102_files: all passed")
sys.exit(1 if fails else 0)
