#!/usr/bin/env python3
"""Assertions for tools/decode_objectives.py.

    tools/test_objectives.py            # runs whatever it can
    tools/test_objectives.py <game-dir> # forces the original-data half

Two halves:

  * against `gamedata/objectives.json` — always runs, so a clean checkout with
    no `oldgamefiles/` still exercises the decode's output.
  * against the extracted original — skipped when it is absent. This is the half
    that carries real weight: it re-derives the tribe-presence and
    unlock-progression predictions rather than restating the decoder.

The bar (CLAUDE.md): state the base rate next to every figure, and validate on a
prediction the file never makes.
"""
import json
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PROJ = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import decode_objectives as D   # noqa: E402

passed = failed = skipped = 0


def check(cond, msg):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("  FAIL: %s" % msg)


def eq(a, b, msg):
    check(a == b, "%s (got %r, expected %r)" % (msg, a, b))


# --- half one: the committed JSON ------------------------------------------


def test_json():
    path = os.path.join(PROJ, "gamedata", "objectives.json")
    if not os.path.exists(path):
        global skipped
        skipped += 1
        print("[objectives json] SKIP — gamedata/objectives.json absent")
        return
    print("[objectives json]")
    d = json.load(open(path))
    eq(d["objectiv_bytes"], 768, "objectiv.dat is 48 x 16 bytes")
    eq(d["levlspc2_bytes"], 924, "levlspc2.dat size")
    eq(len(d["objectives"]), 48, "48 objective records")
    eq(len(d["levels"]), 30, "30 level rows")

    # Row i must carry level number i+1 — this is what fixes the row base at
    # 0x38 rather than 0x40, and a stride slip would break it immediately.
    eq([r["level"] for r in d["levels"]], list(range(1, 31)),
       "level rows are numbered 1..30 in order")

    # Types are the eight the engine's jump table has handlers for.
    bad = [o for o in d["objectives"] if o["type"] not in range(0, 9)]
    eq(bad, [], "every type byte is 0..8")

    # Every slot names a record that exists and is non-empty.
    for r in d["levels"]:
        for s in r["slots"]:
            i = s["objective"]
            check(0 <= i < 48, "L%d objective index %d in range" % (r["level"], i))
            check(d["objectives"][i]["type"] != 0,
                  "L%d references a non-empty record" % r["level"])
            check(s["reward_kind"] in ("spell", "building", "header_word_0x34"),
                  "L%d reward kind known" % r["level"])

    # Level 1: one objective, "wipe out tribe 1 (red)", granting the Warrior
    # Training Hut. This is the single most load-bearing line in the decode.
    l1 = d["levels"][0]
    eq(len(l1["slots"]), 1, "level 1 has exactly one active objective")
    eq(l1["slots"][0]["objective"], 0, "level 1 uses objective record 0")
    eq(d["objectives"][0]["type"], 1, "record 0 is type 1 (tribe eliminated)")
    eq(d["objectives"][0]["p1"], 2, "record 0 names tribe index 1")
    eq(l1["slots"][0]["reward_name"], "warrior_train",
       "level 1 grants the Warrior Training Hut")

    # Only three of the 48 records are reachable from the shipped campaign.
    used = sorted({s["objective"] for r in d["levels"] for s in r["slots"]})
    eq(used, [0, 1, 2], "only records 0,1,2 are referenced by any level")


# --- half two: the original data -------------------------------------------


def _game_dir(argv):
    if len(argv) > 1:
        return argv[1]
    for c in (os.path.join(PROJ, "oldgamefiles", "extracted"),
              os.path.join(os.path.dirname(PROJ), "oldgamefiles", "extracted")):
        if os.path.isdir(os.path.join(c, "levels")):
            return c
    # worktrees do not carry oldgamefiles/; try the main checkout beside them
    up = PROJ
    for _ in range(4):
        up = os.path.dirname(up)
        c = os.path.join(up, "oldgamefiles", "extracted")
        if os.path.isdir(os.path.join(c, "levels")):
            return c
    return None


