#!/usr/bin/env python3
"""Tests for the level object STATE region, bytes +10..+41 (CLAUDE.md rule 6).

    tools/test_object_state.py

Runs over the levels committed in gamedata/ — no oldgamefiles/ needed. If
gamedata/ has no full-size levels the corpus checks skip and only the embedded
record vectors run, so a clean checkout still exercises the parser.

WHAT IS BEING ASSERTED, and why each one can fail
-------------------------------------------------
The state region is a union keyed on the TYPE byte. Every claim below is a
statement the level files never make about themselves:

  * a building's angle is one of four values out of 2**32
  * a scenery angle is under 2048 out of 65536
  * a grant's spell id lands in pop.h's M_SPELL range 1..21, its building id in
    the M_BUILDING set — id spaces from a third-party header, not from us
  * a marker's reference list points at live slots OF THE SAME LEVEL
  * every grant standing on a Vault of Knowledge is PERMANENT and no grant on a
    stone head is — which is the playtester's observed grey/gold rule, arrived at by
    watching the game years after these bytes were written

Each has a stated base rate in the assertion message. A decode that merely
beats chance is not accepted here (CLAUDE.md).
"""

import glob
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import dump_objects as D

HERE = os.path.dirname(os.path.abspath(__file__))
GAMEDATA = os.path.join(HERE, "..", "gamedata")

# pop.h id spaces (docs/formats/game-constants.md). NOT our decode: an external
# reference the file's bytes are checked against.
M_SPELL_MAX = 21
M_BUILDING = {1, 2, 3, 4, 5, 6, 7, 8, 13, 14, 15, 16, 18, 19}

TYPE_BUILDING, TYPE_SCENERY, TYPE_GENERAL = 2, 5, 6
MODEL_VAULT, MODEL_STONE_HEAD = 18, 9

fails = []


def check(ok, msg):
    print(("  ok   " if ok else "  FAIL ") + msg)
    if not ok:
        fails.append(msg)


# --- embedded record vectors (work with no gamedata at all) ----------------
#
# Three real 55-byte records from levl2001, hex, decoder framing. They pin the
# union: the same byte positions mean different things per type.
VECTORS = [
    # levl2001 slot 36 — the Vault of Knowledge at (1,125), facing west.
    ("0000001202ff000200fa000200000000000000000000000000000000"
     "000000000000000000000000000000000000000000000000000000",
     {"type": TYPE_BUILDING, "model": 18, "angle": 512, "facing": 1}),
    # levl2001 slot 3 — the grant standing on it: a PERMANENT building 7,
    # the Warrior Training Hut.
    ("0000000206ff000300fb020701010000000000000000000000000000"
     "000000000000000000000000000000000000000000000000000000",
     {"type": TYPE_GENERAL, "model": 2, "grant_type": 2, "grant_model": 7,
      "availability": 1}),
    # levl2001 slot 4 — a small tree at (0,11), facing north.
    ("0000000105ff00010017000000000400000000000000000000000000"
     "000000000000000000000000000000000000000000000000000000",
     {"type": TYPE_SCENERY, "model": 1, "angle": 1024, "facing": 2}),
]


def test_vectors():
    print("[object state] embedded record vectors")
    for hexs, want in VECTORS:
        rec = bytes.fromhex(hexs)
        assert len(rec) == D.STRIDE, len(rec)
        st = D.decode_state(rec)
        check(rec[D.F_SUBTYPE] == want["type"] and rec[D.F_TYPE] == want["model"],
              "vector is type %d model %d" % (want["type"], want["model"]))
        for k, v in want.items():
            if k in ("type", "model"):
                continue
            check(st.get(k) == v, "vector %s = %r (got %r)" % (k, v, st.get(k)))


def levels():
    out = []
    for p in sorted(glob.glob(os.path.join(GAMEDATA, "levl*.dat"))):
        if os.path.getsize(p) == D.FULL_SIZE:
            out.append(p)
    return out


def cell(rec):
    return (D.u16(rec, D.F_X) >> 9, D.u16(rec, D.F_Y) >> 9)


