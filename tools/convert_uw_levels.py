#!/usr/bin/env python3
"""Import the Undiscovered Worlds level set (`levluw/`) into gamedata/levluw/.

    tools/convert_uw_levels.py <extracted-game-dir> [gamedata-dir]

WHY A SEPARATE DIRECTORY. The base game and the expansion are two different
executables, and each compiles in ONE level directory name: D3DPopTB.exe reads
every per-level file from "LEVELS" (string 0x0059cd2c), D3DPopTBUW.exe from
"LEVLUW" (0x005cd668) — the level map and header, the computer players'
CPSCR/CPATR scripts, CONSTANT.DAT, OBJECTIV.DAT and LEVLSPC2.DAT. Neither exe
contains the other's name, so a level is never assembled from both
(docs/formats/level-sets.md).

The two sets use the SAME numbers for different files: `levluw/cpscr031.dat`
(Aftermath's computer player) and `levels/cpscr031.dat` (a base-campaign
script) are different programs, and 16 multiplayer maps ship in both sets with
different headers (spell and building masks). So the UW set is mirrored here
under its own directory, exactly as the UW exe sees it, rather than merged into
gamedata/ and gamedata/ai/:

    gamedata/levluw/levl2NNN.dat, .hdr     every map + header in levluw/
    gamedata/levluw/cpscrNNN.dat(.txt)     scripts (raw for the VM + listing)
    gamedata/levluw/cpatrNNN.dat(.txt)     attributes
    gamedata/levluw/level_sets.json        which level numbers each set ships

A map that already sits in gamedata/ costs git nothing extra here (identical
content is one blob). `sim/LevelSets.gd` reads level_sets.json to decide which
set a level belongs to.

CONSTANT.DAT, OBJECTIV.DAT and LEVLSPC2.DAT are read from LEVLUW too, but this
build reads only the base copies; the script checks that each is byte-identical
to the base game's and fails if one is not, because then UW levels would need
their own.
"""

import hashlib
import json
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import dump_ai_scripts  # noqa: E402

SET_DIRS = {"levels": "LEVELS", "levluw": "LEVLUW"}   # set -> the exe's string
SHARED_FILES = ("constant.dat", "objectiv.dat", "levlspc2.dat")


def _listing(d):
    """{lower-case name: real path} for one directory (Windows ignores case)."""
    return {n.lower(): os.path.join(d, n) for n in os.listdir(d)}


def _levels(files):
    """Level numbers with BOTH a .dat and a .hdr (the loader reads both)."""
    out = []
    for low in files:
        if low.startswith("levl") and low.endswith(".dat") and low[4:-4].isdigit():
            if ("levl%s.hdr" % low[4:-4]) in files:
                out.append(int(low[4:-4]))
    return sorted(out)


def _scripts(files, prefix):
    return sorted(int(n[5:-4]) for n in files
                  if n.startswith(prefix) and n.endswith(".dat") and n[5:-4].isdigit())


def _sha(path):
    return hashlib.sha1(open(path, "rb").read()).hexdigest()


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    game = os.path.abspath(argv[1])
    gd = os.path.abspath(argv[2]) if len(argv) > 2 else os.path.abspath(os.path.join(HERE, "..", "gamedata"))
    src, base = os.path.join(game, "levluw"), os.path.join(game, "levels")
    for d in (src, base):
        if not os.path.isdir(d):
            print("ERROR: %s not found" % d, file=sys.stderr)
            return 1
    out = os.path.join(gd, "levluw")
    os.makedirs(out, exist_ok=True)
    uw, bs = _listing(src), _listing(base)

    for name in SHARED_FILES:
        if name not in uw or name not in bs:
            print("ERROR: %s missing from one set" % name, file=sys.stderr)
            return 1
        if open(uw[name], "rb").read() != open(bs[name], "rb").read():
            print("ERROR: levluw/%s differs from levels/%s — UW levels would "
                  "need their own copy" % (name, name), file=sys.stderr)
            return 1

    uw_levels, base_levels = _levels(uw), _levels(bs)
    for n in uw_levels:
        for ext in (".dat", ".hdr"):
            shutil.copyfile(uw["levl%d%s" % (n, ext)], os.path.join(out, "levl%d%s" % (n, ext)))
    print("copied %d UW maps + headers" % len(uw_levels))

    rc = dump_ai_scripts.dump_all(src, out)
    if rc:
        return rc

    shared = sorted(set(uw_levels) & set(base_levels))
    hdr_differs = [n for n in shared
                   if open(uw["levl%d.hdr" % n], "rb").read() != open(bs["levl%d.hdr" % n], "rb").read()]
    dat_differs = [n for n in shared
                   if open(uw["levl%d.dat" % n], "rb").read() != open(bs["levl%d.dat" % n], "rb").read()]
    uw_scr = _scripts(uw, "cpscr")
    collide = [n for n in uw_scr if ("cpscr%03d.dat" % n) in bs]
    scr_differs = [n for n in collide
                   if open(uw["cpscr%03d.dat" % n], "rb").read() != open(bs["cpscr%03d.dat" % n], "rb").read()]
    manifest = {
        "what": "Which level numbers each level SET ships. A set is the directory "
                "one executable reads every per-level file from: D3DPopTB.exe "
                "'LEVELS' (0x0059cd2c), D3DPopTBUW.exe 'LEVLUW' (0x005cd668). "
                "docs/formats/level-sets.md.",
        "source": "tools/convert_uw_levels.py from <game>/levels and <game>/levluw",
        "dirs": SET_DIRS,
        "levels": base_levels,
        "levluw": uw_levels,
        "uw_only": sorted(set(uw_levels) - set(base_levels)),
        "shared": shared,
        "shared_header_differs": hdr_differs,
        "shared_map_differs": dat_differs,
        "levluw_cpscr": uw_scr,
        "levluw_cpatr": _scripts(uw, "cpatr"),
        "levels_cpscr": _scripts(bs, "cpscr"),
        "cpscr_collides_with_base": collide,
        "cpscr_differs_from_base": scr_differs,
        "shared_files_identical": {n: _sha(uw[n]) for n in SHARED_FILES},
    }
    with open(os.path.join(out, "level_sets.json"), "w") as f:
        json.dump(manifest, f, indent=1)
        f.write("\n")
    print("level sets: %d base, %d UW (%d UW-only, %d shared; %d shared headers "
          "differ); %d UW scripts, %d share a base number and %d of those differ"
          % (len(base_levels), len(uw_levels), len(manifest["uw_only"]), len(shared),
             len(hdr_differs), len(uw_scr), len(collide), len(scr_differs)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
