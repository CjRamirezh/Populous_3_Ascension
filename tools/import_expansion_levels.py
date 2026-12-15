#!/usr/bin/env python3
"""Copy the expansion's NEW levels into gamedata/.

    tools/import_expansion_levels.py [expansion-dir] [gamedata-dir]

Run tools/unpack_expansion.py first; this reads its output. Re-runnable, and
copies nothing it has already copied identically, so it is safe to repeat.

WHY ONLY levluw/. The expansion ships two level directories and only one of
them is new:

  * `levels/`  is the BASE GAME reshipped — its headers are byte-identical to
    gamedata/'s campaign, spell masks and all.
  * `levluw/`  is the expansion's own set, and where the new maps live.

Numbering overlaps between the two sets: 16 multiplayer maps ship in both.
Their maps are byte-identical but 15 of their HEADERS are not (the spell and
building masks differ), because each executable reads only its own directory
(docs/formats/level-sets.md). gamedata/ keeps the BASE game's copy of those, so
this script skips every level the sibling `levels/` directory also ships; the
UW copies of all 40 levels, scripts included, are mirrored separately into
gamedata/levluw/ by tools/convert_uw_levels.py. For anything else it compares
before writing and refuses to overwrite a file whose content differs.

The levels keep their ORIGINAL numbers. Renumbering them to be contiguous would
break the one thing they are useful for: they are the only levels in this
project nobody has tuned a decoder against, so their identity matters when a
decode is checked against them.
"""

import os
import shutil
import sys

SUFFIXES = (".dat", ".hdr")


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    src = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        here, "..", "oldgamefiles", "expansion", "levluw")
    dst = sys.argv[2] if len(sys.argv) > 2 else os.path.join(here, "..", "gamedata")
    src, dst = os.path.abspath(src), os.path.abspath(dst)
    if not os.path.isdir(src):
        print("no %s — run tools/unpack_expansion.py first" % src)
        return 1

    # Group by level number so a .dat is never imported without its .hdr: the
    # header carries the THEME (byte +96), and a level without one renders in
    # whatever theme happens to be default.
    # The base set beside it: a level it ships is a base level in gamedata/.
    sib = os.path.join(os.path.dirname(src), "levels")
    base_ships = {n.lower() for n in os.listdir(sib)} if os.path.isdir(sib) else set()

    levels = {}
    for name in os.listdir(src):
        low = name.lower()
        if not low.startswith("levl") or not low.endswith(SUFFIXES):
            continue
        num = low[4:-4]
        if not num.isdigit():
            continue          # levlspc2.dat and friends
        levels.setdefault(num, {})[low[-4:]] = os.path.join(src, name)

    added = same = skipped = conflict = base = 0
    for num in sorted(levels):
        parts = levels[num]
        if "levl%s.dat" % num in base_ships:
            base += 1
            continue
        if set(parts) != set(SUFFIXES):
            skipped += 1
            print("skip levl%s: has only %s" % (num, ", ".join(sorted(parts))))
            continue
        pair = [(os.path.join(dst, "levl%s%s" % (num, ext)), parts[ext])
                for ext in SUFFIXES]
        states = []
        for target, source in pair:
            if not os.path.exists(target):
                states.append("new")
            elif open(target, "rb").read() == open(source, "rb").read():
                states.append("same")
            else:
                states.append("differs")
        if "differs" in states:
            conflict += 1
            print("CONFLICT levl%s: exists with different content, left alone" % num)
            continue
        if states == ["same", "same"]:
            same += 1
            continue
        for target, source in pair:
            shutil.copyfile(source, target)
        added += 1
        print("levl%s" % num)

    print("\n%d imported, %d already present, %d incomplete, %d conflicts, "
          "%d left to the base set" % (added, same, skipped, conflict, base))
    return 1 if conflict else 0


if __name__ == "__main__":
    sys.exit(main())
