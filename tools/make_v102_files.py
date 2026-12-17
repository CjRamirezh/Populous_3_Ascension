#!/usr/bin/env python3
"""Write tools/v102_files.json: every data file of the retail 1.02 game (the
GOG / Steam release) by lower-case relative path, with the first 16 hex digits
of its SHA-256. The player converter compares a copy against it and records a
MODIFIED copy (a community patch such as 1.6, a CD install missing files) in
its manifest, so a bug report's log says whose data it was. Hashes only: no
byte of the game is stored.

    python3 tools/make_v102_files.py gamefiles/extracted
"""
import hashlib, json, os, sys

DIRS = ("data", "levels", "levluw", "objects", "language", "sound")
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "v102_files.json")


def scan(game):
    """{lower-case relative path: sha256[:16]} for every file under DIRS."""
    files = {}
    for top in sorted(os.listdir(game)):
        if top.lower() not in DIRS or not os.path.isdir(os.path.join(game, top)):
            continue
        for root, _, names in os.walk(os.path.join(game, top)):
            for n in names:
                if n.endswith(".import") or n.startswith("."):
                    continue          # Godot's import stubs, Finder's .DS_Store
                p = os.path.join(root, n)
                rel = os.path.relpath(p, game).replace(os.sep, "/").lower()
                with open(p, "rb") as f:
                    files[rel] = hashlib.sha256(f.read()).hexdigest()[:16]
    return files


def compare(game, ref):
    """(changed, added, missing) lists of relative paths against `ref`."""
    have = scan(game)
    changed = sorted(k for k in have if k in ref and have[k] != ref[k])
    added = sorted(k for k in have if k not in ref)
    missing = sorted(k for k in ref if k not in have)
    return changed, added, missing


if __name__ == "__main__":
    files = scan(sys.argv[1])
    with open(OUT, "w") as f:
        json.dump({"source": "retail 1.02 (GOG / Steam), SHA-256 prefixes", "files": files},
                  f, indent=0, sort_keys=True)
    print("%s: %d files" % (OUT, len(files)))
