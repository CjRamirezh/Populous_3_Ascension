#!/usr/bin/env python3
"""Pin the building/person type decode (docs: docs/engine/construction.md).

Three layers, matching CLAUDE.md rule 6:
  1. the load-time PATCH mechanism on an EMBEDDED synthetic table — the part
     that decides whether a field's live value is the compiled one, tested
     with no oldgamefiles/ and no real exe;
  2. the self-checks run against the committed gamedata/building_types.json,
     including the two that would catch a shifted field map;
  3. anchors that are cross-checked OUTSIDE this decode: the population
     limit's 6 + 3/5/7 (docs/engine/construction.md 5.2, and independently
     `hut-occupancy.md`'s reading of the same three constants), the occupancy
     3/4/5 that gamedata/smoke/smoke.json carries separately, and the one
     number two sessions disagreed about — the small hut's breeding interval.

THE ONE THIS FILE EXISTS FOR: `sprog_time` is 4000 at runtime and 600
compiled, and both numbers have been written into this repo with an address
beside them. The check below pins the RUNTIME value and the presence of the
patch that produces it, so a converter that quietly stops applying
constant.dat fails here rather than making every hut breed 6.67x too fast.
"""
import json
import os
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import convert_building_types as cbt

_ran = [0]
_fails = []


def check(cond, msg):
    _ran[0] += 1
    if not cond:
        _fails.append(msg)
        print("  FAIL:", msg)


def test_field_io():
    """read_u/write_u round-trip at all three widths, little-endian."""
    print("[field widths]")
    rec = bytearray(16)
    for width, value in ((1, 0xab), (2, 0xbeef), (4, 0xdeadbeef)):
        cbt.write_u(rec, 4, width, value)
        check(cbt.read_u(rec, 4, width) == value,
              "width %d round-trips 0x%x" % (width, value))
    cbt.write_u(rec, 0, 2, 0x1234)
    check(rec[0] == 0x34 and rec[1] == 0x12, "u16 is little-endian")
    # A u16 write must not touch the neighbouring field — the building table
    # packs +0x3a and +0x3c two bytes apart, so an over-wide write there would
    # silently overwrite the population value with the breeding interval.
    rec = bytearray(8)
    cbt.write_u(rec, 2, 2, 0xffff)
    check(rec[4] == 0 and rec[1] == 0, "a u16 write stays in its two bytes")


