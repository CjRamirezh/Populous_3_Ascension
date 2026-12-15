#!/usr/bin/env python3
"""Pin the constant.dat decode (docs: tools/convert_constants.py header).

Two layers, matching CLAUDE.md rule 6:
  1. decrypt+parse on an EMBEDDED vector — the first 268 raw bytes of the
     shipped constant.dat, through the P3CONST_SPELL_BLAST line — so the
     scrambling and the line grammar are tested with no oldgamefiles/.
  2. anchor values in gamedata/constants.json that are INDEPENDENTLY
     verified elsewhere: the tree economy is cross-checked against the
     community wiki's timings in docs/formats/models.md (400 wood, +2 per
     16 frames, 100 per brave chop), and Blast's 10000 cost is the panel's
     displayed price. If the converter's framing drifts, these fail loudly.
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from convert_constants import decrypt, parse

# First 268 bytes of levels/constant.dat (GOG extraction): magic + the banner
# comment + the first three assignments.
VECTOR = bytes.fromhex(
    "407e5cddded8d4ccfc9c5cddded8d4ccfc9c5cddded8d4ccfc9c5cddf0f1d4e68ff02fcd"
    "ddb9b6a39ef13cbbddbdbea39a9f5fdeddf6fdccfc9c5cddded8d4ccfc9c5cddded8d4cc"
    "fc9c5cddded8d4ccfcb275f3f7abc4ac90f12caaa2a8a3ae8deb20b3bcb5b6e6d68276cd"
    "cdcbc7dfd6b65cdead979696bacd0cde909a998effde0bde8e8f969dab9f1098dd979299"
    "bad372f4adc8b4a091ec2ba1b0baafb092fe31bff4f2cae6ee8f4fcecdcbc7e6d69c5fb3"
    "9c83d782bed11ede8d979696bacd5f9d9c95d787bec91af7f0f1fae58f8c3cb1b3a8a3b0"
    "8cef3ab2b1a4b5a39eec2bf7f4c6fedeef8f4fcef4f2d4cf92de119fdd98989cab9f1098"
    "dd9d9e9db6d118de8e8b9283b3b676f3"
)

_ran = [0]
_fails = []


def check(cond, msg):
    _ran[0] += 1
    if not cond:
        _fails.append(msg)
        print("  FAIL:", msg)


def main():
    # -- layer 1: the embedded vector --------------------------------------
    text = decrypt(VECTOR)
    check(text.startswith("#####"), "decrypt yields the banner comment")
    check("POP3 BALANCE FILE" in text, "banner names the balance file")
    values, comments, dupes = parse(text)
    check(values.get("P3CONST_START_MANA") == 30000,
          "vector: START_MANA 30000")
    check(values.get("P3CONST_MAX_MANA") == 1000000,
          "vector: MAX_MANA 1000000")
    check(values.get("P3CONST_SPELL_BLAST") == 10000,
          "vector: SPELL_BLAST 10000")
    check(comments.get("P3CONST_START_MANA") ==
          "Players mana at start of level",
          "vector: comment text survives")
    check(dupes == [], "vector: no duplicate names in the head")
    bad = VECTOR[:1] + b"\x00" + VECTOR[2:]
    try:
        decrypt(bad)
        check(False, "bad magic rejected")
    except ValueError:
        check(True, "bad magic rejected")

    # -- layer 2: the converted file ---------------------------------------
    path = os.path.join(ROOT, "gamedata", "constants.json")
    if not os.path.exists(path):
        print("  skip: gamedata/constants.json not converted")
    else:
        doc = json.load(open(path))
        check(len(doc) == 254,
              "254 constants (255 assignments, CONV_SPY assigned twice)")
        check(all(isinstance(v, int) for v in doc.values()),
              "every value is an int")
        # Independently verified anchors (see module docstring).
        check(doc.get("P3CONST_TREE1_WOOD_VALUE") == 400,
              "TREE1_WOOD_VALUE 400 (models.md tree economy)")
        check(doc.get("P3CONST_TREE1_WOOD_GROW") == 2,
              "TREE1_WOOD_GROW 2 (models.md: +2 wood / 16 frames)")
        check(doc.get("P3CONST_WOOD_BRAVE") == 100,
              "WOOD_BRAVE 100 (one chop = 100 wood)")
        check(doc.get("P3CONST_SPELL_BLAST") == 10000,
              "SPELL_BLAST 10000 (the panel's displayed price)")
        # The Blast parameter set Main.gd consumes; pinned so a framing drift
        # cannot silently rebalance the one spell that is implemented.
        check(doc.get("P3CONST_SP_W_RANGE_BLAST") == 3072,
              "SP_W_RANGE_BLAST 3072 units = 6.0 cells")
        check(doc.get("P3CONST_SW_BLAST_DAMAGE") == 100,
              "SW_BLAST_DAMAGE 100")
        check(doc.get("P3CONST_SP_1_OFF_MAX_BLAST") == 4,
              "SP_1_OFF_MAX_BLAST 4 charges")
        # The duplicate is resolved FIRST-wins, which is what the loader does:
        # phase two iterates the binding table and stops at the first matching
        # parsed record (0x49c407), so the second CONV_SPY line is unreachable.
        # Pinned with its siblings, because the block being uniform at 1 is the
        # independent evidence for the reading — a lone 4000 spy would be the
        # tell that this regressed to last-wins.
        check(doc.get("P3CONST_CONV_SPY") == 1,
              "CONV_SPY first-wins at 1 (loader 0x49c407)")
        for who in ("BRAVE", "WARR", "PREACH", "SWARR"):
            check(doc.get("P3CONST_CONV_%s" % who) == 1,
                  "CONV_%s 1 — the whole block is flat at runtime" % who)

    print()
    if _fails:
        print("%d checks, %d FAILED" % (_ran[0], len(_fails)))
        return 1
    print("%d checks passed" % _ran[0])
    return 0


if __name__ == "__main__":
    sys.exit(main())