def test_corpus(paths):
    print("[object state] %d levels in gamedata/" % len(paths))

    # 1. the engine's framing (2000 fixed slots, live iff type != 0) picks the
    #    same records as the "scan to the last non-zero byte" rule.
    diff = 0
    for p in paths:
        b = open(p, "rb").read()
        if len(list(D.object_slots(b))) != len(list(D.object_records(b))):
            diff += 1
    check(diff == 0,
          "engine framing (0x14043, 2000 slots) agrees with the "
          "last-non-zero-byte rule on every level (%d disagree)" % diff)

    # 2. nothing lives past the 2000th slot.
    end = D.ARRAY_OFF + D.SLOT_COUNT * D.STRIDE
    tail = sum(1 for p in paths if any(open(p, "rb").read()[end:]))
    check(tail == 0, "the %d bytes after slot 2000 are zero in every level "
                     "(%d have data there)" % (D.FULL_SIZE - end, tail))

    ang_b, ang_s = [], []
    grants, refs_ok, refs_n = [], 0, 0
    ref_types, pop_types = {}, {}
    quiet_types = {1: 0, 3: 0, 4: 0, 10: 0}
    quiet_n = 0
    for p in paths:
        b = open(p, "rb").read()
        live = dict(D.object_slots(b))
        at = {}
        for r in live.values():
            at.setdefault(cell(r), []).append((r[D.F_SUBTYPE], r[D.F_TYPE]))
            pop_types[r[D.F_SUBTYPE]] = pop_types.get(r[D.F_SUBTYPE], 0) + 1
        for slot, r in live.items():
            t, m = r[D.F_SUBTYPE], r[D.F_TYPE]
            if t in quiet_types:
                quiet_n += 1
                if any(r[10:42]):
                    quiet_types[t] += 1
            if t == TYPE_BUILDING:
                ang_b.append(D.u32(r, 10))
            elif t == TYPE_SCENERY:
                ang_s.append(D.u16(r, 13))
            elif t == TYPE_GENERAL and m == 2:
                neigh = set(at.get(cell(r), [])) - {(TYPE_GENERAL, 2)}
                host = ("vault" if (TYPE_BUILDING, MODEL_VAULT) in neigh else
                        "head" if (TYPE_SCENERY, MODEL_STONE_HEAD) in neigh
                        else "none")
                grants.append((r[10], r[11], r[12], host))
            elif t == TYPE_GENERAL and m == 6:
                for v in D.decode_state(r)["refs"]:
                    if not v:
                        continue
                    refs_n += 1
                    if v in live:
                        refs_ok += 1
                        tt = live[v][D.F_SUBTYPE]
                        ref_types[tt] = ref_types.get(tt, 0) + 1

    # 3. people / creatures / vehicles / internals carry NO state.
    bad = sum(quiet_types.values())
    check(bad == 0,
          "types 1,3,4,10 have +10..+41 all zero in all %d such records — the "
          "engine reads nothing for them (%d violate)" % (quiet_n, bad))

    # 4. building angle: four values out of 2**32.
    vals = sorted(set(ang_b))
    check(vals == [0, 512, 1024, 1536],
          "building angle u32@+10 takes exactly {0,512,1024,1536} over %d "
          "records; base rate for 4 specific values out of 2**32 is ~0 "
          "(saw %s)" % (len(ang_b), vals[:8]))

    # 5. scenery angle: under a full 2048-unit turn. 65536 possible values, so
    #    chance of one landing under 2048 is 1/32.
    under = sum(1 for v in ang_s if v < 2048)
    check(under == len(ang_s),
          "scenery angle u16@+13 is < 2048 (one turn) in %d/%d records; the "
          "base rate for a u16 is 0.031" % (under, len(ang_s)))
    card = sum(1 for v in ang_s if v % 512 == 0)
    check(card / float(len(ang_s)) > 0.99,
          "scenery angle is a quarter-turn multiple in %.4f of records "
          "(%d/%d)" % (card / float(len(ang_s)), card, len(ang_s)))

    # 6. grants: the ids land in pop.h's own ranges.
    sp = [g for g in grants if g[0] == 11]
    bu = [g for g in grants if g[0] == 2]
    bad_sp = [g for g in sp if not 1 <= g[1] <= M_SPELL_MAX]
    bad_bu = [g for g in bu if g[1] not in M_BUILDING]
    check(not bad_sp,
          "every spell grant's id is in M_SPELL 1..%d (%d records, base rate "
          "%.3f per byte) — offenders %s"
          % (M_SPELL_MAX, len(sp), M_SPELL_MAX / 256.0, bad_sp[:4]))
    check(not bad_bu,
          "every building grant's id is in the M_BUILDING set (%d records, "
          "base rate %.3f per byte) — offenders %s"
          % (len(bu), len(M_BUILDING) / 256.0, bad_bu[:4]))
    avs = sorted(set(g[2] for g in grants))
    check(avs == [1, 2, 3],
          "grant availability is exactly {1,2,3} = pop.h PERMANENT/LEVEL/ONCE "
          "(saw %s over %d records)" % (avs, len(grants)))

    # 7. the prediction from GAMEPLAY: a Vault gives a permanent spell, a stone
    #    head a temporary one. Nothing in the file says so.
    vault = [g for g in grants if g[3] == "vault"]
    head = [g for g in grants if g[3] == "head"]
    perm_rate = sum(1 for g in grants if g[2] == 1) / float(len(grants))
    check(vault and all(g[2] == 1 for g in vault),
          "every grant on a Vault of Knowledge is PERMANENT: %d/%d, against a "
          "corpus-wide permanent rate of %.3f"
          % (sum(1 for g in vault if g[2] == 1), len(vault), perm_rate))
    check(head and not any(g[2] == 1 for g in head),
          "no grant on a stone head is PERMANENT: 0/%d, against %.3f"
          % (len(head), perm_rate))

    # 8. marker reference lists point at live slots of the same level.
    frac = refs_ok / float(refs_n or 1)
    check(frac > 0.98,
          "type-6/model-6 reference list entries resolve to a live slot of the "
          "same level: %d/%d = %.4f; a uniform u16 would resolve about "
          "%.4f of the time" % (refs_ok, refs_n, frac,
                                sum(pop_types.values()) / float(len(paths)) / 65536.0))
    # and they point at markers, not at the population at large
    nref = float(sum(ref_types.values()) or 1)
    npop = float(sum(pop_types.values()) or 1)
    marker_ref = (ref_types.get(6, 0) + ref_types.get(7, 0)) / nref
    marker_pop = (pop_types.get(6, 0) + pop_types.get(7, 0)) / npop
    check(marker_ref > 0.85 and marker_pop < 0.15,
          "references land on types 6/7 %.3f of the time against a population "
          "base rate of %.3f — they are not random small integers"
          % (marker_ref, marker_pop))


def main():
    test_vectors()
    paths = levels()
    if paths:
        test_corpus(paths)
    else:
        print("  skip  no full-size levels in gamedata/")
    if fails:
        print("\n%d FAILED" % len(fails))
        return 1
    print("\nobject-state tests passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