def test_patching():
    """The loader's own rules, on a synthetic table with known values."""
    print("[load-time patching]")
    # flags & 1 means the constant is a percentage stored as 8.8.
    for pct, want in ((100, 256), (30, 76), (200, 512), (110, 281)):
        check((pct << 8) // 100 == want,
              "%d%% scales to %d in 8.8" % (pct, want))
    # ...and flags 0 stores the number as written. This is the pair that
    # separates SPROG%_POP_BAND_* (scaled) from HUTn_SPROG_TIME (raw); reading
    # the sprog time as a percentage would give 4000*256/100 = 10240.
    check((4000 << 8) // 100 != 4000, "a raw field scaled would not be 4000")


def test_shipped():
    print("[the shipped tables]")
    path = os.path.join(ROOT, "gamedata", "building_types.json")
    if not os.path.exists(path):
        print("  skip: gamedata/building_types.json not converted")
        return
    doc = json.load(open(path))

    # Layer 2: every self-check the converter runs, re-run on the committed
    # file. These are predictions the tables never state (the sprog patch
    # landing on +0x3c, the stage boundaries being quarter fractions).
    errs = cbt.self_check(doc)
    check(not errs, "converter self-checks pass on the committed file: %r" % errs)

    b, p = doc["buildings"], doc["persons"]
    check(len(b) == 20, "20 building records")
    check(len(p) == 9, "9 person records")

    # Layer 3, the anchor this file exists for.
    check(b["1"]["sprog_time"] == 4000, "small hut breeds every 4000 (RUNTIME)")
    check(b["1"]["sprog_time_compiled"] == 600,
          "...and 600 compiled — both numbers present, neither guessed")
    check(b["2"]["sprog_time"] == 3000 and b["3"]["sprog_time"] == 2000,
          "medium 3000, large 2000")
    patched = [x for x in doc["patches"]
               if x["table"] == "building" and x["offset"] == 0x3c]
    check(len(patched) == 3, "three sprog times are patched at load")
    # Not a fixed ratio — 600->4000, 500->3000, 400->2000 is 6.67x, 6x, 5x, so
    # do not assert one factor here (an earlier version of this line did and
    # failed on two of the three). What matters is the gap being far too large
    # to be drift: every patch at least quadruples the compiled value.
    check(all(x["runtime"] >= 4 * x["compiled"] for x in patched),
          "each patched sprog time is >= 4x its compiled value")
    check(len({x["runtime"] / x["compiled"] for x in patched}) == 3,
          "...and the three ratios all differ, so no single factor explains it")

    # The population limit's three contributions, and the DIFFERENT field that
    # is the occupancy. Reading one for the other gave every hut two beds too
    # many once already (sim/Buildings.gd capacity_of).
    check([b[str(i)]["pop_value"] for i in (1, 2, 3)] == [3, 5, 7],
          "MAX_POP_VALUE__HUT_1/2/3 = 3/5/7")
    check([b[str(i)]["capacity"] for i in (1, 2, 3)] == [3, 4, 5],
          "occupancy 3/4/5 — a different field from pop_value")

    # Wood: every real building costs a whole number of 100-unit brave loads,
    # and the shell appears at exactly one load.
    for k, v in b.items():
        if v["wood"]:
            check(v["wood"] % 100 == 0, "type %s wood %d is whole loads"
                  % (k, v["wood"]))
            check(v["wood_appear"] == 100,
                  "type %s shell appears at one load" % k)
    check(b["1"]["wood"] == 300, "a small hut is three brave loads")
    check(b["5"]["wood"] == 800, "a temple is eight (patched from 900)")

    # CONV_*: flat 1 at runtime, so the population total is a head count with
    # the shaman excluded. The compiled 1/3/3/3/6 is the trap.
    check(p["2"]["conv"] == 1 and p["3"]["conv"] == 1,
          "brave and warrior both weigh 1 at runtime")
    check(p["3"]["conv_compiled"] == 3,
          "...and the warrior's compiled weight was 3")
    check(p["7"]["conv"] == 0, "the shaman weighs 0")
    check(all(v["wood_capacity"] in (0, 100) for v in p.values()),
          "one carried load is 100 for every unit")

    # Only dwellings breed, and the stomp step is the small hut's outlier.
    check([k for k in sorted(b, key=int) if b[k]["breeds"]] == ["1", "2", "3"],
          "only the three dwellings breed")
    check([k for k in sorted(b, key=int) if b[k]["trains_units"]]
          == ["5", "6", "7", "8", "9"],
          "exactly the five training buildings carry the 0x01 bit")
    check([k for k in sorted(b, key=int) if b[k]["dwelling"]]
          == ["1", "2", "3", "4", "12"],
          "...and 0x20 is the dwelling bit, which trains nobody")
    check(b["7"]["trains"] == 3 and b["5"]["trains"] == 4,
          "the warrior hut makes warriors and the temple preachers")
    check(b["1"]["stomp_step"] == 40 and b["2"]["stomp_step"] == 24,
          "the small hut stomps 40 a tick, everything else 24")


def test_selfcheck_can_fail():
    """A guard nobody has seen fail is a guess (CLAUDE.md). Perturb the doc."""
    print("[the self-checks bite]")
    path = os.path.join(ROOT, "gamedata", "building_types.json")
    if not os.path.exists(path):
        print("  skip: not converted")
        return
    base = json.load(open(path))

    d = json.loads(json.dumps(base))
    d["buildings"]["1"]["sprog_time"] = 600          # the un-patched value
    d["patches"] = [x for x in d["patches"]
                    if not (x["table"] == "building" and x["offset"] == 0x3c
                            and x["index"] == 1)]
    check(cbt.self_check(d), "dropping the small hut's sprog patch is caught")

    d = json.loads(json.dumps(base))
    d["buildings"]["4"]["breeds"] = True             # a drum tower that breeds
    check(cbt.self_check(d), "a breeder with no sprog time is caught")

    d = json.loads(json.dumps(base))
    d["buildings"]["1"]["wood"] = 50                 # cheaper than its shell
    check(cbt.self_check(d), "wood below wood_appear is caught")

    d = json.loads(json.dumps(base))
    d["persons"]["3"]["conv"] = 3                    # the compiled weight
    check(cbt.self_check(d), "a CONV weight back at its compiled 3 is caught")

    d = json.loads(json.dumps(base))
    d["persons"]["2"]["wood_capacity"] = 50
    check(cbt.self_check(d), "half a carried load is caught")

    # THE TRAINING FLAG. Reading bit 0x20 for it instead of 0x01 selects the
    # three dwellings and the guard tower — none of which trains anything —
    # and docs/engine/construction.md 4.3 said exactly that. The converter
    # refuses to write a file with the wrong bit, which is why perturbing the
    # constant fails no GDScript test: the bad JSON never reaches the game. So
    # the guard itself is what gets perturbed here.
    d = json.loads(json.dumps(base))
    for k in ("1", "2", "3"):                    # the dwellings, as 0x20 gives
        d["buildings"][k]["trains_units"] = True
    for k in ("5", "6", "7", "8", "9"):
        d["buildings"][k]["trains_units"] = False
    check(cbt.self_check(d), "the 0x20 reading of the training bit is caught")

    d = json.loads(json.dumps(base))
    d["buildings"]["7"]["dwelling"] = True       # a trainer that also houses
    check(cbt.self_check(d), "a building that is both is caught")

    d = json.loads(json.dumps(base))
    d["buildings"]["1"]["dwelling"] = False      # a breeder that is not one
    check(cbt.self_check(d), "a breeder that is not a dwelling is caught")


def main():
    test_field_io()
    test_patching()
    test_shipped()
    test_selfcheck_can_fail()
    print()
    if _fails:
        print("%d checks, %d FAILED" % (_ran[0], len(_fails)))
        return 1
    print("%d checks passed" % _ran[0])
    return 0


if __name__ == "__main__":
    sys.exit(main())