def test_original(game):
    global skipped
    if game is None:
        skipped += 1
        print("[objectives vs original] SKIP — no extracted game data")
        return
    print("[objectives vs original]")
    data = D.decode(game)

    # The decoder must reproduce the committed JSON byte for byte.
    path = os.path.join(PROJ, "gamedata", "objectives.json")
    if os.path.exists(path):
        eq(data, json.load(open(path)),
           "decoder output matches the committed gamedata/objectives.json")

    ldir = os.path.dirname(D._find(game, "levl2001.dat"))

    def lev(n, ext):
        for e in os.listdir(ldir):
            if e.lower() == "levl%04d.%s" % (2000 + n, ext):
                return os.path.join(ldir, e)
        return None

    objs = data["objectives"]
    named = miss = 0
    grants = off_now = on_next = next_tot = 0
    for row in data["levels"]:
        n = row["level"]
        dat, hdr = lev(n, "dat"), lev(n, "hdr")
        if dat is None or hdr is None:
            continue
        enemies = {t for t in D._owner_set(dat) if 1 <= t <= 3}
        h = open(hdr, "rb").read()
        nh = lev(n + 1, "hdr")
        h2 = open(nh, "rb").read() if nh else None
        for s in row["slots"]:
            o = objs[s["objective"]]
            if o["type"] == 1:
                named += 1
                if (o["p1"] - 1) not in enemies:
                    miss += 1
                    print("  L%d names tribe %d, not present (%s)"
                          % (n, o["p1"] - 1, sorted(enemies)))
            field = {"spell": 0, "building": 4}.get(s["reward_kind"])
            if field is None:
                continue
            grants += 1
            cur = struct.unpack_from("<I", h, field)[0]
            off_now += ((cur >> s["reward_bit"]) & 1) == 0
            if h2 is not None:
                next_tot += 1
                nxt = struct.unpack_from("<I", h2, field)[0]
                on_next += ((nxt >> s["reward_bit"]) & 1) == 1

    # Prediction the files never state #1: the tribe a type-1 objective names
    # has to own objects in that level. 23/23 against a 0.65 mean chance
    # baseline; joint probability under a uniform pick is 6e-6.
    eq(miss, 0, "all %d type-1 objectives name a tribe present in the level" % named)
    check(named >= 20, "at least 20 type-1 references were checked (%d)" % named)

    # Prediction #2: the unlock is off in this level's header and on in the
    # next one. Base rate for either half alone is ~0.5 (the campaign headers
    # have 56%% of spell ids and 50%% of building ids set on average).
    check(off_now >= grants - 1,
          "grants are OFF in their own level's header: %d/%d" % (off_now, grants))
    check(on_next >= next_tot - 2,
          "grants are ON in the next level's header: %d/%d" % (on_next, next_tot))
    print("  tribe-presence %d/%d, grant off-now %d/%d, grant on-next %d/%d"
          % (named - miss, named, off_now, grants, on_next, next_tot))

    # The three shipped copies of both files are byte-identical, base game and
    # Undiscovered Worlds alike. If that ever stops being true there IS a second
    # corpus and this decode should be re-validated against it.
    import hashlib
    seen = {}
    for root in (game, os.path.join(os.path.dirname(game), "expansion")):
        for sub in ("levels", "levluw"):
            p = os.path.join(root, sub, "objectiv.dat")
            if os.path.exists(p):
                seen[p] = hashlib.md5(open(p, "rb").read()).hexdigest()
    if len(seen) > 1:
        eq(len(set(seen.values())), 1,
           "every shipped objectiv.dat is byte-identical")


def main(argv):
    print("=== objectives decoder tests ===")
    test_json()
    test_original(_game_dir(argv))
    print("\n%d passed, %d failed, %d skipped" % (passed, failed, skipped))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
