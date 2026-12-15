#!/usr/bin/env python3
"""Write tests/fixtures/effect_classes.json: the reference classification of every
T_EFFECT record of every shipped full-size level, from tools/level_layers.py.

    tools/dump_effect_classes.py

The GDScript port (sim/PreplacedEffects.gd) is held equal to this by
test_preplaced_effects. Format: {"2010": {"144": ["live", 89, 64, 6], ...}, ...}
(slot -> [class, effect id, cell x, cell y] in FILE coordinates).
"""
import glob
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import level_layers as L
import dump_objects as D

ROOT = os.path.join(HERE, "..", "gamedata")
OUT = os.path.join(HERE, "..", "tests", "fixtures", "effect_classes.json")


def main():
    doc = {}
    for f in sorted(glob.glob(os.path.join(ROOT, "levl2*.dat"))):
        if os.path.getsize(f) != D.FULL_SIZE:
            continue
        b = open(f, "rb").read()
        name = os.path.basename(f)[4:8]
        players = open(f[:-3] + "hdr", "rb").read()[0x58]
        slots = dict(D.object_slots(b))
        refs = L.trigger_refs(slots)
        rows = {}
        for s, r in slots.items():
            if r[4] != 7:
                continue
            x, y = (r[6] | r[7] << 8) >> 9, (r[8] | r[9] << 8) >> 9
            rows[str(s)] = [L.effect_load_class(s, r, refs, players), r[3], x, y]
        doc[name] = {"players": players, "effects": rows}
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w") as fh:
        json.dump(doc, fh, sort_keys=True, separators=(",", ":"))
    print("wrote %s: %d levels, %d effect records" % (
        os.path.relpath(OUT), len(doc), sum(len(v["effects"]) for v in doc.values())))


if __name__ == "__main__":
    main()
